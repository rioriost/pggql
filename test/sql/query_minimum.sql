-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;

-- §24.2(1), Cor. 1. One root schema, GC04 + GG01. No automatic population.
DO $catalog$
DECLARE
    stmt text := 'CREATE PROPERTY GRAPH /minimum TYPED ANY PROPERTY GRAPH';
    previous oid;
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'minimum');
    ASSERT (SELECT array_agg(feature_id ORDER BY feature_id) = ARRAY['GC04','GG01']
            FROM gql.flag(stmt));
    -- GRAPH can itself be a catalog name. It must not consume the type or
    -- a following catalog clause as a graph value expression.
    ASSERT (SELECT array_agg(feature_id || '@' || character_position ORDER BY character_position)
                   = ARRAY['GC04@1','GG01@20','GC04@24']
            FROM gql.flag('CREATE GRAPH graph ANY DROP GRAPH graph'));
    PERFORM gql.request('CREATE GRAPH graph ANY CREATE GRAPH property ANY');
    ASSERT (SELECT count(*) = 2 FROM gql.graphs WHERE graph_name IN ('graph','property'));
    PERFORM gql.request('CREATE OR REPLACE PROPERTY GRAPH graph TYPED ANY DROP GRAPH graph DROP GRAPH property');
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name IN ('graph','property'));
    PERFORM gql.request(stmt);
    SELECT storage_schema::regnamespace::oid INTO STRICT previous
    FROM gql.graphs WHERE graph_name = 'minimum';
    BEGIN
        PERFORM gql.request('DROP GRAPH ./minimum DROP GRAPH CURRENT_SCHEMA/missing');
        RAISE EXCEPTION 'a missing graph did not abort the catalog statement';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    ASSERT (SELECT storage_schema::regnamespace::oid = previous FROM gql.graphs WHERE graph_name = 'minimum');
    PERFORM gql.request('CREATE OR REPLACE GRAPH HOME_SCHEMA/minimum :: ANY GRAPH');
    ASSERT gql._check_graph('minimum') AND NOT EXISTS (SELECT FROM minimum.nodes);
END $catalog$;

-- The host selects the initial graph. Graph updates and USE are optional.
SELECT gql.request('SESSION SET GRAPH minimum');
DO $values$
DECLARE
    keys text[] := ARRAY['s','b','i','f','d','wide','nothing_here'];
    frames gql.property_scalar[] := ARRAY[
        gql.pack_property_scalar(decode('65cc8100e69db1','hex')), gql.pack_property_scalar(true),
        gql.pack_property_scalar('-2147483648'::integer), gql.pack_property_scalar('-0'::float8),
        gql.pack_property_scalar(9007199254740993.1250::numeric),
        gql.pack_property_scalar('9223372036854775807'::bigint), NULL];
    props gql.property_map := gql.pack_property_map(keys, frames);
    a gql.graphid;
    b gql.graphid;
    e gql.graphid;
    stmt text;
    hit boolean;
    item record;
    pos integer;
    detail text;
