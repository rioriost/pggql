-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;

-- Check the types themselves, including static and dynamic alternatives
-- that are indistinguishable after JSONB projection.
CREATE FUNCTION pg_temp.check_types(boolean) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_type_resolution' LANGUAGE C STRICT;
DO $$
BEGIN
    ASSERT pg_temp.check_types(false);
    BEGIN
        PERFORM pg_temp.check_types(true);
        RAISE EXCEPTION 'inconsistent pairs were ordered';
    EXCEPTION WHEN feature_not_supported THEN
        ASSERT SQLERRM LIKE '%no consistent pairwise precedence order%';
    END;
END $$;
DROP FUNCTION pg_temp.check_types(boolean);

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
        ('COALESCE(1,TRUE,2e0) IS TYPED FLOAT'),
        ('CASE WHEN TRUE THEN 1 WHEN FALSE THEN 2e0 ELSE COALESCE(2,TRUE) END IS TYPED FLOAT'),
        ('CASE WHEN TRUE THEN 1 WHEN FALSE THEN 2e0 ELSE COALESCE(2,TRUE) END IS NOT TYPED INT'),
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
        ('COALESCE(1,TRUE,2.00)','1.00'),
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
    END LOOP;
END $$;

-- A dynamic property does not erase the promotions between static members.
SELECT gql.request('CREATE GRAPH type_resolution ANY');
SELECT gql.request('SESSION SET GRAPH type_resolution');
WITH ids AS (INSERT INTO type_resolution._ids(kind) VALUES ('n') RETURNING id)
INSERT INTO type_resolution.nodes(id, labels, properties)
SELECT id, ARRAY['X'], gql.pack_property_map(ARRAY['i','f','s','b'], ARRAY[
    gql.pack_property_scalar(7), gql.pack_property_scalar(1::float8),
    gql.pack_property_scalar(decode('6162','hex')), gql.pack_property_scalar(true)]) FROM ids;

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
SELECT gql.request('SESSION CLOSE');
SELECT gql.request('DROP GRAPH type_resolution');
DROP EXTENSION pg_gql;
SELECT 'type resolution checked';
