-- SPDX-License-Identifier: MIT

\pset format unaligned
\pset tuples_only on
\set VERBOSITY sqlstate
CREATE EXTENSION pg_gql;
\set ECHO none
\set ON_ERROR_STOP 1
\i test/reference/graph.sql
\set ON_ERROR_STOP 0
\set ECHO all
SET search_path = pg_catalog, gql;
SET client_min_messages = warning;

SELECT gql.create_graph('native');
SELECT gql.create_node('native') FROM generate_series(1, 3);
SELECT setval('native.id_seq', 9);
SELECT gql.create_edge('native', '1', '2', 'LINK'),
       gql.create_edge('native', '1', '2', 'LINK'),
       gql.create_edge('native', '2', '3', 'LINK'),
       gql.create_edge('native', '1', '1', 'LOOP'),
       gql.create_edge('native', '3', '1', 'LINK');
INSERT INTO gql_reference.graphs VALUES (1, 'one');
INSERT INTO gql_reference.nodes (graph_id, id) VALUES (1, '1'), (1, '2'), (1, '3');
INSERT INTO gql_reference.edges (graph_id, id, source, target, label)
VALUES (1, '10', '1', '2', 'LINK'), (1, '11', '1', '2', 'LINK'),
       (1, '12', '2', '3', 'LINK'), (1, '13', '1', '1', 'LOOP'),
       (1, '14', '3', '1', 'LINK');

WITH cases AS (
    SELECT s::bigint::gql.graphid AS start, h AS hops, d AS direction
    FROM generate_series(1, 3) AS s CROSS JOIN generate_series(0, 3) AS h
    CROSS JOIN (VALUES ('out'), ('in')) AS directions(d)
), actual AS (
    SELECT c.*, w.* FROM cases AS c
    CROSS JOIN LATERAL gql.walk('native', c.start, c.hops, c.direction) AS w
), expected AS (
    SELECT c.*, w.* FROM cases AS c
    CROSS JOIN LATERAL gql_reference.walk(1, c.start, c.hops, c.direction) AS w
), differences AS (
    (TABLE actual EXCEPT ALL TABLE expected)
    UNION ALL
    (TABLE expected EXCEPT ALL TABLE actual)
)
SELECT count(*) AS oracle_mismatches FROM differences;
DO $$ BEGIN ASSERT gql.compact('native') > 0; END $$;
SELECT depth, node_id, edge_ids FROM gql.walk('native', '1', 3) ORDER BY depth, edge_ids;
SELECT count(*) FROM gql.walk('native', '10', 3);
SELECT count(*) FROM gql.walk('native', '99', 3);
SELECT * FROM gql.walk('native', '1', 3, 'out', 15);
SELECT count(*) FROM gql.walk('native', '1', 3, 'out', 16);
SELECT * FROM gql.walk('native', '1', 4);
SELECT * FROM gql.walk('native', '1', 1, 'both');
SELECT * FROM gql.walk('native', '1', NULL);
SELECT * FROM gql.walk('native', '1', 1, 'out', 0);

SELECT gql.create_graph('second');
SELECT gql.create_node('second') FROM generate_series(1, 4);
SELECT gql.create_edge('native', '1', '4', 'CROSS_GRAPH');
SELECT gql.create_edge('native', '10', '1', 'EDGE_ENDPOINT');
INSERT INTO native.edges (id, source, target, label) VALUES ('1', '1', '2', 'COLLISION');
UPDATE native.edges SET target = '3' WHERE id = '10';
UPDATE native.nodes SET id = '5' WHERE id = '3';
SELECT gql.delete_node('native', '2');
DELETE FROM native._ids WHERE id = '1';
TRUNCATE native.nodes CASCADE;
SELECT gql.create_node('native', '[]');
SELECT gql.create_node('native', NULL);
SELECT gql.create_edge('native', '1', '2', '');
SELECT gql.create_edge('native', NULL, '2', 'LINK');
SELECT gql.nodes('missing_graph');
SELECT gql.create_graph(NULL);
SELECT gql.create_graph(repeat('x', 64));
SELECT gql.create_graph('native');

BEGIN;
ALTER TABLE native.edges SET ACCESS METHOD heap;
ROLLBACK;
BEGIN;
DELETE FROM native._graph;
SELECT * FROM gql.walk('native', '1', 1);
ROLLBACK;

