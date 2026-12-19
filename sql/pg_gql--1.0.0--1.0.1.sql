-- SPDX-License-Identifier: MIT
-- Also used for fresh installs, following the 1.0.0 base script.

\echo Use "ALTER EXTENSION pg_gql UPDATE TO '1.0.1'" to load this file. \quit

-- RC2 and previously upgraded catalogs have the same version as GA but
-- can lack the exact overloads. CREATE OR REPLACE would reset the cost and
-- per-function settings of existing GA functions. Skip only members of this
-- extension. A conflicting user function must still fail the update.
DO $overloads$
DECLARE
    signature text;
BEGIN
    FOREACH signature IN ARRAY ARRAY['gql.pack_property_scalar(pg_catalog.int8)',
                                     'gql.pack_property_scalar(pg_catalog.numeric)']
    LOOP
        IF NOT EXISTS (
            SELECT FROM pg_catalog.pg_depend AS d
            JOIN pg_catalog.pg_extension AS e ON e.oid = d.refobjid
            WHERE d.classid = 'pg_catalog.pg_proc'::pg_catalog.regclass
              AND d.objid = pg_catalog.to_regprocedure(signature)
              AND d.refclassid = 'pg_catalog.pg_extension'::pg_catalog.regclass
              AND e.extname = 'pg_gql' AND d.deptype = 'e'
        ) THEN
            EXECUTE pg_catalog.format($ddl$
                CREATE FUNCTION %s
                RETURNS gql.property_scalar
                AS 'MODULE_PATHNAME', 'pg_gql_pack_property_scalar'
                LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE
            $ddl$, signature);
        END IF;
    END LOOP;

    -- Refresh only obsolete package comments, preserving local descriptions.
    IF pg_catalog.obj_description('gql.pack_exact_scalar(pg_catalog.numeric)'::pg_catalog.regprocedure,
                                  'pg_proc') =
       'Lossless exact numeric carrier for gql.request parameters; not a stored property value' THEN
        COMMENT ON FUNCTION gql.pack_exact_scalar(pg_catalog.numeric) IS
            'Lossless exact numeric carrier for GQL parameters and property values';
    END IF;
    IF pg_catalog.obj_description('gql.version()'::pg_catalog.regprocedure, 'pg_proc') =
       'Loaded pggql library version; GQL execution is not implemented' THEN
        COMMENT ON FUNCTION gql.version() IS 'Version of the loaded pg_gql shared library';
    END IF;
END
$overloads$;

-- Re-adding overloads cannot rebind expressions that PostgreSQL stored with
-- implicit float8 casts. Intentional float8 callers have the same dependency,
-- so report candidates and leave the owner's expressions intact.
DO $audit$
BEGIN
    IF EXISTS (
        SELECT FROM pg_catalog.pg_depend
        WHERE refclassid = 'pg_catalog.pg_proc'::pg_catalog.regclass
          AND refobjid = 'gql.pack_property_scalar(pg_catalog.float8)'::pg_catalog.regprocedure
          AND deptype = 'n'
    ) THEN
        RAISE WARNING 'stored expressions still depend on gql.pack_property_scalar(float8)'
            USING HINT = 'Review pg_depend as described in the upgrade guide. Recreate unintended casts from the original DDL before writing new data.';
    END IF;
END
$audit$;

-- CAST and closed graph CHECK constraints share the same domain checks.
CREATE FUNCTION gql._check_type_bounds(anyelement, integer, integer, integer)
RETURNS anyelement
AS 'MODULE_PATHNAME', 'pg_gql_check_type_bounds'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._assign_scalar(gql.property_scalar, integer[])
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_assign_scalar'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._assign_components(gql.property_scalar[], integer[])
RETURNS gql.property_scalar[]
AS 'MODULE_PATHNAME', 'pg_gql_assign_components'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

-- Keep wall-clock fields and displacement together until the SQL boundary.
-- PostgreSQL timestamptz alone has already discarded the original offset.
CREATE FUNCTION gql._temporal_value(val jsonb, src text, dst text, stz text,
                                    delta interval DEFAULT interval '0')
