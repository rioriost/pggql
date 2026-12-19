-- SPDX-License-Identifier: MIT
\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;

DO $$
BEGIN
    PERFORM gql.execute_ddl('CREATE GRAPH prop_json ANY');
    PERFORM gql.request('USE prop_json INSERT (:S)-[:R {x:1}]->(:M)-[:R {x:2}]->(:T)');
    PERFORM gql.request('CREATE GRAPH prop_map ANY');
    PERFORM gql.request($q$USE prop_map INSERT
        (:S {i:1,f:1e0,s:'abc'})-[:R {x:1,f:1e0}]->(:M {i:2,f:1.5e0,s:'def'})-[:R {x:2,f:2e0}]->(:T {i:3})$q$);
END $$;

-- §20.9 GR 5 a, §22.7. Use the same two-member group in both stores.
-- Test membership before JSON projection erases the integral FLOAT tag.
DO $$
DECLARE
    g text;
    prefix text;
    item record;
    hit boolean;
BEGIN
    FOREACH g IN ARRAY ARRAY['prop_json','prop_map'] LOOP
        prefix := 'USE ' || g || ' MATCH WALK (a:S)-[e:R]->{2}(b:T) RETURN ';
        FOR item IN SELECT * FROM (VALUES
            ('COLLECT_LIST(CASE WHEN e.x=1 THEN 1e0 ELSE ''x'' END) IS TYPED LIST<FLOAT|STRING>',true),
            ('COLLECT_LIST(CASE e.x WHEN 1 THEN 1e0 ELSE ''s'' END) IS TYPED LIST<INT|STRING>',false),
            ('COLLECT_LIST(CASE WHEN e.x=1 THEN 1 ELSE ''s'' END) IS TYPED LIST<INT>|LIST<STRING>',false),
            ('COLLECT_LIST(CASE WHEN e.x=1 THEN 1e0 ELSE DATE ''2026-12-18'' END) IS TYPED LIST<DATE|FLOAT>',true),
            ('COLLECT_LIST(CASE WHEN e.x=1 THEN [1e0] ELSE ''s'' END) IS TYPED LIST<LIST<INT>|STRING>',false),
            ('COLLECT_LIST(COALESCE(CASE WHEN e.x=1 THEN 1e0 END, ''s'')) IS TYPED LIST<FLOAT|STRING>',true),
            ('MAX(CASE WHEN e.x>0 THEN DATE ''2026-12-18'' ELSE ''s'' END) IS TYPED DATE',true),
            ('MAX(CASE WHEN e.x>0 THEN 1e0 ELSE ''x'' END) IS TYPED INT',false),
            ('MIN(CASE WHEN e.x>0 THEN 1e0 ELSE ''x'' END) IS TYPED FLOAT',true)
        ) AS cases(expr,expected) LOOP
            SELECT v INTO STRICT hit FROM gql.request(prefix || item.expr || ' AS v') AS t(v boolean);
            ASSERT hit=item.expected, g || ' ' || item.expr;
        END LOOP;
        ASSERT (SELECT v=2 FROM gql.request(prefix ||
            $q$COUNT(DISTINCT CASE WHEN e.x=1 THEN 1 ELSE 's' END) AS v$q$) AS t(v bigint));
        ASSERT (SELECT v=2 FROM gql.request(prefix ||
            $q$COUNT(CASE WHEN e.x=1 THEN 1 WHEN e.x>4 THEN 's' END) AS v$q$) AS t(v bigint));
        ASSERT (SELECT v='[1,null]'::jsonb FROM gql.request(prefix ||
            $q$COLLECT_LIST(CASE WHEN e.x=1 THEN 1 WHEN e.x>4 THEN 's' END) AS v$q$) AS t(v jsonb));
        ASSERT (SELECT v='[1,"s"]'::jsonb FROM gql.request(prefix ||
            $q$COLLECT_LIST(CASE WHEN e.x=1 THEN 1 ELSE 's' END) AS v$q$) AS t(v jsonb));
        ASSERT (SELECT v='[]'::jsonb FROM gql.request('USE ' || g ||
            $q$ MATCH WALK (a:S)-[e:R]->{0,1}(b:S) RETURN
            COLLECT_LIST(CASE WHEN e.x=1 THEN 1 ELSE 's' END) AS v$q$) AS t(v jsonb));
        BEGIN
            PERFORM FROM gql.request(prefix ||
                $q$MIN(CASE WHEN e.x=1 THEN 1 ELSE 'x' END) AS v$q$) AS t(v jsonb);
            RAISE EXCEPTION 'incomparable MIN succeeded';
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.request(prefix ||
                $q$MIN(CASE WHEN e.x=1 THEN DATE '2026-12-18' ELSE 's' END) AS v$q$) AS t(v jsonb);
            RAISE EXCEPTION 'DATE and STRING were compared as strings';
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.request(prefix ||
                $q$SUM(CASE WHEN e.x>0 THEN 1 ELSE 'x' END) AS v$q$) AS t(v numeric);
            RAISE EXCEPTION 'non-numeric SUM succeeded';
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT v FROM gql.request(prefix ||
        $q$COLLECT_LIST(CASE WHEN e.x=1 THEN e.f ELSE 'a' END) IS TYPED LIST<FLOAT|STRING> AS v$q$) AS t(v boolean));
    ASSERT (SELECT NOT v FROM gql.request(prefix ||
        $q$COLLECT_LIST(CASE WHEN e.x=1 THEN e.f ELSE 'a' END) IS TYPED LIST<INT|STRING> AS v$q$) AS t(v boolean));
    ASSERT (SELECT v='["s",2]'::jsonb FROM gql.request(prefix ||
        $q$COLLECT_LIST(CASE WHEN e.x=1 THEN 's' WHEN e.x=2 THEN e.x ELSE FALSE END) AS v$q$) AS t(v jsonb));
    ASSERT (SELECT NOT v FROM gql.request(prefix ||
        $q$COLLECT_LIST(CASE WHEN e.x=1 THEN 1 WHEN e.x>4 THEN 's' END)
            IS TYPED LIST<INT NOT NULL|STRING NOT NULL> AS v$q$) AS t(v boolean));
    ASSERT (SELECT v=1 FROM gql.request(prefix ||
        'COUNT(DISTINCT CASE WHEN e.x=1 THEN e.x ELSE 1e0 END) AS v') AS t(v bigint));
    ASSERT (SELECT v FROM gql.request(prefix ||
        'COLLECT_LIST(DISTINCT CASE WHEN e.x=1 THEN e.x ELSE 1e0 END) IS TYPED LIST<INT>[1] AS v') AS t(v boolean));
    ASSERT (SELECT v FROM gql.request(prefix ||
        $q$COLLECT_LIST(CASE WHEN e.x=1 THEN e.f ELSE DATE '2026-12-18' END)
            IS TYPED LIST<FLOAT|DATE> AS v$q$) AS t(v boolean));
    ASSERT (SELECT NOT v FROM gql.request(prefix ||
        $q$COLLECT_LIST(CASE WHEN e.x=1 THEN e.f ELSE DATE '2026-12-18' END)
            IS TYPED LIST<INT|DATE> AS v$q$) AS t(v boolean));
    UPDATE prop_map.edges SET directed=false;
    ASSERT NOT EXISTS (SELECT FROM gql.request(prefix || 'COUNT(e.x) AS v') AS t(v bigint));
    UPDATE prop_map.edges SET directed=true;
