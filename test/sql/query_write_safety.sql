-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;

-- The request API cannot change the surrounding PostgreSQL transaction.
DO $$
DECLARE
    cmd text;
BEGIN
    PERFORM gql.execute_ddl('CREATE PROPERTY GRAPH g ANY');
    FOREACH cmd IN ARRAY ARRAY[
        'START TRANSACTION READ ONLY', 'START TRANSACTION READ WRITE',
        'COMMIT', 'ROLLBACK', 'START TRANSACTION READ WRITE USE g INSERT (:X)',
        'USE g INSERT (:X) ROLLBACK'
    ] LOOP
        BEGIN
            PERFORM gql.request(cmd);
            RAISE EXCEPTION 'accepted %', cmd;
        EXCEPTION WHEN feature_not_supported THEN NULL;
        END;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM g.nodes);
END $$;
BEGIN READ ONLY;
DO $$
BEGIN
    BEGIN
        PERFORM gql.request('USE g INSERT (:Person {name: ''Alice''})');
        RAISE EXCEPTION 'write succeeded in read-only transaction';
    EXCEPTION WHEN read_only_sql_transaction OR SQLSTATE '25G03' THEN NULL;
    END;
END $$;
ROLLBACK;
BEGIN;
DO $$
BEGIN
    PERFORM gql.request('USE g INSERT (:Person {name: ''Alice''})');
    ASSERT (SELECT count(*) = 1 FROM g.nodes);
END $$;
ROLLBACK;

-- A property access must never be reduced to its owning element.
DO $$
DECLARE
    cmd text;
BEGIN
    ASSERT NOT EXISTS (SELECT FROM g.nodes);
    PERFORM gql.create_node('g', '{"name":"Alice"}');
    PERFORM gql.create_node('g', '{"name":"Bob"}');
    FOREACH cmd IN ARRAY ARRAY[
        'DELETE (n.name)', 'DELETE VALUE { RETURN n.name AS x }',
        'DELETE (GRAPH_ID(n))', 'DELETE VALUE { MATCH (n:Missing) RETURN n }',
        'DELETE (NULL)', 'DETACH DELETE (n.name)'
    ] LOOP
        BEGIN
            PERFORM gql.request('USE g MATCH (n) ' || cmd);
            RAISE EXCEPTION 'accepted %', cmd;
        EXCEPTION WHEN feature_not_supported THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM * FROM gql.execute('g','MATCH (n) DELETE (n.name)') AS t(k bigint);
        RAISE EXCEPTION 'accepted property DELETE via gql.execute';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    ASSERT (SELECT array_agg(properties->>'name' ORDER BY id::bigint)
            = ARRAY['Alice','Bob'] FROM g.nodes);
END $$;

DO $$
DECLARE
    src graphid := (SELECT min(id::bigint)::graphid FROM g.nodes);
    dst graphid := (SELECT max(id::bigint)::graphid FROM g.nodes);
    eid graphid := gql.create_edge('g',src,dst,'T','{"weight":3}');
BEGIN
    PERFORM gql.compact('g');
    BEGIN
        PERFORM gql.request('USE g MATCH (n)-[e]->(m) DETACH DELETE (n), (e.weight)');
        RAISE EXCEPTION 'accepted mixed DELETE targets';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    ASSERT (SELECT count(*) = 2 FROM g.nodes);
    ASSERT (SELECT count(*) = 1 FROM g.edges WHERE id = eid AND source = src AND target = dst);
    ASSERT EXISTS (SELECT FROM gql.walk('g',src,1) WHERE edge_ids[1] = eid);
    PERFORM * FROM gql.execute('g','MATCH ()-[e]->() DELETE (e)') AS t(k bigint);
    ASSERT NOT EXISTS (SELECT FROM g.edges);
    ASSERT (SELECT count(*) = 1 FROM gql.walk('g',src,1));
END $$;

-- The source must be resolved before replacing anything.
DO $$
DECLARE
    original oid := 'g.nodes'::regclass;
