-- SPDX-License-Identifier: MIT
\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;

DO $$
DECLARE
    source text;
    detail text;
    expected text;
    q text := 'USE gr MATCH (a:S)-[e:R]->{1,2}(b) ';
    ordinary text := 'a GQL aggregate in an ordinary value expression requires a group binding';
BEGIN
    PERFORM gql.request('CREATE GRAPH gr ANY');
    PERFORM gql.request('USE gr INSERT (:S {i:1})-[:R {x:1}]->(:M {i:2})-[:R {x:2}]->(:T {i:3})');
    PERFORM gql.request('USE gr MATCH (a:S),(b:T) INSERT (a)-[:R {x:9}]->(b)');
    ASSERT current_setting('pg_gql.legacy_vertical_subexpressions') = 'off';

    -- §20.1 SR 7. Check the individual aggregate in its lexical scope
    -- before evaluating a row, a CASE arm, or the containing statement.
    FOR source, expected IN
        SELECT s, ordinary FROM (VALUES
            ('RETURN (SUM(1)) AS v'),
            ('RETURN (SUM(1)+2) AS v'),
            ('RETURN (COUNT(1)) = 1 AS v'),
            ('RETURN CASE WHEN TRUE THEN 1 ELSE COUNT(1) END AS v'),
            ('RETURN CASE 1 WHEN 2 THEN SUM(1 / 0) ELSE 0 END AS v'),
            ('RETURN CASE WHEN TRUE THEN SUM(1) ELSE 0 END AS v'),
            ('RETURN COALESCE(1,SUM(2)) AS v'),
            ('RETURN NULLIF(1,SUM(1)) AS v'),
            ('RETURN CAST(SUM(1) AS INT) AS v'),
            ('RETURN (PERCENTILE_DISC(1,0.5)) AS v'),
            ('RETURN [SUM(1)] AS v'),
            ('RETURN CARDINALITY([SUM(1)]) AS v'),
            ('RETURN SIZE(LIST[SUM(1)]) AS v'),
            ('RETURN VALUE { RETURN (SUM(1)) AS n } AS v'),
            ('RETURN (MIN(TRUE)) IS NULL AS v'),
            ('RETURN CASE WHEN TRUE THEN (SUM(1)=1) ELSE FALSE END AS v'),
            ('RETURN COALESCE(TRUE,SUM(1)=1) AS v'),
            ('RETURN CASE WHEN (COUNT(1)) = 1 THEN TRUE ELSE FALSE END AS v'),
            ('RETURN {a:SUM(1)} AS v'),
            ('RETURN LET x = SUM(1) IN 1 END AS v'),
            ('RETURN LET x = 1 IN SUM(1) END AS v'),
            ('LET x = SUM(1) RETURN 1 AS v'),
            ('FOR x IN [SUM(1)] RETURN x AS v'),
            ('RETURN EXISTS { RETURN (SUM(1)) AS c } AS v'),
            ('RETURN SUM(1) AS v NEXT RETURN (SUM(v)) AS v'),
            ('RETURN SUM(1) AS v ORDER BY (SUM(1))'),
            ('RETURN COUNT(*) AS v GROUP BY (SUM(1))'),
            ('SELECT (SUM(1)) AS v'),
            ('SELECT COALESCE(SUM(1),2) AS v FROM gr MATCH (n)'),
            ('SELECT COUNT(*) AS v FROM gr MATCH (n) HAVING (SUM(1))=1'),
            ('SELECT COUNT(*) AS v FROM gr MATCH (n) ORDER BY (SUM(1))'),
            ('USE gr MATCH (n:Missing) RETURN (COUNT(n.i)) AS v'),
            ('USE gr MATCH (n:S) SET n.i=SUM(1)'),
            (q || 'RETURN (SUM(1)) AS v LIMIT 0'),
            (q || 'RETURN (COUNT(a.i)) AS v'),
            (q || 'RETURN (COUNT(e.x)+SUM(1)) AS v'),
            (q || 'ORDER BY (SUM(1)) RETURN 1 AS v'),
            (q || 'WHERE SUM(1)=1 RETURN 1 AS v'),
            (q || 'RETURN TRUE AS v ORDER BY (SUM(1))')
        ) AS t(s)
        UNION ALL VALUES
            (q || 'MATCH (b)-[f:R]->{0,1}(c) RETURN (COUNT(e.x+f.x)) AS v',
             'a GQL horizontal aggregate must reference exactly one group variable'),
            ('RETURN (COUNT(*)) AS v', 'GQL COUNT(*) requires an aggregating value expression')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(v numeric);
            RAISE EXCEPTION 'ordinary aggregate accepted in %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM = expected AND detail = 'Status: error: syntax error or access rule violation',
                source || ' / ' || SQLERRM || ' / ' || coalesce(detail,'');
        END;
    END LOOP;

    -- Boolean grouping does not introduce a value expression. Neither
    -- arithmetic nor a fresh subquery inherits the ordinary operand.
    ASSERT (SELECT a AND b = 1 AND c = 3 AND d FROM gql.request(
        'RETURN (SUM(1)=1) AS a, CASE WHEN COUNT(*)=1 THEN 1 ELSE 0 END AS b,
                SUM(1)+2 AS c, (MIN(TRUE)) IS TRUE AS d')
        AS t(a boolean,b numeric,c numeric,d boolean));
    ASSERT (SELECT v FROM gql.request(
        'RETURN COALESCE(EXISTS { RETURN SUM(1) AS x },FALSE) AS v') AS t(v boolean));
    ASSERT (SELECT v = 1 FROM gql.request('RETURN SUM(1) AS v NEXT RETURN COALESCE(v,0) AS v')
        AS t(v numeric));
    ASSERT (SELECT v FROM gql.request('USE gr MATCH (n:S) RETURN n.i = 1 AS v') AS t(v boolean));

    ASSERT (SELECT v FROM gql.request('RETURN (MIN(TRUE)) AS v') AS t(v boolean));
    ASSERT (SELECT lo AND NOT hi AND absent IS NULL FROM gql.request($q$
        RETURN (MIN(CAST(TRUE AS BOOL))) AS lo,(MAX(1=0)) AS hi,
               (MAX(CAST(NULL AS BOOL))) AS absent
    $q$) AS t(lo boolean,hi boolean,absent boolean));
    ASSERT (SELECT v FROM gql.request(
        'RETURN (CASE WHEN COUNT(1) = 1 THEN TRUE ELSE FALSE END) AS v') AS t(v boolean));
    ASSERT (SELECT v = 1 FROM gql.request(
        'RETURN COALESCE(VALUE { RETURN SUM(1) AS v },0) AS v') AS t(v numeric));
    ASSERT (SELECT count(*) = 3 AND bool_and(v) FROM gql.request(
        q || 'RETURN EXISTS { RETURN (COUNT(e.x)) AS n } AS v') AS t(v boolean));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[1,1,2,2]::numeric[] FROM gql.request(
        q || 'MATCH (b)-[f:R]->{0,1}(c) RETURN (COUNT(e.x)+COUNT(f.x)) AS v') AS t(v numeric));
    FOR source IN VALUES
        (q || 'RETURN (COUNT(e.x)) AS v'),
        (q || 'RETURN (COUNT(e.x+a.i)) AS v'),
        (q || 'RETURN LET v = COUNT(e.x) IN v END AS v'),
        (q || 'RETURN (COUNT(e.x+e.x)) AS v'),
        (q || 'ORDER BY (COUNT(e.x)) RETURN COUNT(e.x) AS v'),
        (q || 'WHERE COUNT(e.x)>0 RETURN (COUNT(e.x)) AS v'),
        ('SELECT (COUNT(e.x)) AS v FROM gr MATCH (a:S)-[e:R]->{1,2}(b)')
    LOOP
        ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[1,1,2]::bigint[]
                FROM gql.request(source) AS t(v bigint)), source;
    END LOOP;
    ASSERT (SELECT array_agg(v::text ORDER BY v::text) = ARRAY['1','1','2']
        FROM gql.request(q || 'RETURN COALESCE(COUNT(e.x),0) AS v') AS t(v jsonb));
    ASSERT (SELECT array_agg(v::text ORDER BY v::text) = ARRAY['1','1','2']
        FROM gql.request(q || 'RETURN CASE WHEN TRUE THEN COUNT(e.x) ELSE 0 END AS v') AS t(v jsonb));

    -- Source positions, including non-ASCII text. The flagger accepts
    -- nonstandard syntax independently of the execution setting.
    FOR source IN VALUES
        ('/* 元 */ RETURN (SUM(1)) AS v'),
        ('SELECT (SUM(1)) AS v FROM gr MATCH (n)'),
        ('RETURN LET x = SUM(1) IN x+x END AS v'),
        ('RETURN {a:[SUM(1)]} AS v'),
        ('RETURN CARDINALITY([SUM(1)]) AS v'),
        ('RETURN SUM(SUM(1)) AS v'),
        ('RETURN 1 AS v ORDER BY (SUM(1))'),
        ('ORDER BY (SUM(1)) RETURN 1 AS v'),
        (q || 'WHERE SUM(1)=1 RETURN TRUE AS v')
    LOOP
        ASSERT ARRAY(SELECT character_position FROM gql.flag(source)
                     WHERE feature_id = 'PGGQL_VERTICAL_AGGREGATE_SUBEXPRESSION') =
               ARRAY[strpos(source,'SUM(1)')], source;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(source) WHERE feature_id = 'GE09'), source;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(
        'RETURN (MIN(TRUE)) AS a, COALESCE(VALUE { RETURN SUM(1) AS v },0) AS b')
        WHERE feature_id IN ('PGGQL_VERTICAL_AGGREGATE_SUBEXPRESSION','GE09'));
    source := q || 'RETURN EXISTS { RETURN (COUNT(e.x)) AS n } AS v';
    ASSERT ARRAY(SELECT character_position FROM gql.flag(source) WHERE feature_id = 'GE09') =
        ARRAY[strpos(source,'COUNT(e.x)')];
    source := 'SELECT (COUNT(e.x)) AS v FROM gr MATCH (a:S)-[e:R]->{1,2}(b)';
    ASSERT ARRAY(SELECT character_position FROM gql.flag(source) WHERE feature_id = 'GE09') =
        ARRAY[strpos(source,'COUNT(e.x)')];
    ASSERT NOT EXISTS (SELECT FROM gql.flag(source)
                       WHERE feature_id = 'PGGQL_VERTICAL_AGGREGATE_SUBEXPRESSION');

    ASSERT (SELECT v = 1 FROM gql.query(NULL, 'RETURN (SUM(1)) AS v') AS t(v numeric));
    SET LOCAL pg_gql.legacy_vertical_subexpressions = on;
    ASSERT (SELECT v = 1 FROM gql.request('RETURN COALESCE(SUM(1),0) AS v') AS t(v numeric));
    ASSERT EXISTS (SELECT FROM gql.flag('RETURN (SUM(1)) AS v')
                   WHERE feature_id = 'PGGQL_VERTICAL_AGGREGATE_SUBEXPRESSION');
    FOR source, expected IN VALUES
        ('RETURN (COUNT(*)) AS v', 'GQL COUNT(*) requires an aggregating value expression'),
        ('RETURN SUM(COUNT(1)) AS v', 'a GQL aggregate cannot contain another aggregate'),
        ('ORDER BY (SUM(1)) RETURN 1 AS v', ordinary),
        (q || 'WHERE SUM(1)=1 RETURN 1 AS v', ordinary)
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(v numeric);
            RAISE EXCEPTION 'compatibility setting changed %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM = expected, source || ' / ' || SQLERRM;
        END;
    END LOOP;
    PERFORM gql.request('DROP GRAPH gr');
