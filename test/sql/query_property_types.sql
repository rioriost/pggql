-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;
CREATE ROLE gql_property_reader;
DO $$
DECLARE g text := 'typed "graph';
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g,'{"rank":1.0,"small":-2147483648,"count":-9223372036854775808,"amount":1.000000000000000001,
        "enabled":true,"text":"null","null_value":null,"tenant":"reader"}');
    PERFORM gql.create_node(g,'{"rank":2,"small":2147483647,"count":9223372036854775807,"amount":1.000000000000000002,
        "enabled":false,"tenant":"reader"}');
    PERFORM gql.create_node(g,'{"rank":null,"count":0,"tenant":"reader"}');
    PERFORM gql.create_node(g,'{"rank":"1","enabled":"true","text":1,"tenant":"other",
        "fraction":9223372036854775807.5,"int_overflow":2147483648,"big_overflow":9223372036854775808,
        "object":{"x":1},"array":[true]}');
    PERFORM gql.create_edge(g,'1','2','LINK','{"score":7.0,"tenant":"reader"}');
    PERFORM gql.create_edge(g,'1','4','LINK','{"score":"invalid","tenant":"reader"}');
    PERFORM gql.create_edge(g,'1','2','LINK','{"score":"invalid","tenant":"other"}');
    PERFORM gql.create_edge(g,'4','2','BACK','{"tenant":"reader"}');
END;
$$;
DO $$
DECLARE
    g text := 'typed "graph';
    ids bigint[];
    actual text;
    test_case record;
    payload text;
    payload_id gql.graphid;
    inserted_text text;
    shortest_cast constant text := 'MATCH ANY SHORTEST WALK p = (a)-[:LINK]->{1,2}(b)
        WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 AND PATH_LENGTH(p) = 2 RETURN CAST(b.rank AS INTEGER)';
    group_path constant text := 'MATCH ALL SHORTEST WALK p = (a)-[e:LINK]->{1,2}(b)
        WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2';
    bfs boolean;
