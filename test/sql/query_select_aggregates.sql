-- SPDX-License-Identifier: MIT
\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;
SET pg_gql.legacy_select_grouping = off;

DO $$
DECLARE
    source text;
    q text := ' FROM gr MATCH (n)';
    paths text := ' FROM gr MATCH (a:S)-[e:R]->{1,2}(b)';
    implicit text := 'PGGQL_SELECT_IMPLICIT_GROUPING';
BEGIN
    PERFORM gql.request('CREATE GRAPH gr ANY');
    PERFORM gql.request('USE gr INSERT (:S {i:1})-[:R {x:1}]->(:M {i:2})-[:R {x:2}]->(:T {i:3})');
    PERFORM gql.request('USE gr MATCH (a:S),(b:T) INSERT (a)-[:R {x:9}]->(b)');

    -- §14.12 SR 27a. No FROM, including a working table supplied by NEXT.
    ASSERT ARRAY(SELECT v FROM gql.request('SELECT SUM(1)+1 AS v') AS t(v numeric)) = ARRAY[2]::numeric[];
    ASSERT (SELECT v = 2 FROM gql.query(NULL,'SELECT SUM(1)+1 AS v') AS t(v numeric));
    ASSERT (SELECT a = 2 AND b AND c = 3 AND d = 2 FROM gql.request(
        'SELECT 1+COUNT(*) AS a, COUNT(*)=1 AS b, AVG(1)+2 AS c, MIN(1)+1 AS d')
        AS t(a numeric,b boolean,c numeric,d numeric));
    ASSERT ARRAY(SELECT v FROM gql.request(
        'USE gr MATCH (n) RETURN GRAPH_ID(n) AS k NEXT SELECT COUNT(*)+1 AS v')
        AS t(v numeric)) = ARRAY[2,2,2]::numeric[];
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'USE gr MATCH (n:Missing) RETURN GRAPH_ID(n) AS k NEXT SELECT SUM(1)+1 AS v')
        AS t(v numeric));
    -- The producer keeps its JSONB carrier. Only a known scalar type can be recovered.
    ASSERT (SELECT v = 2 FROM gql.request(
        'SELECT SUM(x)+1 AS v FROM { SELECT 1 AS x }') AS t(v numeric));
    ASSERT (SELECT v = 3 FROM gql.request(
        'SELECT SUM(y)+1 AS v FROM { SELECT x AS y FROM { SELECT 2 AS x } }') AS t(v numeric));
    ASSERT (SELECT v = 1.5 FROM gql.request(
        'SELECT SUM(x)+1 AS v FROM { SELECT 0.5 AS x }') AS t(v numeric));
    -- Compatibility mode still groups the full input, including the empty bag.
    SET LOCAL pg_gql.legacy_select_grouping = on;
    ASSERT (SELECT v = 6 FROM gql.request(
        'SELECT COUNT(x)+SUM(x) AS v FROM { SELECT 1 AS x FROM gr MATCH (n) }') AS t(v numeric));
    ASSERT ARRAY(SELECT v FROM gql.request(
        'USE gr MATCH (n) RETURN 1 AS x NEXT SELECT SUM(x)+1 AS v') AS t(v numeric)) = ARRAY[4]::numeric[];
    ASSERT (SELECT count(*) = 1 AND bool_and(v IS NULL) FROM gql.request(
        'SELECT SUM(x)+1 AS v FROM { SELECT 1 AS x FROM gr MATCH (n:Missing) }') AS t(v numeric));
    ASSERT (SELECT v = 5 FROM gql.request(
        'SELECT SUM(x)+1 AS v FROM { SELECT SUM(1)+1 AS x FROM gr MATCH (n) }') AS t(v numeric));
    ASSERT (SELECT v FROM gql.request(
        'RETURN EXISTS { SELECT COUNT(*)+1 AS v FROM gr MATCH (n) } AS v') AS t(v boolean));

    -- Keep the aggregate bound to the input, even under arithmetic subqueries.
    FOR source IN VALUES (q), (q || ' GROUP BY ()')
    LOOP
        ASSERT (SELECT a=4 AND b=6 AND c=6 AND d=2 AND e=18 AND f=7 AND g=4 FROM gql.request(
            'SELECT SUM(1)+1 AS a, SUM(1)+COUNT(*) AS b, COUNT(*)+SUM(1) AS c,
                    SUM(DISTINCT 1)+1 AS d, SUM(1)*SUM(2) AS e,
                    SUM(CAST(n.i AS INT))+1 AS f, 1+COUNT(n.i) AS g' || source)
            AS t(a numeric,b numeric,c numeric,d numeric,e numeric,f numeric,g numeric)), source;
    END LOOP;
    ASSERT (SELECT v = 3 FROM gql.request('SELECT SUM(1)+1 AS v' || q || ' WHERE n.i>1') AS t(v numeric));
    ASSERT (SELECT v = 10 FROM gql.request(
        'SELECT CASE WHEN COUNT(*)=3 THEN 10 ELSE 0 END AS v' || q || ' NEXT RETURN v+0 AS v')
        AS t(v numeric));
    ASSERT (SELECT count(*)=1 AND bool_and(a IS NULL AND b=1 AND c) FROM gql.request(
        'SELECT SUM(1)+1 AS a, COUNT(*)+1 AS b, COUNT(*)=0 AS c FROM gr MATCH (:Missing)')
        AS t(a numeric,b numeric,c boolean));
    ASSERT (SELECT a=2 AND b=1 FROM gql.request(
        'SELECT COUNT(*)+1 AS a, COUNT(n.i)+1 AS b FROM gr OPTIONAL MATCH (n:Missing)')
        AS t(a numeric,b numeric));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'SELECT COUNT(*)+1 AS v FROM gr MATCH (n:Missing) GROUP BY n') AS t(v numeric));

    -- Preserve the displayed scale even when either the low sum or a split remainder is zero.
    ASSERT (SELECT val = 0 AND scale(val) = 1002 FROM (
        SELECT gql._avg_exact(v ORDER BY pos) AS val FROM (
            VALUES (1,0::numeric),(2,'1e-1001'::numeric),(3,NULL),(4,'-1e-1001'::numeric)
        ) AS t(pos,v)
    ) AS avg_result), 'variable-scale AVG keeps scale after cancelling the low sum';
    ASSERT (SELECT val = '5e131050'::numeric AND scale(val) = 1002 FROM (
        SELECT gql._avg_exact(v ORDER BY pos) AS val FROM (
            VALUES (1,0::numeric),(2,NULL),(3,'1e131051'::numeric + '0e-1001'::numeric)
        ) AS t(pos,v)
    ) AS avg_result), 'variable-scale AVG keeps scale on a zero split remainder';

    -- The variable-scale AVG observes the final accumulated display scale.
    ASSERT (SELECT gql._avg_exact(v) IS NULL FROM (VALUES (NULL::numeric)) AS t(v)),
        'variable-scale AVG of all NULL operands';
    ASSERT (SELECT gql._avg_exact(v) IS NULL FROM (VALUES (1::numeric)) AS t(v) WHERE false),
        'variable-scale AVG of empty input';
    ASSERT (SELECT forward = '5e-1002'::numeric AND reverse = forward AND scale(forward) = 1002
                   AND scale(reverse) = 1002 FROM (
        SELECT gql._avg_exact(v ORDER BY pos) AS forward, gql._avg_exact(v ORDER BY pos DESC) AS reverse
        FROM (VALUES (1,0::numeric),(2,NULL),(3,'1e-1001'::numeric)) AS t(pos,v)
    ) AS avg_result), 'variable-scale AVG with a later scale increase';
    ASSERT (SELECT val = '1e-1002'::numeric AND scale(val) = 1002 FROM (
        SELECT gql._avg_exact(CASE WHEN i=1 THEN '1e-1001'::numeric ELSE 0 END) AS val
        FROM generate_series(1,10) AS t(i)
    ) AS avg_result), 'variable-scale AVG with ten operands';
    ASSERT (SELECT val = '9e-1003'::numeric AND scale(val) = 1003 FROM (
        SELECT gql._avg_exact(CASE WHEN i=1 THEN '1e-1001'::numeric ELSE 0 END) AS val
        FROM generate_series(1,11) AS t(i)
    ) AS avg_result), 'variable-scale AVG with eleven operands';
    -- Keep PostgreSQL's nonzero quotient, including signed ties at its display limit.
    ASSERT (
        SELECT bool_and(val = total / 2 AND val = total AND scale(val) = 1000)
        FROM (VALUES ('1e-1000'::numeric),('-1e-1000'::numeric)) AS inputs(total)
        CROSS JOIN LATERAL (
            SELECT gql._avg_exact(v) AS val FROM (VALUES (total),(0::numeric),(NULL::numeric)) AS t(v)
        ) AS avg_result
    ), 'variable-scale AVG retains the ordinary signed quotient at the display limit';
    ASSERT (
        SELECT bool_and(val = total / 3 AND val = expected AND scale(val) = scale(total / 3))
        FROM (VALUES ('1e-999'::numeric,'3e-1000'::numeric),('-1e-999'::numeric,'-3e-1000'::numeric))
            AS inputs(total,expected)
        CROSS JOIN LATERAL (
            SELECT gql._avg_exact(v) AS val FROM (VALUES (total),(0::numeric),(NULL::numeric),(0)) AS t(v)
        ) AS avg_result
    ), 'variable-scale AVG retains the ordinary quotient below the display limit';
    ASSERT (
        SELECT bool_and(total / 3 = 0 AND scale(total / 3) = 1000 AND val = expected AND scale(val) = 1001)
        FROM (VALUES ('1e-1000'::numeric,'3e-1001'::numeric),('-1e-1000'::numeric,'-3e-1001'::numeric))
            AS inputs(total,expected)
        CROSS JOIN LATERAL (
            SELECT gql._avg_exact(v) AS val FROM (VALUES (total),(0::numeric),(NULL::numeric),(0)) AS t(v)
        ) AS avg_result
    ), 'variable-scale AVG retries a zero host quotient';
    ASSERT (SELECT val = 0 AND scale(val) = scale('0e-1000'::numeric / 2) AND scale(val) = 1000 FROM (
        SELECT gql._avg_exact(v) AS val FROM (VALUES ('1e-1000'::numeric),(NULL),('-1e-1000'::numeric)) AS t(v)
    ) AS avg_result), 'variable-scale AVG keeps a genuine zero host quotient';
    ASSERT (SELECT val = '5e-16383'::numeric AND scale(val) = 16383 FROM (
        SELECT gql._avg_exact(v) AS val FROM (VALUES ('1e-16382'::numeric),(0)) AS t(v)
    ) AS avg_result), 'variable-scale AVG reaches the maximum scale';
    ASSERT (SELECT val = '-1e-16383'::numeric AND scale(val) = 16383 FROM (
        SELECT gql._avg_exact(v) AS val FROM (VALUES ('-1e-16383'::numeric),(0)) AS t(v)
    ) AS avg_result), 'variable-scale AVG stays at the maximum scale';
    BEGIN
        PERFORM gql._avg_exact(v) FROM (VALUES ('1e-16383'::numeric),(0),(0)) AS t(v);
        RAISE EXCEPTION 'variable-scale AVG accepted a nonzero value rounded to zero at the limit';
    EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
    END;
    -- A stored high part can still leave no integral prefix for the quotient.
    ASSERT (
        SELECT bool_and(val = expected AND scale(val) = 1000)
        FROM (VALUES (-1),(1)) AS signs(sign)
        CROSS JOIN LATERAL (
            SELECT sign * ('5e131050'::numeric + '1e-1000'::numeric) AS expected,
                   gql._avg_exact(v) AS val
            FROM (VALUES (sign * '1e131051'::numeric),(sign * '1e-1000'::numeric),(NULL::numeric)) AS t(v)
        ) AS avg_result
    ), 'variable-scale split AVG retains the ordinary quotient with no prefix';
    ASSERT (
        SELECT bool_and(val = sign::numeric / 3 AND scale(val) = scale(sign::numeric / 3) AND scale(val) > 0)
        FROM (VALUES (-1),(1)) AS signs(sign)
        CROSS JOIN LATERAL (
            SELECT gql._avg_exact(v ORDER BY pos) AS val
            FROM (VALUES (1,'1e131051'::numeric),(2,'-1e131051'::numeric),(3,sign::numeric),(4,NULL)) AS t(pos,v)
        ) AS avg_result
    ), 'variable-scale split AVG accepts the wider ordinary scale after high cancellation';
    ASSERT (
        SELECT bool_and(val = sign * '3e-1001'::numeric AND scale(val) = 1001)
        FROM (VALUES (-1),(1)) AS signs(sign)
        CROSS JOIN LATERAL (
            SELECT gql._avg_exact(v ORDER BY pos) AS val
            FROM (VALUES (1,'1e131051'::numeric),(2,NULL),(3,'-1e131051'::numeric),(4,sign * '1e-1000'::numeric)) AS t(pos,v)
        ) AS avg_result
    ), 'variable-scale split AVG retries after cancellation of the high part';
    ASSERT (SELECT val = 0 AND scale(val) = 1000 FROM (
        SELECT gql._avg_exact(v ORDER BY pos) AS val
        FROM (VALUES (1,'1e131051'::numeric),(2,'-1e131051'::numeric),(3,NULL),(4,'0e-1000'::numeric)) AS t(pos,v)
    ) AS avg_result), 'variable-scale split AVG keeps zero after cancellation of the high part';
    ASSERT (SELECT val = '1e131051'::numeric + '1e-1000'::numeric AND scale(val) = 1000 FROM (
        SELECT gql._avg_exact(v) AS val FROM (VALUES ('2e131051'::numeric),('1e-1000'::numeric)) AS t(v)
    ) AS avg_result), 'variable-scale split AVG keeps a prefix when the high part equals the count';
    ASSERT (SELECT val = '1e131051'::numeric AND scale(val) = 1000 FROM (
        SELECT gql._avg_exact(v) AS val FROM (VALUES ('2e131051'::numeric),('-1e-1000'::numeric)) AS t(v)
    ) AS avg_result), 'variable-scale split AVG removes the prefix by aligning opposite signs';

    -- A nonzero prefix retains scale 1000 but extends a scale past the display limit.
    ASSERT (SELECT val = '1.5e131051'::numeric + '1e-1000'::numeric AND scale(val) = 1000 FROM (
        SELECT gql._avg_exact(v) AS val FROM (VALUES ('3e131051'::numeric),('1e-1000'::numeric)) AS t(v)
    ) AS avg_result), 'variable-scale split AVG keeps scale at the display limit';
    ASSERT (SELECT val = '-1.5e131051'::numeric - '5e-1002'::numeric AND scale(val) = 1002 FROM (
        SELECT gql._avg_exact(v) AS val FROM (VALUES ('-3e131051'::numeric),('-1e-1001'::numeric)) AS t(v)
    ) AS avg_result), 'negative variable-scale split AVG above the display limit';
    ASSERT (SELECT val = '5e131050'::numeric + '5e-1002'::numeric AND scale(val) = 1002 FROM (
        SELECT gql._avg_exact(v) AS val FROM (VALUES ('1e131051'::numeric),('1e-1001'::numeric)) AS t(v)
    ) AS avg_result), 'variable-scale split AVG with a zero prefix above the display limit';
    ASSERT (SELECT val = '1.5e131051'::numeric + '1e-16383'::numeric AND scale(val) = 16383 FROM (
        SELECT gql._avg_exact(v) AS val FROM (VALUES ('3e131051'::numeric),('1e-16383'::numeric)) AS t(v)
    ) AS avg_result), 'variable-scale split AVG rounds at the maximum scale';
    ASSERT (SELECT val = '1.5e131051'::numeric + 0.01 AND scale(val) = 2 FROM (
        SELECT gql._avg_exact(v) AS val FROM (VALUES ('3e131051'::numeric),(0.01)) AS t(v)
    ) AS avg_result), 'variable-scale split AVG keeps the observed scale';
    ASSERT (SELECT val = '1.5e131051'::numeric + '5e-1002'::numeric AND scale(val) = 1002 FROM (
        SELECT gql._avg_exact(v) AS val FROM (VALUES ('3e131051'::numeric),('1e-1001'::numeric)) AS t(v)
    ) AS avg_result), 'variable-scale split AVG grows a high observed scale';

    -- Carry both the integral prefix and the high remainder through final rounding.
    ASSERT (SELECT avg_value = '1.5e131051'::numeric + 0.01 AND scale(avg_value) = 2 FROM (
        SELECT gql._avg_exact(v,2) AS avg_value FROM (VALUES ('3e131051'::numeric),(0.01)) AS t(v)
    ) AS avg_result), 'positive split AVG with nonzero prefix and remainder';
    ASSERT (SELECT avg_value = '-1.5e131051'::numeric - 0.01 AND scale(avg_value) = 2 FROM (
        SELECT gql._avg_exact(v,2) AS avg_value FROM (VALUES ('-3e131051'::numeric),(-0.01)) AS t(v)
    ) AS avg_result), 'negative split AVG with nonzero prefix and remainder';
    ASSERT (SELECT avg_value = '2e131051'::numeric AND scale(avg_value) = 2 FROM (
        SELECT gql._avg_exact(v,2) AS avg_value FROM (VALUES ('4e131051'::numeric),(-0.01)) AS t(v)
    ) AS avg_result), 'opposing split AVG with nonzero prefix and remainder';

    -- The signed quotient comes from truncation and the residue retains the input sign.
    ASSERT (SELECT gql._avg_exact(v,0) = 3 FROM (VALUES (5::numeric),(0)) AS t(v)),
        'exact AVG positive truncated quotient';
    ASSERT (SELECT gql._avg_exact(v,0) = -3 FROM (VALUES (-5::numeric),(0)) AS t(v)),
        'exact AVG negative truncated quotient';
    ASSERT (
        WITH inputs AS (
            SELECT sign * ('1e131051'::numeric + delta) AS v,
                   sign * ('5e131050'::numeric + delta * 0.5) AS expected
            FROM (VALUES (-1),(1)) AS signs(sign) CROSS JOIN (VALUES (-1),(0),(1)) AS deltas(delta)
        )
        SELECT bool_and(avg_value = expected AND scale(avg_value) = 1)
        FROM inputs CROSS JOIN LATERAL (
            SELECT gql._avg_exact(x,1) AS avg_value FROM (VALUES (inputs.v),(0::numeric)) AS t(x)
        ) AS avg_result
    ), 'exact AVG on either side of the split base';

    -- The fixed-scale AVG transition distinguishes NULL, count, and exact zero.
    ASSERT (SELECT gql._avg_exact(v,0) IS NULL FROM (VALUES (NULL::numeric)) AS t(v));
    ASSERT (SELECT gql._avg_exact(v,0) IS NULL FROM (VALUES (1::numeric)) AS t(v) WHERE false);
    ASSERT (SELECT gql._avg_exact(v,s ORDER BY pos) = 1
        FROM (VALUES (1,NULL::numeric,2),(2,0,0),(3,NULL,0),(4,1,0)) AS t(pos,v,s));
    ASSERT (SELECT gql._avg_exact(v,0) = 0 FROM (VALUES (1::numeric),(-1)) AS t(v));
    BEGIN
        PERFORM gql._avg_exact(v,s ORDER BY pos)
        FROM (VALUES (1,1::numeric,0),(2,NULL,1)) AS t(pos,v,s);
        RAISE EXCEPTION 'accepted a changed AVG scale on a NULL operand';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM gql._avg_exact(v,0) FROM (VALUES (1::numeric),(0),(0)) AS t(v);
        RAISE EXCEPTION 'accepted a nonzero AVG rounded to zero';
    EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
    END;

    -- An opposite-sign low part must follow the full average's rounding direction.
    ASSERT (SELECT avg_value = '1e131051'::numeric AND scale(avg_value) = 2 FROM (
        SELECT gql._avg_exact(v,2) AS avg_value FROM (VALUES ('2e131051'::numeric),(-0.01)) AS t(v)
    ) AS avg_result), 'positive split AVG tie at scale 2';
    ASSERT (SELECT avg_value = '-1e131051'::numeric AND scale(avg_value) = 2 FROM (
        SELECT gql._avg_exact(v,2) AS avg_value FROM (VALUES ('-2e131051'::numeric),(0.01)) AS t(v)
    ) AS avg_result), 'negative split AVG tie at scale 2';

    -- Grouped references, synthesized aggregates, ordering and the result page.
    ASSERT ARRAY(SELECT v FROM gql.request(
        'SELECT SUM(CAST(n.i AS INT))+1 AS v' || q ||
        ' GROUP BY n HAVING COUNT(*)+1=2 ORDER BY SUM(CAST(n.i AS INT))+2 DESC OFFSET 1 LIMIT 2')
        AS t(v numeric)) = ARRAY[3,2]::numeric[];
    ASSERT ARRAY(SELECT v FROM gql.request(
        'SELECT COUNT(*)+CAST(n.i AS INT) AS v' || q || ' GROUP BY n ORDER BY v DESC')
        AS t(v numeric)) = ARRAY[4,3,2]::numeric[];
    ASSERT (SELECT count(*)=3 AND bool_and(v=2) FROM gql.request(
        'SELECT GRAPH_ID(n) AS k, COUNT(*)+1 AS v' || q) AS t(k gql.graphid,v numeric));
    ASSERT (SELECT v=4 FROM gql.request(
        'SELECT SUM(1)+1 AS v' || q || ' HAVING SUM(1)+1=4 ORDER BY SUM(2)+1') AS t(v numeric));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'SELECT SUM(1)+1 AS v' || q || ' HAVING COUNT(*)>3') AS t(v numeric));
    ASSERT ARRAY(SELECT v FROM gql.request(
        'SELECT DISTINCT COUNT(*)+1 AS v' || q || ' GROUP BY n ORDER BY v')
        AS t(v numeric)) = ARRAY[2]::numeric[];

    ASSERT (SELECT v=4 FROM gql.request('SELECT SUM(1)+1 AS v' || paths) AS t(v numeric));
    ASSERT ARRAY(SELECT v FROM gql.request('SELECT COUNT(*)+1 AS v' || paths ||
        ' GROUP BY b ORDER BY v') AS t(v numeric)) = ARRAY[2,3]::numeric[];
    ASSERT ARRAY(SELECT v FROM gql.request('SELECT COUNT(e.x)+1 AS v' || paths)
        AS t(v numeric) ORDER BY v) = ARRAY[2,2,3]::numeric[];
    ASSERT (SELECT v=3 FROM gql.request(
        'SELECT SUM(1)+1 AS v FROM gr MATCH ANY SHORTEST (a:S)-[e:R]->{1,2}(b)') AS t(v numeric));

    source := 'SELECT SUM(1)+1 AS v, 1+COUNT(*) AS w' || q;
    ASSERT ARRAY(SELECT character_position FROM gql.flag(source) WHERE feature_id=implicit) = ARRAY[1];
    ASSERT ARRAY(SELECT character_position FROM gql.flag(
        'SELECT GRAPH_ID(n) AS k, SUM(1)+1 AS v' || q) WHERE feature_id=implicit) = ARRAY[1];
    FOR source IN VALUES ('SELECT SUM(1)+1 AS v'), (source || ' GROUP BY ()'),
        ('SELECT COUNT(e.x)+1 AS v' || paths),
        ('SELECT COUNT(e.x) AS v' || paths)
    LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(source) WHERE feature_id IN
            (implicit,'PGGQL_VERTICAL_AGGREGATE_SUBEXPRESSION')), source;
    END LOOP;
    FOR source IN VALUES ('SELECT SUM(1)+1 AS v' || q || ' GROUP BY v'),
        ('SELECT COUNT(*)+CAST(n.i AS INT) AS v' || q),
        ('SELECT COUNT(*)+CAST(n.i AS INT) AS v' || q || ' GROUP BY ()'),
        ('SELECT COUNT(*)+COUNT(e.x) AS v' || paths),
        ('SELECT SUM(1)+1 AS v' || q || ' GROUP BY () ORDER BY COUNT(*)+CAST(n.i AS INT)')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(v numeric);
            RAISE EXCEPTION 'accepted invalid grouping in %',source;
        EXCEPTION WHEN grouping_error THEN NULL;
        END;
    END LOOP;
    FOR source IN VALUES ('SELECT SUM(x)+1 AS v FROM { SELECT TRUE AS x }'),
        ('SELECT SUM(COUNT(1))+1 AS v'), ('SELECT (SUM(1))+1 AS v'),
        ('SELECT COALESCE(SUM(1),0)+1 AS v'), ('SELECT SUM(1)+1 AS v' || q || ' WHERE SUM(1)>0')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(v numeric);
            RAISE EXCEPTION 'accepted invalid aggregate in %',source;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    SET LOCAL pg_gql.legacy_vertical_subexpressions = on;
    ASSERT (SELECT v=2 FROM gql.request('SELECT COALESCE(SUM(1),0)+1 AS v') AS t(v numeric));
    PERFORM gql.request('DROP GRAPH gr');
