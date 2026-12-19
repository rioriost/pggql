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
DROP EXTENSION pg_gql;
SELECT 'scoped ranking, subpath correlation and compound aggregates checked';
