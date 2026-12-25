-- SPDX-License-Identifier: MIT
-- Exercise the installed extension, including comparisons inside a scan.
CREATE FUNCTION pg_temp.uca_versions() RETURNS text[]
AS '$libdir/pg_gql', 'pg_gql_test_uca_versions' LANGUAGE C STRICT;
SET jit_above_cost = 0;
SET jit_inline_above_cost = 0;
DO $$
DECLARE
    expected text[];
    matches integer;
BEGIN
    CASE current_setting('server_version_num')::integer / 10000
        WHEN 18 THEN expected := ARRAY['76.1', '16.0', '16.0', '46.0'];
        WHEN 19 THEN expected := ARRAY['78.3', '17.0', '17.0', '48.0'];
        ELSE RAISE EXCEPTION 'unsupported PostgreSQL major';
    END CASE;
    IF pg_temp.uca_versions() IS DISTINCT FROM expected OR unicode_version() IS DISTINCT FROM expected[2] THEN
        RAISE EXCEPTION 'unexpected ICU and server Unicode versions: %, %', pg_temp.uca_versions(), unicode_version();
    END IF;
    SELECT count(*) INTO matches FROM generate_series(1, 4) AS t(i)
    WHERE gql.uca_compare(gql.pack_property_scalar(convert_to(chr(i + 96), 'UTF8')),
                          gql.pack_property_scalar('\x63'::bytea)) = -1;
    IF matches <> 2 THEN
        RAISE EXCEPTION 'unexpected UCA result count: %', matches;
    END IF;
END $$;
