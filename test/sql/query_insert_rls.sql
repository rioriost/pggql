-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;
CREATE ROLE gql_insert_tenant;
SELECT gql.create_graph('insert_tenants') \gset
DO $$
BEGIN
    PERFORM gql.create_node('insert_tenants','{"tenant":"gql_insert_tenant","selector":"shared"}');
    PERFORM gql.create_node('insert_tenants','{"tenant":"other","selector":"shared"}');
END;
$$;
ALTER TABLE insert_tenants.nodes ENABLE ROW LEVEL SECURITY;
ALTER TABLE insert_tenants.edges ENABLE ROW LEVEL SECURITY;
CREATE POLICY visible_nodes ON insert_tenants.nodes FOR SELECT
    USING (properties->>'tenant' = current_user AND NOT properties ? 'hidden');
CREATE POLICY insert_nodes ON insert_tenants.nodes FOR INSERT
    WITH CHECK (properties->>'tenant' = current_user AND NOT properties ? 'denied');
CREATE POLICY lock_nodes ON insert_tenants.nodes FOR UPDATE
    USING (properties->>'tenant' = current_user);
CREATE POLICY visible_edges ON insert_tenants.edges FOR SELECT
    USING (properties->>'tenant' = current_user AND NOT properties ? 'hidden');
CREATE POLICY insert_edges ON insert_tenants.edges FOR INSERT
    WITH CHECK (properties->>'tenant' = current_user);
GRANT USAGE ON SCHEMA gql, insert_tenants TO gql_insert_tenant;
GRANT SELECT ON insert_tenants._graph, insert_tenants.nodes, insert_tenants.edges,
    insert_tenants._ids TO gql_insert_tenant;
