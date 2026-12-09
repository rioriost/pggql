-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
SET search_path = public, gql;
CREATE FUNCTION public.gql_query_old(text,text,jsonb,integer) RETURNS SETOF record
AS '$libdir/pg_gql', 'pg_gql_query' LANGUAGE C STABLE;
DO $$
BEGIN
    BEGIN
        PERFORM * FROM public.gql_query_old('unused','MATCH (n) RETURN GRAPH_ID(n)','{}',1)
            AS t(id gql.graphid);
        RAISE EXCEPTION 'outdated SQL definition did not fail cleanly';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
END;
$$;
DROP FUNCTION public.gql_query_old(text,text,jsonb,integer);
DO $$
DECLARE g text := 'path "graph';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g, '{"name":"A","score":1,"nested":{"x":1},"absent":null}');
    PERFORM gql.create_node(g, '{"name":"B","score":1.0,"nested":{"x":1.0}}');
    PERFORM gql.create_node(g, '{"name":"I"}');
    PERFORM gql.create_edge(g, '1', '2', 'LINK', '{"allowed":true,"weight":2}');
    PERFORM gql.create_edge(g, '1', '2', 'LINK', '{"allowed":null}');
    PERFORM gql.create_edge(g, '2', '2', 'LOOP', '{"weight":4}');
    PERFORM gql.create_edge(g, '2', '1', 'LINK', '{"allowed":true}');
    PERFORM gql.compact(g);
END;
$$;
DO $$
DECLARE
    g text := 'path "graph';
    mode text;
