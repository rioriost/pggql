-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;
CREATE ROLE gql_constraints_owner;
CREATE ROLE gql_constraints_writer;
SELECT format('GRANT CREATE ON DATABASE %I TO gql_constraints_owner', current_database()) \gexec
GRANT USAGE ON SCHEMA gql TO gql_constraints_owner, gql_constraints_writer;
SET ROLE gql_constraints_owner;
SELECT gql.create_graph('property_rules') \gset

DO $$
DECLARE
    ddl constant text := $ddl$
        ALTER TABLE property_rules.nodes ADD CONSTRAINT person_age
        CHECK (CASE WHEN labels @> ARRAY['Person']
                    THEN gql.property_satisfies(properties->'age', 'pg_catalog.int4', true)
                    ELSE true END)
    $ddl$;
BEGIN
    PERFORM * FROM gql.execute('property_rules', 'INSERT (n:Person&Member {age: 1.0}) RETURN GRAPH_ID(n)')
        AS t(id gql.graphid);
    PERFORM * FROM gql.execute('property_rules', 'INSERT (n:Person) RETURN GRAPH_ID(n)')
        AS t(id gql.graphid);
    PERFORM * FROM gql.execute('property_rules', 'INSERT (n:Other {age: ''legacy''}) RETURN GRAPH_ID(n)')
        AS t(id gql.graphid);
    PERFORM gql.create_edge('property_rules', '1', '3', 'LINK', '{"weight":1.000000000000000001}');
    PERFORM gql.create_edge('property_rules', '1', '3', 'OTHER', '{"weight":"legacy"}');
    ALTER TABLE property_rules.nodes ENABLE ROW LEVEL SECURITY;
    ALTER TABLE property_rules.nodes FORCE ROW LEVEL SECURITY;
    CREATE POLICY hide_legacy ON property_rules.nodes USING (id <> '2');
    ASSERT NOT EXISTS (SELECT FROM property_rules.nodes WHERE id = '2');
    BEGIN
        EXECUTE ddl;
        RAISE EXCEPTION 'ADD CHECK overlooked an RLS-hidden row with a missing property';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    ALTER TABLE property_rules.nodes NO FORCE ROW LEVEL SECURITY;
    ALTER TABLE property_rules.nodes DISABLE ROW LEVEL SECURITY;
    DROP POLICY hide_legacy ON property_rules.nodes;
    EXECUTE ddl || ' NOT VALID';
    ASSERT NOT (SELECT convalidated FROM pg_constraint
                WHERE conrelid = 'property_rules.nodes'::regclass AND conname = 'person_age');
    ASSERT (SELECT NOT properties ? 'age' FROM property_rules.nodes WHERE id = '2');
    BEGIN
        UPDATE property_rules.nodes SET properties = '{"note":"not repaired"}' WHERE id = '2';
        RAISE EXCEPTION 'an update escaped a NOT VALID check';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    ASSERT gql.set_properties('property_rules', '2', '{"age":-2147483648}');
END;
$$;
ALTER TABLE property_rules.nodes VALIDATE CONSTRAINT person_age;
ALTER TABLE property_rules.nodes ADD CONSTRAINT member_note
    CHECK (CASE WHEN labels @> ARRAY['Member']
                THEN gql.property_satisfies(properties->'note', 'pg_catalog.text')
                ELSE true END);
ALTER TABLE property_rules.edges ADD CONSTRAINT link_weight
    CHECK (CASE WHEN label COLLATE pg_catalog."C" = 'LINK'
                THEN gql.property_satisfies(properties->'weight', 'pg_catalog.numeric', true)
                ELSE true END);

DO $$
DECLARE
    g text := 'property_rules';
    statement text;
    name text;
    expected text;
    reservations bigint := (SELECT count(*) FROM property_rules._ids);
