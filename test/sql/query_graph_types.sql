-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;
BEGIN;
SELECT gql.execute_ddl('CREATE GRAPH TYPE GRAPH { (:Node) }') \gset
CREATE SCHEMA "PROPERTY";
SELECT gql.execute_ddl('CREATE GRAPH TYPE PROPERTY.Named COPY OF GRAPH') \gset
SELECT gql.execute_ddl('CREATE GRAPH named_graph TYPED GRAPH') \gset
SELECT gql.execute_ddl('CREATE GRAPH qualified_graph :: PROPERTY.Named') \gset
SELECT gql.execute_ddl('CREATE GRAPH TYPE Empty {}') \gset
SELECT gql.execute_ddl('CREATE GRAPH empty_named TYPED Empty') \gset
SELECT gql.execute_ddl('CREATE GRAPH TYPE /`Root Type` COPY OF ./GRAPH') \gset
SELECT gql.execute_ddl('CREATE GRAPH /root_typed TYPED CURRENT_SCHEMA/`Root Type`') \gset
SELECT gql.execute_ddl('CREATE GRAPH ./root_like LIKE /root_typed') \gset
DO $$ BEGIN
    ASSERT (SELECT id = '1' FROM gql.execute('named_graph', 'INSERT (n:Node) RETURN GRAPH_ID(n)')
        AS t(id gql.graphid));
    ASSERT (SELECT id = '1' FROM gql.execute('qualified_graph', 'INSERT (n:Node) RETURN GRAPH_ID(n)')
        AS t(id gql.graphid));
    ASSERT (SELECT id = '1' FROM gql.execute('root_like', 'INSERT (n:Node) RETURN GRAPH_ID(n)')
        AS t(id gql.graphid));
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH /unavailable/`Root Type`');
        RAISE EXCEPTION 'a catalog directory was misinterpreted as a graph name and type';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM gql.create_node('named_graph');
        RAISE EXCEPTION 'a named GRAPH type was not enforced';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        PERFORM gql.create_node('empty_named');
        RAISE EXCEPTION 'a named zero-type graph admitted an unlabeled node';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
END $$;
SELECT gql.execute_ddl('DROP GRAPH /root_typed') \gset
SELECT gql.execute_ddl('DROP GRAPH TYPE HOME_SCHEMA/`Root Type`') \gset
ROLLBACK;

BEGIN;
CREATE SCHEMA other_type_schema;
CREATE DOMAIN public.ordinary_type AS text;
DO $$
DECLARE
    statement text;
    detail text;
BEGIN
    PERFORM gql.request('CREATE GRAPH TYPE HOME_SCHEMA/shared_name { (:Tag) }');
    FOREACH statement IN ARRAY ARRAY[
        'CREATE GRAPH /shared_name ANY',
        'CREATE GRAPH IF NOT EXISTS shared_name ANY',
        'CREATE OR REPLACE GRAPH ./shared_name ANY'
    ] LOOP
        BEGIN
            PERFORM gql.request(statement);
            RAISE EXCEPTION 'a graph creation used an occupied catalog name: %', statement;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM = 'GQL catalog name "shared_name" already identifies a graph type', SQLERRM;
            ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
        END;
    END LOOP;
    BEGIN
        PERFORM gql.create_graph('shared_name');
        RAISE EXCEPTION 'the SQL helper created a second root object with the same name';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = '', detail;
    END;
    PERFORM gql.request('DROP GRAPH TYPE /shared_name CREATE GRAPH CURRENT_SCHEMA/shared_name ANY');
    ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'shared_name');
    ASSERT to_regtype('public.shared_name') IS NULL;

    PERFORM gql.execute_ddl('CREATE GRAPH TYPE other_type_schema.shared_name { (:Tag) }');
    PERFORM gql.request('CREATE GRAPH ordinary_type ANY');
    FOREACH statement IN ARRAY ARRAY[
        'CREATE GRAPH TYPE public.shared_name { (:Tag) }',
        'CREATE GRAPH TYPE IF NOT EXISTS shared_name { (:Tag) }',
        'CREATE OR REPLACE GRAPH TYPE /shared_name { (:Tag) }'
    ] LOOP
        BEGIN
            PERFORM gql.request(statement);
            RAISE EXCEPTION 'a graph type creation used an occupied catalog name: %', statement;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM = 'GQL catalog name "shared_name" already identifies a graph', SQLERRM;
            ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
        END;
    END LOOP;
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH TYPE shared_name { (:Tag) }');
        RAISE EXCEPTION 'direct DDL created a second root object with the same name';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = '', detail;
    END;
    PERFORM gql.request('DROP GRAPH ./shared_name CREATE GRAPH TYPE /shared_name { (:Other) }');
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'shared_name');
    ASSERT to_regtype('public.shared_name') IS NOT NULL;
    ASSERT to_regtype('other_type_schema.shared_name') IS NOT NULL;
