-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = public, gql;
-- Keep the implicit aggregates over the selected paths in this fixture.
SET pg_gql.legacy_return_grouping = on;
DO $$
DECLARE g text := 'shortest "graph';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g,jsonb_build_object('name',i::text,'visible',i <> 3) ||
        CASE WHEN i = 2 THEN '{"nickname":"two"}'::jsonb ELSE '{}'::jsonb END)
    FROM generate_series(1,6) AS i;
    PERFORM gql.create_edge(g,'1','2','LINK','{"allowed":true,"preferred":true}');
    PERFORM gql.create_edge(g,'1','2','LINK','{"allowed":true}');
    PERFORM gql.create_edge(g,'2','4','LINK','{"allowed":true}');
    PERFORM gql.create_edge(g,'1','3','LINK','{"allowed":true}');
    PERFORM gql.create_edge(g,'3','4','LINK','{"allowed":true}');
    PERFORM gql.create_edge(g,'1','4','DIRECT','{"allowed":true,"visible":false}');
    PERFORM gql.create_edge(g,'2','2','LINK');
    PERFORM gql.create_edge(g,'4','1','LINK');
    PERFORM gql.create_edge(g,'4','5','LINK');
    PERFORM gql.create_edge(g,'3','5','LINK');
    PERFORM gql.compact(g);
END;
$$;
DO $$
DECLARE
    g constant text := 'shortest "graph';
    pattern constant text := 'MATCH ALL SHORTEST WALK p =
        (a)-[e WHERE a.visible = e.allowed AND LABEL(e) = ''LINK'']-{1,2}(b)
        WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN EDGE_IDS(p)';
    mixed constant text := 'MATCH ALL SHORTEST WALK p =
        (a)-[e:LINK WHERE PATH_LENGTH(p) = 2 AND e.allowed = TRUE
                         AND NOT (e.preferred = TRUE AND e.preferred IS NOT NULL)]->{1,2}(b)
        WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN EDGE_IDS(p)';
    seeded constant text := 'MATCH ALL SHORTEST WALK p =
        (a WHERE GRAPH_ID(a) = $`start`)
        -[e:LINK WHERE e.allowed = a.visible AND a:!Blocked AND GRAPH_ID(a) = $`start`]-{1,4}
        (b WHERE GRAPH_ID(b) = $`finish`) RETURN EDGE_IDS(p)';
    cycle constant text := 'MATCH ALL SHORTEST TRAIL p =
        (a)-[e:LINK WHERE a.visible = e.allowed]-{1,4}(a)
        WHERE GRAPH_ID(a) = 1 RETURN EDGE_IDS(p)';
    ids constant jsonb := '{"start":1,"finish":4}';
    chunk boolean;
    bfs boolean;
    budget int;
