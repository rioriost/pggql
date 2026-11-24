-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
SET search_path = pg_catalog, gql;
CREATE EXTENSION pg_gql;
SET pg_gql.enable_chunk_expand = on;
CREATE ROLE gql_rls_owner;
CREATE ROLE gql_tenant_a;
CREATE ROLE gql_tenant_b;
CREATE ROLE gql_rls_bypass BYPASSRLS;
SELECT format('GRANT CREATE ON DATABASE %I TO gql_rls_owner', current_database()) \gexec
GRANT USAGE ON SCHEMA gql TO gql_rls_owner, gql_tenant_a, gql_tenant_b, gql_rls_bypass;
SET ROLE gql_rls_owner;
DO $$
BEGIN
    PERFORM gql.create_graph('tenant_graph');
    PERFORM gql.create_node('tenant_graph', '{"tenant":"gql_tenant_a"}');
    PERFORM gql.create_node('tenant_graph', '{"tenant":"gql_tenant_b"}');
    PERFORM gql.create_node('tenant_graph', '{"tenant":"gql_tenant_a"}');
    PERFORM gql.create_node('tenant_graph', '{"tenant":"gql_tenant_b"}');
    PERFORM gql.create_edge('tenant_graph', '1', '2', 'HIDDEN_TARGET', '{"tenant":"gql_tenant_a"}');
    PERFORM gql.create_edge('tenant_graph', '2', '3', 'HIDDEN_SOURCE', '{"tenant":"gql_tenant_a"}');
    PERFORM gql.create_edge('tenant_graph', '1', '3', 'VISIBLE', '{"tenant":"gql_tenant_a"}');
    PERFORM gql.create_edge('tenant_graph', '2', '4', 'VISIBLE', '{"tenant":"gql_tenant_b"}');
    PERFORM gql.create_edge('tenant_graph', '4', '1', 'HIDDEN_TARGET', '{"tenant":"gql_tenant_b"}');
    PERFORM gql.create_edge('tenant_graph', '3', '3', 'LOOP', '{"tenant":"gql_tenant_a"}');
    PERFORM gql.create_edge('tenant_graph', '1', '3', 'EDGE_POLICY_ONLY', '{"tenant":"gql_tenant_b"}');
    ASSERT gql.compact('tenant_graph') > 0;
END;
$$;
ALTER TABLE tenant_graph.nodes ENABLE ROW LEVEL SECURITY;
ALTER TABLE tenant_graph.edges ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_nodes ON tenant_graph.nodes
    USING (properties->>'tenant' = current_user)
    WITH CHECK (properties->>'tenant' = current_user);
CREATE POLICY tenant_edges ON tenant_graph.edges
    USING (properties->>'tenant' = current_user)
    WITH CHECK (properties->>'tenant' = current_user);
GRANT USAGE ON SCHEMA tenant_graph TO gql_tenant_a, gql_tenant_b, gql_rls_bypass;
GRANT SELECT ON ALL TABLES IN SCHEMA tenant_graph TO gql_tenant_a, gql_tenant_b, gql_rls_bypass;
GRANT INSERT ON tenant_graph._ids, tenant_graph.nodes, tenant_graph.edges TO gql_tenant_a;
GRANT UPDATE (properties) ON tenant_graph.nodes, tenant_graph.edges TO gql_tenant_a;
GRANT UPDATE (id) ON tenant_graph.nodes TO gql_tenant_a;
GRANT DELETE ON tenant_graph.nodes, tenant_graph.edges TO gql_tenant_a;
GRANT USAGE ON SEQUENCE tenant_graph.id_seq TO gql_tenant_a;
SET ROLE gql_tenant_a;
DO $$
DECLARE
    new_node gql.graphid;
    new_edge gql.graphid;
    query_plan jsonb;