END $$;

-- A mandatory ungrouped SUM acts on each input row's unit table.
-- Its exact comparison need not materialize the wide operand as SQL numeric.
-- §4.6.2 D5. Commit each input graph before testing expressions, then
-- roll back after each expected execution error outside its handler.
-- Session graph bindings survive these transaction boundaries.
DO $wide_unit_sum$
DECLARE
    product constant text := '((1/3)' || repeat('*(1/3)',16) || ')';
    item record;
    comparison text;
    q text;
    detail text;
BEGIN
    PERFORM gql.request('CREATE GRAPH unit_sum ANY');
    PERFORM gql.request('USE unit_sum INSERT (:One),(:Many),(:Many),(:Many)');
    COMMIT;
    ASSERT current_setting('pg_gql.legacy_return_grouping') = 'off';
    FOR item IN SELECT * FROM (VALUES ('One',1),('Many',3),('Missing',0)) AS rows(label,n)
    LOOP
        FOREACH comparison IN ARRAY ARRAY[
            'SUM('||product||')='||product,
            product||'=SUM('||product||')',
            'SUM(ALL '||product||')='||product,
            'SUM('||product||')=SUM('||product||')',
            'SUM('||product||')>0',
            'SUM(-'||product||')=-'||product
        ]
        LOOP
            q := format('MATCH (:%s) RETURN %s AS v',item.label,comparison);
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'unit_sum')),q;
            ASSERT (SELECT count(*)=item.n AND coalesce(bool_and(v IS TRUE),true)
                    FROM gql.request('USE unit_sum '||q) AS t(v boolean)),q;
        END LOOP;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'RETURN SUM('||product||')=1/0 AS v',
        'RETURN SUM('||product||'*(1/0))='||product||' AS v'
    ]
    LOOP
        BEGIN
            PERFORM FROM gql.request(q) AS t(v boolean);
            RAISE EXCEPTION 'lost division by zero in %',q;
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
            ASSERT detail='Status: error: data exception - division by zero',q;
        END;
        ROLLBACK;
    END LOOP;
    BEGIN
        PERFORM FROM gql.request('RETURN SUM('||product||') AS v') AS t(v numeric);
        RAISE EXCEPTION 'material wide SUM was rounded';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
        ASSERT detail='Status: error: data exception - numeric value out of range';
    END;
    ROLLBACK;
    PERFORM gql.request('DROP GRAPH unit_sum');
