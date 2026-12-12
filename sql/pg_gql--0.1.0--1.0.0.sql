-- SPDX-License-Identifier: MIT
-- Upgrade script from pg_gql 0.1.0 to 1.0.0

\echo Use "ALTER EXTENSION pg_gql UPDATE TO '1.0.0'" to load this file. \quit

COMMENT ON EXTENSION pg_gql IS 'pggql ISO/IEC 39075:2024 GQL graph database extension';