BEGIN
    ASSERT NOT gql._use_adjacency('tenant_graph');
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) FROM gql.nodes('tenant_graph')) =
        ARRAY[1, 3]::bigint[];
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) FROM gql.edges('tenant_graph')) =
        ARRAY[7, 10]::bigint[];
    ASSERT (SELECT array_agg(id::bigint ORDER BY id)
        FROM gql.query('tenant_graph', 'MATCH (a)-[e]->(b) RETURN GRAPH_ID(e)')
        AS t(id gql.graphid)) = ARRAY[7, 10]::bigint[];
    ASSERT (SELECT array_agg((edge).id::bigint ORDER BY (edge).id) = ARRAY[7,10]::bigint[]
                   AND bool_and((edge).properties->>'tenant' = current_user)
            FROM gql.query('tenant_graph', 'MATCH ()-[e]->() RETURN e')
            AS t(edge gql.edge_value)), 'projecting the edge still requires both endpoints to be visible';
    ASSERT (SELECT (node).id = '3' AND (node).properties->>'tenant' = current_user
            FROM gql.query('tenant_graph',
                'MATCH (a)-[]->{2}(b) WHERE GRAPH_ID(a) = 1 RETURN b')
            AS t(node gql.node_value)), 'a node value cannot come from an invisible quantified match';
    ASSERT (SELECT array_agg(id::bigint ORDER BY id)
        FROM gql.query('tenant_graph', 'MATCH ()<-[e]-() RETURN GRAPH_ID(e)')
        AS t(id gql.graphid)) = ARRAY[7, 10]::bigint[];
    ASSERT (SELECT count(*) FROM gql.walk('tenant_graph', '1', 3, 'out', 4)) = 4;
    ASSERT (SELECT count(*) FROM gql.query('tenant_graph',
        'MATCH WALK (a)-[]->{2}(b) WHERE GRAPH_ID(a) = 1 RETURN GRAPH_ID(b)',
        '{}',1,3) AS t(id gql.graphid) WHERE id = '3') = 1,
        'quantified paths must reject hidden intermediate nodes and edges';
    ASSERT (SELECT count(*) FROM gql.query('tenant_graph',
        'MATCH TRAIL (a)-[]->{2}(b) WHERE GRAPH_ID(a) = 1 RETURN GRAPH_ID(b)')
        AS t(id gql.graphid)) = 1;
    ASSERT (SELECT count(*) FROM gql.query('tenant_graph',
        'MATCH ACYCLIC (a)-[]->{2}(b) WHERE GRAPH_ID(a) = 1 RETURN GRAPH_ID(b)')
        AS t(id gql.graphid)) = 0;
    ASSERT (SELECT id::bigint FROM gql.query('tenant_graph',
        'MATCH TRAIL (a)<-[]-{2}(b) WHERE GRAPH_ID(a) = 3 RETURN GRAPH_ID(b)',
        '{}',1,4) AS t(id gql.graphid)) = 1;
    ASSERT (SELECT count(*) FROM gql.query('tenant_graph',
        'MATCH WALK (a)-[]->{0,3}(b) WHERE GRAPH_ID(a) = 2 RETURN GRAPH_ID(b)',
        '{}',1,1) AS t(id gql.graphid)) = 0;
    ASSERT (SELECT hops = 2 AND nodes::bigint[] = ARRAY[1,3,3]::bigint[]
        AND edges::bigint[] = ARRAY[7,10]::bigint[]
        FROM gql.query('tenant_graph',
            'MATCH WALK p = (a)-[]->{2}(b) WHERE GRAPH_ID(a) = 1
             RETURN PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p)','{}',1,3)
        AS t(hops integer,nodes gql.graphid[],edges gql.graphid[]));
    ASSERT (SELECT nodes::bigint[] = ARRAY[3,3,1]::bigint[]
        AND edges::bigint[] = ARRAY[10,7]::bigint[] FROM gql.query('tenant_graph',
            'MATCH TRAIL p = (a)<-[]-{2}(b) WHERE GRAPH_ID(a) = 3
             RETURN NODE_IDS(p), EDGE_IDS(p)','{}',1,4)
        AS t(nodes gql.graphid[],edges gql.graphid[]));
    ASSERT (SELECT array_agg(nodes::bigint[] ORDER BY edges) = ARRAY[[1,3,1],[1,3,3]]::bigint[][]
                AND array_agg(edges::bigint[] ORDER BY edges) = ARRAY[[7,7],[7,10]]::bigint[][]
        FROM gql.query('tenant_graph',
            'MATCH WALK p = (a)-[]-{2}(b) WHERE GRAPH_ID(a) = 1 RETURN NODE_IDS(p), EDGE_IDS(p)',
            '{}',2,4) AS t(nodes gql.graphid[],edges gql.graphid[])),
        'both orientations must recheck edge and node policies when Chunk Expand is enabled';
    ASSERT (SELECT count(*) = 1 AND bool_and(ns::bigint[] = ARRAY[1,3,1]::bigint[]
                                           AND es::bigint[] = ARRAY[7,7]::bigint[])
            FROM gql.query('tenant_graph',
                'MATCH SIMPLE p = (a WHERE GRAPH_ID(a) = 1)-[]-{2}(b WHERE GRAPH_ID(b) = 1)
                 RETURN NODE_IDS(p), EDGE_IDS(p)','{}',1,3)
            AS t(ns gql.graphid[],es gql.graphid[])),
            'inline predicates must not admit hidden edges or intermediate nodes';
    ASSERT NOT EXISTS (SELECT FROM gql.walk('tenant_graph', '1', 3) WHERE node_id = '2');
    ASSERT (SELECT count(*) FROM gql.walk('tenant_graph', '2', 3)) = 0;
    ASSERT (SELECT count(*) FROM gql.walk('tenant_graph', '3', 1, 'in')) = 3;
    ASSERT (SELECT count(*) FROM tenant_graph._adj_base) = 0;
    ASSERT (SELECT count(*) FROM tenant_graph._adj_delta) = 0;
    ASSERT (SELECT count(*) FROM tenant_graph._ids) = 0;
    PERFORM set_config('enable_seqscan', 'off', true);
    EXECUTE 'EXPLAIN (FORMAT JSON, COSTS OFF)
             SELECT id FROM tenant_graph.nodes WHERE id = ''1''::gql.graphid'
        INTO query_plan;
    ASSERT jsonb_path_exists(query_plan, '$.**."Index Cond"'),
        'RLS point lookups must retain an indexable ID condition';
    ASSERT NOT gql.delete_node('tenant_graph', '2');
    ASSERT NOT gql.delete_edge('tenant_graph', '8');
    ASSERT NOT gql.set_properties('tenant_graph', '2', '{"tenant":"gql_tenant_a"}');
    ASSERT gql.set_properties('tenant_graph', '1', '{"tenant":"gql_tenant_a","value":2}');
    BEGIN
        PERFORM gql.create_edge('tenant_graph', '1', '2', 'DENIED', '{"tenant":"gql_tenant_a"}');
        RAISE EXCEPTION 'API linked a hidden endpoint';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
    BEGIN
        new_edge := nextval('tenant_graph.id_seq')::gql.graphid;
        INSERT INTO tenant_graph._ids (id, kind) VALUES (new_edge, 'e');
        INSERT INTO tenant_graph.edges (id, source, target, label, properties)
        VALUES (new_edge, '1', '2', 'DENIED', '{"tenant":"gql_tenant_a"}');
        RAISE EXCEPTION 'direct SQL linked a hidden endpoint';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
    BEGIN
        PERFORM gql.create_node('tenant_graph', '{"tenant":"gql_tenant_b"}');
        RAISE EXCEPTION 'INSERT bypassed WITH CHECK';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM gql.create_edge('tenant_graph', '1', '3', 'DENIED', '{"tenant":"gql_tenant_b"}');
        RAISE EXCEPTION 'edge INSERT bypassed WITH CHECK';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM gql.set_properties('tenant_graph', '1', '{"tenant":"gql_tenant_b"}');
        RAISE EXCEPTION 'UPDATE changed the tenant';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM gql.compact('tenant_graph');
        RAISE EXCEPTION 'tenant published a partial graph';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    new_node := gql.create_node('tenant_graph', '{"tenant":"gql_tenant_a"}');
    new_edge := gql.create_edge('tenant_graph', '1', new_node, 'NEW', '{"tenant":"gql_tenant_a"}');
    ASSERT EXISTS (SELECT FROM gql.edges('tenant_graph') WHERE id = new_edge);
    ASSERT gql.set_properties('tenant_graph', new_edge, '{"tenant":"gql_tenant_a","value":1}');
    ASSERT gql.delete_edge('tenant_graph', new_edge);
    ASSERT gql.delete_node('tenant_graph', new_node);
    WITH reserved AS (
        INSERT INTO tenant_graph._ids (kind) VALUES ('e') RETURNING id
    )
    INSERT INTO tenant_graph.edges (id, source, target, label, properties)
    SELECT id, '1', '3', 'DIRECT', '{"tenant":"gql_tenant_a"}' FROM reserved
    RETURNING id INTO new_edge;
    ASSERT EXISTS (SELECT FROM gql.edges('tenant_graph') WHERE id = new_edge);
    ASSERT gql.delete_edge('tenant_graph', new_edge);
END;
$$;
BEGIN;
SET LOCAL row_security = off;
DO $$
BEGIN
    BEGIN
        PERFORM * FROM gql.walk('tenant_graph', '1', 1);
        RAISE EXCEPTION 'row_security=off bypassed a tenant policy';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.query('tenant_graph', 'MATCH ()-[e]->() RETURN GRAPH_ID(e)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'GQL row_security=off bypassed a tenant policy';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.query('tenant_graph',
            'MATCH WALK (a)-[]->{0,2}(b) RETURN GRAPH_ID(b)') AS t(id gql.graphid);
        RAISE EXCEPTION 'quantified paths bypassed row_security=off';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
ROLLBACK;
SET ROLE gql_tenant_b;
DO $$
BEGIN
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) FROM gql.nodes('tenant_graph')) =
        ARRAY[2, 4]::bigint[];
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) FROM gql.edges('tenant_graph')) =
        ARRAY[8]::bigint[];
    ASSERT (SELECT array_agg(id::bigint ORDER BY id)
        FROM gql.query('tenant_graph', 'MATCH ()-[e]->() RETURN GRAPH_ID(e)')
        AS t(id gql.graphid)) = ARRAY[8]::bigint[];
    ASSERT (SELECT count(*) FROM gql.walk('tenant_graph', '4', 3)) = 1;
    ASSERT (SELECT count(*) FROM gql.walk('tenant_graph', '2', 1)) = 2;
    ASSERT (SELECT nodes::bigint[] = ARRAY[2,4]::bigint[] AND edges::bigint[] = ARRAY[8]::bigint[]
        FROM gql.query('tenant_graph',
            'MATCH WALK p = (a)-[]->{1}(b) WHERE GRAPH_ID(a) = 2 RETURN NODE_IDS(p), EDGE_IDS(p)')
        AS t(nodes gql.graphid[],edges gql.graphid[]));
    ASSERT (SELECT count(*) FROM gql.query('tenant_graph',
        'MATCH WALK (a)-[]->{2}(b) WHERE GRAPH_ID(a) = 2 RETURN GRAPH_ID(b)',
        '{}',1,2) AS t(id gql.graphid)) = 0;