END $wide_unit_sum$;

DO $wide_unit_sum_division$
DECLARE
    product constant text := '((1/3)' || repeat('*(1/3)',16) || ')';
    item record;
    form record;
    q text;
    detail text;
BEGIN
    PERFORM gql.request('CREATE GRAPH unit_sum_division ANY');
    PERFORM gql.request('USE unit_sum_division INSERT (:One),(:Many),(:Many),(:Many)');
    COMMIT;
    FOR item IN SELECT * FROM (VALUES ('One',1),('Many',3),('Missing',0)) AS rows(label,n)
    LOOP
        FOR form IN SELECT * FROM (VALUES
            ('SUM('||product||')/'||product,1::numeric),
            (product||'/SUM('||product||')',1),
            ('SUM('||product||')/SUM('||product||')',1),
            ('SUM(ALL '||product||')/'||product,1),
            ('SUM(-'||product||')/'||product,-1),
            ('SUM('||product||')/('||product||'*3)',('0.'||repeat('3',1000))::numeric)
        ) AS forms(expr,expected)
        LOOP
            q := format('MATCH (:%s) RETURN %s AS v',item.label,form.expr);
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'unit_sum_division')),q;
            ASSERT (SELECT count(*)=item.n AND
                    coalesce(bool_and(v=form.expected AND scale(v)=1000),true)
                    FROM gql.request('USE unit_sum_division '||q) AS t(v numeric)),q;
        END LOOP;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'RETURN SUM('||product||')/0 AS v',
        'RETURN '||product||'/SUM('||product||'*0) AS v'
    ]
    LOOP
        BEGIN
            PERFORM FROM gql.request(q) AS t(v numeric);
            RAISE EXCEPTION 'lost division by zero in %',q;
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
            ASSERT detail='Status: error: data exception - division by zero',q;
        END;
        ROLLBACK;
    END LOOP;
    BEGIN
        q := 'RETURN SUM('||product||')/('||product||'*1'||repeat('0',1001)||') AS v';
        PERFORM FROM gql.request(q) AS t(v numeric);
        RAISE EXCEPTION 'nonzero wide quotient was rounded to zero';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
        ASSERT SQLERRM='nonzero GQL exact quotient rounded to zero' AND
            detail='Status: error: data exception - numeric value out of range';
    END;
    ROLLBACK;
    PERFORM gql.request('DROP GRAPH unit_sum_division');
