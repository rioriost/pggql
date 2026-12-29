-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
-- Named MATCH cases retain local/extension evidence; empty flags in guarded
-- scopes do not establish that the whole program is minimum-conforming.
SET search_path = pg_catalog, gql;

-- §21.2 SR2, SR9, SR14–20 and GR2–6. Test the exact decimal spelling
-- and binary64 bits independently of the server's float display settings.
DO $numeric_literals$
DECLARE
    max64 constant numeric := trunc(power(2::numeric,1024) - power(2::numeric,971));
    literal text;
    bits text;
    detail text;
BEGIN
    ASSERT (SELECT i::text = '9007199254740993' AND scale(i::numeric) = 0
                   AND a::text = '123.0400' AND b::text = '-0.0100' AND c::text = '1'
            FROM gql.request('RETURN 00_9007199254740993 AS i, 1_2_3.0_4_0_0 AS a, -.01_00 AS b, +1. AS c')
            AS t(i jsonb, a jsonb, b numeric, c numeric));
    ASSERT (SELECT v FROM gql.request('RETURN 1 IS TYPED INTEGER AND 1e0 IS TYPED FLOAT AS v') AS t(v boolean));
    ASSERT (SELECT v FROM gql.request('RETURN -1e0 = -1 AND 1.25e0 > 1 AND +123 < +1.24e2 AS v') AS t(v boolean));
    ASSERT (SELECT v = '1' FROM gql.request('RETURN 1 AS v OFFSET 0_0 LIMIT 0_١') AS t(v jsonb));
    ASSERT NOT EXISTS (SELECT FROM gql.request('RETURN 1 AS v SKIP ٠_1 LIMIT 2') AS t(v jsonb));
    ASSERT NOT EXISTS (SELECT FROM gql.request('RETURN 1 AS v LIMIT 0_0') AS t(v jsonb));
    FOR literal, bits IN VALUES
        ('٠_١.٢_٣E+٠_٢', '405ec00000000000'),
        ('+1.e-0_1', '3fb999999999999a'),
        ('-.125e+01', 'bff4000000000000'),
        ('1.00000000000000011102230246251565404236316680908203125e0', '3ff0000000000000'),
        ('1.00000000000000011102230246251565404236316680908203126e0', '3ff0000000000001'),
        ('1.00000000000000033306690738754696212708950042724609375e0', '3ff0000000000002'),
        ('-1e-324', '8000000000000000'), ('1e-324', '0000000000000000'),
        ('4.9406564584124654e-324', '0000000000000001'),
        ('0e999999999999999999', '0000000000000000'),
        (max64 || 'E0', '7fefffffffffffff'), ('-' || max64 || 'e0', 'ffefffffffffffff')
    LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN ' || literal || ' AS v')), literal;
        ASSERT (SELECT encode(float8send(v),'hex') = bits
                FROM gql.request('RETURN ' || literal || ' AS v') AS t(v float8)), literal;
    END LOOP;
    FOREACH literal IN ARRAY ARRAY[
        '1e309', '-1e309', (max64+1) || 'e0', '-' || (max64+1) || 'e0',
        '1e+999999999999999999', '1.' || repeat('0',16384)
    ] LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN ' || literal || ' AS v') AS t(v float8);
            RAISE EXCEPTION 'accepted an out-of-range literal';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
        END;
    END LOOP;
    -- IE005: the Flagger also rejects this nonconforming literal, but it
    -- does not create a request context or attach a GQL status detail.
    BEGIN
        PERFORM FROM gql.flag('RETURN 1e309 AS v');
        RAISE EXCEPTION 'the Flagger accepted an out-of-range literal';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = '', detail;
    END;
    FOREACH literal IN ARRAY ARRAY['1_', '1__2', '1_.0', '0._1', '1e', '1E+', '1e-_2', '1e1_'] LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN ' || literal || ' AS v') AS t(v jsonb);
            RAISE EXCEPTION 'accepted malformed number %', literal;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
        END;
    END LOOP;
    -- Optional literal-only contexts also accept both signs, only on numbers.
    PERFORM gql.request('SESSION SET VALUE $signed_n = +1_0');
    ASSERT (SELECT v = '10' FROM gql.request('RETURN $signed_n AS v') AS t(v jsonb));
    PERFORM gql.request('SESSION RESET PARAMETER $signed_n');
    ASSERT (SELECT v = '[{"a":10,"b":-7}]' FROM gql.request(
        'RETURN TABLE { RETURN +1_0 AS a, -7 AS b } AS v') AS t(v jsonb));
    BEGIN
        PERFORM FROM gql.request('RETURN TABLE { RETURN +TRUE AS n } AS v') AS t(v jsonb);
        RAISE EXCEPTION 'accepted a sign on a boolean';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
END $numeric_literals$;

-- §§4.7.3 step 4(e) and 21.2 SR 18, 20. An unrepresentable literal
-- violates a syntax rule even if its value would never be evaluated.
-- End an unsuccessful procedure's transaction outside its handler.
-- The graph and session context must be available in the next one.
DO $literal_range_status$
DECLARE
    t record;
    q text;
    route text;
    detail text;
    marker text;
    rows_seen integer;
    requests integer := 0;
    controls integer := 0;
    evaluated integer := 0;
BEGIN
    PERFORM gql.request('CREATE GRAPH literal_range_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH literal_range_probe');
    COMMIT;
    FOR t IN SELECT * FROM (VALUES
        ('1e309','GQL FLOAT literal is out of range'),
        ('-1e309','GQL FLOAT literal is out of range'),
        ('1.'||repeat('0',16384),'GQL exact numeric literal is out of range')
    ) literals(token,reason)
    CROSS JOIN (VALUES
        ('RETURN %s AS v',NULL,true),
        ('RETURN CASE WHEN FALSE THEN %s ELSE 1e0 END AS v',NULL,true),
        ('MATCH (:Absent) RETURN %s AS v',NULL,true),
        ('RETURN %s AS v,',NULL,true),
        ('RETURN EXISTS { RETURN %s AS v } AS v',NULL,true),
        ('RETURN FALSE AND EXISTS { RETURN %s AS v, } AS x',NULL,false),
        ('RETURN (%s AS v',NULL,false),
        ('RETURN ,%s AS v','expected a GQL scalar expression',false),
        ('RETURN %s AS v,$missing AS x',NULL,false),
        ('RETURN $missing AS x,%s AS v','missing GQL parameter "missing"',false),
        ('RETURN 1/0 AS x,%s AS v',NULL,false),
        ('RETURN %s AS v,1/0 AS x',NULL,false)
    ) forms(pattern,prior,compare_routes)
    LOOP
        q:=format(t.pattern,t.token);
        BEGIN
            PERFORM FROM gql.request(q) r(v float8);
            RAISE EXCEPTION 'accepted invalid literal in %',t.pattern;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL,marker=PG_EXCEPTION_CONTEXT;
            ASSERT detail='Status: error: syntax error or access rule violation',detail;
            ASSERT split_part(marker,E'\n',1)='GQL request exception 42000',marker;
            -- The first parser diagnostic distinguishes failures sharing 42000.
            ASSERT SQLERRM=coalesce(t.prior,t.reason),t.pattern||': '||SQLERRM;
            requests:=requests+1;
        END;
        IF t.compare_routes THEN
            FOREACH route IN ARRAY ARRAY['query','flag','graph'] LOOP
                BEGIN
                    IF route='query' THEN PERFORM FROM gql.query(NULL,q) r(v float8);
                    ELSIF route='flag' THEN PERFORM FROM gql.flag(q);
                    ELSE PERFORM FROM gql.flag(q,'literal_range_probe'); END IF;
                    RAISE EXCEPTION '% accepted an out-of-range literal in %',route,t.pattern;
                EXCEPTION WHEN numeric_value_out_of_range THEN
                    GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL,marker=PG_EXCEPTION_CONTEXT;
                    ASSERT detail='' AND strpos(marker,'GQL request exception ')=0,route;
                    controls:=controls+1;
                END;
            END LOOP;
        END IF;
    END LOOP;
    ASSERT requests=36 AND controls=45;

    -- The same token inside a string is data. CAST and arithmetic can
    -- overflow only after syntax validation and only on a reached row.
    FOR t IN SELECT * FROM (VALUES
        ('CAST(''1e309'' AS INT)','integer'),('CAST(''2147483648'' AS INT)','integer'),
        ('CAST(2147483648 AS INT)','integer'),('1e308 * 2e0','float8')
    ) expressions(body,carrier) LOOP
        q:=format('RETURN CASE WHEN FALSE THEN %s ELSE 1e0 END AS v',t.body);
        ASSERT (SELECT v=1 FROM gql.request(q) r(v float8)),q;
        q:=format('MATCH (:Absent) RETURN %s AS v',t.body);
        EXECUTE format('SELECT v FROM gql.request($1) r(v %s)',t.carrier) USING q;
        GET DIAGNOSTICS rows_seen=ROW_COUNT;
        ASSERT rows_seen=0,q;
        evaluated:=evaluated+2;
        FOREACH q IN ARRAY ARRAY[format('RETURN %s AS v',t.body),
                                format('RETURN EXISTS { RETURN %s AS v } AS v',t.body)] LOOP
            BEGIN
                EXECUTE format('SELECT v FROM gql.request($1) r(v %s)',
                    CASE WHEN strpos(q,'EXISTS')>0 THEN 'boolean' ELSE t.carrier END) USING q;
                RAISE EXCEPTION 'missed value overflow in %',q;
            EXCEPTION WHEN numeric_value_out_of_range THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL,marker=PG_EXCEPTION_CONTEXT;
                ASSERT detail='Status: error: data exception - numeric value out of range',detail;
                ASSERT split_part(marker,E'\n',1)='GQL request exception 22003',marker;
                evaluated:=evaluated+1;
            END;
            ROLLBACK;
        END LOOP;
        BEGIN
            PERFORM FROM gql.request(format('RETURN %s AS v,',t.body)) r(v float8);
            RAISE EXCEPTION 'accepted trailing comma after %',t.body;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
            ASSERT detail='Status: error: syntax error or access rule violation',detail;
            ASSERT SQLERRM='expected a GQL scalar expression',SQLERRM;
        END;
        evaluated:=evaluated+1;
    END LOOP;
    ASSERT evaluated=20;
    PERFORM gql.request('DROP GRAPH literal_range_probe SESSION CLOSE');
END $literal_range_status$;

-- §18.9 SR 32, 39, 44. The full-width preferred name of an inferred
-- decimal must be usable without constructing the exclusive limit 10^131072.
DO $wide_decimal$
DECLARE
    full_value constant numeric := (repeat('9',131072) || '.' || repeat('9',16383))::numeric;
    args gql.parameter[];
    q text;
    result numeric;