BEGIN
    ASSERT (SELECT count(*) = 1 AND count(path) = 0 AND count(nodes) = 0 AND count(members) = 0
        FROM gql.query(g,
            'OPTIONAL MATCH p = (a)-[es:Missing]->{1,2}(b) RETURN p, NODES(p), GROUP_ELEMENTS(es)')
        AS t(path gql.path_value, nodes gql.node_value[], members gql.edge_value[])),
        'unbound paths and groups are NULL, not empty arrays';
    ASSERT (SELECT count(*) = 1 AND min(cardinality(members)) = 0
        FROM gql.query(g,
            'OPTIONAL MATCH (a)-[es:Missing]->{0}(b) WHERE GRAPH_ID(a) = 1 RETURN GROUP_ELEMENTS(es)')
        AS t(members gql.edge_value[])),
        'a matched zero-hop group is not an unbound optional result';
    BEGIN
        PERFORM FROM gql.query(g, 'OPTIONAL MATCH (a)-[]->{2}(b) RETURN GRAPH_ID(b)', '{}', 100, 1)
            AS t(id gql.graphid);
        RAISE EXCEPTION 'OPTIONAL MATCH converted state exhaustion to a missing match';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    FOREACH mode IN ARRAY ARRAY['WALK','TRAIL','SIMPLE','ACYCLIC'] LOOP
        ASSERT (SELECT count(*) FROM gql.query(g,
            'MATCH ' || mode || ' (a)-[:MISSING]->{0}(b) RETURN GRAPH_ID(a), GRAPH_ID(b)')
            AS t(a gql.graphid, b gql.graphid) WHERE a = b) = 3;
    END LOOP;
    ASSERT (SELECT (start_node).id = '1' AND start_node = end_node
                   AND (end_node).properties->>'name' = 'A'
            FROM gql.query(g,
                'MATCH (a)-[:MISSING]->{0}(b) WHERE GRAPH_ID(a) = 1 RETURN a, b')
            AS t(start_node gql.node_value, end_node gql.node_value));
    ASSERT ARRAY(SELECT (node).id::bigint FROM gql.query(g,
            'MATCH (a)-[:LINK]->{1,2}(b) WHERE GRAPH_ID(a) = 1 RETURN DISTINCT b ORDER BY b DESC')
            AS t(node gql.node_value)) = ARRAY[2,1]::bigint[],
        'quantified DISTINCT and sorting compare the projected node values';
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) FROM gql.query(g,
        'MATCH WALK (a)-[]->{1,2}(b) WHERE GRAPH_ID(a) = $id RETURN GRAPH_ID(b)', '{"id":1}')
        AS t(id gql.graphid)) = ARRAY[1,1,2,2,2,2]::bigint[];
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH WALK (a)-[]->{3}(b) WHERE GRAPH_ID(a) = 1 RETURN GRAPH_ID(b)')
        AS t(id gql.graphid)) = 8;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH TRAIL (a)-[]->{3}(b) WHERE GRAPH_ID(a) = 1 RETURN GRAPH_ID(b)')
        AS t(id gql.graphid)) = 4;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH ACYCLIC (a)-[]->{1,3}(b) WHERE GRAPH_ID(a) = 1 RETURN GRAPH_ID(b)')
        AS t(id gql.graphid)) = 2;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH WALK (a)-[:LINK]->{1,3}(b) WHERE GRAPH_ID(a) = 1 RETURN GRAPH_ID(b)')
        AS t(id gql.graphid)) = 8;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH WALK (n)-[:LINK]->{2}(n) WHERE GRAPH_ID(n) = 1 RETURN GRAPH_ID(n)')
        AS t(id gql.graphid)) = 2;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH ACYCLIC (n)-[:LINK]->{2}(n) RETURN GRAPH_ID(n)')
        AS t(id gql.graphid)) = 0;
    ASSERT (SELECT id::bigint FROM gql.query(g,
        'MATCH TRAIL (n)-[]->{1}(n) RETURN GRAPH_ID(n)') AS t(id gql.graphid)) = 2;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH WALK (b)<-[:LINK]-{1}(a) WHERE GRAPH_ID(b) = 1 RETURN GRAPH_ID(a)')
        AS t(id gql.graphid) WHERE id = '2') = 1;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH WALK (a)-[:LINK]->{2}(b)
         WHERE a.name = ''A'' AND b.name = ''A'' RETURN a.name, b.name')
        AS t(a jsonb, b jsonb) WHERE a = '"A"'::jsonb AND b = a) = 2,
        'end predicates must not prune nonmatching intermediate nodes';
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[1,1]::bigint[] FROM gql.query(g,
        'MATCH WALK (a)-[:LINK]->{2}(b)
         WHERE (a.name = ''A'' OR a.name = ''absent'') AND NOT (b.name = ''B'' OR b.name IS NULL)
         RETURN GRAPH_ID(b)', '{}', 2, 5) AS t(id gql.graphid)),
        'only the entire start-only conjunct may prune seeds';
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[1,1]::bigint[] FROM gql.query(g,
        'MATCH WALK p = (a)-[:LINK]->{2}(b)
         WHERE a.name = ''I'' OR (b.name = ''A'' AND EDGE_IDS(p) IS NOT NULL)
         RETURN GRAPH_ID(b)', '{}', 2, 10) AS t(id gql.graphid)),
        'a start test under a mixed OR must not prune seeds';
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH WALK (a)-[]->{0,2}(b) WHERE GRAPH_ID(a) = 1 RETURN DISTINCT GRAPH_ID(a)',
        '{}', 1, 7) AS t(id gql.graphid)) = 1;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH WALK ()-[]->{0}(b) RETURN DISTINCT b.score') AS t(value jsonb)) = 2;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH WALK ()-[]->{0}(b) RETURN DISTINCT b.nested, b.absent')
        AS t(value jsonb, absent jsonb)) = 2;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH WALK (a)-[:LOOP]->{0,64}(b) WHERE GRAPH_ID(a) = 2 RETURN GRAPH_ID(b)',
        '{}', 65, 65) AS t(id gql.graphid)) = 65;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH (a)-[:LOOP]->{0,2}(b) KEEP ALL WHERE GRAPH_ID(a) = 2 RETURN GRAPH_ID(b)',
        '{}', 3, 3) AS t(id gql.graphid)) = 3,
        'bounded quantification defaults to WALK and can revisit an edge';
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH TRAIL (a)-[:LOOP]->{0,64}(b) WHERE GRAPH_ID(a) = 2 RETURN GRAPH_ID(b)',
        '{}', 2, 2) AS t(id gql.graphid)) = 2;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH DIFFERENT EDGES (a)-[:LOOP]->{0,64}(b) WHERE GRAPH_ID(a) = 2 RETURN GRAPH_ID(b)',
        '{}', 2, 2) AS t(id gql.graphid)) = 2;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH REPEATABLE ELEMENTS (a)-[:LOOP]->{0,64}(b) WHERE GRAPH_ID(a) = 2 RETURN GRAPH_ID(b)',
        '{}', 65, 65) AS t(id gql.graphid)) = 65;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH ACYCLIC (a)-[:LOOP]->{0,64}(b) WHERE GRAPH_ID(a) = 2 RETURN GRAPH_ID(b)',
        '{}', 1, 1) AS t(id gql.graphid)) = 1;
    ASSERT ARRAY(SELECT hops FROM gql.query(g,
        'MATCH TRAIL p = (a)-[:LINK]->{2,}(b) WHERE GRAPH_ID(a) = 1 RETURN PATH_LENGTH(p)',
        '{}', 4, 7) AS t(hops int) ORDER BY hops) = ARRAY[2,2,3,3];
    ASSERT ARRAY(SELECT hops FROM gql.query(g,
        'MATCH SIMPLE p = (a)-[:LINK]->{,}(b) WHERE GRAPH_ID(a) = 1 RETURN PATH_LENGTH(p)',
        '{}', 5, 5) AS t(hops int) ORDER BY hops) = ARRAY[0,1,1,2,2];
    ASSERT ARRAY(SELECT hops FROM gql.query(g,
        'MATCH DIFFERENT EDGES p = (a)-[:LOOP]->*(b) WHERE GRAPH_ID(a) = 2 RETURN PATH_LENGTH(p)',
        '{}', 2, 2) AS t(hops int) ORDER BY hops) = ARRAY[0,1];
    ASSERT (SELECT count(*) = 3 FROM gql.query(g,
        'MATCH WALK (a)-[:LINK]->{,1}(b) WHERE GRAPH_ID(a) = 1 RETURN GRAPH_ID(b)',
        '{}', 3, 3) AS t(id gql.graphid));
    ASSERT ARRAY(SELECT format('%s:%s:%s', hops, unique_edges, known) FROM gql.query(g,
        'MATCH WALK (a)-[e:LOOP]->{0,2}(b) WHERE GRAPH_ID(a) = 2
         RETURN COUNT(e) AS hops, COUNT(DISTINCT e), COUNT(e.allowed) ORDER BY hops',
        '{}', 3, 3) AS t(hops bigint, unique_edges bigint, known bigint))
        = ARRAY['0:0:0','1:1:0','2:1:0'];
    ASSERT ARRAY(SELECT known FROM gql.query(g,
        'MATCH WALK (a)-[e:LINK]->{1}(b) WHERE GRAPH_ID(a) = 1
         RETURN COUNT(e.allowed) AS present ORDER BY present',
        '{}', 2, 3) AS t(known bigint)) = ARRAY[0,1]::bigint[];
    ASSERT ARRAY(SELECT format('%s:%s', hops, paths) FROM gql.query(g,
        'MATCH WALK (a)-[e:LINK]->{0,1}(b) WHERE GRAPH_ID(a) = 1
         RETURN COUNT(e) AS hops, COUNT(*) GROUP BY hops ORDER BY hops',
        '{}', 2, 3) AS t(hops bigint, paths bigint)) = ARRAY['0:1','1:2'];
    ASSERT (SELECT count(*) = 3 AND bool_and(known = hops
        AND total IS NOT DISTINCT FROM CASE WHEN hops > 0 THEN 4 * hops END
        AND unique_total IS NOT DISTINCT FROM CASE WHEN hops > 0 THEN 4::numeric END
        AND mean IS NOT DISTINCT FROM CASE WHEN hops > 0 THEN 4::numeric END)
        FROM gql.query(g,
            'MATCH WALK p = (a)-[e:LOOP]->{0,2}(b) WHERE GRAPH_ID(a) = 2
             RETURN PATH_LENGTH(p), COUNT(CAST(e.weight AS INTEGER)), SUM(ALL CAST(e.weight AS INTEGER)),
                    SUM(DISTINCT CAST(e.weight AS BIGINT)), AVG(CAST(e.weight AS DECIMAL))',
            '{}', 3, 3) AS t(hops int, known bigint, total bigint, unique_total numeric, mean numeric)),
        'horizontal aggregation preserves multiplicity, casts before DISTINCT, and handles empty groups';
    ASSERT ARRAY(SELECT known FROM gql.query(g,
        'MATCH WALK (a)-[e:LINK]->{1}(b) WHERE GRAPH_ID(a) = 1
         RETURN COUNT(CAST(e.allowed AS BOOLEAN)) AS known ORDER BY known',
        '{}', 2, 3) AS t(known bigint)) = ARRAY[0,1]::bigint[],
        'a typed horizontal COUNT ignores JSON null';
    ASSERT ARRAY(SELECT total FROM gql.query(g,
        'MATCH WALK (a)-[e:LINK]->{1}(b) WHERE GRAPH_ID(a) = 1
         RETURN DISTINCT SUM(CAST(e.weight AS INTEGER)) AS total ORDER BY total',
        '{}', 2, 3) AS t(total bigint)) = ARRAY[2,NULL]::bigint[],
        'DISTINCT compares the computed horizontal result, including null for a missing property';
