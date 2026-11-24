CREATE EXTENSION pg_gql;

SELECT gql.version() = extversion AS library_matches_extension
FROM pg_catalog.pg_extension
WHERE extname = 'pg_gql';

DROP EXTENSION pg_gql;