BEGIN
    FOREACH result IN ARRAY ARRAY[full_value, -full_value] LOOP
        args := ARRAY[ROW('d',gql.pack_property_scalar(result))::gql.parameter];
        ASSERT (SELECT v AND NOT n AND NOT m FROM gql.request(
            'RETURN $d IS TYPED DECIMAL(147455,16383) AS v,
                    $d IS TYPED DECIMAL(147454,16383) AS n,
                    $d IS TYPED DECIMAL(147454,16382) AS m',args)
            AS r(v boolean,n boolean,m boolean));
        ASSERT (SELECT v = result AND scale(v) = 16383 FROM gql.request(
            'RETURN CAST($d AS DECIMAL(147455,16383)) AS v',args) AS r(v numeric));
        ASSERT (SELECT v = result AND scale(v) = 16383 FROM gql.request(
            'LET x TYPED DEC(147455,16383) = $d RETURN x AS v',args) AS r(v numeric));
    END LOOP;
    ASSERT (SELECT scale(v) = 16383 AND v = 1 FROM gql.request(
        'RETURN CAST(1 AS DECIMAL(147455,16383)) AS v') AS r(v numeric));
    ASSERT (SELECT v = 0 AND scale(v) = 16383 FROM gql.request(
        'RETURN CAST(0 AS DECIMAL(16383,16383)) AS v') AS r(v numeric));
    ASSERT (SELECT v = 1 AND scale(v) = 0 FROM gql.request(
        'RETURN CAST(1 AS DECIMAL(131072)) AS v') AS r(v numeric));
    ASSERT (SELECT v = 1 AND scale(v) = 1001 FROM gql.request(
        'RETURN CASE WHEN TRUE THEN 1 ELSE CAST(0 AS DEC(1001,1001)) END AS v') AS r(v numeric));
    FOREACH q IN ARRAY ARRAY['DEC(131073)','DEC(147456,16383)','DEC(147455,16384)','DEC(16384,16384)'] LOOP
        BEGIN
            PERFORM v FROM gql.request('RETURN 1 IS TYPED ' || q || ' AS v') AS r(v boolean);
            RAISE EXCEPTION 'accepted decimal outside carrier limits for %',q;
        EXCEPTION WHEN SQLSTATE '54000' THEN NULL;
        END;
    END LOOP;

    ASSERT (SELECT v = 0.25 AND scale(v) = 16383 FROM gql.request(
        'LET x TYPED DECIMAL(147455,16383) = 0.25e0 RETURN x AS v') AS r(v numeric));
    BEGIN
        PERFORM gql._check_type_bounds(1::numeric,1,1,32);
        RAISE EXCEPTION 'accepted a nonzero binary integer scale';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM gql._check_type_bounds(1::numeric,3,16383,147456);
        RAISE EXCEPTION 'accepted an oversized decimal bound';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM gql._assign_scalar(gql.pack_property_scalar(1::numeric),ARRAY[4,3,16384,147455]);
        RAISE EXCEPTION 'accepted an oversized assignment scale';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;

    -- Closed-graph CHECK constraints receive the same dimensions. One
    -- column admits the full signed value and one permits one digit less.
    PERFORM gql.execute_ddl('CREATE GRAPH wide_decimal_test {
        NODE TYPE N LABEL N { d DECIMAL(147455,16383), small_d DECIMAL(147454,16383) } }');
    PERFORM FROM gql.execute('wide_decimal_test','INSERT (:N {d:1})') AS t(k bigint);
    UPDATE wide_decimal_test.nodes SET properties = jsonb_build_object('d',-full_value);
    ASSERT (SELECT (properties->>'d')::numeric = -full_value FROM wide_decimal_test.nodes);
    BEGIN
        UPDATE wide_decimal_test.nodes SET properties = jsonb_build_object('small_d',full_value);
        RAISE EXCEPTION 'accepted a too-wide stored integer part';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    PERFORM gql.execute_ddl('DROP GRAPH wide_decimal_test');
END $wide_decimal$;

-- The short decimal in a projected JSON object is a transport format.
-- Numeric operators must use the field's type after assignment.
DO $numeric_fields$
DECLARE
    r record;
BEGIN
    SELECT * INTO STRICT r FROM gql.request(
        'LET x TYPED RECORD {a FLOAT32, b RECORD {c FLOAT}, d DECIMAL(3,2)}
           = {a:1.000000059604644775390625000001, b:{c:0.1}, d:0.1}
         RETURN x.a AS raw_value, x.a = 1.00000011920928955078125e0 AS rounded,
                x.b.c = 0.1e0 AS approx_eq, 0.1e0 = x.b.c AS reverse_eq,
                x.b.c > 0.1 AS greater, x.d = 0.1 AS decimal_eq, x.d <> 0.1e0 AS differs,
                COALESCE(x.b.c, 1) = 0.1e0 AS chosen,
                CASE x.b.c WHEN 0.1e0 THEN TRUE ELSE FALSE END AS matched,
                NULLIF(x.b.c, 0.1e0) IS NULL AS removed,
                x.b.c + 1 = 1.1e0 AS added')
        AS t(v jsonb, rounded boolean, approx_eq boolean, reverse_eq boolean, greater boolean,
             decimal_eq boolean, differs boolean, chosen boolean, matched boolean, removed boolean, added boolean);
    ASSERT r.v = '1.0000001192092896' AND r.rounded AND r.approx_eq AND r.reverse_eq AND r.greater;
    ASSERT r.decimal_eq AND r.differs AND r.chosen AND r.matched AND r.removed AND r.added;
    ASSERT (SELECT ok FROM gql.request('RETURN {a:0.1e0}.a = 0.1e0 AND {a:0.1e0}.a <> 0.1 AS ok') AS t(ok boolean));
    ASSERT (SELECT eq AND gt AND matched AND chosen AND v = '0.1' FROM gql.request(
        'LET x TYPED RECORD {a INT8|FLOAT} = {a:0.1}
         RETURN 0.1e0 = x.a AS eq, 0.1 < x.a AS gt,
                CASE x.a WHEN 0.1e0 THEN TRUE ELSE FALSE END AS matched,
                COALESCE(x.a, 1) = 0.1e0 AS chosen, x.a AS v')
        AS t(eq boolean, gt boolean, matched boolean, chosen boolean, v jsonb));
    ASSERT (SELECT ok FROM gql.request(
        'LET x TYPED RECORD {a INT8|FLOAT} = {a:1}
         RETURN CAST(x.a AS INT) = 1 AND NULLIF(x.a, 1) IS NULL
                AND NULLIF(x.a, 0.1e0) IS NOT NULL AS ok') AS t(ok boolean));
    ASSERT (SELECT ok FROM gql.request(
        'LET x TYPED RECORD {a INT8|FLOAT} = {a:0.1}
         RETURN COALESCE(COALESCE(x.a, 0), 0) = 0.1e0 AND COALESCE(x.a, 0) + 0 = 0.1e0
                AND NULLIF(x.a, 0.1e0) IS NULL AS ok') AS t(ok boolean));
    -- Only b changes. All fields must come from the same successful record.
    FOR r IN SELECT * FROM (VALUES ('1',false), ('0.25',true)) AS inputs(b,approx) LOOP
        ASSERT (SELECT typ = r.approx AND ae = r.approx AND ee <> r.approx AND same
                FROM gql.request(
                    'LET x TYPED RECORD {a DECIMAL(3,2),b INT8}|RECORD {a FLOAT,b FLOAT}
                         = {a:0.1,b:' || r.b || '}
                     RETURN x.a IS TYPED FLOAT AS typ, x.a = 0.1e0 AS ae,
                            x.a = 0.1 AS ee, x.a = x.a AS same_value')
                AS t(typ boolean, ae boolean, ee boolean, same boolean));
    END LOOP;
END $numeric_fields$;

-- §4.7.3(4), §17.2, §23.1: resolve graphs during program determination.
-- Use a fresh principal with no home graph, regardless of the test runner.
BEGIN;
CREATE ROLE gql_diag_owner;
GRANT USAGE ON SCHEMA gql TO gql_diag_owner;
SELECT format('GRANT CREATE ON DATABASE %I TO gql_diag_owner', current_database()) \gexec
CREATE SCHEMA diag_shadow;
SET LOCAL SESSION AUTHORIZATION gql_diag_owner;
DO $graph_diagnostics$
DECLARE
    stmt text;
    detail text;
BEGIN
    FOR stmt IN VALUES
        ('USE /diag_missing RETURN 1 AS v'),
        ('USE ./diag_shadow MATCH (n) RETURN 1 AS v'),
        ('USE HOME_GRAPH MATCH (n) RETURN 1 AS v'),
        ('SELECT COUNT(*) AS v FROM HOME_PROPERTY_GRAPH MATCH (n)'),
        ('SELECT COUNT(*) AS v FROM /diag_missing MATCH (n)'),
        ('RETURN GRAPH /diag_missing AS v'),
        ('RETURN CASE WHEN FALSE THEN GRAPH /diag_missing ELSE GRAPH /diag_shadow END AS v'),
        ('USE /diag_missing RETURN 1 / 0 AS v LIMIT 0')
    LOOP
        BEGIN
            PERFORM FROM gql.request(stmt) AS q(v jsonb);
            RAISE EXCEPTION 'unresolved graph in %', stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: syntax error or access rule violation', stmt || ': ' || detail;
            ASSERT SQLERRM IN ('GQL graph "diag_missing" does not exist',
                'GQL graph "diag_shadow" does not exist', 'the current role has no GQL home graph'),
                stmt || ': ' || SQLERRM;
        END;
    END LOOP;
    -- SQL entry points retain PostgreSQL's original diagnostics.
    BEGIN
        PERFORM FROM gql.query('diag_missing', 'RETURN 1 AS v') AS q(v jsonb);
        RAISE EXCEPTION 'direct query used a nonexistent graph';
    EXCEPTION WHEN invalid_schema_name THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(NULL, 'RETURN HOME_GRAPH AS v') AS q(v jsonb);
        RAISE EXCEPTION 'direct query used an unset home graph';
    EXCEPTION WHEN undefined_object THEN NULL;
    END;
    PERFORM gql.request('SESSION SET VALUE $saved = 7');
    FOR stmt IN VALUES
        ('SESSION SET GRAPH CURRENT_GRAPH'),
        ('SESSION SET GRAPH HOME_GRAPH'),
        ('SESSION SET GRAPH /diag_missing'),
        ('SESSION SET GRAPH $g = /diag_shadow'),
        ('SESSION SET GRAPH $not_set'),
        ('SESSION SET TABLE $t = $not_set'),
        ('SESSION SET VALUE $saved = TRUE')
    LOOP
        BEGIN
            PERFORM gql.request('SESSION SET VALUE $saved = 8 ' || stmt || ' SESSION CLOSE');
            RAISE EXCEPTION 'invalid graph or assignment in %', stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: syntax error or access rule violation', stmt || ': ' || detail;
        END;
        ASSERT (SELECT v = 7 FROM gql.request('RETURN $saved AS v') AS q(v numeric)),
            'a failed request changed session state or closed the session';
    END LOOP;
    -- A mapped name can be resolved explicitly after replacement. The old
    -- session binding still refers to the deleted graph and must raise 22G11.
    PERFORM gql.request('CREATE GRAPH /diag_shadow ANY');
    PERFORM gql.request('SESSION SET GRAPH diag_shadow');
    PERFORM gql.request('CREATE OR REPLACE GRAPH diag_shadow ANY');
    ASSERT (SELECT v = 0 FROM gql.request('USE /diag_shadow MATCH (n) RETURN COUNT(*) AS v GROUP BY ()')
            AS q(v bigint));
    BEGIN
        PERFORM FROM gql.request('MATCH (n) RETURN n') AS q(n gql.typed_node_value);
        RAISE EXCEPTION 'a deleted session graph was rebound by name';
    EXCEPTION WHEN SQLSTATE '22G11' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - reference value, referent deleted', detail;
    END;
    PERFORM gql.request('SESSION CLOSE');
END $graph_diagnostics$;

-- §§4.7.5 and 11.1. USE itself reads the incoming graph reference,
-- including in branches which return a constant or never produce a row.
DO $graph_resolution$
DECLARE
    stmt text;
    detail text;
BEGIN
    ASSERT (SELECT ok FROM gql.request('RETURN TRUE AS ok') AS t(ok boolean));
    FOR stmt IN VALUES
        ('USE CURRENT_GRAPH RETURN TRUE AS ok'),
        ('USE CURRENT_PROPERTY_GRAPH RETURN TRUE AS ok LIMIT 0'),
        ('RETURN TRUE AS ok NEXT USE CURRENT_GRAPH RETURN TRUE AS ok'),
        ('RETURN TRUE AS ok UNION ALL USE CURRENT_GRAPH RETURN TRUE AS ok'),
        ('USE CURRENT_GRAPH RETURN 1/0 AS ok LIMIT 0')
    LOOP
        BEGIN
            PERFORM FROM gql.request(stmt) AS t(ok boolean);
            RAISE EXCEPTION 'missing graph in %',stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM = 'this GQL expression requires a working graph',stmt;
            ASSERT detail = 'Status: error: syntax error or access rule violation',stmt;
        END;
    END LOOP;
    PERFORM gql.request('CREATE GRAPH /site_a ANY CREATE GRAPH ./site_b ANY');
    PERFORM gql.request('USE /site_b INSERT (:B)');
    PERFORM gql.request('SESSION SET GRAPH site_a');
    ASSERT (SELECT g = '"site_a"' AND is_graph FROM gql.request(
        'USE CURRENT_GRAPH RETURN CURRENT_PROPERTY_GRAPH AS g, CURRENT_GRAPH IS TYPED GRAPH AS is_graph')
        AS t(g jsonb,is_graph boolean));
    ASSERT (SELECT g = '"site_b"' AND h = g FROM gql.request(
        'USE ./site_b CALL { USE CURRENT_PROPERTY_GRAPH RETURN CURRENT_GRAPH AS g }
         RETURN g, CURRENT_GRAPH AS h') AS t(g jsonb,h jsonb));
    ASSERT (SELECT c = 1 FROM gql.request(
        'USE site_b SELECT COUNT(*) AS c FROM CURRENT_PROPERTY_GRAPH MATCH (:B)') AS t(c bigint));
    ASSERT (SELECT c = 0 FROM gql.request(
        'SELECT COUNT(*) AS c FROM CURRENT_GRAPH MATCH (:B)') AS t(c bigint));
    ASSERT (SELECT g = '"site_a"' FROM gql.request(
        'USE site_b RETURN TRUE AS ok NEXT USE CURRENT_GRAPH RETURN CURRENT_GRAPH AS g') AS t(g jsonb));
    PERFORM gql.request('CREATE OR REPLACE GRAPH site_a ANY');
    ASSERT (SELECT ok FROM gql.request('USE ./site_a RETURN TRUE AS ok') AS t(ok boolean));
    BEGIN
        PERFORM FROM gql.request('USE CURRENT_PROPERTY_GRAPH RETURN TRUE AS ok') AS t(ok boolean);
        RAISE EXCEPTION 'a stale working site silently resolved to a replacement';
    EXCEPTION WHEN SQLSTATE '22G11' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - reference value, referent deleted';
    END;
    PERFORM gql.request('SESSION CLOSE');
END $graph_resolution$;

-- §§6 and 9.1–9.2. Select the graph through the session's initial
-- home setting, without USE or SESSION SET. A change to the home
-- association takes effect only when a new session is initialized.
RESET SESSION AUTHORIZATION;
ALTER ROLE gql_diag_owner SET pg_gql.home_graph = 'site_b';
SET LOCAL SESSION AUTHORIZATION gql_diag_owner;
DO $program_scope$
DECLARE
    stmt text;
    depth integer;
BEGIN
    FOR depth IN SELECT * FROM unnest(ARRAY[0,1,2,40]) LOOP
        stmt := repeat('{ ',depth) || 'MATCH (n:B) RETURN n' || repeat(' }',depth);
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(stmt)
                     ORDER BY character_position,feature_id) =
            CASE WHEN depth=0 THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,stmt;
        ASSERT (SELECT count(*) = 1 AND bool_and((n).graph = 'site_b')
            FROM gql.request(stmt) AS t(n gql.typed_node_value)),stmt;
        stmt := repeat('{ ',depth) || 'MATCH (n:B) WHERE FALSE RETURN n' || repeat(' }',depth);
        ASSERT NOT EXISTS (SELECT FROM gql.request(stmt) AS t(n gql.typed_node_value)),stmt;
    END LOOP;
    -- All parent spellings in one catalog statement still resolve to
    -- the same root. The working graph does not become the parent.
    PERFORM gql.request('CREATE GRAPH program_peer ANY DROP GRAPH HOME_SCHEMA/program_peer
                         CREATE GRAPH CURRENT_SCHEMA/program_peer ANY DROP GRAPH /program_peer');
    ASSERT to_regnamespace('program_peer') IS NULL;
    FOR stmt IN VALUES
        ('{ CREATE GRAPH program_peer ANY }'),
        ('{ { DROP GRAPH site_b } }'),
        ('{ MATCH (n) DELETE n }'),
        ('{ RETURN TRUE AS ok DROP GRAPH site_b }'),
        ('{ MATCH (n) }'),
        ('{ RETURN TRUE AS ok } RETURN FALSE AS ok')
    LOOP
        BEGIN
            PERFORM FROM gql.request(stmt) AS t(ok boolean);
            RAISE EXCEPTION 'invalid query specification executed: %',stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT to_regnamespace('program_peer') IS NULL;
            ASSERT (SELECT count(*) = 1 FROM site_b.nodes);
        END;
    END LOOP;
END $program_scope$;
RESET SESSION AUTHORIZATION;
ALTER ROLE gql_diag_owner SET pg_gql.home_graph = 'site_a';
SET LOCAL SESSION AUTHORIZATION gql_diag_owner;
DO $program_reopen$
BEGIN
    ASSERT (SELECT ok FROM gql.request('{ MATCH (:B) RETURN TRUE AS ok }') AS t(ok boolean));
    PERFORM gql.request('SESSION CLOSE');
    ASSERT NOT EXISTS (SELECT FROM gql.request('{ MATCH (n) RETURN n }') AS t(n gql.typed_node_value));
    PERFORM gql.request('SESSION CLOSE');
END $program_reopen$;
ROLLBACK;
SELECT 'graph diagnostics checked';

-- §§16.3, 16.4 and 16.7. Parallel edges, a loop and disconnected
-- patterns distinguish paths, anonymous elements and projected rows.
-- Keep the pattern input across requests, including after expected
-- execution failures. Drop both graphs before closing the session.
DO $pattern_elements$
DECLARE
    stmt text;
    expected integer;
    actual bigint;
    inline_step text;
    bare_step text;
    predicate text;
    baseline text[];
    observed text[];
BEGIN
    FOR stmt IN VALUES ('()'), ('(a)'), ('(a:P)'), ('()-[e IS L]->()')
    LOOP
        BEGIN
            PERFORM FROM gql.request('MATCH '||stmt||' RETURN TRUE AS ok') AS t(ok boolean);
            RAISE EXCEPTION 'MATCH without a working graph succeeded: %',stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM = 'this GQL expression requires a working graph';
        END;
    END LOOP;
    PERFORM gql.request('CREATE GRAPH patt ANY');
    ASSERT NOT EXISTS (SELECT FROM gql.request('USE patt MATCH (z)-[e]->(a) RETURN *')
        AS t(a gql.typed_node_value, e gql.typed_edge_value, z gql.typed_node_value));
    PERFORM gql.request('SESSION SET GRAPH patt');
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH () RETURN TRUE AS ok') AS t(ok boolean));
    PERFORM gql.request('USE patt INSERT (a:P {k:1,s:1})-[:L {k:1,s:7}]->(b:P {k:2,s:1})
        -[:M {k:2}]->(c:Q {k:3}), (a)-[:L {k:1,s:7}]->(b), (c)-[:N {k:3}]->(c)');
    FOR stmt, expected IN VALUES
        ('()',3), ('(:P)',2), ('(IS Q)',1), ('(a:Missing)',0),
        ('()-[]->()',4), ('()<-[]-()',4), ('()-[]-()',7),
        ('(a)-[]-(a)',1), ('(a)-[]->(a)',1), ('(a)<-[]-(a)',1),
        ('(a)-[e:L]-(b)',4), ('(a:Q)<-[e:M]-(b:P)',1),
        ('(a:Q)-[e:M]->(b:P)',0), ('(a:Q)-[e:M]-(b:P)',1),
        ('(:P)-[:L]->(:P)',2), ('(:P)-[:L]->()-[:M]->(:Q)',2),
        ('(a IS P WHERE a.k=1)-[e IS L WHERE e.s=7]->(b WHERE b.k=2)',2),
        ('(a WHERE a.k=1)<-[e WHERE e.s=7]-(b)',0),
        ('(a WHERE a.k=2)<-[e WHERE e.s=7]-(b)',2),
        ('(a:P)-[e:L WHERE e.k=2]-(b:P)',0),
        ('(a:P WHERE a.absent=1)',0), ('(a:P) WHERE a.absent=1',0),
        ('(a:P {k:1+0,s:1})',1), ('(a:P {k:1,s:2})',0),
        ('(a:P {k:1,k:2})',0), ('(a:P {k:NULL})',0), ('({k:1+1})',1),
        ('(:P {k:1,s:1})-[e:L {k:1,s:7}]->(b:P {k:2})',2),
        ('({k:2,s:1})<-[{s:7,k:1}]-({k:1})',2),
        ('({k:2})<-[{s:7,k:2}]-({k:1})',0),
        ('({k:1})-[{k:1}]-({k:2})',2),
        ('(a:P)-[e:L]->(b) WHERE a.k=1 AND b.k=2 AND e.s=7',2),
        ('(a:P)-[e:L]->(b) WHERE a.k=2',0),
        ('(a:P), (b:P)',4), ('(a:P), (a:P)',2), ('(a:P), (a:Q)',0),
        ('(a:P)-[e:L]->(b), (a)-[e]->(b)',2),
        ('(a:P)-[:L]->(b), (a)-[:L]->(b)',4),
        ('(a:P)-[e:L]->(b), (b)<-[f:L]-(a) WHERE e=f',2),
        ('(a:P)-[e:L]->(b), (b)<-[f:L]-(a) WHERE e<>f',2),
        ('(x)-[e]->(y), (y)-[e]->(x)',1),
        ('(a:P)-[e:L]-(b)-[e]-(a)',4)
    LOOP
        SELECT count(*) INTO actual FROM gql.request('MATCH ' || stmt || ' RETURN TRUE AS ok') AS t(ok boolean);
        ASSERT actual = expected, format('%s produced %s instead of %s', stmt, actual, expected);
    END LOOP;
    -- Distinct element identities survive implicit YIELD even if all
    -- requested properties match. A generated name must not enter RETURN *.
    ASSERT (SELECT count(*) = 2 AND count(DISTINCT (e).id) = 2
               AND bool_and((z).id = (e).source AND (a).id = (e).target)
        FROM gql.request('MATCH (z:P {k:1})-[e:L]->(a:P {k:2}) RETURN *')
        AS t(a gql.typed_node_value, e gql.typed_edge_value, z gql.typed_node_value));
    ASSERT (SELECT count(*) = 2 AND bool_and((z).labels = ARRAY['P'])
        FROM gql.request('MATCH (z:P)-[{s:7}]->({k:2}) RETURN *') AS t(z gql.typed_node_value));
    -- §16.7 SR 12 and 14(c,d). Compare the inline form with a filtered
    -- subpath before and after supplying both empty endpoint patterns.
    -- Include every edge identity so parallel edges cannot collapse.
    FOR inline_step, bare_step, predicate, expected IN VALUES
        ('-[e:L WHERE e.s=7]->','-[e:L]->','e.s=7',2),
        ('<-[e:L WHERE e.s=7]-','<-[e:L]-','e.s=7',2),
        ('-[e:L WHERE e.s=7]-','-[e:L]-','e.s=7',4),
        ('-[e:N WHERE e.k=3]-','-[e:N]-','e.k=3',1),
        ('-[e:L {k:1,s:7}]->','-[e:L]->','e.k=1 AND e.s=7',2),
        ('-[e:L WHERE e.k=2]->','-[e:L]->','e.k=2',0)
    LOOP
        SELECT array_agg(format('%s:%s:%s',(z).id,(e).id,(a).id) ORDER BY (z).id,(e).id,(a).id)
          INTO baseline FROM gql.request('MATCH (z)'||inline_step||'(a) RETURN z,e,a')
          AS t(z gql.typed_node_value,e gql.typed_edge_value,a gql.typed_node_value);
        ASSERT coalesce(cardinality(baseline),0) = expected,inline_step;
        FOR stmt IN VALUES
            ('MATCH (z) ('||bare_step||' WHERE '||predicate||') (a) RETURN z,e,a'),
            ('MATCH (z) (()'||bare_step||'() WHERE '||predicate||') (a) RETURN z,e,a')
        LOOP
            SELECT array_agg(format('%s:%s:%s',(z).id,(e).id,(a).id) ORDER BY (z).id,(e).id,(a).id)
              INTO observed FROM gql.request(stmt)
              AS t(z gql.typed_node_value,e gql.typed_edge_value,a gql.typed_node_value);
            ASSERT observed IS NOT DISTINCT FROM baseline,stmt;
        END LOOP;
    END LOOP;
    -- §16.3 SR 21 introduces a private name for an anonymous edge.
    -- Project endpoints alone in the explicit equivalent.
    SELECT array_agg(format('%s:%s',(z).id,(a).id) ORDER BY (z).id,(a).id)
      INTO baseline FROM gql.request('MATCH (z)-[:L {s:7}]->(a) RETURN *')
      AS t(a gql.typed_node_value,z gql.typed_node_value);
    SELECT array_agg(format('%s:%s',(z).id,(a).id) ORDER BY (z).id,(a).id)
      INTO observed FROM gql.request('MATCH (z) (()-[e:L]->() WHERE e.s=7) (a) RETURN z,a')
      AS t(z gql.typed_node_value,a gql.typed_node_value);
    ASSERT cardinality(baseline) = 2 AND observed = baseline;
    UPDATE patt.edges SET directed = false WHERE label = 'M';
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH ()-[:M]->() RETURN TRUE AS ok') AS t(ok boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH ()<-[:M]-() RETURN TRUE AS ok') AS t(ok boolean));
    ASSERT (SELECT count(*) = 2 FROM gql.request('MATCH ()-[:M]-() RETURN TRUE AS ok') AS t(ok boolean));
    UPDATE patt.edges SET directed = true WHERE label = 'M';
    FOR stmt IN VALUES
        ('(a)-[a]->(b)'), ('(a), ()-[a]-()'), ('()-[x]->(), (x)'),
        ('(WHERE TRUE)'), ('(:P WHERE TRUE)'), ('()-[WHERE TRUE]->()'),
        ('()<-[:L WHERE TRUE]-()'), ('()-[WHERE TRUE]-()'),
        ('(a {})'), ('(a {k:1,})'), ('(a {k:1} WHERE a.k=1)'),
        ('(a) - [e]->(b)'), ('(a)<-[e] - (b)'), ('(a)-[e] ->(b)'),
        ('(a)<-[e]--[f]->(b)'), ('()-->()')
    LOOP
        BEGIN
            PERFORM FROM gql.request('MATCH ' || stmt || ' RETURN TRUE AS ok') AS t(ok boolean);
            RAISE EXCEPTION 'invalid pattern accepted: %', stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    -- §16.7 SR 2–4. The path also contains the predicate tokens. A
    -- multiplication or division on the right must not hide adjacent '-'.
    PERFORM set_config('pg_gql.allow_double_minus_comments', 'off', true);
    FOR stmt IN VALUES
        ('MATCH (n WHERE 1--2*3=7)'),
        ('MATCH (n WHERE 1--2/2=2)'),
        ('MATCH (n {k:1--2*3})'),
        ('MATCH ()-[e WHERE 1--2*3=7]->()'),
        ('MATCH ()<-[e {k:1--2*3}]-()'),
        ('MATCH (n WHERE EXISTS { MATCH (m) } AND 1--2*3=7)'),
        ('MATCH (n) WHERE EXISTS { MATCH (m WHERE 1--2*3=7) }')
    LOOP
        stmt := stmt || ' RETURN TRUE AS ok';
        BEGIN
            PERFORM FROM gql.request(stmt) AS t(ok boolean);
            RAISE EXCEPTION 'accepted adjacent minus signs: %', stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.flag(stmt);
            RAISE EXCEPTION 'flagger accepted adjacent minus signs: %', stmt;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;
    FOR stmt IN VALUES
        ('MATCH (n WHERE 1- -2*3=7)'),
        ('MATCH (n WHERE 1-/**/-2*3=7)'),
        ($q$MATCH (n WHERE '--'='--')$q$),
        ('MATCH (n) WHERE 1--2*3=7'),
        ('MATCH (n) WHERE EXISTS { MATCH (m) } AND 1--2*3=7')
    LOOP
        stmt := stmt || ' RETURN TRUE AS ok';
        ASSERT (SELECT count(*) = 3 FROM gql.request(stmt) AS t(ok boolean)), stmt;
        PERFORM FROM gql.flag(stmt);
    END LOOP;
    PERFORM set_config('pg_gql.allow_double_minus_comments', 'on', true);
    stmt := E'MATCH (n WHERE 1--2*3\n=1) RETURN TRUE AS ok';
    ASSERT (SELECT count(*) = 3 FROM gql.request(stmt) AS t(ok boolean)), stmt;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(stmt)
                 ORDER BY character_position,feature_id)=ARRAY['GA04@1','GB02@'||strpos(stmt,'--')],stmt;
    PERFORM set_config('pg_gql.allow_double_minus_comments', 'off', true);
END $pattern_elements$;

-- §§16.3–16.7. Both record headings are empty, even with several
-- paths. Count the matches before any DISTINCT and check every value.
DO $anonymous_patterns$
DECLARE
    pattern text;
    q text;
    expected integer;
BEGIN
    FOR pattern, expected IN VALUES
        ('()',3), ('(:Missing)',0), ('(:P)',2), ('(IS Q)',1),
        ('(:P), (:Q)',2), ('(:P), (:Q) WHERE TRUE',2),
        ('(:P), (:Q) WHERE FALSE',0), ('(:P), (:Q) WHERE UNKNOWN',0),
        ('()-[]->()',4), ('()<-[]-()',4), ('()-[]-()',7),
        ('(IS P)-[IS L]->(:P)',2), ('(:P)-[:L]->()-[:M]->(:Q)',2),
        ('(:Q)<-[:M]-(:P)',1), ('(:Q)-[:M]->(:P)',0),
        -- §16.3 SR21 introduces the equality for each property.
        ('(:P {k:1,s:1})',1), ('(:P {k:1,s:2})',0), ('()-[IS L {s:7}]->()',2),
        -- ID086 allows the same loop twice in a path and the same
        -- edge in both paths. Edge uniqueness would give 0 and 2.
        ('()-[:N]->()-[:N]->()',1), ('()-[:L]->(), ()-[:L]->()',4),
        ('() WHERE 1--2*3=7',3)
    LOOP
        q := 'MATCH ' || pattern || ' RETURN TRUE AS ok';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)), q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'patt')), q;
        ASSERT (SELECT count(*)=expected AND count(*) FILTER (WHERE ok IS TRUE)=expected
                FROM gql.request(q) AS t(ok boolean)), q;
    END LOOP;

    -- §16.7 SR2–4 apply inside a path. The property map introduces a
    -- private variable and an implicit comparison, tested separately.
    FOR pattern IN VALUES ('({k:1- -2})'), ('({k:1-/**/-2})')
    LOOP
        q := 'MATCH ' || pattern || ' RETURN TRUE AS ok';
        ASSERT (SELECT count(*)=1 AND bool_and(ok IS TRUE)
                FROM gql.request(q) AS t(ok boolean)), q;
    END LOOP;
    FOR pattern IN VALUES ('({k:1--2*3})'), ('({k:1,})'), ('(:P WHERE TRUE)'),
        ('() - []->()'), ('()<-[] - ()'), ('()-[] ->()')
    LOOP
        q := 'MATCH ' || pattern || ' RETURN TRUE AS ok';
        BEGIN
            PERFORM FROM gql.request(q) AS t(ok boolean);
            RAISE EXCEPTION 'invalid anonymous pattern accepted: %', q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
END $anonymous_patterns$;

-- §§5.3.2.6 and 16.7 SR 14. Inserted endpoints are anonymous.
-- G047 belongs to the edge, even with both neighbours omitted.
DO $implicit_endpoints$
DECLARE
    e text;
    f text;
    q text;
    path text;
    expected text[];
    actual text[];
    wanted int[];
    slot int;
BEGIN
    FOREACH e IN ARRAY ARRAY['-[e]->','<-[e]-','-[e]-'] LOOP
        FOREACH f IN ARRAY ARRAY['-[f]->','<-[f]-','-[f]-'] LOOP
            FOR slot IN 0..7 LOOP
                path := CASE WHEN slot&1=0 THEN '()' ELSE '' END || e ||
                        CASE WHEN slot&2=0 THEN '()' ELSE ' ' END || f ||
                        CASE WHEN slot&4=0 THEN '()' ELSE '' END;
                q := 'MATCH '||path||' RETURN *';
                SELECT array_agg(format('%s:%s',(e1).id,(e2).id) ORDER BY (e1).id,(e2).id)
                INTO actual FROM gql.request(q) AS r(e1 gql.typed_edge_value,e2 gql.typed_edge_value);
                IF slot=0 THEN
                    ASSERT cardinality(actual)>0,q;
                    expected := actual;
                END IF;
                ASSERT actual=expected,q;
                wanted := ARRAY[1];
                IF slot&3<>0 THEN
                    wanted := array_append(wanted,strpos(q,e));
                END IF;
                IF slot&6<>0 THEN
                    wanted := array_append(wanted,strpos(q,f));
                END IF;
                ASSERT ARRAY(SELECT character_position FROM gql.flag(q)
                             ORDER BY character_position)=wanted,q;
                ASSERT ARRAY(SELECT feature_id FROM gql.flag(q) ORDER BY character_position,feature_id) =
                    ARRAY['GA04'] || array_fill('G047'::text,ARRAY[cardinality(wanted)-1]),q;
            END LOOP;
        END LOOP;
    END LOOP;
    FOREACH q IN ARRAY ARRAY['MATCH -[e]-> RETURN e','MATCH (-[e]->) RETURN e',
                              'MATCH () (-[e]->) () RETURN e'] LOOP
        ASSERT (SELECT count(*)=4 FROM gql.request(q) r(e gql.typed_edge_value)),q;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='G047')
               = ARRAY[strpos(q,'-[e]->')],q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='G046'),q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position,feature_id)=
            ARRAY['GA04@1'] ||
            CASE WHEN strpos(q,'(-[e]->)')>0 THEN ARRAY['G038@'||strpos(q,'(-[e]->)')]
                 ELSE ARRAY[]::text[] END || ARRAY['G047@'||strpos(q,'-[e]->')],q;
    END LOOP;
END $implicit_endpoints$;

-- §§5.3.2.6, 16.3, 16.4, 16.17, 20.7, 20.9 and 21.2.
-- Use the sequence of results as well as the presence of optional syntax.
DO $implicit_syntax$
DECLARE
    pair record;
    a numeric[];
    b numeric[];
BEGIN
    FOR pair IN SELECT * FROM (VALUES
        ('MATCH (n) RETURN 1 AS v','MATCH DIFFERENT EDGES (n) RETURN 1 AS v','G002'),
        ('MATCH (n) RETURN 1 AS v','MATCH REPEATABLE ELEMENTS (n) RETURN 1 AS v','G003'),
        ('MATCH (n) RETURN 1 AS v','MATCH (n) YIELD n RETURN 1 AS v','GQ19'),
        ('MATCH (n) RETURN 1 AS v','MATCH (n) RETURN ALL 1 AS v',NULL),
        ('MATCH (n) RETURN CASE WHEN n.k=1 THEN 3 END AS v ORDER BY v',
         'MATCH (n) RETURN CASE WHEN n.k=1 THEN 3 ELSE NULL END AS v ORDER BY v ASC NULLS LAST','GA03'),
        ('MATCH (n) RETURN CASE n.k WHEN 1 THEN 3 END AS v ORDER BY v DESC',
         'MATCH (n) RETURN CASE n.k WHEN 1 THEN 3 ELSE NULL END AS v ORDER BY v DESC NULLS FIRST','GA03'),
        ('RETURN CASE WHEN FALSE THEN 1 END AS v','RETURN CASE WHEN FALSE THEN 1 ELSE NULL END AS v',NULL),
        ('RETURN CASE 0 WHEN 1 THEN 1 END AS v','RETURN CASE 0 WHEN 1 THEN 1 ELSE NULL END AS v',NULL),
        ('RETURN SUM(1) AS v','RETURN SUM(ALL 1) AS v',NULL),
        ('RETURN MIN(1) AS v','RETURN MIN(ALL 1) AS v',NULL),
        ('RETURN MAX(1) AS v','RETURN MAX(ALL 1) AS v',NULL),
        ('RETURN 7 AS v','RETURN 7. AS v','GL04')
    ) x(short_form,long_form,feature) LOOP
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(pair.short_form)
                     ORDER BY character_position,feature_id) =
            CASE WHEN left(pair.short_form,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,pair.short_form;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(pair.long_form)
                     ORDER BY character_position,feature_id) =
            CASE pair.feature
                WHEN 'G002' THEN ARRAY['G002@'||strpos(pair.long_form,'DIFFERENT')]
                WHEN 'G003' THEN ARRAY['G003@'||strpos(pair.long_form,'REPEATABLE')]
                WHEN 'GQ19' THEN ARRAY['GQ19@'||strpos(pair.long_form,'YIELD')]
                WHEN 'GA03' THEN ARRAY['GA04@1','GA03@'||strpos(pair.long_form,'NULLS')]
                WHEN 'GL04' THEN ARRAY['GL04@'||strpos(pair.long_form,'7.')]
                ELSE CASE WHEN left(pair.long_form,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END
            END,pair.long_form;
        SELECT ARRAY(SELECT v FROM gql.request(pair.short_form) AS r(v numeric)) INTO a;
        SELECT ARRAY(SELECT v FROM gql.request(pair.long_form) AS r(v numeric)) INTO b;
        ASSERT cardinality(a)>0 AND a=b,pair.long_form;
    END LOOP;
    ASSERT (SELECT v FROM gql.request('RETURN COUNT(ALL 1) AS v') AS r(v bigint))=
           (SELECT v FROM gql.request('RETURN COUNT(1) AS v') AS r(v bigint));
    ASSERT (SELECT v FROM gql.request('RETURN TRIM('' x '') AS v') AS r(v text))=
           (SELECT v FROM gql.request('RETURN TRIM(BOTH '' '' FROM '' x '') AS v') AS r(v text));
END $implicit_syntax$;

-- §§5.3.2.6, 14.10 SR 4 c) and 14.11 SR 8. A LET reference retains
-- its written name. Only references outside an aggregate see the new
-- projected value when an earlier LET used that name.
DO $implicit_names$
DECLARE
    q text;
    spelling text;
    prefix text := 'MATCH (n) LET k=4-CAST(n.k AS INT) RETURN ';
    changed text := 'CAST(n.k AS INT)+0 AS k';
    mixed text := 'MATCH (n) LET k=CASE WHEN n.k=2 THEN 1 ELSE TRUE END RETURN ';
    names text[];
    key_position integer;