GRANT INSERT ON insert_tenants.nodes, insert_tenants.edges TO gql_insert_tenant;
SET ROLE gql_insert_tenant;
DO $$
BEGIN
    BEGIN
        PERFORM * FROM gql.execute('insert_tenants',
            'INSERT (n {tenant: ''gql_insert_tenant''}) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'GQL INSERT bypassed the reservation INSERT grant';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
RESET ROLE;
GRANT INSERT (kind) ON insert_tenants._ids TO gql_insert_tenant;
GRANT USAGE ON SEQUENCE insert_tenants.id_seq TO gql_insert_tenant;
SET ROLE gql_insert_tenant;
DO $$
BEGIN
    ASSERT (SELECT id = '3' FROM gql.execute('insert_tenants',
        'INSERT (n {tenant: ''gql_insert_tenant''}) RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    BEGIN
        PERFORM * FROM gql.execute('insert_tenants',
            'MATCH (a),(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3
             INSERT (a)-[e:LINK {tenant: ''gql_insert_tenant''}]->(b) RETURN GRAPH_ID(e)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'GQL INSERT bypassed endpoint lock privileges';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
RESET ROLE;
GRANT UPDATE (id) ON insert_tenants.nodes TO gql_insert_tenant;
SET ROLE gql_insert_tenant;
DO $$
DECLARE
    previous_id bigint := currval('insert_tenants.id_seq');
    statement text;
BEGIN
    ASSERT (SELECT count(*) FROM gql.execute('insert_tenants',
        'MATCH (a),(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 2
         INSERT (a)-[e:LINK {tenant: ''gql_insert_tenant''}]->(b) RETURN GRAPH_ID(e)')
         AS t(id gql.graphid)) = 0;
    ASSERT (SELECT count(*) FROM gql.execute('insert_tenants',
        'MATCH (a),(b) WHERE GRAPH_ID(a) = 2 AND GRAPH_ID(b) = 3
         INSERT (a)-[e:LINK {tenant: ''gql_insert_tenant''}]->(b) RETURN e, a')
         AS t(edge gql.edge_value, source gql.node_value)) = 0;
    ASSERT currval('insert_tenants.id_seq') = previous_id,
        'hidden endpoints must not qualify or reserve IDs';
    FOREACH statement IN ARRAY ARRAY[
        'INSERT p = (n {tenant: ''gql_insert_tenant'', denied: TRUE}) RETURN PATH_LENGTH(p)',
        'INSERT p = (n {tenant: ''gql_insert_tenant'', hidden: TRUE}) RETURN PATH_LENGTH(p)',
        'MATCH (a),(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3
         INSERT p = (a)-[:LINK {tenant: ''gql_insert_tenant'', hidden: TRUE}]->(b) RETURN PATH_LENGTH(p)'
    ]
    LOOP
        BEGIN
            PERFORM * FROM gql.execute('insert_tenants',statement) AS t(hops integer);
            RAISE EXCEPTION 'INSERT bypassed WITH CHECK or RETURN visibility: %',statement;
        EXCEPTION WHEN insufficient_privilege THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.execute('insert_tenants',
            'INSERT (n {tenant: ''gql_insert_tenant'', hidden: TRUE}) RETURN n') AS t(node gql.node_value);
        RAISE EXCEPTION 'typed INSERT projection bypassed SELECT visibility';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.execute('insert_tenants',
            'MATCH (a),(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3
             INSERT p = (a)-[:LINK {tenant: ''gql_insert_tenant'', hidden: TRUE}]->(b) RETURN p')
            AS t(path gql.path_value);
        RAISE EXCEPTION 'typed creation path bypassed edge SELECT visibility';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    ASSERT (SELECT nodes::bigint[] = ARRAY[1,3]::bigint[]
        AND ((path).nodes[1]).properties->>'tenant' = current_user
        AND ((path).nodes[2]).id = '3' AND ((path).edges[1]).properties->>'tenant' = current_user
        FROM gql.execute('insert_tenants',
        'MATCH (a),(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3
         INSERT p = (a)-[:LINK {tenant: ''gql_insert_tenant''}]->(b) RETURN NODE_IDS(p), p')
        AS t(nodes gql.graphid[], path gql.path_value));
END;
$$;
RESET ROLE;
DO $$
BEGIN
    ASSERT (SELECT count(*) FROM insert_tenants.nodes) = 3;
    ASSERT (SELECT count(*) FROM insert_tenants.edges) = 1;
    ASSERT (SELECT count(*) FROM insert_tenants._ids) = 4,
        'policy and privilege errors must roll back reservations as well as inserted entities';
END;
$$;
ALTER POLICY insert_edges ON insert_tenants.edges WITH CHECK (
    properties->>'tenant' = current_user
    AND EXISTS (SELECT FROM insert_tenants.nodes n WHERE n.id = edges.source)
    AND EXISTS (SELECT FROM insert_tenants.nodes n WHERE n.id = edges.target)
);
SET ROLE gql_insert_tenant;
DO $$
DECLARE
    statement text;
    params constant jsonb := '{"tenant":"gql_insert_tenant"}';
    previous_id bigint := currval('insert_tenants.id_seq');
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.execute('insert_tenants',
        'MATCH (a) WHERE a.tenant = ''other''
         INSERT (a)-[:LINK {tenant: $tenant}]->(n {tenant: $tenant}) RETURN GRAPH_ID(n)',
        params) AS t(id gql.graphid));
    ASSERT currval('insert_tenants.id_seq') = previous_id;
    FOREACH statement IN ARRAY ARRAY[
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         INSERT p = (a)-[:LINK {tenant: $tenant}]->(n {tenant: $tenant, hidden: TRUE})
         RETURN PATH_LENGTH(p)',
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         INSERT p = (a)-[:LINK {tenant: $tenant}]->(n {tenant: $tenant})-[:LINK]->(n)
         RETURN PATH_LENGTH(p)',
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         INSERT p = (a)-[:LINK {tenant: $tenant, hidden: TRUE}]->(n {tenant: $tenant})
         RETURN PATH_LENGTH(p)'
    ]
    LOOP
        BEGIN
            PERFORM * FROM gql.execute('insert_tenants', statement, params) AS t(hops int);
            RAISE EXCEPTION 'pattern escaped caller RLS: %', statement;
        EXCEPTION WHEN insufficient_privilege THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT hops = 1 FROM gql.execute('insert_tenants',
        'MATCH (a) WHERE a.selector = ''shared''
         INSERT p = (a)-[:LINK {tenant: $tenant}]->(n {tenant: $tenant})
         RETURN PATH_LENGTH(p)', params, 1, 2) AS t(hops int));
END;
$$;
RESET ROLE;
DO $$
BEGIN
    ASSERT (SELECT count(*) FROM insert_tenants.nodes) = 4;
    ASSERT (SELECT count(*) FROM insert_tenants.edges) = 2;
    ASSERT (SELECT count(*) FROM insert_tenants._ids) = 6;
END;
$$;
SELECT gql.create_edge('insert_tenants', '1', '3', 'WITNESS',
    '{"tenant":"gql_insert_tenant","evidence":true}') \gset
SELECT gql.create_edge('insert_tenants', '1', '3', 'WITNESS',
    '{"tenant":"gql_insert_tenant","hidden":true,"evidence":"invalid"}') \gset
SELECT gql.create_edge('insert_tenants', '1', '2', 'HIDDEN_NODE',
    '{"tenant":"gql_insert_tenant"}') \gset
SET ROLE gql_insert_tenant;
DO $$
DECLARE
    statement constant text :=
        'MATCH (a)-[e:WITNESS]->(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3
         INSERT (a)-[:`COPY` {tenant: $tenant}]->(b) RETURN GRAPH_ID(e), e.evidence';
    params constant jsonb := '{"tenant":"gql_insert_tenant"}';
    before_id bigint := currval('insert_tenants.id_seq');
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.execute('insert_tenants',
        replace(statement, 'GRAPH_ID(b) = 3', 'e.hidden = TRUE'), params, 1, 1)
        AS t(witness gql.graphid, evidence jsonb));
    ASSERT NOT EXISTS (SELECT FROM gql.execute('insert_tenants',
        replace(replace(statement, ':WITNESS', ':HIDDEN_NODE'), 'GRAPH_ID(b) = 3', 'GRAPH_ID(b) = 2'),
        params, 1, 1) AS t(witness gql.graphid, evidence jsonb));
    ASSERT currval('insert_tenants.id_seq') = before_id;
    ASSERT (SELECT witness::bigint = before_id - 2 AND evidence = 'true'
        FROM gql.execute('insert_tenants', statement, params, 1, 1)
        AS t(witness gql.graphid, evidence jsonb));
END;
$$;
RESET ROLE;
SELECT gql.create_edge('insert_tenants', '1', '3', 'WITNESS',
    '{"tenant":"gql_insert_tenant","evidence":false}') \gset
SET ROLE gql_insert_tenant;
DO $$
DECLARE
    before_id bigint;
BEGIN
    ASSERT (SELECT array_agg(evidence ORDER BY evidence) = ARRAY['false','true']::jsonb[]
        FROM gql.execute('insert_tenants',
            'MATCH SHORTEST 2 (a)-[e:WITNESS]->(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3
             INSERT (a)-[:BATCH {tenant: a.tenant}]->(n:Batch {tenant: a.tenant, evidence: CAST(e.evidence AS BOOLEAN)})
                       -[:BATCH {tenant: $tenant}]->(b) RETURN n.evidence',
            '{"tenant":"gql_insert_tenant"}', 2, 6, 2) AS t(evidence jsonb)),
        'a hidden lower-ID witness must not take a selection slot or reach a write cast';
    ASSERT (SELECT count(*) = 2 AND bool_and(name = '"gql_insert_tenant"'
            AND ((path).nodes[2]).id = '3' AND (members[1]).id = ((path).edges[1]).id
            AND jsonb_typeof((members[1]).properties->'evidence') = 'boolean')
        FROM gql.execute('insert_tenants',
            'MATCH WALK p = (a)-[steps:WITNESS]->{1}(b) WHERE GRAPH_ID(a) = 1
             INSERT (a)-[e:QUANTIFIED {tenant: b.tenant}]->(b) RETURN e.tenant, p, GROUP_ELEMENTS(steps)',
            '{}', 2, 2, 2, 3) AS t(name jsonb, path gql.path_value, members gql.edge_value[]));
    ASSERT NOT EXISTS (SELECT FROM gql.execute('insert_tenants',
        'MATCH WALK p = (a)-[:HIDDEN_NODE]->{1}(b) WHERE GRAPH_ID(a) = 1
         INSERT (a)-[:QUANTIFIED {tenant: a.tenant}]->(b) RETURN p',
        '{}', 1, 1, 1, 1) AS t(path gql.path_value));
    before_id := currval('insert_tenants.id_seq');
    ASSERT NOT EXISTS (SELECT FROM gql.execute('insert_tenants',
        'MATCH WALK (a)-[:HIDDEN_NODE]->{1}()<-[:HIDDEN_NODE]-(a) WHERE GRAPH_ID(a) = 1
         INSERT (a)-[e:SEGMENTED {tenant: a.tenant}]->(a) RETURN GRAPH_ID(e)',
        '{}', 1, 1, 1, 1) AS t(id gql.graphid));
    ASSERT currval('insert_tenants.id_seq') = before_id;
    ASSERT (SELECT count(*) = 2 AND count(DISTINCT es) = 2 AND count(DISTINCT es[2]) = 1
        FROM gql.execute('insert_tenants',
            'MATCH WALK p = (a)-[:WITNESS]->{1}(b)<-[back:WITNESS WHERE back.evidence = TRUE]-(a)
             WHERE GRAPH_ID(a) = 1
             INSERT (a)-[:SEGMENTED {tenant: b.tenant}]->(b) RETURN EDGE_IDS(p)',
            '{}', 2, 2, 2) AS t(es gql.graphid[])),
        'hidden edge must not supply a segmented binding';
END;
$$;
RESET ROLE;
SELECT gql.create_edge('insert_tenants','1','3','ROUTE',
    '{"tenant":"gql_insert_tenant","hidden":true}') \gset
SELECT gql.create_node('insert_tenants','{"tenant":"gql_insert_tenant","route":"midpoint"}') AS midpoint \gset
SELECT gql.create_edge('insert_tenants','1',:'midpoint','ROUTE','{"tenant":"gql_insert_tenant"}') \gset
SELECT gql.create_edge('insert_tenants',:'midpoint','3','ROUTE','{"tenant":"gql_insert_tenant"}') \gset
SET ROLE gql_insert_tenant;
DO $$
BEGIN
    ASSERT (SELECT nodes = ARRAY['1'::gql.graphid, mid.id, '3'::gql.graphid]
        FROM gql.execute('insert_tenants',
            'MATCH ALL SHORTEST WALK p = (a)-[e:ROUTE WHERE e.tenant = b.tenant]->{1,2}(b)
             WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3
             INSERT (a)-[:VISIBLE_ROUTE {tenant: b.tenant}]->(b) RETURN NODE_IDS(p)',
            '{}', 1, 1, 1, 3) AS t(nodes gql.graphid[])
        CROSS JOIN insert_tenants.nodes AS mid WHERE mid.properties->>'route' = 'midpoint'),
        'a hidden shortcut that passes the deferred predicate must not affect shortest selection';
END;
$$;
RESET ROLE;
SELECT gql.drop_graph('insert_tenants') \gset
REVOKE USAGE ON SCHEMA gql FROM gql_insert_tenant;
DROP ROLE gql_insert_tenant;
DROP EXTENSION pg_gql;
SELECT 'GQL INSERT RLS checks passed';
