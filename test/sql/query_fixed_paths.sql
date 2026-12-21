-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;
-- The legacy count and prefix aggregation plans are tested here.
SET pg_gql.legacy_return_grouping = on;
CREATE ROLE gql_fixed_reader;
SELECT gql.create_graph('fixed_paths') \gset

DO $$
DECLARE
    g text := 'fixed_paths';
    mixed text := 'MATCH p = (a:`Start`)-[e:STEP]->(b:Pivot&Active)<-[f:BACK]-(c:`End`)';
    fixed_body text := '(:`Start`)' || repeat('-[:SELF]->(:`Start`)', 8);
    long_body text := '(a:`Start`)' || repeat('-[e:SELF]->(a)', 63);
    result bigint[];
    test_case record;
    state text;
BEGIN
    PERFORM * FROM gql.execute(g, 'INSERT (n:`Start`) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    PERFORM * FROM gql.execute(g, 'INSERT (n:Pivot&Active {`floor`: 2}) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    PERFORM * FROM gql.execute(g, 'INSERT (n:`End`) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    PERFORM * FROM gql.execute(g, 'INSERT (n:Pivot&Active&Blocked {`floor`: 3}) RETURN GRAPH_ID(n)')
        AS t(id gql.graphid);
    PERFORM * FROM gql.execute(g, 'INSERT (n:Pivot&Active {`floor`: 4}) RETURN GRAPH_ID(n)')
        AS t(id gql.graphid);
    PERFORM * FROM gql.execute(g, 'INSERT (n:`End`&Blocked) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    PERFORM gql.create_edge(g, '1', '2', 'STEP', '{"weight":10}');
    PERFORM gql.create_edge(g, '1', '2', 'STEP', '{"weight":20}');
    PERFORM gql.create_edge(g, '3', '2', 'BACK', '{"score":40}');
    PERFORM gql.create_edge(g, '2', '1', 'LOOP');
    PERFORM gql.create_edge(g, '1', '4', 'STEP', '{"weight":30}');
    PERFORM gql.create_edge(g, '3', '4', 'BACK', '{"score":"hidden intermediate"}');
    PERFORM gql.create_edge(g, '1', '5', 'STEP', '{"weight":40}');
    PERFORM gql.create_edge(g, '3', '5', 'BACK', '{"score":"invisible edge","private":true}');
    PERFORM gql.create_edge(g, '6', '2', 'BACK', '{"score":"hidden endpoint"}');
    PERFORM gql.create_edge(g, '1', '1', 'SELF');

    ASSERT (SELECT edge_ids::bigint[] = ARRAY[8,9]::bigint[]
                   AND node_ids::bigint[] = ARRAY[1,2,3]::bigint[]
                   AND label = 'BACK' AND middle = ARRAY['Pivot','Active'] AND score = 40
            FROM gql.query(g, mixed ||
                   ' WHERE GRAPH_ID(c) = $last AND b.`floor` = 2 AND LABEL(f) = ''BACK''
                     AND PATH_LENGTH(p) = 2 AND EDGE_IDS(p) <> $excluded
                     RETURN EDGE_IDS(p), NODE_IDS(p), LABEL(f), LABELS(b), CAST(f.score AS INTEGER)',
                   '{"last":3,"excluded":[7,9]}', 1, 1)
            AS t(edge_ids gql.graphid[], node_ids gql.graphid[], label text, middle text[], score int));
    SELECT array_agg(id::bigint ORDER BY id) INTO result FROM gql.query(g, mixed ||
        ' WHERE GRAPH_ID(b) = 2 AND GRAPH_ID(c) = 3 RETURN GRAPH_ID(e)', '{}', 2, 1)
        AS t(id gql.graphid);
    ASSERT result = ARRAY[7,8]::bigint[];
    ASSERT (SELECT id = '9' FROM gql.query(g, mixed ||
        ' WHERE GRAPH_ID(b) = 2 AND GRAPH_ID(c) = 3 RETURN DISTINCT GRAPH_ID(f)', '{}', 1, 1)
        AS t(id gql.graphid));
    BEGIN
        PERFORM * FROM gql.query(g, mixed ||
            ' WHERE GRAPH_ID(b) = 2 AND GRAPH_ID(c) = 3 RETURN GRAPH_ID(f)', '{}', 1, 1)
            AS t(id gql.graphid);
        RAISE EXCEPTION 'fixed path silently truncated at max_rows';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;

    ASSERT (SELECT ns::bigint[] = ARRAY[1,2,1]::bigint[] AND es::bigint[] = ARRAY[7,7]::bigint[]
            FROM gql.query(g,
                'MATCH p = (a:`Start`)-[e:STEP]->(b)<-[e:STEP]-(a)
                 WHERE GRAPH_ID(e) = 7 RETURN NODE_IDS(p), EDGE_IDS(p)')
            AS t(ns gql.graphid[], es gql.graphid[]));
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH (:`Start`)-[e:STEP]->(:Pivot)<-[e:STEP]-(c)
         WHERE GRAPH_ID(e) = 7 RETURN GRAPH_ID(c)') AS t(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (a:`Start`)-[e:STEP]->(b)<-[e:BACK]-(a) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (a:`Start`)-[e:STEP]->(b)-[e:STEP]->(a) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (a:`Start`)-[:STEP]->(b)-[:LOOP]->(a:`End`) RETURN GRAPH_ID(a)') AS t(id gql.graphid));
    ASSERT (SELECT count(*) = 2 AND bool_and(id = '2') FROM gql.query(g,
        'MATCH (:`Start`)-[:STEP]->(b:Pivot WHERE b.`floor` = $`floor`),
               (b:Active WHERE NOT (GRAPH_ID(b) = 4 OR b.`floor` IS NULL))
         RETURN GRAPH_ID(b)', '{"floor":2}') AS t(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (:`Start`)-[:STEP]->(b WHERE b.`floor` = 2),
               (b WHERE b.`floor` <> 2) RETURN GRAPH_ID(b)') AS t(id gql.graphid)),
        'each occurrence of a shared node must pass its own inline predicate';
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[7,8]::bigint[] FROM gql.query(g,
        'MATCH (a:`Start` WHERE f.weight IS NOT NULL)-[e:STEP WHERE e.weight = f.weight]->(b:Pivot),
               (b)<-[f:STEP]-(a WHERE b.`floor` = 2) RETURN GRAPH_ID(e)') AS t(id gql.graphid)),
        'resolve both operands against their own bindings across connected patterns';
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[7,8]::bigint[] FROM gql.query(g,
        'MATCH (WHERE b IS LABELED Pivot&Active)-[:STEP WHERE GRAPH_ID(b) = $dest]->(b)
         <-[e:STEP]-(a WHERE GRAPH_ID(a) = 1)
         RETURN DISTINCT GRAPH_ID(e)', '{"dest":2}') AS t(id gql.graphid));
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH (pivot:Pivot WHERE GRAPH_ID(pivot) = 2) RETURN GRAPH_ID(pivot)') AS t(id gql.graphid));
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH p = (a:`Start` WHERE PATH_LENGTH(p) = 0) RETURN GRAPH_ID(a)') AS t(id gql.graphid));
    ASSERT (SELECT id = '8' FROM gql.query(g,
        'MATCH (a:`Start`)-[e:STEP WHERE CAST(e.weight AS INTEGER) = $weight]->(b)-[:LOOP]->(a)
         WHERE CAST(b.`floor` AS INTEGER) = 2 RETURN GRAPH_ID(e)', '{"weight":20}')
        AS t(id gql.graphid)),
        'inline and clause casts qualify only complete structural matches';
    ASSERT (SELECT es::bigint[] = ARRAY[8,8]::bigint[] FROM gql.query(g,
        'MATCH p = (a:`Start`)-[e:STEP WHERE e.weight = $weight OR e.weight = 10]->(b:Pivot)
         -[e WHERE NOT (GRAPH_ID(e) = 7 OR e.weight IS NULL)]-(a) RETURN EDGE_IDS(p)',
         '{"weight":20}') AS t(es gql.graphid[])),
        'a repeated edge must pass each occurrence predicate regardless of orientation';
    ASSERT (SELECT ns::bigint[] = ARRAY[1,2,1,1]::bigint[]
                   AND es::bigint[] = ARRAY[8,10,16]::bigint[]
            FROM gql.query(g,
                'MATCH p = (a:`Start`)-[e:STEP]->(:Pivot)-[:LOOP]->(a)-[:SELF]->(a:`Start`)
                 WHERE GRAPH_ID(e) = 8 RETURN NODE_IDS(p), EDGE_IDS(p)')
            AS t(ns gql.graphid[], es gql.graphid[]));
    ASSERT ARRAY(SELECT format('%s:%s', id, hops) FROM gql.query(g,
            'MATCH p = ANY (((:`Start`)-[e:STEP]->(b:Pivot WHERE GRAPH_ID(b) = 2)
                              WHERE e.weight = $weight) WHERE b.`floor` = 2)
             RETURN GRAPH_ID(e), PATH_LENGTH(p)', '{"weight":20}')
            AS t(id gql.graphid, hops int)) = ARRAY['8:1'],
        'the body WHERE and endpoint predicate must both apply before ranking';
    ASSERT ARRAY(SELECT id::bigint FROM gql.query(g,
            'MATCH ((a:`Start`) WHERE GRAPH_ID(a) = 1)-[:STEP]->
                    ((b:Pivot)<-[:BACK]-(:`End`&!Blocked) WHERE b.`floor` = 2),
                    (b:Active) RETURN GRAPH_ID(b)')
            AS t(id gql.graphid)) = ARRAY[2,2]::bigint[],
        'parentheses preserve singleton bindings across concatenation and separate patterns';
    ASSERT (SELECT ns::text = '{1,2,3}' AND es::text = '{8,9}'
                   AND a = s AND b = mid AND mid = joined AND c = tail
        FROM gql.query(g,
            'MATCH p = ACYCLIC (a:`Start`)
               ((s:`Start`)-[e:STEP]->(b:Pivot) WHERE e.weight = 20)
               ((mid:Active&!Blocked WHERE mid.`floor` = 2)<-[:BACK]-(c:`End`&!Blocked))
               (tail:`End`), (joined)((mid))
             RETURN NODE_IDS(p), EDGE_IDS(p), GRAPH_ID(a), GRAPH_ID(s),
                    GRAPH_ID(b), GRAPH_ID(mid), GRAPH_ID(joined), GRAPH_ID(c), GRAPH_ID(tail)')
        AS t(ns gql.graphid[], es gql.graphid[], a gql.graphid, s gql.graphid, b gql.graphid,
             mid gql.graphid, joined gql.graphid, c gql.graphid, tail gql.graphid)),
        'co-located aliases share one node, its predicates, and one position in an acyclic path';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (a:`Start`)((b:`End`)) RETURN GRAPH_ID(a)') AS t(id gql.graphid)),
        'a node must satisfy all co-located label expressions';
    ASSERT ARRAY(SELECT id::bigint FROM gql.execute(g,
            'MATCH ANY (:`Start`)-[:STEP]->(b:Pivot) ((peer:Active&!Blocked WHERE peer.`floor` = 2))
             SET peer.checked = TRUE RETURN GRAPH_ID(b)')
            AS t(id gql.graphid)) = ARRAY[2]::bigint[],
        'a write can target a co-located alias without affecting multiple nodes';
    ASSERT ARRAY(SELECT id::bigint FROM gql.execute(g,
            'MATCH ANY (part = (:`Start`)-[e:STEP]->(b:Pivot WHERE b.`floor` = 2)
                        WHERE EDGE_IDS(part) = $chosen)
             SET e.parenthesized = TRUE RETURN GRAPH_ID(e)', '{"chosen":[8]}')
            AS t(id gql.graphid)) = ARRAY[8]::bigint[];
    ASSERT ARRAY(SELECT id::bigint FROM gql.query(g,
            'MATCH ' || repeat('(', 32) || '(n:`Start`)' || repeat(')', 32) || ' RETURN GRAPH_ID(n)')
            AS t(id gql.graphid)) = ARRAY[1]::bigint[];
    ASSERT (SELECT ns::text = '{1}' FROM gql.query(g,
            'MATCH p = (n:`Start`)' || repeat('(())', 32) || ' RETURN NODE_IDS(p)')
            AS t(ns gql.graphid[])),
        'the maximum number of co-located patterns still binds a single path position';

    ASSERT (SELECT hops = 8 AND ns::bigint[] = array_fill(1::bigint, ARRAY[9])
                   AND es::bigint[] = array_fill(16::bigint, ARRAY[8])
            FROM gql.query(g, 'MATCH p = ' || fixed_body ||
                           ' RETURN PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p)', '{}', 1, 1)
            AS t(hops int, ns gql.graphid[], es gql.graphid[]));
    ASSERT (SELECT hops = 64 AND ns::bigint[] = array_fill(1::bigint, ARRAY[64]) || 2::bigint
                   AND es::bigint[] = array_fill(16::bigint, ARRAY[63]) || 7::bigint
            FROM gql.query(g, 'MATCH p = (' || long_body || ')-[last:STEP]->(b:Pivot)
                WHERE GRAPH_ID(last) = 7 RETURN PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p)')
            AS t(hops int, ns gql.graphid[], es gql.graphid[])),
        'a 64-hop fixed path preserves all positions after flattening and appending a final edge';
    FOR test_case IN SELECT * FROM (VALUES
        ('MATCH p = ' || long_body || '-[e:SELF]->(a)-[e:SELF]->(a) RETURN PATH_LENGTH(p)', '54000'),
        ('MATCH p = (' || long_body || '-[e:SELF]->(a))-[e:SELF]->(a) RETURN PATH_LENGTH(p)', '54000'),
        ('MATCH ' || repeat('(', 33) || '(n)' || repeat(')', 33) || ' RETURN GRAPH_ID(n)', '54000'),
        ('MATCH (a)' || repeat('(())', 33) || ' RETURN GRAPH_ID(a)', '54000'),
        ('MATCH p = (n)((p)) RETURN GRAPH_ID(n)', '42712'),
        ('MATCH (a)((e))-[e]->(b) RETURN GRAPH_ID(a)', '42000'),
        ('MATCH (a)-[]->(b)-[a]->(c) RETURN GRAPH_ID(c)', '42000'),
        ('MATCH p = (a)-[]->(b)-[]->(p) RETURN GRAPH_ID(a)', '42712'),
        ('MATCH (a)-[]->(b)-[f]->(c) RETURN LABELS(f)', '42804'),
        ('MATCH (a)-[]->(b)-[f]->(c) RETURN GRAPH_ID(unbound)', '42000'),
        ('MATCH p = (:`Start` WHERE GRAPH_ID(n) = 1) RETURN PATH_LENGTH(p)', '42000'),
        ('MATCH (a)-[:STEP WHERE e.weight = 20]->(b) RETURN GRAPH_ID(b)', '42000'),
        ('MATCH ALL SHORTEST (a)-[e WHERE CAST(e.weight AS INTEGER) = 20]->(b) RETURN GRAPH_ID(b)', '0A000')
    ) AS cases(statement, expected)
    LOOP
        state := NULL;
        BEGIN
            PERFORM * FROM gql.query(g, test_case.statement) AS t(id gql.graphid);
        EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE;
        END;
        ASSERT state IS NOT DISTINCT FROM test_case.expected,
            format('query %s returned %s, expected %s', test_case.statement, state, test_case.expected);
    END LOOP;
    ASSERT (SELECT id = '1' FROM gql.execute(g,
        'MATCH (a WHERE GRAPH_ID(a) = 1) REMOVE a.unused RETURN GRAPH_ID(a)', '{}', 1, 1)
        AS t(id gql.graphid));
    ASSERT (SELECT id = '7' FROM gql.execute(g,
        'MATCH ()-[e WHERE GRAPH_ID(e) = 7]->() REMOVE e.unused RETURN GRAPH_ID(e)', '{}', 1, 1)
        AS t(id gql.graphid));
END;
$$;

DO $$
DECLARE
    g text := 'fixed_paths';
    branches text := 'MATCH p = (a:`Start`)-[e:STEP]->(b:Pivot), tail = (c:`End`), q = (b:Active)<-[f:BACK]-(c)';
    two_terms text := '(a:`Start`)' || repeat('-[:SELF]->(a:`Start`)', 2);
    selected text := 'MATCH REPEATABLE ELEMENTS p = ANY (a:`Start`)-[e:STEP]->(b:Pivot),
                      q = SHORTEST 2 (b)<-[f:STEP]-(a) WHERE GRAPH_ID(b) = 2';
    chosen gql.graphid;
    max_patterns text;
    loop_path text := '(a:`Start`)' || repeat('-[e:SELF]->(a)', 8);
    distinct_edges text;
    test_case record;
    state text;
BEGIN
    -- Bindings shared with later patterns still constrain the result.
    ASSERT (SELECT head::bigint[] = ARRAY[8]::bigint[] AND back::bigint[] = ARRAY[2,3]::bigint[]
                   AND tail::bigint[] = ARRAY[3]::bigint[] AND cardinality(empty_edges) = 0
                   AND hops = 0 AND labels = ARRAY['Pivot','Active'] AND score = 40
            FROM gql.query(g, branches ||
                 ' WHERE GRAPH_ID(b) = 2 AND EDGE_IDS(p) = $head AND NODE_IDS(tail) = $tail
                   AND PATH_LENGTH(q) = 1 AND LABEL(f) = ''BACK''
                   RETURN EDGE_IDS(p), NODE_IDS(q), NODE_IDS(tail), EDGE_IDS(tail),
                          PATH_LENGTH(tail), LABELS(b), CAST(f.score AS INTEGER)',
                 '{"head":[8],"tail":[3]}', 1, 1)
            AS t(head gql.graphid[], back gql.graphid[], tail gql.graphid[], empty_edges gql.graphid[],
                 hops int, labels text[], score int));
    ASSERT (SELECT count(*) = 4 FROM gql.query(g, branches ||
        ' WHERE GRAPH_ID(b) = 2 RETURN GRAPH_ID(b)', '{}', 4, 1) AS t(id gql.graphid));
    ASSERT (SELECT id = '2' FROM gql.query(g, branches ||
        ' WHERE GRAPH_ID(b) = 2 RETURN DISTINCT GRAPH_ID(b)', '{}', 1, 1) AS t(id gql.graphid));
    BEGIN
        PERFORM * FROM gql.query(g, branches ||
            ' WHERE GRAPH_ID(b) = 2 RETURN GRAPH_ID(b)', '{}', 1, 1) AS t(id gql.graphid);
        RAISE EXCEPTION 'connected MATCH silently truncated at max_rows';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;

    ASSERT (SELECT ns::bigint[] = ARRAY[2,1]::bigint[]
                   AND first_edge = second_edge AND second_edge::bigint[] = ARRAY[7]::bigint[]
                   AND label = 'STEP' AND labels = ARRAY['Pivot','Active']
            FROM gql.query(g,
                'MATCH p = (:`Start`)-[e:STEP]->(:Pivot), q = (b:Pivot)<-[e:STEP]-(a:`Start`)
                 WHERE GRAPH_ID(e) = 7 RETURN NODE_IDS(q), EDGE_IDS(p), EDGE_IDS(q), LABEL(e), LABELS(b)',
                '{}', 1)
            AS t(ns gql.graphid[], first_edge gql.graphid[], second_edge gql.graphid[], label text, labels text[]));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (:`Start`)-[e:STEP]->(:Pivot), (:Pivot)<-[e:BACK]-(:`Start`) RETURN GRAPH_ID(e)')
        AS t(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (:`Start`)-[:STEP]->(b:Pivot), (b:`End`)<-[:BACK]-(:`End`) RETURN GRAPH_ID(b)')
        AS t(id gql.graphid));

    SELECT min(id::bigint)::text::gql.graphid INTO chosen FROM gql.query(g,
            selected || ' RETURN GRAPH_ID(e)') AS t(id gql.graphid);
    ASSERT (SELECT ARRAY_AGG(es::text ORDER BY es) = ARRAY['{7}', '{8}']
                   AND bool_and(head = ARRAY[chosen])
            FROM gql.query(g, selected || ' RETURN EDGE_IDS(p), EDGE_IDS(q)', '{}', 2, 1)
            AS t(head gql.graphid[], es gql.graphid[])),
        'each path spends its own quota before joining shared endpoints';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        selected || ' AND GRAPH_ID(e) <> $chosen RETURN GRAPH_ID(e)',
        jsonb_build_object('chosen', chosen::bigint)) AS t(id gql.graphid)),
        'a rejected joined result cannot promote an unselected path';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ANY (a:`Start`)-[e:STEP]->(b:Pivot),
               (a)-[f:STEP WHERE GRAPH_ID(f) <> $chosen]->(b)
         WHERE GRAPH_ID(b) = 2 AND GRAPH_ID(e) = GRAPH_ID(f) RETURN GRAPH_ID(e)',
        jsonb_build_object('chosen', chosen::bigint)) AS t(id gql.graphid)),
        'a clause-level edge equality must not refill the earlier path quota';
    ASSERT (SELECT array_agg(id::bigint) = ARRAY[8]::bigint[] FROM gql.query(g,
        'MATCH ALL SHORTEST (a:`Start`)-[e:STEP]->(b:Pivot WHERE b.`floor` = 2),
               ANY (a)-[f:STEP WHERE f.weight = 20]->(b)
         WHERE e.weight = f.weight RETURN GRAPH_ID(f)') AS t(id gql.graphid)),
        'an inline predicate qualifies candidates of a ranked path before its quota';
    ASSERT (SELECT ns::text = '{1,2}' FROM gql.query(g,
        'MATCH ANY (leg = (:`Start`)-[:STEP]->(b:Pivot))
                   ((tip WHERE GRAPH_ID(b) = GRAPH_ID(tip) AND EDGE_IDS(leg) = $edges)),
               (tip) RETURN NODE_IDS(leg)', '{"edges":[8]}') AS t(ns gql.graphid[])),
        'a selective path can use its own subpath and locally declared boundary aliases';
    ASSERT (SELECT n = 1 FROM gql.query(g,
        'MATCH ANY (a:`Start`)-[:SELF]->(a)-[:STEP]->(b:Pivot), (a)
         WHERE GRAPH_ID(b) = 2 RETURN COUNT(*)') AS t(n bigint)),
        'a variable occurring at an endpoint and inside the same selected path can still join';
    ASSERT (SELECT n = 1 FROM gql.query(g,
        'MATCH (a:`Start`)-[e:STEP WHERE e.weight = 20]->(b:Pivot)<-[:BACK]-(c:`End`), ANY (b)
         WHERE GRAPH_ID(b) = 2 AND GRAPH_ID(c) = 3 RETURN COUNT(*)') AS t(n bigint)),
        'a boundary of the selective path can join an interior binding of a non-selective path';
    ASSERT (SELECT array_agg(back::text ORDER BY back) = ARRAY['{7}', '{8}']
                   AND bool_and(head = back AND nodes::text = '{2,1}')
            FROM gql.query(g,
                'MATCH p = ALL (a:`Start`)-[e:STEP]-(b:Pivot),
                       q = (b)-[e:STEP]-(a)
                 WHERE GRAPH_ID(b) = 2 RETURN EDGE_IDS(p), EDGE_IDS(q), NODE_IDS(q)')
            AS t(head gql.graphid[], back gql.graphid[], nodes gql.graphid[])),
        'shared edges constrain identity without duplicating independent traversal orientations';
    ASSERT (SELECT id = '7' FROM gql.query(g,
        'MATCH ALL SHORTEST (s:`End` WHERE GRAPH_ID(s) = 3),
               (a:`Start`)-[e:STEP WHERE GRAPH_ID(e) = 7]->(b), (b)<-[e:STEP]-(a)
         RETURN GRAPH_ID(e)') AS t(id gql.graphid)),
        'an unrelated selector does not prohibit sharing between non-selective paths';
    ASSERT (SELECT array_agg(id::bigint) = ARRAY[8]::bigint[] FROM gql.query(g,
        'MATCH ANY (a:`Start`)-[e:STEP WHERE e.weight = 20]->(b),
               (b)<-[f:STEP WHERE e.weight = f.weight]-(a) RETURN GRAPH_ID(f)')
        AS t(id gql.graphid)), 'unranked patterns can still qualify against other bindings';
    ASSERT (SELECT array_agg(head::bigint ORDER BY head) = ARRAY[7,8]::bigint[]
                   AND bool_and(head = next)
            FROM gql.query(g,
                'MATCH (:`Start`)-[e:STEP]->(b:Pivot WHERE b.`floor` = 2), (c:`End`),
                       ALL (a:`Start` WHERE GRAPH_ID(c) = 3)-[f:STEP WHERE f.weight = e.weight]->(b)
                 RETURN GRAPH_ID(e), GRAPH_ID(f)', '{}', 2)
            AS t(head gql.graphid, next gql.graphid)),
        'a non-selective path can reference two earlier paths';
    ASSERT (SELECT count(*) = 1 AND bool_and(head = chosen AND head <> next)
            FROM gql.query(g,
                'MATCH ANY (a:`Start`)-[e:STEP]->(b:Pivot),
                       (a)-[f:STEP WHERE f.weight <> e.weight]->(b)
                 WHERE GRAPH_ID(b) = 2 RETURN GRAPH_ID(e), GRAPH_ID(f)')
            AS t(head gql.graphid, next gql.graphid)),
        'a later non-selective path can reference the preceding winner';
    ASSERT (SELECT es::text = '{8}' AND ns::text = '{1,2}' FROM gql.query(g,
        'MATCH seed = (x:`End` WHERE GRAPH_ID(x) = 3),
               p = ANY (b:Pivot)<-[e:STEP WHERE e.weight = 20]-(a:`Start`),
               q = (a WHERE PATH_LENGTH(seed) = 0 AND EDGE_IDS(seed) = $empty
                           AND NODE_IDS(seed) = $stop AND NODE_IDS(p) = $reverse)
                       -[:STEP WHERE EDGE_IDS(q) = EDGE_IDS(p)]->(b)
         RETURN EDGE_IDS(q), NODE_IDS(q)',
        '{"empty":[],"stop":[3],"reverse":[2,1]}', 1) AS t(es gql.graphid[], ns gql.graphid[])),
        'non-selective inline predicates can use metadata from both earlier paths';
    ASSERT (SELECT chosen_ids::text = '{8}' AND leg_nodes::text = '{2,1}' FROM gql.query(g,
        'MATCH ANY (leg = (b:Pivot)<-[e:STEP WHERE e.weight = 20]-(:`Start`))-[:SELF]->(:`Start`),
               q = (:`Start` WHERE NODE_IDS(leg) = $reverse)
                       -[:STEP WHERE EDGE_IDS(q) = EDGE_IDS(leg)]->(b)
         RETURN EDGE_IDS(q), NODE_IDS(leg)',
        '{"reverse":[2,1]}', 1) AS t(chosen_ids gql.graphid[], leg_nodes gql.graphid[])),
        'a later non-selective path can use a slice of a preceding selected path';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ANY (a:`Start`)-[e:STEP]->(b:Pivot),
               (a)-[f:STEP WHERE f.weight = e.weight AND f.weight = $other]->(b)
         WHERE GRAPH_ID(b) = 2 RETURN GRAPH_ID(f)',
         jsonb_build_object('other', CASE WHEN chosen = '7' THEN 20 ELSE 10 END)) AS t(id gql.graphid)),
        'a later path with no qualifying candidate does not refill an earlier quota';
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[7,8]::bigint[] AND bool_and(id = witness)
            FROM gql.query(g,
                'MATCH (a:`Start`)-[e:STEP WHERE e.weight = f.weight]->(b:Pivot),
                       SHORTEST 2 (a)-[f:STEP]->(b)
                 WHERE GRAPH_ID(b) = 2 RETURN GRAPH_ID(e), GRAPH_ID(f)', '{}', 2)
            AS t(id gql.graphid, witness gql.graphid)),
        'a non-selective path can reference a later selected witness';
    ASSERT (SELECT es::text = '{8}' AND ns::text = '{2,1}' FROM gql.query(g,
        'MATCH goal = (a:`Start` WHERE NODE_IDS(leg) = $reverse AND PATH_LENGTH(seed) = 0)
                      -[:STEP WHERE EDGE_IDS(goal) = EDGE_IDS(leg)]->(b:Pivot),
               (leg = (b:Pivot)<-[e:STEP WHERE e.weight = 20 AND z.`floor` = 2]-(a:`Start`))-[:SELF]->(a),
               seed = (z:Pivot WHERE GRAPH_ID(z) = 2)
         RETURN EDGE_IDS(goal), NODE_IDS(leg)', '{"reverse":[2,1]}', 1)
        AS t(es gql.graphid[], ns gql.graphid[])),
        'non-selective predicates may refer to later named paths and subpaths';
    ASSERT (SELECT id = '1' AND marked = 'true'::jsonb FROM gql.execute(g,
        'MATCH ANY (a:`Start`)-[e:STEP]->(b:Pivot),
               (a)-[f:STEP WHERE f.weight <> e.weight AND a.cross_ranked IS NULL]->(b)
         WHERE GRAPH_ID(b) = 2 LIMIT 1
         SET a.cross_ranked = TRUE RETURN GRAPH_ID(a), a.cross_ranked',
        '{}', 1, 1) AS t(id gql.graphid, marked jsonb)),
        'a non-selective path can qualify against a selected write witness';
    ASSERT ARRAY(SELECT id::bigint FROM gql.execute(g,
        'MATCH (a:`Start`)-[f:STEP WHERE f.weight = e.weight]->(b:Pivot),
               SHORTEST 2 (a)-[e:STEP]->(b)
         WHERE GRAPH_ID(b) = 2 SET f.rechecked = TRUE RETURN GRAPH_ID(f)') AS t(id gql.graphid)
        ORDER BY id) = ARRAY[7,8]::bigint[],
        'ranked writes can recheck target conditions against each original witness';
    ASSERT (SELECT n = 0 FROM gql.query(g,
        'MATCH (a:`Start`)-[:STEP]->(b), SHORTEST 0 GROUPS (b) RETURN COUNT(*)') AS t(n bigint));
    ASSERT (SELECT count(*) = 1 AND bool_and(head[1] IN ('7', '8') AND back[1] IN ('7', '8'))
            FROM gql.query(g,
                'MATCH REPEATABLE ELEMENTS p = (a:`Start`)-[:STEP]->(b:Pivot), q = (b)<-[:STEP]-(a)
                 KEEP ANY 1 TRAIL PATHS WHERE GRAPH_ID(b) = 2 RETURN EDGE_IDS(p), EDGE_IDS(q)')
            AS t(head gql.graphid[], back gql.graphid[])),
        'KEEP selects for both named paths before joining their shared endpoints';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (a:`Start`)-[:SELF]->(a), (a)-[:STEP]->(b) KEEP ACYCLIC RETURN GRAPH_ID(b)')
        AS t(id gql.graphid)), 'a mode-only KEEP also constrains the first path in a list';

    ASSERT (SELECT n = 6 FROM gql.query(g,
        'MATCH (a:`Start`), (a), () RETURN COUNT(*)') AS t(n bigint)),
        'a disconnected anonymous term multiplies the shared binding by every visible node';
    ASSERT (SELECT n = 1 FROM gql.query(g,
        'MATCH (a), (b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 1 RETURN COUNT(*)') AS t(n bigint)),
        'different variable names do not require distinct nodes';
    ASSERT (SELECT array_agg(back::bigint ORDER BY back) = ARRAY[7,8]::bigint[]
                   AND bool_and(head = chosen)
            FROM gql.query(g,
                'MATCH ANY (a:`Start`)-[e:STEP]->(b:Pivot),
                       SHORTEST 2 (c:Pivot)<-[f:STEP]-(d:`Start`)
                 WHERE GRAPH_ID(b) = 2 AND GRAPH_ID(c) = 2 RETURN GRAPH_ID(e), GRAPH_ID(f)',
                '{}', 2)
            AS t(head gql.graphid, back gql.graphid)),
        'each disconnected path selects independently before taking the product';

    max_patterns := 'MATCH ' || two_terms || ', ' || two_terms || ', ' || two_terms || ', p = ' || two_terms;
    ASSERT (SELECT ns::bigint[] = ARRAY[1,1,1]::bigint[] AND es::bigint[] = ARRAY[16,16]::bigint[]
            FROM gql.query(g, max_patterns || ' RETURN NODE_IDS(p), EDGE_IDS(p)', '{}', 1, 1)
            AS t(ns gql.graphid[], es gql.graphid[]));
    ASSERT (SELECT es::bigint[] = ARRAY[16,16,16]::bigint[]
            FROM gql.query(g, max_patterns || '-[:SELF]->(a:`Start`) RETURN EDGE_IDS(p)')
            AS t(es gql.graphid[])),
        'a ninth written edge in a separate path preserves shared endpoints and path length';
    ASSERT (SELECT id = '16'
            FROM gql.query(g, 'MATCH ' || loop_path || repeat(', ' || loop_path, 15) ||
                ' RETURN GRAPH_ID(e)') AS t(id gql.graphid)),
        '128 written terms can share an edge binding without losing occurrences';
    SELECT string_agg(format('(n%s)-[e%s WHERE GRAPH_ID(e%s) = %s]->(n%s)',
                             source, id, id, id, target), ', ' ORDER BY id)
      INTO distinct_edges FROM fixed_paths.edges WHERE id <> '16';
    ASSERT (SELECT n = 1 FROM gql.query(g, 'MATCH DIFFERENT EDGES ' || distinct_edges ||
                ' RETURN COUNT(*)') AS t(n bigint));
    ASSERT (SELECT n = 0 FROM gql.query(g, 'MATCH DIFFERENT EDGES ' || distinct_edges ||
                ', (n1)-[other WHERE GRAPH_ID(other) = 7]->(n2) RETURN COUNT(*)') AS t(n bigint)),
        'edge distinctness compares later occurrences with all earlier paths';
    FOR test_case IN SELECT * FROM (VALUES
        ('MATCH ' || loop_path || repeat(', ' || loop_path, 15) || ', (a)-[e]->(a) RETURN GRAPH_ID(a)', '54000'),
        (max_patterns || '-[:SELF]->(a:`Start`) KEEP ANY RETURN GRAPH_ID(a)', '54000'),
        ('MATCH (a), (a), (a), (a), (a) KEEP ANY RETURN GRAPH_ID(a)', '54000'),
        ('MATCH (a), ALL (a)-[]->(b) KEEP TRAIL RETURN GRAPH_ID(a)', '0A000'),
        ('MATCH p = (a), p = (a) RETURN GRAPH_ID(a)', '42712'),
        ('MATCH p = (a), (a)-[p]->(b) RETURN GRAPH_ID(a)', '42712'),
        ('MATCH p = (p = (a)) RETURN GRAPH_ID(a)', '42712'),
        ('MATCH (p = (p = (a))) RETURN GRAPH_ID(a)', '42712'),
        ('MATCH (p = (a)) (p) RETURN GRAPH_ID(a)', '42712'),
        ('MATCH (p = (a)), p = (b) RETURN GRAPH_ID(a)', '42712'),
        ('MATCH (p = (a)-[]->(b)){2} RETURN GRAPH_ID(a)', '42804'),
        ('MATCH (a), (b)-[a]->(b) RETURN GRAPH_ID(b)', '42000'),
        ('MATCH (a), p = (a) RETURN GRAPH_ID(p)', '42804'),
        ('MATCH ALL SHORTEST (a WHERE GRAPH_ID(b) = 2)-[]->(z), (b) RETURN GRAPH_ID(a)', '42703'),
        ('MATCH ANY (a WHERE GRAPH_ID(b) = 2), (a)((b)) RETURN GRAPH_ID(a)', '42703'),
        ('MATCH ANY 0 (a WHERE PATH_LENGTH(q) = 0), q = (z) RETURN GRAPH_ID(a)', '42703'),
        ('MATCH ANY (a)-[e WHERE EDGE_IDS(leg) = $ids]->(b), (leg = (b)) RETURN GRAPH_ID(a)', '42703'),
        ('MATCH ANY (:`Start`)-[e:STEP]->(b), (b)<-[e:STEP]-(:`Start`) RETURN GRAPH_ID(e)', '42601'),
        ('MATCH ALL SHORTEST (a)-[]->(m)-[]->(b), (m) RETURN GRAPH_ID(m)', '42601'),
        ('MATCH (m), (a)-[]->(m)-[]->(b) KEEP ANY RETURN GRAPH_ID(m)', '42601'),
        ('MATCH ALL SHORTEST (a)-[]->(n)((m))-[]->(b), (m) RETURN GRAPH_ID(m)', '42601')
    ) AS cases(statement, expected)
    LOOP
        state := NULL;
        BEGIN
            PERFORM * FROM gql.query(g, test_case.statement, '{"ids":[]}') AS t(id gql.graphid);
        EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE;
        END;
        ASSERT state IS NOT DISTINCT FROM test_case.expected,
            format('query %s returned %s, expected %s', test_case.statement, state, test_case.expected);
    END LOOP;
    ASSERT (SELECT id = '1' FROM gql.execute(g,
        'MATCH (a:`Start`), (a) REMOVE a.unused RETURN GRAPH_ID(a)', '{}', 1, 1)
        AS t(id gql.graphid));
END;
$$;

DO $$
DECLARE
    g text := 'fixed_paths';
    either_way text;
BEGIN
    FOREACH either_way IN ARRAY ARRAY[
        'MATCH p = (a)-[e:STEP]-(b) WHERE GRAPH_ID(e) = 7',
        'MATCH p = (a)<-[e:STEP]->(b) WHERE GRAPH_ID(e) = 7'
    ] LOOP
        ASSERT (SELECT array_agg(ns::bigint[] ORDER BY ns::bigint[]) = ARRAY[[1,2],[2,1]]::bigint[]
                       AND bool_and((es::bigint[] = ARRAY[7]::bigint[] AND label = 'STEP' AND weight = 10) IS TRUE)
                FROM gql.query(g, either_way || ' RETURN NODE_IDS(p), EDGE_IDS(p), LABEL(e), CAST(e.weight AS INTEGER)',
                               '{}', 2, 1)
                AS t(ns gql.graphid[], es gql.graphid[], label text, weight int));
        ASSERT (SELECT id = '7' FROM gql.query(g, either_way || ' RETURN DISTINCT GRAPH_ID(e)', '{}', 1)
                AS t(id gql.graphid));
        BEGIN
            PERFORM * FROM gql.query(g, either_way || ' RETURN GRAPH_ID(e)', '{}', 1) AS t(id gql.graphid);
            RAISE EXCEPTION 'either-direction MATCH silently discarded a reversed binding';
        EXCEPTION WHEN program_limit_exceeded THEN NULL;
        END;
    END LOOP;

    ASSERT (SELECT ns::bigint[] = ARRAY[1,1]::bigint[] AND es::bigint[] = ARRAY[16]::bigint[]
            FROM gql.query(g, 'MATCH p = ()-[:SELF]-() RETURN NODE_IDS(p), EDGE_IDS(p)', '{}', 1)
            AS t(ns gql.graphid[], es gql.graphid[]));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, 'MATCH (n)-[e:STEP]-(n) RETURN GRAPH_ID(e)')
        AS t(id gql.graphid));
    ASSERT (SELECT ns::bigint[] = ARRAY[2,1,2]::bigint[] AND es::bigint[] = ARRAY[7,7]::bigint[]
            FROM gql.query(g,
                'MATCH p = (:Pivot)-[e:STEP]-(a:`Start`)-[e:STEP]->(:Pivot)
                 WHERE GRAPH_ID(e) = 7 RETURN NODE_IDS(p), EDGE_IDS(p)', '{}', 1)
            AS t(ns gql.graphid[], es gql.graphid[]));
    ASSERT (SELECT ns::bigint[] = ARRAY[1,2,1]::bigint[] AND es::bigint[] = ARRAY[7,7]::bigint[]
            FROM gql.query(g,
                'MATCH p = (:`Start`)-[e:STEP]->(:Pivot)-[e:STEP]-(:`Start`)
                 WHERE GRAPH_ID(e) = 7 RETURN NODE_IDS(p), EDGE_IDS(p)', '{}', 1)
            AS t(ns gql.graphid[], es gql.graphid[]));
    ASSERT (SELECT array_agg(step::bigint ORDER BY step) = ARRAY[7,8]::bigint[]
                   AND bool_and(forward::bigint[] = ARRAY[1,2]::bigint[]
                                AND backward::bigint[] = ARRAY[2,1]::bigint[])
            FROM gql.query(g,
                'MATCH p = (a:`Start`)-[e:STEP]-(b:Pivot), q = (b)-[e:STEP]-(a)
                 WHERE GRAPH_ID(b) = 2 RETURN GRAPH_ID(e), NODE_IDS(p), NODE_IDS(q)', '{}', 2)
            AS t(step gql.graphid, forward gql.graphid[], backward gql.graphid[]));

    ASSERT (SELECT array_agg(id::bigint) = ARRAY[7]::bigint[] FROM gql.execute(g,
        either_way || ' REMOVE e.unused RETURN GRAPH_ID(e)', '{}', 1, 1) AS t(id gql.graphid));
    BEGIN
        PERFORM * FROM gql.execute(g,
            'MATCH (a), (b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2
             INSERT (a)-[e:STEP]-(b) RETURN GRAPH_ID(e)') AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted an edge INSERT without a direction';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
END;
$$;

DO $$
DECLARE
    g text := 'fixed_paths';
    cycle text := ' (a:`Start`)-[:STEP]-(b)-[:STEP]-(a)
                    WHERE GRAPH_ID(b) = 2 RETURN EDGE_IDS(p)';
    joined text := 'MATCH p = TRAIL (:`Start`)-[e:STEP]->(b), q = ';
    prior_id bigint := currval('fixed_paths.id_seq');
BEGIN
    ASSERT (SELECT count(*) = 4 FROM gql.query(g,
        'MATCH WALK p =' || cycle) AS t(es gql.graphid[]));
    ASSERT (SELECT array_agg(es::bigint[] ORDER BY es::bigint[]) = ARRAY[[7,8],[8,7]]::bigint[]
            FROM gql.query(g, 'MATCH p = TRAIL' || cycle, '{}', 2, 1) AS t(es gql.graphid[])),
        'TRAIL rejects reversal of the same edge but permits a cycle using different edges';
    ASSERT (SELECT count(*) = 4 FROM gql.query(g,
        'MATCH SIMPLE p =' || cycle) AS t(es gql.graphid[]));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH p = ACYCLIC' || cycle) AS t(es gql.graphid[]));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH SIMPLE (a:`Start`)-[:STEP]->(b)<-[:STEP]-(c)-[:SELF]->(d)
         WHERE GRAPH_ID(b) = 2 AND GRAPH_ID(d) = 1 RETURN GRAPH_ID(c)') AS t(id gql.graphid)),
        'SIMPLE must reject an early return to the start, even with different variable names';

    ASSERT (SELECT array_agg(hops) = ARRAY[0] FROM gql.query(g,
        'MATCH p = ACYCLIC (a:`Start`) RETURN PATH_LENGTH(p)') AS t(hops int));
    ASSERT (SELECT array_agg(hops) = ARRAY[1] FROM gql.query(g,
        'MATCH p = SIMPLE ()-[:SELF]-() RETURN PATH_LENGTH(p)') AS t(hops int));

    ASSERT (SELECT array_agg(es::text) = ARRAY['{7,7}'] FROM gql.query(g,
        joined || '(b)<-[e]-(a)-[e]-(b) WHERE GRAPH_ID(e) = 7 RETURN EDGE_IDS(q)') AS t(es gql.graphid[])),
        'the first path mode does not affect a subsequent unprefixed path';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        joined || 'TRAIL (b)<-[e]-(a)-[e]-(b) WHERE GRAPH_ID(e) = 7 RETURN EDGE_IDS(q)') AS t(es gql.graphid[]));
    ASSERT (SELECT array_agg(id::bigint) = ARRAY[7]::bigint[] FROM gql.query(g,
        joined || 'ACYCLIC (b)<-[e]-(a) WHERE GRAPH_ID(e) = 7 RETURN GRAPH_ID(e)') AS t(id gql.graphid)),
        'path modes do not impose uniqueness across distinct paths';

    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
        'MATCH ACYCLIC ()-[e:SELF]->() SET e.rejected = true RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT (SELECT array_agg(id::bigint) = ARRAY[1]::bigint[] FROM gql.execute(g,
        'MATCH TRAIL (a:`Start`)-[:STEP]->(b)<-[:STEP]-(a)
         WHERE GRAPH_ID(b) = 2 SET a.qualifies = true RETURN GRAPH_ID(a)', '{}', 1, 1) AS t(id gql.graphid)),
        'multiple qualifying trails must still affect a target only once';
    ASSERT (SELECT id = '8' FROM gql.execute(g,
        'MATCH (a:`Start` WHERE e.weight = 20)-[e:STEP WHERE b.`floor` = 2]->(b)
         SET e.matched = TRUE RETURN GRAPH_ID(e)', '{}', 1, 1) AS t(id gql.graphid));

    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
        'MATCH TRAIL (a:`Start`)-[e:STEP]->(b)<-[e]-(a)
         WHERE GRAPH_ID(e) = 7 INSERT (a)-[:MODE_INSERT]->(b) RETURN GRAPH_ID(b)') AS t(id gql.graphid));
    ASSERT currval('fixed_paths.id_seq') = prior_id;
    ASSERT (SELECT array_agg(label) = ARRAY['MODE_INSERT'] FROM gql.execute(g,
        'MATCH TRAIL (a:`Start`)-[e:STEP]->(b)<-[:STEP]-(a)
         WHERE GRAPH_ID(e) = 7 INSERT (a)-[fresh:MODE_INSERT]->(b) RETURN LABEL(fresh)') AS t(label text));
END;
$$;

DO $$
DECLARE
    g text := 'fixed_paths';
    joined text := ' p = TRAIL (a:`Start`)-[e:STEP]->(b), q = WALK (b)-[f:STEP]-(a)
                    WHERE GRAPH_ID(b) = 2 AND GRAPH_ID(e) = 7';
    disconnected text := ' (a:`Start`)-[e:STEP]->(b:Pivot), (c:Pivot)<-[f:STEP]-(d:`Start`)
                           WHERE GRAPH_ID(e) = 7 AND GRAPH_ID(c) = 2';
    shared text := ' (:`Start`)-[e:STEP]->(b), (b)-[e]-(a) WHERE GRAPH_ID(e) = 7';
    selected text := ' ANY SHORTEST (a:`Start`)-[e:STEP]->(b:Pivot) WHERE GRAPH_ID(b) = 2';
    prior_id bigint := currval('fixed_paths.id_seq');
    mode text;
BEGIN
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[7,8]::bigint[]
            FROM gql.query(g, 'MATCH REPEATABLE ELEMENTS' || joined || ' RETURN GRAPH_ID(f)')
            AS t(id gql.graphid));
    ASSERT (SELECT array_agg(id::bigint) = ARRAY[8]::bigint[]
            FROM gql.query(g, 'MATCH DIFFERENT EDGES' || joined || ' RETURN GRAPH_ID(f)', '{}', 1)
            AS t(id gql.graphid)), 'edge identity must be distinct across paths and orientations';
    ASSERT (SELECT count(*) = 1 FROM gql.query(g,
            'MATCH REPEATABLE ELEMENTS' || shared || ' RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
            'MATCH DIFFERENT EDGES' || shared || ' RETURN GRAPH_ID(e)') AS t(id gql.graphid)),
        'reusing a named edge occurrence is also forbidden';
    FOREACH mode IN ARRAY ARRAY[
        'MATCH DIFFERENT EDGES ANY SHORTEST (:`Start`)-[:STEP]->(b), (b)',
        'MATCH DIFFERENT EDGES (a), (b) KEEP ANY',
        'MATCH DIFFERENT EDGES ANY WALK (:`Start`)-[:STEP]->+(b), (b)'
    ] LOOP
        BEGIN
            PERFORM FROM gql.query(g, mode || ' RETURN COUNT(*)') AS t(n bigint);
            RAISE EXCEPTION 'a selective path was combined with another DIFFERENT EDGES path';
        EXCEPTION WHEN syntax_error THEN
            ASSERT strpos(SQLERRM, 'requires a single path pattern') > 0;
        END;
    END LOOP;
    ASSERT (SELECT cardinality(es) = 2 AND es[1] <> es[2] FROM gql.query(g,
        'MATCH DIFFERENT EDGES p = ANY (:`Start`)-[:STEP]-(b:Pivot WHERE b.`floor` = 2)-[:STEP]-(:`Start`)
         RETURN EDGE_IDS(p)', '{}', 1) AS t(es gql.graphid[])),
        'edge reuse within a path is disallowed before it spends its quota';
    ASSERT (SELECT array_agg(hops) = ARRAY[0] FROM gql.query(g,
            'MATCH DIFFERENT = (a:`Start`) RETURN PATH_LENGTH(DIFFERENT)') AS t(hops int)),
        'a match mode keyword may still name a path';

    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
            'MATCH DIFFERENT EDGES' || shared || ' SET a.rejected = true RETURN GRAPH_ID(a)') AS t(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
            'MATCH DIFFERENT EDGES' || shared || ' INSERT (a)-[:MODE_INSERT]->(b) RETURN GRAPH_ID(b)')
            AS t(id gql.graphid));

    ASSERT currval('fixed_paths.id_seq') = prior_id;
    ASSERT ARRAY(SELECT id::bigint FROM gql.execute(g,
        'MATCH DIFFERENT EDGES' || selected || ' SET a.ranked_mode = true RETURN GRAPH_ID(a)',
        '{}', 1, 1) AS t(id gql.graphid)) = ARRAY[1]::bigint[],
        'a ranked distinct-edge witness qualifies a target exactly once';
    ASSERT (SELECT array_agg(label) = ARRAY['MODE_INSERT'] FROM gql.execute(g,
            'MATCH DIFFERENT EDGES' || selected || ' INSERT (a)-[fresh:MODE_INSERT]->(b) RETURN LABEL(fresh)')
            AS t(label text));

    FOREACH mode IN ARRAY ARRAY['REPEATABLE ELEMENTS', 'REPEATABLE ELEMENT', 'REPEATABLE ELEMENT BINDINGS'] LOOP
        ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[7,8]::bigint[]
                FROM gql.query(g, 'MATCH ' || mode || disconnected || ' RETURN GRAPH_ID(f)')
                AS t(id gql.graphid));
    END LOOP;
    FOREACH mode IN ARRAY ARRAY['DIFFERENT EDGES', 'DIFFERENT EDGE', 'DIFFERENT EDGE BINDINGS',
                               'DIFFERENT RELATIONSHIPS', 'DIFFERENT RELATIONSHIP',
                               'DIFFERENT RELATIONSHIP BINDINGS'] LOOP
        ASSERT (SELECT array_agg(id::bigint) = ARRAY[8]::bigint[]
                FROM gql.query(g, 'MATCH ' || mode || disconnected || ' RETURN GRAPH_ID(f)', '{}', 1)
                AS t(id gql.graphid)), 'edge uniqueness also applies between disconnected paths';
    END LOOP;
    ASSERT (SELECT array_agg(id::bigint) = ARRAY[1]::bigint[]
            FROM gql.execute(g, 'MATCH REPEATABLE ELEMENTS' || disconnected ||
                ' SET a.disconnected = true RETURN GRAPH_ID(a)', '{}', 1, 1)
            AS t(id gql.graphid)), 'multiple witness bindings must update a target only once';
    ASSERT (SELECT array_agg(ns::bigint[]) = ARRAY[[2,2]]::bigint[]
            FROM gql.execute(g, 'MATCH DIFFERENT EDGES' || disconnected ||
                ' INSERT p = (b)-[:DISCONNECTED]->(c) RETURN NODE_IDS(p)', '{}', 1, 1)
            AS t(ns gql.graphid[])), 'staged INSERT can reuse nodes from separate paths';
END;
$$;

DO $$
DECLARE
    g text := 'fixed_paths';
    screened text := ' (a:`Start`)-[:SELF]->(b:`Start`)
        (wAlK PaThS (peer:`Start`)
            (tRaIl PaTh (head:`Start`)-[e:STEP]-(m:Pivot)-[f:STEP]-(tail:`Start`) WHERE m.`floor` = 2))
        -[:SELF]->(last:`Start`)';
    cycle text := '(a:`Start`)-[:STEP]->(b:Pivot WHERE b.`floor` = 2)<-[:STEP]-(c:`Start`)';
    same_edge text := '(a:`Start`)-[e:STEP]->(b:Pivot)<-[e]-(a) WHERE GRAPH_ID(e) = 7';
    prior_id bigint := currval('fixed_paths.id_seq');
BEGIN
    ASSERT (SELECT ns::text = '{1,1,2,1,1}' AND es::text = '{16,7,8,16}' AND b = peer AND peer = head
            FROM gql.query(g, 'MATCH p = ANY' || screened ||
                ' RETURN NODE_IDS(p), EDGE_IDS(p), GRAPH_ID(b), GRAPH_ID(peer), GRAPH_ID(head)', '{}', 1, 1)
            AS t(ns gql.graphid[], es gql.graphid[], b gql.graphid, peer gql.graphid, head gql.graphid)),
        'nested TRAIL filters before ranking, uses edge identity, and ignores repeated outer edges';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH p =' || screened || ' KEEP TRAIL RETURN EDGE_IDS(p)') AS t(es gql.graphid[])),
        'KEEP still applies its mode to the whole path';
    ASSERT (SELECT es::text = '{7,7}' FROM gql.query(g,
        'MATCH p = (WALK ' || same_edge || ') RETURN EDGE_IDS(p)') AS t(es gql.graphid[]));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH p = TRAIL (WALK ' || same_edge || ') RETURN EDGE_IDS(p)') AS t(es gql.graphid[])),
        'local WALK does not disable a global restriction';

    ASSERT (SELECT count(*) = 4 AND bool_and(hops = 4) FROM gql.query(g,
        'MATCH p = (:`Start`)-[:SELF]->(:`Start`) (SIMPLE ' || cycle ||
        ')-[:SELF]->(d:`Start`) RETURN PATH_LENGTH(p)') AS t(hops int)),
        'SIMPLE can close at the end of its own range and the outer path can continue';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH p = WALK (ACYCLIC (SIMPLE ' || cycle || ')) RETURN PATH_LENGTH(p)') AS t(hops int)),
        'enclosing ACYCLIC rejects the cycle allowed by nested SIMPLE and global WALK';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH p = (SIMPLE ' || cycle || '-[:SELF]->(d:`Start`)) RETURN PATH_LENGTH(p)') AS t(hops int)),
        'local SIMPLE rejects a return before the end of its range';
    ASSERT (SELECT count(*) = 4 FROM gql.query(g,
        'MATCH p = (a:`Start`)-[:STEP]->(ACYCLIC (b:Pivot WHERE b.`floor` = 2)<-[:STEP]-(c:`Start`))
         RETURN PATH_LENGTH(p)') AS t(hops int)),
        'a node can repeat outside the ACYCLIC range after joining its first node to an outer edge';
    ASSERT (SELECT array_agg(id::bigint) = ARRAY[1]::bigint[] FROM gql.query(g,
        'MATCH (ACYCLIC (walk:`Start`)) RETURN GRAPH_ID(walk)') AS t(id gql.graphid)),
        'a node name that matches a mode keyword is still usable';

    ASSERT ARRAY(SELECT id::bigint FROM gql.execute(g, 'MATCH ANY' || screened ||
        ' SET f.local_mode_checked = TRUE RETURN GRAPH_ID(f)', '{}', 1, 1) AS t(id gql.graphid)) = ARRAY[8]::bigint[],
        'fixed write qualification filters local modes before ranking';
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
        'MATCH (ACYCLIC ' || cycle || ') SET a.rejected = TRUE RETURN GRAPH_ID(a)') AS t(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
        'MATCH (TRAIL ' || same_edge || ') INSERT (a)-[:LOCAL_MODE_INSERT]->(b) RETURN GRAPH_ID(b)')
        AS t(id gql.graphid));
    ASSERT currval('fixed_paths.id_seq') = prior_id;
    ASSERT (SELECT array_agg(label) = ARRAY['LOCAL_MODE_INSERT'] FROM gql.execute(g,
        'MATCH ANY (TRAIL ' || cycle || ') INSERT (a)-[fresh:LOCAL_MODE_INSERT]->(b) RETURN LABEL(fresh)')
        AS t(label text));
END;
$$;

DO $$
DECLARE
    g text := 'fixed_paths';
    cycle text := 'MATCH (:`Start`)-[:STEP]->(p:Pivot)<-[:BACK]-(a:`End`),
                         (a)-[:`CLOSE`]-(b:`End`), (p)<-[:BACK]-(b)';
    optimized bool;
BEGIN
    PERFORM gql.create_edge(g, '3', '6', 'CLOSE');
    PERFORM gql.create_edge(g, '3', '6', 'CLOSE');
    PERFORM gql.create_edge(g, '6', '3', 'CLOSE');
    PERFORM gql.create_edge(g, '3', '3', 'CLOSE');
    PERFORM gql.create_edge(g, '3', '3', 'CLOSE', '{"private":true}');
    PERFORM gql.create_edge(g, '6', '6', 'OTHER');

    FOREACH optimized IN ARRAY ARRAY[false, true] LOOP
        PERFORM set_config('pg_gql.enable_fixed_cycle_count', optimized::text, true);
        ASSERT (SELECT hits = 20 FROM gql.query(g, cycle || ' RETURN COUNT(*)', '{}', 1, 1)
                AS q(hits bigint)),
            'cycle counts must retain both endpoint orders, parallel edges and one copy of loops';
        ASSERT (SELECT hits = 0 FROM gql.query(g, replace(cycle, ':`CLOSE`', ':Absent') || ' RETURN COUNT(*)')
                AS q(hits bigint)), 'empty closure must still return one zero count';
    END LOOP;
    ASSERT (SELECT hits = 12 FROM gql.query(g,
            replace(cycle, 'MATCH ', 'MATCH DIFFERENT EDGES ') || ' RETURN COUNT(*)')
            AS q(hits bigint)), 'different-edges counts must still enforce witness identity';
    ASSERT (SELECT hits = 1 FROM gql.query(g, cycle || ' LIMIT 1 RETURN COUNT(*)')
            AS q(hits bigint)), 'the input page must still limit the counted matches';
END;
$$;

DO $$
DECLARE
    g text := 'fixed_paths';
    chain text := 'MATCH (:Leaf)-[:MEMBER_OF]->(m:Member)-[:LINKED]->(:Relay)-[:ASSIGNED]->(b:Bucket)';
    backwards text := 'MATCH (b:Bucket)<-[:ASSIGNED]-(:Relay)<-[:LINKED]-(m:Member)<-[:MEMBER_OF]-(:Leaf)';
    pair text := 'MATCH (b:Bucket)-[:CONTAINS]->(m:Member)<-[:MEMBER_OF]-(:Leaf)';
    reverse_pair text := 'MATCH (:Leaf)-[:MEMBER_OF]->(m:Member)<-[:CONTAINS]-(b:Bucket)';
    counts text := ' RETURN CAST(b.rank AS BIGINT) AS bucket, COUNT(*) AS path_count, COUNT(DISTINCT m) AS members
                     GROUP BY bucket ORDER BY bucket';
    expected bigint[] := ARRAY[[5,14,2],[NULL,7,2]];
    optimized bool;
    leaves record;
    people record;
    relays record;
    buckets record;
BEGIN
    SELECT * INTO STRICT leaves FROM gql.execute(g,
        'INSERT (l:Leaf), (hidden:Leaf&Blocked), (other:Other)
         RETURN GRAPH_ID(l), GRAPH_ID(hidden), GRAPH_ID(other)')
        AS q(l gql.graphid, hidden gql.graphid, other gql.graphid);
    SELECT * INTO STRICT people FROM gql.execute(g,
        'INSERT (m1:Member), (m2:Member), (unmatched:Member)
         RETURN GRAPH_ID(m1), GRAPH_ID(m2), GRAPH_ID(unmatched)')
        AS q(m1 gql.graphid, m2 gql.graphid, unmatched gql.graphid);
    SELECT * INTO STRICT relays FROM gql.execute(g,
        'INSERT (r:Relay), (dead:Relay) RETURN GRAPH_ID(r), GRAPH_ID(dead)')
        AS q(r gql.graphid, dead gql.graphid);
    SELECT * INTO STRICT buckets FROM gql.execute(g,
        'INSERT (b1:Bucket {rank:5}), (b2:Bucket {rank:5}), (b3:Bucket), (bad:Bucket {rank:''bad''})
         RETURN GRAPH_ID(b1), GRAPH_ID(b2), GRAPH_ID(b3), GRAPH_ID(bad)')
        AS q(b1 gql.graphid, b2 gql.graphid, b3 gql.graphid, bad gql.graphid);

    PERFORM gql.create_edge(g, leaves.l, people.m1, 'MEMBER_OF');
    PERFORM gql.create_edge(g, leaves.l, people.m1, 'MEMBER_OF', '{"private":true}');
    PERFORM gql.create_edge(g, leaves.hidden, people.m1, 'MEMBER_OF');
    PERFORM gql.create_edge(g, leaves.other, people.m1, 'MEMBER_OF');
    PERFORM gql.create_edge(g, leaves.l, people.m2, 'MEMBER_OF');
    PERFORM gql.create_edge(g, leaves.l, people.m2, 'OTHER');
    PERFORM gql.create_edge(g, people.m1, relays.r, 'LINKED');
    PERFORM gql.create_edge(g, people.m1, relays.r, 'LINKED');
    PERFORM gql.create_edge(g, people.m2, relays.r, 'LINKED');
    PERFORM gql.create_edge(g, relays.r, buckets.b1, 'ASSIGNED');
    PERFORM gql.create_edge(g, relays.r, buckets.b2, 'ASSIGNED');
    PERFORM gql.create_edge(g, relays.r, buckets.b3, 'ASSIGNED');
    PERFORM gql.create_edge(g, people.unmatched, relays.dead, 'LINKED');
    PERFORM gql.create_edge(g, relays.dead, buckets.bad, 'ASSIGNED');
    PERFORM gql.create_edge(g, buckets.b1, people.m1, 'CONTAINS');
    PERFORM gql.create_edge(g, buckets.b1, people.m1, 'CONTAINS', '{"private":true}');
    PERFORM gql.create_edge(g, buckets.b2, people.m1, 'CONTAINS');
    PERFORM gql.create_edge(g, buckets.b2, people.m2, 'CONTAINS');
    PERFORM gql.create_edge(g, buckets.b3, people.m2, 'CONTAINS');
    PERFORM gql.create_edge(g, buckets.bad, people.unmatched, 'CONTAINS');
    PERFORM gql.create_edge(g, buckets.bad, leaves.other, 'CONTAINS');
    PERFORM gql.create_edge(g, leaves.l, leaves.other, 'MEMBER_OF');

    FOREACH optimized IN ARRAY ARRAY[false, true] LOOP
        PERFORM set_config('pg_gql.enable_fixed_leaf_count', optimized::text, true);
        ASSERT ARRAY(SELECT ARRAY[bucket, paths, members] FROM gql.query(g, chain || counts, '{}', 2, 1)
                     AS q(bucket bigint, paths bigint, members bigint)) = expected,
            'preserve multiplicities, equal and null group keys, and distinct member identities';
        ASSERT ARRAY(SELECT ARRAY[bucket, paths, members] FROM gql.query(g, backwards || counts)
                     AS q(bucket bigint, paths bigint, members bigint)) = expected,
            'a leaf at the other end of the pattern has the same counts';
        ASSERT NOT EXISTS (SELECT FROM gql.query(g, replace(chain, ':MEMBER_OF', ':ABSENT') || counts)
                           AS q(bucket bigint, paths bigint, members bigint)),
            'no complete match gives no group';
        ASSERT ARRAY(SELECT ARRAY[bucket, paths, members] FROM gql.query(g, pair || counts)
                     AS q(bucket bigint, paths bigint, members bigint)) = ARRAY[[5,10,2],[NULL,1,1]]::bigint[],
            'weighted pairs preserve duplicates on both edges and distinct members across equal keys';
        ASSERT ARRAY(SELECT ARRAY[bucket, paths, members] FROM gql.query(g, reverse_pair || counts || ' LIMIT 1')
                     AS q(bucket bigint, paths bigint, members bigint)) = ARRAY[[5,10,2]]::bigint[],
            'weighted pairs preserve orientation and terminal paging';
    END LOOP;
    ASSERT (SELECT paths = 1 AND members = 1 FROM gql.query(g, chain || ' LIMIT 1' || counts)
            AS q(bucket bigint, paths bigint, members bigint)),
        'an input page must count only the selected witness';
    ASSERT ARRAY(SELECT ARRAY[bucket, paths, members] FROM gql.query(g, chain || counts || ' LIMIT 1', '{}', 1)
                 AS q(bucket bigint, paths bigint, members bigint)) = ARRAY[[5,14,2]]::bigint[],
        'a terminal page still applies after counting';
    BEGIN
        PERFORM FROM gql.query(g, chain || counts, '{}', 1) AS q(bucket bigint, paths bigint, members bigint);
        RAISE EXCEPTION 'grouped leaf count bypassed max_rows';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    BEGIN
        PERFORM gql.create_edge(g, leaves.l, people.unmatched, 'MEMBER_OF');
        PERFORM FROM gql.query(g, chain || counts) AS q(bucket bigint, paths bigint, members bigint);
        RAISE EXCEPTION 'grouped leaf count hid a matched malformed property';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        PERFORM gql.create_edge(g, leaves.l, people.unmatched, 'MEMBER_OF');
        PERFORM FROM gql.query(g, pair || counts) AS q(bucket bigint, paths bigint, members bigint);
        RAISE EXCEPTION 'weighted pairs hid a matched malformed property';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
END;
$$;

UPDATE fixed_paths.nodes SET properties = '{"floor":"hidden"}' WHERE id = '4';
UPDATE fixed_paths.nodes SET properties = '{"floor":"incomplete"}' WHERE id = '5';
UPDATE fixed_paths.edges SET properties = '{"weight":"hidden intermediate"}' WHERE id = '11';
UPDATE fixed_paths.edges SET properties = '{"weight":"private continuation"}' WHERE id = '13';
ALTER TABLE fixed_paths.nodes ENABLE ROW LEVEL SECURITY;
ALTER TABLE fixed_paths.edges ENABLE ROW LEVEL SECURITY;
CREATE POLICY visible_nodes ON fixed_paths.nodes USING (NOT labels @> ARRAY['Blocked']);
CREATE POLICY visible_edges ON fixed_paths.edges USING (NOT properties ? 'private');
GRANT USAGE ON SCHEMA gql, fixed_paths TO gql_fixed_reader;
GRANT SELECT ON fixed_paths._graph, fixed_paths.nodes, fixed_paths.edges TO gql_fixed_reader;
SET ROLE gql_fixed_reader;
DO $$
DECLARE
    hits integer[];
BEGIN
    PERFORM set_config('pg_gql.enable_fixed_cycle_count', 'on', true);
    ASSERT (SELECT n = 2 FROM gql.query('fixed_paths',
        'MATCH (:`Start`)-[:STEP]->(p:Pivot)<-[:BACK]-(a:`End`),
               (a)-[:`CLOSE`]-(b:`End`), (p)<-[:BACK]-(b) RETURN COUNT(*)')
        AS q(n bigint)), 'fixed cycle counts honor both node and edge RLS';

    PERFORM set_config('pg_gql.enable_fixed_leaf_count', 'on', true);
    ASSERT ARRAY(SELECT ARRAY[bucket, paths, members] FROM gql.query('fixed_paths',
        'MATCH (:Leaf)-[:MEMBER_OF]->(m:Member)-[:LINKED]->(:Relay)-[:ASSIGNED]->(b:Bucket)
         RETURN CAST(b.rank AS BIGINT) AS bucket, COUNT(*) AS path_count, COUNT(DISTINCT m) AS members
         GROUP BY bucket ORDER BY bucket') AS q(bucket bigint, paths bigint, members bigint))
        = ARRAY[[5,6,2],[NULL,3,2]]::bigint[], 'leaf counts honor both node and edge RLS';

    ASSERT ARRAY(SELECT ARRAY[bucket, paths, members] FROM gql.query('fixed_paths',
        'MATCH (b:Bucket)-[:CONTAINS]->(m:Member)<-[:MEMBER_OF]-(:Leaf)
         RETURN CAST(b.rank AS BIGINT) AS bucket, COUNT(*) AS path_count, COUNT(DISTINCT m) AS members
         GROUP BY bucket ORDER BY bucket') AS q(bucket bigint, paths bigint, members bigint))
        = ARRAY[[5,3,2],[NULL,1,1]]::bigint[], 'weighted pairs honor both node and edge RLS';

    SELECT array_agg(weight ORDER BY weight) INTO hits FROM gql.query('fixed_paths',
        'MATCH (:`Start`)-[e:STEP]->(b:Pivot)<-[f:BACK]-(:`End`)
         RETURN DISTINCT CAST(e.weight AS INTEGER), CAST(b.`floor` AS INTEGER), CAST(f.score AS INTEGER)',
        '{}', 2, 1) AS t(weight integer, floor integer, score integer)
    WHERE floor = 2 AND score = 40;
    ASSERT hits = ARRAY[10,20],
        'only complete RLS-visible paths may reach projections, even with DISTINCT';

    SELECT array_agg(weight ORDER BY weight) INTO hits FROM gql.query('fixed_paths',
        'MATCH DIFFERENT EDGES ACYCLIC (:`Start`)-[e:STEP]->(b:Pivot), SIMPLE (b:Active)<-[f:BACK]-(:`End`)
         RETURN DISTINCT CAST(e.weight AS INTEGER), CAST(b.`floor` AS INTEGER), CAST(f.score AS INTEGER)',
        '{}', 2, 1) AS t(weight integer, floor integer, score integer)
    WHERE floor = 2 AND score = 40;
    ASSERT hits = ARRAY[10,20],
        'all branches, including anonymous endpoints, must be RLS-visible before projection';

    ASSERT (SELECT es::text = '{7,9}' AND weight = 10 AND score = 40 FROM gql.query('fixed_paths',
        'MATCH p = ANY (ACYCLIC (:`Start`)-[e:STEP]->(:Pivot)) (TRAIL (:Active)<-[f:BACK]-(:`End`))
         RETURN EDGE_IDS(p), CAST(e.weight AS INTEGER), CAST(f.score AS INTEGER)',
        '{}', 1, 1) AS t(es gql.graphid[], weight integer, score integer)),
        'local-mode candidates must honor node and edge RLS before ranking and projection';

    ASSERT (SELECT array_agg(first_edge::bigint ORDER BY first_edge) = ARRAY[7,8,13]::bigint[]
                   AND bool_and(second_edge = '9')
            FROM gql.query('fixed_paths',
                'MATCH (:`Start`)-[e:STEP]->(:Pivot), (:Pivot)<-[f:BACK]-(:`End`)
                 RETURN GRAPH_ID(e), GRAPH_ID(f)', '{}', 3)
            AS t(first_edge gql.graphid, second_edge gql.graphid)),
        'each disconnected path must independently honor node and edge RLS';
    BEGIN
        PERFORM FROM gql.query('fixed_paths',
            'MATCH (:`Start`)-[e:STEP]->(:Pivot), (:Pivot)<-[f:BACK]-(:`End`)
             RETURN GRAPH_ID(e), GRAPH_ID(f)', '{}', 2)
            AS t(first_edge gql.graphid, second_edge gql.graphid);
        RAISE EXCEPTION 'a disconnected product bypassed max_rows';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;

    ASSERT (SELECT count(*) = 1 AND bool_and(weight IN (10,20) AND score = 40)
            FROM gql.query('fixed_paths',
                'MATCH REPEATABLE ELEMENTS ANY (:`Start`)-[e:STEP]->(b:Pivot), ANY (b)<-[f:BACK]-(:`End`)
                 RETURN CAST(e.weight AS INTEGER), CAST(f.score AS INTEGER)', '{}', 1, 1)
            AS t(weight integer, score integer)),
        'only complete RLS-visible joined paths may reach strict casts';
    ASSERT (SELECT count(*) = 1 AND bool_and(prefix = '9' AND selected = '7')
            FROM gql.query('fixed_paths',
                'MATCH ANY (b:Pivot)<-[e:BACK]-(:`End`),
                       (:`Start`)-[f:STEP WHERE f.weight = $weight AND f.weight <> e.score]->(b)
                 RETURN GRAPH_ID(e), GRAPH_ID(f)', '{"weight":10}', 1)
            AS t(prefix gql.graphid, selected gql.graphid)),
        'only RLS-visible preceding bindings may qualify a later path';
    ASSERT (SELECT count(*) = 1 AND bool_and(witness = '9' AND selected = '7')
            FROM gql.query('fixed_paths',
                'MATCH (:`Start`)-[f:STEP WHERE f.weight = $weight AND f.weight <> e.score]->(b:Pivot),
                       ANY (b)<-[e:BACK]-(:`End`)
                 RETURN GRAPH_ID(e), GRAPH_ID(f)', '{"weight":10}', 1)
            AS t(witness gql.graphid, selected gql.graphid)),
        'only RLS-visible later bindings may qualify an earlier path';

    ASSERT (SELECT array_agg(ns::bigint[] ORDER BY ns::bigint[]) = ARRAY[[2,3],[3,2]]::bigint[]
                   AND bool_and(score IS NOT DISTINCT FROM 40)
            FROM gql.query('fixed_paths',
                'MATCH p = (a)-[f:BACK]-() WHERE GRAPH_ID(a) = 2 OR f.score IS NOT NULL
                 RETURN DISTINCT NODE_IDS(p), CAST(f.score AS INTEGER)',
                '{}', 2, 1) AS t(ns gql.graphid[], score int)),
        'both orientations must join only RLS-visible endpoints and edges before projection';
END;
$$;
RESET ROLE;
SELECT gql.drop_graph('fixed_paths') \gset

SELECT gql.create_graph('fixed_aggregate_auto') \gset
CREATE TEMP TABLE count_keys AS
SELECT gql.create_node('fixed_aggregate_auto', '{}') AS a,
       gql.create_node('fixed_aggregate_auto', '{}') AS m,
       gql.create_node('fixed_aggregate_auto', jsonb_build_object('bucket', k % 2)) AS b
FROM generate_series(1, 1536) AS k;

SELECT count(gql.create_edge('fixed_aggregate_auto', src, dst, label)) AS created
FROM count_keys
CROSS JOIN LATERAL (VALUES (a, m, 'FIRST', 5), (m, b, 'SECOND', 4), (m, a, 'SECOND', 1),
                           (a, b, 'CLOSE', 2), (b, a, 'CLOSE', 1), (a, a, 'CLOSE', 1),
                           (m, m, 'BRIDGE', 3))
    AS edge(src, dst, label, copies)
CROSS JOIN LATERAL generate_series(1, copies) AS occurrence \gset

SELECT gql.create_edge('fixed_aggregate_auto', a, m, 'RARE') FROM count_keys LIMIT 1 \gset
UPDATE fixed_aggregate_auto.nodes SET labels = ARRAY['Worker']
WHERE id IN (SELECT m FROM count_keys);
UPDATE fixed_aggregate_auto.nodes SET labels = ARRAY['Closing', 'Terminal']
WHERE id IN (SELECT b FROM count_keys);
UPDATE fixed_aggregate_auto.nodes SET labels = ARRAY['Terminal']
WHERE id IN (SELECT a FROM count_keys);
UPDATE fixed_aggregate_auto.nodes SET labels = ARRAY['RareEndpoint', 'Terminal']
WHERE id = (SELECT a FROM count_keys ORDER BY a LIMIT 1);
ANALYZE fixed_aggregate_auto.nodes;
ANALYZE fixed_aggregate_auto.edges;

SET client_min_messages = debug1;
DO $$
DECLARE
    cycle text := 'MATCH (a)-[:FIRST]->(m)-[:`SECOND`]->(b)-[:`CLOSE`]-(a) RETURN COUNT(*)';
    shared_cycle text := 'MATCH (a:Worker)-[:`SECOND`]->(x:Terminal),
                               (y:Terminal)<-[:`SECOND`]-(b:Worker)-[:BRIDGE]-(a),
                               (x)-[:`CLOSE`]->(y) RETURN COUNT(*)';
    leaf text := 'MATCH (a)-[:FIRST]->(m)-[:`SECOND`]->(b)
                  RETURN CAST(b.bucket AS BIGINT) AS bucket, COUNT(*) AS path_count, COUNT(DISTINCT m) AS members
                  GROUP BY bucket ORDER BY bucket';
    star text := 'MATCH (:Worker)<-[:FIRST]-(a)-[:`CLOSE`]->(:Closing), (a)<-[:`CLOSE`]-(:Closing) RETURN COUNT(*)';
    chain text := 'MATCH (x:Terminal)<-[:`SECOND`]-(u:Worker)-[:BRIDGE]->(v:Worker)-[:`SECOND`]->(y:Terminal)';
    strategy text;
BEGIN
    FOREACH strategy IN ARRAY ARRAY['default', 'covered', 'off'] LOOP
        IF strategy = 'covered' THEN
            PERFORM set_config('client_min_messages', 'warning', true);
            CREATE INDEX count_edges_by_label ON fixed_aggregate_auto.edges (label, source) INCLUDE (target);
            PERFORM set_config('client_min_messages', 'debug1', true);
        ELSIF strategy = 'off' THEN
            PERFORM set_config('pg_gql.enable_fixed_cycle_count', 'off', true);
            PERFORM set_config('pg_gql.enable_fixed_leaf_count', 'off', true);
        END IF;
        -- A Closing source has one edge to its Terminal peer. A Closing target has two.
        PERFORM set_config('client_min_messages', 'warning', true);
        ASSERT (SELECT hits = 36864 FROM gql.query('fixed_aggregate_auto',
                       replace(shared_cycle, '->(y) RETURN', '->(y:Closing) RETURN'), '{}', 1, 1)
                AS q(hits bigint)),
            'native short labels and directed endpoints preserve parallel-edge multiplicity';
        PERFORM set_config('client_min_messages', 'debug1', true);
        ASSERT (SELECT hits = 99840 FROM gql.query('fixed_aggregate_auto', cycle, '{}', 1, 1) AS q(hits bigint)),
            'automatic cycle counting preserves closing-edge orientations and counts a self-loop once';
        ASSERT (SELECT hits = 59904 FROM gql.query('fixed_aggregate_auto', shared_cycle, '{}', 1, 1) AS q(hits bigint)),
            'shared cycle leaves preserve parallel edges and count self-loop closures once';
        ASSERT (SELECT hits = 18432 FROM gql.query('fixed_aggregate_auto', replace(shared_cycle, '(x)-', '(x:Closing)-'))
                AS q(hits bigint)), 'shared cycle planning must not discard a repeated binding label';
        ASSERT ARRAY(SELECT ARRAY[bucket, paths, members] FROM gql.query('fixed_aggregate_auto', leaf)
                     AS q(bucket bigint, paths bigint, members bigint))
            = ARRAY[[0,15360,768],[1,15360,768],[NULL,7680,1536]]::bigint[],
            'automatic leaf aggregation preserves multiplicity and distinct counts';
        PERFORM set_config('client_min_messages', 'warning', true);
        ASSERT ARRAY(SELECT ARRAY[bucket, paths, members] FROM gql.query('fixed_aggregate_auto',
                     replace(leaf, 'ORDER BY bucket', 'ORDER BY members ASC, bucket DESC NULLS FIRST LIMIT 1'))
                     AS q(bucket bigint, paths bigint, members bigint))
            = ARRAY[[1,15360,768]]::bigint[],
            'a tied count uses the second sort key before paging';
        PERFORM set_config('client_min_messages', 'debug1', true);
        ASSERT (SELECT hits = 13 FROM gql.query('fixed_aggregate_auto', replace(cycle, ':FIRST', ':RARE'))
                AS q(hits bigint)), 'a selective edge label keeps the ordinary cycle plan';
        ASSERT (SELECT hits = 65 FROM gql.query('fixed_aggregate_auto', replace(cycle, '(a)', '(a:RareEndpoint)'))
                AS q(hits bigint)), 'a selective node label keeps the ordinary cycle plan';
        ASSERT ARRAY(SELECT ARRAY[bucket, paths, members]
                     FROM gql.query('fixed_aggregate_auto', replace(leaf, '(b)', '(b:RareEndpoint)'))
                     AS q(bucket bigint, paths bigint, members bigint)) = ARRAY[[NULL,5,1]]::bigint[],
            'a selective group endpoint keeps the ordinary leaf plan';
        ASSERT (SELECT hits = 15360 FROM gql.query('fixed_aggregate_auto', star, '{}', 1, 1) AS q(hits bigint)),
            'star counting preserves parallel matches in each direction and filters each leaf';
        ASSERT (SELECT hits = 0 FROM gql.query('fixed_aggregate_auto', replace(star, ':Closing', ':Worker'))
                AS q(hits bigint)), 'a broad star with no matching degrees returns one zero count';
        ASSERT (SELECT hits = 10 FROM gql.query('fixed_aggregate_auto', replace(star, '(a)-', '(a:RareEndpoint)-'))
                AS q(hits bigint)), 'a selective hub keeps the ordinary plan';
        ASSERT (SELECT hits = 0 FROM gql.query('fixed_aggregate_auto', replace(star, ':Worker', ':RareEndpoint'))
                AS q(hits bigint)), 'a selective leaf keeps the ordinary star plan';
        ASSERT (SELECT hits = 36864 FROM gql.query('fixed_aggregate_auto',
            chain || ' WHERE GRAPH_ID(y) <> GRAPH_ID(x) RETURN COUNT(*)', '{}', 1, 1) AS q(hits bigint)),
            'reused leaf scans preserve parallel edges and compare endpoint identities';
        ASSERT (SELECT hits = 115200 FROM gql.query('fixed_aggregate_auto', chain || ' RETURN COUNT(*)')
                AS q(hits bigint)), 'reused leaf scans preserve equal endpoints without an inequality';
        ASSERT (SELECT hits = 78336 FROM gql.query('fixed_aggregate_auto',
            chain || ' WHERE GRAPH_ID(x) = GRAPH_ID(y) RETURN COUNT(*)') AS q(hits bigint)),
            'a different predicate keeps the ordinary fixed-chain plan';
    END LOOP;
END;
$$;
SET client_min_messages = warning;

DROP INDEX fixed_aggregate_auto.count_edges_by_label;
CREATE TEMP TABLE tail_keys AS
SELECT a, m, b, row_number() OVER (ORDER BY a) AS seq FROM count_keys ORDER BY a LIMIT 896;
UPDATE fixed_aggregate_auto.nodes n
SET labels = ARRAY['SmallBucket', 'Terminal'],
    properties = CASE WHEN k.seq % 2 = 1 THEN '{"bucket":7}'::jsonb ELSE '{}'::jsonb END
FROM tail_keys k WHERE n.id = k.a AND k.seq <= 64;
SELECT count(gql.create_edge('fixed_aggregate_auto', e.src, e.dst, e.label)) AS created
FROM tail_keys k JOIN tail_keys bucket ON bucket.seq = (k.seq - 1) % 64 + 1
CROSS JOIN LATERAL (VALUES (k.m, k.b, 'TO_JUNCTION'), (k.b, bucket.a, 'TO_BUCKET'))
    AS e(src, dst, label)
CROSS JOIN LATERAL generate_series(1, CASE WHEN k.seq = 1 THEN 2 ELSE 1 END) AS occurrence \gset
SELECT gql.create_edge('fixed_aggregate_auto', m, a, 'TO_JUNCTION') AS noise FROM tail_keys WHERE seq = 1 \gset
SELECT gql.create_edge('fixed_aggregate_auto', a, a, 'TO_BUCKET') AS noise FROM tail_keys WHERE seq = 1 \gset
SELECT gql.create_edge('fixed_aggregate_auto', first.b, other.a, 'TO_BUCKET') AS same_bucket
FROM tail_keys first, tail_keys other WHERE first.seq = 1 AND other.seq = 3 \gset
UPDATE fixed_aggregate_auto.nodes SET labels = ARRAY['Active', 'Worker']
WHERE labels = ARRAY['Worker'];
ANALYZE fixed_aggregate_auto.nodes;
ANALYZE fixed_aggregate_auto.edges;

SET client_min_messages = debug1;
DO $$
DECLARE
    forwards text := 'MATCH (:Terminal)-[:FIRST]->(m:Worker)-[:TO_JUNCTION]->(:Closing)-[:TO_BUCKET]->(b:SmallBucket)';
    backwards text := 'MATCH (b:SmallBucket)<-[:TO_BUCKET]-(:Closing)<-[:TO_JUNCTION]-(m:Worker)<-[:FIRST]-(:Terminal)';
    batched text := 'MATCH (:Worker)-[:`SECOND`]->(m:Closing)-[:TO_BUCKET]->(b:SmallBucket)';
    reverse_batched text := 'MATCH (b:SmallBucket)<-[:TO_BUCKET]-(m:Closing)<-[:`SECOND`]-(:Worker)';
    folded text := 'MATCH (:Terminal)-[:FIRST]->(:Worker)-[:TO_JUNCTION]->(:Closing)
                      -[:TO_BUCKET]->(:SmallBucket)<-[:TO_BUCKET]-(:Closing)';
    reverse_folded text := 'MATCH (:Closing)-[:TO_BUCKET]->(:SmallBucket)<-[:TO_BUCKET]-(:Closing)
                              <-[:TO_JUNCTION]-(:Worker)<-[:FIRST]-(:Terminal)';
    projection text := ' RETURN CAST(b.bucket AS BIGINT) AS bucket, COUNT(*) AS path_count,
                                 COUNT(DISTINCT m) AS members GROUP BY bucket ORDER BY bucket';
    stmt text;
BEGIN
    FOREACH stmt IN ARRAY ARRAY[forwards, backwards, replace(forwards, ':SmallBucket', ':Terminal')] LOOP
        ASSERT ARRAY(SELECT ARRAY[bucket, paths, members]
                     FROM gql.query('fixed_aggregate_auto', stmt || projection) AS q(bucket bigint, paths bigint, members bigint))
            = ARRAY[[7,2265,448],[NULL,2240,448]]::bigint[],
            'tail staging preserves parallel matches, distinct anchors and null buckets in both directions';
    END LOOP;
    FOREACH stmt IN ARRAY ARRAY[batched, reverse_batched] LOOP
        ASSERT ARRAY(SELECT ARRAY[bucket, paths, members]
                     FROM gql.query('fixed_aggregate_auto', stmt || projection) AS q(bucket bigint, paths bigint, members bigint))
            = ARRAY[[7,1800,448],[NULL,1792,448]]::bigint[],
            'batched probes preserve parallel edges, non-first labels and distinct anchors per grouping key';
    END LOOP;
    FOREACH stmt IN ARRAY ARRAY[folded, reverse_folded] LOOP
        ASSERT (SELECT paths = 63235 FROM gql.query('fixed_aggregate_auto', stmt || ' RETURN COUNT(*)')
                AS q(paths bigint)), 'chain prefix counts preserve multiplicity in both directions';
    END LOOP;
    ASSERT (SELECT paths = 0 FROM gql.query('fixed_aggregate_auto',
        replace(folded, 'TO_BUCKET]-(:Closing)', 'TO_BUCKET]-(:Worker)') || ' RETURN COUNT(*)')
        AS q(paths bigint)), 'a chain without a qualifying suffix returns a single zero';
    ASSERT (SELECT paths = 58730 FROM gql.query('fixed_aggregate_auto',
        replace(folded, 'MATCH ', 'MATCH DIFFERENT EDGES ') || ' RETURN COUNT(*)')
        AS q(paths bigint)), 'different edges still requires keeping witness identities';
    PERFORM set_config('client_min_messages', 'warning', true);
    DROP INDEX fixed_aggregate_auto.outgoing;
    PERFORM set_config('client_min_messages', 'debug1', true);
    ASSERT ARRAY(SELECT ARRAY[bucket, paths, members]
                 FROM gql.query('fixed_aggregate_auto', batched || projection) AS q(bucket bigint, paths bigint, members bigint))
        = ARRAY[[7,1800,448],[NULL,1792,448]]::bigint[],
        'the same count falls back without the matching endpoint index';
    PERFORM set_config('client_min_messages', 'warning', true);
    CREATE INDEX outgoing ON fixed_aggregate_auto.edges (source, id) INCLUDE (target);
END;
$$;
SET client_min_messages = warning;
DROP TABLE tail_keys;

ALTER TABLE fixed_aggregate_auto.edges ENABLE ROW LEVEL SECURITY;
CREATE POLICY visible_star_edges ON fixed_aggregate_auto.edges USING (label <> 'FIRST');
GRANT USAGE ON SCHEMA fixed_aggregate_auto TO gql_fixed_reader;
GRANT SELECT ON fixed_aggregate_auto._graph, fixed_aggregate_auto.nodes, fixed_aggregate_auto.edges TO gql_fixed_reader;
SET ROLE gql_fixed_reader;
SET client_min_messages = debug1;
DO $$
BEGIN
    ASSERT (SELECT hits = 0 FROM gql.query('fixed_aggregate_auto',
        'MATCH (:Worker)<-[:FIRST]-(a)-[:`CLOSE`]->(:Closing), (a)<-[:`CLOSE`]-(:Closing) RETURN COUNT(*)')
        AS q(hits bigint)), 'star counting must fall back under active RLS';
    ASSERT (SELECT hits = 36864 FROM gql.query('fixed_aggregate_auto',
        'MATCH (x:Terminal)<-[:`SECOND`]-(:Worker)-[:BRIDGE]->(:Worker)-[:`SECOND`]->(y:Terminal)
         WHERE GRAPH_ID(x) <> GRAPH_ID(y) RETURN COUNT(*)') AS q(hits bigint)),
        'shared leaf scans must fall back under active RLS';
    ASSERT (SELECT hits = 0 FROM gql.query('fixed_aggregate_auto',
        'MATCH (:Terminal)-[:FIRST]->(:Worker)-[:TO_JUNCTION]->(:Closing)
               -[:TO_BUCKET]->(:SmallBucket)<-[:TO_BUCKET]-(:Closing) RETURN COUNT(*)')
        AS q(hits bigint)), 'fixed-chain counts must fall back under active RLS';
    ASSERT ARRAY(SELECT ARRAY[bucket, paths, members] FROM gql.query('fixed_aggregate_auto',
        'MATCH (:Worker)-[:`SECOND`]->(m:Closing)-[:TO_BUCKET]->(b:SmallBucket)
         RETURN CAST(b.bucket AS BIGINT) AS bucket, COUNT(*) AS path_count, COUNT(DISTINCT m) AS members
         GROUP BY bucket ORDER BY bucket') AS q(bucket bigint, paths bigint, members bigint))
        = ARRAY[[7,1800,448],[NULL,1792,448]]::bigint[],
        'batched endpoint probes must fall back under active RLS';
END;
$$;
SET client_min_messages = warning;
RESET ROLE;

DROP TABLE count_keys;
SELECT gql.drop_graph('fixed_aggregate_auto') \gset
REVOKE USAGE ON SCHEMA gql FROM gql_fixed_reader;
DROP ROLE gql_fixed_reader;
DROP EXTENSION pg_gql;
SELECT 'GQL fixed path checks passed';
