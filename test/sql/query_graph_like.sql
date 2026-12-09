-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;

SELECT gql.execute_ddl($gql$
    CREATE GRAPH InlineSource PROPERTY GRAPH {
        NODE TypePerson :Person {name STRING NOT NULL} AS person, NODE TeamType (:Team),
        DIRECTED RELATIONSHIP :MEMBER_OF CONNECTING (TeamType <- person)
    }
$gql$) \gset
SELECT id FROM gql.execute('InlineSource',
    'INSERT (:Person {name: ''Original''})-[e:MEMBER_OF]->(:Team) RETURN GRAPH_ID(e)') AS t(id gql.graphid) \gset
ALTER TABLE "InlineSource".nodes ENABLE ROW LEVEL SECURITY;
ALTER TABLE "InlineSource".nodes FORCE ROW LEVEL SECURITY;

CREATE SCHEMA private_types;
SELECT gql.execute_ddl('CREATE GRAPH TYPE private_types.Named { VERTEX TYPE LABEL Named {p INTEGER NOT NULL} }') \gset
REVOKE USAGE ON DOMAIN private_types."Named" FROM PUBLIC;
SELECT gql.execute_ddl('CREATE GRAPH NamedSource TYPED private_types.Named') \gset
SELECT gql.execute_ddl('CREATE GRAPH OpenSource ANY') \gset
SELECT gql.execute_ddl('CREATE GRAPH EmptySource ANY') \gset

DO $$ DECLARE
    unlabeled gql.graphid;
    subset_node gql.graphid;
    first_node gql.graphid;
    second_node gql.graphid;
BEGIN
    unlabeled := gql.create_node('OpenSource');
    subset_node := gql.create_node('OpenSource', '{"name":null}');
    UPDATE "OpenSource".nodes SET labels = ARRAY['A'] WHERE id = subset_node;
    first_node := gql.create_node('OpenSource',
        '{"score":123456789012345678901234.56789,"name":"private sample","flag":true,"active":null}');
    second_node := gql.create_node('OpenSource', '{"score":null}');
    UPDATE "OpenSource".nodes SET labels = ARRAY['Z','A'] WHERE id = first_node;
    UPDATE "OpenSource".nodes SET labels = ARRAY['A','Z'] WHERE id = second_node;
    PERFORM gql.create_edge('OpenSource', first_node, unlabeled, 'LINK', '{"active":false}');
    PERFORM gql.create_edge('OpenSource', second_node, unlabeled, 'LINK', '{"active":null}');
    PERFORM gql.create_node('OpenSource') FROM generate_series(1, 128);
END $$;

BEGIN;
ALTER TABLE "InlineSource"._graph ALTER COLUMN _type_declaration SET EXPRESSION AS (generation::text);
DO $$ BEGIN
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH rejected LIKE InlineSource');
        RAISE EXCEPTION 'LIKE accepted a nonliteral declaration';
    EXCEPTION WHEN invalid_object_definition THEN NULL;
    END;
END $$;
ROLLBACK;

CREATE ROLE gql_like_builder;
SELECT format('GRANT CREATE ON DATABASE %I TO gql_like_builder', current_database()) \gexec
CREATE SCHEMA derived_types AUTHORIZATION gql_like_builder;
GRANT USAGE ON SCHEMA gql, "InlineSource", "NamedSource" TO gql_like_builder;
GRANT SELECT ON "InlineSource".nodes, "InlineSource".edges TO gql_like_builder;
GRANT SELECT ON "NamedSource"._graph, "NamedSource".nodes, "NamedSource".edges TO gql_like_builder;
GRANT USAGE ON SCHEMA "OpenSource", "EmptySource" TO gql_like_builder;
GRANT SELECT ON "OpenSource"._graph, "OpenSource".nodes TO gql_like_builder;
GRANT SELECT ON "EmptySource"._graph, "EmptySource".nodes TO gql_like_builder;
SET ROLE gql_like_builder;
DO $$ BEGIN
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH TYPE derived_types.Rejected LIKE InlineSource');
        RAISE EXCEPTION 'LIKE bypassed source metadata privileges';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH rejected LIKE EmptySource');
        RAISE EXCEPTION 'empty inference bypassed the source edge SELECT privilege';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END $$;
RESET ROLE;
GRANT SELECT ON "InlineSource"._graph TO gql_like_builder;
GRANT SELECT ON "OpenSource".edges TO gql_like_builder;
GRANT SELECT ON "EmptySource".edges TO gql_like_builder;
ALTER TABLE "OpenSource".nodes ENABLE ROW LEVEL SECURITY;
ALTER TABLE "EmptySource".edges ENABLE ROW LEVEL SECURITY;
CREATE POLICY filter_labeled_nodes ON "OpenSource".nodes FOR SELECT USING (labels = '{}');
SET ROLE gql_like_builder;
DO $$ BEGIN
    ASSERT EXISTS (SELECT FROM "OpenSource".nodes);
    ASSERT NOT EXISTS (SELECT FROM "OpenSource".nodes WHERE labels <> '{}');
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH TYPE derived_types.Rejected LIKE OpenSource');
        RAISE EXCEPTION 'LIKE inferred from partially visible data';
    EXCEPTION WHEN insufficient_privilege THEN
        ASSERT SQLERRM LIKE '%row-level security%';
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH TYPE derived_types.Rejected LIKE EmptySource');
        RAISE EXCEPTION 'empty inference bypassed active row-level security';
    EXCEPTION WHEN insufficient_privilege THEN
        ASSERT SQLERRM LIKE '%row-level security%';
    END;
    ASSERT current_setting('row_security') = 'on';
