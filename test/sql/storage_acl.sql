-- SPDX-License-Identifier: MIT

\pset format unaligned
\pset tuples_only on
\set VERBOSITY sqlstate
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
CREATE ROLE gql_graph_owner;
CREATE ROLE gql_graph_reader;
CREATE ROLE gql_graph_writer;
SELECT format('GRANT CREATE ON DATABASE %I TO gql_graph_owner', current_database()) \gexec
GRANT USAGE ON SCHEMA gql TO gql_graph_owner, gql_graph_reader, gql_graph_writer;
SET ROLE gql_graph_owner;
CREATE DOMAIN pg_temp.text AS pg_catalog.text CHECK (VALUE = 'not graph text');
SET search_path = pg_temp, public;
SELECT gql.create_graph('private_graph');
SELECT gql.create_node('private_graph') FROM generate_series(1, 2);
SELECT gql.create_edge('private_graph', '1', '2', 'LINK');
SET ROLE gql_graph_reader;
SELECT graph_name, owner FROM gql.graphs WHERE graph_name = 'private_graph';
SELECT * FROM gql.walk('private_graph', '1', 1);
DO $$
BEGIN
    BEGIN
        PERFORM * FROM gql.query('private_graph', 'MATCH (n) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'GQL bypassed missing schema privileges';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
SET ROLE gql_graph_owner;
GRANT USAGE ON SCHEMA private_graph TO gql_graph_reader, gql_graph_writer;
GRANT SELECT ON private_graph._graph, private_graph.nodes, private_graph.edges
    TO gql_graph_reader, gql_graph_writer;
GRANT SELECT ON private_graph._ids TO gql_graph_writer;
GRANT INSERT ON private_graph._ids, private_graph.nodes, private_graph.edges TO gql_graph_writer;
GRANT UPDATE (properties) ON private_graph.nodes, private_graph.edges TO gql_graph_writer;
GRANT UPDATE (id) ON private_graph.nodes TO gql_graph_writer;
GRANT DELETE ON private_graph.nodes, private_graph.edges TO gql_graph_writer;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA private_graph TO gql_graph_writer;
SET ROLE gql_graph_reader;
SELECT depth, node_id FROM gql.walk('private_graph', '1', 1) ORDER BY depth;
DO $$
BEGIN
    ASSERT (SELECT count(*) FROM gql.query('private_graph',
        'MATCH (n) RETURN GRAPH_ID(n)') AS t(id gql.graphid)) = 2;
    ASSERT (SELECT (node).id::bigint = 2 AND (node).properties = '{}'::jsonb
            FROM gql.query('private_graph', 'MATCH ()-[]->{1}(n) RETURN n')
            AS t(node gql.node_value)), 'element projection needs no private storage access';
END;
$$;
SELECT gql.create_node('private_graph');
SELECT gql.drop_graph('private_graph');
CREATE TABLE gql.unauthorized (id integer);
SET ROLE gql_graph_writer;
SELECT gql.create_node('private_graph', jsonb_build_object('name', 'writer'));
SELECT gql.create_edge('private_graph', '2', '1', 'REVERSE');
SELECT gql.set_properties('private_graph', '4', jsonb_build_object('updated', true));
SELECT gql.delete_edge('private_graph', '5'), gql.delete_node('private_graph', '4');
DELETE FROM private_graph._ids;
DELETE FROM private_graph._graph;
UPDATE private_graph.nodes SET id = '6' WHERE id OPERATOR(gql.=) '1';
SET ROLE gql_graph_owner;
REVOKE SELECT ON private_graph.nodes FROM gql_graph_reader;
SET ROLE gql_graph_reader;
SELECT * FROM gql.walk('private_graph', '1', 1);
DO $$
BEGIN
    BEGIN
        PERFORM * FROM gql.query('private_graph', 'MATCH (n) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'GQL retained revoked table privileges';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
SET ROLE gql_graph_owner;
GRANT SELECT ON private_graph.nodes TO gql_graph_reader;
ALTER TABLE private_graph.nodes ENABLE ROW LEVEL SECURITY;
SET ROLE gql_graph_reader;
SELECT * FROM gql.walk('private_graph', '1', 1);
SET ROLE gql_graph_owner;
SELECT * FROM gql.walk('private_graph', '1', 1);
ALTER TABLE private_graph.nodes DISABLE ROW LEVEL SECURITY;
SELECT count(*) FROM gql.walk('private_graph', '1', 1);
SELECT gql.drop_graph('private_graph');
DROP DOMAIN pg_temp.text;
RESET ROLE;
REVOKE ALL ON SCHEMA gql FROM gql_graph_owner, gql_graph_reader, gql_graph_writer;
SELECT format('REVOKE CREATE ON DATABASE %I FROM gql_graph_owner', current_database()) \gexec
DROP ROLE gql_graph_owner;
DROP ROLE gql_graph_reader;
DROP ROLE gql_graph_writer;
DROP EXTENSION pg_gql;
