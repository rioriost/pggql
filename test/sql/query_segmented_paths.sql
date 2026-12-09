-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
SET search_path = public, gql;
-- Preserve the fixture's implicit aggregates over quantified witnesses.
SET pg_gql.legacy_return_grouping = on;
DO $$
DECLARE g text := 'segmented';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM * FROM gql.execute(g, 'INSERT (n:`Start` {name: ''A''}) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    PERFORM * FROM gql.execute(g, 'INSERT (n:Gate {name: ''B''}) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    PERFORM * FROM gql.execute(g, 'INSERT (n:`End` {name: ''C''}) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    PERFORM * FROM gql.execute(g, 'INSERT (n:`Finish` {name: ''D''}) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    PERFORM gql.create_node(g);
    PERFORM gql.create_node(g, '{}');
    PERFORM gql.create_edge(g, '1', '2', 'STEP', '{"allowed":true}');
    PERFORM gql.create_edge(g, '1', '2', 'STEP', '{"allowed":false}');
    PERFORM gql.create_edge(g, '2', '3', 'STEP', '{"allowed":true}');
    PERFORM gql.create_edge(g, '3', '4', 'STEP', '{"allowed":true}');
    PERFORM gql.create_edge(g, '4', '3', 'BACK', '{"rank":5}');
    PERFORM gql.create_edge(g, '3', '1', 'BACK');
    PERFORM gql.create_edge(g, '1', '1', 'LOOP');
    PERFORM gql.create_edge(g, '3', '3', 'LOOP');
    PERFORM gql.create_edge(g, '2', '1', 'STEP', '{"allowed":true}');
    PERFORM gql.create_edge(g, '2', '2', 'STEP', '{"allowed":true}');
END;
$$;
DO $$
DECLARE
    g text := 'segmented';
    local_trail constant text := 'MATCH WALK p = (:`Start`)-[:LOOP]->(:`Start`)
        (tail = TRAIL ((:`Start`)-[h:LOOP]->(:`Start`)){,} (:`Start`))
        RETURN EDGE_IDS(p), EDGE_IDS(tail), h';
    written_edges constant text := 'MATCH p = (:`Start`) (' ||
        repeat('((:`Start`)-[:LOOP]->(:`Start`)-[:LOOP]->(:`Start`)){1} ', 4) || '(:`Start`))';
BEGIN
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
        'MATCH p = (WALK PATHS (:`Start`)-[:LOOP]->{1,2}(:`Start`)) RETURN EDGE_IDS(p)')
        AS t(es gql.graphid[]) ORDER BY cardinality(es)) = ARRAY['{13}','{13,13}'],
        'explicit local WALK allows reuse in a quantified subpath';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH p = ALL SHORTEST (ACYCLIC (:`Start`)-[:LOOP]->{1,2}(:`Start`)) RETURN PATH_LENGTH(p)') AS t(hops int)),
        'a single quantified term must honor the local mode before shortest selection';
    ASSERT ARRAY(SELECT format('%s:%s', es, hops) FROM gql.query(g,
        'MATCH p = (:`Start`) ((:`Start`)-[:LOOP]->(:`Start`)){0,1}
         (tail = TRAIL (:`Start`)-[:LOOP]->{1,2}(:`Start`)) RETURN EDGE_IDS(p), PATH_LENGTH(tail)')
        AS t(es gql.graphid[], hops int) ORDER BY cardinality(es)) = ARRAY['{13}:1','{13,13}:1'],
        'the named slice and local mode both start after the preceding zero or one repetitions';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
        'MATCH p = (SIMPLE (:`Start`)-[:LOOP]->{1,2}(:`Start`)-[:NO]->{0}(:`Start`))
         -[:LOOP]->(:`Start`) RETURN EDGE_IDS(p)')
        AS t(es gql.graphid[])) = ARRAY['{13,13}'],
        'SIMPLE allows closing a local range across a zero-hop term but prevents further hops in it';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
        'MATCH p = (:`Start`) (TRAIL (:`Start`)-[e:STEP WHERE GRAPH_ID(e) = 7]->(:Gate)<-[:STEP]-(:`Start`)){2}
         (:`Start`) RETURN EDGE_IDS(p)') AS t(es gql.graphid[])) = ARRAY['{7,8,7,8}'],
        'each iteration checks its own edges and may reuse edges from earlier iterations';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
        'MATCH p = (:`Start`) (SIMPLE (:`Start`)-[:LOOP]->(:`Start`)){2} (:`Start`) RETURN EDGE_IDS(p)')
        AS t(es gql.graphid[])) = ARRAY['{13,13}'],
        'a SIMPLE iteration can close without ending the repetition';
    ASSERT (SELECT es::text = '{13,13}' AND tail_edges::text = '{13}' FROM gql.query(g,
        'MATCH p = (:`Start`)-[:LOOP]->(:`Start`) (tail = TRAIL (:`Start`)-[:LOOP]->+(:`Start`))
         RETURN EDGE_IDS(p), EDGE_IDS(tail)') AS t(es gql.graphid[], tail_edges gql.graphid[])),
        'a local restriction bounds a named unbounded subpath without constraining a preceding edge';
    ASSERT ARRAY(SELECT format('%s:%s:%s', es, tail, hops) FROM gql.query(g,
        local_trail, '{}', 2, 9) AS t(es gql.graphid[], tail gql.graphid[], hops gql.graphid[])
        ORDER BY cardinality(es)) = ARRAY['{13}:{}:{}','{13,13}:{13}:{13}'],
        'local TRAIL covers all iterations but not the preceding loop';
    BEGIN
        PERFORM FROM gql.query(g, local_trail || ' LIMIT 0', '{}', 2, 8)
            AS t(es gql.graphid[], tail gql.graphid[], hops gql.graphid[]);
        RAISE EXCEPTION 'a locally bounded repetition bypassed the state ceiling';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (8)') > 0;
    END;
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
        'MATCH p = (part = SIMPLE ((:`Start`)-[:LOOP]->(:`Start`))+ -[:NO]->{0}(:`Start`))
         -[:LOOP]->(:`Start`) RETURN EDGE_IDS(p)') AS t(es gql.graphid[])) = ARRAY['{13,13}'],
        'local SIMPLE can close once during repetition and then release through a zero-hop term';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH p = (ACYCLIC ((:`Start`)-[:LOOP]->(:`Start`))+) RETURN PATH_LENGTH(p)') AS t(hops int)),
        'local ACYCLIC rejects the loop even on the first iteration';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
        'MATCH p = (TRAIL ((:`Start`)-[:STEP]->(:Gate)-[:STEP]->(:`Start`))+)
         RETURN EDGE_IDS(p)') AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{7,15}','{8,15}'],
        'a repeated second hop must also be rejected by the enclosing TRAIL';
    ASSERT ARRAY(SELECT hops FROM gql.query(g,
        'MATCH p = (((:`Start`)-[:LOOP]->(:`Start`)){0,1}) RETURN PATH_LENGTH(p)') AS t(hops int)) = ARRAY[1],
        'wrapping a standalone repetition does not add a written outer node';
    ASSERT (SELECT hops = 8 FROM gql.query(g, written_edges || ' RETURN PATH_LENGTH(p)') AS t(hops int));
    BEGIN
        PERFORM FROM gql.query(g, written_edges || '-[:LOOP]->(:`Start`) RETURN PATH_LENGTH(p)') AS t(hops int);
        RAISE EXCEPTION 'a wrapper did not count the written edges inside repeated bodies';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'exceeds eight edge terms') > 0;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH p = (TRAIL (:`Start`)-[:LOOP]->*(:`Start`))-[:LOOP]->*(:`Start`) RETURN EDGE_IDS(p)')
            AS t(es gql.graphid[]);
        RAISE EXCEPTION 'a local restriction allowed an uncovered unbounded term';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH p = (TRAIL ((:`Start`)-[:LOOP]->(:`Start`))+)
             ((:`Start`)-[:LOOP]->(:`Start`))+ RETURN EDGE_IDS(p)') AS t(es gql.graphid[]);
        RAISE EXCEPTION 'a local mode allowed an uncovered repetition';
    EXCEPTION WHEN feature_not_supported THEN
        ASSERT strpos(SQLERRM, 'unbounded GQL terms require a surrounding') > 0;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH p = (:`Start`) (TRAIL (:`Start`)-[:LOOP]->(:`Start`))+ (:`Start`) RETURN EDGE_IDS(p)')
            AS t(es gql.graphid[]);
        RAISE EXCEPTION 'a per-iteration mode allowed unrestricted unbounded repetition';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
        'MATCH (ACYCLIC (:`Start`)-[:LOOP]->{1,2}(b:`Start`))
         SET b.local_mode = TRUE RETURN GRAPH_ID(b)') AS t(id gql.graphid));
    ASSERT ARRAY(SELECT id::bigint FROM gql.execute(g,
        'MATCH ALL SHORTEST (leg = SIMPLE (:`Start`)-[:LOOP]->{1,2}(b:`Start`))
         WHERE PATH_LENGTH(leg) = 1 SET b.local_mode = TRUE RETURN GRAPH_ID(b)') AS t(id gql.graphid))
        = ARRAY[1]::bigint[], 'a bounded mutation can qualify its target using a named subpath witness';
    ASSERT ARRAY(SELECT id::bigint FROM gql.execute(g,
        'MATCH (leg = TRAIL ((:`Start`)-[:LOOP]->(:`Start`)){1,2} (b:`Start`) WHERE PATH_LENGTH(leg) = 1)
         SET b.local_repetition = TRUE RETURN GRAPH_ID(b)') AS t(id gql.graphid)) = ARRAY[1]::bigint[],
        'a bounded write can match a named wrapper containing a repetition and a path condition';
    ASSERT (SELECT id = '1' FROM gql.execute(g,
        'MATCH (TRAIL ((:`Start`)-[:LOOP]->(:`Start`))+ (b:`Start`))
         SET b.unbounded = TRUE RETURN GRAPH_ID(b)', '{}', 1, 1) AS t(id gql.graphid)),
        'an enclosing TRAIL mode bounds the mutation input';
END;
$$;
DO $$
DECLARE
    body text := ' p = (:`Start`)-[:LOOP]->() (()-[:LOOP]->()){0o0,0b_1}(:`Start`) RETURN EDGE_IDS(p)';
BEGIN
    ASSERT (SELECT (edge).id = '11' AND (edge).source = '4' AND (edge).target = '3'
                   AND (edge).label = 'BACK' AND (edge).properties = '{"rank":5}'::jsonb
                   AND (finish).id = '4' AND (finish).labels = ARRAY['Finish']
                   AND (finish).properties = '{"name":"D"}'::jsonb
            FROM gql.query('segmented',
                'MATCH (:Gate)-[:STEP]->{1}(:`End`)-[e:BACK]-(b:`Finish`) RETURN e, b')
            AS t(edge gql.edge_value, finish gql.node_value));
    ASSERT (SELECT array_agg(es::text ORDER BY cardinality(es)) = ARRAY['{13}', '{13,13}']
            FROM gql.query('segmented', 'MATCH REPEATABLE ELEMENTS' || body) AS t(es gql.graphid[]));
    ASSERT (SELECT array_agg(es::text) = ARRAY['{13}']
            FROM gql.query('segmented', 'MATCH DIFFERENT EDGES' || body) AS t(es gql.graphid[])),
        'a repeated body cannot reuse an edge matched by a fixed term';
    ASSERT (SELECT array_agg(hops ORDER BY hops) = ARRAY[2,2]
        FROM gql.query('segmented',
            'MATCH WALK p = (:`Start`)-[:STEP]->{0x_1,0b10}(:`End`) RETURN PATH_LENGTH(p)') AS t(hops int));
    ASSERT (SELECT hops = 0 FROM gql.query('segmented',
        'MATCH WALK p = (:`Start`)-[:LOOP]->{,0x0}(:`Start`) RETURN PATH_LENGTH(p)') AS t(hops int));
    BEGIN
        PERFORM FROM gql.query('segmented', 'MATCH WALK p = (:`Start`)-[:LOOP]->{0x41}() RETURN PATH_LENGTH(p)')
            AS t(hops int);
        RAISE EXCEPTION 'a hexadecimal quantifier exceeded the traversal bound';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
END;
$$;
DO $$
DECLARE
    mode text;
    selector text;
BEGIN
    FOREACH mode IN ARRAY ARRAY['WALK','TRAIL','SIMPLE','ACYCLIC'] LOOP
        FOREACH selector IN ARRAY ARRAY['', 'ALL SHORTEST '] LOOP
            ASSERT NOT EXISTS (
                WITH RECURSIVE walks (finish, es, ns) AS (
                    SELECT '1'::gql.graphid, ARRAY[]::gql.graphid[], ARRAY['1'::gql.graphid]
                    UNION ALL
                    SELECT e.target, array_append(w.es,e.id), array_append(w.ns,e.target)
                    FROM walks w JOIN segmented.edges e ON e.source = w.finish
                    WHERE e.label = 'STEP' AND cardinality(w.es) < 4
                ), eligible AS (
                    SELECT *, min(cardinality(es)) OVER (PARTITION BY finish) AS shortest
                    FROM walks w
                    WHERE cardinality(es) >= 1 AND CASE mode
                        WHEN 'WALK' THEN true
                        WHEN 'TRAIL' THEN cardinality(es) = (SELECT count(DISTINCT id) FROM unnest(es) AS t(id))
                        WHEN 'SIMPLE' THEN cardinality(ns) = (SELECT count(DISTINCT id) FROM unnest(ns) AS t(id))
                            OR (finish = '1' AND cardinality(es) =
                                (SELECT count(DISTINCT id) FROM unnest(ns[1:cardinality(es)]) AS t(id)))
                        WHEN 'ACYCLIC' THEN cardinality(ns) = (SELECT count(DISTINCT id) FROM unnest(ns) AS t(id))
                    END
                ), expected AS (
                    SELECT finish, es, ns FROM eligible WHERE selector = '' OR cardinality(es) = shortest
                ), actual AS (
                    SELECT * FROM gql.query('segmented', 'MATCH ' || selector || mode ||
                        ' p = (a)-[:STEP]->{0,2}()-[:STEP]->{1,2}(z) WHERE GRAPH_ID(a) = 1
                          RETURN GRAPH_ID(z), EDGE_IDS(p), NODE_IDS(p)')
                        AS t(finish gql.graphid, es gql.graphid[], ns gql.graphid[])
                )
                (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
                UNION ALL
                (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
            ), 'segmented matches disagree with the unsplit walk oracle for ' || selector || mode;
        END LOOP;
    END LOOP;
END;
$$;
DO $$
DECLARE
    g text := 'segmented';
    pattern text := 'WALK p = (a:`Start`)-[first:STEP WHERE first.allowed = TRUE]->
        (b:Gate WHERE b.name = $gate)-[steps:STEP WHERE steps.allowed = TRUE]->{1,2}
        (c:`End` WHERE c.name = ''C'')<-[last:BACK]-(d:`Finish`)';
    projection text := ' RETURN PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p), GRAPH_ID(b),
                             GRAPH_ID(first), LABEL(last), last.rank, LABELS(c)';
BEGIN
    ASSERT (SELECT count(*) = 2 AND bool_and(mid = '2' AND first = '7' AND label = 'BACK'
                    AND rank = '5' AND labels = ARRAY['End'])
                    AND array_agg(es::text ORDER BY hops) = ARRAY['{7,9,11}', '{7,16,9,11}']
                    AND array_agg(ns::text ORDER BY hops) = ARRAY['{1,2,3,4}', '{1,2,2,3,4}']
            FROM gql.query(g, 'MATCH ' || pattern || projection, '{"gate":"B"}')
            AS t(hops int, ns gql.graphid[], es gql.graphid[], mid gql.graphid,
                 first gql.graphid, label text, rank jsonb, labels text[])),
        'quantified edge predicates run per hop without changing a fixed binding';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
            'MATCH ALL SHORTEST ' || pattern || ' RETURN EDGE_IDS(p)', '{"gate":"B"}')
            AS t(es gql.graphid[])) = ARRAY['{7,9,11}'];
    ASSERT ARRAY(SELECT format('%s:%s', es, id) FROM gql.query(g,
            'MATCH ALL SHORTEST p = (:`Start`)-[:STEP]->{1,2}
                   ((b:Gate)-[e:STEP]->(:`End`) WHERE e.allowed = TRUE AND b.name = $gate)
             RETURN EDGE_IDS(p), GRAPH_ID(e)', '{"gate":"B"}')
            AS t(es gql.graphid[], id gql.graphid) ORDER BY es) = ARRAY['{7,9}:9', '{8,9}:9'],
        'an unquantified subpath composes with quantification outside the parentheses';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
            'MATCH ALL SHORTEST p = ((:`Start`)-[:STEP]->{1,2}(z:`End`) WHERE z.name = $`end`)
             RETURN EDGE_IDS(p)', '{"end":"C"}')
            AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{7,9}', '{8,9}'],
        'wrapping a quantified edge still uses the quantified selector and applies the body predicate';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
            'MATCH ALL SHORTEST p = (a:`Start`) ((src WHERE src.name = ''A''))
                   -[:STEP]->{1,2}(b) ((dst:`End` WHERE dst.name = ''C''))
             WHERE GRAPH_ID(a) = GRAPH_ID(src) AND GRAPH_ID(b) = GRAPH_ID(dst)
             RETURN EDGE_IDS(p)')
            AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{7,9}', '{8,9}'],
        'each endpoint can bind multiple names even on a single quantified hop term';
    ASSERT (SELECT x::text = '{1}' AND x = y AND z::text = '{2}' AND z = k AND es::text = '{8}'
        FROM gql.query(g,
            'MATCH p = (:`Start`)
               ((x:`Start`) ((y WHERE ELEMENT_ID(y) = ELEMENT_ID(x)))
                  -[e:STEP]->(z:Gate) ((k:Gate WHERE k.name = ''B'')) WHERE e.allowed = FALSE){1}
               (:Gate)
             RETURN x, y, z, k, EDGE_IDS(p)')
        AS t(x gql.graphid[], y gql.graphid[], z gql.graphid[], k gql.graphid[], es gql.graphid[])),
        'co-located group aliases bind the same node once per iteration';
    ASSERT ARRAY(SELECT hops FROM gql.query(g,
            'MATCH TRAIL p = (((:`Start`)-[:LOOP]->*(:`Start`))) RETURN PATH_LENGTH(p)')
            AS t(hops int) ORDER BY hops) = ARRAY[0,1];
    ASSERT ARRAY(SELECT ids::text FROM gql.query(g,
            'MATCH (((:`Start`)-[e:STEP]->(:Gate) WHERE e.allowed = FALSE)
                     -[:STEP]->(:`End`)){1} RETURN e')
            AS t(ids gql.graphid[])) = ARRAY['{8}'],
        'nested unquantified parentheses preserve the surrounding repetition scope';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
            'MATCH ALL SHORTEST WALK p = (:`Start`)-[first:STEP]->(m:Gate)
             -[steps WHERE steps.allowed = first.allowed AND m.name = ''B'']->{1,2}(:`End`)
             RETURN EDGE_IDS(p)') AS t(es gql.graphid[])) = ARRAY['{7,9}'],
        'a prior edge and node are carried per prefix, not shared between parallel witnesses';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
            'MATCH ALL SHORTEST WALK p = (head = (:`Start`)-[:LOOP]->{0,1}())
             -[:STEP WHERE EDGE_IDS(head) = $edges AND NODE_IDS(head) = $nodes]->{1,2}(:Gate|`End`)
             RETURN EDGE_IDS(p)', '{"edges":[13],"nodes":[1,1]}')
            AS t(es gql.graphid[]) ORDER BY cardinality(es), es)
            = ARRAY['{13,7}','{13,8}','{13,7,9}','{13,8,9}'],
        'quantified hop predicates use the same completed slice on each hop before selection';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
            'MATCH ALL SHORTEST WALK p = (:`Start`) (()-[steps:STEP]->(ends)){0,2}
             -[:STEP|BACK WHERE steps = $steps AND ends = $ends]->{1,2}(:Gate)
             RETURN EDGE_IDS(p)', '{"steps":[8,9],"ends":[2,3]}')
            AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{8,9,12,7}','{8,9,12,8}'],
        'quantified hop predicates use both ordered group lists from a completed repeated body before selection';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
            'MATCH WALK p = (:`Start`)-[:LOOP]->{0,1}()-[e:STEP WHERE e.allowed = FALSE
                 AND later = EDGE_IDS(tail) AND NODE_IDS(tail) = $nodes]->{1}
             (tail = (:Gate)-[later:STEP]->{1}(:`End`)) RETURN EDGE_IDS(p)', '{"nodes":[2,3]}')
            AS t(es gql.graphid[]) ORDER BY cardinality(es)) = ARRAY['{8,9}','{13,8,9}'],
        'only the edges in the deferred term are tested, using the later group and subpath';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
            'MATCH WALK p = (leg = (:`Start`)-[:STEP WHERE PATH_LENGTH(leg) = 1]->{1}(:Gate))
             RETURN EDGE_IDS(p)') AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{7}','{8}'],
        'an anonymous quantified edge can reference a subpath enclosing that term';
    ASSERT (SELECT visits = 2 AND first_id IS NOT NULL FROM gql.query(g,
            'MATCH WALK (:`Start`)-[first:STEP]->(m:Gate)
              ((x)-[step:STEP]->(y) WHERE ELEMENT_ID(x) = ELEMENT_ID(m)
                 AND ELEMENT_ID(step) <> ELEMENT_ID(first)){1}(z)
             WHERE ELEMENT_ID(m) <> ELEMENT_ID(z)
             ORDER BY ELEMENT_ID(first) LIMIT 2
             RETURN MIN(ELEMENT_ID(first)), COUNT(ELEMENT_ID(z))
             GROUP BY () ORDER BY MAX(ELEMENT_ID(z))', '{}', 1)
            AS t(first_id text, visits bigint)),
        'identity expressions use a singleton within an iteration, and vertically aggregate outer singletons';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
            'MATCH ALL SHORTEST ' || pattern || ' WHERE EDGE_IDS(p) = $long RETURN PATH_LENGTH(p)',
            '{"gate":"B","long":[7,16,9,11]}') AS t(hops int)),
        'clause WHERE must not promote a longer path';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
            'MATCH ALL SHORTEST WALK p = (a:`Start`)-[:STEP]->{0,1}(m)-[:STEP]->{1,2}(z:Gate)
             WHERE GRAPH_ID(m) = 1 AND PATH_LENGTH(p) = 2 RETURN PATH_LENGTH(p)')
            AS t(hops int)),
        'interior bindings in WHERE must not change the shortest length for an endpoint pair';
    ASSERT (SELECT count(*) = 2 AND bool_and(hops = 2) FROM gql.query(g,
        'MATCH ALL SHORTEST WALK p = (a:`Start`)-[:STEP]->{0,1}()
               (leg = ()-[:STEP]->{1,2}(z:Gate) WHERE PATH_LENGTH(leg) = 2)
         RETURN PATH_LENGTH(p)') AS t(hops int)),
        'a named subpath body filter qualifies candidates before shortest selection';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ALL SHORTEST WALK p = (a:`Start`)-[:STEP]->{0,1}()
               (leg = ()-[:STEP]->{1,2}(z:Gate))
         WHERE PATH_LENGTH(leg) = 2 RETURN PATH_LENGTH(p)') AS t(hops int)),
        'a clause filter on a named subpath does not change shortest selection';
END;
$$;
DO $$
DECLARE
    g text := 'segmented';
    anonymous text := ' WALK p = (a:`Start`)-[:STEP]->{0,1}()-[:STEP]->{0,1}(z:Gate)';
    named text := ' WALK p = (a:`Start`)-[:STEP]->{0,1}(m)-[:STEP]->{0,1}(z:Gate)';
    mode text;
BEGIN
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
            'MATCH' || anonymous || ' WHERE PATH_LENGTH(p) = 1 RETURN EDGE_IDS(p)')
            AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{7}', '{8}'];
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
            'MATCH ALL SHORTEST' || anonymous || ' RETURN EDGE_IDS(p)', '{}', 2)
            AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{7}', '{8}'],
        'two splits of each path must collapse without losing parallel-edge ties';
    FOREACH mode IN ARRAY ARRAY['SHORTEST 2','ANY 2'] LOOP
        ASSERT ARRAY(SELECT es::text FROM gql.query(g,
                'MATCH ' || mode || anonymous || ' RETURN EDGE_IDS(p)', '{}', 2)
                AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{7}', '{8}'],
            'duplicate splits must not consume the path quota';
    END LOOP;
    ASSERT (SELECT es::text = '{8}' FROM gql.query(g,
            'MATCH ALL SHORTEST' || anonymous ||
            ' RETURN EDGE_IDS(p) ORDER BY EDGE_IDS(p) OFFSET 1 LIMIT 1', '{}', 1) AS t(es gql.graphid[])),
        'duplicate splits must not consume the offset';
    ASSERT (SELECT visits = 2 AND hops = 1 FROM gql.query(g, 'MATCH ALL SHORTEST' || anonymous ||
            ' RETURN COUNT(*), PATH_LENGTH(p) AS hops GROUP BY hops', '{}', 1) AS t(visits bigint,hops int)),
        'split duplicates must not inflate a group count';
    ASSERT (SELECT count(*) = 1 AND bool_and(es::text IN ('{7}', '{8}'))
            FROM gql.query(g, 'MATCH ANY SHORTEST' || anonymous || ' RETURN EDGE_IDS(p)', '{}', 1)
            AS t(es gql.graphid[]));
    ASSERT ARRAY(SELECT mid::bigint FROM gql.query(g,
            'MATCH ALL SHORTEST' || named || ' RETURN GRAPH_ID(m)') AS t(mid gql.graphid) ORDER BY mid)
            = ARRAY[1,1,2,2]::bigint[], 'a different named boundary is a different match';
    ASSERT (SELECT visits = 4 FROM gql.query(g,
        'MATCH ALL SHORTEST WALK (:`Start`)-[:STEP]->{0,1}() (tail = ()-[:STEP]->{0,1}(:Gate))
         RETURN COUNT(*)') AS t(visits bigint)),
        'unprojected named slices distinguish splits of the same full path';
    ASSERT (SELECT visits = 1 FROM gql.query(g,
        'MATCH p = (:`Start`)-[:LOOP]->{0,1}() (middle = ()-[:LOOP]->())-[:LOOP]->{0,1}(:`Start`)
         WHERE PATH_LENGTH(p) = 2 RETURN COUNT(*)') AS t(visits bigint)),
        'different offsets do not distinguish a named slice with the same ordered IDs';
    ASSERT (SELECT count(*) = 1 FROM gql.query(g,
            'MATCH ALL SHORTEST' || named || ' RETURN DISTINCT GRAPH_ID(z)', '{}', 1) AS t(id gql.graphid));
    ASSERT (SELECT hops = 0 AND ns::text = '{1}' AND es::text = '{}' AND mid = '1'
            FROM gql.query(g,
                'MATCH WALK p = (a:`Start`)-[:NO]->{0}(m:`Start` WHERE m.name = ''A'')-[:NO]-{0}(a)
                 RETURN PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p), GRAPH_ID(m)', '{}', 1, 3)
            AS t(hops int, ns gql.graphid[], es gql.graphid[], mid gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH WALK (a:`Start`)-[:NO]->{0}(:Gate)-[:LOOP]->(z) RETURN GRAPH_ID(z)') AS t(id gql.graphid));

    FOREACH mode IN ARRAY ARRAY['WALK','TRAIL','SIMPLE','ACYCLIC'] LOOP
        ASSERT (SELECT count(*) = CASE WHEN mode IN ('WALK','SIMPLE') THEN 1 ELSE 0 END
                AND coalesce(bool_and(es::text = '{7,7}'), true)
            FROM gql.query(g, 'MATCH ' || mode ||
                ' p = (a:`Start`)-[e:STEP WHERE GRAPH_ID(e) = 7]->(b)
                  -[e]-(a)-[:NO]->{0}(z:`Start`) RETURN EDGE_IDS(p)') AS t(es gql.graphid[]));
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH SIMPLE (a:`Start`)-[:LOOP]-{1}(b)-[:STEP]->(c) RETURN GRAPH_ID(c)') AS t(id gql.graphid));
    ASSERT (SELECT count(*) = 1 AND bool_and(es::text = '{13}')
            FROM gql.query(g, 'MATCH WALK p = (a:`Start`)-[:LOOP]-(b)-[:NO]-{0}(z) RETURN EDGE_IDS(p)')
            AS t(es gql.graphid[])), 'an either-direction fixed self-loop is counted once';
END;
$$;
DO $$
DECLARE
    g text := 'segmented';
    q text := 'MATCH WALK p = (a:`Start`)-[:NO]->{0}(a)-[:LOOP]->(z)';
    test_case record;
    actual text;
    total bigint;
BEGIN
    ASSERT (SELECT hops = 1 FROM gql.query(g, q || ' RETURN PATH_LENGTH(p)', '{}', 1, 4) AS t(hops int));
    FOR test_case IN SELECT * FROM (VALUES
        (q || ' WHERE GRAPH_ID(z) = 6 RETURN DISTINCT GRAPH_ID(z)', 100, 3, '54000'),
        ('MATCH WALK (a:`Start`)-[:STEP]->{1}(m)-[:NO]->{0}(z) RETURN GRAPH_ID(z)', 1, 100, '54000'),
        ('MATCH WALK (a)-[:NO]->{0,64}(b)-[]->(c) RETURN GRAPH_ID(c)', 1, 100, '54000'),
        ('MATCH WALK (a)-[:NO]->{0}(b)' || repeat('-[]->()', 8) || ' RETURN GRAPH_ID(b)', 1, 100, '54000'),
        ('MATCH WALK (a)-[e WHERE GRAPH_ID(b) = 1]->{1}(b)-[]->(c) RETURN GRAPH_ID(c)', 1, 100, '54000')
    ) AS cases(statement, row_cap, state_cap, expected)
    LOOP
        actual := NULL;
        BEGIN
            PERFORM * FROM gql.query(g, test_case.statement, '{}', test_case.row_cap, test_case.state_cap)
                AS t(id gql.graphid);
        EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS actual = RETURNED_SQLSTATE;
        END;
        ASSERT actual IS NOT DISTINCT FROM test_case.expected,
            format('query %s returned %s instead of %s', test_case.statement, actual, test_case.expected);
    END LOOP;
    ASSERT (SELECT hops = 64 AND cardinality(es) = 64 AND cardinality(ns) = 65
            FROM gql.query(g, 'MATCH WALK p = (a:`Start`)-[:LOOP]->{63}(b)-[:LOOP]->(c)
                RETURN PATH_LENGTH(p), EDGE_IDS(p), NODE_IDS(p)', '{}', 1, 67)
            AS t(hops int, es gql.graphid[], ns gql.graphid[]));
    WITH made AS MATERIALIZED (SELECT gql.create_edge(g,'1','5','NEW') AS id)
    SELECT count(*) INTO total FROM made CROSS JOIN LATERAL
        gql.query(g, 'MATCH WALK (a:`Start`)-[:NO]->{0}(b)-[:NEW]->(z) RETURN GRAPH_ID(z)',
            jsonb_build_object('dependency',made.id::bigint)) AS t(id gql.graphid);
    ASSERT total = 0, 'segmented reads must retain the outer statement snapshot';
    ASSERT (SELECT id = '5' FROM gql.query(g,
        'MATCH WALK (a:`Start`)-[:NO]->{0}(b)-[:NEW]->(z) RETURN GRAPH_ID(z)') AS t(id gql.graphid));
END;
$$;
DO $$
DECLARE
    g text := 'segmented';
    pattern text := ' p = (root:`Start` WHERE root.name = $`start`)
        ((entry WHERE entry.name = ''A'')-[e:STEP WHERE e.allowed = TRUE]->(:Gate)-[:STEP]->(:`Start`)){0,2}
        (root:`Start`)';
    loop_path text := 'MATCH WALK p = (:`Start`) ((:`Start`)-[:LOOP]->(:`Start`)-[:LOOP]->(:`Start`)){1}';
    filtered text := 'MATCH ALL SHORTEST WALK p = (head = (a:Gate))-[earlier:NO]->{0}()
        ((x)-[e WHERE (GRAPH_ID(e) = $first AND GRAPH_ID(x) = GRAPH_ID(a)) OR GRAPH_ID(e) = $`second`]->
          (y WHERE GRAPH_ID(y) <> GRAPH_ID(a))
          WHERE a.name = ''B'' AND earlier = EDGE_IDS(head)){1,2} (:`Start`)';
    mode text;
    expected int[];
    test_case record;
    actual text;
BEGIN
    FOREACH mode IN ARRAY ARRAY['WALK','TRAIL','SIMPLE','ACYCLIC'] LOOP
        expected := CASE mode WHEN 'WALK' THEN ARRAY[0,2,4] WHEN 'ACYCLIC' THEN ARRAY[0] ELSE ARRAY[0,2] END;
        ASSERT (SELECT array_agg(hops ORDER BY hops) = expected
                    AND bool_and(es::bigint[] = (ARRAY[7,15,7,15]::bigint[])[1:hops]
                        AND ns::bigint[] = (ARRAY[1,2,1,2,1]::bigint[])[1:hops+1]
                        AND root = '1')
                FROM gql.query(g, 'MATCH ' || mode || pattern ||
                    ' RETURN PATH_LENGTH(p), EDGE_IDS(p), NODE_IDS(p), GRAPH_ID(root)', '{"start":"A"}')
                AS t(hops int, es gql.graphid[], ns gql.graphid[], root gql.graphid)),
            'repetition must preserve traversal history across iterations: ' || mode;
    END LOOP;
    ASSERT (SELECT hops = 0 AND id = '1' FROM gql.query(g,
            'MATCH WALK p = (:`Start`) ((:MISSING)-[:STEP]->(:Gate)){0,2} (b:`Start`)
             RETURN PATH_LENGTH(p), GRAPH_ID(b)') AS t(hops int, id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
            'MATCH WALK p = ((:`Start`)-[:STEP]->(:Gate)){2} RETURN PATH_LENGTH(p)') AS t(hops int)),
        'the end node of one iteration must also match the start of the next';
    ASSERT (SELECT array_agg(hops) = ARRAY[1,1] FROM gql.query(g,
            'MATCH p = ((:`Start`)-[:STEP]->(:Gate)){0,1} RETURN PATH_LENGTH(p)') AS t(hops int)),
        'a standalone empty repeated body has no node pattern to match';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
            'MATCH ALL SHORTEST WALK p = (:`Start`)-[:STEP]->
             ((:Gate)-[:STEP]->(:`End`)<-[:BACK]-(:`Finish`)){1,2}-[:BACK]->(:`End`)
             RETURN EDGE_IDS(p)') AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{7,9,11,11}', '{8,9,11,11}'];
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
            'MATCH ALL SHORTEST WALK p = (:`Start`) (()-[:STEP]->()){0,1} (()-[:STEP]-()){0,1} (:Gate)
             RETURN EDGE_IDS(p)') AS t(es gql.graphid[]) ORDER BY t.es) = ARRAY['{7}', '{8}', '{15}'],
        'adjacent repetitions share their boundary and reduce equivalent splits';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
            'MATCH WALK p = (:`Start`)
             ((x)-[e:STEP]->(m)-[f:STEP]->(y)
              WHERE e.allowed = f.allowed AND m.name = $mid AND x.name <> y.name){1} (:`End`)
             RETURN EDGE_IDS(p)', '{"mid":"B"}') AS t(es gql.graphid[])) = ARRAY['{7,9}'],
        'the body WHERE resolves every node and edge against the current iteration';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
            'MATCH WALK p = (:`Start`)
             ((WHERE y.name <> ''B'')-[e:STEP WHERE e.allowed = f.allowed]->()-[f:STEP]->(y)
              WHERE y.name <> ''A''){1} RETURN EDGE_IDS(p)')
            AS t(es gql.graphid[])) = ARRAY['{7,9}'],
        'non-local predicates on anonymous nodes and named edges combine with the body WHERE';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g, filtered || ' RETURN EDGE_IDS(p)',
            '{"first":9,"second":12}') AS t(es gql.graphid[])) = ARRAY['{9,12}'],
        'correlated iteration predicates use an empty completed edge group and reject the direct edge before selection';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
            'MATCH ALL SHORTEST WALK p = (:`Start`)-[first:STEP]->(a:Gate)
             ((WHERE a.name = ''B'' AND first.allowed = TRUE)-[:STEP]->()){1,2} (:`End`) RETURN EDGE_IDS(p)')
            AS t(es gql.graphid[])) = ARRAY['{7,9}'],
        'an outer-only body predicate need not load any iteration binding';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
            'MATCH WALK p = (head = (:`Start`)-[:LOOP]->{0,1}()) (entry = ())
             ((x)-[:STEP WHERE PATH_LENGTH(head) = 1]->(y)
                WHERE x.name <> y.name AND NODE_IDS(entry) = $entry){2} (:`End`)
             RETURN EDGE_IDS(p)', '{"entry":[1]}')
            AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{13,7,9}','{13,8,9}'],
        'inline and body predicates can both read completed slices during each iteration';
    ASSERT (SELECT es::text = '{7,16}' AND starts::text = '{1,2}' AND ends::text = '{2,2}'
            FROM gql.query(g,
            'MATCH ALL SHORTEST WALK p = (:`Start`)
             ((x)-[e:STEP WHERE e.allowed = TRUE AND z.name = ''B'']->(y)
              WHERE PATH_LENGTH(p) = 2 AND y.name = z.name){1,2} (z:Gate)
             RETURN EDGE_IDS(p), x, y') AS t(es gql.graphid[], starts gql.graphid[], ends gql.graphid[])),
        'deferred inline and body predicates must test every iteration before shortest selection';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
            'MATCH WALK p = (:`Start`)-[:LOOP]->{1}()
             ((x)-[e:STEP]->()-[:STEP]->(y) WHERE e.allowed = TRUE
                  AND GRAPH_ID(x) = GRAPH_ID(y) AND later = EDGE_IDS(tail) AND later = $route){2}
             (tail = ()-[later:LOOP]->{1}(:`Start`)) RETURN EDGE_IDS(p)', '{"route":[13]}')
            AS t(es gql.graphid[])) = ARRAY['{13,7,15,7,15,13}'],
        'deferred predicates align multi-hop iterations and use the later slice and group';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
            'MATCH WALK p = (:`Start`) (()-[:LOOP]->() WHERE PATH_LENGTH(p) = 99){0,1} (:`Start`)
             RETURN EDGE_IDS(p)') AS t(es gql.graphid[])) = ARRAY['{}'],
        'a deferred predicate with no local references is vacuously true only at zero repetitions';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
            'MATCH WALK p = (:`Start`) (()-[e:STEP WHERE e.allowed = y.allowed]->(y)
              WHERE PATH_LENGTH(p) = 2){1,2}() RETURN PATH_LENGTH(p)', '{}', 1, 4)
              AS t(hops int)),
        'an iteration-only predicate must still prune unknown matches before the deferred test';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
            'MATCH WALK p = (:`Start`)
             ((x)-[:STEP]->() WHERE x.name = ''B''){0,2} (:`Start`) RETURN EDGE_IDS(p)')
            AS t(es gql.graphid[])) = ARRAY['{}'],
        'a failed iteration must not continue, but zero repetitions do not apply the body WHERE';
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g, filtered ||
            ' SET a.checked = TRUE RETURN GRAPH_ID(a)', '{"first":9,"second":9}') AS t(id gql.graphid));
    ASSERT ARRAY(SELECT id::text FROM gql.execute(g, filtered ||
            ' SET a.checked = TRUE RETURN GRAPH_ID(a)', '{"first":9,"second":12}')
            AS t(id gql.graphid)) = ARRAY['2'], 'bounded write inputs must apply the same body WHERE';
    ASSERT ARRAY(SELECT checked FROM gql.execute(g, filtered ||
            ' INSERT (n:BodyWitness {checked: TRUE}) RETURN n.checked', '{"first":9,"second":12}')
            AS t(checked jsonb)) = ARRAY['true'::jsonb], 'staged INSERT uses completed group lists in body filters';
    ASSERT ARRAY(SELECT es::text FROM gql.execute(g,
            'MATCH ALL SHORTEST WALK p = (:`Start`)
             (()-[e:STEP WHERE e.allowed = TRUE AND z.name = ''B'']->(y)
              WHERE PATH_LENGTH(p) = 2 AND y.name = z.name){1,2}(z:Gate)
             INSERT (n:BodyWitness {checked: TRUE}) RETURN EDGE_IDS(p)')
            AS t(es gql.graphid[])) = ARRAY['{7,16}'],
        'staged INSERT can select a binding using later values from a repeated predicate';
    ASSERT (SELECT id = '1' FROM gql.execute(g,
            'MATCH WALK p = (:`Start`) (()-[:LOOP]->() WHERE PATH_LENGTH(p) = 99){0,1}(z:`Start`)
             SET z.empty_body = TRUE RETURN GRAPH_ID(z)') AS t(id gql.graphid)),
        'zero repetitions skip deferred witness conditions in write inputs';
    ASSERT (SELECT hops = 2 FROM gql.query(g, loop_path || ' RETURN PATH_LENGTH(p)', '{}', 1, 7) AS t(hops int));
    ASSERT (SELECT hops = 64 FROM gql.query(g,
            'MATCH WALK p = (:`Start`) ((:`Start`)-[:LOOP]->(:`Start`)-[:LOOP]->(:`Start`)){32}
             RETURN PATH_LENGTH(p)') AS t(hops int));
    FOR test_case IN SELECT * FROM (VALUES
        (loop_path || ' WHERE PATH_LENGTH(p) = 9 RETURN PATH_LENGTH(p)', 6, '54000'),
        ('MATCH WALK p = (()-[]->()-[]->()){33} RETURN PATH_LENGTH(p)', 100, '54000'),
        ('MATCH WALK p = (()-[]->()){0} RETURN PATH_LENGTH(p)', 100, '22023'),
        ('MATCH WALK p = (()-[]->()){1,} RETURN PATH_LENGTH(p)', 100, '0A000'),
        ('MATCH p = ((:`Start`)-[:LOOP]->*(:`Start`)) RETURN PATH_LENGTH(p)', 100, '0A000'),
        ('MATCH p = ((:`Start`)-[:LOOP]->{32}()-[:LOOP]->{33}()) RETURN PATH_LENGTH(p)', 100, '54000'),
        ('MATCH WALK p = ((()-[]->{1,33}()){2}){2} RETURN PATH_LENGTH(p)', 100, '54000'),
        ('MATCH WALK p = ((()-[]->()){0,1}){1} RETURN PATH_LENGTH(p)', 100, '22023'),
        ('MATCH WALK p = (()-[e]->{1}() WHERE GRAPH_ID(e) = 13){1} RETURN PATH_LENGTH(p)', 100, '0A000'),
        ('MATCH WALK p = (()-[]->{0,1}()){1} RETURN PATH_LENGTH(p)', 100, '22023'),
        ('MATCH WALK p = (()-[]->{1,33}()){2} RETURN PATH_LENGTH(p)', 100, '54000'),
        ('MATCH WALK p = (()-[]->+()){1} RETURN PATH_LENGTH(p)', 100, '0A000'),
        ('MATCH WALK p = (SIMPLE ()-[]->+())+ RETURN PATH_LENGTH(p)', 100, '0A000'),
        ('MATCH WALK p = (:`Start`)-[e]->{1}() (()-[]->() WHERE GRAPH_ID(e) = 7){1} RETURN PATH_LENGTH(p)', 100, '42804'),
        ('MATCH WALK p = ((a)-[a]->()){1} RETURN PATH_LENGTH(p)', 100, '42712'),
        ('MATCH WALK p = (()-[e WHERE e.allowed = TRUE]->()){1} WHERE GRAPH_ID(e) = 7 RETURN PATH_LENGTH(p)', 100, '42804')
    ) AS cases(statement, state_cap, expected)
    LOOP
        actual := NULL;
        BEGIN
            PERFORM * FROM gql.query(g, test_case.statement, '{}', 100, test_case.state_cap) AS t(hops int);
        EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS actual = RETURNED_SQLSTATE;
        END;
        ASSERT actual IS NOT DISTINCT FROM test_case.expected,
            format('query %s returned %s instead of %s', test_case.statement, actual, test_case.expected);
    END LOOP;
END;
$$;
DO $$
DECLARE
    g constant text := 'segmented';
    cycling constant text :=
        ' WALK p = (:`Start`)-[:LOOP]->{64,}()-[e:STEP WHERE e.allowed = TRUE]->(:Gate)';
    eligible constant text :=
        ' WALK p = (:Gate)-[e:STEP WHERE e.allowed = TRUE AND GRAPH_ID(e) <> 15 AND GRAPH_ID(e) <> 16]->';
BEGIN
    ASSERT ARRAY(SELECT hops FROM gql.query(g, 'MATCH SHORTEST 3 GROUPS' || cycling ||
        ' RETURN PATH_LENGTH(p)', '{}', 3, 20000) AS t(hops int) ORDER BY hops) = ARRAY[65,66,67],
        'multi-term unbounded search finds distinct lengths beyond 64 hops';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
        'MATCH ALL SHORTEST WALK p = (:`Start`)-[:LOOP]->*()-[:STEP]->(:Gate) RETURN EDGE_IDS(p)')
        AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{7}','{8}'],
        'a zero-hop prefix can be shortest, and both parallel edges are kept';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ALL SHORTEST WALK p = (:`Start`)-[:LOOP]->*()-[:STEP]->(:Gate)
         WHERE PATH_LENGTH(p) > 1 RETURN PATH_LENGTH(p)') AS t(hops int)),
        'post-selection WHERE does not refill a segmented quota';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ANY 0' || cycling || ' RETURN PATH_LENGTH(p)', '{}', 1, 1) AS t(hops int)),
        'a zero quota needs no traversal';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH SHORTEST 3 GROUPS WALK p = (:`Start`)-[:LOOP]->+()-[:BACK]->(:`Start`)
         RETURN EDGE_IDS(p)') AS t(es gql.graphid[])),
        'a reachable cycle with no accepting suffix terminates';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
        'MATCH ALL SHORTEST' || eligible || '+()-[:BACK]->() RETURN EDGE_IDS(p)')
        AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{9,10,11}','{9,12}'],
        'shortest selection partitions by the final endpoint, not the unbounded term boundary';
    ASSERT ARRAY(SELECT hops FROM gql.query(g,
        'MATCH SHORTEST 3 GROUPS WALK p = ((:`Start`)-[:LOOP]->(:`Start`))* RETURN PATH_LENGTH(p)')
        AS t(hops int) ORDER BY hops) = ARRAY[1,2,3],
        'standalone empty repetitions do not consume the first length group';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
        'MATCH SHORTEST 5 WALK p = (:`Start`)-[:NO]->*()-[:STEP]->(:Gate) RETURN EDGE_IDS(p)')
        AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{7}','{8}'],
        'finite partitions underfill the path quota';
    ASSERT ARRAY(SELECT hops FROM gql.query(g,
        'MATCH SHORTEST 2 GROUPS WALK p = (:`Start`) (()-[:LOOP]->())* ()-[:STEP]->(:Gate)
         RETURN DISTINCT PATH_LENGTH(p) ORDER BY PATH_LENGTH(p)') AS t(hops int)) = ARRAY[1,2],
        'the termination bound covers unbounded subpath repetitions as well as edge terms';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
        'MATCH p = ALL SHORTEST (:`Start`)-[:LOOP]->*()-[:STEP]->(m:Gate),
               q = ANY (m)-[hop:STEP WHERE GRAPH_ID(hop) = 9]->+(:`End`) RETURN EDGE_IDS(p)')
        AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{7}','{8}'],
        'each unbounded pattern selects independently before the shared binding join';
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH p = ALL SHORTEST (:`Start`)-[:LOOP]->*()-[:STEP]->(m:Gate),
                   q = ANY (m)-[hop:STEP WHERE GRAPH_ID(hop) = 9]->+(:`End`) RETURN EDGE_IDS(p)', '{}', 2, 8)
            AS t(es gql.graphid[]);
        RAISE EXCEPTION 'composed regular walks exceeded their shared prefix budget';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (8)') > 0, SQLERRM;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH SHORTEST 3 GROUPS' || cycling ||
            ' RETURN PATH_LENGTH(p) LIMIT 0', '{}', 1, 15) AS t(hops int);
        RAISE EXCEPTION 'a segmented walk exceeded its prefix budget without raising an error';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (15)') > 0, SQLERRM;
    END;
    ASSERT ARRAY(SELECT depth FROM gql.query(g,
        'MATCH SHORTEST 2 GROUPS WALK p = (:`Start`)-[:LOOP]->*()-[:STEP WHERE PATH_LENGTH(p) >= $`min`]->(:Gate)
         RETURN PATH_LENGTH(p) AS depth ORDER BY depth', '{"min":67}', 4, 2000) AS t(depth int))
        = ARRAY[67,67,68,68], 'the bound retains the required lengths before and after the cutoff';
    ASSERT ARRAY(SELECT depth FROM gql.query(g,
        'MATCH ALL SHORTEST WALK p = (:`Start`)-[:LOOP]->*()-[:STEP]->(:Gate WHERE PATH_LENGTH(p) = 5)
         RETURN PATH_LENGTH(p)') AS t(depth int)) = ARRAY[5,5],
        'length-qualified shortest matches keep parallel suffix ties';
    ASSERT (SELECT ids = ARRAY['13','13','7']::gql.graphid[] FROM gql.query(g,
        'MATCH ANY WALK p = (:`Start`)-[:LOOP]->*()-[:STEP WHERE EDGE_IDS(p) = $ids]->(:Gate)
         RETURN EDGE_IDS(p)', '{"ids":[13,13,7]}') AS t(ids gql.graphid[])),
        'full-path ID restrictions retain matching histories within their finite length';
    ASSERT (SELECT ids = ARRAY['7']::gql.graphid[] FROM gql.query(g,
        'MATCH ALL SHORTEST WALK p = (a:`Start` WHERE a.name <> b.name)-[e:LOOP WHERE b.name = ''B'']->*()
         -[s:STEP WHERE s.allowed = TRUE AND b.name = ''B'']->(b:Gate) RETURN EDGE_IDS(p)')
        AS t(ids gql.graphid[])), 'singleton captures survive cuts through unbounded terms';
    ASSERT ARRAY(SELECT hops FROM gql.query(g,
        'MATCH SHORTEST 2 GROUPS WALK p = (a:`Start`)-[:LOOP]->*()-[:LOOP]->(a)
         RETURN PATH_LENGTH(p) ORDER BY PATH_LENGTH(p)') AS t(hops int)) = ARRAY[1,2],
        'finite ranking preserves a repeated endpoint outside the unbounded term';
    ASSERT (SELECT es::text = '{13,13,13}' FROM gql.query(g,
        'MATCH ANY SHORTEST WALK p = (:`Start`)-[x:LOOP]->()-[:LOOP]->+()-[x:LOOP]->(:`Start`)
         RETURN EDGE_IDS(p)') AS t(es gql.graphid[])),
        'an intervening unbounded segment does not erase a fixed edge equality';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ANY WALK p = (leg = (:`Start`)-[:LOOP]->*())-[:STEP WHERE EDGE_IDS(p) = EDGE_IDS(leg)]->(:Gate)
         RETURN PATH_LENGTH(p)') AS t(hops int)),
        'the complete list cannot equal a contained list that omits its final edge';
END;
$$;
DO $$
DECLARE
    g constant text := 'segmented';
    variable_body constant text := 'MATCH ALL SHORTEST WALK p = (:`Start`)
        (lap = (opt = ()-[:LOOP]->{0,1}())-[loop:LOOP]->()
         WHERE PATH_LENGTH(lap) = PATH_LENGTH(opt) OR PATH_LENGTH(p) >= 3){2} (z:`Start`)';
    zero_body constant text := 'MATCH WALK p = (:`Start`)
        (()-[:NO]->{0,1}()-[:LOOP]->()){2} (:`Start`) RETURN PATH_LENGTH(p)';
    optional_hop constant text := 'MATCH WALK p = (:`Start`)
        ((prefix = ()-[:LOOP]->())-[:LOOP WHERE EDGE_IDS(prefix) = $one AND PATH_LENGTH(p) = 3]->{0,1}()){2}
        (:`Start`) RETURN PATH_LENGTH(p)';
    named_hop constant text := 'MATCH WALK p = (:`Start`)
        (()-[e:LOOP WHERE GRAPH_ID(e) = 13]->{0,1}()-[:LOOP]->()){2}
        (:`Start`) WHERE PATH_LENGTH(p) = 3';
BEGIN
    ASSERT (SELECT count(*) = 2 AND bool_and(cardinality(ids) = 2)
                   AND count(*) FILTER (WHERE ids = ARRAY['[]','["13"]']::jsonb[]) = 1
                   AND count(*) FILTER (WHERE ids = ARRAY['["13"]','[]']::jsonb[]) = 1
        FROM gql.query(g, named_hop || ' RETURN e') AS t(ids jsonb[])),
        'nested edge groups distinguish equal paths split into different ragged lists';
    ASSERT (SELECT count(*) = 2 AND bool_and((members[1]->0->>'label' = 'LOOP' AND members[2] = '[]')
                                   OR (members[2]->0->>'label' = 'LOOP' AND members[1] = '[]'))
        FROM gql.query(g, named_hop || ' RETURN GROUP_ELEMENTS(e)') AS t(members jsonb[])),
        'nested edge values hydrate one JSON array per iteration, including empty members';
    ASSERT (SELECT count(*) = 2 AND bool_and(cardinality(ids) = 2)
        FROM gql.query(g, 'MATCH p = (a:`Start`)
             (()-[e:LOOP WHERE GRAPH_ID(e) = 13 AND GRAPH_ID(m) = GRAPH_ID(a) AND GRAPH_ID(z) = 1]->{0,1}(m)
               -[:LOOP]->()){2} (z:`Start`) WHERE PATH_LENGTH(p) = 3 RETURN e') AS t(ids jsonb[])),
         'each named hop can test same-iteration and final-path bindings';
    ASSERT (SELECT ids = ARRAY['[]','[]']::jsonb[] FROM gql.query(g,
        'MATCH (:`Start`) (()-[e:LOOP WHERE GRAPH_ID(e) <> 13 OR GRAPH_ID(z) = 2]->{0,1}()-[:LOOP]->()){2}
         (z:`Start`) RETURN e') AS t(ids jsonb[])),
         'a failing non-local hop test rejects nonempty terms, but not zero-hop terms';
    ASSERT (SELECT count(*) = 2 AND bool_and(cardinality(ids) = 2)
                   AND bool_and(CASE WHEN ids[1] = '[]'
                                     THEN labels = ARRAY['[]','["LOOP"]']::jsonb[] AND mapped[2] = '[null]'
                                     ELSE labels = ARRAY['["LOOP"]','[]']::jsonb[] AND mapped[1] = '[null]'
                                END)
        FROM gql.execute(g, named_hop || ' INSERT (:BodyWitness) RETURN e, LABEL(e), CAST(e.missing AS INTEGER)',
            '{}', 2, 2, 2) AS t(ids jsonb[], labels jsonb[], mapped jsonb[])),
        'staged INSERT maps scalars and missing properties without flattening the nested binding';
    ASSERT (SELECT count(*) = 2 AND bool_and(cardinality(a) + cardinality(b) = 1)
        FROM gql.query(g, 'MATCH p = (:`Start`)
             (()-[a:NO]->{0,1}()-[:LOOP]->()){0,1} (()-[b:NO]->{0,1}()-[:LOOP]->()){0,1} (:`Start`)
             WHERE PATH_LENGTH(p) = 1 RETURN a, b') AS t(a jsonb[], b jsonb[])),
        'empty members in adjacent groups cannot be mistaken for other groups'' delimiters';
    ASSERT ARRAY(
        SELECT CASE WHEN cardinality((laps[1]).edges) = 2 AND cardinality((opts[1]).edges) = 1
                          AND cardinality((laps[2]).edges) = 1 AND cardinality((opts[2]).edges) = 0 THEN 21
                    WHEN cardinality((laps[1]).edges) = 1 AND cardinality((opts[1]).edges) = 0
                          AND cardinality((laps[2]).edges) = 2 AND cardinality((opts[2]).edges) = 1 THEN 12
               END AS widths
        FROM gql.query(g, variable_body || ' RETURN GROUP_PATHS(lap), GROUP_PATHS(opt)')
            AS t(laps gql.path_value[], opts gql.path_value[])
        WHERE cardinality(laps) = 2 AND cardinality(opts) = 2
          AND ((opts[1]).nodes[1]).id = '1' AND ((opts[2]).nodes[1]).id = '1'
        ORDER BY widths) = ARRAY[12,21], 'iteration widths qualify before selection and distinguish path groups';
    ASSERT (SELECT n = 1 FROM gql.query(g,
        'MATCH WALK p = (:`Start`) (()-[:LOOP]->{0,1}()-[:LOOP]->()){2} (:`Start`)
         WHERE PATH_LENGTH(p) = 3 RETURN COUNT(*)') AS t(n bigint)),
        'different boundaries alone do not distinguish matches';
    ASSERT ARRAY(SELECT hops FROM gql.query(g,
        'MATCH WALK p = (:`Start`)
         ((SIMPLE ()-[:LOOP]->{1,2}())-[:NO]->{0,1}() WHERE PATH_LENGTH(p) >= 2){2} (:`Start`)
         RETURN PATH_LENGTH(p)') AS t(hops int)) = ARRAY[2],
        'local SIMPLE uses the beginning of each variable-width range';
    ASSERT ARRAY(SELECT edges::text FROM gql.query(g,
        'MATCH WALK (enclosed = TRAIL (:`Start`) (()-[:NO]->{0,1}()-[:LOOP]->())+ (:`Start`))
         RETURN EDGE_IDS(enclosed)') AS t(edges gql.graphid[])) = ARRAY['{13}'],
        'a parenthesized mode covering the whole repetition bounds even variable-width iterations';
    ASSERT (SELECT es::text = '{13,13,13}' FROM gql.query(g,
        'MATCH ALL SHORTEST WALK p = (:`Start`)
         ((opt = ()-[:LOOP]->{0,1}())-[loop:LOOP]->()
          WHERE EDGE_IDS(opt) = $one){1,2} ()-[:LOOP]->(:`Start`)
         RETURN EDGE_IDS(p)', '{"one":[13]}') AS t(es gql.graphid[])),
        'an iteration-local ID predicate sees the actual inner term before selection';
    ASSERT ARRAY(SELECT hops FROM gql.query(g, optional_hop, '{"one":[13]}') AS t(hops int)
        ORDER BY hops) = ARRAY[2,3],
        'a quantified inner edge predicate qualifies only nonempty spans of each iteration';
    ASSERT ARRAY(SELECT hops FROM gql.query(g, optional_hop, '{"one":[]}') AS t(hops int)) = ARRAY[2],
        'local and deferred conjuncts are both skipped at zero hops';
    ASSERT (SELECT hops = 2 FROM gql.query(g, zero_body, '{}', 1, 10) AS t(hops int));
    BEGIN
        PERFORM FROM gql.query(g, zero_body, '{}', 1, 9) AS t(hops int);
        RAISE EXCEPTION 'a zero-hop inner boundary did not consume a state';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT id = '1' FROM gql.execute(g,
        'MATCH TRAIL (:`Start`) (()-[:LOOP]->+()){1} (z) SET z.inner_unbounded = TRUE RETURN GRAPH_ID(z)')
        AS t(id gql.graphid));
    ASSERT (SELECT cardinality(ids) = 1 FROM gql.execute(g,
        'MATCH p = WALK (:`Start`) (()-[:LOOP]->()-[:LOOP WHERE z.name = ''wrong'']-> {0,1}()){1} (z:`Start`)
         SET z.`optional` = TRUE RETURN EDGE_IDS(p)', '{}', 1, 1) AS t(ids gql.graphid[])),
        'a zero-hop optional term does not impose its target predicate on the update';
    ASSERT (SELECT id::text = '1' FROM gql.execute(g, variable_body ||
        ' SET z.nested_checked = TRUE RETURN GRAPH_ID(z)') AS t(id gql.graphid)),
        'bounded writes recheck the target independently of the qualified variable-width witness';
    ASSERT ARRAY(SELECT cardinality((legs[1]).edges) FROM gql.execute(g, variable_body ||
        ' INSERT (:BodyWitness) RETURN GROUP_PATHS(lap)', '{}', 2, 2, 2) AS t(legs gql.path_value[])
        ORDER BY cardinality((legs[1]).edges)) = ARRAY[1,2],
        'staged INSERT retains each selected witness''s iteration boundaries';
END;
$$;
DO $$
DECLARE
    g constant text := 'segmented';
    small_graph constant text := 'nested_walk';
    ragged constant text := 'MATCH WALK p = (:`Start`)
        (()-[:LOOP]->() (leg = (j:`Start`)-[e:LOOP]->(j)){0,1}){2} (:`Start`)
        WHERE PATH_LENGTH(p) = 3';
    repeated constant text := 'MATCH WALK p = (:`Start`) ((()-[:LOOP]->()){1}){2}
        (:`Start`) RETURN PATH_LENGTH(p)';
    qualified constant text := 'MATCH ALL SHORTEST WALK p = (:`Start`)
        (leg = (a) (hop = (x)-[e:STEP WHERE e.allowed = TRUE AND x.name = a.name]->(y)
            WHERE PATH_LENGTH(leg) = 1 AND GRAPH_ID(y) = GRAPH_ID(b) AND z.name = ''C''){1} (b)){2} (z:`End`)';
    witness_cycle constant text := 'MATCH p = ANY SHORTEST WALK (:`Start`)-[:LOOP]->+(:`Start`),
        q = ANY SHORTEST TRAIL (:`Start`)-[:LOOP]->+(:`Start`)
        WHERE PATH_LENGTH(p) = PATH_LENGTH(q)';
BEGIN
    ASSERT (SELECT count(*) = 2
                   AND count(*) FILTER (WHERE ids = ARRAY['[]','["13"]']::jsonb[]) = 1
                   AND count(*) FILTER (WHERE ids = ARRAY['["13"]','[]']::jsonb[]) = 1
                   AND bool_and(CASE WHEN ids[1] = '[]'
                       THEN vertices = ARRAY['[]','["1"]']::jsonb[] AND labels = ARRAY['[]','["LOOP"]']::jsonb[]
                            AND legs[1] = '[]' AND jsonb_array_length(legs[2]->0->'edges') = 1
                       ELSE vertices = ARRAY['["1"]','[]']::jsonb[] AND labels = ARRAY['["LOOP"]','[]']::jsonb[]
                            AND legs[2] = '[]' AND jsonb_array_length(legs[1]->0->'edges') = 1 END)
        FROM gql.query(g, ragged || ' RETURN e, j, LABEL(e), GROUP_PATHS(leg)')
            AS t(ids jsonb[], vertices jsonb[], labels jsonb[], legs jsonb[])),
        'equal edge paths retain different per-parent invocations, including empty lists';
    ASSERT (SELECT n = 1 FROM gql.query(g,
        'MATCH WALK p = (:`Start`) (()-[:LOOP]->() (()-[:LOOP]->()){0,1}){2} (:`Start`)
         WHERE PATH_LENGTH(p) = 3 RETURN COUNT(*)') AS t(n bigint)),
        'invisible split boundaries do not distinguish matches';
    ASSERT (SELECT elements = 2 AND paths = 2 FROM gql.query(g, ragged ||
        ' RETURN COUNT(DISTINCT GROUP_ELEMENTS(e)), COUNT(DISTINCT GROUP_PATHS(leg))')
        AS t(elements bigint, paths bigint)), 'identity aggregates compare the hierarchy, not flattened IDs';
    ASSERT ARRAY(SELECT counts::text FROM gql.query(g, ragged || ' RETURN COUNT(e) AS counts ORDER BY counts')
        AS t(counts bigint[])) = ARRAY['{0,1}','{1,0}'],
        'a nested fixed edge group reduces each child invocation separately';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g, qualified || ' RETURN EDGE_IDS(p)') AS t(es gql.graphid[])) =
        ARRAY['{7,9}'], 'a child predicate uses its own ancestor iteration and the final endpoint before selection';
    ASSERT ARRAY(SELECT es::text FROM gql.execute(g, qualified ||
        ' SET z.nested_checked = TRUE RETURN EDGE_IDS(p)') AS t(es gql.graphid[])) = ARRAY['{7,9}'],
        'an atomic update consumes the same qualified nested witness';
    ASSERT (SELECT count(*) = 2 AND bool_and((ids[1] = '[]' AND members[1] = '[]' AND members[2]->0->>'id' = '13')
                                         OR (ids[2] = '[]' AND members[2] = '[]' AND members[1]->0->>'id' = '13'))
        FROM gql.execute(g, ragged || ' INSERT (:NestedWitness) RETURN e, GROUP_ELEMENTS(e)',
            '{}', 2, 2, 2) AS t(ids jsonb[], members jsonb[])),
        'staged INSERT hydrates the original nested element groups';
    ASSERT (SELECT count(*) = 2 AND bool_and(gate = '2' AND
                  ((ids[1] = '[]' AND legs[1] = '[]' AND jsonb_array_length(legs[2]) = 1)
                OR (ids[2] = '[]' AND legs[2] = '[]' AND jsonb_array_length(legs[1]) = 1)))
        FROM gql.execute(g, replace(ragged, 'WHERE PATH_LENGTH(p)', ', (u:Gate) WHERE PATH_LENGTH(p)') ||
            ' INSERT (:NestedWitness) RETURN e, GROUP_PATHS(leg), GRAPH_ID(u)', '{}', 2, 2, 2)
            AS t(ids jsonb[], legs jsonb[], gate gql.graphid)),
        'composed INSERT retains nested values from the correct MATCH path';
    ASSERT (SELECT ids = ARRAY['[["13"],["13"]]','[["13"],["13"]]']::jsonb[] FROM gql.query(g,
        'MATCH WALK (:`Start`) ((((:`Start`)-[e:LOOP]->(:`Start`)){1}){2}){2} (:`Start`) RETURN e') AS t(ids jsonb[])),
        'three repetition levels survive witness encoding and decoding';
    ASSERT (SELECT count(*) = 2 AND bool_and(ids = ARRAY['[[]]','[]']::jsonb[] OR ids = ARRAY['[]','[[]]']::jsonb[])
        FROM gql.query(g, 'MATCH WALK p = (:`Start`)
            (()-[:LOOP]->() (()-[e:LOOP]->{0,1}()-[:LOOP]->()){0,1}){2} (:`Start`)
            WHERE PATH_LENGTH(p) = 3 RETURN e') AS t(ids jsonb[])),
        'a child with zero iterations is distinct from one with an empty quantified edge list';
    ASSERT ARRAY(SELECT hops FROM gql.query(g,
        'MATCH WALK p = (:`Start`) (SIMPLE (()-[:LOOP]->()){1,2}){2} (:`Start`)
         RETURN PATH_LENGTH(p)') AS t(hops int)) = ARRAY[2],
        'a parent mode restricts every child hop and restarts only at the next parent iteration';
    PERFORM gql.create_graph(small_graph);
    PERFORM FROM gql.execute(small_graph, 'INSERT (n:`Start`) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    PERFORM gql.create_edge(small_graph, '1', '1', 'LOOP');
    ASSERT ARRAY(SELECT hops FROM gql.query(small_graph,
        'MATCH ALL SHORTEST WALK p = (:`Start`) ((()-[:LOOP]->())+){2} (:`Start`)
         RETURN PATH_LENGTH(p)', '{}', 1, 2500) AS t(hops int)) = ARRAY[2],
        'finite selection terminates with unbounded child counts';
    ASSERT (SELECT hops = 5 AND tail = 1 FROM gql.query(small_graph,
        'MATCH ALL SHORTEST WALK p = (:`Start`)-[:LOOP]->*()
             (tail = TRAIL ()-[:LOOP]->{1,2}(:`Start`) WHERE PATH_LENGTH(p) >= 5)
         RETURN PATH_LENGTH(p), PATH_LENGTH(tail)') AS t(hops int, tail int)),
        'finite selection can pump the open WALK without pumping through a local TRAIL';
    ASSERT (SELECT hops = 70 AND part_hops = 8 FROM gql.query(small_graph,
        'MATCH ALL SHORTEST WALK p = (:`Start`)-[:LOOP]->{61}()
             (part = ()-[:LOOP]->+() WHERE PATH_LENGTH(part) >= $`min`)
             ()-[:LOOP]->(:`Start`)
         RETURN PATH_LENGTH(p), PATH_LENGTH(part)', '{"min":8}', 1, 20000)
        AS t(hops int, part_hops int)),
        'a top-level slice counts only its own hops before ranking the full path';
    ASSERT (SELECT hops = 4 FROM gql.query(small_graph,
        'MATCH ALL SHORTEST WALK p = (:`Start`)-[:LOOP]->()
             (part = ()-[:LOOP]->+())
             (()-[:LOOP]->(:`Start`) WHERE EDGE_IDS(part) = $edges AND NODE_IDS(part) = $nodes)
         RETURN PATH_LENGTH(p)', '{"edges":[2,2],"nodes":[1,1,1]}', 1, 2000) AS t(hops int)),
        'a later inline predicate compares a slice rather than the whole path';
    ASSERT NOT EXISTS (SELECT FROM gql.query(small_graph,
        'MATCH ANY SHORTEST WALK p = (:`Start`)-[:LOOP]->()
             (part = ()-[:LOOP]->+() WHERE EDGE_IDS(part) = $missing)
             ()-[:LOOP]->(:`Start`) RETURN PATH_LENGTH(p)', '{"missing":[99]}', 1, 2000) AS t(n int)),
        'an impossible top-level slice test terminates on a cycle';
    ASSERT ARRAY(SELECT format('%s:%s', p, q) FROM gql.query(small_graph,
        'MATCH p = ALL WALK (:`Start`)-[:LOOP WHERE PATH_LENGTH(q) = PATH_LENGTH(p)]->{1,3}(:`Start`),
               q = (:`Start`)-[:LOOP]->{2,3}(:`Start`)
         RETURN PATH_LENGTH(p), PATH_LENGTH(q)', '{}', 2, 2000) AS t(p int,q int) ORDER BY q)
        = ARRAY['2:2','3:3'],
        'each non-selective path can qualify against the length of another path';
    ASSERT (SELECT p = 4 AND q = 3 FROM gql.query(small_graph,
        'MATCH p = ALL WALK (:`Start`)
             (part = ()-[:LOOP]->{1,3}() WHERE PATH_LENGTH(part) >= PATH_LENGTH(q)){1}
             ()-[:LOOP]->(:`Start`),
               q = (:`Start`)-[:LOOP]->{3}(:`Start`)
         RETURN PATH_LENGTH(p), PATH_LENGTH(q)', '{}', 1, 2000) AS t(p int,q int)),
        'the iteration-local comparison uses the external bounded witness';
    ASSERT NOT EXISTS (SELECT FROM gql.query(small_graph,
        'MATCH ANY SHORTEST WALK p = (part = (:`Start`)-[:LOOP]->{3,}())
             (tail = ()-[:LOOP]->{2}(:`Start`) WHERE PATH_LENGTH(part) <= PATH_LENGTH(tail))
         RETURN PATH_LENGTH(p)', '{}', 1, 2000) AS t(n int)),
        'a bounded slice in the same path can prove no qualifying walk on a cycle';
    ASSERT (SELECT hops = 2 AND part_hops = 1 FROM gql.query(small_graph,
        'MATCH ALL SHORTEST WALK p = (part = (:`Start`)-[:LOOP]->+())
             -[:LOOP]->*(:`Start` WHERE PATH_LENGTH(p) > PATH_LENGTH(part))
         RETURN PATH_LENGTH(p), PATH_LENGTH(part)', '{}', 1, 2000) AS t(hops int, part_hops int)),
        'the shared unbounded prefix cancels, and the remaining unbounded tail must be nonempty';
    ASSERT NOT EXISTS (SELECT FROM gql.query(small_graph,
        'MATCH ANY SHORTEST WALK p = (part = (:`Start`)-[:LOOP]->+())
             -[:LOOP]->{1,2}(:`Start` WHERE PATH_LENGTH(p) = PATH_LENGTH(part))
         RETURN PATH_LENGTH(p)', '{}', 1, 2000) AS t(n int)),
        'the positive bounded remainder makes equality of the two unbounded lengths impossible';
    ASSERT NOT EXISTS (SELECT FROM gql.query(small_graph,
        'MATCH ANY SHORTEST WALK p = (part = (:`Start`)-[:LOOP]->+(:`Start`) WHERE EDGE_IDS(p) <> EDGE_IDS(part))
         RETURN PATH_LENGTH(p)', '{}', 1, 2000) AS t(n int)),
        'unbounded ID lists of the same kind and span cannot differ';
    ASSERT (SELECT hops = 2 AND part_hops = 1 FROM gql.query(small_graph,
        'MATCH ANY SHORTEST WALK p = (:`Start`)-[:LOOP]->*()
             (part = ()-[:LOOP]->+(:`Start`) WHERE EDGE_IDS(part) <> EDGE_IDS(p) AND p <> part)
         RETURN PATH_LENGTH(p), PATH_LENGTH(part)', '{}', 1, 2000) AS t(hops int, part_hops int)),
        'contained unbounded identity and edge-list inequalities require a nonempty prefix';
    ASSERT NOT EXISTS (SELECT FROM gql.query(small_graph,
        'MATCH ANY SHORTEST WALK p = (part = (:`Start`)-[:LOOP]->+())
             -[:LOOP]->+(:`Start` WHERE NODE_IDS(part) = NODE_IDS(p))
         RETURN PATH_LENGTH(p)', '{}', 1, 2000) AS t(n int)),
        'a contained unbounded node list cannot equal a path with a positive suffix';
    ASSERT (SELECT hops = 1 FROM gql.query(small_graph,
        'MATCH ANY SHORTEST WALK p = (:`Start`)
             (lap = (part = ()-[:LOOP]->+())-[:LOOP]->*() WHERE part = lap){1} (:`Start`)
         RETURN PATH_LENGTH(p)', '{}', 1, 2000) AS t(hops int)),
        'contained identity inside an iteration allows an empty suffix';
    BEGIN
        PERFORM FROM gql.query(small_graph,
            'MATCH ANY SHORTEST WALK p = (head = (:`Start`)-[:LOOP]->+())
                 (tail = ()-[:LOOP]->+(:`Start`) WHERE EDGE_IDS(head) = EDGE_IDS(tail))
             RETURN PATH_LENGTH(p)') AS t(n int);
        RAISE EXCEPTION 'disjoint unbounded ID lists bypassed the finite-control proof';
    EXCEPTION WHEN feature_not_supported THEN
        ASSERT strpos(SQLERRM, 'cannot qualify this inline predicate') > 0;
    END;
    BEGIN
        PERFORM FROM gql.query(small_graph,
            'MATCH ANY SHORTEST WALK p = (head = (:`Start`)-[:LOOP]->+())
                 (tail = ()-[:LOOP]->+(:`Start`) WHERE PATH_LENGTH(head) = PATH_LENGTH(tail))
             RETURN PATH_LENGTH(p)') AS t(n int);
        RAISE EXCEPTION 'a comparison of disjoint unbounded lengths bypassed the finite-control proof';
    EXCEPTION WHEN feature_not_supported THEN
        ASSERT strpos(SQLERRM, 'cannot qualify this inline predicate') > 0;
    END;
    ASSERT (SELECT p = 1 AND q = 1 FROM gql.query(small_graph,
        witness_cycle || ' RETURN PATH_LENGTH(p), PATH_LENGTH(q)', '{}', 1, 100) AS t(p int, q int)),
        'clause WHERE can compare the selected WALK and TRAIL lengths';
    ASSERT ARRAY(SELECT format('%s:%s', p, q) FROM gql.query(small_graph,
        'MATCH p = SHORTEST 2 WALK GROUPS (:`Start`)-[:LOOP]->+(:`Start` WHERE PATH_LENGTH(p) >= 70),
               q = SHORTEST 2 WALK GROUPS (:`Start`)-[:LOOP]->+(:`Start` WHERE PATH_LENGTH(q) >= 70)
         WHERE PATH_LENGTH(p) = PATH_LENGTH(q) RETURN PATH_LENGTH(p), PATH_LENGTH(q)',
         '{}', 2, 2000) AS t(p int, q int) ORDER BY q)
        = ARRAY['70:70','71:71'], 'composed paths select independently beyond the syntactic hop limit';
    ASSERT NOT EXISTS (SELECT FROM gql.query(small_graph,
        'MATCH p = ANY SHORTEST WALK (:`Start`)-[:LOOP]->{2,}(:`Start`),
               q = ANY SHORTEST SIMPLE (:`Start`)-[:LOOP]->+(:`Start`)
         WHERE PATH_LENGTH(p) <= PATH_LENGTH(q) RETURN PATH_LENGTH(p)', '{}', 1, 100) AS t(hops int)),
        'a clause-level comparison can reject the selected cyclic WALK';
    BEGIN
        PERFORM FROM gql.query(small_graph,
            'MATCH p = ALL SHORTEST WALK (:`Start`)-[:LOOP WHERE PATH_LENGTH(p) = PATH_LENGTH(q)]->+(:`Start`),
                   q = (:`Start`)-[:LOOP]->{2,3}(:`Start`) RETURN PATH_LENGTH(p)') AS t(hops int);
        RAISE EXCEPTION 'a selective hop accepted another path variable';
    EXCEPTION WHEN undefined_column THEN
        ASSERT strpos(SQLERRM, 'GQL selective path cannot reference variable "q"') > 0;
    END;
    BEGIN
        PERFORM FROM gql.query(small_graph,
            'MATCH p = ANY SHORTEST WALK (:`Start`)
                (part = ()-[:LOOP]->+() WHERE PATH_LENGTH(part) >= PATH_LENGTH(q)){1} (:`Start`),
                   q = (:`Start`)-[:LOOP]->{3}(:`Start`) RETURN PATH_LENGTH(p)') AS t(hops int);
        RAISE EXCEPTION 'a repeated predicate of a selective path accepted an external reference';
    EXCEPTION WHEN undefined_column THEN
        ASSERT strpos(SQLERRM, 'GQL selective path cannot reference variable "q"') > 0;
    END;
    BEGIN
        PERFORM FROM gql.query(small_graph,
            'MATCH p = ALL SHORTEST (:`Start` WHERE PATH_LENGTH(leg) = 1),
                   (:`Start`) (leg = ()-[:LOOP]->()){1} (:`Start`) RETURN PATH_LENGTH(p)') AS t(hops int);
        RAISE EXCEPTION 'a selective path accepted a subpath declared only in another repetition';
    EXCEPTION WHEN undefined_column THEN
        ASSERT strpos(SQLERRM, 'GQL selective path cannot reference variable "leg"') > 0;
    END;
    ASSERT (SELECT hops = 4 AND cardinality(xs) = 4 FROM gql.query(small_graph,
        'MATCH ALL SHORTEST WALK p = (:`Start`) ((x)-[:LOOP]->(x))+
             (:`Start` WHERE PATH_LENGTH(p) = 4)
         RETURN PATH_LENGTH(p), x') AS t(hops int, xs gql.graphid[])),
        'finite selection can reuse and reset a binding inside an unbounded repetition';
    ASSERT (SELECT hops = 3 FROM gql.query(small_graph,
        'MATCH ALL SHORTEST WALK p = (:`Start`)
             ((x)-[e:LOOP WHERE GRAPH_ID(e) <> GRAPH_ID(x)]->(y) WHERE GRAPH_ID(x) = GRAPH_ID(y))+
             (:`Start` WHERE PATH_LENGTH(p) >= 3) RETURN PATH_LENGTH(p)') AS t(hops int)),
        'fixed-hop and node filters over iteration-local registers qualify an unbounded WALK';
    ASSERT (SELECT hops = 70 FROM gql.query(small_graph,
        'MATCH ALL SHORTEST WALK p = (:`Start`)
         (leg = ()-[:LOOP]->+() WHERE PATH_LENGTH(leg) = $length){2} (:`Start`)
         RETURN PATH_LENGTH(p)', '{"length":35}', 1, 2000) AS t(hops int)),
        'unbounded local length tests reset per invocation and can force a path longer than 64';
    ASSERT (SELECT hops = 4 FROM gql.query(small_graph,
        'MATCH ANY SHORTEST WALK p = (:`Start`)
         ((leg = ()-[:LOOP]->+() WHERE EDGE_IDS(leg) = $es AND NODE_IDS(leg) = $ns){1}){2} (:`Start`)
         RETURN PATH_LENGTH(p)', '{"es":[2,2],"ns":[1,1,1]}', 1, 2000) AS t(hops int)),
        'each nested iteration independently matches the constant edge and node ID lists';
    ASSERT NOT EXISTS (SELECT FROM gql.query(small_graph,
        'MATCH ANY SHORTEST WALK p = (:`Start`)
         (leg = ()-[:LOOP]->+() WHERE EDGE_IDS(leg) = $missing){1} (:`Start`)
         RETURN PATH_LENGTH(p)', '{"missing":[99]}', 1, 2000) AS t(n int)),
        'a missing constant slice terminates on a cyclic graph';
    ASSERT (SELECT hops = 5 FROM gql.query(small_graph,
        'MATCH ALL SHORTEST WALK p = (:`Start`)
         (leg = (x)-[h:LOOP WHERE GRAPH_ID(h) <> GRAPH_ID(z)]->+()
          WHERE (PATH_LENGTH(leg) = 3 AND GRAPH_ID(x) = GRAPH_ID(z)) OR PATH_LENGTH(p) >= 6){1}
         ()-[:LOOP]->{2}(z:`Start`)
         RETURN PATH_LENGTH(p)') AS t(hops int)),
        'deferred iteration predicates qualify against both the actual endpoint and completed path before ranking';
    PERFORM gql.create_edge(small_graph, '1', '1', 'OTHER');
    ASSERT ARRAY(SELECT format('%s:%s', es, qs) FROM gql.query(small_graph,
        'MATCH p = ALL WALK (:`Start`)-[:LOOP WHERE EDGE_IDS(q) = EDGE_IDS(p)]->{1,3}(:`Start`),
               q = (:`Start`)-[:LOOP]->{2,3}(:`Start`)
         RETURN EDGE_IDS(p), EDGE_IDS(q)', '{}', 2, 2000) AS t(es gql.graphid[], qs gql.graphid[])
         ORDER BY cardinality(qs)) = ARRAY['{2,2}:{2,2}','{2,2,2}:{2,2,2}'],
        'a non-selective path compares its actual ID list against each bounded witness';
    ASSERT (SELECT hops = 4 FROM gql.query(small_graph,
        'MATCH p = ALL WALK (:`Start`)
             (part = ()-[:LOOP]->{1,3}() WHERE NODE_IDS(part) = NODE_IDS(ref)){1}
             ()-[:OTHER]->(:`Start`),
               q = (:`Start`)-[:OTHER]->() (ref = ()-[:LOOP]->{3}(:`Start`))
         RETURN PATH_LENGTH(p)', '{}', 1, 2000) AS t(hops int)),
        'an iteration-local node list compares to the bounded external slice, not its enclosing path';
    ASSERT NOT EXISTS (SELECT FROM gql.query(small_graph,
        'MATCH p = ALL WALK (:`Start`)-[:LOOP WHERE EDGE_IDS(p) = EDGE_IDS(q)]->{1,2}(:`Start`),
               q = (:`Start`)-[:OTHER]->{2}(:`Start`)
         RETURN PATH_LENGTH(p)', '{}', 1, 2000) AS t(hops int)),
        'equal lengths with different edge identities do not qualify an inline cross-path filter';
    ASSERT (SELECT trail = '[2,2]' FROM gql.execute(small_graph,
        'MATCH p = ALL WALK (a:`Start`)-[h:LOOP WHERE EDGE_IDS(p) = EDGE_IDS(q)]->{1,2}(a),
               q = (:`Start`)-[:LOOP]->{2}(:`Start`)
         SET a.trail = GRAPH_ID(h) RETURN a.trail', '{}', 1, 1, 1, 2000) AS t(trail jsonb)),
        'a staged write uses the group from the walk qualified by the external ID list';
    ASSERT (SELECT hops = 4 AND first = 2 AND tail = 2 FROM gql.query(small_graph,
        'MATCH p = ANY SHORTEST WALK (head = (:`Start`)-[:LOOP]->+())
             (rest = ()-[:LOOP]->{2}(:`Start`) WHERE EDGE_IDS(head) = EDGE_IDS(rest))
         RETURN PATH_LENGTH(p), PATH_LENGTH(head), PATH_LENGTH(rest)',
        '{}', 1, 20000) AS t(hops int, first int, tail int)),
        'a bounded slice fixes the comparison length without replacing its actual candidate IDs';
    ASSERT NOT EXISTS (SELECT FROM gql.query(small_graph,
        'MATCH p = ANY SHORTEST WALK (:`Start`)
             ((head = ()-[:LOOP]->+()) (tail = ()-[:OTHER]->()) WHERE EDGE_IDS(head) = EDGE_IDS(tail)){1}
             (:`Start`) RETURN PATH_LENGTH(p)', '{}', 1, 2000) AS t(hops int)),
        'iteration-local candidate slices with different edge IDs terminate without a match';
    ASSERT (SELECT hops = 2 FROM gql.query(small_graph,
        'MATCH p = ANY SHORTEST WALK (head = (:`Start`)-[:LOOP]->{1}())
             ()-[:LOOP WHERE NODE_IDS(head) <> NODE_IDS(p)]->+(:`Start`)
         RETURN PATH_LENGTH(p)', '{}', 1, 2000) AS t(hops int)),
        'once the whole sequence outgrows the cap its identity test needs no slice history';
    ASSERT (SELECT p = 1 AND q = 2 FROM gql.query(small_graph,
        'MATCH p = ANY SHORTEST WALK (:`Start`)-[:LOOP]->+(:`Start`),
               q = (:`Start`)-[:LOOP]->{1,2}(:`Start`)
         WHERE EDGE_IDS(q) = $ids AND PATH_LENGTH(q) = 2 RETURN PATH_LENGTH(p), PATH_LENGTH(q)',
         '{"ids":[2,2]}', 1, 2000) AS t(p int, q int)),
        'a clause-level test on q does not change the selected length of p';
    ASSERT (SELECT hops = 3 FROM gql.query(small_graph,
        'MATCH p = ALL WALK (:`Start`)
             (part = ()-[:LOOP]->{1,2}() WHERE part = ref){1} ()-[:OTHER]->(:`Start`),
               q = (:`Start`)-[:OTHER]->() (ref = ()-[:LOOP]->{2}(:`Start`))
         RETURN PATH_LENGTH(p)', '{}', 1, 2000) AS t(hops int)),
        'a repeated slice compares complete identity with the actual witness';
    ASSERT NOT EXISTS (SELECT FROM gql.query(small_graph,
        'MATCH p = ANY SHORTEST WALK (:`Start`)-[:LOOP]->+(:`Start`),
               q = ANY SHORTEST TRAIL (:`Start`)-[:OTHER]->+(:`Start`)
         WHERE EDGE_IDS(p) = EDGE_IDS(q) RETURN PATH_LENGTH(p)', '{}', 1, 100) AS t(hops int)),
        'clause WHERE can reject identically sized selections with different edge IDs';
    ASSERT (SELECT p = 2 AND q = 2 AND ref = 1 FROM gql.query(small_graph,
        'MATCH p = ALL WALK (:`Start`)
             (part = ()-[:LOOP]->{1,2}() WHERE part = ref){1} ()-[:OTHER]->(:`Start`),
               q = (:`Start`)-[:OTHER]->()
             (ref = TRAIL ()-[:LOOP]->+(:`Start`) WHERE PATH_LENGTH(ref) = PATH_LENGTH(r)),
               r = ANY SHORTEST SIMPLE (:`Start`)-[:LOOP]->+(:`Start`)
         RETURN PATH_LENGTH(p), PATH_LENGTH(q), PATH_LENGTH(ref)', '{}', 1, 1000) AS t(p int, q int, ref int)),
        'an iteration-local identity test uses the external slice after its transitive dependency';
    PERFORM FROM gql.execute(small_graph,
        'MATCH (a:`Start`) INSERT (a)-[:FORWARD]->(:Target)', '{}', 1, 2) AS t(n bigint);
    ASSERT (SELECT hops = 1 FROM gql.query(small_graph,
        'MATCH p = ALL WALK (:`Start`)-[:FORWARD WHERE p = q]->{1,2}(:Target),
               q = (:`Start`)-[:FORWARD]->(:Target)
         RETURN PATH_LENGTH(p)') AS t(hops int)),
        'an inline cross-path comparison tests complete identity';
    ASSERT NOT EXISTS (SELECT FROM gql.query(small_graph,
        'MATCH p = ALL WALK (:`Start`)-[:FORWARD WHERE p = q]->{1,2}(:Target),
               q = (:Target)<-[:FORWARD]-(:`Start`)
         RETURN PATH_LENGTH(p)') AS t(hops int)),
        'the same edge traversed in opposite directions does not have the same path identity';
    PERFORM gql.drop_graph(small_graph);
    ASSERT (SELECT hops = 1 AND ids = ARRAY[(repeat('[', 31) || '"13"' || repeat(']', 31))::jsonb]
        FROM gql.query(g, 'MATCH p = (:`Start`) ' || repeat('(', 32) ||
        '()-[e:LOOP]->()' || repeat('){1}', 32) || ' (:`Start`) RETURN PATH_LENGTH(p), e')
            AS t(hops int, ids jsonb[])),
        'written term and parenthesis budgets are independent';
    ASSERT (SELECT hops = 2 FROM gql.query(g, repeated, '{}', 1, 12) AS t(hops int));
    BEGIN
        PERFORM FROM gql.query(g, repeated || ' LIMIT 0', '{}', 1, 11) AS t(hops int);
        RAISE EXCEPTION 'a nested boundary did not consume a state';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (11)') > 0;
    END;
END;
$$;
DO $$
DECLARE
    g text := 'segmented';
    early text := 'MATCH WALK p = (:`Start`)-[:LOOP]->{1}()
        (lap = (first = ()-[:STEP]->() WHERE PATH_LENGTH(first) = 1) (joint = ())
               (second_leg = ()-[:STEP|BACK WHERE EDGE_IDS(second_leg) <> $excluded]->())
         WHERE PATH_LENGTH(lap) = 2 AND PATH_LENGTH(joint) = 0 AND EDGE_IDS(joint) = $empty
           AND ((NODE_IDS(joint) = $gate AND EDGE_IDS(first) = $out AND EDGE_IDS(second_leg) = $`end`)
             OR (NODE_IDS(joint) = $`finish` AND EDGE_IDS(first) = $far AND NODE_IDS(second_leg) = $back))){2}
        (z:`End`)';
    ids jsonb := '{"excluded":[16],"empty":[],"gate":[2],"out":[7],"end":[9],
                   "finish":[4],"far":[10],"back":[4,3]}';
    deferred text := 'MATCH ALL SHORTEST WALK p = (:`Start`)-[:LOOP]->{0,2}()
        (leg = ()-[:STEP]->()
         WHERE PATH_LENGTH(p) = 5 AND
           ((NODE_IDS(leg) = $first AND EDGE_IDS(leg) = $out)
             OR (NODE_IDS(leg) = $`second` AND tail = EDGE_IDS(leg)))){1,2}
        ()-[tail:STEP]->{1}(z:Gate)';
    deferred_ids jsonb := '{"first":[1,2],"out":[7],"second":[2,2]}';
    pruned text := 'MATCH WALK p = (:`Start`)
        (leg = ()-[:LOOP]->() WHERE EDGE_IDS(leg) = $missing AND PATH_LENGTH(p) = 2){1,2} (z)';
    test_case record;
    actual text;
BEGIN
    ASSERT ARRAY(SELECT es::text FROM gql.query(g, early || ' RETURN EDGE_IDS(p)', ids)
        AS t(es gql.graphid[])) = ARRAY['{13,7,9,10,11}'],
        'nested and zero-hop slices use the current iteration after a quantified term';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, early || ' RETURN EDGE_IDS(p)',
        ids || '{"finish":[2]}'::jsonb) AS t(es gql.graphid[])),
        'a later iteration must satisfy its own slice tests';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, pruned || ' RETURN GRAPH_ID(z)',
        '{"missing":[99]}', 1, 3) AS t(id gql.graphid)),
        'an iteration-local conjunct prunes before entering another iteration despite a deferred conjunct';
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g, pruned ||
        ' SET z.unexpected = TRUE RETURN GRAPH_ID(z)', '{"missing":null}', 1, 1, 1, 3) AS t(id gql.graphid)),
        'unknown iteration conjuncts also prune bounded write inputs';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
        'MATCH WALK p = (:`Start`)
         (leg = ()-[:LOOP]->() WHERE NOT (EDGE_IDS(leg) = $actual AND PATH_LENGTH(p) = 2)){1,2} (:`Start`)
         RETURN EDGE_IDS(p)', '{"actual":[13]}') AS t(es gql.graphid[])) = ARRAY['{13}'],
        'a conjunction under NOT must remain a deferred test';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g, deferred || ' RETURN EDGE_IDS(p)', deferred_ids)
        AS t(es gql.graphid[])) = ARRAY['{13,13,7,16,16}'],
        'each deferred slice uses its real prefix depth and the later group before shortest selection';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, deferred || ' RETURN EDGE_IDS(p)',
        deferred_ids || '{"second":[1,2]}'::jsonb) AS t(es gql.graphid[]));
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
        'MATCH WALK p = (:`Start`)
         (leg = ()-[:LOOP]->() WHERE EDGE_IDS(leg) = $missing AND z.name = ''A''){0,1} (z:`Start`)
         RETURN EDGE_IDS(p)', '{"missing":[99]}') AS t(es gql.graphid[])) = ARRAY['{}'],
        'no iteration-local slice is evaluated at zero repetitions';
    ASSERT ARRAY(SELECT id::text FROM gql.execute(g, early ||
        ' WHERE z.name = ''C'' SET z.slice_checked = TRUE RETURN GRAPH_ID(z)', ids)
        AS t(id gql.graphid)) = ARRAY['3'],
        'bounded SET qualifies the slice as a witness and rechecks the target condition separately';
    ASSERT ARRAY(SELECT es::text FROM gql.execute(g, deferred ||
        ' INSERT (:BodyWitness) RETURN EDGE_IDS(p)', deferred_ids)
        AS t(es gql.graphid[])) = ARRAY['{13,13,7,16,16}'],
        'staged INSERT uses the same deferred iteration offsets';
    ASSERT (SELECT cardinality(legs) = 2 AND cardinality(joints) = 2 AND cardinality(laps) = 2
          AND ((legs[1]).edges[1]).id = '9' AND ((legs[2]).edges[1]).id = '11'
          AND ((legs[2]).nodes[1]).id = '4' AND ((legs[2]).nodes[2]).id = '3'
          AND ((legs[2]).edges[1]).target = '3'
          AND ((joints[1]).nodes[1]).id = '2' AND ((joints[2]).nodes[1]).id = '4'
          AND cardinality((joints[2]).edges) = 0
          AND ((laps[2]).nodes[1]).id = '3' AND ((laps[2]).nodes[3]).id = '3'
          AND ((laps[2]).edges[1]).id = '10' AND ((laps[2]).edges[2]).id = '11'
        FROM gql.query(g, early || ' RETURN GROUP_PATHS(second_leg), GROUP_PATHS(joint), GROUP_PATHS(lap)', ids)
        AS t(legs gql.path_value[], joints gql.path_value[], laps gql.path_value[])),
        'path groups retain nested slice offsets, iteration order and zero-hop members';
    ASSERT (SELECT n = 1 FROM gql.query(g,
        'MATCH (:`Start`) (leg = ()-[:LOOP]->() WHERE leg IS NOT NULL){1} RETURN COUNT(*)')
        AS t(n bigint)), 'a path name is bound in its own iteration predicate';
    FOR test_case IN SELECT * FROM (VALUES
        ('MATCH (:`Start`) (leg = ()-[:LOOP]->()){1} RETURN PATH_LENGTH(leg)', '42703'),
        ('MATCH (:`Start`) (leg = ()-[:LOOP]->()){1} RETURN leg', '42703'),
        ('MATCH (:`Start`) (leg = ()-[:LOOP]->()){1}
                       (()-[:LOOP]->() WHERE PATH_LENGTH(leg) = 1){1} RETURN COUNT(*)', '42703'),
        ('MATCH leg = (:`Start`) (leg = ()-[:LOOP]->()){1} RETURN COUNT(*)', '42712'),
        ('MATCH (:`Start`) (leg = ()-[:LOOP]->()){1} (leg = ()-[:LOOP]->()){1} RETURN COUNT(*)', '42712'),
        ('MATCH (:`Start`) (leg = ()-[leg:LOOP]->()){1} RETURN COUNT(*)', '42712')
    ) AS cases(statement, expected)
    LOOP
        actual := NULL;
        BEGIN
            PERFORM * FROM gql.query(g, test_case.statement) AS t(value int);
        EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS actual = RETURNED_SQLSTATE;
        END;
        ASSERT actual IS NOT DISTINCT FROM test_case.expected,
            format('query %s returned %s instead of %s', test_case.statement, actual, test_case.expected);
    END LOOP;
END;
$$;
DO $$
DECLARE
    g text := 'segmented';
    split text := 'MATCH WALK p = (:`Start`)-[:LOOP]->{0,1}() (leg = ()-[:LOOP]->()){0,1} (:`Start`)
                   WHERE PATH_LENGTH(p) = 1';
BEGIN
    ASSERT (SELECT matches = 2 AND groups = 2 FROM gql.query(g, split ||
        ' RETURN COUNT(*), COUNT(DISTINCT GROUP_PATHS(leg))') AS t(matches bigint, groups bigint)),
        'empty and nonempty groups distinguish matches of the same full path';
    ASSERT ARRAY(SELECT cardinality(legs) FROM gql.query(g, split ||
        ' RETURN GROUP_PATHS(leg) AS legs, COUNT(*) GROUP BY GROUP_PATHS(leg) ORDER BY legs')
        AS t(legs gql.path_value[], n bigint) WHERE n = 1) = ARRAY[0,1],
        'zero repetitions return an empty array, and grouping uses path group identity';
    ASSERT (SELECT n = 1 FROM gql.query(g,
        'MATCH WALK p = (:`Start`)-[:LOOP]->{0,1}() (leg = ()-[:LOOP]->()){1}
         ()-[:LOOP]->{0,1}(:`Start`) WHERE PATH_LENGTH(p) = 2 RETURN COUNT(*)') AS t(n bigint)),
        'equal ordered path groups do not distinguish different offsets';
    ASSERT (SELECT n = 3 FROM gql.query(g,
        'MATCH SHORTEST 2 GROUPS WALK (:`Start`)-[:LOOP]->{0,1}() (leg = ()-[:LOOP]->()){0,1} (:`Start`)
         RETURN COUNT(*)') AS t(n bigint)),
        'shortest length groups keep distinct path group ties at the selected depth';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH p = (:`Start`) RETURN GROUP_PATHS(p)') AS t(legs gql.path_value[]);
        RAISE EXCEPTION 'a singleton path was accepted as a path group';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ASSERT (SELECT cardinality(legs) = 1 AND written = 'true'
        FROM gql.execute(g,
            'MATCH (:`Start`) (leg = ()-[:LOOP]->()){1} (z) SET z.path_group = TRUE
             RETURN GROUP_PATHS(leg), z.path_group')
            AS t(legs gql.path_value[], written jsonb)),
        'SET returns the selected iteration path and post-update singleton properties';
END;
$$;
DO $$
DECLARE
    g text := 'segmented';
    single_path text := 'MATCH ALL SHORTEST WALK (a)-[steps:STEP]->{1,2}(z)
                         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(z) = 2';
    split_path text := 'MATCH ALL SHORTEST WALK p = (:`Start`)-[head:STEP]->{0,1}()-[tail:STEP]->{0,1}(:Gate)';
    test_case record;
    actual text;
    bfs boolean;
BEGIN
    FOREACH bfs IN ARRAY ARRAY[true,false] LOOP
        PERFORM set_config('pg_gql.enable_shortest_bfs', bfs::text, true);
        ASSERT ARRAY(SELECT steps::text FROM gql.query(g, single_path || ' RETURN steps AS ids')
            AS t(steps gql.graphid[]) ORDER BY t.steps) = ARRAY['{7}','{8}'];
        ASSERT ARRAY(SELECT (members[1]).id::bigint
            FROM gql.query(g, single_path || ' RETURN GROUP_ELEMENTS(steps)')
            AS t(members gql.edge_value[]) ORDER BY 1) = ARRAY[7,8]::bigint[];
        ASSERT (SELECT steps::text = '{8}' FROM gql.query(g, single_path || ' AND steps = $`match` RETURN steps',
            '{"match":[8]}') AS t(steps gql.graphid[]));
        ASSERT NOT EXISTS (SELECT FROM gql.query(g,
            single_path || ' AND steps = $long RETURN steps', '{"long":[7,16]}') AS t(steps gql.graphid[])),
            'a group predicate must not make a longer path shortest';
        ASSERT (SELECT cardinality(steps) = 0 FROM gql.query(g,
            'MATCH ANY SHORTEST WALK (n)-[steps:STEP]->{0,2}(n)
             WHERE GRAPH_ID(n) = 1 AND steps IS NOT NULL RETURN steps') AS t(steps gql.graphid[]));
    END LOOP;
    ASSERT (SELECT steps::text = '{15,7}' AND steps = es FROM gql.query(g,
        'MATCH WALK p = (a)<-[steps:STEP]-{2}(z) WHERE GRAPH_ID(a) = 1 AND steps = $ids
         RETURN steps, EDGE_IDS(p)', '{"ids":[15,7]}') AS t(steps gql.graphid[], es gql.graphid[]));
    ASSERT (SELECT ARRAY(SELECT e.id::bigint FROM unnest(members) WITH ORDINALITY AS e ORDER BY e.ordinality)
                    = ARRAY[15,7]::bigint[]
                   AND (members[1]).source = '2' AND (members[1]).target = '1'
                   AND (members[1]).graph = g AND (members[1]).properties = '{"allowed":true}'::jsonb
            FROM gql.query(g,
                'MATCH WALK (a)<-[steps:STEP]-{2}(z)
                 WHERE GRAPH_ID(a) = 1 AND steps = $ids RETURN GROUP_ELEMENTS(steps)', '{"ids":[15,7]}')
            AS t(members gql.edge_value[])),
        'group order follows reverse traversal but edge images retain stored direction';

    ASSERT (SELECT count(*) = 4 FROM gql.query(g, split_path || ' RETURN PATH_LENGTH(p)') AS t(hops int)),
        'splits with different groups are different matches even if the groups are not returned';
    ASSERT (SELECT count(*) = 1 FROM gql.query(g, split_path || ' RETURN DISTINCT PATH_LENGTH(p)', '{}', 1)
            AS t(hops int));
    ASSERT ARRAY(SELECT format('%s:%s', head, tail) FROM gql.query(g,
            split_path || ' RETURN head, tail') AS t(head gql.graphid[], tail gql.graphid[]) ORDER BY head, tail)
            = ARRAY['{}:{7}', '{}:{8}', '{7}:{}', '{8}:{}'],
        'group identity must include its boundaries, not just concatenated IDs';
    ASSERT (SELECT count(*) = 3 AND sum(matches) = 4
                   AND sum(matches) FILTER (WHERE cardinality(members) = 0) = 2
            FROM gql.query(g, split_path ||
                ' RETURN GROUP_ELEMENTS(head) AS members, COUNT(*) GROUP BY members ORDER BY members')
            AS t(members gql.edge_value[], matches bigint)),
        'typed group projections group by their ordered identity, including the empty group';
    ASSERT (SELECT n = 3 FROM gql.query(g, split_path || ' RETURN COUNT(DISTINCT GROUP_ELEMENTS(head))')
            AS t(n bigint));
    ASSERT ARRAY(SELECT n FROM gql.query(g, split_path ||
        ' RETURN COUNT(*) AS n GROUP BY GROUP_ELEMENTS(head) ORDER BY n') AS t(n bigint)) = ARRAY[1,1,2]::bigint[];
    ASSERT (SELECT count(*) = 4 FROM gql.query(g,
        'MATCH ALL SHORTEST WALK p = (:`Start`) ((x)-[:STEP]->()){0,1} ((y)-[:STEP]->()){0,1} (:Gate)
         RETURN PATH_LENGTH(p)') AS t(hops int)), 'node groups also distinguish splits';

    ASSERT (SELECT hops = 6 AND starts::text = '{1,2}' AND pivots::text = '{2,3}'
                    AND ends::text = '{2,3}' AND used::text = '{7,9}' AND es::text = '{7,7,7,9,9,9}'
            FROM gql.query(g,
                'MATCH WALK p = (:`Start`)
                 ((u WHERE u.name IS NOT NULL)-[same_edge:STEP WHERE same_edge.allowed = TRUE]->(v)
                    -[same_edge]-(u)-[step:STEP WHERE step.allowed = TRUE]->(w)){2}(:`End`)
                 WHERE same_edge = $ids RETURN PATH_LENGTH(p), u, v, w, same_edge, EDGE_IDS(p)', '{"ids":[7,9]}')
            AS t(hops int, starts gql.graphid[], pivots gql.graphid[], ends gql.graphid[],
                 used gql.graphid[], es gql.graphid[])),
        'a repeated variable binds once per iteration and may bind a different element in the next';
    ASSERT (SELECT cardinality(a) = 0 AND cardinality(e) = 0 FROM gql.query(g,
        'MATCH WALK (:`Start`) ((a:Missing)-[e:STEP]->()){0,1}(:`Start`) RETURN a, e')
        AS t(a gql.graphid[], e gql.graphid[]));
    ASSERT (SELECT cardinality(ns) = 0 AND cardinality(es) = 0 FROM gql.query(g,
        'MATCH WALK (:`Start`) ((a:Missing)-[e:STEP]->()){0,1}(:`Start`)
         RETURN GROUP_ELEMENTS(a), GROUP_ELEMENTS(e)')
        AS t(ns gql.node_value[], es gql.edge_value[]));
    ASSERT (SELECT cardinality(ns) = 2 AND cardinality(es) = 2
                   AND (ns[1]).id = '1' AND (ns[2]).id = '2'
                   AND (ns[2]).labels = ARRAY['Gate'] AND (ns[2]).properties->>'name' = 'B'
                   AND (es[1]).id = '7' AND (es[2]).id = '15'
            FROM gql.query(g,
                'MATCH WALK (:`Start`) ((n)-[e:STEP WHERE e.allowed = TRUE]->()){2} (:`Start`)
                 ORDER BY e LIMIT 1 RETURN GROUP_ELEMENTS(n), GROUP_ELEMENTS(e)')
            AS t(ns gql.node_value[], es gql.edge_value[])),
        'typed node and edge groups agree on iteration order after input paging';
    ASSERT (SELECT labels = ARRAY['["Start"]'::jsonb,'["Gate"]'::jsonb]
                AND flags = ARRAY[true,false] AND edge_labels = ARRAY['STEP','STEP']
                AND ids = ARRAY[step_id, back_id]
        FROM gql.query(g, 'MATCH WALK (:`Start`) ((n)-[e:STEP]->()){2} (:`Start`)
              WHERE e = $edge_ids RETURN LABELS(n), n IS LABELED `Start`, LABEL(e), ELEMENT_ID(e)',
              '{"edge_ids":[7,15]}') AS t(labels jsonb[], flags boolean[], edge_labels text[], ids text[])
        CROSS JOIN gql.query(g,
              'MATCH ()-[s:STEP]->(:Gate), (:Gate)-[r:STEP]->(:`Start`)
               WHERE GRAPH_ID(s) = 7 AND GRAPH_ID(r) = 15 RETURN ELEMENT_ID(s), ELEMENT_ID(r)')
            AS singleton(step_id text, back_id text)),
        'member label tests, label lists, and identifiers use the same scalar operations in order';
    ASSERT (SELECT labels = ARRAY['LOOP','LOOP'] AND flags = ARRAY[false,false] AND visits = 1
        FROM gql.query(g, 'MATCH WALK (:`Start`)-[e:LOOP]->{0,2}(:`Start`)
              RETURN LABEL(e) AS labels, e IS NOT LABELED % AS flags, COUNT(*) AS visits
              GROUP BY LABEL(e), e IS NOT LABELED % ORDER BY labels DESC LIMIT 1')
            AS t(labels text[], flags boolean[], visits bigint)),
        'mapped values preserve duplicates and can group and sort';
    ASSERT (SELECT cardinality(labels) = 0 AND cardinality(flags) = 0
        FROM gql.query(g, 'MATCH WALK (:`Start`)-[e:Missing]->{0,1}(:`Start`)
              RETURN LABEL(e), e IS LABELED Missing') AS t(labels text[], flags boolean[])),
        'an empty group maps to an empty array, not NULL';
    ASSERT (SELECT count(*) = 2 AND bool_and((es[1]).id = ids[1] AND cardinality(ids) = 1)
        FROM gql.execute(g, single_path || ' SET a.group_checked = TRUE RETURN GROUP_ELEMENTS(steps), GRAPH_ID(steps)',
                         '{}', 2, 1) AS t(es gql.edge_value[], ids gql.graphid[])),
         'a single target can return several originally selected group witnesses';
    ASSERT (SELECT count(*) > 0 AND bool_and(visits = 1)
        FROM gql.query(g, 'MATCH WALK (a)-[e]->{1}(b) RETURN COUNT(ELEMENT_ID(e))')
        AS t(visits bigint)), 'horizontal COUNT accepts the element ID of each group member';
    FOR test_case IN SELECT * FROM (VALUES
        ('MATCH WALK (a)-[e]->(b)-[e]->{1}(c) RETURN e', '42712'),
        ('MATCH WALK ()-[e]->{1}()-[e]->{1}() RETURN e', '42712'),
        ('MATCH WALK ((a)-[]->()){1} ((a)-[]->()){1} RETURN a', '42712'),
        ('MATCH (a) RETURN GROUP_ELEMENTS(a)', '42804'),
        ('MATCH p = (a)-[e]->{1}(b) RETURN GROUP_ELEMENTS(p)', '42804'),
        ('MATCH (a)-[e]->{1}(b) WHERE GROUP_ELEMENTS(e) IS NULL RETURN e', '0A000'),
        ('MATCH WALK (a)-[e]->{1}(b) WHERE e = $ids RETURN e', '42804')
    ) AS cases(statement, expected)
    LOOP
        actual := NULL;
        BEGIN
            PERFORM * FROM gql.query(g, test_case.statement, '{"ids":1}') AS t(ids gql.graphid[]);
        EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS actual = RETURNED_SQLSTATE;
        END;
        ASSERT actual IS NOT DISTINCT FROM test_case.expected,
            format('query %s returned %s instead of %s', test_case.statement, actual, test_case.expected);
    END LOOP;
END;
$$;
CREATE ROLE gql_segmented_reader;
GRANT USAGE ON SCHEMA gql, segmented TO gql_segmented_reader;
GRANT SELECT ON segmented._graph, segmented.nodes, segmented.edges TO gql_segmented_reader;
ALTER TABLE segmented.nodes ENABLE ROW LEVEL SECURITY;
ALTER TABLE segmented.edges ENABLE ROW LEVEL SECURITY;
CREATE POLICY visible_nodes ON segmented.nodes FOR SELECT USING (id <> '3'::gql.graphid);
CREATE POLICY visible_edges ON segmented.edges FOR SELECT USING (id <> '8'::gql.graphid);
SET ROLE gql_segmented_reader;
SET pg_gql.enable_chunk_expand = on;
DO $$
BEGIN
    ASSERT ARRAY(SELECT es::text FROM gql.query('segmented',
        'MATCH WALK p = (a:`Start`)-[:STEP]->{1}(m)-[:STEP]->(z) RETURN EDGE_IDS(p)')
        AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{7,15}','{7,16}'];
    ASSERT ARRAY(SELECT es::text FROM gql.query('segmented',
        'MATCH ALL SHORTEST WALK p = (a:`Start`)-[:STEP]->{0,1}()-[:STEP]->{0,1}(z:Gate) RETURN EDGE_IDS(p)')
        AS t(es gql.graphid[])) = ARRAY['{7}'];
    ASSERT ARRAY(SELECT es::text FROM gql.query('segmented',
        'MATCH ALL SHORTEST WALK p = (:`Start`)-[:LOOP]->*()-[:STEP]->(:Gate) RETURN EDGE_IDS(p)')
        AS t(es gql.graphid[])) = ARRAY['{7}'], 'the segmented unbounded search honors invoker RLS';
    ASSERT (SELECT es::text = '{7}' AND flags = ARRAY[true] FROM gql.query('segmented',
        'MATCH (a:`Start`), (a)-[e:STEP]->{1}(:Gate) RETURN e, CAST(e.allowed AS BOOLEAN)')
        AS t(es gql.graphid[], flags boolean[])), 'group projection over a composed match uses invoker RLS';
    ASSERT ARRAY(SELECT es::text FROM gql.query('segmented',
        'MATCH p = ALL SHORTEST (ACYCLIC (:`Start`)-[:STEP]->{1,3}(:Gate)) RETURN EDGE_IDS(p)')
        AS t(es gql.graphid[])) = ARRAY['{7}'], 'quantified local modes honor RLS before shortest selection';
    ASSERT ARRAY(SELECT es::text FROM gql.query('segmented',
        'MATCH ALL SHORTEST (leg = TRAIL (:`Start`) (()-[:STEP]->()){2,} (:`Start`)) RETURN EDGE_IDS(leg)')
        AS t(es gql.graphid[])) = ARRAY['{7,15}'], 'locally terminating repetition honors RLS before selection';
    ASSERT ARRAY(SELECT es::text FROM gql.query('segmented',
        'MATCH WALK p = (:`Start`) (()-[:STEP]->()-[:STEP]->()){1} RETURN EDGE_IDS(p)')
        AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{7,15}','{7,16}'];
    ASSERT ARRAY(SELECT es::text FROM gql.query('segmented',
        'MATCH WALK p = (a:`Start`)
         ((x)-[e:STEP]->(y) WHERE e.allowed IS NOT NULL AND x.name <> y.name AND a IS LABELED `Start`){2} (:`Start`)
         RETURN EDGE_IDS(p)') AS t(es gql.graphid[])) = ARRAY['{7,15}'],
        'correlated iteration predicates must not admit hidden edges';
    ASSERT ARRAY(SELECT es::text FROM gql.query('segmented',
        'MATCH WALK p = (:`Start`)
         (()-[e:STEP]->(y) WHERE e.allowed IS NOT NULL AND y.name IS NOT NULL AND PATH_LENGTH(p) = 2){2}()
         RETURN EDGE_IDS(p)') AS t(es gql.graphid[]) ORDER BY t.es) = ARRAY['{7,15}','{7,16}'],
        'deferred iteration predicates cannot admit RLS-hidden nodes or edges';
    ASSERT ARRAY(SELECT es::text FROM gql.query('segmented',
        'MATCH WALK p = (:`Start`) (leg = ()-[:STEP]->() WHERE EDGE_IDS(leg) = $visible
                                                        OR EDGE_IDS(leg) = $hidden){1} (:Gate)
         RETURN EDGE_IDS(p)', '{"visible":[7],"hidden":[8]}') AS t(es gql.graphid[])) = ARRAY['{7}'],
        'iteration-local slice metadata only sees admitted edges';
    ASSERT ARRAY(SELECT ((legs[1]).edges[1]).id::bigint FROM gql.query('segmented',
        'MATCH (:`Start`) (leg = ()-[:STEP]->()){1} (:Gate) RETURN GROUP_PATHS(leg)')
        AS t(legs gql.path_value[])) = ARRAY[7]::bigint[],
        'projected path groups do not hydrate RLS-hidden witnesses';
    ASSERT ARRAY(SELECT format('%s:%s', es, ns) FROM gql.query('segmented',
        'MATCH WALK (:`Start`) (()-[e:STEP]->(n)){2} RETURN e, n')
        AS t(es gql.graphid[], ns gql.graphid[]) ORDER BY es) = ARRAY['{7,15}:{2,1}','{7,16}:{2,2}'];
    ASSERT ARRAY(SELECT format('%s:%s', es, ns) FROM gql.query('segmented',
        'MATCH WALK (:`Start`) (leg = ()-[e:STEP]->(n)){1} (:Gate) RETURN *')
        AS t(es gql.graphid[], ns gql.graphid[])) = ARRAY['{7}:{2}'],
        'star exposes visible element groups but not the iteration-local subpath name';
    ASSERT ARRAY(SELECT (es[2]).id::bigint FROM gql.query('segmented',
        'MATCH WALK (:`Start`) (()-[e:STEP]->(n)){2} RETURN GROUP_ELEMENTS(e), GROUP_ELEMENTS(n)')
        AS t(es gql.edge_value[], ns gql.node_value[])
        WHERE (es[1]).id = '7' AND (ns[1]).id = '2'
          AND (ns[2]).id = (es[2]).target ORDER BY 1) = ARRAY[15,16]::bigint[];
    ASSERT ARRAY(SELECT format('%s:%s:%s', nodes, names, allowed) FROM gql.query('segmented',
        'MATCH WALK (:`Start`) (()-[e:STEP]->(n)){2}
         RETURN COUNT(n), COUNT(DISTINCT n.name) AS names, COUNT(DISTINCT e.allowed) ORDER BY names')
        AS t(nodes bigint, names bigint, allowed bigint)) = ARRAY['2:1:1','2:2:1'];
    ASSERT (SELECT es::text = '{7,15}' FROM gql.query('segmented',
        'MATCH WALK (:`Start`) (()-[e:STEP]->(n)){2}
         RETURN e ORDER BY COUNT(DISTINCT n.name) DESC, e DESC LIMIT 1', '{}',1)
        AS t(es gql.graphid[])), 'a hidden group property count must use the visible repeated bindings';
    ASSERT (SELECT es::text = '{7,15}' AND high = 'B' AND paths = 1 FROM gql.query('segmented',
        'MATCH WALK (:`Start`) (()-[e:STEP]->(n)){2}
         RETURN e AS edges, MAX(CAST(n.name AS STRING)) AS high, COUNT(*)
         GROUP BY edges, high ORDER BY e ASC LIMIT 1', '{}',1)
        AS t(es gql.graphid[], high text, paths bigint)),
        'typed repeated-node aggregation can be a grouping key over visible paths';
    ASSERT (SELECT es::text = '{7,15}' FROM gql.query('segmented',
        'MATCH WALK (:`Start`) (()-[e:STEP]->(n)){2}
         RETURN e ORDER BY MIN(CAST(n.name AS STRING)), e DESC LIMIT 1', '{}',1)
        AS t(es gql.graphid[])), 'the hidden typed aggregate ranks the visible group lists';
    ASSERT (SELECT es::text = '{7,15}' FROM gql.query('segmented',
        'MATCH WALK (:`Start`) (()-[e:STEP]->(n)){2}
         ORDER BY MIN(CAST(n.name AS STRING)) DESC OFFSET 1 LIMIT 1 RETURN e', '{}',1)
        AS t(es gql.graphid[])), 'the input page sorts by visible group values, not raw member IDs';
    ASSERT (SELECT es::text = '{7,15}' FROM gql.query('segmented',
        'MATCH WALK (:`Start`) (()-[e:STEP]->(n)){2}
         ORDER BY COUNT(DISTINCT n.name) DESC LIMIT 1 RETURN e', '{}',1)
        AS t(es gql.graphid[])), 'horizontal COUNT sorts the matches without grouping them';
END;
$$;
RESET ROLE;
RESET pg_gql.enable_chunk_expand;
REVOKE SELECT ON segmented.edges FROM gql_segmented_reader;
SET ROLE gql_segmented_reader;
DO $$
BEGIN
    BEGIN
        PERFORM * FROM gql.query('segmented',
            'MATCH WALK (a:`Start`)-[:NO]->{0}(m)-[:NO]->{0}(z) RETURN GRAPH_ID(z)') AS t(id gql.graphid);
        RAISE EXCEPTION 'zero-length segments bypassed the edge ACL';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
RESET ROLE;
DO $$
DECLARE
    budgeted constant text := 'MATCH p = (:`Start`)-[:LOOP]->{1}(:`Start`), (:`Start`)';
    pair constant text := 'p = ANY (:`Start`)-[:STEP]->{1}(:Gate),
        q = (:`Start`)-[f:STEP WHERE GRAPH_ID(f) = 7]->(:Gate)';
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.query('segmented',
        'MATCH (:`Start`)-[:STEP]->{1}(b:Gate), (b)<-[f:BACK]-{1}(:`Finish`) RETURN f')
        AS t(ids gql.graphid[])),
        'the shared binding cannot join an unrelated oriented hop';
    ASSERT ARRAY(SELECT format('%s:%s:%s', first_edges, next_edges, name)
        FROM gql.query('segmented', 'MATCH (a:`Start`), p = (a)-[e:STEP]->{1}(b:Gate),
            q = (part = (b)-[f:STEP]->{1}(c:`End`)) WHERE PATH_LENGTH(p) = PATH_LENGTH(part)
            RETURN e, EDGE_IDS(part), c.name') AS t(first_edges gql.graphid[], next_edges gql.graphid[], name jsonb)
        ORDER BY first_edges) = ARRAY['{7}:{9}:"C"','{8}:{9}:"C"'];
    ASSERT ARRAY(SELECT len FROM gql.query('segmented',
        'MATCH p = SHORTEST 2 GROUPS (:`Start`)-[:LOOP]->{0,1}()-[:LOOP]->{0,1}(:`Start`),
        (n:`Start`) RETURN PATH_LENGTH(p)') AS t(len int) ORDER BY len) = ARRAY[0,1],
        'distinct segmentations of the same path must not create more matches';
    ASSERT (SELECT ids::text = '{8}' FROM gql.query('segmented',
        'MATCH DIFFERENT EDGES ' || replace(pair, 'ANY ', '') || ' RETURN EDGE_IDS(p)') AS t(ids gql.graphid[])),
        'the cross-path join excludes the conflicting edge when neither path is selective';
    ASSERT (SELECT ids::text = '{7}' FROM gql.query('segmented',
        'MATCH REPEATABLE ELEMENTS ' || pair || ' RETURN EDGE_IDS(p)') AS t(ids gql.graphid[]));
    ASSERT (SELECT names = ARRAY['"A"'::jsonb,'"A"'::jsonb] AND ids::text = '{13,13}'
        FROM gql.query('segmented', 'MATCH (n:`Start`),
            p = ALL SHORTEST (n) ((part = (x:`Start`)-[e:LOOP]->(:`Start`))
                WHERE PATH_LENGTH(part) = 1){2} (n)
            RETURN x.name, EDGE_IDS(p)') AS t(names jsonb[], ids gql.graphid[])),
        'a selective path with a local subpath filter can share an outer boundary node';
    ASSERT ARRAY(SELECT format('%s:%s', ids, flags) FROM gql.query('segmented',
        'MATCH (:`Start`)-[e:STEP]->{2}(:`End`) RETURN e, CAST(e.allowed AS BOOLEAN) AS flags ORDER BY flags')
        AS t(ids gql.graphid[], flags bool[])) = ARRAY['{8,9}:{f,t}','{7,9}:{t,t}'];
    ASSERT ARRAY(SELECT cardinality(values) FROM gql.query('segmented',
        'MATCH p = (:`Start`)-[e:LOOP]->{0,2}(:`Start`) RETURN e.allowed ORDER BY PATH_LENGTH(p)')
        AS t(values jsonb[]) ORDER BY cardinality(values)) = ARRAY[0,1,2];
    ASSERT (SELECT values IS NOT DISTINCT FROM ARRAY[NULL::jsonb,NULL]
        FROM gql.query('segmented', 'MATCH (:`Start`)-[e:LOOP]->{2}(:`Start`) RETURN e.allowed')
        AS t(values jsonb[])), 'missing properties occupy positions instead of shortening the group';
    ASSERT (SELECT n = 2 AND values IS NOT DISTINCT FROM ARRAY[NULL::jsonb]
        FROM gql.query('segmented', 'MATCH (:`Start`)-[e:STEP]->{1}(:Gate)
            RETURN e.absent AS vals, COUNT(*) GROUP BY vals') AS t(values jsonb[], n bigint)),
        'groups compare the projected values, not the member identities';
    ASSERT (SELECT n = 2 FROM gql.query('segmented',
        'MATCH (:`Start`)-[e:STEP]->{1}(:Gate) RETURN COUNT(*) GROUP BY e.absent') AS t(n bigint)),
        'an unprojected group property key groups by values too';
    ASSERT ARRAY(SELECT ids::text FROM gql.query('segmented',
        'MATCH (:`Start`)-[e:STEP]->{2}(:`End`) RETURN e ORDER BY CAST(e.allowed AS BOOLEAN)')
        AS t(ids gql.graphid[])) = ARRAY['{8,9}','{7,9}'],
        'an unprojected terminal sort key uses the cast member values';
    ASSERT (SELECT ids::text = '{8,9}' AND flags = ARRAY[false,true] FROM gql.query('segmented',
        'MATCH (:`Start`)-[e:STEP]->{2}(:`End`) ORDER BY CAST(e.allowed AS BOOLEAN) LIMIT 1
         RETURN e, CAST(e.allowed AS BOOLEAN)', '{}', 1) AS t(ids gql.graphid[], flags boolean[])),
        'input ordering uses the array values without changing the projected input type';
    ASSERT (SELECT len = 1 FROM gql.query('segmented', budgeted || ' RETURN PATH_LENGTH(p)', '{}', 1, 4)
        AS t(len int));
    BEGIN
        PERFORM FROM gql.query('segmented', budgeted || ' WHERE PATH_LENGTH(p) = 0 RETURN PATH_LENGTH(p) LIMIT 0',
            '{}', 1, 3) AS t(len int);
        RAISE EXCEPTION 'a composed match did not charge the fixed component on a filtered result';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (3)') > 0;
    END;
    ASSERT (SELECT ids::text = '{8}' FROM gql.query('segmented',
        'MATCH q = ALL (:`Start`)-[e:STEP WHERE e.allowed = f.allowed AND PATH_LENGTH(p) = 1]->{1}(:Gate),
            p = ANY (:`Start`)-[f:STEP WHERE GRAPH_ID(f) = 8]->(:Gate) RETURN e') AS t(ids gql.graphid[])),
        'a non-selective quantified hop can use another path''s selected witness';
    ASSERT ARRAY(SELECT format('%s:%s', es, fs) FROM gql.query('segmented',
        'MATCH p = (:`Start`)-[:STEP WHERE EDGE_IDS(q) = EDGE_IDS(p)]->{1}(:Gate),
               q = (:`Start`)-[:STEP WHERE EDGE_IDS(p) = EDGE_IDS(q)]->{1}(:Gate)
         RETURN EDGE_IDS(p), EDGE_IDS(q)') AS t(es gql.graphid[], fs gql.graphid[]) ORDER BY es)
        = ARRAY['{7}:{7}','{8}:{8}'],
        'mutual inline references can qualify a join when neither path ranks candidates';
    ASSERT ARRAY(SELECT format('%s:%s', es, fs) FROM gql.query('segmented',
        'MATCH p = (:`Start`)-[:STEP WHERE EDGE_IDS(q) = EDGE_IDS(p)]->{1}(:Gate),
               rank = ANY (:`Start`)-[:LOOP]->(:`Start`),
               q = (:`Start`)-[:STEP WHERE EDGE_IDS(p) = EDGE_IDS(q)]->{1}(:Gate)
         RETURN EDGE_IDS(p), EDGE_IDS(q)') AS t(es gql.graphid[], fs gql.graphid[]) ORDER BY es)
        = ARRAY['{7}:{7}','{8}:{8}'],
        'an independent selector must not introduce a ranking dependency into a mutual filter';
    ASSERT (SELECT count(*) = 1 AND bool_and(ids::text = '{7}') FROM gql.query('segmented',
        'MATCH p = (:`Start`)-[:STEP]->{0,1}()-[:STEP WHERE PATH_LENGTH(q) = 0]->{0,1}(:Gate),
               q = (:`Start`)-[:STEP WHERE PATH_LENGTH(p) = 1]->{1}(:Gate)
         WHERE EDGE_IDS(q) = EDGE_IDS(p) AND EDGE_IDS(p) = $edge RETURN EDGE_IDS(p)',
         '{"edge":[7]}') AS t(ids gql.graphid[])),
        'an equivalent split that passes a joined predicate still qualifies';
    BEGIN
        PERFORM FROM gql.query('segmented',
            'MATCH p = ANY (:`Start`) ((x)-[:LOOP]->()){1} (:`Start`), (x) RETURN PATH_LENGTH(p)')
            AS t(len int);
        RAISE EXCEPTION 'accepted a repeated-body variable as a shared boundary';
    EXCEPTION WHEN syntax_error THEN
        ASSERT strpos(SQLERRM, 'cannot share interior element variable "x"') > 0;
    END;
    BEGIN
        PERFORM FROM gql.query('segmented', 'MATCH p = (()-[:LOOP]->()' ||
            repeat('-[:LOOP]->()', 7) || '){1}, ()-[:LOOP]->() RETURN PATH_LENGTH(p)') AS t(len int);
        RAISE EXCEPTION 'repeated bodies did not count toward the global edge-term ceiling';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'exceeds eight edge terms') > 0;
    END;
END $$;
DO $$
DECLARE
    g constant text := 'qualified_repeat_walk';
    pattern constant text := ' WALK p = (:`Start`)
        (()-[h:H WHERE h.x = m.x]->+(m)){1} (z)';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM FROM gql.execute(g, 'INSERT (:`Start` {x:1}), ({x:2}) RETURN COUNT(*)', '{}', 1, 2)
        AS t(n bigint);
    PERFORM gql.create_edge(g, '1', '1', 'H', '{"x":1}');
    PERFORM gql.create_edge(g, '1', '2', 'H', '{"x":2}');
    ASSERT ARRAY(SELECT format('%s:%s', z, hops) FROM gql.query(g,
        'MATCH SHORTEST 2 GROUPS' || pattern || ' RETURN GRAPH_ID(z), PATH_LENGTH(p)')
        AS t(z gql.graphid, hops int) ORDER BY z, hops) = ARRAY['1:1','1:2','2:1'],
        'a quantified hop tests each traversed edge against the actual iteration endpoint';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ANY SHORTEST' || replace(pattern, 'h.x = m.x', 'h.x <> m.x') || ' RETURN PATH_LENGTH(p)')
        AS t(hops int)), 'a cycle whose edge set never qualifies terminates with no path';
    ASSERT (SELECT hops = 1 AND ids = ARRAY['["3"]']::jsonb[] FROM gql.execute(g,
        'MATCH ANY SHORTEST' || pattern || ' WHERE GRAPH_ID(z) = 1
         SET z.checked = TRUE RETURN PATH_LENGTH(p), h') AS t(hops int, ids jsonb[])),
        'the qualified unbounded path and group survive staged UPDATE';
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE
    g constant text := 'group_reductions';
    walk constant text := 'MATCH p = WALK (a:`Start`)
        (()-[h:VAL]->{0,2}()-[:TICK]->()){2} (:`Start`)';
    selected constant text := ' WHERE PATH_LENGTH(p) = 4';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM FROM gql.execute(g, 'INSERT (:`Start` {factor:2}) RETURN COUNT(*)') AS t(n bigint);
    PERFORM gql.create_edge(g, '1', '1', 'VAL', '{"x":3,"y":1}');
    PERFORM gql.create_edge(g, '1', '1', 'TICK');
    PERFORM gql.create_edge(g, '1', '1', 'BAD', '{"x":"bad"}');
    PERFORM FROM gql.execute(g, 'INSERT (:Unjoined)') AS t(n bigint);

    ASSERT (SELECT hops = 0 FROM gql.query(g,
        'MATCH WALK p = (:`Start`)-[h:VAL]->{0,1}(:`Start`)
         WHERE COUNT(h) = 0 AND SUM(CAST(h.x AS INTEGER)) IS NULL
         RETURN PATH_LENGTH(p)') AS t(hops int)),
        'MATCH WHERE reduces each complete group, including an empty one';
    ASSERT (SELECT values = ARRAY[6,6]::numeric[] AND total = 12 FROM gql.query(g,
        'MATCH WALK (a:`Start`)-[h:VAL]->{2}(:`Start`)
         RETURN h.x * a.factor, SUM(a.factor * h.x)') AS t(values numeric[], total numeric)),
        'an outer singleton is reused across a flat quantified edge group, including duplicate edges';
    ASSERT (SELECT hops = 2 FROM gql.query(g,
        'MATCH WALK p = (:`Start`)-[h:VAL]->{1,2}(:`Start`)
         WHERE COUNT(DISTINCT h) < COUNT(h) RETURN PATH_LENGTH(p)') AS t(hops int)),
        'a horizontal aggregate can be compared to another aggregate of the same type';
    ASSERT (SELECT hops = 1 FROM gql.query(g,
        'MATCH p = ANY SHORTEST WALK (:`Start`)-[h:VAL|BAD]->{1,}
             (:`Start` WHERE EDGE_IDS(p) = $good OR PATH_LENGTH(p) = 2)
         WHERE SUM(CAST(h.x AS INTEGER)) = $wanted RETURN PATH_LENGTH(p)',
         '{"good":[2],"wanted":3}') AS t(hops int)),
        'strict MATCH WHERE does not evaluate groups on unselected paths in unbounded WALK';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH p = ANY SHORTEST WALK (:`Start`)-[h:VAL]->{1,2}(:`Start`)
         WHERE SUM(CAST(h.x AS INTEGER)) > 3 RETURN PATH_LENGTH(p)') AS t(hops int)),
        'a horizontal aggregate in MATCH WHERE cannot refill the shortest quota';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH WALK (:`Start`)-[h:BAD]->{1}(b), (b:Unjoined)
         WHERE SUM(CAST(h.x AS INTEGER)) > 0 RETURN GRAPH_ID(b)') AS t(id gql.graphid)),
        'a strict group predicate cannot be pushed ahead of the shared binding join';
    ASSERT (SELECT hops = 2 FROM gql.query(g,
        'MATCH WALK p = (:`Start`)-[h:VAL]->{1,2}(b), (:`Start`)-[k:TICK]->{1}(b)
         WHERE COUNT(h) > COUNT(k) RETURN PATH_LENGTH(p)') AS t(hops int)),
        'independent reductions use the group from their own path';
    ASSERT (SELECT n = 1 FROM gql.execute(g,
        'MATCH WALK (s:`Start`)-[h:VAL]->{1,2}(:`Start`)
         WHERE SUM(h.x + $increment) = 8 SET s.selected = true',
        '{"increment":1}') AS t(n bigint)),
        'a group predicate filters batched SET bindings before counting them';
    ASSERT (SELECT saved = '2' FROM gql.execute(g,
        'MATCH WALK (:`Start`)-[h:VAL]->{1,2}(:`Start`)
         WHERE COUNT(h) > 1 INSERT (n:Filtered {matched: COUNT(h)}) RETURN n.matched') AS t(saved jsonb)),
        'MATCH WHERE filters bindings before INSERT enforces its binding cap';
    ASSERT (SELECT ids = '{2,3}'::gql.graphid[] FROM gql.query(g,
        'MATCH WALK p = (:`Start`)-[h:VAL|TICK]->{2}(:`Start`)
         WHERE (h.x + 1) = $mapped AND NOT ((h IS LABELED VAL) = $other)
         RETURN EDGE_IDS(p)',
        '{"mapped":[4,null],"other":[false,true]}') AS t(ids gql.graphid[])),
        'mapped property and label comparisons preserve member order and missing values';
    ASSERT (SELECT ids = '{3,2,2,3}'::gql.graphid[] AND total IS NOT DISTINCT FROM ARRAY[NULL,12]::numeric[]
        FROM gql.query(g, walk || ' WHERE h.x * a.factor = $mapped RETURN EDGE_IDS(p), SUM(h.x * a.factor)',
            '{"mapped":[[],[6,6]]}') AS t(ids gql.graphid[], total numeric[])),
        'mapped comparisons and reductions with a broadcast preserve empty leaves, duplicates and frame order';
    ASSERT (SELECT hops = 0 FROM gql.query(g,
        'MATCH WALK p = (:`Start`)-[h:VAL]->{0,1}(:`Start`)
         WHERE h.x = $empty AND h.x IS NOT NULL RETURN PATH_LENGTH(p)', '{"empty":[]}') AS t(hops int)),
        'a zero-hop mapping is empty rather than null';
    ASSERT (SELECT hops = 2 FROM gql.query(g,
        'MATCH WALK p = (:`Start`)-[h:VAL]->{1,2}(b), (:`Start`)-[k:VAL]->{2}(b)
         WHERE CAST(h.x AS INTEGER) = CAST(k.x AS INTEGER) RETURN PATH_LENGTH(p)') AS t(hops int)),
        'whole mapped lists from different paths can be compared without aligning their members';
    ASSERT (SELECT hops = 1 FROM gql.query(g,
        'MATCH p = ANY SHORTEST WALK (:`Start`)-[h:VAL|BAD]->{1,}
             (:`Start` WHERE EDGE_IDS(p) = $good OR PATH_LENGTH(p) = 2)
         WHERE CAST(h.x AS INTEGER) = $mapped RETURN PATH_LENGTH(p)',
        '{"good":[2],"mapped":[3]}') AS t(hops int)),
        'strict mappings do not cast members of unselected unbounded paths';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH p = ANY SHORTEST WALK (:`Start`)-[h:VAL]->{1,2}(:`Start`)
         WHERE CAST(h.x AS INTEGER) = $mapped RETURN PATH_LENGTH(p)',
        '{"mapped":[3,3]}') AS t(hops int)), 'a rejected mapped list does not refill the shortest quota';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH WALK (:`Start`)-[h:BAD]->{1}(b), (b:Unjoined)
         WHERE CAST(h.x AS INTEGER) = $mapped RETURN GRAPH_ID(b)',
        '{"mapped":[3]}') AS t(id gql.graphid)), 'incompatible shared bindings do not evaluate a strict mapping';
    ASSERT (SELECT updated AND hops = 2 FROM gql.execute(g,
        'MATCH WALK p = (s:`Start`)-[h:VAL]->{1,2}(:`Start`)
         WHERE h.x + $increment = $mapped SET s.mapped = TRUE
         RETURN CAST(s.mapped AS BOOLEAN), PATH_LENGTH(p)',
        '{"increment":2,"mapped":[5,5]}') AS t(updated boolean, hops int)),
        'mapped predicates select the pre-write witness for batched SET';
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH WALK (:`Start`)-[h:VAL]->{1}(:`Start`) WHERE h.x = 3 RETURN COUNT(*)') AS t(n bigint);
        RAISE EXCEPTION 'a mapped list was compared to a scalar';
    EXCEPTION WHEN datatype_mismatch THEN
        ASSERT strpos(SQLERRM, 'JSON array') > 0;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (:`Start`) WHERE COUNT(*) > 0 RETURN COUNT(*)') AS t(n bigint);
        RAISE EXCEPTION 'a vertical aggregate was accepted in MATCH WHERE';
    EXCEPTION WHEN grouping_error THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH WALK (:`Start`)-[h:BAD]->{1}(:`Start`) WHERE SUM(CAST(h.x AS INTEGER)) > 0
             RETURN COUNT(*)', '{}', 1, 1) AS t(n bigint);
        RAISE EXCEPTION 'a group predicate bypassed max_states';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (1)') > 0;
    END;
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH WALK (:`Start`)-[h:BAD]->{1}(:`Start`) WHERE SUM(CAST(h.x AS INTEGER)) > 0
             INSERT (:FilteredBad) RETURN COUNT(*) LIMIT 0') AS t(n bigint);
        RAISE EXCEPTION 'terminal paging hid a strict MATCH WHERE error';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, 'MATCH (n:FilteredBad) RETURN GRAPH_ID(n)') AS t(id gql.graphid));

    ASSERT ARRAY(SELECT format('%s:%s:%s:%s', counts, distinct_ids, nonnull, sum)
        FROM gql.query(g, walk || selected ||
            ' RETURN COUNT(h) AS counts, COUNT(DISTINCT h), COUNT(h.x), SUM(CAST(h.x AS INTEGER))
              ORDER BY counts', '{}', 3)
        AS t(counts bigint[], distinct_ids bigint[], nonnull bigint[], sum bigint[])) =
        ARRAY['{0,2}:{0,1}:{0,2}:{NULL,6}', '{1,1}:{1,1}:{1,1}:{3,3}', '{2,0}:{1,0}:{2,0}:{6,NULL}'],
        'aggregates preserve empty leaf lists, their positions, and duplicates within each leaf';
    ASSERT (SELECT mapped = ARRAY['[]','[7,7]']::jsonb[] AND reduced = ARRAY[NULL,7]::numeric[]
        AND labels = ARRAY[0,1]::bigint[]
        FROM gql.query(g, walk || selected ||
            ' ORDER BY COUNT(h) LIMIT 1 RETURN h.x + h.y * $mul,
               SUM(DISTINCT h.x + h.y * $mul), COUNT(DISTINCT LABEL(h))', '{"mul":4}')
        AS t(mapped jsonb[], reduced numeric[], labels bigint[])),
        'arithmetic uses the same member for both properties and distinct reduces each mapped leaf';
    ASSERT (SELECT mapped = ARRAY['edge:VAL','edge:VAL'] AND flags = ARRAY[true,true]
        AND missing = ARRAY[NULL,NULL]::numeric[]
        FROM gql.query(g,
            'MATCH WALK (:`Start`)-[h:VAL]->{2}(:`Start`)
             RETURN $prefix || LABEL(h), (h IS LABELED VAL) OR h.missing, h.x + h.missing',
            '{"prefix":"edge:"}') AS t(mapped text[], flags boolean[], missing numeric[])),
        'flat compound groups preserve typed values, three-valued predicates and missing properties';
    ASSERT (SELECT flags = ARRAY[true,true] AND values_in_order = ARRAY['3',NULL]::jsonb[]
        FROM gql.query(g,
            'MATCH WALK p = (:`Start`)-[h:VAL|TICK]->{2}(:`Start`)
             WHERE EDGE_IDS(p) = $es
             RETURN h.x = 3 OR h.x IS NULL, CASE WHEN h.x > 0 THEN h.x END',
            '{"es":[2,3]}') AS t(flags boolean[], values_in_order jsonb[])),
        'comparison and CASE apply at each group member without replacing null with a JSON null';
    ASSERT (SELECT mapped = ARRAY[4,4]::numeric[] FROM gql.query(g,
        'MATCH WALK (:`Start`)-[h:VAL]->{2}(:`Start`)
         RETURN DISTINCT (h.x + $k) ORDER BY h.x + $k', '{"k":1}') AS t(mapped numeric[])),
        'result keys compare complete expressions including the parameter name and operator';
    ASSERT (SELECT n = 3 AND all_one FROM (
        SELECT count(*) AS n, bool_and(bindings = 1) AS all_one
        FROM gql.query(g, walk || selected || ' RETURN COUNT(h) AS counts, COUNT(*) GROUP BY counts')
            AS t(counts bigint[], bindings bigint)
        ) AS s), 'group by the reduced result rather than the original member IDs';
    ASSERT (SELECT counts = ARRAY['[0,0]','[1,1]']::jsonb[]
        FROM gql.query(g, 'MATCH p = WALK (:`Start`)
            ((()-[h:VAL]->{0,1}()-[:TICK]->()){2}){2} (:`Start`) WHERE PATH_LENGTH(p) = 6
            ORDER BY COUNT(h) LIMIT 1 RETURN COUNT(h)') AS t(counts jsonb[])),
        'a deeper reduction preserves the ragged outer levels and is usable as an input sort key';
    ASSERT (SELECT sums = ARRAY[]::bigint[]
        FROM gql.query(g, 'MATCH p = WALK (:`Start`)
            (()-[h:VAL]->{0,1}()-[:TICK]->()){0,1} (:`Start`)
            WHERE PATH_LENGTH(p) = 0 RETURN SUM(CAST(h.x AS INTEGER))') AS t(sums bigint[])),
        'zero outer repetitions produce an empty SQL array rather than one null';

    ASSERT ARRAY(SELECT counts::text FROM gql.execute(g,
        walk || ', (u:`Start`)' || selected ||
        ' ORDER BY EDGE_IDS(p) LIMIT 1 INSERT (:`Copy`) RETURN SUM(h.x + $k)',
        '{"k":2}', 1, 1, 1) AS t(counts numeric[])) = ARRAY['{10,NULL}'],
        'composed INSERT hydrates only the selected group witness from MATCH';
    ASSERT (SELECT ids = '[[[2,2],[]],[]]' AND totals = '[[6,null],[]]' FROM gql.execute(g,
        'MATCH WALK p = (:`Start`) ((()-[h:VAL]->{0,2}()-[:TICK]->()){0,2}()-[:BAD]->()){2} (:`Start`)
         WHERE EDGE_IDS(p) = $edges
         INSERT (n:`Copy` {ids: GRAPH_ID(h), totals: SUM(CAST(h.x AS INTEGER))}) RETURN n.ids, n.totals',
        '{"edges":[2,2,3,3,4,4]}', 1, 1, 1) AS t(ids jsonb, totals jsonb)),
        'stored aggregates and ID lists distinguish empty leaf groups from empty outer invocations';
    ASSERT (SELECT values = '[4]' AND total = '3' FROM gql.execute(g,
        'MATCH p = WALK (:`Start`)-[h:VAL|BAD]->{1}(:`Start`) ORDER BY EDGE_IDS(p) LIMIT 1
         INSERT (n:`Copy` {`values`: h.x + 1, total: SUM(CAST(h.x AS INTEGER))}) RETURN n.`values`, n.total',
        '{}', 1, 1) AS t(values jsonb, total jsonb)),
        'only the paged groups are evaluated in write values, excluding the invalid BAD member';
    ASSERT (SELECT total = '0' FROM gql.execute(g,
        'MATCH WALK (:`Start`)-[h:BAD]->{1}(:`Start`)
         INSERT (n:`Copy` {total: CASE WHEN COUNT(h) = 2 THEN SUM(CAST(h.x AS INTEGER)) ELSE 0 END})
         RETURN n.total') AS t(total jsonb)),
        'a write CASE does not evaluate an aggregate in an unchosen arm';
    ASSERT (SELECT hops = 1 FROM gql.execute(g,
        'MATCH ANY SHORTEST WALK p = (:`Start`) (()-[h:VAL|BAD]->()){1,2}
             (:`Start` WHERE EDGE_IDS(p) = $good OR PATH_LENGTH(p) = 2)
         ORDER BY SUM(CAST(h.x AS INTEGER)) DESC LIMIT 1
         INSERT (:`Copy`) RETURN PATH_LENGTH(p)', '{"good":[2]}') AS t(hops int)),
        'an INSERT sort key does not cast groups in paths rejected by the selector';
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH WALK (:`Start`)-[h:BAD]->{1}(:`Start`)
             INSERT (:Discard), (:Discard {total: SUM(CAST(h.x AS INTEGER))}) RETURN COUNT(*) LIMIT 0',
             '{}', 1, 2) AS t(n bigint);
        RAISE EXCEPTION 'a terminal limit suppressed a write aggregate error';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, 'MATCH (n:Discard) RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    ASSERT (SELECT count(*) = 3 AND bool_and(current = '9' AND
                   (old = ARRAY[8,NULL]::numeric[] OR old = ARRAY[4,4]::numeric[] OR old = ARRAY[NULL,8]::numeric[]))
        FROM gql.execute(g, walk || ', ()-[e:VAL]->()' || selected ||
            ' SET e.x = 9 RETURN SUM(h.x + h.y), e.x', '{}', 3, 1) AS t(old numeric[], current jsonb)),
        'atomic edits reduce the original group while returning updated singleton values';
    ASSERT (SELECT sums = ARRAY[10]::numeric[] FROM gql.query(g,
        'MATCH p = WALK (:`Start`) (()-[h:VAL|BAD]->{1}()-[:TICK]->()){1} (:`Start`)
         ORDER BY EDGE_IDS(p) LIMIT 1 RETURN SUM(h.x + 1)') AS t(sums numeric[])),
        'typed reductions do not cast members of an input row removed by paging';
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH WALK (:`Start`) (()-[h:BAD]->{1}()-[:TICK]->()){1} (:`Start`)
             RETURN h.x + 1 LIMIT 0') AS t(mapped jsonb[]);
        RAISE EXCEPTION 'a terminal page suppressed a strict cast in a nested group';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH WALK (a:`Start`)-[h:VAL]->{1}(:`Start`)-[t:TICK]->{1}(:`Start`)
             RETURN a.factor + h.x + t.x')
            AS t(mapped numeric[]);
        RAISE EXCEPTION 'a broadcast implicitly aligned independent groups of equal length';
    EXCEPTION WHEN feature_not_supported THEN
        ASSERT strpos(SQLERRM, 'must share an iteration') > 0;
    END;
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE
    g constant text := 'group_iterations';
    flat constant text := 'MATCH p = WALK (a:`Start`) ((n)-[e:Step]->(z)){3} (:`End`)';
    nested constant text := 'MATCH p = WALK (a:`Start`) (((n)-[e:Step]->()){1,2}){2} (:`End`)';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM FROM gql.execute(g, 'INSERT (:`Start` {x: 10, factor:2, bad: ''invalid''}), (:Middle {x: 20}),
        (:Middle {x: 30}), (:`End` {x: 40}) RETURN COUNT(*)', '{}', 1, 4) AS t(n bigint);
    PERFORM gql.create_edge(g, '1', '2', 'Step', '{"x":1}');
    PERFORM gql.create_edge(g, '2', '3', 'Step', '{"x":2}');
    PERFORM gql.create_edge(g, '3', '4', 'Step', '{"x":3}');
    PERFORM gql.create_edge(g, '4', '4', 'Factor', '{"x":40}');

    ASSERT (SELECT mapped = ARRAY[2,4,6]::numeric[] AND total = 12
               AND tuple = ARRAY[22,44,66]::numeric[] AND missing = ARRAY[NULL,NULL,NULL]::numeric[]
        FROM gql.query(g, flat ||
            ' WHERE e.x * a.factor = $wanted AND SUM(a.factor * e.x) = 12
              RETURN e.x * a.factor, SUM(a.factor * e.x), a.factor * (e.x + n.x), e.x * a.missing',
            '{"wanted":[2,4,6]}') AS t(mapped numeric[], total numeric, tuple numeric[], missing numeric[])),
        'the outer start scales every edge and same-body tuple but never joins the group as another member';
    ASSERT (SELECT mapped = ARRAY['[42]','[44,46]']::jsonb[] AND reduced = ARRAY[42,90]::numeric[]
        FROM gql.query(g, nested || ', (:`End`)-[u:Factor]->(:`End`) ORDER BY SUM(a.factor * e.x + u.x) LIMIT 1
            RETURN a.factor * e.x + u.x, SUM(a.factor * e.x + u.x)')
        AS t(mapped jsonb[], reduced numeric[])),
        'broadcasts from both paths preserve ragged frame boundaries and work in input ordering';
    ASSERT (SELECT mapped = ARRAY[]::numeric[] AND total IS NULL FROM gql.query(g,
        'MATCH WALK p = (a:`Start`) (()-[e:Step]->()){0,1} (:`Start`)
         WHERE (e.x * a.bad) = $empty RETURN e.x * a.bad, SUM(e.x * a.bad)', '{"empty":[]}')
        AS t(mapped numeric[], total numeric)),
        'empty groups neither add a singleton member nor cast the invalid singleton property';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, replace(flat, '(:`End`)', '(u:`End`)') ||
        ', (u:Middle) WHERE (e.x * a.bad) = $mapped RETURN GRAPH_ID(u)', '{"mapped":[2,4,6]}')
        AS t(id gql.graphid)),
        'a strict broadcast in MATCH WHERE is not evaluated on incompatible path bindings';
    ASSERT (SELECT values = ARRAY['1','2','3']::jsonb[] FROM gql.query(g, flat ||
        ' RETURN CASE WHEN e.x < 4 THEN e.x ELSE CAST(a.bad AS INTEGER) END') AS t(values jsonb[])),
        'a strict singleton cast is not evaluated in an unchosen arm';
    BEGIN
        PERFORM FROM gql.query(g, flat || ' RETURN e.x * a.bad LIMIT 0') AS t(mapped numeric[]);
        RAISE EXCEPTION 'terminal paging hid a strict broadcast error';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ASSERT (SELECT mapped = ARRAY[2,4,6]::numeric[] AND saved = '[2,4,6]' AND total = '12'
        FROM gql.execute(g, flat ||
            ' INSERT (copied:Broadcast {saved: e.x * a.factor, total: SUM(e.x * a.factor)})
              RETURN e.x * a.factor, copied.saved, copied.total') AS t(mapped numeric[], saved jsonb, total jsonb)),
        'staged INSERT properties and RETURN use the original MATCH singleton';
    BEGIN
        PERFORM FROM gql.execute(g, flat ||
            ' INSERT (fresh:NewBinding {factor:2}), (:NewBinding {saved: e.x * fresh.factor})',
            '{}', 1, 2) AS t(n bigint);
        RAISE EXCEPTION 'a group mapping referenced a newly inserted property';
    EXCEPTION WHEN undefined_column THEN
        ASSERT strpos(SQLERRM, 'only MATCH variables') > 0;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, 'MATCH (n:NewBinding) RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    ASSERT (SELECT mapped = ARRAY[2,4,6]::numeric[] AND saved = '[2,4,6]' AND total = '12' AND current = '5'
        FROM gql.execute(g, flat ||
            ' SET a.factor = 5, a.saved = e.x * a.factor, a.total = SUM(e.x * a.factor)
              RETURN e.x * a.factor, a.saved, a.total, a.factor')
        AS t(mapped numeric[], saved jsonb, total jsonb, current jsonb)),
        'batched SET reads the old singleton in both group results and property inputs';
    BEGIN
        PERFORM FROM gql.query(g, flat || ' RETURN SUM(e.x * n.x)') AS t(n numeric);
        RAISE EXCEPTION 'a horizontal aggregate implicitly aligned two group variables';
    EXCEPTION WHEN grouping_error THEN
        ASSERT strpos(SQLERRM, 'exactly one group variable') > 0;
    END;
    BEGIN
        PERFORM FROM gql.execute(g, flat || ' SET a.invalid = SUM(e.x * n.x) FINISH') AS t(n bigint);
        RAISE EXCEPTION 'a write aggregate implicitly aligned two group variables';
    EXCEPTION WHEN grouping_error THEN
        ASSERT strpos(SQLERRM, 'exactly one group variable') > 0;
    END;
    ASSERT (SELECT mapped = ARRAY[21,32,43]::numeric[] AND reduced = 60
        FROM gql.query(g, flat || ' RETURN e.x + n.x + z.x - n.x, SUM(e.x * a.x)')
        AS t(mapped numeric[], reduced numeric)),
        'different node and edge bindings are zipped by iteration, including repeated use of one member';
    ASSERT (SELECT mapped = ARRAY[]::numeric[] AND n = 0 FROM gql.query(g,
        'MATCH WALK p = (:`Start`) ((n)-[e:Step]->()){0,1} (:`Start`)
         WHERE PATH_LENGTH(p) = 0 RETURN e.x + n.x, COUNT(e.x + e.x)')
        AS t(mapped numeric[], n bigint)),
        'zero iterations yield no tuples, not a row with null member IDs';
    ASSERT (SELECT mapped = ARRAY['[11]','[22,33]']::jsonb[] AND reduced = ARRAY[2,10]::numeric[]
        FROM gql.query(g, nested || ' ORDER BY SUM(e.x + e.x) LIMIT 1 RETURN e.x + n.x, SUM(e.x + e.x)')
        AS t(mapped jsonb[], reduced numeric[])),
        'nested tuples preserve their original frames and can sort by a leaf-wise reduction';
    ASSERT (SELECT mapped = ARRAY['[11]','[22,33]']::jsonb[]
        FROM gql.query(g, nested ||
            ' WHERE SUM(e.x + e.x) = SUM(e.x * $scale + e.x)
                AND SUM(e.x + e.x) <> SUM(e.x + e.x + $delta)
              RETURN e.x + n.x ORDER BY e.x + n.x LIMIT 1',
            '{"scale":1,"delta":1}') AS t(mapped jsonb[])),
        'group predicates can compare shape-preserving reductions of one group';
    ASSERT (SELECT chosen = '[[11],[22,33]]' FROM gql.execute(g, nested ||
        ' WHERE e.x + n.x = e.x * $scale + n.x AND e.x + n.x <> $other
          INSERT (n2:`Copy` {chosen: e.x + n.x}) RETURN n2.chosen',
        '{"scale":1,"other":[[11,22],[33]]}') AS t(chosen jsonb)),
        'a mapped predicate filters aligned ragged INSERT bindings before enforcing the binding cap';
    ASSERT (SELECT chosen = '[6,6]' FROM gql.execute(g, nested || ', (u:`End`)
         ORDER BY SUM(e.x + e.x) DESC LIMIT 1 SET u.chosen = SUM(e.x + e.x) RETURN u.chosen')
         AS t(chosen jsonb)),
         'a batched write picks one witness by ragged horizontal aggregate rather than rejecting conflicting edits';
    ASSERT (SELECT chosen = '[2,10]' FROM gql.execute(g, nested ||
        ' ORDER BY e.x + n.x ASC LIMIT 1
         INSERT (n2:`Copy` {chosen: SUM(e.x + e.x)}) RETURN n2.chosen') AS t(chosen jsonb)),
        'an INSERT can page by an unprojected group mapping before evaluating its RHS';
    ASSERT (SELECT mapped = ARRAY[11,22,33]::numeric[] AND endpoint = '4'
            AND saved = '[11,22,33]' AND optional = '[1,null,3]' AND total = '100'
        FROM gql.execute(g, flat || ', (u:`End`) WHERE GRAPH_ID(u) = 4
            INSERT (a)-[copied:`Copy` {saved: e.x + n.x,
                `optional`: CASE WHEN n.x = 20 THEN e.missing ELSE e.x END,
                total: SUM(e.x * a.x) + u.x}]->(u)
            RETURN e.x + n.x, GRAPH_ID(u), copied.saved, copied.`optional`, copied.total',
            '{}', 1, 1) AS t(mapped numeric[], endpoint gql.graphid, saved jsonb, optional jsonb, total jsonb)),
        'composed INSERT retains flat member tuples from the owning path';
    ASSERT (SELECT count(*) = 2 AND bool_and(current = '200' AND
            (mapped = ARRAY['[11]','[22,33]']::jsonb[] OR mapped = ARRAY['[11,22]','[33]']::jsonb[]))
        FROM gql.execute(g, nested || ', (u:Middle)
            WHERE GRAPH_ID(u) = 2 AND EDGE_IDS(p) = $edges
            SET u.x = 200 RETURN e.x + n.x, u.x',
            '{"edges":[5,6,7]}', 2, 1) AS t(mapped jsonb[], current jsonb)),
        'batched SET reads original node and edge images for aligned group members';
    ASSERT (SELECT saved = '[11,202,33]' AND current = '300' AND total = '606'
        FROM gql.execute(g, flat || ', (u:Middle) WHERE GRAPH_ID(u) = 2
            SET u.saved = e.x + n.x, u.total = SUM(e.x + u.x), u.x = 300 RETURN u.saved, u.x, u.total',
            '{}', 1, 1) AS t(saved jsonb, current jsonb, total jsonb)),
        'SET stores aligned group expressions and aggregates using the pre-update member value';
    ASSERT (SELECT members = '0' AND total IS NULL FROM gql.execute(g,
        'MATCH WALK p = (:`Start`) ((n)-[e:Step]->()){0,1} (:`Start`)
         WHERE PATH_LENGTH(p) = 0
         INSERT (n2:`Copy` {members: COUNT(e), total: SUM(e.x * e.x)}) RETURN n2.members, n2.total')
        AS t(members jsonb, total jsonb)),
        'an empty group stores a zero count but omits a null sum';
    ASSERT (SELECT count_plus = 4 AND sum_plus = 34 AND chosen = '"nonempty"'::jsonb
        FROM gql.query(g, flat ||
            ' ORDER BY COUNT(e) + 1 DESC, COALESCE(SUM(e.x * a.factor), 0) + 1 DESC LIMIT 1
              RETURN COUNT(e) + 1 AS cp, COALESCE(SUM(e.x * a.factor), 0) + 4 AS sp,
                     CASE WHEN COUNT(e) > 0 THEN ''nonempty'' ELSE ''empty'' END AS tag
              ORDER BY COUNT(e) + 2 DESC')
        AS t(count_plus numeric, sum_plus numeric, chosen jsonb)),
        'compound horizontal aggregates stage across input ORDER BY, RETURN, and terminal ORDER BY';
    ASSERT (SELECT grp = 4 AND total = 35
        FROM gql.query(g, flat ||
            ' RETURN COUNT(e) + 1 AS grp, SUM(COALESCE(SUM(e.x * a.factor), 0) + 5) AS total
              GROUP BY COUNT(e) + 1
              ORDER BY SUM(COUNT(e) + 1) DESC')
        AS t(grp numeric, total numeric)),
        'compound horizontal aggregates stage in GROUP BY, vertical aggregate operands, and grouped ORDER BY';
    ASSERT (SELECT n = 1
        FROM gql.query(g, flat ||
            ' RETURN COUNT(*) AS n
              GROUP BY COUNT(e) + 1
              ORDER BY COUNT(e) + 1 DESC')
        AS t(n bigint)),
        'an unprojected compound horizontal aggregate in GROUP BY can also order the grouped result';
    BEGIN
        PERFORM FROM gql.execute(g, 'MATCH (n:`Start`) SET n.invalid = COUNT(*) RETURN n.invalid') AS t(value jsonb);
        RAISE EXCEPTION 'accepted a vertical aggregate in the SET expression';
    EXCEPTION WHEN grouping_error THEN
        ASSERT strpos(SQLERRM, 'require a MATCH group variable') > 0;
    END;
    PERFORM gql.drop_graph(g);
END;
$$;
SELECT gql.drop_graph('segmented') \gset
REVOKE USAGE ON SCHEMA gql FROM gql_segmented_reader;
DROP ROLE gql_segmented_reader;
DROP EXTENSION pg_gql;
\echo GQL segmented path checks passed