END $$;
RESET ROLE;
ALTER TABLE "OpenSource".nodes DISABLE ROW LEVEL SECURITY;
ALTER TABLE "EmptySource".edges DISABLE ROW LEVEL SECURITY;
SET ROLE gql_like_builder;
DO $$ BEGIN
    ASSERT NOT EXISTS (SELECT FROM "InlineSource".nodes);
    ASSERT NOT EXISTS (SELECT FROM "NamedSource".nodes);
    ASSERT NOT has_schema_privilege('private_types', 'USAGE');
    PERFORM gql.execute_ddl('CREATE GRAPH TYPE derived_types.Inline LIKE InlineSource');
    PERFORM gql.execute_ddl('CREATE GRAPH TYPE IF NOT EXISTS derived_types.Inline LIKE no_source');
    PERFORM gql.execute_ddl('CREATE GRAPH derived_named LIKE NamedSource');
    PERFORM gql.execute_ddl('CREATE GRAPH IF NOT EXISTS derived_named LIKE no_source');
    PERFORM gql.execute_ddl('CREATE GRAPH derived_inline TYPED derived_types.Inline');
    ASSERT (SELECT _type_declaration FROM derived_inline._graph) =
           (SELECT _type_declaration FROM "InlineSource"._graph);
    ASSERT (SELECT _type_declaration FROM derived_named._graph) =
           (SELECT _type_declaration FROM "NamedSource"._graph);

    PERFORM gql.execute_ddl('CREATE GRAPH derived_empty LIKE EmptySource');
    PERFORM gql.execute_ddl('CREATE GRAPH TYPE derived_types.Empty LIKE EmptySource');
    PERFORM gql.execute_ddl('CREATE GRAPH derived_open LIKE OpenSource');
    PERFORM gql.execute_ddl('CREATE GRAPH TYPE derived_types.Observed LIKE OpenSource');
    PERFORM gql.execute_ddl('CREATE GRAPH TYPE derived_types.ObservedCopy COPY OF derived_types.Observed');
    PERFORM gql.execute_ddl('DROP GRAPH TYPE derived_types.Observed');
    PERFORM gql.execute_ddl('CREATE GRAPH derived_bound TYPED derived_types.ObservedCopy');
    ASSERT (SELECT _type_declaration FROM derived_open._graph) =
           (SELECT _type_declaration FROM derived_bound._graph);
    ASSERT (SELECT position('score DECIMAL' IN _type_declaration) > 0
                   AND position('private sample' IN _type_declaration) = 0
            FROM derived_open._graph);
    ASSERT current_setting('row_security') = 'on';
END $$;
RESET ROLE;

SELECT gql.execute_ddl('DROP GRAPH EmptySource') \gset
SELECT gql.execute_ddl('DROP GRAPH InlineSource') \gset
SELECT gql.execute_ddl('DROP GRAPH NamedSource') \gset
SELECT gql.execute_ddl('DROP GRAPH TYPE private_types.Named') \gset
DROP SCHEMA private_types;
DO $$ BEGIN
    PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH OpenSource LIKE OpenSource');
    ASSERT NOT EXISTS (SELECT FROM "OpenSource".nodes);
    ASSERT NOT EXISTS (SELECT FROM "OpenSource".edges);
    ASSERT (SELECT _type_declaration FROM "OpenSource"._graph) =
           (SELECT _type_declaration FROM derived_open._graph);
END $$;
SELECT gql.execute_ddl('DROP GRAPH OpenSource') \gset

SET ROLE gql_like_builder;
DO $$ DECLARE
    graph text;
BEGIN
    PERFORM gql.execute_ddl('CREATE GRAPH TYPE derived_types.EmptyCopy COPY OF derived_types.Empty');
    PERFORM gql.execute_ddl('DROP GRAPH TYPE derived_types.Empty');
    PERFORM gql.execute_ddl('CREATE GRAPH derived_empty_bound TYPED derived_types.EmptyCopy');
    PERFORM gql.execute_ddl('CREATE GRAPH derived_empty_replay LIKE derived_empty');

    FOREACH graph IN ARRAY ARRAY['derived_empty', 'derived_empty_bound', 'derived_empty_replay'] LOOP
        BEGIN
            PERFORM gql.create_node(graph);
            RAISE EXCEPTION 'empty inferred type admitted an unlabeled node: %', graph;
        EXCEPTION WHEN check_violation THEN NULL;
        END;
        PERFORM gql.execute_ddl('DROP GRAPH ' || graph);
    END LOOP;
    PERFORM gql.execute_ddl('DROP GRAPH TYPE derived_types.EmptyCopy');
END $$;
SELECT gql.execute_ddl('CREATE GRAPH derived_again LIKE derived_named') \gset
SELECT gql.execute_ddl('DROP GRAPH derived_named') \gset
SELECT gql.execute_ddl('CREATE GRAPH derived_replay LIKE derived_open') \gset
DO $$ DECLARE
    from_node gql.graphid;
    empty_node gql.graphid;
    subset_node gql.graphid;