END $wide_unit_sum_division$;

DO $wide_unit_sum_difference$
DECLARE
    p constant text := '((1/3)' || repeat('*(1/3)',16) || ')';
    s constant text := 'SUM('||p||')';
    twice constant text := '('||p||'*2)';
    heading record;
    form record;
    q text;
    detail text;
BEGIN
    PERFORM gql.request('CREATE GRAPH unit_sum_difference ANY');
    PERFORM gql.request('USE unit_sum_difference INSERT (:One),(:Many),(:Many),(:Many)');
    COMMIT;
    PERFORM gql.request('SESSION SET GRAPH unit_sum_difference');
    FOR heading IN SELECT * FROM (VALUES ('One',1),('Many',3),('Missing',0)) AS rows(label,n)
    LOOP
        FOR form IN SELECT * FROM (VALUES
            (s||'-'||p||'=0',true),
            (p||'-'||s||'=0',true),
            (twice||'-'||s||'>0',true),
            (s||'-'||twice||'<0',true),
            (s||'-'||twice||'=0',false),
            (s||'-'||s||'=0',true)
        ) AS forms(expr,expected)
        LOOP
            q := format('MATCH (:%s) RETURN %s AS v',heading.label,form.expr);
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'unit_sum_difference')),q;
            ASSERT (SELECT count(*)=heading.n AND
                    coalesce(bool_and(v IS NOT DISTINCT FROM form.expected),true)
                    FROM gql.request(q) AS t(v boolean)),q;
        END LOOP;
    END LOOP;
    BEGIN
        q := 'MATCH (:One) RETURN '||s||'-'||twice||' AS v';
        PERFORM FROM gql.request(q) AS t(v numeric);
        RAISE EXCEPTION 'published unrepresentable nonzero difference';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
        ASSERT detail='Status: error: data exception - numeric value out of range';
    END;
    ROLLBACK;
    PERFORM gql.request('SESSION RESET GRAPH');
    PERFORM gql.request('DROP GRAPH unit_sum_difference');
