-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
SET plpgsql.check_asserts = on;
SET search_path = pg_catalog, gql;
CREATE EXTENSION pg_gql;
DO $$
DECLARE
    ids gql.graphid[] := ARRAY['1','128','255','256','257','9007199254740993',
                              '9223372036854775807']::gql.graphid[];
    neighbors gql.graphid[] := ARRAY['9223372036854775807','1','129','2','256','17','1']::gql.graphid[];
    corrupt text;
BEGIN
    ASSERT (SELECT array_agg(edge_id ORDER BY edge_id)
            FROM gql._unpack_adjacency(gql._pack_adjacency(ids, neighbors))) = ids;
    ASSERT (SELECT array_agg(neighbor_id ORDER BY edge_id)
            FROM gql._unpack_adjacency(gql._pack_adjacency(ids, neighbors))) = neighbors;
    ASSERT (SELECT count(*) FROM gql._unpack_adjacency(
        gql._pack_adjacency(ARRAY[]::gql.graphid[], ARRAY[]::gql.graphid[]))) = 0;
    FOREACH corrupt IN ARRAY ARRAY[
        '', '5047413200', '504741318102', '5047413101', '50474131010001',
        '5047413102ffffffffffffffff7f010101', '504741310000', '504741318000',
        '50474131018080808080808080800101'
    ] LOOP
        BEGIN
            PERFORM * FROM gql._unpack_adjacency(decode(corrupt, 'hex'));
            RAISE EXCEPTION 'accepted corrupt chunk: %', corrupt;
        EXCEPTION WHEN invalid_binary_representation THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM gql._pack_adjacency(ARRAY['2','1']::gql.graphid[], ARRAY['1','2']::gql.graphid[]);
        RAISE EXCEPTION 'accepted unsorted IDs';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM gql._pack_adjacency(ARRAY['1']::gql.graphid[], ARRAY[]::gql.graphid[]);
        RAISE EXCEPTION 'accepted unequal arrays';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM gql._pack_adjacency(ARRAY[NULL]::gql.graphid[], ARRAY['1']::gql.graphid[]);
        RAISE EXCEPTION 'accepted null IDs';
    EXCEPTION WHEN null_value_not_allowed THEN NULL;
    END;
    BEGIN
        PERFORM gql._pack_adjacency(
            (SELECT array_agg(i::bigint::gql.graphid) FROM generate_series(1,257) AS i),
            array_fill('1'::gql.graphid, ARRAY[257]));
        RAISE EXCEPTION 'accepted oversized chunk';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
END;
$$;
-- Hand-encoded payloads test the production decoder independently of
-- the encoder. Include both sides of every seven-bit length transition.
DO $varint$
DECLARE
    smallest text;
    largest text;
    bad text;
    prefix text;
    decoded record;
BEGIN
    FOR n IN 1..9 LOOP
        smallest := repeat('80', n - 1) || '01';
        largest := repeat('ff', n - 1) || '7f';
        SELECT * INTO STRICT decoded FROM gql._unpack_adjacency(
            decode('5047413101' || smallest || largest, 'hex'));
        ASSERT decoded.edge_id::bigint = 1::bigint << (7 * (n - 1));
        ASSERT decoded.neighbor_id::bigint = (power(128::numeric, n) - 1)::bigint;
        -- Stop before the terminator or encode a redundant zero high digit.
        FOREACH bad IN ARRAY ARRAY[repeat('80', n), repeat('80', n) || '00'] LOOP
            FOREACH prefix IN ARRAY ARRAY['50474131', '5047413101', '504741310101'] LOOP
                BEGIN
                    PERFORM FROM gql._unpack_adjacency(decode(prefix || bad, 'hex'));
                    RAISE EXCEPTION 'accepted malformed varint: %', prefix || bad;
                EXCEPTION WHEN invalid_binary_representation THEN NULL;
                END;
            END LOOP;
        END LOOP;
    END LOOP;