END $$;
ROLLBACK;

-- Each failing event trigger needs its own transaction (§4.6.2 D5).
CREATE FUNCTION cross_kind_create() RETURNS event_trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_TAG = 'CREATE SCHEMA' THEN
        PERFORM gql.execute_ddl('CREATE GRAPH TYPE graph_trigger_name { (:Tag) }');
    ELSE
        PERFORM gql.create_graph('type_trigger_name');
    END IF;
END $$;
BEGIN;
CREATE EVENT TRIGGER graph_cross_kind ON ddl_command_start
    WHEN TAG IN ('CREATE SCHEMA') EXECUTE FUNCTION cross_kind_create();
DO $$ BEGIN
    BEGIN
        PERFORM gql.request('CREATE GRAPH graph_trigger_name ANY');
        RAISE EXCEPTION 'a SQL trigger created a type during graph creation';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'GQL catalog name "graph_trigger_name" already identifies a graph type', SQLERRM;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'graph_trigger_name');
    ASSERT to_regtype('public.graph_trigger_name') IS NULL;
END $$;
DROP EVENT TRIGGER graph_cross_kind;
ROLLBACK;
BEGIN;
CREATE EVENT TRIGGER type_cross_kind ON ddl_command_start
    WHEN TAG IN ('CREATE DOMAIN') EXECUTE FUNCTION cross_kind_create();
DO $$ BEGIN
    BEGIN
        PERFORM gql.request('CREATE GRAPH TYPE type_trigger_name { (:Tag) }');
        RAISE EXCEPTION 'a SQL trigger created a graph during type creation';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'GQL catalog name "type_trigger_name" already identifies a graph', SQLERRM;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'type_trigger_name');
    ASSERT to_regtype('public.type_trigger_name') IS NULL;
END $$;
ROLLBACK;
DROP FUNCTION cross_kind_create();

CREATE ROLE gql_type_owner;
CREATE ROLE gql_type_consumer;
SELECT format('GRANT CREATE ON DATABASE %I TO gql_type_owner, gql_type_consumer', current_database()) \gexec
GRANT USAGE ON SCHEMA gql TO gql_type_owner, gql_type_consumer;
SET ROLE gql_type_owner;
CREATE SCHEMA "TypeCatalog";

BEGIN;
SELECT gql.execute_ddl('CREATE GRAPH TYPE TypeCatalog.RolledBack { (:A) }') \gset
SELECT gql.execute_ddl('CREATE GRAPH rolledback TypeCatalog.RolledBack') \gset
ROLLBACK;
DO $$ BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'rolledback');
    ASSERT to_regtype('"TypeCatalog"."RolledBack"') IS NULL;
END $$;

SELECT gql.execute_ddl($gql$
    CREATE PROPERTY GRAPH TYPE IF NOT EXISTS TypeCatalog.`Directory` AS {
        DIRECTED EDGE TYPE Membership IS MEMBER_OF {since INTEGER} CONNECTING (`Directory Role` TO team),
        NODE TYPE `Directory` :Person {name STRING NOT NULL} AS "Directory Role",
        VERTEX TeamType LABEL Team AS team, (:Other)
    };
$gql$) \gset
SELECT gql.execute_ddl('CREATE PROPERTY GRAPH TYPE IF NOT EXISTS TypeCatalog.`Directory` { (:Other) }') \gset
SELECT gql.execute_ddl('DROP PROPERTY GRAPH TYPE IF EXISTS TypeCatalog.Missing') \gset
SELECT gql.execute_ddl('DROP GRAPH TYPE IF EXISTS no_such_type_catalog.Missing') \gset
REVOKE USAGE ON DOMAIN "TypeCatalog"."Directory" FROM PUBLIC;
CREATE DOMAIN "TypeCatalog".ordinary AS text;
CREATE DOMAIN "TypeCatalog".expression AS gql._graph_type_definition
    DEFAULT current_setting('pggql.invalid_template_default');
