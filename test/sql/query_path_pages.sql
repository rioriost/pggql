-- SPDX-License-Identifier: MIT
\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;

-- §4.6.2 D5. Keep the fixture when rolling back each failed procedure.
DO $$
BEGIN
    PERFORM gql.request('CREATE GRAPH gr ANY');
    PERFORM gql.request('USE gr INSERT (:S {i:1})-[:R {x:1}]->(:M {i:2})-[:R {x:2}]->(:T {i:3})');
    PERFORM gql.request('USE gr MATCH (a:S),(b:M) INSERT (a)-[:R {x:9}]->(b)');
    PERFORM gql.request('USE gr MATCH (a:T) INSERT (a)-[:R {x:3}]->(:U {i:4})');
    PERFORM gql.request('CREATE GRAPH gr2 ANY');
    PERFORM gql.request('USE gr2 INSERT (:S {i:1})-[:R {x:1}]->(:M {i:2})-[:R {x:2}]->(:T {i:3})');
    COMMIT;

    -- Path identity uses the graph and both ordered ID sequences, including parallel edges.
    ASSERT (SELECT count(*) = 4 AND bool_and(hit IS NOT DISTINCT FROM (v IN ('[1]'::jsonb, '[1,2]'::jsonb)))
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN COLLECT_LIST(e.x) AS v,EXISTS { MATCH p = ()-[f:R WHERE f.x<9]->{1,2}() } AS hit')
        AS t(v jsonb,hit boolean));
    ASSERT (SELECT count(*) = 4 AND bool_and(hit IS NOT DISTINCT FROM (v = '[1]'::jsonb))
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN COLLECT_LIST(e.x) AS v,EXISTS { MATCH p = ()-[f:R WHERE f.x<9]->() } AS hit')
        AS t(v jsonb,hit boolean));
    ASSERT (SELECT count(*) = 2 AND bool_and(hit IS NOT DISTINCT FROM (gql._property_frame_to_jsonb(v) = '1'::jsonb))
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->(b) RETURN e.x AS v,EXISTS { MATCH p = ()-[f:R WHERE f.x<9]->{1,2}() } AS hit')
        AS t(v gql.property_scalar,hit boolean));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2]'::jsonb, '[9,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) WHERE EXISTS { MATCH p = ()-[:R]->{2}() } RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) MATCH p = ()-[f:R WHERE f.x<9]->{2}() RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT count(*) = 4 AND bool_and(hit IS NOT DISTINCT FROM (d = 2))
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN PATH_LENGTH(p) AS d, EXISTS { MATCH (x:T) WHERE PATH_LENGTH(p)=2 } AS hit')
        AS t(d int,hit boolean));
    ASSERT (SELECT count(*) = 4 AND count(hit) = 4 AND count(*) FILTER (WHERE hit) = 0
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN EXISTS { SELECT PATH_LENGTH(p) AS d FROM gr2 MATCH p = ()-[f:R]->{1,2}() } AS hit')
        AS t(hit boolean));
    ASSERT (SELECT count(*) = 4 AND count(hit) = 4 AND count(*) FILTER (WHERE hit) = 0
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN EXISTS { MATCH p = ()<-[:R]-{1,2}() } AS hit')
        AS t(hit boolean));
    ASSERT (SELECT count(*) = 5 AND bool_and(hit IS NOT DISTINCT FROM (d = 0))
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{0,2}(b) RETURN PATH_LENGTH(p) AS d, EXISTS { MATCH p = (x:S) } AS hit')
        AS t(d int,hit boolean));
    ASSERT (SELECT count(*) = 5 AND bool_and(hit IS NOT DISTINCT FROM (d = 0))
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{0,2}(b) RETURN PATH_LENGTH(p) AS d, EXISTS { MATCH p = ()-[f:R]->{0,0}() } AS hit')
        AS t(d int,hit boolean));

    -- A missing path never joins. A shared variable survives OPTIONAL null extension.
    ASSERT (SELECT count(*) = 1 AND count(hit) = 1 AND count(*) FILTER (WHERE hit) = 0
      FROM gql.request(
        'USE gr OPTIONAL MATCH p = (a:S)-[e:Z]->{1,2}(b) RETURN EXISTS { MATCH p = ()-[f:R]->{1,3}() } AS hit')
        AS t(hit boolean));
    ASSERT (SELECT count(*) = 4 AND bool_and(d = jsonb_array_length(v) AND
                   w IS NOT DISTINCT FROM CASE WHEN v->>0 = '1' THEN v END)
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) OPTIONAL MATCH p = ()-[f:R WHERE f.x<9]->{1,2}() RETURN COLLECT_LIST(e.x) AS v,COLLECT_LIST(f.x) AS w,PATH_LENGTH(p) AS d')
        AS t(v jsonb,w jsonb,d int));
    ASSERT (SELECT count(*) = 4 AND bool_and(hit IS NOT DISTINCT FROM (d = 2))
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN PATH_LENGTH(p) AS d,EXISTS { SELECT PATH_LENGTH(p) AS d FROM CURRENT_GRAPH OPTIONAL MATCH p = ()-[f:Z]->{1,2}() WHERE PATH_LENGTH(p)=2 } AS hit')
        AS t(d int,hit boolean));
    ASSERT (SELECT count(*) = 4 AND count(hit) = 4 AND count(*) FILTER (WHERE hit) = 2
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN EXISTS { MATCH q = ()-[f:R WHERE f.x<9]->{1,2}() WHERE q=p } AS hit')
        AS t(hit boolean));
    ASSERT (SELECT count(*) = 4 AND count(hit) = 4 AND count(*) FILTER (WHERE hit) = 2
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN EXISTS { MATCH (n:T) WHERE EXISTS { MATCH p = ()-[f:R WHERE f.x<9]->{1,2}() } } AS hit')
        AS t(hit boolean));

    -- Apply each page to the complete prefix, before expanding the next MATCH.
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[3]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a) ORDER BY a.i DESC OFFSET 1 LIMIT 1 MATCH (a)-[e:R]->{1,2}(b) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2,3]'::jsonb, '[9,2,3]'::jsonb]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,3}(b) ORDER BY PATH_LENGTH(p) DESC LIMIT 2 MATCH (b:U) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2,3]'::jsonb, '[9,2,3]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,3}(b) ORDER BY COUNT(e.x) DESC LIMIT 2 MATCH (b:U) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2]'::jsonb, '[9,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,3}(b) ORDER BY b.i DESC LIMIT 4 OFFSET 2 LIMIT 2 MATCH (b:T) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2,3]'::jsonb, '[9,2,3]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,3}(b) ORDER BY b.i+1 DESC LIMIT 2 MATCH (b:U) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[9,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) ORDER BY SUM(CAST(e.x AS INT)) DESC LIMIT 1 MATCH (b:T) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT count(*) = 1 AND bool_and(cardinality((v).nodes) = 3 AND cardinality((v).edges) = 2)
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) ORDER BY PATH_LENGTH(p) DESC LIMIT 1 MATCH (b:T) RETURN p AS v')
        AS t(v gql.typed_path_value));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1]'::jsonb, '[9]'::jsonb]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) ORDER BY PATH_LENGTH(p) DESC SKIP 2 LIMIT 2 MATCH p = ()-[:R]->{1}() RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2,3]'::jsonb, '[9,2,3]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a) ORDER BY a.i LIMIT 2 MATCH p = (a)-[e:R]->{1,3}(b) ORDER BY PATH_LENGTH(p) DESC LIMIT 3 MATCH (b:U) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT count(*) = 1 AND bool_and(v IS TRUE AND d IS NULL)
      FROM gql.request(
        'USE gr MATCH (a) OPTIONAL MATCH p = (a)-[e:R]->{1,2}(b) ORDER BY PATH_LENGTH(p) DESC NULLS FIRST LIMIT 1 OPTIONAL MATCH (b)-[f:R]->{1,2}(c) RETURN a.i=4 AS v,PATH_LENGTH(p) AS d')
        AS t(v boolean,d int));
    ASSERT (SELECT count(*) = 1 AND bool_and(d = 1 AND v IS NULL)
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) ORDER BY PATH_LENGTH(p) LIMIT 1 OPTIONAL MATCH p = ()-[f:R]->{2}() RETURN PATH_LENGTH(p) AS d,COLLECT_LIST(f.x) AS v')
        AS t(d int,v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2,3]'::jsonb, '[9,2,3]'::jsonb]
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,3}(b) ORDER BY b.i DESC LIMIT $k MATCH (b:U) RETURN COLLECT_LIST(e.x) AS v',ARRAY[ROW('k',gql.pack_property_scalar(2))::gql.parameter])
        AS t(v jsonb));

    -- Correlated predicates and sort keys must use the binding for the current row.
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[3]'::jsonb] AND min(d) = 2
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) ORDER BY b.i DESC LIMIT 2 MATCH (b)-[f:R]->{1,2}(c) WHERE EXISTS { MATCH p = ()-[h:R WHERE h.x<9]->{2}() } RETURN COLLECT_LIST(f.x) AS v,PATH_LENGTH(p) AS d')
        AS t(v jsonb,d int));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) ORDER BY EXISTS { MATCH p = ()-[f:R WHERE f.x<9]->{2}() } DESC LIMIT 1 MATCH (b:T) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT count(*) = 4 AND count(hit) = 4 AND count(*) FILTER (WHERE hit) = 1 AND bool_and(v = hit)
      FROM gql.request(
        'USE gr MATCH (a) RETURN a.i=1 AS v, EXISTS { MATCH p = (a)-[e:R]->{1,3}(b) ORDER BY PATH_LENGTH(p) DESC OFFSET 1 LIMIT 1 MATCH (b:U) RETURN b.i AS v } AS hit')
        AS t(v boolean,hit boolean));
    ASSERT (SELECT array_agg(d) = ARRAY[2,2]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) WHERE EXISTS { MATCH p = ()-[:R]->{2}() ORDER BY PATH_LENGTH(p) LIMIT 1 MATCH (x:T) RETURN x.i AS v } RETURN PATH_LENGTH(p) AS d')
        AS t(d int));

    -- Fixed paths and typed SELECT input columns share the same identity rules.
    ASSERT (SELECT array_agg(d) = ARRAY[1]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->(b) MATCH p = ()-[f:R WHERE f.x<9]->() RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT count(*) = 2 AND count(v) = 1 AND bool_and(d = 1)
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->(b) OPTIONAL MATCH p = ()-[f:R WHERE f.x<9]->() RETURN PATH_LENGTH(p) AS d,f.x AS v')
        AS t(d int,v gql.property_scalar));
    ASSERT (SELECT array_agg(d) = ARRAY[1]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->(b) ORDER BY e.x LIMIT 1 MATCH p = ()-[f:R WHERE f.x<9]->() RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT count(*) = 4 AND count(hit) = 4 AND count(*) FILTER (WHERE hit) = 2 AND sum(d) FILTER (WHERE hit) = 3
      FROM gql.request(
        'USE gr SELECT PATH_LENGTH(p) AS d,EXISTS{ MATCH p = ()-[f:R WHERE f.x<9]->{1,2}() } AS hit FROM CURRENT_GRAPH { MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN p }')
        AS t(d int,hit boolean));
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[1,2]
      FROM gql.request(
        'USE gr SELECT PATH_LENGTH(p) AS d FROM CURRENT_GRAPH { MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN p } WHERE EXISTS { MATCH p = ()-[f:R WHERE f.x<9]->{1,2}() }')
        AS t(d int));
    ASSERT (SELECT array_agg(d) = ARRAY[1]
      FROM gql.request(
        'USE gr SELECT PATH_LENGTH(p) AS d FROM CURRENT_GRAPH { MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN p } WHERE EXISTS { MATCH p = ()-[f:R WHERE f.x<9]->() }')
        AS t(d int));
    ASSERT (SELECT array_agg(d) = ARRAY[2]
      FROM gql.request(
        'USE gr SELECT PATH_LENGTH(p) AS d FROM CURRENT_GRAPH { MATCH p = (a:S)-[e:R]->{1,2}(b) ORDER BY PATH_LENGTH(p) DESC LIMIT 1 MATCH (b:T) RETURN p }')
        AS t(d int));
    ASSERT (SELECT array_agg(cardinality(e) ORDER BY cardinality(e)) = ARRAY[1,1,2,2]
      FROM gql.request(
        'USE gr SELECT EDGES(p) AS e FROM CURRENT_GRAPH { MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN p }')
        AS t(e gql.typed_edge_value[]));
    ASSERT (SELECT count(*) = 4 AND bool_and(hit IS NOT DISTINCT FROM (d = 2))
      FROM gql.request(
        'USE gr SELECT PATH_LENGTH(p) AS d,EXISTS{ SELECT PATH_LENGTH(p) AS d FROM CURRENT_GRAPH OPTIONAL MATCH p = ()-[f:Z]->{1,2}() WHERE PATH_LENGTH(p)=2 } AS hit FROM CURRENT_GRAPH { MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN p }')
        AS t(d int,hit boolean));
    ASSERT (SELECT count(*) = 1 AND count(hit) = 1 AND count(*) FILTER (WHERE hit) = 0 AND count(d) = 0
      FROM gql.request(
        'USE gr SELECT PATH_LENGTH(p) AS d,EXISTS{ MATCH p = ()-[f:R]->{1,2}() } AS hit FROM CURRENT_GRAPH { OPTIONAL MATCH p = (a:S)-[e:Z]->{1,2}(b) RETURN p }')
        AS t(d int,hit boolean));
    ASSERT (SELECT count(*) = 4 AND count(hit) = 4 AND count(*) FILTER (WHERE hit) = 0
      FROM gql.request(
        'USE gr SELECT PATH_LENGTH(p) AS d,EXISTS{ SELECT 1 AS v FROM gr2 MATCH p = ()-[f:R]->{1,2}() } AS hit FROM CURRENT_GRAPH { MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN p }')
        AS t(d int,hit boolean));
    ASSERT (SELECT count(*) = 4 AND count(hit) = 4 AND count(*) FILTER (WHERE hit) = 0
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN EXISTS { SELECT 1 AS v FROM gr2 MATCH q = ()-[f:R]->{1,2}() WHERE q=p } AS hit')
        AS t(hit boolean));
    ASSERT (SELECT count(*) = 4 AND count(hit) = 4 AND count(*) FILTER (WHERE hit) = 2 AND sum(d) FILTER (WHERE hit) = 3
      FROM gql.request(
        'USE gr SELECT PATH_LENGTH(p) AS d,EXISTS{ MATCH q = ()-[f:R WHERE f.x<9]->{1,2}() WHERE p=q } AS hit FROM CURRENT_GRAPH { MATCH r = (a:S)-[e:R]->{1,2}(b) RETURN r AS p }')
        AS t(d int,hit boolean));
    ASSERT (SELECT count(*) = 4 AND count(hit) = 4 AND count(*) FILTER (WHERE hit) = 0
      FROM gql.request(
        'USE gr SELECT PATH_LENGTH(p) AS d,EXISTS{ SELECT 1 AS v FROM gr2 MATCH q = ()-[f:R]->{1,2}() WHERE q=p } AS hit FROM CURRENT_GRAPH { MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN p }')
        AS t(d int,hit boolean));
    ASSERT (SELECT count(*) = 4 AND count(hit) = 4 AND count(*) FILTER (WHERE hit) = 1 AND sum(d) FILTER (WHERE hit) = 1
      FROM gql.request(
        'USE gr SELECT PATH_LENGTH(p) AS d,EXISTS{ MATCH q = ()-[f:R WHERE f.x<9]->() WHERE p=q } AS hit FROM CURRENT_GRAPH { MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN p }')
        AS t(d int,hit boolean));

    -- Shared paths and expressions can also be read after a second page.
    ASSERT (SELECT array_agg(d) = ARRAY[2]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) WHERE EXISTS { MATCH p = ()-[f:R]->{1,2}() WHERE PATH_LENGTH(p)=2 } ORDER BY b.i LIMIT 1 MATCH p = ()-[g:R]->{1,2}() RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(d) = ARRAY[2]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) ORDER BY EXISTS { MATCH (c) WHERE PATH_LENGTH(p)=2 } DESC LIMIT 1 MATCH p = ()-[f:R]->{1,2}() RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT count(*) = 4 AND count(hit) = 4 AND count(*) FILTER (WHERE hit) = 2
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN EXISTS { OPTIONAL MATCH p = ()-[f:Z]->{1,2}() ORDER BY PATH_LENGTH(p) LIMIT 1 MATCH (x:T) WHERE PATH_LENGTH(p)=2 RETURN TRUE AS v } AS hit')
        AS t(hit boolean));
    ASSERT (SELECT count(*) = 4 AND count(hit) = 4 AND count(*) FILTER (WHERE hit) = 2
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN EXISTS { MATCH p = ANY SHORTEST ()-[f:R]->{1,2}() } AS hit')
        AS t(hit boolean));
    ASSERT (SELECT array_agg(d) = ARRAY[2]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) ORDER BY PATH_LENGTH(p)+1 DESC LIMIT 1 MATCH (b:T) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(d) = ARRAY[2]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) ORDER BY CASE WHEN EXISTS { MATCH p = ()-[:R]->{2}() } THEN 0 ELSE 1 END LIMIT 1 MATCH (b:T) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(d) = ARRAY[1]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) MATCH q = (b)-[f:R]->{1,2}(c) ORDER BY PATH_LENGTH(q) DESC LIMIT 1 MATCH (c:U) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(d) = ARRAY[2]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) MATCH p = ()-[f:R]->{1,2}() ORDER BY PATH_LENGTH(p) DESC LIMIT 1 MATCH (b:T) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(d ORDER BY d) = ARRAY[1,1,2,2]
      FROM gql.request(
        'USE gr SELECT PATH_LENGTH(p) AS d FROM CURRENT_GRAPH { MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN p, p AS q } WHERE p=q')
        AS t(d int));
    ASSERT (SELECT count(*) = 4 AND count(hit) = 4 AND count(*) FILTER (WHERE hit) = 1 AND sum(d) FILTER (WHERE hit) = 1
      FROM gql.request(
        'USE gr SELECT PATH_LENGTH(p) AS d,EXISTS{ MATCH q = ()-[f:R WHERE f.x<9]->() WHERE q=p } AS hit FROM CURRENT_GRAPH { MATCH p = (a:S)-[e:R]->{1,2}(b) RETURN p }')
        AS t(d int,hit boolean));
    ASSERT (SELECT count(*) = 1 AND count(hit) = 1 AND count(*) FILTER (WHERE hit) = 0 AND count(d) = 0
      FROM gql.request(
        'USE gr SELECT PATH_LENGTH(p) AS d,EXISTS{ MATCH q = ()-[f:R WHERE f.x<9]->() WHERE q=p } AS hit FROM CURRENT_GRAPH { OPTIONAL MATCH p = (a:S)-[e:Z]->{1,2}(b) RETURN p }')
        AS t(d int,hit boolean));

    -- IV002 compares alternating node and edge IDs. Include zero hops and NULL extension.
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) ORDER BY p OFFSET 1 LIMIT 1 MATCH (b:T) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT array_agg(d) = ARRAY[0]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{0,2}(b) ORDER BY p LIMIT 1 MATCH (b:S) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[9,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) ORDER BY p DESC LIMIT 1 MATCH (b:T) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));
    ASSERT (SELECT gql._property_frame_to_jsonb(v) = '9'::jsonb
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->(b) ORDER BY p DESC LIMIT 1 MATCH (b:M) RETURN e.x AS v')
        AS t(v gql.property_scalar));
    ASSERT (SELECT array_agg(d) = ARRAY[2,2]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) ORDER BY b DESC LIMIT 2 MATCH (b:T) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT count(*) = 1 AND count(d) = 0
      FROM gql.request(
        'USE gr MATCH (a) OPTIONAL MATCH p = (a)-[e:R]->{1,2}(b) ORDER BY p NULLS FIRST LIMIT 1 MATCH (a:U) RETURN PATH_LENGTH(p) AS d')
        AS t(d int));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1,2]'::jsonb]
      FROM gql.request(
        'USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) ORDER BY p LIMIT 2 MATCH p = ()-[f:R]->{1,2}() ORDER BY p DESC LIMIT 1 MATCH (b:T) RETURN COLLECT_LIST(e.x) AS v')
        AS t(v jsonb));

    -- An empty page stops the suffix, but its own prefix still consumes states.
    ASSERT (SELECT n = 0
      FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) ORDER BY b.i LIMIT 0 MATCH (b)-[f:R]->{1,3}(c) RETURN COUNT(*) AS n GROUP BY ()')
        AS t(n bigint));
    ASSERT (SELECT n = 0
      FROM gql.request(
        'USE gr MATCH (a:S) LIMIT 0 MATCH (a)-[e:R]->{1,2}(b) RETURN COUNT(*) AS n GROUP BY ()',p_max_states=>1)
        AS t(n bigint));
    BEGIN
        PERFORM * FROM gql.request('USE gr MATCH p = (a:S)-[e:R]->{1,2}(b), p = ()-[:R]->() RETURN PATH_LENGTH(p) AS d') AS t(d int);
        RAISE EXCEPTION 'expected duplicate_alias';
    EXCEPTION WHEN duplicate_alias THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.request('USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) ORDER BY 1/(b.i-2) LIMIT 0 MATCH (b:T) RETURN PATH_LENGTH(p) AS d') AS t(d int);
        RAISE EXCEPTION 'expected division_by_zero';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    BEGIN
        PERFORM * FROM gql.request('USE gr MATCH p = (a:S)-[e:R]->{1,2}(b) ORDER BY PATH_LENGTH(p) LIMIT 0 MATCH (x) RETURN x.i AS v',p_max_states=>1) AS t(v gql.property_scalar);
        RAISE EXCEPTION 'expected program_limit_exceeded';
    EXCEPTION WHEN OTHERS THEN
        ASSERT SQLSTATE = '54000', SQLSTATE;
    END;
    ROLLBACK;
    BEGIN
        PERFORM * FROM gql.request('USE gr MATCH (a:S)-[e:R]->{1,3}(b) ORDER BY c.i LIMIT 1 MATCH (b)-[f:R]->{1,2}(c) RETURN c.i AS v') AS t(v gql.property_scalar);
        RAISE EXCEPTION 'expected undefined_column';
    EXCEPTION WHEN undefined_column THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.request('USE gr MATCH (a:S)-[e:R]->{1,2}(b) ORDER BY PATH_LENGTH(q) LIMIT 1 MATCH q = (b)-[f:R]->{1,2}(c) RETURN c.i AS v') AS t(v gql.property_scalar);
        RAISE EXCEPTION 'expected undefined_column';
    EXCEPTION WHEN undefined_column THEN NULL;
    END;
    PERFORM gql.request('DROP GRAPH gr2');
    PERFORM gql.request('DROP GRAPH gr');
