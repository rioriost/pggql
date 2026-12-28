-- SPDX-License-Identifier: MIT
\set ECHO none
\set ON_ERROR_STOP on
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
SET search_path = gql, pg_catalog, public;
SET jit = off;
SET max_parallel_workers_per_gather = 0;

SELECT gql.create_graph('autoplan') AS graph \gset
SELECT count(gql.create_node('autoplan', CASE id
    WHEN 1 THEN '{"marker":"start"}' WHEN 2 THEN '{"marker":"finish"}' ELSE '{}' END::jsonb)) AS created
FROM generate_series(1, 24) AS id \gset
SELECT count(gql.create_edge('autoplan', src::bigint::gql.graphid, dst::bigint::gql.graphid, label,
    CASE WHEN src = 8 AND dst = 7 AND copy = 2 THEN '{"hidden":true}'::jsonb ELSE '{}'::jsonb END)) AS created
FROM (VALUES (1,3,2,'LINK'), (1,4,1,'LINK'), (3,2,3,'LINK'), (4,2,2,'LINK'),
             (1,5,30,'LINK'), (4,4,1,'LINK'), (1,2,1,'OTHER'),
             (6,8,2,'LINK'), (6,9,1,'LINK'), (8,7,2,'LINK'), (9,7,3,'LINK'),
             (10,13,8,'LINK'), (13,14,8,'LINK'), (14,15,1,'LINK'), (10,15,1,'LINK'),
             (16,17,1,'LINK'), (21,17,2,'LINK'), (21,18,1,'LINK'),
             (16,24,40,'LINK'), (18,18,1,'LINK'),
             (19,20,4096,'NOISE')) AS e(src,dst,copies,label)
CROSS JOIN LATERAL generate_series(1, copies) AS copy \gset

CREATE FUNCTION pg_temp.search(start_id integer, end_id integer, lo integer, hi integer,
                               direction text, edge_label text, budget integer DEFAULT 100000,
                               path_mode text DEFAULT 'TRAIL')
RETURNS TABLE (nodes gql.graphid[], edges gql.graphid[]) LANGUAGE sql STABLE AS $$
    SELECT * FROM gql.query('autoplan', format(
        'MATCH ALL SHORTEST %s p = (a)%s[:%s]%s{%s,%s}(b)
         WHERE GRAPH_ID(a) = $a AND GRAPH_ID(b) = $b RETURN NODE_IDS(p), EDGE_IDS(p)',
         path_mode, CASE WHEN direction = 'in' THEN '<-' ELSE '-' END, edge_label,
         CASE WHEN direction = 'out' THEN '->' ELSE '-' END, lo, hi),
         jsonb_build_object('a', start_id, 'b', end_id), 10000, budget)
         AS q(nodes gql.graphid[], edges gql.graphid[]);
$$;

CREATE FUNCTION pg_temp.oracle(start_id integer, end_id integer, lo integer, hi integer,
                               direction text, edge_label text, path_mode text DEFAULT 'TRAIL')
RETURNS jsonb LANGUAGE sql STABLE AS $$
    WITH RECURSIVE oriented(from_id, next_id, id) AS (
        SELECT source, target, id FROM autoplan.edges
        WHERE label = edge_label AND direction IN ('out', 'either')
        UNION ALL
        SELECT target, source, id FROM autoplan.edges
        WHERE label = edge_label AND (direction = 'in' OR (direction = 'either' AND source <> target))
    ), paths(last_id, nodes, edges, hops) AS (
        SELECT id, ARRAY[id], ARRAY[]::gql.graphid[], 0
        FROM autoplan.nodes WHERE id = start_id::bigint::gql.graphid
        UNION ALL
        SELECT e.next_id, p.nodes || e.next_id, p.edges || e.id, p.hops + 1
        FROM paths p JOIN oriented e ON p.last_id = e.from_id JOIN autoplan.nodes n ON n.id = e.next_id
        WHERE (hi IS NULL OR p.hops < hi) AND CASE path_mode
            WHEN 'TRAIL' THEN e.id <> ALL(p.edges)
            WHEN 'ACYCLIC' THEN e.next_id <> ALL(p.nodes)
            WHEN 'SIMPLE' THEN (p.hops = 0 OR p.last_id <> p.nodes[1])
                               AND (e.next_id = p.nodes[1] OR e.next_id <> ALL(p.nodes))
            ELSE true
        END
    ), ranked AS (
        SELECT nodes, edges, dense_rank() OVER (ORDER BY hops) AS rk
        FROM paths WHERE last_id = end_id::bigint::gql.graphid AND hops >= lo
    )
    SELECT jsonb_agg(jsonb_build_array(nodes, edges) ORDER BY nodes, edges) FROM ranked WHERE rk = 1;
$$;

