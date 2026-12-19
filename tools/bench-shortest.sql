-- SPDX-License-Identifier: MIT

\set ON_ERROR_STOP on
SET client_min_messages = warning;
SET jit = off;
SET max_parallel_workers_per_gather = 0;
SET work_mem = '4MB';
SET statement_timeout = '30s';

\if :{?background}
\else
\set background 0
\endif
\if :{?reachable}
\else
\set reachable 0
\endif
SELECT 10 + 4 * :width AS base_nodes, :reachable > 0 AS has_leaves,
       :background / 2 > :reachable AS has_disconnected \gset
\set hub_from :reachable
\set extra_edges 0
\if :use_age
\else
\if :{?symmetric_hubs}
SELECT :reachable / 2 AS hub_from \gset
\endif
\endif

CREATE TEMP TABLE bench_edges (src int, dst int);
INSERT INTO bench_edges VALUES (1, 4), (4, 2), (4, 2), (4, 2);
INSERT INTO bench_edges SELECT i, i + 1 FROM generate_series(5, 9) AS i;
INSERT INTO bench_edges SELECT 1, i FROM generate_series(11, 10 + :width) AS i;
INSERT INTO bench_edges
SELECT 11 + layer * :width + src, 11 + (layer + 1) * :width + dst
FROM generate_series(0, 2) AS layer, generate_series(0, :width - 1) AS src,
     generate_series(0, :width - 1) AS dst;

\if :use_age
CREATE EXTENSION age;
SELECT format('version,PostgreSQL %s / AGE %s', current_setting('server_version'), extversion)
FROM pg_catalog.pg_extension WHERE extname = 'age';
LOAD 'age';
SET search_path = ag_catalog, pg_catalog, public;
SELECT create_graph('shortest_bench') \gset
SELECT format($sql$SELECT count(*) AS created
FROM cypher('shortest_bench', $cypher$
    UNWIND range(1, %s) AS k CREATE (:Vertex {k: k})
$cypher$) AS t(result agtype)$sql$, :base_nodes) \gexec
SELECT format($sql$SELECT count(*) AS created
FROM cypher('shortest_bench', $cypher$
    UNWIND %s AS endpoints
    MATCH (a:Vertex), (b:Vertex)
    WHERE a.k = endpoints[0] AND b.k = endpoints[1]
    CREATE (a)-[:LINK]->(b)
$cypher$) AS t(result agtype)$sql$, jsonb_agg(jsonb_build_array(src,dst))) FROM bench_edges \gexec
\if :has_leaves
SELECT format($sql$SELECT count(*) AS created
FROM cypher('shortest_bench', $cypher$
    MATCH (a:Vertex {k:1})
    UNWIND range(1, %1$s) AS i
    CREATE (:Vertex {k: %2$s + 2 * i - 1})
    CREATE (a)-[:LINK]->(:Vertex {k: %2$s + 2 * i})
$cypher$) AS t(result agtype)$sql$, :reachable, :base_nodes) \gexec
\endif
\if :has_disconnected
SELECT format($sql$SELECT count(*) AS created
FROM cypher('shortest_bench', $cypher$
    UNWIND range(%1$s, %2$s) AS i
    CREATE (:Vertex {k: %3$s + 2 * i - 1})-[:LINK]->(:Vertex {k: %3$s + 2 * i})
$cypher$) AS t(result agtype)$sql$, :reachable + 1, :background / 2, :base_nodes) \gexec
\endif
VACUUM (ANALYZE) shortest_bench."Vertex", shortest_bench."LINK";
CREATE TEMP TABLE keys AS
SELECT k::int, id FROM cypher('shortest_bench',
    $$MATCH (n:Vertex) RETURN n.k, id(n)$$) AS t(k agtype, id agtype);
\else
CREATE EXTENSION pg_gql;
SELECT format('version,PostgreSQL %s / pg_gql %s', current_setting('server_version'), extversion)
FROM pg_catalog.pg_extension WHERE extname = 'pg_gql';
SET search_path = gql, pg_catalog, public;
\if :{?bfs}
SET pg_gql.enable_shortest_bfs = :'bfs';
\endif
\if :{?layer_expand}
SET pg_gql.enable_shortest_layer_expand = :'layer_expand';
\endif
\set fixture_properties '{}'
\if :{?rls}
\set fixture_properties '{"tenant":"shortest_reader"}'
\endif
SELECT gql.create_graph('shortest_bench') \gset
SELECT count(gql.create_node('shortest_bench', :'fixture_properties')) AS created
FROM generate_series(1, :base_nodes + :background) \gset
SELECT count(gql.create_edge('shortest_bench', src::bigint::gql.graphid, dst::bigint::gql.graphid,
                             'LINK', :'fixture_properties'))
