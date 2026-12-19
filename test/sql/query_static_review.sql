-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;

-- Keep optional comparison operands, row counts and repeated subpaths distinct.
DO $planner$
DECLARE
    statement text;
BEGIN
    PERFORM gql.request('CREATE GRAPH planner_review ANY');
    PERFORM gql.request('USE planner_review INSERT (:S {i:1})-[:R {x:5}]->(:M {i:2})-[:R {x:7}]->(:T {i:3})');

    ASSERT (SELECT rows_seen = 1 AND present = 1 AND absent = 0 FROM gql.request(
        'USE planner_review MATCH (n:S)-[e:R]->(m)
         RETURN COUNT(*) AS rows_seen, COUNT(COALESCE(n,NULL)) AS present,
                COUNT(NULLIF(n,n)) AS absent')
        AS t(rows_seen bigint, present bigint, absent bigint));
    ASSERT (SELECT v = 0 FROM gql.request(
        'USE planner_review MATCH (n:Missing) RETURN COUNT(*) AS v GROUP BY ()') AS t(v bigint));

    -- Cross the scalar compilation threshold and exercise both unit-set encodings.
    statement := 'USE planner_review MATCH (n:S) RETURN CASE ' ||
        repeat('WHEN COUNT(*) = 0 THEN 1 WHEN SUM(2) = 3 THEN 2 ', 270) ||
        'WHEN COUNT(*) = 1 THEN 7 ELSE 0 END AS v';
    ASSERT (SELECT v = 7 FROM gql.request(statement) AS t(v numeric));

    ASSERT ARRAY(SELECT v FROM gql.request(
        'SELECT CAST(a.i AS INT) AS v FROM { SELECT n AS a FROM planner_review MATCH (n) }
         WHERE a.i > 1 ORDER BY v DESC') AS t(v integer)) = ARRAY[3,2];
    ASSERT (SELECT d = 2 FROM gql.request(
        'USE planner_review MATCH p = (a:S)-[e:R]->{1,2}(b:T)
         WHERE COUNT(e.x) = PATH_LENGTH(p) RETURN PATH_LENGTH(p) AS d') AS t(d integer));
    ASSERT (SELECT d = 2 FROM gql.request(
        'USE planner_review MATCH p = (:S) ((leg = ()-[:R]->() WHERE PATH_LENGTH(leg) = 1){1}){2} (:T)
         RETURN PATH_LENGTH(p) AS d') AS t(d integer));
    PERFORM gql.request('DROP GRAPH planner_review');
END
$planner$;

-- Exercise the two HAVING paths, compound results and optional path expansion.
DO $plan_tail$
DECLARE
    args gql.parameter[];
BEGIN
    SET LOCAL pg_gql.legacy_select_grouping = off;
    PERFORM gql.request('CREATE GRAPH review_plan_tail ANY');
    PERFORM gql.request('USE review_plan_tail INSERT
        (:S {i:1})-[:R {x:1}]->(:M {i:2})-[:R {x:2}]->(:T {i:3})');
    ASSERT ARRAY(SELECT v FROM gql.request(
        'SELECT COUNT(*) AS v FROM review_plan_tail MATCH (n)
         HAVING n.i > 1 AND COUNT(n.i) = 1') AS t(v bigint)) = ARRAY[1,1]::bigint[];
    ASSERT ARRAY(SELECT v FROM gql.request(
        'SELECT SUM(CAST(n.i AS INT))+1 AS v FROM review_plan_tail MATCH (n)
         GROUP BY n HAVING COUNT(*)+1=2 ORDER BY v DESC OFFSET 1 LIMIT 2')
        AS t(v numeric)) = ARRAY[3,2]::numeric[];
    ASSERT (SELECT array_agg(w ORDER BY v) = ARRAY['[2]'::jsonb,NULL] FROM gql.request(
        'USE review_plan_tail MATCH (a:S)-[e:R]->{1,2}(b)
         OPTIONAL MATCH (b)-[f:R]->{1,2}(c) WHERE c.i=3
         RETURN COLLECT_LIST(e.x) AS v, COLLECT_LIST(f.x) AS w') AS t(v jsonb,w jsonb));
    ASSERT (SELECT x='42'::jsonb FROM gql.query('review_plan_tail',
        'MATCH (n:Missing) RETURN 7 AS x OTHERWISE RETURN 42 AS x') AS t(x jsonb));
    ASSERT (SELECT x='7'::jsonb FROM gql.query('review_plan_tail',
        'MATCH (n:S) RETURN 7 AS x OTHERWISE RETURN 42 AS x') AS t(x jsonb));
    ASSERT ARRAY(SELECT x FROM gql.request(
        'RETURN 7 AS x UNION ALL RETURN 7 AS x EXCEPT ALL RETURN 7 AS x') AS t(x numeric))
        = ARRAY[7]::numeric[];

    -- Check the stored relationship and both endpoint shapes.
    SELECT ARRAY[ROW('e',gql.pack_edge_reference('review_plan_tail',id))::gql.parameter]
        INTO STRICT args FROM review_plan_tail.edges ORDER BY id LIMIT 1;
    ASSERT (SELECT v FROM gql.request(
        'RETURN $e IS TYPED (:S {i INT})-[:R {x INT}]->(:M {i INT}) AS v',
        args) AS t(v boolean));
    ASSERT (SELECT NOT v FROM gql.request(
        'RETURN $e IS TYPED (:S {i INT})-[:R {x INT}]->(:T {i INT}) AS v',
        args) AS t(v boolean));
    ASSERT (SELECT v FROM gql.request(
        'LET x TYPED LIST<FLOAT> = [2,3] RETURN x IS TYPED LIST<FLOAT> AS v') AS t(v boolean));
    ASSERT (SELECT v FROM gql.request(
        'LET x TYPED INT8|INT16 = 257 RETURN x IS TYPED INT AS v') AS t(v boolean));
    ASSERT (SELECT v=2.25 FROM gql.request(
        'RETURN AVG(2.25' || repeat('*1', 257) || ') AS v') AS t(v numeric));
    PERFORM gql.request('DROP GRAPH review_plan_tail');
END $plan_tail$;

-- Catalog locks, standalone constraints and MATCH-dependent INSERT bindings.
DO $$
DECLARE
    args gql.parameter[];
    code bytea;
BEGIN
    PERFORM gql.execute_ddl('CREATE GRAPH TYPE review_qt { (:P) }');
    PERFORM gql.execute_ddl('CREATE GRAPH review_qtyped TYPED review_qt');
    ASSERT (SELECT id = '1' FROM gql.execute('review_qtyped',
        'INSERT (n:P) RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    PERFORM gql.execute_ddl('DROP GRAPH review_qtyped');
    PERFORM gql.execute_ddl('DROP GRAPH TYPE review_qt');

    PERFORM gql.request('CREATE GRAPH review_q ANY');
    PERFORM gql.request('USE review_q INSERT (:P {x:1})-[:E {i:1}]->(:Q {x:2})');
    SELECT ARRAY[ROW('n',gql.pack_node_reference('review_q',n.id))::gql.parameter,
                 ROW('e',gql.pack_edge_reference('review_q',e.id))::gql.parameter]
      INTO STRICT args FROM review_q.nodes n CROSS JOIN review_q.edges e WHERE 'P'=ANY(n.labels);
    ASSERT (SELECT v FROM gql.request(
        'RETURN $n IS TYPED NODE LABEL P {x INT} AND $e IS TYPED (:P {x INT})-[:E {i INT}]->(:Q {x INT}) AS v',
        args) AS t(v boolean));

    PERFORM gql.request('USE review_q MATCH (a:P),(b:Q) INSERT (b)-[:R]->(a)');
    ASSERT (SELECT count(*)=2 FROM review_q.edges);
    PERFORM gql.request('USE review_q MATCH (a:Missing) INSERT (a)-[:R]->(a)');
    ASSERT (SELECT count(*)=2 FROM review_q.edges);

    -- Boundary names alias the same node and preserve both filters.
    ASSERT (SELECT same_id FROM gql.query('review_q',
        'MATCH (a:P WHERE a.x=1)(b:P WHERE b.x=1) RETURN GRAPH_ID(a)=GRAPH_ID(b) AS same_id')
        AS t(same_id boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.query('review_q',
        'MATCH (a:P WHERE a.x=2)(b:P WHERE b.x=1) RETURN GRAPH_ID(b)') AS t(id gql.graphid));

    -- Request-level aliases resolve against earlier edits in the same batch.
    PERFORM gql.request('SESSION SET GRAPH review_q SESSION SET GRAPH $g = CURRENT_GRAPH SESSION SET GRAPH $h = $g');
    PERFORM gql.request('SESSION SET TABLE $t = TABLE { RETURN 1 AS x }');
    PERFORM gql.request('SESSION SET TABLE $u = $t SESSION SET GRAPH $h');
    ASSERT (SELECT g = '"review_q"'::jsonb AND v = '[{"x":1}]'::jsonb
        FROM gql.request('RETURN CURRENT_GRAPH AS g, TABLE $u AS v') AS t(g jsonb,v jsonb));
    PERFORM gql.request('SESSION RESET ALL CHARACTERISTICS');

    SET LOCAL pg_gql.legacy_select_grouping = off;
    -- Delay GROUP BY alias classification until the enclosing FROM is known.
    ASSERT EXISTS (SELECT FROM gql.flag(
        'SELECT x FROM { SELECT m.x AS x FROM review_q MATCH (m) GROUP BY x }')
        WHERE feature_id='PGGQL_SELECT_GROUP_ALIAS');
    ASSERT NOT EXISTS (SELECT FROM gql.flag(
        'SELECT EXISTS { SELECT COUNT(*) AS n FROM review_q MATCH (m) GROUP BY n } AS hit FROM review_q MATCH (n)')
        WHERE feature_id='PGGQL_SELECT_GROUP_ALIAS');

    ASSERT (SELECT count(*)=1 FROM gql.query('review_q',
        'MATCH (n) ORDER BY GRAPH_ID(n) LIMIT 2 ORDER BY GRAPH_ID(n) DESC LIMIT 1 RETURN GRAPH_ID(n)')
        AS t(id gql.graphid));
    BEGIN
        PERFORM FROM gql.query('review_q',
            'MATCH p = (a)-[:E]->{1,2}(b) ORDER BY PATH_LENGTH(p) LIMIT 1 ORDER BY PATH_LENGTH(p) RETURN PATH_LENGTH(p)')
            AS t(hops int);
        RAISE EXCEPTION 'accepted successive final pages on a quantified MATCH';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;

    -- Invalid CASE_OPERAND and EXISTS instructions have no enclosing context.
    FOREACH code IN ARRAY ARRAY[decode('0c','hex'),decode('1c00000001','hex')] LOOP
        BEGIN
            PERFORM gql._eval_scalar_properties(code,ROW(NULL::gql.property_map),'{}'::jsonb[],'{}'::bytea[]);
            RAISE EXCEPTION 'accepted invalid scalar program %', code;
        EXCEPTION WHEN invalid_binary_representation THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.request('RETURN 1.0e131072M AS v') AS t(v numeric);
        RAISE EXCEPTION 'accepted out-of-range exact numeric literal';
    EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
    END;
    PERFORM gql.request('DROP GRAPH review_q');

    -- Force path witnesses at both zero and positive depth.
    PERFORM gql.create_graph('review_qwalk');
    PERFORM gql.create_node('review_qwalk') FROM generate_series(1,3);
    PERFORM gql.create_edge('review_qwalk','1','2','E');
    PERFORM gql.create_edge('review_qwalk','2','3','E');
    ASSERT (SELECT cardinality(ids)=1 FROM gql.query('review_qwalk',
        'MATCH ALL SHORTEST WALK p = (a)-[:E]->{0,3}(b)
         WHERE GRAPH_ID(a)=1 AND GRAPH_ID(b)=1 RETURN NODE_IDS(p)') AS t(ids gql.graphid[]));
    ASSERT (SELECT ids::text='{1,2,3}' FROM gql.query('review_qwalk',
        'MATCH ALL SHORTEST WALK p = (a)-[:E]->{1,3}(b)
         WHERE GRAPH_ID(a)=1 AND GRAPH_ID(b)=3 RETURN NODE_IDS(p)') AS t(ids gql.graphid[]));
    PERFORM gql.drop_graph('review_qwalk');
END;
$$;

DROP EXTENSION pg_gql;
SELECT 'planner and execution checks passed';
