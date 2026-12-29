-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;

-- §4.13.2.5–7 and §22.17. Compare descriptors after synonym resolution.
DO $$
DECLARE
    decl constant text := 'CREATE GRAPH TYPE gt AS { NODE TYPE A LABEL A { x INT }, NODE TYPE B LABEL B { x %s } }';
    spelling text;
BEGIN
    FOREACH spelling IN ARRAY ARRAY['INTEGER','SIGNED INTEGER','INT32','INT(4)'] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(format(decl, spelling)) WHERE feature_id = 'GG26'), spelling;
    END LOOP;
    FOREACH spelling IN ARRAY ARRAY['INT NOT NULL','SMALLINT','INT(10)','STRING'] LOOP
        ASSERT (SELECT count(*) = 1 AND min(character_position) = 80 FROM gql.flag(format(decl, spelling))
                WHERE feature_id = 'GG26'), spelling;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM gql.flag('CREATE GRAPH TYPE gt AS {
        NODE TYPE A LABEL A { s VARCHAR(3), x BOOL }, NODE TYPE B LABEL B { s STRING(3), x BOOLEAN } }')
        WHERE feature_id = 'GG26');
    ASSERT EXISTS (SELECT FROM gql.flag('CREATE GRAPH TYPE gt AS {
        NODE TYPE A LABEL A { s VARCHAR(3) }, NODE TYPE B LABEL B { s STRING(4) } }') WHERE feature_id = 'GG26');
    PERFORM gql.request('CREATE GRAPH type_ddl { NODE TYPE A LABEL A { x INT }, NODE TYPE B LABEL B { x INT NOT NULL } }');
    PERFORM gql.request('DROP GRAPH type_ddl');

    -- The whole key is required. Extra properties and a more restrictive
    -- nullability on the implied subtype are allowed.
    FOREACH spelling IN ARRAY ARRAY[
        '(:A&B => :C), (:A&D)',
        '(:A => :B {p INT}), (:C => :A & B {p INT NOT NULL, q BOOL})',
        '(:A&B&C {p INTEGER NOT NULL}), (:A => :B {p INT NOT NULL})'
    ] LOOP
        PERFORM gql.request('CREATE GRAPH type_ddl {' || spelling || '}');
        PERFORM gql.request('DROP GRAPH type_ddl');
    END LOOP;
    FOREACH spelling IN ARRAY ARRAY[
        '(:A => :B), (:C => :A)',
        '(:A => :B {p INT NOT NULL}), (:A&C {p INT NOT NULL})',
        '(:A => :B {p INT NOT NULL}), (:A&B&C {p INT})',
        '(:A => :B {p INT NOT NULL}), (:A&B&C)',
        '(:A&B&C), (:A => :B {p INT NOT NULL})'
    ] LOOP
        BEGIN
            PERFORM gql.request('CREATE GRAPH type_ddl {' || spelling || '}');
            RAISE EXCEPTION 'invalid implication accepted %', spelling;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM LIKE '%implied by a key';
        END;
    END LOOP;
END $$;

-- §18.1 SR6–16. An explicit empty key is implied by every other key.
-- Endpoint consistency compares resolved labels and property declarations.
DO $$
DECLARE
    nodes constant text := '(a:A {p INT}), (ab:A&B {p INT NOT NULL}), (b:B), (c:A&C), ';
    spelling text;
BEGIN
    FOREACH spelling IN ARRAY ARRAY[
        '(a)-[:E =>]->(b), (ab)-[:E]->(b)',
        '(ab)-[:E]->(b), (a)-[:E =>]->(b)',
        '(a)-[:E =>]->(b), (b)<-[:E]-(ab)',
        '(a)-[=> :E]->(b), (ab)-[:E]->(b)',
        '(a)-[:E =>]->(b), (b)-[:E =>]->(a)',
        '(a)-[:E]->(b), (b)-[:E]->(a)',
        '(a)-[:E =>]->(b), (b)-[:F =>]->(a)',
        'DIRECTED EDGE :E IMPLIES CONNECTING (a TO b), (ab)-[:E]->(b)'
    ] LOOP
        PERFORM gql.request('CREATE GRAPH type_ddl {' || nodes || spelling || '}');
        PERFORM gql.request('DROP GRAPH type_ddl');
    END LOOP;
    FOREACH spelling IN ARRAY ARRAY[
        '(a)-[:E =>]->(b), (c)-[:E]->(b)',
        '(c)-[:E]->(b), (a)-[:E =>]->(b)',
        '(ab)-[:E =>]->(b), (a)-[:E]->(b)',
        '(a)-[:E =>]->(b), (b)-[:E]->(a)',
        '(a)-[:E =>]->(b), (ab)-[:E]->(a)',
        '(a)-[:E =>]->(b), (ab)-[:E]->()',
        '(a)-[=> :E]->(b), (ab)-[:F]->(b)',
        '(a)-[=> :E]->(b), (ab)-[=> :F]->(b)',
        '(a)-[:E => {x INT NOT NULL}]->(b), (ab)-[:E {x INT}]->(b)',
        'DIRECTED EDGE :E IMPLIES CONNECTING (a TO b), (c)-[:E]->(b)'
    ] LOOP
        BEGIN
            PERFORM gql.request('CREATE GRAPH type_ddl {' || nodes || spelling || '}');
            RAISE EXCEPTION 'invalid edge implication accepted %', spelling;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM LIKE '%endpoints implied by a key', SQLERRM;
        END;
    END LOOP;
    FOREACH spelling IN ARRAY ARRAY[
        '(=> :A), (:B)', '(:B), NODE => :A',
        '(=> :A {x INT}), (:A&B)', '(=> :A), (=> :B)'
    ] LOOP
        BEGIN
            PERFORM gql.request('CREATE GRAPH type_ddl {' || spelling || '}');
            RAISE EXCEPTION 'invalid empty node key accepted %', spelling;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM LIKE '%implied by a key' OR SQLERRM LIKE '%empty GQL node type key', SQLERRM;
        END;
    END LOOP;
    PERFORM gql.request('CREATE GRAPH type_ddl { (=> :A), (:A&B) }');
    PERFORM gql.request('DROP GRAPH type_ddl');
END $$;

DO $$
DECLARE
    spelling text;
BEGIN
    FOREACH spelling IN ARRAY ARRAY[
        '(a:A), (b:B), EDGE E (a)-[:E]->(b), (b)-[:E]->(a)',
        '(a:A), (b:B), (a)-[:E =>]->(b), (b)-[:E]->(a)',
        '(a:A), (b:B), (a)-[:E =>]->(b), (a)~[:E]~(b)',
        '(a:A), (b:B), (a)~[:E =>]~(b), (a)~[:E]~(a)'
    ] LOOP
        BEGIN
            PERFORM * FROM gql.request('RETURN CURRENT_GRAPH IS TYPED GRAPH {' || spelling || '} AS v') AS t(v BOOL);
            RAISE EXCEPTION 'invalid graph constraint accepted %', spelling;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM LIKE '%endpoints implied by a key', SQLERRM;
        END;
    END LOOP;
END $$;

-- Undirected endpoint correspondence also permits the swapped pair.
DO $$
BEGIN
    PERFORM gql.request('CREATE GRAPH type_ddl ANY');
    ASSERT (SELECT v FROM gql.request('USE type_ddl RETURN CURRENT_GRAPH IS TYPED GRAPH {
        (a:A), (ab:A&B), (b:B), (a)~[:E =>]~(b), (b)~[:E]~(ab) } AS v') AS t(v boolean));
    PERFORM gql.request('DROP GRAPH type_ddl');
END $$;

-- §4.12, §4.14 and §22.20. Equal SQL numbers can have different static base types.
SELECT gql.request('CREATE GRAPH type_g ANY');
SELECT gql.request('SESSION SET GRAPH type_g');
WITH n AS (INSERT INTO type_g._ids(kind) VALUES ('n') RETURNING id)
INSERT INTO type_g.nodes(id, labels, properties)
SELECT id, ARRAY['X'], gql.pack_property_map(ARRAY['i','d','f','s','b','m','z','w','tiny'], ARRAY[
    gql.pack_property_scalar(2), gql.pack_property_scalar(1.500::numeric), gql.pack_property_scalar(1.0::float8),
    gql.pack_property_scalar(decode('610062','hex')), gql.pack_property_scalar(true), NULL,
    gql.pack_property_scalar(2.00::numeric), gql.pack_property_scalar(9007199254740993::bigint),
    gql.pack_property_scalar(0.1::float8)]) FROM n;

DO $$
DECLARE
    expr text;
    item record;
    v boolean;
    detail text;
BEGIN
    FOR expr IN VALUES
        ('p.i IS TYPED INT'), ('p.f IS NOT TYPED INT'), ('p.f IS TYPED FLOAT'),
        ('p.d IS TYPED DECIMAL(3,2)'), ('p.d IS NOT TYPED UINT8'), ('p.z IS TYPED UINT8'),
        ('p.w IS TYPED INT64'), ('p.w IS NOT TYPED INT32'), ('p.w IS NOT TYPED FLOAT'),
        ('p.tiny IS NOT TYPED FLOAT32'), ('p.f IS TYPED FLOAT32'), ('p.b IS TYPED BOOL'),
        ('p.s IS TYPED STRING'), ('p.s IS TYPED VARCHAR(3)'), ('p.s IS NOT TYPED VARCHAR(2)'),
        ('p.m IS TYPED NULL'), ('p.absent IS TYPED NULL'), ('p.absent IS NOT TYPED NOTHING'),
        ('p.i IS TYPED ANY<ANY<INT|INT>|STRING>'), ('p.f IS TYPED ANY<INT | ANY>'),
        ('p.s IS TYPED VARCHAR(1) | UINT8 | VARCHAR(3)'),
        ('p.i IS TYPED ANY<INT NOT NULL | STRING NOT NULL>'),
        ('p.m IS NOT TYPED ANY<INT NOT NULL | STRING NOT NULL>'),
        ('(p.f + 1) IS TYPED FLOAT'), ('(p.i + 1) IS TYPED INT'),
        ('COALESCE(p.s,p.i) IS TYPED STRING'), ('COALESCE(p.i,p.f) IS TYPED INT'),
        ('COALESCE(p.m,p.f) IS TYPED FLOAT'), ('MIN(p.i) IS TYPED INT'),
        ('CASE p.f WHEN IS TYPED INT THEN FALSE WHEN IS TYPED FLOAT THEN TRUE END'),
        ('CASE p.s WHEN IS TYPED UINT8, IS TYPED VARCHAR(3) THEN TRUE ELSE FALSE END'),
        ('CASE p.f WHEN IS NOT TYPED INT THEN TRUE ELSE FALSE END'),
        ('CASE WHEN FALSE THEN (p.b + 1) IS TYPED INT ELSE TRUE END'),
        ('CASE p WHEN IS TYPED NODE THEN TRUE ELSE FALSE END'),
        ('COALESCE(p,NULL) IS TYPED NODE'), ('NULLIF(p,p) IS TYPED NULL'),
        ('(CASE WHEN FALSE THEN p END) IS NOT TYPED NODE NOT NULL'),
        ('LIST[p.i,p.f] IS TYPED LIST<INT | FLOAT>'),
        ('LIST[p.i,p.f] IS NOT TYPED LIST<INT> | LIST<FLOAT>'),
        ('LIST[p.f,p.i] IS NOT TYPED LIST<FLOAT> | LIST<INT>'),
        ('LIST[p.i,p.s] IS TYPED LIST<INT | VARCHAR(3)>'),
        ('RECORD {i:p.i,s:p.s} IS TYPED RECORD {s VARCHAR(3),i INT}'),
        ('COALESCE(p.m, TRUE, 2) IS TYPED BOOL'), ('COALESCE(p.f, TRUE, 2) IS TYPED FLOAT'),
        ('CASE WHEN TRUE THEN 1 WHEN FALSE THEN 1e0 ELSE TRUE END IS TYPED FLOAT'),
        ('CASE WHEN FALSE THEN 1 / 0 ELSE TRUE END IS TYPED BOOL'),
        ('CASE WHEN FALSE THEN 1 ELSE ''a'' END IS TYPED STRING'),
        ('CASE 1 WHEN 2 THEN 2 ELSE FALSE END IS TYPED BOOL'),
        ('COALESCE(1, TRUE, 1e0) IS TYPED INT'),
        ('EXISTS { (x:X) WHERE x.f IS TYPED FLOAT }')
    LOOP
        SELECT ok INTO STRICT v FROM gql.request('MATCH (p:X) RETURN ' || expr || ' AS ok') AS t(ok boolean);
        ASSERT v, expr;
    END LOOP;
    ASSERT (SELECT ok FROM gql.request('MATCH (p:X WHERE p.i IS TYPED UINT8)
        WHERE p.f IS TYPED FLOAT AND p.s IS TYPED VARCHAR(3) RETURN TRUE AS ok') AS t(ok boolean));
    ASSERT (SELECT ok FROM gql.request('MATCH (p:X) OPTIONAL MATCH (p)-[e:Missing]->(n)
        RETURN n IS NOT TYPED NODE NOT NULL AND e IS NOT TYPED EDGE NOT NULL
          AND n IS TYPED NULL AND n IS TYPED STRING AND e IS TYPED BOOL
          AND n IS NOT TYPED NOTHING AND p IS TYPED NODE NOT NULL AS ok') AS t(ok boolean));

    FOR item IN SELECT * FROM (VALUES
        ('RETURN 1 IS TYPED ANY<INT> AS v','42000'),
        ('RETURN NULL IS TYPED ANY<UINT8 NOT NULL | STRING> AS v','42000'),
        ('RETURN 1 IS TYPED INT | STRING NOT NULL AS v','42000'),
        ('MATCH (p:Empty) RETURN p.i IS TYPED ANY<INT | BOOL NOT NULL> AS v','42000'),
        ('RETURN 1 IS TYPED LIST[0] AS v','42000'),
        ('RETURN 1 IS TYPED INT LIST[0] AS v','42000'),
        ('RETURN 1 IS TYPED ANY<INT|BOOL> NOT NULL AS v','42000'),
        ('RETURN RECORD {x:1,x:2} IS TYPED RECORD AS v','42000'),
        ('RETURN DURATION ''P1Y2M3DT4H5M6S'' IS TYPED DURATION(YEAR TO MONTH) AS v','22G0H'),
        ('RETURN COALESCE(DURATION ''P0M'', DURATION ''PT0M'') IS TYPED ANY AS v','42000'),
        ('RETURN LIST[1,1/0] IS TYPED STRING AS v','22012'),
        ('RETURN 1 IS TYPED RECORD {x INT, x STRING} AS v','42000'),
        ('MATCH (p:X) RETURN (p.b + 1) IS TYPED ANY AS v','22G03'),
        ('MATCH (p:X) RETURN (p.i || p.s) IS TYPED STRING AS v','22G03'),
        ('MATCH (p:X) RETURN (CASE WHEN TRUE THEN p ELSE p.f END) IS TYPED NODE AS v','42000')
    ) AS bad(q, state) LOOP
        BEGIN
            PERFORM FROM gql.request(item.q) AS t(v boolean);
            RAISE EXCEPTION 'accepted %', item.q;
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLSTATE = item.state AND detail LIKE 'Status: error: %',
                item.q || ' -> ' || SQLSTATE || ' ' || SQLERRM;
        END;
        ROLLBACK;
    END LOOP;
END $$;

-- §22.18–19. Check scale independently of numeric equality, even in
-- unselected branches with runtime errors and in nested expressions.
DO $$
DECLARE
    item record;
    n numeric;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('CAST(1 AS DECIMAL(10,4))', '1.0000'),
        ('CAST(1.00 AS DECIMAL(10,1))', '1.0'),
        ('CASE WHEN TRUE THEN 2 ELSE CAST(1 AS DECIMAL(10,4)) END', '2.0000'),
        ('CASE WHEN TRUE THEN CAST(1 AS DECIMAL(10,4)) ELSE 2 END', '1.0000'),
        ('CASE WHEN TRUE THEN 2 ELSE CAST(1.00000 AS DECIMAL(10,2)) END', '2.00'),
        ('COALESCE(2, CAST(NULL AS DECIMAL(10,4)))', '2.0000'),
        ('COALESCE(2, CAST(999 AS DECIMAL(2,1)))', '2.0'),
        ('COALESCE(2, CAST(1/0 AS DECIMAL(10,4)))', '2.0000'),
        ('COALESCE(2, CAST(1 AS DECIMAL(10,3)) + 2.1)', '2.000'),
        ('COALESCE(2, CAST(1 AS DECIMAL(10,3)) * 2.1)', '2.0000'),
        ('CASE 2 WHEN 2 THEN 1 ELSE CAST(2 AS DECIMAL(10,3)) END', '1.000'),
        ('NULLIF(CAST(2 AS DECIMAL(6,3)), 3.0)', '2.000')
    ) AS cases(expr, expected) LOOP
        SELECT val INTO STRICT n FROM gql.request('RETURN ' || item.expr || ' AS val') AS t(val numeric);
        ASSERT n::text = item.expected, item.expr || ' -> ' || n;
    END LOOP;
    ASSERT (SELECT ok FROM gql.request('RETURN (CASE WHEN TRUE THEN 2 ELSE 1e0 END) IS TYPED FLOAT
        AND CAST(2.00 AS DECIMAL(4,2)) IS TYPED INT AND 1e-1 IS NOT TYPED FLOAT32 AS ok') AS t(ok boolean));
END $$;

-- Nested types retain bounds and field names regardless of declaration order.
DO $body$
DECLARE
    expr text;
    v boolean;
BEGIN
    FOR expr IN VALUES
        ('(CASE WHEN TRUE THEN 1 ELSE ''a'' END) IS TYPED INT'),
        ('COALESCE(1, TRUE, 1e0) IS TYPED INT'), ('COALESCE(1, TRUE) IS TYPED INT'),
        ('CASE 1 WHEN 2 THEN 2 ELSE FALSE END IS TYPED BOOL'),
        ('[1,2] IS NOT TYPED LIST<INT>[1]'), ('[1,''a''] IS NOT TYPED LIST<INT>'),
        ('{a:1e0} IS TYPED RECORD {a FLOAT NOT NULL}'), ('[1+2,1e0] IS TYPED FLOAT ARRAY'),
        ('LIST[1e0] IS NOT TYPED LIST<INT>'), ('LIST[1e0] IS TYPED LIST<FLOAT NOT NULL>'),
        ('LIST[1+2,1e0] IS TYPED LIST<FLOAT NOT NULL>'), ('LIST[1e0] IS TYPED LIST<INT>|LIST<FLOAT>'),
        ('LIST[LIST[1e0]] IS NOT TYPED LIST<LIST<INT>>'), ('LIST[1+2] IS TYPED LIST<INT NOT NULL>'),
        ('LIST[NULL] IS TYPED NULL LIST'), ('LIST[NULL] IS NOT TYPED NOTHING LIST'),
        ('LIST[1,2] IS TYPED ANY<INT | STRING> LIST'),
        ('LIST[DATE ''2020-01-01''] IS TYPED LIST<DATE NOT NULL>'),
        ('RECORD {a:1e0,b:2} IS TYPED RECORD {b INT,a FLOAT NOT NULL}'),
        ('RECORD {a:1e0,b:2} IS NOT TYPED RECORD {b INT,a INT}'),
        ($q$LIST['a\u0000b'] IS TYPED LIST<VARCHAR(3) NOT NULL>$q$),
        ('LIST[1,2] IS TYPED INT ARRAY[2]'), ('LIST[1,2] IS NOT TYPED LIST<STRING>'),
        ('LIST[1,2] IS NOT TYPED LIST<INT>[1]'), ('LIST[1,256] IS NOT TYPED UINT8 LIST'),
        ('LIST[1,NULL] IS NOT TYPED LIST<INT NOT NULL>'), ('LIST[1,NULL] IS TYPED INT LIST NOT NULL'),
        ('LIST[LIST[1]] IS TYPED LIST<LIST<INT>>'), ('LIST[LIST[1]] IS TYPED INT LIST LIST'),
        ('LIST[1,2] IS TYPED ANY<STRING | LIST<UINT8>>'), ('LIST[1,2] IS TYPED LIST<STRING> | LIST<INT>'),
        ('LIST[1,''a''] IS TYPED LIST<INT | STRING>'),
        ('RECORD {x:1} IS NOT TYPED RECORD {x STRING}'), ('RECORD {x:1} IS NOT TYPED RECORD {y INT}'),
        ('RECORD {x:1, y:''a''} IS TYPED RECORD {y STRING,x UINT8}'),
        ('RECORD {x:1, y:''a''} IS NOT TYPED RECORD {x INT}'),
        ('RECORD {x:NULL} IS NOT TYPED RECORD {x INT NOT NULL}'),
        ('RECORD {x:NULL} IS TYPED RECORD {x STRING}'), ('LIST[RECORD {n:1}] IS TYPED LIST<RECORD {n INT}>'),
        ('(CASE WHEN TRUE THEN DATE ''2020-01-01'' END) IS TYPED DATE'),
        ('(CASE WHEN FALSE THEN DATE ''2020-01-01'' END) IS NOT TYPED DATE NOT NULL'),
        ('COALESCE(LOCAL TIME ''12:34:56'', ZONED TIME ''12:34:56+01:00'') IS TYPED ZONED TIME'),
        ('LOCAL DATETIME ''2021-01-01T01:01:01'' IS NOT TYPED ZONED DATETIME'),
        ('DURATION ''PT0M'' IS NOT TYPED DURATION(YEAR TO MONTH)'),
        ('DURATION ''P0M'' IS NOT TYPED DURATION(DAY TO SECOND)'),
        ('INTERVAL ''1'' YEAR IS TYPED DURATION(YEAR TO MONTH)'),
        ('INTERVAL ''1'' DAY IS TYPED DURATION(DAY TO SECOND)'),
        ('CASE DURATION ''P0M'' WHEN IS TYPED DURATION(YEAR TO MONTH) THEN TRUE ELSE FALSE END'),
        ('DATE ''2020-01-01'' IS NOT TYPED LOCAL TIME'), ('DATE ''2020-01-01'' IS TYPED DATE'),
        ($q$'a\u0000b' IS TYPED VARCHAR(3)$q$)
    LOOP
        SELECT ok INTO STRICT v FROM gql.request('RETURN ' || expr || ' AS ok') AS t(ok boolean);
        ASSERT v, expr;
    END LOOP;
END $body$;
-- The GQL session offset, not the PostgreSQL setting, determines the instant.
-- §§4.4.5 and 19.3. Neither identity nor duplicate elimination models
-- predicate equality when one or more operands contain unknown values.
DO $value_identity$
DECLARE
    q text;
    op text;
    b boolean;
    r record;
BEGIN
    FOREACH q IN ARRAY ARRAY['NULL','UNKNOWN','FALSE','1','1e0','''x''','[]','{}',
                             '[NULL]','{a:NULL}','DATE ''2025-05-04'''] LOOP
        FOREACH op IN ARRAY ARRAY['=','<>'] LOOP
            SELECT * INTO STRICT r FROM gql.request(format(
                'RETURN NULL %1$s %2$s AS a,%2$s %1$s NULL AS b',op,q)) AS t(a boolean,b boolean);
            ASSERT r.a IS NULL AND r.b IS NULL,q;
        END LOOP;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        '[NULL]=[NULL]', '[NULL]<>[NULL]', '[1,NULL]=[1,2]',
        '{a:NULL,b:5}={b:5,a:NULL}', '{a:NULL}<>RECORD {a:1}',
        '{a:[{x:1,y:NULL}]}={a:[{y:NULL,x:1}]}', '[NULL]=[[1,2]]',
        'NULL=NULL', 'UNKNOWN<>FALSE'
    ] LOOP
        SELECT v INTO STRICT b FROM gql.request('RETURN '||q||' AS v') AS t(v boolean);
        ASSERT b IS NULL,q;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        '[]=[]', '{}={}', '[1,2]<>[2,1]', '[NULL]<>[]', '[NULL,1]<>[NULL,2]',
        '[1,NULL]<>[2,NULL]', '{a:1,b:NULL}<>{b:NULL,a:2}',
        '[{a:1,b:FALSE}]=[{b:FALSE,a:1e0}]',
        'CASE [NULL] WHEN [NULL] THEN FALSE ELSE TRUE END',
        'NULLIF([NULL],[NULL]) IS NOT NULL','UNKNOWN IS NULL'
    ] LOOP
        SELECT v INTO STRICT b FROM gql.request('RETURN '||q||' AS v') AS t(v boolean);
        ASSERT b,q;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        '{a:1}={b:1}', '{a:1,b:2}={a:1}', '{a:1}={a:TRUE}',
        '[{a:1}]=[{b:1}]', '[1]=[TRUE,NULL]', '[1]<>{a:1}', 'NULLIF({a:1},{b:1}) IS NULL'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN '||q||' AS v LIMIT 0') AS t(v boolean);
            RAISE EXCEPTION 'incompatible operands accepted for %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    -- §22.11. Numeric equality alone cannot identify a stored value's family.
    SELECT * INTO STRICT r FROM gql.request('MATCH (p:X) RETURN p.i=p.z AS a,
        p.f=1 AS b,p.f IS TYPED FLOAT AS c,p.f IS NOT TYPED INT AS d,
        p.i IS TYPED INT AS e,p.i IS NOT TYPED FLOAT AS f,p.m=p.m AS g,
        p.absent<>p.b AS h,p<>NULL AS j,NULL=p AS k')
        AS t(a bool,b bool,c bool,d bool,e bool,f bool,g bool,h bool,j bool,k bool);
    ASSERT r.a AND r.b AND r.c AND r.d AND r.e AND r.f;
    ASSERT r.g IS NULL AND r.h IS NULL AND r.j IS NULL AND r.k IS NULL;
END $value_identity$;

-- §§19.3 and 20.7. The NULL branch of NULLIF cannot hide the
-- declared type of its first argument, even in a skipped comparison.
DO $nested_nullif_components$
DECLARE
    src text;
    rhs text;
    val text;
    q text;
    prefix constant text := 'MATCH (n:X) RETURN ';
BEGIN
    FOREACH src IN ARRAY ARRAY['[1]','{x:1}','{y:1}'] LOOP
        FOREACH rhs IN ARRAY ARRAY[src,'n.i','n.m','n.b'] LOOP
            FOREACH val IN ARRAY ARRAY[
                'NULLIF('||src||','||rhs||')',
                'CASE WHEN '||src||'='||rhs||' THEN NULL ELSE '||src||' END'
            ] LOOP
                -- The named root MATCH is an extension; only the explicit
                -- equality adds an operand GA04.
                q := prefix||val||'=1 AS v';
                ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04'
                             ORDER BY character_position)
                       =ARRAY[1,position('=1 AS v' IN q)],q;
                q := prefix||'NULLIF('||val||',1) IS NULL AS v';
                ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04'
                             ORDER BY character_position)=ARRAY[1],q;
                BEGIN
                    PERFORM FROM gql.request(q) t(v boolean);
                    RAISE EXCEPTION 'accepted incompatible NULLIF operands in %',q;
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    ASSERT SQLERRM='GQL comparison operands have incompatible component types',q;
                END;
            END LOOP;
        END LOOP;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'RETURN NULLIF(1,NULLIF([1],[1])) IS NULL',
        'RETURN CASE NULLIF([1],[1]) WHEN 1 THEN TRUE ELSE FALSE END',
        'RETURN CASE 1 WHEN NULLIF([1],[1]) THEN TRUE ELSE FALSE END',
        'RETURN CASE WHEN TRUE THEN TRUE ELSE NULLIF([1],[1])<1 END',
        'RETURN CASE WHEN TRUE THEN NULLIF([1],[1]) END=1',
        'RETURN 1<>COALESCE(NULLIF([1],[1]),NULL)',
        'RETURN NULLIF(NULLIF([{a:1}],[{a:1}]),NULL)=[{b:1}]',
        'RETURN [1] AS a NEXT RETURN NULLIF(a,a)=1',
        'RETURN NULLIF({x:1},{x:1}) AS a NEXT RETURN NULLIF(a,a)=1'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q||' AS v LIMIT 0') t(v boolean);
            RAISE EXCEPTION 'accepted incompatible nested result types in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM='GQL comparison operands have incompatible component types',q;
        END;
    END LOOP;
    -- A comparison argument, selector or condition is never a result.
    FOREACH q IN ARRAY ARRAY[
        'RETURN NULLIF(NULLIF(NULL,[1]),1) IS NULL',
        'RETURN COALESCE(NULLIF(NULL,[1]),1)=1',
        'RETURN CASE [1] WHEN [1] THEN 7 END=7',
        'RETURN CASE WHEN NULLIF([1],[1]) IS NULL THEN 1 ELSE 2 END=1',
        'RETURN NULLIF(NULLIF([1],[2]),NULLIF([1],[2])) IS NULL',
        'RETURN NULLIF([NULL],[NULL]) IS NOT NULL',
        'RETURN NULLIF({x:1},{x:2})={x:1}',
        'RETURN [1] AS a NEXT RETURN NULLIF(a,[2])=[1]',
        'RETURN NULLIF(NULLIF(1,1),2) IS NULL',
        'RETURN NULLIF(NULLIF(1,2),3)=1'
    ] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q||' AS v') WHERE feature_id='GA04'),q;
        ASSERT (SELECT v FROM gql.request(q||' AS v') t(v boolean)),q;
    END LOOP;
END $nested_nullif_components$;

-- §§19.3, 22.11 and 22.20. Compare the value after type selection,
-- keeping the original numeric family for type tests and the shortest
-- round-tripping decimal only for output. 0.1 is not a binary fraction.
DO $numeric_components$
DECLARE
    q text;
    r record;
BEGIN
    FOREACH q IN ARRAY ARRAY[
        '0.1e0<>0.1', '[0.1e0]<>[0.1]', '{x:0.1}<>{x:0.1e0}',
        '[0.1e0]=[0.1000000000000000055511151231257827021181583404541015625]',
        '[1e0]=[1]', '[1e0] IS NOT TYPED INT LIST', '[0.1e0]=[0.1e0]',
        '[0.1e0,1]<>[0.1,1]', '[0.1,1e0]=[0.1e0,1e0]',
        '[{x:[0.1e0]}]<>[{x:[0.1]}]', '{x:[0.1e0,NULL]}<>{x:[0.1,NULL]}',
        'CASE [0.1e0] WHEN [0.1] THEN FALSE WHEN [0.1e0] THEN TRUE END',
        'CASE [0.1] WHEN [0.1e0] THEN FALSE ELSE TRUE END',
        'COALESCE(NULL,[0.1e0])<>[0.1]', '(CASE WHEN TRUE THEN [0.1e0] END)<>[0.1]',
        'NULLIF([0.1e0],[0.1]) IS NOT NULL', 'NULLIF([0.1],[0.1e0]) IS NOT NULL',
        'NULLIF([0.1e0],[0.1]) IS TYPED FLOAT LIST NOT NULL',
        'NULLIF([0.1e0],[0.1]) IS NOT TYPED INT LIST',
        'NULLIF([0.1e0],[0.1e0]) IS NOT TYPED FLOAT LIST NOT NULL',
        'NULLIF(NULLIF([0.1e0],[1]),[0.1]) IS NOT NULL',
        'NULLIF(NULLIF([0.1e0],[1]),[0.1e0]) IS NULL',
        'CASE NULLIF([0.1e0],[1]) WHEN [0.1] THEN FALSE ELSE TRUE END',
        'NULLIF(COALESCE(NULLIF([0.1e0],[1]),[1]),[0.1]) IS NOT NULL',
        'NULLIF(CASE WHEN TRUE THEN NULLIF([0.1e0],[1]) END,[0.1]) IS NOT NULL',
        'CASE COALESCE(NULLIF([0.1e0],[1]),[1]) WHEN [0.1e0] THEN TRUE END',
        'COALESCE(NULLIF([0.1e0],[1]),[1]) IS TYPED LIST<FLOAT>',
        'NULLIF({x:1e0},{x:0}) IS NOT TYPED RECORD{x INT}',
        'NULLIF([],[]) IS NULL','NULLIF([],[1])=[]','NULLIF({},{}) IS NULL'
    ] LOOP
        ASSERT (SELECT v FROM gql.request('RETURN '||q||' AS v') AS t(v boolean)), q;
    END LOOP;
    SELECT * INTO STRICT r FROM gql.request('MATCH (p:X) RETURN
        [p.tiny]<>[0.1] AS a,[p.tiny]=[0.1e0] AS b,
        {f:p.tiny,x:p.b}<>{x:TRUE,f:0.1} AS c,
        CASE [p.tiny] WHEN [0.1] THEN FALSE ELSE TRUE END AS d,
        NULLIF([p.tiny],[0.1]) IS NOT NULL AS e')
        AS t(a boolean,b boolean,c boolean,d boolean,e boolean);
    ASSERT r.a AND r.b AND r.c AND r.d AND r.e;
    SELECT * INTO STRICT r FROM gql.request('LET v TYPED RECORD {x FLOAT32}={x:0.1}
        RETURN v<>{x:0.10000000149011612} AS a,
        v={x:0.100000001490116119384765625} AS b,
        NULLIF(v,{x:0.10000000149011612}) IS NOT NULL AS c')
        AS t(a boolean,b boolean,c boolean);
    ASSERT r.a AND r.b AND r.c;
    SELECT * INTO STRICT r FROM gql.request('RETURN [0.1e0] AS a,
        NULLIF([0.1e0],[0.1]) AS b,
        NULLIF(COALESCE(NULL,[0.1e0]),[0.1]) AS c,
        NULLIF(CASE WHEN TRUE THEN [0.1e0] END,[0.1]) AS d')
        AS t(a jsonb,b jsonb,c jsonb,d jsonb);
    ASSERT r.a='[0.1]'::jsonb AND r.b=r.a AND r.c=r.a AND r.d=r.a;
END $numeric_components$;

DO $record_sites$
DECLARE
    q text;
    item record;
BEGIN
    FOREACH q IN ARRAY ARRAY['NULL','NULL NOT NULL','NOTHING'] LOOP
        BEGIN
            PERFORM gql.request('CREATE GRAPH type_immaterial { NODE TYPE X LABEL X { x '||q||' } }');
            RAISE EXCEPTION 'immaterial property type accepted for %',q;
        EXCEPTION WHEN feature_not_supported THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT v FROM gql.request('LET x TYPED RECORD {a INT,b FLOAT} = {b:1.0,a:1}
        RETURN x.a=1 AND x.b IS TYPED FLOAT AS v') AS t(v boolean));
    ASSERT (SELECT v FROM gql.request('LET x TYPED RECORD {a INT,b FLOAT} = {b:NULL,a:1}
        RETURN x.a=1 AND x.b IS NULL AS v') AS t(v boolean));
    FOR item IN SELECT * FROM (VALUES
        ('{b:1,c:1}','42000'), ('{b:1}','42000'), ('{a:1,b:1,c:1}','42000'),
        ('{a:TRUE,b:1}','42000'), ('{a:NULL,b:1}','22004'), ('{a:128,b:1}','22003')
    ) AS items(value,code) LOOP
        BEGIN
            PERFORM FROM gql.request('LET x TYPED RECORD {a INT8 NOT NULL,b FLOAT} = '||
                item.value||' RETURN x.a IS NULL AS v') AS t(v boolean);
            RAISE EXCEPTION 'invalid record assignment accepted for %',item.value;
        EXCEPTION WHEN OTHERS THEN
            ASSERT SQLSTATE=item.code, item.value||' raised '||SQLSTATE;
        END;
        ROLLBACK;
    END LOOP;
END $record_sites$;

SET TIME ZONE 'America/Los_Angeles';
SELECT gql.request('SESSION SET TIME ZONE ''+09:30''');
DO $$
BEGIN
    ASSERT (SELECT extract(timezone FROM t) = 34200
                   AND d = '2020-01-01 17:34:05+00'::timestamptz
            FROM gql.request($gql$
                RETURN CASE WHEN TRUE THEN LOCAL TIME '12:34:56' ELSE ZONED TIME '12:34:56+01:00' END AS t,
                       COALESCE(LOCAL DATETIME '2020-01-02T03:04:05',
                                ZONED DATETIME '2021-01-02T00:00:00+01:00') AS d
            $gql$) AS r(t timetz, d timestamptz));
END $$;
RESET TIME ZONE;
SELECT gql.request('SESSION CLOSE');
SELECT gql.request('DROP GRAPH type_g');
DROP EXTENSION pg_gql;
SELECT 'value types checked';
