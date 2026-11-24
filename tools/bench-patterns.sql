-- SPDX-License-Identifier: MIT
\set ON_ERROR_STOP on
SET client_min_messages = warning;
SET jit = off;
SET max_parallel_workers_per_gather = 0;
SET work_mem = '4MB';

CREATE TEMP TABLE vertex (sid bigint PRIMARY KEY, payload text NOT NULL);
CREATE TEMP TABLE link (src bigint NOT NULL, dst bigint NOT NULL);
CREATE TEMP TABLE close (src bigint NOT NULL, dst bigint NOT NULL);
CREATE TEMP TABLE input (
    workload text, seq integer, a bigint, c bigint, gql text NOT NULL, age text NOT NULL, neo text NOT NULL,
    PRIMARY KEY (workload, seq)
);
CREATE TEMP TABLE vertex_key (sid bigint PRIMARY KEY, gid bigint NOT NULL);
\copy vertex FROM '/fixture/vertex.csv' (FORMAT csv, HEADER)
\copy link FROM '/fixture/link.csv' (FORMAT csv, HEADER)
\copy close FROM '/fixture/close.csv' (FORMAT csv, HEADER)
\copy input FROM '/fixture/parameters.csv' (FORMAT csv, HEADER)

BEGIN;
\if :use_age
CREATE EXTENSION age;
LOAD 'age';
SET search_path = ag_catalog, pg_catalog, public;
SELECT create_graph('pattern_bench') \gset
SELECT create_vlabel('pattern_bench', 'Vertex') \gset
WITH made AS (
    INSERT INTO pattern_bench."Vertex"(properties)
    SELECT jsonb_build_object('sid', sid, 'payload', payload)::text::agtype
    FROM vertex RETURNING id, properties
)
INSERT INTO vertex_key
SELECT (properties->'"sid"')::bigint, id::text::bigint FROM made;
SELECT format('SELECT create_elabel(''pattern_bench'', %L)', upper(label))
FROM (VALUES ('link'), ('close')) AS t(label) \gexec
SELECT format('INSERT INTO pattern_bench.%1$I(start_id, end_id)
               SELECT a.gid::text::graphid, b.gid::text::graphid FROM pg_temp.%2$I e
               JOIN vertex_key a ON a.sid = e.src JOIN vertex_key b ON b.sid = e.dst;
               CREATE INDEX ON pattern_bench.%1$I(start_id);
               CREATE INDEX ON pattern_bench.%1$I(end_id);', upper(label), label)
FROM (VALUES ('link'), ('close')) AS t(label) \gexec
COMMIT;
VACUUM (ANALYZE) pattern_bench."Vertex", pattern_bench."LINK", pattern_bench."CLOSE";
SELECT format('version,PostgreSQL %s / AGE %s', current_setting('server_version'), extversion)
FROM pg_extension WHERE extname = 'age';
SELECT format('loaded,%s,%s,%s', (SELECT count(*) FROM pattern_bench."Vertex"),
              (SELECT count(*) FROM pattern_bench."LINK"), (SELECT count(*) FROM pattern_bench."CLOSE"));
CREATE TEMP TABLE workload AS
SELECT i.workload, i.seq,
       format($sql$SELECT sid::bigint%s FROM cypher('pattern_bench', $cypher$%s$cypher$)
                   AS r(sid agtype%s)$sql$,
              CASE i.workload WHEN 'wide' THEN ', payload::text'
                              WHEN 'fork' THEN ', other::bigint'
                              WHEN 'topn' THEN ', hits::bigint' ELSE '' END,
              format(i.age, a.gid, c.gid),
              CASE i.workload WHEN 'wide' THEN ', payload agtype'
                              WHEN 'fork' THEN ', other agtype'
                              WHEN 'topn' THEN ', hits agtype' ELSE '' END) AS stmt
FROM input i JOIN vertex_key a ON a.sid = i.a JOIN vertex_key c ON c.sid = i.c;
\else
CREATE EXTENSION pg_gql;
SELECT gql.create_graph('pattern_bench') \gset
INSERT INTO vertex_key
SELECT sid, gql.create_node('pattern_bench', jsonb_build_object('sid', sid, 'payload', payload))::bigint
FROM vertex;
UPDATE pattern_bench.nodes SET labels = ARRAY['Vertex'];
SELECT count(gql.create_edge('pattern_bench', a.gid::gql.graphid, b.gid::gql.graphid, label)) AS edges
FROM (SELECT src, dst, 'LINK' AS label FROM link UNION ALL SELECT src, dst, 'CLOSE' FROM close) e
JOIN vertex_key a ON a.sid = e.src JOIN vertex_key b ON b.sid = e.dst \gset
COMMIT;
VACUUM (ANALYZE) pattern_bench.nodes, pattern_bench.edges;
SELECT format('version,PostgreSQL %s / pg_gql %s', current_setting('server_version'), extversion)
FROM pg_extension WHERE extname = 'pg_gql';
SELECT format('loaded,%s,%s,%s', (SELECT count(*) FROM pattern_bench.nodes),
              count(*) FILTER (WHERE label = 'LINK'), count(*) FILTER (WHERE label = 'CLOSE'))
FROM pattern_bench.edges;
CREATE TEMP TABLE workload AS
SELECT i.workload, i.seq, format(
    'SELECT * FROM gql.query(''pattern_bench'', %L, %L) AS r(sid bigint%s)',
    i.gql, jsonb_build_object('a', a.gid, 'c', c.gid),
    CASE i.workload WHEN 'wide' THEN ', payload text'
                    WHEN 'fork' THEN ', other bigint'
                    WHEN 'topn' THEN ', hits bigint' ELSE '' END) AS stmt
FROM input i JOIN vertex_key a ON a.sid = i.a JOIN vertex_key c ON c.sid = i.c;
\endif

SET statement_timeout = '30s';
SELECT format('SELECT %L || coalesce(jsonb_agg(to_jsonb(r))::text, ''[]'') FROM (%s) r;',
              format('check,%s,%s,', workload, seq), stmt)
FROM workload ORDER BY workload DESC, seq \gexec

\o /dev/null
\timing on
SELECT stmt FROM generate_series(1, :warmup + :samples) AS trial CROSS JOIN workload
ORDER BY trial, workload DESC, seq \gexec
\timing off
\o
