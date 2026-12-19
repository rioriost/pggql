-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;

-- Compare the RLS star counter against ordinary SQL, including multiplicity.
DO $$
BEGIN
    PERFORM gql.create_graph('stars');
    PERFORM FROM gql.execute('stars',
        'INSERT (c:Hub)-[:A]->(:One), (c)-[:B]->(:Two), (c)-[:C]->(:Three)') AS t(k bigint);
END $$;
CREATE ROLE gql_star_reader;
GRANT USAGE ON SCHEMA gql, stars TO gql_star_reader;
GRANT SELECT ON stars._graph, stars.nodes, stars.edges TO gql_star_reader;
ALTER TABLE stars.nodes ENABLE ROW LEVEL SECURITY;
ALTER TABLE stars.edges ENABLE ROW LEVEL SECURITY;
CREATE POLICY visible_nodes ON stars.nodes USING (true);
CREATE POLICY visible_edges ON stars.edges USING (true);
CREATE FUNCTION public.check_star(visible bigint) RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    item record;
    stmt text;
    enabled text;
    actual bigint;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('[:A]->(:One&Missing)', 0), ('[:A]->(:Missing&One)', 0),
        ('[:A]->(:One)', visible), ('[:A]->(:One|Missing)', visible),
        ('[:A]->(:Missing|One)', visible), ('[:A]->(:!One)', 0),
        ('[:A]->(:!Missing)', visible), ('[:A|Missing]->(:One)', visible),
        ('[]->(:One)', visible), ('[:A]->()', visible)
    ) t(arm, expected) LOOP
        stmt := 'MATCH REPEATABLE ELEMENTS (c)-' || item.arm ||
            ', (c)-[:B]->(:Two), (c)-[:C]->(:Three) RETURN COUNT(*) AS cnt GROUP BY ()';
        FOREACH enabled IN ARRAY ARRAY['on','off'] LOOP
            PERFORM set_config('pg_gql.enable_fixed_leaf_count', enabled, true);
            SELECT cnt INTO STRICT actual FROM gql.query('stars', stmt) AS t(cnt bigint);
            ASSERT actual = item.expected, format('%s, optimization %s returned %s', stmt, enabled, actual);
        END LOOP;
    END LOOP;
END $$;
SET ROLE gql_star_reader;
DO $$ BEGIN PERFORM public.check_star(1); END $$;
RESET ROLE;
DO $$ BEGIN PERFORM gql.create_edge('stars', '1', '2', 'A'); END $$;
SET ROLE gql_star_reader;
DO $$ BEGIN PERFORM public.check_star(2); END $$;
RESET ROLE;
ALTER POLICY visible_edges ON stars.edges USING (id::bigint <> 8);
SET ROLE gql_star_reader;
DO $$ BEGIN PERFORM public.check_star(1); END $$;
RESET ROLE;
ALTER POLICY visible_nodes ON stars.nodes USING (id::bigint <> 4);
SET ROLE gql_star_reader;
DO $$ BEGIN PERFORM public.check_star(0); END $$;
RESET ROLE;
DROP FUNCTION public.check_star(bigint);
REVOKE USAGE ON SCHEMA gql FROM gql_star_reader;
DO $$ BEGIN PERFORM gql.drop_graph('stars'); END $$;
DROP ROLE gql_star_reader;

-- Check each bad value separately so the first exception cannot mask the rest.
DO $$
DECLARE
    expr text;
