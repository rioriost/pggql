-- SPDX-License-Identifier: MIT

CREATE EXTENSION age;
LOAD 'age';
SET search_path = ag_catalog, pg_catalog, public;

SELECT 'Apache AGE ' || extversion || ' / PostgreSQL ' || current_setting('server_version')
FROM pg_extension WHERE extname = 'age';
SELECT create_graph('compare_graph') \gset
SELECT * FROM cypher('compare_graph', $cypher$
    CREATE (a:Vertex {k: 1}), (b:Vertex {k: 2}), (c:Vertex {k: 3}),
           (d:Vertex {k: 4}), (:Vertex {k: 5}),
           (a)-[:LINK]->(b), (a)-[:LINK]->(b), (a)-[:LINK]->(c),
           (b)-[:LINK]->(d), (c)-[:LINK]->(d), (a)-[:DIRECT]->(d)
$cypher$) AS t(result agtype);

DO $$
DECLARE
    start_id agtype;
    goal_id agtype;
    unreachable_id agtype;
    test record;
    hops bigint[];
BEGIN
    SELECT id INTO STRICT start_id FROM cypher('compare_graph',
        $cypher$ MATCH (a:Vertex {k: 1}) RETURN id(a) $cypher$) AS t(id agtype);
    SELECT id INTO STRICT goal_id FROM cypher('compare_graph',
        $cypher$ MATCH (d:Vertex {k: 4}) RETURN id(d) $cypher$) AS t(id agtype);
    SELECT id INTO STRICT unreachable_id FROM cypher('compare_graph',
        $cypher$ MATCH (d:Vertex {k: 5}) RETURN id(d) $cypher$) AS t(id agtype);

    FOR test IN SELECT * FROM (VALUES
        ('ties', goal_id, '"LINK"'::agtype, 1, 3, NULL::int, ARRAY[2,2,2]::bigint[]),
        ('capped', goal_id, '"LINK"'::agtype, 1, 1, NULL, ARRAY[]::bigint[]),
        ('shortcut', goal_id, NULL, 1, 3, NULL, ARRAY[1]::bigint[]),
        ('raised_min', goal_id, NULL, 2, 3, NULL, ARRAY[2,2,2]::bigint[]),
        ('unreachable', unreachable_id, NULL, 1, 3, NULL, ARRAY[]::bigint[]),
        ('post_filter', goal_id, NULL, 1, 3, 2, ARRAY[]::bigint[])
    ) AS cases(label, destination, types, min_hops, max_hops, post_hops, expected)
    LOOP
        SELECT ARRAY(SELECT age_length(path)::bigint
                     FROM age_all_shortest_paths('"compare_graph"', start_id, test.destination,
                         test.types, '"out"', test.min_hops::agtype, test.max_hops::agtype) AS path
                     WHERE test.post_hops IS NULL OR age_length(path)::bigint = test.post_hops
                     ORDER BY 1)
        INTO hops;
        IF hops IS DISTINCT FROM test.expected THEN
            RAISE EXCEPTION 'AGE %: expected hops %, got %', test.label, test.expected, hops;
        END IF;
    END LOOP;

    SELECT ARRAY(SELECT age_length(path)::bigint
                 FROM age_shortest_path('"compare_graph"', start_id, goal_id,
                     '"LINK"', '"out"', '1', '3') AS path)
    INTO hops;
    IF hops IS DISTINCT FROM ARRAY[2]::bigint[] THEN
        RAISE EXCEPTION 'AGE single shortest: expected two hops, got %', hops;
    END IF;
END
$$;
SELECT 'AGE shortest-path checks passed';
