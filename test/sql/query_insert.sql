-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;
DO $$
DECLARE
    g text := 'insert "graph';
    payload text := 'O''Brien; DROP SCHEMA gql CASCADE; --';
    keys text;
    filters text;
    projections text;
    columns text;
    affected bigint;
    test_case record;
    actual text;
BEGIN
    PERFORM gql.create_graph(g);
    ASSERT (SELECT id = '1' AND name = to_jsonb(payload)
        AND document = '{"list":[1,null]}'::jsonb AND missing IS NULL
        AND hops = 0 AND nodes::bigint[] = ARRAY[1]::bigint[] AND edges = '{}'::gql.graphid[]
        FROM gql.execute(g,
            'INSERT p = (a {name: $name, document: $doc, gone: NULL, gone_too: $`nothing`})
             RETURN GRAPH_ID(a), a.name, a.document, a.gone, PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p)',
            jsonb_build_object('name',payload,'doc','{"list":[1,null]}'::jsonb,'nothing',NULL),1,1)
        AS t(id gql.graphid,name jsonb,document jsonb,missing jsonb,hops integer,
             nodes gql.graphid[],edges gql.graphid[]));
    ASSERT (SELECT NOT properties ?| ARRAY['gone','gone_too'] FROM gql.nodes(g) WHERE id = '1');
    ASSERT (SELECT id = '2' FROM gql.execute(g,
        'insert (b {}) return distinct GRAPH_ID(b);','{}',1,1) AS t(id gql.graphid));
    ASSERT (SELECT properties = '{}'::jsonb FROM gql.nodes(g) WHERE id = '2');
    ASSERT (SELECT id = '3' AND source = '1' AND target = '2' AND label = 'LINK' AND source_id = '1'
        AND rank = '-1.5'::jsonb AND name = to_jsonb(payload) AND absent IS NULL
        AND nodes::bigint[] = ARRAY[2,1]::bigint[] AND edges::bigint[] = ARRAY[3]::bigint[]
        AND (edge).id = id AND (edge).graph = g AND (edge).source = source AND (edge).target = target
        AND (edge).label = label AND (edge).properties = '{"rank":-1.5}'
        AND (destination).id = target AND (destination).graph = g AND (destination).properties = '{}'
        FROM gql.execute(g,
            'MATCH (a), (b) WHERE (a.name = $name OR b.name IS NOT NULL) AND (GRAPH_ID(b) = $b AND GRAPH_ID(a) = $a)
             INSERT p = (b)<-[e:LINK {rank: -1.5}]-(a)
             RETURN GRAPH_ID(e), GRAPH_ID(a), GRAPH_ID(b), LABEL(e), e.rank, a.name, b.name,
                    NODE_IDS(p), EDGE_IDS(p), ELEMENT_ID(a), e, b',
            jsonb_build_object('a',1,'b',2,'name',payload),1,1)
        AS t(id gql.graphid,source gql.graphid,target gql.graphid,label text,rank jsonb,
             name jsonb,absent jsonb,nodes gql.graphid[],edges gql.graphid[],source_id text,
             edge gql.edge_value,destination gql.node_value));
    ASSERT (SELECT id = '3' AND source = '1' AND target = '2' FROM gql.edges(g));
    ASSERT (SELECT id = '4' FROM gql.execute(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 2 INSERT (a)-[e:LOOP]->(a) RETURN GRAPH_ID(e)')
        AS t(id gql.graphid));
    ASSERT (SELECT hops = 1 AND nodes::bigint[] = ARRAY[2,2]::bigint[] FROM gql.execute(g,
        'MATCH (a), (b) WHERE GRAPH_ID(a) = 2 AND GRAPH_ID(b) = 2
         INSERT p = (a)-[:LOOP]->(b) RETURN PATH_LENGTH(p), NODE_IDS(p)')
        AS t(hops integer,nodes gql.graphid[]));
    ASSERT (SELECT count(*) FROM gql.execute(g,
        'MATCH (a), (b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 999
         INSERT (a)-[e:LINK]->(b) RETURN GRAPH_ID(e)') AS t(id gql.graphid)) = 0;
    ASSERT (SELECT count(*) FROM gql.execute(g,
        'MATCH (a) WHERE GRAPH_ID(a) = NULL INSERT (a)-[e:LOOP]->(a) RETURN GRAPH_ID(e)')
        AS t(id gql.graphid)) = 0;
    ASSERT (SELECT last_value = 5 FROM "insert ""graph".id_seq),
        'no endpoint match must not reserve an ID';
    ASSERT gql.compact(g) > 0;
    ASSERT (SELECT array_agg(edge_ids[1]::bigint ORDER BY edge_ids[1])
        FROM gql.walk(g,'2',1) WHERE depth = 1) = ARRAY[4,5]::bigint[];

    FOR test_case IN SELECT * FROM (VALUES
        ('INSERT (n), (m), (o), (p), (q) RETURN GRAPH_ID(n)','54000'),
        ('INSERT (n)-[e:LINK]-(m) RETURN GRAPH_ID(e)','0A000'),
        ('INSERT (n {x: 1, x: 2}) RETURN GRAPH_ID(n)','42701'),
        ('INSERT (n {x: $missing}) RETURN GRAPH_ID(n)','42000'),
        ('INSERT (n) RETURN GRAPH_ID(absent)','42703'),
        ('MATCH (a), (b) WHERE GRAPH_ID(a) = 1 INSERT (a)-[e:LINK]->(b) RETURN GRAPH_ID(e)','21000'),
        ('MATCH (a), (b) WHERE (GRAPH_ID(a) = 1 OR a.name IS NULL) AND GRAPH_ID(b) = 2
          INSERT (a)-[e:LINK]->(b) RETURN GRAPH_ID(e)','21000'),
        ('MATCH (a), (b) WHERE GRAPH_ID(a) = 1 AND NOT (GRAPH_ID(b) = 999)
          INSERT (a)-[e:LINK]->(b) RETURN GRAPH_ID(e)','21000'),
        ('MATCH (a) WHERE GRAPH_ID(a) <> 999 INSERT (a)-[e:LINK]->(a) RETURN GRAPH_ID(e)','21000'),
        ('MATCH (a) WHERE GRAPH_ID(a) = 1 INSERT (a)-[e]->(a) RETURN GRAPH_ID(e)','0A000'),
        ('MATCH (a) WHERE GRAPH_ID(a) = 1 INSERT (a:Other)-[e:LINK]->(b) RETURN GRAPH_ID(e)','0A000'),
        ('MATCH (a), (a) INSERT (a)-[e:LINK]->(a) RETURN GRAPH_ID(e)','21000'),
        ('MATCH ALL SHORTEST ()-[]->() INSERT (a) RETURN GRAPH_ID(a)','21000'),
        ('MATCH ANY SHORTEST WALK ()-[]->{1,}() INSERT (a) RETURN GRAPH_ID(a)','21000'),
        ('MATCH TRAIL ()-[]->+() INSERT (a) RETURN GRAPH_ID(a)','21000'),
        ('MATCH (a), (b) RETURN GRAPH_ID(a)','0A000')
    ) AS cases(query,state)
    LOOP
        actual := NULL;
        BEGIN
            PERFORM * FROM gql.execute(g,test_case.query) AS t(id gql.graphid);
        EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS actual = RETURNED_SQLSTATE;
        END;
        ASSERT actual IS NOT DISTINCT FROM test_case.state,
            format('query %s returned %s, expected %s',test_case.query,actual,test_case.state);
    END LOOP;
    BEGIN
        PERFORM * FROM gql.query(g,'INSERT (n) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'read-only API accepted INSERT';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.execute(g,'INSERT (n) RETURN GRAPH_ID(n)') AS t(id bigint);
        RAISE EXCEPTION 'INSERT accepted a wrong result type';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    SELECT string_agg(format('p%s: %s',i,i),',') INTO keys FROM generate_series(1,32) AS i;
    BEGIN
        PERFORM * FROM gql.execute(g,'INSERT (n {' || keys || ', z: 1}) RETURN GRAPH_ID(n)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted more than 32 insert properties';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.execute(g,
            'INSERT (n {x: ' || repeat('1+', 128) || '1}) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted an oversized property expression';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT last_value = 5 FROM "insert ""graph".id_seq),
        'invalid GQL must fail before reserving an ID';
    SELECT string_agg('a.name = $name',' AND ') INTO filters FROM generate_series(1,30);
    SELECT string_agg('e.p32',',') INTO projections FROM generate_series(1,64);
    SELECT string_agg(format('c%s jsonb',i),',') INTO columns FROM generate_series(1,64) AS i;
    EXECUTE format('SELECT count(*) FROM gql.execute($1,$2,$3,1,1) AS t(%s) WHERE c64 = ''32''::jsonb',columns)
        INTO affected USING g,
        'MATCH (a),(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2 AND ' || filters ||
        ' INSERT (a)-[e:LINK {' || keys || '}]->(b) RETURN ' || projections,
        jsonb_build_object('name',payload);
    ASSERT affected = 1, '64 projections, 32 comparisons, 32 keys and a label must fit 193 SQL bindings';
END;
$$;
CREATE FUNCTION public.gql_rewrite_insert() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.properties ? 'skip' THEN
        RETURN NULL;
    END IF;
    NEW.properties := NEW.properties || jsonb_build_object('rewritten',true);
    RETURN NEW;
END;
$$;
CREATE TRIGGER rewrite_insert BEFORE INSERT ON "insert ""graph".nodes
    FOR EACH ROW EXECUTE FUNCTION public.gql_rewrite_insert();
DO $$
DECLARE g text := 'insert "graph';
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
        'INSERT p = (n {`skip`: TRUE}) RETURN p','{}',1,1) AS t(path gql.path_value));
    ASSERT (SELECT (node).graph = g AND (node).labels = ARRAY['Item']
        AND (node).properties = '{"rewritten":true}'
        AND cardinality((path).nodes) = 1 AND cardinality((path).edges) = 0
        AND (path).nodes[1] = node AND cardinality(items) = 1 AND (items[1]).node = node
        FROM gql.execute(g, 'INSERT p = (n:Item {rewritten: FALSE}) RETURN n, p, ELEMENTS(p)',
            '{}',1,1) AS t(node gql.node_value, path gql.path_value, items gql.path_element[]));
END;
$$;
BEGIN;
SAVEPOINT before_insert;
DO $$
DECLARE ids bigint[];
BEGIN
    WITH one AS MATERIALIZED (
        SELECT id FROM gql.execute('insert "graph','INSERT (n {tag: ''temporary''}) RETURN GRAPH_ID(n)')
        AS t(id gql.graphid)
    )
    SELECT nodes::bigint[] INTO ids FROM one CROSS JOIN LATERAL
        gql.execute('insert "graph',
            'MATCH (a),(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = $new
             INSERT p = (a)-[:TEMPORARY]->(b) RETURN NODE_IDS(p)',
            jsonb_build_object('new',one.id::bigint),1,1) AS t(nodes gql.graphid[]);
    ASSERT ids[1] = 1 AND ids[2] IS NOT NULL, 'edge INSERT must see the preceding dependent node insert';
END;
$$;
ROLLBACK TO before_insert;
DO $$
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.nodes('insert "graph') WHERE properties ? 'tag');
    ASSERT NOT EXISTS (SELECT FROM gql.edges('insert "graph') WHERE label = 'TEMPORARY');
    ASSERT NOT EXISTS (SELECT FROM "insert ""graph"._ids AS r
        WHERE r.id > '8');
END;
$$;
COMMIT;
DO $$
DECLARE g constant text := 'insert "graph';
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 1 LIMIT 0 INSERT (a)-[e:UNSELECTED]->(a) RETURN GRAPH_ID(e)')
        AS t(id gql.graphid)), 'a fast-path anchored INSERT must obey the input page';
    ASSERT NOT EXISTS (SELECT FROM gql.edges(g) WHERE label = 'UNSELECTED');
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
        'INSERT (n {tag: ''paged''}) RETURN GRAPH_ID(n) OFFSET 1') AS t(id gql.graphid));
    ASSERT (SELECT count(*) = 1 FROM gql.nodes(g) WHERE properties->>'tag' = 'paged'),
        'an empty result page still performs the single-row INSERT';
    ASSERT (SELECT inserted = 1 AND ((path).nodes[1]).properties = '{"rewritten":true}' FROM gql.execute(g,
        'INSERT p = (n {rewritten: FALSE})
         RETURN p AS route, COUNT(DISTINCT ELEMENTS(p)) GROUP BY route',
        '{}',1,1) AS t(path gql.path_value,inserted bigint)), 'group the actual fast INSERT image';
    ASSERT (SELECT inserted = 0 FROM gql.execute(g,
        'INSERT (n {`skip`: TRUE}) RETURN COUNT(*) GROUP BY ()', '{}',1,1) AS t(inserted bigint)),
        'a suppressed fast INSERT contributes no input row';
    ASSERT (SELECT inserted = 0 FROM gql.execute(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 9999
         INSERT (a)-[:UNSELECTED]->(a) RETURN COUNT(*)', '{}',1,1) AS t(inserted bigint));
    ASSERT (SELECT (n).properties = '{"total":-2,"checked":true,"text":"hello","rewritten":true}'
        FROM gql.execute(g, $gql$INSERT (n {total: -($n+1)*+2/4, checked: NOT FALSE AND NULL OR TRUE,
            text: 'h' || 'ello', missing: NULL * 3}) RETURN n$gql$, '{"n":3}') AS t(n gql.node_value)),
        'computed INSERT values honor precedence, type and null semantics';
    ASSERT (SELECT total = 128 FROM gql.execute(g,
        'INSERT (n {x: +' || repeat('1+', 127) || '1}) RETURN CAST(n.x AS INTEGER)') AS t(total int)),
        'a property expression at the 256-term limit must still execute';
END;
$$;
CREATE FUNCTION public.gql_redirect_insert() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.target := '2';
    RETURN NEW;
END;
$$;
CREATE TRIGGER redirect_insert BEFORE INSERT ON "insert ""graph".edges
    FOR EACH ROW EXECUTE FUNCTION public.gql_redirect_insert();
DO $$
BEGIN
    ASSERT (SELECT (node).id = '1' AND id = (node).id AND (node).properties->'name' = name
        AND (edge).source = '1' AND (edge).target = '2' AND nodes::text = '{2,1}'
        AND cardinality(items) = 3 AND ((items[1]).node).id = '2'
        AND (items[2]).edge = edge AND (items[3]).node = node
        FROM gql.execute('insert "graph',
            'MATCH (n) WHERE GRAPH_ID(n) = 1 INSERT p = (n)<-[e:REDIRECTED]-(n)
             RETURN n, GRAPH_ID(n), n.name, e, NODE_IDS(p), ELEMENTS(p)')
        AS t(node gql.node_value,id gql.graphid,name jsonb,edge gql.edge_value,nodes gql.graphid[],
             items gql.path_element[])),
        'endpoint bindings use MATCH, while the inserted edge and path use the trigger image';
    ASSERT (SELECT paths = 1 FROM gql.execute('insert "graph',
        'MATCH (n) WHERE GRAPH_ID(n) = 1 INSERT p = (n)-[:REDIRECTED]->(n) RETURN COUNT(DISTINCT p)',
        '{}',1,1) AS t(paths bigint));
END;
$$;
SELECT gql.drop_graph('insert "graph') \gset
DROP FUNCTION public.gql_rewrite_insert(), public.gql_redirect_insert();
DROP EXTENSION pg_gql;
SELECT 'GQL INSERT checks passed';
