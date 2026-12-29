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
    PERFORM gql.request('CREATE GRAPH gr ANY');
    PERFORM gql.request('USE gr INSERT (:S {i:1})-[:R {x:1}]->(:M {i:2})-[:R {x:2}]->(:T {i:3})');
    PERFORM gql.request('USE gr MATCH (a:S),(b:T) INSERT (a)-[:R {x:9}]->(b)');
    PERFORM gql.request('USE gr INSERT (:K {i:2}), (:K {i:9})');

    -- A captured slice starts at M. A zero-edge path still has a start node.
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[1]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[:R]->(m:M) (leg = ()-[e:R]->{0,1}(b)) WHERE EXISTS { MATCH leg = (x:M) } RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[2]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[:R]->(m:M) (leg = ()-[e:R]->{0,1}(b)) WHERE EXISTS { MATCH leg = (x:M)-[f:R]->(y:T) } RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[2]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[:R]->(m:M) (leg = ()-[e:R]->{0,1}(b)) WHERE EXISTS { MATCH q = (x:M)-[f:R]->(y:T) WHERE leg=q } RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[true]
      FROM gql.request(
        'USE gr MATCH (leg = (a:S)-[:R]->(m)) WHERE EXISTS { MATCH leg = (x:S)-[f:R WHERE f.x<9]->{1,2}(y) } RETURN m.i=2 AS v')
        AS t(v boolean));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[true]
      FROM gql.request(
        'USE gr MATCH (leg = (a:S)-[:R]->(m)) WHERE EXISTS { MATCH leg = (x:S)-[f:R WHERE f.x<9]->(y) } RETURN m.i=2 AS v')
        AS t(v boolean));
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[0]
      FROM gql.request(
        'USE gr MATCH (leg = (a:S)-[e:R]->{0,2}(b)) WHERE EXISTS { MATCH leg = (x:S) } RETURN PATH_LENGTH(leg) AS d')
        AS t(d int));

    -- Carry identity across anonymous paths, nested EXISTS and optional SELECT.
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (leg = (a:S)-[e:R]->{1,2}(b)) WHERE EXISTS { MATCH (k:K) WHERE PATH_LENGTH(leg)=k.i } RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1]'::jsonb, '[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (leg = (a:S)-[e:R]->{1,2}(b)) WHERE EXISTS { MATCH leg = (s:S)-[f:R WHERE f.x<9]->{1,2}() } RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1]'::jsonb, '[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (leg = (a:S)-[e:R]->{1,2}(b)) WHERE EXISTS { MATCH q = (s:S)-[f:R WHERE f.x<9]->{1,2}() WHERE q=leg } RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[true]
      FROM gql.request(
        'USE gr MATCH (a:S)-[:R]->(m:M) (leg = ()-[e:R]->{1,2}(b)) RETURN EXISTS { MATCH leg = (x:M)-[f:R]->{1,2}() } AS v')
        AS t(v boolean));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[false,false,true]
      FROM gql.request(
        'USE gr MATCH (leg = (a:S)-[e:R]->{1,2}(b)) RETURN EXISTS { MATCH (k:K) WHERE PATH_LENGTH(leg)=k.i } AS v')
        AS t(v boolean));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (leg = (a:S)-[e:R]->{1,2}(b)) WHERE EXISTS { SELECT PATH_LENGTH(leg) AS d FROM CURRENT_GRAPH OPTIONAL MATCH leg = ()-[f:Z]->{1,2}() WHERE PATH_LENGTH(leg)=2 } RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[true,true]
      FROM gql.request(
        'USE gr MATCH (k:K) RETURN EXISTS {MATCH (leg = (a:S)-[e:R]->{1,2}(b)) WHERE EXISTS {MATCH leg = ()-[:R]->{2}()} } AS v')
        AS t(v boolean));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[false,false,true]
      FROM gql.request(
        'USE gr MATCH (leg = (a:S)-[e:R]->{1,2}(b)) RETURN EXISTS {MATCH (x:S) WHERE EXISTS {MATCH leg = ()-[:R]->{2}()} } AS v')
        AS t(v boolean));

    -- A nested reference does not make a local subpath a new output binding.
    BEGIN
        PERFORM * FROM gql.request(
            'USE gr MATCH (leg = (a:S)-[e:R]->{1,2}(b)) MATCH leg = ()-[f:R WHERE f.x<9]->{1,2}() RETURN COLLECT_LIST(e.x) AS v')
            AS t(v jsonb);
        RAISE EXCEPTION 'expected SQLSTATE 42712';
    EXCEPTION WHEN SQLSTATE '42712' THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.request(
            'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN EXISTS { MATCH (p = ()-[f:R]->{1,2}()) } AS v')
            AS t(v boolean);
        RAISE EXCEPTION 'expected SQLSTATE 42712';
    EXCEPTION WHEN SQLSTATE '42712' THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.request(
            'USE gr MATCH (leg = (a:S)-[e:R]->{1,2}(b)) WHERE EXISTS { MATCH (x:S) WHERE PATH_LENGTH(leg)=2 } ORDER BY PATH_LENGTH(leg) LIMIT 1 MATCH (b:T) RETURN COLLECT_LIST(e.x) AS v')
            AS t(v jsonb);
        RAISE EXCEPTION 'expected SQLSTATE 42703';
    EXCEPTION WHEN SQLSTATE '42703' THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.request(
            'USE gr MATCH (a:S)-[e:R]->{1,2}(b) MATCH (a = (x:S)-[:R]->{1,2}(t:T)) RETURN PATH_LENGTH(a) AS d')
            AS t(d int);
        RAISE EXCEPTION 'expected SQLSTATE 42712';
    EXCEPTION WHEN SQLSTATE '42712' THEN NULL;
    END;

    -- Filter before ranking per input row. Only k.i=9 permits the direct S to T edge.
    ASSERT (SELECT count(*) = 2 AND bool_and(d IS NOT DISTINCT FROM CASE WHEN a THEN 2 ELSE 1 END) AND count(DISTINCT a) = 2
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ALL SHORTEST (a:S)-[e:R WHERE e.x<=k.i]->{1,2}(b:T) RETURN k.i=2 AS a,PATH_LENGTH(p) AS d')
        AS t(a boolean,d int));
    ASSERT (SELECT count(DISTINCT a) = 2 AND count(*) = 2 AND bool_and(a IS NOT DISTINCT FROM v)
      FROM gql.request(
        'USE gr MATCH (k:K) RETURN k.i=2 AS a, EXISTS { MATCH p = ALL SHORTEST (a:S)-[e:R WHERE e.x<=k.i]->{1,2}(b:T) WHERE PATH_LENGTH(p)=2 } AS v')
        AS t(a boolean,v boolean));
    ASSERT (SELECT count(*) = 2 AND bool_and(d IS NOT DISTINCT FROM CASE WHEN a THEN 2 ELSE 1 END) AND count(DISTINCT a) = 2
      FROM gql.request(
        'USE gr MATCH (k:K) OPTIONAL MATCH p = ALL SHORTEST (a:S)-[e:R WHERE e.x<=k.i]->{1,2}(b:T) RETURN k.i=2 AS a,PATH_LENGTH(p) AS d')
        AS t(a boolean,d int));
    BEGIN
        PERFORM * FROM gql.request(
            'USE gr MATCH (k:K), p = ALL SHORTEST (a:S)-[e:R WHERE e.x<=k.i]->{1,2}(b:T) RETURN PATH_LENGTH(p) AS d')
            AS t(d int);
        RAISE EXCEPTION 'expected SQLSTATE 42703';
    EXCEPTION WHEN SQLSTATE '42703' THEN NULL;
    END;
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[1]
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ALL SHORTEST (a:S)-[e:R]->{1,2}(b:T WHERE b.i<=k.i) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[1]
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ALL SHORTEST (a:S)-[e:R WHERE e.x<=k.i]->(b:T) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[false,true]
      FROM gql.request(
        'USE gr MATCH (k:K) RETURN EXISTS { MATCH p = ANY SHORTEST (a:S)-[e:R WHERE e.x<=k.i]->(b:T) } AS v')
        AS t(v boolean));
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[1,1,2,2]
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ALL SHORTEST (a:S)-[e:R WHERE e.x<=k.i]->{1,2}(b:T), q = (s:S)-[:R]->{1,2}(t:T) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[1,2]
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ALL SHORTEST (a:S)-[e:R WHERE e.x<=k.i]->+(b:T) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[1,2]
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ANY SHORTEST (a:S)-[e:R WHERE e.x<=k.i]->{1,2}(b:T) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[1,2]
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = SHORTEST 1 GROUPS (a:S)-[e:R WHERE e.x<=k.i]->{1,2}(b:T) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT count(*) = 2 AND bool_and(d IS NOT DISTINCT FROM CASE WHEN a THEN 2 ELSE 1 END) AND count(DISTINCT a) = 2
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ALL SHORTEST (a:S)-[e:R WHERE e.x+1<=k.i+1]->{1,2}(b:T) RETURN k.i=2 AS a,PATH_LENGTH(p) AS d')
        AS t(a boolean,d int));
    ASSERT (SELECT count(*) = 2 AND bool_and(d IS NOT DISTINCT FROM CASE WHEN a THEN 2 ELSE 1 END) AND count(DISTINCT a) = 2
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ALL SHORTEST ((a:S)-[e:R]->{1,2}(b:T) WHERE SUM(CAST(e.x AS INT))<=k.i+1) RETURN k.i=2 AS a,PATH_LENGTH(p) AS d')
        AS t(a boolean,d int));
    ASSERT (SELECT count(*) = 2 AND bool_and(d IS NOT DISTINCT FROM CASE WHEN a THEN 2 ELSE 1 END) AND count(DISTINCT a) = 2
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ALL SHORTEST ((a:S)-[e:R]->{1,2}(b:T) WHERE SUM(CAST(e.x AS INT))+COUNT(e.x)<=k.i+3) RETURN k.i=2 AS a,PATH_LENGTH(p) AS d')
        AS t(a boolean,d int));
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[2,2]
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ALL SHORTEST ((a:S)-[e:R]->{1,2}(b:T) WHERE COUNT(e.x)=2) RETURN k.i=2 AS a,PATH_LENGTH(p) AS d')
        AS t(a boolean,d int));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[false,true]
      FROM gql.request(
        'USE gr MATCH (k:K) RETURN EXISTS { MATCH p = ANY SHORTEST (a:S)-[e:R WHERE e.x+1<=k.i+1]->{1,2}(b:T) WHERE PATH_LENGTH(p)=2 } AS v')
        AS t(v boolean));
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[2]
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ANY SHORTEST (a:S)-[e:R WHERE e.x<=k.i]->{1,2}(b:T) WHERE EXISTS {MATCH p = ()-[:R]->{2}()} RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[1,2]
      FROM gql.request(
        'USE gr MATCH x = (s:S)-[:R]->{1,2}(t:T) MATCH p = ALL SHORTEST ((a:S)-[e:R]->{1,2}(b:T) WHERE PATH_LENGTH(p)=PATH_LENGTH(x)) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[1,2]
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ALL SHORTEST (a:S)-[e:R WHERE e.x<=k.i]->{1,2}(b:T) MATCH q = ALL SHORTEST ((a2:S)-[f:R]->{1,2}(b2:T) WHERE PATH_LENGTH(q)=PATH_LENGTH(p)) RETURN PATH_LENGTH(q) AS d')
        AS t(d int));

    -- A clause WHERE applies after ranking. A missing OPTIONAL group stays NULL.
    ASSERT (SELECT count(*) = 0
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ALL SHORTEST (a:S)-[e:R]->{1,2}(b:T) WHERE PATH_LENGTH(p)=k.i RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[2]
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ALL SHORTEST (a:S)-[e:R WHERE e.x<=k.i]->{1,2}(b:T) WHERE COUNT(e.x)=2 RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT count(*) = 0
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ALL SHORTEST (a:S)-[e:R WHERE e.x<=k.i]->{1,2}(b:T) WHERE k.i=9 AND PATH_LENGTH(p)=2 RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT count(*) = 2 AND count(v) = 1 AND count(d) = 1 AND max(v) = 3 AND max(d) = 2 AND bool_and((v IS NULL) = (d IS NULL))
      FROM gql.request(
        'USE gr MATCH (k:K) OPTIONAL MATCH p = ALL SHORTEST (a:S)-[e:R WHERE e.x<k.i]->{1,2}(b:T) RETURN PATH_LENGTH(p) AS d, COUNT(e.x)+1 AS v')
        AS t(d int,v numeric));

    -- Pages on either side of the dependent selector.
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[2]
      FROM gql.request(
        'USE gr MATCH (k:K) ORDER BY k.i LIMIT 1 MATCH p = ALL SHORTEST (a:S)-[e:R WHERE e.x<=k.i]->{1,2}(b:T) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ALL SHORTEST (a:S)-[e:R WHERE e.x<=k.i]->{1,2}(b:T) ORDER BY PATH_LENGTH(p) DESC LIMIT 1 MATCH (b:T) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[9]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ALL SHORTEST (a:S)-[e:R WHERE e.x<=k.i]->{1,2}(b:T) ORDER BY COUNT(e.x)+1 DESC OFFSET 1 LIMIT 1 MATCH (b:T) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));

    -- Compound horizontal aggregates in predicates, projections and sort keys.
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[2,2,3]::numeric[]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) RETURN COUNT(e.x)+1 AS v')
        AS t(v numeric));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[2,5,10]::numeric[]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) RETURN SUM(CAST(e.x AS INT))+COUNT(e.x) AS v')
        AS t(v numeric));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) WHERE COUNT(e.x)+1=3 RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) ORDER BY COUNT(e.x)+1 DESC LIMIT 1 MATCH (b:T) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) RETURN COLLECT_LIST(e.x) AS v ORDER BY COUNT(e.x)+1 DESC LIMIT 1')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) MATCH (b:T) WHERE COUNT(e.x)+1=3 RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[2,2,3]::numeric[]
      FROM gql.request(
        'USE gr SELECT COUNT(e.x)+1 AS v FROM CURRENT_GRAPH MATCH (a:S)-[e:R]->{1,2}(b)')
        AS t(v numeric));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) WHERE SUM(CAST(e.x AS INT))+COUNT(e.x)=5 RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) ORDER BY CASE WHEN COUNT(e.x)=2 THEN 0 ELSE 1 END LIMIT 1 MATCH (b:T) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[9]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) ORDER BY SUM(CAST(e.x AS INT))+COUNT(e.x) DESC LIMIT 1 MATCH (b:T) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) ORDER BY COUNT(e.x)+b.i DESC LIMIT 1 MATCH (b:T) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1]'::jsonb, '[9]'::jsonb, '[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) WHERE COUNT(e.x) < b.i RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) MATCH (b:T) WHERE COUNT(e.x)+1=b.i RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT count(*) = 0
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) MATCH (b:T) WHERE COUNT(e.x)+1>SUM(CAST(e.x AS INT)) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[2,5,10]::numeric[]
      FROM gql.request(
        'USE gr SELECT SUM(CAST(e.x AS INT))+COUNT(e.x) AS v FROM CURRENT_GRAPH MATCH (a:S)-[e:R]->{1,2}(b)')
        AS t(v numeric));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['0'::jsonb,'0'::jsonb,'10'::jsonb]
      FROM gql.request(
        'USE gr SELECT CASE WHEN COUNT(e.x)=2 THEN 10 ELSE 0 END AS v FROM CURRENT_GRAPH MATCH (a:S)-[e:R]->{1,2}(b)')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[9]'::jsonb, '[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) WHERE SUM(CAST(e.x AS INT))/COUNT(e.x)>1 RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) WHERE COUNT(e.x)+COUNT(e.x)=4 RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[9]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{0,2}(b) WHERE CASE WHEN COUNT(e.x)=0 THEN FALSE ELSE SUM(CAST(e.x AS INT))/COUNT(e.x)>2 END RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[3]::numeric[]
      FROM gql.request(
        'USE gr SELECT COUNT(e.x)+1 AS v FROM CURRENT_GRAPH MATCH (a:S)-[e:R]->{1,2}(b) WHERE COUNT(e.x)+1=3')
        AS t(v numeric));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[2,3]::numeric[]
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ALL SHORTEST (a:S)-[e:R WHERE e.x<=k.i]->{1,2}(b:T) RETURN COUNT(e.x)+1 AS v')
        AS t(v numeric));

    -- Empty group, distinct group scopes, and invisible future groups.
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{0,2}(b) ORDER BY CASE WHEN COUNT(e.x)=0 THEN 0 ELSE SUM(CAST(e.x AS INT))/COUNT(e.x) END LIMIT 1 MATCH (b:S) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1]'::jsonb, '[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) MATCH (b)-[f:R]->{0,1}(c) ORDER BY COUNT(e.x)+COUNT(f.x) DESC LIMIT 2 MATCH (c:T) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1]'::jsonb, '[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) MATCH (b)-[f:R]->{0,1}(c) WHERE COUNT(e.x)+COUNT(f.x)=2 RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[1,2,3,9]::numeric[]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) MATCH (b)-[f:R]->{0,1}(c) RETURN SUM(CAST(e.x AS INT))+COUNT(f.x) AS v')
        AS t(v numeric));
    BEGIN
        PERFORM * FROM gql.request(
            'USE gr MATCH (a:S)-[e:R]->{1,2}(b) ORDER BY COUNT(e.x)+COUNT(f.x) LIMIT 1 MATCH (b)-[f:R]->{1}(c) RETURN COLLECT_LIST(e.x) AS v')
            AS t(v jsonb);
        RAISE EXCEPTION 'expected SQLSTATE 42803';
    EXCEPTION WHEN SQLSTATE '42803' THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.request(
            'USE gr MATCH (a:S)-[e:R]->{1,2}(b) WHERE COUNT(e.x)+COUNT(f.x)>0 MATCH (b)-[f:R]->{1}(c) RETURN COLLECT_LIST(e.x) AS v')
            AS t(v jsonb);
        RAISE EXCEPTION 'expected SQLSTATE 42803';
    EXCEPTION WHEN SQLSTATE '42803' THEN NULL;
    END;

    -- A mapped aggregate depends on both its group and its broadcast inputs.
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[1,2]
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ALL SHORTEST ((a:S)-[e:R]->{1,2}(b:T) WHERE SUM(CAST(e.x AS INT)+1)+1<=k.i+4) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[1,2]
      FROM gql.request(
        'USE gr MATCH (s:S)-[f:R]->{1,2}(t:T) MATCH p = ALL SHORTEST ((a:S)-[e:R]->{1,2}(b:T) WHERE COUNT(f.x)+1=COUNT(e.x)+1) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[1,2]
      FROM gql.request(
        'USE gr MATCH (s:S)-[f:R]->{1,2}(t:T) MATCH p = ALL SHORTEST ((a:S)-[e:R]->{1,2}(b:T) WHERE SUM(CAST(f.x AS INT)+1)+1=SUM(CAST(e.x AS INT)+1)+1) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[1,2]
      FROM gql.request(
        'USE gr MATCH (s:S)-[f:R]->{1,2}(t:T) MATCH p = ALL SHORTEST ((a:S)-[e:R]->{1,2}(b:T) WHERE COUNT(f.x)=COUNT(e.x)) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[1,2]
      FROM gql.request(
        'USE gr MATCH (s:S)-[f:R]->{1,2}(t:T) MATCH p = ALL SHORTEST ((a:S)-[e:R]->{1,2}(b:T) WHERE COUNT(f.x)=PATH_LENGTH(p)) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[1]
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ALL SHORTEST ((a:S)-[e:R]->{1,2}(b:T) WHERE SUM(CAST(e.x AS INT)+CAST(k.i AS INT))+1<=18) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[3,7,11]::numeric[]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) RETURN SUM(CAST(e.x AS INT)+1)+COUNT(e.x) AS v')
        AS t(v numeric));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[7,11]::numeric[]
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH p = ALL SHORTEST (a:S)-[e:R WHERE e.x<=k.i]->{1,2}(b:T) RETURN SUM(CAST(e.x AS INT)+1)+COUNT(e.x) AS v')
        AS t(v numeric));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (k:K) MATCH (a:S)-[e:R]->{1,2}(b) ORDER BY SUM(CAST(e.x AS INT)+CAST(k.i AS INT))+1 DESC LIMIT 1 MATCH (b:T) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    BEGIN
        PERFORM * FROM gql.request(
            'USE gr MATCH (k:K), p = ALL SHORTEST ((a:S)-[e:R]->{1,2}(b:T) WHERE SUM(CAST(e.x AS INT)+CAST(k.i AS INT))+1<=18) RETURN PATH_LENGTH(p) AS d')
            AS t(d int);
        RAISE EXCEPTION 'expected SQLSTATE 42703';
    EXCEPTION WHEN SQLSTATE '42703' THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.request(
            'USE gr MATCH (s:S)-[f:R]->{1,2}(t:T), p = ALL SHORTEST ((a:S)-[e:R]->{1,2}(b:T) WHERE SUM(CAST(f.x AS INT)+1)+1=SUM(CAST(e.x AS INT)+1)+1) RETURN PATH_LENGTH(p) AS d')
            AS t(d int);
        RAISE EXCEPTION 'expected SQLSTATE 42703';
    EXCEPTION WHEN SQLSTATE '42703' THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.request(
            'USE gr MATCH (k:K) MATCH p = ALL SHORTEST (a:S)-[e:R WHERE COUNT(e.x)+1<=k.i]->{1,2}(b:T) RETURN PATH_LENGTH(p) AS d')
            AS t(d int);
        RAISE EXCEPTION 'expected SQLSTATE 0A000';
    EXCEPTION WHEN SQLSTATE '0A000' THEN NULL;
    END;

    -- Aggregate each path first, then aggregate the projected values.
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[17]::numeric[]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) RETURN COUNT(e.x)+SUM(CAST(e.x AS INT)) AS h
         NEXT RETURN SUM(h) AS v GROUP BY ()')
        AS t(v numeric));

    PERFORM gql.request('DROP GRAPH gr');