BEGIN
    BEGIN
        PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH g ANY AS COPY OF g');
        RAISE EXCEPTION 'replaced source graph';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH g ANY AS COPY OF /g');
        RAISE EXCEPTION 'replaced source through root-qualified name';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM gql.request('CREATE GRAPH copy_req ANY AS COPY OF g');
        RAISE EXCEPTION 'accepted COPY on the unsupported request interface';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    ASSERT 'g.nodes'::regclass::oid = original;
    ASSERT (SELECT count(*) = 2 FROM g.nodes);
    PERFORM gql.execute_ddl('CREATE GRAPH g_copy ANY AS COPY OF g');
    ASSERT (SELECT count(*) = 2 FROM g.nodes n JOIN g_copy.nodes c USING(id)
            WHERE c.properties = n.properties);
    ASSERT gql.create_node('g_copy', '{}')::bigint = (SELECT max(id::bigint)+1 FROM g.nodes);
    ASSERT (SELECT count(*) = 3 FROM g_copy.nodes);
    PERFORM gql.request('USE g MATCH (n) WHERE n.name = ''Alice'' DELETE (n)');
    ASSERT (SELECT array_agg(properties->>'name') = ARRAY['Bob'] FROM g.nodes);
    PERFORM gql.request('USE g MATCH (n) DELETE VALUE { RETURN n }');
    ASSERT NOT EXISTS (SELECT FROM g.nodes);
    PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH g_copy ANY AS COPY OF g');
    ASSERT NOT EXISTS (SELECT FROM g_copy.nodes);
    ASSERT gql.create_node('g_copy','{}') = '1';
    PERFORM gql.drop_graph('g_copy');
    PERFORM gql.drop_graph('g');
END $$;

-- Typed property maps and undirected edges survive an independent copy.
DO $$
BEGIN
    PERFORM gql.request('CREATE GRAPH typedg ANY');
    INSERT INTO typedg._ids(id,kind) VALUES ('1','n'),('2','n'),('3','e');
    INSERT INTO typedg.nodes(id,labels) VALUES ('1',ARRAY['A']),('2',ARRAY['B']);
    UPDATE typedg.nodes SET properties = gql.pack_property_map(
        ARRAY['i'], ARRAY[gql.pack_property_scalar(9007199254740993::bigint)]) WHERE id = '1';
    INSERT INTO typedg.edges(id,source,target,label,directed) VALUES ('3','1','2','T',false);
    PERFORM gql.execute_ddl('CREATE GRAPH copy_typed ANY AS COPY OF typedg');
    ASSERT (SELECT count(*) = 2 FROM typedg.nodes n JOIN copy_typed.nodes c USING(id)
            WHERE c.labels = n.labels AND c._incarnation <> n._incarnation
              AND gql.property_map_send(c.properties) = gql.property_map_send(n.properties));
    ASSERT (SELECT count(*) = 1 FROM copy_typed.edges
            WHERE id = '3' AND source = '1' AND target = '2' AND label = 'T' AND NOT directed);
    ASSERT nextval('copy_typed.id_seq') = 4;
END $$;
DO $$
BEGIN
    PERFORM gql.drop_graph('copy_typed');
    PERFORM gql.drop_graph('typedg');
END $$;

-- The A,B walk is in neither A nor B,B. Check the exact rows and write set.
DO $$
DECLARE
    cmd text;