END $$;

-- §22.10 GR 4 b i. Test the actual conversion, not only the source tag.
DO $$
DECLARE
    q text;
    hit boolean;
    args gql.parameter[];
BEGIN
    FOREACH q IN ARRAY ARRAY[
        'LET x TYPED INT8|FLOAT = 0.25+0 RETURN x IS TYPED FLOAT',
        'LET x TYPED FLOAT|INT8 = 1e0+0 RETURN x IS TYPED INT',
        'LET x TYPED INT8|FLOAT = 127+1 RETURN x IS TYPED FLOAT',
        'LET x TYPED INT64|FLOAT = 9007199254740994e0 RETURN x = 9007199254740994',
        'LET x TYPED INT8|FLOAT = CASE WHEN FALSE THEN 1/0 ELSE 2.5 END RETURN x IS TYPED FLOAT',
        'LET x TYPED INT8|FLOAT|BOOL = CASE WHEN FALSE THEN 2.5 ELSE FALSE END RETURN x IS TYPED BOOL',
        'LET x TYPED DECIMAL(4,2)|FLOAT = 1.123+0 RETURN x IS TYPED FLOAT',
        'LET x TYPED DECIMAL(4,2)|FLOAT = 1.25+0 RETURN x IS TYPED DECIMAL',
        'LET x TYPED INT8|FLOAT = CAST(NULL AS INT) RETURN x IS NULL',
        'LET x TYPED CHAR(3)|CHAR(5) = ''é'' RETURN x = ''é  ''',
        'LET x TYPED VARCHAR(1)|VARCHAR(3) = ''abc '' RETURN x = ''abc''',
        'LET x TYPED BINARY(2)|BINARY(4) = X''41'' RETURN x = X''4100''',
        'LET x TYPED BINARY(2)|BINARY(4) = X''414243'' RETURN x = X''41424300''',
        'LET x TYPED BINARY(2)|BINARY(4) = X''414200'' RETURN x = X''4142''',
        'LET x TYPED LIST<INT8|FLOAT> = CASE WHEN TRUE THEN [1.25] ELSE [2] END RETURN x IS TYPED LIST<FLOAT>',
        'LET x TYPED LIST<INT8|FLOAT> = [1e0,2e0] RETURN x IS TYPED LIST<INT>',
        'LET x TYPED LIST<INT8|FLOAT> = [1.25,2] RETURN x IS NOT TYPED LIST<INT>|LIST<FLOAT>',
        'LET x TYPED LIST<INT8>|LIST<FLOAT> = [1.25,2] RETURN x IS TYPED LIST<FLOAT>',
        'LET x TYPED LIST<INT8>[1]|LIST<FLOAT> = [1,NULL] RETURN x IS TYPED LIST<INT>[1]',
        'LET x TYPED LIST<INT8>[1]|LIST<FLOAT> = [1,2] RETURN x IS TYPED LIST<FLOAT>',
        'LET x TYPED RECORD {a INT8|FLOAT,b STRING} = {b:''b'',a:1.5} RETURN x.a IS TYPED FLOAT',
        'LET x TYPED RECORD {a INT8,b INT8}|RECORD {a FLOAT,b FLOAT} = {b:2.5,a:1}
            RETURN x IS TYPED RECORD {a FLOAT,b FLOAT}'
    ] LOOP
        SELECT v INTO STRICT hit FROM gql.request(q || ' AS v') AS t(v boolean);
        ASSERT hit, q;
    END LOOP;
    args := ARRAY[ROW('p',gql.pack_property_scalar(1.5::numeric))::gql.parameter];
    ASSERT (SELECT v FROM gql.request('LET x TYPED INT8|FLOAT = $p RETURN x IS TYPED FLOAT AS v',
        args) AS t(v boolean));
    ASSERT (SELECT count(*)=3 AND count(*) FILTER (WHERE i)=1 AND count(*) FILTER (WHERE f)=1
        AND count(*) FILTER (WHERE missing)=1
        FROM gql.request('USE prop_map MATCH (n) LET x TYPED INT8|FLOAT = n.f
            RETURN x IS TYPED INT NOT NULL AS i, x IS TYPED FLOAT NOT NULL AS f, x IS NULL AS missing')
        AS t(i boolean,f boolean,missing boolean));
    ASSERT (SELECT count(*)=3 AND bool_and(v) FROM gql.request('USE prop_map MATCH (n)
        LET x TYPED INT8|FLOAT = n.i+0.25 RETURN x IS TYPED FLOAT AS v') AS t(v boolean));
    PERFORM gql.request('USE prop_json MATCH (n:S) LET x TYPED INT8|FLOAT=1.5 SET n.v=x');
    ASSERT (SELECT properties->'v'='1.5'::jsonb FROM prop_json.nodes WHERE labels=ARRAY['S']);
    ASSERT (SELECT v='[1]'::jsonb FROM gql.request(
        'LET x TYPED LIST<INT8>[1] = [1,NULL] RETURN x AS v') AS t(v jsonb));
END $$;

-- An error in the source must propagate unchanged. When all eligible
-- destinations fail, report the first one in type precedence order.
DO $$
DECLARE
    item record;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('LET x TYPED INT8|FLOAT = 1/0 RETURN x IS TYPED INT','22012'),
        ('LET x TYPED INT8|FLOAT32 = 1e100+1 RETURN x IS TYPED FLOAT','22003'),
        ('LET x TYPED BINARY(2)|BINARY(3) = X''41424344'' RETURN x IS TYPED BYTES','22001'),
        ('LET x TYPED CHAR(2)|CHAR(3) = ''abcd'' RETURN x IS TYPED STRING','22001'),
        ('LET x TYPED LIST<INT8 NOT NULL> = [1,NULL] RETURN x IS TYPED LIST<INT>','22004'),
        ('LET x TYPED LIST<INT8>[1]|LIST<FLOAT32> = [1,1e100] RETURN x IS TYPED LIST<INT>','2202F'),
        ('LET x TYPED LIST<FLOAT32>|LIST<INT8>[1] = [1,1e100] RETURN x IS TYPED LIST<INT>','2202F'),
        ('LET x TYPED INT8|FLOAT = CASE WHEN TRUE THEN 1 ELSE ''s'' END RETURN TRUE','42000'),
        ('USE prop_map MATCH (n:S) LET x TYPED INT8|FLOAT = n.s RETURN x IS TYPED INT','22G03'),
        ('USE prop_map MATCH (n:M) LET x TYPED INT8|STRING = n.f RETURN x IS TYPED INT','22003')
    ) AS cases(q,expected) LOOP
        BEGIN
            PERFORM FROM gql.request(item.q || ' AS v') AS t(v boolean);
            RAISE EXCEPTION 'invalid assignment succeeded';
        EXCEPTION WHEN OTHERS THEN
            ASSERT SQLSTATE=item.expected, item.q || ' returned ' || SQLSTATE || ' ' || SQLERRM;
        END;
    END LOOP;
END $$;

-- §13.3. One statement swaps two properties, writes a different type
-- to an edge and changes labels. RETURN must see the final images.
DO $$
DECLARE
    image record;
    q text;
    original text[];
BEGIN
    SELECT * INTO STRICT image FROM gql.request($q$USE prop_map MATCH (a:S)-[e:R]->(b:M)
        SET a.i=b.i, b.i=a.i, e.x=CASE WHEN a.i=1 THEN a.f ELSE b.s END, a.k=NULL,
            a:Seen, e:Changed RETURN a AS a, b AS b, e AS e$q$)
        AS t(a gql.typed_node_value,b gql.typed_node_value,e gql.typed_edge_value);
    ASSERT gql._property_frame_to_jsonb(gql.get_property_scalar((image.a).properties,'i'))='2'::jsonb;
    ASSERT gql._property_frame_to_jsonb(gql.get_property_scalar((image.b).properties,'i'))='1'::jsonb;
    ASSERT gql._property_map_has_key((image.a).properties,'k')
        AND gql.get_property_scalar((image.a).properties,'k') IS NULL;
    ASSERT 'Seen'=ANY((image.a).labels) AND (image.e).label='Changed' AND (image.e).directed;
    ASSERT (SELECT v FROM gql.request('USE prop_map MATCH (a:S)-[e:Changed]->(b:M)
        RETURN e.x IS TYPED FLOAT NOT NULL AS v') AS t(v boolean));
    ASSERT (SELECT v FROM gql.request('USE prop_map MATCH (a:S)-[e:Changed]->(b:M)
        LET x TYPED INT8|FLOAT = a.f SET a.c=x, b.d=x, e.note=b.s
        RETURN a.c IS TYPED INT NOT NULL AND b.d=1 AND e.note=b.s AS v') AS t(v boolean));
    ASSERT (SELECT i AND j AND s FROM gql.request('USE prop_map MATCH (a:S)-[e:Changed]->(b:M)
        RETURN a.c IS TYPED INT NOT NULL AS i, b.d IS TYPED INT NOT NULL AS j,
        e.note IS TYPED STRING NOT NULL AS s') AS t(i boolean,j boolean,s boolean));

    -- IA017 alternative a. Even equal values count as a repeated assignment.
    SELECT array_agg(properties::text ORDER BY id) INTO original FROM prop_map.nodes;
    FOREACH q IN ARRAY ARRAY[
        'MATCH (a:S),(b:S),(z:T) SET a.i=1,b.i=1,z.touched=TRUE',
        'MATCH (a:S)-[e:Changed]->(b:M),(c:S) SET e.x=7,a.i=2,c.i=3',
        'MATCH (a:S),(b:S) SET b={i:5},a.i=4',
        'MATCH (a:S),(b) SET a.i=5'
    ] LOOP
        BEGIN
            PERFORM gql.request('USE prop_map ' || q);
            RAISE EXCEPTION 'multiple assignments accepted for %', q;
        EXCEPTION WHEN SQLSTATE '22G0M' THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM gql.request('USE prop_map MATCH (a:S)-[e:Changed]->(b:M) SET a.i=9,e.x=1/0,b.i=8');
        RAISE EXCEPTION 'invalid RHS succeeded';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ASSERT (SELECT original=array_agg(properties::text ORDER BY id) FROM prop_map.nodes);
    ASSERT (SELECT v FROM gql.request('USE prop_map MATCH (a:S)-[e:Changed]->(b:M)
        RETURN e.x IS TYPED FLOAT NOT NULL AS v') AS t(v boolean));
    FOREACH q IN ARRAY ARRAY[
        'MATCH (a:S),(b:M) SET a.i=1,b.i=2,a.i=3',
        'MATCH (a:S),(b:M) SET a={},b.i=1,a.x=3'
    ] LOOP
        BEGIN
            PERFORM gql.request('USE prop_map ' || q);
            RAISE EXCEPTION 'duplicate syntactic target accepted';
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;

    -- The binding order differs from the order of the SET items.
    PERFORM gql.request('USE prop_map MATCH (a:S),(b:S),(z:T)
        SET b.before=1, a={copied:b.f}, b.after=3, z:Done');
    ASSERT (SELECT v FROM gql.request('USE prop_map MATCH (n:S)
        RETURN n IS TYPED (:S&Seen {copied FLOAT,after INT}) AS v') AS t(v boolean));
    ASSERT (SELECT v FROM gql.request('USE prop_map MATCH (n:Done)
        RETURN n.i IS TYPED INT NOT NULL AS v') AS t(v boolean));
    PERFORM gql.request('USE prop_map MATCH (a:S),(b:M) SET b={},a={}');
    ASSERT (SELECT count(*)=2 AND bool_and(gql._property_map_cardinality(properties)=0)
        FROM prop_map.nodes WHERE labels && ARRAY['S','M']);
END $$;

DO $$
BEGIN
    PERFORM gql.request('DROP GRAPH prop_map');
    PERFORM gql.execute_ddl('DROP GRAPH prop_json');
END $$;
DROP EXTENSION pg_gql;
SELECT 'type propagation checked';