BEGIN
    INSERT INTO minimum._ids(kind) VALUES ('n') RETURNING id INTO a;
    INSERT INTO minimum.nodes(id, labels, properties) VALUES (a, ARRAY['L','M'], props);
    INSERT INTO minimum._ids(kind) VALUES ('n') RETURNING id INTO b;
    INSERT INTO minimum.nodes(id, labels) VALUES (b, ARRAY['M']);
    INSERT INTO minimum._ids(kind) VALUES ('e') RETURNING id INTO e;
    INSERT INTO minimum.edges(id, source, target, label, properties) VALUES (e, a, b, 'E', props);
    INSERT INTO minimum._ids(kind) VALUES ('e') RETURNING id INTO e;
    INSERT INTO minimum.edges(id, source, target, label, directed) VALUES (e, a, b, 'U', false);

    -- §24.2(3). Compare frames, since SQL equality collapses signed zeros
    -- and numerically equal values of different GQL types.
    FOR pos IN 1..cardinality(keys) LOOP
        stmt := format('MATCH (x:L)-[y:E]->() RETURN x.%1$s AS nx, y.%1$s AS ey', keys[pos]);
        ASSERT NOT EXISTS (SELECT FROM gql.flag(stmt)), stmt;
        SELECT * INTO STRICT item FROM gql.request(stmt) AS t(nx gql.property_scalar, ey gql.property_scalar);
        ASSERT gql.property_scalar_send(item.nx) IS NOT DISTINCT FROM gql.property_scalar_send(frames[pos])
           AND gql.property_scalar_send(item.ey) IS NOT DISTINCT FROM gql.property_scalar_send(frames[pos]), stmt;
    END LOOP;
    -- §18.9 spelling witnesses only. Explicit CAST itself is optional (GA05).
    SELECT * INTO STRICT item FROM gql.request($q$
        RETURN CAST(1 AS SIGNED INTEGER) AS i, CAST(1 AS INTEGER) AS j, CAST(1 AS INT) AS k,
            CAST('文' AS STRING) AS s, CAST('文' AS VARCHAR) AS t, CAST(TRUE AS BOOLEAN) AS b,
            CAST(TRUE AS BOOL) AS c, CAST(1 AS FLOAT) AS f
    $q$) AS t(i integer, j integer, k integer, s text, t text, b boolean, c boolean, f float8);
    ASSERT item.i = 1 AND item.j = 1 AND item.k = 1 AND item.s = '文' AND item.t = '文'
       AND item.b AND item.c AND item.f = 1;

    -- §21.1/§21.3. Non-reserved words and spellings also used by extensions
    -- remain valid binding names. Exercise declaration, correlation and ORDER BY.
    FOREACH stmt IN ARRAY ARRAY[
        'GRAPH','TABLE','Graph','table','NaN','nan','NAN','東京','binding','bindings','property',
        'node','vertex','edge','edges','relationship','relationships','element','ELEMENTS',
        'source','destination','directed','undirected','connecting','label','labels','labeled',
        'acyclic','simple','walk','trail','shortest','groups','keep','different','repeatable',
        'nfc','nfd','nfkc','nfkd','normalized','first','last','no','only','ordinality','read',
        'write','transaction','temp','to','without','zone'
    ] LOOP
        FOR item IN SELECT format(template, stmt) AS q FROM (VALUES
            ('MATCH (%1$s:L) RETURN %1$s IS NOT NULL AS ok'),
            ('MATCH (%1$s:L) ORDER BY %1$s RETURN %1$s.b IS TRUE AS ok'),
            ('MATCH (%1$s:L) RETURN CASE %1$s WHEN %1$s THEN TRUE ELSE FALSE END AS ok'),
            ('MATCH (%1$s:L) RETURN COALESCE(%1$s,NULL) = %1$s AS ok'),
            ('MATCH (%1$s:L WHERE %1$s.b) RETURN EXISTS { (q) WHERE q = %1$s } AS ok'),
            ('MATCH ()-[%1$s:E]->() RETURN %1$s IS NOT NULL AS ok'),
            ('MATCH (x:L) RETURN x.b IS TRUE AS %1$s ORDER BY %1$s DESC'),
            ('MATCH (%1$s:L) RETURN %1$s IS NOT NULL AS %1$s ORDER BY %1$s'),
            ('MATCH (%1$s:L) RETURN EXISTS { (q) WHERE q=%1$s } AS %1$s ORDER BY %1$s DESC'),
            ('MATCH (%1$s:L) RETURN EXISTS { MATCH (q) RETURN %1$s IS NOT NULL AS v } AS ok'),
            ('MATCH (%1$s:L) RETURN %1$s = %1$s AS ok'),
            ('MATCH (%1$s:L) RETURN MAX(%1$s) = %1$s AS ok'),
            ('MATCH (%1$s:L) RETURN %1$s.i = -2147483648 AS ok'),
            ('MATCH (%1$s:L) WHERE %1$s.b RETURN TRUE AS ok'),
            ('MATCH (%1$s:L) RETURN %1$s.b IS TRUE AS ok'),
            ('MATCH (p:L) RETURN EXISTS { (%1$s) WHERE p=%1$s } AS ok'),
            ('MATCH (p:L) RETURN EXISTS { (%1$s WHERE %1$s.b) } AS ok')
        ) AS examples(template) LOOP
            ASSERT NOT EXISTS (SELECT FROM gql.flag(item.q)), item.q;
            SELECT v INTO STRICT hit FROM gql.request(item.q) AS t(v boolean);
            ASSERT hit, item.q;
        END LOOP;
    END LOOP;
    ASSERT (SELECT z = 'NaN'::float8 FROM gql.request('MATCH (nan:L) RETURN NAN AS z') AS t(z float8));
    ASSERT (SELECT count(*) = 2 FROM gql.request('MATCH (graph)-[table:U]-(x) RETURN graph')
            AS t(g gql.typed_node_value));
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH ()-[e:U]->() RETURN e') AS t(e gql.typed_edge_value));

    -- §§14,16,19–22. Explicit and absent null properties, optional matches,
    -- three-valued logic, Unicode, numeric combination, unit set functions.
    FOR stmt IN VALUES
        ('MATCH (p IS L & (M|!M)) RETURN p.nothing_here IS NULL AND p.absent IS NULL AS ok'),
        ('MATCH (p:L) OPTIONAL MATCH (p)-[q:Missing]->(r) RETURN q IS NULL AND r IS NULL AND p.b AS ok'),
        ('MATCH (p:L) MATCH (p)-[e:E]->(q) RETURN EXISTS {(p)-[e]-(q)} AND p <> q AS ok'),
        ('MATCH (p:L) RETURN NOT p.s IS NORMALIZED AND NORMALIZE(p.s) IS NFC NORMALIZED AS ok'),
        ($q$MATCH (p:L) RETURN CHAR_LENGTH(p.s) = 4 AND RIGHT(p.s,2) = '\u0000東'
              AND LEFT(NORMALIZE(p.s),1) = 'é' AND p.s <> NORMALIZE(p.s) AS ok$q$),
        ('MATCH (p:L) RETURN p.d > 9007199254740992e0 AND p.wide < 9223372036854775808 AS ok'),
        ('MATCH (p:L) RETURN +p.i = -2147483648 AND p.f = 0 AND p.b IS NOT UNKNOWN AS ok'),
        ('MATCH (p:L) RETURN MIN(p).b AND MAX(p) = p AND COUNT(p.i) = 1 AS ok'),
        ('RETURN CASE WHEN UNKNOWN THEN FALSE ELSE (TRUE AND UNKNOWN) IS UNKNOWN END AS ok'),
        ('RETURN COALESCE(NULL,1,2e0) = 1 AND NULLIF(1,1) IS NULL AS ok'),
        ('RETURN SUM(3) = 3 AND AVG(2e0) = 2 AND COUNT(*) = 1 AS ok'),
        ('RETURN LOWER(TRIM('' XYZ '')) = ''xyz'' AND UPPER(''ß'') = ''SS'' AS ok'),
        ('RETURN 1_0 + 2 * 3 = 16 AND 2e0 / 4 = 5e-1 AS ok'),
        ('{ RETURN DISTINCT TRUE AS ok ORDER BY ok }')
    LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(stmt)), stmt;
        SELECT v INTO STRICT hit FROM gql.request(stmt) AS t(v boolean);
        ASSERT hit, stmt;
    END LOOP;
    ASSERT (SELECT array_agg(v) = ARRAY[false,true] FROM gql.request(
        'MATCH (p) RETURN DISTINCT p.b IS TRUE AS v ORDER BY v ASCENDING') AS t(v boolean));
    ASSERT (SELECT ok FROM gql.request($q$RETURN $東京 = 7 AND $"two words" = 1e0 AS ok$q$,
        ARRAY[ROW('東京', gql.pack_property_scalar(7))::gql.parameter,
              ROW('two words', gql.pack_property_scalar(1::float8))::gql.parameter]) AS t(ok boolean));

    -- §§4.7, 22.1, 23.1. Validation of unreachable code precedes evaluation.
    FOR item IN SELECT * FROM (VALUES
        ('RETURN 1 / 0 AS v','22012'),
        ('MATCH (p:L) RETURN -p.i AS v','22003'),
        ('MATCH (p:L) RETURN p.b = p.s AS v','22G04'),
        ('MATCH (p:L) RETURN LEFT(p.s,-1) AS v','22011'),
        ('RETURN CASE WHEN TRUE THEN TRUE ELSE $missing END AS v','42000'),
        ('MATCH (p:Missing) RETURN unknown_name AS v','42000'),
        ('MATCH (type) RETURN type','42000'),
        ('MATCH (TEMP p) RETURN p IS NOT NULL AS ok','42000'),
        ('RETURN NO BINDINGS','42000'),
        ('RETURN *','42000'),
        ('RETURN 1 AS x, 2 AS x','42000'),
        ('RETURN 1','42000')
    ) AS failures(q, state) LOOP
        BEGIN
            IF item.state = '22012' THEN
                PERFORM FROM gql.request(item.q) AS t(v numeric);
            ELSIF item.state IN ('22003','22011') THEN
                PERFORM FROM gql.request(item.q) AS t(v gql.property_scalar);
            ELSE
                PERFORM FROM gql.request(item.q) AS t(v boolean);
            END IF;
            RAISE EXCEPTION 'accepted %', item.q;
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLSTATE = item.state AND detail LIKE 'Status: error: %',
                item.q || ' -> ' || SQLSTATE || ' ' || SQLERRM || ' ' || detail;
        END;
    END LOOP;
END $values$;
SELECT gql.request('SESSION CLOSE');
SELECT gql.request('DROP GRAPH CURRENT_SCHEMA/minimum');
DROP EXTENSION pg_gql;
SELECT 'minimum profile checked';
