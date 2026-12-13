-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
CREATE FUNCTION pg_temp.record_roundtrip(
    boolean, bigint, bigint, bigint, text, jsonb,
    OUT id bigint, OUT source bigint, OUT target bigint,
    OUT label text, OUT properties jsonb, OUT image bytea
)
RETURNS record
AS '$libdir/pg_gql', 'pg_gql_test_record_roundtrip'
LANGUAGE C;
REVOKE ALL ON FUNCTION pg_temp.record_roundtrip(boolean, bigint, bigint, bigint, text, jsonb)
    FROM PUBLIC;
DO $$
DECLARE
    r record;
    props jsonb := jsonb_build_object(
        'null', NULL, 'bool', true, 'number', 12345678901234567890.123,
        'array', jsonb_build_array(1, 'a', false, jsonb_build_object('nested', 2)));
    label text;
    invalid jsonb;
    identity bigint;
BEGIN
    SELECT * INTO r FROM pg_temp.record_roundtrip(false, 1, NULL, NULL, NULL, props);
    ASSERT r.id = 1 AND r.source IS NULL AND r.target IS NULL AND r.label IS NULL;
    ASSERT r.properties = props;
    ASSERT encode(substring(r.image FROM 1 FOR 9), 'hex') = '110000000000000001';
    SELECT * INTO r FROM pg_temp.record_roundtrip(
        true, 9223372036854775807, 2147483648, 9007199254740993, 'LINK', props);
    ASSERT r.id = 9223372036854775807 AND r.source = 2147483648 AND r.target = 9007199254740993;
    ASSERT r.label = 'LINK' AND r.properties = props;
    ASSERT encode(substring(r.image FROM 1 FOR 25), 'hex') =
        '127fffffffffffffff00000000800000000020000000000001';
    FOREACH label IN ARRAY ARRAY[
        'a', repeat('a', 126), repeat('a', 127),
        repeat(chr(38306) || chr(20418), 1000)
    ] LOOP
        SELECT * INTO r FROM pg_temp.record_roundtrip(true, 1, 1, 1, label, props);
        ASSERT r.id = 1 AND r.source = 1 AND r.target = 1;
        ASSERT r.label = label AND r.properties = props;
    END LOOP;
    FOREACH invalid IN ARRAY ARRAY['[]', 'null', 'true', '1', '"text"']::jsonb[] LOOP
        BEGIN
            PERFORM pg_temp.record_roundtrip(false, 1, NULL, NULL, NULL, invalid);
            RAISE EXCEPTION 'accepted non-object properties';
        EXCEPTION WHEN invalid_parameter_value THEN NULL;
        END;
    END LOOP;
    FOREACH identity IN ARRAY ARRAY[0, -1, '-9223372036854775808'::bigint] LOOP
        BEGIN
            PERFORM pg_temp.record_roundtrip(false, identity, NULL, NULL, NULL, props);
            RAISE EXCEPTION 'accepted an invalid node ID';
        EXCEPTION WHEN invalid_parameter_value THEN NULL;
        END;
        BEGIN
            PERFORM pg_temp.record_roundtrip(true, 1, identity, 1, 'LINK', props);
            RAISE EXCEPTION 'accepted an invalid source';
        EXCEPTION WHEN invalid_parameter_value THEN NULL;
        END;
        BEGIN
            PERFORM pg_temp.record_roundtrip(true, 1, 1, identity, 'LINK', props);
            RAISE EXCEPTION 'accepted an invalid target';
        EXCEPTION WHEN invalid_parameter_value THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM pg_temp.record_roundtrip(true, 1, 1, 2, '', props);
        RAISE EXCEPTION 'accepted an empty label';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM pg_temp.record_roundtrip(false, 1, NULL, NULL, NULL, NULL);
        RAISE EXCEPTION 'accepted null properties';
    EXCEPTION WHEN null_value_not_allowed THEN NULL;
    END;
    SELECT * INTO r FROM pg_temp.record_roundtrip(false, 1, NULL, NULL, NULL, jsonb_build_object());
    ASSERT r.properties = jsonb_build_object();
    ASSERT octet_length(r.image) = 14;
    SELECT * INTO r FROM pg_temp.record_roundtrip(
        true, 1, 1, 1, repeat('a', 126), jsonb_build_object());
    ASSERT octet_length(r.image) = 157;
    SELECT * INTO r FROM pg_temp.record_roundtrip(
        true, 1, 1, 1, repeat('a', 127), jsonb_build_object());
    ASSERT octet_length(r.image) = 161;
END;
$$;
CREATE TEMP TABLE record_inputs (label text, properties jsonb);
INSERT INTO record_inputs
SELECT repeat(md5('label'), 1000),
       jsonb_build_object('payload', string_agg(md5(i::text), ''))
FROM generate_series(1,3000) AS i;
DO $$
DECLARE
    r record;
    input record;
