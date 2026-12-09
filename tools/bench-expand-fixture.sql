-- SPDX-License-Identifier: MIT

\set ON_ERROR_STOP on
SET client_min_messages = warning;
SET search_path = pg_catalog, gql;
SET jit = off;
SET max_parallel_workers_per_gather = 0;
SET work_mem = '4MB';

CREATE TEMP TABLE expand_config (
    nodes integer NOT NULL CHECK (nodes BETWEEN 8 AND 250000),
    fanout integer NOT NULL CHECK (fanout BETWEEN 1 AND 65536 AND fanout <= nodes - 2),
    samples integer NOT NULL CHECK (samples BETWEEN 1 AND 100)
);
INSERT INTO expand_config VALUES (:'nodes'::int, :'fanout'::int, :'samples'::int);

CREATE EXTENSION pg_gql;
SELECT gql.create_graph('expand_bench') AS created \gset
SELECT count(gql.create_node('expand_bench', :'fixture_properties'::jsonb)) AS loaded_nodes
FROM expand_config CROSS JOIN LATERAL generate_series(1, nodes) \gset

SELECT count(gql.create_edge('expand_bench', src::bigint::gql.graphid, dst::bigint::gql.graphid,
                             'STEP', :'fixture_properties'::jsonb)) AS loaded_edges
FROM (
    SELECT i AS src, CASE WHEN i = nodes THEN 3 ELSE i + 1 END AS dst
    FROM expand_config CROSS JOIN LATERAL generate_series(3, nodes) AS ring(i)
    UNION ALL
    SELECT 1, i
    FROM expand_config CROSS JOIN LATERAL generate_series(3, fanout + 2) AS spokes(i)
) AS edges \gset

CREATE TEMP TABLE expand_workloads AS
SELECT workload, rows,
       format('MATCH WALK p = (a)-[:STEP]->{%s}(b) WHERE GRAPH_ID(a) = $`start` RETURN GRAPH_ID(b), EDGE_IDS(p)',
              hops) AS statement,
       jsonb_build_object('start', start_id) AS parameters,
       1 + rows * hops AS max_states
FROM expand_config CROSS JOIN LATERAL (VALUES
    ('empty_1', 2, 1, 0),
    ('ring_3', 3, 3, 1),
    ('hub_1', 1, 1, fanout),
    ('hub_3', 1, 3, fanout)
) AS workload_def(workload, start_id, hops, rows);
