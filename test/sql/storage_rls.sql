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
GRANT gql_tenant_b TO gql_tenant_a WITH INHERIT FALSE;
ALTER ROLE gql_tenant_a SET pg_gql.home_graph TO 'tenant_select_private';
SELECT format('ALTER ROLE gql_tenant_a IN DATABASE %I SET pg_gql.home_graph TO %L',
              current_database(), 'tenant_graph') \gexec
ALTER ROLE gql_tenant_b SET pg_gql.home_graph TO 'tenant_select_private';
SELECT format('GRANT CREATE ON DATABASE %I TO gql_rls_owner', current_database()) \gexec
GRANT USAGE ON SCHEMA gql TO gql_rls_owner, gql_tenant_a, gql_tenant_b, gql_rls_bypass;
SET pg_gql.home_graph TO 'tenant_select_context';
SET ROLE gql_rls_owner;
DO $$
BEGIN
    PERFORM gql.create_graph('tenant_graph');
    PERFORM gql.create_graph('tenant_select_context');
    PERFORM gql.create_graph('tenant_select_private');
    PERFORM gql.create_node('tenant_graph', '{"tenant":"gql_tenant_a"}');
    PERFORM gql.create_node('tenant_graph', '{"tenant":"gql_tenant_b"}');
    PERFORM gql.create_node('tenant_graph', '{"tenant":"gql_tenant_a"}');
    PERFORM gql.create_node('tenant_graph', '{"tenant":"gql_tenant_b"}');
    PERFORM gql.create_edge('tenant_graph', '1', '2', 'HIDDEN_TARGET', '{"tenant":"gql_tenant_a","score":"hidden"}');
    PERFORM gql.create_edge('tenant_graph', '2', '3', 'HIDDEN_SOURCE', '{"tenant":"gql_tenant_a"}');
    PERFORM gql.create_edge('tenant_graph', '1', '3', 'VISIBLE', '{"tenant":"gql_tenant_a","score":2}');
    PERFORM gql.create_edge('tenant_graph', '2', '4', 'VISIBLE', '{"tenant":"gql_tenant_b"}');
    PERFORM gql.create_edge('tenant_graph', '4', '1', 'HIDDEN_TARGET', '{"tenant":"gql_tenant_b"}');
    PERFORM gql.create_edge('tenant_graph', '3', '3', 'LOOP', '{"tenant":"gql_tenant_a"}');
    PERFORM gql.create_edge('tenant_graph', '1', '3', 'EDGE_POLICY_ONLY', '{"tenant":"gql_tenant_b","score":"hidden"}');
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
GRANT USAGE ON SCHEMA tenant_select_context TO gql_tenant_a;
GRANT SELECT ON ALL TABLES IN SCHEMA tenant_select_context TO gql_tenant_a;
GRANT INSERT ON tenant_graph._ids, tenant_graph.nodes, tenant_graph.edges TO gql_tenant_a;
GRANT UPDATE (properties) ON tenant_graph.nodes, tenant_graph.edges TO gql_tenant_a;
GRANT UPDATE (id) ON tenant_graph.nodes TO gql_tenant_a;
GRANT DELETE ON tenant_graph.nodes, tenant_graph.edges TO gql_tenant_a;
GRANT USAGE ON SEQUENCE tenant_graph.id_seq TO gql_tenant_a;
BEGIN;
CREATE SEQUENCE tenant_graph.case_probe_visits;
GRANT USAGE ON SEQUENCE tenant_graph.case_probe_visits TO gql_tenant_a;
CREATE POLICY case_probe_edges ON tenant_graph.edges AS RESTRICTIVE FOR SELECT TO gql_tenant_a
    USING (CASE WHEN label = 'VISIBLE' AND properties->>'tenant' = 'gql_tenant_a'
                THEN nextval('tenant_graph.case_probe_visits') % 513 = 0 ELSE false END);
SET LOCAL SESSION AUTHORIZATION gql_tenant_a;
DO $$
DECLARE
    arms text;