BEGIN
    ASSERT (SELECT a = 1 AND b = '-9223372036854775808'::bigint
        AND d = 1.000000000000000001 AND enabled AND literal_null = 'null'
        AND missing IS NULL AND null_value IS NULL AND original = '1.0'::jsonb AND low = '-2147483648'::integer
        FROM gql.query(g,
            'MATCH (n) WHERE GRAPH_ID(n) = 1
             RETURN CAST(n.rank AS INTEGER), cAsT(n.count as BiGiNt), CAST(n.amount AS DECIMAL),
                    CAST(n.enabled AS BOOLEAN), CAST(n.text AS STRING), CAST(n.absent AS BIGINT),
                    CAST(n.null_value AS INTEGER), n.rank, CAST(n.small AS INTEGER)', '{}', 1)
        AS t(a integer,b bigint,d numeric,enabled boolean,literal_null text,missing bigint,
             null_value integer,original jsonb,low integer));
    ASSERT (SELECT x = '9223372036854775807'::bigint AND NOT enabled AND high = '2147483647'::integer
        FROM gql.query(g,
            'MATCH (n) WHERE GRAPH_ID(n) = 2
             RETURN CAST(n.count AS BIGINT), CAST(n.enabled AS BOOLEAN), CAST(n.small AS INTEGER)')
        AS t(x bigint,enabled boolean,high integer));
    ASSERT (SELECT hits = 1 FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 1 AND CAST(n.enabled AS BOOLEAN) = TRUE
         AND CAST(n.text AS STRING) <> $text RETURN CAST(n.rank AS INTEGER)', '{"text":"unused"}')
        AS t(hits integer));
    SELECT array_agg(id::bigint ORDER BY id) INTO ids FROM gql.query(g,
        'MATCH (n) WHERE CAST(n.amount AS DECIMAL) > $low AND CAST(n.amount AS DECIMAL) <= $high
         AND CAST(n.count AS BIGINT) >= 0 AND CAST(n.amount AS DECIMAL) < 2
         RETURN GRAPH_ID(n)', '{"low":1.000000000000000001,"high":1.000000000000000002}')
        AS t(id gql.graphid);
    ASSERT ids = ARRAY[2]::bigint[], 'decimal comparison must not round very close numbers';
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH (n) WHERE CAST(n.count AS BIGINT) = $nothing RETURN GRAPH_ID(n)', '{"nothing":null}')
        AS t(id gql.graphid)) = 0;
    ASSERT (SELECT count(*) = 1 AND bool_and(x = 0) FROM gql.query(g,
        'MATCH (n) WHERE CAST(n.count AS BIGINT) = $zero RETURN DISTINCT CAST(n.count AS BIGINT)',
        '{"zero":0.0}',1) AS t(x bigint));
    ASSERT (SELECT rank = 7 AND end_rank = 2
        FROM gql.query(g,
            'MATCH (a)-[e:LINK]->(b) WHERE GRAPH_ID(e) = 5
             RETURN CAST(e.score AS INTEGER) AS edge_score, CAST(b.rank AS INTEGER)')
        AS t(rank integer,end_rank integer));
    ASSERT (SELECT score = 7
        FROM gql.query(g,
            'MATCH SHORTEST 2 (a)-[e:LINK]->(b) WHERE GRAPH_ID(b) = 2 AND e.tenant = ''reader''
             RETURN CAST(e.score AS INTEGER)')
        AS t(score integer)), 'fixed selector casts must not read ties or endpoint pairs rejected by WHERE';
    ASSERT (SELECT count(*) = 1 AND bool_and(id = '2' AND rank = 2 AND missing IS NULL)
        FROM gql.query(g,
            'MATCH WALK (a)-[:LINK]->{1}(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2
             RETURN DISTINCT GRAPH_ID(b), CAST(b.rank AS INTEGER), CAST(b.missing AS BIGINT)',
            '{}', 1, 4) AS t(id gql.graphid, rank integer, missing bigint)),
        'strict RETURN casts must run after WHERE and before DISTINCT';
    ASSERT (SELECT count(*) = 1 AND bool_and(score = 7)
        FROM gql.query(g, 'MATCH ALL SHORTEST WALK (a)-[e:LINK]->()-[:BACK]->{0,1}(b)
            WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2 AND e.tenant = ''reader''
            RETURN CAST(e.score AS INTEGER)', '{}', 1) AS t(score integer)),
        'a rejected shortest tie and a longer path must not run a projection cast';
    ASSERT (SELECT total = 7 AND mean = 7
        FROM gql.query(g, 'MATCH ALL SHORTEST WALK (a)-[e:LINK]->()-[:BACK]->{0,1}(b)
            WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2 AND e.tenant = ''reader''
            RETURN SUM(CAST(e.score AS INTEGER)), AVG(CAST(e.score AS DECIMAL))')
        AS t(total bigint,mean numeric)), 'aggregate casts must not run on rejected shortest candidates';
    ASSERT (SELECT visits = 1
        FROM gql.query(g, 'MATCH ALL SHORTEST WALK (a)-[e:LINK]->()-[:BACK]->{0,1}(b)
            WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2 AND e.tenant = ''reader''
            RETURN COUNT(*) GROUP BY CAST(e.score AS INTEGER)')
        AS t(visits bigint)), 'hidden grouping casts must not run on rejected shortest candidates';
    ASSERT (SELECT id = '5'
        FROM gql.query(g, 'MATCH ALL SHORTEST WALK (a)-[e:LINK]->()-[:BACK]->{0,1}(b)
            WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2 AND e.tenant = ''reader''
            RETURN GRAPH_ID(e) ORDER BY CAST(e.score AS INTEGER) LIMIT 1')
        AS t(id gql.graphid)), 'hidden sort casts must not run on rejected shortest candidates';
    ASSERT (SELECT score = 7
        FROM gql.query(g, 'MATCH (a)-[e:LINK]->(b) WHERE GRAPH_ID(a) = 1
            ORDER BY GRAPH_ID(e) LIMIT 1 RETURN CAST(e.score AS INTEGER)')
        AS t(score integer)), 'fixed RETURN casts must run after input paging';
    ASSERT (SELECT score = 7
        FROM gql.query(g, 'MATCH WALK (a)-[e:LINK]->()-[]->{0}(b) WHERE GRAPH_ID(a) = 1
            ORDER BY GRAPH_ID(e) LIMIT 1 RETURN SUM(CAST(e.score AS INTEGER))')
        AS t(score bigint)), 'segmented aggregate casts must run after input paging';
    ASSERT (SELECT id = '2'
        FROM gql.query(g, 'MATCH WALK (a)-[e:LINK]->()-[]->{0}(b) WHERE GRAPH_ID(a) = 1
            ORDER BY GRAPH_ID(e) LIMIT 1 RETURN GRAPH_ID(b)
            ORDER BY SUM(CAST(e.score AS INTEGER)) DESC LIMIT 1')
        AS t(id gql.graphid)), 'hidden sort aggregate casts must run after input paging';
    FOREACH bfs IN ARRAY ARRAY[false,true] LOOP
        PERFORM set_config('pg_gql.enable_shortest_bfs', bfs::text, true);
        ASSERT NOT EXISTS (SELECT FROM gql.query(g, shortest_cast) AS t(rank integer)),
            'a filtered shortest path must not run a projection cast';
        ASSERT (SELECT total = 7 FROM gql.query(g, group_path ||
            ' AND EDGE_IDS(p) = $edges RETURN SUM(CAST(e.score AS INTEGER))',
            '{"edges":[5]}',1) AS t(total bigint)), 'WHERE must reject the malformed shortest tie before casting';
        ASSERT (SELECT total = 2 AND distinct_counts = 1 FROM gql.query(g, group_path ||
            ' RETURN SUM(COUNT(e)), SUM(DISTINCT COUNT(e.score))')
            AS t(total numeric, distinct_counts numeric)),
            'the outer aggregate sees one horizontal result per retained path';
        ASSERT (SELECT total = 7 AND mean = 7 FROM gql.query(g, group_path ||
            ' ORDER BY EDGE_IDS(p) LIMIT 1
              RETURN SUM(SUM(CAST(e.score AS INTEGER))), AVG(MIN(CAST(e.score AS DECIMAL)))'
            ) AS t(total numeric, mean numeric)),
            'typed inner aggregates run only after input paging';
        ASSERT (SELECT id = '2' FROM gql.query(g, group_path ||
            ' AND EDGE_IDS(p) = $edges RETURN GRAPH_ID(b) GROUP BY GRAPH_ID(b)
              ORDER BY AVG(SUM(CAST(e.score AS DECIMAL))) DESC LIMIT 1',
            '{"edges":[5]}') AS t(id gql.graphid)),
            'terminal sorting can use an unprojected outer aggregate';
        ASSERT (SELECT id = '2' FROM gql.query(g, group_path ||
            ' ORDER BY EDGE_IDS(p) LIMIT 1 RETURN GRAPH_ID(b) ORDER BY SUM(CAST(e.score AS INTEGER)) DESC LIMIT 1',
            '{}',1) AS t(id gql.graphid)), 'input paging must reject the malformed tie before a hidden typed aggregate';
        ASSERT (SELECT id = '2' FROM gql.query(g, group_path ||
            ' AND EDGE_IDS(p) = $edges
              ORDER BY SUM(CAST(e.score AS INTEGER)) DESC LIMIT 1 RETURN GRAPH_ID(b)',
            '{"edges":[5]}',1) AS t(id gql.graphid)),
            'a horizontal input sort must cast only matches admitted by the selector and WHERE';
        BEGIN
            PERFORM FROM gql.query(g, group_path ||
                ' ORDER BY EDGE_IDS(p) DESC LIMIT 1 RETURN SUM(SUM(CAST(e.score AS INTEGER))) LIMIT 0')
                AS t(total numeric);
            RAISE EXCEPTION 'terminal LIMIT 0 masked a malformed group property on the input page';
        EXCEPTION WHEN datatype_mismatch THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.query(g, group_path ||
                ' ORDER BY SUM(CAST(e.score AS INTEGER)) DESC LIMIT 1 RETURN GRAPH_ID(b) LIMIT 0')
                AS t(id gql.graphid);
            RAISE EXCEPTION 'a terminal limit masked a malformed horizontal input sort key';
        EXCEPTION WHEN datatype_mismatch THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT total = 7 FROM gql.query(g,
        'MATCH SHORTEST 1 WALK (a)-[e:LINK]->{1,2}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2 RETURN SUM(CAST(e.score AS INTEGER))',
         '{}',1) AS t(total bigint)), 'a ranked-out tie must not run a horizontal cast';
    ASSERT (SELECT hops = 0 AND total IS NULL FROM gql.query(g,
        'MATCH WALK p = (a)-[e:LINK]->{0,1}(b)
         WHERE GRAPH_ID(a) = 1 AND (GRAPH_ID(b) = 1 OR EDGE_IDS(p) = $edges)
         ORDER BY SUM(DISTINCT CAST(e.score AS INTEGER)) ASC NULLS FIRST
         RETURN PATH_LENGTH(p), SUM(DISTINCT CAST(e.score AS INTEGER)) LIMIT 1',
         '{"edges":[5]}',1) AS t(hops int,total bigint)),
        'an empty group sorts as NULL and the terminal window preserves input ordering';
    ASSERT (SELECT matches = 2 AND nonnull = 1 AND total = 7 FROM gql.query(g,
        'MATCH WALK p = (a)-[e:LINK]->{0,1}(b)
         WHERE GRAPH_ID(a) = 1 AND (GRAPH_ID(b) = 1 OR EDGE_IDS(p) = $edges)
         RETURN COUNT(COUNT(e)), COUNT(SUM(CAST(e.score AS INTEGER))), SUM(SUM(CAST(e.score AS INTEGER)))',
         '{"edges":[5]}') AS t(matches bigint, nonnull bigint, total numeric)),
        'zero-hop groups produce an inner COUNT of zero and an inner SUM of null';
    ASSERT ARRAY(SELECT matches FROM gql.query(g,
        'MATCH p = (a)-[e:LINK]->{0,1}(b)
         WHERE GRAPH_ID(a) = 1 AND (GRAPH_ID(b) = 1 OR EDGE_IDS(p) = $edges)
         RETURN COUNT(*) GROUP BY SUM(CAST(e.score AS INTEGER))',
         '{"edges":[5]}') AS t(matches bigint) ORDER BY matches) = ARRAY[1,1]::bigint[],
        'a horizontal expression can be an unprojected group key';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n) RETURN SUM(COUNT(n))') AS t(total numeric);
        RAISE EXCEPTION 'nested vertical aggregation was accepted';
    EXCEPTION WHEN grouping_error THEN NULL;
    END;

    FOR test_case IN SELECT * FROM (VALUES
        ('MATCH (n) WHERE GRAPH_ID(n) = 4 RETURN CAST(n.rank AS INTEGER)','{}','integer','42804'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 4 RETURN CAST(n.enabled AS BOOLEAN)','{}','boolean','42804'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 4 RETURN CAST(n.text AS STRING)','{}','text','42804'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 4 RETURN CAST(n.array AS BOOLEAN)','{}','boolean','42804'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 4 RETURN CAST(n.object AS DECIMAL)','{}','numeric','42804'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 4 RETURN CAST(n.fraction AS BIGINT)','{}','bigint','22023'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 4 RETURN CAST(n.big_overflow AS BIGINT)','{}','bigint','22003'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 4 RETURN CAST(n.int_overflow AS INTEGER)','{}','integer','22003'),
        ('MATCH (n) WHERE CAST(n.rank AS INTEGER) = $rhs RETURN GRAPH_ID(n)','{"rhs":1.5}','gql.graphid','22023'),
        ('MATCH (n) WHERE CAST(n.rank AS INTEGER) = $rhs RETURN GRAPH_ID(n)','{"rhs":2147483648}','gql.graphid','22003'),
        ('MATCH (n) WHERE CAST(n.amount AS DECIMAL) = ''1.0'' RETURN GRAPH_ID(n)','{}','gql.graphid','42804'),
        ('MATCH (n) WHERE CAST(n.enabled AS BOOLEAN) = ''true'' RETURN GRAPH_ID(n)','{}','gql.graphid','42804'),
        ('MATCH (n) WHERE CAST(n.text AS STRING) = TRUE RETURN GRAPH_ID(n)','{}','gql.graphid','42804'),
        ('MATCH (n) WHERE n.rank > 1 RETURN GRAPH_ID(n)','{}','gql.graphid','0A000'),
        ('MATCH (n) WHERE CAST(n.text AS STRING) < ''x'' RETURN GRAPH_ID(n)','{}','gql.graphid','0A000'),
        ('MATCH (a)-[e]->(b) WHERE CAST(e.score AS INTEGER) = 1 RETURN GRAPH_ID(e)','{}','gql.graphid','0A000'),
        ('MATCH WALK (a)-[]->{1}(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN CAST(b.rank AS INTEGER)',
            '{}','integer','42804'),
        ('MATCH WALK (a)-[]->{1}(b) WHERE CAST(b.rank AS INTEGER) = 1 RETURN GRAPH_ID(b)','{}','gql.graphid','0A000'),
        ('MATCH (n) RETURN CAST(n.rank AS DATE)','{}','integer','0A000'),
        ('MATCH (n) RETURN CAST(n.rank AS DECIMAL(8,2))','{}','numeric','42601'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 1 RETURN CAST(n.rank AS INTEGER)','{}','bigint','42804'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 1 RETURN CAST(n.amount AS DECIMAL)','{}','numeric(8,2)','42804'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 1 RETURN SUM(n.rank)','{}','numeric','42804'),
        ('MATCH (n) RETURN GRAPH_ID(n) ORDER BY SUM(n.rank)','{}','gql.graphid','42804'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 1 RETURN SUM(CAST(n.rank AS INTEGER))','{}','integer','42804'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 4 RETURN COUNT(*) GROUP BY CAST(n.rank AS INTEGER)',
            '{}','bigint','42804'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 4 RETURN GRAPH_ID(n) ORDER BY CAST(n.rank AS INTEGER) LIMIT 1',
            '{}','gql.graphid','42804'),
        ('MATCH WALK (a)-[e]->{1}(b) RETURN MAX(CAST(e.score AS INTEGER)) LIMIT 0','{}','integer','42804'),
        ('MATCH WALK (a)-[]->{1}(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4
          RETURN MAX(CAST(b.rank AS INTEGER))','{}','integer','42804'),
        ('MATCH WALK (a)-[]->{1}(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4
          RETURN COUNT(*) GROUP BY CAST(b.rank AS INTEGER)','{}','bigint','42804'),
        ('MATCH WALK (a)-[]->{1}(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4
          RETURN GRAPH_ID(b) ORDER BY CAST(b.rank AS INTEGER) LIMIT 0','{}','gql.graphid','42804'),
        ('MATCH WALK (a)-[]->{1}(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4
          RETURN GRAPH_ID(b) ORDER BY MAX(CAST(b.rank AS INTEGER)) LIMIT 0','{}','gql.graphid','42804'),
        ('MATCH (a)-[e:LINK]->(b) WHERE GRAPH_ID(a) = 1
          ORDER BY CAST(e.score AS INTEGER) LIMIT 1 RETURN GRAPH_ID(e)','{}','gql.graphid','42804'),
        ('MATCH WALK (a)-[e:LINK]->()-[]->{0}(b) WHERE GRAPH_ID(a) = 1
          ORDER BY GRAPH_ID(e) DESC LIMIT 1 RETURN CAST(e.score AS INTEGER) LIMIT 0','{}','integer','42804')
    ) AS cases(statement,parameters,result_type,state)
    LOOP
        actual := NULL;
        BEGIN
            EXECUTE format('SELECT * FROM gql.query($1,$2,$3) AS t(x %s)',test_case.result_type)
                USING g,test_case.statement,test_case.parameters::jsonb;
        EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS actual = RETURNED_SQLSTATE;
        END;
        ASSERT actual IS NOT DISTINCT FROM test_case.state,
            format('query %s returned %s, expected %s',test_case.statement,actual,test_case.state);
    END LOOP;

    SELECT string_agg(md5(i::text),'') INTO payload FROM generate_series(1,3000) AS i;
    SELECT id, value INTO STRICT payload_id, inserted_text FROM gql.execute(g,
        'INSERT (n {large_text: $data}) RETURN GRAPH_ID(n), CAST(n.large_text AS STRING)',
        jsonb_build_object('data',payload),1,1) AS t(id gql.graphid, value text);
    ASSERT inserted_text = payload;
    ASSERT (SELECT value = payload FROM gql.query(g,
        'MATCH (n) WHERE CAST(n.large_text AS STRING) = $data RETURN CAST(n.large_text AS STRING)',
        jsonb_build_object('data',payload),1) AS t(value text)),
        'text casts must preserve native TOAST properties';
    ASSERT (SELECT value = payload FROM gql.query(g,
        'MATCH ALL SHORTEST WALK (n)-[]->{0}()-[]->{0}(n)
         WHERE GRAPH_ID(n) = $id RETURN CAST(n.large_text AS STRING)',
        jsonb_build_object('id',payload_id::bigint),1) AS t(value text)),
        'sorted path matches must preserve TOAST properties through deferred projections';
    ASSERT (SELECT rank = 3 FROM gql.execute(g,
        'MATCH (n) WHERE CAST(n.count AS BIGINT) >= 9223372036854775807
         SET n.rank = 3 RETURN CAST(n.rank AS INTEGER)', '{}',1,1) AS t(rank integer));
    ASSERT (SELECT rank::text = '1' AND text_copy = '"null"'::jsonb
        FROM gql.execute(g, 'MATCH (n) WHERE GRAPH_ID(n) = 1
            SET n.rank_copy = cAsT (n.rank AS INTEGER), n.text = CAST(n.missing AS STRING),
                n.text_copy = CAST(n.text AS STRING), n.null_value = CAST(n.null_value AS BIGINT)
            RETURN n.rank_copy, n.text_copy', '{}',1,1) AS t(rank jsonb, text_copy jsonb)),
        'write casts must store JSON scalars from the pre-update image';
    ASSERT (SELECT NOT properties ?| ARRAY['text','null_value'] FROM gql.nodes(g) WHERE id = '1'),
        'cast of a missing or null property must remove the destination key';
    BEGIN
        PERFORM FROM gql.execute(g, 'MATCH (n) SET n.cast_abort = CAST(n.rank AS INTEGER) RETURN GRAPH_ID(n)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'SET accepted a string as an integer';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.nodes(g) WHERE properties ? 'cast_abort');
    BEGIN
        PERFORM * FROM gql.execute(g,
            'MATCH (n) WHERE GRAPH_ID(n) = 2 SET n.rank = ''wrong'' RETURN CAST(n.rank AS INTEGER) LIMIT 0')
            AS t(rank integer);
        RAISE EXCEPTION 'mutation accepted a failed RETURN cast';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ASSERT (SELECT properties->'rank' = '3'::jsonb FROM gql.nodes(g) WHERE id = '2'),
        'a failed cast after writing must roll back the mutation';
    BEGIN
        PERFORM * FROM gql.execute(g,
            'MATCH (n) WHERE GRAPH_ID(n) = 2 SET CAST(n.rank AS INTEGER) = 4 RETURN GRAPH_ID(n)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'mutation accepted a CAST as an assignment target';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
END;
$$;
ALTER TABLE "typed ""graph".nodes ENABLE ROW LEVEL SECURITY;
ALTER TABLE "typed ""graph".edges ENABLE ROW LEVEL SECURITY;
CREATE POLICY visible_nodes ON "typed ""graph".nodes USING (properties->>'tenant' = 'reader');
CREATE POLICY visible_edges ON "typed ""graph".edges USING (properties->>'tenant' = 'reader');
GRANT USAGE ON SCHEMA gql, "typed ""graph" TO gql_property_reader;
GRANT SELECT ON "typed ""graph"._graph, "typed ""graph".nodes, "typed ""graph".edges
    TO gql_property_reader;
GRANT UPDATE (properties) ON "typed ""graph".nodes TO gql_property_reader;
SET ROLE gql_property_reader;
DO $$
DECLARE g text := 'typed "graph';
BEGIN
    ASSERT (SELECT array_agg(rank ORDER BY rank) FROM gql.query(g,
        'MATCH (n) WHERE CAST(n.rank AS INTEGER) > 0 RETURN CAST(n.rank AS INTEGER)')
        AS t(rank integer)) = ARRAY[1,3], 'RLS-hidden bad values must not throw cast errors';
    ASSERT (SELECT score = 7 AND rank = 3 FROM gql.query(g,
        'MATCH (a)-[e:LINK]->(b) RETURN DISTINCT CAST(e.score AS INTEGER), CAST(b.rank AS INTEGER)')
        AS t(score integer,rank integer)), 'projection must see only matches with visible edges and endpoints';
    ASSERT (SELECT count(*) = 1 AND bool_and(score = 7 AND rank = 3) FROM gql.query(g,
        'MATCH WALK (a)-[e:LINK]->()-[]->{0}(b) WHERE GRAPH_ID(a) = 1
         RETURN CAST(e.score AS INTEGER), CAST(b.rank AS INTEGER)')
        AS t(score integer,rank integer)), 'quantified casts must not see hidden edges or endpoints';
    ASSERT (SELECT score = 7 AND rank = 3 FROM gql.query(g,
        'MATCH WALK (a)-[e:LINK]->()-[]->{0}(b) WHERE GRAPH_ID(a) = 1
         RETURN SUM(CAST(e.score AS INTEGER)), MAX(CAST(b.rank AS INTEGER))')
        AS t(score bigint,rank integer)), 'aggregation must not collect RLS-hidden inputs';
    ASSERT (SELECT count(*) = 1 AND bool_and(total = 7) FROM gql.query(g,
        'MATCH ALL SHORTEST WALK (a)-[e:LINK]->{1,2}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2 RETURN SUM(CAST(e.score AS INTEGER))',
         '{}',1) AS t(total bigint)), 'hidden edges and endpoints must not contribute typed group values';
    ASSERT (SELECT visits = 1 FROM gql.query(g,
        'MATCH WALK (a)-[e:LINK]->()-[]->{0}(b) WHERE GRAPH_ID(a) = 1
         RETURN COUNT(*) GROUP BY CAST(e.score AS INTEGER), CAST(b.rank AS INTEGER)')
        AS t(visits bigint)), 'hidden grouping keys must not read RLS-hidden edges or endpoints';
    ASSERT (SELECT id = '5' FROM gql.query(g,
        'MATCH WALK (a)-[e:LINK]->()-[]->{0}(b) WHERE GRAPH_ID(a) = 1
         RETURN GRAPH_ID(e) ORDER BY CAST(e.score AS INTEGER) LIMIT 1')
        AS t(id gql.graphid)), 'hidden sort casts must not read RLS-hidden edges or endpoints';
    ASSERT (SELECT id = '5' FROM gql.query(g,
        'MATCH WALK (a)-[e:LINK]->()-[]->{0}(b) WHERE GRAPH_ID(a) = 1
         ORDER BY CAST(e.score AS INTEGER) DESC LIMIT 1 RETURN GRAPH_ID(e)')
        AS t(id gql.graphid)), 'input sort keys see only authorized matches';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH WALK (a)-[e:LINK]->()-[]->{0}(b) WHERE GRAPH_ID(a) = 1
         RETURN GRAPH_ID(b) ORDER BY MAX(CAST(e.score AS INTEGER)) DESC LIMIT 1')
        AS t(id gql.graphid)), 'hidden sort aggregates see only authorized matches';
    ASSERT (SELECT count(*) = 2 AND bool_and(touched) FROM gql.execute(g,
        'MATCH (n) WHERE CAST(n.rank AS INTEGER) > 0 SET n.touched = TRUE RETURN CAST(n.touched AS BOOLEAN)',
        '{}',2,2) AS t(touched boolean));
    ASSERT (SELECT affected = 3 AND total = 4 FROM gql.execute(g,
        'MATCH (n) SET n.touched = TRUE RETURN COUNT(*), SUM(CAST(n.rank AS INTEGER))',
        '{}',1,3) AS t(affected bigint,total bigint)), 'write aggregates see only authorized images';
END;
$$;
RESET ROLE;
DO $$
BEGIN
    ASSERT (SELECT NOT properties ? 'touched' FROM "typed ""graph".nodes WHERE id = '4');
END;
$$;
SELECT gql.drop_graph('typed "graph') \gset
REVOKE USAGE ON SCHEMA gql FROM gql_property_reader;
DROP ROLE gql_property_reader;
DROP EXTENSION pg_gql;
SELECT 'GQL typed property checks passed';
