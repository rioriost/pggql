-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
SET search_path = public, gql;
CREATE ROLE gql_mut_owner;
CREATE ROLE gql_mut_a;
CREATE ROLE gql_mut_bypass BYPASSRLS;
SELECT format('GRANT CREATE ON DATABASE %I TO gql_mut_owner',current_database()) \gexec
GRANT USAGE ON SCHEMA gql TO gql_mut_owner, gql_mut_a, gql_mut_bypass;
SET ROLE gql_mut_owner;
DO $$
BEGIN
    PERFORM gql.create_graph('mutation_tenants');
    PERFORM gql.create_node('mutation_tenants','{"tenant":"gql_mut_a"}');
    PERFORM gql.create_node('mutation_tenants','{"tenant":"other"}');
    PERFORM gql.create_node('mutation_tenants','{"tenant":"gql_mut_a"}');
    PERFORM gql.create_edge('mutation_tenants','1','2','LINK','{"tenant":"gql_mut_a"}');
    PERFORM gql.create_edge('mutation_tenants','2','3','LINK','{"tenant":"gql_mut_a"}');
    PERFORM gql.create_edge('mutation_tenants','1','3','LINK','{"tenant":"gql_mut_a"}');
    PERFORM gql.create_edge('mutation_tenants','1','3','LINK','{"tenant":"other"}');
    PERFORM gql.create_edge('mutation_tenants','3','3','LINK','{"tenant":"gql_mut_a"}');
    PERFORM gql.compact('mutation_tenants');
END;
$$;
ALTER TABLE mutation_tenants.nodes ENABLE ROW LEVEL SECURITY;
ALTER TABLE mutation_tenants.edges ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_nodes ON mutation_tenants.nodes
    USING (properties->>'tenant' = current_user) WITH CHECK (properties->>'tenant' = current_user);
CREATE POLICY tenant_edges ON mutation_tenants.edges
    USING (properties->>'tenant' = current_user) WITH CHECK (properties->>'tenant' = current_user);
DO $$
BEGIN
    ASSERT (SELECT count(*) FROM gql.execute('mutation_tenants',
        'MATCH (n) SET n.owner_before = TRUE RETURN GRAPH_ID(n)') AS t(id gql.graphid)) = 3;
END;
$$;
ALTER TABLE mutation_tenants.nodes FORCE ROW LEVEL SECURITY;
ALTER TABLE mutation_tenants.edges FORCE ROW LEVEL SECURITY;
DO $$
BEGIN
    ASSERT (SELECT count(*) FROM gql.execute('mutation_tenants',
        'MATCH (n) SET n.owner_forced = TRUE RETURN GRAPH_ID(n)') AS t(id gql.graphid)) = 0;
END;
$$;
GRANT USAGE ON SCHEMA mutation_tenants TO gql_mut_a, gql_mut_bypass;
GRANT SELECT ON mutation_tenants._graph, mutation_tenants.nodes, mutation_tenants.edges
    TO gql_mut_a, gql_mut_bypass;
