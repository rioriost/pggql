-- SPDX-License-Identifier: MIT
\set ON_ERROR_STOP on
SET client_min_messages = warning;
SET jit = off;
SET max_parallel_workers_per_gather = 0;
SET work_mem = '4MB';

\if :{?analytics}
\else
\set analytics off
\endif

CREATE TEMP TABLE vertex (sid bigint PRIMARY KEY, label text NOT NULL);
CREATE TEMP TABLE edge (src bigint NOT NULL, dst bigint NOT NULL, label text NOT NULL);
CREATE TEMP TABLE input (
    workload text, seq integer, gql text NOT NULL, age text NOT NULL, neo text NOT NULL,
    PRIMARY KEY (workload, seq)
);
CREATE TEMP TABLE vertex_key (sid bigint PRIMARY KEY, gid bigint NOT NULL);
\copy vertex FROM '/fixture/vertex.csv' (FORMAT csv, HEADER)
\copy edge FROM '/fixture/edge.csv' (FORMAT csv, HEADER)
\copy input FROM '/fixture/parameters.csv' (FORMAT csv, HEADER)

BEGIN;
\if :use_age
CREATE EXTENSION age;
LOAD 'age';
SET search_path = ag_catalog, pg_catalog, public;
SELECT create_graph('lsqb') \gset
SELECT format('SELECT create_vlabel(''lsqb'', %L)', label)
FROM (SELECT DISTINCT label FROM vertex ORDER BY label) labels \gexec
SELECT format('WITH made AS (
                   INSERT INTO lsqb.%1$I(properties)
                   SELECT jsonb_build_object(''sid'', sid)::text::agtype
                   FROM pg_temp.vertex WHERE label = %1$L RETURNING id, properties
               )
               INSERT INTO vertex_key
               SELECT (properties->''"sid"'')::bigint, id::text::bigint FROM made;', label)
