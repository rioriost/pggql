-- SPDX-License-Identifier: MIT
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;
CREATE FUNCTION pg_temp.return_syntax(text, boolean) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_expression_syntax' LANGUAGE C STRICT;
CREATE TEMP TABLE return_alias_evidence
    (source text, syntax text, syntax_state text, public_values integer[],
     public_state text, feature_count bigint, graph_feature_count bigint,
     identity_ok boolean, server_version_num integer);
BEGIN;
SELECT gql.request('CREATE GRAPH return_alias_probe ANY');
SELECT gql.request('SESSION SET GRAPH return_alias_probe');
SELECT gql.request('INSERT (:N {k:7}),(:N {k:11}),(:Other {k:13})');
DO $return_alias$
DECLARE
    q text;
    syntax text;
    syntax_state text;
    public_state text;
    values integer[];
    ids gql.graphid[];
    wanted_ids gql.graphid[];
    features bigint;
    graph_features bigint;
    identity_ok boolean;
BEGIN
    SELECT array_agg(id ORDER BY id) INTO STRICT wanted_ids
    FROM return_alias_probe.nodes WHERE 'N'=ANY(labels);
    FOR q IN VALUES ('MATCH (n:N) RETURN n'), ('MATCH (n:N) RETURN n AS n'),
                    ('MATCH (n:N) RETURN TRUE')
    LOOP
        syntax := NULL; values := NULL; ids := NULL; identity_ok := NULL;
        features := NULL; graph_features := NULL;
        syntax_state := '00000'; public_state := '00000';
        BEGIN
            syntax := pg_temp.return_syntax(q,true);
            ASSERT syntax = 'VAR[n] AS n',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN syntax_state := SQLSTATE;
        END;
        BEGIN
            SELECT array_agg((gql.unpack_numeric_scalar(
                       gql.get_property_scalar((n).properties,'k'))).exact::integer
                       ORDER BY (gql.unpack_numeric_scalar(
                       gql.get_property_scalar((n).properties,'k'))).exact),
                   array_agg((n).id ORDER BY (n).id),
                   bool_and((n).graph='return_alias_probe' AND 'N'=ANY((n).labels))
            INTO STRICT values,ids,identity_ok
            FROM gql.request(q) AS t(n gql.typed_node_value);
            identity_ok := identity_ok AND ids=wanted_ids;
            ASSERT values=ARRAY[7,11] AND identity_ok,q;
            SELECT count(*) INTO features FROM gql.flag(q);
            SELECT count(*) INTO graph_features FROM gql.flag(q,'return_alias_probe');
            -- The initial named MATCH requires GA04 in both forms.
            -- RETURN's implicit alias must not add any diagnostic.
            ASSERT features=1 AND graph_features=1,q;
            ASSERT (SELECT feature_id='GA04' AND character_position=1 FROM gql.flag(q)),q;
            ASSERT (SELECT feature_id='GA04' AND character_position=1 FROM gql.flag(q,'return_alias_probe')),q;
        EXCEPTION WHEN SQLSTATE '42000' THEN public_state := SQLSTATE;
        END;
        ASSERT (q='MATCH (n:N) RETURN TRUE') =
               (syntax_state='42000' AND public_state='42000'),q;
        INSERT INTO return_alias_evidence
        VALUES (q,syntax,syntax_state,values,public_state,features,graph_features,
                identity_ok,current_setting('server_version_num')::integer);
    END LOOP;
END $return_alias$;
\echo RETURN_ALIAS_EVIDENCE_BEGIN
COPY (SELECT * FROM return_alias_evidence ORDER BY source COLLATE "C")
    TO STDOUT WITH CSV HEADER;
\echo RETURN_ALIAS_EVIDENCE_END
ROLLBACK;
