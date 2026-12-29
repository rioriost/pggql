-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;
-- Also cover aggregate typing and ordering under legacy grouping.
SET pg_gql.legacy_return_grouping = on;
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
             RETURN CAST(n.rank AS INT), cAsT(n.`count` as BiGiNt), CAST(n.amount AS DECIMAL),
                    CAST(n.enabled AS BOOL), CAST(n.text AS VARCHAR), CAST(n.absent AS BIGINT),
                    CAST(n.null_value AS INTEGER), n.rank, CAST(n.`small` AS signed INTEGER)', '{}', 1)
        AS t(a integer,b bigint,d numeric,enabled boolean,literal_null text,missing bigint,
             null_value integer,original jsonb,low integer));
    ASSERT (SELECT x = '9223372036854775807'::bigint AND NOT enabled AND high = '2147483647'::integer
        FROM gql.query(g,
            'MATCH (n) WHERE GRAPH_ID(n) = 2
             RETURN CAST(n.`count` AS BIGINT), CAST(n.enabled AS BOOLEAN), CAST(n.`small` AS INTEGER)')
        AS t(x bigint,enabled boolean,high integer));
    ASSERT (SELECT hits = 1 FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 1 AND CAST(n.enabled AS BOOLEAN) = TRUE
         AND CAST(n.text AS STRING) <> $text RETURN CAST(n.rank AS INTEGER)', '{"text":"unused"}')
        AS t(hits integer));
    SELECT array_agg(id::bigint ORDER BY id) INTO ids FROM gql.query(g,
        'MATCH (n) WHERE CAST(n.amount AS DECIMAL) > $low AND CAST(n.amount AS DECIMAL) <= $high
         AND CAST(n.`count` AS BIGINT) >= 0 AND CAST(n.amount AS DECIMAL) < 2
         RETURN GRAPH_ID(n)', '{"low":1.000000000000000001,"high":1.000000000000000002}')
        AS t(id gql.graphid);
    ASSERT ids = ARRAY[2]::bigint[], 'decimal comparison must not round very close numbers';
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH (n) WHERE CAST(n.`count` AS BIGINT) = $`nothing` RETURN GRAPH_ID(n)', '{"nothing":null}')
        AS t(id gql.graphid)) = 0;
    ASSERT (SELECT count(*) = 1 AND bool_and(x = 0) FROM gql.query(g,
        'MATCH (n) WHERE CAST(n.`count` AS BIGINT) = $zero RETURN DISTINCT CAST(n.`count` AS BIGINT)',
        '{"zero":0.0}',1) AS t(x bigint));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 1
           AND (CAST(n.rank AS INTEGER) = $fraction OR CAST(n.rank AS INTEGER) = $wide)
         RETURN GRAPH_ID(n)', '{"fraction":1.5,"wide":2147483648}') AS t(id gql.graphid)),
        'a fractional or out-of-range parameter compares unequal rather than failing an implicit cast';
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
        ASSERT (SELECT NOT least_bool AND greatest_bool FROM gql.query(g, group_path ||
            ' AND EDGE_IDS(p) = $edges
              RETURN MIN(CASE WHEN CAST(e.score AS INTEGER) < 0 THEN TRUE ELSE FALSE END) AS lo,
                     MAX(e.score > 0) AS hi',
            '{"edges":[5]}',1) AS t(least_bool boolean, greatest_bool boolean)),
            'horizontal extrema also infer Boolean types for conditional member expressions';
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
        ('MATCH (n) WHERE GRAPH_ID(n) = 4 RETURN CAST(n.`array` AS BOOLEAN)','{}','boolean','42804'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 4 RETURN CAST(n.object AS DECIMAL)','{}','numeric','42804'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 4 RETURN CAST(n.fraction AS BIGINT)','{}','bigint','22023'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 4 RETURN CAST(n.big_overflow AS BIGINT)','{}','bigint','22003'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 4 RETURN CAST(n.int_overflow AS INTEGER)','{}','integer','22003'),
        ('MATCH (n) WHERE CAST(n.amount AS DECIMAL) = ''1.0'' RETURN GRAPH_ID(n)','{}','gql.graphid','42804'),
        ('MATCH (n) WHERE CAST(n.enabled AS BOOLEAN) = ''true'' RETURN GRAPH_ID(n)','{}','gql.graphid','42804'),
        ('MATCH (n) WHERE CAST(n.text AS STRING) = TRUE RETURN GRAPH_ID(n)','{}','gql.graphid','42804'),
        ('MATCH (n) WHERE n.rank > 1 RETURN GRAPH_ID(n)','{}','gql.graphid','22G04'),
        ('MATCH (a)-[e]->(b) WHERE CAST(e.score AS INTEGER) = 1 RETURN GRAPH_ID(e)','{}','gql.graphid','42804'),
        ('MATCH WALK (a)-[]->{1}(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN CAST(b.rank AS INTEGER)',
            '{}','integer','42804'),
        ('MATCH WALK (a)-[]->{1}(b) WHERE CAST(b.rank AS INTEGER) = 1 RETURN GRAPH_ID(b)','{}','gql.graphid','0A000'),
        ('MATCH (n) RETURN CAST(n.rank AS DATE)','{}','integer','0A000'),
        ('MATCH (n) RETURN CAST(n.rank AS DECIMAL())','{}','numeric','42601'),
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
        'INSERT (n {large_text: $`data`}) RETURN GRAPH_ID(n), CAST(n.large_text AS STRING)',
        jsonb_build_object('data',payload),1,1) AS t(id gql.graphid, value text);
    ASSERT inserted_text = payload;
    ASSERT (SELECT value = payload FROM gql.query(g,
        'MATCH (n) WHERE CAST(n.large_text AS STRING) = $`data` RETURN CAST(n.large_text AS STRING)',
        jsonb_build_object('data',payload),1) AS t(value text)),
        'text casts must preserve native TOAST properties';
    ASSERT (SELECT value = payload FROM gql.query(g,
        'MATCH ALL SHORTEST WALK (n)-[]->{0}()-[]->{0}(n)
         WHERE GRAPH_ID(n) = $id RETURN CAST(n.large_text AS STRING)',
        jsonb_build_object('id',payload_id::bigint),1) AS t(value text)),
        'sorted path matches must preserve TOAST properties through deferred projections';
    ASSERT (SELECT rank = 3 FROM gql.execute(g,
        'MATCH (n) WHERE CAST(n.`count` AS BIGINT) >= 9223372036854775807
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
DO $$
DECLARE
    g constant text := 'iso_float_sum';
    largest constant numeric := repeat('9', 131072)::numeric;
    avg_source text;
    detail text;
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g, '{"large":1e308,"residual":1,"boundary":1.7976931348623157e308,
                                 "midpoint":1,"tiny":5e-324,"near_zero":5e-324}');
    PERFORM gql.create_node(g, '{"large":1e308,"residual":5e-324,"boundary":5e-324,
                                 "midpoint":1.0000000000000002,"tiny":1.5e-323,"near_zero":0}');
    PERFORM gql.create_node(g, '{"large":-1e308,"residual":-1}');
    PERFORM gql.create_edge(g, '1', '2', 'Link', '{"large":1e308,"average_input":1e308}');
    PERFORM gql.create_edge(g, '2', '3', 'Link', '{"large":1e308,"average_input":3}');
    PERFORM gql.create_edge(g, '3', '1', 'Link', '{"large":-1e308,"average_input":-1e308}');

    ASSERT (SELECT total = '1e308'::float8 AND distinct_total = 0
                AND encode(float8send(residual), 'hex') = '0000000000000001' AND absent IS NULL
        FROM gql.query(g,
            'MATCH (n) RETURN SUM(CAST(n.large AS FLOAT)) AS total,
             SUM(DISTINCT CAST(n.large AS FLOAT)) AS distinct_total,
             SUM(CAST(n.residual AS FLOAT)) AS residual, SUM(CAST(n.absent AS FLOAT)) AS absent
             GROUP BY ()')
        AS q(total float8, distinct_total float8, residual float8, absent float8)),
        'FLOAT sum must survive intermediate overflow and preserve a subnormal residual';
    ASSERT (SELECT mean = '1e308'::float8 AND distinct_mean = mean FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 1 OR GRAPH_ID(n) = 2
         RETURN AVG(CAST(n.large AS FLOAT)) AS mean,
                AVG(DISTINCT CAST(n.large AS FLOAT)) AS distinct_mean GROUP BY ()')
        AS q(mean float8, distinct_mean float8)),
        'a finite FLOAT average must not overflow while summing its inputs';
    ASSERT (SELECT encode(float8send(midpoint), 'hex') = '3ff0000000000000'
                AND encode(float8send(tiny), 'hex') = '0000000000000002' AND absent IS NULL
        FROM gql.query(g,
            'MATCH (n) RETURN AVG(CAST(n.midpoint AS FLOAT)) AS midpoint,
                    AVG(CAST(n.tiny AS FLOAT)) AS tiny, AVG(CAST(n.absent AS FLOAT)) AS absent GROUP BY ()')
        AS q(midpoint float8, tiny float8, absent float8)),
        'FLOAT average rounds ties to even, retains subnormals, and excludes NULLs from its count';
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n) RETURN AVG(CAST(n.near_zero AS FLOAT)) AS mean GROUP BY ()') AS q(mean float8);
        RAISE EXCEPTION 'a nonzero FLOAT average rounded to zero without a diagnostic';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = '', detail;
    END;
    ASSERT (SELECT total = '1e308'::float8 AND mean = 1 FROM gql.query(g,
        'MATCH WALK (a)-[e:Link]->{3}(a) WHERE GRAPH_ID(a) = 1
         RETURN SUM(CAST(e.large AS FLOAT)) AS total, AVG(CAST(e.average_input AS FLOAT)) AS mean')
        AS q(total float8, mean float8)),
        'horizontal FLOAT aggregates preserve low bits when large operands cancel';
    ASSERT (SELECT total = '1.7976931348623157e308'::float8 FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 1 RETURN SUM(CAST(n.boundary AS FLOAT)) AS total')
        AS q(total float8)), 'the finite binary64 boundary is still accepted';
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n) RETURN SUM(CAST(n.boundary AS FLOAT)) AS total GROUP BY ()') AS q(total float8);
        RAISE EXCEPTION 'a FLOAT sum greater than the finite boundary was rounded back into range';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = '', detail;
    END;

    UPDATE iso_float_sum.nodes
       SET properties = properties || jsonb_build_object(
           'wide', CASE WHEN id::text = '3' THEN -largest ELSE largest END,
           'rounded_mean', CASE WHEN id::text = '3' THEN 0 ELSE 5e-324 END);
    -- Keep the graph across failures, but roll back every role change.
    COMMIT;
    ALTER ROLE CURRENT_USER SET pg_gql.home_graph TO 'iso_float_sum';
    ASSERT (SELECT total = largest AND distinct_total = 0 AND missing IS NULL
                   AND scaled = 3.75 AND scale(scaled) = 2 AND wide_integer = 6442450941
            FROM gql.request('MATCH (n) RETURN SUM(CAST(n.wide AS DECIMAL)) AS total,
                SUM(DISTINCT CAST(n.wide AS DECIMAL)) AS distinct_total,
                SUM(CAST(n.absent AS DECIMAL)) AS missing, SUM(1.25) AS scaled,
                SUM(CAST(2147483647 AS INTEGER)) AS wide_integer GROUP BY ()')
            AS q(total numeric, distinct_total numeric, missing numeric, scaled numeric, wide_integer bigint)),
        'request SUM preserves cancellation, DISTINCT, NULL elimination, scale and the widened integer type';
    BEGIN
        PERFORM FROM gql.request('MATCH (n) WHERE GRAPH_ID(n) <> 3
            RETURN SUM(CAST(n.wide AS DECIMAL)) AS total GROUP BY () LIMIT 0') AS q(total numeric);
        RAISE EXCEPTION 'the terminal page suppressed a request SUM result overflow';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - numeric value out of range', detail;
    END;
    ROLLBACK;
    ALTER ROLE CURRENT_USER SET pg_gql.home_graph TO 'iso_float_sum';
    BEGIN
        PERFORM FROM gql.request('MATCH (n) RETURN SUM(CAST(n.boundary AS FLOAT)) AS total GROUP BY ()')
            AS q(total float8);
        RAISE EXCEPTION 'a request FLOAT sum exceeded the finite range';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - numeric value out of range', detail;
    END;
    ROLLBACK;
    ALTER ROLE CURRENT_USER SET pg_gql.home_graph TO 'iso_float_sum';
    BEGIN
        PERFORM FROM gql.request('MATCH (n) RETURN SUM(CAST(n.wide AS INTEGER)) AS total GROUP BY ()')
            AS q(total bigint);
        RAISE EXCEPTION 'the explicit CAST unexpectedly accepted an out-of-range operand';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - numeric value out of range', detail;
    END;
    ROLLBACK;
    ALTER ROLE CURRENT_USER SET pg_gql.home_graph TO 'iso_float_sum';
    ASSERT (SELECT float8send(mean) = decode('0000000000000001', 'hex')
               AND missing_mean IS NULL
            FROM gql.request('MATCH (n) RETURN AVG(CAST(n.rounded_mean AS FLOAT)) AS mean,
                AVG(CAST(n.absent AS FLOAT)) AS missing_mean GROUP BY ()')
            AS q(mean float8, missing_mean float8)),
        'request AVG rounds to the least subnormal and preserves an all-NULL result';
    FOREACH avg_source IN ARRAY ARRAY[
        'MATCH (n) RETURN AVG(CAST(n.near_zero AS FLOAT)) AS mean GROUP BY () LIMIT 0',
        'MATCH (n) RETURN AVG(DISTINCT CAST(n.rounded_mean AS FLOAT)) AS mean GROUP BY ()'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(avg_source) AS q(mean float8);
            RAISE EXCEPTION 'a nonzero request FLOAT average rounded to zero: %', avg_source;
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - numeric value out of range', detail;
        END;
        ROLLBACK;
        ALTER ROLE CURRENT_USER SET pg_gql.home_graph TO 'iso_float_sum';
    END LOOP;
    ALTER ROLE CURRENT_USER RESET pg_gql.home_graph;
    ROLLBACK;
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE g constant text := 'iso_exact_average';
        fine constant numeric := '1e-1001';
        finest constant numeric := '1e-16383';
        huge constant numeric := repeat('9', 131072)::numeric;
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g, jsonb_build_object('fine', fine, 'wide', huge, 'tie', -finest));
    PERFORM gql.create_node(g, jsonb_build_object('fine', fine, 'wide', huge, 'tie', 0));
    PERFORM gql.create_node(g, jsonb_build_object('fine', 4 * fine, 'cancels', -huge));
    PERFORM gql.create_node(g);
    PERFORM gql.create_edge(g, '1', '2', 'Link', jsonb_build_object('fine', -3 * fine));
    PERFORM gql.create_edge(g, '2', '3', 'Link', jsonb_build_object('fine', 2 * fine));

    ASSERT (SELECT mean = 2 * fine AND distinct_mean = '2.5e-1001'::numeric
                   AND scale(distinct_mean) >= scale(fine) AND absent IS NULL
        FROM gql.query(g,
            'MATCH (n) RETURN AVG(CAST(n.fine AS DECIMAL)),
                              AVG(DISTINCT CAST(n.fine AS DECIMAL)), AVG(CAST(n.absent AS DECIMAL))
             GROUP BY ()') AS q(mean numeric, distinct_mean numeric, absent numeric)),
        'exact grouped averages preserve high scales and count nonnull DISTINCT values';
    ASSERT (SELECT mean = '-5e-1002'::numeric FROM gql.query(g,
        'MATCH WALK (a)-[e:Link]->{2}(b) WHERE GRAPH_ID(a) = 1 RETURN AVG(CAST(e.fine AS DECIMAL))')
        AS q(mean numeric)), 'horizontal exact averages preserve negative high-scale results';
    ASSERT (SELECT mean = huge AND tie = -finest AND scale(tie) = 16383
        FROM gql.query(g, 'MATCH (n) RETURN AVG(CAST(n.wide AS DECIMAL)), AVG(CAST(n.tie AS DECIMAL))')
        AS q(mean numeric, tie numeric)),
        'legacy averages handle an oversized sum and round a maximum-scale tie away from zero';
    ASSERT (SELECT mean = finest FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 1 OR GRAPH_ID(n) = 3
         RETURN AVG(COALESCE(CAST(n.wide AS DECIMAL) + $tiny, CAST(n.cancels AS DECIMAL))) GROUP BY ()',
        jsonb_build_object('tiny', 2 * finest)) AS q(mean numeric)),
        'opposite wide operands cancel before rounding a high-scale residual';
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE
    g constant text := 'typed "graph';
    scale_8191 constant text := '0.' || repeat('0', 8190) || '1';
    scale_8192 constant text := '0.' || repeat('0', 8191) || '1';
    max_binary64 constant numeric := (power(2::numeric, 53) - 1) * power(2::numeric, 971);
    long_fraction constant text := '.' || repeat('0', 16383) || '1';
    payload text;
BEGIN
    UPDATE "typed ""graph".nodes SET properties = properties || '{"measure":0.125,"subnormal":5e-324}'
        WHERE id = '1';
    UPDATE "typed ""graph".nodes SET properties = properties || '{"measure":0.375}' WHERE id = '2';
    ASSERT (SELECT id = '2' AND x = 0.375 AND missing IS NULL
        FROM gql.query(g,
            'MATCH (n) WHERE CAST(n.measure AS FLOAT) > $`min`
             RETURN GRAPH_ID(n), CAST(n.measure AS fLoAt), CAST(n.absent AS FLOAT)',
            '{"min":0.25}') AS q(id gql.graphid, x double precision, missing double precision));
    ASSERT (SELECT x = '5e-324'::double precision FROM gql.query(g,
        'MATCH WALK (a)-[:LINK]->{1}(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2 AND b.measure = 0.375
         RETURN DISTINCT CAST(a.subnormal AS FLOAT)') AS q(x double precision));
    ASSERT (SELECT total = 0.5 AND mean = 0.25 FROM gql.query(g,
        'MATCH (n) RETURN SUM(CAST(n.measure AS FLOAT)), AVG(CAST(n.measure AS FLOAT))')
        AS q(total double precision, mean double precision));
    ASSERT (SELECT scores = ARRAY[7.]::double precision[] AND mean = 7 FROM gql.query(g,
        'MATCH WALK (a)-[e:LINK WHERE e.tenant = ''reader'']->{1}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2
         RETURN CAST(e.score AS FLOAT), AVG(CAST(e.score AS FLOAT))')
        AS q(scores double precision[], mean double precision));
    ASSERT (SELECT dot = 0.000125 AND subnormal = '5e-324'::double precision AND max_finite = float8 '1.7976931348623157e308'
               AND integer_literal = '1000'::jsonb AND decimal_literal = '12.3'::jsonb
               AND encode(float8send(signed_zero), 'hex') = '8000000000000000'
        FROM gql.query(g, 'RETURN .1_25e-0_3, 5.E-324, +1.7976931348623157e+3_08, 01_000, 1_2.3_0, -0E0')
        AS q(dot double precision, subnormal double precision, max_finite double precision,
             integer_literal jsonb, decimal_literal jsonb, signed_zero double precision));
    ASSERT (SELECT exact_max = float8 '1.7976931348623157e308'
               AND negated = -exact_max AND below_max = exact_max
        FROM gql.query(g, format('RETURN %se0, -.00%se311, %s%se0',
                                  trunc(max_binary64), trunc(max_binary64),
                                  trunc(max_binary64 - 1), long_fraction))
        AS q(exact_max float8, negated float8, below_max float8)),
        'the exact binary64 endpoints and in-range decimals can round to maximum magnitude';
    FOREACH payload IN ARRAY ARRAY[
        '1.7976931348623158e308', '-1.7976931348623158e308',
        format('%s00e-2', trunc(max_binary64 + 1)),
        format('00%s%se0', trunc(max_binary64), long_fraction)
    ] LOOP
        BEGIN
            PERFORM FROM gql.query(g, 'RETURN ' || payload) AS q(x float8);
            RAISE EXCEPTION 'a FLOAT literal above the finite range rounded back to its endpoint';
        EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT rounded = 0 AND exact = 1 AND chosen = 0.5
        FROM gql.query(g,
            'RETURN (9007199254740992e0 + $one) - 9007199254740992,
                    (9007199254740992 + $one) - 9007199254740992,
                    CASE WHEN 9007199254740993e0 = 9007199254740992e0 THEN .5e0 ELSE 1e308 * 10 END',
            '{"one":1}') AS q(rounded double precision, exact numeric, chosen double precision));
    ASSERT (SELECT exact_left = 1 AND float_left = -1 AND added = 1
                   AND absent IS NULL AND encode(float8send(signed_zero), 'hex') = '8000000000000000'
        FROM gql.query(g, $gql$
            RETURN $exact_operand - 9007199254740992e0 AS exact_left,
                   9007199254740992e0 - $exact_operand AS float_left,
                   -9007199254740992e0 + $exact_operand AS added,
                   NULL - 1e0 AS absent, -0e0 - 0 AS signed_zero
        $gql$, '{"exact_operand":9007199254740993}')
        AS q(exact_left float8, float_left float8, added float8, absent float8, signed_zero float8)),
        'mixed addition and subtraction round the result, not the exact operand';
    ASSERT (SELECT result_value > 0 AND result_value < 1e307
        FROM gql.query(g,
            'RETURN $wide - 1.7976931348623157e308 AS result_value', '{"wide":1.8e308}')
        AS q(result_value float8)), 'a wide exact operand can give a finite mixed difference';
    ASSERT (SELECT encode(float8send(result_value), 'hex') = '0000000000000001'
        FROM gql.query(g, 'RETURN 5e-324 + $tiny AS result_value', '{"tiny":1e-500}')
        AS q(result_value float8)), 'an exact operand below binary64 range can still participate';
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN 1e308 + $exact_operand AS result_value',
                              '{"exact_operand":1e308}') AS q(result_value float8);
        RAISE EXCEPTION 'a mixed sum beyond the binary64 range did not fail';
    EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
    END;
    ASSERT (SELECT result_value = 7 FROM gql.query(g,
        'RETURN CASE WHEN TRUE THEN 7 ELSE 1e308 + $wide END AS result_value',
        '{"wide":1e308}') AS q(result_value float8)), 'an unused mixed operation must not raise an error';
    ASSERT (SELECT encode(float8send(product), 'hex') = '4348000000000001'
                   AND quotient = 3002399751580331::float8
                   AND encode(float8send(reversed), 'hex') = '3fefffffffffffff'
                   AND tie_down = 4503599627370496::float8 AND tie_up = 4503599627370498::float8
        FROM gql.query(g, $gql$
            RETURN $n * 1.5e0 AS mul_result, $n / 3e0 AS quotient, 9007199254740992e0 / $n AS reversed,
                   $n / 2e0 AS tie_down, ($n + 2) / 2e0 AS tie_up
        $gql$, '{"n":9007199254740993}')
        AS q(product float8, quotient float8, reversed float8, tie_down float8, tie_up float8)),
        'mixed multiplication and division round the exact result to nearest even';
    ASSERT (SELECT product = 1e308 AND quotient = 0.5 AND tiny_product = 1e-200
                   AND tiny_quotient = 1e-200 AND encode(float8send(signed_zero), 'hex') = '8000000000000000'
        FROM gql.query(g, $gql$
            RETURN $wide * 0.5e0 AS mul_result, 1e308 / $wide AS quotient,
                   $tiny * 1e300 AS tiny_product, $tiny / 1e-300 AS tiny_quotient,
                   -0e0 / $tiny AS signed_zero
        $gql$, '{"wide":2e308,"tiny":1e-500}')
        AS q(product float8, quotient float8, tiny_product float8, tiny_quotient float8, signed_zero float8)),
        'exact operands need not fit in binary64, even when the result does';
    ASSERT (SELECT encode(float8send(result_value), 'hex') = '0000000000000001'
        FROM gql.query(g, 'RETURN 5e-324 * $factor AS result_value',
            jsonb_build_object('factor', ('0.5' || repeat('0', 15999) || '1')::numeric))
        AS q(result_value float8)), 'rounding must distinguish a deeply scaled product from a subnormal midpoint';
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN 5e-324 * 0.5 AS result_value') AS q(result_value float8);
        RAISE EXCEPTION 'a nonzero mixed product rounded to zero without a diagnostic';
    EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN 0e0 / 0 AS result_value') AS q(result_value float8);
        RAISE EXCEPTION 'mixed division by zero did not fail';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ASSERT (SELECT result_value = ('0.' || repeat('0', 16382) || '1')::numeric
                   AND scale(result_value) = 16383
        FROM gql.query(g, 'RETURN ' || scale_8191 || ' * ' || scale_8192 || ' AS result_value')
        AS q(result_value numeric)), 'exact multiplication preserves the largest supported scale';
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN ' || scale_8192 || ' * ' || scale_8192 || ' AS result_value')
            AS q(result_value numeric);
        RAISE EXCEPTION 'exact multiplication silently rounded a result at scale 16384';
    EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
    END;
    ASSERT (SELECT result_value = 2.4 AND scale(result_value) = 4
                   AND missing IS NULL AND approximate = 2.5
        FROM gql.query(g,
            'RETURN 1.20 * 2.00 AS result_value, NULL * 2 AS missing, 1.25E0 * 2 AS approx_value')
        AS q(result_value numeric, missing numeric, approximate double precision));
    ASSERT (SELECT negated = -17 AND preserved = -2147483648 AND missing IS NULL
                   AND quotient = 0.125 AND approximate = 0.125
        FROM gql.query(g,
            'RETURN -CAST(17 AS INTEGER) AS negated, +CAST(-2147483648 AS INTEGER) AS preserved,
                    -CAST(NULL AS INTEGER) AS missing, 1 / 8 AS quotient, 1E0 / 8 AS approx_value')
        AS q(negated integer, preserved integer, missing integer, quotient numeric, approximate double precision));
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN -CAST(-2147483648 AS INTEGER) AS result_value')
            AS q(result_value integer);
        RAISE EXCEPTION 'integer negation exceeded its declared type';
    EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
    END;
    ASSERT (SELECT result_value = ('0.' || repeat('0', 999) || '1')::numeric
        FROM gql.query(g, 'RETURN 1 / 1' || repeat('0', 1000) || ' AS result_value')
        AS q(result_value numeric)), 'division preserves a nonzero quotient at the display-scale boundary';
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN 1 / 1' || repeat('0', 1001) || ' AS result_value')
            AS q(result_value numeric);
        RAISE EXCEPTION 'division silently rounded a nonzero exact quotient to zero';
    EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
    END;
    ASSERT (SELECT result_value = 0 FROM gql.query(g,
        'RETURN 0 / 1' || repeat('0', 1001) || ' AS result_value') AS q(result_value numeric));
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN 1 / 0 AS result_value') AS q(result_value numeric);
        RAISE EXCEPTION 'exact division by zero did not fail';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH (n WHERE n.measure > .1E0 AND 1.0E0 + 1 = 2)
         WHERE GRAPH_ID(n) = 2 AND CAST(n.measure AS FLOAT) = 3.75e-1
         RETURN GRAPH_ID(n)') AS q(id gql.graphid));
    ASSERT (SELECT positive AND reversed AND negative AND unequal AND half_exact
               AND large AND subnormal AND zero_equal AND unknown IS NULL
        FROM gql.query(g,
            'RETURN 0.1E0 > 0.1, 0.1 < 0.1E0, -0.1E0 < -0.1, 0.1E0 <> 0.1, 0.5E0 = 0.5,
                    1.7976931348623157E308 > $large, 5E-324 < $tiny, -0E0 = 0, 0E0 = NULL',
            '{"large":1.7976931348623157e308,"tiny":5e-324}')
        AS q(positive boolean, reversed boolean, negative boolean, unequal boolean, half_exact boolean,
             large boolean, subnormal boolean, zero_equal boolean, unknown boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (n WHERE CAST(n.measure AS FLOAT) = 0.1250000000000000000001)
         WHERE GRAPH_ID(n) = 1 RETURN GRAPH_ID(n)') AS q(id gql.graphid)),
        'an exact comparison operand must not round to the typed FLOAT on the left';
    ASSERT (SELECT chosen = '"exact"'::jsonb AND left_float = 0.1::double precision
                   AND right_float = '0.1'::jsonb AND equal IS NULL AND null_case = '1'::jsonb
        FROM gql.query(g, $gql$
            RETURN CASE CAST(0.1 AS FLOAT) WHEN 0.1 THEN 'rounded'
                       WHEN > 0.1 THEN CASE 0.1 WHEN 0.1E0 THEN 'rounded' ELSE 'exact' END END,
                   NULLIF(0.1E0, 0.1), NULLIF(0.1, 0.1E0), NULLIF(0.5E0, 0.5),
                   CASE CAST(NULL AS FLOAT) WHEN IS NULL THEN 1 END
        $gql$) AS q(chosen jsonb, left_float double precision, right_float jsonb,
                    equal double precision, null_case jsonb)),
        'simple CASE and NULLIF compare binary64 against exact numbers without rounding';
    ASSERT (SELECT rounded = 9007199254740992::double precision AND differs AND still_exact
                   AND encode(float8send(signed_zero), 'hex') = '8000000000000000' AND no_match IS NULL
        FROM gql.query(g,
            'RETURN CASE WHEN TRUE THEN CASE 5 WHEN 5 THEN 9007199254740993 END ELSE 1E308 * 10 END,
                    COALESCE(NULLIF(1, 1), 0.1, 1E308 * 10) > 0.1,
                    NULLIF(0.1, 0.1E0) = 0.1,
                    NULLIF(-0E0, 1E0), CASE 5 WHEN 6 THEN 1E0 END')
        AS q(rounded double precision, differs boolean, still_exact boolean,
             signed_zero double precision, no_match double precision)),
        'numeric branches choose FLOAT without evaluating unused arms; NULLIF keeps its first operand type';
    ASSERT (SELECT fallback = '9007199254740992'::jsonb AND first_present = fallback
        FROM gql.query(g,
            'RETURN CASE WHEN FALSE THEN $other
                         ELSE CASE WHEN TRUE THEN 9007199254740993 ELSE 0E0 END END,
                    COALESCE($absent, COALESCE(9007199254740993, 0E0))',
            '{"other":"unselected","absent":null}') AS q(fallback jsonb, first_present jsonb)),
        'nested numeric conditionals keep their own result type inside an untyped parent';
    ASSERT (SELECT v = 0 FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 1
         RETURN (CASE WHEN CAST(n.measure AS FLOAT) > 0 THEN 9007199254740993
                     ELSE 0E0 END + 1) - 9007199254740992')
        AS q(v double precision)),
        'a row-backed conditional propagates FLOAT into enclosing arithmetic';
    ASSERT (SELECT skipped = '7'::jsonb FROM gql.query(g,
        'RETURN CASE WHEN TRUE THEN 7 ELSE NULLIF(1, $input) END', '{"input":"1"}')
        AS q(skipped jsonb));
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN 0.1E0 = $input', '{"input":"0.1"}') AS q(x boolean);
        RAISE EXCEPTION 'a FLOAT comparison accepted a string-valued parameter';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN NULLIF(1, $input)', '{"input":"1"}') AS q(x jsonb);
        RAISE EXCEPTION 'NULLIF accepted an incomparable non-null parameter';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ASSERT (SELECT total = 2.5 AND mean = 1.25 FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 1 OR GRAPH_ID(n) = 2 RETURN SUM(1.25E0), AVG(1.25E0)')
        AS q(total double precision, mean double precision));
    FOR payload IN VALUES ('RETURN 1e309'), ('RETURN -1e-400'),
                          ('RETURN 1e308 * 10'), ('RETURN 5e-324 / 2') LOOP
        BEGIN
            PERFORM FROM gql.query(g, payload) AS q(x double precision);
            RAISE EXCEPTION 'FLOAT accepted an out-of-range expression: %', payload;
        EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
        END;
    END LOOP;
    FOR payload IN VALUES ('RETURN 1.2_E0'), ('RETURN 1E+_2'), ('RETURN 1E2X'),
                          ('RETURN 1 LIMIT 1E0') LOOP
        BEGIN
            PERFORM FROM gql.query(g, payload) AS q(x jsonb);
            RAISE EXCEPTION 'GQL accepted invalid numeric syntax: %', payload;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;
    FOR payload IN VALUES ('1e309'), ('-1e-400') LOOP
        BEGIN
            PERFORM FROM gql.query(g, 'RETURN CAST($x AS FLOAT) AS x',
                jsonb_build_object('x', payload::numeric)) AS q(x double precision);
            RAISE EXCEPTION 'FLOAT accepted an out-of-range value: %', payload;
        EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n) WHERE GRAPH_ID(n) = 4 RETURN CAST(n.rank AS FLOAT)')
            AS q(x double precision);
        RAISE EXCEPTION 'strict FLOAT property cast accepted a JSON string';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    PERFORM set_config('extra_float_digits', '-15', true);
    ASSERT (SELECT x = 9007199254740996::double precision FROM gql.execute(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 1 SET n.measure = CAST($input AS FLOAT)
         RETURN CAST(n.measure AS FLOAT)', '{"input":9007199254740995}') AS q(x double precision));
    ASSERT (SELECT properties->'measure' = '9007199254740996'::jsonb
            FROM "typed ""graph".nodes WHERE id = '1'),
        'FLOAT writes must not use the caller display precision';
    ASSERT (SELECT x = 9007199254740992::double precision FROM gql.execute(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 1 SET n.measure = 9007199254740993E0
         RETURN CAST(n.measure AS FLOAT)') AS q(x double precision));
    ASSERT (SELECT properties->'measure' = '9007199254740992'::jsonb
            FROM "typed ""graph".nodes WHERE id = '1');
    ASSERT (SELECT x = 9007199254740992::double precision FROM gql.execute(g,
        'INSERT (n {measure: 9007199254740993E0}) RETURN CAST(n.measure AS FLOAT)')
        AS q(x double precision));
END;
$$;
SELECT gql.drop_graph('typed "graph') \gset
REVOKE USAGE ON SCHEMA gql FROM gql_property_reader;
DROP ROLE gql_property_reader;
DROP EXTENSION pg_gql;
SELECT 'GQL typed property checks passed';