END $varint$;
DO $$
BEGIN
    PERFORM gql.create_graph('adjacency_graph');
    PERFORM gql.create_node('adjacency_graph') FROM generate_series(1,3);
    PERFORM setval('adjacency_graph.id_seq', 9);
    PERFORM gql.create_edge('adjacency_graph',
        (CASE WHEN i % 3 = 0 THEN 1 ELSE 2 END)::bigint::gql.graphid,
        (CASE WHEN i % 5 = 0 THEN 3 ELSE 1 END)::bigint::gql.graphid, 'LINK')
        FROM generate_series(1,700) AS i;
    ASSERT (SELECT count(*) FROM adjacency_graph._adj_delta) = 1400;
    ASSERT NOT EXISTS (
        (SELECT id, target FROM adjacency_graph.edges WHERE source = '1'
         EXCEPT ALL
         SELECT edge_ids[1], node_id FROM gql.walk('adjacency_graph', '1', 1) WHERE depth = 1)
        UNION ALL
        (SELECT edge_ids[1], node_id FROM gql.walk('adjacency_graph', '1', 1) WHERE depth = 1
         EXCEPT ALL SELECT id, target FROM adjacency_graph.edges WHERE source = '1'));
    ASSERT gql.compact('adjacency_graph', 1) = 1;
    ASSERT (SELECT count(*) FROM adjacency_graph._adj_base) = 1;
    ASSERT (SELECT count(*) FROM adjacency_graph._adj_delta) =
        1400 - least(256, (SELECT count(*) FROM adjacency_graph.edges WHERE source = '1'));
    WHILE gql.compact('adjacency_graph', 2) > 0 LOOP
        NULL;
    END LOOP;
    ASSERT (SELECT count(*) FROM adjacency_graph._adj_delta) = 0;
    ASSERT (SELECT count(*) FROM adjacency_graph._adj_base AS b
            CROSS JOIN LATERAL gql._unpack_adjacency(b.payload)) = 1400;
    ASSERT NOT EXISTS (
        SELECT FROM adjacency_graph._adj_base AS b
        WHERE (SELECT count(*) FROM gql._unpack_adjacency(b.payload)) > 256);
    ASSERT gql.set_properties('adjacency_graph', '10', '{"weight":1}');
    ASSERT (SELECT count(*) FROM adjacency_graph._adj_delta) = 0;
    ASSERT (SELECT count(*) FROM gql.walk('adjacency_graph', '1', 1) WHERE depth = 1) =
        (SELECT count(*) FROM adjacency_graph.edges WHERE source = '1');
    ASSERT (SELECT count(*) FROM gql.walk('adjacency_graph', '1', 1, 'in') WHERE depth = 1) =
        (SELECT count(*) FROM adjacency_graph.edges WHERE target = '1');
    ASSERT gql.compact('adjacency_graph') = 0;
END;
$$;
BEGIN;
DO $$
BEGIN
    ASSERT gql.delete_edge('adjacency_graph', '10');
    PERFORM gql.compact('adjacency_graph');
    ASSERT NOT EXISTS (SELECT FROM gql.walk('adjacency_graph', '2', 1)
                       WHERE edge_ids[1] = '10');
END;
$$;
ROLLBACK;
VACUUM FREEZE adjacency_graph._ids;
DO $$
DECLARE
    replayed_id gql.graphid;
BEGIN
    ASSERT EXISTS (SELECT FROM gql.walk('adjacency_graph', '2', 1) WHERE edge_ids[1] = '10');
    BEGIN
        INSERT INTO adjacency_graph._ids (kind, reservation)
        SELECT 'n', reservation FROM adjacency_graph._ids WHERE id = '1'
        RETURNING id INTO replayed_id;
        INSERT INTO adjacency_graph.nodes (id) VALUES (replayed_id);
        RAISE EXCEPTION 'accepted a replayed reservation token';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;
    ALTER SCHEMA adjacency_graph RENAME TO adjacency_renamed;
    PERFORM gql.create_edge('adjacency_renamed', '1', '3', 'RENAMED');
    ASSERT gql.compact('adjacency_renamed') > 0;
    ALTER SCHEMA adjacency_renamed RENAME TO adjacency_graph;
    PERFORM setval('adjacency_graph.id_seq', 9223372036854775806);
    ASSERT gql.create_edge('adjacency_graph', '1', '3', 'MAX_ID') = '9223372036854775807';
    PERFORM gql.compact('adjacency_graph');
    ASSERT EXISTS (SELECT FROM gql.walk('adjacency_graph', '1', 1)
                   WHERE edge_ids[1] = '9223372036854775807');
    DELETE FROM adjacency_graph.edges;
    WHILE gql.compact('adjacency_graph') > 0 LOOP
        NULL;
    END LOOP;
    ASSERT (SELECT count(*) FROM adjacency_graph._adj_base) = 0;
    ASSERT (SELECT count(*) FROM adjacency_graph._adj_delta) = 0;
    ASSERT (SELECT count(*) FROM gql.walk('adjacency_graph', '1', 1)) = 1;
    BEGIN
        PERFORM gql.compact('adjacency_graph', 0);
        RAISE EXCEPTION 'accepted an invalid compaction limit';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM gql.compact('adjacency_graph', NULL);
        RAISE EXCEPTION 'accepted a null compaction limit';
    EXCEPTION WHEN null_value_not_allowed THEN NULL;
    END;
    PERFORM gql.drop_graph('adjacency_graph');