BEGIN;
SAVEPOINT before_delete;
SELECT gql.delete_edge('native', '10');
SELECT count(*) FROM gql.walk('native', '1', 3);
INSERT INTO native.edges (id, source, target, label) VALUES ('10', '1', '2', 'REUSED');
ROLLBACK TO before_delete;
SELECT count(*) FROM gql.walk('native', '1', 3);
WITH inserted AS MATERIALIZED (
    SELECT gql.create_edge('native', '1', '3', 'SAME_COMMAND') AS id
)
SELECT count(*) AS statement_snapshot
FROM inserted CROSS JOIN LATERAL gql.walk(
    'native', CASE WHEN inserted.id IS NOT NULL THEN '1'::gql.graphid END, 1
) AS w WHERE depth = 1;
SELECT count(*) AS later_command FROM gql.walk('native', '1', 1) WHERE depth = 1;
ROLLBACK;
SELECT count(*) FROM gql.walk('native', '1', 3);

BEGIN;
SAVEPOINT reserve_in_child;
INSERT INTO native._ids (kind) VALUES ('n') RETURNING id;
RELEASE SAVEPOINT reserve_in_child;
INSERT INTO native.nodes (id) VALUES ('16');
SELECT gql.delete_node('native', '16');
INSERT INTO native.nodes (id) VALUES ('16');
SELECT id FROM gql.nodes('native') WHERE id = '16';
ROLLBACK;

SELECT gql.set_properties('native', '1', jsonb_build_object(
    'value', (SELECT string_agg(md5(i::text), '') FROM generate_series(1, 3000) AS i),
    'nullable', NULL));
SELECT length(properties->>'value'), properties ? 'nullable', properties ? 'missing'
FROM gql.nodes('native') WHERE id = '1';
CREATE INDEX property_gin ON native.nodes USING gin (properties);
VACUUM (FREEZE, ANALYZE) native.nodes;
VACUUM (FREEZE, ANALYZE) native.edges;
REINDEX TABLE native.nodes;
REINDEX TABLE native.edges;
CLUSTER native.edges USING outgoing;
VACUUM (FREEZE, ANALYZE) native.edges;
SET enable_seqscan = off;
EXPLAIN (COSTS OFF) SELECT id, target FROM native.edges WHERE source = '1' ORDER BY id;
SELECT count(*) FROM gql.walk('native', '1', 3);
RESET enable_seqscan;
ALTER TABLE native.nodes ADD COLUMN maintenance_test integer DEFAULT 1;
ALTER TABLE native.nodes DROP COLUMN properties CASCADE;
SELECT gql.set_properties('native', '14', jsonb_build_object('weight', 5));
SELECT properties FROM gql.edges('native') WHERE id = '14';

