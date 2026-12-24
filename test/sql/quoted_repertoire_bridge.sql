-- SPDX-License-Identifier: MIT
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;
CREATE FUNCTION pg_temp.tokens(text,boolean) RETURNS text
AS '$libdir/pg_gql','pg_gql_test_literal_tokens' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.expression(text) RETURNS text
AS '$libdir/pg_gql','pg_gql_test_expression_syntax' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.expression(text,boolean) RETURNS text
AS '$libdir/pg_gql','pg_gql_test_expression_syntax' LANGUAGE C STRICT;
CREATE TEMP TABLE repertoire_evidence
    (context text, codepoint integer, form text, source text, tokens text,
     token_state text, syntax text, syntax_state text, public_value text,
     public_state text, free_flags integer, graph_flags integer, server_num integer,
     unicode_version text);
BEGIN;
SELECT gql.request('CREATE GRAPH repertoire_probe ANY');
DO $repertoire$
DECLARE
    item record;
    context text;
    delim text;
    spelling text;
    q text;
    tokens text;
    syntax text;
    value text;
    token_state text;
    syntax_state text;
    public_state text;
    nf integer;
    gf integer;
BEGIN
    FOR item IN
        SELECT n AS cp,'raw' AS form FROM generate_series(32,126) AS n
        UNION ALL SELECT n,'raw' FROM unnest(ARRAY[233,128512,9,10,65279,888]) AS n
        UNION ALL SELECT n,'escape' FROM unnest(ARRAY[9,10,65279,888]) AS n
        UNION ALL VALUES (47,'comment'),(0,'split'),(0,'escape-gap')
    LOOP
        FOR context IN SELECT unnest(ARRAY['string-single','string-double',
                                          'identifier-accent','identifier-double'])
        LOOP
            delim := CASE context WHEN 'string-single' THEN chr(39)
                       WHEN 'identifier-accent' THEN chr(96) ELSE chr(34) END;
            IF item.form='comment' THEN
                spelling := '/*x*/';
            ELSIF item.form='split' THEN
                spelling := delim||' '||delim;
            ELSIF item.form='escape-gap' THEN
                spelling := '\ t';
            ELSIF item.form='escape' THEN
                spelling := '\u'||lpad(to_hex(item.cp),4,'0');
            ELSIF chr(item.cp)=delim THEN
                spelling := delim||delim;
            ELSIF item.cp=92 THEN
                spelling := '\\';
            ELSE
                spelling := chr(item.cp);
            END IF;
            IF context LIKE 'string-%' THEN
                q := 'RETURN '||delim||'x'||spelling||'y'||delim||' AS v';
            ELSE
                q := 'RETURN TRUE AS '||delim||'x'||spelling||'y'||delim;
            END IF;
            tokens := NULL; syntax := NULL; value := NULL; nf := NULL; gf := NULL;
            token_state := '00000'; syntax_state := '00000'; public_state := '00000';
            BEGIN
                tokens := pg_temp.tokens(q,true);
            EXCEPTION WHEN SQLSTATE '42000' THEN token_state := SQLSTATE;
            END;
            BEGIN
                IF context LIKE 'string-%' THEN
                    syntax := pg_temp.expression(q);
                ELSE
                    syntax := pg_temp.expression(q,true);
                END IF;
            EXCEPTION WHEN SQLSTATE '42000' THEN syntax_state := SQLSTATE;
            END;
            BEGIN
                IF context LIKE 'string-%' THEN
                    SELECT encode(convert_to(v,'UTF8'),'hex')
                    INTO STRICT value FROM gql.request(q) AS t(v text);
                ELSE
                    SELECT v::text INTO STRICT value FROM gql.request(q) AS t(v boolean);
                END IF;
                SELECT count(*) INTO nf FROM gql.flag(q);
                SELECT count(*) INTO gf FROM gql.flag(q,'repertoire_probe');
            EXCEPTION WHEN SQLSTATE '42000' THEN public_state := SQLSTATE;
            END;
            INSERT INTO repertoire_evidence VALUES
                (context,item.cp,item.form,q,tokens,token_state,syntax,syntax_state,
                 value,public_state,nf,gf,current_setting('server_version_num')::integer,
                 unicode_version());
        END LOOP;
    END LOOP;
END $repertoire$;
\echo QUOTED_REPERTOIRE_BEGIN
COPY (SELECT * FROM repertoire_evidence ORDER BY context,codepoint,form)
    TO STDOUT WITH CSV HEADER;
\echo QUOTED_REPERTOIRE_END
ROLLBACK;
