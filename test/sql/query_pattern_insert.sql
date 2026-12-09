-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;
SELECT gql.execute_ddl('CREATE GRAPH patterns {
    (:Item {name :: STRING NOT NULL}), ()-[:LINK {weight :: INTEGER}]->()
}') \gset

DO $$
DECLARE
    pattern constant text :=
        'MATCH (a:Item), (b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = $`right`
         INSERT p = (a)-[x IS LINK {weight: 1}]->(n IS Item {name: $name})<-[y:LINK]-(b),
             q = (n)-[:LINK {weight: 3}]->(n), (m:Item {name: ''spare''})
         RETURN NODE_IDS(p), EDGE_IDS(p), EDGE_IDS(q), PATH_LENGTH(p), a.name, n.name,
                LABELS(m), LABEL(x), y.weight, p, ELEMENTS(q)';
    params constant jsonb := '{"right":2,"name":"new"}';
    r record;
    actual jsonb;
BEGIN
    ASSERT to_regclass('patterns._edge_type_keys') IS NULL;
    PERFORM * FROM gql.execute('patterns',
        'INSERT (a:Item {name: ''left''}), (b:Item {name: ''right''}) RETURN GRAPH_ID(a)',
        '{}', 1, 2) AS t(id gql.graphid);
    BEGIN
        PERFORM * FROM gql.execute('patterns', pattern, params, 1, 4)
        AS t(ns gql.graphid[], es gql.graphid[], loop_ids gql.graphid[], hops int, a jsonb,
             n jsonb, labels text[], label text, missing jsonb, path gql.path_value, loop_items gql.path_element[]);
        RAISE EXCEPTION 'five-element pattern passed max_mutations = 4';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.execute('patterns', pattern, '{"right":999,"name":"never"}', 1, 1)
        AS t(ns gql.graphid[], es gql.graphid[], loop_ids gql.graphid[], hops int, a jsonb,
             n jsonb, labels text[], label text, missing jsonb, path gql.path_value, loop_items gql.path_element[]));
    ASSERT (SELECT last_value = 2 FROM patterns.id_seq);
    SELECT * INTO STRICT r FROM gql.execute('patterns', pattern, params, 1, 5)
        AS t(ns gql.graphid[], es gql.graphid[], loop_ids gql.graphid[], hops int, a jsonb,
             n jsonb, labels text[], label text, missing jsonb, path gql.path_value, loop_items gql.path_element[]);
    ASSERT r.ns::bigint[] = ARRAY[1,3,2]::bigint[] AND
           r.es::bigint[] = ARRAY[5,6]::bigint[] AND r.loop_ids::bigint[] = ARRAY[7]::bigint[] AND
           r.hops = 2 AND r.a = '"left"'::jsonb AND r.n = '"new"'::jsonb AND
           r.labels = ARRAY['Item'] AND r.label = 'LINK' AND r.missing IS NULL;
    ASSERT ((r.path).nodes[1]).properties->'name' = r.a AND ((r.path).nodes[2]).properties->'name' = r.n
           AND ((r.path).nodes[3]).id = '2' AND ((r.path).edges[1]).properties = '{"weight":1}'
           AND ((r.path).edges[2]).source = '2' AND ((r.path).edges[2]).target = '3'
           AND cardinality(r.loop_items) = 3 AND (r.loop_items[1]).node = (r.path).nodes[2]
           AND (r.loop_items[3]).node = (r.loop_items[1]).node
           AND ((r.loop_items[2]).edge).properties = '{"weight":3}';
    SELECT jsonb_agg(jsonb_build_array(a.properties->>'name', b.properties->>'name', e.properties->'weight')
                     ORDER BY e.id)
    INTO actual FROM patterns.edges e JOIN patterns.nodes a ON a.id = e.source
         JOIN patterns.nodes b ON b.id = e.target;
    ASSERT actual = '[["left","new",1],["right","new",null],["new","new",3]]';

    BEGIN
        PERFORM * FROM gql.execute('patterns',
            'INSERT p = (a:Item {name: ''first''})-[:LINK]->(b:Item {name: ''second''})
             -[:LINK {weight: ''bad''}]->(a) RETURN GRAPH_ID(a)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'a later edge escaped the graph type';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    ASSERT (SELECT count(*) FROM patterns.nodes) = 4;
    ASSERT (SELECT count(*) FROM patterns.edges) = 3;
    ASSERT (SELECT count(*) FROM patterns._ids) = 7;

    BEGIN
        PERFORM * FROM gql.execute('patterns',
            'MATCH (a) WHERE GRAPH_ID(a) = 1 AND n.name IS NULL
             INSERT (a)-[:LINK]->(n:Item {name: ''new''}) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'an INSERT binding was visible to MATCH WHERE';
    EXCEPTION WHEN undefined_column THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.execute('patterns',
            'INSERT (a:Item)-[e:LINK]->(b:Item)-[e:LINK]->(a) RETURN GRAPH_ID(a)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'reuse of an INSERT edge variable was accepted';
    EXCEPTION WHEN duplicate_alias THEN NULL;
    END;
END;
$$;

CREATE FUNCTION public.pattern_insert_trigger() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.properties->>'name' = 'skip' THEN RETURN NULL; END IF;
    NEW.properties := jsonb_build_object('name', upper(NEW.properties->>'name'));
    RETURN NEW;
END;
$$;
CREATE TRIGGER pattern_insert_trigger BEFORE INSERT ON patterns.nodes
    FOR EACH ROW EXECUTE FUNCTION public.pattern_insert_trigger();
DO $$
BEGIN
    ASSERT (SELECT (node).labels = ARRAY['Item'] AND (node).properties = '{"name":"REWRITTEN"}'
            AND name = 'REWRITTEN' AND inserted = 1 FROM gql.execute('patterns',
        'INSERT p = (n:Item {name: ''rewritten''})-[:LINK]->(n)
         RETURN n AS changed, MIN(CAST(n.name AS STRING)), COUNT(*) GROUP BY changed',
        '{}', 1, 2) AS t(node gql.node_value,name text,inserted bigint));
    BEGIN
        PERFORM * FROM gql.execute('patterns',
            'INSERT (a:Item {name: ''first''})-[:LINK]->(b:Item {name: ''skip''}) RETURN GRAPH_ID(a)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'trigger suppression left a partial pattern';
    EXCEPTION WHEN triggered_data_change_violation THEN NULL;
    END;
    ASSERT (SELECT count(*) FROM patterns._ids) = 9;
END;
$$;
DO $$
DECLARE
    node constant text := '(:Item {name: ''limit''})';
    hop constant text := '-[:LINK]->';
    pair constant text := node || hop || node || hop || node;
    stmt constant text := 'INSERT p = ' || repeat(pair || ', ', 3) || pair;
BEGIN
    BEGIN
        PERFORM * FROM gql.execute('patterns', stmt || hop || node || ' RETURN PATH_LENGTH(p)')
            AS t(hops int);
        RAISE EXCEPTION 'a ninth directed term passed the pattern limit';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT cardinality((path).nodes) = 3 AND cardinality((path).edges) = 2
        AND ((path).nodes[2]).properties = '{"name":"LIMIT"}'
        FROM gql.execute('patterns', stmt || ' RETURN p', '{}', 1, 20) AS t(path gql.path_value));
    ASSERT (SELECT count(*) FROM patterns._ids) = 29;
END;
$$;
CREATE FUNCTION public.pattern_redirect_edge() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.target := NEW.source;
    RETURN NEW;
END;
$$;
CREATE TRIGGER pattern_redirect_edge BEFORE INSERT ON patterns.edges
    FOR EACH ROW EXECUTE FUNCTION public.pattern_redirect_edge();
DO $$
BEGIN
    BEGIN
        PERFORM * FROM gql.execute('patterns',
            'INSERT p = (a:Item {name: ''a''})-[:LINK]->(b:Item {name: ''b''}) RETURN p')
            AS t(path gql.path_value);
        RAISE EXCEPTION 'a rewritten endpoint disconnected the INSERT path';
    EXCEPTION WHEN triggered_data_change_violation THEN NULL;
    END;
    ASSERT (SELECT count(*) FROM patterns._ids) = 29;
END;
$$;
DROP TRIGGER pattern_redirect_edge ON patterns.edges;
DO $$
DECLARE
    before_id bigint := currval('patterns.id_seq');
    statement constant text :=
        'MATCH (a:Item WHERE a.name = $`left`), (b:Item)
         WHERE b.name = $`right` OR b.name = $other
         INSERT p = (a)-[:LINK]->(n:Item {name: ''filtered''})-[:LINK]->(b)
         RETURN DISTINCT PATH_LENGTH(p), a.name, b.name, n.name';
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.execute('patterns', statement,
        '{"left":"left","right":"absent","other":"missing"}', 1, 1)
        AS t(hops int, a jsonb, b jsonb, n jsonb));
    BEGIN
        PERFORM * FROM gql.execute('patterns', replace(statement, ', a.name, b.name, n.name', ''),
            '{"left":"left","right":"right","other":"new"}', 1, 1)
            AS t(hops int);
        RAISE EXCEPTION 'a second MATCH binding did not stop INSERT before RETURN DISTINCT';
    EXCEPTION WHEN cardinality_violation THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.execute('patterns', statement,
            '{"left":"left","right":"right","other":null}', 1, 2)
            AS t(hops int, a jsonb, b jsonb, n jsonb);
        RAISE EXCEPTION 'a filtered three-element pattern exceeded max_mutations = 2';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT currval('patterns.id_seq') = before_id;
    ASSERT (SELECT hops = 2 AND a = '"left"' AND b = '"right"' AND n = '"FILTERED"'
        FROM gql.execute('patterns', statement, '{"left":"left","right":"right","other":null}', 1, 3)
        AS t(hops int, a jsonb, b jsonb, n jsonb));
    ASSERT (SELECT nodes::bigint[] = ARRAY[2,2]::bigint[]
               AND (ns[1]).id = '2' AND cardinality(ns) = 1
        FROM gql.execute('patterns',
            'MATCH q = (a:Item) WHERE a.name = ''right'' AND NOT (GRAPH_ID(a) = 1) AND q = q
             INSERT p = (a)-[:LINK]->(a) RETURN NODE_IDS(p), NODES(q)', '{}', 1, 1)
        AS t(nodes gql.graphid[], ns gql.node_value[]));
    ASSERT (SELECT count(*) FROM patterns._ids) = 33;
END;
$$;
DO $$
DECLARE
    before_id bigint := currval('patterns.id_seq');
    statement constant text :=
        'MATCH witness = (dst:Item)-[x:LINK WHERE x.weight = $weight]-(middle:Item),
               tail = (middle)<-[:LINK]-(src:Item)
         WHERE GRAPH_ID(dst) = 1 AND PATH_LENGTH(witness) = 1 AND EDGE_IDS(tail) = $tail
         INSERT fresh = (src)-[extra:LINK {weight: 99}]->(dst)
         RETURN NODE_IDS(witness), EDGE_IDS(tail), LABEL(x), x.weight, src.name,
                NODE_IDS(fresh), LABELS(middle), extra.weight';
    test_case record;
    state text;
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.execute('patterns', statement, '{"weight":999,"tail":[6]}', 1, 1)
        AS t(witness gql.graphid[], tail gql.graphid[], label text, old_weight jsonb, src jsonb,
             fresh gql.graphid[], middle_labels text[], new_weight jsonb));
    ASSERT currval('patterns.id_seq') = before_id;
    ASSERT (SELECT witness::bigint[] = ARRAY[1,3]::bigint[] AND tail::bigint[] = ARRAY[6]::bigint[]
            AND label = 'LINK' AND old_weight = '1' AND src = '"right"'
            AND fresh::bigint[] = ARRAY[2,1]::bigint[] AND middle_labels = ARRAY['Item']
            AND new_weight = '99'
        FROM gql.execute('patterns', statement, '{"weight":1,"tail":[6]}', 1, 1)
        AS t(witness gql.graphid[], tail gql.graphid[], label text, old_weight jsonb, src jsonb,
             fresh gql.graphid[], middle_labels text[], new_weight jsonb));

    PERFORM gql.create_edge('patterns', '1', '3', 'LINK');
    before_id := currval('patterns.id_seq');
    FOR test_case IN SELECT * FROM (VALUES
        ('MATCH (a)-[:LINK]->(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3
          INSERT (a)-[:LINK]->(b) RETURN DISTINCT GRAPH_ID(a)', '21000'),
        ('MATCH (a)-[]->(b), (c) INSERT (a)-[:LINK]->(c) RETURN GRAPH_ID(a)', '21000'),
        ('MATCH (a)-[]->(b)-[]->(c)
          INSERT (a)-[:LINK]->(b)-[:LINK]->(c) RETURN GRAPH_ID(a)', '21000'),
        ('MATCH (a)-[]->(b) ORDER BY COUNT(*)
          INSERT (a)-[:LINK]->(b) RETURN GRAPH_ID(a)', '0A000'),
        ('INSERT (a)- /* split */ [:LINK]->(b) RETURN GRAPH_ID(a)', '42601'),
        ('INSERT (a)<-[:LINK] -(b) RETURN GRAPH_ID(a)', '42601'),
        ('INSERT (a)<-[:LINK]->() RETURN GRAPH_ID(a)', '0A000'),
        ('MATCH p = (a)-[]->(b) INSERT p = (a)-[:LINK]->(b) RETURN GRAPH_ID(a)', '42712'),
        ('MATCH (a)-[e]->(b) INSERT (a)-[e:LINK]->(b) RETURN GRAPH_ID(a)', '42712'),
        ('MATCH (a)-[]->(b) WHERE PATH_LENGTH(p) = 1
          INSERT p = (a)-[:LINK]->(b) RETURN GRAPH_ID(a)', '42703')
    ) AS cases(statement, expected)
    LOOP
        state := NULL;
        BEGIN
            PERFORM * FROM gql.execute('patterns', test_case.statement) AS t(id gql.graphid);
        EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE;
        END;
        ASSERT state IS NOT DISTINCT FROM test_case.expected,
            format('query %s returned %s, expected %s', test_case.statement, state, test_case.expected);
    END LOOP;
    ASSERT currval('patterns.id_seq') = before_id;
END;
$$;
DO $$
DECLARE
    node constant text := '(:Item {name: ''limit''})';
    pair constant text := node || '-[:LINK]->' || node || '-[:LINK]->' || node;
    nids bigint := (SELECT count(*) FROM patterns._ids);
    terms text;
BEGIN
    SELECT string_agg(format('-[m%s:LINK WHERE GRAPH_ID(m%s) = 7]->()', i, i), '' ORDER BY i)
        INTO terms FROM generate_series(1,8) AS t(i);
    ASSERT (SELECT witness::bigint[] = array_fill(7::bigint, ARRAY[8]) AND hops = 2
        FROM gql.execute('patterns', 'MATCH matched = ()' || terms ||
            ' INSERT fresh = ' || repeat(pair || ', ', 3) || pair ||
            ' RETURN EDGE_IDS(matched), PATH_LENGTH(fresh)', '{}', 1, 20)
            AS t(witness gql.graphid[], hops int));
    ASSERT (SELECT count(*) FROM patterns._ids) = nids + 20;
END;
$$;
SELECT gql.execute_ddl('DROP GRAPH patterns') \gset
DROP FUNCTION public.pattern_insert_trigger(), public.pattern_redirect_edge();
DO $$
DECLARE
    g constant text := 'batch_patterns';
    pattern constant text :=
        'MATCH (a)-[w:SEED]->(b) WHERE GRAPH_ID(a) = 1
         INSERT fresh = (a)-[:SEED]->(n {tag: ''new''})-[:NEW]->(b)';
    test_case record;
    before_id bigint;
    r record;
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g) FROM generate_series(1,3);
    PERFORM gql.create_edge(g, '1', '2', 'SEED', '{"tag":"first"}');
    PERFORM gql.create_edge(g, '1', '2', 'SEED', '{"tag":"parallel"}');
    PERFORM gql.create_edge(g, '1', '3', 'SEED', '{"tag":"other"}');
    before_id := currval('batch_patterns.id_seq');

    ASSERT NOT EXISTS (SELECT FROM gql.execute(g, replace(pattern, '= 1', '= 999') ||
        ' RETURN GRAPH_ID(n)', '{}', 1, 1, 2) AS t(id gql.graphid));
    BEGIN
        PERFORM * FROM gql.execute(g, pattern || ' RETURN GRAPH_ID(n)', '{}', 3, 9, 1)
            AS t(id gql.graphid);
        RAISE EXCEPTION 'a bound of one accepted multiple bindings';
    EXCEPTION WHEN cardinality_violation THEN NULL;
    END;
    FOR test_case IN SELECT * FROM (VALUES
        (3, 9, 2, ' LIMIT 0', 'max_bindings (2)'),
        (3, 8, 3, ' LIMIT 0', 'max_mutations (8)'),
        (1, 9, 3, ' ORDER BY GRAPH_ID(n) OFFSET 1', 'max_rows (1)')
    ) AS cases(row_limit, mutation_limit, binding_limit, page, reported)
    LOOP
        BEGIN
            PERFORM * FROM gql.execute(g, pattern || ' RETURN GRAPH_ID(n)' || test_case.page,
                '{}', test_case.row_limit, test_case.mutation_limit, test_case.binding_limit)
                AS t(id gql.graphid);
            RAISE EXCEPTION 'batch did not enforce %', test_case.reported;
        EXCEPTION WHEN program_limit_exceeded THEN
            ASSERT strpos(SQLERRM, test_case.reported) > 0;
        END;
    END LOOP;
    ASSERT currval('batch_patterns.id_seq') = before_id,
        'input and preflight bounds must fail before ID allocation';

    BEGIN
        PERFORM * FROM gql.execute(g, pattern || ' RETURN DISTINCT GRAPH_ID(b)', '{}', 1, 9, 3)
            AS t(id gql.graphid);
        RAISE EXCEPTION 'batch output exceeded max_rows after DISTINCT';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_rows (1)') > 0;
    END;
    ASSERT currval('batch_patterns.id_seq') = before_id + 9;
    ASSERT (SELECT count(*) FROM batch_patterns._ids) = 6;

    SELECT array_agg(w::bigint ORDER BY w) AS witnesses,
           array_agg(tag ORDER BY w) AS tags,
           count(DISTINCT id) AS new_nodes,
           bool_and(new_tag = '"new"' AND nodes[2] = id) AS images
    INTO r
    FROM gql.execute(g,
         pattern || ' RETURN GRAPH_ID(w), w.tag, GRAPH_ID(n), n.tag, NODE_IDS(fresh)',
         '{}', 3, 9, 3)
         AS t(w gql.graphid, tag jsonb, id gql.graphid, new_tag jsonb, nodes gql.graphid[]);
    ASSERT r.witnesses = ARRAY[4,5,6]::bigint[] AND
           r.tags = ARRAY['"first"','"parallel"','"other"']::jsonb[] AND r.new_nodes = 3 AND r.images;
    ASSERT (SELECT count(*) FROM batch_patterns.edges WHERE label = 'SEED') = 6;

    ASSERT (SELECT array_agg(label) = ARRAY['LOOP'] FROM gql.execute(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 2 OR GRAPH_ID(a) = 3
         INSERT (a)-[e:LOOP]->(a) RETURN DISTINCT LABEL(e)', '{}', 1, 2, 2) AS t(label text));
    ASSERT (SELECT count(*) FROM batch_patterns.edges WHERE label = 'LOOP') = 2;
    ASSERT (SELECT count(*) FROM batch_patterns._ids) = 17;
    ASSERT (SELECT src = '2' FROM gql.execute(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 2 OR GRAPH_ID(a) = 3
         INSERT (a)-[:PAGED]->(a) RETURN GRAPH_ID(a) AS src ORDER BY src DESC OFFSET 1 LIMIT 1',
        '{}', 1, 2, 2) AS t(src gql.graphid));
    ASSERT (SELECT array_agg(source::bigint ORDER BY source) = ARRAY[2,3]::bigint[]
            FROM gql.edges(g) WHERE label = 'PAGED'),
        'paging the returned images must not page the batch bindings';
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 2 OR GRAPH_ID(a) = 3 ORDER BY GRAPH_ID(a) DESC LIMIT 1
         INSERT (a)-[e:INPUT_ONLY]->(a) RETURN GRAPH_ID(e) LIMIT 0', '{}', 1, 1, 1) AS t(id gql.graphid));
    ASSERT (SELECT array_agg(source::bigint) = ARRAY[3]::bigint[] FROM gql.edges(g) WHERE label = 'INPUT_ONLY'),
        'the input page precedes the binding cap, independently of the result page';
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH (a) ORDER BY PATH_LENGTH(p) LIMIT 1 INSERT p = (a)-[e:INVALID]->(a) RETURN GRAPH_ID(e)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'an INSERT path was in scope before INSERT';
    EXCEPTION WHEN undefined_column THEN NULL;
    END;

    BEGIN
        PERFORM * FROM gql.execute(g, 'MATCH (a) SET a.tag = TRUE RETURN GRAPH_ID(a)',
            '{}', 1, 1, 2) AS t(id gql.graphid);
        RAISE EXCEPTION 'six-argument execution accepted SET';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.execute(g, 'INSERT (a) RETURN GRAPH_ID(a)', '{}', 1, 1, 257)
            AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted an out-of-range binding bound';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    PERFORM gql.create_node(g, '{"boundary":true}') FROM generate_series(1,256);
    ASSERT (SELECT count(DISTINCT id) = 256 FROM gql.execute(g,
        'MATCH (a WHERE a.boundary = TRUE)
         INSERT (a)-[:BOUNDARY]->(a) RETURN GRAPH_ID(a)', '{}', 256, 256, p_max_bindings => 256)
        AS t(id gql.graphid));
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE
    g constant text := 'property_copies';
    pattern constant text :=
        'MATCH (a)-[w:WITNESS]->(b)
         INSERT (a)-[e:COPIED {rank: w.rank}]->(n:`Copy` {
             name: a.name, doc: a.doc, absent: a.missing, nulled: a.nil,
             extra: $extra, omitted: $`null`, active: TRUE
         }), (:Empty {omitted: w.missing})
         RETURN n.name, e.rank';
    params constant jsonb := '{"extra":[false,null],"null":null}';
    before_id bigint;
    payload text;
    statement text;
BEGIN
    SELECT string_agg(md5(i::text), '' ORDER BY i) INTO payload FROM generate_series(1, 128) AS i;
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g, '{"name":"one","doc":{"key":null,"list":[1,null]},"nil":null}');
    PERFORM gql.create_node(g, jsonb_build_object('name', 'two', 'doc', '[2,null]'::jsonb, 'payload', payload));
    PERFORM gql.create_node(g);
    PERFORM gql.create_edge(g, '1', '3', 'WITNESS', '{"rank":17.0}');
    PERFORM gql.create_edge(g, '2', '3', 'WITNESS', '{"rank":"bad"}');
    before_id := currval('property_copies.id_seq');

    FOREACH statement IN ARRAY ARRAY[
        'INSERT (n {`value`: CAST(n.name AS STRING)}) RETURN GRAPH_ID(n)',
        'MATCH (a) INSERT (a)-[:COPIED {`value`: n.name}]->(n) RETURN GRAPH_ID(n)',
        'MATCH p = (a)-[]->(b) INSERT (n {`value`: p.name}) RETURN GRAPH_ID(n)'
    ]
    LOOP
        BEGIN
            PERFORM * FROM gql.execute(g, statement) AS t(id gql.graphid);
            RAISE EXCEPTION 'a non-MATCH entity was in scope: %', statement;
        EXCEPTION WHEN undefined_column THEN NULL;
        END;
    END LOOP;
    ASSERT currval('property_copies.id_seq') = before_id;

    ALTER TABLE property_copies.edges ADD CHECK
        (label <> 'STRICT_RANK' OR gql.property_satisfies(properties->'rank', 'integer', true));
    BEGIN
        PERFORM * FROM gql.execute(g, replace(pattern, ':COPIED', ':STRICT_RANK'), params, 2, 6, 2)
            AS t(name jsonb, rank jsonb);
        RAISE EXCEPTION 'a copied value bypassed the destination constraint';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    ASSERT (SELECT count(*) FROM property_copies._ids) = 5;
    BEGIN
        PERFORM FROM gql.execute(g, replace(pattern, 'rank: w.rank', 'rank: CAST(w.rank AS INTEGER)'),
            params, 2, 6, 2) AS t(name jsonb, rank jsonb);
        RAISE EXCEPTION 'batch INSERT accepted a string as an integer';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ASSERT (SELECT count(*) FROM property_copies._ids) = 5
        AND (SELECT count(*) FROM gql.nodes(g)) = 3 AND (SELECT count(*) FROM gql.edges(g)) = 2,
        'a failed cast must roll back all nodes, edges and ID reservations';

    ASSERT (SELECT jsonb_agg(jsonb_build_array(name, rank) ORDER BY name) = '[["one",17],["two","bad"]]'
        FROM gql.execute(g, pattern, params, 2, 6, 2) AS t(name jsonb, rank jsonb));
    ASSERT (SELECT jsonb_agg(properties ORDER BY properties->>'name') =
        '[{"name":"one","doc":{"key":null,"list":[1,null]},"extra":[false,null],"active":true},
          {"name":"two","doc":[2,null],"extra":[false,null],"active":true}]'
        FROM property_copies.nodes WHERE labels = ARRAY['Copy']);
    ASSERT (SELECT count(*) = 2 AND bool_and(properties = '{}')
        FROM property_copies.nodes WHERE labels = ARRAY['Empty']);

    ASSERT (SELECT copied = '"one"' FROM gql.execute(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 1 INSERT (a)-[e:LOOP {copied: a.name}]->(a) RETURN e.copied',
        '{}', 1, 1) AS t(copied jsonb));
    ASSERT (SELECT copied = to_jsonb(payload) FROM gql.execute(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 2 INSERT (n {copied: a.payload}) RETURN n.copied',
        '{}', 1, 1) AS t(copied jsonb));
    ASSERT (SELECT rank::text = '17' FROM gql.execute(g,
        'MATCH (a)-[w:WITNESS]->() WHERE GRAPH_ID(a) = 1
         ORDER BY CAST(w.rank AS INTEGER) LIMIT 1
         INSERT (n:CastCopy {rank: CAST(w.rank AS INTEGER), nil: CAST(a.nil AS STRING),
                            missing: CAST(a.missing AS DECIMAL)}) RETURN n.rank',
        '{}', 1, 1) AS t(rank jsonb));
    ASSERT (SELECT properties = '{"rank":17}' FROM property_copies.nodes WHERE labels = ARRAY['CastCopy']);
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE
    g constant text := 'quantified_insert';
    pattern constant text :=
        'MATCH TRAIL p = (a:`Start`)-[h:STEP WHERE h.active = TRUE]->{2}(b:`Finish`)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3
         INSERT q = (a)-[e:`COPY` {name: CAST(b.name AS STRING)}]->(b)';
    before_id bigint;
    budget int;
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g, '{"active":true}');
    PERFORM gql.create_node(g, '{"name":7}');
    PERFORM gql.create_node(g, '{"name":"finish"}');
    UPDATE quantified_insert.nodes SET labels = ARRAY['Start'] WHERE id = '1';
    UPDATE quantified_insert.nodes SET labels = ARRAY['Finish'] WHERE id = '3';
    PERFORM gql.create_edge(g, '1', '2', 'STEP', '{"active":true}');
    PERFORM gql.create_edge(g, '1', '2', 'STEP', '{"active":true}');
    PERFORM gql.create_edge(g, '2', '3', 'STEP', '{"active":true}');
    PERFORM gql.create_edge(g, '1', '3', 'STEP', '{"active":false}');
    before_id := currval('quantified_insert.id_seq');

    BEGIN
        PERFORM * FROM gql.execute(g, replace(pattern, 'GRAPH_ID(b) = 3', 'GRAPH_ID(b) = 999') ||
            ' RETURN GRAPH_ID(e)', '{}', 2, 2, 2, 4) AS t(id gql.graphid);
        RAISE EXCEPTION 'a zero-result match did not count its prefixes';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (4)') > 0;
    END;
    BEGIN
        PERFORM * FROM gql.execute(g, pattern || ' RETURN DISTINCT GRAPH_ID(b)', '{}', 1, 2, 1, 5)
            AS t(id gql.graphid);
        RAISE EXCEPTION 'parallel paths between the same nodes did not count separately';
    EXCEPTION WHEN cardinality_violation THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.execute(g,
            'MATCH TRAIL p = (a:`Start`)-[h:STEP WHERE h.active = TRUE]->{1,2}(b) WHERE GRAPH_ID(a) = 1
             INSERT (a)-[e:`COPY`]->(b) RETURN GRAPH_ID(e)', '{}', 2, 2, 2, 5)
        AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted more than two bindings within the state budget';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_bindings (2)') > 0;
    END;
    FOREACH budget IN ARRAY ARRAY[NULL::int, 0, 1000001]
    LOOP
        BEGIN
            PERFORM * FROM gql.execute(g, pattern || ' RETURN GRAPH_ID(e)', '{}', 2, 2, 2, budget)
                AS t(id gql.graphid);
            RAISE EXCEPTION 'accepted an invalid state bound';
        EXCEPTION WHEN null_value_not_allowed OR invalid_parameter_value THEN
            ASSERT SQLSTATE = CASE WHEN budget IS NULL THEN '22004' ELSE '22023' END;
        END;
    END LOOP;
    BEGIN
        PERFORM * FROM gql.execute(g, 'INSERT (n) RETURN GRAPH_ID(n)', '{}', 1, 1, 1, 1) AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted an explicit state bound for fixed INSERT';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    ASSERT currval('quantified_insert.id_seq') = before_id;

    ASSERT (SELECT array_agg(edges::bigint[] ORDER BY edges::bigint[]) = ARRAY[[4,6],[5,6]]::bigint[]
        AND bool_and(edges = edge_group AND nodes::bigint[] = ARRAY[1,2,3]::bigint[]
            AND old_hops = 2 AND new_hops = 1 AND name = 'finish' AND labels = ARRAY['Finish'])
        FROM gql.execute(g, pattern ||
            ' RETURN EDGE_IDS(p), h, NODE_IDS(p), PATH_LENGTH(p), PATH_LENGTH(q), CAST(e.name AS STRING), LABELS(b)',
            '{}', 2, 2, 2, p_max_states => 5)
        AS t(edges gql.graphid[], edge_group gql.graphid[], nodes gql.graphid[], old_hops int,
             new_hops int, name text, labels text[]));
    ASSERT (SELECT count(*) = 2 AND bool_and(source = '1' AND target = '3')
        FROM gql.edges(g) WHERE label = 'COPY');
    ASSERT (SELECT hops::text = '{5,6}' FROM gql.execute(g,
        replace(pattern, ' INSERT', ' ORDER BY CAST(b.name AS STRING), h DESC LIMIT $take INSERT') ||
        ' RETURN h', '{"take":1}', 1, 1, 1, 5) AS t(hops gql.graphid[])),
        'a strict input sort key must use qualified paths, not the invalid intermediate node';
    ASSERT (SELECT count(*) = 1 AND bool_and(nodes::bigint[] = ARRAY[1]::bigint[] AND cardinality(hops) = 0
        AND cardinality((path).nodes) = 1 AND ((path).nodes[1]).id = '1' AND cardinality((path).edges) = 0
        AND cardinality(items) = 1 AND ((items[1]).node).id = '1' AND cardinality(members) = 0)
        FROM gql.execute(g,
            'MATCH WALK p = (a)-[h:STEP WHERE PATH_LENGTH(p) = 99]-{0}(a) WHERE GRAPH_ID(a) = 1
             INSERT (a)-[:ZERO]->(a) RETURN NODE_IDS(p), h, p, ELEMENTS(p), GROUP_ELEMENTS(h)')
        AS t(nodes gql.graphid[], hops gql.graphid[], path gql.path_value,
             items gql.path_element[], members gql.edge_value[]));
    ASSERT (WITH prior AS MATERIALIZED (SELECT gql.create_edge(g, '1', '3', 'PRIOR') AS id)
        SELECT count(*) = 1 AND bool_and(matched = ARRAY[prior.id]) FROM prior
        CROSS JOIN LATERAL gql.execute(g,
            'MATCH WALK p = (a)-[:PRIOR]->{1}(b) WHERE GRAPH_ID(a) = $a AND EDGE_IDS(p) = $prior
             INSERT (a)-[:AFTER]->(b) RETURN EDGE_IDS(p)',
            jsonb_build_object('a', 1, 'prior', ARRAY[prior.id::bigint]), 1, 1, 1, 2)
        AS t(matched gql.graphid[])), 'MATCH must see earlier writes in a dependent SQL expression';
    ASSERT ARRAY(SELECT es::text FROM gql.execute(g,
        'MATCH ALL SHORTEST TRAIL p = (a:`Start`)-[h:STEP WHERE h.active = a.active]->{1,2}(b:`Finish`)
         INSERT (a)-[:CORRELATED]->(b) RETURN EDGE_IDS(p)', '{}', 2, 2, 2, 5)
        AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{4,6}', '{5,6}'],
        'staged INSERT must preserve the seed properties and filter hops before shortest selection';
    ASSERT ARRAY(SELECT es::text FROM gql.execute(g,
        'MATCH ALL SHORTEST TRAIL p = (a:`Start`)-[h:STEP WHERE h.active = TRUE AND b.name = ''finish'']->{1,2}(b:`Finish`)
         INSERT (a)-[:DEFERRED]->(b) RETURN EDGE_IDS(p)', '{}', 2, 2, 2, 6)
        AS t(es gql.graphid[]) ORDER BY es) = ARRAY['{4,6}', '{5,6}'],
        'staged INSERT uses the endpoint properties to reject a shortcut before selection';
    ASSERT (SELECT value = '[false]' FROM gql.execute(g,
        'MATCH WALK (a:`Start`)-[h:STEP]->{1}(:`Finish`)
         INSERT (n {`value`: h.active = a.active}) RETURN n.`value`', '{}', 1, 1, 1, 4)
        AS t(value jsonb)), 'staged INSERT can broadcast a MATCH singleton into a group expression';
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE
    g constant text := 'segmented_insert';
    splits constant text :=
        'MATCH WALK p = (:`Start`)-[:STEP]->{0,1}()-[:STEP]->{0,1}(z) WHERE GRAPH_ID(z) = 2';
    grouped constant text :=
        'MATCH WALK p = (:`Start`)-[head:STEP]->{0,1}()-[tail:STEP]->{0,1}(z) WHERE GRAPH_ID(z) = 2';
    before_id bigint;
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM * FROM gql.execute(g, 'INSERT (a:`Start`), (:Pivot {name: ''middle''}), (), ()
        RETURN GRAPH_ID(a)', '{}', 1, 4) AS t(id gql.graphid);
    PERFORM gql.create_edge(g, '1', '2', 'STEP', '{"rank":7}');
    PERFORM gql.create_edge(g, '2', '3', 'STEP');
    PERFORM gql.create_edge(g, '3', '4', 'STEP');
    before_id := currval('segmented_insert.id_seq');

    BEGIN
        PERFORM * FROM gql.execute(g, replace(splits, '= 2', '= 999') ||
            ' INSERT (n) RETURN GRAPH_ID(n)', '{}', 1, 1, 1, 9) AS t(id gql.graphid);
        RAISE EXCEPTION 'a zero-result segmented match did not count every traversal state';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (9)') > 0;
    END;
    BEGIN
        PERFORM * FROM gql.execute(g, replace(splits, '}()-', '}(m)-') ||
            ' INSERT (n) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'different named boundaries must remain separate bindings';
    EXCEPTION WHEN cardinality_violation THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.execute(g, grouped ||
            ' INSERT (n {`value`: ELEMENT_ID(p)}) RETURN ELEMENT_ID(n)') AS t(id text);
        RAISE EXCEPTION 'accepted a path as an element';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ASSERT currval('segmented_insert.id_seq') = before_id;
    ASSERT (SELECT count(*) = 1 AND bool_and(edges::text = '{5}')
        FROM gql.execute(g, splits || ' INSERT (z)-[:REDUCED]->(z) RETURN EDGE_IDS(p)',
            '{}', 1, 1, 1, 10) AS t(edges gql.graphid[])),
        'equivalent splits must consume states but insert only once';
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g, splits ||
        ' ORDER BY EDGE_IDS(p) OFFSET 1 LIMIT 1 INSERT (z)-[:DUPLICATE_SPLIT]->(z) RETURN EDGE_IDS(p)',
        '{}', 1, 1, 1, 10) AS t(edges gql.graphid[])),
        'equivalent splits must collapse before counting the input offset';
    ASSERT NOT EXISTS (SELECT FROM gql.edges(g) WHERE label = 'DUPLICATE_SPLIT');

    ASSERT (SELECT count(*) = 1 AND bool_and((node).id = '2' AND (node).properties = '{"name":"middle"}')
        FROM gql.execute(g, grouped || ' INSERT (z)-[:GROUPED]->(z) RETURN DISTINCT z',
            '{}', 1, 2, 2, 10) AS t(node gql.node_value));
    ASSERT (SELECT count(*) = 2 FROM gql.edges(g) WHERE label = 'GROUPED'),
        'distinct group bindings must each write even when RETURN DISTINCT hides them';
    ASSERT (SELECT count(*) = 2 AND bool_and(visits = 1) AND sum(cardinality(members)) = 1
        FROM gql.execute(g, grouped ||
        ' INSERT (n) RETURN GROUP_ELEMENTS(head) AS members, COUNT(DISTINCT p) GROUP BY members',
        '{}', 2, 2, 2, 10) AS t(members gql.edge_value[], visits bigint)),
        'typed groups and path identity have independent grouping semantics';
    ASSERT (SELECT ARRAY(SELECT variants FROM gql.execute(g, grouped ||
        ' INSERT (n) RETURN COUNT(DISTINCT GROUP_ELEMENTS(head)) AS variants GROUP BY ELEMENTS(p)',
        '{}', 1, 2, 2, 10) AS t(variants bigint)) = ARRAY[2]::bigint[]),
        'unprojected path keys and typed group counts use ordered IDs';
    ASSERT ARRAY(SELECT format('%s:%s:%s', hops, nodes, edges) FROM gql.execute(g,
        'MATCH WALK (:`Start`)-[:STEP]->{0,1}() (tail = ()-[:STEP]->{0,1}(z))
         WHERE GRAPH_ID(z) = 2 ORDER BY PATH_LENGTH(tail) DESC
         INSERT (z)-[e:SLICED]->(z) RETURN PATH_LENGTH(tail), NODE_IDS(tail), EDGE_IDS(tail), GRAPH_ID(e)',
        '{}', 2, 2, 2, 10) AS t(hops int, nodes gql.graphid[], edges gql.graphid[], id gql.graphid) ORDER BY id)
        = ARRAY['1:{1,2}:{5}','0:{2}:{}'],
        'staged INSERT orders by the named subpath and carries its distinct ranges into RETURN';

    ASSERT (SELECT starts::text = '{2,3}' AND used::text = '{6,7}' AND ends::text = '{3,4}'
            AND first = '5' AND first_label = 'STEP' AND labels = ARRAY['Pivot']
            AND old_nodes::text = '{1,2,3,4}' AND old_edges::text = '{5,6,7}'
            AND new_hops = 1 AND rank = 9 AND copied = '"middle:STEP"'::jsonb
            AND saved = to_jsonb(from_id) AND fresh_id <> from_id
            AND (old_edge).id = first AND (old_edge).source = '1' AND (old_edge).target = (middle).id
            AND (old_edge).properties = '{"rank":7}' AND (middle).labels = ARRAY['Pivot']
            AND (new_edge).source = (middle).id AND (new_edge).target = '4' AND (new_edge).label = 'REACHED'
            AND (new_edge).properties->>'from_node' = (middle).properties->>'name' || ':' || first_label
            AND cardinality(witnesses) = 2 AND (witnesses[1]).id = '6' AND (witnesses[2]).id = '7'
            AND cardinality(starts_at) = 2 AND (starts_at[1]).id = '2' AND (starts_at[2]).id = '3'
            AND cardinality(items) = 5 AND ((items[2]).edge).id = '6' AND ((items[5]).node).id = '4'
            AND (created[1]).node = middle AND (created[2]).edge = new_edge
            AND (created[3]).node = (items[5]).node
        FROM gql.execute(g,
            'MATCH TRAIL p = (a:`Start`)-[first:STEP]->(m) (tail = ((u)-[used:STEP]->(v)){2})(z)
             WHERE used = $steps
             ORDER BY ELEMENT_ID(first) LIMIT 1
             INSERT fresh = (m)-[e:REACHED {from_node: m.name || '':'' || LABEL(first),
                                            rank: first.rank + GRAPH_ID(m),
                                            step_id: ELEMENT_ID(first)}]->(z)
             RETURN u, used, v, GRAPH_ID(first), LABEL(first), LABELS(m), NODE_IDS(p), EDGE_IDS(p),
                    PATH_LENGTH(fresh), CAST(e.rank AS INTEGER), e.from_node,
                    e.step_id, ELEMENT_ID(first), ELEMENT_ID(e), first, e, m,
                    GROUP_ELEMENTS(used), GROUP_ELEMENTS(u), ELEMENTS(tail), ELEMENTS(fresh)',
            '{"steps":[6,7]}', 1, 1)
        AS t(starts gql.graphid[], used gql.graphid[], ends gql.graphid[], first gql.graphid,
             first_label text, labels text[], old_nodes gql.graphid[], old_edges gql.graphid[],
             new_hops int, rank int, copied jsonb, saved jsonb, from_id text, fresh_id text,
             old_edge gql.edge_value, new_edge gql.edge_value, middle gql.node_value,
             witnesses gql.edge_value[], starts_at gql.node_value[], items gql.path_element[],
             created gql.path_element[]));
    ASSERT (SELECT source = '2' AND target = '4' FROM gql.edges(g) WHERE label = 'REACHED');
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE
    g constant text := 'shortest_insert';
    match_body constant text := ' (a)-[steps:STEP]->{1,2}(b) WHERE GRAPH_ID(a) = 1';
    pattern constant text := ' WALK p =' || match_body;
    composed_match constant text :=
        'MATCH lead = (a)-[e:STEP]->(b),
               tail = ANY SHORTEST WALK (b)-[t:CYCLE]->+(c)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2
         ORDER BY EDGE_IDS(lead) LIMIT 1 ';
    write_edges constant text :=
        ' INSERT (a)-[:SELECTED]->(b) RETURN EDGE_IDS(p)';
    fixed_pair constant text :=
        ' (a)-[e:STEP]->(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2';
    before_id bigint;
    selector text;
    chosen gql.graphid;
    cycle_id gql.graphid;
    composed record;
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM * FROM gql.execute(g, 'INSERT (a), ({name: ''target''}), (), () RETURN GRAPH_ID(a)',
        '{}', 1, 4) AS t(id gql.graphid);
    PERFORM gql.create_edge(g, '1', '2', 'STEP');
    PERFORM gql.create_edge(g, '1', '2', 'STEP');
    PERFORM gql.create_edge(g, '1', '3', 'STEP');
    PERFORM gql.create_edge(g, '3', '2', 'STEP');
    PERFORM gql.create_edge(g, '2', '4', 'STEP');
    before_id := currval('shortest_insert.id_seq');

    BEGIN
        PERFORM FROM gql.execute(g, 'MATCH ALL SHORTEST' || pattern ||
            ' AND GRAPH_ID(b) = 2 AND PATH_LENGTH(p) = 2' || write_edges,
            '{}', 1, 1, 1, 6) AS t(es gql.graphid[]);
        RAISE EXCEPTION 'a shortest selection did not charge all admitted prefixes';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (6)') > 0;
    END;
    BEGIN
        PERFORM FROM gql.execute(g, 'MATCH ALL SHORTEST' || pattern || ' AND GRAPH_ID(b) = 2' || write_edges)
        AS t(es gql.graphid[]);
        RAISE EXCEPTION 'tied shortest paths did not count as separate bindings';
    EXCEPTION WHEN cardinality_violation THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.execute(g, 'MATCH ANY SHORTEST' || pattern || write_edges,
            '{}', 3, 3, 2, 7) AS t(es gql.graphid[]);
        RAISE EXCEPTION 'ANY selected fewer than one binding per pair';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_bindings (2)') > 0;
    END;
    FOREACH selector IN ARRAY ARRAY['ALL SHORTEST','ANY SHORTEST'] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.execute(g, 'MATCH ' || selector || pattern ||
            ' AND GRAPH_ID(b) = 2 AND PATH_LENGTH(p) = 2' || write_edges,
            '{}', 1, 1, 1, 7) AS t(es gql.graphid[])), 'WHERE must not promote a longer path';
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
        'MATCH ALL SHORTEST WALK p = (a)-[:STEP]->{0,1}(m)-[:STEP]->{1,2}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2 AND GRAPH_ID(m) = 3' || write_edges)
        AS t(es gql.graphid[])), 'a segmented WHERE must not promote a longer path through a named boundary';
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
        'MATCH p = ALL SHORTEST WALK (a WHERE PATH_LENGTH(p) = 3)-[:STEP]->{1,2}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2' || write_edges) AS t(es gql.graphid[]));
    ASSERT currval('shortest_insert.id_seq') = before_id;
    ASSERT (SELECT es::text = '{7,8}' FROM gql.execute(g,
        'MATCH p = ALL SHORTEST WALK (a WHERE PATH_LENGTH(p) = 2)-[:STEP]->{1,2}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2' || write_edges) AS t(es gql.graphid[])),
        'staged INSERT must match the longer path when inline filtering rejects the shortcuts';

    ASSERT (SELECT array_agg(es::text) = ARRAY['{7,8}'] FROM gql.execute(g,
        'MATCH p = SHORTEST 2 WALK PATHS GROUPS' || match_body ||
        ' AND GRAPH_ID(b) = 2 AND PATH_LENGTH(p) = 2' || write_edges,
        '{}', 1, 1, 1, 7) AS t(es gql.graphid[])),
        'the second length group can supply the only INSERT binding after WHERE';
    ASSERT (SELECT array_agg(es::text ORDER BY es) = ARRAY['{5}','{6}'] FROM gql.execute(g,
        'MATCH ALL SHORTEST' || pattern || ' AND GRAPH_ID(b) = 2' || write_edges,
        '{}', 2, 2, 2, 7) AS t(es gql.graphid[]));
    ASSERT (SELECT es::text = '{6}' FROM gql.execute(g, 'MATCH ALL SHORTEST' || pattern ||
        ' AND GRAPH_ID(b) = 2 AND steps = $tie' || write_edges, '{"tie":[6]}') AS t(es gql.graphid[]));
    ASSERT (SELECT array_agg(dst::bigint ORDER BY dst) = ARRAY[2,3,4]::bigint[]
        AND array_agg(hops ORDER BY dst) = ARRAY[1,1,2] FROM gql.execute(g,
        'MATCH ANY SHORTEST' || pattern || ' INSERT (a)-[:ANY_SELECTED]->(b) RETURN GRAPH_ID(b), PATH_LENGTH(p)',
        '{}', 3, 3, 3, 7) AS t(dst gql.graphid, hops int));
    ASSERT (SELECT array_agg(es::text ORDER BY es) = ARRAY['{5}','{6}'] FROM gql.execute(g,
        'MATCH ALL SHORTEST TRAIL p = (a)-[:STEP]->{0,1}()-[:STEP]->{0,1}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2' || write_edges,
        '{}', 2, 2, 2) AS t(es gql.graphid[])),
        'shortest selection must reduce duplicate splits without losing parallel paths';
    ASSERT (SELECT es::text = '{6}' FROM gql.execute(g, 'MATCH ALL SHORTEST' || pattern ||
        ' AND GRAPH_ID(b) = 2 ORDER BY PATH_LENGTH(p) DESC, EDGE_IDS(p) SKIP 1 LIMIT 1' || write_edges,
        '{}', 1, 1, 1, 7) AS t(es gql.graphid[])),
        'the page must count selected paths only, with no longer path filling the page';

    before_id := currval('shortest_insert.id_seq');
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
        'MATCH (a) KEEP ANY 0 WHERE GRAPH_ID(a) = 1
         INSERT (a)-[:SELECTED]->(a) RETURN GRAPH_ID(a)') AS t(id gql.graphid)),
        'a zero count in KEEP must not be bypassed by the anchored INSERT fast path';
    SELECT id INTO STRICT chosen FROM gql.query(g, 'MATCH ANY SHORTEST' || fixed_pair || ' RETURN GRAPH_ID(e)')
        AS t(id gql.graphid);
    ASSERT chosen IN ('5', '6');
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
        'MATCH p = ANY SHORTEST' || fixed_pair || ' AND GRAPH_ID(e) <> $chosen' || write_edges,
        jsonb_build_object('chosen', chosen::bigint)) AS t(es gql.graphid[])),
        'a fixed path rejected after selection must not be replaced before INSERT';
    BEGIN
        PERFORM FROM gql.execute(g, 'MATCH p = SHORTEST 1 GROUP' || fixed_pair || write_edges)
            AS t(es gql.graphid[]);
        RAISE EXCEPTION 'a fixed length group bypassed max_bindings';
    EXCEPTION WHEN cardinality_violation THEN NULL;
    END;
    ASSERT currval('shortest_insert.id_seq') = before_id, 'no binding rejection may reserve an ID';
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
        'MATCH (a), p = ANY 0 (a)-[:STEP]->(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2' || write_edges)
        AS t(es gql.graphid[])), 'a zero quota on a later path prevents writes';
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH p = ALL SHORTEST (a)-[:STEP]->(b), ANY (b)-[:STEP]->()
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2' || write_edges)
        AS t(es gql.graphid[]);
        RAISE EXCEPTION 'a second joined binding bypassed the default input cap';
    EXCEPTION WHEN cardinality_violation THEN NULL;
    END;
    ASSERT currval('shortest_insert.id_seq') = before_id;
    ASSERT (SELECT count(*) = 1 AND bool_and(id IN ('5','6')) FROM gql.execute(g,
        'MATCH p = (a)-[e:STEP]->(b), (b)-[:STEP]->() KEEP ANY
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2
         INSERT (a)-[:CONNECTED_SELECTED]->(b) RETURN GRAPH_ID(e)',
         '{}', 1, 1) AS t(id gql.graphid)), 'staged INSERT consumes the joined bindings selected by KEEP';
    before_id := currval('shortest_insert.id_seq');
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH lead = (a)-[:STEP]->(b),
                   p = ALL SHORTEST (a)-[:STEP WHERE EDGE_IDS(p) <> EDGE_IDS(lead)]->(b)' || write_edges)
            AS t(es gql.graphid[]);
        RAISE EXCEPTION 'a selective MATCH accepted an external reference before INSERT';
    EXCEPTION WHEN undefined_column THEN
        ASSERT strpos(SQLERRM, 'GQL selective path cannot reference variable "lead"') > 0;
    END;
    ASSERT currval('shortest_insert.id_seq') = before_id;
    ASSERT (SELECT count(*) = 1 AND bool_and(es[1] <> chosen AND es[1] IN ('5','6'))
             FROM gql.execute(g,
         'MATCH lead = ANY (a)-[e:STEP]->(b),
                p = (a)-[:STEP WHERE EDGE_IDS(p) <> EDGE_IDS(lead) AND GRAPH_ID(e) = $chosen]->(b)
          WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2' || write_edges,
         jsonb_build_object('chosen', chosen::bigint), 1, 1) AS t(es gql.graphid[])),
         'INSERT stages the non-selective path qualified by preceding selected metadata';
    ASSERT (SELECT es::text = '{6}' FROM gql.execute(g,
        'MATCH p = ALL (a)-[:STEP WHERE EDGE_IDS(p) <> EDGE_IDS(lead)]->(b),
               lead = ANY (a)-[e:STEP WHERE GRAPH_ID(e) = 5]->(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2' || write_edges,
        '{}', 1, 1) AS t(es gql.graphid[])),
        'INSERT also stages a non-selective path qualified by a later selection';
    ASSERT (SELECT es::text = '{5}' FROM gql.execute(g,
        'MATCH (leg = (a)-[:STEP]->(b))
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2
         ORDER BY EDGE_IDS(leg) LIMIT 1
         INSERT (a)-[:SUBPATH_SELECTED]->(b) RETURN EDGE_IDS(leg)',
        '{}', 1, 1) AS t(es gql.graphid[])),
        'staged INSERT carries named subpath metadata through input paging and RETURN';
    ASSERT (SELECT count(*) = 1 AND bool_and(es::text IN ('{5}','{6}')) FROM gql.execute(g,
        'MATCH p = ANY' || fixed_pair || write_edges) AS t(es gql.graphid[]));
    ASSERT (SELECT es::text = '{7,8}' FROM gql.execute(g,
        'MATCH ANY 3' || pattern ||
        ' AND GRAPH_ID(b) = 2 AND PATH_LENGTH(p) = 2' || write_edges,
        '{}', 1, 1, 1, 7) AS t(es gql.graphid[])),
        'bounded ANY k can supply a binding longer than the shortest group';

    ASSERT (SELECT inserted = 2 AND hops = 2 AND target = '"target"'::jsonb FROM gql.execute(g,
        'MATCH ALL SHORTEST' || pattern || ' AND GRAPH_ID(b) = 2
         INSERT (n:Grouped {name: b.name}) RETURN COUNT(*), SUM(PATH_LENGTH(p)), b.name GROUP BY b',
        '{}', 1, 2, 2, 7) AS t(inserted bigint,hops bigint,target jsonb)),
        'grouped staged INSERT counts result bindings, not input or output caps';
    ASSERT (SELECT inserted = 0 FROM gql.execute(g,
        'MATCH ALL SHORTEST' || pattern || ' AND GRAPH_ID(b) = 2 LIMIT 0
         INSERT (n:Grouped) RETURN COUNT(*) GROUP BY ()',
        '{}', 1, 2, 2, 7) AS t(inserted bigint)), 'empty staged input still forms a global group';
    BEGIN
        PERFORM FROM gql.execute(g, 'MATCH ALL SHORTEST' || pattern || ' AND GRAPH_ID(b) = 2
         INSERT (n:Grouped) RETURN COUNT(*) LIMIT 0', '{}', 1, 2, 1, 7) AS t(inserted bigint);
        RAISE EXCEPTION 'grouping bypassed the staged binding cap';
    EXCEPTION WHEN cardinality_violation THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.execute(g, 'MATCH ALL SHORTEST' || pattern || ' AND GRAPH_ID(b) = 2
         INSERT (n:Grouped {name: b.name}) RETURN SUM(CAST(n.name AS INTEGER)) LIMIT 0',
         '{}', 1, 2, 2, 7) AS t(total bigint);
        RAISE EXCEPTION 'a terminal limit hid a staged INSERT cast failure';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ASSERT (SELECT count(*) = 2 FROM shortest_insert.nodes WHERE 'Grouped' = ANY(labels));

    PERFORM gql.create_edge(g, '1', '3', 'SPILL') FROM generate_series(1,32);
    PERFORM gql.create_edge(g, '3', '2', 'SPILL') FROM generate_series(1,32);
    PERFORM set_config('work_mem', '64kB', true);
    ASSERT (SELECT nodes::text = '{1,3,2}' AND copied = '"target"'::jsonb FROM gql.execute(g,
        'MATCH ANY SHORTEST WALK p = (a)-[:SPILL]->{1,2}(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2
         INSERT (n {copied: b.name}) RETURN NODE_IDS(p), n.copied', '{}', 1, 1, 1, 1057)
        AS t(nodes gql.graphid[], copied jsonb)), 'accepted bindings must survive a spilling sort';
    ASSERT (SELECT source = '1' AND destination = '2' FROM gql.execute(g,
        'MATCH (a)((src WHERE GRAPH_ID(src) = 1)), (b WHERE GRAPH_ID(b) = 2)
         INSERT (src)-[:ALIAS]->(b) RETURN GRAPH_ID(a), GRAPH_ID(b)')
        AS t(source gql.graphid, destination gql.graphid)),
        'pattern INSERT can reuse a co-located endpoint alias';
    ASSERT (SELECT id = '1' AND label = 'ALIAS' FROM gql.execute(g,
        'MATCH (a)((src)), (src) WHERE GRAPH_ID(src) = 1
         INSERT (src)-[e:ALIAS]->(a) RETURN GRAPH_ID(a), LABEL(e)') AS t(id gql.graphid, label text)),
        'standalone MATCH terms can refer to the same binding';
    cycle_id := gql.create_edge(g, '2', '2', 'CYCLE', '{"ticks":7}');
    ASSERT (SELECT hops = 70 AND cardinality(edges) = 70
        AND edges[1] = edges[70] AND copied = '"target"'::jsonb
        FROM gql.execute(g,
            'MATCH ANY SHORTEST WALK p = (a WHERE GRAPH_ID(a) = 2 AND PATH_LENGTH(p) >= 70)
                 -[:CYCLE]->+(b)
             INSERT (n:LongWalk {copied: b.name}) RETURN PATH_LENGTH(p), EDGE_IDS(p), n.copied',
            '{}', 1, 1) AS t(hops int, edges gql.graphid[], copied jsonb));
    ASSERT (SELECT hops = 1 FROM gql.execute(g,
        'MATCH TRAIL p = (a WHERE GRAPH_ID(a) = 2)-[:CYCLE]->+(a)
         INSERT (a)-[:Visited]->(a) RETURN PATH_LENGTH(p)') AS t(hops int)),
        'unbounded TRAIL can supply a staged INSERT witness with a reused endpoint';
    before_id := currval('shortest_insert.id_seq');
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH ANY SHORTEST WALK (a WHERE GRAPH_ID(a) = 2)-[:CYCLE]->{64,}(b)
             INSERT (:BudgetMiss) RETURN GRAPH_ID(b) LIMIT 0',
            '{}', 1, 1, 1, 12) AS t(id gql.graphid);
        RAISE EXCEPTION 'unbounded INSERT bypassed max_states when RETURN was empty';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (12)') > 0;
    END;
    ASSERT currval('shortest_insert.id_seq') = before_id;

    ASSERT (SELECT ids::text = '{2,2}' FROM gql.query(g, composed_match || ' RETURN NODE_IDS(tail)')
        AS t(ids gql.graphid[])), 'confirm the joined read witness before INSERT';
    SELECT r.* INTO STRICT composed
        FROM gql.execute(g,
            composed_match || 'INSERT fresh = (a)-[:Composed {
                witness: CASE WHEN LABEL(e) = $step THEN LABEL(e) ELSE NULL END,
                valid: c IS NOT LABELED Wrong,
                omitted: CASE WHEN c.name IS NULL THEN true END,
                hops: PATH_LENGTH(lead) + PATH_LENGTH(tail), via: EDGE_IDS(lead), visit: NODE_IDS(tail),
                cycle: GRAPH_ID(t)}]->(c)
             RETURN EDGE_IDS(lead), NODE_IDS(tail), GRAPH_ID(t), fresh, GRAPH_ID(c),
                    SUM(CAST(t.ticks AS INTEGER))',
            '{"step":"STEP"}', 1, 1) AS r(lead gql.graphid[], tail gql.graphid[], repeated gql.graphid[],
                              created gql.path_value, endpoint gql.graphid, ticks bigint);
    ASSERT composed.lead::text = '{5}' AND composed.tail::text = '{2,2}'
        AND composed.repeated = ARRAY[cycle_id] AND cardinality((composed.created).edges) = 1
        AND ((composed.created).edges[1]).properties =
            jsonb_build_object('witness','STEP','valid',true,'hops',2,'via',ARRAY[5],'visit',ARRAY[2,2],
                               'cycle',ARRAY[cycle_id::bigint])
        AND composed.endpoint = '2' AND composed.ticks = 7,
        format('composed INSERT returned unexpected images: %s', composed);
    before_id := currval('shortest_insert.id_seq');
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH (a)-[:STEP]->(b), (b)-[:CYCLE]->{2}(c)
             WHERE GRAPH_ID(a) = 1 INSERT (:BudgetMiss) RETURN GRAPH_ID(c) LIMIT 0',
            '{}', 1, 1, 1, 4) AS t(id gql.graphid);
        RAISE EXCEPTION 'composed quantified INSERT missed its shared state cap';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (4)') > 0;
    END;
    ASSERT currval('shortest_insert.id_seq') = before_id;
    ASSERT (SELECT nodes = '[2]' AND edges = '[]' AND hops = '0'
        FROM gql.execute(g,
            'MATCH saved = (a) WHERE GRAPH_ID(a) = 2
             INSERT (n:`Copy` {nodes: NODE_IDS(saved), edges: EDGE_IDS(saved), hops: PATH_LENGTH(saved)})
             RETURN n.nodes, n.edges, n.hops') AS t(nodes jsonb, edges jsonb, hops jsonb)),
        'fixed INSERT accepts a MATCH path witness as the only use of a matched node';
    BEGIN
        PERFORM FROM gql.execute(g,
            'INSERT fresh = (n:`Copy` {invalid: PATH_LENGTH(fresh)}) RETURN COUNT(*)') AS t(n bigint);
        RAISE EXCEPTION 'an INSERT-created path was used in its own property expression';
    EXCEPTION WHEN undefined_column THEN NULL;
    END;
    PERFORM gql.drop_graph(g);
END;
$$;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT gql.create_graph('insert_images') \gset
DO $$
BEGIN
    PERFORM gql.create_node('insert_images', '{"before":true}');
    PERFORM gql.create_node('insert_images');
    PERFORM gql.create_edge('insert_images', '1', '2', 'OLD', '{"evidence":true}');
    PERFORM gql.create_edge('insert_images', '1', '2', 'OLD', '{"evidence":true}');
END;
$$;
CREATE FUNCTION public.change_insert_witnesses() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_WHEN = 'AFTER' THEN
        UPDATE insert_images.nodes SET properties = '{"after_insert":true}' WHERE id = NEW.id;
        RETURN NULL;
    END IF;
    UPDATE insert_images.nodes SET properties = '{"after":true}' WHERE id = '1';
    DELETE FROM insert_images.edges WHERE label = 'OLD';
    NEW.properties := NEW.properties || '{"returning":true}';
    RETURN NEW;
END;
$$;
CREATE TRIGGER change_insert_witnesses BEFORE INSERT ON insert_images.nodes
    FOR EACH ROW EXECUTE FUNCTION public.change_insert_witnesses();
CREATE TRIGGER change_inserted_node AFTER INSERT ON insert_images.nodes
    FOR EACH ROW EXECUTE FUNCTION public.change_insert_witnesses();
DO $$
BEGIN
    ASSERT (SELECT array_agg(((path).edges[1]).id::bigint ORDER BY ((path).edges[1]).id) = ARRAY[3,4]::bigint[]
        AND bool_and(((path).nodes[1]).id = '2' AND ((path).nodes[2]).properties = '{"before":true}'
            AND ((path).edges[1]).source = '1' AND ((path).edges[1]).target = '2'
            AND ((path).edges[1]).properties = '{"evidence":true}'
            AND (members[1]).id = ((path).edges[1]).id
            AND ns = (path).nodes AND es = (path).edges AND evidence = ARRAY[true]
            AND present = 1 AND (created[1]).properties = '{"returning":true,"copy":[true]}')
        FROM gql.execute('insert_images',
            'MATCH p = ()<-[old:OLD]-{1}() INSERT fresh = ({`copy`: old.evidence})
             RETURN p, GROUP_ELEMENTS(old), NODES(fresh), NODES(p), EDGES(p),
                    CAST(old.evidence AS BOOLEAN), COUNT(CAST(old.evidence AS BOOLEAN))',
            '{}', 2, 2, 2) AS t(path gql.path_value, members gql.edge_value[], created gql.node_value[],
                                 ns gql.node_value[], es gql.edge_value[], evidence boolean[], present bigint)),
        'group RHS values and MATCH paths keep the old images even after an earlier INSERT deletes them';
    ASSERT (SELECT properties = '{"after":true}' FROM insert_images.nodes WHERE id = '1');
    ASSERT NOT EXISTS (SELECT FROM insert_images.edges), 'the trigger must delete the projected witnesses';
    ASSERT (SELECT count(*) = 2 FROM insert_images.nodes WHERE properties = '{"after_insert":true}');
    PERFORM gql.create_edge('insert_images', '1', '2', 'OLD', '{"evidence":true}');
    ASSERT (SELECT cardinality(legs) = 1 AND ((legs[1]).nodes[1]).id = '2'
            AND ((legs[1]).nodes[2]).properties = '{"after":true}'
            AND ((legs[1]).edges[1]).source = '1' AND ((legs[1]).edges[1]).target = '2'
            AND ((legs[1]).edges[1]).properties = '{"evidence":true}' AND evidence = ARRAY['true'::jsonb]
            AND labels = ARRAY['OLD'] AND flags = ARRAY[true]
        FROM gql.execute('insert_images',
            'MATCH (leg = ()<-[old:OLD]-()){1} INSERT ()
             RETURN GROUP_PATHS(leg), old.evidence, LABEL(old), old IS LABELED OLD')
        AS t(legs gql.path_value[], evidence jsonb[], labels text[], flags boolean[])),
        'INSERT path groups hydrate from the pinned MATCH snapshot after the trigger deletes the witness';
    ASSERT NOT EXISTS (SELECT FROM insert_images.edges);
END;
$$;
ROLLBACK;
DO $$
DECLARE
    g constant text := 'insert_standalone';
    stmt constant text := 'MATCH (a:`Left`), (b:Middle), (c:`Right`), (:Gate)
                           INSERT (a)-[:LINK]->(b)-[:LINK]->(c)
                           RETURN GRAPH_ID(a), GRAPH_ID(b), GRAPH_ID(c)';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM FROM gql.execute(g, 'INSERT (:`Left`), (:Middle), (:`Right`)', '{}', 1, 3) AS t(n bigint);
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g, stmt, '{}', 1, 2)
        AS t(a gql.graphid, b gql.graphid, c gql.graphid)), 'an anonymous MATCH can gate writes';
    PERFORM FROM gql.execute(g, 'INSERT (:Gate)') AS t(n bigint);
    ASSERT (SELECT a = '1' AND b = '2' AND c = '3' FROM gql.execute(g, stmt, '{}', 1, 2)
        AS t(a gql.graphid, b gql.graphid, c gql.graphid));
    ASSERT (SELECT array_agg(ARRAY[source::bigint, target::bigint] ORDER BY id) = ARRAY[[1,2],[2,3]]::bigint[]
        FROM gql.edges(g)), 'all three reused endpoints must survive the staged write';
    ASSERT (SELECT n = 1 FROM gql.execute(g, 'MATCH (gate:Gate) INSERT (:Witness)')
        AS t(n bigint)), 'a named MATCH binding can also be used only as a guard';
    ASSERT (SELECT seed::text = '{1}' AND hops = 1 FROM gql.execute(g,
        'MATCH seed = (a) WHERE GRAPH_ID(a) = 1
         INSERT added = (a)-[:SELF]->(a) RETURN NODE_IDS(seed), PATH_LENGTH(added)')
        AS t(seed gql.graphid[], hops int)),
        'the single-edge fast path must not discard named MATCH paths';
    PERFORM gql.drop_graph(g);
END;
$$;
DROP EXTENSION pg_gql;
SELECT 'GQL pattern INSERT checks passed';