BEGIN
    PERFORM set_config('pg_gql.enable_shortest_bfs','on',true);
    FOREACH chunk IN ARRAY ARRAY[false,true] LOOP
        PERFORM set_config('pg_gql.enable_chunk_expand',chunk::text,true);
        ASSERT ARRAY(SELECT es::text FROM gql.query(g, pattern, '{}', 3) AS t(es gql.graphid[]) ORDER BY t.es)
            = ARRAY['{7,9}','{8,9}','{10,11}'],
            'each hop compares against the seed, rejecting the shortcut before shortest selection';
        ASSERT ARRAY(SELECT es::text FROM gql.query(g,
            'MATCH ALL SHORTEST WALK p = (a)-[e WHERE PATH_LENGTH(p) = 2 AND e.allowed = b.visible
                AND NOT (e.preferred = TRUE AND e.preferred IS NOT NULL)]-{1,2}(b)
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN EDGE_IDS(p)')
            AS t(es gql.graphid[]) ORDER BY t.es) = ARRAY['{8,9}','{10,11}'],
            'a completed-candidate condition must qualify every hop before shortest selection';
        ASSERT ARRAY(SELECT es::text FROM gql.query(g, mixed, '{}', 2, 5)
            AS t(es gql.graphid[]) ORDER BY t.es) = ARRAY['{8,9}','{10,11}'],
            'available hop conjuncts prune false or unknown extensions despite deferred path metadata';
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(g, mixed, '{}', 2, 4) AS t(es gql.graphid[]);
        RAISE EXCEPTION 'the split hop predicate did not charge all five admitted states';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (4)') > 0;
    END;
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
        'MATCH WALK p = (a)-[e:LINK WHERE e.preferred = TRUE OR PATH_LENGTH(p) = 1]->{1}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2 RETURN EDGE_IDS(p)')
        AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{7}','{8}'],
        'a later-dependent OR must not prune a hop with an unknown local operand';
    BEGIN
        PERFORM FROM gql.query(g, replace(pattern, ']-{', ']->{'), '{}', 3, 6) AS t(es gql.graphid[]);
        RAISE EXCEPTION 'a correlated shortest search did not charge all admitted prefixes';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (6)') > 0;
    END;
    PERFORM set_config('pg_gql.enable_chunk_expand','off',true);
    FOREACH bfs IN ARRAY ARRAY[false,true] LOOP
        PERFORM set_config('pg_gql.enable_shortest_bfs',bfs::text,true);
        budget := CASE WHEN bfs THEN 12 ELSE 88 END;
        ASSERT ARRAY(SELECT es::text FROM gql.query(g, seeded, ids, 3, budget)
            AS t(es gql.graphid[]) ORDER BY t.es) = ARRAY['{7,9}','{8,9}','{10,11}'],
            'seed-dependent BFS and enumeration must agree';
        BEGIN
            PERFORM FROM gql.query(g, seeded, ids, 3, budget - 1) AS t(es gql.graphid[]);
            RAISE EXCEPTION 'seed-dependent search skipped the state limit with BFS=%', bfs;
        EXCEPTION WHEN program_limit_exceeded THEN
            ASSERT strpos(SQLERRM, format('max_states (%s)', budget - 1)) > 0;
        END;
    END LOOP;
    ASSERT (SELECT count(*) FILTER (WHERE cardinality(es) = 2) = 3
                   AND count(*) FILTER (WHERE cardinality(es) = 4) = 21
            FROM gql.query(g, replace(seeded, 'ALL SHORTEST WALK', 'SHORTEST 2 WALK GROUPS'),
                ids, 24, 43) AS t(es gql.graphid[])),
        'both qualifying depths must use the same seed';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g, cycle, '{}', 2, 14) AS t(es gql.graphid[]) ORDER BY t.es)
        = ARRAY['{7,8}','{8,7}'], 'each first-edge branch must keep the original seed';
    ASSERT (SELECT es = '{}'::gql.graphid[] FROM gql.query(g,
        replace(replace(cycle, '{1,4}', '{0,4}'), 'a.visible', 'a.missing'), '{}', 1, 2)
        AS t(es gql.graphid[])), 'a zero-hop path must not evaluate the hop predicate';
    ASSERT ARRAY(SELECT hops FROM gql.query(g,
        'MATCH WALK p = (a)-[e WHERE e.allowed = b.visible]->{0,1}(b)
         WHERE GRAPH_ID(a) = 2 AND GRAPH_ID(b) = 2 RETURN PATH_LENGTH(p)') AS t(hops int))
        = ARRAY[0], 'an unknown hop predicate rejects a real edge but does not test a zero-hop term';
    BEGIN
        PERFORM FROM gql.query(g, replace(pattern, 'a.visible = e.allowed',
            'CAST(a.name AS INTEGER) = 1')) AS t(es gql.graphid[]);
        RAISE EXCEPTION 'a correlated hop bypassed the strict predicate cast restriction';
    EXCEPTION WHEN feature_not_supported THEN
        ASSERT strpos(SQLERRM, 'property CAST in WHERE') > 0;
    END;
END;
$$;
DO $$
DECLARE
    g text := 'shortest "graph';
    paths text[];
    mode text;
    selector text;
    columns text;
    projections text;
    row_count bigint;
BEGIN
    SELECT array_agg(edges::text ORDER BY edges) INTO paths FROM gql.query(g,
        'MATCH ALL SHORTEST WALK p = (a)-[:LINK]->{1,3}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN EDGE_IDS(p)')
        AS t(edges gql.graphid[]);
    ASSERT paths = ARRAY['{7,9}','{8,9}','{10,11}'];
    ASSERT (SELECT (start_node).id = '1' AND (finish).id = '4'
                   AND (start_node).properties->>'name' = '1' AND (finish).properties->>'name' = '4'
                   AND (finish).labels = ARRAY[]::text[] AND visits = 3
            FROM gql.query(g,
                'MATCH ALL SHORTEST WALK (a)-[:LINK]->{1,3}(b)
                 WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN a, b, COUNT(*)')
            AS t(start_node gql.node_value, finish gql.node_value, visits bigint));
    ASSERT (SELECT count(*) = 3 AND bool_and(hops = 2 AND edges = 2 AND allowed = 1) FROM gql.query(g,
        'MATCH ALL SHORTEST WALK (a)-[e:LINK]->{1,3}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN COUNT(e), COUNT(DISTINCT e), COUNT(DISTINCT e.allowed)',
        '{}', 3, 11) AS t(hops bigint, edges bigint, allowed bigint)),
        'BFS must project each tie and count that path''s group';
    ASSERT (SELECT count(*) = 1 AND bool_and(hops = 2 AND nodes[1] = '1' AND nodes[3] = '4')
        FROM gql.query(g,
            'MATCH ANY SHORTEST WALK p = (a)-[:LINK]->{1,2}(b)
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN PATH_LENGTH(p), NODE_IDS(p)',
            '{}',1,10) AS t(hops integer,nodes gql.graphid[]));
    ASSERT (SELECT edges::bigint[] = ARRAY[12]::bigint[] FROM gql.query(g,
        'MATCH ALL SHORTEST WALK p = (a)-[]->{1,3}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN EDGE_IDS(p)')
        AS t(edges gql.graphid[])), 'edge labels must constrain the candidate set';
    SELECT array_agg(edges::text ORDER BY edges) INTO paths FROM gql.query(g,
        'MATCH ALL SHORTEST TRAIL p = (a)<-[:LINK]-{1,3}(b)
         WHERE GRAPH_ID(a) = 4 AND GRAPH_ID(b) = 1 RETURN EDGE_IDS(p)')
        AS t(edges gql.graphid[]);
    ASSERT paths = ARRAY['{9,7}','{9,8}','{11,10}'];
    FOREACH mode IN ARRAY ARRAY['WALK','TRAIL','ACYCLIC'] LOOP
        ASSERT (SELECT count(*) = 3 AND bool_and(hops = 2) FROM gql.query(g,
            'MATCH ALL SHORTEST ' || mode || ' p = (a)-[:LINK]->{1,3}(b)
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN PATH_LENGTH(p)')
            AS t(hops integer));
    END LOOP;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH ALL SHORTEST WALK (a)-[:LINK]->{1,2}() WHERE GRAPH_ID(a) = 1 RETURN a.name')
        AS t(name jsonb)) = 7, 'shortest selection is per endpoint pair, including anonymous ends';
    ASSERT (SELECT count(*) FILTER (WHERE id = '4' AND hops = 2) = 3
                   AND count(*) FILTER (WHERE id IN ('2', '3') AND hops = 1) = 3
                   AND count(*) = 6
            FROM gql.query(g,
                'MATCH ALL SHORTEST WALK p = (a)-[:LINK]->{1,2}(b)
                 WHERE GRAPH_ID(a) = 1 AND (GRAPH_ID(b) = 4 OR PATH_LENGTH(p) = 1)
                 RETURN GRAPH_ID(b), PATH_LENGTH(p)', '{}', 6, 10)
            AS t(id gql.graphid, hops integer)),
        'a destination test in a path-dependent OR cannot eliminate other endpoint pairs';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ALL SHORTEST WALK (a)-[:LINK]->{1,2}(b)
         WHERE GRAPH_ID(a) = 1 AND (b.missing = NULL OR GRAPH_ID(b) = 5)
           AND GRAPH_ID(b) <> 5 RETURN GRAPH_ID(b)', '{}', 1, 10) AS t(id gql.graphid)),
        'early rejection of entire endpoint pairs must retain SQL unknown semantics';
    ASSERT (SELECT count(*) = 3 AND bool_and(hops = 2) FROM gql.query(g,
        'MATCH p = ALL SHORTEST WALK (a WHERE PATH_LENGTH(p) = 2 AND a.name <> b.name)-[]->{1,3}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN PATH_LENGTH(p)') AS t(hops int)),
        'non-local inline conditions must eliminate the one-hop shortcut before selection';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH p = ALL SHORTEST WALK (a)-[]->{1,3}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 AND PATH_LENGTH(p) = 2 AND a.name <> b.name
         RETURN PATH_LENGTH(p)') AS t(hops int)), 'the clause WHERE must reject the shortcut without replacement';
    ASSERT (SELECT count(*) = 3 FROM gql.query(g,
        'MATCH ALL SHORTEST WALK (a)-[:LINK]->{1,3}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 AND a.name <> b.name
           AND GRAPH_ID(a) <> GRAPH_ID(b) RETURN GRAPH_ID(b)') AS t(id gql.graphid)),
        'a clause comparison against a later binding is not a seed restriction';
    ASSERT (SELECT hops = 0 FROM gql.query(g,
        'MATCH p = ALL SHORTEST WALK (a WHERE GRAPH_ID(a) = GRAPH_ID(b))-[]->{0,1}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 1 RETURN PATH_LENGTH(p)') AS t(hops int)),
        'zero-hop candidates must bind both endpoints for a non-local condition';
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH ANY SHORTEST WALK (a)-[:LINK]->{1,2}() WHERE GRAPH_ID(a) = 1 RETURN a.name')
        AS t(name jsonb)) = 4;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH ANY SHORTEST WALK ()-[:LINK]->{1,2}(b) WHERE GRAPH_ID(b) = 4 RETURN b.name')
        AS t(name jsonb)) = 3, 'anonymous starts remain separate endpoint pairs';
    ASSERT (SELECT hops = 0 AND edges = '{}'::gql.graphid[] FROM gql.query(g,
        'MATCH ALL SHORTEST WALK p = (n)-[:LINK]->{0,3}(n)
         WHERE GRAPH_ID(n) = 1 RETURN PATH_LENGTH(p), EDGE_IDS(p)')
        AS t(hops integer,edges gql.graphid[]));
    ASSERT (SELECT count(*) = 3 AND bool_and(hops = 3) FROM gql.query(g,
        'MATCH ALL SHORTEST TRAIL p = (n)-[:LINK]->{1,3}(n)
         WHERE GRAPH_ID(n) = 1 RETURN PATH_LENGTH(p)') AS t(hops integer));
    ASSERT (SELECT count(*) = 2 AND bool_and(hops = 2) FROM gql.query(g,
        'MATCH ALL SHORTEST WALK p = (a)-[:LINK]->{2}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2 RETURN PATH_LENGTH(p)')
        AS t(hops integer)), 'a shorter path outside the quantifier must not suppress a match';
    FOREACH selector IN ARRAY ARRAY['ALL','ANY'] LOOP
        ASSERT (SELECT count(*) = CASE selector WHEN 'ALL' THEN 3 ELSE 1 END
                       AND bool_and(hops = 2)
                FROM gql.query(g,
                    'MATCH ' || selector || ' SHORTEST SIMPLE p =
                     (a WHERE GRAPH_ID(a) = 1)-[:LINK]->{1,3}(b WHERE GRAPH_ID(b) = 4)
                     RETURN PATH_LENGTH(p)') AS t(hops integer));
        ASSERT (SELECT count(*) FROM gql.query(g,
            'MATCH ' || selector || ' SHORTEST WALK p = (a)-[:LINK]->{1,3}(b)
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 AND PATH_LENGTH(p) = 3 RETURN PATH_LENGTH(p)')
            AS t(hops integer)) = 0, 'WHERE must not choose a longer substitute path';
        ASSERT NOT EXISTS (SELECT FROM gql.query(g,
            'MATCH ' || selector || ' SHORTEST WALK p = (a)-[:LINK]->{1,3}(b)
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 AND (PATH_LENGTH(p) = 3 OR b.missing IS NOT NULL)
             RETURN PATH_LENGTH(p)') AS t(hops integer)),
            'Boolean WHERE must not choose a longer substitute path';
        ASSERT NOT EXISTS (SELECT FROM gql.query(g,
            'MATCH ' || selector || ' SHORTEST WALK p =
             (a WHERE GRAPH_ID(a) = 1)-[:LINK]->{1,3}(b WHERE GRAPH_ID(b) = 4)
             WHERE PATH_LENGTH(p) = 3 RETURN PATH_LENGTH(p)') AS t(hops integer)),
            'clause WHERE still follows shortest selection with inline endpoint conditions';
    END LOOP;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH ALL SHORTEST WALK p = (a)-[:LINK]->{1,3}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 AND EDGE_IDS(p) = $ids RETURN EDGE_IDS(p)',
        '{"ids":[7,9]}') AS t(edges gql.graphid[])) = 1;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH ALL SHORTEST ACYCLIC p = (n)-[:LINK]->{1,3}(n) RETURN PATH_LENGTH(p)')
        AS t(hops integer)) = 0;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH ALL SHORTEST WALK (a)-[:LINK]->{1,2}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN DISTINCT GRAPH_ID(b)',
        '{}',1,11) AS t(id gql.graphid)) = 1;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH ALL SHORTEST WALK (a)-[:MISSING]->{1,2}(b) RETURN GRAPH_ID(b)')
        AS t(id gql.graphid)) = 0;
    SELECT string_agg('GRAPH_ID(b)',',') INTO projections FROM generate_series(1,64);
    SELECT string_agg(format('c%s gql.graphid',i),',') INTO columns FROM generate_series(1,64) AS i;
    EXECUTE format('SELECT count(*) FROM gql.query(%L,%L) AS t(%s)',g,
        'MATCH ALL SHORTEST WALK (a)-[:LINK]->{1,2}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN DISTINCT ' || projections,columns)
        INTO row_count;
    ASSERT row_count = 1, 'hidden selector columns must not corrupt a maximum-width result';
    BEGIN
        PERFORM * FROM gql.query(g,
            'MATCH ALL SHORTEST WALK (a)-[:LINK]->{1,2}(b)
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN GRAPH_ID(b)',
            '{}',2,20) AS t(id gql.graphid);
        RAISE EXCEPTION 'shortest ties bypassed max_rows';
    EXCEPTION WHEN program_limit_exceeded THEN
        IF SQLERRM NOT LIKE '%max_rows%' THEN RAISE; END IF;
    END;
    BEGIN
        PERFORM * FROM gql.query(g,
            'MATCH ANY SHORTEST WALK (a)-[:LINK]->{1,2}(b)
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN DISTINCT GRAPH_ID(b)',
            '{}',1,8) AS t(id gql.graphid);
        RAISE EXCEPTION 'shortest selection masked the state limit';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.query(g,
            'MATCH ALL SHORTEST WALK (a)-[:LINK]->{1,2}(b)
             WHERE GRAPH_ID(a) = 1 AND b.missing = NULL RETURN GRAPH_ID(b)',
            '{}',1,9) AS t(id gql.graphid);
        RAISE EXCEPTION 'a null WHERE predicate masked the state limit';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
END;
$$;
DO $$
DECLARE
    g text := 'shortest "graph';
    fixed_path text := ' (a)-[:LINK]->()-[:LINK]->(b)
                        WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4';
    parallel_pair text := 'MATCH ANY SHORTEST (a)-[e:LINK]->(b)
                           WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2';
    selector text;
    chosen gql.graphid;
BEGIN
    FOREACH selector IN ARRAY ARRAY['ALL SHORTEST', 'SHORTEST 1 GROUP', 'SHORTEST 9223372036854775807'] LOOP
        ASSERT (SELECT array_agg(edges::text ORDER BY edges) FROM gql.query(g,
            'MATCH p = ' || selector || fixed_path || ' RETURN EDGE_IDS(p)', '{}',3,1)
            AS t(edges gql.graphid[])) = ARRAY['{7,9}','{8,9}','{10,11}'],
            'all three fixed-length paths tie even though a direct edge exists';
    END LOOP;
    ASSERT (SELECT visits = 1 FROM gql.query(g,
        'MATCH p = SHORTEST 2 PATHS' || fixed_path ||
        ' ORDER BY EDGE_IDS(p) OFFSET 1 LIMIT 2 RETURN COUNT(*)', '{}',1,1) AS t(visits bigint)),
        'an input page must only see the paths chosen by the fixed selector';
    ASSERT (SELECT visits = 2 FROM gql.query(g,
        'MATCH ANY SHORTEST (a)-[:LINK]->() WHERE GRAPH_ID(a) = 1 RETURN COUNT(*)',
        '{}',1,1) AS t(visits bigint)), 'fixed selection partitions by actual anonymous endpoints';
    ASSERT (SELECT visits = 2 FROM gql.query(g,
        'MATCH ANY SHORTEST (a)-[:LINK]-(b)
         WHERE (GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2) OR (GRAPH_ID(a) = 2 AND GRAPH_ID(b) = 1)
         RETURN COUNT(*)', '{}',1,1) AS t(visits bigint)),
        'the two orientations of an endpoint pair must have independent quotas';
    SELECT id INTO STRICT chosen FROM gql.query(g, parallel_pair || ' RETURN GRAPH_ID(e)')
        AS t(id gql.graphid);
    ASSERT chosen IN ('7', '8');
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        parallel_pair || ' AND GRAPH_ID(e) <> $chosen RETURN GRAPH_ID(e)',
        jsonb_build_object('chosen', chosen::bigint))
        AS t(id gql.graphid)), 'clause WHERE must not promote a later fixed tie';
    ASSERT (SELECT id <> chosen AND label = 'LINK' FROM gql.query(g,
        'MATCH ANY SHORTEST (a)-[e WHERE GRAPH_ID(e) <> $chosen]->(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2 RETURN GRAPH_ID(e), LABEL(e)',
        jsonb_build_object('chosen', chosen::bigint))
        AS t(id gql.graphid,label text)), 'inline WHERE must run before fixed selection';
    ASSERT (SELECT edges::text IN ('{7,8}', '{8,7}') FROM gql.query(g,
        'MATCH p = ANY SHORTEST TRAIL (a)-[:LINK]-()-[:LINK]-(a)
         WHERE GRAPH_ID(a) = 1 RETURN EDGE_IDS(p)', '{}',1,1) AS t(edges gql.graphid[])),
        'fixed selection must honor either-direction traversal, TRAIL and a shared endpoint';
    FOREACH selector IN ARRAY ARRAY['SHORTEST 0', 'SHORTEST 0 GROUPS'] LOOP
        ASSERT (SELECT visits = 0 FROM gql.query(g,
            'MATCH ' || selector || fixed_path || ' RETURN COUNT(*)') AS t(visits bigint));
    END LOOP;
    ASSERT (SELECT visits = 6 FROM gql.query(g,
        'MATCH p = ANY SHORTEST (a) WHERE PATH_LENGTH(p) = 0 RETURN COUNT(*)')
        AS t(visits bigint)), 'a fixed node-only match has one zero-length path per node';
END;
$$;
DO $$
DECLARE
    g text := 'shortest "graph';
    q text := 'MATCH p = ALL SHORTEST WALK (a)-[e:LINK]->{1,3}(b)
               WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4';
    bfs text;
    projections text;
    group_keys text;
    aggregate_keys text;
    columns text;
    counts bigint[];
    wide_count bigint;
BEGIN
    FOREACH bfs IN ARRAY ARRAY['on','off'] LOOP
        PERFORM set_config('pg_gql.enable_shortest_bfs',bfs,true);
        ASSERT (SELECT paths = 0 FROM gql.query(g,
            'LIMIT 0 ' || q || ' RETURN COUNT(*)', '{}',1,1) AS t(paths bigint)),
            'an empty initial page must not charge expansion states';
        ASSERT (SELECT paths = 0 FROM gql.query(g,
            'OFFSET 1 OPTIONAL ' || q || ' RETURN COUNT(*)', '{}',1,1) AS t(paths bigint)),
            'nullable path matching cannot seed an empty initial page';
        ASSERT (SELECT paths = 3 FROM gql.query(g,
            'LIMIT 1 ' || q || ' RETURN COUNT(*)') AS t(paths bigint)),
            'a retained initial row must preserve all shortest ties';
        ASSERT (SELECT paths = 3 AND hops = 3 FROM gql.query(g,
            q || ' RETURN COUNT(1) AS path_count, PATH_LENGTH(p) + $step AS hops', '{"step":1}')
            AS t(paths bigint, hops numeric)),
            'singleton scalar projections are independent of the shortest strategy';
        ASSERT NOT EXISTS (SELECT FROM gql.query(g,
            q || ' AND PATH_LENGTH(p) = 3 RETURN 1 / 0 AS answer') AS t(value numeric)),
            'no scalar evaluation for shortest candidates rejected by clause WHERE';
        ASSERT (SELECT paths = 3 AND hops = 2 AND names = 1 AND total_hops = 6 FROM gql.query(g,
            q || ' RETURN DISTINCT COUNT(*) AS path_count, PATH_LENGTH(p) AS hops,
                   COUNT(DISTINCT CAST(b.name AS STRING)), SUM(PATH_LENGTH(p))
                   GROUP BY hops ORDER BY path_count LIMIT $take', '{"take":1}',1)
            AS t(paths bigint,hops int,names bigint,total_hops bigint)),
            'final DISTINCT must not collapse shortest ties before aggregation';
        ASSERT (SELECT count(*) = 3 AND bool_and(paths = 1) FROM gql.query(g,
            q || ' RETURN COUNT(*) GROUP BY EDGE_IDS(p)') AS t(paths bigint)),
            'unprojected edge IDs must distinguish all three shortest ties';
        ASSERT (SELECT count(*) = 3 AND bool_and(paths = 1) FROM gql.query(g,
            q || ' RETURN b.name, COUNT(*) GROUP BY b, e') AS t(name jsonb,paths bigint)),
            'singleton and ordered group bindings are keys in both shortest strategies';
        ASSERT (SELECT paths = 0 FROM gql.query(g,
            q || ' AND PATH_LENGTH(p) = 3 RETURN COUNT(*)') AS t(paths bigint)),
            'aggregate only shortest matches that pass clause WHERE';
        ASSERT (SELECT edges::bigint[] = ARRAY[8,9]::bigint[]
                FROM gql.query(g, q || ' RETURN EDGE_IDS(p) AS edges
                    ORDER BY edges DESCENDING OFFSET 1 LIMIT 1', '{}',1)
                AS t(edges gql.graphid[])), 'page membership after shortest selection';
        ASSERT (SELECT nodes::bigint[] = ARRAY[1,3,4]::bigint[]
                FROM gql.query(g, q || ' RETURN NODE_IDS(p) ORDER BY EDGE_IDS(p) DESC LIMIT 1', '{}',1)
                AS t(nodes gql.graphid[])), 'both shortest strategies must retain edge IDs for a hidden sort key';
        ASSERT (SELECT nodes::bigint[] = ARRAY[1,3,4]::bigint[]
                FROM gql.query(g, q || ' ORDER BY EDGE_IDS(p) DESC LIMIT 1 RETURN NODE_IDS(p)', '{}',1)
                AS t(nodes gql.graphid[])), 'both shortest strategies can take an ordered input page';
        ASSERT (SELECT hops = 2 FROM gql.query(g,
            q || ' OFFSET 2 LIMIT 1 RETURN DISTINCT PATH_LENGTH(p)', '{}',1) AS t(hops int)),
            'input OFFSET must see all shortest ties before DISTINCT';
        ASSERT (SELECT paths = 2 FROM gql.query(g,
            q || ' ORDER BY EDGE_IDS(p) LIMIT 2 RETURN COUNT(*)', '{}',1) AS t(paths bigint)),
            'aggregation sees only the input page, not the whole shortest tie group';
        ASSERT (SELECT nodes::bigint[] = ARRAY[1,2,4]::bigint[] FROM gql.query(g,
            q || ' RETURN NODE_IDS(p) ORDER BY COUNT(*) DESC, NODE_IDS(p) DESC LIMIT 1',
            '{}',1) AS t(nodes gql.graphid[])),
            'the hidden count must retain all shortest ties in each group';
        ASSERT (SELECT nodes::bigint[] = ARRAY[1,3,4]::bigint[] FROM gql.query(g,
            q || ' ORDER BY EDGE_IDS(p) DESC LIMIT 2 RETURN NODE_IDS(p)
                   ORDER BY COUNT(*) DESC, NODE_IDS(p) DESC LIMIT 1', '{}',1) AS t(nodes gql.graphid[])),
            'a hidden aggregate must rank groups from the input page, not from all shortest ties';
        ASSERT (SELECT nodes::bigint[] = ARRAY[1,2,4]::bigint[] FROM gql.query(g,
            'MATCH ALL SHORTEST WALK p = (a)-[e:LINK]->{1,3}(b)
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4
             RETURN NODE_IDS(p) ORDER BY COUNT(DISTINCT e.preferred) DESC, EDGE_IDS(p) DESC LIMIT 1',
            '{}',1) AS t(nodes gql.graphid[])),
            'a hidden horizontal count ranks individual shortest ties, not groups of result rows';
        ASSERT (SELECT paths = 0 FROM gql.query(g,
            q || ' AND PATH_LENGTH(p) = 3 LIMIT 1 RETURN COUNT(*)', '{}',1) AS t(paths bigint)),
            'input paging follows clause WHERE and cannot choose a longer substitute path';
        ASSERT NOT EXISTS (SELECT FROM gql.query(g,
            q || ' RETURN DISTINCT PATH_LENGTH(p) OFFSET 1 LIMIT 1', '{}',1) AS t(hops int)),
            'an offset skips a single distinct row, not each underlying tie';
        BEGIN
            PERFORM FROM gql.query(g, q || ' RETURN PATH_LENGTH(p) ORDER BY EDGE_IDS(p) LIMIT 0',
                '{}',1,1) AS t(hops int);
            RAISE EXCEPTION 'an empty result window bypassed max_states';
        EXCEPTION WHEN program_limit_exceeded THEN
            ASSERT strpos(SQLERRM, 'max_states (1)') > 0;
        END;
    END LOOP;
    SELECT string_agg('COUNT(*)',','), string_agg(
        CASE WHEN i = 64 THEN 'CAST(b.name AS STRING)' ELSE format('CAST(b.k%s AS INTEGER)',i) END,
        ',' ORDER BY i), string_agg(
        CASE WHEN i = 64 THEN 'COUNT(b.name) DESC' ELSE format('MAX(CAST(b.s%s AS INTEGER))',i) END,
        ',' ORDER BY i), string_agg(format('c%s bigint',i),',' ORDER BY i)
    INTO projections, group_keys, aggregate_keys, columns FROM generate_series(1,64) AS i;
    EXECUTE format('SELECT array_agg(c64 ORDER BY c64) FROM gql.query(%L,%L) AS t(%s)',g,
        'MATCH WALK (a)-[:LINK]->{1}(b) WHERE GRAPH_ID(a) = 1 RETURN '
        || projections || ' GROUP BY ' || group_keys,columns) INTO counts;
    ASSERT counts = ARRAY[1,2]::bigint[], 'the 64th hidden key must group a 64-column RETURN';
    EXECUTE format('SELECT c64 FROM gql.query(%L,%L,%L,1) AS t(%s)',g,
        'MATCH WALK (a)-[:LINK]->{1}(b) WHERE GRAPH_ID(a) = 1 ORDER BY '
        || group_keys || ' DESC LIMIT $`size` RETURN ' || projections
        || ' GROUP BY ' || group_keys || ' ORDER BY ' || aggregate_keys || ' LIMIT 1',
        '{"size":3}',columns) INTO wide_count;
    ASSERT wide_count = 2,
        '64 input sort, grouping and aggregate sort keys each fit a 64-column RETURN';
    ASSERT (SELECT hops = 1 AND id = '3' FROM gql.query(g,
        'MATCH WALK p = (a)-[:LINK]->{1,2}(b) WHERE GRAPH_ID(a) = 1
         RETURN DISTINCT PATH_LENGTH(p), GRAPH_ID(b) AS id ORDER BY id DESC OFFSET 2 LIMIT 1',
        '{}',1) AS t(hops int,id gql.graphid)), 'sort keys need not include every DISTINCT column';
    ASSERT (SELECT id = '3' AND name IS NULL FROM gql.query(g,
        'MATCH WALK (a)-[:LINK]->{1}(b) WHERE GRAPH_ID(a) = 1
         RETURN CAST(b.nickname AS STRING), GRAPH_ID(b) AS id
         ORDER BY CAST(b.nickname AS STRING) ASCENDING NULLS FIRST, id ASC LIMIT 1',
        '{}',1) AS t(name text,id gql.graphid));
    ASSERT (SELECT name IS NULL AND visits = 1 AND named = 0 FROM gql.query(g,
        'MATCH WALK (a)-[:LINK]->{1}(b) WHERE GRAPH_ID(a) = 1
         RETURN COUNT(*) AS visits, CAST(b.nickname AS STRING) AS name, COUNT(CAST(b.nickname AS STRING))
         GROUP BY name ORDER BY COUNT(*) DESC OFFSET $`skip` LIMIT 1',
        '{"skip":1}',1) AS t(visits bigint,name text,named bigint)),
        'pagination follows grouping, and COUNT(expression) excludes nulls';
    ASSERT (SELECT visits = 1 FROM gql.query(g,
        'MATCH WALK (a)-[:LINK]->{1}(b) WHERE GRAPH_ID(a) = 1
         RETURN COUNT(*) GROUP BY b.nickname ORDER BY b.nickname NULLS FIRST LIMIT 1',
        '{}',1) AS t(visits bigint)), 'a hidden null group key can determine quantified page membership';
    BEGIN
        PERFORM FROM gql.query(g, q || ' LIMIT 0 RETURN MAX(PATH_LENGTH(p))', '{}',1,1) AS t(n int);
        RAISE EXCEPTION 'an empty input page bypassed max_states';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (1)') > 0;
    END;
    BEGIN
        PERFORM FROM gql.query(g, q || ' RETURN PATH_LENGTH(p) ORDER BY EDGE_IDS(p) LIMIT 2',
            '{}',1) AS t(hops int);
        RAISE EXCEPTION 'a larger GQL LIMIT bypassed max_rows';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_rows (1)') > 0;
    END;
    BEGIN
        PERFORM FROM gql.query(g, q || ' RETURN CAST(b.name AS INTEGER) LIMIT 0') AS t(name int);
        RAISE EXCEPTION 'an empty page masked an invalid cast on selected paths';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH WALK (a)-[e:LINK]->{1}(b) RETURN DISTINCT GRAPH_ID(b) ORDER BY COUNT(e)') AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted an unprojected horizontal sort key with DISTINCT';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH WALK (a)-[e:LINK]->{1}(b) RETURN COUNT(*) ORDER BY COUNT(e)') AS t(n bigint);
        RAISE EXCEPTION 'an ungrouped horizontal count was treated as a vertical sort aggregate';
    EXCEPTION WHEN grouping_error THEN NULL;
    END;
END;
$$;
DO $$
DECLARE
    g text := 'shortest "graph';
    pattern text := ' (a)-[]->{1,3}(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4';
    test_case record;
BEGIN
    FOR test_case IN SELECT * FROM (VALUES
        ('p = ALL SHORTEST WALK PATHS', ARRAY[1,1]),
        ('p = ANY SHORTEST WALK PATH', ARRAY[1]),
        ('p = SHORTEST 3 WALK PATHS', ARRAY[1,1,2]),
        ('p = SHORTEST 2 WALK PATH GROUPS', ARRAY[1,1,2,2]),
        ('p = SHORTEST TRAIL PATH GROUP', ARRAY[1,1]),
        ('REPEATABLE ELEMENTS p = SHORTEST GROUPS', ARRAY[1,1]),
        ('p = SHORTEST 2 PATHS GROUPS WALK', ARRAY[1,1,2,2]),
        ('p = SHORTEST 0 WALK GROUPS', ARRAY[]::int[]),
        ('p = WALK PATH', ARRAY[1,1,2,2])
    ) AS cases(prefix, lengths)
    LOOP
        ASSERT ARRAY(SELECT hops FROM gql.query(g, 'MATCH ' || test_case.prefix ||
            ' (a)-[:LINK]->{1,2}(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2 RETURN PATH_LENGTH(p)')
            AS t(hops int) ORDER BY hops) = test_case.lengths,
            'wrong path lengths for ' || test_case.prefix;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH p = SHORTEST ACYCLIC PATH GROUPS (n WHERE GRAPH_ID(n) = 2)-[:LINK]->{1,2}(n)
         RETURN PATH_LENGTH(p)') AS t(hops int)), 'the suffix must preserve the explicit path mode';
    ASSERT (SELECT hops = 1 FROM gql.query(g,
        'MATCH SHORTEST 1 WALK PATH groups =' || pattern || ' RETURN PATH_LENGTH(groups)')
        AS t(hops int)), 'GROUPS followed by = is still a path variable';
    ASSERT (SELECT array_agg(hops ORDER BY hops) = ARRAY[1,2] FROM gql.query(g,
        'MATCH REPEATABLE ELEMENTS p = SHORTEST 2 PATHS' || pattern || ' RETURN PATH_LENGTH(p)')
        AS t(hops int)), 'the second path may be longer than the first';
    ASSERT (SELECT array_agg(hops ORDER BY hops) = ARRAY[1,2,2,2] FROM gql.query(g,
        'MATCH p = SHORTEST 2 GROUPS WALK' || pattern || ' RETURN PATH_LENGTH(p)')
        AS t(hops int)), 'count groups of lengths, not paths, and retain every tie';
    ASSERT (SELECT array_agg(hops ORDER BY hops) = ARRAY[2,2] FROM gql.query(g,
        'MATCH p = SHORTEST 1 GROUPS WALK ((a)-[:LINK]->{1,2}(b) WHERE PATH_LENGTH(p) = 2)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2 RETURN PATH_LENGTH(p)') AS t(hops int)),
        'a local subpath filter must qualify paths before selecting the first group';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH p = SHORTEST 1 WALK (ACYCLIC (n)-[:LINK]->{1,2}(n))
         WHERE GRAPH_ID(n) = 2 RETURN PATH_LENGTH(p)') AS t(hops int)),
        'a local path mode must rule out cycles before selecting one minimum';
    ASSERT (SELECT array_agg(hops) = ARRAY[2] FROM gql.query(g,
        'MATCH p = SHORTEST 2 WALK' || pattern || ' AND PATH_LENGTH(p) = 2 RETURN PATH_LENGTH(p)')
        AS t(hops int)), 'a rejected direct path consumes one selection';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH p = SHORTEST 2 GROUP WALK' || pattern || ' AND PATH_LENGTH(p) = 3 RETURN PATH_LENGTH(p)')
        AS t(hops int)), 'WHERE cannot substitute a third group for the first two';
    ASSERT (SELECT count(*) FILTER (WHERE id = '2') = 2 AND count(*) FILTER (WHERE id = '4') = 2
        FROM gql.query(g,
            'MATCH SHORTEST 2 WALK (a)-[:LINK]->{1,2}(b) WHERE GRAPH_ID(a) = 1 RETURN GRAPH_ID(b)')
        AS t(id gql.graphid)), 'each endpoint pair has its own path quota';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH p = SHORTEST 0 GROUPS WALK' || pattern || ' RETURN PATH_LENGTH(p)') AS t(hops int));
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH p = SHORTEST 0 WALK' || pattern || ' RETURN PATH_LENGTH(p)',
            '{}', 1, 1) AS t(hops int);
        RAISE EXCEPTION 'a zero selector count bypassed max_states';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (1)') > 0;
    END;
END;
$$;
DO $$
DECLARE
    g text := 'shortest "graph';
    fixed_pair text := ' (a)-[e:LINK]->(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2';
    quantified_pair text := ' (a)-[]->{1,2}(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4';
    chosen gql.graphid;
    chosen_length int;
    test_case record;
    state text;
BEGIN
    ASSERT (SELECT array_agg(hops ORDER BY hops) = ARRAY[1,2,2,2] FROM gql.query(g,
        'MATCH p = ALL WALK PATHS' || quantified_pair || ' RETURN PATH_LENGTH(p)')
        AS t(hops int)), 'explicit ALL does not discard paths of other lengths';
    ASSERT (SELECT count(*) = 2 AND bool_and(hops_a = 1 AND hops_b = 1) FROM gql.query(g,
        'MATCH ALL route = (a)-[:LINK]->(m), q = ALL PATH (m)-[:LINK]->(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(m) = 2 AND GRAPH_ID(b) = 4
         RETURN PATH_LENGTH(route), PATH_LENGTH(q)') AS t(hops_a int,hops_b int)),
        'explicit ALL supports connected patterns and named paths';
    SELECT id INTO STRICT chosen FROM gql.query(g, 'MATCH ANY PATH' || fixed_pair || ' RETURN GRAPH_ID(e)')
        AS t(id gql.graphid);
    ASSERT chosen IN ('7', '8');
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ANY' || fixed_pair || ' AND GRAPH_ID(e) <> $chosen RETURN GRAPH_ID(e)',
        jsonb_build_object('chosen', chosen::bigint)) AS t(id gql.graphid)),
        'a fixed path rejected by WHERE must not be replaced';
    ASSERT (SELECT visits = 0 FROM gql.query(g, 'MATCH ANY 0 (a) RETURN COUNT(*)') AS t(visits bigint));
    ASSERT (SELECT visits = 6 FROM gql.query(g,
        'MATCH ANY 2 PATHS (a)-[:LINK]->{1,2}() WHERE GRAPH_ID(a) = 1 RETURN COUNT(*)')
        AS t(visits bigint)), 'ANY k defaults to WALK and applies separately to actual anonymous ends';
    ASSERT (SELECT array_agg(hops ORDER BY hops) = ARRAY[1,2,2,2] FROM gql.query(g,
        'MATCH p = ANY 9223372036854775807 WALK' || quantified_pair || ' RETURN PATH_LENGTH(p)')
        AS t(hops int)), 'ANY can select different lengths and retains all paths below its quota';
    SELECT hops INTO STRICT chosen_length FROM gql.query(g,
        'MATCH p = ANY WALK' || quantified_pair || ' RETURN PATH_LENGTH(p)') AS t(hops int);
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH p = ANY WALK' || quantified_pair || ' AND PATH_LENGTH(p) <> $chosen RETURN PATH_LENGTH(p)',
        jsonb_build_object('chosen', chosen_length)) AS t(hops int)),
        'quantified ANY must not replace a candidate rejected by a path-dependent WHERE';
    ASSERT (SELECT visits = 2 FROM gql.query(g,
        'MATCH ANY 2 TRAIL (a)-[:LINK]->+(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN COUNT(*)')
        AS t(visits bigint)), 'terminating unbounded enumeration accepts ANY';
    ASSERT (SELECT visits = 2 FROM gql.query(g,
        'MATCH ANY 2 WALK (a)-[:LINK]->+(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN COUNT(*)')
        AS t(visits bigint)), 'a finite ANY quota terminates without edge reuse restrictions';
    ASSERT (SELECT visits = 0 FROM gql.query(g,
        'MATCH (a)-[]->+(b) KEEP ANY 0 RETURN COUNT(*)', '{}', 1, 1)
        AS t(visits bigint)), 'an unbounded ANY 0 does not traverse';
    ASSERT (SELECT array_agg(hops ORDER BY hops) = ARRAY[1,2,2,2] FROM gql.query(g,
        'MATCH p = (a)-[]->{1,2}(b) KEEP SHORTEST 2 WALK PATHS GROUPS
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN PATH_LENGTH(p)') AS t(hops int)),
        'KEEP can select counted length groups using the named path';
    ASSERT (SELECT hops = 1 FROM gql.query(g,
        'MATCH REPEATABLE ELEMENTS p = (a)-[]->+(b) KEEP SHORTEST 1 GROUPS
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN PATH_LENGTH(p)') AS t(hops int)),
        'KEEP can select the minimum length group in an unbounded WALK';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH ANY 0 WALK' || quantified_pair || ' RETURN COUNT(*)',
            '{}',1,1) AS t(visits bigint);
        RAISE EXCEPTION 'ANY 0 bypassed max_states';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (1)') > 0;
    END;
    FOR test_case IN SELECT * FROM (VALUES
        ('MATCH (a) KEEP WHERE GRAPH_ID(a) = 1 RETURN GRAPH_ID(a)', '42601'),
        ('MATCH (a) KEEP TRAIL p = (a) RETURN GRAPH_ID(a)', '42601'),
        ('MATCH ANY -1 (a) RETURN GRAPH_ID(a)', '42601'),
        ('MATCH ANY 1.5 (a) RETURN GRAPH_ID(a)', '42601'),
        ('MATCH ANY 0x8000_0000_0000_0000 (a) RETURN GRAPH_ID(a)', '22003'),
        ('MATCH SHORTEST WALK PATH (a) RETURN GRAPH_ID(a)', '42601'),
        ('MATCH SHORTEST 2.0 WALK GROUPS (a) RETURN GRAPH_ID(a)', '42601'),
        ('MATCH SHORTEST 2 PATHS WALK PATHS (a) RETURN GRAPH_ID(a)', '42601')
    ) AS cases(statement, expected)
    LOOP
        state := '00000';
        BEGIN
            PERFORM FROM gql.query(g, test_case.statement) AS t(id gql.graphid);
        EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE;
        END;
        ASSERT state = test_case.expected,
            format('query %s returned %s, expected %s', test_case.statement, state, test_case.expected);
    END LOOP;
END;
$$;
DO $$
DECLARE
    g text := 'shortest "graph';
    one_path text := 'MATCH p = ANY SHORTEST TRAIL (a:!Blocked)-[:LINK|MISSING]->{1,2}(b:!Blocked)
                      WHERE GRAPH_ID(a) = $`start` AND GRAPH_ID(b) = $`finish` AND a:!% AND b:!%
                      RETURN PATH_LENGTH(p), CAST(b.name AS STRING), ELEMENT_ID(b)';
    layered_walk text := 'MATCH ALL SHORTEST WALK p = (a)-[]->{3,6}(b)
                          WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4';
    distinct_ties text := 'MATCH ALL SHORTEST WALK p = (a)-[:BATCH]->{1,2}(b)
                           WHERE GRAPH_ID(a) = 6 AND GRAPH_ID(b) = 5';
    ids jsonb := '{"start":1,"finish":4}';
    paths text[];
    selector text;
    statement text;
BEGIN
    FOREACH selector IN ARRAY ARRAY['ANY SHORTEST', 'SHORTEST 1'] LOOP
        statement := replace(one_path, 'ANY SHORTEST', selector);
        PERFORM set_config('pg_gql.enable_shortest_bfs','off',true);
        BEGIN
            PERFORM * FROM gql.query(g,statement,ids,1,9) AS t(hops int, name text, id text);
            RAISE EXCEPTION 'the enumerator did not count all prefixes for %', selector;
        EXCEPTION WHEN program_limit_exceeded THEN
            ASSERT strpos(SQLERRM, 'max_states (9)') > 0;
        END;
        PERFORM set_config('pg_gql.enable_shortest_bfs','on',true);
        ASSERT (SELECT hops = 2 AND name = '4' AND id = '4'
                FROM gql.query(g,statement,ids,1,9) AS t(hops int, name text, id text)),
            'BFS must preserve path metadata and typed projections below the exhaustive prefix ceiling';
        BEGIN
            PERFORM * FROM gql.query(g,statement,ids,1,8) AS t(hops int, name text, id text);
            RAISE EXCEPTION 'BFS did not charge for the selected path';
        EXCEPTION WHEN program_limit_exceeded THEN
            ASSERT strpos(SQLERRM, 'max_states (8)') > 0;
        END;
    END LOOP;
    FOREACH selector IN ARRAY ARRAY['ANY 1', 'SHORTEST 2 GROUPS'] LOOP
        BEGIN
            PERFORM * FROM gql.query(g,replace(one_path,'ANY SHORTEST',selector),ids,10,9)
                AS t(hops int, name text, id text);
            RAISE EXCEPTION '% bypassed prefix enumeration', selector;
        EXCEPTION WHEN program_limit_exceeded THEN
            ASSERT strpos(SQLERRM, 'max_states (9)') > 0;
        END;
    END LOOP;
    statement := replace(one_path, 'ANY SHORTEST', 'SHORTEST 2');
    ASSERT (SELECT count(*) = 2 AND bool_and(hops = 2 AND name = '4' AND id = '4')
            FROM gql.query(g,statement,ids,2,10) AS t(hops int, name text, id text)),
        'counted BFS selects only the requested minimum ties at the exact state budget';
    BEGIN
        PERFORM * FROM gql.query(g,statement,ids,2,9) AS t(hops int, name text, id text);
        RAISE EXCEPTION 'counted BFS skipped the second selected-path state charge';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (9)') > 0;
    END;
    ASSERT (SELECT hops FROM gql.query(g,
        'MATCH ANY SHORTEST TRAIL p = (a WHERE GRAPH_ID(a) = $`start`)
         -[:LINK]->{1,2}(b WHERE GRAPH_ID(b) = $`finish`) RETURN PATH_LENGTH(p)',
         ids,1,9) AS t(hops int)) = 2, 'inline ID constraints must also select BFS';
    ASSERT (SELECT hops FROM gql.query(g,
        'MATCH ANY SHORTEST TRAIL p = (a WHERE GRAPH_ID(a) = $`start` AND a.name = ''1'')-[:LINK]->{1,2}(b)
         WHERE GRAPH_ID(b) = $`finish` AND PATH_LENGTH(p) = 2 RETURN PATH_LENGTH(p)',
         ids,1,9) AS t(hops int)) = 2, 'BFS can combine inline and clause constraints';
    ASSERT (SELECT count(*) FILTER (WHERE start_id = '1') = 3
                   AND count(*) FILTER (WHERE start_id = '3') = 1
            FROM gql.query(g,
                'MATCH ALL SHORTEST TRAIL (a WHERE GRAPH_ID(a) = 1 OR GRAPH_ID(a) = 3)
                 -[:LINK]->{1,2}(b WHERE GRAPH_ID(b) = 4) RETURN GRAPH_ID(a)')
            AS t(start_id gql.graphid)), 'a disjunction must not pin the BFS start to one ID';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ANY SHORTEST TRAIL (a WHERE GRAPH_ID(a) = $`start`)-[:LINK]->{1,2}(b WHERE GRAPH_ID(b) = 2)
         WHERE GRAPH_ID(b) = $`finish` RETURN GRAPH_ID(b)', ids) AS t(id gql.graphid)),
        'an inline endpoint cannot replace a conflicting clause predicate';
    SELECT array_agg(edges::text ORDER BY edges) INTO paths FROM gql.query(g,
        'MATCH ALL SHORTEST SIMPLE p = (a WHERE a.name = ''4'')<-[:LINK]-{0,3}(b)
         WHERE GRAPH_ID(a) = 4 AND GRAPH_ID(b) = 1 AND b.name = ''1''
           AND NODE_IDS(p) <> $excluded RETURN EDGE_IDS(p)',
         '{"excluded":[4,3,1]}') AS t(edges gql.graphid[]);
    ASSERT paths = ARRAY['{9,7}','{9,8}'], 'BFS must filter only after retaining minimum ties';
    ASSERT (SELECT edges = ARRAY['14']::gql.graphid[] FROM gql.query(g,
        'MATCH ALL SHORTEST ACYCLIC p = (a)-[:LINK]-{1,3}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN EDGE_IDS(p)')
        AS t(edges gql.graphid[])), 'BFS must traverse either direction';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ALL SHORTEST WALK p = (a)-[]->{1,3}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 AND PATH_LENGTH(p) = 2
         RETURN PATH_LENGTH(p)') AS t(hops int)),
        'BFS must not search beyond a rejected shorter path';
    ASSERT (SELECT count(*) = 3 AND bool_and(hops = 2) FROM gql.query(g,
        'MATCH ALL SHORTEST TRAIL p = (a)-[]->{2,3}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN PATH_LENGTH(p)') AS t(hops int)),
        'a raised lower bound must still allow longer TRAILs after a shorter match';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ANY SHORTEST ACYCLIC p = (a)-[:LINK]->{2,3}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 6 RETURN PATH_LENGTH(p)', '{}',1,10) AS t(hops int)),
        'a bounded BFS miss must not fall back to prefix enumeration';
    ASSERT (SELECT bool_and(hops = 3) AND array_agg(edges::text ORDER BY edges) =
                    ARRAY['{7,13,9}','{8,13,9}','{12,14,12}']
            FROM gql.query(g,layered_walk || ' RETURN PATH_LENGTH(p), EDGE_IDS(p)','{}',3,22)
            AS t(hops int,edges gql.graphid[])),
        'WALK must revisit vertices at a new depth and retain all minimum ties within the bounds';
    ASSERT (SELECT array_agg(edges::text ORDER BY edges) = ARRAY['{7,13,9}','{8,13,9}']
            FROM gql.query(g,
                'MATCH DIFFERENT EDGES p = ALL SHORTEST (a)-[]->{3,6}(b)
                 WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN EDGE_IDS(p)') AS t(edges gql.graphid[])),
        'a raised lower bound needs edge history even without an explicit path mode';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        layered_walk || ' AND PATH_LENGTH(p) = 4 RETURN PATH_LENGTH(p)', '{}',3,22) AS t(hops int)),
        'WHERE must not replace the first eligible layer with a longer WALK';

    PERFORM gql.create_edge(g,'6','2','BATCH') FROM generate_series(1,12);
    PERFORM gql.create_edge(g,'2','5','BATCH') FROM generate_series(1,12);
    ASSERT (SELECT count(*) = 144 AND count(DISTINCT edges) = 144
                   AND bool_and(nodes = ARRAY['6','2','5']::gql.graphid[])
            FROM gql.query(g,
                'MATCH ALL SHORTEST WALK p = (a)-[:BATCH]->{1,2}(b)
                 WHERE GRAPH_ID(a) = 6 AND GRAPH_ID(b) = 5
                 RETURN NODE_IDS(p), EDGE_IDS(p)', '{}', 144, 169)
            AS t(nodes gql.graphid[], edges gql.graphid[])),
        'parallel-edge alternatives must survive reconstruction across projection batches';
    ASSERT (SELECT count(*) = 144 AND bool_and(hops = 2)
        FROM gql.query(g, distinct_ties || ' RETURN PATH_LENGTH(p)', '{}', 144, 169) AS t(hops int)),
        'omitting path IDs preserves all parallel-edge alternatives across projection batches';
    ASSERT (SELECT n = 16 FROM gql.query(g,
        distinct_ties || ' OFFSET 128 RETURN COUNT(*)', '{}', 1, 169) AS t(n bigint)),
        'input paging and grouping still see the multiplicity across batches';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        distinct_ties || ' AND PATH_LENGTH(p) = 1 RETURN PATH_LENGTH(p)', '{}', 1, 169) AS t(hops int)),
        'a common filter can reject every selected row in a scalar batch';
    BEGIN
        PERFORM FROM gql.query(g,
            distinct_ties || ' AND PATH_LENGTH(p) = 1 RETURN PATH_LENGTH(p)', '{}', 1, 168) AS t(hops int);
        RAISE EXCEPTION 'scalar projection did not charge each path before filtering';
    EXCEPTION WHEN program_limit_exceeded THEN
        IF SQLERRM NOT LIKE '%max_states%' THEN RAISE; END IF;
    END;
    ASSERT (SELECT hops = 2 AND name = '"5"'::jsonb FROM gql.query(g,
        distinct_ties || ' RETURN DISTINCT PATH_LENGTH(p), b.name',
        '{}', 1, 169) AS t(hops int,name jsonb)),
        '144 indistinguishable ties yield one row at the exact BFS budget';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        distinct_ties || ' AND PATH_LENGTH(p) = 1 RETURN DISTINCT b.name',
        '{}', 1, 169) AS t(name jsonb)),
        'a common post-selection filter can reject all counted ties';
    BEGIN
        PERFORM * FROM gql.query(g,
            distinct_ties || ' AND PATH_LENGTH(p) = 1 RETURN DISTINCT b.name',
            '{}', 1, 168) AS t(name jsonb);
        RAISE EXCEPTION 'counted ties must be charged before WHERE and DISTINCT';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT hops = 2 FROM gql.query(g,
        'MATCH ALL SHORTEST WALK p = (a)<-[:LINK]-{1,2}(b)
         WHERE GRAPH_ID(a) = 4 AND GRAPH_ID(b) = 1 AND NODE_IDS(p) = $route
         RETURN DISTINCT PATH_LENGTH(p)', '{"route":[4,3,1]}', 1, 100) AS t(hops int)),
        'a path-dependent WHERE prevents counting alone even when RETURN is scalar';

    statement := replace(distinct_ties, 'ALL SHORTEST', 'SHORTEST 130');
    ASSERT (SELECT count(*) = 130 AND count(DISTINCT es) = 130
            FROM gql.query(g, statement || ' RETURN EDGE_IDS(p)', '{}', 130, 155) AS t(es gql.graphid[])),
        'a counted quota can stop reconstruction within a later projection batch';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        statement || ' AND PATH_LENGTH(p) = 1 RETURN DISTINCT b.name', '{}', 1, 155) AS t(name jsonb)),
        'a post-selection filter must not refill the counted quota';
    BEGIN
        PERFORM * FROM gql.query(g, statement || ' RETURN DISTINCT b.name', '{}', 1, 154) AS t(name jsonb);
        RAISE EXCEPTION 'DISTINCT bypassed the selected quota charge';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    PERFORM gql.create_edge(g, '6', '5', 'BATCH');
    statement := replace(distinct_ties, 'ALL SHORTEST', 'SHORTEST 2');
    ASSERT ARRAY(SELECT hops FROM gql.query(g, statement || ' RETURN PATH_LENGTH(p)', '{}', 2, 28)
        AS t(hops int) ORDER BY hops) = ARRAY[1,2],
        'WALK takes only enough of the next layer to fill its quota, at 1 + 25 + 2 states';
    ASSERT (SELECT count(*) = 1 AND bool_and(cardinality(es) = 2)
        FROM gql.query(g, statement || ' AND PATH_LENGTH(p) = 2 RETURN EDGE_IDS(p)', '{}', 1, 28)
             AS t(es gql.graphid[])),
        'a rejected shorter path must not refill the final layer quota';
    BEGIN
        PERFORM FROM gql.query(g, statement || ' AND PATH_LENGTH(p) = 2 RETURN DISTINCT b.name',
            '{}', 1, 27) AS t(name jsonb);
        RAISE EXCEPTION 'counted layers must charge selected paths before WHERE and DISTINCT';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    statement := replace(statement, 'WALK', 'TRAIL');
    ASSERT ARRAY(SELECT hops FROM gql.query(g, statement || ' RETURN PATH_LENGTH(p)', '{}', 2, 172)
        AS t(hops int) ORDER BY hops) = ARRAY[1,2],
        'TRAIL still falls back without emitting the insufficient minimum layer';
    BEGIN
        PERFORM * FROM gql.query(g, statement || ' RETURN PATH_LENGTH(p)', '{}', 2, 171) AS t(hops int);
        RAISE EXCEPTION 'fallback discarded the counted probe state charges';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    statement := replace(distinct_ties, 'ALL SHORTEST', 'SHORTEST 9223372036854775807');
    ASSERT (SELECT n = 145 FROM gql.query(g, statement || ' RETURN COUNT(*)', '{}', 1, 158) AS t(n bigint)),
        'an oversized quota enumerates directly rather than charging an impossible BFS probe';
END;
$$;
-- A counted shortest TRAIL must replan when the first layer cannot
-- fill its quota. Check a failing budget and a successful retry in the
-- same session. The rows must use the new projection for both layers.
-- §4.6.2 D5. End the transaction outside each exception block before the next procedure.
DO $stack_fallback$
DECLARE
    q text := 'MATCH SHORTEST 2 TRAIL p = (a)-[:BATCH]->{1,2}(b)
               WHERE GRAPH_ID(a)=6 AND GRAPH_ID(b)=5 RETURN PATH_LENGTH(p) AS hops';
BEGIN
    PERFORM gql.request('SESSION SET GRAPH ' || quote_ident('shortest "graph') ||
                        ' SESSION SET VALUE $saved = 42');
    BEGIN
        PERFORM FROM gql.request(q,'{}',2,171) AS t(hops integer);
        RAISE EXCEPTION 'the fallback lost the probe budget';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT SQLERRM LIKE '%max_states%',SQLERRM;
    END;
    ROLLBACK;
    ASSERT ARRAY(SELECT hops FROM gql.request(q,'{}',2,172) AS t(hops integer)
                 ORDER BY hops) = ARRAY[1,2];
    ASSERT (SELECT v=42 FROM gql.request('RETURN $saved AS v') AS t(v numeric));
    PERFORM gql.request('SESSION CLOSE');
END $stack_fallback$;
DO $$
DECLARE
    first_edge gql.graphid;
    second_edge gql.graphid;
    shortcut gql.graphid;
    hops integer;
BEGIN
    first_edge := gql.create_edge('shortest "graph','1','2','SNAP');
    second_edge := gql.create_edge('shortest "graph','2','4','SNAP');
    WITH made AS MATERIALIZED (
        SELECT gql.create_edge('shortest "graph','1','4','SNAP') AS id
    )
    SELECT t.hops, made.id INTO hops, shortcut FROM made CROSS JOIN LATERAL
        gql.query('shortest "graph',
            'MATCH ALL SHORTEST WALK p = (a)-[:SNAP]->{1,2}(b)
             WHERE GRAPH_ID(a) = $`start` AND GRAPH_ID(b) = 4 RETURN PATH_LENGTH(p)',
            jsonb_build_object('start',1,'dependency',made.id::bigint)) AS t(hops integer);
    ASSERT hops = 2, 'shortest selection must use the caller statement snapshot';
    ASSERT (SELECT value FROM gql.query('shortest "graph',
        'MATCH ALL SHORTEST WALK p = (a)-[:SNAP]->{1,2}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN PATH_LENGTH(p)') AS t(value integer)) = 1;
    PERFORM gql.delete_edge('shortest "graph',first_edge);
    PERFORM gql.delete_edge('shortest "graph',second_edge);
    PERFORM gql.delete_edge('shortest "graph',shortcut);
END;
$$;
DO $$
BEGIN
    PERFORM gql.set_properties('shortest "graph','6',
        jsonb_build_object('payload',repeat(md5('shortest'),64)));
    PERFORM gql.create_edge('shortest "graph','6','6','SPILL');
    PERFORM gql.create_edge('shortest "graph','6','6','SPILL');
END;
$$;
DO $$
DECLARE
    g text := 'shortest "graph';
    groups text := 'MATCH SHORTEST 3 WALK GROUPS p = (n)-[:SPILL]-{0,10}(n) WHERE GRAPH_ID(n) = 6';
    projection text := ' RETURN PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p)';
    counted text := replace(groups, 'SHORTEST 3 WALK GROUPS', 'SHORTEST 4 WALK') ||
        ' RETURN DISTINCT PATH_LENGTH(p)';
    expected text[];
BEGIN
    PERFORM set_config('pg_gql.enable_shortest_bfs','off',true);
    SELECT array_agg(edges::text ORDER BY hops, edges) INTO expected
    FROM gql.query(g, groups || projection, '{}', 7, 2047)
         AS t(hops int,nodes gql.graphid[],edges gql.graphid[]);
    PERFORM set_config('pg_gql.enable_shortest_bfs','on',true);
    ASSERT (SELECT count(*) = 7 AND array_agg(hops ORDER BY hops) = ARRAY[0,1,1,2,2,2,2]
        AND array_agg(edges::text ORDER BY hops, edges) = expected
        AND bool_and(cardinality(edges) = hops AND nodes = array_fill('6'::gql.graphid,ARRAY[hops + 1]))
        FROM gql.query(g, groups || projection, '{}', 7, 12)
             AS t(hops int,nodes gql.graphid[],edges gql.graphid[])),
        'the first three layers include the seed and every distinct edge sequence, at 1 + 4 + 7 states';
    -- One slot remains when the last layer offers four witnesses.
    -- Charge only that slot but count it even under DISTINCT.
    ASSERT ARRAY(SELECT hops FROM gql.query(g, counted, '{}', 3, 9)
                 AS t(hops int) ORDER BY hops) = ARRAY[0,1,2];
    BEGIN
        PERFORM FROM gql.query(g, counted, '{}', 3, 8) AS t(hops int);
        RAISE EXCEPTION 'DISTINCT failed to charge the remaining selected witness';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (8)') > 0;
    END;
    ASSERT ARRAY(SELECT hops FROM gql.query(g, groups ||
            ' AND PATH_LENGTH(p) <> 0 RETURN DISTINCT PATH_LENGTH(p)', '{}', 2, 12)
            AS t(hops int) ORDER BY hops) = ARRAY[1,2],
        'WHERE does not refill the zero-hop group and DISTINCT does not merge lengths';
    BEGIN
        PERFORM FROM gql.query(g, groups || ' AND PATH_LENGTH(p) <> 0 RETURN DISTINCT PATH_LENGTH(p)',
            '{}', 2, 11) AS t(hops int);
        RAISE EXCEPTION 'a rejected group or DISTINCT bypassed the selected path charges';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT ARRAY(SELECT visits FROM gql.query(g,
            replace(replace(groups, 'SHORTEST 3', 'SHORTEST 2'), '{0,10}', '{7,10}') ||
            ' RETURN PATH_LENGTH(p) AS hops, COUNT(DISTINCT p) AS visits GROUP BY hops ORDER BY hops',
            '{}', 2, 401) AS t(hops int,visits bigint)) = ARRAY[128,256]::bigint[],
        'all ties survive the lower bound and grouping across multiple projection batches';
    ASSERT ARRAY(SELECT edges::text FROM gql.query(g,
            'MATCH SHORTEST 9223372036854775807 GROUPS p = (a)-[:DIRECT]-{0,3}(b)
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN EDGE_IDS(p)', '{}', 2, 6)
            AS t(edges gql.graphid[]) ORDER BY cardinality(edges)) = ARRAY['{12}','{12,12,12}'],
        'skip empty depths and return fewer groups than requested at the hop bound';
    ASSERT (SELECT array_agg(hops ORDER BY hops) = ARRAY[0,1,1,2]
        AND bool_and(cardinality((path).edges) = hops AND cardinality((path).nodes) = hops + 1)
        FROM gql.query(g, replace(groups, 'SHORTEST 3 WALK GROUPS', 'SHORTEST 4 WALK') ||
            ' RETURN PATH_LENGTH(p), p', '{}', 4, 9) AS t(hops int,path gql.path_value)),
        'count the zero-hop path and reconstruct later typed paths with each depth''s edge array';
    ASSERT ARRAY(SELECT hops FROM gql.query(g,
            'MATCH SHORTEST 3 WALK p = (a)-[:DIRECT]-{0,3}(b)
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN PATH_LENGTH(p)', '{}', 2, 6)
            AS t(hops int) ORDER BY hops) = ARRAY[1,3],
        'return an unfilled path quota when the last eligible depth reaches the hop bound';
END;
$$;
DO $$
DECLARE
    g text := 'shortest "graph';
    zero_path text := 'MATCH ALL SHORTEST WALK p = (n)-[:SPILL]->{0,64}(n)
                       WHERE GRAPH_ID(n) = 6 RETURN PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p)';
    layered_walk text := 'MATCH ANY SHORTEST WALK p = (n)<-[:SPILL]-{10,12}(n)
                          WHERE GRAPH_ID(n) = 6 RETURN PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p)';
    bounded_trail text := 'MATCH ANY SHORTEST TRAIL p = (n WHERE n.payload IS NOT NULL)
                           <-[e:SPILL WHERE e.rejected IS NULL]-{2}(n)
                           WHERE GRAPH_ID(n) = $id RETURN PATH_LENGTH(p), EDGE_IDS(p), CAST(n.payload AS STRING)';
    trail text;
    shared_trail text := 'MATCH ALL SHORTEST TRAIL p = (a WHERE GRAPH_ID(a) = $id)
                          <-[e:SPILL WHERE e.rejected IS NULL]-{2}
                          (b WHERE GRAPH_ID(b) = $id AND b.payload IS NOT NULL)
                          RETURN NODE_IDS(p), EDGE_IDS(p), b.payload';
    selector text;
    statement text;
    expected int;
BEGIN
    PERFORM set_config('pg_gql.enable_shortest_bfs','off',true);
    BEGIN
        PERFORM * FROM gql.query(g,zero_path,'{}',1,2) AS t(hops int,nodes gql.graphid[],edges gql.graphid[]);
        RAISE EXCEPTION 'the enumerator skipped positive-length prefixes';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.query(g,layered_walk,'{}',1,8190) AS t(hops int,nodes gql.graphid[],edges gql.graphid[]);
        RAISE EXCEPTION 'the enumerator skipped WALK prefixes';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT hops FROM gql.query(g,layered_walk,'{}',1,8191)
            AS t(hops int,nodes gql.graphid[],edges gql.graphid[])) = 10;
    ASSERT (SELECT hops = 2 AND edges[1] <> edges[2]
            FROM gql.query(g,bounded_trail,'{"id":6}',1,5) AS t(hops int,edges gql.graphid[],payload text)),
        'direct enumeration must complete within five prefixes';
    ASSERT (SELECT count(*) = 2 AND count(DISTINCT edges) = 2
                   AND bool_and(edges[1] <> edges[2] AND nodes = ARRAY['6','6','6']::gql.graphid[]
                                AND payload = to_jsonb(repeat(md5('shortest'),64)))
            FROM gql.query(g,shared_trail,'{"id":6}',2,5) AS t(nodes gql.graphid[],edges gql.graphid[],payload jsonb)),
        'sharing neighbors must retain each prefix history, tie and endpoint projection';
    BEGIN
        PERFORM * FROM gql.query(g,shared_trail,'{"id":6}',2,4) AS t(nodes gql.graphid[],edges gql.graphid[],payload jsonb);
        RAISE EXCEPTION 'sharing neighbors reduced the exhaustive prefix budget';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT count(*) = 2 AND bool_and(hops = 1) FROM gql.query(g,
            'MATCH ALL SHORTEST SIMPLE p = (n)-[:SPILL]->{1,4}(n)
             WHERE GRAPH_ID(n) = 6 RETURN PATH_LENGTH(p)', '{}',2,3) AS t(hops int)),
        'a SIMPLE cycle must not expand after returning to the start';
    PERFORM set_config('pg_gql.enable_shortest_bfs','on',true);
    ASSERT (SELECT hops = 10 AND nodes = array_fill('6'::gql.graphid,ARRAY[11])
                   AND cardinality(edges) = 10
            FROM gql.query(g,layered_walk,'{}',1,22) AS t(hops int,nodes gql.graphid[],edges gql.graphid[])),
        'layered WALK must expand each vertex once per depth instead of enumerating prefixes';
    BEGIN
        PERFORM * FROM gql.query(g,layered_walk,'{}',1,21) AS t(hops int,nodes gql.graphid[],edges gql.graphid[]);
        RAISE EXCEPTION 'layered WALK did not charge for the selected path';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT hops = 64 AND nodes = array_fill('6'::gql.graphid,ARRAY[65]) AND cardinality(edges) = 64
            FROM gql.query(g,replace(layered_walk,'{10,12}','{64}'),'{}',1,130)
            AS t(hops int,nodes gql.graphid[],edges gql.graphid[])), 'the maximum supported hop bound must work';
    BEGIN
        PERFORM * FROM gql.query(g,
            'MATCH ALL SHORTEST WALK p = (n)<-[:SPILL]-{64}(n)
             WHERE GRAPH_ID(n) = 6 RETURN DISTINCT PATH_LENGTH(p)', '{}', 1, 130) AS t(hops int);
        RAISE EXCEPTION '2^64 selected ties must exceed the state bound without count overflow';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ALL SHORTEST WALK p = (a)<-[:SPILL]-{64}(b)
         WHERE GRAPH_ID(a) = 6 AND GRAPH_ID(b) = 5 RETURN DISTINCT PATH_LENGTH(p)',
        '{}', 1, 129) AS t(hops int)),
        'a saturated count at a nonselected vertex must not consume the state budget';
    FOREACH selector IN ARRAY ARRAY['ANY SHORTEST', 'SHORTEST 1', 'SHORTEST 1 GROUPS'] LOOP
        expected := CASE WHEN selector = 'SHORTEST 1 GROUPS' THEN 2 ELSE 1 END;
        FOREACH trail IN ARRAY ARRAY[bounded_trail, replace(bounded_trail,'{2}','{2,}')] LOOP
            statement := replace(trail, 'ANY SHORTEST', selector);
            ASSERT (SELECT count(*) = expected AND count(DISTINCT edges) = expected
                           AND bool_and(hops = 2 AND edges[1] <> edges[2] AND payload = repeat(md5('shortest'),64))
                    FROM gql.query(g,statement,'{"id":6}',expected,8) AS t(hops int,edges gql.graphid[],payload text)),
                'a below-minimum self-loop must fall back, preserving typed properties and edge uniqueness';
            BEGIN
                PERFORM * FROM gql.query(g,statement,'{"id":6}',expected,7) AS t(hops int,edges gql.graphid[],payload text);
                RAISE EXCEPTION 'BFS and fallback did not share the state budget for %', selector;
            EXCEPTION WHEN program_limit_exceeded THEN
                ASSERT strpos(SQLERRM, 'max_states (7)') > 0;
            END;
        END LOOP;
    END LOOP;
    ASSERT (SELECT hops = 0 AND nodes = ARRAY['6']::gql.graphid[] AND edges = '{}'::gql.graphid[]
            FROM gql.query(g,zero_path,'{}',1,2) AS t(hops int,nodes gql.graphid[],edges gql.graphid[])),
        'a fixed reused endpoint must select the seed without expanding cycles';
    BEGIN
        PERFORM * FROM gql.query(g,zero_path,'{}',1,1) AS t(hops int,nodes gql.graphid[],edges gql.graphid[]);
        RAISE EXCEPTION 'BFS did not charge for the zero-hop path';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT a = b AND a = to_jsonb(repeat(md5('shortest'),64)) AND edges = '{}'::gql.graphid[]
            FROM gql.query(g,
                'MATCH ANY SHORTEST SIMPLE p =
                 (a WHERE GRAPH_ID(a) = 6)-[e:SPILL WHERE e.allowed = $allowed]->{0}
                 (b WHERE GRAPH_ID(b) = 6 AND b.payload IS NOT NULL)
                 RETURN a.payload, b.payload, EDGE_IDS(p)', '{"allowed":true}',1,2)
            AS t(a jsonb,b jsonb,edges gql.graphid[])),
        'a zero-hop path must honor both node patterns without requiring a matching edge';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ALL SHORTEST WALK (a WHERE GRAPH_ID(a) = 6)
         -[:SPILL]->{0,64}(b WHERE GRAPH_ID(b) = 6 AND b.payload IS NULL) RETURN GRAPH_ID(b)',
         '{}',1,2) AS t(id gql.graphid)), 'a rejected end node pattern must not admit the seed';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ANY SHORTEST TRAIL p = (a WHERE GRAPH_ID(a) = 6)-[:SPILL]->{0,64}(b WHERE GRAPH_ID(b) = 6)
         WHERE PATH_LENGTH(p) = 1 RETURN PATH_LENGTH(p)', '{}',1,2) AS t(hops int)),
        'a positive-length cycle cannot replace a zero-hop path rejected by clause WHERE';
    ASSERT ARRAY(SELECT hops FROM gql.query(g,
        'MATCH SHORTEST 2 TRAIL p = (n WHERE GRAPH_ID(n) = 6)-[:SPILL]->{0,1}(n)
         RETURN PATH_LENGTH(p)', '{}', 2) AS t(hops int) ORDER BY hops) = ARRAY[0,1],
        'the counted zero-hop layer must fall back when a longer cycle can fill its quota';
END;
$$;
DO $$
DECLARE
    g constant text := 'unbounded_bfs';
    pattern constant text := 'MATCH ALL SHORTEST TRAIL p = (a)-[:LONG]->+(b)
        WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 71 RETURN PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p)';
    cycle constant text := 'MATCH SHORTEST WALK GROUPS p = (n)-[e:CYCLE WHERE e.allowed = TRUE]-+(n)
        WHERE GRAPH_ID(n) = 1';
    miss constant text := 'MATCH ANY SHORTEST WALK (a)-[:CYCLE]->+(b)
        WHERE GRAPH_ID(a) = $`start` AND GRAPH_ID(b) = $`finish` RETURN GRAPH_ID(b)';
    path_nodes gql.graphid[] := '{}';
    path_prefix gql.graphid[] := '{}';
    final_edges gql.graphid[] := '{}';
    turn gql.graphid;
    bfs boolean;
    budget int;
BEGIN
    PERFORM gql.create_graph(g);
    FOR i IN 1..72 LOOP
        path_nodes := array_append(path_nodes, gql.create_node(g));
    END LOOP;
    FOR i IN 1..69 LOOP
        path_prefix := array_append(path_prefix, gql.create_edge(g, path_nodes[i], path_nodes[i + 1], 'LONG'));
    END LOOP;
    FOR i IN 1..130 LOOP
        final_edges := array_append(final_edges, gql.create_edge(g, path_nodes[70], path_nodes[71], 'LONG'));
    END LOOP;
    PERFORM gql.create_edge(g, path_nodes[71], path_nodes[72], 'LONG') FROM generate_series(1,2);
    FOREACH bfs IN ARRAY ARRAY[false, true] LOOP
        PERFORM set_config('pg_gql.enable_shortest_bfs',bfs::text,true);
        budget := CASE WHEN bfs THEN 330 ELSE 460 END;
        ASSERT (SELECT count(*) = 130 AND array_agg(es[70] ORDER BY es[70]) = final_edges
                        AND bool_and(hops = 70 AND ns = path_nodes[1:71] AND es[1:69] = path_prefix)
                FROM gql.query(g, pattern, '{}', 130, budget) AS t(hops int,ns gql.graphid[],es gql.graphid[])),
            'unbounded shortest search must preserve long paths and every tie across projection batches';
        BEGIN
            PERFORM * FROM gql.query(g, pattern, '{}', 130, budget - 1) AS t(hops int,ns gql.graphid[],es gql.graphid[]);
            RAISE EXCEPTION 'long shortest paths exceeded the exact % state budget', budget;
        EXCEPTION WHEN program_limit_exceeded THEN
            ASSERT strpos(SQLERRM, format('max_states (%s)', budget - 1)) > 0;
        END;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ANY SHORTEST ACYCLIC (a)-[:LONG]->+(b)
         WHERE GRAPH_ID(a) = 72 AND GRAPH_ID(b) = 1 RETURN GRAPH_ID(b)', '{}',1,1) AS t(id gql.graphid)),
        'unbounded BFS must stop cleanly when the frontier is exhausted';

    PERFORM set_config('pg_gql.enable_shortest_bfs','off',true);
    PERFORM set_config('pg_gql.enable_chunk_expand','on',true);
    ASSERT (SELECT count(*) = 130 AND array_agg(es[70] ORDER BY es[70]) = final_edges
                   AND bool_and(hops = 70 AND ns = path_nodes[1:71] AND es[1:69] = path_prefix)
            FROM gql.query(g, replace(pattern, 'TRAIL', 'WALK'), '{}', 130, 330)
            AS t(hops int,ns gql.graphid[],es gql.graphid[])),
        'unbounded WALK must use the terminating search even when optional BFS is off';

    turn := gql.create_edge(g, '1', '2', 'CYCLE', '{"allowed":true}');
    PERFORM gql.create_edge(g, '2', '1', 'CYCLE');
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, miss, '{"start":1,"finish":4}', 1, 3) AS t(id gql.graphid)),
        'an unreachable destination must exhaust the frontier even when the start can cycle';
    ASSERT (SELECT count(*) = 1 AND count(id) = 0
        FROM gql.query(g, 'OPTIONAL ' || miss, '{"start":1,"finish":4}', 1, 3) AS t(id gql.graphid)),
        'exhausting the unbounded search produces one unbound optional row';
    ASSERT (SELECT count(*) = 1 AND min(id::bigint) = 2
        FROM gql.query(g, 'OPTIONAL ' || miss, '{"start":1,"finish":2}', 1, 3) AS t(id gql.graphid)),
        'a successful unbounded optional search retains its destination';
    BEGIN
        PERFORM FROM gql.query(g, miss, '{"start":1,"finish":4}', 1, 2) AS t(id gql.graphid);
        RAISE EXCEPTION 'a cycle transition escaped state accounting';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (2)') > 0;
    END;
    ASSERT (SELECT es = ARRAY[turn,turn] FROM gql.query(g, cycle || ' RETURN EDGE_IDS(p)', '{}', 1, 4)
        AS t(es gql.graphid[])), 'an unrestricted WALK may use the same edge to return to its seed';
    ASSERT (SELECT es = '{}'::gql.graphid[] FROM gql.query(g,
        replace(cycle,'-+(n)','-*(n)') || ' RETURN EDGE_IDS(p)', '{}', 1, 2) AS t(es gql.graphid[])),
        'zero hops must win when the endpoints are equal';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        cycle || ' AND PATH_LENGTH(p) = 4 RETURN GRAPH_ID(n)', '{}', 1, 4) AS t(id gql.graphid)),
        'WHERE must not replace a rejected shortest cycle with a longer walk';

    ASSERT NOT EXISTS (SELECT FROM gql.query(g, replace(miss,'->+','->{3,}'),
        '{"start":1,"finish":4}', 1, 6) AS t(id gql.graphid)),
        'after meeting the lower bound a cyclic miss must stop at an exhausted frontier';
    BEGIN
        PERFORM FROM gql.query(g, replace(miss,'->+','->{3,}'),
            '{"start":1,"finish":4}', 1, 5) AS t(id gql.graphid);
        RAISE EXCEPTION 'a raised lower bound did not charge all reachable transitions';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (5)') > 0;
    END;
    ASSERT (SELECT hops = 65 FROM gql.query(g,
        'MATCH ANY SHORTEST WALK p = (a)-[:CYCLE]->{64,}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2 RETURN PATH_LENGTH(p)', '{}', 1, 67) AS t(hops int)),
        'an early visit to the destination cannot suppress the first visit above the lower bound';
    PERFORM gql.create_edge(g, '1', '2', 'CYCLE', '{"allowed":true}');
    ASSERT (SELECT count(*) = 16 AND count(DISTINCT es) = 16
                   AND bool_and(ns = ARRAY['1','2','1','2','1']::gql.graphid[] AND cardinality(es) = 4)
            FROM gql.query(g, replace(cycle,'-+(n)','-{3,}(n)') || ' RETURN NODE_IDS(p), EDGE_IDS(p)',
                '{}', 16, 25) AS t(ns gql.graphid[], es gql.graphid[])),
        'revisiting the seed beyond the lower bound must preserve every minimum tie';

    ASSERT (SELECT id = '2' AND depth = 3 AND changed = 'true' FROM gql.execute(g,
        'MATCH p = ANY SHORTEST WALK (a)-[e:CYCLE WHERE e.allowed IS NULL OR GRAPH_ID(e) = $turn]->{2,}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2
         SET b.changed = TRUE RETURN GRAPH_ID(b), PATH_LENGTH(p), b.changed',
        jsonb_build_object('turn',turn::bigint), 1, 1) AS t(id gql.graphid, depth int, changed jsonb)),
        'an unbounded single-term write uses the same selected endpoint and length as the read';
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE
    g constant text := 'unbounded_pairs';
    pattern constant text := ' WALK p = (a:Origin)-[:STEP]->+(b:Goal)';
    fixed constant text := ' WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3';
    projection constant text := ' RETURN GRAPH_ID(a), GRAPH_ID(b), EDGE_IDS(p)';
    length_pattern constant text := ' WALK p = (a:Origin WHERE PATH_LENGTH(p) <= $`upper` AND a.name <> b.name)
        -[e:STEP WHERE (PATH_LENGTH(p) = 2 AND e.ok = b.ok)
                     OR (PATH_LENGTH(p) >= 4 AND e.ok = a.ok)]->+(b:Goal)';
    length_params constant jsonb := '{"upper":4}';
    history_pattern constant text := ' WALK p =
        (a WHERE PATH_LENGTH(p) = 4 OR NODE_IDS(p) = $nodes)
        -[e:STEP WHERE EDGE_IDS(p) <> $omit OR (e.ok IS NULL AND GRAPH_ID(b) = 3)]->+(b)';
    history_params jsonb;
    one gql.graphid;
    two gql.graphid;
    last gql.graphid;
    direct gql.graphid;
    turn gql.graphid;
    step_loop gql.graphid;
    qualified text[];
    oracle text[];
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g, '{"name":"s"}');
    PERFORM gql.create_node(g, '{"name":"m"}');
    PERFORM gql.create_node(g, '{"name":"t"}');
    PERFORM gql.create_node(g);
    PERFORM gql.create_node(g, '{"name":"u"}');
    UPDATE unbounded_pairs.nodes SET labels = ARRAY['Origin'] WHERE id IN ('1','2');
    UPDATE unbounded_pairs.nodes SET labels = ARRAY['Goal'] WHERE id IN ('3','5');
    one := gql.create_edge(g, '1', '2', 'STEP');
    two := gql.create_edge(g, '1', '2', 'STEP');
    last := gql.create_edge(g, '2', '3', 'STEP');
    direct := gql.create_edge(g, '1', '5', 'STEP');
    PERFORM gql.create_edge(g, '1', '4', 'STEP');
    PERFORM gql.create_edge(g, '4', '4', 'STEP');
    PERFORM set_config('pg_gql.enable_shortest_bfs', 'off', true);

    ASSERT (SELECT array_agg(ARRAY[s::bigint, t::bigint, cardinality(es)] ORDER BY s, t, es)
                      = ARRAY[[1,3,2],[1,3,2],[1,5,1],[2,3,1]]::bigint[]
                   AND count(DISTINCT es) = 4
            FROM gql.query(g, 'MATCH ALL SHORTEST' || pattern || projection, '{}', 4, 20)
                AS q(s gql.graphid, t gql.graphid, es gql.graphid[])),
        'ALL SHORTEST must keep every tie separately for each ordered endpoint pair';
    ASSERT (SELECT array_agg(ARRAY[s::bigint, t::bigint, cardinality(es)] ORDER BY s, t)
                      = ARRAY[[1,3,2],[1,5,1],[2,3,1]]::bigint[]
                   AND bool_and(CASE WHEN s = '1' AND t = '3' THEN es IN (ARRAY[one,last], ARRAY[two,last])
                                     WHEN t = '5' THEN es = ARRAY[direct] ELSE es = ARRAY[last] END)
            FROM gql.query(g, 'MATCH REPEATABLE ELEMENTS p = (a:Origin)-[:STEP]->+(b:Goal)
                               KEEP ANY SHORTEST WALK' || projection, '{}', 3, 19)
                AS q(s gql.graphid, t gql.graphid, es gql.graphid[])),
        'ANY SHORTEST must keep one valid minimum tie per pair, not one per source';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH ANY SHORTEST' || pattern || projection, '{}', 3, 18)
            AS q(s gql.graphid, t gql.graphid, es gql.graphid[]);
        RAISE EXCEPTION 'each pair must charge the same query-wide state budget';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (18)') > 0;
    END;
    ASSERT (SELECT count(*) = 2 AND bool_and(src = '"s"'::jsonb AND dst IN ('"t"'::jsonb,'"u"'::jsonb))
            FROM gql.query(g, 'MATCH ANY SHORTEST' || pattern ||
                ' WHERE GRAPH_ID(a) = $seed AND (GRAPH_ID(b) = 3 OR GRAPH_ID(b) = 5) RETURN a.name, b.name',
                '{"seed":1}') AS q(src jsonb, dst jsonb)),
        'pair discovery must carry each endpoint image and allow a disjunctive end constraint';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, 'MATCH ANY SHORTEST' || pattern ||
               ' WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = NULL RETURN GRAPH_ID(b)') AS q(id gql.graphid));

    ASSERT (SELECT array_agg(es ORDER BY es) = ARRAY[ARRAY[one,last],ARRAY[two,last]]
            FROM gql.query(g, 'MATCH SHORTEST 9223372036854775807' || pattern || fixed || ' RETURN EDGE_IDS(p)',
                '{}', 2, 12) AS q(es gql.graphid[])),
        'a dead-end cycle must not keep an underfilled bigint quota alive';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH SHORTEST 3' || pattern || fixed || ' RETURN EDGE_IDS(p) LIMIT 0',
            '{}', 2, 11) AS q(es gql.graphid[]);
        RAISE EXCEPTION 'reverse and forward traversal and both selected paths must be charged';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (11)') > 0;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, 'MATCH SHORTEST 3' || pattern ||
        ' WHERE GRAPH_ID(a) = 2 AND GRAPH_ID(b) = 5 RETURN GRAPH_ID(b)', '{}', 1, 3) AS q(id gql.graphid)),
        'an unreachable endpoint must return an empty result';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, 'MATCH SHORTEST 0' || pattern || projection,
        '{}', 1, 1) AS q(s gql.graphid, t gql.graphid, es gql.graphid[])),
        'a zero path quota cannot require traversal';
    ASSERT (SELECT array_agg(es ORDER BY es) = ARRAY[ARRAY[one,last],ARRAY[two,last]]
            FROM gql.query(g, 'MATCH SHORTEST 4 GROUPS' || pattern || fixed || ' RETURN EDGE_IDS(p)',
                '{}', 2, 12) AS q(es gql.graphid[])),
        'an unfilled group quota must finish and retain all ties before an unreachable cycle';
    ASSERT (SELECT n = 0 FROM gql.query(g, 'MATCH SHORTEST 0 GROUPS' || pattern || ' RETURN COUNT(*)',
        '{}', 1, 1) AS q(n bigint)), 'no length groups means no traversal even without fixed endpoints';

    step_loop := gql.create_edge(g, '2', '2', 'STEP');
    ASSERT (SELECT array_agg(cardinality(es) ORDER BY cardinality(es)) = ARRAY[2,2,3]
            FROM gql.query(g, 'MATCH SHORTEST 3' || pattern || fixed || ' RETURN EDGE_IDS(p)')
                AS q(es gql.graphid[])), 'a viable cycle can fill a quota across lengths';
    ASSERT (SELECT array_agg(cardinality(es) ORDER BY cardinality(es)) = ARRAY[2,2,3,3,4,4]
                   AND count(DISTINCT es) = 6
            FROM gql.query(g, 'MATCH SHORTEST 3 GROUPS' || pattern || fixed || ' RETURN EDGE_IDS(p)')
                AS q(es gql.graphid[])), 'three length groups must retain every parallel-edge tie';
    ASSERT (SELECT array_agg(cardinality(es) ORDER BY cardinality(es)) = ARRAY[4,4]
            FROM gql.query(g, 'MATCH SHORTEST 3 GROUPS' || pattern || fixed ||
                ' AND PATH_LENGTH(p) <> 3 AND PATH_LENGTH(p) <> 2 RETURN EDGE_IDS(p)')
                AS q(es gql.graphid[])), 'WHERE cannot refill a discarded complete length group';
    ASSERT (SELECT count(*) = 6 AND count(DISTINCT es) = 6
            FROM gql.query(g, 'MATCH SHORTEST 3 WALK p = (a:Goal)<-[:STEP]-+(b:Origin)
                 WHERE GRAPH_ID(a) = 3 RETURN EDGE_IDS(p)') AS q(es gql.graphid[])),
        'an incoming term must compute reachability in the right direction and reset its quota per pair';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, 'MATCH ANY SHORTEST' || pattern || fixed ||
        ' AND PATH_LENGTH(p) = 3 RETURN EDGE_IDS(p)') AS q(es gql.graphid[])),
        'a path WHERE must not refill a rejected minimum from a longer cyclic walk';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, 'MATCH SHORTEST 2' || pattern || fixed ||
        ' AND PATH_LENGTH(p) = 3 RETURN EDGE_IDS(p)') AS q(es gql.graphid[])),
        'a path WHERE must not refill a counted quota either';

    UPDATE unbounded_pairs.nodes SET properties = properties || jsonb_build_object('ok', id = '3')
      WHERE id IN ('3','5');
    UPDATE unbounded_pairs.edges SET properties = '{"ok":true}' WHERE label = 'STEP';
    ASSERT (SELECT array_agg(target::bigint ORDER BY target) = ARRAY[3,3,3,3]::bigint[]
            FROM gql.query(g, 'MATCH SHORTEST 2 WALK GROUPS p =
                 (a:Origin WHERE a.name <> b.name)-[e:STEP WHERE e.ok = b.ok AND GRAPH_ID(b) <> GRAPH_ID(a)
                 ]-{2,}(b:Goal WHERE b.name IS NOT NULL)
                 WHERE GRAPH_ID(a) = 1 RETURN GRAPH_ID(b)') AS q(target gql.graphid)),
        'both frontier directions must qualify every hop using the selected pair, not the frontier vertex';
    UPDATE unbounded_pairs.nodes SET properties = properties || '{"ok":true}' WHERE id = '1';
    ASSERT ARRAY(SELECT hops FROM gql.query(g, 'MATCH SHORTEST 9 GROUPS' || length_pattern || fixed ||
        ' RETURN PATH_LENGTH(p)', length_params) AS q(hops int) ORDER BY hops) = ARRAY[2,2,4,4],
        'an underfilled quota must skip disallowed lengths and stop even with a viable cycle';
    ASSERT (SELECT cardinality(es) = 4 FROM gql.query(g,
        'MATCH ANY SHORTEST' || replace(length_pattern, 'PATH_LENGTH(p) <= $`upper`',
            'NOT (PATH_LENGTH(p) < $`upper`)') || fixed || ' RETURN EDGE_IDS(p)', length_params, 1)
        AS q(es gql.graphid[])), 'an inline length predicate can exclude the ordinary minimum';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, 'MATCH SHORTEST 2' || length_pattern || fixed ||
        ' AND PATH_LENGTH(p) = 4 RETURN EDGE_IDS(p)', length_params) AS q(es gql.graphid[])),
        'WHERE cannot refill a quota across length ranges';
    SELECT array_agg(es::text ORDER BY cardinality(es), es) INTO qualified FROM gql.query(g,
        'MATCH SHORTEST 2 GROUPS' || length_pattern || fixed || ' RETURN EDGE_IDS(p)', length_params)
        AS q(es gql.graphid[]);
    SELECT array_agg(es::text ORDER BY cardinality(es), es) INTO oracle FROM gql.query(g,
        'MATCH SHORTEST 2 GROUPS' || replace(length_pattern, '->+', '->{1,5}') || fixed ||
        ' RETURN EDGE_IDS(p)', length_params) AS q(es gql.graphid[]);
    ASSERT qualified = oracle, 'unbounded length classes and bounded enumeration must select the same path bag';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ANY SHORTEST' || replace(length_pattern, 'a.name <> b.name', 'a.name = a.missing') ||
        fixed || ' RETURN PATH_LENGTH(p)', length_params, 1, 8) AS q(hops int)),
        'a NULL length qualifier must reject the candidate';

    ASSERT (SELECT es = '{}'::gql.graphid[] FROM gql.query(g,
        'MATCH ANY SHORTEST WALK p = (n)-[e:STEP WHERE PATH_LENGTH(p) = NULL]->*(n)
         WHERE GRAPH_ID(n) = 2 RETURN EDGE_IDS(p)', '{}', 1, 3) AS q(es gql.graphid[])),
        'at zero hops no edge must pass an unknown predicate';
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH ANY SHORTEST WALK p = (n)-[:STEP WHERE PATH_LENGTH(p) = NULL]->*(n)
             WHERE GRAPH_ID(n) = 2 RETURN EDGE_IDS(p)', '{}', 1, 2) AS q(es gql.graphid[]);
        RAISE EXCEPTION 'length range qualification escaped the state budget';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (2)') > 0;
    END;
    history_params := jsonb_build_object('nodes', ARRAY[1,2,3], 'omit', ARRAY[one,last]::bigint[]);
    SELECT array_agg(es::text ORDER BY cardinality(es), es) INTO qualified FROM gql.query(g,
        'MATCH SHORTEST 9 GROUPS' || history_pattern || fixed || ' RETURN EDGE_IDS(p)', history_params)
        AS q(es gql.graphid[]);
    SELECT array_agg(es::text ORDER BY cardinality(es), es) INTO oracle FROM gql.query(g,
        'MATCH SHORTEST 9 GROUPS' || replace(history_pattern, '->+', '->{1,5}') || fixed ||
        ' RETURN EDGE_IDS(p)', history_params) AS q(es gql.graphid[]);
    ASSERT qualified = oracle AND qualified = ARRAY[ARRAY[two,last]::text,
        ARRAY[one,step_loop,step_loop,last]::text, ARRAY[two,step_loop,step_loop,last]::text],
        'history-specific filtering and invariant longer layers must preserve the bounded path bag';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, 'MATCH SHORTEST 1' || history_pattern || fixed ||
        ' AND PATH_LENGTH(p) = 4 RETURN EDGE_IDS(p)', history_params) AS q(es gql.graphid[])),
        'a history-qualified path removed by clause WHERE still uses its quota';
    ASSERT (SELECT es = ARRAY[step_loop] FROM gql.query(g,
        'MATCH ANY SHORTEST WALK p = (n WHERE EDGE_IDS(p) <> $empty AND p = p)-[:STEP]->*(n)
         WHERE GRAPH_ID(n) = 2 RETURN EDGE_IDS(p)', '{"empty":[]}', 1) AS q(es gql.graphid[])),
        'excluding a zero-hop path must return the real history of the next eligible walk';
    ASSERT (SELECT es = '{}'::gql.graphid[] FROM gql.query(g,
        'MATCH ANY SHORTEST WALK p = (n)-[:STEP WHERE EDGE_IDS(p) <> $empty]->*(n)
         WHERE GRAPH_ID(n) = 2 RETURN EDGE_IDS(p)', '{"empty":[]}', 1, 3) AS q(es gql.graphid[])),
        'the zero-length history layer must keep vacuous hop qualification';
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH ANY SHORTEST WALK p = (n)-[:STEP WHERE EDGE_IDS(p) <> $empty]->*(n)
             WHERE GRAPH_ID(n) = 2 RETURN EDGE_IDS(p)', '{"empty":[]}', 1, 2) AS q(es gql.graphid[]);
        RAISE EXCEPTION 'zero-length history enumeration escaped the state budget';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (2)') > 0;
    END;

    turn := gql.create_edge(g, '4', '4', 'TURN');
    ASSERT (SELECT array_agg(hops ORDER BY hops) = ARRAY(SELECT generate_series(0,69)) AND
                   bool_and(es = ARRAY(SELECT turn FROM generate_series(1,hops)))
            FROM gql.query(g, 'MATCH SHORTEST 70 WALK p = (n)-[:TURN]-*(n)
                 WHERE GRAPH_ID(n) = 4 RETURN PATH_LENGTH(p), EDGE_IDS(p)', '{}', 70, 142)
                AS q(hops int, es gql.graphid[])),
        'zero-hop and later layers, including beyond 64, must each reconstruct the right edge array';
    ASSERT (SELECT hops = 70 AND cardinality(es) = 70 FROM gql.query(g,
        'MATCH ANY SHORTEST WALK p =
         (n WHERE PATH_LENGTH(p) >= 70 AND EDGE_IDS(p) <> $one)-[:TURN]-*(n)
         WHERE GRAPH_ID(n) = 4 RETURN PATH_LENGTH(p), EDGE_IDS(p)',
         jsonb_build_object('one', ARRAY[turn]::bigint[]), 1)
         AS q(hops int, es gql.graphid[])),
        'finite exceptional depths must not bound the remaining unbounded WALK';
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE
    g text := 'shortest "graph';
    first_edge gql.graphid;
    middle gql.graphid;
    parallel_edge gql.graphid;
    last_edge gql.graphid;
    spur gql.graphid;
    loop_edge gql.graphid;
    cycle_path text := 'MATCH ALL SHORTEST WALK p = (n)-[:CYCLE]->{1,8}(n)
                        WHERE GRAPH_ID(n) = 6 RETURN PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p)';
    trail_path text := 'MATCH ALL SHORTEST TRAIL p = (n)-[:CYCLE]-{1,8}(n)
                        WHERE GRAPH_ID(n) = 6 RETURN PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p)';
BEGIN
    first_edge := gql.create_edge(g,'6','2','CYCLE');
    middle := gql.create_edge(g,'2','4','CYCLE');
    parallel_edge := gql.create_edge(g,'2','4','CYCLE');
    last_edge := gql.create_edge(g,'4','6','CYCLE');
    spur := gql.create_edge(g,'6','5','CYCLE');
    PERFORM gql.create_edge(g,'5','5','CYCLE') FROM generate_series(1,2);
    PERFORM set_config('pg_gql.enable_shortest_bfs','off',true);
    BEGIN
        PERFORM * FROM gql.query(g,cycle_path,'{}',2,356) AS t(hops int,nodes gql.graphid[],edges gql.graphid[]);
        RAISE EXCEPTION 'the enumerator skipped cycle prefixes';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT count(*) = 2 AND bool_and(hops = 3)
            FROM gql.query(g,cycle_path,'{}',2,357) AS t(hops int,nodes gql.graphid[],edges gql.graphid[]));
    BEGIN
        PERFORM * FROM gql.query(g,replace(trail_path,'{1,8}','{2,8}'),'{}',4,39)
        AS t(hops int,nodes gql.graphid[],edges gql.graphid[]);
        RAISE EXCEPTION 'the enumerator skipped TRAIL prefixes';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT count(*) = 4 AND bool_and(hops = 3)
            FROM gql.query(g,replace(trail_path,'{1,8}','{2,8}'),'{}',4,40)
            AS t(hops int,nodes gql.graphid[],edges gql.graphid[]));
    PERFORM set_config('pg_gql.enable_shortest_bfs','on',true);
    ASSERT (SELECT bool_and(hops = 3 AND nodes = ARRAY['6','2','4','6']::gql.graphid[])
                   AND array_agg(edges ORDER BY edges) =
                       ARRAY[ARRAY[first_edge,middle,last_edge], ARRAY[first_edge,parallel_edge,last_edge]]
            FROM gql.query(g,cycle_path,'{}',2,10) AS t(hops int,nodes gql.graphid[],edges gql.graphid[])),
        'BFS must emit both minimum cycles with the repeated seed and ordered edges';
    BEGIN
        PERFORM * FROM gql.query(g,cycle_path,'{}',2,9) AS t(hops int,nodes gql.graphid[],edges gql.graphid[]);
        RAISE EXCEPTION 'BFS did not charge for both minimum cycles';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT hops = 3 AND edges IN (ARRAY[last_edge,middle,first_edge],
                                        ARRAY[last_edge,parallel_edge,first_edge])
            FROM gql.query(g,
                'MATCH ANY SHORTEST SIMPLE p = (a)<-[:CYCLE]-{1,8}(b WHERE GRAPH_ID(b) = 6)
                 WHERE GRAPH_ID(a) = 6 RETURN PATH_LENGTH(p), EDGE_IDS(p)', '{}',1,6)
            AS t(hops int,edges gql.graphid[]));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,replace(cycle_path,'{1,8}','{1,2}'),'{}',2,7)
        AS t(hops int,nodes gql.graphid[],edges gql.graphid[])), 'a longer cycle cannot pass the hop cap';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,replace(cycle_path,' RETURN',' AND PATH_LENGTH(p) = 6 RETURN'),
        '{}',2,10) AS t(hops int,nodes gql.graphid[],edges gql.graphid[])),
        'clause WHERE cannot choose a longer cycle';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        replace(replace(cycle_path,'WALK','ACYCLIC'),'{1,8}','{2,8}'),'{}',1,1)
        AS t(hops int,nodes gql.graphid[],edges gql.graphid[])), 'ACYCLIC cannot return to its seed';
    ASSERT (SELECT count(*) = 3 AND bool_and(hops = 2 AND edges[1] = edges[2])
            FROM gql.query(g,
                'MATCH ALL SHORTEST SIMPLE p = (n)-[:CYCLE]-{1,8}(n)
                 WHERE GRAPH_ID(n) = 6 RETURN PATH_LENGTH(p), EDGE_IDS(p)', '{}',3,16)
            AS t(hops int,edges gql.graphid[])), 'an either-direction SIMPLE path may reverse the same edge';
    ASSERT (SELECT bool_and(hops = 3 AND nodes = CASE WHEN edges[1] = first_edge
                           THEN ARRAY['6','2','4','6']::gql.graphid[] ELSE ARRAY['6','4','2','6']::gql.graphid[] END)
                   AND array_agg(edges ORDER BY edges) =
                       ARRAY[ARRAY[first_edge,middle,last_edge], ARRAY[first_edge,parallel_edge,last_edge],
                             ARRAY[last_edge,middle,first_edge], ARRAY[last_edge,parallel_edge,first_edge]]
            FROM gql.query(g,replace(trail_path,'{1,8}','{2,8}'),'{}',4,23)
            AS t(hops int,nodes gql.graphid[],edges gql.graphid[])),
        'TRAIL must retain all shortest eligible cycles in traversal order without fallback';
    BEGIN
        PERFORM * FROM gql.query(g,replace(trail_path,'{1,8}','{2,8}'),'{}',4,22)
        AS t(hops int,nodes gql.graphid[],edges gql.graphid[]);
        RAISE EXCEPTION 'TRAIL did not charge for all branch transitions and cycles';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT hops FROM gql.query(g,
        'MATCH ANY SHORTEST TRAIL p = (a)-[:CYCLE]-{1,8}(b)
         WHERE GRAPH_ID(a) = 6 AND GRAPH_ID(b) = 6 RETURN PATH_LENGTH(p)', '{}',1,20) AS t(hops int)) = 3,
        'ANY TRAIL must reject same-edge reversals even when edge IDs are not projected';
    ASSERT (SELECT count(*) = 4 AND bool_and(hops = 3) FROM gql.query(g,
        'MATCH DIFFERENT EDGES p = ALL SHORTEST SIMPLE (n)-[:CYCLE]-{2,8}(n)
         WHERE GRAPH_ID(n) = 6 RETURN PATH_LENGTH(p)', '{}',4,23) AS t(hops int)),
        'same-endpoint BFS must reject the repeated edge before selecting the shortest cycles';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,replace(trail_path,'{1,8}','{1,2}'),'{}',1,13)
        AS t(hops int,nodes gql.graphid[],edges gql.graphid[])), 'a triangle cannot pass the two-hop cap';
    PERFORM gql.delete_edge(g,last_edge);
    last_edge := gql.create_edge(g,'5','4','CYCLE');
    ASSERT (SELECT bool_and(hops = 4) AND array_agg(edges ORDER BY edges) =
                       ARRAY[ARRAY[first_edge,middle,last_edge,spur], ARRAY[first_edge,parallel_edge,last_edge,spur],
                             ARRAY[spur,last_edge,middle,first_edge], ARRAY[spur,last_edge,parallel_edge,first_edge]]
            FROM gql.query(g,trail_path,'{}',4,27) AS t(hops int,nodes gql.graphid[],edges gql.graphid[])),
        'TRAIL must keep both departure branches when they reach the same vertex at the same depth';
    last_edge := gql.create_edge(g,'2','6','CYCLE');
    ASSERT (SELECT bool_and(hops = 2) AND array_agg(edges ORDER BY edges) =
                       ARRAY[ARRAY[first_edge,last_edge], ARRAY[last_edge,first_edge]]
            FROM gql.query(g,trail_path,'{}',2,18) AS t(hops int,nodes gql.graphid[],edges gql.graphid[])),
        'distinct parallel edges legitimately form a two-hop TRAIL';
    loop_edge := gql.create_edge(g,'6','6','CYCLE');
    ASSERT (SELECT hops = 1 AND edges = ARRAY[loop_edge]
            FROM gql.query(g,trail_path,'{}',1,6) AS t(hops int,nodes gql.graphid[],edges gql.graphid[])),
        'an either-direction self-loop is a single one-hop cycle';
    PERFORM gql.delete_edge(g,id) FROM "shortest ""graph".edges WHERE label = 'CYCLE';
END;
$$;
SET statement_timeout = '100ms';
DO $$
DECLARE cancelled boolean := false;
BEGIN
    BEGIN
        PERFORM * FROM gql.query('shortest "graph',
            'MATCH ANY SHORTEST WALK (a)-[:SPILL]->{0,64}(b)
             WHERE GRAPH_ID(a) = 6 RETURN DISTINCT GRAPH_ID(b)','{}',1,1000000) AS t(id gql.graphid);
    EXCEPTION WHEN query_canceled THEN cancelled := true;
    END;
    ASSERT cancelled, 'shortest enumeration must remain cancellable';
    ASSERT (SELECT count(*) FROM gql.query('shortest "graph',
        'MATCH ANY SHORTEST WALK (a)-[:SPILL]->{1}(b) WHERE GRAPH_ID(a) = 6 RETURN GRAPH_ID(b)',
        '{}',1,3) AS t(id gql.graphid)) = 1;
END;
$$;
RESET statement_timeout;
SET work_mem = '64kB';
SET temp_file_limit = 0;
DO $$
BEGIN
    BEGIN
        PERFORM * FROM gql.query('shortest "graph',
            'MATCH ALL SHORTEST WALK (a)-[:SPILL]->{0,10}(b)
             WHERE GRAPH_ID(a) = 6 RETURN b.payload','{}',1,2047) AS t(value jsonb);
        RAISE EXCEPTION 'shortest candidate sorting did not spill';
    EXCEPTION WHEN configuration_limit_exceeded THEN NULL;
    END;
END;
$$;
RESET temp_file_limit;
DO $$
BEGIN
    ASSERT (SELECT value = to_jsonb(repeat(md5('shortest'),64)) FROM gql.query('shortest "graph',
        'MATCH ALL SHORTEST WALK (a)-[:SPILL]->{0,10}(b)
         WHERE GRAPH_ID(a) = 6 RETURN b.payload','{}',1,2047) AS t(value jsonb));
    ASSERT (SELECT count(*) = 1024 AND bool_and(hops = 10) FROM gql.query('shortest "graph',
        'MATCH ALL SHORTEST WALK p = (a)-[:SPILL]->{10}(b) WHERE GRAPH_ID(a) = 6
         RETURN DISTINCT PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p)','{}',1024,2047)
        AS t(hops integer,nodes gql.graphid[],edges gql.graphid[]));
    ASSERT (SELECT visits = 1024 AND payload = to_jsonb(repeat(md5('shortest'),64))
        FROM gql.query('shortest "graph',
            'MATCH ALL SHORTEST WALK (a)-[:SPILL]->{10}(b) WHERE GRAPH_ID(a) = 6
             RETURN COUNT(*), b.payload AS payload GROUP BY payload','{}',1,2047)
        AS t(visits bigint,payload jsonb)), 'aggregation must see all matches when input spills';
END;
$$;
RESET work_mem;
DO $$ BEGIN
    PERFORM gql.create_edge('shortest "graph','1','1','LINK','{"visible":false}');
    PERFORM gql.create_edge('shortest "graph','5','5','SELF');
END $$;
CREATE ROLE gql_shortest_reader;
GRANT USAGE ON SCHEMA gql, "shortest ""graph" TO gql_shortest_reader;
GRANT SELECT ON "shortest ""graph"._graph, "shortest ""graph".nodes, "shortest ""graph".edges
    TO gql_shortest_reader;
ALTER TABLE "shortest ""graph".nodes ENABLE ROW LEVEL SECURITY;
ALTER TABLE "shortest ""graph".edges ENABLE ROW LEVEL SECURITY;
CREATE POLICY visible_nodes ON "shortest ""graph".nodes USING (properties->>'visible' IS DISTINCT FROM 'false');
CREATE POLICY visible_edges ON "shortest ""graph".edges USING (properties->>'visible' IS DISTINCT FROM 'false');
SET ROLE gql_shortest_reader;
DO $$
DECLARE
    paths text[];
    bfs boolean;
BEGIN
    FOREACH bfs IN ARRAY ARRAY[false, true] LOOP
        PERFORM set_config('pg_gql.enable_shortest_bfs',bfs::text,true);
        SELECT array_agg(edges::text ORDER BY edges) INTO paths FROM gql.query('shortest "graph',
            'MATCH ALL SHORTEST WALK p = (a)-[e WHERE e.allowed = a.visible AND e.allowed = $allowed]-{1,2}(b)
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN EDGE_IDS(p)',
             '{"allowed":true}',2,CASE WHEN bfs THEN 8 ELSE 9 END) AS t(edges gql.graphid[]);
        ASSERT paths = ARRAY['{7,9}','{8,9}'],
            'the edge predicate must exclude a visible shortcut before selection, without admitting RLS-hidden paths';
    END LOOP;
    PERFORM set_config('pg_gql.enable_shortest_bfs','on',true);
    SELECT array_agg(edges::text ORDER BY edges) INTO paths FROM gql.query('shortest "graph',
        'MATCH ALL SHORTEST WALK p = (a)-[]->{1,3}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN EDGE_IDS(p)') AS t(edges gql.graphid[]);
    ASSERT paths = ARRAY['{7,9}','{8,9}'],
        'shortest paths must exclude hidden shortcuts, intermediate nodes and edges';
    ASSERT ARRAY(SELECT edges::text FROM gql.query('shortest "graph',
        'MATCH SHORTEST 2 WALK GROUPS p = (a)-[:LINK]->{1,4}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN EDGE_IDS(p)', '{}',4,13)
        AS t(edges gql.graphid[]) ORDER BY cardinality(edges), edges) =
        ARRAY['{7,9}','{8,9}','{7,13,9}','{8,13,9}'],
        'multiple length groups include only paths through visible nodes and edges';
    ASSERT ARRAY(SELECT es::text FROM gql.query('shortest "graph',
        'MATCH ALL SHORTEST WALK p = (a)-[e WHERE e.allowed = a.visible]->+(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN EDGE_IDS(p)', '{}', 2, 6)
        AS t(es gql.graphid[]) ORDER BY t.es) = ARRAY['{7,9}','{8,9}'],
        'unbounded WALK with a correlated hop predicate must retain only visible minimum ties';
    ASSERT (SELECT hops = 2 FROM gql.query('shortest "graph',
        'MATCH SHORTEST 1 WALK p = (a)-[:LINK|DIRECT]->+(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN PATH_LENGTH(p)', '{}', 1, 6) AS t(hops int)),
        'an unbounded single-path quota must not choose an RLS-hidden shortcut';
    ASSERT ARRAY(SELECT q.es::text FROM gql.query('shortest "graph',
        'MATCH SHORTEST 3 WALK p = (a)-[e:LINK|DIRECT WHERE e.allowed = a.visible OR GRAPH_ID(e) = 13]->+(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN EDGE_IDS(p)')
        AS q(es gql.graphid[]) ORDER BY cardinality(q.es), q.es)
        IN (ARRAY['{7,9}','{8,9}','{7,13,9}'], ARRAY['{7,9}','{8,9}','{8,13,9}']),
        'forward and reverse search must honor RLS when the quota crosses lengths';
    ASSERT ARRAY(SELECT es::text FROM gql.query('shortest "graph',
        'MATCH ALL SHORTEST WALK p = (a)-[e WHERE PATH_LENGTH(p) = 2 AND e.allowed = b.visible]->{1,2}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN EDGE_IDS(p)')
        AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{7,9}','{8,9}'],
        'completed-candidate hop predicates select only caller-visible paths';
    ASSERT ARRAY(SELECT es::text FROM gql.query('shortest "graph',
        'MATCH SHORTEST 3 WALK p = (a)-[e:LINK WHERE
            (PATH_LENGTH(p) = 2 OR EDGE_IDS(p) = $hidden) AND e.allowed = a.visible]-+(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN EDGE_IDS(p)', '{"hidden":[12]}')
        AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{7,9}','{8,9}'],
        'complete-path predicates must preserve endpoint images and either-direction RLS';
    SELECT array_agg(edges::text ORDER BY edges) INTO paths FROM gql.query('shortest "graph',
        'MATCH p = ANY 3 WALK (a)-[]->{1,2}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN EDGE_IDS(p)') AS t(edges gql.graphid[]);
    ASSERT paths = ARRAY['{7,9}','{8,9}'], 'ANY must not admit hidden paths to fill a quota';
    SELECT array_agg(edges::text ORDER BY edges) INTO paths FROM gql.query('shortest "graph',
        'MATCH p = SHORTEST TRAIL GROUPS (a)-[]->+(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN EDGE_IDS(p)') AS t(edges gql.graphid[]);
    ASSERT paths = ARRAY['{7,9}','{8,9}'], 'an unbounded shortest group must retain all RLS-visible ties';
    ASSERT (SELECT visits = 2 FROM gql.query('shortest "graph',
        'MATCH ALL SHORTEST WALK (a)-[]->{1,3}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN COUNT(*)') AS t(visits bigint)),
        'group input must contain only RLS-visible paths';
    ASSERT (SELECT visits = 2 FROM gql.query('shortest "graph',
        'MATCH p = ALL SHORTEST WALK (a WHERE PATH_LENGTH(p) = 2 AND a.name <> b.name)-[]->{1,3}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN COUNT(*)') AS t(visits bigint)),
        'non-local predicates cannot admit a path through an RLS-hidden node';
    ASSERT (SELECT edges = ARRAY['14']::gql.graphid[] FROM gql.query('shortest "graph',
        'MATCH ALL SHORTEST WALK p = (a)-[]-{1,3}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN EDGE_IDS(p)', '{}',1,5) AS t(edges gql.graphid[])),
        'either-direction BFS must take the visible reversed edge, but not the hidden forward edge';
    ASSERT (SELECT edges = ARRAY['14']::gql.graphid[] FROM gql.query('shortest "graph',
        'MATCH p = ANY SHORTEST (a)-[]-(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN EDGE_IDS(p)', '{}',1,1) AS t(edges gql.graphid[])),
        'a hidden lower-ID edge must not take the fixed selection quota';
    SELECT array_agg(edges::text ORDER BY edges) INTO paths FROM gql.query('shortest "graph',
        'MATCH ALL SHORTEST WALK p = (a)-[:LINK]-{1,3}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 5 RETURN EDGE_IDS(p)', '{}',2,12) AS t(edges gql.graphid[]);
    ASSERT paths = ARRAY['{14,15}'], 'the mixed-orientation path must exclude a tie through a hidden node';
    ASSERT (SELECT hops = 1 FROM gql.query('shortest "graph',
        'MATCH ALL SHORTEST SIMPLE p = (n)-[:SELF]-{1,3}(n)
         WHERE GRAPH_ID(n) = 5 RETURN PATH_LENGTH(p)', '{}',1,3) AS t(hops int)),
        'the two arms of the RLS frontier must expand the self-loop only once';
    SELECT array_agg(edges::text ORDER BY edges) INTO paths FROM gql.query('shortest "graph',
        'MATCH ALL SHORTEST TRAIL p = (n)-[:LINK]->{2,3}(n)
         WHERE GRAPH_ID(n) = 1 RETURN EDGE_IDS(p)', '{}',2,9) AS t(edges gql.graphid[]);
    ASSERT paths = ARRAY['{7,9,14}','{8,9,14}'], 'a hidden self-loop cannot win shortest cycle selection';
    SELECT array_agg(edges::text ORDER BY edges) INTO paths FROM gql.query('shortest "graph',
        'MATCH ALL SHORTEST WALK p = (n)-[:LINK]->{2,3}(n)
         WHERE GRAPH_ID(n) = 1 RETURN EDGE_IDS(p)', '{}',2,11) AS t(edges gql.graphid[]);
    ASSERT paths = ARRAY['{7,9,14}','{8,9,14}'], 'layered WALK must not reach the lower bound using a hidden loop';
    SELECT array_agg(edges::text ORDER BY edges) INTO paths FROM gql.query('shortest "graph',
        'MATCH ALL SHORTEST TRAIL p = (n)-[e WHERE e.allowed = $allowed]-{1,3}(n)
         WHERE GRAPH_ID(n) = 1 RETURN EDGE_IDS(p)', '{"allowed":true}') AS t(edges gql.graphid[]);
    ASSERT paths = ARRAY['{7,8}','{8,7}'], 'the branched frontier must only use RLS-visible edges and nodes';
    ASSERT NOT EXISTS (SELECT FROM gql.query('shortest "graph',
        'MATCH ANY SHORTEST WALK (a WHERE GRAPH_ID(a) = 1)-[]->{1,3}(b WHERE GRAPH_ID(b) = 3)
         RETURN GRAPH_ID(b)') AS t(id gql.graphid)),
        'a hidden finish node cannot emit a path';
    ASSERT NOT EXISTS (SELECT FROM gql.query('shortest "graph',
        'MATCH ALL SHORTEST WALK (n)-[]->{0,3}(n) WHERE GRAPH_ID(n) = 3 RETURN GRAPH_ID(n)')
        AS t(id gql.graphid)), 'a hidden seed cannot emit a zero-hop path';
    PERFORM set_config('row_security','off',true);
    BEGIN
        PERFORM * FROM gql.query('shortest "graph',
            'MATCH ANY SHORTEST WALK (a)-[]-{1,3}(b)
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN GRAPH_ID(b)') AS t(id gql.graphid);
        RAISE EXCEPTION 'the either-direction plan bypassed the row_security guard';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
RESET ROLE;
REVOKE SELECT ON "shortest ""graph".edges FROM gql_shortest_reader;
SET ROLE gql_shortest_reader;
DO $$
DECLARE bfs text;
BEGIN
    FOREACH bfs IN ARRAY ARRAY['on','off'] LOOP
        PERFORM set_config('pg_gql.enable_shortest_bfs',bfs,true);
        BEGIN
            PERFORM FROM gql.query('shortest "graph',
                'LIMIT 0 MATCH ANY SHORTEST WALK (a)-[]->{1,3}(b)
                 WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3 RETURN GRAPH_ID(b)') AS t(id gql.graphid);
            RAISE EXCEPTION 'an empty initial page bypassed the edge ACL';
        EXCEPTION WHEN insufficient_privilege THEN NULL;
        END;
    END LOOP;
    PERFORM set_config('pg_gql.enable_shortest_bfs','on',true);
    BEGIN
        PERFORM * FROM gql.query('shortest "graph',
            'MATCH ANY SHORTEST WALK (a)-[]->{1,3}(b)
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3 RETURN GRAPH_ID(b)') AS t(id gql.graphid);
        RAISE EXCEPTION 'BFS bypassed the edge ACL for a hidden finish';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.query('shortest "graph',
            'MATCH ANY SHORTEST WALK (n)-[]->*(n) WHERE GRAPH_ID(n) = 1 RETURN GRAPH_ID(n)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'zero-hop selection bypassed the edge ACL';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.query('shortest "graph',
            'MATCH SHORTEST 0 WALK p = (n WHERE EDGE_IDS(p) = $empty)-[]->*(n)
             RETURN GRAPH_ID(n)', '{"empty":[]}') AS t(id gql.graphid);
        RAISE EXCEPTION 'zero quota with history qualification bypassed the edge ACL';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.query('shortest "graph',
            'MATCH ANY SHORTEST ACYCLIC (n)-[]->{2,3}(n) WHERE GRAPH_ID(n) = 1 RETURN GRAPH_ID(n)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'ACYCLIC short circuit bypassed the edge ACL';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
RESET ROLE;
DO $$
BEGIN
    ASSERT (SELECT edges::bigint[] = ARRAY[12]::bigint[] FROM gql.query('shortest "graph',
        'MATCH ALL SHORTEST WALK p = (a)-[]->{1,3}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN EDGE_IDS(p)') AS t(edges gql.graphid[]));
    PERFORM gql.drop_graph('shortest "graph');
END;
$$;
REVOKE USAGE ON SCHEMA gql FROM gql_shortest_reader;
DROP ROLE gql_shortest_reader;
DROP EXTENSION pg_gql;
SELECT 'GQL shortest selector checks passed';
