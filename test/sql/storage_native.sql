-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = public, gql;
CREATE FUNCTION pg_temp.native_info(regclass, tid)
RETURNS jsonb
AS '$libdir/pg_gql', 'pg_gql_test_native_info'
LANGUAGE C STRICT;
REVOKE ALL ON FUNCTION pg_temp.native_info(regclass, tid) FROM PUBLIC;
CREATE TABLE native_bulk (
    id gql.graphid PRIMARY KEY,
    properties jsonb NOT NULL,
    labels text[] NOT NULL DEFAULT '{}',
    kind text GENERATED ALWAYS AS ('n'::text) STORED
) USING graph_node_am;
CREATE TABLE native_heap (LIKE native_bulk INCLUDING DEFAULTS INCLUDING GENERATED) USING heap;
INSERT INTO native_heap (id, properties) VALUES ('1', '{"v":1}');
SET default_table_access_method = graph_node_am;
DO $$
DECLARE
    method text;
BEGIN
    FOREACH method IN ARRAY ARRAY['graph_node_am', 'DEFAULT'] LOOP
        BEGIN
            EXECUTE format('ALTER TABLE native_heap SET ACCESS METHOD %s', method);
            RAISE EXCEPTION 'accepted an unsupported native AM conversion';
        EXCEPTION WHEN feature_not_supported THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT a.amname FROM pg_class c JOIN pg_am a ON a.oid = c.relam
            WHERE c.oid = 'native_heap'::regclass) = 'heap';
    ASSERT (SELECT properties FROM native_heap) = '{"v":1}'::jsonb;
END;
$$;
RESET default_table_access_method;
COPY native_bulk (id, properties, labels) FROM STDIN;
1	{"v":1}	{}
2	{"v":2}	{Native,Toasted}
3	{"v":3}	{}
\.
DO $$
DECLARE
    r record;
BEGIN
    ASSERT (SELECT count(*) FROM native_bulk) = 3;
    FOR r IN SELECT * FROM native_bulk LOOP
        ASSERT r.kind = 'n' AND (r.properties->>'v')::bigint = r.id::bigint;
    END LOOP;
    ASSERT (SELECT bool_and((pg_temp.native_info('native_bulk', ctid)->>'tag')::int = 49)
            FROM native_bulk);
    UPDATE native_bulk SET properties = '{"v":11}' WHERE id = '1';
    ASSERT (SELECT (pg_temp.native_info('native_bulk', ctid)->>'heap_only')::boolean
            FROM native_bulk WHERE id = '1');
END;
$$;
CREATE INDEX native_expression ON native_bulk ((properties->>'v')) WHERE properties ? 'v';
SET enable_seqscan = off;
UPDATE native_bulk SET properties = '{"v":22}' WHERE id = '2';
DO $$
BEGIN
    ASSERT (SELECT count(*) FROM native_bulk WHERE properties ? 'v' AND properties->>'v' = '2') = 0;
    ASSERT (SELECT id FROM native_bulk WHERE properties ? 'v' AND properties->>'v' = '22') = '2';
    ASSERT NOT (SELECT (pg_temp.native_info('native_bulk', ctid)->>'heap_only')::boolean
                FROM native_bulk WHERE id = '2');
END;
$$;
RESET enable_seqscan;
DROP INDEX native_expression;
INSERT INTO native_bulk (id, properties)
SELECT '2', jsonb_build_object('payload', string_agg(md5(i::text), ''))
FROM generate_series(1,3000) AS i
ON CONFLICT DO NOTHING;
DO $$
DECLARE
    rows bigint;
BEGIN
    EXECUTE format('SELECT count(*) FROM %s',
        (SELECT reltoastrelid::regclass FROM pg_class WHERE oid = 'native_bulk'::regclass))
        INTO rows;
    ASSERT rows = 0;
END;
$$;
INSERT INTO native_bulk (id, properties)
SELECT '2', jsonb_build_object('payload', string_agg(md5(i::text), ''))
FROM generate_series(1,3000) AS i
ON CONFLICT (id) DO UPDATE SET properties = excluded.properties;
DO $$
DECLARE
    image jsonb;
