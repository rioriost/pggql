-- SPDX-License-Identifier: MIT
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;
CREATE FUNCTION pg_temp.identifier_syntax(text, boolean) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_sort_syntax' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.identifier_tokens(text, boolean) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_literal_tokens' LANGUAGE C STRICT;
CREATE TEMP TABLE identifier_evidence
    (source text, tokens text, syntax text, public_values text,
     token_state text, syntax_state text, public_state text, feature_count bigint,
     server_version_num integer, unicode_version text);
BEGIN;
DO $identifiers$
DECLARE
    name text;
    reference text;
    q text;
    tokens text;
    syntax text;
    values boolean[];
    value boolean;
    token_state text;
    syntax_state text;
    public_state text;
    features bigint;
BEGIN
    FOR name,reference IN SELECT * FROM (VALUES
        ('a','a'),(U&'\03B1\0308',U&'\03B1\0308'),
        (U&'\+010940\0308',U&'\+010940\0308'),(U&'\0308a',U&'\0308a'),
        (U&'\03B1\0308','a'),(U&'\+010940\0308','a'),
        ('ABSTRACT','ABSTRACT'),('ABSTRACTx','ABSTRACTx')) AS cases(alias,reference)
    LOOP
        q := format('RETURN TRUE AS %s ORDER BY %s',name,reference);
        tokens := NULL; syntax := NULL; values := NULL; features := NULL;
        token_state := '00000'; syntax_state := '00000'; public_state := '00000';
        BEGIN
            tokens := pg_temp.identifier_tokens(q,true);
        EXCEPTION WHEN SQLSTATE '42000' THEN token_state := SQLSTATE;
        END;
        BEGIN
            syntax := pg_temp.identifier_syntax(q,true);
        EXCEPTION WHEN SQLSTATE '42000' THEN syntax_state := SQLSTATE;
        END;
        BEGIN
            values := ARRAY[]::boolean[];
            FOR value IN SELECT v FROM gql.request(q) AS t(v boolean) LOOP
                values := array_append(values,value);
            END LOOP;
            ASSERT values = ARRAY[true],q;
            SELECT count(*) INTO features FROM gql.flag(q);
            ASSERT features = 0,q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            values := NULL;
            public_state := SQLSTATE;
        END;
        INSERT INTO identifier_evidence
        VALUES (q,tokens,syntax,values::text,token_state,syntax_state,public_state,features,
                current_setting('server_version_num')::integer,unicode_version());
    END LOOP;
END $identifiers$;
\echo IDENTIFIER_EVIDENCE_BEGIN
COPY (SELECT * FROM identifier_evidence ORDER BY source COLLATE "C")
    TO STDOUT WITH CSV HEADER;
\echo IDENTIFIER_EVIDENCE_END
ROLLBACK;
