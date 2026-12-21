-- SPDX-License-Identifier: MIT

\pset format unaligned
\pset tuples_only on

CREATE EXTENSION pg_gql;
SET search_path = gql, public;

SELECT input::gql.graphid AS id, input::gql.graphid::bigint AS bigint_value
FROM unnest(ARRAY['1', '  +42  ', '1_000', '0x10', '9223372036854775807']) AS input;

SELECT input, pg_input_is_valid(input, 'gql.graphid') AS valid
FROM unnest(ARRAY['1', '9223372036854775807', '0', '-1',
                  '9223372036854775808', '', '1.5', '12x']) AS input;

SELECT input, (pg_input_error_info(input, 'gql.graphid')).sql_error_code
FROM unnest(ARRAY['0', '-1', '9223372036854775808', 'invalid']) AS input;

SELECT '0x7fff_ffff_ffff_ffff'::gql.graphid::bigint AS text_max,
       '9223372036854775807'::bigint::gql.graphid::bigint AS cast_max;
SELECT (pg_input_error_info('0xzz', 'gql.graphid')).sql_error_code AS parser_sqlstate,
       (pg_input_error_info('-0x8000_0000_0000_0000', 'gql.graphid')).sql_error_code AS range_sqlstate,
       pg_input_is_valid('0x1', 'gql.graphid') AS fresh_context;
SELECT '0'::gql.graphid;
SELECT (-1::bigint)::gql.graphid;
SELECT '9223372036854775807'::bigint::gql.graphid;
SELECT '1'::gql.graphid = 1::bigint;

CREATE TEMP TABLE graph_ids (id gql.graphid PRIMARY KEY);
INSERT INTO graph_ids VALUES ('10'), ('2'), ('1'), ('4294967297'),
                             ('9223372036854775807');
INSERT INTO graph_ids VALUES ('0001');

SELECT id FROM graph_ids ORDER BY id;
SELECT id FROM graph_ids WHERE id <> '2' AND id <= '10' ORDER BY id;

SET enable_seqscan = off;
SET enable_bitmapscan = off;
SET enable_indexonlyscan = off;
EXPLAIN (COSTS OFF)
SELECT id FROM graph_ids
WHERE id > '1' AND id >= '2' AND id < '9223372036854775807'
ORDER BY id;
SELECT id FROM graph_ids
WHERE id > '1' AND id >= '2' AND id < '9223372036854775807'
ORDER BY id;
RESET enable_seqscan;
RESET enable_bitmapscan;
RESET enable_indexonlyscan;

CREATE TEMP TABLE graph_hash_ids (id gql.graphid);
INSERT INTO graph_hash_ids SELECT id FROM graph_ids;
CREATE INDEX graph_hash_ids_idx ON graph_hash_ids USING hash (id);
SET enable_seqscan = off;
EXPLAIN (COSTS OFF)
SELECT id FROM graph_hash_ids WHERE id = '4294967297';
SELECT id FROM graph_hash_ids WHERE id = '4294967297';
RESET enable_seqscan;

CREATE TEMP TABLE graph_partitioned_ids (id gql.graphid) PARTITION BY HASH (id);
CREATE TEMP TABLE graph_partition_0 PARTITION OF graph_partitioned_ids
FOR VALUES WITH (MODULUS 2, REMAINDER 0);
CREATE TEMP TABLE graph_partition_1 PARTITION OF graph_partitioned_ids
FOR VALUES WITH (MODULUS 2, REMAINDER 1);
INSERT INTO graph_partitioned_ids SELECT id FROM graph_ids;
SELECT id FROM graph_partitioned_ids ORDER BY id;

\copy (SELECT id FROM graph_ids ORDER BY id) TO 'results/graphid.bin' (FORMAT binary)
CREATE TEMP TABLE graph_binary_ids (id gql.graphid);
\copy graph_binary_ids FROM 'results/graphid.bin' (FORMAT binary)
SELECT id FROM graph_binary_ids ORDER BY id;

CREATE TEMP TABLE graph_wire_ids (id gql.graphid, companion gql.graphid);
\copy (VALUES (1::bigint, 9223372036854775807::bigint), (72623859790382856::bigint, 4294967297::bigint)) TO 'results/graphid-wire.bin' (FORMAT binary)
\copy graph_wire_ids FROM 'results/graphid-wire.bin' (FORMAT binary)
SELECT id::bigint, companion::bigint FROM graph_wire_ids ORDER BY id;
DROP TABLE graph_wire_ids;
\copy (SELECT 0::bigint) TO 'results/graphid-invalid.bin' (FORMAT binary)
\copy graph_binary_ids FROM 'results/graphid-invalid.bin' (FORMAT binary)
\copy (SELECT (-1)::bigint) TO 'results/graphid-invalid.bin' (FORMAT binary)
\copy graph_binary_ids FROM 'results/graphid-invalid.bin' (FORMAT binary)
\copy (SELECT 1::integer) TO 'results/graphid-invalid.bin' (FORMAT binary)
\copy graph_binary_ids FROM 'results/graphid-invalid.bin' (FORMAT binary)
SELECT count(*) AS rows_after_rejected_input FROM graph_binary_ids;

CREATE ROLE pggql_graphid_reader;
GRANT USAGE ON SCHEMA gql TO pggql_graphid_reader;
SET ROLE pggql_graphid_reader;
SELECT '2'::gql.graphid > '1'::gql.graphid AS usable_without_superuser;
CREATE TABLE gql.not_allowed (id gql.graphid);
RESET ROLE;
REVOKE USAGE ON SCHEMA gql FROM pggql_graphid_reader;
DROP ROLE pggql_graphid_reader;

SELECT id::text, encode(gql.graphid_send(id), 'hex')
FROM (VALUES ('1'::gql.graphid), ('72623859790382856'::gql.graphid),
             ('9223372036854775807'::gql.graphid)) AS sample(id)
ORDER BY id;
DROP TABLE graph_ids, graph_hash_ids, graph_binary_ids, graph_partitioned_ids;
RESET search_path;
DROP EXTENSION pg_gql;
