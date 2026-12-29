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
DO $value_header_boundary$
DECLARE
    r record;
BEGIN
    SELECT * INTO r FROM pg_temp.record_roundtrip(
        true, 1, 2, 3, repeat('r',126), '{"kind":"short"}');
    ASSERT r.label = repeat('r',126)
       AND r.properties = '{"kind":"short"}'::jsonb
       AND encode(substring(r.image FROM 26 FOR 1),'hex') = 'ff'
       AND substring(r.image FROM 27 FOR 126) = convert_to(repeat('r',126),'UTF8'),
        'largest short field retains its complete payload and the following properties';

    SELECT * INTO r FROM pg_temp.record_roundtrip(
        true, 1, 2, 3, repeat('s',127), '{"kind":"regular"}');
    ASSERT r.label = repeat('s',127)
       AND r.properties = '{"kind":"regular"}'::jsonb
       AND substring(r.image FROM 30 FOR 127) = convert_to(repeat('s',127),'UTF8'),
        'first regular field retains its complete payload and the following properties';
END $value_header_boundary$;
SELECT 'record value header boundary passed';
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
    -- Minimum two-entry frame. The two empty strings start with tag 0x14.
    minimal bytea := '\x01000000020000000d00000013000000016114000000016214';
    invalid bytea;
BEGIN
    ASSERT gql.property_map_send(gql.pack_property_map(ARRAY['a', 'b'],
        ARRAY[gql.pack_property_scalar('\x'::bytea), gql.pack_property_scalar('\x'::bytea)])) = minimal;
    ASSERT gql._property_map_cardinality(minimal::text::gql.property_map) = 2;
    ASSERT (SELECT utf8 = '\x'::bytea FROM gql.unpack_property_scalar(
        gql.get_property_scalar(minimal::text::gql.property_map, 'b')));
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
        substring(minimal FROM 1 FOR 24), set_byte(minimal, 8, 14),
        set_byte(minimal, 12, 12), set_byte(minimal, 12, 13), set_byte(minimal, 12, 17),
        set_byte(minimal, 12, 18), set_byte(minimal, 12, 26), set_byte(minimal, 9, 255),
        set_byte(minimal, 16, 0), set_byte(minimal, 22, 2), set_byte(minimal, 19, 255),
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
-- §24.2(3), §4.3.4, §4.16.2, §4.16.3.1 and §4.16.5. Exercise the
-- same open-graph map on nodes and edges, including a TOAST-sized value.
SET plpgsql.check_asserts = on;
SELECT gql.request('CREATE GRAPH record_bounds ANY');
SELECT gql.request('SESSION SET GRAPH record_bounds');
DO $bounds$
DECLARE
    names text[] := ARRAY['empty_s','chars_s','bool_f','int_max','tiny_f','large_f',
                          'minus_f','factor_up','factor_down','null_s','negative_big',
                          'max_decimal','min_fraction','trailing_zeros',
                          'expand_s','decompose_s','lower_s'];
    frames gql.property_scalar[] := ARRAY[
        gql.pack_property_scalar(''::bytea),
        gql.pack_property_scalar(decode(repeat('f09f9880', 131071) || '00','hex')),
        gql.pack_property_scalar(false),
        gql.pack_property_scalar(2147483647),
        gql.pack_property_scalar('5e-324'::float8),
        gql.pack_property_scalar('1.7976931348623157e308'::float8),
        gql.pack_property_scalar('-1.7976931348623157e308'::float8),
        gql.pack_property_scalar(1.00000000000000001::numeric),
        gql.pack_property_scalar(0.99999999999999999::numeric), NULL,
        gql.pack_property_scalar('-9223372036854775808'::bigint),
        gql.pack_property_scalar(('-' || repeat('9',131072) || '.' || repeat('9',16383))::numeric),
        gql.pack_property_scalar(('0.' || repeat('0',16382) || '1')::numeric),
        gql.pack_property_scalar(('1.' || repeat('0',16383))::numeric),
        gql.pack_property_scalar(convert_to(repeat('ß',65536),'UTF8')),
        gql.pack_property_scalar(convert_to(repeat('é',65536),'UTF8')),
        gql.pack_property_scalar(convert_to(repeat('İ',65536),'UTF8'))];
    props gql.property_map := gql.pack_property_map(names, frames);
    a gql.graphid;
    e gql.graphid;
    q text;
    r record;
    detail text;
