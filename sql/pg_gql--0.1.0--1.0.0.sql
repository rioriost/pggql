-- SPDX-License-Identifier: MIT
-- Upgrade script from pg_gql 0.1.0 to 1.0.0

\echo Use "ALTER EXTENSION pg_gql UPDATE TO '1.0.0'" to load this file. \quit

COMMENT ON EXTENSION pg_gql IS 'pggql ISO/IEC 39075:2024 GQL graph database extension';

CREATE FUNCTION gql.pack_property_scalar(pg_catalog.int8)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_pack_property_scalar'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

CREATE FUNCTION gql.pack_property_scalar(pg_catalog.numeric)
RETURNS gql.property_scalar
AS 'MODULE_PATHNAME', 'pg_gql_pack_property_scalar'
LANGUAGE C IMMUTABLE STRICT PARALLEL SAFE;

COMMENT ON FUNCTION gql.pack_exact_scalar(pg_catalog.numeric) IS
    'Lossless exact numeric carrier for GQL parameters and property values';