END $$;

-- §4.8.1. A nonempty result containing UNKNOWN is neither an empty
-- binding table nor an omitted result. Keep the path operand layout
-- separate from the final projection's SQL carriers.
DO $quantified_results$
DECLARE
    q text;
    prefix constant text := 'MATCH (a:N)-[e:E]->{1,2}(b) RETURN ';
    item record;
    observed boolean[];
BEGIN
    PERFORM gql.request('CREATE GRAPH result_paths ANY');
    PERFORM gql.request('SESSION SET GRAPH result_paths');
    PERFORM gql.request('INSERT (a:N)-[:E]->(a),(b:N)-[:E]->(b)');
    COMMIT;
    ASSERT (SELECT count(*)=4 AND count(v)=0 FROM gql.request(prefix||'UNKNOWN AS v') t(v boolean));
    ASSERT (SELECT count(*)=4 AND count(v)=0 FROM gql.request(prefix||'UNKNOWN AS v') t(v jsonb));
    ASSERT (SELECT count(*)=4 AND count(v)=0 AND bool_and(w AND x=1.25 AND y='abc')
        FROM gql.request(prefix||$g$NULL AS v,TRUE AS w,1.25 AS x,'abc' AS y$g$)
        t(v boolean,w boolean,x numeric,y text));
    ASSERT (SELECT count(*)=1 AND count(v)=0 FROM gql.request(
        prefix||'DISTINCT UNKNOWN AS v ORDER BY v') t(v boolean));
    ASSERT (SELECT count(*)=2 AND count(v)=0 FROM gql.request(
        prefix||'UNKNOWN AS v ORDER BY v OFFSET 1 LIMIT 2') t(v boolean));
    ASSERT (SELECT count(*)=2 AND count(v)=0 FROM gql.request(
        'MATCH ANY SHORTEST (a:N)-[e:E]->+(b) RETURN UNKNOWN AS v') t(v boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request(prefix||'UNKNOWN AS v LIMIT 0') t(v boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request(replace(prefix,':N',':Missing')||'1/0=0 AS v') t(v boolean));
    BEGIN
        PERFORM FROM gql.request(prefix||'TRUE AS v LIMIT 0') t(v integer);
        RAISE EXCEPTION 'incompatible carrier on an empty table';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    FOREACH q IN ARRAY ARRAY[
        prefix||'1/0=0 AS v LIMIT 0',
        prefix||'1/0=0 AS v ORDER BY v LIMIT 0',
        prefix||'1/0=0 AS v LIMIT 0 UNION ALL RETURN 1=1 AS v',
        prefix||'1/0=0 AS v LIMIT 0 UNION ALL RETURN TRUE AS v',
        'MATCH ANY SHORTEST (a:N)-[e:E]->+(b) RETURN 1/0=0 AS v LIMIT 0'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) t(v boolean);
            RAISE EXCEPTION 'page skipped result evaluation in %', q;
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    -- §14.2. A streamed left branch still contributes an entire table.
    FOR item IN SELECT * FROM (VALUES
        ('1=1 AS v UNION ALL RETURN TRUE AS v',ARRAY[true,true,true,true,true]),
        ('TRUE AS v UNION ALL RETURN 1=0 AS v',ARRAY[false,true,true,true,true]),
        ('UNKNOWN AS v UNION ALL RETURN TRUE AS v',ARRAY[true,NULL,NULL,NULL,NULL]),
        ('UNKNOWN AS v UNION DISTINCT RETURN TRUE AS v',ARRAY[true,NULL]),
        ('UNKNOWN AS v EXCEPT RETURN TRUE AS v',ARRAY[NULL]::boolean[]),
        ('TRUE AS v EXCEPT ALL RETURN TRUE AS v',ARRAY[true,true,true]),
        ('TRUE AS v INTERSECT ALL RETURN TRUE AS v',ARRAY[true]),
        ('UNKNOWN AS v INTERSECT RETURN TRUE AS v',ARRAY[]::boolean[]),
        ('UNKNOWN AS v OTHERWISE RETURN TRUE AS v',ARRAY[NULL,NULL,NULL,NULL]::boolean[]),
        ('UNKNOWN AS v LIMIT 0 OTHERWISE RETURN TRUE AS v',ARRAY[true])
    ) s(stmt,want) LOOP
        q := prefix||item.stmt;
        SELECT coalesce(array_agg(v ORDER BY v),ARRAY[]::boolean[]) INTO observed
        FROM gql.request(q) AS t(v boolean);
        ASSERT observed IS NOT DISTINCT FROM item.want,q;
    END LOOP;
    ASSERT (SELECT count(*)=3 AND count(v)=1 FROM gql.request(
        'MATCH ANY SHORTEST (a:N)-[e:E]->+(b) RETURN UNKNOWN AS v UNION ALL RETURN TRUE AS v')
        t(v boolean));
    BEGIN
        PERFORM FROM gql.request(prefix||'UNKNOWN AS v UNION ALL RETURN TRUE AS v',p_max_states=>1)
            t(v boolean);
        RAISE EXCEPTION 'a composite path omitted its state budget';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ROLLBACK;
    ASSERT NOT EXISTS (SELECT FROM (SELECT gql.request(prefix||'UNKNOWN AS v SESSION CLOSE')) s);
    PERFORM gql.request('DROP GRAPH result_paths');
END $quantified_results$;
DROP EXTENSION pg_gql;
SELECT 'correlated paths and intermediate MATCH pages checked';
