-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
SET search_path = public, gql;
-- Include identity aggregates over the legacy implicit group.
SET pg_gql.legacy_return_grouping = on;
DO $$
DECLARE g text := 'metadata "graph';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g,'{"name":"A"}');
    PERFORM gql.create_node(g,'{"name":"B"}');
    PERFORM gql.create_node(g,'{"name":"C"}');
    PERFORM gql.create_edge(g,'1','2','LINK');
    PERFORM gql.create_edge(g,'1','2','LINK');
    PERFORM gql.create_edge(g,'2','2','LOOP');
    PERFORM gql.create_edge(g,'2','1','LINK');
    PERFORM gql.create_edge(g,'2','3','LINK');
    PERFORM gql.compact(g);
END;
$$;
DO $$
DECLARE g text := 'metadata "graph';
BEGIN
    ASSERT (SELECT (((p).nodes)[1]).id = '1' AND (((p).nodes)[1]).graph = g
                   AND (((p).nodes)[1]).properties = '{"name":"A"}'
                   AND (p).edges = '{}'::gql.edge_value[]
        FROM gql.query(g, 'MATCH p = (n) WHERE GRAPH_ID(n) = 1 RETURN p')
        AS t(p gql.path_value));
    ASSERT (SELECT (((p).nodes)[1]).id = '2' AND (((p).nodes)[2]).id = '1'
                   AND (((p).edges)[1]).source = '1' AND (((p).edges)[1]).target = '2'
                   AND (((p).edges)[1]).id = '4' AND (((p).edges)[1]).label = 'LINK'
        FROM gql.query(g, 'MATCH p = (b)<-[e:LINK]-(a) WHERE GRAPH_ID(b) = 2
                           ORDER BY GRAPH_ID(e) LIMIT 1 RETURN p')
        AS t(p gql.path_value)),
        'node order follows traversal while edge endpoints retain their stored direction';
    ASSERT (SELECT cardinality(items) = 3 AND ((items[1]).node).id = '2'
                   AND ((items[2]).edge).id = '4' AND (items[2]).node IS NULL
                   AND ((items[3]).node).id = '1' AND (items[3]).edge IS NULL
        FROM gql.query(g, 'MATCH p = (b)<-[e]-(a) WHERE GRAPH_ID(e) = 4 RETURN ELEMENTS(p)')
        AS t(items gql.path_element[]));
    ASSERT (SELECT cardinality(items) = 1 AND ((items[1]).node).id = '1'
        FROM gql.query(g, 'MATCH p = (n)-[:LINK]->{0}() WHERE GRAPH_ID(n) = 1 RETURN ELEMENTS(p)')
        AS t(items gql.path_element[])),
        'ELEMENTS returns the sole node for a zero-hop path';
    ASSERT (SELECT (ns[1]).id = '2' AND (ns[2]).id = '1'
                   AND (ns[2]).properties = '{"name":"A"}'
                   AND (es[1]).id = '4' AND (es[1]).source = '1' AND (es[1]).target = '2'
        FROM gql.query(g,
            'MATCH p = (b)<-[e]-(a) WHERE GRAPH_ID(e) = 4 RETURN NODES(p), EDGES(p)')
        AS t(ns gql.node_value[], es gql.edge_value[])),
        'typed lists follow traversal order, not the stored direction';
    ASSERT (SELECT cardinality(ns) = 1 AND (ns[1]).id = '1' AND es = '{}'::gql.edge_value[]
        FROM gql.query(g, 'MATCH p = (a)-[:LINK]->{0}(b)
            WHERE GRAPH_ID(a) = 1 RETURN NODES(p), EDGES(p)')
        AS t(ns gql.node_value[], es gql.edge_value[]));
    ASSERT (SELECT (ns[1]).id = '2' AND cardinality(ns) = 3 AND es[1] = es[2]
        FROM gql.query(g, 'MATCH () (p = ()-[:LOOP]->{2}()) RETURN NODES(p), EDGES(p)')
        AS t(ns gql.node_value[], es gql.edge_value[])),
        'a named quantified slice preserves repeated members';
    ASSERT (SELECT whole::text = '{4,6,5}' AND hops = 2 AND nodes::text = '{2,1}'
                   AND (((tail).edges)[1]).id = '6' AND (((tail).edges)[2]).id = '5'
                   AND cardinality(point) = 1 AND ((point[1]).node).id = '1'
        FROM gql.query(g,
            'MATCH p = (a)-[e:LINK]->(b)
                       (tail = TRAIL (n)-[:LOOP]->(x) (leg = (y)<-[:LINK]-(z)) (stop = (last))
                        WHERE EDGE_IDS(leg) = $back)
             WHERE GRAPH_ID(e) = 4 AND GRAPH_ID(last) = 1
             RETURN EDGE_IDS(p), PATH_LENGTH(tail), NODE_IDS(leg), tail, ELEMENTS(stop)',
            '{"back":[5]}', 1)
        AS t(whole gql.graphid[], hops int, nodes gql.graphid[], tail gql.path_value, point gql.path_element[])),
        'nested subpaths use their own flattened ranges and preserve traversal order';
    ASSERT (SELECT hops = 1 AND nodes::text = '{2,3}'
                   AND (((tail).edges)[1]).id = '8'
                   AND cardinality(point) = 1 AND ((point[1]).node).id = '3'
        FROM gql.query(g,
            'MATCH p = (a)-[:LINK]->{0,2}(b)
                       (tail = (n) (leg = (x)-[:LINK]->{1,2}(z) WHERE EDGE_IDS(leg) = $leg)
                                   (stop = (z)-[:NO]->{0}(last)))
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(last) = 3
             RETURN DISTINCT PATH_LENGTH(leg), NODE_IDS(leg), tail, ELEMENTS(stop)',
            '{"leg":[8]}', 1)
        AS t(hops int, nodes gql.graphid[], tail gql.path_value, point gql.path_element[])),
        'quantified nested subpaths slice at the actual hop offsets, including a zero-hop term';
    ASSERT (SELECT nodes::text = '{1}' AND edges::text = '{}'
        FROM gql.query(g, 'MATCH (leg = (a)-[:NO]->{0}(b)) WHERE GRAPH_ID(a) = 1
                           RETURN NODE_IDS(leg), EDGE_IDS(leg)', '{}', 1, 2)
        AS t(nodes gql.graphid[], edges gql.graphid[])),
        'a single named quantified term preserves the zero-hop path';
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (leg = (a)-[:NO]->{0}(b)) WHERE GRAPH_ID(a) = 1 RETURN PATH_LENGTH(leg) LIMIT 0',
            '{}', 1, 1) AS t(hops int);
        RAISE EXCEPTION 'a named quantified path failed to charge its boundary advance';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (1)') > 0;
    END;
    ASSERT ARRAY(SELECT (((p).edges)[1]).id::bigint FROM gql.query(g,
            'MATCH ALL SHORTEST p = (a)-[:LINK]->{1,3}(b)
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3 RETURN DISTINCT p')
            AS t(p gql.path_value) ORDER BY 1) = ARRAY[4,5]::bigint[],
        'parallel shortest witnesses with the same nodes are distinct path values';
    ASSERT (SELECT cardinality((p).nodes) = 3 AND (((p).nodes)[3]).id = '2'
                   AND ((p).edges)[1] = ((p).edges)[2]
        FROM gql.query(g, 'MATCH p = (a)-[:LOOP]->{1}()-[:LOOP]->{1}(b) RETURN p')
        AS t(p gql.path_value)),
        'segmented WALK preserves repeated nodes and edges';
    ASSERT (SELECT matches = 3 AND (((p).edges)[1]).id = '4'
        FROM gql.query(g,
            'MATCH p = ()-[e]->(), (w) WHERE GRAPH_ID(e) = 4 RETURN p, COUNT(*) GROUP BY p')
        AS t(p gql.path_value, matches bigint));
    ASSERT (SELECT (((p).edges)[1]).id = '5'
        FROM gql.query(g,
            'MATCH p = ()-[e:LINK]->() WHERE GRAPH_ID(e) = 4 OR GRAPH_ID(e) = 5
             RETURN DISTINCT p AS route ORDER BY route DESC LIMIT 1')
        AS t(p gql.path_value)),
        'terminal ordering can use a typed path alias with DISTINCT';
    BEGIN
        PERFORM * FROM gql.execute(g,
            'MATCH p = ()-[e]->(), (w) SET e.marked = TRUE RETURN ELEMENTS(p)')
            AS t(items gql.path_element[]);
        RAISE EXCEPTION 'a write accepted a path projection from a multi-pattern MATCH';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
END;
$$;
DO $$
DECLARE
    g text := 'metadata "graph';
    parallel_paths constant text := 'MATCH p = (a)-[:LINK]->(b), q = (a)-[:LINK]->(b)
        WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2';
BEGIN
    ASSERT (SELECT matches = 2 FROM gql.query(g,
        parallel_paths || ' AND p = q AND p IS NOT NULL RETURN COUNT(*)') AS t(matches bigint));
    ASSERT (SELECT matches = 2 FROM gql.query(g,
        parallel_paths || ' AND p <> q RETURN COUNT(*)') AS t(matches bigint)),
        'parallel edges do not give equal paths';
    ASSERT (SELECT matches = 4 FROM gql.query(g,
        'MATCH p = (a)-[e:LINK]->(b), q = (b)<-[e:LINK]-(a)
         WHERE p <> q RETURN COUNT(*)') AS t(matches bigint)),
        'an incoming traversal of the same edge with reversed nodes is different';
    ASSERT (SELECT id = '5' FROM gql.query(g,
        'MATCH p = (a)-[e:LINK]->(b WHERE p = q),
               q = ANY (a)-[f:LINK WHERE GRAPH_ID(f) = 5]->(b)
         RETURN GRAPH_ID(e)') AS t(id gql.graphid)),
        'an unranked path can compare the selected candidate of another path';
    ASSERT (SELECT hops = 2 FROM gql.query(g,
        'MATCH p = () (leg = ()-[:LOOP]->() (tip = ()) WHERE leg <> tip AND leg = leg){2} ()
         WHERE p = p RETURN PATH_LENGTH(p)') AS t(hops int)),
        'local path comparisons use the current repeated slice';
    ASSERT ARRAY(SELECT es::text FROM gql.query(g,
        'MATCH ALL SHORTEST p = (q = (a)-[:LINK WHERE p = q]->{1,2}(b))
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3 RETURN EDGE_IDS(p)')
        AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{4,8}', '{5,8}'],
        'a deferred hop predicate compares both paths on the complete candidate';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH p = (n) WHERE p = NODE_IDS(p) RETURN p')
            AS t(p gql.path_value);
        RAISE EXCEPTION 'a path was compared to its node ID array';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH p = (n) RETURN EDGES(p)') AS t(es gql.graphid[]);
        RAISE EXCEPTION 'a typed edge list was returned as an ID array';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
END;
$$;
DO $$
DECLARE
    g text := 'metadata "graph';
    either_way text := 'MATCH p = ()-[e]-(), (w) WHERE GRAPH_ID(e) = 4 OR GRAPH_ID(e) = 5';
BEGIN
    ASSERT (SELECT matches = 12 AND paths = 4 AND elements = 12 AND sequences = 4
        FROM gql.query(g, either_way ||
            ' RETURN COUNT(ALL p), COUNT(DISTINCT p), COUNT(ELEMENTS(p)), COUNT(DISTINCT ELEMENTS(p))')
        AS t(matches bigint, paths bigint, elements bigint, sequences bigint)),
        'ordered identity distinguishes reversed traversals and parallel edges but not repeated matches';
    ASSERT ARRAY(SELECT matches FROM gql.query(g, either_way || ' RETURN COUNT(*) GROUP BY p')
        AS t(matches bigint) ORDER BY matches) = ARRAY[3,3,3,3]::bigint[];
    ASSERT ARRAY(SELECT matches FROM gql.query(g, either_way || ' RETURN COUNT(*) GROUP BY ELEMENTS(p)')
        AS t(matches bigint) ORDER BY matches) = ARRAY[3,3,3,3]::bigint[];
    ASSERT (SELECT node_lists = 2 AND edge_lists = 2 AND full_paths = 4
        FROM gql.query(g, either_way ||
            ' RETURN COUNT(DISTINCT NODES(p)), COUNT(DISTINCT EDGES(p)), COUNT(DISTINCT p)')
        AS t(node_lists bigint, edge_lists bigint, full_paths bigint)),
        'member lists compare only their own IDs, not the entire path';
    ASSERT (SELECT matches = 2 AND (ns[1]).id = '1' AND (ns[2]).id = '2'
        FROM gql.query(g,
            'MATCH p = (a)-[:LINK]->(b) WHERE GRAPH_ID(a) = 1
             RETURN NODES(p), COUNT(*) GROUP BY NODES(p)')
        AS t(ns gql.node_value[], matches bigint)),
        'grouped typed node lists merge witnesses using different edges';
    ASSERT (SELECT matches = 2 AND route_count = 1 AND (((tail).edges)[1]).id = '8'
        FROM gql.query(g,
            'MATCH p = (a)-[:LINK]->(b) (tail = (b)-[:LINK]->(c))
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(c) = 3
             RETURN tail, COUNT(*), COUNT(DISTINCT ELEMENTS(tail)) GROUP BY tail')
        AS t(tail gql.path_value, matches bigint, route_count bigint)),
        'paths with different prefixes but the same named tail group together';
    ASSERT (SELECT COUNT(*) = 1 AND bool_and(hops = 2 AND matches = 1 AND paths = 1)
        FROM gql.query(g,
            'MATCH p = (a)-[:LINK]->{0,2}(b) WHERE GRAPH_ID(a) = 1
             ORDER BY PATH_LENGTH(p), EDGE_IDS(p) OFFSET 1 LIMIT 3
             RETURN PATH_LENGTH(p) AS hops, COUNT(p), COUNT(DISTINCT ELEMENTS(p))
             GROUP BY hops ORDER BY hops DESC LIMIT 1', '{}', 1)
        AS t(hops integer, matches bigint, paths bigint)),
        'input paging precedes path aggregation and result paging follows it';
    ASSERT (SELECT paths = 3 FROM gql.query(g,
        'MATCH p = (n)-[:LINK]->{0}() RETURN COUNT(DISTINCT p)') AS t(paths bigint)),
        'zero-hop paths are distinguished by node ID';
    ASSERT (SELECT paths = 0 FROM gql.query(g,
        'MATCH p = (n) LIMIT 0 RETURN COUNT(DISTINCT p)') AS t(paths bigint));
    ASSERT (SELECT paths = 2 FROM gql.query(g,
        'MATCH ALL SHORTEST p = (a)-[:LINK]->{1,3}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3 RETURN COUNT(DISTINCT p)') AS t(paths bigint));
    BEGIN
        PERFORM * FROM gql.execute(g,
            'MATCH WALK p = (n)-[]->{0,1}() SET n.marked = TRUE RETURN COUNT(ELEMENTS(p))')
            AS t(matches bigint);
        RAISE EXCEPTION 'a write accepted a path aggregate from a quantified MATCH';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
END;
$$;
DO $$
DECLARE
    g text := 'metadata "graph';
    paths text[];
BEGIN
    ASSERT (SELECT hops = 0 AND nodes::bigint[] = ARRAY[1]::bigint[]
        AND edges = '{}'::gql.graphid[] AND name = '"A"'::jsonb
        FROM gql.query(g,
            'MATCH p = (n) WHERE GRAPH_ID(n) = 1 RETURN PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p), n.name')
        AS t(hops integer,nodes gql.graphid[],edges gql.graphid[],name jsonb));
    ASSERT (SELECT hops = 1 AND nodes::bigint[] = ARRAY[1,2]::bigint[]
        AND edges::bigint[] = ARRAY[4]::bigint[] FROM gql.query(g,
            'MATCH p = (a)-[e]->(b) WHERE GRAPH_ID(e) = 4 RETURN PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p)')
        AS t(hops integer,nodes gql.graphid[],edges gql.graphid[]));
    ASSERT (SELECT nodes::bigint[] = ARRAY[2,1]::bigint[] AND edges::bigint[] = ARRAY[4]::bigint[]
        FROM gql.query(g,
            'MATCH p = (b)<-[e]-(a) WHERE GRAPH_ID(e) = 4 RETURN NODE_IDS(p), EDGE_IDS(p)')
        AS t(nodes gql.graphid[],edges gql.graphid[]));
    ASSERT (SELECT nodes::bigint[] = ARRAY[2,2]::bigint[] FROM gql.query(g,
        'MATCH p = (n)-[e:LOOP]->(n) RETURN NODE_IDS(p)') AS t(nodes gql.graphid[]));
    SELECT array_agg(edges::text ORDER BY edges) INTO paths FROM gql.query(g,
        'MATCH WALK p = (a)-[]->{0,2}(b)
         WHERE GRAPH_ID(a) = 1 AND PATH_LENGTH(p) = 2 RETURN EDGE_IDS(p)')
        AS t(edges gql.graphid[]);
    ASSERT paths = ARRAY['{4,6}','{4,7}','{4,8}','{5,6}','{5,7}','{5,8}'];
    SELECT array_agg(edges::text ORDER BY edges) INTO paths FROM gql.query(g,
        'MATCH TRAIL p = (a)-[]->{3}(b) WHERE GRAPH_ID(a) = 1 RETURN EDGE_IDS(p)')
        AS t(edges gql.graphid[]);
    ASSERT paths = ARRAY['{4,6,7}','{4,6,8}','{4,7,5}','{5,6,7}','{5,6,8}','{5,7,4}'];
    SELECT array_agg(edges::text ORDER BY edges) INTO paths FROM gql.query(g,
        'MATCH ACYCLIC p = (a)-[]->{2}(b) WHERE GRAPH_ID(a) = 1 RETURN EDGE_IDS(p)')
        AS t(edges gql.graphid[]);
    ASSERT paths = ARRAY['{4,8}','{5,8}'];
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH WALK p = (a)-[]->{2}(b) WHERE GRAPH_ID(a) = 1 RETURN DISTINCT NODE_IDS(p)')
        AS t(nodes gql.graphid[])) = 3;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH WALK p = (a)-[]->{2}(b) WHERE GRAPH_ID(a) = 1 RETURN DISTINCT EDGE_IDS(p)')
        AS t(edges gql.graphid[])) = 6;
    ASSERT (SELECT nodes::bigint[] = ARRAY[3,2,1]::bigint[] FROM gql.query(g,
        'MATCH TRAIL p = (a)<-[]-{2}(b)
         WHERE GRAPH_ID(a) = 3 AND EDGE_IDS(p) = $edges RETURN NODE_IDS(p)',
        '{"edges":[8.0,4.0]}') AS t(nodes gql.graphid[]));
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH WALK p = (a)-[]->{0,2}(b) WHERE GRAPH_ID(a) = 1 AND NODE_IDS(p) = $nodes
         RETURN EDGE_IDS(p)', '{"nodes":[1,2,3]}') AS t(edges gql.graphid[])) = 2;
    ASSERT (SELECT hops FROM gql.query(g,
        'MATCH WALK p = (a)-[]->{0,2}(b) WHERE GRAPH_ID(a) = 1 AND EDGE_IDS(p) = $ids
         RETURN PATH_LENGTH(p)', '{"ids":[]}') AS t(hops integer)) = 0;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH p = (n) WHERE PATH_LENGTH(p) = -1 RETURN PATH_LENGTH(p)') AS t(hops integer)) = 0;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH p = (n) WHERE NODE_IDS(p) = NULL RETURN PATH_LENGTH(p)') AS t(hops integer)) = 0;
    ASSERT (SELECT hops = 64 AND cardinality(nodes) = 65 AND cardinality(edges) = 64
        FROM gql.query(g,
            'MATCH WALK p = (a)-[:LOOP]->{64}(b) WHERE GRAPH_ID(a) = 2
             AND NODE_IDS(p) = $nodes AND EDGE_IDS(p) = $edges
             RETURN DISTINCT PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p)',
            jsonb_build_object('nodes',array_fill(2,ARRAY[65]),'edges',array_fill(6,ARRAY[64])),1,65)
        AS t(hops integer,nodes gql.graphid[],edges gql.graphid[]));
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH TRAIL p = (a)-[:LOOP]->{0,64}(b) WHERE GRAPH_ID(a) = 2
         RETURN NODE_IDS(p), EDGE_IDS(p)') AS t(nodes gql.graphid[],edges gql.graphid[])) = 2;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH ACYCLIC p = (a)-[:LOOP]->{0,64}(b) WHERE GRAPH_ID(a) = 2
         RETURN NODE_IDS(p), EDGE_IDS(p)') AS t(nodes gql.graphid[],edges gql.graphid[])) = 1;
    BEGIN
        PERFORM * FROM gql.query(g,
            'MATCH WALK p = (a)-[]->{0,2}(b) WHERE GRAPH_ID(a) = 1 AND PATH_LENGTH(p) = 3
             RETURN DISTINCT PATH_LENGTH(p)','{}',100,8) AS t(hops integer);
        RAISE EXCEPTION 'a path metadata filter masked the prefix ceiling';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
END;
$$;
DO $$
DECLARE
    test_case record;
    actual text;
BEGIN
    FOR test_case IN SELECT * FROM (VALUES
        ('MATCH p = (p) RETURN PATH_LENGTH(p)', '42712'),
        ('MATCH p = (a)-[p]->(b) RETURN PATH_LENGTH(p)', '42712'),
        ('MATCH p = (a)-[e]->(p) RETURN PATH_LENGTH(p)', '42712'),
        ('MATCH p = (n) RETURN GRAPH_ID(p)', '42804'),
        ('MATCH p = (n) RETURN p.name', '42804'),
        ('MATCH p = (n) RETURN LABEL(p)', '42804'),
        ('MATCH p = (n) RETURN NODE_IDS(n)', '42804'),
        ('MATCH p = (n) RETURN ELEMENTS(n)', '42804'),
        ('MATCH p = (n) RETURN COUNT(ELEMENTS(n))', '42804'),
        ('MATCH p = (n) RETURN COUNT(p)', '42804'),
        ('MATCH p = (n) RETURN ELEMENTS(p)', '42804'),
        ('MATCH p = (n) RETURN PATH_LENGTH(q)', '42000'),
        ('MATCH p = (n) RETURN p', '42804'),
        ('MATCH p = (n) WHERE PATH_LENGTH(p) = 1.5 RETURN PATH_LENGTH(p)', '22023'),
        ('MATCH p = (n) WHERE PATH_LENGTH(p) = 2147483648 RETURN PATH_LENGTH(p)', '22003'),
        ('MATCH p = (n) WHERE PATH_LENGTH(p) = ''1'' RETURN PATH_LENGTH(p)', '42804')
    ) AS cases(query,state)
    LOOP
        actual := NULL;
        BEGIN
            PERFORM * FROM gql.query('metadata "graph',test_case.query) AS t(value integer);
        EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS actual = RETURNED_SQLSTATE;
        END;
        ASSERT actual IS NOT DISTINCT FROM test_case.state,
            format('query %s returned %s instead of %s',test_case.query,actual,test_case.state);
    END LOOP;
    FOR test_case IN SELECT * FROM (VALUES
        ('true'::jsonb,'42804'), ('[null]'::jsonb,'42804'), ('[1,"2"]'::jsonb,'42804'),
        ('[[1]]'::jsonb,'42804'), ('[{}]'::jsonb,'42804'), ('[0]'::jsonb,'22023'),
        ('[-1]'::jsonb,'22023'), ('[1.5]'::jsonb,'22023'), ('[9223372036854775808]'::jsonb,'22003'),
        (to_jsonb(array_fill(1,ARRAY[66])),'54000')
    ) AS cases(value,state)
    LOOP
        actual := NULL;
        BEGIN
            PERFORM * FROM gql.query('metadata "graph',
                'MATCH p = (n) WHERE NODE_IDS(p) = $ids RETURN NODE_IDS(p)',
                jsonb_build_object('ids',test_case.value)) AS t(ids gql.graphid[]);
        EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS actual = RETURNED_SQLSTATE;
        END;
        ASSERT actual IS NOT DISTINCT FROM test_case.state,
            format('array %s returned %s instead of %s',test_case.value,actual,test_case.state);
    END LOOP;
    BEGIN
        PERFORM * FROM gql.query('metadata "graph','MATCH p = (n) RETURN PATH_LENGTH(p)') AS t(hops bigint);
        RAISE EXCEPTION 'wrong path length result type accepted';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.query('metadata "graph','MATCH p = (n) RETURN NODE_IDS(p)') AS t(ids bigint[]);
        RAISE EXCEPTION 'wrong ID array result type accepted';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
END;
$$;
CREATE ROLE gql_path_value_reader;
GRANT USAGE ON SCHEMA gql, "metadata ""graph" TO gql_path_value_reader;
GRANT SELECT ON "metadata ""graph"._graph, "metadata ""graph".nodes, "metadata ""graph".edges
    TO gql_path_value_reader;
ALTER TABLE "metadata ""graph".nodes ENABLE ROW LEVEL SECURITY;
ALTER TABLE "metadata ""graph".edges ENABLE ROW LEVEL SECURITY;
CREATE POLICY visible_nodes ON "metadata ""graph".nodes USING (id::bigint <> 3);
CREATE POLICY visible_edges ON "metadata ""graph".edges USING (id::bigint <> 5);
SET ROLE gql_path_value_reader;
DO $$
BEGIN
    ASSERT ARRAY(SELECT (((p).edges)[1]).id::bigint FROM gql.query('metadata "graph',
        'MATCH p = (a)-[:LINK]->{1,2}(b) WHERE GRAPH_ID(a) = 1 RETURN p')
        AS t(p gql.path_value) ORDER BY 1) = ARRAY[4,4]::bigint[],
        'path values contain only paths whose nodes and edges are visible';
    ASSERT (SELECT ((items[2]).edge).id = '4' AND ((items[3]).node).properties = '{"name":"B"}'
        FROM gql.query('metadata "graph',
            'MATCH p = (a)-[:LINK]->{1}(b) WHERE GRAPH_ID(a) = 1 RETURN ELEMENTS(p)')
        AS t(items gql.path_element[])),
        'ELEMENTS projects visible snapshots without requiring access to private adjacency';
    ASSERT (SELECT (ns[2]).properties = '{"name":"B"}'
        FROM gql.query('metadata "graph',
            'MATCH ALL SHORTEST p = (a)-[:LINK]->{1,2}(b)
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2 AND p = p
             RETURN NODES(p)')
        AS t(ns gql.node_value[])),
        'path comparisons and typed lists on shortest matches respect RLS';
    ASSERT (SELECT count(*) = 3 AND bool_and(matches = 2 AND paths = 1)
        FROM gql.query('metadata "graph',
            'MATCH p = ()-[]->(), () RETURN COUNT(p), COUNT(DISTINCT ELEMENTS(p)) GROUP BY p ORDER BY p')
        AS t(matches bigint, paths bigint)),
        'identity grouping and counting see only RLS-visible matches';
END;
$$;
RESET ROLE;
DO $$
BEGIN
    PERFORM gql.create_edge('metadata "graph','2','2','SPILL');
    PERFORM gql.create_edge('metadata "graph','2','2','SPILL');
END;
$$;
SET work_mem = '64kB';
SET temp_file_limit = 0;
DO $$
BEGIN
    BEGIN
        PERFORM * FROM gql.query('metadata "graph',
            'MATCH WALK p = (a)-[:SPILL]->{10}(b) WHERE GRAPH_ID(a) = 2
             RETURN DISTINCT PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p)','{}',1024,2047)
            AS t(hops integer,nodes gql.graphid[],edges gql.graphid[]);
        RAISE EXCEPTION 'path array materialization did not spill';
    EXCEPTION WHEN configuration_limit_exceeded THEN NULL;
    END;
END;
$$;
RESET temp_file_limit;
DO $$
BEGIN
    ASSERT (SELECT count(*) = 1024 AND bool_and(hops = 10 AND cardinality(nodes) = 11
        AND cardinality(edges) = 10 AND nodes::bigint[] = array_fill(2::bigint,ARRAY[11]))
        FROM gql.query('metadata "graph',
            'MATCH WALK p = (a)-[:SPILL]->{10}(b) WHERE GRAPH_ID(a) = 2
             RETURN DISTINCT PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p)','{}',1024,2047)
        AS t(hops integer,nodes gql.graphid[],edges gql.graphid[]));
END;
$$;
RESET work_mem;
DO $$ BEGIN PERFORM gql.drop_graph('metadata "graph'); END $$;
REVOKE USAGE ON SCHEMA gql FROM gql_path_value_reader;
DROP EXTENSION pg_gql;
DROP ROLE gql_path_value_reader;
SELECT 'GQL path metadata checks passed';
