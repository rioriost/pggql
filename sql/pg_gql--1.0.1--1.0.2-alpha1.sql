-- SPDX-License-Identifier: MIT
\echo Use "ALTER EXTENSION pg_gql UPDATE TO '1.0.2-alpha1'" to load this file. \quit

CREATE FUNCTION gql._wide_exact_from_numeric(pg_catalog.numeric)
RETURNS pg_catalog.bytea
AS 'MODULE_PATHNAME', 'pg_gql_wide_exact_from_numeric'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._wide_exact_multiply(pg_catalog.bytea, pg_catalog.bytea)
RETURNS pg_catalog.bytea
AS 'MODULE_PATHNAME', 'pg_gql_wide_exact_multiply'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._wide_exact_add(pg_catalog.bytea, pg_catalog.bytea, pg_catalog.bool)
RETURNS pg_catalog.bytea
AS 'MODULE_PATHNAME', 'pg_gql_wide_exact_add'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._wide_exact_divide(pg_catalog.bytea, pg_catalog.bytea)
RETURNS pg_catalog.bytea
AS 'MODULE_PATHNAME', 'pg_gql_wide_exact_divide'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._wide_exact_to_numeric(pg_catalog.bytea)
RETURNS pg_catalog.numeric
AS 'MODULE_PATHNAME', 'pg_gql_wide_exact_to_numeric'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._wide_exact_to_float8(pg_catalog.bytea)
RETURNS pg_catalog.float8
AS 'MODULE_PATHNAME', 'pg_gql_wide_exact_to_float8'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._wide_float_arithmetic(pg_catalog.bytea, pg_catalog.float8, pg_catalog.int4, pg_catalog.bool)
RETURNS pg_catalog.float8
AS 'MODULE_PATHNAME', 'pg_gql_wide_float_arithmetic'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._wide_exact_replay(pg_catalog.bytea, pg_catalog.bytea[], pg_catalog.bytea[])
RETURNS pg_catalog.bytea
AS 'MODULE_PATHNAME', 'pg_gql_wide_exact_replay'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._wide_float_replay(pg_catalog.bytea, pg_catalog.bytea[], pg_catalog.bytea[])
RETURNS pg_catalog.float8
AS 'MODULE_PATHNAME', 'pg_gql_wide_float_replay'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._deferred_float(pg_catalog.bytea, pg_catalog.record,
    pg_catalog.jsonb[], pg_catalog.bytea[])
RETURNS pg_catalog.float8
AS 'MODULE_PATHNAME', 'pg_gql_deferred_float'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._deferred_exact(pg_catalog.bytea, pg_catalog.record,
    pg_catalog.jsonb[], pg_catalog.bytea[])
RETURNS pg_catalog.bytea
AS 'MODULE_PATHNAME', 'pg_gql_deferred_exact'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._wide_number_step(pg_catalog.bytea, pg_catalog.bytea, pg_catalog.int4,
    pg_catalog.bool, pg_catalog.bool)
RETURNS pg_catalog.bytea
AS 'MODULE_PATHNAME', 'pg_gql_wide_number_step'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._wide_number_compare(pg_catalog.bytea, pg_catalog.bytea)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_wide_number_compare'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql._wide_exact_compare(pg_catalog.bytea, pg_catalog.bytea)
RETURNS pg_catalog.int4
AS 'MODULE_PATHNAME', 'pg_gql_wide_exact_compare'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION gql.flag(p_statement pg_catalog.text, p_working_graph pg_catalog.text)
RETURNS TABLE (feature_id pg_catalog.text, character_position pg_catalog.int4)
AS 'MODULE_PATHNAME', 'pg_gql_flag'
LANGUAGE C STABLE PARALLEL RESTRICTED
SET search_path = pg_catalog, gql, pg_temp;

COMMENT ON FUNCTION gql.flag(pg_catalog.text, pg_catalog.text) IS
    'Report GQL features using the named initial graph to resolve supported comparison operand and sort key types';

-- Some working builds added these helpers while still reporting 1.0.1.
-- Keep their settings if they belong to this extension.
DO $cast_helpers$
DECLARE
    helper record;