END $wide_unit_sum_difference$;

-- Unit SUM keeps the wide input private until the final Boolean comparison.
DO $wide_unit_sum_addition_control$
DECLARE
    p text;
    s text;
    heading record;
    repetitions integer;
    q text;
    detail text;
BEGIN
    PERFORM gql.request('CREATE GRAPH unit_sum_addition ANY');
    PERFORM gql.request('USE unit_sum_addition INSERT (:One),(:Many),(:Many),(:Many)');
    COMMIT;
    PERFORM gql.request('SESSION SET GRAPH unit_sum_addition');
    FOR repetitions IN 15..16 LOOP
        p := '((1/3)' || repeat('*(1/3)',repetitions) || ')';
        s := 'SUM(' || p || ')';
        FOR heading IN SELECT * FROM (VALUES ('One',1),('Many',3),('Missing',0)) AS rows(label,n)
        LOOP
            q := format('MATCH (:%s) RETURN %s-%s=0 AS v',heading.label,s,p);
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'unit_sum_addition')),q;
            ASSERT (SELECT count(*)=heading.n AND count(v)=heading.n AND
                    coalesce(bool_and(v IS TRUE),true)
                    FROM gql.request(q) AS t(v boolean)),q;
            q := format('MATCH (:%s) RETURN %s/%s AS v',heading.label,s,p);
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'unit_sum_addition')),q;
            ASSERT (SELECT count(*)=heading.n AND count(v)=heading.n AND
                    coalesce(bool_and(v=1 AND scale(v)=1000),true)
                    FROM gql.request(q) AS t(v numeric)),q;
        END LOOP;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'MATCH (:One) RETURN '||s||'-('||p||'*2) AS v',
        'MATCH (:One) RETURN '||s||'+'||p||' AS v'
    ] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'unit_sum_addition')),q;
        BEGIN
            PERFORM FROM gql.request(q) AS t(v numeric);
            RAISE EXCEPTION 'published unrepresentable nonzero sum or difference';
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
            ASSERT detail='Status: error: data exception - numeric value out of range',detail;
        END;
        ROLLBACK;
    END LOOP;
END $wide_unit_sum_addition_control$;

DO $wide_unit_sum_addition$
DECLARE
    p text;
    s text;
    heading record;
    expected record;
    repetitions integer;
    q text;
BEGIN
    FOR repetitions IN 15..16 LOOP
        p := '((1/3)' || repeat('*(1/3)',repetitions) || ')';
        s := 'SUM(' || p || ')';
        FOR heading IN SELECT * FROM (VALUES ('One',1),('Many',3),('Missing',0)) AS rows(label,n)
        LOOP
            FOR expected IN SELECT * FROM (VALUES ('=0',true),('<>0',false)) AS tests(comparison,v)
            LOOP
                q := format('MATCH (:%s) RETURN %s+(-%s)%s AS v',
                            heading.label,s,p,expected.comparison);
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                    NOT EXISTS (SELECT FROM gql.flag(q,'unit_sum_addition')),q;
                ASSERT (SELECT count(*)=heading.n AND count(v)=heading.n AND
                        coalesce(bool_and(v IS NOT DISTINCT FROM expected.v),true)
                        FROM gql.request(q) AS t(v boolean)),q;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
    PERFORM gql.request('DROP GRAPH unit_sum_addition');
END $wide_unit_sum_addition$;