BEGIN
    ASSERT NOT EXISTS (SELECT FROM derived_open.nodes);
    ASSERT NOT EXISTS (SELECT FROM derived_open.edges);
    ASSERT NOT EXISTS (SELECT FROM derived_bound.nodes);
    ASSERT (SELECT _type_declaration FROM derived_replay._graph) =
           (SELECT _type_declaration FROM derived_open._graph);

    SELECT id INTO STRICT from_node FROM gql.execute('derived_replay',
        'INSERT (n:Z&A {score: 123456789012345678901234.56789, flag: null, name: ''new''}) RETURN GRAPH_ID(n)')
        AS t(id gql.graphid);
    ASSERT EXISTS (SELECT FROM gql.execute('derived_replay',
        'INSERT (n:Z&A) RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    empty_node := gql.create_node('derived_replay');
    SELECT id INTO STRICT subset_node FROM gql.execute('derived_replay',
        'INSERT (n:A {name: ''subset''}) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    PERFORM gql.set_properties('derived_replay', from_node, '{"active":null}');
    PERFORM gql.set_properties('derived_replay', from_node, '{"active":true}');
    PERFORM gql.create_edge('derived_replay', from_node, empty_node, 'LINK');
    BEGIN
        PERFORM gql.create_edge('derived_replay', subset_node, empty_node, 'LINK');
        RAISE EXCEPTION 'inference widened a multi-label endpoint to a subset';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
    BEGIN
        PERFORM gql.create_edge('derived_replay', from_node, subset_node, 'LINK');
        RAISE EXCEPTION 'inference made the exact empty endpoint unrestricted';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
    BEGIN
        PERFORM gql.set_properties('derived_replay', from_node, '{"flag":"true"}');
        RAISE EXCEPTION 'inference failed to enforce a boolean property';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        PERFORM gql.set_properties('derived_replay', from_node, '{"active":"true"}');
        RAISE EXCEPTION 'inference failed to enforce a type inferred from an edge';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        PERFORM gql.set_properties('derived_replay', subset_node, '{"name":true}');
        RAISE EXCEPTION 'inference failed to enforce a type inferred from a different node type';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        PERFORM gql.set_properties('derived_replay', subset_node, '{"score":42}');
        RAISE EXCEPTION 'inference shared a property with a different exact label set';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        PERFORM gql.set_properties('derived_replay', empty_node, '{"active":true}');
        RAISE EXCEPTION 'inference allowed a key on a type where it was never observed';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
END $$;
SELECT gql.execute_ddl('DROP GRAPH derived_replay') \gset
SELECT gql.execute_ddl('DROP GRAPH derived_open') \gset
SELECT gql.execute_ddl('DROP GRAPH derived_bound') \gset
SELECT gql.execute_ddl('DROP GRAPH TYPE derived_types.ObservedCopy') \gset
DO $$ BEGIN
    ASSERT NOT EXISTS (SELECT FROM derived_inline.nodes);
    ASSERT NOT EXISTS (SELECT FROM derived_inline.edges);
    ASSERT (SELECT id = '3' FROM gql.execute('derived_inline',
        'INSERT (:Person {name: ''New''})-[e:MEMBER_OF]->(:Team) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    BEGIN
        PERFORM gql.create_edge('derived_inline', '2', '1', 'MEMBER_OF');
        RAISE EXCEPTION 'LIKE lost the source endpoint restriction';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
    ASSERT EXISTS (SELECT FROM gql.execute('derived_again',
        'INSERT (n:Named {p: 7}) RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    BEGIN
        PERFORM * FROM gql.execute('derived_again', 'INSERT (n:Named) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'LIKE lost the required property';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
END $$;
SELECT gql.execute_ddl('DROP GRAPH derived_inline') \gset
SELECT gql.execute_ddl('DROP GRAPH derived_again') \gset
SELECT gql.execute_ddl('DROP GRAPH TYPE derived_types.Inline') \gset
DROP SCHEMA derived_types;
RESET ROLE;
REVOKE USAGE ON SCHEMA gql FROM gql_like_builder;
SELECT format('REVOKE CREATE ON DATABASE %I FROM gql_like_builder', current_database()) \gexec
DROP ROLE gql_like_builder;

SELECT gql.execute_ddl('CREATE GRAPH bad_source ANY') \gset
DO $$ DECLARE
    value jsonb;
    spec record;
    first_node gql.graphid;
    second_node gql.graphid;
    extra_node gql.graphid;
BEGIN
    first_node := gql.create_node('bad_source');
    FOR spec IN SELECT * FROM (VALUES
        ('{"p":null}'::jsonb, '42804'),
        ('{"p":["not saved"]}'::jsonb, '42804'),
        ('{"p":{"nested":42}}'::jsonb, '42804'),
        ('{"":1}'::jsonb, '0A000'),
        (jsonb_build_object('a' || chr(9) || 'b', 1), '0A000'),
        (jsonb_build_object(repeat('k', 128), 1), '42622'),
        ((SELECT jsonb_object_agg('p' || i, i) FROM generate_series(1, 65) AS i), '54000')
    ) AS cases(properties, code) LOOP
        UPDATE bad_source.nodes SET properties = spec.properties WHERE id = first_node;
        BEGIN
            PERFORM gql.execute_ddl('CREATE GRAPH rejected LIKE bad_source');
            RAISE EXCEPTION 'LIKE accepted unrepresentable property evidence';
        EXCEPTION WHEN OTHERS THEN
            ASSERT SQLSTATE = spec.code, SQLERRM;
        END;
    END LOOP;

    second_node := gql.create_node('bad_source', '{"p":"not saved"}');
    UPDATE bad_source.nodes SET properties = '{"p":42}' WHERE id = first_node;
    FOREACH value IN ARRAY ARRAY['[]', '["A"]']::jsonb[] LOOP
        UPDATE bad_source.nodes
           SET labels = ARRAY(SELECT jsonb_array_elements_text(value)) WHERE id = second_node;
        BEGIN
            PERFORM gql.execute_ddl('CREATE GRAPH TYPE rejected LIKE bad_source');
            RAISE EXCEPTION 'LIKE accepted conflicting types for the same key';
        EXCEPTION WHEN datatype_mismatch THEN NULL;
        END;
    END LOOP;
    BEGIN
        UPDATE bad_source.nodes SET properties = '{"unknown":null}' WHERE id = second_node;
        PERFORM gql.create_edge('bad_source', first_node, second_node, 'LINK', '{"unknown":null,"p":42}');
        PERFORM gql.execute_ddl('CREATE GRAPH rejected LIKE bad_source');
        RAISE EXCEPTION 'LIKE accepted a key that was null across multiple types';
    EXCEPTION WHEN datatype_mismatch THEN
        ASSERT SQLERRM LIKE '%unknown%only null values in the source graph%';
    END;
    BEGIN
        UPDATE bad_source.nodes SET properties = '{"p":null}' WHERE id = second_node;
        PERFORM gql.create_edge('bad_source', first_node, second_node, 'LINK', '{"p":true}');
        PERFORM gql.execute_ddl('CREATE GRAPH TYPE rejected LIKE bad_source');
        RAISE EXCEPTION 'LIKE accepted conflicting scalar types from a node and an edge';
    EXCEPTION WHEN datatype_mismatch THEN
        ASSERT SQLERRM LIKE '%mixed scalar types%';
    END;
    UPDATE bad_source.nodes SET properties = '{}';
    UPDATE bad_source.nodes SET labels = ARRAY['A'] WHERE id = second_node;
    BEGIN
        PERFORM gql.create_edge('bad_source', first_node, second_node, repeat('x', 128));
        PERFORM gql.execute_ddl('CREATE GRAPH rejected LIKE bad_source');
        RAISE EXCEPTION 'LIKE accepted an oversized edge label';
    EXCEPTION WHEN name_too_long THEN NULL;
    END;
    BEGIN
        FOR i IN 1..63 LOOP
            extra_node := gql.create_node('bad_source');
            UPDATE bad_source.nodes SET labels = ARRAY['A' || i] WHERE id = extra_node;
        END LOOP;
        PERFORM gql.execute_ddl('CREATE GRAPH rejected LIKE bad_source');
        RAISE EXCEPTION 'LIKE exceeded the graph type count limit';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
END $$;

ALTER TABLE bad_source.nodes ADD CONSTRAINT gql_graph_type CHECK (true);
DO $$ BEGIN
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH TYPE rejected LIKE bad_source');
        RAISE EXCEPTION 'LIKE treated legacy closed type markers as an open graph';
    EXCEPTION WHEN feature_not_supported THEN
        ASSERT SQLERRM LIKE '%ambiguous closed type metadata%';
    END;
END $$;
SELECT gql.execute_ddl('DROP GRAPH bad_source') \gset

SELECT gql.execute_ddl($gql$
    CREATE GRAPH TYPE Multilabel {
        DIRECTED EDGE Joining LABEL JOINS CONNECTING (ActiveProfile <- ActiveAccount),
        NODE ActiveAccount (IS Account & Active {name STRING NOT NULL}),
        VERTEX TYPE ActiveProfile (LABELS Profile & Active),
        (:Account),
        (:Account & Active & Other),
        (:Profile)
    }
$gql$) \gset
SELECT gql.execute_ddl('CREATE GRAPH multi_source TYPED Multilabel') \gset
SELECT gql.execute_ddl('CREATE GRAPH multi_copy LIKE multi_source') \gset
SELECT gql.execute_ddl('DROP GRAPH multi_source') \gset
SELECT gql.execute_ddl('DROP GRAPH TYPE Multilabel') \gset
DO $$
DECLARE
    labels text[];
    statement text;
    node_id gql.graphid;
    edge_id gql.graphid;
    superset_id gql.graphid;
    subset_id gql.graphid;
    authority text;
BEGIN
    SELECT t.labels INTO STRICT labels FROM gql.execute('multi_copy',
        'INSERT (a:Active&Account {name: ''Ana''})-[:JOINS]->(:Profile&Active) RETURN LABELS(a)')
        AS t(labels text[]);
    ASSERT labels = ARRAY['Account', 'Active'];

    FOR statement IN SELECT s FROM (VALUES
        ('INSERT (n:Active) RETURN GRAPH_ID(n)'),
        ('INSERT (n:Active&Account&Unexpected {name: ''Ana''}) RETURN GRAPH_ID(n)'),
        ('INSERT (n:Active&account {name: ''Ana''}) RETURN GRAPH_ID(n)'),
        ('INSERT (n:Active&Account) RETURN GRAPH_ID(n)')
    ) AS cases(s) LOOP
        BEGIN
            PERFORM * FROM gql.execute('multi_copy', statement) AS t(id gql.graphid);
            RAISE EXCEPTION 'a copied multi-label type accepted an invalid GQL write: %', statement;
        EXCEPTION WHEN check_violation THEN
            GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
            ASSERT authority = 'gql_graph_type';
        END;
    END LOOP;
    BEGIN
        PERFORM * FROM gql.execute('multi_copy',
            'INSERT (:Account)-[e:JOINS]->(:Active&Profile) RETURN GRAPH_ID(e)') AS t(id gql.graphid);
        RAISE EXCEPTION 'a subset of the source labels passed the GQL endpoint check';
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
        ASSERT authority = 'edge_source_type';
    END;

    WITH reserved AS (INSERT INTO multi_copy._ids (kind) VALUES ('n') RETURNING id)
    INSERT INTO multi_copy.nodes AS n (id, labels)
    SELECT id, ARRAY['Profile', 'Active'] FROM reserved RETURNING n.id, n.labels INTO node_id, labels;
    ASSERT labels = ARRAY['Active', 'Profile'];
    INSERT INTO multi_copy._ids (kind) VALUES ('e') RETURNING id INTO edge_id;
    INSERT INTO multi_copy.edges (id, source, target, label) VALUES (edge_id, '1', node_id, 'JOINS');
    UPDATE multi_copy.nodes SET labels = ARRAY['Profile', 'Active'] WHERE id = node_id;
    ASSERT EXISTS (SELECT FROM multi_copy.edges WHERE id = edge_id);

    BEGIN
        UPDATE multi_copy.nodes SET labels = ARRAY['Profile'] WHERE id = node_id;
        RAISE EXCEPTION 'a directly relabeled node invalidated a copied multi-label endpoint';
    EXCEPTION WHEN restrict_violation THEN
        GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
        ASSERT authority = 'edge_target_type';
    END;

    SELECT id INTO STRICT superset_id FROM gql.execute('multi_copy',
        'INSERT (n:Other & Account & Active) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    SELECT id INTO STRICT subset_id FROM gql.execute('multi_copy',
        'INSERT (n:Profile) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    BEGIN
        INSERT INTO multi_copy._ids (kind) VALUES ('e') RETURNING id INTO edge_id;
        INSERT INTO multi_copy.edges (id, source, target, label) VALUES (edge_id, superset_id, node_id, 'JOINS');
        RAISE EXCEPTION 'a superset of the source labels passed the SQL endpoint check';
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
        ASSERT authority = 'edge_source_type';
    END;
    BEGIN
        INSERT INTO multi_copy._ids (kind) VALUES ('e') RETURNING id INTO edge_id;
        INSERT INTO multi_copy.edges (id, source, target, label) VALUES (edge_id, '1', subset_id, 'JOINS');
        RAISE EXCEPTION 'a subset of the target labels passed the SQL endpoint check';
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
        ASSERT authority = 'edge_target_type';
    END;
END $$;
SELECT gql.execute_ddl('CREATE OR REPLACE GRAPH multi_copy LIKE multi_copy') \gset
SELECT gql.execute_ddl('DROP GRAPH multi_copy') \gset

SELECT gql.execute_ddl($gql$
    CREATE GRAPH TYPE ImplicationSource {
        DIRECTED EDGE Assignment IMPLIES LABEL ASSIGNED {edge_note STRING NOT NULL} CONNECTING (member TO TeamType),
        (:Base & `IMPLIES`)-[:BY_KEY iMpLiEs]->(:Team & `Group` & Active),
        (:`IMPLIES` & Active & Base)<-[:BACK_KEY]-(:Team),
        NODE TYPE `IMPLIES` (member LABELS `IMPLIES` & Base iMpLiEs IS Active {note STRING NOT NULL}),
        VERTEX TeamType LABEL Team => LABELS Active & `Group`,
        DIRECTED EDGE LABEL KEY_ONLY CONNECTING (short TO finished),
        NODE TYPE Short (short IS Replay & Key => {note STRING NOT NULL}),
        NODE LABEL KeyOnly iMpLiEs AS finished,
        (context_kind)-[:IMPLIED_ONLY]->(keyless),
        (context_kind :Context),
        NODE TYPE LABEL iMpLiEs LABELS Replayed & Extra {note STRING NOT NULL} AS keyless,
        (:Base & Active),
        (:Team & `Group`)
    }
$gql$) \gset
SELECT gql.execute_ddl('CREATE GRAPH implied_source TYPED ImplicationSource') \gset
SELECT gql.execute_ddl('CREATE GRAPH implied_like LIKE implied_source') \gset
SELECT gql.execute_ddl('CREATE GRAPH TYPE ImplicationLike LIKE implied_like') \gset
SELECT gql.execute_ddl('CREATE GRAPH TYPE ImplicationCopy COPY OF ImplicationLike') \gset
SELECT gql.execute_ddl('DROP GRAPH implied_source') \gset
SELECT gql.execute_ddl('DROP GRAPH TYPE ImplicationSource') \gset
SELECT gql.execute_ddl('DROP GRAPH TYPE ImplicationLike') \gset
SELECT gql.execute_ddl('CREATE GRAPH implied_copy TYPED ImplicationCopy') \gset
DO $$
DECLARE
    statement text;
    graph text;
    labels text[];
    invalid_labels text[];
    authority text;
    node_id gql.graphid;
    team_id gql.graphid;
    subset_id gql.graphid;
    edge_id gql.graphid;
    edge_label text;
BEGIN
    ASSERT (SELECT _type_declaration FROM implied_copy._graph) =
           (SELECT _type_declaration FROM implied_like._graph);
    ASSERT (SELECT strpos(_type_declaration, 'IS Replay & Key => {note STRING NOT NULL}') > 0
               AND strpos(_type_declaration, 'LABEL KeyOnly iMpLiEs AS finished') > 0
               AND strpos(_type_declaration, 'LABEL iMpLiEs LABELS Replayed & Extra {note STRING NOT NULL} AS keyless') > 0
               AND strpos(_type_declaration, 'Assignment IMPLIES LABEL ASSIGNED {edge_note STRING NOT NULL}') > 0
               AND strpos(_type_declaration, '[:BY_KEY iMpLiEs]') > 0
            FROM implied_copy._graph);
    FOREACH graph IN ARRAY ARRAY['implied_like', 'implied_copy'] LOOP
        ASSERT EXISTS (SELECT FROM gql.execute(graph,
            'INSERT (n:Replay&Key {note: ''Ana''})-[:KEY_ONLY]->(:KeyOnly) RETURN LABELS(n)')
            AS t(labels text[]) WHERE t.labels = ARRAY['Key', 'Replay']), graph;
        ASSERT EXISTS (SELECT FROM gql.execute(graph,
            'INSERT (:Context)-[:IMPLIED_ONLY]->(n:Replayed&Extra {note: ''Ana''}) RETURN LABELS(n)')
            AS t(labels text[]) WHERE t.labels = ARRAY['Extra', 'Replayed']), graph;
    END LOOP;
    SELECT t.labels INTO STRICT labels FROM gql.execute('implied_like',
        'INSERT (m:`IMPLIES`&Base&Active {note: ''Ana''})-[:BY_KEY]->(:Team&`Group`&Active) RETURN LABELS(m)')
        AS t(labels text[]);
    ASSERT labels = ARRAY['Active', 'Base', 'IMPLIES'];
    ASSERT EXISTS (SELECT FROM gql.execute('implied_copy',
        'INSERT (:Team&Active&`Group`)-[e:BACK_KEY]->(:Active&Base&`IMPLIES` {note: ''Ana''}) RETURN GRAPH_ID(e)')
        AS t(id gql.graphid));

    FOR statement IN SELECT s FROM (VALUES
        ('INSERT (n:Base&`IMPLIES` {note: ''Ana''}) RETURN GRAPH_ID(n)'),
        ('INSERT (n:Base&`IMPLIES`&Active&Extra {note: ''Ana''}) RETURN GRAPH_ID(n)'),
        ('INSERT (n:Base&`IMPLIES`&Active) RETURN GRAPH_ID(n)'),
        ('INSERT (n:Replayed {note: ''Ana''}) RETURN GRAPH_ID(n)'),
        ('INSERT (n:Replayed&Extra&More {note: ''Ana''}) RETURN GRAPH_ID(n)'),
        ('INSERT (n:Replayed&Extra) RETURN GRAPH_ID(n)'),
        ('INSERT (n {note: ''Ana''}) RETURN GRAPH_ID(n)'),
        ('INSERT (:Base&`IMPLIES`&Active {note: ''Ana''})-[e:ASSIGNED]->(:Active&`Group`&Team) RETURN GRAPH_ID(e)')
    ) AS cases(s) LOOP
        BEGIN
            PERFORM * FROM gql.execute('implied_copy', statement) AS t(id gql.graphid);
            RAISE EXCEPTION 'a copied implication accepted an invalid GQL write: %', statement;
        EXCEPTION WHEN check_violation THEN
            GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
            ASSERT authority = 'gql_graph_type';
        END;
    END LOOP;

    FOR invalid_labels IN SELECT * FROM (VALUES (ARRAY['IMPLIES', 'Base']), (ARRAY['Replayed'])) AS cases(s) LOOP
        BEGIN
            INSERT INTO implied_copy._ids (kind) VALUES ('n') RETURNING id INTO node_id;
            INSERT INTO implied_copy.nodes (id, labels, properties)
                VALUES (node_id, invalid_labels, '{"note":"Ana"}');
            RAISE EXCEPTION 'SQL insert accepted an incomplete label set';
        EXCEPTION WHEN check_violation THEN
            GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
            ASSERT authority = 'gql_graph_type';
        END;
    END LOOP;
    INSERT INTO implied_copy._ids (kind) VALUES ('n') RETURNING id INTO node_id;
    INSERT INTO implied_copy.nodes AS n (id, labels, properties)
        VALUES (node_id, ARRAY['IMPLIES', 'Base', 'Active'], '{"note":"Ana"}')
        RETURNING n.labels INTO labels;
    ASSERT labels = ARRAY['Active', 'Base', 'IMPLIES'];
    SELECT n.id INTO STRICT team_id FROM implied_copy.nodes n WHERE n.labels = ARRAY['Active', 'Group', 'Team'];
    INSERT INTO implied_copy._ids (kind) VALUES ('e') RETURNING id INTO edge_id;
    INSERT INTO implied_copy.edges (id, source, target, label, properties)
        VALUES (edge_id, node_id, team_id, 'ASSIGNED', '{"edge_note":"Ana"}');
    BEGIN
        UPDATE implied_copy.edges SET label = 'Assignment' WHERE id = edge_id;
        RAISE EXCEPTION 'a copied edge implication accepted its type name as a label';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
        ASSERT authority = 'gql_graph_type';
    END;

    FOREACH edge_label IN ARRAY ARRAY['ASSIGNED', 'BY_KEY'] LOOP
        BEGIN
            PERFORM * FROM gql.execute('implied_copy',
                format('INSERT (:Base&Active)-[e:%s%s]->(:Active&`Group`&Team) RETURN GRAPH_ID(e)',
                       edge_label, CASE WHEN edge_label = 'ASSIGNED' THEN ' {edge_note: ''Ana''}' ELSE '' END))
                AS t(id gql.graphid);
            RAISE EXCEPTION 'the % source accepted a different declared label set', edge_label;
        EXCEPTION WHEN foreign_key_violation THEN
            GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
            ASSERT authority = 'edge_source_type';
        END;
    END LOOP;
    SELECT id INTO STRICT subset_id FROM gql.execute('implied_copy',
        'INSERT (n:`Group`&Team) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    BEGIN
        INSERT INTO implied_copy._ids (kind) VALUES ('e') RETURNING id INTO edge_id;
        INSERT INTO implied_copy.edges (id, source, target, label, properties)
            VALUES (edge_id, node_id, subset_id, 'ASSIGNED', '{"edge_note":"Ana"}');
        RAISE EXCEPTION 'a named target accepted a different declared label set';
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
        ASSERT authority = 'edge_target_type';
    END;
END $$;
SELECT gql.execute_ddl('DROP GRAPH implied_like') \gset
SELECT gql.execute_ddl('DROP GRAPH implied_copy') \gset
SELECT gql.execute_ddl('DROP GRAPH TYPE ImplicationCopy') \gset

SELECT gql.execute_ddl('CREATE GRAPH quoted_source ANY') \gset
DO $$
DECLARE
    punctuated gql.graphid;
    separate gql.graphid;
    property_name text := $name$owner's "quoted" `\path$name$ || chr(57344);
    query_key text := $name$`owner's "quoted" ``\\path\uE000`$name$;
    wide_name text := repeat('`', 127);
    wide_key text := '`' || repeat('``', 127) || '`';
    unicode_name text := repeat(chr(67008), 127);
BEGIN
    punctuated := gql.create_node('quoted_source',
        jsonb_build_object(property_name, 'native value', 'RETURN', 7, 'TYPE', 9, wide_name, true,
                           unicode_name, 42));
    separate := gql.create_node('quoted_source');
    UPDATE quoted_source.nodes SET labels = ARRAY['A&B'] WHERE id = punctuated;
    UPDATE quoted_source.nodes SET labels = ARRAY['B', 'A'] WHERE id = separate;
    PERFORM gql.create_edge('quoted_source', punctuated, separate, 'A&B', '{"space key":5}');
    PERFORM gql.create_edge('quoted_source', separate, punctuated, '`A&B`');

    PERFORM gql.execute_ddl('CREATE GRAPH quoted_graph LIKE quoted_source');
    PERFORM gql.execute_ddl('CREATE GRAPH TYPE QuotedType LIKE quoted_source');
    PERFORM gql.execute_ddl('CREATE GRAPH quoted_bound TYPED QuotedType');
    PERFORM gql.execute_ddl('CREATE GRAPH quoted_replay LIKE quoted_bound');
    ASSERT NOT EXISTS (SELECT FROM quoted_replay.nodes);
    ASSERT NOT EXISTS (SELECT FROM quoted_replay.edges);
    ASSERT (SELECT _type_declaration FROM quoted_graph._graph) =
           (SELECT _type_declaration FROM quoted_replay._graph);
    ASSERT (SELECT position('(_node1 :A&B)' IN _type_declaration) > 0
                   AND position('(_node2 :`A&B`' IN _type_declaration) > 0
                   AND position('`TYPE` DECIMAL' IN _type_declaration) > 0
                   AND position('`RETURN` DECIMAL' IN _type_declaration) > 0
                   AND position('native value' IN _type_declaration) = 0
            FROM quoted_replay._graph);

    SELECT id INTO STRICT punctuated FROM gql.execute('quoted_replay',
        format($gql$INSERT (n:`A&B` {%s: 'inserted', `RETURN`: 7, "TYPE": 9, %s: true, %s: 42})
                    RETURN GRAPH_ID(n)$gql$, query_key, wide_key, unicode_name)) AS t(id gql.graphid);
    SELECT id INTO STRICT separate FROM gql.execute('quoted_replay',
        'INSERT (n:`B`&A) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    ASSERT (SELECT labels = ARRAY['A&B'] AND properties ->> property_name = 'inserted'
                   AND properties -> wide_name = 'true'::jsonb AND properties -> unicode_name = '42'::jsonb
            FROM quoted_replay.nodes WHERE id = punctuated);
    PERFORM gql.create_edge('quoted_replay', separate, punctuated, '`A&B`');
    ASSERT (SELECT label = 'A&B' FROM gql.execute('quoted_replay',
        'INSERT (:`A&B`)-[e:`A&B` {`space key`: 8}]->(:A&B) RETURN LABEL(e)') AS t(label text));
    ASSERT (SELECT k = 8 FROM gql.query('quoted_replay',
        'MATCH (IS `A&B`)-[e IS `A&B`]->(n) WHERE n IS LABELED (`A` & B)
         RETURN CAST(e.`space key` AS INTEGER)') AS t(k integer));
    ASSERT (SELECT k = 'changed' FROM gql.execute('quoted_replay',
        format($gql$MATCH (n:`A&B`) WHERE n.`RETURN` = 7
                   SET n.%1$s = 'changed' RETURN CAST(n.%1$s AS STRING)$gql$, query_key)) AS t(k text));
    ASSERT (SELECT k IS NULL FROM gql.execute('quoted_replay',
        format('MATCH (n:`A&B`) WHERE n.`RETURN` = 7 REMOVE n.%1$s RETURN n.%1$s', query_key)) AS t(k jsonb));

    UPDATE quoted_replay.nodes SET properties = jsonb_build_object(property_name, 'native')
     WHERE id = punctuated;
    BEGIN
        UPDATE quoted_replay.nodes SET properties = '{"return":7}' WHERE id = punctuated;
        RAISE EXCEPTION 'the inferred native constraint folded the property name';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.execute('quoted_replay',
            'INSERT (n:`a&b`) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'the inferred GQL constraint folded the label';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        PERFORM gql.create_edge('quoted_replay', separate, punctuated, 'A&B');
        RAISE EXCEPTION 'the inferred edge endpoint constraint conflated label sets';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.execute('quoted_replay',
            'INSERT (:`A&B`)-[e:```A&B```]->(:A&B) RETURN LABEL(e)') AS t(label text);
        RAISE EXCEPTION 'the inferred edge key conflated delimited and decoded labels';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
END $$;
SELECT gql.execute_ddl('DROP GRAPH quoted_replay') \gset
SELECT gql.execute_ddl('DROP GRAPH quoted_bound') \gset
SELECT gql.execute_ddl('DROP GRAPH quoted_graph') \gset
SELECT gql.execute_ddl('DROP GRAPH TYPE QuotedType') \gset
SELECT gql.execute_ddl('DROP GRAPH quoted_source') \gset

DO $$
DECLARE
    stem constant text := repeat(chr(67008), 126);
    node_label constant text := stem || chr(67008);
    edge_label constant text := stem || 'l';
    insert_pattern constant text := format(
        'INSERT (:%1$s {%3$s: 42, %4$s: ''ok''})-[e:%2$s]->(:%1$s) RETURN LABEL(e)',
        node_label, edge_label, stem || 'a', stem || 'b');
BEGIN
    PERFORM gql.execute_ddl('CREATE GRAPH wide_source ANY');
    ASSERT (SELECT label = edge_label FROM gql.execute('wide_source', insert_pattern) AS t(label text));
    PERFORM gql.execute_ddl('CREATE GRAPH wide_copy LIKE wide_source');
    ASSERT (SELECT label = edge_label FROM gql.execute('wide_copy', insert_pattern) AS t(label text));
    PERFORM gql.compact('wide_copy');
    ASSERT (SELECT n = 1 FROM gql.query('wide_copy',
        format('MATCH (n:%1$s)-[:%2$s]->(:%1$s) WHERE n.%3$s = 42 AND n.%4$s = ''ok'' RETURN COUNT(*)',
               node_label, edge_label, stem || 'a', stem || 'b')) AS t(n bigint)),
        'wide labels and distinct property keys survive inferred declarations and native storage';
    PERFORM gql.execute_ddl('DROP GRAPH wide_copy');
    PERFORM gql.execute_ddl('DROP GRAPH wide_source');
END;
$$;
SELECT gql.execute_ddl($gql$
    CREATE GRAPH quoted_explicit {
        NODE LABELS `A&B` => LABEL `implied label` AS compound,
        NODE TYPE Plain LABELS B & A,
        DIRECTED EDGE LABEL `RETURN` {`space key` STRING} CONNECTING (compound TO Plain),
        (LABELS `A&B` IMPLIES LABEL `implied label`)-[:`via endpoint`]->(IS B&A)
    }
$gql$) \gset
DO $$ DECLARE
    spec record;
BEGIN
    ASSERT (SELECT k = 'ok' FROM gql.execute('quoted_explicit',
        $gql$INSERT (:`A&B`&`implied label`)-[e:`RETURN` {`space key`: 'ok'}]->(:A&B)
             RETURN CAST(e.`space key` AS STRING)$gql$) AS t(k text));
    FOR spec IN SELECT * FROM (VALUES
        ('CREATE GRAPH rejected {(:``)}', '42601'),
        ('CREATE GRAPH rejected {(:`unterminated)}', '42601'),
        ('CREATE GRAPH rejected {(:`' || repeat('``', 128) || '`)}', '42622'),
        ('CREATE GRAPH rejected {(:`' || repeat(chr(67008), 127) || 'x`)}', '42622'),
        ('CREATE GRAPH rejected {(:A&`A`)}', '42710'),
        ('CREATE GRAPH rejected {(:A {key STRING, `key` STRING})}', '42710'),
        ('CREATE GRAPH "" ANY', '42601'),
        ('CREATE GRAPH "' || repeat('x', 128) || '" ANY', '42622'),
        ('CREATE GRAPH TYPE ' || repeat(chr(26085), 22) || ' {}', '42622')
    ) AS cases(statement, code) LOOP
        BEGIN
            PERFORM gql.execute_ddl(spec.statement);
            RAISE EXCEPTION 'invalid delimited identifier accepted: %', spec.statement;
        EXCEPTION WHEN OTHERS THEN
            ASSERT SQLSTATE = spec.code, SQLERRM;
        END;
    END LOOP;
    BEGIN
        PERFORM * FROM gql.execute('quoted_explicit',
            'INSERT (n:A&`A`) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'INSERT did not detect a duplicate decoded label';
    EXCEPTION WHEN duplicate_object THEN NULL;
    END;
    ASSERT (SELECT id = '2' FROM gql.query('quoted_explicit',
        'MATCH (`n`:A) RETURN GRAPH_ID(n)') AS t(id gql.graphid)),
        'regular and delimited references to the same decoded binding are equivalent';
END $$;
SELECT gql.execute_ddl('DROP GRAPH quoted_explicit') \gset

DO $$
DECLARE
    authority text;
BEGIN
    PERFORM gql.execute_ddl('CREATE GRAPH family_source ANY');
    PERFORM FROM gql.execute('family_source',
        'INSERT (:A)-[e:LINK {p: 1}]->(:B), (:C)-[:LINK {q: ''value''}]->() RETURN GRAPH_ID(e)')
        AS q(id gql.graphid);
    PERFORM gql.execute_ddl('CREATE GRAPH TYPE FamilyType LIKE family_source');
    PERFORM gql.execute_ddl('CREATE GRAPH family_copy LIKE family_source');
    PERFORM gql.execute_ddl('DROP GRAPH family_source');
    PERFORM gql.execute_ddl('CREATE GRAPH family_bound TYPED FamilyType');
    ASSERT (SELECT a._type_declaration = b._type_declaration
            FROM family_copy._graph AS a CROSS JOIN family_bound._graph AS b);
    ASSERT NOT EXISTS (SELECT FROM family_copy.nodes);
    PERFORM FROM gql.execute('family_copy',
        'INSERT (:A)-[e:LINK {p: 1, q: ''also valid''}]->(:B), (:C)-[:LINK {p: 2}]->() RETURN GRAPH_ID(e)')
        AS q(id gql.graphid);
    BEGIN
        PERFORM FROM gql.execute('family_copy', 'INSERT (:A)-[e:LINK]->() RETURN GRAPH_ID(e)') AS q(id gql.graphid);
        RAISE EXCEPTION 'LIKE inferred a cartesian product rather than the observed endpoint pairs';
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
        ASSERT authority = 'edge_endpoint_pair';
    END;
    PERFORM gql.execute_ddl('DROP GRAPH family_copy');
    PERFORM gql.execute_ddl('DROP GRAPH family_bound');
    PERFORM gql.execute_ddl('DROP GRAPH TYPE FamilyType');
END $$;
DROP EXTENSION pg_gql;
SELECT 'GQL graph LIKE checks passed';
