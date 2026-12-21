-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
CREATE FUNCTION pg_temp.shortest_cut() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_shortest_cut' LANGUAGE C;
DO $shortest_cut$
DECLARE g constant text := 'shortest_cut_fixture';
BEGIN
    ASSERT pg_temp.shortest_cut();
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g, '{}'::jsonb) FROM generate_series(1,3);
    PERFORM gql.create_edge(g, '1', '2', 'STEP');
    PERFORM gql.create_edge(g, '2', '3', 'STEP');
    ASSERT ARRAY(SELECT hops FROM gql.query(g,
        'MATCH ANY SHORTEST WALK p = (a)-[:STEP]->{1,2}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3 RETURN PATH_LENGTH(p)') AS t(hops int)) = ARRAY[2];
    PERFORM gql.drop_graph(g);
END $shortest_cut$;
DROP EXTENSION pg_gql;
SELECT 'shortest cut checks passed';
