-- SPDX-License-Identifier: MIT
\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;

-- Use both property formats. Never compare projected JSON to infer FLOAT.
DO $$
BEGIN
    PERFORM gql.execute_ddl('CREATE GRAPH flow_old ANY');
    PERFORM gql.request('USE flow_old INSERT (:X {i:1}),(:X {i:2})');
    PERFORM gql.request('CREATE GRAPH flow_map ANY');
    PERFORM gql.request($q$USE flow_map INSERT (:X {i:1,f:1e0,s:'a'}),(:X {i:2,f:2e0,s:'b'})$q$);
    PERFORM gql.execute_ddl('CREATE GRAPH flow_closed {
        NODE TYPE Person LABEL Person {i INT, s STRING}, NODE TYPE City LABEL City {s STRING},
        DIRECTED EDGE TYPE Born LABEL Born {i INT} CONNECTING (Person TO City) }');
    PERFORM gql.request($q$USE flow_closed INSERT (:Person {i:1,s:'a'})-[:Born {i:2}]->(:City {s:'b'})$q$);
END $$;

-- GG02 / GD01. Closed JSONB declarations are store destinations. The
-- native GG01 property domain and SQL CHECK constraints are separate.
-- §4.6.2 D5. Preserve the initial rows across rollbacks, but inspect
-- failed assignments before ending their transactions.
DO $closed_numeric_writes$
DECLARE
    q text;
    detail text;
    r record;
    a jsonb;
    b jsonb;
    e jsonb;
    args gql.parameter[] := ARRAY[
        ROW('x',gql.pack_exact_scalar(1.000000059604644775390625000001))::gql.parameter,
        ROW('f',gql.pack_property_scalar(0.1::float8))::gql.parameter];
    rounded float8 := 1.00000011920928955078125;
    tail numeric := 1.000000059604644775390625000001;
BEGIN
    PERFORM gql.request('CREATE GRAPH prices {
        NODE TYPE A LABEL A { f FLOAT32, d DECIMAL(4,2), x DECIMAL(33,30), g FLOAT, s STRING },
        NODE TYPE B LABEL B { f FLOAT32, d DECIMAL(4,2), z DECIMAL(5,3) },
        DIRECTED EDGE TYPE R LABEL R { f FLOAT32, d DECIMAL(4,2) } CONNECTING (A TO B) }');
    PERFORM gql.request('SESSION SET GRAPH prices');
    -- The exact value lies just above a FLOAT32 midpoint. Converting to
    -- binary64 first would lose its last digit and round to 1 instead.
    PERFORM gql.request($sql$INSERT
        (:A {f:1.000000059604644775390625000001,d:1,x:$x,g:$f,s:'tag'})
        -[:R {f:$x,d:2.5000}]->(:B {f:0.1,d:3,z:1.5})$sql$,args);
    SELECT properties INTO STRICT a FROM prices.nodes WHERE labels=ARRAY['A'];
    SELECT properties INTO STRICT b FROM prices.nodes WHERE labels=ARRAY['B'];
    SELECT properties INTO STRICT e FROM prices.edges;
    ASSERT (a->>'f')::float8=rounded AND (a->>'x')::numeric=tail AND a->>'s'='tag';
    ASSERT a->>'d'='1.00' AND b->>'d'='3.00' AND b->>'z'='1.500';
    ASSERT (b->>'f')::float8=0.1::float4::float8;
    ASSERT (e->>'f')::float8=rounded AND e->>'d'='2.50';
    -- Assignments read the previous row images, including across targets.
    PERFORM gql.request('MATCH (a:A)-[e:R]->(b:B) SET
        a.d=e.d, e.d=b.z, b.z=a.d, b.f=a.x, e.f=CASE WHEN TRUE THEN a.x ELSE 0 END, a.f=b.d');
    SELECT properties INTO STRICT a FROM prices.nodes WHERE labels=ARRAY['A'];
    SELECT properties INTO STRICT b FROM prices.nodes WHERE labels=ARRAY['B'];
    SELECT properties INTO STRICT e FROM prices.edges;
    ASSERT a->>'d'='2.50' AND e->>'d'='1.50' AND b->>'z'='1.000';
    ASSERT (a->>'f')::float8=3 AND (b->>'f')::float8=rounded AND (e->>'f')::float8=rounded;
    -- Single-target and replacement updates must use the same conversion.
    PERFORM gql.request('MATCH (a:A) SET a.f=COALESCE(a.x,0), a.d=1/4');
    PERFORM gql.request('MATCH ()-[e:R]->() SET e={f:$x,d:1.2}',args);
    SELECT properties INTO STRICT a FROM prices.nodes WHERE labels=ARRAY['A'];
    SELECT properties INTO STRICT e FROM prices.edges;
    ASSERT (a->>'f')::float8=rounded AND a->>'d'='0.25';
    ASSERT (e->>'f')::float8=rounded AND e->>'d'='1.20';
    COMMIT;
    -- The GQL type of g is FLOAT. Its JSON spelling 0.1 cannot be used
    -- as the exact source for DECIMAL(4,2). A failure in a later element
    -- must leave all earlier edits, inserts and reserved IDs untouched.
    FOREACH q IN ARRAY ARRAY[
        'MATCH (a:A) SET a.d=a.g',
        'MATCH (a:A)-[e:R]->{1,1}(b:B) SET a.d=MAX(e.f)',
        'MATCH (a:A) SET a.d=$f',
        'MATCH (a:A) SET a.d=1.001',
        'MATCH (a:A) SET a.f=3.5e38',
        'MATCH (a:A)-[e:R]->(b:B) SET a.d=4, b.z=2, e.d=100',
        'MATCH (a:A)-[e:R]->(b:B) SET a.d=4, e.f=$x, b.z=0.0001',
        'MATCH (a:A) INSERT (:B {f:a.x,d:a.g})',
        'INSERT (:A {d:3})-[:R {d:-100}]->(:B {d:4})',
        'INSERT (:B {f:1e-50})'
    ] LOOP
        BEGIN
            PERFORM gql.request(q,args);
            RAISE EXCEPTION 'lossy assignment succeeded: %',q;
        EXCEPTION WHEN SQLSTATE '22003' THEN
            GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
            ASSERT detail='Status: error: data exception - numeric value out of range',q;
        END;
        ASSERT (SELECT count(*)=3 FROM prices._ids),q;
        ASSERT (SELECT properties::text=a::text FROM prices.nodes WHERE labels=ARRAY['A']),q;
        ASSERT (SELECT properties::text=b::text FROM prices.nodes WHERE labels=ARRAY['B']),q;
        ASSERT (SELECT properties::text=e::text FROM prices.edges),q;
        ROLLBACK;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'MATCH (a:A)-[e:R]->{1,1}(b:B) SET a.d=e.d',
        'MATCH (a:A) WHERE GRAPH_ID(a)=999 SET a.f=CASE WHEN TRUE THEN 1 ELSE a.s END',
        'MATCH (a:A) WHERE GRAPH_ID(a)=999 SET a.f=a.s',
        'MATCH (a:A) WHERE GRAPH_ID(a)=999 SET a.d=TRUE'
    ] LOOP
        BEGIN
            PERFORM gql.request(q);
            RAISE EXCEPTION 'incompatible assignment type accepted: %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    PERFORM gql.request('MATCH (a:A) INSERT (:B {f:a.x,d:a.d,z:a.d+1})');
    SELECT properties INTO STRICT r FROM prices.nodes WHERE labels=ARRAY['B'] AND properties->>'d'='0.25';
    ASSERT (r.properties->>'f')::float8=rounded AND r.properties->>'z'='1.250';
    -- The same source domain applies to a group member. Even when
    -- loaded through SQL the member is FLOAT32, not exact decimal 0.1.
    UPDATE prices.edges SET properties=jsonb_set(properties,'{f}','0.1');
    PERFORM gql.request('MATCH (a:A)-[e:R]->{1,1}(b:B) SET a.x=MAX(e.f), a.f=MAX(e.d)');
    ASSERT (SELECT (properties->>'x')::numeric=0.100000001490116119384765625
            AND (properties->>'f')::float8=1.2::float4::float8 FROM prices.nodes WHERE labels=ARRAY['A']);
    PERFORM gql.request('MATCH (a:A)-[e:R]->{1,1}(b:B) INSERT (:B {f:MAX(e.d),d:COUNT(e.f)})');
    ASSERT (SELECT (properties->>'f')::float8=1.2::float4::float8
            FROM prices.nodes WHERE labels=ARRAY['B'] AND properties->>'d'='1.00');
    PERFORM gql.request('MATCH (a:A) SET a.f=NULL');
    ASSERT (SELECT NOT properties ? 'f' FROM prices.nodes WHERE labels=ARRAY['A']);
    PERFORM gql.request('SESSION CLOSE');
    PERFORM gql.request('DROP GRAPH prices');
END $closed_numeric_writes$;

-- Reload the stored declaration for named and copied shapes. Strict
-- store bounds are checked against the unrounded decimal, not the
-- nearest finite endpoint. SQL loading retains the existing CHECK API.
DO $closed_store_bounds$
DECLARE
    min32 numeric := power(5::numeric,149)*1e-149::numeric;
    max32 numeric := 340282346638528859811704183484516925440;
    args gql.parameter[];
    x numeric;
    q text;
    v jsonb;
BEGIN
    PERFORM gql.request('CREATE GRAPH TYPE price_type { (:C { f FLOAT32, d DECIMAL(5,3) }) }');
    PERFORM gql.request('CREATE GRAPH named_prices TYPED price_type');
    PERFORM gql.request('CREATE GRAPH copied_prices LIKE named_prices');
    FOREACH x IN ARRAY ARRAY[min32,-min32,max32,-max32] LOOP
        args := ARRAY[ROW('x',gql.pack_exact_scalar(x))::gql.parameter];
        SELECT f INTO STRICT v FROM gql.request(
            'USE named_prices INSERT (n:C {f:$x,d:1}) RETURN n.f AS f',args) AS t(f jsonb);
        ASSERT v::float8=x::float8;
    END LOOP;
    PERFORM gql.request('USE copied_prices INSERT (:C {f:0,d:3})');
    ASSERT (SELECT properties->>'d'='3.000' FROM copied_prices.nodes);
    COMMIT;
    FOREACH x IN ARRAY ARRAY[min32-1e-150::numeric,-min32+1e-150::numeric,max32+1,-max32-1] LOOP
        args := ARRAY[ROW('x',gql.pack_exact_scalar(x))::gql.parameter];
        FOREACH q IN ARRAY ARRAY['USE copied_prices MATCH (n:C) SET n.d=4,n.f=$x',
                                 'USE named_prices INSERT (:C {f:$x})'] LOOP
            BEGIN
                PERFORM gql.request(q,args);
                RAISE EXCEPTION 'rounded out-of-range decimal into FLOAT32: %',x;
            EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
            END;
            ASSERT (SELECT count(*)=4 FROM named_prices.nodes);
            ASSERT (SELECT properties->>'d'='3.000' AND properties->>'f'='0' FROM copied_prices.nodes);
            ROLLBACK;
        END LOOP;
    END LOOP;
    ASSERT (SELECT count(*)=4 AND bool_and(properties->>'d'='1.000') FROM named_prices.nodes);
    ASSERT (SELECT properties->>'d'='3.000' AND properties->>'f'='0' FROM copied_prices.nodes);
    BEGIN
        UPDATE copied_prices.nodes SET properties='{"d":0.1234}';
        RAISE EXCEPTION 'invalid exact value passed direct SQL loading';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    PERFORM gql.request('DROP GRAPH copied_prices DROP GRAPH named_prices DROP GRAPH TYPE price_type');