CREATE FUNCTION pg_temp.compare(start_id integer, end_id integer, lo integer, hi integer,
                                direction text, edge_label text, budget integer DEFAULT 100000,
                                path_mode text DEFAULT 'TRAIL')
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    actual jsonb;
BEGIN
    SELECT jsonb_agg(jsonb_build_array(nodes, edges) ORDER BY nodes, edges) INTO actual
    FROM pg_temp.search(start_id, end_id, lo, hi, direction, edge_label, budget, path_mode);
    IF actual IS DISTINCT FROM pg_temp.oracle(start_id, end_id, lo, hi, direction, edge_label, path_mode) THEN
        RAISE EXCEPTION 'wrong % path bag: % to %, hops %..%, direction %, label %',
            path_mode, start_id, end_id, lo, hi, direction, edge_label;
    END IF;
END;
$$;

-- Without ANALYZE, the two-edge cut uses the single-frontier budget.
DO $$ BEGIN PERFORM pg_temp.compare(6, 7, 1, 2, 'out', 'LINK', 16); END $$;
ANALYZE autoplan.nodes;
ANALYZE autoplan.edges;

DO $$
DECLARE
    r record;
    n bigint;
    picked gql.graphid[];
    ties jsonb;
    selected jsonb;
    gql_text text;
