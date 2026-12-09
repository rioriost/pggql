-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
SET search_path = public, gql;
DO $$
DECLARE g text := 'mutation "graph';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g,'{"name":"one","batch":1,"keep":true,"gone":null}');
    PERFORM gql.create_node(g,'{"name":"two","batch":1}');
    PERFORM gql.create_node(g,'{"name":"three","batch":2}');
    PERFORM gql.create_edge(g,'1','2','LINK','{"rank":1}');
    PERFORM gql.create_edge(g,'1','2','LINK','{"rank":2}');
    PERFORM gql.create_edge(g,'2','2','LOOP');
    PERFORM gql.compact(g);
END;
$$;
DO $$
DECLARE g text := 'mutation "graph';
BEGIN
    ASSERT (SELECT id = '1' AND value = '7'::jsonb AND keep = 'true'::jsonb
        AND document = '{"x":null,"values":[1,2]}'::jsonb FROM gql.execute(g,
            'MATCH (n) WHERE GRAPH_ID(n) = 1 SET n.`value` = 7, n.document = $doc
             RETURN GRAPH_ID(n), n.`value` AS changed, n.keep, n.document',
            '{"doc":{"x":null,"values":[1,2]}}',1,1)
        AS t(id gql.graphid,value jsonb,keep jsonb,document jsonb));
    ASSERT (SELECT value = '8'::jsonb FROM gql.execute(g,
        'MATCH ("SET") WHERE `SET`.`value` = 7 SET "SET".`value` = 8 RETURN `SET`.`value`') AS t(value jsonb)),
        'WHERE uses old properties and RETURN uses the new image';
    ASSERT (SELECT value = to_jsonb('O''Brien; DROP SCHEMA gql CASCADE; --'::text)
        FROM gql.execute(g,
            'MATCH (n) WHERE GRAPH_ID(n) = 1 SET n.caption = $caption, n.gone = $`nothing` RETURN n.caption',
            jsonb_build_object('caption','O''Brien; DROP SCHEMA gql CASCADE; --','nothing',NULL))
        AS t(value jsonb));
    ASSERT (SELECT NOT properties ? 'gone' AND properties->'keep' = 'true'::jsonb
        FROM gql.nodes(g) WHERE id = '1');
    ASSERT (SELECT value IS NULL AND missing IS NULL FROM gql.execute(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 1 REMOVE n.`value`, n.missing RETURN n.`value`, n.missing')
        AS t(value jsonb,missing jsonb));
    ASSERT (SELECT labels = ARRAY['Seen','Needs Review'] AND value = 'true'
        FROM gql.execute(g, 'MATCH (n) WHERE GRAPH_ID(n) = 1
            SET n:Seen&`Needs Review`, n IS Seen, n.review = TRUE RETURN LABELS(n), n.review')
        AS t(labels text[], value jsonb));
    ASSERT (SELECT labels = ARRAY['Needs Review'] AND value IS NULL
        FROM gql.execute(g, 'MATCH (n:Seen) REMOVE n IS Seen, n:Unused, n.review RETURN LABELS(n), n.review')
        AS t(labels text[], value jsonb));
    ASSERT (SELECT count(*) = 1 AND bool_and(rank = '9'::jsonb) FROM gql.execute(g,
        'MATCH (b)<-[e:LINK]-(a) WHERE GRAPH_ID(a) = 1 SET e.rank = $rank RETURN DISTINCT e.rank',
        '{"rank":9}',1,2) AS t(rank jsonb));
    ASSERT (SELECT count(*) = 2 AND bool_and(nodes::bigint[] = ARRAY[2,1]::bigint[]
        AND edges::bigint[] = ARRAY[id::bigint] AND hops = 1 AND rank IS NULL
        AND ((path).nodes[1]).id = '2' AND ((path).nodes[2]).id = '1'
        AND ((path).edges[1]).id = id AND ((path).edges[1]).properties->'rank' = '9'
        AND ((path).edges[1]).source = '1' AND ((path).edges[1]).target = '2')
        FROM gql.execute(g,
            'MATCH p = (b)<-[e:LINK]-(a) WHERE GRAPH_ID(a) = 1 REMOVE e.rank
             RETURN GRAPH_ID(e), NODE_IDS(p), EDGE_IDS(p), PATH_LENGTH(p), e.rank, p',
            '{}',2,2) AS t(id gql.graphid,nodes gql.graphid[],edges gql.graphid[],
                           hops integer,rank jsonb,path gql.path_value));
    ASSERT (SELECT count(*) = 1 AND bool_and(paths = 2 AND tips = 1
        AND cardinality(endpoint) = 1 AND ((endpoint[1]).node).id = '2')
        FROM gql.execute(g,
            'MATCH p = ()-[e:LINK]->() (tip = (last)) REMOVE e.rank
             RETURN ELEMENTS(tip) AS endpoint, COUNT(DISTINCT p), COUNT(DISTINCT ELEMENTS(tip))
             GROUP BY endpoint', '{}', 1, 2)
        AS t(endpoint gql.path_element[],paths bigint,tips bigint)),
        'parallel edges have distinct path identities but share the same named endpoint';
    ASSERT (SELECT (edge).id = '6' AND (edge).properties->'flag' = 'true'
        AND cardinality(items) = 3 AND ((items[1]).node).id = '2'
        AND (items[3]).node = (items[1]).node AND ((items[2]).edge).properties = '{}'
        FROM gql.execute(g, 'MATCH p = (n)-[e]->(n) SET e.flag = TRUE RETURN e, ELEMENTS(p)')
        AS t(edge gql.edge_value,items gql.path_element[])), 'a loop keeps both node positions';
    ASSERT (SELECT id = '4' AND first_name = '"one"'::jsonb AND second_name = '"two"'::jsonb
        AND cardinality(items) = 3 AND ((items[1]).node).id = '1'
        AND ((items[2]).edge).id = id AND ((items[3]).node).id = '2'
        FROM gql.execute(g,
            'MATCH p = (a)-[e:LINK]->(b) WHERE GRAPH_ID(e) = 4 DELETE e
             RETURN GRAPH_ID(e), a.name, b.name, ELEMENTS(p)')
        AS t(id gql.graphid,first_name jsonb,second_name jsonb,items gql.path_element[]));
    ASSERT (SELECT count(*) FROM gql.edges(g)) = 2;
    BEGIN
        PERFORM * FROM gql.execute(g,'MATCH (n) NODETACH DELETE n RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'node deletion ignored RESTRICT';
    EXCEPTION WHEN restrict_violation THEN NULL;
    END;
    ASSERT (SELECT count(*) FROM gql.nodes(g)) = 3;
    ASSERT (SELECT id = '3' AND name = '"three"'::jsonb
        AND nodes::bigint[] = ARRAY[3]::bigint[] AND edges = '{}'::gql.graphid[]
        AND cardinality((path).edges) = 0 AND cardinality((path).nodes) = 1
        AND ((path).nodes[1]).id = id AND ((path).nodes[1]).properties->'name' = name
        FROM gql.execute(g,
            'MATCH p = (n) WHERE GRAPH_ID(n) = 3 DELETE n
             RETURN GRAPH_ID(n), n.name, NODE_IDS(p), EDGE_IDS(p), p')
        AS t(id gql.graphid,name jsonb,nodes gql.graphid[],edges gql.graphid[],path gql.path_value)),
        'DELETE returns the old image';
END;
$$;
DO $$
DECLARE
    g text := 'mutation "graph';
    test_case record;
    actual text;
    updates text;
    filters text;
    projections text;
    columns text;
    affected bigint;
BEGIN
    FOR test_case IN SELECT * FROM (VALUES
        ('MATCH (n) RETURN GRAPH_ID(n)','0A000'),
        ('MATCH (n) SET n.x = 1 RETURN GRAPH_ID(n) ORDER BY n.x LIMIT 1','0A000'),
        ('MATCH (a)-[]->(b) SET a.x = 1 RETURN COUNT(b.x)','0A000'),
        ('MATCH (a)-[]->(b) SET a.x = 1 RETURN COUNT(*) GROUP BY b','0A000'),
        ('MATCH WALK (a)-[e]->{1,2}(b) DELETE e RETURN GRAPH_ID(a)','42804'),
        ('MATCH (a)-[e]->(b) SET a.x = 1 RETURN GRAPH_ID(b)','0A000'),
        ('MATCH p = (a)-[e]-(b) DELETE e RETURN PATH_LENGTH(p)','0A000'),
        ('MATCH p = (a)-[e]-(b) DELETE e RETURN COUNT(DISTINCT ELEMENTS(p))','0A000'),
        ('MATCH WALK p = (a)-[]->{1,2}(b) SET a.x = 1 RETURN p','0A000'),
        ('MATCH (n) SET n.x = 1, n.x = 2 RETURN GRAPH_ID(n)','42701'),
        ('MATCH (n) REMOVE n.x, n.x RETURN GRAPH_ID(n)','42701'),
        ('MATCH (n) SET GRAPH_ID(n) = 1 RETURN GRAPH_ID(n)','0A000'),
        ('MATCH (n) SET absent.x = 1 RETURN GRAPH_ID(n)','42703'),
        ('MATCH (n) SET n.x = absent.x RETURN GRAPH_ID(n)','42703'),
        ('MATCH p = (n) SET n.x = p.x RETURN GRAPH_ID(n)','42703'),
        ('MATCH (n) DELETE absent RETURN GRAPH_ID(n)','42703'),
        ('MATCH (n) SET n.x = $absent RETURN GRAPH_ID(n)','42000'),
        ('MATCH (n) ORDER BY x LIMIT 1 SET n.x = 1 RETURN GRAPH_ID(n) AS x','42703'),
        ('MATCH WALK (n)-[e]->{1,2}() ORDER BY COUNT(*) SET n.x = 1 RETURN GRAPH_ID(n)','0A000'),
        ('MATCH (n) REMOVE n.x RETURN GRAPH_ID(n); MATCH (m) RETURN GRAPH_ID(m)','0A000')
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
        PERFORM * FROM gql.query(g,'MATCH (n) SET n.wrong_api = TRUE RETURN GRAPH_ID(n)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'read-only API accepted a mutation';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.execute(g,'MATCH (n) SET n.wrong_type = TRUE RETURN n.wrong_type')
            AS t(value integer);
        RAISE EXCEPTION 'mutation accepted a wrong result type';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    FOR test_case IN SELECT * FROM (VALUES
        ('MATCH (n) SET n.failed = TRUE RETURN GRAPH_ID(n)',1,2,'gql.graphid'),
        ('MATCH (n) SET n.failed = TRUE RETURN GRAPH_ID(n)',2,1,'gql.graphid'),
        ('MATCH (n) SET n.failed = TRUE RETURN DISTINCT n.failed',1,1,'jsonb'),
        ('MATCH (n) SET n.failed = TRUE RETURN DISTINCT GRAPH_ID(n)',1,2,'gql.graphid'),
        ('MATCH ()-[e]->() DELETE e RETURN GRAPH_ID(e)',2,1,'gql.graphid')
    ) AS cases(query,row_bound,mutation_bound,result_type)
    LOOP
        BEGIN
            EXECUTE format('SELECT * FROM gql.execute($1,$2,$3,$4,$5) AS t(value %s) LIMIT 1',
                test_case.result_type)
                USING g,test_case.query,'{}'::jsonb,test_case.row_bound,test_case.mutation_bound;
            RAISE EXCEPTION 'mutation silently truncated or collapsed its bound';
        EXCEPTION WHEN program_limit_exceeded THEN NULL;
        END;
        ASSERT (SELECT bool_and(NOT properties ? 'failed') FROM gql.nodes(g)),
            'a resource error must roll back every affected entity';
    END LOOP;
    ASSERT (SELECT count(*) FROM gql.edges(g)) = 2, 'a DELETE bound error must roll back deleted edges';
    ASSERT (SELECT count(*) = 1 AND bool_and(value = '"ok"'::jsonb) FROM gql.execute(g,
        'MATCH ALL (n) SET n.marker = ''ok'' RETURN DISTINCT n.marker','{}',1,2) AS t(value jsonb));
    ASSERT (SELECT bool_and(properties->'marker' = '"ok"'::jsonb
        AND NOT properties ? 'wrong_api' AND NOT properties ? 'wrong_type') FROM gql.nodes(g));
    PERFORM * FROM gql.execute(g,
        'MATCH ()-[e:LINK]->() SET e.marker = ''yes'' RETURN GRAPH_ID(e)') AS t(id gql.graphid);
    UPDATE "mutation ""graph".nodes SET labels = ARRAY['Source'] WHERE id = '1';
    UPDATE "mutation ""graph".nodes SET labels = ARRAY['Target'] WHERE id = '2';
    SELECT string_agg(format('e.p%s = %s',i,i),',') INTO updates FROM generate_series(1,32) AS i;
    SELECT string_agg('e.marker = ''yes''',' AND ') INTO filters FROM generate_series(1,32);
    SELECT string_agg('e.marker',',') INTO projections FROM generate_series(1,64);
    SELECT string_agg(format('c%s jsonb',i),',') INTO columns FROM generate_series(1,64) AS i;
    EXECUTE format('SELECT count(*) FROM gql.execute(%L,%L,%L,1,1) AS t(%s)',g,
        'MATCH (:Source)-[e:LINK]->(:Target) WHERE ' || filters || ' SET ' || updates || ' RETURN ' || projections,
        '{}',columns) INTO affected;
    ASSERT affected = 1, '64 columns, 32 filters, 32 updates and three label tests must fit 195 SQL bindings';
    BEGIN
        PERFORM * FROM gql.execute(g,
            'MATCH ()-[e:LINK]->() SET ' || updates || ',e.overflow = 1 RETURN GRAPH_ID(e)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted more than 32 updates';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
END;
$$;
DO $$
DECLARE
    g constant text := 'mutation_replace';
    replacement constant text := 'MATCH (n:Updated) SET n = $properties RETURN n';
    invalid jsonb;
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g, '{"left":1,"right":2,"discard":3}');
    PERFORM gql.create_node(g);
    PERFORM gql.create_edge(g, '1', '2', 'E', '{"old":true}');
    ASSERT (SELECT (n).properties = '{"left":2,"right":1,"extra":[null]}'
                    AND (n).labels = ARRAY['Updated']
        FROM gql.execute(g, 'MATCH (n) WHERE GRAPH_ID(n) = 1
            SET n = {`left`:n.`right`, `right`:CAST(n.`left` + n.`right` - 2 AS INTEGER),
                     missing:n.absent + 4, extra:$extra, `skip`:NULL},
                n IS Updated RETURN n', '{"extra":[null]}') AS t(n gql.node_value)),
        'property replacement reads the old row and drops omitted and null keys';
    ASSERT (SELECT (e).properties = '{"from":2}'
        FROM gql.execute(g, 'MATCH (n)-[e:E]->() SET e = {`from`:n.`left`} RETURN e') AS t(e gql.edge_value)),
        'edge property replacement can read an unambiguous endpoint';
    ASSERT (SELECT (n).properties = '{}' AND (n).labels = ARRAY['Updated']
        FROM gql.execute(g, 'MATCH (n:Updated) SET n = {} RETURN n') AS t(n gql.node_value)),
        'an empty property list clears properties without changing labels';
    BEGIN
        PERFORM FROM gql.execute(g, 'MATCH (n:Updated) SET n = {p:1}, n.p = 2 RETURN n') AS t(n gql.node_value);
        RAISE EXCEPTION 'conflicting replacement and member assignment succeeded';
    EXCEPTION WHEN duplicate_column THEN NULL;
    END;
    ASSERT (SELECT properties = '{}' FROM mutation_replace.nodes WHERE id = '1');
    ASSERT (SELECT (e).properties = '{"odd.key":{"x":null},"list":[null,2]}'
                   AND (e).id = '3' AND (e).source = '1' AND (e).target = '2' AND (e).label = 'Changed'
        FROM gql.execute(g, 'MATCH ()-[e:E]->() SET e = $properties, e:Changed RETURN e',
            '{"properties":{"odd.key":{"x":null},"list":[null,2],"skip":null}}') AS t(e gql.edge_value)),
        'a parameter replaces the old map, omits only top-level nulls, and can accompany a relabel';
    ASSERT (SELECT (a).properties = '{"keep":true}'
        FROM gql.execute(g, 'MATCH (a:Updated)-[:Changed]->{1}(b) SET a = $properties RETURN a',
            '{"properties":{"keep":true}}', 1, 1) AS t(a gql.node_value)),
        'a parameter replaces a singleton property map after quantified MATCH';
    ASSERT (SELECT n = 1 FROM gql.execute(g,
        'MATCH (a:Updated)-[:Changed]->{1}(b), (same_node:Updated)
         SET a = {keep:TRUE}, same_node = $properties RETURN COUNT(*)',
        '{"properties":{"keep":true,"ignored":null}}', 1, 1) AS t(n bigint)),
        'parameter and literal replacements that normalize to the same map fit one mutation';
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH (a:Updated)-[:Changed]->{1}(b), (same_node:Updated)
             SET a = $properties, same_node = {keep:TRUE}, b.touched = TRUE RETURN COUNT(*)',
            '{"properties":{}}') AS t(n bigint);
        RAISE EXCEPTION 'conflicting parameter and literal replacements succeeded';
    EXCEPTION WHEN cardinality_violation THEN NULL;
    END;
    ASSERT (SELECT properties = '{"keep":true}' FROM mutation_replace.nodes WHERE id = '1')
        AND (SELECT properties = '{}' FROM mutation_replace.nodes WHERE id = '2');
    FOR invalid IN SELECT p FROM (VALUES
        ('{}'::jsonb), ('{"properties":null}'), ('{"properties":[{}]}'), ('{"properties":"{}"}'),
        ('{"properties":true}'), ('{"properties":1}')
    ) AS bad(p) LOOP
        BEGIN
            PERFORM FROM gql.execute(g, 'MATCH (n:Absent) SET n = $properties RETURN n', invalid)
                AS t(n gql.node_value);
            RAISE EXCEPTION 'accepted malformed or missing replacement parameter: %', invalid;
        EXCEPTION WHEN invalid_parameter_value OR SQLSTATE '42000' THEN
            ASSERT SQLSTATE = CASE WHEN invalid = '{}' THEN '42000' ELSE '22023' END, SQLERRM;
            ASSERT SQLERRM = CASE WHEN invalid = '{}' THEN 'missing GQL parameter "properties"'
                ELSE 'GQL property replacement parameter "properties" must be a JSON object' END;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.execute(g, replacement, NULL::jsonb) AS t(n gql.node_value);
        RAISE EXCEPTION 'accepted a SQL NULL parameter map';
    EXCEPTION WHEN null_value_not_allowed THEN NULL;
    END;
    ASSERT (SELECT (n).properties = '{}' AND (n).labels = ARRAY['Updated']
        FROM gql.execute(g, replacement, '{"properties":{}}') AS t(n gql.node_value)),
        'an explicit empty parameter object clears the property map';
    PERFORM gql.drop_graph(g);
END;
$$;
CREATE ROLE gql_replace_writer;
DO $$
DECLARE
    g constant text := 'mutation_replace_typed';
    replacement constant text :=
        'MATCH (a:Person)-[:LINK]->{1}(b:Person) SET a = $`left`, b = $`right` RETURN COUNT(*)';
    constraint_name text;
BEGIN
    PERFORM gql.execute_ddl('CREATE GRAPH mutation_replace_typed {
        (:Person {tenant STRING NOT NULL, score INTEGER NOT NULL}), (:Person)-[:LINK]->(:Person)
    }');
    PERFORM FROM gql.execute(g, 'INSERT (:Person {tenant:''writer'', score:1})-[:LINK]->
        (:Person {tenant:''writer'', score:2}), (:Person {tenant:''other'', score:9})') AS t(n bigint);
    BEGIN
        PERFORM FROM gql.execute(g, replacement,
            '{"left":{"tenant":"writer","score":3},"right":{"tenant":"writer","score":null}}') AS t(n bigint);
        RAISE EXCEPTION 'a replacement parameter bypassed closed graph constraints';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS constraint_name = CONSTRAINT_NAME;
        ASSERT constraint_name = 'gql_graph_type';
    END;
    ASSERT (SELECT array_agg(properties->'score' ORDER BY properties->'score') = ARRAY['1','2','9']::jsonb[]
        FROM mutation_replace_typed.nodes), 'a constraint failure rolls back the entire quantified batch';

    ALTER TABLE mutation_replace_typed.nodes ENABLE ROW LEVEL SECURITY;
    CREATE POLICY tenant_nodes ON mutation_replace_typed.nodes TO gql_replace_writer
        USING (properties->>'tenant' = 'writer') WITH CHECK (properties->>'tenant' = 'writer');
    GRANT USAGE ON SCHEMA gql, mutation_replace_typed TO gql_replace_writer;
    GRANT SELECT ON mutation_replace_typed._graph, mutation_replace_typed.nodes, mutation_replace_typed.edges
        TO gql_replace_writer;
    GRANT UPDATE (properties) ON mutation_replace_typed.nodes TO gql_replace_writer;
    SET LOCAL ROLE gql_replace_writer;
    BEGIN
        PERFORM FROM gql.execute(g, replacement,
            '{"left":{"tenant":"writer","score":3},"right":{"tenant":"other","score":4}}') AS t(n bigint);
        RAISE EXCEPTION 'a replacement parameter bypassed RLS WITH CHECK';
    EXCEPTION WHEN insufficient_privilege THEN
        ASSERT strpos(SQLERRM, 'row-level security') > 0;
    END;
    ASSERT (SELECT n = 1 FROM gql.execute(g, 'MATCH (n:Person) WHERE n.score = 1 OR n.score = 9
        SET n = $properties RETURN COUNT(*)', '{"properties":{"tenant":"writer","score":5}}') AS t(n bigint)),
        'a fixed replacement respects RLS while requiring only UPDATE (properties)';
    RESET ROLE;
    ASSERT (SELECT array_agg(properties->'score' ORDER BY properties->'score') = ARRAY['2','5','9']::jsonb[]
        FROM mutation_replace_typed.nodes), 'the failed batch and the hidden node were not changed';
    PERFORM gql.drop_graph(g);
END;
$$;
REVOKE USAGE ON SCHEMA gql FROM gql_replace_writer;
DROP ROLE gql_replace_writer;
DO $$
DECLARE
    g constant text := 'mutation_paths';
    remove_notes constant text := 'MATCH (:`Start`)-[:LINK]-(b) REMOVE b.note RETURN DISTINCT b.note';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g, '{"active":true,"first":"L","second":"R","doc":{"nested":[null],"key":null},
        "nil":null,"drop_missing":1,"drop_null":1,"drop_parameter":1}');
    UPDATE mutation_paths.nodes SET labels = ARRAY['Start'] WHERE id = '1';
    PERFORM gql.create_node(g, '{"note":"two","keep":true}');
    PERFORM gql.create_node(g, '{"note":"three"}');
    PERFORM gql.create_node(g);
    PERFORM gql.create_edge(g, '1', '2', 'LINK', '{"ready":true}');
    PERFORM gql.create_edge(g, '1', '2', 'LINK', '{"ready":true}');
    PERFORM gql.create_edge(g, '1', '3', 'LINK', '{"ready":false}');
    PERFORM gql.create_edge(g, '2', '4', 'EXIT');
    PERFORM gql.create_edge(g, '3', '4', 'EXIT');

    ASSERT (SELECT count(*) = 1 AND bool_and(first_value = '"R"' AND second_value = '"L"')
        FROM gql.execute(g, 'MATCH (n) WHERE GRAPH_ID(n) = 1
            SET n.first = n.`second`, n.`second` = n.first, n.backup = n.doc, n.`parameter` = $extra,
                n.drop_missing = n.missing, n.drop_null = n.nil, n.drop_parameter = $nil
            RETURN n.first, n.`second`', '{"extra":[false,null],"nil":null}', 1, 1)
        AS t(first_value jsonb, second_value jsonb)), 'assignments must read the pre-update row';
    ASSERT (SELECT properties = '{"active":true,"first":"R","second":"L","nil":null,
        "doc":{"nested":[null],"key":null},"backup":{"nested":[null],"key":null},"parameter":[false,null]}'
        FROM gql.nodes(g) WHERE id = '1'), 'only null-valued or missing sources remove keys';

    ALTER TABLE mutation_paths.edges ADD CHECK (properties->'copied' <> '"three"');
    BEGIN
        PERFORM * FROM gql.execute(g, 'MATCH (b)<-[e:LINK]-(a)
            SET e.copied = b.note RETURN GRAPH_ID(e)', '{}', 3, 3) AS t(id gql.graphid);
        RAISE EXCEPTION 'a copied value bypassed the destination constraint';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.edges(g) WHERE properties ? 'copied');
    ASSERT (SELECT jsonb_agg(jsonb_build_array(note, prior) ORDER BY id) = '[["two",true],["two",true],["three",false]]'
            AND bool_and((edge).id = id AND (edge).graph = g AND (edge).source = '1'
                AND (edge).target = (destination).id AND (edge).properties->'note' = (destination).properties->'note')
        FROM gql.execute(g, 'MATCH (b)<-[e:LINK]-(a)
            SET e.note = b.note, e.prior = e.ready RETURN GRAPH_ID(e), e.note, e.prior, e, b', '{}', 3, 3)
        AS t(id gql.graphid, note jsonb, prior jsonb, edge gql.edge_value, destination gql.node_value));

    ASSERT (SELECT array_agg(id::bigint) = ARRAY[1]::bigint[] AND bool_and(changed = 'true')
        FROM gql.execute(g,
            'MATCH (a:`Start` WHERE a.active = TRUE)-[w:LINK WHERE w.ready = TRUE]->(b),
             (b)-[:EXIT]->(c) WHERE GRAPH_ID(c) = 4 SET a.changed = a.active RETURN GRAPH_ID(a), a.changed',
            '{}', 1, 1) AS t(id gql.graphid, changed jsonb)),
        'parallel qualifying matches must write and return the target once';

    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[5,6]::bigint[]
        FROM gql.execute(g,
            'MATCH (b)-[e:LINK]-(a), (a)-[e]-(b), (b)-[:EXIT]->()
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2 SET e.checked = TRUE RETURN GRAPH_ID(e)',
            '{}', 2, 2) AS t(id gql.graphid)),
        'the same target edge can be followed in opposite directions';
    ASSERT (SELECT count(*) = 2 FROM gql.edges(g) WHERE properties->'checked' = 'true');

    BEGIN
        PERFORM * FROM gql.execute(g, remove_notes, '{}', 1, 1) AS t(note jsonb);
        RAISE EXCEPTION 'DISTINCT hid a mutation bound error';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT count(*) = 2 FROM gql.nodes(g) WHERE properties ? 'note');
    ASSERT (SELECT count(*) = 1 AND count(note) = 0
        FROM gql.execute(g, remove_notes, '{}', 1, 2) AS t(note jsonb));
    ASSERT (SELECT properties = '{"keep":true}' FROM gql.nodes(g) WHERE id = '2');
    ASSERT NOT EXISTS (SELECT FROM gql.nodes(g) WHERE properties ? 'note');

    BEGIN
        PERFORM * FROM gql.execute(g, 'MATCH ()-[:EXIT]->(c) DELETE c RETURN GRAPH_ID(c)') AS t(id gql.graphid);
        RAISE EXCEPTION 'path-based node deletion ignored RESTRICT';
    EXCEPTION WHEN restrict_violation THEN NULL;
    END;
    ASSERT (SELECT (edge).id = '5' AND (edge).source = '1' AND (edge).target = '2'
            AND (edge).properties->'ready' = 'true'
        FROM gql.execute(g,
            'MATCH (b)<-[e:LINK]-(:`Start`), (b)-[:EXIT]->()
             WHERE GRAPH_ID(e) = 5 DELETE e RETURN e',
            '{}', 1, 1) AS t(edge gql.edge_value)), 'DELETE returns the old edge image';
    ASSERT (SELECT count(*) = 4 AND bool_and(id <> '5') FROM gql.edges(g));
    PERFORM gql.drop_graph(g);
END;
$$;
CREATE FUNCTION public.gql_rewrite_mutation() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.properties ? 'skip' THEN
        RETURN NULL;
    END IF;
    NEW.properties := NEW.properties || jsonb_build_object('rewritten',true);
    RETURN NEW;
END;
$$;
CREATE TRIGGER rewrite_mutation BEFORE UPDATE ON "mutation ""graph".nodes
    FOR EACH ROW EXECUTE FUNCTION public.gql_rewrite_mutation();
DO $$
DECLARE g text := 'mutation "graph';
BEGIN
    ASSERT (SELECT count(*) FROM gql.execute(g,
        'MATCH p = (n) SET n.`skip` = TRUE RETURN p','{}',1,1) AS t(path gql.path_value)) = 0,
        'trigger-suppressed rows are not affected entities';
    ASSERT (SELECT (node).properties->'rewritten' = 'true' AND es = '{}'::gql.edge_value[]
        AND (node).id = (ns[1]).id AND NOT (ns[1]).properties ? 'rewritten'
        FROM gql.execute(g,
            'MATCH p = (n) WHERE GRAPH_ID(n) = 1 AND p = p SET n.rewritten = FALSE
             RETURN n, NODES(p), EDGES(p)')
        AS t(node gql.node_value, ns gql.node_value[], es gql.edge_value[])),
        'the singleton is new but the matched path members are old';
    ASSERT (SELECT count(*) = 2 AND bool_and(affected = 1 AND (node).properties->'rewritten' = 'true')
        FROM gql.execute(g,
        'MATCH (n) SET n.rewritten = FALSE
         RETURN n AS changed, COUNT(*) GROUP BY changed',
        '{}',2,2) AS t(node gql.node_value, affected bigint)), 'group the actual UPDATE images by identity';
END;
$$;
DROP TRIGGER rewrite_mutation ON "mutation ""graph".nodes;
DROP FUNCTION public.gql_rewrite_mutation();
DO $$
DECLARE g text := 'mutation "graph';
BEGIN
    ASSERT (SELECT ((path).nodes[1]).id = '1' AND ((path).nodes[2]).id = '2'
        AND ((path).edges[1]).id = '5' AND NOT ((path).edges[1]).properties ? 'paged'
        AND cardinality(endpoint) = 1 AND (endpoint[1]).node = (path).nodes[2] AND visits = 1
        FROM gql.execute(g,
            'MATCH ANY p = (a)-[e:LINK]->(b) (tip = (last)) ORDER BY GRAPH_ID(e) LIMIT 1
             SET e.paged = TRUE
             RETURN p AS route, ELEMENTS(tip), COUNT(DISTINCT p)
             GROUP BY route, ELEMENTS(tip)', '{}', 1, 1)
        AS t(path gql.path_value,endpoint gql.path_element[],visits bigint)),
        'group the selected path and named zero-hop slice after mutation';
END;
$$;
BEGIN READ ONLY;
DO $$
BEGIN
    BEGIN
        PERFORM * FROM gql.execute('mutation "graph',
            'MATCH (n) SET n.blocked = TRUE RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'mutation ran in a read-only transaction';
    EXCEPTION WHEN read_only_sql_transaction THEN NULL;
    END;
END;
$$;
COMMIT;
DO $$
DECLARE
    new_id gql.graphid;
    new_edge gql.graphid;
    changed jsonb;
    large_label text;
BEGIN
    WITH made AS MATERIALIZED (
        SELECT gql.create_node('mutation "graph','{"fresh":true}') AS id
    )
    SELECT t.id, t.value INTO new_id, changed FROM made CROSS JOIN LATERAL
        gql.execute('mutation "graph',
            'MATCH (n) WHERE GRAPH_ID(n) = $id SET n.changed = TRUE RETURN GRAPH_ID(n), n.changed',
            jsonb_build_object('id',made.id::bigint),1,1) AS t(id gql.graphid,value jsonb);
    ASSERT new_id IS NOT NULL AND changed = 'true'::jsonb,
        'VOLATILE writes must see changes from preceding commands in a dependent CTE';
    PERFORM * FROM gql.execute('mutation "graph',
        'MATCH (n) WHERE GRAPH_ID(n) = $id DELETE n RETURN GRAPH_ID(n)',
        jsonb_build_object('id',new_id::bigint),1,1) AS t(id gql.graphid);
    SELECT string_agg(md5(i::text),'') INTO large_label FROM generate_series(1,3000) AS i;
    new_edge := gql.create_edge('mutation "graph','1','2',large_label,
        jsonb_build_object('payload',large_label));
    ASSERT (SELECT (edge).label = large_label AND (edge).properties->'payload' = to_jsonb(large_label)
        FROM gql.execute('mutation "graph', 'MATCH ()-[e]->() WHERE GRAPH_ID(e) = $id DELETE e RETURN e',
        jsonb_build_object('id',new_edge::bigint),1,1) AS t(edge gql.edge_value)),
        'deleted native TOAST labels/properties must survive SPI cleanup';
END;
$$;
DO $$
BEGIN
    PERFORM gql.create_graph('mutation_spill');
    PERFORM gql.create_node('mutation_spill','{"stable":true}') FROM generate_series(1,32);
END;
$$;
SET work_mem = '64kB';
SET temp_file_limit = 0;
DO $$
BEGIN
    BEGIN
        PERFORM * FROM gql.execute('mutation_spill',
            'MATCH (n) SET n.payload = $text RETURN n.payload',
            jsonb_build_object('text',repeat(md5('mutation'),256)),32,32) AS t(value jsonb);
        RAISE EXCEPTION 'mutation RETURN did not spill';
    EXCEPTION WHEN configuration_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT bool_and(NOT properties ? 'payload') FROM gql.nodes('mutation_spill')),
        'a spill failure must not retain partial writes';
END;
$$;
RESET temp_file_limit;
DO $$
BEGIN
    ASSERT (SELECT count(*) = 32 AND bool_and(value = to_jsonb(repeat(md5('mutation'),256)))
        FROM gql.execute('mutation_spill',
            'MATCH (n) SET n.payload = $text RETURN DISTINCT GRAPH_ID(n), n.payload',
            jsonb_build_object('text',repeat(md5('mutation'),256)),32,32)
        AS t(id gql.graphid,value jsonb));
END;
$$;
RESET work_mem;
CREATE FUNCTION public.gql_delay_mutation() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    PERFORM pg_sleep(0.01);
    RETURN NEW;
END;
$$;
CREATE TRIGGER delay_mutation BEFORE UPDATE ON mutation_spill.nodes
    FOR EACH ROW EXECUTE FUNCTION public.gql_delay_mutation();
SET statement_timeout = '100ms';
DO $$
DECLARE cancelled boolean := false;
BEGIN
    BEGIN
        PERFORM * FROM gql.execute('mutation_spill',
            'MATCH (n) SET n.cancelled = TRUE RETURN GRAPH_ID(n)','{}',32,32) AS t(id gql.graphid);
    EXCEPTION WHEN query_canceled THEN cancelled := true;
    END;
    ASSERT cancelled;
    ASSERT (SELECT bool_and(NOT properties ? 'cancelled') FROM gql.nodes('mutation_spill'));
    ASSERT (SELECT id FROM gql.execute('mutation_spill',
        'MATCH (n) WHERE GRAPH_ID(n) = 1 SET n.reused = TRUE RETURN GRAPH_ID(n)','{}',1,1)
        AS t(id gql.graphid)) = '1';
END;
$$;
RESET statement_timeout;
DROP TRIGGER delay_mutation ON mutation_spill.nodes;
DROP FUNCTION public.gql_delay_mutation();
DO $$
BEGIN
    PERFORM gql.drop_graph('mutation_spill');
    PERFORM gql.drop_graph('mutation "graph');
END;
$$;
DO $$
DECLARE
    g constant text := 'quantified_mutations';
    edge_match constant text :=
        'MATCH TRAIL p = (a:Origin) ((u)-[:STEP]->(v)){1}(m)-[e:MARK WHERE e.rank = 1]->(z)
         WHERE PATH_LENGTH(p) = 2 AND LABEL(e) = ''MARK''';
    budget_match constant text := 'MATCH WALK (a:Origin)-[:STEP]->{0,1}(b) SET b.extra = TRUE';
    shortest_loops constant text :=
        'MATCH ANY SHORTEST WALK (n)-[:LOOP]->{0,16}(n) WHERE GRAPH_ID(n) = 4
         REMOVE n.ready RETURN GRAPH_ID(n)';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM FROM gql.execute(g, 'INSERT (a:Origin), (:Mid {name: ''old''}), (), () RETURN GRAPH_ID(a)',
        '{}', 1, 4) AS t(id gql.graphid);
    PERFORM gql.create_edge(g, '1', '2', 'STEP');
    PERFORM gql.create_edge(g, '1', '2', 'STEP');
    PERFORM gql.create_edge(g, '2', '3', 'MARK', '{"rank":1}');

    ASSERT (SELECT id = '2' FROM gql.execute(g,
        'MATCH ()-[e:STEP|MARK]->(b) ORDER BY GRAPH_ID(e) LIMIT 2
         SET b.input_page = TRUE RETURN GRAPH_ID(b)', '{}', 1, 1) AS t(id gql.graphid)),
        'fixed input paging must count both witnesses before deduplicating the target';
    ASSERT (SELECT array_agg(id::bigint) = ARRAY[2]::bigint[]
        FROM gql.nodes(g) WHERE properties ? 'input_page');
    ASSERT (SELECT id = '1' FROM gql.execute(g,
        'MATCH WALK p = (:Origin)-[:STEP]->{0,1}(b) ORDER BY PATH_LENGTH(p) DESC, EDGE_IDS(p)
         SKIP $`skip` LIMIT $take SET b.input_page = TRUE RETURN GRAPH_ID(b)',
        '{"skip":2,"take":1}', 1, 1, 1, 3) AS t(id gql.graphid)),
        'distinct parallel quantified paths must each count toward the input offset';
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH WALK (:Origin)-[:STEP]->{0,1}(b) LIMIT 0 REMOVE b.input_page RETURN GRAPH_ID(b)',
            '{}', 1, 1, 1, 2) AS t(id gql.graphid);
        RAISE EXCEPTION 'a zero input page bypassed the state budget';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (2)') > 0;
    END;
    ASSERT (SELECT count(*) = 2 FROM gql.nodes(g) WHERE properties ? 'input_page');

    ASSERT (SELECT count(*) = 1 AND bool_and(id = '2' AND name = 'old' AND labels = ARRAY['Mid'])
        FROM gql.execute(g,
            'MATCH WALK p = (a:Origin)-[:STEP]->{1,2}(b)
             WHERE PATH_LENGTH(p) = 1 AND (b.name = ''old'' OR b.marked = TRUE)
             SET b.saved = CAST(b.name AS STRING), b.name = ''new'' RETURN GRAPH_ID(b), CAST(b.saved AS STRING), LABELS(b)',
            '{}', 1, 1) AS t(id gql.graphid, name text, labels text[]));
    BEGIN
        PERFORM FROM gql.execute(g, budget_match || ' RETURN GRAPH_ID(b) LIMIT 0', '{}', 2, 2, 1, 2)
            AS t(id gql.graphid);
        RAISE EXCEPTION 'a two-state budget admitted a seed and two parallel hops';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (2)') > 0;
    END;
    BEGIN
        PERFORM FROM gql.execute(g, budget_match || ' RETURN DISTINCT b.extra LIMIT 0',
            '{}', 1, 1, 1, 3) AS t(extra jsonb);
        RAISE EXCEPTION 'a second distinct target did not count toward max_mutations';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_mutations (1)') > 0;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.nodes(g) WHERE properties ? 'extra');
    BEGIN
        PERFORM FROM gql.execute(g, budget_match || ' RETURN GRAPH_ID(b)', '{}', 2, 2, 2, 3) AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted an INSERT binding bound for SET';
    EXCEPTION WHEN invalid_parameter_value THEN
        ASSERT strpos(SQLERRM, 'max_bindings must be 1') > 0;
    END;
    BEGIN
        PERFORM FROM gql.execute(g, 'MATCH (n) SET n.extra = TRUE RETURN GRAPH_ID(n)', '{}', 2, 2, 1, 3)
            AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted an explicit state bound for fixed SET';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[1,2]::bigint[]
        FROM gql.execute(g, budget_match || ' RETURN GRAPH_ID(b)', '{}', 2, 2,
            p_max_bindings => 1, p_max_states => 3) AS t(id gql.graphid)),
        'p_max_bindings = 1 must not limit the two qualifying mutation targets';

    ASSERT (SELECT count(*) = 1 AND bool_and(id = '7' AND prior = '1')
        FROM gql.execute(g, edge_match || ' SET e.previous = e.rank RETURN GRAPH_ID(e), e.previous',
            '{}', 1, 1) AS t(id gql.graphid, prior jsonb));
    ASSERT (SELECT count(*) = 1 AND bool_and(prior IS NULL)
        FROM gql.execute(g, edge_match || ' REMOVE e.previous RETURN e.previous', '{}', 1, 1) AS t(prior jsonb));
    ASSERT (SELECT id = '7' FROM gql.execute(g, edge_match || ' DELETE e RETURN GRAPH_ID(e)', '{}', 1, 1)
        AS t(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.edges(g) WHERE label = 'MARK');
    ASSERT (WITH made AS MATERIALIZED (SELECT gql.create_node(g, '{"temporary":true}') AS id)
        SELECT count(*) = 1 AND bool_and(t.id = made.id) FROM made
        CROSS JOIN LATERAL gql.execute(g,
            'MATCH WALK (n)-[:NEVER]->{0}(n) WHERE GRAPH_ID(n) = $id DELETE n RETURN GRAPH_ID(n)',
            jsonb_build_object('id', made.id::bigint), 1, 1) AS t(id gql.graphid)),
        'quantified mutation must see earlier writes in a dependent SQL expression';

    PERFORM gql.create_edge(g, '4', '4', 'LOOP');
    PERFORM gql.create_edge(g, '4', '4', 'LOOP');
    ASSERT (SELECT count(*) = 1 FROM gql.execute(g,
        'MATCH WALK (n)-[:LOOP]->{15}(n) WHERE GRAPH_ID(n) = 4 SET n.ready = TRUE RETURN GRAPH_ID(n)',
        '{}', 1, 1) AS t(id gql.graphid));
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH WALK p = (n)-[:LOOP]->{16}(n) WHERE GRAPH_ID(n) = 4 AND PATH_LENGTH(p) = 0
             REMOVE n.ready RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'a zero-result mutation did not count every traversal prefix';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (100000)') > 0;
    END;
    ASSERT (SELECT properties->'ready' = 'true' FROM gql.nodes(g) WHERE id = '4');
    BEGIN
        PERFORM FROM gql.execute(g, shortest_loops, '{}', 1, 1) AS t(id gql.graphid);
        RAISE EXCEPTION 'a zero-hop winner bypassed the write-side state ceiling';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (100000)') > 0;
    END;
    ASSERT (SELECT properties->'ready' = 'true' FROM gql.nodes(g) WHERE id = '4');
    ASSERT (SELECT id = '4' FROM gql.execute(g, shortest_loops, '{}', 1, 1, 1, 131071) AS t(id gql.graphid)),
        'an explicit budget above the default must admit all 2^17 - 1 states';
    ASSERT (SELECT NOT properties ? 'ready' FROM gql.nodes(g) WHERE id = '4');
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE
    g constant text := 'shortest_mutations';
    middle_match constant text := ' WALK p = (:Origin)-[:`FROM`]->{1}(m)-[:TO]->{1,2}(:`End`)';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM FROM gql.execute(g, 'INSERT (a:Origin), (), (), (:`End`) RETURN GRAPH_ID(a)',
        '{}', 1, 4) AS t(id gql.graphid);
    PERFORM gql.create_node(g, '{"long_only":true}');
    PERFORM gql.create_node(g);
    PERFORM gql.create_edge(g, '1', '2', 'FROM');
    PERFORM gql.create_edge(g, '1', '2', 'FROM');
    PERFORM gql.create_edge(g, '1', '3', 'FROM');
    PERFORM gql.create_edge(g, '1', '5', 'FROM');
    PERFORM gql.create_edge(g, '2', '4', 'TO');
    PERFORM gql.create_edge(g, '3', '4', 'TO');
    PERFORM gql.create_edge(g, '5', '6', 'TO');
    PERFORM gql.create_edge(g, '6', '4', 'TO');

    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[2,4]::bigint[] FROM gql.execute(g,
        'MATCH ALL SHORTEST WALK p = (:Origin)-[]->{1,3}(z)
         WHERE (GRAPH_ID(z) = 2 AND PATH_LENGTH(p) = 1) OR (GRAPH_ID(z) = 4 AND PATH_LENGTH(p) = 2)
         SET z.endpoint = TRUE RETURN GRAPH_ID(z)', '{}', 2, 2) AS t(id gql.graphid)),
        'shortest length is independent for each actual endpoint pair';
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g, 'MATCH ALL SHORTEST' || middle_match ||
        ' WHERE m.long_only = TRUE AND PATH_LENGTH(p) = 3 SET m.selected = TRUE RETURN GRAPH_ID(m)',
        '{}', 1, 1) AS t(id gql.graphid)), 'WHERE cannot replace the shortest ties with a longer path';
    ASSERT (SELECT id = '5' FROM gql.execute(g, 'MATCH SHORTEST 2 GROUPS' || middle_match ||
        ' WHERE m.long_only = TRUE AND PATH_LENGTH(p) = 3 SET m.long_selected = TRUE RETURN GRAPH_ID(m)',
        '{}', 1, 1) AS t(id gql.graphid)), 'the second length group can qualify a different mutation target';
    ASSERT (SELECT id = '5' FROM gql.execute(g, 'MATCH ANY 4' || middle_match ||
        ' WHERE m.long_only = TRUE AND PATH_LENGTH(p) = 3 SET m.any_selected = TRUE RETURN GRAPH_ID(m)',
        '{}', 1, 1) AS t(id gql.graphid)), 'bounded ANY k can select a longer mutation path';
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH ANY 0' || middle_match || ' REMOVE m.any_selected RETURN GRAPH_ID(m)',
            '{}', 1, 1, 1, 1) AS t(id gql.graphid);
        RAISE EXCEPTION 'ANY 0 bypassed the write-side state ceiling';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (1)') > 0;
    END;
    ASSERT (SELECT properties->'any_selected' = 'true' FROM gql.nodes(g) WHERE id = '5');
    ASSERT (SELECT id = '5' FROM gql.execute(g,
        'MATCH ALL SHORTEST WALK p = (:Origin)-[:`FROM`]->{1}(m WHERE m.long_only = TRUE)-[:TO]->{1,2}(:`End`)
         WHERE PATH_LENGTH(p) = 3 SET m.admitted = TRUE RETURN GRAPH_ID(m)', '{}', 1, 1) AS t(id gql.graphid)),
        'inline predicates affect which paths compete for the minimum';
    ASSERT (SELECT id = '5' FROM gql.execute(g,
        'MATCH ALL SHORTEST WALK p = (:Origin)-[:`FROM`]->{1}(m)-[:TO]->{1,2}(:`End` WHERE m.long_only = TRUE)
         WHERE PATH_LENGTH(p) = 3 SET m.nonlocal = TRUE RETURN GRAPH_ID(m)', '{}', 1, 1) AS t(id gql.graphid)),
        'the non-local filter on a complete segmented path applies before shortest selection';
    ASSERT (SELECT id = '4' FROM gql.execute(g,
        'MATCH ALL SHORTEST WALK p = (head = (:Origin)-[:`FROM`]->{1}(m))
         -[:TO WHERE m.long_only = TRUE AND EDGE_IDS(head) = $head]->{1,2}(z:`End`)
         WHERE PATH_LENGTH(p) = 3 SET z.correlated = TRUE RETURN GRAPH_ID(z)',
        '{"head":[10]}', 1, 1) AS t(id gql.graphid)),
        'a completed subpath can supply a hop witness without being rechecked against the target';
    ASSERT (SELECT id = '4' AND marked = 'true' FROM gql.execute(g,
        'MATCH ALL SHORTEST WALK p = (:Origin)-[:`FROM` WHERE z.endpoint = TRUE AND PATH_LENGTH(p) = 3]->{1}()
         -[:TO]->{1,2}(z:`End`) SET z.marked = TRUE RETURN GRAPH_ID(z), z.marked',
        '{}', 1, 1) AS t(id gql.graphid, marked jsonb)),
        'a deferred hop predicate can qualify a longer path and recheck its later target';
    ASSERT (SELECT id = '1' FROM gql.execute(g,
        'MATCH WALK p = (a:Origin)-[:`FROM` WHERE a.long_only = TRUE AND PATH_LENGTH(p) = 1]->{0,1}()
         REMOVE a.selected RETURN GRAPH_ID(a)', '{}', 1, 1) AS t(id gql.graphid)),
        'a selected zero-hop witness does not require a skipped mutable predicate';
    ASSERT (SELECT id = '1' FROM gql.execute(g,
        'MATCH WALK p = (a:Origin) (()-[:`FROM`]->() WHERE a.long_only = TRUE AND PATH_LENGTH(p) = 1){0,1}
         REMOVE a.selected RETURN GRAPH_ID(a)', '{}', 1, 1) AS t(id gql.graphid)),
        'a zero-iteration witness skips its mixed predicate';
    ASSERT (SELECT id = '4' AND length = 3 FROM gql.execute(g,
        'MATCH ANY SHORTEST WALK p = (:Origin)-[:`FROM`]->{1}(m)-[:TO]->{1,2}(z:`End` WHERE m.long_only = z.endpoint)
         SET z.correlated_update = TRUE RETURN GRAPH_ID(z), PATH_LENGTH(p)',
         '{}', 1, 1) AS t(id gql.graphid, length integer)),
        'a mixed predicate qualifies using the original target and witness before ranking';

    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[2,3]::bigint[] FROM gql.execute(g,
        'MATCH ALL SHORTEST' || middle_match || ' SET m.selected = TRUE RETURN GRAPH_ID(m)',
        '{}', 2, 2) AS t(id gql.graphid)), 'parallel minimum ties can qualify the same target only once';
    ASSERT (SELECT count(*) = 1 AND bool_and((node).id IN ('2','3') AND NOT (node).properties ? 'selected')
        FROM gql.execute(g, 'MATCH ANY SHORTEST WALK p = (:Origin)-[:`FROM` WHERE PATH_LENGTH(p) = 2]->{1}(m)
             -[:TO]->{1,2}(:`End`) REMOVE m.selected RETURN m',
            '{}', 1, 1) AS t(node gql.node_value)), 'ANY must write only one minimum tie for the pair';
    ASSERT (SELECT count(*) = 1 FROM gql.nodes(g) WHERE properties ? 'selected');

    ASSERT (SELECT array_agg((edge).id::bigint ORDER BY (edge).id) = ARRAY[7,8,9]::bigint[]
            AND bool_and((edge).source = '1' AND (edge).label = 'FROM')
        FROM gql.execute(g,
            'MATCH ALL SHORTEST WALK p = (:Origin)-[e:`FROM`]->()
             (()-[:TO]->() WHERE PATH_LENGTH(p) = 2 AND LABEL(e) = ''FROM''){1,2}(:`End`)
             DELETE e RETURN e',
            '{}', 3, 3) AS t(edge gql.edge_value));
    ASSERT (SELECT array_agg(id::bigint) = ARRAY[10]::bigint[] FROM gql.edges(g) WHERE label = 'FROM');
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE
    g constant text := 'fixed_selected_mutations';
    paths constant text := ' (:Origin)-[:LINK]->(m)-[:`END`]->(:`End`)';
    zero_match constant text := 'MATCH SHORTEST 0 GROUPS (n:Origin) DELETE n RETURN GRAPH_ID(n)';
    chosen_mid gql.graphid;
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM FROM gql.execute(g, 'INSERT (a:Origin {name: ''origin''}), (), (), (:`End`) RETURN GRAPH_ID(a)',
        '{}', 1, 4) AS t(id gql.graphid);
    PERFORM gql.create_edge(g, '1', '2', 'LINK', '{"rank":1}');
    PERFORM gql.create_edge(g, '1', '2', 'LINK', '{"rank":2}');
    PERFORM gql.create_edge(g, '1', '3', 'LINK', '{"rank":3}');
    PERFORM gql.create_edge(g, '2', '4', 'END');
    PERFORM gql.create_edge(g, '3', '4', 'END');

    ASSERT NOT EXISTS (SELECT FROM gql.execute(g, zero_match, '{}', 1, 1) AS t(id gql.graphid)),
        'a zero selector must not attempt a restricted deletion';
    ASSERT (SELECT count(*) = 2 AND bool_or(id = '7') AND bool_and(prior IN (1,2,3) AND copied = '"origin"'
            AND edges = ARRAY[id]) FROM gql.execute(g,
        'MATCH ANY p = (a:Origin)-[e:LINK]->() WHERE e.rank IS NOT NULL
         SET e.copied = a.name, e.prior = e.rank RETURN GRAPH_ID(e), CAST(e.prior AS INTEGER), e.copied, EDGE_IDS(p)',
        '{}', 2, 2) AS t(id gql.graphid, prior integer, copied jsonb, edges gql.graphid[])),
        'select independently for each ordered pair and keep one-hop sources and metadata';
    SELECT id INTO STRICT chosen_mid FROM gql.execute(g,
        'MATCH SHORTEST 1' || paths || ' REMOVE m.written RETURN GRAPH_ID(m)', '{}', 1, 1)
        AS t(id gql.graphid);
    ASSERT chosen_mid IN ('2','3');
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
        'MATCH SHORTEST 1' || paths || ' WHERE GRAPH_ID(m) <> $chosen SET m.written = TRUE RETURN GRAPH_ID(m)',
        jsonb_build_object('chosen',chosen_mid::bigint), 1, 1) AS t(id gql.graphid)),
        'clause WHERE cannot replace the selected path with a different target';
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH ALL SHORTEST' || paths || ' SET m.written = TRUE RETURN DISTINCT m.written',
            '{}', 1, 1) AS t(written jsonb);
        RAISE EXCEPTION 'a second selected target bypassed max_mutations';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_mutations (1)') > 0;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.nodes(g) WHERE properties ? 'written');
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[2,3]::bigint[] FROM gql.execute(g,
        'MATCH SHORTEST GROUP' || paths || ' SET m.written = TRUE RETURN GRAPH_ID(m)',
        '{}', 2, 2) AS t(id gql.graphid)), 'ranked ties must not multiply writes to the same target';
    ASSERT (SELECT count(*) = 1 AND bool_and(id = chosen_mid AND written IS NULL) FROM gql.execute(g,
        'MATCH SHORTEST 1' || paths || ' WHERE m.written = TRUE REMOVE m.written RETURN GRAPH_ID(m), m.written',
        '{}', 1, 1) AS t(id gql.graphid, written jsonb)),
        'removal consumes only a selected target satisfying the clause predicate';
    ASSERT (SELECT count(*) = 1 AND bool_and(id IN ('5','6') AND rank IN (1,2)) FROM gql.execute(g,
        'MATCH (:Origin)-[e:LINK]->(m), (m)-[:`END`]->(:`End`) KEEP ANY SHORTEST WHERE GRAPH_ID(m) = 2
         DELETE e RETURN GRAPH_ID(e), CAST(e.rank AS INTEGER)', '{}', 1, 1) AS t(id gql.graphid, rank integer)),
        'delete only the selected edge and return its old image';
    ASSERT (SELECT count(*) = 1 FROM gql.edges(g) WHERE target = '2' AND label = 'LINK');
    ASSERT (SELECT (node).id = '3' AND (node).properties->'paged' = 'true' FROM gql.execute(g,
        'MATCH WALK (:Origin)-[:LINK]->{0,1}(n) SET n.paged = TRUE
         RETURN n AS changed ORDER BY changed DESC LIMIT $take',
        '{"take":1}', 1, 3) AS t(node gql.node_value)),
        'the page may fit max_rows even when the quantified write affects more entities';
    ASSERT (SELECT count(*) = 3 FROM gql.nodes(g) WHERE properties ? 'paged');
    ASSERT (SELECT name = '"origin"'::jsonb FROM gql.execute(g,
        'MATCH (n) REMOVE n.paged RETURN DISTINCT n.name AS name
         ORDER BY name NULLS FIRST SKIP $`skip` LIMIT 1', '{"skip":1}', 1, 4) AS t(name jsonb)),
        'DISTINCT must remove duplicate nulls before counting the offset';
    ASSERT NOT EXISTS (SELECT FROM gql.nodes(g) WHERE properties ? 'paged');
    ASSERT (SELECT id IS NOT NULL FROM gql.execute(g,
        'MATCH ()-[e:LINK]->() ORDER BY GRAPH_ID(e) LIMIT 1 DELETE e RETURN GRAPH_ID(e)',
        '{}', 1, 1) AS t(id gql.graphid));
    ASSERT (SELECT count(*) = 1 FROM gql.edges(g) WHERE label = 'LINK');
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
        'MATCH ()-[e:LINK]->() DELETE e RETURN GRAPH_ID(e) LIMIT 0', '{}', 1, 2) AS t(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.edges(g) WHERE label = 'LINK'),
        'LIMIT 0 does not suppress deletions';
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE
    g constant text := 'grouped_mutations';
    path constant text := 'MATCH WALK (:Origin)-[:LINK]->{1}(b) ';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM FROM gql.execute(g, 'INSERT (a:Origin), (), () RETURN GRAPH_ID(a)',
        '{}', 1, 3) AS t(id gql.graphid);
    PERFORM gql.create_edge(g, '1', '2', 'LINK', '{"rank":5}');
    PERFORM gql.create_edge(g, '1', '2', 'LINK', '{"rank":7}');
    PERFORM gql.create_edge(g, '1', '3', 'LINK', '{"rank":9}');
    ASSERT (SELECT affected = 2 AND total = 14 AND saved = 2 FROM gql.execute(g, path ||
        'SET b.score = 7, b.saved_id = ELEMENT_ID(b)
         RETURN COUNT(*), SUM(CAST(b.score AS INTEGER)), COUNT(DISTINCT ELEMENT_ID(b)) GROUP BY ()',
        '{}', 1, 2, 1, 4) AS t(affected bigint, total bigint, saved bigint)),
        'quantified matches aggregate once per affected target, not once per path';
    ASSERT (SELECT count(*) = 2 AND bool_and(saved_id = to_jsonb(id)) FROM gql.query(g,
        path || 'RETURN DISTINCT ELEMENT_ID(b) AS id, b.saved_id ORDER BY id')
        AS t(id text, saved_id jsonb)), 'SET stores an element ID as a JSON string';
    BEGIN
        PERFORM FROM gql.execute(g, path ||
            'SET b.fail = TRUE RETURN COUNT(*) LIMIT 0', '{}', 1, 2, 1, 3) AS t(affected bigint);
        RAISE EXCEPTION 'a grouped write bypassed max_states';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (3)') > 0;
    END;
    BEGIN
        PERFORM FROM gql.execute(g, 'MATCH ()-[]->(b) SET b.fail = TRUE RETURN COUNT(*) LIMIT 0',
            '{}', 1, 1) AS t(affected bigint);
        RAISE EXCEPTION 'a grouped write bypassed max_mutations';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_mutations (1)') > 0;
    END;
    BEGIN
        PERFORM FROM gql.execute(g, 'MATCH ()-[]->(b) SET b.fail = TRUE RETURN COUNT(b) GROUP BY b',
            '{}', 1, 2) AS t(affected bigint);
        RAISE EXCEPTION 'a grouped write bypassed max_rows';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_rows (1)') > 0;
    END;
    ASSERT (SELECT dst = '2' AND total = 12 FROM gql.execute(g,
        'MATCH ()-[e:LINK]->(b) SET e.paged = ELEMENT_ID(b)
         RETURN GRAPH_ID(b), SUM(CAST(e.rank AS INTEGER)) AS total GROUP BY b ORDER BY total DESC LIMIT 1',
        '{}', 1, 3) AS t(dst gql.graphid,total bigint)), 'order the groups, not the mutation images';
    ASSERT (SELECT bool_and(saved = to_jsonb(id)) FROM gql.query(g,
        'MATCH ()-[e:LINK]->(b) RETURN e.paged, ELEMENT_ID(b)') AS t(saved jsonb, id text)),
        'a fixed SET on a directed edge may read its endpoint identity';
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
        'MATCH ()-[]->(b) REMOVE b.score RETURN DISTINCT COUNT(*) GROUP BY b SKIP 1',
        '{}', 1, 2) AS t(affected bigint)), 'distinct groups must collapse before the result page';
    ASSERT NOT EXISTS (SELECT FROM gql.nodes(g) WHERE properties ? 'score' OR properties ? 'fail');
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH (b) SET b.fail = ''bad'' RETURN SUM(CAST(b.fail AS INTEGER)) LIMIT 0',
            '{}', 1, 3) AS t(total bigint);
        RAISE EXCEPTION 'a terminal limit hid an aggregate operand cast failure';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.nodes(g) WHERE properties ? 'fail');
    ASSERT (SELECT affected = 0 AND total IS NULL FROM gql.execute(g,
        'MATCH ()-[e:LINK]->() LIMIT 0 DELETE e RETURN COUNT(*), SUM(CAST(e.rank AS INTEGER))',
        '{}', 1, 1) AS t(affected bigint,total bigint));
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
        'MATCH ()-[e:Missing]->() DELETE e RETURN COUNT(*) GROUP BY e') AS t(affected bigint));
    ASSERT (SELECT deleted = 3 AND total = 21 FROM gql.execute(g,
        'MATCH ()-[e:LINK]->() DELETE e RETURN COUNT(*), SUM(CAST(e.rank AS INTEGER))',
        '{}', 1, 3) AS t(deleted bigint,total bigint)), 'group the old DELETE images';
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE
    g constant text := 'detach "graph';
    deletion constant text := 'MATCH (n WHERE n.`remove` = TRUE) ORDER BY GRAPH_ID(n) LIMIT 2
                               DETACH DELETE n';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g, jsonb_build_object('remove', i <= 2)) FROM generate_series(1,4) AS i;
    PERFORM gql.create_edge(g,'1','2','JOIN');
    PERFORM gql.create_edge(g,'2','1','REVERSE');
    PERFORM gql.create_edge(g,'1','1','LOOP');
    PERFORM gql.create_edge(g,'3','2','INCOMING');
    PERFORM gql.create_edge(g,'3','4','KEEP');
    PERFORM gql.compact(g);
    BEGIN
        PERFORM FROM gql.execute(g, deletion || ' RETURN GRAPH_ID(n) LIMIT 0', '{}', 1, 5)
            AS t(id gql.graphid);
        RAISE EXCEPTION 'incident edges escaped max_mutations with an empty result page';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_mutations (5)') > 0;
    END;
    ASSERT (SELECT count(*) = 4 FROM gql.nodes(g)) AND (SELECT count(*) = 5 FROM gql.edges(g)),
        'the failed detach must undo both native deletes';
    ASSERT (SELECT array_agg((n).id::bigint ORDER BY (n).id) = ARRAY[1,2]::bigint[]
                   AND bool_and((n).properties = '{"remove":true}'::jsonb)
        FROM gql.execute(g, deletion || ' RETURN DISTINCT n', '{}', 2, 6)
        AS t(n gql.node_value)), 'only targeted deleted nodes return their old images';
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[9]::bigint[] FROM gql.edges(g)),
        'a loop and edges shared by both deleted nodes are detached once';
    ASSERT (SELECT count(*) = 1 AND bool_and(edge_ids = ARRAY['9']::gql.graphid[])
        FROM gql.walk(g, '3', 1) WHERE depth = 1),
        'incident deletion must update adjacency';
    ASSERT (SELECT visits = 1 FROM gql.execute(g,
        'MATCH WALK (a)-[:KEEP]->{1}(n) DETACH DELETE n RETURN COUNT(*)', '{}', 1, 2)
        AS t(visits bigint)), 'quantified target selection deletes its incoming edge, not the witness node';
    ASSERT (SELECT array_agg(id::bigint) = ARRAY[3]::bigint[] FROM gql.nodes(g))
        AND NOT EXISTS (SELECT FROM gql.edges(g));
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE
    g constant text := 'delete_many';
    matched constant text := 'MATCH p = ALL SHORTEST (a)-[e:EXPLICIT]->(b)
                              ORDER BY GRAPH_ID(e) LIMIT 1';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g, '{"prior":"a"}');
    PERFORM gql.create_node(g, '{"prior":"b"}');
    PERFORM gql.create_node(g);
    PERFORM gql.create_edge(g, '1', '2', 'EXPLICIT');
    PERFORM gql.create_edge(g, '1', '3', 'IMPLICIT');
    BEGIN
        PERFORM FROM gql.execute(g, matched || ' NODETACH DELETE a, e RETURN COUNT(*)')
            AS t(n bigint);
        RAISE EXCEPTION 'explicit edge deletion bypassed a different incident edge';
    EXCEPTION WHEN restrict_violation THEN NULL;
    END;
    ASSERT (SELECT count(*) = 3 FROM gql.nodes(g)) AND (SELECT count(*) = 2 FROM gql.edges(g));
    BEGIN
        PERFORM FROM gql.execute(g, matched || ' DETACH DELETE a, e RETURN COUNT(*) LIMIT 0',
            '{}', 1, 2) AS t(n bigint);
        RAISE EXCEPTION 'explicit and incident deletes used separate mutation limits';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_mutations (2)') > 0;
    END;
    ASSERT (SELECT count(*) = 3 FROM gql.nodes(g)) AND (SELECT count(*) = 2 FROM gql.edges(g));
    ASSERT (SELECT (a).properties = '{"prior":"a"}' AND (b).properties = '{"prior":"b"}'
                   AND (e).id = '4' AND (e).target = (b).id AND (p).edges[1] = e
        FROM gql.execute(g, matched || ' DETACH DELETE a, e RETURN a, e, b, p', '{}', 1, 3)
        AS t(a gql.node_value, e gql.edge_value, b gql.node_value, p gql.path_value)),
        'mixed targets return one selected witness with its pre-delete values';
    ASSERT NOT EXISTS (SELECT FROM gql.edges(g));
    ASSERT (SELECT n = 1 FROM gql.execute(g,
        'MATCH (one), (also) WHERE GRAPH_ID(one) = 2 AND GRAPH_ID(also) = 2
         DELETE one, also, one RETURN COUNT(*)', '{}', 1, 1) AS t(n bigint)),
         'two variables selecting the same row spend one mutation';
    ASSERT (SELECT array_agg(id::bigint) = ARRAY[3]::bigint[] FROM gql.nodes(g));
    PERFORM gql.create_edge(g, '3', '3', 'LAST');
    ASSERT (SELECT n = 1 FROM gql.execute(g,
        'MATCH (a)-[e:LAST]->(a) NODETACH DELETE a, e RETURN COUNT(*)', '{}', 1, 2) AS t(n bigint)),
        'explicit native edge and node deletes satisfy the endpoint check together';
    ASSERT NOT EXISTS (SELECT FROM gql.nodes(g));
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE
    g constant text := 'edit_many';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g, '{"x":1,"dropped":true}');
    PERFORM gql.create_node(g, '{"x":2,"nested":{"keep":null}}');
    PERFORM gql.create_edge(g, '1', '2', 'LINK', '{"x":3}');
    ASSERT (SELECT ax = '2' AND bx = '3' AND ex = '1' AND (p).nodes[1].properties->'x' = '1'
        FROM gql.execute(g,
        'MATCH p = (a)-[e:LINK]->(b)
         SET a = {x:CASE WHEN b.missing > 0 THEN 1 / 0
                         WHEN NOT b.x <> 2 AND e.x >= 3 THEN b.x * e.x - 5 + PATH_LENGTH(p)
                         ELSE 1 / 0 END},
             b.x = CASE WHEN b.missing IS NULL THEN e.x END, e.x = a.x
         RETURN a.x, b.x, e.x, p', '{}', 1, 3) AS t(ax jsonb, bx jsonb, ex jsonb, p gql.path_value)),
        'all RHS expressions and path values use the pre-update witness';
    ASSERT (SELECT properties = '{"x":2}' FROM gql.nodes(g) WHERE id = '1');
    ASSERT (SELECT changed = 1 FROM gql.execute(g,
        'MATCH (a)-[e:LINK]->(b) REMOVE a.x, b.x, e.x RETURN COUNT(*)', '{}', 1, 3)
        AS t(changed bigint));
    ASSERT (SELECT properties = '{"nested":{"keep":null}}' FROM gql.nodes(g) WHERE id = '2');
    ASSERT (SELECT x = '1' AND y = '2' AND labels = ARRAY['A','B'] FROM gql.execute(g,
        'MATCH (a), (b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 1
         SET a.x = 1, b.y = 2, a:A, b:B RETURN b.x, a.y, LABELS(a)', '{}', 1, 1)
        AS t(x jsonb, y jsonb, labels text[])),
        'disjoint writes through two bindings share the same physical mutation and post-image';
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH (a), (b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 1
             SET a.x = 7, b.x = a.x + 7 RETURN COUNT(*) LIMIT 0', '{}', 1, 1) AS t(n bigint);
        RAISE EXCEPTION 'conflicting physical assignments were silently accepted';
    EXCEPTION WHEN cardinality_violation THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH (a)-[e:LINK]->(b) SET a.y = 7, e.y = 8, b.y = 9 RETURN COUNT(*) LIMIT 0',
            '{}', 1, 2) AS t(n bigint);
        RAISE EXCEPTION 'multiple update targets bypassed max_mutations';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_mutations (2)') > 0;
    END;
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH (a)-[e:LINK]->(b)
             SET a.y = 98, e.y = CASE WHEN a.x IS NOT NULL THEN 10 / 0 ELSE 0 END RETURN COUNT(*) LIMIT 0',
            '{}', 1, 2) AS t(n bigint);
        RAISE EXCEPTION 'division by zero in a selected CASE arm was ignored';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH (a)-[e:LINK]->(b) SET a.y = 98, e.y = a.y || ''x'' RETURN COUNT(*)',
            '{}', 1, 2) AS t(n bigint);
        RAISE EXCEPTION 'a numeric operand was silently coerced to a string';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ASSERT (SELECT properties = '{"x":1,"y":2}' FROM gql.nodes(g) WHERE id = '1');
    ASSERT NOT EXISTS (SELECT FROM gql.edges(g) WHERE properties ? 'y');
    CREATE FUNCTION edit_many.rewrite_labels() RETURNS trigger LANGUAGE plpgsql AS $trigger$
    BEGIN
        NEW.labels := array_append(NEW.labels, 'Trigger');
        RETURN NEW;
    END;
    $trigger$;
    CREATE TRIGGER rewrite_labels BEFORE UPDATE OF properties ON edit_many.nodes
        FOR EACH ROW EXECUTE FUNCTION edit_many.rewrite_labels();
    ASSERT (SELECT src = ARRAY['A','B','Trigger'] AND dst = ARRAY['Other']
        AND saved_labels = '["A","B"]' AND had_label = 'false' AND saved_id = '1'
        FROM gql.execute(g,
            'MATCH (a:A)-[:LINK]->(b)
             SET a.saved_labels = LABELS(a), a.had_label = b IS LABELED Other, a.saved_id = GRAPH_ID(a), b:Other
             RETURN LABELS(a), LABELS(b), a.saved_labels, a.had_label, a.saved_id',
            '{}', 1, 2) AS t(src text[], dst text[], saved_labels jsonb, had_label jsonb, saved_id jsonb)),
        'SET uses old labels for RHS and returns the actual trigger-rewritten images';
    DROP TRIGGER rewrite_labels ON edit_many.nodes;
    PERFORM gql.create_edge(g, '2', '1', 'BACK', '{"x":4}');
    ASSERT (SELECT (a).properties->'y' = '5' AND (b).properties->'y' = '6'
                   AND lengths = 1 AND (edges[1]).id = '3' AND xs = ARRAY[NULL::integer]
        FROM gql.execute(g, 'MATCH (a:A)-[e:LINK]->{1,2}(b)
         SET a.y = 5, b.y = 6 RETURN a, b, GROUP_ELEMENTS(e), CAST(e.x AS INTEGER), COUNT(*) GROUP BY a, b, GROUP_ELEMENTS(e), CAST(e.x AS INTEGER)',
         '{}', 1, 2) AS t(a gql.node_value, b gql.node_value, edges gql.edge_value[], xs integer[], lengths bigint)),
        'quantified writes retain typed group bindings alongside updated elements';
    ASSERT (SELECT members = 1 AND total = 4 AND prior = ARRAY['4'::jsonb] FROM gql.execute(g,
        'MATCH p = (a)-[e:BACK]->{1}(b:A) REMOVE a.y
         RETURN COUNT(e), SUM(CAST(e.x AS INTEGER)), e.x',
        '{}', 1, 1) AS t(members bigint, total bigint, prior jsonb[])),
        'horizontal aggregation and element-wise projection see the same original group';
    BEGIN
        PERFORM FROM gql.execute(g, 'MATCH (a:A)-[:LINK]->{1,2}(b) SET a.y = 7, b.y = 8 RETURN COUNT(*) LIMIT 0',
            '{}', 1, 2, 1, 1) AS t(n bigint);
        RAISE EXCEPTION 'a terminal page concealed the path state bound';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT strpos(SQLERRM, 'max_states (1)') > 0;
    END;
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH p = (slice = (a:A)-[e:LINK|BACK]->{1,2}(b))
             SET a.trail = GRAPH_ID(e), b.inspected = TRUE RETURN COUNT(*) LIMIT 0',
            '{}', 2, 2) AS t(n bigint);
        RAISE EXCEPTION 'distinct group RHS values for the same target did not conflict';
    EXCEPTION WHEN cardinality_violation THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.nodes(g) WHERE properties ?| ARRAY['trail','inspected']);
    ASSERT (SELECT trail = '[3,4]' AND visit = '[1,2,1]' AND hops = '2'
        FROM gql.execute(g,
            'MATCH p = (slice = (a:A)-[e:LINK|BACK]->{1,2}(b))
             ORDER BY PATH_LENGTH(p) DESC LIMIT 1
             SET a.trail = GRAPH_ID(e), a.visit = NODE_IDS(p), a.hops = PATH_LENGTH(slice)
             RETURN a.trail, a.visit, a.hops', '{}', 1, 1)
        AS t(trail jsonb, visit jsonb, hops jsonb)),
        'quantified SET uses the paged group witness and actual subpath offsets';
    ASSERT (SELECT a = '1' AND b = '2' AND via = ARRAY['3']::gql.graphid[]
        FROM gql.execute(g, 'MATCH p = ANY SHORTEST WALK (a:A)-[:LINK]->+(b)
         DETACH DELETE a, b RETURN GRAPH_ID(a), GRAPH_ID(b), EDGE_IDS(p)', '{}', 1, 4)
        AS t(a gql.graphid,b gql.graphid,via gql.graphid[])),
        'finite selector and quantified multi-delete share the original selected witness';
    ASSERT NOT EXISTS (SELECT FROM gql.nodes(g));
    ASSERT NOT EXISTS (SELECT FROM gql.edges(g));
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE
    g constant text := 'edge_edits';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g);
    PERFORM gql.create_node(g);
    PERFORM gql.create_edge(g, '1', '2', 'LINK');
    PERFORM gql.create_edge(g, '2', '1', 'BACK');
    ASSERT (SELECT label = 'Joined' AND previous = '"LINK"' AND ((p).edges[1]).label = 'LINK'
                   AND visit = '[1,2]' AND trail = '[3]'
        FROM gql.execute(g,
            'MATCH p = ()-[e:LINK]->()
             SET e IS Joined, e.previous = LABEL(e), e.visit = NODE_IDS(p), e.trail = EDGE_IDS(p)
             RETURN LABEL(e), e.previous, p, e.visit, e.trail')
        AS t(label text, previous jsonb, p gql.path_value, visit jsonb, trail jsonb)),
        'relabeling updates the original edge and keeps old labels in the witness and RHS';
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH ()-[e:Joined]->(), ()-[other:Joined]->() SET e:A, other:B, e.previous = ''wrong''
             RETURN COUNT(*) LIMIT 0', '{}', 1, 1) AS t(n bigint);
        RAISE EXCEPTION 'conflicting replacements were silently accepted';
    EXCEPTION WHEN cardinality_violation THEN NULL;
    END;
    ASSERT (SELECT label = 'Joined' AND properties->'previous' = '"LINK"' FROM gql.edges(g) WHERE id = '3');
    ASSERT (SELECT count(*) = 1 AND bool_and(label = 'Tagged' AND same = 'Tagged' AND previous = '"Joined"')
        FROM gql.execute(g,
            'MATCH (a)-[e:Joined]->(b)-[:BACK]->{1}(z), ()-[other:Joined]->()
             SET e:Tagged, other:Tagged, other.previous = LABEL(e)
             RETURN LABEL(e), LABEL(other), other.previous', '{}', 1, 1)
        AS t(label text, same text, previous jsonb)),
        'identical edge relabels through aliased quantified witnesses update one row';
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH (a)-[e:Tagged]->() SET e:A&B, a.untouched = FALSE RETURN COUNT(*)') AS t(n bigint);
        RAISE EXCEPTION 'single-label edge was assigned two labels';
    EXCEPTION WHEN cardinality_violation THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.execute(g, 'MATCH ()-[e:Tagged]->() REMOVE e:Tagged RETURN COUNT(*)') AS t(n bigint);
        RAISE EXCEPTION 'single-label edge accepted a label removal';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    ASSERT (SELECT label = 'Tagged' AND properties->'previous' = '"Joined"' FROM gql.edges(g) WHERE id = '3');
    ASSERT NOT EXISTS (SELECT FROM gql.nodes(g) WHERE properties ? 'untouched');
    CREATE FUNCTION edge_edits.rewrite() RETURNS trigger LANGUAGE plpgsql AS $trigger$
    BEGIN
        IF TG_ARGV[0] = 'label' THEN
            NEW.label := NEW.label || '_checked';
        ELSE
            NEW.properties := NEW.properties || '{"checked":true}';
        END IF;
        RETURN NEW;
    END;
    $trigger$;
    CREATE TRIGGER rewrite_label BEFORE UPDATE OF label ON edge_edits.edges
        FOR EACH ROW EXECUTE FUNCTION edge_edits.rewrite('label');
    CREATE TRIGGER rewrite_properties BEFORE UPDATE OF properties ON edge_edits.edges
        FOR EACH ROW EXECUTE FUNCTION edge_edits.rewrite('properties');
    ASSERT (SELECT label = 'Done_checked' AND other_label = 'BACK'
        AND edge_checked IS NULL AND other_checked = 'true' AND prior = '"Tagged:BACK"'
        FROM gql.execute(g, $gql$MATCH ()-[e:Tagged]->(), ()-[other:BACK]->()
            SET e:Done, other.prior = LABEL(e) || ':' || LABEL(other)
            RETURN LABEL(e), LABEL(other), e.checked, other.checked, other.prior$gql$, '{}', 1, 2)
        AS t(label text, other_label text, edge_checked jsonb, other_checked jsonb, prior jsonb)),
        'atomic relabel and property patches fire only their own UPDATE OF triggers and return rewritten rows';
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE
    g constant text := 'rhs_witness';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM FROM gql.execute(g, 'INSERT (:Root {x:1}), ({x:4}), ({x:4}) RETURN COUNT(*)', '{}', 1, 3)
        AS t(n bigint);
    PERFORM gql.create_edge(g, '1', '2', 'STEP');
    PERFORM gql.create_edge(g, '1', '3', 'STEP');
    ASSERT (SELECT n = 2 FROM gql.execute(g,
        'MATCH (a:Root)-[:STEP]->(b) SET a.x = a.x + b.x RETURN COUNT(*)', '{}', 1, 1) AS t(n bigint)),
        'two agreeing matches fit a one-target mutation budget';
    ASSERT (SELECT properties = '{"x":5}' FROM rhs_witness.nodes WHERE id = '1'),
        'multiple matches must not apply the expression twice';
    UPDATE rhs_witness.nodes SET properties = '{"x":6}' WHERE id = '3';
    BEGIN
        PERFORM FROM gql.execute(g,
            'MATCH (a:Root)-[:STEP]->(b) SET a = {x:CAST(a.x + b.x AS INTEGER)}
             RETURN COUNT(*) LIMIT 0', '{}', 1, 1) AS t(n bigint);
        RAISE EXCEPTION 'conflicting replacement values from one target variable were accepted';
    EXCEPTION WHEN cardinality_violation THEN NULL;
    END;
    ASSERT (SELECT properties = '{"x":5}' FROM rhs_witness.nodes WHERE id = '1');
    ASSERT (SELECT x = '11' FROM gql.execute(g,
        'MATCH (a:Root)-[:STEP]->{1,2}(b) ORDER BY CAST(b.x AS INTEGER) DESC LIMIT 1
         SET a.x = a.x + b.x RETURN a.x', '{}', 1, 1, 1, 8) AS t(x jsonb)),
        'a quantified assignment uses the endpoint of the paged witness';
    ASSERT (SELECT saved = '11'::jsonb AND cleared IS NULL FROM gql.execute(g,
        'MATCH (a:Root)
         SET a.spare = CASE a.x WHEN 11 THEN COALESCE(a.optional_age, a.x, 1 / 0) END,
             a.x = NULLIF(a.x, 11)
         RETURN a.spare, a.x') AS t(saved jsonb, cleared jsonb)),
        'CASE forms evaluate against the old row and reuse ordinary NULL assignment';
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE g constant text := 'mutation_without_return';
BEGIN
    PERFORM gql.create_graph(g);
    ASSERT (SELECT n = 1 FROM gql.execute(g, 'INSERT (:Direct);') AS t(n bigint));
    ASSERT (SELECT n = 1 FROM gql.execute(g, 'INSERT (:`Left`)-[:LINK]->(:Origin)',
        '{}', 1, 3) AS t(n bigint)), 'a staged insert counts bindings, not created elements';
    ASSERT (SELECT n = 1 FROM gql.execute(g, 'MATCH (n:Origin) SET n.`value` = 7;') AS t(n bigint));
    ASSERT (SELECT n = 1 FROM gql.execute(g, 'MATCH (n:Origin) WHERE n.`value` = 7 REMOVE n.`value`') AS t(n bigint));
    ASSERT (SELECT n = 0 FROM gql.execute(g, 'MATCH (n:Origin) WHERE n.`value` = 7 DELETE n') AS t(n bigint));
    ASSERT (SELECT n = 1 FROM gql.execute(g, 'MATCH (n:Origin) DETACH DELETE n') AS t(n bigint));
    ASSERT NOT EXISTS (SELECT FROM gql.edges(g));
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n:Direct);') AS t(n bigint);
        RAISE EXCEPTION 'a read accepted a missing RETURN clause';
    EXCEPTION WHEN syntax_error THEN NULL;
    END;
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE
    g constant text := 'mutation_finish';
    suffix text;
BEGIN
    PERFORM gql.create_graph(g);
    ASSERT (SELECT n = 1 FROM gql.execute(g, 'INSERT (:Finished), (:Finished) FINISH;',
        '{}', 1, 2) AS t(n bigint)), 'FINISH preserves the staged INSERT count of bindings';
    ASSERT (SELECT count(*) = 2 FROM gql.nodes(g));
    ASSERT (SELECT n = 2 FROM gql.execute(g, 'MATCH (n:Finished) SET n.`value` = 7 finish',
        '{}', 1, 2) AS t(n bigint));
    ASSERT (SELECT count(*) = 2 FROM gql.nodes(g) WHERE properties->'value' = '7');

    FOREACH suffix IN ARRAY ARRAY['RETURN n', 'LIMIT 1', 'REMOVE n.`value`'] LOOP
        BEGIN
            PERFORM FROM gql.execute(g, 'MATCH (n:Finished) SET n.`value` = 8 FINISH ' || suffix)
                AS t(n bigint);
            RAISE EXCEPTION 'a write accepted % after FINISH', suffix;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;

    ASSERT (SELECT n = 2 FROM gql.execute(g,
        'MATCH (n:Finished) WHERE n.`value` = 7 REMOVE n.`value` FINISH') AS t(n bigint));
    ASSERT NOT EXISTS (SELECT FROM gql.nodes(g) WHERE properties ? 'value');
    ASSERT (SELECT n = 2 FROM gql.execute(g, 'MATCH (n:Finished) DELETE n FINISH') AS t(n bigint));
    ASSERT NOT EXISTS (SELECT FROM gql.nodes(g));
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE
    g constant text := 'string_assignment_bounds';
    maximum constant text := repeat(chr(128578), 131072);
    document jsonb := jsonb_build_object('items', jsonb_build_array(repeat('a', 131072) || ' '));
    params jsonb := jsonb_build_object('doc', document, 'properties', jsonb_build_object('payload', document));
    statement text;
BEGIN
    PERFORM gql.create_graph(g);
    ASSERT (SELECT s = to_jsonb(maximum) FROM gql.execute(g,
        'INSERT (n:Origin {payload: $input}) RETURN n.payload', jsonb_build_object('input', maximum))
        AS t(s jsonb)), 'an INSERT can store a string at the exact character limit';

    FOREACH statement IN ARRAY ARRAY[
        'INSERT (:Other {payload: $doc})',
        'MATCH (n:Origin) SET n.payload = CASE WHEN TRUE THEN $doc END',
        'MATCH (n:Origin) SET n = $properties'
    ] LOOP
        BEGIN
            PERFORM FROM gql.execute(g, statement, params) AS t(n bigint);
            RAISE EXCEPTION 'stored an oversized nested string: %', statement;
        EXCEPTION WHEN string_data_right_truncation THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT count(*) = 1 AND bool_and(properties->'payload' = to_jsonb(maximum))
            FROM gql.nodes(g)), 'failed assignments preserve the prior graph';
    PERFORM gql.drop_graph(g);
END;
$$;
DROP EXTENSION pg_gql;
SELECT 'GQL mutation checks passed (including FINISH)';