END;
$$;
SET ROLE gql_rls_owner;
CREATE POLICY hide_three ON tenant_graph.nodes AS RESTRICTIVE FOR SELECT
    USING (id::bigint <> 3);
SET ROLE gql_tenant_a;
DO $$
BEGIN
    ASSERT (SELECT count(*) FROM gql.walk('tenant_graph', '1', 3)) = 1;
    ASSERT (SELECT count(*) FROM gql.edges('tenant_graph')) = 0;
    ASSERT (SELECT count(*) FROM gql.query('tenant_graph',
        'MATCH ()-[e]->() RETURN GRAPH_ID(e)') AS t(id gql.graphid)) = 0;
    ASSERT (SELECT count(*) FROM gql.query('tenant_graph',
        'MATCH WALK (a)-[]->{1,2}(b) WHERE GRAPH_ID(a) = 1 RETURN GRAPH_ID(b)',
        '{}',1,1) AS t(id gql.graphid)) = 0;
END;
$$;
SET ROLE gql_rls_owner;
DROP POLICY hide_three ON tenant_graph.nodes;
ALTER TABLE tenant_graph.nodes FORCE ROW LEVEL SECURITY;
ALTER TABLE tenant_graph.edges FORCE ROW LEVEL SECURITY;
DO $$
BEGIN
    ASSERT (SELECT count(*) FROM gql.nodes('tenant_graph')) = 0;
    ASSERT (SELECT count(*) FROM gql.query('tenant_graph',
        'MATCH (n) RETURN GRAPH_ID(n)') AS t(id gql.graphid)) = 0;
    ASSERT (SELECT count(*) FROM gql.query('tenant_graph',
        'MATCH WALK (a)-[]->{0,2}(b) RETURN GRAPH_ID(b)') AS t(id gql.graphid)) = 0;
    ASSERT (SELECT count(*) FROM gql.walk('tenant_graph', '1', 3)) = 0;
    BEGIN
        PERFORM gql.compact('tenant_graph');
        RAISE EXCEPTION 'FORCE RLS owner published a partial graph';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