END $$;
-- §§9.2, 16.3 and 22.4. Qualify a path in the incoming occurrence
-- before selecting its rank. The long route wins only at cutoff 2.
-- §4.6.2 D5. Save each graph fixture before queries that must fail.
DO $incoming_path_rank$
DECLARE
    vertex gql.graphid[] := ARRAY[]::gql.graphid[];
    new_id gql.graphid;
    fixture_edge record;
    c record;
    stmt text;
    prefix constant text := 'MATCH (:Repeat),(s:Cutoff)';
    filter constant text := '-[e WHERE m IS NOT NULL AND (m=1 OR e IS LABELED Long)]-{1,2}';
BEGIN
    PERFORM gql.request('CREATE GRAPH incoming_rank ANY');
    PERFORM gql.request('SESSION SET GRAPH incoming_rank');
    FOR i IN 1..8 LOOP
        INSERT INTO incoming_rank._ids(kind) VALUES ('n') RETURNING _ids.id INTO new_id;
        INSERT INTO incoming_rank.nodes(id,labels,properties)
            VALUES (new_id,
                    CASE WHEN i<=3 THEN ARRAY['V',(ARRAY['First','Second','Third'])[i]]
                         WHEN i<=5 THEN ARRAY['Repeat'] ELSE ARRAY['Cutoff'] END,
                    CASE WHEN i IN (6,7) THEN gql.pack_property_map(
                              ARRAY['k'],ARRAY[gql.pack_property_scalar(i-5)])
                         ELSE gql.pack_property_map(ARRAY[]::text[],ARRAY[]::gql.property_scalar[]) END);
        vertex := array_append(vertex,new_id);
    END LOOP;
    FOR fixture_edge IN SELECT * FROM (VALUES
        (1,2,'Short',true),(1,2,'Short',true),(1,3,'Long',true),
        (3,2,'Long',false),(2,2,'Long',true)) t(a,b,label,directed)
    LOOP
        INSERT INTO incoming_rank._ids(kind) VALUES ('e') RETURNING _ids.id INTO new_id;
        INSERT INTO incoming_rank.edges(id,source,target,label,directed,properties)
            VALUES (new_id,vertex[fixture_edge.a],vertex[fixture_edge.b],fixture_edge.label,fixture_edge.directed,
                gql.pack_property_map(ARRAY['k'],ARRAY[
                    CASE WHEN fixture_edge.label='Short' THEN gql.pack_property_scalar(1)
                         WHEN fixture_edge.directed THEN gql.pack_property_scalar(2::double precision)
                         ELSE gql.pack_property_scalar(2::numeric) END]));
    END LOOP;
    COMMIT;

    FOR c IN SELECT * FROM (VALUES
        ('','', '(u:V)','(v:V)', '',false),
        (',(u:V)',',u','(u)','(v:V)', '',false),
        (',(v:V)',',v','(u:V)','(v)', '',false),
        (',(u:V),(v:V)',',u,v','(u)','(v)', '',false),
        ('','', '(u:V)','(v:V)', 'MATCH (a:V) ORDER BY m NULLS LAST LIMIT 2 ',true)
    ) t(binding,projection,head,tail,page,paged)
    LOOP
        stmt := prefix||c.binding||' RETURN CAST(s.k AS INT) AS m'||c.projection||
            ' NEXT '||c.page||'MATCH p=ALL SHORTEST '||c.head||filter||c.tail||' RETURN m,u,v,p';
        ASSERT NOT EXISTS (
            WITH RECURSIVE step AS (
                SELECT id, source AS a, target AS b, label FROM incoming_rank.edges
                UNION ALL
                SELECT id,target,source,label FROM incoming_rank.edges WHERE source<>target
            ), walk(m,u,v,nodes,edges) AS (
                SELECT m,n,n,ARRAY[n],ARRAY[]::gql.graphid[]
                    FROM (VALUES (1),(2)) cutoff(m)
                    CROSS JOIN unnest(vertex[1:3]) n WHERE NOT c.paged OR m=1
                UNION ALL
                SELECT w.m,w.u,s.b,w.nodes||s.b,w.edges||s.id
                    FROM walk w JOIN step s ON w.v=s.a
                    WHERE cardinality(w.edges)<2 AND (w.m=1 OR s.label='Long')
            ), ranked AS (
                SELECT *,min(cardinality(edges)) OVER (PARTITION BY m,u,v) AS shortest
                    FROM walk WHERE cardinality(edges)>0
            ), expected AS (
                SELECT m,u,v,nodes,edges FROM ranked CROSS JOIN generate_series(1,2)
                    WHERE cardinality(edges)=shortest
            ), actual AS (
                SELECT m,(u).id,(v).id,
                    ARRAY(SELECT n.id FROM unnest((p).nodes) WITH ORDINALITY n ORDER BY n.ordinality),
                    ARRAY(SELECT e.id FROM unnest((p).edges) WITH ORDINALITY e ORDER BY e.ordinality)
                    FROM gql.request(stmt) t(m int,u gql.typed_node_value,v gql.typed_node_value,
                        p gql.typed_path_value)
            )
            (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
            UNION ALL
            (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
        ),stmt;
    END LOOP;

    ASSERT (SELECT count(*)=2 AND bool_and(u IS NULL AND v IS NULL AND p IS NULL)
            FROM gql.request(prefix||' WHERE s.k IS NULL RETURN CAST(s.k AS INT) AS m NEXT
                OPTIONAL MATCH p=ALL SHORTEST (u:V)'||filter||'(v:V) RETURN u,v,p')
                t(u gql.typed_node_value,v gql.typed_node_value,p gql.typed_path_value));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'MATCH (s:Missing) RETURN CAST(s.k AS INT) AS m NEXT
         MATCH p=ALL SHORTEST (u:V WHERE m/0=0)-[]-{1,2}(v:V) RETURN p',p_max_states=>1)
         t(p gql.typed_path_value));
    ASSERT NOT EXISTS (SELECT FROM gql.request(prefix||' RETURN CAST(s.k AS INT) AS m NEXT
         ORDER BY m NULLS LAST LIMIT 2
         MATCH p=ALL SHORTEST (u:First WHERE m=1 OR 1/(m-2)=0)-[:Long]-{1}(v:Third)
         RETURN TRUE AS hit LIMIT 0') t(hit boolean));
    BEGIN
        PERFORM FROM gql.request(prefix||' RETURN CAST(s.k AS INT) AS m NEXT
            ORDER BY m NULLS LAST LIMIT 3
            MATCH p=ALL SHORTEST (u:First WHERE m=1 OR 1/(m-2)=0)-[:Long]-{1}(v:Third)
            RETURN TRUE AS hit LIMIT 0') t(hit boolean);
        RAISE EXCEPTION 'terminal LIMIT skipped the failing input';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
END $incoming_path_rank$;

-- §19.3. Keep both numeric tags through NEXT and compare the candidate
-- before ranking it. Physical edge IDs preserve the parallel ties.
DO $incoming_dynamic_rank$
DECLARE
    edge_id gql.graphid;
    exact_id gql.graphid;
    start_id gql.graphid;
    finish_id gql.graphid;
    c record;
    stmt text;
    prefix constant text := 'MATCH (:Repeat),(s:Cutoff) RETURN ';
    late_path constant text := 'MATCH p=ALL SHORTEST
        (u:First)-[e:BoolEdge WHERE e.k>=m]-{1}(v:Third) RETURN TRUE AS hit LIMIT 0';
BEGIN
    SELECT id INTO STRICT start_id FROM incoming_rank.nodes WHERE labels @> ARRAY['First'];
    SELECT id INTO STRICT finish_id FROM incoming_rank.nodes WHERE labels @> ARRAY['Third'];

    INSERT INTO incoming_rank._ids(kind) VALUES ('e') RETURNING id INTO edge_id;
    INSERT INTO incoming_rank.edges(id,source,target,label)
        VALUES (edge_id,start_id,finish_id,'NoWeight');

    FOR c IN SELECT * FROM (VALUES
        ('INT','e.k>=m',0,'','-{1,2}',false),
        ('FLOAT64','e.k>=m',0,'','-{1,2}',false),
        ('FLOAT64','m<=e.k',0,'','-{1,2}',false),
        ('INT','e.k>=m',1,'','->{1,2}',false),
        ('FLOAT64','e.k>=m',-1,'<','-{1,2}',false),
        ('INT','e.k>=m',0,'','-{1,2}',true),
        ('INT','CAST(e.k AS INT)>=m',0,'','-{1,2}',false),
        ('FLOAT64','CAST(e.k AS INT)>=m',0,'','-{1,2}',false),
        ('INT','CAST(e.k AS INT)>=m',1,'','->{1,2}',false),
        ('INT','m<=CAST(e.k AS INT)',-1,'<','-{1,2}',false),
        ('INT','CAST(e.k AS INT)>=m',0,'','-{1,2}',true)
    ) t(input_type,comparison,direction,head,tail,paged)
    LOOP
        stmt := prefix||'CAST(s.k AS '||c.input_type||') AS m NEXT '||
            CASE WHEN c.paged THEN 'MATCH (:First) ORDER BY m NULLS LAST LIMIT 2 ' ELSE '' END||
            'MATCH p=ALL SHORTEST (u:V)'||c.head||'-[e WHERE '||c.comparison||']'||c.tail||
            '(v:V) RETURN CAST(m AS INT) AS cutoff,u,v,p';
        ASSERT NOT EXISTS (
            WITH RECURSIVE step AS (
                SELECT id,source AS a,target AS b,CASE WHEN label='Short' THEN 1 ELSE 2 END AS k
                    FROM incoming_rank.edges WHERE label IN ('Short','Long') AND
                        (c.direction=0 OR (c.direction=1 AND directed))
                UNION ALL
                SELECT id,target,source,CASE WHEN label='Short' THEN 1 ELSE 2 END
                    FROM incoming_rank.edges WHERE label IN ('Short','Long') AND
                        ((c.direction=0 AND source<>target) OR (c.direction=-1 AND directed))
            ), walk(m,u,v,nodes,edges) AS (
                SELECT m,n.id,n.id,ARRAY[n.id],ARRAY[]::gql.graphid[]
                    FROM (VALUES (1),(2)) cutoff(m) CROSS JOIN incoming_rank.nodes n
                    WHERE n.labels @> ARRAY['V'] AND (NOT c.paged OR m=1)
                UNION ALL
                SELECT w.m,w.u,s.b,w.nodes||s.b,w.edges||s.id
                    FROM walk w JOIN step s ON w.v=s.a
                    WHERE cardinality(w.edges)<2 AND s.k>=w.m
            ), ranked AS (
                SELECT *,min(cardinality(edges)) OVER (PARTITION BY m,u,v) AS shortest
                    FROM walk WHERE cardinality(edges)>0
            ), expected AS (
                SELECT m,u,v,nodes,edges FROM ranked CROSS JOIN generate_series(1,2)
                    WHERE cardinality(edges)=shortest
            ), actual AS (
                SELECT cutoff,(u).id,(v).id,
                    ARRAY(SELECT n.id FROM unnest((p).nodes) WITH ORDINALITY n ORDER BY n.ordinality),
                    ARRAY(SELECT e.id FROM unnest((p).edges) WITH ORDINALITY e ORDER BY e.ordinality)
                    FROM gql.request(stmt) t(cutoff int,u gql.typed_node_value,v gql.typed_node_value,
                        p gql.typed_path_value)
            )
            (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
            UNION ALL
            (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
        ),stmt;
    END LOOP;

    INSERT INTO incoming_rank._ids(kind) VALUES ('e') RETURNING id INTO exact_id;
    INSERT INTO incoming_rank._ids(kind) VALUES ('e') RETURNING id INTO edge_id;
    INSERT INTO incoming_rank.edges(id,source,target,label,properties) VALUES
        (exact_id,start_id,finish_id,'BigNumber',gql.pack_property_map(
            ARRAY['k'],ARRAY[gql.pack_property_scalar(9007199254740993::bigint)])),
        (edge_id,start_id,finish_id,'BigNumber',gql.pack_property_map(
            ARRAY['k'],ARRAY[gql.pack_property_scalar(9007199254740992::double precision)]));
    stmt := 'RETURN CAST(9007199254740993 AS INT64) AS m NEXT
        MATCH p=ALL SHORTEST (u:First)-[e:BigNumber WHERE e.k>=m]-{1}(v:Third) RETURN p';
    ASSERT (SELECT count(*)=1 AND bool_and(((p).edges[1]).id=exact_id)
            FROM gql.request(stmt) t(p gql.typed_path_value));
    ASSERT (SELECT count(*)=2
            FROM gql.request(replace(stmt,'9007199254740993 AS INT64','9007199254740992 AS FLOAT64'))
                t(p gql.typed_path_value));

    -- Binary64 represents 0.1 slightly above the exact decimal 0.1.
    INSERT INTO incoming_rank._ids(kind) VALUES ('e') RETURNING id INTO exact_id;
    INSERT INTO incoming_rank._ids(kind) VALUES ('e') RETURNING id INTO edge_id;
    INSERT INTO incoming_rank.edges(id,source,target,label,properties) VALUES
        (exact_id,start_id,finish_id,'DecimalStep',gql.pack_property_map(
            ARRAY['k'],ARRAY[gql.pack_property_scalar(0.1::numeric)])),
        (edge_id,start_id,finish_id,'DecimalStep',gql.pack_property_map(
            ARRAY['k'],ARRAY[gql.pack_property_scalar(0.1::double precision)]));
    ASSERT (SELECT count(*)=1 AND bool_and(((p).edges[1]).id=edge_id)
            FROM gql.request('RETURN CAST(0.1 AS FLOAT64) AS m NEXT
                MATCH p=ALL SHORTEST (u:First)-[e:DecimalStep WHERE e.k>=m]-{1}(v:Third) RETURN p')
                t(p gql.typed_path_value));

    INSERT INTO incoming_rank._ids(kind) VALUES ('e') RETURNING id INTO edge_id;
    INSERT INTO incoming_rank.edges(id,source,target,label,properties)
        VALUES (edge_id,start_id,finish_id,'BoolEdge',gql.pack_property_map(
            ARRAY['k'],ARRAY[gql.pack_property_scalar(true)]));
    COMMIT;
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'RETURN CAST(NULL AS INT) AS m NEXT '||late_path) t(hit boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'RETURN NULL AS m NEXT '||late_path) t(hit boolean));
    stmt := prefix||'CAST(s.k AS INT) AS m NEXT MATCH (:First) ORDER BY m NULLS FIRST LIMIT ';
    ASSERT NOT EXISTS (SELECT FROM gql.request(stmt||'2 '||late_path) t(hit boolean));
    BEGIN
        PERFORM FROM gql.request(stmt||'3 '||late_path) t(hit boolean);
        RAISE EXCEPTION 'numeric comparison did not report the reached Boolean edge';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ROLLBACK;
END $incoming_dynamic_rank$;

-- §20.8 and §22.4. Convert each reached hop on a complete candidate
-- before ranking, retaining the exact finite input through rounding.
DO $ranked_hop_cast$
DECLARE
    e record;
    new_id gql.graphid;
    first_id gql.graphid;
    last_id gql.graphid;
    other_id gql.graphid;
    stmt text;
    prefix constant text := 'MATCH p=ALL SHORTEST (a:First)-[e:';
BEGIN
    SELECT id INTO STRICT first_id FROM incoming_rank.nodes WHERE labels @> ARRAY['First'];
    SELECT id INTO STRICT last_id FROM incoming_rank.nodes WHERE labels @> ARRAY['Third'];
    SELECT id INTO STRICT other_id FROM incoming_rank.nodes WHERE labels @> ARRAY['Second'];

    FOR e IN SELECT * FROM (VALUES
        ('CastBoundary',last_id,gql.pack_property_scalar((-2147483648)::bigint)),
        ('CastBoundary',last_id,gql.pack_property_scalar(2147483647)),
        ('CastBoundary',last_id,NULL::gql.property_scalar),
        ('CastRound',last_id,gql.pack_property_scalar(1.5::numeric)),
        ('CastRound',last_id,gql.pack_property_scalar((-1.5)::double precision)),
        ('CastRound',last_id,gql.pack_property_scalar(1.4999999999999998::double precision)),
        ('CastExactFloat',last_id,gql.pack_property_scalar(9223372036854774784::double precision)),
        ('CastBadType',last_id,gql.pack_property_scalar(true)),
        ('CastBadType',other_id,gql.pack_property_scalar(true)),
        ('CastOverflow',last_id,gql.pack_property_scalar(2147483648::bigint))
    ) t(label,target,k)
    LOOP
        INSERT INTO incoming_rank._ids(kind) VALUES ('e') RETURNING id INTO new_id;
        INSERT INTO incoming_rank.edges(id,source,target,label,properties)
            VALUES (new_id,first_id,e.target,e.label,
                CASE WHEN e.k IS NOT NULL THEN gql.pack_property_map(ARRAY['k'],ARRAY[e.k])
                     ELSE gql.pack_property_map(ARRAY[]::text[],ARRAY[]::gql.property_scalar[]) END);
    END LOOP;
    COMMIT;

    ASSERT (SELECT count(*)=2 FROM gql.request(prefix||
        'CastBoundary WHERE CAST(e.k AS INT)>=-2147483648]-{1}(b:Third) RETURN p') t(p gql.typed_path_value));
    ASSERT (SELECT count(*)=2 FROM gql.request(prefix||
        'CastBoundary WHERE CAST(e.k AS INT)<2147483648]-{1}(b:Third) RETURN p') t(p gql.typed_path_value));
    ASSERT (SELECT count(*)=1 FROM gql.request(prefix||
        'CastBoundary WHERE CAST(e.k AS INT) IS NULL]-{1}(b:Third) RETURN p') t(p gql.typed_path_value));
    ASSERT (SELECT count(*)=2 FROM gql.request(prefix||
        'CastRound WHERE CAST(e.k AS INT)=2 OR CAST(e.k AS INT)=-2]-{1}(b:Third) RETURN p') t(p gql.typed_path_value));
    ASSERT (SELECT count(*)=1 FROM gql.request(prefix||
        'CastExactFloat WHERE CAST(e.k AS INT64)=9223372036854774784]-{1}(b:Third) RETURN p')
            t(p gql.typed_path_value));

    stmt := prefix||'CastBadType WHERE CAST(e.k AS INT)>0]-{1}(b:Repeat) RETURN TRUE AS hit';
    ASSERT NOT EXISTS (SELECT FROM gql.request(stmt) t(hit boolean));
    stmt := prefix||'CastBadType WHERE CAST(e.k AS INT)>0]-{1}(b:Third) RETURN TRUE AS hit LIMIT 0';
    ASSERT NOT EXISTS (SELECT FROM gql.request('RETURN 1 AS m NEXT MATCH (:First) ORDER BY m LIMIT 0 '||
        stmt) t(hit boolean));
    BEGIN
        PERFORM FROM gql.request('RETURN 1 AS m NEXT MATCH (:First) ORDER BY m LIMIT 1 '||stmt) t(hit boolean);
        RAISE EXCEPTION 'a reached hop with the wrong CAST source type completed';
    EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request('RETURN CAST(NULL AS INT) AS m NEXT '||replace(stmt,'>0','>=m')) t(hit boolean);
        RAISE EXCEPTION 'a NULL comparator skipped the reached hop CAST';
    EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request(prefix||
            'CastOverflow WHERE CAST(e.k AS INT)>0]-{1}(b:Third) RETURN TRUE AS hit LIMIT 0') t(hit boolean);
        RAISE EXCEPTION 'a reached out-of-range hop CAST completed';
    EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
    END;
    ROLLBACK;
END $ranked_hop_cast$;

-- §§19.4, 22.4 and 22.6. An inline child sees the candidate's local
-- singleton binding and the current NEXT input before selecting rank.
DO $inline_candidate_exists$
DECLARE
    stmt text;
    c record;
    prefix constant text := 'MATCH (:Repeat),(s:Cutoff)';
    term constant text := '-[:Short|Long]-{0,1}
        (via WHERE EXISTS { MATCH (via)
             WHERE m IS NOT NULL AND (m=1 OR via IS LABELED Third)
             RETURN TRUE AS ok })-[:Short|Long]-';
    failure constant text := 'MATCH p=ALL SHORTEST
         (a:First WHERE EXISTS { FILTER m=1 OR 1/(m-2)=0 RETURN TRUE AS ok })
         -[:Long]-{1}(b:Third) RETURN TRUE AS hit LIMIT 0';
BEGIN
    ASSERT (SELECT count(*)=1 FROM gql.request('MATCH p=ALL SHORTEST
        (a:First WHERE EXISTS { MATCH (:Repeat) })-[:Long]-{1}(b:Third) RETURN p')
        t(p gql.typed_path_value));
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH p=ALL SHORTEST
        (a:First WHERE EXISTS { MATCH (:Missing) })-[:Long]-{1}(b:Third) RETURN p')
        t(p gql.typed_path_value));
    ASSERT (SELECT count(*)=1 AND bool_and((a).labels @> ARRAY['First'])
            FROM gql.request('MATCH p=ALL SHORTEST
                (a:First|Third WHERE EXISTS { MATCH (x:First) WHERE x=a })-[:Long]-{1}(b:First|Third)
                RETURN a,p') t(a gql.typed_node_value,p gql.typed_path_value));

    FOR c IN SELECT * FROM (VALUES
        ('First','Second',false,false),('Second','First',false,false),
        ('First','Second',true,false),('First','Second',false,true)
    ) t(start_label,end_label,bound,paged)
    LOOP
        stmt := prefix||
            CASE WHEN c.bound THEN ',(a:"'||c.start_label||'"),(b:"'||c.end_label||'")' ELSE '' END||
            ' RETURN CAST(s.k AS INT) AS m'||CASE WHEN c.bound THEN ',a,b' ELSE '' END||
            ' NEXT '||CASE WHEN c.paged THEN 'MATCH (:First) ORDER BY m NULLS LAST LIMIT 2 ' ELSE '' END||
            'MATCH p=ALL SHORTEST (a:"'||c.start_label||'")'||term||'{1}(b:"'||c.end_label||'") RETURN m,a,b,p';
        ASSERT NOT EXISTS (
            WITH RECURSIVE step AS (
                SELECT id,source AS u,target AS v FROM incoming_rank.edges WHERE label IN ('Short','Long')
                UNION ALL
                SELECT id,target,source FROM incoming_rank.edges
                    WHERE source<>target AND label IN ('Short','Long')
            ), walk(m,a,b,nodes,edges) AS (
                SELECT m,n.id,n.id,ARRAY[n.id],ARRAY[]::gql.graphid[]
                    FROM (VALUES (1),(2)) cutoff(m) CROSS JOIN incoming_rank.nodes n
                    WHERE n.labels @> ARRAY[c.start_label] AND (NOT c.paged OR m=1)
                UNION ALL
                SELECT w.m,w.a,s.v,w.nodes||s.v,w.edges||s.id
                    FROM walk w JOIN step s ON w.b=s.u WHERE cardinality(w.edges)<2
            ), ranked AS (
                SELECT w.*,min(cardinality(w.edges)) OVER (PARTITION BY m,a,b) AS shortest
                    FROM walk w JOIN incoming_rank.nodes n ON n.id=w.b
                    JOIN incoming_rank.nodes via ON via.id=w.nodes[cardinality(w.nodes)-1]
                    WHERE cardinality(w.edges)>0 AND n.labels @> ARRAY[c.end_label] AND
                        (w.m=1 OR via.labels @> ARRAY['Third'])
            ), expected AS (
                SELECT m,a,b,nodes,edges FROM ranked CROSS JOIN generate_series(1,2)
                    WHERE cardinality(edges)=shortest
            ), actual AS (
                SELECT m,(a).id,(b).id,
                    ARRAY(SELECT n.id FROM unnest((p).nodes) WITH ORDINALITY n ORDER BY n.ordinality),
                    ARRAY(SELECT e.id FROM unnest((p).edges) WITH ORDINALITY e ORDER BY e.ordinality)
                    FROM gql.request(stmt) t(m int,a gql.typed_node_value,b gql.typed_node_value,
                        p gql.typed_path_value)
            )
            (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
            UNION ALL
            (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
        ),stmt;
    END LOOP;

    ASSERT (SELECT count(*)=2 FROM gql.request(prefix||
        ' WHERE s.k IS NULL RETURN CAST(s.k AS INT) AS m NEXT MATCH p=ALL SHORTEST
         (a:First WHERE EXISTS { FILTER m IS NULL RETURN TRUE AS ok })
         -[:Long]-{1}(b:Third) RETURN p') t(p gql.typed_path_value));
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (:Missing) RETURN 2 AS m NEXT '||failure,
        p_max_states=>1) t(hit boolean));
    stmt := prefix||' RETURN CAST(s.k AS INT) AS m NEXT MATCH (:First) ORDER BY m NULLS LAST LIMIT ';
    ASSERT NOT EXISTS (SELECT FROM gql.request(stmt||'2 '||failure) t(hit boolean));
    BEGIN
        PERFORM FROM gql.request(stmt||'3 '||failure) t(hit boolean);
        RAISE EXCEPTION 'inline EXISTS skipped the reached candidate exception';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
END $inline_candidate_exists$;

\set VERBOSITY sqlstate
SET client_min_messages = warning;
\echo inline child warnings from the path and each reached input row
DO $inline_candidate_notices$
DECLARE
    stmt constant text := 'MATCH p=ALL SHORTEST (a:First WHERE EXISTS {
             RETURN CAST(X''4100'' AS BINARY(1)) AS token
         })-[:Long]-{1}(b:Third) RETURN TRUE AS hit LIMIT 0';
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.request(stmt) t(hit boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (:Repeat) RETURN 1 AS m NEXT '||stmt) t(hit boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (:Repeat) '||stmt) t(hit boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (:Repeat) ORDER BY 1 LIMIT 2 '||stmt) t(hit boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (:Repeat) ORDER BY 1 LIMIT 0 '||stmt) t(hit boolean));
END $inline_candidate_notices$;
SET client_min_messages = error;
\set VERBOSITY default

\set VERBOSITY sqlstate
SET client_min_messages = warning;
\echo two warnings for each pair of equal NEXT or intermediate page rows
DO $incoming_path_diagnostics$
DECLARE
    path constant text := 'MATCH p=ALL SHORTEST (u:First)-[:Long]-{1}
        (v:Third WHERE m=1 AND CAST(X''4100'' AS BINARY(1))=X''41'') RETURN TRUE AS hit LIMIT 0';
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (:Repeat) RETURN 1 AS m NEXT '||path) t(hit boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (:Missing) RETURN 1 AS m NEXT '||path) t(hit boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request('RETURN 1 AS m NEXT
        MATCH (:Repeat) ORDER BY m LIMIT 2 '||path) t(hit boolean));
    PERFORM gql.request('SESSION RESET GRAPH');
    PERFORM gql.request('DROP GRAPH incoming_rank');
END $incoming_path_diagnostics$;
SET client_min_messages = error;
\set VERBOSITY default

-- §20.8 GR 4 g). An explicit signed integer conversion consumes a
-- numeric literal in character data and preserves the literal's value.
DO $signed_character_cast$
DECLARE
    sample record;
    stmt text;
    got bigint;
    detail text;
BEGIN
    FOR sample IN SELECT * FROM (VALUES
        (' 42 ','INT','int4',42::bigint),
        ('+４２','INT','int4',42),
        ('0x2a','INT','int4',42),
        ('0o52','INT','int4',42),
        ('0b10_10_10','INT','int4',42),
        ('4.2e1m','INT','int4',42),
        ('+2.5','INT','int4',3),
        ('-2.5','INT64','int8',-3),
        ('.5','INT8','int4',1),
        ('-128','INT8','int4',-128),
        ('9223372036854774784e0','INT64','int8',9223372036854774784),
        ('9223372036854775807','INT64','int8',9223372036854775807),
        ('-9223372036854775808','INT64','int8','-9223372036854775808'::bigint)
    ) t(literal,typ,carrier,expected)
    LOOP
        stmt := format('RETURN CAST(%L AS %s) AS v',sample.literal,sample.typ);
        ASSERT EXISTS (SELECT FROM gql.flag(stmt) WHERE feature_id='GA05'),stmt;
        EXECUTE format('SELECT v FROM gql.request($1) t(v %s)',sample.carrier) INTO got USING stmt;
        ASSERT got=sample.expected,stmt;
    END LOOP;

    FOR sample IN SELECT * FROM (VALUES
        ('','INT','int4','22018'),
        ('-','INT','int4','22018'),
        ('1x','INT','int4','22018'),
        ('NaN','INT','int4','22018'),
        ('TRUE','INT','int4','22018'),
        ('1+2','INT','int4','22018'),
        ('0xzz','INT','int4','22018'),
        ($q$41\u0000$q$,'INT','int4','22018'),
        ('2147483648','INT','int4','22003'),
        ('-9223372036854775809','INT64','int8','22003'),
        ('127.5','INT8','int4','22003')
    ) t(literal,typ,carrier,state)
    LOOP
        stmt := format('RETURN CAST(''%s'' AS %s) AS v',sample.literal,sample.typ);
        BEGIN
            EXECUTE format('SELECT v FROM gql.request($1) t(v %s)',sample.carrier) INTO got USING stmt;
            RAISE EXCEPTION 'accepted %',stmt;
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLSTATE=sample.state AND detail LIKE 'Status: %',stmt||' -> '||SQLSTATE||' '||detail;
        END;
        ROLLBACK;
    END LOOP;
    ASSERT (SELECT v=3 FROM gql.request(
        'RETURN CASE WHEN FALSE THEN CAST(''unused'' AS INT) ELSE CAST(''2.5'' AS INT) END AS v') t(v int4));
    ASSERT (SELECT v IS NULL FROM gql.request('RETURN CAST(NULL AS INT) AS v') t(v int4));

    PERFORM gql.request('CREATE GRAPH numeric_character ANY');
    PERFORM gql.request('SESSION SET GRAPH numeric_character');
    PERFORM gql.request('INSERT (:CastStart {s:''2.5''})-[:A {k:''+41.5''}]->(:CastTarget)');
    PERFORM gql.request('INSERT (:CastStart {s:''2.5''})-[:A {k:''41''}]->(:CastTarget)');
    PERFORM gql.request('INSERT (:CastStart)-[:B {k:''invalid''}]->(:CastTarget)');
    ASSERT (SELECT count(*)=2 AND bool_and(v=3) FROM gql.request(
        'MATCH (n:CastStart) WHERE CAST(n.s AS INT)=3 RETURN CAST(n.s AS INT) AS v') t(v int4));
    ASSERT (SELECT count(*)=3 AND count(*) FILTER (WHERE hit)=2
                   AND count(*) FILTER (WHERE NOT hit)=1
        FROM gql.request('MATCH (n:CastStart) RETURN EXISTS {
            MATCH (n:CastStart) WHERE CAST(n.s AS INT)=3 RETURN TRUE AS child_hit
        } AS hit') t(hit boolean));
    PERFORM gql.request('INSERT (:CastInvalid {s:''invalid''})');
    COMMIT;
    ASSERT (SELECT count(*)=1 AND bool_and(hit) FROM gql.request(
        'MATCH (n:CastInvalid) WHERE
            CASE WHEN n.s = ''valid'' THEN CAST(n.s AS INT)=3 ELSE TRUE END
            RETURN TRUE AS hit') t(hit boolean));
    BEGIN
        PERFORM FROM gql.request(
            'MATCH (n:CastInvalid) WHERE CAST(n.s AS INT)=3 RETURN TRUE AS hit') t(hit boolean);
        RAISE EXCEPTION 'a reached fixed predicate accepted invalid numeric text';
    EXCEPTION WHEN SQLSTATE '22018' THEN NULL;
    END;
    ROLLBACK;
    PERFORM gql.request($q$INSERT (:CastZero {s:'4\u00002'})$q$);
    COMMIT;
    BEGIN
        PERFORM FROM gql.request(
            'MATCH (n:CastZero) WHERE CAST(n.s AS INT)=42 RETURN TRUE AS hit') t(hit boolean);
        RAISE EXCEPTION 'an embedded zero completed a numeric cast';
    EXCEPTION WHEN SQLSTATE '22018' THEN NULL;
    END;
    ROLLBACK;
    stmt := 'MATCH p=ALL SHORTEST (a:CastStart)-[e:A WHERE CAST(e.k AS INT)>=42]-{1}(b:CastTarget) RETURN p';
    ASSERT (SELECT count(*)=1 FROM gql.request(stmt) t(p gql.typed_path_value)),stmt;
    stmt := 'MATCH p=ALL SHORTEST (a:CastStart)-[e:B WHERE CAST(e.k AS INT)>=42]-{1}(b:CastTarget) RETURN p';
    BEGIN
        PERFORM FROM gql.request(stmt) t(p gql.typed_path_value);
        RAISE EXCEPTION 'selected an invalid character value';
    EXCEPTION WHEN SQLSTATE '22018' THEN NULL;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request('MATCH (n:CastStart) WHERE n.s=3 RETURN TRUE AS hit') t(hit boolean);
        RAISE EXCEPTION 'an ordinary comparison converted character data to an integer';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ROLLBACK;
    PERFORM gql.request('SESSION RESET GRAPH');
    PERFORM gql.request('DROP GRAPH numeric_character');
END $signed_character_cast$;

-- §20.8 GR 4 g). A bounded cast of an open property rounds numeric
-- text and preserves the existing precision check for numeric inputs.
DO $bounded_character_cast$
DECLARE
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH bounded_character ANY');
    PERFORM gql.request('SESSION SET GRAPH bounded_character');
    PERFORM gql.request($q$INSERT (:SmallInput {s:'2.5',d:2.5}), (:SmallInput {s:'-2.5',d:-2.5}),
        (:SmallLimit {s:'127.5'})$q$);
    PERFORM gql.request($q$INSERT (:WideInput {s:'32766.5'}), (:WideLimit {s:'32767.5'})$q$);
    COMMIT;
    ASSERT (SELECT array_agg(v ORDER BY v)=ARRAY[-3,3]
        FROM gql.request('MATCH (n:SmallInput) RETURN CAST(n.s AS INT8) AS v') t(v int4));
    ASSERT (SELECT count(*)=1 AND bool_and(hit)
        FROM gql.request('MATCH (n:SmallInput) WHERE CAST(n.s AS INT8)=3 RETURN TRUE AS hit') t(hit boolean));
    ASSERT (SELECT v=32767
        FROM gql.request('MATCH (n:WideInput) RETURN CAST(n.s AS INT16) AS v') t(v int4));
    ASSERT (SELECT v=0
        FROM gql.request('MATCH (n:SmallInput) RETURN AVG(CAST(n.s AS INT8)) AS v GROUP BY ()') t(v numeric));
    FOR q IN VALUES
        ('MATCH (n:SmallLimit) RETURN CAST(n.s AS INT8) AS v'),
        ('MATCH (n:WideLimit) RETURN CAST(n.s AS INT16) AS v'),
        ('MATCH (n:SmallInput) RETURN CAST(n.d AS INT8) AS v')
    LOOP
        BEGIN
            PERFORM FROM gql.request(q) t(v int4);
            RAISE EXCEPTION 'accepted a value outside the declared integer range';
        EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    BEGIN
        PERFORM FROM gql.request('MATCH (n:SmallInput) RETURN AVG(CAST(n.d AS INT8)) AS v GROUP BY ()') t(v numeric);
        RAISE EXCEPTION 'accepted a loss of precision in AVG';
    EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
    END;
    ROLLBACK;

    PERFORM gql.request('SESSION RESET GRAPH');
    PERFORM gql.request('DROP GRAPH bounded_character');
END $bounded_character_cast$;
DROP EXTENSION pg_gql;
SELECT 'scoped ranking, subpath correlation and compound aggregates checked';
