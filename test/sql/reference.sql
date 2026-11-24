-- SPDX-License-Identifier: MIT

\pset format unaligned
\pset tuples_only on
CREATE EXTENSION pg_gql;
\set ECHO none
\set ON_ERROR_STOP 1
\i test/reference/graph.sql
\set ON_ERROR_STOP 0
\set ECHO all
SET search_path = pg_catalog, gql_reference, gql;

INSERT INTO gql_reference.graphs VALUES (1, 'one'), (2, 'two');
INSERT INTO gql_reference.nodes (graph_id, id)
VALUES (1, '1'), (1, '2'), (1, '3'), (2, '1'), (2, '4');
INSERT INTO gql_reference.edges (graph_id, id, source, target, label)
VALUES (1, '10', '1', '2', 'LINK'),
       (1, '11', '1', '2', 'LINK'),
       (1, '12', '2', '3', 'LINK'),
       (1, '13', '1', '1', 'LOOP'),
       (1, '14', '3', '1', 'LINK');

SELECT depth, node_id, edge_ids
FROM gql_reference.walk(1, '1', 3) ORDER BY depth, edge_ids;
SELECT depth, node_id, edge_ids
FROM gql_reference.walk(1, '1', 1, 'in') ORDER BY depth, edge_ids;
SELECT depth, node_id, edge_ids FROM gql_reference.walk(2, '1', 3);
SELECT count(*) AS missing_start FROM gql_reference.walk(1, '4', 3);
SELECT count(*) AS edge_is_not_a_node FROM gql_reference.walk(1, '10', 1);
SELECT * FROM gql_reference.walk(1, '1', 4);
SELECT * FROM gql_reference.walk(1, '1', 1, 'both');
SELECT * FROM gql_reference.walk(1, '1', NULL);
SELECT * FROM gql_reference.walk(0, '1', 1);

INSERT INTO gql_reference.edges (graph_id, id, source, target, label)
VALUES (1, '15', '1', '4', 'CROSS_GRAPH');
INSERT INTO gql_reference.edges (graph_id, id, source, target, label)
VALUES (1, '15', '10', '1', 'EDGE_ENDPOINT');
INSERT INTO gql_reference.edges (graph_id, id, source, target, label)
VALUES (1, '1', '1', '2', 'ID_COLLISION');
UPDATE gql_reference.edges SET target = '3' WHERE graph_id = 1 AND id = '10';
UPDATE gql_reference.nodes SET id = '5' WHERE graph_id = 2 AND id = '4';
DELETE FROM gql_reference.nodes WHERE graph_id = 1 AND id = '2';
DELETE FROM gql_reference.graphs WHERE graph_id = 1;

BEGIN;
SAVEPOINT before_delete;
DELETE FROM gql_reference.edges WHERE graph_id = 1 AND id = '10';
SELECT edge_ids FROM gql_reference.walk(1, '1', 1) ORDER BY edge_ids;
ROLLBACK TO before_delete;
SELECT edge_ids FROM gql_reference.walk(1, '1', 1) ORDER BY edge_ids;
UPDATE gql_reference.nodes SET properties = '{"city":"Tokyo","nullable":null}'
WHERE graph_id = 1 AND id = '1';
SELECT properties->>'city', properties ? 'nullable', properties ? 'missing'
FROM gql_reference.nodes WHERE graph_id = 1 AND id = '1';
ROLLBACK;
SELECT properties FROM gql_reference.nodes WHERE graph_id = 1 AND id = '1';

BEGIN;
DELETE FROM gql_reference.edges WHERE graph_id = 1 AND (source = '1' OR target = '1');
DELETE FROM gql_reference.nodes WHERE graph_id = 1 AND id = '1';
SELECT count(*) AS deleted_start FROM gql_reference.walk(1, '1', 3);
ROLLBACK;
SELECT count(*) AS restored_walks FROM gql_reference.walk(1, '1', 3);

SET client_min_messages = warning;
DROP SCHEMA gql_reference CASCADE;
RESET search_path;
DROP EXTENSION pg_gql;