BEGIN
    ASSERT (SELECT convalidated FROM pg_constraint
            WHERE conrelid = 'property_rules.nodes'::regclass AND conname = 'person_age');
    ASSERT (SELECT gql.property_satisfies('true', 'pg_catalog.bool')
            AND NOT gql.property_satisfies('"true"', 'pg_catalog.bool')
            AND gql.property_satisfies('9223372036854775807.0', 'pg_catalog.int8')
            AND NOT gql.property_satisfies('9223372036854775808', 'pg_catalog.int8')
            AND NOT gql.property_satisfies('null', 'pg_catalog.text', true)
            AND NOT gql.property_satisfies(NULL, 'pg_catalog.text', true)
            AND gql.property_satisfies('"null"', 'pg_catalog.text', true)
            AND gql.property_satisfies('"2026-01-01"', 'pg_catalog.date', true)
            AND NOT gql.property_satisfies('[]', 'pg_catalog.numeric'));
    BEGIN
        PERFORM gql.property_satisfies(NULL, 'pg_catalog.uuid');
        RAISE EXCEPTION 'accepted an unsupported constraint type';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM gql.property_satisfies('null', 'pg_catalog.int4', NULL);
        RAISE EXCEPTION 'accepted an indeterminate required flag';
    EXCEPTION WHEN null_value_not_allowed THEN NULL;
    END;
    FOR statement, expected IN SELECT * FROM (VALUES
        ('INSERT (n:Person {age: 1.5}) RETURN GRAPH_ID(n)', 'person_age'),
        ('INSERT (n:Person {age: 2147483648}) RETURN GRAPH_ID(n)', 'person_age'),
        ('MATCH (n:Person) REMOVE n.age RETURN GRAPH_ID(n)', 'person_age'),
        ('MATCH (n:Member) SET n.note = TRUE RETURN GRAPH_ID(n)', 'member_note'),
        ('MATCH (a),(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3
          INSERT (a)-[e:LINK {weight: ''wrong''}]->(b) RETURN GRAPH_ID(e)', 'link_weight')
    ) AS cases(s,c) LOOP
        BEGIN
            PERFORM * FROM gql.execute(g, statement) AS t(id gql.graphid);
            RAISE EXCEPTION 'accepted an invalid GQL write: %', statement;
        EXCEPTION WHEN check_violation THEN
            GET STACKED DIAGNOSTICS name = CONSTRAINT_NAME;
            ASSERT name = expected;
        END;
    END LOOP;
    ASSERT (SELECT count(*) FROM property_rules._ids) = reservations;
    BEGIN
        UPDATE property_rules.nodes SET labels = ARRAY['Other','Person'] WHERE id = '3';
        RAISE EXCEPTION 'relabelling escaped the property rule';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        PERFORM gql.set_properties(g, '1', '{"age":null}');
        RAISE EXCEPTION 'a JSON null satisfied a required property';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    UPDATE property_rules.nodes SET properties = properties || '{"note":null}' WHERE id = '1';
    ASSERT (SELECT age = 1 FROM gql.query(g,
            'MATCH (n:Member) RETURN CAST(n.age AS INTEGER)') AS t(age int));
    ASSERT (SELECT weight = 1.000000000000000001 FROM gql.query(g,
            'MATCH ()-[e:LINK]->() RETURN CAST(e.weight AS DECIMAL)') AS t(weight numeric));
END;
$$;

ALTER TABLE property_rules.nodes ENABLE ROW LEVEL SECURITY;
CREATE POLICY visible_person ON property_rules.nodes USING (id = '1');
GRANT USAGE ON SCHEMA property_rules TO gql_constraints_writer;
GRANT SELECT ON property_rules._graph, property_rules.nodes, property_rules.edges
    TO gql_constraints_writer;
GRANT UPDATE (properties) ON property_rules.nodes TO gql_constraints_writer;
SET ROLE gql_constraints_writer;
DO $$
DECLARE g text := 'property_rules';
BEGIN
    BEGIN
        ALTER TABLE property_rules.nodes DROP CONSTRAINT person_age;
        RAISE EXCEPTION 'non-owner dropped a property constraint';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.execute(g, 'MATCH (n:Person) SET n.age = ''31'' RETURN GRAPH_ID(n)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'tenant update escaped the property constraint';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    ASSERT (SELECT id = '1' FROM gql.execute(g, 'MATCH (n:Person) SET n.age = 31 RETURN GRAPH_ID(n)')
            AS t(id gql.graphid));
END;
$$;
SET ROLE gql_constraints_owner;
DO $$ BEGIN
    ASSERT (SELECT properties->'age' = '-2147483648'::jsonb FROM property_rules.nodes WHERE id = '2');
END $$;
BEGIN;
ALTER TABLE property_rules.nodes DROP CONSTRAINT person_age;
UPDATE property_rules.nodes SET properties = '{}' WHERE id = '1';
ROLLBACK;
DO $$ BEGIN
    ASSERT (SELECT properties->'age' = '31'::jsonb FROM property_rules.nodes WHERE id = '1');
    ASSERT EXISTS (SELECT FROM pg_constraint
                   WHERE conrelid = 'property_rules.nodes'::regclass AND conname = 'person_age');
END $$;
SELECT gql.drop_graph('property_rules') \gset
RESET ROLE;
REVOKE USAGE ON SCHEMA gql FROM gql_constraints_owner, gql_constraints_writer;
SELECT format('REVOKE CREATE ON DATABASE %I FROM gql_constraints_owner', current_database()) \gexec
DROP ROLE gql_constraints_owner, gql_constraints_writer;
DROP EXTENSION pg_gql;
SELECT 'GQL property constraint checks passed';