BEGIN
    SELECT * INTO input FROM record_inputs;
    SELECT * INTO r FROM pg_temp.record_roundtrip(
        true, 1, 1, 2, input.label, input.properties);
    ASSERT r.label = input.label AND r.properties = input.properties;
END;
$$;
DROP TABLE record_inputs;
DROP FUNCTION pg_temp.record_roundtrip(boolean, bigint, bigint, bigint, text, jsonb);
DO $$
DECLARE
    r record;
    whole integer;
    approximate float8;
    bytes bytea;
BEGIN
    SELECT * INTO r FROM gql.unpack_property_scalar(gql.pack_property_scalar(false));
    ASSERT r.truth IS FALSE AND num_nonnulls(r.whole, r.approximate, r.utf8) = 0;
    SELECT * INTO r FROM gql.unpack_property_scalar(gql.pack_property_scalar(true));
    ASSERT r.truth IS TRUE;
    FOREACH whole IN ARRAY ARRAY['-2147483648'::integer, 0, 2147483647] LOOP
        SELECT * INTO r FROM gql.unpack_property_scalar(gql.pack_property_scalar(whole));
        ASSERT r.whole = whole AND num_nonnulls(r.truth, r.approximate, r.utf8) = 0;
    END LOOP;
    ASSERT gql.property_scalar_send(gql.pack_property_scalar((-2147483647)::bigint)) =
           gql.property_scalar_send(gql.pack_property_scalar((-2147483647)::integer));
    ASSERT gql.property_scalar_send(gql.pack_property_scalar(2147483647::bigint)) =
           gql.property_scalar_send(gql.pack_property_scalar(2147483647::integer));
    ASSERT (SELECT u.exact = (-9223372036854775808)::numeric AND u.approximate IS NULL
            FROM gql.unpack_numeric_scalar(gql.pack_property_scalar((-9223372036854775808)::bigint)) AS u);
    ASSERT (SELECT u.exact = 9223372036854775807::numeric AND u.approximate IS NULL
            FROM gql.unpack_numeric_scalar(gql.pack_property_scalar(9223372036854775807::bigint)) AS u);
    ASSERT (SELECT u.exact = 12345678901234567890.125::numeric AND scale(u.exact) = 3 AND u.approximate IS NULL
            FROM gql.unpack_numeric_scalar(gql.pack_property_scalar(12345678901234567890.125::numeric)) AS u);
    BEGIN
        PERFORM gql.unpack_property_scalar(gql.pack_property_scalar(2147483648::bigint));
        RAISE EXCEPTION 'unpack_property_scalar accepted an exact scalar outside 32-bit integer';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        PERFORM gql.pack_property_scalar('NaN'::numeric);
        RAISE EXCEPTION 'accepted a NaN numeric property scalar';
    EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
    END;
    FOREACH approximate IN ARRAY ARRAY['-0'::float8, '5e-324'::float8, '1.7976931348623157e308'::float8] LOOP
        SELECT * INTO r FROM gql.unpack_property_scalar(gql.pack_property_scalar(approximate));
        ASSERT float8send(r.approximate) = float8send(approximate)
            AND num_nonnulls(r.truth, r.whole, r.utf8) = 0;
    END LOOP;
    FOREACH bytes IN ARRAY ARRAY[
        '\x'::bytea, '\x610062f09f988000'::bytea,
        decode(repeat('00f09f9880', 65536), 'hex'), decode(repeat('f09f9880', 131072), 'hex')
    ] LOOP
        SELECT * INTO r FROM gql.unpack_property_scalar(gql.pack_property_scalar(bytes)::text::gql.property_scalar);
        ASSERT r.utf8 = bytes AND num_nonnulls(r.truth, r.whole, r.approximate) = 0;
    END LOOP;
    FOREACH bytes IN ARRAY ARRAY['\xc080', '\xeda080', '\xf4908080', '\x61f09f98']::bytea[] LOOP
        BEGIN
            PERFORM gql.pack_property_scalar(bytes);
            RAISE EXCEPTION 'accepted malformed UTF-8: %', bytes;
        EXCEPTION WHEN character_not_in_repertoire THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM gql.pack_property_scalar('Infinity'::float8);
        RAISE EXCEPTION 'accepted a nonfinite FLOAT';
    EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
    END;
    BEGIN
        PERFORM gql.pack_property_scalar(decode(repeat('00f09f9880', 65536) || '00', 'hex'));
        RAISE EXCEPTION 'accepted a 131073-character string property';
    EXCEPTION WHEN string_data_right_truncation THEN NULL;
    END;
    FOREACH bytes IN ARRAY ARRAY[
        '\x', '\xff', '\x1102', '\x12000000', '\x120000000000',
        '\x137ff0000000000000', '\x137ff8000000000000', '\x14eda080',
        decode('14' || repeat('00', 131073), 'hex')
    ]::bytea[] LOOP
        BEGIN
            PERFORM bytes::text::gql.property_scalar;
            RAISE EXCEPTION 'accepted a malformed scalar frame: %', bytes;
        EXCEPTION WHEN invalid_binary_representation THEN NULL;
        END;
    END LOOP;
