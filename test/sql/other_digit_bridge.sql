-- SPDX-License-Identifier: MIT
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;
CREATE FUNCTION pg_temp.digit_syntax(text) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_expression_syntax' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.digit_tokens(text, boolean) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_literal_tokens' LANGUAGE C STRICT;
CREATE TEMP TABLE other_digit_evidence
    (source text, syntax text, tokens text, public_value integer, feature_count bigint,
     server_version_num integer, unicode_version text);

BEGIN;
SELECT gql.request('CREATE GRAPH digit_bridge ANY');
SELECT gql.request('SESSION SET GRAPH digit_bridge');
DO $other_digit$
DECLARE
    q text;
    value jsonb;
BEGIN
    FOR q IN VALUES ('RETURN 5 AS v'), (U&'RETURN \0665 AS v'),
                    (U&'RETURN \+0104A5 AS v')
    LOOP
        SELECT v INTO STRICT value FROM gql.request(q) AS t(v jsonb);
        ASSERT value = '5'::jsonb, q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)), q;
        INSERT INTO other_digit_evidence
        SELECT q, pg_temp.digit_syntax(q), pg_temp.digit_tokens(q, true),
               (value::text)::integer, (SELECT count(*) FROM gql.flag(q)),
               current_setting('server_version_num')::integer, unicode_version();
    END LOOP;
    q := U&'RETURN \00B2 AS v';
    BEGIN
        PERFORM FROM gql.request(q) AS t(v jsonb);
        RAISE EXCEPTION 'accepted non-Nd numeric input %', q;
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
END $other_digit$;
\echo OTHER_DIGIT_EVIDENCE_BEGIN
COPY (SELECT * FROM other_digit_evidence ORDER BY source COLLATE "C")
    TO STDOUT WITH CSV HEADER;
\echo OTHER_DIGIT_EVIDENCE_END
ROLLBACK;