BEGIN
    FOREACH spelling IN ARRAY ARRAY['k','k AS k','ALL k AS k',changed,'DISTINCT '||changed] LOOP
        q := prefix || spelling || ' ORDER BY k';
        ASSERT ARRAY(SELECT v FROM gql.request(q) AS t(v numeric))=ARRAY[1,2,3]::numeric[],q;
        ASSERT ARRAY(SELECT v FROM gql.request(q||' DESC') AS t(v numeric))=ARRAY[3,2,1]::numeric[],q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id IN ('GQ14','GQ16','GA07')),q;
    END LOOP;
    q := prefix || 'CAST(n.k AS INT)+0 AS v ORDER BY k';
    ASSERT ARRAY(SELECT v FROM gql.request(q) AS t(v numeric))=ARRAY[3,2,1]::numeric[];
    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q) WHERE feature_id IN ('GQ14','GQ16','GA07')
                 ORDER BY feature_id)=ARRAY['GA07','GQ16'];
    q := prefix || changed || ',COUNT(*) AS c GROUP BY n ORDER BY MAX(k)';
    ASSERT ARRAY(SELECT v FROM gql.request(q) AS t(v numeric,c bigint))=ARRAY[3,2,1]::numeric[];
    FOREACH spelling IN ARRAY ARRAY['k','k AS k'] LOOP
        q := 'MATCH (n) LET k=n RETURN ' || spelling || ' ORDER BY k';
        ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=ARRAY['GQ09'];
        ASSERT (SELECT count(*)=3 AND count(DISTINCT (x).id)=3
                FROM gql.request(q) AS r(x gql.typed_node_value));
        q := 'LET a=1 LET k=a RETURN ' || spelling || ' NEXT RETURN k';
        ASSERT (SELECT v=1 FROM gql.request(q) AS r(v numeric));
    END LOOP;
    FOR spelling, names IN VALUES
        ('k ORDER BY k',ARRAY['GA04']),
        ('n AS v ORDER BY COALESCE(k,1)',ARRAY['GA04','GA07','GQ14']),
        ('n AS k ORDER BY k',ARRAY[]::text[]),
        ('COUNT(*) AS k ORDER BY k',ARRAY[]::text[]),
        ('k AS j ORDER BY CASE WHEN TRUE THEN j ELSE 1 END',ARRAY['GA04','GQ14'])
    LOOP
        q := mixed || spelling;
        ASSERT ARRAY(SELECT feature_id FROM gql.flag(q) WHERE feature_id IN ('GA04','GA07','GQ14')
                     ORDER BY feature_id)=names,q;
    END LOOP;

    -- The nested key sees the aliases supplied by its own RETURN.
    -- An inherited binding still has its scope even when RETURN * omits it.
    FOREACH spelling IN ARRAY ARRAY['m','m AS m','*'] LOOP
        q := 'MATCH (n:P) RETURN EXISTS { MATCH (m:Q) RETURN ' || spelling ||
             ' ORDER BY m } AS hit';
        names := ARRAY['GA04@1','GA04@'||strpos(q,'MATCH (m:Q)')];
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(q) ORDER BY character_position)=names
           AND ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(q,'patt') ORDER BY character_position)=names,q;
        ASSERT (SELECT count(*)=2 AND bool_and(hit) FROM gql.request(q) t(hit boolean)),q;

        q := replace(q,'ORDER BY m','ORDER BY n');
        key_position := strpos(q,'ORDER BY ') + length('ORDER BY ');
        names := names||ARRAY['GA07@' || key_position,'GQ16@' || key_position];
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(q)
                     ORDER BY character_position,feature_id)=names,q;
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(q,'patt')
                     ORDER BY character_position,feature_id)=names,q;
    END LOOP;
END $implicit_names$;

-- §4.11.4. A repeated spelling shares a single slot, even when quoted.
-- A different identifier gets its own slot. A node/edge ambiguity is
-- invalid independently of the cardinality or order of the patterns.
DO $pattern_namespace$
DECLARE
    stmt text;
BEGIN
    ASSERT (SELECT count(*) = 3 AND count(DISTINCT (n).id) = 3
        FROM gql.request('MATCH (n),(`n`) RETURN *') AS t(n gql.typed_node_value));
    ASSERT (SELECT count(*) = 4 AND count(DISTINCT (e).id) = 4
        FROM gql.request('MATCH ()-[e]->(),()-[`e`]->() RETURN *') AS t(e gql.typed_edge_value));
    ASSERT (SELECT count(*) = 9 AND count(DISTINCT ((n).id,("N").id)) = 9
        FROM gql.request('MATCH (n),(N) RETURN *') AS t("N" gql.typed_node_value,n gql.typed_node_value));
    FOR stmt IN VALUES
        ('MATCH (n:Missing),()-[`n`]->() RETURN TRUE AS ok'),
        ('MATCH ()-[n]->(),(n) RETURN TRUE AS ok'),
        ('MATCH (n)-[n]->() RETURN TRUE AS ok')
    LOOP
        BEGIN
            PERFORM FROM gql.request(stmt) AS t(ok boolean);
            RAISE EXCEPTION 'pattern identifier has two kinds in %',stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM = 'GQL variable cannot refer to both a node and an edge', SQLERRM;
        END;
    END LOOP;
END $pattern_namespace$;

-- §§16.4, 16.7 and 22.2. Derive every pair of incident edges from
-- storage, without using GQL as its own oracle. An unoriented self-loop
-- gives one step, and each parallel edge has its own identity.
DO $pattern_machinery$
DECLARE
    d1 int;
    d2 int;
    e1 text;
    e2 text;
    stmt text;
    expected text[];
    actual text[];
BEGIN
    FOR d1, e1 IN VALUES (1,'-[e]->'), (-1,'<-[e]-'), (0,'-[e]-') LOOP
        FOR d2, e2 IN VALUES (1,'-[f]->'), (-1,'<-[f]-'), (0,'-[f]-') LOOP
            WITH steps AS (
                SELECT source AS a, id AS e, target AS b, 1 AS dir FROM patt.edges
                UNION ALL
                SELECT target, id, source, -1 FROM patt.edges
            ), walks AS (
                SELECT format('%s:%s:%s:%s:%s',x.a,x.e,x.b,y.e,y.b) AS ids
                FROM steps x JOIN steps y ON x.b = y.a
                WHERE (x.dir = d1 OR (d1 = 0 AND (x.dir = 1 OR x.a <> x.b)))
                  AND (y.dir = d2 OR (d2 = 0 AND (y.dir = 1 OR y.a <> y.b)))
            )
            SELECT array_agg(ids ORDER BY ids) INTO expected FROM walks;
            ASSERT cardinality(expected) > 0;
            -- Deliberately declare names out of alphabetical order.
            stmt := 'MATCH (z WHERE z.k>0)'||replace(e1,'e','e WHERE e.k>0')||
                '(b WHERE b.k>0)'||replace(e2,'f','f WHERE f.k>0')||'(a WHERE a.k>0) RETURN *';
            SELECT array_agg(ids ORDER BY ids) INTO actual FROM (
                SELECT format('%s:%s:%s:%s:%s',(z).id,(e).id,(b).id,(f).id,(a).id) AS ids
                FROM gql.request(stmt) AS t(a gql.typed_node_value,b gql.typed_node_value,
                    e gql.typed_edge_value,f gql.typed_edge_value,z gql.typed_node_value)
            ) r;
            ASSERT actual = expected, stmt;
            -- A path variable exposes the extracted identities even where
            -- the original pattern did not bind a public name.
            FOR stmt IN VALUES
                ('((z) WHERE z.k>0) (()'||e1||'() WHERE e.k>0) ((b) WHERE b.k>0) (()'||
                    e2||'() WHERE f.k>0) ((a) WHERE a.k>0)'),
                ('() ('||e1||' WHERE e.k>0) () ('||e2||' WHERE f.k>0) ()'),
                ('()'||replace(e1,'e','e WHERE e.k>0')||'()'||replace(e2,'f','f WHERE f.k>0')||'()'),
                ('()'||replace(e1,'e','')||'()'||replace(e2,'f','')||'()')
            LOOP
                SELECT array_agg(ids ORDER BY ids) INTO actual FROM (
                    SELECT CASE WHEN cardinality((p).nodes)=3 AND cardinality((p).edges)=2
                        THEN format('%s:%s:%s:%s:%s',((p).nodes[1]).id,((p).edges[1]).id,
                            ((p).nodes[2]).id,((p).edges[2]).id,((p).nodes[3]).id) END AS ids
                    FROM gql.request('MATCH p = '||stmt||' RETURN p') AS t(p gql.typed_path_value)
                ) r;
                ASSERT actual = expected, stmt;
            END LOOP;
        END LOOP;
    END LOOP;
    -- Temporary names disappear even at a boundary shared by two
    -- filtered edges. Reusing a name in another path equates identities.
    ASSERT (SELECT count(*) = 2 AND count(DISTINCT (e).id)=2
            AND bool_and((a).id=(e).source AND (b).id=(e).target AND (b).id<>(c).id)
        FROM gql.request('MATCH (a {k:1})-[e {s:7}]->(b {k:2})-[{k:2}]->(c {k:3}),
                         (b)<-[e WHERE e.k=1]-(a), ({k:2})-[{k:2}]->(c) RETURN *')
        AS t(a gql.typed_node_value,b gql.typed_node_value,c gql.typed_node_value,e gql.typed_edge_value));
    -- User identifiers spelling abstract symbols are ordinary names.
    ASSERT (SELECT count(*)=8 AND bool_and((x).id=(e).source AND (y).id=(e).target
            AND (y).id=(f).source AND (z).id=(f).target)
        FROM gql.request('MATCH (`()`)-[`-` WHERE `-`.k>0]->(`[1`)-[`]1` WHERE `]1`.k>0]->(`]2`),
                         ({k:1})-[{k:1}]->({k:2}) RETURN `()`,`-`,`[1`,`]1`,`]2`')
        AS t(x gql.typed_node_value,e gql.typed_edge_value,y gql.typed_node_value,
            f gql.typed_edge_value,z gql.typed_node_value));
END $pattern_machinery$;

-- §16.3 SR25. The innermost MATCH has an outer record (x), a
-- non-unit input table (y), and its own pattern fields. Check each
-- possible overlap and distinguish the candidate from the outer row.
DO $pattern_context$
DECLARE
    stmt text;
    expected int;
BEGIN
    FOR stmt, expected IN VALUES
        ('(z:Q WHERE z.k=x.k+y.k)',2), ('(z:Q {k:x.k+y.k})',2),
        ('(z:Q) WHERE z.k=x.k+y.k',2),
        ('(x:Q WHERE x.k>y.k)',1), ('(y:Q WHERE y.k=x.k)',0),
        ('(x:Q WHERE x.k>y.k), (y:P WHERE y.k=1)',1),
        ('(x:Q WHERE x.k>y.k), (y:Q WHERE y.k=1)',0),
        ('(x:Q WHERE x.k>y.k) WHERE EXISTS { MATCH (z) WHERE z.k=y.k }',1)
    LOOP
        ASSERT (SELECT count(*) = expected FROM gql.request(
            'MATCH (x) WHERE EXISTS { MATCH (y:P) MATCH '||stmt||' } RETURN TRUE AS ok')
            AS t(ok boolean)), stmt;
    END LOOP;
    BEGIN
        PERFORM FROM gql.request('MATCH (x:Q) WHERE EXISTS {
            MATCH (y:P) MATCH (x:P WHERE x.s=TRUE) } RETURN TRUE AS ok') AS t(ok boolean);
        RAISE EXCEPTION 'outer record hid the inner candidate';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ROLLBACK;
END $pattern_context$;

-- §§14.4, 16.10 and 22.8. OPTIONAL contributes only new fields.
-- A match which adds none can still multiply its incoming row.
DO $match_output$
DECLARE
    stmt text;
    expected int;
BEGIN
    FOR stmt, expected IN VALUES
        ('MATCH (:Missing)',0), ('OPTIONAL MATCH (:Missing)',1),
        ('OPTIONAL MATCH (:P)',2), ('OPTIONAL MATCH ()-[:L]->()',2),
        ('MATCH (x:Missing) OPTIONAL MATCH (y)',0),
        ('MATCH (x) OPTIONAL MATCH (x:Missing)',3),
        ('MATCH (x:P) OPTIONAL MATCH (x)-[:L]->()',3),
        ('MATCH (x:P) OPTIONAL MATCH (x)-[:L]->() WHERE FALSE',2),
        ('OPTIONAL MATCH (x:Missing) MATCH (x)',0),
        ('OPTIONAL MATCH (x:Missing) OPTIONAL MATCH (x)',1),
        ('MATCH (x) OPTIONAL MATCH (x)-[:L]->(y) MATCH (y:P)',2),
        ('MATCH (x) WHERE EXISTS { OPTIONAL MATCH (x)-[:L]->(y) MATCH (y:P) }',1),
        ('MATCH (x) WHERE EXISTS { OPTIONAL MATCH (x)-[:L]->(y) MATCH (y:P) RETURN y }',1)
    LOOP
        ASSERT (SELECT count(*)=expected FROM gql.request(stmt||' RETURN TRUE AS ok')
            AS t(ok boolean)), stmt;
    END LOOP;
    ASSERT (SELECT count(*)=4 AND count(DISTINCT (x).id)=3 AND count(DISTINCT (e).id)=2
            AND count(*) FILTER (WHERE e IS NULL AND y IS NULL)=2
            AND count(*) FILTER (WHERE (x).id=(e).source AND (y).id=(e).target)=2
        FROM gql.request('MATCH (x) OPTIONAL MATCH (x)-[e:L]->(y)
            WHERE EXISTS { MATCH (y)-[:M]->(z) } RETURN *')
        AS t(e gql.typed_edge_value,x gql.typed_node_value,y gql.typed_node_value));
    ASSERT (SELECT count(*)=1 AND bool_and((x).labels=ARRAY['Q'] AND e IS NULL AND y IS NULL)
        FROM gql.request('MATCH (x:Q) OPTIONAL MATCH (x:P)-[e]->(y) RETURN *')
        AS t(e gql.typed_edge_value,x gql.typed_node_value,y gql.typed_node_value));
    ASSERT (SELECT count(*)=4 AND count(DISTINCT (e).id)=4
            AND bool_and((x).id=(e).source AND (y).id=(e).target)
        FROM gql.request('MATCH (x)-[e]->(y) OPTIONAL MATCH (y)-[e]->(x) RETURN *')
        AS t(e gql.typed_edge_value,x gql.typed_node_value,y gql.typed_node_value));
    ASSERT (SELECT count(*)=7 AND count(DISTINCT (e).id)=4
            AND bool_and((x).id=(z).id)
        FROM gql.request('MATCH (x)-[e]-(y)-[e]-(z) RETURN *')
        AS t(e gql.typed_edge_value,x gql.typed_node_value,y gql.typed_node_value,z gql.typed_node_value));
END $match_output$;

-- §14.4 GR3. A fused MATCH updates the working table, not the request
-- result. Each successful request below must emit exactly one completion,
-- including with empty inputs, correlated matches or a discarded table.
\set VERBOSITY sqlstate
SET client_min_messages = notice;
-- §14.9 GR6. Neither the initial stage nor an intermediate sort nor
-- a terminal sort publishes a completion of its own.
DO $page_completion$
DECLARE
    q text;
BEGIN
    q := repeat('ORDER BY 1 ',129)||'MATCH () '||repeat('ORDER BY TRUE ',129)||
        'RETURN TRUE AS v ORDER BY v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT (SELECT count(*)=3 AND bool_and(v) FROM gql.request(q) t(v boolean)),q;
    -- The initial pages preserve the unit heading before the named MATCH.
    q := repeat('ORDER BY 1 ',129)||'MATCH (x) '||repeat('ORDER BY x.k ',129)||
        'RETURN x.k=1 AS v ORDER BY v';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))
           =ARRAY['GA04@'||strpos(q,'MATCH')],q;
    ASSERT (SELECT count(*)=3 AND count(*) FILTER (WHERE v)=1 FROM gql.request(q) t(v boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'MATCH (x:Missing) ORDER BY x.k RETURN TRUE AS v ORDER BY v') t(v boolean));
    ASSERT (SELECT count(*)=3 AND bool_and(v) FROM gql.request(
        'MATCH (x) ORDER BY x.k MATCH (x) RETURN TRUE AS v') t(v boolean));
    ASSERT (SELECT v=2 FROM gql.request(
        'MATCH (x) ORDER BY x.k RETURN COUNT(x.s) AS v GROUP BY () ORDER BY v') t(v bigint));
    BEGIN
        PERFORM FROM gql.request('ORDER BY 1 LIMIT $n RETURN TRUE AS v',
            ARRAY[ROW('n',gql.pack_property_scalar(-1))::gql.parameter]) t(v boolean);
        RAISE EXCEPTION 'negative page size accepted';
    EXCEPTION WHEN SQLSTATE '22G02' THEN NULL;
    END;
    ROLLBACK;
    ASSERT (SELECT v FROM gql.request('ORDER BY 1 RETURN TRUE AS v') t(v boolean));
END $page_completion$;
-- §14.11 GR 7. The primitive result publishes exactly once. A
-- RETURN inside EXISTS cannot publish its own row count or status.
DO $return_completion$
DECLARE
    q text;
BEGIN
    ASSERT (SELECT count(*)=1 AND bool_and(hit) FROM gql.request(
        'MATCH (x:P) RETURN DISTINCT EXISTS {
             MATCH (x:P) RETURN TRUE AS ok ORDER BY ok } AS hit ORDER BY hit') t(hit boolean));
    ASSERT (SELECT count(*)=3 AND NOT bool_or(hit) FROM gql.request(
        'MATCH (x) RETURN EXISTS { MATCH (x:Missing),(y) RETURN * } AS hit') t(hit boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'MATCH (x:Missing) RETURN DISTINCT x ORDER BY x') t(x gql.typed_node_value));
    ASSERT (SELECT count(*)=1 AND count(x)=0 FROM gql.request(
        'OPTIONAL MATCH (x:Missing) RETURN DISTINCT *') t(x gql.typed_node_value));
    -- The last evaluation is dispatched. The error publishes no
    -- completion. Its replacement passes a warning to the caller.
    q := 'RETURN COALESCE(' ||
         repeat('NULLIF(EXISTS { RETURN TRUE AS v }, TRUE),',520) ||
         'EXISTS { RETURN 1 / 0 AS v }) AS hit';
    BEGIN
        PERFORM FROM gql.request(q) t(hit boolean);
        RAISE EXCEPTION 'suppressed a failing nested RETURN';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    ASSERT (SELECT hit FROM gql.request(replace(q,'1 / 0','COUNT(NULL)')) t(hit boolean));
    ASSERT (SELECT v FROM gql.request('RETURN TRUE AS v') t(v boolean));
END $return_completion$;
-- §§4.8.2, 20.9 GR 5 b). A fixed outer element and a local
-- element meet in the aggregate operand, once per local row.
\echo two child rows and one inherited property
DO $child_aggregate$
DECLARE
    q text;
BEGIN
    q := 'MATCH (n:Q) RETURN EXISTS { MATCH (m:P) ORDER BY m
           RETURN COUNT(n.s) AS k, MIN(m) AS lo, COUNT(*) AS c } AS hit';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                 ORDER BY character_position)=ARRAY['GA04@1','GA04@'||strpos(q,'MATCH (m:P)')],q;
    ASSERT (SELECT hit FROM gql.request(q) t(hit boolean));
    ASSERT (SELECT NOT hit FROM gql.request(replace(q,'(m:P)','(m:Missing)')) t(hit boolean));
    BEGIN
        PERFORM FROM gql.request(replace(q,'COUNT(n.s) AS k','COUNT(n.s) AS n')) t(hit boolean);
        RAISE EXCEPTION 'aggregate result duplicated an inherited field';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
END $child_aggregate$;

-- A byte string cast supplies a distinguishable second warning.
-- Exercise both a direct evaluation and a separately dispatched child.
\echo retain the first warning in either order
DO $child_warning_order$
DECLARE
    a text := 'EXISTS { RETURN COUNT(NULL) AS k }';
    b text := $q$EXISTS { RETURN CAST(X'4100' AS BINARY(1)) AS b }$q$;
    gap text;
BEGIN
    FOREACH gap IN ARRAY ARRAY['',repeat('NULLIF(EXISTS { RETURN TRUE AS t },TRUE),',520)]
    LOOP
        ASSERT (SELECT hit FROM gql.request(
            'RETURN COALESCE(NULLIF('||a||',TRUE),'||gap||b||') AS hit') t(hit boolean));
        ASSERT (SELECT hit FROM gql.request(
            'RETURN COALESCE(NULLIF('||b||',TRUE),'||gap||a||') AS hit') t(hit boolean));
    END LOOP;
    ASSERT (SELECT hit FROM gql.request('RETURN TRUE AS hit') t(hit boolean));
END $child_warning_order$;