SET ROLE gql_rls_bypass;
DO $$
BEGIN
    ASSERT (SELECT count(*) FROM gql.nodes('tenant_graph')) = 4;
    ASSERT (SELECT count(*) FROM gql.edges('tenant_graph')) = 7;
    ASSERT (SELECT count(*) FROM gql.query('tenant_graph',
        'MATCH ()-[e]->() RETURN GRAPH_ID(e)') AS t(id gql.graphid)) = 7;
END;
$$;
SET ROLE gql_rls_owner;
ALTER TABLE tenant_graph.nodes NO FORCE ROW LEVEL SECURITY;
ALTER TABLE tenant_graph.edges NO FORCE ROW LEVEL SECURITY;
DO $$
BEGIN
    ASSERT gql._use_adjacency('tenant_graph');
    ASSERT gql.compact('tenant_graph') > 0;
    ASSERT (SELECT count(*) FROM gql.nodes('tenant_graph')) = 4;
END;
$$;
ALTER TABLE tenant_graph._graph ENABLE ROW LEVEL SECURITY;
DO $$
BEGIN
    BEGIN
        PERFORM * FROM gql.nodes('tenant_graph');
        RAISE EXCEPTION 'shared metadata accepted RLS';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
END;
$$;
ALTER TABLE tenant_graph._graph DISABLE ROW LEVEL SECURITY;
DO $$ BEGIN PERFORM gql.drop_graph('tenant_graph'); END $$;
RESET ROLE;
REVOKE ALL ON SCHEMA gql FROM gql_rls_owner, gql_tenant_a, gql_tenant_b, gql_rls_bypass;
SELECT format('REVOKE CREATE ON DATABASE %I FROM gql_rls_owner', current_database()) \gexec
DROP ROLE gql_rls_owner;
DROP ROLE gql_tenant_a;
DROP ROLE gql_tenant_b;
DROP ROLE gql_rls_bypass;
DROP EXTENSION pg_gql;
SELECT 'row security checks passed';