END $closed_store_bounds$;

-- §20.9. Force one group containing both rows. Ordering of the list is
-- immaterial. Testing LIST<A|B> is different from testing LIST<A>|LIST<B>.
BEGIN;
DO $$
DECLARE
    item record;
    hit boolean;
    result jsonb;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('flow_old', 'COLLECT_LIST(1e0) IS TYPED LIST<FLOAT>', true),
        ('flow_old', 'COLLECT_LIST(1e0) IS TYPED LIST<INT>', false),
        ('flow_old', 'COLLECT_LIST(CASE WHEN n.i=1 THEN 1e0 ELSE ''s'' END) IS TYPED LIST<FLOAT|STRING>', true),
        ('flow_old', 'COLLECT_LIST(CASE WHEN n.i=1 THEN 1e0 ELSE ''s'' END) IS TYPED LIST<INT|STRING>', false),
        ('flow_old', 'COLLECT_LIST(CASE WHEN n.i=1 THEN 1e0 ELSE ''s'' END) IS TYPED LIST<FLOAT>|LIST<STRING>', false),
        ('flow_old', 'COLLECT_LIST(CASE WHEN n.i=1 THEN [1] ELSE [2e0] END) IS TYPED LIST<LIST<FLOAT>>', true),
        ('flow_old', 'COLLECT_LIST(CASE WHEN n.i=1 THEN [1e0] ELSE ''a'' END) IS TYPED LIST<STRING|LIST<FLOAT>>', true),
        ('flow_old', 'COLLECT_LIST(CASE WHEN n.i=1 THEN [1e0] ELSE ''a'' END) IS TYPED LIST<STRING|LIST<INT>>', false),
        ('flow_old', 'COLLECT_LIST(CASE WHEN n.i=1 THEN 1e0 ELSE DATE ''2026-12-18'' END) IS TYPED LIST<DATE|FLOAT>', true),
        ('flow_old', 'COLLECT_LIST(CASE WHEN n.i=1 THEN 1e0 ELSE DATE ''2026-12-18'' END) IS TYPED LIST<STRING|FLOAT>', false),
        ('flow_old', 'MIN(CASE WHEN TRUE THEN 1e0 ELSE ''s'' END) IS TYPED FLOAT', true),
        ('flow_old', 'MAX(CASE WHEN TRUE THEN 1e0 ELSE ''s'' END) IS TYPED INT', false),
        ('flow_map', 'COLLECT_LIST(n.f) IS TYPED LIST<INT>', false),
        ('flow_map', 'COLLECT_LIST(n.f) IS TYPED LIST<FLOAT>', true),
        ('flow_map', 'COLLECT_LIST(CASE WHEN n.i=1 THEN n.f ELSE n.s END) IS TYPED LIST<FLOAT|STRING>', true),
        ('flow_map', 'COLLECT_LIST(CASE WHEN n.i=1 THEN n.f ELSE n.s END) IS TYPED LIST<FLOAT|STRING>[1]', false)
    ) AS cases(g, expr, expected) LOOP
        SELECT v INTO STRICT hit FROM gql.request('USE ' || item.g || ' MATCH (n:X) RETURN ' ||
            item.expr || ' AS v GROUP BY ()') AS t(v boolean);
        ASSERT hit = item.expected, item.expr;
    END LOOP;
    ASSERT (SELECT v = 2 FROM gql.request($q$USE flow_old MATCH (n:X)
        RETURN COUNT(CASE WHEN n.i=1 THEN 1 ELSE 'x' END) AS v GROUP BY ()$q$) AS t(v bigint));
    SELECT v INTO STRICT result FROM gql.request($q$USE flow_old MATCH (n:X)
        RETURN COLLECT_LIST(CASE WHEN n.i=1 THEN 1 ELSE 's' END) AS v GROUP BY ()$q$) AS t(v jsonb);
    ASSERT result IN ('[1,"s"]'::jsonb,'["s",1]'::jsonb);
    ASSERT (SELECT v = '[1]'::jsonb FROM gql.request('USE flow_old MATCH (n:X)
        RETURN COLLECT_LIST(DISTINCT CASE WHEN TRUE THEN 1 ELSE FALSE END) AS v GROUP BY ()') AS t(v jsonb));
    ASSERT (SELECT v @> '[1,2]'::jsonb FROM gql.request(
        'USE flow_map MATCH (n:X) RETURN COLLECT_LIST(n.f) AS v GROUP BY ()') AS t(v jsonb));
    BEGIN
        PERFORM FROM gql.request($q$USE flow_old MATCH (n:X)
            RETURN MIN(CASE WHEN n.i=1 THEN 1 ELSE 'x' END) AS v GROUP BY ()$q$) AS t(v jsonb);
        RAISE EXCEPTION 'comparison between different families succeeded';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.request($q$USE flow_old MATCH (n:X)
            RETURN SUM(CASE WHEN TRUE THEN 1 ELSE 'x' END) AS v GROUP BY ()$q$) AS t(v numeric);
        RAISE EXCEPTION 'non-numeric SUM succeeded';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
END $$;
ROLLBACK;

-- §22.10. Static rejection also applies before matching zero rows.
DO $$
DECLARE
    q text;
BEGIN
    FOREACH q IN ARRAY ARRAY[
        'USE flow_closed MATCH (n:Person) SET n.i = CASE WHEN TRUE THEN 1 ELSE ''x'' END',
        'USE flow_closed MATCH (n:Person) WHERE FALSE SET n.i = COALESCE(1, FALSE)',
        'USE flow_closed INSERT (:Person {i:CASE WHEN TRUE THEN 1 ELSE ''x'' END})'
    ] LOOP
        BEGIN
            PERFORM gql.request(q);
            RAISE EXCEPTION 'bad assignment succeeded: %', q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM LIKE '%incompatible GQL union member%';
        END;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'LET x TYPED INT = CASE WHEN TRUE THEN 1 ELSE FALSE END RETURN x IS TYPED INT',
        'RETURN LET x INT = CASE WHEN TRUE THEN 1 ELSE FALSE END IN x IS TYPED INT END',
        'LET x TYPED LIST<INT> = [1,TRUE] RETURN TRUE',
        'LET x TYPED RECORD {a STRING} = {a:1} RETURN TRUE'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q || ' AS v') AS t(v boolean);
            RAISE EXCEPTION 'bad LET assignment succeeded: %', q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM LIKE '%incompatible GQL assignment%';
        END;
    END LOOP;
    ASSERT (SELECT v FROM gql.request('LET x TYPED INT|FLOAT = 1.25 RETURN x IS TYPED FLOAT AS v') AS t(v boolean));
    ASSERT (SELECT v FROM gql.request('LET x TYPED FLOAT|INT = 1e0 RETURN x IS TYPED INT AS v') AS t(v boolean));
    BEGIN
        PERFORM FROM gql.request('LET x TYPED INT NOT NULL = CAST(NULL AS INT) RETURN x IS TYPED INT AS v') AS t(v boolean);
        RAISE EXCEPTION 'NULL assigned to non-null LET';
    EXCEPTION WHEN SQLSTATE '22004' THEN NULL;
    END;
    ROLLBACK;
    FOREACH q IN ARRAY ARRAY[
        'USE flow_closed MATCH (n:Person) LET k TYPED NODE LABEL City = n RETURN k IS TYPED NODE',
        'LET x TYPED TABLE {a STRING} = TABLE { RETURN 1 AS a } RETURN x IS TYPED TABLE'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q || ' AS v') AS t(v boolean);
            RAISE EXCEPTION 'invalid constrained reference assignment succeeded: %', q;
        EXCEPTION WHEN SQLSTATE '22G0W' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    ASSERT (SELECT v FROM gql.request('LET x TYPED FLOAT|BOOL = CASE WHEN TRUE THEN 1 ELSE FALSE END
        RETURN x IS TYPED FLOAT AS v') AS t(v boolean));
    ASSERT (SELECT v FROM gql.request('LET x TYPED LIST<FLOAT> = [1,2]
        RETURN x IS TYPED LIST<FLOAT> AS v') AS t(v boolean));
    ASSERT (SELECT v FROM gql.request('LET x TYPED INT8|INT16 = 256 RETURN x IS TYPED INT AS v') AS t(v boolean));
    BEGIN
        PERFORM FROM gql.request('LET x TYPED INT16|INT8 = 123456 RETURN x IS TYPED INT AS v') AS t(v boolean);
        RAISE EXCEPTION 'all destinations were out of range';
    EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
    END;
    ROLLBACK;
    PERFORM gql.request($q$USE flow_old MATCH (n:X) SET n.v = CASE WHEN n.i=1 THEN 1 ELSE 'x' END,
        n.lst=[CASE WHEN TRUE THEN 1 ELSE FALSE END], n.a=CASE WHEN TRUE THEN [1] ELSE [2.00] END$q$);
    ASSERT (SELECT count(*) = 2 AND bool_and(properties->'v' =
        CASE WHEN properties->>'i' = '1' THEN '1'::jsonb ELSE '"x"'::jsonb END
        AND properties->>'a'='[1.00]' AND properties->>'lst'='[1]') FROM flow_old.nodes);
    PERFORM gql.request('USE flow_old INSERT (:Z {v:COALESCE(1,FALSE,2.00)})');
    ASSERT (SELECT properties->>'v'='1' FROM flow_old.nodes WHERE labels=ARRAY['Z']);
    ROLLBACK;
END $$;

-- §4.13. Test the actual referent, not just its base type or graph declaration.
DO $reference_shapes$
DECLARE
    item record;
    hit boolean;
    args gql.parameter[];
    other gql.property_scalar;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('RETURN TABLE { RETURN 1 AS x } IS TYPED TABLE {x INT}', true),
        ('RETURN TABLE { RETURN 1 AS x } IS TYPED TABLE {x STRING}', false),
        ('RETURN TABLE { RETURN 1 AS x } IS TYPED TABLE {y INT}', false),
        ('RETURN TABLE { RETURN 1 AS x } IS TYPED TABLE {x INT,y INT}', false),
        ('RETURN TABLE { RETURN 1 AS x } IS TYPED BINDING TABLE {x STRING}|TABLE {x INT}', true),
        ('RETURN TABLE { RETURN 1e0 AS x } IS TYPED TABLE {x FLOAT}', true),
        ('RETURN TABLE { RETURN 1e0 AS x } IS TYPED TABLE {x INT}', false),
        ('RETURN TABLE { RETURN NULL AS x } IS TYPED TABLE {x INT NOT NULL}', false),
        ('RETURN TABLE { RETURN 1 AS x } IS TYPED RECORD {x INT}', false),
        ('USE flow_closed MATCH (n:Person) RETURN n IS TYPED NODE LABEL Person {i INT, s STRING}', true),
        ('USE flow_closed MATCH (n:Person) RETURN n IS TYPED NODE LABEL Person {i STRING,s STRING}', false),
        ('USE flow_closed MATCH (n:Person) RETURN n IS TYPED NODE LABEL Person', false),
        ('USE flow_closed MATCH (n:Person) RETURN n IS TYPED NODE TYPE Person', true),
        ('USE flow_closed MATCH (n:Person) RETURN n IS TYPED (:City {s STRING})|(:Person {s STRING,i INT})', true),
        ('USE flow_closed MATCH (n:Person) RETURN [n] IS TYPED LIST<(:Person {i INT,s STRING})>', true),
        ('USE flow_closed MATCH (n:Person) RETURN CASE n WHEN IS TYPED NODE TYPE City THEN TRUE ELSE FALSE END', false),
        ('USE flow_closed MATCH ()-[e:Born]->() RETURN e IS TYPED DIRECTED EDGE LABEL Born {i INT} CONNECTING (Person TO City)', true),
        ('USE flow_closed MATCH ()-[e:Born]->() RETURN e IS TYPED DIRECTED EDGE LABEL Born {i INT} CONNECTING (City TO Person)', false),
        ('USE flow_closed MATCH ()-[e:Born]->() RETURN e IS TYPED DIRECTED EDGE LABEL Born {i INT} CONNECTING (Person TO Missing)', false),
        ('USE flow_closed MATCH ()-[e:Born]->() RETURN e IS TYPED (:City)-[:Born {i INT}]->(:Person)', false),
        -- §18.3 SR17/18. Inline endpoints are closed node types.
        ('USE flow_closed MATCH ()-[e:Born]->() RETURN e IS TYPED (:Person {s STRING,i INT})-[:Born {i INT}]->(:City {s STRING})', true),
        ('USE flow_closed MATCH ()-[e:Born]->() RETURN e IS TYPED (:City {s STRING})<-[:Born {i INT}]-(:Person {i INT,s STRING})', true),
        ('USE flow_closed MATCH ()-[e:Born]->() RETURN e IS TYPED (:Person)-[:Born {i INT}]->(:City {s STRING})', false),
        ('USE flow_closed MATCH ()-[e:Born]->() RETURN e IS TYPED (:Person {s STRING,i INT})-[:Born {i INT}]->(:City)', false),
        ('USE flow_closed MATCH ()-[e:Born]->() RETURN e IS TYPED ()-[:Born {i INT}]->()', false),
        ('USE flow_closed RETURN CURRENT_GRAPH IS TYPED GRAPH { (:Person) }', false),
        ('USE flow_closed RETURN CURRENT_GRAPH IS TYPED GRAPH { (p:Person {i INT,s STRING}), (c:City {s STRING}), (p)-[:Born {i INT}]->(c) }', true),
        ('USE flow_map RETURN CURRENT_GRAPH IS TYPED GRAPH { (:X {i INT,s STRING,f FLOAT}) }', true),
        ('USE flow_map RETURN CURRENT_GRAPH IS TYPED GRAPH { (:X {i INT,s STRING,f INT}) }', false)
    ) AS cases(q, expected) LOOP
        SELECT v INTO STRICT hit FROM gql.request(item.q || ' AS v') AS t(v boolean);
        ASSERT hit = item.expected, item.q;
    END LOOP;
    SELECT ARRAY[ROW('n',gql.pack_node_reference('flow_map',id))::gql.parameter]
        INTO STRICT args FROM flow_map.nodes ORDER BY id LIMIT 1;
    ASSERT gql._element_reference_kind((args[1]).value) = 'n'::pg_catalog."char";
    SELECT gql.pack_node_reference('flow_map',id) INTO STRICT other FROM flow_map.nodes ORDER BY id DESC LIMIT 1;
    ASSERT gql._compare_references((args[1]).value,(args[1]).value) = 0
       AND gql._compare_references((args[1]).value,other) < 0
       AND gql._compare_references(other,(args[1]).value) > 0;
    ASSERT gql._property_frame_to_jsonb(gql._reference_property((args[1]).value,'i')) = '1'::jsonb;
    ASSERT (SELECT v FROM gql.request('RETURN $n IS TYPED NODE LABEL X {i INT,f FLOAT,s STRING} AS v',
        args) AS t(v boolean));
    PERFORM gql.request('USE flow_map MATCH (n:X) SET n.v=CASE WHEN n.i=1 THEN n.f ELSE n.s END,
        n.a=COALESCE(1,FALSE,2e0), n.k=NULL');
    ASSERT (SELECT NOT v FROM gql.request('RETURN $n IS TYPED NODE LABEL X {i INT,f FLOAT,s STRING} AS v',
        args) AS t(v boolean));
    ASSERT (SELECT count(*)=2 AND bool_and(t.hit) FROM gql.request('USE flow_map MATCH (n:X)
        RETURN n IS TYPED NODE LABEL X {i INT,f FLOAT,s STRING,v FLOAT,a INT,k INT}
            | NODE LABEL X {i INT,f FLOAT,s STRING,v STRING,a INT,k INT} AS hit') AS t(hit boolean));
    ASSERT (SELECT bool_and(NOT t.hit) FROM gql.request('USE flow_map MATCH (n:X)
        RETURN n IS TYPED NODE LABEL X {i INT,f FLOAT,s STRING,v FLOAT,a INT,m INT} AS hit') AS t(hit boolean));
    PERFORM gql.request($q$USE flow_map MATCH (n:X) WHERE n.i=1
        SET n.v=CASE WHEN TRUE THEN 3e0 ELSE 'no' END$q$);
    ASSERT (SELECT count(*)=2 AND bool_and(
        gql._property_frame_to_jsonb(gql.get_property_scalar(properties,'v')) =
        CASE WHEN gql._property_frame_to_jsonb(gql.get_property_scalar(properties,'i')) = '1'::jsonb
        THEN '3'::jsonb ELSE '"b"'::jsonb END) FROM flow_map.nodes);
    PERFORM gql.request('USE flow_map MATCH (n:X) INSERT (:Copied {v:CASE WHEN n.i=1 THEN n.f ELSE n.s END})');
    ASSERT (SELECT count(*)=2 AND count(*) FILTER (WHERE a)=1 AND count(*) FILTER (WHERE b)=1
        FROM gql.request('USE flow_map MATCH (n:Copied) RETURN n.v IS TYPED FLOAT AS a,
            n.v IS TYPED STRING AS b') AS t(a boolean,b boolean));
END $reference_shapes$;

CREATE FUNCTION pg_temp.check_nested_ref_precedence() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_nested_ref_precedence' LANGUAGE C;
DO $nested_ref_precedence$
DECLARE
    tight constant text := 'RECORD {refs LIST<(:Y&Z {p STRING(4) NOT NULL})>[2] NOT NULL} NOT NULL';
    loose constant text := 'RECORD {refs LIST<(:Z {p STRING(2) NOT NULL})>[2] NOT NULL} NOT NULL';
    other constant text := 'RECORD {refs LIST<(:A {p STRING(8) NOT NULL})>[2] NOT NULL} NOT NULL';
    target text;
    q text;
BEGIN
    ASSERT pg_temp.check_nested_ref_precedence();
    PERFORM gql.request('CREATE GRAPH flow_rank_refs ANY');
    PERFORM gql.request('USE flow_rank_refs INSERT (:Y&Z {p:''p''}),(:Z {p:''q''}),(:A {p:''wxyz''})');
    FOREACH target IN ARRAY ARRAY[tight||'|'||loose||'|'||other,other||'|'||loose||'|'||tight] LOOP
        q := 'USE flow_rank_refs MATCH (n) LET chosen TYPED '||target||
             ' = {refs:[n]} RETURN chosen IS TYPED '||target||' AS ok';
        ASSERT (SELECT count(*)=3 AND bool_and(ok) FROM gql.request(q) t(ok boolean)),q;
    END LOOP;
    PERFORM gql.request('DROP GRAPH flow_rank_refs');
END $nested_ref_precedence$;

-- A reference's kind and graph survive projection in a fixed constructor.
DO $projected_references$
DECLARE
    item record;
    q text;
    hit boolean;
    node_type text := 'NODE LABEL Person {i INT,s STRING}';
    edge_type text := '(:Person {i INT,s STRING})-[:Born {i INT}]->(:City {s STRING})';
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('MATCH (n:Person)', '{x:n}', 'RECORD {x ' || node_type || '}', true),
        ('MATCH (n:Person)', '{x:n}', 'RECORD {x NODE LABEL City {s STRING}}', false),
        ('MATCH (n:Person)', '[n]', 'LIST<' || node_type || '>', true),
        ('MATCH (n:Person)', '[n]', 'LIST<INT>', false),
        ('MATCH (n:Person)', '[1]', 'LIST<' || node_type || '>', false),
        ('MATCH (n:Person)', '[n,42]', 'LIST<' || node_type || '|INT>', true),
        ('MATCH (n:Person)', '[n,42]', 'LIST<NODE LABEL City {s STRING}|INT>', false),
        ('MATCH (n:Person)', '[{x:n}]', 'LIST<RECORD {x ' || node_type || '}>', true),
        ('MATCH (n:Person)', '{a:1e0,x:[n]}', 'RECORD {x LIST<' || node_type || '>,a FLOAT}', true),
        ('MATCH (n:Person)', '{a:1e0,x:[n]}', 'RECORD {x LIST<' || node_type || '>,a INT}', false),
        ('MATCH (n:Person)', '{x:n,d:DATE ''2026-12-19''}', 'RECORD {x ' || node_type || ',d DATE}', true),
        ('MATCH (n:Person)', '{x:n,d:DATE ''2026-12-19''}', 'RECORD {x ' || node_type || ',d STRING}', false),
        ('MATCH (n:Person)', '{x:n,k:CASE WHEN n.i=1 THEN 1e0 ELSE ''s'' END}',
            'RECORD {x ' || node_type || ',k FLOAT}', true),
        ('MATCH (n:Person)', '{x:n,k:CASE WHEN n.i=1 THEN 1e0 ELSE ''s'' END}',
            'RECORD {x ' || node_type || ',k INT}', false),
        ('MATCH ()-[e:Born]->()', '[e]', 'LIST<' || edge_type || '>', true),
        ('MATCH ()-[e:Born]->()', '[e]', 'LIST<(:City {s STRING})-[:Born {i INT}]->(:Person {i INT,s STRING})>', false),
        ('OPTIONAL MATCH (n:Missing)', '{x:n}', 'RECORD {x ' || node_type || '}', true),
        ('OPTIONAL MATCH (n:Missing)', '{x:n}', 'RECORD {x ' || node_type || ' NOT NULL}', false),
        ('OPTIONAL MATCH (n:Missing)', '[n]', 'LIST<' || node_type || '>', true),
        ('OPTIONAL MATCH (n:Missing)', '[n]', 'LIST<' || node_type || ' NOT NULL>', false),
        ('OPTIONAL MATCH (n:Missing)', '{x:n,k:CASE WHEN n.i IS NOT NULL THEN 1e0 ELSE ''s'' END}',
            'RECORD {x ' || node_type || ',k STRING}', true),
        ('OPTIONAL MATCH (n:Missing)', '{x:n,k:CASE WHEN n.i IS NOT NULL THEN 1e0 ELSE ''s'' END}',
            'RECORD {x ' || node_type || ' NOT NULL,k STRING}', false)
    ) AS cases(pattern, value, target, expected) LOOP
        q := 'USE flow_closed ' || item.pattern || ' RETURN ' || item.value || ' IS TYPED ' || item.target || ' AS v';
        SELECT v INTO STRICT hit FROM gql.request(q) AS t(v boolean);
        ASSERT hit IS NOT DISTINCT FROM item.expected, q;
        q := 'USE flow_closed ' || item.pattern || ' RETURN ' || item.value ||
            ' AS x NEXT RETURN x IS TYPED ' || item.target || ' AS v';
        SELECT v INTO STRICT hit FROM gql.request(q) AS t(v boolean);
        ASSERT hit IS NOT DISTINCT FROM item.expected, q;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'USE flow_closed MATCH (n:Person) RETURN {a:0,x:n} AS x NEXT RETURN x.x IS TYPED ' || node_type || ' AS v',
        'USE flow_closed MATCH (n:Person) RETURN {a:0,x:[n]} AS x NEXT RETURN x.x IS TYPED LIST<' || node_type || '> AS v',
        'USE flow_closed MATCH (n:Person) RETURN [{x:n}] AS x NEXT YIELD x AS a
            RETURN a AS b NEXT RETURN b IS TYPED LIST<RECORD {x ' || node_type || '}> AS v',
        'USE flow_closed MATCH (n:Person) RETURN [n] AS x NEXT USE flow_map
            RETURN x IS TYPED LIST<' || node_type || '> AS v'
    ] LOOP
        SELECT v INTO STRICT hit FROM gql.request(q) AS t(v boolean);
        ASSERT hit IS TRUE, q;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'USE flow_map MATCH (n:X) RETURN {x:n,k:CASE WHEN n.i=1 THEN n.f ELSE n.i END}
            IS TYPED RECORD {x NODE,k FLOAT} AS approx,
            {x:n,k:CASE WHEN n.i=1 THEN n.f ELSE n.i END} IS TYPED RECORD {x NODE,k INT} AS is_exact',
        'USE flow_map MATCH (n:X) RETURN {x:n,k:CASE WHEN n.i=1 THEN n.f ELSE n.i END} AS r
            NEXT RETURN r IS TYPED RECORD {x NODE,k FLOAT} AS approx,
                r IS TYPED RECORD {x NODE,k INT} AS is_exact'
    ] LOOP
        ASSERT (SELECT count(*) FILTER (WHERE approx AND NOT is_exact) = 1
            AND count(*) FILTER (WHERE is_exact AND NOT approx) = 1 AND count(*) = 2
            FROM gql.request(q) AS t(approx boolean, is_exact boolean)), q;
    END LOOP;
    q := 'USE flow_closed MATCH (n:Person) RETURN {x:n,k:CASE WHEN n.i=1 THEN 1e0 ELSE ''s'' END} AS r
        NEXT RETURN r.x IS TYPED ' || node_type || ' AS hit, r.x IS TYPED INT AS numeric_id,
            r.k IS TYPED FLOAT AS approx, r AS payload';
    ASSERT (SELECT t.hit AND NOT numeric_id AND approx AND (payload ? 'x') AND payload->'k' = '1'::jsonb
        FROM gql.request(q) AS t(hit boolean,numeric_id boolean,approx boolean,payload jsonb)), q;
END $projected_references$;

-- Read an edge through its SQL reference, change direction, and retest.
DO $edge_shapes$
DECLARE
    args gql.parameter[];
    q text;
BEGIN
    PERFORM gql.request('USE flow_map INSERT (:P {x:1})-[:E {i:1}]->(:Q {x:2})');
    SELECT ARRAY[ROW('e',gql.pack_edge_reference('flow_map',id))::gql.parameter]
        INTO STRICT args FROM flow_map.edges;
    ASSERT gql._element_reference_kind((args[1]).value) = 'e'::pg_catalog."char";
    ASSERT (SELECT gql._compare_references((args[1]).value,gql.pack_edge_reference('flow_map',id)) = 0
        FROM flow_map.edges);
    ASSERT gql._property_frame_to_jsonb(gql._reference_property((args[1]).value,'i')) = '1'::jsonb;
    ASSERT (SELECT v FROM gql.request('RETURN $e IS TYPED (:P {x INT})-[:E {i INT}]->(:Q {x INT}) AS v',
        args) AS t(v boolean));
    ASSERT (SELECT NOT v FROM gql.request('RETURN $e IS TYPED (:P {x STRING})-[:E {i INT}]->(:Q) AS v',
        args) AS t(v boolean));
    FOREACH q IN ARRAY ARRAY['(:P)-[:E {i INT}]->(:Q {x INT})',
        '(:P {x INT})-[:E {i INT}]->(:Q)', '()-[:E {i INT}]->()'] LOOP
        ASSERT (SELECT NOT v FROM gql.request('RETURN $e IS TYPED ' || q || ' AS v',args) AS t(v boolean)), q;
    END LOOP;
    UPDATE flow_map.edges SET directed=false;
    ASSERT (SELECT NOT v FROM gql.request('RETURN $e IS TYPED (:P)-[:E {i INT}]->(:Q) AS v',
        args) AS t(v boolean));
    FOREACH q IN ARRAY ARRAY['(:P)~[:E {i INT}]~(:Q)', '(:Q)~[:E {i INT}]~(:P)',
        '()~[:E {i INT}]~(:P {x INT})', '(:Q {x INT})~[:E {i INT}]~()'] LOOP
        ASSERT (SELECT NOT v FROM gql.request('RETURN $e IS TYPED ' || q || ' AS v',args) AS t(v boolean)), q;
    END LOOP;
    FOREACH q IN ARRAY ARRAY['(:P {x INT})~[:E {i INT}]~(:Q {x INT})',
        '(:Q {x INT})~[:E {i INT}]~(:P {x INT})'] LOOP
        ASSERT (SELECT v FROM gql.request('RETURN $e IS TYPED ' || q || ' AS v',args) AS t(v boolean));
    END LOOP;
    DELETE FROM flow_map.edges;
    BEGIN
        PERFORM FROM gql.request('RETURN $e IS TYPED (:Q)~[:E {i INT}]~(:P) AS v',args) AS t(v boolean);
        RAISE EXCEPTION 'stale edge passed a constrained reference predicate';
    EXCEPTION WHEN SQLSTATE '22G11' THEN NULL;
    END;
    ROLLBACK;
    PERFORM gql.request('USE flow_map INSERT ()-[:Blank]->(:Q)');
    ASSERT (SELECT v FROM gql.request('USE flow_map MATCH ()-[e:Blank]->()
        RETURN e IS TYPED ()-[:Blank]->(:Q) AS v') AS t(v boolean));
    ASSERT (SELECT NOT v FROM gql.request('USE flow_map MATCH ()-[e:Blank]->()
        RETURN e IS TYPED (:Q)-[:Blank]->() AS v') AS t(v boolean));
    -- §22.17 applies across a graph type. An inline edge constraint
    -- instead has three independent property name scopes.
    PERFORM gql.request($q$USE flow_map INSERT (:L {x:'abc'})-[:Separate {x:2}]->(:R {x:TRUE})$q$);
    FOREACH q IN ARRAY ARRAY['(:L {x STRING})-[:Separate {x INT}]->(:R {x BOOL})',
        '(:R {x BOOL})<-[:Separate {x INT}]-(:L {x STRING})'] LOOP
        q := 'USE flow_map MATCH ()-[e:Separate]->() RETURN e IS TYPED ' || q || ' AS v';
        ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)), q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id IN ('GG22','GG24','GG26')), q;
    END LOOP;
    ASSERT (SELECT NOT v FROM gql.request('USE flow_map MATCH ()-[e:Separate]->()
        RETURN e IS TYPED (:L {x BOOL})-[:Separate {x INT}]->(:R {x STRING}) AS v') AS t(v boolean));
    FOREACH q IN ARRAY ARRAY['(:L {x STRING,x STRING})-[:Separate]->(:R)',
        '(:L)-[:Separate {x INT,x INT}]->(:R)', '(:L)-[:Separate]->(:R {x BOOL,x BOOL})'] LOOP
        BEGIN
            PERFORM FROM gql.request('USE flow_map MATCH ()-[e:Separate]->()
                RETURN e IS TYPED ' || q || ' AS v') AS t(v boolean);
            RAISE EXCEPTION 'duplicate property accepted in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM = 'duplicate property declaration in a GQL element type';
        END;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN $n IS TYPED NODE LABEL L {x STRING} AS v')
        WHERE feature_id='GG22');
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN $n IS TYPED (:L {x STRING}) AS v')
        WHERE feature_id='GG22');
    ASSERT EXISTS (SELECT FROM gql.flag('CREATE GRAPH g { (:L {x STRING}), (:R {x BOOL}) }')
        WHERE feature_id='GG26');
    ASSERT (SELECT v FROM gql.query('flow_closed','MATCH (n:Person) RETURN
        n IS TYPED NODE LABEL Person {i INT, s STRING} AS v') AS t(v boolean));
    ROLLBACK;
END $edge_shapes$;

-- Keep the selected temporal family across a NEXT binding table.
DO $selection$
DECLARE q text;
        winning text;
        rejected text;
        kind text;
        chosen text;
        clause constant text := 'USE flow_closed MATCH (n:Person) RETURN ';
        person constant text := 'NODE LABEL Person {i INT,s STRING}';
BEGIN
    FOR chosen, winning, rejected IN VALUES ('1', 'DATE', 'STRING'), ('2', 'STRING', 'DATE') LOOP
        kind := format('CASE WHEN n.i=%s THEN DATE ''2026-12-19'' ELSE ''2026-12-19'' END', chosen);
        q := format('%s{x:n,d:%s} IS TYPED RECORD {x %s,d %s} AS ok,
            {x:n,d:%s} IS TYPED RECORD {x %s,d %s} AS bad',
            clause, kind, person, winning, kind, person, rejected);
        ASSERT (SELECT ok AND NOT bad FROM gql.request(q) t(ok boolean, bad boolean)), q;

        q := format('%s{x:n,d:%s} AS p NEXT RETURN p IS TYPED RECORD {x %s,d %s} AS ok,
            p IS TYPED RECORD {x %s,d %s} AS bad, p.x IS TYPED %s AS provenance, p.d AS visible',
            clause, kind, person, winning, person, rejected, person);
        ASSERT (SELECT ok AND NOT bad AND provenance AND visible = '"2026-12-19"'::jsonb
            FROM gql.request(q) t(ok boolean, bad boolean, provenance boolean, visible jsonb)), q;

        q := format('%s{a:[{x:n,d:%s}]} AS p NEXT RETURN p AS copied
            NEXT RETURN copied IS TYPED RECORD {a LIST<RECORD {x %s,d %s}>} AS ok,
                copied IS TYPED RECORD {a LIST<RECORD {x %s,d %s}>} AS bad, copied AS visible',
            clause, kind, person, winning, person, rejected);
        ASSERT (SELECT ok AND NOT bad AND visible #> '{a,0,d}' = '"2026-12-19"'::jsonb
            FROM gql.request(q) t(ok boolean, bad boolean, visible jsonb)), q;

        q := format('%s{a:{x:n,d:%s}} AS p NEXT RETURN p.a AS copied
            NEXT RETURN copied IS TYPED RECORD {x %s,d %s} AS ok,
                copied IS TYPED RECORD {x %s,d %s} AS bad',
            clause, kind, person, winning, person, rejected);
        ASSERT (SELECT ok AND NOT bad
            FROM gql.request(q) t(ok boolean, bad boolean)), q;

        q := format('%s{x:n,d:%s} AS p NEXT RETURN p.d IS TYPED %s AS ok,
            p.d IS TYPED %s AS bad, p.x IS TYPED NODE LABEL City {s STRING} AS wrong_label',
            clause, kind, winning, rejected);
        ASSERT (SELECT ok AND NOT bad AND NOT wrong_label
            FROM gql.request(q) t(ok boolean, bad boolean, wrong_label boolean)), q;
    END LOOP;

    q := clause || '{x:n,d:CASE WHEN n.i=1 THEN NULL WHEN n.i=2 THEN DATE ''2026-12-19'' ELSE ''2026-12-19'' END} AS p
        NEXT RETURN p IS TYPED RECORD {x NODE,d DATE} AS nullable_value,
            p IS TYPED RECORD {x NODE,d DATE NOT NULL} AS required_value, p AS visible';
    ASSERT (SELECT nullable_value AND NOT required_value AND visible->'d' = 'null'::jsonb
        FROM gql.request(q) t(nullable_value boolean, required_value boolean, visible jsonb)), q;

    q := 'USE flow_closed MATCH (n:Person)-[e:Born]->(m:City)
        RETURN {x:CASE WHEN n.i=1 THEN n ELSE m END,d:CASE WHEN n.i=1 THEN DATE ''2026-12-19'' ELSE ''2026-12-19'' END} AS p
        NEXT RETURN p IS TYPED RECORD {x ' || person || ',d DATE} AS v';
    ASSERT (SELECT v FROM gql.request(q) t(v boolean)), q;

    q := 'USE flow_closed MATCH (n:Person)-[e:Born]->(m:City)
        RETURN {x:CASE WHEN n.i=2 THEN n ELSE m END,d:CASE WHEN n.i=2 THEN DATE ''2026-12-19'' ELSE ''2026-12-19'' END} AS p
        NEXT RETURN p IS TYPED RECORD {x NODE LABEL City {s STRING},d STRING} AS v';
    ASSERT (SELECT v FROM gql.request(q) t(v boolean)), q;

    q := 'USE flow_closed MATCH (n:Person)-[e:Born]->(m:City)
        RETURN {x:e,d:CASE WHEN n.i=1 THEN DATE ''2026-12-19'' ELSE ''2026-12-19'' END} AS p
        NEXT RETURN p IS TYPED RECORD
            {x DIRECTED EDGE LABEL Born {i INT} CONNECTING (Person TO City),d DATE} AS v,
            p IS TYPED RECORD {x DIRECTED EDGE LABEL Born {i INT} CONNECTING (City TO Person),d DATE} AS bad';
    ASSERT (SELECT v AND NOT bad FROM gql.request(q) t(v boolean, bad boolean)), q;
END $selection$;

-- Preserve the source displacement and apply the session displacement for projected assignment.
DO $projected_zone$
DECLARE q text;
        item record;
        source_text text;
BEGIN
    PERFORM gql.request('SESSION SET TIME ZONE ''-02:15''');
    ASSERT gql.session_time_zone_displacement() = '-02:15';
    FOR item IN SELECT * FROM (VALUES
        ('ZONED DATETIME', 'LOCAL DATETIME', '2026-12-19T23:45:00+03:30', '2026-12-20T03:15:00'),
        ('LOCAL DATETIME', 'ZONED DATETIME', '2026-12-19T23:45:00', '2026-12-19T23:45:00-02:15'),
        ('ZONED TIME', 'LOCAL TIME', '23:45:00+03:30', '03:15:00'),
        ('LOCAL TIME', 'ZONED TIME', '23:45:00', '23:45:00-02:15')
    ) AS cases(source_type, target_type, original, converted) LOOP
        source_text := format('%s %L', item.source_type, item.original);
        q := format('USE flow_closed MATCH (n:Person) RETURN {x:n,d:CASE WHEN n.i=1 THEN %s ELSE %L END} AS p
            NEXT LET r TYPED RECORD {x NODE,d %s} = p
            RETURN r IS TYPED RECORD {x NODE,d %s} AS ok, r AS visible',
            source_text, item.original, item.target_type, item.target_type);
        ASSERT (SELECT ok AND visible->'d' = to_jsonb(item.converted)
            AND pg_catalog.jsonb_typeof(visible->'x') = 'number' FROM gql.request(q) t(ok boolean, visible jsonb)), q;

        q := format('USE flow_closed MATCH (n:Person) RETURN {x:n,d:CASE WHEN n.i=2 THEN %s ELSE %L END} AS p
            NEXT LET r TYPED RECORD {x NODE,d %s} = p RETURN r AS visible',
            source_text, item.original, item.target_type);
        BEGIN
            PERFORM visible FROM gql.request(q) t(visible jsonb);
            RAISE EXCEPTION 'selected STRING accepted as projected temporal: %', q;
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            NULL;
        END;
        ROLLBACK;
    END LOOP;

    q := $q$USE flow_closed MATCH (n:Person)
        RETURN {x:n,d:CASE WHEN n.i=1 THEN ZONED TIME '23:45:00+03:30' ELSE '23:45:00+03:30' END} AS p
        NEXT LET r TYPED RECORD {x NODE,d LOCAL TIME} = p
        LET s TYPED RECORD {x NODE,d ZONED TIME} = r
        RETURN s IS TYPED RECORD {x NODE,d ZONED TIME} AS ok, s AS visible$q$;
    ASSERT (SELECT ok AND visible->'d' = '"03:15:00-02:15"'::jsonb
        FROM gql.request(q) t(ok boolean, visible jsonb)), q;

    PERFORM gql.request('SESSION RESET TIME ZONE');
END $projected_zone$;

-- Selected temporal types survive a scalar rename and a structured assignment.
DO $temporal_assign$
DECLARE q text;
        choice text;
        expected text;
        rejected text;
        chosen text;
        person constant text := 'NODE LABEL Person {i INT,s STRING}';
        projection constant text := 'USE flow_closed MATCH (n:Person) RETURN {x:n,d:%s} AS p';
BEGIN
    FOR chosen, expected, rejected IN VALUES ('1','DATE','STRING'), ('2','STRING','DATE') LOOP
        choice := format('CASE WHEN n.i=%s THEN DATE ''2026-12-19'' ELSE ''2026-12-19'' END', chosen);
        q := format(projection, choice) || format(
            ' NEXT RETURN p.d AS d NEXT RETURN d AS renamed
              NEXT RETURN renamed IS TYPED %s AS ok, renamed IS TYPED %s AS bad, renamed AS public_value',
            expected, rejected);
        ASSERT (SELECT ok AND NOT bad AND public_value = '"2026-12-19"'::jsonb
            FROM gql.request(q) t(ok boolean, bad boolean, public_value jsonb)), q;

        q := format(projection, choice) || format(
            ' NEXT LET r TYPED RECORD {x %s,d %s} = p
              RETURN r IS TYPED RECORD {x %s,d %s} AS ok, r AS visible',
            person, expected, person, expected);
        ASSERT (SELECT ok AND visible->'d' = '"2026-12-19"'::jsonb
            FROM gql.request(q) t(ok boolean, visible jsonb)), q;

        q := format(projection, choice) || format(
            ' NEXT LET r TYPED RECORD {x %s,d %s} = p RETURN r AS visible', person, rejected);
        BEGIN
            PERFORM visible FROM gql.request(q) AS t(visible jsonb);
            RAISE EXCEPTION 'selected type accepted incompatible structured assignment: %', q;
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            NULL;
        END;
        ROLLBACK;
    END LOOP;

    choice := 'CASE WHEN n.i=1 THEN NULL WHEN n.i=2 THEN DATE ''2026-12-19'' ELSE ''2026-12-19'' END';
    q := format(projection, choice) || ' NEXT RETURN p.d AS d NEXT RETURN d IS TYPED DATE AS nullable_value,
        d IS TYPED DATE NOT NULL AS required_value';
    ASSERT (SELECT nullable_value AND NOT required_value
        FROM gql.request(q) t(nullable_value boolean, required_value boolean)), q;

    q := format(projection, choice) || ' NEXT LET r TYPED RECORD {x NODE,d DATE} = p RETURN r AS visible';
    ASSERT (SELECT visible->'d' = 'null'::jsonb FROM gql.request(q) t(visible jsonb)), q;
    q := format(projection, choice) || ' NEXT LET r TYPED RECORD {x NODE,d DATE NOT NULL} = p RETURN r AS visible';
    BEGIN
        PERFORM visible FROM gql.request(q) AS t(visible jsonb);
        RAISE EXCEPTION 'selected NULL accepted required field: %', q;
    EXCEPTION WHEN SQLSTATE '22004' THEN
        NULL;
    END;
    ROLLBACK;

    choice := 'CASE WHEN n.i=1 THEN ZONED DATETIME ''2026-12-19T23:45:00+03:30''
        ELSE ''2026-12-19T23:45:00+03:30'' END';
    q := format(projection, choice) || ' NEXT RETURN p.d AS d NEXT RETURN d IS TYPED ZONED DATETIME AS ok,
        d IS TYPED STRING AS bad, d AS visible';
    ASSERT (SELECT ok AND NOT bad AND visible = '"2026-12-19T23:45:00+03:30"'::jsonb
        FROM gql.request(q) t(ok boolean, bad boolean, visible jsonb)), q;

    q := format(projection, choice) || ' NEXT LET r TYPED RECORD {x NODE,d ZONED DATETIME} = p
        RETURN r IS TYPED RECORD {x NODE,d ZONED DATETIME} AS ok, r AS visible';
    ASSERT (SELECT ok AND visible->'d' = '"2026-12-19T23:45:00+03:30"'::jsonb
        FROM gql.request(q) t(ok boolean, visible jsonb)), q;
END $temporal_assign$;

-- Check a selected temporal tag when a renamed scalar is assigned.
DO $projected_date_assignment$
DECLARE q text;
        base constant text := 'USE flow_closed MATCH (n:Person)
            RETURN {x:n,d:CASE WHEN n.i=%s THEN DATE ''2026-12-19'' ELSE ''2026-12-19'' END} AS p
            NEXT RETURN p.d AS d';
        null_base constant text := 'USE flow_closed MATCH (n:Person)
            RETURN {x:n,d:CASE WHEN n.i=1 THEN NULL WHEN n.i=2 THEN DATE ''2026-12-19''
            ELSE ''2026-12-19'' END} AS p NEXT RETURN p.d AS d';
BEGIN
    q := format(base, '1') || ' NEXT LET k TYPED DATE = d
        RETURN k IS TYPED DATE AS ok, k AS visible';
    ASSERT (SELECT ok AND visible = '"2026-12-19"'::jsonb
        FROM gql.request(q) t(ok boolean, visible jsonb)), q;

    q := format(base, '2') || ' NEXT RETURN d IS TYPED DATE AS ok';
    ASSERT (SELECT NOT ok FROM gql.request(q) t(ok boolean)), q;

    q := format(base, '2') || ' NEXT LET k TYPED DATE = d RETURN k IS TYPED DATE AS v';
    BEGIN
        PERFORM v FROM gql.request(q) t(v boolean);
        RAISE EXCEPTION 'incompatible DATE assignment succeeded: %', q;
    EXCEPTION WHEN SQLSTATE '22G03' THEN
        NULL;
    END;
    ROLLBACK;

    q := format(base, '2') || ' NEXT LET k TYPED DATE = d RETURN k AS v';
    BEGIN
        PERFORM v FROM gql.request(q) t(v jsonb);
        RAISE EXCEPTION 'incompatible DATE assignment was returned: %', q;
    EXCEPTION WHEN SQLSTATE '22G03' THEN
        NULL;
    END;
    ROLLBACK;

    q := null_base || ' NEXT LET k TYPED DATE = d RETURN k IS TYPED DATE AS ok,
        k IS TYPED DATE NOT NULL AS required_value, k AS visible';
    ASSERT (SELECT ok AND NOT required_value AND visible IS NULL
        FROM gql.request(q) t(ok boolean, required_value boolean, visible jsonb)), q;

    q := null_base || ' NEXT LET k TYPED DATE NOT NULL = d RETURN k IS TYPED DATE AS ok';
    BEGIN
        PERFORM ok FROM gql.request(q) t(ok boolean);
        RAISE EXCEPTION 'NULL accepted by a material DATE assignment: %', q;
    EXCEPTION WHEN SQLSTATE '22004' THEN
        NULL;
    END;
    ROLLBACK;
END $projected_date_assignment$;

-- §22.20 SR 5(m,u-w). Every pair alone is orderable. All permutations
-- (including duplicate members) must give the same diagnostic for the triple.
DO $$
DECLARE
    a text;
    b text;
    c text;
    members text[] := ARRAY['(:L&M {x FLOAT})','(:L {x INT32})','(:N {x INT64})'];
    detail text;
    prior text;
    q text;
BEGIN
    FOR a,b,c IN SELECT x,y,z FROM unnest(members) x, unnest(members) y, unnest(members) z
        WHERE x<>y AND y<>z AND x<>z LOOP
        q := 'USE flow_closed MATCH (n:Person) RETURN n IS TYPED ' || a || ' | ' || b;
        ASSERT (SELECT NOT v FROM gql.request(q || ' AS v') AS t(v boolean));
        BEGIN
            PERFORM FROM gql.request(q || ' | ' || c || ' | ' || a || ' AS v') AS t(v boolean);
            RAISE EXCEPTION 'precedence cycle accepted';
        EXCEPTION WHEN feature_not_supported THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail LIKE 'Precedence cycle%' AND (prior IS NULL OR detail=prior), detail;
            prior := detail;
        END;
    END LOOP;
    ASSERT prior IS NOT NULL;
    ASSERT (SELECT v FROM gql.request('USE flow_closed MATCH (n:Person) RETURN n IS TYPED NODE | ' ||
        array_to_string(members,' | ') || ' AS v') AS t(v boolean));
END $$;
DO $$
BEGIN
    PERFORM gql.request('DROP GRAPH flow_map');
    PERFORM gql.execute_ddl('DROP GRAPH flow_old');
    PERFORM gql.execute_ddl('DROP GRAPH flow_closed');
END $$;
-- §20.7. Bind a selected temporal or string leaf exactly once.
-- A type test on its containing structure has the same information
-- as the corresponding scalar test.
DO $temporal_choice_fields$
DECLARE
    c record;
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH temporal_choice_graph ANY');
    PERFORM gql.request('USE temporal_choice_graph INSERT (:N {p:TRUE})');
    FOR c IN SELECT * FROM (VALUES
        ('{d:CASE WHEN n.p THEN DATE ''2026-12-19'' ELSE ''s'' END}',
         'RECORD {d DATE}',true),
        ('{d:CASE WHEN n.p THEN DATE ''2026-12-19'' ELSE ''s'' END}',
         'RECORD {d STRING}',false),
        ('{d:CASE WHEN NOT n.p THEN DATE ''2026-12-19'' ELSE ''s'' END}',
         'RECORD {d STRING}',true),
        ('{d:CASE WHEN NOT n.p THEN DATE ''2026-12-19'' ELSE ''s'' END}',
         'RECORD {d DATE}',false),
        ('{d:CASE n.p WHEN TRUE THEN DATE ''2026-12-19'' ELSE ''s'' END}',
         'RECORD {d DATE}',true),
        ('{d:CASE n.p WHEN FALSE THEN DATE ''2026-12-19'' ELSE ''s'' END}',
         'RECORD {d DATE}',false),
        ('{d:COALESCE(CASE WHEN n.p THEN DATE ''2026-12-19'' END,''s'')}',
         'RECORD {d DATE}',true),
        ('{d:COALESCE(CAST(NULL AS DATE),''s'')}','RECORD {d STRING}',true),
        ('{d:[CASE WHEN n.p THEN DATE ''2026-12-19'' ELSE ''s'' END]}',
         'RECORD {d LIST<DATE>}',true),
        ('[{d:CASE WHEN n.p THEN DATE ''2026-12-19'' ELSE ''s'' END}]',
         'LIST<RECORD {d STRING}>',false),
        ('{d:CASE WHEN n.p THEN CAST(NULL AS DATE) ELSE ''s'' END}',
         'RECORD {d DATE}',true),
        ('{d:CASE WHEN n.p THEN CAST(NULL AS DATE) ELSE ''s'' END}',
         'RECORD {d DATE NOT NULL}',false),
        ('{d:CASE WHEN n.p THEN DATE ''2026-12-19'' ELSE ''s'' END}',
         'RECORD {d DATE}|RECORD {d STRING}',true)
    ) t(value, target, expected) LOOP
        q := 'USE temporal_choice_graph MATCH (n:N) RETURN ' ||
             c.value || ' IS TYPED ' || c.target || ' AS v';
        ASSERT (SELECT v FROM gql.request(q) AS t(v boolean)) IS NOT DISTINCT FROM c.expected, q;
    END LOOP;
    PERFORM gql.request('DROP GRAPH temporal_choice_graph');
END $temporal_choice_fields$;

-- §20.9 SR 8 and GR 7. A native reference extremum uses the
-- complete reference order and retains the selected reference across NEXT.
DO $reference_extrema$
DECLARE
    args gql.parameter[];
    outer_first boolean;
    left_id gql.graphid;
    right_id gql.graphid;
BEGIN
    PERFORM gql.request('CREATE GRAPH extrema_left ANY CREATE GRAPH extrema_right ANY');
    PERFORM gql.request('USE extrema_left INSERT (:E)-[:R {k:1}]->(:E)');
    PERFORM gql.request('USE extrema_right INSERT (:E)-[:R {k:1}]->(:E)');
    PERFORM gql.request('USE extrema_left INSERT (:N {k:1})');
    PERFORM gql.request('USE extrema_right INSERT (:N {k:1}),(:N {k:2})');
    PERFORM gql.request('USE extrema_right INSERT (:E)-[:R {k:2}]->(:E),(:E)-[:R {k:3}]->(:E)');
    SELECT id INTO STRICT left_id FROM gql.request(
        'USE extrema_left MATCH (n:N) RETURN GRAPH_ID(n) AS id') t(id gql.graphid);
    SELECT id INTO STRICT right_id FROM gql.request(
        'USE extrema_right MATCH (n:N) WHERE n.k=1 RETURN GRAPH_ID(n) AS id') t(id gql.graphid);
    ASSERT left_id=right_id;
    args := ARRAY[ROW('outer',gql.pack_node_reference('extrema_left',left_id))::gql.parameter];
    outer_first := gql._compare_references((args[1]).value,
                                           gql.pack_node_reference('extrema_right',right_id))<0;
    ASSERT (SELECT (chosen).graph='extrema_right' AND (chosen).id=right_id FROM gql.request(
        'USE extrema_right MATCH (m:N),(n:N) WHERE m.k=1 AND n.k=2
         RETURN CASE WHEN m.k=1 THEN m ELSE n END AS chosen') t(chosen gql.typed_node_value));
    ASSERT (SELECT left_ok AND right_ok FROM gql.request(
        'USE extrema_right MATCH (m:N),(n:N) WHERE m.k=1 AND n.k=2
         RETURN COALESCE($outer,m)=$outer AS left_ok,
                COALESCE(NULLIF(m,$outer),n)<>$outer AS right_ok',args) t(left_ok bool,right_ok bool));
    ASSERT (SELECT c=2 AND is_low=outer_first AND is_high=(NOT outer_first) FROM gql.request(
        'USE extrema_right MATCH (m:N) LET v=CASE WHEN m.k=1 THEN m ELSE $outer END
        RETURN MIN(v) AS lo, MAX(v) AS hi, COUNT(DISTINCT v) AS c GROUP BY ()
        NEXT RETURN lo=$outer AS is_low, hi=$outer AS is_high,c',args)
        t(is_low bool,is_high bool,c bigint));
    ASSERT (SELECT hit FROM gql.request(
        'USE extrema_right MATCH (m:N) WHERE m.k=1
        RETURN MIN(COALESCE(m,$outer)) AS lo NEXT RETURN lo<>$outer AS hit',args) t(hit bool));
    ASSERT (SELECT no_low AND no_high FROM gql.request(
        'USE extrema_right MATCH (m:Missing)
        RETURN MIN(COALESCE(m,$outer)) AS lo, MAX(COALESCE(m,$outer)) AS hi GROUP BY ()
        NEXT RETURN lo IS NULL AS no_low, hi IS NULL AS no_high',args) t(no_low bool,no_high bool));

    SELECT id INTO STRICT left_id FROM extrema_left.edges;
    SELECT id INTO STRICT right_id FROM gql.request(
        'USE extrema_right MATCH ()-[r:R]->() WHERE r.k=1 RETURN GRAPH_ID(r) AS id') t(id gql.graphid);
    ASSERT left_id=right_id;
    args := ARRAY[ROW('outer',gql.pack_edge_reference('extrema_left',left_id))::gql.parameter];
    outer_first := gql._compare_references((args[1]).value,
                                           gql.pack_edge_reference('extrema_right',right_id))<0;
    ASSERT (SELECT c=2 AND is_low=outer_first AND is_high=(NOT outer_first) FROM gql.request(
        'USE extrema_right MATCH ()-[r:R]->()
        LET v=CASE WHEN r.k=1 THEN r WHEN r.k=2 THEN $outer ELSE NULL END
        RETURN MIN(DISTINCT v) AS lo, MAX(DISTINCT v) AS hi, COUNT(DISTINCT v) AS c GROUP BY ()
        NEXT RETURN lo=$outer AS is_low, hi=$outer AS is_high,c',args)
        t(is_low bool,is_high bool,c bigint));
    PERFORM gql.request('DROP GRAPH extrema_left DROP GRAPH extrema_right');
END $reference_extrema$;

-- §§14.2 and 21.2. A bare NULL acquires the reference type of a
-- material arm. Even a prefix of only NULLs can take that context.
DO $reference_union$
DECLARE
    kind text;
    carrier regtype;
    a gql.property_scalar;
    b gql.property_scalar;
    args gql.parameter[];
    item record;
    actual bigint[];
BEGIN
    PERFORM gql.request('CREATE GRAPH ref_union_left ANY CREATE GRAPH ref_union_right ANY');
    PERFORM gql.request('USE ref_union_left INSERT (:A)-[:R]->(:B)');
    PERFORM gql.request('USE ref_union_right INSERT (:A)-[:R]->(:B)');
    FOREACH kind IN ARRAY ARRAY['node','edge'] LOOP
        IF kind='node' THEN
            SELECT gql.pack_node_reference('ref_union_left',id) INTO STRICT a
                FROM ref_union_left.nodes ORDER BY id LIMIT 1;
            SELECT gql.pack_node_reference('ref_union_right',id) INTO STRICT b
                FROM ref_union_right.nodes ORDER BY id LIMIT 1;
        ELSE
            SELECT gql.pack_edge_reference('ref_union_left',id) INTO STRICT a FROM ref_union_left.edges;
            SELECT gql.pack_edge_reference('ref_union_right',id) INTO STRICT b FROM ref_union_right.edges;
        END IF;
        carrier := format('gql.%s_reference',kind)::regtype;
        args := ARRAY[ROW('a',a)::gql.parameter,ROW('b',b)::gql.parameter,
            ROW('absent',gql.pack_null_parameter(carrier))::gql.parameter];
        FOR item IN SELECT * FROM (VALUES
            ('RETURN $a AS v UNION ALL RETURN $b AS v', ARRAY[2,0,1,1]::bigint[]),
            ('RETURN NULL AS v UNION ALL RETURN $a AS v', ARRAY[2,1,1,0]::bigint[]),
            ('RETURN $a AS v UNION ALL RETURN NULL AS v', ARRAY[2,1,1,0]::bigint[]),
            ('RETURN $a AS v UNION ALL RETURN $absent AS v', ARRAY[2,1,1,0]::bigint[]),
            ('RETURN $absent AS v UNION ALL RETURN $a AS v', ARRAY[2,1,1,0]::bigint[]),
            ('RETURN NULL AS v UNION ALL RETURN NULL AS v UNION ALL RETURN $a AS v',
                ARRAY[3,2,1,0]::bigint[]),
            ('RETURN NULL AS v UNION ALL RETURN $a AS v LIMIT 0', ARRAY[1,1,0,0]::bigint[]),
            ('RETURN $a AS v UNION ALL RETURN NULL AS v UNION ALL RETURN $b AS v',
                ARRAY[3,1,1,1]::bigint[]),
            ('RETURN $a AS v UNION ALL RETURN $b AS v UNION ALL RETURN $a AS v UNION ALL RETURN NULL AS v',
                ARRAY[4,1,2,1]::bigint[]),
            ('RETURN NULL AS v UNION RETURN $a AS v UNION RETURN NULL AS v', ARRAY[2,1,1,0]::bigint[])
        ) t(source,want) LOOP
            EXECUTE format('SELECT ARRAY[count(*),count(*) FILTER (WHERE v IS NULL),
                count(*) FILTER (WHERE gql._compare_references(v,$3)=0),
                count(*) FILTER (WHERE gql._compare_references(v,$4)=0)]
                FROM gql.request($1,$2) t(v %s)',carrier)
                INTO STRICT actual USING item.source,args,a,b;
            ASSERT actual=item.want,kind||' '||item.source;
        END LOOP;
        ASSERT (SELECT n=3 AND d=2 FROM gql.request(
            'RETURN NULL AS v UNION ALL RETURN $a AS v UNION ALL RETURN $b AS v
            NEXT RETURN COUNT(*) AS n, COUNT(DISTINCT v) AS d GROUP BY ()',args) t(n bigint,d bigint));
    END LOOP;
    PERFORM gql.request('DROP GRAPH ref_union_left DROP GRAPH ref_union_right');
END $reference_union$;

-- §§4.8.1 and 15.2. Fixed CALL input and local MATCH values retain
-- their referents even when two graphs assign the same local identifier.
CREATE FUNCTION pg_temp.check_native_reference_pair(text,text) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_native_reference_pair' LANGUAGE C STRICT;

DO $call_reference_choice$
DECLARE
    caller text := 'USE call_ref_left MATCH (n:N) ';
    callee text := 'USE call_ref_right MATCH (m:N) ';
    choice text := 'CASE WHEN m.k=1 THEN m ELSE n END';
    extrema text;
BEGIN
    PERFORM gql.request('CREATE GRAPH call_ref_left ANY CREATE GRAPH call_ref_right ANY');
    ASSERT pg_temp.check_native_reference_pair('call_ref_left','call_ref_right');
    PERFORM gql.request('USE call_ref_left INSERT (:N {k:1})-[:R {k:1}]->(:E)');
    PERFORM gql.request('USE call_ref_right INSERT (:N {k:1})-[:R {k:1}]->(:E)');
    PERFORM gql.request('USE call_ref_right INSERT (:N {k:2})-[:R {k:2}]->(:E)');
    ASSERT (SELECT id FROM call_ref_left.nodes WHERE labels=ARRAY['N']) =
           (SELECT id FROM call_ref_right.nodes WHERE labels=ARRAY['N'] AND
            gql._property_frame_to_jsonb(gql.get_property_scalar(properties,'k'))='1'::jsonb);
    ASSERT (SELECT id FROM call_ref_left.edges) =
           (SELECT id FROM call_ref_right.edges WHERE
            gql._property_frame_to_jsonb(gql.get_property_scalar(properties,'k'))='1'::jsonb);
    ASSERT (SELECT count(*)=2 AND count(*) FILTER (WHERE same_ref)=1 FROM gql.request(
        caller || 'CALL (n) { ' || callee || 'RETURN ' || choice || ' AS chosen }
                  RETURN chosen=n AS same_ref') t(same_ref bool));

    -- Each inner MATCH can have the same local ID as the fixed binding
    -- from the caller. Both comparisons still use the referent's graph.
    ASSERT (SELECT count(*)=2 AND bool_and(hit) FROM gql.request(
        caller || 'CALL (n) { ' || callee || 'WHERE m<>n RETURN TRUE AS hit }
                  RETURN hit') t(hit bool));
    ASSERT (SELECT count(*)=2 AND bool_and(hit) FROM gql.request(
        'USE call_ref_left MATCH ()-[r:R]->()
         CALL (r) { USE call_ref_right MATCH ()-[s:R]->() WHERE s<>r RETURN TRUE AS hit }
         RETURN hit') t(hit bool));

    extrema := callee || 'LET chosen=' || choice ||
        ' RETURN MIN(chosen) AS lo,MAX(chosen) AS hi,COUNT(DISTINCT chosen) AS c GROUP BY ()';
    ASSERT (SELECT hit FROM gql.request(
        caller || 'CALL (n) { ' || extrema || ' }
                  RETURN c=2 AND ((lo=n AND hi<>n) OR (hi=n AND lo<>n)) AS hit') t(hit bool));
    ASSERT (SELECT hit FROM gql.request(
        caller || 'RETURN EXISTS { CALL { ' || extrema || ' }
           FILTER WHERE c=2 AND ((lo=n AND hi<>n) OR (hi=n AND lo<>n))
           RETURN TRUE AS found } AS hit') t(hit bool));

    ASSERT (SELECT count(*)=2 AND count(*) FILTER (WHERE same_ref)=1 FROM gql.request(
        caller || 'CALL (n) { RETURN n.k=1 AS original }
                  CALL (n) { ' || callee || 'RETURN ' || choice || ' AS chosen }
                  RETURN original AND chosen=n AS same_ref') t(same_ref bool));
    ASSERT (SELECT (published).id=(SELECT id FROM call_ref_left.nodes WHERE labels=ARRAY['N'])
        FROM gql.request(caller || 'CALL (n) { RETURN n AS chosen } RETURN chosen AS published')
        t(published gql.typed_node_value));

    ASSERT (SELECT count(*)=2 AND count(*) FILTER (WHERE missing)=1 FROM gql.request(
        'USE call_ref_left MATCH (seed:N) OPTIONAL MATCH (n:Missing)
         CALL (n) { ' || callee || 'RETURN ' || choice || ' AS chosen }
         RETURN chosen IS NULL AS missing') t(missing bool));
    ASSERT (SELECT hit FROM gql.request(
        caller || 'OPTIONAL CALL (n) { USE call_ref_right MATCH (m:Missing)
                   RETURN ' || choice || ' AS chosen }
                   RETURN chosen IS NULL AND n.k=1 AS hit') t(hit bool));

    ASSERT (SELECT count(*)=2 AND count(*) FILTER (WHERE same_ref)=1 FROM gql.request(
        'USE call_ref_left MATCH ()-[r:R]->()
         CALL (r) { USE call_ref_right MATCH ()-[s:R]->()
                    RETURN CASE WHEN s.k=1 THEN s ELSE r END AS chosen }
         RETURN chosen=r AS same_ref') t(same_ref bool));
    PERFORM gql.request('DROP GRAPH call_ref_left DROP GRAPH call_ref_right');
END $call_reference_choice$;


-- §20.9. Compare published extrema through NEXT or CALL while preserving the SQL image.
SET client_min_messages = warning;
\set VERBOSITY sqlstate
DO $published_reference_extrema$
DECLARE
    kind record;
    sample record;
    left_id gql.graphid;
    right_id gql.graphid;
    right_max gql.graphid;
    params gql.parameter[];
    ref_name text;
    head text;
    from_match text;
    aggregate_body text;
    one_body text;
    empty_body text;
    same_call text;
    cross_call text;
    observed text[];
    published text[];
    want_order boolean;
    image_type text;
BEGIN
    PERFORM gql.request('CREATE GRAPH extrema_left ANY CREATE GRAPH extrema_right ANY');
    PERFORM gql.request('USE extrema_left INSERT (:N {k:1}),(:N {k:2}),()-[:R {k:1}]->(),()-[:R {k:2}]->()');
    PERFORM gql.request('USE extrema_right INSERT (:N {k:1}),(:N {k:2}),()-[:R {k:1}]->(),()-[:R {k:2}]->()');
    FOR kind IN SELECT * FROM (VALUES
        ('node','(n:N)','(m:N)','(m:Missing)','extrema_left.nodes','extrema_right.nodes'),
        ('edge','()-[n:R]->()','()-[m:R]->()','()-[m:Missing]->()',
            'extrema_left.edges','extrema_right.edges')
    ) AS t(name,outer_match,inner_match,empty_match,left_rel,right_rel) LOOP
        EXECUTE 'SELECT id FROM '||kind.left_rel||' WHERE gql.get_property_scalar(properties,''k'')=gql.pack_property_scalar(1)'
            INTO STRICT left_id;
        EXECUTE 'SELECT id FROM '||kind.right_rel||' WHERE gql.get_property_scalar(properties,''k'')=gql.pack_property_scalar(1)'
            INTO STRICT right_id;
        EXECUTE 'SELECT id FROM '||kind.right_rel||' WHERE gql.get_property_scalar(properties,''k'')=gql.pack_property_scalar(2)'
            INTO STRICT right_max;
        ASSERT left_id=right_id AND right_id<right_max,kind.name;

        ref_name := kind.name||'_reference';
        image_type := 'gql.typed_'||kind.name||'_value';
        EXECUTE format('SELECT ARRAY[ROW(''p'',gql.pack_%1$s(''extrema_left'',$1))::gql.parameter,
            ROW(''blank'',gql.pack_null_parameter(%2$L))::gql.parameter],
            gql._compare_references(gql.pack_%1$s(''extrema_right'',$2),gql.pack_%1$s(''extrema_left'',$1))<0',
            ref_name,'gql.'||ref_name) USING left_id,right_id INTO params,want_order;

        head := 'USE extrema_left MATCH '||kind.outer_match||' WHERE n.k=1 ';
        from_match := 'MATCH '||kind.inner_match;
        aggregate_body := from_match||' RETURN MIN(m) AS lo,MAX(m) AS hi GROUP BY ()';
        one_body := from_match||' WHERE m.k=1 RETURN MIN(m) AS lo,MAX(m) AS hi GROUP BY ()';
        empty_body := 'MATCH '||kind.empty_match||' RETURN MIN(m) AS lo,MAX(m) AS hi GROUP BY ()';
        same_call := head||'CALL (n) { ';
        cross_call := same_call||'USE extrema_right ';

        -- Read the actual SQL carrier only at the outer execution boundary.
        FOR sample IN SELECT * FROM (VALUES
            ('same graph','USE extrema_left '||aggregate_body,'extrema_left',left_id),
            ('cross graph',cross_call||aggregate_body||' } RETURN lo,hi','extrema_right',right_id),
            ('cross empty group',cross_call||empty_body||' } RETURN lo,hi',NULL,NULL)
        ) AS t(label,query,graph,first_id) LOOP
            EXECUTE format('SELECT ARRAY[(lo).graph,(hi).graph,(lo).id::text,(hi).id::text]
                FROM gql.request($1) t(lo %1$s,hi %1$s)',image_type)
                USING sample.query INTO STRICT published;
            ASSERT published IS NOT DISTINCT FROM ARRAY[sample.graph,sample.graph,
                sample.first_id::text,CASE WHEN sample.graph IS NOT NULL THEN right_max::text END],sample.label;
        END LOOP;

        FOR sample IN SELECT * FROM (VALUES
            ('raw match vs native parameter, same',head||'RETURN n=$p AS a,n<>$p AS b,n<$p AS c',
                ARRAY['true','false','false']),
            ('raw match vs native parameter, cross','USE extrema_right '||from_match||
                ' WHERE m.k=1 RETURN m=$p AS a,m<>$p AS b,m<$p AS c',ARRAY['false','true',want_order::text]),
            ('aggregate alias vs native parameter, same','USE extrema_left '||one_body||
                ' NEXT RETURN lo=$p AS a,hi<>$p AS b,$p<hi AS c',ARRAY['true','false','false']),
            ('aggregate alias vs native parameter, cross','USE extrema_right '||one_body||
                ' NEXT RETURN lo=$p AS a,hi<>$p AS b,lo<$p AS c',ARRAY['false','true',want_order::text]),
            ('aggregate alias vs typed null parameter','USE extrema_left '||one_body||
                ' NEXT RETURN lo=$blank AS a,$blank<hi AS b,lo IS NOT NULL AS c',ARRAY[NULL,NULL,'true']),
            ('unit aggregate alias vs native parameter, cross','USE extrema_right '||from_match||
                ' WHERE m.k=1 RETURN MIN(m) AS lo,MAX(m) AS hi NEXT RETURN lo=$p AS a,hi<>$p AS b,lo<$p AS c',
                ARRAY['false','true',want_order::text]),
            ('same graph CALL alias vs original match',same_call||aggregate_body||
                ' } RETURN lo=n AS a,n<>hi AS b,lo<hi AS c',ARRAY['true','true','true']),
            ('cross graph direct CALL value vs original match',cross_call||from_match||
                ' WHERE m.k=1 RETURN m AS lo } RETURN lo=n AS a,n<>lo AS b,lo<n AS c',
                ARRAY['false','true',want_order::text]),
            ('cross graph CALL alias vs original match',cross_call||one_body||
                ' } RETURN lo=n AS a,n<>hi AS b,lo<n AS c',ARRAY['false','true',want_order::text]),
            ('cross graph CALL alias vs alias',cross_call||aggregate_body||
                ' } RETURN lo=hi AS a,hi<>lo AS b,lo<hi AS c',ARRAY['false','true','true']),
            ('cross graph CALL alias vs native parameter',cross_call||one_body||
                ' } RETURN lo=$p AS a,$p<>hi AS b,lo<$p AS c',ARRAY['false','true',want_order::text]),
            ('same graph empty CALL alias vs original match',same_call||empty_body||
                ' } RETURN lo=n AS a,n<hi AS b,lo IS NULL AS c',ARRAY[NULL,NULL,'true']),
            ('same graph null CALL inputs vs original match',same_call||'OPTIONAL '||empty_body||
                ' } RETURN lo=n AS a,n<hi AS b,lo IS NULL AS c',ARRAY[NULL,NULL,'true']),
            ('cross graph empty CALL alias vs original match',cross_call||empty_body||
                ' } RETURN lo=n AS a,n<hi AS b,lo IS NULL AS c',ARRAY[NULL,NULL,'true']),
            ('cross graph empty CALL alias vs native parameter',cross_call||empty_body||
                ' } RETURN lo=$p AS a,$p<hi AS b,lo IS NULL AS c',ARRAY[NULL,NULL,'true'])
        ) AS t(label,query,expected) LOOP
            SELECT ARRAY[a::text,b::text,c::text] INTO STRICT observed
            FROM gql.request(sample.query,params) t(a boolean,b boolean,c boolean);
            ASSERT observed IS NOT DISTINCT FROM sample.expected,sample.label;
        END LOOP;
    END LOOP;
    PERFORM gql.request('DROP GRAPH extrema_left DROP GRAPH extrema_right');
END $published_reference_extrema$;
\set VERBOSITY default
SET client_min_messages = error;


-- §15.1. Move reference columns with YIELD aliases and keep them through NEXT.
DO $reference_aliases$
DECLARE
    h text := 'USE alias_left MATCH (n:N) ';
    b text := 'USE alias_right MATCH (m:N) WHERE m.k=1 ';
    p gql.parameter[];
    c gql.graphid;
    test record;
    actual bool;
BEGIN
    PERFORM gql.request('CREATE GRAPH alias_left ANY CREATE GRAPH alias_right ANY');
    PERFORM gql.request('USE alias_left INSERT (:N {k:1})');
    PERFORM gql.request('USE alias_right INSERT (:N {k:1}),(:N {k:2})');
    SELECT id INTO STRICT c FROM alias_left.nodes;
    p := ARRAY[ROW('p',gql.pack_node_reference('alias_left',c))::gql.parameter];
    FOR test IN SELECT * FROM (VALUES
        ('CALL after scalar declaration', h||'CALL (n) { VALUE v=7 '||b||
         'RETURN CASE WHEN v=7 THEN m ELSE n END AS chosen } RETURN chosen<>n AS hit'),
        ('direct local alias', h||'CALL (n) { VALUE kept=n '||b||
         'RETURN CASE WHEN m.k=1 THEN m ELSE kept END AS chosen } RETURN chosen<>n AS hit'),
        ('multiple declaration rows', h||'CALL (n) { VALUE p1=n VALUE p2=p1
           CALL (p2) { RETURN p2=$p AS checked } RETURN checked } RETURN checked AS hit'),
        ('CALL YIELD reorders', h||'CALL (n) { '||b||
         'RETURN MIN(m) AS lo,MAX(m) AS hi GROUP BY () } YIELD hi AS last,lo AS first
          RETURN first<>n AND last<>n AND first=last AS hit'),
        ('CALL YIELD from imported row', h||
         'CALL (n) { RETURN n AS chosen } YIELD chosen AS a RETURN a=$p AS hit'),
        ('double NEXT', b||'RETURN m AS matched NEXT RETURN matched AS renamed NEXT RETURN renamed<>$p AS hit'),
        ('NEXT YIELD', b||'RETURN MIN(m) AS original GROUP BY () NEXT YIELD original AS renamed RETURN renamed<>$p AS hit'),
        ('another CALL', h||'CALL (n) { '||b||'RETURN m AS matched } YIELD matched AS picked
         CALL (picked,n) { RETURN picked<>n AS distinct_values } RETURN distinct_values AS hit'),
        ('OPTIONAL CALL YIELD', h||'OPTIONAL CALL (n) { USE alias_right MATCH (m:Missing) RETURN m AS matched }
         YIELD matched AS renamed RETURN (renamed=n) IS UNKNOWN AND renamed IS NULL AS hit')
    ) AS t(label,source) LOOP
        SELECT hit INTO STRICT actual FROM gql.request(test.source,p) t(hit bool);
        ASSERT actual,test.label;
    END LOOP;
    PERFORM gql.request('DROP GRAPH alias_left DROP GRAPH alias_right');
END $reference_aliases$;


-- §§19.3 and 20.5–20.7. Evaluate CALL references in conditional expressions.
DO $call_reference_operands$
DECLARE
    starts text := 'USE expr_left MATCH (n:N) ';
    inner_match text := 'USE expr_right MATCH (m:N) ';
    c record;
    observed boolean;
BEGIN
    PERFORM gql.request('CREATE GRAPH expr_left ANY CREATE GRAPH expr_right ANY');
    PERFORM gql.request('USE expr_left INSERT (:N {v:1})');
    PERFORM gql.request('USE expr_right INSERT (:N {v:1})');
    FOR c IN SELECT * FROM (VALUES
        ('NULLIF',starts||'CALL (n) { '||inner_match||
            'RETURN NULLIF(m,n) AS exposed } RETURN exposed<>n AS hit'),
        ('COALESCE',starts||'CALL (n) { '||inner_match||
            'RETURN COALESCE(n,m) AS exposed } RETURN exposed=n AS hit'),
        ('simple CASE',starts||'CALL (n) { '||inner_match||
            'RETURN CASE n WHEN m THEN FALSE ELSE TRUE END AS differs } RETURN differs AS hit'),
        ('simple CASE suffix',starts||'CALL (n) { '||inner_match||
            'RETURN CASE n WHEN =m, IS NULL THEN FALSE ELSE TRUE END AS differs } RETURN differs AS hit'),
        ('optional fixed COALESCE','USE expr_left MATCH (anchor:N) OPTIONAL MATCH (n:Missing)
            CALL (n) { '||inner_match||'RETURN COALESCE(n,m) AS exposed }
            RETURN exposed IS NOT NULL AND exposed<>anchor AS hit'),
        ('NULLIF self','USE expr_left MATCH (n:N) CALL (n) { '||inner_match||
            'RETURN NULLIF(n,n) AS absent } RETURN absent IS NULL AS hit')
    ) AS t(label,source) LOOP
        SELECT hit INTO STRICT observed FROM gql.request(c.source) t(hit bool);
        ASSERT observed,c.label;
    END LOOP;
    PERFORM gql.request('DROP GRAPH expr_left DROP GRAPH expr_right');
END $call_reference_operands$;

DROP EXTENSION pg_gql;
SELECT 'type flow checked';
