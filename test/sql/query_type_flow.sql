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

-- §20.9. Force one group containing both rows. Ordering of the list is
-- immaterial. Testing LIST<A|B> is different from testing LIST<A>|LIST<B>.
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
    FOREACH q IN ARRAY ARRAY[
        'USE flow_closed MATCH (n:Person) LET k TYPED NODE LABEL City = n RETURN k IS TYPED NODE',
        'LET x TYPED TABLE {a STRING} = TABLE { RETURN 1 AS a } RETURN x IS TYPED TABLE'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q || ' AS v') AS t(v boolean);
            RAISE EXCEPTION 'invalid constrained reference assignment succeeded: %', q;
        EXCEPTION WHEN SQLSTATE '22G0W' THEN NULL;
        END;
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
    PERFORM gql.request($q$USE flow_old MATCH (n:X) SET n.v = CASE WHEN n.i=1 THEN 1 ELSE 'x' END,
        n.lst=[CASE WHEN TRUE THEN 1 ELSE FALSE END], n.a=CASE WHEN TRUE THEN [1] ELSE [2.00] END$q$);
    ASSERT (SELECT count(*) = 2 AND bool_and(properties->'v' =
        CASE WHEN properties->>'i' = '1' THEN '1'::jsonb ELSE '"x"'::jsonb END
        AND properties->>'a'='[1.00]' AND properties->>'lst'='[1]') FROM flow_old.nodes);
    PERFORM gql.request('USE flow_old INSERT (:Z {v:COALESCE(1,FALSE,2.00)})');
    ASSERT (SELECT properties->>'v'='1.00' FROM flow_old.nodes WHERE labels=ARRAY['Z']);
END $$;

-- §4.13. Test the actual referent, not just its base type or graph declaration.
DO $$
DECLARE
    item record;
    hit boolean;
    args gql.parameter[];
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
    ASSERT (SELECT v FROM gql.request('RETURN $n IS TYPED NODE LABEL X {i INT,f FLOAT,s STRING} AS v',
        args) AS t(v boolean));
    PERFORM gql.request('USE flow_map MATCH (n:X) SET n.v=CASE WHEN n.i=1 THEN n.f ELSE n.s END,
        n.a=COALESCE(1,FALSE,2e0), n.k=NULL');
    ASSERT (SELECT NOT v FROM gql.request('RETURN $n IS TYPED NODE LABEL X {i INT,f FLOAT,s STRING} AS v',
        args) AS t(v boolean));
    ASSERT (SELECT count(*)=2 AND bool_and(t.hit) FROM gql.request('USE flow_map MATCH (n:X)
        RETURN n IS TYPED NODE LABEL X {i INT,f FLOAT,s STRING,v FLOAT,a FLOAT,k INT}
            | NODE LABEL X {i INT,f FLOAT,s STRING,v STRING,a FLOAT,k INT} AS hit') AS t(hit boolean));
    ASSERT (SELECT bool_and(NOT t.hit) FROM gql.request('USE flow_map MATCH (n:X)
        RETURN n IS TYPED NODE LABEL X {i INT,f FLOAT,s STRING,v FLOAT,a FLOAT,m INT} AS hit') AS t(hit boolean));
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
END $$;

-- Read an edge through its SQL reference, change direction, and retest.
DO $$
DECLARE
    args gql.parameter[];
    q text;
BEGIN
    PERFORM gql.request('USE flow_map INSERT (:P {x:1})-[:E {i:1}]->(:Q {x:2})');
    SELECT ARRAY[ROW('e',gql.pack_edge_reference('flow_map',id))::gql.parameter]
        INTO STRICT args FROM flow_map.edges;
    ASSERT (SELECT v FROM gql.request('RETURN $e IS TYPED (:P {x INT})-[:E {i INT}]->(:Q {x INT}) AS v',
        args) AS t(v boolean));
    ASSERT (SELECT NOT v FROM gql.request('RETURN $e IS TYPED (:P {x STRING})-[:E {i INT}]->(:Q) AS v',
        args) AS t(v boolean));
    UPDATE flow_map.edges SET directed=false;
    ASSERT (SELECT NOT v FROM gql.request('RETURN $e IS TYPED (:P)-[:E {i INT}]->(:Q) AS v',
        args) AS t(v boolean));
    FOREACH q IN ARRAY ARRAY['(:P)~[:E {i INT}]~(:Q)','(:Q)~[:E {i INT}]~(:P)'] LOOP
        ASSERT (SELECT v FROM gql.request('RETURN $e IS TYPED ' || q || ' AS v',args) AS t(v boolean));
    END LOOP;
    DELETE FROM flow_map.edges;
    BEGIN
        PERFORM FROM gql.request('RETURN $e IS TYPED (:Q)~[:E {i INT}]~(:P) AS v',args) AS t(v boolean);
        RAISE EXCEPTION 'stale edge passed a constrained reference predicate';
    EXCEPTION WHEN SQLSTATE '22G11' THEN NULL;
    END;
    ASSERT (SELECT v FROM gql.query('flow_closed','MATCH (n:Person) RETURN
        n IS TYPED NODE LABEL Person {i INT, s STRING} AS v') AS t(v boolean));
END $$;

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
DROP EXTENSION pg_gql;
SELECT 'type flow checked';
