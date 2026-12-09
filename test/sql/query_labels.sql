-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;
CREATE ROLE gql_label_reader;
SELECT gql.create_graph('label_graph') \gset

DO $$
DECLARE
    g text := 'label_graph';
    pattern text := 'MATCH TRAIL p = (a:Source)-[:Link]->{0,2}(b:Target&Active) RETURN PATH_LENGTH(p)';
    max_labels text[] := ARRAY(SELECT 'l' || i FROM generate_series(1,16) AS s(i));
    invalid text[];
    statement text;
BEGIN
    ASSERT (SELECT labels = ARRAY['Source','Active'] FROM gql.execute(g,
        'INSERT (n:Source&Active {v: 1}) RETURN LABELS(n)') AS t(labels text[]));
    PERFORM gql.create_node(g);
    PERFORM * FROM gql.execute(g,'INSERT (n:Target&Active) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    PERFORM * FROM gql.execute(g,'INSERT (n:Target&Secret) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    PERFORM * FROM gql.execute(g,'INSERT (n:source) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    PERFORM * FROM gql.execute(g,'INSERT (n:Target&Active) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    PERFORM gql.create_edge(g, '1', '2', 'Link');
    PERFORM gql.create_edge(g, '2', '3', 'Link');
    PERFORM gql.create_edge(g, '1', '4', 'Link');
    PERFORM gql.create_edge(g, '1', '1', 'Loop');
    PERFORM gql.create_edge(g, '1', '6', 'Link', '{"private":true}');
    PERFORM gql.create_edge(g, '1', '3', 'Other');

    ASSERT (SELECT labels = '{}'::text[] FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 2 RETURN LABELS(n)') AS t(labels text[]));
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH (n:Active&Source) RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    ASSERT (SELECT array_agg(id) = ARRAY['1'::gql.graphid] FROM gql.query(g,
        'MATCH (n IS Active&(Source&Active)) RETURN GRAPH_ID(n)') AS t(id gql.graphid)),
        'repeated positive labels in a conjunction are idempotent';
    ASSERT (SELECT present AND NOT absent FROM gql.query(g,
        'RETURN EXISTS { (IS Active&Active) } AS present, EXISTS { (IS Source&source&Source) } AS absent')
        AS t(present boolean, absent boolean)),
        'duplicate label terms do not mask a distinct case-sensitive requirement';
    ASSERT (SELECT id = '5' FROM gql.query(g,
        'MATCH (n:source) RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    ASSERT (SELECT id = '9' FROM gql.query(g,
        'MATCH (b:Target)<-[e:Link]-(:Source) WHERE GRAPH_ID(b) = 4 RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT (SELECT labels = ARRAY['Source','Active'] FROM gql.query(g,
        'MATCH (n:Source)-[:Loop]->(n:Active) RETURN LABELS(n)') AS t(labels text[]));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (n:Source)-[:Loop]->(n:Target) RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    ASSERT (SELECT v = '2'::jsonb FROM gql.execute(g,
        'MATCH (n:Source&Active) SET n.v = 2 RETURN n.v') AS t(v jsonb));
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
        'MATCH (:Source)-[e:Link]->(:Active&Secret) DELETE e RETURN GRAPH_ID(e)') AS t(id gql.graphid));

    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[1,3,6]::bigint[] FROM gql.query(g,
        'MATCH (n:Source|Target&!Secret) RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[4]::bigint[] FROM gql.query(g,
        'MATCH (n:(Source|Target)&!Active) RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[2]::bigint[] FROM gql.query(g,
        'MATCH (n:!(Source|Target|source)) RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[7,12]::bigint[] FROM gql.query(g,
        'MATCH (:!Target&Source)-[e:Link|Other|Other]-(b:!Secret WHERE GRAPH_ID(b) <> 6) RETURN GRAPH_ID(e)')
        AS t(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ()-[e:Link&Other]->() RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[1,3,4,5,6]::bigint[] FROM gql.query(g,
        'MATCH (n:%) RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[3,4,5,6]::bigint[] FROM gql.query(g,
        'MATCH (n) WHERE n IS NOT LABELED Source&Active AND n IS LABELED % RETURN GRAPH_ID(n)')
        AS t(id gql.graphid));
    ASSERT (SELECT array_agg(id::bigint) = ARRAY[7]::bigint[] FROM gql.query(g,
        'MATCH (:%)-[e:%]->(b) WHERE e IS NOT LABELED !Link AND b:!% RETURN GRAPH_ID(e)')
        AS t(id gql.graphid));
    ASSERT (SELECT array_agg(id::bigint) = ARRAY[7]::bigint[] FROM gql.query(g,
        'MATCH (IS % & Source)-[e IS (% & !Loop)]->(b IS !%) RETURN GRAPH_ID(e)')
        AS t(id gql.graphid)), 'IS introduces the same label expression on anonymous and named elements';
    ASSERT (SELECT count(*) = 1 AND bool_and(has_source) FROM gql.query(g,
        'MATCH (n:!(!Source))-[e IS !(!Link)]->(b IS !%)
         RETURN n IS LABELED !(!Source) AS has_source') AS t(has_source boolean)),
        'parentheses allow nested negation in node and edge patterns and labeled predicates';
    FOREACH statement IN ARRAY ARRAY[
        'MATCH (n:!!Source) RETURN GRAPH_ID(n)',
        'MATCH ()-[e IS ! /* separator */ !Link]->() RETURN GRAPH_ID(e)',
        'MATCH (n) WHERE n IS LABELED Source & !!Active RETURN GRAPH_ID(n)'
    ] LOOP
        BEGIN
            PERFORM FROM gql.query(g, statement) AS t(id gql.graphid);
            RAISE EXCEPTION 'executed stacked label negation: %', statement;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.flag(statement);
            RAISE EXCEPTION 'Flagger accepted stacked label negation: %', statement;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH (labels IS %)-[label IS Loop]->(labels) RETURN GRAPH_ID(labels)')
        AS t(id gql.graphid)), 'non-reserved label keywords can name element variables';
    ASSERT (SELECT id = '7' FROM gql.query(g,
        'MATCH (src WHERE GRAPH_ID(src) = 1)-[e IS Link]->(WHERE src IS LABELED Source)
         WHERE GRAPH_ID(e) = 7 RETURN GRAPH_ID(e)') AS t(id gql.graphid)),
        'an anonymous inline WHERE can refer to an earlier element variable';
    ASSERT (SELECT src = '1' AND dst = '4' FROM gql.query(g,
        'MATCH (`WHERE`:Source)-[WHERE -2 < +1]->(n:Secret)
         RETURN GRAPH_ID(`WHERE`) AS src, GRAPH_ID(n) AS dst') AS t(src gql.graphid, dst gql.graphid)),
        'anonymous inline conditions accept numeric operands and keep delimited names distinct';
    ASSERT (SELECT present AND NOT absent FROM gql.query(g,
        'RETURN EXISTS { (WHERE $enabled) } AS present, EXISTS { (WHERE $disabled) } AS absent',
        '{"enabled":true,"disabled":false}') AS t(present boolean, absent boolean)),
        'anonymous nodes inside graph-pattern EXISTS accept direct Boolean parameters';
    ASSERT (SELECT is_source AND NOT has_label AND is_link AND NOT is_other FROM gql.query(g,
        'MATCH (a)-[e]->(b) WHERE GRAPH_ID(e) = 7
         RETURN a IS LABELED (Source|source)&Active, b:%, e IS NOT LABELED (Other|Loop), e:Other')
        AS t(is_source boolean, has_label boolean, is_link boolean, is_other boolean)),
        'RETURN reports both true and false for matched nodes and edges without filtering';
    ASSERT (SELECT id = '2' AND has_label IS FALSE FROM gql.query(g,
        'MATCH (n) ORDER BY n:% LIMIT 1 RETURN GRAPH_ID(n), n IS LABELED %')
        AS t(id gql.graphid, has_label boolean));
    ASSERT (SELECT array_agg(flag) = ARRAY[true] FROM gql.query(g,
        'MATCH (n) RETURN DISTINCT n IS LABELED % ORDER BY n:% DESC LIMIT 1') AS t(flag boolean));
    ASSERT (SELECT array_agg(visits ORDER BY flag) = ARRAY[5,1]::bigint[] FROM gql.query(g,
        'MATCH (n) RETURN n IS NOT LABELED Target|Source|source AS flag, COUNT(*) AS visits
         GROUP BY flag ORDER BY flag DESC') AS t(flag boolean, visits bigint));
    ASSERT (SELECT labels_found = 2 FROM gql.query(g,
        'MATCH (n) RETURN COUNT(DISTINCT n IS LABELED %) GROUP BY ()') AS t(labels_found bigint));
    ASSERT (SELECT id = '3' FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 1 OR GRAPH_ID(n) = 3
         RETURN n:Source, GRAPH_ID(n) ORDER BY n IS LABELED Target DESC LIMIT 1')
        AS t(is_source boolean, id gql.graphid)),
        'sort-key resolution must not confuse different predicates on the same variable';
    ASSERT (SELECT is_source IS FALSE FROM gql.query(g,
        'MATCH (n) RETURN n:Source ORDER BY n IS NOT LABELED Source DESC LIMIT 1')
        AS t(is_source boolean)), 'outer negation is part of the sort expression';

    ASSERT (SELECT array_agg(hops ORDER BY hops) FROM gql.query(g,
        pattern, '{}', 100, 5) AS t(hops int)) = ARRAY[1,2];
    BEGIN
        PERFORM * FROM gql.query(g, pattern, '{}', 100, 4) AS t(hops int);
        RAISE EXCEPTION 'a prefix that fails its terminal label condition was not counted';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT hops = 0 FROM gql.query(g,
        'MATCH WALK p = (:Source)-[:Link]->{0}(:Active) RETURN PATH_LENGTH(p)', '{}', 1, 1)
        AS t(hops int));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH WALK (:Source)-[:Link]->{0}(b:Target) RETURN GRAPH_ID(b)', '{}', 1, 1)
        AS t(id gql.graphid));
    ASSERT (SELECT array_agg(hops) = ARRAY[0] FROM gql.query(g,
        'MATCH WALK p = (:!%)-[:!%]->{0,1}(b:!%) WHERE b IS NOT LABELED % RETURN PATH_LENGTH(p)',
        '{}', 1, 1) AS t(hops int));
    ASSERT (SELECT hops = 2 FROM gql.query(g,
        'MATCH ANY SHORTEST ACYCLIC p = (:Source)-[:Link]->{1,2}(:Target&Active)
         WHERE NODE_IDS(p) = $route RETURN PATH_LENGTH(p)', '{"route":[1,2,3]}') AS t(hops int));
    ASSERT (SELECT array_agg(hops ORDER BY hops) = ARRAY[1,2] FROM gql.query(g,
        'MATCH TRAIL p = (:Source|source)-[:!(Other|Loop)]->{0,2}(:Target&!Secret) RETURN PATH_LENGTH(p)')
        AS t(hops int));
    ASSERT (SELECT array_agg(ids::text) = ARRAY['{1,2,3}'] FROM gql.query(g,
        'MATCH TRAIL p = ((:Source|!Target)-[:Link|Other]->(:!Secret&!Source)){2}(:Target&!Secret)
         RETURN NODE_IDS(p)') AS t(ids gql.graphid[]));
    ASSERT (SELECT array_agg(ids::text) = ARRAY['{1,2,3}'] FROM gql.query(g,
        'MATCH TRAIL p = (:Source) (()-[IS % & Link]->(n WHERE n IS LABELED !%|Target&!Secret)){2}
         RETURN NODE_IDS(p)') AS t(ids gql.graphid[]));
    ASSERT (SELECT array_agg(hops) = ARRAY[2] FROM gql.query(g,
        'MATCH ANY SHORTEST TRAIL p = (a)-[:Link]->{1,2}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3 AND a:Source AND b:Target RETURN PATH_LENGTH(p)')
        AS t(hops int));
    ASSERT (SELECT at_source IS TRUE AND at_target IS TRUE AND hops = 2 FROM gql.query(g,
        'MATCH ANY SHORTEST TRAIL p = (a)-[:Link]->{1,2}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3 RETURN a:Source, b IS NOT LABELED !Target, PATH_LENGTH(p)')
        AS t(at_source boolean, at_target boolean, hops int));
    ASSERT (SELECT first_link IS TRUE AND middle_labeled IS FALSE FROM gql.query(g,
        'MATCH TRAIL (:Source)-[e:Link]->(m)-[:Link]->{1}(:Target)
         WHERE GRAPH_ID(e) = 7 RETURN e:Link, m:%')
        AS t(first_link boolean, middle_labeled boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ALL SHORTEST TRAIL p = (a)-[e]->()-[:Link]->{0,1}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3 AND e IS LABELED Link RETURN PATH_LENGTH(p)')
        AS t(hops int));
    ASSERT (SELECT array_agg(hops) = ARRAY[2] FROM gql.query(g,
        'MATCH ALL SHORTEST TRAIL p = (a)-[e WHERE e IS LABELED Link]->()-[:Link]->{0,1}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3 RETURN PATH_LENGTH(p)') AS t(hops int));
    ASSERT (SELECT array_agg(id::bigint) = ARRAY[7]::bigint[] AND bool_and(is_link) FROM gql.execute(g,
        'MATCH TRAIL (:Source)-[e IS %&(Link|Other)&!Other]->(:!(Secret|Target))-[:Link|Loop]->{1}(:Target&!Secret)
         SET e.checked = true RETURN GRAPH_ID(e), e IS LABELED Link') AS t(id gql.graphid, is_link boolean));

    ASSERT (SELECT labels = ARRAY['Target','Active'] AND ids::bigint[] = ARRAY[3,1]::bigint[]
            AND at_target IS TRUE AND new_label IS TRUE
        FROM gql.execute(g, 'MATCH (a:Source|Unused),(b:Target&!Secret)
        WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3
        INSERT p = (b)<-[e:Back]-(a) RETURN LABELS(b), NODE_IDS(p), b:Target, e:Back')
        AS t(labels text[], ids gql.graphid[], at_target boolean, new_label boolean));
    ASSERT (SELECT labels = ARRAY['Source','Active'] FROM gql.execute(g,
        'MATCH (a:Source) WHERE GRAPH_ID(a) = 1 INSERT (a)-[:Self]->(a) RETURN LABELS(a)')
        AS t(labels text[]));
    ASSERT NOT EXISTS (SELECT FROM gql.execute(g,
        'MATCH (a:Missing),(b:Target) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3
         INSERT (a)-[e:Back]->(b) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT currval('label_graph.id_seq') = 14;

    FOR invalid IN SELECT v FROM (VALUES
        (ARRAY['']), (ARRAY['Source','Source']), (ARRAY[NULL::text]),
        (ARRAY[repeat(chr(67008), 128)]), ('[2:2]={Source}'::text[]), (ARRAY[['Source']]),
        (ARRAY(SELECT i::text FROM generate_series(1,17) AS s(i)))
    ) AS cases(v) LOOP
        BEGIN
            UPDATE label_graph.nodes SET labels = invalid WHERE id = '1';
            RAISE EXCEPTION 'accepted invalid stored labels: %', invalid;
        EXCEPTION WHEN check_violation THEN NULL;
        END;
    END LOOP;
    FOR statement IN SELECT s FROM (VALUES
        ('INSERT (n:Source&Source) RETURN GRAPH_ID(n)'),
        ('INSERT (n:' || array_to_string(max_labels || ARRAY['overflow'], '&') || ') RETURN GRAPH_ID(n)')
    ) AS cases(s) LOOP
        BEGIN
            PERFORM * FROM gql.execute(g, statement) AS t(id gql.graphid);
            RAISE EXCEPTION 'accepted invalid GQL node labels: %', statement;
        EXCEPTION WHEN duplicate_object OR program_limit_exceeded THEN NULL;
        END;
    END LOOP;
    ASSERT currval('label_graph.id_seq') = 14;
    FOREACH statement IN ARRAY ARRAY[
        'INSERT (n:Source|Active) RETURN GRAPH_ID(n)',
        'INSERT (a)-[:!Link]->(b) RETURN GRAPH_ID(a)',
        'INSERT (n:%) RETURN GRAPH_ID(n)'
    ] LOOP
        BEGIN
            PERFORM * FROM gql.execute(g, statement) AS t(id gql.graphid);
            RAISE EXCEPTION 'accepted a label expression in INSERT: %', statement;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;
    ASSERT currval('label_graph.id_seq') = 14;
    ASSERT (SELECT labels = max_labels FROM gql.execute(g,
        'INSERT (n:' || array_to_string(max_labels, '&') || ') RETURN LABELS(n)') AS t(labels text[]));
    ASSERT (SELECT array_agg(v) = ARRAY['2'::jsonb] AND bool_and(source AND target AND copied) FROM gql.execute(g,
        'MATCH TRAIL (a)-[:Link&!Other]->{2}(b) WHERE a IS LABELED Source|source AND b:Target&!Secret
         INSERT (n:Copied {v: a.v}) RETURN n.v, a:Source, b:Target, n:Copied')
        AS t(v jsonb, source boolean, target boolean, copied boolean));

    FOREACH statement IN ARRAY ARRAY[
        'MATCH (n:' || array_to_string(max_labels || ARRAY['overflow'], '|') || ') RETURN GRAPH_ID(n)',
        'MATCH (n) WHERE n IS LABELED ' || repeat('%|',16) || '% RETURN GRAPH_ID(n)',
        'MATCH (n:' || repeat('!(',16) || '!Source' || repeat(')',16) || ') RETURN GRAPH_ID(n)'
    ] LOOP
        BEGIN
            PERFORM * FROM gql.query(g, statement) AS t(id gql.graphid);
            RAISE EXCEPTION 'accepted an oversized label expression: %', statement;
        EXCEPTION WHEN program_limit_exceeded THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH (n:' || repeat('!(',16) || 'Source' || repeat(')',16) || ') RETURN GRAPH_ID(n)')
        AS t(id gql.graphid)), '32 levels of label parentheses and negation are accepted';
    FOREACH statement IN ARRAY ARRAY[
        'MATCH p = (n) WHERE p IS LABELED % RETURN n:%',
        'MATCH TRAIL ()-[e]->{1}(b) WHERE e:Link RETURN b:%',
        'MATCH p = (n) RETURN p:%',
        'MATCH TRAIL ()-[e]->{1}(b) RETURN e IS LABELED Link'
    ] LOOP
        BEGIN
            PERFORM * FROM gql.query(g, statement) AS t(flag boolean);
            RAISE EXCEPTION 'a label predicate accepted a path or group variable: %', statement;
        EXCEPTION WHEN datatype_mismatch THEN NULL;
        END;
    END LOOP;
END;
$$;

CREATE INDEX node_label_gin ON label_graph.nodes USING gin (labels);
SET enable_seqscan = off;
UPDATE label_graph.nodes SET labels = ARRAY['Indexed'] WHERE id = '5';
DO $$
DECLARE
    plan jsonb;
BEGIN
    EXECUTE 'EXPLAIN (FORMAT JSON) SELECT id FROM label_graph.nodes
             WHERE labels COLLATE pg_catalog."C" @> ARRAY[''Indexed'']' INTO plan;
    ASSERT plan #>> '{0,Plan,Plans,0,Index Name}' = 'node_label_gin';
    ASSERT (SELECT id = '5' FROM gql.query('label_graph',
        'MATCH (n:Indexed) RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.query('label_graph',
        'MATCH (n:source) RETURN GRAPH_ID(n)') AS t(id gql.graphid));
END;
$$;
RESET enable_seqscan;

ALTER TABLE label_graph.nodes ENABLE ROW LEVEL SECURITY;
ALTER TABLE label_graph.edges ENABLE ROW LEVEL SECURITY;
CREATE POLICY no_secret_nodes ON label_graph.nodes FOR SELECT USING (NOT labels @> ARRAY['Secret']);
CREATE POLICY public_insert ON label_graph.nodes FOR INSERT WITH CHECK (labels @> ARRAY['Public']);
CREATE POLICY visible_edges ON label_graph.edges FOR SELECT USING (NOT properties ? 'private');
GRANT USAGE ON SCHEMA gql, label_graph TO gql_label_reader;
GRANT SELECT ON label_graph._graph, label_graph.nodes, label_graph.edges, label_graph._ids TO gql_label_reader;
GRANT INSERT (id, properties) ON label_graph.nodes TO gql_label_reader;
GRANT INSERT (kind) ON label_graph._ids TO gql_label_reader;
GRANT USAGE ON SEQUENCE label_graph.id_seq TO gql_label_reader;
SET ROLE gql_label_reader;
DO $$
DECLARE
    g text := 'label_graph';
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (n:Secret) RETURN LABELS(n)') AS t(labels text[]));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (:Source)-[e:Link]->(:Target) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT (SELECT id = '3' FROM gql.query(g,
        'MATCH TRAIL (:Source)-[:Link]->{1,2}(b:Target) RETURN GRAPH_ID(b)', '{}', 1, 3)
        AS t(id gql.graphid));
    ASSERT (SELECT array_agg(id::bigint) = ARRAY[12]::bigint[] FROM gql.query(g,
        'MATCH (IS %)-[e IS %]->(b) WHERE e IS NOT LABELED Loop|Back|Self AND b IS LABELED Target|Secret
         RETURN GRAPH_ID(e)')
        AS t(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ANY SHORTEST TRAIL (a:Source|Indexed)-[:Link|Other]-{1,2}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 6 AND b IS LABELED Target&!Secret
         RETURN b IS LABELED Target') AS t(at_target boolean));
    BEGIN
        PERFORM * FROM gql.execute(g, 'INSERT (n:Public) RETURN LABELS(n)') AS t(labels text[]);
        RAISE EXCEPTION 'labeled INSERT did not require a grant on the new column';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
RESET ROLE;
GRANT INSERT (labels) ON label_graph.nodes TO gql_label_reader;
SET ROLE gql_label_reader;
DO $$
DECLARE
    pattern text;
BEGIN
    FOREACH pattern IN ARRAY ARRAY['(n:Active)', '(n:Public&Secret)'] LOOP
        BEGIN
            PERFORM * FROM gql.execute('label_graph', 'INSERT ' || pattern || ' RETURN LABELS(n)')
                AS t(labels text[]);
            RAISE EXCEPTION 'labeled INSERT did not enforce INSERT and SELECT policies';
        EXCEPTION WHEN insufficient_privilege THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT labels = ARRAY['Public'] FROM gql.execute('label_graph',
        'INSERT (n:Public) RETURN LABELS(n)') AS t(labels text[]));
END;
$$;
RESET ROLE;
BEGIN;
DO $$
DECLARE
    g text;
    sql_matches bigint;
    source text;
BEGIN
    IF NOT EXISTS (SELECT FROM pg_collation WHERE collprovider = 'i') THEN
        RETURN;
    END IF;
    CREATE COLLATION gql.label_casefold
        (provider = icu, locale = 'und-u-ks-level2', deterministic = false);
    PERFORM gql.request('CREATE GRAPH label_native ANY');
    PERFORM gql.create_graph('label_jsonb');
    FOREACH g IN ARRAY ARRAY['label_native', 'label_jsonb'] LOOP
        EXECUTE format('ALTER TABLE %I.edges ALTER COLUMN label TYPE text COLLATE gql.label_casefold', g);
        EXECUTE format('INSERT INTO %I._ids (id, kind) VALUES (''1'', ''n''), (''2'', ''e'')', g);
        EXECUTE format('INSERT INTO %I.nodes (id) VALUES (''1'')', g);
        EXECUTE format('INSERT INTO %I.edges (id, source, target, label) VALUES (''2'', ''1'', ''1'', ''EdgeMark'')', g);
        EXECUTE format('SELECT count(*) FROM %I.edges WHERE label = ''edgemark''', g)
            INTO sql_matches;
        ASSERT sql_matches = 1, 'SQL equality follows the column collation';

        EXECUTE format('ALTER ROLE CURRENT_USER SET pg_gql.home_graph TO %L', g);
        PERFORM gql.request('SESSION CLOSE');
        ASSERT (SELECT hit FROM gql.request('MATCH ()-[IS EdgeMark&!edgemark]->() RETURN TRUE AS hit')
            AS t(hit boolean)), 'edge label expressions distinguish canonical names';
        source := 'MATCH ()-[IS ' || repeat('EdgeMark&', 20) || 'edgemark]->() RETURN TRUE AS hit';
        ASSERT NOT EXISTS (SELECT FROM gql.request(source) AS t(hit boolean)),
            'wide edge label conjunction does not equate distinct names';
        ASSERT (SELECT hit FROM gql.request('MATCH (n) RETURN EXISTS { (n)-[:EdgeMark]->() }'
            || ' AND NOT EXISTS { (n)-[:edgemark]->() } AS hit') AS t(hit boolean)),
            'correlated EXISTS keeps canonical equality when the same pattern varies its label';
        ASSERT (SELECT hit FROM gql.request('OPTIONAL MATCH ()-[e:edgemark]->() RETURN e IS NULL AS hit')
            AS t(hit boolean)), 'the case variant cannot prevent optional null extension';
        ASSERT NOT EXISTS (SELECT FROM gql.query(g,
            'MATCH ()-[e]->() WHERE e IS LABELED edgemark RETURN GRAPH_ID(e)') AS t(id gql.graphid)),
            'direct label predicates also use canonical equality';
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END;
$$;
ROLLBACK;
SELECT gql.drop_graph('label_graph') \gset
REVOKE USAGE ON SCHEMA gql FROM gql_label_reader;
DROP ROLE gql_label_reader;
DROP EXTENSION pg_gql;
SELECT 'GQL node label checks passed';