CREATE DOMAIN "TypeCatalog".redirect AS gql._graph_type_definition
    DEFAULT 'CREATE GRAPH TYPE TypeCatalog.redirect COPY OF TypeCatalog.`Directory`';

DO $$ BEGIN
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH TYPE TypeCatalog.`Directory` { (:Other) }');
        RAISE EXCEPTION 'a duplicate definition replaced a GQL graph type';
    EXCEPTION WHEN duplicate_object THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH TYPE IF NOT EXISTS TypeCatalog.ordinary { (:A) }');
        RAISE EXCEPTION 'an ordinary domain satisfied CREATE GRAPH TYPE IF NOT EXISTS';
    EXCEPTION WHEN wrong_object_type THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('DROP GRAPH TYPE IF EXISTS TypeCatalog.ordinary');
        RAISE EXCEPTION 'GQL DDL dropped an ordinary domain';
    EXCEPTION WHEN wrong_object_type THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH TYPE TypeCatalog.ordinary { (:A) }');
        RAISE EXCEPTION 'GQL DDL replaced an ordinary domain';
    EXCEPTION WHEN wrong_object_type THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH TYPE pg_temp.Temporary { (:A) }');
        RAISE EXCEPTION 'a graph type was created in a temporary schema';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH rejected TYPED TypeCatalog.expression');
        RAISE EXCEPTION 'GQL DDL accepted a nonliteral definition';
    EXCEPTION WHEN invalid_object_definition THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH TYPE TypeCatalog.bad_copy COPY OF TypeCatalog.redirect');
        RAISE EXCEPTION 'a stored definition can refer to another type';
    EXCEPTION WHEN invalid_object_definition THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH rejected TYPED TypeCatalog.`directory`');
        RAISE EXCEPTION 'type names were not case-sensitive';
    EXCEPTION WHEN undefined_object THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'rejected');
END $$;

SET ROLE gql_type_consumer;
CREATE SCHEMA type_copies;
DO $$ BEGIN
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH rejected TYPED TypeCatalog.`Directory`');
        RAISE EXCEPTION 'binding bypassed schema USAGE';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH TYPE type_copies.`Directory` COPY OF TypeCatalog.`Directory`');
        RAISE EXCEPTION 'type copying bypassed source schema USAGE';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END $$;
SET ROLE gql_type_owner;
GRANT USAGE ON SCHEMA "TypeCatalog" TO gql_type_consumer;
SET ROLE gql_type_consumer;
DO $$ BEGIN
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH rejected TYPED TypeCatalog.`Directory`');
        RAISE EXCEPTION 'binding bypassed graph type USAGE';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH TYPE type_copies.`Directory` COPY OF TypeCatalog.`Directory`');
        RAISE EXCEPTION 'type copying bypassed source type USAGE';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH TYPE IF NOT EXISTS TypeCatalog.`Directory` { (:Other) }');
        RAISE EXCEPTION 'conditional type DDL bypassed schema CREATE';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('DROP GRAPH TYPE IF EXISTS TypeCatalog.`Directory`');
        RAISE EXCEPTION 'dropping a graph type bypassed ownership';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'rejected');
END $$;
SET ROLE gql_type_owner;
GRANT USAGE ON DOMAIN "TypeCatalog"."Directory" TO gql_type_consumer;
SELECT gql.execute_ddl('CREATE GRAPH IF NOT EXISTS first :: TypeCatalog.`Directory`') \gset
BEGIN;
GRANT CREATE ON SCHEMA "TypeCatalog" TO gql_type_consumer;
SET LOCAL ROLE gql_type_consumer;
DO $$ BEGIN
    BEGIN
        PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH TYPE TypeCatalog.`Directory` { (:Other) }');
        RAISE EXCEPTION 'graph type replacement bypassed domain ownership';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END $$;