DO $wide_unit_sum_multiplication$
DECLARE
    p text;
    s text;
    form text;
    heading record;
    expected record;
    factors integer;
    q text;
    detail text;
BEGIN
    PERFORM gql.request('CREATE GRAPH unit_sum_multiplication ANY');
    PERFORM gql.request('USE unit_sum_multiplication INSERT (:One),(:Many),(:Many),(:Many)');
    COMMIT;
    PERFORM gql.request('SESSION SET GRAPH unit_sum_multiplication');
    FOR factors IN 16..17 LOOP
        p := '((1/3)' || repeat('*(1/3)',factors-1) || ')';
        s := 'SUM(' || p || ')';
        FOR heading IN SELECT * FROM (VALUES ('One',1),('Many',3),('Missing',0)) AS rows(label,n)
        LOOP
            FOREACH form IN ARRAY ARRAY[s||'*0','0*'||s]
            LOOP
                FOR expected IN SELECT * FROM (VALUES ('=0',true),('<>0',false)) AS tests(comparison,v)
                LOOP
                    q := format('MATCH (:%s) RETURN %s%s AS v',
                                heading.label,form,expected.comparison);
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                        NOT EXISTS (SELECT FROM gql.flag(q,'unit_sum_multiplication')),q;
                    ASSERT (SELECT count(*)=heading.n AND count(v)=heading.n AND
                            coalesce(bool_and(v IS NOT DISTINCT FROM expected.v),true)
                            FROM gql.request(q) AS t(v boolean)),q;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    FOR heading IN SELECT * FROM (VALUES ('One',1),('Many',3),('Missing',0)) AS rows(label,n)
    LOOP
        FOREACH form IN ARRAY ARRAY['SUM('||p||'*NULL)*0','0*SUM('||p||'*NULL)']
        LOOP
            q := format('MATCH (:%s) RETURN %s=0 AS v',heading.label,form);
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                NOT EXISTS (SELECT FROM gql.flag(q,'unit_sum_multiplication')),q;
            ASSERT (SELECT count(*)=heading.n AND count(v)=0
                    FROM gql.request(q) AS t(v boolean)),q;
        END LOOP;
    END LOOP;
    FOREACH form IN ARRAY ARRAY['SUM('||p||'*(1/0))*0','0*SUM('||p||'*(1/0))']
    LOOP
        q := 'MATCH (:One) RETURN '||form||'=0 AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'unit_sum_multiplication')),q;
        BEGIN
            PERFORM FROM gql.request(q) AS t(v boolean);
            RAISE EXCEPTION 'zero multiplication suppressed its SUM operand error';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
            ASSERT detail='Status: error: data exception - division by zero',q;
        END;
        ROLLBACK;
        q := 'MATCH (:Missing) RETURN '||form||'=0 AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'unit_sum_multiplication')),q;
        ASSERT (SELECT count(*)=0 FROM gql.request(q) AS t(v boolean)),q;
    END LOOP;
    ALTER FUNCTION gql._wide_exact_add(bytea,bytea,boolean) RENAME TO _wide_exact_add_saved;
    FOREACH form IN ARRAY ARRAY[s||'*0','0*'||s]
    LOOP
        q := 'MATCH (:One) RETURN '||form||'=0 AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'unit_sum_multiplication')),q;
        ASSERT (SELECT count(*)=1 AND count(v)=1 AND bool_and(v IS TRUE)
                FROM gql.request(q) AS t(v boolean)),q;
    END LOOP;
    ALTER FUNCTION gql._wide_exact_add_saved(bytea,bytea,boolean) RENAME TO _wide_exact_add;
    FOREACH form IN ARRAY ARRAY[s||'*1','1*'||s]
    LOOP
        q := 'MATCH (:One) RETURN '||form||' AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
            NOT EXISTS (SELECT FROM gql.flag(q,'unit_sum_multiplication')),q;
        BEGIN
            PERFORM FROM gql.request(q) AS t(v numeric);
            RAISE EXCEPTION 'published unrepresentable nonzero product';
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
            ASSERT detail='Status: error: data exception - numeric value out of range',q;
        END;
        ROLLBACK;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
    PERFORM gql.request('DROP GRAPH unit_sum_multiplication');
END $wide_unit_sum_multiplication$;

DO $wide_unit_sum_choice$
DECLARE
    p text;
    z text;
    e text;
    s text;
    q text;
    detail text;
    factors integer;
    heading record;
    form record;
    comparison record;
