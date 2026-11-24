-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
SET search_path = public, gql;
DO $$
DECLARE g text := 'query "graph';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g, '{"name":"Ada","age":30,"null_value":null}');
    PERFORM gql.create_node(g, '{"name":"Bob","age":40,"truth":true,"nested":{"x":1}}');
    PERFORM gql.create_node(g, '{"name":"Eve","age":-1.5}');
    PERFORM gql.create_edge(g, '1', '2', 'KNOWS', '{"rank":1}');
    PERFORM gql.create_edge(g, '1', '2', 'KNOWS', '{"rank":2}');
    PERFORM gql.create_edge(g, '2', '2', 'LOOP');
    PERFORM gql.create_edge(g, '2', '1', 'BACK');
    PERFORM gql.compact(g);
END;
$$;
DO $$
DECLARE
    g text := 'query "graph';
    ids bigint[];
    names jsonb[];
    node_id text;
    edge_id text;
BEGIN
    SELECT array_agg(id::bigint ORDER BY id) INTO ids
    FROM gql.query(g, 'MATCH (n) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    ASSERT ids = ARRAY[1,2,3]::bigint[];
    SELECT array_agg(name ORDER BY name) INTO names
    FROM gql.query(g, 'mAtCh (n) WHERE n.age <> 40 AND n.name <> ''Eve'' RETURN n.name AS who;')
        AS t(name jsonb);
    ASSERT names = ARRAY['"Ada"'::jsonb];
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH (a)-[e:KNOWS]->(b) WHERE GRAPH_ID(a) = $id RETURN GRAPH_ID(e), b.name, LABEL(e)',
        '{"id":1.0}') AS t(id gql.graphid, name jsonb, label text)
        WHERE name = '"Bob"'::jsonb AND label = 'KNOWS') = 2;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH (a)-[:KNOWS]->(b) RETURN DISTINCT GRAPH_ID(b)') AS t(id gql.graphid)) = 1;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH (b)<-[e:KNOWS]-(a) WHERE a.age = 30 RETURN GRAPH_ID(b)') AS t(id gql.graphid)) = 2;
    ASSERT (SELECT id FROM gql.query(g,
        'MATCH (n)-[e]->(n) RETURN GRAPH_ID(e)') AS t(id gql.graphid)) = '6';
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH ()-[e]->() WHERE LABEL(e) = $label RETURN GRAPH_ID(e)', '{"label":"BACK"}')
        AS t(id gql.graphid)) = 1;
    SELECT t.node_id, t.edge_id INTO STRICT node_id, edge_id FROM gql.query(g,
        'MATCH ()-[e]->(b) WHERE GRAPH_ID(e) = 4 RETURN ELEMENT_ID(b), ELEMENT_ID(e)')
        AS t(node_id text, edge_id text);
    ASSERT node_id <> edge_id;
    ASSERT (SELECT array_agg(id) = ARRAY['4']::gql.graphid[] FROM gql.query(g,
        'MATCH ()-[e:KNOWS WHERE ELEMENT_ID(e) = $edge]->(b)
         WHERE ELEMENT_ID(b) = $node RETURN GRAPH_ID(e)',
        jsonb_build_object('edge',edge_id,'node',node_id),1) AS t(id gql.graphid)),
        'the string identifier must select the same edge even when a parallel edge exists';
    ASSERT (SELECT dst = node_id AND visits = 2 AND first_edge = edge_id AND last_edge <> edge_id
        FROM gql.query(g,
            'MATCH (a)-[e]->(b)
             WHERE ELEMENT_ID(a) <> ELEMENT_ID(b) AND ELEMENT_ID(e) IS NOT NULL
             RETURN ELEMENT_ID(b) AS dst, COUNT(DISTINCT ELEMENT_ID(e)) AS visits,
                    MIN(ELEMENT_ID(e)), MAX(ELEMENT_ID(e))
             GROUP BY ELEMENT_ID(b) ORDER BY visits DESC, dst LIMIT 1', '{}', 1)
        AS t(dst text, visits bigint, first_edge text, last_edge text));
    IF EXISTS (SELECT FROM pg_collation WHERE collprovider = 'i') THEN
        CREATE COLLATION query_identity_cmp
            (provider = icu, locale = 'und', deterministic = false, rules = '&1=2');
        ASSERT (SELECT count(*) = 3 AND count(DISTINCT id) = 2 FROM gql.query(g,
            'MATCH WALK (n)-[]->{0}(n) RETURN DISTINCT ELEMENT_ID(n)')
            AS t(id text COLLATE query_identity_cmp)),
            'quantified DISTINCT must not merge identities under the SQL output collation';
        ASSERT (SELECT count(*) = 3 FROM gql.execute(g,
            'MATCH (n) REMOVE n.identity_probe RETURN DISTINCT ELEMENT_ID(n)')
            AS t(id text COLLATE query_identity_cmp)),
            'mutation DISTINCT must not merge identities under the SQL output collation';
        DROP COLLATION query_identity_cmp;
    END IF;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH p = (n) RETURN ELEMENT_ID(p)') AS t(id text);
        RAISE EXCEPTION 'ELEMENT_ID accepted a path variable';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH (n) WHERE n.missing = NULL RETURN GRAPH_ID(n)') AS t(id gql.graphid)) = 0;
    ASSERT (SELECT bool_and(absent IS NULL AND explicit_null IS NULL)
        FROM gql.query(g, 'MATCH (n) RETURN n.missing, n.null_value')
        AS t(absent jsonb, explicit_null jsonb));
    ASSERT (SELECT id FROM gql.query(g,
        'MATCH (n) WHERE n.age = -1.5 RETURN GRAPH_ID(n)') AS t(id gql.graphid)) = '3';
    ASSERT (SELECT id FROM gql.query(g,
        'MATCH (n) WHERE n.truth = TRUE AND n.nested = $object RETURN GRAPH_ID(n)',
        '{"object":{"x":1}}') AS t(id gql.graphid)) = '2';
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH (n) WHERE n.name = $name RETURN GRAPH_ID(n)',
        jsonb_build_object('name', '''; DROP SCHEMA gql CASCADE; --'))
        AS t(id gql.graphid)) = 0;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH (n) RETURN GRAPH_ID(n)', '{}', 3) AS t(id gql.graphid)) = 3;
    ASSERT (SELECT count(*) FROM gql.query(g,
        rpad('MATCH (n) RETURN GRAPH_ID(n)',65536,' ')) AS t(id gql.graphid)) = 3;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = $id RETURN GRAPH_ID(n)',
        '{"id":9223372036854775807}') AS t(id gql.graphid)) = 0;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH (n) WHERE n.name = ''O''''Brien'' RETURN GRAPH_ID(n)') AS t(id gql.graphid)) = 0;
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 1 OR GRAPH_ID(n) = 2 AND NOT n.truth = TRUE RETURN GRAPH_ID(n)')
        AS t(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (n) WHERE (GRAPH_ID(n) = 1 OR GRAPH_ID(n) = 2) AND NOT n.truth = TRUE RETURN GRAPH_ID(n)')
        AS t(id gql.graphid));
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[1,2]::bigint[] FROM gql.query(g,
        'MATCH (n) WHERE n.null_value IS NULL AND (n.truth IS NOT NULL OR n.name = ''Ada'') RETURN GRAPH_ID(n)')
        AS t(id gql.graphid));
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH (not) WHERE NOT not . truth IS NULL AND CAST(not.missing AS INTEGER) IS NULL RETURN GRAPH_ID(not)')
        AS t(id gql.graphid));
    ASSERT (SELECT id = '3' AND truth IS NULL FROM gql.query(g,
        'MATCH (n) RETURN CAST(n.truth AS BOOLEAN) AS flag, GRAPH_ID(n)
         ORDER BY flag DESCENDING NULLS LAST, GRAPH_ID(n) DESC SKIP $skip LIMIT $take',
        '{"skip":1.0,"take":1}',1) AS t(truth boolean,id gql.graphid)),
        'sort by RETURN aliases and expressions before selecting the page';
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH ()-[]->(b) RETURN DISTINCT GRAPH_ID(b) AS id ORDER BY id DESC OFFSET 1 LIMIT 1',
        '{}',1) AS t(id gql.graphid)), 'terminal paging follows DISTINCT';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH (n) RETURN GRAPH_ID(n) ORDER BY n.age DESC LIMIT 1',
        '{}',1) AS t(id gql.graphid)), 'a raw property can order a page without becoming a result column';
    ASSERT (SELECT id = '5' FROM gql.query(g,
        'MATCH ()-[e]->(b) RETURN GRAPH_ID(e) AS id
         ORDER BY CAST(b.age AS INTEGER) DESC, id OFFSET 1 LIMIT 1',
        '{}',1) AS t(id gql.graphid)), 'a hidden sort cast must not read an unmatched node';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (n) RETURN GRAPH_ID(n) OFFSET 0x7fff_ffff_ffff_ffff') AS t(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (n) RETURN GRAPH_ID(n) LIMIT 0') AS t(id gql.graphid));
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH ()-[]->(b) OFFSET 3 RETURN DISTINCT GRAPH_ID(b)', '{}',1)
        AS t(id gql.graphid)) = 1, 'input OFFSET counts matches before DISTINCT';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH (n) ORDER BY n.age SKIP $skip LIMIT $size
         RETURN GRAPH_ID(n) AS id ORDER BY id DESC LIMIT 1', '{"skip":1,"size":2}',1)
        AS t(id gql.graphid)), 'input and result windows sort and page independently';
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH (n) ORDER BY n.age DESC RETURN GRAPH_ID(n) OFFSET 1 LIMIT 1', '{}',1)
        AS t(id gql.graphid)), 'a plain RETURN retains input order for terminal paging';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH (n) ORDER BY GRAPH_ID(n) SKIP 0b_1 LIMIT 0o1 RETURN GRAPH_ID(n) OFFSET 0_0 LIMIT 01', '{}',1)
        AS t(id gql.graphid)), 'pages accept base-prefixed and separated unsigned integer literals';
    ASSERT (SELECT visits = 0 FROM gql.query(g,
        'MATCH (n) LIMIT 0 RETURN COUNT(*)', '{}',1) AS t(visits bigint)),
        'an empty input page still returns a global aggregate row';
    ASSERT (SELECT visits = 3 AND ranked = 2 AND targets = 1 FROM gql.query(g,
        'MATCH ()-[e]->(b) WHERE GRAPH_ID(b) = 2
         RETURN COUNT(*) AS visits, COUNT(e.rank), COUNT(DISTINCT b) GROUP BY ()',
        '{}',1) AS t(visits bigint,ranked bigint,targets bigint));
    ASSERT (SELECT visits = 0 FROM gql.query(g,
        'MATCH (n:Missing) RETURN COUNT(*) GROUP BY ()') AS t(visits bigint));
    ASSERT (SELECT visits = 3 AND id = '2' AND name = 'Bob' FROM gql.query(g,
        'MATCH ()-[]->(b)
         RETURN COUNT(*) AS visits, GRAPH_ID(b) AS id, CAST(b.name AS STRING) AS name
         GROUP BY id, name ORDER BY visits DESC LIMIT 1', '{}',1)
        AS t(visits bigint,id gql.graphid,name text));
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH ()-[]->(b) RETURN GRAPH_ID(b) AS id GROUP BY id') AS t(id gql.graphid)) = 2;
    ASSERT (SELECT array_agg(visits ORDER BY visits) FROM gql.query(g,
        'MATCH ()-[]->(b) RETURN b.missing, COUNT(*) GROUP BY b')
        AS t(missing jsonb,visits bigint)) = ARRAY[1,3]::bigint[],
        'equal projected values must not merge different node identities';
    ASSERT (SELECT visits = 2 AND label = 'KNOWS' FROM gql.query(g,
        'MATCH ()-[e:KNOWS]-() RETURN LABEL(e), COUNT(*) AS visits
         GROUP BY e ORDER BY GRAPH_ID(e) LIMIT 1', '{}', 1)
        AS t(label text,visits bigint)), 'each parallel edge is its own group across orientations';
    ASSERT (SELECT array_agg(visits ORDER BY visits) FROM gql.query(g,
        'MATCH ()-[]->(b) RETURN COUNT(*) GROUP BY CAST(b.age AS INTEGER)')
        AS t(visits bigint)) = ARRAY[1,3]::bigint[],
        'a hidden cast key must not read the isolated node with a fractional age';
    ASSERT (SELECT visits = 1 FROM gql.query(g,
        'MATCH ()-[]->(b) RETURN COUNT(*) GROUP BY CAST(b.age AS INTEGER)
         ORDER BY CAST(b.age AS INTEGER) LIMIT 1', '{}',1) AS t(visits bigint)),
        'a grouped page can order by its unprojected cast key';
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) FROM gql.query(g,
        'MATCH ()-[e]->(b) RETURN GRAPH_ID(b) AS id GROUP BY id, e.rank')
        AS t(id gql.graphid)) = ARRAY[1,2,2,2]::bigint[],
        'unprojected keys partition even a RETURN with no aggregate';
    ASSERT (SELECT visits = 2 FROM gql.query(g,
        'MATCH ()-[e]->() RETURN DISTINCT COUNT(*) AS visits
         GROUP BY e.rank ORDER BY visits OFFSET 1 LIMIT 1', '{}',1) AS t(visits bigint)),
        'the two singleton groups collapse before pagination; the null group has two matches';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (n:Missing) RETURN COUNT(*) GROUP BY n.age') AS t(visits bigint));
    ASSERT (SELECT visits = 3 AND id = '2' FROM gql.query(g,
        'MATCH ()-[]->(b) RETURN GRAPH_ID(b) AS id, COUNT(*) ORDER BY COUNT(*) DESC LIMIT 1',
        '{}',1) AS t(id gql.graphid,visits bigint));
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH ()-[]->(b) RETURN GRAPH_ID(b) AS id ORDER BY COUNT(*) DESC, id LIMIT 1',
        '{}',1) AS t(id gql.graphid)),
        'an unprojected vertical sort aggregate establishes implicit grouping';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH ()-[]->(b) RETURN GRAPH_ID(b) AS id GROUP BY id
         ORDER BY SUM(CAST(b.age AS INTEGER)) DESC LIMIT 1', '{}',1) AS t(id gql.graphid)),
        'a hidden aggregate cast sees joined matches, not the isolated fractional age';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH ()-[e]->(b) RETURN GRAPH_ID(b) AS id GROUP BY id
         ORDER BY COUNT(DISTINCT e.rank) DESC LIMIT 1', '{}',1) AS t(id gql.graphid));
    ASSERT (SELECT unique_ages = 70 AND mean_age = 37.5 AND first_name = 'Ada'
                   AND best_rank = 2 AND total_age = 150 FROM gql.query(g,
        'MATCH ()-[e]->(b)
         RETURN SUM(DISTINCT CAST(b.age AS INTEGER)), AVG(ALL CAST(b.age AS BIGINT)),
                MIN(CAST(b.name AS STRING)), MAX(CAST(e.rank AS INTEGER)), SUM(CAST(b.age AS BIGINT))
         GROUP BY ()', '{}', 1)
        AS t(unique_ages bigint, mean_age numeric, first_name text, best_rank integer, total_age numeric));
    ASSERT (SELECT total IS NULL AND mean IS NULL FROM gql.query(g,
        'MATCH (n:Missing) RETURN SUM(CAST(n.age AS INTEGER)), AVG(CAST(n.age AS DECIMAL))')
        AS t(total bigint, mean numeric)), 'implicit global aggregation returns null on empty input';
    ASSERT (SELECT id = '2' AND total = 120 FROM gql.query(g,
        'MATCH ()-[]->(b) RETURN GRAPH_ID(b), SUM(CAST(b.age AS INTEGER)) AS total
         ORDER BY SUM(CAST(b.age AS INTEGER)) DESC LIMIT 1', '{}', 1)
        AS t(id gql.graphid, total bigint));
END;
$$;
DO $$
DECLARE g constant text := 'query "graph';
BEGIN
    ASSERT (SELECT (node).id = '1' AND (node).graph = g AND (node).labels = ARRAY[]::text[]
                   AND (node).properties = '{"name":"Ada","age":30,"null_value":null}'::jsonb
            FROM gql.query(g, 'MATCH (n) WHERE GRAPH_ID(n) = 1 RETURN n')
            AS t(node gql.node_value));
    ASSERT (SELECT (edge).id = '4' AND (edge).graph = g AND (edge).source = '1'
                   AND (edge).target = '2' AND (edge).label = 'KNOWS'
                   AND (edge).properties = '{"rank":1}'::jsonb
            FROM gql.query(g, 'MATCH ANY SHORTEST (b)<-[e:KNOWS]-(a) RETURN e')
            AS t(edge gql.edge_value)), 'ranked incoming matches preserve stored direction';
    ASSERT ARRAY(SELECT (node).id::bigint FROM gql.query(g,
            'MATCH ()-[]->(b) RETURN DISTINCT b AS node ORDER BY node DESC LIMIT 2')
            AS t(node gql.node_value)) = ARRAY[2,1]::bigint[];
    ASSERT (SELECT (node).id = '2' AND name = '"Bob"'::jsonb AND visits = 3 AND unique_nodes = 1
            FROM gql.query(g, 'MATCH ()-[]->(b)
                RETURN b AS node, b.name, COUNT(*), COUNT(DISTINCT b)
                GROUP BY node ORDER BY GRAPH_ID(b) DESC LIMIT 1')
            AS t(node gql.node_value, name jsonb, visits bigint, unique_nodes bigint));
    ASSERT ARRAY(SELECT visits FROM gql.query(g,
            'MATCH ()-[]->(b) RETURN b, COUNT(*) ORDER BY b')
            AS t(node gql.node_value, visits bigint)) = ARRAY[1,3]::bigint[];
    BEGIN
        PERFORM FROM gql.execute(g, 'MATCH p = (n)-[]->() SET n.unexpected = TRUE RETURN p') AS t(v gql.path_value);
        RAISE EXCEPTION 'SET RETURN accepted a path that does not depend uniquely on its target';
    EXCEPTION WHEN feature_not_supported THEN
        ASSERT SQLERRM = 'GQL mutation RETURN can reference only the target in this MATCH';
    END;
END;
$$;
DO $$
DECLARE
    text_query text;
    columns text;
    row_count bigint;
    actual text;
    test_case record;
BEGIN
    FOR test_case IN SELECT * FROM (VALUES
        ('MATCH (n) RETURN GRAPH_ID(m)', '42703'),
        ('MATCH (n WHERE n.age = missing.age) RETURN GRAPH_ID(n)', '42703'),
        ('MATCH (n WHERE n.age = GRAPH_ID(n)) RETURN GRAPH_ID(n)', '42804'),
        ('MATCH (n)-[n]->(b) RETURN GRAPH_ID(n)', '42712'),
        ('MATCH (n) RETURN LABEL(n)', '42804'),
        ('MATCH (n) RETURN n', '42804'),
        ('MATCH p = (n) RETURN p', '42804'),
        ('MATCH (n) WHERE n IS NOT NULL RETURN GRAPH_ID(n)', '0A000'),
        ('MATCH (n) RETURN MIN(n)', '0A000'),
        ('MATCH (n) RETURN GRAPH_ID(n); DROP SCHEMA gql CASCADE', '0A000'),
        ('MATCH (n) WHERE GRAPH_ID(n) = $missing RETURN GRAPH_ID(n)', '22023'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 1.5 RETURN GRAPH_ID(n)', '22023'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 0 RETURN GRAPH_ID(n)', '22023'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 9223372036854775808 RETURN GRAPH_ID(n)', '22003'),
        ('MATCH (n) WHERE GRAPH_ID(n) = ''1'' RETURN GRAPH_ID(n)', '42804'),
        ('MATCH (n) WHERE ELEMENT_ID(n) = 1 RETURN GRAPH_ID(n)', '42804'),
        ('MATCH (n) RETURN ELEMENT_ID(n.age)', '42601'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 01 RETURN GRAPH_ID(n)', '42601'),
        ('MATCH (n) WHERE n.name = ''unterminated RETURN GRAPH_ID(n)', '42601'),
        ('MATCH (n) WHERE n.age > 1 RETURN GRAPH_ID(n)', '0A000'),
        ('MATCH (n) RETURN DISTINCT GRAPH_ID(n) ORDER BY n.age', '0A000'),
        ('MATCH (n) RETURN GRAPH_ID(n) ORDER BY missing.age', '42703'),
        ('MATCH (n) RETURN COUNT(*) GROUP BY n.age ORDER BY n.name', '42803'),
        ('MATCH (n) RETURN GRAPH_ID(n) ORDER BY n.age, COUNT(*)', '42803'),
        ('MATCH (n) RETURN GRAPH_ID(n) GROUP BY ()', '42803'),
        ('MATCH (n) RETURN GRAPH_ID(n) GROUP BY n.age', '42803'),
        ('MATCH (n) RETURN COUNT(*) GROUP BY missing.age', '42703'),
        ('MATCH (n) RETURN GRAPH_ID(n), n.age AS age GROUP BY age', '42803'),
        ('MATCH (n) RETURN COUNT(*) AS visits GROUP BY visits', '42803'),
        ('MATCH (n) RETURN SUM(*)', '42601'),
        ('MATCH (n) RETURN DISTINCT MIN(CAST(n.age AS DECIMAL)) ORDER BY MAX(CAST(n.age AS DECIMAL))', '0A000'),
        ('MATCH (n) RETURN GRAPH_ID(n) AS id, n.age AS id ORDER BY id', '42702'),
        ('MATCH (n) RETURN GRAPH_ID(n) LIMIT 1.0', '42601'),
        ('MATCH (n) ORDER BY id RETURN GRAPH_ID(n) AS id', '42703'),
        ('MATCH (n) ORDER BY COUNT(*) RETURN GRAPH_ID(n)', '0A000'),
        ('MATCH (n) OFFSET $missing LIMIT 0 RETURN GRAPH_ID(n)', '22023'),
        ('MATCH (n) RETURN GRAPH_ID(n) OFFSET -1', '42601'),
        ('MATCH (n) RETURN GRAPH_ID(n) OFFSET $missing LIMIT 0', '22023'),
        ('MATCH (n) RETURN GRAPH_ID(n) LIMIT 0x8000_0000_0000_0000', '22003'),
        ('MATCH (n) RETURN GRAPH_ID(n) LIMIT 0b102', '42601'),
        ('MATCH (n) RETURN GRAPH_ID(n) LIMIT 1__0', '42601'),
        ('MATCH (n) WHERE NOT (n.name IS NULL OR ) RETURN GRAPH_ID(n)', '42601'),
        ('MATCH (n) WHERE n.name IS NOT TRUE RETURN GRAPH_ID(n)', '42601'),
        ('MATCH (n) WHERE n.name IS NOT NULL OR GRAPH_ID(n) = $missing RETURN GRAPH_ID(n)', '22023')
    ) AS cases(query, state)
    LOOP
        actual := NULL;
        BEGIN
            PERFORM * FROM gql.query('query "graph', test_case.query) AS t(id gql.graphid);
        EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS actual = RETURNED_SQLSTATE;
        END;
        ASSERT actual IS NOT DISTINCT FROM test_case.state,
            format('query %s returned SQLSTATE %s, expected %s',
                test_case.query, actual, test_case.state);
    END LOOP;
    FOR test_case IN SELECT * FROM (VALUES
        ('null','22023'), ('-1','22023'), ('0.5','22023'), ('"1"','42804')
    ) AS cases(count, state)
    LOOP
        actual := NULL;
        BEGIN
            PERFORM FROM gql.query('query "graph', 'MATCH (n) RETURN GRAPH_ID(n) LIMIT $count',
                jsonb_build_object('count',test_case.count::jsonb)) AS t(id gql.graphid);
        EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS actual = RETURNED_SQLSTATE;
        END;
        ASSERT actual IS NOT DISTINCT FROM test_case.state;
    END LOOP;
    BEGIN
        PERFORM * FROM gql.query('query "graph', 'MATCH (n) RETURN n.name') AS t(name text);
        RAISE EXCEPTION 'accepted a wrong result type';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.query('query "graph', 'MATCH (n) RETURN GRAPH_ID(n)', '{}', 2)
            AS t(id gql.graphid);
        RAISE EXCEPTION 'silently truncated the result';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.query('query "graph', 'MATCH (n) RETURN GRAPH_ID(n)', '[]')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted a non-object parameter map';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.query('query "graph',
            rpad('MATCH (n) RETURN GRAPH_ID(n)',65537,' ')) AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted an oversized query';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.query('query "graph', 'MATCH (n) RETURN GRAPH_ID(n)',
            jsonb_build_object('large', repeat('x',1048576))) AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted oversized parameters';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT count(*) FROM gql.query('query "graph',
        'MATCH (n) RETURN GRAPH_ID(n)') AS t(id gql.graphid)) = 3;
    SELECT string_agg('GRAPH_ID(n)', ',') INTO text_query FROM generate_series(1,64);
    SELECT string_agg(format('c%s gql.graphid', i), ',') INTO columns FROM generate_series(1,64) AS i;
    EXECUTE format('SELECT count(*) FROM gql.query(%L,%L) AS t(%s)',
        'query "graph', 'MATCH (n) RETURN ' || text_query, columns) INTO row_count;
    ASSERT row_count = 3;
    BEGIN
        EXECUTE format('SELECT * FROM gql.query(%L,%L) AS t(%s)',
            'query "graph', 'MATCH (n) RETURN ' || text_query || ',GRAPH_ID(n)', columns);
        RAISE EXCEPTION 'accepted more than 64 projections';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    SELECT string_agg('GRAPH_ID(n) = 1', ' AND ') INTO text_query FROM generate_series(1,32);
    ASSERT (SELECT count(*) FROM gql.query('query "graph',
        'MATCH (n) WHERE ' || text_query || ' RETURN GRAPH_ID(n)') AS t(id gql.graphid)) = 1;
    BEGIN
        PERFORM * FROM gql.query('query "graph',
            'MATCH (n) WHERE ' || text_query || ' OR n.missing IS NULL RETURN GRAPH_ID(n)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted more than 32 filters';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    text_query := repeat('NOT (', 16) || 'GRAPH_ID(n) = 1' || repeat(')', 16);
    ASSERT (SELECT id = '1' FROM gql.query('query "graph',
        'MATCH (n) WHERE ' || text_query || ' RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    BEGIN
        PERFORM * FROM gql.query('query "graph',
            'MATCH (n) WHERE NOT ' || text_query || ' RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted more than 32 levels of WHERE nesting';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    WITH made AS MATERIALIZED (
        SELECT gql.create_node('query "graph') AS id
    )
    SELECT count(*) INTO row_count FROM made CROSS JOIN LATERAL
        gql.query('query "graph', 'MATCH (n) WHERE GRAPH_ID(n) = $id RETURN GRAPH_ID(n)',
            jsonb_build_object('id', made.id::bigint)) AS t(id gql.graphid);
    ASSERT row_count = 0, 'GQL must use the outer statement snapshot';
    ASSERT (SELECT count(*) FROM gql.query('query "graph',
        'MATCH (n) RETURN GRAPH_ID(n)') AS t(id gql.graphid)) = 4;
END;
$$;
DO $$
BEGIN
    PERFORM gql.create_node('query "graph',
        jsonb_build_object('payload', repeat(md5(i::text),64)))
    FROM generate_series(1,257) AS i;
END;
$$;
SET work_mem = '64kB';
SET temp_file_limit = 0;
DO $$
BEGIN
    BEGIN
        PERFORM * FROM gql.query('query "graph', 'MATCH (n) RETURN n.payload') AS t(value jsonb);
        RAISE EXCEPTION 'GQL did not exercise the spill path';
    EXCEPTION WHEN configuration_limit_exceeded THEN NULL;
    END;
END;
$$;
RESET temp_file_limit;
DO $$
DECLARE
    rows bigint;
    bytes bigint;
BEGIN
    SELECT count(value), sum(octet_length(value #>> '{}')) INTO rows, bytes
    FROM gql.query('query "graph', 'MATCH (n) RETURN n.payload') AS t(value jsonb);
    ASSERT rows = 257 AND bytes = 257 * 2048;
END;
$$;
RESET work_mem;
DO $$ BEGIN PERFORM gql.drop_graph('query "graph'); END $$;
DROP EXTENSION pg_gql;
SELECT 'GQL query checks passed';