RETURNS jsonb
LANGUAGE plpgsql STABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog
SET DateStyle = 'ISO, YMD'
AS $$
DECLARE
    spelling text := btrim(val #>> '{}');
    zone_part text;
    t time;
    d date;
    dt timestamp;
    shift interval;
BEGIN
    IF spelling IS NULL THEN
        RETURN NULL;
    END IF;
    IF src = 'text' THEN
        src := dst;
    END IF;
    IF src IN ('timetz','timestamptz') THEN
        zone_part := substring(spelling FROM '([Zz]|[+-][0-9]{2}(:?[0-9]{2})?)$');
        IF zone_part IS NULL THEN
            RAISE EXCEPTION 'missing GQL time zone displacement' USING ERRCODE = '22007';
        END IF;
        spelling := left(spelling, -length(zone_part));
        IF zone_part IN ('Z','z') THEN
            zone_part := '+00:00';
        ELSIF length(zone_part) = 3 THEN
            zone_part := zone_part || ':00';
        ELSIF length(zone_part) = 5 THEN
            zone_part := left(zone_part,3) || ':' || right(zone_part,2);
        END IF;
        IF right(zone_part,2)::int >= 60 OR substring(zone_part,2,2)::int > 14 OR
           (substring(zone_part,2,2) = '14' AND right(zone_part,2) <> '00') THEN
            RAISE EXCEPTION 'invalid GQL time zone displacement' USING ERRCODE = '22007';
        END IF;
        -- TIME WITH TIME ZONE preserves signed sub-hour displacements.
        shift := make_interval(secs => date_part('timezone', ('00:00:00' || zone_part)::timetz));
    END IF;
    IF spelling !~ '^[0-9][0-9:Tt .-]*$' THEN
        RAISE EXCEPTION 'invalid GQL temporal value' USING ERRCODE = '22007';
    END IF;
    IF src IN ('timestamp','timestamptz') THEN
        dt := spelling::timestamp + delta;
        d := dt::date;
        t := dt::time;
    ELSIF src IN ('time','timetz') THEN
        t := spelling::time;
        d := (statement_timestamp() AT TIME ZONE 'UTC' +
              make_interval(secs => date_part('timezone', ('00:00:00' || stz)::timetz)))::date;
    ELSIF src = 'date' THEN
        d := spelling::date;
        t := time '00:00:00';
    ELSE
        RAISE EXCEPTION 'invalid GQL temporal source' USING ERRCODE = '42000';
    END IF;
    IF dst = 'date' AND src NOT IN ('time','timetz') THEN
        RETURN to_jsonb(d);
    ELSIF dst IN ('time','timetz') AND src <> 'date' THEN
        IF dst = 'time' THEN
            RETURN to_jsonb(t + coalesce(shift, interval '0'));
        END IF;
        RETURN to_jsonb(t::text || coalesce(zone_part, stz));
    ELSIF dst IN ('timestamp','timestamptz') THEN
        IF dst = 'timestamp' THEN
            -- §20.8 converts a zoned TIME before attaching today's date.
            -- A zoned DATETIME instead shifts the entire date and time.
            IF src = 'timetz' THEN
                RETURN to_jsonb(d + (t + shift));
            END IF;
            RETURN to_jsonb((d + t) + coalesce(shift, interval '0'));
        END IF;
        RETURN to_jsonb((to_jsonb(d + t) #>> '{}') || coalesce(zone_part, stz));
    END IF;
    RAISE EXCEPTION 'invalid GQL temporal destination' USING ERRCODE = '42000';
EXCEPTION WHEN datetime_field_overflow OR invalid_datetime_format OR invalid_time_zone_displacement_value THEN
    RAISE EXCEPTION 'invalid GQL temporal value' USING ERRCODE = '22007';
END
$$;

CREATE FUNCTION gql._check_path_states(bigint, bigint)
RETURNS boolean
AS 'MODULE_PATHNAME', 'pg_gql_check_path_states'
LANGUAGE C VOLATILE STRICT PARALLEL RESTRICTED;

CREATE FUNCTION gql._assign_tree(gql.property_scalar[], integer[],
    OUT frames gql.property_scalar[], OUT tags integer[])
RETURNS record
AS 'MODULE_PATHNAME', 'pg_gql_assign_tree'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._check_assignment(anyelement, boolean, boolean)
RETURNS anyelement
AS 'MODULE_PATHNAME', 'pg_gql_check_assignment'
LANGUAGE C STABLE PARALLEL UNSAFE;

CREATE FUNCTION gql._check_type_bounds(anyelement, integer[])
RETURNS anyelement
AS 'MODULE_PATHNAME', 'pg_gql_check_type_bounds'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.property_satisfies(jsonb, regtype, boolean, integer, integer, integer)
RETURNS boolean
AS 'MODULE_PATHNAME', 'pg_gql_property_satisfies'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

-- IS TYPED must inspect the original value, including its numeric family.
CREATE FUNCTION gql._scalar_is_typed(gql.property_scalar, integer, integer[])
RETURNS boolean
AS 'MODULE_PATHNAME', 'pg_gql_scalar_is_typed'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._property_frame_to_jsonb(gql.property_scalar)
RETURNS pg_catalog.jsonb
AS 'MODULE_PATHNAME', 'pg_gql_property_frame_to_jsonb'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._scalar_group_key(gql.property_scalar)
RETURNS bytea
AS 'MODULE_PATHNAME', 'pg_gql_scalar_group_key'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._tagged_extremum_trans(jsonb, jsonb, boolean)
RETURNS jsonb
AS 'MODULE_PATHNAME', 'pg_gql_tagged_extremum'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE AGGREGATE gql._tagged_extremum(jsonb, boolean) (
    SFUNC = gql._tagged_extremum_trans,
    STYPE = jsonb,
    PARALLEL = SAFE
);

CREATE FUNCTION gql._merge_property_maps(gql.property_map, gql.property_map)
RETURNS gql.property_map
AS 'MODULE_PATHNAME', 'pg_gql_merge_property_maps'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._apply_property_maps(gql.property_map, gql.property_map[], boolean[])
RETURNS gql.property_map
AS 'MODULE_PATHNAME', 'pg_gql_apply_property_maps'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._apply_property_maps(gql.property_map, gql.property_map[], boolean[], boolean)
RETURNS gql.property_map
AS 'MODULE_PATHNAME', 'pg_gql_apply_property_maps'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._property_map_has_key(gql.property_map, pg_catalog.text)
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'pg_gql_property_map_has_key'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql._reference_is_typed(gql.property_scalar, pg_catalog.text)
RETURNS pg_catalog.bool
AS 'MODULE_PATHNAME', 'pg_gql_reference_is_typed'
LANGUAGE C STABLE STRICT PARALLEL UNSAFE
SET search_path = pg_catalog, gql, pg_temp;

CREATE FUNCTION gql.revalidate_graph_type(pg_catalog.text)
RETURNS pg_catalog.void
AS 'MODULE_PATHNAME', 'pg_gql_revalidate_graph_type'
LANGUAGE C VOLATILE STRICT PARALLEL UNSAFE
SET search_path = pg_catalog, gql, pg_temp;

COMMENT ON FUNCTION gql.revalidate_graph_type(pg_catalog.text) IS
    'Rebuild and validate the node and edge CHECK constraints of a closed graph from its stored declaration';