BEGIN
    PERFORM gql.request('CREATE GRAPH unit_sum_choice ANY');
    PERFORM gql.request('USE unit_sum_choice INSERT (:One),(:Many),(:Many),(:Many)');
    COMMIT;
    PERFORM gql.request('SESSION SET GRAPH unit_sum_choice');
    FOR factors IN 16..17 LOOP
        p := '((1/3)' || repeat('*(1/3)',factors-1) || ')';
        z := 'NULLIF('||p||','||p||')';
        e := '((1/0)' || repeat('*(1/3)',factors-1) || ')';
        FOR form IN SELECT * FROM (VALUES
            ('CASE WHEN TRUE THEN '||p||' ELSE '||p||' END','value'),
            ('COALESCE('||z||','||p||')','value'),
            ('CASE WHEN TRUE THEN '||p||' ELSE '||e||' END','value'),
            ('COALESCE('||p||','||e||')','value'),
            ('CASE WHEN TRUE THEN '||z||' ELSE '||p||' END','null'),
            ('COALESCE('||z||','||z||')','null'),
            ('CASE WHEN TRUE THEN '||e||' ELSE '||p||' END','error'),
            ('COALESCE('||z||','||e||')','error')
        ) AS forms(expr,outcome)
        LOOP
            s := 'SUM('||form.expr||')';
            FOR heading IN SELECT * FROM (VALUES ('One',1),('Many',3),('Missing',0)) AS rows(label,n)
            LOOP
                FOR comparison IN SELECT * FROM (VALUES
                    (s||'>0',true),('0<'||s,true),(s||'<=0',false)
                ) AS comparisons(expr,v)
                LOOP
                    q := format('MATCH (:%s) RETURN %s AS v',heading.label,comparison.expr);
                    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                        NOT EXISTS (SELECT FROM gql.flag(q,'unit_sum_choice')),q;
                    BEGIN
                        ASSERT (SELECT count(*)=heading.n AND
                                count(v)=CASE WHEN form.outcome='null' THEN 0 ELSE heading.n END AND
                                count(*) FILTER (WHERE v IS NOT DISTINCT FROM
                                    CASE WHEN form.outcome='null' THEN NULL ELSE comparison.v END)=heading.n
                                FROM gql.request(q) AS t(v boolean)),q;
                        ASSERT form.outcome<>'error' OR heading.n=0,q;
                    EXCEPTION WHEN division_by_zero THEN
                        GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                        ASSERT form.outcome='error' AND heading.n>0 AND
                            detail='Status: error: data exception - division by zero',q;
                    END;
                    IF form.outcome='error' AND heading.n>0 THEN
                        ROLLBACK;
                    END IF;
                END LOOP;
            END LOOP;
            IF factors=17 AND form.outcome='value' THEN
                q := 'MATCH (:One) RETURN '||s||' AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
                    NOT EXISTS (SELECT FROM gql.flag(q,'unit_sum_choice')),q;
                BEGIN
                    PERFORM FROM gql.request(q) AS t(v numeric);
                    RAISE EXCEPTION 'published unrepresentable SUM choice';
                EXCEPTION WHEN numeric_value_out_of_range THEN
                    GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                    ASSERT detail='Status: error: data exception - numeric value out of range',q;
                END;
                ROLLBACK;
            END IF;
        END LOOP;
    END LOOP;
    ALTER FUNCTION gql._wide_exact_compare(bytea,bytea) RENAME TO _wide_exact_compare_saved;
    q := 'MATCH (:One) RETURN SUM(COALESCE('||p||','||p||'))>0 AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND
        NOT EXISTS (SELECT FROM gql.flag(q,'unit_sum_choice')),q;
    BEGIN
        PERFORM FROM gql.request(q) AS t(v boolean);
        RAISE EXCEPTION 'wide SUM choice comparison bypassed its helper capability gate';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
        ASSERT detail='Status: error: data exception - numeric value out of range',q;
    END;
    ALTER FUNCTION gql._wide_exact_compare_saved(bytea,bytea) RENAME TO _wide_exact_compare;
    ROLLBACK;
    PERFORM gql.request('SESSION RESET GRAPH');
    PERFORM gql.request('DROP GRAPH unit_sum_choice');
END $wide_unit_sum_choice$;

DROP EXTENSION pg_gql;
SELECT 'ordinary aggregate scope, horizontal groups and legacy subexpressions checked';