BEGIN
    INSERT INTO record_bounds._ids(kind) VALUES ('n') RETURNING id INTO a;
    INSERT INTO record_bounds.nodes(id, labels, properties) VALUES (a, ARRAY['L'], props);
    INSERT INTO record_bounds._ids(kind) VALUES ('e') RETURNING id INTO e;
    INSERT INTO record_bounds.edges(id, source, target, label, properties) VALUES (e,a,a,'E',props);
    -- Every failing request below needs the same stored node and edge.
    COMMIT;
    FOR i IN 1..cardinality(names) LOOP
        q := format('MATCH (p:L)-[e:E]->() RETURN p.%1$s AS x, e.%1$s AS y', names[i]);
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(q))
            = ARRAY['GA04@1'], q;
        SELECT * INTO STRICT r FROM gql.request(q) AS t(x gql.property_scalar, y gql.property_scalar);
        ASSERT gql.property_scalar_send(r.x) IS NOT DISTINCT FROM gql.property_scalar_send(frames[i])
           AND gql.property_scalar_send(r.y) IS NOT DISTINCT FROM gql.property_scalar_send(frames[i]), q;
    END LOOP;
    -- §24.2(3) also covers the extra exact numeric tag. Check both
    -- limits together and preserve scale even when every fraction digit is zero.
    ASSERT (SELECT scale(u.exact) = 16383 AND u.exact < 0
            AND length(u.exact::text) = 131072 + 16383 + 2
            FROM gql.unpack_numeric_scalar(frames[12]) AS u);
    ASSERT (SELECT scale(u.exact) = 16383 AND u.exact = 1
            FROM gql.unpack_numeric_scalar(frames[14]) AS u);
    ASSERT (SELECT ok FROM gql.request($q$
        MATCH (p:L)-[e:E]->() RETURN p.max_decimal < e.negative_big
            AND p.min_fraction > 0 AND e.min_fraction < p.tiny_f
            AND p.trailing_zeros = 1 AND p.bool_f IS FALSE AS ok
    $q$) AS t(ok boolean));
    FOREACH q IN ARRAY ARRAY['', '-', '.1', '1.', '1.0.', '01', '-01', '+1', '1e2',
                               '1.a', 'NaN', 'Infinity', repeat('9',131073),
                               '0.' || repeat('9',16384)] LOOP
        BEGIN
            PERFORM (decode('15','hex') || convert_to(q,'UTF8'))::text::gql.property_scalar;
            RAISE EXCEPTION 'accepted malformed exact scalar of length %', length(q);
        EXCEPTION WHEN invalid_binary_representation THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM gql.pack_property_map(ARRAY['invalid'], ARRAY[gql.pack_null_parameter('numeric')]);
        RAISE EXCEPTION 'stored a typed null parameter as a property';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    -- §20.23 GR2 and §20.24 GR1. Character counts include embedded U+0000.
    ASSERT (SELECT ok FROM gql.request($q$
        MATCH (p:L)-[e:E]->() RETURN CHAR_LENGTH(p.empty_s) = 0
            AND CHAR_LENGTH(p.chars_s || ' ') = 131072
            AND RIGHT(e.chars_s, 1) = '\u0000' AND LEFT(p.chars_s, 0) = e.empty_s
            AND (p.chars_s || e.null_s) IS NULL AS ok
    $q$) AS t(ok boolean));
    BEGIN
        PERFORM FROM gql.request('MATCH (p:L) RETURN CHAR_LENGTH(p.chars_s || ''x'') AS n') AS t(n integer);
        RAISE EXCEPTION 'accepted overlong string';
    EXCEPTION WHEN string_data_right_truncation THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail LIKE 'Status: error: %', detail;
    END;
    ROLLBACK;

    -- §20.24 GR2–3. NFD and case mapping both expand these inputs
    -- to exactly 131072 characters. Only a fold may trim a trailing space.
    ASSERT (SELECT ok FROM gql.request($q$
        MATCH (p:L)-[e:E]->() RETURN CHAR_LENGTH(UPPER(p.expand_s)) = 131072
            AND CHAR_LENGTH(UPPER(e.expand_s || ' ')) = 131072
            AND CHAR_LENGTH(LOWER(p.lower_s)) = 131072
            AND CHAR_LENGTH(NORMALIZE(e.decompose_s, NFD)) = 131072
            AND NORMALIZE(p.null_s, NFD) IS NULL AND UPPER(e.null_s) IS NULL AS ok
    $q$) AS t(ok boolean));
    FOREACH q IN ARRAY ARRAY[
        $q$UPPER(p.expand_s || 'x')$q$, $q$LOWER(e.lower_s || '\u0000')$q$,
        $q$NORMALIZE(p.decompose_s || ' ', NFD)$q$,
        $q$NORMALIZE(e.decompose_s || '\u0000', NFKD)$q$
    ] LOOP
        BEGIN
            PERFORM FROM gql.request('MATCH (p:L)-[e:E]->() RETURN CHAR_LENGTH(' || q || ') AS n')
                AS t(n integer);
            RAISE EXCEPTION 'accepted an overlong transformation %', q;
        EXCEPTION WHEN string_data_right_truncation THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - string data, right truncation', q || detail;
        END;
        ROLLBACK;
    END LOOP;

    -- §20.21 GR6. The exact result lies outside the supported finite
    -- interval even though nearest-even rounding returns the endpoint.
    FOREACH q IN ARRAY ARRAY[
        'p.large_f + 1', 'p.minus_f - 1', '1e0 + p.large_f', '1e0 - p.minus_f',
        'p.large_f + 1.0', 'p.minus_f - 1.0',
        'p.large_f * p.factor_up', 'p.minus_f / p.factor_down',
        '1.7555597020139804e306 * 1.0239999999999999e2',
        'p.tiny_f * p.factor_down', 'p.tiny_f / p.factor_up'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request('MATCH (p:L) RETURN (' || q || ') IS NULL AS hit') AS t(hit boolean);
            RAISE EXCEPTION 'accepted out-of-range FLOAT result for %', q;
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail LIKE 'Status: error: %', q || detail;
        END;
        ROLLBACK;
    END LOOP;
    ASSERT (SELECT ok FROM gql.request($q$
        MATCH (p:L) RETURN p.large_f + 0 = p.large_f AND p.large_f - 1 = p.large_f
          AND p.minus_f + 1.0 = p.minus_f AND p.large_f * 1.0 = p.large_f
          AND p.minus_f / 1.0 = p.minus_f AND p.large_f * p.factor_down = p.large_f
          AND p.tiny_f * p.factor_up = p.tiny_f AND p.large_f * 1e0 = p.large_f
          AND p.minus_f / 1e0 = p.minus_f AND p.large_f + p.minus_f = 0 AS ok
    $q$) AS t(ok boolean));
    DELETE FROM record_bounds.edges WHERE id OPERATOR(gql.=) e;
    DELETE FROM record_bounds.nodes WHERE id OPERATOR(gql.=) a;
END $bounds$;
-- §24.2(3), §4.16.5.1–2. Exact properties have decimal digits and scale.
-- The SQL carrier does not imply support for GV17 declarations. GD01
-- writes here exercise the same storage as the minimum-profile reads.
DO $decimal$
DECLARE
    spelling text;
    frame gql.property_scalar;
    args gql.parameter[];
    r record;
    large gql.property_scalar;
    tiny gql.property_scalar;
    readback text := 'MATCH (p:Item)-[e:Price]->() RETURN p.amount AS x, e.amount AS y';
BEGIN
    FOREACH spelling IN ARRAY ARRAY['0', '0.000', '1', '-0.0100', '9007199254740993.12500',
            repeat('9',131072), '-' || repeat('9',131072) || '.' || repeat('9',16383),
            '0.' || repeat('0',16382) || '1'] LOOP
        frame := gql.pack_property_scalar(spelling::numeric);
        ASSERT gql.property_scalar_send(frame) = decode('15','hex') || convert_to(spelling,'UTF8');
        ASSERT gql.property_scalar_send(frame) = gql.property_scalar_send(gql.pack_exact_scalar(spelling::numeric));
        SELECT * INTO STRICT r FROM gql.unpack_numeric_scalar(frame::text::gql.property_scalar);
        ASSERT r.exact::text = spelling AND r.approximate IS NULL;
        args := ARRAY[ROW('x',frame)::gql.parameter];
        ASSERT (SELECT x::text = spelling FROM gql.request('RETURN $x AS x',args) AS t(x numeric));
        ASSERT (SELECT x::text = spelling FROM gql.query_typed(
            'record_bounds','RETURN $x AS x',args) AS t(x numeric));
    END LOOP;
    -- A numerically small decimal is still an exact frame. The four-field
    -- decoder must not silently retype it or diagnose a range violation.
    BEGIN
        PERFORM gql.unpack_property_scalar(gql.pack_exact_scalar(1.000::numeric));
        RAISE EXCEPTION 'unpacked an exact decimal through the integer decoder';
    EXCEPTION WHEN datatype_mismatch THEN
        ASSERT SQLERRM = 'unpack_property_scalar does not accept GQL exact numeric frames';
    END;
    FOREACH spelling IN ARRAY ARRAY['NaN','Infinity','-Infinity'] LOOP
        BEGIN
            PERFORM gql.pack_exact_scalar(spelling::numeric);
            RAISE EXCEPTION 'nonfinite exact value accepted';
        EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
        END;
    END LOOP;
    large := gql.pack_exact_scalar(('-' || repeat('9',131072) || '.' || repeat('9',16383))::numeric);
    tiny := gql.pack_exact_scalar(('0.' || repeat('0',16382) || '1')::numeric);
    args := ARRAY[ROW('a',large)::gql.parameter, ROW('b',tiny)::gql.parameter];
    PERFORM gql.request('INSERT (:Item {amount: $a})-[:Price {amount: $b}]->(:TargetNode)',args);
    SELECT * INTO STRICT r FROM gql.request(readback) AS t(x gql.property_scalar,y gql.property_scalar);
    ASSERT gql.property_scalar_send(r.x) = gql.property_scalar_send(large)
       AND gql.property_scalar_send(r.y) = gql.property_scalar_send(tiny);
    -- Both right-hand sides must see the old map before either write.
    PERFORM gql.request('MATCH (p:Item)-[e:Price]->() SET p.amount = e.amount, e.amount = p.amount');
    PERFORM gql.request('MATCH (p:Item)-[e:Price]->() SET p.extra = $a, e.extra = $b',args);
    PERFORM gql.request('MATCH (p:Item)-[e:Price]->() REMOVE p.extra, e.extra');
    SELECT * INTO STRICT r FROM gql.request(readback) AS t(x gql.property_scalar,y gql.property_scalar);
    ASSERT gql.property_scalar_send(r.x) = gql.property_scalar_send(tiny)
       AND gql.property_scalar_send(r.y) = gql.property_scalar_send(large);
    PERFORM gql.request('MATCH (p:Item)-[e:Price]->() SET p = {amount: $x}, e = {amount: $x}',
        ARRAY[ROW('x',gql.pack_exact_scalar(1.000::numeric))::gql.parameter]);
    SELECT * INTO STRICT r FROM gql.request(readback) AS t(x gql.property_scalar,y gql.property_scalar);
    ASSERT gql.property_scalar_send(r.x) = decode('15312e303030','hex')
       AND gql.property_scalar_send(r.y) = decode('15312e303030','hex');
    PERFORM gql.request('MATCH (p:Item)-[e:Price]->() SET p.amount = $x, e.amount = $x',
        ARRAY[ROW('x',gql.pack_null_parameter('numeric',16383))::gql.parameter]);
    ASSERT (SELECT gql._property_map_has_key(properties,'amount')
            AND gql.get_property_scalar(properties,'amount') IS NULL
            FROM record_bounds.nodes WHERE labels = ARRAY['Item']);
    ASSERT (SELECT gql._property_map_has_key(properties,'amount')
            AND gql.get_property_scalar(properties,'amount') IS NULL
            FROM record_bounds.edges WHERE label = 'Price');
END $decimal$;
SELECT gql.request('SESSION CLOSE');
SELECT gql.request('DROP GRAPH record_bounds');
SELECT 'open graph property boundaries checked';
DROP EXTENSION pg_gql;
SELECT 'record codec checks passed';