BEGIN
    SELECT pg_temp.native_info('native_bulk', ctid) INTO image FROM native_bulk WHERE id = '2';
    ASSERT (image->>'external')::boolean AND (image->>'length')::int < 100;
    ASSERT (SELECT length(properties->>'payload') FROM native_bulk WHERE id = '2') = 96000;
    UPDATE native_bulk SET properties = jsonb_build_object('payload', repeat('a', 10000))
    WHERE id = '3';
    SELECT pg_temp.native_info('native_bulk', ctid) INTO image FROM native_bulk WHERE id = '3';
    ASSERT (image->>'compressed')::boolean;
    ASSERT (SELECT properties->>'payload' FROM native_bulk WHERE id = '3') = repeat('a',10000);
END;
$$;
VACUUM (FREEZE, ANALYZE) native_bulk;
CREATE TABLE native_copy (
    id gql.graphid NOT NULL,
    properties jsonb NOT NULL,
    labels text[] NOT NULL,
    kind text NOT NULL
) USING graph_node_am;
DO $$
DECLARE
    copied bigint;
    before_toast bigint;
    after_toast bigint;
    deleted jsonb;
BEGIN
    ASSERT (SELECT bool_and((pg_temp.native_info('native_bulk', ctid)->>'frozen')::boolean)
            FROM native_bulk);
    WITH inserted AS (
        INSERT INTO native_copy SELECT * FROM native_bulk RETURNING xmin
    )
    SELECT count(*) FILTER (WHERE xmin::text = pg_current_xact_id()::text)
    INTO copied FROM inserted;
    ASSERT copied = 3;
    ASSERT (SELECT length(properties->>'payload') FROM native_copy WHERE id = '2') = 96000;
    ASSERT (SELECT labels FROM native_copy WHERE id = '2') = ARRAY['Native','Toasted'];
    ASSERT (SELECT (pg_temp.native_info('native_copy', ctid)->>'external')::boolean
            FROM native_copy WHERE id = '2');
    EXECUTE format('SELECT count(*) FROM %s',
        (SELECT reltoastrelid::regclass FROM pg_class WHERE oid = 'native_copy'::regclass))
        INTO before_toast;
    INSERT INTO native_copy SELECT '4', properties, labels, 'n' FROM native_copy WHERE id = '2'
    ON CONFLICT DO NOTHING;
    DELETE FROM native_copy WHERE id = '4' RETURNING properties INTO deleted;
    ASSERT length(deleted->>'payload') = 96000;
    EXECUTE format('SELECT count(*) FROM %s',
        (SELECT reltoastrelid::regclass FROM pg_class WHERE oid = 'native_copy'::regclass))
        INTO after_toast;
    ASSERT before_toast = after_toast;
    ASSERT (SELECT length(properties->>'payload') FROM native_copy WHERE id = '2') = 96000;
END;
$$;
CREATE INDEX CONCURRENTLY native_expression ON native_bulk ((properties->>'v'))
    WHERE properties ? 'v';
REINDEX TABLE CONCURRENTLY native_bulk;
CLUSTER native_bulk USING native_bulk_pkey;
VACUUM FULL native_bulk;
DO $$
BEGIN
    ASSERT (SELECT bool_and((pg_temp.native_info('native_bulk', ctid)->>'tag')::int = 49)
            FROM native_bulk);
    ASSERT (SELECT (pg_temp.native_info('native_bulk', ctid)->>'external')::boolean
            FROM native_bulk WHERE id = '2');
    ASSERT (SELECT length(properties->>'payload') FROM native_bulk WHERE id = '2') = 96000;
    ASSERT (SELECT labels FROM native_bulk WHERE id = '2') = ARRAY['Native','Toasted'];
    ASSERT (SELECT properties->>'payload' FROM native_bulk WHERE id = '3') = repeat('a',10000);
END;
$$;
SET enable_indexscan = off;
SET enable_seqscan = off;
DO $$
BEGIN
    ASSERT (SELECT count(*) FROM native_bulk WHERE id IN ('1','2')) = 2;
END;
$$;
RESET enable_indexscan;
RESET enable_seqscan;
DO $$
DECLARE
    position tid;
BEGIN
    SELECT ctid INTO position FROM native_bulk WHERE id = '2';
    ASSERT (SELECT length(properties->>'payload') FROM native_bulk WHERE ctid = position) = 96000;
    ASSERT (SELECT count(*) FROM native_bulk TABLESAMPLE SYSTEM(100)) = 3;
    ASSERT (SELECT count(*) FROM native_bulk TABLESAMPLE BERNOULLI(100)) = 3;
    BEGIN
        ALTER TABLE native_bulk RENAME COLUMN properties TO wrong_name;
        RAISE EXCEPTION 'accepted an incompatible native column rename';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