DO $match_completion$
BEGIN
    -- The same empty MATCH can lead to no data, a count row or an
    -- omitted result, depending on what follows the MATCH.
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'MATCH (x:Missing) OPTIONAL MATCH (y) RETURN TRUE AS v') AS t(v boolean));
    ASSERT (SELECT v = 0 FROM gql.request(
        'MATCH (x:Missing) OPTIONAL MATCH (y) RETURN COUNT(*) AS v GROUP BY ()') AS t(v bigint));
    ASSERT (SELECT count(*) = 1 AND count(y) = 0 FROM gql.request(
        'OPTIONAL MATCH (x:Missing) OPTIONAL MATCH (x)-[:L]->(y) RETURN y') AS t(y gql.typed_node_value));
    ASSERT (SELECT count(*) = 1 AND bool_and(ok) FROM gql.request(
        'MATCH (x) WHERE EXISTS { MATCH (x)-[:L]->(y) MATCH (y)-[:M]->(z) }
            MATCH (x:P) RETURN x.k=1 AS ok') AS t(ok boolean));
    ASSERT (SELECT count(*) = 3 AND bool_and(ok) FROM gql.request(
        'MATCH (x)' || repeat(',(x)',128) || ' RETURN x.k IS NOT NULL AS ok') AS t(ok boolean));
    -- Label tests prevent repeated single-node clauses being folded.
    ASSERT (SELECT count(*) = 1 AND bool_and(ok) FROM gql.request(
        'MATCH (x:Q)' || repeat(' MATCH (x:Q)',128) || ' RETURN x.k=3 AS ok') AS t(ok boolean));
    -- Exceed the inline expression budget to dispatch correlated probes.
    ASSERT (SELECT count(*) = 1 AND bool_and(ok) FROM gql.request(
        'MATCH (x:Q) RETURN COALESCE(' ||
        repeat('NULLIF(EXISTS { MATCH (x:Q) RETURN TRUE AS v }, TRUE),',520) ||
        'EXISTS { MATCH (x:Q) MATCH (x)-[:N]->(x) }) AS ok') AS t(ok boolean));
    -- NULL elimination belongs to the aggregate. A later failure must
    -- publish no completion and the next request must start cleanly.
    ASSERT (SELECT v = 2 FROM gql.request(
        'MATCH (x) MATCH (x) RETURN COUNT(x.s) AS v GROUP BY ()') AS t(v bigint));
    BEGIN
        PERFORM FROM gql.request(
            'MATCH (x:Q) MATCH (x WHERE x.k=TRUE) RETURN TRUE AS ok') AS t(ok boolean);
        RAISE EXCEPTION 'invalid comparison did not fail in the second MATCH';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ROLLBACK;
    ASSERT (SELECT count(*) = 2 AND bool_and(ok) FROM gql.request(
        'MATCH (x:P) OPTIONAL MATCH (x:Missing) RETURN TRUE AS ok') AS t(ok boolean));
    PERFORM gql.request('MATCH (x:Missing) OPTIONAL MATCH (y) RETURN TRUE AS v SESSION CLOSE');
    ASSERT NOT FOUND;
END $match_completion$;
SET client_min_messages = error;
\set VERBOSITY default
SELECT gql.request('SESSION SET GRAPH patt');

-- §§16.8 and 22.5. Check membership over all eight truth assignments
-- of P, Q, R. S represents none of those three, even on labeled nodes.
DO $match_labels$
DECLARE
    expr text;
    want int[];
    actual int[];
    stmt text;
BEGIN
    PERFORM gql.request('CREATE GRAPH truth_labels ANY');
    PERFORM gql.request('SESSION SET GRAPH truth_labels');
    PERFORM gql.request('INSERT (:S {i:0}),(:P {i:1}),(:Q {i:2}),(:P&Q {i:3})');
    PERFORM gql.request('INSERT (:R {i:4}),(:R&P {i:5}),(:R&Q {i:6}),(:P&Q&R {i:7})');
    FOR expr, want IN VALUES
        ('P',ARRAY[1,3,5,7]),('!P',ARRAY[0,2,4,6]),
        ('P&P',ARRAY[1,3,5,7]),('P|P',ARRAY[1,3,5,7]),
        ('P&Q&R',ARRAY[7]),('P|Q|R',ARRAY[1,2,3,4,5,6,7]),
        ('P|Q&R',ARRAY[1,3,5,6,7]),('(P|Q)&R',ARRAY[5,6,7]),
        ('P&Q|R',ARRAY[3,4,5,6,7]),('P&(Q|R)',ARRAY[3,5,7]),
        ('!P&Q|!R',ARRAY[0,1,2,3,6]),('!(!P|Q)&R',ARRAY[5]),
        ('!(P&Q|R)',ARRAY[0,1,2]),('!(P|Q|R)',ARRAY[0]),
        ('!(P|!P)',ARRAY[]::int[]),('Missing',ARRAY[]::int[]),
        ('!Missing',ARRAY[0,1,2,3,4,5,6,7])
    LOOP
        FOR stmt IN VALUES ('MATCH (n:'||expr||')'),('MATCH (n IS '||expr||')'),
                           ('MATCH (n) WHERE n IS LABELED '||expr)
        LOOP
            SELECT coalesce(array_agg(i ORDER BY i), ARRAY[]::int[]) INTO actual
            FROM gql.request(stmt||' RETURN CAST(n.i AS INT) AS i') AS t(i int);
            ASSERT actual=want, format('%s got %s expected %s',stmt,actual,want);
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION SET GRAPH patt');
    FOR stmt IN VALUES
        ('MATCH (x:!!P)'), ('MATCH (x:! !P)'), ('MATCH ()-[e:!!L]->()'),
        ('MATCH (x:P|)'), ('MATCH (x:!())'), ('MATCH ()-[e IS L&]->()')
    LOOP
        BEGIN
            PERFORM FROM gql.request(stmt||' RETURN TRUE AS ok') AS t(ok boolean);
            RAISE EXCEPTION 'invalid label expression accepted: %',stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT count(*)=3 AND count(*) FILTER (WHERE (e).label='L')=2
        FROM gql.request('MATCH ()-[e IS L|M&!N]->() RETURN e') AS t(e gql.typed_edge_value));
    ASSERT (SELECT count(*)=1 AND bool_and((e).label='M')
        FROM gql.request('MATCH ()-[e:!(L|N)]->() RETURN e') AS t(e gql.typed_edge_value));
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH ()-[:L&M]->() RETURN TRUE AS ok') AS t(ok boolean));
    -- A label test forces an element reference, including a quoted name
    -- or an alias introduced by the optional LET feature.
    FOR stmt IN VALUES
        ('MATCH ("x") RETURN "x" IS LABELED P AS ok'),
        ('MATCH ("x") RETURN "x" IS /*c*/ NOT LABELED Q AS ok'),
        ('MATCH (x) LET y=x RETURN y:P AS ok'),
        ('MATCH (x) LET y=x RETURN y IS NOT LABELED Q AS ok'),
        ('MATCH ()-["e"]->() RETURN "e" IS LABELED L AS ok'),
        ('MATCH ()-[e]->() LET f=e RETURN f IS LABELED L AS ok')
    LOOP
        ASSERT (SELECT count(ok)=count(*) AND count(*) FILTER (WHERE ok)=2 FROM gql.request(stmt) AS t(ok boolean)),stmt;
        ASSERT (SELECT count(*)=1 FROM gql.flag(stmt) WHERE feature_id='G111'),stmt;
    END LOOP;
    ASSERT (SELECT count(*)=2 AND bool_and(ok IS TRUE)
        FROM gql.request('MATCH ("x":P) WHERE "x" IS LABELED P RETURN "x" = ''x'' AS ok')
        AS t(ok boolean));
    ASSERT (SELECT count(*)=2 AND bool_and(ok IS TRUE)
        FROM gql.request('MATCH (x:P) LET y=x RETURN y:P AND y.k=x.k AND y=x AS ok') AS t(ok boolean));
END $match_labels$;

-- §§20.11, 20.12 and 22.6. A local element predicate can depend on
-- other positions of this graph pattern but not on the following one.
DO $match_fields$
DECLARE
    stmt text;
BEGIN
    FOR stmt IN VALUES
        ('MATCH (a WHERE b.k=2)-[e]->(b)'),
        ('MATCH (a)-[e WHERE b.k=2]->(b)'),
        ('MATCH (a)-[e WHERE a.k=1]->(b)'),
        ('MATCH (a)-[e WHERE e.k=a.k]->(b WHERE b.k=e.k+1) WHERE b.k=2'),
        ('MATCH (a:P) WHERE EXISTS { MATCH (z)-[e WHERE e.k=a.k]->(b WHERE b.k=z.k+1) }'),
        ('MATCH (x) WHERE EXISTS { MATCH (x) WHERE x.s=1 }')
    LOOP
        ASSERT (SELECT count(*)=2 FROM gql.request(stmt||' RETURN TRUE AS ok') AS t(ok boolean)),stmt;
    END LOOP;
    ASSERT (SELECT count(*)=6 FROM gql.request(
        'MATCH (x WHERE y.s=1), (y) RETURN TRUE AS ok') AS t(ok boolean));
    ASSERT (SELECT count(*)=4 AND count(s)=2 AND count(k)=2 AND count(v)=0
        FROM gql.request('MATCH (x) OPTIONAL MATCH (x)-[e:L]->(y)
            RETURN e.s AS s,y.k AS k,x.absent AS v')
        AS t(s gql.property_scalar,k gql.property_scalar,v gql.property_scalar));
    ASSERT (SELECT count(*)=4 AND bool_and(ok IS TRUE) FROM gql.request(
        'MATCH (x) OPTIONAL MATCH (x)-[e:L]->(y)
         RETURN (e).s IS NULL AND (y).k IS NULL AND COALESCE(y,x).k=x.k
         OR (e).s=7 AND (y).k=2 AND NULLIF(y,x).k=2 AS ok') AS t(ok boolean));
    ASSERT (SELECT count(*)=4 AND bool_and(ok IS TRUE) FROM gql.request(
        'MATCH (x)-[e]->(y) RETURN (CASE WHEN e.k=1 THEN x ELSE y END).k IS NOT NULL
            AND COALESCE(e,e).k=x.k AS ok') AS t(ok boolean));
    FOR stmt IN VALUES
        ('MATCH (x:Missing) WHERE y.k=1'), ('MATCH (x) WHERE EXISTS { MATCH (y) } AND y.k=1'),
        ('MATCH (x:Missing) MATCH (x)-[e]->(y) WHERE z.s=1'),
        ('MATCH (x) WHERE y.s=1 MATCH (y)'), ('MATCH (x WHERE y.s=1) MATCH (y)'),
        ('MATCH ()-[e WHERE x.s=1]->(b) MATCH (x)'),
        ('MATCH (x:Missing) WHERE (x.s).k=1')
    LOOP
        BEGIN
            PERFORM FROM gql.request(stmt||' RETURN TRUE AS ok') AS t(ok boolean);
            RAISE EXCEPTION 'invalid binding visible in %',stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
END $match_fields$;

-- §§20.22–24. LEFT and RIGHT are the two GQL substring functions.
-- Verify both length spellings and both storage carriers, including
-- supplementary Unicode, decomposed characters and embedded U+0000.
DO $string_lengths$
DECLARE
    n text;
    prefix text;
    suffix text;
    stmt text;
    detail text;
BEGIN
    ASSERT (SELECT empty=0 AND letters=4 AND marks=2 AND t.n IS NULL AND embedded=3
        FROM gql.request($q$RETURN CHAR_LENGTH('') AS empty,
             CHARACTER_LENGTH('a猫\u0301\U01F642') AS letters,
             CHAR_LENGTH('e\u0301') AS marks,CHARACTER_LENGTH(NULL) AS n,
             CHAR_LENGTH('\u0000猫\u0000') AS embedded$q$)
        AS t(empty int,letters int,marks int,n int,embedded int));
    FOR n,prefix,suffix IN VALUES
        ('0','',''), ('0.9','',''), ('1','猫','🙂'), ('1.9999999999999998e0','猫','🙂'),
        ('2+1','猫é','é🙂'), ('4','猫é🙂','猫é🙂'), ('1e30','猫é🙂','猫é🙂')
    LOOP
        stmt := format('RETURN LEFT(''猫é🙂'',%s) AS a, RIGHT(''猫é🙂'',%s) AS b',n,n);
        ASSERT (SELECT a=prefix AND b=suffix FROM gql.request(stmt) AS t(a text,b text)),stmt;
    END LOOP;
    ASSERT (SELECT ok FROM gql.request($q$RETURN
        LEFT('\u0000猫🙂',2)='\u0000猫' AND RIGHT('🙂猫\u0000',2)='猫\u0000'
        AND LEFT('',2)='' AND RIGHT('',0)='' AND LEFT(NULL,-1) IS NULL
        AND RIGHT('a',NULLIF(1,1)) IS NULL AND RIGHT('\u0000',NULLIF(1,1)) IS NULL AS ok$q$) AS t(ok boolean));
    FOR stmt IN VALUES ($q$LEFT('',-0.01)$q$),($q$RIGHT('猫',-1)$q$),
        ($q$RIGHT('\u0000猫',-1e-8)$q$),($q$RIGHT('ab',0-1)$q$)
    LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN CHAR_LENGTH('||stmt||') AS n') AS t(n int);
            RAISE EXCEPTION 'accepted negative length in %',stmt;
        EXCEPTION WHEN SQLSTATE '22011' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - substring error',stmt;
        END;
        ROLLBACK;
    END LOOP;
    BEGIN
        PERFORM FROM gql.request($q$RETURN LEFT('ab',1/0) AS v$q$) AS t(v text);
        RAISE EXCEPTION 'accepted a zero divisor in a substring length';
    EXCEPTION WHEN SQLSTATE '22012' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero';
    END;
    ROLLBACK;
END $string_lengths$;

-- IW017 preserves non-NFC operands. Folding uses full character
-- mappings and normalizes the mapped result only for NFC input.
DO $string_values$
DECLARE
    stmt text;
BEGIN
    ASSERT (SELECT a='é' AND b='é' AND c='e'||chr(769) AND d='1é' AND f='1e'||chr(769)
        FROM gql.request($q$RETURN NORMALIZE('e\u0301') AS a,NORMALIZE('e\u0301',NFC) AS b,
            NORMALIZE('é',NFD) AS c,NORMALIZE('①é',NFKC) AS d,NORMALIZE('①é',NFKD) AS f$q$)
        AS t(a text,b text,c text,d text,f text));
    ASSERT (SELECT a='é' AND b='e'||chr(769)||'é' AND c='ée'||chr(769)
            AND d='A'||chr(778)||'B' AND e='가' AND f='SSǄ' AND g='i'||chr(775)||'ǆ'
            AND h='SŚ' AND i='E'||chr(769)
        FROM gql.request($q$RETURN 'e'||'\u0301' AS a,
            'e\u0301'||('e'||'\u0301') AS b,('e'||'\u0301')||'e\u0301' AS c,
            'A\u030A'||'B' AS d,'\u1100'||'\u1161' AS e,
            UPPER('ßǅ') AS f, LOWER('İǅ') AS g,
            UPPER('ß\u0301') AS h, UPPER('e\u0301') AS i$q$)
        AS t(a text,b text,c text,d text,e text,f text,g text,h text,i text));
    ASSERT (SELECT ok FROM gql.request($q$RETURN
        CHAR_LENGTH('x\u0000e'||'\u0301\u0000y')=5
        AND NORMALIZE('e\u0000\u0301')='e\u0000\u0301'
        AND CHAR_LENGTH(UPPER('ß\u0000ß'))=5
        AND CHAR_LENGTH(LOWER('\u0000İ'))=3
        AND CHAR_LENGTH('e\u0301'||'e'||'\u0301')=4
        AND (NULL||'x') IS NULL AND ('x'||NULL) IS NULL
        AND ('a'||NULL||'b') IS NULL AND NORMALIZE(NULL) IS NULL
        AND UPPER(NULL) IS NULL AND LOWER(NULL) IS NULL AND TRIM(NULL) IS NULL AS ok$q$)
        AS t(ok boolean));
    ASSERT (SELECT a=chr(9)||chr(160)||'　' AND b='' AND c='' AND d='x'
        FROM gql.request($q$RETURN TRIM(' \t\u00A0\u3000 ') AS a,TRIM('   ') AS b,
            TRIM('') AS c,TRIM('  x  ') AS d$q$) AS t(a text,b text,c text,d text));
    ASSERT (SELECT ok FROM gql.request($q$RETURN TRIM('  \u0000  ')='\u0000'
        AND TRIM(BOTH FROM '  x  ')=TRIM('  x  ') AND TRIM('x' FROM 'xyx')='y'
        AND TRIM(LEADING FROM '  x  ')='x  ' AND TRIM(TRAILING FROM '  x  ')='  x'
        AND TRIM(BOTH '\u0000' FROM '\u0000猫\u0000')='猫' AS ok$q$) AS t(ok boolean));
    -- SR3(b) forbids bare FROM for character TRIM. Byte TRIM has a
    -- distinct grammar in §20.25 and retains its zero-byte default.
    FOR stmt IN VALUES ($q$RETURN TRIM(FROM ' a ') AS v$q$),
        ($q$RETURN CASE WHEN TRUE THEN 'x' ELSE TRIM(FROM 'a') END AS v$q$)
    LOOP
        BEGIN
            PERFORM FROM gql.request(stmt) AS t(v text);
            RAISE EXCEPTION 'accepted bare FROM in %',stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.flag(stmt);
            RAISE EXCEPTION 'flagger accepted bare FROM in %',stmt;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT v=decode('20','hex') FROM gql.request($q$RETURN TRIM(FROM X'002000') AS v$q$)
        AS t(v bytea));
END $string_values$;

-- §4.7.1 IV001. Separate the source alphabet from the restrictions
-- on particular tokens. In ascending order no pair forms a comment
-- delimiter. Verify the character position of the first following token.
DO $source_repertoire$
DECLARE
    part text;
    q text;
    total integer := 0;
    size integer := 0;
    positions integer[];
    cp integer;
BEGIN
    ASSERT current_setting('server_encoding')='UTF8';
    FOR part IN
        SELECT string_agg(chr(i),'' ORDER BY i)
        FROM generate_series(1,1114111) AS s(i)
        WHERE i NOT BETWEEN 55296 AND 57343
          AND i NOT BETWEEN 8234 AND 8238
          AND i NOT BETWEEN 8294 AND 8297
        GROUP BY i / 8192
    LOOP
        q := '/*'||part||'*/ RETURN 7. AS v';
        positions := ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GL04');
        ASSERT positions=ARRAY[char_length(part)+13];
        ASSERT (SELECT v=7 FROM gql.request(q) AS t(v numeric));
        total := total + char_length(part);
        size := size + octet_length(part);
    END LOOP;
    ASSERT total=1112054;
    ASSERT size=127 + 1920*2 + (65536-2048-2048-9)*3 + 1048576*4;
    -- The host text input cannot carry a raw zero or surrogate.
    -- A GQL escape is source text and may denote a zero character.
    FOREACH q IN ARRAY ARRAY['00','eda080','edbfbf','f4908080'] LOOP
        BEGIN
            PERFORM convert_from(decode(q,'hex'),'UTF8');
            RAISE EXCEPTION 'accepted invalid source bytes %',q;
        EXCEPTION WHEN SQLSTATE '22021' THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT v=1 FROM gql.request($q$RETURN CHAR_LENGTH('\u0000') AS v$q$) AS t(v integer));
    -- IA019 restricts these nine characters here. They are still
    -- representable as text, and escapes can denote them as data.
    FOREACH cp IN ARRAY ARRAY[8234,8235,8236,8237,8238,8294,8295,8296,8297] LOOP
        BEGIN
            PERFORM FROM gql.request('/*'||chr(cp)||'*/ RETURN 7 AS v') AS t(v numeric);
            RAISE EXCEPTION 'accepted bidi control in comment %',cp;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM='bidirectional control characters are not allowed in GQL comments',SQLERRM;
        END;
        q := 'RETURN '''||chr(92)||'u'||to_hex(cp)||''' AS v';
        ASSERT (SELECT v=chr(cp) FROM gql.request(q) AS t(v text));
    END LOOP;
END $source_repertoire$;

-- Resolve known incompatible operand types before scanning. Dynamic
-- properties are checked when the corresponding row is reached.
DO $string_operands$
DECLARE
    stmt text;
BEGIN
    FOR stmt IN VALUES ('CHAR_LENGTH(1)'), ('CHARACTER_LENGTH(FALSE)'),
        ('TRUE||''a'''), ('''a''||5'), ('LOWER(1)'), ('UPPER(TRUE)'), ('TRIM(2)'),
        ('NORMALIZE(2)'), ('LEFT(1,1)'), ('RIGHT(''a'',TRUE)'), ('LEFT(''a'',''1'')')
    LOOP
        BEGIN
            PERFORM FROM gql.request('MATCH (x:Missing) RETURN '||stmt||' IS NULL AS v') AS t(v boolean);
            RAISE EXCEPTION 'accepted invalid static string operation %',stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    FOR stmt IN VALUES ('CHAR_LENGTH(x.k)'), ('x.k||''a'''), ('''a''||x.k'),
        ('LOWER(x.k)'), ('UPPER(x.k)'), ('TRIM(x.k)'), ('NORMALIZE(x.k)'),
        ('LEFT(x.k,1)'), ('RIGHT(x.k,1)')
    LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (x:Missing) RETURN '||stmt||' IS NULL AS v')
            AS t(v boolean)),stmt;
        BEGIN
            PERFORM FROM gql.request('MATCH (x:P) RETURN '||stmt||' IS NULL AS v') AS t(v boolean);
            RAISE EXCEPTION 'accepted a nonstring dynamic operand in %',stmt;
        EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
END $string_operands$;

-- The optional byte functions work on bytes, not on the characters of
-- the hexadecimal representation used internally by the SQL emitter.
DO $string_domains$
DECLARE
    stmt text;
    expr text;
BEGIN
    ASSERT (SELECT a=decode('4100','hex') AND b=decode('41','hex')
            AND c=2 AND d=3 AND e IS NULL AND f IS NULL
        FROM gql.request($q$RETURN X'41'||X'00' AS a,TRIM(BOTH X'00' FROM X'004100') AS b,
            BYTE_LENGTH(X'4100') AS c,OCTET_LENGTH((CASE WHEN TRUE THEN X'4100' END)||X'FF') AS d,
            BYTE_LENGTH(NULL) AS e,X'41'||NULL AS f$q$)
        AS t(a bytea,b bytea,c int,d int,e int,f bytea));
    FOR expr IN VALUES
        ($q$CHAR_LENGTH(X'41')$q$),($q$CHARACTER_LENGTH(X'41')$q$),
        ($q$UPPER(X'41')$q$),($q$LOWER(X'41')$q$),($q$NORMALIZE(X'41')$q$),
        ($q$LEFT(X'41',TRUE)$q$),($q$RIGHT(X'41',X'01')$q$),
        ($q$CHAR_LENGTH(LEFT(X'41',1))$q$),($q$RIGHT(X'41',1)||'a'$q$),
        ($q$'a'||X'41'$q$),($q$X'41'||'a'$q$),($q$BYTE_LENGTH('ab')$q$),
        ($q$TRIM('A' FROM X'41')$q$),($q$TRIM(X'41' FROM 'A')$q$),
        ($q$CHAR_LENGTH(CASE WHEN TRUE THEN X'41' END)$q$)
    LOOP
        FOR stmt IN VALUES ('RETURN '||expr||' IS NULL AS ok'),
            ('MATCH (n:Missing) WHERE '||expr||' IS NULL RETURN TRUE AS ok'),
            ('RETURN CASE WHEN TRUE THEN TRUE ELSE '||expr||' IS NULL END AS ok')
        LOOP
            BEGIN
                PERFORM FROM gql.request(stmt) AS t(ok boolean);
                RAISE EXCEPTION 'mixed string domains accepted: %',stmt;
            EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
            END;
        END LOOP;
    END LOOP;
END $string_domains$;

-- §20.25. Slice bytes, never hex digits or UTF-8 characters.
DO $byte_slices$
DECLARE
    n text;
    prefix text;
    suffix text;
    stmt text;
    detail text;
BEGIN
    FOR n,prefix,suffix IN VALUES
        ('0','',''), ('0.9','',''), ('1','00','ff'), ('1.9999999999999998e0','00','ff'),
        ('1+1','00c3','a9ff'), ('3','00c3a9','c3a9ff'),
        ('4','00c3a9ff','00c3a9ff'), ('18446744073709551616','00c3a9ff','00c3a9ff')
    LOOP
        stmt := format($q$RETURN LEFT(X'00C3A9FF',%1$s) AS l, RIGHT(X'00C3A9FF',%1$s) AS r$q$, n);
        ASSERT (SELECT l = decode(prefix,'hex') AND r = decode(suffix,'hex')
            FROM gql.request(stmt) AS t(l bytea, r bytea)), stmt;
    END LOOP;
    ASSERT (SELECT a IS NULL AND b IS NULL AND c IS NULL AND d = ''::bytea
        FROM gql.request($q$RETURN LEFT(X'AA',NULLIF(1,1)) AS a, RIGHT(CAST(NULL AS BINARY),-1) AS b,
            LEFT(CAST(NULL AS BYTES(3)),NULLIF(1,1)) AS c, RIGHT(X'',2) AS d$q$)
        AS t(a bytea,b bytea,c bytea,d bytea));
    ASSERT (SELECT ok FROM gql.request($q$RETURN
        LEFT(X'00FF',1) = X'00' AND RIGHT(X'00FF',1) IS TYPED BINARY
        AND RIGHT(X'00FF',1) IS NOT TYPED STRING AND LEFT(X'00FF',2) IS NOT TYPED BINARY
        AND BYTE_LENGTH(RIGHT(X'00FF',1)) = 1
        AND OCTET_LENGTH(LEFT(X'00FF',1)||X'FF') = 2 AS ok$q$) AS t(ok boolean));
    ASSERT (SELECT a = decode('ff','hex') AND b = decode('a9ff','hex')
        FROM gql.request($q$RETURN RIGHT(CASE WHEN TRUE THEN X'00FF' END,1) AS a,
            LEFT(RIGHT(X'C3A9FF',2),2) AS b$q$) AS t(a bytea,b bytea));
    ASSERT (SELECT v = decode('ff','hex') FROM gql.request(
        $q$RETURN X'31FF' AS v NEXT RETURN RIGHT(v,1) AS w$q$) AS t(v bytea));
    FOR stmt IN VALUES ($q$RETURN LEFT(X'',-1) AS v$q$), ($q$RETURN RIGHT(X'FF',-0.1) AS v$q$) LOOP
        BEGIN
            PERFORM FROM gql.request(stmt) AS t(v bytea);
            RAISE EXCEPTION 'accepted negative byte length in %',stmt;
        EXCEPTION WHEN SQLSTATE '22011' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - substring error', detail;
        END;
        ROLLBACK;
    END LOOP;
END $byte_slices$;

-- §20.8 GR 4 r distinguishes explicit truncation from store assignment.
-- Both excess bytes raise a warning, even zero. Check the main completion
-- separately and ensure an unselected CASE branch emits no warning.
\set VERBOSITY sqlstate
SET client_min_messages = notice;
DO $byte_casts$
BEGIN
    ASSERT (SELECT a = decode('4100','hex') AND b = decode('41','hex')
        FROM gql.request($q$RETURN CAST(X'4100FF' AS BINARY(2)) AS a,
            CAST(X'4100' AS VARBINARY(1)) AS b$q$) AS t(a bytea,b bytea));
    ASSERT (SELECT a = decode('00','hex') AND b = decode('410000','hex')
            AND c = decode('ff','hex') AND d = decode('4100','hex') AND e IS NULL
        FROM gql.request($q$RETURN CAST(X'' AS BINARY) AS a, CAST(X'41' AS BINARY(3)) AS b,
            CASE WHEN FALSE THEN CAST(X'FFAA' AS BINARY) ELSE X'FF' END AS c,
            CAST(X'41' AS BYTES(2,3)) AS d, CAST(NULL AS VARBINARY(1)) AS e$q$)
        AS t(a bytea,b bytea,c bytea,d bytea,e bytea));
END $byte_casts$;
-- §20.8 GR 4 j. Count characters and distinguish a discarded space,
-- a non-space, and an unselected branch. Only the first query warns.
DO $character_casts$
BEGIN
    ASSERT (SELECT a='日' AND b='te' FROM gql.request(
        $q$RETURN CAST('日本' AS VARCHAR(1)) AS a, CAST('test' AS STRING(2)) AS b$q$)
        AS t(a text,b text));
    ASSERT (SELECT a='a ' AND b='x' AND c='a ' AND d='TRUE  ' AND e IS NULL AND f='z'
        FROM gql.request($q$RETURN CAST('a' AS CHAR(2)) AS a, CAST('x  ' AS CHAR(1)) AS b,
            CAST('a' AS STRING(2,3)) AS c, CAST(TRUE AS CHAR(6)) AS d,
            CAST(NULL AS VARCHAR(3)) AS e,
            CASE WHEN FALSE THEN CAST('xx' AS CHAR(1)) ELSE 'z' END AS f$q$)
        AS t(a text,b text,c text,d text,e text,f text));
END $character_casts$;
SET client_min_messages = error;
\set VERBOSITY default
DO $byte_assignments$
BEGIN
    ASSERT (SELECT a = 3 AND b = decode('00','hex')
        FROM gql.request($q$RETURN BYTE_LENGTH(CAST(X'AA' AS BINARY(3))) AS a,
            RIGHT(CAST(X'FF' AS BINARY(2)),1) AS b$q$) AS t(a int,b bytea));
    ASSERT (SELECT v = decode('41','hex') FROM gql.request(
        $q$LET x TYPED BINARY(1) = X'4100' RETURN x AS v$q$) AS t(v bytea));
    BEGIN
        PERFORM FROM gql.request($q$LET x TYPED BINARY(1) = X'41FF' RETURN x AS v$q$) AS t(v bytea);
        RAISE EXCEPTION 'LET discarded a nonzero byte';
    EXCEPTION WHEN SQLSTATE '22001' THEN NULL;
    END;
    ROLLBACK;
END $byte_assignments$;

-- §16.13 is used by FILTER and SELECT. The MATCH predicate has its
-- own rules and must remain inside the candidate scan.
DO $pattern_filter$
DECLARE
    stmt text;
    expected int;
    actual bigint;
BEGIN
    FOR stmt, expected IN VALUES
        ('FILTER TRUE MATCH (x)',3), ('FILTER WHERE FALSE MATCH (x)',0),
        ('FILTER WHERE NULL MATCH (x)',0), ('FILTER FALSE MATCH (x:P) WHERE x.s=TRUE',0),
        ('MATCH (x:Q) MATCH (x:P) FILTER WHERE x.s=TRUE',0),
        ('MATCH (x:Q) MATCH (x:P) FILTER x.s=TRUE',0),
        ('MATCH (x) FILTER x.s=1',2), ('MATCH (x) FILTER WHERE x.s=2',0),
        ('MATCH (x) FILTER WHERE x.s=1 FILTER x.k=1',1),
        ('MATCH (x) FILTER WHERE EXISTS { MATCH (x)-[:L]->(y) }',1),
        ('MATCH (x) OPTIONAL MATCH (x)-[e:L]->(y) FILTER WHERE e IS NULL',2),
        ('MATCH (x) OPTIONAL MATCH (x)-[e:L]->(y) FILTER WHERE y.k=2',2),
        ('MATCH (x) OPTIONAL MATCH (x)-[e:L]->(y) FILTER WHERE FALSE',0)
    LOOP
        SELECT count(*) INTO actual FROM gql.request(stmt||' RETURN TRUE AS ok') AS t(ok boolean);
        ASSERT actual = expected, stmt;
    END LOOP;
    ASSERT (SELECT count(*)=2 AND count(DISTINCT (e).id)=2 AND bool_and((x).id=(e).source)
        FROM gql.request('FILTER TRUE MATCH (x)-[e:L]->() RETURN *')
        AS t(e gql.typed_edge_value,x gql.typed_node_value));
    BEGIN
        PERFORM FROM gql.request('FILTER x.k=1 MATCH (x) RETURN TRUE AS ok') AS t(ok boolean);
        RAISE EXCEPTION 'FILTER before MATCH saw a future variable';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.request('MATCH (x:P) MATCH (x:P) FILTER x.s=TRUE RETURN TRUE AS ok') AS t(ok boolean);
        RAISE EXCEPTION 'FILTER skipped an incomparable pair on a surviving row';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ROLLBACK;
END $pattern_filter$;

-- §16.3. Join the incoming table or correlated record on shared
-- fields, preserve unrelated fields and reject incompatible overlaps.
DO $pattern_join$
DECLARE
    stmt text;
    expected integer;
    actual bigint;
    detail text;
BEGIN
    FOR stmt, expected IN VALUES
        ('MATCH (a:P) MATCH (b:P)',4), ('MATCH (a:P) MATCH (a)',2),
        ('MATCH (a:P) MATCH (a:Q)',0), ('MATCH (a:P) MATCH (a WHERE a.k=2)',1),
        ('MATCH (a:P) MATCH (a {k:1})',1), ('MATCH (a:Missing) MATCH (b)',0),
        ('MATCH (a:P)-[e:L]->(b) MATCH (b)<-[e]-(a)',2),
        ('MATCH (a:P)-[e:L]->(b) MATCH (b)-[e]->(a)',0),
        ('MATCH (a:P)-[e:L]-(b) MATCH (b)-[e]-(a)',4),
        ('MATCH (a:P)-[:L]->(b) MATCH (b)<-[:L]-(a)',4),
        ('MATCH (a:P) WHERE EXISTS { MATCH (a)-[]->(:Q) }',1),
        ('MATCH (a:P) WHERE EXISTS { (a)-[]->(:Q) }',1),
        ('MATCH (a:P)-[e:L]->(b) WHERE EXISTS { MATCH (z)-[e]->(a) }',0),
        ('MATCH (a:P)-[e:L]->(b) WHERE EXISTS { MATCH (z)<-[e]-(a) }',2),
        ('MATCH (x) LET y=x MATCH (y)',3), ('MATCH (x) LET y=x MATCH (y:Q)',1),
        ('MATCH (x) LET y=x MATCH (y)-[e]->(z) WHERE y.k=1',2),
        ('MATCH (x) LET y=x MATCH (y), (y:Q)',1),
        ('MATCH (x) LET y=x MATCH (y) MATCH (y:Q)',1),
        ('MATCH (x) LET y=x MATCH (z) WHERE EXISTS { MATCH (y:Q) }',3),
        ('MATCH (x) LET y=x MATCH (z) WHERE EXISTS { (y:Q) }',3),
        ('MATCH (x)-[e]->(b) LET q=e MATCH (a)-[q]->(d)',4),
        ('MATCH (x)-[e]->(b) LET q=e, y=x MATCH (y)-[q]->(d)',4),
        ('MATCH (x) LET y=x MATCH (y:Q) YIELD y',1),
        ('MATCH (x) LET y=x MATCH (y:Q)-[e]->(z) YIELD z',1),
        ('LET x=NULL MATCH (x)',0)
    LOOP
        SELECT count(*) INTO actual FROM gql.request(stmt || ' RETURN TRUE AS ok') AS t(ok boolean);
        ASSERT actual = expected, format('%s produced %s instead of %s', stmt, actual, expected);
    END LOOP;
    ASSERT (SELECT count(*) = 2 AND count(DISTINCT (e).id) = 2
               AND bool_and((z).id = (e).source AND (a).id = (e).target)
        FROM gql.request('MATCH (z:P)-[e:L]->(a) MATCH (a)<-[e]-(z) RETURN *')
        AS t(a gql.typed_node_value, e gql.typed_edge_value, z gql.typed_node_value));
    ASSERT (SELECT count(*) = 3 AND bool_and(eq) FROM gql.request(
        'MATCH (x) LET y=x OPTIONAL MATCH (y:Q) RETURN y.k=x.k AS eq') AS t(eq boolean));
    -- §16.3 GR6(c-g). P nodes and L edges have a numeric s. Q and M do
    -- not have s. A local comparison happens before the identity join,
    -- including when the candidate cannot possibly join the incoming row.
    FOR stmt IN VALUES
        ('MATCH (x:Q) MATCH (x:P) WHERE x.s=TRUE'),
        ('MATCH (x:Q) LET y=x MATCH (y:P) WHERE y.s=TRUE'),
        ('MATCH (x:Q) LET y=x MATCH (y:P WHERE y.s=TRUE)'),
        ('MATCH (x:Q) LET y=x MATCH (y:P {s:TRUE})'),
        ('MATCH (x:Q) LET y=x MATCH (z WHERE y.s=TRUE), (y:P)'),
        ('MATCH (x:Q) LET y=x MATCH (z WHERE y.s=TRUE)-[e]->(y:P)'),
        ('MATCH (x:Q) LET y=x MATCH (y:P) WHERE EXISTS { MATCH (z) WHERE y.s=TRUE }'),
        ('MATCH (x:Q) LET y=x MATCH (y:P) WHERE EXISTS { MATCH (y:P) WHERE y.s=TRUE }'),
        ('MATCH (x:Q) LET y=x MATCH (z) WHERE EXISTS { MATCH (y:P) WHERE y.s=TRUE }'),
        ('MATCH ()-[e:M]->() LET y=e MATCH ()-[y:L WHERE y.s=TRUE]->()'),
        ('MATCH ()-[e:M]->() LET y=e MATCH ()-[y:L]->() WHERE y.s=TRUE'),
        ('LET y=NULL MATCH (y:P) WHERE y.s=TRUE')
    LOOP
        BEGIN
            PERFORM FROM gql.request(stmt || ' RETURN TRUE AS ok') AS t(ok boolean);
            RAISE EXCEPTION 'identity join hid incomparable values: %', stmt;
        EXCEPTION WHEN SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - values not comparable', stmt;
        END;
        ROLLBACK;
    END LOOP;
    FOR stmt IN VALUES
        ('MATCH (x:P) MATCH (x:Q) WHERE x.s=TRUE'),
        ('MATCH (x:P) LET y=x MATCH (y:Q) WHERE y.s=TRUE'),
        ('MATCH (x:P) LET y=x MATCH (y:Q WHERE y.s=TRUE)'),
        ('MATCH (x:P) LET y=x MATCH (y:Q {s:TRUE})'),
        ('MATCH (x:P) LET y=x MATCH (z WHERE y.s=TRUE), (y:Q)'),
        ('MATCH (x:P) LET y=x MATCH (y:Q) WHERE EXISTS { MATCH (z) WHERE y.s=TRUE }'),
        ('MATCH ()-[e:L]->() LET y=e MATCH ()-[y:M WHERE y.s=TRUE]->()'),
        ('MATCH (x:Q) LET y=x MATCH (y:P) WHERE x.s=TRUE'),
        ('MATCH (x:Missing) LET y=x MATCH (y:P WHERE y.s=TRUE)'),
        ('MATCH (x:P) LET y=x MATCH (y:Missing) WHERE y.s=TRUE')
    LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.request(stmt || ' RETURN TRUE AS ok') AS t(ok boolean)), stmt;
    END LOOP;
    FOR stmt IN VALUES
        ('MATCH (a) MATCH ()-[a]->()'), ('MATCH ()-[e]->() MATCH (e)'),
        ('MATCH (a:P) WHERE EXISTS { MATCH ()-[a]->() }'),
        ('LET x=1 MATCH (x)'), ('LET x=1 MATCH (x:Missing)'),
        ('LET x=1 MATCH (a) WHERE EXISTS { MATCH (x) }'),
        ('MATCH (x) LET y=x MATCH ()-[y]->()'),
        ('MATCH (x) LET y=x.k MATCH (y)'),
        ('MATCH (x) LET x=1'), ('MATCH ()-[x]->() LET x=1')
    LOOP
        BEGIN
            PERFORM FROM gql.request(stmt || ' RETURN TRUE AS ok') AS t(ok boolean);
            RAISE EXCEPTION 'invalid overlap accepted: %', stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
END $pattern_join$;

-- §§9.2, 16.3 and 16.14. The input descriptor is available after the
-- producing query has expanded star, applied YIELD and chosen SQL types.
DO $pattern_input$
DECLARE
    stmt text;
    expected integer;
    actual bigint;
    detail text;
BEGIN
    FOR stmt, expected IN VALUES
        ('MATCH (n) RETURN n AS x NEXT MATCH (x)',3),
        ('MATCH (n) RETURN n AS x NEXT MATCH (y)',9),
        ('MATCH (n) RETURN n AS x NEXT YIELD x AS y MATCH (y)',3),
        ('MATCH (n) RETURN n AS x NEXT MATCH (x {k:2})',1),
        ('MATCH (n) RETURN n AS x NEXT MATCH (x) WHERE x.k=2',1),
        ('MATCH (n) RETURN n AS x NEXT MATCH (x) WHERE x.k=2 MATCH (x) WHERE x.k=2',1),
        ('MATCH (n) RETURN n AS x NEXT MATCH (x {k:1}) MATCH (x {k:2})',0),
        ('CALL { MATCH (n) RETURN n AS x } YIELD x AS y MATCH (y {k:1})',1),
        ('MATCH (a)-[e]->(b) RETURN * NEXT YIELD e AS z,b AS y,a AS x MATCH (x)-[z]->(y)',4),
        ('MATCH (a)-[e]->(b) RETURN e NEXT MATCH ()-[e]-()',7),
        ('MATCH (a)-[e]->(b) RETURN e NEXT MATCH ()-[e]->() WHERE e.k=2',1),
        ('MATCH (a)-[e]->(b) RETURN a,e,b NEXT MATCH (b)<-[e]-(a)',4),
        ('MATCH (a)-[e]->(b) RETURN a,e,b NEXT MATCH (b)-[e]->(a)',1),
        ('MATCH p=()-[]->() RETURN p NEXT MATCH p=()-[]->()',4),
        ('MATCH (x:P) RETURN x NEXT MATCH (x:Q) WHERE x.s=TRUE',0),
        ('MATCH (x:Missing) RETURN x NEXT MATCH (x:P) WHERE x.s=TRUE',0)
    LOOP
        SELECT c INTO STRICT actual FROM gql.request(stmt || ' RETURN COUNT(*) AS c GROUP BY ()') AS t(c bigint);
        ASSERT actual = expected, format('%s produced %s instead of %s', stmt, actual, expected);
    END LOOP;
    ASSERT (SELECT count(*) = 3 AND count(DISTINCT (x).id) = 3
        FROM gql.request('MATCH (n) RETURN n AS x NEXT MATCH (x) RETURN *') AS t(x gql.typed_node_value));
    ASSERT (SELECT count(*) = 3 AND bool_and(bound)
        FROM gql.request('MATCH (n) RETURN n AS x NEXT OPTIONAL MATCH (x:Missing)
                          RETURN x IS NOT NULL AS bound') AS t(bound boolean));
    ASSERT (SELECT count(*) = 1 AND bool_and(ok) FROM gql.request(
        'MATCH (x) RETURN x,TRUE AS b NEXT MATCH (x) ORDER BY x.k DESC LIMIT 1
         MATCH (x) WHERE x.k=3 RETURN b AS ok') AS t(ok boolean));
    FOR stmt IN VALUES
        ('MATCH (x:Q) RETURN x NEXT MATCH (x:P) WHERE x.s=TRUE'),
        ('CALL { MATCH (x:Q) RETURN x } YIELD x AS y MATCH (y:P WHERE y.s=TRUE)')
    LOOP
        BEGIN
            PERFORM FROM gql.request(stmt || ' RETURN TRUE AS ok') AS t(ok boolean);
            RAISE EXCEPTION 'candidate comparison skipped: %', stmt;
        EXCEPTION WHEN SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - values not comparable', stmt;
        END;
        ROLLBACK;
    END LOOP;
    FOR stmt IN VALUES
        ('RETURN 1 AS x NEXT MATCH (x:Missing)'),
        ('MATCH (x) RETURN x NEXT MATCH ()-[x]->()'),
        ('MATCH ()-[e]->() RETURN e NEXT MATCH (e)'),
        ('RETURN 1 AS x NEXT LET x=2'),
        ('CALL { RETURN 1 AS v } YIELD v AS x LET x=2'),
        ('LET x=2 CALL { RETURN 1 AS v } YIELD v AS x')
    LOOP
        BEGIN
            PERFORM FROM gql.request(stmt || ' RETURN TRUE AS ok') AS t(ok boolean);
            RAISE EXCEPTION 'invalid input overlap accepted: %', stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: syntax error or access rule violation', stmt;
        END;
    END LOOP;
    PERFORM gql.request('DROP GRAPH truth_labels DROP GRAPH patt');
    PERFORM gql.request('SESSION CLOSE');
END $pattern_input$;

-- §18.9. A sign prefixes a verbose INTEGER form. The accepted short
-- variants remain extensions and keep any standard width or size flag.
DO $integer_aliases$
DECLARE
    spelling record;
    q text;
    ok boolean;
BEGIN
    FOR spelling IN
        SELECT sign || short AS shorthand, sign || full_name AS standard
        FROM (VALUES ('SIGNED '), ('UNSIGNED ')) AS prefixes(sign)
        CROSS JOIN (VALUES
            ('INT','INTEGER'), ('INT8','INTEGER8'), ('INT16','INTEGER16'),
            ('INT32','INTEGER32'), ('INT64','INTEGER64'), ('INT128','INTEGER128'),
            ('INT256','INTEGER256'), ('SMALLINT','SMALL INTEGER'), ('BIGINT','BIG INTEGER'),
            ('SMALL INT','SMALL INTEGER'), ('BIG INT','BIG INTEGER')
        ) AS suffixes(short,full_name)
        UNION ALL VALUES ('SMALL INT','SMALL INTEGER'), ('BIG INT','BIG INTEGER')
    LOOP
        q := format('RETURN CAST(1 AS %s) = 1 AS ok', spelling.shorthand);
        ASSERT (SELECT count(*) = 1 AND min(character_position) = 18
                FROM gql.flag(q) WHERE feature_id = 'PGGQL_INTEGER_TYPE_ABBREVIATION'), q;
        ASSERT ARRAY(SELECT feature_id FROM gql.flag(q)
                     WHERE feature_id <> 'PGGQL_INTEGER_TYPE_ABBREVIATION' ORDER BY feature_id)
             = ARRAY(SELECT feature_id FROM gql.flag(replace(q, spelling.shorthand, spelling.standard))
                     ORDER BY feature_id), q;
        SELECT hit INTO STRICT ok FROM gql.request(q) AS t(hit boolean);
        ASSERT ok, q;
    END LOOP;
    FOREACH q IN ARRAY ARRAY['INT', 'INTEGER', 'SIGNED INTEGER', 'INT32', 'SMALLINT',
                              'UINT', 'UINT32', 'USMALLINT', 'UBIGINT', 'UNSIGNED BIG INTEGER'] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(format('RETURN CAST(1 AS %s) AS i', q))
                           WHERE feature_id = 'PGGQL_INTEGER_TYPE_ABBREVIATION'), q;
    END LOOP;
END $integer_aliases$;

-- §§4.16.2, 19.1–3, 20.20. Check SQL scalar expressions and the
-- compiled predicate path against PostgreSQL's three-valued operators.
DO $truth_tables$
DECLARE
    node_id gql.graphid;
    spellings constant text[] := ARRAY['TRUE','FALSE','UNKNOWN','NULL','p.t','p.f','p.z','p.absent'];
    truth constant boolean[] := ARRAY[true,false,NULL,NULL,true,false,NULL,NULL];
    a boolean;
    b boolean;
    q text;
    r record;
    accepted boolean;
BEGIN
    PERFORM gql.request('CREATE GRAPH truth_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH truth_probe');
    INSERT INTO truth_probe._ids(kind) VALUES ('n') RETURNING id INTO node_id;
    INSERT INTO truth_probe.nodes(id,labels,properties) VALUES (node_id,ARRAY['L'],
        gql.pack_property_map(ARRAY['t','f','z','i'],ARRAY[gql.pack_property_scalar(true),
            gql.pack_property_scalar(false),NULL,gql.pack_property_scalar(1)]));
    COMMIT;
    FOR i IN 1..cardinality(spellings) LOOP
        a := truth[i];
        q := format('MATCH (p:L) RETURN NOT %1$s AS inv, %1$s IS TRUE AS it, %1$s IS FALSE AS f,
            %1$s IS UNKNOWN AS u, %1$s IS NOT TRUE AS nt, %1$s IS NOT FALSE AS nf,
            %1$s IS NOT UNKNOWN AS nu, %1$s IS NULL AS n, %1$s IS NOT NULL AS nn,
            NOT %1$s IS TRUE AS invt, CASE WHEN %1$s THEN TRUE ELSE FALSE END AS chosen,
            CASE %1$s WHEN TRUE THEN TRUE WHEN FALSE THEN FALSE ELSE UNKNOWN END AS choice,
            COALESCE(%1$s,FALSE) IS TRUE AS def, NULLIF(%1$s,FALSE) IS UNKNOWN AS nul',spellings[i]);
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'], q;
        SELECT * INTO STRICT r FROM gql.request(q) AS t(inv boolean,it boolean,f boolean,u boolean,
            nt boolean,nf boolean,nu boolean,n boolean,nn boolean,invt boolean,chosen boolean,
            choice boolean,def boolean,nul boolean);
        ASSERT r.inv IS NOT DISTINCT FROM (NOT a) AND r.it = (a IS TRUE) AND r.f = (a IS FALSE)
            AND r.u = (a IS UNKNOWN) AND r.nt = (a IS NOT TRUE) AND r.nf = (a IS NOT FALSE)
            AND r.nu = (a IS NOT UNKNOWN) AND r.n = r.u AND r.nn = r.nu AND r.invt = r.nt
            AND r.chosen = r.it AND r.choice IS NOT DISTINCT FROM a AND r.def = r.it AND r.nul = r.nt, q;
        q := format('MATCH (p:L) WHERE %s RETURN TRUE AS v',spellings[i]);
        ASSERT EXISTS (SELECT FROM gql.request(q) AS t(v boolean)) = (a IS TRUE), q;
        FOR j IN 1..cardinality(spellings) LOOP
            b := truth[j];
            q := format('MATCH (p:L) RETURN %1$s AND %2$s AS ab, %1$s OR %2$s AS either,
                %1$s = %2$s AS eq, %1$s <> %2$s AS ne, %1$s < %2$s AS lt,
                %1$s <= %2$s AS le, %1$s > %2$s AS gt, %1$s >= %2$s AS ge,
                (%1$s AND %2$s) IS NOT FALSE AS kept, %1$s = %2$s IS UNKNOWN AS missing',
                spellings[i],spellings[j]);
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'], q;
            SELECT * INTO STRICT r FROM gql.request(q) AS t(ab boolean,either boolean,eq boolean,ne boolean,
                lt boolean,le boolean,gt boolean,ge boolean,kept boolean,missing boolean);
            ASSERT ROW(r.ab,r.either,r.eq,r.ne,r.lt,r.le,r.gt,r.ge,r.kept,r.missing)
                IS NOT DISTINCT FROM ROW(a AND b,a OR b,a=b,a<>b,a<b,a<=b,a>b,a>=b,
                                         (a AND b) IS NOT FALSE,(a=b) IS UNKNOWN), q;
            q := format('MATCH (p:L) WHERE %s AND %s RETURN TRUE AS v',spellings[i],spellings[j]);
            ASSERT EXISTS (SELECT FROM gql.request(q) AS t(v boolean)) = ((a AND b) IS TRUE), q;
            q := format('MATCH (p:L) WHERE %s OR %s RETURN TRUE AS v',spellings[i],spellings[j]);
            ASSERT EXISTS (SELECT FROM gql.request(q) AS t(v boolean)) = ((a OR b) IS TRUE), q;
            q := format('MATCH (p:L) WHERE NOT (%1$s AND %2$s) OR %1$s IS FALSE AND %2$s IS UNKNOWN
                         RETURN TRUE AS v',spellings[i],spellings[j]);
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'], q;
            SELECT EXISTS (SELECT FROM gql.request(q) AS t(v boolean)) INTO accepted;
            ASSERT accepted = ((NOT (a AND b) OR a IS FALSE AND b IS UNKNOWN) IS TRUE), q;
            q := format('MATCH (p:L) WHERE (%1$s = %2$s) IS NOT TRUE RETURN TRUE AS v',spellings[i],spellings[j]);
            ASSERT EXISTS (SELECT FROM gql.request(q) AS t(v boolean)) = ((a=b) IS NOT TRUE), q;
        END LOOP;
    END LOOP;
    ASSERT (SELECT v FROM gql.request(
        'RETURN TRUE OR FALSE AND UNKNOWN AS v') AS t(v boolean));
    ASSERT (SELECT v IS NULL FROM gql.request(
        'RETURN (TRUE OR FALSE) AND UNKNOWN AS v') AS t(v boolean));
    FOREACH q IN ARRAY ARRAY[
        'RETURN NOT NOT TRUE AS v', 'RETURN TRUE IS FALSE IS UNKNOWN AS v',
        'RETURN 1 IS NOT UNKNOWN AS v', 'RETURN TRUE OR 1 AS v',
        'RETURN FALSE AND (1+0) AS v', 'RETURN NOT 1 AS v',
        'RETURN UNKNOWN = 1 AS v', 'RETURN TRUE = TRUE = TRUE AS v',
        'MATCH (p:L) WHERE TRUE OR 1 RETURN TRUE AS v'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) AS t(v boolean);
            RAISE EXCEPTION 'accepted invalid Boolean expression %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    FOREACH q IN ARRAY ARRAY['RETURN p.i IS UNKNOWN AS v','RETURN NOT p.i AS v',
                             'WHERE p.i RETURN TRUE AS v'] LOOP
        BEGIN
            PERFORM FROM gql.request('MATCH (p:L) ' || q) AS t(v boolean);
            RAISE EXCEPTION 'accepted non-Boolean property %',q;
        EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    FOREACH q IN ARRAY ARRAY['RETURN p.t = p.i AS v','RETURN p.i >= p.t AS v',
                             'WHERE p.i < p.f RETURN TRUE AS v','WHERE p.t <> p.i RETURN TRUE AS v'] LOOP
        BEGIN
            PERFORM FROM gql.request('MATCH (p:L) ' || q) AS t(v boolean);
            RAISE EXCEPTION 'accepted incomparable properties %',q;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    PERFORM gql.request('DROP GRAPH truth_probe');
    PERFORM gql.request('SESSION CLOSE');
END $truth_tables$;

-- §20.9. A bare RETURN uses one input record for each aggregate.
-- A grouped control uses optional feature GQ15 to aggregate all five records.
BEGIN;
DO $truth_aggregates$
DECLARE
    node_id gql.graphid;
    x boolean;
    q text;
    r record;
BEGIN
    PERFORM gql.request('CREATE GRAPH truth_agg_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH truth_agg_probe');
    FOREACH x IN ARRAY ARRAY[true,false,true,NULL,NULL] LOOP
        INSERT INTO truth_agg_probe._ids(kind) VALUES ('n') RETURNING id INTO node_id;
        INSERT INTO truth_agg_probe.nodes(id,labels,properties) VALUES (node_id,ARRAY['B'],
            gql.pack_property_map(ARRAY['b'],ARRAY[gql.pack_property_scalar(x)]));
    END LOOP;
    q := 'RETURN COUNT(*) AS n, COUNT(ALL FALSE) AS cf, COUNT(UNKNOWN) AS cu,
            COUNT(DISTINCT UNKNOWN) AS du, MIN(UNKNOWN) AS lu, MAX(UNKNOWN) AS hu,
            MIN(FALSE) AS lo, MAX(DISTINCT TRUE) AS hi';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)), q;
    SELECT * INTO STRICT r FROM gql.request(q)
        AS t(n bigint,cf bigint,cu bigint,du bigint,lu boolean,hu boolean,lo boolean,hi boolean);
    ASSERT r.n=1 AND r.cf=1 AND r.cu=0 AND r.du=0 AND r.lu IS NULL AND r.hu IS NULL
        AND r.lo IS FALSE AND r.hi IS TRUE;
    q := 'MATCH (p:B) RETURN COUNT(*) AS n, COUNT(p.b) AS c, COUNT(ALL p.b) AS a,
                 COUNT(DISTINCT p.b) AS d, MIN(p.b=TRUE) AS lo, MAX(p.b=TRUE) AS hi';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'], q;
    ASSERT (SELECT count(*)=5 AND sum(n)=5 AND sum(c)=3 AND sum(a)=3 AND sum(d)=3
        AND count(*) FILTER (WHERE lo IS TRUE AND hi IS TRUE)=2
        AND count(*) FILTER (WHERE lo IS FALSE AND hi IS FALSE)=1
        AND count(*) FILTER (WHERE lo IS UNKNOWN AND hi IS UNKNOWN)=2
        FROM gql.request(q) AS t(n bigint,c bigint,a bigint,d bigint,lo boolean,hi boolean));
    SELECT * INTO STRICT r FROM gql.request(q || ' GROUP BY ()')
        AS t(n bigint,c bigint,a bigint,d bigint,lo boolean,hi boolean);
    ASSERT r.n=5 AND r.c=3 AND r.a=3 AND r.d=2 AND r.lo IS FALSE AND r.hi IS TRUE;
    SELECT * INTO STRICT r FROM gql.request(replace(q,'p:B','p:Missing') || ' GROUP BY ()')
        AS t(n bigint,c bigint,a bigint,d bigint,lo boolean,hi boolean);
    ASSERT r.n=0 AND r.c=0 AND r.a=0 AND r.d=0 AND r.lo IS NULL AND r.hi IS NULL;
    ASSERT (SELECT array_agg(v) = ARRAY[false,true,NULL] FROM gql.request(
        'MATCH (p:B) RETURN DISTINCT p.b = TRUE AS v ORDER BY v ASC NULLS LAST') AS t(v boolean));
    ASSERT (SELECT n=1e308 FROM gql.request('RETURN SUM(1e308*1e0) AS n') AS t(n float8));
    BEGIN
        PERFORM FROM gql.request('RETURN SUM(1e308*1e308) AS n') AS t(n float8);
        RAISE EXCEPTION 'overflow in SUM operand was ignored';
    EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
    END;
    FOREACH q IN ARRAY ARRAY['RETURN SUM(FALSE) AS n','RETURN AVG(UNKNOWN) AS n',
                             'RETURN (COUNT(*)) AS n',
                             'RETURN COUNT(ALL *) AS n','RETURN COUNT(DISTINCT *) AS n',
                             'RETURN COUNT(EXISTS { (p) }) AS n',
                             'RETURN COUNT(EXISTS { RETURN 1 AS v }) AS n',
                             'RETURN COUNT(MIN(TRUE) IS TRUE) AS n',
                             'RETURN COUNT(CASE WHEN UNKNOWN THEN COUNT(TRUE) ELSE 0 END) AS n'] LOOP
        BEGIN
            PERFORM FROM gql.request(q) AS t(n numeric);
            RAISE EXCEPTION 'invalid aggregate accepted for %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $truth_aggregates$;
ROLLBACK;

-- §20.21 GR 1–2. A Boolean UNKNOWN is typed, while a missing numeric
-- primary propagates a null within the containing numeric expression.
DO $null_arithmetic$
DECLARE
    node_id gql.graphid;
    arg text;
    signs text;
    q text;
    r record;
BEGIN
    PERFORM gql.request('CREATE GRAPH null_arithmetic_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH null_arithmetic_probe');
    INSERT INTO null_arithmetic_probe._ids(kind) VALUES ('n') RETURNING id INTO node_id;
    INSERT INTO null_arithmetic_probe.nodes(id,labels,properties) VALUES (node_id,ARRAY['L'],
        gql.pack_property_map(ARRAY['z','i'],ARRAY[NULL,gql.pack_property_scalar(1)]));
    COMMIT;
    FOREACH arg IN ARRAY ARRAY['NULL','NULLIF(3,3)','NULLIF(3e0,3e0)','p.absent','p.z','NULLIF(p.i,1)'] LOOP
        signs := CASE WHEN arg = 'NULL' THEN 'TRUE AS a, TRUE AS b,'
            ELSE format('(+%1$s) IS NULL AS a, (-%1$s) IS NULL AS b,',arg) END;
        q := format('MATCH (p:L) RETURN %2$s
                    (%1$s + 1) IS NULL AS c, (1 + %1$s) IS NULL AS d,
                    (%1$s - 1) IS NULL AS e, (1 - %1$s) IS NULL AS f,
                    (%1$s * 1) IS NULL AS g, (1 * %1$s) IS NULL AS h,
                    (%1$s / 0) IS NULL AS i, (0 / %1$s) IS NULL AS j,
                    (1 / 0 * %1$s) IS NULL AS k, (1e0 / 0 + %1$s) IS NULL AS l',arg,signs);
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'], q;
        SELECT * INTO STRICT r FROM gql.request(q) AS t(a boolean,b boolean,c boolean,d boolean,
            e boolean,f boolean,g boolean,h boolean,i boolean,j boolean,k boolean,l boolean);
        ASSERT r.a AND r.b AND r.c AND r.d AND r.e AND r.f AND r.g AND r.h AND r.i AND r.j AND r.k AND r.l, q;
    END LOOP;
    ASSERT (SELECT a=17 AND b=3.5 AND c=1
        FROM gql.request('RETURN 17 AS a, 3.5e0 AS b, ABS(-1) AS c') AS t(a numeric,b float8,c numeric));
    FOREACH arg IN ARRAY ARRAY['-UNKNOWN','UNKNOWN + 1','FALSE / 1','1 * TRUE','1 - (1=1)'] LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN ' || arg || ' AS v') AS t(v numeric);
            RAISE EXCEPTION 'non-numeric primary accepted for %',arg;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    FOREACH q IN ARRAY ARRAY['RETURN NULL + 1/0 AS v','RETURN (1/0) * NULL AS v'] LOOP
        BEGIN
            PERFORM FROM gql.request(q) AS t(v numeric);
            RAISE EXCEPTION 'null masked an independent numeric expression for %',q;
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    PERFORM gql.request('DROP GRAPH null_arithmetic_probe');
    PERFORM gql.request('SESSION CLOSE');
END $null_arithmetic$;

-- §§19.5, 20.21 SR 2–3 and 21.2 SR 67. A sign with no typed
-- expression supplying a context applies ID085 to its primary.
BEGIN;
DO $contextless_signed_null$
DECLARE
    fixture record;
    test record;
    q text;
    detail text;
BEGIN
    PERFORM gql.request('CREATE GRAPH signed_null_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH signed_null_probe');
    PERFORM gql.request('INSERT (:Probe)');
    FOR fixture IN SELECT * FROM (VALUES
        ('',1),('MATCH (p:Probe) ',1),('MATCH (p:Absent) ',0)
    ) AS inputs(prefix,row_count) LOOP
        FOR test IN SELECT * FROM (VALUES
            ('-NULL','numeric'),('+(NULL)','numeric'),('(-NULL)','numeric'),
            ('-NULLIF(NULL,NULL)','numeric'),('+NULLIF((NULL),NULL)','numeric'),
            ('(+NULL) IS NULL','boolean'),('(-NULLIF(NULL,(NULL))) IS NOT NULL','boolean')
        ) AS expressions(body,carrier) LOOP
            q := fixture.prefix || 'RETURN ' || test.body || ' AS v';
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END
                AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'signed_null_probe')
                          ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,q;
            BEGIN
                EXECUTE format('SELECT v FROM gql.request($1) t(v %s)',test.carrier) USING q;
                RAISE EXCEPTION 'accepted a contextless signed NULL in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                    AND detail = 'Status: error: syntax error or access rule violation',q;
            END;
        END LOOP;
        q := fixture.prefix || 'RETURN -CAST(NULL AS INTEGER) AS i,+CAST(NULL AS FLOAT) AS f';
        ASSERT (SELECT count(*) = fixture.row_count AND count(i)=0 AND count(f)=0
            FROM gql.request(q) t(i integer,f float8)),q;
        q := fixture.prefix || 'RETURN -NULLIF(1,1) AS i,+NULLIF(1e0,1e0) AS f,
            -NULL + 1 AS j,1e0 + (-NULL) AS g,
            CASE WHEN TRUE THEN -NULL ELSE 1e0 END AS h';
        ASSERT (SELECT count(*) = fixture.row_count AND count(i)=0 AND count(f)=0
                AND count(j)=0 AND count(g)=0 AND count(h)=0
            FROM gql.request(q) t(i numeric,f float8,j numeric,g float8,h float8)),q;
    END LOOP;
    FOR test IN VALUES ('RETURN -NULL AS v UNION ALL RETURN 1 AS v'),
                       ('RETURN 1 AS v UNION ALL RETURN +(NULL) AS v') LOOP
        ASSERT (SELECT count(*)=2 AND count(v)=1 AND min(v)=1
            FROM gql.request(test.column1) t(v numeric)),test.column1;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $contextless_signed_null$;
ROLLBACK;

-- §§19.5, 20.21 SR 3 and 21.2 SR 67. A fixed MATCH WHERE null
-- test does not give the primary of a signed NULL a numeric type.
BEGIN;
DO $where_signed_null$
DECLARE
    fixture record;
    control record;
    condition text;
    detail text;
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH where_signed_null_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH where_signed_null_probe');
    PERFORM gql.request('INSERT (:Probe)');
    FOR fixture IN SELECT * FROM (VALUES
        ('MATCH (p:Probe) WHERE ',1),('MATCH (p:Absent) WHERE ',0)
    ) AS inputs(prefix,row_count) LOOP
        FOREACH condition IN ARRAY ARRAY[
            '(-NULL) IS NULL','(+(NULL)) IS NOT NULL','(-NULLIF(NULL,NULL)) IS NULL',
            '(-UNKNOWN) IS NULL'
        ] LOOP
            q := fixture.prefix || condition || ' RETURN TRUE AS v';
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END
                AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'where_signed_null_probe')
                          ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,q;
            BEGIN
                PERFORM FROM gql.request(q) t(v boolean);
                RAISE EXCEPTION 'accepted a contextless signed NULL in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                    AND detail = 'Status: error: syntax error or access rule violation',q;
            END;
        END LOOP;
        FOR control IN SELECT * FROM (VALUES
            ('(-CAST(NULL AS INTEGER)) IS NULL',true),
            ('(+CAST(NULL AS FLOAT)) IS NOT NULL',false),
            ('(-NULLIF(1,1)) IS NULL',true),
            ('((-NULL) + 1e0) IS NULL',true)
        ) AS contexts(body,keep_row) LOOP
            q := fixture.prefix || control.body || ' RETURN TRUE AS v';
            ASSERT (SELECT count(*) = CASE WHEN control.keep_row THEN fixture.row_count ELSE 0 END
                FROM gql.request(q) t(v boolean)),q;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $where_signed_null$;
ROLLBACK;

-- §§19.5, 20.20, 20.21 SR 3 and 21.2 SR 67. The Boolean
-- operators in a fixed MATCH WHERE leave the null test's primary untyped.
BEGIN;
DO $boolean_where_signed_null$
DECLARE
    fixture record;
    form record;
    condition text;
    detail text;
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH boolean_where_null_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH boolean_where_null_probe');
    PERFORM gql.request('INSERT (:Probe)');
    FOR fixture IN SELECT * FROM (VALUES
        ('MATCH (p:Probe) WHERE ',1),('MATCH (p:Absent) WHERE ',0)
    ) AS inputs(prefix,row_count) LOOP
        FOR form IN SELECT * FROM (VALUES
            ('TRUE AND (%s)',true),('FALSE AND (%s)',false),
            ('TRUE OR (%s)',true),('FALSE OR (%s)',true),
            ('(%s) AND TRUE',true),('(%s) OR TRUE',true),
            ('NOT (%s)',false),('NOT (FALSE OR (%s))',false)
        ) AS predicates(template,is_true) LOOP
            FOREACH condition IN ARRAY ARRAY[
                '(-NULL) IS NULL','(+(NULL)) IS NOT NULL','(-NULLIF(NULL,NULL)) IS NULL',
                '(-UNKNOWN) IS NULL'
            ] LOOP
                q := fixture.prefix || format(form.template,condition) || ' RETURN TRUE AS v';
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                             ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END
                    AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'boolean_where_null_probe')
                              ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,q;
                BEGIN
                    PERFORM FROM gql.request(q) t(v boolean);
                    RAISE EXCEPTION 'accepted an untyped signed NULL in Boolean WHERE: %',q;
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                        AND detail = 'Status: error: syntax error or access rule violation',q;
                END;
            END LOOP;
            FOREACH condition IN ARRAY ARRAY[
                '(-CAST(NULL AS INTEGER)) IS NULL','(+CAST(NULL AS FLOAT)) IS NULL',
                '((-NULL) + 1e0) IS NULL'
            ] LOOP
                q := fixture.prefix || format(form.template,condition) || ' RETURN TRUE AS v';
                ASSERT (SELECT count(*) = CASE WHEN form.is_true THEN fixture.row_count ELSE 0 END
                    FROM gql.request(q) t(v boolean)),q;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $boolean_where_signed_null$;
ROLLBACK;

-- §§19.5, 20.7, 20.21 SR 3 and 21.2 SR 67. A searched WHEN
-- null test supplies no type to the primary of a signed NULL.
BEGIN;
DO $case_signed_null$
DECLARE
    fixture record;
    control record;
    condition text;
    later boolean;
    detail text;
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH case_signed_null_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH case_signed_null_probe');
    PERFORM gql.request('INSERT (:Probe)');
    FOR fixture IN SELECT * FROM (VALUES
        ('',1),('MATCH (p:Probe) ',1),('MATCH (p:Absent) ',0)
    ) AS inputs(prefix,row_count) LOOP
        FOREACH condition IN ARRAY ARRAY[
            '(-NULL) IS NULL','(+(NULL)) IS NOT NULL','(-NULLIF(NULL,NULL)) IS NULL',
            '(-UNKNOWN) IS NULL'
        ] LOOP
            FOREACH later IN ARRAY ARRAY[false,true] LOOP
                q := fixture.prefix || 'RETURN CASE ' ||
                    CASE WHEN later THEN 'WHEN TRUE THEN FALSE ' ELSE '' END ||
                    'WHEN ' || condition || ' THEN TRUE ELSE FALSE END AS v';
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                             ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END
                    AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'case_signed_null_probe')
                              ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,q;
                BEGIN
                    PERFORM FROM gql.request(q) t(v boolean);
                    RAISE EXCEPTION 'accepted a contextless signed NULL in %',q;
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                        AND detail = 'Status: error: syntax error or access rule violation',q;
                END;
            END LOOP;
        END LOOP;
        FOR control IN SELECT * FROM (VALUES
            ('(-CAST(NULL AS INTEGER)) IS NULL',true),
            ('(+CAST(NULL AS FLOAT)) IS NOT NULL',false),
            ('(-NULLIF(1,1)) IS NULL',true),
            ('((-NULL) + 1e0) IS NULL',true),
            ('1e0 = (NULL)',false),
            ('NULL IS NULL',true)
        ) AS contexts(body,is_true) LOOP
            q := fixture.prefix || 'RETURN CASE WHEN ' || control.body || ' THEN TRUE ELSE FALSE END AS v';
            ASSERT (SELECT count(*)=fixture.row_count
                    AND count(*) FILTER (WHERE v) = CASE WHEN control.is_true THEN fixture.row_count ELSE 0 END
                FROM gql.request(q) t(v boolean)),q;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $case_signed_null$;
ROLLBACK;

-- §§19.5, 20.7, 20.20, 20.21 SR 3 and 21.2 SR 67. A null test
-- below a Boolean operator still checks the signed primary statically.
BEGIN;
DO $boolean_scalar_signed_null$
DECLARE
    fixture record;
    layout record;
    form record;
    control record;
    condition text;
    detail text;
    q text;
    expected_flags text[];
BEGIN
    PERFORM gql.request('CREATE GRAPH boolean_scalar_null_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH boolean_scalar_null_probe');
    PERFORM gql.request('INSERT (:Probe)');
    FOR fixture IN SELECT * FROM (VALUES
        ('',1),('MATCH (p:Probe) ',1),('MATCH (p:Absent) ',0)
    ) AS inputs(prefix,row_count) LOOP
        FOR layout IN SELECT * FROM (VALUES
            ('RETURN %s AS v',false),
            ('RETURN CASE WHEN %s THEN TRUE ELSE FALSE END AS v',false),
            ('RETURN CASE WHEN TRUE THEN TRUE WHEN %s THEN FALSE ELSE FALSE END AS v',true)
        ) AS projections(template,earlier_true) LOOP
            FOR form IN SELECT * FROM (VALUES
                ('FALSE AND (%s)',false),('TRUE OR (%s)',true),('NOT (%s)',false)
            ) AS predicates(template,is_true) LOOP
                FOREACH condition IN ARRAY ARRAY[
                    '(-NULL) IS NULL','(+(NULL)) IS NOT NULL','(-NULLIF(NULL,NULL)) IS NULL',
                    '(-UNKNOWN) IS NULL'
                ] LOOP
                    q := fixture.prefix || format(layout.template,format(form.template,condition));
                    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                                 ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END
                        AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'boolean_scalar_null_probe')
                                  ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,q;
                    BEGIN
                        PERFORM FROM gql.request(q) t(v boolean);
                        RAISE EXCEPTION 'accepted a contextless signed NULL under a Boolean operator in %',q;
                    EXCEPTION WHEN SQLSTATE '42000' THEN
                        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                        ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                            AND detail = 'Status: error: syntax error or access rule violation',q;
                    END;
                END LOOP;
                FOR control IN SELECT * FROM (VALUES
                    ('(-CAST(NULL AS INTEGER)) IS NULL',ARRAY['GA05']),
                    ('(+CAST(NULL AS FLOAT)) IS NULL',ARRAY['GA05']),
                    ('((-NULL) + 1e0) IS NULL',ARRAY[]::text[])
                ) AS contexts(body,flags) LOOP
                    q := fixture.prefix || format(layout.template,format(form.template,control.body));
                    expected_flags := CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1']
                                           ELSE ARRAY[]::text[] END ||
                        CASE WHEN control.flags=ARRAY[]::text[] THEN ARRAY[]::text[]
                             WHEN control.flags=ARRAY['GA05'] THEN ARRAY['GA05@'||strpos(q,'CAST')]
                             ELSE ARRAY['UNCLASSIFIED_CONTROL_FLAGS'] END;
                    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                                 ORDER BY character_position,feature_id) = expected_flags
                        AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'boolean_scalar_null_probe')
                                  ORDER BY character_position,feature_id) = expected_flags,q;
                    ASSERT (SELECT count(*)=fixture.row_count AND count(v)=fixture.row_count
                            AND count(*) FILTER (WHERE v) =
                                CASE WHEN layout.earlier_true OR form.is_true THEN fixture.row_count ELSE 0 END
                        FROM gql.request(q) t(v boolean)),q;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $boolean_scalar_signed_null$;
ROLLBACK;

-- §§19.3, 20.21 SR 3 and 21.2 SR 67. Equality between untyped
-- NULL primaries supplies no numeric declaration for a sign.
BEGIN;
CREATE FUNCTION pg_temp.check_signed_comparison_null_sites(text,text,text,integer) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_comparison_null_sites' LANGUAGE C STRICT;
DO $signed_null_equality$
DECLARE
    fixture record;
    expression text;
    detail text;
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH signed_equality_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH signed_equality_probe');
    PERFORM gql.request('INSERT (:Probe)');
    FOR fixture IN SELECT * FROM (VALUES
        ('',1),('MATCH (p:Probe) ',1),('MATCH (p:Absent) ',0)
    ) AS inputs(prefix,row_count) LOOP
        FOREACH expression IN ARRAY ARRAY['(-NULL)=(+NULL)','(-NULL)=(NULL)','(NULL)=(+NULL)'] LOOP
            q := fixture.prefix || 'RETURN ' || expression || ' AS v';
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END
                AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'signed_equality_probe')
                          ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,q;
            BEGIN
                PERFORM FROM gql.request(q) t(v boolean);
                RAISE EXCEPTION 'accepted a signed NULL without a typed comparison operand in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                    AND detail = 'Status: error: syntax error or access rule violation',q;
            END;
        END LOOP;
        q := fixture.prefix || 'RETURN NULL=NULL AS v';
        ASSERT pg_temp.check_signed_comparison_null_sites('signed_equality_probe',q,'BOOLEAN',2),q;
        ASSERT (SELECT count(*)=fixture.row_count AND count(v)=0 FROM gql.request(q) t(v boolean)),q;
        FOREACH expression IN ARRAY ARRAY[
            '(-NULL)=1e0','17=(+NULL)',
            '(-NULL)=CAST(NULL AS INTEGER)','CAST(NULL AS FLOAT)=(+NULL)',
            '(-CAST(NULL AS INTEGER))=(NULL)','(NULL)=(+CAST(NULL AS FLOAT))'
        ] LOOP
            q := fixture.prefix || 'RETURN ' || expression || ' AS v';
            ASSERT (SELECT count(*)=fixture.row_count AND count(v)=0 FROM gql.request(q) t(v boolean)),q;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $signed_null_equality$;
ROLLBACK;

-- §§19.3, 20.7, 20.21 SR 3 and 21.2 SR 67. A direct equality
-- supplies no declaration when both operands are untyped NULL literals.
BEGIN;
DO $predicate_signed_null_equality$
DECLARE
    fixture record;
    condition text;
    detail text;
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH predicate_signed_equality_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH predicate_signed_equality_probe');
    PERFORM gql.request('INSERT (:Probe)');
    FOR fixture IN SELECT * FROM (VALUES
        ('MATCH (p:Probe) WHERE %s RETURN TRUE AS v',0,0),
        ('MATCH (p:Absent) WHERE %s RETURN TRUE AS v',0,0),
        ('RETURN CASE WHEN %s THEN TRUE ELSE FALSE END AS v',1,0),
        ('MATCH (p:Probe) RETURN CASE WHEN %s THEN TRUE ELSE FALSE END AS v',1,0),
        ('MATCH (p:Absent) RETURN CASE WHEN %s THEN TRUE ELSE FALSE END AS v',0,0),
        ('RETURN CASE WHEN TRUE THEN TRUE WHEN %s THEN FALSE ELSE FALSE END AS v',1,1),
        ('MATCH (p:Probe) RETURN CASE WHEN TRUE THEN TRUE WHEN %s THEN FALSE ELSE FALSE END AS v',1,1),
        ('MATCH (p:Absent) RETURN CASE WHEN TRUE THEN TRUE WHEN %s THEN FALSE ELSE FALSE END AS v',0,0)
    ) AS forms(template,row_count,true_count) LOOP
        FOREACH condition IN ARRAY ARRAY[
            '(-NULL)=(+NULL)','(+NULL)=(-NULL)',
            '(-NULL)=(NULL)','(NULL)=(-NULL)','(+NULL)=(NULL)','(NULL)=(+NULL)',
            '(-UNKNOWN)=(NULL)'
        ] LOOP
            q := format(fixture.template,condition);
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END
                AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'predicate_signed_equality_probe')
                          ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,q;
            BEGIN
                PERFORM FROM gql.request(q) t(v boolean);
                RAISE EXCEPTION 'accepted a signed NULL without a typed comparison operand in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                    AND detail = 'Status: error: syntax error or access rule violation',q;
            END;
        END LOOP;
        FOREACH condition IN ARRAY ARRAY[
            'NULL=NULL','(-NULL)=1','1e0=(+NULL)',
            '(-NULL)=CAST(NULL AS INTEGER)','CAST(NULL AS FLOAT)=(+NULL)',
            '(-CAST(NULL AS INTEGER))=(NULL)','(NULL)=(+CAST(NULL AS FLOAT))'
        ] LOOP
            q := format(fixture.template,condition);
            ASSERT (SELECT count(*)=fixture.row_count AND count(*) FILTER (WHERE v)=fixture.true_count
                FROM gql.request(q) t(v boolean)),q;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $predicate_signed_null_equality$;
ROLLBACK;

-- §§19.3, 20.21 SR 3, 21.2 SR 67 and 22.13–22.14. Inequality
-- and ordering also leave two untyped NULL operands without a numeric type.
BEGIN;
DO $signed_null_comparison_operators$
DECLARE
    fixture record;
    operands record;
    op text;
    detail text;
    q text;
    expected_flags text[];
BEGIN
    PERFORM gql.request('CREATE GRAPH signed_operator_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH signed_operator_probe');
    PERFORM gql.request('INSERT (:Probe)');
    FOR fixture IN SELECT * FROM (VALUES
        ('RETURN %s AS v',ARRAY[NULL]::boolean[]),
        ('MATCH (p:Probe) WHERE %s RETURN TRUE AS v',ARRAY[]::boolean[]),
        ('MATCH (p:Absent) WHERE %s RETURN TRUE AS v',ARRAY[]::boolean[]),
        ('RETURN CASE WHEN %s THEN TRUE ELSE FALSE END AS v',ARRAY[false]),
        ('MATCH (p:Probe) RETURN CASE WHEN TRUE THEN TRUE WHEN %s THEN FALSE ELSE FALSE END AS v',ARRAY[true])
    ) AS sites(template,expected) LOOP
        FOREACH op IN ARRAY ARRAY['<>','<','<=','>','>='] LOOP
            FOR operands IN SELECT * FROM (VALUES
                ('(-NULL)','(+NULL)',true,ARRAY[]::text[]),
                ('(-NULL)','(NULL)',true,ARRAY[]::text[]),
                ('(NULL)','(+NULL)',true,ARRAY[]::text[]),
                ('(-UNKNOWN)','(NULL)',true,ARRAY[]::text[]),
                ('NULL','NULL',false,ARRAY[]::text[]),
                ('(-NULL)','1e0',false,ARRAY[]::text[]),
                ('(-CAST(NULL AS INTEGER))','(NULL)',false,ARRAY['GA05'])
            ) AS inputs(lhs,rhs,reject,flags) LOOP
                q := format(fixture.template, format('%s %s %s',operands.lhs,op,operands.rhs));
                expected_flags := CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1']
                                       ELSE ARRAY[]::text[] END ||
                    CASE WHEN operands.flags=ARRAY[]::text[] THEN ARRAY[]::text[]
                         WHEN operands.flags=ARRAY['GA05'] THEN ARRAY['GA05@'||strpos(q,'CAST')]
                         ELSE ARRAY['UNCLASSIFIED_CONTROL_FLAGS'] END;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                             ORDER BY character_position,feature_id) = expected_flags
                    AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'signed_operator_probe')
                              ORDER BY character_position,feature_id) = expected_flags,q;
                IF operands.reject THEN
                    BEGIN
                        PERFORM FROM gql.request(q) t(v boolean);
                        RAISE EXCEPTION 'accepted a signed NULL without a typed comparison operand in %',q;
                    EXCEPTION WHEN SQLSTATE '42000' THEN
                        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                        ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                            AND detail = 'Status: error: syntax error or access rule violation',q;
                    END;
                ELSE
                    ASSERT ARRAY(SELECT v FROM gql.request(q) t(v boolean))
                        IS NOT DISTINCT FROM fixture.expected,q;
                END IF;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $signed_null_comparison_operators$;
ROLLBACK;

-- §20.7 SR 1 b–d). The implicit COALESCE null tests and NULLIF
-- equality impose the same numeric primary checks as the written CASE.
BEGIN;
DO $signed_null_case_abbreviations$
DECLARE
    fixture record;
    pair record;
    expression text;
    projection record;
    detail text;
    q text;
    agrees boolean;
BEGIN
    PERFORM gql.request('CREATE GRAPH signed_case_abbreviation_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH signed_case_abbreviation_probe');
    PERFORM gql.request('INSERT (:Probe)');
    FOR fixture IN SELECT * FROM (VALUES
        ('',1),('MATCH (p:Probe) ',1),('MATCH (p:Absent) ',0)
    ) AS inputs(prefix,row_count) LOOP
        FOR pair IN SELECT * FROM (VALUES
            ('COALESCE(-NULL,1)','CASE WHEN (-NULL) IS NOT NULL THEN -NULL ELSE 1 END','numeric'),
            ('COALESCE(1,+(NULL),2)',
             'CASE WHEN 1 IS NOT NULL THEN 1 WHEN (+(NULL)) IS NOT NULL THEN +(NULL) ELSE 2 END','numeric'),
            ('NULLIF(-NULL,NULL)','CASE WHEN (-NULL)=(NULL) THEN NULL ELSE -NULL END','numeric'),
            ('NULLIF(NULL,+(NULL))','CASE WHEN (NULL)=(+NULL) THEN NULL ELSE (NULL) END','boolean'),
            ('NULLIF(-NULL,+(NULL))','CASE WHEN (-NULL)=(+NULL) THEN NULL ELSE -NULL END','numeric')
        ) AS cases(abbreviation,expanded,carrier) LOOP
            FOREACH expression IN ARRAY ARRAY[pair.abbreviation,pair.expanded] LOOP
                q := fixture.prefix || 'RETURN ' || expression || ' AS v';
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                             ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END
                    AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'signed_case_abbreviation_probe')
                              ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,q;
                BEGIN
                    EXECUTE format('SELECT v FROM gql.request($1) t(v %s)',pair.carrier) USING q;
                    RAISE EXCEPTION 'accepted a contextless signed NULL in %',q;
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                        AND detail = 'Status: error: syntax error or access rule violation',q;
                END;
            END LOOP;
        END LOOP;
        FOR pair IN SELECT * FROM (VALUES
            ('COALESCE(-CAST(NULL AS INTEGER),1)',
             'CASE WHEN (-CAST(NULL AS INTEGER)) IS NOT NULL THEN -CAST(NULL AS INTEGER) ELSE 1 END',
             'numeric','numeric','1'),
            ('COALESCE(1,+CAST(NULL AS INTEGER),2)',
             'CASE WHEN 1 IS NOT NULL THEN 1 WHEN (+CAST(NULL AS INTEGER)) IS NOT NULL THEN +CAST(NULL AS INTEGER) ELSE 2 END',
             'numeric','numeric','1'),
            ('NULLIF(-CAST(NULL AS INTEGER),NULL)',
             'CASE WHEN (-CAST(NULL AS INTEGER))=(NULL) THEN NULL ELSE -CAST(NULL AS INTEGER) END',
             'integer','integer',NULL),
            ('NULLIF(NULL,+CAST(NULL AS FLOAT))',
             'CASE WHEN (NULL)=(+CAST(NULL AS FLOAT)) THEN NULL ELSE (NULL) END',
             'boolean','boolean',NULL)
        ) AS controls(abbreviation,expanded,abbreviation_carrier,expanded_carrier,value) LOOP
            FOR projection IN SELECT * FROM (VALUES
                (pair.abbreviation,pair.abbreviation_carrier),(pair.expanded,pair.expanded_carrier)
            ) AS results(body,carrier) LOOP
                q := fixture.prefix || 'RETURN ' || projection.body || ' AS v';
                EXECUTE format('SELECT count(*)=$2 AND min(v::text) IS NOT DISTINCT FROM $3
                    FROM gql.request($1) t(v %s)',projection.carrier)
                    INTO STRICT agrees USING q,fixture.row_count,
                        CASE WHEN fixture.row_count = 0 THEN NULL ELSE pair.value END;
                ASSERT agrees,q;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $signed_null_case_abbreviations$;
ROLLBACK;

-- §§20.7 SR 5, 20.21 SR 3 and 21.2 SR 67. An entirely untyped
-- set of result arms cannot declare a numeric primary under a sign.
BEGIN;
CREATE FUNCTION pg_temp.check_signed_choice_result_type(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_null_site' LANGUAGE C STRICT;
DO $choice_result_signed_null$
DECLARE
    fixture record;
    control record;
    body text;
    q text;
    expected_flags text[];
    detail text;
    agrees boolean;
BEGIN
    PERFORM gql.request('CREATE GRAPH signed_choice_result_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH signed_choice_result_probe');
    PERFORM gql.request('INSERT (:Probe)');
    FOR fixture IN SELECT * FROM (VALUES
        ('',1),('MATCH (p:Probe) ',1),('MATCH (p:Absent) ',0)
    ) AS inputs(prefix,row_count) LOOP
        FOREACH body IN ARRAY ARRAY[
            'CASE WHEN 1=1 THEN -NULL ELSE NULL END',
            'CASE WHEN TRUE THEN (NULL) ELSE +(NULL) END',
            'CASE WHEN TRUE THEN -NULL ELSE +(NULL) END',
            'CASE 1 WHEN 1 THEN +(NULL) ELSE NULL END',
            'CASE 1 WHEN 1 THEN (NULL) WHEN 2 THEN -NULL END',
            'CASE WHEN FALSE THEN -NULL END',
            'COALESCE(NULL,+(NULL))','COALESCE(NULL,NULL,-NULL)',
            'CASE WHEN TRUE THEN -UNKNOWN ELSE NULL END'
        ] LOOP
            q := fixture.prefix || 'RETURN ' || body || ' AS v';
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END
                AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'signed_choice_result_probe')
                          ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,q;
            BEGIN
                PERFORM FROM gql.request(q) t(v numeric);
                RAISE EXCEPTION 'accepted a signed NULL without a typed result arm in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                    AND detail = 'Status: error: syntax error or access rule violation',q;
            END;
        END LOOP;
        FOR control IN SELECT * FROM (VALUES
            ('COALESCE(1,+(NULL))','numeric','1','EXACT NUMERIC DATA',ARRAY[]::text[]),
            ('CASE WHEN TRUE THEN -NULL ELSE 1e0 END','float8',NULL,'FLOAT NUMERIC DATA',ARRAY[]::text[]),
            ('CASE WHEN TRUE THEN -CAST(NULL AS INTEGER) ELSE NULL END','integer',NULL,'EXACT NUMERIC DATA',ARRAY['GA05']),
            ('CASE WHEN TRUE THEN (NULL) ELSE NULL END','boolean',NULL,'BOOLEAN DATA',ARRAY[]::text[]),
            ('CASE 1 WHEN 1 THEN (NULL) ELSE NULL END','boolean',NULL,'BOOLEAN DATA',ARRAY[]::text[]),
            ('COALESCE(NULL,NULL)','boolean',NULL,'BOOLEAN DATA',ARRAY[]::text[])
        ) AS controls(expression,carrier,value,family,flags) LOOP
            q := fixture.prefix || 'RETURN ' || control.expression || ' AS v';
            expected_flags := CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1']
                                   ELSE ARRAY[]::text[] END ||
                CASE WHEN control.flags=ARRAY[]::text[] THEN ARRAY[]::text[]
                     WHEN control.flags=ARRAY['GA05'] THEN ARRAY['GA05@'||strpos(q,'CAST')]
                     ELSE ARRAY['UNCLASSIFIED_CONTROL_FLAGS'] END;
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position,feature_id) = expected_flags
                AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'signed_choice_result_probe')
                          ORDER BY character_position,feature_id) = expected_flags,q;
            IF fixture.prefix = '' THEN
                ASSERT pg_temp.check_signed_choice_result_type(q,control.family,true),q;
            END IF;
            EXECUTE format('SELECT count(*)=$2 AND min(v::text) IS NOT DISTINCT FROM $3
                FROM gql.request($1) t(v %s)',control.carrier) INTO STRICT agrees
                USING q,fixture.row_count,CASE WHEN fixture.row_count = 0 THEN NULL ELSE control.value END;
            ASSERT agrees,q;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $choice_result_signed_null$;
ROLLBACK;

-- §§19.3, 20.20, 20.21 SR 3 and 21.2 SR 67. The Boolean
-- operators provide no numeric declaration to either comparison operand.
BEGIN;
DO $boolean_signed_null_comparisons$
DECLARE
    fixture record;
    form record;
    operands record;
    observed record;
    detail text;
    q text;
    expected boolean;
    expected_rows integer;
BEGIN
    PERFORM gql.request('CREATE GRAPH boolean_signed_comparison_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH boolean_signed_comparison_probe');
    PERFORM gql.request('INSERT (:Probe)');
    FOR fixture IN SELECT * FROM (VALUES
        ('RETURN %s AS v','projection',1),
        ('MATCH (p:Probe) RETURN %s AS v','projection',1),
        ('MATCH (p:Absent) RETURN %s AS v','projection',0),
        ('MATCH (p:Probe) WHERE %s RETURN TRUE AS v','where',1),
        ('MATCH (p:Absent) WHERE %s RETURN TRUE AS v','where',0),
        ('RETURN CASE WHEN %s THEN TRUE ELSE FALSE END AS v','case',1),
        ('MATCH (p:Probe) RETURN CASE WHEN %s THEN TRUE ELSE FALSE END AS v','case',1),
        ('MATCH (p:Absent) RETURN CASE WHEN %s THEN TRUE ELSE FALSE END AS v','case',0)
    ) AS inputs(template,site,row_count) LOOP
        FOR form IN SELECT * FROM (VALUES
            ('TRUE AND (%s = %s)',NULL::boolean),
            ('FALSE AND (%s <> %s)',false),
            ('TRUE OR (%s < %s)',true),
            ('NOT (%s >= %s)',NULL),
            ('(%s > %s) AND TRUE',NULL),
            ('(%s <= %s) OR TRUE',true)
        ) AS conditions(template,value) LOOP
            FOR operands IN SELECT * FROM (VALUES
                ('(-NULL)','(+NULL)'),('(-NULL)','(NULL)'),('(NULL)','(+NULL)'),
                ('(-UNKNOWN)','(NULL)')
            ) AS bad(l,r) LOOP
                q := format(fixture.template,format(form.template,operands.l,operands.r));
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                             ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END
                    AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'boolean_signed_comparison_probe')
                              ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,q;
                BEGIN
                    PERFORM FROM gql.request(q) t(v boolean);
                    RAISE EXCEPTION 'accepted an untyped signed NULL in a Boolean comparison: %',q;
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                        AND detail = 'Status: error: syntax error or access rule violation',q;
                END;
            END LOOP;
            FOR operands IN SELECT * FROM (VALUES
                ('NULL','NULL'),('(-NULL)','1e0'),('17','(+NULL)'),
                ('(-CAST(NULL AS INTEGER))','(NULL)'),('(NULL)','(+CAST(NULL AS FLOAT))')
            ) AS controls(l,r) LOOP
                q := format(fixture.template,format(form.template,operands.l,operands.r));
                expected := CASE fixture.site WHEN 'projection' THEN form.value ELSE form.value IS TRUE END;
                expected_rows := CASE WHEN fixture.site = 'where' AND form.value IS NOT TRUE
                    THEN 0 ELSE fixture.row_count END;
                SELECT count(*) AS total,count(v) AS material,count(*) FILTER (WHERE v) AS hits
                    INTO STRICT observed FROM gql.request(q) t(v boolean);
                ASSERT observed.total=expected_rows
                    AND observed.material=CASE WHEN expected IS NULL THEN 0 ELSE expected_rows END
                    AND observed.hits=CASE WHEN expected IS TRUE THEN expected_rows ELSE 0 END,q;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $boolean_signed_null_comparisons$;
ROLLBACK;

-- §§20.7 SR 1, 20.21 SR 3 and 21.2 SR 67. A direct scalar choice
-- child keeps its predicate type requirements under arithmetic or a result arm.
BEGIN;
DO $nested_choice_predicate_signed_null$
DECLARE
    fixture record;
    control record;
    body text;
    q text;
    expected_flags text[];
    detail text;
    agrees boolean;
BEGIN
    PERFORM gql.request('CREATE GRAPH nested_choice_sign_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH nested_choice_sign_probe');
    PERFORM gql.request('INSERT (:Probe)');
    FOR fixture IN SELECT * FROM (VALUES
        ('',1),('MATCH (p:Probe) ',1),('MATCH (p:Absent) ',0)
    ) AS inputs(prefix,row_count) LOOP
        FOREACH body IN ARRAY ARRAY[
            '1 + COALESCE(-NULL,1)',
            'COALESCE(+(NULL),1) + 1',
            '1 + (CASE WHEN (-NULL) IS NULL THEN 1 ELSE 2 END)',
            '1 + (CASE WHEN (-NULL)=(+NULL) THEN 1 ELSE 2 END)',
            'CASE WHEN TRUE THEN 1 ELSE COALESCE(-NULL,1) END',
            'COALESCE(1,COALESCE(-NULL,1))',
            '1 + COALESCE(-UNKNOWN,1)'
        ] LOOP
            q := fixture.prefix || 'RETURN ' || body || ' AS v';
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END
                AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'nested_choice_sign_probe')
                          ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,q;
            BEGIN
                PERFORM FROM gql.request(q) t(v numeric);
                RAISE EXCEPTION 'accepted a signed NULL in a nested choice predicate in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                    AND detail = 'Status: error: syntax error or access rule violation',q;
            END;
        END LOOP;
        FOR control IN SELECT * FROM (VALUES
            ('1 + COALESCE(-CAST(NULL AS INTEGER),1)','numeric','2',ARRAY['GA05']),
            ('1 + (CASE WHEN (-CAST(NULL AS INTEGER)) IS NULL THEN 1 ELSE 2 END)','numeric','2',ARRAY['GA05']),
            ('1 + (CASE WHEN (-NULL)=1e0 THEN 1 ELSE 2 END)','numeric','3',ARRAY[]::text[]),
            ('CASE WHEN TRUE THEN 1 ELSE COALESCE(-CAST(NULL AS INTEGER),1) END','numeric','1',ARRAY['GA05']),
            ('COALESCE(1,COALESCE(-CAST(NULL AS INTEGER),1))','numeric','1',ARRAY['GA05']),
            ('1e0 + (CASE WHEN TRUE THEN -NULL ELSE NULL END)','float8',NULL,ARRAY[]::text[])
        ) AS controls(expression,carrier,value,flags) LOOP
            q := fixture.prefix || 'RETURN ' || control.expression || ' AS v';
            expected_flags := CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1']
                                   ELSE ARRAY[]::text[] END ||
                CASE WHEN control.flags=ARRAY[]::text[] THEN ARRAY[]::text[]
                     WHEN control.flags=ARRAY['GA05'] THEN ARRAY['GA05@'||strpos(q,'CAST')]
                     ELSE ARRAY['UNCLASSIFIED_CONTROL_FLAGS'] END;
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position,feature_id) = expected_flags
                AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'nested_choice_sign_probe')
                          ORDER BY character_position,feature_id) = expected_flags,q;
            EXECUTE format('SELECT count(*)=$2 AND min(v::text) IS NOT DISTINCT FROM $3
                FROM gql.request($1) t(v %s)',control.carrier) INTO STRICT agrees
                USING q,fixture.row_count,CASE WHEN fixture.row_count = 0 THEN NULL ELSE control.value END;
            ASSERT agrees,q;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $nested_choice_predicate_signed_null$;
ROLLBACK;

-- §20.7 SR 1 b) and SR 5. A typed equality operand does not give
-- the separate NULLIF result occurrence a numeric declaration.
BEGIN;
CREATE FUNCTION pg_temp.check_nullif_result_site(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_null_site' LANGUAGE C STRICT;
DO $nullif_result_signed_null$
DECLARE
    fixture record;
    pair record;
    expression text;
    detail text;
    q text;
    agrees boolean;
BEGIN
    PERFORM gql.request('CREATE GRAPH nullif_result_null_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH nullif_result_null_probe');
    PERFORM gql.request('INSERT (:Probe)');
    FOR fixture IN SELECT * FROM (VALUES
        ('',1),('MATCH (p:Probe) ',1),('MATCH (p:Absent) ',0)
    ) AS inputs(prefix,row_count) LOOP
        FOR pair IN SELECT * FROM (VALUES
            ('NULLIF(-NULL,1)','CASE WHEN (-NULL)=1 THEN NULL ELSE -NULL END'),
            ('NULLIF(+(NULL),1e0)','CASE WHEN (+(NULL))=1e0 THEN NULL ELSE +(NULL) END')
        ) AS cases(abbreviation,expanded) LOOP
            FOREACH expression IN ARRAY ARRAY[pair.abbreviation,pair.expanded] LOOP
                q := fixture.prefix || 'RETURN ' || expression || ' AS v';
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                             ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END
                    AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'nullif_result_null_probe')
                              ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,q;
                BEGIN
                    PERFORM FROM gql.request(q) t(v numeric);
                    RAISE EXCEPTION 'accepted a contextless signed NULLIF result in %',q;
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                        AND detail = 'Status: error: syntax error or access rule violation',q;
                END;
            END LOOP;
        END LOOP;
        FOR pair IN SELECT * FROM (VALUES
            ('NULLIF(-CAST(NULL AS INTEGER),1)',
             'CASE WHEN (-CAST(NULL AS INTEGER))=1 THEN NULL ELSE -CAST(NULL AS INTEGER) END',
             'integer','EXACT NUMERIC DATA',NULL),
            ('NULLIF(1,+CAST(NULL AS INTEGER))',
             'CASE WHEN 1=(+CAST(NULL AS INTEGER)) THEN NULL ELSE 1 END',
             'numeric','EXACT NUMERIC DATA','1'),
            ('NULLIF(NULL,NULL)','CASE WHEN (NULL)=(NULL) THEN NULL ELSE (NULL) END',
             'boolean','BOOLEAN DATA',NULL)
        ) AS controls(abbreviation,expanded,carrier,base,value) LOOP
            FOREACH expression IN ARRAY ARRAY[pair.abbreviation,pair.expanded] LOOP
                q := fixture.prefix || 'RETURN ' || expression || ' AS v';
                EXECUTE format('SELECT count(*)=$2 AND min(v::text) IS NOT DISTINCT FROM $3
                    FROM gql.request($1) t(v %s)',pair.carrier)
                    INTO STRICT agrees USING q,fixture.row_count,
                        CASE WHEN fixture.row_count=0 THEN NULL ELSE pair.value END;
                ASSERT agrees,q;
                IF fixture.prefix = '' THEN
                    ASSERT pg_temp.check_nullif_result_site(q,pair.base,true),q;
                END IF;
            END LOOP;
        END LOOP;
        q := fixture.prefix || 'RETURN COALESCE(NULLIF(-(NULL+1),1),2) AS v';
        ASSERT (SELECT count(*)=fixture.row_count AND coalesce(bool_and(v=2),TRUE)
            FROM gql.request(q) t(v numeric)),q;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $nullif_result_signed_null$;
ROLLBACK;

-- §§20.9 SR 6–8, 20.21 SR 3 and 21.2 SR 67. The projected
-- set function takes its argument's declaration before evaluating rows.
BEGIN;
CREATE FUNCTION pg_temp.check_direct_aggregate_numeric(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_aggregate_site' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.check_direct_aggregate_base(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_null_site' LANGUAGE C STRICT;
DO $aggregate_signed_null_argument$
DECLARE
    fixture record;
    aggr record;
    control record;
    arg text;
    q text;
    expected_flags text[];
    detail text;
    agrees boolean;
BEGIN
    PERFORM gql.request('CREATE GRAPH signed_aggregate_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH signed_aggregate_probe');
    PERFORM gql.request('INSERT (:Probe)');
    FOR fixture IN SELECT * FROM (VALUES
        ('',1),('MATCH (p:Probe) ',1),('MATCH (p:Absent) ',0)
    ) AS inputs(prefix,row_count) LOOP
        FOR aggr IN SELECT * FROM (VALUES
            ('COUNT','bigint','bigint','INT64','bigint','INT64','INT64'),
            ('MIN','boolean','integer','INT32','numeric','DECIMAL(131072,0)','BOOLEAN DATA'),
            ('MAX','boolean','integer','INT32','numeric','DECIMAL(131072,0)','BOOLEAN DATA'),
            ('SUM',NULL,'bigint','INT64','numeric','DECIMAL(131072,0)',NULL),
            ('AVG',NULL,'numeric','DECIMAL(131091,19)','numeric','DECIMAL(131091,19)',NULL)
        ) AS aggregates(name,bare_carrier,typed_carrier,typed_decl,dyadic_carrier,dyadic_decl,bare_decl) LOOP
            FOREACH arg IN ARRAY ARRAY['-NULL','+(NULL)','-NULLIF(NULL,NULL)','-UNKNOWN'] LOOP
                q := fixture.prefix || format('RETURN %s(%s) AS v',aggr.name,arg);
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                             ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END
                    AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'signed_aggregate_probe')
                              ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,q;
                BEGIN
                    EXECUTE format('SELECT v FROM gql.request($1) t(v %s)',aggr.dyadic_carrier) USING q;
                    RAISE EXCEPTION 'accepted a nonnumeric signed aggregate argument in %',q;
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                        AND detail = 'Status: error: syntax error or access rule violation',q;
                END;
            END LOOP;
            FOR control IN SELECT * FROM (VALUES
                ('NULL',aggr.bare_carrier,aggr.bare_decl,ARRAY[]::text[]),
                ('-CAST(NULL AS INTEGER)',aggr.typed_carrier,aggr.typed_decl,ARRAY['GA05']),
                ('1 + (-NULL)',aggr.dyadic_carrier,aggr.dyadic_decl,ARRAY[]::text[])
            ) AS controls(operand,carrier,declared,flags) LOOP
                q := fixture.prefix || format('RETURN %s(%s) AS v',aggr.name,control.operand);
                expected_flags := CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1']
                                       ELSE ARRAY[]::text[] END ||
                    CASE WHEN control.flags=ARRAY[]::text[] THEN ARRAY[]::text[]
                         WHEN control.flags=ARRAY['GA05'] THEN ARRAY['GA05@'||strpos(q,'CAST')]
                         ELSE ARRAY['UNCLASSIFIED_CONTROL_FLAGS'] END;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                             ORDER BY character_position,feature_id) = expected_flags
                    AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'signed_aggregate_probe')
                              ORDER BY character_position,feature_id) = expected_flags,q;
                IF control.carrier IS NULL THEN
                    BEGIN
                        PERFORM FROM gql.request(q) t(v numeric);
                        RAISE EXCEPTION 'accepted an untyped NULL in %',q;
                    EXCEPTION WHEN SQLSTATE '42000' THEN
                        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                        ASSERT detail = 'Status: error: syntax error or access rule violation',q;
                    END;
                    CONTINUE;
                END IF;
                IF fixture.prefix = '' THEN
                    IF control.declared = 'BOOLEAN DATA' THEN
                        ASSERT pg_temp.check_direct_aggregate_base(q,control.declared,true),q;
                    ELSE
                        ASSERT pg_temp.check_direct_aggregate_numeric(q,control.declared,aggr.name <> 'COUNT'),q;
                    END IF;
                END IF;
                EXECUTE format('SELECT count(*)=$2 AND min(v::text) IS NOT DISTINCT FROM $3
                    FROM gql.request($1) t(v %s)',control.carrier) INTO STRICT agrees
                    USING q,fixture.row_count,CASE WHEN fixture.row_count > 0 AND aggr.name = 'COUNT' THEN '0' END;
                ASSERT agrees,q;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $aggregate_signed_null_argument$;
ROLLBACK;

-- §§20.7 SR 1, 20.21 SR 3 and 21.2 SR 67. The set function's
-- argument type does not supply a type inside a choice predicate.
BEGIN;
DO $aggregate_choice_predicate$
DECLARE
    fixture record;
    aggr record;
    control record;
    arg text;
    q text;
    expected_flags text[];
    detail text;
    agrees boolean;
BEGIN
    PERFORM gql.request('CREATE GRAPH aggregate_choice_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH aggregate_choice_probe');
    PERFORM gql.request('INSERT (:Probe)');
    FOR fixture IN SELECT * FROM (VALUES
        ('',1),('MATCH (p:Probe) ',1),('MATCH (p:Absent) ',0)
    ) AS inputs(prefix,row_count) LOOP
        FOR aggr IN SELECT * FROM (VALUES
            ('COUNT','bigint'),('MIN','numeric'),('MAX','numeric'),('SUM','numeric'),('AVG','numeric')
        ) AS aggregates(name,carrier) LOOP
            FOREACH arg IN ARRAY ARRAY[
                'COALESCE(-NULL,1)',
                'CASE WHEN (-NULL) IS NOT NULL THEN -NULL ELSE 1 END',
                'COALESCE(1,+(NULL),2)',
                'CASE WHEN TRUE THEN 1 WHEN (+(NULL)) IS NOT NULL THEN 2 ELSE 3 END',
                'CASE WHEN (-NULL) IS NULL THEN 1 ELSE 2 END',
                'CASE WHEN (-NULL)>=(+NULL) THEN 1 ELSE 2 END',
                'NULLIF(-NULL,NULL)',
                'CASE WHEN (-NULL)=(NULL) THEN NULL ELSE -NULL END',
                'COALESCE(-UNKNOWN,1)'
            ] LOOP
                q := fixture.prefix || format('RETURN %s(%s) AS v',aggr.name,arg);
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                             ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END
                    AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'aggregate_choice_probe')
                              ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,q;
                BEGIN
                    EXECUTE format('SELECT v FROM gql.request($1) t(v %s)',aggr.carrier) USING q;
                    RAISE EXCEPTION 'accepted a contextless signed NULL in an aggregate choice predicate in %',q;
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                        AND detail = 'Status: error: syntax error or access rule violation',q;
                END;
            END LOOP;
            FOR control IN SELECT * FROM (VALUES
                ('COALESCE(-CAST(NULL AS INTEGER),1)',ARRAY['GA05']),
                ('CASE WHEN (-CAST(NULL AS INTEGER)) IS NULL THEN 1 ELSE 2 END',ARRAY['GA05']),
                ('NULLIF(1,+CAST(NULL AS INTEGER))',ARRAY['GA05']),
                ('CASE WHEN (NULL)=(NULL) THEN 0 ELSE 1 END',ARRAY[]::text[]),
                ('COALESCE(1,-NULL)',ARRAY[]::text[])
            ) AS controls(operand,flags) LOOP
                q := fixture.prefix || format('RETURN %s(%s) AS v',aggr.name,control.operand);
                expected_flags := CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1']
                                       ELSE ARRAY[]::text[] END ||
                    CASE WHEN control.flags=ARRAY[]::text[] THEN ARRAY[]::text[]
                         WHEN control.flags=ARRAY['GA05'] THEN ARRAY['GA05@'||strpos(q,'CAST')]
                         ELSE ARRAY['UNCLASSIFIED_CONTROL_FLAGS'] END;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                             ORDER BY character_position,feature_id) = expected_flags
                    AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'aggregate_choice_probe')
                              ORDER BY character_position,feature_id) = expected_flags,q;
                EXECUTE format('SELECT count(*)=$2 AND min(v)::numeric IS NOT DISTINCT FROM $3
                    FROM gql.request($1) t(v %s)',aggr.carrier)
                    INTO STRICT agrees USING q,fixture.row_count,
                        CASE WHEN fixture.row_count > 0 THEN 1::numeric END;
                ASSERT agrees,q;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $aggregate_choice_predicate$;
ROLLBACK;

-- §§20.7 SR 1 and SR 5, 20.21 SR 3 and 21.2 SR 67. An ordinary
-- set function takes the choice result declaration before evaluating rows.
BEGIN;
CREATE FUNCTION pg_temp.check_aggregate_choice_heading(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_null_site' LANGUAGE C STRICT;
DO $aggregate_choice_result_null$
DECLARE
    fixture record;
    aggr record;
    control record;
    arg text;
    q text;
    expected_flags text[];
    detail text;
    agrees boolean;
BEGIN
    PERFORM gql.request('CREATE GRAPH aggregate_choice_result_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH aggregate_choice_result_probe');
    PERFORM gql.request('INSERT (:Probe)');
    FOR fixture IN SELECT * FROM (VALUES
        ('',1),('MATCH (p:Probe) ',1),('MATCH (p:Absent) ',0)
    ) AS inputs(prefix,row_count) LOOP
        FOR aggr IN SELECT * FROM (VALUES
            ('COUNT','bigint','bigint'),('MIN','numeric','boolean'),('MAX','numeric','boolean'),
            ('SUM','numeric',NULL),('AVG','numeric',NULL)
        ) AS aggregates(name,carrier,bare_carrier) LOOP
            FOREACH arg IN ARRAY ARRAY[
                'CASE WHEN TRUE THEN -NULL ELSE NULL END',
                'CASE TRUE WHEN TRUE THEN +(NULL) ELSE NULL END',
                'CASE WHEN TRUE THEN (NULL) WHEN TRUE THEN -NULL END',
                'COALESCE(NULL,+(NULL))','COALESCE(NULL,NULL,-NULL)',
                'NULLIF(-NULL,1)','NULLIF(+(NULL),1e0)',
                'CASE WHEN (-NULL)=1 THEN NULL ELSE -NULL END',
                'CASE WHEN TRUE THEN -UNKNOWN ELSE NULL END'
            ] LOOP
                q := fixture.prefix || format('RETURN %s(%s) AS v',aggr.name,arg);
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                             ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END
                    AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'aggregate_choice_result_probe')
                              ORDER BY character_position,feature_id) = CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,q;
                BEGIN
                    EXECUTE format('SELECT v FROM gql.request($1) t(v %s)',aggr.carrier) USING q;
                    RAISE EXCEPTION 'accepted an untyped signed aggregate choice result in %',q;
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT SQLERRM = 'GQL arithmetic requires numeric operands'
                        AND detail = 'Status: error: syntax error or access rule violation',q;
                END;
            END LOOP;
            FOR control IN SELECT * FROM (VALUES
                ('CASE WHEN TRUE THEN -NULL ELSE 1 END',aggr.carrier,'EXACT NUMERIC DATA',NULL,ARRAY[]::text[]),
                ('CASE WHEN TRUE THEN -CAST(NULL AS INTEGER) ELSE NULL END',aggr.carrier,'EXACT NUMERIC DATA',NULL,ARRAY['GA05']),
                ('COALESCE(NULL,NULL)',aggr.bare_carrier,'BOOLEAN DATA',NULL,ARRAY[]::text[]),
                ('COALESCE(1,+(NULL))',aggr.carrier,'EXACT NUMERIC DATA','1',ARRAY[]::text[]),
                ('NULLIF(1,+CAST(NULL AS INTEGER))',aggr.carrier,'EXACT NUMERIC DATA','1',ARRAY['GA05']),
                ('COALESCE(NULLIF(-(NULL+1),1),2)',aggr.carrier,'EXACT NUMERIC DATA','2',ARRAY[]::text[])
            ) AS controls(operand,carrier,base,result,flags) LOOP
                q := fixture.prefix || format('RETURN %s(%s) AS v',aggr.name,control.operand);
                expected_flags := CASE WHEN left(q,6)='MATCH ' THEN ARRAY['GA04@1']
                                       ELSE ARRAY[]::text[] END ||
                    CASE WHEN control.flags=ARRAY[]::text[] THEN ARRAY[]::text[]
                         WHEN control.flags=ARRAY['GA05'] THEN ARRAY['GA05@'||strpos(q,'CAST')]
                         ELSE ARRAY['UNCLASSIFIED_CONTROL_FLAGS'] END;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                             ORDER BY character_position,feature_id) = expected_flags
                    AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'aggregate_choice_result_probe')
                              ORDER BY character_position,feature_id) = expected_flags,q;
                IF control.carrier IS NULL THEN
                    BEGIN
                        PERFORM FROM gql.request(q) t(v numeric);
                        RAISE EXCEPTION 'accepted an untyped aggregate choice result in %',q;
                    EXCEPTION WHEN SQLSTATE '42000' THEN
                        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                        ASSERT detail = 'Status: error: syntax error or access rule violation',q;
                    END;
                    CONTINUE;
                END IF;
                IF fixture.prefix='' THEN
                    ASSERT pg_temp.check_aggregate_choice_heading(q,
                        CASE WHEN aggr.name='COUNT' THEN 'EXACT NUMERIC DATA' ELSE control.base END,
                        aggr.name<>'COUNT'),q;
                END IF;
                EXECUTE format('SELECT count(*)=$2 AND min(v::text)::numeric IS NOT DISTINCT FROM $3
                    FROM gql.request($1) t(v %s)',control.carrier) INTO STRICT agrees
                    USING q,fixture.row_count,CASE
                        WHEN fixture.row_count=0 THEN NULL
                        WHEN aggr.name='COUNT' THEN (control.result IS NOT NULL)::integer::numeric
                        ELSE control.result::numeric END;
                ASSERT agrees,q;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $aggregate_choice_result_null$;
ROLLBACK;

-- §§19.5 and 19.7. Test predicate suffixes in projections, abbreviated
-- simple CASE operands and WHERE including three-valued negation.
DO $predicates$
DECLARE
    item record;
    q text;
    form text;
    expected boolean;
    r record;
    a gql.graphid;
BEGIN
    PERFORM gql.request('CREATE GRAPH predicate_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH predicate_probe');
    INSERT INTO predicate_probe._ids(kind) VALUES ('n') RETURNING id INTO a;
    INSERT INTO predicate_probe.nodes(id, labels, properties) VALUES (a, ARRAY['L'],
        gql.pack_property_map(ARRAY['s','z','b','i'], ARRAY[
            gql.pack_property_scalar(decode('650065cc81', 'hex')), NULL,
            gql.pack_property_scalar(FALSE), gql.pack_property_scalar(0)]));
    COMMIT;
    FOR item IN SELECT * FROM (VALUES
        ('NULL',true), ('UNKNOWN',true), ('NULLIF(1,1)',true),
        ('p.z',true), ('p.absent',true), ('q',true), ('e',true),
        ('FALSE',false), ('0',false), ($q$''$q$,false),
        ('p.s',false), ('p.b',false), ('p.i',false), ('p',false)
    ) AS cases(operand, missing) LOOP
        q := format('MATCH (p:L) OPTIONAL MATCH (p)-[e:Missing]->(q)
            RETURN %1$s IS NULL AS pos, %1$s IS NOT NULL AS neg,
            CASE %1$s WHEN IS NULL THEN 0 WHEN IS NOT NULL THEN 1 ELSE 2 END AS choice',
            item.operand);
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)), q;
        SELECT * INTO STRICT r FROM gql.request(q) AS t(pos boolean, neg boolean, choice numeric);
        ASSERT r.pos = item.missing AND r.neg <> item.missing AND r.choice = r.neg::integer, q;
    END LOOP;
    ASSERT (SELECT ok FROM gql.request(
        'MATCH (p:L) WHERE p.z IS NULL AND p.b IS NOT NULL AND p.i IS NOT NULL RETURN TRUE AS ok'
        ) AS t(ok boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'MATCH (p:L) WHERE p.z IS NOT NULL OR p.b IS NULL RETURN TRUE AS ok') AS t(ok boolean));
    FOR item IN SELECT * FROM (VALUES
        ('NULL',NULL,NULL,NULL,NULL), ('p.z',NULL,NULL,NULL,NULL), ('p.absent',NULL,NULL,NULL,NULL),
        ($q$''$q$,true,true,true,true), ($q$'\u0000'$q$,true,true,true,true),
        ($q$'\u00e9'$q$,true,false,true,false), ($q$'e\u0301'$q$,false,true,false,true),
        ('p.s',false,true,false,true), ($q$'\u2460'$q$,true,true,false,false),
        ($q$'\u2460\u0000e\u0301'$q$,false,true,false,false)
    ) AS cases(operand, c, d, kc, kd) LOOP
        FOREACH form IN ARRAY ARRAY['','NFC ','NFD ','NFKC ','NFKD '] LOOP
            expected := CASE form WHEN 'NFD ' THEN item.d WHEN 'NFKD ' THEN item.kd
                                  WHEN 'NFKC ' THEN item.kc ELSE item.c END;
            q := format('MATCH (p:L) RETURN %1$s IS %2$sNORMALIZED AS pos,
                %1$s IS NOT %2$sNORMALIZED AS neg, NOT (%1$s IS %2$sNORMALIZED) AS inv,
                CASE %1$s WHEN IS %2$sNORMALIZED THEN 1 WHEN IS NOT %2$sNORMALIZED THEN 0
                           ELSE 2 END AS choice', item.operand, form);
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'], q;
            SELECT * INTO STRICT r FROM gql.request(q) AS t(pos boolean, neg boolean, inv boolean, choice numeric);
            ASSERT r.pos IS NOT DISTINCT FROM expected AND r.neg IS NOT DISTINCT FROM (NOT expected)
               AND r.neg IS NOT DISTINCT FROM r.inv AND r.choice = COALESCE(expected::integer, 2), q;
        END LOOP;
    END LOOP;
    ASSERT (SELECT ok FROM gql.request(
        'MATCH (p:L) WHERE p.s IS NOT NORMALIZED AND p.s IS NFD NORMALIZED RETURN TRUE AS ok'
        ) AS t(ok boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'MATCH (p:L) WHERE p.z IS NOT NORMALIZED RETURN TRUE AS ok') AS t(ok boolean));
    ASSERT (SELECT ok FROM gql.request(
        'MATCH (p:L) WHERE CASE p.i WHEN IS NOT NULL THEN TRUE WHEN IS NORMALIZED THEN FALSE END
        RETURN TRUE AS ok') AS t(ok boolean));
    BEGIN
        PERFORM FROM gql.request('MATCH (p:L) RETURN p.i IS NORMALIZED AS v') AS t(v boolean);
        RAISE EXCEPTION 'numeric property accepted as a string';
    EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
    END;
    ROLLBACK;
    ASSERT (SELECT ok FROM gql.request('RETURN (-1) IS NOT NULL AND (FALSE AND UNKNOWN) IS NOT NULL
        AND (TRUE AND UNKNOWN) IS NULL AND (TRUE AND UNKNOWN) IS NOT NULL IS FALSE AS ok') AS t(ok boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN (-1) IS NOT NULL AS ok'));
    ASSERT (SELECT array_agg(feature_id) = ARRAY['PGGQL_NULL_TEST_EXPRESSION']
        FROM gql.flag('RETURN -1 IS NOT NULL AS ok'));
    ASSERT (SELECT ok FROM gql.request('RETURN ((1 = 1) IS NOT NULL) AND (NULL IS NOT NULL) IS FALSE AS ok')
        AS t(ok boolean));
    ASSERT (SELECT ok FROM gql.request('RETURN CASE WHEN NULL IS NOT NORMALIZED THEN FALSE ELSE TRUE END AS ok')
        AS t(ok boolean));
    ASSERT (SELECT ok FROM gql.request('MATCH (p:L) RETURN (p.s IS NOT NORMALIZED) IS TRUE
        AND (p.absent IS NOT NORMALIZED) IS UNKNOWN AND (p.absent IS NORMALIZED) IS UNKNOWN AS ok')
        AS t(ok boolean));
    -- Exercise the bytecode evaluator with a long Boolean chain.
    ASSERT (SELECT ok FROM gql.request(
        'MATCH (p:L) RETURN (' || repeat('p.z IS NULL AND p.b IS NOT NULL AND p.s IS NFD NORMALIZED AND p.s IS NOT NFC NORMALIZED AND ',256) ||
        '(p.absent IS NOT NFKD NORMALIZED) IS UNKNOWN) AS ok') AS t(ok boolean));
    FOREACH q IN ARRAY ARRAY['RETURN 1 IS NORMALIZED AS v', 'RETURN 1 IS NOT NFC NORMALIZED AS v',
                             'RETURN TRUE IS NOT NFD NORMALIZED AS v', 'RETURN NULL IS NFKX NORMALIZED AS v',
                             'RETURN NULL IS NFC AS v', 'RETURN TRUE IS NOT NOT NULL AS v'] LOOP
        BEGIN
            PERFORM FROM gql.request(q) AS t(v boolean);
            RAISE EXCEPTION 'invalid predicate accepted: %', q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    PERFORM gql.request('DROP GRAPH predicate_probe');
    PERFORM gql.request('SESSION CLOSE');
END $predicates$;

-- §4.6.4 and §8.3-4. The SQL host controls the encompassing transaction.
BEGIN;
SELECT gql.request('CREATE GRAPH /host_tx ANY');
COMMIT;
-- §4.7.7. Creating and projecting a binding table is a read, even
-- when a table value is retained in the session. Assigning to the
-- catalog or graph must instead respect the host's read-only mode.
-- Run the DO outside an explicit block so each failed modification
-- can roll back while retaining the same isolation and access mode.
SET SESSION CHARACTERISTICS AS TRANSACTION ISOLATION LEVEL SERIALIZABLE READ ONLY;
DO $transient_table$
DECLARE
    stmt text;
    detail text;
BEGIN
    PERFORM gql.request('SESSION SET GRAPH host_tx');
    ASSERT (SELECT ok FROM gql.request('RETURN TRUE AS a NEXT RETURN a AS ok') AS t(ok boolean));
    ASSERT (SELECT NOT hit FROM gql.request('RETURN EXISTS { MATCH (:Missing) } AS hit') AS t(hit boolean));
    ASSERT (SELECT a = '[{"v":1}]'::jsonb FROM gql.request(
        'RETURN TABLE { RETURN 1 AS v } AS a') AS t(a jsonb));
    PERFORM gql.request('SESSION SET TABLE $saved = { RETURN 1 AS v }');
    ASSERT (SELECT a = '[{"v":1}]'::jsonb FROM gql.request('RETURN TABLE $saved AS a') AS t(a jsonb));
    FOR stmt IN VALUES
        ('CREATE GRAPH /host_read_only ANY'),
        ('DROP GRAPH host_tx'),
        ('INSERT (:Forbidden)'),
        ('MATCH (n:Missing) SET n.k=1')
    LOOP
        ASSERT current_setting('transaction_read_only')='on' AND
            current_setting('transaction_isolation')='serializable';
        BEGIN
            PERFORM gql.request(stmt);
            RAISE EXCEPTION 'modification accepted in a read-only transaction: %',stmt;
        EXCEPTION WHEN SQLSTATE '25G03' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: invalid transaction state - read-only GQL-transaction',stmt;
        END;
        ASSERT NOT EXISTS (SELECT FROM host_tx.nodes) AND to_regnamespace('host_read_only') IS NULL;
        ROLLBACK AND CHAIN;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM host_tx.nodes) AND to_regnamespace('host_read_only') IS NULL;
    ASSERT (SELECT a = '[{"v":1}]'::jsonb FROM gql.request('RETURN TABLE $saved AS a') AS t(a jsonb));
    PERFORM gql.request('SESSION CLOSE');
    ROLLBACK;
END $transient_table$;
RESET default_transaction_read_only;
RESET default_transaction_isolation;
BEGIN;
DO $host_commit$
BEGIN
    ASSERT (SELECT count(*) = 1 FROM gql.graphs WHERE graph_name = 'host_tx');
    PERFORM gql.request('DROP GRAPH ./host_tx CREATE GRAPH /host_tx_tmp ANY');
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'host_tx');
    ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'host_tx_tmp');
END $host_commit$;
ROLLBACK;
DO $host_rollback$
BEGIN
    ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'host_tx');
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'host_tx_tmp');
    PERFORM gql.request('DROP GRAPH CURRENT_SCHEMA/host_tx');
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'host_tx');
END $host_rollback$;

-- §§6, 9.1-2. Single-statement blocks have one initial empty record.
DO $query_blocks$
DECLARE
    stmt text;
    detail text;
BEGIN
    FOR stmt IN VALUES ('RETURN 8 AS v'), ('{ RETURN 8 AS v }'),
        ('{ { RETURN 8 AS v } }')
    LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(stmt)), stmt;
        ASSERT (SELECT count(*) = 1 AND min(v) = 8 FROM gql.request(stmt) AS q(v numeric)), stmt;
    END LOOP;
    -- IW014. There is no homograph filter. Latin a and Cyrillic а stay
    -- distinct, and reusing an identifier never conflicts with itself.
    ASSERT (SELECT x = 1 AND y = 2 FROM gql.request('RETURN 1 AS a, 2 AS а ORDER BY a, а')
        AS q(x numeric, y numeric));
    FOR stmt IN VALUES
        ('CREATE GRAPH block_failed ANY NEXT RETURN 1 AS v'),
        ('RETURN 1 AS v NEXT CREATE GRAPH block_failed ANY')
    LOOP
        BEGIN
            PERFORM FROM gql.request(stmt) AS q(v numeric);
            RAISE EXCEPTION 'accepted a mixed catalog statement block in %', stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: syntax error or access rule violation', stmt;
            ASSERT SQLERRM = 'a GQL catalog-modifying statement must be the only statement in its block';
            ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'block_failed');
        END;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $query_blocks$;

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
-- With RLS active, changing the native count setting must not expose
-- intermediate results, even on fallback to an ordinary join.
\set VERBOSITY sqlstate
SET client_min_messages = notice;
DO $match_native_completion$
DECLARE
    optimization text;
BEGIN
    FOREACH optimization IN ARRAY ARRAY['on','off'] LOOP
        PERFORM set_config('pg_gql.enable_fixed_leaf_count',optimization,true);
        ASSERT (SELECT v = 1 FROM gql.request(
            'USE stars MATCH (x)-[:A]->(:One),(x)-[:B]->(:Two),(x)-[:C]->(:Three)
                RETURN COUNT(*) AS v GROUP BY ()') AS t(v bigint));
    END LOOP;
END $match_native_completion$;
SET client_min_messages = error;
\set VERBOSITY default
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
        ROLLBACK;
    END LOOP;
    FOREACH expr IN ARRAY ARRAY['123.456 AS DECIMAL(3,1)', '1.01 AS DECIMAL(3,1)',
        '100 AS DECIMAL(3,1)', '-100 AS DECIMAL(3,1)', '1.5 AS UINT64',
        '18446744073709551616 AS UINT64', '-1 AS UINT128'] LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN CAST(' || expr || ') AS x') AS t(x numeric);
            RAISE EXCEPTION 'accepted %', expr;
        EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    FOREACH expr IN ARRAY ARRAY['TRUE AS CHAR(3)', 'FALSE AS STRING(2,4)'] LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN CAST(' || expr || ') AS x') AS t(x text);
            RAISE EXCEPTION 'accepted %', expr;
        EXCEPTION WHEN string_data_right_truncation THEN NULL;
        END;
        ROLLBACK;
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
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request('RETURN CAST(3.5 AS FLOAT(10, 11)) AS x') AS t(x float8);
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
DO $request_parameters$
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
END $request_parameters$;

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