BEGIN
    FOREACH expr IN ARRAY ARRAY['-1 AS UINT8', '256 AS UINT8', '128 AS INT8',
        '-129 AS INT8', '65536 AS UINT16', '32768 AS INT16'] LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN CAST(' || expr || ') AS x') AS t(x int);
            RAISE EXCEPTION 'accepted %', expr;
        EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
        END;
    END LOOP;
    FOREACH expr IN ARRAY ARRAY['123.456 AS DECIMAL(3,1)', '1.01 AS DECIMAL(3,1)',
        '100 AS DECIMAL(3,1)', '-100 AS DECIMAL(3,1)', '1.5 AS UINT64',
        '18446744073709551616 AS UINT64', '-1 AS UINT128'] LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN CAST(' || expr || ') AS x') AS t(x numeric);
            RAISE EXCEPTION 'accepted %', expr;
        EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
        END;
    END LOOP;
    FOREACH expr IN ARRAY ARRAY['''abc'' AS VARCHAR(1)', '''日本'' AS VARCHAR(1)',
        '''a'' AS CHAR(2)', '''a'' AS STRING(2,3)'] LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN CAST(' || expr || ') AS x') AS t(x text);
            RAISE EXCEPTION 'accepted %', expr;
        EXCEPTION WHEN string_data_right_truncation THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT a = 0 AND b = 255 AND c = -128 AND d = 127 AND e = 18446744073709551615
            FROM gql.request('RETURN CAST(0 AS UINT8) AS a, CAST(255 AS UINT8) AS b,
                CAST(-128 AS INT8) AS c, CAST(127 AS INT8) AS d, CAST(18446744073709551615 AS UINT64) AS e')
            AS t(a int, b int, c int, d int, e numeric));
    ASSERT (SELECT a = '日' AND b = -99.9 AND c = 99.9
            FROM gql.request('RETURN CAST(''日'' AS VARCHAR(1)) AS a, CAST(-99.9 AS DECIMAL(3,1)) AS b,
                CAST(99.90 AS DECIMAL(3,1)) AS c') AS t(a text, b numeric, c numeric));
    ASSERT (SELECT NOT a AND b AND NOT c AND NOT d
            FROM gql.request('RETURN 256 IS TYPED UINT8 AS a, 3 IS TYPED INT8 AS b,
                123.456 IS TYPED DECIMAL(3,1) AS c, ''abc'' IS TYPED VARCHAR(1) AS d')
            AS t(a bool, b bool, c bool, d bool));
    ASSERT (SELECT a AND NOT b AND NOT c AND NOT d AND NOT e
            FROM gql.request('RETURN X''AB'' IS TYPED VARBINARY(1) AS a,
                CAST(X''ABCD'' AS VARBINARY(2)) IS TYPED VARBINARY(1) AS b,
                CAST(1 AS FLOAT64) IS TYPED INT8 AS c, CAST(1 AS FLOAT64) IS TYPED DECIMAL(3,1) AS d,
                4294967296 IS TYPED INT32 AS e') AS t(a bool, b bool, c bool, d bool, e bool));
    ASSERT (SELECT x = 9223372036854775808 FROM gql.request(
        'RETURN CAST(9223372036854775808 AS INT(30)) AS x') AS t(x numeric));
    BEGIN
        PERFORM FROM gql.request('RETURN CAST(1e40 AS FLOAT32) AS x') AS t(x float8);
        RAISE EXCEPTION 'accepted overflow in FLOAT32';
    EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.request('RETURN CAST(3.5 AS FLOAT(10, 2)) AS x') AS t(x float8);
        RAISE EXCEPTION 'ignored a floating-point scale';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.request('RETURN CAST(1 AS FLOAT128) AS x') AS t(x float8);
        RAISE EXCEPTION 'accepted unsupported floating point width';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
END $$;

DO $$
DECLARE
    bad text;
    props jsonb;
BEGIN
    PERFORM gql.execute_ddl('CREATE GRAPH strict_g { NODE TYPE Person LABEL Person { age UINT8 NOT NULL } }');
    FOREACH bad IN ARRAY ARRAY['-1','300','1.5'] LOOP
        BEGIN
            PERFORM FROM gql.execute('strict_g', 'INSERT (p:Person {age: ' || bad ||
                '}) RETURN CAST(p.age AS INT) AS age') AS t(age int);
            RAISE EXCEPTION 'inserted %', bad;
        EXCEPTION WHEN check_violation THEN NULL;
        END;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM strict_g.nodes);
    PERFORM FROM gql.execute('strict_g','INSERT (p:Person {age: 255}) RETURN CAST(p.age AS INT) AS age') AS t(age int);
    BEGIN
        PERFORM FROM gql.query('strict_g', 'MATCH (p) RETURN CAST(p.age AS INT8) AS age') AS t(age int);
        RAISE EXCEPTION 'ignored bounds on a property';
    EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
    END;
    BEGIN
        UPDATE strict_g.nodes SET properties = '{"age": 256}';
        RAISE EXCEPTION 'ignored bounds on a direct update';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    ASSERT (SELECT properties = '{"age":255}' FROM strict_g.nodes);
    PERFORM gql.execute_ddl('CREATE GRAPH limits { NODE TYPE N LABEL N { s VARCHAR(1), d DECIMAL(3,1) } }');
    PERFORM FROM gql.execute('limits','INSERT (:N {s: ''日'', d: 99.9})') AS t(k bigint);
    FOREACH props IN ARRAY ARRAY['{"s":"ab"}'::jsonb, '{"d":1.11}', '{"d":100}'] LOOP
        BEGIN
            UPDATE limits.nodes SET properties = props;
            RAISE EXCEPTION 'ignored bounds on %', props;
        EXCEPTION WHEN check_violation THEN NULL;
        END;
    END LOOP;
    -- A pre-upgrade CHECK kept the carrier type but lost the UINT8 width.
    ALTER TABLE strict_g.nodes DROP CONSTRAINT gql_graph_type;
    ALTER TABLE strict_g.nodes ADD CONSTRAINT gql_graph_type
        CHECK (gql.property_satisfies(properties->'age', 'int4', true));
    UPDATE strict_g.nodes SET properties = '{"age":300}';
    BEGIN
        PERFORM gql.revalidate_graph_type('strict_g');
        RAISE EXCEPTION 'accepted an invalid existing value';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    ASSERT (SELECT properties = '{"age":300}' FROM strict_g.nodes);
    UPDATE strict_g.nodes SET properties = '{"age":255}';
    PERFORM gql.revalidate_graph_type('strict_g');
    BEGIN
        UPDATE strict_g.nodes SET properties = '{"age":300}';
        RAISE EXCEPTION 'revalidation did not replace the old constraint';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    PERFORM gql.drop_graph('limits');
    PERFORM gql.drop_graph('strict_g');
END $$;

-- Flagging a feature is independent of executing it.
DO $$
DECLARE
    cmd text;
BEGIN
    PERFORM gql.create_graph('alt');
    PERFORM gql.create_graph('other_graph');
    ASSERT EXISTS (SELECT FROM gql.flag('SESSION SET VALUE $v = 42') WHERE feature_id = 'GS03');
    PERFORM gql.request('SESSION SET VALUE $v = 42');
    ASSERT (SELECT x = 42 FROM gql.request('RETURN $v AS x') AS t(x numeric));
    PERFORM gql.request('SESSION SET VALUE IF NOT EXISTS $v = 99');
    ASSERT (SELECT x = 7 FROM gql.request('RETURN $v AS x',
        ARRAY[ROW('v', gql.pack_exact_scalar(7::numeric))::gql.parameter]) AS t(x numeric));
    ASSERT (SELECT x = 42 FROM gql.request('RETURN $v AS x') AS t(x numeric));
    FOREACH cmd IN ARRAY ARRAY['SESSION RESET PARAMETER $v', 'SESSION RESET ALL PARAMETERS', 'SESSION CLOSE'] LOOP
        PERFORM gql.request('SESSION SET VALUE $v = 42');
        PERFORM gql.request(cmd);
        BEGIN
            PERFORM FROM gql.request('RETURN $v AS x') AS t(x numeric);
            RAISE EXCEPTION 'parameter remained after %', cmd;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.execute('alt','USE other_graph INSERT (:X)') AS t(k bigint);
        RAISE EXCEPTION 'conflicting graph definitions';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM alt.nodes) AND NOT EXISTS (SELECT FROM other_graph.nodes);
    PERFORM gql.request('SESSION SET GRAPH other_graph');
    ASSERT (SELECT x = '"alt"' AND x = y AND same_graph FROM gql.request(
        'USE alt RETURN CURRENT_GRAPH AS x, GRAPH alt AS y, CURRENT_GRAPH = GRAPH alt AS same_graph')
        AS t(x jsonb, y jsonb, same_graph boolean));
    ASSERT (SELECT x = y FROM gql.request('USE alt RETURN CURRENT_GRAPH AS x, current_graph AS y')
        AS t(x jsonb, y jsonb));
    ASSERT (SELECT x = '"other_graph"' FROM gql.request('RETURN CURRENT_GRAPH AS x') AS t(x jsonb));
    ASSERT (SELECT NOT absent FROM gql.request('RETURN TABLE { RETURN 1 AS a } IS NULL AS absent')
        AS t(absent boolean));
    ASSERT (SELECT t = '[{"a":1}]' FROM gql.request('RETURN TABLE { RETURN 1 AS a } AS t') AS result(t jsonb));
    ASSERT EXISTS (SELECT FROM gql.flag('CALL my_proc(1) RETURN 1 AS v'));
    ASSERT (SELECT x = '1' FROM gql.query('alt','CALL { RETURN 1 AS x } RETURN x') AS t(x jsonb));
    FOREACH cmd IN ARRAY ARRAY['CALL my_proc(1) RETURN 1 AS v',
        'RETURN TABLE { MATCH (n) RETURN n AS a } AS v'] LOOP
        BEGIN
            PERFORM FROM gql.request(cmd) AS t(v numeric);
            RAISE EXCEPTION 'executed unsupported %', cmd;
        EXCEPTION WHEN feature_not_supported THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM gql.request('SESSION SET VALUE $v = 40 + 2');
        RAISE EXCEPTION 'silently ignored a value expression';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    PERFORM gql.request('SESSION CLOSE');
    PERFORM gql.drop_graph('alt');
    PERFORM gql.drop_graph('other_graph');
END $$;

-- ISO 39075 §§6–7. Validate a complete session activity before publishing it.
DO $$
DECLARE
    cmd text;
BEGIN
    PERFORM gql.create_graph('ga');
    PERFORM gql.create_graph('gb');
    PERFORM gql.create_node('ga','{"v":"alpha"}');
    PERFORM gql.create_node('gb','{"v":"beta"}');
    PERFORM gql.request('SESSION SET SCHEMA / SESSION SET SCHEMA . SESSION SET SCHEMA HOME_SCHEMA');
    PERFORM gql.request('SESSION SET GRAPH ga SESSION SET VALUE $p = 5 SESSION SET TIME ZONE ''+0930''');
    BEGIN
        PERFORM FROM gql.request('SESSION SET GRAPH gb') AS t(g jsonb);
        RAISE EXCEPTION 'accepted columns on a session activity';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    FOREACH cmd IN ARRAY ARRAY[
        'SESSION SET GRAPH gb USE ga RETURN CAST(256 AS UINT8) AS x',
        'SESSION SET GRAPH gb MATCH (n) DELETE n',
        'MATCH (n) DELETE n SESSION SET GRAPH gb',
        'SESSION RESET GRAPH SESSION SET GRAPH gb',
        'SESSION RESET ALL',
        'SESSION SET GRAPH gb SESSION SET TIME ZONE ''+10:00'' SESSION SET VALUE $p = ''new type''',
        'SESSION SET TIME ZONE ''+12:60''',
        'SESSION SET TIME ZONE ''+09\u0000X''',
        'SESSION SET TIME ZONE ''not a time zone'''
    ] LOOP
        BEGIN
            PERFORM gql.request(cmd);
            RAISE EXCEPTION 'accepted %', cmd;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
        ASSERT (SELECT g = '"ga"' AND p = 5 FROM gql.request(
            'RETURN CURRENT_GRAPH AS g, $p AS p') t(g jsonb, p numeric));
        ASSERT gql.session_time_zone_displacement() = '+09:30';
        ASSERT (SELECT count(*) = 1 FROM ga.nodes) AND (SELECT count(*) = 1 FROM gb.nodes);
    END LOOP;
    PERFORM gql.request('SESSION SET VALUE IF NOT EXISTS $p = ''skipped''');
    ASSERT (SELECT p = 5 FROM gql.request('RETURN $p AS p') t(p numeric));
    -- §11.1, §16.2. Each USE belongs to its own statement part.
    ASSERT (SELECT count(*) = 2 AND bool_and((v = '"alpha"' AND g = '"ga"') OR
                                              (v = '"beta"' AND g = '"gb"')) AND count(DISTINCT g) = 2
            FROM gql.request('USE ga MATCH (n) RETURN n.v AS v, CURRENT_GRAPH AS g
                UNION ALL USE gb MATCH (n) RETURN n.v AS v, CURRENT_GRAPH AS g') AS t(v jsonb,g jsonb));
    ASSERT (SELECT count(*) = 1 AND bool_and(v = '"alpha"') FROM gql.request(
        'USE ga MATCH (n) RETURN n.v AS v UNION ALL USE gb MATCH (n)
         WHERE CURRENT_GRAPH = GRAPH ga RETURN n.v AS v') AS t(v jsonb));
    ASSERT (SELECT x = '"ga"' AND y = '"gb"' FROM gql.request(
        'USE ga RETURN CURRENT_GRAPH AS x NEXT USE gb RETURN CURRENT_GRAPH AS y, x') t(y jsonb,x jsonb));
    ASSERT (SELECT x = '"gb"' AND y = '"ga"' FROM gql.request(
        'USE ga CALL { USE gb RETURN CURRENT_GRAPH AS x } RETURN x, CURRENT_GRAPH AS y') t(x jsonb,y jsonb));
    ASSERT (SELECT x = '"gb"' AND y = '"ga"' FROM gql.request(
        'USE ga RETURN VALUE { USE gb RETURN CURRENT_GRAPH AS g } AS x, CURRENT_GRAPH AS y') t(x jsonb,y jsonb));
    PERFORM gql.request('MATCH (n) DELETE n');
    ASSERT NOT EXISTS (SELECT FROM ga.nodes) AND (SELECT count(*) = 1 FROM gb.nodes);
    FOREACH cmd IN ARRAY ARRAY['SESSION RESET','SESSION RESET CHARACTERISTICS',
                               'SESSION RESET ALL CHARACTERISTICS','SESSION SET GRAPH gb SESSION RESET GRAPH'] LOOP
        PERFORM gql.request('SESSION SET SCHEMA / SESSION SET SCHEMA . SESSION SET SCHEMA HOME_SCHEMA');
    PERFORM gql.request('SESSION SET GRAPH ga SESSION SET VALUE $p = 9');
        PERFORM gql.request(cmd);
        BEGIN
            PERFORM FROM gql.request('RETURN CURRENT_GRAPH AS g') t(g jsonb);
            RAISE EXCEPTION 'retained graph after %', cmd;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
        IF cmd LIKE '%RESET GRAPH' THEN
            ASSERT (SELECT p = 9 FROM gql.request('RETURN $p AS p') t(p numeric));
        ELSE
            ASSERT gql.session_time_zone_displacement() = '+00:00';
            BEGIN
                PERFORM FROM gql.request('RETURN $p AS p') t(p numeric);
                RAISE EXCEPTION 'retained parameter after %', cmd;
            EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
            END;
        END IF;
    END LOOP;
    PERFORM gql.request('SESSION SET VALUE $p = 12 SESSION CLOSE');
    ASSERT gql.session_time_zone_displacement() IS NULL;
    PERFORM gql.drop_graph('ga');
    PERFORM gql.drop_graph('gb');
END $$;

-- §19.6. Every member of a dynamic union retains its own bounds.
DO $$
BEGIN
    ASSERT (SELECT NOT a AND b AND NOT c AND d FROM gql.request(
        'RETURN 256 IS TYPED ANY<UINT8 | STRING> AS a, 255 IS TYPED UINT8 | STRING AS b,
                256 IS TYPED UINT8 | STRING AS c, 256 IS TYPED UINT8 | UINT16 AS d')
        AS t(a bool,b bool,c bool,d bool));
    ASSERT (SELECT NOT a AND b AND c AND NOT d FROM gql.request(
        'RETURN ''abc'' IS TYPED ANY<UINT8 | VARCHAR(1)> AS a, ''日'' IS TYPED ANY<UINT8 | VARCHAR(1)> AS b,
                1.5 IS TYPED ANY<UINT8 | DECIMAL(2,1)> AS c, 1.56 IS TYPED ANY<UINT8 | DECIMAL(2,1)> AS d')
        AS t(a bool,b bool,c bool,d bool));
    ASSERT (SELECT a AND NOT b AND NOT c AND d FROM gql.request(
        'RETURN X''AB'' IS TYPED VARBINARY(1) | UINT8 AS a,
                CAST(X''ABCD'' AS VARBINARY(2)) IS TYPED VARBINARY(1) | UINT8 AS b,
                NULL IS TYPED ANY<UINT8 NOT NULL | STRING NOT NULL> AS c,
                NULL IS TYPED ANY<UINT8 | STRING> AS d') AS t(a bool,b bool,c bool,d bool));
    PERFORM gql.create_graph('predicate_g');
    PERFORM FROM gql.execute('predicate_g','INSERT (:X {a: 42}), (:X {a: 256})') t(k bigint);
    ASSERT (SELECT count(*) = 1 AND bool_and(x = '42') FROM gql.query('predicate_g',
        'MATCH (p:X) WHERE p.a IS TYPED ANY<UINT8 | STRING> RETURN p.a AS x') t(x jsonb));
    ASSERT (SELECT a AND NOT b AND c AND NOT d FROM gql.request(
        'USE predicate_g RETURN CURRENT_GRAPH IS TYPED GRAPH AS a, GRAPH predicate_g IS TYPED STRING AS b,
         TABLE { RETURN 1 AS x } IS TYPED TABLE AS c, TABLE { RETURN 1 AS x } IS TYPED LIST AS d')
        AS t(a bool,b bool,c bool,d bool));
    PERFORM gql.drop_graph('predicate_g');
    PERFORM gql.request('SESSION CLOSE');
END $$;

-- Substitution is independent of the session parameter dictionary (§17.7).
DO $body$
DECLARE
    cmd text;
BEGIN
    PERFORM gql.request('SESSION SET VALUE $p = 7');
    FOREACH cmd IN ARRAY ARRAY['SESSION SET VALUE $$p = 8', 'SESSION RESET PARAMETER $$p'] LOOP
        BEGIN
            PERFORM gql.request(cmd);
            RAISE EXCEPTION 'substitution changed a session parameter';
        EXCEPTION WHEN feature_not_supported THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.request('RETURN $$p AS p') t(p numeric);
        RAISE EXCEPTION 'substitution read a session parameter';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    ASSERT (SELECT p = 7 FROM gql.request('RETURN $p AS p') t(p numeric));
    PERFORM gql.request('SESSION CLOSE');
END $body$;

-- Session object references keep their type and their catalog identity.
DO $$
DECLARE
    cmd text;
BEGIN
    PERFORM gql.create_graph('ref_a');
    PERFORM gql.create_graph('ref_b');
    PERFORM gql.create_node('ref_a','{"v":"ref_a"}');
    PERFORM gql.create_node('ref_b','{"v":"beta"}');
    PERFORM gql.request('SESSION SET GRAPH ref_a SESSION SET GRAPH $a = CURRENT_GRAPH SESSION SET GRAPH $b = ref_b');
    ASSERT (SELECT g = '"ref_a"' AND h = '"ref_b"' AND z = g FROM gql.request(
        'RETURN CURRENT_GRAPH AS g, GRAPH $b AS h, $a AS z') t(g jsonb,h jsonb,z jsonb));
    ASSERT (SELECT v = '"beta"' FROM gql.request('USE $b MATCH (n) RETURN n.v AS v') t(v jsonb));
    ASSERT (SELECT NOT a AND b AND c AND d IS NULL FROM gql.request(
        'RETURN CURRENT_GRAPH = ''ref_a'' AS a, GRAPH ref_a <> ''ref_a'' AS b,
                CURRENT_GRAPH = GRAPH CURRENT_GRAPH AS c, CURRENT_GRAPH = NULL AS d')
        t(a bool,b bool,c bool,d bool));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'MATCH (n) WHERE CURRENT_GRAPH = n.v RETURN n.v AS v') t(v jsonb));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'MATCH (n) WHERE ''ref_a'' = CURRENT_GRAPH RETURN n.v AS v') t(v jsonb));
    ASSERT (SELECT ok FROM gql.request(
        'RETURN GRAPH ref_a AS g NEXT RETURN g IS TYPED GRAPH AS ok') t(ok bool));
    -- Conditional expressions can yield NULL or a reference with a JSON carrier.
    ASSERT (SELECT a AND b AND NOT c AND d IS NULL FROM gql.request(
        'RETURN CASE WHEN TRUE THEN GRAPH ref_a ELSE GRAPH ref_b END IS TYPED GRAPH AS a,
                COALESCE(NULL, GRAPH ref_a) IS TYPED GRAPH AS b,
                NULLIF(GRAPH ref_a,GRAPH ref_a) IS TYPED GRAPH NOT NULL AS c,
                CASE WHEN FALSE THEN GRAPH ref_a END = ''ref_a'' AS d')
        t(a bool,b bool,c bool,d bool));
    ASSERT (SELECT a = 2 AND b = 1 AND c AND d FROM gql.request(
        'RETURN CASE GRAPH ref_a WHEN ''ref_a'' THEN 1 ELSE 2 END AS a,
                CASE GRAPH ref_a WHEN GRAPH ref_a THEN 1 ELSE 2 END AS b,
                CASE WHEN TRUE THEN TABLE { RETURN 1 AS a } END IS TYPED TABLE AS c,
                GRAPH ref_a < TABLE { RETURN 1 AS x } AS d')
        t(a numeric,b numeric,c bool,d bool));
    ASSERT (SELECT count(*) = 2 AND bool_and(q) FROM gql.request(
        'RETURN GRAPH ref_a AS x UNION RETURN GRAPH ref_b AS x NEXT RETURN x IS TYPED GRAPH AS q')
        t(q boolean));
    FOREACH cmd IN ARRAY ARRAY[
        'RETURN GRAPH ref_a AS x UNION RETURN ''ref_a'' AS x',
        'RETURN GRAPH ref_a AS x UNION ALL RETURN ''ref_a'' AS x NEXT RETURN x AS x',
        'RETURN CASE WHEN TRUE THEN GRAPH ref_a ELSE ''ref_a'' END AS x',
        'RETURN COALESCE(''ref_a'', GRAPH ref_a) AS x'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(cmd) t(x jsonb);
            RAISE EXCEPTION 'lost the graph type in %', cmd;
        EXCEPTION WHEN feature_not_supported THEN NULL;
        END;
    END LOOP;
    PERFORM gql.request('SESSION SET GRAPH $alias_g = $b SESSION SET GRAPH $alias_g');
    ASSERT (SELECT g = '"ref_b"' FROM gql.request('RETURN CURRENT_GRAPH AS g') t(g jsonb));
    PERFORM gql.request('SESSION SET GRAPH IF NOT EXISTS $b = ref_a');
    PERFORM gql.request('USE $b INSERT (:Z)');
    ASSERT (SELECT count(*) = 1 FROM ref_a.nodes) AND (SELECT count(*) = 2 FROM ref_b.nodes);
    PERFORM gql.request('SESSION SET TABLE $t = TABLE { RETURN 1 AS a, ''ok'' AS b }');
    ASSERT (SELECT a = '1' AND b = '"ok"' AND j = 1 FROM gql.request(
        'FOR r IN TABLE $t WITH ORDINALITY ord RETURN r.a AS a, r.b AS b, ord AS j')
        t(a jsonb,b jsonb,j bigint));
    PERFORM gql.request('SESSION SET TABLE $u = $t SESSION SET TABLE $t = TABLE { RETURN 2 AS a, ''new'' AS b }');
    ASSERT (SELECT x = '[{"a":1,"b":"ok"}]' AND y = '[{"a":2,"b":"new"}]' AND z FROM gql.request(
        'RETURN TABLE $u AS x, $t AS y, TABLE $t IS TYPED TABLE AS z') t(x jsonb,y jsonb,z bool));
    FOREACH cmd IN ARRAY ARRAY['SESSION SET TABLE $t = TABLE { RETURN 3 AS z }',
                                'SESSION SET VALUE $t = 4', 'SESSION SET VALUE $b = 4'] LOOP
        BEGIN
            PERFORM gql.request(cmd);
            RAISE EXCEPTION 'rebound session object with another type';
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    PERFORM gql.request('SESSION SET GRAPH ref_a');
    PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH ref_b ANY');
    BEGIN
        PERFORM gql.request('USE $b INSERT (:WrongGraph)');
        RAISE EXCEPTION 'stale parameter reached the replacement graph';
    EXCEPTION WHEN SQLSTATE '22G11' THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM ref_b.nodes);
    PERFORM gql.request('SESSION RESET ALL PARAMETERS');
    FOREACH cmd IN ARRAY ARRAY['RETURN TABLE $t AS x','USE $a RETURN CURRENT_GRAPH AS x'] LOOP
        BEGIN
            PERFORM FROM gql.request(cmd) t(x jsonb);
            RAISE EXCEPTION 'retained a session object after reset';
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
    PERFORM gql.drop_graph('ref_a');
    PERFORM gql.drop_graph('ref_b');
END $$;
DROP EXTENSION pg_gql;
SELECT 'semantic checks passed';