FROM (SELECT DISTINCT label FROM vertex ORDER BY label) labels \gexec
SELECT format('SELECT create_elabel(''lsqb'', %L)', label)
FROM (SELECT DISTINCT label FROM edge ORDER BY label) labels \gexec
SELECT format('INSERT INTO lsqb.%1$I(start_id, end_id)
               SELECT a.gid::text::graphid, b.gid::text::graphid FROM pg_temp.edge e
               JOIN vertex_key a ON a.sid = e.src JOIN vertex_key b ON b.sid = e.dst WHERE e.label = %1$L;
               CREATE INDEX ON lsqb.%1$I(start_id);
               CREATE INDEX ON lsqb.%1$I(end_id);', label)
FROM (SELECT DISTINCT label FROM edge ORDER BY label) labels \gexec
COMMIT;
SELECT format('VACUUM (ANALYZE) lsqb.%I;', label)
FROM (SELECT label FROM vertex UNION SELECT label FROM edge) labels \gexec
SELECT format('version,PostgreSQL %s / AGE %s', current_setting('server_version'), extversion)
FROM pg_extension WHERE extname = 'age';
SELECT format('loaded,%s,%s', (SELECT count(*) FROM lsqb._ag_label_vertex),
              (SELECT count(*) FROM lsqb._ag_label_edge));
CREATE TEMP TABLE workload AS
SELECT workload, seq, format(
    $sql$SELECT %s FROM cypher('lsqb', $cypher$%s$cypher$) AS r(%s)$sql$,
    CASE WHEN :'analytics'::boolean THEN 'bucket::bigint, path_count::bigint, entity_count::bigint'
         ELSE 'hits::bigint' END,
    age,
    CASE WHEN :'analytics'::boolean THEN 'bucket agtype, path_count agtype, entity_count agtype'
         ELSE 'hits agtype' END
) AS stmt
FROM input;
\else
CREATE EXTENSION pg_gql;
SELECT gql.create_graph('lsqb') \gset
INSERT INTO vertex_key
SELECT sid, gql.create_node('lsqb',
               CASE WHEN :'analytics'::boolean THEN jsonb_build_object('sid', sid) ELSE '{}'::jsonb END)::bigint
FROM vertex;
UPDATE lsqb.nodes n SET labels = ARRAY[v.label]
FROM vertex v JOIN vertex_key k USING (sid) WHERE n.id OPERATOR(gql.=) k.gid::gql.graphid;
SELECT count(gql.create_edge('lsqb', a.gid::gql.graphid, b.gid::gql.graphid, e.label))
FROM edge e JOIN vertex_key a ON a.sid = e.src JOIN vertex_key b ON b.sid = e.dst \gset
\if :covering_edges
CREATE INDEX ON lsqb.edges (label, source) INCLUDE (target, id);
CREATE INDEX ON lsqb.edges (label, target) INCLUDE (source, id);
\endif
COMMIT;
\if :{?label_statistics}
-- Rare labels can be absent from a small ANALYZE sample on SF0.1.
ALTER TABLE lsqb.nodes ALTER COLUMN labels SET STATISTICS :label_statistics;
ALTER TABLE lsqb.edges ALTER COLUMN label SET STATISTICS :label_statistics;
\endif
VACUUM (ANALYZE) lsqb.nodes, lsqb.edges;
SELECT format('version,PostgreSQL %s / pg_gql %s', current_setting('server_version'), extversion)
FROM pg_extension WHERE extname = 'pg_gql';
SELECT format('loaded,%s,%s', (SELECT count(*) FROM lsqb.nodes), (SELECT count(*) FROM lsqb.edges));
CREATE TEMP TABLE workload AS
SELECT workload, seq, format('SELECT * FROM gql.query(''lsqb'', %L) AS r(%s)', gql,
    CASE WHEN :'analytics'::boolean THEN 'bucket bigint, path_count bigint, entity_count bigint'
         ELSE 'hits bigint' END) AS stmt
FROM input;
SELECT NOT :'analytics'::boolean AS legacy_lsqb_counts \gset
\if :legacy_lsqb_counts
-- The LSQB counts measure the legacy implicit-group count plans.
SET pg_gql.legacy_return_grouping = on;
\endif
\if :{?pggql_fixed_cycle_count}
SELECT current_setting('pg_gql.enable_fixed_cycle_count') AS fixed_cycle_count_setting \gset
SET pg_gql.enable_fixed_cycle_count = :'pggql_fixed_cycle_count';
\endif
\if :{?pggql_fixed_leaf_count}
SELECT current_setting('pg_gql.enable_fixed_leaf_count') AS fixed_leaf_count_setting \gset
SET pg_gql.enable_fixed_leaf_count = :'pggql_fixed_leaf_count';
\endif
SELECT :'pggql_join_mode' <> 'default' AS no_nestloop,
       :'pggql_join_mode' = 'hash-preferred' AS hash_preferred \gset
\if :no_nestloop
SET enable_nestloop = off;
\endif
\if :hash_preferred
SET enable_mergejoin = off;
SET work_mem = '32MB';
\endif
\if :{?pggql_work_mem}
SET work_mem = :'pggql_work_mem';
\endif
\endif

SET statement_timeout = '30s';
\if :{?label_statistics}
SET client_min_messages = debug1;
\endif
SELECT format('SELECT %L || COALESCE(jsonb_agg(to_jsonb(r)), ''[]''::jsonb)::text FROM (%s) r;',
              format('check,%s,%s,', workload, seq), stmt)
FROM workload ORDER BY workload DESC, seq \gexec

SET client_min_messages = warning;
\o /dev/null
\timing on
SELECT stmt FROM generate_series(1, :warmup + :samples) AS trial CROSS JOIN workload
ORDER BY trial, workload DESC, seq \gexec
\timing off
\o

\if :use_age
\elif :pggql_profile
LOAD 'auto_explain';
SET auto_explain.log_nested_statements = on;
SET auto_explain.log_analyze = on;
SET auto_explain.log_buffers = on;
SET auto_explain.log_settings = on;
SET auto_explain.log_timing = off;
SET auto_explain.log_min_duration = 0;
SET client_min_messages = log;
SELECT stmt FROM workload ORDER BY workload DESC, seq \gexec
\endif