BEGIN
    FOR helper IN SELECT * FROM (VALUES
        ('gql._numeric_cast_value(gql.property_scalar)', 'pg_gql_numeric_cast_value'),
        ('gql._unsigned_numeric_cast_value(gql.property_scalar)', 'pg_gql_unsigned_numeric_cast_value')
    ) AS helpers(signature, symbol)
    LOOP
        IF NOT EXISTS (
            SELECT FROM pg_catalog.pg_depend AS d
            JOIN pg_catalog.pg_extension AS e ON e.oid = d.refobjid
            WHERE d.classid = 'pg_catalog.pg_proc'::pg_catalog.regclass
              AND d.objid = pg_catalog.to_regprocedure(helper.signature)
              AND d.refclassid = 'pg_catalog.pg_extension'::pg_catalog.regclass
              AND e.extname = 'pg_gql' AND d.deptype = 'e'
        ) THEN
            EXECUTE pg_catalog.format($ddl$
                CREATE FUNCTION %s
                RETURNS pg_catalog.numeric
                AS 'MODULE_PATHNAME', %L
                LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE
            $ddl$, helper.signature, helper.symbol);
        END IF;
    END LOOP;
END
$cast_helpers$;

-- Request-generated calls carry a diagnostic identifier. The older SQL
-- signatures continue to report their own SQL errors and warnings.
CREATE FUNCTION gql._set_function_operand(pg_catalog.anyelement, pg_catalog.bool, pg_catalog.int8)
RETURNS pg_catalog.anyelement
AS 'MODULE_PATHNAME', 'pg_gql_set_function_operand'
LANGUAGE C VOLATILE PARALLEL RESTRICTED;

CREATE FUNCTION gql._avg_exact_step(pg_catalog.internal, pg_catalog.numeric, pg_catalog.int4, pg_catalog.int8)
RETURNS pg_catalog.internal
AS 'MODULE_PATHNAME', 'pg_gql_avg_exact_step'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

-- Keep these three overloads in the backend that owns the request.
-- Partial aggregation replaces the final arguments with a transition
-- state and would discard the diagnostic identifier.
CREATE AGGREGATE gql._avg_exact(pg_catalog.numeric, pg_catalog.int4, pg_catalog.int8) (
    SFUNC = gql._avg_exact_step,
    STYPE = pg_catalog.internal,
    FINALFUNC = gql._avg_exact_final,
    PARALLEL = RESTRICTED
);

CREATE FUNCTION gql._request_sum_step(pg_catalog.internal, pg_catalog.numeric, pg_catalog.int8)
RETURNS pg_catalog.internal
AS 'MODULE_PATHNAME', 'pg_gql_request_sum_step'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE gql._request_sum_numeric(pg_catalog.numeric, pg_catalog.int8) (
    SFUNC = gql._request_sum_step,
    STYPE = pg_catalog.internal,
    SSPACE = 128,
    FINALFUNC = gql._request_sum_numeric_final,
    PARALLEL = RESTRICTED
);

CREATE AGGREGATE gql._request_sum_int4(pg_catalog.numeric, pg_catalog.int8) (
    SFUNC = gql._request_sum_step,
    STYPE = pg_catalog.internal,
    SSPACE = 128,
    FINALFUNC = gql._request_sum_int4_final,
    PARALLEL = RESTRICTED
);

CREATE FUNCTION gql._request_exact_arithmetic(pg_catalog.numeric, pg_catalog.numeric,
    pg_catalog.int4, pg_catalog.int8)
RETURNS pg_catalog.numeric
AS 'MODULE_PATHNAME', 'pg_gql_request_exact_arithmetic'
LANGUAGE C IMMUTABLE STRICT PARALLEL RESTRICTED;

CREATE FUNCTION gql._request_float_arithmetic(pg_catalog.float8, pg_catalog.float8,
    pg_catalog.int4, pg_catalog.int8)
RETURNS pg_catalog.float8
AS 'MODULE_PATHNAME', 'pg_gql_request_float_arithmetic'
LANGUAGE C IMMUTABLE STRICT PARALLEL RESTRICTED;