BEGIN
    PERFORM gql.create_graph('alt');
    PERFORM * FROM gql.execute('alt','INSERT (u:X)-[:A]->(v:Y)-[:B]->(w:Z)') AS t(k bigint);
    ASSERT (SELECT count(*) = 1 AND bool_and(a = '1' AND b = '2')
        FROM gql.query('alt','MATCH (a)-[:A]->(b) | (a)-[:B]->()-[:B]->(b)
                         RETURN GRAPH_ID(a), GRAPH_ID(b)') AS t(a graphid, b graphid));
    ASSERT (SELECT count(*) = 1 FROM gql.query('alt',
        'MATCH (a)-[:A]->(b) | (a)-[:A]->(b) RETURN GRAPH_ID(b)') AS t(b graphid));
    ASSERT (SELECT count(*) = 2 FROM gql.query('alt',
        'MATCH (a)-[:A]->(b) |+| (a)-[:A]->(b) RETURN GRAPH_ID(b)') AS t(b graphid));
    -- Each branch visits three roots and one edge. Duplicate roots still
    -- consume work, and a failed budget check must precede all writes.
    BEGIN
        PERFORM * FROM gql.execute('alt',
            'MATCH (a)-[:A]->(b) | (a)-[:B]->()-[:B]->(b) SET b.mark = 99',
            '{}', 10, 10, 1, 7) AS t(k bigint);
        RAISE EXCEPTION 'ignored path-union state limit';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM alt.nodes WHERE properties ? 'mark');
    ASSERT (SELECT count(*) = 1 FROM gql.query('alt',
        'MATCH (a)-[:A]->(b) | (a)-[:B]->()-[:B]->(b) RETURN GRAPH_ID(b)',
        '{}', 10, 8) AS t(b graphid));
    ASSERT (SELECT array_agg(b::bigint) = ARRAY[2::bigint]
        FROM gql.execute('alt','MATCH (a)-[:A]->(b) | (a)-[:B]->()-[:B]->(b)
                           SET b.mark = 1 RETURN GRAPH_ID(b)') AS t(b graphid));
    ASSERT (SELECT array_agg(id::bigint) = ARRAY[2::bigint] FROM alt.nodes
            WHERE properties->>'mark' = '1');
    PERFORM gql.create_edge('alt','1','2','A');
    ASSERT (SELECT count(DISTINCT e) = 3 FROM gql.query('alt',
        'MATCH (a)-[e:A]->(b) | (a)-[e:B]->(b) RETURN GRAPH_ID(e)') AS t(e graphid));
    ASSERT (WITH expected AS (
                SELECT * FROM gql.query('alt', 'MATCH p = (a)-[:A]->(b) RETURN NODE_IDS(p), EDGE_IDS(p)')
                    AS t(n graphid[], e graphid[])
                UNION
                SELECT * FROM gql.query('alt', 'MATCH p = (a)-[:A]->()-[:B]->(b) RETURN NODE_IDS(p), EDGE_IDS(p)')
                    AS t(n graphid[], e graphid[])
            ), actual AS (
                SELECT * FROM gql.query('alt',
                    'MATCH p = (a)-[:A]->(b) | (a)-[:A]->()-[:B]->(b) RETURN NODE_IDS(p), EDGE_IDS(p)')
                    AS t(n graphid[], e graphid[])
            )
            SELECT NOT EXISTS ((TABLE expected EXCEPT ALL TABLE actual)
                               UNION ALL (TABLE actual EXCEPT ALL TABLE expected)));
    ASSERT (SELECT count(*) = 2 FROM gql.query('alt',
        'MATCH (a:X)-[:A]->(b) | (a)-[:A]->(b:Y) RETURN GRAPH_ID(b)') AS t(b graphid));
    ASSERT (SELECT count(*) = 0 FROM gql.query('alt',
        'MATCH (a:Z)-[:A]->(b) | (a)-[:A]->(:X)-[:B]->(b) RETURN GRAPH_ID(b)') AS t(b graphid));
    ASSERT (SELECT count(*) = 1 AND bool_and(a = '3' AND b = '2') FROM gql.query('alt',
        'MATCH (a)<-[:B]-(b) | (a)-[:A]->()-[:A]->(b)
         RETURN GRAPH_ID(a), GRAPH_ID(b)') AS t(a graphid, b graphid));
    ASSERT (SELECT count(*) = 3 FROM gql.query('alt',
        'MATCH (a:X)-[:A]->{1,2}(b:Y) |+| (a)-[:B]->(b) RETURN GRAPH_ID(b)') AS t(b graphid));
    ASSERT (SELECT NOT present FROM gql.query('alt',
        'RETURN EXISTS { MATCH (a:Z)-[:A]->(b) | (a:X)-[:B]->(b) RETURN a }') AS t(present bool));
    ASSERT (SELECT present FROM gql.query('alt',
        'RETURN EXISTS { MATCH (a:Z)-[:A]->(b) | (a:Y)-[:B]->(b) RETURN a }') AS t(present bool));
    FOREACH cmd IN ARRAY ARRAY[
        '(a)-[:A]->(b:Y) | (a)-[:B]->(b)',
        '(a)-[:A]->(b) | (a)-[:B]->(x)-[:B]->(b)',
        '(a)-[:A]->(b) | (a)-[:B]->(b) |+| (a)-[:A]->(b)',
        '(a)-/A|B{2}/->(b)', '(a)-/A|+|A/->(b)', '(a)-/B A/->(b)'
    ] LOOP
        BEGIN
            PERFORM * FROM gql.execute('alt','MATCH ' || cmd || ' SET b.mark = 2') AS t(k bigint);
            RAISE EXCEPTION 'accepted unsupported path %', cmd;
        EXCEPTION WHEN feature_not_supported THEN NULL;
        END;
    END LOOP;
END $$;
DO $$ BEGIN PERFORM gql.drop_graph('alt'); END $$;

-- Differential oracle for path alternatives. Compare ordered element IDs
-- with multiplicity, including self-loops, parallel edges and zero hops.
DO $$
DECLARE
    arms constant text[] := ARRAY[
        '(a)-[:A]->(b)', '(a)-[:B]->(b)', '(a)-[]->(b)', '(a)-[:A]->(b:Y)',
        '(a:X)-[:A]->(b)', '(a:X)-[:A]->(:Y)-[:B]->(b:X)', '(a)<-[:B]-(b)',
        '(a)-[:A]->{0,2}(b)', '(a)-[:B]->{1,2}(b:X)', '(a)-[:A|B]->(b)',
        '(a)-[:!B]->(b)', '(a {v:1})-[:A]->(b)', '(a)-[:B]->(b {v:1})',
        '(a)-[:A]- (b)', '(a)-[:A]->(b:Z)', '(a)-[:A]->(b {v:2})', '(a)-[:A]->{0,1}(b:Y)'
    ];
    modes constant text[] := ARRAY['', 'TRAIL ', 'ACYCLIC ', 'SIMPLE ', ''];
    suffix constant text := ' RETURN NODE_IDS(p), EDGE_IDS(p)';
    run constant text := 'SELECT * FROM gql.query(''diff_paths'',%L) AS t(n graphid[], e graphid[])';
    lhs text;
    rhs text;
    prefix text;
    op text;
    stmt text;
    same boolean;
    n bigint;
    matched integer := 0;
    nonempty integer := 0;
    rejected integer := 0;
    paths bigint := 0;
BEGIN
    PERFORM gql.create_graph('diff_paths');
    PERFORM FROM gql.execute('diff_paths','INSERT (:X {v:1}),(:Y {v:2}),(:Z {v:3})') t(k bigint);
    PERFORM gql.create_edge('diff_paths',a.id,b.id,f.lbl)
      FROM (VALUES (1,2,'A'),(2,3,'B'),(3,1,'B'),(1,2,'A'),(1,1,'A'),(2,1,'B'),(2,2,'C')) f(u,v,lbl)
      JOIN diff_paths.nodes a ON a.properties->>'v' = f.u::text
      JOIN diff_paths.nodes b ON b.properties->>'v' = f.v::text;
    ASSERT (SELECT count(*) = 3 FROM diff_paths.nodes) AND (SELECT count(*) = 7 FROM diff_paths.edges);
    ASSERT (SELECT count(*) = 2 FROM gql.query('diff_paths',
        'MATCH p = (a:X)-[:A]->(b:Y) RETURN EDGE_IDS(p)') t(e graphid[]));
    FOR m IN 1..cardinality(modes) LOOP
        prefix := 'MATCH p = ' || modes[m];
        FOR i IN 1..(CASE WHEN m = 1 THEN cardinality(arms) ELSE 9 END) LOOP
            FOR j IN 1..i-1 LOOP
                lhs := CASE WHEN m = 5 THEN replace(arms[j], '(b', '(a') ELSE arms[j] END;
                rhs := CASE WHEN m = 5 THEN replace(arms[i], '(b', '(a') ELSE arms[i] END;
                FOREACH op IN ARRAY ARRAY[' | ', ' |+| '] LOOP
                    stmt := 'WITH expected AS (' || format(run, prefix || lhs || suffix) ||
                            CASE WHEN op = ' | ' THEN ' UNION ' ELSE ' UNION ALL ' END ||
                            format(run, prefix || rhs || suffix) || '), actual AS (' ||
                            format(run, prefix || lhs || op || rhs || suffix) || ')
                            SELECT (SELECT count(*) FROM actual), NOT EXISTS (
                                (TABLE expected EXCEPT ALL TABLE actual) UNION ALL
                                (TABLE actual EXCEPT ALL TABLE expected))';
                    BEGIN
                        EXECUTE stmt INTO STRICT n, same;
                    EXCEPTION WHEN feature_not_supported THEN
                        -- Only the property map cases are outside this subset.
                        ASSERT position('{v:' IN lhs || rhs) > 0, stmt;
                        rejected := rejected + 1;
                        CONTINUE;
                    END;
                    ASSERT same, stmt;
                    matched := matched + 1;
                    nonempty := nonempty + (n > 0)::int;
                    paths := paths + n;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT matched = 470 AND rejected = 90 AND nonempty = 458 AND paths = 2801,
        format('matched %s, rejected %s, nonempty %s, paths %s', matched, rejected, nonempty, paths);
    PERFORM gql.drop_graph('diff_paths');
END $$;

-- A flagger placeholder must never be resolved as a real graph by DDL.
DO $body$
DECLARE
    cmd text;
    original oid;
BEGIN
    PERFORM gql.execute_ddl('CREATE GRAPH param_graph ANY');
    PERFORM gql.create_node('param_graph','{"v":1}');
    original := 'param_graph.nodes'::regclass;
    FOREACH cmd IN ARRAY ARRAY[
        'DROP GRAPH $$g', 'DROP GRAPH GRAPH $g', 'CREATE OR REPLACE GRAPH $$g ANY',
        'CREATE GRAPH clone_g ANY AS COPY OF $$g', 'CREATE GRAPH clone_g LIKE GRAPH $g',
        'CREATE GRAPH clone_g ANY AS COPY OF EXTERNAL ''param_graph'''
    ] LOOP
        BEGIN
            PERFORM gql.execute_ddl(cmd);
            RAISE EXCEPTION 'executed unresolved graph reference %', cmd;
        EXCEPTION WHEN feature_not_supported THEN NULL;
        END;
        ASSERT to_regclass('param_graph.nodes') = original;
        ASSERT (SELECT count(*) = 1 AND bool_and(properties = '{"v":1}') FROM param_graph.nodes);
        ASSERT to_regclass('clone_g.nodes') IS NULL;
    END LOOP;
    BEGIN
        PERFORM gql.request('DROP GRAPH $$g');
        RAISE EXCEPTION 'executed unbound graph parameter through gql.request';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    ASSERT to_regclass('param_graph.nodes') = original;
    ASSERT EXISTS (SELECT FROM gql.flag('DROP GRAPH $$g') WHERE feature_id = 'GE04');
    PERFORM gql.drop_graph('param_graph');
END $body$;
DROP EXTENSION pg_gql;
SELECT 'write safety ok';