AS created FROM bench_edges \gset
\if :{?layer_probe}
-- The shortcut is below the minimum, so the raised-minimum miss needs fallback.
SELECT gql.create_edge('shortest_bench', '1', '3', 'LINK', :'fixture_properties') AS shortcut \gset
\set extra_edges 1
\endif
SELECT count(gql.create_edge('shortest_bench',
                             (CASE WHEN i <= :hub_from THEN 1 ELSE :base_nodes + 2 * i - 1 END)::bigint::gql.graphid,
                             (CASE WHEN i > :hub_from AND i <= :reachable THEN 2 ELSE :base_nodes + 2 * i END)::bigint::gql.graphid,
                             'LINK', :'fixture_properties'))
AS created FROM generate_series(1, :background / 2) AS i \gset
VACUUM (ANALYZE) shortest_bench.nodes, shortest_bench.edges;
CREATE TEMP TABLE keys AS SELECT id::bigint::int AS k, id FROM shortest_bench.nodes;
\endif

CREATE TEMP TABLE cases AS
SELECT * FROM (VALUES
    (1, 'chain_any', 5, 10, 'ANY', 1, 5),
    (2, 'wide_any', 1, 2, 'ANY', 1, 2),
    (3, 'wide_all', 1, 2, 'ALL', 3, 2),
    (4, 'wide_miss', 1, 3, 'ANY', 0, -1)
) AS c(seq, workload, src, dst, selector, expected_rows, expected_hops);

\set edge_pattern '-[:LINK]->'
\set logical_start src
\set logical_finish dst
\set miss_min 1
\if :{?either}
\if :either
\set edge_pattern '-[:LINK]-'
\endif
\endif
\if :use_age
\else
\if :{?mirror}
\set edge_pattern '<-[:LINK]-'
\set logical_start dst
\set logical_finish src
\endif
\if :{?layer_probe}
\set miss_min 3
\endif
\endif
CREATE TEMP TABLE statements AS
SELECT seq, workload, expected_rows, expected_hops,
    format('SELECT count(*),coalesce(min(hops),-1),coalesce(max(hops),-1) FROM (%s) AS paths',
\if :use_age
        format($q$SELECT age_length(path)::bigint AS hops
                   FROM %s('"shortest_bench"', %L, %L, '"LINK"', '"out"', '1', '6') AS path$q$,
               CASE WHEN selector = 'ANY' THEN 'age_shortest_path' ELSE 'age_all_shortest_paths' END,
               a.id, b.id)
\else
        format($q$SELECT hops FROM gql.query('shortest_bench', %L, %L, 3, 1000000) AS t(hops int)$q$,
               format('MATCH %s SHORTEST TRAIL p = (a)%s{%s,6}(b)
                       WHERE GRAPH_ID(a) = $`start` AND GRAPH_ID(b) = $`finish` RETURN PATH_LENGTH(p)',
                      selector, :'edge_pattern', CASE WHEN workload = 'wide_miss' THEN :miss_min ELSE 1 END),
               jsonb_build_object('start', :logical_start, 'finish', :logical_finish))
\endif
    ) AS statement
FROM cases JOIN keys a ON a.k = src JOIN keys b ON b.k = dst;

SELECT set_config('bench.width', :'width', false) AS applied_width,
       set_config('bench.background', :'background', false) AS applied_background,
       set_config('bench.reachable', :'reachable', false) AS applied_reachable,
       set_config('bench.hub_from', :'hub_from', false) AS applied_hub_from,
       set_config('bench.extra_edges', :'extra_edges', false) AS applied_extra_edges \gset
DO $$
DECLARE
    nodes bigint;
    edges bigint;
    start_degree bigint;
    finish_degree bigint;
    width int := current_setting('bench.width')::int;
    background int := current_setting('bench.background')::int;
    reachable int := current_setting('bench.reachable')::int;
    hub_from int := current_setting('bench.hub_from')::int;
    extra_edges int := current_setting('bench.extra_edges')::int;
BEGIN
    SELECT count(*) INTO nodes FROM keys;
    IF to_regclass('shortest_bench.edges') IS NOT NULL THEN
        EXECUTE 'SELECT count(*) FROM shortest_bench.edges' INTO edges;
        EXECUTE $sql$SELECT count(*) FROM shortest_bench.edges WHERE source = '1'::gql.graphid$sql$ INTO start_degree;
        EXECUTE $sql$SELECT count(*) FROM shortest_bench.edges WHERE target = '2'::gql.graphid$sql$ INTO finish_degree;
        IF finish_degree IS DISTINCT FROM (3 + reachable - hub_from)::bigint THEN
            RAISE EXCEPTION 'fixture mismatch: finish in-degree %', finish_degree;
        END IF;
    ELSE
        EXECUTE 'SELECT count(*) FROM shortest_bench."LINK"' INTO edges;
        EXECUTE $sql$SELECT degree::bigint FROM cypher('shortest_bench', $cypher$
            MATCH (:Vertex {k:1})-[:LINK]->() RETURN count(*)
        $cypher$) AS t(degree agtype)$sql$ INTO start_degree;
    END IF;
    IF nodes <> 10 + 4 * width + background OR edges <> 9 + width + 3 * width * width + background / 2 + extra_edges
       OR start_degree IS DISTINCT FROM (width + 1 + hub_from + extra_edges)::bigint
       OR (SELECT count(*) FROM statements) <> 4 THEN
        RAISE EXCEPTION 'fixture mismatch: % nodes, % edges, start out-degree %', nodes, edges, start_degree;
    END IF;