END $$;
-- §14.12 SR 26. A focused nested query can specify its graph with USE.
-- CURRENT_GRAPH reads the caller graph, and named USE remains local.
DO $nested_select_graph$
DECLARE
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH select_ambient ANY');
    PERFORM gql.request('CREATE GRAPH select_explicit ANY');
    PERFORM gql.request('SESSION SET GRAPH select_explicit');
    PERFORM gql.request('INSERT (:N {k:100})');
    PERFORM gql.request('SESSION SET GRAPH select_ambient');
    PERFORM gql.request('INSERT (:N {k:1}),(:N {k:2})');
    q := 'SELECT SUM(k) AS v FROM {
        USE CURRENT_GRAPH MATCH (n:N) RETURN CAST(n.k AS INT) AS k, TRUE AS g
    } GROUP BY g HAVING COUNT(*)=2';
    ASSERT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GQ01'), 'focused child is reported';
    ASSERT (SELECT v=3 FROM gql.request(q) t(v bigint)), 'current graph in focused child';
    ASSERT (SELECT v=100 FROM gql.request(
        'SELECT SUM(k) AS v FROM select_explicit {
            MATCH (n:N) RETURN CAST(n.k AS INT) AS k, TRUE AS g
        } GROUP BY g HAVING COUNT(*)=1') t(v bigint)), 'graph operand supplies ambient child';
    ASSERT (SELECT v=3 FROM gql.request(
        'SELECT SUM(k) AS v FROM { SELECT k,g FROM {
            USE CURRENT_GRAPH MATCH (n:N) RETURN CAST(n.k AS INT) AS k, TRUE AS g
        } } GROUP BY g') t(v bigint)), 'current graph through nested SELECT';
    ASSERT (SELECT b='true'::jsonb FROM gql.request(
        'SELECT b FROM { USE CURRENT_GRAPH RETURN TRUE AS b }') t(b jsonb));
    ASSERT (SELECT b FROM gql.request(
        'SELECT b IS TRUE AS b FROM { USE CURRENT_GRAPH RETURN TRUE AS b }') t(b bool));
    ASSERT (SELECT v=100 FROM gql.request(
        'SELECT SUM(k) AS v FROM { USE select_explicit MATCH (n:N)
            RETURN CAST(n.k AS INT) AS k, TRUE AS g } GROUP BY g') t(v bigint)), 'child USE overrides graph';
    ASSERT (SELECT v=3 FROM gql.request(q) t(v bigint)), 'child USE keeps caller graph';
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'SELECT k FROM { USE CURRENT_GRAPH MATCH (n:Missing) RETURN CAST(n.k AS INT) AS k }')
        t(k int4));
    ASSERT (SELECT v=3 FROM gql.request('SELECT SUM(k) AS v FROM { USE CURRENT_GRAPH {
        MATCH (n:N) RETURN CAST(n.k AS INT) AS k, TRUE AS g
    } } GROUP BY g') t(v bigint)), 'focused nested ambient MATCH';
    ASSERT (SELECT v=100 FROM gql.request('SELECT SUM(k) AS v FROM { USE select_explicit {
        SELECT k,g FROM { USE CURRENT_GRAPH MATCH (n:N) RETURN CAST(n.k AS INT) AS k, TRUE AS g }
    } } GROUP BY g') t(v bigint)), 'focused nested SELECT uses graph';
    ASSERT (SELECT v=3 FROM gql.request('SELECT SUM(k) AS v FROM { USE CURRENT_GRAPH { {
        MATCH (n:N) RETURN CAST(n.k AS INT) AS k, TRUE AS g
    } } } GROUP BY g') t(v bigint)), 'focused nested braces';
    ASSERT (SELECT v=3 FROM gql.request(q) t(v bigint)), 'parent graph after nested USE';
    ASSERT (SELECT count(*)=2 AND bool_and(wrapped AND direct AND NOT absent AND parent_row)
        FROM gql.request(
        'USE select_ambient MATCH (n:N)
        RETURN EXISTS { USE select_explicit {
            MATCH (m:N) WHERE m.k=100 RETURN TRUE AS matched
        } } AS wrapped,
        EXISTS { USE select_explicit MATCH (m:N) WHERE m.k=100 RETURN TRUE AS matched } AS direct,
        EXISTS { USE select_explicit { MATCH (m:Missing) RETURN TRUE AS matched } } AS absent,
        n.k<3 AS parent_row') t(wrapped bool,direct bool,absent bool,parent_row bool)), 'focused EXISTS';
    ASSERT EXISTS (SELECT FROM gql.flag(
        'SELECT k FROM { USE CURRENT_GRAPH { MATCH (n:N) RETURN CAST(n.k AS INT) AS k } }')
        WHERE feature_id='GQ01'), 'focused nested wrapper flag';
    PERFORM gql.request('SESSION RESET GRAPH');
    PERFORM gql.request('DROP GRAPH select_ambient DROP GRAPH select_explicit');
END $nested_select_graph$;

DROP EXTENSION pg_gql;
SELECT 'SELECT aggregate expressions, grouping, scope and result pages checked';