BEGIN
    FOR r IN
        SELECT * FROM (VALUES (1, 2, 1, 2, 'out', 19), (6, 7, 1, 2, 'out', 17),
                              (6, 7, 1, NULL, 'out', 17),
                              (7, 6, 1, 2, 'in', 17), (10, 15, 3, 3, 'out', 148))
            AS v(src, dst, lo, hi, direction, budget)
    LOOP
        PERFORM pg_temp.compare(r.src, r.dst, r.lo, r.hi, r.direction, 'LINK', r.budget);
        BEGIN
            PERFORM pg_temp.search(r.src, r.dst, r.lo, r.hi, r.direction, 'LINK', r.budget - 1);
            RAISE EXCEPTION 'one-less state budget unexpectedly succeeded for % to %', r.src, r.dst;
        EXCEPTION WHEN program_limit_exceeded THEN
            IF SQLERRM NOT LIKE '%max_states%' THEN RAISE; END IF;
        END;
    END LOOP;

    SELECT count(*) INTO n FROM gql.query('autoplan',
        'MATCH ALL SHORTEST TRAIL p = (a)-[:LINK]->{3}(b)
         WHERE GRAPH_ID(a) = 10 AND GRAPH_ID(b) = 15 AND b:!% RETURN PATH_LENGTH(p)',
         '{}', 100, 148) AS q(hops integer)
    WHERE hops = 3;
    IF n <> 64 THEN RAISE EXCEPTION 'layer fallback lost terminal labels or path multiplicity'; END IF;

    SELECT jsonb_agg(jsonb_build_array(nodes, edges) ORDER BY nodes, edges) INTO ties
    FROM gql.query('autoplan',
        'MATCH ALL SHORTEST TRAIL p = (a WHERE GRAPH_ID(a) = 1 AND a.marker = ''start'')
         -[:LINK]->{1,2}(b WHERE b.marker = ''finish'') WHERE GRAPH_ID(b) = 2
         RETURN a.marker, b.marker, NODE_IDS(p), EDGE_IDS(p)', '{}', 100, 19)
        AS q(start_marker jsonb, end_marker jsonb, nodes gql.graphid[], edges gql.graphid[])
    WHERE start_marker = '"start"'::jsonb AND end_marker = '"finish"'::jsonb;
    IF ties IS DISTINCT FROM pg_temp.oracle(1, 2, 1, 2, 'out', 'LINK') THEN
        RAISE EXCEPTION 'bidirectional BFS changed the path bag or inline endpoint properties';
    END IF;

    -- Both shortest frontiers meet at more than one vertex, with parallel edges.
    ties := pg_temp.oracle(6, 7, 1, 2, 'out', 'LINK');
    ASSERT (SELECT count(*) = jsonb_array_length(ties) AND bool_and(hops = 2)
        FROM gql.query('autoplan',
            'MATCH ALL SHORTEST TRAIL p = (a)-[:LINK]->{1,2}(b)
             WHERE GRAPH_ID(a) = 6 AND GRAPH_ID(b) = 7 RETURN PATH_LENGTH(p)',
             '{}', 7, 17) AS q(hops int)),
        'scalar paths retain the product of the counts at each bidirectional meeting vertex';
    FOR r IN
        SELECT * FROM (VALUES ('ANY SHORTEST TRAIL', 1, 11), ('SHORTEST 1 TRAIL', 1, 11),
                              ('SHORTEST 6 TRAIL', 6, 16),
                              ('SHORTEST 1 TRAIL GROUPS', 7, 17), ('SHORTEST TRAIL GROUPS', 7, 17))
            AS v(selector, rows, budget)
        CROSS JOIN (VALUES ('{1,2}'), ('+')) AS q(bounds)
    LOOP
        gql_text := format('MATCH %s p = (a)-[:LINK]->%s(b)
                            WHERE GRAPH_ID(a) = 6 AND GRAPH_ID(b) = 7
                            RETURN NODE_IDS(p), EDGE_IDS(p)', r.selector, r.bounds);
        SELECT jsonb_agg(jsonb_build_array(nodes, edges) ORDER BY nodes, edges) INTO selected
        FROM gql.query('autoplan', gql_text, '{}', r.rows, r.budget)
            AS q(nodes gql.graphid[], edges gql.graphid[]);
        IF r.rows < jsonb_array_length(ties) THEN
            IF (SELECT count(DISTINCT path) FROM jsonb_array_elements(selected) AS s(path)) <> r.rows
                OR jsonb_array_length(selected) <> r.rows
                OR EXISTS (SELECT FROM jsonb_array_elements(selected) AS s(path)
                           WHERE NOT EXISTS (SELECT FROM jsonb_array_elements(ties) AS t(path)
                                             WHERE t.path = s.path)) THEN
                RAISE EXCEPTION '% did not select the requested number of distinct minimum paths', r.selector;
            END IF;
        ELSIF selected IS DISTINCT FROM ties THEN
            RAISE EXCEPTION '% did not retain the same minimum ties as ALL SHORTEST', r.selector;
        END IF;
        BEGIN
            PERFORM * FROM gql.query('autoplan', gql_text, '{}', r.rows, r.budget - 1)
                AS q(nodes gql.graphid[], edges gql.graphid[]);
            RAISE EXCEPTION '% skipped the selected-path state charge', r.selector;
        EXCEPTION WHEN program_limit_exceeded THEN
            IF SQLERRM NOT LIKE '%max_states%' THEN RAISE; END IF;
        END;
    END LOOP;
    ASSERT (SELECT jsonb_agg(jsonb_build_array(nodes, edges) ORDER BY nodes, edges) = ties
        FROM gql.query('autoplan',
            'MATCH SHORTEST 9 TRAIL p = (a)-[:LINK]->{1,2}(b)
             WHERE GRAPH_ID(a) = 6 AND GRAPH_ID(b) = 7 RETURN NODE_IDS(p), EDGE_IDS(p)',
            '{}', 7, 17) AS q(nodes gql.graphid[], edges gql.graphid[])),
        'a minimum layer at the upper bound needs no enumeration to return fewer than k paths';
    ASSERT ARRAY(SELECT hops FROM gql.query('autoplan',
        'MATCH SHORTEST 2 TRAIL p = (a)-[:LINK]->{1,3}(b)
         WHERE GRAPH_ID(a) = 10 AND GRAPH_ID(b) = 15 RETURN PATH_LENGTH(p)',
        '{}', 2) AS q(hops int) ORDER BY hops) = ARRAY[1,3],
        'an insufficient bidirectional cut must enumerate without emitting any partial selection';
    gql_text := 'MATCH SHORTEST 2 WALK p = (a)-[:LINK]->{1,3}(b)
                 WHERE GRAPH_ID(a) = 10 AND GRAPH_ID(b) = 15 RETURN DISTINCT PATH_LENGTH(p)';
    ASSERT ARRAY(SELECT hops FROM gql.query('autoplan', gql_text, '{}', 2, 25) AS q(hops int)
        ORDER BY hops) = ARRAY[1,3],
        'an insufficient bidirectional cut can restart with depth-keyed WALK instead of enumeration';
    BEGIN
        PERFORM FROM gql.query('autoplan', gql_text, '{}', 2, 24) AS q(hops int);
        RAISE EXCEPTION 'a layered restart did not charge the bidirectional probe';
    EXCEPTION WHEN program_limit_exceeded THEN
        IF SQLERRM NOT LIKE '%max_states%' THEN RAISE; END IF;
    END;

    PERFORM pg_temp.compare(6, 7, 0, 1, 'out', 'LINK');
    FOR r IN SELECT * FROM (VALUES ('ALL SHORTEST'), ('SHORTEST 1 GROUPS')) AS v(selector) LOOP
        gql_text := format('MATCH p = (a)-[:LINK]->{1,2}(b) KEEP %s TRAIL
                            WHERE GRAPH_ID(a) = 6 AND GRAPH_ID(b) = 7 RETURN DISTINCT PATH_LENGTH(p)',
                           r.selector);
        SELECT count(*) INTO n FROM gql.query('autoplan', gql_text, '{}', 1, 17) AS q(hops integer)
        WHERE hops = 2;
        IF n <> 1 THEN RAISE EXCEPTION 'DISTINCT tie accounting or projection changed'; END IF;
        BEGIN
            PERFORM * FROM gql.query('autoplan', gql_text, '{}', 1, 16) AS q(hops integer);
            RAISE EXCEPTION 'DISTINCT bypassed tie budget';
        EXCEPTION WHEN program_limit_exceeded THEN
            IF SQLERRM NOT LIKE '%max_states%' THEN RAISE; END IF;
        END;
    END LOOP;

    gql_text := 'MATCH ANY SHORTEST TRAIL p = (a)-[:LINK]->{1,2}(b)
                 WHERE GRAPH_ID(a) = 6 AND GRAPH_ID(b) = 7';
    SELECT edges INTO picked FROM gql.query('autoplan', gql_text || ' RETURN NODE_IDS(p), EDGE_IDS(p)', '{}', 1, 11)
         AS q(nodes gql.graphid[], edges gql.graphid[])
    WHERE EXISTS (SELECT FROM jsonb_array_elements(pg_temp.oracle(6, 7, 1, 2, 'out', 'LINK')) AS tie
                  WHERE tie = jsonb_build_array(nodes, edges));
    IF NOT FOUND THEN RAISE EXCEPTION 'ANY returned a non-shortest path'; END IF;
    SELECT count(*) INTO n FROM gql.query('autoplan',
        gql_text || ' AND NOT (EDGE_IDS(p) = $picked) RETURN PATH_LENGTH(p)',
        jsonb_build_object('picked', picked::bigint[]), 1, 11) AS q(hops integer);
    IF n <> 0 THEN RAISE EXCEPTION 'ANY did not apply WHERE after selection'; END IF;

END;
$$;

DO $$
DECLARE
    gql_text constant text := 'MATCH ANY SHORTEST WALK p = (a)-[:LINK]-{0,}(b)
        WHERE GRAPH_ID(a) = $a AND GRAPH_ID(b) = $b';
BEGIN
    ASSERT (SELECT nodes::bigint[] = ARRAY[16,17,21,18]::bigint[]
                AND edges[1] = (SELECT id FROM autoplan.edges WHERE source = '16' AND target = '17')
                AND edges[2] IN (SELECT id FROM autoplan.edges WHERE source = '21' AND target = '17')
                AND edges[3] = (SELECT id FROM autoplan.edges WHERE source = '21' AND target = '18')
        FROM gql.query('autoplan', gql_text || ' RETURN NODE_IDS(p), EDGE_IDS(p)',
                       '{"a":16,"b":18}', 1, 11) AS q(nodes gql.graphid[], edges gql.graphid[])),
        'the undirected search avoids the start hub and returns the witness in query order';
    BEGIN
        PERFORM FROM gql.query('autoplan', gql_text || ' RETURN PATH_LENGTH(p)',
                               '{"a":16,"b":18}', 1, 10) AS q(hops int);
        RAISE EXCEPTION 'undirected bidirectional search did not charge both roots and the selected path';
    EXCEPTION WHEN program_limit_exceeded THEN
        IF SQLERRM NOT LIKE '%max_states%' THEN RAISE; END IF;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.query('autoplan', gql_text || ' RETURN PATH_LENGTH(p)',
                                             '{"a":16,"b":22}', 1, 2) AS q(hops int));
    ASSERT (SELECT hops = 0 FROM gql.query('autoplan', gql_text || ' RETURN PATH_LENGTH(p)',
                                           '{"a":18,"b":18}', 1, 2) AS q(hops int));
END;
$$;

SELECT count(gql.create_edge('autoplan', src::bigint::gql.graphid, dst::bigint::gql.graphid, 'CYCLE')) AS created
FROM generate_series(1, 9) AS src CROSS JOIN generate_series(1, 9) AS dst
WHERE (13 * src + 17 * dst + src * dst) % 7 < 2 \gset
SELECT gql.create_edge('autoplan', '2', '1', 'CYCLE') AS parallel_or_reversed \gset
SELECT gql.create_edge('autoplan', '2', '1', 'CYCLE') AS parallel \gset
SELECT gql.create_edge('autoplan', '2', '2', 'CYCLE') AS self_loop \gset
ANALYZE autoplan.edges;
DO $$
DECLARE r record;
BEGIN
    FOR r IN SELECT s, d, h, direction FROM generate_series(1, 9) AS s CROSS JOIN generate_series(1, 9) AS d
        CROSS JOIN generate_series(1, 4) AS h CROSS JOIN (VALUES ('out'), ('in')) AS dir(direction) WHERE s <> d
    LOOP
        PERFORM pg_temp.compare(r.s, r.d, 0, r.h, r.direction, 'CYCLE');
    END LOOP;
    FOR r IN SELECT s, d, lo, hi, direction, mode
        FROM generate_series(1, 9) AS s CROSS JOIN generate_series(1, 9) AS d
        CROSS JOIN (VALUES (0,0), (1,3), (2,3), (3,4)) AS bounds(lo, hi)
        CROSS JOIN (VALUES ('out'), ('either')) AS dir(direction)
        CROSS JOIN (VALUES ('WALK'), ('TRAIL'), ('SIMPLE'), ('ACYCLIC')) AS modes(mode)
    LOOP
        PERFORM pg_temp.compare(r.s, r.d, r.lo, r.hi, r.direction, 'CYCLE', path_mode => r.mode);
    END LOOP;
END;
$$;

CREATE ROLE autoplan_reader;
GRANT USAGE ON SCHEMA gql, autoplan TO autoplan_reader;
GRANT SELECT ON autoplan._graph, autoplan.nodes, autoplan.edges TO autoplan_reader;
ALTER TABLE autoplan.nodes ENABLE ROW LEVEL SECURITY;
ALTER TABLE autoplan.edges ENABLE ROW LEVEL SECURITY;
CREATE POLICY visible_nodes ON autoplan.nodes USING (id <> '9'::gql.graphid);
CREATE POLICY visible_edges ON autoplan.edges USING (properties->>'hidden' IS NULL);

SET ROLE autoplan_reader;
DO $$
DECLARE
    n bigint;
BEGIN
    SELECT count(*) INTO n FROM pg_temp.search(6, 7, 1, 2, 'out', 'LINK');
    IF n <> 2 THEN RAISE EXCEPTION 'node or edge RLS changed: % paths', n; END IF;
    PERFORM pg_temp.compare(6, 7, 1, 2, 'out', 'LINK', 6);
    PERFORM pg_temp.compare(6, 7, 2, 3, 'either', 'LINK');
    ASSERT (SELECT nodes::bigint[] = ARRAY[6,8,7]::bigint[] FROM gql.query('autoplan',
        'MATCH ANY SHORTEST WALK p = (a)-[:LINK]-*(b)
         WHERE GRAPH_ID(a) = 6 AND GRAPH_ID(b) = 7 RETURN NODE_IDS(p)',
        '{}', 1, 7) AS q(nodes gql.graphid[])), 'unbounded undirected search must honor node and edge RLS';
    BEGIN
        PERFORM pg_temp.search(6, 7, 1, 2, 'out', 'LINK', 5);
        RAISE EXCEPTION 'expected caller-visible single-frontier budget';
    EXCEPTION WHEN program_limit_exceeded THEN
        IF SQLERRM NOT LIKE '%max_states%' THEN RAISE; END IF;
    END;
END;
$$;
SET row_security = off;
DO $$ BEGIN
    PERFORM pg_temp.search(6, 7, 1, 2, 'out', 'LINK');
    RAISE EXCEPTION 'expected row_security=off failure';
EXCEPTION WHEN insufficient_privilege THEN
    IF SQLERRM NOT LIKE '%row-level security%' THEN RAISE; END IF;
END $$;
RESET row_security;
RESET ROLE;
REVOKE SELECT ON autoplan.edges FROM autoplan_reader;
SET ROLE autoplan_reader;
DO $$ BEGIN
    PERFORM pg_temp.search(6, 7, 1, 2, 'out', 'LINK');
    RAISE EXCEPTION 'expected edge SELECT failure';
EXCEPTION WHEN insufficient_privilege THEN
    IF SQLERRM NOT LIKE '%permission denied for table edges%' THEN RAISE; END IF;
END $$;
RESET ROLE;
SELECT gql.drop_graph('autoplan') AS dropped \gset

SELECT gql.create_graph('cycleplan') AS graph \gset
SELECT count(gql.create_node('cycleplan')) AS created FROM generate_series(1, 520) \gset
SELECT count(gql.create_edge('cycleplan', src::bigint::gql.graphid, dst::bigint::gql.graphid, label,
    CASE WHEN src = 1 AND dst = 2 AND copy = 2 THEN '{"hidden":true}'::jsonb ELSE '{}' END)) AS created
FROM (VALUES (1,2,2,'LINK'), (1,3,1,'LINK'), (2,4,2,'LINK'), (3,5,1,'LINK'),
             (1,5,1,'LINK'), (1,6,18,'LINK'), (1,7,18,'LINK'),
             (4,1,1,'CLOSE'), (5,1,1,'CLOSE'), (2,1,1,'CLOSE'))
    AS e(src,dst,copies,label)
CROSS JOIN LATERAL generate_series(1, copies) AS copy \gset
SELECT count(gql.create_edge('cycleplan', i::bigint::gql.graphid, (9 + (i - 9 + shift) % 512)::bigint::gql.graphid,
                             'NOISE')) AS created
FROM generate_series(9, 520) AS i CROSS JOIN generate_series(1, 8) AS shift \gset

CREATE FUNCTION pg_temp.segment_cycle(budget integer)
RETURNS SETOF bigint LANGUAGE sql STABLE AS $$
    SELECT id::bigint FROM gql.query('cycleplan',
        'MATCH TRAIL (a)-[:LINK]->{1,2}(c)-[:`CLOSE`]->(a)
         WHERE GRAPH_ID(a) = $a RETURN GRAPH_ID(c)', '{"a":1}', 100, budget) AS q(id gql.graphid);
$$;

-- Check multiplicity and original path-key order for both admissible lengths.
CREATE TEMP TABLE cycle_expected AS
SELECT ARRAY(
    SELECT mid::bigint FROM (
        SELECT l.target AS mid, ARRAY[l.id, c.id] AS path
        FROM cycleplan.edges l JOIN cycleplan.edges c ON c.source = l.target
        WHERE l.source = '1'::gql.graphid AND c.target = '1'::gql.graphid
          AND l.label = 'LINK' AND c.label = 'CLOSE'
        UNION ALL
        SELECT r.target, ARRAY[l.id, r.id, c.id]
        FROM cycleplan.edges l JOIN cycleplan.edges r ON r.source = l.target
        JOIN cycleplan.edges c ON c.source = r.target
        WHERE l.source = '1'::gql.graphid AND c.target = '1'::gql.graphid
          AND l.label = 'LINK' AND r.label = 'LINK' AND c.label = 'CLOSE'
          AND l.id <> r.id
    ) AS paths ORDER BY cardinality(path), path
) AS ids;

DO $$ BEGIN
    ASSERT (SELECT ARRAY(SELECT pg_temp.segment_cycle(1000)) = ids FROM cycle_expected);
    BEGIN
        PERFORM pg_temp.segment_cycle(26);
        RAISE EXCEPTION 'expected forward traversal without statistics';
    EXCEPTION WHEN program_limit_exceeded THEN
        IF SQLERRM NOT LIKE '%max_states%' THEN RAISE; END IF;
    END;
END $$;
ANALYZE cycleplan.edges;

DO $$ BEGIN
    ASSERT (SELECT ARRAY(SELECT pg_temp.segment_cycle(26)) = ids AND cardinality(ids) = 8 FROM cycle_expected),
        'reverse segmented traversal must preserve matches and their path-key order';
    BEGIN
        PERFORM pg_temp.segment_cycle(25);
        RAISE EXCEPTION 'reversed cycle exceeded its state budget without raising an error';
    EXCEPTION WHEN program_limit_exceeded THEN
        IF SQLERRM NOT LIKE '%max_states%' THEN RAISE; END IF;
    END;
    BEGIN
        PERFORM id FROM gql.query('cycleplan',
            'MATCH TRAIL (a WHERE GRAPH_ID(a) <> GRAPH_ID(c))-[:LINK]->{1,2}(c)-[:`CLOSE`]->(a)
             WHERE GRAPH_ID(a) = 1 RETURN GRAPH_ID(c)', '{}', 100, 26) AS q(id gql.graphid);
        RAISE EXCEPTION 'expected forward traversal with a deferred inline predicate';
    EXCEPTION WHEN program_limit_exceeded THEN
        IF SQLERRM NOT LIKE '%max_states%' THEN RAISE; END IF;
    END;
END $$;

GRANT USAGE ON SCHEMA cycleplan TO autoplan_reader;
GRANT SELECT ON cycleplan._graph, cycleplan.nodes, cycleplan.edges TO autoplan_reader;
ALTER TABLE cycleplan.nodes ENABLE ROW LEVEL SECURITY;
ALTER TABLE cycleplan.edges ENABLE ROW LEVEL SECURITY;
CREATE POLICY visible_nodes ON cycleplan.nodes USING (id <> '4'::gql.graphid);
CREATE POLICY visible_edges ON cycleplan.edges USING (properties->>'hidden' IS NULL);
SET ROLE autoplan_reader;
DO $$ BEGIN
    ASSERT ARRAY(SELECT i FROM pg_temp.segment_cycle(1000) AS s(i) ORDER BY i) = ARRAY[2,5,5]::bigint[],
        'segmented cycles must use caller-visible nodes and edges';
    BEGIN
        PERFORM pg_temp.segment_cycle(26);
        RAISE EXCEPTION 'expected forward traversal when node and edge RLS is active';
    EXCEPTION WHEN program_limit_exceeded THEN
        IF SQLERRM NOT LIKE '%max_states%' THEN RAISE; END IF;
    END;
END $$;
RESET ROLE;

-- A small reverse degree at the anchor does not justify reversing into a hub.
SELECT count(gql.create_edge('cycleplan', '8', '4', 'NOISE')) AS created FROM generate_series(1, 40) \gset
ANALYZE cycleplan.edges;
DO $$ BEGIN
    PERFORM pg_temp.segment_cycle(26);
    RAISE EXCEPTION 'expected forward traversal with a reverse-side hub';
EXCEPTION WHEN program_limit_exceeded THEN
    IF SQLERRM NOT LIKE '%max_states%' THEN RAISE; END IF;
END $$;
DO $$
DECLARE
    plan_json json;
BEGIN
    ASSERT (SELECT bool_and(proparallel = 's')
            FROM pg_proc
            WHERE pronamespace = 'gql'::regnamespace
              AND proname IN ('query', '_graph_storage_version')),
        'gql.query and storage version check must be parallel safe';
    -- Only the three new overloads that carry the requesting backend's
    -- diagnostic identifier must avoid partial and worker aggregation.
    ASSERT (SELECT count(*) FILTER (WHERE owned) = 3 AND
                   bool_and(CASE WHEN owned THEN proparallel = 'r' AND aggcombinefn = 0
                                 ELSE proparallel = 's' END)
            FROM (SELECT p.proparallel, a.aggcombinefn, p.oid IN (
                     'gql._avg_exact(numeric,integer,bigint)'::regprocedure,
                     'gql._request_sum_int4(numeric,bigint)'::regprocedure,
                     'gql._request_sum_numeric(numeric,bigint)'::regprocedure) AS owned
                  FROM pg_aggregate AS a
                  JOIN pg_proc AS p ON p.oid = a.aggfnoid
                  WHERE p.pronamespace = 'gql'::regnamespace) AS aggregates),
        'request diagnostics must stay local and other vertical aggregates must remain parallel safe';
    ASSERT (SELECT bool_and(a.aggcombinefn <> 0)
            FROM pg_aggregate AS a
            JOIN pg_proc AS p ON p.oid = a.aggfnoid
            WHERE p.pronamespace = 'gql'::regnamespace
              AND p.oid NOT IN ('gql._request_sum_int4(numeric,bigint)'::regprocedure,
                                'gql._request_sum_numeric(numeric,bigint)'::regprocedure)
              AND p.proname IN ('_request_sum_numeric', '_request_sum_int4',
                                '_min_scalar', '_max_scalar',
                                '_request_min_scalar', '_request_max_scalar')),
        'gql sum/min/max vertical aggregates must define a parallel combine function';

    EXECUTE 'EXPLAIN (FORMAT JSON) SELECT * FROM gql.query(''cycleplan'', '
            '''MATCH (n) RETURN GRAPH_ID(n)'', ''{}'', 12) AS q(id gql.graphid)'
        INTO plan_json;
    ASSERT (plan_json->0->'Plan'->>'Plan Rows')::integer = 12,
        'outer SQL support function must estimate max_rows for read-only GQL queries';

    EXECUTE 'EXPLAIN (FORMAT JSON) SELECT * FROM gql.query(''cycleplan'', '
            '''MATCH (n) RETURN GRAPH_ID(n) LIMIT 5'', ''{}'', 100) AS q(id gql.graphid)'
        INTO plan_json;
    ASSERT (plan_json->0->'Plan'->>'Plan Rows')::integer = 5,
        'outer SQL support function must tighten row estimate using top-level LIMIT';

    EXECUTE 'EXPLAIN (FORMAT JSON, COSTS OFF) SELECT count(properties) FROM cycleplan.edges'
        INTO plan_json;
    ASSERT plan_json::text LIKE '%"Custom Plan Provider": "GqlGraphScan"%',
        format('native graph table scan must use GqlGraphScan CustomScan when enabled, got: %s', plan_json::text);

    SET LOCAL min_parallel_table_scan_size = 0;
    SET LOCAL parallel_setup_cost = 0;
    SET LOCAL parallel_tuple_cost = 0;
    SET LOCAL max_parallel_workers_per_gather = 2;
    EXECUTE 'EXPLAIN (FORMAT JSON, COSTS OFF) SELECT count(properties) FROM cycleplan.edges'
        INTO plan_json;
    ASSERT plan_json::text LIKE '%"Node Type": "Gather"%'
       AND plan_json::text LIKE '%"Custom Plan Provider": "GqlGraphScan"%'
       AND plan_json::text LIKE '%"Parallel Aware": true%',
        format('parallel native graph table scan must use Parallel Aware GqlGraphScan under Gather, got: %s', plan_json::text);
    ASSERT (SELECT count(properties) = 4182 FROM cycleplan.edges),
        'parallel GqlGraphScan must return exact edge count for owner';
END $$;

SET ROLE autoplan_reader;
DO $$
DECLARE
    n_chain_native bigint;
    n_chain_sql bigint;
    n_star_native bigint;
    n_star_sql bigint;
    n_shared_native bigint;
    n_shared_sql bigint;
BEGIN
    SET LOCAL pg_gql.enable_fixed_leaf_count = on;
    SELECT cnt INTO n_chain_native
    FROM gql.query('cycleplan',
        'MATCH REPEATABLE ELEMENTS ()-[:LINK]->()-[:`CLOSE`]->()-[:LINK]->()-[:`CLOSE`]->() RETURN COUNT(*) AS cnt GROUP BY ()')
        AS q(cnt bigint);
    SELECT cnt INTO n_star_native
    FROM gql.query('cycleplan',
        'MATCH REPEATABLE ELEMENTS (c)-[:LINK]->(), (c)-[:LINK]->(), (c)<-[:`CLOSE`]-() RETURN COUNT(*) AS cnt GROUP BY ()')
        AS q(cnt bigint);
    SELECT cnt INTO n_shared_native
    FROM gql.query('cycleplan',
        'MATCH REPEATABLE ELEMENTS (a)-[:LINK]->(m)-[:`CLOSE`]->(c), (a)-[:LINK]->(l), (c)-[:LINK]->(l) RETURN COUNT(*) AS cnt GROUP BY ()')
        AS q(cnt bigint);

    SET LOCAL pg_gql.enable_fixed_leaf_count = off;
    SELECT cnt INTO n_chain_sql
    FROM gql.query('cycleplan',
        'MATCH REPEATABLE ELEMENTS ()-[:LINK]->()-[:`CLOSE`]->()-[:LINK]->()-[:`CLOSE`]->() RETURN COUNT(*) AS cnt GROUP BY ()')
        AS q(cnt bigint);
    SELECT cnt INTO n_star_sql
    FROM gql.query('cycleplan',
        'MATCH REPEATABLE ELEMENTS (c)-[:LINK]->(), (c)-[:LINK]->(), (c)<-[:`CLOSE`]-() RETURN COUNT(*) AS cnt GROUP BY ()')
        AS q(cnt bigint);
    SELECT cnt INTO n_shared_sql
    FROM gql.query('cycleplan',
        'MATCH REPEATABLE ELEMENTS (a)-[:LINK]->(m)-[:`CLOSE`]->(c), (a)-[:LINK]->(l), (c)-[:LINK]->(l) RETURN COUNT(*) AS cnt GROUP BY ()')
        AS q(cnt bigint);
    RESET pg_gql.enable_fixed_leaf_count;

    ASSERT n_chain_native = 6 AND n_chain_native = n_chain_sql,
        format('RLS native chain count expected 6 (sql %s), got %s', n_chain_sql, n_chain_native);
    ASSERT n_star_native > 0 AND n_star_native = n_star_sql,
        format('RLS native star count mismatch: native %s vs sql %s', n_star_native, n_star_sql);
    ASSERT n_shared_native > 0 AND n_shared_native = n_shared_sql,
        format('RLS native shared-leaf count mismatch: native %s vs sql %s', n_shared_native, n_shared_sql);

    ASSERT (SELECT count(*) = 0 FROM gql.query('cycleplan',
        'MATCH ANY SHORTEST TRAIL p = (a)-[:LINK]->{1,2}(b)
         WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 4 RETURN NODE_IDS(p)') AS q(nodes gql.graphid[])),
        'RLS native shortest path must hide paths ending at RLS-filtered node 4';

    SET LOCAL min_parallel_table_scan_size = 0;
    SET LOCAL parallel_setup_cost = 0;
    SET LOCAL parallel_tuple_cost = 0;
    SET LOCAL max_parallel_workers_per_gather = 2;
    ASSERT (SELECT count(properties) = 4181 FROM cycleplan.edges),
        'parallel GqlGraphScan under RLS must filter hidden edges across workers';
END $$;
SET row_security = off;
DO $$ BEGIN
    PERFORM * FROM gql.query('cycleplan', 'MATCH (n) RETURN COUNT(*) AS cnt') AS q(cnt bigint);
    RAISE EXCEPTION 'expected row_security=off failure for RLS native fixed count';
EXCEPTION WHEN insufficient_privilege THEN
    IF SQLERRM NOT LIKE '%row-level security%' THEN RAISE; END IF;
END $$;
RESET row_security;
RESET ROLE;
SELECT gql.drop_graph('cycleplan') AS dropped \gset

DROP OWNED BY autoplan_reader;
DROP ROLE autoplan_reader;
DROP FUNCTION pg_temp.compare(integer,integer,integer,integer,text,text,integer,text);
DROP FUNCTION pg_temp.oracle(integer,integer,integer,integer,text,text,text);
DROP FUNCTION pg_temp.search(integer,integer,integer,integer,text,text,integer,text);
DROP FUNCTION pg_temp.segment_cycle(integer);
DROP EXTENSION pg_gql;
\echo automatic planning verified
