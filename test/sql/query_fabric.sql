-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
DO $$
DECLARE g constant text := 'fabric_profile';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM FROM gql.execute(g, 'INSERT (:Entry {threshold:8}), (:Relay {threshold:9}), (:Exit {threshold:10})')
        AS t(n bigint);
    PERFORM gql.create_edge(g, '1', '3', 'STEP', '{"cost":2}');
    PERFORM gql.create_edge(g, '1', '2', 'STEP', '{"cost":6}');
    PERFORM gql.create_edge(g, '2', '3', 'STEP', '{"cost":7}');
    PERFORM gql.create_edge(g, '3', '1', 'STEP', '{"cost":8}');
    PERFORM gql.create_edge(g, '1', '3', 'BAD', '{"cost":[9]}');
END;
$$;
SET pg_gql.fabric_compatibility = on;
DO $$
DECLARE
    g constant text := 'fabric_profile';
    paths constant text := 'MATCH p = ALL SIMPLE (a:Entry)-[e:STEP]->+(:Exit)';
    single_hop constant text := 'MATCH p = ANY SHORTEST WALK (:Entry)-[e:STEP]->{1,3}(:Exit)';
    rejected text;
    diagnostic text;
BEGIN
    ASSERT (SELECT cost = '6'::jsonb FROM gql.query(g,
        'MATCH ANY SHORTEST (a:Entry)-[e:STEP WHERE e.cost >= a.threshold - $margin]->(:Relay)
         RETURN e.cost', '{"margin":2}') AS t(cost jsonb));
    ASSERT (SELECT cost = '7'::jsonb FROM gql.query(g,
        'MATCH ANY SHORTEST (:Relay)-[e:STEP WHERE e.cost = x.threshold - 1]->(:Exit), (x:Entry)
         RETURN e.cost') AS t(cost jsonb));
    ASSERT (SELECT hops = 2 AND cardinality((p).edges) = 2 FROM gql.query(g,
        'MATCH p = ANY SHORTEST WALK (:Entry)-[e:STEP WHERE e.cost >= 6]->{1,3}(:Exit)
         RETURN PATH_LENGTH(p), p') AS t(hops int,p gql.path_value));
    ASSERT (SELECT hops = 2 FROM gql.query(g,
        'MATCH p = ANY SHORTEST TRAIL (:Entry)
         ((x)-[e:STEP WHERE e.cost >= x.threshold - 2 AND e.cost >= y.threshold - 3]->(y))+
         (:Exit) RETURN PATH_LENGTH(p)') AS t(hops int));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (:Entry)-[e:BAD WHERE e.cost >= 6]->(:Exit) RETURN e.cost') AS t(cost jsonb));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, single_hop ||
        ' FILTER SUM(e.cost) >= 6 RETURN PATH_LENGTH(p)') AS t(hops int)),
        'FILTER must not replace a rejected shortest path with a longer path';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, single_hop ||
        ' FILTER ALL(step IN e WHERE step.cost >= 6) RETURN PATH_LENGTH(p)') AS t(hops int));
    ASSERT (SELECT hops = 2 FROM gql.query(g, single_hop ||
        ' WHERE ALL(step IN e WHERE step.cost >= 6) RETURN PATH_LENGTH(p)') AS t(hops int)),
        'the Fabric-compatible single-term MATCH WHERE ALL qualifies shortest candidates';
    ASSERT (SELECT hops = 0 FROM gql.query(g,
        'MATCH p = ACYCLIC (:Entry)-[e:STEP]->*(:Entry)
         FILTER ALL(step IN e WHERE step.cost >= 6) RETURN PATH_LENGTH(p)') AS t(hops int)),
        'all hops of an empty path satisfy the filter';

    ASSERT ARRAY(SELECT hops FROM gql.query(g,
        'MATCH p = ACYCLIC (:Entry)-[:STEP]->*(:Entry) RETURN PATH_LENGTH(p)') AS t(hops int)) = ARRAY[0];
    ASSERT ARRAY(SELECT hops FROM gql.query(g, paths || ' RETURN PATH_LENGTH(p)')
        AS t(hops int) ORDER BY hops) = ARRAY[1,2];
    ASSERT ARRAY(SELECT hops FROM gql.query(g,
        'MATCH p = TRAIL (:Entry)-[:STEP]->{2,}() RETURN PATH_LENGTH(p)')
        AS t(hops int) ORDER BY hops) = ARRAY[2,2,3,3,4,4];
    ASSERT (SELECT hops = 1 AND cardinality((p).edges) = 1 FROM gql.query(g,
        'MATCH p = ANY SHORTEST TRAIL (:Entry)-[:STEP]->{,}(:Exit) RETURN PATH_LENGTH(p), p')
        AS t(hops int,p gql.path_value));

    ASSERT ARRAY(SELECT format('%s:%s:%s', n, total, costs)
        FROM gql.query(g, paths || ' RETURN COUNT(e), SUM(e.cost), e.cost')
        AS t(n bigint,total numeric,costs jsonb[]) ORDER BY n) = ARRAY['1:2:{2}','2:13:{6,7}'];
    ASSERT (SELECT n = 0 AND total IS NULL AND cardinality(costs) = 0 FROM gql.query(g,
        'MATCH ACYCLIC (:Entry)-[e:STEP]->*(:Entry) RETURN COUNT(e), SUM(e.cost), e.cost')
        AS t(n bigint,total numeric,costs jsonb[]));
    ASSERT (SELECT 1 = least_count FROM gql.query(g, paths || ' RETURN MIN(COUNT(e))')
        AS t(least_count bigint));
    ASSERT (SELECT hops = 2 FROM gql.query(g, paths ||
        ' FILTER SUM(e.cost) > 2 RETURN PATH_LENGTH(p)') AS t(hops int));
    ASSERT ARRAY(SELECT total FROM gql.query(g, paths ||
        ' CALL { FOR step IN e RETURN SUM(step.cost + a.threshold) AS adjusted }
          RETURN PATH_LENGTH(p), adjusted ORDER BY adjusted') AS t(hops int,total numeric)
        ORDER BY hops) = ARRAY[10,29]::numeric[];
    ASSERT (SELECT adjusted IS NULL FROM gql.query(g,
        'MATCH ACYCLIC (a:Entry)-[e:STEP]->*(:Entry)
         CALL { FOR step IN e RETURN SUM(step.cost + a.threshold) AS adjusted }
         RETURN adjusted') AS t(adjusted numeric));
    BEGIN
        PERFORM FROM gql.query(g, paths ||
            ' CALL { FOR step IN a RETURN SUM(step.threshold) AS adjusted } RETURN adjusted')
            AS t(adjusted numeric);
        RAISE EXCEPTION 'FOR accepted a singleton source';
    EXCEPTION WHEN datatype_mismatch THEN
        ASSERT strpos(SQLERRM, 'FOR requires a flat GQL group') > 0;
    END;

    FOR rejected, diagnostic IN VALUES
        ('MATCH TRAIL (a:Entry)-[e:STEP WHERE e.cost >= a.threshold - 2]->+(:Exit) RETURN COUNT(e)',
         'outside the quantified predicate'),
        ('MATCH ANY SHORTEST WALK (:Entry)-[e:STEP WHERE e.cost = b.threshold]->{1,3}(b:Exit) RETURN COUNT(e)',
         'outside the quantified predicate'),
        ('MATCH (:Entry)-[e:STEP WHERE e.cost = x.threshold]->{1,3}(:Exit), (x:Relay) RETURN COUNT(e)',
         'outside the quantified predicate'),
        ('MATCH (a:Entry) ((x)-[e:STEP WHERE e.cost = a.threshold]->(y)){1,3} (:Exit) RETURN COUNT(e)',
         'outside the quantified predicate'),
        ('MATCH (:Entry) ((x)-[e:STEP WHERE e.cost = z.threshold]->(y)){1,3} (:Exit), (z:Relay) RETURN COUNT(e)',
         'outside the quantified predicate'),
        ('MATCH (:Entry) (()-[:STEP]->()-[h:STEP]->()){1,2} (:Exit) RETURN COUNT(h)',
         'requires exactly one unquantified edge'),
        (single_hop || ' FILTER ALL(step IN e WHERE e.cost >= 6) RETURN PATH_LENGTH(p)',
         'ALL predicate can reference only its iteration variable'),
        ('MATCH ALL WALK (:Entry)-[e:STEP]->+(:Exit) RETURN COUNT(e)', 'unbounded unrestricted WALK'),
        ('MATCH ANY SHORTEST WALK (:Entry)-[e:STEP]->+(:Exit) RETURN COUNT(e)', 'unbounded unrestricted WALK')
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, rejected) AS t(n bigint);
            RAISE EXCEPTION 'expected unsupported GQL: %', rejected;
        EXCEPTION WHEN feature_not_supported THEN
            ASSERT strpos(SQLERRM, diagnostic) > 0, SQLERRM;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (:Entry)-[e:STEP WHERE e.cost = missing.threshold]->{1,3}(:Exit) RETURN COUNT(e)')
            AS t(n bigint);
        RAISE EXCEPTION 'undefined variable accepted';
    EXCEPTION WHEN undefined_column THEN
        ASSERT strpos(SQLERRM, '"missing"') > 0;
    END;
    FOREACH rejected IN ARRAY ARRAY[
        paths || ' RETURN e.cost * 2',
        paths || ' RETURN SUM(e.cost + a.threshold)',
        paths || ' FILTER SUM(e.cost * 2) > 2 RETURN PATH_LENGTH(p)',
        'MATCH (:Entry) ((x)-[e:STEP]->(y)){1,3} (:Exit) RETURN SUM(e.cost + x.threshold)',
        paths || ', (:Entry)-[f:STEP]->{1,3}(:Relay) RETURN e.cost + f.cost',
        paths || ' CALL { FOR step IN e RETURN SUM(step.cost + e.cost) AS adjusted } RETURN adjusted'
    ] LOOP
        BEGIN
            PERFORM FROM gql.query(g, rejected) AS t(n numeric);
            RAISE EXCEPTION 'expected group-list error: %', rejected;
        EXCEPTION WHEN datatype_mismatch THEN
            ASSERT strpos(SQLERRM, 'list, not a scalar') > 0, SQLERRM;
        END;
    END LOOP;
    FOREACH rejected IN ARRAY ARRAY[
        'INSERT (:Unwanted)',
        'INSERT ()-[:Unwanted]->()',
        'INSERT ()-[:Unwanted]-()',
        'MATCH (n:Entry) SET n.threshold = 0',
        'MATCH (n:Entry) SET n = {}',
        'MATCH (n:Entry) REMOVE n.threshold',
        'MATCH (n:Entry) DETACH DELETE n'
    ] LOOP
        BEGIN
            PERFORM FROM gql.execute(g, rejected) AS t(n bigint);
            RAISE EXCEPTION 'compatibility mode allowed a mutation: %', rejected;
        EXCEPTION WHEN feature_not_supported THEN
            ASSERT strpos(SQLERRM, 'GQL mutations are disabled') > 0, SQLERRM;
        END;
    END LOOP;
    ASSERT (SELECT count(*) FROM gql.nodes(g)) = 3 AND (SELECT count(*) FROM gql.edges(g)) = 5;
    ASSERT (SELECT properties->'threshold' = '8'::jsonb FROM gql.nodes(g) WHERE id OPERATOR(gql.=) '1');
    PERFORM gql.create_node(g);
END;
$$;
CREATE ROLE gql_fabric_reader;
GRANT USAGE ON SCHEMA gql, fabric_profile TO gql_fabric_reader;
GRANT SELECT ON fabric_profile._graph, fabric_profile.nodes, fabric_profile.edges TO gql_fabric_reader;
ALTER TABLE fabric_profile.edges ENABLE ROW LEVEL SECURITY;
CREATE POLICY no_direct_hop ON fabric_profile.edges TO gql_fabric_reader
    USING (source OPERATOR(gql.<>) '1' OR target OPERATOR(gql.<>) '3');
SET ROLE gql_fabric_reader;
DO $$
BEGIN
    ASSERT (SELECT hops = 2 AND total = 29 FROM gql.query('fabric_profile',
        'MATCH p = ANY SHORTEST WALK (a:Entry)-[e:STEP|BAD]->{1,3}(:Exit)
         CALL { FOR step IN e RETURN SUM(step.cost + a.threshold) AS adjusted }
         RETURN PATH_LENGTH(p), adjusted') AS t(hops int,total numeric)),
        'the projected aggregate and shortest selector must use only visible edges';
END;
$$;
RESET ROLE;
RESET pg_gql.fabric_compatibility;
DO $$
DECLARE g constant text := 'fabric_profile';
BEGIN
    ASSERT (SELECT hops = 1 FROM gql.query(g,
        'MATCH p = ANY SHORTEST WALK (:Entry)-[:STEP]->+(:Exit) RETURN PATH_LENGTH(p)')
        AS t(hops int));
    ASSERT (SELECT cost = ARRAY[4]::numeric[] FROM gql.query(g,
        'MATCH (:Entry)-[e:STEP]->{1}(:Exit) RETURN e.cost * 2') AS t(cost numeric[]));
    ASSERT (SELECT value = '9'::jsonb FROM gql.execute(g,
        'MATCH (n:Entry) SET n.threshold = 9 RETURN n.threshold') AS t(value jsonb));
    PERFORM gql.drop_graph(g);
END;
$$;
REVOKE USAGE ON SCHEMA gql FROM gql_fabric_reader;
DROP ROLE gql_fabric_reader;
DROP EXTENSION pg_gql;
SELECT 'fabric compatibility profile ok';