END;
$$;
CREATE TABLE native_parallel (LIKE native_bulk INCLUDING DEFAULTS INCLUDING GENERATED) USING graph_node_am;
INSERT INTO native_parallel (id, properties)
SELECT i::bigint::gql.graphid, jsonb_build_object('v', i)
FROM generate_series(1,20000) AS i;
ALTER TABLE native_parallel SET (parallel_workers = 2);
ANALYZE native_parallel;
SET min_parallel_table_scan_size = 0;
SET parallel_setup_cost = 0;
SET parallel_tuple_cost = 0;
SET max_parallel_workers_per_gather = 2;
DO $$
DECLARE
    plan jsonb;
BEGIN
    EXECUTE 'EXPLAIN (ANALYZE, FORMAT JSON) SELECT sum((properties->>''v'')::int) FROM native_parallel'
        INTO plan;
    ASSERT plan #>> '{0,Plan,Plans,0,Node Type}' = 'Gather';
    ASSERT (plan #>> '{0,Plan,Plans,0,Workers Launched}')::int > 0;
    ASSERT (SELECT sum((properties->>'v')::int) FROM native_parallel) = 200010000;
END;
$$;
RESET min_parallel_table_scan_size;
RESET parallel_setup_cost;
RESET parallel_tuple_cost;
RESET max_parallel_workers_per_gather;
SET jit = on;
SET jit_above_cost = 0;
SET jit_inline_above_cost = 0;
SET jit_optimize_above_cost = 0;
DO $$
DECLARE
    plan jsonb;
BEGIN
    EXECUTE 'EXPLAIN (ANALYZE, FORMAT JSON) SELECT sum((properties->>''v'')::int) FROM native_parallel'
        INTO plan;
    ASSERT (plan->0) ? 'JIT';
    ASSERT (SELECT sum((properties->>'v')::int) FROM native_parallel) = 200010000;
END;
$$;
RESET jit;
RESET jit_above_cost;
RESET jit_inline_above_cost;
RESET jit_optimize_above_cost;
CREATE TABLE native_edge (
    id gql.graphid PRIMARY KEY,
    source gql.graphid NOT NULL,
    target gql.graphid NOT NULL,
    label text NOT NULL,
    properties jsonb NOT NULL,
    kind text GENERATED ALWAYS AS ('e'::text) STORED
) USING graph_edge_am;
INSERT INTO native_edge (id,source,target,label,properties)
SELECT '1','2','3', string_agg(md5(i::text),''), '{"v":1}'
FROM generate_series(1,3000) AS i;
UPDATE native_edge SET properties = jsonb_build_object('payload', repeat('z',20000));
CLUSTER native_edge USING native_edge_pkey;
VACUUM FULL native_edge;
DO $$
BEGIN
    ASSERT (SELECT length(label) FROM native_edge) = 96000;
    ASSERT (SELECT properties->>'payload' FROM native_edge) = repeat('z',20000);
    ASSERT (SELECT (pg_temp.native_info('native_edge', ctid)->>'tag')::int FROM native_edge) = 34;
    ASSERT (SELECT kind FROM native_edge) = 'e';
END;
$$;
INSERT INTO native_edge (id,source,target,label,properties) VALUES
    ('2','2','3', repeat('a',126), '{"tag":"short"}'),
    ('3','2','3', repeat('b',127), '{"tag":"long"}');
DO $$
BEGIN
    ASSERT (WITH held AS MATERIALIZED (
                SELECT id, label, properties, kind FROM native_edge ORDER BY length(label)
            )
            SELECT array_agg(length(label) ORDER BY id) = ARRAY[96000,126,127]
                AND array_agg(properties->>'tag' ORDER BY id)
                    IS NOT DISTINCT FROM ARRAY[NULL,'short','long']::text[]
                AND bool_and(kind = 'e')
            FROM held), 'materialized rows retain packed, aligned and toasted values across slot reuse';
END;
$$;
TRUNCATE native_bulk;
INSERT INTO native_bulk (id, properties) VALUES ('1','{"v":1}');
DO $$
BEGIN
    ASSERT (SELECT properties FROM native_bulk WHERE id = '1') = '{"v":1}'::jsonb;
END;
$$;
CREATE TABLE native_map_node (
    id gql.graphid PRIMARY KEY,
    properties gql.property_map NOT NULL,
    labels text[] NOT NULL DEFAULT '{}',
    kind text GENERATED ALWAYS AS ('n'::text) STORED
) USING graph_node_am;
CREATE TABLE native_map_edge (
    id gql.graphid PRIMARY KEY,
    source gql.graphid NOT NULL,
    target gql.graphid NOT NULL,
    label text NOT NULL,
    properties gql.property_map NOT NULL,
    kind text GENERATED ALWAYS AS ('e'::text) STORED
) USING graph_edge_am;
ALTER TABLE native_map_node ALTER COLUMN properties SET STORAGE EXTERNAL;
INSERT INTO native_map_node (id, properties, labels)
VALUES ('1', gql.pack_property_map(ARRAY['payload', 'number'],
        ARRAY[gql.pack_property_scalar(decode(repeat('00f09f9880', 32768), 'hex')),
              gql.pack_property_scalar('-0'::float8)]), ARRAY['Typed']);
INSERT INTO native_map_edge (id, source, target, label, properties)
VALUES ('2', '1', '1', 'LINK',
        gql.pack_property_map(ARRAY['weight'], ARRAY[gql.pack_property_scalar(42)]));
UPDATE native_map_edge SET properties =
    gql.pack_property_map(ARRAY['weight'], ARRAY[gql.pack_property_scalar(43)]);
-- Lock an all-visible row, then exercise both rewrite scans with a NULL
-- between non-null values in the unsorted input to the map encoder.
VACUUM (FREEZE) native_map_edge;
DO $$
DECLARE
    saved native_map_edge%ROWTYPE;
BEGIN
    SELECT * INTO STRICT saved FROM native_map_edge WHERE id = '2' FOR UPDATE;
    ASSERT saved.label = 'LINK';
    UPDATE native_map_edge SET properties = gql.pack_property_map(
        ARRAY['weight', 'absent', 'enabled'],
        ARRAY[gql.pack_property_scalar(43), NULL, gql.pack_property_scalar(true)])
    WHERE id = saved.id RETURNING * INTO STRICT saved;
    ASSERT gql._property_map_cardinality(saved.properties) = 3;
    BEGIN
        UPDATE native_map_edge SET label = '' WHERE id = saved.id;
        RAISE EXCEPTION 'empty edge label accepted';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
END;
$$;
VACUUM FULL native_map_node;
SET enable_sort = off;
CLUSTER native_map_edge USING native_map_edge_pkey;
RESET enable_sort;
VACUUM FULL native_map_edge;
DO $$
BEGIN
    ASSERT (SELECT label = 'LINK' AND gql._property_map_cardinality(properties) = 3
                AND gql.get_property_scalar(properties, 'absent') IS NULL AND s.truth
            FROM native_map_edge,
                LATERAL gql.unpack_property_scalar(gql.get_property_scalar(properties, 'enabled')) AS s);
    ASSERT (SELECT pg_temp.native_info('native_map_node', ctid) @> '{"tag":65,"external":true}'
            FROM native_map_node);
    ASSERT (SELECT pg_temp.native_info('native_map_edge', ctid) @> '{"tag":50}'
            FROM native_map_edge);
    ASSERT (SELECT kind = 'n' AND labels = ARRAY['Typed']
                AND s.utf8 = decode(repeat('00f09f9880', 32768), 'hex')
                AND float8send(f.approximate) = decode('8000000000000000', 'hex')
            FROM native_map_node,
                LATERAL gql.unpack_property_scalar(gql.get_property_scalar(properties, 'payload')) AS s,
                LATERAL gql.unpack_property_scalar(gql.get_property_scalar(properties, 'number')) AS f);
    ASSERT (SELECT source = '1' AND target = '1' AND label = 'LINK'
                AND kind = 'e' AND s.whole = 43
            FROM native_map_edge,
                LATERAL gql.unpack_property_scalar(gql.get_property_scalar(properties, 'weight')) AS s);
END;
$$;
DROP TABLE native_parallel, native_bulk, native_edge, native_heap, native_copy,
           native_map_node, native_map_edge;
DROP FUNCTION pg_temp.native_info(regclass,tid);
DROP EXTENSION pg_gql;
SELECT 'native storage checks passed';