BEGIN
    ASSERT (SELECT hit FROM gql.request('RETURN CASE ' ||
        repeat('WHEN EXISTS { ()-[:VISIBLE]->() } THEN TRUE ', 1024) ||
        'ELSE FALSE END AS hit') AS t(hit boolean)),
        'shared EXISTS plans must not reuse an earlier edge visibility decision';
    ASSERT currval('tenant_graph.case_probe_visits') = 513,
        'each reached probe checks edge visibility once, stopping at the first match';
    ASSERT (SELECT hit = 7 FROM gql.request('RETURN CASE ' ||
        repeat('WHEN EXISTS { ()-[:VISIBLE]->() } THEN 7 WHEN EXISTS { ()-[:VISIBLE]->() } THEN 8 ', 512) ||
        'ELSE 9 END AS hit') AS t(hit numeric)),
        'an indexed case selects the result of the first arm with visible endpoints';
    ASSERT currval('tenant_graph.case_probe_visits') = 1026,
        'indexed dispatch does not retry the selected EXISTS or evaluate later ones';
    ASSERT (SELECT count(*) = 2 AND bool_and(hit = 7)
        FROM gql.request('MATCH (n) RETURN CASE ' ||
            repeat('WHEN EXISTS { ()-[:VISIBLE]->() } THEN 7 WHEN EXISTS { ()<-[:VISIBLE]-() } THEN 8 ', 512) ||
            'ELSE 9 END AS hit') AS t(hit numeric)),
        'alternating edge plans are evaluated on each qualified outer row';
    ASSERT currval('tenant_graph.case_probe_visits') = 2052,
        'edge visibility is not shared across outer rows';
    ASSERT (SELECT hit = 7 FROM gql.request('RETURN CASE ' ||
        repeat('WHEN EXISTS { ()-[]->() } THEN 7 WHEN EXISTS { ()<-[]-() } THEN 8 ', 512) ||
        'ELSE 9 END AS hit') AS t(hit numeric)),
        'unlabeled shorthand plans preserve source order and visible endpoints';
    ASSERT currval('tenant_graph.case_probe_visits') = 2565,
        'each reached unlabeled probe reevaluates edge visibility';
    ASSERT (SELECT hit = 7 FROM gql.request('RETURN CASE ' ||
        repeat('WHEN EXISTS { (:!Missing)-[:VISIBLE|Missing]->(:!Missing) } THEN 7 ' ||
               'WHEN EXISTS { (:!(Absent|Other))-[:!(Missing|HIDDEN_TARGET)]->(:!Missing) } THEN 8 ', 512) ||
        'ELSE 9 END AS hit') AS t(hit numeric)),
        'compiled label probes preserve volatile edge visibility and source order';
    ASSERT currval('tenant_graph.case_probe_visits') = 3078,
        'each reached Boolean-label probe checks edge visibility once';
    ASSERT (SELECT hit = 7 FROM gql.request('RETURN CASE ' ||
        repeat('WHEN EXISTS { MATCH ()-[:VISIBLE]->() RETURN 1 AS witness } THEN 7 ' ||
               'WHEN EXISTS { MATCH ()<-[:VISIBLE]-() RETURN 1 AS witness } THEN 8 ', 512) ||
        'ELSE 9 END AS hit') AS t(hit numeric)),
        'explicit MATCH RETURN probes repeat rather than caching the witness table';
    ASSERT currval('tenant_graph.case_probe_visits') = 3591,
        'each reached explicit probe checks edge visibility once';
    ASSERT (SELECT hit = 7 FROM gql.request('RETURN CASE ' ||
        repeat('WHEN EXISTS { MATCH ()-[e:VISIBLE]->() WHERE e.score = 2 RETURN 1 AS witness } THEN 7 ' ||
               'WHEN EXISTS { MATCH ()<-[e:VISIBLE]-() WHERE e.score = 3 RETURN 1 AS witness } THEN 8 ', 512) ||
        'ELSE 9 END AS hit') AS t(hit numeric)),
        'shared filtered probes still qualify each RLS-visible edge before testing WHERE';
    ASSERT currval('tenant_graph.case_probe_visits') = 4104,
        'filtered probes check each reached edge exactly once';
    ASSERT (SELECT hit = 7 FROM gql.request('RETURN CASE ' ||
        repeat('WHEN EXISTS { MATCH ()-[:VISIBLE]->(b) MATCH (b) RETURN * } THEN 7 ' ||
               'WHEN EXISTS { MATCH ()<-[:VISIBLE]-(b) MATCH (b) RETURN * } THEN 8 ', 512) ||
        'ELSE 9 END AS hit') AS t(hit numeric)),
        'chained probes must not reuse RLS visibility across occurrences';
    ASSERT currval('tenant_graph.case_probe_visits') = 4617,
        'the first visible chained witness stops dispatch';
    ASSERT (SELECT hit = 513 FROM gql.request('RETURN CASE ' ||
        (SELECT string_agg(format('WHEN EXISTS { ()-[:VISIBLE {score: %s}]->() } THEN %s ',
                                  CASE WHEN i = 513 THEN 2 ELSE i + 2 END, i), '' ORDER BY i)
         FROM generate_series(1, 600) AS t(i)) ||
        'ELSE 0 END AS hit') AS t(hit numeric)),
        'shared numeric properties use the literal of the first RLS-visible occurrence';
    ASSERT currval('tenant_graph.case_probe_visits') = 5130,
        'property-map probes recheck visibility before the predicate and stop at the hit';
    ASSERT (SELECT hit = 513 FROM gql.request('RETURN CASE ' ||
        (SELECT string_agg(format('WHEN EXISTS { MATCH ()-[e:VISIBLE]->() WHERE e.score = %s RETURN e } THEN %s ',
                                  CASE WHEN i = 513 THEN 2 ELSE i + 2 END, i), '' ORDER BY i)
         FROM generate_series(1, 600) AS t(i)) ||
        'ELSE 0 END AS hit') AS t(hit numeric)),
        'shared explicit WHERE bodies evaluate the numeric test on the visible edge';
    ASSERT currval('tenant_graph.case_probe_visits') = 5643,
        'the explicit WHERE body checks RLS once per reached occurrence';
    SELECT string_agg(format('WHEN EXISTS { MATCH ()-[e:VISIBLE]->() WHERE TRUE%s RETURN e.score + 1 AS v } THEN %s ',
        (SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN ' AND TRUE' ELSE ' OR TRUE' END,
                          '' ORDER BY bit) FROM generate_series(0, 9) bit), i), '' ORDER BY i)
    INTO arms FROM generate_series(1, 520) i;
    ASSERT (SELECT hit = 513 FROM gql.request('RETURN CASE ' || arms || 'ELSE 0 END AS hit') AS t(hit numeric)),
        'detached probes observe invoker edge visibility in source order';
    ASSERT currval('tenant_graph.case_probe_visits') = 6156,
        'detached probes check RLS exactly once per reached occurrence';
    BEGIN
        PERFORM gql._run_exists_probe(decode(repeat('00', 16), 'hex'), 1, 1, ROW(0));
        RAISE EXCEPTION 'a detached probe ran without an active request';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
    END;
END;
$$;
ROLLBACK;
SET SESSION AUTHORIZATION gql_tenant_a;
DO $$
DECLARE
    arms text;
BEGIN
    ASSERT (SELECT actor = 'gql_tenant_a' AND own_node FROM gql.query('tenant_graph', $gql$
        RETURN SESSION_USER AS actor, EXISTS { (n {tenant: SESSION_USER}) } AS own_node
    $gql$) AS t(actor text, own_node boolean)),
        'SESSION_USER follows SQL session authorization and is visible in nested patterns';
    SELECT string_agg(format('WHEN FALSE AND EXISTS { MATCH () WHERE FALSE%s RETURN TRUE AS v } THEN FALSE ',
        (SELECT string_agg(CASE WHEN (i & (1 << bit)) = 0 THEN ' AND FALSE' ELSE ' OR FALSE' END,
                          '' ORDER BY bit) FROM generate_series(0, 8) bit)), '' ORDER BY i)
    INTO arms FROM generate_series(0, 511) i;
    ASSERT (SELECT hit FROM gql.request('RETURN CASE ' || arms ||
        'WHEN EXISTS { MATCH ()-[e:HIDDEN_TARGET|EDGE_POLICY_ONLY]->() WHERE e.score > 1 RETURN e } THEN FALSE ' ||
        'WHEN EXISTS { MATCH ()-[e:VISIBLE]->() WHERE e.score > 1 RETURN e } THEN TRUE ELSE FALSE END AS hit')
        AS t(hit boolean)), 'detached probes filter hidden edges and endpoints before strict predicates';
