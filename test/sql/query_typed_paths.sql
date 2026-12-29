-- SPDX-License-Identifier: MIT
\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;
SET TIME ZONE 'UTC';

DO $$
BEGIN
    PERFORM gql.request('CREATE GRAPH gr ANY');
    PERFORM gql.request('USE gr INSERT (:S {i:1})-[:R {x:1,f:1e0}]->(:M {i:2})-[:R {x:2,f:2e0}]->(:T {i:3})');
    PERFORM gql.request('USE gr MATCH (a:S),(b:T) INSERT (a)-[:R {x:9,f:9e0}]->(b)');
END $$;

-- §§16.3, 22.3–4. Inline tests constrain candidates. A post-selection
-- WHERE cannot promote a longer walk after rejecting the shortest.
DO $$
DECLARE
    q text;
    hit boolean;
BEGIN
    FOREACH q IN ARRAY ARRAY['ALL SHORTEST', 'ANY SHORTEST', 'SHORTEST 1 GROUPS'] LOOP
        SELECT v='[9]'::jsonb INTO STRICT hit FROM gql.request('USE gr MATCH ' || q ||
            ' (a:S)-[e:R]->{1,2}(b:T) RETURN COLLECT_LIST(e.x) AS v') AS t(v jsonb);
        ASSERT hit, q;
        ASSERT NOT EXISTS (SELECT FROM gql.request('USE gr MATCH ' || q ||
            ' (a:S)-[e:R]->{1,2}(b:T) WHERE COUNT(e.x)=2 RETURN COLLECT_LIST(e.x) AS v') AS t(v jsonb));
        SELECT v='[1,2]'::jsonb INTO STRICT hit FROM gql.request('USE gr MATCH ' || q ||
            ' (a:S)-[e:R WHERE e.x<9]->{1,2}(b:T) RETURN COLLECT_LIST(e.x) AS v') AS t(v jsonb);
        ASSERT hit, q;
    END LOOP;
    ASSERT (SELECT count(*)=2 AND array_agg(v ORDER BY v)=ARRAY['[9]'::jsonb,'[1,2]'::jsonb]
        FROM gql.request('USE gr MATCH SHORTEST 2 GROUPS (a:S)-[e:R]->{1,2}(b:T)
            RETURN COLLECT_LIST(e.x) AS v') AS t(v jsonb));
    ASSERT (SELECT v='[9]'::jsonb AND w='[]'::jsonb FROM gql.request('USE gr MATCH ALL SHORTEST
        (a:S)-[e:R]->{1,2}(m)-[f:R]->{0,1}(b:T) WHERE m.i=3
        RETURN COLLECT_LIST(e.x) AS v,COLLECT_LIST(f.x) AS w') AS t(v jsonb,w jsonb));
    ASSERT (SELECT v AND w='[2]'::jsonb FROM gql.request('USE gr MATCH WALK
        (a:S)-[e:R]->{1,2}(m:M)-[f:R]->{1,2}(b:T) WHERE b.i>m.i
        RETURN COLLECT_LIST(CASE WHEN e.x=1 THEN e.f ELSE 1 END) IS TYPED LIST<FLOAT> AS v,
               COLLECT_LIST(f.x) AS w') AS t(v boolean,w jsonb));
    ASSERT (SELECT v AND w='[1,2]'::jsonb FROM gql.request('USE gr MATCH WALK
        (a:S)-[e:R]->{2}(b:T) WHERE b.i>0 RETURN a.i=1 AS v,COLLECT_LIST(e.x) AS w') AS t(v boolean,w jsonb));
    ASSERT (SELECT n=3 AND av=1.5 AND f=3 FROM gql.request('USE gr MATCH WALK
        (a:S)-[e:R]->{2}(b:T) WHERE SUM(CAST(e.x AS INT))>2
        RETURN SUM(CAST(e.x AS INT)) AS n, AVG(CAST(e.x AS DECIMAL)) AS av, SUM(CAST(e.f AS FLOAT)) AS f')
        AS t(n bigint,av numeric,f float8));
    ASSERT (SELECT NOT v FROM gql.request('USE gr MATCH WALK (b:T)<-[e:R]-{2}(a:S)
        RETURN COLLECT_LIST(e.f) IS TYPED LIST<INT> AS v') AS t(v boolean));
    ASSERT (SELECT v=2 FROM gql.request('USE gr MATCH WALK (a:S)-[e:R]->{2}(b)
        WHERE b.i IS TYPED INT AND b.i+1>2 RETURN COUNT(e.x) AS v') AS t(v bigint));
    UPDATE gr.edges SET directed=false WHERE gql._property_frame_to_jsonb(gql.get_property_scalar(properties,'x'))='2'::jsonb;
    ASSERT NOT EXISTS (SELECT FROM gql.request('USE gr MATCH WALK (a:S)-[e:R]->{1}(m:M)-[f:R]->{1}(b:T)
        RETURN COLLECT_LIST(f.x) AS v') AS t(v jsonb));
    UPDATE gr.edges SET directed=true;
END $$;

-- §22.10. Retrying a destination must restart from the original leaves.
-- Numeric conversions must not erase DATE, zoned values or reference identity.
DO $$
DECLARE
    q text;
    hit boolean;
    args gql.parameter[];
BEGIN
    FOREACH q IN ARRAY ARRAY[
        $q$LET a TYPED LIST<RECORD {d DATE,x INT8}>|LIST<RECORD {d DATE,x FLOAT}> =
            [{d:DATE '2022-01-01',x:1},{d:DATE '2022-01-02',x:1.25}]
            RETURN a IS TYPED LIST<RECORD {d DATE,x FLOAT}>$q$,
        $q$LET a TYPED LIST<RECORD {d DATE,x INT8}|RECORD {d DATE,x FLOAT}> =
            [{d:DATE '2022-01-01',x:1},{d:DATE '2022-01-02',x:1.25}]
            RETURN a IS NOT TYPED LIST<RECORD {d DATE,x FLOAT}>$q$,
        $q$LET a TYPED LIST<RECORD {d LOCAL TIME,x INT8}>|LIST<RECORD {d ZONED TIME,x FLOAT}> =
            [{d:LOCAL TIME '12:00:00',x:1.25}] RETURN a IS TYPED LIST<RECORD {d ZONED TIME,x FLOAT}>$q$,
        $q$LET a TYPED LIST<ZONED DATETIME> = [LOCAL DATETIME '2022-01-01T02:00:00']
            RETURN a IS TYPED LIST<ZONED DATETIME>$q$,
        $q$LET a TYPED LIST<RECORD {a INT}|RECORD {b FLOAT}> = [{a:1},{b:1}]
            RETURN a IS TYPED LIST<RECORD {a INT}|RECORD {b FLOAT}>$q$,
        $q$LET a TYPED LIST<DATE|FLOAT> = [CASE WHEN FALSE THEN DATE '2022-01-01' ELSE 1 END]
            RETURN a IS TYPED LIST<FLOAT>$q$,
        $q$LET a TYPED LIST<DATE|STRING> = [CASE WHEN TRUE THEN DATE '2022-01-01' ELSE '2022-01-01' END]
            RETURN a IS TYPED LIST<DATE>$q$,
        $q$LET a TYPED LIST<DATE|STRING> = [CASE WHEN FALSE THEN DATE '2022-01-01' ELSE '2022-01-01' END]
            RETURN a IS NOT TYPED LIST<DATE>$q$,
        $q$LET a TYPED LIST<LIST<INT8>|LIST<FLOAT>> = [[1.25,2],[3]]
            RETURN a IS TYPED LIST<LIST<FLOAT>|LIST<INT>>$q$,
        $q$LET a TYPED RECORD {x LIST<INT>[1]} = {x:[1,NULL]} RETURN a IS TYPED RECORD {x LIST<INT>[1]}$q$,
        $q$USE gr MATCH (n:S) LET a TYPED RECORD {v LIST<NODE LABEL S {i INT}|DATE>} =
            {v:[CASE WHEN n.i=1 THEN n ELSE DATE '2022-01-01' END]}
            RETURN a IS TYPED RECORD {v LIST<NODE LABEL S {i INT}>}$q$,
        $q$USE gr MATCH (n:S) LET a TYPED LIST<NODE LABEL S {i INT}|DATE> =
            [CASE WHEN n.i=2 THEN n ELSE DATE '2022-01-01' END] RETURN a IS TYPED LIST<DATE>$q$,
        $q$USE gr MATCH (n:S)-[e:R]->(m:M) LET a TYPED LIST<NODE LABEL S {i INT}|EDGE> =
            [CASE WHEN n.i=1 THEN e ELSE n END] RETURN a IS TYPED LIST<EDGE>$q$,
        $q$USE gr MATCH (n:S) LET a TYPED LIST<NODE LABEL S {i INT}|DATE|FLOAT> = [n,DATE '2022-01-01',1]
            RETURN a IS TYPED LIST<NODE LABEL S {i INT}|DATE|FLOAT>$q$,
        $q$USE gr MATCH (n:S),(m:M)
            LET a TYPED LIST<NODE LABEL S {i INT}|NODE LABEL M {i INT}> = [CASE WHEN n.i=2 THEN n ELSE m END]
            RETURN a IS TYPED LIST<NODE LABEL M {i INT}>$q$,
        $q$USE gr MATCH (n:S) LET a TYPED RECORD {n NODE LABEL Wrong,x INT}|RECORD {n NODE LABEL S {i INT},x FLOAT}
            = {n:n,x:1} RETURN a IS TYPED RECORD {n NODE,x FLOAT}$q$,
        $q$USE gr MATCH (n:S)-[e:R]->(:M)
            LET a TYPED RECORD {n LIST<(:S {i INT})-[:R {x INT,f FLOAT}]->(:M {i INT})>,v LIST<DATE>}
            = {v:[DATE '2022-01-01'],n:[e]} RETURN a IS TYPED RECORD {n LIST<EDGE>,v LIST<DATE>}$q$
    ] LOOP
        SELECT v INTO STRICT hit FROM gql.request(q || ' AS v') AS t(v boolean);
        ASSERT hit, q;
    END LOOP;
    ASSERT (SELECT v='{"x":[1]}'::jsonb FROM gql.request('LET a TYPED RECORD {x LIST<INT>[1]} =
        {x:[1,NULL]} RETURN a AS v') AS t(v jsonb));
    ASSERT (SELECT v='["14:00:00"]'::jsonb FROM gql.request($q$LET a TYPED LIST<LOCAL TIME> =
        [ZONED TIME '11:00:00+03:00'] RETURN a AS v$q$) AS t(v jsonb));
    ASSERT (SELECT v='["2023-05-06T15:30:00"]'::jsonb FROM gql.request($q$LET a TYPED LIST<LOCAL DATETIME> =
        [ZONED DATETIME '2023-05-06T12:00:00+03:30'] RETURN a AS v$q$) AS t(v jsonb));
    ASSERT (SELECT v='["2023-05-06T15:30:00"]'::jsonb FROM gql.request($q$LET a TYPED LIST<LOCAL DATETIME|INT> =
        [CASE WHEN TRUE THEN ZONED DATETIME '2023-05-06T12:00:00+03:30' ELSE 1 END] RETURN a AS v$q$) AS t(v jsonb));
    BEGIN
        PERFORM FROM gql.request($q$LET a TYPED LIST<DATE|INT8> =
            [CASE WHEN FALSE THEN DATE '2022-01-01' ELSE 128 END] RETURN a AS v$q$) AS t(v jsonb);
        RAISE EXCEPTION 'incompatible DATE masked integer overflow';
    EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
    END;
    ROLLBACK;
    BEGIN
        PERFORM gql._assign_tree(ARRAY[gql.pack_property_scalar(1)], ARRAY[2,0,0,4,0,-1,0,4,0]);
        RAISE EXCEPTION 'invalid skipped branch accepted';
    EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.request($q$USE gr MATCH (n:S) LET a TYPED LIST<NODE LABEL M {i INT}|DATE> =
            [CASE WHEN n.i=1 THEN n ELSE DATE '2022-01-01' END] RETURN a IS TYPED LIST<DATE> AS v$q$) AS t(v boolean);
        RAISE EXCEPTION 'other partition masked reference mismatch';
    EXCEPTION WHEN SQLSTATE '22G0W' THEN NULL;
    END;
    ROLLBACK;
    SELECT ARRAY[ROW('n',gql.pack_node_reference('gr',id))::gql.parameter] INTO STRICT args FROM gr.nodes WHERE 'S'=ANY(labels);
    ASSERT (SELECT v FROM gql.request('LET a TYPED LIST<NODE LABEL S {i INT}> = [$n]
        RETURN a IS TYPED LIST<NODE LABEL S {i INT}> AS v', args) AS t(v boolean));
    UPDATE gr.nodes SET labels=ARRAY['Other'] WHERE 'S'=ANY(labels);
    BEGIN
        PERFORM FROM gql.request('LET a TYPED LIST<NODE LABEL S {i INT}> = [$n]
            RETURN a IS TYPED LIST<NODE> AS v', args) AS t(v boolean);
        RAISE EXCEPTION 'stale constraint';
    EXCEPTION WHEN SQLSTATE '22G0W' THEN NULL;
    END;
    UPDATE gr.nodes SET labels=ARRAY['S'] WHERE 'Other'=ANY(labels);
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request('USE gr MATCH (n:S) LET a TYPED LIST<NODE LABEL Wrong> = [n]
            RETURN a IS TYPED LIST<NODE> AS v') AS t(v boolean);
        RAISE EXCEPTION 'invalid constrained reference';
    EXCEPTION WHEN SQLSTATE '22G0W' THEN NULL;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request('LET a TYPED RECORD {x LIST<INT>[1]} = {x:[1,2]} RETURN a AS v') AS t(v jsonb);
        RAISE EXCEPTION 'non-null suffix dropped';
    EXCEPTION WHEN SQLSTATE '2202F' THEN NULL;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request($q$LET a TYPED LIST<DATE NOT NULL> =
            [DATE '2022-01-01',NULL] RETURN a AS v$q$) AS t(v jsonb);
        RAISE EXCEPTION 'null date accepted';
    EXCEPTION WHEN SQLSTATE '22004' THEN NULL;
    END;
    ROLLBACK;
END $$;

-- §§13.2–5. Keep all matches for assignment conflicts and collapse
-- identical removal targets. An assignment must see the original record.
DO $$
BEGIN
    ASSERT (SELECT v FROM gql.request('USE gr MATCH WALK (a:S)-[e:R]->{1,2}(m:M)-[f:R]->{1,2}(b:T)
        WHERE m.i=2 SET a.i=b.i,b.i=a.i,m.k=COUNT(f.x) RETURN a.i=3 AND b.i=1 AND m.k=1 AS v') AS t(v boolean));
    ASSERT (SELECT v FROM gql.request('USE gr MATCH ALL SHORTEST (a:S)-[e:R]->+(b:T)
        SET b.k=COUNT(e.x) RETURN b.k=1 AS v') AS t(v boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request('USE gr MATCH ALL SHORTEST (a:S)-[e:R]->{1,2}(b:T)
        WHERE COUNT(e.x)=2 SET b.i=89 RETURN b.i AS v') AS t(v gql.property_scalar));
    ASSERT (SELECT v FROM gql.request('USE gr MATCH WALK (a:S)-[e:R]->{2}(b:T)
        SET a.best=MAX(e.f) RETURN a.best IS TYPED FLOAT AS v') AS t(v boolean));
    -- Preserve the successful assignments through the conflict rollback.
    COMMIT;
    BEGIN
        PERFORM FROM gql.request('USE gr MATCH WALK (a:S)-[e:R]->{1,2}(b:T)
            SET a.i=8,b.i=9 RETURN a.i AS v') AS t(v gql.property_scalar);
        RAISE EXCEPTION 'duplicate path assignments committed';
    EXCEPTION WHEN SQLSTATE '22G0M' THEN NULL;
    END;
    ROLLBACK;
    ASSERT (SELECT v FROM gql.request('USE gr MATCH (a:S),(b:T) RETURN a.i=3 AND b.i=1 AS v') AS t(v boolean));
    ASSERT (SELECT v FROM gql.request('USE gr MATCH WALK (a:S)-[e:R]->{1,2}(b:T)
        ORDER BY b.i LIMIT 1 SET b.i=4 RETURN b.i=4 AS v') AS t(v boolean));
    PERFORM gql.request('USE gr MATCH ALL SHORTEST (a:S)-[e:R]->{1,2}(b:T)
        INSERT (b)-[:Q {x:a.i}]->(:X)');
    ASSERT (SELECT v FROM gql.request('USE gr MATCH (:T)-[q:Q]->(:X) RETURN q.x=3 AS v') AS t(v boolean));
    ASSERT (SELECT v FROM gql.request('USE gr MATCH WALK (a:S)-[e:R]->{2}(b:T)-[q:Q]->(:X)
        SET q.x=COUNT(e.x) RETURN q.x=2 AS v') AS t(v boolean));
    ASSERT (SELECT v FROM gql.request('USE gr MATCH WALK (a:S)-[e:R]->{2}(b:T)-[q:Q]->(:X)
        REMOVE q.x RETURN q.x IS NULL AS v') AS t(v boolean));
    PERFORM gql.request('USE gr MATCH WALK (a:S)-[e:R]->{2}(b:T)-[q:Q]->(:X) DELETE q');
    ASSERT (SELECT count(*)=3 FROM gr.edges);
    ASSERT (SELECT count(*)=2 AND bool_and(v) FROM gql.request('USE gr MATCH WALK
        (a:S)-[e:R]->{1,2}(b:T) REMOVE b.i,b.missing RETURN b.i IS NULL AS v') AS t(v boolean));
    ASSERT (SELECT NOT gql._property_map_has_key(properties,'i') AND gql._property_map_has_key(properties,'k')
        FROM gr.nodes WHERE 'T'=ANY(labels));
    PERFORM gql.request('USE gr MATCH WALK (a:S)-[e:R]->{1,2}(b:T) DETACH DELETE b');
    ASSERT (SELECT count(*)=3 FROM gr.nodes);
    ASSERT (SELECT count(*)=1 FROM gr.edges);
    PERFORM gql.request('DROP GRAPH gr');
END $$;
DROP EXTENSION pg_gql;
SELECT 'typed paths and nested assignments checked';
