-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;

-- Plain named root MATCH controls require the heading extension
-- independently of operand diagnostics. They are not minimum-profile
-- witnesses; RETURN-only and excluded scopes keep their own flag sets.
-- Runtime assignment decides on NULL before consulting compatibility.
DO $assignment_nullability$
DECLARE
    args record;
    expected text;
    assigned integer;
BEGIN
    FOR args IN
        SELECT v.input, m.compatible, r.required
        FROM (VALUES (NULL::integer), (-17)) v(input)
        CROSS JOIN (VALUES (NULL::boolean), (false), (true)) m(compatible)
        CROSS JOIN (VALUES (NULL::boolean), (false), (true)) r(required)
    LOOP
        expected := CASE
            WHEN args.input IS NULL AND args.required IS TRUE THEN '22004'
            WHEN args.input IS NULL THEN NULL
            WHEN args.compatible IS NULL THEN '22G03'
            WHEN args.compatible IS FALSE THEN '22G0W'
        END;
        BEGIN
            assigned := gql._check_assignment(args.input, args.compatible, args.required);
            ASSERT expected IS NULL, format('expected %s for %s', expected, args);
            ASSERT assigned IS NOT DISTINCT FROM args.input, format('changed input in %s', args);
        EXCEPTION WHEN SQLSTATE '22004' OR SQLSTATE '22G03' OR SQLSTATE '22G0W' THEN
            ASSERT SQLSTATE IS NOT DISTINCT FROM expected, format('got %s for %s', SQLSTATE, args);
        END;
    END LOOP;
END $assignment_nullability$;

-- The leaf executor preserves a permitted NULL and reports material
-- conversion failures independently of the planner's NULL status.
DO $assignment_leaf$
DECLARE
    args record;
    assigned record;
    exact_value numeric;
    signed_byte_candidate constant integer[] := ARRAY[2,1,0,8];
BEGIN
    FOR args IN SELECT * FROM (VALUES
        (NULL::gql.property_scalar, 0, NULL::text, NULL::numeric),
        (NULL::gql.property_scalar, 1, '22004', NULL::numeric),
        (gql.pack_property_scalar(128), 0, '22003', NULL::numeric),
        (gql.pack_property_scalar('a'::bytea), 0, '22G03', NULL::numeric),
        (gql.pack_property_scalar(127), 0, NULL::text, 127::numeric)
    ) AS cases(input, status, expected_state, expected_value)
    LOOP
        BEGIN
            SELECT * INTO STRICT assigned
            FROM gql._assign_tree(ARRAY[args.input],
                                  ARRAY[1,-1,0,17,args.status] || signed_byte_candidate);
            ASSERT args.expected_state IS NULL, format('expected %s from assignment leaf', args.expected_state);
            ASSERT assigned.tags = ARRAY[17];
            IF args.expected_value IS NULL THEN
                ASSERT assigned.frames IS NOT DISTINCT FROM ARRAY[NULL::gql.property_scalar];
            ELSE
                SELECT exact INTO STRICT exact_value FROM gql.unpack_numeric_scalar(assigned.frames[1]);
                ASSERT exact_value IS NOT DISTINCT FROM args.expected_value;
            END IF;
        EXCEPTION WHEN SQLSTATE '22004' OR SQLSTATE '22003' OR SQLSTATE '22G03' THEN
            ASSERT SQLSTATE IS NOT DISTINCT FROM args.expected_state;
        END;
    END LOOP;
END $assignment_leaf$;

-- Validate every scalar candidate before converting, even after a match.
DO $assignment_candidate_words$
DECLARE
    input constant gql.property_scalar := gql.pack_property_scalar(true);
    valid_bool constant integer[] := ARRAY[1,0,0,0];
    invalid_bool constant integer[] := ARRAY[1,-1,0,0];
    assigned record;
BEGIN
    ASSERT gql._assign_scalar(input, ARRAY[16,0,0,0] || valid_bool) IS NOT DISTINCT FROM input;
    BEGIN
        PERFORM gql._assign_scalar(input, valid_bool || invalid_bool);
        RAISE EXCEPTION 'accepted an invalid candidate after a matching candidate';
    EXCEPTION WHEN SQLSTATE '22023' THEN
        ASSERT SQLERRM = 'invalid GQL assignment component';
    END;
    BEGIN
        PERFORM gql._assign_components(ARRAY[input], ARRAY[1,0,2] || valid_bool || invalid_bool);
        RAISE EXCEPTION 'accepted an invalid candidate at a flat constructor leaf';
    EXCEPTION WHEN SQLSTATE '22023' THEN
        ASSERT SQLERRM = 'invalid GQL assignment component';
    END;
    BEGIN
        PERFORM gql._assign_tree(ARRAY[input], ARRAY[1,-1,0,7,0] || invalid_bool);
        RAISE EXCEPTION 'accepted an invalid candidate at an active tree leaf';
    EXCEPTION WHEN SQLSTATE '22023' THEN
        ASSERT SQLERRM = 'invalid GQL assignment component';
    END;
    SELECT * INTO STRICT assigned FROM gql._assign_tree(
        ARRAY[NULL::gql.property_scalar], ARRAY[1,-1,0,7,0] || invalid_bool);
    ASSERT assigned.tags = ARRAY[7] AND assigned.frames[1] IS NULL;
END $assignment_candidate_words$;

-- Keep the first successful conversion and read the next complete
-- candidate when a value exceeds the earlier destination's range.
DO $assignment_candidate_order$
DECLARE
    input constant gql.property_scalar := gql.pack_property_scalar(128);
    signed_byte constant integer[] := ARRAY[2,1,0,8];
    floating constant integer[] := ARRAY[8,0,0,0];
    exact_decimal constant integer[] := ARRAY[4,0,0,0];
    as_float bytea;
    as_decimal bytea;
BEGIN
    as_float := gql.property_scalar_send(gql._assign_scalar(input, floating));
    as_decimal := gql.property_scalar_send(gql._assign_scalar(input, exact_decimal));
    ASSERT as_float IS DISTINCT FROM as_decimal;
    ASSERT gql.property_scalar_send(gql._assign_scalar(input, floating || exact_decimal))
           IS NOT DISTINCT FROM as_float;
    ASSERT gql.property_scalar_send(gql._assign_scalar(input, exact_decimal || floating))
           IS NOT DISTINCT FROM as_decimal;
    ASSERT gql.property_scalar_send(gql._assign_scalar(input, signed_byte || exact_decimal))
           IS NOT DISTINCT FROM as_decimal;
END $assignment_candidate_order$;

-- Malformed assignment programs are rejected at their first incomplete
-- or invalid node, including nodes in an unused alternative.
DO $assignment_cursor$
DECLARE
    frames constant gql.property_scalar[] := ARRAY[gql.pack_property_scalar(7), NULL::gql.property_scalar];
    args record;
    assigned record;
    material numeric;
BEGIN
    FOR args IN SELECT * FROM (VALUES
        (ARRAY[]::integer[], 'invalid GQL constructor assignment arrays'),
        (ARRAY[NULL::integer], 'invalid GQL constructor assignment arrays'),
        (ARRAY[0], 'invalid GQL constructor assignment tree'),
        (ARRAY[1,2147483647,0], 'incomplete GQL constructor assignment'),
        (ARRAY[1,0,0], 'incomplete GQL constructor assignment'),
        (ARRAY[1,0,-1,0,0], 'invalid GQL constructor assignment tree'),
        (ARRAY[1,0,2,0,0], 'invalid GQL constructor assignment tree'),
        (ARRAY[1,0,0,0,4], 'invalid GQL constructor assignment tree'),
        (ARRAY[1,-2,0,0,0], 'invalid GQL constructor assignment tree'),
        (ARRAY[1,-1,0,0,0,2,1,0], 'invalid GQL constructor assignment tree'),
        (ARRAY[2,0,0,1,0,-1,0,2,0,2,1,0], 'invalid GQL constructor assignment tree'),
        (ARRAY[1,0,0,0,0,99], 'unexpected trailing GQL constructor assignment data')
    ) AS cases(program, expected_message)
    LOOP
        BEGIN
            PERFORM gql._assign_tree(frames, args.program);
            RAISE EXCEPTION 'accepted malformed assignment program %', args.program;
        EXCEPTION WHEN SQLSTATE '22023' THEN
            ASSERT SQLERRM = args.expected_message, format('%s returned %s', args.program, SQLERRM);
        END;
    END LOOP;

    SELECT * INTO STRICT assigned FROM gql._assign_tree(
        frames, ARRAY[1,2,0, 1,-1,0,5,0,2,1,0,8, 1,0,1,6,0]);
    ASSERT assigned.tags = ARRAY[5,6] AND assigned.frames[2] IS NULL;
    SELECT exact INTO STRICT material FROM gql.unpack_numeric_scalar(assigned.frames[1]);
    ASSERT material = 7;
END $assignment_cursor$;

-- Input array width and program length count independent sequences.
-- The wire format uses slot offsets, independently of SQL lower bounds.
DO $assignment_inputs$
DECLARE
    inputs constant gql.property_scalar[] := ARRAY[gql.pack_property_scalar(7), NULL::gql.property_scalar];
    tag_only constant integer[] := ARRAY[1,0,0,11,0];
    shifted_inputs gql.property_scalar[] := array_fill(NULL::gql.property_scalar, ARRAY[3], ARRAY[-2]);
    shifted_program integer[] := array_fill(0, ARRAY[9], ARRAY[10]);
    args record;
    assigned record;
    material numeric;
BEGIN
    FOR args IN SELECT * FROM (VALUES
        (ARRAY[]::gql.property_scalar[], tag_only),
        (ARRAY[inputs,inputs], tag_only),
        (inputs, ARRAY[[1],[0],[0],[11],[0]])
    ) AS cases(frames, program)
    LOOP
        BEGIN
            PERFORM gql._assign_tree(args.frames, args.program);
            RAISE EXCEPTION 'accepted a non-vector assignment input';
        EXCEPTION WHEN SQLSTATE '22023' THEN
            ASSERT SQLERRM = 'invalid GQL constructor assignment arrays';
        END;
    END LOOP;

    shifted_inputs[-1] := gql.pack_property_scalar(7);
    shifted_program[10:18] := ARRAY[1,-1,1,13,0,2,1,0,8];
    SELECT * INTO STRICT assigned FROM gql._assign_tree(shifted_inputs, shifted_program);
    ASSERT assigned.tags = ARRAY[0,13,0];
    ASSERT array_lower(assigned.frames,1) = 1 AND cardinality(assigned.frames) = 3;
    ASSERT assigned.frames[1] IS NULL AND assigned.frames[3] IS NULL;
    SELECT exact INTO STRICT material FROM gql.unpack_numeric_scalar(assigned.frames[2]);
    ASSERT material = 7;
END $assignment_inputs$;

-- Each nested site and its children consume distinct words, even when
-- the parent selected another alternative before reaching this branch.
DO $assignment_descent$
DECLARE
    frames constant gql.property_scalar[] := ARRAY[gql.pack_property_scalar(7)];
    program integer[] := ARRAY[1,-1,0,27,0,2,1,0,8];
    skipped integer[];
    assigned record;
    material numeric;
BEGIN
    FOR depth IN 1..64 LOOP
        program := ARRAY[1,1,0] || program;
    END LOOP;
    SELECT * INTO STRICT assigned FROM gql._assign_tree(frames, program);
    ASSERT assigned.tags = ARRAY[27];
    SELECT exact INTO STRICT material FROM gql.unpack_numeric_scalar(assigned.frames[1]);
    ASSERT material = 7;

    skipped := ARRAY[2,0,0,31,0] || program[2:];
    SELECT * INTO STRICT assigned FROM gql._assign_tree(frames, skipped);
    ASSERT assigned.tags = ARRAY[31] AND assigned.frames[1] IS NULL;

    BEGIN
        PERFORM gql._assign_tree(frames, skipped[1:cardinality(skipped)-1]);
        RAISE EXCEPTION 'accepted a short scalar candidate in an unselected nested branch';
    EXCEPTION WHEN SQLSTATE '22023' THEN
        ASSERT SQLERRM = 'invalid GQL constructor assignment tree';
    END;
END $assignment_descent$;

-- §22.10 GR 4 b i. A candidate can be excluded by a later leaf
-- after a previous conversion has already failed.
DO $assignment_retry$
DECLARE
    inputs constant gql.property_scalar[] := ARRAY[
        gql.pack_property_scalar(128), gql.pack_property_scalar(true), NULL::gql.property_scalar
    ];
    signed_byte constant integer[] := ARRAY[2,1,0,8];
    overflows constant integer[] := ARRAY[1,-1,0,17,0] || signed_byte;
    incompatible constant integer[] := ARRAY[1,-1,1,18,0] || signed_byte;
    rejects_null constant integer[] := ARRAY[0,2,19,1];
    args record;
    assigned record;
    material numeric;
BEGIN
    FOR args IN SELECT * FROM (VALUES
        (ARRAY[2,2,0] || overflows || incompatible || rejects_null, '22004'),
        (ARRAY[2] || overflows[2:] || rejects_null, '22003'),
        (ARRAY[1,2,0] || overflows || incompatible, '22G03')
    ) AS cases(program, expected_state)
    LOOP
        BEGIN
            PERFORM gql._assign_tree(inputs, args.program);
            RAISE EXCEPTION 'expected assignment failure %', args.expected_state;
        EXCEPTION WHEN SQLSTATE '22004' OR SQLSTATE '22003' OR SQLSTATE '22G03' THEN
            ASSERT SQLSTATE = args.expected_state, format('expected %s, got %s', args.expected_state, SQLSTATE);
        END;
    END LOOP;

    SELECT * INTO STRICT assigned FROM gql._assign_tree(
        inputs, ARRAY[2] || overflows[2:] || ARRAY[-1,0,23,0,2,1,0,16]);
    ASSERT assigned.tags[1] = 23;
    SELECT exact INTO STRICT material FROM gql.unpack_numeric_scalar(assigned.frames[1]);
    ASSERT material = 128;

    -- The required first leaf fails. Inspect the second leaf's type
    -- without allowing its out-of-range value to replace that failure.
    BEGIN
        PERFORM gql._assign_components(ARRAY[inputs[3],inputs[1]],
            ARRAY[2,0,1] || signed_byte || ARRAY[1,1] || signed_byte);
        RAISE EXCEPTION 'required NULL component was accepted';
    EXCEPTION WHEN SQLSTATE '22004' THEN NULL;
    END;
END $assignment_retry$;

-- §19.3. The JSONB comparison entry points distinguish Unknown, scalar
-- orders and equality on constructed values.
DO $jsonb_comparison$
DECLARE
    args record;
    actual integer;
BEGIN
    FOR args IN SELECT * FROM (VALUES
        ('null'::jsonb, '[]'::jsonb, NULL::integer),
        ('{}', 'null', NULL),
        ('null', 'null', NULL),
        ('3', '5', -1),
        ('-12', '-13', 1),
        ('1.0', '1', 0),
        ('"aa"', '"aa "', -1),
        ('false', 'true', -1),
        ('true', 'true', 0)
    ) AS cases(lhs, rhs, expected_order)
    LOOP
        actual := gql._compare_ordered_scalars(args.lhs, args.rhs, true);
        ASSERT sign(actual) IS NOT DISTINCT FROM args.expected_order, format('order for %s', args);
        ASSERT gql._equal_scalars(args.lhs, args.rhs, true) IS NOT DISTINCT FROM (args.expected_order = 0),
            format('equality for %s', args);
    END LOOP;

    ASSERT gql._equal_scalars('[1,null]', '[1,2]', true) IS NULL;
    ASSERT gql._equal_scalars('[0,null]', '[1,2]', true) IS FALSE;
    ASSERT gql._equal_scalars('{"k":1}', '{"k":1.0}', true) IS TRUE;
    ASSERT gql._request_sort_scalars('[1,null]'::jsonb, '[1,2]'::jsonb) <> 0;

    FOR args IN SELECT * FROM (VALUES
        ('1'::jsonb, 'true'::jsonb, false),
        ('true', '"true"', true),
        ('[]', '[]', false),
        ('{}', '{}', false),
        ('[]', '1', true),
        ('[]', '{}', true)
    ) AS cases(lhs, rhs, equality)
    LOOP
        BEGIN
            IF args.equality THEN
                PERFORM gql._equal_scalars(args.lhs, args.rhs, true);
            ELSE
                PERFORM gql._compare_ordered_scalars(args.lhs, args.rhs, true);
            END IF;
            RAISE EXCEPTION 'compared incompatible operands %', args;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
    END LOOP;
END $jsonb_comparison$;

-- Check the types themselves, including static and dynamic alternatives
-- that are indistinguishable after JSONB projection.
CREATE FUNCTION pg_temp.check_types(boolean) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_type_resolution' LANGUAGE C STRICT;
DO $numeric_descriptors$
BEGIN
    ASSERT pg_temp.check_types(false);
    BEGIN
        PERFORM pg_temp.check_types(true);
        RAISE EXCEPTION 'inconsistent pairs were ordered';
    EXCEPTION WHEN feature_not_supported THEN
        ASSERT SQLERRM LIKE '%no consistent pairwise precedence order%';
    END;
END $numeric_descriptors$;
DROP FUNCTION pg_temp.check_types(boolean);

-- §4.12.6 and §22.20. Check every general exact storage scale
-- in both nullability variants before testing the runtime carriers.
CREATE FUNCTION pg_temp.check_exact_order(numeric,integer) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_exact_order' LANGUAGE C STRICT;
DO $exact_order$
BEGIN
    -- Zero-based index of the first containing type in the full list.
    ASSERT pg_temp.check_exact_order(-2147483648.000,0);
    ASSERT pg_temp.check_exact_order(2147483648.000,2);
    ASSERT pg_temp.check_exact_order(-9223372036854775808.000,2);
    ASSERT pg_temp.check_exact_order(9223372036854775808.000,4);
    ASSERT pg_temp.check_exact_order(7.2500,8);
    ASSERT pg_temp.check_exact_order(1.0001,12);
    ASSERT pg_temp.check_exact_order(1e-16383,32770);
END $exact_order$;
DROP FUNCTION pg_temp.check_exact_order(numeric,integer);

-- §4.12.6 D1-2 and §22.20 SR 5 h. Compare exact powers instead of
-- copying the descriptor rank approximation. Exercise both neighbors
-- of each signed and unsigned endpoint, including the 63-bit tie.
CREATE FUNCTION pg_temp.exact_source(numeric) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_exact_source' LANGUAGE C STRICT;
DO $exact_source_types$
DECLARE
    r record;
    actual text;
    checked integer := 0;
BEGIN
    FOR r IN
        WITH widths AS (
            SELECT bits, u, power(2::numeric,bits-(NOT u)::int) AS lim
            FROM unnest(ARRAY[8,16,32,63,64,128,256]) b(bits)
            CROSS JOIN (VALUES(false),(true)) f(u) WHERE bits<>63 OR u
        ), samples AS (
            SELECT DISTINCT s*lim+delta AS v FROM widths
            CROSS JOIN (VALUES(-1),(1)) a(s) CROSS JOIN generate_series(-1,1) d(delta)
        ), integers AS (
            SELECT v,length(abs(v)::numeric(80,0)::text) AS digits FROM samples
        ), candidates AS (
            SELECT v,lim AS rank,u::integer AS tie,
                   (CASE WHEN u THEN 'UINT' ELSE 'INT' END)||bits AS label
            FROM integers CROSS JOIN widths
            WHERE v>=CASE WHEN u THEN 0 ELSE -lim END AND v<lim
            UNION ALL
            SELECT v,power(10::numeric,digits),2,'DECIMAL('||digits||',0)' FROM integers
        )
        SELECT DISTINCT ON (v) v,label FROM candidates ORDER BY v,rank,tie
    LOOP
        actual := pg_temp.exact_source(r.v);
        ASSERT actual = r.label,format('%s got %s expected %s',r.v,actual,r.label);
        ASSERT pg_temp.exact_source(r.v+0.000) = r.label;
        checked := checked + 1;
    END LOOP;
    ASSERT checked = 72;
    ASSERT pg_temp.exact_source(0.000)='DECIMAL(1,0)';
    ASSERT pg_temp.exact_source(1.00)='DECIMAL(1,0)';
    ASSERT pg_temp.exact_source(-99)='DECIMAL(2,0)';
    ASSERT pg_temp.exact_source(-100)='INT8';
    ASSERT pg_temp.exact_source(1e18)='INT64';
    ASSERT pg_temp.exact_source(1e19)='UINT64';
    ASSERT pg_temp.exact_source(7.2500)='DECIMAL(3,2)';
    ASSERT pg_temp.exact_source(-0.2500)='DECIMAL(2,2)';
    ASSERT pg_temp.exact_source(1e-16383)='DECIMAL(16383,16383)';
    ASSERT pg_temp.exact_source((repeat('9',131072)||'.'||repeat('1',16383))::numeric)
        ='DECIMAL(147455,16383)';
END $exact_source_types$;
DROP FUNCTION pg_temp.exact_source(numeric);

-- §22.20. Verify ranked members and the mandatory pair directions
-- even for types that cannot be spelled without optional syntax.
CREATE FUNCTION pg_temp.check_precedence(boolean) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_precedence' LANGUAGE C STRICT;
DO $precedence_sets$
BEGIN
    ASSERT pg_temp.check_precedence(false);
    BEGIN
        PERFORM pg_temp.check_precedence(true);
        RAISE EXCEPTION 'four mandatory edges were reordered';
    EXCEPTION WHEN feature_not_supported THEN
        ASSERT SQLERRM LIKE '%no consistent pairwise precedence order%';
    END;
END $precedence_sets$;
DROP FUNCTION pg_temp.check_precedence(boolean);

-- A common material record value does not remove a cycle inherited
-- from the precedence of its field types.
CREATE FUNCTION pg_temp.check_common_record_cycle() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_common_record_cycle' LANGUAGE C;
DO $common_record_cycle$
BEGIN
    PERFORM pg_temp.check_common_record_cycle();
    RAISE EXCEPTION 'inconsistent record candidates were ordered';
EXCEPTION WHEN feature_not_supported THEN
    ASSERT SQLERRM LIKE '%no consistent pairwise precedence order%';
END $common_record_cycle$;
DROP FUNCTION pg_temp.check_common_record_cycle();

-- §22.20 SR5l,t. The typed RECORD descriptors survive a NEXT boundary.
-- Their common Boolean value is accepted in isolation. The order set
-- formed by CASE still has a cycle through its four field unions.
DO $common_record_query$
DECLARE
    prefix constant text := 'LET a TYPED RECORD{v ANY<BOOL | INT32 | STRING(3)>} = {v:TRUE}
        LET b TYPED RECORD{v ANY<BOOL | INT64>} = {v:TRUE}
        LET c TYPED RECORD{v ANY<BOOL | INT128 | STRING(1)>} = {v:TRUE}
        LET d TYPED RECORD{v ANY<BOOL | STRING(2)>} = {v:TRUE} ';
    choice constant text := 'RETURN CASE WHEN TRUE THEN a WHEN FALSE THEN b WHEN FALSE THEN c ELSE d END AS v';
    q text;
BEGIN
    ASSERT (SELECT ok FROM gql.request('RETURN
           {v:TRUE} IS TYPED RECORD{v ANY<BOOL | INT32 | STRING(3)>}
       AND {v:TRUE} IS TYPED RECORD{v ANY<BOOL | INT64>}
       AND {v:TRUE} IS TYPED RECORD{v ANY<BOOL | INT128 | STRING(1)>}
       AND {v:TRUE} IS TYPED RECORD{v ANY<BOOL | STRING(2)>} AS ok') t(ok boolean));
    ASSERT (SELECT v='{"v":true}'::jsonb FROM gql.request(prefix||choice) t(v jsonb));
    q := prefix||'RETURN a,b,c,d NEXT '||choice;
    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q)) @> ARRAY['GQ09','GQ20','GV45','GV65','GV67'];
    BEGIN
        PERFORM FROM gql.request(q) t(v jsonb);
        RAISE EXCEPTION 'ordered the cyclic declared RECORD alternatives';
    EXCEPTION WHEN feature_not_supported THEN
        ASSERT SQLERRM LIKE '%no consistent pairwise precedence order%';
    END;
END $common_record_query$;

-- §18.9 SR 4–19 and GR 1–2. Inspect canonical names and bounds before
-- the SQL carrier erases the distinction between fixed and varying types.
CREATE FUNCTION pg_temp.check_simple_types() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_simple_types' LANGUAGE C STRICT;
-- §4.6.2 D5. Catch each expected diagnostic before ending the host
-- transaction. PL/pgSQL variables and counters survive ROLLBACK.
-- A subsequent request must run in a fresh transaction.
DO $simple_descriptors$
DECLARE
    q text;
    t text;
    ok boolean;
    item record;
    decl constant text := 'CREATE GRAPH TYPE gt AS { NODE TYPE A (:A { x :: %s }), NODE TYPE B (:B { x :: %s }) }';
BEGIN
    ASSERT pg_temp.check_simple_types();
    FOREACH t IN ARRAY ARRAY['BOOL','BOOLEAN','CHAR','CHAR(1)','STRING','VARCHAR','STRING(1,1)'] LOOP
        q := format('RETURN NULL IS TYPED %s AS a, NULL IS NOT TYPED %s NOT NULL AS b',t,t);
        ASSERT (SELECT a AND b FROM gql.request(q) AS r(a boolean,b boolean)), q;
    END LOOP;
    FOR item IN SELECT * FROM (VALUES
        ('BOOL','BOOLEAN',false), ('BOOL','BOOLEAN NOT NULL',true),
        ('CHAR','STRING(1,1)',false), ('CHAR','CHAR(1)',false), ('CHAR','VARCHAR(1)',true),
        ('CHAR','STRING',true), ('VARCHAR','STRING(0,131072)',false),
        ('STRING(7)','STRING(0,7)',false), ('CHAR(7)','STRING(7,7)',false),
        ('STRING(1,7)','VARCHAR(7)',true), ('STRING','STRING(131073)',true),
        ('CHAR(2147483648)','STRING(2147483648,2147483648)',false),
        ('STRING(2147483649)','VARCHAR(2147483648)',true)
    ) AS examples(a,b,different) LOOP
        q := format(decl,item.a,item.b);
        ASSERT (EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GG26')) = item.different, q;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN CAST(1 AS CHAR) AS v') WHERE feature_id='GV32');
    ASSERT EXISTS (SELECT FROM gql.flag('RETURN CAST(1 AS CHAR(1)) AS v') WHERE feature_id='GV32');
    FOREACH q IN ARRAY ARRAY[
        'RETURN TRUE IS TYPED BOOL NOT NULL', 'RETURN FALSE IS TYPED BOOLEAN',
        'RETURN TRUE IS NOT TYPED STRING', 'RETURN '''' IS TYPED VARCHAR',
        'RETURN '''' IS NOT TYPED CHAR', 'RETURN ''a'' IS TYPED CHAR',
        'RETURN ''日'' IS TYPED CHAR', 'RETURN ''🙂'' IS TYPED CHAR',
        'RETURN ''ab'' IS NOT TYPED CHAR', 'RETURN ''ab'' IS TYPED STRING(2,3)',
        'RETURN ''日月火'' IS TYPED STRING(2,3)', 'RETURN ''日'' IS NOT TYPED STRING(2,3)',
        'RETURN ''日月火水'' IS NOT TYPED STRING(2,3)',
        $q$RETURN '\u0000' IS TYPED CHAR$q$, $q$RETURN 'a\u0000b' IS TYPED STRING(3,3)$q$,
        'RETURN [''é'',''東''] IS TYPED LIST<CHAR>', 'RETURN [''ab''] IS NOT TYPED CHAR LIST',
        'RETURN {s:NULL} IS TYPED RECORD {s CHAR} NOT NULL',
        'RETURN {s:NULL} IS NOT TYPED RECORD {s CHAR NOT NULL}',
        'RETURN [NULL] IS NOT TYPED LIST<BOOLEAN NOT NULL>',
        'RETURN [NULL] IS TYPED LIST<BOOLEAN> NOT NULL',
        'LET x TYPED CHAR = '''' RETURN x = '' ''',
        'LET x TYPED CHAR = ''🙂  '' RETURN x = ''🙂''',
        'LET x TYPED CHAR|VARCHAR(2) = ''日本'' RETURN x = ''日本''',
        'LET x TYPED STRING(2,3) = ''日'' RETURN x = ''日 ''',
        'LET x TYPED STRING(2,3) = ''🙂月火 '' RETURN x = ''🙂月火'''
    ] LOOP
        SELECT v INTO STRICT ok FROM gql.request(q || ' AS v') AS r(v boolean);
        ASSERT ok, q;
    END LOOP;
    FOR item IN SELECT * FROM (VALUES
        ('STRING(0)','42000'), ('CHAR(0)','42000'), ('VARCHAR(0)','42000'),
        ('STRING(2,1)','42000'), ('CHAR(131073)','54000'), ('STRING(131073)','54000'),
        ('VARCHAR(131073)','54000'), ('STRING(0,131073)','54000')
    ) AS bad(name,code) LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN ''x'' IS TYPED ' || item.name || ' AS v') AS r(v boolean);
            RAISE EXCEPTION 'accepted %', item.name;
        EXCEPTION WHEN OTHERS THEN
            ASSERT SQLSTATE = item.code, item.name || ' got ' || SQLSTATE;
        END;
    END LOOP;
    FOREACH q IN ARRAY ARRAY['ab','a　','a🙂','a' || chr(9)] LOOP
        BEGIN
            PERFORM FROM gql.request(format('LET x TYPED CHAR = %L RETURN x AS v',q)) AS r(v text);
            RAISE EXCEPTION 'accepted significant truncation of %', q;
        EXCEPTION WHEN SQLSTATE '22001' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
END $simple_descriptors$;
DROP FUNCTION pg_temp.check_simple_types();

-- §4.16.3.1 and §22.10. An assigned value can be padded or have
-- trailing U+0020 removed. A stored value must already be in range.
DO $string_sites$
DECLARE
    args gql.parameter[];
    n int;
    m int;
    t text;
    v text;
    val text;
    expect text;
    q text;
    test_bounds int[];
BEGIN
    FOREACH n IN ARRAY ARRAY[0,1,2,3] LOOP
        FOR m IN greatest(n,1)..4 LOOP
            t := format('STRING(%s,%s)', n,m);
            FOREACH val IN ARRAY ARRAY['',' ','a','ab','日 ','a b','あ🙂b ','🦊あ  ','ab   ','🙂　 ','日' || chr(9)] LOOP
                args := ARRAY[ROW('s',gql.pack_property_scalar(convert_to(val,'UTF8')))::gql.parameter];
                q := format('RETURN $s IS TYPED %s AS ok',t);
                ASSERT (SELECT ok = (length(val) BETWEEN n AND m) FROM gql.request(q,args) AS r(ok boolean)), q;
                q := format('LET x TYPED %s = $s RETURN x AS z',t);
                BEGIN
                    SELECT convert_from((gql.unpack_property_scalar(z)).utf8,'UTF8') INTO STRICT v
                    FROM gql.request(q,args) AS r(z gql.property_scalar);
                    ASSERT length(rtrim(val,' ')) <= m, q || ' accepted ' || val;
                    expect := rpad(val,greatest(n,least(m,length(val))),' ');
                    ASSERT v = expect, q || ' returned ' || v;
                EXCEPTION WHEN SQLSTATE '22001' THEN
                    ASSERT length(rtrim(val,' ')) > m, q || ' rejected ' || val;
                END;
                ROLLBACK;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT (SELECT length(z) = 131072 AND left(z,1) = '日' AND rtrim(z) = '日' FROM gql.request(
        'LET x TYPED CHAR(131072) = ''日'' RETURN x AS z') AS r(z text));
    ASSERT (SELECT r.v IS NULL FROM gql.request('LET x TYPED CHAR = NULL RETURN x AS v') AS r(v text));
    ASSERT (SELECT r.v FROM gql.request(
        $q$LET x TYPED CHAR(3) = 'a\u0000' RETURN x = 'a\u0000 ' AS v$q$) AS r(v boolean));
    -- Both limits are inclusive in characters, including embedded U+0000.
    args := ARRAY[ROW('s',gql.pack_property_scalar(decode(repeat('00f09f9982',65536),'hex')))::gql.parameter];
    ASSERT (SELECT a AND b AND c FROM gql.request('RETURN $s IS TYPED CHAR(131072) AS a,
            $s IS NOT TYPED STRING(131071) AS b, $s IS TYPED VARCHAR AS c',args)
            AS r(a boolean,b boolean,c boolean));
    FOREACH test_bounds SLICE 1 IN ARRAY ARRAY[[16,4,0,0],[16,4,-1,1],[16,4,0,131073],[16,4,3,1]] LOOP
        BEGIN
            PERFORM gql._assign_scalar(gql.pack_property_scalar('a'::bytea),test_bounds);
            RAISE EXCEPTION 'invalid target accepted';
        EXCEPTION WHEN invalid_parameter_value THEN NULL;
        END;
    END LOOP;
    PERFORM gql.execute_ddl('CREATE GRAPH char_sites { NODE TYPE N LABEL N { s CHAR, ok BOOL } }');
    PERFORM FROM gql.execute('char_sites','INSERT (:N {s: ''🙂'', ok: TRUE})') AS t1(k bigint);
    PERFORM gql.revalidate_graph_type('char_sites');
    FOREACH val IN ARRAY ARRAY['','ab','a ','日月'] LOOP
        BEGIN
            UPDATE char_sites.nodes SET properties = jsonb_build_object('s',val);
            RAISE EXCEPTION 'stored outside CHAR range';
        EXCEPTION WHEN check_violation THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT properties = '{"s":"🙂","ok":true}'::jsonb FROM char_sites.nodes);
    PERFORM gql.execute_ddl('DROP GRAPH char_sites');
END $string_sites$;

-- §23.1 and §§20.23–24. Check the diagnostic after clipping at the
-- character boundary, including a frame with an embedded U+0000.
DO $truncation_status$
DECLARE
    args gql.parameter[];
    stmt text;
    detail text;
    term text;
    suffix text;
    src bytea;
    caught int := 0;
    expected constant text := 'Status: error: data exception - string data, right truncation';
BEGIN
    FOREACH src IN ARRAY ARRAY[
        convert_to(repeat('猫',131072),'UTF8'),
        decode(repeat('00f09f9982',65536),'hex')
    ] LOOP
        args := ARRAY[ROW('s',gql.pack_property_scalar(src))::gql.parameter];
        FOREACH term IN ARRAY ARRAY['$s', '$s'||repeat(' || ''''',520)] LOOP
            stmt := 'RETURN CHAR_LENGTH('||term||' || ''  '') = 131072 AS ok';
            ASSERT (SELECT ok FROM gql.request(stmt,args) AS t(ok boolean));
            FOREACH suffix IN ARRAY ARRAY['a','　',chr(9),$q$\u0000$q$] LOOP
                FOREACH stmt IN ARRAY ARRAY[
                    'RETURN ('||term||' || '' '||suffix||''') IS NULL AS ok',
                    'RETURN EXISTS { RETURN CHAR_LENGTH('||term||' || '' '||suffix||''') AS n } AS ok'
                ] LOOP
                    BEGIN
                        PERFORM FROM gql.request(stmt,args) AS t(ok boolean);
                        RAISE EXCEPTION 'missed 22001 for %',left(stmt,70);
                    EXCEPTION WHEN string_data_right_truncation THEN
                        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                        ASSERT detail = expected,left(stmt,70);
                        caught := caught + 1;
                    END;
                    ROLLBACK;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT caught=32;
    -- §20.9 GR3. MIN/MAX preserve their inputs. Oversized intermediate
    -- strings must fail before they can become aggregate arguments.
    FOREACH term IN ARRAY ARRAY[
        $q$$s || 'x'$q$,
        $q$UPPER($u)$q$,
        $q$LOWER($l)$q$,
        $q$NORMALIZE($e,NFD)$q$,
        $q$NORMALIZE($e,NFKD)$q$
    ] LOOP
        args := ARRAY[
            ROW('s',gql.pack_property_scalar(src))::gql.parameter,
            ROW('u',gql.pack_property_scalar(convert_to(repeat('ß',65537),'UTF8')))::gql.parameter,
            ROW('l',gql.pack_property_scalar(convert_to(repeat(chr(304),65537),'UTF8')))::gql.parameter,
            ROW('e',gql.pack_property_scalar(convert_to(repeat('é',65536)||' ','UTF8')))::gql.parameter];
        FOREACH stmt IN ARRAY ARRAY[
            'RETURN CHAR_LENGTH('||term||') IS NULL AS ok',
            'RETURN MIN('||term||') IS NULL AS ok',
            'RETURN MAX('||term||') IS NULL AS ok',
            'RETURN EXISTS { RETURN MAX('||term||') AS v } AS ok'
        ] LOOP
            BEGIN
                PERFORM FROM gql.request(stmt,args) AS t(ok boolean);
                RAISE EXCEPTION 'missed 22001 for %',stmt;
            EXCEPTION WHEN string_data_right_truncation THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT detail = expected,stmt;
                caught := caught + 1;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
    ASSERT caught=52;
    ASSERT (SELECT ok FROM gql.request('RETURN TRUE AS ok') AS t(ok boolean));
END $truncation_status$;


-- §4.16.3.1 IA003. U+0301 precedes U+0323 out of canonical order.
-- Neither the native text value nor its framed variant has any normal form.
DO $unnormalized_strings$
DECLARE
    sample text;
    stmt text;
BEGIN
    ASSERT NOT (U&'e\0301\0323' IS NFC NORMALIZED)
        AND NOT (U&'e\0301\0323' IS NFD NORMALIZED)
        AND NOT (U&'e\0301\0323' IS NFKC NORMALIZED)
        AND NOT (U&'e\0301\0323' IS NFKD NORMALIZED);
    FOREACH sample IN ARRAY ARRAY[$q$'e\u0301\u0323'$q$, $q$'e\u0301\u0323\u0000'$q$] LOOP
        stmt := format($q$LET x = %1$s RETURN
            x IS NOT NFC NORMALIZED AND x IS NOT NFD NORMALIZED
            AND x IS NOT NFKC NORMALIZED AND x IS NOT NFKD NORMALIZED
            AND x <> NORMALIZE(x,NFD) AND x <> NORMALIZE(x,NFC)
            AND x < NORMALIZE(x,NFD) AND x < NORMALIZE(x,NFC)
            AND LEFT(x,3) = 'e\u0301\u0323' AND RIGHT(LEFT(x,3),2) = '\u0301\u0323'
            AND CHAR_LENGTH(x) = %2$s AND TRIM(' ' || x || ' ') = x
            AND LEFT(UPPER(x),3) = 'E\u0301\u0323' AND LOWER(UPPER(x)) = x
            AND CHAR_LENGTH(x || 'e' || '\u0301') = %2$s + 2
            AND NULLIF(x,NORMALIZE(x)) = x AND COALESCE(NULL,x) = x
            AND CASE x WHEN NORMALIZE(x) THEN FALSE ELSE TRUE END AS ok$q$,
            sample, CASE WHEN position('\u0000' in sample) = 0 THEN 3 ELSE 4 END);
        ASSERT (SELECT ok FROM gql.request(stmt) AS r(ok boolean)), stmt;
    END LOOP;
END $unnormalized_strings$;

-- §4.16.3.1. Test the assigned field before a SQL JSONB projection.
-- A NUL belongs to the string, participates in length, and blocks composition.
DO $framed_fields$
DECLARE
    args gql.parameter[] := ARRAY[
        ROW('s',gql.pack_property_scalar(decode('6100','hex')))::gql.parameter];
    src text;
    q text;
BEGIN
    FOREACH src IN ARRAY ARRAY[$q$'a\u0000'$q$, '$s'] LOOP
        q := format($q$LET x TYPED RECORD {s STRING(3,4)} = {s:%s} RETURN
            x.s IS TYPED CHAR(3) AND x.s IS NOT TYPED CHAR(2)
            AND CHAR_LENGTH(x.s) = 3 AND x.s = 'a\u0000 ' AND x.s < 'a '
            AND UPPER(x.s) = 'A\u0000 ' AND TRIM(x.s) = 'a\u0000'
            AND NULLIF(x.s,'a') = 'a\u0000 ' AND COALESCE(x.s,'') = x.s
            AND CASE WHEN TRUE THEN x.s ELSE 'b' END = x.s
            AND CAST(x.s AS STRING) = x.s AND CHAR_LENGTH(x.s || '日') = 4 AS ok$q$, src);
        ASSERT (SELECT ok FROM gql.request(q,args) AS r(ok boolean)), q;
    END LOOP;
    ASSERT (SELECT ok FROM gql.request($q$LET x TYPED RECORD {sub RECORD {s CHAR(2)}, b BOOL}
        = {b:TRUE, sub:{s:'a\u0000  '}} RETURN x.sub.s = 'a\u0000' AND x.b AS ok$q$)
        AS r(ok boolean));
    ASSERT (SELECT ok FROM gql.request($q$LET x TYPED LIST<STRING(2,3)> = ['a','a\u0000','🚀日  ']
        RETURN x IS TYPED LIST<STRING(2,3)> AND x IS NOT TYPED LIST<CHAR(2)> AS ok$q$)
        AS r(ok boolean));
    FOREACH q IN ARRAY ARRAY[
        $q$LET x TYPED RECORD {s CHAR(1)} = {s:'a\u0000'} RETURN x.s IS NOT NULL AS ok$q$,
        $q$LET x TYPED RECORD {s STRING(1,2), t CHAR(1)} = {s:$s,t:'日月'} RETURN CHAR_LENGTH(x.s)=2 AS ok$q$,
        $q$LET x TYPED LIST<CHAR(1)> = ['a','a\u0000'] RETURN x IS TYPED LIST<CHAR(1)> AS ok$q$
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q,args) AS r(ok boolean);
            RAISE EXCEPTION 'accepted truncated field in %',q;
        EXCEPTION WHEN SQLSTATE '22001' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    -- Membership precedes assignment. In particular U+0020 still counts
    -- against a length bound, and a union does not fill in gaps.
    ASSERT (SELECT ok FROM gql.request($q$RETURN
        'a' IS TYPED CHAR(1)|CHAR(3) AND 'a  ' IS TYPED CHAR(1)|CHAR(3)
        AND 'a ' IS NOT TYPED CHAR(1)|CHAR(3) AND $s IS NOT TYPED CHAR(1)|CHAR(3)
        AND ['a','🙂月','🚀日 '] IS TYPED LIST<STRING(1,3)>
        AND ['a','🙂月','🚀日 '] IS NOT TYPED LIST<STRING(2,3)>
        AND ['a','🙂月','🚀日 '] IS NOT TYPED LIST<STRING(1,2)>
        AND {s:$s} IS TYPED RECORD {s STRING(2,3)}
        AND {s:$s} IS NOT TYPED RECORD {s CHAR(1)|CHAR(3)} AS ok$q$,args) AS r(ok boolean));
    ASSERT (SELECT v = '"日 "'::jsonb FROM gql.request($q$LET x TYPED RECORD {s CHAR(2), t CHAR(2)}
        = {s:'日',t:$s} RETURN x.s AS v$q$,args) AS r(v jsonb));
    FOREACH q IN ARRAY ARRAY[
        $q$LET x TYPED RECORD {s CHAR(2)} = {s:'a\u0000'} RETURN x.s + 1 AS ok$q$,
        $q$LET x TYPED RECORD {s CHAR(2)} = {s:'a\u0000'} RETURN x.s = TRUE AS ok$q$
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) AS r(ok boolean);
            RAISE EXCEPTION 'accepted incompatible string field in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
END $framed_fields$;

-- §4.16.3.2. The order below must survive both materializers, even in
-- a database with a locale that puts lowercase a before uppercase Z.
DO $string_collation$
DECLARE
    expr text;
    q text;
    results text[];
    expected constant text[] := ARRAY['Z','a','a ',U&'e\0301', 'é'];
    g text;
BEGIN
    FOREACH g IN ARRAY ARRAY['char_open','char_closed'] LOOP
        IF g = 'char_open' THEN
            PERFORM gql.request('CREATE GRAPH char_open ANY');
        ELSE
            PERFORM gql.execute_ddl('CREATE GRAPH char_closed { NODE TYPE N LABEL N { s STRING } }');
        END IF;
        PERFORM gql.request('SESSION SET GRAPH ' || g);
        IF g = 'char_open' THEN
            INSERT INTO char_open._ids(id,kind)
            SELECT n::text::gql.graphid, 'n' FROM generate_series(1,6) AS t(n);
            INSERT INTO char_open.nodes(id,labels,properties)
            SELECT n::text::gql.graphid, ARRAY['N'],
                gql.pack_property_map(ARRAY['s'], ARRAY[gql.pack_property_scalar(convert_to(s,'UTF8'))])
            FROM unnest(ARRAY['a','é','a ','Z',U&'e\0301','Z']) WITH ORDINALITY AS t(s,n);
        ELSE
            PERFORM FROM gql.execute(g,$q$INSERT (:N {s:'a'}),(:N {s:'é'}),(:N {s:'a '})$q$) AS r(k bigint);
            PERFORM FROM gql.execute(g,$q$INSERT (:N {s:'Z'}),(:N {s:'e\u0301'}),(:N {s:'Z'})$q$) AS r(k bigint);
        END IF;
        FOREACH expr IN ARRAY ARRAY['n.s', 'COALESCE(n.s,'''')'] LOOP
            FOREACH q IN ARRAY ARRAY[
                format('MATCH (n:N) RETURN DISTINCT %s AS v ORDER BY v', expr),
                format('MATCH (n:N) RETURN DISTINCT %s AS v NEXT RETURN v AS w ORDER BY w', expr)
            ] LOOP
                IF g = 'char_open' THEN
                    SELECT ARRAY(SELECT convert_from((gql.unpack_property_scalar(v)).utf8,'UTF8')
                        FROM gql.request(q) AS r(v gql.property_scalar)) INTO results;
                ELSE
                    SELECT ARRAY(SELECT v #>> '{}' FROM gql.request(q) AS r(v jsonb)) INTO results;
                END IF;
                ASSERT results = expected, g || ' ' || q;
            END LOOP;
        END LOOP;
        ASSERT (SELECT array_agg(v) = ARRAY['Z','a'] FROM gql.request($q$MATCH (n:N)
            RETURN DISTINCT CASE WHEN n.s = 'Z' THEN 'Z' ELSE 'a' END AS v ORDER BY v$q$)
            AS r(v text)), g;
        ASSERT (SELECT ok FROM gql.request($q$MATCH (n:N) WHERE n.s < 'a'
            RETURN COUNT(*) = 2 AND MIN(n.s) = 'Z' AND MAX(n.s) = 'Z' AS ok GROUP BY ()$q$)
            AS r(ok boolean)), g;
        ASSERT (SELECT ok FROM gql.request($q$MATCH (n:N)
            ORDER BY n.s DESC LIMIT 1 RETURN n.s = 'é' AS ok$q$) AS r(ok boolean)), g;
        PERFORM gql.request('SESSION RESET GRAPH');
        PERFORM gql.execute_ddl('DROP GRAPH ' || g);
    END LOOP;
END $string_collation$;

-- §4.16.2 and §4.16.3.1–2. Strict order by Unicode scalar sequence.
-- Include a proper prefix, embedded U+0000, non-NFC input and adjacent
-- UTF-8 width transitions. Do not let the database collation order it.
DO $simple_comparison$
DECLARE
    samples constant bytea[] := ARRAY[
        ''::bytea, decode('00','hex'), decode('0000','hex'), decode('0041','hex'),
        ' '::bytea, 'A'::bytea, decode('4100','hex'), 'AA'::bytea,
        convert_to(U&'e\0301','UTF8'), decode('7f','hex'), decode('c280','hex'),
        convert_to('é','UTF8'), decode('dfbf','hex'), decode('e0a080','hex'),
        decode('ed9fbf','hex'), decode('ee8080','hex'), decode('efbfbf','hex'),
        decode('f0908080','hex'), decode('f48fbfbf','hex')];
    args gql.parameter[];
    r record;
    q text;
BEGIN
    FOR i IN 1..cardinality(samples) LOOP
        FOR j IN 1..cardinality(samples) LOOP
            args := ARRAY[ROW('a',gql.pack_property_scalar(samples[i]))::gql.parameter,
                          ROW('b',gql.pack_property_scalar(samples[j]))::gql.parameter];
            SELECT * INTO STRICT r FROM gql.request(
                'RETURN $a = $b AS eq, $a <> $b AS ne, $a < $b AS lt, $a > $b AS gt,
                        $a <= $b AS le, $a >= $b AS ge',args)
                AS t(eq boolean,ne boolean,lt boolean,gt boolean,le boolean,ge boolean);
            ASSERT r.eq = (i = j) AND r.ne = (i <> j) AND r.lt = (i < j)
               AND r.gt = (i > j) AND r.le = (i <= j) AND r.ge = (i >= j), format('%s vs %s',i,j);
        END LOOP;
    END LOOP;
    FOREACH q IN ARRAY ARRAY['BOOL','BOOLEAN'] LOOP
        ASSERT (SELECT v FROM gql.request(format('LET x TYPED %s NOT NULL = TRUE RETURN x AS v',q)) AS t(v boolean));
        ASSERT (SELECT NOT v FROM gql.request(format('LET x TYPED %s = FALSE RETURN x AS v',q)) AS t(v boolean));
        ASSERT (SELECT v IS NULL FROM gql.request(format('LET x TYPED %s = NULL RETURN x AS v',q)) AS t(v boolean));
        BEGIN
            PERFORM FROM gql.request(format('LET x TYPED %s NOT NULL = NULL RETURN x AS v',q)) AS t(v boolean);
            RAISE EXCEPTION 'unexpected null assignment';
        EXCEPTION WHEN SQLSTATE '22004' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
END $simple_comparison$;

-- §22.18. Static partitions are combined before dynamic components join.
-- §22.19. Conversions apply recursively and do not evaluate skipped arms.
DO $$
DECLARE
    expr text;
    hit boolean;
    val jsonb;
    item record;
BEGIN
    ASSERT EXISTS (SELECT FROM gql.flag('CREATE GRAPH TYPE gt AS {
        NODE TYPE A LABEL A { d DURATION(YEAR TO MONTH) },
        NODE TYPE B LABEL B { d DURATION(DAY TO SECOND) } }') WHERE feature_id = 'GG26');
    FOR expr IN VALUES
        ('CASE WHEN TRUE THEN [1] ELSE [2e0] END IS TYPED LIST<FLOAT>'),
        ('CASE WHEN TRUE THEN [1] ELSE [2e0] END IS NOT TYPED LIST<INT>'),
        ('CASE WHEN TRUE THEN [1] ELSE [2e0] END IS NOT TYPED LIST<INT> | LIST<BOOL>'),
        ('CASE 1 WHEN 1 THEN [1] ELSE [2e0] END IS TYPED LIST<FLOAT32>'),
        ('CASE WHEN TRUE THEN [1] ELSE [CAST(NULL AS FLOAT)] END IS TYPED LIST<FLOAT>'),
        ('COALESCE({k:1},{k:2e0}) IS TYPED RECORD{k FLOAT}'),
        ('COALESCE(NULL,[1],[2e0]) IS TYPED LIST<FLOAT>'),
        ('CASE WHEN TRUE THEN [1] ELSE [1 / 0] END IS TYPED LIST<INT>'),
        ('CASE WHEN FALSE THEN [1] END IS TYPED NULL'),
        ('CASE WHEN FALSE THEN [1] END IS NOT TYPED LIST<INT> NOT NULL'),
        ('CASE WHEN TRUE THEN [] ELSE [1] END IS TYPED LIST<BOOL>'),
        ('CASE WHEN TRUE THEN {} ELSE {x:1} END IS TYPED RECORD {}'),
        ('CASE WHEN TRUE THEN NULL ELSE [1] END IS TYPED NULL'),
        ('CASE WHEN TRUE THEN 1 ELSE ''a'' END IS TYPED INT'),
        ('CASE WHEN TRUE THEN 1 ELSE FALSE END IS TYPED INT'),
        ('COALESCE(1,TRUE,2e0) IS TYPED INT'),
        ('CASE WHEN TRUE THEN 1 WHEN FALSE THEN 2e0 ELSE COALESCE(2,TRUE) END IS NOT TYPED FLOAT'),
        ('CASE WHEN TRUE THEN 1 WHEN FALSE THEN 2e0 ELSE COALESCE(2,TRUE) END IS TYPED INT'),
        ('CASE WHEN FALSE THEN 1 WHEN FALSE THEN 2e0 ELSE COALESCE(2,TRUE) END IS TYPED INT'),
        ('[1,2e0,COALESCE(FALSE,2)] IS TYPED LIST<FLOAT|BOOL>'),
        ('COALESCE(NULL,DATE ''2000-03-04'',2) IS TYPED DATE'),
        ('CASE WHEN FALSE THEN ''x'' ELSE DATE ''2001-02-03'' END IS NOT TYPED STRING'),
        ('CASE WHEN TRUE THEN 1 WHEN FALSE THEN 2e0 ELSE DATE ''2020-01-01'' END IS TYPED FLOAT'),
        ('CASE WHEN TRUE THEN [1] WHEN FALSE THEN [2e0] ELSE 3 END IS TYPED LIST<FLOAT>'),
        ('CASE 1 WHEN 1 THEN [1e0] ELSE 2 END IS TYPED LIST<FLOAT>'),
        ('CASE WHEN TRUE THEN 1 ELSE CASE WHEN TRUE THEN 2e0 ELSE ''s'' END END IS TYPED INT'),
        ('CASE WHEN FALSE THEN 1 ELSE CASE WHEN TRUE THEN 2e0 ELSE ''s'' END END IS TYPED FLOAT'),
        ('[[1],[2e0]] IS TYPED LIST<LIST<FLOAT>>'),
        ('[[NULL],[1],[''a'']] IS TYPED LIST<LIST<INT> | LIST<STRING>>'),
        ('[[1e0],[''a''],[1]] IS TYPED LIST<LIST<STRING> | LIST<FLOAT>>'),
        ('[{k:1},{k:2e0}] IS TYPED LIST<RECORD{k FLOAT}>'),
        ('[{k:1},{k:2e0},{k:''s''}] IS TYPED LIST<RECORD{k FLOAT}|RECORD{k STRING}>'),
        ('[1,TRUE,1e0] IS TYPED LIST<FLOAT | BOOL>'),
        ('[{k:1}.k,2e0] IS TYPED LIST<FLOAT>'),
        ('[CASE WHEN TRUE THEN [1] ELSE [2e0] END] IS TYPED LIST<LIST<FLOAT>>'),
        ('[[1e0],CASE WHEN TRUE THEN [2] ELSE [3] END] IS TYPED LIST<LIST<FLOAT>>'),
        ('[CASE WHEN TRUE THEN {a:1} ELSE {a:2e0} END] IS TYPED LIST<RECORD{a FLOAT}>'),
        ('CASE WHEN TRUE THEN {a:1,z:[2]} ELSE {z:[3e0],a:4e0} END IS TYPED RECORD {z LIST<FLOAT>, a FLOAT}'),
        ('[X''0102''] IS TYPED LIST<BYTES(2)>'),
        ('CASE WHEN TRUE THEN X''0102'' ELSE 2 END IS TYPED BYTES(2)'),
        ('[DURATION ''P1M'',DURATION ''PT1M''] IS TYPED LIST<DURATION(YEAR TO MONTH) | DURATION(DAY TO SECOND)>'),
        ('{k:{a:1e0}}.k.a IS TYPED FLOAT'),
        ('{k:{a:1e0}}.k.a IS NOT TYPED INT'),
        ('{k:DATE ''2020-01-01''}.k IS TYPED DATE'),
        ('[LOCAL TIME ''12:34:56'', ZONED TIME ''12:34:56+01:00''] IS TYPED LIST<ZONED TIME>'),
        ('[LOCAL DATETIME ''2021-01-01T01:01:01'', ZONED DATETIME ''2021-01-01T01:01:01+01:00'']
            IS TYPED LIST<ZONED DATETIME>')
    LOOP
        SELECT v INTO STRICT hit FROM gql.request('RETURN ' || expr || ' AS v') AS q(v boolean);
        ASSERT hit IS TRUE, expr;
    END LOOP;

    -- JSONB equality ignores scale. Compare the text to detect lost padding.
    FOR item IN SELECT * FROM (VALUES
        ('CASE WHEN TRUE THEN 1 ELSE ''a'' END','1'),
        ('CASE WHEN FALSE THEN 1 ELSE ''a'' END','"a"'),
        ('CASE 1 WHEN 1 THEN 2.0 ELSE ''a'' END','2.0'),
        ('COALESCE(FALSE,1)','false'),
        ('COALESCE(1,TRUE,2.00)','1'),
        ('CASE WHEN TRUE THEN 1 ELSE FALSE END','1'),
        ('[1+2]','[3]'), ('RECORD {x:1e0}','{"x": 1}'), ('LIST[1e0]','[1]'),
        ('LIST[1,2.00]','[1.00, 2.00]'), ('LIST[1e0,2]','[1, 2]'),
        ('CASE WHEN TRUE THEN [1] ELSE [2e0] END','[1]'),
        ('CASE WHEN TRUE THEN [1] ELSE [2.00] END','[1.00]'),
        ('CASE WHEN TRUE THEN [1] WHEN FALSE THEN [2.00] ELSE 3 END','[1.00]'),
        ('COALESCE({k:1},{k:2.00})','{"k": 1.00}'),
        ('[[1],[2.000]]','[[1.000], [2.000]]'),
        ('[{k:1},{k:2.000}]','[{"k": 1.000}, {"k": 2.000}]'),
        ('CASE WHEN TRUE THEN {a:1} ELSE {b:2} END','{"a": 1}'),
        ('CASE WHEN TRUE THEN {x:[1]} ELSE {x:[2.00]} END','{"x": [1.00]}'),
        ('[NULL,1,2.00]','[null, 1.00, 2.00]'),
        ('[1e0,9007199254740993,FALSE]','[1, 9007199254740992, false]'),
        ('{x:1+2}.x','3'), ('{x:1+2}.missing',NULL)
    ) AS cases(source,expected)
    LOOP
        SELECT v INTO STRICT val FROM gql.request('RETURN ' || item.source || ' AS v') AS q(v jsonb);
        ASSERT val::text IS NOT DISTINCT FROM item.expected, format('%s returned %s',item.source,val);
    END LOOP;

    ASSERT (SELECT a = '[1, 2]'::jsonb AND b = '[1.00, 2.00]'::jsonb
        FROM gql.request('RETURN [1,2e0] AS a,[1,2.00] AS b') AS q(a jsonb,b jsonb));
    SELECT v INTO STRICT val FROM gql.request('RETURN CASE WHEN TRUE THEN [1] ELSE [$d] END AS v',
        ARRAY[ROW('d',gql.pack_null_parameter('numeric',4))::gql.parameter]) AS q(v jsonb);
    ASSERT val::text = '[1.0000]';
    SELECT v INTO STRICT val FROM gql.request('RETURN [' ||
        (SELECT string_agg(i::text,',' ORDER BY i) FROM generate_series(1,60)i) || '] AS v') AS q(v jsonb);
    ASSERT val = (SELECT jsonb_agg(i ORDER BY i) FROM generate_series(1,60)i);
    FOR expr IN VALUES ('[1/0]'), ('{x:1/0,y:2}.y'), ('CASE WHEN FALSE THEN [1] ELSE [1/0] END')
    LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN ' || expr || ' AS v') AS q(v jsonb);
            RAISE EXCEPTION 'selected item was discarded in %', expr;
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
END $$;

-- §20.7 and Cor.1. COALESCE combines the selected suffix first.
-- Test the physical value as well as the type before numeric JSON conversion.
CREATE FUNCTION pg_temp.check_coalesce_types() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_coalesce_types' LANGUAGE C STRICT;
DO $case_types$
DECLARE
    q text;
    rec record;
    args gql.parameter[];
    item record;
BEGIN
    ASSERT pg_temp.check_coalesce_types();
    SELECT * INTO STRICT rec FROM gql.request($q$RETURN COALESCE(UNKNOWN,'a') AS a,
        CASE WHEN NOT UNKNOWN IS NULL THEN UNKNOWN ELSE 'a' END AS b,
        COALESCE('a',UNKNOWN) AS c, COALESCE(UNKNOWN,'a','b') AS d,
        COALESCE('a',FALSE) AS e$q$) AS t(a jsonb,b jsonb,c jsonb,d jsonb,e jsonb);
    ASSERT rec.a = to_jsonb('a'::text) AND ROW(rec.a,rec.b,rec.c,rec.d,rec.e) =
        ROW(rec.a,rec.a,rec.a,rec.a,rec.a);
    FOR item IN VALUES
        ('9007199254740993,TRUE,2e0', '9007199254740993','TRUE,2e0','9007199254740993'),
        ('1,TRUE,2.00','1','TRUE,2.00','1'),
        ('1,2.00,TRUE','1','2.00,TRUE','1'),
        ('1,2e0,TRUE','1','2e0,TRUE','1'),
        ('UNKNOWN,1,2.00','UNKNOWN','1,2.00','1.00'),
        ('NULL,1,TRUE,2.00','NULL','1,TRUE,2.00','1'),
        ('NULL,UNKNOWN,1,2.00','NULL','UNKNOWN,1,2.00','1.00')
    LOOP
        q := format('RETURN COALESCE(%s) AS a,
             CASE WHEN %s IS NOT NULL THEN %s ELSE COALESCE(%s) END AS b',
             item.column1,item.column2,item.column2,item.column3);
        SELECT * INTO STRICT rec FROM gql.request(q) AS t(a jsonb,b jsonb);
        ASSERT rec.a::text=item.column4 AND rec.b::text=item.column4,q;
    END LOOP;
    -- Unknown conditions do not win. Stop at the first true condition.
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN UNKNOWN THEN 1/0 WHEN FALSE THEN 2 WHEN TRUE THEN 3 WHEN TRUE THEN 4 END=3',
        'CASE WHEN UNKNOWN THEN 1 ELSE 2 END=2',
        'CASE WHEN FALSE THEN 2 END IS NULL',
        'CASE UNKNOWN WHEN IS NULL THEN 1 ELSE 2 END=1',
        'CASE 1 WHEN 2,3 THEN 2 WHEN =1, > (1/0) THEN 3 WHEN 1 THEN 4 ELSE 5 END=3',
        'CASE 1 WHEN 1 THEN 42 WHEN =1/0 THEN 3 END=42',
        'CASE 1 WHEN 3 THEN 1/0 END IS NULL',
        'CASE ''a'' WHEN IS NFC NORMALIZED, IS NULL THEN TRUE ELSE FALSE END',
        'CASE WHEN TRUE THEN (NULL) ELSE NULL END IS NULL',
        'CASE WHEN TRUE THEN UNKNOWN ELSE NULL END IS UNKNOWN',
        'CASE WHEN TRUE THEN NULL ELSE 4 END IS NULL',
        'NULLIF(1,1.00) IS NULL', 'NULLIF(1,NULL)=1', 'NULLIF(1,2)=1',
        'COALESCE(NULL,NULL,3,1/0)=3',
        'COALESCE(1,TRUE,2e0,3) IS TYPED INT',
        'COALESCE(UNKNOWN,1,2e0,3) IS TYPED FLOAT',
        'COALESCE(1,2e0,TRUE) IS NOT TYPED FLOAT'
    ] LOOP
        ASSERT (SELECT v FROM gql.request('RETURN ' || q || ' AS v') AS r(v boolean)),q;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN TRUE THEN NULL END',
        'CASE 1 WHEN 1 THEN NULL WHEN 2 THEN NULL ELSE NULL END',
        'CASE WHEN FALSE THEN NULL ELSE NULL END',
        'CASE WHEN 42 THEN TRUE ELSE FALSE END',
        'CASE TRUE WHEN 1 THEN TRUE ELSE FALSE END',
        'CASE (1) WHEN 1 THEN TRUE END','CASE 1 WHEN (1) THEN TRUE END',
        'COALESCE(TRUE)','NULLIF(TRUE)','NULLIF(TRUE,FALSE,TRUE)'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN ' || q || ' AS v') AS r(v boolean);
            RAISE EXCEPTION 'accepted malformed CASE %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    -- §20.3–4. One name is used at several levels of the CASE tree.
    q := 'RETURN CASE $x WHEN IS NULL THEN 0 WHEN > 4 THEN $x ELSE 1 END AS v,
                 SESSION_USER AS principal';
    FOREACH args SLICE 1 IN ARRAY ARRAY[
        ARRAY[ROW('x',gql.pack_exact_scalar(7))::gql.parameter],
        ARRAY[ROW('x',gql.pack_exact_scalar(9))::gql.parameter]
    ] LOOP
        SELECT * INTO STRICT rec FROM gql.request(q,args) AS t(v numeric,principal text);
        ASSERT rec.v=(gql.unpack_numeric_scalar((args[1]).value)).exact AND rec.principal=SESSION_USER;
    END LOOP;
END $case_types$;
DROP FUNCTION pg_temp.check_coalesce_types();

-- A dynamic property does not erase the promotions between static members.
SELECT gql.request('CREATE GRAPH type_resolution ANY');
SELECT gql.request('SESSION SET GRAPH type_resolution');
WITH ids AS (INSERT INTO type_resolution._ids(kind) VALUES ('n') RETURNING id)
INSERT INTO type_resolution.nodes(id, labels, properties)
SELECT id, ARRAY['X'], gql.pack_property_map(ARRAY['i','f','s','b','d'], ARRAY[
    gql.pack_property_scalar(7), gql.pack_property_scalar(1::float8),
    gql.pack_property_scalar(decode('6162','hex')), gql.pack_property_scalar(true),
    gql.pack_property_scalar(7.250::numeric)]) FROM ids;

DO $$
DECLARE
    expr text;
    hit boolean;
BEGIN
    FOR expr IN VALUES
        ('[1,2e0,n.f] IS TYPED LIST<FLOAT>'), ('[n.i,n.f] IS TYPED LIST<INT | FLOAT>'),
        ('[n.i,n.f] IS NOT TYPED LIST<INT> | LIST<FLOAT>'), ('[n] IS TYPED LIST<NODE>'),
        ('{i:n.f}.i IS TYPED FLOAT'), ('{k:{i:n.f}}.k.i IS NOT TYPED INT'),
        ('{k:[n.f]}.k IS TYPED LIST<FLOAT>'), ('{s:n.s}.s IS TYPED STRING'),
        ('COALESCE([n.i],[n.f]) IS TYPED LIST<INT>'),
        ('CASE WHEN TRUE THEN [n.f] ELSE [n.i] END IS TYPED LIST<FLOAT>')
    LOOP
        SELECT v INTO STRICT hit FROM gql.request('MATCH (n:X) RETURN ' || expr || ' AS v') AS q(v boolean);
        ASSERT hit IS TRUE, expr;
    END LOOP;
    ASSERT (SELECT a = '[7,1,"ab",true,null]'::jsonb AND b = '{"x":7,"y":"ab"}'::jsonb
               AND c = '[8,"ab"]'::jsonb AND d = '1'::jsonb AND s.exact = 7
        FROM gql.request($gql$MATCH (n:X) RETURN [n.i,n.f,n.s,n.b,n.m] AS a,
            {x:n.i,y:n.s} AS b, [n.i+1,n.s] AS c, CASE WHEN TRUE THEN 1 ELSE 'a' END AS d,
            CASE WHEN TRUE THEN n.i ELSE 'a' END AS e$gql$)
            AS q(a jsonb,b jsonb,c jsonb,d jsonb,e gql.property_scalar),
            LATERAL gql.unpack_numeric_scalar(e) AS s);
END $$;
CREATE FUNCTION pg_temp.check_type_bases() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_type_bases' LANGUAGE C STRICT;
DO $type_bases$
DECLARE
    r record;
    item record;
    i int;
    j int;
    t text;
    q text;
    operands constant text[] := ARRAY['n.b','n.i','n.f','n.s','n','e','n.m'];
    targets constant text[] := ARRAY['BOOLEAN','INT','FLOAT','STRING','NODE','EDGE'];
    prefix constant text := 'MATCH (n:X), ()-[e:L]->() RETURN ';
BEGIN
    ASSERT pg_temp.check_type_bases();
    PERFORM gql.request('INSERT (:A)-[:L]->(:B)');
    -- The exact component covers both tags without rescaling their data.
    ASSERT (SELECT a AND b AND c AND u.exact=7.25 AND scale(u.exact)=3
            FROM gql.request('MATCH (n:X) RETURN n.i IS TYPED DECIMAL(147455,16383) AS a,
                n.d IS TYPED DECIMAL(147455,16383) AS b, n.d IS NOT TYPED INT AS c, n.d AS d')
                 AS rowval(a boolean,b boolean,c boolean,d gql.property_scalar),
                 LATERAL gql.unpack_numeric_scalar(rowval.d) AS u);
    -- Each material value belongs to exactly one of these disjoint bases.
    -- An absent property belongs to all and only their nullable variants.
    FOR i IN 1..cardinality(operands) LOOP
        FOR j IN 1..cardinality(targets) LOOP
            q := prefix || format('%1$s IS TYPED %2$s AS a, %1$s IS TYPED %2$s NOT NULL AS b',
                                  operands[i], targets[j]);
            SELECT * INTO STRICT r FROM gql.request(q) AS res(a boolean,b boolean);
            ASSERT r.a = (i=j OR i=7) AND r.b = (i=j), q;
        END LOOP;
        q := prefix || format('%1$s IS TYPED ANY PROPERTY VALUE AS a, %1$s IS TYPED PROPERTY VALUE NOT NULL AS b,
                               %1$s IS TYPED ANY AS c, %1$s IS TYPED ANY NOT NULL AS d',operands[i]);
        SELECT * INTO STRICT r FROM gql.request(q) AS res(a boolean,b boolean,c boolean,d boolean);
        ASSERT r.a = (i<=4 OR i=7) AND r.b = (i<=4) AND r.c AND r.d = (i<>7), q;
    END LOOP;
    FOR item IN VALUES ('NODE',true), ('VERTEX',true), ('ANY NODE',true), ('ANY VERTEX',true),
                       ('EDGE',false), ('RELATIONSHIP',false), ('ANY EDGE',false), ('ANY RELATIONSHIP',false)
    LOOP
        t := item.column1;
        q := prefix || format('n IS TYPED %1$s NOT NULL AS a, e IS TYPED %1$s NOT NULL AS b,
                               NULL IS TYPED %1$s AS c, NULL IS NOT TYPED %1$s NOT NULL AS d',t);
        SELECT * INTO STRICT r FROM gql.request(q) AS res(a boolean,b boolean,c boolean,d boolean);
        ASSERT r.a = item.column2 AND r.b <> item.column2 AND r.c AND r.d, q;
    END LOOP;
    FOREACH t IN ARRAY ARRAY[
        'n IS TYPED NODE | EDGE', 'e IS TYPED ANY<EDGE | VERTEX>',
        'n IS NOT TYPED EDGE | STRING', 'e IS NOT TYPED NODE | STRING',
        '{n:n,e:e} IS TYPED RECORD {e EDGE,n ANY VERTEX}',
        '{e:e,n:n} IS TYPED RECORD {n NODE,e ANY RELATIONSHIP} NOT NULL',
        'NULL IS TYPED RECORD {n NODE NOT NULL}',
        'NULL IS NOT TYPED RECORD {n NODE} NOT NULL',
        '{n:NULL} IS NOT TYPED RECORD {n NODE NOT NULL}',
        '{n:NULL} IS TYPED RECORD {n NODE} NOT NULL',
        '[e,n] IS TYPED LIST<NODE | EDGE>',
        'n.f IS NOT TYPED INT | BOOLEAN | STRING',
        'n.i IS NOT TYPED FLOAT | BOOLEAN | STRING'
    ] LOOP
        q := prefix || t || ' AS v';
        ASSERT (SELECT v FROM gql.request(q) AS res(v boolean)), q;
    END LOOP;
END $type_bases$;
DROP FUNCTION pg_temp.check_type_bases();

-- §4.12.6 D1-2 and §4.14.1 D3. Membership in FLOAT32 is
-- lossless, unlike a possibly rounded assignment to that type.
CREATE FUNCTION pg_temp.material_type(gql.property_scalar) RETURNS text
AS '$libdir/pg_gql','pg_gql_test_material_scalar_type' LANGUAGE C STRICT;
DO $material_scalar_types$
DECLARE
    f record;
    b record;
    r record;
    args gql.parameter[];
    frame gql.property_scalar;
    q text;
    expected text;
BEGIN
    FOREACH frame IN ARRAY ARRAY[gql.pack_property_scalar(true),gql.pack_property_scalar(false)] LOOP
        ASSERT pg_temp.material_type(frame)='BOOLEAN';
    END LOOP;
    FOR f IN SELECT * FROM (VALUES
        (0::float8,true),('-0'::float8,true),(1,true),(-1,true),
        (16777215,true),(16777216,true),(16777217,false),(16777218,true),
        (0.1,false),(0.5,true),(power(2::float8,-149),true),(power(2::float8,-150),false),
        (power(2::float8,-126),true),(power(2::float8,-126)-power(2::float8,-149),true),
        ((power(2::float8,24)-1)*power(2::float8,104),true),
        (power(2::float8,128),false),('5e-324'::float8,false),('1.7976931348623157e308'::float8,false)
    ) a(x,narrow) LOOP
        frame:=gql.pack_property_scalar(f.x);
        expected:=CASE WHEN f.narrow THEN 'FLOAT32' ELSE 'FLOAT64' END;
        ASSERT pg_temp.material_type(frame)=expected,f.x;
        ASSERT pg_temp.material_type(gql.pack_property_scalar(-f.x))=expected,f.x;
        ASSERT gql._scalar_is_typed(frame,0,ARRAY[6,0,32])=f.narrow;
    END LOOP;
    FOR b IN SELECT * FROM (VALUES
        (''::bytea,0), (decode('00','hex'),1), (decode('610062','hex'),3),
        (decode('c3a9','hex'),1), (decode('65cc81','hex'),2), (decode('f09f8e91','hex'),1),
        (convert_to(repeat('a',131072),'UTF8'),131072)
    ) a(raw,n) LOOP
        frame:=gql.pack_property_scalar(b.raw);
        ASSERT pg_temp.material_type(frame)=format('STRING(0,%s)',greatest(1,b.n));
        ASSERT gql._scalar_is_typed(frame,0,ARRAY[4,b.n,greatest(1,b.n)]);
    END LOOP;
    SELECT ARRAY[ROW('r',gql.pack_node_reference('type_resolution',id))::gql.parameter]
    INTO STRICT args FROM type_resolution.nodes WHERE 'X'=ANY(labels);
    FOR r IN SELECT * FROM (VALUES
        ('i','DECIMAL(1,0)'),('d','DECIMAL(3,2)'),('f','FLOAT32'),
        ('s','STRING(0,2)'),('b','BOOLEAN'),('missing',NULL)
    ) a(k,want) LOOP
        FOREACH q IN ARRAY ARRAY[
            'RETURN $r.'||r.k||' AS v',
            'RETURN CASE WHEN TRUE THEN $r.'||r.k||' ELSE $r.i END AS v',
            'RETURN COALESCE($r.'||r.k||',$r.missing) AS v',
            'RETURN $r.'||r.k||' AS u NEXT RETURN u AS v'
        ] LOOP
            ASSERT ARRAY(SELECT feature_id::text FROM gql.flag(q))=
                array_fill('GQ20'::text,ARRAY[regexp_count(q,' NEXT ')]),q;
            ASSERT ARRAY(SELECT feature_id::text FROM gql.flag(q,'type_resolution'))=
                array_fill('GQ20'::text,ARRAY[regexp_count(q,' NEXT ')]),q;
            SELECT x INTO STRICT frame FROM gql.request(q,args) t(x gql.property_scalar);
            ASSERT pg_temp.material_type(frame) IS NOT DISTINCT FROM r.want,q;
        END LOOP;
    END LOOP;
END $material_scalar_types$;
DROP FUNCTION pg_temp.material_type(gql.property_scalar);

-- §4.3.6 D20, D24. One material record can belong to all four
-- closed record types. Their common reference contributes no ordering
-- direction; the other components force a cycle under §22.20 SR5.
CREATE FUNCTION pg_temp.check_element_cycle(boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_common_record_cycle' LANGUAGE C STRICT;
DO $join_record_candidates$
DECLARE
    k text;
    extra text;
    q text;
BEGIN
    FOREACH k IN ARRAY ARRAY['NODE','EDGE'] LOOP
        FOREACH extra IN ARRAY ARRAY['INT32 NOT NULL | STRING(3) NOT NULL','INT64 NOT NULL',
                                      'INT128 NOT NULL | STRING(1) NOT NULL','STRING(2) NOT NULL'] LOOP
            q:=format('MATCH (n:A)-[e:L]->(:B) RETURN {v:%s} IS TYPED
                RECORD{v ANY<%s NOT NULL | %s>} NOT NULL AS ok',
                CASE WHEN k='NODE' THEN 'n' ELSE 'e' END,k,extra);
            ASSERT (SELECT ok FROM gql.request(q) t(ok boolean)),q;
        END LOOP;
        BEGIN
            PERFORM pg_temp.check_element_cycle(k='NODE');
            RAISE EXCEPTION 'ordered a cyclic % record family',k;
        EXCEPTION WHEN feature_not_supported THEN
            ASSERT SQLERRM LIKE '%no consistent pairwise precedence order%';
        END;
    END LOOP;
END $join_record_candidates$;
DROP FUNCTION pg_temp.check_element_cycle(boolean);
-- §§4.14.4 and 20.7. Distinguish a static type error from a reached
-- dynamic mismatch, including unselected WHEN and result expressions.
-- §§20.7 and 20.9. The physical carrier of a NEXT column does not
-- determine its declared scale. Check both selected and skipped arms.
DO $choice_scales$
DECLARE
    item record;
    actual numeric;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('RETURN 1.20 AS a NEXT RETURN AVG(a) AS v',1.20,21),
        ('RETURN 1.20 AS a NEXT RETURN a AS b NEXT RETURN AVG(b) AS v',1.20,21),
        ('RETURN 1.20 AS a NEXT RETURN SUM(a) AS v',1.20,2),
        ('RETURN 1.20 AS a NEXT RETURN COALESCE(2,a) AS v',2,2),
        ('RETURN 1.20 AS a NEXT RETURN CASE WHEN TRUE THEN 2 ELSE a END AS v',2,2),
        ('RETURN 1.20 AS a NEXT RETURN CASE 1 WHEN 1 THEN 2 ELSE a END AS v',2,2),
        ('RETURN 1.20 AS a NEXT RETURN AVG(COALESCE(2,a)) AS v',2,21),
        ('RETURN 1.20 AS a NEXT RETURN AVG(NULLIF(a,2)) AS v',1.20,21),
        ('RETURN 1.20 AS a NEXT RETURN AVG((a+1)*2.00) AS v',4.4,23),
        ('RETURN 1.20 AS a NEXT RETURN AVG(a) AS b NEXT RETURN AVG(b) AS v',1.20,40),
        ('RETURN 1.20 AS a NEXT RETURN a+2.345 AS b NEXT RETURN AVG(b) AS v',3.545,22),
        ('RETURN 1.20 AS a NEXT RETURN COALESCE(a,2.345) AS b NEXT RETURN AVG(b) AS v',1.2,22),
        ('RETURN 1.20 AS a NEXT RETURN MIN(a) AS b NEXT RETURN AVG(b) AS v',1.20,21),
        ('RETURN MAX(1.20) AS a NEXT RETURN COALESCE(1,a) AS v',1,2),
        ('RETURN AVG(1.20) AS a NEXT RETURN COALESCE(2,a) AS v',2,21),
        ('RETURN SUM(1.20) AS a NEXT RETURN AVG(a) AS v',1.20,21),
        ('RETURN COUNT(*) AS a NEXT RETURN AVG(a) AS v',1,19),
        ('RETURN CAST(1.20 AS DECIMAL(6,3)) AS a NEXT RETURN AVG(a) AS v',1.20,22),
        ('RETURN 1.20 AS a NEXT RETURN AVG(1) AS v',1,19)
    ) t(src,expected,digits)
    LOOP
        SELECT v INTO STRICT actual FROM gql.request(item.src) t(v numeric);
        ASSERT actual = item.expected AND scale(actual) = item.digits, item.src;
    END LOOP;
    ASSERT (SELECT v = '2'::jsonb AND scale(v::numeric) = 2 FROM gql.request(
        'RETURN 1.20 AS a NEXT RETURN COALESCE(2,a) AS v') t(v jsonb));
    ASSERT (SELECT x = 1.20 AND y = 1.20 AND z = 1.20 FROM gql.request(
        'RETURN 1.20 AS a NEXT RETURN COALESCE(a,2e0) AS x,
            CASE WHEN TRUE THEN a ELSE 2e0 END AS y,COALESCE(NULL,a,2e0) AS z')
        t(x float8,y float8,z float8));
    ASSERT (SELECT x = '1.20'::jsonb AND scale(x::numeric) = 2 AND y = '1'::jsonb FROM gql.request(
        'RETURN 1.20 AS a NEXT RETURN COALESCE(a,TRUE,2e0) AS x,COALESCE(1,TRUE,a) AS y') t(x jsonb,y jsonb));
    ASSERT (SELECT count(*) = 2 AND min(scale(v)) = 22 AND max(scale(v)) = 22 AND sum(v) = 3
        FROM gql.request('RETURN 1.0 AS a UNION ALL RETURN 2.000 AS a NEXT RETURN AVG(a) AS v') t(v numeric));
END $choice_scales$;

-- §20.9 SR 6 and 8 d). The field of a known record can be numeric
-- even when its SQL transport is JSONB. Do not sample an open field.
DO $aggregate_fields$
DECLARE
    q text;
    item record;
BEGIN
    FOR item IN VALUES
        ('RETURN SUM({x:1.20}.x) AS s, AVG({x:1.20}.x) AS a',1.20,2),
        ('RETURN {x:1.20} AS r NEXT RETURN SUM(r.x) AS s, AVG(r.x) AS a',1.20,2),
        ('RETURN {x:1.20} AS r NEXT RETURN SUM(COALESCE(r.x,1)) AS s,
            AVG(COALESCE(r.x,1)) AS a',1.20,2),
        ('MATCH (n:X) RETURN {x:CAST(n.i AS INT8)} AS r NEXT RETURN SUM(r.x) AS s,
            AVG(DISTINCT r.x) AS a',7,0),
        ('MATCH (n:X) RETURN {x:CAST(n.d AS DECIMAL(6,4)),other:n.f} AS r NEXT
            RETURN SUM(DISTINCT r.x) AS s, AVG(r.x) AS a',7.25,4),
        ('MATCH (n:X) RETURN {x:CAST(n.d AS DECIMAL(6,4))} AS r NEXT YIELD r AS z
            RETURN SUM(z.x) AS s, AVG(z.x) AS a GROUP BY ()',7.25,4),
        ('MATCH (n:X) RETURN {x:CASE WHEN n.b THEN 1.20 ELSE 1.345 END} AS r NEXT
            RETURN SUM(r.x) AS s, AVG(r.x) AS a',1.20,3),
        ('MATCH (n:X) RETURN SUM({x:CAST(n.d AS DECIMAL(6,3))}.x) AS s,
            AVG({x:CAST(n.d AS DECIMAL(6,3))}.x) AS a',7.25,3)
    LOOP
        ASSERT (SELECT s=item.column2 AND a=s AND scale(s)=item.column3 AND scale(a)=item.column3+19
            FROM gql.request(item.column1) t(s numeric,a numeric)),item.column1;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'MATCH (n:X) RETURN {x:CAST(n.f AS FLOAT)} AS r NEXT RETURN SUM(r.x) AS s,AVG(r.x) AS a',
        'MATCH (n:X) RETURN SUM({x:n.f+0E0}.x) AS s,AVG({x:n.f+0E0}.x) AS a'
    ] LOOP
        ASSERT (SELECT s=1 AND a=1 FROM gql.request(q) t(s float8,a float8)),q;
    END LOOP;
    q := 'RETURN {x:1.20} AS r UNION ALL RETURN {x:1.345} AS r NEXT
          RETURN SUM(r.x) AS s,AVG(r.x) AS a';
    ASSERT (SELECT count(*)=2 AND sum(s)=2.545 AND bool_and(s=a AND scale(s)=3 AND scale(a)=22)
            FROM gql.request(q) t(s numeric,a numeric)),q;
    q := 'RETURN {x:1.20} AS r UNION ALL RETURN {x:1.200} AS r NEXT
          RETURN SUM(DISTINCT r.x) AS s,AVG(DISTINCT r.x) AS a GROUP BY ()';
    ASSERT (SELECT s=1.2 AND s=a AND scale(s)=3 AND scale(a)=22
            FROM gql.request(q) t(s numeric,a numeric)),q;
    ASSERT (SELECT v=1.2 AND scale(v)=40 FROM gql.request(
        'RETURN AVG({x:{y:1.20}}.x.y) AS m NEXT RETURN AVG(m) AS v') t(v numeric));
    ASSERT (SELECT s IS NULL AND a IS NULL FROM gql.request(
        'RETURN {x:CAST(NULL AS DECIMAL(6,3))} AS r NEXT RETURN SUM(r.x) AS s,AVG(r.x) AS a')
        t(s numeric,a numeric));
    -- Rejected statically even on empty input. The second expression
    -- has a numeric material value but lacks a declared numeric type.
    FOREACH q IN ARRAY ARRAY[
        'MATCH (n:Missing) RETURN {x:TRUE} AS r NEXT RETURN SUM(r.x) AS v',
        'MATCH (n:X) RETURN {x:n.d} AS r NEXT RETURN AVG(r.x) AS v',
        'MATCH (n:X) RETURN SUM({x:n.i}.x) AS v'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) t(v numeric);
            RAISE EXCEPTION 'unexpected aggregate operand %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
END $aggregate_fields$;

-- §4.14.4.2–3. Alias the operand in another statement before the
-- generated test. The failing operator must be reached to raise 22G03.
DO $choice_operands$
DECLARE
    prefix constant text := 'MATCH (n:X) RETURN n.i AS a,n.s AS b,n.m AS m NEXT RETURN ';
    expr text;
    detail text;
BEGIN
    FOREACH expr IN ARRAY ARRAY[
        'CASE a WHEN IS NULL, 7 THEN TRUE END',
        'CASE WHEN a+1>1 THEN TRUE ELSE FALSE END',
        'CASE WHEN a=7 THEN TRUE ELSE a+b>1 END',
        'COALESCE(a,1,2e0) IS TYPED INT',
        'COALESCE(1,a,2e0) IS TYPED INT',
        'COALESCE(m,1,2e0) IS TYPED FLOAT'
    ] LOOP
        ASSERT (SELECT v FROM gql.request(prefix || expr || ' AS v') t(v boolean)),expr;
    END LOOP;
    FOREACH expr IN ARRAY ARRAY[
        'CASE WHEN a THEN TRUE ELSE FALSE END',
        'CASE WHEN a+b>1 THEN TRUE ELSE FALSE END',
        'CASE WHEN b+a>1 THEN TRUE ELSE FALSE END',
        'CASE WHEN a=8 THEN TRUE ELSE a+b>1 END'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(prefix || expr || ' AS v') t(v boolean);
            RAISE EXCEPTION 'accepted incompatible alias in %',expr;
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid value type',expr;
        END;
        ROLLBACK;
    END LOOP;
END $choice_operands$;

DO $dynamic_cases$
DECLARE
    q text;
    prefix constant text := 'MATCH (n:X) RETURN ';
    detail text;
    r record;
BEGIN
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN n.b THEN TRUE ELSE FALSE END',
        'CASE WHEN n.m THEN FALSE ELSE TRUE END',
        'CASE n.i WHEN IS NULL, <5, 7 THEN TRUE ELSE FALSE END',
        'CASE n.s WHEN IS NORMALIZED THEN TRUE ELSE FALSE END',
        'CASE n.m WHEN IS NULL THEN TRUE ELSE FALSE END',
        'CASE n WHEN IS NULL, n THEN TRUE ELSE FALSE END',
        'CASE WHEN n.b THEN TRUE WHEN n.s THEN FALSE ELSE FALSE END',
        'CASE WHEN n.b THEN TRUE ELSE n.s+1 = 1 END',
        'CASE WHEN n.i+n.f=8e0 AND n.f+n.i=8e0 THEN TRUE END',
        'CASE WHEN n.d+n.i=14.25 AND n.s||n.s=''abab'' THEN TRUE END',
        'CASE WHEN n.m+n.i IS NULL THEN TRUE END',
        'COALESCE(1,n.s,2e0) IS TYPED INT',
        'COALESCE(1,2e0,n.s) IS TYPED INT',
        'COALESCE(n.m,1,2e0) IS TYPED FLOAT'
    ] LOOP
        ASSERT (SELECT v FROM gql.request(prefix || q || ' AS v') AS t(v boolean)),q;
    END LOOP;
    SELECT * INTO STRICT r FROM gql.request(prefix ||
        'COALESCE(n.m,1,2e0) AS a, COALESCE(1,n.s,2e0) AS b, COALESCE(n.m,1,2.00) AS c')
        AS t(a gql.property_scalar,b gql.property_scalar,c gql.property_scalar);
    ASSERT gql.property_scalar_send(r.a)=gql.property_scalar_send(gql.pack_property_scalar(1::float8));
    ASSERT (gql.unpack_numeric_scalar(r.b)).exact=1 AND scale((gql.unpack_numeric_scalar(r.b)).exact)=0;
    ASSERT (gql.unpack_numeric_scalar(r.c)).exact=1 AND scale((gql.unpack_numeric_scalar(r.c)).exact)=2;
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN n.s THEN TRUE ELSE FALSE END',
        'CASE n.i WHEN IS NORMALIZED THEN TRUE ELSE FALSE END',
        'CASE WHEN n.s+1=1 THEN TRUE ELSE FALSE END',
        'CASE WHEN n.i+n.s=1 THEN TRUE ELSE FALSE END',
        'CASE WHEN n.s+n.i=1 THEN TRUE ELSE FALSE END',
        'CASE WHEN n.i||n.s=''abc'' THEN TRUE ELSE FALSE END',
        'CASE WHEN n.b THEN n.m||n.i IS NULL ELSE FALSE END'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(prefix || q || ' AS v') AS t(v boolean);
            RAISE EXCEPTION 'dynamic type mismatch was masked for %',q;
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid value type',q;
        END;
        ROLLBACK;
    END LOOP;
    ASSERT (SELECT v FROM gql.request('MATCH (a)-[e:L]->(b)
        RETURN CASE e WHEN IS NULL, e THEN TRUE ELSE FALSE END AS v') AS t(v boolean));
    BEGIN
        PERFORM FROM gql.request('MATCH (a)-[e:L]->(b)
            RETURN CASE e WHEN IS NULL, a THEN TRUE ELSE FALSE END AS v') AS t(v boolean);
        RAISE EXCEPTION 'compared node and edge in a simple CASE';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
END $dynamic_cases$;

-- §20.7 and §22.18. Keep a STRING carrying U+0000 in the same
-- typed frame as the other scalar partitions of a short CASE.
DO $framed_case_projection$
DECLARE
    q text;
    upper_nul constant bytea := gql.property_scalar_send(gql.pack_property_scalar(decode('410042','hex')));
BEGIN
    FOREACH q IN ARRAY ARRAY[
        $gql$RETURN CASE WHEN FALSE THEN 1+1 ELSE UPPER('a\u0000b') END AS v$gql$,
        $gql$RETURN CASE 0 WHEN 1 THEN 1+1 ELSE UPPER('a\u0000b') END AS v$gql$,
        $gql$RETURN CASE WHEN TRUE THEN UPPER('a\u0000b') WHEN TRUE THEN 1/0 END AS v$gql$,
        $gql$RETURN CASE WHEN FALSE THEN 'other' ELSE UPPER('a\u0000b') END AS v$gql$
    ] LOOP
        ASSERT (SELECT gql.property_scalar_send(v)=upper_nul
                FROM gql.request(q) t(v gql.property_scalar)), q;
    END LOOP;

    q := $gql$RETURN CASE 1 WHEN 1 THEN 1+1 WHEN 0 THEN 0.00 ELSE 'a\u0000b' END AS v$gql$;
    ASSERT (SELECT scale((gql.unpack_numeric_scalar(v)).exact)=2
                   AND (gql.unpack_numeric_scalar(v)).exact=2
            FROM gql.request(q) t(v gql.property_scalar));
    q := $gql$RETURN CASE WHEN TRUE THEN 1+1 WHEN FALSE THEN 0e0 ELSE 'a\u0000b' END AS x
              NEXT RETURN x IS TYPED FLOAT AS v$gql$;
    ASSERT (SELECT v IS TRUE FROM gql.request(q) t(v boolean));
    ASSERT (SELECT v IS FALSE FROM gql.request(replace(q, 'WHEN TRUE THEN', 'WHEN FALSE THEN')) t(v boolean));
    q := $gql$RETURN CASE WHEN TRUE THEN -0e0 ELSE 'a\u0000b' END AS x NEXT RETURN x AS v$gql$;
    ASSERT (SELECT float8send((gql.unpack_numeric_scalar(v)).approximate)=decode('8000000000000000','hex')
            FROM gql.request(q) t(v gql.property_scalar));

    q := $gql$RETURN CASE WHEN TRUE THEN 1/0 WHEN TRUE THEN UPPER('a\u0000b') END AS v$gql$;
    BEGIN
        PERFORM FROM gql.request(q) t(v gql.property_scalar);
        RAISE EXCEPTION 'expected division by zero in the selected CASE arm';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;

    q := $gql$RETURN CASE WHEN FALSE THEN 1+1 ELSE UPPER('last') END AS v$gql$;
    ASSERT (SELECT v='"LAST"'::jsonb FROM gql.request(q) t(v jsonb));
    q := replace(q, 'last', $gql$a\u0000b$gql$);
    BEGIN
        PERFORM FROM gql.request(q) t(v jsonb);
        RAISE EXCEPTION 'a CASE with a framed string must declare its binary result carrier';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ROLLBACK;
    q := $gql$MATCH (n:X) RETURN CASE WHEN n.b THEN n.i ELSE UPPER('a\u0000b') END AS v$gql$;
    ASSERT (SELECT (gql.unpack_numeric_scalar(v)).exact=7 FROM gql.request(q) t(v gql.property_scalar));
    ASSERT (SELECT gql.property_scalar_send(v)=upper_nul
            FROM gql.request(replace(q, 'WHEN n.b', 'WHEN NOT n.b')) t(v gql.property_scalar));
END $framed_case_projection$;

-- §§4.14.4.2-3 and 20.21. A record field used as a dynamic operand
-- keeps the same tag, candidate and error behavior as the property.
DO $strict_candidates$
DECLARE
    operand text;
    template text;
    q text;
    detail text;
    prefix constant text := 'MATCH (n:X) RETURN ';
    r record;
BEGIN
    FOREACH operand IN ARRAY ARRAY[
        'n.s*n.i','n.i*n.s','n.i/n.b','n.b/n.f','n.i+n.s','n.f-n.b',
        'n.i*n.f*n.s','n.d*n.f/ -n.s','n.f+COALESCE(n.m,n.s)',
        'n.i*CASE WHEN n.b THEN n.s ELSE n.i END',
        'n.m||n.i','n.i||n.m','n.s IS TRUE','n.i IS NORMALIZED'
    ] LOOP
        FOREACH template IN ARRAY ARRAY[
            'MATCH (n:X) RETURN (%s) IS NULL AS v',
            'MATCH (n:X) WHERE (%s) IS NULL RETURN TRUE AS v',
            'MATCH (n:X) RETURN EXISTS { MATCH (n:X) WHERE (%s) IS NULL } AS v',
            'MATCH (n:X) RETURN CASE '||repeat('WHEN FALSE THEN TRUE ',520)||
                'WHEN (%s) IS NULL THEN TRUE ELSE FALSE END AS v'
        ] LOOP
            q := format(template,operand);
            BEGIN
                PERFORM FROM gql.request(q) t(v boolean);
                RAISE EXCEPTION 'missing strict cast for %',operand;
            EXCEPTION WHEN SQLSTATE '22G03' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT detail = 'Status: error: data exception - invalid value type',operand;
            END;
            ROLLBACK;
        END LOOP;
        q := prefix||'CASE WHEN n.b THEN TRUE ELSE ('||operand||') IS NULL END AS v';
        ASSERT (SELECT v FROM gql.request(q) t(v boolean)),operand;
    END LOOP;
    FOREACH operand IN ARRAY ARRAY['*n.f*n.s','/n.b*n.f','+n.f+n.s','+n.s*n.f'] LOOP
        q := prefix||'1'||repeat(operand,520)||' IS NULL AS v';
        BEGIN
            PERFORM FROM gql.request(q) t(v boolean);
            RAISE EXCEPTION 'missing replay type test for %',operand;
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid value type',operand;
        END;
        ROLLBACK;
    END LOOP;
    FOREACH operand IN ARRAY ARRAY['n.s+n.m','1/0+n.m','1/n.i*n.m','n.m/0',
        'n.m+n.s','n.s*n.m','n.m/n.b','{x:n.s}.x*n.m','n.m+{x:n.s}.x','{y:{x:n.b}}.y.x/n.m',
        '1'||repeat('+n.s+n.m',520),'1'||repeat('+n.b/n.i+n.m',520),
        '1'||repeat('*n.i*n.m',520)] LOOP
        ASSERT (SELECT v FROM gql.request(prefix||operand||' IS NULL AS v') t(v boolean)),operand;
    END LOOP;
    -- User bindings that resemble SQL implementation names do not
    -- capture an implicit test or alter the other operand's type.
    q := 'MATCH (numeric_guard:X),(numeric_primaries:X)
          RETURN numeric_guard.b IS TRUE AS v, numeric_primaries.s IS NORMALIZED AS w,
                 numeric_guard.i*numeric_primaries.d=5075e-2 AS p,
                 numeric_primaries.f+numeric_guard.d=8.25e0 AS q';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
    SELECT * INTO STRICT r FROM gql.request(q) t(v bool,w bool,p bool,q bool);
    ASSERT r.v AND r.w AND r.p AND r.q;
    q := 'MATCH (n:X) RETURN n.s AS p1,n.m AS ready NEXT RETURN p1 * COALESCE(ready,1) IS NULL AS v';
    BEGIN
        PERFORM FROM gql.request(q) t(v boolean);
        RAISE EXCEPTION 'missing type test on NEXT columns';
    EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
    END;
    ROLLBACK;
    FOREACH operand IN ARRAY ARRAY['{x:n.f}.x','{a:n.i,b:{x:n.f}}.b.x',
        '{x:CASE WHEN n.b THEN n.f ELSE n.i END}.x','{x:COALESCE(n.m,n.f)}.x'] LOOP
        q := format('MATCH (n:X) RETURN +%1$s IS TYPED FLOAT AS a,
            %1$s+n.i IS TYPED FLOAT AS b,n.i*%1$s IS TYPED FLOAT AS c,
            %1$s+9007199254740992=9007199254740992e0 AS d',operand);
        SELECT * INTO STRICT r FROM gql.request(q) t(a bool,b bool,c bool,d bool);
        ASSERT r.a AND r.b AND r.c AND r.d,operand;
    END LOOP;
    ASSERT (SELECT a AND b AND c FROM gql.request(
        'MATCH (n:X) RETURN {x:n.s}.x IS NORMALIZED AS a,
        {x:n.b}.x IS TRUE AS b,{x:n.m}.x IS UNKNOWN AS c') t(a bool,b bool,c bool));
    ASSERT (SELECT v='7' FROM gql.request(
        'MATCH (n:X) RETURN {x:n.i}.x AS y NEXT RETURN y AS v') t(v jsonb));
    FOREACH operand IN ARRAY ARRAY['{x:n.s}.x*1','{a:{x:n.b}}.a.x+1',
         '{x:n.i}.x IS TRUE','{x:n.f}.x IS NORMALIZED'] LOOP
        BEGIN
            PERFORM FROM gql.request(prefix||'('||operand||') IS NULL AS v') t(v boolean);
            RAISE EXCEPTION 'missing type check for field %',operand;
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid value type',operand;
        END;
        ROLLBACK;
    END LOOP;
END $strict_candidates$;

-- §§4.14.4.2–3. A selected scalar keeps its tag and is evaluated
-- once in each operand position, including in a wide condition.
SET client_min_messages = warning;
\set VERBOSITY sqlstate
\echo one reached dynamic operand
DO $strict_occurrences$
DECLARE
    q text := 'MATCH (n:X) RETURN (CASE WHEN EXISTS { RETURN COUNT(NULL) AS w }
        THEN n.i ELSE n.s END)+1=8 AS v';
BEGIN
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
    ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
    ASSERT (SELECT v FROM gql.request('MATCH (n:X) RETURN CASE WHEN FALSE THEN
        (CASE WHEN EXISTS { RETURN COUNT(NULL) AS w } THEN n.i ELSE n.s END)+1=8
        ELSE TRUE END AS v') t(v boolean));
END $strict_occurrences$;
-- §4.14.4.3 L1.2. Identical text still occupies two positions.
-- Each reached COUNT(NULL) emits one warning, regardless of the cast.
\echo repeated operands in open, mixed and explicitly typed products
DO $dynamic_repeated$
DECLARE
    arg text := '(CASE WHEN EXISTS { RETURN COUNT(NULL) AS w } THEN n.i ELSE n.s END)';
    typed text := '(CASE WHEN EXISTS { RETURN COUNT(NULL) AS w } THEN CAST(n.i AS INT) ELSE 0 END)';
    product text;
BEGIN
    FOREACH product IN ARRAY ARRAY[arg||'*'||arg,arg||'*'||typed,typed||'*'||typed] LOOP
        ASSERT (SELECT v FROM gql.request('MATCH (n:X) RETURN '||product||'=49 AS v') t(v boolean)),product;
    END LOOP;
END $dynamic_repeated$;
\echo two dynamic operands in each of two layouts
DO $strict_wide_occurrences$
DECLARE
    expression text := '(CASE WHEN EXISTS { RETURN COUNT(NULL) AS w } THEN n.i ELSE n.s END)+
        (CASE WHEN EXISTS { RETURN COUNT(NULL) AS w } THEN n.f ELSE n.s END)=8';
BEGIN
    ASSERT (SELECT v FROM gql.request('MATCH (n:X) RETURN '||expression||' AS v') t(v boolean));
    ASSERT (SELECT v FROM gql.request('MATCH (n:X) RETURN CASE '||repeat('WHEN FALSE THEN TRUE ',520)||
        'WHEN '||expression||' THEN TRUE ELSE FALSE END AS v') t(v boolean));
END $strict_wide_occurrences$;
\echo one reached dynamic operand in a child condition
DO $strict_child_occurrence$
BEGIN
    ASSERT (SELECT v FROM gql.request('MATCH (n:X) RETURN EXISTS { MATCH (:X)
        WHERE (CASE WHEN EXISTS { RETURN COUNT(NULL) AS w } THEN n.i ELSE n.s END)+1=8
        RETURN TRUE AS r } AS v') t(v boolean));
END $strict_child_occurrence$;
SET client_min_messages = error;
\set VERBOSITY default

-- Compare the selected type without using the optional value type
-- predicate. A FLOAT crosses 2^53+1 differently from an exact number.
DO $strict_contexts$
DECLARE
    choice record;
    expression text;
    q text;
BEGIN
    FOR choice IN SELECT * FROM (VALUES
        ('n.f', ARRAY[]::text[]),
        ('NULLIF(n.f,n.m)', ARRAY[]::text[]),
        ('COALESCE(n.m,n.f)', ARRAY[]::text[]),
        ('CASE WHEN n.b THEN n.f ELSE FALSE END', ARRAY[]::text[]),
        ('CASE WHEN n.b THEN 1e0 ELSE n.s END', ARRAY[]::text[]),
        ('CASE WHEN n.b THEN 1 WHEN FALSE THEN 0.5e0 ELSE FALSE END', ARRAY['GV65','GV67'])
    ) AS cases(operand, flags) LOOP
        expression := format('((%s)+9007199254740992)-9007199254740992=0',choice.operand);
        q := 'MATCH (n:X) RETURN '||expression||' AS v';
        ASSERT ARRAY(SELECT feature_id FROM gql.flag(q) ORDER BY feature_id) = ARRAY['GA04']||choice.flags,q;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=ARRAY[1],q;
        ASSERT (SELECT v FROM gql.request(q) t(v boolean)), q;
        q := 'MATCH (n:X) RETURN EXISTS { MATCH (:X) WHERE '||expression||' RETURN TRUE AS r } AS v';
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position,feature_id) =
            ARRAY['GA04@1','GA04@'||strpos(q,'MATCH (:X)')] ||
            ARRAY(SELECT f||'@'||strpos(q,'CASE') FROM unnest(choice.flags) f),q;
        ASSERT (SELECT v FROM gql.request(q) t(v boolean)), q;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'MATCH (n:X) RETURN COALESCE(n.m,n.s) AND TRUE AS v',
        'MATCH (n:X) WHERE COALESCE(n.m,n.s) RETURN TRUE AS v',
        'MATCH (n:X) RETURN CASE WHEN COALESCE(n.m,n.s) THEN TRUE ELSE FALSE END AS v',
        'MATCH (n:X) RETURN EXISTS { MATCH (:X) WHERE COALESCE(n.m,n.s) RETURN TRUE AS r } AS v'
    ] LOOP
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position,feature_id) =
            CASE WHEN starts_with(q,'MATCH (n:X) RETURN EXISTS')
                 THEN ARRAY['GA04@1','GA04@'||strpos(q,'MATCH (:X)')] ELSE ARRAY['GA04@1'] END,q;
        BEGIN
            PERFORM FROM gql.request(q) t(v boolean);
            RAISE EXCEPTION 'accepted a dynamic string as a Boolean operand in %',q;
        EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
END $strict_contexts$;

-- Dynamic fields must not become exact numbers just because JSONB
-- would spell a FLOAT identically. NEXT and YIELD are extensions of
-- the minimum profile. Keep the final SQL carriers compatible.
DO $intermediate_fields$
DECLARE
    q text;
    item text;
    r record;
BEGIN
    FOREACH item IN ARRAY ARRAY['n.f','COALESCE(n.m,n.f)',
            'CASE WHEN n.b THEN n.f ELSE n.i END'] LOOP
        q := format('MATCH (n:X) RETURN {x:%1$s}.x AS x,
            {x:%1$s,i:n.i,b:n.b,s:n.s,m:n.m} AS y
            NEXT YIELD y AS rec,x AS val RETURN rec AS z,val AS a
            NEXT RETURN z.x IS TYPED FLOAT AS f,z.x IS TYPED INT AS i,
                a IS TYPED FLOAT AS af, a IS TYPED INT AS ai,
                z.b IS TRUE AS b,z.m IS UNKNOWN AS m,z.s IS NORMALIZED AS s,
                z.x+9007199254740992=9007199254740992e0 AS rounded,
                a+9007199254740992=9007199254740992e0 AS rounded2,
                z IS TYPED RECORD {x FLOAT,s STRING,i INT,b BOOL,m STRING} AS shape',item);
        SELECT * INTO STRICT r FROM gql.request(q) t(f bool,i bool,af bool,ai bool,b bool,m bool,s bool,
            rounded bool,rounded2 bool,shape bool);
        ASSERT r.f AND NOT r.i AND r.af AND NOT r.ai AND r.b AND r.m AND r.s
            AND r.rounded AND r.rounded2 AND r.shape,q;
    END LOOP;
    q := 'MATCH (n:X) RETURN {n:n.i,x:n.f,m:n.m,s:n.s} AS rec,{x:n.f}.x AS v
          NEXT RETURN rec AS j,rec.x AS f,v AS raw,v+1 AS a,ABS(rec.x) AS b,
             COALESCE(rec.x,1) AS y,rec.s||rec.s AS s,UPPER(rec.s) AS up,
             CAST(rec.x AS FLOAT) AS d,rec.absent IS NULL AS missing';
    SELECT * INTO STRICT r FROM gql.request(q) t(j jsonb,f jsonb,raw jsonb,a numeric,b numeric,y jsonb,
        s text,up text,d float8,missing bool);
    ASSERT r.j='{"x":1,"n":7,"m":null,"s":"ab"}' AND r.f='1' AND r.raw='1'
        AND r.a=2 AND r.b=1 AND r.y='1' AND r.s='abab' AND r.up='AB' AND r.d=1 AND r.missing;
    q := 'MATCH (n:X) RETURN {a:7,b:{x:n.f,s:n.s,m:n.m},v:n.f} AS y,[n.i,n.f] AS z
         NEXT RETURN y IS TYPED RECORD {v FLOAT,a INT,b RECORD {x FLOAT,s STRING,m INT}} AS a,
            y.b IS TYPED RECORD {s STRING,m STRING,x FLOAT} AS b,
            y.b IS TYPED RECORD {s STRING,m STRING,x INT} AS c,
            y.a AS d,y.b AS e,z IS TYPED LIST<INT|FLOAT> AS f,z AS g';
    SELECT * INTO STRICT r FROM gql.request(q) t(a bool,b bool,c bool,d jsonb,e jsonb,f bool,g jsonb);
    ASSERT r.a AND r.b AND NOT r.c AND r.d='7' AND r.e='{"s":"ab","m":null,"x":1}'
        AND r.f AND r.g='[7,1]';
    ASSERT (SELECT v='{"x":1}' FROM gql.request(
        'MATCH (n:X) RETURN {x:n.f} AS y NEXT RETURN y AS v NEXT RETURN *') t(v jsonb));
    ASSERT (SELECT v FROM gql.request('MATCH (n:X) RETURN {x:n.f} AS y NEXT RETURN y.x AS z
        NEXT RETURN z IS TYPED FLOAT AS v') t(v boolean));
    BEGIN
        PERFORM FROM gql.request('MATCH (n:X) RETURN {x:n.s} AS y NEXT RETURN y.x+1 IS NULL AS v') t(v bool);
        RAISE EXCEPTION 'accepted a nonnumeric field';
    EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
    END;
    ROLLBACK;

    SELECT * INTO STRICT r FROM gql.request(
        'MATCH (n:X) RETURN [9007199254740993,2e0,n.s] AS x,[1,2.00,n.s] AS y
         NEXT RETURN x IS TYPED LIST<FLOAT|STRING> AS a,x AS b,y AS c')
        t(a bool,b jsonb,c jsonb);
    ASSERT r.a AND r.b='[9007199254740992,2,"ab"]' AND scale((r.c->>0)::numeric)=2;
END $intermediate_fields$;

-- A sibling containing U+0000 must not force JSONB serialization.
-- Preserve shared inputs across expected failures. The warning tests
-- at the end of the section are the final readers of these rows.
DO $intermediate_frames$
DECLARE
    r record;
BEGIN
    WITH ids AS (INSERT INTO type_resolution._ids(kind) VALUES ('n') RETURNING id)
    INSERT INTO type_resolution.nodes(id,labels,properties)
    SELECT id, ARRAY['Tags'], gql.pack_property_map(ARRAY['s','f','a','w'], ARRAY[
        gql.pack_property_scalar(decode('610062','hex')),
        gql.pack_property_scalar('-0'::float8),
        gql.pack_exact_scalar(7.000::numeric),
        gql.pack_exact_scalar(9223372036854775808.00::numeric)])
    FROM ids;
    SELECT * INTO STRICT r FROM gql.request(
        'MATCH (n:Tags) RETURN {f:n.f,s:n.s,a:n.a,w:n.w,t:7,v:{i:n.a}} AS y
         NEXT RETURN y.f AS z, CHAR_LENGTH(y.s) AS k, y.a AS a,y.w AS w,
             y.t AS t,y.v AS v,y.m IS NULL AS m')
        t(z gql.property_scalar,k integer,a gql.property_scalar,w gql.property_scalar,t jsonb,v jsonb,m bool);
    ASSERT float8send((gql.unpack_numeric_scalar(r.z)).approximate)=decode('8000000000000000','hex')
        AND r.k=3 AND r.t='7' AND r.v='{"i":7}' AND r.m
        AND (gql.unpack_numeric_scalar(r.a)).exact::text='7.000'
        AND (gql.unpack_numeric_scalar(r.w)).exact::text='9223372036854775808.00';
    -- Only the selected field is observable, even if the layouts
    -- differ and a sibling cannot be represented as JSONB.
    SELECT * INTO STRICT r FROM gql.request(
        'MATCH (n:Tags) RETURN CASE WHEN n.a=7 THEN {x:[],z:n.s} ELSE {x:[],y:n.s} END AS m
         NEXT RETURN m.x AS x NEXT RETURN x=[] AS v,x IS TYPED LIST<INT NOT NULL> NOT NULL AS t')
        t(v bool,t bool);
    ASSERT r.v AND r.t;
    SELECT * INTO STRICT r FROM gql.request(
        'MATCH (n:Tags) RETURN CASE WHEN n.a=7 THEN {x:[NULL],z:n.s} ELSE {x:[],y:n.s} END AS m
         NEXT RETURN m.x AS x,m.missing AS y')
        t(x jsonb,y jsonb);
    ASSERT r.x='[null]'::jsonb AND r.y IS NULL;
    SELECT * INTO STRICT r FROM gql.request(
        'MATCH (n:Tags) RETURN CASE WHEN n.a=7 THEN {y:n.s} ELSE {x:[],z:n.s} END AS m
         NEXT RETURN m.x AS x NEXT RETURN x IS NULL AS v')
        t(v bool);
    ASSERT r.v;
    SELECT * INTO STRICT r FROM gql.request(
        'MATCH (n:Tags) RETURN CASE WHEN n.a=8 THEN {x:[],z:n.s} WHEN n.a=9 THEN {x:[],y:n.s} END AS m
         NEXT RETURN m.x AS x NEXT RETURN x IS NULL AS v')
        t(v bool);
    ASSERT r.v;
END $intermediate_frames$;

-- §20.7 and §22.18. GG01 gives each dynamic result its own tag.
-- Only the static result alternatives contribute to the conversion.
DO $open_framed_case$
DECLARE
    q text;
    r record;
    nul constant bytea := gql.property_scalar_send(gql.pack_property_scalar(decode('610062','hex')));
BEGIN
    FOREACH q IN ARRAY ARRAY[
        $gql$MATCH (n:Tags) RETURN CASE WHEN TRUE THEN n.s WHEN FALSE THEN FALSE WHEN FALSE THEN 1+1 ELSE 'c\u0000d' END AS v$gql$,
        $gql$MATCH (n:Tags) RETURN CASE 0 WHEN 0 THEN n.s WHEN 1 THEN 1+1 ELSE 'c\u0000d' END AS v$gql$,
        $gql$MATCH (n:Tags) RETURN CASE WHEN TRUE THEN n.s WHEN FALSE THEN 1+1 ELSE 'c\u0000d' END AS x
             NEXT RETURN x AS v$gql$,
        'MATCH (n:Tags) RETURN CASE WHEN TRUE THEN n.s WHEN FALSE THEN FALSE ELSE 1+1 END AS v',
        'MATCH (n:Tags) RETURN CASE 0 WHEN 0 THEN n.s WHEN 1 THEN FALSE ELSE 1+1 END AS x
         NEXT RETURN x AS v'
    ] LOOP
        ASSERT (SELECT gql.property_scalar_send(v)=nul FROM gql.request(q) t(v gql.property_scalar)), q;
    END LOOP;
    q := $gql$MATCH (n:Tags) RETURN CASE WHEN TRUE THEN n.a WHEN TRUE THEN 1+1
              WHEN FALSE THEN 0e0 ELSE 'c\u0000d' END AS v$gql$;
    ASSERT (SELECT (gql.unpack_numeric_scalar(v)).exact::text='7.000'
            FROM gql.request(q) t(v gql.property_scalar));
    ASSERT (SELECT (gql.unpack_numeric_scalar(v)).exact::text='2'
            FROM gql.request(replace(q, 'WHEN TRUE THEN n.a', 'WHEN FALSE THEN n.a')) t(v gql.property_scalar));

    q := 'MATCH (n:Tags) RETURN CASE WHEN TRUE THEN n.a WHEN TRUE THEN 1+1
          WHEN FALSE THEN 0e0 ELSE n.s END AS v';
    ASSERT (SELECT (gql.unpack_numeric_scalar(v)).exact::text='7.000' FROM gql.request(q) t(v gql.property_scalar));
    ASSERT (SELECT (gql.unpack_numeric_scalar(v)).exact::text='2'
            FROM gql.request(replace(q, 'WHEN TRUE THEN n.a', 'WHEN FALSE THEN n.a')) t(v gql.property_scalar));
    q := 'MATCH (n:Tags) RETURN CASE WHEN TRUE THEN n.f WHEN FALSE THEN FALSE ELSE 1+1 END AS v';
    ASSERT (SELECT float8send((gql.unpack_numeric_scalar(v)).approximate)=decode('8000000000000000','hex')
            FROM gql.request(q) t(v gql.property_scalar));
    q := 'MATCH (n:Tags) RETURN CASE WHEN TRUE THEN n.missing WHEN TRUE THEN n.s+1 ELSE FALSE END AS v';
    ASSERT (SELECT v IS NULL FROM gql.request(q) t(v gql.property_scalar));

    q := $gql$MATCH (n:Tags) RETURN CASE WHEN TRUE THEN n.s WHEN TRUE THEN n.s+1
              WHEN FALSE THEN 1+1 ELSE 'c\u0000d' END AS v$gql$;
    ASSERT (SELECT gql.property_scalar_send(v)=nul FROM gql.request(q) t(v gql.property_scalar));
    BEGIN
        PERFORM FROM gql.request(replace(q, 'WHEN TRUE THEN n.s WHEN', 'WHEN FALSE THEN n.s WHEN'))
            t(v gql.property_scalar);
        RAISE EXCEPTION 'expected a type error in the selected dynamic CASE arm';
    EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
    END;
    ROLLBACK;
    SELECT * INTO STRICT r FROM gql.request(
        $gql$MATCH (n:Tags) RETURN COALESCE(n.s,1+1,'c\u0000d') AS s,
             COALESCE(n.missing,1+1,0e0) AS f$gql$) t(s gql.property_scalar,f gql.property_scalar);
    ASSERT gql.property_scalar_send(r.s)=nul AND (gql.unpack_numeric_scalar(r.f)).approximate=2::float8;
END $open_framed_case$;

-- §20.7 SR 1 c–d. An open argument retains its tag. A static suffix
-- still combines recursively, while earlier arguments retain their type.
DO $open_framed_coalesce$
DECLARE
    q text;
    r record;
    nul constant bytea := gql.property_scalar_send(gql.pack_property_scalar(decode('610062','hex')));
BEGIN
    q := 'MATCH (n:Tags) RETURN COALESCE(n.missing,n.s,n.s+1,TRUE) AS v';
    ASSERT (SELECT gql.property_scalar_send(v)=nul FROM gql.request(q) t(v gql.property_scalar));
    BEGIN
        PERFORM FROM gql.request(replace(q, 'n.missing,n.s,n.s+1', 'n.missing,n.s+1'))
            t(v gql.property_scalar);
        RAISE EXCEPTION 'expected a type error in the reached dynamic COALESCE argument';
    EXCEPTION WHEN SQLSTATE '22G03' THEN
        ASSERT SQLERRM = 'GQL numeric expression requires a numeric operand';
    END;
    ROLLBACK;

    SELECT * INTO STRICT r FROM gql.request(
        'MATCH (n:Tags) RETURN COALESCE(n.missing,1+1,0e0,n.s,0e0) AS a,
             COALESCE(n.missing,n.other+1,1+1,0e0) AS f, COALESCE(n.missing,n.other+1,TRUE) AS b')
        t(a gql.property_scalar,f gql.property_scalar,b gql.property_scalar);
    ASSERT (gql.unpack_numeric_scalar(r.a)).exact=2
        AND (gql.unpack_numeric_scalar(r.f)).approximate=2::float8
        AND gql.property_scalar_send(r.b)=gql.property_scalar_send(gql.pack_property_scalar(TRUE));

    q := 'MATCH (n:MissingTag) RETURN COALESCE(n.s,n.s+1,TRUE) AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(v gql.property_scalar));
    BEGIN
        PERFORM FROM gql.request(q) t(v jsonb);
        RAISE EXCEPTION 'an empty COALESCE result bypassed the heading type check';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request(replace(q, 'n.s+1', $gql$'bad'+1$gql$)) t(v jsonb);
        RAISE EXCEPTION 'an empty COALESCE result bypassed the static argument type check';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'GQL arithmetic requires numeric operands';
    END;
END $open_framed_coalesce$;

-- §20.7 SR 5 and §22.18. A nested CASE is one result expression.
-- Its selected member keeps the type produced by its own partitions.
DO $nested_framed_case$
DECLARE
    q text;
    nul constant bytea := gql.property_scalar_send(gql.pack_property_scalar(decode('610062','hex')));
BEGIN
    FOREACH q IN ARRAY ARRAY[
        'MATCH (n:Tags) RETURN CASE WHEN TRUE THEN
             CASE WHEN TRUE THEN n.s WHEN FALSE THEN FALSE ELSE 1+1 END ELSE 0e0 END AS v',
        'MATCH (n:Tags) RETURN CASE 0 WHEN 0 THEN
             CASE n.a WHEN 7 THEN n.s WHEN 1 THEN FALSE ELSE 1+1 END ELSE 0e0 END AS x
         NEXT RETURN x AS v'
    ] LOOP
        ASSERT (SELECT gql.property_scalar_send(v)=nul FROM gql.request(q) t(v gql.property_scalar)), q;
    END LOOP;
    q := 'MATCH (n:Tags) RETURN CASE WHEN TRUE THEN 1+1 ELSE
              CASE WHEN TRUE THEN n.s WHEN FALSE THEN FALSE ELSE 0e0 END END AS v';
    ASSERT (SELECT (gql.unpack_numeric_scalar(v)).exact=2 FROM gql.request(q) t(v gql.property_scalar));
    q := 'MATCH (n:Tags) RETURN CASE WHEN TRUE THEN
              CASE WHEN TRUE THEN 1+1 WHEN FALSE THEN 0e0 ELSE n.s END ELSE FALSE END AS v';
    ASSERT (SELECT (gql.unpack_numeric_scalar(v)).exact::text='2'
            FROM gql.request(q) t(v gql.property_scalar));
    q := $gql$MATCH (n:Tags) RETURN CASE WHEN TRUE THEN
              CASE WHEN TRUE THEN -0e0 ELSE 'c\u0000d' END ELSE n.s END AS v$gql$;
    ASSERT (SELECT float8send((gql.unpack_numeric_scalar(v)).approximate)=decode('8000000000000000','hex')
            FROM gql.request(q) t(v gql.property_scalar));

    q := 'MATCH (n:Tags) RETURN CASE WHEN n.a=7 THEN
              CASE WHEN TRUE THEN n.s WHEN FALSE THEN FALSE ELSE 1+1 END WHEN n.a THEN TRUE ELSE FALSE END AS v';
    ASSERT (SELECT gql.property_scalar_send(v)=nul FROM gql.request(q) t(v gql.property_scalar));
    BEGIN
        PERFORM FROM gql.request(replace(q, 'n.a=7', 'n.a=8')) t(v gql.property_scalar);
        RAISE EXCEPTION 'expected a type error in the reached outer CASE condition';
    EXCEPTION WHEN SQLSTATE '22G03' THEN
        ASSERT SQLERRM = 'GQL Boolean expression requires a Boolean operand';
    END;
    ROLLBACK;
    q := 'MATCH (n:Tags) RETURN CASE WHEN n.a=7 THEN n.s ELSE
              CASE WHEN TRUE THEN 1/0 WHEN FALSE THEN n.a ELSE FALSE END END AS v';
    ASSERT (SELECT gql.property_scalar_send(v)=nul FROM gql.request(q) t(v gql.property_scalar));
    BEGIN
        PERFORM FROM gql.request(replace(q, 'n.a=7', 'n.a=8')) t(v gql.property_scalar);
        RAISE EXCEPTION 'expected division by zero in the reached nested CASE arm';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;

    q := 'MATCH (n:MissingTag) RETURN CASE WHEN FALSE THEN
              CASE WHEN TRUE THEN n.s WHEN FALSE THEN FALSE ELSE 1+1 END ELSE 0e0 END AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(v gql.property_scalar));
    BEGIN
        PERFORM FROM gql.request(q) t(v jsonb);
        RAISE EXCEPTION 'expected a heading type error for the empty nested CASE';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request(replace(q, 'WHEN TRUE THEN n.s', 'WHEN 1 THEN n.s')) t(v jsonb);
        RAISE EXCEPTION 'expected a static condition type error in the skipped nested CASE';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'GQL Boolean expressions require Boolean operands';
    END;
END $nested_framed_case$;

-- §19.4 GR 1 and §20.7. EXISTS tests the completed RETURN table.
DO $exists_nested_framed_case$
DECLARE
    body text;
    q text;
BEGIN
    body := 'MATCH (n:Tags) RETURN CASE WHEN TRUE THEN
                 CASE n.a WHEN 7 THEN n.s WHEN 1 THEN FALSE ELSE 1+1 END ELSE 0e0 END AS x';
    ASSERT (SELECT hit FROM gql.request('RETURN EXISTS { '||body||' } AS hit') t(hit boolean));
    ASSERT (SELECT hit FROM gql.request(
        'RETURN EXISTS { '||replace(body, 'THEN n.s', 'THEN n.missing')||' } AS hit') t(hit boolean));

    q := 'RETURN EXISTS { MATCH (n:MissingTag) RETURN CASE WHEN TRUE THEN
              CASE WHEN TRUE THEN 1/0 WHEN FALSE THEN n.s ELSE TRUE END ELSE n.s END AS x } AS hit';
    ASSERT (SELECT NOT hit FROM gql.request(q) t(hit boolean));
    BEGIN
        PERFORM FROM gql.request(replace(q, 'WHEN TRUE THEN 1/0', 'WHEN 1 THEN 1/0')) t(hit boolean);
        RAISE EXCEPTION 'expected static validation inside an empty and unselected nested CASE';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'GQL Boolean expressions require Boolean operands';
    END;

    body := 'MATCH (n:Tags) RETURN CASE WHEN TRUE THEN n.s ELSE
                 CASE WHEN TRUE THEN 1/0 WHEN FALSE THEN n.s ELSE TRUE END END AS x';
    ASSERT (SELECT hit FROM gql.request('RETURN EXISTS { '||body||' } AS hit') t(hit boolean));
    body := replace(body, 'WHEN TRUE THEN n.s', 'WHEN FALSE THEN n.s');
    ASSERT (SELECT hit FROM gql.request(
        'RETURN CASE WHEN FALSE THEN EXISTS { '||body||' } ELSE TRUE END AS hit') t(hit boolean));
    ASSERT (SELECT NOT hit FROM gql.request('RETURN EXISTS { LIMIT 0 '||body||' } AS hit') t(hit boolean));
    BEGIN
        PERFORM FROM gql.request('RETURN EXISTS { '||body||' LIMIT 0 } AS hit') t(hit boolean);
        RAISE EXCEPTION 'the terminal page bypassed evaluation of a selected nested CASE';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;

    WITH ids AS (INSERT INTO type_resolution._ids(kind) VALUES ('n') RETURNING id)
    INSERT INTO type_resolution.nodes(id,labels,properties)
    SELECT id, ARRAY['Tags'], gql.pack_property_map(ARRAY['a'],ARRAY[gql.pack_property_scalar(8)])
    FROM ids;
    COMMIT;
    q := 'RETURN EXISTS { '||replace(body, 'WHEN FALSE THEN n.s ELSE', 'WHEN n.a=7 THEN n.s ELSE')||
         ' ORDER BY n.a LIMIT 1 } AS hit';
    BEGIN
        PERFORM FROM gql.request(q) t(hit boolean);
        RAISE EXCEPTION 'a preceding successful row bypassed completion of the child table';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
END $exists_nested_framed_case$;

-- §14.12 SR 25–27 and §19.4 GR 1. A fixed SELECT receives its
-- correlated bindings and computes the complete projected table.
DO $select_exists_nested_framed_case$
DECLARE
    body text;
    q text;
BEGIN
    body := 'SELECT CASE WHEN TRUE THEN
                 CASE n.a WHEN 7 THEN p.s WHEN 1 THEN FALSE ELSE 1+1 END ELSE 0e0 END AS x
             FROM CURRENT_GRAPH MATCH (n:Tags) WHERE n.a=7 AND n.a=p.a';
    ASSERT (SELECT hit FROM gql.request(
        'MATCH (p:Tags) WHERE p.a=7 RETURN EXISTS { '||body||' } AS hit') t(hit boolean));
    ASSERT (SELECT NOT hit FROM gql.request(
        'MATCH (p:Tags) WHERE p.a=8 RETURN EXISTS { '||
        replace(body, 'THEN p.s WHEN 1 THEN FALSE ELSE 1+1', 'THEN 1/0 WHEN 1 THEN FALSE ELSE p.s')||
        ' } AS hit') t(hit boolean));

    q := 'SELECT CASE WHEN TRUE THEN
              CASE WHEN TRUE THEN n.s WHEN FALSE THEN FALSE ELSE 1+1 END ELSE 0e0 END AS x
          FROM CURRENT_GRAPH MATCH (n:Tags) WHERE n.a=7 NEXT RETURN x IS TYPED STRING AS hit';
    ASSERT (SELECT hit FROM gql.request(q) t(hit boolean));

    q := 'RETURN EXISTS { SELECT CASE WHEN TRUE THEN
              CASE WHEN TRUE THEN 1/0 WHEN FALSE THEN n.s ELSE TRUE END ELSE 0e0 END AS x
          FROM CURRENT_GRAPH MATCH (n:MissingTag) } AS hit';
    ASSERT (SELECT NOT hit FROM gql.request(q) t(hit boolean));
    BEGIN
        PERFORM FROM gql.request(replace(q, 'WHEN TRUE THEN 1/0', 'WHEN 1 THEN 1/0')) t(hit boolean);
        RAISE EXCEPTION 'expected static validation inside an empty SELECT in EXISTS';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'GQL Boolean expressions require Boolean operands';
    END;

    body := 'SELECT CASE WHEN n.a=7 THEN n.s ELSE
                 CASE WHEN TRUE THEN 1/0 WHEN FALSE THEN n.s ELSE TRUE END END AS x, CAST(n.a AS INT) AS idx
             FROM CURRENT_GRAPH MATCH (n:Tags) ORDER BY idx LIMIT 1';
    BEGIN
        PERFORM FROM gql.request('RETURN EXISTS { '||body||' } AS hit') t(hit boolean);
        RAISE EXCEPTION 'a preceding successful SELECT row bypassed completion of the child table';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    ASSERT (SELECT hit FROM gql.request(
        'RETURN CASE WHEN FALSE THEN EXISTS { '||body||' } ELSE TRUE END AS hit') t(hit boolean));
END $select_exists_nested_framed_case$;

-- §§14.12, 19.4 and 22.12. Check the materialized dynamic key before
-- DISTINCT and terminal paging, after all result expressions run.
DO $select_distinct_exists_frame$
DECLARE
    body text;
    q text;
BEGIN
    WITH ids AS (INSERT INTO type_resolution._ids(kind) SELECT 'n' FROM generate_series(1,3) RETURNING id),
        ranked AS (SELECT id, row_number() OVER (ORDER BY id) AS n FROM ids)
    INSERT INTO type_resolution.nodes(id,labels,properties)
    SELECT id, CASE WHEN n<=2 THEN ARRAY['DistinctCase','DistinctPair'] ELSE ARRAY['DistinctCase'] END,
           gql.pack_property_map(ARRAY['a','s','u','number_value','small_value','other_value'], ARRAY[
              gql.pack_property_scalar((n+6)::integer), gql.pack_property_scalar(decode('610062','hex')),
              gql.pack_property_scalar(decode(CASE n WHEN 1 THEN '610062' ELSE '610063' END,'hex')),
              CASE n WHEN 1 THEN gql.pack_exact_scalar(1.00) ELSE gql.pack_property_scalar(1::float8) END,
              CASE n WHEN 1 THEN gql.pack_exact_scalar(0.1) ELSE gql.pack_property_scalar(0.1::float8) END,
              CASE n WHEN 1 THEN gql.pack_property_scalar(1::float8) ELSE gql.pack_exact_scalar(1.00) END])
    FROM ranked;
    COMMIT;

    body := 'SELECT DISTINCT CASE WHEN TRUE THEN
                 CASE WHEN TRUE THEN n.s WHEN FALSE THEN FALSE ELSE 1+1 END ELSE 0e0 END AS x
             FROM CURRENT_GRAPH MATCH (n:DistinctPair)';
    q := 'RETURN EXISTS { '||body||' ORDER BY x OFFSET 1 LIMIT 1 } AS hit';
    ASSERT (SELECT NOT hit FROM gql.request(q) t(hit boolean));
    ASSERT (SELECT hit FROM gql.request(replace(q, 'THEN n.s', 'THEN n.u')) t(hit boolean));
    ASSERT (SELECT NOT hit FROM gql.request(replace(q, 'THEN n.s', 'THEN n.number_value')) t(hit boolean));
    ASSERT (SELECT NOT hit FROM gql.request(replace(q, 'THEN n.s', 'THEN n.missing')) t(hit boolean));

    body := replace(body, 'THEN n.s', 'THEN n.u')||' WHERE n.a<=p.a OFFSET 1';
    ASSERT (SELECT NOT hit FROM gql.request(
        'MATCH (p:DistinctPair) WHERE p.a=7 RETURN EXISTS { '||body||' } AS hit') t(hit boolean));
    ASSERT (SELECT hit FROM gql.request(
        'MATCH (p:DistinctPair) WHERE p.a=8 RETURN EXISTS { '||body||' } AS hit') t(hit boolean));

    q := 'RETURN EXISTS { SELECT DISTINCT CASE WHEN n.a=7 THEN
              CASE WHEN TRUE THEN n.s WHEN FALSE THEN FALSE ELSE 1+1 END ELSE TRUE END AS x
          FROM CURRENT_GRAPH MATCH (n:DistinctPair) LIMIT 0 } AS hit';
    BEGIN
        PERFORM FROM gql.request(q) t(hit boolean);
        RAISE EXCEPTION 'the terminal page bypassed comparison of incompatible DISTINCT values';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ROLLBACK;

    body := 'SELECT DISTINCT CASE
                 WHEN n.a=7 THEN CASE WHEN TRUE THEN n.s WHEN FALSE THEN FALSE ELSE 1+1 END
                 WHEN n.a=8 THEN TRUE ELSE CASE WHEN TRUE THEN 1/0 WHEN FALSE THEN n.s ELSE TRUE END END AS x
             FROM CURRENT_GRAPH MATCH (n:DistinctCase) LIMIT 0';
    BEGIN
        PERFORM FROM gql.request('RETURN EXISTS { '||body||' } AS hit') t(hit boolean);
        RAISE EXCEPTION 'DISTINCT compared projected values before the last projection error';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    body := replace(body, 'n:DistinctCase', 'n:MissingTag');
    ASSERT (SELECT NOT hit FROM gql.request('RETURN EXISTS { '||body||' } AS hit') t(hit boolean));
    BEGIN
        PERFORM FROM gql.request('RETURN EXISTS { '||replace(body, 'WHEN TRUE THEN 1/0', 'WHEN 1 THEN 1/0')||
                                 ' } AS hit') t(hit boolean);
        RAISE EXCEPTION 'empty DISTINCT result bypassed the static nested CASE condition';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'GQL Boolean expressions require Boolean operands';
    END;
END $select_distinct_exists_frame$;

-- §22.12. Different leading integer keys do not hide incomparable
-- values in the later framed key. Finish both projections first.
DO $select_distinct_exists_pair$
DECLARE
    body text;
    q text;
BEGIN
    body := 'SELECT DISTINCT CAST(7 AS INT) AS k, CASE WHEN TRUE THEN
                 CASE WHEN TRUE THEN n.s WHEN FALSE THEN FALSE ELSE 1+1 END ELSE 0e0 END AS x
             FROM CURRENT_GRAPH MATCH (n:DistinctPair)';
    q := 'RETURN EXISTS { '||body||' ORDER BY x,k OFFSET 1 LIMIT 1 } AS hit';
    ASSERT (SELECT NOT hit FROM gql.request(q) t(hit boolean));
    ASSERT (SELECT NOT hit FROM gql.request(replace(q, '7 AS INT', '7 AS INT64')) t(hit boolean));
    ASSERT (SELECT hit FROM gql.request(replace(q, 'THEN n.s', 'THEN n.u')) t(hit boolean));
    ASSERT (SELECT NOT hit FROM gql.request(replace(q, 'THEN n.s', 'THEN n.number_value')) t(hit boolean));
    ASSERT (SELECT NOT hit FROM gql.request(replace(q, 'THEN n.s', 'THEN n.missing')) t(hit boolean));
    ASSERT (SELECT hit FROM gql.request(replace(q, 'CAST(7 AS INT)', 'CAST(n.a AS INT)')) t(hit boolean));

    body := replace(body, 'CAST(7 AS INT)', 'CAST(n.a AS INT)')||' WHERE n.a<=p.a OFFSET 1';
    ASSERT (SELECT NOT hit FROM gql.request(
        'MATCH (p:DistinctPair) WHERE p.a=7 RETURN EXISTS { '||body||' } AS hit') t(hit boolean));
    ASSERT (SELECT hit FROM gql.request(
        'MATCH (p:DistinctPair) WHERE p.a=8 RETURN EXISTS { '||body||' } AS hit') t(hit boolean));

    q := 'RETURN EXISTS { SELECT DISTINCT CAST(n.a AS INT) AS k, CASE WHEN n.a=7 THEN
              CASE WHEN TRUE THEN n.s WHEN FALSE THEN FALSE ELSE 1+1 END ELSE TRUE END AS x
          FROM CURRENT_GRAPH MATCH (n:DistinctPair) LIMIT 0 } AS hit';
    BEGIN
        PERFORM FROM gql.request(q) t(hit boolean);
        RAISE EXCEPTION 'different leading keys masked incomparable values in the second column';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ROLLBACK;

    body := 'SELECT DISTINCT CAST(n.a AS INT) AS k, CASE
                 WHEN n.a=7 THEN CASE WHEN TRUE THEN n.s WHEN FALSE THEN FALSE ELSE 1+1 END
                 WHEN n.a=8 THEN TRUE ELSE CASE WHEN TRUE THEN 1/0 WHEN FALSE THEN n.s ELSE TRUE END END AS x
             FROM CURRENT_GRAPH MATCH (n:DistinctCase) ORDER BY k LIMIT 1';
    BEGIN
        PERFORM FROM gql.request('RETURN EXISTS { '||body||' } AS hit') t(hit boolean);
        RAISE EXCEPTION 'the second-column domain diagnostic hid a later projection error';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    body := replace(body, 'n:DistinctCase', 'n:MissingTag');
    ASSERT (SELECT NOT hit FROM gql.request('RETURN EXISTS { '||body||' } AS hit') t(hit boolean));
    BEGIN
        PERFORM FROM gql.request('RETURN EXISTS { '||replace(body, 'WHEN TRUE THEN 1/0', 'WHEN 1 THEN 1/0')||
                                 ' } AS hit') t(hit boolean);
        RAISE EXCEPTION 'empty DISTINCT input bypassed validation of the second result column';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'GQL Boolean expressions require Boolean operands';
    END;
END $select_distinct_exists_pair$;

-- §22.12. Check each materialized projection, regardless of the number
-- or position of other columns. Pagination follows both projection
-- and DISTINCT, including when there are no witnesses.
DO $select_distinct_exists_columns$
DECLARE
    k constant text := 'CAST(n.a AS INT) AS k';
    frame_x constant text := 'CASE WHEN TRUE THEN
        CASE WHEN TRUE THEN n.s WHEN FALSE THEN FALSE ELSE 1+1 END ELSE 0e0 END AS x';
    frame_y constant text := 'CASE WHEN TRUE THEN
        CASE WHEN TRUE THEN n.number_value WHEN FALSE THEN FALSE ELSE 1+1 END ELSE 0e0 END AS y';
    mixed constant text := 'CASE WHEN n.a=7 THEN
        CASE WHEN TRUE THEN n.s WHEN FALSE THEN FALSE ELSE 1+1 END ELSE TRUE END AS y';
    projection text;
    q text;
BEGIN
    FOREACH projection IN ARRAY ARRAY[
        frame_x||', CAST(7 AS INT64) AS k',
        frame_x||', CAST(7 AS INT64) AS k, '||frame_y,
        frame_y||', '||frame_x||', CAST(7 AS INT64) AS k',
        'CAST(7 AS INT64) AS k, '||frame_y||', '||frame_x
    ] LOOP
        q := 'RETURN EXISTS { SELECT DISTINCT '||projection||'
                FROM CURRENT_GRAPH MATCH (n:DistinctPair) ORDER BY x,k OFFSET 1 } AS hit';
        ASSERT (SELECT NOT hit FROM gql.request(q) t(hit boolean)), projection;
        ASSERT (SELECT hit FROM gql.request(replace(q, 'THEN n.s', 'THEN n.u')) t(hit boolean)), projection;
        ASSERT (SELECT hit FROM gql.request(replace(q, '7 AS INT64', 'n.a AS INT64')) t(hit boolean)), projection;
    END LOOP;

    q := 'SELECT DISTINCT '||frame_x||', '||k||', '||frame_y||'
          FROM CURRENT_GRAPH MATCH (n:DistinctPair) WHERE n.a<=p.a OFFSET 1';
    ASSERT (SELECT NOT hit FROM gql.request('MATCH (p:DistinctPair) WHERE p.a=7
        RETURN EXISTS { '||q||' } AS hit') t(hit boolean));
    ASSERT (SELECT hit FROM gql.request('MATCH (p:DistinctPair) WHERE p.a=8
        RETURN EXISTS { '||q||' } AS hit') t(hit boolean));

    FOREACH projection IN ARRAY ARRAY[
        mixed||', '||k||', '||frame_x,
        k||', '||mixed||', '||frame_x,
        k||', '||frame_x||', '||mixed
    ] LOOP
        q := 'RETURN EXISTS { SELECT DISTINCT '||projection||'
                FROM CURRENT_GRAPH MATCH (n:DistinctPair) LIMIT 0 } AS hit';
        BEGIN
            PERFORM FROM gql.request(q) t(hit boolean);
            RAISE EXCEPTION 'incomparable DISTINCT column was skipped in %',projection;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
        ASSERT (SELECT NOT hit FROM gql.request(replace(q, 'n:DistinctPair', 'n:MissingTag')) t(hit boolean));
    END LOOP;

    q := 'RETURN EXISTS { SELECT DISTINCT '||mixed||', '||k||',
        CAST(CASE WHEN n.a=9 THEN 1/0 ELSE 1 END AS INT) AS x
        FROM CURRENT_GRAPH MATCH (n:DistinctCase) LIMIT 0 } AS hit';
    BEGIN
        PERFORM FROM gql.request(q) t(hit boolean);
        RAISE EXCEPTION 'an earlier DISTINCT domain hid a later projection error';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
END $select_distinct_exists_columns$;

-- §§19.3, 22.12. Native keys use their static comparison domains.
-- A zoned time compares by instant while retaining its stored offset.
DO $select_distinct_exists_native$
DECLARE
    frame constant text := 'CASE WHEN TRUE THEN
        CASE WHEN TRUE THEN n.s WHEN FALSE THEN FALSE ELSE 1+1 END ELSE 0e0 END AS x';
    test record;
    q text;
BEGIN
    FOR test IN SELECT * FROM (VALUES
        ('TRUE', 'NOT FALSE', 'FALSE'),
        ('1.0000', '1.00', '1.0000000000000000000001'),
        ('-0e0', '0e0', '1e-300'),
        ($v$DATE '2025-12-31'$v$, $v$DATE '2025-12-31'$v$, $v$DATE '2026-01-01'$v$),
        ($v$LOCAL TIME '12:00:00'$v$, $v$LOCAL TIME '12:00:00.000000'$v$, $v$LOCAL TIME '12:00:00.000001'$v$),
        ($v$LOCAL DATETIME '2025-12-31T23:00:00'$v$, $v$LOCAL DATETIME '2025-12-31T23:00:00.000000'$v$,
                                                   $v$LOCAL DATETIME '2025-12-31T23:00:00.000001'$v$),
        ($v$ZONED TIME '12:00:00.000001+01:00'$v$, $v$ZONED TIME '11:00:00.000001+00:00'$v$,
                                                 $v$ZONED TIME '11:00:00.000002+00:00'$v$),
        ($v$ZONED DATETIME '2025-12-31T23:30:00-02:00'$v$, $v$ZONED DATETIME '2026-01-01T01:30:00+00:00'$v$,
                                                         $v$ZONED DATETIME '2026-01-01T01:30:01+00:00'$v$)
    ) AS t(first_key, same_key, other_key) LOOP
        q := 'RETURN EXISTS { SELECT DISTINCT CASE WHEN n.a=7 THEN %s ELSE %s END AS k, '||frame||'
              FROM CURRENT_GRAPH MATCH (n:DistinctPair) ORDER BY k,x OFFSET 1 } AS hit';
        ASSERT (SELECT NOT hit FROM gql.request(format(q, test.first_key, test.same_key)) t(hit boolean)), test.first_key;
        ASSERT (SELECT hit FROM gql.request(format(q, test.first_key, test.other_key)) t(hit boolean)), test.first_key;
        q := 'RETURN EXISTS { SELECT DISTINCT '||frame||', CASE WHEN n.a=%s THEN %s END AS k,
              -0e0 AS f FROM CURRENT_GRAPH MATCH (n:DistinctPair) ORDER BY x,k,f OFFSET 1 } AS hit';
        ASSERT (SELECT NOT hit FROM gql.request(format(q, 9, test.first_key)) t(hit boolean)), test.first_key;
        ASSERT (SELECT hit FROM gql.request(format(q, 7, test.first_key)) t(hit boolean)), test.first_key;
    END LOOP;

    q := $q$RETURN EXISTS { SELECT DISTINCT CASE WHEN n.a=7 THEN ZONED TIME '23:30:00-01:00'
                  ELSE ZONED TIME '00:30:00+00:00' END AS k
            FROM CURRENT_GRAPH MATCH (n:DistinctPair) ORDER BY k OFFSET 1 } AS hit$q$;
    ASSERT (SELECT hit FROM gql.request(q) t(hit boolean));
    ASSERT (SELECT NOT hit FROM gql.request(replace(q, '23:30:00-01:00', '01:30:00+01:00')) t(hit boolean));
    q := replace(replace(q, 'CASE WHEN', 'CAST(CASE WHEN'), 'END AS k', 'END AS ZONED TIME) AS k');
    ASSERT (SELECT hit FROM gql.request(q) t(hit boolean));
    ASSERT (SELECT NOT hit FROM gql.request(replace(q, '23:30:00-01:00', '01:30:00+01:00')) t(hit boolean));

    q := 'RETURN EXISTS { SELECT DISTINCT n.a=7 AS k, CASE WHEN n.a=7 THEN
                  CASE WHEN TRUE THEN n.s WHEN FALSE THEN FALSE ELSE 1+1 END
                  ELSE TRUE END AS x, 1.0 AS d, 0e0 AS f
            FROM CURRENT_GRAPH MATCH (n:DistinctPair) LIMIT 0 } AS hit';
    BEGIN
        PERFORM FROM gql.request(q) t(hit boolean);
        RAISE EXCEPTION 'native keys concealed incomparable framed values';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ROLLBACK;
    q := replace(q, '0e0 AS f', 'CASE WHEN n.a=9 THEN CAST(1/0 AS FLOAT) ELSE 0e0 END AS f');
    q := replace(q, 'n:DistinctPair', 'n:DistinctCase');
    BEGIN
        PERFORM FROM gql.request(q) t(hit boolean);
        RAISE EXCEPTION 'a DISTINCT comparison preceded the last projection error';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    ASSERT (SELECT NOT hit FROM gql.request(replace(q, 'n:DistinctCase', 'n:MissingTag')) t(hit boolean));
END $select_distinct_exists_native$;

-- §§4.15.3–4 and 22.12. Compare shared positions and names after
-- projecting the entire table, even when an earlier key differs.
DO $select_distinct_exists_structures$
DECLARE
    item record;
    q text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('[n.number_value,NULL]', false),
        ('[n.small_value,NULL]', true),
        ('CASE WHEN n.a=7 THEN [1.00,NULL] ELSE [1.000,NULL] END', false),
        ('CASE WHEN n.a=7 THEN [-0e0] ELSE [0e0] END', false),
        ('[n.s]', false),
        ('[n.u]', true),
        ('{a:{b:[n.small_value,NULL]},c:NULL}', true),
        ('CASE WHEN n.a=7 THEN {a:[n.number_value],b:NULL} ELSE {b:NULL,a:[n.number_value]} END', false),
        ('CASE WHEN n.a=7 THEN [n.number_value] ELSE [n.number_value,NULL] END', true),
        ('CASE WHEN n.a=7 THEN [NULL] END', true),
        ('CASE WHEN n.a=9 THEN [NULL] END', false),
        ('CASE WHEN n.a=7 THEN [] ELSE [NULL] END', true),
        ('CASE WHEN n.a=7 THEN [n.s] ELSE [] END', true)
    ) t(e, distinct_values) LOOP
        q := 'RETURN EXISTS { SELECT DISTINCT '||item.e||' AS v, TRUE AS b
                  FROM CURRENT_GRAPH MATCH (n:DistinctPair) ORDER BY b,v OFFSET 1 } AS hit';
        ASSERT (SELECT hit=item.distinct_values FROM gql.request(q) t(hit boolean)), item.e;
        ASSERT (SELECT NOT hit FROM gql.request(replace(q, 'n:DistinctPair', 'n:MissingTag')) t(hit boolean)), item.e;
    END LOOP;

    ASSERT (SELECT hit FROM gql.request('RETURN EXISTS {
        SELECT DISTINCT CASE WHEN n.a=7 THEN [n.number_value] ELSE [1/0] END AS v, TRUE AS b
        FROM CURRENT_GRAPH MATCH (n:DistinctPair) WHERE n.a=7 } AS hit') t(hit boolean));
    q := 'RETURN EXISTS { SELECT DISTINCT [n.number_value] AS a, {b:[n.small_value]} AS b,
        CASE WHEN TRUE THEN CASE WHEN TRUE THEN n.s WHEN FALSE THEN FALSE ELSE 1+1 END END AS c
        FROM CURRENT_GRAPH MATCH (n:DistinctPair) ORDER BY c,a,b OFFSET 1 } AS hit';
    ASSERT (SELECT hit FROM gql.request(q) t(hit boolean));
    ASSERT (SELECT NOT hit FROM gql.request(replace(q, 'n.small_value', 'n.number_value')) t(hit boolean));

    FOR item IN SELECT * FROM (VALUES
        ('[CASE WHEN n.a=7 THEN n.s ELSE n.a END]'),
        ('CASE WHEN n.a=7 THEN [n.s] ELSE [n.a,n.a] END'),
        ('CASE WHEN n.a=7 THEN {a:[n.s]} ELSE {a:[n.a,n.a]} END'),
        ('{a:{b:[CASE WHEN n.a=7 THEN n.s ELSE n.a END]},c:NULL}')
    ) t(e) LOOP
        q := 'RETURN EXISTS { SELECT DISTINCT CAST(n.a AS INT) AS k, '||item.e||' AS v
                  FROM CURRENT_GRAPH MATCH (n:DistinctPair) LIMIT 0 } AS hit';
        BEGIN
            PERFORM FROM gql.request(q) t(hit boolean);
            RAISE EXCEPTION 'incomparable values were allowed in %', item.e;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;

    q := 'RETURN EXISTS { SELECT DISTINCT {a:[CASE WHEN n.a=7 THEN n.s ELSE n.a END]} AS v,
                  CASE WHEN n.a=9 THEN CAST(1/0 AS FLOAT) ELSE 0e0 END AS f
              FROM CURRENT_GRAPH MATCH (n:DistinctCase) LIMIT 0 } AS hit';
    BEGIN
        PERFORM FROM gql.request(q) t(hit boolean);
        RAISE EXCEPTION 'DISTINCT comparison preceded the last projection error';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
END $select_distinct_exists_structures$;

-- §§19.3 and 22.12. Compare each instant and fixed-domain referent
-- of a constructor from the values materialized before DISTINCT.
DO $select_distinct_exists_typed_leaves$
DECLARE
    item record;
    q text;
    clock constant text := $v$CASE WHEN n.a=7 THEN ZONED TIME '12:00:00.000001+01:00'
                         ELSE ZONED TIME '11:00:00.000001+00:00' END$v$;
    instant constant text := $v$CASE WHEN n.a=7 THEN ZONED DATETIME '2025-12-31T23:30:00-02:00'
                           ELSE ZONED DATETIME '2026-01-01T01:30:00+00:00' END$v$;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ($v$[CASE WHEN n.a=7 THEN DATE '2025-12-31' ELSE DATE '2025-12-31' END, NULL]$v$, false),
        ($v$[CASE WHEN n.a=7 THEN DATE '2025-12-31' ELSE DATE '2026-01-01' END, NULL]$v$, true),
        ($v$[CASE WHEN n.a=9 THEN LOCAL TIME '12:00:00' END]$v$, false),
        ($v$[CASE WHEN n.a=7 THEN LOCAL TIME '12:00:00' END]$v$, true),
        ($v${a:{d:CASE WHEN n.a=7 THEN LOCAL DATETIME '2025-12-31T01:00:00'
                       ELSE LOCAL DATETIME '2025-12-31T01:00:00.000001' END},b:NULL}$v$, true),
        ('{a:['||clock||'],b:n.s}', false),
        ('{a:['||clock||'],b:n.u}', true),
        ('[['||instant||'],[NULL]]', false),
        ('{a:['||clock||'],b:['||instant||']}', false),
        ('{a:[n],b:['||instant||']}', true)
    ) t(e, distinct_values) LOOP
        q := 'RETURN EXISTS { SELECT DISTINCT TRUE AS b, '||item.e||' AS v
                  FROM CURRENT_GRAPH MATCH (n:DistinctPair) ORDER BY v,b OFFSET 1 } AS hit';
        ASSERT (SELECT hit=item.distinct_values FROM gql.request(q) t(hit boolean)), item.e;
        ASSERT (SELECT NOT hit FROM gql.request(replace(q, 'n:DistinctPair', 'n:MissingTag')) t(hit boolean)), item.e;
    END LOOP;

    q := 'RETURN EXISTS { SELECT DISTINCT {r:[p],d:['||instant||'],s:n.s} AS v
              FROM CURRENT_GRAPH MATCH (n:DistinctPair) OFFSET 1 } AS hit';
    ASSERT (SELECT NOT hit FROM gql.request('MATCH (p:DistinctPair) WHERE p.a=7 '||q) t(hit boolean));
    ASSERT (SELECT hit FROM gql.request('MATCH (p:DistinctPair) WHERE p.a=7 '||replace(q, 'r:[p]', 'r:[n]')) t(hit boolean));
    ASSERT (SELECT NOT hit FROM gql.request('OPTIONAL MATCH (p:MissingTag) '||q) t(hit boolean));

    PERFORM gql.request('MATCH (n:DistinctPair) WHERE n.a=7
        INSERT (n)-[:DistinctRef]->(:DistinctRefNode), (n)-[:DistinctRef]->(:DistinctRefNode)');
    COMMIT;
    q := 'RETURN EXISTS { SELECT DISTINCT {r:[e],d:['||instant||'],s:n.s} AS v
              FROM CURRENT_GRAPH MATCH (n:DistinctPair)-[e:DistinctRef]->(:DistinctRefNode) OFFSET 1 } AS hit';
    ASSERT (SELECT hit FROM gql.request(q) t(hit boolean));
    ASSERT (SELECT NOT hit FROM gql.request(replace(q, 'r:[e]', 'r:[n]')) t(hit boolean));

    q := 'RETURN EXISTS { SELECT DISTINCT CAST(n.a AS INT) AS k,
              {r:[n],d:['||clock||'],s:CASE WHEN n.a=7 THEN n.s ELSE n.a END} AS v
              FROM CURRENT_GRAPH MATCH (n:DistinctPair) LIMIT 0 } AS hit';
    BEGIN
        PERFORM FROM gql.request(q) t(hit boolean);
        RAISE EXCEPTION 'an incomparable sibling of a reference and a time was accepted';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ROLLBACK;
    q := replace(q, ' AS v',
        ' AS v, CASE WHEN n.a=9 THEN CAST(1/0 AS FLOAT) ELSE 0e0 END AS f');
    q := replace(q, 'n:DistinctPair', 'n:DistinctCase');
    BEGIN
        PERFORM FROM gql.request(q) t(hit boolean);
        RAISE EXCEPTION 'DISTINCT reported a comparison error before completing projection';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    ASSERT (SELECT NOT hit FROM gql.request(replace(q, 'n:DistinctCase', 'n:MissingTag')) t(hit boolean));
END $select_distinct_exists_typed_leaves$;

-- §§4.15.3 and 22.12. Validate common positions on the original
-- structured values, then convert the selected representatives to JSONB.
DO $structured_distinct_publication$
DECLARE
    syntax record;
    item record;
    q text;
BEGIN
    FOR syntax IN SELECT * FROM (VALUES
        ('SELECT DISTINCT ', ' AS v FROM CURRENT_GRAPH MATCH (n:DistinctPair)', ''),
        ('MATCH (n:DistinctPair) RETURN DISTINCT ', ' AS v', ''),
        ('SELECT DISTINCT ', ' AS v FROM CURRENT_GRAPH MATCH (n:DistinctPair)', ' ORDER BY v'),
        ('MATCH (n:DistinctPair) RETURN DISTINCT ', ' AS v', ' ORDER BY v')
    ) t(prefix, suffix, ordering) LOOP
        FOR item IN SELECT * FROM (VALUES
            ('CASE WHEN n.a=7 THEN [n.s] ELSE [n.a,n.a] END'),
            ('CASE WHEN n.a=7 THEN {a:[n.s]} ELSE {a:[n.a,n.a]} END')
        ) t(expr) LOOP
            q := syntax.prefix||item.expr||syntax.suffix||syntax.ordering||' LIMIT 0';
            BEGIN
                PERFORM FROM gql.request(q) t(v jsonb);
                RAISE EXCEPTION 'incomparable common position was not checked in %', q;
            EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
            END;
            ROLLBACK;
        END LOOP;
        q := syntax.prefix||'[n.small_value]'||syntax.suffix||syntax.ordering;
        ASSERT (SELECT count(*)=2 AND bool_and(v='[0.1]'::jsonb)
                FROM gql.request(q) t(v jsonb)), q;
        q := syntax.prefix||'[n.number_value]'||syntax.suffix||syntax.ordering;
        ASSERT (SELECT count(*)=1 AND bool_and(v='[1]'::jsonb)
                FROM gql.request(q) t(v jsonb)), q;
        q := syntax.prefix||'CASE WHEN n.a=7 THEN [] ELSE [NULL] END'||syntax.suffix||syntax.ordering;
        ASSERT (SELECT count(*)=2 AND count(*) FILTER (WHERE v='[]'::jsonb)=1
                AND count(*) FILTER (WHERE v='[null]'::jsonb)=1
                FROM gql.request(q) t(v jsonb)), q;
    END LOOP;
END $structured_distinct_publication$;

-- §22.11. Compare each projected occupant with its own source after
-- a conditional copy. Equality of the two operands is a separate check.
DO $identity_copies$
DECLARE
    pair record;
    src record;
    mode text;
    args gql.parameter[];
    l gql.property_scalar;
    r gql.property_scalar;
    cmp boolean;
    q text;
    statement text;
    wanted integer;
    actual integer;
    matches integer;
BEGIN
    FOR pair IN SELECT * FROM (VALUES
        (gql.pack_exact_scalar(1.00),gql.pack_property_scalar(1::float8),true,'numeric','float8'),
        (gql.pack_property_scalar(0.1::float8),gql.pack_exact_scalar(0.1),false,'float8','numeric'),
        (gql.pack_exact_scalar(9007199254740993),gql.pack_property_scalar(9007199254740992::float8),false,'numeric','float8'),
        (gql.pack_exact_scalar(1.00),gql.pack_exact_scalar(1.0000),true,'numeric','numeric'),
        (gql.pack_property_scalar('-0'::float8),gql.pack_property_scalar(0::float8),true,'float8','float8'),
        (gql.pack_property_scalar(true),gql.pack_property_scalar(false),false,'boolean','boolean'),
        (gql.pack_property_scalar(decode('610062','hex')),gql.pack_property_scalar(decode('610062','hex')),true,'text','text'),
        (gql.pack_property_scalar(decode('610062','hex')),gql.pack_property_scalar(decode('610063','hex')),false,'text','text'),
        (gql.pack_property_scalar(decode('65cc81','hex')),gql.pack_property_scalar(decode('c3a9','hex')),false,'text','text')
    ) v(a,b,eq,lt,rt) LOOP
        -- Keep STRING packed for U+0000. Repack native results to check
        -- the family tag as well as the scale, signed zero or payload.
        statement:=format('SELECT count(*), count(*) FILTER (WHERE
                gql.property_scalar_send(%s) IS NOT DISTINCT FROM gql.property_scalar_send($3)
            AND gql.property_scalar_send(%s) IS NOT DISTINCT FROM gql.property_scalar_send($4)
            AND eq IS NOT DISTINCT FROM $5 AND ne IS NOT DISTINCT FROM (NOT $5)
            AND hit=($5 IS TRUE) AND left_null=($3 IS NULL OR $5 IS TRUE)
            AND right_null=($4 IS NULL OR $5 IS TRUE))
            FROM gql.request($1,$2) t(y %s,x %s,eq boolean,ne boolean,hit boolean,left_null boolean,right_null boolean)',
            CASE pair.lt WHEN 'text' THEN 'x' WHEN 'numeric' THEN 'gql.pack_exact_scalar(x)' ELSE 'gql.pack_property_scalar(x)' END,
            CASE pair.rt WHEN 'text' THEN 'y' WHEN 'numeric' THEN 'gql.pack_exact_scalar(y)' ELSE 'gql.pack_property_scalar(y)' END,
            CASE pair.rt WHEN 'text' THEN 'gql.property_scalar' ELSE pair.rt END,
            CASE pair.lt WHEN 'text' THEN 'gql.property_scalar' ELSE pair.lt END);
        FOR mask IN 0..3 LOOP
            l:=CASE WHEN mask & 1=0 THEN pair.a END;
            r:=CASE WHEN mask & 2=0 THEN pair.b END;
            cmp:=CASE WHEN mask=0 THEN pair.eq END;
            args:=ARRAY[ROW('a',coalesce(l,gql.pack_null_parameter(pair.lt::regtype)))::gql.parameter,
                        ROW('b',coalesce(r,gql.pack_null_parameter(pair.rt::regtype)))::gql.parameter];
            FOR src IN SELECT * FROM (VALUES
                ('',1),('MATCH (:MissingTag) ',0),('MATCH (:DistinctPair) ',2),
                ('MATCH (:DistinctPair),(:DistinctPair) ',4)
            ) v(prefix,n) LOOP
                FOREACH mode IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
                    q:=src.prefix||'RETURN '||mode||
                        'COALESCE($b,$b) AS y,CASE WHEN TRUE THEN $a ELSE $a END AS x,
                         $a=$b AS eq,$b<>$a AS ne,CASE $a WHEN $b THEN TRUE ELSE FALSE END AS hit,
                         NULLIF($a,$b) IS NULL AS left_null,NULLIF($b,$a) IS NULL AS right_null';
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                           NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
                    wanted:=CASE WHEN mode='DISTINCT ' THEN least(1,src.n) ELSE src.n END;
                    EXECUTE statement INTO actual,matches USING q,args,l,r,cmp;
                    ASSERT actual=wanted AND matches=wanted,format('%s mask %s %s',pair,mask,q);
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
END $identity_copies$;

-- §§22.11 and 22.12. Anonymous repetition of a parameter must retain
-- both numeric families even when the values compare equal. Check the
-- wire images separately from the number of distinct rows.
DO $numeric_identity_parameters$
DECLARE
    args gql.parameter[];
    rowset record;
    term text;
    mode text;
    q text;
    found text[];
    expected text;
BEGIN
    SELECT array_agg(ROW(CASE n WHEN 1 THEN 'l' ELSE 'r' END,
                         gql.pack_node_reference('type_resolution',id))::gql.parameter ORDER BY n)
    INTO args FROM (SELECT id,row_number() OVER (ORDER BY id) n
                    FROM type_resolution.nodes WHERE 'DistinctPair'=ANY(labels)) p;
    ASSERT cardinality(args)=2;
    FOR rowset IN SELECT * FROM (VALUES
        ('',1),('MATCH (:MissingTag) ',0),('MATCH (:DistinctPair) ',2),
        ('MATCH (:DistinctPair),(:DistinctPair) ',4)
    ) t(prefix,n) LOOP
        FOREACH term IN ARRAY ARRAY['$.number_value',
            'CASE WHEN TRUE THEN $.number_value ELSE $.small_value END',
            'COALESCE($.number_value,$.missing)'] LOOP
            FOREACH mode IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
                q:=rowset.prefix||'RETURN '||mode||replace(term,'$','$l')||' AS a,'||
                    replace(term,'$','$r')||' AS b';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                       NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
                expected:='15'||encode(convert_to('1.00','UTF8'),'hex')||':13'||encode(float8send(1::float8),'hex');
                SELECT ARRAY(SELECT encode(gql.property_scalar_send(a),'hex')||':'||
                                    encode(gql.property_scalar_send(b),'hex')
                             FROM gql.request(q,args) t(a gql.property_scalar,b gql.property_scalar))
                    INTO found;
                ASSERT found=array_fill(expected,ARRAY[CASE WHEN mode='DISTINCT ' THEN least(1,rowset.n)
                                                           ELSE rowset.n END]),q;
            END LOOP;
        END LOOP;
    END LOOP;
END $numeric_identity_parameters$;

-- §§22.11 GR2(d,f,g), 22.12 GR2(c,e), 14.11 GR4. The same JSON
-- image has two distinct numeric values for 0.1, but only one for 1.
-- The NEXT, explicit grouping and constructed values are controls.
DO $numeric_identity_frames$
DECLARE
    sample record;
    shape record;
    item text;
    q text;
    pair text;
    expected jsonb;
    result record;
BEGIN
    FOR sample IN SELECT * FROM (VALUES
        ('number_value','1'::jsonb,1),('small_value','0.1'::jsonb,2)
    ) t(prop,image,classes) LOOP
        FOR shape IN SELECT * FROM (VALUES
            ('[]','[]'::jsonb),('[[]]','[[]]'::jsonb),('{}','{}'::jsonb),
            ('[{}]','[{}]'::jsonb),('{q:[]}','{"q":[]}'::jsonb),('[NULL]','[null]'::jsonb)
        ) s(literal,image) LOOP
            item:=format('{a:n.%s,z:%s}',sample.prop,shape.literal);
            expected:=jsonb_build_object('a',sample.image,'z',shape.image);
            FOREACH q IN ARRAY ARRAY[
                'MATCH (n:DistinctPair) RETURN DISTINCT '||item||' AS x',
                'SELECT DISTINCT '||item||' AS x FROM CURRENT_GRAPH MATCH (n:DistinctPair)',
                'MATCH (n:DistinctPair) RETURN '||item||' AS x NEXT RETURN DISTINCT x',
                'MATCH (n:DistinctPair) RETURN '||item||' AS y NEXT RETURN y AS z NEXT RETURN DISTINCT z AS x'
            ] LOOP
                ASSERT (SELECT count(*)=sample.classes AND bool_and(x IS NOT DISTINCT FROM expected)
                        FROM gql.request(q) t(x jsonb)),q;
                ASSERT (SELECT count(*)=sample.classes AND bool_and(z IS NOT DISTINCT FROM shape.image)
                        FROM gql.request(q||' NEXT RETURN x.z AS z') t(z jsonb)),q;
            END LOOP;
            FOREACH q IN ARRAY ARRAY[
                'MATCH (n:DistinctPair) RETURN '||item||' AS x,COUNT(*) AS c GROUP BY x',
                'MATCH (n:DistinctPair) RETURN '||item||' AS x NEXT RETURN x,COUNT(*) AS c GROUP BY x',
                'SELECT '||item||' AS x FROM CURRENT_GRAPH MATCH (n:DistinctPair)
                 NEXT RETURN x,COUNT(*) AS c GROUP BY x'
            ] LOOP
                ASSERT (SELECT count(*)=sample.classes AND bool_and(x IS NOT DISTINCT FROM expected
                        AND c=3-sample.classes) FROM gql.request(q) t(x jsonb,c bigint)),q;
            END LOOP;
            -- The numeric tag has to survive even before a consumer compares values.
            q:='MATCH (n:DistinctPair) RETURN '||item||' AS x NEXT RETURN x.a IS TYPED FLOAT AS f';
            ASSERT (SELECT count(*) FILTER (WHERE f)=1 AND count(*) FILTER (WHERE NOT f)=1
                    FROM gql.request(q) t(f boolean)),q;
        END LOOP;
    END LOOP;

    -- Equal exact/approximate pairs in opposite fields of two source
    -- rows. Either row can survive. Do not choose fields independently.
    FOREACH pair IN ARRAY ARRAY[
        'n.number_value AS x,n.other_value AS y',
        'n.other_value AS y,n.number_value AS x'
    ] LOOP
        FOREACH q IN ARRAY ARRAY[
            'MATCH (n:DistinctPair) RETURN DISTINCT '||pair,
            'MATCH (n:DistinctPair) RETURN '||pair||' NEXT RETURN DISTINCT y,x',
            'MATCH (n:DistinctPair) RETURN '||pair||' GROUP BY y,x'
        ] LOOP
            SELECT * INTO STRICT result FROM gql.request(q||' NEXT RETURN x IS TYPED FLOAT AS f,
                y IS TYPED FLOAT AS g') t(f boolean,g boolean);
            ASSERT result.f<>result.g,q;
        END LOOP;
    END LOOP;

    -- A trailing empty constructor must not suppress the domain check
    -- at a material field. The values are numeric and STRING.
    item:='{a:CASE WHEN n.a=7 THEN n.small_value ELSE n.u END,z:[]}';
    FOREACH q IN ARRAY ARRAY[
        'MATCH (n:DistinctPair) RETURN DISTINCT '||item||' AS x',
        'MATCH (n:DistinctPair) RETURN '||item||' AS x NEXT RETURN DISTINCT x',
        'MATCH (n:DistinctPair) RETURN '||item||' AS x GROUP BY x'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) t(x jsonb);
            RAISE EXCEPTION 'incomparable numeric and string keys in %',q;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
END $numeric_identity_frames$;

DO $structured_result_order$
DECLARE
    syntax record;
    q text;
    images jsonb[];
BEGIN
    FOR syntax IN SELECT * FROM (VALUES
        ('SELECT ', ' AS v FROM CURRENT_GRAPH MATCH (n:DistinctPair)'),
        ('MATCH (n:DistinctPair) RETURN ', ' AS v')
    ) t(prefix, suffix) LOOP
        q := syntax.prefix||'CASE WHEN n.a=7 THEN [n.s] ELSE [n.a,n.a] END'||
             syntax.suffix||' ORDER BY v LIMIT 0';
        BEGIN
            PERFORM FROM gql.request(q) t(v jsonb);
            RAISE EXCEPTION 'incomparable sort positions were not checked in %', q;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
        q := syntax.prefix||'CASE WHEN n.a=7 THEN [n.a] ELSE [n.a,n.a] END'||syntax.suffix;
        SELECT ARRAY(SELECT v FROM gql.request(q||' ORDER BY v DESC') t(v jsonb)) INTO images;
        ASSERT images=ARRAY['[8,8]'::jsonb,'[7]'::jsonb], q;
        ASSERT (SELECT v='[7]'::jsonb FROM gql.request(q||' ORDER BY v DESC OFFSET 1 LIMIT 1') t(v jsonb)), q;
    END LOOP;
END $structured_result_order$;

BEGIN;
SET LOCAL client_min_messages = warning;
\set VERBOSITY sqlstate
\echo two reached constructors on each of two qualified rows
DO $select_distinct_exists_typed_warnings$
DECLARE
    q constant text := $q$RETURN EXISTS { SELECT DISTINCT
        {r:[n],d:CASE WHEN CAST(X'4142' AS VARBINARY(1))=X'41' THEN DATE '2025-12-31'
                     ELSE DATE '2026-01-01' END} AS d,
        [CASE WHEN CAST(X'4243' AS VARBINARY(1))=X'42' THEN ZONED TIME '11:00:00+00:00'
              ELSE ZONED TIME '12:00:00+01:00' END] AS t
        FROM CURRENT_GRAPH MATCH (n:DistinctPair) LIMIT 0 } AS hit$q$;
BEGIN
    ASSERT (SELECT NOT hit FROM gql.request(q) t(hit boolean));
    ASSERT (SELECT NOT hit FROM gql.request(replace(q, 'n:DistinctPair', 'n:MissingTag')) t(hit boolean));
END $select_distinct_exists_typed_warnings$;

-- §§14.11 and 14.12. Keep warnings from constant constructors attached
-- to each selected row even when DISTINCT or sorting precedes LIMIT 0.
\echo one constructor on each of two qualified rows in four comparison routes
DO $structured_comparison_warnings$
DECLARE
    item record;
    expr constant text := $expr$[CASE WHEN CAST(X'4142' AS VARBINARY(1))=X'41' THEN 1 ELSE 2 END]$expr$;
    q text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('SELECT DISTINCT ', ' AS v FROM CURRENT_GRAPH MATCH (n:DistinctPair)'),
        ('MATCH (n:DistinctPair) RETURN DISTINCT ', ' AS v'),
        ('SELECT ', ' AS v FROM CURRENT_GRAPH MATCH (n:DistinctPair) ORDER BY v'),
        ('MATCH (n:DistinctPair) RETURN ', ' AS v ORDER BY v')
    ) t(prefix, suffix) LOOP
        q := item.prefix||expr||item.suffix||' LIMIT 0';
        ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(v jsonb));
        q := replace(q,'n:DistinctPair','n:MissingTag');
        ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(v jsonb));
    END LOOP;
END $structured_comparison_warnings$;
\set VERBOSITY default
SET LOCAL client_min_messages = error;
ROLLBACK;
DELETE FROM type_resolution.edges WHERE label = 'DistinctRef';
DELETE FROM type_resolution.nodes
WHERE 'Tags'=ANY(labels) OR 'DistinctCase'=ANY(labels) OR 'DistinctRefNode'=ANY(labels);

-- Each MATCH in the shared arithmetic probes below introduces
-- a named heading from unit input. Check positions even when a shared
-- plan is used for hundreds of occurrences of the same child.
CREATE FUNCTION pg_temp.numeric_match_flags(q text, n integer) RETURNS text[]
LANGUAGE sql IMMUTABLE STRICT AS $flags$
    SELECT ARRAY(
        SELECT 'GA04@'||(1+sum(length(part)) OVER (ORDER BY i)+(i-1)*length('MATCH '))
        FROM string_to_table(q,'MATCH ') WITH ORDINALITY AS t(part,i)
        WHERE i<=n ORDER BY i
    )
$flags$;

-- §20.21 SR 1–3, GR 1, 3, 5–6 and §4.14.4. Only open inputs
-- require candidate selection. An integral arithmetic result still has
-- the range and scale determined by its operator. No optional syntax.
-- Keep the Numbers input available to all the following comparisons.
-- Filter, assignment, grouping and ordering probes remove their own rows.
DO $arithmetic_candidates$
DECLARE
    item record;
    nterms integer;
    wrapped boolean;
    q text;
    body text;
    detail text;
    err text;
    value numeric;
    prefix constant text := 'MATCH (n:Numbers) RETURN ';
    choice constant text := 'CASE '||repeat('WHEN FALSE THEN 0 ',520)||'WHEN n.b THEN ';
    units constant text := '(n.i/n.i)'||repeat('*(n.i/n.i)',15);
    inexact constant text := '(n.i/3)'||repeat('*(n.i/3)',16);
BEGIN
    WITH ids AS (INSERT INTO type_resolution._ids(kind) VALUES ('n') RETURNING id)
    INSERT INTO type_resolution.nodes(id,labels,properties)
    SELECT id, ARRAY['Numbers'], gql.pack_property_map(
        ARRAY['i','d','u','p','x','y','w','f','hi','lo','b','z','s'], ARRAY[
        gql.pack_property_scalar(7),gql.pack_exact_scalar(7.250),gql.pack_exact_scalar(7.000),
        gql.pack_exact_scalar(2147483648.000),gql.pack_exact_scalar(-2147483648.000),
        gql.pack_exact_scalar(-9223372036854775808.000),gql.pack_exact_scalar(9223372036854775808.000),
        gql.pack_property_scalar(1::float8),gql.pack_property_scalar(1e308::float8),
        gql.pack_property_scalar(5e-324::float8),gql.pack_property_scalar(true),gql.pack_property_scalar(0),
        gql.pack_property_scalar(convert_to('x','UTF8'))])
    FROM ids;
    COMMIT;
    FOREACH nterms IN ARRAY ARRAY[1,520] LOOP
        FOR item IN SELECT * FROM (VALUES
            ('n.u'||repeat('+n.u',nterms),7*(1+nterms),0),
            ('n.d*4'||repeat('*1',nterms),29,3),
            ('n.d-n.d'||repeat('+n.u',nterms),7*nterms,3),
            ('n.i/n.i'||repeat('+1',nterms),1+nterms,1000),
            ('1'||repeat('+n.i/n.i',nterms),1+nterms,1000),
            ('-(n.x'||repeat('+n.z',nterms)||')',2147483648,0),
            ('-(n.y'||repeat('*1',nterms)||')',9223372036854775808,0)
        ) t(expr,want,digits) LOOP
            q := prefix||item.expr||' AS v';
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],left(q,80);
            SELECT (gql.unpack_numeric_scalar(v)).exact INTO STRICT value
                FROM gql.request(q) t(v gql.property_scalar);
            ASSERT value=item.want AND scale(value)=item.digits,left(q,80);
        END LOOP;
    END LOOP;
    FOREACH wrapped IN ARRAY ARRAY[false,true] LOOP
        FOR item IN SELECT * FROM (VALUES
            ('-(-n.p)',2147483648,0),('-(+(-n.w))',9223372036854775808,3),
            ('-n.w*1',-9223372036854775808,3),('-(n.x+0)',2147483648,0),
            ('-(n.y-0)',9223372036854775808,0),('n.d*(n.i/n.i)',7.25,1003),
            ('(n.i/n.i)*n.d',7.25,1003),('-(n.d*4)',-29,3),(units,1,16000),
            (units||'*(n.i/n.i)',1,16383)
        ) t(expr,want,digits) LOOP
            body := CASE WHEN wrapped THEN choice||item.expr||' ELSE 0 END' ELSE item.expr END;
            q := prefix||body||' AS v';
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],left(q,80);
            SELECT (gql.unpack_numeric_scalar(v)).exact INTO STRICT value
                FROM gql.request(q) t(v gql.property_scalar);
            ASSERT value=item.want AND scale(value)=item.digits,item.expr;
        END LOOP;
        FOR item IN SELECT * FROM (VALUES
            ('-n.x','22003'),('-(+n.y)','22003'),('n.m*(-n.x)','22003'),
            ('n.hi*n.hi','22003'),('n.m+n.lo/2','22003'),(inexact,'22003'),
            ('-n.x*n.m',NULL),('n.hi*n.hi+n.m',NULL),('n.lo/2*n.m',NULL),(inexact||'*n.m',NULL),
            ('n.b*n.m',NULL),('n.b*n.i','22G03'),('n.i/n.i+n.b','22G03'),('n.m+n.i/n.z','22012')
        ) t(expr,state) LOOP
            body := CASE WHEN wrapped THEN choice||item.expr||' ELSE 0 END' ELSE item.expr END;
            q := prefix||body||' AS v';
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],left(q,80);
            BEGIN
                ASSERT (SELECT v IS NULL FROM gql.request(q) t(v gql.property_scalar)),item.expr;
                ASSERT item.state IS NULL,item.expr;
            EXCEPTION WHEN SQLSTATE '22G03' OR numeric_value_out_of_range OR division_by_zero THEN
                GET STACKED DIAGNOSTICS err = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
                ASSERT err=item.state AND detail='Status: error: data exception - '||
                    CASE err WHEN '22012' THEN 'division by zero' WHEN '22G03' THEN 'invalid value type'
                         ELSE 'numeric value out of range' END,item.expr||' '||err;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
END $arithmetic_candidates$;

-- §§4.14.4, 20.21. A dynamic primary and the same value reached
-- through a dyadic operation need different range checks. Both flag
-- entry points see the minimum form without a projected open column.
DO $candidate_ranges$
DECLARE
    sample record;
    q text;
    got boolean;
    detail text;
BEGIN
    FOR sample IN SELECT * FROM (VALUES
        ('-n.x','22003'),('-n.y','22003'),('-(+n.x)','22003'),
        ('-(n.x+0)',NULL),('-(n.y-0)',NULL),('-(-n.p)',NULL),
        ('-(n.x*n.i)',NULL),('-(n.y/n.i)',NULL),
        ('-(n.s*n.i)','22G03'),('-(n.i*n.b)','22G03'),
        ('-(n.m*n.b)',NULL),('-(n.s*n.m)',NULL)
    ) t(expr,err) LOOP
        q := 'RETURN EXISTS { (n:Numbers) WHERE ('||sample.expr||') IS NOT NULL } AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
        BEGIN
            SELECT v INTO STRICT got FROM gql.request(q) t(v boolean);
            ASSERT sample.err IS NULL AND got=(position('n.m' in sample.expr)=0),q;
        EXCEPTION WHEN SQLSTATE '22003' OR SQLSTATE '22G03' THEN
            GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
            ASSERT SQLSTATE=sample.err AND detail='Status: error: data exception - '||
                CASE sample.err WHEN '22003' THEN 'numeric value out of range'
                     ELSE 'invalid value type' END,q;
        END;
        ROLLBACK;
    END LOOP;
END $candidate_ranges$;

-- The source of a dynamic cast (§4.12.6, §20.8 GR 4 b) and its
-- arithmetic target (§4.14.4) need not have the same scale. Only the
-- plain reference and arithmetic requests are minimum-profile probes.
DO $exact_source_casts$
DECLARE
    args gql.parameter[];
    item record;
    q text;
    value numeric;
    got text;
    detail text;
    n integer;
    prefix constant text := 'MATCH (n:Numbers) RETURN ';
BEGIN
    SELECT ARRAY[ROW('r',gql.pack_node_reference('type_resolution',id))::gql.parameter]
    INTO STRICT args FROM type_resolution.nodes WHERE 'Numbers'=ANY(labels);
    FOR item IN SELECT * FROM (VALUES
        ('$r.d','7.250'), ('+$r.d','7.250'), ('$r.d*1','7.250'),
        ('$r.u','7.000'), ('+$r.u','7'), ('$r.u*1','7'),
        ('+$r.i','7'), ('-$r.i','-7'), ('+$r.w','9223372036854775808.000'),
        ('-$r.w','-9223372036854775808.000'), ('-$r.m',NULL)
    ) a(e,want) LOOP
        q:='RETURN '||item.e||' AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
        SELECT (gql.unpack_numeric_scalar(v)).exact INTO STRICT value
            FROM gql.request(q,args) t(v gql.property_scalar);
        ASSERT value::text IS NOT DISTINCT FROM item.want,q;
    END LOOP;
    -- GA05 controls. Keep compact INT, stored exact, NULL and ordinary
    -- character sources distinct. A selected static source retains zeros.
    FOR item IN SELECT * FROM (VALUES
        ('n.d','7.25'), ('n.u','7'), ('n.i','7'), ('n.s','x'), ('n.m',NULL),
        ('n.x','-2147483648'), ('n.y','-9223372036854775808'), ('n.w','9223372036854775808'),
        ('n.d*1','7.25'), ('CASE WHEN n.b THEN n.d ELSE n.u END','7.25'),
        ('7.2500','7.2500'), ('0.2500','.2500'), ('-0.2500','-.2500'),
        ('CAST(7.25 AS DECIMAL(6,4))','7.2500'), ('CAST(NULL AS INT)',NULL)
    ) a(e,want) LOOP
        FOREACH q IN ARRAY ARRAY[
            prefix||'CAST('||item.e||' AS STRING) AS v',
            prefix||item.e||' AS a NEXT RETURN CAST(a AS STRING) AS v',
            'RETURN CAST('||replace(item.e,'n.','$r.')||' AS STRING) AS v'
        ] LOOP
            ASSERT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GA05'),q;
            SELECT v INTO STRICT got FROM gql.request(q,args) t(v text);
            ASSERT got IS NOT DISTINCT FROM item.want,format('%s got %s',q,got);
        END LOOP;
        q:=prefix||'CHAR_LENGTH(CAST('||item.e||' AS STRING)) AS v';
        SELECT v INTO STRICT n FROM gql.request(q,args) t(v integer);
        ASSERT n IS NOT DISTINCT FROM length(item.want),q;
    END LOOP;
    ASSERT (SELECT v='7.25  ' FROM gql.request(prefix||'CAST(n.d AS STRING(6,8)) AS v') t(v text));
    ASSERT (SELECT v='7.25' FROM gql.request(prefix||
        'CASE WHEN n.b THEN CAST(n.d AS STRING(4)) ELSE CAST(n.d AS STRING(3)) END AS v') t(v text));
    FOREACH q IN ARRAY ARRAY[prefix||'CAST(n.d AS STRING(3)) AS v',
                              'RETURN CAST(7.2500 AS STRING(4)) AS v'] LOOP
        BEGIN
            PERFORM FROM gql.request(q) t(v text);
            RAISE EXCEPTION 'numeric CAST silently truncated %',q;
        EXCEPTION WHEN SQLSTATE '22001' THEN
            GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
            ASSERT detail='Status: error: data exception - string data, right truncation',detail;
        END;
        ROLLBACK;
    END LOOP;
END $exact_source_casts$;

-- §20.22 SR 4 and GR 5. GF01 controls. The result of ABS and
-- its enclosing operations must not reselect an integer candidate.
DO $abs_ranges$
DECLARE
    sample record;
    staged boolean;
    fn text;
    q text;
    arg text;
    got numeric;
    detail text;
BEGIN
    FOR sample IN SELECT * FROM (VALUES
        ('n.x+0',2147483648,0,NULL),('n.y-0',9223372036854775808,0,NULL),
        ('n.x+0.0000',2147483648,4,NULL),('n.y/1',9223372036854775808,1000,NULL),
        ('-n.p',2147483648,0,NULL),('-n.w',9223372036854775808,3,NULL),
        ('n.i*1.0000',7,4,NULL),('n.u+0.0000',7,4,NULL),
        ('CASE WHEN n.b THEN n.x-0 ELSE n.i*1 END',2147483648,0,NULL),
        ('COALESCE(n.y-0,n.i*1)',9223372036854775808,0,NULL),
        ('NULLIF(n.x-0,0)',2147483648,0,NULL),
        ('n.x',NULL,NULL,'22003'),('+n.y',NULL,NULL,'22003'),
        ('n.s',NULL,NULL,'22G03'),('n.m',NULL,NULL,NULL)
    ) t(expr,want,digits,err) LOOP
        FOREACH staged IN ARRAY ARRAY[false,true] LOOP
            arg := CASE WHEN staged THEN 'arg' ELSE sample.expr END;
            FOREACH fn IN ARRAY ARRAY['ABS(%s)','ABS(ABS(%s))','+ABS(%s)','ABS(%s)*1'] LOOP
                q := 'MATCH (n:Numbers) RETURN '||
                    CASE WHEN staged THEN sample.expr||' AS arg NEXT RETURN ' ELSE '' END||
                    format(fn,arg)||' AS v';
                ASSERT EXISTS (SELECT FROM gql.flag(q,'type_resolution') WHERE feature_id='GF01'),q;
                BEGIN
                    SELECT (gql.unpack_numeric_scalar(v)).exact INTO STRICT got
                        FROM gql.request(q) t(v gql.property_scalar);
                    ASSERT sample.err IS NULL AND got IS NOT DISTINCT FROM sample.want
                        AND scale(got) IS NOT DISTINCT FROM sample.digits,q;
                EXCEPTION WHEN SQLSTATE '22003' OR SQLSTATE '22G03' THEN
                    GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                    ASSERT SQLSTATE=sample.err AND detail='Status: error: data exception - '||
                        CASE sample.err WHEN '22003' THEN 'numeric value out of range'
                             ELSE 'invalid value type' END,q;
                END;
                ROLLBACK;
            END LOOP;
        END LOOP;
    END LOOP;
END $abs_ranges$;

-- §5.3.2.1 and §20.21 GR 1, 3, 5. A NULL right term skips
-- the entire additive prefix, including a parenthesized sign.
-- Within a product, (-n.y) is itself a primary and must be evaluated.
DO $grouped_sign_prefix$
DECLARE
    item record;
    sample record;
    suffix text;
    prefix constant text := 'MATCH (h:H) OPTIONAL MATCH (h)-[:R]->(n:N) RETURN ';
    q text;
    detail text;
    v gql.property_scalar;
    key text;
BEGIN
    PERFORM gql.request('CREATE GRAPH sign_prefix ANY');
    PERFORM gql.request('USE sign_prefix INSERT (:H)-[:R]->(:N)');
    FOREACH key IN ARRAY ARRAY['x','missing'] LOOP
        FOR item IN SELECT * FROM (VALUES
            (gql.pack_property_scalar('-2147483648'::integer),'22003'),
            (gql.pack_exact_scalar(-2147483648.000),'22003'),
            (gql.pack_exact_scalar(-9223372036854775808.000),'22003'),
            (gql.pack_property_scalar(true),'22G03')
        ) AS t(y,state) LOOP
            UPDATE sign_prefix.nodes SET properties=gql.pack_property_map(
                ARRAY[key,'y'],ARRAY[NULL,item.y]) WHERE 'N'=ANY(labels);
            COMMIT;
            FOREACH suffix IN ARRAY ARRAY['',repeat(' + 0',260),repeat(' + 0',520)] LOOP
                FOR sample IN SELECT * FROM (VALUES
                    ('1 + (-n.y) + n.x',false),('1 + (+n.y) + n.x',false),
                    ('1 + -n.y + n.x',false),('1 + (-n.y+0) + n.x',false),
                    ('1 + (-n.y) * 1 + n.x',false),('1 - (-n.y) - n.x',false),
                    ('n.x * -(n.y)',false),('(-n.y) + n.x',false),
                    ('n.x + -n.y',true),('1 + (-n.y) * n.x',true),
                    ('n.x + (-n.y)',true),('(-n.y) * n.x',true)
                ) AS f(body,reached) LOOP
                    q := prefix||sample.body||suffix||' AS v';
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),left(q,100);
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'sign_prefix')),left(q,100);
                    BEGIN
                        SELECT z INTO STRICT v FROM gql.request('USE sign_prefix '||q) t(z gql.property_scalar);
                        ASSERT NOT sample.reached AND v IS NULL,left(q,100);
                    EXCEPTION WHEN SQLSTATE '22G03' OR numeric_value_out_of_range THEN
                        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                        ASSERT sample.reached AND SQLSTATE=item.state AND
                            detail='Status: error: data exception - '||
                            CASE item.state WHEN '22003' THEN 'numeric value out of range'
                                 ELSE 'invalid value type' END,left(q,100)||' '||SQLSTATE;
                    END;
                    ROLLBACK;
                END LOOP;
            END LOOP;
            -- CHAR_LENGTH is outside the arithmetic replay language.
            -- Its result must stay under the same guard for long sums.
            q := prefix||'CHAR_LENGTH("a")'||repeat(' + (-n.y)',520)||' + n.x AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'sign_prefix')),left(q,100);
            SELECT z INTO STRICT v FROM gql.request('USE sign_prefix '||q) t(z gql.property_scalar);
            ASSERT v IS NULL,left(q,100);
        END LOOP;
    END LOOP;
    UPDATE sign_prefix.nodes SET properties=gql.pack_property_map(
        ARRAY['x','y'],ARRAY[gql.pack_exact_scalar(1.2500),gql.pack_exact_scalar(7.000)]) WHERE 'N'=ANY(labels);
    FOREACH suffix IN ARRAY ARRAY['1','CHAR_LENGTH("a")'] LOOP
        q := prefix||suffix||repeat(' + (-n.y)',520)||' + n.x AS v';
        SELECT z INTO STRICT v FROM gql.request('USE sign_prefix '||q) t(z gql.property_scalar);
        ASSERT gql.property_scalar_send(v)=gql.property_scalar_send(gql.pack_exact_scalar(-3637.7500)),left(q,100);
    END LOOP;
    PERFORM gql.request('DROP GRAPH sign_prefix');
END $grouped_sign_prefix$;

-- A grouped sign also belongs to the deferred primary when the product
-- has more than 16383 fractional digits. Check both forms of replay.
DO $wide_grouped_sign$
DECLARE
    args constant gql.parameter[] := ARRAY[
        ROW('x',gql.pack_exact_scalar(1+1e-9000::numeric))::gql.parameter,
        ROW('y',gql.pack_exact_scalar(1+1e-8000::numeric))::gql.parameter,
        ROW('u',gql.pack_null_parameter('numeric'))::gql.parameter];
    seed text;
    padding text;
    q text;
    detail text;
    item record;
BEGIN
    FOREACH seed IN ARRAY ARRAY['1','CHAR_LENGTH("a")'] LOOP
        FOREACH padding IN ARRAY ARRAY['',repeat(' + 0',520)] LOOP
            FOR item IN SELECT * FROM (VALUES
                (' + (-$x)*$y',1),(' + (+$x)*$y',3),(' + -$x*$y',1)
            ) AS cases(body,want) LOOP
                q := 'RETURN '||seed||item.body;
                ASSERT (SELECT float8send(v)=float8send(item.want::float8)
                        FROM gql.request(q||' + 1e0'||padding||' AS v',args) t(v float8)),q;
                ASSERT (SELECT v IS NULL FROM gql.request(q||' + $u'||padding||' AS v',args) t(v numeric)),q;
                BEGIN
                    PERFORM FROM gql.request(q||padding||' AS v',args) t(v numeric);
                    RAISE EXCEPTION 'expected precision error for %',q;
                EXCEPTION WHEN numeric_value_out_of_range THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT detail='Status: error: data exception - numeric value out of range',q;
                END;
                ROLLBACK;
            END LOOP;
            q := 'RETURN '||seed||' + (-$x)*$y + $x*$y'||padding||' AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),left(q,100);
            ASSERT (SELECT v=1 FROM gql.request(q,args) t(v numeric)),left(q,100);
        END LOOP;
    END LOOP;
END $wide_grouped_sign$;

-- §4.17.3 and §22.10 GR 4 b i. A dynamic source can rule out
-- a whole destination even after an earlier field has overflowed.
-- Check both the scalar frame and the tree with a temporal sibling.
DO $dynamic_target_filters$
DECLARE
    item record;
    q text;
    state text;
    hit boolean;
    prefix constant text := 'MATCH (n:Assign) LET x TYPED ';
BEGIN
    WITH ids AS (INSERT INTO type_resolution._ids(kind) VALUES ('n') RETURNING id)
    INSERT INTO type_resolution.nodes(id,labels,properties)
    SELECT id, ARRAY['Assign'], gql.pack_property_map(ARRAY['i','s','b','f','u'],ARRAY[
        gql.pack_exact_scalar(128.000),gql.pack_property_scalar(convert_to('ab','UTF8')),
        gql.pack_property_scalar(true),gql.pack_property_scalar(1.25::float8),
        gql.pack_property_scalar(decode('610062','hex'))])
    FROM ids;
    COMMIT;
    -- The public carrier is unchanged, including an embedded NUL.
    ASSERT (SELECT v::text=gql.pack_property_scalar(true)::text FROM gql.request(
        prefix||'BOOLEAN = n.b RETURN x AS v') t(v gql.property_scalar));
    ASSERT (SELECT v::text=gql.pack_property_scalar(decode('610062','hex'))::text FROM gql.request(
        prefix||'STRING = n.u RETURN x AS v') t(v gql.property_scalar));
    FOR item IN SELECT * FROM (VALUES
        ('BOOLEAN','n.i','22G03'), ('BOOLEAN','n.s','22G03'),
        ('STRING','n.i','22G03'), ('STRING','n.b','22G03'),
        ('BOOLEAN|INT8','n.i','22003'),
        ('LIST<BOOLEAN>|LIST<INT8>','[n.i]','22003'),
        ('LIST<INT8>|LIST<BOOLEAN>','[n.f]','22003'),
        ('LIST<BOOLEAN>|LIST<UINT8>','[-n.i]','22003'),
        ('LIST<BOOLEAN>|LIST<UINT8>','[n.s]','22G03'),
        ('LIST<RECORD {a INT8}>|LIST<RECORD {a CHAR(1)}>','[{a:n.s}]','22001'),
        ('RECORD {a INT8,b BOOLEAN}|RECORD {a INT16,b CHAR(1)}','{a:n.i,b:n.s}','22001'),
        ('RECORD {a INT8,b BOOLEAN}|RECORD {a INT16,b FLOAT}','{a:n.i,b:n.s}','22G03'),
        ('RECORD {a INT8,b CHAR(1)}|RECORD {a INT16,b BOOLEAN}','{a:n.i,b:n.s}','22003'),
        ('RECORD {a BOOLEAN,d DATE}|RECORD {a INT8,d DATE}', '{a:n.i,d:DATE ''2020-01-01''}','22003'),
        ('RECORD {a INT8,b BOOLEAN,d DATE}|RECORD {a INT16,b CHAR(1),d DATE}',
         '{a:n.i,b:n.s,d:DATE ''2020-01-01''}','22001')
    ) t(target,src,err) LOOP
        q := prefix||item.target||' = '||item.src||' RETURN x IS NOT NULL AS v';
        BEGIN
            PERFORM FROM gql.request(q) t(v boolean);
            RAISE EXCEPTION 'incorrectly assigned %',q;
        EXCEPTION WHEN SQLSTATE '22G03' OR numeric_value_out_of_range OR string_data_right_truncation THEN
            GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE;
            ASSERT state=item.err,q||' '||state;
        END;
        ROLLBACK;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'BOOLEAN = n.b RETURN x IS TRUE',
        'STRING = n.s RETURN x=''ab''',
        'STRING = n.u RETURN CHAR_LENGTH(x)=3',
        'BOOLEAN = n.m RETURN x IS NULL',
        'STRING = n.m RETURN x IS NULL',
        'LIST<BOOLEAN>|LIST<UINT8> = [n.i] RETURN x IS TYPED LIST<UINT8>',
        'LIST<INT8>|LIST<BOOLEAN> = [-n.i] RETURN x IS TYPED LIST<INT8>',
        'LIST<BOOLEAN>|LIST<INT8>|LIST<FLOAT> = [n.f] RETURN x IS TYPED LIST<FLOAT>',
        'RECORD {a INT8,b BOOLEAN}|RECORD {a INT16,b STRING} = {a:n.i,b:n.s}
              RETURN x IS TYPED RECORD {a INT16,b STRING}',
        'RECORD {a INT8,d DATE}|RECORD {a FLOAT,d DATE} = {a:n.i,d:DATE ''2020-01-01''}
              RETURN x IS TYPED RECORD {a FLOAT,d DATE}'
    ] LOOP
        SELECT v INTO STRICT hit FROM gql.request(prefix||q||' AS v') t(v boolean);
        ASSERT hit,q;
    END LOOP;
    -- A checked assignment must remain usable by an explicit CAST,
    -- both here and after a projection. NEXT may carry a JSONB scalar.
    FOREACH q IN ARRAY ARRAY[
        prefix||'STRING = n.s RETURN CAST(x AS STRING) = ''ab''',
        prefix||'STRING = n.s RETURN x AS y NEXT RETURN CAST(y AS STRING) = ''ab''',
        prefix||'STRING = n.m RETURN CAST(x AS STRING) IS NULL',
        'RETURN CASE WHEN TRUE THEN TRUE ELSE 1 END AS z NEXT LET x TYPED BOOLEAN = z RETURN x IS TRUE',
        'RETURN CASE WHEN TRUE THEN ''ab'' ELSE 1 END AS z NEXT LET x TYPED STRING = z RETURN x=''ab''',
        'RETURN {x:''ab''} AS z NEXT LET x TYPED STRING = z.x RETURN x=''ab''',
        'RETURN {x:TRUE} AS z NEXT LET x TYPED BOOLEAN = z.x RETURN x IS TRUE'
    ] LOOP
        SELECT v INTO STRICT hit FROM gql.request(q||' AS v') t(v boolean);
        ASSERT hit,q;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        prefix||'STRING = n.b RETURN CAST(x AS STRING) IS NULL',
        'RETURN CASE WHEN FALSE THEN TRUE ELSE 1 END AS z NEXT LET x TYPED BOOLEAN = z RETURN x IS TRUE',
        'RETURN CASE WHEN FALSE THEN ''ab'' ELSE 1 END AS z NEXT LET x TYPED STRING = z RETURN x=''ab'''
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q||' AS v') t(v boolean);
            RAISE EXCEPTION 'unexpected dynamic assignment in %',q;
        EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
END $dynamic_target_filters$;
DELETE FROM type_resolution.nodes WHERE 'Assign'=ANY(labels);

-- §4.14.4.3 and §22.10. A property frame cannot supply a DATE,
-- a byte string or a constructed value. Evaluate the original input
-- first, retaining an earlier diagnostic or the actual null.
DO $frame_assignment_targets$
DECLARE
    item record;
    dest text;
    q text;
    state text;
    detail text;
    hit boolean;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('n.i','22G03'), ('n.b','22G03'), ('COALESCE(n.m,n.s)','22G03'),
        ('NULLIF(n.i,n.b)','22G04'),
        ('CASE WHEN n.b THEN n.hi*2 ELSE n.s END','22003'),
        ('CASE WHEN n.b THEN n.i/n.z ELSE n.s END','22012'),
        ('n.m',NULL), ('NULLIF(n.i,n.i)',NULL)
    ) t(src,err) LOOP
        FOREACH dest IN ARRAY ARRAY['DATE','LIST<INT8>','RECORD {i INT8}','BYTES','NULL',
                                     'LOCAL TIME','ZONED TIME','LOCAL DATETIME','ZONED DATETIME'] LOOP
            FOREACH q IN ARRAY ARRAY[
                'MATCH (n:Numbers) LET x TYPED '||dest||' = '||item.src||' RETURN x IS NULL AS v',
                'MATCH (n:Numbers) RETURN {v:'||item.src||'} AS r NEXT LET x TYPED '||dest||
                ' = r.v RETURN x IS NULL AS v'
            ] LOOP
                BEGIN
                    SELECT v INTO STRICT hit FROM gql.request(q) t(v boolean);
                    ASSERT hit AND item.err IS NULL,q;
                EXCEPTION WHEN SQLSTATE '22G03' OR SQLSTATE '22G04' OR numeric_value_out_of_range
                    OR division_by_zero THEN
                    GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE,detail=PG_EXCEPTION_DETAIL;
                    ASSERT state=item.err AND detail='Status: error: data exception - '||
                        CASE state WHEN '22G03' THEN 'invalid value type'
                                   WHEN '22G04' THEN 'values not comparable'
                                   WHEN '22003' THEN 'numeric value out of range'
                                   ELSE 'division by zero' END,q||' '||state;
                END;
                ROLLBACK;
            END LOOP;
        END LOOP;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'RETURN {v:ZONED TIME ''23:45:00+03:30''} AS r NEXT LET x TYPED LOCAL TIME = r.v
            RETURN CAST(x AS STRING)=''03:15:00'' AS v',
        'RETURN {v:ZONED DATETIME ''2024-01-31T23:45:00+03:30''} AS r
            NEXT LET x TYPED LOCAL DATETIME = r.v
            RETURN CAST(x AS STRING)=''2024-02-01T03:15:00'' AS v',
        'RETURN DATE ''2021-02-03'' AS d NEXT LET x TYPED DATE = d RETURN x IS TYPED DATE AS v',
        'RETURN TIME ''12:34:56+03:00'' AS d NEXT LET x TYPED LOCAL TIME = d
            RETURN x IS TYPED LOCAL TIME AS v',
        'RETURN LOCAL DATETIME ''2020-01-01T12:34:56'' AS d NEXT LET x TYPED ZONED DATETIME = d
            RETURN x IS TYPED ZONED DATETIME AS v',
        'RETURN [3] AS l NEXT LET x TYPED LIST<INT8> = l RETURN x IS TYPED LIST<INT8> AS v',
        'RETURN {i:4} AS r NEXT LET x TYPED RECORD {i INT8} = r RETURN x.i=4 AS v'
    ] LOOP
        SELECT v INTO STRICT hit FROM gql.request(q) t(v boolean);
        ASSERT hit,q;
    END LOOP;
END $frame_assignment_targets$;

-- §14.7 and §22.10 SR 4–8. NEXT cannot conceal a known input
-- shape from a typed LET, including one discarded before execution.
DO $next_assignment_inputs$
DECLARE
    q text;
    hit boolean;
    detail text;
BEGIN
    FOREACH q IN ARRAY ARRAY[
        'RETURN [3] AS a NEXT LET x TYPED DATE = a RETURN x IS NULL AS v',
        'RETURN [3] AS a NEXT LET x TYPED DATE = a RETURN TRUE AS v',
        'RETURN [3] AS a NEXT RETURN LET x TYPED DATE = a IN x IS NULL END AS v',
        'RETURN [3] AS a NEXT RETURN a AS b NEXT LET x TYPED DATE = b RETURN TRUE AS v',
        'RETURN [3] AS a NEXT RETURN {v:a} AS r NEXT LET x TYPED DATE = r.v RETURN TRUE AS v',
        'RETURN {u:{v:[3]}} AS r NEXT RETURN r.u AS u NEXT LET x TYPED DATE = u.v RETURN TRUE AS v',
        'RETURN [3] AS a NEXT RETURN {v:a} AS r NEXT LET x TYPED RECORD {v DATE} = r RETURN TRUE AS v',
        'RETURN {v:[3]} AS r NEXT LET x TYPED RECORD {v LIST<BOOLEAN>} = r RETURN TRUE AS v',
        'RETURN {v:[3]} AS r NEXT LET x TYPED RECORD {w LIST<INT8>} = r RETURN TRUE AS v',
        'RETURN {v:[3]} AS r NEXT LET x TYPED TIME = r RETURN TRUE AS v',
        'MATCH (n:Empty) RETURN [3] AS a NEXT LET x TYPED DATE = a RETURN TRUE AS v',
        'RETURN [3] AS a NEXT LET x TYPED DATE|BOOLEAN = a RETURN TRUE AS v',
        'RETURN [3] AS a NEXT LET x TYPED RECORD {v DATE} = {v:a} RETURN TRUE AS v',
        'RETURN [3] AS a NEXT LET x TYPED LIST<DATE> = [a] RETURN TRUE AS v',
        'RETURN [3] AS a NEXT LET x TYPED DATE = COALESCE(a,a) RETURN TRUE AS v',
        'RETURN [3] AS a NEXT LET x TYPED DATE = CASE WHEN TRUE THEN a ELSE a END RETURN TRUE AS v',
        'RETURN [3] AS a NEXT LET x TYPED DATE = NULLIF(a,a) RETURN TRUE AS v',
        'RETURN [[1],[2]] AS a NEXT LET x TYPED LIST<DATE> = a RETURN TRUE AS v',
        'RETURN {v:1} AS r NEXT RETURN {u:r} AS s NEXT LET x TYPED RECORD {u RECORD {v BOOLEAN}} = s RETURN TRUE AS v',
        'RETURN [3] AS a NEXT RETURN {a:a,b:a} AS r NEXT '||
        repeat('RETURN {a:r,b:r} AS r NEXT ',20)||'LET x TYPED DATE = r RETURN TRUE AS v'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) t(v boolean);
            RAISE EXCEPTION 'missed incompatible NEXT input %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM='incompatible GQL assignment to LET variable "x"' AND
                   detail='Status: error: syntax error or access rule violation',q||' '||SQLERRM;
        END;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'RETURN [3] AS a NEXT LET x TYPED LIST<INT8> = a RETURN x IS TYPED LIST<INT8> AS v',
        'RETURN {v:[3]} AS r NEXT LET x TYPED LIST<INT8> = r.v RETURN x IS TYPED LIST<INT8> AS v',
        'RETURN [3] AS a NEXT LET x TYPED DATE|LIST<INT8> = a RETURN x IS TYPED LIST<INT8> AS v',
        'RETURN {v:[3]} AS r NEXT LET x TYPED RECORD {v LIST<INT8>} = r RETURN x IS TYPED RECORD {v LIST<INT8>} AS v',
        'RETURN [] AS a NEXT LET x TYPED LIST<BOOLEAN> = a RETURN x IS TYPED LIST<BOOLEAN> AS v',
        'RETURN {i:NULL} AS a NEXT LET x TYPED RECORD {i DATE} = a RETURN x IS TYPED RECORD {i DATE} AS v',
        'RETURN [3] AS a NEXT RETURN LET x TYPED LIST<INT8> = a IN x IS NOT NULL END AS v',
        'RETURN [3] AS a NEXT RETURN a AS b NEXT LET x TYPED LIST<INT8> = b RETURN x IS NOT NULL AS v',
        'RETURN [3] AS a NEXT RETURN {v:a} AS r NEXT LET x TYPED LIST<INT8> = r.v RETURN x IS NOT NULL AS v'
    ] LOOP
        SELECT v INTO STRICT hit FROM gql.request(q) t(v boolean);
        ASSERT hit,q;
    END LOOP;
END $next_assignment_inputs$;

-- §§4.17.3 and 22.10 GR 4 a. The store test is the same after a
-- NEXT, in a LET expression, and for a nested result whose carrier
-- alone cannot identify its declared type.
DO $assignment_null_sites$
DECLARE
    item record;
    target text;
    source text;
    prefix text;
    statement text;
    diagnostic text;
    outcome boolean;
    carry boolean;
    scoped boolean;
    material boolean;
BEGIN
    PERFORM gql.create_graph('assignment_null_sites');
    PERFORM gql.request('USE assignment_null_sites INSERT (:N {v:1})-[:E]->(:N {v:2})');
    COMMIT;
    FOR item IN SELECT * FROM (VALUES
        ('MATCH (n:N) WHERE n.v=1', 'n.missing', 'INT', 'INT NOT NULL', true),
        ('OPTIONAL MATCH (n:Missing)', 'n', 'NODE', 'NODE NOT NULL', true),
        ('OPTIONAL MATCH ()-[e:Missing]->()', 'e', 'EDGE', 'EDGE NOT NULL', true),
        ('MATCH (n:N) WHERE n.v=1', 'CASE WHEN n.v<>1 THEN [1] END',
         'LIST<INT>', 'LIST<INT> NOT NULL', true),
        ('MATCH (n:N) WHERE n.v=1', 'CASE WHEN n.v<>1 THEN {a:1} END',
         'RECORD {a INT}', 'RECORD {a INT} NOT NULL', true),
        ('MATCH (n:N) WHERE n.v=1', 'n.missing', 'ANY<BOOL|INT>',
         'ANY<BOOL NOT NULL|INT NOT NULL>', true),
        ('MATCH (n:N) WHERE n.v=1', 'n', 'NODE', 'NODE NOT NULL', false),
        ('MATCH (n:N) WHERE n.v=1', '{a:n.missing}', 'RECORD {a INT}',
         'RECORD {a INT} NOT NULL', false)
    ) t(match, expr, nullable, required, missing) LOOP
        FOREACH carry IN ARRAY ARRAY[false,true] LOOP
            FOREACH scoped IN ARRAY ARRAY[false,true] LOOP
                FOREACH material IN ARRAY ARRAY[false,true] LOOP
                    prefix := 'USE assignment_null_sites ' || item.match || ' ';
                    source := item.expr;
                    IF carry THEN
                        prefix := prefix || format('RETURN %s AS a NEXT ', source);
                        source := 'a';
                    END IF;
                    target := CASE WHEN material THEN item.required ELSE item.nullable END;
                    statement := prefix || CASE WHEN scoped THEN
                        format('RETURN LET x TYPED %s = %s IN x IS NULL END AS v', target, source)
                    ELSE
                        format('LET x TYPED %s = %s RETURN x IS NULL AS v', target, source)
                    END;
                    BEGIN
                        SELECT v INTO STRICT outcome FROM gql.request(statement) AS t(v boolean);
                        ASSERT NOT (material AND item.missing) AND outcome=item.missing, statement;
                    EXCEPTION WHEN null_value_not_allowed THEN
                        GET STACKED DIAGNOSTICS diagnostic=PG_EXCEPTION_DETAIL;
                        ASSERT material AND item.missing
                           AND diagnostic='Status: error: data exception - null value not allowed',
                           statement || ' ' || diagnostic;
                    END;
                    ROLLBACK;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('DROP GRAPH assignment_null_sites');
END $assignment_null_sites$;

-- §4.17.3. Optional typed initializers fix the destination before
-- the selection. A material destination must reject the missing arm.
DO $fixed_null_target$
DECLARE
    t record;
    scoped boolean;
    required boolean;
    test text;
    arg text;
    q text;
    actual boolean;
    target text;
    detail text;
    n int := 0;
BEGIN
    FOR t IN SELECT * FROM (VALUES
        ('BOOL','FALSE'),('INT','-17'),('DECIMAL(8,3)','1.200'),
        ('FLOAT64','1.25e0'),('STRING','''abc''')
    ) a(domain_name,lit) LOOP
        FOREACH required IN ARRAY ARRAY[false,true] LOOP
            target := t.domain_name||CASE WHEN required THEN ' NOT NULL' ELSE '' END;
            FOREACH scoped IN ARRAY ARRAY[false,true] LOOP
                FOREACH test IN ARRAY ARRAY['TRUE','FALSE','UNKNOWN'] LOOP
                    arg := format('CASE WHEN %s THEN %s END',test,t.lit);
                    q := CASE WHEN scoped THEN
                        format('RETURN LET x TYPED %s = %s IN x IS NULL END AS v',target,arg)
                    ELSE
                        format('LET x TYPED %s = %s RETURN x IS NULL AS v',target,arg)
                    END;
                    BEGIN
                        SELECT v INTO STRICT actual FROM gql.request(q) AS outrow(v boolean);
                        ASSERT actual=(test<>'TRUE') AND NOT (actual AND required),q;
                    EXCEPTION WHEN null_value_not_allowed THEN
                        GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                        ASSERT required AND test<>'TRUE' AND
                            detail='Status: error: data exception - null value not allowed',q;
                    END;
                    ROLLBACK;
                    n := n+1;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=60,n;
END $fixed_null_target$;

-- Optional PROPERTY VALUE targets include all four tagged families.
-- A first-fit conversion can make equal numbers lose their original tag.
DO $property_value_assignment$
DECLARE
    item record;
    target text;
    form text;
    q text;
    args gql.parameter[];
    actual bytea;
    original bytea;
    n integer := 0;
    rejected integer := 0;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('flag',gql.pack_property_scalar(TRUE)),
        ('string',gql.pack_property_scalar(decode('610062','hex'))),
        ('empty',gql.pack_property_scalar(decode('','hex'))),
        ('int',gql.pack_property_scalar(-7)),
        ('odd',gql.pack_exact_scalar(9007199254740993.00)),
        ('big',gql.pack_exact_scalar(1e400)),
        ('tiny',gql.pack_exact_scalar(1e-16383)),
        ('float',gql.pack_property_scalar(1.25::float8)),
        ('minus',gql.pack_property_scalar('-0'::float8)),
        ('bnull',gql.pack_null_parameter('boolean')),
        ('nnull',gql.pack_null_parameter('numeric',4)),
        ('snull',gql.pack_null_parameter('text'))
    ) x(name,v) LOOP
        args := ARRAY[ROW('p',item.v)::gql.parameter];
        original := CASE WHEN item.name NOT IN ('bnull','nnull','snull')
                         THEN gql.property_scalar_send(item.v) END;
        FOREACH target IN ARRAY ARRAY['PROPERTY VALUE','ANY PROPERTY VALUE',
                                      'PROPERTY VALUE NOT NULL','ANY PROPERTY VALUE NOT NULL'] LOOP
            FOREACH form IN ARRAY ARRAY['LET x TYPED %s = $p RETURN x AS v',
                                        'RETURN LET x TYPED %s = $p IN x END AS v'] LOOP
                q := format(form,target);
                BEGIN
                    IF item.name IN ('flag','bnull') THEN
                        SELECT gql.property_scalar_send(gql.pack_property_scalar(v)) INTO STRICT actual
                            FROM gql.request(q,args) t(v boolean);
                    ELSE
                        SELECT gql.property_scalar_send(v) INTO STRICT actual
                            FROM gql.request(q,args) t(v gql.property_scalar);
                    END IF;
                    ASSERT actual IS NOT DISTINCT FROM original AND
                        (original IS NOT NULL OR target NOT LIKE '% NOT NULL'),q;
                    n := n+1;
                EXCEPTION WHEN null_value_not_allowed THEN
                    ASSERT original IS NULL AND target LIKE '% NOT NULL',q;
                    rejected := rejected+1;
                END;
                ROLLBACK;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=84 AND rejected=12;
    -- An unchecked integer tag is still invalid in the assignment ABI,
    -- even after a matching component.
    BEGIN
        PERFORM gql._assign_scalar(gql.pack_property_scalar(true),ARRAY[1,0,0,0,2,0,0,0]);
        RAISE EXCEPTION 'accepted an unrestricted INT conversion';
    EXCEPTION WHEN SQLSTATE '22023' THEN
        ASSERT SQLERRM='invalid GQL assignment component';
    END;
    ROLLBACK;
END $property_value_assignment$;

-- §22.10 GR 4 b. Use the original property frames for NEXT
-- constructor assignments. Every consumer must see the same store,
-- including a field projected after a sibling has overflowed.
DO $next_frame_assignment$
DECLARE
    q text;
    item record;
    state text;
    detail text;
    hit boolean;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('[128]','LIST<INT8>','x IS NOT NULL','22003'),
        ('[1.25e0]','LIST<INT8>','x IS NOT NULL','22003'),
        ('[1,NULL]','LIST<INT8>[1]','x=[1]',NULL),
        ('[NULL]','LIST<INT8 NOT NULL>','x IS NOT NULL','22004'),
        ('{v:[128]}','RECORD {v LIST<INT8>}','x IS NOT NULL','22003'),
        ('[{v:128}]','LIST<RECORD {v INT8}>','x IS NOT NULL','22003'),
        ('[n.p]','LIST<INT8>','x IS NOT NULL','22003'),
        ('[n.p]','DATE|LIST<INT8>','x IS TYPED LIST<INT8>','22003'),
        ('[n.p]','BOOLEAN|LIST<INT8>','x IS NOT NULL','22003'),
        ('[n.i]','LIST<RECORD {v INT8}>','x IS NOT NULL','22G03'),
        ('[n.m]','LIST<INT8 NOT NULL>','x IS TYPED LIST<INT8>','22004'),
        ('[n.i,n.i]','LIST<INT8>[1]','x IS NOT NULL','2202F'),
        ('[n.p,n.s]','LIST<INT8>','x IS NOT NULL','22G03'),
        ('[[n.p]]','LIST<LIST<INT8>>','x IS NOT NULL','22003'),
        ('{v:[n.p]}','RECORD {v LIST<INT8>}','x IS NOT NULL','22003'),
        ('{a:n.i,b:n.p}','RECORD {a INT8,b INT8}','x.a=7','22003'),
        ('[n.m]','LIST<INT8>','x IS TYPED LIST<INT8>',NULL),
        ('[n.i,n.m]','LIST<INT8>[1]','x=[7]',NULL),
        ('[n.p]','LIST<INT8>|LIST<FLOAT>','x IS TYPED LIST<FLOAT>',NULL),
        ('[n.p]','LIST<INT8|FLOAT>','x IS TYPED LIST<FLOAT>',NULL),
        ('{z:n.s}','RECORD {z CHAR(3)}','x.z=''x  ''',NULL),
        ('[n.s]','LIST<CHAR(3)>','x=[''x  '']',NULL),
        -- The binary64 representation of 1/10 differs from exact decimal 0.1.
        ('[n.i/70]','LIST<FLOAT>','x<>[0.1] AND x=[1e-1]',NULL),
        ('[n.i/70]','LIST<FLOAT>','NULLIF(x,[1e-1]) IS NULL',NULL),
        ('[n.i/70]','LIST<FLOAT>','NULLIF(x,[0.1])=[1e-1]',NULL),
        ('{v:n.i/70}','RECORD {v FLOAT}','NULLIF(x,{v:0.1})={v:1e-1}',NULL)
    ) t(src,dest,pred,err) LOOP
        FOREACH q IN ARRAY ARRAY[
            'MATCH (n:Numbers) RETURN '||item.src||' AS a NEXT LET x TYPED '||item.dest||
            ' = a RETURN '||item.pred||' AS v',
            'MATCH (n:Numbers) RETURN {a:n.b,v:'||item.src||',z:n.s} AS r NEXT LET x TYPED '||item.dest||
            ' = r.v RETURN '||item.pred||' AS v'
        ] LOOP
            BEGIN
                SELECT v INTO STRICT hit FROM gql.request(q) t(v boolean);
                ASSERT hit AND item.err IS NULL,q;
            EXCEPTION WHEN SQLSTATE '22G03' OR SQLSTATE '2202F' OR numeric_value_out_of_range
                OR null_value_not_allowed THEN
                GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE,detail=PG_EXCEPTION_DETAIL;
                ASSERT state=item.err AND detail LIKE 'Status: error: data exception - %',q||' '||state;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
    ASSERT (SELECT v='["x  "]'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN [n.s] AS a NEXT LET x TYPED LIST<CHAR(3)> = a RETURN x AS v') t(v jsonb));
    ASSERT (SELECT v FROM gql.request(
        'MATCH (n:Numbers) RETURN [n.i] AS a NEXT LET x TYPED LIST<FLOAT> = a
         RETURN x NEXT RETURN x IS TYPED LIST<FLOAT> AS v') t(v boolean));
    -- Only members present in a varying list must satisfy NOT NULL.
    -- The selected suffix may contain NULL even when the count varies.
    FOR item IN SELECT * FROM (VALUES
        ('CASE WHEN n.b THEN [n.p] ELSE [n.p,n.p] END','LIST<INT8>','x IS NOT NULL','22003'),
        ('CASE WHEN n.b THEN [n.i] ELSE [n.i,n.s] END','LIST<INT8 NOT NULL>','x=[7]',NULL),
        ('CASE WHEN n.b THEN [n.m] ELSE [] END','LIST<INT8 NOT NULL>','x IS NOT NULL','22004'),
        ('CASE WHEN n.b THEN [] ELSE [n.i] END','LIST<INT8 NOT NULL>','x=[]',NULL),
        ('CASE WHEN n.b THEN [n.i,n.m] ELSE [] END','LIST<INT8 NOT NULL>[1]','x=[7]',NULL),
        ('CASE WHEN n.b THEN [n.i,n.i] ELSE [] END','LIST<INT8>[1]','x IS NOT NULL','2202F')
    ) t(src,dest,pred,err) LOOP
        q := 'MATCH (n:Numbers) RETURN '||item.src||' AS a NEXT LET x TYPED '||item.dest||
             ' = a RETURN '||item.pred||' AS v';
        BEGIN
            SELECT v INTO STRICT hit FROM gql.request(q) t(v boolean);
            ASSERT hit AND item.err IS NULL,q;
        EXCEPTION WHEN SQLSTATE '2202F' OR numeric_value_out_of_range OR null_value_not_allowed THEN
            GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE;
            ASSERT state=item.err,q||' '||state;
        END;
        ROLLBACK;
    END LOOP;
END $next_frame_assignment$;

-- §22.10 GR 4. The second store consumes the first store's result,
-- including padding and truncation. Every store must check overflow.
-- A projected FLOAT of integral value must keep its runtime type.
DO $assignment_stages$
DECLARE
    item record;
    q text;
    prefix text;
    suffix text;
    hit boolean;
    state text;
    detail text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('[n.p]', 'LIST<INT8>|LIST<FLOAT>', 'x IS TYPED LIST<FLOAT>', NULL),
        ('[n.p]', 'LIST<INT8|FLOAT>', 'x IS TYPED LIST<FLOAT>', NULL),
        ('[[n.p]]', 'LIST<LIST<INT8>>|LIST<LIST<FLOAT>>', 'x IS TYPED LIST<LIST<FLOAT>>', NULL),
        ('{v:n.p}', 'RECORD {v INT8}|RECORD {v FLOAT}', 'x.v IS TYPED FLOAT', NULL),
        ('{v:[n.p]}', 'RECORD {v LIST<INT8>}|RECORD {v LIST<FLOAT>}',
         'x IS TYPED RECORD {v LIST<FLOAT>}', NULL),
        ('[n.i/70]', 'LIST<FLOAT>', 'NULLIF(x,[0.1])=[1e-1]', NULL),
        ('[n.i,n.m]', 'LIST<INT8>[1];LIST<INT8 NOT NULL>', 'x=[7]', NULL),
        ('[n.i,n.m]', 'LIST<INT8>;LIST<INT8 NOT NULL>', 'x IS NOT NULL', '22004'),
        ('{v:[n.i,n.m],a:n.p}', 'RECORD {v LIST<INT8>[1],a INT64};RECORD {v LIST<INT8 NOT NULL>,a INT64}',
         'x={v:[7],a:2147483648}', NULL),
        ('[n.s]', 'LIST<CHAR(3)>;LIST<STRING>', 'x=[''x  '']', NULL),
        ('[n.p]', 'LIST<INT8>;LIST<FLOAT>', 'x IS NOT NULL', '22003'),
        ('[n.p]', 'LIST<FLOAT>;LIST<INT8>', 'x IS NOT NULL', '22003'),
        ('[n.p]', 'LIST<FLOAT>;LIST<INT64>', 'x IS TYPED LIST<INT64>', NULL),
        ('{v:n.p,b:n.i}', 'RECORD {v INT8,b INT8};RECORD {v FLOAT,b INT8}', 'x.b=7', '22003'),
        ('{v:n.p,b:n.i}', 'RECORD {v FLOAT,b INT8};RECORD {v INT8,b INT8}', 'x.b=7', '22003')
    ) t(src,dest,pred,err) LOOP
        FOREACH prefix IN ARRAY ARRAY[
            'LET x TYPED %s = '||item.src,
            'RETURN '||item.src||' AS a NEXT LET x TYPED %s = a',
            'RETURN {a:n.b,v:'||item.src||',z:n.s} AS r NEXT LET x TYPED %s = r.v'
        ] LOOP
            IF strpos(item.dest,';')>0 THEN
                prefix := format(replace(prefix,'LET x TYPED','LET y TYPED'),split_part(item.dest,';',1))||
                    ' LET x TYPED '||split_part(item.dest,';',2)||' = y';
            ELSE
                prefix := format(prefix,item.dest);
            END IF;
            FOREACH suffix IN ARRAY ARRAY['', 'RETURN x NEXT ', 'RETURN x AS o NEXT RETURN o AS x NEXT '] LOOP
                q := 'MATCH (n:Numbers) '||prefix||' '||suffix||'RETURN '||item.pred||' AS v';
                BEGIN
                    SELECT v INTO STRICT hit FROM gql.request(q) t(v boolean);
                    ASSERT hit AND item.err IS NULL,q;
                EXCEPTION WHEN numeric_value_out_of_range OR null_value_not_allowed THEN
                    GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE,detail=PG_EXCEPTION_DETAIL;
                    ASSERT state=item.err AND detail LIKE 'Status: error: data exception - %',q||' '||state;
                END;
                ROLLBACK;
            END LOOP;
        END LOOP;
    END LOOP;
END $assignment_stages$;

-- Non-terminal LIST widths must not consume the next named field.
DO $record_list_width$
DECLARE
    item record;
    q text;
    rec text;
    hit boolean;
    state text;
    detail text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('[n.p]', '[n.i,n.i]', 'LIST<INT8>', 'x IS NOT NULL', '22003'),
        ('[n.i]', '[n.p,n.p]', 'LIST<INT8 NOT NULL>', 'x=[7]', NULL),
        ('[n.i,n.m]', '[n.i]', 'LIST<INT8 NOT NULL>', 'x IS NOT NULL', '22004'),
        ('[n.i,n.m]', '[n.i]', 'LIST<INT8>[1]', 'x=[7]', NULL),
        ('[n.i,n.i]', '[n.i]', 'LIST<INT8>[1]', 'x IS NOT NULL', '2202F'),
        ('[n.m]', '[]', 'LIST<INT8 NOT NULL>', 'x IS NOT NULL', '22004'),
        ('[]', '[n.m]', 'LIST<INT8 NOT NULL>', 'x=[]', NULL),
        ('[n.p]', '[n.i,n.i]', 'LIST<INT8>|LIST<FLOAT>', 'x IS TYPED LIST<FLOAT>', NULL)
    ) t(a,b,dest,pred,err) LOOP
        FOREACH rec IN ARRAY ARRAY['{v:%s,a:n.b,z:n.s}', '{a:n.b,v:%s,z:n.s}', '{a:n.b,z:n.s,v:%s}'] LOOP
            q := 'MATCH (n:Numbers) RETURN '||
                format(rec,'CASE WHEN n.b THEN '||item.a||' ELSE '||item.b||' END')||
                ' AS r NEXT LET x TYPED '||item.dest||' = r.v RETURN r.a AND r.z=''x'' AND '||
                item.pred||' AS v';
            BEGIN
                SELECT v INTO STRICT hit FROM gql.request(q) t(v boolean);
                ASSERT hit AND item.err IS NULL,q;
            EXCEPTION WHEN numeric_value_out_of_range OR null_value_not_allowed OR SQLSTATE '2202F' THEN
                GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE,detail=PG_EXCEPTION_DETAIL;
                ASSERT state=item.err AND detail LIKE 'Status: error: data exception - %',q||' '||state;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
    ASSERT (SELECT v FROM gql.request(
        'MATCH (n:Numbers) RETURN {v:CASE WHEN n.b THEN [n.i] ELSE [n.i,n.i] END,z:n.s} AS r
         NEXT RETURN r IS TYPED RECORD {v LIST<INT8>[1], z STRING}
              AND r IS NOT TYPED RECORD {v LIST<INT8>[1], b STRING}
              AND r IS NOT TYPED RECORD {v LIST<INT8>[1], z INT8} AS v') t(v boolean));
END $record_list_width$;

-- §22.10 GR 4. Assign the complete record, including the selected
-- LIST. A scalar sibling cannot bypass conversion of that LIST.
DO $record_assignment_width$
DECLARE
    item record;
    q text;
    key text;
    src text;
    dest text;
    prefix text;
    suffix text;
    hit boolean;
    state text;
    detail text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('CASE WHEN n.b THEN [n.p] ELSE [n.i,n.i] END', 'LIST<INT8>', '22003'),
        ('CASE WHEN n.b THEN [n.p,n.p] ELSE [n.i] END', 'LIST<INT8>', '22003'),
        ('CASE WHEN n.b THEN [n.p] ELSE [n.i] END', 'LIST<FLOAT>', NULL),
        ('CASE WHEN n.b THEN [n.i] ELSE [n.p,n.p] END', 'LIST<INT8 NOT NULL>', NULL),
        ('CASE WHEN n.b THEN [n.i,n.m] ELSE [n.i] END', 'LIST<INT8 NOT NULL>', '22004'),
        ('CASE WHEN n.b THEN [n.i,n.m] ELSE [n.i] END', 'LIST<INT8 NOT NULL>[1]', NULL),
        ('CASE WHEN n.b THEN [n.i,n.i] ELSE [n.i] END', 'LIST<INT8>[1]', '2202F'),
        ('CASE WHEN n.b THEN [n.m] ELSE [] END', 'LIST<INT8 NOT NULL>', '22004'),
        ('CASE WHEN n.b THEN [] ELSE [n.m] END', 'LIST<INT8 NOT NULL>', NULL),
        ('CASE n.b WHEN TRUE THEN [n.p] ELSE [n.i,n.i] END', 'LIST<FLOAT>', NULL),
        ('COALESCE([n.p],[n.i,n.i])', 'LIST<INT8>', '22003')
    ) t(choice,target,err) LOOP
        FOREACH key IN ARRAY ARRAY['v','zz'] LOOP
            src := format('{a:n.b,%s:%s,z:n.s}',key,item.choice);
            dest := format('RECORD {a BOOL,%s %s,z STRING}',key,item.target);
            FOREACH prefix IN ARRAY ARRAY[
                'LET x TYPED '||dest||' = '||src||' ',
                'RETURN '||src||' AS r NEXT LET x TYPED '||dest||' = r '
            ] LOOP
                FOREACH suffix IN ARRAY ARRAY[
                    'RETURN x.a AND x.z=''x'' AS v',
                    'RETURN x.'||key||' IS TYPED '||item.target||' AS v',
                    'RETURN x NEXT RETURN x IS TYPED '||dest||' AS v'
                ] LOOP
                    q := 'MATCH (n:Numbers) '||prefix||suffix;
                    BEGIN
                        SELECT v INTO STRICT hit FROM gql.request(q) t(v boolean);
                        ASSERT hit AND item.err IS NULL,q;
                    EXCEPTION WHEN numeric_value_out_of_range OR null_value_not_allowed OR SQLSTATE '2202F' THEN
                        GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE,detail=PG_EXCEPTION_DETAIL;
                        ASSERT state=item.err AND detail LIKE 'Status: error: data exception - %',q||' '||state;
                    END;
                    ROLLBACK;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
END $record_assignment_width$;

-- One fixed sibling loses NULL suffix positions while the other
-- LIST chooses a runtime type and length. Preserve both through NEXT.
DO $record_sibling_widths$
DECLARE
    q text;
    prefix text;
    suffix text;
    src constant text := '{a:[n.i,n.m,n.m,n.m,n.m],z:n.s,zz:CASE WHEN n.b THEN [n.p] ELSE [n.i,n.i] END}';
    dest constant text := 'RECORD {a LIST<INT8>[3], z STRING, zz LIST<INT8>|LIST<FLOAT>}';
    narrow constant text := 'RECORD {a LIST<INT8 NOT NULL>[1], z STRING, zz LIST<INT8>|LIST<FLOAT>}';
BEGIN
    FOREACH prefix IN ARRAY ARRAY[
        'LET x TYPED '||dest||' = '||src||' ',
        'RETURN '||src||' AS r NEXT LET x TYPED '||dest||' = r '
    ] LOOP
        FOREACH suffix IN ARRAY ARRAY[
            'RETURN x.a IS TYPED LIST<INT8>[3] AND x.a IS NOT TYPED LIST<INT8>[2]
             AND x.zz IS TYPED LIST<FLOAT> AND x.z=''x'' AS v',
            'RETURN x NEXT RETURN x IS TYPED RECORD {a LIST<INT8>[3],z STRING,zz LIST<FLOAT>[1]}
             AND x.a IS NOT TYPED LIST<INT8>[2] AS v',
            'RETURN x NEXT LET y TYPED '||narrow||' = x RETURN y NEXT
             RETURN y.a=[7] AND y.zz IS TYPED LIST<FLOAT> AND y.z=''x'' AS v'
        ] LOOP
            q := 'MATCH (n:Numbers) '||prefix||suffix;
            ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
        END LOOP;
    END LOOP;
END $record_sibling_widths$;

-- A sibling field moves together with all its nested leaves. Literal
-- values still require their selected LIST to be checked at the store.
DO $record_assignment_positions$
DECLARE
    item record;
    q text;
    src text;
    dest text;
    prefix text;
    detail text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('[n.i,n.i]', 'LIST<INT8>', 'x.b=[7,7]'),
        ('{v:[n.i,n.i],s:n.s}', 'RECORD {v LIST<INT8>,s STRING}', 'x.b={v:[7,7],s:''x''}'),
        ('[7,7]', 'LIST<INT8>', 'x.b=[7,7]')
    ) t(sibling,target,pred) LOOP
        src := '{a:CASE WHEN n.b THEN [128] ELSE [1,2] END,b:'||item.sibling||'}';
        FOREACH prefix IN ARRAY ARRAY[
            'LET x TYPED %s = '||src||' ',
            'RETURN '||src||' AS r NEXT LET x TYPED %s = r '
        ] LOOP
            dest := 'RECORD {a LIST<FLOAT>,b '||item.target||'}';
            q := 'MATCH (n:Numbers) '||format(prefix,dest)||
                'RETURN x NEXT RETURN x.a IS TYPED LIST<FLOAT> AND '||item.pred||' AS v';
            ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
            dest := 'RECORD {a LIST<INT8>,b '||item.target||'}';
            q := 'MATCH (n:Numbers) '||format(prefix,dest)||'RETURN '||item.pred||' AS v';
            BEGIN
                PERFORM * FROM gql.request(q) t(v boolean);
                ASSERT false,q;
            EXCEPTION WHEN numeric_value_out_of_range THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                ASSERT detail LIKE 'Status: error: data exception - %',q;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
END $record_assignment_positions$;

-- [] is present even when its internal slot is NULL. The sibling
-- fields still require assignment and their own type checks.
DO $record_empty_slot$
DECLARE
    item record;
    q text;
    prefix text;
    hit boolean;
    detail text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('{a:[],b:n.p}','RECORD {a LIST<INT8>,b FLOAT}','x.a=[] AND x.b IS TYPED FLOAT',NULL),
        ('{a:[],b:n.p}','RECORD {a LIST<INT8>,b INT8}','x.a=[]','22003'),
        ('{a:[],b:n.m}','RECORD {a LIST<INT8> NOT NULL,b FLOAT NOT NULL}','x.a=[]','22004'),
        ('{a:[],b:[n.m],c:n.p}','RECORD {a LIST<INT8>,b LIST<INT8>,c FLOAT}',
         'x.a=[] AND x.b IS NOT TYPED LIST<INT8 NOT NULL> AND x.c IS TYPED FLOAT',NULL),
        ('{a:[],b:CASE WHEN n.b THEN [n.p] ELSE [n.i,n.i] END}',
         'RECORD {a LIST<INT8> NOT NULL,b LIST<FLOAT>}','x.a=[] AND x.b IS TYPED LIST<FLOAT>',NULL),
        ('{a:[],b:CASE WHEN n.b THEN [n.p] ELSE [n.i,n.i] END}',
         'RECORD {a LIST<INT8> NOT NULL,b LIST<INT8>}','x.a=[]','22003')
    ) t(src,dest,pred,err) LOOP
        FOREACH prefix IN ARRAY ARRAY[
            'LET x TYPED '||item.dest||' = '||item.src,
            'RETURN '||item.src||' AS r NEXT LET x TYPED '||item.dest||' = r',
            'RETURN {a:n.b,v:'||item.src||',z:n.s} AS r NEXT LET x TYPED '||item.dest||' = r.v'
        ] LOOP
            q := 'MATCH (n:Numbers) '||prefix||' RETURN x NEXT RETURN '||item.pred||' AS v';
            BEGIN
                SELECT v INTO STRICT hit FROM gql.request(q) t(v boolean);
                ASSERT hit AND item.err IS NULL,q;
            EXCEPTION WHEN numeric_value_out_of_range OR null_value_not_allowed THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                ASSERT SQLSTATE=item.err AND detail LIKE 'Status: error: data exception - %',q;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
END $record_empty_slot$;

-- §20.7 and §22.10. Independent LIST choices in one RECORD have
-- independent lengths. NULL, [] and [NULL] are different values.
DO $independent_list_slots$
DECLARE
    item record;
    q text;
    src text;
    target text;
    prefix text;
    suffix text;
    hit boolean;
    state text;
    detail text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('CASE WHEN NOT n.b THEN [n.p] END','LIST<INT8 NOT NULL>',
         'n.s','STRING','x.a IS NULL AND x.b=''x''',NULL),
        ('CASE WHEN NOT n.b THEN [n.p] END','LIST<INT8> NOT NULL',
         'n.s','STRING','x.b=''x''','22004'),
        ('CASE WHEN n.b THEN [n.p] END','LIST<INT8>',
         'n.s','STRING','x.b=''x''','22003'),
        ('CASE WHEN n.b THEN [n.m] END','LIST<INT8 NOT NULL>',
         'n.s','STRING','x IS NOT NULL','22004'),
        ('CASE WHEN n.b THEN [n.p] ELSE [n.i,n.i] END','LIST<INT8>',
         'CASE WHEN n.b THEN [n.p] ELSE [n.i,n.i] END','LIST<FLOAT>','x IS NOT NULL','22003'),
        ('CASE WHEN n.b THEN [n.p] ELSE [n.i,n.i] END','LIST<FLOAT>',
         'CASE WHEN n.b THEN [n.p] ELSE [n.i,n.i] END','LIST<INT8>','x IS NOT NULL','22003'),
        ('CASE WHEN n.b THEN [n.p] ELSE [n.i,n.i] END','LIST<FLOAT>',
         'CASE WHEN n.b THEN [n.i,n.i] ELSE [n.p] END','LIST<INT8>',
         'x.a IS TYPED LIST<FLOAT>[1] AND x.b=[7,7]',NULL),
        ('CASE WHEN n.b THEN [] ELSE [n.i] END','LIST<INT8 NOT NULL>',
         'CASE WHEN n.b THEN [n.m] ELSE [n.i,n.i] END','LIST<FLOAT>',
         'x.a=[] AND x.b IS NOT NULL AND x.b IS NOT TYPED LIST<FLOAT NOT NULL>',NULL),
        ('CASE WHEN n.b THEN [n.i,n.m] ELSE [n.i] END','LIST<INT8 NOT NULL>[1]',
         'CASE WHEN n.b THEN [n.p] ELSE [n.i,n.i] END','LIST<FLOAT>','x.a=[7]',NULL),
        ('CASE WHEN n.b THEN [n.i,n.i] ELSE [n.i] END','LIST<INT8>[1]',
         'CASE WHEN n.b THEN [n.p] ELSE [n.i,n.i] END','LIST<FLOAT>','x IS NOT NULL','2202F'),
        ('CASE WHEN NOT n.b THEN [n.i] END','LIST<INT8>',
         'CASE WHEN NOT n.b THEN [n.i] END','LIST<FLOAT>','x.a IS NULL AND x.b IS NULL',NULL)
    ) t(a,ta,b,tb,pred,err) LOOP
        src := format('{a:%s,b:%s}',item.a,item.b);
        target := format('RECORD {a %s,b %s}',item.ta,item.tb);
        FOREACH prefix IN ARRAY ARRAY[
            'LET x TYPED '||target||' = '||src,
            'RETURN '||src||' AS r NEXT LET x TYPED '||target||' = r'
        ] LOOP
            FOREACH suffix IN ARRAY ARRAY[' RETURN '||item.pred, ' RETURN x NEXT RETURN '||item.pred,
                                          ' RETURN x NEXT RETURN x IS TYPED '||target] LOOP
                q := 'MATCH (n:Numbers) '||prefix||suffix||' AS v';
                BEGIN
                    SELECT v INTO STRICT hit FROM gql.request(q) t(v boolean);
                    ASSERT hit AND item.err IS NULL,q;
                EXCEPTION WHEN numeric_value_out_of_range OR null_value_not_allowed OR SQLSTATE '2202F' THEN
                    GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE,detail=PG_EXCEPTION_DETAIL;
                    ASSERT state=item.err AND detail LIKE 'Status: error: data exception - %',q||' '||state;
                END;
                ROLLBACK;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT (SELECT v FROM gql.request(
        'MATCH (n:Numbers) RETURN {a:CASE WHEN n.b THEN [n.i] ELSE [n.i,n.i] END,
        b:CASE WHEN NOT n.b THEN [n.i] END} AS r NEXT
        RETURN r.a AS a,r.b AS b NEXT RETURN a=[7] AND b IS NULL AS v') t(v boolean));
    ASSERT (SELECT v FROM gql.request(
        'MATCH (n:Numbers) RETURN {a:CASE WHEN n.b THEN [] ELSE [n.i] END,
        b:CASE WHEN n.b THEN [n.m] ELSE [n.i,n.i] END} AS r NEXT
        LET y TYPED LIST<INT8 NOT NULL> = r.a RETURN y=[] AND r.b IS NOT TYPED LIST<INT8 NOT NULL> AS v') t(v boolean));
    -- The inner RECORD already has slot tags. A nullable outer
    -- CASE must not interpret its scalar tail as a LIST constructor.
    ASSERT (SELECT x='{"a":[7],"b":"x"}'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN {r:CASE WHEN n.b THEN {a:CASE WHEN n.b THEN [n.i] END,b:n.s} END}
         AS m NEXT RETURN m.r AS r NEXT RETURN r AS x') t(x jsonb));
    ASSERT (SELECT x='{"a":null,"b":"x"}'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN {r:CASE WHEN n.b THEN {a:CASE WHEN NOT n.b THEN [n.i] END,b:n.s} END}
         AS m NEXT RETURN m.r AS r NEXT RETURN r AS x') t(x jsonb));
    ASSERT (SELECT x IS NULL FROM gql.request(
        'MATCH (n:Numbers) RETURN {r:CASE WHEN NOT n.b THEN {a:CASE WHEN n.b THEN [n.i] END,b:n.s} END}
         AS m NEXT RETURN m.r AS r NEXT RETURN r AS x') t(x jsonb));
    ASSERT (SELECT x='{"a":null,"b":[]}'::jsonb FROM gql.request(
        'MATCH (n:Numbers) LET r TYPED RECORD {a LIST<INT8>,b LIST<INT64>}
         = {a:CASE WHEN NOT n.b THEN [n.i] END,b:[]} RETURN r AS x') t(x jsonb));
    ASSERT (SELECT x='{"a":null,"b":[]}'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN CASE WHEN n.b THEN {a:CASE WHEN NOT n.b THEN [n.i] END,b:[]}
         ELSE {a:[n.i],b:[n.p]} END AS r NEXT RETURN r AS x') t(x jsonb));
    ASSERT (SELECT x='{"b":null}'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN {a:CASE WHEN n.b THEN [n.i] END,
        z:{b:CASE WHEN NOT n.b THEN [n.i,n.i] END}} AS y NEXT RETURN y.z AS r NEXT RETURN r AS x') t(x jsonb));
    ASSERT (SELECT x='{"b":[],"c":"x"}'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN {a:CASE WHEN n.b THEN [n.i] END,
        z:{b:CASE WHEN n.b THEN [] ELSE [n.i] END,c:n.s}} AS y NEXT
        LET r TYPED RECORD {b LIST<INT64>,c STRING} = y.z RETURN r AS x') t(x jsonb));
    BEGIN
        PERFORM FROM gql.request(
            'MATCH (n:Numbers) RETURN {a:CASE WHEN n.b THEN [n.i] END,
            z:{b:CASE WHEN NOT n.b THEN [n.i] END,c:n.s}} AS y NEXT
            LET r TYPED RECORD {b LIST<INT64> NOT NULL,c STRING} = y.z RETURN r AS x') t(x jsonb);
        RAISE EXCEPTION 'nullable child assigned to a NOT NULL list';
    EXCEPTION WHEN null_value_not_allowed THEN
        GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
        ASSERT detail LIKE 'Status: error: data exception - %';
    END;
    ROLLBACK;
    ASSERT (SELECT x='{"p":{"b":null,"c":7}}'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN {a:CASE WHEN n.b THEN [n.i] END,
        z:{p:{b:CASE WHEN NOT n.b THEN [n.i,n.i] END,c:n.i}}} AS y
        NEXT RETURN y.z AS r NEXT RETURN r AS x') t(x jsonb));
    ASSERT (SELECT x='{"p":[null]}'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN {a:CASE WHEN n.b THEN [n.i] END,
        z:{p:[CASE WHEN NOT n.b THEN [n.i] END]}} AS y
        NEXT RETURN y.z AS r NEXT RETURN r AS x') t(x jsonb));
    ASSERT (SELECT x='[{"b":null}]'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN {z:{p:[{b:CASE WHEN NOT n.b THEN [n.i] END}]}} AS y
        NEXT RETURN y.z AS r NEXT RETURN r.p AS q NEXT RETURN q AS x') t(x jsonb));
    ASSERT (SELECT x='{"p":{"b":[]},"s":"x"}'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN {a:CASE WHEN n.b THEN [n.i] END,
        z:{p:{b:CASE WHEN n.b THEN [] ELSE [n.i] END},s:n.s}} AS y
        NEXT RETURN y.z AS r NEXT RETURN r AS x') t(x jsonb));
    -- All result arms share the same offset for presence tags.
    ASSERT (SELECT x='{"a":[7],"z":[]}'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN CASE WHEN NOT n.b THEN
         {a:CASE WHEN NOT n.b THEN [n.i] END,z:CASE WHEN n.b THEN [] ELSE [n.i] END}
         ELSE {a:[n.i],z:[]} END AS y NEXT RETURN y AS x') t(x jsonb));
    ASSERT (SELECT x='[null]'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN CASE WHEN NOT n.b THEN
         {a:CASE WHEN NOT n.b THEN [n.i] END,z:CASE WHEN n.b THEN [] ELSE [n.i,n.i] END}
         ELSE {a:[n.i],z:[n.m]} END AS y NEXT RETURN y.z AS r NEXT RETURN r AS x') t(x jsonb));
    ASSERT (SELECT x='{"a":[7],"z":[7]}'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN {a:[n.i],z:[n.i]} AS a,
        {a:CASE WHEN NOT n.b THEN [n.i] END,z:CASE WHEN n.b THEN [n.i,n.i] ELSE [n.i] END} AS b
        NEXT RETURN CASE WHEN FALSE THEN b ELSE a END AS y NEXT RETURN y AS x') t(x jsonb));
    ASSERT (SELECT x='{"a":[7],"z":[null]}'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN {a:[n.i],z:[n.m]} AS a,
        {a:CASE WHEN NOT n.b THEN [n.i] END,z:CASE WHEN n.b THEN [n.i,n.i] ELSE [n.i] END} AS b
        NEXT RETURN CASE WHEN TRUE THEN a ELSE b END AS y NEXT RETURN y AS x') t(x jsonb));
END $independent_list_slots$;

-- When the two arms exchange fixed and nullable LISTs, the fixed
-- sibling can move to a different slot without gaining tags of its own.
DO $swapped_slots$
DECLARE
    fixed_first constant text :=
      '{a:[n.p,n.i],b:CASE WHEN NOT n.b THEN [n.p,n.i] END}';
    fixed_last constant text :=
      '{a:CASE WHEN NOT n.b THEN [n.p,n.i] END,b:[n.p,n.i]}';
    choice text;
    q text;
BEGIN
    FOREACH choice IN ARRAY ARRAY[
        'CASE WHEN n.b THEN '||fixed_first||' ELSE '||fixed_last||' END',
        'CASE WHEN NOT n.b THEN '||fixed_last||' ELSE '||fixed_first||' END'
    ] LOOP
        q := 'MATCH (n:Numbers) RETURN '||choice||' AS r NEXT RETURN r.b AS z NEXT RETURN z AS x';
        ASSERT (SELECT x IS NULL FROM gql.request(q) t(x jsonb)),q;
        q := 'MATCH (n:Numbers) RETURN '||choice||' AS r NEXT RETURN r.a AS z NEXT RETURN z AS x';
        ASSERT (SELECT x='[2147483648,7]'::jsonb FROM gql.request(q) t(x jsonb)),q;
    END LOOP;
    -- Maximum widths belong to different arms. The narrow assignment
    -- discards only the selected NULL suffix and preserves the other LIST.
    ASSERT (SELECT x='{"a":[7],"b":[null]}'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN CASE WHEN NOT n.b THEN {a:[n.i],b:[n.p,n.i,n.i]}
         WHEN n.b THEN {a:[n.i,n.m],b:[n.m]} ELSE {a:[],b:[]} END AS r NEXT
         LET y TYPED RECORD {a LIST<INT64 NOT NULL>[1],b LIST<INT64>} = r
         RETURN y NEXT LET x TYPED RECORD {a LIST<INT64>,b LIST<INT64>} = y RETURN x') t(x jsonb));
    ASSERT (SELECT x='{"a":[7],"m":"x","b":[null]}'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN CASE WHEN n.b THEN {a:[n.i,n.m],m:n.s,b:[n.m]}
         ELSE {a:[n.i],m:n.s,b:[n.p,n.i,n.i]} END AS r NEXT
         LET y TYPED RECORD {a LIST<INT64 NOT NULL>[1],m STRING,b LIST<INT64>} = r
         RETURN y NEXT LET x TYPED RECORD {a LIST<INT64>,m STRING,b LIST<INT64>} = y RETURN x') t(x jsonb));
    BEGIN
        PERFORM FROM gql.request(
            'MATCH (n:Numbers) RETURN CASE WHEN n.b THEN {a:[n.i,n.i],b:[n.m]}
             ELSE {a:[n.i],b:[n.p,n.i,n.i]} END AS r NEXT
             LET y TYPED RECORD {a LIST<INT64>[1],b LIST<INT64>} = r
             RETURN y NEXT RETURN y.b AS x') t(x jsonb);
        RAISE EXCEPTION 'discarded a non-NULL suffix';
    EXCEPTION WHEN SQLSTATE '2202F' THEN
        ASSERT SQLERRM='value does not fit the declared GQL type',SQLERRM;
    END;
    ROLLBACK;
    -- LET assigns each arm before the projection. Retain its FLOAT
    -- tag even when the result has a short exact JSON representation.
    ASSERT (SELECT v FROM gql.request(
        'MATCH (n:Numbers) LET y TYPED RECORD {a LIST<INT64>,b LIST<FLOAT>} =
        CASE WHEN n.b THEN {a:[n.i,n.i],b:[n.f/10]} ELSE {a:[n.f/10],b:[n.i,n.i]} END
        RETURN y AS x NEXT RETURN x IS TYPED RECORD {a LIST<INT64>,b LIST<FLOAT>} AS v') t(v boolean));
    ASSERT (SELECT v FROM gql.request(
        'MATCH (n:Numbers) LET y TYPED RECORD {a LIST<FLOAT>,b LIST<FLOAT>} =
        CASE WHEN n.b THEN {a:[n.i],b:[n.i,n.i]} ELSE {a:[n.f/10,n.i],b:[n.i]} END
        LET x TYPED RECORD {a LIST<FLOAT>,b LIST<FLOAT>} = y RETURN x
        NEXT RETURN x IS TYPED RECORD {a LIST<FLOAT>,b LIST<FLOAT>} AS v') t(v boolean));
END $swapped_slots$;

-- A LIST of structured elements counts elements, not scalar slots.
-- A present record with NULL fields is not an absent list position.
DO $structured_slots$
DECLARE
    item record;
    q text;
    state text;
    detail text;
    doc jsonb;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('CASE WHEN n.b THEN {a:[{v:n.p}]} ELSE {a:[]} END',
         'RECORD {a LIST<RECORD {v INT8}>}', '22003'),
        ('CASE WHEN n.b THEN {a:[],b:[{v:n.m}]} ELSE {b:[],a:[{v:n.i}]} END',
         'RECORD {a LIST<RECORD {v INT64}>,b LIST<RECORD {v INT64 NOT NULL}>}', '22004'),
        ('CASE WHEN n.b THEN {a:[{v:n.i},{v:n.m}],b:[]} ELSE {a:[],b:[{v:n.i}]} END',
         'RECORD {a LIST<RECORD {v INT64}>[1],b LIST<RECORD {v INT64}>}', '2202F'),
        ('CASE WHEN n.b THEN {a:[[[n.p]]],b:[]} ELSE {a:[],b:[[[n.i]]]} END',
         'RECORD {a LIST<LIST<LIST<INT8>>>,b LIST<LIST<LIST<INT64>>>}', '22003'),
        ('{a:CASE WHEN NOT n.b THEN [[n.i]] END,b:n.s}',
         'RECORD {a LIST<LIST<INT64>> NOT NULL,b STRING}', '22004'),
        ('{a:CASE WHEN n.b THEN [{v:n.p}] ELSE [] END,b:CASE WHEN n.b THEN [] ELSE [{v:n.i}] END}',
         'RECORD {a LIST<RECORD {v INT8}>,b LIST<RECORD {v INT64}>}', '22003')
    ) t(src,dest,err) LOOP
        q := 'MATCH (n:Numbers) RETURN '||item.src||' AS r NEXT LET y TYPED '||
             item.dest||' = r RETURN y NEXT RETURN y AS x';
        BEGIN
            SELECT x INTO STRICT doc FROM gql.request(q) t(x jsonb);
            RAISE EXCEPTION 'unvalidated structured assignment % returned %',q,doc;
        EXCEPTION WHEN numeric_value_out_of_range OR null_value_not_allowed OR SQLSTATE '2202F' THEN
            GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE,detail=PG_EXCEPTION_DETAIL;
            ASSERT state=item.err AND detail LIKE 'Status: error: data exception - %',q||' '||state;
        END;
        ROLLBACK;
    END LOOP;
    ASSERT (SELECT x='{"a":[{"m":"x","v":null}],"b":[]}'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN CASE WHEN n.b THEN {b:[],a:[{v:n.m,m:n.s}]}
         ELSE {a:[],b:[{m:n.s,v:n.i}]} END AS r NEXT
         LET x TYPED RECORD {a LIST<RECORD {m STRING,v INT64}>,b LIST<RECORD {m STRING,v INT64}>} = r
         RETURN x NEXT RETURN x') t(x jsonb));
    ASSERT (SELECT x='{"a":null,"b":"x"}'::jsonb FROM gql.request(
        'MATCH (n:Numbers) LET x TYPED RECORD {a LIST<LIST<INT64> NOT NULL>,b STRING} =
         {a:CASE WHEN NOT n.b THEN [[n.i]] END,b:n.s} RETURN x NEXT RETURN x') t(x jsonb));
    ASSERT (SELECT x='{"a":[],"b":[{"v":7}]}'::jsonb FROM gql.request(
        'MATCH (n:Numbers) LET x TYPED RECORD {a LIST<RECORD {v INT64 NOT NULL}>,b LIST<RECORD {v INT64}>} =
         {a:CASE WHEN n.b THEN [] ELSE [{v:n.m}] END,b:CASE WHEN n.b THEN [{v:n.i}] ELSE [] END}
         RETURN x NEXT RETURN x') t(x jsonb));
    ASSERT (SELECT v FROM gql.request(
        'MATCH (n:Numbers) RETURN CASE WHEN n.b THEN {a:[{v:n.i}]} ELSE {a:[{v:n.i},{v:n.m}]} END AS r
         NEXT LET y TYPED LIST<RECORD {v INT64 NOT NULL}>[1] = r.a RETURN y
         NEXT RETURN y IS TYPED LIST<RECORD {v INT64 NOT NULL}>[1] AS v') t(v boolean));
    -- A NULL in one result arm may stand for an entire element of
    -- another arm. Its element tag survives slicing and reassignment.
    ASSERT (SELECT x='[null,{"m":"x","v":7}]'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN CASE WHEN n.b THEN {a:[NULL,{m:n.s,v:n.i}],b:[{m:n.s,v:n.i}]}
         ELSE {a:[{m:n.s,v:n.i}],b:[NULL,{m:n.s,v:n.i}]} END AS r
         NEXT RETURN r.a AS y NEXT LET x TYPED LIST<RECORD {m STRING,v INT64}> = y RETURN x') t(x jsonb));
    ASSERT (SELECT x='{"a":[{"v":7}]}'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN CASE WHEN n.b THEN {a:[{v:n.i},NULL]}
         ELSE {a:[NULL,{v:n.i}]} END AS r NEXT
         LET y TYPED RECORD {a LIST<RECORD {v INT64}>[1]} = r
         RETURN y NEXT LET x TYPED RECORD {a LIST<RECORD {v INT64} NOT NULL>} = y RETURN x') t(x jsonb));
    BEGIN
        PERFORM FROM gql.request(
            'MATCH (n:Numbers) RETURN CASE WHEN n.b THEN {a:[NULL,{v:n.i}]}
             ELSE {a:[{v:n.i}]} END AS r NEXT
             LET x TYPED RECORD {a LIST<RECORD {v INT64} NOT NULL>} = r RETURN x') t(x jsonb);
        RAISE EXCEPTION 'accepted a NULL record under a NOT NULL element type';
    EXCEPTION WHEN null_value_not_allowed THEN
        GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
        ASSERT detail LIKE 'Status: error: data exception - %';
    END;
    ROLLBACK;
END $structured_slots$;

-- §20.7 and §22.10. Different CASE branches can have equal physical
-- widths and different positions for an empty list or a nested NULL.
DO $alternate_stores$
DECLARE
    item record;
    q text;
    state text;
    detail text;
    doc jsonb;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('{a:[[n.p]],b:[[]]}', '{a:[[]],b:[[n.p]]}',
         'LET x TYPED RECORD {a LIST<LIST<INT8>>,b LIST<LIST<INT64>>} = r RETURN x', '22003'),
        ('{a:[[]],b:[[n.m]]}', '{a:[[n.m]],b:[[]]}',
         'LET x TYPED LIST<LIST<INT64 NOT NULL>> = r.b RETURN x', '22004'),
        ('{a:[NULL],b:[[]]}', '{a:[[]],b:[NULL]}',
         'RETURN r.a AS y NEXT LET x TYPED LIST<LIST<INT64> NOT NULL> = y RETURN x', '22004'),
        ('{a:[[],[n.i]],b:[[n.i]]}', '{a:[[n.i]],b:[[],[n.i]]}',
         'LET x TYPED LIST<LIST<INT64>>[1] = r.a RETURN x', '2202F'),
        ('{a:[{v:n.m}],b:[n.i]}', '{a:[n.i],b:[{v:n.m}]}',
         'LET y TYPED RECORD {a LIST<INT64|RECORD {v INT64}>,b LIST<INT64|RECORD {v INT64}>} = r
          RETURN y NEXT LET x TYPED LIST<INT64|RECORD {v INT64 NOT NULL}> = y.a RETURN x', '22004'),
        ('{a:[n.p],b:[{v:n.i}]}', '{a:[{v:n.i}],b:[n.p]}',
         'LET x TYPED RECORD {a LIST<INT8|RECORD {v INT64}>,b LIST<INT64|RECORD {v INT64}>} = r RETURN x', '22003')
    ) t(chosen,other,store,err) LOOP
        q := 'MATCH (n:Numbers) RETURN CASE WHEN n.b THEN '||item.chosen||
             ' ELSE '||item.other||' END AS r NEXT '||item.store;
        BEGIN
            SELECT x INTO STRICT doc FROM gql.request(q) t(x jsonb);
            RAISE EXCEPTION 'unvalidated CASE branch % returned %',q,doc;
        EXCEPTION WHEN numeric_value_out_of_range OR null_value_not_allowed OR SQLSTATE '2202F' THEN
            GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE,detail=PG_EXCEPTION_DETAIL;
            ASSERT state=item.err AND detail LIKE 'Status: error: data exception - %',q||' '||state;
        END;
        ROLLBACK;
    END LOOP;
    ASSERT (SELECT x='[[]]'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN CASE WHEN NOT n.b THEN {a:[[n.p]],b:[[]]}
         ELSE {a:[[]],b:[[n.p]]} END AS r NEXT RETURN r.a AS a
         NEXT LET x TYPED LIST<LIST<INT8 NOT NULL>> = a RETURN x') t(x jsonb));
    ASSERT (SELECT x='[[7]]'::jsonb FROM gql.request(
        'MATCH (n:Numbers) RETURN CASE WHEN n.b THEN {a:[[n.i,n.m]],b:[]}
         ELSE {a:[],b:[[n.i,n.m]]} END AS r NEXT
         LET y TYPED RECORD {a LIST<LIST<INT64>[1]>,b LIST<LIST<INT64>>} = r
         RETURN y NEXT RETURN y.a AS a NEXT RETURN a AS x') t(x jsonb));
    -- A previous LET may remove a NULL inside a nested list.
    -- The retained element still needs the next destination's check.
    FOREACH q IN ARRAY ARRAY[
        'LET y TYPED RECORD {a LIST<LIST<INT64>[1]>,b LIST<LIST<INT64>>} =
         CASE WHEN n.b THEN {a:[[n.p,n.m]],b:[[]]} ELSE {a:[[]],b:[[n.i]]} END RETURN y',
        'RETURN CASE WHEN n.b THEN {a:[[n.p,n.m]],b:[[]]} ELSE {a:[[]],b:[[n.i]]} END AS r
         NEXT LET y TYPED RECORD {a LIST<LIST<INT64>[1]>,b LIST<LIST<INT64>>} = r RETURN y'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request('MATCH (n:Numbers) '||q||
                ' NEXT LET x TYPED RECORD {a LIST<LIST<INT8>>,b LIST<LIST<INT64>>} = y RETURN x') t(x jsonb);
            RAISE EXCEPTION 'skipped assignment after truncation in %',q;
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
            ASSERT detail LIKE 'Status: error: data exception - %';
        END;
        ROLLBACK;
    END LOOP;
END $alternate_stores$;

-- §20.7 and §22.10. A single CASE can have more than two distinct
-- constructor shapes. Preserve each shape through projection and LET.
DO $fixed_alternatives$
DECLARE
    item record;
    q text;
    state text;
    detail text;
    doc jsonb;
    target constant text := 'LIST<INT8 | LIST<INT8 NOT NULL> | RECORD {v INT8 NOT NULL}>';
    wide constant text := 'LIST<INT64 | LIST<INT64> | RECORD {v INT64}>';
    path text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('WHEN n.b THEN {a:[n.p]} WHEN NOT n.b THEN {a:[[n.m]]} ELSE {a:[{v:n.i}]}','22003'),
        ('WHEN NOT n.b THEN {a:[n.p]} WHEN n.b THEN {a:[[n.m]]} ELSE {a:[{v:n.i}]}','22004'),
        ('WHEN NOT n.b THEN {a:[n.i]} WHEN NOT n.b THEN {a:[[n.i]]} ELSE {a:[{v:n.p}]}','22003'),
        ('WHEN NOT n.b THEN {a:[n.i]} WHEN NOT n.b THEN {a:[[]]}
          WHEN NOT n.b THEN {a:[[n.i]]} ELSE {a:[{v:n.m}]}','22004')
    ) t(branches,err) LOOP
        FOREACH path IN ARRAY ARRAY[
            'LET x TYPED '||target||' = r.a RETURN x',
            'RETURN r.a AS v NEXT LET x TYPED '||target||' = v RETURN x NEXT RETURN x',
            'LET y TYPED RECORD {a '||wide||'} = r RETURN y NEXT LET x TYPED '||target||' = y.a RETURN x'
        ] LOOP
            q := 'MATCH (n:Numbers) RETURN CASE '||item.branches||' END AS r NEXT '||path;
            BEGIN
                SELECT x INTO STRICT doc FROM gql.request(q) t(x jsonb);
                RAISE EXCEPTION 'unvalidated alternative % returned %',q,doc;
            EXCEPTION WHEN numeric_value_out_of_range OR null_value_not_allowed THEN
                GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE,detail=PG_EXCEPTION_DETAIL;
                ASSERT state=item.err AND detail LIKE 'Status: error: data exception - %',q||' '||state;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
    q := 'MATCH (n:Numbers) RETURN CASE WHEN NOT n.b THEN {a:[n.p]} WHEN n.b THEN {a:[[]]}
          WHEN n.b THEN {a:[[n.m]]} ELSE {a:[{v:n.m}]} END AS r NEXT LET x TYPED '||
          target||' = r.a RETURN x NEXT RETURN x';
    ASSERT (SELECT x='[[]]'::jsonb FROM gql.request(q) t(x jsonb)),q;
    q := 'MATCH (n:Numbers) RETURN CASE WHEN NOT n.b THEN {a:[n.p]} WHEN NOT n.b THEN {a:[[n.i]]}
          WHEN NOT n.b THEN {a:[{v:n.i}]} END AS r NEXT LET x TYPED '||target||' = r.a RETURN x NEXT RETURN x';
    ASSERT (SELECT x IS NULL FROM gql.request(q) t(x jsonb)),q;
    -- NEXT can carry each alternative separately before the CASE.
    FOREACH path IN ARRAY ARRAY[
        'WHEN sel THEN a1 ELSE a2',
        'WHEN sel THEN a1 WHEN NOT sel THEN a2 ELSE a3'
    ] LOOP
        q := 'MATCH (n:Numbers) RETURN {a:[n.p],b:n.s} AS a1,{a:[[n.m]],b:n.s} AS a2,
              {a:[{v:n.i}],b:n.s} AS a3,n.b AS sel NEXT RETURN CASE '||path||
              ' END AS r NEXT RETURN r.a AS a NEXT LET x TYPED '||target||' = a RETURN x';
        BEGIN
            PERFORM FROM gql.request(q) t(x jsonb);
            RAISE EXCEPTION 'skipped previously projected alternative in %',q;
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
            ASSERT detail LIKE 'Status: error: data exception - %';
        END;
        ROLLBACK;
    END LOOP;
    -- A repeated reference already carries its shape discriminator.
    ASSERT (SELECT v FROM gql.request(
        'MATCH (n:Numbers) RETURN CASE WHEN n.b THEN {x:[n.f/10]} WHEN NOT n.b THEN {x:[]}
         ELSE {x:n.i} END AS x NEXT RETURN COALESCE(x,x) AS x
         NEXT RETURN x={x:[0.1e0]} AND x<>{x:[0.1]} AS v') t(v boolean));
    ASSERT (SELECT v FROM gql.request(
        'MATCH (n:Numbers) RETURN CASE WHEN NOT n.b THEN {x:[n.f/10]} WHEN n.b THEN {x:[]}
         ELSE {x:n.i} END AS x NEXT RETURN x.x AS k NEXT RETURN k=[] AND k IS NOT NULL AS v') t(v boolean));
    -- A missing member is NULL. It cannot disable validation of the
    -- same field on a different branch.
    FOREACH path IN ARRAY ARRAY[
        'WHEN n.b THEN {a:[n.p],b:n.s} ELSE {b:n.s}',
        'WHEN NOT n.b THEN {a:[],b:n.s} WHEN n.b THEN {a:[n.p],b:n.s} ELSE {b:n.s}'
    ] LOOP
        q := 'MATCH (n:Numbers) RETURN CASE '||path||' END AS r NEXT LET x TYPED '||
             target||' = r.a RETURN x NEXT RETURN x';
        BEGIN
            PERFORM FROM gql.request(q) t(x jsonb);
            RAISE EXCEPTION 'skipped present field in %',q;
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
            ASSERT detail LIKE 'Status: error: data exception - %';
        END;
        ROLLBACK;
    END LOOP;
    q := 'MATCH (n:Numbers) RETURN CASE WHEN n.b THEN {b:n.s}
          WHEN NOT n.b THEN {a:[[n.m]],b:n.s} ELSE {a:[n.p],b:n.s} END AS r NEXT LET y TYPED '||target;
    ASSERT (SELECT x IS NULL FROM gql.request(q||' = r.a RETURN y NEXT RETURN y AS x') t(x jsonb));
    BEGIN
        PERFORM FROM gql.request(q||' NOT NULL = r.a RETURN y NEXT RETURN y AS x') t(x jsonb);
        RAISE EXCEPTION 'accepted a missing field under a NOT NULL type';
    EXCEPTION WHEN null_value_not_allowed THEN
        GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
        ASSERT detail LIKE 'Status: error: data exception - %';
    END;
    ROLLBACK;
END $fixed_alternatives$;

-- Check the declared result type separately from the SQL JSONB carrier.
-- A null record has no field value even if its field type is material.
CREATE FUNCTION pg_temp.null_site(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_null_site' LANGUAGE C STRICT;
DO $nullable_record_sites$
DECLARE
    item record;
    q text;
    value jsonb;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('RECORD {v INT64 NOT NULL}', 'NULL', 'RETURN r.v AS v', true, NULL::jsonb),
        ('RECORD {v INT64 NOT NULL}', 'NULL', 'RETURN r NEXT RETURN r.v AS v', true, NULL),
        ('RECORD {v INT64 NOT NULL}', 'COALESCE(NULL,NULL)', 'RETURN r NEXT RETURN r.v AS v', true, NULL),
        ('RECORD {v INT64 NOT NULL}', '{v:1}', 'RETURN r NEXT RETURN r.v AS v', true, '1'),
        ('RECORD {v INT64 NOT NULL} NOT NULL', '{v:1}', 'RETURN r NEXT RETURN r.v AS v', false, '1'),
        ('RECORD {a RECORD {v INT64 NOT NULL} NOT NULL}', 'NULL',
         'RETURN r NEXT RETURN r.a AS s NEXT RETURN s.v AS v', true, NULL),
        ('RECORD {a RECORD {v INT64 NOT NULL} NOT NULL}', '{a:{v:1}}',
         'RETURN r NEXT RETURN r.a AS s NEXT RETURN s.v AS v', true, '1'),
        ('RECORD {a RECORD {v INT64 NOT NULL} NOT NULL} NOT NULL', '{a:{v:1}}',
         'RETURN r NEXT RETURN r.a AS s NEXT RETURN s.v AS v', false, '1')
    ) AS cases(type_name,source,suffix,nullable,expected) LOOP
        q := format('LET r TYPED %s = %s %s',item.type_name,item.source,item.suffix);
        SELECT v INTO STRICT value FROM gql.request(q) AS t(v jsonb);
        ASSERT value IS NOT DISTINCT FROM item.expected,q;
        ASSERT pg_temp.null_site(q,'EXACT NUMERIC DATA',item.nullable),q;
    END LOOP;
END $nullable_record_sites$;

-- §4.12.1 D4. For each ordered pair, probe the target's length
-- boundary and a nullable leaf independently through public IS TYPED.
CREATE TEMP TABLE bounded_bool_list_witnesses AS
WITH descriptions AS
(
    SELECT i, lim, nullable,
           format('items LIST<BOOLEAN%s>[%s] NOT NULL',
               CASE WHEN nullable THEN '' ELSE ' NOT NULL' END, lim) AS items_type
    FROM (VALUES (0,1,false), (1,1,true), (2,2,false), (3,2,true)) AS d(i,lim,nullable)
)
SELECT a.i AS src_id, b.i AS dst_id, w.kind, r.src_ok, r.dst_ok,
       CASE w.kind WHEN 0 THEN a.lim > b.lim ELSE a.nullable END AS src_expected,
       CASE w.kind WHEN 0 THEN false ELSE b.nullable END AS dst_expected,
       a.lim <= b.lim AND (NOT a.nullable OR b.nullable) AS included
FROM descriptions a CROSS JOIN descriptions b
CROSS JOIN (VALUES (0), (1)) AS w(kind)
CROSS JOIN LATERAL (SELECT format('RECORD {anchor:TRUE,items:[%s]}',
    CASE w.kind WHEN 0 THEN repeat('TRUE,',b.lim) || 'TRUE' ELSE 'NULL' END) AS literal) AS x
CROSS JOIN LATERAL gql.request(format(
    'RETURN %1$s IS TYPED RECORD {anchor BOOLEAN NOT NULL,%2$s} NOT NULL AS src_ok,
            %1$s IS TYPED RECORD {%3$s,anchor BOOLEAN NOT NULL} NOT NULL AS dst_ok',
    x.literal,a.items_type,b.items_type)) AS r(src_ok boolean,dst_ok boolean);

DO $bounded_bool_list_subtyping$
BEGIN
    ASSERT (SELECT count(*)=32 AND bool_and(src_ok IS NOT DISTINCT FROM src_expected
                                           AND dst_ok IS NOT DISTINCT FROM dst_expected)
            FROM bounded_bool_list_witnesses);
    ASSERT (SELECT count(*)=16 AND bool_and(witness_inclusion = included)
            FROM (SELECT bool_and(NOT src_ok OR dst_ok) AS witness_inclusion, included
                  FROM bounded_bool_list_witnesses GROUP BY src_id,dst_id,included) AS dirs);
END $bounded_bool_list_subtyping$;
DROP TABLE bounded_bool_list_witnesses;

-- §4.12.1 D5. Each witness is tested against both nested list headings
-- to observe inclusion separately from candidate selection and ordering.
CREATE FUNCTION pg_temp.check_site_type_relationships() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_site_type_relationships' LANGUAGE C;
DO $site_type_relationships$
DECLARE
    left_shape constant text := 'RECORD {payload RECORD {
        a LIST<BOOLEAN NOT NULL>[1] NOT NULL,b LIST<BOOLEAN NOT NULL>[2] NOT NULL
    } NOT NULL} NOT NULL';
    right_shape constant text := 'RECORD {payload RECORD {
        a LIST<BOOLEAN NOT NULL>[2] NOT NULL,b LIST<BOOLEAN NOT NULL>[1] NOT NULL
    } NOT NULL} NOT NULL';
    shared_shape constant text := 'RECORD {payload RECORD {
        a LIST<BOOLEAN NOT NULL>[2] NOT NULL,b LIST<BOOLEAN NOT NULL>[2] NOT NULL
    } NOT NULL} NOT NULL';
    required_mark constant text := 'RECORD {payload RECORD {mark BOOLEAN NOT NULL} NOT NULL} NOT NULL';
    permitted_mark constant text := 'RECORD {payload RECORD {mark BOOLEAN} NOT NULL} NOT NULL';
    item record;
    q text;
    observed_left boolean;
    observed_right boolean;
BEGIN
    ASSERT pg_temp.check_site_type_relationships();
    FOR item IN SELECT * FROM (VALUES
        ('RECORD {payload:RECORD {a:[TRUE],b:[FALSE,TRUE]}}',left_shape,right_shape,true,false,true),
        ('RECORD {payload:RECORD {a:[FALSE,TRUE],b:[TRUE]}}',left_shape,right_shape,false,true,true),
        ('RECORD {payload:RECORD {a:[TRUE],b:[FALSE]}}',left_shape,right_shape,true,true,true),
        ('RECORD {payload:RECORD {mark:TRUE}}',required_mark,permitted_mark,true,true,false),
        ('RECORD {payload:RECORD {mark:NULL}}',required_mark,permitted_mark,false,true,false)
    ) AS cases(expr,left_type,right_type,expected_l,expected_r,check_shared) LOOP
        q := format('RETURN %s IS TYPED %s AS la,%s IS TYPED %s AS lb',
                    item.expr,item.left_type,item.expr,item.right_type);
        SELECT la,lb INTO STRICT observed_left,observed_right FROM gql.request(q) t(la boolean,lb boolean);
        ASSERT observed_left IS NOT DISTINCT FROM item.expected_l
            AND observed_right IS NOT DISTINCT FROM item.expected_r,q;
        IF item.check_shared THEN
            q := format('RETURN %s IS TYPED %s AS fits',item.expr,shared_shape);
            ASSERT (SELECT count(*)=1 AND bool_and(fits) FROM gql.request(q) t(fits boolean)),q;
        END IF;
    END LOOP;

    q := format('LET v TYPED %s = RECORD {payload:RECORD {mark:NULL}}
        RETURN v AS retained NEXT RETURN retained.payload AS inner_rec
        NEXT RETURN inner_rec.mark AS val NEXT RETURN val IS NULL AS ok',permitted_mark);
    ASSERT (SELECT count(*)=1 AND bool_and(ok) FROM gql.request(q) t(ok boolean)),q;
    q := 'LET v TYPED RECORD {payload RECORD {x INT16,y FLOAT} NOT NULL} NOT NULL =
             RECORD {payload:RECORD {y:7,x:CAST(127 AS INT8)}}
          RETURN v AS retained NEXT RETURN retained.payload AS inner_rec
          NEXT RETURN inner_rec.x AS num_v, inner_rec.y AS float_v
          NEXT RETURN num_v=127 AS qx, float_v IS TYPED FLOAT AS qy, float_v=7e0 AS qz';
    ASSERT (SELECT count(*)=1 AND bool_and(qx AND qy AND qz)
            FROM gql.request(q) t(qx boolean,qy boolean,qz boolean)),q;
END $site_type_relationships$;

-- §14.2 SR10 / GR2, §22.11–12. Compare the full materialized
-- records, independent of output order and early disjoint columns.
DO $set_frames$
DECLARE
    op text;
    q text;
    detail text;
    hit boolean;
    n int;
    lhs constant text := 'MATCH (n:Numbers) RETURN 1 AS k,{x:[{f:n.f}],a:n.i} AS r ';
    rhs constant text := ' MATCH (m:Numbers) RETURN {a:m.i,x:[{f:m.f}]} AS r,1 AS k';
BEGIN
    FOREACH op IN ARRAY ARRAY['UNION ALL','OTHERWISE','UNION DISTINCT',
                                'INTERSECT','INTERSECT ALL','EXCEPT','EXCEPT ALL'] LOOP
        q := lhs || op || rhs;
        n := CASE WHEN op='UNION ALL' THEN 2 WHEN op LIKE 'EXCEPT%' THEN 0 ELSE 1 END;
        ASSERT (SELECT count(*)=n AND COALESCE(bool_and(k='1' AND r='{"a":7,"x":[{"f":1}]}'),true)
                FROM gql.request(q) t(k jsonb,r jsonb)),q;
        q := q || ' NEXT RETURN r IS TYPED RECORD{a INT,x LIST<RECORD{f FLOAT}>} AS v';
        ASSERT (SELECT count(*)=n AND COALESCE(bool_and(v IS TRUE),true)
                FROM gql.request(q) t(v boolean)),q;
        IF op IN ('UNION ALL','OTHERWISE') THEN
            CONTINUE;
        END IF;
        -- Even an empty INTERSECT must check all cross-input pairs.
        FOREACH q IN ARRAY ARRAY[
            lhs || op || replace(replace(rhs,'m.f','m.s'),'1 AS k','2 AS k'),
            'MATCH (n:Numbers) RETURN n.i AS v ' || op ||
                ' MATCH (m:Numbers) RETURN m.b AS v',
            'MATCH (n:Numbers) RETURN [n.i,n.s] AS v ' || op ||
                ' MATCH (m:Numbers) RETURN [m.i,m.b] AS v'
        ] LOOP
            BEGIN
                PERFORM FROM gql.request(q || ' NEXT RETURN TRUE AS v') t(v boolean);
                RAISE EXCEPTION 'missed comparison in %',q;
            EXCEPTION WHEN SQLSTATE '22G04' THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                ASSERT detail='Status: error: data exception - values not comparable',q;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
    -- No material value on the other side. Two incompatible values
    -- on the same side alone do not cause a cross-input failure.
    q := 'MATCH (n:Numbers) RETURN {x:n.i} AS y UNION ALL
          MATCH (n:Numbers) RETURN {x:n.s} AS y INTERSECT
          MATCH (n:Numbers) RETURN {x:n.missing} AS y NEXT RETURN TRUE AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(v boolean)),q;
    q := 'MATCH (n:Numbers) WHERE FALSE RETURN {x:n.i} AS y OTHERWISE
          MATCH (n:Numbers) RETURN {x:n.f} AS y NEXT RETURN y.x IS TYPED FLOAT AS v';
    SELECT v INTO STRICT hit FROM gql.request(q) t(v boolean);
    ASSERT hit,q;
    q := 'MATCH (n:Numbers) RETURN {k:n.i,s:TRUE} AS y UNION ALL
          MATCH (n:Numbers) WHERE FALSE RETURN {s:1,k:n.i} AS y NEXT RETURN TRUE AS v';
    BEGIN
        PERFORM FROM gql.request(q) t(v boolean);
        RAISE EXCEPTION 'property hid an incompatible sibling';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    -- The shared NEXT input and the set check use separate WITH scopes.
    FOREACH q IN ARRAY ARRAY[
        'CALL { RETURN 1 AS a NEXT MATCH (n:Numbers) RETURN n.i AS z
            UNION DISTINCT MATCH (m:Numbers) RETURN m.u AS z } RETURN z=7 AS v',
        'CALL { MATCH (n:Numbers) RETURN n.i AS a NEXT RETURN a AS z
            UNION DISTINCT RETURN a AS z } RETURN z=7 AS v'
    ] LOOP
        SELECT v INTO STRICT hit FROM gql.request(q) t(v boolean);
        ASSERT hit,q;
    END LOOP;
    -- Do not let the first branch determine whether reading a field
    -- keeps its approximate tag. The decimal images coincide.
    FOREACH q IN ARRAY ARRAY[
        'MATCH (n:Numbers) RETURN {x:1,z:n.i} AS y UNION ALL
         MATCH (n:Numbers) RETURN {x:1e0,z:n.i} AS y',
        'MATCH (n:Numbers) RETURN {x:1e0,z:n.i} AS y UNION ALL
         MATCH (n:Numbers) RETURN {x:1,z:n.i} AS y',
        'RETURN {x:1,z:7} AS y UNION ALL MATCH (n:Numbers) RETURN {x:n.f,z:n.i} AS y'
    ] LOOP
        ASSERT (SELECT count(*)=2 AND count(*) FILTER (WHERE v)=1
                FROM gql.request(q || ' NEXT RETURN y.x IS TYPED FLOAT AS v') t(v boolean)),q;
    END LOOP;
    ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.request(
        'MATCH (n:Numbers) RETURN {x:n.f} AS y UNION ALL RETURN {x:1e0} AS y
         NEXT RETURN y IS TYPED RECORD{x FLOAT} AS v') t(v boolean));
END $set_frames$;

-- §14.2 GR 2. A CASE without ELSE contributes an implicit NULL.
-- Conditions and selectors never supply the output field.
DO $set_choices$
DECLARE
    arm text;
    lhs text;
    rhs text;
    q text;
    hit boolean;
    op text;
BEGIN
    FOREACH arm IN ARRAY ARRAY[
        'CASE n.b WHEN FALSE THEN n.i WHEN TRUE THEN n.f END',
        'CASE WHEN n.b THEN n.f ELSE n.i END',
        'COALESCE(n.missing,n.f)',
        'NULLIF(n.f,2)'
    ] LOOP
        lhs := 'MATCH (n:Numbers) RETURN {x:[{v:'||arm||'}]} AS y';
        rhs := 'MATCH (n:Numbers) WHERE FALSE RETURN {x:[{v:1}]} AS y';
        FOREACH q IN ARRAY ARRAY[lhs||' UNION ALL '||rhs,rhs||' UNION DISTINCT '||lhs,
                                  lhs||' EXCEPT ALL '||rhs,rhs||' OTHERWISE '||lhs] LOOP
            SELECT v INTO STRICT hit FROM gql.request(q||
                ' NEXT RETURN y IS TYPED RECORD{x LIST<RECORD{v FLOAT NOT NULL}>} AS v') t(v boolean);
            ASSERT hit,q;
        END LOOP;
        FOREACH op IN ARRAY ARRAY['UNION DISTINCT','EXCEPT','EXCEPT ALL','INTERSECT','INTERSECT ALL'] LOOP
            q := lhs||' '||op||' MATCH (n:Numbers) RETURN {x:[{v:n.s}]} AS y';
            BEGIN
                PERFORM FROM gql.request(q) t(y jsonb);
                RAISE EXCEPTION 'missed conditional comparison in %',q;
            EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
    q := 'MATCH (n:Numbers) RETURN {x:CASE WHEN FALSE THEN n.f END} AS y
          UNION ALL MATCH (n:Numbers) WHERE FALSE RETURN {x:n.i} AS y
          NEXT RETURN y.x IS NULL AS v';
    SELECT v INTO STRICT hit FROM gql.request(q) t(v boolean);
    ASSERT hit,q;
END $set_choices$;


-- §23.1, §20.21 GR4. Check the data exception where it reaches the
-- host, including a second throw from a nested exception handler.
DO $division_status$
DECLARE
    args gql.parameter[] := ARRAY[
        ROW('z',gql.pack_property_scalar('-0'::float8))::gql.parameter,
        ROW('f',gql.pack_property_scalar(1::float8))::gql.parameter];
    q text;
    item text;
    prefix text;
    detail text;
    caught int := 0;
    expected constant text := 'Status: error: data exception - division by zero';
BEGIN
    FOREACH item IN ARRAY ARRAY[
        '1/0', '1/$z', '$f/0', '$f/$z', 'n.i/n.z', 'n.i/$z', 'n.f/n.z', 'n.f/$z',
        '1'||repeat('*n.i/n.i',520)||'/n.z',
        'n.f'||repeat('*$f',520)||'/$z'
    ] LOOP
        FOREACH prefix IN ARRAY ARRAY['', 'CASE '||repeat('WHEN FALSE THEN 0 ',520)||'WHEN n.b THEN '] LOOP
            FOREACH q IN ARRAY ARRAY[
                'MATCH (n:Numbers) RETURN ('||prefix||item||
                    CASE WHEN prefix='' THEN '' ELSE ' ELSE 0 END' END||') IS NULL AS hit',
                'RETURN EXISTS { MATCH (n:Numbers) WHERE ('||prefix||item||
                    CASE WHEN prefix='' THEN '' ELSE ' ELSE 0 END' END||') IS NULL RETURN n } AS hit'
            ] LOOP
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=
                    ARRAY['GA04@'||strpos(q,'MATCH (n:Numbers)')],left(q,80);
                BEGIN
                    BEGIN
                        PERFORM FROM gql.request(q,args) AS t(hit boolean);
                        RAISE EXCEPTION 'missed 22012 for %',left(q,80);
                    EXCEPTION WHEN division_by_zero THEN
                        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                        ASSERT detail = expected,left(q,80);
                        RAISE;
                    END;
                EXCEPTION WHEN division_by_zero THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT detail = expected,left(q,80);
                    caught := caught + 1;
                END;
                ROLLBACK;
                ASSERT (SELECT hit FROM gql.request('RETURN TRUE AS hit') AS t(hit boolean));
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT caught=40;
END $division_status$;


-- §4.14.4.3 and §20.7 SR 5. Cross the result alternatives in
-- both operand positions. NULL suppresses an outer product's checks,
-- but a selected primary still has to evaluate its own operators.
DO $choice_candidates$
DECLARE
    prefix constant text := 'MATCH (n:Numbers) RETURN ';
    replay constant text := 'CASE '||repeat('WHEN FALSE THEN 0 ',520)||'WHEN n.b THEN ';
    item record;
    q text;
    expr text;
    detail text;
    err text;
    frame gql.property_scalar;
    actual numeric;
    want numeric;
    digits integer;
    state text;
BEGIN
    FOR item IN WITH inputs(term,kind,x,s) AS (VALUES
        ('CASE WHEN n.b THEN n.d*4 END','exact',29,3),
        ('CASE n.i WHEN 7 THEN n.i/n.i ELSE n.d*4 END','exact',1,1000),
        ('CASE WHEN n.b THEN n.d*4 ELSE n.s END','exact',29,0),
        ('COALESCE(NULLIF(NULL,1),n.d*4,1)','exact',29,3),
        ('COALESCE(n.u,n.i/n.i)','exact',7,0),
        ('NULLIF(n.d*4,n.z)','exact',29,3),
        ('CASE WHEN n.b THEN n.f ELSE n.d*4 END','float',1,NULL),
        ('CASE WHEN NOT n.b THEN n.i ELSE NULL END','missing',NULL,NULL),
        ('CASE WHEN NOT n.b THEN n.d*4 ELSE n.s END','invalid',NULL,NULL),
        ('COALESCE(n.m,n.b,n.i/n.i)','invalid',NULL,NULL)
    )
    SELECT '('||a.term||')*('||b.term||')' AS product,
        'missing' IN (a.kind,b.kind) AS missing, 'invalid' IN (a.kind,b.kind) AS invalid,
        'float' IN (a.kind,b.kind) AS approximate,a.x*b.x AS expected,a.s+b.s AS places
    FROM inputs a CROSS JOIN inputs b LOOP
        want := item.expected;
        digits := item.places;
        state := CASE WHEN item.invalid AND NOT item.missing THEN '22G03' END;
        FOREACH expr IN ARRAY ARRAY[item.product,replay||item.product||' ELSE 0 END'] LOOP
            q := prefix||expr||' AS v';
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],item.product;
            BEGIN
                SELECT v INTO STRICT frame FROM gql.request(q) t(v gql.property_scalar);
                ASSERT state IS NULL,item.product;
                IF item.missing THEN
                    ASSERT frame IS NULL,item.product;
                ELSIF item.approximate THEN
                    ASSERT (gql.unpack_numeric_scalar(frame)).approximate=want::float8,item.product;
                ELSE
                    actual := (gql.unpack_numeric_scalar(frame)).exact;
                    ASSERT actual=want AND scale(actual)=digits,item.product;
                END IF;
            EXCEPTION WHEN SQLSTATE '22G03' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT state='22G03' AND detail='Status: error: data exception - invalid value type',item.product;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;

    FOR item IN SELECT * FROM (VALUES
        ('-(CASE WHEN n.b THEN n.x+0 END)',2147483648,0,NULL),
        ('-(CASE n.i WHEN 7 THEN n.y+0 ELSE n.i/n.i END)',9223372036854775808,0,NULL),
        ('-(CASE WHEN n.b THEN -n.w ELSE NULL END)',9223372036854775808,3,NULL),
        ('-NULLIF(n.x+0,n.z)',2147483648,0,NULL),
        ('-COALESCE(NULL,n.d*4,n.i/n.i)',-29,3,NULL),
        ('-(CASE WHEN n.b THEN n.d*4 ELSE 1/n.z END)',-29,3,NULL),
        ('-(CASE WHEN n.b THEN n.i/n.i ELSE CASE WHEN n.b THEN n.d*4 END END)',-1,1000,NULL),
        ('-(CASE WHEN n.b THEN n.x+0 ELSE n.i END)',NULL,NULL,'22003'),
        ('-(CASE WHEN n.b THEN +n.x ELSE NULL END)',NULL,NULL,'22003'),
        ('-(CASE WHEN n.b THEN n.i/n.z ELSE n.m END)*n.m',NULL,NULL,'22012')
    ) t(term,expected,places,expected_state) LOOP
        FOREACH expr IN ARRAY ARRAY[item.term,item.term||repeat('+0',520),
            item.term||repeat('*1',520),replay||item.term||' ELSE 0 END'] LOOP
            q := prefix||expr||' AS v';
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],item.term;
            BEGIN
                SELECT (gql.unpack_numeric_scalar(v)).exact INTO STRICT actual
                    FROM gql.request(q) t(v gql.property_scalar);
                ASSERT item.expected_state IS NULL AND actual=item.expected
                    AND scale(actual)=item.places,item.term;
            EXCEPTION WHEN numeric_value_out_of_range OR division_by_zero THEN
                GET STACKED DIAGNOSTICS err = RETURNED_SQLSTATE,detail = PG_EXCEPTION_DETAIL;
                ASSERT err=item.expected_state AND detail='Status: error: data exception - '||
                    CASE err WHEN '22003' THEN 'numeric value out of range' ELSE 'division by zero' END,
                    item.term||' '||err;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
END $choice_candidates$;

-- §§4.14.4.2–3, 20.7 GR 2, 22.18 SR 6 and 22.19 SR 4 d.
-- A single static integer beside a dynamic arithmetic result is
-- combined at general exact precision, even at scale zero.
DO $integer_choice_domains$
DECLARE
    args gql.parameter[];
    item record;
    op text;
    lhs text;
    q text;
    value numeric;
    via boolean;
    style integer;
    state text;
    detail text;
    expected numeric;
BEGIN
    SELECT ARRAY[ROW('r',gql.pack_node_reference('type_resolution',id))::gql.parameter]
    INTO STRICT args FROM type_resolution.nodes WHERE 'Numbers'=ANY(labels);
    FOR item IN SELECT * FROM (VALUES
        ('CASE WHEN n.b THEN n.x+0 ELSE CHAR_LENGTH("a") END',-2147483648,0,false,true),
        ('CASE WHEN n.b THEN n.d*4 ELSE CHAR_LENGTH("a") END',29,3,false,true),
        ('CASE WHEN n.b THEN n.x+0 ELSE 1 END',-2147483648,0,false,true),
        ('CASE n.b WHEN TRUE THEN n.x+0 ELSE CAST(1 AS INT) END',-2147483648,0,false,false),
        ('CASE WHEN n.b THEN CAST(n.x AS INT) ELSE n.x+0 END',-2147483648,0,false,false),
        ('CASE WHEN n.b THEN CAST(n.x AS INT64) ELSE n.x+0 END',-2147483648,0,false,false),
        ('CASE WHEN n.b THEN n.x+0 ELSE CAST(n.d AS INT) END',-2147483648,0,false,false),
        ('CASE WHEN n.b THEN n.y+0 ELSE CAST(NULL AS INT64) END',-9223372036854775808,0,false,false),
        ('COALESCE(n.x+0,CAST(NULL AS INT64))',-2147483648,0,false,false),
        ('COALESCE(CAST(n.x AS INT),n.x+0)',-2147483648,0,false,false),
        ('COALESCE(n.m+0,n.x+0,CHAR_LENGTH("a"))',-2147483648,0,false,true),
        ('COALESCE(n.m+0,CAST(n.x AS INT),n.x+0)',-2147483648,0,false,false),
        ('COALESCE(n.m+0,n.m+0,CAST(n.x AS INT))',-2147483648,0,false,false),
        ('COALESCE(n.m,n.x+0,CHAR_LENGTH("a"))',-2147483648,0,true,true),
        ('CASE WHEN n.b THEN n.x+0 ELSE n.x END',-2147483648,0,true,true),
        ('CASE WHEN n.b THEN +n.x ELSE CAST(1 AS INT) END',-2147483648,0,true,false)
    ) t(term,x,places,narrow,unflagged) LOOP
        FOREACH op IN ARRAY ARRAY['-(%)','ABS(%)','(%)*1'] LOOP
            expected := CASE WHEN op='-(%)' THEN -item.x::numeric WHEN op='ABS(%)' THEN abs(item.x::numeric) ELSE item.x END;
            state := CASE WHEN item.narrow AND op<>'(%)*1' THEN '22003' END;
            FOR style IN 0..4 LOOP
                lhs := CASE style
                    WHEN 1 THEN replace(item.term,'n.','$r.')
                    WHEN 2 THEN 'MIN('||item.term||')'
                    WHEN 3 THEN 'MAX('||item.term||')'
                    WHEN 4 THEN 'CASE '||repeat('WHEN FALSE THEN 0 ',520)||'WHEN TRUE THEN '||item.term||' ELSE 1 END'
                    ELSE item.term END;
                FOREACH via IN ARRAY ARRAY[false,true] LOOP
                    CONTINUE WHEN style IN (2,3) AND NOT via;
                    q := CASE WHEN style=1 THEN '' ELSE 'MATCH (n:Numbers) ' END||'RETURN '||
                         CASE WHEN via THEN lhs||' AS a NEXT RETURN '||replace(op,'%','a')
                              ELSE replace(op,'%',lhs) END||' AS v';
                    IF style=1 AND NOT via AND item.unflagged AND op<>'ABS(%)' THEN
                        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
                        ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
                    END IF;
                    BEGIN
                        SELECT (gql.unpack_numeric_scalar(v)).exact INTO STRICT value
                        FROM gql.request(q,args) t(v gql.property_scalar);
                        ASSERT state IS NULL AND value=expected AND scale(value)=item.places,
                            item.term||' '||style||' '||op||' '||via||' got '||coalesce(value::text,'NULL');
                    EXCEPTION WHEN numeric_value_out_of_range THEN
                        GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                        ASSERT state='22003' AND detail='Status: error: data exception - numeric value out of range',
                            item.term||' '||style||' '||op||' '||via;
                    END;
                    ROLLBACK;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
END $integer_choice_domains$;

-- §4.14.4.2. Raw GG01 leaves in the minimum RETURN DISTINCT, plus
-- controls for GQ20, GQ15 and GQ03. Reaching a selected negative
-- minimum distinguishes early selection from general exact arithmetic.
DO $leaf_candidates$
DECLARE
    item record;
    src text;
    expr text;
    q text;
    detail text;
    state text;
    want text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('f','@+9007199254740992=9007199254740992e0',NULL),
        ('p','-(-@)=2147483648',NULL),('w','-(-@)=9223372036854775808',NULL),
        ('b','@ IS TRUE',NULL),('m','@ IS UNKNOWN',NULL),('s','@ IS NORMALIZED',NULL),
        ('x','-@=1','22003'),('y','-@=1','22003'),
        ('s','@ IS TRUE','22G03'),('b','@ IS NORMALIZED','22G03'),('s','@+0=0','22G03')
    ) t(key,body,err) LOOP
        src := 'MATCH (n:Numbers) RETURN n.'||item.key||' AS t';
        expr := replace(item.body,'@','t')||' AS v';
        FOREACH q IN ARRAY ARRAY[
            'MATCH (n:Numbers) RETURN DISTINCT '||replace(item.body,'@','n.'||item.key)||' AS v',
            src||' GROUP BY n NEXT RETURN '||expr,
            src||' UNION '||src||' NEXT RETURN '||expr
        ] LOOP
            IF position(' NEXT ' IN q)=0 THEN
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
            END IF;
            BEGIN
                ASSERT (SELECT v FROM gql.request(q) t(v bool)),q;
                ASSERT item.err IS NULL,q;
            EXCEPTION WHEN SQLSTATE '22G03' OR numeric_value_out_of_range THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL,state=RETURNED_SQLSTATE;
                want := CASE state WHEN '22003' THEN 'numeric value out of range' ELSE 'invalid value type' END;
                ASSERT state=item.err AND detail='Status: error: data exception - '||want,q;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
END $leaf_candidates$;

-- The mixed choices in these fixtures are the final n CASE or COALESCE
-- sites of the expression. A replay wrapper can add a preceding CASE.
CREATE FUNCTION pg_temp.choice_input_flags(q text, n integer) RETURNS text[]
LANGUAGE sql IMMUTABLE STRICT AS $flags$
    SELECT CASE WHEN strpos(q,'MATCH (n:Numbers)')>0
                THEN ARRAY['GA04@'||strpos(q,'MATCH (n:Numbers)')] ELSE ARRAY[]::text[] END ||
        ARRAY(SELECT id||'@'||regexp_instr(q,'CASE |COALESCE[(]',1,i)
              FROM generate_series(regexp_count(q,'CASE |COALESCE[(]')-n+1,
                                   regexp_count(q,'CASE |COALESCE[(]')) i
              CROSS JOIN (VALUES ('GV65'),('GV67')) flags(id) ORDER BY i,id)
$flags$;

-- §4.14.4.2–3. Apply the strict family test to the selected result,
-- including separate character and numeric operands of LEFT/RIGHT.
-- A disjoint conditional still fails before any branch is evaluated.
DO $strict_choice_inputs$
DECLARE
    item record;
    q text;
    detail text;
    state text;
    prefix constant text := 'MATCH (n:Numbers) RETURN ';
    replay constant text := 'CASE '||repeat('WHEN FALSE THEN FALSE ',520)||'ELSE ';
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('(CASE WHEN TRUE THEN TRUE ELSE 1 END) IS TRUE',NULL,1),
        ('NOT (CASE 1 WHEN 1 THEN FALSE ELSE 1 END)',NULL,1),
        ('CASE WHEN COALESCE(TRUE,1) THEN TRUE ELSE FALSE END',NULL,1),
        ('(CASE WHEN FALSE THEN TRUE WHEN FALSE THEN 1 END) IS UNKNOWN',NULL,1),
        ('(CASE WHEN FALSE THEN TRUE WHEN FALSE THEN 1 END) IS NOT TRUE',NULL,1),
        ('(CASE WHEN TRUE THEN TRUE ELSE 1 END) IS NOT FALSE',NULL,1),
        ('NOT (CASE WHEN TRUE THEN FALSE ELSE 1 END) IS TRUE',NULL,1),
        ('(CASE WHEN TRUE THEN TRUE ELSE 1 END) IS NOT UNKNOWN',NULL,1),
        ('NULLIF(CASE WHEN TRUE THEN TRUE ELSE 1 END,TRUE) IS UNKNOWN',NULL,1),
        ('(CASE WHEN TRUE THEN ''x'' ELSE TRUE END) IS NORMALIZED',NULL,1),
        ('CHAR_LENGTH(COALESCE(''ab'',1))=2',NULL,1),
        ('UPPER(CASE 1 WHEN 1 THEN ''a'' ELSE FALSE END)=''A''',NULL,1),
        ('TRIM(CASE WHEN TRUE THEN '' a '' ELSE 2 END)=''a''',NULL,1),
        ('RIGHT(COALESCE(''ab'',TRUE),CASE WHEN TRUE THEN 1 ELSE ''x'' END)=''b''',NULL,2),
        ('NORMALIZE(CASE WHEN TRUE THEN COALESCE(''x'',1) ELSE TRUE END)=''x''',NULL,1),
        ('(CASE WHEN TRUE THEN ''a'' ELSE FALSE END)||COALESCE(''b'',2)=''ab''',NULL,2),
        ('CASE WHEN TRUE THEN TRUE ELSE (CASE WHEN TRUE THEN 1 ELSE TRUE END) IS TRUE END',NULL,1),
        ('CASE WHEN TRUE THEN TRUE ELSE CHAR_LENGTH(COALESCE(TRUE,''x''))=1 END',NULL,1),
        ('(CASE WHEN TRUE THEN 1 ELSE TRUE END) IS TRUE','22G03',1),
        ('NOT COALESCE(1,TRUE)','22G03',1),
        ('CASE WHEN COALESCE(1,TRUE) THEN TRUE ELSE FALSE END','22G03',1),
        ('(CASE WHEN TRUE THEN TRUE ELSE ''x'' END) IS NORMALIZED','22G03',1),
        ('CHAR_LENGTH(COALESCE(TRUE,''x''))=1','22G03',1),
        ('LEFT(COALESCE(1,''ab''),COALESCE(1,FALSE))=''a''','22G03',2),
        ('RIGHT(COALESCE(''ab'',TRUE),COALESCE(FALSE,1))=''b''','22G03',2),
        ('COALESCE(''a'',FALSE)||COALESCE(2,''b'')=''ab''','22G03',2),
        ('COALESCE(FALSE,''a'')||COALESCE(''b'',2)=''ab''','22G03',2),
        ('CASE WHEN TRUE THEN TRUE ELSE (CASE WHEN TRUE THEN 1 ELSE ''x'' END) IS TRUE END','42000',1),
        ('CASE WHEN TRUE THEN TRUE ELSE CHAR_LENGTH(COALESCE(TRUE,1))=1 END','42000',1)
    ) t(expr,err,unions) LOOP
        FOREACH q IN ARRAY ARRAY[
            'RETURN '||item.expr||' AS v',
            prefix||item.expr||' AS v',
            prefix||replay||item.expr||' END AS v',
            'RETURN EXISTS { MATCH (n:Numbers) WHERE '||item.expr||' RETURN n } AS v'
        ] LOOP
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position,feature_id)=
                pg_temp.choice_input_flags(q,item.unions),right(q,140);
            BEGIN
                ASSERT (SELECT v FROM gql.request(q) t(v boolean)),right(q,140);
                ASSERT item.err IS NULL,right(q,140);
            EXCEPTION WHEN SQLSTATE '22G03' OR SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE,detail=PG_EXCEPTION_DETAIL;
                ASSERT state=item.err AND detail='Status: error: '||CASE state
                    WHEN '42000' THEN 'syntax error or access rule violation'
                    ELSE 'data exception - invalid value type' END,
                    right(q,140)||' '||state||' '||SQLERRM;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
    -- GF01 controls use the same strict numeric selection.
    FOREACH q IN ARRAY ARRAY[
        'RETURN ABS(CASE WHEN TRUE THEN -1 ELSE FALSE END)=1 AS v',
        'RETURN MOD(COALESCE(3,FALSE),COALESCE(2,''x''))=1 AS v',
        'RETURN SQRT(CASE WHEN TRUE THEN 1 ELSE FALSE END)=1 AS v'
    ] LOOP
        ASSERT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GF01'),q;
        ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
    END LOOP;
END $strict_choice_inputs$;

-- §4.14.4.2–3. A closed choice with one numeric alternative can
-- reach a strict numeric arm. Distinguish a missing operand from
-- a selected value outside that arm and from a disjoint static type.
DO $numeric_choice_arms$
DECLARE
    item record;
    q text;
    state text;
    detail text;
    prefix constant text := 'MATCH (n:Numbers) RETURN ';
    replay constant text := 'CASE '||repeat('WHEN FALSE THEN FALSE ',520)||'ELSE ';
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('+(CASE WHEN TRUE THEN 1 ELSE FALSE END)=1',NULL,1),
        ('2*(CASE 1 WHEN 1 THEN 3 ELSE ''x'' END)=6',NULL,1),
        ('COALESCE(UNKNOWN,1)+1=2',NULL,1),
        ('(CASE WHEN TRUE THEN 1e0 ELSE FALSE END)+9007199254740992=9007199254740992e0',NULL,1),
        ('(CASE WHEN TRUE THEN 9007199254740993 WHEN FALSE THEN 1e0 ELSE TRUE END)-9007199254740992=0',NULL,1),
        ('((CASE WHEN FALSE THEN TRUE WHEN FALSE THEN 1 END)+1) IS NULL',NULL,1),
        ('((CASE WHEN TRUE THEN FALSE ELSE 1 END)*NULL) IS NULL',NULL,1),
        ('(NULL/(CASE 1 WHEN 1 THEN ''x'' ELSE 0 END)) IS NULL',NULL,1),
        ('CASE WHEN TRUE THEN TRUE ELSE +(CASE WHEN TRUE THEN FALSE ELSE 1 END)=1 END',NULL,1),
        ('+(CASE WHEN TRUE THEN FALSE ELSE 1 END)=1','22G03',1),
        ('1+(CASE 1 WHEN 1 THEN ''x'' ELSE 2 END)=3','22G03',1),
        ('COALESCE(''x'',1)-1=1','22G03',1),
        ('-(CASE WHEN TRUE THEN -2147483648 ELSE FALSE END)=1','22003',1),
        ('-(CASE WHEN TRUE THEN -9223372036854775808 ELSE FALSE END)=1','22003',1),
        ('((CASE WHEN TRUE THEN 1/0 ELSE FALSE END)*NULL) IS NULL','22012',1),
        ('((CASE WHEN TRUE THEN TRUE ELSE ''x'' END)*NULL) IS NULL','42000',1),
        ('CASE WHEN TRUE THEN TRUE ELSE +(CASE 1 WHEN 1 THEN TRUE ELSE ''x'' END)=1 END','42000',1)
    ) t(expr,err,unions) LOOP
        FOREACH q IN ARRAY ARRAY[
            'RETURN '||item.expr||' AS v',
            prefix||item.expr||' AS v',
            prefix||replay||item.expr||' END AS v',
            'RETURN EXISTS { MATCH (n:Numbers) WHERE '||item.expr||' RETURN n } AS v'
        ] LOOP
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position,feature_id)=
                pg_temp.choice_input_flags(q,item.unions),right(q,120);
            BEGIN
                ASSERT (SELECT v FROM gql.request(q) t(v boolean)),right(q,120);
                ASSERT item.err IS NULL,right(q,120);
            EXCEPTION WHEN SQLSTATE '22G03' OR SQLSTATE '42000' OR numeric_value_out_of_range OR division_by_zero THEN
                GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE,detail=PG_EXCEPTION_DETAIL;
                ASSERT state=item.err AND detail='Status: error: '||CASE state
                    WHEN '42000' THEN 'syntax error or access rule violation'
                    WHEN '22G03' THEN 'data exception - invalid value type'
                    WHEN '22012' THEN 'data exception - division by zero'
                    ELSE 'data exception - numeric value out of range' END,
                    right(q,120)||' '||state||' '||SQLERRM;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
END $numeric_choice_arms$;

-- The two candidate lists are independent. A nonnumeric selection
-- in either position must fail only when the product is needed.
DO $numeric_choice_pairs$
DECLARE
    pair record;
    q text;
    detail text;
    r record;
BEGIN
    FOR pair IN WITH cases(expr,kind) AS (VALUES
        ('CASE WHEN n.b THEN 7 ELSE FALSE END','exact'),
        ('CASE n.i WHEN 7 THEN 7e0 ELSE ''x'' END','float'),
        ('COALESCE(UNKNOWN,7)','exact'),
        ('CASE WHEN n.b THEN TRUE ELSE 7 END','bad'),
        ('CASE n.i WHEN 7 THEN ''x'' ELSE 7 END','bad'),
        ('CASE WHEN NOT n.b THEN 7 WHEN NOT n.b THEN ''x'' END','missing')
    )
    SELECT '('||a.expr||')*('||b.expr||')' AS product,
           'missing' IN (a.kind,b.kind) AS missing,
           'bad' IN (a.kind,b.kind) AS invalid,
           'float' IN (a.kind,b.kind) AS approximate
        FROM cases a CROSS JOIN cases b
    LOOP
        q := 'MATCH (n:Numbers) RETURN ('||pair.product||')'||
            CASE WHEN pair.missing THEN ' IS NULL' ELSE '=49' END||' AS v';
        ASSERT ARRAY(SELECT feature_id FROM gql.flag(q) ORDER BY feature_id) =
            ARRAY['GA04','GV65','GV65','GV67','GV67'],q;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=ARRAY[1],q;
        BEGIN
            ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
            ASSERT pair.missing OR NOT pair.invalid,q;
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
            ASSERT pair.invalid AND NOT pair.missing
                AND detail='Status: error: data exception - invalid value type',q;
        END;
        ROLLBACK;
        IF NOT pair.missing AND NOT pair.invalid THEN
            SELECT (gql.unpack_numeric_scalar(v)).* INTO STRICT r
                FROM gql.request('MATCH (n:Numbers) RETURN '||pair.product||' AS v') t(v gql.property_scalar);
            ASSERT CASE WHEN pair.approximate THEN r.approximate=49 AND r.exact IS NULL
                ELSE r.exact=49 AND r.approximate IS NULL END,q;
        END IF;
    END LOOP;
END $numeric_choice_pairs$;

-- GQ20 control. The following statement sees a single reference
-- with no operands. As above, the static check precedes execution.
DO $numeric_leaf_alias$
DECLARE
    item record;
    q text;
    state text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('CASE WHEN TRUE THEN 1 ELSE ''s'' END','+t=1',NULL),
        ('CASE WHEN FALSE THEN 1 WHEN FALSE THEN ''s'' END','(+t) IS NULL',NULL),
        ('CASE WHEN TRUE THEN ''s'' ELSE 1 END','CASE WHEN TRUE THEN TRUE ELSE +t=1 END',NULL),
        ('CASE WHEN TRUE THEN ''s'' ELSE 1 END','+t=1','22G03'),
        ('CASE WHEN TRUE THEN -2147483648 ELSE FALSE END','-t=1','22003'),
        ('CASE WHEN TRUE THEN -9223372036854775808 ELSE FALSE END','-t=1','22003'),
        ('CASE WHEN TRUE THEN TRUE ELSE ''s'' END','CASE WHEN TRUE THEN TRUE ELSE +t=1 END','42000')
    ) t(src,expr,err) LOOP
        q := 'RETURN '||item.src||' AS t NEXT RETURN '||item.expr||' AS v';
        ASSERT ARRAY(SELECT feature_id FROM gql.flag(q) ORDER BY feature_id) =
            ARRAY['GQ20','GV65','GV67'],q;
        BEGIN
            ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
            ASSERT item.err IS NULL,q;
        EXCEPTION WHEN SQLSTATE '22G03' OR SQLSTATE '42000' OR numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE;
            ASSERT state=item.err,q||' '||state;
        END;
        ROLLBACK;
    END LOOP;
END $numeric_leaf_alias$;

-- §20.7 SR 5 and §22.18 SR 6–8. A nested dynamic choice keeps
-- its own numeric partition. Apply §20.7 GR 2 to the final type
-- before §20.21 selects a factor.
DO $nested_numeric_partition$
DECLARE
    args constant gql.parameter[] := ARRAY[
        ROW('a',gql.pack_exact_scalar(7.250))::gql.parameter,
        ROW('b',gql.pack_exact_scalar(0.12345))::gql.parameter,
        ROW('c',gql.pack_exact_scalar(1.1))::gql.parameter,
        ROW('d',gql.pack_exact_scalar(7.25))::gql.parameter,
        ROW('e',gql.pack_exact_scalar(1.23456))::gql.parameter];
    exact_arm constant text := 'CASE WHEN TRUE THEN $a WHEN FALSE THEN $b ELSE TRUE END';
    float_arm constant text := 'CASE 1 WHEN 1 THEN 9007199254740993 WHEN 2 THEN 1e0 ELSE FALSE END';
    replay constant text := 'CASE '||repeat('WHEN FALSE THEN 0 ',520)||'ELSE ';
    item record;
    q text;
    r record;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('+(CASE WHEN TRUE THEN 7/2 WHEN FALSE THEN (1/3)*(1/4) ELSE TRUE END)',3.5,2000,1),
        ('-(CASE WHEN TRUE THEN 7/2 WHEN FALSE THEN (1/3)*(1/4) ELSE TRUE END)',-3.5,2000,1),
        ('+(CASE WHEN n.b THEN $d WHEN FALSE THEN $e ELSE n.s END)',7.25,5,0),
        ('-(CASE WHEN n.b THEN $d WHEN FALSE THEN $e ELSE n.i+1 END)',-7.25,5,0),
        ('+(CASE WHEN n.b THEN 9007199254740993 WHEN FALSE THEN 1e0 ELSE n.m END)',9007199254740993,0,0),
        ('+(CASE WHEN n.b THEN n.d WHEN FALSE THEN $d ELSE $e END)',7.25,3,0),
        ('+(CASE WHEN n.b THEN n.f WHEN FALSE THEN $d ELSE $e END)',1,NULL,0),
        ('+('||exact_arm||')',7.25,5,0),
        ('-('||exact_arm||')',-7.25,5,0),
        ('('||exact_arm||')*$a',52.5625,8,0),
        ('$c+('||exact_arm||')',8.35,5,0),
        ('+(CASE 1 WHEN 1 THEN $d WHEN 2 THEN $b ELSE FALSE END)',7.25,5,0),
        ('+(CASE WHEN TRUE THEN '||exact_arm||' ELSE 1e0 END)',7.25,5,0),
        ('-COALESCE(NULLIF(NULL,1),'||exact_arm||',FALSE)',-7.25,5,0),
        ('+NULLIF('||exact_arm||',8)',7.25,5,0),
        ('+COALESCE($a,$b,TRUE)',7.25,3,0),
        ('+COALESCE($a,TRUE,$b)',7.25,3,0),
        ('+(CASE WHEN FALSE THEN '||float_arm||' WHEN TRUE THEN $d ELSE $e END)',7.25,5,1),
        ('+(CASE WHEN TRUE THEN '||float_arm||' ELSE $d END)',9007199254740992,NULL,1),
        ('-(CASE WHEN FALSE THEN '||exact_arm||' WHEN TRUE THEN 9007199254740993 ELSE 1e0 END)',
            -9007199254740993,0,0),
        ('+COALESCE(UNKNOWN,'||float_arm||',FALSE)',9007199254740992,NULL,1),
        ('+NULLIF('||float_arm||',8)',9007199254740992,NULL,1),
        ('+(CASE WHEN TRUE THEN CASE WHEN TRUE THEN 9007199254740993 ELSE TRUE END ELSE 1e0 END)',
            9007199254740993,0,1)
    ) t(expr,want,digits,unions) LOOP
        FOREACH q IN ARRAY ARRAY[
            'RETURN '||item.expr||' AS v',
            'MATCH (n:Numbers) RETURN '||item.expr||' AS v',
            'MATCH (n:Numbers) RETURN '||replay||item.expr||' END AS v'
        ] LOOP
            IF starts_with(q,'RETURN ') AND position('n.' IN item.expr)>0 THEN
                CONTINUE;
            END IF;
            ASSERT ARRAY(SELECT feature_id FROM gql.flag(q) ORDER BY feature_id) =
                CASE WHEN starts_with(q,'MATCH ') THEN ARRAY['GA04'] ELSE ARRAY[]::text[] END||
                array_fill('GV65'::text,ARRAY[item.unions]) ||
                array_fill('GV67'::text,ARRAY[item.unions]),right(q,200);
            -- Both quotient arms are numeric. Only the written inner
            -- CASE also has a Boolean alternative, including in replay.
            IF item.digits=2000 THEN
                ASSERT ARRAY(SELECT character_position FROM gql.flag(q)
                             WHERE feature_id IN ('GV65','GV67')) =
                       array_fill(position('CASE WHEN TRUE THEN 7/2' in q),ARRAY[2]),q;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'type_resolution') ORDER BY 1) =
                       ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY 1),q;
            END IF;
            ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=
                CASE WHEN starts_with(q,'MATCH ') THEN ARRAY[1] ELSE ARRAY[]::integer[] END,q;
            SELECT (gql.unpack_numeric_scalar(v)).* INTO STRICT r
                FROM gql.request(q,args) t(v gql.property_scalar);
            IF item.digits IS NULL THEN
                ASSERT r.approximate=item.want::float8 AND r.exact IS NULL,right(q,200);
            ELSE
                ASSERT r.exact=item.want AND scale(r.exact)=item.digits AND r.approximate IS NULL,
                    right(q,200)||' '||r::text;
            END IF;
        END LOOP;
    END LOOP;
END $nested_numeric_partition$;

DO $nested_choice_status$
DECLARE
    item record;
    q text;
    pred text;
    state text;
    detail text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('+(CASE WHEN n.b THEN 9007199254740993 WHEN FALSE THEN 1e0 ELSE n.m END)-9007199254740992=1',NULL,0),
        ('+COALESCE(UNKNOWN,CASE n.i WHEN 7 THEN 9007199254740993 WHEN 0 THEN 1e0 ELSE FALSE END)-9007199254740992=0',NULL,1),
        ('+(CASE WHEN n.b THEN CASE WHEN n.b THEN n.i ELSE TRUE END ELSE 0 END)=7',NULL,0),
        ('(-NULLIF(CASE WHEN n.b THEN 7 ELSE FALSE END,7)) IS NULL',NULL,1),
        ('-(CASE WHEN n.b THEN CASE WHEN n.b THEN n.x ELSE FALSE END ELSE 0 END)=1','22003',0),
        ('-COALESCE(NULL,CASE n.i WHEN 7 THEN n.y ELSE TRUE END,1)=1','22003',0),
        ('+COALESCE(NULLIF(NULL,1),CASE WHEN n.b THEN FALSE ELSE 1 END,1)=1','22G03',1),
        ('(n.m*(CASE WHEN n.b THEN CASE WHEN n.b THEN TRUE ELSE 1 END ELSE 2 END)) IS NULL',NULL,1),
        ('(n.m*(CASE WHEN n.b THEN CASE WHEN n.b THEN TRUE ELSE ''x'' END ELSE FALSE END)) IS NULL','42000',1),
        ('CASE WHEN n.b THEN TRUE ELSE +NULLIF(CASE WHEN n.b THEN TRUE ELSE ''x'' END,1)=1 END','42000',1)
    ) t(expr,err,unions) LOOP
        pred := 'EXISTS { MATCH (n:Numbers) WHERE '||item.expr||' RETURN n }';
        FOREACH q IN ARRAY ARRAY[
            'MATCH (n:Numbers) RETURN '||item.expr||' AS v',
            'RETURN '||pred||' AS v',
            'RETURN CASE '||repeat('WHEN FALSE THEN FALSE ',520)||'ELSE '||pred||' END AS v'
        ] LOOP
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position,feature_id)=
                pg_temp.choice_input_flags(q,item.unions),right(q,180);
            BEGIN
                ASSERT (SELECT v FROM gql.request(q) t(v bool)),right(q,180);
                ASSERT item.err IS NULL,right(q,180);
            EXCEPTION WHEN SQLSTATE '22G03' OR SQLSTATE '42000' OR numeric_value_out_of_range THEN
                GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE,detail=PG_EXCEPTION_DETAIL;
                ASSERT state=item.err AND detail='Status: error: '||CASE state
                    WHEN '42000' THEN 'syntax error or access rule violation'
                    WHEN '22G03' THEN 'data exception - invalid value type'
                    ELSE 'data exception - numeric value out of range' END,
                    right(q,180)||' '||state||' '||SQLERRM;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
END $nested_choice_status$;

-- §20.7 SR 2 (Cor.1). Compare each abbreviated WHEN with its
-- effective searched predicate. Include omitted ELSE, an unknown
-- first comparison, a wide OR list and a later matching clause.
DO $simple_when_predicates$
DECLARE
    item record;
    q text;
    v bool;
    state text;
    prefix constant text := 'MATCH (n:Numbers) RETURN CASE ';
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('n.i','7','= 7',true,NULL),('n.i','= 7','= 7',true,NULL),
        ('n.i','<> 7','<> 7',false,NULL),('n.i','< 8','< 8',true,NULL),
        ('n.i','<= 6','<= 6',false,NULL),('n.i','> 6','> 6',true,NULL),
        ('n.i','>= (4+3)','>= (4+3)',true,NULL),
        ('n.i','NULL','= NULL',false,NULL),
        ('n.i','CASE WHEN n.b THEN 7 END','= CASE WHEN n.b THEN 7 END',true,NULL),
        ('n.i','COALESCE(n.m,7)','= COALESCE(n.m,7)',true,NULL),
        ('n.m','IS NULL','IS NULL',true,NULL),
        ('n.m','IS NOT NULL','IS NOT NULL',false,NULL),
        ('n.s','IS NORMALIZED','IS NORMALIZED',true,NULL),
        ('n.s','IS NOT NFC NORMALIZED','IS NOT NFC NORMALIZED',false,NULL),
        ('n.s','IS NFD NORMALIZED','IS NFD NORMALIZED',true,NULL),
        ('n.s','IS NOT NFKC NORMALIZED','IS NOT NFKC NORMALIZED',false,NULL),
        ('n.s','IS NFKD NORMALIZED','IS NFKD NORMALIZED',true,NULL),
        ('n','n','= n',true,NULL),('n','IS NULL','IS NULL',false,NULL),
        ('n.b','TRUE','= TRUE',true,NULL),
        ('n.i','n.s','= n.s',NULL,'22G04'),
        ('n.i','IS NORMALIZED','IS NORMALIZED',NULL,'22G03'),
        ('TRUE','1','= 1',NULL,'42000'),
        ('1','IS NORMALIZED','IS NORMALIZED',NULL,'42000')
    ) t(sel,abbrev,pred,want,err) LOOP
        FOREACH q IN ARRAY ARRAY[
            prefix||item.sel||' WHEN '||item.abbrev||' THEN TRUE ELSE FALSE END AS v',
            prefix||'WHEN '||item.sel||' '||item.pred||' THEN TRUE ELSE FALSE END AS v'
        ] LOOP
            IF item.sel='TRUE' AND item.abbrev='1' THEN
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=
                       ARRAY['GA04@'||CASE WHEN position('=' IN q)>0 THEN position('=' IN q)
                                          ELSE position('1 THEN' IN q) END,'GA04@1'],q;
            ELSE
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
            END IF;
            BEGIN
                SELECT x INTO STRICT v FROM gql.request(q) t(x bool);
                ASSERT item.err IS NULL AND v=item.want,q;
            EXCEPTION WHEN SQLSTATE '42000' OR SQLSTATE '22G03' OR SQLSTATE '22G04' THEN
                GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE;
                ASSERT state=item.err,q||' '||state;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        prefix||'n.i WHEN n.m, < 6, 7 THEN TRUE WHEN 7 THEN FALSE ELSE FALSE END AS v',
        prefix||'n WHEN IS NULL, n THEN TRUE ELSE FALSE END AS v',
        prefix||'n.i WHEN 7, = (1/0) THEN TRUE ELSE FALSE END AS v',
        prefix||'n.i WHEN '||repeat('n.m, ',520)||'7 THEN TRUE ELSE FALSE END AS v',
        prefix||'n.i '||repeat('WHEN n.m THEN FALSE ',520)||'WHEN 7 THEN TRUE END AS v'
    ] LOOP
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],right(q,100);
        ASSERT (SELECT x FROM gql.request(q) t(x bool)),right(q,100);
    END LOOP;
    ASSERT (SELECT x IS NULL FROM gql.request(prefix||'n.m WHEN 7 THEN TRUE END AS v') t(x bool));
END $simple_when_predicates$;

-- §20.7 SR 2g. Flag the predicate created by each WHEN, using the
-- original suffix position. Reusing an element in a second test must
-- not expose the first test's rewritten expression.
DO $simple_when_flags$
DECLARE
    item record;
    q text;
    prefix constant text := 'MATCH (n)-[e]->(m) RETURN CASE ';
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('e','IS DIRECTED','G110'),('e','IS NOT DIRECTED','G110'),
        ('n','IS LABELED A','G111'),('n','IS NOT LABELED A','G111'),
        ('n',':A','G111'),
        ('n','IS SOURCE OF e','G112'),('n','IS NOT SOURCE OF e','G112'),
        ('m','IS DESTINATION OF e','G112'),('m','IS NOT DESTINATION OF e','G112'),
        ('n.i','IS TYPED INT','GA06'),('n.i','IS NOT :: INT','GA06')
    ) t(sel,part,id) LOOP
        FOREACH q IN ARRAY ARRAY[
            prefix||item.sel||' WHEN '||item.part||' THEN TRUE ELSE FALSE END AS v',
            prefix||'WHEN '||item.sel||' '||item.part||' THEN TRUE ELSE FALSE END AS v'
        ] LOOP
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=
                ARRAY[item.id||'@'||position(item.part IN q),'GA04@1'],q;
        END LOOP;
    END LOOP;
    q := prefix||'e WHEN IS NULL, IS DIRECTED, :A THEN TRUE WHEN IS NOT LABELED A THEN FALSE END AS v';
    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q) ORDER BY feature_id)=ARRAY['G110','G111','G111','GA04'],q;
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=ARRAY[1],q;
    -- Unlike field sets require universal comparison. The implicit
    -- equality is attributed to the first character of its operand.
    FOREACH q IN ARRAY ARRAY['RETURN CASE {a:1} WHEN {b:2} THEN 1 END AS v',
                             'RETURN CASE {a:1} WHEN = {b:2} THEN 1 END AS v'] LOOP
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q)
                     WHERE feature_id='GA04')=ARRAY[24],q;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN CASE {a:1} WHEN {a:2} THEN 1 END AS v')
                       WHERE feature_id='GA04');
    FOREACH q IN ARRAY ARRAY['IS DIRECTED','IS LABELED A',':A','IS SOURCE OF e',
                             'IS NOT DESTINATION OF e','IS TRUE'] LOOP
        BEGIN
            PERFORM * FROM gql.flag(prefix||'n.i WHEN '||q||' THEN TRUE END AS v');
            ASSERT false,q;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;
END $simple_when_flags$;

-- §19.8 SR 2–3 and §20.7 SR 2g (Cor.1). The selector in the
-- expanded predicate must be a singleton edge variable before typing NULL.
DO $simple_when_directed$
DECLARE
    fixture record;
    q text;
    expected text[];
BEGIN
    FOR q IN VALUES
        ('RETURN CASE NULL WHEN IS DIRECTED THEN TRUE ELSE FALSE END AS v'),
        ('RETURN CASE UNKNOWN WHEN IS NOT DIRECTED THEN TRUE ELSE FALSE END AS v'),
        ('RETURN CASE CAST(NULL AS STRING(12)) WHEN IS DIRECTED THEN TRUE ELSE FALSE END AS v'),
        ('RETURN CASE NULL WHEN TRUE THEN TRUE WHEN IS NOT DIRECTED THEN FALSE ELSE FALSE END AS v'),
        ('MATCH ()-[e]->() WHERE CASE NULL WHEN = (NULL), IS DIRECTED THEN TRUE ELSE FALSE END RETURN TRUE AS v'),
        ('MATCH ()-[e]->() RETURN CASE e.word WHEN IS DIRECTED THEN TRUE ELSE FALSE END AS v'),
        ('MATCH (a)-[e]->() RETURN CASE a WHEN = a THEN TRUE WHEN IS DIRECTED THEN FALSE ELSE FALSE END AS v'),
        ('MATCH (a)-[e]->() WHERE CASE a WHEN IS NOT DIRECTED THEN TRUE ELSE FALSE END RETURN TRUE AS v'),
        ('MATCH ()-[e]->{1,2}() RETURN CASE e WHEN IS DIRECTED THEN TRUE ELSE FALSE END AS v')
    LOOP
        BEGIN
            PERFORM FROM gql.request(q) t(v boolean);
            RAISE EXCEPTION 'a request accepted an invalid directed predicate: %', q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.flag(q);
            RAISE EXCEPTION 'the flagger accepted an invalid directed predicate: %', q;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.flag(q,'type_resolution');
            RAISE EXCEPTION 'the graph-aware flagger accepted an invalid directed predicate: %', q;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;

    FOR fixture IN SELECT * FROM (VALUES
        ('RETURN CASE e WHEN e THEN TRUE WHEN IS DIRECTED THEN FALSE ELSE FALSE END AS v',
         'IS DIRECTED',NULL),
        ('WHERE CASE e WHEN IS NOT DIRECTED, = e THEN TRUE ELSE FALSE END RETURN TRUE AS v',
         'IS NOT DIRECTED',NULL),
        ('RETURN CASE e WHEN IS DIRECTED THEN TRUE WHEN a THEN FALSE ELSE FALSE END AS v',
         'IS DIRECTED','a THEN')
    ) fixtures(body,suffix,comparand) LOOP
        q := 'MATCH (a)-[e]->(b) '||fixture.body;
        expected := ARRAY['GA04@1','G110@'||position(fixture.suffix IN q)];
        IF fixture.comparand IS NOT NULL THEN
            expected := expected || ('GA04@'||position(fixture.comparand IN q));
        END IF;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position)=expected,q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'type_resolution')
                     ORDER BY character_position)=expected,q;
    END LOOP;
END $simple_when_directed$;

-- §19.9 and §20.7 SR 2 (Cor.1). Each alternative tests a singleton
-- variable. NULL bound by OPTIONAL MATCH has the same truth in both spellings.
BEGIN;
SAVEPOINT simple_when_labeled;
DO $simple_when_labeled$
DECLARE
    fixture record;
    q text;
    actual boolean;
    expected text[];
    prefix constant text := 'MATCH (a:LabelCaseA)-[e:LabelCaseE]->(b:LabelCaseB) ';
BEGIN
    PERFORM gql.request('USE type_resolution INSERT (:LabelCaseA)-[:LabelCaseE]->(:LabelCaseB)');
    FOR q IN VALUES
        ('RETURN CASE NULL WHEN IS LABELED A THEN TRUE ELSE FALSE END AS v'),
        ('RETURN CASE UNKNOWN WHEN :A THEN TRUE ELSE FALSE END AS v'),
        ('RETURN CASE CAST(NULL AS STRING(12)) WHEN IS NOT LABELED A THEN TRUE ELSE FALSE END AS v'),
        ('RETURN CASE NULL WHEN = (NULL), :A THEN TRUE ELSE FALSE END AS v'),
        ('RETURN CASE NULL WHEN TRUE THEN TRUE WHEN IS NOT LABELED A THEN FALSE ELSE FALSE END AS v'),
        ('MATCH (a) WHERE CASE a.word WHEN :A THEN TRUE ELSE FALSE END RETURN TRUE AS v'),
        ('MATCH ()-[e]->{1,2}() RETURN CASE e WHEN IS LABELED A THEN TRUE ELSE FALSE END AS v'),
        ('MATCH p = ()-[e]->() RETURN CASE p WHEN :A THEN TRUE ELSE FALSE END AS v')
    LOOP
        BEGIN
            PERFORM FROM gql.request(q) t(v boolean);
            RAISE EXCEPTION 'a request accepted an invalid labeled predicate: %', q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.flag(q);
            RAISE EXCEPTION 'the flagger accepted an invalid labeled predicate: %', q;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.flag(q,'type_resolution');
            RAISE EXCEPTION 'the graph-aware flagger accepted an invalid labeled predicate: %', q;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;

    FOR fixture IN SELECT * FROM (VALUES
        ('CASE a WHEN IS LABELED LabelCaseA THEN TRUE ELSE FALSE END', 'IS LABELED', TRUE),
        ('CASE a WHEN :LabelCaseA THEN TRUE ELSE FALSE END', ':LabelCaseA', TRUE),
        ('CASE e WHEN :LabelCaseE THEN TRUE ELSE FALSE END', ':LabelCaseE', TRUE),
        ('CASE e WHEN IS NOT LABELED LabelCaseA THEN TRUE ELSE FALSE END', 'IS NOT LABELED', TRUE),
        ('CASE a WHEN IS NOT LABELED LabelCaseA THEN TRUE ELSE FALSE END', 'IS NOT LABELED', FALSE),
        ('CASE e WHEN IS LABELED LabelCaseA THEN TRUE ELSE FALSE END', 'IS LABELED', FALSE),
        ('CASE a WHEN = a THEN TRUE WHEN IS LABELED LabelCaseA THEN FALSE ELSE FALSE END', 'IS LABELED', TRUE),
        ('CASE e WHEN IS NOT LABELED LabelCaseE THEN FALSE WHEN = e THEN TRUE ELSE FALSE END', 'IS NOT LABELED', TRUE),
        ('CASE e WHEN :LabelCaseMissing, = e THEN TRUE ELSE FALSE END', ':LabelCaseMissing', TRUE),
        ('CASE e WHEN = (NULL) THEN FALSE WHEN :LabelCaseE THEN TRUE ELSE FALSE END', ':LabelCaseE', TRUE),
        ('CASE a WHEN :LabelCaseMissing THEN FALSE WHEN = CASE b WHEN b THEN a ELSE b END THEN TRUE ELSE FALSE END',
         ':LabelCaseMissing', TRUE)
    ) fixtures(expression,suffix,want) LOOP
        q := prefix||'RETURN '||fixture.expression||' AS v';
        -- The colon also occurs in the MATCH. Locate it within the CASE.
        expected := ARRAY['G111@'||(length(prefix||'RETURN ')+position(fixture.suffix IN fixture.expression)),'GA04@1'];
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=expected,q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'type_resolution'))=expected,q;
        SELECT v INTO STRICT actual FROM gql.request(q) t(v boolean);
        ASSERT actual IS NOT DISTINCT FROM fixture.want,q;
    END LOOP;

    q := prefix||'WHERE CASE e WHEN :LabelCaseMissing, = e THEN TRUE ELSE FALSE END RETURN TRUE AS v';
    ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
    q := prefix||'RETURN CASE e WHEN :LabelCaseE THEN TRUE ELSE FALSE END AS v';
    ASSERT (SELECT v = 'true'::jsonb FROM gql.query('type_resolution',q) t(v jsonb)),q;
    q := prefix||'RETURN CASE e WHEN IS LABELED LabelCaseE THEN TRUE WHEN a THEN FALSE ELSE FALSE END AS v';
    expected := ARRAY['GA04@1','G111@'||position('IS LABELED' IN q), 'GA04@'||position('a THEN' IN q)];
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position)=expected,q;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'type_resolution')
                 ORDER BY character_position)=expected,q;

    q := 'MATCH (a:LabelCaseA) OPTIONAL MATCH (a)-[e:LabelCaseMissing]->(b)
        RETURN CASE b WHEN :LabelCaseB THEN TRUE WHEN IS NOT LABELED LabelCaseB THEN FALSE END AS node_hit,
               CASE e WHEN IS LABELED LabelCaseE THEN TRUE WHEN IS NOT LABELED LabelCaseE THEN FALSE END AS edge_hit';
    ASSERT (SELECT node_hit IS NULL AND edge_hit IS NULL
            FROM gql.request(q) t(node_hit boolean,edge_hit boolean)),q;
END $simple_when_labeled$;
ROLLBACK TO SAVEPOINT simple_when_labeled;
RELEASE SAVEPOINT simple_when_labeled;
ROLLBACK;

-- §19.10 SR 2–3 and §20.7 SR 2g (Cor.1). Validate the two
-- singleton variables independently of the other WHEN predicates.
DO $simple_when_endpoint$
DECLARE
    fixture record;
    q text;
    expected text[];
    prefix constant text := 'MATCH (a)-[e]->(b) ';
BEGIN
    FOR q IN VALUES
        ('RETURN CASE NULL WHEN IS SOURCE OF e THEN TRUE ELSE FALSE END AS v'),
        ('RETURN CASE UNKNOWN WHEN IS NOT DESTINATION OF e THEN TRUE ELSE FALSE END AS v'),
        ('RETURN CASE CAST(NULL AS STRING(12)) WHEN IS DESTINATION OF e THEN TRUE ELSE FALSE END AS v'),
        (prefix||'RETURN CASE NULL WHEN TRUE, IS NOT SOURCE OF e THEN TRUE ELSE FALSE END AS v'),
        (prefix||'RETURN CASE e WHEN IS SOURCE OF e THEN TRUE ELSE FALSE END AS v'),
        (prefix||'RETURN CASE a.word WHEN IS NOT SOURCE OF e THEN TRUE ELSE FALSE END AS v'),
        (prefix||'WHERE CASE a WHEN IS NOT DESTINATION OF b THEN TRUE ELSE FALSE END RETURN TRUE AS v'),
        (prefix||'RETURN CASE a WHEN IS SOURCE OF e.word THEN TRUE ELSE FALSE END AS v'),
        (prefix||'RETURN CASE a WHEN IS NOT SOURCE OF NULL THEN TRUE ELSE FALSE END AS v'),
        (prefix||'RETURN CASE a WHEN IS DESTINATION OF CAST(NULL AS STRING(12)) THEN TRUE ELSE FALSE END AS v'),
        ('MATCH (a)-[e]->{1,2}(b) RETURN CASE a WHEN IS DESTINATION OF e THEN TRUE ELSE FALSE END AS v'),
        ('MATCH p = (a)-[e]->(b) RETURN CASE p WHEN IS NOT SOURCE OF e THEN TRUE ELSE FALSE END AS v'),
        ('MATCH p = (a)-[e]->(b) RETURN CASE a WHEN IS NOT DESTINATION OF p THEN TRUE ELSE FALSE END AS v')
    LOOP
        BEGIN
            PERFORM FROM gql.request(q) t(v boolean);
            RAISE EXCEPTION 'a request accepted an invalid endpoint predicate: %', q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.flag(q);
            RAISE EXCEPTION 'the flagger accepted an invalid endpoint predicate: %', q;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.flag(q,'type_resolution');
            RAISE EXCEPTION 'the graph-aware flagger accepted an invalid endpoint predicate: %', q;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;

    FOR fixture IN SELECT * FROM (VALUES
        ('RETURN CASE a WHEN = a THEN TRUE WHEN IS SOURCE OF e THEN FALSE ELSE FALSE END AS v',
         'IS SOURCE OF',NULL),
        ('WHERE CASE b WHEN IS NOT SOURCE OF e, = b THEN TRUE ELSE FALSE END RETURN TRUE AS v',
         'IS NOT SOURCE OF',NULL),
        ('WHERE CASE b WHEN = b, IS DESTINATION OF e THEN TRUE ELSE FALSE END RETURN TRUE AS v',
         'IS DESTINATION OF',NULL),
        ('RETURN CASE a WHEN IS NOT DESTINATION OF e THEN TRUE WHEN e THEN FALSE ELSE FALSE END AS v',
         'IS NOT DESTINATION OF','e THEN FALSE')
    ) fixtures(body,suffix,comparand) LOOP
        q := prefix||fixture.body;
        expected := ARRAY['GA04@1','G112@'||position(fixture.suffix IN q)];
        IF fixture.comparand IS NOT NULL THEN
            expected := expected || ('GA04@'||position(fixture.comparand IN q));
        END IF;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position)=expected,q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'type_resolution')
                     ORDER BY character_position)=expected,q;
    END LOOP;
END $simple_when_endpoint$;

-- §19.3 GR 2 and §20.7 SR 2 / GR 2. A known nested difference
-- dominates Unknown. An otherwise unknown equality must not take
-- a WHEN branch. Check each selected result and the feature profile
-- of the constructed operands and exact decimal branches.
DO $case_compound_truth$
DECLARE
    item record;
    q text;
    fallback text;
    compared record;
    result numeric;
    expected numeric;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('[{a:[NULL,2]}]','[{a:[1,2]}]',NULL::boolean),
        ('[{a:[NULL,2]}]','[{a:[1,3]}]',false),
        ('[{a:[NULL,2]}]','[]',false),
        ('{a:[NULL],b:2}','{b:2,a:[1]}',NULL),
        ('{a:[NULL],b:2}','{b:3,a:[1]}',false),
        ('{a:[],b:2}','{b:2,a:[]}',true)
    ) AS operands(l,r,want) LOOP
        q := format('RETURN %1$s = %2$s AS eq, %1$s <> %2$s AS ne',item.l,item.r);
        ASSERT ARRAY(SELECT DISTINCT feature_id FROM gql.flag(q) ORDER BY feature_id)=
               ARRAY['GV45','GV50'],q;
        SELECT * INTO STRICT compared FROM gql.request(q) t(eq boolean,ne boolean);
        ASSERT compared.eq IS NOT DISTINCT FROM item.want AND
               compared.ne IS NOT DISTINCT FROM (NOT item.want),q;
        FOREACH fallback IN ARRAY ARRAY['','ELSE 4.567'] LOOP
            expected := CASE WHEN item.want THEN 1.200 WHEN NOT item.want THEN 2.340
                             WHEN fallback<>'' THEN 4.567 END;
            FOREACH q IN ARRAY ARRAY[
                format('RETURN CASE %1$s WHEN %2$s THEN 1.2
                        WHEN NULL, <> %2$s THEN 2.34 WHEN = %2$s THEN 3.456 %3$s END AS v',
                       item.l,item.r,fallback),
                format('RETURN CASE WHEN %1$s = %2$s THEN 1.2
                        WHEN %1$s = NULL OR %1$s <> %2$s THEN 2.34
                        WHEN %1$s = %2$s THEN 3.456 %3$s END AS v',
                       item.l,item.r,fallback)
            ] LOOP
                ASSERT ARRAY(SELECT DISTINCT feature_id FROM gql.flag(q) ORDER BY feature_id)=
                       ARRAY['GL04','GV45','GV50'],q;
                SELECT v INTO STRICT result FROM gql.request(q) t(v numeric);
                ASSERT result IS NOT DISTINCT FROM expected AND
                       (result IS NULL OR scale(result)=3),q||' returned '||result;
            END LOOP;
        END LOOP;
    END LOOP;
END $case_compound_truth$;

-- §20.7 SR 1. Preserve the selected value through comparisons and
-- NULL tests, including the right-nested conditional in COALESCE.
DO $abbreviation_predicates$
DECLARE
    item record;
    q text;
    term text;
    prefix constant text := 'MATCH (n:Numbers) RETURN ';
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('NULLIF(n.i,7)','CASE WHEN n.i=7 THEN NULL ELSE n.i END',true),
        ('NULLIF(n.i,n.m)','CASE WHEN n.i=n.m THEN NULL ELSE n.i END',false),
        ('NULLIF(n,n)','CASE WHEN n=n THEN NULL ELSE n END',true),
        ('COALESCE(UNKNOWN,1)','CASE WHEN NOT UNKNOWN IS NULL THEN UNKNOWN ELSE 1 END',false),
        ('COALESCE(n.m,TRUE,1)',
         'CASE WHEN NOT n.m IS NULL THEN n.m ELSE CASE WHEN NOT TRUE IS NULL THEN TRUE ELSE 1 END END',false),
        ('COALESCE(1,TRUE,n.i)',
         'CASE WHEN NOT 1 IS NULL THEN 1 ELSE CASE WHEN NOT TRUE IS NULL THEN TRUE ELSE n.i END END',false),
        ('COALESCE(UNKNOWN,n.i,1)',
         'CASE WHEN NOT UNKNOWN IS NULL THEN UNKNOWN ELSE CASE WHEN NOT n.i IS NULL THEN n.i ELSE 1 END END',false),
        ('COALESCE(NULL,n.m,UNKNOWN,1)','COALESCE(NULL,COALESCE(n.m,COALESCE(UNKNOWN,1)))',false),
        ('COALESCE(n.m,NULL,UNKNOWN)','COALESCE(n.m,COALESCE(NULL,UNKNOWN))',true),
        ('COALESCE(1,TRUE,n.i/n.z)','COALESCE(1,COALESCE(TRUE,n.i/n.z))',false)
    ) t(abbrev,expanded,absent) LOOP
        FOREACH term IN ARRAY ARRAY[item.abbrev,item.expanded] LOOP
            FOREACH q IN ARRAY ARRAY[
                prefix||term||' IS NULL AS v',
                prefix||'CASE '||term||' WHEN IS NULL THEN TRUE ELSE FALSE END AS v',
                prefix||'CASE '||repeat('WHEN FALSE THEN FALSE ',520)||'ELSE '||term||' IS NULL END AS v'
            ] LOOP
                ASSERT (SELECT v=item.absent FROM gql.request(q) t(v bool)),right(q,180);
            END LOOP;
        END LOOP;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'COALESCE(1,TRUE,n.i)=1','COALESCE(UNKNOWN,n.i,1)=7',
        'NULLIF(COALESCE(1,TRUE,n.i),1) IS NULL',
        'CASE WHEN TRUE THEN COALESCE(1,TRUE,n.i) ELSE TRUE END IS NOT NULL',
        'COALESCE(COALESCE(UNKNOWN,n.i,1),TRUE) IS NOT NULL'
    ] LOOP
        ASSERT (SELECT v FROM gql.request(prefix||q||' AS v') t(v bool)),q;
    END LOOP;
    q := 'RETURN NULLIF({a:1},{b:2}) AS v';
    -- §24.3. Only the written predicate precedes the §20.7 SR 1b rewrite.
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GA04'),q;
    q := 'RETURN CASE WHEN {a:1}={b:2} THEN NULL ELSE {a:1} END AS v';
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=ARRAY[position('=' IN q)],q;
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN NULLIF({a:1},{a:2}) AS v') WHERE feature_id='GA04');
END $abbreviation_predicates$;

-- §§4.14.4.2–3 and 22.20. A computed open number is still a
-- candidate beside a Boolean or string. Inspect the chosen tag before
-- SQL coercion, and require the same outcome after materialization.
DO $arithmetic_choices$
DECLARE
    item record;
    via boolean;
    q text;
    prefix constant text := 'MATCH (n:Numbers) RETURN ';
    op text;
    r record;
    detail text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('CASE WHEN n.b THEN n.i ELSE n.f END',8,0,NULL,false),
        ('CASE n.i WHEN 7 THEN n.f ELSE n.i END',NULL,NULL,2,false),
        ('COALESCE(n.m,n.d)',8.250,3,NULL,false),
        ('CASE WHEN n.b THEN +n.i ELSE TRUE END',8,0,NULL,false),
        ('CASE n.i WHEN 7 THEN n.f+n.f ELSE ''x'' END',NULL,NULL,3,false),
        ('COALESCE(n.i+n.i,TRUE)',15,0,NULL,false),
        ('COALESCE(n.d*1,''x'')',8.250,3,NULL,false),
        ('CASE WHEN n.b THEN COALESCE(n.m+1,n.i*2) ELSE TRUE END',15,0,NULL,false),
        ('COALESCE(CASE WHEN n.b THEN ABS(n.i) ELSE FALSE END,n.f)',8,0,NULL,false),
        ('CASE WHEN n.b THEN n.i+0 ELSE n.s*1 END',8,0,NULL,false),
        ('CASE WHEN n.b THEN n.m+1 ELSE TRUE END',NULL,NULL,NULL,false),
        ('COALESCE(n.m+1,n.m*2)',NULL,NULL,NULL,false),
        ('CASE WHEN NOT n.b THEN n.i*2 ELSE FALSE END',NULL,NULL,NULL,true),
        ('COALESCE(n.m+1,''x'')',NULL,NULL,NULL,true),
        ('CASE n.i WHEN 7 THEN n.s ELSE n.f END',NULL,NULL,NULL,true)
    ) AS examples(expr,want,digits,approx,bad) LOOP
        FOREACH via IN ARRAY ARRAY[false,true] LOOP
            op := CASE WHEN via THEN item.expr||' AS x NEXT RETURN x' ELSE '('||item.expr||')' END;
            q := prefix||op||'+1 AS v';
            BEGIN
                SELECT v IS NULL AS absent, a.exact, a.approximate INTO STRICT r
                FROM gql.request(q) t(v gql.property_scalar), LATERAL gql.unpack_numeric_scalar(v) a;
                ASSERT NOT item.bad AND r.absent=(item.want IS NULL AND item.approx IS NULL)
                    AND r.exact IS NOT DISTINCT FROM item.want
                    AND scale(r.exact) IS NOT DISTINCT FROM item.digits
                    AND r.approximate IS NOT DISTINCT FROM item.approx::float8,q;
            EXCEPTION WHEN SQLSTATE '22G03' THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                ASSERT item.bad AND detail='Status: error: data exception - invalid value type',q;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
END $arithmetic_choices$;

-- §4.14.4.3 L1.3–4, L1.6 and §20.21. Exercise both orders of
-- each pair. NULL bypasses the outer product's type check. An invalid
-- arm that is never selected must not be evaluated to find its type.
DO $dyadic_choices$
DECLARE
    pair record;
    prefix constant text := 'MATCH (n:Numbers) RETURN ';
    via boolean;
    q text;
    r record;
    detail text;
BEGIN
    FOR pair IN WITH choices(expr,kind,val) AS (VALUES
        ('CASE WHEN n.b THEN n.d ELSE n.s+1 END','exact',7.250),
        ('COALESCE(n.i,n.s*1)','exact',7),
        ('CASE n.i WHEN 7 THEN n.f ELSE n.i END','float',1),
        ('COALESCE(n.m,n.s)','bad',NULL),
        ('CASE WHEN n.b THEN n.m ELSE n.f END','missing',NULL)
    )
    SELECT a.expr AS x,b.expr AS y,a.val*b.val AS want,
           'missing' IN (a.kind,b.kind) AS absent,
           'bad' IN (a.kind,b.kind) AS invalid,
           'float' IN (a.kind,b.kind) AS floating
    FROM choices a CROSS JOIN choices b LOOP
        FOREACH via IN ARRAY ARRAY[false,true] LOOP
            q := prefix||CASE WHEN via THEN pair.x||' AS x,'||pair.y||' AS y NEXT RETURN x*y'
                    ELSE '('||pair.x||')*('||pair.y||')' END||' AS v';
            BEGIN
                SELECT v IS NULL AS absent,a.exact,a.approximate INTO STRICT r
                    FROM gql.request(q) t(v gql.property_scalar), LATERAL gql.unpack_numeric_scalar(v) a;
                ASSERT r.absent=pair.absent AND (pair.absent OR NOT pair.invalid),q;
                IF NOT pair.absent THEN
                    ASSERT CASE WHEN pair.floating THEN r.exact IS NULL AND r.approximate=pair.want::float8
                        ELSE r.approximate IS NULL AND r.exact=pair.want AND scale(r.exact)=scale(pair.want) END,q;
                END IF;
            EXCEPTION WHEN SQLSTATE '22G03' THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                ASSERT pair.invalid AND NOT pair.absent AND detail='Status: error: data exception - invalid value type',q;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
    -- The outer CASE has two identical dynamic declarations. Only
    -- its inner choice needs GV67, even with two exact input scales.
    FOREACH q IN ARRAY ARRAY[
        prefix||'CASE WHEN n.b THEN (CASE WHEN n.b THEN n.i/2 ELSE 1e0 END)*(n.i/2) ELSE (n.i/2)*(n.i/2) END AS v',
        prefix||'CASE WHEN n.b THEN (COALESCE(n.i/2,n.i/2*1.25))+((n.i/2)*(n.i/2)) ELSE (n.i/2)*(n.i/2) END AS v'
    ] LOOP
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'type_resolution')
                     WHERE feature_id IN ('GV65','GV67') ORDER BY character_position,feature_id)
            = ARRAY['GV65@26','GV65@46','GV67@46'],q;
    END LOOP;
END $dyadic_choices$;

-- §20.21 SR 1 fixes each pair before §22.18 and §22.19 combine
-- the CASE results. A static FLOAT contributes even when its arm
-- is not selected. An existing dynamic result retains its numeric tag.
DO $combined_scales$
DECLARE
    prefix constant text := 'MATCH (n:Numbers) RETURN ';
    item record;
    op text;
    pair text;
    arms text;
    typed text;
    q text;
    v numeric;
    r record;
    flags text[];
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('+',7.0,1000,1003), ('-',0.0,1000,1003), ('*',12.25,2000,2005)
    ) AS cases(symbol,want,chosen,combined) LOOP
        op := item.symbol;
        pair := '(n.i/2)'||op||'(n.i/2)';
        arms := 'CASE WHEN n.b THEN '||pair||
            ' WHEN FALSE THEN (n.i/2)'||op||'(n.i/2*1.125)'||
            ' WHEN FALSE THEN (n.i/2*1.25)'||op||'(n.i/2)'||
            ' WHEN FALSE THEN (n.i/2*1.25)'||op||'(n.i/2*1.125)';
        typed := replace(arms,'n.i','CAST(n.i AS INT)');
        q := prefix||typed||' ELSE NULL END AS v';
        SELECT t.v INTO STRICT v FROM gql.request(q) t(v numeric);
        ASSERT v=item.want AND scale(v)=item.combined,q;
        q := prefix||typed||' ELSE 1e0 END AS v';
        ASSERT (SELECT t.v=item.want::float8 FROM gql.request(q) t(v float8)),q;
        q := prefix||arms||' ELSE NULL END AS v';
        SELECT u.* INTO STRICT r FROM gql.request(q) t(v gql.property_scalar),
            LATERAL gql.unpack_numeric_scalar(t.v) u;
        ASSERT r.exact=item.want AND scale(r.exact)=item.chosen AND r.approximate IS NULL,q;
    END LOOP;
    -- Equal declarations at the outer CASE require only GV65. A
    -- different exact scale in the alternative also requires GV67.
    FOREACH pair IN ARRAY ARRAY['CASE WHEN n.b THEN 1.2 ELSE 1.234 END','COALESCE(1.2,1.234)'] LOOP
        FOREACH op IN ARRAY ARRAY['+','-','*'] LOOP
            FOREACH typed IN ARRAY ARRAY['1.234','1.2'] LOOP
                q := prefix||'CASE WHEN n.b THEN ('||pair||')'||op||'(n.i/2) ELSE '||
                    typed||op||'(n.i/2) END AS v';
                flags := ARRAY(SELECT feature_id FROM gql.flag(q,'type_resolution')
                    WHERE character_position=26 ORDER BY feature_id);
                ASSERT flags=CASE WHEN op='*' AND typed='1.2' THEN ARRAY['GV65','GV67']
                    ELSE ARRAY['GV65'] END,q;
            END LOOP;
        END LOOP;
    END LOOP;
END $combined_scales$;

-- §20.8 SR 6 and §20.21 SR 2. CAST precedes the sign, ABS and
-- extrema. A staged property must use the same conversion as NEXT.
DO $integer_property_casts$
DECLARE
    prefix constant text := 'MATCH (n:CastInput) RETURN ';
    kind text;
    carrier text;
    op text;
    arg text;
    q text;
    item record;
    got bigint;
    detail text;
BEGIN
    PERFORM gql.request('INSERT (:CastInput {i:-7,s:''-23'',wide:9007199254740993,b:TRUE,bad:''x''})');
    COMMIT;
    FOREACH kind IN ARRAY ARRAY['INT','INT64'] LOOP
        carrier := CASE kind WHEN 'INT' THEN 'integer' ELSE 'bigint' END;
        FOR item IN SELECT * FROM (VALUES
            ('i',-7,NULL), ('s',-23,NULL),
            ('wide',9007199254740993,CASE WHEN kind='INT' THEN '22003' END),
            ('b',NULL,'22G03'), ('bad',NULL,'22018')
        ) AS cases(key,want,err) LOOP
            arg := format('CAST(n.%s AS %s)',item.key,kind);
            FOREACH op IN ARRAY ARRAY['%s','+(%s)','-(%s)','ABS(%s)','MIN(%s)','MAX(%s)'] LOOP
                FOREACH q IN ARRAY ARRAY[
                    prefix||format(op,arg)||' AS v',
                    prefix||arg||' AS x NEXT RETURN '||format(op,'x')||' AS v'
                ] LOOP
                    BEGIN
                        EXECUTE format('SELECT v FROM gql.request($1) t(v %s)',carrier)
                            INTO STRICT got USING q;
                        ASSERT item.err IS NULL AND got=CASE op WHEN '-(%s)' THEN -item.want
                            WHEN 'ABS(%s)' THEN abs(item.want) ELSE item.want END,q;
                    EXCEPTION WHEN SQLSTATE '22G03' OR SQLSTATE '22018' OR SQLSTATE '22003' THEN
                        GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                        ASSERT SQLSTATE=item.err AND detail='Status: error: data exception - '||
                            CASE item.err WHEN '22G03' THEN 'invalid value type'
                                WHEN '22018' THEN 'invalid character value for cast'
                                ELSE 'numeric value out of range' END,q;
                    END;
                    ROLLBACK;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
END $integer_property_casts$;
DELETE FROM type_resolution.nodes WHERE 'CastInput'=ANY(labels);

-- §20.7 GR 2 casts the selected value to the final CASE type.
-- A FLOAT64 target rounds before the subtraction. A union that
-- contains the exact arm preserves it until an explicit FLOAT cast.
DO $case_rounding$
DECLARE
    prefix constant text := 'MATCH (n:Numbers) RETURN ';
    item record;
    body text;
    src text;
    q text;
    r record;
    d numeric;
BEGIN
    -- The two midpoints round in opposite directions. Compare the
    -- IEEE bytes, since a decimal display can hide the low bit.
    FOR item IN SELECT * FROM (VALUES
        ('9007199254740993','4340000000000000'),
        ('9007199254740995','4340000000000002'),
        ('-9007199254740993','c340000000000000'),
        ('-9007199254740995','c340000000000002')
    ) AS cases(literal,bits) LOOP
        body := 'CASE WHEN TRUE THEN '||item.literal||' ELSE 1e0 END';
        FOREACH q IN ARRAY ARRAY[
            'RETURN '||body||' AS v',
            'RETURN '||body||' AS x NEXT RETURN x AS v',
            'RETURN CAST('||item.literal||' AS FLOAT) AS v'
        ] LOOP
            ASSERT (SELECT float8send(v)=decode(item.bits,'hex') FROM gql.request(q) t(v float8)),q;
        END LOOP;
    END LOOP;
    SELECT * INTO STRICT r FROM gql.request('RETURN
        (CASE WHEN TRUE THEN 9007199254740993 ELSE 1e0 END)-9007199254740992 AS a,
        CASE WHEN TRUE THEN 9007199254740993-9007199254740992 ELSE 1e0 END AS b,
        9007199254740993-9007199254740992e0 AS c') t(a float8,b float8,c float8);
    ASSERT r.a=0 AND r.b=1 AND r.c=1;

    FOR item IN SELECT * FROM (VALUES
        ('CASE WHEN n.b THEN 9007199254740993 ELSE 1e0 END',0),
        ('CASE WHEN n.b THEN 9007199254740993 WHEN FALSE THEN 1e0 ELSE n.s END',1),
        ('CASE n.i WHEN 0 THEN 1e0 WHEN 7 THEN 9007199254740993 ELSE n.i/2 END',1),
        ('CASE WHEN FALSE THEN n.s WHEN FALSE THEN 1e0 ELSE 9007199254740993 END',1),
        ('CASE WHEN n.b THEN CAST(9007199254740993 AS FLOAT) WHEN FALSE THEN 1e0 ELSE n.s END',0),
        ('CASE WHEN n.b THEN CASE WHEN TRUE THEN 9007199254740993 ELSE 1e0 END ELSE n.s END',0)
    ) AS cases(expr,delta) LOOP
        FOREACH src IN ARRAY ARRAY[prefix,prefix||item.expr||' AS x NEXT RETURN '] LOOP
            body := CASE WHEN src=prefix THEN item.expr ELSE 'x' END;
            q := src||'CAST('||body||' AS DECIMAL(30,0)) AS v';
            SELECT v INTO STRICT d FROM gql.request(q) t(v numeric);
            ASSERT d=9007199254740992+item.delta,q;
            q := src||'CAST('||body||' AS FLOAT)-9007199254740992 AS v';
            ASSERT (SELECT v=0 FROM gql.request(q) t(v float8)),q;
            q := src||'('||body||')-9007199254740992='||item.delta||' AS v';
            ASSERT (SELECT v FROM gql.request(q) t(v bool)),q;
        END LOOP;
    END LOOP;

    -- The JSONB projection of a closed union must preserve the same
    -- value as the NEXT frame, even with a third static partition.
    FOREACH body IN ARRAY ARRAY['',' WHEN FALSE THEN FALSE'] LOOP
        src := 'RETURN CASE WHEN TRUE THEN 9007199254740993 WHEN FALSE THEN 1e0'||
            body||' ELSE COALESCE(2,TRUE) END';
        q := src||' AS v';
        ASSERT (SELECT v='9007199254740993'::jsonb FROM gql.request(q) t(v jsonb)),q;
        q := src||' AS x NEXT RETURN x-9007199254740992=1 AS v';
        ASSERT (SELECT v FROM gql.request(q) t(v bool)),q;
    END LOOP;
END $case_rounding$;

-- GQ20. A scalar with a closed set of alternatives must keep its
-- selected numeric tag across NEXT. Both the direct and NEXT
-- forms use a closed result type. An exact 1 would round differently here.
DO $next_numeric_choices$
DECLARE
    src text;
    expr text;
    q text;
    r record;
    detail text;
    prefix constant text := 'MATCH (n:Numbers) RETURN ';
    test constant text := '+9007199254740992=9007199254740992e0 AS v';
BEGIN
    FOREACH expr IN ARRAY ARRAY[
        'CASE WHEN n.b THEN 1e0 ELSE FALSE END',
        'CASE n.i WHEN 7 THEN 1e0 ELSE ''x'' END',
        'CASE WHEN n.b THEN 1e0 WHEN FALSE THEN TRUE ELSE 1 END',
        'COALESCE(UNKNOWN,1e0)',
        'COALESCE(1e0,TRUE)',
        'NULLIF(CASE WHEN n.b THEN 1e0 ELSE TRUE END,2e0)',
        'CASE WHEN n.b THEN CASE WHEN TRUE THEN 1e0 ELSE TRUE END ELSE 1 END',
        'CASE WHEN n.b THEN 1e0 ELSE CASE WHEN TRUE THEN FALSE ELSE 1 END END'
    ] LOOP
        q := prefix||'('||expr||')'||test;
        ASSERT ARRAY(SELECT feature_id FROM gql.flag(q) ORDER BY feature_id) = ARRAY['GA04','GV65','GV67'],q;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=ARRAY[1],q;
        ASSERT (SELECT v FROM gql.request(q) t(v bool)),q;
        src := prefix||expr||' AS x';
        FOREACH q IN ARRAY ARRAY[
            src||' NEXT RETURN x'||test,
            src||' NEXT MATCH (m:Numbers) RETURN x'||test,
            src||' NEXT YIELD x AS a RETURN a AS b NEXT RETURN b'||test,
            prefix||'DISTINCT '||expr||' AS x NEXT RETURN x'||test,
            src||',n.i AS i ORDER BY i NEXT RETURN x'||test,
            src||' GROUP BY n NEXT RETURN x'||test,
            src||' NEXT RETURN x'||test||' GROUP BY x'
        ] LOOP
            ASSERT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GQ20'),q;
            ASSERT (SELECT v FROM gql.request(q) t(v bool)),q;
        END LOOP;
        -- Keep the successful 1.0.x public result declarations.
        q := src||' NEXT RETURN x AS j,+x AS p,x+1 AS a,x+1e0 AS f,
            ABS(x) AS m,COALESCE(x,1) AS c,x IS TYPED FLOAT AS b';
        SELECT * INTO STRICT r FROM gql.request(q)
            t(j jsonb,p numeric,a numeric,f float8,m numeric,c jsonb,b bool);
        ASSERT r.j='1' AND r.p=1 AND r.a=2 AND r.f=2 AND r.m=1 AND r.c='1' AND r.b,q;
    END LOOP;
    -- A dynamic exact member is independent of a static FLOAT sibling.
    q := 'RETURN CASE WHEN TRUE THEN CASE WHEN TRUE THEN 9007199254740993 ELSE FALSE END
        ELSE 1e0 END AS x NEXT RETURN x-9007199254740992=1 AS v';
    ASSERT (SELECT v FROM gql.request(q) t(v bool)),q;
    q := 'RETURN CASE WHEN TRUE THEN -0e0 ELSE FALSE END AS x NEXT RETURN x AS v';
    ASSERT (SELECT float8send((gql.unpack_numeric_scalar(v)).approximate)=decode('8000000000000000','hex')
        FROM gql.request(q) t(v gql.property_scalar)),q;
    q := 'RETURN CASE WHEN FALSE THEN 1e0 WHEN FALSE THEN TRUE END AS x
          NEXT RETURN (x+1) IS NULL AS v';
    ASSERT (SELECT v FROM gql.request(q) t(v bool)),q;
    q := 'RETURN CASE WHEN TRUE THEN TRUE ELSE 1e0 END AS x NEXT RETURN x+1 AS v';
    BEGIN
        PERFORM FROM gql.request(q) t(v numeric);
        RAISE EXCEPTION 'accepted nonnumeric alias';
    EXCEPTION WHEN SQLSTATE '22G03' THEN
        GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
        ASSERT detail='Status: error: data exception - invalid value type',q;
    END;
    ROLLBACK;
END $next_numeric_choices$;

-- §20.7 SR1b. A closed choice in the second argument of NULLIF
-- participates in equality only. Compare the expanded CASE for
-- true, false, unknown, non-comparable and failing evaluations.
DO $nullif_comparands$
DECLARE
    item record;
    value_expr text;
    q text;
    detail text;
    state text;
    unions integer;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('TRUE','CASE WHEN TRUE THEN FALSE ELSE 1 END',false,NULL,0,1),
        ('TRUE','CASE 1 WHEN 1 THEN TRUE ELSE 1 END',true,NULL,0,1),
        ('1','COALESCE(1,FALSE)',true,NULL,0,1),
        ('''x''','CASE WHEN FALSE THEN 1 WHEN FALSE THEN TRUE END',false,NULL,0,1),
        ('TRUE','NULLIF(CASE WHEN TRUE THEN TRUE ELSE 2 END,FALSE)',true,NULL,0,1),
        ('TRUE','CASE WHEN TRUE THEN TRUE ELSE 1/0 END',true,NULL,0,1),
        ('TRUE','COALESCE(1,FALSE)',NULL,'22G04',0,1),
        ('CASE WHEN TRUE THEN TRUE ELSE 2 END','CASE WHEN TRUE THEN 1 ELSE TRUE END',NULL,'22G04',1,1),
        ('1','CASE WHEN TRUE THEN 1/0 ELSE FALSE END',NULL,'22012',0,1)
    ) t(a,b,want,err,a_unions,b_unions) LOOP
        FOREACH value_expr IN ARRAY ARRAY[
            format('NULLIF(%s,%s)',item.a,item.b),
            format('CASE WHEN %s=%s THEN NULL ELSE %s END',item.a,item.b,item.a)
        ] LOOP
            FOREACH q IN ARRAY ARRAY[
                'RETURN '||value_expr||' IS NULL AS v',
                'MATCH (n:Numbers) RETURN CASE '||repeat('WHEN FALSE THEN FALSE ',520)
                    ||' ELSE '||value_expr||' IS NULL END AS v'
            ] LOOP
                unions := item.a_unions + item.b_unions;
                IF value_expr LIKE 'CASE WHEN %' THEN
                    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                                 WHERE feature_id='GA04') =
                           ARRAY['GA04@'||position('=' IN q)]||
                           CASE WHEN starts_with(q,'MATCH ') THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,right(q,140);
                    unions := unions + item.a_unions;
                ELSE
                    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) WHERE feature_id='GA04')=
                        CASE WHEN starts_with(q,'MATCH ') THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,right(q,140);
                END IF;
                ASSERT ARRAY(SELECT feature_id FROM gql.flag(q)
                             WHERE feature_id<>'GA04' ORDER BY feature_id) =
                    array_fill('GV65'::text,ARRAY[unions]) || array_fill('GV67'::text,ARRAY[unions]),
                    right(q,140);
                BEGIN
                    ASSERT (SELECT v=item.want FROM gql.request(q) t(v boolean)),right(q,140);
                    ASSERT item.err IS NULL,right(q,140);
                EXCEPTION WHEN SQLSTATE '22G04' OR division_by_zero THEN
                    GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE,detail=PG_EXCEPTION_DETAIL;
                    ASSERT state=item.err AND detail='Status: error: data exception - '||
                        CASE state WHEN '22G04' THEN 'values not comparable' ELSE 'division by zero' END,
                        right(q,140);
                END;
                ROLLBACK;
            END LOOP;
        END LOOP;
    END LOOP;
END $nullif_comparands$;

-- §20.7. The result of NULLIF retains the family of the selected
-- first operand even without a surrounding predicate or NEXT.
DO $terminal_nullif_choices$
DECLARE
    item record;
    q text;
    prefix text;
    detail text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('NULLIF(CASE WHEN TRUE THEN TRUE ELSE 1 END,FALSE)','true'::jsonb),
        ('NULLIF(CASE WHEN TRUE THEN 7 ELSE TRUE END,2)','7'),
        ('NULLIF(CASE WHEN TRUE THEN TRUE ELSE 1 END,TRUE)',NULL),
        ('NULLIF(CASE '||repeat('WHEN FALSE THEN 1 ',520)||' ELSE TRUE END,FALSE)','true'),
        ('NULLIF(COALESCE('||repeat('NULL,',520)||'''s'',1),''x'')','"s"')
    ) t(expr,want) LOOP
        FOREACH prefix IN ARRAY ARRAY['RETURN ','MATCH (n:Numbers) RETURN DISTINCT '] LOOP
            q := prefix||item.expr||' AS v';
            ASSERT ARRAY(SELECT feature_id FROM gql.flag(q) ORDER BY feature_id) =
                CASE WHEN prefix='RETURN ' THEN ARRAY[]::text[] ELSE ARRAY['GA04'] END||ARRAY['GV65','GV67'],
                right(q,120);
            ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=
                CASE WHEN prefix='RETURN ' THEN ARRAY[]::integer[] ELSE ARRAY[1] END,q;
            ASSERT (SELECT v IS NOT DISTINCT FROM item.want FROM gql.request(q) t(v jsonb)),right(q,120);
        END LOOP;
    END LOOP;
    q := 'MATCH (n:Numbers) RETURN NULLIF(CASE WHEN n.b THEN 1.250 ELSE TRUE END,2) AS v';
    ASSERT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GL04'),q;
    ASSERT (SELECT scale((gql.unpack_numeric_scalar(v)).exact)=3
        FROM gql.request(q) t(v gql.property_scalar)),q;
    q := 'RETURN NULLIF(CASE WHEN TRUE THEN 1 ELSE TRUE END,TRUE) AS v';
    BEGIN
        PERFORM FROM gql.request(q) t(v jsonb);
        RAISE EXCEPTION 'compared numeric and Boolean members';
    EXCEPTION WHEN SQLSTATE '22G04' THEN
        GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
        ASSERT detail='Status: error: data exception - values not comparable',q;
    END;
    ROLLBACK;
END $terminal_nullif_choices$;

-- §§14.2,14.12 and 20.7. Preserve the same NULLIF result through a
-- SELECT and through NEXT. Keep the declared alternatives on both
-- branches for the separate comparability check in a set operation.
DO $select_nullif_choices$
DECLARE
    item record;
    q text;
    op text;
    err text;
    alt constant text := 'NULLIF(CASE WHEN TRUE THEN TRUE ELSE 1 END,FALSE) AS v';
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('NULLIF(CASE WHEN TRUE THEN TRUE ELSE 1 END,FALSE)','true'::jsonb),
        ('NULLIF(CASE 1 WHEN 1 THEN TRUE ELSE 1 END,TRUE)',NULL),
        ('NULLIF(COALESCE(''a'',TRUE),''b'')','"a"'),
        ('NULLIF(CASE WHEN TRUE THEN 1e0 ELSE FALSE END,2e0)','1')
    ) t(expr,want) LOOP
        FOREACH q IN ARRAY ARRAY[
            'SELECT '||item.expr||' AS v',
            'SELECT DISTINCT '||item.expr||' AS v',
            'SELECT '||item.expr||' AS v NEXT RETURN v AS v',
            'SELECT '||replace(item.expr,'WHEN TRUE','WHEN n.b')||' AS v FROM type_resolution MATCH (n:Numbers)'
        ] LOOP
            ASSERT (SELECT v IS NOT DISTINCT FROM item.want FROM gql.request(q) t(v jsonb)),right(q,120);
        END LOOP;
    END LOOP;
    FOREACH op IN ARRAY ARRAY[' UNION ALL ',' UNION DISTINCT ',' EXCEPT ',' INTERSECT ',' OTHERWISE '] LOOP
        FOREACH q IN ARRAY ARRAY[
            'RETURN '||alt||op||'RETURN TRUE AS v',
            'RETURN TRUE AS v'||op||'RETURN '||alt,
            'SELECT '||alt||op||'SELECT '||alt
        ] LOOP
            BEGIN
                PERFORM FROM gql.request(q) t(v jsonb);
                RAISE EXCEPTION 'combined disjoint alternatives in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                ASSERT SQLERRM LIKE 'GQL composite query branches must have matching names%',q||' '||SQLERRM;
            END;
        END LOOP;
    END LOOP;
    ASSERT (SELECT count(*)=2 AND count(v)=1 FROM gql.request(
        'SELECT NULLIF(TRUE,CASE WHEN TRUE THEN FALSE ELSE 1 END) AS v
         UNION ALL SELECT NULLIF(TRUE,CASE WHEN TRUE THEN TRUE ELSE 1 END) AS v') t(v jsonb));
    BEGIN
        PERFORM FROM gql.request('SELECT NULLIF(CASE WHEN TRUE THEN 1 ELSE TRUE END,TRUE) AS v') t(v jsonb);
        RAISE EXCEPTION 'ignored the selected non-comparable member';
    EXCEPTION WHEN SQLSTATE '22G04' THEN
        GET STACKED DIAGNOSTICS err=PG_EXCEPTION_DETAIL;
        ASSERT err='Status: error: data exception - values not comparable';
    END;
    ROLLBACK;
END $select_nullif_choices$;

-- §§19.3 and 20.7. A shortest decimal is not the mathematical value
-- of a FLOAT. Keep comparison and public JSON projection separate,
-- recursively through named fields and list elements.
DO $projected_float_components$
DECLARE
    shape text;
    src text;
    lhs text;
    rhs text;
    q text;
BEGIN
    FOREACH shape IN ARRAY ARRAY['[@]','{x:@}','[{x:@}]','{x:[@]}',
                                    '[{x:{y:[@]}}]','{x:[{y:[@]}]}'] LOOP
        lhs := replace(shape,'@','0.1e0');
        rhs := replace(shape,'@','0.1');
        FOREACH src IN ARRAY ARRAY[
            'RETURN '||lhs,
            'RETURN NULLIF('||lhs||','||replace(shape,'@','NULL')||')',
            'MATCH (n:Numbers) RETURN '||replace(shape,'@','n.f/10'),
            'MATCH (n:Numbers) RETURN '||replace(shape,'@','CASE WHEN n.b THEN 0.1e0 ELSE TRUE END')
        ] LOOP
            q := format('%s AS x NEXT RETURN x=%s AS a, %s<>x AS b,
                NULLIF(x,%s) IS NULL AS c, NULLIF(x,%s) IS NOT NULL AS d,
                CASE x WHEN %s THEN FALSE WHEN %s THEN TRUE END AS e,
                x AS j, NULLIF(x,%s) AS k',src,lhs,rhs,lhs,rhs,rhs,lhs,rhs);
            ASSERT (SELECT a AND b AND c AND d AND e AND j=k AND j=replace(replace(replace(shape,'@','0.1'),'x:', '"x":'),'y:', '"y":')::jsonb
                FROM gql.request(q) t(a bool,b bool,c bool,d bool,e bool,j jsonb,k jsonb)),q;
        END LOOP;
    END LOOP;
    q := 'RETURN [{x:0.1e0},{x:NULL},{x:0.5e0}] AS x NEXT RETURN
        x=[{x:0.1e0},{x:NULL},{x:0.5}] AS x1,
        x=[{x:0.1},{x:NULL},{x:0.5}] AS x2';
    ASSERT (SELECT x1 IS NULL AND x2 IS FALSE FROM gql.request(q) t(x1 bool,x2 bool)),q;
    -- Compare a dynamically typed leaf after materialization, including
    -- a second projection, a later MATCH and a staged group input.
    FOREACH q IN ARRAY ARRAY[
        'NULLIF([n.f/10],[NULL]) AS x NEXT RETURN x=[0.1e0] AND x<>[0.1] AS v',
        'NULLIF([n.f/10],[0.1e0]) AS x NEXT RETURN x IS NULL AND x IS TYPED LIST<FLOAT>
             AND x IS NOT TYPED LIST<FLOAT> NOT NULL AS v',
        '{a:[n.f/10]} AS x NEXT MATCH (m:Numbers) RETURN x={a:[0.1e0]} AS v',
        '{a:[n.f/10]} AS x NEXT RETURN NULLIF(x,{a:[0.1]}) AS y NEXT RETURN y={a:[0.1e0]} AS v',
        '{a:[n.f/10]} AS x NEXT RETURN x={a:[0.1e0]} AS v GROUP BY x',
        'NULLIF({a:[n.f/10]},{a:[NULL]}) AS x NEXT RETURN x={a:[0.1e0]} AS v GROUP BY x'
    ] LOOP
        q := 'MATCH (n:Numbers) RETURN '||q;
        ASSERT (SELECT v FROM gql.request(q) t(v bool)),q;
    END LOOP;
    q := 'MATCH (n:Numbers) RETURN NULLIF([n.f/10],[0.1e0]) AS x NEXT RETURN NULLIF(x,[0.1]) AS v';
    ASSERT (SELECT v IS NULL FROM gql.request(q) t(v jsonb)),q;
END $projected_float_components$;

-- §20.7, §4.14.4.2–3. Evaluate only the selected arm and preserve its
-- scalar tags across compatible constructors and a second projection.
DO $constructor_choices$
DECLARE
    e text;
    q text;
BEGIN
    FOREACH e IN ARRAY ARRAY[
        'CASE WHEN n.b THEN [n.f/10] ELSE [1/0] END',
        'CASE n.i WHEN 7 THEN [n.f/10] ELSE [NULL] END',
        'COALESCE(NULL,[n.f/10],[1/0])',
        'NULLIF(COALESCE([n.f/10],[NULL]),[NULL])',
        'COALESCE(NULLIF([n.f/10],[NULL]),[1/0])'
    ] LOOP
        FOREACH q IN ARRAY ARRAY[
            'MATCH (n:Numbers) RETURN '||e||' AS x ORDER BY n.i NEXT SELECT x=[0.1e0] AND x<>[0.1] AS v',
            'MATCH (n:Numbers) RETURN DISTINCT '||e||' AS x NEXT RETURN x IS TYPED LIST<FLOAT> AS v',
            'MATCH (n:Numbers) RETURN '||e||' AS x NEXT RETURN x AS y ORDER BY y NEXT RETURN y=[0.1e0] AS v',
            'SELECT '||e||' AS x FROM type_resolution MATCH (n:Numbers) ORDER BY x NEXT RETURN
                COALESCE(x,x) AS x NEXT RETURN CASE WHEN TRUE THEN x ELSE [0.1] END AS y
                NEXT RETURN y=[0.1e0] AND y<>[0.1] AS v GROUP BY y'
        ] LOOP
            ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
        END LOOP;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN n.b THEN {x:n.f/10,y:2} ELSE {x:1,y:n.f} END AS r
            NEXT RETURN r.x=0.1e0 AND r.x<>0.1 AND r.y=2 AS v',
        'CASE WHEN NOT n.b THEN {x:n.f,y:2} ELSE {x:1,y:n.f/10} END AS r
            NEXT RETURN r.y=0.1e0 AND r.y<>0.1 AND r.x=1 AS v',
        'CASE WHEN n.b THEN {x:[n.f/10]} END AS r NEXT RETURN r.x=[0.1e0] AND r.x<>[0.1] AS v',
        'CASE WHEN NOT n.b THEN [n.f/10] END AS x NEXT RETURN x IS NULL AS v'
    ] LOOP
        q := 'MATCH (n:Numbers) RETURN '||q;
        ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
    END LOOP;
    -- A short arm does not gain trailing NULLs. Record fields retain
    -- their names even when their spelling order differs.
    q := 'MATCH (n:Numbers) RETURN CASE WHEN n.b THEN [n.f] ELSE [n.f,2] END AS x NEXT RETURN x';
    ASSERT (SELECT x='[1]'::jsonb FROM gql.request(q) t(x jsonb)),q;
    q := 'MATCH (n:Numbers) RETURN CASE WHEN n.b THEN {x:n.f,y:2} ELSE {y:n.f,x:3} END AS r NEXT RETURN r';
    ASSERT (SELECT r='{"x":1,"y":2}'::jsonb FROM gql.request(q) t(r jsonb)),q;
    -- The branch may differ at a static FLOAT leaf even when only a
    -- sibling is dynamic. Slice nested fields in their own index space.
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN n.b THEN {x:0.1e0,y:n.i} ELSE {x:0.1,y:n.f} END AS r
            NEXT RETURN r.x=0.1e0 AND r.x<>0.1 AND r.x IS TYPED FLOAT AS v',
        'CASE WHEN NOT n.b THEN {x:0.1e0,y:n.i} ELSE {x:0.1,y:n.f} END AS r
            NEXT RETURN r.x=0.1 AND r.x<>0.1e0 AND r.x IS NOT TYPED FLOAT AS v',
        'CASE WHEN n.b THEN {a:[n.f/10]} ELSE {a:[0.1]} END AS x
            NEXT RETURN x.a AS y NEXT RETURN y=[0.1e0] AND y<>[0.1] AS v',
        '{a:TRUE,b:[n.f/10],c:FALSE} AS x NEXT RETURN DISTINCT x.b AS y ORDER BY y
            NEXT RETURN y=[0.1e0] AS v',
        '{a:TRUE,b:{x:{y:[n.f/10]}},c:FALSE} AS x NEXT RETURN x.b AS y NEXT RETURN y.x AS z
            NEXT RETURN z={y:[0.1e0]} AND z<>{y:[0.1]} AS v',
        'NULLIF({a:[n.f/10]},{a:[0.1e0]}) AS x NEXT RETURN x.a AS y NEXT RETURN y IS NULL AS v'
    ] LOOP
        q := 'MATCH (n:Numbers) RETURN '||q;
        ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
    END LOOP;
    -- A single trailing LIST may have different lengths. Preserve
    -- FLOAT identity, distinguish a missing element from a NULL slot
    -- and count whole elements even when each spans multiple leaves.
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN n.b THEN [n.f/10] ELSE [1,1/0] END AS x ORDER BY x
            NEXT RETURN x=[0.1e0] AND x<>[0.1] AND x IS TYPED LIST<FLOAT NOT NULL>[1] AS v',
        'CASE n.i WHEN 7 THEN [n.f/10,NULL] ELSE [n.f] END AS x
            NEXT RETURN x IS NOT TYPED LIST<FLOAT>[1] AND x IS TYPED LIST<FLOAT>[2]
            AND x IS NOT TYPED LIST<FLOAT NOT NULL> AS v',
        'COALESCE(NULL,[n.f/10],[],[1,2,3]) AS x NEXT RETURN DISTINCT x
            NEXT RETURN x=[0.1e0] AND x<>[0.1] AS v',
        'CASE WHEN n.b THEN [] ELSE [n.f/10] END AS x
            NEXT RETURN x=[] AND x IS TYPED LIST<FLOAT NOT NULL>[1] NOT NULL AS v',
        'CASE WHEN n.b THEN [n.f/10] ELSE [] END AS x NEXT RETURN x=[0.1e0] AND x<>[0.1] AS v',
        'NULLIF(CASE WHEN n.b THEN [n.f/10] ELSE [1,2] END,[0.1e0]) AS x
            NEXT RETURN x IS NULL AS v',
        'CASE WHEN n.b THEN {a:1,b:{c:2,d:[{k:n.f/10,l:TRUE}]}}
              ELSE {a:1,b:{c:2,d:[{k:n.f,l:TRUE},{k:3,l:FALSE}]}} END AS x
            NEXT RETURN x.b AS y NEXT RETURN y.d AS z NEXT RETURN
            z=[{k:0.1e0,l:TRUE}] AND z<>[{k:0.1,l:TRUE}]
            AND z IS TYPED LIST<RECORD{k FLOAT,l BOOL}>[1] AS v',
        'CASE WHEN n.b THEN [[n.f/10],[2]] ELSE [[n.i]] END AS x
            NEXT RETURN COALESCE(x,x) AS x NEXT RETURN x=[[0.1e0],[2]] AND x<>[[0.1],[2]] AS v'
    ] LOOP
        q := 'MATCH (n:Numbers) RETURN '||q;
        ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
    END LOOP;
    -- Selecting a record instead of a scalar at the same position
    -- changes the layout, even when both arms occupy two slots.
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN n.b THEN [{x:n.f/10}] ELSE [n.f,1] END AS x
            NEXT RETURN x=[{x:0.1e0}] AND x<>[{x:0.1}] AND x IS TYPED LIST<RECORD{x FLOAT}> AS v',
        'COALESCE([{x:{y:[n.f/10]}}],[n.f,1]) AS x
            NEXT RETURN x=[{x:{y:[0.1e0]}}] AND x<>[{x:{y:[0.1]}}] AS v',
        'CASE n.i WHEN 1 THEN {a:TRUE,b:n.f} ELSE {a:TRUE,b:[n.f/10]} END AS x
            NEXT RETURN DISTINCT x NEXT RETURN x={a:TRUE,b:[0.1e0]} AND x<>{a:TRUE,b:[0.1]} AS v',
        'CASE WHEN n.b THEN {a:TRUE,b:[n.f/10]} ELSE {a:TRUE,b:n.f} END AS x
            NEXT RETURN x IS TYPED RECORD{a BOOL,b LIST<FLOAT>} AND x.a AS v',
        'CASE WHEN n.b THEN {a:TRUE,b:[n.f/10]} ELSE {a:TRUE,b:n.f} END AS x
            NEXT RETURN x.b=[0.1e0] AND x.b<>[0.1] AND x.b IS TYPED LIST<FLOAT> AS v',
        'CASE WHEN NOT n.b THEN {a:TRUE,b:[n.f]} ELSE {a:TRUE,b:n.f/10} END AS x
            NEXT RETURN x.b=0.1e0 AND x.b<>0.1 AND x.b IS TYPED FLOAT AS v',
        'CASE WHEN n.b THEN {a:TRUE,b:[n.f/10]} ELSE {a:TRUE,b:n.f} END AS x
            NEXT RETURN x.b AS b NEXT RETURN b=[0.1e0] AND b<>[0.1] AS v',
        'CASE WHEN NOT n.b THEN {a:[n.i],b:[n.f]} ELSE {b:n.f/10} END AS x
            NEXT RETURN DISTINCT x.b AS b NEXT RETURN b=0.1e0 AND b<>0.1 AND b IS TYPED FLOAT AS v',
        'CASE WHEN n.b THEN {a:n.i} ELSE {b:[n.f]} END AS x
            NEXT RETURN x.b AS b ORDER BY b NEXT RETURN b IS NULL AS v',
        'CASE WHEN n.b THEN {b:NULL} ELSE {a:n.i,b:[n.f]} END AS x
            NEXT RETURN x.b AS b NEXT RETURN b IS NULL AND b IS TYPED FLOAT AS v',
        'COALESCE({a:n.i,b:[NULL]},{b:n.f}) AS x NEXT RETURN x.b AS b
            NEXT RETURN b IS NOT NULL AND b IS NOT TYPED LIST<FLOAT NOT NULL> AS v',
        'CASE WHEN NOT n.b THEN {a:n.i} ELSE {b:{x:n.f/10}} END AS x
            NEXT RETURN x.b AS b NEXT RETURN b.x AS v NEXT RETURN v=0.1e0 AND v<>0.1 AS v'
    ] LOOP
        q := 'MATCH (n:Numbers) RETURN '||q;
        ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
    END LOOP;
    -- Layouts can recur in different arms. A trailing empty list
    -- contributes zero slots, unlike a NULL list or a list of NULLs.
    -- A fixed, non-null constructor choice can span several slots.
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN n.b THEN {x:[n.f/10]} ELSE {x:[]} END AS x
            NEXT RETURN x={x:[0.1e0]} AND x<>{x:[0.1]} AS v',
        'CASE WHEN n.b THEN [[n.f/10]] ELSE [[]] END AS x
            NEXT RETURN x=[[0.1e0]] AND x<>[[0.1]] AS v',
        'CASE WHEN n.b THEN {x:[n.f/10]} WHEN n.i=7 THEN {x:n.f} ELSE {x:[]} END AS x
            NEXT RETURN x={x:[0.1e0]} AND x<>{x:[0.1]} AS v',
        'CASE WHEN n.b THEN {x:[n.f/10]} WHEN n.i=7 THEN {x:n.f} ELSE {x:[1]} END AS x
            NEXT RETURN x={x:[0.1e0]} AND x<>{x:[0.1]} AS v',
        'CASE WHEN n.b THEN {x:COALESCE([n.f/10],[n.i])} ELSE {x:[1]} END AS x
            NEXT RETURN x={x:[0.1e0]} AND x<>{x:[0.1]} AS v',
        'CASE WHEN n.b THEN {a:TRUE,x:[]} ELSE {a:TRUE,x:[n.f/10]} END AS r
            NEXT RETURN r.x AS x
            NEXT RETURN x=[] AND x IS TYPED LIST<FLOAT NOT NULL> NOT NULL AS v',
        'CASE WHEN n.b THEN {a:TRUE,x:[NULL]} WHEN n.i=7 THEN {a:TRUE,x:[]} ELSE {a:TRUE,x:n.f} END AS r
            NEXT RETURN DISTINCT r.x AS x
            NEXT RETURN x IS NOT NULL AND x IS NOT TYPED LIST<FLOAT NOT NULL> AS v',
        'CASE WHEN n.b THEN {a:TRUE,x:NULL} WHEN n.i=7 THEN {a:TRUE,x:[]} ELSE {a:TRUE,x:[n.f/10]} END AS r
            NEXT RETURN r.x AS x
            NEXT RETURN x IS NULL AS v',
        'CASE WHEN n.b THEN {a:TRUE,x:n.f/10} WHEN n.i=7 THEN {a:TRUE,x:[]} ELSE {a:TRUE,x:[n.f,2]} END AS r ORDER BY r
            NEXT RETURN r.x AS x
            NEXT RETURN x IS TYPED FLOAT AND x=0.1e0 AND x<>0.1 AS v',
        '{a:[1,2],x:CASE n.i WHEN 1 THEN [1/0,2] ELSE [n.f/10,2] END,z:[7,8]} AS r
            NEXT RETURN r.x AS x
            NEXT RETURN x=[0.1e0,2] AND x<>[0.1,2] AS v',
        '{a:COALESCE([{k:n.f/10,v:TRUE}],[{k:1/0,v:FALSE}]),b:[2]} AS r
            NEXT RETURN r.a AS x
            NEXT RETURN x=[{k:0.1e0,v:TRUE}] AND x<>[{k:0.1,v:TRUE}] AS v'
    ] LOOP
        q := 'MATCH (n:Numbers) RETURN '||q;
        ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
    END LOOP;
    -- A nullable terminal constructor needs a distinct representation
    -- for a missing result, an empty list, and a list of NULLs.
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN n.b THEN {x:CASE WHEN n.b THEN [n.f/10] END} ELSE {x:[1]} END AS x
            NEXT RETURN x={x:[0.1e0]} AND x<>{x:[0.1]} AS v',
        'CASE WHEN n.b THEN {x:COALESCE([n.f/10],[n.i,1])} ELSE {x:[1]} END AS x
            NEXT RETURN x={x:[0.1e0]} AND x<>{x:[0.1]} AS v',
        'CASE WHEN n.b THEN {x:COALESCE([n.f/10],[])} ELSE {x:[1]} END AS x
            NEXT RETURN x={x:[0.1e0]} AND x<>{x:[0.1]} AS v',
        '{x:CASE WHEN NOT n.b THEN [n.f/10] END} AS m
            NEXT RETURN m.x IS NULL AND m IS TYPED RECORD{x LIST<FLOAT>} AND m IS NOT TYPED RECORD{x LIST<FLOAT> NOT NULL} AS v',
        '{x:CASE WHEN n.b THEN [NULL] WHEN FALSE THEN [n.f/10] END} AS m
            NEXT RETURN m.x AS x
            NEXT RETURN x IS NOT NULL AND x IS NOT TYPED LIST<FLOAT NOT NULL> AS v',
        '{a:TRUE,x:CASE WHEN NOT n.b THEN [n.f/10] WHEN n.b THEN [] END} AS m
            NEXT RETURN DISTINCT m.x AS x
            NEXT RETURN x=[] AND x IS TYPED LIST<FLOAT NOT NULL> NOT NULL AS v',
        '{a:TRUE,x:CASE WHEN NOT n.b THEN [n.f/10] WHEN FALSE THEN [] END} AS m
            NEXT RETURN m.x AS x
            NEXT RETURN x IS NULL AS v',
        '{a:TRUE,x:CASE n.i WHEN 7 THEN [n.f/10] END} AS m
            NEXT RETURN m.x AS x
            NEXT RETURN x=[0.1e0] AND x<>[0.1] AS v',
        '{a:TRUE,x:NULLIF([n.f/10],[0.1])} AS m
            NEXT RETURN m.x AS x
            NEXT RETURN x=[0.1e0] AND x<>[0.1] AS v',
        '{a:{x:NULLIF([n.f/10],[0.1e0])},z:TRUE} AS m
            NEXT RETURN m.a AS a
            NEXT RETURN a.x IS NULL AS v',
        '{a:2,z:{x:CASE WHEN NOT n.b THEN [n.f/10] END}} AS m
            NEXT RETURN m.z AS z
            NEXT RETURN z.x AS x
            NEXT RETURN x IS NULL AS v'
    ] LOOP
        q := 'MATCH (n:Numbers) RETURN '||q;
        ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
    END LOOP;
    -- Non-final empty lists have a fixed slot. Keep the remaining
    -- fields in place and distinguish [] from NULL and [NULL].
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN n.b THEN {x:[n.f/10],z:2} ELSE {x:[],z:2} END AS x
            NEXT RETURN x={x:[0.1e0],z:2} AND x<>{x:[0.1],z:2} AS v',
        'CASE WHEN NOT n.b THEN {x:[],z:2} ELSE {x:[n.f/10],z:2} END AS m
            NEXT RETURN m.x AS x NEXT RETURN x=[0.1e0] AND x<>[0.1] AS v',
        'CASE WHEN n.b THEN {x:[],z:n.f/10} ELSE {x:[n.f/10],z:2} END AS m
            NEXT RETURN m.x=[] AND m.x IS TYPED LIST<INT NOT NULL> NOT NULL
              AND m IS TYPED RECORD{x LIST<INT>, z FLOAT} AND m.z<>0.1 AS v',
        'CASE WHEN n.b THEN {x:[],z:n.f} ELSE {x:[{a:n.f/10,b:1}],z:2} END AS m
            NEXT RETURN DISTINCT m.x AS x NEXT RETURN x=[] AND x IS NOT NULL AS v',
        'CASE WHEN n.b THEN {x:[NULL],z:n.f} ELSE {x:[],z:2} END AS m
            NEXT RETURN m.x AS x NEXT RETURN x IS NOT NULL AND x IS NOT TYPED LIST<FLOAT NOT NULL> AS v',
        'CASE WHEN n.b THEN {x:NULL,z:n.f} ELSE {x:[],z:2} END AS m
            NEXT RETURN m.x AS x NEXT RETURN x IS NULL AS v',
        'CASE WHEN n.b THEN {x:n.f/10,z:2} ELSE {x:[],z:2} END AS m
            NEXT RETURN m.x AS x NEXT RETURN x=0.1e0 AND x<>0.1 AS v',
        'CASE WHEN n.b THEN {x:[],z:n.f/10} END AS m
            NEXT RETURN m.x=[] AND m.z=0.1e0 AND m.z<>0.1 AS v'
    ] LOOP
        q := 'MATCH (n:Numbers) RETURN '||q;
        ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
    END LOOP;
END $constructor_choices$;

-- §19.3 SR 2–3, §20.7 SR 2g and §22.13 CR 1. The declared
-- scalar alternatives matter even if only comparable values reach
-- the operator. Mark the expected character position with @.
DO $scalar_comparison_flags$
DECLARE
    q text;
    pos int;
BEGIN
    FOREACH q IN ARRAY ARRAY[
        'RETURN CASE WHEN TRUE THEN 1 ELSE FALSE END @= 1 AS v',
        'RETURN ''語'' @<> COALESCE(''s'',TRUE) AS v',
        'RETURN CASE COALESCE(1,FALSE) WHEN @1 THEN TRUE ELSE FALSE END AS v',
        'RETURN CASE 1 WHEN @= COALESCE(1,FALSE) THEN TRUE ELSE FALSE END AS v',
        'MATCH (n:Numbers) WHERE CASE WHEN TRUE THEN 1 ELSE FALSE END @= 1 RETURN TRUE AS v',
        'RETURN COALESCE(1,FALSE) AS x NEXT RETURN x AS y NEXT RETURN y @= 1 AS v',
        'RETURN CASE WHEN TRUE THEN TRUE ELSE COALESCE(1,FALSE) @= 1 END AS v',
        'RETURN NULLIF(COALESCE(1,FALSE) @= 1,TRUE) IS NULL AS v',
        'RETURN (NULLIF(COALESCE(1,FALSE),1) @= 1) IS UNKNOWN AS v',
        'RETURN (CASE WHEN TRUE THEN 1 ELSE FALSE END@=NULL) IS UNKNOWN AS v'
    ] LOOP
        pos := position('@' IN q);
        q := replace(q,'@','');
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=
            ARRAY[pos]||CASE WHEN starts_with(q,'MATCH ') THEN ARRAY[1] ELSE ARRAY[]::integer[] END,q;
        ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'RETURN NULLIF(COALESCE(1,FALSE),1) IS NULL AS v',
        'RETURN CASE COALESCE(1,FALSE) WHEN IS NOT NULL THEN TRUE END AS v',
        'RETURN CASE WHEN TRUE THEN 1 ELSE 1e0 END=1 AS v'
    ] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GA04'),q;
        ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
    END LOOP;
END $scalar_comparison_flags$;

-- §19.3. A later record constructor or choice can reuse a field
-- from an earlier projection. Only the selected field contributes.
DO $next_field_comparisons$
DECLARE
    q text;
    body text;
    pos int;
    source constant text := 'RETURN {x:COALESCE(1,FALSE),z:1} AS r NEXT ';
BEGIN
    FOREACH body IN ARRAY ARRAY[
        'RETURN {y:r.x} AS s NEXT RETURN s.y = 1 AS v',
        'RETURN COALESCE(r.x,1) AS s NEXT RETURN s = 1 AS v',
        'RETURN {y:r.x,z:r.z} AS s NEXT RETURN CASE s.y WHEN 1 THEN TRUE END AS v',
        'RETURN {y:r.x} AS s NEXT RETURN s AS u NEXT RETURN u.y = 1 AS v',
        'RETURN CASE WHEN TRUE THEN {y:r.x} ELSE {y:r.z} END AS s NEXT RETURN s.y = 1 AS v'
    ] LOOP
        q := source||body;
        pos := CASE WHEN strpos(q,'WHEN 1 THEN')>0 THEN strpos(q,'WHEN 1 THEN')+5 ELSE strpos(q,'= 1') END;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=ARRAY[pos],q;
        ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
    END LOOP;
    FOREACH body IN ARRAY ARRAY[
        'RETURN {y:r.x,z:r.z} AS s NEXT RETURN s.z = 1 AS v',
        'RETURN COALESCE(r.z,1e0) AS s NEXT RETURN s = 1 AS v',
        'RETURN {x:r.z} AS r NEXT RETURN r.x = 1 AS v'
    ] LOOP
        q := source||body;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GA04'),q;
        ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
    END LOOP;
    -- Repeated references must not expand the entire input tree.
    FOREACH body IN ARRAY ARRAY[
        repeat('RETURN {x:r.x} AS r NEXT ',520),
        repeat('RETURN {x:COALESCE(r.x,r.x)} AS r NEXT ',40)
    ] LOOP
        q := source||body||'RETURN r.x = 1 AS v';
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=
               ARRAY[position('= 1' IN q)],right(q,120);
    END LOOP;
END $next_field_comparisons$;

-- §19.3 SR 3. Rebuilding a record must preserve the declared
-- alternatives inside a copied list or record. Check the operator
-- position across aliases, repeated copies and simple CASE.
DO $rebuilt_field_comparisons$
DECLARE
    item record;
    alt text;
    body text;
    q text;
    pos int;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('{z:COALESCE(1,#)}','{z:1}','{z:NULL}'),
        ('[COALESCE(1,#)]','[1]','[]'),
        ('{子:[{z:COALESCE(1,#)}]}','{子:[{z:1}]}','{子:[]}')
    ) t(src,rhs,neutral) LOOP
        FOREACH alt IN ARRAY ARRAY['FALSE','2e0','NULL'] LOOP
            FOREACH body IN ARRAY ARRAY[
                'RETURN r.x @= ?',
                'RETURN r.x AS a NEXT RETURN a @= ?',
                'RETURN {y:r.x} AS s NEXT RETURN s.y @= ?',
                'RETURN {y:r.x} AS s NEXT RETURN {t:s.y} AS u NEXT RETURN ? @= u.t',
                'RETURN {y:COALESCE(r.x,r.x)} AS s NEXT RETURN CASE s.y WHEN @? THEN TRUE END',
                'RETURN CASE WHEN TRUE THEN {y:r.x} ELSE {y:r.x} END AS s NEXT RETURN s.y @= s.y'
            ] LOOP
                q := 'RETURN {x:'||replace(item.src,'#',alt)||'} AS r NEXT '||
                     replace(body,'?',item.rhs)||' AS v';
                pos := position('@' IN q);
                q := replace(q,'@','');
                ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=
                       CASE WHEN alt='FALSE' THEN ARRAY[pos] ELSE ARRAY[]::int[] END,q;
                ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
            END LOOP;
        END LOOP;
        FOREACH body IN ARRAY ARRAY[
            'RETURN {a:r.x,b:r.k} AS s NEXT RETURN s.b = ?',
            'RETURN {a:r.x} AS s NEXT RETURN s.a = '||item.neutral,
            'RETURN {a:r.x} AS s NEXT RETURN NULLIF(s.a,?) IS NULL'
        ] LOOP
            q := 'RETURN {x:'||replace(item.src,'#','FALSE')||',k:'||item.rhs||'} AS r NEXT '||
                 replace(body,'?',item.rhs)||' AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GA04'),q;
            PERFORM FROM gql.request(q) t(v boolean);
        END LOOP;
    END LOOP;
    -- Reuse a shared input twice per level. Expanding every path
    -- would make even this short chain impractical to check.
    FOREACH alt IN ARRAY ARRAY['FALSE','2e0'] LOOP
        q := 'RETURN {x:{z:COALESCE(1,'||alt||')}} AS r NEXT '||
             repeat('RETURN {x:{a:r.x,b:r.x}} AS r NEXT ',40)||'RETURN r.x = r.x AS v';
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=
               CASE WHEN alt='FALSE' THEN ARRAY[position('= r.x' IN q)] ELSE ARRAY[]::int[] END,right(q,120);
    END LOOP;
    -- Different record layouts can still expose the same field.
    -- Neither a missing field nor its unrelated siblings give
    -- evidence of an incompatible pair at that position.
    FOR item IN SELECT * FROM (VALUES
        ('{x:1}','{w:1,x:FALSE}',true),
        ('{x:1}','{w:1,x:2e0}',false),
        ('{x:1}','{w:FALSE}',false),
        ('{x:COALESCE(1,FALSE)}','{w:1}',true),
        ('{x:COALESCE(1,FALSE)}','TRUE',true),
        ('{x:1}','[]',false)
    ) t(a,b,need) LOOP
        q := 'RETURN {x:CASE WHEN TRUE THEN '||item.a||' ELSE '||item.b||' END} AS r NEXT '||
             'RETURN {y:r.x} AS s NEXT RETURN s.y AS t NEXT RETURN t.x = 1 AS v';
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=
               CASE WHEN item.need THEN ARRAY[position('= 1' IN q)] ELSE ARRAY[]::int[] END,q;
        ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
    END LOOP;
END $rebuilt_field_comparisons$;

-- Inline predicates that read a NEXT input are qualified once,
-- before OPTIONAL MATCH supplies the missing row.
DO $next_inline_inputs$
DECLARE
    item record;
    q text;
    opt text;
    results boolean[];
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('COALESCE(1,FALSE)','x=1',true),
        ('1','x=1',true), ('1','x=2',false),
        ('7','m.i=x',true), ('1','m.i=x',false),
        ('7','x=m.i',true), ('1','x=m.i',false),
        ('CAST(NULL AS INT)','x IS NULL',true),
        ('CAST(NULL AS INT)','x=1',false),
        ('1','x=1 AND m.i=7',true), ('1','x=2 AND m.i=7',false),
        ('1','x=2 OR m.i=7',true), ('1','m.i=7',true)
    ) t(input,pred,hit) LOOP
        FOREACH opt IN ARRAY ARRAY['','OPTIONAL '] LOOP
            FOREACH q IN ARRAY ARRAY[
                format('RETURN %s AS x NEXT %sMATCH (m:Numbers WHERE %s) RETURN m IS NOT NULL AS v',
                       item.input,opt,item.pred),
                format('RETURN %s AS x NEXT %sMATCH (m:Numbers) WHERE %s RETURN m IS NOT NULL AS v',
                       item.input,opt,item.pred)
            ] LOOP
                SELECT ARRAY(SELECT v FROM gql.request(q) t(v boolean)) INTO results;
                ASSERT results=CASE WHEN item.hit THEN ARRAY[true] WHEN opt='' THEN ARRAY[]::boolean[]
                                    ELSE ARRAY[false] END,q;
            END LOOP;
        END LOOP;
    END LOOP;
END $next_inline_inputs$;

-- §19.3 SR 2–3, §20.7 SR 5 and §22.13 CR 1. Without GA04 the
-- declared alternatives must be pairwise comparable, including arms
-- the current row cannot select. Attribute both predicates to their
-- operators, not to the CASE selector or a field inside the result.
DO $structured_comparisons$
DECLARE
    q text;
    item record;
    prefix constant text := 'MATCH (n:Numbers) RETURN ';
BEGIN
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN n.b THEN {x:n.f/10} ELSE {x:[]} END AS x
            NEXT RETURN x={x:0.1e0} AND x<>{x:0.1} AS v',
        'CASE WHEN n.b THEN {x:[n.f/10]} WHEN n.i=7 THEN {x:n.f} ELSE {x:{v:n.f}} END AS x
            NEXT RETURN x={x:[0.1e0]} AND x<>{x:[0.1]} AS v'
    ] LOOP
        q := prefix||q;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04'
                     ORDER BY character_position)=ARRAY[position('x={' IN q)+1,position('<>' IN q)],q;
        BEGIN
            PERFORM v FROM gql.request(q) t(v boolean);
            ASSERT false,q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM='GQL comparison operands have incompatible component types',q;
        END;
    END LOOP;
    FOR item IN SELECT * FROM (VALUES
        ('{x:{a:1}}={x:{b:1}}','='),
        ('[{x:1}]=[{x:TRUE}]','='),
        ('CASE {x:[1]} WHEN {x:1} THEN TRUE ELSE FALSE END','{x:1}'),
        ('CASE WHEN {x:[1]}={x:[TRUE]} THEN NULL ELSE {x:[1]} END IS NULL','='),
        ('CASE WHEN TRUE THEN {x:1} ELSE {x:[]} END={x:1}','='),
        ('[1] AS a NEXT RETURN NULLIF(a,a)=1','='),
        ('{x:1} AS a NEXT RETURN a AS r NEXT RETURN r={x:[1]}','='),
        ('{x:1} AS a NEXT RETURN a.x=[1]','='),
        ('{x:[1],y:1}.x=[TRUE]','='),
        ('[] AS a NEXT RETURN {x:a}={x:1}','=')
    ) vars(expr,op) LOOP
        q := 'RETURN '||item.expr||' AS v';
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=
               ARRAY[position(item.op IN q)],q;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN TRUE THEN [1] ELSE [] END=[1]',
        'CASE [1] WHEN [1] THEN {x:1} END={x:2e0}',
        '{b:[1],a:TRUE}={a:FALSE,b:[2e0]}',
        'COALESCE(NULLIF({x:1},{x:2}),NULL)={x:1}',
        'NULLIF({x:[1]},{x:[TRUE]}) IS NULL',
        '[NULL]=[TRUE]', '[1,TRUE]=[]',
        '{x:1,y:[TRUE]}.x=1',
        '{x:[1],z:2} AS a NEXT RETURN a.x=[1e0]'
    ] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN '||q||' AS v') WHERE feature_id='GA04'),q;
    END LOOP;
END $structured_comparisons$;

-- Equal JSON spellings do not imply equal numeric grouping keys.
DO $grouped_float_components$
DECLARE
    q text;
    second_id gql.graphid;
    third_id gql.graphid;
BEGIN
    WITH ids AS (INSERT INTO type_resolution._ids(kind) VALUES ('n') RETURNING id)
    INSERT INTO type_resolution.nodes(id,labels,properties)
    SELECT id, ARRAY['Numbers'], gql.pack_property_map(ARRAY['f'], ARRAY[gql.pack_exact_scalar(0.1)])
    FROM ids RETURNING id INTO STRICT second_id;
    COMMIT;
    -- An interior truncation can make distinct CASE layouts equal.
    q := 'MATCH (n:Numbers) RETURN CASE WHEN n.b THEN {a:[[7,n.m]],b:[[]]}
          ELSE {a:[[7]],b:[[]]} END AS r
          NEXT LET x TYPED RECORD {a LIST<LIST<INT64>[1]>,b LIST<LIST<INT64>>} = r RETURN x';
    ASSERT (SELECT count(*)=1 AND bool_and(x='{"a":[[7]],"b":[[]]}'::jsonb)
            FROM gql.request(q||' NEXT RETURN DISTINCT x NEXT RETURN x') t(x jsonb)),q;
    ASSERT (SELECT count(*)=1 AND bool_and(c=2)
            FROM gql.request(q||' NEXT RETURN count(*) AS c GROUP BY x') t(c bigint)),q;
    FOREACH q IN ARRAY ARRAY[
        'RETURN [CASE WHEN n.b THEN n.f/10 ELSE n.f END] AS x NEXT RETURN count(*) AS c GROUP BY x',
        'RETURN [CASE WHEN n.b THEN n.f/10 ELSE n.f END] AS x NEXT RETURN count(*) AS c, x GROUP BY x'
    ] LOOP
        q := 'MATCH (n:Numbers) '||q;
        IF position(' AS c, x' IN q)>0 THEN
            ASSERT (SELECT count(*)=2 AND bool_and(c=1 AND x='[0.1]'::jsonb)
                    FROM gql.request(q) t(c bigint,x jsonb)),q;
        ELSE
            ASSERT (SELECT count(*)=2 AND bool_and(c=1) FROM gql.request(q) t(c bigint)),q;
        END IF;
    END LOOP;
    q := 'MATCH (n:Numbers) RETURN {a:[CASE WHEN n.b THEN n.f/10 ELSE n.f END]} AS x
          NEXT RETURN count(*)>0 AND x.a=[0.1e0] AS v GROUP BY x';
    ASSERT (SELECT array_agg(v ORDER BY v)=ARRAY[false,true] FROM gql.request(q) t(v boolean)),q;
    q := 'MATCH (n:Numbers) RETURN CASE WHEN n.b THEN {a:[n.f/10]} ELSE {a:[n.f]} END AS x
          ORDER BY x NEXT RETURN count(*)>0 AND x.a=[0.1e0] AS v GROUP BY x';
    ASSERT (SELECT array_agg(v ORDER BY v)=ARRAY[false,true] FROM gql.request(q) t(v boolean)),q;
    -- §22.12 and §19.3. SQL arrays can agree on all scalar tags
    -- even when the selected structures are not comparable.
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN n.b THEN {a:TRUE,b:[n.f]} ELSE {a:TRUE,b:n.f} END',
        'CASE WHEN n.b THEN [{x:n.f}] ELSE [n.f] END',
        'CASE WHEN n.b THEN {k:n.f} ELSE {j:n.f} END',
        'CASE WHEN n.b THEN {k:n.f,l:TRUE} ELSE {x:{y:n.f,l:TRUE}} END',
        'CASE WHEN n.b THEN [[n.f],1] ELSE [n.f,2] END',
        'CASE WHEN n.f IS NOT NULL THEN {k:CASE WHEN n.b THEN n.f ELSE TRUE END} ELSE {j:n.f} END'
    ] LOOP
        BEGIN
            PERFORM x FROM gql.request('MATCH (n:Numbers) RETURN '||q||
                ' AS x ORDER BY x NEXT RETURN x') t(x jsonb);
            ASSERT false,q;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
        BEGIN
            PERFORM x FROM gql.request('MATCH (n:Numbers) RETURN '||q||
                ' AS x NEXT RETURN DISTINCT x NEXT RETURN x') t(x jsonb);
            ASSERT false,q;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    -- Computed keys trigger a separate sort over the projection.
    FOREACH q IN ARRAY ARRAY[
        ', n.f AS y ORDER BY y+1, x',
        ', n.f AS y ORDER BY x, y+1',
        ', count(*) AS c GROUP BY n ORDER BY x, MAX(n.f)+1',
        ', n.f AS y ORDER BY y+1, x, x DESC LIMIT 1'
    ] LOOP
        q := 'MATCH (n:Numbers) RETURN CASE WHEN n.b THEN {k:n.f} ELSE {j:n.f} END AS x' ||
            q || ' NEXT RETURN x';
        BEGIN
            PERFORM x FROM gql.request(q) t(x jsonb);
            ASSERT false,q;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    -- Unselected shapes, NULL components, unequal list lengths and
    -- discarded record fields cannot witness a shape mismatch.
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN n.f IS NOT NULL THEN {k:n.f} ELSE {j:n.f} END AS x ORDER BY x NEXT RETURN x',
        'CASE WHEN n.b THEN {a:TRUE,b:[n.f]} ELSE {a:TRUE,b:NULL} END AS x
            NEXT RETURN DISTINCT x NEXT RETURN x',
        'CASE WHEN n.b THEN [{x:n.f}] ELSE [n.f,1] END AS x ORDER BY x NEXT RETURN x',
        'CASE WHEN n.b THEN [{x:n.f}] ELSE [n.f,1] END AS x, n.f AS y
            ORDER BY y+1, x NEXT RETURN x',
        'CASE WHEN n.b THEN {j:1,k:[n.f]} ELSE {k:[n.f]} END AS r
            NEXT RETURN DISTINCT r.k AS x NEXT RETURN x',
        'CASE WHEN n.b THEN {j:1,k:[n.f]} ELSE {j:1} END AS r
            NEXT RETURN r.k AS x ORDER BY x NEXT RETURN x'
    ] LOOP
        q := 'MATCH (n:Numbers) RETURN '||q;
        ASSERT (SELECT count(*)=2 FROM gql.request(q) t(x jsonb)),q;
    END LOOP;
    -- §19.3 GR2 b ii. A different list cardinality decides
    -- inequality before any element comparison. No unselected
    -- alternative can change the cardinality of a selected list.
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN n.b THEN {z:[n.f]} ELSE {z:[TRUE,2]} END',
        'CASE WHEN n.b THEN {z:[n.f]} WHEN FALSE THEN {z:n.f} ELSE {z:[TRUE,2]} END',
        'CASE WHEN n.b THEN {z:[{k:n.f,v:TRUE}]} ELSE {z:[{k:n.f,v:1},{k:n.f,v:2}]} END',
        'CASE WHEN n.b THEN {z:[]} WHEN FALSE THEN {z:n.f} ELSE {z:[{k:n.f,v:TRUE}]} END'
    ] LOOP
        ASSERT (SELECT count(*)=2 FROM gql.request('MATCH (n:Numbers) RETURN '||q||
            ' AS x ORDER BY x NEXT RETURN x') t(x jsonb)),q;
        ASSERT (SELECT count(*)=2 FROM gql.request('MATCH (n:Numbers) RETURN '||q||
            ' AS x NEXT RETURN DISTINCT x NEXT RETURN x') t(x jsonb)),q;
    END LOOP;
    -- A field outside the variable tail is still compared globally.
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN n.b THEN {a:n.f,z:[1]} ELSE {a:TRUE,z:[1,2]} END',
        'CASE WHEN n.b THEN {z:[n.f]} WHEN FALSE THEN {z:n.f} ELSE {z:[TRUE]} END'
    ] LOOP
        BEGIN
            PERFORM x FROM gql.request('MATCH (n:Numbers) RETURN '||q||
                ' AS x NEXT RETURN DISTINCT x NEXT RETURN x') t(x jsonb);
            ASSERT false,q;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    -- The conflict can occur at a shorter observed length only.
    -- A non-null record and a Boolean are not comparable there.
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN n.b THEN [{a:n.f}] WHEN m.b THEN [TRUE] ELSE [TRUE,2] END',
        'CASE WHEN m.b THEN [TRUE] WHEN n.b THEN [{a:n.f}] ELSE [TRUE,2] END',
        'CASE WHEN n.b THEN {x:[{a:n.f}]} WHEN m.b THEN {x:[TRUE]} ELSE {x:[TRUE,2]} END'
    ] LOOP
        BEGIN
            PERFORM x FROM gql.request('MATCH (n:Numbers) MATCH (m:Numbers) RETURN '||q||
                ' AS x NEXT RETURN DISTINCT x NEXT RETURN x') t(x jsonb);
            ASSERT false,q;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    -- No equal length, or a NULL element at the shared position.
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN n.b THEN [{a:n.f}] WHEN m.b THEN [] ELSE [TRUE,2] END',
        'CASE WHEN n.b THEN [{a:n.f}] WHEN m.b THEN [NULL] ELSE [TRUE,2] END'
    ] LOOP
        ASSERT (SELECT count(*)=3 FROM gql.request('MATCH (n:Numbers) MATCH (m:Numbers) RETURN '||q||
            ' AS x NEXT RETURN DISTINCT x NEXT RETURN x') t(x jsonb)),q;
    END LOOP;
    -- A single layout still needs leaf checks on the first ORDER BY
    -- key, after a computed key, and after renaming the input via NEXT.
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN n.b THEN [n.f] ELSE [TRUE] END AS x ORDER BY x',
        'CASE WHEN n.b THEN [n.f] ELSE [TRUE] END AS x, n.f AS y ORDER BY y+1, x',
        'CASE WHEN n.b THEN [n.f] ELSE [TRUE] END AS r NEXT RETURN r AS x ORDER BY x',
        'CASE WHEN n.b THEN {a:n.f,z:[1]} ELSE {a:TRUE,z:[1,2]} END AS x ORDER BY x'
    ] LOOP
        BEGIN
            PERFORM x FROM gql.request('MATCH (n:Numbers) RETURN '||q||
                ' NEXT RETURN x') t(x jsonb);
            ASSERT false,q;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    -- Three rows, one shared length. A longer list cannot hide a
    -- shorter conflict or cause an error against a different length.
    WITH ids AS (INSERT INTO type_resolution._ids(kind) VALUES ('n') RETURNING id)
    INSERT INTO type_resolution.nodes(id,labels,properties)
    SELECT id, ARRAY['Numbers'], gql.pack_property_map(ARRAY['b'], ARRAY[gql.pack_property_scalar(false)])
    FROM ids RETURNING id INTO STRICT third_id;
    COMMIT;
    q := 'MATCH (n:Numbers) RETURN CASE WHEN n.b THEN [n.f] WHEN n.b IS FALSE THEN [TRUE]
            ELSE [TRUE,2] END AS x ORDER BY x NEXT RETURN x';
    BEGIN
        PERFORM x FROM gql.request(q) t(x jsonb);
        ASSERT false,q;
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ROLLBACK;
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN n.b THEN [n.f] WHEN n.b IS FALSE THEN [] ELSE [TRUE,2] END AS x ORDER BY x',
        'CASE WHEN n.b THEN [n.f] WHEN n.b IS FALSE THEN [NULL] ELSE [TRUE,2] END AS x,
            n.f AS y ORDER BY y+1, x'
    ] LOOP
        ASSERT (SELECT count(*)=3 FROM gql.request('MATCH (n:Numbers) RETURN '||q||
            ' NEXT RETURN x') t(x jsonb)),q;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'CASE WHEN n.b THEN {x:[n.f/10],z:1} ELSE {x:[],z:1} END',
        'CASE WHEN n.b THEN {x:[],z:1} ELSE {x:[NULL],z:n.f} END'
    ] LOOP
        ASSERT (SELECT count(*)=2 AND count(*) FILTER (WHERE x='[]'::jsonb)=1
                FROM gql.request('MATCH (n:Numbers) RETURN '||q||
                    ' AS m ORDER BY m NEXT RETURN DISTINCT m.x AS x NEXT RETURN x') t(x jsonb)),q;
    END LOOP;
    DELETE FROM type_resolution.nodes WHERE id IN (second_id,third_id);
END $grouped_float_components$;

-- §20.7 and §4.14.4.3 with GQ20. NULLIF returns a member of its
-- first operand only. Preserve the selected family or NULL across
-- NEXT and keep a comparison error distinct from a failed type test.
DO $next_nullif_choices$
DECLARE
    item record;
    q text;
    src text;
    detail text;
    state text;
    prefix constant text := 'MATCH (n:Numbers) RETURN ';
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('NULLIF(CASE WHEN n.b THEN TRUE ELSE 1 END,FALSE)','@ IS TRUE',NULL),
        ('NULLIF(CASE n.i WHEN 7 THEN TRUE ELSE ''x'' END,TRUE)','@ IS UNKNOWN',NULL),
        ('NULLIF(COALESCE(''x'',FALSE),''y'')','@ IS NORMALIZED',NULL),
        ('NULLIF(CASE WHEN n.b THEN 1.25 ELSE FALSE END,2)','@+0=1.25',NULL),
        ('NULLIF(NULLIF(CASE WHEN n.b THEN 1 ELSE TRUE END,2),1)','@ IS NULL',NULL),
        ('NULLIF(CASE WHEN n.b THEN 1 ELSE TRUE END,TRUE)','@ IS NULL','22G04'),
        ('NULLIF(CASE WHEN n.b THEN 1 ELSE TRUE END,2)','@ IS TRUE','22G03')
    ) t(expr,body,err) LOOP
        src := item.expr||' AS x';
        FOREACH q IN ARRAY ARRAY[
            prefix||replace(item.body,'@',item.expr)||' AS v',
            prefix||src||' NEXT RETURN '||replace(item.body,'@','x')||' AS v',
            prefix||'DISTINCT '||src||' NEXT RETURN '||replace(item.body,'@','x')||' AS v',
            prefix||src||' GROUP BY n NEXT YIELD x AS y RETURN '||replace(item.body,'@','y')||' AS v'
        ] LOOP
            ASSERT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GQ20')=(position(' NEXT ' IN q)>0),q;
            BEGIN
                ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
                ASSERT item.err IS NULL,q;
            EXCEPTION WHEN SQLSTATE '22G03' OR SQLSTATE '22G04' THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL,state=RETURNED_SQLSTATE;
                ASSERT state=item.err AND detail='Status: error: data exception - '||
                    CASE state WHEN '22G03' THEN 'invalid value type' ELSE 'values not comparable' END,q;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
    q := prefix||'NULLIF(CASE WHEN n.b THEN TRUE ELSE 1 END,FALSE) AS x,
        NULLIF(CASE n.i WHEN 7 THEN ''s'' ELSE TRUE END,''x'') AS y,
        NULLIF(COALESCE(1.250,FALSE),2) AS z NEXT RETURN x,y,z,
        x IS TYPED BOOL AS a,y IS TYPED STRING AS b,z IS TYPED FLOAT AS c';
    ASSERT (SELECT x='true' AND y='"s"' AND z='1.25' AND a AND b AND NOT c
        FROM gql.request(q) t(x jsonb,y jsonb,z jsonb,a boolean,b boolean,c boolean)),q;
    ASSERT (SELECT scale((gql.unpack_numeric_scalar(z)).exact)=3
        FROM gql.request(q) t(x jsonb,y jsonb,z gql.property_scalar,a boolean,b boolean,c boolean)),q;
END $next_nullif_choices$;

-- A tagged column retains the same domain checks as the original
-- projection, including when the next statement requests no rows.
DO $next_choice_domains$
DECLARE
    q text;
    detail text;
    after_projection text;
    expr constant text := 'CASE WHEN n.i=1 THEN 1e0 ELSE TRUE END AS x';
BEGIN
    PERFORM gql.request('INSERT (:ChoiceTags {i:1}), (:ChoiceTags {i:2})');
    COMMIT;
    FOREACH after_projection IN ARRAY ARRAY['',' NEXT RETURN x AS v',' NEXT RETURN x AS v LIMIT 0'] LOOP
        FOREACH q IN ARRAY ARRAY[
            'MATCH (n:ChoiceTags) RETURN DISTINCT '||expr||after_projection,
            'MATCH (n:ChoiceTags) RETURN '||expr||' ORDER BY x'||after_projection
        ] LOOP
            IF after_projection='' THEN
                IF q LIKE '% ORDER BY x' THEN
                    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q) ORDER BY feature_id) =
                        ARRAY['GA04','GA04','GV65','GV67'],q;
                    ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=
                        ARRAY[length(q),1],q;
                ELSE
                    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q) ORDER BY feature_id) = ARRAY['GA04','GV65','GV67'],q;
                    ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=ARRAY[1],q;
                END IF;
            END IF;
            BEGIN
                PERFORM FROM gql.request(q) t(v jsonb);
                RAISE EXCEPTION 'accepted incomparable values for %',q;
            EXCEPTION WHEN SQLSTATE '22G04' THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                ASSERT detail='Status: error: data exception - values not comparable',q;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
END $next_choice_domains$;

-- §16.17 SR 1 / §22.14 CR 1 / §24.6. Comparability is a property
-- of the declared result arms, even on empty input. Check the
-- position of the offending key and leave independent keys alone.
DO $sort_domains$
DECLARE
    q text;
    arm text;
    prefix constant text := 'MATCH (n:ChoiceTags) ORDER BY n.i, ';
    detail text;
BEGIN
    FOREACH arm IN ARRAY ARRAY[
        'CASE WHEN TRUE THEN 1 ELSE FALSE END',
        'CASE 1 WHEN 1 THEN ''s'' WHEN 2 THEN TRUE ELSE NULL END',
        'CASE WHEN TRUE THEN COALESCE(NULL, 1e0) ELSE LOWER(''S'') END',
        'COALESCE(NULL, 1, FALSE)',
        'CASE WHEN TRUE THEN NULLIF(1, 2) ELSE (1 = 2) END',
        'CASE WHEN TRUE THEN 1+1 ELSE CASE WHEN TRUE THEN ''t'' END END',
        'CASE WHEN TRUE THEN 1 ELSE UNKNOWN END',
        'CASE WHEN TRUE THEN 1 ELSE EXISTS { RETURN 1 AS x } END'
    ] LOOP
        q := prefix || arm || ' DESC RETURN TRUE AS ok';
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04'
                     ORDER BY character_position) = ARRAY[1,length(prefix)+1],q;
        q := 'RETURN ' || arm || ' AS z, TRUE AS t ORDER BY t, z';
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04') =
               ARRAY[length(q)],q;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'RETURN TRUE AS b, 1 AS i, ''x'' AS s ORDER BY b,i,s',
        'RETURN CASE WHEN TRUE THEN 1 ELSE FALSE END AS z, 1 AS v ORDER BY v',
        'RETURN CASE WHEN TRUE THEN 1 ELSE 1e0 END AS z ORDER BY z',
        'RETURN CASE 1 WHEN 1 THEN FALSE ELSE UNKNOWN END AS z ORDER BY z',
        'RETURN COALESCE(NULL, NULLIF(1,2),1e0) AS z ORDER BY z',
        'RETURN CASE WHEN TRUE THEN NULL ELSE ''x'' END AS z ORDER BY z',
        'RETURN (CASE WHEN TRUE THEN 1 ELSE FALSE END) IS NULL AS z ORDER BY z',
        'MATCH (n:ChoiceTags) ORDER BY n.i,n RETURN n'
    ] LOOP
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=
            CASE WHEN starts_with(q,'MATCH ') THEN ARRAY[1] ELSE ARRAY[]::integer[] END,q;
    END LOOP;
    q := 'SELECT CASE WHEN TRUE THEN TRUE ELSE 1 END AS z FROM CURRENT_GRAPH MATCH (n:ChoiceTags) ORDER BY z';
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04') =
           ARRAY[length(q)],q;
    q := 'MATCH (n:ChoiceTags) RETURN CASE WHEN TRUE THEN ''出力'' ELSE 1 END AS n ORDER BY n';
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04') =
           ARRAY[length(q),1],q;
    q := 'RETURN COALESCE(' || repeat('NULL,',1050) || '1,FALSE) AS z ORDER BY z,z DESC';
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04'
                 ORDER BY character_position) = ARRAY[length(q)-7,length(q)-5],q;
    -- The extension still runs a homogeneous selection. Reaching a
    -- second incomparable family raises the request diagnostic.
    q := 'RETURN CASE WHEN TRUE THEN TRUE ELSE 1 END AS z ORDER BY z';
    ASSERT (SELECT z='true'::jsonb FROM gql.request(q) t(z jsonb));
    -- Both the sort key and the aggregate operand are ordering sites.
    q := prefix || 'MIN(CASE WHEN TRUE THEN 1 ELSE FALSE END) RETURN TRUE AS ok';
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04'
                 ORDER BY character_position) = ARRAY[1,length(prefix)+1,length(prefix)+5],q;
    ASSERT (SELECT count(*)=2 FROM gql.request(q) t(ok boolean));
    q := prefix || 'MAX(CASE WHEN n.i=1 THEN 1 ELSE FALSE END) RETURN TRUE AS ok';
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04'
                 ORDER BY character_position) = ARRAY[1,length(prefix)+1,length(prefix)+5],q;
    BEGIN
        PERFORM FROM gql.request(q) t(ok boolean);
        ASSERT false,q;
    EXCEPTION WHEN SQLSTATE '22G04' THEN
        GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
        ASSERT detail='Status: error: data exception - values not comparable',q;
    END;
    ROLLBACK;
END $sort_domains$;
DELETE FROM type_resolution.nodes WHERE 'ChoiceTags'=ANY(labels);

-- The wide compiler fixes its carrier before normal result adaptation.
DO $wide_next_choice$
DECLARE
    q text;
    repeated text;
    suffix text;
    detail text;
BEGIN
    FOREACH repeated IN ARRAY ARRAY['',repeat('WHEN n.i=0 THEN FALSE ',520)] LOOP
        FOREACH suffix IN ARRAY ARRAY['RETURN','SELECT'] LOOP
            q := 'MATCH (n:Numbers) RETURN CASE '||repeated||'WHEN n.b THEN 1e0 ELSE FALSE END AS x
                  NEXT '||suffix||' x+9007199254740992=9007199254740992e0 AS v';
            ASSERT (SELECT v FROM gql.request(q) t(v bool)),right(q,150);
            q := 'MATCH (n:Numbers) RETURN CASE '||repeated||'WHEN n.b THEN 9007199254740993
                  WHEN FALSE THEN 1e0 ELSE TRUE END AS x NEXT '||suffix||' x-9007199254740992=0 AS v';
            ASSERT (SELECT v FROM gql.request(q) t(v bool)),right(q,150);
            q := 'MATCH (n:Numbers) RETURN CASE '||repeated||'WHEN n.b THEN TRUE ELSE 1e0 END AS x
                  NEXT '||suffix||' x+1=2 AS v';
            BEGIN
                PERFORM FROM gql.request(q) t(v bool);
                RAISE EXCEPTION 'invalid selected tag in %',right(q,150);
            EXCEPTION WHEN SQLSTATE '22G03' THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                ASSERT detail='Status: error: data exception - invalid value type',right(q,150);
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
END $wide_next_choice$;

-- GV45 constructors before NEXT must preserve each scalar tag. Check
-- both projected fields and whole records, including duplicate and
-- distinct rows, a NULL slot and a sibling containing U+0000.
BEGIN;
SAVEPOINT dup_tags;
DO $grouped_frames$
DECLARE
    q text;
    item record;
    r record;
BEGIN
    WITH ids AS (
        INSERT INTO type_resolution._ids(kind)
        SELECT 'n' FROM generate_series(1,3) RETURNING id
    )
    INSERT INTO type_resolution.nodes(id,labels,properties)
    SELECT id, ARRAY['DupTags'], gql.pack_property_map(ARRAY['f','s','d','b'], ARRAY[
        gql.pack_property_scalar(1::float8),gql.pack_property_scalar(decode('610062','hex')),
        gql.pack_exact_scalar(7.250),gql.pack_property_scalar(row_number() OVER ()=1)])
    FROM ids;
    q := 'MATCH (n:DupTags) RETURN DISTINCT n.b IS TRUE AS b';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
    ASSERT (SELECT count(*)=2 AND count(*) FILTER (WHERE b)=1 AND count(*) FILTER (WHERE NOT b)=1
        FROM gql.request(q) t(b bool)),q;
    FOR item IN SELECT * FROM (VALUES
        ('DISTINCT ','',2),('',' GROUP BY n',3),('DISTINCT ',' GROUP BY n',2),('',' GROUP BY y,a,z',2)
    ) t(qual,grp,cnt) LOOP
        q := 'MATCH (n:DupTags) RETURN '||item.qual||
            '{x:n.f,m:n.m,s:n.s,d:n.d,b:n.b} AS y,{x:n.f}.x AS a,[n.f] AS z'||item.grp||
            ' NEXT RETURN y.x IS TYPED FLOAT AS f, a IS TYPED FLOAT AS g,
            y.x+9007199254740992=9007199254740992e0 AS x,
            a+9007199254740992=9007199254740992e0 AS z,z IS TYPED LIST<FLOAT> AS l,
            y.m IS UNKNOWN AS m, CHAR_LENGTH(y.s) AS k, y.d AS d,y.b IS TRUE AS b';
        SELECT count(*) AS n,count(*) FILTER (WHERE b) AS hits,
            bool_and((f AND g AND x AND z AND l AND m AND k=3 AND
                (gql.unpack_numeric_scalar(d)).exact::text='7.250') IS TRUE) AS ok INTO STRICT r
            FROM gql.request(q) t(f bool,g bool,x bool,z bool,l bool,m bool,k integer,d gql.property_scalar,b bool);
        ASSERT r.n=item.cnt AND r.hits=1 AND r.ok,q;
        q := 'MATCH (n:Numbers) RETURN '||item.qual||
            '{x:n.f} AS y,{x:n.f}.x AS a,[n.f] AS z'||item.grp||
            ' NEXT RETURN y AS rec,y.x AS f,a AS num,z AS arr';
        SELECT * INTO STRICT r FROM gql.request(q) t(rec jsonb,f jsonb,num jsonb,arr jsonb);
        ASSERT r.rec='{"x":1}' AND r.f='1' AND r.num='1' AND r.arr='[1]',q;
    END LOOP;
END $grouped_frames$;
ROLLBACK TO dup_tags;
RELEASE dup_tags;
ROLLBACK;

-- §20.21 SR 2 and GR 3/5. A property frame can hold either a raw
-- property needing its first numeric selection or an already resolved
-- arithmetic result. MIN and MAX preserve that distinction (§20.9).
DO $signed_extrema$
DECLARE
    prefix constant text := 'MATCH (n:Numbers) RETURN ';
    input record;
    agg text;
    op text;
    term text;
    q text;
    state text;
    details text;
    actual numeric;
    frame gql.property_scalar;
    replay text := 'CASE '||repeat('WHEN FALSE THEN 0 ',520)||'WHEN TRUE THEN ';
BEGIN
    FOR input IN SELECT * FROM (VALUES
        ('n.x',-2147483648::numeric,0,true),
        ('+n.x',-2147483648,0,true),
        ('n.x+0',-2147483648,0,false),
        ('n.y',-9223372036854775808,0,true),
        ('n.y*1',-9223372036854775808,0,false),
        ('-n.w',-9223372036854775808,3,false),
        ('n.d*4',29,3,false),
        ('n.i/n.i',1,1000,false),
        ('NULLIF(n.x+0,n.z)',-2147483648,0,false),
        ('CASE WHEN n.b THEN n.x+0 ELSE NULL END',-2147483648,0,false),
        ('CASE WHEN n.b THEN n.x+0 ELSE n.i END',-2147483648,0,true)
    ) t(src,x,places,narrow) LOOP
        FOREACH agg IN ARRAY ARRAY['MIN','MAX'] LOOP
            FOREACH op IN ARRAY ARRAY['+','-'] LOOP
                term := op||agg||'('||input.src||')';
                state := CASE WHEN op='-' AND input.narrow THEN '22003' END;
                FOREACH q IN ARRAY ARRAY[
                    term||' AS v',
                    term||' AS v ORDER BY v',
                    op||agg||'('||replay||input.src||' END) AS v',
                    -- Optional GQ20. Check the same domain after renaming.
                    input.src||' AS t NEXT RETURN '||op||agg||'(t) AS v',
                    agg||'('||input.src||') AS t NEXT RETURN t AS u NEXT RETURN '||op||'u AS v'
                ] LOOP
                    q := prefix||q;
                    IF position(' NEXT ' IN q)=0 THEN
                        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],term;
                    END IF;
                    BEGIN
                        SELECT v INTO STRICT frame FROM gql.request(q) t(v gql.property_scalar);
                        actual := (gql.unpack_numeric_scalar(frame)).exact;
                        ASSERT state IS NULL AND scale(actual)=input.places AND
                            actual=CASE WHEN op='-' THEN -input.x ELSE input.x END, right(q,120);
                    EXCEPTION WHEN SQLSTATE '22003' THEN
                        GET STACKED DIAGNOSTICS details = PG_EXCEPTION_DETAIL;
                        ASSERT state='22003' AND details='Status: error: data exception - numeric value out of range',
                            right(q,120);
                    END;
                    ROLLBACK;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
END $signed_extrema$;

-- §20.21 SR 1–3, §§4.15.4 and 14.2 (optional GQ03). A numeric property result
-- cannot acquire Boolean or string alternatives from the SQL carrier.
-- Exercise both branch orders and the ordinal permutation by name.
DO $arithmetic_sets$
DECLARE
    item record;
    left_arm text;
    right_arm text;
    q text;
    src text;
    got numeric;
    f float8;
    value gql.property_scalar;
    leg int;
    details text;
    prefix constant text := 'MATCH (n:Numbers) RETURN ';
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('n.x+0','n.x*1',-2147483648::numeric,0),
        ('n.y-0','n.y+0',-9223372036854775808::numeric,0),
        ('-n.w','MIN(-n.w)',-9223372036854775808::numeric,3),
        ('n.d*4','MAX(n.d*4)',29,3),
        ('n.i/n.i','NULLIF(n.i/n.i,n.z)',1,1000),
        ('CASE WHEN n.b THEN n.x+0 END','CASE n.i WHEN 7 THEN n.x*1 END',-2147483648,0)
    ) t(a,b,x,places) LOOP
        FOR leg IN 1..2 LOOP
            left_arm := prefix||CASE leg WHEN 1 THEN item.a ELSE item.b END||' AS t';
            right_arm := prefix||CASE leg WHEN 1 THEN item.b ELSE item.a END||' AS t';
            q := left_arm||' UNION '||right_arm;
            ASSERT (SELECT array_agg(feature_id)=ARRAY['GQ03'] FROM gql.flag(q)),q;
            SELECT t INTO STRICT value FROM gql.request(q) z(t gql.property_scalar);
            got := (gql.unpack_numeric_scalar(value)).exact;
            ASSERT got=item.x AND scale(got)=item.places,q;
            -- Optional GQ20 after a GQ03 UNION. A third operand
            -- must preserve the combined domain, even after a rename.
            q := q||' UNION '||left_arm||' NEXT RETURN t AS u NEXT RETURN -MIN(u) AS v';
            SELECT (gql.unpack_numeric_scalar(v)).exact INTO STRICT got
                FROM gql.request(q) z(v gql.property_scalar);
            ASSERT got=-item.x AND scale(got)=item.places,q;
        END LOOP;
    END LOOP;

    FOREACH src IN ARRAY ARRAY['NULL','1','1e0','-0e0','1/1'] LOOP
        FOR leg IN 1..2 LOOP
            left_arm := prefix||'n.x+0 AS t,1 AS k';
            right_arm := 'RETURN 2 AS k,'||src||' AS t';
            IF leg=1 THEN
                q := left_arm||' UNION '||right_arm;
                SELECT t INTO STRICT value FROM gql.request(q) z(t gql.property_scalar,k jsonb)
                    WHERE k='2'::jsonb;
            ELSE
                q := right_arm||' UNION '||left_arm;
                SELECT t INTO STRICT value FROM gql.request(q) z(k jsonb,t gql.property_scalar)
                    WHERE k='2'::jsonb;
            END IF;
            ASSERT (SELECT array_agg(feature_id)=ARRAY['GQ03'] FROM gql.flag(q)),q;
            IF src='NULL' THEN
                ASSERT value IS NULL,q;
            ELSIF src IN ('1e0','-0e0') THEN
                f := (gql.unpack_numeric_scalar(value)).approximate;
                ASSERT encode(float8send(f),'hex')=CASE src WHEN '1e0' THEN '3ff0000000000000'
                    ELSE '8000000000000000' END,q;
            ELSE
                got := (gql.unpack_numeric_scalar(value)).exact;
                ASSERT got=1 AND scale(got)=CASE src WHEN '1/1' THEN 1000 ELSE 0 END,q;
            END IF;
        END LOOP;
    END LOOP;
    -- An actual raw input still needs candidate selection. The
    -- arithmetic arms on either side must not override that decision.
    q := prefix||'MIN(n.x) AS t UNION '||prefix||'MAX(n.x) AS t';
    SELECT (gql.unpack_numeric_scalar(t)).exact INTO STRICT got FROM gql.request(q) z(t gql.property_scalar);
    ASSERT got=-2147483648 AND scale(got)=3;
    FOREACH q IN ARRAY ARRAY[
        q||' NEXT RETURN -t AS v',
        prefix||'n.x+0 AS t UNION '||prefix||'n.x AS t UNION '||prefix||'n.x*1 AS t NEXT RETURN -t AS v'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) z(v gql.property_scalar);
            RAISE EXCEPTION 'missed narrow endpoint in %',q;
        EXCEPTION WHEN SQLSTATE '22003' THEN
            GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
            ASSERT details='Status: error: data exception - numeric value out of range',q;
        END;
        ROLLBACK;
    END LOOP;
    -- Numeric columns still reject a statically incomparable branch.
    BEGIN
        PERFORM FROM gql.request(prefix||'n.d*4 AS t UNION RETURN TRUE AS t') z(t gql.property_scalar);
        RAISE EXCEPTION 'combined an arithmetic result with a Boolean';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM='GQL composite query branches must have matching names and comparable column types';
    END;
END $arithmetic_sets$;

-- §20.21 SR 1–3 in the minimum profile. Check the selected carrier,
-- value and scale both directly and inside an extremum. The other
-- CASE arm is typed, but its divisor must never be evaluated.
DO $conditional_arithmetic_domains$
DECLARE
    item record;
    op text;
    primary_expr text;
    full_expr text;
    q text;
    frame gql.property_scalar;
    exact_value numeric;
    float_value float8;
    input_value numeric;
    places int;
    expected numeric;
    desired_scale int;
    fmt text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('n.d*4',29,3,false),('n.i/n.i',1,1000,false),
        ('n.f*n.i',7,0,true),('n.i+n.f',8,0,true)
    ) t(src,x,s,approx) LOOP
        FOREACH op IN ARRAY ARRAY['+','-','*','/'] LOOP
            primary_expr := '(CASE WHEN n.b THEN '||item.src||' ELSE n.i/n.z END)';
            full_expr := primary_expr||op||'n.d';
            input_value := item.x;
            places := item.s;
            expected := CASE op WHEN '+' THEN input_value+7.25 WHEN '-' THEN input_value-7.25
                WHEN '*' THEN input_value*7.25 ELSE input_value/7.25 END;
            desired_scale := CASE op WHEN '*' THEN places+3 WHEN '/' THEN 1000 ELSE greatest(places,3) END;
            FOREACH fmt IN ARRAY ARRAY['%s','+MIN(%s)','MAX(%s)',
                'CASE '||repeat('WHEN FALSE THEN 0 ',520)||'WHEN n.b THEN %s END'] LOOP
                q := 'MATCH (n:Numbers) RETURN '||format(fmt,full_expr)||' AS v';
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],right(q,110);
                SELECT v INTO STRICT frame FROM gql.request(q) t(v gql.property_scalar);
                SELECT (gql.unpack_numeric_scalar(frame)).exact,(gql.unpack_numeric_scalar(frame)).approximate
                    INTO exact_value,float_value;
                IF item.approx THEN
                    ASSERT float_value=CASE op WHEN '/' THEN input_value::float8/7.25::float8
                        ELSE expected::float8 END,right(q,110);
                ELSE
                    ASSERT scale(exact_value)=desired_scale,right(q,110);
                    IF op='/' THEN
                        -- The decimal quotient is within half a unit at scale 1000.
                        ASSERT abs(exact_value*7.25-input_value)<=3.625e-1000::numeric,right(q,110);
                    ELSE
                        ASSERT exact_value=expected,right(q,110);
                    END IF;
                END IF;
            END LOOP;
        END LOOP;
    END LOOP;
END $conditional_arithmetic_domains$;

-- Integral products keep their value across the carrier scale boundary.
DO $shared_scale$
DECLARE
    prefix constant text := 'RETURN CASE '||repeat(
        'WHEN NOT EXISTS { MATCH (n:Numbers) WHERE n.i/n.i=1 RETURN n } THEN 0 ',520);
    item text := '(CASE WHEN n.b THEN n.i/n.i ELSE n.i/n.z END)';
    q text;
    got numeric;
    count_terms int;
BEGIN
    FOREACH count_terms IN ARRAY ARRAY[16,17] LOOP
        q := prefix||'WHEN EXISTS { MATCH (n:Numbers) WHERE '||
            item||repeat('*'||item,count_terms-1)||'=1 RETURN n } THEN 1 ELSE 0 END AS v';
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position)=
            pg_temp.numeric_match_flags(q,521),count_terms;
        SELECT v INTO STRICT got FROM gql.request(q) z(v numeric);
        ASSERT got=1,count_terms;
    END LOOP;
END $shared_scale$;

-- §20.21 GR 1. Compare ordered projections with the first and last
-- predicate of a shared EXISTS plan. The last NULL term shields its
-- left prefix. A separately evaluated primary can still fail.
DO $null_predicates$
DECLARE
    valid constant text := 'WHEN NOT EXISTS { MATCH (n:Numbers) WHERE (n.i+n.m) IS NULL RETURN n } THEN FALSE ';
    expr text;
    pred text;
    q text;
    got boolean;
    err text;
    details text;
    item record;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('n.i + n.m',NULL),('n.m - n.d',NULL),('n.f * n.m',NULL),('n.m / n.z',NULL),
        ('n.m * n.s',NULL),('n.b * n.m',NULL),('n.i / n.z * n.m',NULL),
        ('-n.x * n.m',NULL),('n.i / n.z + n.m',NULL),('n.hi * n.hi + n.m',NULL),
        ('n.m + n.i / n.z','22012'),('n.m * (n.i / n.z)','22012'),
        ('n.m + n.hi * n.hi','22003'),('n.m * (-n.x)','22003')
    ) t(src,state) LOOP
        expr := '('||item.src||') IS NULL';
        pred := 'EXISTS { MATCH (n:Numbers) WHERE '||expr||' RETURN n }';
        FOREACH q IN ARRAY ARRAY[
            'MATCH (n:Numbers) RETURN DISTINCT '||expr||' AS v ORDER BY v',
            'RETURN '||pred||' AS v',
            'RETURN CASE '||repeat(valid,520)||'WHEN '||pred||' THEN TRUE ELSE FALSE END AS v'
        ] LOOP
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position)=
                pg_temp.numeric_match_flags(q,CASE WHEN starts_with(q,'RETURN CASE ') THEN 521 ELSE 1 END),right(q,130);
            BEGIN
                SELECT v INTO STRICT got FROM gql.request(q) t(v boolean);
                ASSERT item.state IS NULL AND got,right(q,130);
            EXCEPTION WHEN SQLSTATE '22003' OR SQLSTATE '22012' THEN
                GET STACKED DIAGNOSTICS err=RETURNED_SQLSTATE,details=PG_EXCEPTION_DETAIL;
                ASSERT item.state=err AND details='Status: error: data exception - '||
                    CASE err WHEN '22012' THEN 'division by zero' ELSE 'numeric value out of range' END,
                    right(q,130);
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
END $null_predicates$;

-- Unary plus must also preserve a binary64 primary without a
-- decimal round trip. Compare signs on both zero and a subnormal.
DO $float_extrema_signs$
DECLARE
    item record;
    fmt text;
    q text;
    actual float8;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('-(n.z*n.f)','8000000000000000','0000000000000000'),
        ('n.lo','0000000000000001','8000000000000001'),
        ('-n.lo','8000000000000001','0000000000000001')
    ) t(src,pos,neg) LOOP
        FOREACH fmt IN ARRAY ARRAY[
            '+MIN(%s) AS v','-MAX(%s) AS v',
            '+MIN(%s) AS v ORDER BY v','-MAX(%s) AS v ORDER BY v',
            '+MIN(t) AS v','-MAX(t) AS v'
        ] LOOP
            q := 'MATCH (n:Numbers) RETURN '||CASE WHEN position('(t)' IN fmt)>0
                THEN item.src||' AS t NEXT RETURN '||fmt ELSE format(fmt,item.src) END;
            SELECT (gql.unpack_numeric_scalar(v)).approximate INTO STRICT actual
                FROM gql.request(q) t(v gql.property_scalar);
            ASSERT encode(float8send(actual),'hex')=
                CASE WHEN left(fmt,1)='+' THEN item.pos ELSE item.neg END,q;
        END LOOP;
    END LOOP;
END $float_extrema_signs$;

-- The last predicate has a different sign or operand. Sharing the
-- earlier predicate must not narrow the computed result back to INT.
DO $shared_signs$
DECLARE
    valid constant text := 'WHEN NOT EXISTS { MATCH (n:Numbers) WHERE +n.x=-2147483648 RETURN n } THEN 0 ';
    expr text;
    q text;
    details text;
    got numeric;
BEGIN
    FOREACH expr IN ARRAY ARRAY['-(n.x+0)=2147483648','-(n.y*1)=9223372036854775808',
        '-(-n.w)=9223372036854775808','-(CASE WHEN n.b THEN n.x+0 END)=2147483648',
        '-n.x=0','-(+n.y)=0','-n.lo<0','+n.f=1'] LOOP
        q := 'RETURN CASE '||repeat(valid,520)||'WHEN EXISTS { MATCH (n:Numbers) WHERE '||
            expr||' RETURN n } THEN 1 ELSE 0 END AS v';
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position)=
            pg_temp.numeric_match_flags(q,521),expr;
        BEGIN
            SELECT v INTO STRICT got FROM gql.request(q) t(v numeric);
            ASSERT right(expr,2)<>'=0' AND got=1,expr;
        EXCEPTION WHEN SQLSTATE '22003' THEN
            GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
            ASSERT right(expr,2)='=0' AND details='Status: error: data exception - numeric value out of range',expr;
        END;
        ROLLBACK;
    END LOOP;
END $shared_signs$;

-- §20.21 SR 3 with optional constructed values. Neither a NULL
-- factor nor a skipped arm may hide a statically impossible use.
DO $choice_primary_types$
DECLARE
    src text;
    fmt text;
    q text;
    details text;
BEGIN
    FOREACH src IN ARRAY ARRAY[
        'CASE WHEN n.b THEN [1] ELSE TRUE END',
        'CASE n.i WHEN 7 THEN [1] ELSE ''text'' END',
        'CASE WHEN n.b THEN RECORD {x:1} ELSE TRUE END',
        'COALESCE([1],TRUE)'
    ] LOOP
        FOREACH fmt IN ARRAY ARRAY[
            '+(%s) IS NULL', 'n.m * (%s) IS NULL',
            'CASE WHEN n.b THEN TRUE ELSE +(%s) IS NULL END',
            'CASE '||repeat('WHEN FALSE THEN TRUE ',520)||'WHEN n.b THEN TRUE ELSE +(%s) IS NULL END'
        ] LOOP
            q := 'MATCH (n:Numbers) RETURN '||format(fmt,src)||' AS v';
            BEGIN
                PERFORM FROM gql.request(q) t(v boolean);
                RAISE EXCEPTION 'accepted nonnumeric result arms in %',right(q,120);
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                ASSERT SQLERRM='GQL arithmetic requires numeric operands'
                    AND details='Status: error: syntax error or access rule violation',src||' '||SQLERRM;
            END;
        END LOOP;
    END LOOP;
    -- An open alternative can supply a number. Test reached, skipped
    -- and NULL-protected nonnumeric values as well as a valid selection.
    q := 'MATCH (n:Numbers) RETURN (CASE WHEN n.b THEN n.i ELSE n.b END)+1=8 AS a,
        (n.m*(CASE WHEN n.b THEN n.b ELSE n.i END)) IS NULL AS b,
        CASE WHEN n.b THEN TRUE ELSE (+(CASE WHEN n.b THEN n.b ELSE n.i END)) IS NULL END AS c';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
    ASSERT (SELECT a AND b AND c FROM gql.request(q) t(a boolean,b boolean,c boolean));
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Numbers) RETURN
            (+(CASE WHEN n.b THEN n.b ELSE n.i END)) IS NULL AS v') t(v boolean);
        RAISE EXCEPTION 'accepted a selected Boolean';
    EXCEPTION WHEN SQLSTATE '22G03' THEN
        GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
        ASSERT details='Status: error: data exception - invalid value type';
    END;
    ROLLBACK;
END $choice_primary_types$;

-- NULL, [] and [NULL] must survive as three distinct keys. Each
-- value occurs twice, so checking both cardinality and values matters.
DO $slot_groups$
DECLARE
    src constant text := '{a:CASE WHEN n.i=1 THEN [n.m] WHEN n.i=2 THEN [] END,
                            b:CASE WHEN n.i>0 THEN [1] ELSE [] END}';
    prefix text;
    suffix text;
    q text;
BEGIN
    FOR j IN 1..2 LOOP
        PERFORM gql.request('INSERT (:SlotGroups {i:1}),(:SlotGroups {i:2}),(:SlotGroups {i:3})');
    END LOOP;
    COMMIT;
    FOREACH prefix IN ARRAY ARRAY[
        'RETURN '||src||' AS r NEXT ',
        'LET r TYPED RECORD {a LIST<INT8>,b LIST<INT8>} = '||src||' ',
        'RETURN '||src||' AS z NEXT LET r TYPED RECORD {a LIST<INT8>,b LIST<INT8>} = z '
    ] LOOP
        FOREACH suffix IN ARRAY ARRAY[
            'RETURN DISTINCT r AS x NEXT RETURN x.a AS v',
            'RETURN r AS x GROUP BY r NEXT RETURN x.a AS v',
            'RETURN r.a AS v NEXT RETURN DISTINCT v',
            'RETURN r.a AS v NEXT RETURN v GROUP BY v'
        ] LOOP
            q := 'MATCH (n:SlotGroups) '||prefix||suffix;
            ASSERT (SELECT count(*)=3 AND count(*) FILTER (WHERE v IS NULL)=1
                    AND count(*) FILTER (WHERE v='[]'::jsonb)=1
                    AND count(*) FILTER (WHERE v='[null]'::jsonb)=1
                    FROM gql.request(q) t(v jsonb)),q;
        END LOOP;
    END LOOP;
    -- The first length differs, but the two later alternatives have
    -- the same length and incomparable element domains.
    FOREACH suffix IN ARRAY ARRAY[
        'RETURN DISTINCT r NEXT RETURN r AS x',
        'RETURN r AS x ORDER BY x NEXT RETURN x',
        'RETURN r.a AS a NEXT RETURN DISTINCT a NEXT RETURN a AS x'
    ] LOOP
        prefix := 'MATCH (n:SlotGroups) RETURN CASE WHEN n.i=1 THEN {a:[1,2]}
                   WHEN n.i=2 THEN {a:[{v:n.i}]} ELSE {a:[[n.i]]} END AS r NEXT ';
        BEGIN
            PERFORM FROM gql.request(prefix||suffix) t(x jsonb);
            RAISE EXCEPTION 'missed equal-length comparison for %',suffix;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
        q := replace(prefix,'a:[[n.i]]','a:[[n.i],[n.i],[n.i]]')||suffix;
        ASSERT (SELECT count(*)=CASE WHEN suffix LIKE '%ORDER BY%' THEN 6 ELSE 3 END
                FROM gql.request(q) t(x jsonb)),q;
    END LOOP;
END $slot_groups$;
DELETE FROM type_resolution.nodes WHERE 'Numbers'=ANY(labels) OR 'SlotGroups'=ANY(labels);
DROP FUNCTION pg_temp.choice_input_flags(text,integer);
DROP FUNCTION pg_temp.check_site_type_relationships();
DROP FUNCTION pg_temp.null_site(text,text,boolean);

-- Separate GV45 coverage. A directly selected field also retains the
-- type of its value expression (§20.19 SR 5).
DO $arithmetic_fields$
DECLARE
    r record;
BEGIN
    SELECT * INTO STRICT r FROM gql.request(
        'MATCH (n:X) RETURN {x:n.d*4}.x*2 AS a,-{x:n.i-2147483655}.x AS b,
             {x:n.i/n.i}.x+1 AS c')
        t(a gql.property_scalar,b gql.property_scalar,c gql.property_scalar);
    ASSERT (gql.unpack_numeric_scalar(r.a)).exact::text='58.000'
        AND (gql.unpack_numeric_scalar(r.b)).exact=2147483648
        AND scale((gql.unpack_numeric_scalar(r.c)).exact)=1000;
END $arithmetic_fields$;

-- §20.21 SR 3. The SQL carrier can mask a known non-numeric type.
-- Its use must be rejected even before an empty MATCH, NULL or CASE
-- can skip the operation. A dynamic property is different.
DO $primary_types$
DECLARE
    primary_expr text;
    q text;
    detail text;
BEGIN
    -- Required forms use neither a constructor nor a NEXT boundary.
    FOREACH primary_expr IN ARRAY ARRAY[
        'FALSE','UNKNOWN','NULLIF(TRUE,TRUE)','CASE WHEN n.i=7 THEN TRUE END',
        'COALESCE(NULL,FALSE)','''text''','n','EXISTS { RETURN 1 AS x }'
    ] LOOP
        q := 'MATCH (n:X) RETURN CASE WHEN n.i=7 THEN 1 ELSE ('||primary_expr||')*1 END AS v';
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
        BEGIN
            PERFORM FROM gql.request(q) t(v numeric);
            RAISE EXCEPTION 'accepted a non-numeric primary in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail='Status: error: syntax error or access rule violation',q;
        END;
    END LOOP;
    -- Known constructor types and fields use a generic SQL carrier.
    FOREACH primary_expr IN ARRAY ARRAY[
        '[1]','RECORD {x:1}','TABLE {RETURN 1 AS x}',
        'RECORD {x:FALSE}.x','RECORD {x:[1]}.x',
        'CASE WHEN TRUE THEN [1] ELSE [2] END'
    ] LOOP
        FOREACH q IN ARRAY ARRAY[
            'RETURN +('||primary_expr||') IS NULL AS v',
            'RETURN NULL * ('||primary_expr||') IS NULL AS v',
            'MATCH (n:Absent) RETURN (1 - ('||primary_expr||')) IS NULL AS v',
            'RETURN CASE WHEN TRUE THEN TRUE ELSE (1 / ('||primary_expr||')) IS NULL END AS v',
            'RETURN '||primary_expr||' AS x NEXT RETURN CASE WHEN FALSE THEN (-x + 1) IS NULL ELSE TRUE END AS v'
        ] LOOP
            BEGIN
                PERFORM FROM gql.request(q) t(v boolean);
                RAISE EXCEPTION 'accepted a non-numeric primary in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT SQLERRM='GQL arithmetic requires numeric operands'
                    AND detail='Status: error: syntax error or access rule violation',q||' '||SQLERRM;
            END;
        END LOOP;
    END LOOP;
    ASSERT (SELECT v FROM gql.request(
        'MATCH (n:X) RETURN CASE WHEN TRUE THEN RECORD {x:1}.x+1=2 ELSE n.b+1=2 END AS v')
        t(v boolean));
    q := 'MATCH (n:X) RETURN CASE WHEN n.i=7 THEN TRUE ELSE n.b+1=2 END AS v';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
    ASSERT (SELECT v FROM gql.request(q) t(v boolean));
    BEGIN
        PERFORM FROM gql.request('MATCH (n:X) RETURN CASE WHEN n.i=8 THEN TRUE ELSE n.b+1=2 END AS v')
            t(v boolean);
        RAISE EXCEPTION 'accepted a Boolean value from an open property';
    EXCEPTION WHEN SQLSTATE '22G03' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail='Status: error: data exception - invalid value type';
    END;
    ROLLBACK;
END $primary_types$;

-- §20.21 SR 1–2 and GR 1,3–6. Compare an ordinary term with a chain
-- longer than the scalar tree budget. Exercise each chain directly and
-- in a conditional, using exact frames whose trailing zeros matter.
DO $arithmetic_replay$
DECLARE
    args gql.parameter[] := ARRAY[
        ROW('s',gql.pack_exact_scalar(1.000))::gql.parameter,
        ROW('tenth',gql.pack_exact_scalar(0.1))::gql.parameter,
        ROW('tiny',gql.pack_exact_scalar(('0.'||repeat('0',16382)||'1')::numeric))::gql.parameter,
        ROW('i',gql.pack_property_scalar(1))::gql.parameter,
        ROW('m',gql.pack_property_scalar((-2147483648)::integer))::gql.parameter,
        ROW('z',gql.pack_property_scalar(0))::gql.parameter,
        ROW('d',gql.pack_property_scalar(1::float8))::gql.parameter,
        ROW('o',gql.pack_property_scalar(1e308::float8))::gql.parameter,
        ROW('n',NULL)::gql.parameter];
    n integer;
    template text;
    item record;
    q text;
    err text;
    detail text;
    x numeric;
BEGIN
    FOREACH template IN ARRAY ARRAY['RETURN %s AS v','RETURN CASE WHEN TRUE THEN %s ELSE 2 END AS v'] LOOP
        -- A term has scale 16384. Only a trailing zero in the final
        -- coefficient lets the exact sum fit at the SQL scale limit.
        FOREACH n IN ARRAY ARRAY[1,9,10,11,599,600,601] LOOP
            FOREACH q IN ARRAY ARRAY['+','-'] LOOP
                BEGIN
                    SELECT v INTO STRICT x FROM gql.request(
                        format(template,'1'||repeat(q||'$tiny*$tenth',n)),args) AS t(v numeric);
                    ASSERT n%10=0 AND scale(x)=16383 AND
                        x=1+CASE q WHEN '+' THEN 1 ELSE -1 END*(n/10)*1e-16383::numeric,
                        format('%s %s %s',template,q,n);
                EXCEPTION WHEN numeric_value_out_of_range THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT n%10<>0 AND SQLERRM='GQL exact arithmetic exceeds the supported result precision'
                        AND detail='Status: error: data exception - numeric value out of range',
                        format('%s %s %s',template,q,n);
                END;
                ROLLBACK;
            END LOOP;
        END LOOP;
        FOREACH n IN ARRAY ARRAY[1,600] LOOP
            FOR item IN SELECT * FROM (VALUES
                ('+$s',1+n,3),('-$s',1-n,3),('*$s',1,3*n),('/$s',1,1000),
                ('+$i/$s',1+n,1000),('+$m*-1',1+n::bigint*2147483648,0)
            ) AS t(step,expected,digits) LOOP
                q := format(template,'1'||repeat(item.step,n));
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),left(q,80);
                SELECT v INTO STRICT x FROM gql.request(q,args) AS t(v numeric);
                ASSERT x=item.expected AND scale(x)=item.digits,left(q,80);
            END LOOP;
            q := format(template,'1'||repeat('+$d',n));
            ASSERT (SELECT v=1+n FROM gql.request(q,args) AS t(v float8)),left(q,80);
            FOREACH q IN ARRAY ARRAY['/$z*$n','+$i/$z+$n','+ -$m+$n'] LOOP
                ASSERT (SELECT v IS NULL FROM gql.request(format(template,'1'||repeat(q,n)),args)
                    AS t(v numeric)),q;
            END LOOP;
            ASSERT (SELECT v IS NULL FROM gql.request(format(template,'1'||repeat('*$o*$n',n)),args)
                AS t(v float8));
            FOR item IN SELECT * FROM (VALUES
                ('+$tiny/$i','22003',false),
                ('+$i/$z','22012',false),('+$n+$i/$z','22012',false),('/$z','22012',false),
                ('+ -$m','22003',false),('+$n+ -$m','22003',false),('*$d/$z','22012',true),
                ('*$o*$o','22003',true),('/$o/$o','22003',true)
            ) AS t(step,expected,approx) LOOP
                q := format(template,'1'||repeat(item.step,n));
                BEGIN
                    IF item.approx THEN
                        PERFORM FROM gql.request(q,args) AS t(v float8);
                    ELSE
                        PERFORM FROM gql.request(q,args) AS t(v numeric);
                    END IF;
                    RAISE EXCEPTION 'missing error in %',left(q,80);
                EXCEPTION WHEN division_by_zero OR numeric_value_out_of_range THEN
                    GET STACKED DIAGNOSTICS err = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
                    ASSERT err=item.expected AND detail='Status: error: data exception - '||
                        CASE err WHEN '22012' THEN 'division by zero' ELSE 'numeric value out of range' END,
                        left(q,80);
                END;
                ROLLBACK;
            END LOOP;
        END LOOP;
    END LOOP;
END $arithmetic_replay$;

-- §20.21 GR 4. Repeat all operator and operand combinations across
-- 528 probes. Multiplying by eight keeps every oracle an exact integer.
DO $shared_arithmetic$
DECLARE
    args gql.parameter[] := ARRAY[
        ROW('two',gql.pack_property_scalar(2::float8))::gql.parameter,
        ROW('zero',gql.pack_property_scalar(0::float8))::gql.parameter];
    q text;
    reply numeric;
    detail text;
BEGIN
    WITH ops AS (
        SELECT k, (ARRAY['+','-','*','/'])[1+k%4] AS op,
            (ARRAY['i','d','f'])[1+(k/4)%3] AS prop, (ARRAY[7,7.25,1])[1+(k/4)%3] AS a,
            (ARRAY['2','$two'])[1+(k/12)%2] AS b FROM generate_series(0,527) k
    )
    SELECT 'RETURN CASE '||string_agg(format(
        'WHEN NOT EXISTS { MATCH (a:X) WHERE (a.%s %s %s)*8=%s RETURN a } THEN %s ',
        prop,op,b,(8*CASE op WHEN '+' THEN a+2 WHEN '-' THEN a-2 WHEN '*' THEN a*2 ELSE a/2 END)::int,
        k+1),'' ORDER BY k)||'ELSE 0 END AS answer' INTO q FROM ops;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position)=
        pg_temp.numeric_match_flags(q,528),left(q,100);
    SELECT answer INTO STRICT reply FROM gql.request(q,args) t(answer numeric);
    ASSERT reply=0,format('wrong operation at occurrence %s',reply);
    -- Only the last occurrence fails. No earlier result may replace it.
    q := replace(q,'(a.f / $two)*8=4 RETURN a } THEN 528 ','(a.f / $zero)*8=0 RETURN a } THEN 528 ');
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position)=
        pg_temp.numeric_match_flags(q,528),right(q,100);
    BEGIN
        PERFORM FROM gql.request(q,args) t(answer numeric);
        RAISE EXCEPTION 'missed a shared zero divisor';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail='Status: error: data exception - division by zero';
    END;
    ROLLBACK;
    -- Stop at the first mismatch and leave the last divisor unreached.
    q := replace(q,'(a.i + 2)*8=72 RETURN a } THEN 1 ','(a.i + 2)*8=0 RETURN a } THEN 1 ');
    ASSERT (SELECT answer=1 FROM gql.request(q,args) t(answer numeric));
END $shared_arithmetic$;

-- §20.21 GR 6. Check exponent overflow and underflow. Also compare
-- the implementation's stricter magnitude checks just past each
-- endpoint when rounding alone could conceal the excursion.
DO $shared_float_bounds$
DECLARE
    args gql.parameter[] := ARRAY[
        ROW('hi',gql.pack_property_scalar('1.7976931348623157e308'::float8))::gql.parameter,
        ROW('lo',gql.pack_property_scalar('5e-324'::float8))::gql.parameter,
        ROW('six',gql.pack_exact_scalar(6.5::numeric))::gql.parameter,
        ROW('five',gql.pack_exact_scalar(5.75::numeric))::gql.parameter,
        ROW('gtone',gql.pack_exact_scalar(1.00000000000000001::numeric))::gql.parameter,
        ROW('ltone',gql.pack_exact_scalar(0.99999999999999999::numeric))::gql.parameter,
        ROW('tiny',gql.pack_exact_scalar(1e-325::numeric))::gql.parameter];
    valid constant text := 'WHEN NOT EXISTS { MATCH (a:X) WHERE a.f*$lo=$lo RETURN a } THEN 1 ';
    stop constant text := 'WHEN NOT EXISTS { MATCH (a:X) WHERE a.f*$lo=0 RETURN a } THEN 2 ';
    prefix text;
    tail text;
    q text;
    detail text;
    reply numeric;
    op text;
BEGIN
    FOREACH op IN ARRAY ARRAY[
        '$hi + $hi', '-$hi - $hi', '$hi * a.i', 'a.i / $lo', '-$lo / a.i',
        '9.190499168125522e307 * 1.9560342718892494e0',
        '$hi + a.f', '-$hi - a.f', '$lo * (a.f - 0.25e0)', '-$lo / (a.f + 0.5e0)',
        'a.d + $hi', 'a.d - -$hi', '(a.d - $six) * $lo', '-$lo / (a.d - $five)',
        '$lo - $tiny', '-$lo + $tiny', '$hi * $gtone', '$hi / $ltone'
    ] LOOP
        tail := 'WHEN NOT EXISTS { MATCH (a:X) WHERE ('||op||')=0 RETURN a } THEN 3 ELSE 0 END AS v';
        FOREACH prefix IN ARRAY ARRAY['RETURN CASE ','RETURN CASE '||repeat(valid,520)] LOOP
            q := prefix||tail;
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position)=
                pg_temp.numeric_match_flags(q,CASE WHEN prefix='RETURN CASE ' THEN 1 ELSE 521 END),op;
            BEGIN
                PERFORM FROM gql.request(q,args) t(v numeric);
                RAISE EXCEPTION 'missing exponent error in % at length %',op,length(q);
            EXCEPTION WHEN SQLSTATE '22003' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT detail='Status: error: data exception - numeric value out of range',op;
            END;
            ROLLBACK;
            SELECT v INTO STRICT reply FROM gql.request(prefix||stop||tail,args) t(v numeric);
            ASSERT reply=2,op;
        END LOOP;
    END LOOP;
END $shared_float_bounds$;

-- §20.21 GR 5. Verify exact range failures and neighbouring successes
-- when projection keys are reused or sorted and compared to a plain projection.
DO $projected_exact_bounds$
DECLARE
    args gql.parameter[] := ARRAY[
        ROW('x',gql.pack_exact_scalar((repeat('9',131072)||'.'||repeat('9',16383))::numeric))::gql.parameter,
        ROW('y',gql.pack_exact_scalar(1e-16383::numeric))::gql.parameter,
        ROW('m',gql.pack_property_scalar((-2147483648)::int))::gql.parameter];
    fmt text;
    expr text;
    q text;
    detail text;
    reply boolean;
BEGIN
    FOREACH fmt IN ARRAY ARRAY[
        'MATCH (a:X) RETURN DISTINCT %s AS v ORDER BY v',
        'MATCH (a:X) RETURN %s AS v',
        'MATCH (a:X) RETURN %s AS v ORDER BY v DESC'
    ] LOOP
        FOREACH expr IN ARRAY ARRAY['$x + a.i','-$x - a.i','$x * a.i',
            '$x / (a.i - 6)', 'a.i / $x', '$y / a.i','-$m'] LOOP
            q := format(fmt,'('||expr||')=0');
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
            BEGIN
                PERFORM FROM gql.request(q,args) t(v boolean);
                RAISE EXCEPTION 'missing exact error in %',q;
            EXCEPTION WHEN SQLSTATE '22003' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT detail='Status: error: data exception - numeric value out of range',q;
            END;
            ROLLBACK;
        END LOOP;
        -- a.d is 7.25. Its product with y needs scale 16385, but
        -- only the comparison is projected. Check both significant digits.
        FOREACH expr IN ARRAY ARRAY['($y * a.d)<>0','(a.d * $y)*4=$y*29'] LOOP
            q := format(fmt,expr);
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
            SELECT v INTO STRICT reply FROM gql.request(q,args) t(v boolean);
            ASSERT reply,q;
        END LOOP;
        FOREACH expr IN ARRAY ARRAY['$x - a.i < $x','-$x + a.i > -$x','$x * (a.i - 6) = $x',
            '$y * a.i > 0','$x / $x = 1','0 / $x = 0','+$m = $m'] LOOP
            q := format(fmt,expr);
            SELECT v INTO STRICT reply FROM gql.request(q,args) t(v boolean);
            ASSERT reply,q;
        END LOOP;
    END LOOP;
END $projected_exact_bounds$;

-- §20.21. The left-recursive sum consumes each preceding result.
-- A literal seed does not make a product of parameters a constant.
-- In binary64 the first +1 rounds back to 2^53. After -2 the rest
-- are exact. Combining the suffix into a single delta is off by one.
DO $captured_range$
DECLARE
    args gql.parameter[] := ARRAY[
        ROW('hi',gql.pack_property_scalar('1.7976931348623157e308'::float8))::gql.parameter,
        ROW('wide',gql.pack_property_scalar(9007199254740992::float8))::gql.parameter,
        ROW('x',gql.pack_exact_scalar(repeat('9',131072)::numeric))::gql.parameter,
        ROW('one',gql.pack_property_scalar(1))::gql.parameter];
    seed text;
    suffix text;
    q text;
    k int;
    detail text;
    got float8;
    factor text;
BEGIN
    FOREACH k IN ARRAY ARRAY[1,520] LOOP
        seed := 'RETURN 1'||repeat('*$one',k);
        suffix := repeat('+1-2',k);
        q := seed||'*$wide'||suffix||' AS v';
        SELECT v INTO STRICT got FROM gql.request(q,args) t(v float8);
        ASSERT got=9007199254740992::float8-(k+1),format('width %s got %s',k,got);
        -- For FLOAT this checks the request's stricter pre-rounding
        -- magnitude bound. For exact, the first addition exceeds precision.
        FOREACH factor IN ARRAY ARRAY['*$hi','*$x'] LOOP
            q := seed||factor||repeat('+1-1',k)||' AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),k;
            BEGIN
                IF factor='*$hi' THEN
                    PERFORM FROM gql.request(q,args) t(v float8);
                ELSE
                    PERFORM FROM gql.request(q,args) t(v numeric);
                END IF;
                RAISE EXCEPTION 'missed range error for % at width %',factor,k;
            EXCEPTION WHEN SQLSTATE '22003' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT detail='Status: error: data exception - numeric value out of range',k;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
END $captured_range$;

-- §20.21. Exercise both signs at the representable decimal limits,
-- including a carry that overflows only when rounded to quotient scale.
DO $numeric_operators$
DECLARE
    q text;
    detail text;
    r record;
    largest numeric := (repeat('9',131072)||'.'||repeat('9',16383))::numeric;
    tiny numeric := ('0.'||repeat('0',16382)||'1')::numeric;
    args gql.parameter[] := ARRAY[
        ROW('x',gql.pack_exact_scalar(largest))::gql.parameter,
        ROW('y',gql.pack_exact_scalar(tiny))::gql.parameter];
BEGIN
    PERFORM set_config('pg_gql.allow_double_minus_comments','off',true);
    SELECT * INTO STRICT r FROM gql.request('RETURN
        8-3-1 AS a,12/3/2 AS b,1--2*3 AS c,1- -2 AS d,1-/*sep*/-2 AS e,
        +1.20+2.001 AS f,-1.20-2.001 AS g,1.20*-2.001 AS h,
        1e0*2+3 AS j,1+2*3e0 AS k,(1/0)+NULL AS m,1/0*NULL AS n')
        AS t(a numeric,b numeric,c numeric,d numeric,e numeric,f numeric,g numeric,h numeric,
             j float8,k float8,m numeric,n numeric);
    ASSERT r.a=4 AND r.b=2 AND scale(r.b)=1000 AND r.c=7 AND r.d=3 AND r.e=3;
    ASSERT r.f=3.201 AND r.g=-3.201 AND r.h=-2.40120
        AND scale(r.f)=3 AND scale(r.g)=3 AND scale(r.h)=5;
    ASSERT r.j=5 AND r.k=7 AND r.m IS NULL AND r.n IS NULL;
    FOREACH q IN ARRAY ARRAY['1--2','1--(2)','--2','++2','-TRUE','1/''x'''] LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN '||q||' AS v') AS t(v numeric);
            RAISE EXCEPTION 'accepted invalid numeric expression %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    SELECT * INTO STRICT r FROM gql.request('RETURN
        +$x AS a,-$x AS b,$x-$x AS c,$y*1 AS d,$x/$x AS e,
        $x*0e0 AS f,0e0/$y AS g',args)
        AS t(a numeric,b numeric,c numeric,d numeric,e numeric,f float8,g float8);
    ASSERT r.a=largest AND r.b=-largest AND scale(r.a)=16383 AND scale(r.b)=16383;
    ASSERT r.c=0 AND scale(r.c)=16383 AND r.d=tiny AND scale(r.d)=16383;
    ASSERT r.e=1 AND scale(r.e)=1000 AND r.f=0 AND r.g=0;
    ASSERT (SELECT a=largest AND scale(a)=16383 AND b=0 AND scale(b)=16383
            FROM gql.request('RETURN $x*1.0 AS a, $y*0.0 AS b',args) AS t(a numeric,b numeric));
    FOREACH q IN ARRAY ARRAY['$x+1','-$x-1','$x*2','$y*0.1','$x/1','1/$x','-$y/1',
                             '1e0-$x','-$x+0e0','$y-0e0','0e0-$y','1e0/$x','$x*1e-300'] LOOP
        BEGIN
            IF position('e' IN q)>0 THEN
                PERFORM FROM gql.request('RETURN '||q||' AS v',args) AS t(v float8);
            ELSE
                PERFORM FROM gql.request('RETURN '||q||' AS v',args) AS t(v numeric);
            END IF;
            RAISE EXCEPTION 'range error missing for %',q;
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail='Status: error: data exception - numeric value out of range',q;
            ASSERT length(SQLERRM)<256,q;
        END;
        ROLLBACK;
        PERFORM set_config('pg_gql.allow_double_minus_comments','off',true);
    END LOOP;
    FOREACH q IN ARRAY ARRAY['$x/0','$x/-0e0','1e0/0','1e0/0e0'] LOOP
        BEGIN
            IF position('e' IN q)>0 THEN
                PERFORM FROM gql.request('RETURN '||q||' AS v',args) AS t(v float8);
            ELSE
                PERFORM FROM gql.request('RETURN '||q||' AS v',args) AS t(v numeric);
            END IF;
            RAISE EXCEPTION 'division by zero accepted for %',q;
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail='Status: error: data exception - division by zero',q;
        END;
        ROLLBACK;
        PERFORM set_config('pg_gql.allow_double_minus_comments','off',true);
    END LOOP;
END $numeric_operators$;

-- Operand conversion must not round away the low bit before cancellation
-- or overflow/underflow an intermediate that is not a declared result.
DO $mixed_operators$
DECLARE
    r record;
    expected bytea := gql.property_scalar_send(gql.pack_property_scalar(13510798882111490::float8));
BEGIN
    WITH n AS (INSERT INTO type_resolution._ids(kind) VALUES ('n') RETURNING id)
    INSERT INTO type_resolution.nodes(id,labels,properties)
    SELECT id, ARRAY['Z'],gql.pack_property_map(ARRAY['wide','tiny','huge','f','negz'],ARRAY[
        gql.pack_exact_scalar(9007199254740993),gql.pack_exact_scalar('1e-600'::numeric),
        gql.pack_exact_scalar('1e600'::numeric),gql.pack_property_scalar(1.5::float8),
        gql.pack_property_scalar('-0'::float8)]) FROM n;
    SELECT * INTO STRICT r FROM gql.request('MATCH (n:Z) RETURN
        n.wide-9007199254740992e0 AS a,9007199254740992e0-n.wide AS b,
        n.tiny*1e300 AS c,n.huge/1e300 AS d,n.wide*n.f AS e,n.f*n.wide AS f,
        +n.negz AS g,-n.negz AS h,n.m/0 AS j,1e0/n.m AS k')
        AS t(a float8,b float8,c float8,d float8,e gql.property_scalar,f gql.property_scalar,
             g gql.property_scalar,h gql.property_scalar,j gql.property_scalar,k float8);
    ASSERT r.a=1 AND r.b=-1 AND r.c=1e-300::float8 AND r.d=9.999999999999999e299::float8;
    ASSERT gql.property_scalar_send(r.e)=expected AND gql.property_scalar_send(r.f)=expected;
    ASSERT gql.property_scalar_send(r.g)=gql.property_scalar_send(gql.pack_property_scalar('-0'::float8));
    ASSERT gql.property_scalar_send(r.h)=gql.property_scalar_send(gql.pack_property_scalar('0'::float8));
    ASSERT r.j IS NULL AND r.k IS NULL;
END $mixed_operators$;

-- §20.9. Keep three rows so duplicate elimination changes the divisor
-- and a third term can restore a sum whose partial sum is out of range.
SELECT gql.request('INSERT (:Measure {i:1,d:1.20,k:127}),(:Measure {i:2,d:1.25,k:128}),(:Measure {i:3})');

-- Optional GA05. A numeric CAST with explicit limits stays in the
-- expression tree instead of folding into the property reference.
DO $bound_casts$
DECLARE
    q text;
    detail text;
BEGIN
    ASSERT (SELECT s = 2.45 AND scale(s) = 3 AND a = 1.225 AND scale(a) = 22
                AND lo = 1.20 AND hi = 1.25 AND scale(lo) = 3 AND scale(hi) = 3
                AND n = 2 AND missing IS NULL
        FROM gql.request('MATCH (n:Measure) RETURN SUM(CAST(n.d AS DECIMAL(6,3))) AS s,
            AVG(CAST(n.d AS DECIMAL(6,3))) AS a, MIN(CAST(n.d AS DECIMAL(6,3))) AS lo,
            MAX(CAST(n.d AS DECIMAL(6,3))) AS hi, COUNT(CAST(n.d AS DECIMAL(6,3))) AS n,
            SUM(CAST(n.m AS DECIMAL(6,3))) AS missing GROUP BY ()')
        t(s numeric,a numeric,lo numeric,hi numeric,n bigint,missing numeric));
    ASSERT (SELECT a = 2 AND scale(a) = 22 FROM gql.request(
        'MATCH (n:Measure) RETURN CAST(n.i AS DECIMAL(6,3)) AS v NEXT RETURN AVG(v) AS a GROUP BY ()')
        t(a numeric));
    ASSERT (SELECT s = 6 AND a = 127.5 AND scale(a) = 19 AND wide = 2
        FROM gql.request('MATCH (n:Measure) RETURN SUM(CAST(COALESCE(n.m,n.i) AS INT8)) AS s,
            AVG(CAST(n.k AS UINT8)) AS a, AVG(CAST(n.i AS UINT32)) AS wide GROUP BY ()')
        t(s bigint,a numeric,wide numeric));
    ASSERT (SELECT v = (1.2::float4::float8 + 1.25::float8) / 2
        FROM gql.request('MATCH (n:Measure) RETURN AVG(CAST(n.d AS FLOAT32)) AS v GROUP BY ()') t(v float8));
    FOREACH q IN ARRAY ARRAY[
        'AVG(CAST(n.k AS INT8))', 'AVG(CAST(n.d AS INT8))',
        'AVG(CAST(n.k AS DECIMAL(3,1)))', 'AVG(CAST(n.d AS DECIMAL(3,1)))'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request('MATCH (n:Measure) RETURN '||q||' AS v GROUP BY ()') t(v numeric);
            RAISE EXCEPTION 'accepted a loss of precision in %',q;
        EXCEPTION WHEN SQLSTATE '22003' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - numeric value out of range',q;
        END;
        ROLLBACK;
    END LOOP;
END $bound_casts$;

-- §20.8 GR 4 h) ii). A character value takes the unsigned literal
-- syntax, including an optional exponent sign and radix prefixes.
DO $unsigned_character_cast$
DECLARE
    item record;
    q text;
    detail text;
    rows_to_add constant text := $q$INSERT (:UIntText {s:'0xFF',n:255}), (:UIntText {s:'254.5',n:2.5}),
        (:UIntText {n:1})$q$;
    args gql.parameter[] := ARRAY[
        ROW('p',gql.pack_property_scalar(convert_to('18446744073709551615','UTF8')))::gql.parameter];
BEGIN
    ASSERT (SELECT a=255 AND b=255 AND c=25 AND d=255 AND e IS NULL
        FROM gql.request($q$RETURN CAST(' 0xFF ' AS UINT8) AS a,
            CAST('254.5' AS UINT8) AS b, CAST('2.5E+1' AS UINT8) AS c,
            CAST('0b1111_1111' AS UINT8) AS d, CAST(CAST(NULL AS STRING) AS UINT8) AS e$q$)
        t(a int4,b int4,c int4,d int4,e int4));
    ASSERT (SELECT v=18446744073709551615 FROM gql.request(
        'RETURN CAST($p AS UINT64) AS u NEXT RETURN u AS v',args) t(v numeric));
    ASSERT (SELECT v=255 FROM gql.request($q$SELECT CAST('0o377' AS UINT8) AS v$q$) t(v int4));

    PERFORM gql.request(rows_to_add);
    ASSERT (SELECT array_agg(v ORDER BY v NULLS LAST) IS NOT DISTINCT FROM ARRAY[255,255,NULL]
        FROM gql.request('MATCH (n:UIntText) RETURN CAST(n.s AS UINT8) AS v') t(v int4));
    ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.request(
        'MATCH (n:UIntText) WHERE CAST(n.s AS UINT8)=255 RETURN TRUE AS v') t(v boolean));
    ASSERT (SELECT v=255 FROM gql.request(
        'MATCH (n:UIntText) RETURN AVG(CAST(n.s AS UINT8)) AS v GROUP BY ()') t(v numeric));
    ASSERT (SELECT v=7 FROM gql.request($q$RETURN CAST(
        CASE WHEN TRUE THEN '7' ELSE '-0' END AS UINT8) AS v$q$) t(v int4));

    ROLLBACK;
    FOR item IN SELECT * FROM (VALUES
        ($q$RETURN CAST('+1' AS UINT8) AS v$q$,'22018'),
        ($q$RETURN CAST('-0' AS UINT8) AS v$q$,'22018'),
        ($q$RETURN CAST('0b2' AS UINT8) AS v$q$,'22018'),
        ($q$RETURN CAST('255.5' AS UINT8) AS v$q$,'22003'),
        ('MATCH (n:UIntBad) WHERE CAST(n.s AS UINT8)=0 RETURN TRUE AS v','22018'),
        ('MATCH (n:UIntText) RETURN AVG(CAST(n.n AS UINT8)) AS v GROUP BY ()','22003')
    ) t(query,state) LOOP
        q := item.query;
        IF q LIKE 'MATCH (n:UIntText)%' THEN
            PERFORM gql.request(rows_to_add);
        ELSIF q LIKE 'MATCH (n:UIntBad)%' THEN
            PERFORM gql.request($q$INSERT (:UIntBad {s:'-0'})$q$);
        END IF;
        BEGIN
            IF q LIKE '%AVG(%' THEN
                PERFORM FROM gql.request(q) t(v numeric);
            ELSIF q LIKE '%TRUE AS%' THEN
                PERFORM FROM gql.request(q) t(v boolean);
            ELSE
                PERFORM FROM gql.request(q) t(v int4);
            END IF;
            RAISE EXCEPTION 'unexpected successful CAST: %',q;
        EXCEPTION WHEN SQLSTATE '22018' OR SQLSTATE '22003' THEN
            ASSERT SQLSTATE=item.state,q;
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = CASE item.state
                WHEN '22018' THEN 'Status: error: data exception - invalid character value for cast'
                ELSE 'Status: error: data exception - numeric value out of range' END,q;
        END;
        ROLLBACK;
    END LOOP;
END $unsigned_character_cast$;

-- §20.8 GR 4 g) ii). The NUMERIC carrier still has a signed
-- binary width. Apply it after reading and rounding the character literal.
DO $wide_signed_text_cast$
DECLARE
    item record;
    q text;
    rows_to_add constant text := $q$INSERT (:WideText {s:'-0xFF',n:2.5}),(:WideText {s:'+0xFF',n:-2.5}),(:WideText)$q$;
    args gql.parameter[] := ARRAY[ROW('p',gql.pack_property_scalar(convert_to('-0b1111','UTF8')))::gql.parameter];
    int128_max constant numeric := 170141183460469231731687303715884105727;
    int256_max constant numeric := 57896044618658097711785492504343953926634992332820282019728792003956564819967;
BEGIN
    ASSERT (SELECT a=-255 AND b=255 AND c=-3 AND d=int128_max AND e=-int256_max-1
        FROM gql.request($q$RETURN CAST('-0xFF' AS INT128) AS a, CAST('+0xFF' AS INT256) AS b,
            CAST('-2.5' AS INT256) AS c,
            CAST('170141183460469231731687303715884105727.49' AS INT128) AS d,
            CAST('-57896044618658097711785492504343953926634992332820282019728792003956564819968.49' AS INT256) AS e$q$)
        t(a numeric,b numeric,c numeric,d numeric,e numeric));
    ASSERT (SELECT v=-15 FROM gql.request('RETURN CAST($p AS INT128) AS z NEXT RETURN z AS v',args)
        t(v numeric));
    PERFORM gql.request(rows_to_add);
    ASSERT (SELECT array_agg(v ORDER BY v NULLS LAST) IS NOT DISTINCT FROM ARRAY[-255::numeric,255,NULL]
        FROM gql.request('MATCH (n:WideText) RETURN CAST(n.s AS INT128) AS v') t(v numeric));
    ASSERT (SELECT count(*)=1 AND bool_and(hit) FROM gql.request(
        'MATCH (n:WideText) WHERE CAST(n.s AS INT256)=-255 RETURN TRUE AS hit') t(hit boolean));
    ASSERT (SELECT v=0 FROM gql.request(
        'MATCH (n:WideText) RETURN AVG(CAST(n.s AS INT256)) AS v GROUP BY ()') t(v numeric));
    ROLLBACK;
    FOR item IN SELECT * FROM (VALUES
        ($q$RETURN CAST('--2' AS INT128) AS v$q$,'22018'),
        ($q$RETURN CAST('170141183460469231731687303715884105727.5' AS INT128) AS v$q$,'22003'),
        ($q$RETURN CAST('-57896044618658097711785492504343953926634992332820282019728792003956564819968.5' AS INT256) AS v$q$,'22003'),
        ('MATCH (n:WideText) RETURN AVG(CAST(n.n AS INT256)) AS v GROUP BY ()','22003')
    ) e(stmt,status) LOOP
        IF item.stmt LIKE 'MATCH %' THEN
            PERFORM gql.request(rows_to_add);
        END IF;
        BEGIN
            PERFORM FROM gql.request(item.stmt) t(v numeric);
            RAISE EXCEPTION 'Unexpected valid CAST: %',item.stmt;
        EXCEPTION WHEN SQLSTATE '22018' OR SQLSTATE '22003' THEN
            ASSERT SQLSTATE=item.status,item.stmt;
        END;
        ROLLBACK;
    END LOOP;
END $wide_signed_text_cast$;

-- §20.9 GR 3 and 7. Generate expected endpoint strings independently of
-- numeric division (whose PostgreSQL display scale is much narrower).
DO $exact_reductions$
DECLARE
    hi constant numeric := (repeat('9',131072)||'.'||repeat('9',16383))::numeric;
    third constant numeric := (repeat('3',131072)||'.'||repeat('3',16383))::numeric;
    tiny constant numeric := 1e-16383::numeric;
    args gql.parameter[] := ARRAY[ROW('hi',gql.pack_exact_scalar(hi))::gql.parameter,
                                  ROW('tiny',gql.pack_exact_scalar(tiny))::gql.parameter];
    item record;
    actual numeric;
    detail text;
    expr text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('SUM(CASE WHEN n.i<3 THEN $hi ELSE -$hi END)',hi),
        ('SUM(DISTINCT CASE WHEN n.i<3 THEN $hi ELSE -$hi END)',0),
        ('AVG(CASE WHEN n.i<3 THEN $hi ELSE -$hi END)',third),
        ('AVG(DISTINCT CASE WHEN n.i<3 THEN $hi ELSE -$hi END)',0),
        ('AVG($hi)',hi), ('AVG(-$hi)',-hi),
        ('MIN(CASE WHEN n.i=1 THEN $hi ELSE -$hi END)',-hi),
        ('MAX(CASE WHEN n.i=1 THEN $hi ELSE -$hi END)',hi),
        ('AVG(CASE WHEN n.i<3 THEN $tiny ELSE 0 END)',tiny),
        ('AVG(DISTINCT CASE WHEN n.i=1 THEN $tiny ELSE 0 END)',tiny),
        ('AVG(DISTINCT CASE WHEN n.i=1 THEN -$tiny ELSE 0 END)',-tiny),
        ('AVG(CASE WHEN n.i=1 THEN -$hi ELSE $tiny END)',-third+tiny)
    ) t(src,expected) LOOP
        SELECT v INTO STRICT actual FROM gql.request(
            'MATCH (n:Measure) RETURN '||item.src||' AS v GROUP BY ()',args) t(v numeric);
        ASSERT actual = item.expected AND scale(actual) = 16383,item.src;
    END LOOP;
    FOREACH expr IN ARRAY ARRAY['SUM($hi)','SUM(-$hi)',
        'AVG(CASE WHEN n.i=1 THEN $tiny ELSE 0 END)',
        'AVG(CASE WHEN n.i=1 THEN -$tiny ELSE 0 END)']
    LOOP
        BEGIN
            PERFORM FROM gql.request('MATCH (n:Measure) RETURN '||expr||' AS v GROUP BY ()',args) t(v numeric);
            RAISE EXCEPTION 'missing range check in %',expr;
        EXCEPTION WHEN SQLSTATE '22003' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - numeric value out of range',expr;
        END;
        ROLLBACK;
    END LOOP;
END $exact_reductions$;

DO $binary_reductions$
DECLARE
    args gql.parameter[] := ARRAY[
        ROW('hi',gql.pack_property_scalar('1.7976931348623157e308'::float8))::gql.parameter,
        ROW('tiny',gql.pack_property_scalar('5e-324'::float8))::gql.parameter];
    item record;
    actual float8;
    detail text;
    expr text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('SUM(CASE WHEN n.i<3 THEN $hi ELSE -$hi END)','7fefffffffffffff'),
        ('SUM(CASE n.i WHEN 1 THEN $hi WHEN 2 THEN $tiny ELSE -$hi END)','0000000000000001'),
        ('AVG($hi)','7fefffffffffffff'), ('AVG(-$hi)','ffefffffffffffff'),
        ('MIN(CASE WHEN n.i=1 THEN $hi ELSE -$hi END)','ffefffffffffffff'),
        ('MAX(CASE WHEN n.i=1 THEN $hi ELSE -$hi END)','7fefffffffffffff'),
        ('SUM(DISTINCT CASE WHEN n.i<3 THEN $hi ELSE -$hi END)','0000000000000000'),
        ('AVG(DISTINCT CASE WHEN n.i<3 THEN $hi ELSE -$hi END)','0000000000000000'),
        ('AVG(CASE WHEN n.i<3 THEN $tiny ELSE 0e0 END)','0000000000000001'),
        ('AVG(CASE WHEN n.i<3 THEN -$tiny ELSE 0e0 END)','8000000000000001'),
        ('AVG(DISTINCT CASE WHEN n.i=1 THEN 1e0 ELSE 1.0000000000000002e0 END)','3ff0000000000000'),
        ('AVG(DISTINCT CASE WHEN n.i=1 THEN 1.0000000000000002e0 ELSE 1.0000000000000004e0 END)','3ff0000000000002')
    ) t(src,expected) LOOP
        SELECT v INTO STRICT actual FROM gql.request(
            'MATCH (n:Measure) RETURN '||item.src||' AS v GROUP BY ()',args) t(v float8);
        ASSERT encode(float8send(actual),'hex') = item.expected,item.src;
    END LOOP;
    FOREACH expr IN ARRAY ARRAY['SUM($hi)','SUM(-$hi)',
        'SUM(CASE WHEN n.i=1 THEN $hi ELSE $tiny END)',
        'AVG(DISTINCT CASE WHEN n.i=1 THEN $tiny ELSE 0e0 END)',
        'AVG(DISTINCT CASE WHEN n.i=1 THEN -$tiny ELSE 0e0 END)']
    LOOP
        BEGIN
            PERFORM FROM gql.request('MATCH (n:Measure) RETURN '||expr||' AS v GROUP BY ()',args) t(v float8);
            RAISE EXCEPTION 'missing range check in %',expr;
        EXCEPTION WHEN SQLSTATE '22003' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - numeric value out of range',expr;
        END;
        ROLLBACK;
    END LOOP;
END $binary_reductions$;

-- IV002 uses local element identity order within a single graph.
DO $reference_reductions$
DECLARE
    r record;
    ids bigint[];
BEGIN
    PERFORM gql.request('CREATE GRAPH agg_nodes ANY');
    PERFORM gql.request('SESSION SET GRAPH agg_nodes');
    PERFORM gql.request($q$INSERT (:T {i:1,s:'a',b:TRUE,u:'a\u0000x'}),
        (:T {i:2,s:'b',b:FALSE,u:'a\u0000y'}),(:T {i:3}),(:T {i:4,s:'a',b:TRUE,u:'a\u0000x'})$q$);
    SELECT * INTO STRICT r FROM gql.request('MATCH (n:T) RETURN
        MIN(n.u) AS lo,MAX(n.u) AS hi,COUNT(DISTINCT n.s) AS d,COUNT(DISTINCT n.u) AS u,
        COUNT(DISTINCT n.b) AS b,MIN(n.b) AS f,MAX(n.b) AS t GROUP BY ()')
        t(lo gql.property_scalar,hi gql.property_scalar,d bigint,u bigint,b bigint,
          f gql.property_scalar,t gql.property_scalar);
    ASSERT gql.property_scalar_send(r.lo) = decode('14610078','hex')
        AND gql.property_scalar_send(r.hi) = decode('14610079','hex')
        AND r.d = 2 AND r.u = 2 AND r.b = 2
        AND gql.property_scalar_send(r.f) = decode('1100','hex')
        AND gql.property_scalar_send(r.t) = decode('1101','hex');
    SELECT * INTO STRICT r FROM gql.request('MATCH (n:T) RETURN MIN(n) AS lo,MAX(n) AS hi GROUP BY ()
        NEXT RETURN lo.i=1 AS a,hi.i=4 AS z') t(a boolean,z boolean);
    ASSERT r.a AND r.z;
    SELECT (lo).id::bigint AS a,(hi).id::bigint AS z INTO STRICT r FROM gql.request(
        'MATCH (n:T) RETURN n AS x NEXT RETURN MIN(x) AS lo,MAX(x) AS hi GROUP BY ()')
        t(lo gql.typed_node_value,hi gql.typed_node_value);
    ASSERT r.a = 1 AND r.z = 4;
    SELECT (lo).id::bigint AS a,(hi).id::bigint AS z INTO STRICT r FROM gql.request(
        'MATCH (n:T) RETURN MIN(CASE WHEN n.i>1 THEN n END) AS lo,MAX(COALESCE(n,n)) AS hi GROUP BY ()')
        t(lo gql.typed_node_value,hi gql.typed_node_value);
    ASSERT r.a = 2 AND r.z = 4;
    SELECT array_agg((hi).id::bigint) INTO ids FROM gql.request(
        'MATCH (n:T) RETURN DISTINCT MIN(n) AS lo,MAX(n) AS hi GROUP BY n.b ORDER BY hi DESC')
        t(lo gql.typed_node_value,hi gql.typed_node_value);
    ASSERT ids = ARRAY[4,3,2]::bigint[];
    SELECT * INTO STRICT r FROM gql.request('MATCH (n:Absent)
        RETURN MIN(n) AS lo,MAX(n) AS hi,COUNT(n) AS c GROUP BY ()')
        t(lo gql.typed_node_value,hi gql.typed_node_value,c bigint);
    ASSERT r.lo IS NULL AND r.hi IS NULL AND r.c = 0;
    SELECT * INTO STRICT r FROM gql.request('OPTIONAL MATCH (n:Absent)
        RETURN MIN(n) AS lo,MAX(n) AS hi,COUNT(n) AS c GROUP BY ()')
        t(lo gql.typed_node_value,hi gql.typed_node_value,c bigint);
    ASSERT r.lo IS NULL AND r.hi IS NULL AND r.c = 0;
    PERFORM gql.request('INSERT (:V)-[:Link]->(:V)-[:Link]->(:V)');
    SELECT (lo).id::bigint AS a,(hi).id::bigint AS z INTO STRICT r FROM gql.request(
        'MATCH ()-[e:Link]->() RETURN MIN(e) AS lo,MAX(e) AS hi GROUP BY ()')
        t(lo gql.typed_edge_value,hi gql.typed_edge_value);
    ASSERT r.a = (SELECT min(id::bigint) FROM agg_nodes.edges)
        AND r.z = (SELECT max(id::bigint) FROM agg_nodes.edges);
    -- Equal local IDs in different graphs cannot identify a result image.
    PERFORM gql.request('CREATE GRAPH agg_other ANY');
    PERFORM gql.request('USE agg_other INSERT (:T {i:5})');
    BEGIN
        PERFORM FROM gql.request('USE agg_nodes MATCH (n:T) RETURN n AS v
            UNION ALL USE agg_other MATCH (n:T) RETURN n AS v
            NEXT RETURN MIN(v) AS lo GROUP BY ()') t(lo gql.typed_node_value);
        RAISE EXCEPTION 'aggregate assumed first graph for a composite source';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    PERFORM gql.request('SESSION SET GRAPH type_resolution');
    PERFORM gql.request('DROP GRAPH agg_other');
    PERFORM gql.request('DROP GRAPH agg_nodes');
END $reference_reductions$;

-- Direct COUNT transitions at the int8 boundary and the compressed
-- legacy graph path, which can reach 2^63 without emitting that many rows.
SET statement_timeout = '15s';
BEGIN;
DO $count_limit$
DECLARE
    n bigint;
    detail text;
    spokes text := 'MATCH ' || repeat('(:L)<-[:X]-(a)-[:X]->(:L),',3);
    tail text := ' RETURN COUNT(*) AS n GROUP BY ()';
    full_query text := spokes || '(:L)<-[:X]-(a)-[:X]->(:L)' || tail;
BEGIN
    BEGIN
        PERFORM pg_catalog.int8inc(9223372036854775807);
        RAISE EXCEPTION 'COUNT(*) transition did not check overflow';
    EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
    END;
    BEGIN
        PERFORM pg_catalog.int8inc_any(9223372036854775807,1);
        RAISE EXCEPTION 'COUNT(value) transition did not check overflow';
    EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
    END;
    PERFORM gql.create_graph('count_bound');
    PERFORM gql.request('SESSION SET GRAPH count_bound');
    WITH ids AS (INSERT INTO count_bound._ids(kind) SELECT 'n' FROM generate_series(1,128) RETURNING id)
    INSERT INTO count_bound.nodes(id,labels) SELECT id,ARRAY['L'] FROM ids;
    WITH ids AS (INSERT INTO count_bound._ids(kind) SELECT 'e' FROM generate_series(1,16384) RETURNING id)
    INSERT INTO count_bound.edges(id,source,target,label)
        SELECT id,(1+id::bigint%128)::gql.graphid,'1','X' FROM ids;
    ANALYZE count_bound.edges;
    ANALYZE count_bound.nodes;
    SELECT t.n INTO STRICT n FROM gql.request(spokes || '(a)-[:X]->(:L)' || tail) t(n bigint);
    ASSERT n = 72057594037927936;
    BEGIN
        PERFORM FROM gql.request(full_query) t(n bigint);
        RAISE EXCEPTION 'COUNT(*) returned 2^63';
    EXCEPTION WHEN SQLSTATE '22003' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - numeric value out of range';
    END;
    BEGIN
        PERFORM FROM gql.query('count_bound',full_query) t(n bigint);
        RAISE EXCEPTION 'legacy COUNT(*) returned 2^63';
    EXCEPTION WHEN SQLSTATE '22003' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = '';
    END;
    PERFORM gql.request('SESSION SET GRAPH type_resolution');
    PERFORM gql.drop_graph('count_bound');
END $count_limit$;
ROLLBACK;
RESET statement_timeout;

-- A prefix with 4096^7 witnesses has no suffix. Do not report a range
-- error until a matching final edge actually contributes to COUNT.
-- As for the star test, use the SQL graph layout to exercise the
-- optimized plan without materializing its enormous intermediate bag.
SET statement_timeout = '15s';
BEGIN;
DO $chain_count_limit$
DECLARE
    stem text := 'MATCH ()'||repeat('-[:X]->()',7);
    finish text := ' RETURN COUNT(*) AS n GROUP BY ()';
    detail text;
BEGIN
    PERFORM gql.create_graph('deadends');
    PERFORM gql.request('SESSION SET GRAPH deadends');
    WITH ids AS (INSERT INTO deadends._ids(kind) SELECT 'n' FROM generate_series(1,128) RETURNING id)
    INSERT INTO deadends.nodes(id,labels) SELECT id,ARRAY['L'] FROM ids;
    WITH ids AS (INSERT INTO deadends._ids(kind) SELECT 'e' FROM generate_series(1,8192) RETURNING id)
    INSERT INTO deadends.edges(id,source,target,label)
    SELECT id,(1+id::bigint%2)::gql.graphid,(1+id::bigint%2)::gql.graphid,
           CASE WHEN id::bigint%2=0 THEN 'X' ELSE 'Y' END FROM ids;
    ANALYZE deadends.edges;
    ANALYZE deadends.nodes;
    ASSERT (SELECT n=0 FROM gql.request(stem||'-[:Y]->()'||finish) t(n bigint));
    PERFORM gql.create_edge('deadends','2','2','X');
    ASSERT (SELECT n=4096 FROM gql.request(stem||'-[:Y]->()'||finish) t(n bigint));
    BEGIN
        PERFORM FROM gql.request(stem||'-[:X]->()'||finish) t(n bigint);
        RAISE EXCEPTION 'COUNT should overflow for complete paths';
    EXCEPTION WHEN SQLSTATE '22003' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - numeric value out of range';
    END;
    PERFORM gql.request('SESSION SET GRAPH type_resolution');
    PERFORM gql.drop_graph('deadends');
END $chain_count_limit$;
ROLLBACK;
RESET statement_timeout;

-- A fixed star must publish the last in-range count and then reject one more.
-- Bulk inserts maintain adjacency and need their own budget on CI runners.
BEGIN;
SET LOCAL statement_timeout = '60s';
DO $fixed_count_setup$
BEGIN
    PERFORM gql.create_graph('fixed_count_publication');

    -- One hub contributes 2^k for each k between 0 and 62.
    WITH ids AS (
        INSERT INTO fixed_count_publication._ids(kind)
            SELECT 'n' FROM generate_series(1, 128) RETURNING id
    )
    INSERT INTO fixed_count_publication.nodes(id, labels)
        SELECT id, ARRAY['H', 'L'] FROM ids;

    WITH degrees AS (
        SELECT k + 1 AS hub, s, 1 << LEAST(8, GREATEST(0, k - 8 * s)) AS degree
        FROM generate_series(0, 62) AS h(k)
        CROSS JOIN generate_series(0, 7) AS spoke(s)
        UNION ALL
        SELECT 65 + s, s, 5000 FROM generate_series(0, 7) AS noise(s)
    ), numbered AS (
        SELECT hub, s, row_number() OVER (ORDER BY hub, s, j) AS ordinal
        FROM degrees CROSS JOIN LATERAL generate_series(1, degree) AS e(j)
    ), ids AS (
        INSERT INTO fixed_count_publication._ids(kind)
            SELECT 'e' FROM numbered ORDER BY ordinal RETURNING id
    )
    INSERT INTO fixed_count_publication.edges(id, source, target, label)
        SELECT id, hub::bigint::gql.graphid, '64'::gql.graphid, format('S%s', s)
        FROM ids JOIN numbered ON id::bigint = ordinal + 128;
    ANALYZE fixed_count_publication.nodes;
    ANALYZE fixed_count_publication.edges;
END $fixed_count_setup$;

SET LOCAL statement_timeout = '15s';
DO $fixed_count_publication$
DECLARE
    count_sql text := 'MATCH ' ||
        (SELECT string_agg(format('(a)-[:S%s]->(:L)', s), ', ' ORDER BY s)
         FROM generate_series(0, 7) AS t(s)) || ' RETURN COUNT(*) AS n GROUP BY ()';
    overflow_detail text;
BEGIN
    PERFORM gql.request('SESSION SET GRAPH fixed_count_publication');
    ASSERT (SELECT n = 0 FROM gql.request(replace(count_sql, ':S7', ':Missing')) t(n bigint));
    ASSERT (SELECT n = 9223372036854775807 FROM gql.request(count_sql) t(n bigint)),
        'optimized COUNT failed to publish INT64_MAX';
    ASSERT (SELECT n = 9223372036854775807 FROM gql.query('fixed_count_publication', count_sql, '{}', 1) t(n bigint)),
        'legacy COUNT failed to publish INT64_MAX';

    -- This extra edge adds one match on the smallest hub.
    PERFORM gql.create_edge('fixed_count_publication', '1', '64', 'S0');
    BEGIN
        PERFORM FROM gql.request(count_sql) t(n bigint);
        RAISE EXCEPTION 'COUNT published a value at the overflow boundary';
    EXCEPTION WHEN SQLSTATE '22003' THEN
        GET STACKED DIAGNOSTICS overflow_detail = PG_EXCEPTION_DETAIL;
        ASSERT overflow_detail = 'Status: error: data exception - numeric value out of range';
    END;
    BEGIN
        PERFORM FROM gql.query('fixed_count_publication', count_sql, '{}', 1) t(n bigint);
        RAISE EXCEPTION 'legacy COUNT published a value at the overflow boundary';
    EXCEPTION WHEN SQLSTATE '22003' THEN
        GET STACKED DIAGNOSTICS overflow_detail = PG_EXCEPTION_DETAIL;
        ASSERT overflow_detail = '';
    END;
    BEGIN
        PERFORM FROM gql.query('fixed_count_publication', count_sql, '{}', 0) t(n bigint);
        RAISE EXCEPTION 'COUNT bypassed the entry-point row limit validation';
    EXCEPTION WHEN SQLSTATE '22023' THEN
        NULL;
    END;
    PERFORM gql.request('SESSION SET GRAPH type_resolution');
    PERFORM gql.drop_graph('fixed_count_publication');
END $fixed_count_publication$;
-- A caught procedure failure precludes commit of this fixture.
ROLLBACK;

-- §20.9 minimum RETURN uses one unit table per input row.
DO $reference_units$
DECLARE
    q text := 'MATCH (n:T) RETURN MIN(n)=n AS a, MIN(n)=MAX(n) AS b, MAX(n).i=n.i AS c';
BEGIN
    PERFORM gql.request('CREATE GRAPH agg_units ANY');
    PERFORM gql.request('SESSION SET GRAPH agg_units');
    PERFORM gql.request('INSERT (:T {i:1}),(:T {i:2}),(:T {i:3})');
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
    ASSERT (SELECT count(*) = 3 AND count(*) FILTER (WHERE a AND b AND c) = 3
        FROM gql.request(q) t(a boolean,b boolean,c boolean));
    PERFORM gql.request('SESSION SET GRAPH type_resolution');
    PERFORM gql.request('DROP GRAPH agg_units');
END $reference_units$;

-- §19.13 (G115). Property presence is independent of the stored value.
DO $property_presence$
DECLARE
    q text;
    r record;
BEGIN
    PERFORM gql.request('CREATE GRAPH key_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH key_probe');
    PERFORM gql.request('INSERT (:A {v:NULL,s:FALSE,i:0})-[:E {v:NULL}]->(:B)');
    PERFORM gql.request('INSERT (:LookupOrder {ab:13, aa:NULL, `é`:15, a:11, `aé`:14, aaa:12})');
    ASSERT (SELECT ok FROM gql.request(
        'MATCH (n:LookupOrder) RETURN n NEXT
         RETURN n.a = 11 AND n.aaa = 12 AND n.ab = 13 AND n.`aé` = 14 AND n.`é` = 15
            AND PROPERTY_EXISTS(n,aa) AND n.aa IS NULL
            AND NOT PROPERTY_EXISTS(n,aab) AND n.aab IS NULL AS ok') t(ok boolean)),
        'element transfer preserves strict-prefix property keys, explicit NULL and missing keys';
    ASSERT (SELECT gql._property_map_has_key(properties,'v')
                   AND NOT gql._property_map_has_key(properties,'z')
                   AND gql.get_property_scalar(properties,'v') IS NULL
            FROM key_probe.nodes WHERE labels=ARRAY['A']);
    q := 'MATCH (a:A) RETURN PROPERTY_EXISTS(a,v) AS k,PROPERTY_EXISTS(a,z) AS m';
    ASSERT (SELECT count(*)=2 FROM gql.flag(q) WHERE feature_id='G115');
    ASSERT (SELECT k AND NOT m FROM gql.request(q) t(k boolean,m boolean));
    SELECT * INTO STRICT r FROM gql.request(
        'MATCH (a:A)-[e:E]->(b) RETURN PROPERTY_EXISTS(e,v) AS ev,
          PROPERTY_EXISTS(b,v) AS bv,PROPERTY_EXISTS(a,s) AS s,a.s IS TRUE AS truth,
          PROPERTY_EXISTS(a,i) AS i,a.v IS NULL AS nv,a.z IS NULL AS nz')
        t(ev boolean,bv boolean,s boolean,truth boolean,i boolean,nv boolean,nz boolean);
    ASSERT r.ev AND NOT r.bv AND r.s AND NOT r.truth AND r.i AND r.nv AND r.nz;
    FOREACH q IN ARRAY ARRAY[
        'MATCH (a:A) WHERE PROPERTY_EXISTS(a,v) RETURN TRUE AS ok',
        'MATCH (a:A WHERE PROPERTY_EXISTS(a,v)) RETURN TRUE AS ok',
        'MATCH (a:A) RETURN a NEXT RETURN PROPERTY_EXISTS(a,v) AS ok',
        'MATCH (a:A) RETURN PROPERTY_EXISTS(a,v) AND NOT PROPERTY_EXISTS(a,z) AS ok',
        'MATCH (a:A) RETURN EXISTS { MATCH (b:B) WHERE PROPERTY_EXISTS(a,v) RETURN b } AS ok',
        'MATCH (a:A) RETURN CASE '||repeat('WHEN PROPERTY_EXISTS(a,z) THEN FALSE ',520)||
             'ELSE PROPERTY_EXISTS(a,v) END AS ok',
        'OPTIONAL MATCH (a:Missing) RETURN PROPERTY_EXISTS(a,v) IS UNKNOWN AS ok',
        'OPTIONAL MATCH ()-[e:Missing]->() RETURN PROPERTY_EXISTS(e,v) IS UNKNOWN AS ok',
        'MATCH (a:A) SET a.j = PROPERTY_EXISTS(a,v) RETURN a.j IS TRUE AS ok',
        'MATCH (a:A) REMOVE a.v RETURN NOT PROPERTY_EXISTS(a,v) AS ok',
        'MATCH (a:A) SET a.v=NULL RETURN PROPERTY_EXISTS(a,v) AS ok'
    ] LOOP
        ASSERT (SELECT ok FROM gql.request(q) t(ok boolean)),q;
    END LOOP;
    BEGIN
        PERFORM FROM gql.request('RETURN 1 AS x NEXT RETURN PROPERTY_EXISTS(x,v) AS p') t(p boolean);
        RAISE EXCEPTION 'accepted a scalar as an element';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    PERFORM gql.request('SESSION SET GRAPH type_resolution');
    PERFORM gql.request('DROP GRAPH key_probe');

    -- Older graphs have a JSONB column. A JSON null still has a key.
    PERFORM gql.create_graph('key_json');
    INSERT INTO key_json._ids(id,kind) VALUES ('1','n');
    INSERT INTO key_json.nodes(id,labels,properties)
        VALUES ('1',ARRAY['A'],'{"v":null,"s":false}');
    ASSERT (SELECT v AND NOT z AND s FROM gql.query('key_json',
        'MATCH (a:A) RETURN PROPERTY_EXISTS(a,v) AS v, PROPERTY_EXISTS(a,z) AS z,
         PROPERTY_EXISTS(a,s) AS s') t(v boolean,z boolean,s boolean));
    PERFORM gql.drop_graph('key_json');
END $property_presence$;

-- §§19.11–12. Scan all arguments before deciding the result of a pair.
CREATE FUNCTION pg_temp.element_site(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_null_site' LANGUAGE C STRICT;
DO $element_relations$
DECLARE
    q text;
    t record;
    state text;
    detail text;
BEGIN
    -- Keep the same graph and element identities across the independent
    -- failing requests. The final statements drop both fixtures.
    PERFORM gql.request('CREATE GRAPH relation_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH relation_probe');
    PERFORM gql.request('INSERT (:A)-[:E]->(:B)');
    COMMIT;
    FOREACH q IN ARRAY ARRAY[
        'MATCH (x:A)-[e:E]->(y) RETURN SAME(x,x,x) AND NOT SAME(x,y) AS ok',
        'MATCH (x:A)-[e:E]->(y) RETURN ALL_DIFFERENT(x,y) AND NOT ALL_DIFFERENT(x,y,y) AS ok',
        'MATCH (x:A)-[e:E]->(y) FILTER WHERE ALL_DIFFERENT(x,y) AND SAME(e,e) RETURN TRUE AS ok',
        'MATCH (x:A)-[e:E]->(y) RETURN x,e,y NEXT RETURN SAME(x,x) AND ALL_DIFFERENT(x,y) AS ok',
        'OPTIONAL MATCH (x:Missing) RETURN (x=x) IS UNKNOWN AS ok',
        'OPTIONAL MATCH (x:Missing) RETURN CASE WHEN FALSE THEN SAME(x,x) ELSE TRUE END AS ok'
    ] LOOP
        ASSERT (SELECT ok FROM gql.request(q) t(ok boolean)), q;
    END LOOP;
    FOR t IN SELECT * FROM (VALUES
        ('OPTIONAL MATCH (x:Missing) RETURN SAME(x,x) AS ok','22004'),
        ('OPTIONAL MATCH (x:Missing) FILTER WHERE SAME(x,x) RETURN TRUE AS ok','22004'),
        ('MATCH (x:A) OPTIONAL MATCH (y:Missing) RETURN ALL_DIFFERENT(x,x,y) AS ok','22004'),
        ('MATCH (x:A) OPTIONAL MATCH (y:Missing) FILTER WHERE ALL_DIFFERENT(x,x,y) RETURN TRUE AS ok','22004'),
        ('MATCH (x:A)-[e:E]->(y) OPTIONAL MATCH (z:Missing) RETURN SAME(x,y,z) AS ok','22004'),
        ('MATCH (x:A)-[e:E]->(y) OPTIONAL MATCH (z:Missing) RETURN SAME(x,e,z) AS ok','22004'),
        ('MATCH (x:A)-[e:E]->(y) RETURN SAME(x,e) AS ok','22G04'),
        ('MATCH (x:A)-[e:E]->(y) RETURN ALL_DIFFERENT(x,x,e) AS ok','22G04'),
        ('MATCH (x:A)-[e:E]->(y) FILTER WHERE SAME(x,e) RETURN TRUE AS ok','22G04'),
        ('MATCH (x:A)-[e:E]->(y) RETURN x,e NEXT RETURN ALL_DIFFERENT(x,e) AS ok','22G04')
    ) AS cases(stmt,expected)
    LOOP
        BEGIN
            PERFORM FROM gql.request(t.stmt) res(ok boolean);
            RAISE EXCEPTION 'missing exception in %',t.stmt;
        EXCEPTION WHEN SQLSTATE '22004' OR SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE,detail=PG_EXCEPTION_DETAIL;
            ASSERT state=t.expected AND detail LIKE 'Status: error: data exception%',t.stmt;
        END;
        ROLLBACK;
    END LOOP;
    ASSERT pg_temp.element_site('USE relation_probe MATCH (a:A),(b:B) RETURN ALL_DIFFERENT(a,b,b) AS v',
                                'BOOLEAN DATA',false);
    ASSERT pg_temp.element_site('USE relation_probe MATCH (a:A),(b:B) RETURN NOT SAME(a,b) AS v',
                                'BOOLEAN DATA',false);
    q := 'MATCH (x:A)-[e:E]->(y) RETURN CASE '||
         repeat('WHEN FALSE THEN FALSE ',520)||'ELSE ALL_DIFFERENT(x,y,y) END AS ok';
    ASSERT (SELECT NOT ok FROM gql.request(q) res(ok boolean)),q;
    q := 'MATCH (x:A)-[e:E]->(y) RETURN CASE '||
         repeat('WHEN ALL_DIFFERENT(x,y,y) THEN TRUE ',520)||'ELSE FALSE END AS ok';
    ASSERT (SELECT NOT ok FROM gql.request(q) res(ok boolean)),q;
    q := 'MATCH (x:A)-[e:E]->(y) OPTIONAL MATCH (z:Missing) RETURN CASE '||
         repeat('WHEN FALSE THEN FALSE ',520)||'ELSE SAME(x,y,z) END AS ok';
    BEGIN
        PERFORM FROM gql.request(q) res(ok boolean);
        RAISE EXCEPTION 'wide CASE lost the last null';
    EXCEPTION WHEN SQLSTATE '22004' THEN NULL;
    END;
    ROLLBACK;
    -- A graph-local ID alone does not identify the referent.
    PERFORM gql.request('CREATE GRAPH relation_other ANY');
    PERFORM gql.request('USE relation_other INSERT (:A)-[:E]->(:B)');
    COMMIT;
    q := 'USE relation_probe MATCH (a:A) RETURN a AS x NEXT USE relation_other MATCH (y:A)
          RETURN SAME(x,y) AS k, ALL_DIFFERENT(x,y) AS m';
    ASSERT (SELECT NOT k AND m FROM gql.request(q) res(k boolean,m boolean)),q;
    -- Equal local IDs in both graphs, including edge IDs. Align the
    -- fields by name and distinguish the origin of each result row.
    q := 'USE relation_probe MATCH (a:A)-[e:E]->(b) RETURN a AS x,e,b AS y UNION ALL
          USE relation_other MATCH (a:A)-[e:E]->(b) RETURN e,b AS y,a AS x
          NEXT USE relation_probe MATCH (z:A)-[f:E]->(w)
          RETURN SAME(x,z) AS k, SAME(f,e) AS d, ALL_DIFFERENT(x,y,z) AS m,
                 ALL_DIFFERENT(z,x,x) AS dup, SAME(z,x,z) AS triple';
    ASSERT (SELECT count(*)=2 AND count(*) FILTER (WHERE k AND d AND NOT m AND NOT dup AND triple)=1
          AND count(*) FILTER (WHERE NOT k AND NOT d AND m AND NOT dup AND NOT triple)=1
          FROM gql.request(q) res(k boolean,d boolean,m boolean,dup boolean,triple boolean)),q;
    q := 'USE relation_probe MATCH (a:A) RETURN a AS x UNION ALL
          USE relation_other MATCH (b:A) RETURN b AS x NEXT RETURN x AS t
          NEXT USE relation_probe MATCH (y:A) FILTER WHERE ALL_DIFFERENT(t,y)
          RETURN CASE WHEN SAME(t,y) THEN FALSE ELSE SAME(t,t) END AS ok';
    ASSERT (SELECT count(*)=1 AND count(*) FILTER (WHERE ok)=1 FROM gql.request(q) res(ok boolean)),q;
    q := 'USE relation_probe MATCH (a:A) RETURN a AS x UNION ALL
          USE relation_other OPTIONAL MATCH (b:Missing) RETURN b AS x
          NEXT USE relation_probe MATCH (y:A)-[e:E]->(z) ';
    ASSERT (SELECT count(*)=2 AND count(*) FILTER (WHERE ok)=2
          FROM gql.request(q||'RETURN CASE WHEN FALSE THEN SAME(x,e) ELSE TRUE END AS ok') res(ok boolean)),q;
    BEGIN
        PERFORM FROM gql.request(q||'RETURN ALL_DIFFERENT(y,y,x) AS ok') res(ok boolean);
        RAISE EXCEPTION 'duplicate pair masked NULL';
    EXCEPTION WHEN SQLSTATE '22004' THEN NULL;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request(q||'FILTER WHERE x IS NULL RETURN SAME(y,e,x) AS ok') res(ok boolean);
        RAISE EXCEPTION 'incomparability masked NULL';
    EXCEPTION WHEN SQLSTATE '22004' THEN NULL;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request(q||'FILTER WHERE x IS NOT NULL RETURN ALL_DIFFERENT(x,x,e) AS ok') res(ok boolean);
        RAISE EXCEPTION 'duplicate pair masked incomparable values';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ROLLBACK;
    PERFORM gql.request('DROP GRAPH relation_other');
    PERFORM gql.request('SESSION SET GRAPH type_resolution');
    PERFORM gql.request('DROP GRAPH relation_probe');
END $element_relations$;

-- Separate optional GQ15, GQ20 and GE01 from the minimum unit case.
DO $reference_extrema$
DECLARE
    r record;
    q text := 'MATCH (n:T) RETURN MIN(CURRENT_GRAPH) AS lo GROUP BY ()
        NEXT RETURN lo=CURRENT_GRAPH AS a, lo IS TYPED GRAPH AS b, lo=''agg_refs'' AS c';
BEGIN
    PERFORM gql.request('CREATE GRAPH agg_refs ANY');
    PERFORM gql.request('SESSION SET GRAPH agg_refs');
    PERFORM gql.request('INSERT (:T {i:1})-[:L]->(:T {i:2})-[:L]->(:T {i:3})');
    SELECT * INTO STRICT r FROM gql.request('MATCH (n:T) RETURN MIN(n)=MAX(n) AS a,
        MIN(n)<MAX(n) AS b, MIN(n).i=1 AS c, MIN(CASE WHEN n.i>1 THEN n END)<MAX(n) AS d
        GROUP BY ()') t(a boolean,b boolean,c boolean,d boolean);
    ASSERT NOT r.a AND r.b AND r.c AND r.d;
    SELECT * INTO STRICT r FROM gql.request('MATCH (n:T) RETURN MIN(n) AS lo,MAX(n) AS hi GROUP BY ()
        NEXT RETURN lo=lo AS a,lo<hi AS b,hi<>lo AS c') t(a boolean,b boolean,c boolean);
    ASSERT r.a AND r.b AND r.c;
    SELECT * INTO STRICT r FROM gql.request('MATCH ()-[e:L]->() RETURN MIN(e) AS lo,MAX(e) AS hi GROUP BY ()
        NEXT RETURN lo=hi AS a,lo<hi AS b') t(a boolean,b boolean);
    ASSERT NOT r.a AND r.b;
    SELECT * INTO STRICT r FROM gql.request('MATCH (n:Missing) RETURN MIN(n)=MAX(n) AS a,
        MIN(n) IS NULL AS b GROUP BY ()') t(a boolean,b boolean);
    ASSERT r.a IS NULL AND r.b;
    BEGIN
        PERFORM FROM gql.request('MATCH (n)-[e:L]->() RETURN MIN(n)=MAX(e) AS v GROUP BY ()') t(v boolean);
        RAISE EXCEPTION 'node and edge IDs compared';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    SELECT * INTO STRICT r FROM gql.request(q) t(a boolean,b boolean,c boolean);
    ASSERT r.a AND r.b AND NOT r.c;
    ASSERT (SELECT count(*) = 1 FROM gql.flag(q) WHERE feature_id='GA04');
    ASSERT NOT EXISTS (SELECT FROM gql.flag('MATCH (n:T) RETURN MIN(CURRENT_GRAPH) AS lo GROUP BY ()
        NEXT RETURN lo=CURRENT_GRAPH AS v') WHERE feature_id='GA04');
    SELECT * INTO STRICT r FROM gql.request('MATCH (n:T) RETURN MIN(CURRENT_GRAPH)=CURRENT_GRAPH AS a,
        MAX(CURRENT_GRAPH)=CURRENT_GRAPH AS b GROUP BY ()') t(a boolean,b boolean);
    ASSERT r.a AND r.b;
    SELECT * INTO STRICT r FROM gql.request('MATCH (n:T) RETURN CURRENT_GRAPH AS x
        NEXT RETURN MIN(x) AS lo GROUP BY () NEXT RETURN lo=CURRENT_GRAPH AS v') t(v boolean);
    ASSERT r.v;
    SELECT * INTO STRICT r FROM gql.request('MATCH (n:Missing) RETURN MIN(CURRENT_GRAPH) AS lo GROUP BY ()
        NEXT RETURN lo=CURRENT_GRAPH AS a,lo IS NULL AS b') t(a boolean,b boolean);
    ASSERT r.a IS NULL AND r.b;
    PERFORM gql.request('CREATE GRAPH agg_alt ANY');
    PERFORM gql.request('USE agg_alt INSERT (:T {i:5})');
    SELECT * INTO STRICT r FROM gql.request('MATCH (n:T) RETURN MIN(CURRENT_GRAPH) AS lo GROUP BY ()
        NEXT USE agg_alt RETURN lo=CURRENT_GRAPH AS v') t(v boolean);
    ASSERT NOT r.v;
    -- The two branches reorder their named columns. Follow v through a rename.
    q := 'USE agg_refs MATCH (n:T) RETURN n AS v,1 AS u UNION ALL
        USE agg_refs MATCH (m:T) RETURN 2 AS u,m AS v NEXT RETURN v AS x
        NEXT RETURN MIN(x) AS lo GROUP BY () NEXT RETURN lo.i=1 AS ok';
    SELECT * INTO STRICT r FROM gql.request(q) t(ok boolean);
    ASSERT r.ok;
    BEGIN
        PERFORM FROM gql.request(replace(q,'agg_refs MATCH (m','agg_alt MATCH (m')) t(ok boolean);
        RAISE EXCEPTION 'aliased set operation lost its graph boundary';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    PERFORM gql.request('SESSION SET GRAPH type_resolution');
    PERFORM gql.request('DROP GRAPH agg_alt');
    PERFORM gql.request('DROP GRAPH agg_refs');
END $reference_extrema$;

CREATE FUNCTION pg_temp.aggregate_site(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_aggregate_site' LANGUAGE C STRICT;

-- §20.21 SR 1 b). The declaration includes every factor's scale
-- even when the sum exceeds the material carrier's scale limit.
DO $declared_product_scale$
DECLARE
    product constant text := '(1/1)'||repeat('*(1/1)',16);
    nullable_product constant text := 'NULLIF(1/3,1/3)'||repeat('*(1/3)',16);
    form record;
    q text;
BEGIN
    FOR form IN SELECT * FROM (VALUES
        (nullable_product,NULL::numeric),
        ('MIN('||nullable_product||')',NULL),
        ('SUM('||nullable_product||')',NULL),
        ('NULLIF(('||nullable_product||'),1)',NULL),
        ('COALESCE(('||nullable_product||'),1)',1),
        ('CASE WHEN TRUE THEN 1 ELSE '||product||' END',1)
    ) AS choices(expr,value) LOOP
        q := 'RETURN '||form.expr||' AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
        ASSERT pg_temp.aggregate_site(q,'DECIMAL(148072,17000)',true),q;
        ASSERT (SELECT v IS NOT DISTINCT FROM form.value FROM gql.request(q) AS t(v numeric)),q;
    END LOOP;

    FOREACH q IN ARRAY ARRAY[
        'RETURN (NULL) = ('||nullable_product||') AS v',
        'RETURN ('||nullable_product||') = NULL AS v',
        'RETURN NULL = ('||product||') AS v'
    ] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
        ASSERT (SELECT v IS NULL FROM gql.request(q) AS t(v boolean)),q;
    END LOOP;
END $declared_product_scale$;

CREATE FUNCTION pg_temp.check_product_null_site(text,text,text,integer,gql.parameter[]) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_comparison_null_sites' LANGUAGE C STRICT;

-- The GQL declaration keeps the sum of scales. The SQL carrier can
-- deliver the exact value when the discarded positions contain only zeros.
DO $material_product_scale$
DECLARE
    q constant text := 'RETURN $a * $b AS v';
    boundary constant numeric := 1e-16383;
    form record;
    args gql.parameter[];
    declared text;
    details text;
BEGIN
    FOR form IN SELECT * FROM (VALUES
        (gql.pack_exact_scalar(('1.' || repeat('0',16383))::numeric), 1.0, 16384, 1::numeric, false),
        (gql.pack_exact_scalar(-2 * boundary), 0.5, 16384, -boundary, false),
        (gql.pack_exact_scalar(4 * boundary), 0.25, 16385, boundary, false),
        (gql.pack_exact_scalar(0 * boundary), 0.25, 16385, 0, false),
        (gql.pack_exact_scalar(boundary), 0.5, 16384, NULL, true),
        (gql.pack_exact_scalar(4 * boundary), 0.24, 16385, NULL, true),
        (gql.pack_null_parameter('numeric',16383), 1.0, 16384, NULL, false)
    ) AS cases(left_arg,right_value,result_scale,expected,raises) LOOP
        args := ARRAY[ROW('a',form.left_arg)::gql.parameter,
            ROW('b',gql.pack_exact_scalar(form.right_value))::gql.parameter];
        declared := format('DECIMAL(%s,%s)',131072+form.result_scale,form.result_scale);
        ASSERT pg_temp.check_product_null_site('type_resolution',
            'RETURN NULL = ($a * $b) AS v',declared,1,args),declared;
        IF form.raises THEN
            BEGIN
                PERFORM FROM gql.request(q,args) AS t(v numeric);
                RAISE EXCEPTION 'exact product lost a nonzero fractional digit';
            EXCEPTION WHEN numeric_value_out_of_range THEN
                GET STACKED DIAGNOSTICS details = PG_EXCEPTION_DETAIL;
                ASSERT details='Status: error: data exception - numeric value out of range',details;
            END;
            ROLLBACK;
        ELSE
            ASSERT (SELECT v IS NOT DISTINCT FROM form.expected AND
                    scale(v) IS NOT DISTINCT FROM CASE WHEN form.expected IS NOT NULL THEN 16383 END
                    FROM gql.request(q,args) AS t(v numeric)),declared;
        END IF;
    END LOOP;
END $material_product_scale$;

-- §21.2 SR 67 b, §20.21 SR 2. Compare the declared scale of the
-- actual contextual NULL, independently of the scale of its SQL peer.
DO $published_exact_scale$
DECLARE
    args gql.parameter[];
    e text;
    q text;
    t text;
    v text;
    s integer;
    ds integer;
    nil boolean;
BEGIN
    PERFORM set_config('client_min_messages','error',true);
    FOREACH nil IN ARRAY ARRAY[false,true] LOOP
        FOREACH s IN ARRAY ARRAY[2,16382,16383] LOOP
            args := ARRAY[ROW('a',CASE WHEN nil THEN gql.pack_null_parameter('numeric',s)
                    ELSE gql.pack_exact_scalar(('1.'||repeat('0',s))::numeric) END)::gql.parameter,
                ROW('b',gql.pack_exact_scalar(1.0))::gql.parameter];
            FOREACH e IN ARRAY ARRAY['$a','$a*$b','AVG($a)','AVG($a*$b)','MIN($a*$b)','MAX($a*$b)'] LOOP
                ds := s + CASE WHEN e LIKE '%*%' THEN 1 ELSE 0 END;
                IF e LIKE 'AVG%' THEN ds := greatest(ds,least(16383,ds+19)); END IF;
                t := format('DECIMAL(%s,%s)',131072+ds,ds);
                FOREACH q IN ARRAY ARRAY[
                    'RETURN NULL = '||e||' AS v',
                    'RETURN '||e||' AS a NEXT RETURN NULL = a AS v',
                    'RETURN '||e||' AS a NEXT RETURN +a = (NULL) AS v',
                    'RETURN '||e||' AS a NEXT RETURN a AS b NEXT RETURN (NULL) = -b AS v'
                ] LOOP
                    ASSERT ARRAY(SELECT feature_id::text FROM gql.flag(q)) =
                        array_fill('GQ20'::text,ARRAY[regexp_count(q,' NEXT ')]),q;
                    ASSERT ARRAY(SELECT feature_id::text FROM gql.flag(q,'type_resolution')) =
                        array_fill('GQ20'::text,ARRAY[regexp_count(q,' NEXT ')]),q;
                    ASSERT pg_temp.check_product_null_site('type_resolution',q,t,1,args),q;
                    ASSERT (SELECT x IS NULL FROM gql.request(q,args) t(x boolean)),q;
                END LOOP;
                -- GQ20 and GA05 controls. The physical scale can be
                -- smaller than ds even for AVG. Restore every zero.
                q := 'RETURN '||e||' AS a NEXT RETURN CAST(a AS STRING) AS v';
                SELECT x INTO STRICT v FROM gql.request(q,args) t(x text);
                ASSERT v IS NOT DISTINCT FROM CASE WHEN NOT nil THEN '1.'||repeat('0',ds) END,q;
                IF ds > 16383 AND NOT nil THEN
                    BEGIN
                        PERFORM FROM gql.request(replace(q,'STRING','STRING(16385)'),args) t(x text);
                        RAISE EXCEPTION 'wide exact declaration was shortened in %',q;
                    EXCEPTION WHEN SQLSTATE '22001' THEN NULL;
                    END;
                    ROLLBACK;
                    PERFORM set_config('client_min_messages','error',true);
                END IF;
            END LOOP;
        END LOOP;
    END LOOP;
END $published_exact_scale$;
DROP FUNCTION pg_temp.check_product_null_site(text,text,text,integer,gql.parameter[]);

DO $wide_exact_product$
DECLARE
    factor constant text := '(1/3)';
    product constant text := '('||factor||repeat('*'||factor,16)||')';
    scale_factor constant text := '('||repeat('100000000*',77)||'10)';
    early constant text := '('||scale_factor||'*'||factor||repeat('*'||factor,16)||')';
    late constant text := '('||product||'*'||scale_factor||')';
    coefficient numeric := 1;
    factor_coefficient constant numeric := repeat('3',1000)::numeric;
    digits text;
    expected numeric;
    control_expected numeric;
    q text;
    details text;
    args gql.parameter[] := ARRAY[ROW('m',gql.pack_exact_scalar(2::numeric))::gql.parameter];
BEGIN
    FOR i IN 1..17 LOOP
        coefficient := coefficient * factor_coefficient;
        IF i IN (1,8,9,16) THEN
            q := 'RETURN '||factor||repeat('*'||factor,i-1)||' AS v';
            control_expected := ('0.'||lpad(coefficient::text,1000*i,'0'))::numeric;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
            ASSERT pg_temp.aggregate_site(q,format('DECIMAL(%s,%s)',131072+1000*i,1000*i),true),q;
            ASSERT (SELECT v=control_expected AND scale(v)=1000*i
                    FROM gql.request(q) AS t(v numeric)),q;
        END IF;
    END LOOP;
    digits := coefficient::text;
    ASSERT length(digits)=16992 AND right(digits,20)='85009674333460458773';
    expected := (left(digits,length(digits)-16383)||'.'||right(digits,16383))::numeric;

    FOREACH q IN ARRAY ARRAY[
        'RETURN '||product||' AS v',
        'RETURN '||late||' AS v',
        'RETURN '||early||' AS v'
    ] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
        ASSERT pg_temp.aggregate_site(q,'DECIMAL(148072,17000)',true),q;
    END LOOP;
    q := 'RETURN '||product||' IS NOT NULL AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
        NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
    ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)),q;
    q := 'RETURN (('||factor||repeat('*'||factor,8)||')*('||
        factor||repeat('*'||factor,7)||')) IS NOT NULL AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
        NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
    ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)),q;
    q := 'RETURN '||late||' AS v';
    ASSERT (SELECT v=expected FROM gql.request(q) AS t(v numeric)),q;
    q := 'RETURN ((('||factor||repeat('*'||factor,8)||')*('||
        factor||repeat('*'||factor,7)||'))*'||scale_factor||') AS v';
    ASSERT (SELECT v=expected FROM gql.request(q) AS t(v numeric)),q;
    q := 'RETURN '||early||' AS v';
    ASSERT (SELECT v=expected FROM gql.request(q) AS t(v numeric)),q;
    q := 'RETURN ('||product||'*'||product||') IS NOT NULL AS v';
    ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)),q;
    q := 'RETURN CASE WHEN FALSE THEN '||product||' IS NOT NULL ELSE TRUE END AS v';
    ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)),q;
    q := 'RETURN ('||product||'*NULL) IS NULL AS v';
    ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)),q;
    q := 'RETURN ('||product||'*$m) IS NOT NULL AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
        NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
    ASSERT (SELECT v FROM gql.request(q,args) AS t(v boolean)),q;
    q := 'RETURN ('||product||'*0) AS v';
    ASSERT (SELECT v=0 AND scale(v)=16383 FROM gql.request(q) AS t(v numeric)),q;
    q := 'RETURN ((1/2)'||repeat('*(1/2)',16)||') AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
        NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
    ASSERT pg_temp.aggregate_site(q,'DECIMAL(148072,17000)',true),q;
    ASSERT (SELECT v=0.00000762939453125 AND scale(v)=16383
            FROM gql.request(q) AS t(v numeric)),q;
    BEGIN
        PERFORM FROM gql.request('RETURN ('||product||'*NULL*(1/0)) IS NULL AS v') AS t(v boolean);
        RAISE EXCEPTION 'expected the selected divide-by-zero';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS details = PG_EXCEPTION_DETAIL;
        ASSERT details='Status: error: data exception - division by zero',details;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request('RETURN '||product||' AS v') AS t(v numeric);
        RAISE EXCEPTION 'expected SQL numeric publication to reject the out-of-range value';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS details = PG_EXCEPTION_DETAIL;
        ASSERT details='Status: error: data exception - numeric value out of range',details;
    END;
    ROLLBACK;
END $wide_exact_product$;

DO $wide_exact_primary_guard$
DECLARE
    product constant text := '(1/3)'||repeat('*(1/3)',16);
    q text;
    state text;
    details text;
    item record;
BEGIN
    FOREACH q IN ARRAY ARRAY[
        'RETURN (1/0*'||product||'*NULL) IS NULL AS v',
        'RETURN CASE WHEN TRUE THEN (1/0*'||product||'*NULL) IS NULL ELSE FALSE END AS v',
        'RETURN CASE WHEN FALSE THEN (1/0*'||product||') IS NULL ELSE TRUE END AS v'
    ] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
        ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)),q;
    END LOOP;
    FOR item IN SELECT * FROM (VALUES
        ('RETURN (1/0*'||product||') IS NULL AS v','22012'),
        ('RETURN ((1/0)*'||product||'*NULL) IS NULL AS v','22012'),
        ('RETURN CASE WHEN TRUE THEN TRUE ELSE ('||product||'*TRUE*NULL) IS NULL END AS v','42000')
    ) AS cases(query,expected) LOOP
        q := item.query;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        BEGIN
            PERFORM FROM gql.request(q) AS t(v boolean);
            RAISE EXCEPTION 'expected % in %',item.expected,q;
        EXCEPTION WHEN division_by_zero OR SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE,details=PG_EXCEPTION_DETAIL;
            ASSERT state=item.expected AND details='Status: error: '||CASE state
                WHEN '22012' THEN 'data exception - division by zero'
                ELSE 'syntax error or access rule violation' END,q||' '||details;
        END;
        ROLLBACK;
    END LOOP;
    -- Standalone FILTER is optional GQ08, not a mandatory success witness.
    q := 'FILTER WHERE (1/0*'||product||'*NULL) IS NULL RETURN TRUE AS v';
    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=ARRAY['GQ08'];
    ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)),q;
    q := 'FILTER WHERE FALSE RETURN (1/0*'||product||') IS NULL AS v';
    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=ARRAY['GQ08'];
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) AS t(v boolean)),q;
END $wide_exact_primary_guard$;

DO $wide_exact_comparison$
DECLARE
    factor constant text := '(1/3)';
    product constant text := '('||factor||repeat('*'||factor,16)||')';
    grouped constant text := '(('||factor||repeat('*'||factor,8)||')*('||
        factor||repeat('*'||factor,7)||'))';
    nullable constant text := '(NULLIF(1/3,1/3)'||repeat('*'||factor,16)||')';
    item record;
    q text;
    details text;
    args gql.parameter[];
BEGIN
    FOR item IN SELECT * FROM (VALUES
        (product||'>0',true),
        ('0<'||product,true),
        (product||'='||grouped,true),
        (product||'<>'||grouped,false),
        (product||'<='||grouped,true),
        (product||'>='||grouped,true),
        (product||'<'||grouped,false),
        ('(-1*'||product||')<0',true),
        ('(-2*'||product||')<(-1*'||product||')',true),
        ('('||product||'*0)=0',true),
        (product||'=('||product||'*(1/1))',true),
        (nullable||'>0',NULL),
        (product||'=NULLIF(1/3,1/3)',NULL),
        ('NULLIF(1/3,1/3)='||product,NULL),
        (product||'=(1/0*NULL)',NULL),
        ('CASE WHEN TRUE THEN '||product||'>0 ELSE FALSE END',true),
        ('CASE WHEN FALSE THEN (1/0*'||product||')>0 ELSE TRUE END',true)
    ) AS cases(expression,expected) LOOP
        q := 'RETURN '||item.expression||' AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
        ASSERT (SELECT v IS NOT DISTINCT FROM item.expected FROM gql.request(q) AS t(v boolean)),q;
    END LOOP;
    FOR item IN SELECT * FROM (VALUES
        (gql.pack_exact_scalar(0::numeric),true),
        (gql.pack_null_parameter('numeric',0),NULL)
    ) AS parameters(value,expected) LOOP
        args := ARRAY[ROW('x',item.value)::gql.parameter];
        q := 'RETURN '||product||'>$x AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT (SELECT v IS NOT DISTINCT FROM item.expected FROM gql.request(q,args) AS t(v boolean)),q;
    END LOOP;
    -- Both predicands are evaluated even when one produces NULL.
    BEGIN
        PERFORM FROM gql.request('RETURN '||nullable||'=(1/0) AS v') AS t(v boolean);
        RAISE EXCEPTION 'expected the comparison predicand division-by-zero';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
        ASSERT details='Status: error: data exception - division by zero',details;
    END;
    ROLLBACK;
    -- Standalone FILTER remains an optional GQ08 caller of the same comparison.
    q := 'FILTER WHERE '||product||'>0 RETURN TRUE AS v';
    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=ARRAY['GQ08'];
    ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)),q;
    q := 'FILTER WHERE '||product||'<0 RETURN TRUE AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) AS t(v boolean)),q;
END $wide_exact_comparison$;

DO $wide_exact_addition$
DECLARE
    factor constant text := '(1/3)';
    factors constant text := factor||repeat('*'||factor,16);
    product constant text := '('||factors||')';
    scale_factor constant text := '('||repeat('100000000*',77)||'10)';
    coefficient numeric := 1;
    digits text;
    expected numeric;
    item record;
    q text;
    state text;
    details text;
    args gql.parameter[];
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('('||product||'+0)>0',true),
        ('('||product||'+0)='||product,true),
        ('('||product||'+'||product||')=(2*'||product||')',true),
        ('(0-'||product||')=(-1*'||product||')',true),
        ('(0-'||product||')<0',true),
        ('('||product||'-'||product||')=0',true),
        ('(('||product||'-'||product||')+('||product||'-'||product||'))=0',true),
        ('('||product||'-0)='||product,true),
        ('(('||product||'+'||product||')-'||product||')='||product,true),
        ('(('||product||'+1)-1)='||product,true),
        ('('||product||'+(0-'||product||'))=0',true),
        ('((0-'||product||')-'||product||')=(-2*'||product||')',true),
        ('('||product||'+NULLIF(1/3,1/3))>0',NULL),
        ('(NULLIF(1/3,1/3)+'||product||')>0',NULL),
        ('(1/0*'||factors||'+NULL) IS NULL',true),
        ('((1/0)*'||factors||'+NULL) IS NULL',true),
        ('(0+1/0*'||factors||'*NULL) IS NULL',true),
        ('((1/0)+'||factors||'*NULL) IS NULL',true),
        ('(('||product||'+(1/0))+NULL) IS NULL',true),
        ('CASE WHEN TRUE THEN ('||product||'+0)>0 ELSE FALSE END',true),
        ('CASE WHEN FALSE THEN ('||product||'+(1/0))>0 ELSE TRUE END',true)
    ) AS cases(expression,expected) LOOP
        q := 'RETURN '||item.expression||' AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
        ASSERT (SELECT v IS NOT DISTINCT FROM item.expected FROM gql.request(q) AS t(v boolean)),q;
    END LOOP;
    FOR i IN 1..17 LOOP
        coefficient := coefficient*repeat('3',1000)::numeric;
    END LOOP;
    digits := coefficient::text;
    expected := (left(digits,length(digits)-16383)||'.'||right(digits,16383))::numeric;
    q := 'RETURN (('||product||'+0)*'||scale_factor||') AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
        NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
    ASSERT pg_temp.aggregate_site(q,'DECIMAL(148072,17000)',true),q;
    ASSERT (SELECT v=expected FROM gql.request(q) AS t(v numeric)),q;
    q := 'RETURN ('||product||'-'||product||') AS v';
    ASSERT pg_temp.aggregate_site(q,'DECIMAL(148072,17000)',true),q;
    ASSERT (SELECT v=0 AND scale(v)=16383 FROM gql.request(q) AS t(v numeric)),q;
    FOR item IN SELECT * FROM (VALUES
        (gql.pack_exact_scalar(0::numeric),true),
        (gql.pack_null_parameter('numeric',0),NULL)
    ) AS parameters(value,expected) LOOP
        args := ARRAY[ROW('x',item.value)::gql.parameter];
        q := 'RETURN ('||product||'+$x)>0 AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT (SELECT v IS NOT DISTINCT FROM item.expected FROM gql.request(q,args) AS t(v boolean)),q;
    END LOOP;
    FOR item IN SELECT * FROM (VALUES
        ('RETURN ('||product||'+0) AS v','22003'),
        ('RETURN (0-'||product||') AS v','22003'),
        ('RETURN ('||product||'+(1/0))>0 AS v','22012'),
        ('RETURN ((1/0)+'||product||')>0 AS v','22012'),
        ('RETURN (0+(1/0)*'||factors||'*NULL) IS NULL AS v','22012'),
        ('RETURN ('||product||'+(1/0)*NULL) IS NULL AS v','22012'),
        ('RETURN CASE WHEN TRUE THEN TRUE ELSE ('||product||'+TRUE*NULL)>0 END AS v','42000')
    ) AS cases(query,expected) LOOP
        q := item.query;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        BEGIN
            IF item.expected='22003' THEN
                ASSERT pg_temp.aggregate_site(q,'DECIMAL(148072,17000)',true),q;
                PERFORM FROM gql.request(q) AS t(v numeric);
            ELSE
                PERFORM FROM gql.request(q) AS t(v boolean);
            END IF;
            RAISE EXCEPTION 'expected % in %',item.expected,q;
        EXCEPTION WHEN numeric_value_out_of_range OR division_by_zero OR SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE,details=PG_EXCEPTION_DETAIL;
            ASSERT state=item.expected AND details='Status: error: '||CASE state
                WHEN '22003' THEN 'data exception - numeric value out of range'
                WHEN '22012' THEN 'data exception - division by zero'
                ELSE 'syntax error or access rule violation' END,q||' '||details;
        END;
        ROLLBACK;
    END LOOP;
    -- Standalone FILTER remains optional GQ08, not a mandatory success witness.
    q := 'FILTER WHERE ('||product||'+0)>0 RETURN TRUE AS v';
    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=ARRAY['GQ08'];
    ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)),q;
END $wide_exact_addition$;

DO $wide_exact_sign$
DECLARE
    factor constant text := '(1/3)';
    factors constant text := factor||repeat('*'||factor,16);
    product constant text := '('||factors||')';
    scale_factor constant text := '('||repeat('100000000*',77)||'10)';
    coefficient numeric := 1;
    digits text;
    expected numeric;
    item record;
    q text;
    state text;
    details text;
    args gql.parameter[];
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('-'||product||'<0',true),
        ('+'||product||'='||product,true),
        ('-'||product||'=(0-'||product||')',true),
        ('-(-'||product||')='||product,true),
        ('+(+'||product||')='||product,true),
        ('-('||product||'+0)<0',true),
        ('-(('||product||'+'||product||')-'||product||')=(0-'||product||')',true),
        ('-('||product||'-'||product||')=0',true),
        ('(-'||product||'*-1)='||product,true),
        ('(-('||product||'*NULLIF(1/3,1/3))) IS NULL',true),
        ('(+(NULLIF(1/3,1/3)*'||product||')) IS NULL',true),
        ('(-(1/0*'||factors||'*NULLIF(1/3,1/3))) IS NULL',true),
        ('(-(1/0*'||factors||')+NULL) IS NULL',true),
        ('CASE WHEN TRUE THEN -'||product||'<0 ELSE FALSE END',true),
        ('CASE WHEN FALSE THEN -('||product||'+(1/0))<0 ELSE TRUE END',true)
    ) AS cases(expression,expected) LOOP
        q := 'RETURN '||item.expression||' AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
        ASSERT (SELECT v IS NOT DISTINCT FROM item.expected FROM gql.request(q) AS t(v boolean)),q;
    END LOOP;
    FOR i IN 1..17 LOOP
        coefficient := coefficient*repeat('3',1000)::numeric;
    END LOOP;
    digits := coefficient::text;
    expected := (left(digits,length(digits)-16383)||'.'||right(digits,16383))::numeric;
    FOR item IN SELECT * FROM (VALUES
        ('(-'||product||'*'||scale_factor||')',-expected),
        ('-('||product||'*'||scale_factor||')',-expected),
        ('+('||product||'*'||scale_factor||')',expected),
        ('(-('||product||'+0)*'||scale_factor||')',-expected),
        ('-('||product||'-'||product||')',0::numeric)
    ) AS cases(expression,expected) LOOP
        q := 'RETURN '||item.expression||' AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
        ASSERT pg_temp.aggregate_site(q,'DECIMAL(148072,17000)',true),q;
        ASSERT (SELECT v=item.expected AND scale(v)=16383
            FROM gql.request(q) AS t(v numeric)),q;
    END LOOP;
    FOR item IN SELECT * FROM (VALUES
        (gql.pack_exact_scalar(2::numeric),false),
        (gql.pack_null_parameter('numeric',0),true)
    ) AS parameters(value,is_null) LOOP
        args := ARRAY[ROW('x',item.value)::gql.parameter];
        q := 'RETURN (-('||product||'*$x)) IS NULL AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
        ASSERT (SELECT v=item.is_null FROM gql.request(q,args) AS t(v boolean)),q;
    END LOOP;
    FOR item IN SELECT * FROM (VALUES
        ('RETURN -'||product||' AS v','22003'),
        ('RETURN +'||product||' AS v','22003'),
        ('RETURN -('||product||'+0) AS v','22003'),
        ('RETURN -('||product||'+(1/0))<0 AS v','22012'),
        ('RETURN (-((1/0)*'||factors||'*NULLIF(1/3,1/3))) IS NULL AS v','22012'),
        ('RETURN CASE WHEN FALSE THEN -('||product||'*TRUE)<0 ELSE TRUE END AS v','42000')
    ) AS cases(query,expected) LOOP
        q := item.query;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
        BEGIN
            IF item.expected='22003' THEN
                ASSERT pg_temp.aggregate_site(q,'DECIMAL(148072,17000)',true),q;
                PERFORM FROM gql.request(q) AS t(v numeric);
            ELSE
                PERFORM FROM gql.request(q) AS t(v boolean);
            END IF;
            RAISE EXCEPTION 'expected % in %',item.expected,q;
        EXCEPTION WHEN numeric_value_out_of_range OR division_by_zero OR SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE,details=PG_EXCEPTION_DETAIL;
            ASSERT state=item.expected AND details='Status: error: '||CASE state
                WHEN '22003' THEN 'data exception - numeric value out of range'
                WHEN '22012' THEN 'data exception - division by zero'
                ELSE 'syntax error or access rule violation' END,q||' '||details;
        END;
        ROLLBACK;
    END LOOP;
    -- Narrow-domain CAST controls are optional and retain their original range check.
    FOR item IN SELECT * FROM (VALUES
        ('RETURN (-CAST(-128 AS INT8)*'||product||') IS NOT NULL AS v',ARRAY['GA05','GV02']),
        ('RETURN (-CAST(1 AS UINT64)*'||product||') IS NOT NULL AS v',ARRAY['GA05','GV11'])
    ) AS cases(query,flags) LOOP
        q := item.query;
        ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=item.flags AND
            ARRAY(SELECT feature_id FROM gql.flag(q,'type_resolution'))=item.flags,q;
        BEGIN
            PERFORM FROM gql.request(q) AS t(v boolean);
            RAISE EXCEPTION 'expected the narrow unary domain range error';
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
            ASSERT details='Status: error: data exception - numeric value out of range',details;
        END;
        ROLLBACK;
    END LOOP;
END $wide_exact_sign$;

CREATE FUNCTION pg_temp.wide_choice_type(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_null_site' LANGUAGE C STRICT;
DO $wide_exact_choices$
DECLARE
    product text;
    zero_product text;
    declared text;
    q text;
    item record;
    details text;
    state text;
    coefficient numeric := 1;
    expected16 numeric;
BEGIN
    FOR i IN 1..16 LOOP
        coefficient := coefficient*repeat('3',1000)::numeric;
    END LOOP;
    expected16 := ('0.'||lpad(coefficient::text,16000,'0'))::numeric;
    FOR n IN 16..17 LOOP
        product := '((1/3)'||repeat('*(1/3)',n-1)||')';
        zero_product := '('||product||'-'||product||')';
        declared := format('DECIMAL(%s,%s)',131072+1000*n,1000*n);
        FOR item IN SELECT * FROM (VALUES
            ('CASE WHEN '||product||'='||product||' THEN TRUE ELSE FALSE END',true,false),
            ('(NULLIF('||product||','||product||')) IS NULL',true,false),
            ('NULLIF('||product||','||product||')>0',NULL,true),
            ('NULLIF('||product||','||zero_product||')>0',true,true),
            ('NULLIF(0,'||product||')>0',false,true),
            ('NULLIF('||product||',0)>0',true,true),
            ('NULLIF('||zero_product||','||product||')>0',false,true),
            ('NULLIF(NULLIF('||product||','||product||'),'||product||')>0',NULL,true),
            ('NULLIF('||product||',NULLIF('||product||','||product||'))>0',true,true),
            ('COALESCE('||product||','||product||')>0',true,true),
            ('COALESCE(NULLIF('||product||','||product||'),'||product||')>0',true,true),
            ('COALESCE(NULLIF('||product||','||product||'),NULLIF('||product||','||product||'))>0',NULL,true),
            ('COALESCE('||product||',('||product||'+(1/0)))>0',true,true),
            ('(CASE WHEN TRUE THEN '||product||' ELSE '||product||' END)>0',true,true),
            ('(CASE WHEN TRUE THEN '||product||' ELSE ('||product||'+(1/0)) END)>0',true,true),
            ('(CASE WHEN FALSE THEN ('||product||'+(1/0)) ELSE '||zero_product||' END)=0',true,true)
        ) AS cases(expression,expected,nullable) LOOP
            q := 'RETURN '||item.expression||' AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
            ASSERT pg_temp.wide_choice_type(q,'BOOLEAN DATA',item.nullable),q;
            ASSERT (SELECT v IS NOT DISTINCT FROM item.expected FROM gql.request(q) AS t(v boolean)),q;
        END LOOP;
        FOREACH q IN ARRAY ARRAY[
            'RETURN NULLIF('||product||','||product||') AS v',
            'RETURN CASE WHEN FALSE THEN '||product||' ELSE NULLIF('||product||','||product||') END AS v'
        ] LOOP
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
            ASSERT pg_temp.aggregate_site(q,declared,true),q;
            ASSERT (SELECT v IS NULL FROM gql.request(q) AS t(v numeric)),q;
        END LOOP;
        q := 'RETURN CASE WHEN FALSE THEN ('||product||'+(1/0)) ELSE '||zero_product||' END AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
        ASSERT pg_temp.aggregate_site(q,declared,true),q;
        ASSERT (SELECT v=0 AND scale(v)=least(1000*n,16383) FROM gql.request(q) AS t(v numeric)),q;
        FOREACH q IN ARRAY ARRAY[
            'RETURN NULLIF('||product||','||zero_product||') AS v',
            'RETURN COALESCE('||product||','||product||') AS v',
            'RETURN CASE WHEN TRUE THEN '||product||' ELSE '||product||' END AS v'
        ] LOOP
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
            ASSERT pg_temp.aggregate_site(q,declared,true),q;
            IF n=16 THEN
                ASSERT (SELECT v=expected16 AND scale(v)=16000 FROM gql.request(q) AS t(v numeric)),q;
            ELSE
                BEGIN
                    PERFORM FROM gql.request(q) AS t(v numeric);
                    RAISE EXCEPTION 'expected SQL numeric publication range error';
                EXCEPTION WHEN numeric_value_out_of_range THEN
                    GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                    ASSERT details='Status: error: data exception - numeric value out of range',details;
                END;
                ROLLBACK;
            END IF;
        END LOOP;
        FOR item IN SELECT * FROM (VALUES
            ('(CASE WHEN TRUE THEN ('||product||'+(1/0)) ELSE '||product||' END)>0','22012'),
            ('COALESCE(NULLIF('||product||','||product||'),('||product||'+(1/0)))>0','22012'),
            ('NULLIF(NULLIF('||product||','||product||'),(1/0))>0','22012'),
            ('NULLIF((1/0),'||product||')>0','22012'),
            ('NULLIF('||product||',(1/0))>0','22012'),
            ('(CASE WHEN FALSE THEN ('||product||'*TRUE) ELSE '||zero_product||' END)=0','42000')
        ) AS cases(expression,expected) LOOP
            q := 'RETURN '||item.expression||' AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
            BEGIN
                PERFORM FROM gql.request(q) AS t(v boolean);
                RAISE EXCEPTION 'expected % in %',item.expected,q;
            EXCEPTION WHEN division_by_zero OR SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE,details=PG_EXCEPTION_DETAIL;
                ASSERT state=item.expected AND details='Status: error: '||CASE state
                    WHEN '22012' THEN 'data exception - division by zero'
                    ELSE 'syntax error or access rule violation' END,q||' '||details;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
END $wide_exact_choices$;

DO $wide_exact_choice_primaries$
DECLARE
    product text;
    zero_product text;
    choice text;
    chosen text;
    null_choice text;
    r constant text := '('||repeat('100000000*',77)||'10)';
    declared text;
    coefficient numeric;
    digits text;
    expected numeric;
    q text;
    item record;
    state text;
    details text;
BEGIN
    FOR n IN 16..17 LOOP
        product := '((1/3)'||repeat('*(1/3)',n-1)||')';
        zero_product := '('||product||'-'||product||')';
        choice := 'COALESCE('||product||','||product||')';
        chosen := '(CASE WHEN TRUE THEN '||product||' ELSE '||product||' END)';
        null_choice := 'NULLIF('||product||','||product||')';
        declared := format('DECIMAL(%s,%s)',131072+1000*n,1000*n);
        FOR item IN SELECT * FROM (VALUES
            ('('||choice||'+0)>0',true),
            ('(0+'||choice||')>0',true),
            ('('||chosen||'+0)>0',true),
            ('(NULLIF('||product||','||zero_product||')+0)>0',true),
            ('('||null_choice||'+0)>0',NULL),
            ('(('||choice||')*0)=0',true),
            ('-('||choice||'+0)<0',true),
            ('((CASE WHEN TRUE THEN '||product||' ELSE ('||product||'+(1/0)) END)+0)>0',true),
            ('((CASE WHEN FALSE THEN ('||product||'+(1/0)) ELSE '||zero_product||' END)+0)=0',true),
            ('(1/0*'||choice||'*'||null_choice||') IS NULL',true)
        ) AS cases(expression,expected) LOOP
            q := 'RETURN '||item.expression||' AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
            ASSERT pg_temp.wide_choice_type(q,'BOOLEAN DATA',NOT (item.expression LIKE '%IS NULL')),q;
            ASSERT (SELECT v IS NOT DISTINCT FROM item.expected FROM gql.request(q) AS t(v boolean)),q;
        END LOOP;
        FOR q IN SELECT * FROM unnest(ARRAY[
            'RETURN ('||null_choice||'+0) AS v',
            'RETURN ('||choice||'*0) AS v'
        ]) LOOP
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
            ASSERT pg_temp.aggregate_site(q,declared,true),q;
            IF q LIKE '%NULLIF%' THEN
                ASSERT (SELECT v IS NULL FROM gql.request(q) AS t(v numeric)),q;
            ELSE
                ASSERT (SELECT v=0 AND scale(v)=least(1000*n,16383)
                        FROM gql.request(q) AS t(v numeric)),q;
            END IF;
        END LOOP;
        coefficient := 1;
        FOR i IN 1..n LOOP
            coefficient := coefficient*repeat('3',1000)::numeric;
        END LOOP;
        digits := coefficient::text;
        expected := (left(digits,length(digits)-(n*1000-617))||'.'||
                     right(digits,n*1000-617))::numeric;
        FOR q IN SELECT * FROM unnest(ARRAY[
            'RETURN ('||choice||'*'||r||') AS v',
            'RETURN ('||product||'*'||r||') AS v'
        ]) LOOP
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
            ASSERT pg_temp.aggregate_site(q,declared,true),q;
            ASSERT (SELECT v=expected AND scale(v)=least(1000*n,16383)
                    FROM gql.request(q) AS t(v numeric)),q;
        END LOOP;
        FOR item IN SELECT * FROM (VALUES
            ('((CASE WHEN TRUE THEN ('||product||'+(1/0)) ELSE '||zero_product||' END)+0)=0','22012'),
            ('((1/0)*'||choice||'*'||null_choice||') IS NULL','22012'),
            ('((CASE WHEN FALSE THEN ('||product||'*TRUE) ELSE '||zero_product||' END)+0)=0','42000')
        ) AS cases(expression,expected) LOOP
            q := 'RETURN '||item.expression||' AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
            BEGIN
                PERFORM FROM gql.request(q) AS t(v boolean);
                RAISE EXCEPTION 'expected % in %',item.expected,q;
            EXCEPTION WHEN division_by_zero OR SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE,details=PG_EXCEPTION_DETAIL;
                ASSERT state=item.expected AND details='Status: error: '||CASE state
                    WHEN '22012' THEN 'data exception - division by zero'
                    ELSE 'syntax error or access rule violation' END,q||' '||details;
            END;
            ROLLBACK;
        END LOOP;
        IF n=17 THEN
            q := 'RETURN ('||choice||'+0) AS v';
            ASSERT pg_temp.aggregate_site(q,declared,true),q;
            BEGIN
                PERFORM FROM gql.request(q) AS t(v numeric);
                RAISE EXCEPTION 'expected SQL numeric publication range error';
            EXCEPTION WHEN numeric_value_out_of_range THEN
                GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                ASSERT details='Status: error: data exception - numeric value out of range',details;
            END;
            ROLLBACK;
        END IF;
    END LOOP;
END $wide_exact_choice_primaries$;

DO $wide_exact_choice_division$
DECLARE
    p constant text := '((1/3)'||repeat('*(1/3)',16)||')';
    choice constant text := 'COALESCE('||p||','||p||')';
    zero_choice constant text := 'COALESCE(('||p||'-'||p||'),('||p||'-'||p||'))';
    q text;
    details text;
BEGIN
    FOREACH q IN ARRAY ARRAY[
        'RETURN ('||choice||'/'||p||') AS v',
        'RETURN ('||p||'/'||choice||') AS v'
    ] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
        ASSERT pg_temp.aggregate_site(q,'DECIMAL(132072,1000)',true),q;
        ASSERT (SELECT v=1 AND scale(v)=1000 FROM gql.request(q) AS t(v numeric)),q;
    END LOOP;
    q := 'RETURN (NULLIF('||p||','||p||')/0) AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
        NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
    ASSERT pg_temp.aggregate_site(q,'DECIMAL(132072,1000)',true),q;
    ASSERT (SELECT v IS NULL FROM gql.request(q) AS t(v numeric)),q;
    q := 'RETURN ('||p||'/'||zero_choice||') AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
        NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
    BEGIN
        PERFORM FROM gql.request(q) AS t(v numeric);
        RAISE EXCEPTION 'expected choice zero divisor';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
        ASSERT details='Status: error: data exception - division by zero',details;
    END;
    ROLLBACK;
END $wide_exact_choice_division$;
DROP FUNCTION pg_temp.wide_choice_type(text,text,boolean);

DO $wide_exact_division$
DECLARE
    three constant numeric := repeat('3',1000)::numeric;
    seven constant numeric := replace((round(1::numeric,1000)/7)::text,'0.','')::numeric;
    largest constant text := repeat('9',131072);
    a numeric := 1;
    b numeric := 1;
    p text;
    r text;
    q text;
    expected numeric;
    item record;
    state text;
    details text;
BEGIN
    FOR factors IN 1..17 LOOP
        a := a*three;
        b := b*seven;
        CONTINUE WHEN factors<16;
        p := '((1/3)'||repeat('*(1/3)',factors-1)||')';
        r := '((1/7)'||repeat('*(1/7)',factors-1)||')';
        FOR item IN SELECT * FROM (VALUES
            (p||'/'||p,a,a,0),('0/'||p,0,a,0),
            ('(2*'||p||')/(7*'||r||')',2*a,7*b,0),
            ('(0-2*'||p||')/(7*'||r||')',-2*a,7*b,0),
            ('(2*'||p||')/(0-7*'||r||')',2*a,-7*b,0),
            ('(0-2*'||p||')/(0-7*'||r||')',-2*a,-7*b,0),
            (p||'/('||r||'*(1/7))',a,b*seven,1000),
            ('('||p||'*(1/3))/'||r,a*three,b,-1000)
        ) AS cases(expression,numerator,denominator,exponent) LOOP
            expected := round((item.numerator::text||'e'||item.exponent)::numeric,1000)/item.denominator;
            q := 'RETURN ('||item.expression||') AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
            ASSERT pg_temp.aggregate_site(q,'DECIMAL(132072,1000)',true),q;
            ASSERT (SELECT v=expected AND scale(v)=1000 FROM gql.request(q) AS t(v numeric)),q;
        END LOOP;
        FOR item IN SELECT * FROM (VALUES
            ('('||p||'/'||p||')=1',true),
            ('(0/'||p||')=0',true),
            ('('||p||'/('||p||'-'||p||')*NULL) IS NULL',true),
            ('('||p||'/'||p||'*NULL) IS NULL',true),
            ('(NULL/'||p||') IS NULL',true),
            ('('||p||'/NULL) IS NULL',true),
            ('CASE WHEN FALSE THEN ('||p||'/('||p||'-'||p||')) IS NULL ELSE TRUE END',true)
        ) AS cases(expression,expected) LOOP
            q := 'RETURN '||item.expression||' AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
            ASSERT (SELECT v IS NOT DISTINCT FROM item.expected FROM gql.request(q) AS t(v boolean)),q;
        END LOOP;
        FOR item IN SELECT * FROM (VALUES
            ('('||p||'/('||p||'-'||p||')) IS NULL','22012'),
            ('(0/('||p||'-'||p||')) IS NULL','22012'),
            ('(('||p||'/('||p||'-'||p||'))*NULL) IS NULL','22012'),
            ('(('||p||'/'||p||')+(1/0))>0','22012'),
            ('((1/0)+('||p||'/'||p||'))>0','22012'),
            ('CASE WHEN TRUE THEN TRUE ELSE ('||p||'/TRUE*NULL) IS NULL END','42000')
        ) AS cases(expression,expected) LOOP
            q := 'RETURN '||item.expression||' AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
            BEGIN
                PERFORM FROM gql.request(q) AS t(v boolean);
                RAISE EXCEPTION 'expected % in %',item.expected,q;
            EXCEPTION WHEN division_by_zero OR SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE,details=PG_EXCEPTION_DETAIL;
                ASSERT state=item.expected AND details='Status: error: '||CASE state
                    WHEN '22012' THEN 'data exception - division by zero'
                    ELSE 'syntax error or access rule violation' END,q||' '||details;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
    q := 'RETURN (('||largest||'*'||p||')/'||p||') AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
        NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution'));
    ASSERT (SELECT v=largest::numeric AND scale(v)=1000 FROM gql.request(q) AS t(v numeric));
    FOREACH q IN ARRAY ARRAY[
        'RETURN (('||largest||'*'||p||')/('||p||'*(1/10))) AS v',
        'RETURN ('||p||'/('||p||'*1'||repeat('0',1001)||')) AS v'
    ] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution'));
        BEGIN
            PERFORM FROM gql.request(q) AS t(v numeric);
            RAISE EXCEPTION 'expected quotient precision or rounded-zero error';
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
            ASSERT details='Status: error: data exception - numeric value out of range',details;
        END;
        ROLLBACK;
    END LOOP;
END $wide_exact_division$;

-- A RETURN aggregate is evaluated on one row for each matched binding.
-- Commit the shared fixture before testing failing requests.
DO $wide_exact_unit_count_setup$
BEGIN
    PERFORM gql.request('INSERT (:WideCountOne),(:WideCountMany),(:WideCountMany)');
END $wide_exact_unit_count_setup$;

DO $wide_exact_unit_count$
DECLARE
    p text;
    q text;
    details text;
    actual bigint[];
    item record;
    quantifier text;
BEGIN
    FOR factors IN 16..17 LOOP
        p := '((1/3)'||repeat('*(1/3)',factors-1)||')';
        FOR item IN SELECT * FROM (VALUES
            ('WideCountOne',ARRAY[1]::bigint[]),
            ('WideCountMany',ARRAY[1,1]::bigint[]),
            ('WideCountEmpty',ARRAY[]::bigint[])
        ) AS cases(label,expected) LOOP
            FOREACH quantifier IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
                q := 'MATCH (:'||item.label||') RETURN COUNT('||quantifier||p||') AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                    NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
                ASSERT pg_temp.aggregate_site('USE type_resolution '||q,'INT64',false),q;
                SELECT coalesce(array_agg(v ORDER BY v),ARRAY[]::bigint[]) INTO actual
                    FROM gql.request(q) AS t(v bigint);
                ASSERT actual=item.expected,q;
                q := 'MATCH (:'||item.label||') RETURN COUNT('||quantifier||'('||p||'*NULL)) AS v';
                SELECT coalesce(array_agg(v ORDER BY v),ARRAY[]::bigint[]) INTO actual
                    FROM gql.request(q) AS t(v bigint);
                ASSERT actual=array_fill(0::bigint,ARRAY[cardinality(item.expected)]),q;
            END LOOP;
            q := 'MATCH (:'||item.label||') RETURN COUNT(NULLIF('||p||','||p||')) AS v';
            SELECT coalesce(array_agg(v ORDER BY v),ARRAY[]::bigint[]) INTO actual
                FROM gql.request(q) AS t(v bigint);
            ASSERT actual=array_fill(0::bigint,ARRAY[cardinality(item.expected)]),q;
            q := 'MATCH (:'||item.label||') RETURN '||p||'='||p||' AS v';
            ASSERT (SELECT count(*)=cardinality(item.expected) AND coalesce(bool_and(v),true)
                    FROM gql.request(q) AS t(v boolean)),q;
            q := 'MATCH (:'||item.label||') RETURN COUNT('||p||'/('||p||'-'||p||')) AS v';
            BEGIN
                PERFORM FROM gql.request(q) AS t(v bigint);
                ASSERT cardinality(item.expected)=0,q;
            EXCEPTION WHEN division_by_zero THEN
                GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                ASSERT cardinality(item.expected)>0 AND
                    details='Status: error: data exception - division by zero',q;
            END;
            ROLLBACK;
            q := 'MATCH (n:'||item.label||') RETURN COUNT(DISTINCT ('||p||
                '*(CASE WHEN n IS NULL THEN 1/0 ELSE 1 END))) AS v';
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'] AND
                ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'type_resolution'))=ARRAY['GA04@1'],q;
            SELECT coalesce(array_agg(v ORDER BY v),ARRAY[]::bigint[]) INTO actual
                FROM gql.request(q) AS t(v bigint);
            ASSERT actual=item.expected,q;
        END LOOP;
        q := 'MATCH (:WideCountOne) RETURN '||p||' AS v';
        IF factors=16 THEN
            ASSERT (SELECT v>0 AND scale(v)=16000 FROM gql.request(q) AS t(v numeric)),q;
        ELSE
            BEGIN
                PERFORM FROM gql.request(q) AS t(v numeric);
                RAISE EXCEPTION 'expected SQL numeric output range error';
            EXCEPTION WHEN numeric_value_out_of_range THEN
                GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                ASSERT details='Status: error: data exception - numeric value out of range',details;
            END;
            ROLLBACK;
        END IF;
    END LOOP;
    q := 'MATCH (:WideCountOne) RETURN COUNT(('||p||'/('||p||'*1'||
        repeat('0',1001)||'))*'||p||') AS v';
    BEGIN
        PERFORM FROM gql.request(q) AS t(v bigint);
        RAISE EXCEPTION 'expected operand range error';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
        ASSERT details='Status: error: data exception - numeric value out of range',details;
    END;
    ROLLBACK;
    q := 'MATCH (:WideCountOne) RETURN ('||p||'/('||p||'*1'||
        repeat('0',1001)||'))=0 AS v';
    BEGIN
        PERFORM FROM gql.request(q) AS t(v boolean);
        RAISE EXCEPTION 'expected the same operand range error without COUNT';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
        ASSERT details='Status: error: data exception - numeric value out of range',details;
    END;
    ROLLBACK;
END $wide_exact_unit_count$;

DO $wide_exact_choice_count$
DECLARE
    p text;
    bad text;
    choice text;
    q text;
    details text;
    actual bigint[];
    item record;
    quantifier text;
BEGIN
    FOR factors IN 16..17 LOOP
        p := '((1/3)'||repeat('*(1/3)',factors-1)||')';
        bad := '((1/0)'||repeat('*(1/3)',factors-1)||')';
        FOR item IN SELECT * FROM (VALUES
            ('WideCountOne',ARRAY[1]::bigint[]),
            ('WideCountMany',ARRAY[1,1]::bigint[]),
            ('WideCountEmpty',ARRAY[]::bigint[])
        ) AS cases(label,expected) LOOP
            FOREACH choice IN ARRAY ARRAY[
                'COALESCE('||p||','||p||')',
                '(CASE WHEN TRUE THEN '||p||' ELSE '||p||' END)',
                '(CASE WHEN FALSE THEN '||p||' ELSE '||p||' END)',
                'NULLIF('||p||',('||p||'-'||p||'))',
                'COALESCE('||p||','||bad||')',
                '(CASE WHEN n IS NULL THEN '||bad||' ELSE '||p||' END)',
                '(CASE WHEN n IS NOT NULL THEN '||p||' ELSE '||bad||' END)'
            ] LOOP
                FOREACH quantifier IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
                    q := 'MATCH (n:'||item.label||') RETURN COUNT('||quantifier||choice||') AS v';
                    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'] AND
                        ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'type_resolution'))=ARRAY['GA04@1'],q;
                    ASSERT pg_temp.aggregate_site('USE type_resolution '||q,'INT64',false),q;
                    SELECT coalesce(array_agg(v ORDER BY v),ARRAY[]::bigint[]) INTO actual
                        FROM gql.request(q) AS t(v bigint);
                    ASSERT actual=item.expected,q;
                END LOOP;
            END LOOP;
            FOREACH quantifier IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
                q := 'MATCH (:'||item.label||') RETURN COUNT('||quantifier||
                    'NULLIF('||p||','||p||')) AS v';
                SELECT coalesce(array_agg(v ORDER BY v),ARRAY[]::bigint[]) INTO actual
                    FROM gql.request(q) AS t(v bigint);
                ASSERT actual=array_fill(0::bigint,ARRAY[cardinality(item.expected)]),q;
                q := 'MATCH (n:'||item.label||') RETURN COUNT('||quantifier||
                    '(CASE WHEN n IS NOT NULL THEN '||bad||' ELSE '||p||' END)) AS v';
                BEGIN
                    PERFORM FROM gql.request(q) AS t(v bigint);
                    ASSERT cardinality(item.expected)=0,q;
                EXCEPTION WHEN division_by_zero THEN
                    GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                    ASSERT cardinality(item.expected)>0 AND
                        details='Status: error: data exception - division by zero',q;
                END;
                ROLLBACK;
            END LOOP;
        END LOOP;
        choice := 'COALESCE('||p||','||p||')';
        q := 'MATCH (:WideCountOne) RETURN ('||choice||')>0 AS v';
        ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)),q;
        q := 'MATCH (:WideCountOne) RETURN '||choice||' AS v';
        IF factors=16 THEN
            ASSERT (SELECT v>0 AND scale(v)=16000 FROM gql.request(q) AS t(v numeric)),q;
        ELSE
            BEGIN
                PERFORM FROM gql.request(q) AS t(v numeric);
                RAISE EXCEPTION 'expected SQL numeric choice output range error';
            EXCEPTION WHEN numeric_value_out_of_range THEN
                GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                ASSERT details='Status: error: data exception - numeric value out of range',details;
            END;
            ROLLBACK;
        END IF;
    END LOOP;
    BEGIN
        PERFORM FROM gql.request('MATCH (:WideCountEmpty) RETURN COUNT(CASE WHEN 1 THEN '||
            p||' ELSE '||p||' END) AS v') AS t(v bigint);
        RAISE EXCEPTION 'expected static CASE condition error on empty input';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM='GQL Boolean expressions require Boolean operands';
    END;
    choice := '(('||p||'/('||p||'*1'||repeat('0',1001)||'))*'||p||')';
    BEGIN
        PERFORM FROM gql.request('MATCH (:WideCountOne) RETURN COUNT(COALESCE('||
            choice||','||choice||')) AS v') AS t(v bigint);
        RAISE EXCEPTION 'expected choice operand range error';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
        ASSERT details='Status: error: data exception - numeric value out of range',details;
    END;
    ROLLBACK;
END $wide_exact_choice_count$;

-- §§20.7 SR 5 and 20.9 GR 5. Crossing the scalar program limit
-- cannot change the set of CASE result types consumed by COUNT.
DO $count_case_program$
DECLARE
    arms text;
    arm text;
    q text;
    choice text;
    quantifier text;
    features text[];
    n integer;
BEGIN
    FOREACH n IN ARRAY ARRAY[2,170,171,512] LOOP
        FOREACH arm IN ARRAY ARRAY['1e0','TRUE','"x"'] LOOP
            arms := repeat('WHEN FALSE THEN 1 WHEN FALSE THEN '||arm||' ',n/2)||
                CASE WHEN n%2=1 THEN 'WHEN FALSE THEN 1 ' ELSE '' END;
            choice := 'CASE '||arms||'ELSE NULL END';
            FOREACH quantifier IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
                q := 'RETURN COUNT('||quantifier||choice||') AS v';
                features := CASE WHEN arm='1e0' THEN ARRAY[]::text[]
                    ELSE ARRAY['GV65@'||strpos(q,'CASE'),'GV67@'||strpos(q,'CASE')] END;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                             ORDER BY feature_id)=features,q;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'type_resolution')
                             ORDER BY feature_id)=features,q;
                ASSERT (SELECT v=0 FROM gql.request(q) t(v bigint)),q;
                q := 'MATCH (:WideCountEmpty) '||q;
                ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(v bigint)),q;
            END LOOP;
            q := 'RETURN COUNT(CASE WHEN TRUE THEN CASE '||arms||
                'ELSE '||arm||' END ELSE NULL END) AS v';
            ASSERT (SELECT v=1 FROM gql.request(q) t(v bigint)),q;
            q := 'RETURN COUNT(CASE 1 '||replace(arms,'WHEN FALSE','WHEN 0')||
                'ELSE '||arm||' END) AS v';
            ASSERT (SELECT v=1 FROM gql.request(q) t(v bigint)),q;
        END LOOP;
    END LOOP;
END $count_case_program$;

DO $wide_exact_unit_count_composition$
DECLARE
    p constant text := '((1/3)'||repeat('*(1/3)',16)||')';
    item record;
    operand text;
    q text;
    actual bigint[];
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('WideCountOne',ARRAY[1]::bigint[]),
        ('WideCountMany',ARRAY[1,1]::bigint[]),
        ('WideCountEmpty',ARRAY[]::bigint[])
    ) AS cases(label,expected) LOOP
        FOREACH operand IN ARRAY ARRAY[
            '(COALESCE('||p||','||p||')+0)',
            'DISTINCT (COALESCE('||p||','||p||')+0)',
            '('||p||'/'||p||')'
        ] LOOP
            q := 'MATCH (:'||item.label||') RETURN COUNT('||operand||') AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
            ASSERT pg_temp.aggregate_site('USE type_resolution '||q,'INT64',false),q;
            SELECT coalesce(array_agg(v ORDER BY v),ARRAY[]::bigint[]) INTO actual
                FROM gql.request(q) AS t(v bigint);
            ASSERT actual=item.expected,q;
        END LOOP;
    END LOOP;
END $wide_exact_unit_count_composition$;

-- A closed choice can be a private exact primary of a unit extremum operand.
DO $wide_exact_unit_extremum_choice_add$
DECLARE
    p text;
    bad text;
    operand text;
    q text;
    fn text;
    label text;
    wanted int;
    actual int;
    matches boolean;
    details text;
BEGIN
    FOR n IN 16..17 LOOP
        p := '((1/3)'||repeat('*(1/3)',n-1)||')';
        bad := '((1/0)'||repeat('*(1/3)',n-1)||')';
        FOREACH fn IN ARRAY ARRAY['MIN','MAX'] LOOP
            FOREACH label IN ARRAY ARRAY['WideCountOne','WideCountMany','WideCountEmpty'] LOOP
                wanted := CASE label WHEN 'WideCountOne' THEN 1 WHEN 'WideCountMany' THEN 2 ELSE 0 END;
                FOREACH operand IN ARRAY ARRAY[
                    'COALESCE('||p||','||bad||')',
                    'CASE WHEN n IS NULL THEN '||bad||' ELSE '||p||' END',
                    'NULLIF('||p||',('||p||'-'||p||'))'
                ] LOOP
                    q := 'MATCH (n:'||label||') RETURN '||fn||'(('||operand||'+0))='||p||' AS v';
                    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'] AND
                        ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'type_resolution'))=ARRAY['GA04@1'],q;
                    SELECT count(*),coalesce(bool_and(v IS TRUE),true) INTO actual,matches
                        FROM gql.request(q) AS t(v boolean);
                    ASSERT actual=wanted AND matches,q;
                END LOOP;
                q := 'MATCH (n:'||label||') RETURN '||fn||'((CASE WHEN n IS NOT NULL THEN '||
                    bad||' ELSE '||p||' END+0))>0 AS v';
                BEGIN
                    PERFORM FROM gql.request(q) AS t(v boolean);
                    ASSERT wanted=0,q;
                EXCEPTION WHEN division_by_zero THEN
                    GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                    ASSERT wanted>0 AND details='Status: error: data exception - division by zero',q;
                END;
                ROLLBACK;
            END LOOP;
            q := 'MATCH (:WideCountOne) RETURN '||fn||'((COALESCE('||p||','||p||')+0)) AS v';
            BEGIN
                SELECT count(*),coalesce(bool_and((v>0 AND scale(v)=16000) IS TRUE),false)
                    INTO actual,matches FROM gql.request(q) AS t(v numeric);
                ASSERT n=16 AND actual=1 AND matches,q;
            EXCEPTION WHEN numeric_value_out_of_range THEN
                GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                ASSERT n=17 AND details='Status: error: data exception - numeric value out of range',q;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
END $wide_exact_unit_extremum_choice_add$;

DO $wide_exact_unit_extremum_choice_sides$
DECLARE
    p text;
    bad text;
    choice text;
    operand text;
    op text;
    q text;
    fn text;
    label text;
    wanted int;
    actual int;
    matches boolean;
    details text;
BEGIN
    FOR n IN 16..17 LOOP
        p := '((1/3)'||repeat('*(1/3)',n-1)||')';
        bad := '((1/0)'||repeat('*(1/3)',n-1)||')';
        FOREACH fn IN ARRAY ARRAY['MIN','MAX'] LOOP
            FOREACH label IN ARRAY ARRAY['WideCountOne','WideCountMany','WideCountEmpty'] LOOP
                wanted := CASE label WHEN 'WideCountOne' THEN 1 WHEN 'WideCountMany' THEN 2 ELSE 0 END;
                FOREACH choice IN ARRAY ARRAY[
                    'COALESCE('||p||','||bad||')',
                    'CASE WHEN n IS NULL THEN '||bad||' ELSE '||p||' END',
                    'NULLIF('||p||',('||p||'-'||p||'))'
                ] LOOP
                    FOREACH op IN ARRAY ARRAY['right_add','left_sub','right_sub'] LOOP
                        operand := CASE op WHEN 'right_add' THEN '(0+('||choice||'))'
                            WHEN 'left_sub' THEN '(('||choice||')-0)'
                            ELSE '(0-('||choice||'))' END;
                        q := 'MATCH (n:'||label||') RETURN '||fn||'('||operand||')'||
                            CASE WHEN op='right_sub' THEN '=('||p||'*-1)' ELSE '='||p END||' AS v';
                        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'] AND
                            ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'type_resolution'))=ARRAY['GA04@1'],q;
                        SELECT count(*),coalesce(bool_and(v IS TRUE),true) INTO actual,matches
                            FROM gql.request(q) AS t(v boolean);
                        ASSERT actual=wanted AND matches,q;
                    END LOOP;
                END LOOP;
                FOREACH op IN ARRAY ARRAY['+','-'] LOOP
                    q := 'MATCH (n:'||label||') RETURN '||fn||'((0'||op||
                        '(CASE WHEN n IS NOT NULL THEN '||bad||' ELSE '||p||' END)))>0 AS v';
                    BEGIN
                        PERFORM FROM gql.request(q) AS t(v boolean);
                        ASSERT wanted=0,q;
                    EXCEPTION WHEN division_by_zero THEN
                        GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                        ASSERT wanted>0 AND details='Status: error: data exception - division by zero',q;
                    END;
                    ROLLBACK;
                END LOOP;
            END LOOP;
            FOREACH operand IN ARRAY ARRAY['(0+COALESCE('||p||','||p||'))',
                '(COALESCE('||p||','||p||')-0)','(0-COALESCE('||p||','||p||'))'] LOOP
                q := 'MATCH (:WideCountOne) RETURN '||fn||'('||operand||') AS v';
                BEGIN
                    SELECT count(*),coalesce(bool_and(v IS NOT NULL AND scale(v)=16000),false)
                        INTO actual,matches FROM gql.request(q) AS t(v numeric);
                    ASSERT n=16 AND actual=1 AND matches,q;
                EXCEPTION WHEN numeric_value_out_of_range THEN
                    GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                    ASSERT n=17 AND details='Status: error: data exception - numeric value out of range',q;
                END;
                ROLLBACK;
            END LOOP;
        END LOOP;
    END LOOP;
END $wide_exact_unit_extremum_choice_sides$;

DO $wide_exact_unit_extremum_choice_factors$
DECLARE
    p text;
    bad text;
    form record;
    op text;
    value text;
    fn text;
    label text;
    wanted int;
    actual int;
    correct boolean;
    q text;
    details text;
BEGIN
    FOR n IN 16..17 LOOP
        p := '((1/3)'||repeat('*(1/3)',n-1)||')';
        bad := '((1/0)'||repeat('*(1/3)',n-1)||')';
        FOR form IN SELECT * FROM (VALUES
            ('coalesce','COALESCE('||p||','||bad||')'),
            ('case','CASE WHEN n IS NULL THEN '||bad||' ELSE '||p||' END'),
            ('nullif','NULLIF('||p||',('||p||'-'||p||'))')
        ) AS forms(kind,choice) LOOP
            FOREACH op IN ARRAY ARRAY['mul_left','mul_right','plus','minus'] LOOP
                value := CASE op WHEN 'mul_left' THEN '(('||form.choice||')*1)'
                    WHEN 'mul_right' THEN '(1*('||form.choice||'))'
                    WHEN 'plus' THEN '(+('||form.choice||'))'
                    ELSE '(-('||form.choice||'))' END;
                FOREACH label IN ARRAY ARRAY['WideCountOne','WideCountMany','WideCountEmpty'] LOOP
                    wanted := CASE label WHEN 'WideCountOne' THEN 1 WHEN 'WideCountMany' THEN 2 ELSE 0 END;
                    FOREACH fn IN ARRAY ARRAY['MIN','MAX'] LOOP
                        q := 'MATCH (n:'||label||') RETURN '||fn||'('||value||')'||
                            CASE WHEN op='minus' THEN '=('||p||'*-1)' ELSE '='||p END||' AS v';
                        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'] AND
                            ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'type_resolution'))=ARRAY['GA04@1'],q;
                        SELECT count(*),coalesce(bool_and(v IS TRUE),true) INTO actual,correct
                            FROM gql.request(q) AS t(v boolean);
                        ASSERT actual=wanted AND correct,q;
                        q := 'MATCH (n:'||label||') RETURN '||fn||'('||
                            replace(value,form.choice,'COALESCE('||bad||','||p||')')||')>0 AS v';
                        BEGIN
                            PERFORM FROM gql.request(q) AS t(v boolean);
                            ASSERT wanted=0,q;
                        EXCEPTION WHEN division_by_zero THEN
                            GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                            ASSERT wanted>0 AND details='Status: error: data exception - division by zero',q;
                        END;
                        ROLLBACK;
                    END LOOP;
                END LOOP;
                q := 'MATCH (n:WideCountOne) RETURN MIN('||value||') AS v';
                BEGIN
                    SELECT count(*),coalesce(bool_and(v IS NOT NULL AND scale(v)=16000),false)
                        INTO actual,correct FROM gql.request(q) AS t(v numeric);
                    ASSERT n=16 AND actual=1 AND correct,q;
                EXCEPTION WHEN numeric_value_out_of_range THEN
                    GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                    ASSERT n=17 AND details='Status: error: data exception - numeric value out of range',q;
                END;
                ROLLBACK;
            END LOOP;
        END LOOP;
    END LOOP;
END $wide_exact_unit_extremum_choice_factors$;

DO $wide_exact_unit_extremum_choice_pair$
DECLARE
    n integer;
    p text;
    bad text;
    x text;
    y text;
    value text;
    fn text;
    op text;
    label text;
    side text;
    q text;
    expected integer;
    actual integer;
    correct boolean;
    declared text;
    details text;
BEGIN
    FOREACH op IN ARRAY ARRAY['+','*'] LOOP
        FOR n IN SELECT unnest(CASE op WHEN '+' THEN ARRAY[16,17] ELSE ARRAY[8,9] END) LOOP
            p := '((1/3)'||repeat('*(1/3)',n-1)||')';
            bad := '((1/0)'||repeat('*(1/3)',n-1)||')';
            x := 'COALESCE('||p||','||bad||')';
            y := 'CASE WHEN n IS NULL THEN '||bad||' ELSE '||p||' END';
            value := '(('||x||')'||op||'('||y||'))';
            declared := format('DECIMAL(%s,%s)',131072+1000*n,1000*n);
            ASSERT pg_temp.aggregate_site('USE type_resolution MATCH (n:WideCountOne) RETURN '||x||' AS v',
                declared,true);
            ASSERT pg_temp.aggregate_site('USE type_resolution MATCH (n:WideCountOne) RETURN '||y||' AS v',
                declared,true);
            declared := format('DECIMAL(%s,%s)',131072+1000*n*CASE op WHEN '*' THEN 2 ELSE 1 END,
                1000*n*CASE op WHEN '*' THEN 2 ELSE 1 END);
            FOREACH fn IN ARRAY ARRAY['MIN','MAX'] LOOP
                ASSERT pg_temp.aggregate_site('USE type_resolution MATCH (n:WideCountOne) RETURN '||
                    fn||'('||value||') AS v',declared,true);
                FOREACH label IN ARRAY ARRAY['WideCountOne','WideCountMany','WideCountEmpty'] LOOP
                    expected := CASE label WHEN 'WideCountOne' THEN 1 WHEN 'WideCountMany' THEN 2 ELSE 0 END;
                    q := 'MATCH (n:'||label||') RETURN '||fn||'('||value||')=('||p||op||p||') AS v';
                    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'] AND
                        ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'type_resolution'))=ARRAY['GA04@1'],q;
                    SELECT count(*),coalesce(bool_and(v IS TRUE),true) INTO actual,correct
                        FROM gql.request(q) AS t(v boolean);
                    ASSERT actual=expected AND correct,q;
                    FOREACH side IN ARRAY ARRAY['left','right'] LOOP
                        q := 'MATCH (n:'||label||') RETURN '||fn||'(('||
                            CASE side WHEN 'left' THEN 'COALESCE('||bad||','||p||')' ELSE x END||
                            ')'||op||'('||CASE side WHEN 'right' THEN
                            'CASE WHEN n IS NOT NULL THEN '||bad||' ELSE '||p||' END'
                            ELSE y END||'))>0 AS v';
                        BEGIN
                            PERFORM FROM gql.request(q) AS t(v boolean);
                            ASSERT expected=0,q;
                        EXCEPTION WHEN division_by_zero THEN
                            GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                            ASSERT expected>0 AND
                                details='Status: error: data exception - division by zero',q;
                        END;
                        ROLLBACK;
                    END LOOP;
                END LOOP;
                q := 'MATCH (n:WideCountOne) RETURN '||fn||'('||value||') AS v';
                BEGIN
                    SELECT count(*),bool_and(v IS NOT NULL AND scale(v)=
                        1000*n*CASE op WHEN '*' THEN 2 ELSE 1 END)
                        INTO actual,correct FROM gql.request(q) AS t(v numeric);
                    ASSERT n=CASE op WHEN '+' THEN 16 ELSE 8 END AND actual=1 AND correct,q;
                EXCEPTION WHEN numeric_value_out_of_range THEN
                    GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                    ASSERT n=CASE op WHEN '+' THEN 17 ELSE 9 END AND
                        details='Status: error: data exception - numeric value out of range',q;
                END;
                ROLLBACK;
            END LOOP;
        END LOOP;
    END LOOP;
    p := '((1/3)'||repeat('*(1/3)',16)||')';
    bad := '((1/0)'||repeat('*(1/3)',16)||')';
    FOREACH fn IN ARRAY ARRAY['MIN','MAX'] LOOP
        FOREACH label IN ARRAY ARRAY['WideCountOne','WideCountMany','WideCountEmpty'] LOOP
            expected := CASE label WHEN 'WideCountOne' THEN 1 WHEN 'WideCountMany' THEN 2 ELSE 0 END;
            q := 'MATCH (n:'||label||') RETURN '||fn||'((COALESCE('||bad||','||p||
                ')+(CASE WHEN FALSE THEN '||p||' END)))>0 AS v';
            SELECT count(*),coalesce(bool_and(v IS NULL),true) INTO actual,correct
                FROM gql.request(q) AS t(v boolean);
            ASSERT actual=expected AND correct,q;
            q := 'MATCH (n:'||label||') RETURN '||fn||'(((CASE WHEN FALSE THEN '||p||
                ' END)+(CASE WHEN TRUE THEN '||bad||' ELSE '||p||' END)))>0 AS v';
            BEGIN
                PERFORM FROM gql.request(q) AS t(v boolean);
                ASSERT expected=0,q;
            EXCEPTION WHEN division_by_zero THEN
                GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                ASSERT expected>0 AND details='Status: error: data exception - division by zero',q;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
END $wide_exact_unit_extremum_choice_pair$;

DO $wide_exact_unit_extremum_choice_subtract$
DECLARE
    p text;
    twice text;
    bad text;
    x text;
    y text;
    value text;
    relation text;
    kind text;
    label text;
    fn text;
    side text;
    q text;
    declared text;
    details text;
    expected integer;
    actual integer;
    correct boolean;
BEGIN
    FOR n IN 16..17 LOOP
        p := '((1/3)'||repeat('*(1/3)',n-1)||')';
        twice := '('||p||'*2)';
        bad := '((1/0)'||repeat('*(1/3)',n-1)||')';
        declared := format('DECIMAL(%s,%s)',131072+1000*n,1000*n);
        FOREACH kind IN ARRAY ARRAY['positive','negative','zero'] LOOP
            x := 'COALESCE('||CASE WHEN kind='positive' THEN twice ELSE p END||','||bad||')';
            y := 'CASE WHEN n IS NULL THEN '||bad||' ELSE '||
                CASE WHEN kind='negative' THEN twice ELSE p END||' END';
            value := '(('||x||')-('||y||'))';
            relation := CASE kind WHEN 'positive' THEN '>0' WHEN 'negative' THEN '<0' ELSE '=0' END;
            ASSERT pg_temp.aggregate_site('USE type_resolution MATCH (n:WideCountOne) RETURN '||x||' AS v',declared,true);
            ASSERT pg_temp.aggregate_site('USE type_resolution MATCH (n:WideCountOne) RETURN '||y||' AS v',declared,true);
            FOREACH fn IN ARRAY ARRAY['MIN','MAX'] LOOP
                ASSERT pg_temp.aggregate_site('USE type_resolution MATCH (n:WideCountOne) RETURN '||
                    fn||'('||value||') AS v',declared,true);
                FOREACH label IN ARRAY ARRAY['WideCountOne','WideCountMany','WideCountEmpty'] LOOP
                    expected := CASE label WHEN 'WideCountOne' THEN 1 WHEN 'WideCountMany' THEN 2 ELSE 0 END;
                    q := 'MATCH (n:'||label||') RETURN '||fn||'('||value||')'||relation||' AS v';
                    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'] AND
                        ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'type_resolution'))=ARRAY['GA04@1'],q;
                    SELECT count(*),coalesce(bool_and(v IS TRUE),true) INTO actual,correct
                        FROM gql.request(q) AS t(v boolean);
                    ASSERT actual=expected AND correct,q;
                    FOREACH side IN ARRAY ARRAY['left','right'] LOOP
                        q := 'MATCH (n:'||label||') RETURN '||fn||'(('||
                            CASE side WHEN 'left' THEN 'COALESCE('||bad||','||p||')' ELSE x END||
                            ')-('||CASE side WHEN 'right' THEN
                            'CASE WHEN n IS NOT NULL THEN '||bad||' ELSE '||p||' END'
                            ELSE y END||'))>0 AS v';
                        BEGIN
                            PERFORM FROM gql.request(q) AS t(v boolean);
                            ASSERT expected=0,q;
                        EXCEPTION WHEN division_by_zero THEN
                            GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                            ASSERT expected>0 AND details='Status: error: data exception - division by zero',q;
                        END;
                        ROLLBACK;
                    END LOOP;
                END LOOP;
                IF kind<>'zero' THEN
                    q := 'MATCH (n:WideCountOne) RETURN '||fn||'('||value||') AS v';
                    BEGIN
                        SELECT count(*),bool_and(v IS NOT NULL AND scale(v)=16000)
                            INTO actual,correct FROM gql.request(q) AS t(v numeric);
                        ASSERT n=16 AND actual=1 AND correct,q;
                    EXCEPTION WHEN numeric_value_out_of_range THEN
                        GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                        ASSERT n=17 AND details='Status: error: data exception - numeric value out of range',q;
                    END;
                    ROLLBACK;
                END IF;
            END LOOP;
        END LOOP;
    END LOOP;
    p := '((1/3)'||repeat('*(1/3)',16)||')';
    bad := '((1/0)'||repeat('*(1/3)',16)||')';
    FOREACH fn IN ARRAY ARRAY['MIN','MAX'] LOOP
        FOREACH label IN ARRAY ARRAY['WideCountOne','WideCountMany','WideCountEmpty'] LOOP
            expected := CASE label WHEN 'WideCountOne' THEN 1 WHEN 'WideCountMany' THEN 2 ELSE 0 END;
            q := 'MATCH (n:'||label||') RETURN '||fn||'((COALESCE('||bad||','||p||
                ')-(CASE WHEN FALSE THEN '||p||' END)))>0 AS v';
            SELECT count(*),coalesce(bool_and(v IS NULL),true) INTO actual,correct
                FROM gql.request(q) AS t(v boolean);
            ASSERT actual=expected AND correct,q;
            q := 'MATCH (n:'||label||') RETURN '||fn||'(((CASE WHEN FALSE THEN '||p||
                ' END)-(CASE WHEN TRUE THEN '||bad||' ELSE '||p||' END)))>0 AS v';
            BEGIN
                PERFORM FROM gql.request(q) AS t(v boolean);
                ASSERT expected=0,q;
            EXCEPTION WHEN division_by_zero THEN
                GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                ASSERT expected>0 AND details='Status: error: data exception - division by zero',q;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
END $wide_exact_unit_extremum_choice_subtract$;

DO $wide_exact_carrier$
DECLARE
    a numeric;
    b numeric;
    value bytea;
    long_value constant numeric := ('1'||repeat('0',131071)||'.1')::numeric;
BEGIN
    FOR a,b IN SELECT * FROM (VALUES
        (0::numeric,42::numeric), (1.20::numeric,-3.50::numeric),
        (-0.0001::numeric,-10000::numeric), (-12345.6789::numeric,9876543.21::numeric)
    ) AS pairs(a,b) LOOP
        value := gql._wide_exact_multiply(gql._wide_exact_from_numeric(a),gql._wide_exact_from_numeric(b));
        ASSERT gql._wide_exact_to_numeric(value)=a*b;
        ASSERT scale(gql._wide_exact_to_numeric(value))=scale(a)+scale(b);
        ASSERT gql._wide_exact_compare(value,gql._wide_exact_from_numeric(a*b))=0;
        value := gql._wide_exact_add(gql._wide_exact_from_numeric(a),gql._wide_exact_from_numeric(b),false);
        ASSERT gql._wide_exact_to_numeric(value)=a+b;
        ASSERT scale(gql._wide_exact_to_numeric(value))=greatest(scale(a),scale(b));
        value := gql._wide_exact_add(gql._wide_exact_from_numeric(a),gql._wide_exact_from_numeric(b),true);
        ASSERT gql._wide_exact_to_numeric(value)=a-b;
        ASSERT scale(gql._wide_exact_to_numeric(value))=greatest(scale(a),scale(b));
        ASSERT gql._wide_exact_compare(gql._wide_exact_from_numeric(a),gql._wide_exact_from_numeric(b))=
            (a>b)::integer-(a<b)::integer;
    END LOOP;
    FOR i IN 1..250 LOOP
        a := ((i::numeric-120)*734575983827::numeric)/1000000;
        b := ((i::numeric-80)*309411273789::numeric)/100000;
        value := gql._wide_exact_multiply(gql._wide_exact_from_numeric(a),gql._wide_exact_from_numeric(b));
        ASSERT gql._wide_exact_to_numeric(value)=a*b;
        ASSERT scale(gql._wide_exact_to_numeric(value))=scale(a)+scale(b);
        ASSERT gql._wide_exact_compare(value,gql._wide_exact_from_numeric(a*b))=0;
        value := gql._wide_exact_add(gql._wide_exact_from_numeric(a),gql._wide_exact_from_numeric(b),false);
        ASSERT gql._wide_exact_to_numeric(value)=a+b;
        ASSERT scale(gql._wide_exact_to_numeric(value))=greatest(scale(a),scale(b));
        value := gql._wide_exact_add(gql._wide_exact_from_numeric(a),gql._wide_exact_from_numeric(b),true);
        ASSERT gql._wide_exact_to_numeric(value)=a-b;
        ASSERT scale(gql._wide_exact_to_numeric(value))=greatest(scale(a),scale(b));
        ASSERT gql._wide_exact_compare(gql._wide_exact_from_numeric(a),gql._wide_exact_from_numeric(b))=
            (a>b)::integer-(a<b)::integer;
        ASSERT gql._wide_exact_compare(value,gql._wide_exact_from_numeric(a-b))=0;
    END LOOP;
    value := gql._wide_exact_multiply(gql._wide_exact_from_numeric(long_value),
                                      gql._wide_exact_from_numeric(0.1));
    ASSERT octet_length(value)=131081;
    ASSERT gql._wide_exact_to_numeric(value)=('1'||repeat('0',131070)||'.01')::numeric;
    ASSERT gql._wide_exact_compare(value,gql._wide_exact_from_numeric(
        ('1'||repeat('0',131070)||'.01')::numeric))=0;
    ASSERT gql._wide_exact_compare(gql._wide_exact_from_numeric(-1.20),
                                    gql._wide_exact_from_numeric(-1.2))=0;
    ASSERT gql._wide_exact_compare(gql._wide_exact_from_numeric(0.000),
                                    gql._wide_exact_from_numeric(0))=0;
    ASSERT gql._wide_exact_compare(decode('47570100','hex')||int4send(1000000)||convert_to('1','UTF8'),
        decode('47570100','hex')||int4send(1000001)||convert_to('10','UTF8'))=0;
    ASSERT gql._wide_exact_compare(NULL,gql._wide_exact_from_numeric(1)) IS NULL;
    BEGIN
        PERFORM gql._wide_exact_to_numeric(decode('47570100000000023030','hex'));
        RAISE EXCEPTION 'expected invalid noncanonical carrier';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM gql._wide_exact_multiply(decode('475701000000000231','hex'),
                                          decode('475701000000000231ff','hex'));
        RAISE EXCEPTION 'expected invalid carrier digits';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
END $wide_exact_carrier$;

DO $wide_exact_add_carrier$
DECLARE
    tiny constant bytea := decode('47570100','hex')||int4send(1000000)||convert_to('1','UTF8');
    one constant bytea := gql._wide_exact_from_numeric(1);
    combined bytea;
    value bytea;
    details text;
BEGIN
    combined := gql._wide_exact_add(one,tiny,false);
    ASSERT octet_length(combined)=1000009;
    ASSERT gql._wide_exact_compare(combined,one)>0;
    value := gql._wide_exact_add(combined,one,true);
    ASSERT gql._wide_exact_compare(value,tiny)=0;
    ASSERT octet_length(value)=9;
    value := gql._wide_exact_add(combined,tiny,true);
    ASSERT gql._wide_exact_compare(value,one)=0;
    value := gql._wide_exact_add(tiny,tiny,true);
    ASSERT octet_length(value)=9 AND
        gql._wide_exact_to_numeric(value)=0 AND scale(gql._wide_exact_to_numeric(value))=16383;
    BEGIN
        PERFORM gql._wide_exact_add(gql._wide_exact_from_numeric(repeat('9',131072)::numeric),one,false);
        RAISE EXCEPTION 'expected exact addition integral overflow';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
        ASSERT details='Status: error: data exception - numeric value out of range',details;
    END;
    BEGIN
        PERFORM gql._wide_exact_add(one,
            decode('47570100','hex')||int4send(2147352575)||convert_to('1','UTF8'),false);
        RAISE EXCEPTION 'expected aligned coefficient allocation limit';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    BEGIN
        PERFORM gql._wide_exact_add(one,decode('47570100000000023030','hex'),false);
        RAISE EXCEPTION 'expected invalid addition carrier';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
END $wide_exact_add_carrier$;

DO $wide_exact_divide_carrier$
DECLARE
    a numeric;
    b numeric;
    value numeric;
    expected numeric;
    sign integer;
    tiny constant bytea := decode('47570100','hex')||int4send(2147352575)||convert_to('1','UTF8');
    one constant bytea := gql._wide_exact_from_numeric(1);
    details text;
BEGIN
    FOR i IN 1..250 LOOP
        a := ((i::numeric-120)*734575983827::numeric)/1000000;
        b := ((i::numeric-80)*309411273789::numeric)/100000;
        CONTINUE WHEN b=0;
        expected := round(a,1000)/b;
        value := gql._wide_exact_to_numeric(gql._wide_exact_divide(
            gql._wide_exact_from_numeric(a),gql._wide_exact_from_numeric(b)));
        ASSERT value=expected AND scale(value)=1000,format('%s/%s',a,b);
    END LOOP;
    FOREACH sign IN ARRAY ARRAY[-1,1] LOOP
        FOR a,b IN SELECT * FROM (VALUES
            (4.999::numeric,1e1001::numeric),(5,1e1001),(5.001,1e1001),
            (14.999,1e1001),(15,1e1001),(15.001,1e1001),
            (('1'||repeat('0',1001)||'5')::numeric,10),
            (('9.'||repeat('9',999)||'94')::numeric,1),
            (('9.'||repeat('9',999)||'95')::numeric,1),
            (('9.'||repeat('9',999)||'96')::numeric,1)
        ) AS cases(numerator,denominator) LOOP
            expected := round(a*sign,greatest(scale(a),1000))/b;
            BEGIN
                value := gql._wide_exact_to_numeric(gql._wide_exact_divide(
                    gql._wide_exact_from_numeric(a*sign),gql._wide_exact_from_numeric(b)));
                ASSERT value=expected AND scale(value)=1000,format('%s/%s',a*sign,b);
                ASSERT expected<>0;
            EXCEPTION WHEN numeric_value_out_of_range THEN
                GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
                ASSERT expected=0 AND details='Status: error: data exception - numeric value out of range';
            END;
        END LOOP;
    END LOOP;
    ASSERT gql._wide_exact_to_numeric(gql._wide_exact_divide(tiny,tiny))=1;
    ASSERT gql._wide_exact_to_numeric(gql._wide_exact_divide(
        gql._wide_exact_from_numeric(0),tiny))=0;
    ASSERT gql._wide_exact_divide(NULL,one) IS NULL;
    BEGIN
        PERFORM gql._wide_exact_divide(one,tiny);
        RAISE EXCEPTION 'expected virtual-scale integral overflow';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
        ASSERT details='Status: error: data exception - numeric value out of range';
    END;
    BEGIN
        PERFORM gql._wide_exact_divide(tiny,one);
        RAISE EXCEPTION 'expected nonzero quotient rounded to zero';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
        ASSERT details='Status: error: data exception - numeric value out of range';
    END;
    BEGIN
        PERFORM gql._wide_exact_divide(gql._wide_exact_from_numeric(repeat('9',131072)::numeric),
                                      gql._wide_exact_from_numeric(0.1));
        RAISE EXCEPTION 'expected exact division integral overflow';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
        ASSERT details='Status: error: data exception - numeric value out of range';
    END;
    BEGIN
        PERFORM gql._wide_exact_divide(one,gql._wide_exact_from_numeric(0));
        RAISE EXCEPTION 'expected division by zero';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
        ASSERT details='Status: error: data exception - division by zero';
    END;
    BEGIN
        PERFORM gql._wide_exact_divide(one,decode('47570100000000023030','hex'));
        RAISE EXCEPTION 'expected invalid division carrier';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
END $wide_exact_divide_carrier$;

-- §20.21. Keep the coefficient small while crossing the precision and
-- scale boundaries. A comparison or an exact ratio needs no SQL numeric.
DO $wide_exact_scale64$
DECLARE
    v1 constant bytea := decode('47570100','hex');
    v2 constant bytea := decode('47570200','hex');
    digit constant bytea := convert_to('1','UTF8');
    last constant bytea := v1||int4send(2147352575)||digit;
    first64 constant bytea := v2||int8send(2147352576)||digit;
    limit_scale constant bigint := 9223372036854644735;
    tiny constant bytea := v2||int8send(limit_scale)||digit;
    zero_v constant bytea := gql._wide_exact_from_numeric(0);
    one_v constant bytea := gql._wide_exact_from_numeric(1);
    tenth constant bytea := gql._wide_exact_from_numeric(0.1);
    a bytea;
    b bytea;
    bad bytea;
    details text;
BEGIN
    ASSERT gql._wide_exact_multiply(last,one_v)=last;
    ASSERT gql._wide_exact_multiply(last,tenth)=first64;
    ASSERT gql._wide_exact_compare(last,first64)>0;
    ASSERT gql._wide_exact_compare(gql._wide_exact_multiply(first64,
        gql._wide_exact_from_numeric(1.0)),first64)=0;
    a := gql._wide_exact_multiply(first64,first64);
    ASSERT a=v2||int8send(4294705152)||digit;
    b := gql._wide_exact_multiply(a,a);
    ASSERT b=v2||int8send(8589410304)||digit;
    ASSERT gql._wide_exact_compare(b,a)<0 AND gql._wide_exact_compare(b,tiny)>0;
    a := v2||int8send(limit_scale-1)||digit;
    ASSERT gql._wide_exact_multiply(a,tenth)=tiny;
    ASSERT gql._wide_exact_add(a,tiny,true)=v2||int8send(limit_scale)||convert_to('9','UTF8');
    b := gql._wide_exact_add(tiny,a,true);
    ASSERT b=set_byte(gql._wide_exact_add(a,tiny,true),3,1);
    ASSERT gql._wide_exact_compare(b,zero_v)<0 AND gql._wide_exact_compare(tiny,zero_v)>0;
    ASSERT gql._wide_exact_add(tiny,zero_v,false)=tiny;
    ASSERT gql._wide_exact_to_numeric(gql._wide_exact_divide(tiny,a))=0.1;
    ASSERT gql._wide_exact_to_numeric(gql._wide_exact_divide(b,tiny))=-9;
    ASSERT gql._wide_exact_to_numeric(gql._wide_exact_divide(tiny,tiny))=1;
    FOREACH a IN ARRAY ARRAY[gql._wide_exact_multiply(tiny,zero_v),
                             gql._wide_exact_add(tiny,tiny,true)] LOOP
        ASSERT gql._wide_exact_compare(a,zero_v)=0;
        ASSERT gql._wide_exact_to_numeric(a)=0 AND scale(gql._wide_exact_to_numeric(a))=16383;
        ASSERT gql._wide_exact_to_float8(a)=0;
        b := gql._wide_exact_add(a,one_v,true);
        ASSERT gql._wide_exact_to_numeric(b)=-1 AND scale(gql._wide_exact_to_numeric(b))=16383;
        ASSERT gql._wide_exact_compare(gql._wide_exact_add(one_v,a,false),one_v)=0;
        ASSERT gql._wide_exact_to_numeric(gql._wide_exact_divide(a,tiny))=0;
    END LOOP;
    FOR i IN 1..5 LOOP
        BEGIN
            CASE i
                WHEN 1 THEN PERFORM gql._wide_exact_to_numeric(tiny);
                WHEN 2 THEN PERFORM gql._wide_exact_to_float8(tiny);
                WHEN 3 THEN PERFORM gql._wide_exact_divide(tiny,one_v);
                WHEN 4 THEN PERFORM gql._wide_exact_divide(one_v,tiny);
                -- Scaling the numerator before the range check would overflow int64.
                WHEN 5 THEN PERFORM gql._wide_exact_divide(
                    gql._wide_exact_from_numeric(repeat('9',131072)::numeric),tiny);
            END CASE;
            RAISE EXCEPTION 'missed wide range exception %',i;
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
            ASSERT details='Status: error: data exception - numeric value out of range',details;
        END;
    END LOOP;
    BEGIN
        PERFORM gql._wide_exact_divide(tiny,zero_v);
        RAISE EXCEPTION 'missed division by zero';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS details=PG_EXCEPTION_DETAIL;
        ASSERT details='Status: error: data exception - division by zero',details;
    END;
    FOREACH b IN ARRAY ARRAY[tenth,tiny] LOOP
        BEGIN
            PERFORM gql._wide_exact_multiply(tiny,b);
            RAISE EXCEPTION 'missed exact product scale limit';
        EXCEPTION WHEN program_limit_exceeded THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM gql._wide_exact_add(one_v,tiny,false);
        RAISE EXCEPTION 'missed aligned coefficient allocation limit';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    FOREACH bad IN ARRAY ARRAY[
        v1||int4send(2147352576)||digit,
        v2||int8send(2147352575)||digit,
        v2||int8send(limit_scale+1)||digit,
        v2||int8send('-1'::bigint)||digit,
        v2||int4send(1)||digit,
        v2||int8send(limit_scale),
        set_byte(tiny,2,3),set_byte(tiny,3,2),set_byte(tiny,12,255),
        set_byte(set_byte(tiny,3,1),12,48),
        set_byte(tiny,12,48)||digit
    ] LOOP
        BEGIN
            PERFORM gql._wide_exact_compare(bad,NULL);
            RAISE EXCEPTION 'accepted invalid wide carrier %',encode(bad,'hex');
        EXCEPTION WHEN invalid_parameter_value THEN NULL;
        END;
    END LOOP;
END $wide_exact_scale64$;

-- §§20.21 SR 1 b) and 20.9 GR 3. The declared precision is 2^31.
-- Exercise compressed multiplication with material factors, not just
-- the type of an empty input. Neither comparison needs numeric output.
DO $wide_replay_scale64$
DECLARE
    product constant text := repeat('$p*',131071)||'$p';
    q text;
    args gql.parameter[];
    value boolean;
    filled boolean;
BEGIN
    FOREACH filled IN ARRAY ARRAY[false,true] LOOP
        args := ARRAY[ROW('p',gql.pack_exact_scalar(
            CASE WHEN filled THEN 1e-16383::numeric ELSE 0*1e-16383::numeric END))::gql.parameter];
        q := 'RETURN AVG('||product||')>0 AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
               NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution'));
        SELECT v INTO STRICT value FROM gql.request(q,args) t(v boolean);
        ASSERT value IS NOT DISTINCT FROM filled;
    END LOOP;
END $wide_replay_scale64$;

-- §20.9 SR 8 d) iii). Exact AVG keeps at least the operand's declared
-- precision and scale, even when all input values are NULL.
CREATE FUNCTION pg_temp.check_average_null_site(text,text,text,integer) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_comparison_null_sites' LANGUAGE C STRICT;
DO $declared_average_scale$
DECLARE
    form record;
    operand text;
    q text;
    prefix text;
BEGIN
    FOR form IN SELECT * FROM (VALUES
        (16,'DECIMAL(147091,16019)'),
        (17,'DECIMAL(148072,17000)')
    ) AS scales(factors,expected) LOOP
        operand := 'NULLIF(1/3,1/3)'||repeat('*(1/3)',form.factors-1);
        q := 'RETURN AVG('||operand||') AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
        ASSERT pg_temp.aggregate_site(q,form.expected,true),q;
        ASSERT (SELECT v IS NULL FROM gql.request(q) AS t(v numeric)),q;
        FOREACH q IN ARRAY ARRAY[
            'RETURN (NULL) = AVG('||operand||') AS v',
            'RETURN AVG('||operand||') = NULL AS v'
        ] LOOP
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
            ASSERT pg_temp.check_average_null_site('type_resolution',q,form.expected,1),q;
            ASSERT (SELECT v IS NULL FROM gql.request(q) AS t(v boolean)),q;
        END LOOP;
    END LOOP;

    operand := '(1/3)'||repeat('*(1/3)',16);
    q := 'RETURN AVG(CASE WHEN TRUE THEN 1 ELSE '||operand||' END) AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
        NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
    ASSERT pg_temp.aggregate_site(q,'DECIMAL(148072,17000)',true),q;
    ASSERT (SELECT v=1 AND scale(v)=16383 FROM gql.request(q) AS t(v numeric)),q;

    -- GQ20 control. A direct alias keeps the carrier scale of AVG
    -- in later expressions even though its declaration has wider scale.
    operand := 'NULLIF(1/3,1/3)'||repeat('*(1/3)',16);
    prefix := 'RETURN AVG('||operand||') AS a NEXT RETURN ';
    FOREACH q IN ARRAY ARRAY[
        prefix||'CASE WHEN TRUE THEN 1 ELSE a END AS v',
        prefix||'COALESCE(a,1) AS v'
    ] LOOP
        ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=ARRAY['GQ20'],q;
        ASSERT (SELECT v=1 AND scale(v)=16383 FROM gql.request(q) AS t(v numeric)),q;
    END LOOP;
    q := prefix||'(CASE WHEN TRUE THEN 1 ELSE a END)*(1/3) AS v';
    ASSERT (SELECT v = (SELECT w FROM gql.request('RETURN 1/3 AS w') AS r(w numeric))
            AND scale(v)=16383 FROM gql.request(q) AS t(v numeric)),q;
END $declared_average_scale$;
DROP FUNCTION pg_temp.check_average_null_site(text,text,text,integer);

-- §20.9 SR 8 d) iii). Check declared precision and scale on both sides
-- of the SQL limit with typed inputs, including an unselected wider arm.
CREATE FUNCTION pg_temp.bound_average_site(text,gql.parameter[],integer,integer) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_bound_average_site' LANGUAGE C STRICT;
\set VERBOSITY sqlstate
\echo one null product eliminated by AVG
DO $bound_average_scale$
DECLARE
    input_scale int;
    exec_scale int;
    numeric_input numeric;
    item record;
    args gql.parameter[];
    q text;
    form text;
    actual numeric;
    details text;
BEGIN
    FOREACH input_scale IN ARRAY ARRAY[16363,16364,16365,16383,16384] LOOP
        exec_scale := least(16383,input_scale+19);
        numeric_input := ('-1.'||repeat('0',least(input_scale,16383)-1)||'7')::numeric;
        args := ARRAY[
            ROW('large_arg',gql.pack_exact_scalar(numeric_input))::gql.parameter,
            ROW('nil_arg',gql.pack_null_parameter('numeric',least(input_scale,16383)))::gql.parameter,
            ROW('short_arg',gql.pack_exact_scalar(3.1))::gql.parameter,
            ROW('tenth_arg',gql.pack_exact_scalar(0.1))::gql.parameter];
        FOR item IN SELECT * FROM (VALUES
            ('CASE WHEN TRUE THEN $large_arg ELSE $short_arg END',numeric_input,false),
            ('CASE WHEN TRUE THEN $short_arg ELSE $large_arg END',3.1,false),
            ('CASE WHEN FALSE THEN $short_arg ELSE $nil_arg END',NULL::numeric,false),
            ('$nil_arg*$tenth_arg',NULL,true),
            ('CASE WHEN TRUE THEN $short_arg ELSE $large_arg*$tenth_arg END',3.1,true)
        ) AS cases(operand,expected,over_limit)
        WHERE over_limit = (input_scale > 16383) LOOP
            q := format('RETURN AVG(%s) AS v',item.operand);
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
            ASSERT pg_temp.bound_average_site(q,args,input_scale,greatest(input_scale,exec_scale)),q;
            SELECT v INTO STRICT actual FROM gql.request(q,args) AS t(v numeric);
            ASSERT actual IS NOT DISTINCT FROM item.expected AND
                (actual IS NULL OR scale(actual)=exec_scale),q;
            FOREACH form IN ARRAY ARRAY['RETURN (NULL) = AVG(%s) AS v','RETURN AVG(%s) = NULL AS v'] LOOP
                q := format(form,item.operand);
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                    NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
                ASSERT pg_temp.bound_average_site(q,args,input_scale,greatest(input_scale,exec_scale)),q;
                ASSERT (SELECT v IS NULL FROM gql.request(q,args) AS t(v boolean)),q;
            END LOOP;
        END LOOP;
    END LOOP;

    q := 'RETURN AVG($large_arg*$tenth_arg) AS v';
    ASSERT pg_temp.bound_average_site(q,args,16384,16384),q;
    BEGIN
        PERFORM FROM gql.request(q,args) AS t(v numeric);
        RAISE EXCEPTION 'material AVG operand did not report numeric value out of range';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS details = PG_EXCEPTION_DETAIL;
        ASSERT details='Status: error: data exception - numeric value out of range',details;
    END;
    ROLLBACK;
    PERFORM set_config('client_min_messages','warning',true);
    ASSERT (SELECT v IS NULL FROM gql.request('RETURN AVG($nil_arg*$tenth_arg) AS v',args) AS t(v numeric));
END $bound_average_scale$;
\set VERBOSITY default

-- §§20.9 SR 8 d) and 21.2 SR 67. A unit average of one nonnull
-- input keeps its known scale through comparison, including both
-- neighbours of a value halfway to the smallest SQL numeric.
DO $average_peer$
DECLARE
    args constant gql.parameter[] := ARRAY[
        ROW('t',gql.pack_exact_scalar(1e-16383::numeric))::gql.parameter,
        ROW('d',gql.pack_exact_scalar(0.1::numeric))::gql.parameter];
    w constant text := '($t*(1/2))';
    fn text;
    item record;
    form text;
    q text;
    actual numeric;
    detail text;
    saved_level text := current_setting('client_min_messages');
    n int := 0;
BEGIN
    PERFORM set_config('client_min_messages','error',true);
    FOREACH fn IN ARRAY ARRAY['AVG(%s)','AVG(ALL %s)','AVG(DISTINCT %s)'] LOOP
        FOR item IN SELECT * FROM (VALUES
            ('$t*$d',16384),
            (w,17383),
            (w||'*(CASE WHEN TRUE THEN 1 ELSE 2 END)',17383),
            (w||'*(CASE WHEN TRUE THEN 1 ELSE 1/0 END)',18383),
            ('CASE WHEN TRUE THEN '||w||' ELSE $t END',17383),
            ('((1/3)'||repeat('*(1/3)',16)||')',17000)
        ) t(operand,s) LOOP
            FOREACH form IN ARRAY ARRAY['%s','%s=NULL','(NULL)=%s'] LOOP
                q := 'RETURN '||format(form,format(fn,item.operand))||' AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
                ASSERT pg_temp.bound_average_site(q,args,item.s,item.s),q;
                IF form='%s' THEN
                    BEGIN
                        PERFORM FROM gql.request(q,args) t(v numeric);
                        RAISE EXCEPTION 'material average lost a nonzero digit in %',q;
                    EXCEPTION WHEN numeric_value_out_of_range THEN
                        GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                        ASSERT detail='Status: error: data exception - numeric value out of range',detail;
                    END;
                    ROLLBACK;
                    PERFORM set_config('client_min_messages','error',true);
                ELSE
                    ASSERT (SELECT count(*)=1 AND bool_and(v IS NULL) FROM gql.request(q,args) t(v boolean)),q;
                END IF;
                n := n+1;
            END LOOP;
            FOREACH form IN ARRAY ARRAY['%s>0','0<%s','%s<>0','%s<>$t','%s+1-1>0'] LOOP
                q := 'RETURN '||format(form,format(fn,item.operand))||' AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
                ASSERT (SELECT count(*)=1 AND bool_and(v IS TRUE) FROM gql.request(q,args) t(v boolean)),q;
                n := n+1;
            END LOOP;
        END LOOP;
        FOR item IN SELECT * FROM (VALUES
            ('%1$s<$t',true),('%1$s=$t',false),('%1$s=0',false),
            ('%1$s*2=$t',true),('-%1$s<0',true),('%1$s+NULL>0',NULL),
            ('%1$s=SUM(%2$s)',true),('EXISTS { RETURN %1$s>0 AS z }',true)
        ) t(expr,result) LOOP
            q := 'RETURN '||format(item.expr,format(fn,w),w)||' AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
            ASSERT (SELECT count(*)=1 AND bool_and(v IS NOT DISTINCT FROM item.result)
                    FROM gql.request(q,args) t(v boolean)),q;
            n := n+1;
        END LOOP;
        q := 'RETURN '||format(fn,w||'*2')||' AS v';
        ASSERT pg_temp.bound_average_site(q,args,17383,17383),q;
        SELECT v INTO STRICT actual FROM gql.request(q,args) t(v numeric);
        ASSERT actual=1e-16383::numeric AND scale(actual)=16383,q;
        n := n+1;
    END LOOP;
    ASSERT n=171,n;
    PERFORM set_config('client_min_messages',saved_level,true);
END $average_peer$;
DROP FUNCTION pg_temp.bound_average_site(text,gql.parameter[],integer,integer);

-- §§20.9 SR 8 c) and 20.21 SR 2. An outer sign preserves the unit
-- extremum's numeric declaration as well as its value.
DO $signed_unit_extrema$
DECLARE
    item record;
    q text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('MIN(17)',17::numeric),
        ('+MIN(17)',17),
        ('MIN(+17)',17),
        ('-MAX(17)',-17),
        ('MAX(-17)',-17)
    ) AS t(expr,want)
    LOOP
        q := 'RETURN '||item.expr||' AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'type_resolution')),q;
        ASSERT pg_temp.aggregate_site(q,'DECIMAL(131072,0)',false),q;
        ASSERT (SELECT v IS NOT DISTINCT FROM item.want FROM gql.request(q) AS t(v numeric)),q;
    END LOOP;
    q := 'RETURN -MAX(1e0) AS v';
    ASSERT pg_temp.aggregate_site(q,'FLOAT64',false),q;
    ASSERT (SELECT v = -1e0 FROM gql.request(q) AS t(v float8)),q;
    q := 'RETURN +MIN(CAST(NULL AS DECIMAL(9,4))) AS v';
    ASSERT pg_temp.aggregate_site(q,'DECIMAL(9,4)',true),q;
    ASSERT (SELECT v IS NULL FROM gql.request(q) AS t(v numeric)),q;
END $signed_unit_extrema$;

-- §20.9 SR 7. Only a procedure boundary interrupts direct
-- containment (§5.3). Independently, §20.1 SR 7 and CR 4 restrict
-- aggregates inside ordinary value expressions.
DO $count_sites$
DECLARE
    item record;
    q text;
    term text;
BEGIN
    PERFORM gql.request('CREATE GRAPH set_sites ANY');
    PERFORM gql.request('SESSION SET GRAPH set_sites');
    PERFORM gql.request('INSERT (:L {x:1})-[:E]->(:L {x:1}),(:L)');
    FOR item IN SELECT * FROM (VALUES
        ('RETURN COUNT(*) AS v',1,1),
        ('MATCH (n:L) RETURN COUNT(*) AS v',3,1),
        ('MATCH (n:L) RETURN COUNT(*) AS v GROUP BY ()',1,3),
        ('MATCH (n:L) RETURN COUNT(ALL n.x) AS v GROUP BY ()',1,2),
        ('MATCH (n:L) RETURN COUNT(DISTINCT n.x) AS v GROUP BY ()',1,1),
        ('MATCH (n:Missing) RETURN COUNT(*) AS v GROUP BY ()',1,0),
        ('OPTIONAL MATCH (n:Missing) RETURN COUNT(n) AS v',1,0),
        ('ORDER BY COUNT(*) MATCH (:L) ORDER BY COUNT(*) RETURN COUNT(*) AS v',3,1),
        ('ORDER BY COUNT(*) MATCH (n:L) ORDER BY COUNT(*) RETURN COUNT(*) AS v',3,1),
        ('MATCH (n:L) RETURN COUNT(*) AS v GROUP BY () ORDER BY COUNT(*)',1,3)
    ) t(body,rows,want) LOOP
        q := item.body;
        IF q LIKE '%GROUP BY ()%' THEN
            ASSERT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GQ15'),q;
        ELSE
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=
                CASE WHEN strpos(q,'MATCH (n:')>0 THEN ARRAY['GA04@'||strpos(q,'MATCH (n:')]
                     ELSE ARRAY[]::text[] END,q;
        END IF;
        ASSERT pg_temp.aggregate_site('USE set_sites '||q,'INT64',false),q;
        ASSERT (SELECT count(*)=item.rows AND bool_and(v=item.want)
                FROM gql.request(q) t(v bigint)),q;
    END LOOP;
    FOREACH term IN ARRAY ARRAY['COUNT(*)+1=2','(COUNT(*)=1) AND TRUE',
           'CASE WHEN COUNT(*)=1 THEN TRUE END','CASE COUNT(*) WHEN 1 THEN TRUE END',
           'CASE 1 WHEN COUNT(*) THEN TRUE END','COUNT(*) IS NOT NULL',
           'EXISTS { MATCH (x:L) RETURN COUNT(*) AS c }'] LOOP
        q := 'RETURN '||term||' AS v';
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=
            CASE WHEN starts_with(term,'EXISTS ') THEN ARRAY['GA04@'||strpos(q,'MATCH (x:L)')]
                 ELSE ARRAY[]::text[] END,q;
        ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'RETURN (COUNT(*)) AS v','RETURN COALESCE(1,COUNT(*)) AS v',
        'RETURN CASE WHEN FALSE THEN COUNT(*) ELSE 1 END AS v',
        'RETURN CASE WHEN TRUE THEN 1 ELSE COUNT(*) END AS v',
        'RETURN NULLIF(COUNT(*),1) AS v',
        'ORDER BY (COUNT(*)) RETURN 1 AS v',
        'MATCH (n:L) ORDER BY (COUNT(*)) RETURN 1 AS v',
        'RETURN 1 AS v ORDER BY (COUNT(*))',
        'MATCH (n:Missing) WHERE COUNT(*)=1 RETURN 1 AS v',
        'MATCH (n:L WHERE COUNT(*)=1) RETURN 1 AS v',
        'RETURN EXISTS { RETURN (COUNT(*)) AS v } AS hit',
        'RETURN EXISTS { MATCH (n:L) WHERE COUNT(*)=1 RETURN n } AS hit',
        'RETURN EXISTS { (n:L) WHERE COUNT(*)=1 } AS hit',
        'RETURN EXISTS ((n:L) WHERE COUNT(*)=1) AS hit',
        'RETURN COUNT(ALL *) AS v','RETURN COUNT(DISTINCT *) AS v',
        'RETURN COUNT(COUNT(*)) AS v'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) t(v bigint);
            RAISE EXCEPTION 'accepted invalid star in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
END $count_sites$;

DO $aggregate_sites$
DECLARE
    item record;
    q text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('AVG(1)','DECIMAL(131091,19)'),
        ('SUM(1)','DECIMAL(131072,0)'),
        ('SUM(1e0)','FLOAT64'),('AVG(1e0)','FLOAT64'),
        ('MIN(1e0)','FLOAT64'),('MAX(1e0)','FLOAT64')
    ) t(expr,name) LOOP
        q := 'MATCH (n:L) RETURN '||item.expr||' AS v';
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
        ASSERT pg_temp.aggregate_site('USE set_sites '||q,item.name,item.expr NOT LIKE 'M%'),q;
        ASSERT pg_temp.aggregate_site('USE set_sites '||q||' GROUP BY ()',item.name,true),q;
    END LOOP;
END $aggregate_sites$;
-- Optional scalar casts provide narrower source descriptors than the
-- default integer and floating literals. Verify the limits at the site
-- before the SQL receiver can coerce the aggregate result.
DO $set_boundaries$
DECLARE
    q text;
    item record;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('SUM(CAST(1 AS INT32))','INT64'),
        ('SUM(CAST(1 AS INT64))','DECIMAL(131072,0)'),
        ('AVG(CAST(1 AS INT32))','DECIMAL(131091,19)'),
        ('AVG(CAST(1 AS REAL))','FLOAT64'),('SUM(CAST(1 AS REAL))','FLOAT64'),
        ('MIN(CAST(1 AS REAL))','FLOAT32'),('MAX(CAST(1 AS REAL))','FLOAT32'),
        ('MIN(CAST(1 AS DECIMAL(8,3)))','DECIMAL(8,3)'),
        ('MAX(CAST(1 AS DECIMAL(8,3)))','DECIMAL(8,3)'),
        ('SUM(CAST(1 AS DECIMAL(8,3)))','DECIMAL(131075,3)'),
        ('AVG(CAST(1 AS DECIMAL(8,3)))','DECIMAL(131094,22)'),
        ('AVG(CAST(1 AS DECIMAL(16365,16364)))','DECIMAL(147455,16383)'),
        ('SUM(CAST(1 AS DECIMAL(16384,16383)))','DECIMAL(147455,16383)'),
        ('AVG(CAST(1 AS DECIMAL(16384,16383)))','DECIMAL(147455,16383)')
    ) t(expr,name) LOOP
        q := 'MATCH (n:L) RETURN '||item.expr||' AS v GROUP BY ()';
        ASSERT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GA05'),q;
        ASSERT pg_temp.aggregate_site('USE set_sites '||q,item.name,true),q;
    END LOOP;
END $set_boundaries$;

-- §20.9 SR 8 d). The declared numeric type, including the field
-- under a sign or ABS, determines the reduction before any row runs.
DO $reduction_fields$
DECLARE
    item record;
    op text;
    fn text;
    q text;
    target text;
    expected text;
    got numeric;
    want numeric;
    digits integer;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('RETURN ', 'CHAR_LENGTH(''ab'')', 'INT32', 0, 2),
        ('RETURN ', 'CHAR_LENGTH(NULL)', 'INT32', 0, NULL),
        ('RETURN ', '1/2', 'DECIMAL', 1000, 0.5),
        ('RETURN ', 'CASE WHEN TRUE THEN 7 ELSE 1.234 END', 'DECIMAL', 3, 7),
        ('LET r = {z:1.20} RETURN ', 'r.z', 'DECIMAL', 2, 1.2),
        ('LET r TYPED RECORD {z DECIMAL(8,3)} = {z:7} RETURN ', 'r.z', 'DECIMAL', 3, 7),
        ('LET r TYPED RECORD {z FLOAT32} = {z:7} RETURN ', 'r.z', 'FLOAT', 0, 7),
        ('LET a TYPED INT = 7 RETURN ', 'a', 'INT32', 0, 7),
        ('RETURN {z:CHAR_LENGTH(''ab'')} AS r NEXT RETURN ', 'r.z', 'INT32', 0, 2),
        ('RETURN {z:CAST(7 AS INT64)} AS r NEXT RETURN ', 'r.z', 'INT64', 0, 7),
        ('RETURN {z:CAST(NULL AS DECIMAL(8,3))} AS r NEXT RETURN ', 'r.z', 'DECIMAL', 3, NULL),
        ('USE set_sites MATCH (n:Missing) RETURN {z:CHAR_LENGTH(''x'')} AS r NEXT RETURN ',
            'r.z', 'INT32', 0, NULL)
    ) t(prefix,arg,kind,s,value) LOOP
        FOREACH op IN ARRAY ARRAY['%s','+(%s)','-(%s)','ABS(%s)'] LOOP
            FOREACH fn IN ARRAY ARRAY['SUM','AVG'] LOOP
                q := item.prefix||fn||'('||format(op,item.arg)||') AS v';
                IF item.prefix LIKE 'USE %' THEN
                    q := q||' GROUP BY ()';
                END IF;
                digits := item.s + CASE WHEN fn='AVG' THEN 19 ELSE 0 END;
                IF item.kind='FLOAT' THEN
                    expected := 'FLOAT64';
                    target := 'float8';
                ELSIF fn='SUM' AND item.kind='INT32' THEN
                    expected := 'INT64';
                    target := 'bigint';
                ELSE
                    expected := format('DECIMAL(%s,%s)',131072+digits,digits);
                    target := 'numeric';
                END IF;
                ASSERT pg_temp.aggregate_site(q,expected,true),q;
                EXECUTE format('SELECT v::numeric FROM gql.request($1) t(v %s)',target)
                    INTO STRICT got USING q;
                want := CASE WHEN op='-(%s)' THEN -item.value ELSE item.value END;
                ASSERT got IS NOT DISTINCT FROM want AND
                    (got IS NULL OR target<>'numeric' OR scale(got)=digits),q;
            END LOOP;
        END LOOP;
    END LOOP;
    -- Each single-row sum uses the combined scale of both records.
    FOREACH op IN ARRAY ARRAY['%s','+(%s)','-(%s)','ABS(%s)'] LOOP
        q := 'RETURN {z:1.20} AS r UNION ALL RETURN {z:1.345} AS r NEXT RETURN SUM('||
            format(op,'r.z')||') AS v';
        ASSERT pg_temp.aggregate_site(q,'DECIMAL(131075,3)',true),q;
        ASSERT (SELECT count(*)=2 AND bool_and(scale(v)=3) AND
                sum(v)=CASE WHEN op='-(%s)' THEN -2.545 ELSE 2.545 END
                FROM gql.request(q) t(v numeric)),q;
    END LOOP;
    q := 'RETURN {z:1.2} AS r UNION ALL RETURN {z:1.200} AS r NEXT
          RETURN SUM(DISTINCT -r.z) AS v GROUP BY ()';
    ASSERT pg_temp.aggregate_site(q,'DECIMAL(131075,3)',true),q;
    ASSERT (SELECT v=-1.2 AND scale(v)=3 FROM gql.request(q) t(v numeric)),q;

    PERFORM gql.execute_ddl('CREATE GRAPH sum_fields { NODE TYPE N LABEL N { v INT32 } }');
    PERFORM FROM gql.execute('sum_fields','INSERT (:N {v:2147483647}),(:N {v:1})') t(k bigint);
    FOREACH q IN ARRAY ARRAY[
        'USE sum_fields MATCH (n:N) RETURN SUM(n.v) AS v GROUP BY ()',
        'USE sum_fields MATCH (n:N) RETURN n.v AS a NEXT RETURN SUM(a) AS v GROUP BY ()',
        'USE sum_fields MATCH (n:N) RETURN SUM(DISTINCT ABS(n.v)) AS v GROUP BY ()'
    ] LOOP
        ASSERT pg_temp.aggregate_site(q,'INT64',true),q;
        ASSERT (SELECT v=2147483648 FROM gql.request(q) t(v bigint)),q;
    END LOOP;
    PERFORM gql.execute_ddl('DROP GRAPH sum_fields');
END $reduction_fields$;

DROP FUNCTION pg_temp.aggregate_site(text,text,boolean);

-- §20.9 GR 3. A failing operand must be evaluated even for COUNT and
-- even when evaluating a sort key on a single incoming row.
DO $set_overflow$
DECLARE
    fn text;
    q text;
    term text;
    detail text;
    largest numeric := (repeat('9',131072)||'.'||repeat('9',16383))::numeric;
    args gql.parameter[] := ARRAY[ROW('x',gql.pack_exact_scalar(largest))::gql.parameter];
BEGIN
    FOREACH fn IN ARRAY ARRAY['COUNT','MIN','MAX','SUM','AVG'] LOOP
        q := 'RETURN '||fn||'($x+1) IS NULL AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        BEGIN
            PERFORM FROM gql.request(q,args) t(v boolean);
            RAISE EXCEPTION 'missed exact overflow in %',q;
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
            ASSERT detail='Status: error: data exception - numeric value out of range',q;
        END;
        ROLLBACK;
        FOREACH term IN ARRAY ARRAY[fn||'(1e308*1e308)',fn||'(DISTINCT 1e308*1e308)'] LOOP
            FOREACH q IN ARRAY ARRAY[
                'RETURN '||term||' IS NULL AS v',
                'MATCH (n:L) RETURN '||term||' IS NULL AS v',
                'RETURN EXISTS { RETURN '||term||' AS x } AS v',
                'ORDER BY '||term||' RETURN TRUE AS v',
                'MATCH (n:L) RETURN COUNT(*)=1 AS v ORDER BY '||term
            ] LOOP
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=
                    CASE WHEN starts_with(q,'MATCH (n:L) RETURN COUNT(*)') THEN
                        ARRAY['GQ14@'||strpos(q,term),'GF20@'||strpos(q,term)]
                    ELSE ARRAY[]::text[] END||
                    CASE WHEN starts_with(q,'MATCH ') THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,q;
                BEGIN
                    PERFORM FROM gql.request(q) t(v boolean);
                    RAISE EXCEPTION 'missed overflowing operand in %',q;
                EXCEPTION WHEN numeric_value_out_of_range THEN
                    GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                    ASSERT detail='Status: error: data exception - numeric value out of range',q;
                END;
                ROLLBACK;
            END LOOP;
            q := 'MATCH (n:Missing) RETURN '||term||' IS NULL AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(v boolean)),q;
        END LOOP;
    END LOOP;
END $set_overflow$;

-- §20.9 GR 7. A mandatory RETURN sees the current binding on a
-- unit table. DISTINCT cannot change its only material input.
DO $aggregate_endpoints$
DECLARE
    q text;
    qual text;
    r record;
    largest numeric := (repeat('9',131072)||'.'||repeat('9',16383))::numeric;
    tiny numeric := ('0.'||repeat('0',16382)||'1')::numeric;
    args gql.parameter[] := ARRAY[
        ROW('x',gql.pack_exact_scalar(largest))::gql.parameter,
        ROW('y',gql.pack_exact_scalar(tiny))::gql.parameter];
BEGIN
    FOREACH qual IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
        q := format('RETURN SUM(%1$s$x) AS a,AVG(%1$s$x) AS b,
            MIN(%1$s$y) AS c,MAX(%1$s$y) AS d,COUNT(%1$s$x) AS e,
            AVG(%1$s$y) AS f,SUM(%1$s$y) AS g',qual);
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        SELECT * INTO STRICT r FROM gql.request(q,args)
            t(a numeric,b numeric,c numeric,d numeric,e bigint,f numeric,g numeric);
        ASSERT r.a=largest AND r.b=largest AND r.c=tiny AND r.d=tiny AND r.e=1
           AND r.f=tiny AND r.g=tiny AND scale(r.b)=16383 AND scale(r.f)=16383,q;
        q := format('RETURN MIN(%1$s5e-324) AS a,MAX(%1$s1.7976931348623157e308) AS b,
            AVG(%1$s5e-324) AS c,SUM(%1$s1.7976931348623157e308) AS d',qual);
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        SELECT * INTO STRICT r FROM gql.request(q) t(a float8,b float8,c float8,d float8);
        ASSERT r.a='5e-324'::float8 AND r.b='1.7976931348623157e308'::float8
           AND r.a=r.c AND r.b=r.d,q;
    END LOOP;
END $aggregate_endpoints$;

-- The unit's extremum must retain the actual property frame, including
-- its dynamic tag. A null input leaves no surviving operand.
DO $unit_domains$
DECLARE
    q text;
BEGIN
    PERFORM gql.request($q$INSERT (:P {v:1}),(:P {v:1e0}),(:P {v:'a\u0000b'}),(:P {v:TRUE})$q$);
    PERFORM gql.request($q$INSERT (:P)$q$);
    q := 'MATCH (n:P) RETURN n.v AS x,MIN(n.v) AS lo,MAX(DISTINCT n.v) AS hi';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
    ASSERT (SELECT count(*)=5 AND count(x)=4 AND
                bool_and(gql.property_scalar_send(lo) IS NOT DISTINCT FROM gql.property_scalar_send(x)
                     AND gql.property_scalar_send(hi) IS NOT DISTINCT FROM gql.property_scalar_send(x))
          FROM gql.request(q) t(x gql.property_scalar,lo gql.property_scalar,hi gql.property_scalar)),q;
    q := 'MATCH (n:L)-[e:E]->() RETURN MIN(n)=n AS a,MAX(n)=n AS b,MIN(e)=e AS c,MAX(e)=e AS d';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
    ASSERT (SELECT a AND b AND c AND d FROM gql.request(q) t(a boolean,b boolean,c boolean,d boolean)),q;
    q := 'OPTIONAL MATCH (n)-[e:Missing]->() RETURN MIN(n) IS NULL AS a,MAX(e) IS NULL AS b';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@10'],q;
    ASSERT (SELECT a AND b FROM gql.request(q) t(a boolean,b boolean)),q;
END $unit_domains$;

-- §20.9 GR 5. A DISTINCT key does not remove NULL before its diagnostic.
-- Each set function sees one absent property. Test one warning per row,
-- two separate occurrences, and no warning for an unreachable expression.
SET client_min_messages = warning;
\set VERBOSITY sqlstate
\echo five per-row nulls
DO $set_warning_units$
DECLARE
    q text;
BEGIN
    q := 'MATCH (n:L) RETURN COUNT(n.x) AS c,COUNT(DISTINCT n.x) AS d,
          MIN(n.x) AS lo,MAX(DISTINCT n.x) AS hi,COUNT(ALL n.x) AS a ORDER BY c';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
    ASSERT (SELECT array_agg(c)=ARRAY[0,1,1]::bigint[] AND bool_and(c=d AND d=a AND
                   (lo IS NULL)=(c=0) AND (hi IS NULL)=(c=0))
          FROM gql.request(q) t(c bigint,d bigint,lo gql.property_scalar,hi gql.property_scalar,a bigint));
END $set_warning_units$;
\echo two numeric reductions
DO $set_warning_numeric$
BEGIN
    ASSERT (SELECT count(v)=2 AND count(w)=2 FROM gql.request(
        'MATCH (n:L) RETURN SUM(CASE WHEN n.x IS NOT NULL THEN 1 END) AS v,
         AVG(CASE WHEN n.x IS NOT NULL THEN 1 END) AS w') t(v numeric,w numeric));
END $set_warning_numeric$;
\echo four eliminated operands including distinct
DO $set_warnings$
DECLARE
    r record;
BEGIN
    SELECT * INTO STRICT r FROM gql.request('MATCH (n:L) RETURN
        COUNT(n.x) AS c,COUNT(DISTINCT n.x) AS d,MIN(n.x) AS lo,MAX(DISTINCT n.x) AS hi GROUP BY ()')
        t(c bigint,d bigint,lo gql.property_scalar,hi gql.property_scalar);
    ASSERT r.c=2 AND r.d=1 AND r.lo IS NOT NULL AND r.hi IS NOT NULL;
    ASSERT (SELECT count(*)=3 AND bool_and(v) FROM gql.request(
        'MATCH (n:L) RETURN CASE WHEN TRUE THEN TRUE WHEN COUNT(n.x)=0 THEN FALSE END AS v') t(v boolean));
END $set_warnings$;
\echo three incoming rows and one aggregate
DO $set_warning_rows$
BEGIN
    ASSERT (SELECT v=0 FROM gql.request(
        'MATCH (n:L) RETURN COUNT(DISTINCT n.missing) AS v GROUP BY ()') t(v bigint));
END $set_warning_rows$;
\echo one optional fallback and one nested result
DO $set_warning_nested$
BEGIN
    ASSERT (SELECT v FROM gql.request(
        'OPTIONAL MATCH (n:Missing) RETURN MIN(n) IS NULL AS v') t(v boolean));
    ASSERT (SELECT v FROM gql.request(
        'RETURN EXISTS { MATCH (n:L) RETURN COUNT(n.x) AS k } AS v') t(v boolean));
END $set_warning_nested$;
\echo two occurrences of the same aggregate
DO $set_warn_twice$
BEGIN
    ASSERT (SELECT count(*)=3 AND bool_and(v=w) FROM gql.request(
        'MATCH (n:L) RETURN COUNT(n.x) AS v,COUNT(n.x) AS w') t(v bigint,w bigint));
END $set_warn_twice$;
\echo one sort key and one evaluation inside a Boolean expression
DO $set_warn_sort$
BEGIN
    ASSERT (SELECT count(*)=3 FROM gql.request(
        'MATCH (n:L) ORDER BY COUNT(n.x) RETURN TRUE AS v') t(v boolean));
    ASSERT (SELECT count(*)=3 AND bool_and(v) FROM gql.request(
        'MATCH (n:L) RETURN (COUNT(n.x)=1 OR n.x IS NULL) AS v') t(v boolean));
END $set_warn_sort$;
\echo one selected branch of a shared CASE
DO $set_warn_shared$
DECLARE
    q text;
BEGIN
    q := 'MATCH (n:L) RETURN CASE '||repeat('WHEN FALSE THEN TRUE ',520)||
         'WHEN COUNT(n.x)=0 THEN TRUE ELSE FALSE END AS v';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
    ASSERT (SELECT count(*)=3 AND count(*) FILTER (WHERE v)=1 FROM gql.request(q) t(v boolean)),q;
END $set_warn_shared$;

-- §§20.7 GR 2 and 20.9 GR 5. Only the reached CASE result runs its
-- child query, whose independent RETURN can eliminate a NULL operand.
CREATE FUNCTION pg_temp.check_case_unit_result(q text) RETURNS boolean
LANGUAGE plpgsql AS $check$
BEGIN
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=
        ARRAY['GA04@'||strpos(q,'MATCH (n:Probe)')],q;
    ASSERT (SELECT count(*)=3
        AND count(*) FILTER (WHERE selected_branch AND supplied_value AND v IS TRUE)=1
        AND count(*) FILTER (WHERE selected_branch AND NOT supplied_value AND v IS TRUE)=1
        AND count(*) FILTER (WHERE NOT selected_branch AND NOT supplied_value AND v IS FALSE)=1
        FROM gql.request(q) t(selected_branch boolean,supplied_value boolean,v boolean)),q;
    RETURN true;
END $check$;
DO $case_unit_setup$
BEGIN
    PERFORM gql.request('CREATE GRAPH case_unit_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH case_unit_probe');
    PERFORM gql.request('INSERT (:Probe {take:TRUE,present:TRUE}),
        (:Probe {take:TRUE}),(:Probe {take:FALSE})');
END $case_unit_setup$;
\echo one null elimination in the selected simple CASE result
DO $simple_case_unit_result$
BEGIN
    ASSERT pg_temp.check_case_unit_result($gql$
        MATCH (n:Probe)
        RETURN n.take IS TRUE AS selected_branch,n.present IS TRUE AS supplied_value,
            CASE n.take WHEN TRUE THEN
                EXISTS { RETURN MIN(CASE WHEN n.present IS TRUE THEN FALSE END) AS x }
                ELSE FALSE END AS v
    $gql$);
END $simple_case_unit_result$;
\echo one null elimination in the selected searched CASE result
DO $searched_case_unit_result$
BEGIN
    ASSERT pg_temp.check_case_unit_result($gql$
        MATCH (n:Probe)
        RETURN n.take IS TRUE AS selected_branch,n.present IS TRUE AS supplied_value,
            CASE WHEN n.take=TRUE THEN
                EXISTS { RETURN MIN(CASE WHEN n.present IS TRUE THEN FALSE END) AS x }
                ELSE FALSE END AS v
    $gql$);
    PERFORM gql.request('DROP GRAPH case_unit_probe SESSION CLOSE');
END $searched_case_unit_result$;
\set VERBOSITY default
SET client_min_messages = error;

SELECT gql.request('SESSION SET GRAPH type_resolution');
SELECT gql.request('DROP GRAPH set_sites');

-- §19.3 and §4.4.4. The same local identifier in another graph
-- denotes a different element. OPTIONAL supplies an absent reference.
DO $exists_graph_reference$
BEGIN
    PERFORM gql.request('CREATE GRAPH ref_left ANY CREATE GRAPH ref_right ANY');
    PERFORM gql.request('USE ref_left INSERT (:Cross {k:1})-[:CrossEdge]->(:Cross {k:2})');
    PERFORM gql.request('USE ref_right INSERT (:Cross {k:1})-[:CrossEdge]->(:Cross {k:2})');
    PERFORM gql.request('SESSION SET GRAPH ref_left');

    ASSERT (SELECT count(*)=2 AND bool_and(eq_current AND NOT eq_other AND ne_other)
        FROM gql.request('MATCH (n:Cross) RETURN
            EXISTS { USE CURRENT_GRAPH MATCH (m:Cross) WHERE m=n RETURN TRUE AS ok } AS eq_current,
            EXISTS { USE ref_right { MATCH (m:Cross)
                WHERE GRAPH_ID(m)=GRAPH_ID(n) AND m=n RETURN TRUE AS ok } } AS eq_other,
            EXISTS { USE ref_right { MATCH (m:Cross)
                WHERE GRAPH_ID(m)=GRAPH_ID(n) AND m<>n RETURN TRUE AS ok } } AS ne_other')
        t(eq_current bool,eq_other bool,ne_other bool));
    ASSERT (SELECT count(*)=1 AND bool_and(eq_current AND NOT eq_other AND ne_other)
        FROM gql.request('MATCH ()-[e:CrossEdge]->() RETURN
            EXISTS { USE CURRENT_GRAPH MATCH ()-[r:CrossEdge]->()
                WHERE r=e RETURN TRUE AS ok } AS eq_current,
            EXISTS { USE ref_right MATCH ()-[r:CrossEdge]->()
                WHERE GRAPH_ID(r)=GRAPH_ID(e) AND r=e RETURN TRUE AS ok } AS eq_other,
            EXISTS { USE ref_right MATCH ()-[r:CrossEdge]->()
                WHERE GRAPH_ID(r)=GRAPH_ID(e) AND r<>e RETURN TRUE AS ok } AS ne_other')
        t(eq_current bool,eq_other bool,ne_other bool));
    ASSERT (SELECT NOT eq_other AND NOT ne_other FROM gql.request(
        'OPTIONAL MATCH (n:Missing) RETURN
            EXISTS { USE ref_right MATCH (m:Cross) WHERE m=n RETURN TRUE AS ok } AS eq_other,
            EXISTS { USE ref_right MATCH (m:Cross) WHERE m<>n RETURN TRUE AS ok } AS ne_other')
        t(eq_other bool,ne_other bool));

    PERFORM gql.request('SESSION SET GRAPH type_resolution');
    ASSERT (SELECT count(*)=2 AND bool_and(NOT eq_other AND ne_other AND left_other)
        FROM gql.request('USE ref_left MATCH (n:Cross) RETURN
            EXISTS { USE ref_right { MATCH (m:Cross) WHERE GRAPH_ID(m)=GRAPH_ID(n)
                AND CASE WHEN m=n THEN TRUE ELSE FALSE END RETURN TRUE AS yes } } AS eq_other,
            EXISTS { USE ref_right { MATCH (m:Cross) WHERE GRAPH_ID(m)=GRAPH_ID(n)
                AND CASE WHEN m<>n THEN TRUE ELSE FALSE END RETURN TRUE AS yes } } AS ne_other,
            EXISTS { USE ref_right { MATCH (m:Cross) WHERE GRAPH_ID(m)=GRAPH_ID(n)
                AND NULLIF(m,n) IS NOT NULL RETURN TRUE AS yes } } AS left_other')
        t(eq_other bool,ne_other bool,left_other bool));
    ASSERT (SELECT count(*)=1 AND bool_and(ne_other AND left_other)
        FROM gql.request('USE ref_left MATCH ()-[e:CrossEdge]->() RETURN
            EXISTS { USE ref_right MATCH ()-[r:CrossEdge]->() WHERE GRAPH_ID(r)=GRAPH_ID(e)
                AND CASE WHEN r<>e THEN TRUE ELSE FALSE END RETURN TRUE AS yes } AS ne_other,
            EXISTS { USE ref_right MATCH ()-[r:CrossEdge]->() WHERE GRAPH_ID(r)=GRAPH_ID(e)
                AND NULLIF(r,e) IS NOT NULL RETURN TRUE AS yes } AS left_other')
        t(ne_other bool,left_other bool));

    ASSERT (SELECT count(*)=2 AND bool_and(NOT eq_other AND first_match AND typed_other AND computed)
        FROM gql.request('USE ref_left MATCH (n:Cross) RETURN
            EXISTS { USE ref_right { MATCH (m:Cross) WHERE GRAPH_ID(m)=GRAPH_ID(n)
                AND CASE m WHEN n THEN TRUE ELSE FALSE END RETURN TRUE AS yes } } AS eq_other,
            EXISTS { USE ref_right { MATCH (m:Cross) WHERE GRAPH_ID(m)=GRAPH_ID(n)
                AND CASE m WHEN n THEN FALSE WHEN IS NULL,m THEN TRUE WHEN <> n THEN FALSE ELSE FALSE END
                RETURN TRUE AS yes } } AS first_match,
            EXISTS { USE ref_right { MATCH (m:Cross) WHERE GRAPH_ID(m)=GRAPH_ID(n)
                AND CASE m WHEN n THEN FALSE
                    WHEN IS TYPED NODE LABEL Cross {k STRING} THEN FALSE
                    WHEN IS TYPED NODE LABEL Cross {k INT} THEN TRUE ELSE FALSE END
                RETURN TRUE AS yes } } AS typed_other,
            EXISTS { USE ref_right MATCH (m:Cross) WHERE GRAPH_ID(m)=GRAPH_ID(n)
                AND CASE COALESCE(m,m) WHEN COALESCE(n,n) THEN FALSE WHEN m THEN TRUE ELSE FALSE END
                RETURN TRUE AS yes } AS computed')
        t(eq_other bool,first_match bool,typed_other bool,computed bool));
    ASSERT (SELECT count(*)=1 AND bool_and(eq_current AND ne_other)
        FROM gql.request('USE ref_left MATCH ()-[e:CrossEdge]->() RETURN
            EXISTS { USE CURRENT_GRAPH MATCH ()-[r:CrossEdge]->()
                WHERE CASE r WHEN e THEN TRUE ELSE FALSE END RETURN TRUE AS yes } AS eq_current,
            EXISTS { USE ref_right MATCH ()-[r:CrossEdge]->() WHERE GRAPH_ID(r)=GRAPH_ID(e)
                AND CASE r WHEN e THEN FALSE WHEN <> e THEN TRUE ELSE FALSE END RETURN TRUE AS yes } AS ne_other')
        t(eq_current bool,ne_other bool));
    ASSERT (SELECT NOT matched AND missing FROM gql.request(
        'USE ref_left OPTIONAL MATCH (n:Missing) RETURN
            EXISTS { USE ref_right MATCH (m:Cross)
                WHERE CASE n WHEN m THEN TRUE WHEN <> m THEN TRUE ELSE FALSE END RETURN TRUE AS yes } AS matched,
            EXISTS { USE ref_right MATCH (m:Cross)
                WHERE CASE n WHEN m THEN FALSE WHEN IS NULL THEN TRUE ELSE FALSE END RETURN TRUE AS yes } AS missing')
        t(matched bool,missing bool));

    ASSERT (SELECT count(*)=2 AND bool_and(chosen AND NOT other_graph AND searched AND simple_case)
        FROM gql.request('USE ref_left MATCH (n:Cross) RETURN
            EXISTS { USE ref_right MATCH (m:Cross) WHERE GRAPH_ID(m)=GRAPH_ID(n)
                AND COALESCE(m,n)=m RETURN TRUE AS yes } AS chosen,
            EXISTS { USE ref_right MATCH (m:Cross) WHERE GRAPH_ID(m)=GRAPH_ID(n)
                AND COALESCE(m,n)=n RETURN TRUE AS yes } AS other_graph,
            EXISTS { USE ref_right MATCH (m:Cross) WHERE GRAPH_ID(m)=GRAPH_ID(n)
                AND CASE WHEN TRUE THEN m ELSE n END=m RETURN TRUE AS yes } AS searched,
            EXISTS { USE ref_right MATCH (m:Cross) WHERE GRAPH_ID(m)=GRAPH_ID(n)
                AND CASE NULLIF(COALESCE(m,n),n) WHEN m THEN TRUE ELSE FALSE END
                RETURN TRUE AS yes } AS simple_case')
        t(chosen bool,other_graph bool,searched bool,simple_case bool));
    ASSERT (SELECT count(*)=2 AND bool_and(fallback AND NOT missing)
        FROM gql.request('USE ref_left MATCH (n:Cross) RETURN
            EXISTS { USE ref_right OPTIONAL MATCH (m:Missing) FILTER COALESCE(m,n)=n
                RETURN TRUE AS yes } AS fallback,
            EXISTS { USE ref_right OPTIONAL MATCH (m:Missing) FILTER COALESCE(m,n)=m
                RETURN TRUE AS yes } AS missing')
        t(fallback bool,missing bool));
    ASSERT (SELECT count(*)=1 AND bool_and(edge_comparison)
        FROM gql.request('USE ref_left MATCH ()-[e:CrossEdge]->() RETURN
            EXISTS { USE ref_right MATCH ()-[r:CrossEdge]->() WHERE GRAPH_ID(r)=GRAPH_ID(e)
                AND CASE COALESCE(r,e) WHEN e THEN FALSE WHEN r THEN TRUE ELSE FALSE END
                RETURN TRUE AS yes } AS edge_comparison')
        t(edge_comparison bool));
    ASSERT (SELECT count(*)=2 AND bool_and((less_than <> greater_than) AND less_than=at_most
        AND greater_than=at_least AND greater_than=reverse_less AND less_than=simple_less)
        FROM gql.request('USE ref_left MATCH (n:Cross) RETURN
            EXISTS { USE ref_right MATCH (m:Cross) WHERE GRAPH_ID(m)=GRAPH_ID(n)
                AND m<n RETURN TRUE AS yes } AS lt,
            EXISTS { USE ref_right MATCH (m:Cross) WHERE GRAPH_ID(m)=GRAPH_ID(n)
                AND m>n RETURN TRUE AS yes } AS gt,
            EXISTS { USE ref_right MATCH (m:Cross) WHERE GRAPH_ID(m)=GRAPH_ID(n)
                AND COALESCE(m,n)<=n RETURN TRUE AS yes } AS le,
            EXISTS { USE ref_right MATCH (m:Cross) WHERE GRAPH_ID(m)=GRAPH_ID(n)
                AND COALESCE(m,n)>=n RETURN TRUE AS yes } AS ge,
            EXISTS { USE ref_right MATCH (m:Cross) WHERE GRAPH_ID(m)=GRAPH_ID(n)
                AND n<m RETURN TRUE AS yes } AS reverse_lt,
            EXISTS { USE ref_right MATCH (m:Cross) WHERE GRAPH_ID(m)=GRAPH_ID(n)
                AND CASE COALESCE(m,n) WHEN < n THEN TRUE ELSE FALSE END
                RETURN TRUE AS yes } AS simple_lt')
        t(less_than bool,greater_than bool,at_most bool,at_least bool,reverse_less bool,simple_less bool));
    PERFORM gql.request('DROP GRAPH ref_left DROP GRAPH ref_right');
END $exists_graph_reference$;

-- §§19.3 GR 3 d), 20.28 GR 5 d). Compare time displacement before
-- discarding the original clock and offset from the comparison key.
\echo checked zoned time scalar comparisons
DO $zoned_time_scalars$
DECLARE
    zone_name text;
    literals constant text := $gql$RETURN
        ZONED TIME '12:00:00.000001+01:00' = ZONED TIME '11:00:00.000001+00:00' AS equal_offset,
        ZONED TIME '12:00:00.000001+01:00' <> ZONED TIME '11:00:00.000001+00:00' AS not_equal_offset,
        ZONED TIME '23:00:00+14:00' < ZONED TIME '11:00:00+00:00' AS earlier,
        ZONED TIME '23:30:00-01:00' = ZONED TIME '00:30:00+00:00' AS wraps,
        ZONED TIME '00:30:00+00:00' < ZONED TIME '23:30:00-01:00' AS day_forward,
        ZONED TIME '00:15:00+00:30' < ZONED TIME '00:00:00+00:00' AS negative_coordinate,
        ZONED TIME '12:00:00.000001+01:00' AS retained
    $gql$;
    fields constant text := $gql$
        LET rec={clock_val:ZONED TIME '12:00:00.000001+01:00', nil_tm:CAST(NULL AS ZONED TIME)}
        RETURN rec.clock_val = ZONED TIME '11:00:00.000001+00:00' AS equal_field,
            ZONED TIME '11:00:00.000001+00:00' <> rec.clock_val AS not_equal_field,
            rec.clock_val < ZONED TIME '11:00:00.000002+00:00' AS earlier_field,
            rec.nil_tm = rec.clock_val AS null_eq,
            rec.clock_val <> rec.nil_tm AS null_ne,
            rec.nil_tm < rec.clock_val AS null_lt,
            rec AS image
    $gql$;
BEGIN
    FOREACH zone_name IN ARRAY ARRAY['UTC','America/St_Johns'] LOOP
        PERFORM set_config('TimeZone',zone_name,true);
        ASSERT (SELECT equal_offset AND NOT not_equal_offset AND earlier AND NOT wraps
                AND day_forward AND negative_coordinate AND EXTRACT(TIMEZONE FROM retained)=3600
            FROM gql.request(literals) r(equal_offset boolean,not_equal_offset boolean,
                earlier boolean,wraps boolean,day_forward boolean,negative_coordinate boolean,retained timetz)),
            zone_name;
        ASSERT (SELECT equal_field AND NOT not_equal_field AND earlier_field
                AND null_eq IS NULL AND null_ne IS NULL AND null_lt IS NULL
                AND image='{"clock_val":"12:00:00.000001+01:00","nil_tm":null}'::jsonb
            FROM gql.request(fields) r(equal_field boolean,not_equal_field boolean,earlier_field boolean,
                null_eq boolean,null_ne boolean,null_lt boolean,image jsonb)),
            zone_name;
    END LOOP;
END $zoned_time_scalars$;

SELECT gql.request('SESSION CLOSE');
SELECT gql.request('DROP GRAPH type_resolution');
DROP EXTENSION pg_gql;
SELECT 'type resolution checked';