END;
$$;
DO $$
DECLARE
    g text := 'path "graph';
    chunk boolean;
    one_hop text := 'MATCH WALK p = (a)-[]-{1}(b) WHERE GRAPH_ID(a) = 2 RETURN NODE_IDS(p), EDGE_IDS(p)';
BEGIN
    FOREACH chunk IN ARRAY ARRAY[false, true] LOOP
        PERFORM set_config('pg_gql.enable_chunk_expand', chunk::text, true);
        ASSERT (SELECT array_agg(es[1]::bigint ORDER BY es) = ARRAY[4,5,6,7]::bigint[]
                    AND array_agg(ns[2]::bigint ORDER BY es) = ARRAY[1,1,2,1]::bigint[]
                FROM gql.query(g, one_hop, '{}', 4, 5) AS t(ns gql.graphid[], es gql.graphid[])),
            'an either-direction hop must include both orientations without duplicating a self-loop';
        ASSERT (SELECT count(*) = 9 AND bool_or(es[1] = es[2]) FROM gql.query(g,
            'MATCH WALK p = (a)-[:LINK]-{2}(b) WHERE GRAPH_ID(a) = 1 RETURN EDGE_IDS(p)',
            '{}', 9, 13) AS t(es gql.graphid[]));
        ASSERT ARRAY(SELECT es::bigint[] FROM gql.query(g,
            'MATCH TRAIL p = (a)-[:LINK]-{2}(b) WHERE GRAPH_ID(a) = 1 RETURN EDGE_IDS(p)',
            '{}', 6, 10) AS t(es gql.graphid[]) ORDER BY es) =
            ARRAY[[4,5],[4,7],[5,4],[5,7],[7,4],[7,5]]::bigint[][],
            'reversing an edge does not change its identity in a TRAIL';
        ASSERT ARRAY(SELECT es::bigint[] FROM gql.query(g,
            'MATCH TRAIL p = (a)-[e:LINK WHERE e.allowed = $allowed]-{2}(b)
             WHERE GRAPH_ID(a) = 1 RETURN EDGE_IDS(p)', '{"allowed":true}', 2, 5)
            AS t(es gql.graphid[]) ORDER BY es) = ARRAY[[4,7],[7,4]]::bigint[][],
            'each admitted hop must pass the edge predicate in either orientation, including with Chunk Expand';
        ASSERT (SELECT hops = 0 FROM gql.query(g,
            'MATCH WALK p = (a)-[e:LOOP WHERE e.allowed = TRUE]->{0,1}(b)
             WHERE GRAPH_ID(a) = 2 RETURN PATH_LENGTH(p)', '{}', 1, 1) AS t(hops int)),
            'a rejected self-loop must not exclude the zero-hop path or consume a prefix';
        ASSERT NOT EXISTS (SELECT FROM gql.query(g,
            'MATCH ACYCLIC p = (a)-[:LINK]-{2}(b) WHERE GRAPH_ID(a) = 1 RETURN NODE_IDS(p)',
            '{}', 1, 4) AS t(ns gql.graphid[]));
        ASSERT ARRAY(SELECT es[1]::bigint FROM gql.query(g,
            'MATCH ALL SHORTEST WALK p = (a)-[:LINK]-{1,2}(b)
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2 RETURN EDGE_IDS(p)',
            '{}', 3, 13) AS t(es gql.graphid[]) ORDER BY es) = ARRAY[4,5,7]::bigint[];
        ASSERT (SELECT count(*) = 9 AND bool_or(es[1] = es[2]) FROM gql.query(g,
            'MATCH ALL SHORTEST SIMPLE p = (n)-[:LINK]-{1,4}(n)
             WHERE GRAPH_ID(n) = 1 RETURN EDGE_IDS(p)',
            '{}', 9, 22) AS t(es gql.graphid[])),
            'SIMPLE permits returning to the start, including by reversing the first edge';
        ASSERT ARRAY(SELECT es::bigint[] FROM gql.query(g,
            'MATCH SIMPLE p = (a)-[]->{2,3}(b) WHERE GRAPH_ID(a) = 1 RETURN EDGE_IDS(p)',
            '{}', 2, 5) AS t(es gql.graphid[]) ORDER BY es) = ARRAY[[4,7],[5,7]]::bigint[][],
            'SIMPLE cannot revisit an intermediate vertex or extend a closed cycle';
        ASSERT ARRAY(SELECT hops FROM gql.query(g,
            'MATCH SIMPLE p = (a)-[:LOOP]-{0,3}(b) WHERE GRAPH_ID(a) = 2 RETURN PATH_LENGTH(p)',
            '{}', 2, 2) AS t(hops int) ORDER BY hops) = ARRAY[0,1];
        ASSERT (SELECT count(*) = 2 AND bool_and(id = '2') FROM gql.query(g,
            'MATCH WALK (a WHERE a.name = $`start`)-[:LINK]->{0,1}(b WHERE b.name = $`finish`)
             RETURN GRAPH_ID(b)', '{"start":"A","finish":"B"}', 2, 3) AS t(id gql.graphid)),
            'the start predicate prunes seeds and the end predicate reads the current node';
        ASSERT (SELECT count(*) = 2 AND bool_and(id = '1') FROM gql.query(g,
            'MATCH SIMPLE (n WHERE n.name = ''A'')-[:LINK]->{2}(n WHERE n.name = ''A'')
             RETURN GRAPH_ID(n)', '{}', 2, 5) AS t(id gql.graphid)),
            'an intermediate node failing the end predicate can still lead to a match';
        ASSERT ARRAY(SELECT id::bigint FROM gql.query(g,
            'MATCH WALK (a WHERE a.name <> ''I'')-[:MISSING]->{0}(b WHERE b.name = ''B'')
             RETURN GRAPH_ID(b)', '{}', 1, 2) AS t(id gql.graphid)) = ARRAY[2]::bigint[];
        BEGIN
            PERFORM * FROM gql.query(g, one_hop, '{}', 4, 4) AS t(ns gql.graphid[], es gql.graphid[]);
            RAISE EXCEPTION 'either-direction hop bypassed the state limit';
        EXCEPTION WHEN program_limit_exceeded THEN NULL;
        END;
    END LOOP;
END;
$$;
DO $$
DECLARE
    test_case record;
    actual text;
    text_query text;
    columns text;
    predicates text;
    rows bigint;
BEGIN
    FOR test_case IN SELECT * FROM (VALUES
        ('MATCH (a)-[]->+(b) RETURN GRAPH_ID(a)', '0A000'),
        ('MATCH WALK (a)-[e]-{1}(b) RETURN LABELS(e)', '42804'),
        ('MATCH WALK (a)-[e WHERE e.allowed = missing.allowed]->{1}(b) RETURN GRAPH_ID(a)', '42703'),
        ('MATCH WALK ((n WHERE missing.name IS NOT NULL)-[]->()){1}(z) RETURN GRAPH_ID(z)', '42703'),
        ('MATCH WALK (a)-[]->{1,}(b) RETURN GRAPH_ID(a)', '0A000'),
        ('MATCH REPEATABLE ELEMENTS (a)-[]->*(b) RETURN GRAPH_ID(a)', '0A000'),
        ('MATCH ANY SHORTEST WALK (a)-[]->{65,}(b)
          WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2 RETURN GRAPH_ID(b)', '54000'),
        ('MATCH WALK (a)-[e]->{1}(b) RETURN SUM(e.allowed)', '42804'),
        ('MATCH WALK (a)-[e]->{1}(b) RETURN AVG(CAST(e.allowed AS BOOLEAN))', '42804'),
        ('MATCH WALK (a)-[]->{2,1}(b) RETURN GRAPH_ID(a)', '22023'),
        ('MATCH WALK (a)-[]->{0,65}(b) RETURN GRAPH_ID(a)', '54000'),
        ('MATCH WALK (a)-[]->{65}(b) RETURN GRAPH_ID(a)', '54000'),
        ('MATCH WALK (a)-[]->{-1,2}(b) RETURN GRAPH_ID(a)', '42601'),
        ('MATCH WALK (a)-[]->{1.0}(b) RETURN GRAPH_ID(a)', '42601'),
        ('MATCH WALK (a)-[]->{$bound}(b) RETURN GRAPH_ID(a)', '42601'),
        ('MATCH WALK (a)-[]->{1}(b) RETURN GRAPH_ID(e)', '42703'),
        ('MATCH WALK (a)-[e WHERE e.allowed IS NOT NULL]->{1}(b) WHERE GRAPH_ID(e) = 4 RETURN GRAPH_ID(b)', '42804')
    ) AS cases(query,state)
    LOOP
        actual := NULL;
        BEGIN
            PERFORM * FROM gql.query('path "graph',test_case.query) AS t(id gql.graphid);
        EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS actual = RETURNED_SQLSTATE;
        END;
        ASSERT actual IS NOT DISTINCT FROM test_case.state,
            format('query %s returned %s instead of %s',test_case.query,actual,test_case.state);
    END LOOP;
    FOREACH text_query IN ARRAY ARRAY[
        'MATCH WALK (a)-[]->{0,2}(b) WHERE GRAPH_ID(a) = 1 RETURN DISTINCT GRAPH_ID(a)',
        'MATCH WALK (a)-[]->{2}(b) WHERE GRAPH_ID(a) = 1 AND b.name = ''missing'' RETURN GRAPH_ID(a)',
        'MATCH WALK (a WHERE GRAPH_ID(a) = 1)-[]->{2}(b WHERE b.name = ''missing'') RETURN GRAPH_ID(a)',
        'MATCH WALK (a)-[]->{2}(b) WHERE GRAPH_ID(a) = 1 AND b.absent = NULL RETURN GRAPH_ID(a)',
        'MATCH WALK (a)-[:LINK]->{2}(b) WHERE a.name = ''I'' OR b.absent IS NOT NULL RETURN GRAPH_ID(a)'
    ] LOOP
        BEGIN
            PERFORM * FROM gql.query('path "graph',text_query,'{}',100,6) AS t(id gql.graphid);
            RAISE EXCEPTION 'filters or DISTINCT masked the state limit';
        EXCEPTION WHEN program_limit_exceeded THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM * FROM gql.query('path "graph',
            'MATCH WALK ()-[]->{0}(b) RETURN DISTINCT b.score','{}',1) AS t(value jsonb);
        RAISE EXCEPTION 'DISTINCT bypassed the result limit';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.query('path "graph',
            'MATCH WALK (a)-[]->{0}(b) RETURN GRAPH_ID(a)','{}',100,0) AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted an invalid state bound';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    SELECT string_agg('a.name',',') INTO text_query FROM generate_series(1,64);
    SELECT string_agg(format('c%s jsonb',i),',') INTO columns FROM generate_series(1,64) AS i;
    SELECT string_agg('a.name = ''A''',' AND ') INTO predicates FROM generate_series(1,16);
    EXECUTE format('SELECT count(*) FROM gql.query(%L,%L) AS t(%s)',
        'path "graph',
        'MATCH WALK (a WHERE ' || predicates || ')-[:LOOP]->{0}(b)
         WHERE ' || predicates || ' RETURN DISTINCT ' || text_query, columns) INTO rows;
    ASSERT rows = 1, 'inline and clause predicates share the test budget without rebinding seed tests';
    BEGIN
        PERFORM * FROM gql.query('path "graph',
            'MATCH WALK (a WHERE ' || predicates || ')-[e:LOOP WHERE e.allowed IS NULL]->{0}(b)
             WHERE ' || predicates || ' RETURN GRAPH_ID(a)') AS t(id gql.graphid);
        RAISE EXCEPTION 'inline predicates bypassed the shared leaf-test limit';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    WITH made AS MATERIALIZED (
        SELECT gql.create_edge('path "graph','1','3','SNAP') AS id
    )
    SELECT count(*) INTO rows FROM made CROSS JOIN LATERAL
        gql.query('path "graph',
            'MATCH WALK (a)-[:SNAP]->{1}(b) WHERE GRAPH_ID(a) = $`start` RETURN GRAPH_ID(b)',
            jsonb_build_object('start',1,'dependency',made.id::bigint)) AS t(id gql.graphid);
    ASSERT rows = 0, 'quantified paths must retain the outer statement snapshot';
    ASSERT (SELECT id::bigint FROM gql.query('path "graph',
        'MATCH WALK (a)-[:SNAP]->{1}(b) WHERE GRAPH_ID(a) = 1 RETURN GRAPH_ID(b)')
        AS t(id gql.graphid)) = 3;
END;
$$;
DO $$
BEGIN
    PERFORM gql.create_edge('path "graph','2','2','CANCEL');
    PERFORM gql.create_edge('path "graph','2','2','CANCEL');
END;
$$;
SET statement_timeout = '100ms';
DO $$
DECLARE cancelled boolean := false;
BEGIN
    BEGIN
        PERFORM * FROM gql.query('path "graph',
            'MATCH WALK (a)-[:CANCEL]->{64}(b) WHERE GRAPH_ID(a) = 2 RETURN GRAPH_ID(b)',
            '{}',1000000,1000000) AS t(id gql.graphid);
    EXCEPTION WHEN query_canceled THEN cancelled := true;
    END;
    ASSERT cancelled, 'recursive expansion must honor statement_timeout';
    ASSERT (SELECT count(*) FROM gql.query('path "graph',
        'MATCH WALK (a)-[:CANCEL]->{1}(b) WHERE GRAPH_ID(a) = 2 RETURN GRAPH_ID(b)',
        '{}',2,3) AS t(id gql.graphid)) = 2;
END;
$$;
RESET statement_timeout;
DO $$
DECLARE
    node_id gql.graphid;
    payload text;
BEGIN
    SELECT string_agg(md5(i::text),'') INTO payload FROM generate_series(1,3000) AS i;
    node_id := gql.create_node('path "graph',jsonb_build_object('name','T','big_payload',payload));
    PERFORM gql.create_edge('path "graph','2',node_id,'TOAST');
    ASSERT (SELECT count(*) = 2 AND bool_and(md5(value #>> '{}') = md5(payload))
        FROM gql.query('path "graph',
            'MATCH TRAIL (a)-[]->{2}(b) WHERE GRAPH_ID(a) = 1 AND b.name = ''T'' RETURN b.big_payload')
        AS t(value jsonb));
END;
$$;
DO $$
BEGIN
    PERFORM gql.create_node('path "graph',jsonb_build_object('payload',repeat(md5(i::text),64)))
    FROM generate_series(1,257) AS i;
END;
$$;
SET work_mem = '64kB';
SET temp_file_limit = 0;
DO $$
BEGIN
    BEGIN
        PERFORM * FROM gql.query('path "graph',
            'MATCH WALK ()-[]->{0}(b) RETURN DISTINCT b.payload') AS t(value jsonb);
        RAISE EXCEPTION 'path DISTINCT did not spill';
    EXCEPTION WHEN configuration_limit_exceeded THEN NULL;
    END;
END;
$$;
RESET temp_file_limit;
DO $$
BEGIN
    ASSERT (SELECT count(value) FROM gql.query('path "graph',
        'MATCH WALK ()-[]->{0}(b) RETURN DISTINCT b.payload') AS t(value jsonb)) = 257;
END;
$$;
RESET work_mem;
DO $$
DECLARE g text := 'path "graph';
BEGIN
    ASSERT gql.delete_edge(g, '5');
    PERFORM gql.create_edge(g, '1', '3', 'LINK');
END;
$$;
BEGIN ISOLATION LEVEL SERIALIZABLE;
DO $$
DECLARE
    g text := 'path "graph';
    walk text := 'MATCH WALK p = (a)-[:LINK]->{0,3}(b) WHERE GRAPH_ID(a) = 1 RETURN PATH_LENGTH(p)';
    statement text;
    indexed jsonb;
    expanded jsonb;
    storage oid[] := ARRAY[format('%I._adj_base',g)::regclass, format('%I._adj_delta',g)::regclass];
    private_relations oid[];
BEGIN
    SELECT storage || array_agg(indexrelid) INTO private_relations
    FROM pg_index WHERE indrelid = ANY(storage);
    ASSERT current_setting('pg_gql.enable_chunk_expand') = 'off';
    ASSERT (SELECT count(*) FROM gql.query(g, walk, '{}', 6, 6) AS t(hops int)) = 6;
    ASSERT NOT EXISTS (SELECT FROM pg_locks WHERE pid = pg_backend_pid()
        AND mode = 'SIReadLock' AND relation = ANY(private_relations));

    FOREACH statement IN ARRAY ARRAY[
        'MATCH WALK p = (a)-[:LINK]->{0,3}(b) WHERE GRAPH_ID(a) = 1',
        'MATCH TRAIL p = (a)-[:LINK]->{0,3}(b) WHERE GRAPH_ID(a) = 1',
        'MATCH ACYCLIC p = (a)-[:LINK]->{0,3}(b) WHERE GRAPH_ID(a) = 1',
        'MATCH ALL SHORTEST WALK p = (a)<-[:LINK]-{0,3}(b) WHERE GRAPH_ID(a) = 3',
        'MATCH ANY SHORTEST WALK p = (a)<-[:LINK]-{0,3}(b) WHERE GRAPH_ID(a) = 3'
    ] LOOP
        statement := statement || ' RETURN PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p), b.name';
        PERFORM set_config('pg_gql.enable_chunk_expand', 'off', true);
        SELECT jsonb_agg(to_jsonb(t) ORDER BY hops, es) INTO indexed
        FROM gql.query(g, statement) AS t(hops int, ns gql.graphid[], es gql.graphid[], name jsonb);
        PERFORM set_config('pg_gql.enable_chunk_expand', 'on', true);
        SELECT jsonb_agg(to_jsonb(t) ORDER BY hops, es) INTO expanded
        FROM gql.query(g, statement) AS t(hops int, ns gql.graphid[], es gql.graphid[], name jsonb);
        ASSERT expanded = indexed, 'chunk candidates must match authoritative results: ' || statement;
    END LOOP;
    ASSERT EXISTS (SELECT FROM pg_locks WHERE pid = pg_backend_pid()
        AND mode = 'SIReadLock' AND relation = ANY(private_relations)),
        'the opt-in route must actually read adjacency';
    ASSERT (SELECT count(*) FROM gql.query(g, walk, '{}', 6, 6) AS t(hops int)) = 6;
    BEGIN
        PERFORM * FROM gql.query(g, walk, '{}', 6, 5) AS t(hops int);
        RAISE EXCEPTION 'chunk expansion changed the state limit';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
END;
$$;
COMMIT;
DO $$ BEGIN PERFORM gql.drop_graph('path "graph'); END $$;
DO $$
BEGIN
    PERFORM gql.create_graph('expand_selective');
    PERFORM gql.create_node('expand_selective') FROM generate_series(1,4098);
    PERFORM gql.create_edge('expand_selective', '1', '2', 'KEEP');
    PERFORM gql.create_edge('expand_selective', '1', i::bigint::gql.graphid, 'SKIP')
    FROM generate_series(3,4098) AS i;
    PERFORM gql.compact('expand_selective', 1);
    -- Repeat the selected base candidate in delta.
    INSERT INTO expand_selective._adj_delta VALUES ('1', false, '4099', '2', true);
END;
$$;
ANALYZE expand_selective.nodes, expand_selective.edges, expand_selective._adj_base, expand_selective._adj_delta;
DO $$
BEGIN
    PERFORM set_config('pg_gql.enable_chunk_expand', 'on', true);
    PERFORM set_config('work_mem', '64kB', true);
    PERFORM set_config('temp_file_limit', '0', true);
    ASSERT ARRAY(SELECT es[1] FROM gql.query('expand_selective',
        'MATCH WALK p = (a)-[:KEEP]->{1}(b) WHERE GRAPH_ID(a) = 1 RETURN EDGE_IDS(p)',
        '{}',1,2) AS t(es gql.graphid[])) = ARRAY['4099'::gql.graphid],
        'selective chunk expansion must match once without spilling the full candidate sort';
END;
$$;
DO $$ BEGIN PERFORM gql.drop_graph('expand_selective'); END $$;
DO $$
DECLARE
    g constant text := 'unbounded_paths';
    path constant text := ' (a)-[e:`NEXT`]->+(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 67';
    ids gql.graphid[];
BEGIN
    PERFORM gql.create_graph(g);
    FOR i IN 1..67 LOOP
        ids := array_append(ids, gql.create_node(g));
    END LOOP;
    FOR i IN 1..66 LOOP
        PERFORM gql.create_edge(g, ids[i], ids[i+1], 'NEXT');
    END LOOP;
    ASSERT (SELECT len = 66 AND cardinality(edges) = 66 FROM gql.query(g,
        'MATCH p = (a)-[e:`NEXT`]->+(b) KEEP ALL SHORTEST ACYCLIC
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 67 RETURN PATH_LENGTH(p), e',
        '{}', 1, 68) AS t(len int, edges gql.graphid[])),
        'a terminating mode in KEEP permits an unbounded shortest read beyond the bounded traversal cap';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH ACYCLIC' || path || ' RETURN GRAPH_ID(b) LIMIT 0',
            '{}', 1, 66) AS t(id gql.graphid);
        RAISE EXCEPTION 'an unbounded traversal must not truncate or let LIMIT mask max_states';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (66)') > 0;
    END;
    ASSERT (SELECT len = 66 AND cardinality(nodes) = 65 FROM gql.query(g,
        'MATCH p = ACYCLIC (a)-[:`NEXT`]->() ((x)-[:`NEXT`]->()){1,}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 67 RETURN PATH_LENGTH(p), x',
        '{}', 1, 512) AS t(len int, nodes gql.graphid[])),
        'unbounded iteration must retain groups across a fixed segment';
    ASSERT (SELECT len = 66 AND cardinality(nodes) = 65 FROM gql.query(g,
        'MATCH WALK (leg = ACYCLIC (a)-[:`NEXT`]->() ((x)-[:`NEXT`]->()){1,}(b))
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 67 RETURN PATH_LENGTH(leg), x',
        '{}', 1, 512) AS t(len int, nodes gql.graphid[])),
        'a local range can terminate a repeated path without imposing a 64-hop cap';
    ASSERT (SELECT len = 66 AND cardinality(legs) = 1 AND cardinality((legs[1]).edges) = 66
                  AND ((legs[1]).nodes[67]).id = '67'
        FROM gql.query(g, 'MATCH WALK p = (a) (leg = ACYCLIC ()-[:`NEXT`]->+()){1} (b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 67 RETURN PATH_LENGTH(p), GROUP_PATHS(leg)',
         '{}', 1, 512) AS t(len int, legs gql.path_value[])),
        'a locally restricted unbounded term can consume more than 64 hops inside one iteration';
    PERFORM gql.drop_graph(g);
END;
$$;
DROP EXTENSION pg_gql;
SELECT 'GQL quantified path checks passed';