END;
$$;
SET ROLE gql_tenant_b;
DO $$
BEGIN
    ASSERT (SELECT actor = 'gql_tenant_a' AND witness AND amount = 42
        FROM gql.request('RETURN SESSION_USER AS actor, EXISTS { () } AS witness, $amount AS amount',
            ARRAY[ROW('amount', gql.pack_property_scalar(42))::gql.parameter])
        AS t(actor text, witness boolean, amount integer)),
        'session authorization selects the initial graph even when the first MATCH is nested';
    ASSERT ARRAY(SELECT id::bigint FROM gql.request('MATCH (n) RETURN GRAPH_ID(n) AS id ORDER BY id')
        AS t(id gql.graphid)) = ARRAY[2, 4]::bigint[],
        'the initial graph uses the session principal but RLS uses the effective role';
    ASSERT (SELECT flag IS TRUE AND id = '2' FROM gql.request($gql$
        MATCH (n) RETURN DISTINCT CASE WHEN n.tenant = 'gql_tenant_b' THEN TRUE END AS flag, GRAPH_ID(n) AS id
        ORDER BY id LIMIT 1
    $gql$) AS t(flag boolean, id gql.graphid)),
        'native result conversion preserves the RLS-visible ordered result page';
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[2, 4]::bigint[]
                AND count(absent) = 0
        FROM gql.request('MATCH (a)' || repeat(', (a)', 63) || '
            MATCH late = (a)-[e:VISIBLE]-(b)
            WHERE EXISTS { ' || repeat('(a), ', 64) || 'late = (a)-[e:VISIBLE]-(b) }
            OPTIONAL MATCH (b)-[:Missing]->(absent)
            MATCH (b) MATCH (a) RETURN GRAPH_ID(b) AS id, absent')
        AS t(id gql.graphid, absent gql.node_value)),
        'late oriented paths and inherited bindings after 64 patterns preserve rows and optional NULLs';
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[2, 4]::bigint[]
                AND array_agg(peer::bigint ORDER BY id) IS NOT DISTINCT FROM ARRAY[NULL, 4]::bigint[]
        FROM gql.request('MATCH (a)' || repeat('-[:VISIBLE]-(b)-[:VISIBLE]-(a)', 4) ||
            ' OPTIONAL MATCH (a)-[:VISIBLE]-(c)
              WHERE EXISTS { MATCH (a)' || repeat('-[:VISIBLE]-(b)-[:VISIBLE]-(a)', 4) ||
            ' MATCH (a)-[:VISIBLE]-(b) WHERE GRAPH_ID(a) = 2 RETURN TRUE AS hit }
              RETURN GRAPH_ID(b) AS id, GRAPH_ID(c) AS peer')
        AS t(id gql.graphid, peer gql.graphid)),
        'a chain and its correlated EXISTS each qualify more than eight written terms before NULL extension';
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[2, 4]::bigint[]
                AND array_agg(peer::bigint ORDER BY id) IS NOT DISTINCT FROM ARRAY[4, NULL]::bigint[]
        FROM gql.request('MATCH (a {tenant: $tenant})' || repeat(', (a {tenant: $tenant})', 47) ||
            ' OPTIONAL MATCH (a)-[:VISIBLE]-(b) WHERE EXISTS {
                MATCH (a {tenant: $tenant}) WHERE ' || repeat('a.tenant = $tenant AND ', 39) ||
            ' GRAPH_ID(a) = 2 RETURN TRUE AS hit }
              RETURN GRAPH_ID(a) AS id, GRAPH_ID(b) AS peer',
            ARRAY[ROW('tenant', gql.pack_property_scalar(convert_to('gql_tenant_b', 'UTF8')))::gql.parameter])
        AS t(id gql.graphid, peer gql.graphid)),
        'wide inline and correlated clause filters preserve effective-role visibility and optional NULL extension';
    BEGIN
        PERFORM FROM gql.request('MATCH (n) RETURN n.tenant AS tenant') AS t(tenant text);
        RAISE EXCEPTION 'a SQL record declaration supplied a dynamic property type';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
