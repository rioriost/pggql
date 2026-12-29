-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;
CREATE ROLE gql_ddl_owner;
CREATE ROLE gql_ddl_writer;
SELECT format('GRANT CREATE ON DATABASE %I TO gql_ddl_owner', current_database()) \gexec
GRANT USAGE ON SCHEMA gql TO gql_ddl_owner, gql_ddl_writer;

-- §4.2.4.2 and §4.2.5.3. The database owns the root descriptor.
-- A grant to create an object there confers neither root ownership nor
-- the right to replace another creator's graph. Recheck on each request.
BEGIN;
DO $root_owner$
DECLARE
    db_owner oid;
    owner_name name;
    original oid;
    q text;
BEGIN
    SELECT datdba,pg_get_userbyid(datdba) INTO STRICT db_owner,owner_name
        FROM pg_database WHERE datname = current_database();
    ASSERT owner_name IS NOT NULL AND owner_name NOT IN ('gql_ddl_writer','gql_ddl_owner');
    ASSERT has_database_privilege(db_owner,current_database(),'CREATE');
    SET LOCAL ROLE gql_ddl_owner;
    ASSERT (SELECT v = SESSION_USER AND v <> CURRENT_USER
            FROM gql.request('RETURN SESSION_USER AS actor') AS t(v text));
    PERFORM gql.request('CREATE GRAPH /acl_root ANY');
    original := 'acl_root._graph'::regclass::oid;
    ASSERT (SELECT nspowner = CURRENT_USER::regrole AND nspowner <> db_owner
            FROM pg_namespace WHERE nspname = 'acl_root');
    RESET ROLE;
    EXECUTE format('GRANT CREATE ON DATABASE %I TO gql_ddl_writer',current_database());
    GRANT USAGE ON SCHEMA acl_root TO gql_ddl_writer;
    GRANT SELECT ON acl_root._graph,acl_root.nodes,acl_root.edges TO gql_ddl_writer;
    SET LOCAL ROLE gql_ddl_writer;
    PERFORM gql.request('CREATE GRAPH ./acl_peer ANY');
    FOR q IN VALUES ('DROP GRAPH /acl_root'), ('CREATE OR REPLACE GRAPH HOME_SCHEMA/acl_root ANY') LOOP
        BEGIN
            PERFORM gql.request(q);
            RAISE EXCEPTION 'CREATE privilege implied ownership of a peer graph';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM = 'must be owner of GQL graph "acl_root"', SQLERRM;
        END;
    END LOOP;
    RESET ROLE;
    EXECUTE format('REVOKE CREATE ON DATABASE %I FROM gql_ddl_writer',current_database());
    SET LOCAL ROLE gql_ddl_writer;
    BEGIN
        PERFORM gql.request('CREATE GRAPH CURRENT_SCHEMA/acl_revoked ANY');
        RAISE EXCEPTION 'used a revoked grant';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'permission denied to create a GQL graph', SQLERRM;
    END;
    PERFORM gql.request('DROP GRAPH acl_peer');
    ASSERT 'acl_root._graph'::regclass::oid = original AND to_regnamespace('acl_revoked') IS NULL;
    ASSERT (SELECT datdba = db_owner FROM pg_database WHERE datname = current_database());
    RESET ROLE;
END $root_owner$;
ROLLBACK;

-- §6 SR 9–10 and §12.1 SR 2–4. Inspect transient working types in the
-- same parser used by gql.request without exposing them as SQL columns.
CREATE FUNCTION pg_temp.check_catalog_types(text) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_catalog_types' LANGUAGE C STRICT;

CREATE FUNCTION pg_temp.directory_syntax(text) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_catalog_syntax' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.directory_tokens(text, boolean) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_literal_tokens' LANGUAGE C STRICT;
CREATE TEMP TABLE directory_evidence (
    source text PRIMARY KEY, parser_state text, parser_message text, parser_ast text,
    public_state text, public_message text, tokens text
);
CREATE FUNCTION pg_temp.record_directory_evidence(source text, public_state text, public_message text)
RETURNS void LANGUAGE plpgsql AS $record_directory$
DECLARE
    shape text;
    state text := '00000';
    message text := '';
BEGIN
    BEGIN
        shape := pg_temp.directory_syntax(source);
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS state=RETURNED_SQLSTATE, message=MESSAGE_TEXT;
    END;
    ASSERT state=public_state AND message=public_message, source;
    INSERT INTO directory_evidence VALUES
        (source,state,message,shape,public_state,public_message,pg_temp.directory_tokens(source,true));
END $record_directory$;

-- §12.4 SR 1–6, GR 2, 8, 9a, 11b, 12 and §12.5 SR 1–5, GR 2–4.
-- Exercise each open graph spelling with every parent of a single root.
DO $catalog_open$
DECLARE
    spec record;
    definition text;
    drop_stmt text;
    first_id oid;
    next_id oid;
    node gql.graphid;
    cases integer := 0;
BEGIN
    FOR spec IN SELECT *
        FROM (VALUES ('GRAPH '), ('PROPERTY GRAPH ')) AS graph_kw(kind)
        CROSS JOIN (VALUES (''), ('/'), ('./'), ('HOME_SCHEMA/'), ('CURRENT_SCHEMA/')) AS path(parent)
        CROSS JOIN (VALUES (''), (':: '), ('TYPED ')) AS annotation(prefix)
        CROSS JOIN (VALUES (''), (' GRAPH'), (' PROPERTY GRAPH')) AS graph_type(suffix)
    LOOP
        definition := spec.kind || spec.parent || 'ddl_open_probe ' || spec.prefix || 'ANY' || spec.suffix;
        drop_stmt := 'DROP ' || spec.kind || spec.parent || 'ddl_open_probe';
        ASSERT pg_temp.check_catalog_types('CREATE ' || definition);
        ASSERT pg_temp.check_catalog_types('CREATE OR REPLACE ' || definition);
        ASSERT pg_temp.check_catalog_types(drop_stmt);
        ASSERT pg_temp.check_catalog_types('CREATE ' || definition || ' ' || drop_stmt);
        ASSERT (SELECT array_agg(feature_id ORDER BY character_position) = ARRAY['GC04','GG01','GC04']
                FROM gql.flag('CREATE ' || definition || ' ' || drop_stmt)), definition;
        BEGIN
            PERFORM gql.request('CREATE ' || definition);
            ASSERT NOT FOUND, 'catalog modification returned a row';
            first_id := to_regclass('ddl_open_probe._graph')::oid;
            ASSERT gql._graph_storage_version('ddl_open_probe') = 'native-typed-v3';
            ASSERT (SELECT count(*) = 1 AND bool_and(storage_schema = 'ddl_open_probe')
                    FROM gql.graphs WHERE graph_name = 'ddl_open_probe'), definition;
            -- 9a and 11b exclude both a named type and an inline constraint.
            ASSERT NOT EXISTS (SELECT FROM pg_attribute WHERE attrelid = first_id
                    AND attname IN ('graph_type', '_type_declaration') AND NOT attisdropped);
            ASSERT NOT EXISTS (SELECT FROM pg_constraint WHERE conname = 'gql_graph_type'
                    AND conrelid IN (to_regclass('ddl_open_probe.nodes'), to_regclass('ddl_open_probe.edges')));
            ASSERT NOT EXISTS (SELECT FROM ddl_open_probe.nodes)
                AND NOT EXISTS (SELECT FROM ddl_open_probe.edges);
            INSERT INTO ddl_open_probe._ids (kind) VALUES ('n') RETURNING id INTO node;
            INSERT INTO ddl_open_probe.nodes(id, labels) VALUES (node, ARRAY['Unconstrained']);
            BEGIN
                PERFORM gql.request('CREATE GRAPH ./ddl_open_probe ANY');
                RAISE EXCEPTION 'a duplicate graph was accepted after %', definition;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                ASSERT SQLERRM = 'GQL graph "ddl_open_probe" already exists', SQLERRM;
            END;
            PERFORM gql.request('CREATE OR REPLACE ' || definition);
            next_id := to_regclass('ddl_open_probe._graph')::oid;
            ASSERT next_id <> first_id AND NOT EXISTS (SELECT FROM ddl_open_probe.nodes)
                AND NOT EXISTS (SELECT FROM ddl_open_probe.edges), definition;
            ASSERT NOT EXISTS (SELECT FROM pg_class WHERE oid = first_id)
                AND NOT EXISTS (SELECT FROM pg_attribute WHERE attrelid = next_id
                    AND attname IN ('graph_type', '_type_declaration') AND NOT attisdropped);
            PERFORM gql.request(drop_stmt);
            ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl_open_probe'), drop_stmt;
            ASSERT NOT EXISTS (SELECT FROM pg_class WHERE oid = next_id), drop_stmt;
            BEGIN
                PERFORM gql.request(drop_stmt);
                RAISE EXCEPTION 'a missing graph was dropped by %', drop_stmt;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                ASSERT SQLERRM = 'GQL graph "ddl_open_probe" does not exist', SQLERRM;
            END;
            PERFORM gql.request('CREATE OR REPLACE ' || definition);
            ASSERT to_regclass('ddl_open_probe._graph')::oid <> next_id
                AND NOT EXISTS (SELECT FROM ddl_open_probe.nodes), definition;
            -- Bound DDL lock consumption and verify transactional restoration.
            RAISE SQLSTATE 'PZ001';
        EXCEPTION WHEN SQLSTATE 'PZ001' THEN NULL;
        END;
        ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl_open_probe');
        cases := cases + 1;
    END LOOP;
    ASSERT cases = 90;
    -- §17.1 and §17.6. There are no directory ancestors or child
    -- schemas. An object path cannot serve as a schema for a new graph.
    FOR definition IN VALUES
        ('../ddl_open_probe'), ('../../ddl_open_probe'), ('../d/ddl_open_probe'),
        ('/s/ddl_open_probe'), ('/d/s/ddl_open_probe'), ('/d1/d2/s/ddl_open_probe'),
        ('./p.ddl_open_probe'), ('p.ddl_open_probe'), ('HOME_SCHEMA/p.q.ddl_open_probe'),
        ('CURRENT_SCHEMA.ddl_open_probe'), ('HOME_SCHEMA ddl_open_probe'),
        ('. ddl_open_probe'), ('/ /ddl_open_probe'), ('/ /* gap */ /ddl_open_probe')
    LOOP
        BEGIN
            PERFORM gql.request('CREATE GRAPH ' || definition || ' ANY');
            RAISE EXCEPTION 'accepted a non-schema parent in %', definition;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl_open_probe');
            PERFORM pg_temp.record_directory_evidence('CREATE GRAPH ' || definition || ' ANY',SQLSTATE,SQLERRM);
        END;
    END LOOP;
    -- The root is already a slash. Predefined names take one extra slash.
    PERFORM gql.request('CREATE GRAPH / /* gap */ ddl_open_probe ANY');
    ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl_open_probe');
    PERFORM pg_temp.record_directory_evidence('CREATE GRAPH / /* gap */ ddl_open_probe ANY','00000','');
    PERFORM gql.request('DROP GRAPH . /* gap */ / ddl_open_probe');
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl_open_probe');
    PERFORM pg_temp.record_directory_evidence('DROP GRAPH . /* gap */ / ddl_open_probe','00000','');
    PERFORM gql.request('SESSION CLOSE');
END $catalog_open$;
DROP FUNCTION pg_temp.check_catalog_types(text);
SELECT 'open graph create, replace and drop checked';

-- §5.3.3 D7. A new graph with the same name has a different descriptor.
BEGIN;
DO $catalog_name_lifecycle$
DECLARE
    create_graph constant text := 'CREATE GRAPH /`ddl descriptor.name` ANY';
    drop_graph constant text := 'DROP GRAPH CURRENT_SCHEMA/`ddl descriptor.name`';
BEGIN
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position) = ARRAY['GC04','GG01','GC04']
            FROM gql.flag(create_graph || ' ' || drop_graph));
    PERFORM gql.request(create_graph);
    ASSERT (SELECT count(*) = 1 FROM gql.graphs WHERE graph_name = 'ddl descriptor.name');

    -- Session selection and its saved reference also exercise the referent.
    PERFORM gql.request('SESSION SET GRAPH HOME_SCHEMA/`ddl descriptor.name`');
    PERFORM gql.request('INSERT (:DescriptorBefore)');
    PERFORM gql.request('SESSION SET GRAPH $prior = CURRENT_GRAPH');
    PERFORM gql.request('SESSION SET GRAPH $prior');
    ASSERT (SELECT v FROM gql.request('MATCH (:DescriptorBefore) RETURN TRUE AS v') AS t(v boolean));

    PERFORM gql.request(drop_graph);
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl descriptor.name');
    PERFORM gql.request(create_graph);
    ASSERT (SELECT count(*) = 1 FROM gql.graphs WHERE graph_name = 'ddl descriptor.name');
    BEGIN
        PERFORM FROM gql.request('MATCH () RETURN TRUE AS v') AS t(v boolean);
        RAISE EXCEPTION 'current graph was silently rebound';
    EXCEPTION WHEN SQLSTATE '22G11' THEN NULL;
    END;
    BEGIN
        PERFORM gql.request('SESSION SET GRAPH $prior');
        RAISE EXCEPTION 'saved graph reference was silently rebound';
    EXCEPTION WHEN SQLSTATE '22G11' THEN NULL;
    END;

    PERFORM gql.request('SESSION SET GRAPH ./`ddl descriptor.name`');
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH () RETURN TRUE AS v') AS t(v boolean));
    PERFORM gql.request('INSERT (:DescriptorAfter)');
    ASSERT (SELECT v FROM gql.request('MATCH (:DescriptorAfter) RETURN TRUE AS v') AS t(v boolean));
    PERFORM gql.request('SESSION CLOSE');
    PERFORM gql.request(drop_graph);
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl descriptor.name');
END $catalog_name_lifecycle$;
ROLLBACK;
SELECT 'open graph descriptor name lifecycle checked';

-- §§12.1, 12.4 and 12.5. Check all triples of the three operations
-- with an absent or live name. Its SQL schema is unrelated to the
-- graph and must survive both successful and rolled-back operations.
BEGIN;
CREATE SCHEMA seq_open;
DO $catalog_sequences$
DECLARE
    clauses text[] := ARRAY['CREATE GRAPH /seq_open ANY',
        'CREATE OR REPLACE PROPERTY GRAPH HOME_SCHEMA/seq_open TYPED ANY GRAPH',
        'DROP GRAPH ./seq_open'];
    owner_schema oid := 'seq_open'::regnamespace;
    original oid;
    actual oid;
    occupied boolean;
    live boolean;
    command integer;
    ops integer[];
    source text;
    expected text;
    successful integer := 0;
    rejected integer := 0;
BEGIN
    FOREACH occupied IN ARRAY ARRAY[false,true] LOOP
        IF occupied THEN
            PERFORM gql.request(clauses[1]);
            SELECT format('%I._graph',storage_schema)::regclass::oid INTO STRICT original
                FROM gql.graphs WHERE graph_name = 'seq_open';
        END IF;
        FOR ops IN SELECT ARRAY[i,j,k] FROM generate_series(1,3) i
                    CROSS JOIN generate_series(1,3) j CROSS JOIN generate_series(1,3) k
        LOOP
            live := occupied;
            expected := NULL;
            source := '';
            FOREACH command IN ARRAY ops LOOP
                source := source || ' ' || clauses[command];
                IF expected IS NULL THEN
                    IF command = 1 AND live THEN
                        expected := 'GQL graph "seq_open" already exists';
                    ELSIF command = 3 AND NOT live THEN
                        expected := 'GQL graph "seq_open" does not exist';
                    ELSE
                        live := command <> 3;
                    END IF;
                END IF;
            END LOOP;
            BEGIN
                PERFORM gql.request(source);
                ASSERT NOT FOUND AND expected IS NULL,source;
                IF live THEN
                    SELECT format('%I._graph',storage_schema)::regclass::oid INTO STRICT actual
                        FROM gql.graphs WHERE graph_name = 'seq_open';
                    ASSERT actual IS DISTINCT FROM original,source;
                    ASSERT NOT EXISTS (SELECT FROM pg_attribute WHERE attrelid = actual
                        AND NOT attisdropped AND attname IN ('graph_type','_type_declaration')), source;
                ELSE
                    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'seq_open'),source;
                END IF;
                ASSERT 'seq_open'::regnamespace::oid = owner_schema;
                RAISE SQLSTATE 'PZ001';
            EXCEPTION
                WHEN SQLSTATE 'PZ001' THEN successful := successful+1;
                WHEN SQLSTATE '42000' THEN
                    ASSERT expected IS NOT NULL AND SQLERRM = expected,source || ': ' || SQLERRM;
                    rejected := rejected+1;
            END;
            SELECT format('%I._graph',storage_schema)::regclass::oid INTO actual
                FROM gql.graphs WHERE graph_name = 'seq_open';
            ASSERT actual IS NOT DISTINCT FROM original AND 'seq_open'::regnamespace::oid = owner_schema;
        END LOOP;
    END LOOP;
    ASSERT successful = 16 AND rejected = 38;
    PERFORM gql.request('SESSION CLOSE');
END $catalog_sequences$;
ROLLBACK;

-- §17.1 SR5a and SR6d precede §22.9. Even existing SQL namespaces
-- and graph storage do not supply a directory from which to descend.
BEGIN;
CREATE SCHEMA dir_host;
DO $directory_boundary$
DECLARE
    stmt text;
    original oid;
BEGIN
    PERFORM gql.request('CREATE GRAPH dir_graph ANY');
    original := 'dir_graph._graph'::regclass::oid;
    FOR stmt IN VALUES
        ('CREATE GRAPH /dir_host/s/dir_child ANY'),
        ('CREATE GRAPH /dir_graph/dir_host/s/dir_child ANY'),
        ('DROP GRAPH /dir_host/s/dir_graph'),
        ('DROP GRAPH /dir_graph/dir_host/s/dir_graph')
    LOOP
        BEGIN
            PERFORM gql.request(stmt);
            RAISE EXCEPTION 'used SQL storage as a directory in %',stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM = 'GQL graph parent must identify the catalog root schema', SQLERRM;
            PERFORM pg_temp.record_directory_evidence(stmt,SQLSTATE,SQLERRM);
        END;
    END LOOP;
    FOR stmt IN VALUES ('CREATE GRAPH ../dir_host/s/dir_child ANY'), ('DROP GRAPH ../../dir_host/s/dir_graph')
    LOOP
        BEGIN
            PERFORM gql.request(stmt);
            RAISE EXCEPTION 'ascended from the root in %',stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM = 'GQL directory path climbs above the catalog root',SQLERRM;
            PERFORM pg_temp.record_directory_evidence(stmt,SQLSTATE,SQLERRM);
        END;
    END LOOP;
    ASSERT 'dir_graph._graph'::regclass::oid = original AND to_regnamespace('dir_child') IS NULL;
END $directory_boundary$;

-- §21.1. IL020 is zero, so every directory or named schema requires
-- a parent which cannot exist. A slash inside a quoted graph name does
-- not descend into that directory, even when the SQL schema exists.
DO $root_components$
DECLARE
    path text;
    stmt text;
    before_names text[];
    original oid := 'dir_graph._graph'::regclass;
BEGIN
    PERFORM gql.request('CREATE GRAPH /`dir_host/dir_graph` ANY');
    SELECT array_agg(graph_name ORDER BY graph_name) INTO before_names FROM gql.graphs;
    ASSERT 'dir_host/dir_graph' = ANY(before_names);
    FOR path IN VALUES
        ('/dir_host/'), ('/`dir_host`/'), ('/"dir_host"/'), ('/`\u0073`/'),
        ('/dir_host/`dir_graph`/'), ('/"dir_host"/"dir_graph"/'),
        ('/`dir_host/dir_graph`/s/'), ('/`a b`/d/"s"/'),
        ('../dir_host/'), ('../`dir_host`/s/'), ('../../"dir_host"/"s"/')
    LOOP
        FOR stmt IN VALUES
            ('CREATE GRAPH ' || path || 'dir_child ANY'),
            ('DROP GRAPH ' || path || 'dir_graph'),
            ('USE ' || path || 'dir_graph RETURN 1 AS v')
        LOOP
            BEGIN
                PERFORM gql.request(stmt);
                RAISE EXCEPTION 'accepted directory or named schema in %', stmt;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                ASSERT SQLERRM = CASE WHEN path LIKE '..%' THEN 'GQL directory path climbs above the catalog root'
                                      ELSE 'GQL graph parent must identify the catalog root schema' END,
                       stmt || ' ' || SQLERRM;
            END;
            ASSERT original = 'dir_graph._graph'::regclass::oid;
            ASSERT before_names = (SELECT array_agg(graph_name ORDER BY graph_name) FROM gql.graphs);
        END LOOP;
    END LOOP;
    PERFORM gql.request('DROP GRAPH CURRENT_SCHEMA/"dir_host/dir_graph"');
    ASSERT original = 'dir_graph._graph'::regclass::oid;
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'dir_host/dir_graph');
END $root_components$;

DO $close_directory$
BEGIN
    PERFORM gql.request('DROP GRAPH ./dir_graph');
    ASSERT to_regnamespace('dir_graph') IS NULL AND to_regnamespace('dir_host') IS NOT NULL;
    PERFORM gql.request('SESSION CLOSE');
END $close_directory$;
\if :{?directory_evidence}
COPY (SELECT * FROM directory_evidence ORDER BY source)
    TO :'directory_evidence' WITH CSV HEADER;
\endif
ROLLBACK;
DROP FUNCTION pg_temp.record_directory_evidence(text,text,text);
DROP FUNCTION pg_temp.directory_syntax(text);
DROP FUNCTION pg_temp.directory_tokens(text,boolean);
DROP TABLE directory_evidence;

-- §4.3.1, §4.3.5 and §4.4.4. Reservations and endpoints belong to one
-- graph. Neither graph names nor local element numbers are identities.
DO $open_identity$
DECLARE
    old_node gql.node_reference;
    old_edge gql.edge_reference;
    params gql.parameter[];
    frame gql.property_scalar;
    probe record;
    stmt text;
BEGIN
    PERFORM gql.request('CREATE GRAPH open_ids ANY CREATE PROPERTY GRAPH open_peer TYPED ANY GRAPH');
    INSERT INTO open_ids._ids (id,kind) VALUES ('1','n'),('2','n'),('3','e'),('4','e');
    INSERT INTO open_ids.nodes (id,labels) VALUES ('1',ARRAY['A']), ('2',ARRAY['B']);
    INSERT INTO open_ids.edges (id,source,target,label,directed)
        VALUES ('3','1','2','E',true), ('4','1','2','E',false);
    INSERT INTO open_peer._ids (id,kind) VALUES ('9','n');
    INSERT INTO open_peer.nodes (id) VALUES ('9');
    FOR probe IN VALUES ('1','9',true),('9','1',false),('9','9',true) LOOP
        BEGIN
            INSERT INTO open_ids._ids (id,kind) VALUES ('5','e');
            INSERT INTO open_ids.edges (id,source,target,label,directed)
                VALUES ('5',probe.column1::gql.graphid,probe.column2::gql.graphid,'E',probe.column3);
            RAISE EXCEPTION 'accepted an endpoint from another graph';
        EXCEPTION WHEN foreign_key_violation THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT count(*) = 1 AND bool_and((e).directed AND (e).source = '1' AND (e).target = '2')
            FROM gql.request('USE open_ids MATCH (:B)<-[e:E]-(:A) RETURN e') AS r(e gql.typed_edge_value));
    ASSERT NOT EXISTS (SELECT FROM gql.request('USE open_ids MATCH (:B)-[e:E]->(:A) RETURN e')
                       AS r(e gql.typed_edge_value));
    ASSERT (SELECT count(*) = 2 AND count(*) FILTER (WHERE (e).directed) = 1
            FROM gql.request('USE open_ids MATCH (:B)-[e:E]-(:A) RETURN e') AS r(e gql.typed_edge_value));
    old_node := gql.pack_node_reference('open_ids','1');
    old_edge := gql.pack_edge_reference('open_ids','3');
    FOREACH frame IN ARRAY ARRAY[old_node::gql.property_scalar,old_edge::gql.property_scalar] LOOP
        BEGIN
            PERFORM gql.pack_property_map(ARRAY['p'],ARRAY[frame]);
            RAISE EXCEPTION 'a reference became a stored property';
        EXCEPTION WHEN datatype_mismatch THEN
            ASSERT SQLERRM = 'a GQL element reference cannot be stored in a property map';
        END;
    END LOOP;
    ASSERT gql._compare_references(old_node,gql.pack_node_reference('open_ids','2')) <> 0;
    ASSERT gql._compare_references(old_edge,gql.pack_edge_reference('open_ids','4')) <> 0;
    UPDATE open_ids.nodes SET labels = ARRAY['Changed'] WHERE id = '1';
    UPDATE open_ids.edges SET label = 'Changed' WHERE id = '3';
    ASSERT gql._compare_references(old_node,gql.pack_node_reference('open_ids','1')) = 0;
    ASSERT gql._compare_references(old_edge,gql.pack_edge_reference('open_ids','3')) = 0;
    -- Optional GG05 is available via the direct DDL helper. A copy may
    -- reuse local numbers but its descriptor and incarnations are fresh.
    PERFORM gql.execute_ddl('CREATE GRAPH open_clone ANY AS COPY OF open_ids');
    ASSERT 'open_clone._graph'::regclass <> 'open_ids._graph'::regclass;
    ASSERT (SELECT count(*) = 2 AND bool_and(a._incarnation <> b._incarnation)
            FROM open_clone.nodes a JOIN open_ids.nodes b USING (id));
    ASSERT (SELECT count(*) = 2 AND bool_and(a._incarnation <> b._incarnation AND a.directed = b.directed)
            FROM open_clone.edges a JOIN open_ids.edges b USING (id));
    ASSERT gql._compare_references(old_node,gql.pack_node_reference('open_clone','1')) <> 0;
    ASSERT gql._compare_references(old_edge,gql.pack_edge_reference('open_clone','3')) <> 0;
    params := ARRAY[ROW('n',old_node)::gql.parameter, ROW('e',old_edge)::gql.parameter];
    ASSERT (SELECT v FROM gql.request(
        'RETURN $n = $n AND $e = $e AND $n <> $cn AND $e <> $ce AS v',
        params || ARRAY[ROW('cn',gql.pack_node_reference('open_clone','1'))::gql.parameter,
                        ROW('ce',gql.pack_edge_reference('open_clone','3'))::gql.parameter]) AS r(v boolean));
    ASSERT (SELECT v FROM gql.request(
        'RETURN $n IS TYPED NODE LABEL Changed AND $e IS TYPED (:Changed)-[:Changed]->(:B) AS v',
        params) AS r(v boolean));
    -- Restore the same graph after each failed dereference (§4.6.2 D5).
    COMMIT;
    -- §4.1. Even when SQL dependencies retain the physical node and
    -- edge tables, neither GQL object survives the containing graph.
    FOR stmt IN VALUES ('RETURN $n.p AS v'),('RETURN $e.p AS v') LOOP
        BEGIN
            CREATE VIEW open_ids.saved_pairs AS SELECT n.id AS src,e.id AS eid
                FROM open_ids.nodes n JOIN open_ids.edges e ON e.source = n.id;
            PERFORM gql.request('CREATE OR REPLACE GRAPH open_ids ANY');
            ASSERT (SELECT count(*) = 2 FROM open_ids.saved_pairs);
            ASSERT NOT EXISTS (SELECT FROM gql.request('USE open_ids MATCH (n) RETURN n')
                               AS r(n gql.typed_node_value));
            BEGIN
                PERFORM FROM gql.request(stmt,params) AS r(v gql.property_scalar);
                RAISE EXCEPTION 'retained storage kept a component alive in %', stmt;
            EXCEPTION WHEN SQLSTATE '22G11' THEN NULL;
            END;
            RAISE SQLSTATE 'PZ001';
        EXCEPTION WHEN SQLSTATE 'PZ001' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    ASSERT (SELECT v FROM gql.request(
        'RETURN $n IS TYPED NODE LABEL Changed AND $e IS TYPED (:Changed)-[:Changed]->(:B) AS v',
        params) AS r(v boolean));
    PERFORM gql.request('DROP GRAPH open_ids CREATE GRAPH /open_ids ANY');
    ASSERT NOT EXISTS (SELECT FROM open_ids.nodes) AND NOT EXISTS (SELECT FROM open_ids.edges);
    INSERT INTO open_ids._ids (id,kind) VALUES ('1','n'),('3','e');
    INSERT INTO open_ids.nodes (id) VALUES ('1');
    INSERT INTO open_ids.edges (id,source,target,label) VALUES ('3','1','1','E');
    ASSERT gql._compare_references(old_node,gql.pack_node_reference('open_ids','1')) <> 0;
    ASSERT gql._compare_references(old_edge,gql.pack_edge_reference('open_ids','3')) <> 0;
    ASSERT (SELECT gql._compare_references(n,old_node) = 0 AND gql._compare_references(e,old_edge) = 0
            FROM gql.request('RETURN $n AS n, $e AS e',params) AS r(n gql.node_reference,e gql.edge_reference));
    COMMIT;
    FOR stmt IN VALUES ('RETURN $n.p AS v'),('RETURN $e.p AS v') LOOP
        BEGIN
            PERFORM FROM gql.request(stmt,params) AS r(v gql.property_scalar);
            RAISE EXCEPTION 'a stale reference was rebound in %', stmt;
        EXCEPTION WHEN SQLSTATE '22G11' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    FOR stmt IN VALUES ('RETURN $n IS TYPED NODE LABEL Changed AS v'),
                       ('RETURN $e IS TYPED (:Changed)-[:Changed]->(:B) AS v') LOOP
        BEGIN
            PERFORM FROM gql.request(stmt,params) AS r(v boolean);
            RAISE EXCEPTION 'a stale descriptor was read in %', stmt;
        EXCEPTION WHEN SQLSTATE '22G11' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    PERFORM gql.request('DROP GRAPH open_ids DROP GRAPH open_peer DROP GRAPH open_clone SESSION CLOSE');
END $open_identity$;

-- §4.3.3. A mapped open graph has its own descriptor and identity.
-- Replacing it does not change an independent graph's live references.
DO $graph_primary_identity$
DECLARE
    mapped constant text := repeat('graph_primary_',5);
    peer constant text := 'primary_identity_peer';
    read_graph constant text := 'MATCH (a:Probe)-[e:Link]->(b:Probe) RETURN a,e,b';
    separate_refs constant text := 'RETURN $mapped_node <> $peer_node
        AND $mapped_edge <> $peer_edge AS ok';
    stable_refs constant text := 'RETURN $peer_node = $after_node
        AND $peer_edge = $after_edge AS ok';
    target text;
    actual record;
    mapped_ids gql.graphid[];
    mapped_params gql.parameter[];
    peer_params gql.parameter[];
BEGIN
    -- The root's unit record differs from the named MATCH heading.
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(read_graph))
        = ARRAY['GA04@1'];
    ASSERT NOT EXISTS (SELECT FROM gql.flag(separate_refs));
    ASSERT NOT EXISTS (SELECT FROM gql.flag(stable_refs));
    FOREACH target IN ARRAY ARRAY[mapped,peer] LOOP
        PERFORM gql.request(format('CREATE GRAPH `%s` ANY',target));
        PERFORM gql.request(format('SESSION SET GRAPH `%s`',target));
        PERFORM gql.request('INSERT (:Probe)-[:Link]->(:Probe)');
        SELECT * INTO STRICT actual FROM gql.request(read_graph)
            t(a gql.typed_node_value,e gql.typed_edge_value,b gql.typed_node_value);
        ASSERT (actual.a).graph=target AND (actual.e).graph=target AND (actual.b).graph=target
            AND (actual.e).source=(actual.a).id AND (actual.e).target=(actual.b).id;
        IF target=mapped THEN
            ASSERT (SELECT storage_schema::text<>mapped FROM gql.graphs WHERE graph_name=mapped);
            mapped_ids := ARRAY[(actual.a).id,(actual.e).id,(actual.b).id];
            mapped_params := ARRAY[ROW('mapped_node',gql.pack_node_reference(mapped,(actual.a).id))::gql.parameter,
                ROW('mapped_edge',gql.pack_edge_reference(mapped,(actual.e).id))::gql.parameter];
        ELSE
            ASSERT ARRAY[(actual.a).id,(actual.e).id,(actual.b).id]=mapped_ids;
            peer_params := ARRAY[ROW('peer_node',gql.pack_node_reference(peer,(actual.a).id))::gql.parameter,
                ROW('peer_edge',gql.pack_edge_reference(peer,(actual.e).id))::gql.parameter];
        END IF;
    END LOOP;
    ASSERT (SELECT ok FROM gql.request(separate_refs,mapped_params||peer_params) t(ok boolean));

    PERFORM gql.request(format('CREATE OR REPLACE GRAPH `%s` ANY',mapped));
    SELECT * INTO STRICT actual FROM gql.request(read_graph)
        t(a gql.typed_node_value,e gql.typed_edge_value,b gql.typed_node_value);
    ASSERT (actual.a).graph=peer AND (actual.e).graph=peer AND (actual.b).graph=peer;
    peer_params := peer_params || ARRAY[ROW('after_node',gql.pack_node_reference(peer,(actual.a).id))::gql.parameter,
        ROW('after_edge',gql.pack_edge_reference(peer,(actual.e).id))::gql.parameter];
    ASSERT (SELECT ok FROM gql.request(stable_refs,peer_params) t(ok boolean));
    PERFORM gql.request(format('SESSION SET GRAPH `%s`',mapped));
    ASSERT NOT EXISTS (SELECT FROM gql.request(read_graph)
        t(a gql.typed_node_value,e gql.typed_edge_value,b gql.typed_node_value));
    PERFORM gql.request(format('DROP GRAPH `%s` DROP GRAPH `%s` SESSION CLOSE',mapped,peer));
END $graph_primary_identity$;

-- §5.3.3 D2. Independent graphs can reuse local identifiers, labels
-- and property names. Each element retains its own metadata and owner.
DO $contained_element_descriptors$
DECLARE
    mapped constant text := repeat('descriptor_owner_',5);
    peer constant text := 'descriptor_peer';
    target text;
    storage name;
    source_map gql.property_map;
    edge_map gql.property_map;
    target_map gql.property_map;
    path text;
    q text;
    actual record;
BEGIN
    FOREACH target IN ARRAY ARRAY[mapped,peer] LOOP
        q := format('CREATE GRAPH `%s` ANY',target);
        ASSERT (SELECT array_agg(feature_id ORDER BY feature_id)=ARRAY['GC04','GG01'] FROM gql.flag(q)),q;
        PERFORM gql.request(q);
        SELECT storage_schema INTO STRICT storage FROM gql.graphs WHERE graph_name=target;
        source_map := gql.pack_property_map(ARRAY['mark'],ARRAY[gql.pack_property_scalar(convert_to(target,'UTF8'))]);
        edge_map := gql.pack_property_map(ARRAY['mark'],ARRAY[gql.pack_property_scalar(7)]);
        target_map := gql.pack_property_map(ARRAY['mark'],ARRAY[gql.pack_property_scalar(FALSE)]);
        EXECUTE format('INSERT INTO %I._ids (id,kind) VALUES (''1'',''n''),(''2'',''n''),(''3'',''e'')',storage);
        EXECUTE format('INSERT INTO %I.nodes (id,labels,properties)
                            VALUES (''1'',ARRAY[''mark''],$1),(''2'',ARRAY[''mark''],$2)',storage)
            USING source_map,target_map;
        EXECUTE format('INSERT INTO %I.edges (id,source,target,label,properties,directed)
                            VALUES (''3'',''1'',''2'',''mark'',$1,TRUE)',storage)
            USING edge_map;
    END LOOP;

    SELECT storage_schema INTO STRICT storage FROM gql.graphs WHERE graph_name=mapped;
    source_map := gql.pack_property_map(ARRAY['mark'],ARRAY[gql.pack_property_scalar(convert_to('updated','UTF8'))]);
    edge_map := gql.pack_property_map(ARRAY['mark'],ARRAY[gql.pack_property_scalar(TRUE)]);
    target_map := gql.pack_property_map(ARRAY[]::text[],ARRAY[]::gql.property_scalar[]);
    EXECUTE format('UPDATE %I.nodes SET properties=$1 WHERE id=''1''',storage) USING source_map;
    EXECUTE format('UPDATE %I.edges SET properties=$1 WHERE id=''3''',storage) USING edge_map;
    EXECUTE format('UPDATE %I.nodes SET properties=$1 WHERE id=''2''',storage) USING target_map;

    FOREACH target IN ARRAY ARRAY[mapped,peer] LOOP
        PERFORM gql.request(format('SESSION SET GRAPH `%s`',target));
        FOREACH path IN ARRAY ARRAY['(a:mark)-[e:mark]->(b:mark)','(b:mark)<-[e:mark]-(a:mark)'] LOOP
            q := 'MATCH '||path||' RETURN a,e,b,a.mark AS av,e.mark AS ev,b.mark AS bv';
            ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(q))
                = ARRAY['GA04@1'],q;
            ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(q,target))
                = ARRAY['GA04@1'],q;
            SELECT * INTO STRICT actual FROM gql.request(q)
                t(a gql.typed_node_value,e gql.typed_edge_value,b gql.typed_node_value,
                  av gql.property_scalar,ev gql.property_scalar,bv gql.property_scalar);
            ASSERT (actual.a).graph=target AND (actual.e).graph=target AND (actual.b).graph=target
                AND (actual.a).id='1' AND (actual.e).id='3' AND (actual.b).id='2'
                AND (actual.e).directed AND (actual.e).source=(actual.a).id AND (actual.e).target=(actual.b).id
                AND (actual.a).labels=ARRAY['mark'] AND (actual.b).labels=ARRAY['mark'] AND (actual.e).label='mark';
            ASSERT (gql.unpack_property_scalar(actual.av)).utf8 =
                (gql.unpack_property_scalar(gql.get_property_scalar((actual.a).properties,'mark'))).utf8;
            IF target=mapped THEN
                ASSERT (gql.unpack_property_scalar(actual.av)).utf8=convert_to('updated','UTF8')
                    AND (gql.unpack_property_scalar(actual.ev)).truth
                    AND (gql.unpack_property_scalar(gql.get_property_scalar((actual.e).properties,'mark'))).truth
                    AND actual.bv IS NULL AND gql.get_property_scalar((actual.b).properties,'mark') IS NULL;
            ELSE
                ASSERT (gql.unpack_property_scalar(actual.av)).utf8=convert_to(peer,'UTF8')
                    AND (gql.unpack_property_scalar(actual.ev)).whole=7
                    AND (gql.unpack_property_scalar(gql.get_property_scalar((actual.e).properties,'mark'))).whole=7
                    AND (gql.unpack_property_scalar(actual.bv)).truth IS FALSE
                    AND (gql.unpack_property_scalar(gql.get_property_scalar((actual.b).properties,'mark'))).truth IS FALSE;
            END IF;
        END LOOP;
    END LOOP;
    PERFORM gql.request(format('DROP GRAPH `%s` DROP GRAPH `%s` SESSION CLOSE',mapped,peer));
END $contained_element_descriptors$;

-- §4.17.2. A reentrant SQL trigger runs in the same transaction and
-- therefore holds the same advisory locks as its enclosing request.
CREATE FUNCTION public.gql_change_pending_site() RETURNS event_trigger LANGUAGE plpgsql AS $$
DECLARE
    action text := current_setting('site_probe.action', true);
BEGIN
    IF action IS NULL OR action = '' THEN RETURN; END IF;
    IF current_setting('site_probe.skip', true) = 'yes' THEN
        PERFORM set_config('site_probe.skip','no',true);
        RETURN;
    END IF;
    PERFORM set_config('site_probe.action','',true);
    CASE action
        WHEN 'replace' THEN PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH pending_site ANY');
        WHEN 'create' THEN PERFORM gql.execute_ddl('CREATE GRAPH new_site ANY');
        WHEN 'drop' THEN PERFORM gql.execute_ddl('DROP GRAPH pending_site');
        WHEN 'generation' THEN COMMENT ON COLUMN pending_site._graph.generation IS NULL;
        WHEN 'unrelated' THEN PERFORM gql.execute_ddl('CREATE GRAPH unrelated_site ANY');
    END CASE;
END;
$$;
DO $catalog_sites$
DECLARE
    original oid;
    generation text;
    probe record;
BEGIN
    PERFORM gql.request('CREATE GRAPH pending_site ANY');
    COMMIT;
    original := 'pending_site._graph'::regclass;
    generation := col_description(original,2);
    FOR probe IN VALUES
        ('replace','no','CREATE GRAPH trigger_site ANY DROP GRAPH ./pending_site','pending_site'),
        ('drop','no','CREATE GRAPH trigger_site ANY CREATE OR REPLACE GRAPH pending_site ANY','pending_site'),
        ('generation','no','CREATE GRAPH trigger_site ANY DROP GRAPH pending_site','pending_site'),
        ('create','no','CREATE GRAPH trigger_site ANY CREATE OR REPLACE GRAPH new_site ANY','new_site'),
        ('replace','yes','CREATE OR REPLACE GRAPH pending_site ANY
                          CREATE GRAPH trigger_site ANY DROP GRAPH /pending_site','pending_site')
    LOOP
        CREATE EVENT TRIGGER gql_change_pending_site ON ddl_command_start
            WHEN TAG IN ('CREATE SCHEMA') EXECUTE FUNCTION public.gql_change_pending_site();
        BEGIN
            PERFORM set_config('site_probe.skip',probe.column2,true);
            PERFORM set_config('site_probe.action',probe.column1,true);
            PERFORM gql.request(probe.column3);
            RAISE EXCEPTION 'a nested DDL command rebound a static site in %',probe.column3;
        EXCEPTION WHEN serialization_failure THEN
            ASSERT SQLERRM = format('GQL graph "%s" changed during catalog request',probe.column4),SQLERRM;
        END;
        ASSERT 'pending_site._graph'::regclass::oid = original AND col_description(original,2) = generation;
        ASSERT to_regnamespace('trigger_site') IS NULL AND to_regnamespace('new_site') IS NULL;
        ROLLBACK;
    END LOOP;
    CREATE EVENT TRIGGER gql_change_pending_site ON ddl_command_start
        WHEN TAG IN ('CREATE SCHEMA') EXECUTE FUNCTION public.gql_change_pending_site();
    PERFORM set_config('site_probe.action','unrelated',true);
    PERFORM gql.request('CREATE GRAPH trigger_site ANY DROP GRAPH pending_site');
    ASSERT to_regnamespace('pending_site') IS NULL AND to_regnamespace('unrelated_site') IS NOT NULL;
    PERFORM gql.request('SESSION CLOSE');
    ROLLBACK;
    PERFORM gql.execute_ddl('DROP GRAPH pending_site');
END $catalog_sites$;
DROP FUNCTION public.gql_change_pending_site();

-- §4.17.2 and §20.3. Reuse the same SQL statement and graph with a
-- different authorization identifier. SET ROLE changes only SQL access.
BEGIN;
DO $static_values$
DECLARE
    actor text := SESSION_USER;
    i integer;
    source text := 'MATCH (n) WHERE SESSION_USER = $actor
                    RETURN CASE WHEN n.p = 1 THEN SESSION_USER ELSE SESSION_USER END AS principal,
                           SESSION_USER AS again';
BEGIN
    SET LOCAL ROLE gql_ddl_owner;
    PERFORM gql.request('CREATE GRAPH static_values ANY');
    PERFORM gql.request('USE static_values INSERT (:N {p:1}), (:N {p:2})');
    FOR i IN 1..3 LOOP
        IF i = 2 THEN
            RESET ROLE;
            SET LOCAL SESSION AUTHORIZATION gql_ddl_owner;
        ELSIF i = 3 THEN
            RESET SESSION AUTHORIZATION;
            SET LOCAL ROLE gql_ddl_owner;
        END IF;
        ASSERT SESSION_USER = CASE WHEN i = 2 THEN 'gql_ddl_owner' ELSE actor END;
        ASSERT CURRENT_USER = 'gql_ddl_owner';
        PERFORM gql.request('SESSION SET GRAPH static_values');
        ASSERT (SELECT count(*) = 2 AND bool_and(principal = SESSION_USER AND again = SESSION_USER)
            FROM gql.request(source,
              ARRAY[ROW('actor',gql.pack_property_scalar(convert_to(SESSION_USER::text,'UTF8')))::gql.parameter])
            AS r(principal text, again text));
        PERFORM gql.request('SESSION CLOSE');
    END LOOP;
END $static_values$;
ROLLBACK;

-- §4.3.2, §4.4.4. Simulate OID recycling by changing only the
-- incarnation at a fixed name and OID. No system catalog edits are needed.
DO $graph_instance$
DECLARE
    logical_name text := 'pg_generation_peer';
    graph_id oid;
    original text;
    other text;
    replacement text;
    stmt text;
    peer regclass;
BEGIN
    PERFORM gql.request('CREATE GRAPH generation_target ANY CREATE GRAPH pg_generation_peer ANY');
    graph_id := 'generation_target._graph'::regclass;
    SELECT format('%I._graph',storage_schema)::regclass INTO STRICT peer
        FROM gql.graphs WHERE graph_name = logical_name;
    ASSERT col_description(peer,1) = 'pggql logical graph: ' || logical_name;
    original := col_description(graph_id,2);
    other := col_description(peer,2);
    ASSERT original ~ '^pggql graph instance: [0-9a-f]{32}$' AND original <> other;
    PERFORM gql.request('SESSION SET GRAPH generation_target SESSION SET GRAPH $saved = CURRENT_GRAPH');
    FOREACH replacement IN ARRAY ARRAY[other,NULL,'user annotation'] LOOP
        BEGIN
            EXECUTE format('COMMENT ON COLUMN generation_target._graph.generation IS %L', replacement);
            ASSERT 'generation_target._graph'::regclass::oid = graph_id;
            PERFORM gql.request('SESSION SET GRAPH $alias = $saved SESSION SET GRAPH $snapshot = CURRENT_GRAPH');
            FOREACH stmt IN ARRAY ARRAY['MATCH (n) RETURN n','USE $saved MATCH (n) RETURN n',
                                        'USE $alias MATCH (n) RETURN n','USE $snapshot MATCH (n) RETURN n'] LOOP
                BEGIN
                    PERFORM FROM gql.request(stmt) AS r(n gql.typed_node_value);
                    RAISE EXCEPTION 'stale graph rebound by OID in %', stmt;
                EXCEPTION WHEN SQLSTATE '22G11' THEN
                    ASSERT SQLERRM = 'the GQL session graph no longer exists';
                END;
            END LOOP;
            BEGIN
                PERFORM gql.request('SESSION SET GRAPH $alias');
                RAISE EXCEPTION 'used a stale handle as the working graph';
            EXCEPTION WHEN SQLSTATE '22G11' THEN NULL;
            END;
            ASSERT NOT EXISTS (SELECT FROM gql.request('USE generation_target MATCH (n) RETURN n')
                               AS r(n gql.typed_node_value));
            RAISE SQLSTATE 'PZ001';
        EXCEPTION WHEN SQLSTATE 'PZ001' THEN NULL;
        END;
        ASSERT col_description(graph_id,2) = original;
        ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (n) RETURN n') AS r(n gql.typed_node_value));
        ASSERT NOT EXISTS (SELECT FROM gql.request('USE $saved MATCH (n) RETURN n') AS r(n gql.typed_node_value));
    END LOOP;
    -- A graph predating instance markers is usable even with a private
    -- comment. The lookup must not rewrite an owner's metadata.
    COMMENT ON COLUMN generation_target._graph.generation IS 'legacy metadata';
    PERFORM gql.request('SESSION SET GRAPH generation_target SESSION SET GRAPH $old = CURRENT_GRAPH');
    ASSERT NOT EXISTS (SELECT FROM gql.request('USE $old MATCH (n) RETURN n') AS r(n gql.typed_node_value));
    ASSERT col_description(graph_id,2) = 'legacy metadata';
    EXECUTE format('COMMENT ON COLUMN generation_target._graph.generation IS %L', other);
    BEGIN
        PERFORM FROM gql.request('MATCH (n) RETURN n') AS r(n gql.typed_node_value);
        RAISE EXCEPTION 'a new marker reused the legacy graph identity';
    EXCEPTION WHEN SQLSTATE '22G11' THEN NULL;
    END;
    PERFORM gql.request('DROP GRAPH generation_target DROP GRAPH pg_generation_peer SESSION CLOSE');
END $graph_instance$;

-- §12.4 GR 3–4 and §17.3 SR 2. The synthetic type target is private.
-- Catch even a short-lived SQL domain operation, not only a leaked one.
BEGIN;
SELECT gql.execute_ddl('CREATE GRAPH TYPE z' || repeat('a',61) || 'b { (:Guard) }') \gset
CREATE FUNCTION public.gql_guard_private_type() RETURNS event_trigger LANGUAGE plpgsql AS $$
BEGIN
    RAISE EXCEPTION 'open graph performed % on a domain', tg_tag;
END $$;
CREATE EVENT TRIGGER gql_guard_private_type ON ddl_command_start
    WHEN TAG IN ('CREATE DOMAIN', 'ALTER DOMAIN', 'DROP DOMAIN')
    EXECUTE FUNCTION public.gql_guard_private_type();
DO $private_type_targets$
DECLARE
    occupied text := 'z' || repeat('a',62);
    typename text := 'z' || repeat('a',61) || 'b';
    saved text := 'z' || repeat('b',62);
    supplied text := 'z' || repeat('b',61) || 'a';
    stamp oid := to_regtype('public.' || typename)::oid;
    original oid;
    stmt text;
BEGIN
    ASSERT stamp IS NOT NULL;
    stmt := 'CREATE GRAPH /' || occupied || ' ANY';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position) = ARRAY['GC04','GG01']
            FROM gql.flag(stmt));
    PERFORM gql.request(stmt);
    original := to_regclass(occupied || '._graph')::oid;
    ASSERT original IS NOT NULL;
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position) = ARRAY['GC04','GG01']
            FROM gql.flag(stmt,occupied));
    ASSERT NOT EXISTS (SELECT FROM pg_attribute WHERE attrelid = original
        AND attname IN ('graph_type', '_type_declaration') AND NOT attisdropped);
    -- §21.1 GR8. The existing graph type is a separate referent from
    -- the nearby graph name and still occupies its exact public name.
    BEGIN
        PERFORM gql.request('CREATE GRAPH /' || typename || ' ANY');
        RAISE EXCEPTION 'created a graph under a graph type name';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = format('GQL catalog name "%s" already identifies a graph type',typename),SQLERRM;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = typename);
    PERFORM gql.request('SESSION SET VALUE $' || saved || ' = 7');
    -- Equally spelled graph names and parameters occupy distinct namespaces.
    -- Later graph targets and repeated targets must also stay available.
    PERFORM gql.request(format(
        'CREATE GRAPH ./%1$s ANY CREATE GRAPH /`%2$s` ANY ' ||
        'CREATE OR REPLACE GRAPH CURRENT_SCHEMA/%1$s TYPED ANY GRAPH', saved, supplied),
        ARRAY[ROW(supplied, gql.pack_exact_scalar(11::numeric))::gql.parameter]);
    ASSERT (SELECT count(*) = 3 FROM gql.graphs WHERE graph_name IN (occupied, saved, supplied));
    ASSERT (SELECT v = 7 FROM gql.request('RETURN $' || saved || ' AS v') AS q(v numeric));
    ASSERT NOT EXISTS (SELECT FROM pg_attribute
        WHERE attrelid IN (to_regclass(saved || '._graph'), to_regclass(supplied || '._graph'))
        AND attname IN ('graph_type', '_type_declaration') AND NOT attisdropped);
    -- §17.6 SR 5b/6. Even a real graph or type cannot parent graph DDL.
    FOR stmt IN VALUES
        ('CREATE GRAPH /' || occupied || '.child ANY'),
        ('DROP GRAPH ' || occupied || '.' || saved),
        ('CREATE GRAPH ./' || typename || '.child ANY'),
        ('DROP GRAPH HOME_SCHEMA/' || typename || '.' || supplied)
    LOOP
        BEGIN
            PERFORM gql.request(stmt);
            RAISE EXCEPTION 'used an object as a graph schema in %', stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM = 'GQL graph parent must identify the catalog root schema', SQLERRM;
        END;
    END LOOP;
    PERFORM gql.request(format('DROP GRAPH /%s DROP GRAPH ./%s', saved, supplied));
    ASSERT (SELECT count(*) = 1 FROM gql.graphs WHERE graph_name IN (occupied, saved, supplied));
    ASSERT to_regclass(occupied || '._graph')::oid = original;
    ASSERT to_regtype('public.' || typename)::oid = stamp;
    PERFORM gql.request('SESSION CLOSE');
END $private_type_targets$;
ROLLBACK;

-- §21.1 and §12.4 GR 3–4. Exercise the representation of typeCandidate
-- independently of the fresh choice. Explicit GG02 operations here are
-- parsing and lookup controls. GG01 must never bind its private target.
BEGIN;
DO $type_name_image$
DECLARE
    parent text;
    word text;
    spelling text;
    tag text;
    bound oid;
    n integer := 0;
BEGIN
    FOREACH parent IN ARRAY ARRAY['','/','./','CURRENT_SCHEMA/','HOME_SCHEMA/'] LOOP
        FOR word IN
            SELECT 'z' || overlay(repeat(x,62) placing y from pos for 1)
            FROM (VALUES ('a','b'),('b','a')) AS ab(x,y), generate_series(1,62) AS g(pos)
            UNION ALL SELECT 'z' || repeat('a',62)
            UNION ALL SELECT 'z' || repeat('b',62)
        LOOP
            ASSERT octet_length(word)=63;
            -- Every position of the 62-bit suffix, both polarities.
            SELECT string_agg(feature_id,',' ORDER BY character_position)
              INTO tag FROM gql.flag('DROP GRAPH TYPE ' || parent || word);
            ASSERT tag='GG02', coalesce(tag,'missing type flag');
            n := n+1;
        END LOOP;
        word := 'z' || repeat('ab',31);
        spelling := parent || '`' || word || '`';
        PERFORM gql.execute_ddl('CREATE GRAPH TYPE ' || spelling || ' { (:Guard) }');
        bound := to_regtype('public.' || word)::oid;
        ASSERT bound IS NOT NULL;
        BEGIN
            PERFORM gql.request('CREATE GRAPH ' || parent || word || ' ANY');
            RAISE EXCEPTION 'explicit type name was rebound as a graph';
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
        ASSERT to_regtype('public.' || word)::oid = bound;
        PERFORM gql.execute_ddl('DROP GRAPH TYPE ' || parent || word);
        ASSERT to_regtype('public.' || word) IS NULL;
        PERFORM gql.request('CREATE GRAPH ' || spelling || ' ANY DROP GRAPH ' || parent || word);
        ASSERT to_regtype('public.' || word) IS NULL;
    END LOOP;
    ASSERT n=630;
END $type_name_image$;
ROLLBACK;

-- §4.8.2. Exercise re-entry from an executing request and the cleanup
-- of the root context on both normal completion and an exception.
CREATE TEMP SEQUENCE gql_request_probes;
CREATE FUNCTION public.gql_probe_request_stack() RETURNS event_trigger LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        PERFORM FROM gql.request('RETURN TRUE AS ok') AS q(ok boolean);
        RAISE EXCEPTION 'a nested request replaced its caller';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        ASSERT SQLERRM = 'a GQL request is already active in this session', SQLERRM;
    END;
    -- Catching the first error must not clear the outer request's guard.
    BEGIN
        PERFORM gql.request('SESSION CLOSE');
        RAISE EXCEPTION 'a nested request closed the session';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        ASSERT SQLERRM = 'a GQL request is already active in this session', SQLERRM;
    END;
    IF nextval('pg_temp.gql_request_probes') = 2 THEN
        RAISE SQLSTATE 'PZ002' USING MESSAGE = 'abort the second outer request';
    END IF;
END $$;
CREATE EVENT TRIGGER gql_probe_request_stack ON ddl_command_start
    WHEN TAG IN ('CREATE SCHEMA') EXECUTE FUNCTION public.gql_probe_request_stack();
DO $request_stack$
BEGIN
    PERFORM gql.request('SESSION SET VALUE $saved = 7');
    PERFORM gql.request('CREATE GRAPH stack_first ANY');
    ASSERT NOT FOUND;
    ASSERT (SELECT is_called AND last_value = 1 FROM pg_temp.gql_request_probes);
    ASSERT (SELECT v = 7 FROM gql.request('RETURN $saved AS v') AS q(v numeric));
    COMMIT;
    BEGIN
        PERFORM gql.request('CREATE GRAPH stack_failed ANY');
        RAISE EXCEPTION 'the second request did not abort';
    EXCEPTION WHEN SQLSTATE 'PZ002' THEN
        ASSERT SQLERRM = 'abort the second outer request';
    END;
    ASSERT (SELECT last_value = 2 FROM pg_temp.gql_request_probes);
    ASSERT to_regnamespace('stack_failed') IS NULL;
    BEGIN
        PERFORM v FROM gql.request('RETURN $saved + 1 AS v') AS q(v numeric);
        RAISE EXCEPTION 'continued after catalog failure';
    EXCEPTION WHEN SQLSTATE '25P02' THEN
        ASSERT SQLERRM='cannot start a GQL procedure after a failed GQL procedure';
    END;
    ROLLBACK;
    ASSERT (SELECT v = 8 FROM gql.request('RETURN $saved + 1 AS v') AS q(v numeric));
    PERFORM gql.request('CREATE GRAPH stack_last ANY');
    ASSERT (SELECT last_value = 3 FROM pg_temp.gql_request_probes);
    ASSERT (SELECT count(*) = 2 FROM gql.graphs WHERE graph_name IN ('stack_first','stack_last'));
    PERFORM gql.request('SESSION CLOSE');
END $request_stack$;
DROP EVENT TRIGGER gql_probe_request_stack;
DROP FUNCTION public.gql_probe_request_stack();
DROP SEQUENCE pg_temp.gql_request_probes;
DO $$ BEGIN PERFORM gql.request('DROP GRAPH stack_first DROP GRAPH stack_last'); END $$;

-- §4.6.2 D5. A caught execution error survives savepoint recovery.
-- The four conditional catalog paths can finish without changing data.
SET client_min_messages = error;
DO $failure_setup$
BEGIN
    PERFORM gql.request('CREATE GRAPH d5_anchor ANY');
    PERFORM gql.request('CREATE GRAPH TYPE d5_shape { (:Tag) }');
END $failure_setup$;
CREATE FUNCTION public.gql_fail_start() RETURNS event_trigger LANGUAGE plpgsql AS $$
BEGIN
    IF current_setting('d5.failure',true) IN ('40001','40P01') THEN
        RAISE EXCEPTION 'catalog failure' USING ERRCODE=current_setting('d5.failure');
    END IF;
END $$;
CREATE EVENT TRIGGER gql_fail_start ON ddl_command_start WHEN TAG IN ('CREATE SCHEMA')
    EXECUTE FUNCTION public.gql_fail_start();
DO $failed_procedure$
DECLARE
    cause text;
    code text;
    q text;
    blocked boolean;
    xid xid8;
    attempts integer := 0;
BEGIN
    FOREACH cause IN ARRAY ARRAY['22012','40001','40P01','validation','host','ok'] LOOP
        blocked := cause IN ('22012','40001','40P01');
        FOREACH q IN ARRAY ARRAY[
            'CREATE GRAPH IF NOT EXISTS d5_anchor ANY',
            'DROP GRAPH IF EXISTS d5_absent',
            'CREATE GRAPH TYPE IF NOT EXISTS d5_shape { (:Tag) }',
            'DROP GRAPH TYPE IF EXISTS d5_absent_type',
            'CREATE GRAPH d5_after ANY',
            'RETURN TRUE AS v'
        ] LOOP
            xid := pg_current_xact_id();
            code := '00000';
            BEGIN
                CASE cause
                    WHEN '22012' THEN PERFORM FROM gql.request('RETURN 1/0 AS v') t(v numeric);
                    WHEN 'validation' THEN PERFORM FROM gql.request('RETURN missing AS v') t(v boolean);
                    WHEN 'host' THEN PERFORM 1/0;
                    WHEN 'ok' THEN ASSERT (SELECT v FROM gql.request('RETURN TRUE AS v') t(v boolean));
                    ELSE
                        PERFORM set_config('d5.failure',cause,true);
                        PERFORM gql.request('CREATE GRAPH d5_lost ANY');
                END CASE;
            EXCEPTION WHEN OTHERS THEN
                code := SQLSTATE;
                IF cause IN ('40001','40P01') THEN
                    ASSERT SQLERRM='catalog failure',SQLERRM;
                END IF;
            END;
            ASSERT code=CASE cause WHEN 'ok' THEN '00000' WHEN 'validation' THEN '42000'
                                WHEN 'host' THEN '22012' ELSE cause END,code;
            ASSERT to_regnamespace('d5_lost') IS NULL;
            BEGIN
                IF q LIKE 'RETURN %' THEN
                    ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
                ELSE
                    PERFORM gql.request(q);
                END IF;
                ASSERT NOT blocked,q;
            EXCEPTION WHEN SQLSTATE '25P02' THEN
                ASSERT blocked AND SQLERRM='cannot start a GQL procedure after a failed GQL procedure',q;
            END;
            ASSERT (to_regnamespace('d5_after') IS NOT NULL)=(NOT blocked AND q='CREATE GRAPH d5_after ANY'),q;
            ASSERT pg_current_xact_id()=xid;
            ROLLBACK;
            ASSERT pg_current_xact_id()<>xid AND to_regnamespace('d5_after') IS NULL;
            ASSERT (SELECT v FROM gql.request('RETURN TRUE AS v') t(v boolean));
            attempts := attempts+1;
        END LOOP;
    END LOOP;
    ASSERT attempts=36;
END $failed_procedure$;
DROP EVENT TRIGGER gql_fail_start;
DROP FUNCTION public.gql_fail_start();

-- Name resolution and the EXECUTE privilege check still precede
-- execution. A rejected procedure must not run its SESSION CLOSE.
BEGIN;
REVOKE EXECUTE ON FUNCTION gql.execute_ddl(text) FROM PUBLIC;
DO $failed_entry$
BEGIN
    BEGIN
        PERFORM FROM gql.request('RETURN 1/0 AS v') t(v numeric);
        RAISE EXCEPTION 'missing arithmetic error';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    SET LOCAL ROLE gql_ddl_owner;
    BEGIN
        PERFORM gql.request('CREATE GRAPH IF NOT EXISTS d5_anchor ANY');
        RAISE EXCEPTION 'ignored EXECUTE';
    EXCEPTION WHEN insufficient_privilege THEN
        ASSERT SQLERRM LIKE '%execute_ddl%',SQLERRM;
    END;
    RESET ROLE;
    BEGIN
        PERFORM gql.request('DROP GRAPH d5_missing');
        RAISE EXCEPTION 'missing graph accepted';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM LIKE '%d5_missing%',SQLERRM;
    END;
    PERFORM gql.request('SESSION SET VALUE $keep = 7');
    BEGIN
        PERFORM gql.request('CREATE GRAPH IF NOT EXISTS d5_anchor ANY SESSION CLOSE');
        RAISE EXCEPTION 'catalog procedure started';
    EXCEPTION WHEN SQLSTATE '25P02' THEN NULL;
    END;
    BEGIN
        PERFORM gql.request('RETURN TRUE AS v SESSION CLOSE');
        RAISE EXCEPTION 'query started';
    EXCEPTION WHEN SQLSTATE '25P02' THEN NULL;
    END;
    PERFORM gql.execute_ddl('CREATE GRAPH IF NOT EXISTS d5_anchor ANY');
    ASSERT NOT EXISTS (SELECT FROM gql.query('d5_anchor','MATCH (n) RETURN n') t(n gql.typed_node_value));
END $failed_entry$;
ROLLBACK;
DO $failure_cleanup$
BEGIN
    ASSERT (SELECT v=7 FROM gql.request('RETURN $keep AS v') t(v numeric));
    PERFORM gql.request('DROP GRAPH d5_anchor DROP GRAPH TYPE d5_shape SESSION CLOSE');
END $failure_cleanup$;
SET client_min_messages = warning;

-- §§4.7.6 and 4.8.2. Compare the fused path with the same two
-- predicates evaluated independently. The two children reuse m and
-- the grandchildren reuse k. None may shadow the surrounding n.
DO $stack_children$
DECLARE
    q text;
    args gql.parameter[] := ARRAY[ROW('probe',gql.pack_property_scalar(2))::gql.parameter];
    a constant text := 'EXISTS { MATCH (m:B) WHERE m.v=n.v AND EXISTS {
        MATCH (k:C) WHERE k.v=m.v AND k.v=$probe } }';
    b constant text := 'EXISTS { MATCH (m:B) WHERE m.v=n.v AND EXISTS {
        MATCH (k:D) WHERE k.v=m.v } }';
    answer boolean[];
BEGIN
    PERFORM gql.request('CREATE GRAPH child_rows ANY');
    PERFORM gql.request('SESSION SET GRAPH child_rows SESSION SET VALUE $probe=7');
    PERFORM gql.request('INSERT (:A {v:1}),(:A {v:2}),(:A {v:2}),(:A {v:3})');
    PERFORM gql.request('INSERT (:B {v:1}),(:B {v:2}),(:C {v:2}),(:D {v:1})');
    FOREACH q IN ARRAY ARRAY[a,b] LOOP
        SELECT array_agg(hit ORDER BY v) INTO STRICT answer
            FROM gql.request('MATCH (n:A) RETURN CAST(n.v AS INT) AS v,'||q||' AS hit',args)
            AS t(v integer,hit boolean);
        ASSERT answer=CASE WHEN q=a THEN ARRAY[false,true,true,false] ELSE ARRAY[true,false,false,false] END,q;
    END LOOP;
    q := 'MATCH (n:A) RETURN CAST(n.v AS INT) AS v,' || a || ' AS first_hit,' ||
          b || ' AS second_hit,' || a || ' AS again NEXT RETURN v,first_hit,second_hit,again';
    ASSERT (SELECT count(*)=4 AND bool_and(first_hit=(v=2) AND second_hit=(v=1) AND first_hit=again)
        FROM gql.request(q,args) AS t(v integer,first_hit boolean,second_hit boolean,again boolean));
    COMMIT;
    BEGIN
        PERFORM FROM gql.request('MATCH (n:A) RETURN EXISTS { MATCH (m:B) WHERE
            m.v=n.v AND EXISTS { MATCH (k:C) WHERE k.v=m.v AND 1/0=1 } } AS bad',args) AS t(hit boolean);
        RAISE EXCEPTION 'nested execution failed to propagate an exception';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    FOREACH q IN ARRAY ARRAY['m','k'] LOOP
        BEGIN
            PERFORM FROM gql.request('MATCH (n:A) RETURN '||a||' AS hit,'||q||' IS NULL AS leaked',args)
                AS t(hit boolean,leaked boolean);
            RAISE EXCEPTION 'a child reference escaped its scope';
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT count(*)=4 AND NOT bool_or(hit)
        FROM gql.request('MATCH (n:A) RETURN '||a||' AS hit') AS t(hit boolean));
    ASSERT (SELECT value_seen=7 AND graph_seen='"child_rows"'
        FROM gql.request('RETURN $probe AS value_seen, CURRENT_GRAPH AS graph_seen')
        AS t(value_seen numeric,graph_seen jsonb));
    PERFORM gql.request('SESSION CLOSE');
    PERFORM gql.execute_ddl('DROP GRAPH child_rows');
END $stack_children$;
SELECT 'request stack entry and cleanup checked';

BEGIN;
SET LOCAL TIME ZONE 'Asia/Tokyo';
DO $session_start$ BEGIN
    ASSERT gql.session_time_zone_displacement() IS NULL;
    PERFORM FROM gql.query(NULL, 'RETURN TRUE') AS t(hit jsonb);
    ASSERT gql.session_time_zone_displacement() IS NULL, 'direct SQL does not start a GQL session';
    PERFORM FROM gql.request('RETURN TRUE AS hit') AS t(hit boolean);
    ASSERT gql.session_time_zone_displacement() IS NOT DISTINCT FROM '+00:00',
        'GQL initializes UTC independently of the SQL time zone';
END $session_start$;
SET LOCAL ROLE gql_ddl_writer;
SET LOCAL TIME ZONE 'America/New_York';
DO $$ BEGIN
    ASSERT gql.session_time_zone_displacement() IS NOT DISTINCT FROM '+00:00',
        'the SQL effective role and time zone do not change the GQL session displacement';
END $$;
RESET ROLE;
SET LOCAL SESSION AUTHORIZATION gql_ddl_owner;
DO $session_validation$ BEGIN
    ASSERT gql.session_time_zone_displacement() IS NULL,
        'a different SQL principal does not see the previous session context';
    BEGIN
        PERFORM gql.request('RETURN');
        RAISE EXCEPTION 'a malformed RETURN was accepted';
    EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000';
    END;
    ASSERT gql.session_time_zone_displacement() IS NOT DISTINCT FROM '+00:00',
        'a submitted request initializes session context before syntax checks';
    PERFORM gql.request('SESSION CLOSE');
    ASSERT gql.session_time_zone_displacement() IS NULL;
END $session_validation$;
ROLLBACK;

BEGIN;
DO $$
DECLARE
    empty_graph text := 'CREATE GRAPH ddl_flagger_empty GRAPH {}';
    nonempty_graph text := 'CREATE GRAPH ddl_flagger_core GRAPH { (:Tag) }';
    empty_type text := 'CREATE GRAPH TYPE ddl_flagger_empty_type AS {}';
    pattern_aliases constant text := $gql$CREATE GRAPH "型" GRAPH {
        NODE TYPE "Supplier" :`A` {"key" STRING} AS `source`,
        ("destination":B), ("source")-[:`E`]->(`destination`)
    }$gql$;
    phrase_references constant text := $gql$CREATE GRAPH TYPE ddl_flagger_alias_type AS {
        NODE :A AS src, NODE :B AS dst,
        DIRECTED EDGE TYPE Link :E CONNECTING ("src" TO `dst`)
    }$gql$;
BEGIN
    PERFORM gql.request(empty_graph);
    ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl_flagger_empty');
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id)
                = ARRAY['GC04', 'GG02', 'GG03', 'PGGQL_EMPTY_GRAPH_TYPE']
                AND max(character_position) FILTER (WHERE feature_id = 'PGGQL_EMPTY_GRAPH_TYPE')
                    = strpos(empty_graph, '{')
            FROM gql.flag(empty_graph)), 'an empty inline graph type flags its opening brace';

    PERFORM gql.request(nonempty_graph);
    ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl_flagger_core');
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id)
                = ARRAY['GC04', 'GG02', 'GG03', 'GG22'] FROM gql.flag(nonempty_graph)),
        'a standard inline graph type reports only its ISO features';

    PERFORM gql.request(empty_type);
    ASSERT to_regtype('public.ddl_flagger_empty_type') IS NOT NULL;
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id)
                = ARRAY['GG02', 'PGGQL_EMPTY_GRAPH_TYPE']
                AND max(character_position) FILTER (WHERE feature_id = 'PGGQL_EMPTY_GRAPH_TYPE')
                    = strpos(empty_type, '{')
            FROM gql.flag(empty_type)), 'an empty named graph type flags its opening brace';

    PERFORM gql.request(pattern_aliases);
    ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name = '型');
    ASSERT ARRAY(SELECT character_position FROM gql.flag(pattern_aliases)
                 WHERE feature_id = 'PGGQL_DELIMITED_NODE_TYPE_ALIAS' ORDER BY character_position)
        = ARRAY[strpos(pattern_aliases, '`source`'), strpos(pattern_aliases, '"destination"'),
                strpos(pattern_aliases, '"source"'), strpos(pattern_aliases, '`destination`')],
        'node type patterns and phrases flag each local alias declaration or reference';
    ASSERT ARRAY(SELECT character_position FROM gql.flag(phrase_references)
                 WHERE feature_id = 'PGGQL_DELIMITED_NODE_TYPE_ALIAS' ORDER BY character_position)
        = ARRAY[strpos(phrase_references, '"src"'), strpos(phrase_references, '`dst`')],
        'edge type phrases flag delimited alias references, not bare declarations';
    ASSERT ARRAY(SELECT feature_id FROM gql.flag($gql$CREATE GRAPH "型" GRAPH {
        NODE TYPE "Supplier" :`A` {"key" STRING} AS src, (dst:B), (src)-[:`E`]->(dst)
    }$gql$) ORDER BY character_position, feature_id) = ARRAY['GC04', 'GG02', 'GG03', 'GG20', 'GG22', 'GG22', 'GG22'],
        'bare aliases and delimited names still report only the applicable ISO features';
END $$;
ROLLBACK;

-- §4.9.2 D5 and §4.4.4. A policy can catch a SQL reference error.
-- The subsequent GQL property read still owns its own exception.
SET SESSION AUTHORIZATION gql_ddl_owner;
DO $$ BEGIN PERFORM gql.request('CREATE GRAPH read_source ANY'); END $$;
CREATE FUNCTION read_source.origin_check() RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE
    detail text;
    ctx text;
BEGIN
    PERFORM gql.pack_node_reference('absent_origin_graph','999');
    RAISE EXCEPTION 'unexpected SQL reference';
EXCEPTION WHEN SQLSTATE '42000' THEN
    GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL, ctx=PG_EXCEPTION_CONTEXT;
    ASSERT SQLERRM='no GQL element is visible for this reference';
    ASSERT detail='Status: error: syntax error or access rule violation';
    ASSERT position('GQL request exception' IN ctx)=0,ctx;
    RETURN false;
END $$;
DO $reference_origin$
DECLARE
    args gql.parameter[];
    q text;
    stage integer;
    detail text;
    ctx text;
BEGIN
    PERFORM gql.request('SESSION SET GRAPH read_source');
    PERFORM gql.request('INSERT (:Src {x:1})-[:Has {x:2}]->(:Dst)');
    SELECT ARRAY[ROW('n',gql.pack_node_reference('read_source',n.id))::gql.parameter,
                 ROW('e',gql.pack_edge_reference('read_source',e.id))::gql.parameter]
        INTO STRICT args FROM read_source.nodes n, read_source.edges e WHERE 'Src'=ANY(n.labels);
    FOR stage IN 1..4 LOOP
        CASE stage
        WHEN 2 THEN
            ALTER TABLE read_source.nodes ENABLE ROW LEVEL SECURITY;
            ALTER TABLE read_source.nodes FORCE ROW LEVEL SECURITY;
            CREATE POLICY hide_source ON read_source.nodes USING (read_source.origin_check());
        WHEN 3 THEN
            ALTER TABLE read_source.nodes DISABLE ROW LEVEL SECURITY;
        WHEN 4 THEN
            DELETE FROM read_source.edges;
            DELETE FROM read_source.nodes;
        ELSE NULL;
        END CASE;
        COMMIT;
        FOREACH q IN ARRAY ARRAY['RETURN $n.x AS v','RETURN $e.x AS v'] LOOP
            BEGIN
                ASSERT (SELECT gql._property_scalar_numeric(v,true)=CASE WHEN q LIKE '%$n.x%' THEN 1 ELSE 2 END
                        FROM gql.request(q,args) AS t(v gql.property_scalar));
                ASSERT stage IN (1,3),q;
            EXCEPTION WHEN SQLSTATE '42000' OR SQLSTATE '22G11' THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL,ctx=PG_EXCEPTION_CONTEXT;
                ASSERT stage IN (2,4) AND SQLSTATE=CASE WHEN stage=2 THEN '42000' ELSE '22G11' END,q;
                ASSERT detail=CASE WHEN stage=2 THEN 'Status: error: syntax error or access rule violation'
                              ELSE 'Status: error: data exception - reference value, referent deleted' END,detail;
                ASSERT split_part(ctx,E'\n',1)='GQL request exception '||SQLSTATE,ctx;
            END;
            IF stage IN (2,4) THEN
                ROLLBACK;
            END IF;
        END LOOP;
    END LOOP;
    ASSERT (SELECT v FROM gql.request('RETURN TRUE AS v') AS t(v boolean));
    -- Rolling back the SQL transaction does not close the GQL session.
    PERFORM gql.request('SESSION CLOSE');
    DROP POLICY hide_source ON read_source.nodes;
    DROP FUNCTION read_source.origin_check();
    PERFORM gql.execute_ddl('DROP GRAPH read_source');
END $reference_origin$;
RESET SESSION AUTHORIZATION;

ALTER ROLE gql_ddl_owner SET pg_gql.home_graph TO 'ddl_request_home';
SET SESSION AUTHORIZATION gql_ddl_owner;
SET pg_gql.typed_open_graphs TO off;
DO $element_lifetime$
DECLARE
    state text;
    detail text;
    statement text;
    node gql.graphid;
    edge gql.graphid;
    node_incarnation uuid;
    edge_incarnation uuid;
    refs gql.parameter[];
    matched_node gql.node_reference;
    matched_edge gql.edge_reference;
BEGIN
    ASSERT (SELECT count(*) = 0 FROM (SELECT gql.request(
        '/* catalog request */ CREATE GRAPH HOME_SCHEMA/ddl_request_home ANY
         CREATE GRAPH ddl_request_temp ANY
         DROP GRAPH /ddl_request_temp')) AS result),
        'a catalog program succeeds without returning any result rows';
    ASSERT gql._graph_storage_version('ddl_request_home') = 'native-typed-v3',
        'catalog requests create lossless open graphs with the SQL compatibility setting off';
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl_request_temp');
    COMMIT;
    BEGIN
        PERFORM gql.request('RETURN 1 / 0 AS bad LIMIT 0 SESSION CLOSE');
        RAISE EXCEPTION 'a terminal close skipped evaluation of the preceding RETURN';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    BEGIN
        PERFORM gql.request('SESSION CLOSE RETURN 1 AS extra');
        RAISE EXCEPTION 'SESSION CLOSE was accepted before another statement';
    EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000';
    END;
    BEGIN
        PERFORM FROM gql.request('SESSION CLOSE') AS t(ignored integer);
        RAISE EXCEPTION 'SESSION CLOSE accepted a relational result descriptor';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.request('MATCH (n) RETURN n') AS t(n gql.node_value);
        RAISE EXCEPTION 'catalog creation or a failed close changed the pinned home graph';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
        ASSERT state = '42000' AND detail = 'Status: error: syntax error or access rule violation',
            state || ': ' || detail;
    END;
    FOR statement IN VALUES ('CREATE GRAPH ddl_request_temp ANY CREATE GRAPH ddl_request_home ANY'),
                            ('CREATE GRAPH ddl_request_temp ANY DROP GRAPH /ddl_request_missing')
    LOOP
        BEGIN
            PERFORM gql.request(statement);
            RAISE EXCEPTION 'a catalog request accepted a duplicate create or absent drop: %', statement;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
            ASSERT state = '42000' AND detail = 'Status: error: syntax error or access rule violation',
                state || ': ' || detail;
        END;
        ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl_request_temp'),
            'a failed catalog request rolls back earlier clauses';
        BEGIN
            PERFORM gql.execute_ddl(statement);
            RAISE EXCEPTION 'a direct command accepted a duplicate create or absent drop: %', statement;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
            ASSERT state = '42000' AND detail = '', state || ': ' || detail;
        END;
    END LOOP;
    FOR statement IN VALUES ('DROP GRAPH'),
                            ('CREATE GRAPH `' || repeat('``', 128) || '` ANY'),
                            ('CREATE GRAPH ddl_request_bad )'),
                            ('DROP GRAPH ?'),
                            ('CREATE GRAPH ddl_request_bad ANY ?'),
                            ('DROP GRAPH ~'),
                            ('CREATE GRAPH ddl_request_bad ANY ~'),
                            ('CREATE GRAPH ddl_request_bad ANY )'),
                            ('CREATE GRAPH ddl_request_bad ANY stray'),
                            ('CREATE GRAPH ddl_request_bad ANY AS'),
                            ('CREATE GRAPH ddl_request_bad ANY AS COPY'),
                            ('CREATE GRAPH ddl_request_bad ANY AS COPY OF'),
                            ('CREATE GRAPH ddl_request_bad ANY AS COPY OF SESSION CLOSE'),
                            ('CREATE GRAPH ddl_request_bad ANY; COMMIT'),
                            ('CREATE GRAPH ddl_request_bad ANY COMMIT extra'),
                            ('CREATE GRAPH ddl_request_bad ANY ROLLBACK; SESSION CLOSE'),
                            ('CREATE GRAPH ddl_request_bad ANY COMMIT SESSION CLOSE DROP GRAPH ddl_request_home'),
                            ('DROP GRAPH ddl_request_temp NEXT'),
                            ('DROP GRAPH ddl_request_temp NEXT SESSION CLOSE'),
                            ('DROP GRAPH ddl_request_temp NEXT YIELD'),
                            ('DROP GRAPH ddl_request_temp NEXT RETURN TRUE AS ok'),
                            ('DROP GRAPH ddl_request_temp NEXT CREATE GRAPH ddl_request_bad ANY'),
                            ('CREATE GRAPH /absent_schema/ddl_request_bad ANY'),
                            ('CREATE GRAPH /absent_schema/ddl_request_bad ANY SESSION CLOSE'),
                            ('CREATE GRAPH /absent_parent.ddl_request_bad ::ANY PROPERTY GRAPH'),
                            ('CREATE GRAPH ddl_request_bad /some_type SESSION'),
                            ('CREATE GRAPH ddl_request_bad ./some_type SESSION CLOSE DROP GRAPH ddl_request_home'),
                            ('DROP GRAPH /absent_schema/ddl_request_temp'),
                            ('DROP PROPERTY GRAPH IF EXISTS /absent_schema/ddl_request_temp'),
                            ('DROP GRAPH IF EXISTS ddl_request_missing stray'),
                            ('DROP GRAPH ddl_request_temp AS COPY OF ddl_request_home'),
                            ('DROP GRAPH ddl_request_temp ;;'),
                            ('DROP GRAPH ddl_request_temp SESSION CLOSE DROP GRAPH ddl_request_home')
    LOOP
        BEGIN
            PERFORM gql.request('CREATE GRAPH ddl_request_temp ANY ' || statement);
            RAISE EXCEPTION 'a malformed catalog request was accepted';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
            ASSERT state = '42000' AND detail = 'Status: error: syntax error or access rule violation',
                state || ': ' || detail;
        END;
        ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl_request_temp'),
            'a later syntax error prevents any catalog clause from running';
    END LOOP;
    BEGIN
        PERFORM gql.execute_ddl('DROP GRAPH');
        RAISE EXCEPTION 'a malformed direct catalog command was accepted';
    EXCEPTION WHEN syntax_error THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = '', detail;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH ddl_request_bad ANY )');
        RAISE EXCEPTION 'a malformed direct catalog command was accepted';
    EXCEPTION WHEN feature_not_supported THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = '', detail;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH ddl_request_bad ANY stray');
        RAISE EXCEPTION 'a direct command accepted an extra catalog token';
    EXCEPTION WHEN feature_not_supported THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = '', detail;
    END;
    BEGIN
        PERFORM gql.execute_ddl('DROP GRAPH /absent_schema/ddl_request_temp');
        RAISE EXCEPTION 'a direct command accepted a non-root graph parent';
    EXCEPTION WHEN feature_not_supported THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = '', detail;
    END;
    FOR statement IN VALUES ('CREATE GRAPH ddl_request_bad ./some_type'),
                            ('CREATE GRAPH ddl_request_bad /some_type SESSION CLOSE'),
                            ('CREATE GRAPH ddl_request_bad ./some_type /* separator */ SESSION CLOSE;'),
                            ('CREATE GRAPH ddl_request_bad ANY AS COPY OF ddl_request_home SESSION CLOSE'),
                            ('CREATE GRAPH ddl_request_bad { NODE A (:A), (A)~[:E]~(A) }'),
                            ('CREATE GRAPH ddl_request_bad ANY COMMIT'),
                            ('CREATE GRAPH ddl_request_bad ANY ROLLBACK /* tail */ SESSION CLOSE;'),
                            ('CREATE GRAPH ddl_request_bad ANY CALL () { DROP GRAPH ddl_request_home }')
    LOOP
        BEGIN
            PERFORM gql.request('CREATE GRAPH ddl_request_temp ANY ' || statement);
            RAISE EXCEPTION 'a request accepted an unsupported catalog form';
        EXCEPTION WHEN feature_not_supported THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = '', detail;
        END;
        ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl_request_temp'),
            'an unsupported suffix prevents any catalog clause from running';
    END LOOP;
    BEGIN
        PERFORM FROM gql.request('DROP GRAPH ddl_request_home') AS t(ignored integer);
        RAISE EXCEPTION 'a catalog request accepted a relational result descriptor';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl_request_home'),
        'an invalid SQL result context cannot modify the catalog';

    PERFORM gql.execute_ddl('CREATE GRAPH ddl_request_temp ANY');
    ASSERT gql._graph_storage_version('ddl_request_temp') = 'native-v2',
        'direct catalog DDL still uses JSONB with the compatibility setting off';
    PERFORM gql.request('CREATE OR REPLACE GRAPH ddl_request_temp TYPED ANY PROPERTY GRAPH');
    ASSERT gql._graph_storage_version('ddl_request_temp') = 'native-typed-v3',
        'replacement through a catalog request creates a lossless open graph too';

    DECLARE
        prefix text := 'CREATE PROPERTY GRAPH ./ddl_request_large :: ANY PROPERTY GRAPH /*';
        suffix text := '*/ DROP PROPERTY GRAPH HOME_SCHEMA/ddl_request_large';
        padded text := prefix || repeat('x', 2097152 - octet_length(prefix || suffix));
    BEGIN
        statement := padded || suffix;
        ASSERT (SELECT array_agg(feature_id ORDER BY character_position) = ARRAY['GC04', 'GG01', 'GC04']
                FROM gql.flag(statement));
        PERFORM gql.request(statement);
        ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl_request_large');
        BEGIN
            PERFORM gql.request(statement || ' ');
            RAISE EXCEPTION 'a catalog request exceeded the 2 MiB request limit';
        EXCEPTION WHEN program_limit_exceeded THEN NULL;
        END;
        BEGIN
            PERFORM gql.execute_ddl(statement);
            RAISE EXCEPTION 'direct catalog DDL no longer enforces its 64 KiB limit';
        EXCEPTION WHEN program_limit_exceeded THEN NULL;
        END;
        BEGIN
            PERFORM gql.request(prefix || repeat('x', 65536) || '*/ DROP GRAPH /ddl_request_missing');
            RAISE EXCEPTION 'a large catalog request accepted a missing graph';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
        END;
        ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl_request_large');
    END;

    ASSERT NOT EXISTS (SELECT FROM (SELECT gql.request('/* close */ SESSION CLOSE')) AS result);
    ASSERT gql.session_time_zone_displacement() IS NULL;
    DECLARE
        input_keys text;
        result_keys text;
    BEGIN
        SELECT string_agg(i::text, ', ' ORDER BY i), string_agg('hit', ', ')
        INTO input_keys, result_keys FROM generate_series(1, 65) AS i;
        FOREACH statement IN ARRAY ARRAY[
            'ORDER BY ' || input_keys || ' RETURN TRUE AS hit',
            'RETURN TRUE AS hit ORDER BY ' || result_keys,
            'RETURN EXISTS { RETURN TRUE AS hit ORDER BY ' || result_keys || ' } AS hit'
        ]
        LOOP
            ASSERT NOT EXISTS (SELECT FROM gql.flag(statement)), statement;
            ASSERT (SELECT hit FROM gql.request(statement) AS t(hit boolean)), statement;
        END LOOP;
        statement := 'OPTIONAL MATCH (:Nonexistent) ORDER BY 1 ORDER BY 2 RETURN TRUE AS hit';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(statement)), statement;
        ASSERT (SELECT hit FROM gql.request(statement) AS t(hit boolean)),
            'successive input sorts can precede a fixed read result';
        statement := 'OPTIONAL MATCH (:Nonexistent) ORDER BY 1 ORDER BY 2 ' ||
            'OPTIONAL MATCH (:Nonexistent) RETURN TRUE AS hit';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(statement))
            AND (SELECT hit FROM gql.request(statement) AS t(hit boolean)),
            'successive input sorts can precede another simple OPTIONAL MATCH';
        FOR statement IN VALUES
            ('MATCH () ORDER BY 1 ORDER BY 2'),
            ('{ MATCH () ORDER BY 1 ORDER BY 2 }'),
            ('MATCH (n)' || repeat(' ORDER BY n', 65) || ';'),
            ('OPTIONAL MATCH (:Nonexistent) ORDER BY 1 ORDER BY 2 ] RETURN TRUE AS hit'),
            ('RETURN EXISTS { MATCH () ORDER BY 1 ORDER BY 2 ) RETURN TRUE AS witness } AS hit'),
            ('MATCH () ORDER BY 1 ORDER BY 2 stray RETURN TRUE AS hit'),
            ('MATCH (n)' || repeat(' ORDER BY n', 65) || ' stray RETURN TRUE AS hit'),
            ('MATCH () ORDER BY 1 ORDER BY 2 { RETURN TRUE AS hit }'),
            ('MATCH () ORDER BY 1 ORDER BY 2 USE CURRENT_GRAPH RETURN TRUE AS hit'),
            ('MATCH () ORDER BY 1 ORDER BY 2 NEXT RETURN TRUE AS hit'),
            ('MATCH () ORDER BY 1 ORDER BY 2 SESSION CLOSE'),
            ('RETURN EXISTS { MATCH () ORDER BY 1 ORDER BY 2 INSERT (:Probe) RETURN TRUE AS witness } AS hit')
        LOOP
            BEGIN
                PERFORM FROM gql.request(statement) AS t(hit boolean);
                RAISE EXCEPTION 'a fixed read accepted an invalid continuation after input paging: %', statement;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT detail = 'Status: error: syntax error or access rule violation', statement;
            END;
        END LOOP;
        BEGIN
            PERFORM FROM gql.query(NULL, 'RETURN TRUE AS hit ORDER BY ' || result_keys) AS t(hit boolean);
            RAISE EXCEPTION 'a direct query accepted more than 64 sort keys';
        EXCEPTION WHEN program_limit_exceeded THEN
            ASSERT SQLERRM = 'too many GQL sort keys', SQLERRM;
        END;
        SELECT 'ORDER BY ' || string_agg(i::text, ', ' ORDER BY i)
        INTO input_keys FROM generate_series(1, 5200) AS i;
        ASSERT (SELECT hit FROM gql.request(input_keys || ' RETURN TRUE AS hit') AS t(hit boolean)),
            'a unit sort exceeds both the SQL target-list and legacy plan-argument limits';
        BEGIN
            PERFORM FROM gql.request(input_keys || ', 1 / 0 RETURN TRUE AS hit') AS t(hit boolean);
            RAISE EXCEPTION 'a wide unit-table sort ignored its final key';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
        END;
        ROLLBACK;
    END;
    DECLARE
        projections text;
        patterns text;
        definitions text;
        rows bigint;
    BEGIN
        SELECT string_agg(format('%s AS c%s', i, i), ', ' ORDER BY i),
               string_agg(format('(n%s)', i), ', ' ORDER BY i),
               string_agg(format('c%s numeric', i), ', ' ORDER BY i)
        INTO projections, patterns, definitions FROM generate_series(1, 64) AS i;
        EXECUTE format('SELECT count(*) FROM gql.request($1) AS t(%s) WHERE c1 = 1 AND c64 = 64', definitions)
            INTO rows USING 'RETURN ' || projections;
        ASSERT rows = 1, 'a 64-field RETURN preserves its first and last fields';

        statement := 'RETURN ' || projections || ', 65 AS c65';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(statement));
        ASSERT NOT EXISTS (SELECT FROM gql.flag(statement,'ddl_request_home'));
        EXECUTE format('SELECT count(*) FROM gql.request($1) AS t(%s,c65 numeric) WHERE c1=1 AND c65=65',definitions)
            INTO rows USING statement;
        ASSERT rows = 1;
        BEGIN
            PERFORM FROM gql.request(statement) AS t(hit boolean);
            RAISE EXCEPTION 'accepted the wrong SQL receiver width';
        EXCEPTION WHEN datatype_mismatch THEN
            ASSERT SQLERRM = 'GQL result column count does not match RETURN', SQLERRM;
        END;
        BEGIN
            EXECUTE format('SELECT * FROM gql.request($1) AS t(bad numeric,%s)',definitions)
                USING 'RETURN 1 / 0 AS bad, ' || projections;
            RAISE EXCEPTION 'failed to evaluate the 65-field projection';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
        END;
        ROLLBACK;
        FOR statement IN VALUES
            ('RETURN 1 / 0 AS bad, ' || projections),
            ('MATCH ' || patterns || ', (n65) RETURN *')
        LOOP
            ASSERT (SELECT hit FROM gql.request('RETURN CASE WHEN FALSE THEN EXISTS { ' || statement ||
                ' } ELSE TRUE END AS hit') AS t(hit boolean)), statement;
        END LOOP;
        BEGIN
            PERFORM FROM gql.request('RETURN 1 / 0 AS bad, ' || projections || ', TRUE AS "c1"') AS t(hit boolean);
            RAISE EXCEPTION 'missed a duplicate alias after column 64';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM = 'duplicate GQL RETURN alias "c1"'
                AND detail = 'Status: error: syntax error or access rule violation', SQLERRM;
        END;
        BEGIN
            PERFORM FROM gql.query(NULL, 'RETURN ' || projections || ', 65 AS c65') AS t(hit boolean);
            RAISE EXCEPTION 'a direct query accepted a 65-field result record';
        EXCEPTION WHEN program_limit_exceeded THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM = 'too many GQL result columns' AND detail = '', SQLERRM;
        END;

        SELECT string_agg('CASE WHEN TRUE THEN ' || repeat('1 + ', 6)
                          || format('%s ELSE 0 END AS c%s', i, i), ', ' ORDER BY i)
        INTO projections FROM generate_series(1, 64) AS i;
        statement := 'RETURN ' || projections;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(statement));
        EXECUTE format('SELECT count(*) FROM gql.request($1) AS t(%s) WHERE c1 = 7 AND c64 = 70', definitions)
            INTO rows USING statement;
        ASSERT rows = 1, '64 independent RETURN expressions may collectively exceed 512 scalar terms';
        ASSERT (SELECT hit FROM gql.request('RETURN EXISTS { ' || statement || ' } AS hit') AS t(hit boolean)),
            'a nested RETURN has the same per-item budget';
        ASSERT (SELECT v = 256 AND other = 1 FROM gql.request(
            'RETURN ' || repeat('1 + ', 255) || '+1 AS v, 1 AS other')
            AS t(v numeric, other numeric)), 'one item at the term limit leaves room for the next';
        EXECUTE format('SELECT count(*) FROM gql.request($1) AS t(%s,c65 numeric) WHERE c64=70 AND c65=65',definitions)
            INTO rows USING statement || ', 65 AS c65';
        ASSERT rows = 1, 'per-item term budgets also apply beyond the direct API width';
        BEGIN
            PERFORM FROM gql.query(NULL, statement) AS t(hit boolean);
            RAISE EXCEPTION 'a direct query no longer enforces the shared result term limit';
        EXCEPTION WHEN program_limit_exceeded THEN
            ASSERT SQLERRM = 'too many GQL scalar expression terms', SQLERRM;
        END;

        SELECT string_agg(format('COUNT(*) + COUNT(*) + COUNT(*) + COUNT(*) AS c%s', i), ', ' ORDER BY i)
        INTO projections FROM generate_series(1, 64) AS i;
        EXECUTE format('SELECT count(*) FROM gql.request($1) AS t(%s) WHERE c1 = 4 AND c64 = 4', definitions)
            INTO rows USING 'RETURN ' || projections;
        ASSERT rows = 1, 'COUNT(*) on a unit table needs no staged operand column';
    END;
    INSERT INTO ddl_request_home._ids (kind) VALUES ('n') RETURNING id INTO node;
    INSERT INTO ddl_request_home.nodes (id) VALUES (node) RETURNING _incarnation INTO node_incarnation;
    INSERT INTO ddl_request_home._ids (kind) VALUES ('e') RETURNING id INTO edge;
    INSERT INTO ddl_request_home.edges (id, source, target, label, directed)
        VALUES (edge, node, node, 'LOOP', false) RETURNING _incarnation INTO edge_incarnation;
    DECLARE
        step constant text := '-[e:`LOOP`]-(n)';
        path text := '(n)' || repeat(step, 128);
        jit_setting constant text := current_setting('jit');
    BEGIN
        statement := 'MATCH ' || path || ' RETURN COUNT(*) AS hits';
        ASSERT (SELECT hits = 1 FROM gql.request(statement) AS t(hits bigint)),
            'one fixed path still works at the previous width boundary';
        ASSERT current_setting('jit') = jit_setting, 'a successful wide plan leaves the caller JIT setting unchanged';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement))
            = ARRAY['GA04@1'], 'a wide named heading requires only record-table mixing';
        ASSERT (SELECT present AND NOT absent FROM gql.request(
            'MATCH (n) RETURN EXISTS { (n)' || repeat(step, 65) || ' } AS present, ' ||
            'EXISTS { (n)' || repeat(step, 64) || '-[e:Missing]-(n) } AS absent')
            AS t(present boolean, absent boolean)), 'correlated EXISTS still qualifies the last edge';
        ASSERT (SELECT hits = 1 FROM gql.request('MATCH ' || path || step || ' RETURN COUNT(*) AS hits')
            AS t(hits bigint)), 'a longer fixed path preserves repeated edge identity';
        ASSERT (SELECT hit FROM gql.request('MATCH (n) RETURN EXISTS { ' || path || step || ' } AS hit')
            AS t(hit boolean)), 'a longer correlated body preserves the inherited identity';
        SELECT string_agg(format('MATCH (v%s) ', i), '' ORDER BY i)
        INTO statement FROM generate_series(1, 192) AS i;
        statement := statement || 'RETURN v1 IS NOT NULL AND v192 IS NOT NULL AS hit';
        ASSERT (SELECT count(*) = 1 AND bool_and(hit) FROM gql.request(statement) AS t(hit boolean)),
            'more than 128 consecutive clauses preserve distinct bindings and the bag';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)
                     ORDER BY character_position)
            = ARRAY(SELECT 'GA04@' || strpos(statement,format('MATCH (v%s)',i))
                    FROM generate_series(1,192) AS i),
            'each distinct MATCH heading differs from its incoming record';
        ASSERT (SELECT hit FROM gql.request('MATCH (v1) RETURN EXISTS { ' || statement || ' } AS hit')
            AS t(hit boolean)), 'a long correlated chain preserves its outer match';
        ASSERT (SELECT hit FROM gql.request('MATCH (n) OPTIONAL MATCH p = (n:Missing)' ||
            repeat(step, 129) || ' MATCH (other) RETURN n IS NOT NULL AND e IS NULL ' ||
            'AND PATH_LENGTH(p) IS NULL AS hit') AS t(hit boolean)),
            'a wide optional stage preserves earlier bindings and a missing path through another MATCH';
        BEGIN
            PERFORM FROM gql.query('ddl_request_home',
                'MATCH (n)' || repeat(step, 65) || ' RETURN COUNT(*) AS hits') AS t(hits bigint);
            RAISE EXCEPTION 'a direct query no longer applies its original fixed path limit';
        EXCEPTION WHEN program_limit_exceeded THEN
            ASSERT SQLERRM = 'GQL path exceeds 64 written edge terms', SQLERRM;
        END;

        UPDATE ddl_request_home.edges SET directed = true WHERE id = edge;
        COMMIT;
        SELECT '(n0)' || string_agg(CASE WHEN i = 65 THEN ', (n64)' ELSE '' END ||
                                  format('-[:`LOOP`]->(n%s)', i), '' ORDER BY i)
        INTO path FROM generate_series(1, 128) AS i;
        statement := 'MATCH ' || path || ' RETURN COUNT(*) AS hits';
        ASSERT (SELECT hits = 1 FROM gql.request(statement) AS t(hits bigint)),
            'two fixed paths in one MATCH still share bindings at the previous width boundary';
        BEGIN
            PERFORM FROM gql.request('MATCH (n0) MATCH ' || replace(path, ', (n64)', '') || '-[]->(afterlast)' ||
                ' WHERE 1 / 0 > 0 MATCH (:Missing) RETURN TRUE AS hit') AS t(hit boolean);
            RAISE EXCEPTION 'a later empty MATCH bypassed the wide candidate predicate';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
        END;
        ROLLBACK;
        ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (n0) MATCH ' || replace(path, ', (n64)', '') ||
            '-[:Missing]->(afterlast) WHERE 1 / 0 > 0 RETURN TRUE AS hit') AS t(hit boolean)),
            'an empty wide structural candidate table does not evaluate its scalar predicate';
        SELECT '(n0)' || string_agg(format('-[]->(n%s)', i), '' ORDER BY i)
        INTO path FROM generate_series(1, 850) AS i;
        ASSERT (SELECT hits = 1 FROM gql.request('MATCH ' || path ||
            ' WHERE n850 IS NOT NULL RETURN COUNT(*) AS hits') AS t(hits bigint)),
            '1,701 bindings fit in the compact candidate and qualification rows';
        SELECT string_agg(format('(w%s)', i), ', ' ORDER BY i)
        INTO path FROM generate_series(1, 3500) AS i;
        ASSERT (SELECT count(*) = 1 AND bool_and(hit) FROM gql.request('MATCH ' || path ||
            ' WHERE w3500 IS NOT NULL RETURN w1 IS NOT NULL AS hit') AS t(hit boolean)),
            'disconnected bindings use bounded join search within each candidate batch';
        SELECT string_agg(format('(probe%s)', i), ', ' ORDER BY i)
        INTO path FROM generate_series(1, 126) AS i;
        BEGIN
            PERFORM FROM gql.request('MATCH (n0) MATCH ' || path ||
                ' WHERE 1 / 0 > 0 MATCH (:Missing) RETURN TRUE AS hit') AS t(hit boolean);
            RAISE EXCEPTION 'a later empty MATCH bypassed the wide node-only candidate predicate';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
        END;
        ASSERT current_setting('jit') = jit_setting, 'wide internal plans leave the caller JIT setting unchanged';
        ROLLBACK;
        UPDATE ddl_request_home.edges SET directed = false WHERE id = edge;

        statement := '';
        FOR layer IN 1..5 LOOP
            SELECT string_agg(format('(w%s_%s)', layer, i), ', ' ORDER BY i)
            INTO path FROM generate_series(1, CASE WHEN layer = 5 THEN 113 ELSE 110 END) AS i;
            statement := statement || 'MATCH ' || path ||
                CASE WHEN layer = 1 THEN ' RETURN EXISTS { '
                     WHEN layer < 5 THEN ' WHERE EXISTS { '
                     ELSE ' WHERE w1_1 = w5_113 RETURN TRUE AS hit' END;
        END LOOP;
        statement := statement || repeat(' } RETURN TRUE AS hit', 3) || ' } AS hit';
        ASSERT (SELECT hit FROM gql.request(statement) AS t(hit boolean)),
            'nested EXISTS keeps outer correlation without sharing a local slot budget';
    END;
    refs := ARRAY[
        ROW('n', gql.pack_node_reference('ddl_request_home', node))::gql.parameter,
        ROW('e', gql.pack_edge_reference('ddl_request_home', edge))::gql.parameter,
        ROW('absent', gql.pack_null_parameter('gql.node_reference'))::gql.parameter
    ];
    UPDATE ddl_request_home.nodes SET labels = ARRAY['Updated'];
    DECLARE
        entries text;
    BEGIN
        UPDATE ddl_request_home.nodes SET properties = (SELECT gql.pack_property_map(
            array_agg('p' || i), array_agg(gql.pack_property_scalar(1)))
            FROM generate_series(1, 521) AS keys(i));
        SELECT string_agg('p' || i || ': 1', ', ' ORDER BY i)
        INTO entries FROM generate_series(1, 520) AS keys(i);
        ASSERT (SELECT count(*) = 1 AND bool_and(hit) FROM gql.request(
            'MATCH (n {' || entries || ', p521: 1}) RETURN TRUE AS hit') AS t(hit boolean)),
            'independent map entries must not exhaust the predicate or scalar term budget';
        ASSERT NOT EXISTS (SELECT FROM gql.request(
            'MATCH (n {' || entries || ', p521: 2}) RETURN TRUE AS hit') AS t(hit boolean)),
            'a wide property map must still test its last property';
    END;
    UPDATE ddl_request_home.nodes SET properties = gql.pack_property_map(
        ARRAY['p'], ARRAY[gql.pack_property_scalar(42)]);
    DECLARE
        pattern text;
        predicates text;
    BEGIN
        SELECT 'MATCH ' || string_agg(format('(w%s)', i), ', ' ORDER BY i),
               string_agg(format('w%s.p = 42', i), ' AND ' ORDER BY i)
        INTO pattern, predicates FROM generate_series(1, 1800) AS i;
        ASSERT (SELECT count(*) = 1 AND bool_and(hit) FROM gql.request(pattern || ' WHERE ' ||
            predicates || ' RETURN TRUE AS hit') AS t(hit boolean)),
            '1,800 distinct packed native predicate inputs qualify the singleton candidate';
        ASSERT NOT EXISTS (SELECT FROM gql.request(pattern || ' WHERE ' ||
            replace(predicates, 'w1800.p', 'w1800.absent') || ' RETURN TRUE AS hit') AS t(hit boolean)),
            'a missing property in the final packed native input rejects the candidate';
        ASSERT (SELECT count(*) = 1 AND bool_and(hit) FROM gql.request(pattern || ' WHERE ' || predicates ||
            ' AND w1 = w1800 ' ||
            repeat('AND EXISTS { MATCH (q) WHERE q.p = w1800.p RETURN q } ', 257) ||
            'RETURN TRUE AS hit') AS t(hit boolean)),
            'graph identities and correlated capture records can follow the packed property maps';
        ASSERT (SELECT count(*) = 1 AND bool_and(hit) FROM gql.request(pattern || ' RETURN ' ||
            predicates || ' AS hit') AS t(hit boolean)),
            'a native projection can read the same wide set of packed inputs';
    END;
    UPDATE ddl_request_home.edges SET label = 'RENAMED';
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (n WHERE n.p IS NULL) RETURN n')
                       AS t(n gql.typed_node_value)),
        'inline NULL tests must not keep a node with a present property';
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (n WHERE n.absent IS NOT NULL) RETURN n')
                       AS t(n gql.typed_node_value)),
        'inline NOT NULL tests must not keep a node with an absent property';
    ASSERT (SELECT NOT hit FROM gql.request(
        'RETURN EXISTS { ()-[e WHERE e.absent IS NOT NULL]-() } AS hit') AS t(hit boolean)),
        'fixed EXISTS applies an inline property test to the edge';
    ASSERT (SELECT (n).id = node AND e IS NOT DISTINCT FROM NULL FROM gql.request(
        'MATCH (n:Updated) OPTIONAL MATCH (n)-[e WHERE e.absent IS NOT NULL]-() RETURN n, e')
        AS t(n gql.typed_node_value, e gql.typed_edge_value)),
        'a failed inline test must null-extend only new OPTIONAL bindings';
    COMMIT;
    -- Exercise the pre-§20.1 extension explicitly, only within these assertions.
    SET LOCAL pg_gql.legacy_vertical_subexpressions = on;
    DECLARE
        fields text;
        definitions text;
        matching text := 'MATCH (n:Updated) ';
        rows bigint;
    BEGIN
        SELECT string_agg(format('COUNT(n.p) + COUNT(n.p) + COUNT(n.p) + COUNT(n.p) AS c%s', i),
                          ', ' ORDER BY i),
               string_agg(format('c%s numeric', i), ', ' ORDER BY i)
        INTO fields, definitions FROM generate_series(1, 63) AS i;
        statement := 'RETURN ' || fields
            || ', CASE WHEN FALSE THEN COUNT(1 / 0) ELSE COUNT(n.p) END + 0 AS c64';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(matching || 'RETURN ' || fields))
            = ARRAY['GA04@1'];
        ASSERT (SELECT count(*) = 3
                    AND count(*) FILTER (WHERE feature_id = 'GA04' AND character_position = 1) = 1
                    AND count(*) FILTER (WHERE feature_id = 'PGGQL_VERTICAL_AGGREGATE_SUBEXPRESSION') = 2
                FROM gql.flag(matching || statement)),
            'the named heading and two legacy CASE result arms retain their separate diagnostics';
        EXECUTE format('SELECT count(*) FROM gql.request($1) AS t(%s, c64 numeric)
                       WHERE c1 = 4 AND c63 = 4 AND c64 = 1', definitions)
            INTO rows USING matching || statement || ' ORDER BY c64';
        ASSERT rows = 1, 'wide private operands evaluate only in the selected branch';
        EXECUTE format('SELECT count(*) FROM gql.request($1) AS t(%s, c64 numeric)', definitions)
            INTO rows USING matching || 'LIMIT 0 '
                || replace(statement, 'WHEN FALSE', 'WHEN TRUE');
        ASSERT rows = 0, 'input paging removes rows before wide operands are evaluated';
        ASSERT (SELECT hit FROM gql.request(
            matching || 'RETURN EXISTS { ' || matching || statement || ' } AS hit') AS t(hit boolean)),
            'wide operands also resolve on a correlated working table';
        BEGIN
            PERFORM FROM gql.request(matching || 'RETURN EXISTS { ' || matching
                || replace(statement, 'WHEN FALSE', 'WHEN TRUE') || ' } AS hit') AS t(hit boolean);
            RAISE EXCEPTION 'a reached wide RETURN operand was skipped inside EXISTS';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
        END;
        ROLLBACK;
        SET LOCAL pg_gql.legacy_vertical_subexpressions = on;
    END;
    ASSERT (SELECT _incarnation = node_incarnation FROM ddl_request_home.nodes);
    ASSERT (SELECT _incarnation = edge_incarnation AND NOT directed FROM ddl_request_home.edges);
    SELECT n, e INTO STRICT matched_node, matched_edge FROM gql.request(
        'MATCH (n:Updated)-[e]-() RETURN n, e ORDER BY n, e')
        AS t(n gql.node_reference, e gql.edge_reference);
    ASSERT gql._compare_references(matched_node, refs[1].value) = 0
        AND gql._compare_references(matched_edge, refs[2].value) = 0,
        'plain MATCH projections can export the same live identity as the SQL packers';
    ASSERT (SELECT (e).label = 'RENAMED'
                AND gql._compare_references(n, matched_node) = 0
                AND missing IS NULL
            FROM gql.request('MATCH (n)-[e]-() OPTIONAL MATCH (missing:Nonexistent)
                              RETURN DISTINCT * ORDER BY n, missing')
            AS t(e gql.typed_edge_value, missing gql.node_reference, n gql.node_reference)),
        'star projection can mix snapshots and references, including OPTIONAL typed NULL';
    ASSERT (SELECT gql._compare_references(chosen, matched_node) = 0
                AND gql._compare_references(extremum, matched_edge) = 0
                AND missing IS NULL AND (snapshot).id = node
            FROM gql.request(
                'MATCH (n)-[e]-() OPTIONAL MATCH (m:Nonexistent)
                 RETURN DISTINCT CASE n WHEN n THEN COALESCE(m, n) END AS chosen,
                        MAX(CASE WHEN TRUE THEN e END) AS extremum,
                        CASE WHEN FALSE THEN MIN(n) ELSE NULLIF(m, n) END AS missing,
                        CASE WHEN TRUE THEN n END AS snapshot
                 ORDER BY chosen')
            AS t(chosen gql.node_reference, extremum gql.edge_reference,
                 missing gql.node_reference, snapshot gql.typed_node_value)),
        'reference output from conditionals and unit extrema preserves SQL snapshot compatibility';
    ASSERT (SELECT gql._compare_references(v, matched_node) = 0 FROM gql.request(
        'MATCH (n) RETURN CASE WHEN EXISTS { (n) } THEN MIN(n) END AS v')
        AS t(v gql.node_reference)),
        'a reference-valued result can select a staged extremum using correlated EXISTS';
    SET LOCAL pg_gql.legacy_vertical_subexpressions = off;
    refs[1] := ROW('n', matched_node)::gql.parameter;
    refs[2] := ROW('e', matched_edge)::gql.parameter;
    ASSERT (SELECT p AND missing AND self_equal FROM gql.request(
        'RETURN COALESCE($absent, $n).p = 42 AS p, $absent.p IS NULL AS missing,
                $e = $e AS self_equal', refs) AS t(p boolean, missing boolean, self_equal boolean));
    ASSERT (SELECT gql._compare_references(v, refs[1].value) = 0 FROM gql.request(
        'RETURN CASE $n WHEN $n THEN $n END AS v', refs) AS t(v gql.node_reference));
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN $n.p AS v'));
    ASSERT (SELECT hit AND visible FROM gql.request(
        'MATCH (m) WHERE m = $n
         RETURN EXISTS { MATCH ()-[r]-() WHERE r = $e RETURN TRUE AS hit } AS hit,
                COALESCE($absent, m).p = 42 AS visible', refs) AS t(hit boolean, visible boolean));
    ASSERT (SELECT gql._compare_references(v, refs[1].value) = 0 FROM gql.request(
        'MATCH (m) RETURN CASE m WHEN $n THEN m ELSE $n END AS v', refs) AS t(v gql.node_reference));
    ASSERT (SELECT gql._property_scalar_numeric(v, true) = 562
            FROM gql.request('MATCH (m) WHERE m = $n RETURN m.p' ||
                repeat('+2-1', 520) || ' AS v', refs) AS t(v gql.property_scalar)),
        'ordered steps after a matched property preserve its open result carrier';
    ASSERT (SELECT gql._property_scalar_numeric(v, true) = 21841
            FROM gql.request('MATCH (m) WHERE m = $n RETURN 1' ||
                repeat('+m.p', 520) || ' AS v', refs) AS t(v gql.property_scalar)),
        'repeated reads of one matched property preserve its open result carrier';
    ASSERT (SELECT gql._property_scalar_numeric(v, true) = 5377
            FROM gql.request('MATCH (m) WHERE m = $n RETURN 1' ||
                repeat('+m.p*1', 128) || ' AS v', refs) AS t(v gql.property_scalar)),
        'repeated native property products retain the open numeric carrier';
    ASSERT (SELECT v IS NULL
            FROM gql.request('MATCH (m) WHERE m = $n RETURN 1/0' ||
                repeat('+m.missing', 520) || ' AS v', refs) AS t(v gql.property_scalar)),
        'a missing repeated property guards the unparenthesized left term';
    ASSERT (SELECT gql._property_scalar_numeric(v, true) = 4993
            FROM gql.request('MATCH (m) WHERE m = $n RETURN 1' ||
                repeat('+m.p-$step', 128) || ' AS v',
                refs || ROW('step', gql.pack_property_scalar(3))::gql.parameter)
                AS t(v gql.property_scalar)),
        'interleaved properties and parameters keep the native open result carrier';
    DECLARE
        choice text;
    BEGIN
        SELECT 'CASE ' || string_agg(format('WHEN m.p = %s THEN $absent ', -i), '' ORDER BY i)
        INTO choice FROM generate_series(1, 520) AS terms(i);
        statement := 'MATCH (m) RETURN ' || choice || 'ELSE $n END AS v';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement))
            = ARRAY['GA04@1'];
        ASSERT (SELECT gql._compare_references(v, refs[1].value) = 0
                FROM gql.request(statement, refs) AS t(v gql.node_reference)),
            'a wide conditional can return a reference without nested queries';
        ASSERT (SELECT gql._property_scalar_numeric(v, true) = 42
                FROM gql.request('MATCH (m) RETURN (' || choice || 'ELSE m END).p AS v', refs)
                AS t(v gql.property_scalar)),
            'a wide dereference can choose between a supplied reference and a matched binding';
        ASSERT (SELECT v IS NULL
                FROM gql.request('MATCH (m) RETURN (' || choice ||
                    'WHEN m.p = 42 THEN $absent WHEN 1 / 0 > 0 THEN m ELSE $n END).p AS v', refs)
                AS t(v gql.property_scalar)),
            'a selected typed NULL stops a wide conditional without dereferencing or reaching later predicates';
        BEGIN
            PERFORM FROM gql.request('MATCH (m:Nonexistent) RETURN (' || choice ||
                'ELSE $e END).p AS v', refs) AS t(v gql.property_scalar);
            RAISE EXCEPTION 'a wide conditional mixed node and edge references on empty input';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
        END;
    END;
    ASSERT (SELECT v FROM gql.request(
        'MATCH (m) RETURN MIN(m) = MAX(COALESCE($absent, m)) AS v', refs) AS t(v boolean));
    FOREACH statement IN ARRAY ARRAY[
        'RETURN COALESCE(CASE WHEN TRUE THEN $n ELSE $e END, $n).p IS NULL AS v',
        'RETURN (CASE WHEN TRUE THEN $n ELSE CASE WHEN FALSE THEN $n ELSE $e END END).p IS NULL AS v',
        'MATCH (m:Nonexistent) RETURN CASE WHEN TRUE THEN TRUE ELSE
             COALESCE(CASE WHEN TRUE THEN m ELSE $e END, $n).p IS NULL END AS v',
        'MATCH (m:Nonexistent) RETURN CASE WHEN TRUE THEN TRUE ELSE
             COALESCE(CASE WHEN TRUE THEN $n ELSE m.p END, $n).p IS NULL END AS v'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(statement, refs) AS t(v boolean);
            RAISE EXCEPTION 'a nested property source escaped declared type checking: %', statement;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: syntax error or access rule violation', detail || ': ' || statement;
        END;
    END LOOP;
    ASSERT (SELECT present AND missing FROM gql.request(
        'MATCH (m) RETURN
             COALESCE(CASE WHEN TRUE THEN m ELSE $absent END, $n).p = 42 AS present,
             COALESCE(CASE WHEN TRUE THEN $absent ELSE m END, $absent).p IS NULL AS missing', refs)
        AS t(present boolean, missing boolean)),
        'nested same-kind property sources preserve live references and typed NULLs';
    ASSERT (SELECT v FROM gql.request(
        'MATCH (m) OPTIONAL MATCH (q:Nonexistent) WHERE q = $n
         RETURN (q = $n) IS UNKNOWN AS v', refs) AS t(v boolean));
    SELECT 'MATCH (m) RETURN ' || string_agg(
        format('MIN(COALESCE(m,NULL)) = m AND MAX(m).p = 42 AND EXISTS { RETURN %s AS p } AND ', i),
        '' ORDER BY i) || 'TRUE AS v'
    INTO statement FROM generate_series(1, 520) AS probes(i);
    ASSERT (SELECT v FROM gql.request(statement) AS t(v boolean)),
        'wide unit extrema keep matched identities for comparison and computed property access';
    ALTER TABLE ddl_request_home.nodes ENABLE ROW LEVEL SECURITY;
    ALTER TABLE ddl_request_home.nodes FORCE ROW LEVEL SECURITY;
    COMMIT;
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (n) RETURN n') AS t(n gql.node_reference)),
        'reference output only includes rows visible to MATCH';
    ASSERT (SELECT v FROM gql.request('RETURN $n = $n AS v', refs) AS t(v boolean));
    ASSERT (SELECT count(*) = 1 FROM ddl_request_home.edges),
        'SQL can still see the edge when node RLS hides its endpoint';
    BEGIN
        PERFORM FROM gql.request('RETURN $n.p AS v', refs) AS t(v gql.property_scalar);
        RAISE EXCEPTION 'a reference bypassed row-level security';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'no GQL element is visible for this reference';
    END;
    ROLLBACK;
    BEGIN
        PERFORM gql.pack_edge_reference('ddl_request_home', edge);
        RAISE EXCEPTION 'issued an edge reference with a hidden endpoint';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'no GQL element is visible for this reference';
    END;
    BEGIN
        PERFORM FROM gql.request('RETURN $e.p AS v', refs) AS t(v gql.property_scalar);
        RAISE EXCEPTION 'dereferenced an edge with a hidden endpoint';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT SQLERRM = 'no GQL element is visible for this reference'
            AND detail = 'Status: error: syntax error or access rule violation';
    END;
    ROLLBACK;
    ASSERT (SELECT v FROM gql.request('RETURN $e = $e AS v', refs) AS t(v boolean)),
        'comparing references does not require endpoint visibility';
    ALTER TABLE ddl_request_home.nodes DISABLE ROW LEVEL SECURITY;
    ASSERT (SELECT v IS NULL FROM gql.request('RETURN $e.p AS v', refs) AS t(v gql.property_scalar)),
        'restoring endpoint visibility permits dereference and a missing property yields NULL';
    BEGIN
        PERFORM FROM gql.request('RETURN $n = $e AS v', refs) AS t(v boolean);
        RAISE EXCEPTION 'a node and edge reference were comparable';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.request(
            'MATCH (m:Nonexistent) WHERE m = $e RETURN TRUE AS v', refs) AS t(v boolean);
        RAISE EXCEPTION 'a node binding and edge reference were comparable on empty input';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM gql.pack_property_map(ARRAY['p'], ARRAY[refs[1].value]);
        RAISE EXCEPTION 'a reference was accepted as a stored property';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        UPDATE ddl_request_home.nodes SET _incarnation = gen_random_uuid();
        RAISE EXCEPTION 'a node incarnation was changed';
    EXCEPTION WHEN feature_not_supported THEN
        ASSERT SQLERRM = 'graph entity incarnation is immutable';
    END;
    -- Reservations expire at transaction end. Copy the visible pair under
    -- fresh IDs so deletion and reuse of those same IDs occur in one transaction.
    INSERT INTO ddl_request_home._ids (kind) VALUES ('n') RETURNING id INTO node;
    INSERT INTO ddl_request_home.nodes (id, labels, properties)
        SELECT node, labels, properties FROM ddl_request_home.nodes
        RETURNING _incarnation INTO STRICT node_incarnation;
    INSERT INTO ddl_request_home._ids (kind) VALUES ('e') RETURNING id INTO edge;
    INSERT INTO ddl_request_home.edges (id, source, target, label, directed, properties)
        SELECT edge, node, node, label, directed, properties FROM ddl_request_home.edges
        RETURNING _incarnation INTO STRICT edge_incarnation;
    refs[1] := ROW('n', gql.pack_node_reference('ddl_request_home', node))::gql.parameter;
    refs[2] := ROW('e', gql.pack_edge_reference('ddl_request_home', edge))::gql.parameter;
    DELETE FROM ddl_request_home.edges;
    DELETE FROM ddl_request_home.nodes;
    INSERT INTO ddl_request_home.nodes (id, _incarnation) VALUES (node, node_incarnation);
    INSERT INTO ddl_request_home.edges (id, source, target, label, _incarnation)
        VALUES (edge, node, node, 'REINSERTED', edge_incarnation);
    ASSERT (SELECT id = node AND _incarnation <> node_incarnation FROM ddl_request_home.nodes);
    ASSERT (SELECT id = edge AND _incarnation <> edge_incarnation FROM ddl_request_home.edges),
        'reinserting an ID assigns a new incarnation even when the old token was supplied';
    COMMIT;
    ASSERT (SELECT copied AND changed AND skipped FROM gql.request(
        'RETURN $n = $n AS copied, $e <> $replacement AS changed,
                CASE WHEN FALSE THEN $n.p = 42 ELSE TRUE END AS skipped',
        refs || ROW('replacement', gql.pack_edge_reference('ddl_request_home', edge))::gql.parameter)
        AS t(copied boolean, changed boolean, skipped boolean));
    ASSERT (SELECT bool_and(distinct_ref) FROM gql.request(
        'MATCH ()-[r]-() RETURN r <> $e AS distinct_ref', refs) AS t(distinct_ref boolean)),
        'MATCH does not bind a stale reference to a new edge incarnation';
    ASSERT (SELECT mismatch FROM gql.request(
        'MATCH (m) RETURN m <> $n AS mismatch', refs) AS t(mismatch boolean)),
        'MATCH does not bind a stale reference to a new node incarnation';
    DECLARE
        comparison text;
        selection text;
        properties text;
    BEGIN
        SELECT string_agg(format('m <> $n AND EXISTS { RETURN %s AS p } AND ', i), '' ORDER BY i),
               string_agg(format('WHEN NOT EXISTS { RETURN %s AS p } THEN m ', i), '' ORDER BY i),
               string_agg(format('(CASE WHEN EXISTS { RETURN %s AS p } THEN $absent END).p, ', i),
                          '' ORDER BY i)
        INTO comparison, selection, properties FROM generate_series(1, 520) AS probes(i);
        ASSERT (SELECT v FROM gql.request('MATCH (m) RETURN ' || comparison || 'TRUE AS v', refs)
                AS t(v boolean)), 'wide comparisons retain the full reference incarnation';
        ASSERT (SELECT v FROM gql.request('MATCH (m) RETURN ' ||
                    replace(comparison, 'm <> $n', 'MIN($n) <> m AND COUNT($n) = 1') || 'TRUE AS v', refs)
                AS t(v boolean)), 'wide unit set functions count or return the reference without reading it';
        BEGIN
            PERFORM FROM gql.request(
                'MATCH (m) RETURN FALSE AND (' || comparison || 'm.p = $n) AS v', refs) AS t(v boolean);
            RAISE EXCEPTION 'a skipped wide comparison accepted an open scalar and a reference';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM = 'GQL comparison operands have incompatible types';
        END;
        ASSERT (SELECT gql._compare_references(v, refs[1].value) = 0 FROM gql.request(
            'MATCH (m) RETURN CASE ' || selection || 'ELSE $n END AS v', refs)
            AS t(v gql.node_reference)), 'wide selection can copy a stale reference without reading it';
        statement := 'RETURN COALESCE(' || properties;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(statement || '42) AS v'));
        ASSERT (SELECT gql._property_scalar_numeric(v, true) = 42
                FROM gql.request(statement || '42) AS v', refs) AS t(v gql.property_scalar)),
            'a selected typed NULL reference produces a missing property without a lookup';
        BEGIN
            PERFORM FROM gql.request(statement || '$n.p) AS v', refs) AS t(v gql.property_scalar);
            RAISE EXCEPTION 'a reached wide reference expression read the replacement row';
        EXCEPTION WHEN SQLSTATE '22G11' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - reference value, referent deleted', detail;
        END;
        ROLLBACK;
    END;
    BEGIN
        PERFORM FROM gql.request('RETURN $n.p AS v', refs) AS t(v gql.property_scalar);
        RAISE EXCEPTION 'an invalidated reference read the replacement row';
    EXCEPTION WHEN SQLSTATE '22G11' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - reference value, referent deleted', detail;
    END;
    ROLLBACK;
    ASSERT (SELECT count(*) = 1 FROM gql.request('MATCH (n) RETURN n') AS t(n gql.typed_node_value));
    ASSERT gql.session_time_zone_displacement() IS NOT DISTINCT FROM '+00:00';
    ASSERT NOT EXISTS (SELECT FROM (SELECT gql.request('MATCH (n) RETURN n SESSION CLOSE')) AS result);
    ASSERT gql.session_time_zone_displacement() IS NULL;
    PERFORM gql.request('CREATE OR REPLACE GRAPH ddl_request_home ANY SESSION CLOSE');
    ASSERT gql.session_time_zone_displacement() IS NULL;
    PERFORM FROM gql.request('MATCH (n) RETURN n') AS t(n gql.typed_node_value);
    BEGIN
        PERFORM gql.request('DROP GRAPH ddl_request_home');
        BEGIN
            PERFORM FROM gql.request('MATCH (n) RETURN n') AS t(n gql.typed_node_value);
            RAISE EXCEPTION 'a request accessed its dropped session graph';
        EXCEPTION WHEN SQLSTATE '22G11' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - reference value, referent deleted', detail;
        END;
        RAISE SQLSTATE 'PZ001';
    EXCEPTION WHEN SQLSTATE 'PZ001' THEN NULL;
    END;
    PERFORM FROM gql.request('MATCH (n) RETURN n') AS t(n gql.typed_node_value);
    PERFORM gql.request('CREATE OR REPLACE GRAPH ddl_request_home ANY');
    FOR statement IN VALUES
        ('LIMIT 0 MATCH (n) RETURN TRUE AS hit'),
        ('RETURN CASE WHEN FALSE THEN EXISTS { () } ELSE TRUE END AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(statement) AS t(hit boolean);
            RAISE EXCEPTION 'a request accepted an invalidated graph reference: %', statement;
        EXCEPTION WHEN SQLSTATE '22G11' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - reference value, referent deleted', statement;
        END;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM (SELECT gql.request('{ RETURN TRUE AS hit } SESSION CLOSE')) AS result);
    PERFORM FROM gql.request('MATCH (n) RETURN *') AS t(n gql.typed_node_value);
    PERFORM FROM gql.flag('SESSION CLOSE');
    ASSERT gql.session_time_zone_displacement() IS NOT NULL,
        'flagging a session command does not close the active session';
END $element_lifetime$;
DO $$
DECLARE
    old_node gql.graphid;
    refs gql.parameter[];
BEGIN
    INSERT INTO ddl_request_home._ids (kind) VALUES ('n') RETURNING id INTO old_node;
    INSERT INTO ddl_request_home.nodes (id) VALUES (old_node);
    refs := ARRAY[ROW('saved', gql.pack_node_reference('ddl_request_home', old_node))::gql.parameter];
    CREATE VIEW ddl_request_home.saved_nodes AS SELECT id FROM ddl_request_home.nodes;
    BEGIN
        PERFORM gql.execute_ddl('DROP GRAPH ddl_request_home');
        RAISE EXCEPTION 'the direct SQL DDL API ignored a dependent view';
    EXCEPTION WHEN dependent_objects_still_exist THEN NULL;
    END;
    BEGIN
        PERFORM gql.request('DROP GRAPH ddl_request_home');
        ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl_request_home');
        ASSERT (SELECT id = old_node FROM ddl_request_home.saved_nodes);
        RAISE SQLSTATE 'PZ001';
    EXCEPTION WHEN SQLSTATE 'PZ001' THEN NULL;
    END;
    ASSERT (SELECT (n).id = old_node FROM gql.request('MATCH (n) RETURN n') AS t(n gql.typed_node_value)),
        'rolling back a logical drop restores the catalog and session reference';
    -- Preserve the view and replay the replacement after rolling back the stale read.
    COMMIT;
    PERFORM gql.request('CREATE OR REPLACE GRAPH ddl_request_home ANY');
    ASSERT (SELECT storage_schema <> 'ddl_request_home'
        FROM gql.graphs WHERE graph_name = 'ddl_request_home');
    ASSERT (SELECT id = old_node FROM ddl_request_home.saved_nodes);
    BEGIN
        PERFORM FROM gql.request('RETURN $saved.p AS v', refs) AS t(v gql.property_scalar);
        RAISE EXCEPTION 'a retained SQL view kept a GQL reference alive';
    EXCEPTION WHEN SQLSTATE '22G11' THEN NULL;
    END;
    ROLLBACK;
    PERFORM gql.request('CREATE OR REPLACE GRAPH ddl_request_home ANY');
    PERFORM gql.request('SESSION CLOSE');
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (n) RETURN n') AS t(n gql.typed_node_value));
    PERFORM gql.request('DROP GRAPH ddl_request_home');
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl_request_home');
    ASSERT (SELECT id = old_node FROM ddl_request_home.saved_nodes);
    ROLLBACK;
    DROP VIEW ddl_request_home.saved_nodes;
    PERFORM gql.execute_ddl('DROP GRAPH ddl_request_home');
END;
$$;
RESET pg_gql.typed_open_graphs;
DO $$ BEGIN PERFORM gql.request('CREATE GRAPH ddl_read_only_existing ANY'); END $$;
RESET SESSION AUTHORIZATION;
SELECT gql.execute_ddl('CREATE GRAPH TYPE ddl_read_only_type { (:Tag) }') \gset
ALTER DOMAIN public.ddl_read_only_type OWNER TO gql_ddl_owner;
SET ROLE gql_ddl_owner;
DO $catalog_read_only$
DECLARE
    probe record;
    detail text;
BEGIN
    SET LOCAL transaction_read_only = on;
    FOR probe IN VALUES
        ('CREATE GRAPH /ddl_read_only_existing ANY', '42000',
         'GQL graph "ddl_read_only_existing" already exists'),
        ('DROP GRAPH ./ddl_read_only_existing', '25G03', NULL),
        ('CREATE OR REPLACE GRAPH /ddl_read_only_existing ANY', '25G03', NULL),
        ('DROP GRAPH ./ddl_read_only_existing CREATE GRAPH CURRENT_SCHEMA/ddl_read_only_existing ANY',
         '25G03', NULL),
        ('DROP GRAPH /ddl_read_only_existing.child', '42000',
         'GQL graph parent must identify the catalog root schema'),
        ('DROP GRAPH HOME_SCHEMA/ddl_request_home', '42000',
         'GQL graph "ddl_request_home" does not exist'),
        ('CREATE GRAPH ddl_request_home ANY CREATE GRAPH ./ddl_request_home ANY', '42000',
         'GQL graph "ddl_request_home" already exists'),
        ('DROP GRAPH ddl_read_only_existing DROP GRAPH ddl_read_only_existing', '42000',
         'GQL graph "ddl_read_only_existing" does not exist'),
        ('CREATE GRAPH ddl_read_only_type ANY', '42000',
         'GQL catalog name "ddl_read_only_type" already identifies a graph type'),
        ('DROP GRAPH IF EXISTS ./ddl_read_only_type', '42000',
         'GQL catalog name "ddl_read_only_type" already identifies a graph type'),
        ('CREATE GRAPH TYPE ddl_read_only_existing { (:Tag) }', '42000',
         'GQL catalog name "ddl_read_only_existing" already identifies a graph'),
        ('DROP GRAPH TYPE ddl_read_only_type CREATE GRAPH ddl_read_only_type ANY', '25G03', NULL),
        ('CREATE GRAPH ddl_request_home ANY', '25G03', NULL),
        ('CREATE GRAPH ddl_request_home ANY DROP GRAPH CURRENT_SCHEMA/ddl_request_home', '25G03', NULL),
        ('DROP GRAPH IF EXISTS ddl_request_home', '25G03', NULL)
    LOOP
        BEGIN
            PERFORM gql.request(probe.column1);
            RAISE EXCEPTION 'a catalog request succeeded in a read-only transaction: %', probe.column1;
        EXCEPTION WHEN SQLSTATE '42000' OR SQLSTATE '25G03' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLSTATE = probe.column2, probe.column1 || ': ' || SQLSTATE;
            IF SQLSTATE = '42000' THEN
                ASSERT SQLERRM = probe.column3, SQLERRM;
                ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
            ELSE
                ASSERT detail = 'Status: error: invalid transaction state - read-only GQL-transaction', detail;
            END IF;
        END;
        ROLLBACK AND CHAIN;
    END LOOP;
    BEGIN
        PERFORM gql.execute_ddl('DROP GRAPH ddl_request_home');
        RAISE EXCEPTION 'a direct command ran in a read-only transaction';
    EXCEPTION WHEN SQLSTATE '25G03' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = '', detail;
    END;
    ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl_read_only_existing');
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl_request_home');
END $catalog_read_only$;
RESET ROLE;
BEGIN READ ONLY;
SET LOCAL ROLE gql_ddl_writer;
DO $$
DECLARE detail text;
BEGIN
    BEGIN
        PERFORM gql.request('CREATE GRAPH ddl_request_home ANY');
        RAISE EXCEPTION 'a read-only catalog request bypassed the creation ACL';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT SQLERRM = 'permission denied to create a GQL graph', SQLERRM;
        ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
    END;
    BEGIN
        PERFORM gql.request('DROP GRAPH ddl_read_only_existing');
        RAISE EXCEPTION 'a read-only catalog request bypassed the graph ownership check';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT SQLERRM = 'must be owner of GQL graph "ddl_read_only_existing"', SQLERRM;
        ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
    END;
END $$;
ROLLBACK;
DO $$ BEGIN PERFORM gql.request('DROP GRAPH ddl_read_only_existing'); END $$;
SELECT gql.execute_ddl('DROP GRAPH TYPE ddl_read_only_type') \gset

BEGIN;
SET LOCAL ROLE gql_ddl_owner;
DO $$
DECLARE
    probe record;
    source text;
    detail text;
    hint text;
BEGIN
    PERFORM gql.request('CREATE GRAPH ddl_storage_acl ANY');
    FOR probe IN VALUES
        ('USAGE ON SCHEMA ddl_storage_acl', 'USAGE privilege is required on schema "ddl_storage_acl".'),
        ('SELECT ON ddl_storage_acl._graph', 'SELECT privilege is required on ddl_storage_acl._graph.'),
        ('SELECT ON ddl_storage_acl.nodes', 'SELECT privilege is required on ddl_storage_acl.nodes.'),
        ('SELECT ON ddl_storage_acl.edges', 'SELECT privilege is required on ddl_storage_acl.edges.')
    LOOP
        EXECUTE 'REVOKE ' || probe.column1 || ' FROM gql_ddl_owner';
        FOR source IN VALUES ('DROP GRAPH ddl_storage_acl'),
                            ('CREATE OR REPLACE GRAPH ddl_storage_acl ANY'),
                            ('CREATE GRAPH ddl_acl_earlier ANY DROP GRAPH ddl_storage_acl')
        LOOP
            BEGIN
                PERFORM gql.request(source);
                RAISE EXCEPTION 'a request bypassed required storage privileges: %', source;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL, hint = PG_EXCEPTION_HINT;
                ASSERT detail = 'Status: error: syntax error or access rule violation'
                    AND hint = probe.column2, detail || ': ' || hint;
            END;
        END LOOP;
        BEGIN
            PERFORM gql.execute_ddl('DROP GRAPH ddl_storage_acl');
            RAISE EXCEPTION 'direct DDL bypassed required storage privileges';
        EXCEPTION WHEN insufficient_privilege THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = '', detail;
        END;
        EXECUTE 'GRANT ' || probe.column1 || ' TO gql_ddl_owner';
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl_acl_earlier');
    PERFORM gql.request('DROP GRAPH ddl_storage_acl');
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'ddl_storage_acl');
END $$;
ROLLBACK;

BEGIN;
SET LOCAL ROLE gql_ddl_writer;
DO $$
DECLARE state text; detail text; hint text;
BEGIN
    BEGIN
        PERFORM gql.request('CREATE GRAPH gql_creation_denied ANY');
        RAISE EXCEPTION 'a request used the session principal to bypass database CREATE';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL, hint = PG_EXCEPTION_HINT;
        ASSERT state = '42000' AND detail = 'Status: error: syntax error or access rule violation'
            AND hint = format('CREATE privilege is required on database "%s".', current_database()),
            state || ': ' || detail || ': ' || hint;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH gql_creation_denied ANY');
        RAISE EXCEPTION 'a direct command bypassed database CREATE';
    EXCEPTION WHEN insufficient_privilege THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL, hint = PG_EXCEPTION_HINT;
        ASSERT detail = '' AND hint = '', detail || ': ' || hint;
    END;
END $$;
ROLLBACK;

BEGIN;
REVOKE EXECUTE ON FUNCTION gql.execute_ddl(text) FROM PUBLIC;
SET LOCAL ROLE gql_ddl_owner;
DO $$ BEGIN
    BEGIN
        PERFORM gql.request('CREATE GRAPH ddl_request_home ANY');
        RAISE EXCEPTION 'a catalog request bypassed the DDL entry point ACL';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM gql.request('CREATE GRAPH ddl_request_home ANY SESSION CLOSE');
        RAISE EXCEPTION 'a catalog request with SESSION CLOSE bypassed the DDL entry point ACL';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    ASSERT (SELECT success FROM gql.request('RETURN 1 = 1 AS success') AS t(success boolean));
END $$;
ROLLBACK;

BEGIN;
CREATE TABLE public.gql_drop_protected (id integer);
CREATE VIEW public.gql_drop_dependency AS SELECT id FROM public.gql_drop_protected;
CREATE FUNCTION public.gql_drop_nested_restrict() RETURNS event_trigger LANGUAGE plpgsql AS $$
BEGIN
    IF current_setting('pg_gql_test.in_drop', true) IS DISTINCT FROM 'yes' THEN
        PERFORM set_config('pg_gql_test.in_drop', 'yes', true);
        DROP TABLE public.gql_drop_protected RESTRICT;
    END IF;
END;
$$;
CREATE EVENT TRIGGER gql_drop_nested_restrict ON ddl_command_start
    WHEN TAG IN ('DROP TABLE') EXECUTE FUNCTION public.gql_drop_nested_restrict();
DO $$
BEGIN
    PERFORM gql.request('CREATE GRAPH gql_drop_probe ANY');
    BEGIN
        PERFORM gql.request('DROP GRAPH gql_drop_probe');
        RAISE EXCEPTION 'a nested DDL dependency error was treated as successful removal';
    EXCEPTION WHEN dependent_objects_still_exist THEN
        ASSERT position('gql_drop_protected' in SQLERRM) > 0;
    END;
    ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'gql_drop_probe');
END;
$$;
ROLLBACK;

SET client_min_messages = notice;
\set VERBOSITY sqlstate
BEGIN;
SELECT hit FROM gql.request('ORDER BY 1 ORDER BY 2 RETURN TRUE AS hit') AS t(hit boolean);
DO $$
DECLARE
    misplaced_where constant text := 'ORDER BY 1 ORDER BY 2 WHERE TRUE RETURN TRUE AS hit';
    statement text;
    detail text;
BEGIN
    FOREACH statement IN ARRAY ARRAY[
        'MATCH () ' || misplaced_where,
        'OPTIONAL MATCH (:Nonexistent) ' || misplaced_where,
        'RETURN EXISTS {{ MATCH () ' || misplaced_where || ' }} AS hit'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(statement) AS t(hit boolean);
            RAISE EXCEPTION 'a request accepted WHERE after input paging: %', statement;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM = 'a GQL WHERE clause cannot follow input paging'
                AND detail = 'Status: error: syntax error or access rule violation', statement;
        END;
    END LOOP;
    FOREACH statement IN ARRAY ARRAY[
        'MATCH () ' || misplaced_where,
        'OPTIONAL MATCH (:Nonexistent) ORDER BY 1 ORDER BY 2 ] RETURN TRUE AS hit',
        'MATCH () ORDER BY 1 ORDER BY 2 stray RETURN TRUE AS hit'
    ] LOOP
        BEGIN
            PERFORM FROM gql.query(NULL, statement) AS t(hit boolean);
            RAISE EXCEPTION 'the direct SQL bridge accepted an invalid continuation after input paging: %', statement;
        EXCEPTION WHEN feature_not_supported THEN
            ASSERT SQLERRM = 'successive GQL paging stages after MATCH require fixed, non-selective reads', SQLERRM;
        END;
    END LOOP;
    -- Both continuations are now valid. With no working graph MATCH
    -- itself must fail annotation. query_binding_tables checks the rows.
    FOR statement IN VALUES
        ('MATCH () ORDER BY 1 ORDER BY 2 LET item = TRUE RETURN item AS hit'),
        ('MATCH () ORDER BY 1 ORDER BY 2 RETURN TRUE AS hit NEXT RETURN TRUE AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(statement) AS t(hit boolean);
            RAISE EXCEPTION 'a graphless MATCH was accepted: %', statement;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM = 'this GQL expression requires a working graph'
                AND detail = 'Status: error: syntax error or access rule violation', statement;
        END;
    END LOOP;
    FOREACH statement IN ARRAY ARRAY[
        'FINISH',
        'FILTER TRUE RETURN TRUE AS hit',
        'FOR item IN [TRUE] RETURN item AS hit',
        'CALL { RETURN TRUE AS item } RETURN item AS hit',
        'OPTIONAL CALL probe() RETURN TRUE AS hit',
        'INSERT (:Probe)'
    ] LOOP
        statement := 'MATCH () ORDER BY 1 ORDER BY 2 ' || statement;
        BEGIN
            PERFORM FROM gql.request(statement) AS t(hit boolean);
            RAISE EXCEPTION 'a request accepted an unsupported continuation: %', statement;
        EXCEPTION WHEN feature_not_supported THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = '', statement;
        END;
    END LOOP;
END;
$$;
DO $completion_order$
BEGIN
    PERFORM FROM gql.request('RETURN 1 = 1 AS hit') AS t(hit boolean);
    PERFORM FROM gql.request('RETURN 1 = 1 AS hit LIMIT 0') AS t(hit boolean);
    PERFORM FROM gql.request('RETURN COUNT(NULL) AS n') AS t(n bigint);
    PERFORM FROM gql.request('RETURN COUNT(NULL) AS n LIMIT 0') AS t(n bigint);
    PERFORM FROM gql.request('RETURN EXISTS { RETURN COUNT(NULL) AS n } AS hit') AS t(hit boolean);
    BEGIN
        PERFORM FROM gql.request('ORDER BY 1 / 0 RETURN TRUE AS hit') AS t(hit integer);
        RAISE EXCEPTION 'a request accepted an incompatible SQL result type';
    EXCEPTION WHEN datatype_mismatch THEN
        ASSERT SQLERRM = 'GQL result column 1 has the wrong SQL type', SQLERRM;
    END;
    BEGIN
        PERFORM FROM gql.request('ORDER BY COUNT(NULL) RETURN TRUE AS hit') AS t(hit boolean, extra boolean);
        RAISE EXCEPTION 'a request accepted an incompatible SQL result width';
    EXCEPTION WHEN datatype_mismatch THEN
        ASSERT SQLERRM = 'GQL result column count does not match RETURN', SQLERRM;
    END;
    PERFORM gql.request('CREATE GRAPH gql_completion_probe ANY');
    PERFORM gql.request('DROP GRAPH IF EXISTS gql_completion_missing');
    BEGIN
        PERFORM gql.request('DROP GRAPH IF EXISTS gql_completion_missing DROP GRAPH gql_completion_missing');
        RAISE EXCEPTION 'a failed request reported a successful result';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'GQL graph "gql_completion_missing" does not exist', SQLERRM;
    END;
    PERFORM FROM gql.request('RETURN 1 = 1 AS hit') AS t(hit boolean);
    PERFORM FROM gql.query(NULL, 'RETURN COUNT(NULL) AS n') AS t(n bigint);
    PERFORM gql.request('SESSION CLOSE');
    PERFORM gql.request('RETURN TRUE AS hit LIMIT 0 SESSION CLOSE');
    PERFORM gql.request('RETURN COUNT(NULL) AS n SESSION CLOSE');
END $completion_order$;
CREATE TEMP SEQUENCE gql_completion_ddl_count;
CREATE FUNCTION gql_completion_trigger() RETURNS event_trigger LANGUAGE plpgsql AS $$
DECLARE state text; detail text;
BEGIN
    PERFORM nextval('pg_temp.gql_completion_ddl_count');
    PERFORM gql.execute_ddl('DROP GRAPH IF EXISTS gql_completion_missing');
    BEGIN
        PERFORM gql.execute_ddl('DROP GRAPH gql_completion_missing');
        RAISE EXCEPTION 'a direct command inside a request trigger dropped an absent graph';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
        ASSERT state = '42000' AND detail = '', state || ': ' || detail;
    END;
END;
$$;
CREATE EVENT TRIGGER gql_completion_trigger ON ddl_command_start
    WHEN TAG IN ('CREATE SCHEMA') EXECUTE FUNCTION gql_completion_trigger();
DO $$
DECLARE detail text; statement text;
BEGIN
    BEGIN
        PERFORM FROM gql.request('CREATE GRAPH gql_completion_triggered ANY DROP GRAPH')
            AS t(ignored integer);
        RAISE EXCEPTION 'a malformed catalog request accepted a missing DROP name';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
    END;
    BEGIN
        PERFORM gql.request('CREATE GRAPH gql_completion_triggered ANY DROP GRAPH gql_completion_missing');
        RAISE EXCEPTION 'a catalog request dropped an absent graph';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT SQLERRM = 'GQL graph "gql_completion_missing" does not exist', SQLERRM;
        ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
    END;
    BEGIN
        PERFORM gql.request('CREATE GRAPH gql_completion_triggered ANY
            CREATE GRAPH TYPE gql_completion_triggered { (:Tag) }');
        RAISE EXCEPTION 'a catalog request created a graph and type with the same name';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT SQLERRM = 'GQL catalog name "gql_completion_triggered" already identifies a graph', SQLERRM;
        ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
    END;
    PERFORM gql.execute_ddl('CREATE GRAPH TYPE gql_completion_type { (:Tag) }');
    FOREACH statement IN ARRAY ARRAY[
        'DROP GRAPH IF EXISTS /gql_completion_type',
        'CREATE GRAPH gql_completion_triggered ANY DROP GRAPH CURRENT_SCHEMA/gql_completion_type',
        'CREATE GRAPH gql_completion_triggered ANY DROP GRAPH IF EXISTS HOME_SCHEMA/gql_completion_type',
        'CREATE GRAPH gql_completion_triggered ANY CREATE GRAPH TYPE gql_completion_type_2 { (:Tag) }
         DROP GRAPH IF EXISTS gql_completion_type_2'
    ] LOOP
        BEGIN
            PERFORM gql.request(statement);
            RAISE EXCEPTION 'a graph drop accepted a graph type: %', statement;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM LIKE 'GQL catalog name "%" already identifies a graph type', SQLERRM;
            ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
        END;
    END LOOP;
    ASSERT NOT (SELECT is_called FROM pg_temp.gql_completion_ddl_count),
        'catalog annotation must not run a DDL trigger from an earlier clause';
END $$;
SELECT gql.request('CREATE GRAPH gql_completion_triggered ANY');
ROLLBACK;
BEGIN;
SET LOCAL client_min_messages = warning;
DO $$ BEGIN
    PERFORM gql.request('CREATE GRAPH gql_completion_chain ANY');
    INSERT INTO gql_completion_chain._ids (id, kind) VALUES ('1', 'n');
    INSERT INTO gql_completion_chain.nodes (id, labels) VALUES ('1', ARRAY['Probe']);
    ALTER ROLE CURRENT_USER SET pg_gql.home_graph TO 'gql_completion_chain';
    PERFORM gql.request('SESSION CLOSE');
END $$;
SET LOCAL client_min_messages = notice;
SELECT hit FROM gql.request(repeat('MATCH (n:Probe) ', 128) ||
    'MATCH (n:Probe) ORDER BY COUNT(NULL) MATCH (n) ORDER BY COUNT(NULL) RETURN TRUE AS hit')
    AS t(hit boolean);
SELECT hit FROM gql.request(repeat('MATCH (n:Probe) ', 15) ||
    repeat('MATCH (n) WHERE EXISTS { RETURN COUNT(NULL) AS k } ', 2) ||
    repeat('MATCH (n:Probe) ', 112) || 'MATCH (:Missing) RETURN TRUE AS hit')
    AS t(hit boolean);
SET LOCAL client_min_messages = warning;
SELECT gql.request('SESSION CLOSE');
ROLLBACK;
\set VERBOSITY default
BEGIN;
SELECT hit FROM gql.request('RETURN TRUE AS hit') AS t(hit boolean);
SELECT hit FROM gql.request('RETURN TRUE AS hit LIMIT 0') AS t(hit boolean);
SELECT n FROM gql.request('RETURN COUNT(NULL) AS n') AS t(n bigint);
SELECT hit FROM gql.request('ORDER BY COUNT(NULL) RETURN TRUE AS hit') AS t(hit boolean);
SELECT gql.request('CREATE GRAPH gql_completion_probe ANY');
SELECT gql.request('DROP GRAPH IF EXISTS gql_completion_missing');
DO $$ BEGIN
    PERFORM FROM gql.query(NULL, 'RETURN COUNT(NULL) AS n') AS t(n bigint);
    PERFORM gql.execute_ddl('DROP GRAPH IF EXISTS gql_completion_missing');
END $$;
ROLLBACK;
SET client_min_messages = warning;

SET ROLE gql_ddl_owner;

BEGIN;
SELECT gql.execute_ddl('CREATE GRAPH `order` :: GRAPH { (LABEL Tag) }') \gset
DO $$ BEGIN
    ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'order');
    ASSERT (SELECT id = '1' FROM gql.execute('order', 'INSERT (n:Tag) RETURN GRAPH_ID(n)')
            AS t(id gql.graphid));
    BEGIN
        PERFORM gql.create_edge('order', '1', '1', 'LINK');
        RAISE EXCEPTION 'a node-only type allowed an edge';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
END $$;
ROLLBACK;
DO $$ BEGIN
    ASSERT NOT EXISTS (SELECT FROM pg_namespace WHERE nspname = 'order');
END $$;

BEGIN;
SELECT gql.execute_ddl('CREATE GRAPH /`Root`` Graph` ANY') \gset
SELECT gql.execute_ddl($gql$CREATE GRAPH IF NOT EXISTS current_schema /* root */ /"Root\u0060 Graph" {}$gql$) \gset
DO $$ BEGIN
    ASSERT gql.create_node('Root` Graph', '{"open":true}') = '1';
    ASSERT (SELECT graph_name = 'Root` Graph' FROM gql.graphs WHERE graph_name = 'Root` Graph');
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH /unavailable/`Root`` Graph` ANY');
        RAISE EXCEPTION 'a graph was created through a nonexistent catalog directory';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
END $$;
SELECT gql.execute_ddl('CREATE OR REPLACE GRAPH HOME_SCHEMA/`Root`` Graph` ANY') \gset
DO $$ BEGIN
    ASSERT NOT EXISTS (SELECT FROM "Root` Graph".nodes);
END $$;
SELECT gql.execute_ddl('DROP GRAPH ./"Root` Graph"') \gset
DO $$ BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'Root` Graph');
END $$;
ROLLBACK;

BEGIN;
DO $long_graph_names$
DECLARE
    stem constant text := repeat(chr(67008), 125);
    g constant text := stem || chr(233) || '`';
    other constant text := stem || 'e' || chr(769);
    name constant text := '`' || replace(g, '`', '``') || '`';
    other_name constant text := '`' || other || '`';
    widest constant text := repeat(chr(67008), 127);
    storage name;
BEGIN
    PERFORM gql.execute_ddl('CREATE GRAPH /' || name || ' ANY');
    PERFORM gql.execute_ddl('CREATE GRAPH ' || other_name || ' ANY');
    SELECT storage_schema INTO STRICT storage FROM gql.graphs WHERE graph_name = g;
    ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name = other AND storage_schema <> storage),
        'graph names use decoded equality, not truncation or spelling normalization';
    PERFORM gql.execute_ddl('CREATE GRAPH IF NOT EXISTS HOME_SCHEMA/' || name || ' ANY');
    ASSERT (SELECT id = '1' FROM gql.execute(g,
        'INSERT (n:Tag {name: ''kept''}) RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    ASSERT (SELECT value = 'kept' FROM gql.query(g,
        'MATCH (n:Tag) RETURN CAST(n.name AS STRING)') AS t(value text));
    ASSERT (SELECT (node).graph = g FROM gql.query(g,
        'MATCH (n:Tag) RETURN n') AS t(node gql.node_value));
    ASSERT (SELECT hits = 0 FROM gql.query(other, 'MATCH () RETURN COUNT(*) GROUP BY ()') AS t(hits bigint));
    ASSERT (SELECT (node).graph = g AND (node).id = '1' AND present
        FROM gql.query(other,
            'SELECT n, EXISTS { SELECT n.name AS name } AS present
             FROM CURRENT_SCHEMA/' || name || ' MATCH (n:Tag) WHERE n.name = ''kept''')
        AS t(node gql.node_value, present boolean)),
        'SELECT resolves a mapped logical graph name exactly and preserves it in the element value';
    ASSERT (SELECT (n).graph = g AND (n).id = '1'
        FROM gql.query(other, 'SELECT * FROM /' || name ||
            ' MATCH (n:Tag), CURRENT_SCHEMA/' || name || ' MATCH (n)')
        AS t(n gql.node_value)),
        'all named sources can use the same mapped graph outside the ambient graph';
    ASSERT (SELECT present FROM gql.query(g,
        'RETURN EXISTS { SELECT n FROM /' || name || ' MATCH (n:Tag) }')
        AS t(present boolean)), 'nested SELECT can explicitly name its current graph';
    ASSERT (SELECT present FROM gql.query(other,
        'RETURN EXISTS { SELECT n FROM /' || name || ' MATCH (n:Tag) }')
        AS t(present boolean)), 'nested SELECT can use a nonempty named graph from an empty ambient graph';
    ASSERT (SELECT hits = 0 FROM gql.query(other,
        'SELECT COUNT(*) AS hits FROM /' || name || ' MATCH (), CURRENT_GRAPH MATCH ()')
        AS t(hits bigint)), 'each SELECT source uses its own graph';
    PERFORM FROM gql.execute(g, 'MATCH (n:Tag) INSERT (n)-[:Link {side: ''named''}]->(n)')
        AS t(n bigint);
    PERFORM gql.execute_ddl('CREATE GRAPH long_copy LIKE CURRENT_SCHEMA/' || name);
    ASSERT (SELECT id = '1' FROM gql.execute('long_copy',
        'INSERT (n:Tag {name: ''copy''}) RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    ASSERT (SELECT (n).graph = 'long_copy'
        FROM gql.query(g, 'SELECT long_copy FROM long_copy MATCH (long_copy)')
        AS t(n gql.node_value)), 'a binding declared by the same source does not shadow its graph';
    ASSERT (SELECT (n).graph = 'long_copy'
        FROM gql.query(g, 'SELECT n FROM CURRENT_GRAPH OPTIONAL MATCH (long_copy:Missing),
                            ./long_copy MATCH (n)')
        AS t(n gql.node_value)), 'a catalog-qualified graph name bypasses a same-name binding';
    ASSERT (SELECT (n).graph = 'long_copy'
        FROM gql.query(g, 'SELECT n FROM CURRENT_GRAPH MATCH (long_copy:Tag),
                            `long_copy` MATCH (n)')
        AS t(n gql.node_value)), 'a delimited graph name is an explicit catalog reference';
    BEGIN
        PERFORM FROM gql.query(g,
            'SELECT n FROM CURRENT_GRAPH OPTIONAL MATCH (long_copy:Missing), long_copy MATCH (n)')
            AS t(n gql.node_value);
        RAISE EXCEPTION 'a bound but NULL name was interpreted as a catalog graph';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (long_copy:Tag)
            RETURN EXISTS { SELECT v FROM long_copy { MATCH (v) RETURN v } }')
            AS t(present boolean);
        RAISE EXCEPTION 'an inherited node name was interpreted as a catalog graph';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'SELECT EXISTS { SELECT v FROM long_copy MATCH (v) } AS present
            FROM CURRENT_GRAPH { RETURN 1 AS long_copy }') AS t(present boolean);
        RAISE EXCEPTION 'an inherited source column was interpreted as a catalog graph';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    PERFORM gql.create_edge('long_copy', '1', '1', 'Link', '{"side":"current"}');
    ASSERT (SELECT (node).graph = g AND (((path).edges)[1]).graph = g AND t.name = 'kept'
        FROM gql.query('long_copy', 'SELECT n AS result_node, p AS result_path, CAST(n.name AS STRING) AS name
            FROM /' || name || ' { MATCH p = (n:Tag)-[:Link]->() RETURN n, p }
            WHERE PATH_LENGTH(p) = 1')
        AS t(node gql.node_value, path gql.path_value, name text)),
        'a graph-prefixed subquery scans and hydrates paths in its own mapped graph';
    ASSERT (SELECT t.matched FROM gql.query('long_copy',
        'SELECT EXISTS { MATCH (m:Tag) WHERE m.name <> hit.name RETURN m } AS found
         FROM /' || name || ' { MATCH (n:Tag) RETURN n AS hit }')
        AS t(matched boolean)),
        'correlated EXISTS reads the source image but scans the outer SELECT working graph';
    ASSERT (SELECT NOT here_node AND NOT here_path AND there_node AND there_path
        FROM gql.query('long_copy', 'SELECT
            EXISTS { MATCH (a) RETURN a } AS here_node,
            EXISTS { MATCH p = ()-[:Link]->() } AS here_path,
            EXISTS { SELECT a FROM /' || name || ' MATCH (a) } AS there_node,
            EXISTS { SELECT p FROM /' || name || ' MATCH p = ()-[:Link]->() } AS there_path
         FROM /' || name || ' { MATCH p = (a)-[:Link]->() RETURN a, p }')
        AS t(here_node boolean, here_path boolean, there_node boolean, there_path boolean)),
        'fixed patterns match projected identities only in their graph, even with colliding IDs';
    ASSERT (SELECT there AND NOT here FROM gql.query('long_copy', 'SELECT
            EXISTS { SELECT v FROM /' || name || ' { MATCH (a) RETURN a AS v } } AS there,
            EXISTS { SELECT v FROM CURRENT_GRAPH { MATCH (a) RETURN a AS v } } AS here
         FROM /' || name || ' MATCH (a:Tag)')
        AS t(there boolean, here boolean)),
        'source subquery graph selection preserves the imported element identity';
    ASSERT (SELECT there AND NOT here FROM gql.query('long_copy', 'SELECT
            EXISTS { SELECT v FROM /' || name || ' { MATCH (v)((a)) RETURN v } } AS there,
            EXISTS { (v)((a)) } AS here
         FROM /' || name || ' { MATCH (n:Tag) RETURN n AS a }')
        AS t(there boolean, here boolean)),
        'secondary aliases join projected nodes by graph and ID, not by ID alone';
    ASSERT (SELECT (a).graph = g AND (b).graph = 'long_copy' AND
                   (nodes[1]).graph = g AND (((edge_path).nodes)[1]).graph = 'long_copy' AND
                   (((edge_path).edges)[1]).properties->>'side' = 'current'
        FROM gql.query('long_copy', 'SELECT a, b, NODES(p) AS nodes, q AS edge_path
            FROM /' || name || ' MATCH p = (a)-[:Link]->(), CURRENT_GRAPH MATCH q = (b)-[:Link]->()
            WHERE p <> q AND GRAPH_ID(a) = GRAPH_ID(b)')
        AS t(a gql.node_value, b gql.node_value, nodes gql.node_value[], edge_path gql.path_value)),
        'colliding graph-local IDs do not erase node or path provenance';
    ASSERT (SELECT hits = 0 FROM gql.query('long_copy',
        'SELECT COUNT(*) AS hits FROM /' || name || ' MATCH (a), CURRENT_GRAPH MATCH (a)')
        AS t(hits bigint)), 'the same binding cannot join colliding IDs from different graphs';
    ASSERT (SELECT (a).graph = g AND missing
        FROM gql.query('long_copy',
            'SELECT a, PATH_LENGTH(q) IS NULL AS missing FROM /' || name || ' MATCH (a),
             CURRENT_GRAPH OPTIONAL MATCH q = (a) WHERE a.name = ''copy'' WHERE q IS NULL')
        AS t(a gql.node_value, missing boolean)),
        'an incompatible optional source retains the prior binding and null-extends only new ones';
    ASSERT (SELECT (a).graph = g FROM gql.query('long_copy',
        'SELECT a FROM /' || name || ' MATCH p = (a),
         CURRENT_GRAPH OPTIONAL MATCH p = (b) WHERE b IS NULL AND p IS NOT NULL')
        AS t(a gql.node_value)),
        'paths with colliding IDs from different graphs cannot satisfy a repeated path binding';
    ASSERT (SELECT (a).graph = g FROM gql.query('long_copy',
        'SELECT a FROM /' || name || ' MATCH p = (a),
         CURRENT_GRAPH OPTIONAL MATCH q = (:Missing) WHERE (p <> q) IS UNKNOWN')
        AS t(a gql.node_value)), 'cross-graph path comparison preserves UNKNOWN for a missing operand';
    ASSERT (SELECT NOT found_here AND found_there FROM gql.query('long_copy',
        'SELECT EXISTS { MATCH (a) RETURN TRUE } AS found_here,
                EXISTS { SELECT a FROM /' || name || ' MATCH (a) } AS found_there
         FROM /' || name || ' MATCH (a)')
        AS t(found_here boolean, found_there boolean)),
        'EXISTS correlates elements by graph and ID, and retains the ambient graph in projection';
    PERFORM gql.execute_ddl('DROP GRAPH long_copy');

    PERFORM gql.execute_ddl(format('CREATE GRAPH `%s` ANY', storage));
    ASSERT (SELECT storage_schema <> storage FROM gql.graphs WHERE graph_name = storage::text);
    ASSERT (SELECT hits = 0 FROM gql.query(storage::text, 'MATCH () RETURN COUNT(*) GROUP BY ()') AS t(hits bigint));
    PERFORM gql.execute_ddl(format('DROP GRAPH `%s`', storage));

    EXECUTE format('CREATE VIEW %I.saved_nodes AS SELECT id FROM %I.nodes', storage, storage);
    BEGIN
        PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH ' || name || ' ANY');
        RAISE EXCEPTION 'a mapped graph replacement cascaded to a dependent view';
    EXCEPTION WHEN dependent_objects_still_exist THEN NULL;
    END;
    EXECUTE format('DROP VIEW %I.saved_nodes', storage);
    PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH ' || name || ' ANY');
    ASSERT (SELECT hits = 0 FROM gql.query(g, 'MATCH () RETURN COUNT(*) GROUP BY ()') AS t(hits bigint));
    PERFORM gql.execute_ddl('DROP GRAPH ./' || name);
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = g);

    PERFORM gql.create_graph(storage::text);
    BEGIN
        PERFORM gql.execute_ddl('DROP GRAPH IF EXISTS ' || name);
        RAISE EXCEPTION 'a long graph name dropped an unrelated schema at its storage address';
    EXCEPTION WHEN wrong_object_type THEN NULL;
    END;
    ASSERT (SELECT hits = 0 FROM gql.query(storage::text, 'MATCH () RETURN COUNT(*) GROUP BY ()') AS t(hits bigint));
    PERFORM gql.drop_graph(storage::text);
    PERFORM gql.execute_ddl('DROP GRAPH ' || other_name);

    PERFORM gql.execute_ddl('CREATE GRAPH pg_catalog ANY');
    ASSERT (SELECT storage_schema <> 'pg_catalog' FROM gql.graphs WHERE graph_name = 'pg_catalog');
    ASSERT (SELECT hits = 0 FROM gql.query('pg_catalog', 'MATCH () RETURN COUNT(*) GROUP BY ()') AS t(hits bigint));
    PERFORM gql.execute_ddl('DROP GRAPH pg_catalog');
    ASSERT EXISTS (SELECT FROM pg_namespace WHERE nspname = 'pg_catalog');

    PERFORM gql.execute_ddl('CREATE GRAPH `' || widest || '` ANY');
    BEGIN
        PERFORM * FROM gql.query(widest || 'x', 'MATCH () RETURN COUNT(*)') AS t(hits bigint);
        RAISE EXCEPTION 'a graph argument with 128 characters was accepted';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    PERFORM FROM gql.execute(widest, 'INSERT (:Tag), (:Hidden)') AS t(n bigint);
    SELECT storage_schema INTO STRICT storage FROM gql.graphs WHERE graph_name = widest;
    EXECUTE format('GRANT USAGE ON SCHEMA %I TO gql_ddl_writer', storage);
    EXECUTE format('GRANT SELECT ON %1$I._graph, %1$I.nodes, %1$I.edges TO gql_ddl_writer', storage);
    EXECUTE format('ALTER TABLE %I.nodes ENABLE ROW LEVEL SECURITY', storage);
    EXECUTE format($sql$CREATE POLICY visible ON %I.nodes FOR SELECT TO gql_ddl_writer
                         USING (labels @> ARRAY['Tag'])$sql$, storage);
END $long_graph_names$;
SET LOCAL ROLE gql_ddl_writer;
DO $$ BEGIN
    ASSERT (SELECT hits = 1 FROM gql.query(repeat(chr(67008), 127),
        'MATCH () RETURN COUNT(*) GROUP BY ()') AS t(hits bigint)), 'mapped graph reads enforce RLS';
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH `' || repeat(chr(67008), 127) || '` ANY');
        RAISE EXCEPTION 'a duplicate graph was checked before database CREATE privileges';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('DROP GRAPH `' || repeat(chr(67008), 127) || '`');
        RAISE EXCEPTION 'a reader dropped a mapped graph';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END $$;
ROLLBACK;
DO $$ BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = repeat(chr(67008), 127));
END $$;

DO $$ BEGIN
    PERFORM gql.execute_ddl($gql$
        CREATE GRAPH /seq_open TYPED ANY PROPERTY GRAPH
        CREATE GRAPH seq_inferred LIKE seq_open /* see the first clause's metadata row */
        CREATE GRAPH seq_closed { (:Tag {note STRING}) }
        CREATE GRAPH seq_copy LIKE seq_closed
        DROP GRAPH seq_inferred
        DROP GRAPH seq_closed;
    $gql$);
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name IN ('seq_inferred', 'seq_closed'));
    ASSERT (SELECT value = 'replayed' FROM gql.execute('seq_copy',
        'INSERT (n:Tag {note: ''replayed''}) RETURN CAST(n.note AS STRING)') AS t(value text));
    ASSERT (SELECT value = 'restored' FROM gql.execute('seq_open',
        'INSERT (n:Tag {note: ''restored''}) RETURN CAST(n.note AS STRING)') AS t(value text));

    BEGIN
        PERFORM gql.execute_ddl('DROP GRAPH seq_open CREATE GRAPH seq_transient ANY CREATE GRAPH seq_transient ANY');
        RAISE EXCEPTION 'a duplicate graph was accepted in a sequence';
    EXCEPTION WHEN OTHERS THEN
        ASSERT SQLSTATE = '42000', SQLERRM;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'seq_transient');
    ASSERT (SELECT value = 'restored' FROM gql.query('seq_open',
        'MATCH (n:Tag) RETURN CAST(n.note AS STRING)') AS t(value text)),
        'an error rolls back both prior drops and prior creates';
    BEGIN
        PERFORM gql.execute_ddl('DROP GRAPH seq_open DROP GRAPH CURRENT_SCHEMA/seq_open');
        RAISE EXCEPTION 'a missing graph was accepted in a sequence';
    EXCEPTION WHEN OTHERS THEN
        ASSERT SQLSTATE = '42000', SQLERRM;
    END;
    ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'seq_open'),
        'a missing graph rolls back the preceding drop';
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH seq_invalid ANY; DROP GRAPH seq_copy');
        RAISE EXCEPTION 'a semicolon was accepted between clauses';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'seq_invalid');

    PERFORM gql.execute_ddl('CREATE GRAPH IF NOT EXISTS seq_open ANY DROP GRAPH seq_open DROP GRAPH seq_copy');
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name IN ('seq_open', 'seq_copy'));
END $$;

BEGIN READ ONLY;
DO $$ BEGIN
    BEGIN
        PERFORM gql.execute_ddl('DROP GRAPH IF EXISTS seq_missing');
        RAISE EXCEPTION 'conditional catalog modification did not check read-only mode';
    EXCEPTION WHEN SQLSTATE '25G03' THEN NULL;
    END;
END $$;
ROLLBACK;

\set VERBOSITY sqlstate
SELECT gql.execute_ddl('DROP PROPERTY GRAPH IF EXISTS /seq_missing CREATE GRAPH seq_missing ANY') \gset
DO $$ BEGIN
    ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'seq_missing');
END $$;
SELECT gql.execute_ddl('DROP GRAPH seq_missing') \gset

SELECT gql.execute_ddl('CREATE PROPERTY GRAPH IF NOT EXISTS `order` ANY PROPERTY GRAPH;') \gset
SELECT gql.execute_ddl('CREATE PROPERTY GRAPH IF NOT EXISTS `order` TYPED missing_type') \gset
SELECT gql.execute_ddl('CREATE GRAPH IF NOT EXISTS `order` { (:Alt) }') \gset
DO $$ BEGIN
    ASSERT gql.create_node('order', '{"untyped":[1,2]}') = '1';
    ASSERT to_regclass('"order"._edge_type_keys') IS NULL;
END $$;
SELECT gql.execute_ddl('DROP PROPERTY GRAPH IF EXISTS `order`') \gset
SELECT gql.execute_ddl('DROP PROPERTY GRAPH IF EXISTS `order`') \gset

CREATE SCHEMA nongraph;
CREATE TABLE nongraph.sentinel (value int);
INSERT INTO nongraph.sentinel VALUES (42);
DO $$
DECLARE
    storage name;
    retry name;
    second_retry name;
    detail text;
BEGIN
    BEGIN
        PERFORM FROM gql.query('nongraph', 'MATCH () RETURN COUNT(*)') AS t(n bigint);
        RAISE EXCEPTION 'an ordinary SQL schema resolved as a graph';
    EXCEPTION WHEN invalid_schema_name THEN NULL;
    END;
    PERFORM gql.execute_ddl('DROP GRAPH IF EXISTS nongraph');
    PERFORM gql.execute_ddl('CREATE GRAPH IF NOT EXISTS nongraph ANY');
    SELECT storage_schema INTO STRICT storage FROM gql.graphs WHERE graph_name = 'nongraph';
    ASSERT storage <> 'nongraph';
    PERFORM FROM gql.execute('nongraph', 'INSERT (:Tag)') AS t(n bigint);
    PERFORM gql.execute_ddl('CREATE GRAPH IF NOT EXISTS nongraph {}');
    ASSERT (SELECT n = 1 FROM gql.query('nongraph', 'MATCH (:Tag) RETURN COUNT(*)') AS t(n bigint));
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH /nongraph ANY');
        RAISE EXCEPTION 'a duplicate mapped graph was accepted';
    EXCEPTION WHEN OTHERS THEN
        ASSERT SQLSTATE = '42000' AND strpos(SQLERRM, '"nongraph"') > 0, SQLERRM;
    END;
    ASSERT (SELECT n = 1 FROM gql.query('nongraph',
        'SELECT COUNT(*) AS hits FROM nongraph MATCH (:Tag)') AS t(n bigint)),
        'an unqualified graph name selects the graph, not the same-named SQL schema';

    ALTER SCHEMA nongraph RENAME TO nongraph_sql;
    ASSERT (SELECT n = 1 FROM gql.query('nongraph', 'MATCH () RETURN COUNT(*)') AS t(n bigint)),
        'removing the SQL conflict must not change graph resolution';
    BEGIN
        PERFORM gql.create_graph('nongraph');
        RAISE EXCEPTION 'the legacy creation helper produced a second logical graph with the same name';
    EXCEPTION WHEN duplicate_schema THEN NULL;
    END;
    PERFORM gql.execute_ddl(format('CREATE GRAPH `%s` ANY', storage));
    PERFORM FROM gql.execute(storage::text, 'INSERT (:Other)') AS t(n bigint);
    ASSERT (SELECT flag AND NOT wrong_graph FROM gql.query('nongraph',
        format('SELECT EXISTS { MATCH (:Tag) RETURN TRUE } AS flag,
                       EXISTS { MATCH (:Other) RETURN TRUE } AS wrong_graph
                FROM /`%s` MATCH (n:Other WHERE EXISTS { MATCH (:Other) RETURN TRUE })', storage))
        AS t(flag boolean, wrong_graph boolean)),
        'EXISTS uses the source graph inside a pattern and the ambient graph in the outer projection';
    PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH nongraph ANY');
    ASSERT (SELECT storage_schema = storage FROM gql.graphs WHERE graph_name = 'nongraph');
    ASSERT (SELECT n = 0 FROM gql.query('nongraph', 'MATCH () RETURN COUNT(*) GROUP BY ()') AS t(n bigint));
    ASSERT (SELECT n = 1 FROM gql.query(storage::text, 'MATCH (:Other) RETURN COUNT(*)') AS t(n bigint)),
        'a graph named like a storage alias is a separate graph';
    ALTER SCHEMA nongraph_sql RENAME TO nongraph;
    PERFORM gql.execute_ddl('DROP GRAPH nongraph');
    BEGIN
        PERFORM FROM gql.query(storage::text,
            'SELECT COUNT(*) AS hits FROM /nongraph MATCH ()') AS t(n bigint);
        RAISE EXCEPTION 'SELECT treated the remaining SQL schema as a graph';
    EXCEPTION WHEN invalid_schema_name THEN NULL;
    END;
    PERFORM gql.execute_ddl(format('DROP GRAPH `%s`', storage));
    EXECUTE format('CREATE SCHEMA %I', storage);
    BEGIN
        PERFORM gql.request('DROP GRAPH /nongraph');
        RAISE EXCEPTION 'a request dropped a SQL schema in place of an absent graph';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT SQLERRM = 'GQL graph "nongraph" does not exist'
            AND detail = 'Status: error: syntax error or access rule violation';
    END;
    PERFORM gql.request('DROP GRAPH IF EXISTS /nongraph');
    ASSERT to_regnamespace(storage::text) IS NOT NULL;
    BEGIN
        PERFORM gql.execute_ddl('DROP GRAPH nongraph');
        RAISE EXCEPTION 'the direct DDL command skipped the storage collision';
    EXCEPTION WHEN wrong_object_type THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH nongraph ANY');
        RAISE EXCEPTION 'an unrelated SQL schema was treated as available graph storage';
    EXCEPTION WHEN duplicate_schema THEN NULL;
    END;

    PERFORM gql.request('CREATE GRAPH /nongraph ANY');
    SELECT storage_schema INTO STRICT retry FROM gql.graphs WHERE graph_name = 'nongraph';
    ASSERT retry NOT IN ('nongraph', storage);
    PERFORM gql.request('DROP GRAPH /nongraph');
    EXECUTE format('CREATE SCHEMA %I', retry);
    PERFORM gql.request('CREATE GRAPH IF NOT EXISTS /nongraph ANY');
    SELECT storage_schema INTO STRICT second_retry FROM gql.graphs WHERE graph_name = 'nongraph';
    ASSERT second_retry NOT IN ('nongraph', storage, retry);
    ASSERT to_regnamespace(storage::text) IS NOT NULL AND to_regnamespace(retry::text) IS NOT NULL;
    EXECUTE format('DROP SCHEMA %I', storage);
    EXECUTE format('DROP SCHEMA %I', retry);
    ALTER SCHEMA nongraph RENAME TO nongraph_sql;
    ASSERT (SELECT value = 42 FROM nongraph_sql.sentinel);
    ASSERT (SELECT hit FROM gql.query('nongraph', 'RETURN NOT EXISTS { () } AS hit') AS t(hit boolean)),
        'the mapped graph must still resolve after freeing every earlier alias';
    BEGIN
        PERFORM gql.create_graph('nongraph');
        RAISE EXCEPTION 'the legacy creation helper produced a second logical graph with a retry alias';
    EXCEPTION WHEN duplicate_schema THEN NULL;
    END;
    PERFORM gql.request('CREATE OR REPLACE GRAPH /nongraph ANY');
    ASSERT (SELECT storage_schema = second_retry FROM gql.graphs WHERE graph_name = 'nongraph'),
        'replacement must retain the existing graph storage name';
    PERFORM gql.request('DROP GRAPH /nongraph');
    ASSERT to_regnamespace(second_retry::text) IS NULL;
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name IN ('nongraph', storage::text));

    PERFORM gql.request(format('CREATE GRAPH `%s` ANY', retry));
    SELECT storage_schema INTO STRICT storage FROM gql.graphs WHERE graph_name = retry::text;
    PERFORM gql.request(format('DROP GRAPH `%s`', retry));
    PERFORM gql.create_graph(retry::text);
    EXECUTE format('CREATE SCHEMA %I', storage);
    PERFORM gql.request(format('DROP GRAPH `%s`', retry));
    ASSERT to_regnamespace(retry::text) IS NULL AND to_regnamespace(storage::text) IS NOT NULL,
        'a legacy graph named like a retry alias remains separately addressable';
    EXECUTE format('DROP SCHEMA %I', storage);
    ALTER SCHEMA nongraph_sql RENAME TO nongraph;
END $$;
DROP SCHEMA nongraph CASCADE;
\set VERBOSITY default

-- The predefined data roles still provide these rights even when
-- default grants to the graph creator have been removed.
BEGIN;
RESET ROLE;
ALTER DEFAULT PRIVILEGES FOR ROLE gql_ddl_owner REVOKE USAGE ON SCHEMAS FROM gql_ddl_owner;
ALTER DEFAULT PRIVILEGES FOR ROLE gql_ddl_owner REVOKE SELECT,INSERT ON TABLES FROM gql_ddl_owner;
GRANT pg_read_all_data, pg_write_all_data TO gql_ddl_owner;
SET LOCAL ROLE gql_ddl_owner;
DO $catalog_inherited_acl$
BEGIN
    PERFORM gql.request('CREATE GRAPH inherited_acl ANY DROP GRAPH inherited_acl');
    ASSERT to_regnamespace('inherited_acl') IS NULL;
END $catalog_inherited_acl$;
ROLLBACK;

-- Only creation of new typed open storage needs USAGE on property_map.
BEGIN;
DO $catalog_drop_acl$
BEGIN
    PERFORM gql.request('CREATE GRAPH drop_only ANY');
    RESET ROLE;
    REVOKE USAGE ON TYPE gql.property_map FROM PUBLIC;
    SET LOCAL ROLE gql_ddl_owner;
    ASSERT NOT has_type_privilege('gql.property_map','USAGE');
    PERFORM gql.request('DROP GRAPH drop_only');
    ASSERT to_regnamespace('drop_only') IS NULL;
    PERFORM set_config('pg_gql.typed_open_graphs','off',true);
    PERFORM gql.execute_ddl('CREATE GRAPH legacy_acl ANY');
    ASSERT gql._graph_storage_version('legacy_acl') = 'native-v2';
    PERFORM gql.execute_ddl('DROP GRAPH legacy_acl');
    ASSERT to_regnamespace('legacy_acl') IS NULL;
END $catalog_drop_acl$;
ROLLBACK;

SELECT gql.execute_ddl('CREATE GRAPH denied_existing ANY') \gset
RESET ROLE;
BEGIN;
CREATE TEMP SEQUENCE gql_denied_graph_ddl_count;
GRANT SELECT, USAGE ON SEQUENCE pg_temp.gql_denied_graph_ddl_count TO gql_ddl_owner;
CREATE FUNCTION public.gql_count_denied_graph_ddl() RETURNS event_trigger LANGUAGE plpgsql AS $$
BEGIN
    PERFORM nextval('pg_temp.gql_denied_graph_ddl_count');
END;
$$;
CREATE EVENT TRIGGER gql_count_denied_graph_ddl ON ddl_command_start
    WHEN TAG IN ('DROP TABLE', 'CREATE SCHEMA') EXECUTE FUNCTION public.gql_count_denied_graph_ddl();
-- A helper revoked by the SQL administrator must not let an earlier
-- catalog action (including the implicit DROP of GR 2) fire a DDL trigger.
DO $catalog_acl$
DECLARE
    helper regprocedure;
    source text;
    before_id oid := to_regclass('denied_existing._graph');
BEGIN
    FOREACH helper IN ARRAY ARRAY[
        'gql._create_graph_storage(text,text,gql.storage_version,boolean,boolean)'::regprocedure,
        'gql._prepare_graph_storage(text,text,boolean,boolean)'::regprocedure,
        'gql._check_graph_catalog_name(text,boolean)'::regprocedure,
        'gql._immutable_entity()'::regprocedure,
        'gql._fresh_id()'::regprocedure,
        'gql._visible_endpoints()'::regprocedure,
        'gql._protect_ids()'::regprocedure,
        'gql._reject_truncate()'::regprocedure,
        'gql._check_graph(text,boolean)'::regprocedure,
        'gql._graph_storage_version(text,boolean,boolean)'::regprocedure
    ] LOOP
        EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC', helper);
        SET LOCAL ROLE gql_ddl_owner;
        FOR source IN VALUES
            ('CREATE OR REPLACE PROPERTY GRAPH HOME_SCHEMA/denied_existing TYPED ANY GRAPH'),
            ('DROP GRAPH denied_existing CREATE GRAPH /denied_storage ANY'),
            ('CREATE GRAPH ./denied_storage ANY DROP GRAPH CURRENT_SCHEMA/denied_existing')
        LOOP
            BEGIN
                PERFORM gql.request(source);
                RAISE EXCEPTION 'request did not require % for %', helper, source;
            EXCEPTION WHEN insufficient_privilege THEN
                ASSERT SQLERRM = 'permission denied for function ' ||
                    (SELECT proname FROM pg_proc WHERE oid = helper), SQLERRM;
            END;
            ASSERT NOT (SELECT is_called FROM pg_temp.gql_denied_graph_ddl_count),
                format('event trigger ran before checking %s for %s', helper, source);
            ASSERT to_regclass('denied_existing._graph') = before_id
                AND to_regclass('denied_storage._graph') IS NULL;
        END LOOP;
        BEGIN
            PERFORM gql.request('CREATE PROPERTY GRAPH /denied_existing ANY');
            RAISE EXCEPTION 'a duplicate graph was accepted';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM = 'GQL graph "denied_existing" already exists', SQLERRM;
        END;
        -- An existing graph is not replaced by a conditional create.
        PERFORM gql.request('CREATE GRAPH IF NOT EXISTS denied_existing ANY');
        RESET ROLE;
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO PUBLIC', helper);
    END LOOP;
END $catalog_acl$;

-- §4.7.3(4d) and §12.4 GR 2. A missing SQL storage privilege must
-- fail before the first DDL event, including an implicit replacement.
DO $catalog_type_acl$
DECLARE
    dependency text;
    source text;
    original oid := 'denied_existing._graph'::regclass;
BEGIN
    FOR dependency IN VALUES
        ('TYPE gql.storage_version'), ('TYPE gql.graphid'), ('TYPE gql.property_map'),
        ('TYPE pg_catalog.int8'), ('TYPE pg_catalog.text'), ('TYPE pg_catalog.bytea'),
        ('TYPE pg_catalog.uuid'), ('TYPE pg_catalog.bool'), ('TYPE pg_catalog.trigger'),
        ('LANGUAGE plpgsql')
    LOOP
        EXECUTE 'REVOKE USAGE ON ' || dependency || ' FROM PUBLIC';
        SET LOCAL ROLE gql_ddl_owner;
        FOR source IN VALUES
            ('CREATE GRAPH denied_storage ANY'),
            ('CREATE OR REPLACE GRAPH /denied_existing :: ANY PROPERTY GRAPH'),
            ('DROP PROPERTY GRAPH ./denied_existing CREATE GRAPH denied_storage ANY'),
            ('CREATE GRAPH denied_storage ANY DROP GRAPH CURRENT_SCHEMA/denied_existing')
        LOOP
            BEGIN
                PERFORM gql.request(source);
                RAISE EXCEPTION 'missing USAGE on % accepted in %',dependency,source;
            EXCEPTION WHEN insufficient_privilege THEN
                ASSERT SQLERRM LIKE 'permission denied for type %' OR
                       SQLERRM = 'permission denied for language plpgsql', SQLERRM;
            END;
            ASSERT NOT (SELECT is_called FROM pg_temp.gql_denied_graph_ddl_count),
                format('event fired before checking USAGE on %s for %s',dependency,source);
            ASSERT 'denied_existing._graph'::regclass::oid = original
                AND to_regnamespace('denied_storage') IS NULL;
        END LOOP;
        -- No storage creation occurs for this GC05 extension.
        PERFORM gql.request('CREATE GRAPH IF NOT EXISTS denied_existing ANY');
        ASSERT NOT (SELECT is_called FROM pg_temp.gql_denied_graph_ddl_count);
        RESET ROLE;
        EXECUTE 'GRANT USAGE ON ' || dependency || ' TO PUBLIC';
    END LOOP;
END $catalog_type_acl$;
-- An owner may also have removed their own default privileges.
-- Missing SELECT matters for a later DROP of a just-created graph.
DO $catalog_default_acl$
DECLARE
    dependency text;
    original oid := 'denied_existing._graph'::regclass;
    source text;
BEGIN
    FOR dependency IN VALUES ('USAGE ON SCHEMAS'),('CREATE ON SCHEMAS'),
        ('INSERT ON TABLES'),('REFERENCES ON TABLES'),('TRIGGER ON TABLES'),
        ('EXECUTE ON FUNCTIONS'),('SELECT ON TABLES')
    LOOP
        EXECUTE 'ALTER DEFAULT PRIVILEGES FOR ROLE gql_ddl_owner REVOKE ' ||
            dependency || ' FROM gql_ddl_owner';
        SET LOCAL ROLE gql_ddl_owner;
        FOR source IN VALUES
            ('CREATE OR REPLACE GRAPH denied_existing ANY DROP GRAPH denied_existing'),
            ('CREATE GRAPH denied_storage ANY CREATE OR REPLACE GRAPH ./denied_storage ANY')
        LOOP
            BEGIN
                PERFORM gql.request(source);
                RAISE EXCEPTION 'missing default privilege % accepted in %',dependency,source;
            EXCEPTION WHEN insufficient_privilege OR SQLSTATE '42000' THEN
                IF dependency = 'SELECT ON TABLES' THEN
                    ASSERT SQLSTATE = '42000' AND SQLERRM = 'permission denied to read a GQL graph', SQLERRM;
                ELSE
                    ASSERT SQLSTATE = '42501' AND SQLERRM =
                        'default privileges prevent creating GQL graph storage', SQLERRM;
                END IF;
            END;
            ASSERT NOT (SELECT is_called FROM pg_temp.gql_denied_graph_ddl_count),dependency;
            ASSERT 'denied_existing._graph'::regclass::oid = original AND to_regnamespace('denied_storage') IS NULL;
        END LOOP;
        RESET ROLE;
        EXECUTE 'ALTER DEFAULT PRIVILEGES FOR ROLE gql_ddl_owner GRANT ' ||
            dependency || ' TO gql_ddl_owner';
    END LOOP;
END $catalog_default_acl$;
REVOKE EXECUTE ON FUNCTION gql.create_graph(text) FROM PUBLIC;
SET LOCAL ROLE gql_ddl_owner;
DO $$
DECLARE graph text; source text;
BEGIN
    FOREACH graph IN ARRAY ARRAY['denied_storage', 'denied_existing'] LOOP
        BEGIN
            PERFORM gql.execute_ddl(format('CREATE GRAPH %s ANY', graph));
            RAISE EXCEPTION 'GQL DDL bypassed the graph creation helper privilege';
        EXCEPTION WHEN insufficient_privilege THEN NULL;
        END;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'denied_storage');
    FOR source IN VALUES
        ('DROP GRAPH denied_existing CREATE GRAPH denied_storage ANY'),
        ('CREATE OR REPLACE GRAPH denied_existing ANY')
    LOOP
        BEGIN
            PERFORM gql.request(source);
            RAISE EXCEPTION 'a request bypassed the graph creation helper privilege';
        EXCEPTION WHEN insufficient_privilege THEN
            ASSERT SQLERRM = 'permission denied for function create_graph', SQLERRM;
        END;
        ASSERT NOT (SELECT is_called FROM pg_temp.gql_denied_graph_ddl_count),
            'a request with a denied create must not start a drop: ' || source;
    END LOOP;
    PERFORM gql.request('DROP GRAPH denied_existing');
    ASSERT (SELECT is_called FROM pg_temp.gql_denied_graph_ddl_count);
END $$;
ROLLBACK;
SET ROLE gql_ddl_owner;
SELECT gql.execute_ddl('DROP GRAPH denied_existing') \gset

DO $$
DECLARE open_type text;
BEGIN
    FOREACH open_type IN ARRAY ARRAY['ANY', ':: ANY GRAPH', 'TYPED ANY PROPERTY GRAPH'] LOOP
        PERFORM gql.execute_ddl('CREATE GRAPH `if` ' || open_type);
        ASSERT (SELECT id = '3' FROM gql.execute('if',
            'INSERT (:Unlisted&`Second` {untyped: 2})-[e:Unlisted]->() RETURN GRAPH_ID(e)',
            '{}', 1, 3) AS t(id gql.graphid)), 'open type syntax must not install a closed type';
        PERFORM gql.execute_ddl('DROP GRAPH `if`');
    END LOOP;
END $$;

DO $$ DECLARE
    constraint_name text;
BEGIN
    PERFORM gql.execute_ddl('CREATE GRAPH no_elements {}');
    BEGIN
        WITH reserved AS (INSERT INTO no_elements._ids (kind) VALUES ('n') RETURNING id)
        INSERT INTO no_elements.nodes (id) SELECT id FROM reserved;
        RAISE EXCEPTION 'a zero-type graph admitted an unlabeled node';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS constraint_name = CONSTRAINT_NAME;
        ASSERT constraint_name = 'gql_graph_type';
    END;
    BEGIN
        -- No endpoints can exist, so bypass the visibility trigger to reach the type check.
        ALTER TABLE no_elements.edges DISABLE TRIGGER edge_endpoints;
        WITH reserved AS (INSERT INTO no_elements._ids (kind) VALUES ('e') RETURNING id)
        INSERT INTO no_elements.edges (id, source, target, label)
        SELECT id, '1'::gql.graphid, '1'::gql.graphid, 'LINK' FROM reserved;
        RAISE EXCEPTION 'a zero-type graph admitted an edge';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS constraint_name = CONSTRAINT_NAME;
        ASSERT constraint_name = 'gql_graph_type';
    END;
    PERFORM gql.execute_ddl('DROP GRAPH no_elements');
END $$;

SELECT gql.execute_ddl($gql$
    CREATE PROPERTY GRAPH TypedGraph TYPED PROPERTY GRAPH {
        DIRECTED RELATIONSHIP TYPE `Membership record` LABEL MEMBER_OF {since :: BIGINT NOT NULL, weight :: DECIMAL}
            CONNECTING (LABEL <- person_kind),
        NODE TYPE "Type" (person_kind IS Person
            {name :: VARCHAR NOT NULL, age :: SIGNED /* regular width */ INTEGER, active BOOL}),
        VERTEX TYPE LABEL (:Organization {name :: STRING}),
        (:Person)-[:LEADS]->(),
        ()-[:MENTIONS]->(:Organization),
        ()-[:FREE]->()
    };
$gql$) \gset

DO $$
DECLARE
    g constant text := 'TypedGraph';
    statement text;
    expected text;
    name text;
    labels text;
    properties text;
    bad_id gql.graphid;
BEGIN
    ASSERT (SELECT owner = 'gql_ddl_owner'::regrole FROM gql.graphs WHERE graph_name = g);
    ASSERT (SELECT id = '1' FROM gql.execute(g,
            'INSERT (n:Person {name: ''Ana'', age: 20, active: TRUE}) RETURN GRAPH_ID(n)')
            AS t(id gql.graphid));
    ASSERT (SELECT id = '1' FROM gql.query(g,
            'MATCH (n:Person WHERE CAST(n.age AS INT) = 20) RETURN GRAPH_ID(n)') AS t(id gql.graphid)),
            'an inline cast recognizes the same regular integer alias as DDL';
    WITH reserved AS (INSERT INTO "TypedGraph"._ids (kind) VALUES ('n') RETURNING id)
    INSERT INTO "TypedGraph".nodes (id, labels, properties)
    SELECT id, ARRAY['Organization'], '{"name":null}' FROM reserved;
    ASSERT (SELECT id = '3' FROM gql.execute(g,
            'MATCH (p),(o) WHERE GRAPH_ID(p) = 1 AND GRAPH_ID(o) = 2
             INSERT (p)-[e:MEMBER_OF {since: 2020, weight: 2.5}]->(o) RETURN GRAPH_ID(e)')
            AS t(id gql.graphid));

    FOR statement IN SELECT * FROM (VALUES
        ('INSERT (n:Person) RETURN GRAPH_ID(n)'),
        ('INSERT (n:Person {name: ''a'', age: 2147483648}) RETURN GRAPH_ID(n)'),
        ('INSERT (n:Person {name: ''a'', active: ''true''}) RETURN GRAPH_ID(n)'),
        ('INSERT (n:Person&Staff {name: ''a''}) RETURN GRAPH_ID(n)'),
        ('INSERT (n:person {name: ''a''}) RETURN GRAPH_ID(n)'),
        ('MATCH (n:Person) REMOVE n.name RETURN GRAPH_ID(n)'),
        ('MATCH (p),(o) WHERE GRAPH_ID(p) = 1 AND GRAPH_ID(o) = 2
          INSERT (p)-[e:MEMBER_OF {since: 1.5}]->(o) RETURN GRAPH_ID(e)'),
        ('MATCH (p),(o) WHERE GRAPH_ID(p) = 1 AND GRAPH_ID(o) = 2
          INSERT (p)-[e:Membership {since: 2020}]->(o) RETURN GRAPH_ID(e)')
    ) AS cases(s) LOOP
        BEGIN
            PERFORM * FROM gql.execute(g, statement) AS t(id gql.graphid);
            RAISE EXCEPTION 'accepted an invalid GQL write: %', statement;
        EXCEPTION WHEN check_violation THEN
            GET STACKED DIAGNOSTICS name = CONSTRAINT_NAME;
            ASSERT name = 'gql_graph_type';
        END;
    END LOOP;
    BEGIN
        UPDATE "TypedGraph".nodes SET labels = ARRAY['Person'] WHERE id = '2';
        RAISE EXCEPTION 'relabeling escaped the required property check';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE "TypedGraph".edges SET label = 'member_of' WHERE id = '3';
        RAISE EXCEPTION 'SQL edge update accepted an undeclared label';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    ASSERT (SELECT count(*) FROM "TypedGraph"._ids) = 3;
    ASSERT (SELECT weight = 2.5 FROM gql.query(g,
            'MATCH ()-[e:MEMBER_OF]->() RETURN CAST(e.weight AS DECIMAL)') AS t(weight numeric));
    BEGIN
        PERFORM * FROM gql.execute(g,
            'MATCH (o),(p) WHERE GRAPH_ID(o) = 2 AND GRAPH_ID(p) = 1
             INSERT (o)-[e:MEMBER_OF {since: 2020}]->(p) RETURN GRAPH_ID(e)') AS t(id gql.graphid);
        RAISE EXCEPTION 'a reversed typed edge passed GQL INSERT';
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS name = CONSTRAINT_NAME;
        ASSERT name = 'edge_source_type';
    END;
    BEGIN
        INSERT INTO "TypedGraph"._ids (kind) VALUES ('e') RETURNING id INTO bad_id;
        INSERT INTO "TypedGraph".edges (id, source, target, label, properties)
            VALUES (bad_id, '1', '1', 'MEMBER_OF', '{"since":2020}');
        RAISE EXCEPTION 'SQL edge INSERT accepted a wrong target type';
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS name = CONSTRAINT_NAME;
        ASSERT name = 'edge_target_type';
    END;
    BEGIN
        UPDATE "TypedGraph".nodes SET labels = ARRAY['Person'], properties = '{"name":"new"}' WHERE id = '2';
        RAISE EXCEPTION 'SQL relabel invalidated a typed target';
    EXCEPTION WHEN restrict_violation THEN
        GET STACKED DIAGNOSTICS name = CONSTRAINT_NAME;
        ASSERT name = 'edge_target_type';
    END;

    SELECT string_agg(format('(:L%s)', i), ',') INTO labels FROM generate_series(1, 63) AS i;
    SELECT string_agg(format('p%s :: STRING', i), ',') INTO properties FROM generate_series(1, 64) AS i;
    PERFORM gql.execute_ddl(rpad(format('CREATE GRAPH at_limit { %s, (:Last {%s}) }',
                                      labels, properties), 65536));
    ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'at_limit');
    PERFORM gql.execute_ddl('DROP GRAPH at_limit');

    FOR statement, expected IN SELECT * FROM (VALUES
        ('CREATE GRAPH rejected', '42000'),
        ('CREATE GRAPH rejected TYPED;', '42000'),
        ('CREATE GRAPH rejected DROP GRAPH rejected', '42000'),
        ('CREATE GRAPH rejected {,}', '42601'),
        ('CREATE GRAPH rejected { (:A), }', '42601'),
        ('CREATE GRAPH rejected ANY {}', '0A000'),
        ('CREATE GRAPH TYPE rejected', '42601'),
        ('CREATE GRAPH rejected { (:A), (:A) }', '42710'),
        ('CREATE GRAPH rejected { (:A & A) }', '42710'),
        ('CREATE GRAPH rejected { (:A & B), (IS B & A) }', '42710'),
        ('CREATE GRAPH rejected { NODE TYPE Name (:A), VERTEX Name (:B) }', '42710'),
        ('CREATE GRAPH rejected { NODE Name (alias :A), (alias :B) }', '42710'),
        ('CREATE GRAPH rejected { (Name :A), NODE Name (:B) }', '42710'),
        ('CREATE GRAPH rejected { NODE Name (:A & B), VERTEX Other (IS B & A) }', '42710'),
        ('CREATE GRAPH rejected { (name)-[:E]->(), NODE Name (:A) }', '42704'),
        ('CREATE GRAPH rejected { NODE Name (:A), ()-[:E]->(A) }', '42704'),
        ('CREATE GRAPH rejected { NODE Name (:A), (:Name)-[:E]->() }', '42704'),
        ('CREATE GRAPH rejected { NODE Name (alias :A), (Name)-[:E]->() }', '42704'),
        ('CREATE GRAPH rejected { ()- [:E]->() }', '42601'),
        ('CREATE GRAPH rejected { ()-[:E] /* split */ ->() }', '42601'),
        ('CREATE GRAPH rejected { NODE Name (:A)-[:E]->() }', '0A000'),
        ('CREATE GRAPH rejected { NODE TYPE Name LABEL A, VERTEX Name (:B) }', '42710'),
        ('CREATE GRAPH rejected { NODE LABEL A AS Alias, NODE Alias (:B) }', '42710'),
        ('CREATE GRAPH rejected { NODE LABELS A & B, (IS B & A) }', '42710'),
        ('CREATE GRAPH rejected { NODE IS A & A }', '42710'),
        ('CREATE GRAPH rejected { NODE LABEL A & B }', '42601'),
        ('CREATE GRAPH rejected { (), NODE TYPE Blank {p STRING} AS alias }', '42710'),
        ('CREATE GRAPH rejected { NODE TYPE }', '42601'),
        ('CREATE GRAPH rejected { NODE TYPE (:A) }', '42601'),
        ('CREATE GRAPH rejected { NODE TYPE "A B" (:A), NODE TYPE `A B` (:B) }', '42710'),
        ('CREATE GRAPH rejected { NODE IMPLIES {p STRING} }', '42601'),
        ('CREATE GRAPH rejected { (IMPLIES {p STRING}) }', '42601'),
        ('CREATE GRAPH rejected { NODE IMPLIES }', '42601'),
        ('CREATE GRAPH rejected { (IMPLIES) }', '42601'),
        ('CREATE GRAPH rejected { NODE => }', '42601'),
        ('CREATE GRAPH rejected { NODE TYPE => AS Alias }', '42601'),
        ('CREATE GRAPH rejected { (=>), NODE Blank IMPLIES {p STRING} }', '42710'),
        ('CREATE GRAPH rejected { (=> {p STRING, p STRING}) }', '42710'),
        ('CREATE GRAPH rejected { (=> {p STRING}), (:B {p INTEGER}) }', '42804'),
        ('CREATE GRAPH rejected { NODE LABEL A IMPLIES p STRING }', '42601'),
        ('CREATE GRAPH rejected { (:A => B) }', '42601'),
        ('CREATE GRAPH rejected { (:A & A IMPLIES :B) }', '42710'),
        ('CREATE GRAPH rejected { (:A IMPLIES :B & B) }', '42710'),
        ('CREATE GRAPH rejected { (=> :A & A) }', '42710'),
        ('CREATE GRAPH rejected { (:A & B IMPLIES :B & C) }', '42710'),
        ('CREATE GRAPH rejected { (:A & B IMPLIES :C), NODE :B & A => :D }', '42710'),
        ('CREATE GRAPH rejected { (:A IMPLIES :B), NODE :B => :A }', '42710'),
        ('CREATE GRAPH rejected { (:B & A), NODE :A IMPLIES :B }', '42710'),
        ('CREATE GRAPH rejected { (:A), (:A IMPLIES :B) }', '42710'),
        ('CREATE GRAPH rejected { (:A IMPLIES :B), (:A) }', '42710'),
        ('CREATE GRAPH rejected { (:A & B =>), NODE LABELS B & A }', '42710'),
        ('CREATE GRAPH rejected { (:A IMPLIES :B), NODE LABEL A => }', '42710'),
        ('CREATE GRAPH rejected { (:A IMPLIES :B), (:B & A => :C) }', '42710'),
        ('CREATE GRAPH rejected { (:B & A), NODE => :A & B }', '42710'),
        ('CREATE GRAPH rejected { (=> :A & B), NODE :B & A => :C }', '42710'),
        ('CREATE GRAPH rejected { NODE :B & A => :C, (=> :A & B) }', '42710'),
        ('CREATE GRAPH rejected { (=> :A & B), (:A)-[:LINK]->() }', '42704'),
        ('CREATE GRAPH rejected { (:A IMPLIES :B), (:B)-[:LINK]->() }', '42704'),
        ('CREATE GRAPH rejected { (:A IMPLIES :B), (:B => :A)-[:LINK]->() }', '42704'),
        ('CREATE GRAPH rejected { (:A IMPLIES :B), ()-[:LINK]->(=> :A & B) }', '42704'),
        ('CREATE GRAPH rejected { (:A IMPLIES :B), (:A IMPLIES)-[:LINK]->() }', '42704'),
        ('CREATE GRAPH rejected { (:A =>), ()-[:LINK]->(:A => :B) }', '42704'),
        ('CREATE GRAPH rejected { (:A =>), ()-[:LINK]->(:A => {p STRING}) }', '0A000'),
        ('CREATE GRAPH rejected { (:A), (:A =>)-[:LINK]->() }', '42704'),
        ('CREATE GRAPH rejected { (:A), ()-[:LINK]->(LABEL IMPLIES :A) }', '0A000'),
        ('CREATE GRAPH rejected { (:A), (=> {p STRING})-[:LINK]->() }', '0A000'),
        ('CREATE GRAPH rejected { (:A), ()-[:LINK]->(=>) }', '42704'),
        ('CREATE GRAPH rejected { (:A IMPLIES :B), ()-[:LINK]->(:A => :A) }', '42710'),
        ('CREATE GRAPH rejected { (:A => :B)-[:LINK]->(), (:A IMPLIES :B), (:A IMPLIES :C) }', '42710'),
        ('CREATE GRAPH rejected { NODE :A {p STRING}, (:B {p INTEGER}) }', '42804'),
        ('CREATE GRAPH rejected { NODE Name :A AS Alias, DIRECTED EDGE :E CONNECTING (Name TO Alias) }', '42704'),
        ('CREATE GRAPH rejected { NODE Name :A AS Alias, (alias)-[:E]->() }', '42704'),
        ('CREATE GRAPH rejected { NODE A (:A), EDGE `Same` ()-[:E]->(), DIRECTED RELATIONSHIP TYPE `Same` :F CONNECTING (A TO A) }', '42710'),
        ('CREATE GRAPH rejected { NODE A (:A), EDGE First (:A)-[=> :E]->(), DIRECTED EDGE `Second` :E IMPLIES CONNECTING (A TO A) }', '42710'),
        ('CREATE GRAPH rejected { NODE A (:A), DIRECTED EDGE `IMPLIES` :E CONNECTING (A TO A), EDGE `IMPLIES` ()-[:F]->() }', '42710'),
        ('CREATE GRAPH rejected { NODE A (:A), DIRECTED EDGE LABELS LABEL `IMPLIES` CONNECTING (A TO A), EDGE LABELS ()-[:F]->() }', '42710'),
        ('CREATE GRAPH rejected { (:A), EDGE OnlyEdge (:A)-[:E]->(), ()-[:F]->(OnlyEdge) }', '42704'),
        ('CREATE GRAPH rejected { (:A), EDGE OnlyEdge (:A) }', '42601'),
        ('CREATE GRAPH rejected { (:A), EDGE OnlyEdge (:A)-[]->() }', '42601'),
        ('CREATE GRAPH rejected { (:A), DIRECTED EDGE OnlyEdge (:A)-[:E =>]-() }', '42601'),
        ('CREATE GRAPH rejected { (:A), UNDIRECTED EDGE OnlyEdge (:A)~[:E]~() }', '0A000'),
        ('CREATE GRAPH rejected { NODE A (:A), DIRECTED EDGE :E CONNECTING (A TO a) }', '42704'),
        ('CREATE GRAPH rejected { DIRECTED EDGE :E CONNECTING (Name -> alias), NODE Name (alias :A) }', '42704'),
        ('CREATE GRAPH rejected { NODE A (:A), DIRECTED EDGE :E CONNECTING (:A TO A) }', '42601'),
        ('CREATE GRAPH rejected { NODE A (:A), DIRECTED EDGE Missing CONNECTING (A TO A) }', '42601'),
        ('CREATE GRAPH rejected { NODE A (:A), EDGE :E CONNECTING (A TO A) }', '42601'),
        ('CREATE GRAPH rejected { NODE A (:A), UNDIRECTED EDGE :E IMPLIES CONNECTING (A TO A) }', '0A000'),
        ('CREATE GRAPH rejected { NODE A (:A), DIRECTED EDGE :E & F CONNECTING (A TO A) }', '42601'),
        ('CREATE GRAPH rejected { NODE A (:A), DIRECTED EDGE LABEL Key IMPLIES LABEL E CONNECTING (A TO A) }', '42601'),
        ('CREATE GRAPH rejected { NODE A (:A), DIRECTED EDGE TYPE => {p STRING} CONNECTING (A TO A) }', '42601'),
        ('CREATE GRAPH rejected { (:A), (:A)-[IMPLIES]->() }', '42601'),
        ('CREATE GRAPH rejected { (:A), (:A)-[:E => :E]->() }', '42601'),
        ('CREATE GRAPH rejected { (:A), (:A)-[=> :E & F]->() }', '42601'),
        ('CREATE GRAPH rejected { (:A & B), (:A)-[:LINK]->() }', '42704'),
        ('CREATE GRAPH rejected { (:A), EDGE Link ()-[:LINK & OTHER]->(:A) }', '42601'),
        ('CREATE GRAPH rejected { (:A {p :: STRING, p :: STRING}) }', '42710'),
        ('CREATE GRAPH rejected { (:A), ()-[:E IMPLIES {p STRING, p STRING}]->() }', '42710'),
        ('CREATE GRAPH rejected { NODE A (:A {p :: STRING}), DIRECTED EDGE `IMPLIES` => :E {p :: INTEGER} CONNECTING (A TO A) }', '42804'),
        ('CREATE GRAPH rejected { (:A {p :: UUID}) }', '0A000'),
        ('CREATE GRAPH rejected { (:A), (:`Unknown`)-[:LINK]->() }', '42704'),
        ('CREATE GRAPH rejected { (:A), ()-[:LINK]->(:a) }', '42704'),
        ('CREATE GRAPH rejected { (:A {p :: STRING})-[:LINK]->() }', '0A000'),
        ('CREATE GRAPH rejected { ({p STRING})-[:LINK]->() }', '0A000'),
        ('CREATE GRAPH rejected { ()-[{p STRING}]->() }', '42601'),
        ('CREATE GRAPH rejected { (:A), (:A)-[:LINK]->(:A), ()-[:LINK]->(:A) }', '42710'),
        ('CREATE GRAPH rejected GRAPH { (:A), ()<-[IS LINK]-(:a) }', '42704'),
        ('CREATE GRAPH rejected PROPERTY GRAPH { (:A), (:A)<-[IS LINK]->(:A) }', '42601'),
        ('CREATE GRAPH rejected ANY; DROP GRAPH TypedGraph', '0A000'),
        ('CREATE GRAPH TYPE rejected { (:A), (:`Unknown`)-[:LINK]->() }', '42704'),
        (format('CREATE GRAPH rejected { %s, (:A), ()-[:E]->() }', labels), '54000'),
        (format('CREATE GRAPH rejected { (:A {%s, extra :: STRING}) }', properties), '54000'),
        (format('CREATE GRAPH rejected { (:%s) }',
                (SELECT string_agg('L' || i, ' & ') FROM generate_series(1, 17) AS i)), '54000'),
        (format('CREATE GRAPH rejected { (:Key IMPLIES :%s) }',
                (SELECT string_agg('L' || i, ' & ') FROM generate_series(1, 16) AS i)), '54000'),
        ('CREATE GRAPH rejected ANY' || repeat(' ', 65536), '54000')
    ) AS cases(s,c) LOOP
        BEGIN
            PERFORM gql.execute_ddl(statement);
            RAISE EXCEPTION 'accepted an invalid graph definition';
        EXCEPTION WHEN SQLSTATE '42000' OR feature_not_supported OR program_limit_exceeded THEN
            ASSERT SQLSTATE = expected, format('%s: expected %s, got %s', left(statement, 100), expected, SQLSTATE);
        END;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM pg_namespace WHERE nspname = 'rejected');
END;
$$;

SELECT gql.execute_ddl($gql$
    CREATE GRAPH Member {
        DIRECTED EDGE TYPE Member :Member IMPLIES CONNECTING (active TO entry),
        RELATIONSHIP member (LABELS Active & Person)<-[IMPLIES :BACK]-(member),
        DIRECTED RELATIONSHIP TYPE LABELS LABELS CONNECTING (member -> active),
        DIRECTED EDGE LABEL LABEL CONNECTING CONNECTING (member TO entry),
        DIRECTED EDGE LABELS LABEL `IMPLIES` CONNECTING (member TO entry),
        DIRECTED EDGE LABELS LABEL => CONNECTING (member TO entry),
        DIRECTED EDGE TYPE => IS Anonymous CONNECTING (member TO entry),
        DIRECTED EDGE `IS` iMpLiEs LABEL NamedKeyword CONNECTING (member TO entry),
        NODE TYPE Member LABELS Person & Active AS active,
        VERTEX member IS Team,
        NODE TYPE :Member AS entry,
        (:Person),
        NODE LABEL LABEL AS label_kind,
        VERTEX LABELS LABEL `AS`,
        NODE TYPE `Type` :"Type" AS type_kind,
        NODE `Is` (pattern_kind :Pattern),
        (label_kind)-[:KEYWORDS]->(LABELS),
        (type_kind)-[:KEYWORD_TYPE]->(pattern_kind)
    }
$gql$) \gset
DO $$
DECLARE edge_label text;
BEGIN
    ASSERT (SELECT id = '3' FROM gql.execute('Member',
        'INSERT (:Active&Person)-[e:Member]->(:Member) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('Member',
        'INSERT (:Team)-[e:BACK]->(:Person&Active) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('Member',
        'INSERT (:Team)-[e:LABELS]->(:Person&Active) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('Member',
        'INSERT (:Team)-[e:CONNECTING]->(:Member) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    FOREACH edge_label IN ARRAY ARRAY['IMPLIES', 'LABEL', 'Anonymous', 'NamedKeyword'] LOOP
        ASSERT EXISTS (SELECT FROM gql.execute('Member',
            format('INSERT (:Team)-[e:`%s`]->(:Member) RETURN GRAPH_ID(e)', edge_label)) AS t(id gql.graphid)),
            edge_label;
    END LOOP;
    ASSERT EXISTS (SELECT FROM gql.execute('Member',
        'INSERT (:LABEL)-[e:KEYWORDS]->(:`AS`) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('Member',
        'INSERT (:`Type`)-[e:KEYWORD_TYPE]->(:Pattern) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    BEGIN
        PERFORM * FROM gql.execute('Member',
            'INSERT (:Person)-[e:Member]->(:Member) RETURN GRAPH_ID(e)') AS t(id gql.graphid);
        RAISE EXCEPTION 'a named source accepted a subset of its declared labels';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
END $$;
SELECT gql.execute_ddl('DROP GRAPH Member') \gset

SELECT gql.execute_ddl($gql$
    CREATE GRAPH key_context {
        (implied_kind)-[:KEYWORD]->(LABEL),
        (LABEL)-[:DECLARED]->(alias_kind),
        NODE LABEL `IS` AS implied_kind,
        NODE TYPE `IMPLIES` (LABEL :NamedKey),
        NODE KeywordType (alias_kind LABEL AliasKey IMPLIES :AliasExtra),
        NODE LABEL LABEL IMPLIES :PhraseExtra,
        NODE TYPE LABELS LABEL `AS` IMPLIES :PhraseFlag,
        (LABEL `IMPLIES`)
    }
$gql$) \gset
DO $$
DECLARE
    implied text;
BEGIN
    ASSERT EXISTS (SELECT FROM gql.execute('key_context',
        'INSERT (:`IS`)-[e:KEYWORD]->(:NamedKey) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('key_context',
        'INSERT (:NamedKey)-[e:DECLARED]->(:AliasKey&AliasExtra) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('key_context',
        'INSERT (:LABEL&PhraseExtra), (:PhraseFlag&`AS`), (n:`IMPLIES`) RETURN LABELS(n)')
        AS t(labels text[]) WHERE labels = ARRAY['IMPLIES']);

    SELECT string_agg('L' || i, ' & ') INTO implied FROM generate_series(1, 15) AS i;
    PERFORM gql.execute_ddl(format('CREATE GRAPH label_limit { (:Key => :%s) }', implied));
    ASSERT EXISTS (SELECT FROM gql.execute('label_limit',
        format('INSERT (n:Key & %s) RETURN LABELS(n)', implied)) AS t(labels text[])
        WHERE cardinality(labels) = 16);
    PERFORM gql.execute_ddl('DROP GRAPH label_limit');
END $$;
SELECT gql.execute_ddl('DROP GRAPH key_context') \gset

SELECT gql.execute_ddl($gql$
    CREATE GRAPH keyless {
        (keyword_kind)-[:CONTEXT]->(Named),
        ()-[:FREE_SOURCE]->(:B),
        (:C & A)-[:`EXACT`]->(phrase),
        DIRECTED EDGE LABEL BY_ALIAS CONNECTING (LABEL TO phrase),
        (=> :B),
        NODE `IMPLIES` :Keyword AS keyword_kind,
        NODE TYPE => LABEL Fresh,
        VERTEX TYPE `IS` IMPLIES LABELS Phase & Done AS phrase,
        NODE Named => :Named,
        NODE Pattern (LABEL IMPLIES LABELS A & C),
        (:A),
        ()
    }
$gql$) \gset
DO $$ BEGIN
    ASSERT EXISTS (SELECT FROM gql.execute('keyless',
        'INSERT (:Keyword)-[e:CONTEXT]->(:Named) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('keyless',
        'INSERT (:Fresh)-[e:FREE_SOURCE]->(:B) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('keyless',
        'INSERT (:C&A)-[e:`EXACT`]->(:Phase&Done) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('keyless',
        'INSERT (:A&C)-[e:BY_ALIAS]->(:Done&Phase) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    BEGIN
        PERFORM * FROM gql.execute('keyless',
            'INSERT (:A)-[e:`EXACT`]->(:Done&Phase) RETURN GRAPH_ID(e)') AS t(id gql.graphid);
        RAISE EXCEPTION 'a keyless type reference accepted a subset of its implied labels';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
END $$;
SELECT gql.execute_ddl('DROP GRAPH keyless') \gset

SELECT gql.execute_ddl($gql$
    CREATE GRAPH key_only {
        (:A & B IMPLIES {p STRING NOT NULL}),
        (:Bare =>),
        NODE LABEL Phrase IMPLIES,
        NODE LABEL TypedPhrase IMPLIES {p STRING NOT NULL},
        NODE TYPE NamedPattern (LABEL IS Pattern => {p STRING NOT NULL}),
        NODE TYPE `IMPLIES` (member LABEL Named IMPLIES),
        NODE TYPE NamedPhrase LABELS `AS` & Part => AS phrase_kind,
        NODE LABEL LABEL => AS Explicit,
        NODE `IS` LABEL `IMPLIES` AS Literal,
        NODE LABELS `IS` AS literal_kind,
        NODE TYPE Blank (),
        (:B),
        (:A & B & Extra),
        DIRECTED EDGE LABEL BY_ALIAS CONNECTING (LABEL TO phrase_kind),
        DIRECTED EDGE LABEL FROM_BLANK CONNECTING (Blank TO Explicit),
        (literal_kind)-[:KEYWORD]->(Literal),
        (member)-[:BARE]->(:Bare),
        (:B & A)-[:LINK]->(:Phrase),
        ()-[:FREE]->()
    }
$gql$) \gset
DO $$
DECLARE statement text;
BEGIN
    ASSERT EXISTS (SELECT FROM gql.execute('key_only',
        'INSERT (n:B&A {p: ''value''})-[:LINK]->(:Phrase) RETURN LABELS(n)')
        AS t(labels text[]) WHERE labels = ARRAY['A', 'B']);
    ASSERT EXISTS (SELECT FROM gql.execute('key_only',
        'INSERT (:Pattern {p: ''value''})-[e:BY_ALIAS]->(:Part&`AS`) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('key_only',
        'INSERT ()-[e:FROM_BLANK]->(:LABEL) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('key_only',
        'INSERT (:`IS`)-[e:KEYWORD]->(:`IMPLIES`) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('key_only',
        'INSERT (:Named)-[e:BARE]->(:Bare) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('key_only',
        'INSERT (:TypedPhrase {p: ''value''})-[e:FREE]->() RETURN GRAPH_ID(e)') AS t(id gql.graphid));

    BEGIN
        PERFORM * FROM gql.execute('key_only', 'INSERT (n:A&B) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'a property-only implication did not enforce NOT NULL';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    FOR statement IN SELECT s FROM (VALUES
        ('INSERT (:B)-[e:LINK]->(:Phrase) RETURN GRAPH_ID(e)'),
        ('INSERT (:A&B&Extra)-[e:LINK]->(:Phrase) RETURN GRAPH_ID(e)'),
        ('INSERT ()-[e:LINK]->(:Phrase) RETURN GRAPH_ID(e)'),
        ('INSERT (:Bare)-[e:FROM_BLANK]->(:LABEL) RETURN GRAPH_ID(e)')
    ) AS cases(s) LOOP
        BEGIN
            PERFORM * FROM gql.execute('key_only', statement) AS t(id gql.graphid);
            RAISE EXCEPTION 'accepted an invalid endpoint for %', statement;
        EXCEPTION WHEN foreign_key_violation THEN NULL;
        END;
    END LOOP;
END $$;
SELECT gql.execute_ddl('DROP GRAPH key_only') \gset

SELECT gql.execute_ddl($gql$
    CREATE GRAPH endpoint_implications {
        (:Person & Employee IMPLIES LABELS Active & Staff)-[:ASSIGNED]->(=> IS Domestic & Team),
        DIRECTED EDGE TYPE Back (=> :Team & Domestic)<-[=> :REPORTS]-(:Employee & Person => :Staff & Active),
        (LABEL `IMPLIES`)-[:KEYWORD]->(other_kind),
        (other_kind)<-[:KEYWORD_BACK]-(LABEL `IMPLIES` IMPLIES),
        NODE EmployeeType (employee :Employee & Person => :Active & Staff {name STRING NOT NULL}),
        NODE TeamType :Team & Domestic,
        NODE OtherType (other_kind :Other),
        (:`IMPLIES` =>),
        (:Person & Employee & Staff),
        (:Person & Employee & Active & Staff & Extra),
        (:Team)
    }
$gql$) \gset
DO $$
DECLARE
    statement text;
    expected_constraint text;
    violated_constraint text;
BEGIN
    FOR statement IN SELECT s FROM (VALUES
        ('INSERT (:Employee&Person&Active&Staff {name: ''Ana''})-[e:ASSIGNED]->(:Team&Domestic) RETURN GRAPH_ID(e)'),
        ('INSERT (:Employee&Person&Active&Staff {name: ''Ana''})-[e:REPORTS]->(:Team&Domestic) RETURN GRAPH_ID(e)'),
        ('INSERT (:`IMPLIES`)-[e:KEYWORD]->(:Other) RETURN GRAPH_ID(e)'),
        ('INSERT (:`IMPLIES`)-[e:KEYWORD_BACK]->(:Other) RETURN GRAPH_ID(e)')
    ) AS cases(s) LOOP
        ASSERT EXISTS (SELECT FROM gql.execute('endpoint_implications', statement) AS t(id gql.graphid));
    END LOOP;
    FOR statement, expected_constraint IN SELECT * FROM (VALUES
        ('INSERT (:Employee&Person&Staff)-[e:ASSIGNED]->(:Domestic&Team) RETURN GRAPH_ID(e)', 'edge_source_type'),
        ('INSERT (:Employee&Person&Active&Staff&Extra)-[e:REPORTS]->(:Domestic&Team) RETURN GRAPH_ID(e)', 'edge_source_type'),
        ('INSERT (:Employee&Person&Active&Staff {name: ''Ana''})-[e:REPORTS]->(:Team) RETURN GRAPH_ID(e)', 'edge_target_type')
    ) AS cases(s, c) LOOP
        BEGIN
            PERFORM * FROM gql.execute('endpoint_implications', statement) AS t(id gql.graphid);
            RAISE EXCEPTION 'accepted an invalid endpoint for %', statement;
        EXCEPTION WHEN foreign_key_violation THEN
            GET STACKED DIAGNOSTICS violated_constraint = CONSTRAINT_NAME;
            ASSERT violated_constraint = expected_constraint;
        END;
    END LOOP;
END $$;
SELECT gql.execute_ddl('DROP GRAPH endpoint_implications') \gset

DO $$
DECLARE
    declaration text;
    endpoint text;
    property text;
BEGIN
    FOR declaration, endpoint, property IN SELECT * FROM (VALUES
        ('()', '()', ''),
        ('(blank)', '(blank)', ''),
        ('NODE TYPE Bare ()', '(Bare)', ''),
        ('NODE Bare', '(Bare)', ''),
        ('NODE TYPE LABEL AS blank', '(blank)', ''),
        ('(LABEL {note STRING NOT NULL})', '(LABEL)', '{note: ''value''}'),
        ('VERTEX TYPE {note STRING NOT NULL} AS blank', '(blank)', '{note: ''value''}'),
        ('({note STRING NOT NULL})', '()', '{note: ''value''}'),
        ('(=> {note STRING NOT NULL})', '()', '{note: ''value''}'),
        ('(implied_kind => {note STRING NOT NULL})', '(implied_kind)', '{note: ''value''}'),
        ('(LABEL => {note STRING NOT NULL})', '(LABEL)', '{note: ''value''}'),
        ('VERTEX TYPE => {note STRING NOT NULL} AS blank', '(blank)', '{note: ''value''}'),
        ('NODE TYPE `IMPLIES` => {note STRING NOT NULL} AS implied_kind', '(implied_kind)', '{note: ''value''}'),
        ('(=>)', '()', ''),
        ('(blank IMPLIES)', '(blank)', ''),
        ('NODE Named IMPLIES AS blank', '(blank)', '')
    ) AS cases(d, e, p) LOOP
        PERFORM gql.execute_ddl(format('CREATE GRAPH empty_shape { %s, %s-[:LINK]->() }',
                                       declaration, endpoint));
        ASSERT EXISTS (SELECT FROM gql.execute('empty_shape',
            format('INSERT (%s)-[e:LINK]->(%s) RETURN GRAPH_ID(e)', property, property))
            AS t(id gql.graphid)), declaration;
        PERFORM gql.execute_ddl('DROP GRAPH empty_shape');
    END LOOP;
END $$;

BEGIN;
DO $$
DECLARE
    loop_id gql.graphid;
    authority text;
BEGIN
    ASSERT (SELECT label = 'FREE' FROM gql.execute('TypedGraph',
        'MATCH ()-[e]->() WHERE GRAPH_ID(e) = 3 SET e:FREE, e = {} RETURN LABEL(e)') AS t(label text));
    UPDATE "TypedGraph".nodes SET labels = ARRAY['Person'], properties = '{"name":"relabeled"}' WHERE id = '2';
    ASSERT (SELECT label = 'LEADS' FROM gql.execute('TypedGraph',
        'MATCH ()-[e:FREE]->() SET e:LEADS RETURN LABEL(e)') AS t(label text));
    BEGIN
        PERFORM FROM gql.execute('TypedGraph',
            'MATCH (a)-[e:LEADS]->() SET a.name = ''rollback'', e:MENTIONS RETURN LABEL(e)') AS t(label text);
        RAISE EXCEPTION 'edge relabel failed to install its new target type';
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
        ASSERT authority = 'edge_target_type';
    END;
    ASSERT (SELECT label = 'LEADS' FROM "TypedGraph"._edge_type_keys WHERE id = '3');
    ASSERT NOT EXISTS (SELECT FROM "TypedGraph".nodes WHERE properties->>'name' = 'rollback');
    loop_id := gql.create_edge('TypedGraph', '2', '2', 'LEADS');
    ASSERT gql.delete_edge('TypedGraph', loop_id);
    ASSERT NOT EXISTS (SELECT FROM "TypedGraph"._edge_type_keys WHERE id = loop_id);
    ALTER TABLE "TypedGraph".edges DISABLE TRIGGER "00_edge_type_key";
    BEGIN
        PERFORM gql.create_edge('TypedGraph', '1', '2', 'FREE');
        RAISE EXCEPTION 'a native edge without an exact key row passed referential integrity';
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
        ASSERT authority = 'gql_edge_type_key';
    END;
END;
$$;
ROLLBACK;

BEGIN;
SELECT gql.execute_ddl('DROP GRAPH TypedGraph') \gset
DO $$ BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'TypedGraph');
END $$;
ROLLBACK;
DO $$ BEGIN
    ASSERT (SELECT count(*) FROM "TypedGraph".nodes) = 2;
    ASSERT (SELECT count(*) FROM pg_constraint WHERE conname = 'gql_graph_type' AND
            conrelid IN ('"TypedGraph".nodes'::regclass, '"TypedGraph".edges'::regclass)
            AND convalidated) = 2;
END $$;

ALTER TABLE "TypedGraph".nodes ENABLE ROW LEVEL SECURITY;
ALTER TABLE "TypedGraph".nodes FORCE ROW LEVEL SECURITY;
CREATE POLICY visible_person ON "TypedGraph".nodes USING (labels = ARRAY['Person']);
ALTER TABLE "TypedGraph".edges ENABLE ROW LEVEL SECURITY;
ALTER TABLE "TypedGraph".edges FORCE ROW LEVEL SECURITY;
CREATE POLICY visible_edge ON "TypedGraph".edges USING (true);
GRANT USAGE ON SCHEMA "TypedGraph" TO gql_ddl_writer;
GRANT SELECT ON "TypedGraph"._graph, "TypedGraph".nodes, "TypedGraph".edges TO gql_ddl_writer;
GRANT UPDATE (properties) ON "TypedGraph".nodes, "TypedGraph".edges TO gql_ddl_writer;
SET ROLE gql_ddl_writer;
DO $$
DECLARE
    source text;
    state text;
BEGIN
    FOR source IN VALUES ('CREATE GRAPH rejected ANY'),
                         ('CREATE GRAPH IF NOT EXISTS TypedGraph ANY'),
                         ('CREATE OR REPLACE GRAPH TypedGraph ANY'),
                         ('DROP GRAPH TypedGraph'),
                         ('DROP GRAPH IF EXISTS TypedGraph')
    LOOP
        BEGIN
            PERFORM gql.request(source);
            RAISE EXCEPTION 'a catalog request bypassed graph privileges: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE;
            ASSERT state = '42000', state || ': ' || source;
        END;
    END LOOP;
    ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'TypedGraph');
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'rejected');
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH rejected ANY');
        RAISE EXCEPTION 'GQL DDL bypassed the database CREATE privilege';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH IF NOT EXISTS TypedGraph ANY');
        RAISE EXCEPTION 'conditional GQL DDL bypassed the database CREATE privilege';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('DROP GRAPH IF EXISTS TypedGraph');
        RAISE EXCEPTION 'GQL DDL bypassed graph ownership';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.query('TypedGraph',
            'MATCH ()-[e:MEMBER_OF]->() RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT (SELECT id = '1' FROM gql.execute('TypedGraph',
            'MATCH (n:Person) SET n.age = 21 RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    BEGIN
        PERFORM * FROM gql.execute('TypedGraph',
            'MATCH (n:Person) SET n.extra = 1 RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'an undeclared node property passed under forced RLS';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE "TypedGraph".edges SET properties = '{"since":null}' WHERE id = '3';
        RAISE EXCEPTION 'a null required edge property passed under forced RLS';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
END;
$$;
RESET ROLE;
BEGIN;
SELECT format('GRANT CREATE ON DATABASE %I TO gql_ddl_writer', current_database()) \gexec
SET LOCAL ROLE gql_ddl_writer;
DO $$
DECLARE state text;
BEGIN
    BEGIN
        PERFORM gql.request('CREATE GRAPH rejected ANY CREATE OR REPLACE GRAPH TypedGraph ANY');
        RAISE EXCEPTION 'a catalog request replaced a graph owned by another role';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE;
        ASSERT state = '42000', state;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'rejected'),
        'ownership failure rolls back the preceding create';
    BEGIN
        PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH TypedGraph ANY');
        RAISE EXCEPTION 'direct catalog DDL replaced a graph owned by another role';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
ROLLBACK;
SET ROLE gql_ddl_owner;
ALTER POLICY visible_person ON "TypedGraph".nodes USING (id = '1');
ALTER POLICY visible_edge ON "TypedGraph".edges USING (id <> '3');
GRANT SELECT ON "TypedGraph"._edge_type_keys TO gql_ddl_writer;
GRANT SELECT, INSERT (kind) ON "TypedGraph"._ids TO gql_ddl_writer;
GRANT USAGE ON SEQUENCE "TypedGraph".id_seq TO gql_ddl_writer;
GRANT UPDATE (id, labels) ON "TypedGraph".nodes TO gql_ddl_writer;
GRANT INSERT ON "TypedGraph".edges TO gql_ddl_writer;
SET ROLE gql_ddl_writer;
DO $$
DECLARE
    authority text;
BEGIN
    ASSERT NOT EXISTS (SELECT FROM "TypedGraph".edges);
    ASSERT NOT EXISTS (SELECT FROM "TypedGraph"._edge_type_keys);
    BEGIN
        UPDATE "TypedGraph".nodes SET labels = ARRAY['Organization'], properties = '{}' WHERE id = '1';
        RAISE EXCEPTION 'a hidden incident edge lost its source type';
    EXCEPTION WHEN restrict_violation THEN
        GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
        ASSERT authority = 'edge_source_type';
    END;
    BEGIN
        PERFORM gql.create_edge('TypedGraph', '1', '2', 'MENTIONS');
        RAISE EXCEPTION 'a typed edge used an RLS-hidden endpoint';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
    ASSERT EXISTS (SELECT FROM gql.execute('TypedGraph',
        'MATCH (a) WHERE GRAPH_ID(a) = 1 INSERT (a)-[e:LEADS]->(a) RETURN GRAPH_ID(e)')
        AS t(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM "TypedGraph"._edge_type_keys);
END;
$$;
SET ROLE gql_ddl_owner;
SELECT gql.execute_ddl('DROP GRAPH TypedGraph') \gset
SELECT gql.execute_ddl('CREATE OR REPLACE PROPERTY GRAPH replace_graph TYPED GRAPH
    { (:A), (:B), EDGE Link (:A)-[:LINK]->(:B) }') \gset
SELECT id FROM gql.execute('replace_graph', 'INSERT (:A)-[e:LINK]->(:B) RETURN GRAPH_ID(e)',
    '{}', 1, 3) AS t(id gql.graphid) \gset
CREATE SCHEMA replacement_dependents;
CREATE VIEW replacement_dependents.graph_view AS SELECT id FROM replace_graph.nodes;
DO $$ BEGIN
    BEGIN
        PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH replace_graph ANY');
        RAISE EXCEPTION 'graph replacement dropped an external SQL view';
    EXCEPTION WHEN dependent_objects_still_exist THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('DROP GRAPH IF EXISTS replace_graph');
        RAISE EXCEPTION 'graph removal dropped an external SQL view';
    EXCEPTION WHEN dependent_objects_still_exist THEN NULL;
    END;
    ASSERT (SELECT count(*) = 2 FROM replacement_dependents.graph_view);
    BEGIN
        PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH IF NOT EXISTS replace_graph ANY');
        RAISE EXCEPTION 'accepted both OR REPLACE and IF NOT EXISTS';
    EXCEPTION WHEN syntax_error THEN NULL;
    END;
END $$;
DROP VIEW replacement_dependents.graph_view;
BEGIN;
ALTER FUNCTION replace_graph._record_adjacency() SET SCHEMA replacement_dependents;
CREATE FUNCTION replace_graph._record_adjacency() RETURNS integer LANGUAGE sql AS 'SELECT 42';
DO $$ BEGIN
    BEGIN
        PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH replace_graph ANY');
        RAISE EXCEPTION 'graph replacement accepted an unrelated storage function';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
    END;
    ASSERT replace_graph._record_adjacency() = 42;
END $$;
ROLLBACK;
DROP SCHEMA replacement_dependents;
CREATE TABLE replace_graph.sentinel (value integer);
INSERT INTO replace_graph.sentinel VALUES (42);
DO $$ BEGIN
    BEGIN
        PERFORM gql.execute_ddl('DROP PROPERTY GRAPH replace_graph');
        RAISE EXCEPTION 'graph removal dropped an unrelated table';
    EXCEPTION WHEN dependent_objects_still_exist THEN NULL;
    END;
    ASSERT (SELECT value = 42 FROM replace_graph.sentinel);
    ASSERT (SELECT id = '3' FROM replace_graph.edges), 'failure must restore the original graph';
END $$;
DROP TABLE replace_graph.sentinel;
BEGIN READ ONLY;
DO $$ BEGIN
    BEGIN
        PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH replace_graph ANY');
        RAISE EXCEPTION 'graph replacement bypassed read-only transactions';
    EXCEPTION WHEN SQLSTATE '25G03' THEN NULL;
    END;
END $$;
ROLLBACK;
BEGIN;
SELECT gql.execute_ddl('CREATE OR REPLACE GRAPH replace_graph ANY') \gset
DO $$ BEGIN
    ASSERT NOT EXISTS (SELECT FROM replace_graph.nodes);
    ASSERT to_regclass('replace_graph._edge_type_keys') IS NULL;
    ASSERT gql.create_node('replace_graph', '{"arbitrary":1}') = '1';
END $$;
ROLLBACK;
DO $$ BEGIN
    ASSERT (SELECT id = '3' FROM replace_graph.edges), 'transaction rollback must restore the replaced graph';
    PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH replace_graph LIKE replace_graph');
    ASSERT NOT EXISTS (SELECT FROM replace_graph.edges);
    ASSERT (SELECT position('EDGE Link' IN _type_declaration) > 0 FROM replace_graph._graph);
    ASSERT (SELECT id = '3' FROM gql.execute('replace_graph',
        'INSERT (:A)-[e:LINK]->(:B) RETURN GRAPH_ID(e)', '{}', 1, 3) AS t(id gql.graphid)),
        'self LIKE must read the old declaration before replacement';
    BEGIN
        PERFORM gql.create_edge('replace_graph', '2', '1', 'LINK');
        RAISE EXCEPTION 'replacing with LIKE lost the endpoint restrictions';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
END $$;
GRANT USAGE ON SCHEMA replace_graph TO gql_ddl_writer;
GRANT SELECT ON replace_graph._graph, replace_graph.nodes, replace_graph.edges TO gql_ddl_writer;
RESET ROLE;
SELECT format('GRANT CREATE ON DATABASE %I TO gql_ddl_writer', current_database()) \gexec
SET ROLE gql_ddl_writer;
DO $$
DECLARE source text; state text; detail text;
BEGIN
    FOR source IN VALUES ('DROP GRAPH replace_graph'), ('CREATE OR REPLACE GRAPH replace_graph ANY')
    LOOP
        BEGIN
            PERFORM gql.request(source);
            RAISE EXCEPTION 'a request bypassed graph ownership: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
            ASSERT state = '42000' AND detail = 'Status: error: syntax error or access rule violation',
                state || ': ' || detail || ': ' || source;
        END;
    END LOOP;
    BEGIN
        PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH replace_graph ANY');
        RAISE EXCEPTION 'graph replacement bypassed graph ownership';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('DROP GRAPH replace_graph');
        RAISE EXCEPTION 'graph removal bypassed graph ownership';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    ASSERT (SELECT id = '3' FROM replace_graph.edges);
END $$;
RESET ROLE;
SELECT format('REVOKE CREATE ON DATABASE %I FROM gql_ddl_writer, gql_ddl_owner', current_database()) \gexec
SET ROLE gql_ddl_owner;
BEGIN;
SELECT gql.execute_ddl('DROP GRAPH replace_graph') \gset
ROLLBACK;
DO $$ BEGIN
    ASSERT (SELECT id = '3' FROM replace_graph.edges), 'rollback must restore the dropped graph';
END $$;
SELECT gql.execute_ddl('DROP GRAPH replace_graph') \gset
RESET ROLE;
REVOKE USAGE ON SCHEMA gql FROM gql_ddl_owner, gql_ddl_writer;
DROP ROLE gql_ddl_owner, gql_ddl_writer;
DO $$
DECLARE
    name text;
    edge gql.graphid;
BEGIN
    PERFORM gql.execute_ddl($gql$
        CREATE GRAPH variants {
            NODE A (:A), NODE B (:B), NODE C (:C),
            DIRECTED EDGE Link LABEL `M%$sync$` {since INTEGER NOT NULL, note STRING} CONNECTING (A TO B),
            EDGE Link (C)-[:`M%$sync$` {note STRING, since INTEGER NOT NULL}]->()
        }
    $gql$);
    PERFORM FROM gql.execute('variants', 'INSERT (a:A), (:B), (:C) RETURN GRAPH_ID(a)') AS q(id gql.graphid);
    PERFORM gql.create_edge('variants', '1', '2', 'M%$sync$', '{"since":2020}');
    SELECT id INTO STRICT edge FROM gql.execute('variants',
        'MATCH (a:C), (b:A) INSERT (a)-[e:`M%$sync$` {since: 2021}]->(b) RETURN GRAPH_ID(e)')
        AS q(id gql.graphid);
    BEGIN
        PERFORM gql.create_edge('variants', '1', '3', 'M%$sync$', '{"since":2020}');
        RAISE EXCEPTION 'independent source and target alternatives widened the declared pair';
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS name = CONSTRAINT_NAME;
        ASSERT name = 'edge_endpoint_pair';
    END;
    UPDATE variants.edges SET properties = '{"since":2022}' WHERE id = edge;
    ASSERT (SELECT properties = '{"since":2022}' FROM variants.edges WHERE id = edge);
    ASSERT (SELECT labels = ARRAY['B'] FROM gql.execute('variants',
        'MATCH (n:B) SET n:B RETURN LABELS(n)') AS q(labels text[]));
    BEGIN
        PERFORM FROM gql.execute('variants', 'MATCH (n:B) REMOVE n:B RETURN LABELS(n)')
            AS q(labels text[]);
        RAISE EXCEPTION 'GQL REMOVE bypassed the closed graph type';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        WITH reserved AS (INSERT INTO variants._ids (kind) VALUES ('e') RETURNING id)
        INSERT INTO variants.edges (id, source, target, label, properties)
        SELECT id, '2', '1', 'M%$sync$', '{"since":2020}' FROM reserved;
        RAISE EXCEPTION 'direct SQL inserted an undeclared typed pair';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH rejected {
            (:A), (:B), (:A)-[:`NEXT` {p INTEGER}]->(:B), (:B)-[:`NEXT` {p INTEGER NOT NULL}]->(:A)
        }');
        RAISE EXCEPTION 'accepted inconsistent property constraints for one edge label';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ASSERT (SELECT id = '1' FROM gql.execute('variants',
        'MATCH (n:A) DETACH DELETE n RETURN GRAPH_ID(n)', '{}', 1, 3) AS q(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM variants.edges) AND NOT EXISTS (SELECT FROM variants._edge_type_keys),
        'closed-graph detach must delete all incident edges and their endpoint keys';
    ASSERT (SELECT count(*) = 2 FROM variants.nodes), 'detaching a node does not delete its neighbors';
    PERFORM gql.execute_ddl('DROP GRAPH variants');
END $$;
DO $$
DECLARE
    g constant text := 'float_props';
    bad jsonb;
BEGIN
    PERFORM gql.execute_ddl('CREATE GRAPH float_source { (:Reading {weight FLOAT NOT NULL, offset_value FLOAT}) }');
    PERFORM gql.execute_ddl('CREATE GRAPH float_props LIKE float_source');
    ASSERT (SELECT x = 0.125 AND optional IS NULL FROM gql.execute(g,
        'INSERT (n:Reading {weight:0.125, offset_value:NULL})
         RETURN CAST(n.weight AS FLOAT), CAST(n.offset_value AS FLOAT)')
        AS q(x double precision, optional double precision));
    FOR bad IN VALUES ('{"weight":1e309}'::jsonb), ('{"weight":1e-400}'),
                       ('{"weight":"1.0"}'), ('{"weight":null}') LOOP
        BEGIN
            UPDATE float_props.nodes SET properties = bad WHERE id = '1';
            RAISE EXCEPTION 'direct SQL bypassed a FLOAT property constraint: %', bad;
        EXCEPTION WHEN check_violation THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT properties->'weight' = '0.125'::jsonb FROM float_props.nodes WHERE id = '1');
    PERFORM gql.execute_ddl('DROP GRAPH float_props');
    PERFORM gql.execute_ddl('DROP GRAPH float_source');
END $$;

-- Each generated arm below has one direct child with a heading
-- different from its parent's. Count only the template's own MATCH,
-- even when its WHERE contains another EXISTS. Accumulate character
-- lengths in one pass instead of searching from the start for each arm.
CREATE FUNCTION pg_temp.check_child_match_flags(q text, children integer, quoted integer DEFAULT 0,
                                               marker text DEFAULT 'WHEN EXISTS { MATCH ')
RETURNS boolean LANGUAGE sql AS $$
    WITH arms AS (
        SELECT sum(length(piece)+length(marker)) OVER (ORDER BY i)-length('MATCH ')+1 AS pos,
               i, count(*) OVER () AS parts
        FROM string_to_table(q,marker) WITH ORDINALITY t(piece,i)
    ), names AS (
        -- The quoted-variable templates use simple double quotes.
        -- A quoted AS alias declaration is not a variable reference.
        SELECT sum(length(piece)+1) OVER (ORDER BY i) AS pos,
               i, count(*) OVER () AS parts, right(piece,4)=' AS ' AS alias
        FROM string_to_table(q,'"') WITH ORDINALITY t(piece,i)
        WHERE quoted>0
    ), expected(id,pos) AS (
        SELECT 'GA04',1
        UNION ALL SELECT 'GA04',pos FROM arms WHERE i<parts
        UNION ALL SELECT 'PGGQL_DELIMITED_VARIABLE',pos FROM names WHERE i<parts AND i%2=1 AND NOT alias
    )
    SELECT starts_with(q,'MATCH ') AND count(*) FILTER (WHERE id='GA04')=children+1
        AND count(*) FILTER (WHERE id='PGGQL_DELIMITED_VARIABLE')=quoted
        AND array_agg(id||'@'||pos ORDER BY pos,id)=
            ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                  ORDER BY character_position,feature_id)
    FROM expected
$$;

DO $$
DECLARE
    widest constant text := repeat(U&'\+01D7F5_', 131071) || U&'\+01D7F5';
    scale_probe constant text := 'WHEN EXISTS { MATCH (q:%s) RETURN ' ||
        '(%s) * $factor AS witness } THEN 8 ';
    factor gql.parameter[] := ARRAY[
        ROW('factor', gql._pack_exact_scalar(('1.' || repeat('0', 15400))::numeric))::gql.parameter];
    tiny constant numeric := 1e-1100;
    probe constant text := 'WHEN EXISTS { %s } THEN %s ';
    average constant text := 'MATCH (%s:%s) RETURN AVG(%s)%s AS %s';
    skipped text;
    shape record;
    divisor text;
    avg_suffix text;
    detail text;
    statement text := 'MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN EXISTS { MATCH (q:Reading) WHERE q.val / -1 + q.val + q.val IS NULL RETURN q } THEN 4 ', 520) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE q.active / -1 + q.val + q.missing IS NULL RETURN q } THEN 8 ELSE 0 END AS total';
BEGIN
    SET LOCAL pg_gql.typed_open_graphs TO off;
    PERFORM gql.execute_ddl('CREATE GRAPH json_arithmetic_scope ANY');
    INSERT INTO json_arithmetic_scope._ids(id, kind) VALUES ('1', 'n');
    INSERT INTO json_arithmetic_scope.nodes(id, labels, properties)
        VALUES ('1', ARRAY['Reading'], jsonb_build_object('val', 2, 'active', true, 'tiny', tiny,
            'empty', NULL, 'document', '{"items":[1,true]}'::jsonb, 'message', 'hello'));
    -- Commit the rows before changing the role setting. The session pins this
    -- graph on first use and keeps it across SQL rollbacks.
    COMMIT;
    ALTER ROLE CURRENT_USER SET pg_gql.home_graph TO 'json_arithmetic_scope';
    PERFORM gql.request('SESSION CLOSE');
    DECLARE
        pattern text;
        predicates text;
    BEGIN
        SELECT string_agg(format('(w%s)', i), ', ' ORDER BY i),
               string_agg(format('w%s.message = ''hello''', i), ' AND ' ORDER BY i)
        INTO pattern, predicates FROM generate_series(1, 1800) AS i;
        ASSERT (SELECT count(*) = 1 AND bool_and(hit) FROM gql.request('MATCH ' || pattern ||
            ' WHERE ' || predicates || ' OR w1800.val = ''hello'' RETURN w1.val = 2 AS hit') AS t(hit boolean)),
            '1,800 distinct packed JSONB predicate inputs qualify and skip an incomparable operand';
        ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH ' || pattern || ' WHERE ' ||
            replace(predicates, 'w1800.message', 'w1800.missing') || ' RETURN TRUE AS hit') AS t(hit boolean)),
            'the final JSONB operand must still eliminate an unknown qualification';
        ASSERT (SELECT count(*) = 1 AND bool_and(hit IS NULL) FROM gql.request('MATCH ' || pattern ||
            ' RETURN ' || replace(predicates, 'w1800.message', 'w1800.missing') || ' AS hit') AS t(hit boolean)),
            'a wide JSONB projection returns a row with an unknown Boolean result';
        BEGIN
            PERFORM FROM gql.request('MATCH ' || pattern || ' WHERE ' ||
                replace(predicates, 'w1800.message', 'w1800.val') || ' RETURN TRUE AS hit') AS t(hit boolean);
            RAISE EXCEPTION 'a wide JSONB predicate accepted incomparable scalar families';
        EXCEPTION WHEN SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - values not comparable', detail;
        END;
        ROLLBACK;
    END;
    DECLARE
        prefix constant text := 'MATCH (n:Reading {active: CASE n WHEN ';
        args constant text := repeat('CASE WHEN EXISTS { (:Absent) } THEN n ELSE NULL END,', 520);
        filter constant text := prefix || args || 'n THEN TRUE ELSE FALSE END}) RETURN TRUE AS hit';
        indexed_filter constant text := 'MATCH (n:Reading {active: CASE ' ||
            'WHEN EXISTS { (:Absent {active: FALSE}) } THEN FALSE ' ||
            'WHEN EXISTS { (:Absent {active: TRUE}) } THEN TRUE ELSE COALESCE(' ||
            repeat('NULLIF(EXISTS { MATCH (:Reading) RETURN COUNT(*) AS witness }, TRUE),', 520) ||
            'TRUE) END}) RETURN TRUE AS hit';
        failing_filter constant text := replace(indexed_filter, 'TRUE) END})',
            'EXISTS { RETURN 1/0 AS bad }) END})');
        unit_count constant text := 'MATCH (n:Reading) RETURN COUNT(n.val) + CASE ' ||
            'WHEN EXISTS { (:Absent {active: FALSE}) } THEN 0 ' ||
            'WHEN EXISTS { (:Absent {active: TRUE}) } THEN 0 ELSE COALESCE(' ||
            repeat('CASE WHEN EXISTS { (:Absent) } THEN 0 END,', 520) || '2) END AS total';
        computed constant text := 'MATCH (n:Reading) RETURN COALESCE(' ||
            repeat('COALESCE((CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).empty,NULL),', 520) ||
            '(CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).document,' ||
            '(CASE WHEN EXISTS { RETURN 1/0 AS bad } THEN n END).document)';
        computed_boolean constant text := replace(computed, '.document', '.active');
        json_selector constant text := replace(computed, 'RETURN COALESCE(', 'RETURN CASE COALESCE(') ||
            ' WHEN n.empty, n.document THEN n.document END AS v';
        json_comparand constant text := replace(computed, 'RETURN COALESCE(',
            'RETURN CASE n.document WHEN COALESCE(') || ' THEN 2 ELSE 3 END AS v';
        skipped_comparand constant text := replace(computed, 'RETURN COALESCE(',
            'RETURN CASE TRUE WHEN TRUE THEN 2 WHEN COALESCE(') || ' THEN 1 ELSE 3 END AS v';
        json_dispatch constant text := 'MATCH (n:Reading) RETURN CASE ' ||
            '(CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).document ' ||
            repeat('WHEN (CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).empty THEN NULL ', 520) ||
            'WHEN (CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).document ' ||
            'THEN (CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).document ' ||
            'ELSE (CASE WHEN EXISTS { RETURN 1/0 AS bad } THEN n END).document END AS v';
        nested_dispatch constant text := replace(replace(json_dispatch, 'RETURN CASE', 'RETURN COALESCE(CASE'),
            'END AS v', 'END, (CASE WHEN EXISTS { RETURN 1/0 AS bad } THEN n END).document) AS v');
        json_predicate constant text := 'MATCH (n:Reading) WHERE (CASE TRUE ' ||
            repeat('WHEN (CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).missing THEN FALSE ', 2500) ||
            'WHEN TRUE THEN TRUE ELSE FALSE END) = TRUE RETURN TRUE AS v';
        json_element_source constant text := 'MATCH (n:Reading) RETURN COALESCE(CASE WHEN CASE TRUE ' ||
            repeat('WHEN (CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).missing THEN FALSE ', 520) ||
            'WHEN TRUE THEN TRUE ELSE FALSE END THEN n END,NULL).active IS TRUE AS v';
        json_row_choice constant text := 'MATCH (n:Reading) RETURN COALESCE(' ||
            repeat('(CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).empty,', 520) ||
            'n.document) AS v';
        json_shared_null constant text := 'MATCH (n:Reading) RETURN (CASE WHEN FALSE THEN n.active ' ||
            repeat('WHEN EXISTS { (:Reading) } THEN (CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).empty ', 520) ||
            'ELSE (CASE WHEN EXISTS { RETURN 1/0 AS bad } THEN n END).active END) IS NULL AS v';
        json_shared_identity constant text := 'MATCH (n:Reading) RETURN (CASE ' ||
            repeat('WHEN EXISTS { (:Absent) } THEN n ', 8) ||
            'ELSE CASE TRUE ' || repeat('WHEN (CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).missing THEN NULL ', 520) ||
            'WHEN n.active THEN n END END).active IS TRUE AS v';
        json_boolean_choice constant text := 'COALESCE(CASE ' ||
            repeat('WHEN EXISTS { (:Absent) } THEN (CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).active ', 520) ||
            'END,n.active)';
        json_guard_dispatch constant text := 'MATCH (n:Reading) RETURN CASE ' ||
            repeat('WHEN (CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).missing THEN FALSE ', 520) ||
            'WHEN n.active THEN TRUE ELSE FALSE END AS v';
        bad_json_guard constant text := replace(json_guard_dispatch, ').missing THEN', ').val THEN');
        json_guard_operator constant text := replace(json_guard_dispatch, ').missing THEN', ').val * 2 * 3 = 13 THEN');
        json_float_guard constant text := replace(json_guard_operator, ').val * 2 * 3 = 13',
            ').val / 1 / (CASE WHEN EXISTS { RETURN 1 AS probe } THEN 4E0 END) = 5E-1');
        bad_json_number constant text := replace(json_guard_operator, ').val * 2 * 3', ').missing * n.active');
        reached_bad_json_number constant text := replace(bad_json_number,
            ').missing * n.active', ').val * n.active');
        bad_json_string constant text := replace(json_guard_dispatch,
            'WHEN (CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).missing THEN',
            'WHEN LEFT((CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).missing,n.active) = ''he'' THEN');
        json_simple_head constant text := 'MATCH (n:Reading) WHERE CASE n.val ';
        json_simple_arm constant text := 'WHEN = (CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).val + 1 THEN FALSE ';
        json_simple_tail constant text := 'ELSE TRUE END RETURN TRUE AS v';
        json_simple_filter constant text := rpad(json_simple_head || repeat(json_simple_arm,
            (2097152 - octet_length(json_simple_head || json_simple_tail)) / octet_length(json_simple_arm)) ||
            json_simple_tail, 2097152, ' ');
        json_atom_head constant text := 'MATCH (n:Reading) WHERE ';
        json_atom constant text := '(CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).val + 1 = 3 AND ';
        json_atom_tail constant text := ' RETURN TRUE AS v';
        json_atom_group constant text := json_atom_head ||
            repeat('n IS NOT NULL AND n = n AND n <= n AND ' || json_atom, 4096) ||
            'TRUE' || json_atom_tail;
        json_nested_simple constant text := 'MATCH (n:Reading) RETURN COALESCE(' ||
            repeat('CASE (CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).val WHEN 99 THEN $unselected END, ', 520) ||
            '8) AS v, n.val = 2 AS hit';
        json_mixed_result constant text := 'MATCH (n:Reading) RETURN COALESCE(' ||
            repeat('(CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).empty, ', 520);
        json_indexed_mixed constant text := 'MATCH (n:Reading) RETURN CASE ' ||
            repeat('WHEN EXISTS { (:Reading {val: 99}) } THEN n.document ' ||
                'WHEN EXISTS { (:Reading {val: 98}) } THEN 1/0 ', 260) ||
            'WHEN EXISTS { (:Reading {val: 2}) } THEN 7 ELSE n.document END AS v';
        projected_probes constant text :=
            (SELECT string_agg(format('n.val = 2 AND EXISTS { RETURN %s AS probe } AND ', i), '' ORDER BY i)
             FROM generate_series(1,520) i);
        map_guard constant text := 'MATCH (:Reading {active: CASE WHEN ' ||
            repeat('FALSE OR EXISTS { MATCH (:Absent) RETURN 1 AS probe } OR ', 520) ||
            'TRUE OR EXISTS { RETURN 1/0 AS bad } THEN TRUE ELSE FALSE END}) RETURN TRUE AS v';
    BEGIN
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(filter)) = ARRAY['GA04@1']
            AND (SELECT hit FROM gql.request(filter) AS q(hit boolean))
            AND NOT EXISTS (SELECT FROM gql.request(replace(filter, 'active:', 'missing:')) AS q(hit boolean)),
            'a JSONB map compares the compiled Boolean value and still filters out a missing key';
        BEGIN
            PERFORM FROM gql.request(replace(filter, 'active:', 'val:')) AS q(hit boolean);
            RAISE EXCEPTION 'a JSONB map accepted incomparable operands after compiling its Boolean value';
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(indexed_filter)) = ARRAY['GA04@1']
            AND (SELECT ARRAY(SELECT hit FROM gql.request(indexed_filter) AS q(hit boolean))) = ARRAY[true]
            AND NOT EXISTS (SELECT FROM gql.request(replace(indexed_filter, '{active: CASE', '{missing: CASE'))
                AS q(hit boolean)),
            'a JSONB map compares an indexed CASE with independent probes in ELSE';
        ASSERT (SELECT hit FROM gql.request(replace(failing_filter, '(:Absent {active: TRUE})',
            '(:Reading {active: TRUE})')) AS q(hit boolean)),
            'a selected shared arm skips the failing ELSE';
        ASSERT NOT EXISTS (SELECT FROM gql.request(replace(replace(failing_filter, 'THEN TRUE ELSE',
            'THEN UNKNOWN ELSE'), '(:Absent {active: TRUE})', '(:Reading {active: TRUE})')) AS q(hit boolean)),
            'a selected UNKNOWN is not a miss';
        BEGIN
            PERFORM FROM gql.request(failing_filter) AS q(hit boolean);
            RAISE EXCEPTION 'a missed shared run skipped a failing ELSE';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(unit_count)) = ARRAY['GA04@1']
            AND (SELECT total = 3 FROM gql.request(unit_count) AS q(total numeric)),
            'a bounded JSONB set-function operand retains SQL evaluation beside a compiled conditional';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(computed || ' AS v')) = ARRAY['GA04@1']
            AND (SELECT v = '{"items":[1,true]}'::jsonb FROM gql.request(computed || ' AS v') AS q(v jsonb)),
            'nested computed property selection skips JSON nulls, preserves objects, and stops at the first result';
        BEGIN
            PERFORM FROM gql.request(computed || ' IS TRUE AS v') AS q(v boolean);
            RAISE EXCEPTION 'a JSONB object passed a truth test in a compiled choice';
        EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
        END;
        ROLLBACK;
        ASSERT (SELECT v FROM gql.request(computed_boolean || ' = TRUE AS v') AS q(v boolean)),
            'a projected comparison preserves JSONB Boolean equality';
        ASSERT (SELECT ARRAY(SELECT v FROM gql.request(replace(computed_boolean,
            'RETURN COALESCE(', 'RETURN NULLIF(COALESCE(') || ', TRUE) AS v') AS q(v jsonb))) = ARRAY[NULL::jsonb]
            AND (SELECT NOT v FROM gql.request(replace(computed_boolean,
                'RETURN COALESCE(', 'RETURN NULLIF(FALSE, COALESCE(') || ') AS v') AS q(v boolean)),
            'NULLIF preserves the first operand SQL type for either placement of a wide JSONB choice';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(json_selector)) = ARRAY['GA04@1']
            AND (SELECT ARRAY(SELECT v FROM gql.request(json_selector) AS q(v jsonb))) =
                ARRAY['{"items":[1,true]}'::jsonb]
            AND (SELECT ARRAY(SELECT v FROM gql.request(json_comparand) AS q(v numeric))) = ARRAY[2::numeric],
            'simple CASE keeps container equality for a wide JSONB selector or comparand';
        ASSERT (SELECT v FROM gql.request(skipped_comparand) AS q(v numeric)) = 2,
            'a matching simple CASE arm skips a later incomparable JSONB choice';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(json_dispatch)) = ARRAY['GA04@1']
            AND (SELECT ARRAY(SELECT v FROM gql.request(json_dispatch) AS q(v jsonb))) =
                ARRAY['{"items":[1,true]}'::jsonb]
            AND (SELECT ARRAY(SELECT v FROM gql.request(replace(json_dispatch, '.empty THEN NULL',
                '.document THEN NULL')) AS q(v jsonb))) = ARRAY[NULL::jsonb],
            'compiled simple CASE dispatch preserves JSONB equality and a selected NULL';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(nested_dispatch)) = ARRAY['GA04@1']
            AND (SELECT ARRAY(SELECT v FROM gql.request(nested_dispatch) AS q(v jsonb))) =
                ARRAY['{"items":[1,true]}'::jsonb]
            AND (SELECT v FROM gql.request(replace(replace(json_dispatch, 'RETURN CASE', 'RETURN NULLIF(CASE'),
                'END AS v', 'END, n.document) IS NULL AS v')) AS q(v boolean)),
            'a compiled JSONB simple CASE keeps its result as input to COALESCE and NULLIF';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(json_predicate)) = ARRAY['GA04@1']
            AND (SELECT ARRAY(SELECT v FROM gql.request(json_predicate) AS q(v boolean))) = ARRAY[true],
            'clause equality keeps a wide simple CASE operand compiled in JSONB storage';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(json_element_source)) = ARRAY['GA04@1']
            AND (SELECT ARRAY(SELECT v FROM gql.request(json_element_source) AS q(v boolean))) = ARRAY[true]
            AND (SELECT ARRAY(SELECT v FROM gql.request(replace(json_element_source,
                'WHEN TRUE THEN TRUE', 'WHEN TRUE THEN FALSE')) AS q(v boolean))) = ARRAY[false],
            'a nested JSONB CASE supplies an identity for property lookup only when its guard is true';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(json_row_choice)) = ARRAY['GA04@1']
            AND (SELECT ARRAY(SELECT v FROM gql.request(json_row_choice) AS q(v jsonb))) =
                ARRAY['{"items":[1,true]}'::jsonb],
            'the raw conditional can read a container from the current row after computed NULLs';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(json_shared_null)) = ARRAY['GA04@1']
            AND (SELECT ARRAY(SELECT v FROM gql.request(json_shared_null) AS q(v boolean))) = ARRAY[true],
            'a shared JSONB CASE arm selecting NULL does not fall through to ELSE';
        ASSERT (SELECT ARRAY(SELECT v FROM gql.request(replace(replace(json_shared_null,
            'RETURN (CASE', 'RETURN COALESCE(CASE'), 'END) IS NULL', 'END,n.active) IS TRUE')) AS q(v boolean))) =
            ARRAY[true],
            'COALESCE can consume a NULL result from a shared JSONB CASE';
        BEGIN
            PERFORM FROM gql.request(replace(json_shared_null, 'EXISTS { (:Reading) }',
                'EXISTS { (:Absent) }')) AS q(v boolean);
            RAISE EXCEPTION 'a missed shared JSONB CASE skipped a failing ELSE';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(json_shared_identity)) = ARRAY['GA04@1']
            AND (SELECT ARRAY(SELECT v FROM gql.request(json_shared_identity) AS q(v boolean))) = ARRAY[true],
            'a source-shared guard can fall through to a wide identity-valued ELSE';
        ASSERT (SELECT ARRAY(SELECT v FROM gql.request('MATCH (n:Reading) RETURN CASE WHEN ' ||
            json_boolean_choice || ' THEN TRUE ELSE FALSE END AS v') AS q(v boolean))) = ARRAY[true],
            'a raw JSONB choice can supply a Boolean guard';
        ASSERT (SELECT ARRAY(SELECT v FROM gql.request('MATCH (n:Reading) RETURN (' ||
            replace(json_boolean_choice, '.active', '.val') || ' + 1) = 3 AND CHAR_LENGTH(' ||
            replace(json_boolean_choice, '.active', '.message') || ') = 5 AS v') AS q(v boolean))) = ARRAY[true],
            'numeric arithmetic and character length convert compiled JSONB operands at the point of use';
        ASSERT (SELECT ARRAY(SELECT v FROM gql.request('MATCH (n:Reading) RETURN FALSE AND ' ||
            replace(json_boolean_choice, 'END,n.active', 'END,n.val') || ' AS v') AS q(v boolean))) = ARRAY[false],
            'a skipped raw Boolean operand does not convert an incompatible property';
        BEGIN
            PERFORM FROM gql.request('MATCH (n:Reading) RETURN NOT ' ||
                replace(json_boolean_choice, 'END,n.active', 'END,n.val') || ' AS v') AS q(v boolean);
            RAISE EXCEPTION 'a reached raw Boolean operand accepted a number';
        EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
        END;
        ROLLBACK;
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(json_guard_dispatch)) = ARRAY['GA04@1']
            AND (SELECT ARRAY(SELECT v FROM gql.request(json_guard_dispatch) AS q(v boolean))) = ARRAY[true],
            'wide searched CASE treats missing raw JSONB guards as unknown';
        ASSERT (SELECT ARRAY(SELECT v FROM gql.request(replace(json_guard_dispatch,
            ').missing THEN', ').document = n.document THEN')) AS q(v boolean))) = ARRAY[false],
            'wide searched CASE compares raw JSONB containers for equality';
        ASSERT (SELECT ARRAY(SELECT v FROM gql.request(replace(json_guard_dispatch,
            'WHEN (CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).missing THEN',
            'WHEN NULLIF((CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).active,TRUE) THEN'))
            AS q(v boolean))) = ARRAY[true],
            'NULLIF can supply an unknown JSONB guard to a wide searched CASE';
        ASSERT (SELECT ARRAY(SELECT v FROM gql.request(replace(bad_json_guard,
            'RETURN CASE ', 'RETURN CASE WHEN n.active THEN TRUE ')) AS q(v boolean))) = ARRAY[true],
            'a matching arm skips later non-Boolean raw JSONB guards';
        BEGIN
            PERFORM FROM gql.request(bad_json_guard) AS q(v boolean);
            RAISE EXCEPTION 'a reached raw JSONB guard accepted a number';
        EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
        END;
        ROLLBACK;
        BEGIN
            PERFORM FROM gql.request(replace(json_guard_dispatch, ').missing THEN',
                ').document > n.document THEN')) AS q(v boolean);
            RAISE EXCEPTION 'a reached ordered guard compared JSONB containers';
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(json_guard_operator)) = ARRAY['GA04@1']
            AND (SELECT ARRAY(SELECT v FROM gql.request(json_guard_operator) AS q(v boolean))) = ARRAY[true]
            AND (SELECT ARRAY(SELECT v FROM gql.request(replace(json_guard_operator,
                '= 13 THEN', '= 12 THEN')) AS q(v boolean))) = ARRAY[false],
            'wide searched CASE evaluates a product of computed JSONB numbers';
        ASSERT (SELECT ARRAY(SELECT v FROM gql.request(replace(replace(json_guard_operator,
            ').val * 2 * 3 = 13 THEN FALSE', ').val + n.val * -n.val = -2 THEN 7'),
            'WHEN n.active THEN TRUE ELSE FALSE', 'ELSE 8')) AS q(v numeric))) = ARRAY[7::numeric],
            'a numeric CASE result retains additive and signed-factor precedence in JSONB guards';
        ASSERT (SELECT ARRAY(SELECT v FROM gql.request(replace(json_guard_operator,
            ').val * 2 * 3 = 13', ').val * 2E0 = 4')) AS q(v boolean))) = ARRAY[false],
            'an exact JSONB operand can be multiplied by a FLOAT literal';
        ASSERT (SELECT ARRAY(SELECT v FROM gql.request(json_float_guard) AS q(v boolean))) = ARRAY[false],
            'mixed FLOAT division keeps infix operand order while evaluating the FLOAT primary first';
        ASSERT (SELECT ARRAY(SELECT v FROM gql.request(replace(json_guard_operator,
            ').val * 2 * 3 = 13', ').active + n.missing * -n.val = 4')) AS q(v boolean))) = ARRAY[true],
            'a NULL right primary suppresses the incompatible additive left operand';
        BEGIN
            PERFORM FROM gql.request(replace(replace(json_float_guard,
                ').val / 1 /', ').active / 1 /'), 'THEN 4E0 END', 'THEN 4E0 / 0E0 END')) AS q(v boolean);
            RAISE EXCEPTION 'a left JSONB conversion ran before a failing mixed FLOAT primary';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        ASSERT (SELECT ARRAY(SELECT v FROM gql.request(replace(json_guard_dispatch,
            'WHEN (CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).missing THEN',
            'WHEN LEFT((CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).message,n.val) = ''he'' THEN'))
            AS q(v boolean))) = ARRAY[false],
            'wide searched CASE coerces both operands of a string slice';
        ASSERT (SELECT ARRAY(SELECT v FROM gql.request(replace(reached_bad_json_number,
            'RETURN CASE ', 'RETURN CASE WHEN n.active THEN TRUE ')) AS q(v boolean))) = ARRAY[true],
            'a matching CASE arm skips later numeric conversions';
        ASSERT (SELECT ARRAY(SELECT v FROM gql.request(bad_json_number) AS q(v boolean))) = ARRAY[true],
            'a NULL product factor suppresses conversion of the other JSONB operand';
        BEGIN
            PERFORM FROM gql.request(reached_bad_json_number) AS q(v boolean);
            RAISE EXCEPTION 'a reached product tolerated a nonnumeric JSONB operand';
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            ASSERT SQLERRM = 'GQL property value does not have the JSON type required for numeric', SQLERRM;
        END;
        ROLLBACK;
        BEGIN
            PERFORM FROM gql.request(bad_json_string) AS q(v boolean);
            RAISE EXCEPTION 'a NULL string hid a reached incompatible JSONB slice length';
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            ASSERT SQLERRM = 'GQL property value does not have the JSON type required for numeric', SQLERRM;
        END;
        ROLLBACK;
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(json_simple_filter)) = ARRAY['GA04@1']
            AND (SELECT ARRAY(SELECT v FROM gql.request(json_simple_filter) AS q(v boolean))) = ARRAY[true],
            'a raw simple CASE selector compares against compiled arithmetic in a wide clause WHERE';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(json_nested_simple)) = ARRAY['GA04@1']
            AND (SELECT ARRAY(SELECT v::text FROM gql.request(json_nested_simple,
                ARRAY[ROW('unselected', gql.pack_exact_scalar(1.0000))::gql.parameter]) AS q(v numeric, hit boolean)
                WHERE hit)) = ARRAY['8.0000'],
            'nested simple CASE values keep their declared scale beside an ordinary projection';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(json_mixed_result || '$fallback) AS v')) = ARRAY['GA04@1']
            AND (SELECT ARRAY(SELECT v::text FROM gql.request(json_mixed_result || '$fallback) AS v',
                ARRAY[ROW('fallback', gql.pack_exact_scalar(7.0000))::gql.parameter]) AS q(v jsonb))) =
            ARRAY['7.0000'], 'a wide mixed JSONB choice preserves the scale of the selected exact scalar';
        ASSERT (SELECT ARRAY(SELECT v FROM gql.request(json_mixed_result || 'n.document, 1/0) AS v') AS q(v jsonb))) =
            ARRAY['{"items":[1,true]}'::jsonb], 'a selected JSONB container skips a typed fallback';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(json_indexed_mixed)) = ARRAY['GA04@1']
            AND (SELECT ARRAY(SELECT v FROM gql.request(json_indexed_mixed) AS q(v jsonb))) = ARRAY['7'::jsonb]
            AND (SELECT ARRAY(SELECT v FROM gql.request(replace(json_indexed_mixed,
                'THEN 7 ELSE', 'THEN n.empty ELSE')) AS q(v jsonb))) = ARRAY[NULL::jsonb],
            'mixed indexed CASE arms evaluate only the selected result, including NULL';
        ASSERT (SELECT ARRAY(SELECT v FROM gql.request('MATCH (n:Reading) RETURN ' ||
            projected_probes || 'UNKNOWN OR FALSE AND EXISTS { RETURN 1/0 AS bad } AS v') AS q(v boolean))) =
            ARRAY[NULL::boolean], 'a flat Boolean projection preserves precedence, UNKNOWN and short circuiting';
        ASSERT (SELECT ARRAY(SELECT v FROM gql.request('MATCH (n:Reading) RETURN EXISTS { RETURN ' ||
            projected_probes || 'FALSE AS probe ORDER BY probe } AS v') AS q(v boolean))) = ARRAY[true],
            'a nested name-sorted Boolean projection supplies a row even when its value is false';
        BEGIN
            PERFORM FROM gql.request('MATCH (n:Reading) RETURN EXISTS { RETURN ' ||
                projected_probes || 'EXISTS { RETURN 1/0 AS bad } AS probe ORDER BY probe } AS v') AS q(v boolean);
            RAISE EXCEPTION 'a reached probe was skipped in a name-sorted Boolean projection';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(map_guard))
            AND (SELECT ARRAY(SELECT v FROM gql.request(map_guard) AS q(v boolean))) = ARRAY[true],
            'a flat guard in a property map skips an unreached probe before comparing the selected value';
        ASSERT (SELECT ARRAY(SELECT v FROM gql.request('MATCH (n:Reading) RETURN ' ||
            replace(projected_probes, 'n.val = 2', 'COUNT(n.document) = 1') || 'TRUE AS v') AS q(v boolean))) =
            ARRAY[true], 'compiled unit COUNT counts a JSONB container as a non-NULL operand';
        ASSERT (SELECT ARRAY(SELECT v FROM gql.request('MATCH (n:Reading) RETURN CASE WHEN ' ||
            replace(projected_probes, 'n.val = 2', 'MAX(n.val) + 1 = 3') ||
            'TRUE THEN TRUE ELSE FALSE END AS v') AS q(v boolean))) = ARRAY[true],
            'a compiled unit extremum supplies its scalar JSONB result to arithmetic';
        BEGIN
            PERFORM FROM gql.request('MATCH (n:Reading) RETURN ' || projected_probes ||
                'MIN(n.document) = 0 AS v') AS q(v boolean);
            RAISE EXCEPTION 'a reached unit extremum accepted a JSONB container';
        EXCEPTION WHEN datatype_mismatch THEN
            ASSERT SQLERRM = 'GQL dynamic MIN and MAX require scalar property values', SQLERRM;
        END;
        ROLLBACK;
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(json_atom_group)) = ARRAY['GA04@1']
            AND (SELECT ARRAY(SELECT v FROM gql.request(json_atom_group) AS q(v boolean))) = ARRAY[true],
            'independent fixed predicates share a program with element presence, equality and order tests';
        ASSERT NOT EXISTS (SELECT FROM gql.request(json_atom_head || 'n <> n AND ' || repeat(json_atom, 520) ||
            '1/0 = 0' || json_atom_tail) AS q(v boolean)),
            'a false element inequality short-circuits a wide conjunction';
        BEGIN
            PERFORM FROM gql.request(json_atom_head || repeat(json_atom, 520) || '1/0 = 0' || json_atom_tail)
                AS q(v boolean);
            RAISE EXCEPTION 'a reached independent predicate did not report division by zero';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        BEGIN
            PERFORM FROM gql.request(json_atom_head || 'FALSE AND ' || repeat(json_atom, 520) ||
                'EXISTS { RETURN unknown_name.val AS probe }' || json_atom_tail) AS q(v boolean);
            RAISE EXCEPTION 'an unreachable independent EXISTS body was not statically resolved';
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.request(replace(skipped_comparand, 'CASE TRUE WHEN TRUE', 'CASE TRUE WHEN FALSE'))
                AS q(v numeric);
            RAISE EXCEPTION 'a reached simple CASE comparison accepted incompatible JSONB values';
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
        BEGIN
            PERFORM FROM gql.request(replace(json_dispatch,
                'WHEN (CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).empty THEN NULL',
                'WHEN > (CASE WHEN EXISTS { RETURN 1 AS probe } THEN n END).document THEN NULL')) AS q(v jsonb);
            RAISE EXCEPTION 'a JSONB object passed a reached ordered simple CASE comparison';
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
        BEGIN
            PERFORM FROM gql.request(replace(replace(skipped_comparand, 'n:Reading', 'n:Absent'),
                'RETURN 1/0 AS bad', 'RETURN unknown_name.val AS bad')) AS q(v numeric);
            RAISE EXCEPTION 'a skipped simple CASE comparand was not resolved on empty input';
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END;
    ASSERT (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'a later NULL skips JSONB numeric conversion in the left terms';
    ASSERT (SELECT total = 8 FROM gql.request(replace(statement, 'q.active / -1 + q.val + q.missing',
        'q.val / -0 + q.missing * -q.active')) AS q(total numeric)),
        'a NULL right primary suppresses the left expression and the right product conversions';
    BEGIN
        PERFORM FROM gql.request(replace(statement, 'q.active / -1 + q.val + q.missing',
            'q.val / -0 + q.val * -q.active')) AS q(total numeric);
        RAISE EXCEPTION 'the reached right product ran ahead of the left quotient';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    statement := 'MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN EXISTS { MATCH (q:Reading) WHERE 1 + 1 + q.val = 2 RETURN q } THEN 4 ', 520) ||
        format('WHEN EXISTS { MATCH (q:Reading) WHERE -%s + %s + q.val = 2 RETURN q } THEN 8 ELSE 0 END AS total',
            widest, repeat('9', 131072));
    ASSERT (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'maximum-width exact integers with different digit spellings cancel in a shared JSONB filter';
    FOR skipped IN VALUES
        ('CASE WHEN TRUE THEN 1 ELSE NULLIF(%s, 3) END'),
        ('CASE WHEN FALSE THEN %s ELSE 1 END'),
        ('CASE q.val WHEN = 2 THEN 1 ELSE %s END'),
        ('COALESCE(1, %s, 2)')
    LOOP
        statement := 'MATCH (n:Reading) RETURN CASE ' ||
            repeat(format(scale_probe, 'Absent', format(skipped, 'q.val / 0')), 520) ||
            format(scale_probe, 'Reading', format(skipped, 'q.val * 1 + 0')) || 'ELSE 0 END AS total';
        ASSERT (SELECT total = 8 FROM gql.request(statement, factor) AS q(total numeric)), skipped;
        statement := 'MATCH (n:Reading) RETURN CASE ' ||
            repeat(format(scale_probe, 'Absent', format(skipped, 'q.val * 1 + 0')), 520) ||
            format(scale_probe, 'Reading', format(skipped, 'q.val / 0')) || 'ELSE 0 END AS total';
        ASSERT (SELECT total = 8 FROM gql.request(statement, factor) AS q(total numeric)), skipped;
    END LOOP;
    statement := 'MATCH (n:Reading) RETURN CASE ' ||
        repeat(format(scale_probe, 'Absent', 'COALESCE(1, 1 * 0 + 0)'), 520) ||
        format(scale_probe, 'Reading', 'COALESCE(1, 1 / 0 + 0)') || 'ELSE 0 END AS total';
    ASSERT (SELECT total = 8 FROM gql.request(statement, factor) AS q(total numeric)),
        'a skipped quotient can supply extra scale without making the product inexact';
    FOR shape IN SELECT * FROM (VALUES
        ('MATCH (r:Reading) WHERE EXISTS { MATCH (%1$s:%2$s) ' ||
         'RETURN AVG(r.val + (%3$s)) AS %5$s } RETURN r', ARRAY['(2 - 1)']),
        ('MATCH (%1$s:%2$s) RETURN SUM(%3$s) AS %5$s, AVG(%4$s) AS %6$s ORDER BY %6$s, %5$s',
         ARRAY['(2 - 1)', '(3 - 2)']),
        ('MATCH (%1$s:%2$s) RETURN SUM(%3$s) + AVG(%4$s) AS %5$s ORDER BY %5$s',
         ARRAY['(2 - 1)', '(3 - 2)'])
    ) AS s(body, divisors)
    LOOP
        SELECT 'MATCH (n:Reading) RETURN CASE ' ||
            string_agg(format(probe, format(shape.body, 'a', 'Absent', 'a.val * 2 ' || ops.lhs,
                           'a.val * 3 ' || ops.rhs, 'x', 'y'), 4), '' ORDER BY i) ||
            format(probe, format(shape.body, 'q', 'Reading', '-(-q.val) / (2 - 1) + 0',
                   'q.val / (3 - 2) + 0', 'sum_value', 'avg_value'), 8) || 'ELSE 0 END AS total'
        INTO statement FROM generate_series(1, 512) i
        CROSS JOIN LATERAL (
            SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '+ 0' ELSE '/ 1' END, ' ' ORDER BY bit),
                   string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '/ 1' ELSE '+ 0' END, ' ' ORDER BY bit)
            FROM generate_series(0, 9) bit
        ) ops(lhs, rhs);
        ASSERT pg_temp.check_child_match_flags(statement,513)
            AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)), shape.body;
        FOREACH divisor IN ARRAY shape.divisors LOOP
            BEGIN
                PERFORM FROM gql.request(replace(statement, divisor, '(1 - 1)')) AS q(total numeric);
                RAISE EXCEPTION 'a reached set-function operand did not evaluate: %', divisor;
            EXCEPTION WHEN division_by_zero THEN NULL;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
    ASSERT (SELECT v = tiny AND scale(v) = 16383
            FROM gql.request('MATCH (q:Reading) RETURN AVG(q.tiny * (2 - 1)) AS v') AS q(v numeric));
    FOR avg_suffix IN VALUES (''), (' + 0') LOOP
        statement := 'MATCH (n:Reading) RETURN CASE ' ||
            repeat(format(probe, format(average, 'a', 'Absent', 'a.val / 1', avg_suffix, 'x'), 520) ||
                   format(probe, format(average, 'b', 'Absent', 'b.tiny * 1', avg_suffix, 'y'), 4), 260) ||
            format(probe, format(average, 'q', 'Reading', 'q.tiny * (2 - 1)', avg_suffix, 'v'), 8) ||
            'ELSE 0 END AS total';
        ASSERT pg_temp.check_child_match_flags(statement,521)
            AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
            'the first AVG plan must not impose its quotient scale on a later product';
    END LOOP;
    FOREACH statement IN ARRAY ARRAY[
        'OPTIONAL MATCH (:Nonexistent) ORDER BY 1 ORDER BY 2 ] RETURN TRUE AS hit',
        'MATCH () ORDER BY 1 ORDER BY 2 stray RETURN TRUE AS hit'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(statement) AS t(hit boolean);
            RAISE EXCEPTION 'a legacy open-graph request accepted an invalid continuation: %', statement;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: syntax error or access rule violation', statement;
        END;
    END LOOP;
    DECLARE
        product constant text :=
            'MATCH (o:Outer) MATCH (a), (b), (c), (d), (e) MATCH (anchor:Reading)' ||
            repeat(', (anchor:Reading)', 122) ||
            ' RETURN a = c AS ac, b.val = 3 AS bt, e.val = 2 AS et, o = d AS od';
        pattern constant text := (SELECT string_agg(format('(w%s)', i), ', ' ORDER BY i)
            FROM generate_series(1, 129) AS i);
    BEGIN
        INSERT INTO json_arithmetic_scope._ids(id, kind) VALUES ('3', 'n'), ('5', 'n');
        INSERT INTO json_arithmetic_scope.nodes(id, labels, properties)
            VALUES ('3', ARRAY['Outer'], '{"val":3}'), ('5', ARRAY['Outer'], '{"val":5}');
        ASSERT NOT EXISTS (
            WITH domain(i) AS (VALUES (2), (3), (5)),
                 expected AS (SELECT a.i = c.i, b.i = 3, e.i = 2, o.i = d.i
                     FROM (VALUES (3), (5)) o(i), domain a, domain b, domain c, domain d, domain e),
                 actual AS (SELECT * FROM gql.request(product) AS q(ac boolean, bt boolean, et boolean, od boolean))
            (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
            UNION ALL
            (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)),
            'the shared node domain preserves the Cartesian bag, sparse properties and prior bindings';
        ASSERT (SELECT hit FROM gql.request('RETURN EXISTS { ' || pattern || ' } AS hit') AS q(hit boolean)),
            'the shared node product can stop after its first witness';
        DELETE FROM json_arithmetic_scope.nodes;
        ASSERT (SELECT count(*) = 1 AND bool_and(hit) FROM gql.request('OPTIONAL MATCH ' || pattern ||
            ' WHERE 1 / 0 > 0 RETURN w1 IS NULL AND w129 IS NULL AS hit') AS q(hit boolean)),
            'an empty shared node domain skips qualification and null-extends the optional row';
    END;
    PERFORM gql.request('SESSION CLOSE');
    PERFORM gql.execute_ddl('DROP GRAPH json_arithmetic_scope');
END $$;
\set VERBOSITY sqlstate
CREATE ROLE gql_typed_reader;
DO $$
DECLARE
    g constant text := 'typed_open';
    first_node gql.graphid;
    second_node gql.graphid;
    link gql.graphid;
    long_label constant text := repeat(chr(128640), 127);
    props gql.property_map := gql.pack_property_map(
        ARRAY['val', 'Val', 'weight', 'active', 'phrase', 'metric', 'zero', 'decomposed', 'take_len', 'explicit_null'],
        ARRAY[gql.pack_property_scalar(decode('610062', 'hex')), gql.pack_property_scalar(42),
              gql.pack_property_scalar(0.1::float8), gql.pack_property_scalar(true),
              gql.pack_property_scalar(decode('610062', 'hex')), gql.pack_property_scalar(42),
              gql.pack_property_scalar(0), gql.pack_property_scalar(decode('65cc810065cc81', 'hex')),
              gql.pack_property_scalar(2::float8), NULL]);
    statement text;
    map_body text;
    label_alternatives text;
    state text;
    detail text;
BEGIN
    PERFORM gql.request('CREATE GRAPH typed_open ANY');
    PERFORM gql.execute_ddl('CREATE GRAPH legacy_closed { (:L) }');
    PERFORM gql.create_graph('legacy_sql');
    ASSERT gql._check_graph(g);
    ASSERT NOT gql._check_graph('legacy_closed') AND NOT gql._check_graph('legacy_sql');
    ASSERT (SELECT storage_schema::text = g FROM gql.graphs WHERE graph_name = g);

    INSERT INTO typed_open._ids (kind) VALUES ('n') RETURNING id INTO first_node;
    INSERT INTO typed_open.nodes (id, properties, labels) VALUES (first_node, props, ARRAY['Reading']);
    INSERT INTO typed_open._ids (kind) VALUES ('n') RETURNING id INTO second_node;
    INSERT INTO typed_open.nodes (id, properties) VALUES (second_node,
        gql.pack_property_map(ARRAY['Val', 'weight', 'active', 'phrase', 'metric', 'zero'],
            ARRAY[gql.pack_property_scalar('-0'::float8), gql.pack_property_scalar(false),
                  gql.pack_property_scalar(false), gql.pack_property_scalar(decode('610063', 'hex')),
                  gql.pack_property_scalar(42::float8), gql.pack_property_scalar('-0'::float8)]));
    INSERT INTO typed_open._ids (kind) VALUES ('e') RETURNING id INTO link;
    INSERT INTO typed_open.edges (id, source, target, label, properties)
    VALUES (link, first_node, second_node, 'LINK',
            gql.pack_property_map(ARRAY['cost', 'explicit_null'],
                ARRAY[gql.pack_property_scalar('-0'::float8), NULL]));

    ASSERT (SELECT float8send(f.approximate) = decode('8000000000000000', 'hex')
                AND s.utf8 = decode('610062', 'hex') AND n.whole = 42 AND absent IS NULL
            FROM gql.query(g,
                'MATCH (a:Reading)-[e:LINK]->(b) RETURN a.val, a.Val, e.cost, b.val')
                AS q(str gql.property_scalar, num gql.property_scalar,
                     zero gql.property_scalar, absent gql.property_scalar),
                LATERAL gql.unpack_property_scalar(str) s,
                LATERAL gql.unpack_property_scalar(num) n,
                LATERAL gql.unpack_property_scalar(zero) f);
    ASSERT (SELECT neg.whole = -42 AND kept.whole = 42
                AND float8send(neg_zero.approximate) = decode('0000000000000000', 'hex')
                AND float8send(kept_zero.approximate) = decode('8000000000000000', 'hex')
                AND missing IS NULL
            FROM gql.query(g,
                'MATCH (a:Reading WHERE -a.Val = -42)-[e:LINK]->(b) WHERE -(+e.cost) = 0
                 RETURN -a.Val AS neg, +a.Val AS kept, -e.cost AS neg_zero,
                        +e.cost AS kept_zero, -b.val AS missing')
                AS q(neg gql.property_scalar, kept gql.property_scalar, neg_zero gql.property_scalar,
                     kept_zero gql.property_scalar, missing gql.property_scalar),
                LATERAL gql.unpack_property_scalar(neg) neg,
                LATERAL gql.unpack_property_scalar(kept) kept,
                LATERAL gql.unpack_property_scalar(neg_zero) neg_zero,
                LATERAL gql.unpack_property_scalar(kept_zero) kept_zero),
        'unary arithmetic keeps stored numeric kinds and signed zero in fixed reads';
    ASSERT (SELECT ratio = 2 AND absent IS NULL
                AND float8send(negative_zero) = decode('8000000000000000', 'hex')
            FROM gql.query(g,
                'MATCH (a:Reading)-[e:LINK]->(b)
                 WHERE a.Val + 0.5E0 = 42.5E0 AND 1E0 - a.Val = -41E0
                 RETURN 84E0 / +a.Val AS ratio, e.cost * 2E0 AS negative_zero, b.val + 1E0 AS absent')
                AS q(ratio double precision, negative_zero double precision, absent double precision)),
        'a known FLOAT operand determines the result type in either order without losing signed zero';
    ASSERT (SELECT hit FROM gql.query(g,
            'RETURN EXISTS { MATCH (n:Reading)
              RETURN CASE WHEN +n.Val = 42 THEN -n.weight ELSE -n.active END AS v } AS hit')
            AS q(hit boolean)), 'typed unary operands in a nested CASE evaluate only the chosen arm';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n:Reading) WHERE +n.active = 1 RETURN n.Val AS v')
            AS q(v gql.property_scalar);
        RAISE EXCEPTION 'a unary numeric operator accepted a dynamic Boolean';
    EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
    END;
    BEGIN
        UPDATE typed_open.nodes SET properties = gql.pack_property_map(
            ARRAY['val'], ARRAY[gql.pack_property_scalar((-2147483648)::integer)]) WHERE id = first_node;
        PERFORM FROM gql.query(g, 'MATCH (n:Reading) RETURN -n.val AS v')
            AS q(v gql.property_scalar);
        RAISE EXCEPTION 'negating the minimum INTEGER did not report overflow';
    EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n:Reading) RETURN n.val + 1E0 AS v')
            AS q(v double precision);
        RAISE EXCEPTION 'FLOAT arithmetic accepted a dynamic string';
    EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH ()-[e:LINK]->() RETURN 1E0 / e.cost AS v')
            AS q(v double precision);
        RAISE EXCEPTION 'FLOAT arithmetic accepted a signed-zero divisor';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ASSERT (SELECT id = first_node FROM gql.query(g,
            'MATCH (n:Reading {metric: n.Val + 1 - 1}) RETURN GRAPH_ID(n)') AS q(id gql.graphid)),
        'a typed property map compares a stored value with an exact computed value';
    ASSERT (SELECT (gql.unpack_numeric_scalar(wide)).exact = 378302368699121707
                AND (gql.unpack_numeric_scalar(product)).exact::text = '10.500'
                AND (gql.unpack_numeric_scalar(quotient)).exact = 2.625
                AND (gql.unpack_numeric_scalar(neg)).exact = -2147483690
                AND f.exact IS NULL AND float8send(f.approximate) = decode('8000000000000000', 'hex')
                AND cancellation = 1 AND absent IS NULL
            FROM gql.query(g,
                'MATCH (n:Reading)-[e:LINK]->(b)
                 RETURN n.Val * 9007199254740993 + 1, n.Val * 0.250, n.Val / 16,
                        -(n.Val + 2147483648), e.cost / n.Val,
                        (n.Val - 41 + 9007199254740992) - 9007199254740992E0, b.val + 1')
                AS q(wide gql.property_scalar, product gql.property_scalar, quotient gql.property_scalar,
                     neg gql.property_scalar, neg_zero gql.property_scalar,
                     cancellation double precision, absent gql.property_scalar),
                LATERAL gql.unpack_numeric_scalar(neg_zero) f),
        'binary arithmetic preserves wide exact values, scale, NULL, signed zero, and exact-to-FLOAT cancellation';
    ASSERT (SELECT (gql.unpack_numeric_scalar(v)).exact = 42.125 FROM gql.query(g,
            'MATCH (n:Reading)
             RETURN COALESCE(NULLIF(CASE WHEN n.active THEN n.Val + $delta ELSE n.active + 1 END,
                                    n.Val + 0.5), 99.25)',
            '{"delta":0.125}') AS q(v gql.property_scalar)),
        'arithmetic accepts exact parameters and skips unselected CASE arms';
    ASSERT (SELECT (gql.unpack_numeric_scalar(v)).exact = 1.25 FROM gql.query(g,
            'MATCH (n:Reading) RETURN COALESCE(n.missing + 1, 1.25)') AS q(v gql.property_scalar));
    ASSERT (SELECT (gql.unpack_numeric_scalar(v)).exact = 43 AND absent IS NULL FROM gql.query(g,
            'MATCH (n:Reading) RETURN MIN(n.Val) + 1, NULLIF(n.Val, 42) + 1')
            AS q(v gql.property_scalar, absent gql.property_scalar));
    ASSERT ARRAY(SELECT id FROM gql.query(g,
            'MATCH (n) RETURN GRAPH_ID(n) AS id, n.Val - 1 AS v ORDER BY v')
            AS q(id gql.graphid, v gql.property_scalar)) = ARRAY[second_node, first_node],
        'ordering compares exact and approximate arithmetic results by their values';
    ASSERT (SELECT count(*) = 1 FROM gql.query(g,
            'MATCH (n) RETURN DISTINCT n.metric + n.metric') AS q(v gql.property_scalar)),
        'DISTINCT compares exact and FLOAT arithmetic results by value';
    ASSERT (SELECT c = 1 AND (gql.unpack_numeric_scalar(maximum)).exact = 41 AND f.approximate = -1
            FROM gql.query(g,
                'MATCH (n) RETURN COUNT(DISTINCT n.metric + 1), MAX(n.Val - 1), MIN(n.Val - 1) GROUP BY ()')
                AS q(c bigint, maximum gql.property_scalar, minimum gql.property_scalar),
                LATERAL gql.unpack_numeric_scalar(minimum) f);
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n:Reading) RETURN n.val + 1 LIMIT 0') AS q(v gql.property_scalar);
        RAISE EXCEPTION 'a terminal limit hid a nonnumeric binary operand';
    EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n:Reading) RETURN n.Val + $delta', '{"delta":false}')
            AS q(v gql.property_scalar);
        RAISE EXCEPTION 'binary arithmetic accepted a nonnumeric JSON parameter';
    EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n:Reading) RETURN n.Val / (n.Val - 42)') AS q(v gql.property_scalar);
        RAISE EXCEPTION 'exact arithmetic accepted a zero divisor';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ASSERT (SELECT (gql.unpack_numeric_scalar(gql.get_property_scalar(
                       gql.pack_property_map(
                           ARRAY['id64', 'exact_dec'],
                           ARRAY[gql.pack_property_scalar(2147483648::bigint),
                                 gql.pack_property_scalar(12345678901234567890.125::numeric)]),
                       'id64'))).exact = 2147483648::numeric);
    ASSERT (SELECT v = 2147483648::numeric
            FROM gql.query_typed(g, 'RETURN $x',
                ARRAY[ROW('x', gql.pack_property_scalar(2147483648::bigint))::gql.parameter]) AS q(v numeric));
    ASSERT (SELECT v = 12345678901234567890.125::numeric AND scale(v) = 3
            FROM gql.query_typed(g, 'RETURN $x',
                ARRAY[ROW('x', gql.pack_property_scalar(12345678901234567890.125::numeric))::gql.parameter]) AS q(v numeric));
    UPDATE typed_open.nodes
       SET properties = gql.pack_property_map(
               ARRAY['id64', 'amount'],
               ARRAY[gql.pack_property_scalar(9223372036854775807::bigint),
                     gql.pack_property_scalar(12345678901234567890.125::numeric)])
     WHERE id = first_node;
    ASSERT (SELECT (gql.unpack_numeric_scalar(id64)).exact = 9223372036854775807::numeric
               AND (gql.unpack_numeric_scalar(amt)).exact = 12345678901234567890.250::numeric
               AND scale((gql.unpack_numeric_scalar(amt)).exact) = 3
            FROM gql.query_typed(g,
                'MATCH (n:Reading WHERE n.id64 = $target) RETURN n.id64, n.amount + $delta',
                ARRAY[ROW('target', gql.pack_property_scalar(9223372036854775807::bigint))::gql.parameter,
                      ROW('delta', gql.pack_property_scalar(0.125::numeric))::gql.parameter])
                AS q(id64 gql.property_scalar, amt gql.property_scalar));
    ASSERT (SELECT c = 1
               AND (gql.unpack_numeric_scalar(maximum)).exact = 12345678901234567890.125::numeric
               AND scale((gql.unpack_numeric_scalar(maximum)).exact) = 3
               AND (gql.unpack_numeric_scalar(minimum)).exact = 12345678901234567890.000::numeric
               AND scale((gql.unpack_numeric_scalar(minimum)).exact) = 3
            FROM gql.request(
                'USE /typed_open MATCH (n:Reading WHERE n.id64 = $target) RETURN COUNT(DISTINCT n.id64) AS c, MAX(n.amount) AS maximum, MIN(n.amount - $delta) AS minimum GROUP BY ()',
                ARRAY[ROW('target', gql.pack_property_scalar(9223372036854775807::bigint))::gql.parameter,
                      ROW('delta', gql.pack_property_scalar(0.125::numeric))::gql.parameter])
                AS q(c bigint, maximum gql.property_scalar, minimum gql.property_scalar));
    UPDATE typed_open.nodes SET properties = props WHERE id = first_node;
    ASSERT (SELECT (a).id = first_node AND (a).graph = g AND (a).labels = ARRAY['Reading']
                AND s.utf8 = decode('610062', 'hex')
                AND (e).id = link AND (e).graph = g AND (e).source = first_node
                AND (e).target = second_node AND (e).label = 'LINK'
                AND float8send(f.approximate) = decode('8000000000000000', 'hex')
            FROM gql.query(g, 'MATCH (a:Reading)-[e:LINK]->() RETURN a, e')
                AS q(a gql.typed_node_value, e gql.typed_edge_value),
                LATERAL gql.unpack_property_scalar(gql.get_property_scalar((a).properties, 'val')) s,
                LATERAL gql.unpack_property_scalar(gql.get_property_scalar((e).properties, 'cost')) f);
    ASSERT (SELECT gql._property_map_cardinality((a).properties) = 10
                   AND gql._property_map_cardinality((e).properties) = 2
                   AND node_null IS NULL AND edge_null IS NULL AND missing IS NULL
            FROM gql.query(g,
                'MATCH (a:Reading)-[e:LINK]->() WHERE a.explicit_null IS NULL AND e.explicit_null IS NULL
                 RETURN a, e, a.explicit_null, e.explicit_null, a.absent')
                AS q(a gql.typed_node_value, e gql.typed_edge_value, node_null gql.property_scalar,
                     edge_null gql.property_scalar, missing gql.property_scalar)),
        'native node and edge images retain explicit NULL members and lookups return NULL';
    ASSERT (SELECT (((p).nodes)[1]).id = second_node AND (((p).nodes)[2]).id = first_node
                AND (((p).edges)[1]).source = first_node AND (((p).edges)[1]).target = second_node
                AND (ns[2]).id = first_node AND (es[1]).id = link
                AND cardinality(items) = 3 AND ((items[1]).node).id = second_node
                AND ((items[2]).edge).id = link AND (items[2]).node IS NULL
                AND ((items[3]).node).id = first_node AND (items[3]).edge IS NULL
                AND s.utf8 = decode('610062', 'hex')
                AND float8send(f.approximate) = decode('8000000000000000', 'hex')
            FROM gql.query(g, 'MATCH p = (b)<-[:LINK]-(:Reading)
                               RETURN p, NODES(p), EDGES(p), ELEMENTS(p)')
                AS q(p gql.typed_path_value, ns gql.typed_node_value[],
                     es gql.typed_edge_value[], items gql.typed_path_element[]),
                LATERAL gql.unpack_property_scalar(
                    gql.get_property_scalar((((p).nodes)[2]).properties, 'val')) s,
                LATERAL gql.unpack_property_scalar(
                    gql.get_property_scalar(((items[2]).edge).properties, 'cost')) f);
    ASSERT (SELECT (((p).nodes)[1]).id = first_node AND cardinality((p).edges) = 0
                AND cardinality(es) = 0 AND cardinality(items) = 1
                AND ((items[1]).node).id = first_node
            FROM gql.query(g, 'MATCH p = (:Reading) RETURN p, EDGES(p), ELEMENTS(p)')
                AS q(p gql.typed_path_value, es gql.typed_edge_value[], items gql.typed_path_element[]));
    ASSERT (SELECT n IS NOT DISTINCT FROM NULL AND e IS NOT DISTINCT FROM NULL
                AND p IS NOT DISTINCT FROM NULL AND ns IS NULL AND es IS NULL AND items IS NULL
            FROM gql.query(g, 'OPTIONAL MATCH p = (n:Nonexistent)-[e:LINK]->()
                               RETURN n, e, p, NODES(p), EDGES(p), ELEMENTS(p)')
                AS q(n gql.typed_node_value, e gql.typed_edge_value, p gql.typed_path_value,
                     ns gql.typed_node_value[], es gql.typed_edge_value[], items gql.typed_path_element[]));
    ASSERT (SELECT (n).id = first_node
            FROM gql.query(g, 'MATCH (n) RETURN n, GRAPH_ID(n) AS id ORDER BY id LIMIT 1')
                AS q(n gql.typed_node_value, id gql.graphid));
    ASSERT (SELECT (n).id = second_node FROM gql.query(g,
            'MATCH (n) RETURN n AS image ORDER BY image DESC LIMIT 1') AS q(n gql.typed_node_value));
    ASSERT (SELECT (n).id = second_node FROM gql.query(g,
            'MATCH (n) RETURN MIN(n) AS image ORDER BY image DESC LIMIT 1') AS q(n gql.typed_node_value));
    ASSERT (SELECT array_agg((n).id) = ARRAY[second_node, first_node]
                AND bool_and((e).id = link AND float8send(f.approximate) = decode('8000000000000000', 'hex'))
            FROM gql.query(g, 'MATCH ()-[e:LINK]->(), (n), (m)
                               RETURN DISTINCT MIN(n) AS image, MAX(DISTINCT e), m.metric
                               ORDER BY image DESC')
                AS q(n gql.typed_node_value, e gql.typed_edge_value, metric gql.property_scalar),
                LATERAL gql.unpack_property_scalar(gql.get_property_scalar((e).properties, 'cost')) f);
    ASSERT (SELECT count(*) = 1 AND bool_and(n IS NOT DISTINCT FROM NULL AND e IS NOT DISTINCT FROM NULL)
            FROM gql.query(g, 'MATCH (n) OPTIONAL MATCH (b:Nonexistent)-[e]->()
                               RETURN DISTINCT MIN(b), MAX(DISTINCT e) AS image ORDER BY image')
                AS q(n gql.typed_node_value, e gql.typed_edge_value));
    ASSERT (SELECT present AND NOT dropped FROM gql.query(g,
            'RETURN EXISTS { MATCH (n), (m) RETURN DISTINCT MIN(n) AS image
                             ORDER BY image OFFSET 1 } AS present,
                    EXISTS { MATCH (n) OPTIONAL MATCH (b:Nonexistent)
                             RETURN DISTINCT MAX(b) AS image LIMIT 0 } AS dropped')
                AS q(present boolean, dropped boolean));
    ASSERT (SELECT ordered AND same_edge AND selected AND inherited FROM gql.query(g,
            'MATCH (a:Reading)-[e:LINK]->(b)
             RETURN MIN(a) < MAX(b) AS ordered, e = MAX(e) AS same_edge,
                    (CASE MIN(a) WHEN MAX(a) THEN TRUE ELSE FALSE END) IS TRUE AS selected,
                    EXISTS { RETURN CASE WHEN MIN(a) = a THEN TRUE ELSE 1 / 0 > 0 END AS checked } AS inherited')
                AS q(ordered boolean, same_edge boolean, selected boolean, inherited boolean));
    ASSERT (SELECT picked = '3'::jsonb FROM gql.query(g, $gql$
            MATCH (a:Reading)-[e:LINK]->()
            RETURN CASE NULLIF(NULL, a.weight) WHEN = MIN(a), = MAX(e) THEN 1 / 0
                        WHEN IS NULL THEN 3 END AS picked
            $gql$) AS q(picked jsonb)),
        'a null-typed selector accepts typed node and edge extrema without hydrating their images';
    ASSERT (SELECT missing AND unknown_comparison FROM gql.query(g,
            'OPTIONAL MATCH (b:Nonexistent)-[e]->()
             RETURN MIN(DISTINCT b) IS NULL AS missing, (MAX(e) = e) IS UNKNOWN AS unknown_comparison')
                AS q(missing boolean, unknown_comparison boolean));
    ASSERT (SELECT (picked).id = first_node AND inherited AND missing IS NULL
        FROM gql.query(g, $gql$
            MATCH (a:Reading)-[e:LINK]->()
            RETURN COALESCE(NULLIF(NULL, e), a) AS picked,
                   EXISTS { RETURN CASE a WHEN NULLIF(NULL, e) THEN FALSE ELSE TRUE END AS witness } AS inherited,
                   NULLIF(NULL, COALESCE(a.weight, 0e0)) AS missing
        $gql$) AS q(picked gql.typed_node_value, inherited boolean, missing jsonb)),
        'null-typed NULLIF compares typed scalars and inherited edges without changing the result domain';
    ASSERT (SELECT bool_and(present) AND count(*) = 2 FROM gql.query(g,
            'MATCH (n) OPTIONAL MATCH (b:Nonexistent)
             RETURN (CASE WHEN n IS NOT NULL THEN MIN(n) IS NOT NULL ELSE MAX(b) IS NULL END) IS TRUE
                    AS present') AS q(present boolean));
    ASSERT (SELECT same_node AND same_edge AND inherited FROM gql.query(g, $gql$
            MATCH (a:Reading)-[e:LINK]->(b) OPTIONAL MATCH (missing:Nonexistent)
            RETURN COALESCE(MIN(a), MAX(missing)) = a AS same_node,
                   NULLIF(CASE WHEN FALSE THEN NULL ELSE MAX(e) END, e) IS NULL AS same_edge,
                   EXISTS { RETURN COALESCE(missing, b) = b AS checked } AS inherited
            $gql$) AS q(same_node boolean, same_edge boolean, inherited boolean)),
        'reference conditionals can consume unit extrema without evaluating skipped operands';
    ASSERT (SELECT (chosen).id = first_node AND (elected).id = link
                   AND absent IS NOT DISTINCT FROM NULL AND inherited
                   AND s.utf8 = decode('610062', 'hex')
                   AND float8send(f.approximate) = decode('8000000000000000', 'hex')
            FROM gql.query(g, $gql$
                MATCH (a:Reading)-[e:LINK]->(b) OPTIONAL MATCH (missing:Nonexistent)
                RETURN CASE WHEN a.active THEN COALESCE(missing, MIN(a))
                            WHEN 1 / 0 > 0 THEN b ELSE NULL END AS chosen,
                       CASE COALESCE(NULLIF(MAX(e), NULL), e)
                            WHEN NULLIF(e, NULL) THEN e ELSE NULL END AS elected,
                       NULLIF(a, MIN(a)) AS absent,
                       EXISTS { RETURN CASE WHEN a <> b THEN a ELSE b END AS image } AS inherited
            $gql$) AS q(chosen gql.typed_node_value, elected gql.typed_edge_value,
                         absent gql.typed_node_value, inherited boolean),
                LATERAL gql.unpack_property_scalar(gql.get_property_scalar((chosen).properties, 'val')) s,
                LATERAL gql.unpack_property_scalar(gql.get_property_scalar((elected).properties, 'cost')) f),
        'conditional node and edge images preserve their original scalar frames';
    ASSERT (SELECT (chosen).id = first_node AND (elected).id = link
                   AND absent IS NOT DISTINCT FROM NULL AND same_ref AND inherited
                   AND s.utf8 = decode('610062', 'hex')
                   AND float8send(f.approximate) = decode('8000000000000000', 'hex')
            FROM gql.query(g, $gql$
                MATCH (a:Reading)-[e:LINK]->(b) OPTIONAL MATCH (m:Nonexistent)
                RETURN MIN(CASE WHEN a.active THEN a WHEN 1 / 0 > 0 THEN b END) AS chosen,
                       MAX(DISTINCT NULLIF(e, NULL)) AS elected,
                       MIN(NULLIF(a, a)) AS absent,
                       MIN(COALESCE(m, a)) = a AS same_ref,
                       EXISTS { RETURN MIN(COALESCE(m, a)).val = a.val AS checked } AS inherited
            $gql$) AS q(chosen gql.typed_node_value, elected gql.typed_edge_value,
                         absent gql.typed_node_value, same_ref boolean, inherited boolean),
                LATERAL gql.unpack_property_scalar(gql.get_property_scalar((chosen).properties, 'val')) s,
                LATERAL gql.unpack_property_scalar(gql.get_property_scalar((elected).properties, 'cost')) f),
        'unit MIN and MAX preserve a chosen reference or report one eliminated null';
    ASSERT ARRAY(SELECT (chosen).id FROM gql.query(g, $gql$
                MATCH (a), (b)
                RETURN DISTINCT MIN(NULLIF(a, b)) AS chosen ORDER BY chosen DESC NULLS LAST
            $gql$) AS q(chosen gql.typed_node_value))
            IS NOT DISTINCT FROM ARRAY[second_node, first_node, NULL],
        'unit conditional extrema deduplicate and sort by identity after each null elimination';
    ASSERT (SELECT s.utf8 = decode('610062', 'hex')
                   AND float8send(f.approximate) = decode('8000000000000000', 'hex')
                   AND absent IS NULL AND no_fallback IS NULL AND inherited
            FROM gql.query(g, $gql$
                MATCH (a:Reading)-[e:LINK]->(b) OPTIONAL MATCH (m:Nonexistent)
                WHERE (a).active AND COALESCE(m, a).active
                RETURN (CASE WHEN a.active THEN a WHEN 1 / 0 > 0 THEN b END).val AS chosen,
                       NULLIF(e, NULL).cost AS cost,
                       NULLIF(a, a).val AS absent,
                       COALESCE(b, a).val AS no_fallback,
                       EXISTS { RETURN COALESCE(m, a).val = a.val AS checked } AS inherited
            $gql$) AS q(chosen gql.property_scalar, cost gql.property_scalar,
                         absent gql.property_scalar, no_fallback gql.property_scalar, inherited boolean),
                LATERAL gql.unpack_property_scalar(chosen) s,
                LATERAL gql.unpack_property_scalar(cost) f),
        'property access preserves selected frames; it does not skip a reference with a missing key';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (a:Reading)-[e:LINK]->()
                                   RETURN COALESCE(a, e).cost AS incompatible')
            AS q(incompatible gql.property_scalar);
        RAISE EXCEPTION 'a property source combined incompatible reference domains';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    ASSERT ARRAY(SELECT (image).id FROM gql.query(g, $gql$
            MATCH (a), (b) OPTIONAL MATCH (missing:Nonexistent)
            RETURN DISTINCT CASE WHEN a = b THEN MIN(missing) ELSE a END AS image
            ORDER BY image DESC NULLS LAST
            $gql$) AS q(image gql.typed_node_value))
            IS NOT DISTINCT FROM ARRAY[second_node, first_node, NULL],
        'conditional keys emit a warning once per selected null extremum and retain one null result';
    ASSERT (SELECT COUNT(*) = 1 AND bool_and((image).id = link)
            FROM gql.query(g, $gql$
                MATCH (a:Reading)-[e:LINK]->(b), (m)
                RETURN DISTINCT CASE WHEN a <> b THEN e END AS image, m.metric ORDER BY image
            $gql$) AS q(image gql.typed_edge_value, metric gql.property_scalar)),
        'reference identity and checked numeric equality are independent conditional DISTINCT keys';
    ASSERT (SELECT kept AND NOT eliminated FROM gql.query(g, $gql$
            MATCH (a:Reading)-[:LINK]->(b)
            RETURN EXISTS { MATCH (c) RETURN DISTINCT COALESCE(a, c) AS image
                            ORDER BY image LIMIT 1 } AS kept,
                   EXISTS { MATCH (c) RETURN DISTINCT COALESCE(a, c) AS image
                            ORDER BY image OFFSET 1 } AS eliminated
            $gql$) AS q(kept boolean, eliminated boolean)),
        'FIXED EXISTS deduplicates inherited conditional references before applying its page';
    ASSERT (SELECT total = 4 AND unique_nodes = 2 AND unique_pairs = 2
            FROM gql.query(g, $gql$
                MATCH (a), (b) OPTIONAL MATCH (m:Nonexistent)
                RETURN COUNT(COALESCE(m, a)) AS total,
                       COUNT(DISTINCT CASE WHEN m IS NULL THEN a
                                           WHEN 1 / 0 > 0 THEN b END) AS unique_nodes,
                       COUNT(DISTINCT CASE WHEN a.active THEN NULLIF(a, b) ELSE a END) AS unique_pairs
                GROUP BY ()
            $gql$) AS q(total bigint, unique_nodes bigint, unique_pairs bigint)),
        'COUNT accepts conditional references, deduplicates by ID and eliminates nulls';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (a:Reading)-[e:LINK]->()
                                   RETURN COALESCE(a, e) IS NOT NULL AS incompatible')
            AS q(incompatible boolean);
        RAISE EXCEPTION 'a conditional combined incompatible reference domains';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
            'MATCH (n) OPTIONAL MATCH (b:Nonexistent)
             RETURN (CASE NULLIF(MIN(b), n) WHEN n, NULL THEN 1 / 0 > 0
                     WHEN IS NULL THEN TRUE ELSE 1 / 0 > 0 END) IS TRUE AS checked LIMIT 0')
                AS q(checked boolean));
    ASSERT (SELECT count(*) = 1 AND bool_and((n).id = first_node)
            FROM gql.query(g, 'MATCH (n:Reading), (m) RETURN DISTINCT n, m.metric')
                AS q(n gql.typed_node_value, metric gql.property_scalar)),
        'element identity and mixed numeric equality are independent DISTINCT keys';
    ASSERT (SELECT (n).id = first_node AND s.utf8 = decode('610063', 'hex')
            FROM gql.query(g, 'MATCH (n:Reading), (m), (w)
                               RETURN DISTINCT n, m.phrase AS k ORDER BY k DESC LIMIT 1')
                AS q(n gql.typed_node_value, k gql.property_scalar),
                LATERAL gql.unpack_property_scalar(k) s);
    ASSERT (SELECT count(*) = 1 AND bool_and((((p).edges)[1]).id = link AND
                (ns[1]).id = second_node AND ((items[2]).edge).id = link)
            FROM gql.query(g, 'MATCH p = ()<-[:LINK]-(:Reading), (n)
                               RETURN DISTINCT p, NODES(p), ELEMENTS(p)')
                AS q(p gql.typed_path_value, ns gql.typed_node_value[], items gql.typed_path_element[]));
    ASSERT ARRAY(SELECT (n).id FROM gql.query(g,
            'MATCH (n), (m) RETURN DISTINCT n AS image ORDER BY image DESC')
                AS q(n gql.typed_node_value)) = ARRAY[second_node, first_node];
    ASSERT (SELECT count(*) = 1 AND bool_and(e IS NOT DISTINCT FROM NULL AND p IS NOT DISTINCT FROM NULL)
            FROM gql.query(g, 'MATCH (n) OPTIONAL MATCH p = (:Nonexistent)-[e]->()
                               RETURN DISTINCT e, p')
                AS q(e gql.typed_edge_value, p gql.typed_path_value));
    ASSERT (SELECT hit AND inherited AND NOT dropped FROM gql.query(g,
        'MATCH p = (:Reading)-[:LINK]->(n)
         RETURN EXISTS { MATCH q = (:Reading)-[e:LINK]->(), (w) RETURN DISTINCT q, e } AS hit,
                EXISTS { RETURN p, n } AS inherited,
                EXISTS { MATCH (r:Reading) RETURN r LIMIT 0 } AS dropped')
        AS q(hit boolean, inherited boolean, dropped boolean));
    ASSERT (SELECT id = second_node FROM gql.query(g,
        'MATCH (n) ORDER BY n.metric DESC, GRAPH_ID(n) DESC LIMIT 1 RETURN GRAPH_ID(n)')
        AS q(id gql.graphid)),
        'integer and FLOAT equality makes the second sort key decisive';
    ASSERT (SELECT id = first_node FROM gql.query(g,
        'MATCH (n) ORDER BY n.phrase LIMIT 1 MATCH (n) RETURN GRAPH_ID(n)')
        AS q(id gql.graphid)),
        'inter-MATCH ordering preserves the string bytes after U+0000';
    ASSERT (SELECT id = first_node FROM gql.query(g,
        'MATCH (n) RETURN GRAPH_ID(n) ORDER BY n.val NULLS LAST LIMIT 1')
        AS q(id gql.graphid)),
        'a hidden ORDER BY key applies null placement';
    ASSERT (SELECT hit FROM gql.query(g,
        'MATCH (n:Reading) RETURN EXISTS { ORDER BY n.val LIMIT 1 RETURN 1 }')
        AS q(hit boolean));
    ASSERT (SELECT present AND inherited AND optional_row AND merged AND ordered_extremum
            FROM gql.query(g,
                'MATCH (a:Reading)
                 RETURN EXISTS { MATCH (n:Reading) RETURN n.val } AS present,
                        EXISTS { RETURN a.val } AS inherited,
                        EXISTS { OPTIONAL MATCH (z:Nonexistent) RETURN DISTINCT z.val } AS optional_row,
                        NOT EXISTS { MATCH (n) RETURN DISTINCT n.metric OFFSET 1 } AS merged,
                        EXISTS { MATCH (n) RETURN DISTINCT MAX(n.phrase) AS v
                                 ORDER BY v DESC OFFSET 1 } AS ordered_extremum')
                AS q(present boolean, inherited boolean, optional_row boolean,
                     merged boolean, ordered_extremum boolean));
    ASSERT (SELECT absent IS NULL FROM gql.query_typed(g,
        'OPTIONAL MATCH (n:Nonexistent) RETURN n.val', '{}'::gql.parameter[])
        AS q(absent gql.property_scalar));
    ASSERT (SELECT flag IS TRUE FROM gql.query(g, 'RETURN EXISTS { (:Reading)-[:LINK]->() }')
        AS q(flag boolean));
    ASSERT (SELECT id = first_node FROM gql.query(g,
        'MATCH (n) RETURN n.val AS value_col, GRAPH_ID(n) AS id ORDER BY id LIMIT 1')
        AS q(value_col gql.property_scalar, id gql.graphid));
    ASSERT (SELECT id = second_node FROM gql.query(g,
        'MATCH (n) WHERE n.val IS NULL RETURN GRAPH_ID(n)') AS q(id gql.graphid));
    ASSERT (SELECT id = first_node FROM gql.query(g,
        'MATCH (n WHERE n.val IS NOT NULL)-[:LINK]->() RETURN GRAPH_ID(n)') AS q(id gql.graphid));
    ASSERT (SELECT flag IS TRUE FROM gql.query(g,
        'RETURN EXISTS { (n) WHERE n.val IS NULL }') AS q(flag boolean));
    ASSERT (SELECT hits = 1 FROM gql.query(g,
        'MATCH (n) RETURN COUNT(n.val) GROUP BY ()') AS q(hits bigint));
    ASSERT (SELECT hits = 0 FROM gql.query(g,
        'OPTIONAL MATCH (n:Nonexistent) RETURN COUNT(n.val)') AS q(hits bigint));
    ASSERT (SELECT metric = 1 AND zero = 1 AND phrase = 2 AND present = 1
            FROM gql.query(g, 'MATCH (n) RETURN COUNT(DISTINCT n.metric), COUNT(DISTINCT n.zero),
                COUNT(DISTINCT n.phrase), COUNT(DISTINCT n.val) GROUP BY ()')
                AS q(metric bigint, zero bigint, phrase bigint, present bigint));
    ASSERT (SELECT hits = 0 FROM gql.query(g,
        'OPTIONAL MATCH (n:Nonexistent) RETURN COUNT(DISTINCT n.val)') AS q(hits bigint));
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n) RETURN COUNT(DISTINCT n.weight) GROUP BY () LIMIT 0') AS q(hits bigint);
        RAISE EXCEPTION 'a terminal limit hid incomparable operands of COUNT(DISTINCT)';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ASSERT (SELECT gql.property_scalar_send(zero) = gql.property_scalar_send(gql.pack_property_scalar('-0'::float8))
                AND gql.property_scalar_send(whole) = gql.property_scalar_send(gql.pack_property_scalar(42))
                AND gql.property_scalar_send(phrase) = gql.property_scalar_send(gql.get_property_scalar(props, 'phrase'))
                AND gql.property_scalar_send(active) = gql.property_scalar_send(gql.pack_property_scalar(false))
            FROM gql.query(g, 'MATCH (n)
                RETURN MIN(DISTINCT n.Val), MAX(n.Val), MIN(n.phrase), MIN(n.active) GROUP BY ()')
                AS q(zero gql.property_scalar, whole gql.property_scalar,
                     phrase gql.property_scalar, active gql.property_scalar));
    ASSERT (SELECT count(*) = 2 AND bool_and(gql.property_scalar_send(p) = gql.property_scalar_send(
                CASE WHEN id = first_node THEN gql.pack_property_scalar(42) ELSE gql.pack_property_scalar('-0'::float8) END))
            FROM gql.query(g, 'MATCH (n) RETURN MAX(n.Val), GRAPH_ID(n) AS nid ORDER BY nid')
                AS q(p gql.property_scalar, id gql.graphid));
    ASSERT (SELECT p IS NULL FROM gql.query(g,
        'MATCH (n:Nonexistent) RETURN MAX(n.Val) GROUP BY ()') AS q(p gql.property_scalar));
    ASSERT (SELECT id = second_node FROM gql.query(g,
        'MATCH (n) RETURN n.Val AS p, GRAPH_ID(n) ORDER BY p LIMIT 1')
        AS q(p gql.property_scalar, id gql.graphid));
    ASSERT (SELECT id = first_node FROM gql.query(g,
        'MATCH (n) RETURN MAX(n.Val) AS p, GRAPH_ID(n) ORDER BY p DESC LIMIT 1')
        AS q(p gql.property_scalar, id gql.graphid));
    ASSERT (SELECT p IS NULL FROM gql.query(g,
        'MATCH (n) RETURN n.val AS p ORDER BY p NULLS FIRST LIMIT 1') AS q(p gql.property_scalar));
    ASSERT (SELECT count(*) = 1 FROM gql.query(g,
        'MATCH (n) RETURN DISTINCT n.metric') AS q(p gql.property_scalar));
    ASSERT (SELECT count(*) = 1 FROM gql.query(g,
        'MATCH (n) RETURN DISTINCT MIN(n.zero) AS p ORDER BY p DESC') AS q(p gql.property_scalar));
    ASSERT (SELECT gql.property_scalar_send(phrase) =
                gql.property_scalar_send(gql.pack_property_scalar(decode('610063', 'hex')))
            FROM gql.query(g, 'MATCH (n) RETURN DISTINCT n.metric, n.phrase AS phr ORDER BY phr DESC LIMIT 1')
                AS q(metric gql.property_scalar, phrase gql.property_scalar));
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n) RETURN n.weight AS p ORDER BY p LIMIT 0') AS q(p gql.property_scalar);
        RAISE EXCEPTION 'a terminal limit hid incomparable typed sort keys';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n) RETURN DISTINCT n.weight LIMIT 0') AS q(p gql.property_scalar);
        RAISE EXCEPTION 'a terminal limit hid incomparable DISTINCT results';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n), (m) RETURN DISTINCT n AS row_node, m AS peer,
                CASE WHEN n = m THEN n.weight END AS p ORDER BY row_node, peer LIMIT 0')
            AS q(row_node gql.typed_node_value, peer gql.typed_node_value, p gql.property_scalar);
        RAISE EXCEPTION 'reference keys and intervening NULLs masked incomparable typed fields in DISTINCT';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ASSERT ARRAY(SELECT (row_node).id FROM gql.query(g,
            'MATCH (n), (m) RETURN DISTINCT n AS row_node, m.metric AS p ORDER BY row_node DESC')
        AS q(row_node gql.typed_node_value, p gql.property_scalar)) = ARRAY[second_node, first_node],
        'multi-column DISTINCT keeps the requested identity order and deduplicates equal INTEGER and FLOAT values';
    ASSERT (SELECT flag IS TRUE FROM gql.query(g,
        'RETURN EXISTS { MATCH (n) RETURN MIN(n.Val) GROUP BY () }') AS q(flag boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'OPTIONAL MATCH (n:Nonexistent) RETURN MIN(DISTINCT n.val) LIMIT 0') AS q(p gql.property_scalar));
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n) RETURN MAX(DISTINCT n.weight) GROUP BY () LIMIT 0') AS q(p gql.property_scalar);
        RAISE EXCEPTION 'a terminal limit hid incomparable operands of a typed extremum';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ASSERT (SELECT id = first_node FROM gql.query(g,
        'MATCH (a)-[e]->() WHERE a.Val > e.cost AND a.weight > 0.1 AND e.cost = 0
         RETURN GRAPH_ID(a)') AS q(id gql.graphid));
    ASSERT (SELECT id = first_node FROM gql.query(g,
        'MATCH (n:Reading {Val: 42, active: TRUE}) RETURN GRAPH_ID(n)') AS q(id gql.graphid));
    ASSERT (SELECT id = first_node FROM gql.query_typed(g,
        'MATCH (n) WHERE n.val = $str AND n.Val = $flt RETURN GRAPH_ID(n)',
        ARRAY[ROW('str', gql.pack_property_scalar(decode('610062', 'hex')))::gql.parameter,
              ROW('flt', gql.pack_property_scalar(42::float8))::gql.parameter])
        AS q(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (n) WHERE n.val = NULL RETURN GRAPH_ID(n)') AS q(id gql.graphid));
    ASSERT (SELECT n = 3 AND nfd AND a.utf8 = decode('4100', 'hex') AND b.utf8 = decode('c3a900c3a9', 'hex')
                AND c.utf8 = decode('6100627a', 'hex')
            FROM gql.query(g, $gql$MATCH (n:Reading)
                RETURN CHAR_LENGTH(n.val), LEFT(UPPER(n.val), n.take_len), NORMALIZE(n.decomposed, NFC),
                    TRIM(n.val) || 'z', n.decomposed IS NFD NORMALIZED$gql$)
                AS q(n int, head gql.property_scalar, composed gql.property_scalar, suffixed gql.property_scalar, nfd bool),
                LATERAL gql.unpack_property_scalar(head) a,
                LATERAL gql.unpack_property_scalar(composed) b,
                LATERAL gql.unpack_property_scalar(suffixed) c);
    ASSERT (SELECT a.utf8 = decode('610062', 'hex')
            FROM gql.query(g, $gql$MATCH (n:Reading)
                RETURN CASE WHEN n.active AND GRAPH_ID(n) > 0 THEN LOWER(n.val) ELSE LOWER(n.Val) END$gql$)
                AS q(p gql.property_scalar), LATERAL gql.unpack_property_scalar(p) a);
    ASSERT (SELECT a.utf8 = decode('610062', 'hex') AND b.utf8 = decode('410042', 'hex') AND gone IS NULL
            FROM gql.query(g, $gql$MATCH (n:Reading)
                RETURN CASE n.weight WHEN 0.1 THEN UPPER(n.Val) WHEN 1e-1 THEN LOWER(n.val) END,
                    NULLIF(UPPER(n.val), n.phrase), NULLIF(LOWER(n.val), n.phrase)$gql$)
                AS q(p gql.property_scalar, kept gql.property_scalar, gone gql.property_scalar),
                LATERAL gql.unpack_property_scalar(p) a, LATERAL gql.unpack_property_scalar(kept) b);
    ASSERT (SELECT exact_value IS NOT NULL AND equal_float IS NULL AND matched IS NULL
                AND s.utf8 = decode('610062', 'hex')
            FROM gql.query(g, $gql$MATCH (n:Reading)
                RETURN NULLIF(n.weight, 0.1), NULLIF(n.weight, 1e-1),
                    NULLIF(n.val, 'a\u0000b'), NULLIF(NULLIF(n.val, 'x'), 'y')$gql$)
                AS q(exact_value gql.property_scalar, equal_float gql.property_scalar,
                     matched gql.property_scalar, kept gql.property_scalar),
                LATERAL gql.unpack_property_scalar(kept) s);
    ASSERT (SELECT float8send(s.approximate) = decode('8000000000000000', 'hex')
            FROM gql.query(g, 'MATCH (n) RETURN NULLIF(n.Val, 1) AS v ORDER BY v LIMIT 1')
                AS q(v gql.property_scalar), LATERAL gql.unpack_property_scalar(v) s);
    ASSERT (SELECT count(*) = 1 FROM gql.query(g,
        'MATCH (n) RETURN DISTINCT NULLIF(n.metric, 0)') AS q(v gql.property_scalar));
    ASSERT (SELECT id = first_node FROM gql.query(g,
        'MATCH (n) WHERE NULLIF(n.active, FALSE) RETURN GRAPH_ID(n)') AS q(id gql.graphid));
    ASSERT (SELECT missing IS NULL FROM gql.query(g,
        'OPTIONAL MATCH (n:Nonexistent) RETURN NULLIF(n.val, n.phrase)') AS q(missing gql.property_scalar));
    ASSERT (SELECT (chosen).id = first_node AND missing IS NOT DISTINCT FROM NULL
            FROM gql.query(g, 'MATCH (n:Reading)
                WHERE (n = NULLIF(NULL, n.val)) IS UNKNOWN
                RETURN COALESCE(NULLIF(NULL, n.val), n),
                       CASE WHEN TRUE THEN NULLIF(NULL, n.val) ELSE n END')
                AS q(chosen gql.typed_node_value, missing gql.typed_node_value)),
        'an open property comparand preserves contextual reference typing and nulls';
    ASSERT (SELECT s.utf8 = decode('610062', 'hex') AND r.truth IS TRUE AND whole.whole = 7
            FROM gql.query(g, 'MATCH (n:Reading)
                RETURN CASE WHEN n.active IS FALSE THEN NULLIF(n.val, n.Val)
                            WHEN n.active THEN n.val ELSE n.weight END,
                       CASE n.Val WHEN 41 THEN n.val WHEN 42 THEN n.active END,
                       COALESCE(n.missing, CAST(7 AS INT), NULLIF(n.val, n.Val))')
                AS q(chosen gql.property_scalar, simple gql.property_scalar, fallback gql.property_scalar),
                LATERAL gql.unpack_property_scalar(chosen) s,
                LATERAL gql.unpack_property_scalar(simple) r,
                LATERAL gql.unpack_property_scalar(fallback) whole);
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n:Reading) RETURN CASE WHEN n.active
                THEN CASE WHEN 1 / 0 > 0 THEN (NULL) END ELSE n.val END LIMIT 0')
            AS q(v gql.property_scalar);
        RAISE EXCEPTION 'a computed NULL arm of CASE did not report division by zero';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n:Reading) RETURN COALESCE(CASE WHEN 1 / 0 > 0 THEN (NULL) END, n.val)')
            AS q(v gql.property_scalar);
        RAISE EXCEPTION 'a computed NULL argument of COALESCE did not report division by zero';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ASSERT (SELECT a = b AND a = c AND a = gql.get_property_scalar(props, 'val')
            FROM gql.query(g, 'MATCH (n:Reading)
                RETURN CASE WHEN NOT n.active THEN CASE WHEN 1 / 0 > 0 THEN (NULL) END ELSE n.val END,
                       COALESCE(n.val, CASE WHEN 1 / 0 > 0 THEN (NULL) END),
                       COALESCE(CASE WHEN n.active THEN NULLIF(NULL, 1) END, n.val)')
                AS q(a gql.property_scalar, b gql.property_scalar, c gql.property_scalar)),
        'unused computed NULL arms are skipped and evaluated nulls allow fallback';
    ASSERT (SELECT b.truth IS FALSE AND s.utf8 = decode('7a007a', 'hex')
            FROM gql.query(g, $gql$OPTIONAL MATCH (n:Nonexistent)
                RETURN COALESCE(n.val, FALSE), COALESCE(n.val, NULL, 'z\u0000z')$gql$)
                AS q(bool_value gql.property_scalar, str_value gql.property_scalar),
                LATERAL gql.unpack_property_scalar(bool_value) b,
                LATERAL gql.unpack_property_scalar(str_value) s);
    ASSERT (SELECT count(*) = 1 FROM gql.query(g,
            'MATCH (n) RETURN DISTINCT CASE WHEN n.active THEN n.metric ELSE n.metric END')
            AS q(v gql.property_scalar));
    ASSERT (SELECT n = 4 FROM gql.query(g,
        'MATCH (n:Reading) RETURN COUNT(*) + CHAR_LENGTH(COALESCE(n.val, n.phrase))') AS q(n numeric));
    ASSERT (SELECT hits = 1 AND s.utf8 = decode('610063', 'hex')
            FROM gql.query(g, 'MATCH (n)
                RETURN COUNT(DISTINCT NULLIF(n.metric, 7)),
                       MAX(DISTINCT COALESCE(n.val, n.phrase)) GROUP BY ()')
                AS q(hits bigint, maximum gql.property_scalar),
                LATERAL gql.unpack_property_scalar(maximum) s);
    ASSERT (SELECT n = 4 FROM gql.query(g, 'MATCH (n:Reading)
                RETURN CHAR_LENGTH(MAX(CASE WHEN n.active THEN n.val ELSE n.weight END)) + COUNT(*)')
                AS q(n numeric));
    ASSERT (SELECT hit FROM gql.query(g, 'RETURN EXISTS {
                MATCH (n) RETURN MAX(COALESCE(n.val, n.phrase)) AS v ORDER BY v DESC OFFSET 1
            }') AS q(hit boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, 'OPTIONAL MATCH (n:Nonexistent)
                RETURN COUNT(DISTINCT NULLIF(n.val, TRUE)) LIMIT 0') AS q(n bigint));
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n)
            RETURN MAX(CASE WHEN n.active THEN n.weight ELSE n.active END) GROUP BY () LIMIT 0')
            AS q(maximum gql.property_scalar);
        RAISE EXCEPTION 'a terminal limit hid incomparable conditional operands of MAX';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ASSERT (SELECT value = '2'::jsonb AND total = 4 FROM gql.query(g,
        'MATCH (n:Reading) RETURN CASE WHEN n.active THEN CHAR_LENGTH(NULLIF(n.val, ''z'')) - 1
                                       ELSE CHAR_LENGTH(NULLIF(n.Val, ''z'')) END,
                                  COUNT(*) + CHAR_LENGTH(NULLIF(n.val, ''z''))')
        AS q(value jsonb, total numeric));
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n:Reading) RETURN NULLIF(n.val, n.Val) LIMIT 0')
            AS q(v gql.property_scalar);
        RAISE EXCEPTION 'a terminal limit hid incomparable NULLIF operands';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ASSERT (SELECT n = 4 FROM gql.query(g,
        'MATCH (n:Reading) RETURN COUNT(*) + CHAR_LENGTH(n.val)') AS q(n numeric));
    ASSERT (SELECT absent IS NULL AND unknown AND missing FROM gql.query(g,
        'OPTIONAL MATCH (n:Nonexistent) RETURN UPPER(n.val), n.active IS UNKNOWN, n.val IS NULL')
        AS q(absent gql.property_scalar, unknown bool, missing bool));
    ASSERT (SELECT id = second_node FROM gql.query(g,
        'MATCH (n WHERE n.active IS FALSE) RETURN GRAPH_ID(n)') AS q(id gql.graphid));
    ASSERT (SELECT id = first_node FROM gql.query(g,
        $gql$MATCH (n) WHERE n.active AND n.val = LOWER('A\u0000B') RETURN GRAPH_ID(n)$gql$)
        AS q(id gql.graphid));
    ASSERT (SELECT same_float AND smaller_exact AND ordered_string FROM gql.query(g,
        $gql$MATCH (n:Reading) RETURN n.weight = 1e-1, 0.1 < n.weight, n.val < n.phrase || 'z'$gql$)
        AS q(same_float bool, smaller_exact bool, ordered_string bool));
    ASSERT (SELECT characters = 3 AND absent IS NULL AND unknown FROM gql.query(g,
            'MATCH (n:Reading)
             RETURN CHAR_LENGTH(CASE WHEN n.active THEN n.val ELSE n.Val END),
                    LEFT(n.val, n.missing), n.explicit_null IS UNKNOWN')
            AS q(characters int, absent gql.property_scalar, unknown bool));
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n:Reading)
             RETURN CHAR_LENGTH(CASE WHEN n.active THEN n.Val ELSE n.val END) LIMIT 0')
            AS q(n int);
        RAISE EXCEPTION 'a terminal limit hid a non-string conditional operand';
    EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
    END;
    FOREACH statement IN ARRAY ARRAY[
        'MATCH (n:Reading) RETURN UPPER(n.Val) LIMIT 0',
        'MATCH (n:Reading) RETURN LEFT(n.val, n.active) LIMIT 0'
    ] LOOP
        BEGIN
            PERFORM FROM gql.query(g, statement) AS q(v gql.property_scalar);
            RAISE EXCEPTION 'a terminal limit hid an invalid slice or string operand: %', statement;
        EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n:Reading) RETURN CHAR_LENGTH(42) LIMIT 0') AS q(n int);
        RAISE EXCEPTION 'a statically invalid operand was accepted';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n WHERE n.Val IS TRUE) RETURN GRAPH_ID(n) LIMIT 0') AS q(id gql.graphid);
        RAISE EXCEPTION 'a terminal limit hid a non-Boolean property operand';
    EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n) WHERE n.val = n.Val RETURN GRAPH_ID(n) LIMIT 0') AS q(id gql.graphid);
        RAISE EXCEPTION 'a terminal limit hid incomparable typed properties';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;

    FOREACH statement IN ARRAY ARRAY[
        'MATCH (n) ORDER BY n.weight LIMIT 0 RETURN GRAPH_ID(n)',
        'MATCH (n) ORDER BY n.weight LIMIT 0 MATCH (:Nonexistent) RETURN GRAPH_ID(n)',
        'MATCH (n) ORDER BY n.weight LIMIT 0 ORDER BY GRAPH_ID(n) LIMIT 1
         MATCH (:Nonexistent) RETURN GRAPH_ID(n)',
        'MATCH (n) RETURN GRAPH_ID(n) ORDER BY n.weight LIMIT 0'
    ] LOOP
        BEGIN
            PERFORM FROM gql.query(g, statement) AS q(id gql.graphid);
            RAISE EXCEPTION 'a page hid incomparable typed order keys: %', statement;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
    END LOOP;
    FOREACH statement IN ARRAY ARRAY[
        'RETURN EXISTS { MATCH (n) RETURN DISTINCT n.weight LIMIT 0 }',
        'RETURN EXISTS { MATCH (n) RETURN MAX(n.weight) AS v ORDER BY v LIMIT 0 }'
    ] LOOP
        BEGIN
            PERFORM FROM gql.query(g, statement) AS q(hit boolean);
            RAISE EXCEPTION 'a nested page hid incomparable typed keys: %', statement;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
    END LOOP;

    ASSERT ARRAY(SELECT (image).id FROM gql.query(g, 'MATCH (n) RETURN n AS image GROUP BY n ORDER BY image DESC')
                AS q(image gql.typed_node_value)) = ARRAY[second_node, first_node],
        'grouped typed node projections preserve element identity and ordering';
    ASSERT (SELECT (image).id = link AND c = 1
            FROM gql.query(g, 'MATCH ()-[e:LINK]->() RETURN e AS image, COUNT(*) AS c GROUP BY e ORDER BY image')
                AS q(image gql.typed_edge_value, c bigint)),
        'grouped typed edge projections preserve element identity and ordering';
    ASSERT (SELECT count(*) = 1 AND max(c) = 2
                AND max(COALESCE((gql.unpack_numeric_scalar(m)).exact,
                                 (gql.unpack_numeric_scalar(m)).approximate::numeric)) = 42
                AND max(COALESCE((gql.unpack_numeric_scalar(m1)).exact,
                                 (gql.unpack_numeric_scalar(m1)).approximate::numeric)) = 43
            FROM gql.query(g,
                'MATCH (n) RETURN n.metric AS m, n.metric + 1 AS m1, COUNT(*) AS c GROUP BY n.metric ORDER BY m1')
                AS q(m gql.property_scalar, m1 gql.property_scalar, c bigint)),
        'GROUP BY on open properties deduplicates equal INT and FLOAT values and supports dependent compound open scalars';
    ASSERT ARRAY(SELECT COALESCE((gql.unpack_numeric_scalar(v)).exact,
                                 (gql.unpack_numeric_scalar(v)).approximate::numeric)
                 FROM gql.query(g,
                     'MATCH (n) RETURN COALESCE(n.val, n.phrase) AS s, n.Val + 1 AS v, GRAPH_ID(n) AS id GROUP BY n ORDER BY v')
                     AS q(s gql.property_scalar, v gql.property_scalar, id gql.graphid)) = ARRAY[1::numeric, 43::numeric]
        AND ARRAY(SELECT (gql.unpack_property_scalar(s)).utf8
                  FROM gql.query(g,
                      'MATCH (n) RETURN COALESCE(n.val, n.phrase) AS s, n.Val + 1 AS v, GRAPH_ID(n) AS id GROUP BY n, n.Val ORDER BY n.Val')
                      AS q(s gql.property_scalar, v gql.property_scalar, id gql.graphid)) =
            ARRAY[decode('610063', 'hex'), decode('610062', 'hex')],
        'functional dependency from grouped typed node allows open property and compound open scalar projections and sort keys';
    ASSERT ARRAY(SELECT c FROM gql.query(g,
                'MATCH (n) RETURN n.val AS s, COUNT(*) AS c GROUP BY n.val ORDER BY s NULLS FIRST')
                AS q(s gql.property_scalar, c bigint)) = ARRAY[1::bigint, 1::bigint]
        AND (ARRAY(SELECT s FROM gql.query(g,
                'MATCH (n) RETURN n.val AS s, COUNT(*) AS c GROUP BY n.val ORDER BY s NULLS FIRST')
                AS q(s gql.property_scalar, c bigint)))[1] IS NULL,
        'GROUP BY on nullable open property preserves NULL group and ordering';
    ASSERT (SELECT count(*) = 1 AND max(c) = 2
            FROM gql.query(g,
                'MATCH (n) RETURN CASE WHEN n.active THEN n.metric ELSE n.metric END AS m, COUNT(*) AS c ' ||
                'GROUP BY CASE WHEN n.active THEN n.metric ELSE n.metric END ORDER BY m')
                AS q(m gql.property_scalar, c bigint)),
        'GROUP BY on compound open scalar expression deduplicates across numeric kinds';
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n) RETURN n.Val + 1 AS v GROUP BY n.metric') AS q(v gql.property_scalar);
        RAISE EXCEPTION 'an ungrouped open property inside a compound projection was accepted';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;

    FOREACH statement IN ARRAY ARRAY[
        'SELECT v FROM CURRENT_GRAPH { MATCH (n) RETURN n.val AS v }',
        'SELECT v FROM CURRENT_GRAPH { MATCH (n) RETURN MIN(n.val) AS v }',
        'SELECT v FROM CURRENT_GRAPH { MATCH (n) RETURN NULLIF(n.val, ''x'') AS v }'
    ] LOOP
        ASSERT (SELECT count(v) = 1 AND bool_and(s.utf8 = decode('610062','hex'))
                       AND count(*) = 2
                FROM gql.query(g, statement) AS q(v gql.property_scalar)
                LEFT JOIN LATERAL gql.unpack_property_scalar(v) s ON true), statement;
    END LOOP;

    FOREACH statement IN ARRAY ARRAY[
        'MATCH p = ()-[]->() RETURN p AS image ORDER BY image',
        'SELECT image FROM CURRENT_GRAPH { MATCH p = ()-[]->() RETURN p AS image }',
        'MATCH p = ()-[]->() RETURN p AS image GROUP BY p',
        'MATCH (n) RETURN CAST(n.Val AS INTEGER)'
    ] LOOP
        BEGIN
            PERFORM FROM gql.query(g, statement) AS q(p gql.property_scalar);
            RAISE EXCEPTION 'an unsupported typed property operation was accepted: %', statement;
        EXCEPTION WHEN feature_not_supported THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM gql.create_node(g, '{"val":1}');
        RAISE EXCEPTION 'the JSONB API accepted a typed graph';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.execute(g, 'INSERT (:Reading)') AS q(n bigint);
        RAISE EXCEPTION 'the JSONB writer accepted a typed graph';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        UPDATE typed_open._graph SET format = 'native-v2';
        PERFORM gql._check_graph(g);
        RAISE EXCEPTION 'graph storage validation accepted a mismatched catalog entry';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
    END;
    ASSERT gql._check_graph(g);

    GRANT USAGE ON SCHEMA gql, typed_open TO gql_typed_reader;
    GRANT SELECT ON typed_open._graph, typed_open.nodes, typed_open.edges TO gql_typed_reader;
    ALTER TABLE typed_open.nodes ENABLE ROW LEVEL SECURITY;
    CREATE POLICY visible_readings ON typed_open.nodes TO gql_typed_reader
        USING (labels @> ARRAY['Reading']);
    SET LOCAL ROLE gql_typed_reader;
    ASSERT (SELECT count(*) = 1 AND bool_and(gql.property_scalar_send(p) = gql.property_scalar_send(
                gql.get_property_scalar(props, 'val')))
            FROM gql.query(g, 'MATCH (n) RETURN n.val') AS q(p gql.property_scalar));
    ASSERT (SELECT gql.property_scalar_send(p) = gql.property_scalar_send(gql.get_property_scalar(props, 'weight'))
            FROM gql.query(g, 'MATCH (n) RETURN MIN(n.weight) GROUP BY ()') AS q(p gql.property_scalar));
    ASSERT (SELECT count(*) = 1 AND bool_and((n).id = first_node)
            FROM gql.query(g, 'MATCH (n), (m) RETURN DISTINCT MIN(n)') AS q(n gql.typed_node_value));
    ASSERT (SELECT count(*) = 1 AND bool_and(s.utf8 = decode('610062', 'hex'))
            FROM gql.query(g, 'MATCH (n) RETURN DISTINCT MIN(n).val AS chosen ORDER BY chosen')
                AS q(p gql.property_scalar), LATERAL gql.unpack_property_scalar(p) s),
        'a unit reference extremum reads the property through RLS';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, $gql$
        MATCH (n) OPTIONAL MATCH (m WHERE m.active IS FALSE)
        RETURN COALESCE(MIN(m), n).val AS chosen LIMIT 0
        $gql$) AS q(p gql.property_scalar)),
        'one null elimination is reported for the hidden reference, even through LIMIT 0';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ()-[e:LINK]->() RETURN DISTINCT MAX(e)') AS q(e gql.typed_edge_value));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH ()-[e:LINK]->() RETURN e.cost') AS q(p gql.property_scalar));
    ASSERT (SELECT s.utf8 = decode('610062', 'hex')
            FROM gql.query(g, 'MATCH p = (:Reading) RETURN p') AS q(p gql.typed_path_value),
                 LATERAL gql.unpack_property_scalar(
                     gql.get_property_scalar((((p).nodes)[1]).properties, 'val')) s);
    ASSERT (SELECT p IS NOT DISTINCT FROM NULL AND e IS NOT DISTINCT FROM NULL
            FROM gql.query(g, 'OPTIONAL MATCH p = (:Reading)-[e:LINK]->() RETURN p, e')
                AS q(p gql.typed_path_value, e gql.typed_edge_value));
    ASSERT (SELECT NOT hit FROM gql.query(g,
        'RETURN EXISTS { MATCH p = (:Reading)-[e:LINK]->() RETURN p, e }')
        AS q(hit boolean));
    ASSERT (SELECT NOT hit FROM gql.query(g,
        'RETURN EXISTS { MATCH (n) WHERE n.val IS NULL RETURN n.metric }')
        AS q(hit boolean));
    ASSERT (SELECT (n).id = first_node FROM gql.query(g,
        'MATCH (n) ORDER BY CASE WHEN EXISTS { (m WHERE m.val IS NULL AND n.active IS TRUE) }
                                THEN 1 / 0 ELSE 0 END LIMIT 1 RETURN n')
        AS q(n gql.typed_node_value)),
        'a correlated input sort in a typed graph cannot see an RLS-hidden witness';
    RESET ROLE;

    ALTER ROLE gql_typed_reader SET pg_gql.home_graph TO 'typed_open';
    CREATE SEQUENCE typed_open.property_read_visits;
    GRANT USAGE ON SEQUENCE typed_open.property_read_visits TO gql_typed_reader;
    CREATE POLICY reached_property_reads ON typed_open.nodes AS RESTRICTIVE FOR SELECT TO gql_typed_reader
        USING (CASE WHEN labels @> ARRAY['Reading']
                    THEN nextval('typed_open.property_read_visits') % 3 <> 2 ELSE false END);
    SET LOCAL SESSION AUTHORIZATION gql_typed_reader;
    statement := 'MATCH (n:Reading) RETURN COALESCE(' || repeat('COALESCE(n, NULL).weight, ', 520) ||
        '-COALESCE(n, NULL).active) AS v';
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT approximate = 0.1::float8 FROM gql.request(statement) AS q(v gql.property_scalar),
                 LATERAL gql.unpack_numeric_scalar(v)),
        'a hidden computed property is retried at the next reached occurrence';
    ASSERT currval('typed_open.property_read_visits') = 3,
        'only the MATCH and the first two lookups check RLS';
    statement := 'MATCH (n:Reading) RETURN COALESCE(' ||
        repeat('(CASE WHEN EXISTS { (:Reading) } THEN n END).weight, ', 520) ||
        '-COALESCE(n, NULL).active) AS v';
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT approximate = 0.1::float8 FROM gql.request(statement) AS q(v gql.property_scalar),
                 LATERAL gql.unpack_numeric_scalar(v)),
        'identical selector probes only share their plan, not their RLS-visible result';
    ASSERT currval('typed_open.property_read_visits') = 7,
        'the first probe misses, the second hits, and only the selected reference is read';
    statement := 'RETURN COALESCE(' || repeat('NULLIF(EXISTS { (:Reading) }, FALSE), ', 520) ||
        '1 / 0 = 0) AS hit';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(statement))
        AND (SELECT hit FROM gql.request(statement) AS q(hit boolean));
    ASSERT currval('typed_open.property_read_visits') = 9,
        'compiled NULLIF retries after a hidden witness and skips the remaining probes after a hit';
    DECLARE
        body constant text := 'EXISTS { RETURN COALESCE(' ||
            repeat('NULLIF(EXISTS { (:Reading) }, FALSE), ', 520) || 'FALSE) AS witness }';
    BEGIN
        statement := 'RETURN CASE ' || repeat('WHEN FALSE THEN FALSE ', 520) ||
            'WHEN NOT ' || body || ' THEN FALSE WHEN ' || body || ' THEN TRUE ELSE FALSE END AS hit';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(statement))
            AND (SELECT hit FROM gql.request(statement) AS q(hit boolean));
        ASSERT currval('typed_open.property_read_visits') = 12,
            'each reached shared ancestor evaluates its wide projection with fresh RLS checks';
    END;
    statement := 'MATCH (n:Reading) RETURN COALESCE(' ||
        repeat('CASE WHEN EXISTS { (:Reading) } THEN n END, ', 520) ||
        'CASE WHEN EXISTS { RETURN 1 / 0 AS bad } THEN n END) AS chosen';
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT (chosen).id = first_node FROM gql.request(statement) AS q(chosen gql.typed_node_value));
    ASSERT currval('typed_open.property_read_visits') = 15,
        'a wide element COALESCE retries a hidden probe, then stops at the selected identity';
    statement := 'RETURN ' || repeat('EXISTS { (:Reading) } AND ', 520) ||
        'EXISTS { RETURN 1/0 AS bad } AS hit';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(statement))
        AND (SELECT ARRAY(SELECT hit FROM gql.request(statement) AS q(hit boolean))) = ARRAY[false];
    ASSERT currval('typed_open.property_read_visits') = 17,
        'a flat Boolean projection rechecks RLS per reached probe and stops at the first miss';
    RESET SESSION AUTHORIZATION;
    DROP POLICY reached_property_reads ON typed_open.nodes;
    DROP SEQUENCE typed_open.property_read_visits;

    -- Keep the reader identity across rollbacks until RESET SESSION AUTHORIZATION.
    SET SESSION AUTHORIZATION gql_typed_reader;
    COMMIT;
    DECLARE
        prefix text := '';
        probes text;
        suffix constant text := repeat(' } AS witness', 4);
    BEGIN
        FOR layer IN 1..5 LOOP
            prefix := prefix || 'MATCH ' ||
                (SELECT string_agg(format('(w%s_%s:Reading)', layer, i), ', ' ORDER BY i)
                 FROM generate_series(1, 128) i) || ' RETURN ';
            IF layer < 5 THEN
                prefix := prefix || 'EXISTS { ';
            END IF;
        END LOOP;
        SELECT string_agg(format('EXISTS { RETURN w1_1.metric + %s AS p }', i), ' AND ' ORDER BY i)
        INTO probes FROM generate_series(1, 520) i;
        statement := prefix || probes || ' AS witness' || suffix;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(statement)
                     ORDER BY character_position) = ARRAY['GA04@1','GA04@'||strpos(statement,'MATCH (w2_1:')]
            AND (SELECT ARRAY(SELECT hit FROM gql.request(statement) AS q(hit boolean))) = ARRAY[true],
            'outlined probes can inherit a binding across multiple wide scopes';
        BEGIN
            PERFORM FROM gql.request(prefix || probes ||
                ' AND EXISTS { RETURN 1 / (w1_1.metric - w3_1.metric) AS p } AS witness' || suffix)
                AS q(hit boolean);
            RAISE EXCEPTION 'a reached probe did not receive both ancestor bindings';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        prefix := 'MATCH ' ||
            (SELECT string_agg(format('(w%s:Reading)', i), ', ' ORDER BY i)
             FROM generate_series(1, 128) i) || ' RETURN ';
        SELECT string_agg(format('EXISTS { RETURN w%s.metric + w%s.metric + %s AS p }',
            1 + i / 127, 1 + (i % 127 + 1 + i / 127) % 128, i), ' AND ' ORDER BY i)
        INTO probes FROM generate_series(0, 1999) i;
        statement := prefix || probes || ' AS witness';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
            AND (SELECT ARRAY(SELECT hit FROM gql.request(statement) AS q(hit boolean))) = ARRAY[true],
            'different probe inputs share working-row columns without widening the scalar input per probe';
    END;
    statement := $gql$
        MATCH ("row item":Reading) WHERE (( /* wrapper */ "row item")).metric = 42
        RETURN ("row item").Val = 42 AS hit,
               EXISTS { RETURN ("row\u0020item").metric AS v } AS inherited,
               ("row item") = 'row item' AS literal
    $gql$;
    ASSERT (SELECT hit AND inherited AND literal
            FROM gql.request(statement) AS q(hit boolean, inherited boolean, literal boolean))
        AND (SELECT count(*) = 5
                AND count(*) FILTER (WHERE feature_id = 'PGGQL_DELIMITED_VARIABLE') = 4
                AND count(*) FILTER (WHERE feature_id = 'GA04'
                                     AND character_position = strpos(statement, 'MATCH')) = 1 FROM gql.flag(statement)),
        'parentheses preserve a double-quoted property source, but not a standalone literal';
    statement := 'MATCH ("row item":Reading) RETURN ' || repeat('1 + (', 96)
        || '(("row item")).metric' || repeat(')', 96) || ' = 138 AS hit';
    ASSERT (SELECT hit FROM gql.request(statement) AS q(hit boolean))
        AND (SELECT count(*) = 3
                    AND count(*) FILTER (WHERE feature_id = 'GA04' AND character_position = 1) = 1
                    AND count(*) FILTER (WHERE feature_id = 'PGGQL_DELIMITED_VARIABLE') = 2 FROM gql.flag(statement)),
        'double-quoted property sources still resolve beyond the direct SQL nesting limit';
    statement := $gql$
        MATCH ("row item":Reading)
        RETURN CASE ("row item").metric WHEN 42 THEN TRUE ELSE FALSE END AS hit,
               CASE 42 WHEN (("row item")).metric THEN TRUE ELSE FALSE END AS compared,
               EXISTS { RETURN CASE (CASE WHEN TRUE THEN `row item` END).metric
                               WHEN 42 THEN TRUE ELSE 1 / 0 = 0 END AS witness } AS inherited
    $gql$;
    ASSERT (SELECT hit AND compared AND inherited FROM gql.request(statement)
            AS q(hit boolean, compared boolean, inherited boolean))
        AND (SELECT count(*) = 5
                AND count(*) FILTER (WHERE feature_id = 'PGGQL_DELIMITED_VARIABLE') = 4
                AND count(*) FILTER (WHERE feature_id = 'GA04'
                                     AND character_position = strpos(statement, 'MATCH')) = 1 FROM gql.flag(statement)),
        'simple CASE accepts property primaries whose sources are parenthesized';
    FOREACH statement IN ARRAY ARRAY[
        'MATCH (n:Reading) RETURN CASE (n.metric) WHEN 42 THEN TRUE END AS hit',
        'MATCH (n:Reading) RETURN CASE 42 WHEN ((n).metric) THEN TRUE END AS hit'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(statement) AS q(hit boolean);
            RAISE EXCEPTION 'a simple CASE accepted a wholly parenthesized operand: %', statement;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM = 'expected a non-parenthesized GQL CASE operand'
                AND detail = 'Status: error: syntax error or access rule violation';
        END;
    END LOOP;
    -- §20.7 SR 5. All result types are resolved before execution, even
    -- on empty input. The static and dynamic partitions can form a union.
    statement := 'MATCH (n:Missing)
                  RETURN CASE WHEN TRUE THEN 1 WHEN FALSE THEN FALSE ELSE n.metric END AS claimed';
    ASSERT NOT EXISTS (SELECT FROM gql.request(statement) AS q(claimed gql.property_scalar));
    ASSERT (SELECT bool_and((gql.unpack_numeric_scalar(claimed)).exact = 1)
            FROM gql.request(replace(statement, 'n:Missing', 'n:Reading')) AS q(claimed gql.property_scalar));
    ASSERT NOT EXISTS (SELECT FROM gql.request(replace(statement, 'WHEN TRUE THEN 1', 'WHEN n.metric THEN 1/0'))
                       AS q(claimed gql.property_scalar));
    BEGIN
        PERFORM FROM gql.request(statement) AS q(claimed jsonb);
        RAISE EXCEPTION 'an empty result bypassed the heading type check';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.request(replace(statement, 'WHEN TRUE THEN 1', 'WHEN 1 THEN 1')) AS q(claimed jsonb);
        RAISE EXCEPTION 'an empty result bypassed the static condition type check';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'GQL Boolean expressions require Boolean operands';
    END;
    BEGIN
        PERFORM FROM gql.request(replace(statement, 'THEN FALSE ELSE', 'THEN unknown_binding.metric ELSE'))
            AS q(claimed gql.property_scalar);
        RAISE EXCEPTION 'an empty result bypassed binding a skipped result expression';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'undefined GQL variable "unknown_binding"';
    END;
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Reading) WHERE COALESCE(TRUE, n.active, 2) RETURN n.val AS claimed')
            AS q(claimed gql.property_scalar);
        RAISE EXCEPTION 'a typed request accepted incompatible COALESCE results in WHERE';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
    END;
    BEGIN
        PERFORM FROM gql.request($gql$
            RETURN CASE WHEN FALSE THEN EXISTS {
                MATCH (n:Reading)
                RETURN CASE n.active WHEN TRUE THEN n.metric WHEN FALSE THEN TRUE ELSE 7 END AS claimed
            } ELSE TRUE END AS hit
        $gql$) AS q(hit boolean);
        RAISE EXCEPTION 'an unused nested query hid incompatible simple CASE results';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
        ASSERT state = '42000' AND detail = 'Status: error: syntax error or access rule violation',
            state || ': ' || detail;
    END;
    ASSERT (SELECT s.exact = 42 FROM gql.request(
        'MATCH (n:Reading) RETURN COALESCE(n.metric, 7, 1 / 0) AS chosen')
        AS q(chosen gql.property_scalar), LATERAL gql.unpack_numeric_scalar(chosen) s),
        'compatible branches still accept dynamic values without evaluating skipped arms';
    -- Preserve legacy result expression coverage in this block.
    SET LOCAL pg_gql.legacy_vertical_subexpressions = on;
    FOREACH statement IN ARRAY ARRAY[
        'MATCH (n:%1$s) WHERE n.metric = n RETURN TRUE AS hit',
        'MATCH (n:%1$s {metric: n}) RETURN TRUE AS hit',
        'MATCH (n:%1$s) RETURN COALESCE(n, NULL) = n.missing AS hit',
        'MATCH (n:%1$s) RETURN CASE n WHEN n.metric THEN TRUE ELSE FALSE END AS hit',
        'MATCH (n:%1$s) RETURN CASE n.metric WHEN n THEN TRUE ELSE FALSE END AS hit',
        'MATCH (n:%1$s) RETURN NULLIF(n.metric, n) IS NULL AS hit',
        'MATCH (n:%1$s) RETURN COALESCE(n, n.metric) IS NULL AS hit',
        'MATCH (n:%1$s) RETURN ((COALESCE(n.metric, NULL)).other) IS NULL AS hit',
        'MATCH (n:%1$s) RETURN (((n.metric).other).third) IS NULL AS hit',
        'MATCH (n:%1$s) RETURN n = (COALESCE(n, NULL)).metric AS hit',
        'MATCH (n:%1$s) RETURN MIN(n.metric) = n AS hit',
        'MATCH (n:%1$s) RETURN CASE WHEN TRUE THEN TRUE ELSE MAX(NULL).metric IS NULL END AS hit',
        'MATCH (n:%1$s) WHERE (CASE WHEN n.active THEN (NULL) END).metric IS NULL RETURN TRUE AS hit',
        'MATCH (n:%1$s) RETURN n = MIN(UNKNOWN) AS hit',
        'MATCH (n:%1$s) RETURN CASE n WHEN MAX(NULLIF(FALSE, FALSE)) THEN TRUE END AS hit',
        'MATCH (n:%1$s) RETURN n = SUM(1) AS hit',
        'MATCH (n:%1$s) ORDER BY AVG(1) < n RETURN TRUE AS hit',
        'MATCH (n:%1$s) RETURN CASE AVG(1) WHEN n THEN TRUE ELSE FALSE END AS hit',
        'MATCH (n:%1$s) RETURN ((MAX(COALESCE(n.metric, NULL))).other) IS NULL AS hit',
        'MATCH (n:%1$s) RETURN (MIN(n.metric).other) IS NULL AS hit GROUP BY ()',
        'MATCH (n:%1$s) RETURN MIN(n.metric) = n AS hit GROUP BY n',
        'MATCH (n:%1$s) RETURN CASE MIN(n.metric) WHEN n THEN TRUE ELSE FALSE END AS hit GROUP BY n',
        'MATCH (n:%1$s) RETURN NULLIF(MIN(n.metric), n) IS NULL AS hit GROUP BY n',
        'MATCH (n:%1$s) RETURN COALESCE(MIN(n.metric), n) AS hit GROUP BY n',
        'MATCH (n:%1$s) RETURN COALESCE(n.metric, n) AS hit GROUP BY n',
        'MATCH (n:%1$s)-[e]->() RETURN CASE WHEN TRUE THEN n ELSE e END AS hit GROUP BY n, e',
        'MATCH (n:%1$s) RETURN CASE 1 WHEN 1 THEN n ELSE n.metric END AS hit GROUP BY n',
        'MATCH (n:%1$s) RETURN MIN(COALESCE(n.metric, n)) AS hit GROUP BY n',
        'MATCH (n:%1$s) RETURN CAST(COALESCE(n.metric, n) AS INTEGER) = 0 AS hit',
        'MATCH (n:%1$s) RETURN MIN(CASE WHEN TRUE THEN ''a'' ELSE ''b'' END) + 1 = 0 AS hit',
        'MATCH (n:%1$s) RETURN MIN(CASE WHEN TRUE THEN ''a'' ELSE ''b'' END) + 1 = 0 AS hit GROUP BY ()',
        'MATCH (n:%1$s) RETURN CASE WHEN FALSE THEN EXISTS {
            RETURN n = n.metric AS bad
         } ELSE TRUE END AS hit'
    ] LOOP
        FOREACH label_alternatives IN ARRAY ARRAY['Reading', 'Missing'] LOOP
            BEGIN
                PERFORM FROM gql.request(format(statement, label_alternatives)) AS q(hit boolean);
                RAISE EXCEPTION 'a request accepted incompatible reference and scalar types: %', statement;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT detail = 'Status: error: syntax error or access rule violation', detail || ': ' || statement;
            END;
        END LOOP;
    END LOOP;
    ASSERT (SELECT same_value AND missing_value AND same_node FROM gql.request(
        'MATCH (n:Reading)
         RETURN CASE n.metric WHEN 42 THEN TRUE ELSE FALSE END AS same_value,
                NULLIF(n.metric, 42) IS NULL AS missing_value,
                COALESCE(n, NULL) = MIN(n) AS same_node')
        AS q(same_value boolean, missing_value boolean, same_node boolean)),
        'valid scalar comparands and contextually typed null references still work';
    ASSERT (SELECT a.exact = 42 AND b.exact = 42 FROM gql.request(
        $gql$MATCH (n:Reading)
         RETURN COALESCE(MIN(n.metric), 'a\u0000b') AS a_val,
                COALESCE(MIN(n.metric), 1.5E0) AS b_val
         GROUP BY ()$gql$)
        AS q(a_val gql.property_scalar, b_val gql.property_scalar),
        LATERAL gql.unpack_numeric_scalar(a_val) a,
        LATERAL gql.unpack_numeric_scalar(b_val) b),
        'grouped JSONB and typed extrema frame mixed conditional results';
    ASSERT (SELECT hit FROM gql.request(
        'OPTIONAL MATCH (n:Missing) RETURN COALESCE(NULL, n).metric IS NULL AS hit')
        AS q(hit boolean)), 'a reference-typed NULL still has a valid property source type';
    statement := $gql$
        MATCH (n:Reading)
        RETURN (n = MIN(NULL)) IS UNKNOWN AS eq_hit,
               (MAX(DISTINCT NULLIF((NULL), 5)) < n) IS UNKNOWN AS lt_hit,
               CASE n WHEN MIN(NULL) THEN FALSE ELSE TRUE END AS when_hit,
               CASE MAX(NULL) WHEN n THEN FALSE WHEN IS NULL THEN TRUE END AS selector_hit
    $gql$;
    ASSERT (SELECT eq_hit AND lt_hit AND when_hit AND selector_hit FROM gql.request(statement)
            AS q(eq_hit boolean, lt_hit boolean, when_hit boolean, selector_hit boolean))
        AND ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement))
            = ARRAY['GA04@' || strpos(statement,'MATCH')],
        'untyped extrema take their reference comparison context and still eliminate NULLs';
    ASSERT (SELECT s.exact = 14 AND scale(s.exact) = 1000 FROM gql.request(
        'MATCH (n:Reading) RETURN n.metric / 3 AS quotient')
        AS q(quotient gql.property_scalar), LATERAL gql.unpack_numeric_scalar(quotient) s),
        'a framed exact quotient retains the declared scale';
    FOREACH statement IN ARRAY ARRAY[
        'MATCH (n:Reading) RETURN SUM(n.metric) AS v',
        'MATCH (n:Reading) RETURN AVG(n.metric + 1) AS v',
        'MATCH (n:Missing) RETURN CASE WHEN FALSE THEN AVG(COALESCE(n.metric, 7)) ELSE 9 END AS v',
        'RETURN EXISTS { MATCH (n:Missing) RETURN SUM(COALESCE(n, NULL).metric) AS v } AS hit'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(statement) AS q(v jsonb);
            RAISE EXCEPTION 'a request accepted an aggregate without a declared numeric type: %', statement;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: syntax error or access rule violation', detail || ': ' || statement;
        END;
    END LOOP;
    SET LOCAL pg_gql.legacy_vertical_subexpressions = off;
    ASSERT (SELECT total = 42 AND mean = 43 AND seen = 1 AND s.exact = 42 FROM gql.request(
        'MATCH (n:Reading)
         RETURN SUM(42) AS total, AVG(n.metric + 1e0) AS mean,
                COUNT(n.metric) AS seen, MIN(n.metric) AS least')
        AS q(total numeric, mean double precision, seen bigint, least gql.property_scalar),
        LATERAL gql.unpack_numeric_scalar(least) s),
        'a known numeric input and open COUNT and MIN operands still work';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n:Reading) RETURN SUM(n.metric) AS v') AS q(v jsonb);
        RAISE EXCEPTION 'direct SQL accepted an unsupported open SUM operand';
    EXCEPTION WHEN feature_not_supported THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = '', detail;
    END;
    ASSERT (SELECT hit FROM gql.request(format($gql$
            MATCH (n:Reading) WHERE ('%s' || 'x' || n.no_such_property) IS NULL
            RETURN CHAR_LENGTH('e' || '\u0301' || n.val) = 4 AS hit
        $gql$, repeat('x', 131072))) AS q(hit boolean)),
        'a missing framed property guards a fixed predicate, while a nonnull chain still normalizes';
    FOREACH statement IN ARRAY ARRAY[
        'MATCH (n:Reading) WHERE n.metric RETURN TRUE AS hit',
        'MATCH (n:Reading) RETURN (n.active + 1) IS NULL AS hit',
        'MATCH (n:Reading) RETURN (-n.active) IS NULL AS hit',
        'MATCH (n:Reading) RETURN LEFT(n.val, n.active) IS NULL AS hit',
        'MATCH (n:Reading) RETURN TRIM(n.metric) IS NULL AS hit',
        'MATCH (n:Reading) RETURN CHAR_LENGTH(n.metric) IS NULL AS hit',
        'MATCH (n:Reading) RETURN CASE n.metric WHEN IS NORMALIZED THEN TRUE ELSE FALSE END AS hit'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(statement) AS q(hit boolean);
            RAISE EXCEPTION 'a request accepted an invalid typed operand: %', statement;
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid value type', detail || ': ' || statement;
        END;
        ROLLBACK;
    END LOOP;
    ASSERT (SELECT hit FROM gql.request($gql$
        MATCH (n:Reading) RETURN CASE WHEN n.active THEN CHAR_LENGTH(n.val) = 3
                                     ELSE CHAR_LENGTH(n.metric) = 0 END AS hit
        $gql$) AS q(hit boolean)),
        'curing only checks the typed operand of the selected branch';
    statement := 'MATCH (n:Reading) RETURN (-COALESCE(n.missing, CAST(-2147483648 AS INTEGER))) IS NULL AS hit';
    BEGIN
        PERFORM FROM gql.request(statement) AS q(hit boolean);
        RAISE EXCEPTION 'a request widened a framed INTEGER under unary minus';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - numeric value out of range', detail;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.query(g, statement) AS q(hit boolean);
        RAISE EXCEPTION 'a direct query widened a framed INTEGER under unary minus';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = '', detail;
    END;
    DECLARE
        exact_args gql.parameter[] := ARRAY[
            ROW('whole_number', gql.pack_exact_scalar(7.000::numeric))::gql.parameter,
            ROW('int_floor', gql.pack_exact_scalar(-2147483648.00::numeric))::gql.parameter,
            ROW('big_floor', gql.pack_exact_scalar(-9223372036854775808.00::numeric))::gql.parameter,
            ROW('wide_number', gql.pack_exact_scalar(2147483648.00::numeric))::gql.parameter,
            ROW('fraction', gql.pack_exact_scalar(7.250::numeric))::gql.parameter];
        dynamic_factor constant text := 'COALESCE(n.missing, $int_floor)';
        compiled_factor constant text := 'COALESCE(' ||
            repeat('CASE WHEN EXISTS { (:Absent) } THEN n.metric END, ', 520) || '$int_floor)';
    BEGIN
        ASSERT (SELECT s.whole = 7 AND w.exact::text = '2147483648' AND f.exact::text = '7.250'
                FROM gql.request('MATCH (n:Reading)
                    RETURN +COALESCE(n.missing, $whole_number) AS v,
                           +COALESCE(n.missing, $wide_number) AS w,
                           +COALESCE(n.missing, $fraction) AS f', exact_args)
                    AS q(v gql.property_scalar, w gql.property_scalar, f gql.property_scalar),
                LATERAL gql.unpack_property_scalar(v) s,
                LATERAL gql.unpack_numeric_scalar(q.w) w,
                LATERAL gql.unpack_numeric_scalar(q.f) f),
            'a dynamic positive factor chooses the smallest compatible exact type without rounding';
        ASSERT (SELECT v::text = '2147483648.00'
                FROM gql.request('RETURN -$int_floor AS v', exact_args) AS q(v numeric)),
            'a statically exact factor keeps its declared scale and range';
        ASSERT (SELECT s.exact::text = '2147483648.00' FROM gql.query(g,
            'MATCH (n:Reading) RETURN -COALESCE(n.missing, -2147483648.00) AS v')
            AS q(v gql.property_scalar), LATERAL gql.unpack_numeric_scalar(v) s),
            'direct SQL does not apply request candidate selection';
        -- The outer heading is independent of EXISTS in the compiled factor.
        FOR statement IN VALUES
            ('MATCH (n:Reading) RETURN -' || dynamic_factor || ' AS v'),
            ('MATCH (n:Reading) RETURN -COALESCE(n.missing, $big_floor) AS v'),
            ('MATCH (n:Reading) RETURN 1 + -' || compiled_factor || ' AS v')
        LOOP
            ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement))
                = ARRAY['GA04@1'],statement;
            BEGIN
                PERFORM FROM gql.request(statement, exact_args) AS q(v gql.property_scalar);
                RAISE EXCEPTION 'a request widened a cured dynamic exact factor';
            EXCEPTION WHEN numeric_value_out_of_range THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT detail = 'Status: error: data exception - numeric value out of range', detail;
            END;
            ROLLBACK;
        END LOOP;
        ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) RETURN n.active OR (-' ||
                compiled_factor || ' IS NULL) AS hit', exact_args) AS q(hit boolean)),
            'an unreached factor does not select or apply a candidate';
    END;
    DECLARE
        exact_args gql.parameter[] := ARRAY[
            ROW('whole_number', gql.pack_exact_scalar(7.000::numeric))::gql.parameter,
            ROW('large_number', gql.pack_exact_scalar(2147483648.00::numeric))::gql.parameter,
            ROW('outside_bigint', gql.pack_exact_scalar(9223372036854775808.00::numeric))::gql.parameter,
            ROW('fraction', gql.pack_exact_scalar(1.250::numeric))::gql.parameter,
            ROW('unity', gql.pack_exact_scalar(1.0::numeric))::gql.parameter,
            ROW('max_scale', gql.pack_exact_scalar(('7.' || repeat('0', 16383))::numeric))::gql.parameter,
            ROW('tenth', gql.pack_exact_scalar(0.1::numeric))::gql.parameter];
        compiled_factor constant text := 'COALESCE(' ||
            repeat('CASE WHEN EXISTS { (:Absent) } THEN n.metric END, ', 520) || '$max_scale)';
        expected text;
    BEGIN
        FOR statement, expected IN VALUES
            ('COALESCE(n.missing, $whole_number) + 1', '8'),
            ('COALESCE(n.missing, $large_number) - 1', '2147483647'),
            ('COALESCE(n.missing, $outside_bigint) + 1', '9223372036854775809.00'),
            ('COALESCE(n.missing, $fraction) + 1', '2.250'),
            ('COALESCE(n.missing, $max_scale) * $tenth', '0.7'),
            ('$tenth * ' || compiled_factor, '0.7'),
            -- Only the initial dynamic operand selects INTEGER.
            -- §20.21 SR 1 preserves each static parameter's scale.
            (compiled_factor || ' * $unity', '7.0'),
            (compiled_factor || ' * $unity * $tenth', '0.70')
        LOOP
            statement := 'MATCH (n:Reading) RETURN ' || statement || ' AS v';
            ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement))
                = ARRAY['GA04@1'],statement;
            ASSERT ARRAY(SELECT s.exact::text
                FROM gql.request(statement, exact_args) AS q(v gql.property_scalar),
                LATERAL gql.unpack_numeric_scalar(v) s) = ARRAY[expected], statement;
        END LOOP;
        ASSERT (SELECT v::text = '0.7000'
                FROM gql.request('RETURN $whole_number * $tenth AS v', exact_args) AS q(v numeric)),
            'statically exact operands retain their scale';
        ASSERT (SELECT s.exact::text = '0.7000' FROM gql.query(g,
            'MATCH (n:Reading) RETURN COALESCE(n.missing, 7.000) * 0.1 AS v')
            AS q(v gql.property_scalar), LATERAL gql.unpack_numeric_scalar(v) s),
            'direct SQL does not cure dynamic exact dyadic operands';
        ASSERT (SELECT v = 0.7 AND scale(v) = 16383
                FROM gql.request('RETURN $max_scale * $tenth AS v', exact_args) AS q(v numeric)),
            'a statically exact request operand keeps all its scale that fits the carrier';
        ASSERT ARRAY(SELECT v FROM gql.request('MATCH (n:Reading) RETURN (' ||
            compiled_factor || ' / n.zero * n.missing) IS NULL AS v', exact_args) AS q(v boolean)) = ARRAY[true],
            'the compiled term checks for NULL before curing or dividing';
    END;
    FOREACH statement IN ARRAY ARRAY[
        'MATCH (n:Reading) RETURN n.metric = n.active AS hit',
        'MATCH (n:Reading) WHERE n.metric = TRUE RETURN TRUE AS hit',
        'MATCH (n:Reading) RETURN EXISTS { (n:Reading {metric: TRUE}) } AS hit'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(statement) AS q(hit boolean);
            RAISE EXCEPTION 'a typed request compared incomparable values: %', statement;
        EXCEPTION WHEN SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - values not comparable', detail || ': ' || statement;
        END;
        ROLLBACK;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n:Reading) RETURN n.metric = n.active AS hit') AS q(hit boolean);
        RAISE EXCEPTION 'a direct query compared incomparable properties';
    EXCEPTION WHEN SQLSTATE '22G04' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Scalar comparisons require two numbers, two strings, or two Booleans.', detail;
    END;
    FOREACH statement IN ARRAY ARRAY[
        'MATCH (n:Reading) RETURN (n.metric / n.zero) IS NULL AS hit',
        'MATCH (n:Reading) RETURN (n.weight / n.zero) IS NULL AS hit',
        'MATCH (n:Reading) RETURN (n.weight / (n.weight - n.weight)) IS NULL AS hit',
        'MATCH (n:Reading) RETURN (n.metric / -(n.weight - n.weight)) IS NULL AS hit'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(statement) AS q(hit boolean);
            RAISE EXCEPTION 'a typed request divided by zero: %', statement;
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail || ': ' || statement;
        END;
        ROLLBACK;
        BEGIN
            PERFORM FROM gql.query(g, statement) AS q(hit boolean);
            RAISE EXCEPTION 'a direct typed query divided by zero: %', statement;
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = '', detail || ': ' || statement;
        END;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'MATCH (n:Reading)-[e:LINK]->() RETURN (n.metric / e.cost) IS NULL AS hit') AS q(hit boolean)),
        'an RLS-hidden endpoint still prevents evaluation of division in the projection';
    ASSERT (SELECT product_null AND sum_null FROM gql.request(
        'MATCH (n:Reading)
         RETURN (n.metric / n.zero * n.missing) IS NULL AS product_null,
                (n.weight / n.zero + n.missing) IS NULL AS sum_null')
        AS q(product_null boolean, sum_null boolean)),
        'a missing framed numeric primary nulls its arithmetic expression before division';
    FOREACH statement IN ARRAY ARRAY[
        'MATCH (n:Reading) RETURN (n.weight * 3e-323) IS NULL AS hit',
        format('MATCH (n:Reading) RETURN (n.weight * 0.%s3) IS NULL AS hit', repeat('0', 322))
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(statement) AS q(hit boolean);
            RAISE EXCEPTION 'a typed request rounded an out-of-range exponent into range: %', statement;
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - numeric value out of range',
                detail || ': ' || statement;
        END;
        ROLLBACK;
        ASSERT (SELECT NOT hit FROM gql.query(g, statement) AS q(hit boolean)),
            'direct typed queries still round to the least subnormal';
    END LOOP;
    FOREACH statement IN ARRAY ARRAY[
        'MATCH (n:Reading) RETURN (n.weight * 1e308 * 15e0 + 1e308) IS NULL AS hit',
        format('MATCH (n:Reading) RETURN (n.weight - 2%s) IS NULL AS hit', repeat('0', 308))
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(statement) AS q(hit boolean);
            RAISE EXCEPTION 'a request accepted an out-of-range framed FLOAT: %', statement;
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - numeric value out of range',
                detail || ': ' || statement;
        END;
        ROLLBACK;
        BEGIN
            PERFORM FROM gql.query(g, statement) AS q(hit boolean);
            RAISE EXCEPTION 'a direct query accepted an out-of-range framed FLOAT: %', statement;
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = '', detail || ': ' || statement;
        END;
    END LOOP;
    statement := format('MATCH (n:Reading) RETURN (n.metric * 0.%s1 * 0.1) IS NULL AS hit',
                        repeat('0', 16382));
    -- The request can test the scale-16384 product privately. Its
    -- significant last digit survives multiplication by ten. The
    -- direct SQL API below still requires a public property frame.
    ASSERT (SELECT NOT hit FROM gql.request(statement) AS q(hit boolean));
    ASSERT (SELECT hit FROM gql.request(format(
        'MATCH (n:Reading) RETURN (n.metric * 0.%s1 * 0.1) * 10 = n.metric * 0.%s1 AS hit',
        repeat('0', 16382), repeat('0', 16382))) AS q(hit boolean));
    BEGIN
        PERFORM FROM gql.query(g, statement) AS q(hit boolean);
        RAISE EXCEPTION 'a direct query accepted a framed exact result with excess scale';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = '', detail;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n:Reading) RETURN CHAR_LENGTH(n.metric)') AS q(n int);
        RAISE EXCEPTION 'a direct query accepted a non-string length operand';
    EXCEPTION WHEN SQLSTATE '22G03' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = '', detail;
    END;
    ASSERT (SELECT s.exact = 1 FROM gql.query(g,
        'MATCH (n:Reading) RETURN CASE WHEN TRUE THEN 1 WHEN FALSE THEN FALSE ELSE n.metric END AS chosen')
        AS q(chosen gql.property_scalar), LATERAL gql.unpack_numeric_scalar(chosen) s),
        'the direct SQL API retains its heterogeneous framed results';
    ASSERT (SELECT hits = 1 FROM gql.request(
        'MATCH (n) RETURN COUNT(DISTINCT n.weight) AS hits GROUP BY ()') AS q(hits bigint)),
        'request DISTINCT only compares values on RLS-visible rows';
    RESET SESSION AUTHORIZATION;
    ALTER POLICY visible_readings ON typed_open.nodes USING (true);
    SET SESSION AUTHORIZATION gql_typed_reader;
    COMMIT;
    SELECT string_agg(format('(w%s%s)', i, CASE WHEN i IN (5, 34) THEN '' ELSE ':Reading' END),
                      ', ' ORDER BY i)
    INTO statement FROM generate_series(1, 129) AS i;
    ASSERT (SELECT count(*) = 4 AND count(DISTINCT ROW((a).id, (b).id)) = 4
            FROM gql.request('MATCH ' || statement || ' RETURN w5 AS a, w34 AS b')
            AS q(a gql.typed_node_value, b gql.typed_node_value)),
        'groups in separate packed batches preserve all independent binding pairs';
    ASSERT (SELECT count(*) = 1 AND bool_and(hit) FROM gql.request('OPTIONAL MATCH ' ||
            replace(statement, 'w129:Reading', 'w129:Absent') ||
            ' WHERE 1 / 0 > 0 RETURN w5 IS NULL AND w34 IS NULL AS hit') AS q(hit boolean)),
        'an empty late group skips qualification and null-extends the optional row';
    ASSERT (SELECT hit FROM gql.request('RETURN EXISTS { ' || replace(statement, ':Reading', '') ||
            ' } AS hit') AS q(hit boolean)),
        'a structural existence probe stops at its first complete packed candidate';
    statement := 'MATCH (n) ORDER BY COALESCE(n, n) DESC RETURN n';
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1'],
        'a named heading with a compound input key requires only record-table mixing';
    ASSERT ARRAY(SELECT (n).id FROM gql.request(statement) AS q(n gql.typed_node_value))
        = ARRAY[second_node, first_node], 'an input sort can order conditional node references';
    DECLARE
        args constant text := repeat('NULLIF(EXISTS { (:Absent) }, FALSE), ', 520);
        prefix constant text := 'MATCH (n) ORDER BY CASE WHEN COALESCE(';
        key constant text := args || 'EXISTS { RETURN n.active AS witness }) ' ||
            'THEN CASE WHEN n.active THEN 1 ELSE 0 END ELSE 1 / 0 END';
    BEGIN
        statement := prefix || key || ' RETURN n';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
            AND ARRAY(SELECT (n).id FROM gql.request(statement) AS q(n gql.typed_node_value))
                = ARRAY[second_node, first_node],
            'a wide correlated key still orders qualified input rows before RETURN';
        ASSERT (SELECT (n).id = second_node FROM gql.request(prefix ||
                key || ' LIMIT 1 MATCH (n) RETURN n') AS q(n gql.typed_node_value)),
            'a wide correlated key pages before the following MATCH';
        BEGIN
            PERFORM FROM gql.request('MATCH (n:Absent) ORDER BY CASE WHEN COALESCE(' || args ||
                'EXISTS { RETURN later.active AS witness }) THEN 0 ELSE 1 END MATCH (later) RETURN n')
                AS q(n gql.typed_node_value);
            RAISE EXCEPTION 'a wide input sort captured a future binding on empty input';
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END;
    DECLARE
        prefix constant text := 'MATCH (a:Reading)-[:LINK]->(b), (n) ORDER BY ';
        args constant text := repeat('WHEN NULLIF(EXISTS { (:Absent) },FALSE) THEN b ', 520);
        key constant text := 'CASE ' || args ||
            'WHEN n.active AND EXISTS { RETURN a.active AS witness } THEN b ELSE a END';
        coalesce_args constant text := repeat('CASE WHEN EXISTS { (:Absent) } THEN n END, ', 520);
    BEGIN
        statement := prefix || key || ' RETURN n';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
            AND ARRAY(SELECT (n).id FROM gql.request(statement) AS q(n gql.typed_node_value))
                = ARRAY[second_node, first_node],
            'wide element keys sort by identity rather than CASE arm order';
        ASSERT (SELECT (n).id = second_node FROM gql.request(prefix ||
                repeat('0,', 256) || key || ' LIMIT 1 MATCH (n) RETURN n') AS q(n gql.typed_node_value)),
            'a batched inter-MATCH sort uses the selected identity before paging';
        statement := prefix || replace(key, 'RETURN a.active AS witness',
            'ORDER BY n MATCH (q:Reading) ORDER BY q MATCH (q) ORDER BY q RETURN q') || ' RETURN n';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
            AND ARRAY(SELECT (n).id FROM gql.request(statement) AS q(n gql.typed_node_value))
                = ARRAY[second_node, first_node],
            'a probe in a wide element key can sort its own inherited and local inputs';
        statement := 'MATCH (n) OPTIONAL MATCH (u:Absent) ORDER BY COALESCE(' || coalesce_args ||
            'CASE WHEN NOT n.active THEN n END, u) RETURN n';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(statement))
            AND ARRAY(SELECT (n).id FROM gql.request(statement) AS q(n gql.typed_node_value))
                = ARRAY[second_node, first_node],
            'a wide element key preserves NULL from an optional match';
        BEGIN
            PERFORM FROM gql.request('MATCH (n:Absent) ORDER BY COALESCE(' || coalesce_args ||
                'CASE WHEN EXISTS { RETURN later.active AS witness } THEN n END, n) ' ||
                'MATCH (later) RETURN n') AS q(n gql.typed_node_value);
            RAISE EXCEPTION 'a wide element key captured a future binding on empty input';
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.request(prefix || key ||
                ', COALESCE(' || coalesce_args || 'CASE WHEN EXISTS { RETURN 1 / 0 AS bad } THEN n END)' ||
                ' LIMIT 0 MATCH (n) RETURN n') AS q(n gql.typed_node_value);
            RAISE EXCEPTION 'a wide element key skipped a reached error before a zero limit';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        statement := replace(key, 'RETURN a.active AS witness', 'MATCH (q:Reading) ORDER BY 1 / 0 RETURN q');
        ASSERT (SELECT (n).id = second_node FROM gql.request(
                replace(prefix, 'ORDER BY', 'WHERE NOT n.active ORDER BY') || statement || ' RETURN n')
                AS q(n gql.typed_node_value)), 'an unreached probe does not evaluate its nested sort';
        BEGIN
            PERFORM FROM gql.request(prefix || statement || ' RETURN n') AS q(n gql.typed_node_value);
            RAISE EXCEPTION 'a reached probe skipped its nested sort error';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
    END;
    DECLARE
        prefix text;
    BEGIN
        SELECT 'MATCH (n) ORDER BY ' || string_agg(i::text, ', ' ORDER BY i)
        INTO prefix FROM generate_series(1, 5100) AS i;
        statement := prefix || ', MAX(n) DESC RETURN n';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement))
            = ARRAY['GA04@1'],statement;
        ASSERT ARRAY(SELECT (n).id FROM gql.request(statement) AS q(n gql.typed_node_value))
            = ARRAY[second_node, first_node], 'the 5101st key orders a fixed MATCH beyond the legacy argument limit';
        ASSERT (SELECT (n).id = second_node FROM gql.request(prefix ||
            ', n DESC LIMIT 1 MATCH (n) RETURN n') AS q(n gql.typed_node_value)),
            'a wide inter-MATCH sort pages before the next MATCH';
        BEGIN
            PERFORM FROM gql.request(prefix || ', 1 / 0 RETURN n') AS q(n gql.typed_node_value);
            RAISE EXCEPTION 'a wide fixed sort skipped evaluation of its last key';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
        END;
        ROLLBACK;
        BEGIN
            PERFORM FROM gql.request(prefix || ', n, n.weight LIMIT 0 MATCH (:Nonexistent) RETURN n')
                AS q(n gql.typed_node_value);
            RAISE EXCEPTION 'a wide fixed sort skipped a late dynamic key domain check';
        EXCEPTION WHEN SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - values not comparable', detail;
        END;
        ROLLBACK;
    END;
    ASSERT (SELECT (n).id = second_node FROM gql.request(
        'MATCH (n) ORDER BY MIN(n) DESC LIMIT 1 RETURN n') AS q(n gql.typed_node_value)),
        'a unit reference extremum orders element identities';
    ASSERT ARRAY(SELECT (n).id FROM gql.request(
        'MATCH (n) ORDER BY MIN(NULL), n DESC RETURN n') AS q(n gql.typed_node_value))
        = ARRAY[second_node, first_node],
        'a constant input sort operand eliminates NULL once per retained row';
    ASSERT (SELECT count(*) = 2 FROM gql.request(
        'MATCH (n) ORDER BY COUNT(DISTINCT NULL) MATCH (n) RETURN n') AS q(n gql.typed_node_value)),
        'an inter-MATCH sort also evaluates its constant operand on each current row';
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'MATCH (n) ORDER BY AVG(NULLIF(1, 1)) LIMIT 0 RETURN n') AS q(n gql.typed_node_value)),
        'a constant exact-average key eliminates NULL on both rows before a zero limit';
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'ORDER BY COUNT(DISTINCT NULL) LIMIT 0 MATCH (n) RETURN n') AS q(n gql.typed_node_value)),
        'an initial sort eliminates NULL on its unit input before a zero limit';
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'LIMIT 0 ORDER BY MIN(NULL) LIMIT 0 MATCH (n) RETURN n') AS q(n gql.typed_node_value)),
        'an initial sort does not eliminate NULL after a preceding empty page';
    ASSERT (SELECT count(*) = 2 AND bool_and(hit) FROM gql.request(
        'MATCH (n) RETURN EXISTS { MATCH (m) RETURN MIN(NULL) AS ignored } AS hit') AS q(hit boolean)),
        'an independent EXISTS eliminates NULL on each inner row for each outer invocation';
    ASSERT (SELECT count(*) = 2 AND bool_and(hit) FROM gql.request(
        'MATCH (n) RETURN EXISTS {
            MATCH (m) MATCH (k) WHERE EXISTS { RETURN MIN(NULL) AS ignored } RETURN k
         } AS hit') AS q(hit boolean)),
        'a later MATCH preserves the warnings from each new candidate on each incoming row';
    ASSERT (SELECT count(*) = 2 AND NOT bool_or(hit) FROM gql.request(
        'MATCH (n) RETURN EXISTS { ORDER BY AVG(NULLIF(1,1)) LIMIT 0 MATCH (m) RETURN m } AS hit')
        AS q(hit boolean)), 'an initial unit sort warns per invocation even when its page is empty';
    statement := 'MATCH (n) ORDER BY MIN(n).Val RETURN n';
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1'],
        'a named heading with an extremum input key requires only record-table mixing';
    ASSERT ARRAY(SELECT (n).id FROM gql.request(statement) AS q(n gql.typed_node_value))
        = ARRAY[second_node, first_node], 'an input sort orders by the selected reference property';
    ASSERT (SELECT hit FROM gql.request($gql$
        MATCH (n:Reading)
        RETURN EXISTS { ORDER BY MAX(n).Val RETURN TRUE AS witness } AS hit
    $gql$) AS q(hit boolean)), 'a nested input sort can read an inherited reference property';
    ASSERT (SELECT (e).id = link FROM gql.request(
        'MATCH ()-[e:LINK]->() ORDER BY MAX(e).cost = 0 RETURN e') AS q(e gql.typed_edge_value)),
        'an input sort expression reads the property of a selected edge reference';
    statement := $gql$
        MATCH ("local\u0020item") ORDER BY "local item" DESC, `local item` ASC RETURN "local item"
    $gql$;
    ASSERT (SELECT count(*) = 5
                AND count(*) FILTER (WHERE feature_id = 'GA04'
                    AND character_position = strpos(statement,'MATCH')) = 1
                AND count(*) FILTER (WHERE feature_id = 'PGGQL_DELIMITED_VARIABLE') = 4
            FROM gql.flag(statement)), 'a quoted named input retains heading and variable diagnostics';
    ASSERT ARRAY(SELECT (n).id FROM gql.request(statement) AS q(n gql.typed_node_value))
        = ARRAY[second_node, first_node], 'request input sort uses the decoded binding name';
    ASSERT ARRAY(SELECT (n).id FROM gql.query(g, statement) AS q(n gql.typed_node_value))
        = ARRAY[first_node, second_node], 'the direct SQL input key remains a string';
    ASSERT (SELECT NOT hit AND literal_hit FROM gql.request($gql$
        RETURN
            EXISTS { MATCH ("local item")
                     ORDER BY "local item" DESC, `local item` ASC LIMIT 1
                     MATCH ("local item":Reading) RETURN "local item" } AS hit,
            EXISTS { MATCH ("local item")
                     ORDER BY 'local item' DESC, `local item` ASC LIMIT 1
                     MATCH ("local item":Reading) RETURN "local item" } AS literal_hit
    $gql$) AS q(hit boolean, literal_hit boolean)),
        'a nested intermediate page sorts by the binding, but a single-quoted key stays constant';
    ASSERT (SELECT (n).id = first_node FROM gql.request($gql$
        ORDER BY "later name" MATCH ("later name":Reading) RETURN "later name"
    $gql$) AS q(n gql.typed_node_value)), 'an input key cannot refer to a later declaration';
    BEGIN
        PERFORM FROM gql.request('MATCH (n) RETURN n AS image, n.weight AS w ORDER BY image, w')
            AS q(image gql.typed_node_value, w gql.property_scalar);
        RAISE EXCEPTION 'a typed reference key hid incomparable framed scalars in the next key';
    EXCEPTION WHEN SQLSTATE '22G04' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - values not comparable', detail;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request($gql$
            MATCH (n:Reading) RETURN EXISTS {
                MATCH (m) WHERE m.metric = n.metric ORDER BY m, m.weight LIMIT 1
                MATCH (:Absent) RETURN TRUE AS witness
            } AS hit
        $gql$) AS q(hit boolean);
        RAISE EXCEPTION 'a correlated sort hid incomparable values before an empty MATCH';
    EXCEPTION WHEN SQLSTATE '22G04' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - values not comparable', detail;
    END;
    ROLLBACK;
    ASSERT ARRAY(SELECT (image).id FROM gql.request(
        'MATCH (n) RETURN n AS image, n.metric AS measure ORDER BY image DESC, measure')
            AS q(image gql.typed_node_value, measure gql.property_scalar))
        = ARRAY[second_node, first_node], 'integer and FLOAT frames share a sort domain';
    ASSERT ARRAY(SELECT (image).id FROM gql.request(
        'MATCH (n) RETURN n AS image, n.metric AS m ORDER BY m DESC,'
        || repeat('m,', 400000) || 'image DESC') AS q(image gql.typed_node_value, m gql.property_scalar))
        = ARRAY[second_node, first_node],
        'repeated projected keys preserve a later tie-breaker without expanding every key into SQL';
    BEGIN
        PERFORM FROM gql.request(
            'MATCH (n) RETURN n AS image, n.weight AS w ORDER BY image,'
            || repeat('image DESC,', 512) || 'w DESC, w ASC LIMIT 0')
            AS q(image gql.typed_node_value, w gql.property_scalar);
        RAISE EXCEPTION 'a redundant projected sort key hid a later domain error';
    EXCEPTION WHEN SQLSTATE '22G04' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - values not comparable', detail;
    END;
    ROLLBACK;
    ASSERT (SELECT count(*) = 1 FROM gql.request(
        'MATCH (n) RETURN DISTINCT n.metric AS measure ORDER BY measure, measure')
            AS q(measure gql.property_scalar)),
        'repeating a DISTINCT sort key does not separate equal INTEGER and FLOAT values';
    ASSERT (SELECT (gql.unpack_property_scalar(measure)).whole = 42 FROM gql.request(
        'MATCH (n) RETURN COALESCE(n, NULL).Val AS measure
         ORDER BY COALESCE(n, NULL).phrase LIMIT 1') AS q(measure gql.property_scalar)),
        'conditional property access sorts by the requested property, not the projected one';
    BEGIN
        PERFORM FROM gql.request(
            'MATCH (n) RETURN COALESCE(n, NULL).Val AS measure
             ORDER BY COALESCE(n, NULL).weight LIMIT 0') AS q(measure gql.property_scalar);
        RAISE EXCEPTION 'a projected property hid incomparable values of a different sort property';
    EXCEPTION WHEN SQLSTATE '22G04' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - values not comparable', detail;
    END;
    ROLLBACK;
    ASSERT (SELECT (n).id = first_node FROM gql.request($gql$
        MATCH (n:Reading) ORDER BY CASE WHEN MAX(n.val) = 'a\u0000b' THEN 0 ELSE 1 / 0 END
        LIMIT 1 RETURN n
    $gql$) AS q(n gql.typed_node_value)),
        'a framed string survives an input extremum and comparison';
    ASSERT (SELECT (n).id = second_node FROM gql.request($gql$
        MATCH (n) ORDER BY CASE WHEN n.active THEN n ELSE NULL END DESC LIMIT 1
        MATCH (n) RETURN n
    $gql$) AS q(n gql.typed_node_value)), 'an intermediate page sorts a null key first in descending order';
    ASSERT (SELECT edge_hit AND inherited FROM gql.request($gql$
        MATCH (n:Reading) RETURN
            EXISTS { MATCH ()-[e]->() ORDER BY NULLIF(e, NULL) RETURN e } AS edge_hit,
            EXISTS { ORDER BY COALESCE(n, n) RETURN TRUE AS hit } AS inherited
    $gql$) AS q(edge_hit boolean, inherited boolean)),
        'nested input sorts accept edge keys and references inherited from the enclosing query';
    statement := $gql$
        MATCH ("outer item":Reading)
        RETURN EXISTS {
            MATCH ("outer item"), ("local\u0020item")
            RETURN DISTINCT * ORDER BY "local item", `local item` DESC
        } AS hit
    $gql$;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(statement)
                 ORDER BY character_position) = ARRAY[
        'GA04@'||strpos(statement,'MATCH'),
        'PGGQL_DELIMITED_VARIABLE@'||strpos(statement,'"outer item"'),
        'GA04@'||strpos(statement,'MATCH ("outer item"),'),
        'PGGQL_DELIMITED_VARIABLE@'||strpos(statement,'"outer item"),'),
        'PGGQL_DELIMITED_VARIABLE@'||strpos(statement,'"local\u0020item"'),
        'PGGQL_DELIMITED_VARIABLE@'||strpos(statement,'"local item"'),
        'PGGQL_DELIMITED_VARIABLE@'||strpos(statement,'`local item`')],
        'quoted and backtick nested star sort references are variables';
    ASSERT (SELECT hit FROM gql.request(statement) AS q(hit boolean)),
        'a decoded local name sorts a correlated DISTINCT star result';
    statement := $gql$
        MATCH ("local\u0020node":Reading WHERE EXISTS { RETURN "local node" ORDER BY "local node" })
              -["local edge":LINK WHERE EXISTS { RETURN "local edge" }]->()
        RETURN TRUE AS hit
    $gql$;
    ASSERT (SELECT count(*) = 6
                AND count(*) FILTER (WHERE feature_id = 'PGGQL_DELIMITED_VARIABLE') = 5
                AND count(*) FILTER (WHERE feature_id = 'GA04'
                                     AND character_position = strpos(statement, 'MATCH')) = 1
            FROM gql.flag(statement)), 'quoted self-references in nested RETURN need neither an alias nor nonlocal predicates';
    BEGIN
        PERFORM FROM gql.request(statement) AS q(hit boolean);
        RAISE EXCEPTION 'implicit RETURN name collided with its fixed binding';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM LIKE 'GQL RETURN name % conflicts with a fixed outer binding', SQLERRM;
    END;
    statement := replace(replace(statement, 'RETURN "local node" ORDER BY "local node"',
                                  'RETURN `local node` AS inside_n ORDER BY inside_n'),
                         'RETURN "local edge"', 'RETURN `local edge` AS inside_e');
    ASSERT (SELECT hit FROM gql.request(statement) AS q(hit boolean)),
        'nested RETURN in inline node and edge predicates projects its element by decoded name';
    statement := $gql$
        MATCH ("local":Reading {active: EXISTS { RETURN "local" }}) RETURN TRUE AS hit
    $gql$;
    ASSERT (SELECT count(*) = 3
                AND count(*) FILTER (WHERE feature_id = 'PGGQL_DELIMITED_VARIABLE') = 2
                AND count(*) FILTER (WHERE feature_id = 'GA04'
                                     AND character_position = strpos(statement, 'MATCH')) = 1
            FROM gql.flag(statement)), 'a nested RETURN in a property map can reference the declared element by quoted name';
    BEGIN
        PERFORM FROM gql.request(statement) AS q(hit boolean);
        RAISE EXCEPTION 'implicit RETURN name collided with its fixed binding';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM LIKE 'GQL RETURN name % conflicts with a fixed outer binding', SQLERRM;
    END;
    statement := replace(statement, 'RETURN "local"', 'RETURN `local` AS inside_n');
    ASSERT (SELECT hit FROM gql.request(statement) AS q(hit boolean)),
        'the quoted element alias is visible in a nested property-map result';
    statement := $gql$
        MATCH (n:Reading WHERE EXISTS { MATCH ("local item") RETURN DISTINCT * ORDER BY "local item" })
        MATCH ("local item") RETURN n
    $gql$;
    ASSERT (SELECT count(*) = 5
                AND count(*) FILTER (WHERE feature_id = 'PGGQL_DELIMITED_VARIABLE') = 3
                AND count(*) FILTER (WHERE feature_id = 'GA04'
                                     AND character_position = strpos(statement, 'MATCH')) = 1
                AND count(*) FILTER (WHERE feature_id = 'GA04'
                                     AND character_position = strpos(statement, 'MATCH ("local item") RETURN n')) = 1
            FROM gql.flag(statement)), 'an outer declaration in a later MATCH does not hide a nested output';
    ASSERT (SELECT count(*) = 2 FROM gql.request(statement) AS q(n gql.typed_node_value)),
        'an inline nested star sorts its local output before a later MATCH';
    FOREACH statement IN ARRAY ARRAY[
        $gql$MATCH ("outer item":Reading)
             RETURN EXISTS { MATCH ("outer item"), (m) RETURN DISTINCT * ORDER BY "outer item" } AS hit$gql$,
        $gql$MATCH (n:Reading WHERE EXISTS {
                 MATCH ("outer item"), (m) RETURN DISTINCT * ORDER BY "outer item"
             }), ("outer item") RETURN TRUE AS hit$gql$
    ] LOOP
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(statement)
                     ORDER BY character_position,feature_id) =
            ARRAY['GA04@1','PGGQL_DELIMITED_VARIABLE@'||strpos(statement,'"outer item"')] ||
            CASE WHEN starts_with(statement,'MATCH ("') THEN
                ARRAY['GA04@'||strpos(statement,'MATCH ("outer item"),'),
                      'PGGQL_DELIMITED_VARIABLE@'||strpos(statement,'"outer item"),'),
                      'GQ14@'||(strpos(statement,'ORDER BY "outer item"')+length('ORDER BY '))]
            ELSE ARRAY['GQ14@'||(strpos(statement,'ORDER BY "outer item"')+length('ORDER BY ')),
                       'PGGQL_DELIMITED_VARIABLE@'||strpos(statement,'"outer item") RETURN TRUE')] END,
            'an inherited name, including a later declaration in the same pattern, is not a star output';
        BEGIN
            PERFORM FROM gql.request(statement) AS q(hit boolean);
            RAISE EXCEPTION 'a nested DISTINCT star accepted an unprojected quoted key';
        EXCEPTION WHEN feature_not_supported THEN
            ASSERT SQLERRM = 'GQL ORDER BY keys must be projected with RETURN DISTINCT', SQLERRM;
        END;
    END LOOP;
    statement := 'MATCH (n:Reading) RETURN EXISTS {
        MATCH (n), (m) RETURN * ORDER BY n.metric
    } AS hit';
    ASSERT (SELECT hit FROM gql.request(statement) AS q(hit boolean)),
        'a hidden scalar key can read an inherited binding excluded by star';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(statement)
                 ORDER BY character_position,feature_id) = ARRAY[
        'GA04@1','GA04@'||strpos(statement,'MATCH (n),'),'GA07@'||strpos(statement,'n.metric'),
        'GQ14@'||strpos(statement,'n.metric'),'GQ16@'||strpos(statement,'n.metric')],
        'an inherited sort reference is discarded even when re-declared';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(replace(statement,'n.metric','(n.metric)'))
                 ORDER BY character_position,feature_id) = ARRAY[
        'GA04@1','GA04@'||strpos(statement,'MATCH (n),'),'GQ14@'||strpos(statement,'n.metric'),
        'GA07@'||(strpos(statement,'n.metric')+1)],
        'a nested expression does not require the simple pre-projection feature';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(replace(statement,'n.metric','m.metric'))
                 ORDER BY character_position,feature_id) = ARRAY[
        'GA04@1','GA04@'||strpos(statement,'MATCH (n),'),'GQ14@'||strpos(statement,'n.metric')],
        'a local binding remains visible as a projected star column';
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Absent)-[e]->()
                                  ORDER BY COALESCE(n, e) RETURN n') AS q(n gql.typed_node_value);
        RAISE EXCEPTION 'a sort key combined node and edge references';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
    END;
    SELECT string_agg('Absent' || i, ' | ' ORDER BY i) INTO label_alternatives
    FROM generate_series(1, 520) AS s(i);
    ASSERT (SELECT count(*) = 1 AND bool_and(hit) FROM gql.request(format(
        'MATCH (n:(%s | Reading | Reading)) RETURN TRUE AS hit', label_alternatives))
        AS q(hit boolean)), 'wide alternatives reach the last label without duplicating matches';
    ASSERT (SELECT hit FROM gql.request(format(
        'RETURN EXISTS { ()-[:(%s | LINK & !Absent)]->() } AS hit', label_alternatives))
        AS q(hit boolean)), 'a wide nested edge filter preserves AND, OR and negation precedence';
    ASSERT NOT EXISTS (SELECT FROM gql.request(format(
        'MATCH (n:(%s | Reading & !Reading)) RETURN TRUE AS hit', label_alternatives))
        AS q(hit boolean)), 'a wide disjunction must still apply the final negated condition';
    statement := format('MATCH (n:(%s(Absent & Reading) | Absent%s | Reading) & !Absent) RETURN TRUE AS hit',
        repeat('(', 1024), repeat(')', 1024));
    ASSERT (SELECT count(*) = 1 AND bool_and(hit) FROM gql.request(statement) AS q(hit boolean))
        AND ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1'],
        'redundant label parentheses preserve outer groups and add no diagnostic to the named heading';
    BEGIN
        PERFORM FROM gql.query(g, statement) AS q(hit boolean);
        RAISE EXCEPTION 'a direct query no longer applies its original label nesting limit';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    statement := format('MATCH (:Reading & (%sReading%s)) RETURN TRUE AS hit',
        repeat('!(Absent|', 4096), repeat(')', 4096));
    ASSERT (SELECT count(*) = 1 AND bool_and(hit) FROM gql.request(statement) AS q(hit boolean))
        AND NOT EXISTS (SELECT FROM gql.flag(statement)),
        'deep label groups with negation are core and preserve the even-depth match';
    ASSERT (SELECT NOT hit FROM gql.request(format(
        'RETURN EXISTS { ()-[:%sLINK%s]->() } AS hit', repeat('!(Absent|', 4097), repeat(')', 4097)))
        AS q(hit boolean)), 'deep negated edge groups preserve the odd-depth non-match';
    statement := format('MATCH ("r":Reading) WHERE %1$s(1 = NULL) IS UNKNOWN%2$s IS TRUE
        RETURN CASE %1$s"r"%2$s.missing WHEN IS NULL THEN TRUE ELSE FALSE END AS hit',
        repeat('(', 1024), repeat(')', 1024));
    ASSERT (SELECT hit FROM gql.request(statement) AS q(hit boolean))
        AND (SELECT count(*) = 3
                    AND count(*) FILTER (WHERE feature_id = 'GA04' AND character_position = 1) = 1
                    AND count(*) FILTER (WHERE feature_id = 'PGGQL_DELIMITED_VARIABLE') = 2 FROM gql.flag(statement)),
        'deep grouping preserves WHERE truth tests and the quoted CASE property source';
    statement := 'MATCH (n) WHERE ' || repeat('n.active AND ', 32000)
        || 'n.Val = 42 RETURN TRUE AS hit';
    ASSERT (SELECT count(*) = 1 AND bool_and(hit) FROM gql.request(statement) AS q(hit boolean))
        AND ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1'],
        'a wide dynamic conjunction reaches its final comparison';
    ASSERT NOT EXISTS (SELECT FROM gql.request(replace(statement, 'Val = 42', 'Val = 43'))
        AS q(hit boolean)), 'the final comparison can reject the candidate';
    BEGIN
        PERFORM FROM gql.query(g, statement) AS q(hit boolean);
        RAISE EXCEPTION 'a direct query no longer applies its original predicate term limit';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT matched AND unknown_value FROM gql.request(format(
        'RETURN EXISTS { (n:Reading WHERE (%1$sn.active) IS TRUE) } AS matched,
                EXISTS { (n:Reading WHERE (%1$sn.missing) IS UNKNOWN) } AS unknown_value',
        repeat('n.missing OR ', 512))) AS q(matched boolean, unknown_value boolean)),
        'batched disjunctions preserve true and unknown in nested inline predicates';
    DECLARE
        prefix constant text := repeat('n.active AND (NOT n.active OR (', 128);
        suffix constant text := repeat(')', 256);
    BEGIN
        statement := 'MATCH (n:Reading) WHERE (' || prefix || 'n.missing' || suffix
            || ') IS UNKNOWN RETURN TRUE AS hit';
        ASSERT (SELECT hit FROM gql.request(statement) AS q(hit boolean))
            AND ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1'],
            'alternating Boolean operators preserve UNKNOWN with only the named-heading diagnostic';
        statement := 'RETURN EXISTS { (n:Reading WHERE ' || prefix || 'n.active OR n.Val'
            || suffix || ') } AS hit';
        ASSERT (SELECT hit FROM gql.request(statement) AS q(hit boolean)),
            'a deep inline predicate still skips an unreachable non-Boolean operand';
        BEGIN
            PERFORM FROM gql.request(replace(statement, 'n.active OR n.Val', 'NOT n.active OR n.Val'))
                AS q(hit boolean);
            RAISE EXCEPTION 'a deep inline predicate ignored a reached non-Boolean operand';
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid value type', detail;
        END;
        ROLLBACK;
    END;
    statement := 'MATCH (n:Reading)-[:LINK]->(m) WHERE '
        || repeat('(n.active AND m.active) OR ', 64000)
        || 'NOT m.active RETURN TRUE AS hit';
    ASSERT (SELECT hit FROM gql.request(statement) AS q(hit boolean))
        AND ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1'],
        'a wide mixed predicate reads both bindings and reaches its final negated disjunct';
    ASSERT NOT EXISTS (SELECT FROM gql.request(replace(statement, 'NOT m.active', 'm.active'))
        AS q(hit boolean)), 'the wide mixed predicate can reject the candidate';
    ASSERT (SELECT hit FROM gql.request(
        'MATCH (n:Reading)-[:LINK]->(m) WHERE ' ||
        repeat('n.phrase < m.phrase AND n.val = n.phrase AND ', 512) ||
        'm.val IS NULL RETURN TRUE AS hit') AS q(hit boolean)),
        'cached property views preserve strings with U+0000, distinct bindings and missing keys';
    ASSERT (SELECT hit FROM gql.request(
        'MATCH (n:Reading)-[:LINK]->(m) WHERE (' ||
        repeat('(n.active = m.active OR n.active = FALSE) AND ', 512) ||
        'm.active = TRUE) IS FALSE AND n.explicit_null IS NULL RETURN TRUE AS hit')
        AS q(hit boolean)), 'compiled comparisons and null tests preserve false across distinct inputs';
    ASSERT (SELECT hit FROM gql.request(
        'MATCH (n:Reading) WHERE ' ||
        repeat('n.val < $later AND ', 9000) ||
        '42E0 <= n.Val AND n.Val = $expected_number AND ' ||
        'n.weight > 0.1 RETURN TRUE AS hit',
        ARRAY[ROW('expected_number', gql.pack_exact_scalar(42.0000))::gql.parameter,
              ROW('later', gql.pack_property_scalar(decode('610063', 'hex') ||
                  convert_to(repeat(chr(30028), 131069), 'UTF8')))::gql.parameter])
        AS q(hit boolean)), 'compiled constants share a maximal string and retain exact comparisons';
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) WHERE ' ||
        repeat('(n.Val / 0 * n.missing) IS NULL AND n.Val * 2 / 3 = 28 AND ', 512) ||
        '1805 < (n.Val + 1) * n.metric AND n.weight - 0.1E0 = 0 AND
         ((n.Val / 0) + n.missing) IS NULL RETURN TRUE AS hit')
        AS q(hit boolean)), 'wide arithmetic retains operand order and the distinct NULL guards';
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Reading) WHERE ' || repeat('n.Val + 1 = 43 AND ', 512) ||
            'NULL = n.Val / 0 RETURN TRUE AS hit') AS q(hit boolean);
        RAISE EXCEPTION 'a null comparison hid an error in the reached arithmetic operand';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading)-[:LINK]->(m) WHERE ' ||
        repeat('CHAR_LENGTH(n.val) = 3 AND ', 512) ||
        '5 = CHARACTER_LENGTH(n.decomposed) AND (CHAR_LENGTH(m.val)) IS NULL RETURN TRUE AS hit')
        AS q(hit boolean)), 'wide length comparisons count Unicode scalars independently by binding and key';
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) WHERE ' ||
        repeat($gql$NORMALIZE(n.decomposed, NFC) = '\u00E9\u0000\u00E9' AND
                    n.decomposed IS NFD NORMALIZED AND n.decomposed IS NOT NFC NORMALIZED AND $gql$, 512) ||
        'CHAR_LENGTH(NORMALIZE(n.decomposed)) = 3 AND
         (n.missing IS NOT NFKC NORMALIZED) IS UNKNOWN RETURN TRUE AS hit') AS q(hit boolean)),
        'wide normalization preserves the requested form, embedded zero, and unknown';
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Reading) WHERE ' ||
            repeat('n.decomposed IS NFD NORMALIZED AND ', 512) ||
            'n.Val IS NFC NORMALIZED RETURN TRUE AS hit') AS q(hit boolean);
        RAISE EXCEPTION 'a reached normalization predicate accepted a non-string property';
    EXCEPTION WHEN SQLSTATE '22G03' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - invalid value type', detail;
    END;
    ROLLBACK;
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) WHERE ' ||
        repeat($gql$TRIM('  ' || LOWER(UPPER(n.val)) || '  ') = 'a\u0000b' AND $gql$, 512) ||
        '(UPPER(n.missing)) IS NULL RETURN TRUE AS hit') AS q(hit boolean)),
        'compiled case mapping and default trim preserve embedded zero and NULL';
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) WHERE ' ||
        repeat($gql$LEFT(n.val,n.take_len) = 'a\u0000' AND RIGHT(n.val,2.9) = '\u0000b' AND $gql$, 512) ||
        '(RIGHT(n.val,n.missing)) IS NULL RETURN TRUE AS hit') AS q(hit boolean)),
        'compiled slicing counts Unicode characters and propagates a NULL length';
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) WHERE ' ||
        repeat('COALESCE(n.missing,n.active,n.Val) IS TRUE AND ', 512) ||
        $gql$(CASE WHEN n.missing THEN n.Val
                   WHEN NULLIF(n.val,'x') = 'a\u0000b' THEN TRUE
                   ELSE n.Val END) IS TRUE AND
             (NULLIF(n.active,TRUE)) IS NULL RETURN TRUE AS hit$gql$) AS q(hit boolean)),
        'compiled conditionals select one arm, distinguish UNKNOWN, and compare framed values';
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) WHERE ' ||
        repeat('CASE n.active WHEN FALSE THEN n.active WHEN TRUE THEN n.active END IS TRUE AND ', 512) ||
        $gql$CASE LOWER(n.val) WHEN 'wrong','a\u0000b' THEN n.active
               ELSE n.Val END IS TRUE RETURN TRUE AS hit$gql$) AS q(hit boolean)),
        'compiled simple CASE retains its selector across tests and treats framed strings exactly';
    statement := 'MATCH (n:Reading) WHERE COALESCE(' || repeat('n.missing,', 2048) ||
        'n.active) RETURN TRUE AS hit';
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT hit FROM gql.request(statement) AS q(hit boolean)),
        'a single COALESCE reaches its last argument without a shared scalar term limit';
    BEGIN
        PERFORM FROM gql.query(g, statement) AS q(hit jsonb);
        RAISE EXCEPTION 'a direct query no longer applies its original scalar term limit';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) WHERE (CASE ' ||
        repeat('WHEN n.missing THEN n.Val ', 512) ||
        'END) IS UNKNOWN RETURN TRUE AS hit') AS q(hit boolean)),
        'a single searched CASE can exhaust all arms and return UNKNOWN';
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) WHERE CASE n.val ' ||
        repeat('WHEN ''x'' THEN n.Val ', 512) ||
        $gql$WHEN 'a\u0000b' THEN n.active WHEN 'z' THEN n.Val END RETURN TRUE AS hit$gql$)
        AS q(hit boolean)), 'a single simple CASE reaches a late match with its original selector';
    statement := 'MATCH (n:Reading) WHERE CASE n.val WHEN ' ||
        repeat('NULL,''wrong'',', 512) ||
        $gql$'a\u0000b', n.Val THEN n.active ELSE n.Val END RETURN TRUE AS hit$gql$;
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT hit FROM gql.request(statement) AS q(hit boolean)),
        'flat simple CASE alternatives skip unknowns and stop before a later error';
    ASSERT (SELECT hit FROM gql.request('OPTIONAL MATCH (n:Reading WHERE CASE n.active WHEN ' ||
        repeat('FALSE,NULL,', 512) || 'FALSE THEN TRUE ELSE FALSE END) RETURN n IS NULL AS hit')
        AS q(hit boolean)), 'wide inline conditions qualify candidates before optional null extension';
    statement := 'MATCH (:Reading {active: COALESCE(' || repeat('NULL,', 512) ||
        'TRUE)}) RETURN TRUE AS hit';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(statement))
        AND (SELECT hit FROM gql.request(statement) AS q(hit boolean)),
        'a wide conditional map value compares with the matched property';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n:Reading) WHERE CASE n.active WHEN ' ||
            repeat('FALSE,', 512) || 'TRUE THEN TRUE ELSE FALSE END RETURN TRUE AS hit') AS q(hit jsonb);
        RAISE EXCEPTION 'a direct query no longer limits alternatives in one WHEN';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    statement := 'RETURN COALESCE(' || repeat('NULL,', 1024) || 'TRUE) AS hit';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(statement))
        AND (SELECT hit FROM gql.request(statement) AS q(hit boolean)),
        'wide RETURN keeps the native Boolean result of a late COALESCE arm';
    BEGIN
        PERFORM FROM gql.query(g, statement) AS q(hit jsonb);
        RAISE EXCEPTION 'a direct query no longer applies its original RETURN term limit';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT hit IS NULL FROM gql.request('MATCH (n:Reading) RETURN CASE n.active WHEN ' ||
        repeat('FALSE,', 1024) || 'TRUE THEN UNKNOWN ELSE FALSE END AS hit') AS q(hit boolean)),
        'wide simple CASE projects UNKNOWN, not FALSE';
    ASSERT (SELECT hit FROM gql.request('OPTIONAL MATCH (n:Absent) RETURN COALESCE(' ||
        repeat('NULL,', 1024) || 'n.active IS NULL) AS hit') AS q(hit boolean)),
        'wide projection runs on the null-extended binding';
    ASSERT (SELECT val::text = '1.0000' FROM gql.request('RETURN CASE ' ||
        repeat('WHEN FALSE THEN 2.3000 ', 1024) || 'ELSE 1 END AS val') AS q(val numeric)),
        'wide projection retains the common exact scale of unreached arms';
    DECLARE
        searched_arms text;
        simple_arms text;
        missing_args text;
        expr text;
    BEGIN
        SELECT string_agg(format('WHEN n.metric = %s THEN n.metric ', i), '' ORDER BY i),
               string_agg(format('WHEN %s THEN n.metric ', i), '' ORDER BY i),
               string_agg(format('n.missing%s, ', i), '' ORDER BY i)
        INTO searched_arms, simple_arms, missing_args FROM generate_series(1000, 1519) AS i;
        FOREACH expr IN ARRAY ARRAY[
            'CASE WHEN FALSE THEN -COALESCE(n, NULL).active ' || searched_arms ||
                'WHEN n.active THEN COALESCE(n, NULL).weight ELSE n.metric END',
            'CASE COALESCE(n, NULL).metric ' || simple_arms ||
                'WHEN 42 THEN COALESCE(n, NULL).weight ELSE n.metric END',
            'COALESCE(NULLIF(n, n).weight, ' || missing_args ||
                'COALESCE(n, NULL).weight, -COALESCE(n, NULL).active)'
        ] LOOP
            statement := 'MATCH (n:Reading) RETURN ' || expr || ' AS v ORDER BY v';
            ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
                AND (SELECT exact IS NULL AND approximate = 0.1::float8
                     FROM gql.request(statement) AS q(v gql.property_scalar),
                          LATERAL gql.unpack_numeric_scalar(v)),
                'wide mixed arms retain the selected FLOAT without evaluating a later arm';
        END LOOP;
        statement := 'MATCH (n:Reading) RETURN CASE ' || searched_arms ||
            'WHEN n.active THEN NULLIF(n, n).weight ELSE -COALESCE(n, NULL).active END AS v';
        ASSERT (SELECT v IS NULL FROM gql.request(statement) AS q(v gql.property_scalar)),
            'a selected SQL arm returning NULL does not fall through';
        statement := 'MATCH (n:Reading) RETURN COALESCE(NULLIF(n, n).weight, ' || missing_args ||
            '-COALESCE(n, NULL).active) AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.request(replace(statement, ':Reading', ':Absent'))
                           AS q(v gql.property_scalar)),
            'the runtime type check does not run on empty input';
        BEGIN
            PERFORM FROM gql.request('MATCH (n:Reading) RETURN EXISTS { RETURN COALESCE(' ||
                missing_args || 'NULLIF(n, n).weight, -COALESCE(n, NULL).active) AS v } AS hit')
                AS q(hit boolean);
            RAISE EXCEPTION 'a correlated mixed projection skipped its reached type error';
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid value type', detail;
        END;
        ROLLBACK;
    END;
    DECLARE
        from_edges constant text := 'MATCH (n:Reading)-[e:LINK]->() ';
        args constant text := repeat('NULLIF(e, e).cost, COALESCE(n, NULL).missing, ', 520);
        arms constant text := repeat(
            'WHEN COALESCE(n, NULL).missing IS NOT NULL THEN -COALESCE(n, NULL).active ', 520);
    BEGIN
        statement := from_edges || 'RETURN COALESCE(' || args ||
            '(CASE e WHEN e THEN e END).cost, -COALESCE(n, NULL).active) AS v ORDER BY v';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
            AND (SELECT float8send(approximate) = decode('8000000000000000', 'hex')
                 FROM gql.request(statement) AS q(v gql.property_scalar),
                      LATERAL gql.unpack_numeric_scalar(v)),
            'wide node and edge lookups retain the selected key, kind, and signed zero';
        statement := 'MATCH (n:Reading) RETURN CASE ' || arms ||
            'WHEN COALESCE(n, NULL).active THEN NULLIF(n, n).weight ELSE -COALESCE(n, NULL).active END AS v';
        ASSERT (SELECT v IS NULL FROM gql.request(statement) AS q(v gql.property_scalar)),
            'a selected compiled NULL does not fall through';
        BEGIN
            PERFORM FROM gql.request('MATCH (n:Absent) RETURN CASE ' || arms ||
                'WHEN TRUE THEN COALESCE(n, NULL).weight ELSE COALESCE(absent, NULL).metric END AS v')
                AS q(v gql.property_scalar);
            RAISE EXCEPTION 'a skipped invalid computed property was not annotated';
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.request(from_edges || 'RETURN EXISTS { RETURN COALESCE(' ||
                args || '-COALESCE(n, NULL).active) AS v } AS hit') AS q(hit boolean);
            RAISE EXCEPTION 'a reached computed property inside a correlated EXISTS did not raise its type error';
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid value type', detail;
        END;
        ROLLBACK;
    END;
    DECLARE
        args constant text := repeat('(CASE WHEN EXISTS { (:Absent) } THEN n END).weight, ', 520);
        prefix constant text := 'MATCH (n:Reading) OPTIONAL MATCH (m:Absent) RETURN COALESCE(';
        late constant text := '(CASE WHEN EXISTS { RETURN m.active AS witness } THEN n END).weight';
        distinct_args text;
    BEGIN
        statement := prefix || args || late || ', (CASE WHEN EXISTS { RETURN 1 / 0 AS bad } ' ||
            'THEN n END).metric) AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(statement))
            AND (SELECT approximate = 0.1::float8 FROM gql.request(statement) AS q(v gql.property_scalar),
                     LATERAL gql.unpack_numeric_scalar(v)),
            'a correlated probe over a null-extended binding still returns a row, skipping a later probe';
        BEGIN
            PERFORM FROM gql.request(replace(statement, late, 'NULLIF(n, n).weight')) AS q(v gql.property_scalar);
            RAISE EXCEPTION 'a reached selector probe skipped its projection error';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        BEGIN
            PERFORM FROM gql.request(replace(replace(statement, 'n:Reading', 'n:Absent'),
                                            'RETURN 1 / 0 AS bad', 'RETURN unknown_name.active AS bad'))
                AS q(v gql.property_scalar);
            RAISE EXCEPTION 'a skipped selector probe was not resolved on empty input';
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
        SELECT string_agg(format('(CASE WHEN EXISTS { (:Reading {Val: %s}) } THEN n END).weight, ', i),
                          '' ORDER BY i)
        INTO distinct_args FROM generate_series(1000, 1520) AS i;
        statement := 'MATCH (n:Reading) RETURN EXISTS { RETURN COALESCE(' || distinct_args ||
            '(CASE WHEN EXISTS { RETURN EXISTS { (:Absent) } AS inner_hit } THEN n END).weight, ' ||
            '-COALESCE(n, NULL).active) AS witness } AS hit';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
            AND (SELECT hit FROM gql.request(statement) AS q(hit boolean)),
            'distinct nested probe plans preserve captures and a projected FALSE still contributes a row';
    END;
    DECLARE
        args constant text := repeat('CASE WHEN n.active AND EXISTS { (:Absent) } THEN FALSE END, ', 520);
        prefix constant text := 'MATCH (n:Reading) RETURN COALESCE(';
    BEGIN
        statement := prefix || args ||
            'CASE WHEN EXISTS { RETURN n.active AS witness } THEN TRUE ELSE 1 / 0 = 0 END) AS hit';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
            AND (SELECT hit FROM gql.request(statement) AS q(hit boolean)),
            'compiled single-arm CASE arguments keep their guards and inherited bindings';
        BEGIN
            PERFORM FROM gql.request(prefix || args ||
                'NULLIF(EXISTS { RETURN 1 / 0 AS bad }, FALSE), TRUE) AS hit') AS q(hit boolean);
            RAISE EXCEPTION 'a reached NULLIF probe skipped its projection error';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
    END;
    DECLARE
        args constant text := repeat('NULLIF(EXISTS { (:Absent) }, FALSE), ', 520);
        body constant text := 'EXISTS { RETURN COALESCE(' || args ||
            'CASE WHEN n.active THEN FALSE ELSE NULLIF(EXISTS { RETURN 1 / 0 AS bad }, FALSE) END) AS witness }';
        prefix constant text := 'MATCH (n:Reading) RETURN CASE ' ||
            repeat('WHEN n.active AND FALSE THEN FALSE ', 520);
        varied constant text := 'WHEN EXISTS { MATCH (:Reading {Val: %s}) RETURN COALESCE(' ||
            repeat('NULLIF(EXISTS { (:Absent) }, FALSE), ', 170) || 'FALSE) AS witness } THEN TRUE ';
    BEGIN
        statement := prefix || 'WHEN NOT ' || body || ' THEN FALSE WHEN ' || body || ' THEN TRUE ELSE FALSE END AS hit';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
            AND (SELECT hit FROM gql.request(statement) AS q(hit boolean)),
            'a shared ancestor retains the inherited guard and returns a row even when projecting FALSE';
        BEGIN
            PERFORM FROM gql.request(replace(statement, 'WHEN n.active THEN FALSE', 'WHEN NOT n.active THEN FALSE'))
                AS q(hit boolean);
            RAISE EXCEPTION 'a shared ancestor skipped a reached error in its wide projection';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        statement := prefix || format(varied, 41) || format(varied, 42) || 'ELSE FALSE END AS hit';
        ASSERT pg_temp.check_child_match_flags(statement,2)
            AND (SELECT hit FROM gql.request(statement) AS q(hit boolean))
            AND (SELECT NOT hit FROM gql.request(replace(statement, 'Val: 42', 'Val: 43')) AS q(hit boolean)),
            'a wide nested projection does not prevent the ancestor from using each occurrence''s map value';
    END;
    DECLARE
        prefix constant text := 'MATCH (n:Reading)-[:LINK]->(m), (other_n:Reading) OPTIONAL MATCH (u:Absent) RETURN ';
        args constant text := repeat(
            'WHEN n = other_n AND NULLIF(EXISTS { (:Absent) },FALSE) THEN FALSE ', 520);
        key constant text := 'CASE WHEN EXISTS { (:Absent) } THEN other_n ELSE m END,';
        presence constant text := 'NULLIF((CASE WHEN EXISTS { (:Reading) } THEN u ELSE n END) IS NULL, TRUE),';
    BEGIN
        statement := prefix || 'CASE ' || args ||
            'WHEN u IS NOT NULL AND EXISTS { RETURN 1 / 0 AS bad } THEN FALSE ELSE TRUE END AS hit';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(statement))
            AND (SELECT hit FROM gql.request(statement) AS q(hit boolean)),
            'wide scalar programs compare identities and skip a probe guarded by a missing binding';
        BEGIN
            PERFORM FROM gql.request(replace(statement, 'u IS NOT NULL', 'u IS NULL')) AS q(hit boolean);
            RAISE EXCEPTION 'a reached probe did not propagate its error after an identity test';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        statement := prefix || 'CASE n WHEN ' || repeat(key, 520) ||
            'm THEN FALSE WHEN other_n THEN TRUE ELSE FALSE END AS hit';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(statement))
            AND (SELECT hit FROM gql.request(statement) AS q(hit boolean))
            AND (SELECT NOT hit FROM gql.request(replace(statement, '(:Absent)', '(:Reading)'))
                AS q(hit boolean)),
            'a simple CASE uses the element identity selected by each comparand';
        statement := prefix || 'CASE NULL WHEN ' || repeat(key, 520) ||
            'other_n THEN FALSE ELSE TRUE END AS hit';
        ASSERT (SELECT hit FROM gql.request(statement) AS q(hit boolean)),
            'untyped NULL does not equal a reached element comparand';
        BEGIN
            PERFORM FROM gql.request(replace(statement, 'other_n THEN FALSE ELSE TRUE',
                'CASE WHEN EXISTS { RETURN 1 / 0 AS bad } THEN n END THEN FALSE ELSE TRUE')) AS q(hit boolean);
            RAISE EXCEPTION 'a null CASE selector skipped a reached comparand';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        statement := prefix || 'COALESCE(' || repeat(presence, 520) || 'TRUE) AS hit';
        ASSERT (SELECT hit FROM gql.request(statement) AS q(hit boolean))
            AND (SELECT NOT hit FROM gql.request(replace(statement, '(:Reading)', '(:Absent)'))
                AS q(hit boolean)), 'a computed optional identity is NULL only on the chosen branch';
    END;
    DECLARE
        prefix constant text := 'MATCH (n:Reading)-[:LINK]->(m) ';
        key constant text := 'CASE n WHEN ' ||
                repeat('CASE WHEN EXISTS { (:Absent) } THEN n ELSE m END,', 520) ||
                'm THEN FALSE WHEN n THEN TRUE ELSE FALSE END';
        guards constant text := repeat('WHEN n = m AND EXISTS { (:Reading) } THEN FALSE ', 520);
        bad constant text := 'WHEN n = m AND EXISTS { RETURN 1 / 0 AS bad } THEN FALSE ';
    BEGIN
        statement := prefix || 'WHERE ' || key || ' RETURN TRUE AS hit';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
                AND (SELECT hit FROM gql.request(statement) AS q(hit boolean))
                AND NOT EXISTS (SELECT FROM gql.request(replace(statement, '(:Absent)', '(:Reading)'))
                    AS q(hit boolean)),
                'wide WHERE comparands select actual identities';
        statement := prefix || 'WHERE CASE ' || guards || bad || 'ELSE TRUE END RETURN TRUE AS hit';
        ASSERT (SELECT hit FROM gql.request(statement) AS q(hit boolean)),
                'wide WHERE guards skip an unreachable probe';
        BEGIN
                PERFORM FROM gql.request(replace(statement, bad, replace(bad, 'n = m', 'n = n'))) AS q(hit boolean);
                RAISE EXCEPTION 'a reached wide WHERE probe did not propagate its error';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        BEGIN
                PERFORM FROM gql.request(replace(replace(statement, 'n:Reading', 'n:Absent'),
                    'RETURN 1 / 0 AS bad } THEN FALSE ELSE TRUE END RETURN',
                    'RETURN later.active AS witness } THEN FALSE ELSE TRUE END MATCH (later) RETURN'))
                    AS q(hit boolean);
                RAISE EXCEPTION 'a wide WHERE probe captured a later binding on empty input';
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END;
    DECLARE
        prefix constant text := 'MATCH (n:Reading)-[:LINK]->(m), (other_n:Reading) OPTIONAL MATCH (u:Absent) RETURN ';
        args constant text := repeat('CASE WHEN EXISTS { (:Absent) } THEN n END, ', 520);
        probes constant text := 'NULLIF(EXISTS { (:Absent) },FALSE)';
        last constant text := 'NULLIF(EXISTS { RETURN u.active AS witness }, FALSE)';
        chosen_sql text;
    BEGIN
        FOREACH chosen_sql IN ARRAY ARRAY[
            'CASE ' || repeat('WHEN ' || probes || ' THEN n ', 520) ||
                'WHEN ' || last || ' THEN m ELSE n END',
            'CASE n.active WHEN ' || repeat(probes || ',', 520) || last || ' THEN m ELSE n END',
            'COALESCE(CASE WHEN EXISTS { (:Reading) } THEN u END, ' || args ||
                'NULLIF(n, other_n), CASE WHEN ' || last || ' THEN m END, ' ||
                'CASE WHEN EXISTS { RETURN 1 / 0 AS bad } THEN n END)'
        ] LOOP
            statement := prefix || chosen_sql || ' AS chosen ORDER BY chosen';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(statement))
                AND (SELECT (chosen).id = second_node FROM gql.request(statement) AS q(chosen gql.typed_node_value)),
                'wide CASE and COALESCE choose the element and preserve optional NULL and identity equality';
        END LOOP;
        ASSERT (SELECT (chosen).id = second_node
                FROM gql.request(replace(statement, 'OPTIONAL MATCH', 'LIMIT 1 OPTIONAL MATCH'))
                    AS q(chosen gql.typed_node_value)),
            'intermediate paging does not change binding scope for a wide projection';
        BEGIN
            PERFORM FROM gql.request(replace(statement, last, 'FALSE')) AS q(chosen gql.typed_node_value);
            RAISE EXCEPTION 'a wide element COALESCE skipped a reached projection error';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
    END;
    DECLARE
        prefix constant text := 'MATCH (n:Reading)-[:LINK]->(m) RETURN ';
        args constant text := repeat('WHEN NULLIF(EXISTS { (:Absent) },FALSE) THEN n ', 520);
        inner_case constant text := 'CASE ' || args ||
            'WHEN EXISTS { RETURN 1/0 AS bad } THEN n ELSE m END';
        choice constant text := 'CASE TRUE WHEN TRUE THEN m ELSE ' || inner_case || ' END AS chosen';
    BEGIN
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(prefix || choice)) = ARRAY['GA04@1']
            AND (SELECT (chosen).id = second_node FROM gql.request(prefix || choice)
                AS q(chosen gql.typed_node_value)),
            'a wide nested element branch is skipped when the outer simple CASE selects another binding';
        BEGIN
            PERFORM FROM gql.request(prefix || replace(choice, 'CASE TRUE', 'CASE FALSE'))
                AS q(chosen gql.typed_node_value);
            RAISE EXCEPTION 'a reached nested element branch did not raise its error';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        BEGIN
            PERFORM FROM gql.request(replace(prefix, 'n:Reading', 'n:Absent') ||
                replace(choice, '1/0 AS bad', 'undefined_binding.active AS bad'))
                AS q(chosen gql.typed_node_value);
            RAISE EXCEPTION 'a skipped nested element branch was not resolved on empty input';
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
        statement := prefix || 'NULLIF(CASE ' || args || 'ELSE m END, n) AS chosen';
        ASSERT (SELECT (chosen).id = second_node FROM gql.request(statement) AS q(chosen gql.typed_node_value))
            AND (SELECT chosen IS NULL FROM gql.request(replace(statement, 'ELSE m', 'ELSE n'))
                AS q(chosen gql.typed_node_value)),
            'a wide element NULLIF compares identities but retains a different selected binding';
        statement := prefix || 'COALESCE(CASE ' || args || 'END, NULLIF(m, NULLIF(NULL, 1))) AS chosen';
        ASSERT (SELECT (chosen).id = second_node FROM gql.request(statement) AS q(chosen gql.typed_node_value)),
            'an untyped null comparand can still evaluate a scalar before returning NULL';
    END;
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) RETURN COALESCE(' ||
        repeat('NULL,', 1024) || 'EXISTS { RETURN n.active AS checked }) AS hit') AS q(hit boolean)),
        'redundant NULL arms do not consume the SQL budget of a correlated procedure';
    ASSERT (SELECT (chosen).id IS NOT NULL FROM gql.request('MATCH (n:Reading) RETURN COALESCE(' ||
        repeat('NULL,n,', 1024) || 'n) AS chosen') AS q(chosen gql.typed_node_value)),
        'a repeated binding in COALESCE retains the element result type';
    ASSERT (SELECT (chosen).id IS NOT NULL FROM gql.request('MATCH (n:Reading) RETURN CASE n.active WHEN ' ||
        repeat('FALSE,', 1024) || 'TRUE, n.Val THEN n END AS chosen') AS q(chosen gql.typed_node_value)),
        'redundant simple WHEN alternatives retain the selected element and short-circuit a later comparand';
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Reading) RETURN CASE n.active WHEN ' ||
            repeat('FALSE,', 1024) || 'n.Val THEN n END AS chosen') AS q(chosen gql.typed_node_value);
        RAISE EXCEPTION 'a distinct late comparand of a compacted WHEN was not evaluated';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ROLLBACK;
    DECLARE
        prefix constant text := 'MATCH (n:Reading) RETURN NULLIF(';
        guard constant text := 'CASE WHEN EXISTS { (:Absent {active: TRUE}) } THEN FALSE ' ||
            'WHEN EXISTS { (:Absent {active: FALSE}) } THEN FALSE ELSE COALESCE(';
        args constant text := repeat('NULLIF(EXISTS { MATCH (:Reading) RETURN COUNT(*) AS witness }, TRUE),', 520);
        bad constant text := 'EXISTS { RETURN 1/0 AS bad }) END';
    BEGIN
        statement := prefix || guard || args || 'TRUE) END,FALSE) AS hit';
        ASSERT pg_temp.check_child_match_flags(statement,520,0,'NULLIF(EXISTS { MATCH ')
            AND (SELECT ARRAY(SELECT hit FROM gql.request(statement) AS q(hit boolean))) = ARRAY[true],
            'a mixed NULLIF retains the original first operand when unequal';
        ASSERT (SELECT ARRAY(SELECT hit FROM gql.request(replace(statement, 'END,FALSE)', 'END,TRUE)'))
                AS q(hit boolean))) = ARRAY[NULL::boolean],
            'a mixed NULLIF returns NULL for equal operands';
        statement := prefix || 'NULL,' || guard || args || bad || ') AS hit';
        BEGIN
            PERFORM FROM gql.request(statement) AS q(hit boolean);
            RAISE EXCEPTION 'a null first operand suppressed a reached NULLIF comparand error';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        ASSERT (SELECT ARRAY(SELECT hit FROM gql.request(replace(statement, '(:Absent {active: TRUE})',
                '(:Reading {active: TRUE})')) AS q(hit boolean))) = ARRAY[NULL::boolean],
            'the selected shared result skips the failing fallback in a NULLIF comparand';
        statement := prefix || replace(guard, 'THEN FALSE', 'THEN 0.0000') ||
            repeat('CASE WHEN EXISTS { (:Absent) } THEN 0 END,', 520) || '2.5) END,0) AS v';
        ASSERT (SELECT v::text = '2.5000' FROM gql.request(statement) AS q(v numeric)),
            'a mixed NULLIF retains the first operand''s declared exact scale';
    END;
    DECLARE
        prefix constant text := 'MATCH (n:Reading) RETURN ';
        guard constant text := 'CASE WHEN EXISTS { (:Absent {active: TRUE}) } THEN %s ' ||
            'WHEN EXISTS { (:Absent {active: FALSE}) } THEN %s ELSE COALESCE(';
        numeric_choice constant text := format(guard, '0', '0') ||
            repeat('CASE WHEN EXISTS { (:Absent) } THEN 0 END,', 520) || '2) END';
        string_choice constant text := format(guard, '''miss''', '''miss''') ||
            repeat('CASE WHEN EXISTS { (:Absent) } THEN ''miss'' END,', 520) || $gql$'a\u0000') END$gql$;
    BEGIN
        statement := prefix || '1 + ' || numeric_choice || ' AS v';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
            AND (SELECT v = 3 FROM gql.request(statement) AS q(v numeric)),
            'addition uses the compiled conditional as a numeric primary';
        statement := prefix || '10 / 0 * (' || replace(numeric_choice, '2) END', 'NULL) END') || ') AS v';
        ASSERT (SELECT v IS NULL FROM gql.request(statement) AS q(v numeric)),
            'a null conditional primary still suppresses the product''s division';
        statement := prefix || 'CHAR_LENGTH(' || string_choice || ' || ''b'') AS v';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
            AND (SELECT v = 3 FROM gql.request(statement) AS q(v integer)),
            'nested string operators preserve U+0000 in the compiled conditional primary';
        statement := 'MATCH (n:Reading)-[:LINK]->(m) RETURN CASE WHEN 1 + ' ||
            numeric_choice || ' = 3 THEN n ELSE m END = n AS hit';
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
            AND (SELECT hit FROM gql.request(statement) AS q(hit boolean))
            AND (SELECT NOT hit FROM gql.request(replace(statement, '= 3 THEN', '= 4 THEN')) AS q(hit boolean)),
            'a wide scalar condition can select either identity in a projected comparison';
        statement := 'RETURN EXISTS { MATCH (:Reading) RETURN COUNT(*) + ' ||
            numeric_choice || ' AS witness } AS hit';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(statement))
            AND (SELECT hit FROM gql.request(statement) AS q(hit boolean)),
            'a mixed operator and unit set function can share an EXISTS projection';
        BEGIN
            PERFORM FROM gql.request(replace(statement, 'COUNT(*)', 'COUNT(1/0)')) AS q(hit boolean);
            RAISE EXCEPTION 'a reached set-function operand inside EXISTS was not evaluated';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
    END;
    ASSERT (SELECT hit FROM gql.request('RETURN CASE ' ||
        repeat('WHEN FALSE THEN FALSE ', 1024) ||
        'ELSE EXISTS { (:Reading) } END AS hit') AS q(hit boolean)),
        'identical searched arms do not consume the SQL budget of the ELSE procedure';
    ASSERT (SELECT hit FROM gql.request('RETURN COALESCE(' ||
        repeat('NULLIF(1,1),', 1024) || '1) = 1 AS hit') AS q(hit boolean)),
        'computed arguments still use the compact scalar evaluator';
    statement := 'MATCH (n:Reading) RETURN COUNT(DISTINCT CASE n.Val WHEN ' ||
        repeat('0,1,', 512) || '42 THEN TRUE ELSE NULL END) AS hits ORDER BY hits';
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT hits = 1 FROM gql.request(statement) AS q(hits bigint)),
        'COUNT DISTINCT evaluates a late simple WHEN comparand before projected-name ordering';
    BEGIN
        PERFORM FROM gql.query(g, statement) AS q(hits bigint);
        RAISE EXCEPTION 'a direct query no longer limits wide aggregate operands';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    statement := 'MATCH (n:Reading) RETURN SUM(CASE ' ||
        repeat('WHEN n.Val < 0 THEN 1.0000 WHEN n.Val = 3 THEN 2 ', 512) || 'ELSE 7 END) AS total';
    ASSERT (SELECT total::text = '7.0000' FROM gql.request(statement) AS q(total numeric)),
        'a wide SUM operand retains the common exact scale of unreached arms';
    statement := 'MATCH (n:Reading) RETURN SUM(CASE ' ||
        repeat('WHEN n.Val < 0 THEN 1 WHEN n.Val = 3 THEN 2 ', 512) || 'ELSE 7 END) + 1 AS total';
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'the enclosing arithmetic can use an independently compiled aggregate operand';
    statement := 'MATCH (n:Reading) RETURN SUM(7) + CASE n.Val WHEN ' ||
        repeat('0,1,', 512) || '42 THEN 1 ELSE 9 END AS total ORDER BY total';
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'a wide simple CASE beside a set function retains its selector and result type';
    statement := 'MATCH (n:Reading) RETURN CASE SUM(42) WHEN ' ||
        repeat('0,1,', 512) || 'n.Val, NULLIF(1/(n.Val-42),0) THEN 8 ELSE 0 END AS total ORDER BY total';
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'compiled WHEN alternatives take the first match against the aggregate selector';
    BEGIN
        PERFORM FROM gql.request(replace(statement, 'SUM(42)', 'SUM(3)')) AS q(total numeric);
        RAISE EXCEPTION 'a reached comparand did not evaluate its division by zero';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    statement := 'MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN SUM(2) = 1 THEN 0 WHEN n.Val = 3 THEN 4 ', 512) ||
        'WHEN SUM(2) = 2 THEN 8 WHEN COUNT(1/(n.Val-42)) = 0 THEN 9 ELSE 0 END AS total ORDER BY total';
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'wide searched CASE evaluates set functions only in reached WHEN conditions';
    BEGIN
        PERFORM FROM gql.request(replace(statement, 'WHEN SUM(2) = 2', 'WHEN SUM(2) = 3'))
            AS q(total numeric);
        RAISE EXCEPTION 'a reached set function did not evaluate its operand';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    statement := 'MATCH (n:Reading)-[e:LINK]->() RETURN CASE ' ||
        repeat('WHEN COUNT(DISTINCT n) = 0 THEN 0 WHEN n.Val = 3 THEN 4 ', 512) ||
        'WHEN COUNT(e) = 1 THEN 8 ELSE 0 END AS total ORDER BY total';
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'wide searched CASE counts matched nodes and edges without hydrating them';
    statement := 'MATCH (n:Reading)-[e:LINK]->(m) RETURN CASE ' ||
        repeat('WHEN COUNT(DISTINCT CASE WHEN n.active THEN n ELSE m END) = 0 THEN 0 ' ||
            'WHEN COUNT(COALESCE(e,NULL)) = 0 THEN 4 ', 512) ||
        'WHEN COUNT(DISTINCT CASE n WHEN m THEN NULL WHEN n THEN NULLIF(n,m) END) = 1 ' ||
        'THEN 8 ELSE 0 END AS total';
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'wide searched CASE counts the selected identity and compares element-valued arms';
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Absent)-[e:LINK]->() RETURN CASE ' ||
            repeat('WHEN SUM(2) = 1 THEN 0 WHEN SUM(3) = 2 THEN 4 ', 512) ||
            'WHEN COUNT(CASE WHEN TRUE THEN n ELSE e END) = 1 THEN 8 ELSE 0 END AS total')
            AS q(total numeric);
        RAISE EXCEPTION 'a conditional COUNT operand mixed node and edge types';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    -- Preserve legacy result expression coverage in this block.
    SET LOCAL pg_gql.legacy_vertical_subexpressions = on;
    ASSERT (SELECT total = 8 FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN COUNT(n) = 0 THEN 0 WHEN n.Val = 3 THEN 4 ', 512) ||
        'WHEN COUNT(n) = 1 THEN CASE SUM(2) WHEN ' || repeat('0,1,', 512) ||
        '2 THEN 8 ELSE 0 END ELSE 0 END AS total') AS q(total numeric)),
        'a wide nested simple CASE binds its comparands in the enclosing unit program';
    SET LOCAL pg_gql.legacy_vertical_subexpressions = off;
    statement := 'MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN SUM(2) = 1 THEN 0 WHEN n.Val = 3 THEN 4 ', 512) ||
        'WHEN EXISTS { (n)-[:LINK]->() } AND COUNT(n) = 1 THEN 8 ELSE 0 END AS total ORDER BY total';
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'a wide CASE evaluates correlated EXISTS between compiled set functions';
    statement := 'MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN SUM(2) = 1 THEN 3 WHEN EXISTS { (n)-[:LINK]->(:Absent) } THEN 4 ', 600) ||
        'WHEN COUNT(n) = 1 THEN NULL WHEN EXISTS { RETURN 1/(n.Val-42) AS bad } THEN 9 ELSE 0 END AS total';
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT total IS NULL FROM gql.request(statement) AS q(total numeric)),
        'interleaved set predicates and correlated EXISTS stop at a selected NULL';
    BEGIN
        PERFORM FROM gql.request(replace(statement, 'WHEN COUNT(n) = 1', 'WHEN COUNT(n) = 0'))
            AS q(total numeric);
        RAISE EXCEPTION 'a reached procedure in an interleaved CASE did not evaluate its operand';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    statement := 'MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN EXISTS { (:Reading) } AND AVG(2) = 3 THEN 4 ' ||
            'WHEN COUNT(n) = 0 AND EXISTS { RETURN 1/(n.Val-42) AS bad } THEN 5 ', 600) ||
        'WHEN UNKNOWN OR EXISTS { (n)-[:LINK]->() } THEN NULL ELSE 0 END AS total';
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT total IS NULL FROM gql.request(statement) AS q(total numeric)),
        'a wide CASE shares compound guards and continues past UNKNOWN for OR';
    BEGIN
        PERFORM FROM gql.request(replace(statement, 'WHEN COUNT(n) = 0', 'WHEN UNKNOWN'))
            AS q(total numeric);
        RAISE EXCEPTION 'a compound guard stopped after UNKNOWN on the left of AND';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    statement := 'MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN (NOT EXISTS { (:Reading) } OR EXISTS { (n)-[:LINK]->(:Absent) }) AND AVG(2) = 2 THEN 3 ', 600) ||
        'WHEN (EXISTS { (:Reading) } OR EXISTS { RETURN 1/(n.Val-42) AS bad }) ' ||
        'AND (UNKNOWN AND EXISTS { (n)-[:LINK]->() }) IS UNKNOWN THEN 8 ELSE 0 END AS total ORDER BY total';
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'nested Boolean guards share multiple EXISTS and skip only inessential operands';
    ASSERT (SELECT total = 8 FROM gql.request(replace(statement, 'AND AVG(2) = 2', ''))
        AS q(total numeric)), 'the same plan sharing works without set functions';
    BEGIN
        PERFORM FROM gql.request(replace(statement, '(EXISTS { (:Reading) } OR', '(UNKNOWN OR'))
            AS q(total numeric);
        RAISE EXCEPTION 'a multi-probe guard swallowed a reached error after UNKNOWN';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (%1$s:Reading) WHERE %1$s.Val = 3 ' ||
            'RETURN %1$s.Val AS val ORDER BY val } AND n.Val = 42 THEN 4 ',
            CASE WHEN i % 2 = 0 THEN 'q' || i ELSE '"local ' || i || '"' END), '' ORDER BY i) ||
        'ELSE 8 END AS total'
    INTO statement FROM generate_series(1, 520) i;
    ASSERT pg_temp.check_child_match_flags(statement,520,780)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'local names with matching declarations and uses share a plan with projected sort keys';
    BEGIN
        PERFORM FROM gql.request(replace(replace(statement, 'MATCH (n:Reading)', 'MATCH (n:Absent)'),
            'ELSE 8 END AS total', 'WHEN EXISTS { MATCH (z:Reading) WHERE q520.Val = 3 ' ||
            'RETURN z.Val AS val ORDER BY val } AND n.Val = 42 THEN 4 ELSE 8 END AS total')) AS q(total numeric);
        RAISE EXCEPTION 'a free name escaped validation in a renamed EXISTS operand';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { (q%s:Reading {Val: 3}) } AND n.Val = 42 THEN 4 ', i),
            '' ORDER BY i) ||
        'WHEN EXISTS ((lastNode:Reading {Val: 42})) AND n.Val = 42 THEN 8 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 520) i;
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'the shorthand shares local declarations and uses each occurrence map';
    FOREACH map_body IN ARRAY ARRAY[
        'MATCH (q:Reading {%s: %s, %s: 0})-[:LINK {%s: 0}]->() RETURN q',
        '(:Reading {%s: %s, %s: 0})-[:LINK {%s: 0}]->()'
    ] LOOP
        SELECT 'MATCH (n:Reading) RETURN CASE ' ||
            string_agg(format('WHEN EXISTS { %s } AND n.Val = 42 THEN 4 ',
                format(map_body, 'missing' || i, 3, 'missing' || i, 'missing' || i)), '' ORDER BY i) ||
            format('WHEN EXISTS { %s } AND n.Val = 42 THEN 8 ELSE 0 END AS total',
                format(map_body, $gql$"V\u0061l"$gql$, 42, 'zero', 'cost'))
        INTO statement FROM generate_series(1, 520) i;
        ASSERT pg_temp.check_child_match_flags(statement,CASE WHEN starts_with(map_body,'MATCH ') THEN 521 ELSE 0 END)
            AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
            'a fixed plan uses each reached key and value by node or edge position';
        ASSERT (SELECT total = 0 FROM gql.request(replace(statement, 'cost: 0', 'explicit_null: 0'))
            AS q(total numeric)), 'changing only the last edge map key removes the witness';
    END LOOP;
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH ("%1$s":Reading) WHERE "%1$s".Val = 3 ' ||
            'RETURN "%1$s" } AND n.Val = 42 THEN 4 ', 'local ' || i), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH (lastNode:Reading) WHERE lastNode.Val = 42 RETURN lastNode } ' ||
        'AND n.Val = 42 THEN 8 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 520) i;
    ASSERT pg_temp.check_child_match_flags(statement,521,1560)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'a bare projection name is not observable in an unsorted EXISTS';
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH ("%1$s":Reading) WHERE "%1$s".Val = 3 ' ||
            'RETURN "%1$s", 1 AS "%2$s" ORDER BY "%1$s", "%2$s" } AND n.Val = 42 THEN 4 ',
            'local ' || i, 'rank ' || i), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH ("last node":Reading) WHERE "last node".Val = 42 ' ||
        'RETURN "last node", 1 AS rank ORDER BY "last node", rank } AND n.Val = 42 THEN 8 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 520) i;
    ASSERT pg_temp.check_child_match_flags(statement,521,2604)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'implicit and explicit sort names continue to target their projected values';
    BEGIN
        PERFORM FROM gql.request(replace(replace(statement, 'MATCH (n:Reading)', 'MATCH (n:Absent)'),
            'ORDER BY "last node", rank', 'ORDER BY "last node", missingRank')) AS q(total numeric);
        RAISE EXCEPTION 'a sort key escaped alias validation on empty input';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (q:Reading) WHERE q."%s" = 42 RETURN q } ' ||
            'AND n.Val = 42 THEN 4 ', 'missing property ' || i), '' ORDER BY i) ||
        $gql$WHEN EXISTS { MATCH (q:Reading) WHERE q."V\u0061l" = 42 RETURN q }
             AND n.Val = 42 THEN 8 ELSE 0 END AS total$gql$
    INTO statement FROM generate_series(1, 520) i;
    ASSERT pg_temp.check_child_match_flags(statement,521)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'each shared lookup uses its own decoded property key';
    SELECT 'MATCH (n:Reading) WHERE n.Val = 42 RETURN CASE ' ||
        string_agg(format('WHEN FALSE AND EXISTS { MATCH (q) RETURN q.missing%s AS val ORDER BY val } THEN 4 ',
            i), '' ORDER BY i)
    INTO statement FROM generate_series(1, 520) i;
    ASSERT (SELECT total = 8 FROM gql.request(statement ||
        'WHEN EXISTS { MATCH (q) RETURN q.active AS val ORDER BY val } THEN 8 ELSE 0 END AS total')
        AS q(total numeric)), 'a reached projected property uses its own sort domain';
    BEGIN
        PERFORM FROM gql.request(statement ||
            'WHEN EXISTS { MATCH (q) RETURN q.weight AS val ORDER BY val } THEN 4 ELSE 8 END AS total')
            AS q(total numeric);
        RAISE EXCEPTION 'a shared projected property hid a reached sort-domain error';
    EXCEPTION WHEN SQLSTATE '22G04' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - values not comparable', detail;
    END;
    ROLLBACK;
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (q:Reading) WHERE q.Val = 3 ' ||
            'RETURN 1/COALESCE(q."missing %1$s", q."missing %1$s", 0) AS val } ' ||
            'AND n.Val = 42 THEN 4 ', i), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE q.Val = 42 ' ||
        $gql$RETURN 1/COALESCE(q.explicit_null, q."V\u0061l", 0) AS val } $gql$ ||
        'AND n.Val = 42 THEN 8 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 520) i;
    ASSERT pg_temp.check_child_match_flags(statement,521)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'equal representative keys can vary independently inside a computed projection';
    ASSERT (SELECT total = 8 FROM gql.request(replace(statement, 'ELSE 0 END AS total',
        'WHEN EXISTS { MATCH (q:Reading) WHERE q.Val = 42 ' ||
        'RETURN 1/COALESCE(q.explicit_null, q.zero, 0) AS val } ' ||
        'AND n.Val = 42 THEN 4 ELSE 0 END AS total')) AS q(total numeric)),
        'a later occurrence with a zero denominator is not reached';
    BEGIN
        PERFORM FROM gql.request(replace(statement, $gql$q."V\u0061l"$gql$, 'q.zero'))
            AS q(total numeric);
        RAISE EXCEPTION 'a shared computed projection skipped a reached zero denominator';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (q:Reading) ' ||
            'WHERE q."left %1$s" = COALESCE(q."right %1$s", q."right %1$s") + 0 RETURN q } ' ||
            'AND n.Val = 42 THEN 4 ', i), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH (q:Reading) ' ||
        $gql$WHERE q.Val = COALESCE(q.explicit_null, q."V\u0061l") + 0 RETURN q } $gql$ ||
        'AND n.Val = 42 THEN 8 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 520) i;
    ASSERT pg_temp.check_child_match_flags(statement,521)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'a computed WHERE uses independent keys on both sides of the comparison';
    ASSERT (SELECT total = 0 FROM gql.request(replace(statement, $gql$q."V\u0061l"$gql$, 'q.zero'))
        AS q(total numeric)), 'changing only the last computed filter key can remove the witness';
    SELECT 'MATCH ("parent":Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH ("parent"), (%1$s:Reading), (m:Reading) WHERE %1$s.Val = 3 ' ||
            'RETURN DISTINCT * ORDER BY %1$s } AND "parent".Val = 42 THEN 4 ',
            CASE WHEN i % 2 = 0 THEN 'a' ELSE 'z' END || i), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH ("parent"), ("last node":Reading), (m:Reading) WHERE "last node".Val = 42 ' ||
        'RETURN DISTINCT * ORDER BY "last node" } AND "parent".Val = 42 THEN 8 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 520) i;
    ASSERT pg_temp.check_child_match_flags(statement,521,1046)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'star ordering follows the local binding even when its output position changes';
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (q%1$s:Reading) WHERE EXISTS { MATCH (%2$s:Reading) ' ||
            'WHERE q%1$s.Val = 3 RETURN %2$s } MATCH (r%1$s:Reading) WHERE r%1$s.Val = q%1$s.Val ' ||
            'RETURN * ORDER BY r%1$s } AND n.Val = 42 THEN 4 ',
            i, CASE WHEN i % 2 = 0 THEN 'r' ELSE 's' END || i), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE EXISTS { MATCH (r:Reading) WHERE q.Val = 42 RETURN r } ' ||
        'MATCH (r:Reading) WHERE r.Val = q.Val RETURN * ORDER BY r } ' ||
        'AND n.Val = 42 THEN 8 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 520) i;
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'a later star column is independent of the same name introduced inside an earlier MATCH predicate';
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (q%1$s:Reading) WHERE EXISTS { ' ||
            'MATCH (q%1$s)-[:LINK]->(r%1$s) WHERE q%1$s.Val = 3 RETURN r%1$s.Val AS val } ' ||
            'RETURN q%1$s.Val AS val } AND n.Val = 42 THEN 4 ', i), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE EXISTS { MATCH (q)-[:LINK]->(r) ' ||
        'WHERE q.Val = 42 RETURN r.Val AS val } RETURN q.Val AS val } AND n.Val = 42 THEN 8 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 520) i;
    ASSERT pg_temp.check_child_match_flags(statement,521)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'a nested procedure can share local names and a correlated reference';
    ASSERT (SELECT total = 0 FROM gql.request(replace(statement, 'WHERE q.Val = 42', 'WHERE r.Val = 42'))
        AS q(total numeric)), 'a reference to an inner declaration differs from a correlated reference';
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (q%1$s:Reading) WHERE EXISTS { MATCH (r:Reading) ' ||
            'WHERE n."missing %1$s" + q%1$s."missing %1$s" = 42 RETURN r } RETURN q%1$s } THEN 4 ',
            i), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE EXISTS { MATCH (r:Reading) ' ||
        $gql$WHERE n."V\u0061l" + q.zero = 42 RETURN r } RETURN q } THEN 8 ELSE 0 END AS total$gql$
    INTO statement FROM generate_series(1, 520) i;
    ASSERT pg_temp.check_child_match_flags(statement,521)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'outer and enclosing probe bindings each use the reached property key';
    ASSERT (SELECT total = 0 FROM gql.request(replace(statement, $gql$n."V\u0061l"$gql$, 'n.zero'))
        AS q(total numeric)), 'replacing only the inherited key changes the result';
    BEGIN
        PERFORM FROM gql.request(replace(replace(statement, 'MATCH (n:Reading)', 'MATCH (n:Absent)'),
            'q.zero = 42', 'q520.zero = 42')) AS q(total numeric);
        RAISE EXCEPTION 'a sibling probe name escaped static validation for an inherited property';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (q:Reading) WHERE q.Val %s = 0 RETURN q } THEN 4 ',
            (SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '+ 1' ELSE '- 1' END, ' ' ORDER BY bit)
             FROM generate_series(0, 5) bit)), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE q.Val + 1 - 1 + 1 - 1 + 1 - 1 = 42 RETURN q } THEN 8 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 520) i;
    ASSERT pg_temp.check_child_match_flags(statement,521)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'fixed EXISTS shares matching additive structure with independent operators';
    ASSERT (SELECT total = 0 FROM gql.request(replace(statement, '- 1 = 42', '+ 1 = 42'))
        AS q(total numeric)), 'changing only the last subtraction removes the witness';
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (q:Reading) WHERE q.Val %s = 0 RETURN q } THEN 4 ',
            (SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '* 2' ELSE '/ 2' END, ' ' ORDER BY bit)
             FROM generate_series(0, 5) bit)), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE q.Val * 2 / 2 * 2 / 2 * 2 / 2 = 42 RETURN q } THEN 8 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 520) i;
    ASSERT pg_temp.check_child_match_flags(statement,521)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'fixed EXISTS shares matching multiplicative structure with independent operators';
    ASSERT (SELECT total = 0 FROM gql.request(replace(statement, '/ 2 = 42', '* 2 = 42'))
        AS q(total numeric)), 'changing only the last division removes the witness';
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (q:Reading) WHERE COALESCE(NULL, 42 %s) = 0 RETURN q } THEN 4 ',
            (SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '* 2' ELSE '/ 2' END, ' ' ORDER BY bit)
             FROM generate_series(0, 5) bit)), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE COALESCE(NULL, 42 * 2 / 2 * 2 / 2 * 2 / 2) = 42 RETURN q } THEN 8 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 520) i;
    ASSERT pg_temp.check_child_match_flags(statement,521)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'fixed EXISTS shares matching operators across scale-bearing alternatives';
    ASSERT (SELECT total = 0 FROM gql.request(replace(statement, '/ 2) = 42', '* 2) = 42'))
        AS q(total numeric)), 'the selected result uses its occurrence operator as well as its scale';
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (q:Reading) WHERE q.Val %s = 0 RETURN q } THEN 4 ',
            (SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '+ 0' ELSE '/ 1' END, ' ' ORDER BY bit)
             FROM generate_series(0, 5) bit)), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE q.Val + 2 * 3 + 0 + 0 + 0 + 0 = 48 RETURN q } THEN 8 ' ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE q.Val = 42 RETURN q } THEN 9 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 520) i;
    ASSERT pg_temp.check_child_match_flags(statement,522)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'more than sixteen body shapes are reused in occurrence order without flattening precedence';
    ASSERT (SELECT total = 9 FROM gql.request(replace(statement, '+ 2 * 3', '* 2 + 3'))
        AS q(total numeric)), 'changing only the reached operators advances to the next arm';
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (q:Reading) WHERE q.Val %s = 48 RETURN q } THEN 4 ',
            (SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '+ 0' ELSE '* 1' END, ' ' ORDER BY bit)
             FROM generate_series(0, 9) bit)), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE q.Val + 2 * 4 - 2 = 48 RETURN q } THEN 8 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 513) i;
    ASSERT pg_temp.check_child_match_flags(statement,514)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'an arithmetic filter program preserves precedence without a SQL plan for each shape';
    ASSERT (SELECT total = 0 FROM gql.request(replace(statement, '+ 2 * 4 - 2', '* 2 + 4 - 2'))
        AS q(total numeric)), 'the final occurrence uses its own operator tree and literals';
    ASSERT (SELECT total = 0 FROM gql.request(replace(statement, 'q.Val', 'q.missing'))
        AS q(total numeric)), 'a missing property stays NULL through the filter program';
    statement := replace(statement, '* 1', '/ 1');
    ASSERT pg_temp.check_child_match_flags(statement,514)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'mixed addition and division share a plan across more than 512 distinct trees';
    ASSERT (SELECT total = 0 FROM gql.request(replace(statement, 'q.Val + 2 * 4 - 2',
        'q.missing / 0 * 2')) AS q(total numeric)),
        'a missing primary suppresses division within its multiplicative term';
    BEGIN
        PERFORM FROM gql.request(replace(statement, 'q.Val + 2 * 4 - 2',
            'q.active / 1 + 1 / 0')) AS q(total numeric);
        RAISE EXCEPTION 'a right quotient ran before the left type check';
    EXCEPTION WHEN SQLSTATE '22G03' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - invalid value type', detail;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request(replace(statement, 'q.Val + 2 * 4 - 2',
            'q.missing / 0 + 1 / 0')) AS q(total numeric);
        RAISE EXCEPTION 'a NULL left term suppressed a reached right quotient';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    statement := replace(statement, ' = 48 RETURN q', ' + q.zero = 48 RETURN q');
    ASSERT pg_temp.check_child_match_flags(statement,514)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'a shared arithmetic prefix can precede an additional property term';
    ASSERT (SELECT total = 0 FROM gql.request(replace(statement, 'q.Val + 2 * 4 - 2 + q.zero',
        'q.Val / 0 + q.missing')) AS q(total numeric)),
        'the ordinary right-term NULL guard skips the compiled left prefix';
    BEGIN
        PERFORM FROM gql.request(replace(statement, 'q.Val + 2 * 4 - 2 + q.zero',
            'q.Val / 0 + q.zero')) AS q(total numeric);
        RAISE EXCEPTION 'a non-NULL right term did not evaluate its left prefix';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    statement := replace(replace(statement, 'q.Val ', 'q.Val * q.Val '),
        '= 48 RETURN q', '= 1770 RETURN q');
    ASSERT pg_temp.check_child_match_flags(statement,514)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'the first multiplicative term can use multiple properties of the same binding';
    ASSERT (SELECT total = 0 FROM gql.request(replace(statement, 'q.Val * q.Val + 2 * 4 - 2 + q.zero',
        'q.Val / 0 * q.missing + q.zero')) AS q(total numeric)),
        'a later NULL primary suppresses earlier division even within the shared first term';
    BEGIN
        PERFORM FROM gql.request(replace(statement, 'q.Val * q.Val + 2 * 4 - 2 + q.zero',
            'q.Val / 0 * q.active + q.zero')) AS q(total numeric);
        RAISE EXCEPTION 'a non-NULL later primary suppressed earlier division';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    statement := 'MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN EXISTS { MATCH (q:Reading) WHERE q.Val / 2 * q.Val = 1764 RETURN q } THEN 4 ', 520) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE q.Val / 1 * q.Val = 1764 RETURN q } THEN 8 ELSE 0 END AS total';
    ASSERT (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'an operator gap before the last property can vary even without a trailing operator';
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (:Reading)-[:LINK]->("%1$s") WHERE n.Val * "%1$s".Val %2$s ' ||
            '= 1770 RETURN "%1$s" } THEN 4 ', 'local ' || i,
            (SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '+ 0' ELSE '/ 1' END, ' ' ORDER BY bit)
             FROM generate_series(0, 9) bit)), '' ORDER BY i)
    INTO statement FROM generate_series(1, 513) i;
    statement := statement ||
        'WHEN EXISTS { MATCH (:Reading)-[:LINK]->(q) WHERE n.Val / 2 * q.Val + 6 = 6 RETURN q } THEN 8 ' ||
        'WHEN EXISTS { MATCH (:Reading)-[:LINK]->(q) WHERE n.Val / 0 * q.missing = 6 RETURN q } THEN 9 ELSE 0 END AS total';
    ASSERT pg_temp.check_child_match_flags(statement,515,1539)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'renamed local and inherited references keep their input positions';
    ASSERT (SELECT total = 0 FROM gql.request(replace(statement, 'n.Val / 2 * q.Val', 'n.Val / 2 * q.metric'))
        AS q(total numeric)), 'a missing local primary suppresses division in a shared product';
    BEGIN
        PERFORM FROM gql.request(replace(replace(statement, 'n.Val / 2 * q.Val', 'n.Val / 2 * q.metric'),
            'q.missing = 6', 'q.active = 6')) AS q(total numeric);
        RAISE EXCEPTION 'a non-NULL local primary suppressed division';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (q:Reading) WHERE 2 * q.Val %s = 69 RETURN q } THEN 4 ',
            (SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '+ 0' ELSE '/ 1' END, ' ' ORDER BY bit)
             FROM generate_series(0, 9) bit)), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE 3 / 2 * q.Val + 6 = 69 RETURN q } THEN 8 ' ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE 1 / 0 * q.missing = 69 RETURN q } THEN 9 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 513) i;
    ASSERT pg_temp.check_child_match_flags(statement,515)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'arithmetic starting with exact integers can share a plan across distinct trees';
    statement := replace(statement, '3 / 2 * q.Val', '1 / 2 * q.Val');
    ASSERT (SELECT total = 0 FROM gql.request(statement) AS q(total numeric)),
        'a missing property suppresses a leading literal division by zero in the same term';
    BEGIN
        PERFORM FROM gql.request(replace(statement, 'q.missing = 69', 'q.Val = 69')) AS q(total numeric);
        RAISE EXCEPTION 'a non-NULL property suppressed a leading literal division by zero';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    statement := 'MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN EXISTS { MATCH (q:Reading) WHERE 2 * q.Val = 42 RETURN q } THEN 4 ', 520) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE 2 / 2 * q.Val = 42 RETURN q } THEN 8 ELSE 0 END AS total';
    ASSERT (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'a change before the first property selects its own program even with an empty tail';
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (q:Reading) WHERE 2 + q.Val %s = 85 RETURN q } THEN 4 ',
            (SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '+ 0' ELSE '/ 1' END, ' ' ORDER BY bit)
             FROM generate_series(0, 9) bit)), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE 1 / 1 + q.Val * 2 = 85 RETURN q } THEN 8 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 513) i;
    ASSERT pg_temp.check_child_match_flags(statement,514)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'a later additive term with a property can share across distinct trees';
    ASSERT (SELECT total = 8 FROM gql.request(replace(statement, '1 / 1 + q.Val * 2', 'q.Val * 2 + 1 / 1'))
        AS q(total numeric)), 'the same property can move between additive terms';
    statement := 'MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN EXISTS { MATCH (q:Reading) WHERE 1 + q.Val * q.Val IS NULL RETURN q } THEN 4 ', 520) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE 1 / 0 + q.active * q.missing IS NULL RETURN q } THEN 8 ELSE 0 END AS total';
    ASSERT (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'a NULL right primary suppresses arithmetic on either side of the addition';
    BEGIN
        PERFORM FROM gql.request(replace(statement, 'q.active * q.missing', 'q.active * q.Val')) AS q(total numeric);
        RAISE EXCEPTION 'a right product ran before its guarded left quotient';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (q:Reading) WHERE n.Val + q.Val %s + q.zero * 1.0 = 126 RETURN q } THEN 4 ',
            (SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '+ 0' ELSE '/ 1' END, ' ' ORDER BY bit)
             FROM generate_series(0, 9) bit)), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE n.Val + q.Val * 2 + q.zero * 1.0 = 126 RETURN q } THEN 8 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 513) i;
    ASSERT (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'distinct trees with multiple property-bearing terms share a prefix before an unsupported primary';
    statement := 'MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN EXISTS { MATCH (q:Reading) WHERE q.Val + q.Val + q.Val IS NULL RETURN q } THEN 4 ', 520) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE q.Val / 0 + q.active + q.missing IS NULL RETURN q } THEN 8 ELSE 0 END AS total';
    ASSERT (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'a later NULL guard skips the left terms and their diagnostics';
    BEGIN
        PERFORM FROM gql.request(replace(statement, 'q.active + q.missing', 'q.active + q.Val')) AS q(total numeric);
        RAISE EXCEPTION 'a non-NULL final term hid the reached left quotient';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (q:Reading) WHERE (n.Val + (q.Val %s)) = 126 RETURN q } THEN 4 ',
            (SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '+ 0' ELSE '/ 1' END, ' ' ORDER BY bit)
             FROM generate_series(0, 9) bit)), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE n.Val + (q.Val * (4 / 2)) = 126 RETURN q } THEN 8 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 513) i;
    ASSERT pg_temp.check_child_match_flags(statement,514)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'distinct parenthesized trees share while preserving operand grouping';
    ASSERT (SELECT total = 0 FROM gql.request(replace(statement, 'q.Val * (4 / 2)', 'q.Val * (4 - 2 / 2)'))
        AS q(total numeric)), 'changing only the reached nested expression changes the result';
    statement := 'MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN EXISTS { MATCH (q:Reading) WHERE q.Val / 1 + q.Val * 1 IS NULL RETURN q } THEN 4 ', 520) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE q.Val / 0 + (q.missing * 1) IS NULL RETURN q } THEN 8 ELSE 0 END AS total';
    ASSERT (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'a NULL result of a nested right primary skips the left quotient';
    BEGIN
        PERFORM FROM gql.request(replace(statement, '(q.missing * 1)', 'q.missing * (1 / 0)')) AS q(total numeric);
        RAISE EXCEPTION 'an outer NULL hid a reached nested quotient';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (q:Reading) WHERE 2 + n.Val + (q.Val %s) = 0 RETURN q } THEN 4 ',
            (SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '+ 0 * -1 * -1' ELSE '/ 1 * -1 * -1' END,
                 ' ' ORDER BY bit) FROM generate_series(0, 9) bit)), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE -1 / -1 + n.Val + (q.Val * - /* sign */ 2 * (-1)) = 127 RETURN q } THEN 8 ' ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE -1 / -0 + n.Val + (q.missing * -1) = 127 RETURN q } THEN 9 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 513) i;
    ASSERT pg_temp.check_child_match_flags(statement,515)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'different parenthesized trees can share negative integer literals including separators';
    ASSERT (SELECT total = 0 FROM gql.request(replace(statement, '-1 / -1 +', '-1 / 1 +'))
        AS q(total numeric)), 'changing the reached sign changes the result and reaches the NULL guard';
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (q:Reading) WHERE 2 + n.Val + (q.Val * -q.Val %s) = 0 RETURN q } THEN 4 ',
            (SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '+ 0' ELSE '/ 1' END, ' ' ORDER BY bit)
             FROM generate_series(0, 9) bit)), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE 1 + n.Val + (q.Val * - /* sign */ (q.Val) + +1) = -1720 RETURN q } THEN 8 ' ||
        'WHEN EXISTS { MATCH (q:Reading) WHERE 1 / 0 + n.Val + (q.missing * -q.active) = -1720 RETURN q } THEN 9 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 513) i;
    ASSERT pg_temp.check_child_match_flags(statement,515)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'distinct trees with unary signs share while reading their own property inputs';
    statement := replace(statement, '- /* sign */', '+ /* sign */');
    ASSERT (SELECT total = 0 FROM gql.request(statement) AS q(total numeric)),
        'a missing factor suppresses an ungrouped sign and a guarded left quotient';
    BEGIN
        PERFORM FROM gql.request(replace(statement, '* -q.active', '* (-q.active)')) AS q(total numeric);
        RAISE EXCEPTION 'a missing factor suppressed a parenthesized sign type error';
    EXCEPTION WHEN SQLSTATE '22G03' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT SQLERRM = 'GQL numeric expression requires a numeric operand'
            AND detail = 'Status: error: data exception - invalid value type', ARRAY[SQLERRM, detail];
    END;
    ROLLBACK;
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (q:Reading) WHERE (q.Val * %s %s) = 0 RETURN q } THEN 4 ',
            CASE WHEN i = 514 THEN '2147483648'
                 WHEN i % 2 = 0 THEN '2_147_483_648' ELSE U&'2_147_483_64\0668' END,
            (SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '+ 0' ELSE '/ 1' END, ' ' ORDER BY bit)
             FROM generate_series(0, 9) bit)), '' ORDER BY i) ||
        U&'WHEN EXISTS { MATCH (q:Reading) WHERE (q.Val * - /* wide */ 9_223_372_036_854_775_80\096F) = -387381625547900583978 RETURN q } ' ||
        'THEN 8 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 514) i;
    ASSERT pg_temp.check_child_match_flags(statement,515)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'wide exact integers share across distinct trees with different digit spellings';
    ASSERT (SELECT total = 0 FROM gql.request(replace(statement, U&'775_80\096F', U&'775_80\096E'))
        AS q(total numeric)), 'changing the reached wide integer by one changes the result';
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (q:Reading WHERE (q.Val * 2 %s) < (q.Val * 2 %s)) RETURN q } THEN 4 ',
            ops.lhs, ops.rhs), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH (q:Reading WHERE (1 + q.Val * (8 / 2)) < (q.Val * 5)) RETURN q } THEN 8 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 512) i
    CROSS JOIN LATERAL (
        SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '+ 0' ELSE '/ 1' END, ' ' ORDER BY bit),
               string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '/ 1' ELSE '+ 0' END, ' ' ORDER BY bit)
        FROM generate_series(0, 9) bit
    ) ops(lhs, rhs);
    ASSERT pg_temp.check_child_match_flags(statement,513)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'different arithmetic trees on both sides of a comparison can share a plan';
    ASSERT (SELECT total = 0 FROM gql.request(replace(statement, 'q.Val * (8 / 2)', 'q.Val * (8 / 1)'))
        AS q(total numeric)), 'changing only the left tree removes the match';
    ASSERT (SELECT total = 0 FROM gql.request(replace(statement, 'q.Val * 5', 'q.Val * 4'))
        AS q(total numeric)), 'changing only the right tree removes the match';
    DECLARE
        probe constant text := 'WHEN EXISTS { %s } THEN %s ';
        shape record;
    BEGIN
        FOR shape IN SELECT * FROM (VALUES
            ('MATCH (q:%s) WHERE CASE WHEN %s THEN TRUE ELSE FALSE END RETURN q', false),
            ('MATCH (q:%s WHERE CASE WHEN %s THEN TRUE ELSE FALSE END) RETURN q', false),
            ('MATCH (r:Reading) WHERE EXISTS { MATCH (q:%s) RETURN CASE WHEN %s ' ||
             'THEN 1 ELSE 1 / 0 END AS witness } RETURN r', true)
        ) AS s(body, projected) LOOP
            SELECT 'MATCH (n:Reading) RETURN CASE ' ||
                string_agg(format(probe, format(shape.body, CASE WHEN shape.projected THEN 'Absent' ELSE 'Reading' END,
                    format('(q.Val * 2 %s) < (q.Val * 2 %s)', ops.lhs, ops.rhs)), 4), '' ORDER BY i) ||
                format(probe, format(shape.body, 'Reading', '(-(-q.Val) * (8 / 2)) < (q.Val * 5)'), 8) ||
                'ELSE 0 END AS total'
            INTO statement FROM generate_series(1, 512) i
            CROSS JOIN LATERAL (
                SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '+ 0' ELSE '/ 1' END, ' ' ORDER BY bit),
                       string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '/ 1' ELSE '+ 0' END, ' ' ORDER BY bit)
                FROM generate_series(0, 9) bit
            ) ops(lhs, rhs);
            ASSERT pg_temp.check_child_match_flags(statement,513)
                AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
                'arithmetic comparisons in searched CASE share plans across distinct trees';
            IF shape.projected THEN
                BEGIN
                    PERFORM FROM gql.request(replace(statement, 'q.Val * 5', 'q.Val * 4')) AS q(total numeric);
                    RAISE EXCEPTION 'a reached CASE result was not evaluated inside nested EXISTS';
                EXCEPTION WHEN division_by_zero THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT detail = 'Status: error: data exception - division by zero', detail;
                END;
                ROLLBACK;
            ELSE
                ASSERT (SELECT total = 0 FROM gql.request(replace(statement, '(8 / 2)', '(8 / 1)'))
                    AS q(total numeric)), 'the searched CASE uses its own reached comparison operands';
            END IF;
        END LOOP;
    END;
    DECLARE
        probe constant text := 'WHEN EXISTS { %s } THEN %s ';
        shape record;
    BEGIN
        FOR shape IN SELECT * FROM (VALUES
            ('MATCH (q:Reading) WHERE CASE WHEN (%s) IS NULL THEN TRUE ELSE FALSE END RETURN q',
                'q.Val * 2 %s', '1 / 0 + q.missing * 1', 'q.missing', 'q.Val', true),
            ('MATCH (q:Reading WHERE CASE WHEN (%s) IS NOT NULL THEN TRUE ELSE FALSE END) RETURN q',
                'q.missing * 2 %s', '-(-q.Val) * (8 / 2)', 'q.Val', 'q.missing', false),
            ('MATCH (q:%2$s) RETURN CASE q.Val WHEN IS NULL, > (%1$s), < (q.Val * 1) ' ||
             'THEN 1 ELSE 1 / 0 END AS witness',
                'q.Val * 2 %s', '-(-q.Val) / (2 * 1)', '(2 * 1)', '(1 * 1)', true),
            ('MATCH (q:Reading) WHERE NULLIF(q.Val, %s) IS NULL RETURN q',
                'q.Val * 2 %s', 'q.Val / (2 - 1)', '(2 - 1)', '(2 * 1)', false),
            ('MATCH (q:%2$s) RETURN COALESCE(NULLIF(q.Val, %1$s), 1 / 0) AS witness',
                'q.Val * 2 %s', 'q.Val / (2 * 1)', '(2 * 1)', '(2 - 1)', true),
            ('MATCH (q:Reading) WHERE NULLIF(%s, 42) IS NULL RETURN q',
                'q.Val * 2 %s', '-(-q.Val) / (2 - 1)', '(2 - 1)', '(2 * 1)', false),
            ('MATCH (q:%2$s) RETURN COALESCE(NULLIF(%1$s, 42), 1 / 0) AS witness',
                'q.Val * 2 %s', '-(-q.Val) / (2 * 1)', '(2 * 1)', '(2 - 1)', true),
            ('MATCH (q:Reading) WHERE CASE WHEN NOT q.active THEN q.Val / 0 ' ||
             'WHEN q.active THEN %s END = 42 RETURN q',
                'q.Val * 2 %s', '-(-q.Val) / (2 - 1)', '(2 - 1)', '(2 * 1)', false),
            ('MATCH (q:Reading WHERE CASE q.Val WHEN = 0 THEN q.Val / 0 ' ||
             'ELSE CASE WHEN q.active THEN %s END END = 42) RETURN q',
                'q.Val * 2 %s', '-(-q.Val) / (2 - 1)', '(2 - 1)', '(2 * 1)', false),
            ('MATCH (q:%2$s) RETURN CASE WHEN q.active THEN %1$s ELSE q.Val / 0 END AS witness',
                'q.Val * 2 %s', '-(-q.Val) / (2 - 1)', '(2 - 1)', '(1 - 1)', true),
            ('MATCH (q:Reading WHERE COALESCE(q.missing, %s, q.Val / 0) = 42) RETURN q',
                'q.Val * 2 %s', '-(-q.Val) / (2 - 1)', '(2 - 1)', '(2 * 1)', false),
            ('MATCH (q:%2$s) RETURN COALESCE(q.missing * 2, COALESCE(q.missing, %1$s)) AS witness',
                'q.Val * 2 %s', '-(-q.Val) / (2 - 1)', '(2 - 1)', '(1 - 1)', true),
            ('MATCH (q:%2$s) RETURN q.Val + (%1$s) AS value_col, q.missing * 1 AS null_col ' ||
             'ORDER BY value_col, null_col',
                'q.Val * 2 %s', '-(-q.Val) / (2 - 1)', '(2 - 1)', '(1 - 1)', true),
            ('MATCH (q:%2$s) RETURN COUNT(DISTINCT %1$s) AS witness ORDER BY witness',
                'q.Val * 2 %s', '-(-q.Val) / (2 - 1) + 0', '(2 - 1)', '(1 - 1)', true),
            ('MATCH (q:%2$s) RETURN CASE WHEN COUNT(%1$s) = 1 THEN TRUE ELSE 1 / 0 = 0 END AS witness',
                'q.Val * 2 %s', '-(-q.Val) / (2 - 1) + 0', '(2 - 1)', '(1 - 1)', true),
            ('MATCH (q:Reading) WHERE CASE COALESCE(%s, 0) ' ||
             'WHEN IS NULL, = 2, = 3 THEN TRUE ELSE FALSE END RETURN q',
                '2 * 2 %s', '-(-2) / (2 - 1) + 0', '(2 - 1)', '(3 - 1)', false),
            ('MATCH (q:Reading) WHERE %s = 4 RETURN q',
                '-(2 %s)', '+(2 * (1 + 1))', '+(2 * (1 + 1))', '-(2 * (1 + 1))', false),
            ('MATCH (r:Reading) WHERE EXISTS { MATCH (q:%2$s) ' ||
             'RETURN CASE CASE WHEN q.active THEN %1$s ELSE 0 END ' ||
             'WHEN IS NULL, = 2, = 3 THEN 1 ELSE 1 / 0 END AS witness ORDER BY witness } RETURN r',
                '2 * 2 %s', '-(-2) / (2 - 1) + 0', '(2 - 1)', '(3 - 1)', true)
        ) AS s(body, miss, hit, before, after, raises) LOOP
            SELECT 'MATCH (n:Reading) RETURN CASE ' ||
                string_agg(format(probe, format(shape.body, format(shape.miss, ops.text), 'Absent'),
                           4), '' ORDER BY i) ||
                format(probe, format(shape.body, shape.hit, 'Reading'), 8) || 'ELSE 0 END AS total'
            INTO statement FROM generate_series(1, 512) i
            CROSS JOIN LATERAL (
                SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '+ 0' ELSE '/ 1' END, ' ' ORDER BY bit) AS text
                FROM generate_series(0, 9) bit
            ) ops;
            ASSERT pg_temp.check_child_match_flags(statement,513)
                AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
                'conditional operands and per-row RETURN projections share arithmetic trees';
            IF shape.raises THEN
                BEGIN
                    PERFORM FROM gql.request(replace(statement, shape.before, shape.after)) AS q(total numeric);
                    RAISE EXCEPTION 'reached arithmetic did not raise division by zero';
                EXCEPTION WHEN division_by_zero THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT detail = 'Status: error: data exception - division by zero', detail;
                END;
                ROLLBACK;
            ELSE
                ASSERT (SELECT total = 0 FROM gql.request(replace(statement, shape.before, shape.after))
                    AS q(total numeric)), 'changing only the reached arithmetic removes the match';
            END IF;
        END LOOP;
    END;
    statement := 'MATCH (n:Reading) RETURN CASE ' ||
        format('WHEN EXISTS { MATCH (q:Reading) WHERE q.Val = 0 RETURN COALESCE(2, 1 * 0) * %1$s AS x } THEN 4 ' ||
               'WHEN EXISTS { MATCH (q:Reading) WHERE q.Val = 42 RETURN COALESCE(2, 1 / 0) * %1$s AS x } THEN 8 ',
               '1.' || repeat('0', 15400)) ||
        repeat('WHEN n.Val = 0 THEN 4 ', 520) || 'ELSE 0 END AS total';
    ASSERT (SELECT total = 8 FROM gql.request(replace(statement, '1 / 0', '1 * 0')) AS q(total numeric)),
        'the product of the selected exact operands fits when both skipped arms are products';
    ASSERT (SELECT total = 8 FROM gql.request(replace(replace(statement,
        'q.Val = 42 RETURN COALESCE(2, 1 / 0)', 'q.Val = 42 RETURN COALESCE(2, 1 * 0)'),
        'q.Val = 0 RETURN COALESCE(2, 1 * 0)', 'q.Val = 0 RETURN COALESCE(2, 1 / 0)')) AS q(total numeric)),
        'the first probe does not impose its skipped quotient scale on a later product';
    ASSERT (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'the selected product fits when the extra scale only contributes trailing zeros';
    ASSERT (SELECT hit IS NULL FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN SUM(2) = 1 THEN FALSE WHEN SUM(3) = 2 THEN TRUE ', 512) ||
        'WHEN SUM(2) = 2 THEN UNKNOWN ELSE EXISTS { RETURN 1/(n.Val-42) AS bad } END AS hit')
        AS q(hit boolean)), 'a selected NULL from a set-function condition prevents the EXISTS fallback';
    -- Preserve legacy result expression coverage in this block.
    SET LOCAL pg_gql.legacy_vertical_subexpressions = on;
    statement := 'MATCH (n:Reading) RETURN CASE WHEN n.active THEN SUM(4) ELSE CASE ' ||
        repeat('WHEN n.Val < 0 THEN 1 WHEN n.Val = 3 THEN 2 ', 512) ||
        'ELSE 1/(n.Val-42) END END AS total';
    ASSERT (SELECT gql._property_scalar_numeric(total, true) = 4
        FROM gql.request(statement) AS q(total gql.property_scalar)),
        'the enclosing CASE skips the independently compiled sibling';
    BEGIN
        PERFORM FROM gql.request(replace(statement, 'WHEN n.active THEN', 'WHEN NOT n.active THEN'))
            AS q(total gql.property_scalar);
        RAISE EXCEPTION 'a reached sibling did not evaluate its division by zero';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    SET LOCAL pg_gql.legacy_vertical_subexpressions = on;
    statement := 'MATCH (n:Reading) RETURN CASE WHEN n.active THEN 4 ELSE COUNT(COALESCE(' ||
        repeat('NULLIF(n.Val,n.Val),', 512) || '1/(n.Val-42))) + 1 END AS total';
    ASSERT (SELECT total = 4 FROM gql.request(statement) AS q(total numeric)),
        'a skipped outer branch does not evaluate the compiled aggregate operand';
    SET LOCAL pg_gql.legacy_vertical_subexpressions = off;
    statement := 'MATCH (n:Reading) RETURN COUNT(COALESCE(' ||
        repeat('NULLIF(n.Val,n.Val),', 512) || 'n.Val,1/(n.Val-42))) AS hits';
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT hits = 1 FROM gql.request(statement) AS q(hits bigint)),
        'a wide COUNT operand skips the division after a non-null result';
    BEGIN
        PERFORM FROM gql.request(replace(statement, 'n.Val,1/', '1/')) AS q(hits bigint);
        RAISE EXCEPTION 'an aggregate operand skipped a reached division by zero';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) RETURN COALESCE(' ||
        repeat('NULLIF(1=1,TRUE),', 512) ||
        'EXISTS { RETURN n.active AS captured }) AS hit') AS q(hit boolean)),
        'a wide compiled COALESCE prefix can fall through to a correlated procedure';
    ASSERT (SELECT hit IS NULL FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN n.active = FALSE THEN FALSE ', 512) ||
        'WHEN n.active THEN UNKNOWN ELSE EXISTS { RETURN 1/0 AS bad } END AS hit') AS q(hit boolean)),
        'selecting an UNKNOWN result in a compiled CASE does not enter the SQL ELSE';
    ASSERT (SELECT hit FROM gql.request('OPTIONAL MATCH (n:Absent) RETURN CASE ' ||
        repeat('WHEN n.active = TRUE THEN FALSE ', 512) ||
        'ELSE EXISTS { RETURN n IS NULL AS missing } END AS hit') AS q(hit boolean)),
        'a wide CASE prefix uses the null-extended binding before its correlated fallback';
    ASSERT (SELECT hit IS NULL FROM gql.request('RETURN CASE 0 WHEN ' ||
        repeat('1,2,', 512) ||
        '0 THEN UNKNOWN ELSE EXISTS { RETURN 1/0 AS bad } END AS hit') AS q(hit boolean)),
        'a compiled simple CASE skips the SQL ELSE even when the selected result is UNKNOWN';
    ASSERT (SELECT (chosen).id IS NOT NULL FROM gql.request('MATCH (n:Reading) RETURN CASE 0 WHEN ' ||
        repeat('1,2,', 512) || '0 THEN n WHEN 0 THEN NULL END AS chosen') AS q(chosen gql.typed_node_value)),
        'compiled simple CASE comparands choose the first matching element arm';
    ASSERT (SELECT q.chosen OPERATOR(gql.=) r.expected
        FROM gql.request('MATCH (n:Reading) RETURN CASE n.active WHEN ' ||
            repeat('FALSE, IS NULL,', 512) || 'TRUE,n.Val THEN n END AS chosen') AS q(chosen gql.node_reference)
        CROSS JOIN gql.request('MATCH (n:Reading) RETURN n AS expected') AS r(expected gql.node_reference)),
        'compiled simple CASE returns the same durable reference and skips a later comparand';
    ASSERT (SELECT (chosen).id = first_node FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN n.Val < 0 THEN n WHEN n.Val = 0 THEN NULL ', 512) ||
        'WHEN n.active THEN n ELSE NULL END AS chosen') AS q(chosen gql.typed_node_value)),
        'stable repeated element results share an arm number without removing searched tests';
    ASSERT (SELECT NOT hit FROM gql.request('RETURN COALESCE(EXISTS { (:Absent) },' ||
        repeat('NULLIF(1=1,TRUE),', 512) || '1/0=0) AS hit') AS q(hit boolean)),
        'FALSE from an early procedure skips all subsequent COALESCE spans';
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN 1<1 THEN FALSE ', 512) ||
        'WHEN n.active THEN EXISTS { (n:Reading) } ELSE FALSE END AS hit') AS q(hit boolean)),
        'a compiled CASE span falls through to a selected correlated procedure';
    ASSERT (SELECT hit IS NULL FROM gql.request('RETURN CASE ' ||
        repeat('WHEN 1<1 THEN FALSE ', 512) ||
        'WHEN TRUE THEN UNKNOWN WHEN EXISTS { RETURN 1/0 AS bad } THEN TRUE END AS hit')
        AS q(hit boolean)), 'a compiled NULL result skips a later SQL condition';
    ASSERT (SELECT NOT hit FROM gql.request('RETURN NOT COALESCE(' ||
        repeat('NULLIF(1=1,TRUE),', 512) || 'EXISTS { (:Reading) }) AS hit') AS q(hit boolean)),
        'a Boolean operator can consume a condition compiled across SQL boundaries';
    ASSERT (SELECT hit FROM gql.request('OPTIONAL MATCH (n:Absent) RETURN DISTINCT CASE ' ||
        'WHEN EXISTS { (:Absent) } THEN FALSE ' || repeat('WHEN 1<1 THEN FALSE ', 512) ||
        'WHEN n IS NULL THEN EXISTS { (:Reading) } ELSE FALSE END AS hit ORDER BY hit') AS q(hit boolean)),
        'a mixed CASE tests element presence on null-extended rows before ordering the result';
    ASSERT (SELECT hit FROM gql.request('RETURN CASE 0 WHEN ' || repeat('1,2,', 512) ||
        '3 THEN FALSE WHEN 0 THEN EXISTS { (:Reading) } END AS hit') AS q(hit boolean)),
        'a simple CASE uses the same selector on both sides of a SQL result arm';
    ASSERT (SELECT hit FROM gql.request('RETURN CASE TRUE WHEN ' || repeat('FALSE,UNKNOWN,', 512) ||
        'TRUE, = (EXISTS { RETURN 1/0 AS bad }) THEN TRUE END AS hit') AS q(hit boolean)),
        'a compiled comparand can skip a later SQL comparand in the same WHEN';
    ASSERT (SELECT (chosen).id = first_node FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        'WHEN EXISTS { (:Absent) } THEN n ' || repeat('WHEN n.Val < 0 THEN n ', 512) ||
        'WHEN EXISTS { (n:Reading) } THEN n END AS chosen') AS q(chosen gql.typed_node_value)),
        'element dispatch evaluates both compact and correlated tests';
    ASSERT (SELECT hit FROM gql.request('RETURN COALESCE(' || repeat('NULLIF(1=1,TRUE),', 512) ||
        'EXISTS { (:Reading) }) = TRUE AS hit') AS q(hit boolean)),
        'comparison consumes a mixed conditional without expanding its scalar arms';
    ASSERT (SELECT hit IS NULL FROM gql.request('RETURN CASE ' ||
        repeat('WHEN EXISTS { (:Absent) } THEN UNKNOWN ', 512) ||
        'WHEN EXISTS { (:Reading) } THEN UNKNOWN ELSE EXISTS { RETURN 1/0 AS bad } END AS hit')
        AS q(hit boolean)), 'a batched label probe finds a late match without evaluating ELSE';
    ASSERT (SELECT (chosen).id = first_node FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN EXISTS { (:Absent) } THEN n ', 512) ||
        'WHEN EXISTS { (:Reading) } THEN n END AS chosen') AS q(chosen gql.typed_node_value)),
        'element dispatch batches SQL label tests without changing the selected binding';
    ASSERT (SELECT NOT hit FROM gql.request('OPTIONAL MATCH (n:Absent) RETURN CASE ' ||
        repeat('WHEN EXISTS { (n:Reading) } THEN TRUE ', 512) || 'ELSE FALSE END AS hit') AS q(hit boolean)),
        'batched correlated probes must not match an unrelated visible node on OPTIONAL miss';
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN EXISTS { (n)<-[:LINK]-() } THEN TRUE WHEN EXISTS { (n)-[:Absent]->() } THEN TRUE ', 256) ||
        'WHEN EXISTS { (n)-[:LINK]->() } THEN TRUE ELSE FALSE END AS hit') AS q(hit boolean)),
        'alternating edge plans preserve direction and the correlated endpoint';
    ASSERT (SELECT hit IS NULL FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN EXISTS { (n:Reading&Absent)-[:LINK]->() } THEN TRUE WHEN EXISTS { (n:Reading&Reading)-[:Absent]->() } THEN FALSE ', 256) ||
        'WHEN EXISTS { (n:Reading&Reading)-[:LINK]->() } THEN UNKNOWN ELSE FALSE END AS hit') AS q(hit boolean)),
        'separate node and edge label operands select the conjunctive match';
    ASSERT (SELECT hit IS NULL FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN EXISTS { (n:!Reading)-[:LINK|Missing]->() } THEN TRUE WHEN EXISTS { (n:Reading|Missing)-[:!(LINK|Missing)]->() } THEN FALSE ', 256) ||
        'WHEN EXISTS { (n:Reading|Missing)-[:LINK|Missing]->() } THEN UNKNOWN ELSE FALSE END AS hit') AS q(hit boolean)),
        'shared node and edge label slots use the Boolean expression of each arm';
    ASSERT (SELECT hit IS NULL FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN EXISTS { MATCH (n)-[:Missing]->() RETURN 1/0 AS bad } THEN TRUE ', 512) ||
        'WHEN EXISTS { MATCH (n)-[:LINK]->() RETURN 1 AS val } THEN UNKNOWN ' ||
        'WHEN EXISTS { MATCH (n)-[:LINK]->() RETURN 1/0 AS bad } THEN TRUE ELSE FALSE END AS hit')
        AS q(hit boolean)), 'explicit matches retain correlation, result evaluation and short-circuiting';
    ASSERT (SELECT hit IS NULL FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN EXISTS { MATCH (n)-[:LINK]->() WHERE FALSE RETURN 1/0 AS bad } THEN TRUE ', 512) ||
        'WHEN EXISTS { MATCH (n)-[:LINK]->() WHERE TRUE RETURN n AS inner_n } THEN UNKNOWN ELSE FALSE END AS hit')
        AS q(hit boolean)), 'shared WHERE bodies qualify each candidate before evaluating RETURN';
    ASSERT (SELECT hit IS NULL FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        (SELECT string_agg(format('WHEN EXISTS { MATCH (n:Reading) WHERE n.Val = %s AND n.zero = %s RETURN n AS inner_n } THEN TRUE ',
                                  -i, i), '' ORDER BY i) FROM generate_series(1, 600) AS t(i)) ||
        'WHEN EXISTS { MATCH (n:Reading) WHERE n.Val = 42 AND n.zero = 0 RETURN n AS inner_n } THEN UNKNOWN ' ||
        'WHEN EXISTS { RETURN 1/0 AS bad } THEN FALSE ELSE FALSE END AS hit') AS q(hit boolean)),
        'shared explicit WHERE bodies use both operands of the late correlated match';
    DECLARE
        prefix constant text := 'RETURN CASE ';
        arm constant text := 'WHEN EXISTS { MATCH (n:Reading) WHERE EXISTS {
            MATCH (n:Reading)-[:LINK]->() WHERE n.Val = %s RETURN 1/(n.zero - %s) AS v
        } RETURN n } THEN TRUE ';
        suffix constant text := 'ELSE FALSE END AS hit';
        misses text;
    BEGIN
        SELECT string_agg(format(arm, -i, -1), '' ORDER BY i)
        INTO misses FROM generate_series(1, 600) AS t(i);
        ASSERT (SELECT hit FROM gql.request(prefix || misses ||
            format(arm, 42, -1) || format(arm, 42, 0) || suffix) AS q(hit boolean)),
            'a nested WHERE uses the late matching operand and skips the next probe';
        BEGIN
            PERFORM FROM gql.request(prefix || replace(misses, 'n.zero - -1', 'n.zero - 0') ||
                format(arm, 42, 0) || suffix)
                AS q(hit boolean);
            RAISE EXCEPTION 'a reached nested projection hid division by zero';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
        END;
        ROLLBACK;
    END;
    DECLARE
        prefix constant text := 'RETURN CASE ';
        arm constant text := 'WHEN EXISTS { MATCH (n:Reading) WHERE EXISTS {
            MATCH (n:Reading {zero: %1$s})-[:LINK]->()
            RETURN CASE WHEN n.Val = %2$s THEN NULL ELSE 1/n.zero END AS v
        } RETURN n } THEN TRUE ';
        suffix constant text := 'ELSE FALSE END AS hit';
        misses text;
    BEGIN
        SELECT string_agg(format(arm, i, -i), '' ORDER BY i)
        INTO misses FROM generate_series(1, 600) AS t(i);
        ASSERT (SELECT hit FROM gql.request(prefix || misses ||
            format(arm, 0, 42) || format(arm, 0, 0) || suffix) AS q(hit boolean)),
            'a nested map and conditional projection use their own slots after earlier misses';
        BEGIN
            PERFORM FROM gql.request(prefix || misses || format(arm, 0, 0) || suffix) AS q(hit boolean);
            RAISE EXCEPTION 'a reached nested conditional skipped division by zero';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
        END;
        ROLLBACK;
    END;
    DECLARE
        prefix constant text := 'RETURN CASE ';
        suffix constant text := 'ELSE FALSE END AS hit';
        arm text;
        misses text;
    BEGIN
        FOREACH arm IN ARRAY ARRAY[
            'WHEN EXISTS { MATCH (n:Reading) WHERE CASE
                WHEN EXISTS { MATCH (n:Reading {Val: %1$s})-[:LINK]->() RETURN TRUE AS v }
                THEN n.Val = %2$s ELSE FALSE END RETURN n } THEN TRUE ',
            'WHEN EXISTS { MATCH (n:Reading) WHERE
                (EXISTS { MATCH (n:Reading {Val: %1$s})-[:LINK]->() RETURN TRUE AS v }) = TRUE
                AND n.Val = %2$s RETURN n } THEN TRUE ',
            'WHEN EXISTS { MATCH (n:Reading) WHERE n.Val = %2$s RETURN DISTINCT CASE
                WHEN EXISTS { MATCH (n:Reading {Val: %1$s})-[:LINK]->() RETURN TRUE AS v }
                THEN NULL ELSE 1/n.zero END AS v ORDER BY v } THEN TRUE '
        ] LOOP
            SELECT string_agg(format(arm, -i, -i), '' ORDER BY i)
            INTO misses FROM generate_series(1, 600) AS t(i);
            ASSERT (SELECT NOT hit FROM gql.request(prefix || misses || suffix) AS q(hit boolean));
            ASSERT (SELECT hit FROM gql.request(prefix || misses || format(arm, 42, 42) ||
                'WHEN EXISTS { RETURN 1/0 AS bad } THEN TRUE ' || suffix) AS q(hit boolean)),
                'scalar-wrapped EXISTS uses the current arm and short-circuits later arms';
        END LOOP;
        BEGIN
            PERFORM FROM gql.request(prefix || misses || format(arm, 41, 42) || suffix) AS q(hit boolean);
            RAISE EXCEPTION 'a reached nested RETURN selector hid division by zero';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
        END;
        ROLLBACK;
    END;
    DECLARE
        prefix constant text := 'RETURN CASE ';
        suffix constant text := 'ELSE FALSE END AS hit';
        arm text;
        misses text;
    BEGIN
        FOREACH arm IN ARRAY ARRAY[
            'WHEN EXISTS { MATCH (n:%1$s {Val: %3$s})-[e:%2$s]->()
                RETURN n } THEN TRUE ',
            'WHEN EXISTS { MATCH (n:Reading) WHERE CASE WHEN EXISTS {
                MATCH (n:%1$s)-[e:%2$s]->()
                RETURN CASE WHEN n.Val = %3$s THEN NULL ELSE 1/n.zero END AS v
                } THEN TRUE ELSE FALSE END RETURN n } THEN TRUE '
        ] LOOP
            SELECT string_agg(format(arm, 'Missing' || i || repeat('&Absent', i % 20),
                'Missing' || i || CASE WHEN i % 2 = 0 THEN '&!Absent' ELSE '' END, -i), '' ORDER BY i)
            INTO misses FROM generate_series(1, 600) AS t(i);
            ASSERT (SELECT NOT hit FROM gql.request(prefix || misses ||
                format(arm, 'Reading|Absent', 'LINK&!LINK', 42) || suffix) AS q(hit boolean));
            ASSERT (SELECT hit FROM gql.request(prefix || misses ||
                format(arm, 'Reading&Reading', 'LINK', 42) || suffix) AS q(hit boolean));
            ASSERT (SELECT hit FROM gql.request(prefix || misses ||
                format(arm, 'Reading|Absent', 'LINK|Absent', 42) ||
                'WHEN EXISTS { RETURN 1/0 AS bad } THEN TRUE ' || suffix) AS q(hit boolean)),
                'each probe uses its own label shape and literal even after earlier misses';
        END LOOP;
        BEGIN
            PERFORM FROM gql.request(prefix || misses ||
                format(arm, 'Reading|Absent', 'LINK|Absent', 41) || suffix) AS q(hit boolean);
            RAISE EXCEPTION 'a reached nested label probe hid a projection error';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
        END;
        ROLLBACK;
    END;
    ASSERT (SELECT hit IS NULL FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        (SELECT string_agg(format($gql$WHEN EXISTS {
            MATCH (n:Reading {val: 'a\u0000%s', Val: %s})-[e:LINK WHERE e.cost = %s]->(m)
            WHERE n.zero = %s RETURN n AS inner_n ORDER BY inner_n } THEN TRUE $gql$, i, -i, i, i),
            '' ORDER BY i) FROM generate_series(1, 600) AS t(i)) ||
        $gql$WHEN EXISTS {
            MATCH (n:Reading {val: 'a\u0000b', Val: 42})-[e:LINK WHERE e.cost = 0]->(m)
            WHERE n.zero = 0 RETURN n AS inner_n ORDER BY inner_n } THEN UNKNOWN $gql$ ||
        'WHEN EXISTS { RETURN 1/0 AS bad } THEN TRUE ELSE FALSE END AS hit') AS q(hit boolean)),
        'explicit EXISTS shares node map, inline edge and clause literals in source order';
    ASSERT (SELECT hit IS NULL FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        (SELECT string_agg(format($gql$WHEN EXISTS { MATCH (n:Reading {Val: %s})
            RETURN DISTINCT %s AS score, 'a\u0000%s' AS tag, n AS inner_n ORDER BY score } THEN TRUE $gql$,
            -i, i, i), '' ORDER BY i) FROM generate_series(1, 600) AS t(i)) ||
        $gql$WHEN EXISTS { MATCH (n:Reading {Val: 42})
            RETURN DISTINCT 42 AS score, 'a\u0000b' AS tag, n AS inner_n ORDER BY score } THEN UNKNOWN $gql$ ||
        'WHEN EXISTS { RETURN 1/0 AS bad } THEN TRUE ELSE FALSE END AS hit') AS q(hit boolean)),
        'explicit EXISTS shares ungrouped RETURN literals without changing DISTINCT or ORDER BY';
    DECLARE
        prefix constant text := 'MATCH (n:Reading) RETURN CASE ';
        arm constant text := 'WHEN EXISTS { MATCH (n:Reading) WHERE n.Val = %1$s
            RETURN DISTINCT COUNT(1/(n.zero - %2$s)) AS v ORDER BY v } THEN TRUE ';
        suffix constant text := 'ELSE FALSE END AS hit';
        misses text;
    BEGIN
        SELECT string_agg(format(arm, -i, -i), '' ORDER BY i)
        INTO misses FROM generate_series(1, 600) AS t(i);
        ASSERT (SELECT NOT hit FROM gql.request(prefix || misses || suffix) AS q(hit boolean));
        ASSERT (SELECT hit FROM gql.request(prefix || misses ||
            format(arm, 42, 1) || format(arm, 42, 0) || suffix) AS q(hit boolean)),
            'shared aggregate operands use their own literal and skip unselected bodies';
        BEGIN
            PERFORM FROM gql.request(prefix || misses || format(arm, 42, 0) || suffix) AS q(hit boolean);
            RAISE EXCEPTION 'a reached shared aggregate operand hid division by zero';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
        END;
        ROLLBACK;
    END;
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        'WHEN EXISTS { MATCH (n:Reading {Val: 0}) RETURN 1/(n.Val - 42) AS v } THEN TRUE ' ||
        (SELECT string_agg(format('WHEN EXISTS { MATCH (n:Reading {Val: %s}) RETURN 1/(n.Val - %s) AS v } THEN TRUE ',
                                  -i, i + 1000), '' ORDER BY i) FROM generate_series(1, 600) AS t(i)) ||
        'WHEN EXISTS { MATCH (n:Reading {Val: 42}) RETURN 1/(n.Val - 41) AS v } THEN TRUE ' ||
        'WHEN EXISTS { MATCH (n:Reading {Val: 42}) RETURN 1/(n.Val - 42) AS v } THEN TRUE ELSE FALSE END AS hit')
        AS q(hit boolean)), 'reached arithmetic uses its own operands and skips the next probe';
    DECLARE
        prefix constant text := 'MATCH (n:Reading) RETURN CASE ';
        suffix constant text := 'ELSE FALSE END AS hit';
        arm text;
        misses text;
    BEGIN
        FOREACH arm IN ARRAY ARRAY[
            'WHEN EXISTS { MATCH (n:Reading) WHERE n.Val = %1$s
                AND 1/(n.Val - %2$s) = 1 RETURN n AS inner_n ORDER BY inner_n } THEN TRUE ',
            'WHEN EXISTS { MATCH (n:Reading WHERE n.Val = %1$s
                AND n.Val = CASE WHEN n.Val > %2$s THEN n.Val ELSE 1/(n.Val - 42) END)
                RETURN n AS inner_n } THEN TRUE '
        ] LOOP
            SELECT string_agg(format(arm, -i, i + 100), '' ORDER BY i)
            INTO misses FROM generate_series(1, 600) AS t(i);
            ASSERT (SELECT hit FROM gql.request(prefix || format(arm, -1, 42) ||
                misses || format(arm, 42, 41) || format(arm, 42, 42) || suffix) AS q(hit boolean)),
                'computed filters use their own operands and skip later EXISTS arms';
            BEGIN
                PERFORM FROM gql.request(prefix || misses || format(arm, 42, 42) || suffix)
                    AS q(hit boolean);
                RAISE EXCEPTION 'a reached computed filter hid division by zero';
            EXCEPTION WHEN division_by_zero THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT detail = 'Status: error: data exception - division by zero', detail;
            END;
            ROLLBACK;
        END LOOP;
    END;
    DECLARE
        prefix constant text := 'MATCH (n:Reading) RETURN CASE ';
        paren constant text := 'WHEN EXISTS ((n:Reading) WHERE n.Val = %1$s
            AND 1/(n.Val - %2$s) = 1) THEN TRUE ';
        braced constant text := 'WHEN EXISTS { (n:Reading WHERE n.Val = %1$s
            AND n.Val = CASE WHEN n.Val > %2$s THEN n.Val ELSE 1/(n.Val - 42) END) } THEN TRUE ';
        suffix constant text := 'ELSE FALSE END AS hit';
        misses text;
    BEGIN
        SELECT string_agg(format(paren, -i, i + 100) || format(braced, -i, i + 100),
                          '' ORDER BY i)
        INTO misses FROM generate_series(1, 300) AS t(i);
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(prefix || misses || format(braced, 42, 41) || suffix)) = ARRAY['GA04@1'];
        ASSERT (SELECT hit FROM gql.request(prefix || misses ||
            format(paren, 42, 41) || format(braced, 42, 42) || suffix) AS q(hit boolean)),
            'both core EXISTS shorthands share computed filters and skip later probes';
        BEGIN
            PERFORM FROM gql.request(prefix || misses || format(braced, 42, 42) || suffix)
                AS q(hit boolean);
            RAISE EXCEPTION 'a reached shared shorthand hid division by zero';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
        END;
        ROLLBACK;
    END;
    DECLARE
        prefix constant text := 'MATCH (n:Reading) WHERE CASE ';
        arm constant text := $gql$WHEN EXISTS { MATCH (n:Reading {Val: %1$s})
            RETURN DISTINCT RIGHT(LOWER('A\u0000%2$s'),
                n.Val - 37 - CHAR_LENGTH(NORMALIZE('a\u0000%2$s', NFC))) AS v ORDER BY v } THEN TRUE $gql$;
        suffix constant text := 'ELSE FALSE END RETURN TRUE AS hit';
        misses text;
    BEGIN
        SELECT string_agg(format(arm, -i, 100000 + i), '' ORDER BY i)
        INTO misses FROM generate_series(1, 600) AS t(i);
        ASSERT (SELECT hit FROM gql.request(prefix || misses ||
            format(arm, 42, 'b') || format(arm, 42, 'abcdef') || suffix) AS q(hit boolean)),
            'matched character projections use the selected string and skip the next slice';
        BEGIN
            PERFORM FROM gql.request(prefix || misses || format(arm, 42, 'abcdef') || suffix)
                AS q(hit boolean);
            RAISE EXCEPTION 'a reached matched projection accepted a negative slice length';
        EXCEPTION WHEN substring_error THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - substring error', detail;
        END;
        ROLLBACK;
    END;
    DECLARE
        prefix constant text := 'MATCH (n:Reading) RETURN CASE ';
        arm constant text := 'WHEN EXISTS { MATCH (n:Reading {Val: %1$s})
            RETURN CASE n.Val WHEN %2$s, 1 THEN 1/(n.Val - %3$s) ELSE 1/(n.Val - 42) END AS v,
            COALESCE(NULLIF(42, %4$s), 1/(n.Val - 42)) AS w } THEN TRUE ';
        suffix constant text := 'ELSE FALSE END AS hit';
        misses text;
    BEGIN
        SELECT string_agg(format(arm, -i, i + 100, i, i + 1000), '' ORDER BY i)
        INTO misses FROM generate_series(1, 600) AS t(i);
        ASSERT (SELECT hit FROM gql.request(prefix || misses ||
            format(arm, 42, 42, 41, 41) || format(arm, 42, 43, 41, 42) || suffix) AS q(hit boolean)),
            'matched conditionals use their own comparands and preserve selected results';
        BEGIN
            PERFORM FROM gql.request(prefix || misses || format(arm, 42, 42, 41, 42) || suffix)
                AS q(hit boolean);
            RAISE EXCEPTION 'a reached NULLIF result did not evaluate its COALESCE fallback';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
        END;
        ROLLBACK;
    END;
    ASSERT (SELECT hit FROM gql.request('RETURN CASE ' ||
        (SELECT string_agg(format($gql$WHEN EXISTS { MATCH (n:Reading) WHERE n.val = 'a\u0000%s' RETURN n } THEN FALSE
                                      WHEN EXISTS { (:Reading {val: 'a\u0000%s'}) } THEN FALSE $gql$, i, i),
                           '' ORDER BY i) FROM generate_series(1, 300) AS t(i)) ||
        $gql$WHEN EXISTS { (:Reading {val: 'a\u0000b'}) } THEN TRUE ELSE FALSE END AS hit$gql$) AS q(hit boolean)),
        'shared string operands preserve the embedded NUL in WHERE and property maps';
    DECLARE
        previous_digits text := current_setting('extra_float_digits');
    BEGIN
        PERFORM set_config('extra_float_digits', '-15', true);
        ASSERT (SELECT hit = 7 FROM gql.request('RETURN CASE ' ||
            'WHEN EXISTS { MATCH (n:Reading) WHERE n.weight = 0.10000000000000002E0 RETURN n } THEN 0 ' ||
            (SELECT string_agg(format('WHEN EXISTS { MATCH (n:Reading) WHERE n.weight = %sE0 RETURN n } THEN 0 ',
                                      i), '' ORDER BY i) FROM generate_series(1, 600) AS t(i)) ||
            'WHEN EXISTS { MATCH (n:Reading) WHERE n.weight = 0.1E0 RETURN n } THEN 7 ELSE 0 END AS hit')
            AS q(hit numeric)), 'shared FLOAT operands distinguish neighboring binary64 values under reduced display precision';
        PERFORM set_config('extra_float_digits', previous_digits, true);
    END;
    ASSERT (SELECT hit = 7 FROM gql.request('RETURN CASE ' ||
        'WHEN EXISTS { RETURN 1 AS val OFFSET 1 } THEN 0 ' ||
        (SELECT string_agg(format('WHEN EXISTS { RETURN %s AS val } THEN %s ', i, i + 5), '' ORDER BY i)
         FROM generate_series(2, 601) AS t(i)) ||
        'WHEN EXISTS { RETURN 1/0 AS bad } THEN 0 ELSE 0 END AS hit') AS q(hit numeric)),
        'plain numeric unit projections share a witness without changing first-match selection';
    ASSERT (SELECT hit = 7 FROM gql.request('RETURN CASE ' ||
        'WHEN EXISTS { (:Absent) } THEN 0 ' ||
        (SELECT string_agg(format('WHEN EXISTS { RETURN %sE0 AS val } THEN %s ', i, i + 5), '' ORDER BY i)
         FROM generate_series(2, 601) AS t(i)) ||
        'WHEN EXISTS { RETURN 1/0 AS bad } THEN 0 ELSE 0 END AS hit') AS q(hit numeric)),
        'plain FLOAT unit projections share a witness without exposing the projected value';
    ASSERT (SELECT hit = 1 FROM gql.request('RETURN CASE ' ||
        (SELECT string_agg(format('WHEN EXISTS { RETURN %s/%s AS val } THEN %s ', i, 2-i, i), '' ORDER BY i)
         FROM generate_series(1, 600) AS t(i)) ||
        'ELSE 0 END AS hit') AS q(hit numeric)),
        'shared arithmetic evaluates the first division and skips the next zero divisor';
    BEGIN
        PERFORM FROM gql.request('RETURN CASE ' ||
            (SELECT string_agg(format('WHEN EXISTS { RETURN %s/%s AS val } THEN TRUE ', i, i-1), '' ORDER BY i)
             FROM generate_series(1, 600) AS t(i)) ||
            'ELSE FALSE END AS hit') AS q(hit boolean);
        RAISE EXCEPTION 'a reached shared division did not report a zero divisor';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    ASSERT (SELECT hit = 1 FROM gql.request('RETURN CASE ' ||
        (SELECT string_agg(format('WHEN EXISTS { RETURN %sE0/%s AS val } THEN %s ',
                                  i, CASE WHEN i = 1 THEN 1 ELSE 0 END, i), '' ORDER BY i)
         FROM generate_series(1, 600) AS t(i)) ||
        'ELSE 0 END AS hit') AS q(hit numeric)),
        'shared mixed FLOAT arithmetic skips the second division by zero';
    statement := 'RETURN CASE ' ||
        (SELECT string_agg(format('WHEN EXISTS { RETURN %sE0 + 1 AS a, %s/%s AS b, TRUE AS c } THEN %s ',
                                  i, i, 2-i, i), '' ORDER BY i)
         FROM generate_series(1, 600) AS t(i)) ||
        'ELSE 0 END AS hit';
    ASSERT (SELECT hit = 1 FROM gql.request(statement) AS q(hit numeric)),
        'multi-column unit probes evaluate each item of the first match and skip later probes';
    BEGIN
        PERFORM FROM gql.request(replace(statement, '1/1 AS b', '1/0 AS b')) AS q(hit numeric);
        RAISE EXCEPTION 'a reached shared probe ignored a failing non-first projection';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    SELECT 'RETURN CASE ' ||
        string_agg(format('WHEN FALSE AND EXISTS { RETURN 2 %1$s AS x, 1 / 0 %1$s AS y, 1E0 / 0E0 AS z } THEN 4 ',
            (SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '+ 0' ELSE '* 1' END, ' ' ORDER BY bit)
             FROM generate_series(0, 9) bit)), '' ORDER BY i) ||
        'WHEN EXISTS { RETURN 2 * (1 + 1) AS a, 64 / (4 - 2) AS b, 2E0 / 1E0 AS c } THEN 8 ELSE 0 END AS hit'
    INTO statement FROM generate_series(1, 520) i;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(statement))
        AND (SELECT hit = 8 FROM gql.request(statement) AS q(hit numeric)),
        'unit probes share whole integer trees per column and retain literal slots in other items';
    BEGIN
        PERFORM FROM gql.request(replace(statement, '(4 - 2)', '(4 - 4)')) AS q(hit numeric);
        RAISE EXCEPTION 'a shared integer program skipped a reached second unit projection';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    SELECT 'RETURN CASE ' ||
        string_agg(format('WHEN FALSE AND EXISTS { RETURN -(1 / 0 %s) AS v } THEN 4 ',
            (SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '+ 0' ELSE '* 1' END, ' ' ORDER BY bit)
             FROM generate_series(0, 9) bit)), '' ORDER BY i) ||
        'WHEN EXISTS { RETURN +(2 / (3 - 1)) AS v } THEN 8 ELSE 0 END AS hit'
    INTO statement FROM generate_series(1, 512) i;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(statement))
        AND (SELECT hit = 8 FROM gql.request(statement) AS q(hit numeric)),
        'the signed root shares grouped unit arithmetic without evaluating skipped divisions';
    BEGIN
        PERFORM FROM gql.request(replace(statement, '(3 - 1)', '(3 - 3)')) AS q(hit numeric);
        RAISE EXCEPTION 'a shared unary sign hid an error in its grouped operand';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    SELECT 'MATCH (n:Reading) OPTIONAL MATCH (q:Absent) RETURN CASE ' ||
        string_agg(format('WHEN FALSE AND EXISTS { MATCH (:Reading) WHERE FALSE%s RETURN 1/0 AS v } THEN 4 ',
            (SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN ' AND FALSE' ELSE ' OR FALSE' END,
                              '' ORDER BY bit) FROM generate_series(0, 8) bit)), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH (n:Reading) WHERE n.Val = 42 AND q IS NULL RETURN n AS inner_n, 1/1 AS v } ' ||
        'THEN 8 ELSE 0 END AS hit'
    INTO statement FROM generate_series(0, 511) i;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(statement))
        AND (SELECT hit = 8 FROM gql.request(statement) AS q(hit numeric)),
        'more than 512 distinct probes preserve native captures and optional misses';
    BEGIN
        PERFORM FROM gql.request(replace(statement, 'ELSE 0',
            'WHEN EXISTS { RETURN undefined_name AS v } THEN 9 ELSE 0')) AS q(hit numeric);
        RAISE EXCEPTION 'a skipped detached probe was not validated';
    EXCEPTION WHEN syntax_error_or_access_rule_violation THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
    END;
    BEGIN
        PERFORM FROM gql.request(replace(statement, '1/1 AS v', '1/0 AS v')) AS q(hit numeric);
        RAISE EXCEPTION 'a detached probe skipped the reached second column';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    DECLARE
        prefix constant text := 'RETURN CASE WHEN EXISTS { (:Absent {Val: 12345}) } THEN FALSE ';
        arm constant text := 'WHEN EXISTS {
            RETURN DISTINCT CASE WHEN %1$s = 0 THEN NULL ELSE 1/(%2$s - 2) END AS v,
            COALESCE(NULLIF(2, %1$s), 2) AS x ORDER BY v } THEN TRUE ';
        suffix constant text := 'ELSE FALSE END AS hit';
        rest text;
    BEGIN
        SELECT string_agg(format(arm, i, 2), '' ORDER BY i)
        INTO rest FROM generate_series(1, 600) AS t(i);
        ASSERT (SELECT hit FROM gql.request(prefix || format(arm, 0, 2) || rest || suffix)
            AS q(hit boolean)), 'after a map miss, the unit conditional uses its own literals and skips later errors';
        BEGIN
            PERFORM FROM gql.request(prefix || format(arm, 1, 2) || rest || suffix) AS q(hit boolean);
            RAISE EXCEPTION 'a reached unit conditional skipped its failing result';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
        END;
        ROLLBACK;
    END;
    statement := 'CASE ' ||
        (SELECT string_agg(format($gql$WHEN EXISTS {
            RETURN DISTINCT CHAR_LENGTH(LOWER('a%s')) AS a, RIGHT('A\u0000%s', 2 - %s) AS b
        } THEN TRUE $gql$, i, i, i), '' ORDER BY i)
         FROM generate_series(1, 600) AS t(i)) ||
        'ELSE FALSE END';
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN ' || statement || ' AS hit'))
        AND (SELECT hit FROM gql.request('RETURN ' || statement || ' AS hit') AS q(hit boolean)),
        'shared string projections evaluate the first match and skip later negative lengths';
    BEGIN
        PERFORM FROM gql.request('RETURN ' || replace(statement, '2 - 1) AS b', '2 - 3) AS b') || ' AS hit')
            AS q(hit boolean);
        RAISE EXCEPTION 'a reached shared string probe ignored an invalid slice length';
    EXCEPTION WHEN SQLSTATE '22011' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - substring error', detail;
    END;
    ROLLBACK;
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) WHERE ' || statement || ' RETURN TRUE AS hit')
            AS q(hit boolean))
        AND (SELECT hit FROM gql.request('MATCH (n:Reading WHERE ' || statement || ') RETURN TRUE AS hit')
             AS q(hit boolean)),
        'wide clause and inline predicates reuse probes without evaluating skipped lengths';
    statement := (SELECT string_agg(format('WHEN EXISTS { (n:Reading {Val: %s}) } THEN %s ',
                                          -i, i), '' ORDER BY i)
                  FROM generate_series(100001, 137000) AS t(i)) ||
        'WHEN EXISTS { (n:Reading {Val: 42}) } THEN n.Val ' ||
        'WHEN EXISTS { (n:Reading {Val: 42}) } THEN 1/0 ELSE 0 END';
    statement := rpad('MATCH (n:Reading) WHERE (CASE ' || statement || ') = 42 RETURN TRUE AS hit', 2097152, ' ');
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT hit FROM gql.request(statement) AS q(hit boolean)),
        'a 2 MiB varying-result predicate evaluates only the first matching THEN';
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (n:Reading WHERE CASE ' ||
        repeat('WHEN EXISTS { (n:Absent) } THEN FALSE WHEN EXISTS { (n:Absent) } THEN TRUE ', 300) ||
        'WHEN EXISTS { (n:Reading) } THEN UNKNOWN WHEN EXISTS { (n:Reading) } THEN 1/0 = 0 ' ||
        'ELSE TRUE END) RETURN TRUE AS hit') AS q(hit boolean)),
        'an indexed inline predicate selects UNKNOWN without falling through';
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) WHERE CASE ' ||
        repeat('WHEN EXISTS { (n:Absent) } THEN n IS LABELED Reading ' ||
               'WHEN EXISTS { (n:Absent) } THEN FALSE ', 300) ||
        'WHEN EXISTS { (n:Reading) } THEN n IS LABELED Reading ' ||
        'ELSE FALSE END RETURN TRUE AS hit') AS q(hit boolean)),
        'indexed dispatch does not add a combined term limit for SQL-only results';
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading)-[:LINK]->(m) WHERE (CASE ' ||
        repeat('WHEN EXISTS { (n:Absent) } THEN m WHEN EXISTS { (n:Absent) } THEN n ', 300) ||
        'WHEN EXISTS { (n:Reading) } THEN n WHEN EXISTS { RETURN 1/0 AS bad } THEN m ' ||
        'ELSE m END) = n RETURN TRUE AS hit') AS q(hit boolean)),
        'indexed reference results preserve the first matching binding and skip later probes';
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading WHERE (CASE ' ||
        repeat('WHEN EXISTS { (n:Absent) } THEN n WHEN EXISTS { (n:Absent) } THEN NULL ', 300) ||
        'WHEN EXISTS { (n:Reading) } THEN NULL WHEN EXISTS { RETURN 1/0 AS bad } THEN n ' ||
        'ELSE n END) IS NULL) RETURN TRUE AS hit') AS q(hit boolean)),
        'indexed inline reference predicates distinguish a selected NULL from a miss';
    statement := 'MATCH (n:Reading) WHERE (CASE ' ||
        'WHEN EXISTS { (:Absent {active: FALSE}) } THEN n ' ||
        'WHEN EXISTS { (:Absent {active: TRUE}) } THEN NULL ELSE CASE WHEN COALESCE(' ||
        repeat('NULLIF(EXISTS { MATCH (:Reading) RETURN COUNT(*) AS witness },TRUE),', 30000) ||
        'TRUE) THEN n END END) IS NOT NULL RETURN TRUE AS hit';
    -- §16.3 SR25. THEN n puts n in the working record of the whole
    -- condition. Each anonymous MATCH in the tail lacks that field.
    -- The Boolean-only control below has no reference to n.
    ASSERT pg_temp.check_child_match_flags(rpad(statement,2097152,' '),30000,0,'NULLIF(EXISTS { MATCH ')
        AND (SELECT ARRAY(SELECT hit FROM gql.request(rpad(statement, 2097152, ' ')) AS q(hit boolean))) = ARRAY[true],
        'typed indexed dispatch compiles a Boolean tail without changing the selected identity';
    ASSERT NOT EXISTS (SELECT FROM gql.request(replace(replace(statement, '(:Absent {active: TRUE})',
        '(:Reading {active: TRUE})'), 'TRUE) THEN n END END)', 'EXISTS { RETURN 1/0 AS bad }) THEN n END END)'))
        AS q(hit boolean)),
        'a selected NULL identity skips a failing Boolean tail';
    statement := rpad('MATCH (n:Reading) WHERE CASE ' ||
        'WHEN EXISTS { (:Absent {active: FALSE}) } THEN FALSE ' ||
        'WHEN EXISTS { (:Absent {active: TRUE}) } THEN FALSE ELSE COALESCE(' ||
        repeat('NULLIF(EXISTS { MATCH (:Reading) RETURN COUNT(*) AS witness },TRUE),', 30000) ||
        'TRUE) END RETURN TRUE AS hit', 2097152, ' ');
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT ARRAY(SELECT hit FROM gql.request(statement) AS q(hit boolean))) = ARRAY[true],
        'a shared run with identical results still compiles independent probes in ELSE';
    statement := rpad(replace(replace(rtrim(statement), 'MATCH (n:Reading) WHERE CASE',
        'MATCH (n:Reading {active: CASE'), 'END RETURN TRUE AS hit', 'END}) RETURN TRUE AS hit'), 2097152, ' ');
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)) = ARRAY['GA04@1']
        AND (SELECT ARRAY(SELECT hit FROM gql.request(statement) AS q(hit boolean))) = ARRAY[true],
        'typed map equality preserves the compiled fallback of a shared run';
    statement := 'MATCH (n:Reading)-[:LINK]->(m) WHERE (CASE ' ||
        (SELECT string_agg(format('WHEN EXISTS { (n:Reading {Val: %s}) } THEN %s ', -i,
                    CASE WHEN i % 2 = 0 THEN 'CASE WHEN n <> m THEN NULLIF(m,n) ELSE n END'
                         ELSE 'CASE $expected WHEN m THEN m ELSE COALESCE($missing,n) END' END),
                '' ORDER BY i) FROM generate_series(100001, 120000) AS t(i)) ||
        'WHEN EXISTS { (n:Reading {Val: 42}) } THEN CASE $expected WHEN m THEN m ELSE COALESCE($missing,n) END ' ||
        'WHEN EXISTS { RETURN 1/0 AS bad } THEN m ELSE m END) = $expected RETURN TRUE AS hit';
    ASSERT octet_length(statement) <= 2097152;
    ASSERT (SELECT hit FROM gql.request(rpad(statement, 2097152, ' '), ARRAY[
            ROW('expected', gql.pack_node_reference(g, first_node))::gql.parameter,
            ROW('missing', gql.pack_null_parameter('gql.node_reference'))::gql.parameter
        ]) AS q(hit boolean)), 'indexed dispatch compares the selected computed reference at 2 MiB';
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading WHERE (CASE ' ||
        repeat('WHEN EXISTS { (n:Absent) } THEN COALESCE(NULL,n) ' ||
               'WHEN EXISTS { (n:Absent) } THEN NULLIF(n,n) ', 300) ||
        'WHEN EXISTS { (n:Reading) } THEN NULLIF(n,n) ELSE n END) IS NULL) RETURN TRUE AS hit')
        AS q(hit boolean)), 'a computed NULL reference does not advance to ELSE';
    FOREACH statement IN ARRAY ARRAY['', repeat('WHEN EXISTS { (n:Reading) } THEN n ', 600)] LOOP
        BEGIN
            PERFORM FROM gql.request('MATCH (n:Absent) WHERE (CASE ' || statement ||
                'WHEN EXISTS { (n:Reading) } THEN no_such_binding ELSE n END) IS NULL RETURN TRUE AS hit')
                AS q(hit boolean);
            RAISE EXCEPTION 'a skipped element result accepted an undefined binding';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM = 'undefined GQL variable "no_such_binding"'
                AND detail = 'Status: error: syntax error or access rule violation', SQLERRM;
        END;
    END LOOP;
    ASSERT (SELECT hit IS NULL FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        (SELECT string_agg(format('WHEN EXISTS { (n:Reading {Val: %s, zero: 0})-[:LINK {cost: 0}]->() } THEN FALSE ',
                                  -i), '' ORDER BY i) FROM generate_series(1, 600) AS t(i)) ||
        'WHEN EXISTS { (n:Reading {Val: 42, zero: 0})-[:LINK {cost: 0}]->() } THEN UNKNOWN ' ||
        'WHEN EXISTS { RETURN 1/0 AS bad } THEN TRUE ELSE FALSE END AS hit') AS q(hit boolean)),
        'shared property maps select the reached node and edge operands without losing correlation';
    SELECT 'MATCH (n:Reading) RETURN CASE ' ||
        string_agg(format('WHEN EXISTS { MATCH (q:Reading {Val: (q.Val * 2 %s)})' ||
            '-[e:LINK {cost: (e.cost + 1 %s)}]->() RETURN q } THEN 4 ', ops.lhs, ops.rhs), '' ORDER BY i) ||
        'WHEN EXISTS { MATCH (q:Reading {Val: (q.Val / (2 - 1))})' ||
        '-[e:LINK {cost: (e.cost * 1)}]->() RETURN q } THEN 8 ELSE 0 END AS total'
    INTO statement FROM generate_series(1, 512) i
    CROSS JOIN LATERAL (
        SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '+ 0' ELSE '/ 1' END, ' ' ORDER BY bit),
               string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN '/ 1' ELSE '+ 0' END, ' ' ORDER BY bit)
        FROM generate_series(0, 9) bit
    ) ops(lhs, rhs);
    ASSERT pg_temp.check_child_match_flags(statement,513)
        AND (SELECT total = 8 FROM gql.request(statement) AS q(total numeric)),
        'different arithmetic trees in node and edge maps can share a plan';
    ASSERT (SELECT total = 0 FROM gql.request(replace(statement, 'q.Val / (2 - 1)', 'q.Val / (3 - 1)'))
        AS q(total numeric)), 'changing only the reached node map value removes the match';
    ASSERT (SELECT total = 0 FROM gql.request(replace(statement, 'e.cost * 1', 'e.cost + 1'))
        AS q(total numeric)), 'changing only the reached edge map value removes the match';
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN EXISTS { (n), (:Absent) } THEN FALSE ' ||
               'WHEN EXISTS { MATCH (n) MATCH (n)-[:Absent]->(m) RETURN * } THEN FALSE ', 512) ||
        'WHEN EXISTS { MATCH (n) MATCH (n)-[:LINK]->(m) RETURN * } THEN TRUE ELSE FALSE END AS hit')
        AS q(hit boolean)), 'shared multi-pattern and chained probes preserve inherited bindings and RETURN star';
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN EXISTS { MATCH (n)-[:Absent]->(m) RETURN * ORDER BY m } THEN FALSE ', 512) ||
        'WHEN EXISTS { MATCH (n)-[:LINK]->(m) RETURN m AS chosen ORDER BY chosen } THEN TRUE ELSE FALSE END AS hit')
        AS q(hit boolean)), 'shared ordered probes resolve terminal keys from the returned bindings';
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN EXISTS { MATCH (n)-[:Absent]->() WHERE EXISTS { RETURN 1/0 AS bad } RETURN n AS inner_n } THEN FALSE ', 512) ||
        'WHEN EXISTS { RETURN CASE ' ||
        repeat('WHEN EXISTS { (n:Absent) } THEN 0 ', 512) ||
        'WHEN EXISTS { (n:Reading) } THEN 1 ELSE 1/0 END AS witness } THEN TRUE ELSE FALSE END AS hit')
        AS q(hit boolean)), 'nested dispatch keeps its own occurrence key and preserves short-circuiting';
    ASSERT (SELECT hit IS NULL FROM gql.request('RETURN CASE ' ||
        repeat('WHEN EXISTS { (:Absent) } THEN FALSE WHEN EXISTS { (:OtherAbsent) } THEN TRUE ', 256) ||
        'WHEN EXISTS { (:Reading) } THEN UNKNOWN ' ||
        'WHEN EXISTS { (:Reading) } THEN EXISTS { RETURN 1/0 AS bad } ELSE TRUE END AS hit')
        AS q(hit boolean)), 'indexed label dispatch distinguishes selected UNKNOWN from a miss';
    ASSERT (SELECT (chosen).id = second_node FROM gql.request('MATCH (n:Reading)-[:LINK]->(m) RETURN CASE ' ||
        repeat('WHEN EXISTS { (:Absent) } THEN n WHEN EXISTS { (:OtherAbsent) } THEN m ', 256) ||
        'WHEN EXISTS { (:Reading) } THEN m ELSE n END AS chosen') AS q(chosen gql.typed_node_value)),
        'the first matching label selects the corresponding element ordinal';
    ASSERT (SELECT (chosen).id = second_node
            AND val = gql.pack_property_scalar('-0'::float8)
            AND matched AND branch = 2
        FROM gql.request('MATCH (n:Reading)-[:LINK]->(m) ' ||
            'ORDER BY (CASE ' || repeat('WHEN EXISTS { (:Absent) } THEN n ', 512) ||
            'WHEN EXISTS { (:Reading) } THEN m ELSE n END).Val ' ||
            'RETURN ' ||
            'CASE ' || repeat('WHEN NOT EXISTS { (n:Reading) } THEN n WHEN EXISTS { (n:Absent) } THEN COALESCE(NULL, m) ', 260) ||
            'WHEN EXISTS { (n:Reading) } THEN NULLIF(m, n) ELSE n END AS chosen, ' ||
            '(CASE ' || repeat('WHEN EXISTS { (:Absent) } THEN n ', 512) ||
            'WHEN EXISTS { (:Reading) } THEN m ELSE n END).Val AS val, ' ||
            '(CASE ' || repeat('WHEN EXISTS { (:Absent) } THEN n ', 512) ||
            'WHEN EXISTS { (:Reading) } THEN m ELSE n END) = m AS matched, ' ||
            'CASE CASE ' || repeat('WHEN EXISTS { (:Absent) } THEN n ', 512) ||
            'WHEN EXISTS { (:Reading) } THEN m ELSE n END WHEN n THEN 1 WHEN m THEN 2 ELSE 0 END AS branch ' ||
            'ORDER BY val')
        AS q(chosen gql.typed_node_value, val gql.property_scalar, matched boolean, branch numeric)),
        'wide element conditionals with EXISTS runs compose across projections, properties, comparisons, simple CASE, and ORDER BY';
    ASSERT (SELECT tally = 1 FROM gql.request('MATCH (n:Reading)-[:LINK]->(m) RETURN ' ||
        'COUNT(CASE ' || repeat('WHEN n = m THEN NULL ', 512) ||
        'WHEN n <> m THEN m ELSE n END) AS tally') AS q(tally bigint)),
        'wide element conditionals in COUNT preserve non-null element identities';
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        (SELECT string_agg(format('WHEN EXISTS { (n:Reading WHERE n.phrase = ''x'' || ''%s'') } THEN FALSE ', i),
                           '' ORDER BY i) FROM generate_series(1, 520) AS t(i)) ||
        'WHEN EXISTS { (n:Reading WHERE n.phrase = ' || repeat('''a'' || ', 520) || '''b'') } THEN FALSE ' ||
        'ELSE EXISTS { MATCH (m:Reading) ORDER BY m.Val RETURN m } END AS hit') AS q(hit boolean)),
        'folded literal concatenations in shared EXISTS probes and initial-page ORDER BY probes preserve correlation';
    ASSERT (SELECT hit FROM gql.request('RETURN NULLIF(CASE ' ||
        repeat('WHEN EXISTS { (:Absent) } THEN FALSE ', 512) ||
        'WHEN EXISTS { (:Reading) } THEN TRUE ELSE FALSE END, FALSE) AS hit') AS q(hit boolean)),
        'stable label runs retain ordinary SQL evaluation inside NULLIF';
    ASSERT (SELECT hit IS NULL FROM gql.request('MATCH (n:Reading) RETURN CASE ' ||
        repeat('WHEN EXISTS { RETURN n.active AS probe OFFSET 1 } THEN FALSE ' ||
               'WHEN EXISTS { RETURN 1 AS probe OFFSET 1 } THEN TRUE ', 256) ||
        'WHEN EXISTS { (:Absent) } THEN FALSE ' ||
        'WHEN EXISTS { RETURN n.active AS probe } THEN UNKNOWN ' ||
        'WHEN EXISTS { RETURN 1/0 AS bad } THEN FALSE ' ||
        'ELSE TRUE END AS hit') AS q(hit boolean)),
        'mixed unit and pattern plans retain correlation and select only the first result';
    ASSERT (SELECT count(*) = 2 AND bool_and(hit) FROM gql.request('MATCH (n) RETURN CASE ' ||
        repeat('WHEN EXISTS { RETURN SUM(CAST(NULL AS INTEGER)) AS probe } THEN TRUE ', 512) ||
        'ELSE FALSE END AS hit') AS q(hit boolean)),
        'the first reached unit procedure warns once on each outer row';
    ASSERT (SELECT hit FROM gql.request('RETURN CASE ' ||
        repeat('WHEN 1 < 1 THEN FALSE ', 512) ||
        repeat('WHEN EXISTS { RETURN SUM(CAST(NULL AS INTEGER)) AS probe OFFSET 1 } THEN FALSE ' ||
               'WHEN EXISTS { (:Absent) } THEN FALSE ', 3) ||
        'ELSE TRUE END AS hit') AS q(hit boolean)),
        'three identical misses still execute and warn three times';
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Absent) RETURN CASE ' ||
            repeat('WHEN EXISTS { RETURN 1 AS probe } THEN FALSE ', 512) ||
            'WHEN EXISTS { RETURN missing AS bad } THEN TRUE ' ||
            'ELSE TRUE END AS hit') AS q(hit boolean);
        RAISE EXCEPTION 'a distinct plan in a shared run escaped static annotation';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Reading) RETURN CASE n.active WHEN ' ||
            repeat('FALSE, IS NULL,', 512) || 'n.Val THEN n END AS chosen') AS q(chosen gql.typed_node_value);
        RAISE EXCEPTION 'a reached late comparand of a compiled WHEN was not evaluated';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Absent) RETURN COALESCE(TRUE,' ||
            repeat('NULL,', 1024) || 'EXISTS { RETURN missing AS missing }) AS hit') AS q(hit boolean);
        RAISE EXCEPTION 'a redundant NULL arm hid a static nested procedure error';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Absent) RETURN CASE TRUE WHEN TRUE,' ||
            repeat('FALSE,', 1024) || '''wrong'' THEN TRUE ELSE FALSE END AS hit') AS q(hit boolean);
        RAISE EXCEPTION 'a wide projection escaped static comparison checks on empty input';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Absent) WHERE CASE TRUE WHEN TRUE,' ||
            repeat('FALSE,', 512) || '''wrong'' THEN TRUE ELSE FALSE END RETURN TRUE AS hit')
            AS q(hit boolean);
        RAISE EXCEPTION 'a late simple CASE alternative escaped static type checking';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
    END;
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Absent) WHERE CASE WHEN TRUE THEN TRUE ' ||
            repeat('WHEN FALSE THEN TRUE ', 512) || 'ELSE ''bad'' END RETURN TRUE AS hit') AS q(hit boolean);
        RAISE EXCEPTION 'a long conditional hid an incompatible result type';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
    END;
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Reading) WHERE ' ||
            repeat('n.active AND ', 512) ||
            'COALESCE(n.missing,n.Val,n.active) IS TRUE RETURN TRUE AS hit') AS q(hit boolean);
        RAISE EXCEPTION 'a reached non-Boolean conditional result was accepted';
    EXCEPTION WHEN SQLSTATE '22G03' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - invalid value type', detail;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Reading) WHERE ' ||
            repeat($gql$LEFT(n.val,2) = 'a\u0000' AND $gql$, 512) ||
            '(LEFT(n.missing,n.val)) IS NULL RETURN TRUE AS hit') AS q(hit boolean);
        RAISE EXCEPTION 'a NULL slice source hid an invalid length type';
    EXCEPTION WHEN SQLSTATE '22G03' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - invalid value type', detail;
    END;
    ROLLBACK;
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) WHERE ' ||
        repeat($gql$n.val || 'e' || '\u0301' = 'a\u0000b\u00E9' AND $gql$, 512) ||
        $gql$(n.val || 'x' || n.missing) IS NULL RETURN TRUE AS hit$gql$) AS q(hit boolean)),
        'compiled concatenation normalizes seams and checks the shared NULL guard';
    FOR statement IN
        SELECT 'MATCH (n:Reading) RETURN ' || prefix || operand || suffix || ' AS hit'
        FROM (VALUES ('', ''), ('CASE ' || repeat('WHEN FALSE THEN FALSE ', 520) || 'ELSE ', ' END'))
            AS width(prefix, suffix)
        CROSS JOIN (VALUES ('(LEFT(n.Val, n.missing)) IS NULL'),
                           ('(RIGHT(n.Val, 1/0)) IS NULL'),
                           ('(n.Val || n.missing) IS NULL'),
                           ('(n.missing || n.Val) IS NULL')) AS operands(operand)
    LOOP
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement))
            = ARRAY['GA04@1'],statement;
        BEGIN
            PERFORM FROM gql.request(statement) AS q(hit boolean);
            RAISE EXCEPTION 'a request suppressed a dynamic string type error: %', statement;
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid value type', detail;
        END;
        ROLLBACK;
    END LOOP;
    ASSERT (SELECT hit FROM gql.request('MATCH (n:Reading) WHERE ' ||
        repeat('n.val || $suffix <> n.phrase AND ', 9000) || 'n.active RETURN TRUE AS hit',
        ARRAY[ROW('suffix', gql.pack_property_scalar(
            convert_to(repeat(chr(30028), 131069), 'UTF8')))::gql.parameter]) AS q(hit boolean)),
        'compiled concatenation shares a long parameter and its normalized result';
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Reading) WHERE ' ||
            repeat($gql$n.val || 'x' = 'a\u0000bx' AND $gql$, 512) ||
            $gql$((n.Val || 'x') || n.missing) IS NULL RETURN TRUE AS hit$gql$) AS q(hit boolean);
        RAISE EXCEPTION 'a null primary hid an error in a parenthesized concatenation';
    EXCEPTION WHEN SQLSTATE '22G03' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - invalid value type', detail;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Reading) WHERE ' ||
            repeat('n.Val >= 42 AND ', 512) || 'n.active = 42 RETURN TRUE AS hit') AS q(hit boolean);
        RAISE EXCEPTION 'a reached comparison accepted an incomparable numeric literal';
    EXCEPTION WHEN SQLSTATE '22G04' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - values not comparable', detail;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Reading)-[:LINK]->(m) WHERE ' ||
            repeat('n.active = TRUE AND n.explicit_null IS NULL AND ', 512) ||
            'n.Val = m.active RETURN TRUE AS hit') AS q(hit boolean);
        RAISE EXCEPTION 'a reached property comparison accepted incomparable values';
    EXCEPTION WHEN SQLSTATE '22G04' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - values not comparable', detail;
    END;
    ROLLBACK;
    ASSERT (SELECT hit FROM gql.request(
        'MATCH (n:Reading)-[:LINK]->(m) WHERE (' ||
        repeat('n.missing AND n.active OR ', 512) ||
        'm.active) IS NOT FALSE AND (n.active OR n.Val) RETURN TRUE AS hit')
        AS q(hit boolean)), 'unknown survives mixed operators and unused arms do not raise type errors';
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Reading) WHERE ' || repeat('n.active AND ', 512)
            || 'n.Val RETURN TRUE AS hit') AS q(hit boolean);
        RAISE EXCEPTION 'a reached Boolean property chain accepted a non-Boolean value';
    EXCEPTION WHEN SQLSTATE '22G03' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - invalid value type', detail;
    END;
    ROLLBACK;
    ASSERT (SELECT hit FROM gql.request(format(
        'RETURN EXISTS { (:%sReading) } AS hit', repeat('Reading&!Reading|', 10000)))
        AS q(hit boolean)), 'a large mixed filter reaches its last alternative without expanding into SQL';
    ASSERT (SELECT link_hit AND NOT hidden_hit FROM gql.request(format(
        'RETURN EXISTS { ()-[:%1$sLINK]->() } AS link_hit,
                EXISTS { ()-[:%1$sABSENT]->() } AS hidden_hit', repeat('LINK&!LINK|', 512)))
        AS q(link_hit boolean, hidden_hit boolean)), 'mixed edge programs preserve both outcomes';
    ASSERT (SELECT hit IS NULL FROM gql.request(format(
        'OPTIONAL MATCH (n:Absent) RETURN n IS LABELED %s%% AS hit', repeat('%&!%|', 512)))
        AS q(hit boolean)), 'a wide wildcard-only test on an optional miss remains NULL';
    statement := format('MATCH (n:%sReading) RETURN TRUE AS hit', repeat('Reading & ', 16));
    ASSERT (SELECT hit FROM gql.request(statement) AS q(hit boolean)),
        'a long positive conjunction still supports containment matching';
    BEGIN
        PERFORM FROM gql.query(g, statement) AS q(hit boolean);
        RAISE EXCEPTION 'a direct query no longer applies its original label term limit';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    statement := format('MATCH (n:(%s | Reading | %%)) RETURN TRUE AS hit', label_alternatives);
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(statement)
                 ORDER BY character_position,feature_id)
        = ARRAY['GA04@1', 'G074@' || strpos(statement,'%')],
        'long named filters retain both heading and wildcard feature positions';
    statement := '/*' || repeat('x', 4093) || chr(128640) || '表*/ MATCH (:'
        || repeat('%|', 8191) || '%) RETURN TRUE AS hit;';
    ASSERT (SELECT array_agg(character_position ORDER BY character_position)
        = ARRAY(SELECT strpos(statement, '%') + 2 * i FROM generate_series(0, 8191) AS i)
        FROM gql.flag(statement) WHERE feature_id = 'G074'),
        'dense flags count characters, even when a multibyte character crosses a checkpoint';
    FOREACH statement IN ARRAY ARRAY[
        'MATCH (n) ORDER BY n.weight LIMIT 0 RETURN n.weight AS p',
        'MATCH (n) RETURN n.weight AS p ORDER BY p DESC LIMIT 0',
        'MATCH (n) RETURN DISTINCT n.weight AS p LIMIT 0',
        'MATCH (n) RETURN DISTINCT n, n.weight AS p ORDER BY n LIMIT 0',
        'MATCH (n) RETURN COUNT(DISTINCT n.weight) AS p GROUP BY () LIMIT 0',
        'MATCH (n) RETURN MAX(DISTINCT n.weight) AS p GROUP BY () LIMIT 0'
    ] LOOP
        statement := format('RETURN EXISTS { %s } AS hit', statement);
        BEGIN
            PERFORM FROM gql.request(statement) AS q(hit boolean);
            RAISE EXCEPTION 'a request accepted incomparable framed result values: %', statement;
        EXCEPTION WHEN SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - values not comparable', detail || ': ' || statement;
        END;
        ROLLBACK;
    END LOOP;
    ASSERT (SELECT hits = 1 FROM gql.request(
        'MATCH (n) RETURN COUNT(DISTINCT n.metric) AS hits GROUP BY ()') AS q(hits bigint)),
        'request DISTINCT uses numeric equality across INTEGER and FLOAT frames';
    ASSERT ARRAY(SELECT (image).id FROM gql.request(
                'MATCH (n) RETURN n AS image GROUP BY n ORDER BY image DESC')
                AS q(image gql.typed_node_value)) = ARRAY[second_node, first_node]
        AND (SELECT (image).id = link AND c = 1 FROM gql.request(
                'MATCH ()-[e:LINK]->() RETURN e AS image, COUNT(*) AS c GROUP BY e ORDER BY image')
                AS q(image gql.typed_edge_value, c bigint))
        AND (SELECT count(*) = 1 AND max(c) = 2 FROM gql.request(
                'MATCH (n) RETURN n.metric AS m, n.metric + 1 AS m1, COUNT(*) AS c GROUP BY n.metric ORDER BY m1')
                AS q(m gql.property_scalar, m1 gql.property_scalar, c bigint))
        AND (SELECT count(*) = 1 AND max(c) = 2 FROM gql.request(
                'MATCH (n) RETURN COUNT(*) AS c GROUP BY n.metric ORDER BY n.metric + 1')
                AS q(c bigint))
        AND ARRAY(SELECT COALESCE((gql.unpack_numeric_scalar(v)).exact,
                                  (gql.unpack_numeric_scalar(v)).approximate::numeric)
                  FROM gql.request(
                      'MATCH (n) RETURN COALESCE(n.val, n.phrase) AS s, n.Val + 1 AS v GROUP BY n ORDER BY v')
                      AS q(s gql.property_scalar, v gql.property_scalar)) = ARRAY[1::numeric, 43::numeric]
        AND ARRAY(SELECT COALESCE((gql.unpack_numeric_scalar(v)).exact,
                                  (gql.unpack_numeric_scalar(v)).approximate::numeric)
                  FROM gql.request(
                      'MATCH (n) RETURN n.Val + 2 AS v GROUP BY n ORDER BY n DESC')
                      AS q(v gql.property_scalar)) = ARRAY[2::numeric, 44::numeric]
        AND ARRAY(SELECT COALESCE((gql.unpack_numeric_scalar(v)).exact,
                                  (gql.unpack_numeric_scalar(v)).approximate::numeric)
                  FROM gql.request(
                      'MATCH (n) RETURN n.Val + 2 AS v GROUP BY n ORDER BY n.Val')
                      AS q(v gql.property_scalar)) = ARRAY[2::numeric, 44::numeric]
        AND ARRAY(SELECT COALESCE((gql.unpack_numeric_scalar(v)).exact,
                                  (gql.unpack_numeric_scalar(v)).approximate::numeric)
                  FROM gql.request(
                      'MATCH (n) RETURN n.Val + 2 AS v GROUP BY n ORDER BY n.Val + 1')
                      AS q(v gql.property_scalar)) = ARRAY[2::numeric, 44::numeric],
        'gql.request supports GROUP BY and ORDER BY over typed elements, open properties, and compound open scalars';
    BEGIN
        PERFORM FROM gql.request(
            'MATCH (n), (m) RETURN COUNT(*) AS c GROUP BY n ORDER BY m.Val + 1')
            AS q(c bigint);
        RAISE EXCEPTION 'expected grouping_error for ungrouped ORDER BY compound expression';
    EXCEPTION WHEN grouping_error THEN NULL;
    END;
    RESET SESSION AUTHORIZATION;

    REVOKE SELECT ON typed_open.nodes FROM gql_typed_reader;
    SET LOCAL ROLE gql_typed_reader;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n) RETURN n.val') AS q(p gql.property_scalar);
        RAISE EXCEPTION 'a reader without SELECT read a typed property';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    RESET ROLE;

    FOREACH statement IN ARRAY ARRAY[
        $sql$UPDATE typed_open.nodes SET labels = ARRAY[U&'Read\202Eing']$sql$,
        $sql$UPDATE typed_open.edges SET label = U&'LI\202ENK'$sql$,
        'UPDATE typed_open.nodes SET labels = ARRAY[repeat(chr(128640), 128)]',
        'UPDATE typed_open.edges SET label = repeat(chr(128640), 128)'
    ] LOOP
        BEGIN
            EXECUTE statement;
            RAISE EXCEPTION 'a typed graph accepted an invalid label: %', statement;
        EXCEPTION WHEN check_violation THEN NULL;
        END;
    END LOOP;
    UPDATE typed_open.nodes SET labels = ARRAY[long_label] WHERE id = first_node;
    UPDATE typed_open.edges SET label = long_label WHERE id = link;
    ASSERT (SELECT (a).labels = ARRAY[long_label] AND (e).label = long_label
            FROM gql.query(g, format('MATCH (a:`%1$s`)-[e:`%1$s`]->() RETURN a, e', long_label))
                AS q(a gql.typed_node_value, e gql.typed_edge_value)),
        'typed graphs accept 127-character supplementary labels on both kinds of element';

    DECLARE
        at_limit gql.property_map;
        above_limit gql.property_map;
    BEGIN
        SELECT gql.pack_property_map(array_agg('p' || i) FILTER (WHERE i <= 65536),
                                     array_fill(gql.pack_property_scalar(TRUE), ARRAY[65536])),
               gql.pack_property_map(array_agg('p' || i ORDER BY i),
                                     array_fill(gql.pack_property_scalar(TRUE), ARRAY[65536]) ||
                                     ARRAY[NULL]::gql.property_scalar[])
            INTO at_limit, above_limit
            FROM generate_series(1, 65537) AS s(i);
        UPDATE typed_open.nodes SET properties = at_limit WHERE id = first_node;
        UPDATE typed_open.edges SET properties = at_limit WHERE id = link;
        ASSERT (SELECT n.truth AND e.truth FROM gql.query(g,
            'MATCH (a)-[r]->() RETURN a.p65536, r.p65536') AS q(a gql.property_scalar, r gql.property_scalar),
            LATERAL gql.unpack_property_scalar(a) n, LATERAL gql.unpack_property_scalar(r) e);
        BEGIN
            UPDATE typed_open.nodes SET properties = above_limit WHERE id = first_node;
            RAISE EXCEPTION 'a node did not count its 65537th property with a NULL value';
        EXCEPTION WHEN check_violation THEN NULL;
        END;
        BEGIN
            UPDATE typed_open.edges SET properties = above_limit WHERE id = link;
            RAISE EXCEPTION 'an edge did not count its 65537th property with a NULL value';
        EXCEPTION WHEN check_violation THEN NULL;
        END;
    END;

    PERFORM gql.execute_ddl('DROP GRAPH typed_open DROP GRAPH legacy_closed DROP GRAPH legacy_sql');
    REVOKE USAGE ON SCHEMA gql FROM gql_typed_reader;
    ALTER ROLE gql_typed_reader RESET pg_gql.home_graph;
END $$;
DROP FUNCTION pg_temp.check_child_match_flags(text,integer,integer,text);
DO $$
DECLARE
    g constant text := 'orientation_graph';
    left_id gql.graphid;
    right_id gql.graphid;
    undirected_id gql.graphid;
    loop_id gql.graphid;
    directed_id gql.graphid;
BEGIN
    PERFORM set_config('pg_gql.typed_open_graphs', 'on', true);
    PERFORM gql.execute_ddl('CREATE GRAPH orientation_graph ANY');
    INSERT INTO orientation_graph._ids (kind) VALUES ('n') RETURNING id INTO left_id;
    INSERT INTO orientation_graph._ids (kind) VALUES ('n') RETURNING id INTO right_id;
    INSERT INTO orientation_graph.nodes (id, labels)
        VALUES (left_id, ARRAY['Left']), (right_id, ARRAY['Right']);
    INSERT INTO orientation_graph._ids (kind) VALUES ('e') RETURNING id INTO undirected_id;
    INSERT INTO orientation_graph._ids (kind) VALUES ('e') RETURNING id INTO loop_id;
    INSERT INTO orientation_graph._ids (kind) VALUES ('e') RETURNING id INTO directed_id;
    INSERT INTO orientation_graph.edges (id, source, target, label, directed)
        VALUES (undirected_id, left_id, right_id, 'Link', false),
               (loop_id, left_id, left_id, 'Link', false),
               (directed_id, left_id, right_id, 'Link', DEFAULT);

    ASSERT (SELECT n = 1 FROM gql.query(g,
        'MATCH ()-[:Link]->() RETURN COUNT(*) AS n GROUP BY ()') AS t(n bigint));
    ASSERT (SELECT n = 1 FROM gql.query(g,
        'MATCH ()<-[:Link]-() RETURN COUNT(*) AS n GROUP BY ()') AS t(n bigint));
    ASSERT (SELECT n = 2 FROM gql.query(g,
        'MATCH ()<-[:Link]->() RETURN COUNT(*) AS n GROUP BY ()') AS t(n bigint));
    ASSERT (SELECT n = 2 FROM gql.query(g,
        'MATCH ()<->() RETURN COUNT(*) AS n GROUP BY ()') AS t(n bigint));
    ASSERT (SELECT count(*) = 5 AND count(*) FILTER (WHERE NOT (e).directed) = 3
            FROM gql.query(g, 'MATCH ()-[e:Link]-() RETURN e') AS t(e gql.typed_edge_value)),
        'the two orientations of each non-loop are matched; a loop is matched once';
    ASSERT (SELECT count(*) = 2 AND bool_and(((p).nodes[1]).id = right_id
                AND ((p).nodes[2]).id = left_id AND (e).source = left_id AND (e).target = right_id
                AND ((p).edges[1]).directed = (e).directed)
            FROM gql.query(g,
                'MATCH p = (:`Right`)-[e:Link]-(:`Left`) RETURN p, MAX(e) AS e')
                AS t(p gql.typed_path_value, e gql.typed_edge_value)),
        'snapshots retain the stored endpoints and orientation, independently of traversal order';
    ASSERT (SELECT count(*) = 1 AND bool_and((e).directed)
            FROM gql.query(g, 'MATCH (a:`Left`)-[e]-(b:`Right`) ORDER BY e
                              MATCH (a)-[e]->(b) RETURN e') AS t(e gql.typed_edge_value)),
        'a later directed match rechecks orientation of a reused edge after paging';
    ASSERT (SELECT NOT has_directed AND has_link FROM gql.query(g,
        'MATCH (a:`Right`) RETURN EXISTS { (a)-[:Link]->() } AS has_directed,
                              EXISTS { MATCH (a)-[:Link]-() RETURN 1 AS one } AS has_link')
        AS t(has_directed boolean, has_link boolean));
    ASSERT (SELECT (e).id IS NULL FROM gql.query(g,
        'MATCH (a:`Right`) OPTIONAL MATCH (a)-[e:Link]->() RETURN e') AS t(e gql.typed_edge_value));
    ASSERT (SELECT n = 3 FROM gql.query(NULL,
        'SELECT COUNT(*) AS n FROM /orientation_graph
         MATCH ()-[e WHERE NOT EXISTS { SELECT 1 AS one FROM CURRENT_GRAPH MATCH ()-[e]->() }]-()')
        AS t(n bigint)), 'explicit and inherited graph selection retain orientation';

    ASSERT (SELECT count(*) = 1 AND bool_and(edge_ids = ARRAY[directed_id])
            FROM gql.walk(g, left_id, 1) WHERE depth = 1);
    PERFORM gql.compact(g);
    ASSERT (SELECT count(*) = 1 AND bool_and(edge_ids = ARRAY[directed_id])
            FROM gql.walk(g, left_id, 1) WHERE depth = 1),
        'the directed SQL walk excludes undirected edges even with compacted adjacency';
    UPDATE orientation_graph.edges SET directed = false WHERE id = directed_id;
    ASSERT NOT EXISTS (SELECT FROM gql.walk(g, left_id, 1) WHERE depth = 1),
        'compacted adjacency always rechecks the visible edge orientation';
    UPDATE orientation_graph.edges SET directed = true WHERE id = directed_id;
    GRANT USAGE ON SCHEMA gql, orientation_graph TO gql_typed_reader;
    GRANT SELECT ON orientation_graph._graph, orientation_graph.nodes, orientation_graph.edges TO gql_typed_reader;
    ALTER TABLE orientation_graph.edges ENABLE ROW LEVEL SECURITY;
    CREATE POLICY visible_undirected ON orientation_graph.edges TO gql_typed_reader USING (NOT directed);
    SET LOCAL ROLE gql_typed_reader;
    ASSERT (SELECT count(*) = 3 AND bool_and(NOT (e).directed)
            FROM gql.query(g, 'MATCH ()-[e:Link]-() RETURN e') AS t(e gql.typed_edge_value));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, 'MATCH ()-[e:Link]->() RETURN e') AS t(e gql.typed_edge_value));
    ASSERT NOT EXISTS (SELECT FROM gql.walk(g, left_id, 1) WHERE depth = 1);
    RESET ROLE;
    PERFORM gql.execute_ddl('DROP GRAPH orientation_graph');
    REVOKE USAGE ON SCHEMA gql FROM gql_typed_reader;

    PERFORM gql._create_graph_storage('old_typed', 'old_typed', 'native-typed-v1');
    INSERT INTO old_typed._ids (kind) VALUES ('n') RETURNING id INTO left_id;
    INSERT INTO old_typed.nodes (id) VALUES (left_id);
    INSERT INTO old_typed._ids (kind) VALUES ('e') RETURNING id INTO directed_id;
    INSERT INTO old_typed.edges (id, source, target, label) VALUES (directed_id, left_id, left_id, 'Link');
    ASSERT (SELECT (e).directed FROM gql.query('old_typed', 'MATCH ()-[e]->() RETURN e')
            AS t(e gql.typed_edge_value)), 'an edge in the previous layout remains directed';
    PERFORM gql.execute_ddl('DROP GRAPH old_typed');
END $$;
SET statement_timeout = '10s';
DO $$
DECLARE
    g text;
    pattern constant text := '(a:Anchor)-[e:Choice]-(b)' ||
        repeat('-[:Step]->()', 64) || '-[:Step&!Absent]->(z), (i:Independent)';
    revisit constant text := '(a:Anchor)-[:Choice]-(b)' ||
        repeat('-[:Step]->()', 64) || '-[r:Revisit]->';
    shared constant text := '(a:Anchor)-[e:Choice]-(b)' || repeat('-[:Step]->()', 64);
    directed constant text := '(a:Anchor)-[e:Choice]->(b)' || repeat('-[:Step]->()', 64);
    inherited text;
    mismatched text;
    qualified_parallel text;
    linked text;
    dense_captures text;
    dense_node_captures text;
    middle_captures text;
    inner_captures text;
    multi_scope_packed text;
    mixed_scope_packed text;
    dense_candidates text;
    dense_match text;
    dense_keys text;
    dense_sum_key text;
    branching constant text := '(:Anchor)' || repeat('-[:Branch]->()', 65);
    repeated_branch constant text := '(:Anchor)-[e:Branch]->()' ||
        repeat('-[:Branch]->()', 64) || '<-[e:Branch]-()';
    projection constant text := ' RETURN GRAPH_ID(e) AS edge_id, GRAPH_ID(z) AS tail, GRAPH_ID(i) AS peer';
    refs gql.parameter[];
    expected_count integer;
    detail text;
BEGIN
    SELECT string_agg(format('(i%s:Anchor)', i), ',' ORDER BY i),
           string_agg(format('(i%s:%s)', i, CASE WHEN i = 65 THEN 'Independent' ELSE 'Anchor' END), ',' ORDER BY i)
    INTO inherited, mismatched FROM generate_series(1, 65) i;
    qualified_parallel := 'MATCH ' || inherited || ', (:Anchor)-[e:Choice]-(b:!Anchor)' ||
        ' MATCH ' || inherited || ', (:Anchor)-[e:Choice]-(b:!Anchor)' ||
        ' WHERE COALESCE(b.missing, 1) = 1 RETURN GRAPH_ID(e) AS edge_id';
    SELECT '(a:Anchor)' || string_agg(format('-[d%s:Step]->(c%s)', i, i), '' ORDER BY i)
    INTO dense_captures FROM generate_series(1, 1600) i;
    SELECT string_agg(format('(v%s:Anchor)', i), ',' ORDER BY i)
    INTO dense_node_captures FROM generate_series(1, 1600) i;
    SELECT '(m0:Anchor)' || string_agg(format('-[mf%s:Step]->(m%s)', i, i), '' ORDER BY i)
    INTO middle_captures FROM generate_series(1, 64) i;
    SELECT '(z0:Anchor)' || string_agg(format('-[zf%s:Step]->(z%s)', i, i), '' ORDER BY i)
    INTO inner_captures FROM generate_series(1, 64) i;
    SELECT 'MATCH ' || dense_captures ||
           ' WHERE COALESCE(' ||
           (SELECT string_agg(format('c%s.missing', i), ', ' ORDER BY i) FROM generate_series(1, 150) i) ||
           ', d1600.rank) = 3 RETURN EXISTS { MATCH ' || middle_captures ||
           ' ORDER BY ' ||
           (SELECT string_agg(format('c%s.missing ASC NULLS LAST', i), ', ' ORDER BY i) FROM generate_series(1, 70) i) || ', ' ||
           (SELECT string_agg(format('m%s.missing ASC NULLS LAST', i), ', ' ORDER BY i) FROM generate_series(1, 64) i) ||
           ', d1600.rank ASC, mf64.rank DESC LIMIT 1 RETURN EXISTS { ORDER BY ' ||
           (SELECT string_agg(format('c%s.missing ASC NULLS LAST', i), ', ' ORDER BY i) FROM generate_series(1, 70) i) || ', ' ||
           (SELECT string_agg(format('m%s.missing ASC NULLS LAST', i), ', ' ORDER BY i) FROM generate_series(1, 64) i) ||
           ' LIMIT 1 MATCH ' || inner_captures ||
           ' WHERE COALESCE(' ||
           (SELECT string_agg(format('c%s.missing', i), ', ' ORDER BY i) FROM generate_series(1, 120) i) || ', ' ||
           (SELECT string_agg(format('m%s.missing', i), ', ' ORDER BY i) FROM generate_series(1, 64) i) || ', ' ||
           (SELECT string_agg(format('z%s.missing', i), ', ' ORDER BY i) FROM generate_series(1, 64) i) ||
           ', d100.rank + mf32.rank + zf32.rank) = 9 AND (' ||
           repeat((SELECT string_agg(format('d%1$s.rank + mf%1$s.rank + zf%1$s.rank', i), ' + ' ORDER BY i) FROM generate_series(1, 10) i) || ' + ', 4) ||
           (SELECT string_agg(format('d%1$s.rank + mf%1$s.rank + zf%1$s.rank', i), ' + ' ORDER BY i) FROM generate_series(1, 10) i) ||
           ') = 450 AND (' ||
           repeat((SELECT string_agg(format('d%1$s.tag || mf%1$s.tag || zf%1$s.tag', i), ' || ' ORDER BY i) FROM generate_series(1, 10) i) || ' || ', 4) ||
           (SELECT string_agg(format('d%1$s.tag || mf%1$s.tag || zf%1$s.tag', i), ' || ' ORDER BY i) FROM generate_series(1, 10) i) ||
           ') = ''' || repeat('s', 150) || ''' AND CASE WHEN EXISTS { (:Absent) } THEN 0 ' ||
           'WHEN EXISTS { MATCH (x:Anchor) WHERE (d1600.rank - mf64.rank) + 1 = 7 RETURN 1 AS w } THEN 1 ' ||
           'WHEN EXISTS { MATCH (x:Anchor) WHERE (d1600.rank + mf64.rank) + 2 = 8 RETURN 1 AS w } THEN 2 ELSE (' ||
           repeat((SELECT string_agg(format('COALESCE(c%1$s.missing, d%1$s.rank) + mf%1$s.rank + zf%1$s.rank', i), ' + ' ORDER BY i) FROM generate_series(1, 10) i) || ' + ', 4) ||
           (SELECT string_agg(format('COALESCE(c%1$s.missing, d%1$s.rank) + mf%1$s.rank + zf%1$s.rank', i), ' + ' ORDER BY i) FROM generate_series(1, 10) i) ||
           ') END = 2 AND CASE WHEN EXISTS { (:Absent) } THEN 0 ' ||
           'WHEN EXISTS { MATCH (x:Anchor) WHERE (d1600.rank - mf64.rank) + 1 = 99 RETURN 1 AS w } THEN 1 ' ||
           'WHEN EXISTS { MATCH (x:Anchor) WHERE (d1600.rank + mf64.rank) + 2 = 99 RETURN 1 AS w } THEN 2 ELSE (' ||
           repeat((SELECT string_agg(format('COALESCE(c%1$s.missing, d%1$s.rank) + mf%1$s.rank + zf%1$s.rank', i), ' + ' ORDER BY i) FROM generate_series(1, 10) i) || ' + ', 4) ||
           (SELECT string_agg(format('COALESCE(c%1$s.missing, d%1$s.rank) + mf%1$s.rank + zf%1$s.rank', i), ' + ' ORDER BY i) FROM generate_series(1, 10) i) ||
           ') END = 450 RETURN SUM(CASE WHEN COALESCE(' ||
           (SELECT string_agg(format('c%s.missing', i), ', ' ORDER BY i) FROM generate_series(1, 120) i) || ', ' ||
           (SELECT string_agg(format('m%s.missing', i), ', ' ORDER BY i) FROM generate_series(1, 64) i) || ', ' ||
           (SELECT string_agg(format('z%s.missing', i), ', ' ORDER BY i) FROM generate_series(1, 64) i) ||
           ', d200.rank + zf64.rank) = 6 THEN 1 ELSE 0 END) AS s, CASE ' ||
           (SELECT string_agg(format('WHEN c%s.missing IS NOT NULL THEN c%s', i, i), ' ' ORDER BY i) FROM generate_series(1, 70) i) || ' ' ||
           (SELECT string_agg(format('WHEN m%s.missing IS NOT NULL THEN m%s', i, i), ' ' ORDER BY i) FROM generate_series(1, 64) i) ||
           ' ELSE c1600 END AS elem ORDER BY s DESC LIMIT 1 } AS hit2 } AS hit1'
    INTO multi_scope_packed;
    SELECT 'MATCH ' || dense_captures ||
           ' RETURN EXISTS { MATCH (u0:Anchor)-[ue1:Step {rank: d1600.rank}]->(u1 WHERE COALESCE(' ||
           (SELECT string_agg(format('c%s.missing', i), ', ' ORDER BY i) FROM generate_series(1, 150) i) ||
           ', d1600.rank) = 3) MATCH (u1)-[ue2:Step]->(u2) WHERE COALESCE(' ||
           (SELECT string_agg(format('c%s.missing', i), ', ' ORDER BY i) FROM generate_series(1, 150) i) ||
           ', ue2.rank) = 3 ORDER BY ' ||
           (SELECT string_agg(format('c%s.missing ASC NULLS LAST', i), ', ' ORDER BY i) FROM generate_series(1, 135) i) ||
           ', d1600.rank DESC LIMIT 1 RETURN EXISTS { MATCH ' || inner_captures ||
           ' WHERE COALESCE(' ||
           (SELECT string_agg(format('c%s.missing', i), ', ' ORDER BY i) FROM generate_series(1, 200) i) ||
           ', u1.missing, ue1.rank + ue2.rank + d300.rank + zf32.rank) = 12 RETURN CASE WHEN COALESCE(' ||
           (SELECT string_agg(format('c%s.missing', i), ', ' ORDER BY i) FROM generate_series(1, 200) i) ||
           ', u0.missing, d400.rank) = 3 THEN c1600 ELSE u1 END AS elem ORDER BY COALESCE(' ||
           (SELECT string_agg(format('c%s.missing', i), ', ' ORDER BY i) FROM generate_series(1, 200) i) ||
           ', ue1.rank, zf64.rank) DESC LIMIT 1 } AS hit2 } AS hit1'
    INTO mixed_scope_packed;
    SELECT 'MATCH (:Anchor)-[e:Choice]->(:!Anchor), (:Anchor)' ||
               string_agg(format('-[:Step]->(n%s)', i), '' ORDER BY i),
           string_agg(format('n%s.rank', i), ', ' ORDER BY i),
           'COALESCE(' || (string_agg(format('n%s.rank', i), ', ' ORDER BY i) FILTER (WHERE i <= 200)) || ', 0)'
    INTO dense_match, dense_keys, dense_sum_key FROM generate_series(1, 3600) i;
    FOREACH g IN ARRAY ARRAY['fixed_product_native', 'fixed_product_jsonb'] LOOP
        IF g = 'fixed_product_native' THEN
            PERFORM gql.request('CREATE GRAPH fixed_product_native ANY');
        ELSE
            PERFORM gql.create_graph(g);
        END IF;
        EXECUTE format($sql$
            INSERT INTO %1$I._ids (id, kind)
            VALUES ('1', 'n'), ('2', 'n'), ('3', 'n'), ('4', 'n'), ('5', 'n'),
                ('10', 'e'), ('11', 'e'), ('12', 'e'), ('9223372036854775807', 'e'),
                ('20', 'e'), ('21', 'e'), ('22', 'e'), ('30', 'e'), ('31', 'e'),
                ('40', 'e'), ('41', 'e'), ('42', 'e'), ('43', 'e'), ('44', 'e');
            INSERT INTO %1$I.nodes (id, labels)
            VALUES ('1', ARRAY['Anchor']), ('2', '{}'), ('3', ARRAY['SharedTarget']),
                ('4', ARRAY['Independent']), ('5', ARRAY['Independent']);
            INSERT INTO %1$I.edges (id, source, target, label)
            VALUES ('10', '1', '1', 'Choice'), ('11', '1', '2', 'Choice'),
                ('12', '3', '1', 'Choice'), ('9223372036854775807', '1', '2', 'Choice'),
                ('20', '1', '1', 'Step'), ('21', '2', '2', 'Step'), ('22', '3', '3', 'Step'),
                ('30', '1', '1', 'Branch'), ('31', '1', '1', 'Branch'),
                ('40', '2', '1', 'Revisit'), ('41', '2', '3', 'Revisit'),
                ('42', '3', '1', 'Revisit'), ('43', '1', '1', 'Revisit'), ('44', '1', '4', 'Revisit')
        $sql$, g);
        IF g = 'fixed_product_native' THEN
            UPDATE fixed_product_native.edges SET directed = false WHERE id = '12';
        END IF;
        COMMIT;
        EXECUTE format('ALTER ROLE CURRENT_USER SET pg_gql.home_graph TO %L', g);
        PERFORM gql.request('SESSION CLOSE');
        ASSERT NOT EXISTS (
            WITH expected AS (
                SELECT choice.edge_id, choice.tail, i.peer
                FROM (VALUES (10::bigint, 1::bigint), (11, 2), (12, 3), (9223372036854775807, 2))
                    AS choice(edge_id, tail), (VALUES (4::bigint), (5)) AS i(peer)
            ), actual AS (
                SELECT edge_id::bigint, tail::bigint, peer::bigint
                FROM gql.request('MATCH ' || pattern || projection)
                    AS t(edge_id gql.graphid, tail gql.graphid, peer gql.graphid)
            )
            (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
            UNION ALL
            (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)),
            'wide mixed paths preserve the complete bag, reverse traversals, one loop orientation and the maximum ID';
        expected_count := CASE g WHEN 'fixed_product_native' THEN 6 ELSE 8 END;
        ASSERT (SELECT count(*) = expected_count
            FROM gql.request('MATCH ' || replace(pattern, '-[e:Choice]-', '<-[e:Choice]->') || projection)
                AS t(edge_id gql.graphid, tail gql.graphid, peer gql.graphid)),
            'a directed-only step excludes the native undirected edge';
        ASSERT (SELECT count(*) = 16 AND count(*) FILTER (WHERE peer_equal) = 8
            FROM gql.request('MATCH (prior:Independent) MATCH ' || pattern || ' RETURN i = prior AS peer_equal')
                AS t(peer_equal boolean)), 'rescans retain prior-stage bindings';
        ASSERT (SELECT count(*) = 8
            FROM gql.request('MATCH (a:Anchor|Independent) MATCH ' || pattern || projection)
                AS t(edge_id gql.graphid, tail gql.graphid, peer gql.graphid)),
            'an inherited root does not match from the other incoming nodes';
        ASSERT (SELECT count(*) = 4 AND count(*) FILTER (WHERE same_node) = 2
            FROM gql.request('MATCH (i:Anchor|Independent), (j:Anchor|Independent) MATCH (i:Independent), (j:Independent)' ||
                repeat(', (:Anchor)', 129) || ' RETURN i = j AS same_node') AS t(same_node boolean)),
            'bound roots in a node-only clause preserve the bag and still check each local label';
        FOREACH linked IN ARRAY ARRAY[inherited, mismatched] LOOP
            ASSERT (SELECT count(*) = 1 AND bool_and(absent = (linked = mismatched))
                FROM gql.request('MATCH ' || inherited || ' OPTIONAL MATCH (x:Anchor), ' || linked ||
                    ' WHERE COALESCE(x.missing, 1) = 1 RETURN x IS NULL AS absent') AS t(absent boolean)),
                'a wide qualified match applies every inherited identity before deciding whether to extend the row';
        END LOOP;
        ASSERT (SELECT array_agg(edge_id::bigint ORDER BY edge_id) = ARRAY[11::bigint, 12, 9223372036854775807]
            FROM gql.request(qualified_parallel) AS t(edge_id gql.graphid)),
            'late packed identity matching distinguishes parallel inherited edges with the same endpoints';
        BEGIN
            PERFORM FROM gql.request('MATCH ' || inherited || ' OPTIONAL MATCH (x:Anchor), ' || mismatched ||
                ' WHERE 1 / 0 > 0 RETURN TRUE AS hit') AS t(hit boolean);
            RAISE EXCEPTION 'a late packed identity mismatch hid the reached qualifier error';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        ASSERT (SELECT count(*) = 1 AND bool_and(z_absent)
            FROM gql.request('OPTIONAL MATCH (a:Absent) OPTIONAL MATCH ' || pattern ||
                ' RETURN z IS NULL AS z_absent') AS t(z_absent boolean)),
            'an inherited NULL root cannot be rebound and optional matching still extends the row';
        ASSERT (SELECT array_agg(edge_id::bigint ORDER BY edge_id) =
                ARRAY[11::bigint, 11, 12, 12, 9223372036854775807, 9223372036854775807]
            AND array_agg(start_id::bigint * 10 + end_id::bigint ORDER BY edge_id, start_id) =
                ARRAY[12::bigint, 21, 13, 31, 12, 21]
            FROM gql.request('MATCH (b:!Anchor)-[e:Choice]-(:Anchor), (a:Anchor|Independent) MATCH ' ||
                shared || ', (x)-[e:Choice]-(y)' ||
                ' RETURN GRAPH_ID(e) AS edge_id, GRAPH_ID(x) AS start_id, GRAPH_ID(y) AS end_id')
                AS t(edge_id gql.graphid, start_id gql.graphid, end_id gql.graphid)),
            'inherited roots, non-root nodes and parallel edges preserve the bag and separate orientations';
        ASSERT (SELECT array_agg(edge_id::bigint ORDER BY edge_id) = ARRAY[11::bigint, 9223372036854775807]
            FROM gql.request('MATCH (b:!Anchor&!Independent&!SharedTarget) MATCH ' || directed ||
                ' RETURN GRAPH_ID(e) AS edge_id') AS t(edge_id gql.graphid)),
            'an inherited non-root node constrains an otherwise unbound edge';
        ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (:SharedTarget)-[e:Choice]-(:Anchor) MATCH ' ||
            directed || ' RETURN TRUE AS hit') AS t(hit boolean)),
            'a bound edge still requires the correct anchor and direction';
        FOREACH linked IN ARRAY ARRAY['(b:Absent)', '()-[e:Absent]->()'] LOOP
            ASSERT (SELECT count(*) = 1 AND bool_and(tail_absent)
                FROM gql.request('OPTIONAL MATCH ' || linked || ' OPTIONAL MATCH ' || shared ||
                    ' RETURN a IS NULL AND b IS NULL AND e IS NULL AS tail_absent') AS t(tail_absent boolean)),
                'an inherited NULL in either packed lane rules out the whole local match';
        END LOOP;
        ASSERT (SELECT array_agg(edge_id::bigint ORDER BY edge_id) = ARRAY[11::bigint, 9223372036854775807]
            FROM gql.request('MATCH (b:!Anchor)<-[e:Choice]-(:Anchor) MATCH ' || directed ||
                ' WHERE COALESCE(b.missing, 1) = 1 RETURN GRAPH_ID(e) AS edge_id') AS t(edge_id gql.graphid)),
            'a qualified match still joins an inherited non-root node and edge to the input row';
        ASSERT (SELECT array_agg(edge_id::bigint ORDER BY edge_id) = ARRAY[40::bigint, 40, 42, 43]
            FROM gql.request('MATCH ' || revisit || '(a) RETURN GRAPH_ID(r) AS edge_id') AS t(edge_id gql.graphid)),
            'revisiting a bound node keeps only edges that return to that node';
        ASSERT (SELECT NOT hit FROM gql.request('RETURN EXISTS { ' || revisit ||
            '(a:Independent) } AS hit') AS t(hit boolean)),
            'a repeated node occurrence also applies its own label condition';
        FOREACH linked IN ARRAY ARRAY['(b)-[:Revisit]->(:SharedTarget)', '(:SharedTarget)<-[:Revisit]-(b)'] LOOP
            ASSERT (SELECT array_agg(edge_id::bigint ORDER BY edge_id) = ARRAY[11::bigint, 9223372036854775807]
                FROM gql.request('MATCH ' || shared || ', ' || linked || ' RETURN GRAPH_ID(e) AS edge_id')
                    AS t(edge_id gql.graphid)),
                'a dependent path may have a witness only for a later prefix';
        END LOOP;
        ASSERT (SELECT array_agg(edge_id::bigint ORDER BY edge_id) = ARRAY[10::bigint, 11, 9223372036854775807]
            FROM gql.request('MATCH ' || directed || '<-[e:Choice]-(a) RETURN GRAPH_ID(e) AS edge_id')
                AS t(edge_id gql.graphid)),
            'the return leg reuses the same physical edge even with parallel edges and the maximum ID';
        ASSERT (SELECT NOT hit FROM gql.request('RETURN EXISTS { ' || directed ||
            '<-[e:!Choice]-(a) } AS hit') AS t(hit boolean)),
            'a reused edge also satisfies the label condition on the later occurrence';
        ASSERT (SELECT array_agg(edge_id::bigint ORDER BY edge_id) = ARRAY[11::bigint, 9223372036854775807]
            FROM gql.request('MATCH ' || directed ||
                ', (:Anchor)-[e:Choice]->(:!Anchor) RETURN GRAPH_ID(e) AS edge_id') AS t(edge_id gql.graphid)),
            'a path sharing only an edge can miss for the first prefix and match later';
        ASSERT (SELECT array_agg(edge_id::bigint ORDER BY edge_id) =
                CASE g WHEN 'fixed_product_native' THEN ARRAY[10::bigint] ELSE ARRAY[10::bigint, 12] END
            FROM gql.request('MATCH ' || shared || '-[e:Choice]->(a) RETURN GRAPH_ID(e) AS edge_id')
                AS t(edge_id gql.graphid)),
            'a directed reuse of an either-direction binding still enforces stored direction and endpoints';
        ASSERT (SELECT array_agg(edge_id::bigint ORDER BY edge_id) = ARRAY[10::bigint, 11, 12, 9223372036854775807]
            FROM gql.request('MATCH ' || shared || '-[e:Choice]-(a)-[e:Choice]-(b)-[e:Choice]-(a)' ||
                ' RETURN GRAPH_ID(e) AS edge_id') AS t(edge_id gql.graphid)),
            'a repeated orientation slot retains its original path order';
        ASSERT (SELECT array_agg(edge_id::bigint ORDER BY edge_id) =
                ARRAY[10::bigint, 11, 11, 12, 12, 9223372036854775807, 9223372036854775807]
            AND array_agg(start_id::bigint * 10 + end_id::bigint ORDER BY edge_id, start_id) =
                ARRAY[11::bigint, 12, 21, 13, 31, 12, 21]
            FROM gql.request('MATCH ' || shared || ', (x)-[e:Choice]-(y)' ||
                ' RETURN GRAPH_ID(e) AS edge_id, GRAPH_ID(x) AS start_id, GRAPH_ID(y) AS end_id')
                AS t(edge_id gql.graphid, start_id gql.graphid, end_id gql.graphid)),
            'a separate orientation slot keeps both non-loop orders for the same edge';
        ASSERT (SELECT hit FROM gql.request('RETURN EXISTS { ' || branching ||
            ' } AS hit') AS t(hit boolean)),
            'predicate-free EXISTS needs only the first of 2^65 candidate paths';
        ASSERT (SELECT NOT hit FROM gql.request('RETURN EXISTS { ' || branching ||
            ', (:Anchor)-[:Absent]->() } AS hit') AS t(hit boolean)),
            'an empty disconnected component rules out every prefix';
        ASSERT (SELECT NOT hit FROM gql.request('MATCH (a:Anchor) RETURN EXISTS { MATCH ' ||
            replace(branching, '(:Anchor)', '(a:Anchor)') ||
            ', (:Anchor)-[:Absent]->() MATCH (:Anchor) RETURN TRUE AS witness } AS hit') AS t(hit boolean)),
            'an enclosing root still permits early rejection of a wide empty independent component';
        ASSERT (SELECT count(*) = 2 AND bool_and(hit)
            FROM gql.request('MATCH (:Anchor)-[e:Choice]->(b:!Anchor) RETURN EXISTS { MATCH (a:Anchor) MATCH ' ||
                directed || ' RETURN TRUE AS witness } AS hit') AS t(hit boolean)),
            'a later inner clause seeks its predecessor root and the enclosing node and physical edge';
        FOREACH linked IN ARRAY ARRAY['(:SharedTarget)-[e:Choice]-(:Anchor)',
                                     '(b:SharedTarget)', '(b:Absent)', '()-[e:Absent]->()'] LOOP
            ASSERT (SELECT NOT hit
                FROM gql.request('OPTIONAL MATCH ' || linked || ' RETURN EXISTS { MATCH (a:Anchor) MATCH ' ||
                    directed || ' RETURN TRUE AS witness } AS hit') AS t(hit boolean)),
                'a mismatched or NULL enclosing node or edge is not rebound';
        END LOOP;
        FOREACH linked IN ARRAY ARRAY[dense_captures,
                replace(dense_captures, '(c1600)', '()') || ' OPTIONAL MATCH (c1600:Absent)',
                replace(dense_captures, '[d1600:Step]', '[:Step]') || ', (:SharedTarget)-[d1600:Step]->()'] LOOP
            ASSERT (SELECT count(*) = 1 AND bool_and(hit IS NOT DISTINCT FROM (linked = dense_captures))
                FROM gql.request('MATCH ' || linked ||
                    ' RETURN EXISTS { MATCH (prior:Anchor) MATCH (prior:Anchor), ' || dense_captures ||
                    ' RETURN TRUE AS witness } AS hit') AS t(hit boolean)),
                'a wide nested clause combines local and enclosing identities, rejecting a missing node or different edge';
        END LOOP;
        ASSERT (SELECT count(*) = 1 AND bool_and(hit)
            FROM gql.request('MATCH ' || dense_node_captures || ' RETURN EXISTS { MATCH ' ||
                dense_node_captures || ' MATCH (:Anchor) RETURN TRUE AS witness } AS hit') AS t(hit boolean)),
            'a packed node-only capture does not require either scope to have an edge';
        linked := replace(dense_node_captures, '(v1:Anchor)', '(v1:SharedTarget)');
        dense_candidates := replace(dense_node_captures, ':Anchor)', ':Anchor|SharedTarget)');
        ASSERT (SELECT hit AND NOT miss FROM gql.request('MATCH ' || linked ||
            ' RETURN EXISTS { MATCH ' || dense_candidates || ' RETURN TRUE AS witness } AS hit, EXISTS { ' ||
            replace(dense_candidates, '(v1:Anchor|SharedTarget)', '(v1:Anchor)') ||
            ' } AS miss') AS t(hit boolean, miss boolean)),
            'single MATCH and shorthand seek dense node identities instead of enumerating local combinations';
        ASSERT (SELECT hit FROM gql.request('MATCH ' || dense_captures ||
            ' RETURN EXISTS { ' || replace(dense_captures, ':Step]', ':Step|Choice]') ||
            ' } AS hit') AS t(hit boolean)),
            'shorthand seeks the captured physical edges among competing candidates';
        ASSERT (SELECT hit FROM gql.request('MATCH ' || dense_captures || ', (peer:SharedTarget)' ||
            ' WHERE ' || repeat('EXISTS { (:Absent) } OR ', 256) || 'EXISTS { MATCH ' ||
            replace(dense_captures, ':Step]', ':Step|Choice]') ||
            ' RETURN CASE WHEN peer IS NOT NULL THEN TRUE ELSE 1 / 0 > 0 END AS witness }' ||
            ' RETURN TRUE AS hit') AS t(hit boolean)),
            'a compiled predicate passes packed identities and a separate enclosing binding to its probe';
        ASSERT (SELECT ancestor_hit AND shared_hit AND multi_hit AND cross_shape_hit AND mixed_hit
            FROM gql.request('MATCH ' || dense_captures ||
                ' RETURN EXISTS { MATCH (m:Anchor) WHERE EXISTS { ' ||
                replace(dense_captures, ':Step]', ':Step|Choice]') || ' } RETURN TRUE AS witness } AS ancestor_hit,' ||
                ' CASE ' || repeat('WHEN EXISTS { (:Absent) } THEN FALSE ', 16) ||
                'WHEN EXISTS { MATCH ' || replace(dense_captures, ':Step]', ':Step|Choice]') ||
                ' RETURN 1 AS witness } AND FALSE THEN FALSE ' ||
                'WHEN EXISTS { MATCH ' || replace(dense_captures, ':Step]', ':Step|Choice]') ||
                ' RETURN 2 AS witness } THEN TRUE ELSE FALSE END AS shared_hit,' ||
                ' EXISTS { MATCH ' || middle_captures || ' WHERE CASE ' ||
                repeat('WHEN EXISTS { (:Absent) } THEN FALSE ', 16) ||
                'WHEN EXISTS { MATCH ' || replace(dense_captures, ':Step]', ':Step|Choice]') || ', ' ||
                replace(middle_captures, ':Step]', ':Step|Choice]') ||
                ' MATCH (:Anchor) RETURN TRUE AS witness } THEN TRUE ELSE FALSE END RETURN TRUE AS witness } AS multi_hit,' ||
                ' EXISTS { MATCH ' || dense_node_captures || ' WHERE EXISTS { MATCH ' || middle_captures ||
                ' WHERE EXISTS { MATCH ' || dense_node_captures || ', ' ||
                replace(middle_captures, ':Step]', ':Step|Choice]') ||
                ' MATCH (:Anchor) RETURN TRUE AS witness } RETURN TRUE AS witness } RETURN TRUE AS witness } AS cross_shape_hit,' ||
                ' EXISTS { MATCH (m0:Anchor)-[mf1:Step]->(m1) WHERE EXISTS { MATCH ' ||
                replace(dense_captures, ':Step]', ':Step|Choice]') ||
                ', (m0:Anchor)-[mf1:Step|Choice]->(m1) MATCH (:Anchor) RETURN TRUE AS witness }' ||
                ' RETURN TRUE AS witness } AS mixed_hit')
            AS t(ancestor_hit boolean, shared_hit boolean, multi_hit boolean,
                 cross_shape_hit boolean, mixed_hit boolean)),
            'ancestor, multi-scope, cross-shape, mixed-scope and plan-shared EXISTS probes seek dense enclosing identities';
        BEGIN
            PERFORM FROM gql.request('MATCH ' || linked || ' RETURN EXISTS { ' ||
                replace(dense_node_captures, '(v1:Anchor)', '(v1:Anchor WHERE 1 / 0 > 0)') ||
                ' } AS hit') AS t(hit boolean);
            RAISE EXCEPTION 'a dense shorthand identity mismatch hid a reached inline qualifier';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        linked := replace(dense_captures, '(c1600)', '()') || ', (c1600:SharedTarget)';
        ASSERT (SELECT same_hit AND NOT different_hit FROM gql.request('MATCH ' || linked ||
            ' RETURN EXISTS { MATCH ' || linked || ' RETURN TRUE AS witness } AS same_hit, EXISTS { ' ||
            dense_captures || ' } AS different_hit') AS t(same_hit boolean, different_hit boolean)),
            'single MATCH and pattern shorthand apply dense enclosing identities without unpacking aliases';
        ASSERT (SELECT NOT hit FROM gql.request('MATCH ' || linked || ' RETURN EXISTS { MATCH ' ||
            dense_captures || ' WHERE COALESCE(a.missing, 1) = 1 MATCH (:Anchor) RETURN TRUE AS witness } AS hit')
            AS t(hit boolean)), 'a wide qualified match applies the late enclosing identity';
        BEGIN
            PERFORM FROM gql.request('MATCH ' || linked || ' RETURN EXISTS { MATCH ' || dense_captures ||
                ' WHERE 1 / 0 > 0 MATCH (:Anchor) RETURN TRUE AS witness } AS hit') AS t(hit boolean);
            RAISE EXCEPTION 'a dense enclosing mismatch hid a reached qualifier';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        ASSERT (SELECT count(*) = 3 AND count(*) FILTER (WHERE hit) = 1
            FROM gql.request('MATCH (a:Anchor|Independent) RETURN EXISTS { MATCH ' || pattern ||
                ' WHERE COALESCE(a.missing, 1) = 1 MATCH (:Anchor) RETURN TRUE AS witness } AS hit')
                AS t(hit boolean)),
            'a wide qualified first inner clause joins to the enclosing variable after qualification';
        BEGIN
            PERFORM FROM gql.request('MATCH (a:Independent) RETURN EXISTS { MATCH ' || pattern ||
                ' WHERE 1 / 0 > 0 MATCH (:Anchor) RETURN TRUE AS witness } AS hit') AS t(hit boolean);
            RAISE EXCEPTION 'a missed enclosing identity hid a reached qualifier in the wide inner clause';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        FOREACH linked IN ARRAY ARRAY[repeated_branch, replace(repeated_branch, '<-[e:Branch]-', '-[e:Branch]-')] LOOP
            ASSERT (SELECT NOT hit FROM gql.request('RETURN EXISTS { ' || linked ||
                ', (:Anchor)-[:Absent]->() } AS hit') AS t(hit boolean)),
                'a repeated edge does not force materialization before an empty independent path';
        END LOOP;
        ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH ' || branching ||
            ', (:Anchor)-[:Absent]->() RETURN TRUE AS hit') AS t(hit boolean)),
            'a top-level match also stops when an independent component is empty';
        BEGIN
            PERFORM FROM gql.request('MATCH (a:Independent), (b:SharedTarget)-[e:Choice]-(:Anchor) OPTIONAL MATCH ' || pattern ||
                ' WHERE 1 / 0 > 0 RETURN TRUE AS hit') AS t(hit boolean);
            RAISE EXCEPTION 'inherited identity was applied before the reached qualifier';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        BEGIN
            PERFORM FROM gql.request('RETURN EXISTS { MATCH ' || pattern ||
                ' WHERE GRAPH_ID(e) = 10 OR 1 / 0 > 0 RETURN TRUE AS witness } AS hit')
                AS t(hit boolean);
            RAISE EXCEPTION 'a reached later qualifier was skipped';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        ASSERT (SELECT count(*) = 1 AND bool_and(z_absent)
            FROM gql.request('OPTIONAL MATCH ' || replace(pattern, ':Step&!Absent', ':Absent') ||
                ' WHERE 1 / 0 > 0 RETURN z IS NULL AS z_absent') AS t(z_absent boolean)),
            'an empty wide optional pattern never evaluates its qualifier';
        IF g = 'fixed_product_native' THEN
            UPDATE fixed_product_native.edges SET properties = gql.pack_property_map(
                ARRAY['mixed'], ARRAY[gql.pack_property_scalar(true)]) WHERE id = '11';
            UPDATE fixed_product_native.edges SET properties = gql.pack_property_map(
                ARRAY['mixed', 'rank'], ARRAY[gql.pack_property_scalar(2), gql.pack_property_scalar(3)])
                WHERE id = '9223372036854775807';
            UPDATE fixed_product_native.edges SET properties = gql.pack_property_map(
                ARRAY['rank', 'tag'],
                ARRAY[gql.pack_property_scalar(3), gql._pack_json_scalar('"s"'::jsonb)]) WHERE id = '20';
        ELSE
            UPDATE fixed_product_jsonb.edges SET properties = '{"mixed":true}' WHERE id = '11';
            UPDATE fixed_product_jsonb.edges SET properties = '{"mixed":2,"rank":3}'
                WHERE id = '9223372036854775807';
            UPDATE fixed_product_jsonb.edges SET properties = '{"rank":3,"tag":"s"}' WHERE id = '20';
        END IF;
        COMMIT;
        ASSERT (SELECT array_agg(edge_id::bigint) = ARRAY[9223372036854775807::bigint]
            FROM gql.request(dense_match || ' ORDER BY ' || dense_keys ||
                ', e.rank DESC NULLS LAST LIMIT 1 MATCH (n3600) RETURN GRAPH_ID(e) AS edge_id')
                AS t(edge_id gql.graphid)),
            'a later edge key decides after thousands of tied node keys, before the next MATCH';
        ASSERT (SELECT array_agg(edge_id::bigint) = ARRAY[9223372036854775807::bigint]
            FROM gql.request(dense_match || ' ORDER BY ' || dense_sum_key ||
                ', e.rank DESC NULLS LAST LIMIT 1 MATCH (n3600) RETURN GRAPH_ID(e) AS edge_id')
                AS t(edge_id gql.graphid)),
            'a wide scalar-program sort key reads packed lanes directly without unpacking binding aliases';
        ASSERT (SELECT hit1 FROM gql.request(multi_scope_packed) AS t(hit1 boolean))
            AND (SELECT hit1 FROM gql.request(mixed_scope_packed) AS t(hit1 boolean)),
            'multi-scope and mixed packed/unpacked EXISTS scopes read packed lanes across WHERE, ORDER BY, SUM and CASE element results';
        BEGIN
            PERFORM FROM gql.request(dense_match || ' ORDER BY e.rank, ' || dense_keys ||
                ', e.mixed LIMIT 0 RETURN TRUE AS hit') AS t(hit boolean);
            RAISE EXCEPTION 'a dense sort skipped an incomparable later key';
        EXCEPTION WHEN SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - values not comparable', detail;
        END;
        ROLLBACK;
        IF g = 'fixed_product_native' THEN
            refs := ARRAY[
                ROW('nodeRef', gql.pack_node_reference(g, '2'))::gql.parameter,
                ROW('edgeRef', gql.pack_edge_reference(g, '11'))::gql.parameter,
                ROW('peerRef', gql.pack_node_reference(g, '4'))::gql.parameter];
            ASSERT (SELECT array_agg(edge_id::bigint) = ARRAY[11::bigint]
                FROM gql.request('MATCH ' || pattern || ', (j:Independent)' ||
                    ' WHERE COALESCE(a, $nodeRef) <> $nodeRef AND COALESCE(b, $nodeRef) = $nodeRef' ||
                    ' AND COALESCE(e, $edgeRef) = $edgeRef AND COALESCE(i, $peerRef) = $peerRef' ||
                    ' AND COALESCE(j, $peerRef) = $peerRef RETURN GRAPH_ID(e) AS edge_id', refs)
                    AS t(edge_id gql.graphid)),
                'wide matches preserve references across orientations, repeated root filters and backtracking';
            ASSERT (SELECT array_agg(edge_id::bigint) = ARRAY[11::bigint]
                FROM gql.request('MATCH ' || directed || '<-[e:Choice]-(a)' ||
                    ' WHERE COALESCE(e, $edgeRef) = $edgeRef RETURN GRAPH_ID(e) AS edge_id', refs)
                    AS t(edge_id gql.graphid)),
                'a repeated edge keeps the matched reference incarnation';
            ASSERT (SELECT count(*) = 1 AND bool_and(hit)
                FROM gql.request('OPTIONAL MATCH ' || replace(pattern, ':Step&!Absent', ':Absent') ||
                    ' RETURN COALESCE(b, $nodeRef) = $nodeRef AND COALESCE(e, $edgeRef) = $edgeRef AS hit', refs)
                    AS t(hit boolean)),
                'empty wide candidates leave node and edge references unbound';
        END IF;
        PERFORM gql.request('SESSION CLOSE');
        IF g = 'fixed_product_native' THEN
            GRANT USAGE ON SCHEMA gql, fixed_product_native TO gql_typed_reader;
            GRANT SELECT ON fixed_product_native._graph, fixed_product_native.nodes,
                fixed_product_native.edges TO gql_typed_reader;
            ALTER ROLE gql_typed_reader SET pg_gql.home_graph TO 'fixed_product_native';
            SET LOCAL SESSION AUTHORIZATION gql_typed_reader;
            ASSERT (SELECT count(*) = 8 FROM gql.request('MATCH ' || pattern || projection)
                AS t(edge_id gql.graphid, tail gql.graphid, peer gql.graphid)),
                'the optimized match reads as the caller';
            RESET SESSION AUTHORIZATION;
            ALTER TABLE fixed_product_native.edges ENABLE ROW LEVEL SECURITY;
            CREATE POLICY visible_edges ON fixed_product_native.edges TO gql_typed_reader USING (directed);
            COMMIT;
            SET LOCAL SESSION AUTHORIZATION gql_typed_reader;
            ASSERT (SELECT count(*) = 6 AND bool_and(edge_id <> '12')
                FROM gql.request('MATCH ' || pattern || projection)
                    AS t(edge_id gql.graphid, tail gql.graphid, peer gql.graphid)),
                'active RLS still filters a reverse traversal in the wide match';
            ASSERT (SELECT array_agg(edge_id::bigint ORDER BY edge_id) = ARRAY[11::bigint, 9223372036854775807]
                FROM gql.request(qualified_parallel) AS t(edge_id gql.graphid)),
                'active RLS still filters inherited edges before late packed identity matching';
            SET LOCAL row_security = off;
            BEGIN
                PERFORM FROM gql.request('MATCH (:Absent)' || repeat('-[:Step]->()', 65) ||
                    ' RETURN TRUE AS hit') AS t(hit boolean);
                RAISE EXCEPTION 'the empty wide path bypassed row_security=off';
            EXCEPTION WHEN SQLSTATE '42000' THEN
                ASSERT SQLERRM LIKE '%row-level security policy for table "edges"%';
            END;
            ROLLBACK;
            SET LOCAL row_security = on;
            RESET SESSION AUTHORIZATION;
            ALTER TABLE fixed_product_native.nodes ENABLE ROW LEVEL SECURITY;
            CREATE POLICY visible_nodes ON fixed_product_native.nodes TO gql_typed_reader
                USING (NOT (labels = ARRAY[]::text[]));
            SET LOCAL SESSION AUTHORIZATION gql_typed_reader;
            ASSERT (SELECT count(*) = 2 AND bool_and(edge_id = '10' AND tail = '1')
                FROM gql.request('MATCH ' || pattern || projection)
                    AS t(edge_id gql.graphid, tail gql.graphid, peer gql.graphid)),
                'active policies on both tables reject hidden intermediate nodes and preserve the visible bag';
            RESET SESSION AUTHORIZATION;
            CREATE SEQUENCE fixed_product_native.policy_visits;
            GRANT USAGE ON SEQUENCE fixed_product_native.policy_visits TO gql_typed_reader;
            ALTER POLICY visible_edges ON fixed_product_native.edges USING
                (CASE WHEN id = '20' THEN nextval('fixed_product_native.policy_visits') > 0 ELSE false END);
            SET LOCAL SESSION AUTHORIZATION gql_typed_reader;
            ASSERT (SELECT count(*) = 1 AND bool_and(hit)
                FROM gql.request('MATCH (:Anchor)' || repeat('-[e:Step]->()', 65) || ' RETURN TRUE AS hit')
                    AS t(hit boolean)),
                'a volatile edge policy still permits the repeated physical edge';
            ASSERT currval('fixed_product_native.policy_visits') = 1,
                'a repeated physical edge does not introduce extra volatile policy calls';
            RESET SESSION AUTHORIZATION;
            REVOKE SELECT ON fixed_product_native.edges FROM gql_typed_reader;
            ALTER TABLE fixed_product_native.nodes DISABLE ROW LEVEL SECURITY;
            ALTER TABLE fixed_product_native.edges DISABLE ROW LEVEL SECURITY;
            SET LOCAL SESSION AUTHORIZATION gql_typed_reader;
            FOREACH linked IN ARRAY ARRAY['', 'MATCH (b:Absent) '] LOOP
                BEGIN
                    PERFORM FROM gql.request(linked || 'MATCH ' || pattern || projection)
                        AS t(edge_id gql.graphid, tail gql.graphid, peer gql.graphid);
                    RAISE EXCEPTION 'the wide match bypassed table privileges';
                EXCEPTION WHEN SQLSTATE '42000' THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT detail = 'Status: error: syntax error or access rule violation';
                END;
            END LOOP;
            PERFORM gql.request('SESSION CLOSE');
            RESET SESSION AUTHORIZATION;
            ROLLBACK;
            ALTER TABLE fixed_product_native.edges DISABLE ROW LEVEL SECURITY;
            DROP POLICY visible_edges ON fixed_product_native.edges;
            REVOKE USAGE ON SCHEMA gql FROM gql_typed_reader;
            ALTER ROLE gql_typed_reader RESET pg_gql.home_graph;
        END IF;
    END LOOP;
END $$;
DO $$
DECLARE
    g text;
    dense_captures text;
    middle_captures text;
    inner_captures text;
    multi_probe_packed text;
    multi_scope_element_exprs text;
    packed_metadata_exprs text;
    packed_path_exprs text;
    packed_optional_and_unit text;
    packed_elem_selector text;
    packed_select_exists text;
    packed_composite_sort_and_aggs text;
    packed_ref_exprs text;
    wide_elem_coalesce text;
    wide_edge_coalesce text;
    med_elem_coalesce text;
    med_edge_coalesce text;
    wide_outer_case text;
    wide_scalar_case text;
    wide_numeric_case text;
    wide_exists_case text;
    packed_wide_elem_coalesce text;
    packed_wide_edge_coalesce text;
    packed_med_elem_coalesce text;
    packed_med_edge_coalesce text;
    packed_wide_scalar_case text;
    packed_wide_numeric_case text;
    packed_wide_exists_case text;
    refs gql.parameter[];
    elem_row record;
    msg text;
BEGIN
    -- Preserve legacy result expression coverage in this block.
    SET LOCAL pg_gql.legacy_vertical_subexpressions = on;
    SELECT '(a:Anchor)' || string_agg(format('-[d%s:Step]->(c%s)', i, i), '' ORDER BY i)
    INTO dense_captures FROM generate_series(1, 1600) i;
    SELECT '(m0:Anchor)' || string_agg(format('-[mf%s:Step]->(m%s)', i, i), '' ORDER BY i)
    INTO middle_captures FROM generate_series(1, 64) i;
    SELECT '(z0:Anchor)' || string_agg(format('-[zf%s:Step]->(z%s)', i, i), '' ORDER BY i)
    INTO inner_captures FROM generate_series(1, 64) i;
    SELECT 'COALESCE(' || string_agg(format('CASE WHEN d0.rank = %s THEN a ELSE NULL END', i), ', ' ORDER BY i) || ', b)'
    INTO wide_elem_coalesce FROM generate_series(100, 280) i;
    SELECT 'COALESCE(' || string_agg(format('CASE WHEN d0.rank = %s THEN d1 ELSE NULL END', i), ', ' ORDER BY i) || ', d0)'
    INTO wide_edge_coalesce FROM generate_series(100, 280) i;
    SELECT 'COALESCE(' || string_agg(format('CASE WHEN d0.rank = %s THEN a ELSE NULL END', i), ', ' ORDER BY i) || ', b)'
    INTO med_elem_coalesce FROM generate_series(100, 180) i;
    SELECT 'COALESCE(' || string_agg(format('CASE WHEN d0.rank = %s THEN d0 ELSE NULL END', i), ', ' ORDER BY i) || ', d0)'
    INTO med_edge_coalesce FROM generate_series(100, 180) i;
    SELECT 'CASE ' || string_agg(format('WHEN d0.rank = %s THEN FALSE', i), ' ' ORDER BY i) ||
           ' ELSE (COALESCE(MIN(' || wide_edge_coalesce || '), d1)).rank = 3 AND COALESCE(MIN(' || wide_elem_coalesce || '), a) = b END'
    INTO wide_outer_case FROM generate_series(100, 280) i;
    SELECT 'CASE ' || string_agg(format('WHEN d0.rank = %s THEN %s', i, i), ' ' ORDER BY i) || ' ELSE d0.rank END'
    INTO wide_scalar_case FROM generate_series(100, 280) i;
    SELECT 'CASE ' || string_agg(format('WHEN d0.rank = %s THEN %s', i, i), ' ' ORDER BY i) || ' WHEN d0.rank = 3 THEN 3 ELSE 0 END'
    INTO wide_numeric_case FROM generate_series(100, 280) i;
    SELECT 'CASE ' || string_agg(format('WHEN d0.rank = %s THEN %s', i, i), ' ' ORDER BY i) ||
           ' WHEN EXISTS { MATCH (x:Anchor)-[xf:Step]->(x) WHERE xf.rank = 3 RETURN 1 AS ok } THEN 7 ELSE 0 END'
    INTO wide_exists_case FROM generate_series(100, 280) i;
    SELECT 'COALESCE(' || string_agg(format('CASE WHEN d%1$s.rank = %2$s THEN c%1$s ELSE NULL END', i, i + 100), ', ' ORDER BY i) || ', m64)'
    INTO packed_wide_elem_coalesce FROM generate_series(1, 180) i;
    SELECT 'COALESCE(' || string_agg(format('CASE WHEN d%1$s.rank = %2$s THEN d%1$s ELSE NULL END', i, i + 100), ', ' ORDER BY i) || ', mf64)'
    INTO packed_wide_edge_coalesce FROM generate_series(1, 180) i;
    SELECT 'COALESCE(' || string_agg(format('CASE WHEN d%1$s.rank = %2$s THEN c%1$s ELSE NULL END', i, i + 100), ', ' ORDER BY i) || ', c1600)'
    INTO packed_med_elem_coalesce FROM generate_series(1, 80) i;
    SELECT 'COALESCE(' || string_agg(format('CASE WHEN d%1$s.rank = %2$s THEN d%1$s ELSE NULL END', i, i + 100), ', ' ORDER BY i) || ', d1600)'
    INTO packed_med_edge_coalesce FROM generate_series(1, 80) i;
    SELECT 'CASE ' || string_agg(format('WHEN d%1$s.rank = %2$s THEN %2$s', i, i + 100), ' ' ORDER BY i) || ' ELSE d1600.rank + mf64.rank + zf64.rank END'
    INTO packed_wide_scalar_case FROM generate_series(1, 180) i;
    SELECT 'CASE ' || string_agg(format('WHEN d%1$s.rank = %2$s THEN %2$s', i, i + 100), ' ' ORDER BY i) || ' WHEN d1600.rank + mf64.rank + zf64.rank = 9 THEN 9 ELSE 0 END'
    INTO packed_wide_numeric_case FROM generate_series(1, 180) i;
    SELECT 'CASE ' || string_agg(format('WHEN d%1$s.rank = %2$s THEN %2$s', i, i + 100), ' ' ORDER BY i) ||
           ' WHEN EXISTS { MATCH (w0:Anchor)-[wf1:Step]->(w1:Anchor) WHERE c1600 = w1 AND m64 = w1 AND z64 = w1 AND d1600 = wf1 AND mf64 = wf1 AND zf64 = wf1 RETURN 1 AS ok } THEN 9 ELSE 0 END'
    INTO packed_wide_exists_case FROM generate_series(1, 180) i;
    SELECT 'MATCH ' || dense_captures || ' WHERE ' ||
           string_agg(
               format('EXISTS { MATCH (c1:Anchor)%s MATCH (x:Anchor) WHERE %s RETURN ELEMENT_ID(c%s) AS eid }',
                      (SELECT string_agg(format('-[d%1$s:Step]->(c%1$s:Anchor)', (p - 1) * 5 + j), '' ORDER BY j)
                       FROM generate_series(1, 5) j),
                      format('c%1$s IS LABELED Anchor AND d%1$s IS LABELED Step AND ELEMENT_ID(c%1$s) = ''1'' AND ELEMENT_ID(d%1$s) = ''20''',
                             (p - 1) * 5 + 1),
                      (p - 1) * 5 + 5),
               ' AND ' ORDER BY p) ||
           ' ORDER BY ELEMENT_ID(c1600), c1600 IS LABELED Anchor DESC LIMIT 1' ||
           ' MATCH (c1600:Anchor)-[d1600:Step]->(c1)' ||
           ' RETURN ELEMENT_ID(c1600) = ''1'' AND ELEMENT_ID(d1600) = ''20'' AND (c1600 IS LABELED Anchor) AND (d1600 IS NOT LABELED Absent) AS hit'
    INTO multi_probe_packed FROM generate_series(1, 170) p;
    SELECT 'MATCH ' || dense_captures ||
           ' WHERE c1600 IS LABELED Anchor AND d1600 IS LABELED Step AND ELEMENT_ID(c1600) = ''1'' AND COALESCE(' ||
           (SELECT string_agg(format('NULLIF(ELEMENT_ID(c%s), ''1''), NULLIF(ELEMENT_ID(d%s), ''20'')', i, i), ', ' ORDER BY i) FROM generate_series(1, 18) i) ||
           ', ''ok'') = ''ok'' RETURN EXISTS { MATCH ' || middle_captures ||
           ' ORDER BY ' ||
           (SELECT string_agg(format('ELEMENT_ID(c%s) ASC, c%s IS LABELED Anchor DESC', i, i), ', ' ORDER BY i) FROM generate_series(1, 25) i) || ', ' ||
           (SELECT string_agg(format('ELEMENT_ID(m%s) ASC, mf%s IS LABELED Step DESC', i, i), ', ' ORDER BY i) FROM generate_series(1, 25) i) ||
           ' LIMIT 1 MATCH (m64:Anchor)-[mf64:Step]->(c1600) RETURN EXISTS { MATCH ' || inner_captures ||
           ' WHERE COALESCE(' ||
           (SELECT string_agg(format('NULLIF(ELEMENT_ID(c%1$s), ''1''), NULLIF(ELEMENT_ID(m%1$s), ''1''), NULLIF(ELEMENT_ID(z%1$s), ''1''), NULLIF(ELEMENT_ID(d%1$s), ''20''), NULLIF(ELEMENT_ID(mf%1$s), ''20''), NULLIF(ELEMENT_ID(zf%1$s), ''20'')', i), ', ' ORDER BY i) FROM generate_series(1, 6) i) ||
           ', ''ok'') = ''ok'' AND (' ||
           (SELECT string_agg(format('CASE WHEN c%1$s IS LABELED Anchor AND m%1$s IS LABELED Anchor AND z%1$s IS LABELED Anchor AND d%1$s IS LABELED Step AND mf%1$s IS LABELED Step AND zf%1$s IS LABELED Step THEN CHAR_LENGTH(ELEMENT_ID(c%1$s) || ELEMENT_ID(m%1$s) || ELEMENT_ID(z%1$s) || ELEMENT_ID(d%1$s) || ELEMENT_ID(mf%1$s) || ELEMENT_ID(zf%1$s)) ELSE 0 END', i), ' + ' ORDER BY i) FROM generate_series(1, 5) i) ||
           ') = 45 RETURN SUM(CASE WHEN c1500 IS LABELED Anchor AND mf64 IS LABELED Step AND ELEMENT_ID(z64) = ''1'' THEN 1 ELSE 0 END) AS s' ||
           ' ORDER BY s DESC LIMIT 1 } AS hit2 } AS hit1'
    INTO multi_scope_element_exprs;
    packed_metadata_exprs := 'MATCH ' || dense_captures ||
        ' WHERE GRAPH_ID(c1600) = 1 AND GRAPH_ID(d1600) = 20 AND LABEL(d1600) = ''Step'' AND c1600 IS LABELED Anchor AND d1600 IS LABELED Step' ||
        ' RETURN GRAPH_ID(c1600) AS nid, LABEL(d1600) AS elab, LABELS(c1600) AS nlabs, EXISTS { MATCH ' || middle_captures ||
        ' WHERE GRAPH_ID(c1600) = GRAPH_ID(m64) AND LABEL(d1600) = LABEL(mf64) AND c1600 IS LABELED Anchor AND d1600 IS LABELED Step' ||
        ' RETURN GRAPH_ID(c1600) AS nid2, LABEL(d1600) AS elab2, LABELS(c1600) AS nlabs2 } AS hit';
    packed_path_exprs := 'MATCH p = ' || dense_captures ||
        ' WHERE PATH_LENGTH(p) = 1600 AND p = p AND EXISTS { MATCH p = ' || dense_captures ||
        ' WHERE PATH_LENGTH(p) = 1600 AND p = p RETURN PATH_LENGTH(p) AS plen }' ||
        ' AND EXISTS { MATCH q = ' || middle_captures ||
        ' WHERE PATH_LENGTH(p) + PATH_LENGTH(q) = 1664 AND p = p AND q = q RETURN PATH_LENGTH(p) AS plen2, PATH_LENGTH(q) AS qlen2 }' ||
        ' ORDER BY PATH_LENGTH(p) DESC LIMIT 1' ||
        ' MATCH q = ' || middle_captures ||
        ' WHERE EXISTS { MATCH q = ' || middle_captures || ' LIMIT 1 MATCH r = ' || middle_captures ||
        ' WHERE r = q RETURN PATH_LENGTH(q) + PATH_LENGTH(r) AS qlen }' ||
        ' RETURN PATH_LENGTH(p) = 1600 AND PATH_LENGTH(q) = 64 AS hit, NODE_IDS(p) AS nids, EDGE_IDS(q) AS eids';
    packed_optional_and_unit := 'MATCH p = ' || dense_captures ||
        ' OPTIONAL MATCH q = (z0:Absent)' ||
        (SELECT string_agg(format('-[zf%s:Step]->(z%s)', i, i), '' ORDER BY i) FROM generate_series(1, 64) i) ||
        ' WHERE q IS NULL AND PATH_LENGTH(q) IS NULL AND EXISTS { MATCH ' || inner_captures ||
        ' WHERE q IS NULL AND PATH_LENGTH(q) IS NULL RETURN PATH_LENGTH(q) AS qlen }' ||
        ' ORDER BY COALESCE(' ||
        (SELECT string_agg(format('NULLIF(c%s, a)', i), ', ' ORDER BY i) FROM generate_series(1, 200) i) ||
        ', c1600), SUM(CASE ' ||
        (SELECT string_agg(format('WHEN c%s <> a THEN 0', i), ' ' ORDER BY i) FROM generate_series(1, 100) i) ||
        ' ELSE 1 END) DESC LIMIT 1' ||
        ' MATCH (c1600:Anchor)' ||
        ' ORDER BY COALESCE(' ||
        (SELECT string_agg(format('NULLIF(c%s, a)', i), ', ' ORDER BY i) FROM generate_series(1, 200) i) ||
        ', c1600)' ||
        ' RETURN q IS NULL AND PATH_LENGTH(q) IS NULL AND COUNT(COALESCE(' ||
        (SELECT string_agg(format('NULLIF(c%s, a)', i), ', ' ORDER BY i) FROM generate_series(1, 200) i) ||
        ', c1600)) = 1 AND SUM(CASE ' ||
        (SELECT string_agg(format('WHEN c%s <> a THEN 0', i), ' ' ORDER BY i) FROM generate_series(1, 100) i) ||
        ' ELSE 1 END) + 1 = 2 AS hit, MIN(COALESCE(' ||
        (SELECT string_agg(format('NULLIF(c%s, a)', i), ', ' ORDER BY i) FROM generate_series(1, 200) i) ||
        ', c1600)) AS min_node';
    packed_ref_exprs := 'MATCH ' || dense_captures ||
        ' WHERE COALESCE(c1600, $anchorRef) = $anchorRef AND COALESCE(d1600, $stepRef) = $stepRef' ||
        ' AND EXISTS { MATCH ' || middle_captures ||
        ' WHERE COALESCE(c1600, $anchorRef) = $anchorRef AND COALESCE(d1600, $stepRef) = $stepRef' ||
        ' AND COALESCE(m64, $anchorRef) = $anchorRef AND COALESCE(mf64, $stepRef) = $stepRef' ||
        ' AND EXISTS { MATCH ' || inner_captures ||
        ' RETURN COALESCE(' ||
        (SELECT string_agg(format('NULLIF(c%1$s, $anchorRef), NULLIF(m%1$s, $anchorRef), NULLIF(z%1$s, $anchorRef)', i), ', ' ORDER BY i) FROM generate_series(1, 10) i) ||
        ', z64) AS deep_nref, COALESCE(' ||
        (SELECT string_agg(format('NULLIF(d%1$s, $stepRef), NULLIF(mf%1$s, $stepRef), NULLIF(zf%1$s, $stepRef)', i), ', ' ORDER BY i) FROM generate_series(1, 10) i) ||
        ', zf64) AS deep_eref }' ||
        ' RETURN CASE WHEN c1600 = $anchorRef THEN m64 ELSE c1 END AS inner_ref }' ||
        ' RETURN COALESCE(' ||
        (SELECT string_agg(format('NULLIF(c%s, $anchorRef)', i), ', ' ORDER BY i) FROM generate_series(1, 25) i) ||
        ', c1600) AS nref, COALESCE(' ||
        (SELECT string_agg(format('NULLIF(d%s, $stepRef)', i), ', ' ORDER BY i) FROM generate_series(1, 25) i) ||
        ', d1600) AS eref, MIN(COALESCE(' ||
        (SELECT string_agg(format('NULLIF(c%s, $anchorRef)', i), ', ' ORDER BY i) FROM generate_series(1, 25) i) ||
        ', c1600)) AS min_nref, MAX(COALESCE(' ||
        (SELECT string_agg(format('NULLIF(d%s, $stepRef)', i), ', ' ORDER BY i) FROM generate_series(1, 25) i) ||
        ', d1600)) AS max_eref';
    packed_elem_selector := 'MATCH ' || dense_captures ||
        ' WHERE EXISTS { MATCH ' || middle_captures ||
        ' WHERE EXISTS { MATCH ' || inner_captures ||
        ' RETURN COALESCE(' ||
        (SELECT string_agg(format('NULLIF(c%1$s, a), NULLIF(m%1$s, m0), NULLIF(z%1$s, z0)', i), ', ' ORDER BY i) FROM generate_series(1, 10) i) ||
        ', z64) AS deep_node, COALESCE(' ||
        (SELECT string_agg(format('NULLIF(d%1$s, d1), NULLIF(mf%1$s, mf1), NULLIF(zf%1$s, zf1)', i), ', ' ORDER BY i) FROM generate_series(1, 10) i) ||
        ', zf64) AS deep_edge }' ||
        ' RETURN m64 AS mid_node }' ||
        ' RETURN COALESCE(' ||
        (SELECT string_agg(format('NULLIF(c%s, a)', i), ', ' ORDER BY i) FROM generate_series(1, 25) i) ||
        ', c1600) AS n_out, COALESCE(' ||
        (SELECT string_agg(format('NULLIF(d%s, d1)', i), ', ' ORDER BY i) FROM generate_series(1, 25) i) ||
        ', d1600) AS e_out';
    packed_select_exists := 'MATCH ' || dense_captures ||
        ' WHERE EXISTS { SELECT 1 AS ok FROM CURRENT_GRAPH MATCH (z0:Anchor)-[zf1:Step]->(z1:Anchor)' ||
        ' WHERE c1600 = z1 AND d1600 = zf1' ||
        ' AND EXISTS { MATCH ' || middle_captures ||
        ' WHERE c1600 = m64 AND d1600 = mf64 AND z1 = m0 } }' ||
        ' AND EXISTS { SELECT zok, COUNT(*) AS cnt FROM CURRENT_GRAPH { MATCH ' || inner_captures ||
        ' WHERE c1600 = z64 AND d1600 = zf64 RETURN 1 AS zok } WHERE zok = 1 AND c1600 = a' ||
        ' AND EXISTS { SELECT 1 AS deep_ok FROM CURRENT_GRAPH MATCH (w0:Anchor)-[wf1:Step]->(w1:Anchor)' ||
        ' WHERE c1600 = w1 AND d1600 = wf1 }' ||
        ' GROUP BY zok HAVING COUNT(*) = 1 AND zok = 1 ORDER BY zok DESC LIMIT 1 }' ||
        ' AND EXISTS { MATCH ' || replace(middle_captures, '(m0:Anchor)-[mf1:Step]->', '(c1600:Anchor)-[d1600:Step]->') ||
        ' MATCH (:Anchor) RETURN TRUE AS witness }' ||
        ' RETURN TRUE AS hit';
    packed_composite_sort_and_aggs := 'MATCH ' || dense_captures ||
        ' RETURN EXISTS { MATCH ' || middle_captures ||
        ' RETURN EXISTS { SELECT 1 AS ok FROM CURRENT_GRAPH { ORDER BY CASE WHEN EXISTS { MATCH (w0:Anchor)-[wf1:Step]->(w1:Anchor)' ||
        ' WHERE c1600 = w1 AND d1600 = wf1 AND m64 = w1 AND mf64 = wf1 RETURN 1 AS ok } THEN 0 ELSE 1 END ASC LIMIT 1' ||
        ' MATCH ' || inner_captures ||
        ' ORDER BY ' ||
        (SELECT string_agg(format('COALESCE(c%1$s.missing, m%1$s.missing, z%1$s.missing, d%1$s.rank + mf%1$s.rank + zf%1$s.rank) DESC, ELEMENT_ID(c%1$s) || ELEMENT_ID(m%1$s) || ELEMENT_ID(z%1$s) ASC', i), ', ' ORDER BY i) FROM generate_series(1, 20) i) ||
        ' LIMIT 1 MATCH (z64:Anchor)-[zf64:Step]->(m64)' ||
        ' WHERE EXISTS { MATCH (w0:Anchor)-[wf1:Step]->(w1:Anchor) WHERE c1600 = w1 AND m64 = w1 AND z64 = w1 AND d1600 = wf1 AND mf64 = wf1 AND zf64 = wf1' ||
        ' RETURN MAX(COALESCE(c1600.missing, m64.missing, z64.missing, d1600.rank + mf64.rank + zf64.rank)) AS dyn_mx }' ||
        ' RETURN COUNT(COALESCE(c1600.missing, m64.missing, z64.missing, d1600.rank + mf64.rank + zf64.rank)) AS cnt,' ||
        ' SUM(CASE WHEN COALESCE(c1600.missing, m64.missing, z64.missing, d1600.rank + mf64.rank + zf64.rank) = 9 THEN 9 ELSE 0 END) AS s,' ||
        ' AVG(CASE WHEN COALESCE(c1600.missing, m64.missing, z64.missing, d1600.rank + mf64.rank + zf64.rank) = 9 THEN 9.0 ELSE 0.0 END) AS av,' ||
        ' MIN(ELEMENT_ID(c1600) || ELEMENT_ID(m64) || ELEMENT_ID(z64) || ELEMENT_ID(d1600) || ELEMENT_ID(mf64) || ELEMENT_ID(zf64)) AS mn,' ||
        ' MAX(CASE WHEN COALESCE(c1600.missing, m64.missing, z64.missing, d1600.rank + mf64.rank + zf64.rank) = 9 THEN 9 ELSE 0 END) AS mx' ||
        ' } WHERE cnt = 1 AND s = 9 AND av = 9.0 AND mn = ''111202020'' AND mx = 9 } AS hit2 } AS hit1';
    ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(packed_elem_selector)) = ARRAY['GA04@1']
        AND ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(packed_ref_exprs)) = ARRAY['GA04@1'],
        'wide multi-scope element and reference selectors use core GC04 syntax without flagger rows';
    FOREACH g IN ARRAY ARRAY['fixed_product_native', 'fixed_product_jsonb'] LOOP
        EXECUTE format('ALTER ROLE CURRENT_USER SET pg_gql.home_graph TO %L', g);
        PERFORM gql.request('SESSION CLOSE');
        IF g = 'fixed_product_native' THEN
            SELECT (n_out).id::text AS nid, (e_out).id::text AS eid INTO elem_row
            FROM gql.request(packed_elem_selector) AS t(n_out gql.typed_node_value, e_out gql.typed_edge_value);
        ELSE
            SELECT (n_out).id::text AS nid, (e_out).id::text AS eid INTO elem_row
            FROM gql.request(packed_elem_selector) AS t(n_out gql.node_value, e_out gql.edge_value);
        END IF;
        ASSERT elem_row.nid = '1' AND elem_row.eid = '20'
            AND (SELECT hit FROM gql.request(packed_select_exists) AS t(hit boolean))
            AND (SELECT hit1 FROM gql.request(rpad(packed_composite_sort_and_aggs, 2097152, ' ')) AS t(hit1 boolean))
            AND (SELECT hit FROM gql.request(multi_probe_packed) AS t(hit boolean))
            AND (SELECT hit1 FROM gql.request(multi_scope_element_exprs) AS t(hit1 boolean))
            AND (SELECT nid::text = '1' AND elab = 'Step' AND nlabs = ARRAY['Anchor'] AND hit
                 FROM gql.request(packed_metadata_exprs) AS t(nid gql.graphid, elab text, nlabs text[], hit boolean))
            AND (SELECT hit AND cardinality(nids) = 1601 AND cardinality(eids) = 64
                 FROM gql.request(packed_path_exprs) AS t(hit boolean, nids gql.graphid[], eids gql.graphid[]))
            AND CASE WHEN g = 'fixed_product_native' THEN
                (SELECT hit AND (min_node).id::text = '1' FROM gql.request(packed_optional_and_unit)
                    AS t(hit boolean, min_node gql.typed_node_value))
            ELSE
                (SELECT hit AND (min_node).id::text = '1' FROM gql.request(packed_optional_and_unit)
                    AS t(hit boolean, min_node gql.node_value))
            END,
            'packed element expressions, path expressions, and multi-probe inherited identity joins read packed lanes across scopes';
        IF g = 'fixed_product_native' THEN
            refs := ARRAY[
                ROW('anchorRef', gql.pack_node_reference(g, '1'))::gql.parameter,
                ROW('stepRef', gql.pack_edge_reference(g, '20'))::gql.parameter];
            ASSERT (SELECT gql._compare_references(nref, refs[1].value) = 0
                        AND gql._compare_references(eref, refs[2].value) = 0
                        AND gql._compare_references(min_nref, refs[1].value) = 0
                        AND gql._compare_references(max_eref, refs[2].value) = 0
                FROM gql.request(packed_ref_exprs, refs)
                    AS t(nref gql.node_reference, eref gql.edge_reference,
                         min_nref gql.node_reference, max_eref gql.edge_reference)),
                'packed element references read incarnations directly from local and enclosing packed lanes';
            ASSERT (SELECT gql._compare_references(nref, refs[1].value) = 0
                        AND rank_ok AND n_null IS NULL
                        AND cnt_ref_ok AND sum_ref_ok AND avg_ref_ok
                        AND gql._compare_references(min_nref, refs[1].value) = 0
                        AND gql._compare_references(max_eref, refs[2].value) = 0
                        AND gql._compare_references(wide_min_nref, refs[1].value) = 0
                        AND gql._compare_references(wide_max_eref, refs[2].value) = 0
                        AND gql._compare_references(split_unit_nref, refs[1].value) = 0
                FROM gql.request(
                    'MATCH (a:Anchor)-[d0:Step]->(b:Anchor) ' ||
                    'RETURN COALESCE(MIN(NULL), $anchorRef) AS nref, ' ||
                    '(COALESCE(MIN(NULL), $stepRef)).rank = 3 AS rank_ok, ' ||
                    'NULLIF(MIN(NULL), $anchorRef) AS n_null, ' ||
                    'COUNT(COALESCE(NULLIF(a, $anchorRef), b)) = 1 AS cnt_ref_ok, ' ||
                    'SUM(CASE WHEN a = $anchorRef AND d0 = $stepRef THEN 1 ELSE 0 END) = 1 AS sum_ref_ok, ' ||
                    'AVG(CASE WHEN a = $anchorRef AND d0 = $stepRef THEN 1.0 ELSE 0.0 END) = 1.0 AS avg_ref_ok, ' ||
                    'MIN(COALESCE(NULLIF(a, $anchorRef), CASE a WHEN $anchorRef THEN a ELSE $anchorRef END, b)) AS min_nref, ' ||
                    'MAX(CASE WHEN d0 = $stepRef THEN COALESCE($stepRef, d0) ELSE d0 END) AS max_eref, ' ||
                    'MIN(CASE ' ||
                    (SELECT string_agg(format('WHEN d0.rank = %s THEN $anchorRef', i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
                    ' ELSE COALESCE(NULLIF(a, $anchorRef), b) END) AS wide_min_nref, ' ||
                    'MAX(CASE ' ||
                    (SELECT string_agg(format('WHEN d0.rank = %s THEN $stepRef', i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
                    ' ELSE COALESCE(NULLIF(d0, $stepRef), $stepRef) END) AS wide_max_eref, ' ||
                    'COALESCE(CASE ' ||
                    (SELECT string_agg(format('WHEN 0 = %s THEN $anchorRef', i), ' ' ORDER BY i) FROM generate_series(1, 180) i) ||
                    ' ELSE NULL END, MIN(a)) AS split_unit_nref',
                    refs
                ) AS t(nref gql.node_reference, rank_ok boolean, n_null boolean,
                       cnt_ref_ok boolean, sum_ref_ok boolean, avg_ref_ok boolean,
                       min_nref gql.node_reference, max_eref gql.edge_reference,
                       wide_min_nref gql.node_reference, wide_max_eref gql.edge_reference,
                       split_unit_nref gql.node_reference)),
                'null-typed and mixed-reference unit extrema combine cleanly with supplied element reference parameters';
        END IF;
        BEGIN
            PERFORM FROM gql.request('MATCH (:Anchor)-[d0:Step]->(:Anchor) WHERE (d0.rank + 1) = ''a'' RETURN 1 AS v') AS t(v int);
            RAISE EXCEPTION 'expected 42000 for open arithmetic compared with string in %', g;
        EXCEPTION WHEN syntax_error_or_access_rule_violation THEN
            GET STACKED DIAGNOSTICS msg = MESSAGE_TEXT;
            ASSERT msg = 'GQL comparison operands have incompatible types', msg;
        END;
        BEGIN
            PERFORM FROM gql.request('MATCH (:Anchor)-[d0:Step]->(:Anchor) RETURN CASE WHEN TRUE THEN d0.rank + 1 ELSE ''a'' END AS v') AS t(v text);
            RAISE EXCEPTION 'expected 42000 for open arithmetic CASE mixed with string in %', g;
        EXCEPTION WHEN syntax_error_or_access_rule_violation THEN
            GET STACKED DIAGNOSTICS msg = MESSAGE_TEXT;
            ASSERT msg = 'GQL CASE result expressions have incompatible types', msg;
        END;
        BEGIN
            PERFORM FROM gql.request('MATCH (:Anchor)-[d0:Step]->(:Anchor) RETURN COALESCE(NULLIF(d0.rank + 1, 2), ''a'') AS v') AS t(v text);
            RAISE EXCEPTION 'expected 42000 for open numeric NULLIF/COALESCE mixed with string in %', g;
        EXCEPTION WHEN syntax_error_or_access_rule_violation THEN
            GET STACKED DIAGNOSTICS msg = MESSAGE_TEXT;
            ASSERT msg = 'GQL COALESCE result expressions have incompatible types', msg;
        END;
        BEGIN
            PERFORM FROM gql.request('MATCH (:Anchor)-[d0:Step]->(:Anchor) RETURN CASE NULLIF(d0.rank + 1, 0) WHEN ''a'' THEN 1 ELSE 2 END AS v') AS t(v int);
            RAISE EXCEPTION 'expected 42000 for open arithmetic simple CASE selector with string WHEN in %', g;
        EXCEPTION WHEN syntax_error_or_access_rule_violation THEN
            GET STACKED DIAGNOSTICS msg = MESSAGE_TEXT;
            ASSERT msg = 'GQL comparison operands have incompatible types', msg;
        END;
        BEGIN
            PERFORM FROM gql.request('MATCH (:Anchor)-[d0:Step]->(:Anchor) RETURN UPPER(CASE WHEN TRUE THEN d0.rank + 1 ELSE 2 END) AS v') AS t(v text);
            RAISE EXCEPTION 'expected 42000 for UPPER on open numeric CASE in %', g;
        EXCEPTION WHEN syntax_error_or_access_rule_violation THEN
            GET STACKED DIAGNOSTICS msg = MESSAGE_TEXT;
            ASSERT msg = 'GQL string expressions require character string operands', msg;
        END;
        BEGIN
            PERFORM FROM gql.request('MATCH (:Anchor)-[d0:Step]->(:Anchor) WHERE CASE WHEN TRUE THEN d0.rank + 1 ELSE 2 END RETURN 1 AS v') AS t(v int);
            RAISE EXCEPTION 'expected 42000 for open numeric CASE in WHERE in %', g;
        EXCEPTION WHEN syntax_error_or_access_rule_violation THEN
            GET STACKED DIAGNOSTICS msg = MESSAGE_TEXT;
            ASSERT msg = 'GQL Boolean expressions require Boolean operands', msg;
        END;
        BEGIN
            PERFORM FROM gql.request('MATCH (:Anchor)-[d0:Step]->(:Anchor) WHERE EXISTS { MATCH (:Anchor)-[m0:Step]->(:Anchor) RETURN MIN(m0.rank + 1) = ''a'' AS w } RETURN 1 AS v') AS t(v int);
            RAISE EXCEPTION 'expected 42000 for unit MIN of open arithmetic compared with string in %', g;
        EXCEPTION WHEN syntax_error_or_access_rule_violation THEN
            GET STACKED DIAGNOSTICS msg = MESSAGE_TEXT;
            ASSERT msg = 'GQL comparison operands have incompatible types', msg;
        END;
        BEGIN
            PERFORM FROM gql.request('MATCH (:Anchor)-[d0:Step]->(:Anchor) RETURN (CASE WHEN FALSE THEN d0.missing || ''a'' ELSE ''b'' END) + 1 AS v') AS t(v int);
            RAISE EXCEPTION 'expected 42000 for open string CASE in arithmetic in %', g;
        EXCEPTION WHEN syntax_error_or_access_rule_violation THEN
            GET STACKED DIAGNOSTICS msg = MESSAGE_TEXT;
            ASSERT msg = 'GQL arithmetic requires numeric operands', msg;
        END;
        BEGIN
            PERFORM FROM gql.request('MATCH (:Anchor)-[d0:Step]->(:Anchor) RETURN LEFT(''abc'', CASE WHEN FALSE THEN d0.missing || ''a'' ELSE ''b'' END) AS v') AS t(v text);
            RAISE EXCEPTION 'expected 42000 for open string CASE as LEFT length in %', g;
        EXCEPTION WHEN syntax_error_or_access_rule_violation THEN
            GET STACKED DIAGNOSTICS msg = MESSAGE_TEXT;
            ASSERT msg = 'GQL LEFT and RIGHT require a numeric length', msg;
        END;
        ASSERT (SELECT v AND s
            FROM gql.request(
                'MATCH (:Anchor)-[d0:Step]->(:Anchor) WHERE (CASE WHEN FALSE THEN d0.rank ELSE 3 END) = 3 '
                'AND (CASE WHEN FALSE THEN d0.missing ELSE 2 END) + 1 = 3 '
                'AND ((CASE WHEN FALSE THEN (NULL) ELSE NULL END) = ''a'') IS UNKNOWN '
                'RETURN COALESCE(NULLIF(d0.rank + 1, 0), 9) = 4 AS v, ((COALESCE(NULL, NULL) = ''a'') IS UNKNOWN) AS s'
            ) AS t(v boolean, s boolean)),
            'genuinely open conditional arms remain dynamically typed while untyped NULL conditionals preserve context family';
        ASSERT (SELECT a IS NULL AND b IS NULL AND c IS NULL AND o AND i = 7 AND s = 'ok'
            FROM gql.request(
                'MATCH (:Anchor)-[d0:Step]->(:Anchor) '
                'RETURN (MIN(NULL)) AS a, COALESCE(MIN(NULL), NULL) AS b, NULLIF(MIN(NULL), 1) AS c, '
                'COALESCE(MIN(NULL), d0.rank) = 3 AS o, COALESCE(MIN(NULL), 7) AS i, '
                'CASE WHEN FALSE THEN MAX(NULLIF((NULL), 1)) ELSE ''ok'' END AS s'
            ) AS t(a boolean, b boolean, c boolean, o boolean, i numeric, s text)),
            'null-typed unit extrema preserve default boolean projection and sibling conditional result types';
        ASSERT CASE WHEN g = 'fixed_product_native' THEN
            (SELECT same_node AND rank_arith AND unk_cmp AND (node_img).id::text = '1'
             FROM gql.request(
                 'MATCH (a:Anchor)-[d0:Step]->(:Anchor) '
                 'RETURN (COALESCE(MIN(NULL), a) = a) AS same_node, '
                 '(COALESCE(MIN(NULL), d0)).rank = 3 AS has_rank, '
                 '((COALESCE(MIN(NULL), d0)).rank + 1 = 4) AS rank_arith, '
                 '((a = COALESCE(MIN(NULL), NULL)) IS UNKNOWN) AS unk_cmp, '
                 'COALESCE(MIN(NULL), a) AS node_img'
             ) AS t(same_node boolean, has_rank boolean, rank_arith boolean, unk_cmp boolean, node_img gql.typed_node_value)
             WHERE has_rank)
        ELSE
            (SELECT same_node AND rank_arith AND unk_cmp AND (node_img).id::text = '1'
             FROM gql.request(
                 'MATCH (a:Anchor)-[d0:Step]->(:Anchor) '
                 'RETURN (COALESCE(MIN(NULL), a) = a) AS same_node, '
                 '(COALESCE(MIN(NULL), d0)).rank = 3 AS has_rank, '
                 '((COALESCE(MIN(NULL), d0)).rank + 1 = 4) AS rank_arith, '
                 '((a = COALESCE(MIN(NULL), NULL)) IS UNKNOWN) AS unk_cmp, '
                 'COALESCE(MIN(NULL), a) AS node_img'
             ) AS t(same_node boolean, has_rank boolean, rank_arith boolean, unk_cmp boolean, node_img gql.node_value)
             WHERE has_rank)
        END,
            'null-typed unit extrema combine cleanly with element variables in comparisons, property sources, and projections';
        BEGIN
            PERFORM FROM gql.request('MATCH (:Anchor)-[d0:Step]->(:Anchor) RETURN (COALESCE(MIN(NULL), 1) = ''a'') AS v') AS t(v boolean);
            RAISE EXCEPTION 'expected 42000 for COALESCE(MIN(NULL), 1) compared with string in %', g;
        EXCEPTION WHEN syntax_error_or_access_rule_violation THEN
            GET STACKED DIAGNOSTICS msg = MESSAGE_TEXT;
            ASSERT msg = 'GQL comparison operands have incompatible types', msg;
        END;
        BEGIN
            PERFORM FROM gql.request('MATCH (:Anchor)-[d0:Step]->(:Anchor) RETURN (COALESCE(MIN(NULL), d0.rank + 1) = ''a'') AS v') AS t(v boolean);
            RAISE EXCEPTION 'expected 42000 for COALESCE(MIN(NULL), d0.rank + 1) compared with string in %', g;
        EXCEPTION WHEN syntax_error_or_access_rule_violation THEN
            GET STACKED DIAGNOSTICS msg = MESSAGE_TEXT;
            ASSERT msg = 'GQL comparison operands have incompatible types', msg;
        END;
        BEGIN
            PERFORM FROM gql.request('MATCH (a:Anchor)-[d0:Step]->(:Anchor) RETURN (a = COALESCE(MIN(NULL), 1)) AS v') AS t(v boolean);
            RAISE EXCEPTION 'expected 42000 for element compared with COALESCE(MIN(NULL), 1) in %', g;
        EXCEPTION WHEN syntax_error_or_access_rule_violation THEN
            GET STACKED DIAGNOSTICS msg = MESSAGE_TEXT;
            ASSERT msg = 'GQL comparison cannot compare an element reference with a scalar value', msg;
        END;
        BEGIN
            PERFORM FROM gql.request('MATCH (:Anchor)-[d0:Step]->(:Anchor) RETURN (COALESCE(MIN(NULL), NULL)).rank AS v') AS t(v boolean);
            RAISE EXCEPTION 'expected 42000 for property access on COALESCE(MIN(NULL), NULL) in %', g;
        EXCEPTION WHEN syntax_error_or_access_rule_violation THEN
            GET STACKED DIAGNOSTICS msg = MESSAGE_TEXT;
            ASSERT msg = 'GQL property source requires a declared reference type', msg;
        END;
        SELECT * INTO elem_row
        FROM gql.request(
            'MATCH (a:Anchor)-[d0:Step]->(b:Anchor)-[d1:Step]->(c:Anchor) ' ||
            'ORDER BY ' || wide_elem_coalesce || ' ASC ' ||
            'RETURN (COALESCE(' || wide_elem_coalesce || ', a) = b) AS ok'
        ) AS t(ok boolean);
        ASSERT elem_row.ok IS TRUE;
        SELECT * INTO elem_row
        FROM gql.request(
            'MATCH (a:Anchor)-[d0:Step]->(b:Anchor)-[d1:Step]->(c:Anchor) ' ||
            'ORDER BY MIN(' || wide_elem_coalesce || ') ASC, ' ||
            'MAX(' || wide_edge_coalesce || ') DESC, ' ||
            '(MIN(' || wide_elem_coalesce || ') = b AND MAX(' || wide_edge_coalesce || ') = d0) DESC ' ||
            'RETURN (COALESCE(MIN(' || wide_elem_coalesce || '), a) = b) AS ok1, ' ||
            '(COALESCE(MIN(' || wide_edge_coalesce || '), d1)).rank = 3 AS ok2, ' ||
            '(' || wide_edge_coalesce || ').rank = 3 AS ok3, ' ||
            '(COALESCE(NULLIF(' || wide_edge_coalesce || ', d0), MIN(d1), MAX(COALESCE(d0, d1)), MIN(' || wide_edge_coalesce || '))).rank = 3 AS ok4'
        ) AS t(ok1 boolean, ok2 boolean, ok3 boolean, ok4 boolean);
        ASSERT elem_row.ok1 IS TRUE AND elem_row.ok2 IS TRUE AND elem_row.ok3 IS TRUE AND elem_row.ok4 IS TRUE;
        SELECT * INTO elem_row
        FROM gql.request(
            'MATCH (a:Anchor)-[d0:Step]->(b:Anchor) ' ||
            'WHERE (' || med_edge_coalesce || ').rank = 3 AND ' || med_elem_coalesce || ' = b ' ||
            'ORDER BY (' || med_edge_coalesce || ').rank ASC ' ||
            'MATCH (b)-[d1:Step]->(c:Anchor) ' ||
            'WHERE (' || wide_edge_coalesce || ').rank = 3 AND ' || wide_elem_coalesce || ' = b ' ||
            'ORDER BY (' || wide_edge_coalesce || ').rank ASC, ' ||
            'CASE WHEN EXISTS { MATCH (x:Anchor)-[xf:Step]->(x) WHERE xf.rank = 3 RETURN 1 AS ok } THEN d0.rank ELSE d1.rank END ASC ' ||
            'RETURN ELEMENT_ID(b) AS bid, COUNT(*) AS cnt'
        ) AS t(bid text, cnt bigint);
        ASSERT elem_row.bid = '1' AND elem_row.cnt = 1;
        SELECT * INTO elem_row
        FROM gql.request(
            'MATCH (a:Anchor)-[d0:Step]->(b:Anchor) ' ||
            'WHERE (' || med_edge_coalesce || ').rank = 3 AND ' || med_elem_coalesce || ' = b ' ||
            'ORDER BY (' || med_edge_coalesce || ').rank ASC, MIN(d0.rank) + (' || wide_scalar_case || ') ASC ' ||
            'MATCH (b)-[d1:Step]->(c:Anchor) ' ||
            'WHERE (' || wide_edge_coalesce || ').rank = 3 AND ' || wide_elem_coalesce || ' = b ' ||
            'ORDER BY (' || wide_edge_coalesce || ').rank ASC, ' ||
            '(MIN(d0.rank) = 3 AND (' || wide_exists_case || ') = 7) DESC, ' ||
            'MIN(d0.rank) + (' || wide_scalar_case || ') ASC ' ||
            'RETURN ELEMENT_ID(b) AS bid, COUNT(*) AS cnt GROUP BY bid'
        ) AS t(bid text, cnt bigint);
        ASSERT elem_row.bid = '1' AND elem_row.cnt = 1;
        SELECT * INTO elem_row
        FROM gql.request(
            'MATCH (a:Anchor)-[d0:Step]->(b:Anchor)-[d1:Step]->(c:Anchor) ' ||
            'RETURN (' || wide_outer_case || ') AS ok'
        ) AS t(ok boolean);
        ASSERT elem_row.ok IS TRUE;
        SELECT * INTO elem_row
        FROM gql.request(
            'MATCH (a:Anchor)-[d0:Step]->(b:Anchor)-[d1:Step]->(c:Anchor) ' ||
            'ORDER BY (MIN(d0.rank) = 3 AND (' || wide_exists_case || ') = 7) DESC, ' ||
            'MIN(d0.rank) + (CASE ' ||
            (SELECT string_agg(format('WHEN d0.rank = %s THEN %s', i, i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
            ' ELSE (' || wide_scalar_case || ') END) ASC, ' ||
            'CASE WHEN COUNT(a) = 999 THEN 0 ' ||
            (SELECT string_agg(format('WHEN d0.rank = %s THEN %s', i, i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
            ' ELSE (' || wide_scalar_case || ') END ASC, ' ||
            'MIN((CASE WHEN d0.rank = 999 THEN d1 ' ||
            (SELECT string_agg(format('WHEN d0.rank = %s THEN d1', i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
            ' ELSE ' || wide_edge_coalesce || ' END).rank) ASC ' ||
            'RETURN MIN(' || wide_scalar_case || ') = 3 AS ok1, ' ||
            'MAX(' || wide_scalar_case || ') = 3 AS ok2, ' ||
            'SUM(' || wide_numeric_case || ') = 3 AS ok3, ' ||
            'AVG(' || wide_numeric_case || ') = 3 AS ok4, ' ||
            'COUNT(' || wide_scalar_case || ') = 1 AS ok5, ' ||
            'COALESCE(NULLIF(MIN(d0.rank), 3), ' || wide_exists_case || ') = 7 AS ok6, ' ||
            '(MIN(d0.rank) + (CASE ' ||
            (SELECT string_agg(format('WHEN d0.rank = %s THEN %s', i, i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
            ' ELSE (' || wide_scalar_case || ') END)) = 6 AS ok7, ' ||
            '(CASE WHEN COUNT(a) = 999 THEN 0 ' ||
            (SELECT string_agg(format('WHEN d0.rank = %s THEN %s', i, i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
            ' ELSE (' || wide_scalar_case || ') + MIN(d0.rank) END) = 6 AS ok8, ' ||
            '(CASE WHEN COUNT(a) = 999 AND EXISTS { MATCH (x:Anchor)-[xf:Step]->(y:Anchor)-[yf:Step]->(x) WHERE xf.rank = 999 RETURN 1 AS ok } THEN d1 ' ||
            (SELECT string_agg(format('WHEN d0.rank = %s THEN d1', i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
            ' ELSE COALESCE(NULLIF(' || wide_edge_coalesce || ', d1), MIN(' || wide_edge_coalesce || ')) END).rank = 3 AS ok9'
        ) AS t(ok1 boolean, ok2 boolean, ok3 boolean, ok4 boolean, ok5 boolean, ok6 boolean, ok7 boolean, ok8 boolean, ok9 boolean);
        ASSERT elem_row.ok1 IS TRUE AND elem_row.ok2 IS TRUE AND elem_row.ok3 IS TRUE
           AND elem_row.ok4 IS TRUE AND elem_row.ok5 IS TRUE AND elem_row.ok6 IS TRUE
           AND elem_row.ok7 IS TRUE AND elem_row.ok8 IS TRUE AND elem_row.ok9 IS TRUE;
        SELECT * INTO elem_row
        FROM gql.request(
            'MATCH ' || dense_captures || ' ' ||
            'MATCH ' || middle_captures || ' ' ||
            'MATCH ' || inner_captures || ' ' ||
            'ORDER BY ' || packed_wide_elem_coalesce || ' ASC, ' ||
            'MIN(' || packed_wide_elem_coalesce || ') ASC, ' ||
            'MAX(' || packed_wide_edge_coalesce || ') DESC, ' ||
            '(MIN(' || packed_wide_elem_coalesce || ') = m64 AND MAX(' || packed_wide_edge_coalesce || ') = d1600) DESC, ' ||
            '(MIN(d1600.rank) = 3 AND (' || packed_wide_exists_case || ') = 9) DESC, ' ||
            'MIN(d1600.rank) + (' || packed_wide_scalar_case || ') ASC, ' ||
            'CASE WHEN COUNT(c1600) = 999 THEN 0 ' ||
            (SELECT string_agg(format('WHEN d1600.rank = %s THEN %s', i, i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
            ' ELSE (' || packed_wide_scalar_case || ') END ASC, ' ||
            'MIN((CASE WHEN d1600.rank = 999 THEN mf64 ' ||
            (SELECT string_agg(format('WHEN d1600.rank = %s THEN mf64', i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
            ' ELSE ' || packed_wide_edge_coalesce || ' END).rank) ASC ' ||
            'RETURN (COALESCE(MIN(' || packed_wide_elem_coalesce || '), c1600) = m64) AS ok1, ' ||
            '(COALESCE(MIN(' || packed_wide_edge_coalesce || '), d1600)).rank = 3 AS ok2, ' ||
            'MIN(' || packed_wide_scalar_case || ') = 9 AS ok3, ' ||
            'MAX(' || packed_wide_scalar_case || ') = 9 AS ok4, ' ||
            'SUM(' || packed_wide_numeric_case || ') = 9 AS ok5, ' ||
            'AVG(' || packed_wide_numeric_case || ') = 9 AS ok6, ' ||
            'COUNT(' || packed_wide_scalar_case || ') = 1 AS ok7, ' ||
            'COALESCE(NULLIF(MIN(d1600.rank), 3), ' || packed_wide_exists_case || ') = 9 AS ok8, ' ||
            '(' || packed_wide_edge_coalesce || ').rank = 3 AS ok9, ' ||
            '(COALESCE(NULLIF(' || packed_wide_edge_coalesce || ', mf64), MIN(d1600), MAX(COALESCE(mf64, zf64)), MIN(' || packed_wide_edge_coalesce || '))).rank = 3 AS ok10, ' ||
            '(CASE WHEN COUNT(c1600) = 999 AND EXISTS { MATCH (x:Anchor)-[xf:Step]->(y:Anchor)-[yf:Step]->(x) WHERE xf.rank = 999 RETURN 1 AS ok } THEN mf64 ' ||
            (SELECT string_agg(format('WHEN d1600.rank = %s THEN mf64', i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
            ' ELSE COALESCE(NULLIF(' || packed_wide_edge_coalesce || ', mf64), MIN(' || packed_wide_edge_coalesce || ')) END).rank = 3 AS ok11'
        ) AS t(ok1 boolean, ok2 boolean, ok3 boolean, ok4 boolean, ok5 boolean, ok6 boolean, ok7 boolean, ok8 boolean, ok9 boolean, ok10 boolean, ok11 boolean);
        ASSERT elem_row.ok1 IS TRUE AND elem_row.ok2 IS TRUE AND elem_row.ok3 IS TRUE AND elem_row.ok4 IS TRUE
           AND elem_row.ok5 IS TRUE AND elem_row.ok6 IS TRUE AND elem_row.ok7 IS TRUE AND elem_row.ok8 IS TRUE
           AND elem_row.ok9 IS TRUE AND elem_row.ok10 IS TRUE AND elem_row.ok11 IS TRUE;
        SELECT * INTO elem_row
        FROM gql.request(
            'MATCH ' || dense_captures || ' ' ||
            'WHERE (' || packed_med_edge_coalesce || ').rank = 3 AND ' || packed_med_elem_coalesce || ' = c1600 ' ||
            'ORDER BY (' || packed_med_edge_coalesce || ').rank ASC ' ||
            'MATCH ' || middle_captures || ' ' ||
            'MATCH ' || inner_captures || ' ' ||
            'WHERE (' || packed_wide_edge_coalesce || ').rank = 3 AND ' || packed_wide_elem_coalesce || ' = m64 ' ||
            'ORDER BY (' || packed_wide_edge_coalesce || ').rank ASC ' ||
            'RETURN ELEMENT_ID(z64) AS zid, COUNT(*) AS cnt'
        ) AS t(zid text, cnt bigint);
        ASSERT elem_row.zid = '1' AND elem_row.cnt = 1;
        SELECT * INTO elem_row
        FROM gql.request(
            'MATCH ' || dense_captures || ' ' ||
            'WHERE (' || packed_med_edge_coalesce || ').rank = 3 AND ' || packed_med_elem_coalesce || ' = c1600 ' ||
            'ORDER BY (' || packed_med_edge_coalesce || ').rank ASC ' ||
            'MATCH ' || middle_captures || ' ' ||
            'MATCH ' || inner_captures || ' ' ||
            'WHERE (' || packed_wide_edge_coalesce || ').rank = 3 AND ' || packed_wide_elem_coalesce || ' = m64 ' ||
            'ORDER BY (' || packed_wide_edge_coalesce || ').rank ASC, ' ||
            '(MIN(d1600.rank) = 3 AND (' || packed_wide_exists_case || ') = 9) DESC, ' ||
            'MIN(d1600.rank) + (' || packed_wide_scalar_case || ') ASC ' ||
            'RETURN ELEMENT_ID(z64) AS zid, COUNT(*) AS cnt GROUP BY zid'
        ) AS t(zid text, cnt bigint);
        ASSERT elem_row.zid = '1' AND elem_row.cnt = 1;
        SELECT * INTO elem_row
        FROM gql.request(
            'MATCH (a:Anchor)-[d0:Step WHERE d0.rank + ' ||
            (SELECT string_agg(i::text, ' + ' ORDER BY i) FROM generate_series(1, 300) i) ||
            ' = 45153]->(b:Anchor)-[d1:Step]->(c:Anchor) ' ||
            'WHERE 1 + ' || (SELECT string_agg(i::text, ' + ' ORDER BY i) FROM generate_series(2, 300) i) || ' = 45150 ' ||
            'AND d0.rank + ' || (SELECT string_agg(i::text, ' + ' ORDER BY i) FROM generate_series(1, 300) i) || ' = 45153 ' ||
            'AND 2 * ' || (SELECT string_agg('1', ' * ') FROM generate_series(1, 300)) || ' = 2 ' ||
            'AND d0.rank * ' || (SELECT string_agg('1', ' * ') FROM generate_series(1, 300)) || ' = 3 ' ||
            'AND EXISTS { MATCH (x:Anchor)-[xf:Step]->(y:Anchor) WHERE xf.rank + ' ||
            (SELECT string_agg(i::text, ' + ' ORDER BY i) FROM generate_series(1, 300) i) || ' = 45153 ' ||
            'AND xf.rank * ' || (SELECT string_agg('1', ' * ') FROM generate_series(1, 300)) || ' = 3 RETURN x.id AS id } ' ||
            'ORDER BY SUM(1 + (' || wide_numeric_case || ')) + 1 ASC, ' ||
            'MIN(d0.rank + (' || wide_scalar_case || ')) + (CASE WHEN FALSE THEN CAST(''bad'' AS INT) ' ||
            (SELECT string_agg(format('WHEN d0.rank = %s THEN %s', i, i), ' ' ORDER BY i) FROM generate_series(100, 360) i) ||
            ' ELSE 0 END) ASC ' ||
            'RETURN (CASE WHEN d0.rank = 999 THEN d0.rank + ' ||
            (SELECT string_agg(i::text, ' + ' ORDER BY i) FROM generate_series(1, 200) i) || ' ' ||
            (SELECT string_agg(format('WHEN d0.rank = %s THEN %s', i, i), ' ' ORDER BY i) FROM generate_series(100, 260) i) ||
            ' ELSE d0.rank + ' || (SELECT string_agg(i::text, ' + ' ORDER BY i) FROM generate_series(1, 200) i) || ' END) = 20103 AS ok1, ' ||
            '(CASE WHEN FALSE THEN SUM(CAST(''bad'' AS INT)) ' ||
            'WHEN d0.rank = 998 AND EXISTS { MATCH (x:Anchor)-[xf:Step]->(x) WHERE xf.rank = 998 RETURN 1 AS ok } THEN COUNT(d0.rank) ' ||
            (SELECT string_agg(format('WHEN d0.rank = %s THEN %s', i, i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
            ' ELSE SUM(1 + (' || wide_numeric_case || ')) END) = 4 AS ok2, ' ||
            '(CASE WHEN EXISTS { MATCH (x:Anchor)-[xf:Step]->(y:Anchor) WHERE xf.rank = 3 RETURN 1 AS ok } THEN SUM(1 + (' || wide_numeric_case || ')) ' ||
            (SELECT string_agg(format('WHEN d0.rank = %s THEN %s', i, i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
            ' ELSE 0 END) = 4 AS ok3, ' ||
            '(CHAR_LENGTH(ELEMENT_ID(a)) + ' ||
            (SELECT string_agg('d0.rank', ' + ') FROM generate_series(1, 200)) ||
            ' + NULL) IS NULL AS ok4, ' ||
            '(d0.rank + ' || (SELECT string_agg(i::text, ' + ' ORDER BY i) FROM generate_series(1, 300) i) ||
            ' + ' || (SELECT string_agg('COALESCE(d0.rank, 2)', ' + ') FROM generate_series(1, 100)) ||
            ') = 45453 AS ok5, ' ||
            '(d0.rank + ' || (SELECT string_agg(i::text, ' + ' ORDER BY i) FROM generate_series(1, 300) i) ||
            ' + NULL + ' || (SELECT string_agg('COALESCE(d0.rank, 2)', ' + ') FROM generate_series(1, 100)) ||
            ') IS NULL AS ok6'
        ) AS t(ok1 boolean, ok2 boolean, ok3 boolean, ok4 boolean, ok5 boolean, ok6 boolean);
        ASSERT elem_row.ok1 IS TRUE AND elem_row.ok2 IS TRUE AND elem_row.ok3 IS TRUE
           AND elem_row.ok4 IS TRUE AND elem_row.ok5 IS TRUE AND elem_row.ok6 IS TRUE;
        BEGIN
            PERFORM * FROM gql.request(
                'MATCH (a:Anchor)-[d0:Step]->(b:Anchor) ' ||
                'RETURN CASE WHEN d0.rank = 3 THEN d0.rank ELSE ''bad'' END + ' ||
                (SELECT string_agg('-d0.rank', ' + ') FROM generate_series(1, 200)) || ' AS v'
            ) AS t(v text);
            RAISE EXCEPTION 'expected mixed-type CASE seed in captured_lazy_rhs to fail';
        EXCEPTION WHEN syntax_error_or_access_rule_violation THEN
            NULL;
        END;
        BEGIN
            PERFORM * FROM gql.request(
                'MATCH (a:Anchor)-[d0:Step]->(b:Anchor) ' ||
                'RETURN COALESCE(NULLIF(d0.rank, ''bad''), 1) + ' ||
                (SELECT string_agg('-d0.rank', ' + ') FROM generate_series(1, 200)) || ' AS v'
            ) AS t(v text);
            RAISE EXCEPTION 'expected incompatible NULLIF seed in captured_lazy_rhs to fail';
        EXCEPTION WHEN syntax_error_or_access_rule_violation THEN
            NULL;
        END;
        BEGIN
            PERFORM * FROM gql.request(
                'RETURN CASE ' ||
                'WHEN NOT EXISTS { MATCH (a:Anchor) RETURN 1/((1' || repeat('*1', 520) || '*2)-522) AS v } THEN FALSE ' ||
                'WHEN NOT EXISTS { MATCH (a:Anchor) RETURN 1/((1' || repeat('+1', 520) || '+1)-522) AS v } THEN FALSE ' ||
                'ELSE TRUE END AS hit'
            ) AS t(hit boolean);
            RAISE EXCEPTION 'a shared EXISTS plan merged a compacted sum into a compacted product';
        EXCEPTION WHEN division_by_zero THEN
            NULL;
        END;
        ROLLBACK;
        SET LOCAL pg_gql.legacy_vertical_subexpressions = on;
        BEGIN
            PERFORM * FROM gql.request(
                'RETURN CASE ' ||
                'WHEN NOT EXISTS { MATCH (a:Anchor) RETURN 1/((1' || repeat('/1', 520) || '/ -1)-1) AS v } THEN FALSE ' ||
                'WHEN NOT EXISTS { MATCH (a:Anchor) RETURN 1/((1' || repeat('*1', 520) || '*1)-1) AS v } THEN FALSE ' ||
                'ELSE TRUE END AS hit'
            ) AS t(hit boolean);
            RAISE EXCEPTION 'a shared EXISTS plan merged a compacted product into a compacted quotient';
        EXCEPTION WHEN division_by_zero THEN
            NULL;
        END;
        ROLLBACK;
        SET LOCAL pg_gql.legacy_vertical_subexpressions = on;
        BEGIN
            PERFORM * FROM gql.request(
                'RETURN CASE ' ||
                'WHEN NOT EXISTS { MATCH (a:Anchor) RETURN 1/((1' || repeat('*1', 520) || '*2)-1) AS v } THEN FALSE ' ||
                'WHEN NOT EXISTS { MATCH (a:Anchor) RETURN 1/((1' || repeat('*1', 520) || '*1)-1) AS v } THEN FALSE ' ||
                'ELSE TRUE END AS hit'
            ) AS t(hit boolean);
            RAISE EXCEPTION 'a shared EXISTS plan reused the previous compacted product factor';
        EXCEPTION WHEN division_by_zero THEN
            NULL;
        END;
        ROLLBACK;
        SET LOCAL pg_gql.legacy_vertical_subexpressions = on;
        SELECT * INTO elem_row
        FROM gql.request(
            'RETURN CASE ' ||
            'WHEN EXISTS { MATCH (a:Anchor)-[xf:Step]->(b:Anchor) WHERE (1' || repeat('*1', 300) || '*2) = xf.rank RETURN a.id AS id } THEN FALSE ' ||
            'WHEN EXISTS { MATCH (a:Anchor)-[xf:Step]->(b:Anchor) WHERE (1' || repeat('*1', 300) || '*3) = xf.rank RETURN a.id AS id } THEN TRUE ' ||
            'ELSE FALSE END AS ok1, ' ||
            'CASE ' ||
            'WHEN EXISTS { MATCH (a:Anchor)-[xf:Step {rank: 1' || repeat('+1', 300) || '+1}]->(b:Anchor) RETURN a.id AS id } THEN FALSE ' ||
            'WHEN EXISTS { MATCH (a:Anchor)-[xf:Step {rank: 1' || repeat('+1', 300) || '-298}]->(b:Anchor) RETURN a.id AS id } THEN TRUE ' ||
            'ELSE FALSE END AS ok2, ' ||
            'CASE ' ||
            $q$WHEN EXISTS { MATCH (a:Anchor)-[xf:Step]->(b:Anchor) WHERE (''$q$ || repeat($q$||''$q$, 300) || $q$||'x') = xf.tag RETURN a.id AS id } THEN FALSE $q$ ||
            $q$WHEN EXISTS { MATCH (a:Anchor)-[xf:Step]->(b:Anchor) WHERE (''$q$ || repeat($q$||''$q$, 300) || $q$||'s') = xf.tag RETURN a.id AS id } THEN TRUE $q$ ||
            'ELSE FALSE END AS ok3, ' ||
            'CASE ' ||
            $q$WHEN EXISTS { MATCH (a:Anchor)-[xf:Step {tag: ''$q$ || repeat($q$||''$q$, 300) || $q$||'x'}]->(b:Anchor) RETURN a.id AS id } THEN FALSE $q$ ||
            $q$WHEN EXISTS { MATCH (a:Anchor)-[xf:Step {tag: ''$q$ || repeat($q$||''$q$, 300) || $q$||'s'}]->(b:Anchor) RETURN a.id AS id } THEN TRUE $q$ ||
            'ELSE FALSE END AS ok4, ' ||
            'CASE ' ||
            $q$WHEN EXISTS { MATCH (a:Anchor)-[xf:Step]->(b:Anchor) WHERE xf.tag = 'x' RETURN xf.tag$q$ || repeat($q$||''$q$, 300) || $q$||'x' AS s } THEN FALSE $q$ ||
            $q$WHEN EXISTS { MATCH (a:Anchor)-[xf:Step]->(b:Anchor) WHERE xf.tag = 's' RETURN xf.tag$q$ || repeat($q$||''$q$, 300) || $q$||'s' AS s } THEN TRUE $q$ ||
            'ELSE FALSE END AS ok5'
        ) AS t(ok1 boolean, ok2 boolean, ok3 boolean, ok4 boolean, ok5 boolean);
        ASSERT elem_row.ok1 IS TRUE AND elem_row.ok2 IS TRUE AND elem_row.ok3 IS TRUE
           AND elem_row.ok4 IS TRUE AND elem_row.ok5 IS TRUE;
        IF g = 'fixed_product_jsonb' THEN
            BEGIN
                PERFORM gql.execute(
                    g,
                    'MATCH (a:Anchor)-[d0:Step]->(b:Anchor) WHERE d0.rank + ' ||
                    (SELECT string_agg(i::text, ' + ' ORDER BY i) FROM generate_series(1, 200) i) ||
                    ' = 20103 DELETE d0'
                );
                RAISE EXCEPTION 'expected >320-term write predicate to fail';
            EXCEPTION WHEN program_limit_exceeded THEN
                NULL;
            END;
            BEGIN
                PERFORM gql.execute(
                    g,
                    'MATCH (a:Anchor)-[d0:Step]->(b:Anchor) WHERE 1 + ' ||
                    (SELECT string_agg(i::text, ' + ' ORDER BY i) FROM generate_series(2, 200) i) ||
                    ' + d0.rank = 20103 DELETE d0'
                );
                RAISE EXCEPTION 'expected >320-term folded-literal write predicate to fail';
            EXCEPTION WHEN program_limit_exceeded THEN
                NULL;
            END;
            BEGIN
                PERFORM gql.execute(
                    g,
                    $q$MATCH (a:Anchor)-[d0:Step]->(b:Anchor) WHERE ''$q$ ||
                    repeat($q$||''$q$, 300) || $q$||'s' = d0.tag DELETE d0$q$
                );
                RAISE EXCEPTION 'expected >320-term folded-concat write predicate to fail';
            EXCEPTION WHEN program_limit_exceeded THEN
                NULL;
            END;
        END IF;
        IF g = 'fixed_product_native' THEN
            SELECT (n1).id::text AS id1, (n2).id::text AS id2, (n3).id::text AS id3, (n4).id::text AS id4,
                   (e1).id::text AS eid1, (e2).id::text AS eid2
            INTO elem_row
            FROM gql.request(
                'MATCH (a:Anchor)-[d0:Step]->(b:Anchor)-[d1:Step]->(c:Anchor) ' ||
                'RETURN DISTINCT ' || wide_elem_coalesce || ' AS n1, ' ||
                'MIN(' || wide_elem_coalesce || ') AS n2, ' ||
                'COALESCE(NULLIF(' || wide_elem_coalesce || ', b), MIN(a), MAX(COALESCE(b, c)), MIN(' || wide_elem_coalesce || ')) AS n3, ' ||
                'CASE WHEN (' || wide_scalar_case || ') = 999 AND EXISTS { MATCH (x:Anchor)-[xf:Step]->(y:Anchor)-[yf:Step]->(x) WHERE xf.rank = 999 RETURN 1 AS ok } THEN a ' ||
                (SELECT string_agg(format('WHEN d0.rank = %s THEN a', i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
                ' ELSE MIN(COALESCE(' || wide_elem_coalesce || ', b, c)) END AS n4, ' ||
                'COALESCE(NULLIF(' || wide_edge_coalesce || ', d0), MIN(d1), MAX(COALESCE(d0, d1))) AS e1, ' ||
                'CASE WHEN (' || wide_scalar_case || ') = 999 AND EXISTS { MATCH (x:Anchor)-[xf:Step]->(y:Anchor)-[yf:Step]->(x) WHERE xf.rank = 999 RETURN 1 AS ok } THEN d1 ' ||
                (SELECT string_agg(format('WHEN d0.rank = %s THEN d1', i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
                ' ELSE MIN(' || wide_edge_coalesce || ') END AS e2 ' ||
                'ORDER BY n1 ASC, n2 ASC, n3 ASC, n4 ASC, e1 ASC, e2 ASC'
            ) AS t(n1 gql.typed_node_value, n2 gql.typed_node_value, n3 gql.typed_node_value, n4 gql.typed_node_value,
                   e1 gql.typed_edge_value, e2 gql.typed_edge_value);
            ASSERT elem_row.id1 = '1' AND elem_row.id2 = '1' AND elem_row.id3 = '1' AND elem_row.id4 = '1'
               AND elem_row.eid1 = '20' AND elem_row.eid2 = '20';
            SELECT (n1).id::text AS id1, (n2).id::text AS id2, (n3).id::text AS id3, (n4).id::text AS id4,
                   (e1).id::text AS eid1, (e2).id::text AS eid2
            INTO elem_row
            FROM gql.request(
                'MATCH ' || dense_captures || ' ' ||
                'MATCH ' || middle_captures || ' ' ||
                'MATCH ' || inner_captures || ' ' ||
                'RETURN DISTINCT ' || packed_wide_elem_coalesce || ' AS n1, ' ||
                'MIN(' || packed_wide_elem_coalesce || ') AS n2, ' ||
                'COALESCE(NULLIF(' || packed_wide_elem_coalesce || ', m64), MIN(c1600), MAX(COALESCE(m64, z64)), MIN(' || packed_wide_elem_coalesce || ')) AS n3, ' ||
                'CASE WHEN (' || packed_wide_scalar_case || ') = 999 AND EXISTS { MATCH (x:Anchor)-[xf:Step]->(y:Anchor)-[yf:Step]->(x) WHERE xf.rank = 999 RETURN 1 AS ok } THEN c1600 ' ||
                (SELECT string_agg(format('WHEN d1600.rank = %s THEN c1600', i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
                ' ELSE MIN(COALESCE(' || packed_wide_elem_coalesce || ', m64, z64)) END AS n4, ' ||
                'COALESCE(NULLIF(' || packed_wide_edge_coalesce || ', mf64), MIN(d1600), MAX(COALESCE(mf64, zf64))) AS e1, ' ||
                'CASE WHEN (' || packed_wide_scalar_case || ') = 999 AND EXISTS { MATCH (x:Anchor)-[xf:Step]->(y:Anchor)-[yf:Step]->(x) WHERE xf.rank = 999 RETURN 1 AS ok } THEN d1600 ' ||
                (SELECT string_agg(format('WHEN d1600.rank = %s THEN d1600', i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
                ' ELSE MIN(' || packed_wide_edge_coalesce || ') END AS e2 ' ||
                'ORDER BY n1 ASC, n2 ASC, n3 ASC, n4 ASC, e1 ASC, e2 ASC'
            ) AS t(n1 gql.typed_node_value, n2 gql.typed_node_value, n3 gql.typed_node_value, n4 gql.typed_node_value,
                   e1 gql.typed_edge_value, e2 gql.typed_edge_value);
            ASSERT elem_row.id1 = '1' AND elem_row.id2 = '1' AND elem_row.id3 = '1' AND elem_row.id4 = '1'
               AND elem_row.eid1 = '20' AND elem_row.eid2 = '20';
            ASSERT (SELECT gql._compare_references(n1, refs[1].value) = 0
                       AND gql._compare_references(n2, refs[1].value) = 0
                       AND gql._compare_references(n3, refs[1].value) = 0
                       AND gql._compare_references(n4, refs[1].value) = 0
                       AND gql._compare_references(e1, refs[2].value) = 0
                       AND gql._compare_references(e2, refs[2].value) = 0
                FROM gql.request(
                    'MATCH ' || dense_captures || ' ' ||
                    'MATCH ' || middle_captures || ' ' ||
                    'MATCH ' || inner_captures || ' ' ||
                    'RETURN ' || packed_wide_elem_coalesce || ' AS n1, ' ||
                    'MIN(' || packed_wide_elem_coalesce || ') AS n2, ' ||
                    'COALESCE(NULLIF(' || packed_wide_elem_coalesce || ', m64), MIN(c1600), MAX(COALESCE(m64, z64)), MIN(' || packed_wide_elem_coalesce || ')) AS n3, ' ||
                    'CASE WHEN (' || packed_wide_scalar_case || ') = 999 AND EXISTS { MATCH (x:Anchor)-[xf:Step]->(y:Anchor)-[yf:Step]->(x) WHERE xf.rank = 999 RETURN 1 AS ok } THEN c1600 ' ||
                    (SELECT string_agg(format('WHEN d1600.rank = %s THEN c1600', i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
                    ' ELSE MIN(COALESCE(' || packed_wide_elem_coalesce || ', m64, z64)) END AS n4, ' ||
                    'COALESCE(NULLIF(' || packed_wide_edge_coalesce || ', mf64), MIN(d1600), MAX(COALESCE(mf64, zf64))) AS e1, ' ||
                    'CASE WHEN (' || packed_wide_scalar_case || ') = 999 AND EXISTS { MATCH (x:Anchor)-[xf:Step]->(y:Anchor)-[yf:Step]->(x) WHERE xf.rank = 999 RETURN 1 AS ok } THEN d1600 ' ||
                    (SELECT string_agg(format('WHEN d1600.rank = %s THEN d1600', i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
                    ' ELSE MIN(' || packed_wide_edge_coalesce || ') END AS e2'
                ) AS t(n1 gql.node_reference, n2 gql.node_reference, n3 gql.node_reference, n4 gql.node_reference,
                       e1 gql.edge_reference, e2 gql.edge_reference));
            ASSERT (SELECT (n1).id::text = '1' AND gql._compare_references(n2, refs[1].value) = 0
                       AND v1 = 7 AND gql._compare_references(n3, refs[1].value) = 0
                       AND gql._compare_references(n4, refs[1].value) = 0
                       AND v2 = 9 AND gql._compare_references(n5, refs[1].value) = 0
                FROM gql.request(
                    'MATCH (a:Anchor)-[d0:Step]->(b:Anchor)-[d1:Step]->(c:Anchor) ' ||
                    'RETURN COALESCE(CASE MIN(d0.rank) ' ||
                    (SELECT string_agg(format('WHEN %s THEN (NULL)', i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
                    ' ELSE NULL END, MIN(a)) AS n1, ' ||
                    'COALESCE(CASE COUNT(d0) ' ||
                    (SELECT string_agg(format('WHEN %s THEN (NULL)', i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
                    ' ELSE NULL END, MIN(a)) AS n2, ' ||
                    'CASE CASE WHEN MIN(d0.rank) > 0 THEN $anchorRef ELSE $anchorRef END ' ||
                    (SELECT string_agg(format('WHEN IS NOT NULL THEN %s', i), ' ' ORDER BY i) FROM generate_series(7, 186) i) ||
                    ' ELSE 0 END AS v1, ' ||
                    'CASE MIN(d0.rank) ' ||
                    (SELECT string_agg(format('WHEN %s THEN %s', i, CASE WHEN i % 2 = 0 THEN '$anchorRef' ELSE 'NULL' END), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
                    ' ELSE $anchorRef END AS n3, ' ||
                    'CASE CASE WHEN MIN(d0.rank) > 0 THEN $anchorRef ELSE $anchorRef END ' ||
                    (SELECT string_agg(format('WHEN $anchorRef THEN %s', CASE WHEN i % 2 = 1 THEN '$anchorRef' ELSE 'NULL' END), ' ' ORDER BY i) FROM generate_series(1, 180) i) ||
                    ' ELSE NULL END AS n4, ' ||
                    'CASE CASE WHEN MIN(d0.rank) > 0 THEN $anchorRef ELSE $anchorRef END ' ||
                    'WHEN $anchorRef THEN CAST(9 AS INTEGER) ' ||
                    (SELECT string_agg(format('WHEN $anchorRef THEN %s', i), ' ' ORDER BY i) FROM generate_series(10, 189) i) ||
                    ' ELSE 0 END AS v2, ' ||
                    'CASE CASE WHEN CAST(1 AS INTEGER) = 1 THEN $anchorRef ELSE $anchorRef END ' ||
                    (SELECT string_agg(format('WHEN $anchorRef THEN %s', CASE WHEN i % 2 = 1 THEN '$anchorRef' ELSE 'NULL' END), ' ' ORDER BY i) FROM generate_series(1, 180) i) ||
                    ' ELSE NULL END AS n5',
                    refs
                ) AS t(n1 gql.typed_node_value, n2 gql.node_reference,
                       v1 numeric, n3 gql.node_reference, n4 gql.node_reference,
                       v2 numeric, n5 gql.node_reference));
        ELSE
            ASSERT (SELECT (n1).id::text = '1'
                FROM gql.request(
                    'MATCH (a:Anchor)-[d0:Step]->(b:Anchor)-[d1:Step]->(c:Anchor) ' ||
                    'RETURN COALESCE(CASE COUNT(d0) ' ||
                    (SELECT string_agg(format('WHEN %s THEN (NULL)', i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
                    ' ELSE NULL END, MIN(a)) AS n1'
                ) AS t(n1 gql.node_value));
            SELECT (n1).id::text AS id1, (n2).id::text AS id2, (n3).id::text AS id3, (n4).id::text AS id4,
                   (e1).id::text AS eid1, (e2).id::text AS eid2
            INTO elem_row
            FROM gql.request(
                'MATCH (a:Anchor)-[d0:Step]->(b:Anchor)-[d1:Step]->(c:Anchor) ' ||
                'RETURN DISTINCT ' || wide_elem_coalesce || ' AS n1, ' ||
                'MIN(' || wide_elem_coalesce || ') AS n2, ' ||
                'COALESCE(NULLIF(' || wide_elem_coalesce || ', b), MIN(a), MAX(COALESCE(b, c)), MIN(' || wide_elem_coalesce || ')) AS n3, ' ||
                'CASE WHEN (' || wide_scalar_case || ') = 999 AND EXISTS { MATCH (x:Anchor)-[xf:Step]->(y:Anchor)-[yf:Step]->(x) WHERE xf.rank = 999 RETURN 1 AS ok } THEN a ' ||
                (SELECT string_agg(format('WHEN d0.rank = %s THEN a', i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
                ' ELSE MIN(COALESCE(' || wide_elem_coalesce || ', b, c)) END AS n4, ' ||
                'COALESCE(NULLIF(' || wide_edge_coalesce || ', d0), MIN(d1), MAX(COALESCE(d0, d1))) AS e1, ' ||
                'CASE WHEN (' || wide_scalar_case || ') = 999 AND EXISTS { MATCH (x:Anchor)-[xf:Step]->(y:Anchor)-[yf:Step]->(x) WHERE xf.rank = 999 RETURN 1 AS ok } THEN d1 ' ||
                (SELECT string_agg(format('WHEN d0.rank = %s THEN d1', i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
                ' ELSE MIN(' || wide_edge_coalesce || ') END AS e2 ' ||
                'ORDER BY n1 ASC, n2 ASC, n3 ASC, n4 ASC, e1 ASC, e2 ASC'
            ) AS t(n1 gql.node_value, n2 gql.node_value, n3 gql.node_value, n4 gql.node_value,
                   e1 gql.edge_value, e2 gql.edge_value);
            ASSERT elem_row.id1 = '1' AND elem_row.id2 = '1' AND elem_row.id3 = '1' AND elem_row.id4 = '1'
               AND elem_row.eid1 = '20' AND elem_row.eid2 = '20';
            SELECT (n1).id::text AS id1, (n2).id::text AS id2, (n3).id::text AS id3, (n4).id::text AS id4,
                   (e1).id::text AS eid1, (e2).id::text AS eid2
            INTO elem_row
            FROM gql.request(
                'MATCH ' || dense_captures || ' ' ||
                'MATCH ' || middle_captures || ' ' ||
                'MATCH ' || inner_captures || ' ' ||
                'RETURN DISTINCT ' || packed_wide_elem_coalesce || ' AS n1, ' ||
                'MIN(' || packed_wide_elem_coalesce || ') AS n2, ' ||
                'COALESCE(NULLIF(' || packed_wide_elem_coalesce || ', m64), MIN(c1600), MAX(COALESCE(m64, z64)), MIN(' || packed_wide_elem_coalesce || ')) AS n3, ' ||
                'CASE WHEN (' || packed_wide_scalar_case || ') = 999 AND EXISTS { MATCH (x:Anchor)-[xf:Step]->(y:Anchor)-[yf:Step]->(x) WHERE xf.rank = 999 RETURN 1 AS ok } THEN c1600 ' ||
                (SELECT string_agg(format('WHEN d1600.rank = %s THEN c1600', i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
                ' ELSE MIN(COALESCE(' || packed_wide_elem_coalesce || ', m64, z64)) END AS n4, ' ||
                'COALESCE(NULLIF(' || packed_wide_edge_coalesce || ', mf64), MIN(d1600), MAX(COALESCE(mf64, zf64))) AS e1, ' ||
                'CASE WHEN (' || packed_wide_scalar_case || ') = 999 AND EXISTS { MATCH (x:Anchor)-[xf:Step]->(y:Anchor)-[yf:Step]->(x) WHERE xf.rank = 999 RETURN 1 AS ok } THEN d1600 ' ||
                (SELECT string_agg(format('WHEN d1600.rank = %s THEN d1600', i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
                ' ELSE MIN(' || packed_wide_edge_coalesce || ') END AS e2 ' ||
                'ORDER BY n1 ASC, n2 ASC, n3 ASC, n4 ASC, e1 ASC, e2 ASC'
            ) AS t(n1 gql.node_value, n2 gql.node_value, n3 gql.node_value, n4 gql.node_value,
                   e1 gql.edge_value, e2 gql.edge_value);
            ASSERT elem_row.id1 = '1' AND elem_row.id2 = '1' AND elem_row.id3 = '1' AND elem_row.id4 = '1'
               AND elem_row.eid1 = '20' AND elem_row.eid2 = '20';
        END IF;
        ASSERT (SELECT hit
            FROM gql.request(
                'ORDER BY CASE ' ||
                (SELECT string_agg(format('WHEN 0 = %s THEN %s', i, i), ' ' ORDER BY i) FROM generate_series(1, 180) i) ||
                ' ELSE 1 END ASC LIMIT 1 ' ||
                'MATCH (a:Anchor)-[d0:Step]->(b:Anchor)-[d1:Step]->(c:Anchor) ' ||
                'WHERE EXISTS { ORDER BY ' || wide_elem_coalesce || ', ' ||
                'MIN(' || wide_elem_coalesce || '), MIN(' || wide_scalar_case || '), ' ||
                'CASE WHEN (' || wide_scalar_case || ') = 999 AND EXISTS { MATCH (x:Anchor)-[xf:Step]->(y:Anchor)-[yf:Step]->(x) WHERE xf.rank = 999 RETURN 1 AS ok } THEN 1 ' ||
                (SELECT string_agg(format('WHEN d0.rank = %s THEN %s', i, i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
                ' ELSE d0.rank END LIMIT 1 MATCH (z:Anchor) RETURN 1 AS ok } ' ||
                'AND EXISTS { ORDER BY MIN(' || wide_elem_coalesce || ') LIMIT 1 ' ||
                'ORDER BY ' || wide_elem_coalesce || ', MIN(' || wide_scalar_case || '), ' ||
                'CASE WHEN (' || wide_scalar_case || ') = 999 AND EXISTS { MATCH (x:Anchor)-[xf:Step]->(y:Anchor)-[yf:Step]->(x) WHERE xf.rank = 999 RETURN 1 AS ok } THEN 1 ' ||
                (SELECT string_agg(format('WHEN d0.rank = %s THEN %s', i, i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
                ' ELSE d0.rank END LIMIT 1 MATCH (z:Anchor) RETURN 1 AS ok } ' ||
                'ORDER BY (MIN(a) = CASE ' ||
                (SELECT string_agg(format('WHEN 0 = %s THEN (NULL)', i), ' ' ORDER BY i) FROM generate_series(1, 180) i) ||
                ' ELSE NULL END) ASC ' ||
                'RETURN (COALESCE(CASE ' ||
                (SELECT string_agg(format('WHEN 0 = %s THEN (NULL)', i), ' ' ORDER BY i) FROM generate_series(1, 180) i) ||
                ' ELSE NULL END, MIN(d0))).rank = 3 AND ' ||
                '(COALESCE(CASE ' ||
                (SELECT string_agg(format('WHEN 0 = %s THEN (NULL)', i), ' ' ORDER BY i) FROM generate_series(1, 180) i) ||
                ' ELSE NULL END, MIN(a)) = MIN(b)) AS hit'
            ) AS t(hit boolean));
        ASSERT (SELECT hit AND v = 11 AND v_elem = 13 AND v_elem_hybrid = 15
            FROM gql.request(
                'MATCH (a:Anchor)-[d0:Step]->(b:Anchor)-[d1:Step]->(c:Anchor) ' ||
                'WHERE CASE CASE WHEN CAST(1 AS INTEGER) = 1 THEN a ELSE b END ' ||
                (SELECT string_agg('WHEN b, c THEN true', ' ') FROM generate_series(1, 180)) ||
                ' ELSE false END ' ||
                'RETURN true AS hit, ' ||
                'CASE COUNT(d0) ' ||
                'WHEN CAST(99 AS INTEGER) THEN 0 ' ||
                (SELECT string_agg(format('WHEN %s THEN %s', i, i), ' ' ORDER BY i) FROM generate_series(100, 280) i) ||
                ' ELSE 11 END AS v, ' ||
                'CASE MIN(a) ' ||
                (SELECT string_agg(format('WHEN IS NOT NULL THEN %s', i), ' ' ORDER BY i) FROM generate_series(13, 192) i) ||
                ' ELSE 0 END AS v_elem, ' ||
                'CASE MIN(a) ' ||
                'WHEN IS NOT NULL THEN CAST(15 AS INTEGER) ' ||
                (SELECT string_agg(format('WHEN IS NOT NULL THEN %s', i), ' ' ORDER BY i) FROM generate_series(16, 195) i) ||
                ' ELSE 0 END AS v_elem_hybrid'
            ) AS t(hit boolean, v numeric, v_elem numeric, v_elem_hybrid numeric));
        ASSERT (SELECT hit
            FROM gql.request(
                'MATCH ' || dense_captures || ' ' ||
                'WHERE EXISTS { MATCH ' || middle_captures || ' ' ||
                'WHERE EXISTS { ORDER BY CASE WHEN COUNT(c1600) = 999 THEN d1600.rank ' ||
                (SELECT string_agg(format('WHEN d%s.rank = 999 THEN mf64.rank', i), ' ' ORDER BY i) FROM generate_series(1, 260) i) ||
                ' ELSE mf64.rank END ASC LIMIT 1 ' ||
                'MATCH ' || inner_captures || ' ' ||
                'ORDER BY CASE WHEN MIN(d1600.rank) = 999 THEN d1600.rank ' ||
                (SELECT string_agg(format('WHEN d%s.rank = 999 THEN zf64.rank', i), ' ' ORDER BY i) FROM generate_series(1, 260) i) ||
                ' ELSE zf64.rank END ASC ' ||
                'RETURN 1 AS ok } RETURN 1 AS ok } ' ||
                'ORDER BY CASE WHEN COUNT(d1600) = 999 THEN d1.rank ' ||
                (SELECT string_agg(format('WHEN d%s.rank = 999 THEN d1600.rank', i), ' ' ORDER BY i) FROM generate_series(1, 260) i) ||
                ' ELSE d1600.rank END ASC ' ||
                'RETURN TRUE AS hit'
            ) AS t(hit boolean));
        ASSERT (SELECT ok1 AND ok2 AND ok3 AND ok4
            FROM gql.request(
                'MATCH ' || dense_captures || ' ' ||
                'MATCH ' || middle_captures || ' ' ||
                'MATCH ' || inner_captures || ' ' ||
                'WHERE EXISTS { SELECT 1 AS ok FROM CURRENT_GRAPH { ' ||
                'MATCH ' || inner_captures || ' ' ||
                'ORDER BY (' || packed_wide_numeric_case || ') ASC ' ||
                'RETURN (' || packed_wide_numeric_case || ') AS k, ' ||
                '(' || packed_wide_exists_case || ') AS ek, ' ||
                'COUNT(' || packed_wide_scalar_case || ') AS cnt, ' ||
                'COUNT(DISTINCT CASE WHEN d1600.rank = 999 THEN mf64.rank ' ||
                (SELECT string_agg(format('WHEN d%s.rank = 999 THEN zf64.rank', i), ' ' ORDER BY i) FROM generate_series(1, 180) i) ||
                ' ELSE zf64.rank END) AS dcnt, ' ||
                'SUM(' || packed_wide_numeric_case || ') AS sm, ' ||
                'AVG(' || packed_wide_numeric_case || ') AS av, ' ||
                'MIN(CASE WHEN d1600.rank = 999 THEN 0 ' ||
                (SELECT string_agg(format('WHEN d%s.rank = 999 THEN %s', i, i), ' ' ORDER BY i) FROM generate_series(1, 180) i) ||
                ' WHEN zf64.rank = 3 THEN 3 ELSE 0 END) AS mn, ' ||
                'MAX(' || packed_wide_numeric_case || ') AS mx ' ||
                'GROUP BY k, ek, CASE WHEN d1600.rank = 999 THEN 0 ' ||
                (SELECT string_agg(format('WHEN d%s.rank = 999 THEN %s', i, i), ' ' ORDER BY i) FROM generate_series(1, 180) i) ||
                ' ELSE (' || packed_wide_numeric_case || ') END ' ||
                'ORDER BY k ASC, CASE WHEN d1600.rank = 999 THEN 0 ' ||
                (SELECT string_agg(format('WHEN d%s.rank = 999 THEN %s', i, i), ' ' ORDER BY i) FROM generate_series(1, 180) i) ||
                ' ELSE (' || packed_wide_numeric_case || ') END DESC, ' ||
                'MAX(CASE WHEN d1600.rank = 999 THEN mf64.rank ' ||
                (SELECT string_agg(format('WHEN d%s.rank = 999 THEN zf64.rank', i), ' ' ORDER BY i) FROM generate_series(1, 180) i) ||
                ' ELSE zf64.rank END) ASC ' ||
                '} WHERE k = 9 AND ek = 9 AND cnt = 1 AND dcnt = 1 AND sm = 9 AND av = 9 AND mn = 3 AND mx = 9 } ' ||
                'AND EXISTS { MATCH ' || inner_captures || ' ' ||
                'RETURN (' || packed_wide_numeric_case || ') AS k, ' ||
                'MIN(' || packed_wide_scalar_case || ') AS mn, ' ||
                'MAX(' || packed_wide_scalar_case || ') AS mx ' ||
                'GROUP BY k, CASE WHEN d1600.rank = 999 THEN 0 ' ||
                (SELECT string_agg(format('WHEN d%s.rank = 999 THEN %s', i, i), ' ' ORDER BY i) FROM generate_series(1, 180) i) ||
                ' ELSE (' || packed_wide_numeric_case || ') END ' ||
                'ORDER BY MIN(' || packed_wide_scalar_case || ') ASC, ' ||
                'MAX(' || packed_wide_scalar_case || ') DESC } ' ||
                'AND EXISTS { SELECT 1 AS ok FROM CURRENT_GRAPH { ' ||
                'MATCH ' || inner_captures || ' ' ||
                'RETURN (0.0e0 + d1600.rank + ' || (SELECT string_agg(format('d%s.rank + mf64.rank + zf64.rank', (i % 10) + 1), ' + ' ORDER BY i) FROM generate_series(1, 100) i) || ') AS ak, ' ||
                'CHAR_LENGTH(d1600.tag || ' || (SELECT string_agg(format('d%s.tag || mf64.tag || zf64.tag', (i % 10) + 1), ' || ' ORDER BY i) FROM generate_series(1, 100) i) || ') AS clen, ' ||
                'SUM(0.0e0 + d1600.rank + ' || (SELECT string_agg(format('d%s.rank + mf64.rank + zf64.rank', (i % 10) + 1), ' + ' ORDER BY i) FROM generate_series(1, 100) i) || ') AS asm, ' ||
                'AVG(0.0e0 + d1600.rank + ' || (SELECT string_agg(format('d%s.rank + mf64.rank + zf64.rank', (i % 10) + 1), ' + ' ORDER BY i) FROM generate_series(1, 100) i) || ') AS aav, ' ||
                'MIN(0.0e0 + d1600.rank + ' || (SELECT string_agg(format('d%s.rank + mf64.rank + zf64.rank', (i % 10) + 1), ' + ' ORDER BY i) FROM generate_series(1, 100) i) || ') AS amin, ' ||
                'MAX(0.0e0 + d1600.rank + ' || (SELECT string_agg(format('d%s.rank + mf64.rank + zf64.rank', (i % 10) + 1), ' + ' ORDER BY i) FROM generate_series(1, 100) i) || ') AS amax, ' ||
                'COUNT(DISTINCT 0.0e0 + d1600.rank + ' || (SELECT string_agg(format('d%s.rank + mf64.rank + zf64.rank', (i % 10) + 1), ' + ' ORDER BY i) FROM generate_series(1, 100) i) || ') AS acnt, ' ||
                'SUM(CASE WHEN (d1600.rank + ' || (SELECT string_agg(format('d%s.rank + mf64.rank + zf64.rank', (i % 10) + 1), ' + ' ORDER BY i) FROM generate_series(1, 100) i) || ') = 903 THEN 903 ELSE 0 END) AS esm, ' ||
                'SUM(' || (SELECT string_agg(i::text, ' + ' ORDER BY i) FROM generate_series(1, 300) i) ||
                ' + ' || (SELECT string_agg('CASE WHEN mf64.rank = 3 THEN 3 ELSE 0 END + CASE WHEN zf64.rank = 3 THEN 3 ELSE 0 END', ' + ') FROM generate_series(1, 50)) || ') AS lsm, ' ||
                'COUNT(DISTINCT d1600.tag || ' || (SELECT string_agg(format('d%s.tag || mf64.tag || zf64.tag', (i % 10) + 1), ' || ' ORDER BY i) FROM generate_series(1, 100) i) || ') AS ccnt, ' ||
                'MIN(d1600.tag || ' || (SELECT string_agg(format('d%s.tag || mf64.tag || zf64.tag', (i % 10) + 1), ' || ' ORDER BY i) FROM generate_series(1, 100) i) || ') AS cmin, ' ||
                'MAX(d1600.tag || ' || (SELECT string_agg(format('d%s.tag || mf64.tag || zf64.tag', (i % 10) + 1), ' || ' ORDER BY i) FROM generate_series(1, 100) i) || ') AS cmax ' ||
                'GROUP BY (0.0e0 + d1600.rank + ' || (SELECT string_agg(format('d%s.rank + mf64.rank + zf64.rank', (i % 10) + 1), ' + ' ORDER BY i) FROM generate_series(1, 100) i) || '), ' ||
                'CASE WHEN (d1600.rank + ' || (SELECT string_agg(format('d%s.rank + mf64.rank + zf64.rank', (i % 10) + 1), ' + ' ORDER BY i) FROM generate_series(1, 100) i) || ') = 903 THEN 903 ELSE 0 END, ' ||
                'clen, ' ||
                '(' || (SELECT string_agg(i::text, ' + ' ORDER BY i) FROM generate_series(1, 300) i) ||
                ' + ' || (SELECT string_agg('CASE WHEN mf64.rank = 3 THEN 3 ELSE 0 END + CASE WHEN zf64.rank = 3 THEN 3 ELSE 0 END', ' + ') FROM generate_series(1, 50)) || '), ' ||
                '(d1600.tag || ' || (SELECT string_agg(format('d%s.tag || mf64.tag || zf64.tag', (i % 10) + 1), ' || ' ORDER BY i) FROM generate_series(1, 100) i) || ') ' ||
                'ORDER BY (0.0e0 + d1600.rank + ' || (SELECT string_agg(format('d%s.rank + mf64.rank + zf64.rank', (i % 10) + 1), ' + ' ORDER BY i) FROM generate_series(1, 100) i) || ') ASC, ' ||
                'CASE WHEN (d1600.rank + ' || (SELECT string_agg(format('d%s.rank + mf64.rank + zf64.rank', (i % 10) + 1), ' + ' ORDER BY i) FROM generate_series(1, 100) i) || ') = 903 THEN 903 ELSE 0 END ASC, ' ||
                'clen ASC, ' ||
                '(' || (SELECT string_agg(i::text, ' + ' ORDER BY i) FROM generate_series(1, 300) i) ||
                ' + ' || (SELECT string_agg('CASE WHEN mf64.rank = 3 THEN 3 ELSE 0 END + CASE WHEN zf64.rank = 3 THEN 3 ELSE 0 END', ' + ') FROM generate_series(1, 50)) || ') DESC, ' ||
                '(d1600.tag || ' || (SELECT string_agg(format('d%s.tag || mf64.tag || zf64.tag', (i % 10) + 1), ' || ' ORDER BY i) FROM generate_series(1, 100) i) || ') ASC, ' ||
                'MAX(0.0e0 + d1600.rank + ' || (SELECT string_agg(format('d%s.rank + mf64.rank + zf64.rank', (i % 10) + 1), ' + ' ORDER BY i) FROM generate_series(1, 100) i) || ') ASC, ' ||
                'AVG(' || (SELECT string_agg(i::text, ' + ' ORDER BY i) FROM generate_series(1, 300) i) ||
                ' + ' || (SELECT string_agg('CASE WHEN mf64.rank = 3 THEN 3 ELSE 0 END + CASE WHEN zf64.rank = 3 THEN 3 ELSE 0 END', ' + ') FROM generate_series(1, 50)) || ') DESC ' ||
                '} WHERE ak = 903 AND clen = 301 AND asm = 903 AND aav = 903 AND amin = 903 AND amax = 903 AND acnt = 1 AND esm = 903 AND lsm = 45450 AND ccnt = 1 AND CHAR_LENGTH(cmin) = 301 AND CHAR_LENGTH(cmax) = 301 } ' ||
                'RETURN DISTINCT (' || packed_wide_scalar_case || ') = 9 AS ok1, ' ||
                '(d1600.rank + ' || (SELECT string_agg(format('d%s.rank + mf64.rank + zf64.rank', (i % 10) + 1), ' + ' ORDER BY i) FROM generate_series(1, 100) i) ||
                ') = 903 AS ok2, ' ||
                '(d1600.rank + ' || (SELECT string_agg(i::text, ' + ' ORDER BY i) FROM generate_series(1, 300) i) ||
                ' + ' || (SELECT string_agg('COALESCE(mf64.rank, 2) + COALESCE(zf64.rank, 2)', ' + ') FROM generate_series(1, 50)) ||
                ') = 45453 AS ok3, ' ||
                'CHAR_LENGTH(d1600.tag || ' || (SELECT string_agg(format('d%s.tag || mf64.tag || zf64.tag', (i % 10) + 1), ' || ' ORDER BY i) FROM generate_series(1, 100) i) ||
                ') = 301 AS ok4 ' ||
                'ORDER BY ok1 DESC, ok2 DESC, ok3 DESC, ok4 DESC'
            ) AS t(ok1 boolean, ok2 boolean, ok3 boolean, ok4 boolean));
        BEGIN
            PERFORM *
            FROM gql.request(
                'MATCH (a:Anchor)-[d0:Step]->(b:Anchor)-[d1:Step]->(c:Anchor) ' ||
                'RETURN CASE CASE WHEN CAST(1 AS INTEGER) = 1 THEN a ELSE b END ' ||
                (SELECT string_agg('WHEN b, c THEN 0', ' ') FROM generate_series(1, 180)) ||
                ' ELSE 1 END AS v'
            ) AS t(v numeric);
            RAISE EXCEPTION 'expected program_limit_exceeded';
        EXCEPTION
            WHEN program_limit_exceeded THEN
                NULL;
        END;
        BEGIN
            PERFORM *
            FROM gql.request(
                'MATCH (a:Anchor)-[d0:Step]->(b:Anchor) ' ||
                'RETURN 1 + COALESCE(''x'', ''y'') + ' ||
                (SELECT string_agg('COALESCE(d0.rank, 0)', ' + ') FROM generate_series(1, 180)) ||
                ' AS v'
            ) AS t(v numeric);
            RAISE EXCEPTION 'expected syntax_error_or_access_rule_violation';
        EXCEPTION
            WHEN syntax_error_or_access_rule_violation THEN
                NULL;
        END;
        BEGIN
            PERFORM *
            FROM gql.request(
                'MATCH (a:Anchor)-[d0:Step]->(b:Anchor) ' ||
                'RETURN d0.rank + (-CASE WHEN FALSE THEN ''x'' ELSE ''y'' END) + ' ||
                (SELECT string_agg('COALESCE(d0.rank, 0)', ' + ') FROM generate_series(1, 180)) ||
                ' AS v'
            ) AS t(v numeric);
            RAISE EXCEPTION 'expected syntax_error_or_access_rule_violation';
        EXCEPTION
            WHEN syntax_error_or_access_rule_violation THEN
                NULL;
        END;
        BEGIN
            PERFORM *
            FROM gql.request(
                'MATCH (a:Anchor)-[d0:Step]->(b:Anchor) ' ||
                'RETURN d0.rank + NULLIF(d0.rank, $r) + ' ||
                (SELECT string_agg('COALESCE(d0.rank, 0)', ' + ') FROM generate_series(1, 180)) ||
                ' AS v',
                ARRAY[ROW('r', gql.pack_null_parameter('gql.node_reference'))::gql.parameter]
            ) AS t(v numeric);
            RAISE EXCEPTION 'expected syntax_error_or_access_rule_violation';
        EXCEPTION
            WHEN syntax_error_or_access_rule_violation THEN
                NULL;
        END;
        BEGIN
            PERFORM *
            FROM gql.request(
                'MATCH (a:Anchor)-[d0:Step]->(b:Anchor) ' ||
                'RETURN CASE WHEN d0.rank = $r THEN 1 ELSE 0 END AS v',
                ARRAY[ROW('r', gql.pack_null_parameter('gql.node_reference'))::gql.parameter]
            ) AS t(v numeric);
            RAISE EXCEPTION 'expected syntax_error_or_access_rule_violation';
        EXCEPTION
            WHEN syntax_error_or_access_rule_violation THEN
                NULL;
        END;
        BEGIN
            PERFORM *
            FROM gql.request(
                'MATCH (a:Anchor)-[d0:Step]->(b:Anchor) ' ||
                'RETURN CASE a WHEN IS TRUE THEN 1 ELSE 0 END AS v'
            ) AS t(v numeric);
            RAISE EXCEPTION 'expected syntax_error_or_access_rule_violation';
        EXCEPTION
            WHEN syntax_error_or_access_rule_violation THEN
                NULL;
        END;
        BEGIN
            PERFORM *
            FROM gql.request(
                'MATCH (a:Anchor)-[d0:Step]->(b:Anchor) ' ||
                'RETURN CASE $r WHEN d0.rank THEN 1 ELSE 0 END AS v',
                ARRAY[ROW('r', gql.pack_null_parameter('gql.node_reference'))::gql.parameter]
            ) AS t(v numeric);
            RAISE EXCEPTION 'expected syntax_error_or_access_rule_violation';
        EXCEPTION
            WHEN syntax_error_or_access_rule_violation THEN
                NULL;
        END;
        IF g = 'fixed_product_native' THEN
            BEGIN
                PERFORM *
                FROM gql.request(
                    'MATCH (a:Anchor)-[d0:Step]->(b:Anchor) ' ||
                    'RETURN CASE COALESCE(a, $r) WHEN d0.rank THEN 1 ELSE 0 END AS v',
                    ARRAY[ROW('r', gql.pack_null_parameter('gql.node_reference'))::gql.parameter]
                ) AS t(v numeric);
                RAISE EXCEPTION 'expected syntax_error_or_access_rule_violation';
            EXCEPTION
                WHEN syntax_error_or_access_rule_violation THEN
                    NULL;
            END;
        END IF;
        BEGIN
            PERFORM *
            FROM gql.request(
                'MATCH (a:Anchor)-[d0:Step]->(b:Anchor) ' ||
                'RETURN CASE d0.rank WHEN $r THEN d0.rank ' ||
                (SELECT string_agg(format('WHEN %s THEN d0.rank', i), ' ' ORDER BY i) FROM generate_series(1, 180) i) ||
                ' ELSE d0.rank END AS v',
                ARRAY[ROW('r', gql.pack_null_parameter('gql.node_reference'))::gql.parameter]
            ) AS t(v numeric);
            RAISE EXCEPTION 'expected syntax_error_or_access_rule_violation';
        EXCEPTION
            WHEN syntax_error_or_access_rule_violation THEN
                NULL;
        END;
        BEGIN
            PERFORM *
            FROM gql.request(
                'MATCH (a:Anchor)-[d0:Step]->(b:Anchor) ' ||
                'RETURN COALESCE(NULLIF(d0.rank, $r), ' ||
                (SELECT string_agg('d0.rank', ', ') FROM generate_series(1, 180)) ||
                ') AS v',
                ARRAY[ROW('r', gql.pack_null_parameter('gql.node_reference'))::gql.parameter]
            ) AS t(v numeric);
            RAISE EXCEPTION 'expected syntax_error_or_access_rule_violation';
        EXCEPTION
            WHEN syntax_error_or_access_rule_violation THEN
                NULL;
        END;
        BEGIN
            PERFORM *
            FROM gql.request(
                'MATCH (a:Anchor)-[d0:Step]->(b:Anchor) ' ||
                'RETURN DISTINCT a.rank AS v ' ||
                'ORDER BY ' || (SELECT string_agg('COALESCE(d0.rank, 0)', ' + ') FROM generate_series(1, 180))
            ) AS t(v numeric);
            RAISE EXCEPTION 'expected syntax_error_or_access_rule_violation';
        EXCEPTION
            WHEN syntax_error_or_access_rule_violation THEN
                NULL;
        END;
        BEGIN
            PERFORM *
            FROM gql.request(
                'MATCH (a:Anchor)-[d0:Step]->(b:Anchor) ' ||
                'RETURN a.rank AS v, COUNT(*) AS c ' ||
                'GROUP BY v, ' || (SELECT string_agg('COALESCE(missing.rank, 0)', ' + ') FROM generate_series(1, 180))
            ) AS t(v numeric, c bigint);
            RAISE EXCEPTION 'expected syntax_error_or_access_rule_violation';
        EXCEPTION
            WHEN syntax_error_or_access_rule_violation THEN
                NULL;
        END;
        ASSERT (SELECT k1_ok AND s1_ok AND av_cnt_ok AND prop_ok
            FROM gql.request(
                'MATCH ' || dense_captures || ' ' ||
                'MATCH ' || middle_captures || ' ' ||
                'MATCH ' || inner_captures || ' ' ||
                'RETURN (' || packed_wide_scalar_case || ') = 9 AS k1_ok, ' ||
                'SUM(' || packed_wide_numeric_case || ') = 9 AS s1_ok, ' ||
                'AVG(' || packed_wide_numeric_case || ') + COUNT(*) = 10 AS av_cnt_ok, ' ||
                'CASE WHEN COUNT(*) = 1 THEN d1600.rank + 1 ELSE 0 END = 4 AS prop_ok ' ||
                'GROUP BY k1_ok, d1600'
            ) AS t(k1_ok boolean, s1_ok boolean, av_cnt_ok boolean, prop_ok boolean));
        ASSERT (SELECT sc_ok
            FROM gql.request(
                'MATCH (a:Anchor)-[d0:Step]->(b:Anchor) ' ||
                'RETURN CASE COUNT(*) ' ||
                (SELECT string_agg(format('WHEN %s THEN d0.rank + %s', i, i), ' ' ORDER BY i) FROM generate_series(1, 180) i) ||
                ' ELSE 0 END = 4 AS sc_ok ' ||
                'GROUP BY d0'
            ) AS t(sc_ok boolean));
        BEGIN
            PERFORM *
            FROM gql.request(
                'MATCH (a:Anchor)-[d0:Step]->(b:Anchor) ' ||
                'RETURN d0.rank AS r, SUM(d0.rank) + a.rank AS bad ' ||
                'GROUP BY r'
            ) AS t(r numeric, bad numeric);
            RAISE EXCEPTION 'expected grouping_error';
        EXCEPTION
            WHEN grouping_error THEN
                NULL;
        END;
        ASSERT (SELECT r_ok AND c = 1
            FROM gql.request(
                'SELECT r = 6 AS r_ok, COUNT(*) AS c FROM CURRENT_GRAPH { ' ||
                'MATCH ' || middle_captures || ' ' ||
                'MATCH ' || inner_captures || ' ' ||
                'WHERE m64 = z64 AND mf64.rank + zf64.rank = 6 ' ||
                'AND EXISTS { MATCH (x:Anchor)-[xf:Step]->(y:Anchor) WHERE x = m64 AND xf = mf64 RETURN 1 AS ok } ' ||
                'RETURN CASE WHEN mf64.rank + zf64.rank = 6 THEN 6 ELSE 0 END AS r } ' ||
                'WHERE r = 6 GROUP BY r_ok ORDER BY r_ok DESC'
            ) AS t(r_ok boolean, c bigint));
        ASSERT (SELECT k1_ok AND k2_ok AND s1 = 9 AND av1 = 9 AND mn1 = 9 AND mx1 = 9 AND cnt1 = 1 AND cd1 = 1
            FROM gql.request(
                'MATCH ' || dense_captures || ' ' ||
                'MATCH ' || middle_captures || ' ' ||
                'MATCH ' || inner_captures || ' ' ||
                'RETURN (' || packed_wide_scalar_case || ') = 9 AS k1_ok, ' ||
                '(' || packed_wide_exists_case || ') = 9 AS k2_ok, ' ||
                'SUM(' || packed_wide_numeric_case || ') AS s1, ' ||
                'AVG(' || packed_wide_numeric_case || ') AS av1, ' ||
                'MIN(' || packed_wide_numeric_case || ') AS mn1, ' ||
                'MAX(' || packed_wide_numeric_case || ') AS mx1, ' ||
                'COUNT(' || packed_wide_scalar_case || ') AS cnt1, ' ||
                'COUNT(DISTINCT ' || packed_wide_numeric_case || ') AS cd1 ' ||
                'GROUP BY k1_ok, k2_ok ' ||
                'ORDER BY k1_ok DESC, k2_ok DESC, ' ||
                'MIN(' || packed_wide_scalar_case || ') DESC, ' ||
                'MAX(' || packed_wide_numeric_case || ') DESC'
            ) AS t(k1_ok boolean, k2_ok boolean, s1 numeric, av1 numeric, mn1 numeric, mx1 numeric, cnt1 bigint, cd1 bigint));
        ASSERT (SELECT k1_ok AND k2_ok AND s1 = 3 AND c1 = 1
            FROM gql.request(
                'SELECT (CASE WHEN r = 3 THEN 3 ELSE 0 END) = 3 AS k1_ok, ' ||
                '(CASE WHEN EXISTS { MATCH (x:Anchor)-[xf:Step]->(x) WHERE xf.rank = r RETURN 1 AS ok } THEN 7 ELSE 0 END) = 7 AS k2_ok, ' ||
                'SUM(CASE WHEN r = 3 THEN 3 ELSE 0 END) AS s1, ' ||
                'COUNT(*) AS c1 ' ||
                'FROM CURRENT_GRAPH { ' ||
                'MATCH ' || dense_captures || ' ' ||
                'MATCH ' || middle_captures || ' ' ||
                'MATCH ' || inner_captures || ' ' ||
                'RETURN (' || packed_wide_numeric_case || ') - 6 AS r } ' ||
                'WHERE r = 3 ' ||
                'GROUP BY k1_ok, k2_ok ' ||
                'ORDER BY k1_ok DESC, k2_ok DESC'
            ) AS t(k1_ok boolean, k2_ok boolean, s1 numeric, c1 bigint));
        ASSERT (SELECT k1_ok AND k2_ok AND v1 = 9
            FROM gql.request(
                'MATCH ' || dense_captures || ' ' ||
                'MATCH ' || middle_captures || ' ' ||
                'MATCH ' || inner_captures || ' ' ||
                'RETURN DISTINCT (' || packed_wide_scalar_case || ') = 9 AS k1_ok, ' ||
                '(' || packed_wide_exists_case || ') = 9 AS k2_ok, ' ||
                '(' || packed_wide_numeric_case || ') AS v1 ' ||
                'ORDER BY k1_ok DESC, k2_ok DESC, v1 DESC'
            ) AS t(k1_ok boolean, k2_ok boolean, v1 numeric));
        ASSERT (SELECT k1_ok AND k2_ok AND s1 = 9 AND tag_ok
            FROM gql.request(
                'MATCH ' || dense_captures || ' ' ||
                'MATCH ' || middle_captures || ' ' ||
                'MATCH ' || inner_captures || ' ' ||
                'RETURN (CASE WHEN EXISTS { MATCH (x:Anchor)-[xf:Step]->(x) WHERE xf.rank = 99 RETURN 1 AS ok } ' ||
                'THEN COALESCE(d1600.rank, 0) + CASE WHEN ELEMENT_ID(m64) = ''1'' THEN mf64.rank ELSE 0 END + CASE WHEN ELEMENT_ID(z64) = ''1'' THEN zf64.rank ELSE 0 END ' ||
                'ELSE (' || packed_wide_numeric_case || ') END) = 9 AS k1_ok, ' ||
                '(CASE WHEN EXISTS { MATCH (x:Anchor)-[xf:Step]->(x) WHERE xf.rank = 99 RETURN 1 AS ok } ' ||
                'THEN d1600.tag || mf64.tag || zf64.tag || d1600.tag || mf64.tag || zf64.tag ' ||
                'ELSE ''ok'' END) = ''ok'' AS tag_ok, ' ||
                '(CASE WHEN EXISTS { MATCH (x:Anchor)-[xf:Step]->(x) WHERE xf.rank = d1.rank RETURN 1 AS ok } ' ||
                'THEN COALESCE(d1600.rank, 0) + CASE WHEN ELEMENT_ID(m64) = ''1'' THEN mf64.rank ELSE 0 END + CASE WHEN ELEMENT_ID(z64) = ''1'' THEN zf64.rank ELSE 0 END ' ||
                'ELSE (' || packed_wide_numeric_case || ') END) = 9 AS k2_ok, ' ||
                'SUM(CASE WHEN COALESCE(d1600.rank, 0) + CASE WHEN ELEMENT_ID(m64) = ''1'' THEN mf64.rank ELSE 0 END + CASE WHEN ELEMENT_ID(z64) = ''1'' THEN zf64.rank ELSE 0 END = 99 ' ||
                'THEN 99 ' ||
                'ELSE (' || packed_wide_numeric_case || ') END) AS s1 ' ||
                'GROUP BY k1_ok, tag_ok, k2_ok ' ||
                'ORDER BY k1_ok DESC, k2_ok DESC, s1 DESC'
            ) AS t(k1_ok boolean, tag_ok boolean, k2_ok boolean, s1 numeric));
        PERFORM gql.request('SESSION CLOSE');
    END LOOP;
    SET LOCAL pg_gql.legacy_vertical_subexpressions = off;
    PERFORM gql.execute_ddl('DROP GRAPH fixed_product_native DROP GRAPH fixed_product_jsonb');
END $$;
RESET statement_timeout;

DO $$
DECLARE
    detail text;
BEGIN
    PERFORM gql.create_graph('gd01_req_g');
    ALTER ROLE CURRENT_USER SET pg_gql.home_graph TO 'gd01_req_g';
    PERFORM gql.request('SESSION CLOSE');

    PERFORM gql.request(
        'INSERT (:Person {name: $n1, score: $s1})-[:Knows {weight: $w1}]->(:Person {name: $n2, score: $s2})',
        ARRAY[
            ROW('n1', gql.pack_property_scalar(convert_to('alice', 'UTF8')))::gql.parameter,
            ROW('s1', gql.pack_property_scalar(10))::gql.parameter,
            ROW('w1', gql.pack_property_scalar(2))::gql.parameter,
            ROW('n2', gql.pack_property_scalar(convert_to('bob', 'UTF8')))::gql.parameter,
            ROW('s2', gql.pack_property_scalar(20))::gql.parameter
        ]
    );
    PERFORM gql.request(
        'MATCH (b:Person) WHERE ''bob'' = b.name ' ||
        'INSERT (b)-[:Knows {weight: $w2}]->(:Person {name: $n3, score: $s3}) FINISH',
        ARRAY[
            ROW('w2', gql.pack_property_scalar(3))::gql.parameter,
            ROW('n3', gql.pack_property_scalar(convert_to('carol', 'UTF8')))::gql.parameter,
            ROW('s3', gql.pack_property_scalar(30))::gql.parameter
        ]
    );

    BEGIN
        PERFORM * FROM gql.request('INSERT (:Person {name: ''tmp''})') AS t(v integer);
        RAISE EXCEPTION 'expected omitted-result column list rejection';
    EXCEPTION
        WHEN feature_not_supported THEN
            ASSERT SQLERRM LIKE '%a GQL request without RETURN does not return columns%';
    END;

    ASSERT (SELECT name = '"dave"'::jsonb AND score = 40
        FROM gql.request(
            'INSERT (p:Person {name: $n, score: $s}) RETURN p.name AS name, CAST(p.score AS INTEGER) AS score',
            ARRAY[
                ROW('n', gql.pack_property_scalar(convert_to('dave', 'UTF8')))::gql.parameter,
                ROW('s', gql.pack_property_scalar(40))::gql.parameter
            ]
        ) AS t(name jsonb, score integer));

    ASSERT (SELECT score = 45 AND note IS NULL
        FROM gql.request(
            'MATCH (p:Person) WHERE p.name = $n ' ||
            'SET p.score = p.score + 5, p.note = $note, p:Tagged ' ||
            'RETURN CAST(p.score AS INTEGER) AS score, p.note AS note',
            ARRAY[
                ROW('n', gql.pack_property_scalar(convert_to('dave', 'UTF8')))::gql.parameter,
                ROW('note', gql.pack_null_parameter('text'::regtype))::gql.parameter
            ]
        ) AS t(score integer, note jsonb));

    ASSERT (SELECT score = 50 AND role = 'lead'
        FROM gql.request(
            'MATCH (p:Person&Tagged) WHERE ''dave'' = p.name ' ||
            'SET p = {name: ''dave'', score: 50, role: ''lead''} ' ||
            'RETURN CAST(p.score AS INTEGER) AS score, CAST(p.role AS STRING) AS role'
        ) AS t(score integer, role text));

    ASSERT (SELECT role IS NULL AND NOT has_tagged
        FROM gql.request(
            'MATCH (p:Person) WHERE p.name = ''dave'' ' ||
            'REMOVE p.role, p:Tagged ' ||
            'RETURN p.role AS role, p IS LABELED Tagged AS has_tagged'
        ) AS t(role jsonb, has_tagged boolean));

    PERFORM gql.request('MATCH (p:Person) WHERE p.name = ''dave'' DELETE p');
    ASSERT (SELECT cnt = 3
        FROM gql.request('MATCH (p:Person) RETURN COUNT(p) AS cnt GROUP BY ()') AS t(cnt bigint));

    ASSERT (SELECT hop_cnt = 2 AND w_sum = 5 AND compound_sum = 7
        FROM gql.request(
            'MATCH p = (a:Person WHERE $start_name = a.name AND a IS NOT NULL)' ||
            '-[e:Knows WHERE e.weight IS NOT NULL AND 99 <> e.weight]->{1,3}' ||
            '(b:Person WHERE ''carol'' = b.name AND b IS NOT NULL AND a <> b) ' ||
            'WHERE 2 <= PATH_LENGTH(p) AND $min_total <= SUM(e.weight + 1) ' ||
            'RETURN COUNT(e) AS hop_cnt, SUM(CAST(e.weight AS DECIMAL)) AS w_sum, SUM(e.weight + 1) AS compound_sum',
            ARRAY[
                ROW('start_name', gql.pack_property_scalar(convert_to('alice', 'UTF8')))::gql.parameter,
                ROW('min_total', gql.pack_property_scalar(7))::gql.parameter
            ]
        ) AS t(hop_cnt bigint, w_sum numeric, compound_sum numeric));

    BEGIN
        PERFORM * FROM gql.request(
            'MATCH p = (a:Person)-[e:Knows]->{1,2}(b:Person) ' ||
            'WHERE SUM(e.weight + ''bad'') > 0 RETURN COUNT(e) AS c'
        ) AS t(c bigint);
        RAISE EXCEPTION 'expected 42000 for compound horizontal aggregate operand type error';
    EXCEPTION
        WHEN SQLSTATE '42000' THEN NULL;
    END;

    BEGIN
        PERFORM * FROM gql.request(
            'MATCH p = (a:Person)-[e:Knows]->{1,2}(b:Person) ' ||
            'WHERE a = 1 RETURN COUNT(e) AS c'
        ) AS t(c bigint);
        RAISE EXCEPTION 'expected 42000 for element-to-scalar comparison in quantified pattern';
    EXCEPTION
        WHEN SQLSTATE '42000' THEN NULL;
    END;

    BEGIN
        PERFORM gql.request('MATCH (p:Person) SET p.score = ''bad'' + 1');
        RAISE EXCEPTION 'expected 42000 for invalid write expression operand types';
    EXCEPTION
        WHEN SQLSTATE '42000' THEN NULL;
    END;

    BEGIN
        PERFORM gql.request(
            'MATCH (p:Person) WHERE p.name = ''alice'' SET p = $props',
            ARRAY[ROW('props', gql.pack_property_scalar(convert_to('not_an_object', 'UTF8')))::gql.parameter]
        );
        RAISE EXCEPTION 'expected 22023 for non-object replacement parameter';
    EXCEPTION
        WHEN invalid_parameter_value THEN NULL;
    END;

    BEGIN
        PERFORM gql.request('INSERT (:Person {name: ''eve''}) NEXT RETURN 1 AS v');
        RAISE EXCEPTION 'expected 0A000 for trailing NEXT after mutation';
    EXCEPTION
        WHEN feature_not_supported THEN NULL;
    END;

    -- Check the JSONB expression while its mutation fixture still exists.
    ASSERT (SELECT ok FROM gql.query(
        'gd01_req_g',
        'MATCH (p:Person) WHERE p.name = ''alice'' AND (TRUE XOR FALSE) ' ||
        'RETURN (ABS(-p.score) = 10 AND MOD(p.score + 7, 5) = 2 AND ' ||
        '        FLOOR(p.score + 0.7) = 10 AND CEIL(p.score + 0.3) = 11 AND ' ||
        '        SQRT(p.score - 1) = 3 AND POWER(2, 3) = 8 AND LN(1) = 0 AND ' ||
        '        BTRIM(p.name, ''ae'') = ''lic'' AND TRIM(BOTH ''a'' FROM p.name) = ''lice'') AS ok'
    ) AS t(ok boolean));

    BEGIN
        SET LOCAL transaction_read_only = on;
        PERFORM gql.request('INSERT (:Person {name: ''ro''})');
        RAISE EXCEPTION 'expected 25G03 for mutation in read-only SQL transaction';
    EXCEPTION
        WHEN SQLSTATE '25G03' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: invalid transaction state - read-only GQL-transaction';
    END;
    ROLLBACK;

    ALTER ROLE CURRENT_USER RESET pg_gql.home_graph;
    PERFORM gql.request('SESSION CLOSE');
    BEGIN
        PERFORM gql.request('INSERT (:Person {name: ''no_graph''})');
        RAISE EXCEPTION 'expected 42000 when no working graph is set for standalone INSERT';
    EXCEPTION
        WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM = 'this GQL expression requires a working graph';
    END;

    -- GL01, GL02, GL03: hex/octal/binary integer literals in general scalar expressions
    ASSERT (SELECT array_agg(feature_id ORDER BY feature_id)
            FROM (SELECT DISTINCT feature_id FROM gql.flag('RETURN 0x10 AS h, 0o10 AS o, 0b10 AS b')) AS f)
           = ARRAY['GL01', 'GL02', 'GL03'];
    ASSERT (SELECT h = 65280 AND nh = -26 AND o = 63 AND no = -8 AND b = 165 AND nb = -3 AND sum_v = 26
            FROM gql.request(
                'RETURN 0xFF_00 AS h, -0x1A AS nh, 0o7_7 AS o, -0o10 AS no, ' ||
                '0b1010_0101 AS b, -0b11 AS nb, 0x10 + 0o10 + 0b10 AS sum_v'
            ) AS t(h numeric, nh numeric, o numeric, no numeric, b numeric, nb numeric, sum_v numeric));

    -- GF05: BTRIM, LTRIM, RTRIM multi-character trim functions
    ASSERT (SELECT array_agg( DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('RETURN BTRIM('' x '') AS a, LTRIM(''x'', ''x'') AS b, RTRIM(''x'') AS c'))
           = ARRAY['GF05'];
    ASSERT (SELECT b1 = 'hi' AND l1 = 'hi  ' AND r1 = '  hi'
               AND b2 = 'hello' AND l2 = 'helloxy' AND r2 = 'xyxhello'
               AND u1 = 'え' AND n1 IS NULL AND n2 IS NULL
            FROM gql.request(
                'RETURN BTRIM(''  hi  '') AS b1, LTRIM(''  hi  '') AS l1, RTRIM(''  hi  '') AS r1, ' ||
                'BTRIM(''xyxhelloxy'', ''xy'') AS b2, LTRIM(''xyxhelloxy'', ''xy'') AS l2, ' ||
                'RTRIM(''xyxhelloxy'', ''xy'') AS r2, BTRIM(''あいうえあ'', ''あいう'') AS u1, ' ||
                'BTRIM(CAST(NULL AS STRING), ''x'') AS n1, LTRIM(''x'', CAST(NULL AS STRING)) AS n2'
            ) AS t(b1 text, l1 text, r1 text, b2 text, l2 text, r2 text, u1 text, n1 text, n2 text));
    ASSERT (SELECT bl = 3 AND ll = 2 AND rl = 2
            FROM gql.request($gql$
                RETURN CHAR_LENGTH(BTRIM('\u0000a\u0000b\u0000', '\u0000')) AS bl,
                       CHAR_LENGTH(LTRIM('\u0000a\u0000', '\u0000')) AS ll,
                       CHAR_LENGTH(RTRIM('\u0000a\u0000', '\u0000')) AS rl
            $gql$) AS t(bl int, ll int, rl int));
    BEGIN
        PERFORM * FROM gql.request('RETURN BTRIM(1, ''a'') AS v') AS t(v text);
        RAISE EXCEPTION 'expected 42000 for non-string BTRIM source';
    EXCEPTION
        WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.request('RETURN LTRIM(''a'', 1) AS v') AS t(v text);
        RAISE EXCEPTION 'expected 42000 for non-string LTRIM trim characters';
    EXCEPTION
        WHEN SQLSTATE '42000' THEN NULL;
    END;

    -- GF06: Explicit TRIM([LEADING|TRAILING|BOTH] [trim_char] FROM source)
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN TRIM('' x '') AS a'));
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag(
                'RETURN TRIM(LEADING FROM '' x '') AS a, TRIM(TRAILING FROM '' x '') AS b, ' ||
                'TRIM(BOTH FROM '' x '') AS c, TRIM(''x'' FROM ''xox'') AS d, ' ||
                'TRIM(LEADING ''x'' FROM ''xox'') AS e, TRIM(TRAILING ''x'' FROM ''xox'') AS f, ' ||
                'TRIM(BOTH ''x'' FROM ''xox'') AS g'
            )) = ARRAY['GF06'];
    ASSERT (SELECT t_lead = 'hi  ' AND t_trail = '  hi' AND t_both = 'hi'
               AND c_def = 'hi' AND c_lead = 'hixx' AND c_trail = 'xxhi' AND c_both = 'hi'
               AND c_uni = 'え' AND c_nul = 3 AND n1 IS NULL AND n2 IS NULL AND ex_ok
            FROM gql.request($gql$
                RETURN TRIM(LEADING FROM '  hi  ') AS t_lead,
                       TRIM(TRAILING FROM '  hi  ') AS t_trail,
                       TRIM(BOTH FROM '  hi  ') AS t_both,
                       TRIM('x' FROM 'xxhixx') AS c_def,
                       TRIM(LEADING 'x' FROM 'xxhixx') AS c_lead,
                       TRIM(TRAILING 'x' FROM 'xxhixx') AS c_trail,
                       TRIM(BOTH 'x' FROM 'xxhixx') AS c_both,
                       TRIM(BOTH 'あ' FROM 'ああえあ') AS c_uni,
                       CHAR_LENGTH(TRIM(BOTH '\u0000' FROM '\u0000a\u0000b\u0000')) AS c_nul,
                       TRIM(BOTH CAST(NULL AS STRING) FROM 'a') AS n1,
                       TRIM(BOTH 'a' FROM CAST(NULL AS STRING)) AS n2,
                       CASE WHEN EXISTS { RETURN TRIM(BOTH 'x' FROM 'xxhixx') AS v }
                             AND EXISTS { RETURN TRIM(BOTH 'y' FROM 'yyhiyy') AS v }
                            THEN TRUE ELSE FALSE END AS ex_ok
            $gql$) AS t(t_lead text, t_trail text, t_both text, c_def text, c_lead text,
                        c_trail text, c_both text, c_uni text, c_nul int,
                        n1 text, n2 text, ex_ok boolean));
    BEGIN
        PERFORM * FROM gql.request('RETURN TRIM(BOTH ''ab'' FROM ''abba'') AS v') AS t(v text);
        RAISE EXCEPTION 'expected 22027 for multi-character explicit TRIM character';
    EXCEPTION
        WHEN SQLSTATE '22027' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - trim error', detail;
    END;
    ROLLBACK;
    BEGIN
        PERFORM * FROM gql.request('RETURN TRIM(BOTH '''' FROM ''abba'') AS v') AS t(v text);
        RAISE EXCEPTION 'expected 22027 for empty explicit TRIM character';
    EXCEPTION
        WHEN SQLSTATE '22027' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - trim error', detail;
    END;
    ROLLBACK;

    -- GE07: Boolean XOR in predicate and scalar value expressions
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('RETURN TRUE XOR FALSE AS a, CASE WHEN TRUE XOR TRUE THEN 1 ELSE 0 END AS b'))
           = ARRAY['GE07'];
    ASSERT (SELECT NOT tt AND tf AND ft AND NOT ff
               AND tu IS NULL AND fu IS NULL AND ut IS NULL AND uf IS NULL AND uu IS NULL
               AND NOT prec_or AND prec_and AND w_tf AND NOT w_tt AND NOT w_tu
            FROM gql.request(
                'RETURN TRUE XOR TRUE AS tt, TRUE XOR FALSE AS tf, ' ||
                'FALSE XOR TRUE AS ft, FALSE XOR FALSE AS ff, ' ||
                'TRUE XOR UNKNOWN AS tu, FALSE XOR UNKNOWN AS fu, ' ||
                'UNKNOWN XOR TRUE AS ut, UNKNOWN XOR FALSE AS uf, ' ||
                'UNKNOWN XOR UNKNOWN AS uu, ' ||
                '(TRUE OR TRUE XOR TRUE) AS prec_or, ' ||
                '(TRUE XOR FALSE AND FALSE) AS prec_and, ' ||
                'CASE WHEN TRUE XOR FALSE THEN TRUE ELSE FALSE END AS w_tf, ' ||
                'CASE WHEN TRUE XOR TRUE THEN TRUE ELSE FALSE END AS w_tt, ' ||
                'CASE WHEN TRUE XOR UNKNOWN THEN TRUE ELSE FALSE END AS w_tu'
            ) AS t(tt boolean, tf boolean, ft boolean, ff boolean,
                   tu boolean, fu boolean, ut boolean, uf boolean, uu boolean,
                   prec_or boolean, prec_and boolean, w_tf boolean, w_tt boolean, w_tu boolean));

    -- GF01, GF02, GF03: Advanced numeric, trigonometric, and logarithmic functions
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag(
                'RETURN ABS(-1) AS a, MOD(5, 2) AS b, FLOOR(1) AS c, CEIL(1) AS d, ' ||
                'CEILING(1) AS e, SQRT(4) AS f'
            )) = ARRAY['GF01'];
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag(
                'RETURN SIN(0) AS a, COS(0) AS b, TAN(0) AS c, COT(1) AS d, ' ||
                'SINH(0) AS e, COSH(0) AS f, TANH(0) AS g, ASIN(0) AS h, ' ||
                'ACOS(1) AS i, ATAN(0) AS j, DEGREES(0) AS k, RADIANS(0) AS l'
            )) = ARRAY['GF02'];
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('RETURN LN(1) AS a, LOG(2, 8) AS b, LOG10(100) AS c, EXP(0) AS d, POWER(2, 3) AS e'))
           = ARRAY['GF03'];
    ASSERT (SELECT abs_i = 42 AND abs_d = 3.5 AND abs_f = 2.5
               AND mod_pp = 2 AND mod_np = -2 AND mod_pn = 2 AND mod_nn = -2 AND mod_z = 0
               AND fl_p = 2 AND fl_n = -3 AND fl_f = -3
               AND cl_p = 3 AND cl_n = -2 AND cl_f = 3
               AND sq = 3 AND pw1 = 1024 AND pw2 = -8 AND pw3 = -0.125 AND pw0 = 1 AND ex0 = 1
               AND tr_ok AND lg_ok AND nul_ok
            FROM gql.request(
                'RETURN ABS(-42) AS abs_i, ABS(-3.5) AS abs_d, ABS(-2.5E0) AS abs_f, ' ||
                'MOD(17, 5) AS mod_pp, MOD(-17, 5) AS mod_np, MOD(17, -5) AS mod_pn, ' ||
                'MOD(-17, -5) AS mod_nn, MOD(0, 5) AS mod_z, ' ||
                'FLOOR(2.7) AS fl_p, FLOOR(-2.7) AS fl_n, FLOOR(-2.7E0) AS fl_f, ' ||
                'CEIL(2.3) AS cl_p, CEILING(-2.3) AS cl_n, CEIL(2.3E0) AS cl_f, ' ||
                'SQRT(9) AS sq, POWER(2, 10) AS pw1, POWER(-2, 3) AS pw2, ' ||
                'POWER(-2, -3) AS pw3, POWER(0, 0) AS pw0, EXP(0) AS ex0, ' ||
                '(SIN(0) = 0 AND COS(0) = 1 AND TAN(0) = 0 AND SINH(0) = 0 AND COSH(0) = 1 AND ' ||
                ' TANH(0) = 0 AND ASIN(0) = 0 AND ACOS(1) = 0 AND ATAN(0) = 0 AND ' ||
                ' ABS(COT(1) - COS(1) / SIN(1)) < 1e-12 AND ' ||
                ' ABS(DEGREES(RADIANS(180)) - 180) < 1e-12) AS tr_ok, ' ||
                '(LN(1) = 0 AND ABS(LOG10(1000) - 3) < 1e-12 AND ABS(LOG(2, 8) - 3) < 1e-12) AS lg_ok, ' ||
                '(ABS(CAST(NULL AS INTEGER)) IS NULL AND MOD(CAST(NULL AS INTEGER), 5) IS NULL AND ' ||
                ' LOG(2, CAST(NULL AS FLOAT)) IS NULL) AS nul_ok'
            ) AS t(abs_i numeric, abs_d numeric, abs_f float8,
                   mod_pp numeric, mod_np numeric, mod_pn numeric, mod_nn numeric, mod_z numeric,
                   fl_p numeric, fl_n numeric, fl_f float8,
                   cl_p numeric, cl_n numeric, cl_f float8,
                   sq float8, pw1 float8, pw2 float8, pw3 float8, pw0 float8, ex0 float8,
                   tr_ok boolean, lg_ok boolean, nul_ok boolean));
    BEGIN
        PERFORM * FROM gql.request('RETURN MOD(5, 0) AS v') AS t(v numeric);
        RAISE EXCEPTION 'expected 22012 for MOD by zero';
    EXCEPTION
        WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    BEGIN
        PERFORM * FROM gql.request('RETURN MOD(1.5, 1) AS v') AS t(v numeric);
        RAISE EXCEPTION 'expected 42000 for non-integer MOD operand';
    EXCEPTION
        WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.request('RETURN SQRT(-1) AS v') AS t(v float8);
        RAISE EXCEPTION 'expected 2201F for negative SQRT';
    EXCEPTION
        WHEN SQLSTATE '2201F' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid argument for power function', detail;
    END;
    ROLLBACK;
    BEGIN
        PERFORM * FROM gql.request('RETURN POWER(0, -1) AS v') AS t(v float8);
        RAISE EXCEPTION 'expected 2201F for POWER(0, -1)';
    EXCEPTION
        WHEN SQLSTATE '2201F' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid argument for power function', detail;
    END;
    ROLLBACK;
    BEGIN
        PERFORM * FROM gql.request('RETURN POWER(-2, 0.5) AS v') AS t(v float8);
        RAISE EXCEPTION 'expected 2201F for negative base with non-integer exponent';
    EXCEPTION
        WHEN SQLSTATE '2201F' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid argument for power function', detail;
    END;
    ROLLBACK;
    BEGIN
        PERFORM * FROM gql.request('RETURN LN(0) AS v') AS t(v float8);
        RAISE EXCEPTION 'expected 2201E for LN(0)';
    EXCEPTION
        WHEN SQLSTATE '2201E' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid argument for natural logarithm', detail;
    END;
    ROLLBACK;
    BEGIN
        PERFORM * FROM gql.request('RETURN LOG(1, 8) AS v') AS t(v float8);
        RAISE EXCEPTION 'expected 2201E for LOG with base 1';
    EXCEPTION
        WHEN SQLSTATE '2201E' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid argument for natural logarithm', detail;
    END;
    ROLLBACK;
    BEGIN
        PERFORM * FROM gql.request('RETURN COT(0) AS v') AS t(v float8);
        RAISE EXCEPTION 'expected 22012 for COT(0)';
    EXCEPTION
        WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    BEGIN
        PERFORM * FROM gql.request('RETURN ASIN(2) AS v') AS t(v float8);
        RAISE EXCEPTION 'expected 22003 for ASIN(2)';
    EXCEPTION
        WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - numeric value out of range', detail;
    END;
    ROLLBACK;

    -- Verify the corresponding open-property functions over a typed-open graph.
    PERFORM gql.request('CREATE GRAPH gf_typed_g ANY');
    INSERT INTO gf_typed_g._ids (id, kind) VALUES ('1', 'n');
    INSERT INTO gf_typed_g.nodes (id, labels, properties)
    VALUES ('1', ARRAY['Item'],
            gql.pack_property_map(
                ARRAY['b', 'd', 'f', 'i', 'p', 's', 't', 'u'],
                ARRAY[
                    gql.pack_property_scalar(2),
                    gql.pack_property_scalar(5),
                    gql.pack_property_scalar((-2.7)::float8),
                    gql.pack_property_scalar(-17),
                    gql.pack_property_scalar(8),
                    gql.pack_property_scalar(convert_to('xxhixx', 'UTF8')),
                    gql.pack_property_scalar(TRUE),
                    gql.pack_property_scalar(FALSE)
                ]
            ));
    ALTER ROLE CURRENT_USER SET pg_gql.home_graph TO 'gf_typed_g';
    PERFORM gql.request('SESSION CLOSE');
    ASSERT (SELECT ok FROM gql.request(
        'MATCH (n:Item) WHERE (n.t XOR n.u) AND NOT (n.t XOR n.t) ' ||
        'RETURN (ABS(n.i) = 17 AND MOD(n.i, n.d) = -2 AND FLOOR(n.f) = -3 AND ' ||
        '        CEIL(n.f) = -2 AND SQRT(n.p + 1) = 3 AND POWER(n.b, 3) = 8 AND ' ||
        '        ABS(LOG(n.b, n.p) - 3) < 1e-12 AND BTRIM(n.s, ''x'') = ''hi'' AND ' ||
        '        TRIM(BOTH ''x'' FROM n.s) = ''hi'' AND (n.t XOR n.u) = TRUE) AS ok'
    ) AS t(ok boolean));

    ALTER ROLE CURRENT_USER RESET pg_gql.home_graph;
    PERFORM gql.request('SESSION CLOSE');

    -- GB03, GL05-GL11, GV07, GV12, GV17, GV19, GV23, GV24: Lexical & type Annex D features
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id)
            FROM gql.flag($gql$// line comment
RETURN @'a\nb''c' AS s1, @"x\ty""z" AS s2, TRUE AS @`col\name`$gql$))
           = ARRAY['GB03', 'GL11', 'GL11', 'GL11'];
    ASSERT (SELECT s1 = 'a\nb''c' AND s2 = 'x\ty"z' AND cn
            FROM gql.request($gql$// first comment
RETURN @'a\nb''c' AS s1, // inline comment
       @"x\ty""z" AS s2,
       TRUE AS @`col\name` // trailing comment$gql$) AS t(s1 text, s2 text, cn boolean));
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id)
            FROM gql.flag('RETURN 123m AS a, 1.25M AS b, 1.5e2m AS c, 2E-1M AS d'))
           = ARRAY['GL05', 'GL05', 'GL06', 'GL06'];
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id)
            FROM gql.flag('RETURN 1.5f AS a, 2D AS b, 1.5e2F AS c, 2E-1d AS d'))
           = ARRAY['GL07', 'GL09', 'GL07', 'GL10', 'GL08', 'GL09', 'GL08', 'GL10'];
    ASSERT (SELECT a = 123 AND b = 1.25 AND c = 150 AND d = 0.2
               AND f1 = 1.5 AND d1 = 2 AND f2 = 150 AND d2 = 0.2
            FROM gql.request(
                'RETURN 123m AS a, -1.25M * -1 AS b, 1.5e2m AS c, 2E-1M AS d, ' ||
                '1.5f AS f1, 2D AS d1, 1.5e2F AS f2, 2E-1d AS d2'
            ) AS t(a numeric, b numeric, c numeric, d numeric,
                   f1 float8, d1 float8, f2 float8, d2 float8));
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id)
            FROM gql.flag(
                'RETURN CAST(1 AS INT32) AS a, CAST(2 AS SIGNED INTEGER32) AS b, ' ||
                'CAST(3 AS INT64) AS c, CAST(4 AS SIGNED INTEGER64) AS d, ' ||
                'CAST(5 AS BIG INTEGER) AS e, CAST(6 AS SIGNED BIG INTEGER) AS f, ' ||
                'CAST(7 AS DEC) AS g, CAST(8 AS REAL) AS h, ' ||
                'CAST(9 AS DOUBLE) AS i, CAST(10 AS DOUBLE PRECISION) AS j, ' ||
                'CAST(11 AS FLOAT64) AS k'
            )) = ARRAY['GA05', 'GV07', 'GA05', 'GV07', 'GA05', 'GV12', 'GA05', 'GV12',
                       'GA05', 'GV19', 'GA05', 'GV19', 'GA05', 'GV17', 'GA05', 'GV23',
                       'GA05', 'GV23', 'GA05', 'GV23', 'GA05', 'GV24'];
    ASSERT (SELECT a = 1 AND b = 2 AND c = 3 AND d = 4 AND e = 5 AND f = 6
               AND g = 7 AND h = 8 AND i = 9 AND j = 10 AND k = 11
            FROM gql.request(
                'RETURN CAST(1 AS INT32) AS a, CAST(2 AS SIGNED INTEGER32) AS b, ' ||
                'CAST(3 AS INT64) AS c, CAST(4 AS SIGNED INTEGER64) AS d, ' ||
                'CAST(5 AS BIG INTEGER) AS e, CAST(6 AS SIGNED BIG INTEGER) AS f, ' ||
                'CAST(7 AS DEC) AS g, CAST(8 AS REAL) AS h, ' ||
                'CAST(9 AS DOUBLE) AS i, CAST(10 AS DOUBLE PRECISION) AS j, ' ||
                'CAST(11 AS FLOAT64) AS k'
            ) AS t(a int4, b int4, c int8, d int8, e int8, f int8,
                   g numeric, h float8, i float8, j float8, k float8));

    -- Batch D1: GV04, GV09, GV18, GV21, GV22, GV30, GV31, GV32
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id)
            FROM gql.flag(
                'RETURN CAST(1 AS INT16) AS a, CAST(2 AS INTEGER16) AS b, CAST(3 AS SIGNED INTEGER16) AS c, ' ||
                'CAST(4 AS SMALLINT) AS d, CAST(5 AS SMALL INTEGER) AS e, CAST(6 AS SIGNED SMALL INTEGER) AS f, ' ||
                'CAST(7 AS INT(4)) AS g, CAST(8 AS INTEGER(4)) AS h, CAST(9 AS SIGNED INTEGER(4)) AS i, ' ||
                'CAST(10 AS DECIMAL(8, 2)) AS j, CAST(11 AS DEC(5)) AS k, ' ||
                'CAST(12 AS FLOAT32) AS l, CAST(13 AS FLOAT(10)) AS m, CAST(14 AS FLOAT(10, 2)) AS n, ' ||
                'CAST(''a'' AS CHAR) AS o, CAST(''abc'' AS CHAR(3)) AS p, ' ||
                'CAST(''abc'' AS VARCHAR(10)) AS q, CAST(''abc'' AS STRING(10)) AS r, CAST(''abc'' AS STRING(1, 10)) AS s'
            )) = ARRAY['GA05', 'GV04', 'GA05', 'GV04', 'GA05', 'GV04',
                       'GA05', 'GV18', 'GA05', 'GV18', 'GA05', 'GV18',
                       'GA05', 'GV09', 'GA05', 'GV09', 'GA05', 'GV09',
                       'GA05', 'GV09', 'GV17', 'GA05', 'GV09', 'GV17',
                       'GA05', 'GV21', 'GA05', 'GV22', 'GA05', 'GV22',
                       'GA05', 'GA05', 'GV32',
                       'GA05', 'GV31', 'GA05', 'GV31', 'GA05', 'GV30', 'GV31'];
    ASSERT (SELECT a = 1 AND b = 2 AND c = 3 AND d = 4 AND e = 5 AND f = 6
               AND g = 7 AND h = 8 AND i = 9 AND j = 10.5 AND k = 11
               AND l = 1.5 AND m = 2.5 AND n = 3.5
               AND o = 'a' AND p = 'abc' AND q = 'abc' AND r = 'abc' AND s = 'abc'
            FROM gql.request(
                'RETURN CAST(1 AS INT16) AS a, CAST(2 AS INTEGER16) AS b, CAST(3 AS SIGNED INTEGER16) AS c, ' ||
                'CAST(4 AS SMALLINT) AS d, CAST(5 AS SMALL INTEGER) AS e, CAST(6 AS SIGNED SMALL INTEGER) AS f, ' ||
                'CAST(7 AS INT(4)) AS g, CAST(8 AS INTEGER(4)) AS h, CAST(9 AS SIGNED INTEGER(4)) AS i, ' ||
                'CAST(10.5 AS DECIMAL(8, 2)) AS j, CAST(11 AS DEC(5)) AS k, ' ||
                'CAST(1.5 AS FLOAT32) AS l, CAST(2.5 AS FLOAT(10)) AS m, CAST(3.5 AS FLOAT(53)) AS n, ' ||
                'CAST(''a'' AS CHAR) AS o, CAST(''abc'' AS CHAR(3)) AS p, ' ||
                'CAST(''abc'' AS VARCHAR(10)) AS q, CAST(''abc'' AS STRING(10)) AS r, CAST(''abc'' AS STRING(1, 10)) AS s'
            ) AS t(a int4, b int4, c int4, d int4, e int4, f int4,
                   g int4, h int4, i int4, j numeric, k numeric,
                   l float8, m float8, n float8,
                   o text, p text, q text, r text, s text));

    -- Batch B (G110, G112, G113, G114, G115) & Batch C (GF12, GF13, GQ08, GQ19)
    ASSERT (SELECT array_agg(feature_id ORDER BY feature_id, character_position)
            FROM gql.flag(
                'MATCH p = (a)-[e]->(b) YIELD a, e, b, p ' ||
                'FILTER WHERE e IS DIRECTED AND a IS SOURCE OF e AND b IS DESTINATION OF e ' ||
                'AND ALL_DIFFERENT(a, b) AND SAME(a, a) AND PROPERTY_EXISTS(a, id) ' ||
                'RETURN CARDINALITY(p) AS c1, CARDINALITY(ELEMENTS(p)) AS c2, SIZE(NODES(p)) AS s1, ' ||
                'SIZE(EDGES(p)) AS s2, CARDINALITY([1, 2, 3]) AS c3, SIZE(LIST[1, 2]) AS s3'
            )) = ARRAY['G004', 'G110', 'G112', 'G112', 'G113', 'G114', 'G115',
                       'GA09', 'GF04', 'GF12', 'GF12', 'GF12', 'GF13', 'GF13', 'GF13',
                       'GQ08', 'GQ19', 'GV50', 'GV50', 'GV50',
                       'PGGQL_PATH_ACCESSORS', 'PGGQL_PATH_ACCESSORS'];
    PERFORM gql.create_graph('annex_d_bc');
    PERFORM * FROM gql.execute(
        'annex_d_bc',
        $gql$INSERT (a:Person {name: 'Alice', age: 30})-[e:KNOWS {since: 2020}]->(b:Person {name: 'Bob'}) RETURN GRAPH_ID(e)$gql$
    ) AS t(id gql.graphid);
    -- WHERE builds a predicate tree separately from RETURN. Only the first
    -- pair fails for (a, a, b), so losing it would incorrectly admit the row.
    ASSERT NOT EXISTS (SELECT FROM gql.query('annex_d_bc', $gql$
        MATCH (a:Person)-[e:KNOWS]->(b:Person)
        WHERE ALL_DIFFERENT(a, a, b) RETURN GRAPH_ID(e)
    $gql$) AS t(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.query('annex_d_bc', $gql$
        MATCH (a:Person)-[e:KNOWS]->(b:Person)
        WHERE SAME(a, b) RETURN GRAPH_ID(e)
    $gql$) AS t(id gql.graphid));
    ASSERT (SELECT count(*) = 1 FROM gql.query('annex_d_bc', $gql$
        MATCH (a:Person)-[e:KNOWS]->(b:Person)
        WHERE SAME(a, a, a) AND ALL_DIFFERENT(a, b) RETURN GRAPH_ID(e)
    $gql$) AS t(id gql.graphid));
    ASSERT (SELECT dir AND NOT not_dir AND a_src AND NOT a_not_src AND b_dst AND NOT b_not_dst
               AND NOT b_src AND NOT a_dst
               AND diff_ab AND NOT diff_aa AND same_aa AND NOT same_ab
               AND has_name AND NOT b_has_age
               AND card_p = 3 AND card_elems = 3 AND size_nodes = 2 AND size_edges = 1
               AND card_list = 3 AND size_list = 2 AND empty_card = 0
            FROM gql.query('annex_d_bc', $gql$
                MATCH p = (a:Person {name: 'Alice'})-[e]->(b:Person {name: 'Bob'})
                YIELD a, e, b, p
                FILTER WHERE e.since = 2020
                FILTER a.age >= 30
                RETURN
                    e IS DIRECTED AS dir,
                    e IS NOT DIRECTED AS not_dir,
                    a IS SOURCE OF e AS a_src,
                    a IS NOT SOURCE OF e AS a_not_src,
                    b IS DESTINATION OF e AS b_dst,
                    b IS NOT DESTINATION OF e AS b_not_dst,
                    b IS SOURCE OF e AS b_src,
                    a IS DESTINATION OF e AS a_dst,
                    ALL_DIFFERENT(a, b) AS diff_ab,
                    ALL_DIFFERENT(a, a) AS diff_aa,
                    SAME(a, a) AS same_aa,
                    SAME(a, b) AS same_ab,
                    PROPERTY_EXISTS(a, name) AS has_name,
                    PROPERTY_EXISTS(b, age) AS b_has_age,
                    CARDINALITY(p) AS card_p,
                    CARDINALITY(ELEMENTS(p)) AS card_elems,
                    SIZE(NODES(p)) AS size_nodes,
                    SIZE(EDGES(p)) AS size_edges,
                    CARDINALITY([10, 20, 30]) AS card_list,
                    SIZE([10, 20]) AS size_list,
                    CARDINALITY(LIST[]) AS empty_card
            $gql$) AS t(
                dir bool, not_dir bool, a_src bool, a_not_src bool, b_dst bool, b_not_dst bool,
                b_src bool, a_dst bool,
                diff_ab bool, diff_aa bool, same_aa bool, same_ab bool,
                has_name bool, b_has_age bool,
                card_p int4, card_elems int4, size_nodes int4, size_edges int4,
                card_list int4, size_list int4, empty_card int4
            ));
    -- Verify YIELD restricts RETURN * columns to only yielded variables
    ASSERT (SELECT (a).id = '1'::gql.graphid
            FROM gql.query('annex_d_bc', $gql$
                MATCH (a:Person {name: 'Alice'})-[e]->(b:Person {name: 'Bob'})
                YIELD a
                RETURN *
            $gql$) AS t(a gql.node_value));

    -- Wave 2 Batch D: G037, GF10, GF11
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag(
                'MATCH (a)-[e]->? (b) ' ||
                'RETURN PERCENTILE_CONT(a.age, 0.5) AS pc, ' ||
                'PERCENTILE_DISC(a.age, 0.5) AS pd, ' ||
                'COLLECT_LIST(a.name) AS cl'
            )) = ARRAY['G037', 'GF10', 'GF11', 'GL04', 'GV50'];
    PERFORM * FROM gql.execute(
        'annex_d_bc',
        $gql$INSERT (c:Person {name: 'Carol', age: 40}), (d:Person {name: 'Dave', age: 20}) RETURN GRAPH_ID(c)$gql$
    ) AS t(id gql.graphid);
    ASSERT (SELECT cnt = 5
            FROM gql.query('annex_d_bc', 'MATCH (a:Person)-[e]->? (b:Person) RETURN COUNT(*) AS cnt GROUP BY ()') AS t(cnt int8));
    ASSERT (SELECT pc = 30.0 AND pd = 30.0
               AND jsonb_typeof(cl) = 'array' AND jsonb_array_length(cl) = 3
            FROM gql.query('annex_d_bc', $gql$
                MATCH (n:Person)
                WHERE n.age IS NOT NULL
                RETURN PERCENTILE_CONT(CAST(n.age AS FLOAT), 0.5) AS pc,
                       PERCENTILE_DISC(CAST(n.age AS FLOAT), 0.5) AS pd,
                       COLLECT_LIST(n.name) AS cl
                GROUP BY ()
            $gql$) AS t(pc float8, pd float8, cl jsonb));

    -- Wave 2 Batch E: GV01..GV41, GV61..GV72, GF07
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag(
                'RETURN CAST(1 AS INT8) AS v01, CAST(1 AS INT32) AS v02, CAST(1 AS INT64) AS v03, ' ||
                'CAST(1 AS INT128) AS v04, CAST(1 AS INT256) AS v05, CAST(1 AS SMALL INTEGER) AS v06, ' ||
                'CAST(1 AS BIG INTEGER) AS v07, CAST(1 AS UINT) AS v08, CAST(1 AS UINT8) AS v09, ' ||
                'CAST(1 AS UINT16) AS v10, CAST(1 AS UINT32) AS v11, CAST(1 AS UINT64) AS v12, ' ||
                'CAST(1 AS UINT128) AS v13, CAST(1 AS UINT256) AS v14, CAST(1 AS USMALLINT) AS v15, ' ||
                'CAST(1 AS UBIGINT) AS v16, CAST(1.0 AS FLOAT16) AS v17, CAST(1.0 AS FLOAT32) AS v18, ' ||
                'CAST(1.0 AS FLOAT64) AS v19, CAST(1.0 AS FLOAT128) AS v20, CAST(1.0 AS FLOAT256) AS v21, ' ||
                'CAST(1.0 AS REAL) AS v22, CAST(1.0 AS DOUBLE) AS v23, ' ||
                'X''4142'' AS v24, CAST(X''41'' AS BYTES(4)) AS v25, CAST(X''41'' AS BYTES(1, 4)) AS v26, ' ||
                'CAST(X''41'' AS VARBINARY) AS v27, CAST(X''41'' AS BINARY(2)) AS v28, ' ||
                'BTRIM(X''004100'', X''00'') AS v29, BYTE_LENGTH(X''4142'') AS v30, ' ||
                'DATE ''2026-04-12'' AS v31, TIME ''10:20:30+09:00'' AS v32, ' ||
                'TIMESTAMP ''2026-04-12T10:20:30+09:00'' AS v33, TIME ''10:20:30'' AS v34, ' ||
                'TIMESTAMP ''2026-04-12T10:20:30'' AS v35, DURATION ''P1Y2M'' AS v36, ' ||
                'CAST(DURATION ''P1D'' AS DURATION(DAY TO SECOND)) AS v37, ' ||
                'BTRIM(''  hi  '') AS v38, LTRIM(''  hi'') AS v39, RTRIM(''hi  '') AS v40, ' ||
                '1 IS TYPED TABLE AS v41, 1 IS TYPED ANY<INT | STRING> AS v42, ' ||
                '1 IS TYPED PROPERTY VALUE AS v43, 1 IS TYPED ANY AS v44, ' ||
                '1 IS TYPED NULL AS v45, 1 IS TYPED NOTHING AS v46'
            )) = ARRAY['GA05', 'GA06', 'GF05', 'GF07', 'GL04',
                       'GV01', 'GV02', 'GV03', 'GV05', 'GV06', 'GV07', 'GV08',
                       'GV10', 'GV11', 'GV12', 'GV13', 'GV14', 'GV15', 'GV16', 'GV18', 'GV19', 'GV20',
                       'GV21', 'GV23', 'GV24', 'GV25', 'GV26',
                       'GV35', 'GV36', 'GV37', 'GV38',
                       'GV39', 'GV40', 'GV41',
                       'GV61', 'GV65', 'GV66', 'GV67', 'GV68', 'GV70', 'GV71', 'GV72'];
    ASSERT (SELECT b = '\x414243'::bytea
               AND bl = 3 AND ol = 3
               AND bt = '\x4142'::bytea AND lt = '\x414200'::bytea AND rt = '\x004142'::bytea
               AND bcat = '\x4142'::bytea
               AND sbt = 'hi' AND slt = 'hi  ' AND srt = '  hi' AND sbtx = 'hi'
               AND dt = DATE '2026-04-12'
               AND tm = TIME '10:20:30'
               AND ts = TIMESTAMP '2026-04-12 10:20:30'
               AND dur = INTERVAL '3 days 4 hours 5 minutes 6 seconds'
            FROM gql.request($gql$
                RETURN X'414243' AS b,
                       BYTE_LENGTH(X'414243') AS bl,
                       OCTET_LENGTH(X'414243') AS ol,
                       BTRIM(X'00414200', X'00') AS bt,
                       LTRIM(X'00414200', X'00') AS lt,
                       RTRIM(X'00414200', X'00') AS rt,
                       X'41' || X'42' AS bcat,
                       BTRIM('  hi  ') AS sbt,
                       LTRIM('  hi  ') AS slt,
                       RTRIM('  hi  ') AS srt,
                       BTRIM('xxhixx', 'x') AS sbtx,
                       DATE '2026-04-12' AS dt,
                       TIME '10:20:30' AS tm,
                       TIMESTAMP '2026-04-12T10:20:30' AS ts,
                       DURATION 'P3DT4H5M6S' AS dur
            $gql$) AS t(
                b bytea, bl int4, ol int4,
                bt bytea, lt bytea, rt bytea, bcat bytea,
                sbt text, slt text, srt text, sbtx text,
                dt date, tm time, ts timestamp, dur interval
            ));

    -- Wave 2 Batch F: GA06, GV45, GV46, GV47, GV48, GV55, GV60, GQ21
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag(
                'OPTIONAL { MATCH (n) } ' ||
                'RETURN 1 IS TYPED INT AS t1, ''a'' IS NOT :: STRING NOT NULL AS t2, ' ||
                '1 IS TYPED RECORD {a :: RECORD {b :: INT}} AS t3, ' ||
                '1 IS TYPED ANY RECORD AS t4, 1 IS TYPED PATH AS t5, 1 IS TYPED GRAPH AS t6, ' ||
                'RECORD {a: 1, b: ''x''} AS r, RECORD {a: 1}.a AS ra'
            )) = ARRAY['GA06', 'GQ21', 'GV45', 'GV46', 'GV47', 'GV48', 'GV55', 'GV60', 'GV90'];
    ASSERT (SELECT t_int AND t_not_str AND t_str_nn AND NOT t_null_nn AND t_null_int
               AND rec = '{"a": 10, "b": "hello"}'::jsonb
               AND rec_a = '10'::jsonb
            FROM gql.request($gql$
                RETURN 1 IS TYPED INTEGER AS t_int,
                       1 IS NOT TYPED STRING AS t_not_str,
                       'hi' IS :: STRING NOT NULL AS t_str_nn,
                       NULL IS TYPED INT NOT NULL AS t_null_nn,
                       NULL IS TYPED INT AS t_null_int,
                       RECORD {a: 10, b: 'hello'} AS rec,
                       RECORD {a: 10, b: 'hello'}.a AS rec_a
            $gql$) AS t(
                t_int bool, t_not_str bool, t_str_nn bool, t_null_nn bool, t_null_int bool,
                rec jsonb, rec_a jsonb
            ));

    -- Wave 2 Batch G: GQ09, GQ10, GQ11, GQ24
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag(
                'LET x = 1 LET y = x + 2 ' ||
                'FOR z IN [10, 20] WITH ORDINALITY ord ' ||
                'RETURN y + z + ord AS v ' ||
                'UNION ALL ' ||
                'FOR item IN [''a'', ''b''] WITH OFFSET off ' ||
                'RETURN off AS v'
            )) = ARRAY['GQ03', 'GQ09', 'GQ10', 'GQ11', 'GQ24', 'GV50'];
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[14::numeric, 25::numeric]
            FROM gql.request($gql$
                LET x = 1 LET y = x + 2
                FOR z IN [10, 20] WITH ORDINALITY ord
                RETURN y + z + ord AS v
            $gql$) AS t(v numeric));
    ASSERT (SELECT array_agg(off ORDER BY off) = ARRAY[0::int8, 1::int8, 2::int8]
            FROM gql.request($gql$
                FOR item IN ['a', 'b', 'c'] WITH OFFSET off
                RETURN off
            $gql$) AS t(off int8));

    -- Wave 2 Batch H: GQ02, GQ03, GQ04, GQ05, GQ06, GQ07
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag(
                'RETURN 1 AS x UNION RETURN 2 AS x UNION ALL RETURN 3 AS x ' ||
                'UNION MAX RETURN 4 AS x EXCEPT RETURN 5 AS x EXCEPT ALL RETURN 6 AS x ' ||
                'INTERSECT RETURN 7 AS x INTERSECT ALL RETURN 8 AS x OTHERWISE RETURN 9 AS x'
            )) = ARRAY['GQ02', 'GQ03', 'GQ04', 'GQ05', 'GQ06', 'GQ07',
                        'PGGQL_MIXED_QUERY_CONJUNCTIONS', 'PGGQL_UNION_MAX'];
    ASSERT (SELECT array_agg(x ORDER BY x) = ARRAY[1::numeric, 2::numeric]
            FROM gql.request('RETURN 1 AS x UNION RETURN 2 AS x UNION RETURN 1 AS x') AS t(x numeric));
    ASSERT (SELECT array_agg(x ORDER BY x) = ARRAY[1::numeric, 1::numeric, 2::numeric]
            FROM gql.request('RETURN 1 AS x UNION ALL RETURN 2 AS x UNION ALL RETURN 1 AS x') AS t(x numeric));
    ASSERT (SELECT array_agg(x ORDER BY x) = ARRAY['42'::jsonb]
            FROM gql.query('annex_d_bc', 'MATCH (n:Missing) RETURN 1 AS x OTHERWISE RETURN 42 AS x') AS t(x jsonb));
    ASSERT (SELECT array_agg(x ORDER BY x) = ARRAY['10'::jsonb]
            FROM gql.query('annex_d_bc', 'RETURN 10 AS x OTHERWISE RETURN 42 AS x') AS t(x jsonb));
    ASSERT (SELECT array_agg(x ORDER BY x) = ARRAY[2::numeric]
            FROM gql.request('RETURN 1 AS x UNION ALL RETURN 2 AS x INTERSECT RETURN 2 AS x') AS t(x numeric));
    ASSERT (SELECT array_agg(x ORDER BY x) = ARRAY[1::numeric, 2::numeric]
            FROM gql.request('RETURN 1 AS x UNION ALL RETURN 1 AS x UNION ALL RETURN 2 AS x EXCEPT ALL RETURN 1 AS x') AS t(x numeric));

    -- Wave 3 Batch I: GB01, GB02, GV65, GV70, GA01, GA04, GA08, GE01-GE06, GE08, GQ18, GL12, GD03, GD04, GC01, GC02, GG05, GH01, GG20-GG26
    PERFORM set_config('pg_gql.allow_double_minus_comments', 'on', true);
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag(E'RETURN 1 -- double minus comment\nAS x'))
           = ARRAY['GB02'];
    ASSERT (SELECT x = 1 FROM gql.request(E'RETURN 1 -- comment\nAS x') AS t(x numeric));
    PERFORM set_config('pg_gql.allow_double_minus_comments', 'off', true);

    PERFORM set_config('pg_gql.allow_long_identifiers', 'on', true);
    ASSERT 'GB01' IN (SELECT feature_id FROM gql.flag('RETURN 1 AS ' || repeat('a', 128)));
    PERFORM set_config('pg_gql.allow_long_identifiers', 'off', true);

    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag(
                'RETURN 1 IS TYPED ANY VALUE AS a, ' ||
                '1 IS TYPED INT64 | STRING AS b, ' ||
                '1 IS TYPED PROPERTY VALUE AS c, ' ||
                'NULL IS TYPED NULL AS d, ' ||
                '1 IS TYPED NOTHING AS e'
            )) = ARRAY['GA06', 'GV12', 'GV65', 'GV66', 'GV67', 'GV68', 'GV70', 'GV71', 'GV72'];

    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('RETURN INFINITY AS inf, -INFINITY AS ninf, NAN AS nan_val, CAST(''Infinity'' AS FLOAT64) AS cinf'))
           = ARRAY['GA01', 'GA05', 'GV24'];
    ASSERT (SELECT inf = 'Infinity'::float8 AND ninf = '-Infinity'::float8 AND nan_val = 'NaN'::float8
            FROM gql.request('RETURN INFINITY AS inf, -INFINITY AS ninf, NAN AS nan_val')
            AS t(inf float8, ninf float8, nan_val float8));

    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('RETURN [1, 2] = [1, 2] AS eq, [1, 2] <> [1, 3] AS ne, RECORD {a: 1} = RECORD {a: 1} AS req'))
           = ARRAY['GV45', 'GV50'];
    ASSERT (SELECT eq AND ne AND req
            FROM gql.request('RETURN LIST [1, 2] = ARRAY [1, 2] AS eq, LIST [1, 2] <> LIST [1, 3] AS ne, RECORD {a: 1} = RECORD {a: 1} AS req')
            AS t(eq bool, ne bool, req bool));
    ASSERT (SELECT eq AND ne AND req
            FROM gql.query('annex_d_bc', 'RETURN [1, 2] = [1, 2] AS eq, [1, 2] <> [1, 3] AS ne, {a: 1} = RECORD {a: 1} AS req')
            AS t(eq bool, ne bool, req bool));

    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('RETURN GQLSTATUS AS status'))
           = ARRAY['GA08'];
    ASSERT (SELECT code = '"00000"'::jsonb AND msg = '"successful completion"'::jsonb
            FROM gql.request('RETURN GQLSTATUS.GQLSTATUS AS code, GQLSTATUS.MESSAGE_TEXT AS msg')
            AS t(code jsonb, msg jsonb));

    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('RETURN LET a = 2, b = 3 IN a * b + 1 END AS x'))
           = ARRAY['GE03'];
    ASSERT (SELECT x = 7 FROM gql.request('RETURN LET a = 2, b = 3 IN a * b + 1 END AS x') AS t(x numeric));

    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('RETURN PATH [1, 2, 3] AS p'))
           = ARRAY['GE06'];
    ASSERT (SELECT p = '[1, 2, 3]'::jsonb FROM gql.request('RETURN PATH [1, 2, 3] AS p') AS t(p jsonb));

    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('RETURN VALUE { RETURN 42 AS v } AS ans'))
           = ARRAY['GQ18'];
    ASSERT (SELECT ans = 42 FROM gql.request('RETURN VALUE { RETURN 42 AS v } AS ans') AS t(ans numeric));

    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('RETURN TIMESTAMP ''2026-04-12 10:20:30+00:00'' AS ts, INTERVAL ''2'' DAY AS dur'))
           = ARRAY['GL12', 'GV40', 'GV41'];
    ASSERT (SELECT dur = INTERVAL '2 days'
            FROM gql.request('RETURN INTERVAL ''2'' DAY AS dur') AS t(dur interval));

    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('USE GRAPH $g RETURN 1 AS x'))
           = ARRAY['GE01', 'GE04', 'GQ01'];
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('USE $' || '$g RETURN 1 AS x'))
           = ARRAY['GE01', 'GE04', 'GE08', 'GQ01'];
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('FOR x IN TABLE $t RETURN x AS x'))
           = ARRAY['GE02', 'GE05', 'GQ10', 'GQ23'];
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('FOR x IN $' || '$t RETURN x AS x'))
           = ARRAY['GE02', 'GE05', 'GE08', 'GQ10', 'GQ23'];

    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('MATCH (n:Person) DELETE (n)'))
           = ARRAY['GD01', 'GD04'];
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('MATCH (n:Person) DELETE VALUE { RETURN n }'))
           = ARRAY['GD01', 'GD03', 'GQ18'];

    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('CREATE SCHEMA IF NOT EXISTS /my_gql_schema DROP SCHEMA IF EXISTS /my_gql_schema'))
           = ARRAY['GC01', 'GC02'];
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('CREATE GRAPH g_copy ANY AS COPY OF g_src CREATE GRAPH g_ext ANY AS COPY OF EXTERNAL ''/ext/g'''))
           = ARRAY['GC04', 'GG01', 'GG05', 'GH01'];
    PERFORM gql.execute_ddl('CREATE SCHEMA IF NOT EXISTS /annex_d_schema');
    PERFORM gql.execute_ddl('DROP SCHEMA IF EXISTS /annex_d_schema');
    PERFORM gql.execute_ddl('CREATE GRAPH annex_d_copy ANY AS COPY OF annex_d_bc');
    ASSERT (SELECT count(*) = 4 FROM gql.nodes('annex_d_copy'));
    PERFORM gql.drop_graph('annex_d_copy');

    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag(
                'CREATE GRAPH TYPE gt_full AS { ' ||
                'NODE TYPE Person (:Person => :Human { id :: INT64, name :: STRING }), ' ||
                'NODE TYPE Company (:Company { id :: INT64 }), ' ||
                'NODE TYPE Tag (=> :Tagged), ' ||
                '(:Person)-[:REL]->(:Company), ' ||
                '(:Company)-[:REL]->(:Person) ' ||
                '}'
            )) = ARRAY['GG02', 'GG20', 'GG21', 'GG22', 'GG23', 'GG24', 'GG25', 'GV12'];

    -- Wave 3 Batch J: GS01-GS08, GS10-GS16, GT01-GT03, GQ20, GQ23, GP01-GP18
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag(
                'SESSION SET GRAPH $g = CURRENT_GRAPH ' ||
                'SESSION SET PROPERTY GRAPH IF NOT EXISTS $g2 = GRAPH { RETURN 1 AS v } ' ||
                'SESSION SET BINDING TABLE $t = TABLE { RETURN 1 AS a } ' ||
                'SESSION SET TABLE $t2 = $other_t ' ||
                'SESSION SET VALUE $v = VALUE { RETURN 1 AS x } ' ||
                'SESSION SET VALUE IF NOT EXISTS $v2 = 42 ' ||
                'SESSION SET TIME ZONE ''+09:00'' ' ||
                'SESSION RESET ALL CHARACTERISTICS ' ||
                'SESSION RESET SCHEMA ' ||
                'SESSION RESET PROPERTY GRAPH ' ||
                'SESSION RESET TIME ZONE ' ||
                'SESSION RESET ALL PARAMETERS ' ||
                'SESSION RESET PARAMETER $v'
            )) = ARRAY['GQ18', 'GS01', 'GS02', 'GS03', 'GS04', 'GS05', 'GS06', 'GS07', 'GS08',
                       'GS10', 'GS11', 'GS12', 'GS13', 'GS14', 'GS15', 'GS16'];
    PERFORM gql.request('SESSION SET TIME ZONE ''+09:00''');
    ASSERT gql.session_time_zone_displacement() = '+09:00';
    PERFORM gql.request('SESSION RESET TIME ZONE');
    ASSERT gql.session_time_zone_displacement() = '+00:00';
    PERFORM gql.request('SESSION RESET ALL CHARACTERISTICS');
    PERFORM gql.request('SESSION RESET SCHEMA');
    PERFORM gql.request('SESSION RESET ALL PARAMETERS');
    PERFORM gql.request('SESSION RESET PARAMETER $v');

    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('START TRANSACTION READ ONLY, READ WRITE'))
           = ARRAY['GT01', 'GT02'];
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('COMMIT'))
           = ARRAY['GT01'];
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('ROLLBACK'))
           = ARRAY['GT01'];
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('USE g1 MATCH (n) RETURN n AS n NEXT USE g2 MATCH (m) RETURN m AS m'))
           = ARRAY['GQ01', 'GQ20', 'GT03'];
    -- Transaction control is recognized by the flagger only.
    -- query_write_safety checks rejection and PostgreSQL rollback.

    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('RETURN 1 AS v NEXT YIELD v RETURN v AS v'))
           = ARRAY['GQ20'];
    ASSERT (SELECT v = '1'::jsonb FROM gql.request('RETURN 1 AS v NEXT YIELD v RETURN v') AS t(v jsonb));
    ASSERT (SELECT v = '1'::jsonb AND ok = 'true'::jsonb
            FROM gql.request('RETURN 1 AS `a b`, TRUE AS ok NEXT YIELD "a b" AS v, ok RETURN v, ok')
            AS t(v jsonb, ok jsonb));
    ASSERT (SELECT sum_val = 30
            FROM gql.query('annex_d_bc', 'RETURN 10 AS a, 20 AS b NEXT YIELD a AS x, b RETURN x + b AS sum_val')
            AS t(sum_val numeric));

    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('FOR r IN TABLE { RETURN 10 AS a, 20 AS b } WITH ORDINALITY ord RETURN r.a AS a, r.b AS b, ord AS ord'))
           = ARRAY['GQ11', 'GQ23'];
    ASSERT (SELECT a = '10'::jsonb AND b = '20'::jsonb AND ord = 1
            FROM gql.query('annex_d_bc', 'FOR r IN TABLE { RETURN 10 AS a, 20 AS b } WITH ORDINALITY ord RETURN r.a AS a, r.b AS b, ord')
            AS t(a jsonb, b jsonb, ord int8));

    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag(
                'CALL { RETURN 1 AS x } RETURN x AS x ' ||
                'UNION ALL ' ||
                'CALL (a) { RETURN 1 AS x } YIELD x AS y RETURN y AS y ' ||
                'UNION ALL ' ||
                'CALL my_proc(TABLE { RETURN 1 AS a }, GRAPH CURRENT_GRAPH) YIELD out_col RETURN 1 AS v ' ||
                'UNION ALL ' ||
                '{ AT HOME_SCHEMA VALUE x = 10 VALUE y = VALUE { RETURN 20 AS v } ' ||
                'TABLE t = TABLE { RETURN 1 AS c } TABLE t2 = t ' ||
                'GRAPH g = CURRENT_GRAPH GRAPH g2 = GRAPH { RETURN 1 AS d } RETURN x AS x } ' ||
                'UNION ALL ' ||
                '{ CREATE GRAPH g_tmp ANY NEXT RETURN 1 AS v }'
            )) = ARRAY['GC04', 'GG01', 'GP01', 'GP02', 'GP03', 'GP04', 'GP05', 'GP06', 'GP07',
                       'GP08', 'GP09', 'GP10', 'GP11', 'GP12', 'GP13', 'GP14', 'GP15', 'GP16',
                       'GP17', 'GP18', 'GQ03', 'GQ18', 'GQ20'];
    ASSERT (SELECT x = '7'::jsonb FROM gql.query('annex_d_bc', 'CALL { RETURN 7 AS x } RETURN x') AS t(x jsonb));
    ASSERT (SELECT total = 7 FROM gql.query('annex_d_bc', 'CALL () { RETURN 3 AS a, 4 AS b } YIELD a AS x, b RETURN x + b AS total') AS t(total numeric));
    ASSERT (SELECT total = 42 FROM gql.query('annex_d_bc', '{ AT HOME_SCHEMA VALUE x = 15 VALUE y = 27 RETURN x + y AS total }') AS t(total numeric));
    ASSERT (SELECT sum_val = 11 FROM gql.query('annex_d_bc', '{ TABLE t = TABLE { RETURN 5 AS a, 6 AS b } FOR r IN t RETURN r.a + r.b AS sum_val }') AS t(sum_val numeric));

    -- Wave 3 Batch K: G030, G031, G032, G033, G043, G045, G046, G080, G082
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id)
            FROM gql.flag('MATCH (a:Person)(b:Person) RETURN a AS a, b AS b'))
           = ARRAY['G046'];
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id) = ARRAY['G043', 'G045', 'GA04']
                AND array_agg(character_position) FILTER (WHERE feature_id = 'GA04') = ARRAY[1]
            FROM gql.flag(
                'MATCH (a)~[e1]~(b)<~[e2]~(c)~[e3]~>(d), ' ||
                '(a)~(b)<~(c)~>(d) RETURN a AS a'
            ));
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id) = ARRAY['G030', 'GA04']
                AND array_agg(character_position) FILTER (WHERE feature_id = 'GA04') = ARRAY[1]
            FROM gql.flag('MATCH (a)-[:KNOWS]->(b) |+| (a)-[:LIKES]->(b) RETURN a AS a, b AS b'));
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id) = ARRAY['G030', 'G031', 'GA04']
                AND array_agg(character_position) FILTER (WHERE feature_id = 'GA04') = ARRAY[1]
            FROM gql.flag('MATCH (a)-[:KNOWS]->(c)-[:KNOWS]->(b) |+| (a)-[:LIKES]->(b) RETURN a AS a, b AS b'));
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id) = ARRAY['G032', 'GA04']
                AND array_agg(character_position) FILTER (WHERE feature_id = 'GA04') = ARRAY[1]
            FROM gql.flag('MATCH (a)-[:KNOWS]->(b) | (a)-[:LIKES]->(b) RETURN a AS a, b AS b'));
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id) = ARRAY['G032', 'G033', 'GA04']
                AND array_agg(character_position) FILTER (WHERE feature_id = 'GA04') = ARRAY[1]
            FROM gql.flag('MATCH (a)-[:KNOWS]->(c)-[:KNOWS]->(b) | (a)-[:LIKES]->(b) RETURN a AS a, b AS b'));
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id) = ARRAY['G080', 'GA04']
                AND array_agg(character_position) FILTER (WHERE feature_id = 'GA04') = ARRAY[1]
            FROM gql.flag('MATCH (a)-/KNOWS/->(b) RETURN a AS a, b AS b'));
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id) = ARRAY['G080', 'G082', 'GA04']
                AND array_agg(character_position) FILTER (WHERE feature_id = 'GA04') = ARRAY[1]
            FROM gql.flag('MATCH (a)-/<KNOWS/-(b) RETURN a AS a, b AS b'));
    ASSERT (SELECT array_agg(DISTINCT feature_id ORDER BY feature_id) = ARRAY['G080', 'G082', 'GA04']
                AND array_agg(character_position) FILTER (WHERE feature_id = 'GA04') = ARRAY[1]
            FROM gql.flag('MATCH (a)-/-KNOWS/->(b) RETURN a AS a, b AS b'));

    -- G046 execution: adjacent vertex patterns bind the same graph vertex
    ASSERT (SELECT a_name = '"Alice"'::jsonb AND b_name = '"Alice"'::jsonb AND same_id
            FROM gql.query('annex_d_bc',
                'MATCH (a:Person)(b:Person WHERE b.name = ''Alice'') ' ||
                'RETURN a.name AS a_name, b.name AS b_name, GRAPH_ID(a) = GRAPH_ID(b) AS same_id'
            ) AS t(a_name jsonb, b_name jsonb, same_id bool));

    -- G043 and G045 execution: undirected / left-or-undirected / undirected-or-right edges
    ASSERT (SELECT out_ok AND in_ok AND NOT undir_ok
               AND abb_out AND abb_in AND NOT abb_undir
            FROM gql.query('annex_d_bc', $gql$
                RETURN
                    EXISTS { MATCH (a:Person {name: 'Alice'})~[e:KNOWS]~>(b:Person {name: 'Bob'}) RETURN e } AS out_ok,
                    EXISTS { MATCH (b:Person {name: 'Bob'})<~[e:KNOWS]~(a:Person {name: 'Alice'}) RETURN e } AS in_ok,
                    EXISTS { MATCH (a:Person)~[e:KNOWS]~(b:Person) RETURN e } AS undir_ok,
                    EXISTS { MATCH (a:Person {name: 'Alice'})~>(b:Person {name: 'Bob'}) RETURN a } AS abb_out,
                    EXISTS { MATCH (b:Person {name: 'Bob'})<~(a:Person {name: 'Alice'}) RETURN a } AS abb_in,
                    EXISTS { MATCH (a:Person)~(b:Person) RETURN a } AS abb_undir
            $gql$) AS t(out_ok bool, in_ok bool, undir_ok bool,
                        abb_out bool, abb_in bool, abb_undir bool));

    -- G030, G031, G032, G033 execution: path multiset alternation and path union
    ASSERT (SELECT u1 AND m1 AND p1
            FROM gql.query('annex_d_bc', $gql$
                RETURN
                    EXISTS { MATCH (a:Person {name: 'Alice'})-[:KNOWS]->(b:Person) | (a)-[:LIKES]->(b) RETURN a } AS u1,
                    EXISTS { MATCH (a:Person {name: 'Alice'})-[:KNOWS]->(b:Person) |+| (a)-[:LIKES]->(b) RETURN a } AS m1,
                    EXISTS { MATCH (a:Person {name: 'Alice'})((-[:KNOWS]->)|(-[:LIKES]->))(b:Person {name: 'Bob'}) RETURN a } AS p1
            $gql$) AS t(u1 bool, m1 bool, p1 bool));
    ASSERT (SELECT count(*) >= 1
            FROM gql.query('annex_d_bc', $gql$
                MATCH (a:Person)-[:KNOWS]->{1,2}(b:Person) |+| (a)-[:LIKES]->(b)
                WHERE a.name = 'Alice' AND b.name = 'Bob'
                RETURN b.name AS b_name
            $gql$) AS t(b_name jsonb));

    -- G039, G080, G081, G082 execution: simplified path pattern expressions
    ASSERT (SELECT s_basic AND s_union AND s_left AND s_any
            FROM gql.query('annex_d_bc', $gql$
                RETURN
                    EXISTS { MATCH (a:Person {name: 'Alice'})-/KNOWS/->(b:Person {name: 'Bob'}) RETURN a } AS s_basic,
                    EXISTS { MATCH (a:Person {name: 'Alice'})-/KNOWS|LIKES/->(b:Person {name: 'Bob'}) RETURN a } AS s_union,
                    EXISTS { MATCH (b:Person {name: 'Bob'})-/<KNOWS/-(a:Person {name: 'Alice'}) RETURN a } AS s_left,
                    EXISTS { MATCH (b:Person {name: 'Bob'})-/-KNOWS/->(a:Person {name: 'Alice'}) RETURN a } AS s_any
            $gql$) AS t(s_basic bool, s_union bool, s_left bool, s_any bool));
    ASSERT (SELECT count(*) >= 1
            FROM gql.query('annex_d_bc', $gql$
                MATCH (a:Person)-/KNOWS{1,2}/->(b:Person)
                WHERE a.name = 'Alice' AND b.name = 'Bob'
                RETURN b.name AS b_name
            $gql$) AS t(b_name jsonb));

    PERFORM gql.drop_graph('annex_d_bc');
    ROLLBACK;
END $$;

DROP ROLE gql_typed_reader;
DROP EXTENSION pg_gql;
\echo Packed scalar input width checks passed
SELECT 'GQL graph DDL checks passed';