END;
$$;

\if :{?rls}
SET row_security = on;
SELECT gql.create_node('shortest_bench', '{"tenant":"other_tenant"}') AS hidden_node \gset
SELECT gql.create_edge('shortest_bench', :'hidden_node', :'hidden_node', 'LINK',
                       '{"tenant":"other_tenant"}') AS hidden_edge \gset
CREATE ROLE shortest_reader NOLOGIN;
GRANT USAGE ON SCHEMA gql, shortest_bench TO shortest_reader;
GRANT SELECT ON shortest_bench._graph, shortest_bench.nodes, shortest_bench.edges, statements TO shortest_reader;
CREATE POLICY tenant_nodes ON shortest_bench.nodes FOR SELECT TO shortest_reader
    USING (properties->>'tenant' = current_user);
CREATE POLICY tenant_edges ON shortest_bench.edges FOR SELECT TO shortest_reader
    USING (properties->>'tenant' = current_user);
\if :rls
ALTER TABLE shortest_bench.nodes ENABLE ROW LEVEL SECURITY;
ALTER TABLE shortest_bench.edges ENABLE ROW LEVEL SECURITY;
\endif
VACUUM (ANALYZE) shortest_bench.nodes, shortest_bench.edges;
SET ROLE shortest_reader;
SELECT current_user = 'shortest_reader'
    AND row_security_active('shortest_bench.nodes') = :'rls'::boolean
    AND row_security_active('shortest_bench.edges') = :'rls'::boolean
    AND EXISTS (SELECT FROM shortest_bench.nodes WHERE id = :'hidden_node'::gql.graphid) <> :'rls'::boolean
    AND EXISTS (SELECT FROM shortest_bench.edges WHERE id = :'hidden_edge'::gql.graphid) <> :'rls'::boolean
AS rls_verified \gset
\if :rls_verified
\else
DO $$ BEGIN RAISE EXCEPTION 'unexpected role, RLS state or canary visibility'; END $$;
\endif
\endif

DO $$
DECLARE
    r record;
    n bigint;
    lo bigint;
    hi bigint;
BEGIN
    FOR r IN SELECT * FROM statements LOOP
        EXECUTE r.statement INTO n, lo, hi;
        IF (n, lo, hi) IS DISTINCT FROM (r.expected_rows::bigint, r.expected_hops::bigint, r.expected_hops::bigint) THEN
            RAISE EXCEPTION 'unexpected % result: %, %, %', r.workload, n, lo, hi;
        END IF;
    END LOOP;
END;
$$;

\echo BENCH_BEGIN
\o /dev/null
\timing on
SELECT statement FROM generate_series(1, :warmup + :samples) AS trial CROSS JOIN statements
ORDER BY trial, seq \gexec
\timing off
\o
\echo BENCH_END

\if :use_age
\if :{?age_cache_probe}
\if :age_cache_probe
SELECT set_config('bench.samples', :'samples', false) AS applied \gset
CREATE TEMP TABLE cache_samples (trial int, phase text, elapsed_ms numeric);
DO $$
DECLARE
    r record;
    phase text;
    started timestamptz;
    elapsed_ms numeric;
    n bigint;
    lo bigint;
    hi bigint;
BEGIN
    SELECT * INTO STRICT r FROM statements WHERE workload = 'wide_all';
    FOR trial IN 1..current_setting('bench.samples')::int LOOP
        IF age_delete_global_graphs('"shortest_bench"'::agtype) IS DISTINCT FROM TRUE THEN
            RAISE EXCEPTION 'could not clear the AGE adjacency cache';
        END IF;
        FOREACH phase IN ARRAY ARRAY['rebuild','reuse'] LOOP
            started := clock_timestamp();
            EXECUTE r.statement INTO n, lo, hi;
            elapsed_ms := extract(epoch FROM clock_timestamp() - started) * 1000;
            IF (n, lo, hi) IS DISTINCT FROM
                    (r.expected_rows::bigint, r.expected_hops::bigint, r.expected_hops::bigint) THEN
                RAISE EXCEPTION 'unexpected AGE cache probe result: %, %, %', n, lo, hi;
            END IF;
            INSERT INTO cache_samples VALUES (trial, phase, elapsed_ms);
        END LOOP;
    END LOOP;
END;
$$;
SELECT format('cache_sample,age,wide_all,%s,%s,%s', phase, trial, round(elapsed_ms,3))
FROM cache_samples ORDER BY trial, phase;
\endif
\endif
\endif