BEGIN;
SELECT gql.create_graph('rolled_back');
ROLLBACK;
SELECT count(*) FROM gql.graphs WHERE graph_name = 'rolled_back';
ALTER SCHEMA second RENAME TO renamed;
SELECT graph_name FROM gql.graphs ORDER BY graph_name;
SELECT gql.create_node('renamed');
SELECT gql.delete_node('renamed', '5'), gql.delete_node('renamed', '99');
INSERT INTO renamed.nodes (id) VALUES ('5');
SELECT gql.set_properties('renamed', '5', jsonb_build_object());
SELECT gql.create_node('renamed');
SELECT setval('renamed.id_seq', 9223372036854775806);
SELECT gql.create_node('renamed');
SELECT gql.create_node('renamed');
SELECT gql.create_graph('quoted"; --');
SELECT gql.create_node('quoted"; --');
SELECT gql.create_edge('quoted"; --', '1', '1', $label$'; DROP SCHEMA native CASCADE; --$label$);
SELECT label FROM gql.edges('quoted"; --');
SELECT count(*) FROM gql.walk('native', '1', 3);
SELECT gql.drop_graph('quoted"; --');
SELECT gql.drop_graph('renamed');
SELECT gql.drop_graph('native');
DROP SCHEMA gql_reference CASCADE;
\set ECHO none
\set ON_ERROR_STOP 1
SET plpgsql.check_asserts = on;
DO $stored_ids$
DECLARE
    origin gql.graphid;
    destination gql.graphid;
    edge_id gql.graphid;
BEGIN
    PERFORM gql.create_graph('wire_id_storage');
    origin := gql.create_node('wire_id_storage');
    PERFORM setval('wire_id_storage.id_seq', 72623859790382855);
    destination := gql.create_node('wire_id_storage');
    PERFORM setval('wire_id_storage.id_seq', 9223372036854775806);
    edge_id := gql.create_edge('wire_id_storage', origin, destination, 'WIRE');

    ASSERT (SELECT ARRAY[source::bigint, id::bigint, target::bigint]
            FROM wire_id_storage.edges WHERE id = edge_id)
        = ARRAY[1,9223372036854775807,72623859790382856]::bigint[],
        'stored edge identifiers retain each network-order lane';
    ASSERT (SELECT ARRAY[s::bigint, e::bigint, d::bigint]
            FROM gql.query('wire_id_storage',
                'MATCH (s)-[e:WIRE]->(d) RETURN GRAPH_ID(s), GRAPH_ID(e), GRAPH_ID(d)')
                AS q(s gql.graphid, e gql.graphid, d gql.graphid))
        = ARRAY[1,9223372036854775807,72623859790382856]::bigint[],
        'MATCH retains the wide identifier and endpoint order';
    PERFORM gql.drop_graph('wire_id_storage');
END $stored_ids$;
SELECT 'stored graph ID checks passed';

-- The append-only ID registry grows even if the live graph stays small.
-- Check the maintenance policy and integrity across a statistics refresh
-- without depending on elapsed time, autoanalyze timing or the chosen plan.
DO $$
BEGIN
    PERFORM gql.create_graph('registry_growth');
    ASSERT (SELECT array_agg(relname::text)
            FROM pg_class WHERE relnamespace = 'registry_growth'::regnamespace
            AND 'autovacuum_analyze_threshold=1000' = ANY(reloptions)) = ARRAY['_ids'];
    PERFORM gql.create_node('registry_growth') FROM generate_series(1, 2);
END;
$$;
ANALYZE registry_growth._ids;
DO $$
DECLARE
    node_id gql.graphid;
    edge_id gql.graphid;
BEGIN
    -- Grow past the threshold cheaply, then exercise both ID foreign keys.
    INSERT INTO registry_growth._ids (kind) SELECT 'n' FROM generate_series(1, 1024);
    FOR i IN 1..8 LOOP
        node_id := gql.create_node('registry_growth');
        edge_id := gql.create_edge('registry_growth', '1', node_id, 'LINK');
        ASSERT gql.delete_edge('registry_growth', edge_id);
        ASSERT gql.delete_node('registry_growth', node_id);
    END LOOP;
END;
$$;
ANALYZE registry_growth._ids;
DO $$
DECLARE
    reserved gql.graphid;
BEGIN
    ASSERT (SELECT count(*) FROM registry_growth._ids) = 1042;
    ASSERT (SELECT count(*) FROM registry_growth.nodes) = 2;
    ASSERT NOT EXISTS (SELECT FROM registry_growth.edges);
    ASSERT (SELECT count(DISTINCT conrelid) FROM pg_constraint
            WHERE contype = 'f' AND convalidated AND confrelid = 'registry_growth._ids'::regclass
            AND conrelid IN ('registry_growth.nodes'::regclass, 'registry_growth.edges'::regclass)
            AND cardinality(confkey) = 2) = 2;
    BEGIN
        INSERT INTO registry_growth.nodes (id) VALUES ('1027');
        RAISE EXCEPTION 'reused a deleted node ID after ANALYZE';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;
    INSERT INTO registry_growth._ids (kind) VALUES ('e') RETURNING id INTO reserved;
    BEGIN
        INSERT INTO registry_growth.nodes (id) VALUES (reserved);
        RAISE EXCEPTION 'used a fresh edge reservation for a node';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;
    INSERT INTO registry_growth.edges (id, source, target, label) VALUES (reserved, '1', '2', 'LINK');
    ASSERT gql.create_node('registry_growth') > reserved;
    PERFORM gql.drop_graph('registry_growth');
END;
$$;
RESET plpgsql.check_asserts;
SELECT 'registry growth checks passed';
\set ON_ERROR_STOP 0
\set ECHO all
RESET search_path;
DROP EXTENSION pg_gql;
