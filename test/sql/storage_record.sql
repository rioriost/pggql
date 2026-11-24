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
DROP EXTENSION pg_gql;
SELECT 'record codec checks passed';