END;
$$;
DO $$
DECLARE
    names text[] := ARRAY['z', 'a', 'A', chr(233), 'e' || chr(769)];
    atoms gql.property_scalar[] := ARRAY[
        gql.pack_property_scalar(TRUE), gql.pack_property_scalar(2),
        gql.pack_property_scalar(FALSE), gql.pack_property_scalar(decode('610062', 'hex')),
        gql.pack_property_scalar('-0'::float8)
    ];
    packed gql.property_map := gql.pack_property_map(names, atoms);
    raw bytea := gql.property_map_send(packed);
    nullable gql.property_map := gql.pack_property_map(ARRAY['a', 'z'], ARRAY[NULL, atoms[1]]);
    nullable_raw bytea := gql.property_map_send(nullable);
    invalid bytea;
BEGIN
    ASSERT raw = gql.property_map_send(
        gql.pack_property_map(ARRAY[names[5], names[4], names[3], names[2], names[1]],
                              ARRAY[atoms[5], atoms[4], atoms[3], atoms[2], atoms[1]]));
    ASSERT (SELECT whole = 2 FROM gql.unpack_property_scalar(gql.get_property_scalar(packed, 'a')));
    ASSERT (SELECT truth IS FALSE FROM gql.unpack_property_scalar(gql.get_property_scalar(packed, 'A')));
    ASSERT (SELECT utf8 = decode('610062', 'hex')
            FROM gql.unpack_property_scalar(gql.get_property_scalar(packed::text::gql.property_map, chr(233))));
    ASSERT (SELECT float8send(approximate) = decode('8000000000000000', 'hex')
            FROM gql.unpack_property_scalar(gql.get_property_scalar(packed, 'e' || chr(769))));
    ASSERT gql.get_property_scalar(packed, 'absent') IS NULL;
    ASSERT gql.get_property_scalar(gql.pack_property_map('{}', '{}'), 'a') IS NULL;
    ASSERT gql._property_map_cardinality(nullable::text::gql.property_map) = 2;
    ASSERT gql.get_property_scalar(nullable, 'a') IS NULL;
    ASSERT (SELECT truth FROM gql.unpack_property_scalar(gql.get_property_scalar(nullable, 'z')));
    ASSERT nullable_raw = gql.property_map_send(
        gql.pack_property_map(ARRAY['z', 'a'], ARRAY[atoms[1], NULL]));
    ASSERT (SELECT i64.exact = 9223372036854775807::numeric
               AND dec.exact = 12345678901234567890.125::numeric AND scale(dec.exact) = 3
            FROM (SELECT gql.pack_property_map(
                             ARRAY['id64', 'amount'],
                             ARRAY[gql.pack_property_scalar(9223372036854775807::bigint),
                                   gql.pack_property_scalar(12345678901234567890.125::numeric)]
                         )::text::gql.property_map AS m) s,
                 LATERAL gql.unpack_numeric_scalar(gql.get_property_scalar(s.m, 'id64')) i64,
                 LATERAL gql.unpack_numeric_scalar(gql.get_property_scalar(s.m, 'amount')) dec);
    BEGIN
        PERFORM gql.pack_property_map(ARRAY['a', 'a'], ARRAY[atoms[1], atoms[2]]);
        RAISE EXCEPTION 'a duplicate property name was accepted';
    EXCEPTION WHEN duplicate_object THEN NULL;
    END;
    BEGIN
        PERFORM gql.pack_property_map(ARRAY[NULL]::text[], ARRAY[atoms[1]]);
        RAISE EXCEPTION 'a null property name was accepted';
    EXCEPTION WHEN null_value_not_allowed THEN NULL;
    END;
    BEGIN
        PERFORM gql.pack_property_map(ARRAY['a' || chr(12288)], ARRAY[atoms[1]]);
        RAISE EXCEPTION 'a forbidden identifier character was accepted in a property name';
    EXCEPTION WHEN invalid_name THEN NULL;
    END;
    FOREACH invalid IN ARRAY ARRAY[
        '\x01ffffffff'::bytea, '\x010000000001'::bytea,
        set_byte(raw, 8, 0), substring(raw FROM 1 FOR 9), set_byte(raw, 29, ascii('z')),
        set_byte(gql.property_map_send(gql.pack_property_map(ARRAY['a'], ARRAY[atoms[1]])), 15, 2),
        set_byte(nullable_raw, 0, 1), set_byte(raw, 0, 2),
        substring(nullable_raw FROM 1 FOR length(nullable_raw) - 2)
    ] LOOP
        BEGIN
            PERFORM invalid::text::gql.property_map;
            RAISE EXCEPTION 'a malformed property map was accepted';
        EXCEPTION WHEN invalid_binary_representation THEN NULL;
        END;
    END LOOP;
END;
$$;
DROP EXTENSION pg_gql;
SELECT 'record codec checks passed';