END;
$$;
DO $$
BEGIN
    PERFORM gql.create_graph('dense_graph');
    PERFORM gql.create_node('dense_graph') FROM generate_series(1,2);
    WITH reserved AS (
        INSERT INTO dense_graph._ids (id, kind)
        SELECT (i::bigint * 1000000000 + 10)::gql.graphid, 'e'
        FROM generate_series(1,256) AS i RETURNING id
    )
    INSERT INTO dense_graph.edges (id, source, target, label)
    SELECT id, '1', '2', 'SPARSE' FROM reserved;
    WHILE gql.compact('dense_graph', 1) > 0 LOOP
        NULL;
    END LOOP;
    ASSERT (SELECT count(*) FROM dense_graph._adj_base) = 2,
        'sparse IDs must fill one chunk per direction, not one chunk per ID';
    WITH reserved AS (
        INSERT INTO dense_graph._ids (id, kind)
        SELECT (i::bigint * 1000000000 + 11)::gql.graphid, 'e'
        FROM generate_series(1,256) AS i RETURNING id
    )
    INSERT INTO dense_graph.edges (id, source, target, label)
    SELECT id, '1', '2', 'BACKFILL' FROM reserved;
    WHILE gql.compact('dense_graph', 1) > 0 LOOP
        NULL;
    END LOOP;
    ASSERT (SELECT count(*) FROM dense_graph._adj_base) = 4;
    ASSERT NOT EXISTS (
        SELECT FROM dense_graph._adj_base AS b
        WHERE (SELECT count(*) FROM gql._unpack_adjacency(b.payload)) <> 256);
END;
$$;
BEGIN;
DO $$
BEGIN
    WITH reserved AS (
        INSERT INTO dense_graph._ids (id, kind)
        SELECT (i::bigint * 1000000000 + 12 + suffix)::gql.graphid, 'e'
        FROM generate_series(1,256) AS i CROSS JOIN generate_series(0,1) AS suffix
        RETURNING id
    )
    INSERT INTO dense_graph.edges (id, source, target, label)
    SELECT id, '1', '2', 'THREE_CHUNKS' FROM reserved;
    ASSERT gql.compact('dense_graph', 1) = 1;
    ASSERT (SELECT count(*) FROM dense_graph._adj_base) = 5;
    ASSERT (SELECT count(*) FROM dense_graph._adj_base
            WHERE generation = (SELECT generation FROM dense_graph._graph)) = 3;
    ASSERT (SELECT count(*) FROM dense_graph._adj_delta) = 768;
    ASSERT (SELECT count(*) FROM gql.walk('dense_graph', '1', 1) WHERE depth = 1) = 1024;
    ASSERT NOT EXISTS (
        SELECT FROM (
            SELECT *, lag(upper_id::bigint, 1, 0) OVER (
                PARTITION BY node_id, incoming ORDER BY upper_id) AS lower_id
            FROM dense_graph._adj_base
        ) AS b CROSS JOIN LATERAL gql._unpack_adjacency(b.payload) AS u
        WHERE u.edge_id::bigint <= b.lower_id OR u.edge_id > b.upper_id);
END;
$$;
ROLLBACK;
DO $$
BEGIN
    ASSERT (SELECT count(*) FROM dense_graph._adj_base) = 4;
    ASSERT (SELECT count(*) FROM dense_graph._adj_delta) = 0;
    ASSERT (SELECT count(*) FROM gql.walk('dense_graph', '1', 1) WHERE depth = 1) = 512;
    DELETE FROM dense_graph.edges WHERE id::bigint % 1000000000 = 10;
    WHILE gql.compact('dense_graph', 1) > 0 LOOP
        NULL;
    END LOOP;
    ASSERT (SELECT count(*) FROM dense_graph._adj_base) = 2,
        'adjacent underfilled chunks must merge after deletion';
    ASSERT (SELECT count(*) FROM gql.walk('dense_graph', '1', 1) WHERE depth = 1) = 256;
    DELETE FROM dense_graph.edges;
    WHILE gql.compact('dense_graph', 1) > 0 LOOP
        NULL;
    END LOOP;
    ASSERT (SELECT count(*) FROM dense_graph._adj_base) = 0;
    ASSERT (SELECT count(*) FROM dense_graph._adj_delta) = 0;
    PERFORM gql.drop_graph('dense_graph');
END;
$$;
DROP EXTENSION pg_gql;
SELECT 'adjacency checks passed';