RESET ROLE;
SET ROLE gql_mut_a;
DO $$
BEGIN
    BEGIN
        PERFORM * FROM gql.execute('mutation_tenants',
            'MATCH (n) SET n.denied = TRUE RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'mutation bypassed UPDATE privilege';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.execute('mutation_tenants',
            'MATCH WALK (n)-[:ABSENT]->{1}(b) SET n.denied = TRUE RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'an empty quantified match bypassed UPDATE privilege';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.execute('mutation_tenants',
            'MATCH ANY 0 (n) SET n.denied = TRUE RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'an empty fixed selection bypassed UPDATE privilege';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
RESET ROLE;
GRANT UPDATE (properties) ON mutation_tenants.nodes TO gql_mut_a, gql_mut_bypass;
SET ROLE gql_mut_a;
DO $$
DECLARE
    pattern constant text :=
        'MATCH (a)-[w:LINK]->(b)-[:LINK]->(c) WHERE GRAPH_ID(w) = $w
         SET a.via_path = TRUE RETURN GRAPH_ID(a)';
BEGIN
    ASSERT (SELECT count(*) = 0 FROM gql.execute('mutation_tenants', pattern, '{"w":4}')
        AS t(id gql.graphid)), 'a hidden intermediate node cannot qualify a write';
    ASSERT (SELECT count(*) = 0 FROM gql.execute('mutation_tenants', pattern, '{"w":7}')
        AS t(id gql.graphid)), 'a hidden witness edge cannot qualify a write';
    ASSERT NOT EXISTS (SELECT FROM gql.execute('mutation_tenants',
        'MATCH ACYCLIC (a)-[:ABSENT]->(b) | (a)-[:LINK]->()-[:LINK]->(b)
         SET b.via_hidden = TRUE RETURN GRAPH_ID(b)') AS t(id gql.graphid)),
        'the only acyclic two-hop alternative crosses a hidden node';
    ASSERT (SELECT count(*) = 2 FROM gql.query('mutation_tenants',
        'MATCH (a)-[:LINK]->(b) |+| (a)-[:LINK]->(b)
         WHERE GRAPH_ID(a) = 1 RETURN GRAPH_ID(b)') AS t(id gql.graphid)),
        'each branch sees only the visible parallel edge and endpoints';
    ASSERT (SELECT array_agg(id::bigint) = ARRAY[1]::bigint[]
        FROM gql.execute('mutation_tenants', pattern, '{"w":6}', 1, 1)
        AS t(id gql.graphid)), 'visible witnesses require only SELECT on the edge table';
    ASSERT (SELECT count(*) = 0 FROM gql.execute('mutation_tenants',
        'MATCH WALK (a)-[steps:LINK]->{2}(b) WHERE GRAPH_ID(a) = 1 AND steps = $hidden
         SET a.quantified = TRUE RETURN GRAPH_ID(a)', '{"hidden":[4,5]}') AS t(id gql.graphid)),
        'a hidden intermediate node cannot qualify a quantified write';
    ASSERT NOT EXISTS (SELECT FROM gql.execute('mutation_tenants',
        'MATCH WALK (a)-[steps:LINK]->{1}(b) WHERE GRAPH_ID(a) = 1 AND steps = $hidden
         SET a.quantified = TRUE RETURN GRAPH_ID(a)', '{"hidden":[7]}') AS t(id gql.graphid)),
        'a hidden edge cannot qualify a quantified write';
    ASSERT (SELECT count(*) = 1 AND bool_and(id = '1') FROM gql.execute('mutation_tenants',
        'MATCH WALK (a)-[:LINK]->{1}(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3
         SET a.quantified = TRUE RETURN GRAPH_ID(a)', '{}', 1, 1) AS t(id gql.graphid)),
        'only the visible parallel edge can qualify a quantified write';
    ASSERT (SELECT id = '1' FROM gql.execute('mutation_tenants',
        'MATCH WALK (a)-[steps:LINK]->{1}(b) WHERE GRAPH_ID(a) = 1 AND $tenants = steps.tenant
         SET a.visible_group = TRUE RETURN GRAPH_ID(a)', '{"tenants":["gql_mut_a"]}', 1, 1)
        AS t(id gql.graphid)), 'a mapped-list equality accepts the parameter first and uses only visible edges';
    ASSERT NOT EXISTS (SELECT FROM gql.execute('mutation_tenants',
        'MATCH WALK (a)-[steps:LINK]->{1}(b) WHERE GRAPH_ID(a) = 1 AND $tenants = steps.tenant
         SET a.hidden_group = TRUE RETURN GRAPH_ID(a)', '{"tenants":["other"]}', 1, 1)
        AS t(id gql.graphid)), 'a mapped property of a hidden edge cannot select a write';
    ASSERT (SELECT owners = '["gql_mut_a:gql_mut_a"]'::jsonb FROM gql.execute('mutation_tenants',
        'MATCH WALK (a)-[steps:LINK]->{1}(b) WHERE GRAPH_ID(a) = 1
           AND $tenants = (steps.tenant || '':'' || a.tenant)
         SET a.group_owners = steps.tenant || '':'' || a.tenant RETURN a.group_owners',
        '{"tenants":["gql_mut_a:gql_mut_a"]}', 1, 1) AS t(owners jsonb)),
        'the mapped predicate and write both read the caller-visible singleton and group witness';
END;
$$;
RESET ROLE;
GRANT UPDATE (properties) ON mutation_tenants.edges TO gql_mut_a, gql_mut_bypass;
GRANT DELETE ON mutation_tenants.nodes TO gql_mut_a;
SET ROLE gql_mut_a;
DO $$
BEGIN
    BEGIN
        PERFORM FROM gql.execute('mutation_tenants',
            'MATCH (n) WHERE GRAPH_ID(n) = 2 DETACH DELETE n RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'an empty detach bypassed incident edge DELETE privileges';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
RESET ROLE;
GRANT DELETE ON mutation_tenants.edges TO gql_mut_a;
CREATE POLICY deny_one_delete ON mutation_tenants.edges AS RESTRICTIVE FOR DELETE TO gql_mut_a
    USING (id <> '6');
SET ROLE gql_mut_a;
DO $$
BEGIN
    BEGIN
        PERFORM FROM gql.execute('mutation_tenants',
            'MATCH ()-[e]->(), ()-[f]->() WHERE GRAPH_ID(e) = 6 AND GRAPH_ID(f) = 8
             DELETE e, f RETURN COUNT(*)') AS t(n bigint);
        RAISE EXCEPTION 'a denied target did not abort the multi-target delete';
    EXCEPTION WHEN serialization_failure THEN
        ASSERT strpos(SQLERRM, 'could not delete every selected target') > 0, SQLERRM;
    END;
    ASSERT (SELECT count(*) = 2 FROM mutation_tenants.edges WHERE id IN ('6','8')),
        'native delete policy must not yield a partially applied multi-target deletion';
END;
$$;
RESET ROLE;
DROP POLICY deny_one_delete ON mutation_tenants.edges;
CREATE POLICY deny_one_update ON mutation_tenants.edges AS RESTRICTIVE FOR UPDATE TO gql_mut_a
    USING (id <> '6');
SET ROLE gql_mut_a;
DO $$
BEGIN
    BEGIN
        PERFORM FROM gql.execute('mutation_tenants',
            'MATCH (a)-[e]->() WHERE GRAPH_ID(e) = 6
             SET a.atomic_edit = TRUE, e.atomic_edit = TRUE RETURN COUNT(*)') AS t(n bigint);
        RAISE EXCEPTION 'a denied update did not abort the whole batch';
    EXCEPTION WHEN serialization_failure THEN
        ASSERT strpos(SQLERRM, 'could not modify every selected target') > 0, SQLERRM;
    END;
    ASSERT NOT EXISTS (SELECT FROM mutation_tenants.nodes WHERE properties ? 'atomic_edit');
END;
$$;
RESET ROLE;
DROP POLICY deny_one_update ON mutation_tenants.edges;
SET ROLE gql_mut_a;
DO $$
DECLARE ids bigint[];
BEGIN
    SELECT array_agg(id::bigint ORDER BY id) INTO ids FROM gql.execute('mutation_tenants',
        'MATCH (n) SET n.seen = 1 RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    ASSERT ids = ARRAY[1,3]::bigint[];
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[6,8]::bigint[] AND bool_and(seen = '1'
            AND ((path).nodes[1]).properties->>'tenant' = current_user
            AND ((path).nodes[2]).id = '3' AND ((path).edges[1]).id = id
            AND NOT ((path).edges[1]).properties ? 'seen')
        FROM gql.execute('mutation_tenants',
            'MATCH p = (a)-[e]->() SET e.seen = a.seen RETURN GRAPH_ID(e), e.seen, p')
        AS t(id gql.graphid, seen jsonb, path gql.path_value)), 'both endpoints and the matched edge must be visible';
    ASSERT (SELECT count(*) FROM gql.execute('mutation_tenants',
        'MATCH (n) WHERE GRAPH_ID(n) = 2 SET n.tenant = ''gql_mut_a'' RETURN GRAPH_ID(n)')
        AS t(id gql.graphid)) = 0;
    ASSERT (SELECT count(*) FROM gql.execute('mutation_tenants',
        'MATCH (n) WHERE GRAPH_ID(n) = 2 DELETE n RETURN GRAPH_ID(n)') AS t(id gql.graphid)) = 0;
    ASSERT (SELECT count(*) FROM gql.execute('mutation_tenants',
        'MATCH ()-[e]->() WHERE GRAPH_ID(e) = 4 DELETE e RETURN GRAPH_ID(e)') AS t(id gql.graphid)) = 0;
    BEGIN
        PERFORM FROM gql.execute('mutation_tenants',
            'MATCH (n) WHERE GRAPH_ID(n) = 1 DETACH DELETE n RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'detach bypassed RLS on a hidden incident edge';
    EXCEPTION WHEN restrict_violation THEN NULL;
    END;
    ASSERT EXISTS (SELECT FROM mutation_tenants.nodes WHERE id = '1')
        AND (SELECT count(*) = 2 FROM mutation_tenants.edges WHERE id IN ('4','6')),
        'a hidden incident edge must roll back the node and the visible incident edge deletions';
    BEGIN
        PERFORM * FROM gql.execute('mutation_tenants',
            'MATCH (n) WHERE GRAPH_ID(n) = 1 SET n.tenant = ''other'' RETURN GRAPH_ID(n)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'mutation bypassed WITH CHECK';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    ASSERT (SELECT id FROM gql.execute('mutation_tenants',
        'MATCH ()-[e]->() ORDER BY GRAPH_ID(e) LIMIT 1 DETACH DELETE e RETURN GRAPH_ID(e)')
        AS t(id gql.graphid)) = '6';
END;
$$;
SET row_security = off;
DO $$
BEGIN
    BEGIN
        PERFORM * FROM gql.execute('mutation_tenants',
            'MATCH (n) SET n.off = TRUE RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'row_security off bypassed policies';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
RESET row_security;
RESET ROLE;
SET ROLE gql_mut_bypass;
DO $$
BEGIN
    ASSERT (SELECT id FROM gql.execute('mutation_tenants',
        'MATCH (n) WHERE GRAPH_ID(n) = 2 SET n.bypass = TRUE RETURN GRAPH_ID(n)')
        AS t(id gql.graphid)) = '2';
END;
$$;
RESET ROLE;
DO $$
DECLARE via gql.graphid;
BEGIN
    ASSERT (SELECT properties->'tenant' = '"gql_mut_a"'::jsonb AND properties->'seen' = '1'::jsonb
        FROM gql.nodes('mutation_tenants') WHERE id = '1');
    ASSERT (SELECT properties->'bypass' = 'true'::jsonb AND NOT properties ? 'seen'
        FROM gql.nodes('mutation_tenants') WHERE id = '2');
    ASSERT (SELECT bool_and(NOT properties ? 'seen') FROM gql.edges('mutation_tenants')
        WHERE id IN ('4','5','7'));
    ASSERT (SELECT bool_and(properties->'owner_before' = 'true'::jsonb
        AND NOT properties ? 'owner_forced' AND NOT properties ? 'denied' AND NOT properties ? 'off')
        FROM gql.nodes('mutation_tenants'));
    via := gql.create_node('mutation_tenants', '{"tenant":"gql_mut_a"}');
    PERFORM gql.create_edge('mutation_tenants', '1', via, 'LINK', '{"tenant":"gql_mut_a"}');
    PERFORM gql.create_edge('mutation_tenants', via, '3', 'LINK', '{"tenant":"gql_mut_a"}');
    PERFORM gql.create_edge('mutation_tenants', '1', '3', 'SELECTED', '{"tenant":"other","rank":"malformed"}');
    PERFORM gql.create_edge('mutation_tenants', '1', '3', 'SELECTED', '{"tenant":"gql_mut_a","rank":8}');
END;
$$;
SET ROLE gql_mut_a;
DO $$
BEGIN
    ASSERT (SELECT count(*) = 1 AND bool_and(id = '1') FROM gql.execute('mutation_tenants',
        'MATCH ALL SHORTEST WALK p = (a)-[:LINK]->{1,2}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 3 AND PATH_LENGTH(p) = 2
         SET a.shortest = TRUE RETURN GRAPH_ID(a)', '{}', 1, 1) AS t(id gql.graphid)),
        'the hidden direct edge must not beat the visible two-hop path';
    ASSERT (SELECT count(*) = 1 AND bool_and(previous = 8) FROM gql.execute('mutation_tenants',
        'MATCH ANY SHORTEST ()-[e:SELECTED]->()
         SET e.previous = CAST(e.rank AS INTEGER) RETURN CAST(e.previous AS INTEGER)', '{}', 1, 1) AS t(previous integer)),
        'RLS rejects hidden edges before ranking and evaluation of strict target casts';
END;
$$;
RESET ROLE;
DO $$
BEGIN
    PERFORM gql.drop_graph('mutation_tenants');
END;
$$;
SELECT format('REVOKE CREATE ON DATABASE %I FROM gql_mut_owner',current_database()) \gexec
REVOKE USAGE ON SCHEMA gql FROM gql_mut_owner, gql_mut_a, gql_mut_bypass;
DROP ROLE gql_mut_owner, gql_mut_a, gql_mut_bypass;
DROP EXTENSION pg_gql;
SELECT 'GQL mutation RLS checks passed';