END;
$$;
DO $$
DECLARE source constant text := 'MATCH (n) RETURN COUNT(*) AS hits';
BEGIN
    SET LOCAL pg_gql.legacy_return_grouping = on;
    ASSERT ARRAY(SELECT hits FROM gql.request(source) AS t(hits bigint)) = ARRAY[1, 1]::bigint[],
        'legacy SQL grouping must not change request unit tables or effective-role visibility';
    ASSERT (SELECT NOT hit FROM gql.request(
        'RETURN EXISTS { MATCH (:Missing) RETURN COUNT(*) AS hits } AS hit') AS t(hit boolean)),
        'an empty nested request must not synthesize a legacy global group';
    ASSERT (SELECT hits = 2 FROM gql.request(source || ' GROUP BY ()') AS t(hits bigint)),
        'an explicit global group still aggregates the visible input';
    ASSERT (SELECT i = 3 AND scale(i) = 19 AND d = 1.5 AND scale(d) = 22
            FROM gql.request('MATCH (n) RETURN AVG(CAST(GRAPH_ID(n) AS INTEGER)) AS i,
                AVG(DISTINCT CASE WHEN GRAPH_ID(n) = 2 THEN 1.0 ELSE 2.000 END) AS d GROUP BY ()')
                AS t(i numeric, d numeric)),
        'a grouped exact AVG uses the operand declaration, not the values retained by RLS';
    ASSERT ARRAY(SELECT hits FROM gql.query('tenant_graph', source) AS t(hits bigint)) = ARRAY[2]::bigint[],
        'direct SQL still obeys its legacy grouping setting after a request';
END;
$$;
DO $$
DECLARE
    source text;
    state text;
    message text;
    detail text;
    syntax_detail constant text := 'Status: error: syntax error or access rule violation';
BEGIN
    FOR source IN VALUES
        ('MATCH (n:Missing) MATCH ()-[n]->() RETURN 1 = 1 AS hit'),
        ('MATCH ()-[n:Missing]->() OPTIONAL MATCH (n) RETURN 1 = 1 AS hit'),
        ('MATCH (n:Missing) RETURN EXISTS { ()-[n]->() } AS hit'),
        ('MATCH (n:Missing) RETURN EXISTS { MATCH ()-[n]->() MATCH (m) RETURN m } AS hit'),
        ('MATCH ()-[n:Missing]->() RETURN EXISTS { MATCH (peer)((n)) RETURN peer } AS hit'),
        ('MATCH (n:Missing) RETURN EXISTS { n = ()-[]->() } AS hit'),
        ('MATCH p = ()-[:Missing]->() RETURN EXISTS { (p) } AS hit'),
        ('MATCH (n:Missing) RETURN EXISTS { MATCH (n) RETURN * } AS hit'),
        ('MATCH (n) WHERE GRAPH_ID(m) = GRAPH_ID(n) MATCH (m) RETURN TRUE AS hit'),
        ('MATCH (n)' || repeat(', (n)', 63) ||
         ' WHERE EXISTS { (peer {tenant: later.tenant}) } MATCH (later) RETURN TRUE AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'a request accepted invalid bindings: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
            ASSERT state = '42000' AND detail = syntax_detail, state || ': ' || detail || ': ' || source;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query('tenant_graph',
            'MATCH (n:Missing) MATCH ()-[n]->() RETURN 1 = 1 AS hit') AS t(hit boolean);
        RAISE EXCEPTION 'a direct query accepted incompatible shared bindings';
    EXCEPTION WHEN datatype_mismatch THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = '', detail;
    END;
    ASSERT (SELECT count(*) = 2 AND count(*) FILTER (WHERE hit) = 1
            FROM gql.request('MATCH (n) RETURN EXISTS { (n)-[:VISIBLE]->() } AS hit')
            AS t(hit boolean)),
        'a compatible inherited node still uses identity and the effective role';
    FOR source IN VALUES
        ('MATCH (n:Missing)-[e]->() WHERE n = e RETURN TRUE AS hit'),
        ('MATCH (n:Missing)-[e]->(m) RETURN COALESCE(n, m) < e AS hit'),
        ('MATCH (n:Missing) RETURN EXISTS { MATCH ()-[e]->() RETURN n = e AS test } AS hit'),
        ('MATCH (n:Missing)-[e]->(m) RETURN (CASE n WHEN m, e THEN TRUE ELSE FALSE END) IS TRUE AS hit'),
        ('MATCH (n:Missing)-[e]->() RETURN NULLIF(n, e) IS NULL AS hit'),
        ('MATCH (n:Missing)-[e]->() RETURN NULLIF(n, e).tenant IS NULL AS hit'),
        ('MATCH (n:Missing) RETURN EXISTS { MATCH ()-[e]->() RETURN NULLIF(n, e) IS NULL AS test } AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'a request accepted incomparable node and edge references: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
            ASSERT state = '42000' AND detail = syntax_detail,
                state || ': ' || detail || ': ' || source;
        END;
        BEGIN
            PERFORM FROM gql.query('tenant_graph', source) AS t(hit boolean);
            RAISE EXCEPTION 'a direct query accepted incomparable node and edge references: %', source;
        EXCEPTION WHEN feature_not_supported THEN NULL;
        END;
    END LOOP;
    FOR source IN VALUES
        ('MATCH (n:Missing) WHERE n = 1 RETURN TRUE AS hit'),
        ('MATCH (n:Missing) RETURN n = n.tenant AS hit'),
        ('MATCH (n:Missing) WHERE CAST(n.tenant AS STRING) >= n RETURN TRUE AS hit'),
        ('MATCH (n:Missing)-[e]->() RETURN 1 < e AS hit LIMIT 0'),
        ('MATCH (n:Missing)-[]->(m) RETURN COALESCE(n, m) = ''text'' AS hit'),
        ('MATCH (n:Missing) RETURN n = (EXISTS { () }) AS hit'),
        ('MATCH (n:Missing) RETURN EXISTS { MATCH ()-[e]->() RETURN e = TRUE AS test } AS hit'),
        ('MATCH (n:Missing) RETURN (CASE n WHEN NULL, 0 THEN TRUE ELSE FALSE END) IS TRUE AS hit'),
        ('MATCH (n:Missing)-[e]->() RETURN (CASE FALSE WHEN FALSE, e THEN TRUE ELSE FALSE END) IS TRUE AS hit'),
        ('MATCH (n:Missing) RETURN NULLIF(n, UNKNOWN).tenant IS NULL AS hit'),
        ('MATCH (n:Missing) RETURN NULLIF((CASE WHEN TRUE THEN n END).tenant, n) IS NULL AS hit'),
        ('MATCH (n:Missing) RETURN NULLIF(1, n) IS NULL AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'a request accepted incompatible reference and scalar operands: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, message = MESSAGE_TEXT, detail = PG_EXCEPTION_DETAIL;
            ASSERT state = '42000' AND detail = syntax_detail
                AND message LIKE '%element reference with a scalar value%',
                state || ': ' || message || ': ' || detail || ': ' || source;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query('tenant_graph',
            'MATCH (n:Missing) RETURN 1 < n AS hit') AS t(hit boolean);
        RAISE EXCEPTION 'the legacy reference comparison diagnostic changed';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query('tenant_graph', 'MATCH (n:Missing) RETURN n = n.tenant AS hit') AS t(hit boolean);
        RAISE EXCEPTION 'the legacy dynamic reference comparison diagnostic changed';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Missing) RETURN NULLIF(n.tenant, $absent) IS NULL AS hit',
            ARRAY[ROW('absent', gql.pack_null_parameter('gql.node_reference'))::gql.parameter]) AS t(hit boolean);
        RAISE EXCEPTION 'NULLIF accepted a reference-typed parameter and a property';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = syntax_detail, detail;
    END;
    FOR source IN VALUES
        ('MATCH (n:Missing)-[e]->() RETURN CASE WHEN TRUE THEN n ELSE e END AS x'),
        ('MATCH (n:Missing)-[e]->() RETURN COALESCE(e, NULL, n) AS x'),
        ('MATCH (n:Missing) RETURN COALESCE(1, n).tenant IS NULL AS x'),
        ('MATCH (n) RETURN (CASE WHEN TRUE THEN n ELSE n.tenant END) IS NOT NULL AS x'),
        ('MATCH (n:Missing) WHERE (CASE WHEN TRUE THEN n ELSE FALSE END) IS NULL RETURN TRUE AS x'),
        ('MATCH (n:Missing) RETURN EXISTS { MATCH ()-[e]->() RETURN CASE WHEN TRUE THEN n ELSE e END AS x } AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'a request accepted incompatible conditional arms: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, message = MESSAGE_TEXT, detail = PG_EXCEPTION_DETAIL;
            ASSERT state = '42000' AND detail = syntax_detail
                AND message LIKE '%result expressions have incompatible element types%',
                state || ': ' || message || ': ' || detail || ': ' || source;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query('tenant_graph',
            'MATCH (n:Missing)-[e]->() RETURN CASE WHEN TRUE THEN n ELSE e END AS x') AS t(x gql.node_value);
        RAISE EXCEPTION 'the legacy conditional result diagnostic changed';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    FOR source IN VALUES
        ('MATCH (n:Missing) WHERE n RETURN TRUE AS hit'),
        ('MATCH (n:Missing) WHERE n IS TRUE RETURN TRUE AS hit'),
        ('MATCH (n:Missing) RETURN NOT n AS hit'),
        ('MATCH (n:Missing)-[e]->() RETURN TRUE OR e AS hit'),
        ('MATCH (n:Missing) RETURN CASE WHEN n THEN TRUE END AS hit'),
        ('MATCH (n:Missing) RETURN CASE n WHEN IS NOT NORMALIZED THEN TRUE END AS hit'),
        ('MATCH (n:Missing) RETURN (CASE WHEN TRUE THEN TRUE ELSE n IS FALSE END) IS TRUE AS hit'),
        ('MATCH (n:Missing) RETURN 1 + COALESCE(n, NULL) AS hit'),
        ('MATCH (n:Missing) RETURN CHAR_LENGTH(n) AS hit'),
        ($gql$MATCH (n:Missing) RETURN LEFT('x', n) AS hit$gql$),
        ('MATCH (n:Missing) RETURN SUM(n) AS hit'),
        ('MATCH (n:Missing)-[e]->() RETURN AVG(COALESCE(e, NULL)) AS hit'),
        ('MATCH (n:Missing) RETURN EXISTS { MATCH () WHERE n RETURN TRUE AS inner_hit } AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'a request accepted an element where a scalar is required: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, message = MESSAGE_TEXT, detail = PG_EXCEPTION_DETAIL;
            ASSERT state = '42000' AND detail = syntax_detail
                AND message LIKE '%operand cannot be an element reference%',
                state || ': ' || message || ': ' || detail || ': ' || source;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query('tenant_graph', 'MATCH (n:Missing) RETURN NOT n AS hit') AS t(hit boolean);
        RAISE EXCEPTION 'the legacy element operand diagnostic changed';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    FOR source IN VALUES
        ('RETURN (7).tenant IS NULL AS hit'),
        ('MATCH (n:Missing) RETURN (n.tenant).name IS NULL AS hit'),
        ('MATCH (n:Missing) WHERE (n.tenant || ''x'').name IS NULL RETURN TRUE AS hit'),
        ('RETURN EXISTS { RETURN CASE WHEN TRUE THEN TRUE ELSE (UNKNOWN).name IS NULL END AS ok } AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'a request accepted a scalar as a property source: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, message = MESSAGE_TEXT,
                detail = PG_EXCEPTION_DETAIL;
            ASSERT state = '42000' AND message = 'GQL property source cannot be a scalar value'
                AND detail = 'Status: error: syntax error or access rule violation',
                state || ': ' || message || ': ' || detail || ': ' || source;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query('tenant_graph', 'RETURN (7).tenant IS NULL AS hit') AS t(hit boolean);
        RAISE EXCEPTION 'the legacy property source diagnostic changed';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query('tenant_graph', 'MATCH (n:Missing) RETURN (n.tenant).name IS NULL AS hit')
            AS t(hit boolean);
        RAISE EXCEPTION 'the legacy dynamic property source diagnostic changed';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    ASSERT (SELECT count(*) = 2 AND bool_and(hit)
        FROM gql.request('MATCH (n) RETURN COALESCE(NULL, n).tenant IS NOT NULL AS hit') AS t(hit boolean)),
        'a valid element-valued property source still resolves its selected element';
    ASSERT ARRAY(SELECT (item).id::bigint
        FROM gql.request('MATCH (n) RETURN COALESCE(NULL, CASE WHEN TRUE THEN n END) AS item ORDER BY item')
            AS t(item gql.node_value)) = ARRAY[2, 4]::bigint[],
        'same-kind conditionals with untyped NULL retain node images and identity order';
    ASSERT (SELECT count(*) = 2 AND bool_and(hit AND cleared AND no_selector AND present)
            FROM gql.request('MATCH (n) RETURN (CASE n WHEN n THEN TRUE END) IS TRUE AS hit,
                NULLIF(n, n) IS NULL AS cleared,
                (CASE NULL WHEN n THEN FALSE ELSE TRUE END) IS TRUE AS no_selector,
                n IS NOT NULL AS present')
            AS t(hit boolean, cleared boolean, no_selector boolean, present boolean)),
        'valid CASE and NULLIF comparisons still use reference identity and null propagation';
END;
$$;
RESET ROLE;
RESET SESSION AUTHORIZATION;
SELECT format('ALTER ROLE gql_tenant_a IN DATABASE %I SET pg_gql.home_graph TO %L',
              current_database(), 'tenant_select_private') \gexec
SET SESSION AUTHORIZATION gql_tenant_a;
DO $$
DECLARE state text;
BEGIN
    ASSERT ARRAY(SELECT id::bigint FROM gql.request('MATCH (n) RETURN GRAPH_ID(n) AS id ORDER BY id')
        AS t(id gql.graphid)) = ARRAY[1, 3]::bigint[],
        'the session retains its initial graph after a change to the home graph setting';
    BEGIN
        PERFORM FROM gql.request('RETURN $amount AS amount') AS t(amount integer);
        RAISE EXCEPTION 'a request inherited a parameter from a previous request';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE;
        ASSERT state = '42000', state;
    END;
END;
$$;
DO $$
DECLARE
    source text;
    state text;
    detail text;
BEGIN
    FOR source IN VALUES
        ('MATCH (n) WHERE n.tenant RETURN 1 = 1 AS hit'),
        ('MATCH (n) RETURN n.tenant IS TRUE AS hit'),
        ('MATCH (n) RETURN EXISTS { (n) WHERE n.tenant } AS hit'),
        ('MATCH ()-[e:VISIBLE]->() RETURN CHAR_LENGTH(e.score) = 1 AS hit'),
        ($gql$MATCH (n) RETURN LEFT(n.tenant, n.tenant) = '' AS hit$gql$),
        ('MATCH (n) RETURN n.tenant + 1 > 0 AS hit'),
        ('MATCH (n) RETURN n.tenant * 1e0 > 0 AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'a request accepted a value of the wrong operand type: %', source;
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid value type', detail || ': ' || source;
        END;
        ROLLBACK;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query('tenant_graph', 'MATCH (n) WHERE n.tenant RETURN 1 = 1 AS hit')
            AS t(hit boolean);
        RAISE EXCEPTION 'a direct query accepted a string as a Boolean';
    EXCEPTION WHEN datatype_mismatch THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = '', detail;
    END;
    BEGIN
        PERFORM FROM gql.request('MATCH (n) RETURN CAST(n.tenant AS BOOLEAN) IS FALSE AS hit')
            AS t(hit boolean);
        RAISE EXCEPTION 'an explicit cast accepted an invalid Boolean literal';
    EXCEPTION WHEN SQLSTATE '22018' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - invalid character value for cast', detail;
    END;
    ROLLBACK;
    FOR source IN VALUES
        ('MATCH (n:Missing) WHERE CHAR_LENGTH(n.tenant) RETURN 1 = 1 AS hit'),
        ('MATCH (n:Missing) WHERE UNKNOWN = (1 + 0) RETURN 1 = 1 AS hit'),
        ($gql$MATCH (n:Missing) WHERE CAST(n.tenant AS BOOLEAN) = 'str' RETURN 1 = 1 AS hit$gql$),
        ('MATCH (n:Missing) WHERE CAST(n.tenant AS BOOLEAN) = CAST(n.tenant AS STRING) RETURN 1 = 1 AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'a request with empty input accepted statically incompatible types: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE;
            ASSERT state = '42000', state;
        END;
    END LOOP;
    FOR source IN VALUES
        ('MATCH (n) RETURN n.tenant = 1 AS hit'),
        ('MATCH (n) RETURN n.tenant < 1 AS hit'),
        ('MATCH (n) RETURN n.tenant = 1e0 AS hit'),
        ($gql$MATCH ()-[e:VISIBLE]->() RETURN e.score = '\u0000' AS hit$gql$)
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'a request compared incomparable runtime values: %', source;
        EXCEPTION WHEN SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - values not comparable', detail || ': ' || source;
        END;
        ROLLBACK;
    END LOOP;
    ASSERT (SELECT count(*) = 2 AND bool_and(has_name AND missing AND skipped = 'true'::jsonb)
        FROM gql.request('MATCH (n) RETURN CHAR_LENGTH(n.tenant) > 0 AS has_name,
                          n.missing IS UNKNOWN AS missing,
                          CASE WHEN FALSE THEN n.tenant + 1 > 0 ELSE 1 = 1 END AS skipped')
        AS t(has_name boolean, missing boolean, skipped jsonb)),
        'runtime operand checks accept valid and NULL operands without evaluating unused branches';
    ASSERT (SELECT count(*) = 1 AND bool_and(hit)
        FROM gql.request('MATCH ()-[e:VISIBLE]->() RETURN e.score * 2 = 4 AS hit')
        AS t(hit boolean)), 'runtime curing preserves a valid numeric operand';
END;
$$;
RESET SESSION AUTHORIZATION;
SELECT format('ALTER ROLE gql_tenant_a IN DATABASE %I SET pg_gql.home_graph TO %L',
              current_database(), 'tenant_graph') \gexec
SET SESSION AUTHORIZATION gql_tenant_b;
DO $$
DECLARE state text; detail text; hint text;
BEGIN
    BEGIN
        PERFORM FROM gql.request('MATCH (n) RETURN n AS binding') AS t(binding gql.node_value);
        RAISE EXCEPTION 'a session graph bypassed schema privileges';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL, hint = PG_EXCEPTION_HINT;
        ASSERT state = '42000' AND detail = 'Status: error: syntax error or access rule violation'
            AND hint = 'USAGE privilege is required on schema "tenant_select_private".',
            state || ': ' || detail || ': ' || hint;
    END;
    BEGIN
        PERFORM FROM gql.query('tenant_select_private', 'MATCH (n) RETURN n AS binding')
            AS t(binding gql.node_value);
        RAISE EXCEPTION 'a direct query bypassed schema privileges';
    EXCEPTION WHEN insufficient_privilege THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL, hint = PG_EXCEPTION_HINT;
        ASSERT detail = '' AND hint = '', detail || ': ' || hint;
    END;
    ASSERT (SELECT actor = 'gql_tenant_b' FROM gql.request('RETURN SESSION_USER AS actor') AS t(actor text)),
        'a graph-independent request does not need graph privileges and can follow a failed request';
END;
$$;
RESET SESSION AUTHORIZATION;
BEGIN;
GRANT USAGE ON SCHEMA tenant_select_private TO gql_tenant_b;
GRANT SELECT ON tenant_select_private._graph, tenant_select_private.nodes TO gql_tenant_b;
SET LOCAL SESSION AUTHORIZATION gql_tenant_b;
DO $$
DECLARE
    source text;
    state text;
    detail text;
    hint text;
BEGIN
    FOR source IN VALUES ('MATCH (n) RETURN n AS binding'),
                         ('SELECT n AS binding FROM /tenant_select_private MATCH (n)')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(binding gql.node_value);
            RAISE EXCEPTION 'a request bypassed graph table privileges: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL, hint = PG_EXCEPTION_HINT;
            ASSERT state = '42000' AND detail = 'Status: error: syntax error or access rule violation'
                AND hint = 'SELECT privilege is required on tenant_select_private.edges.',
                state || ': ' || detail || ': ' || hint || ': ' || source;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query('tenant_select_private', 'MATCH (n) RETURN n AS binding')
            AS t(binding gql.node_value);
        RAISE EXCEPTION 'a direct query bypassed graph table privileges';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
ROLLBACK;
SET SESSION AUTHORIZATION gql_rls_bypass;
BEGIN READ ONLY;
DO $$
DECLARE state text;
BEGIN
    ASSERT (SELECT actor = 'gql_rls_bypass' FROM gql.request('RETURN SESSION_USER AS actor')
        AS t(actor text)), 'a graph-independent request works without a home graph in a read-only transaction';
    BEGIN
        PERFORM FROM gql.request('MATCH (n) RETURN n AS binding') AS t(binding gql.node_value);
        RAISE EXCEPTION 'a session without a configured home graph used a graph';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE;
        ASSERT state = '42000', state;
    END;
END;
$$;
COMMIT;
RESET SESSION AUTHORIZATION;
SET ROLE gql_tenant_a;
DO $$
BEGIN
    ASSERT (SELECT array_agg(hits) FROM gql.query('tenant_graph',
        'MATCH ()-[]->() RETURN COUNT(*) AS hits') AS t(hits bigint)) =
        ARRAY[1,1]::bigint[], 'the unit-table result includes only visible matches';
    ASSERT (SELECT array_agg(total ORDER BY id) = ARRAY[3,1]::numeric[] FROM gql.query('tenant_graph', $gql$
        MATCH ()-[e]->() RETURN GRAPH_ID(e) AS id,
            CASE WHEN GRAPH_ID(e) = 10 THEN COUNT(*) ELSE SUM(CAST(e.score AS INTEGER)) + COUNT(*) END + 0 AS total
        $gql$) AS t(id gql.graphid, total numeric)),
        'aggregate expressions do not cast or warn for RLS-hidden operands';
END;
$$;
\set VERBOSITY sqlstate
-- Only the visible LOOP has a null score; hidden edges must neither warn nor be cast.
SELECT total FROM gql.query('tenant_graph',
    'MATCH ()-[e]->() RETURN SUM(CAST(e.score AS INTEGER)) AS total GROUP BY ()') AS t(total bigint);
\set VERBOSITY default
DO $$
DECLARE
    new_node gql.graphid;
    new_edge gql.graphid;
    query_plan jsonb;
BEGIN
    ASSERT NOT gql._use_adjacency('tenant_graph');
    ASSERT (SELECT actor = session_user::text AND actor <> current_user::text
        FROM gql.query('tenant_graph', 'RETURN MIN(SESSION_USER) AS actor') AS t(actor text)),
        'SET ROLE affects RLS but not the session authorization identifier';
    ASSERT (SELECT hits = 2 FROM gql.query('tenant_graph',
        'MATCH (n) WHERE n.tenant <> SESSION_USER RETURN COUNT(*) AS hits GROUP BY ()') AS t(hits bigint)),
        'RLS still uses the effective role when a GQL predicate uses SESSION_USER';
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) FROM gql.nodes('tenant_graph')) =
        ARRAY[1, 3]::bigint[];
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) FROM gql.edges('tenant_graph')) =
        ARRAY[7, 10]::bigint[];
    ASSERT (SELECT array_agg(id::bigint ORDER BY id)
        FROM gql.query('tenant_graph', 'MATCH (a)-[e]->(b) RETURN GRAPH_ID(e)')
        AS t(id gql.graphid)) = ARRAY[7, 10]::bigint[];
    ASSERT (SELECT array_agg(value) = ARRAY[1::numeric]
        FROM gql.query('tenant_graph',
            'MATCH ()-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY]->()
             RETURN -8 / ((GRAPH_ID(e) - 5) * (GRAPH_ID(e) - 11)) AS answer')
        AS t(value numeric)), 'scalar evaluation must not see an edge with a hidden edge or endpoint';
    ASSERT (SELECT array_agg(id::bigint ORDER BY id)
        FROM gql.query('tenant_graph',
            'MATCH (a)-[:VISIBLE]->(b)
             MATCH (a)-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY]->(c) RETURN GRAPH_ID(e)')
        AS t(id gql.graphid)) = ARRAY[7]::bigint[],
        'a later MATCH must apply RLS to its own edge and endpoints';
    ASSERT (SELECT id = '7' FROM gql.query('tenant_graph',
        'MATCH (a)-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY]->(b)
         ORDER BY GRAPH_ID(e) DESC LIMIT 1
         MATCH (b) RETURN GRAPH_ID(e)') AS t(id gql.graphid)),
        'only RLS-visible matches are eligible for the page';
    ASSERT (SELECT id = '7' FROM gql.query('tenant_graph',
        'MATCH (a)-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY]->(b)
         ORDER BY 8 / ((GRAPH_ID(e) - 5) * (GRAPH_ID(e) - 11)) LIMIT 1
         MATCH (b) RETURN GRAPH_ID(e)') AS t(id gql.graphid)),
        'a compound sort key must not evaluate hidden candidates';
    ASSERT (SELECT id = '7' FROM gql.query('tenant_graph',
        'MATCH (a)-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY]->(b)
         WHERE -8 / ((GRAPH_ID(e) - 5) * (GRAPH_ID(e) - 11)) = 1
         RETURN GRAPH_ID(e)') AS t(id gql.graphid)),
        'a compound predicate must not evaluate edges with a hidden element or endpoint';
    ASSERT (SELECT id = '7' FROM gql.query('tenant_graph',
        'MATCH (a)-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY]->(b)
         WHERE e.score > 1 RETURN GRAPH_ID(e)') AS t(id gql.graphid)),
        'uncast ordered predicates must not see incomparable values in hidden matches';
    ASSERT (SELECT id = '7' FROM gql.query('tenant_select_context',
        'SELECT GRAPH_ID(e) AS id FROM /tenant_graph
         OPTIONAL MATCH ()-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY]->()
         WHERE e.score > 1') AS t(id gql.graphid)),
        'SELECT WHERE must evaluate only the visible rows produced by OPTIONAL MATCH';
    ASSERT (SELECT id = '7' AND absent FROM gql.query('tenant_select_context',
        'SELECT GRAPH_ID(e) AS id, GRAPH_ID(n) IS NULL AS absent FROM /tenant_graph
         MATCH ()-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY]->() WHERE e.score > 1,
         CURRENT_GRAPH OPTIONAL MATCH (n)') AS t(id gql.graphid, absent boolean)),
        'each source applies its own row visibility before a later optional match';
    ASSERT (SELECT hits = 2 FROM gql.query('tenant_select_context',
        'SELECT COUNT(*) AS hits FROM HOME_GRAPH MATCH (n), HOME_PROPERTY_GRAPH MATCH (n)')
        AS t(hits bigint)), 'the database-specific home graph overrides the role default, not the session setting';
    ASSERT (SELECT id = '7' FROM gql.query('tenant_select_context', $gql$
        SELECT GRAPH_ID(hit) AS id
        FROM HOME_GRAPH { MATCH ()-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY]->() RETURN e AS hit }
        WHERE hit.score > 1
        $gql$) AS t(id gql.graphid)),
        'nested HOME_GRAPH sources apply effective-role visibility before outer predicates';
    BEGIN
        PERFORM FROM gql.query('tenant_select_context',
            'SELECT COUNT(*) AS hits FROM CURRENT_GRAPH MATCH (), /tenant_select_private MATCH ()')
            AS t(hits bigint);
        RAISE EXCEPTION 'an explicit SELECT graph bypassed schema privileges';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query('tenant_select_context',
            'SELECT * FROM /tenant_select_private { RETURN 1 AS x }') AS t(x jsonb);
        RAISE EXCEPTION 'a graph-prefixed subquery bypassed schema privileges';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    ASSERT (SELECT id = '7' FROM gql.query('tenant_graph',
        'MATCH ()-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY]->()
         WHERE e.score = 2E0 RETURN GRAPH_ID(e)') AS t(id gql.graphid)),
        'an exact comparison against FLOAT must not see incomparable values in hidden matches';
    ASSERT (SELECT id = '7' FROM gql.query('tenant_graph',
        'MATCH ()-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY WHERE e.score = 2]->()
         RETURN GRAPH_ID(e)') AS t(id gql.graphid)),
        'direct inline equality must not see incomparable values on hidden edges or endpoints';
    ASSERT (SELECT id = '7' FROM gql.query('tenant_graph',
        'MATCH ()-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY {score: 2}]->()
         RETURN GRAPH_ID(e)') AS t(id gql.graphid)),
        'a staged map equality must not see incomparable values in hidden matches';
    ASSERT (SELECT id = '1' FROM gql.query('tenant_graph',
        'MATCH (a) WHERE EXISTS { MATCH (a)-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY]->(b)
                                 WHERE e.score > GRAPH_ID(a) }
         RETURN GRAPH_ID(a)') AS t(id gql.graphid)),
        'EXISTS filters inner candidates using edge and endpoint visibility';
    ASSERT (SELECT hits = 0 FROM gql.query('tenant_graph',
        'MATCH (a) WHERE EXISTS { (a)-[:HIDDEN_TARGET|EDGE_POLICY_ONLY]->() }
         RETURN COUNT(*) GROUP BY ()') AS t(hits bigint)),
        'neither a hidden endpoint nor a hidden edge witnesses existence';
    ASSERT (SELECT visible AND NOT hidden FROM gql.query('tenant_graph',
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         RETURN EXISTS { (a)-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY]->() WHERE e.score > GRAPH_ID(a) },
                EXISTS { (a)-[:HIDDEN_TARGET|EDGE_POLICY_ONLY]->() }')
        AS t(visible boolean, hidden boolean)),
        'projection EXISTS uses only visible inner edges and endpoints, even in a strict condition';
    ASSERT (SELECT visible AND NOT second_row FROM gql.query('tenant_graph',
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         RETURN EXISTS { MATCH (a)-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY]->()
                         WHERE e.score > GRAPH_ID(a) RETURN e.score },
                EXISTS { MATCH (a)-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY]->()
                         RETURN e.score OFFSET 1 }')
        AS t(visible boolean, second_row boolean)),
        'nested RETURN sees only visible witnesses when evaluating conditions and paging';
    ASSERT (SELECT visible AND NOT second_row FROM gql.query('tenant_graph',
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         RETURN EXISTS { SELECT score FROM CURRENT_GRAPH {
                             MATCH (a)-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY]->()
                             RETURN CAST(e.score AS INTEGER) AS score
                         } WHERE score = 2 },
                EXISTS { SELECT witness FROM CURRENT_GRAPH {
                             MATCH (a)-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY]->()
                             RETURN e AS witness OFFSET 1
                         } }')
        AS t(visible boolean, second_row boolean)),
        'a correlated SELECT source applies policies before strict projection and paging';
    ASSERT (SELECT fallback AND NOT second_row FROM gql.query('tenant_graph',
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         RETURN EXISTS { OPTIONAL MATCH (a)-[e:HIDDEN_TARGET|EDGE_POLICY_ONLY]->()
                         WHERE e.score > GRAPH_ID(a) RETURN e },
                EXISTS { OPTIONAL MATCH (a)-[e:HIDDEN_TARGET|EDGE_POLICY_ONLY]->()
                         RETURN e OFFSET 1 }')
        AS t(fallback boolean, second_row boolean)),
        'nested optional matching produces just one fallback when all witnesses are hidden';
    ASSERT (SELECT visible AND NOT hidden FROM gql.query('tenant_graph',
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         RETURN EXISTS { MATCH (b) WHERE GRAPH_ID(b) = GRAPH_ID(a) LIMIT 1
                         MATCH (b)-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY]->()
                         WHERE e.score > GRAPH_ID(a) RETURN e },
                EXISTS { OPTIONAL MATCH (a)-[e:HIDDEN_TARGET|EDGE_POLICY_ONLY]->()
                         WHERE e.score > GRAPH_ID(a) MATCH () WHERE GRAPH_ID(e) IS NOT NULL RETURN e }')
        AS t(visible boolean, hidden boolean)),
        'later nested clauses see only visible candidates, and hidden matches yield a NULL fallback';
    ASSERT (SELECT id = '1' FROM gql.query('tenant_graph',
        'MATCH (a) WHERE EXISTS { MATCH (b)
           WHERE EXISTS { MATCH (a)-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY]->(b)
                          WHERE e.score > GRAPH_ID(a) RETURN e }
           RETURN b }
         RETURN GRAPH_ID(a)') AS t(id gql.graphid)),
        'deeper predicates apply visibility before strict qualification and inherited identity joins';
    ASSERT (SELECT missing FROM gql.query('tenant_graph',
        'OPTIONAL MATCH ()-[e:HIDDEN_TARGET|EDGE_POLICY_ONLY WHERE EXISTS { RETURN 1 / 0 }]->()
         RETURN e IS NULL') AS t(missing boolean)),
        'inline EXISTS does not evaluate invisible outer candidates or their NULL fallback';
    ASSERT (SELECT visible AND missing FROM gql.query('tenant_graph',
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         OPTIONAL MATCH (a)-[e:VISIBLE WHERE EXISTS { ()-[e]->() }]->(b)
         OPTIONAL MATCH (a WHERE EXISTS { (a)-[:HIDDEN_TARGET|EDGE_POLICY_ONLY]->() })-[f:VISIBLE]->()
         RETURN e IS NOT NULL, f IS NULL') AS t(visible boolean, missing boolean)),
        'inline EXISTS sees visible witnesses but cannot qualify a match through hidden endpoints or edges';
    ASSERT (SELECT id = '7' FROM gql.query('tenant_graph',
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         OPTIONAL MATCH (a)-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY WHERE e.score + 1 = 3]->(b)
         RETURN GRAPH_ID(e)') AS t(id gql.graphid)),
        'inline arithmetic runs only on complete visible candidates, not hidden endpoints or edges';
    ASSERT (SELECT id = '7' FROM gql.query('tenant_graph',
        'MATCH (a)-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY
                     WHERE CAST(e.score AS INTEGER) IS NOT NULL]->(b)
         WHERE CAST(e.score AS INTEGER) >= $threshold RETURN GRAPH_ID(e)', '{"threshold":2}')
        AS t(id gql.graphid)),
        'direct inline and clause casts do not read invalid values from hidden matches';
    ASSERT (SELECT id = '7' FROM gql.query('tenant_graph',
        'MATCH ()-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY {score: e.score + 0}]->()
         RETURN GRAPH_ID(e)') AS t(id gql.graphid)),
        'property map expressions qualify only fully visible paths';
    ASSERT (SELECT id = '7' FROM gql.query('tenant_graph',
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         OPTIONAL MATCH (a)-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY]->(b)
         WHERE -8 / ((GRAPH_ID(e) - 5) * (GRAPH_ID(e) - 11)) = 1
         RETURN GRAPH_ID(e)') AS t(id gql.graphid)),
        'a later optional scalar predicate sees only the fully visible candidates';
    ASSERT (SELECT id = '7' FROM gql.query('tenant_graph',
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         OPTIONAL MATCH (a)-[e:VISIBLE|HIDDEN_TARGET|EDGE_POLICY_ONLY]->(b)
         WHERE (CASE WHEN GRAPH_ID(e) = 7 THEN TRUE ELSE e.tenant END) IS NOT FALSE
         RETURN GRAPH_ID(e)') AS t(id gql.graphid)),
        'a truth test must not evaluate non-Boolean values of hidden candidates';
    ASSERT (SELECT id = '1' AND num_nonnulls(edge, target) = 0
        FROM gql.query('tenant_graph',
            'MATCH (a) WHERE GRAPH_ID(a) = 1
             OPTIONAL MATCH (a)-[e:HIDDEN_TARGET|EDGE_POLICY_ONLY]->(b) RETURN GRAPH_ID(a), e, b')
        AS t(id gql.graphid, edge gql.edge_value, target gql.node_value)),
        'RLS-filtered optional candidates must not erase the incoming binding';
    ASSERT (SELECT rows = 0 FROM gql.query('tenant_graph',
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         OPTIONAL MATCH (a)-[:HIDDEN_TARGET|EDGE_POLICY_ONLY]->(b)
         MATCH (b) RETURN COUNT(*) GROUP BY ()') AS t(rows bigint)),
        'the later match must not rebind an endpoint left NULL by RLS';
    ASSERT (SELECT count(*) = 1 AND count(edge) = 0 AND count(target) = 0
        FROM gql.query('tenant_graph',
            'OPTIONAL MATCH (a)-[e:HIDDEN_TARGET|EDGE_POLICY_ONLY]->(b) RETURN e, b')
        AS t(edge gql.edge_value, target gql.node_value)),
        'policies on either the edge or an endpoint must not populate optional bindings';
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
    BEGIN
        PERFORM FROM gql.query('tenant_graph',
            'SELECT COUNT(*) AS hits FROM HOME_GRAPH MATCH ()') AS t(hits bigint);
        RAISE EXCEPTION 'a home graph setting granted access to a private graph';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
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
    BEGIN
        PERFORM FROM gql.query('tenant_graph',
            'SELECT COUNT(*) AS hits FROM HOME_GRAPH MATCH ()') AS t(hits bigint);
        RAISE EXCEPTION 'an unset home graph silently reused the ambient graph';
    EXCEPTION WHEN undefined_object THEN NULL;
    END;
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
RESET ROLE;
SET SESSION AUTHORIZATION gql_tenant_a;
DO $$ BEGIN
    ASSERT (SELECT witness FROM gql.request('RETURN EXISTS { () } AS witness') AS t(witness boolean)),
        'changing the session authorization principal starts a new read session';
END $$;
RESET SESSION AUTHORIZATION;
SET ROLE gql_rls_owner;
DO $$ BEGIN
    PERFORM gql.drop_graph('tenant_graph');
    PERFORM gql.create_graph('tenant_graph');
END $$;
GRANT USAGE ON SCHEMA tenant_graph TO gql_tenant_a;
GRANT SELECT ON ALL TABLES IN SCHEMA tenant_graph TO gql_tenant_a;
RESET ROLE;
SET SESSION AUTHORIZATION gql_tenant_a;
DO $$
DECLARE
    state text;
    detail text;
BEGIN
    ASSERT (SELECT NOT witness FROM gql.query('tenant_graph',
        'RETURN EXISTS { () } AS witness') AS t(witness boolean)),
        'the explicit graph API sees the replacement';
    BEGIN
        PERFORM FROM gql.request('RETURN EXISTS { () } AS witness') AS t(witness boolean);
        RAISE EXCEPTION 'the session graph rebound to a different object of the same name';
    EXCEPTION WHEN SQLSTATE '22G11' THEN
        GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
        ASSERT state = '22G11'
           AND detail = 'Status: error: data exception - reference value, referent deleted',
            state || ': ' || detail;
    END;
END;
$$;
RESET SESSION AUTHORIZATION;
SET ROLE gql_rls_owner;
DO $$ BEGIN
    PERFORM gql.drop_graph('tenant_graph');
    PERFORM gql.drop_graph('tenant_select_context');
    PERFORM gql.drop_graph('tenant_select_private');
END $$;
RESET ROLE;
REVOKE ALL ON SCHEMA gql FROM gql_rls_owner, gql_tenant_a, gql_tenant_b, gql_rls_bypass;
SELECT format('REVOKE CREATE ON DATABASE %I FROM gql_rls_owner', current_database()) \gexec
DROP ROLE gql_rls_owner;
DROP ROLE gql_tenant_a;
DROP ROLE gql_tenant_b;
DROP ROLE gql_rls_bypass;
DROP EXTENSION pg_gql;
SELECT 'row security checks passed';
