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

-- §14.12 SR 27b, §14.10 SR 4c. The last projection determines the
-- DISTINCT key. A computed sort key must not affect the result arity.
-- §4.6.2 D5. Keep the fixture when rolling back each failed procedure.
DO $$
DECLARE
    q text := ' FROM gr MATCH (n)';
    source text;
    suffix text;
BEGIN
    PERFORM gql.request('CREATE GRAPH gr ANY');
    PERFORM gql.request('USE gr INSERT (:S {i:2,k:1})-[:R {x:2}]->(:M {i:1,k:1})-[:R {x:1}]->(:T {i:3,k:2})');
    COMMIT;
    FOR suffix IN VALUES ('k+1 DESC'), ('CAST(n.k AS INT)+1 DESC'),
        ('CASE k WHEN 1 THEN 4 ELSE 0 END'), ('1+1, k DESC')
    LOOP
        source := 'SELECT DISTINCT CAST(n.k AS INT) AS k' || q || ' ORDER BY ' || suffix;
        ASSERT ARRAY(SELECT k FROM gql.request(source) AS t(k int)) = ARRAY[2,1], source;
        ASSERT ARRAY(SELECT k FROM gql.query(NULL,source || ' OFFSET 1 LIMIT 1') AS t(k int)) = ARRAY[1], source;
    END LOOP;
    ASSERT ARRAY(SELECT k FROM gql.request(
        'SELECT DISTINCT CAST(n.k AS INT) AS k, COUNT(*) AS v' || q || ' GROUP BY k ORDER BY COUNT(*)+1')
        AS t(k int,v bigint)) = ARRAY[2,1];
    ASSERT ARRAY(SELECT v FROM gql.request('SELECT DISTINCT COUNT(*) AS v' || q || ' ORDER BY COUNT(*)+1')
        AS t(v bigint)) = ARRAY[1]::bigint[];
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'SELECT DISTINCT 1 AS k' || q || ' WHERE FALSE ORDER BY k+1') AS t(k jsonb));
    ASSERT ARRAY(SELECT k FROM gql.request(
        'SELECT DISTINCT CAST(n.i AS INT)+1 AS k' || q || ' ORDER BY (CAST(n.i AS INT)+1)*2 DESC')
        AS t(k numeric)) = ARRAY[4,3,2]::numeric[];
    ASSERT ARRAY(SELECT i FROM gql.request(
        'SELECT DISTINCT CAST(b.i AS INT) AS i FROM gr MATCH (a)-[e]->{1,2}(b) ORDER BY i+1 DESC LIMIT 1')
        AS t(i int)) = ARRAY[3];
    BEGIN
        PERFORM * FROM gql.request('SELECT DISTINCT n.i AS i' || q || ' ORDER BY i/0 LIMIT 0')
            AS t(i property_scalar);
        RAISE EXCEPTION 'page suppressed a sort expression error';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    FOR suffix IN VALUES ('n.i'), ('n.i+1'), ('COUNT(*)'), ('missing+1')
    LOOP
        BEGIN
            PERFORM * FROM gql.request('SELECT DISTINCT n.k AS k' || q || ' ORDER BY ' || suffix)
                AS t(k property_scalar);
            RAISE EXCEPTION 'discarded value reached DISTINCT sort %', suffix;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM * FROM gql.request('USE gr MATCH (n) RETURN DISTINCT n.k AS k ORDER BY n.i')
            AS t(k property_scalar);
        RAISE EXCEPTION 'RETURN DISTINCT accepted a discarded input';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;

    ASSERT (SELECT c=1 FROM gql.request(
        'SELECT COUNT(*) AS c FROM { SELECT DISTINCT * FROM gr MATCH () ORDER BY 1+1 }') AS t(c bigint));

    -- Preserve the typed snapshot, including graph, labels, endpoints,
    -- direction and property frames. Duplicate bindings share one identity.
    ASSERT ARRAY(SELECT (v).labels[1] FROM gql.request(
        'SELECT DISTINCT n AS v FROM gr MATCH (n),(b) ORDER BY v.i, v DESC')
        AS t(v typed_node_value) WHERE (v).graph='gr') = ARRAY['M','S','T'];
    ASSERT ARRAY(SELECT _property_frame_to_jsonb(get_property_scalar((v).properties,'x'))
        FROM gql.request('SELECT DISTINCT e AS v FROM gr MATCH ()-[e]->() ORDER BY v.x')
        AS t(v typed_edge_value) WHERE (v).directed AND (v).source<>(v).target
        AND (v).label='R' AND (v).graph='gr') = ARRAY['1','2']::jsonb[];
    ASSERT ARRAY(SELECT (v).labels[1] FROM gql.request('SELECT n AS v' || q || ' ORDER BY v.i')
        AS t(v typed_node_value)) = ARRAY['M','S','T'];
    ASSERT ARRAY(SELECT (v).labels[1] FROM gql.request('SELECT n AS v' || q || ' ORDER BY n.i+1')
        AS t(v typed_node_value)) = ARRAY['M','S','T'];
    ASSERT ARRAY(SELECT (v).labels[1] FROM gql.request(
        'SELECT DISTINCT a AS v FROM gr MATCH ALL SHORTEST (a)-[e]->(b) ORDER BY v.i')
        AS t(v typed_node_value)) = ARRAY['M','S'];
    ASSERT ARRAY(SELECT (v).labels[1] FROM gql.request(
        'SELECT DISTINCT b AS v FROM gr MATCH (a)-[e]->{1,2}(b) ORDER BY v.i')
        AS t(v typed_node_value)) = ARRAY['M','T'];
    ASSERT (SELECT v IS NULL FROM gql.request(
        'SELECT DISTINCT b AS v FROM gr OPTIONAL MATCH (a:Missing)-[e]->{1,2}(b) ORDER BY v.i')
        AS t(v typed_node_value));
    ASSERT ARRAY(SELECT (v).labels[1] FROM gql.query(NULL,
        'SELECT DISTINCT n AS v,COUNT(*) AS c' || q || ' GROUP BY n HAVING COUNT(*)>0 ORDER BY v')
        AS t(v typed_node_value,c bigint) WHERE c=1) = ARRAY['S','M','T'];
    ASSERT ARRAY(SELECT (v).labels[1] FROM gql.request(
        'SELECT DISTINCT a AS v FROM { SELECT n AS a' || q || ' } ORDER BY CAST(v.i AS INT)+1 OFFSET 1 LIMIT 1')
        AS t(v typed_node_value)) = ARRAY['S'];
    ASSERT (SELECT v IS NULL FROM gql.request(
        'SELECT n AS v FROM gr OPTIONAL MATCH (n:Missing)') AS t(v typed_node_value));
    ASSERT ARRAY(SELECT _property_frame_to_jsonb(v) FROM gql.request(
        'SELECT a.i AS v FROM { SELECT n AS a' || q || ' } ORDER BY v') AS t(v property_scalar))
        = ARRAY['1','2','3']::jsonb[];
    ASSERT ARRAY(SELECT _property_frame_to_jsonb(v) FROM gql.query(NULL,
        'SELECT DISTINCT n.k AS v' || q || ' ORDER BY v+1 DESC') AS t(v property_scalar))
        = ARRAY['2','1']::jsonb[];
    ASSERT ARRAY(SELECT _property_frame_to_jsonb(v) FROM gql.request(
        'SELECT DISTINCT x AS v FROM { SELECT n.k AS x' || q || ' } ORDER BY v+1 DESC')
        AS t(v property_scalar)) = ARRAY['2','1']::jsonb[];
    ASSERT ARRAY(SELECT _property_frame_to_jsonb(v) FROM gql.request(
        'SELECT DISTINCT n.k AS v' || q || ' ORDER BY CAST(v AS INT) DESC')
        AS t(v property_scalar)) = ARRAY['2','1']::jsonb[];
    ASSERT ARRAY(SELECT _property_frame_to_jsonb(v) FROM gql.request(
        'USE gr MATCH (n) RETURN n AS a NEXT SELECT a.i AS v') AS t(v property_scalar)
        ORDER BY 1) = ARRAY['1','2','3']::jsonb[];
    ASSERT ARRAY(SELECT c FROM gql.request(
        'SELECT DISTINCT n.k AS k,COUNT(*) AS c' || q || ' GROUP BY k HAVING COUNT(*)>0 ORDER BY k,c')
        AS t(k property_scalar,c bigint)) = ARRAY[2,1]::bigint[];
    ASSERT ARRAY(SELECT i FROM gql.request('SELECT CAST(n.i AS INT) AS i' || q || ' ORDER BY n.k,i DESC')
        AS t(i int)) = ARRAY[2,1,3];
    ASSERT (SELECT count(*)=3 AND count(v)=0 FROM gql.request('SELECT n.missing AS v' || q)
        AS t(v property_scalar));

    -- ALL retains duplicate rows. Alias expressions may still use private
    -- inputs in the ordinary ORDER BY scope. No private slot is returned.
    source := 'SELECT CAST(n.i AS INT) AS x' || q;
    ASSERT ARRAY(SELECT x FROM gql.request(source || ' ORDER BY x+1 DESC') AS t(x int))
        = ARRAY[3,2,1];
    ASSERT ARRAY(SELECT x FROM gql.query(NULL,source || ' ORDER BY CASE x WHEN 2 THEN 8 ELSE x END')
        AS t(x int)) = ARRAY[1,3,2];
    ASSERT ARRAY(SELECT x FROM gql.request(source || ' ORDER BY x+n.k+n.k DESC OFFSET 1 LIMIT 2')
        AS t(x int)) = ARRAY[2,1];
    ASSERT ARRAY(SELECT x FROM gql.request(source || ' ORDER BY x+n.missing, x DESC') AS t(x int))
        = ARRAY[3,2,1];
    ASSERT ARRAY(SELECT x FROM gql.request(
        'SELECT x AS y FROM { ' || source || ' } ORDER BY y+x DESC') AS t(x int))
        = ARRAY[3,2,1];
    ASSERT ARRAY(SELECT _property_frame_to_jsonb(k) FROM gql.request(
        'SELECT ALL n.k AS k' || q || ' ORDER BY k+1 DESC, n.i') AS t(k property_scalar))
        = ARRAY['2','1','1']::jsonb[];
    ASSERT ARRAY(SELECT _property_frame_to_jsonb(k) FROM gql.request(
        'SELECT n.i+1 AS k' || q || ' ORDER BY k*2 DESC') AS t(k property_scalar))
        = ARRAY['4','3','2']::jsonb[];
    ASSERT ARRAY(SELECT _property_frame_to_jsonb(k) FROM gql.query(NULL,
        'SELECT DISTINCT n.k+1 AS k' || q || ' ORDER BY k+1 DESC') AS t(k property_scalar))
        = ARRAY['3','2']::jsonb[];
    ASSERT ARRAY(SELECT (v).labels[1] FROM gql.request('SELECT n AS v' || q ||
        ' ORDER BY v.k ASC, v.i DESC') AS t(v typed_node_value)) = ARRAY['S','M','T'];
    ASSERT ARRAY(SELECT k FROM gql.request('SELECT CAST(n.k AS INT) AS k,COUNT(*) AS c' || q ||
        ' GROUP BY k HAVING COUNT(*)>0 ORDER BY c DESC') AS t(k int,c bigint)) = ARRAY[1,2];
    ASSERT ARRAY(SELECT k FROM gql.request('SELECT CAST(n.k AS INT) AS k,COUNT(*) AS c' || q ||
        ' GROUP BY k HAVING COUNT(*)>0 ORDER BY k+MIN(CAST(n.i AS INT)) DESC,k')
        AS t(k int,c bigint)) = ARRAY[2,1];
    ASSERT ARRAY(SELECT i FROM gql.request('SELECT CAST(n.k AS INT) AS k,CAST(n.i AS INT) AS i' ||
        q || ' ORDER BY k+1,n') AS t(k int,i int)) = ARRAY[2,1,3];
    -- A second sort expression must not change the scope of the first.
    FOR suffix IN VALUES ('i+1'), ('i+1,v+1'), ('i*3+v')
    LOOP
        ASSERT ARRAY(SELECT v FROM gql.request(
            'SELECT -i AS i,i AS v FROM { SELECT CAST(n.i AS INT) AS i' || q ||
            ' } ORDER BY ' || suffix) AS t(i int,v int)) = ARRAY[1,2,3];
    END LOOP;
    ASSERT ARRAY(SELECT x FROM gql.request('SELECT CAST(n.k AS INT) AS n,CAST(n.i AS INT) AS x' ||
        q || ' ORDER BY x+n.i DESC') AS t(n int,x int)) = ARRAY[3,2,1];
    -- §14.12 SR 19. A result alias alone is legal, but a reference
    -- inside a computed sort expression must be a grouping element.
    FOR suffix IN VALUES ('ALL'), ('DISTINCT')
    LOOP
        BEGIN
            PERFORM * FROM gql.request('SELECT ' || suffix ||
                ' CAST(n.k AS INT) AS k,COUNT(*) AS c' || q || ' GROUP BY k ORDER BY c+1 DESC')
                AS t(k int,c bigint);
            RAISE EXCEPTION 'alias allowed in grouped sort expression for %', suffix;
        EXCEPTION WHEN grouping_error THEN NULL;
        END;
    END LOOP;
    ASSERT ARRAY(SELECT v FROM gql.request(
        'SELECT CAST(a.i AS INT) AS v FROM gr MATCH (a)-[e]->{1,2}(b) ORDER BY v+b.i DESC')
        AS t(v int)) = ARRAY[2,1,2];
    BEGIN
        PERFORM * FROM gql.request(source || ' ORDER BY x/0 LIMIT 0') AS t(x int);
        RAISE EXCEPTION 'empty page suppressed an error in an alias expression';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    BEGIN
        PERFORM * FROM gql.request('SELECT CAST(n.k AS INT) AS k,COUNT(*) AS c' || q ||
            ' GROUP BY k ORDER BY k+n.i DESC') AS t(k int,c bigint);
        RAISE EXCEPTION 'alias allowed an ungrouped private input';
    EXCEPTION WHEN grouping_error THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.request('SELECT DISTINCT CAST(n.i AS INT) AS x' || q ||
            ' ORDER BY x+n.k DESC') AS t(x int);
        RAISE EXCEPTION 'alias allowed a discarded input in DISTINCT';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;

    -- §14.12 SR 12–13, 16, 19–22. A grouping name denotes an input
    -- even when the last projection introduces an alias with that name.
    source := 'SELECT CAST(n.k AS INT) AS n, COUNT(*) AS c' || q || ' GROUP BY n ORDER BY n';
    ASSERT ARRAY(SELECT c FROM gql.request(source) AS t(n int,c bigint)) = ARRAY[1,1,1]::bigint[];
    ASSERT NOT EXISTS (SELECT FROM gql.flag(source) WHERE feature_id='PGGQL_SELECT_GROUP_ALIAS');
    ASSERT ARRAY(SELECT n FROM gql.query(NULL,'SELECT COUNT(*) AS n' || q ||
        ' GROUP BY n ORDER BY n') AS t(n bigint)) = ARRAY[1,1,1]::bigint[];
    ASSERT ARRAY(SELECT x FROM gql.request('SELECT CAST(n.i AS INT)+1 AS x, COUNT(*) AS c' ||
        q || ' GROUP BY n HAVING n.k=1 ORDER BY n.i+1 DESC') AS t(x numeric,c bigint))
        = ARRAY[3,2]::numeric[];
    ASSERT ARRAY(SELECT _property_frame_to_jsonb(x) FROM gql.request(
        'SELECT n.i+1 AS x, COUNT(*) AS c' || q ||
        ' GROUP BY n HAVING n.i+1>2 ORDER BY n.i DESC') AS t(x property_scalar,c bigint))
        = ARRAY['4','3']::jsonb[];
    ASSERT ARRAY(SELECT (v).labels[1] FROM gql.request('SELECT DISTINCT n AS v, COUNT(*) AS c' ||
        q || ' GROUP BY n ORDER BY n.i DESC OFFSET 1 LIMIT 1') AS t(v typed_node_value,c bigint))
        = ARRAY['S'];
    ASSERT NOT EXISTS (SELECT FROM gql.request('SELECT CAST(n.i AS INT)+1/0 AS x, COUNT(*) AS c' ||
        q || ' GROUP BY n HAVING FALSE') AS t(x numeric,c bigint));
    ASSERT NOT EXISTS (SELECT FROM gql.request('SELECT i+1/0 AS x, COUNT(*) AS c FROM { ' ||
        'SELECT CAST(n.i AS INT) AS i' || q || ' } GROUP BY i HAVING FALSE') AS t(x numeric,c bigint));
    source := ' FROM { SELECT CAST(n.i AS INT) AS i, CAST(n.k AS INT) AS k' || q || ' }';
    ASSERT ARRAY(SELECT i FROM gql.request('SELECT -i AS i,COUNT(*) AS c' || source ||
        ' GROUP BY i ORDER BY i') AS t(i int,c bigint)) = ARRAY[-3,-2,-1];
    ASSERT ARRAY(SELECT i FROM gql.request('SELECT -i AS i,COUNT(*) AS c' || source ||
        ' GROUP BY i ORDER BY i+1') AS t(i int,c bigint)) = ARRAY[-1,-2,-3];
    ASSERT ARRAY(SELECT i FROM gql.request('SELECT -i AS i,COUNT(*) AS c' || source ||
        ' GROUP BY i ORDER BY (i)') AS t(i int,c bigint)) = ARRAY[-1,-2,-3];
    ASSERT ARRAY(SELECT i FROM gql.request('SELECT -i AS i' || source ||
        ' ORDER BY (i)') AS t(i int)) = ARRAY[-1,-2,-3];
    ASSERT ARRAY(SELECT k FROM gql.request('SELECT DISTINCT k AS x,COUNT(*) AS k' || source ||
        ' GROUP BY k ORDER BY (k)') AS t(x int,k bigint)) = ARRAY[2,1]::bigint[];
    ASSERT ARRAY(SELECT k FROM gql.request('SELECT COUNT(*) AS k' || source ||
        ' GROUP BY k HAVING k=1 ORDER BY k') AS t(k bigint)) = ARRAY[2]::bigint[];
    ASSERT ARRAY(SELECT k FROM gql.request('SELECT COUNT(*) AS k' || source ||
        ' GROUP BY k ORDER BY k+1') AS t(k bigint)) = ARRAY[2,1]::bigint[];
    ASSERT ARRAY(SELECT x FROM gql.request('SELECT k*3+i AS x, COUNT(*) AS c' ||
        source || ' GROUP BY k,i HAVING i>0 ORDER BY x') AS t(x numeric,c bigint))
        = ARRAY[4,5,9]::numeric[];
    ASSERT ARRAY(SELECT x FROM gql.request('SELECT DISTINCT k AS x, COUNT(*) AS c' ||
        source || ' GROUP BY k ORDER BY k+1') AS t(x int,c bigint)) = ARRAY[1,2];
    ASSERT ARRAY(SELECT c FROM gql.request('SELECT COUNT(*) AS c' || source ||
        ' GROUP BY k ORDER BY k+1 DESC') AS t(c bigint)) = ARRAY[1,2]::bigint[];
    FOR suffix IN VALUES ('SELECT k AS i,COUNT(*) AS c' || source || ' GROUP BY i'),
        ('SELECT COUNT(*) AS i' || source || ' GROUP BY k ORDER BY i+1'),
        ('SELECT COUNT(*) AS c' || source || ' GROUP BY k ORDER BY (c)'),
        ('SELECT COUNT(*) AS c' || source || ' ORDER BY (c)'),
        ('SELECT COUNT(*) AS c' || source || ' GROUP BY k ORDER BY SUM(i)'),
        ('SELECT COUNT(*) AS c' || source || ' GROUP BY k ORDER BY CASE i WHEN 1 THEN 2 ELSE 3 END'),
        ('SELECT COUNT(*) AS c' || source || ' GROUP BY k HAVING c>0'),
        ('SELECT COUNT(*) AS c' || source || ' GROUP BY k ORDER BY i')
    LOOP
        BEGIN
            PERFORM * FROM gql.request(suffix) AS t(c bigint);
            RAISE EXCEPTION 'invalid SELECT scope accepted %', suffix;
        EXCEPTION WHEN grouping_error THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM * FROM gql.request('SELECT DISTINCT COUNT(*) AS k' || source ||
            ' GROUP BY k ORDER BY k+1') AS t(k bigint);
        RAISE EXCEPTION 'discarded input captured the same-named aggregate result';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    -- A nonaggregate key is evaluated after the filter. Aggregate keys
    -- are computed by the first RETURN, even in a mixed ORDER BY list.
    FOR suffix IN VALUES (q || ' GROUP BY n HAVING FALSE ORDER BY n.i/0'),
        (source || ' GROUP BY k HAVING FALSE ORDER BY k/0'), (q || ' HAVING FALSE ORDER BY 1/0')
    LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.request('SELECT COUNT(*) AS c' || suffix) AS t(c bigint));
    END LOOP;
    BEGIN
        PERFORM FROM gql.request('SELECT COUNT(*) AS c' || source ||
            ' GROUP BY k HAVING FALSE ORDER BY SUM(k)+1/0,k+1') AS t(c bigint);
        RAISE EXCEPTION 'aggregate sort expression skipped before HAVING';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    -- Existing explicit extensions and the old alias-first rule.
    ASSERT ARRAY(SELECT character_position FROM gql.flag(
        'SELECT n.k AS x' || q || ' GROUP BY x ORDER BY x') WHERE feature_id='PGGQL_SELECT_GROUP_ALIAS')
        = ARRAY[length('SELECT n.k AS x' || q || ' GROUP BY ')+1];
    ASSERT (SELECT count(*)=1 FROM gql.flag('SELECT n.k AS x' || q || ' GROUP BY x')
        WHERE feature_id='PGGQL_SELECT_GROUP_WITHOUT_AGGREGATE');
    ASSERT ARRAY(SELECT feature_id FROM gql.flag('SELECT i AS v' || source ||
        ' ORDER BY k+1') WHERE feature_id IN ('GQ16','GA07') ORDER BY feature_id) = ARRAY['GA07','GQ16'];
    SET LOCAL pg_gql.legacy_select_grouping = on;
    ASSERT ARRAY(SELECT c FROM gql.request('SELECT CAST(n.i AS INT)-CAST(n.i AS INT) AS x,COUNT(*) AS c' ||
        q || ' HAVING TRUE ORDER BY x') AS t(x numeric,c bigint)) = ARRAY[3]::bigint[];
    ASSERT ARRAY(SELECT c FROM gql.request('SELECT CAST(n.k AS INT) AS n, COUNT(*) AS c' ||
        q || ' GROUP BY n ORDER BY n') AS t(n int,c bigint)) = ARRAY[2,1]::bigint[];
    ASSERT ARRAY(SELECT c FROM gql.request('SELECT COUNT(*) AS c' || source ||
        ' GROUP BY k ORDER BY SUM(i), k') AS t(c bigint)) = ARRAY[2,1]::bigint[];
    SET LOCAL pg_gql.legacy_select_grouping = off;


    -- SR 12, 19, 25. A GROUP BY name and a parenthesized sort key
    -- bind the incoming value even when an inner aggregate reuses its name.
    FOR suffix IN VALUES (q), (' FROM { SELECT n' || q || ' }')
    LOOP
        ASSERT ARRAY(SELECT hit FROM gql.request('SELECT CAST(n.i AS INT) AS z, EXISTS {
            SELECT COUNT(*) AS n FROM gr MATCH (m) GROUP BY n HAVING n.i=2 ORDER BY (n)
            } AS hit' || suffix || ' ORDER BY z') AS t(z int,hit boolean)) = ARRAY[false,true,false];
        ASSERT ARRAY(SELECT hit FROM gql.request('SELECT DISTINCT EXISTS {
            SELECT 1 AS n FROM gr MATCH (m) ORDER BY (n)
            } AS hit, COUNT(*) AS c' || suffix || ' GROUP BY n HAVING TRUE')
            AS t(hit boolean,c bigint)) = ARRAY[true];
    END LOOP;
    FOR source IN VALUES ('SELECT 1 AS n FROM gr MATCH (m) GROUP BY n'),
        ('SELECT 1 AS n FROM gr MATCH (m) ORDER BY (n)')
    LOOP
        BEGIN
            PERFORM FROM gql.request('SELECT DISTINCT EXISTS { ' || source || ' } AS hit,
                COUNT(*) AS c' || q) AS t(hit boolean,c bigint);
            RAISE EXCEPTION 'alias hid a discarded outer input in %', source;
        EXCEPTION WHEN grouping_error THEN NULL;
        END;
    END LOOP;
    -- A bare sort key still reads its output alias.
    ASSERT (SELECT hit FROM gql.request('SELECT DISTINCT EXISTS {
        SELECT 1 AS n FROM gr MATCH (m) ORDER BY n } AS hit, COUNT(*) AS c' || q)
        AS t(hit boolean,c bigint));

    -- A dynamic source column carries the property frame directly. Compare
    -- it with local dynamic and static values in the nested query.
    source := ' FROM { SELECT n.i AS i' || q || ' }';
    ASSERT ARRAY(SELECT hit FROM gql.request('SELECT CAST(i AS INT) AS z, EXISTS {
        SELECT 1 AS p FROM gr MATCH (m:S) WHERE m.i=i } AS hit' || source || ' ORDER BY z')
        AS t(z int,hit boolean)) = ARRAY[false,true,false];
    ASSERT ARRAY(SELECT hit FROM gql.request('SELECT DISTINCT EXISTS {
        SELECT 1 AS p FROM gr MATCH (m:S) WHERE i=CAST(m.i AS INT) } AS hit, COUNT(*) AS c' ||
        source || ' GROUP BY i HAVING i>1 ORDER BY hit') AS t(hit boolean,c bigint)) = ARRAY[false,true];
    ASSERT ARRAY(SELECT c FROM gql.request('SELECT COUNT(*) AS c' || source ||
        ' GROUP BY i HAVING EXISTS { SELECT 1 AS p FROM gr MATCH (m:S) WHERE i=m.i }')
        AS t(c bigint)) = ARRAY[1]::bigint[];
    ASSERT ARRAY(SELECT hit FROM gql.request('SELECT CAST(i AS INT) AS z, EXISTS {
        SELECT COUNT(*) AS i FROM gr MATCH (m) GROUP BY i HAVING i=2 ORDER BY i+1
        } AS hit' || source || ' ORDER BY z') AS t(z int,hit boolean)) = ARRAY[false,true,false];

    -- Projection subqueries precede the outer FROM in the input text.
    -- Flag real alias extensions only after the surrounding names are known.
    ASSERT NOT EXISTS (SELECT FROM gql.flag('SELECT EXISTS {
        SELECT COUNT(*) AS n FROM gr MATCH (m) GROUP BY n } AS hit' || q)
        WHERE feature_id='PGGQL_SELECT_GROUP_ALIAS');
    ASSERT NOT EXISTS (SELECT FROM gql.flag('SELECT EXISTS {
        SELECT COUNT(*) AS i FROM gr MATCH (m) GROUP BY i } AS hit' || source)
        WHERE feature_id='PGGQL_SELECT_GROUP_ALIAS');
    ASSERT EXISTS (SELECT FROM gql.flag('SELECT x FROM {
        SELECT m.i AS x FROM gr MATCH (m) GROUP BY x }')
        WHERE feature_id='PGGQL_SELECT_GROUP_ALIAS');

    -- §14.12 SR 25–26. Imported typed elements match by graph, kind
    -- and identity. Neither OPTIONAL nor a second source may rebind them.
    source := ' FROM { SELECT n FROM gr MATCH (n) }';
    ASSERT ARRAY(SELECT hit FROM gql.request(
        'SELECT CAST(n.i AS INT) AS z, EXISTS { SELECT 1 AS p FROM gr MATCH (n:S) } AS hit' ||
        source || ' ORDER BY z') AS t(z int,hit boolean)) = ARRAY[false,true,false];
    ASSERT ARRAY(SELECT hit FROM gql.request(
        'SELECT CAST(n.i AS INT) AS z, EXISTS { SELECT 1 AS p FROM gr MATCH (n)-[:R]->{1,2}(b) } AS hit' ||
        source || ' ORDER BY z') AS t(z int,hit boolean)) = ARRAY[true,true,false];
    ASSERT ARRAY(SELECT hit FROM gql.request(
        'SELECT CAST(n.i AS INT) AS z, EXISTS { SELECT 1 AS p FROM gr MATCH (n)-[:R]->(m),
        gr MATCH (m)-[:R]->(b) } AS hit' || source || ' ORDER BY z') AS t(z int,hit boolean))
        = ARRAY[false,true,false];
    ASSERT ARRAY(SELECT hit FROM gql.request(
        'SELECT CAST(n.i AS INT) AS z, EXISTS { SELECT n AS p FROM gr OPTIONAL MATCH (n:Dummy)
        WHERE n.k=2 } AS hit' || source || ' ORDER BY z') AS t(z int,hit boolean)) = ARRAY[false,false,true];
    ASSERT NOT (SELECT hit FROM gql.request('SELECT EXISTS { SELECT 1 AS p FROM gr MATCH (n) } AS hit
        FROM { SELECT n FROM gr OPTIONAL MATCH (n:Dummy) }') AS t(hit boolean));
    ASSERT ARRAY(SELECT hit FROM gql.request('SELECT CAST(e.x AS INT) AS z, EXISTS {
        SELECT 1 AS v FROM gr MATCH ()-[e]->(:T) } AS hit FROM { SELECT e FROM gr MATCH ()-[e]->() }
        ORDER BY z') AS t(z int,hit boolean)) = ARRAY[true,false];
    BEGIN
        PERFORM FROM gql.request('SELECT EXISTS { SELECT 1 AS v FROM gr MATCH (e) } AS hit
            FROM { SELECT e FROM gr MATCH ()-[e]->() }') AS t(hit boolean);
        RAISE EXCEPTION 'a projected edge matched a node';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ASSERT ARRAY(SELECT hit FROM gql.request(
        'SELECT CAST(n.i AS INT) AS z, EXISTS { SELECT p FROM { SELECT m AS p FROM gr MATCH
         (n)-[:R]->(m) } WHERE p.k=2 } AS hit' || source || ' ORDER BY z') AS t(z int,hit boolean))
        = ARRAY[true,false,false];
    FOR suffix IN VALUES (q), (source)
    LOOP
        ASSERT ARRAY(SELECT hit FROM gql.request('SELECT CAST(n.i AS INT) AS z, EXISTS {
            SELECT DISTINCT COUNT(*) AS c FROM gr MATCH (m) GROUP BY m HAVING m.i=n.i
            AND EXISTS { SELECT m FROM gr MATCH (m:S) } } AS hit' || suffix || ' ORDER BY z')
            AS t(z int,hit boolean)) = ARRAY[false,true,false];
        ASSERT ARRAY(SELECT k FROM gql.request('SELECT DISTINCT EXISTS { SELECT n FROM gr MATCH (n:S) }
            AS k, COUNT(*) AS c' || suffix || ' GROUP BY n HAVING n.i<4 ORDER BY k')
            AS t(k boolean,c bigint)) = ARRAY[false,true];
        ASSERT ARRAY(SELECT c FROM gql.request('SELECT DISTINCT COUNT(*) AS c' || suffix ||
            ' GROUP BY n HAVING EXISTS { SELECT n FROM gr MATCH (n:S) }')
            AS t(c bigint)) = ARRAY[1]::bigint[];
    END LOOP;
    FOR suffix IN VALUES (q), (source)
    LOOP
        ASSERT ARRAY(SELECT hit FROM gql.request('SELECT CAST(n.i AS INT) AS z, EXISTS {
            SELECT n.i AS val, COUNT(*) AS c FROM gr MATCH (n) HAVING n.i=2
            } AS hit' || suffix || ' ORDER BY z') AS t(z int,hit boolean)) = ARRAY[false,true,false];
    END LOOP;
    ASSERT ARRAY(SELECT hit FROM gql.request('SELECT CAST(n.i AS INT) AS z, EXISTS {
        SELECT n.i AS val, COUNT(*) AS c FROM gr MATCH (n)-[:R]->(m) GROUP BY m HAVING n.i=2
        } AS hit' || source || ' ORDER BY z') AS t(z int,hit boolean)) = ARRAY[false,true,false];
    ASSERT ARRAY(SELECT hit FROM gql.request('SELECT i AS z, EXISTS {
        SELECT DISTINCT i,COUNT(*) AS c FROM gr MATCH (m) GROUP BY m HAVING i=2 } AS hit
        FROM { SELECT CAST(n.i AS INT) AS i FROM gr MATCH (n) } ORDER BY z') AS t(z int,hit boolean))
        = ARRAY[false,true,false];
    ASSERT (SELECT k FROM gql.request('SELECT DISTINCT EXISTS {
        SELECT 1 AS v FROM { SELECT 7 AS n } WHERE n=7 } AS k,COUNT(*) AS c' || q)
        AS t(k boolean,c bigint));
    BEGIN
        PERFORM FROM gql.request('SELECT DISTINCT EXISTS { SELECT m FROM gr MATCH (m)
            WHERE m.i=n.i } AS k,COUNT(*) AS c' || q) AS t(k boolean,c bigint);
        RAISE EXCEPTION 'discarded input captured in a nested SELECT';
    EXCEPTION WHEN grouping_error THEN NULL;
    END;

    -- SR 14–16, 21–22 and 27b. The condition and grouping keys must
    -- survive until the first DISTINCT. Only public items survive the last.
    FOR suffix IN VALUES (' HAVING n.i=1'), (' HAVING n.i=2'), (' HAVING n.i=3')
    LOOP
        ASSERT ARRAY(SELECT c FROM gql.request('SELECT DISTINCT COUNT(*) AS c' || q || suffix)
            AS t(c bigint)) = ARRAY[1]::bigint[];
    END LOOP;
    ASSERT ARRAY(SELECT k FROM gql.request('SELECT DISTINCT CAST(n.k AS INT) AS k, COUNT(*) AS c' ||
        q || ' GROUP BY n ORDER BY k') AS t(k int,c bigint)) = ARRAY[1,2];
    ASSERT NOT EXISTS (SELECT FROM gql.request('SELECT DISTINCT COUNT(*) AS c' || q ||
        ' GROUP BY n HAVING EXISTS { SELECT m FROM gr MATCH (n)-[:R]->(m) } OFFSET 1') AS t(c bigint));
    ASSERT ARRAY(SELECT v FROM gql.request('SELECT DISTINCT COUNT(r.x) AS v
        FROM gr MATCH (a:S)-[r:R]->{1,2}(b) HAVING COUNT(r.x)>1 ORDER BY v')
        AS t(v bigint)) = ARRAY[2]::bigint[];
    ASSERT (SELECT c=1 FROM gql.request('SELECT DISTINCT COUNT(*) AS c
        FROM gr OPTIONAL MATCH (n:Missing) GROUP BY n HAVING n IS NULL') AS t(c bigint));
    ASSERT (SELECT c=1 FROM gql.request('SELECT DISTINCT COUNT(*) AS c' || q ||
        ' GROUP BY n HAVING n IS NOT NULL') AS t(c bigint));

    -- SR 27b. Restore correlated input bindings for the last projection.
    -- A rejected group must not execute the correlated subquery.
    FOR suffix IN VALUES (q), (' FROM { SELECT n' || q || ' }')
    LOOP
        source := 'EXISTS { SELECT 1/0 AS p FROM gr MATCH (n:S) } AS k, COUNT(*) AS c' ||
            suffix || ' GROUP BY n HAVING ';
        ASSERT NOT EXISTS (SELECT FROM gql.request('SELECT ' || source || 'FALSE') AS t(k boolean,c bigint));
        ASSERT NOT EXISTS (SELECT FROM gql.request('SELECT DISTINCT ' || source || 'FALSE')
            AS t(k boolean,c bigint));
        ASSERT ARRAY(SELECT k FROM gql.request('SELECT DISTINCT ' || source || 'n.i=1 ORDER BY k')
            AS t(k boolean,c bigint)) = ARRAY[false];
        BEGIN
            PERFORM FROM gql.request('SELECT DISTINCT ' || source || 'n.i=2') AS t(k boolean,c bigint);
            RAISE EXCEPTION 'accepted group skipped the correlated subquery';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        ASSERT ARRAY(SELECT k FROM gql.request('SELECT DISTINCT CASE WHEN EXISTS {
            SELECT 1 AS p FROM gr MATCH (n:S) } THEN CAST(n.i AS INT) ELSE 9 END AS k, COUNT(*) AS c' ||
            suffix || ' GROUP BY n HAVING TRUE ORDER BY k') AS t(k jsonb,c bigint))
            = ARRAY['2'::jsonb,'9'::jsonb];
        ASSERT NOT EXISTS (SELECT FROM gql.request('SELECT DISTINCT EXISTS { SELECT 1/0 AS p } AS k,
            COUNT(*) AS c' || suffix || ' HAVING FALSE') AS t(k boolean,c bigint));
    END LOOP;

    -- HAVING itself is one first-stage item. Its EXISTS is evaluated
    -- only in the chosen CASE branch, including for grouped source columns.
    FOR suffix IN VALUES (q), (' FROM { SELECT n' || q || ' }')
    LOOP
        source := 'SELECT DISTINCT COUNT(*) AS v' || suffix || ' GROUP BY n HAVING CASE n.i WHEN ';
        ASSERT ARRAY(SELECT v FROM gql.request(source || '1 THEN EXISTS {
            SELECT 1/0 AS p FROM gr MATCH (n:S) } ELSE TRUE END') AS t(v bigint)) = ARRAY[1]::bigint[];
        BEGIN
            PERFORM FROM gql.request(source || '2 THEN EXISTS {
                SELECT 1/0 AS p FROM gr MATCH (n:S) } ELSE TRUE END') AS t(v bigint);
            RAISE EXCEPTION 'selected HAVING branch was skipped';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    ASSERT ARRAY(SELECT v FROM gql.request('SELECT COUNT(*) AS v' || q ||
        ' GROUP BY n HAVING CASE WHEN COUNT(*)>2 THEN EXISTS {
            SELECT 1/0 AS p FROM gr MATCH (n:S) } ELSE TRUE END') AS t(v bigint)) = ARRAY[1,1,1]::bigint[];

    PERFORM gql.request('USE gr INSERT (:U {i:4,k:''text''})');
    COMMIT;
    FOR source IN VALUES ('SELECT DISTINCT n.k AS k' || q || ' LIMIT 0'),
        ('SELECT n.k AS k' || q || ' ORDER BY k LIMIT 0')
    LOOP
        BEGIN
            PERFORM * FROM gql.request(source) AS t(k property_scalar);
            RAISE EXCEPTION 'page suppressed an incomparable domain %', source;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    FOR source IN VALUES ('SELECT DISTINCT n.i AS i,n.k AS k' || q),
        ('SELECT DISTINCT n.i AS i,n.k AS k' || q || ' ORDER BY i,k LIMIT 0'),
        ('SELECT n.i AS i,n.k AS k' || q || ' ORDER BY i,k LIMIT 1')
    LOOP
        BEGIN
            PERFORM * FROM gql.request(source) AS t(i property_scalar,k property_scalar);
            RAISE EXCEPTION 'incomparable later key accepted %', source;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;

    -- The first DISTINCT must validate the whole domain, including
    -- hidden keys and groups that HAVING will eventually reject.
    FOR source IN VALUES ('SELECT DISTINCT COUNT(*) AS v FROM { SELECT n.i AS i,n.k AS k' ||
        q || ' } GROUP BY i,k HAVING FALSE'),
        ('SELECT DISTINCT MIN(n.k) AS v' || q || ' HAVING n.i=2'),
        ('SELECT DISTINCT MAX(n.k) AS v' || q || ' GROUP BY n HAVING FALSE'),
        ('SELECT DISTINCT MIN(k) AS v FROM { SELECT n.k AS k' || q || ' } HAVING FALSE')
    LOOP
        BEGIN
            IF source LIKE '%COUNT(*)%' THEN
                PERFORM FROM gql.request(source) AS t(v bigint);
            ELSE
                PERFORM FROM gql.request(source) AS t(v property_scalar);
            END IF;
            RAISE EXCEPTION 'incomparable first DISTINCT keys accepted %', source;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM gql.request('SELECT MIN(n.k) AS v' || q ||
        ' HAVING FALSE') AS t(v property_scalar));
    FOR suffix IN VALUES (q), (' FROM { SELECT n' || q || ' }')
    LOOP
        ASSERT ARRAY(SELECT v FROM gql.request('SELECT DISTINCT CAST(n.k AS INT) AS v, COUNT(*) AS c' ||
            suffix || ' GROUP BY n HAVING n.i<4 ORDER BY v') AS t(v int,c bigint)) = ARRAY[1,2];
    END LOOP;

    PERFORM gql.request('DROP GRAPH gr');
END $$;

-- A projected element keeps its kind and graph after each SELECT boundary.
-- Check both property representations against the same direct MATCH.
DO $$
DECLARE
    g text;
    clause text;
    ncol text;
    ecol text;
    item record;
    statement text;
    hit boolean;
BEGIN
    PERFORM gql.request('CREATE GRAPH sel_map ANY');
    PERFORM gql.execute_ddl('CREATE GRAPH sel_json ANY');
    FOREACH g IN ARRAY ARRAY['sel_map', 'sel_json'] LOOP
        PERFORM gql.request('USE ' || g || ' INSERT (:S {i:1})-[:E]->(:T)');
        clause := g || ' MATCH (n:S)-[e:E]->(m)';
        ncol := 'n';
        ecol := 'e';
        FOR depth IN 0..2 LOOP
            FOR item IN SELECT * FROM (VALUES
                (ncol || ' IS NOT NULL', true),
                (ncol || ' IS TYPED NODE', true),
                (ncol || ' IS TYPED EDGE', false),
                (ncol || ' IS TYPED (:S {i INT})', true),
                (ncol || ' IS TYPED (:T {i INT})', false),
                (ecol || ' IS NOT NULL', true),
                (ecol || ' IS TYPED EDGE', true),
                (ecol || ' IS TYPED NODE', false),
                (ecol || ' IS TYPED (:S {i INT})-[:E]->(:T)', true),
                (ecol || ' IS TYPED (:T)-[:E]->(:S {i INT})', false)
            ) AS tests(expr, expected) LOOP
                statement := 'SELECT ' || item.expr || ' AS v FROM ' || clause;
                SELECT v INTO STRICT hit FROM gql.request(statement) AS t(v boolean);
                ASSERT hit IS NOT DISTINCT FROM item.expected, statement;
            END LOOP;
            clause := '{ SELECT ' || ncol || ' AS a, ' || ecol || ' AS b FROM ' || clause || ' }';
            ncol := 'a';
            ecol := 'b';
        END LOOP;
        -- The local edge alias shadows the outer node. A distinct outer
        -- alias remains available to a correlated SELECT predicate.
        ASSERT (SELECT v FROM gql.request(
            'SELECT EXISTS { SELECT 1 AS p FROM { SELECT e AS n FROM ' || g ||
            ' MATCH ()-[e]->() } WHERE n IS TYPED (:S {i INT})-[:E]->(:T) } AS v FROM ' ||
            g || ' MATCH (n:S)') AS t(v boolean));
        ASSERT (SELECT v FROM gql.request(
            'SELECT EXISTS { SELECT 1 AS p FROM ' || g || ' MATCH (z)
             WHERE a IS TYPED (:S {i INT}) } AS v FROM { SELECT n AS a FROM ' ||
            g || ' MATCH (n:S) }') AS t(v boolean));
        PERFORM gql.request('DROP GRAPH ' || g);
    END LOOP;
END;
$$;
DROP EXTENSION pg_gql;
SELECT 'SELECT DISTINCT sort scope and typed projections checked';