ROLLBACK;
SET ROLE gql_type_consumer;
SELECT gql.execute_ddl('CREATE GRAPH `second` TypeCatalog.`Directory`') \gset
SELECT gql.execute_ddl('CREATE GRAPH TYPE type_copies.`Directory` AS COPY OF TypeCatalog.`Directory`') \gset
SELECT gql.execute_ddl('CREATE GRAPH TYPE IF NOT EXISTS type_copies.`Directory` AS COPY OF TypeCatalog.Missing') \gset

BEGIN;
SELECT gql.execute_ddl('CREATE GRAPH TYPE type_copies.RolledBack COPY OF TypeCatalog.`Directory`') \gset
ROLLBACK;

DO $$ BEGIN
    ASSERT to_regtype('type_copies."RolledBack"') IS NULL;
    ASSERT (SELECT typowner = 'gql_type_consumer'::regrole FROM pg_type
            WHERE oid = 'type_copies."Directory"'::regtype);
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH TYPE TypeCatalog.bad_copy COPY OF TypeCatalog.`Directory`');
        RAISE EXCEPTION 'type copying bypassed destination schema CREATE';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    ASSERT (SELECT owner = 'gql_type_consumer'::regrole FROM gql.graphs WHERE graph_name = 'second');
    ASSERT (SELECT id = '3' FROM gql.execute('second',
        'INSERT (:Person {name: ''Ana''})-[e:MEMBER_OF {since: 2020}]->(:Team)
         RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    BEGIN
        PERFORM * FROM gql.execute('second',
            'INSERT (n:Person) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'instantiating a named type lost its required property';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        PERFORM gql.create_edge('second', '2', '1', 'MEMBER_OF');
        RAISE EXCEPTION 'instantiating a named type lost its endpoint constraints';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
END $$;

SET ROLE gql_type_owner;
DO $$ BEGIN
    ASSERT NOT EXISTS (SELECT FROM first.nodes);
    BEGIN
        PERFORM gql.execute_ddl('DROP GRAPH TYPE IF EXISTS TypeCatalog.`Directory`');
        RAISE EXCEPTION 'dropping a graph type removed a live binding';
    EXCEPTION WHEN dependent_objects_still_exist THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH TYPE TypeCatalog.`Directory` { (:Other) }');
        RAISE EXCEPTION 'graph type replacement removed a live graph binding';
    EXCEPTION WHEN dependent_objects_still_exist THEN NULL;
    END;
    PERFORM gql.execute_ddl('DROP GRAPH first');
    BEGIN
        PERFORM gql.execute_ddl('DROP GRAPH TYPE TypeCatalog.`Directory`');
        RAISE EXCEPTION 'dropping one graph removed another graph''s binding';
    EXCEPTION WHEN dependent_objects_still_exist THEN NULL;
    END;
END $$;

SET ROLE gql_type_consumer;
SELECT gql.execute_ddl('DROP GRAPH `second`') \gset
SET ROLE gql_type_owner;
SELECT gql.execute_ddl('CREATE OR REPLACE GRAPH TYPE TypeCatalog.NewType AS COPY OF TypeCatalog.`Directory`') \gset
SELECT gql.execute_ddl('CREATE OR REPLACE GRAPH TYPE TypeCatalog.NewType COPY OF TypeCatalog.NewType') \gset
BEGIN;
SELECT gql.execute_ddl('CREATE OR REPLACE GRAPH TYPE TypeCatalog.NewType { (:Other) }') \gset
SELECT gql.execute_ddl('CREATE GRAPH replace_type_probe TYPED TypeCatalog.NewType') \gset
DO $$ BEGIN
    ASSERT EXISTS (SELECT FROM gql.execute('replace_type_probe', 'INSERT (n:Other) RETURN GRAPH_ID(n)')
        AS t(id gql.graphid));
END $$;
ROLLBACK;
SELECT gql.execute_ddl('CREATE GRAPH replace_type_probe TYPED TypeCatalog.NewType') \gset
DO $$ BEGIN
    ASSERT EXISTS (SELECT FROM gql.execute('replace_type_probe',
        'INSERT (n:Person {name: ''Ana''}) RETURN GRAPH_ID(n)') AS t(id gql.graphid));
END $$;
SELECT gql.execute_ddl('CREATE OR REPLACE GRAPH replace_type_probe LIKE replace_type_probe') \gset
SELECT gql.execute_ddl('DROP GRAPH TYPE TypeCatalog.NewType') \gset
SELECT gql.execute_ddl('DROP GRAPH replace_type_probe') \gset
BEGIN;
SELECT gql.execute_ddl('DROP GRAPH TYPE TypeCatalog.`Directory`') \gset
ROLLBACK;
SELECT gql.execute_ddl('CREATE GRAPH third TYPED TypeCatalog.`Directory`') \gset
SELECT gql.execute_ddl('DROP GRAPH third') \gset
SELECT gql.execute_ddl('DROP PROPERTY GRAPH TYPE IF EXISTS TypeCatalog.`Directory`') \gset
SELECT gql.execute_ddl('DROP GRAPH TYPE IF EXISTS TypeCatalog.`Directory`') \gset
DROP DOMAIN "TypeCatalog".ordinary, "TypeCatalog".expression, "TypeCatalog".redirect;
DROP SCHEMA "TypeCatalog";

SET ROLE gql_type_consumer;
SELECT gql.execute_ddl('CREATE GRAPH TYPE type_copies.Final COPY OF type_copies.`Directory`') \gset
SELECT gql.execute_ddl('DROP GRAPH TYPE type_copies.`Directory`') \gset
SELECT gql.execute_ddl('CREATE GRAPH independent TYPED type_copies.Final') \gset
DO $$ BEGIN
    ASSERT (SELECT position('DIRECTED EDGE TYPE Membership' IN _type_declaration) > 0 FROM independent._graph);
    ASSERT (SELECT position('VERTEX TeamType LABEL Team AS team' IN _type_declaration) > 0 FROM independent._graph);
    ASSERT EXISTS (SELECT FROM gql.execute('independent',
        'INSERT (:Person {name: ''Ana''})-[e:MEMBER_OF {since: 2020}]->(:Team)
         RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    BEGIN
        PERFORM * FROM gql.execute('independent',
            'INSERT (n:Person) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'the copied type lost its required property';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        PERFORM gql.create_edge('independent', '2', '1', 'MEMBER_OF');
        RAISE EXCEPTION 'the copied type lost its endpoint constraints';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
END $$;
SELECT gql.execute_ddl('DROP GRAPH independent') \gset
SELECT gql.execute_ddl('DROP GRAPH TYPE type_copies.Final') \gset
DROP SCHEMA type_copies;

RESET ROLE;
BEGIN;
SELECT gql.execute_ddl($gql$
    CREATE GRAPH TYPE UnlabeledType {
        DIRECTED EDGE :`EXACT` CONNECTING (blank TO blank),
        (=>)-[:INLINE_EXACT]->(=>),
        NODE TYPE Bare iMpLiEs {note STRING NOT NULL} AS blank,
        (:Labeled),
        ()-[:FLEX]->()
    }
$gql$) \gset
SELECT gql.execute_ddl('CREATE GRAPH TYPE UnlabeledCopy COPY OF UnlabeledType') \gset
SELECT gql.execute_ddl('DROP GRAPH TYPE UnlabeledType') \gset
SELECT gql.execute_ddl('CREATE GRAPH unlabeled_source TYPED UnlabeledCopy') \gset
SELECT gql.execute_ddl('CREATE GRAPH unlabeled_like LIKE unlabeled_source') \gset
SELECT gql.execute_ddl('DROP GRAPH unlabeled_source') \gset
SELECT gql.execute_ddl('DROP GRAPH TYPE UnlabeledCopy') \gset
DO $$
DECLARE
    gql_node gql.graphid;
    sql_node gql.graphid;
    labeled_node gql.graphid;
    edge gql.graphid;
    authority text;
    node_labels text[];
BEGIN
    ASSERT (SELECT strpos(_type_declaration, 'Bare iMpLiEs {note STRING NOT NULL} AS blank') > 0
               AND strpos(_type_declaration, '(=>)-[:INLINE_EXACT]->(=>)') > 0
            FROM unlabeled_like._graph);
    SELECT id, labels INTO STRICT gql_node, node_labels FROM gql.execute('unlabeled_like',
        'INSERT (n {note: ''GQL''}) RETURN GRAPH_ID(n), LABELS(n)') AS t(id gql.graphid, labels text[]);
    ASSERT node_labels = ARRAY[]::text[];
    WITH reserved AS (INSERT INTO unlabeled_like._ids (kind) VALUES ('n') RETURNING id)
    INSERT INTO unlabeled_like.nodes (id, properties)
    SELECT id, '{"note":"SQL"}' FROM reserved RETURNING id, labels INTO sql_node, node_labels;
    ASSERT node_labels = ARRAY[]::text[];
    INSERT INTO unlabeled_like._ids (kind) VALUES ('e') RETURNING id INTO edge;
    INSERT INTO unlabeled_like.edges (id, source, target, label)
    VALUES (edge, gql_node, sql_node, 'EXACT');
    INSERT INTO unlabeled_like._ids (kind) VALUES ('e') RETURNING id INTO edge;
    INSERT INTO unlabeled_like.edges (id, source, target, label)
    VALUES (edge, gql_node, sql_node, 'INLINE_EXACT');
    SELECT id INTO STRICT labeled_node FROM gql.execute('unlabeled_like',
        'INSERT (n:Labeled)-[:FLEX]->(:Labeled) RETURN GRAPH_ID(n)') AS t(id gql.graphid);

    BEGIN
        PERFORM * FROM gql.execute('unlabeled_like',
            'INSERT (n {note: 7}) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'a property-only node type accepted an incorrect property type';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
        ASSERT authority = 'gql_graph_type';
    END;
    BEGIN
        UPDATE unlabeled_like.nodes SET properties = '{}' WHERE id = sql_node;
        RAISE EXCEPTION 'an unlabeled node accepted a missing required property';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
        ASSERT authority = 'gql_graph_type';
    END;
    BEGIN
        PERFORM * FROM gql.execute('unlabeled_like',
            'INSERT (:Labeled)-[e:`EXACT`]->({note: ''GQL''}) RETURN GRAPH_ID(e)') AS t(id gql.graphid);
        RAISE EXCEPTION 'an unlabeled endpoint treated a labeled GQL source as a wildcard';
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
        ASSERT authority = 'edge_source_type';
    END;
    BEGIN
        INSERT INTO unlabeled_like._ids (kind) VALUES ('e') RETURNING id INTO edge;
        INSERT INTO unlabeled_like.edges (id, source, target, label)
        VALUES (edge, gql_node, labeled_node, 'INLINE_EXACT');
        RAISE EXCEPTION 'an unlabeled endpoint treated a labeled SQL target as a wildcard';
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
        ASSERT authority = 'edge_target_type';
    END;
    BEGIN
        UPDATE unlabeled_like.nodes SET labels = ARRAY['Labeled'], properties = '{}' WHERE id = sql_node;
        RAISE EXCEPTION 'a SQL node relabel invalidated an unlabeled endpoint';
    EXCEPTION WHEN restrict_violation THEN
        GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
        ASSERT authority = 'edge_target_type';
    END;
END $$;
ROLLBACK;
SELECT gql.execute_ddl('CREATE GRAPH TYPE Bare { (:A) }') \gset
SELECT gql.execute_ddl('CREATE GRAPH bare_graph TYPED Bare') \gset
SELECT gql.execute_ddl('DROP GRAPH bare_graph') \gset
SELECT gql.execute_ddl('DROP GRAPH TYPE Bare') \gset
REVOKE USAGE ON SCHEMA gql FROM gql_type_owner, gql_type_consumer;
SELECT format('REVOKE CREATE ON DATABASE %I FROM gql_type_owner, gql_type_consumer', current_database()) \gexec
DROP ROLE gql_type_owner, gql_type_consumer;
DROP EXTENSION pg_gql;
SELECT 'GQL named graph type checks passed';
