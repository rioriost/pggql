-- SPDX-License-Identifier: MIT
\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;
SET pg_gql.legacy_select_grouping = off;

-- §5.3 and §20.9 SR 3–4. Check syntax even for an empty input or
-- an unselected arm. The request interface reports the GQL condition.
DO $$
DECLARE
    source text;
    detail text;
    expected text;
BEGIN
    PERFORM gql.request('CREATE GRAPH gr ANY');
    PERFORM gql.request('USE gr INSERT (:S {i:1})-[:R {x:1}]->(:M {i:2})-[:R {x:2}]->(:T {i:3})');
    PERFORM gql.request('USE gr MATCH (a:S),(b:T) INSERT (a)-[:R {x:9}]->(b)');

    FOR source, expected IN
        SELECT q, 'a GQL aggregate cannot contain another aggregate' FROM (VALUES
            ('MATCH (a:S)-[e:R]->{1,2}(b) RETURN SUM(COUNT(e.x)+SUM(CAST(e.x AS INT))) AS v GROUP BY ()'),
            ('MATCH (a:S)-[e:R]->{1,2}(b) RETURN SUM(COUNT(e)) AS v GROUP BY ()'),
            ('MATCH (a:S)-[e:R]->{1,2}(b) RETURN COUNT(COUNT(e.x)) AS v GROUP BY ()'),
            ('MATCH (a:S)-[e:R]->{1,2}(b) RETURN SUM(CASE WHEN FALSE THEN COUNT(e.x) ELSE 1 END) AS v GROUP BY ()'),
            ('MATCH (a:S)-[e:R]->{1,2}(b) RETURN SUM(CAST(e.x AS INT)+COUNT(e.x)) AS v'),
            ('MATCH (a:S)-[e:R]->{1,2}(b) WHERE SUM(COUNT(e.x))>0 RETURN TRUE AS v'),
            ('MATCH (a:S)-[e:R]->{1,2}(b) ORDER BY SUM(COUNT(e.x)) LIMIT 1 RETURN TRUE AS v'),
            ('MATCH (a:S)-[e:R]->{1,2}(b) RETURN TRUE AS v ORDER BY SUM(COUNT(e.x))'),
            ('MATCH (a:S)-[e:R]->{1,2}(b) RETURN COUNT(*) AS v GROUP BY SUM(COUNT(e.x))'),
            ('SELECT SUM(COUNT(e.x)) AS v FROM CURRENT_GRAPH MATCH (a:S)-[e:R]->{1,2}(b)'),
            ('RETURN PERCENTILE_CONT(1,COUNT(1)) AS v'),
            ('RETURN SUM(SUM(2)) AS v'),
            ('MATCH (a:S)-[e:R]->{1,2}(b) SET b.c=SUM(COUNT(e.x)) RETURN TRUE AS v'),
            ('MATCH (a:S)-[e:R]->{1,2}(b) RETURN EXISTS { MATCH (x) RETURN SUM(COUNT(e)) AS v } AS v'),
            ('RETURN COUNT(LET x=SUM(1) IN x END) AS v'),
            ('RETURN SUM(COALESCE(COUNT(1),0)) AS v'),
            ('RETURN SUM(NULLIF(1,MIN(2))) AS v'),
            ('RETURN COUNT(CASE WHEN MIN(1)=1 THEN 1 ELSE 0 END) AS v'),
            ('MATCH (a:S)-[e:R]->{1,2}(b) RETURN COUNT(DISTINCT COUNT(e)) AS v GROUP BY ()'),
            ('MATCH (a:S)-[e:R]->{1,2}(b) RETURN SUM(CAST(COUNT(e.x) AS INT)) AS v GROUP BY ()'),
            ('MATCH (a:S)-[e:R]->{1,2}(b) RETURN COUNT(COLLECT_LIST(e.x)) AS v GROUP BY ()'),
            ('MATCH (a:S)-[e:R]->{1,2}(b) RETURN SUM(((COUNT(e)))) AS v GROUP BY ()'),
            ('MATCH (a:Missing)-[e:R]->{1,2}(b) RETURN COUNT(ALL COUNT(e)) AS v'),
            ('LIMIT 0 RETURN SUM(1+AVG(2)) AS v'),
            ('RETURN COUNT(SUM(MAX(1))) AS v'),
            ('RETURN COUNT(COUNT(*)) AS v'),
            ('RETURN COUNT(1) AS n NEXT RETURN SUM(COUNT(n)) AS v'),
            ('SELECT 1 AS x FROM CURRENT_GRAPH MATCH (a:S) HAVING MAX(SUM(a.i))>0'),
            ('MATCH (a:S)-[e:R]->{1,2}(b) RETURN COUNT(COUNT(e)) AS v LIMIT 0')
        ) AS a(q)
        UNION ALL
        SELECT q, 'GQL aggregate operands cannot contain a procedure body' FROM (VALUES
            ('RETURN COUNT(VALUE { RETURN 1 AS n }) AS v'),
            ('RETURN SUM(VALUE { RETURN COUNT(*) AS n }) AS v'),
            ('RETURN COUNT(TABLE { RETURN 1 AS n }) AS v'),
            ('RETURN PERCENTILE_DISC(1,VALUE { RETURN 0.5 AS f }) AS v'),
            ('MATCH (a:S)-[e:R]->{1,2}(b) RETURN COUNT(VALUE { RETURN COUNT(e) AS h }) AS v GROUP BY ()'),
            ('MATCH (a:S)-[e:R]->{1,2}(b) RETURN COUNT(CASE WHEN TRUE THEN 3 ELSE VALUE { RETURN 2 AS h } END) AS v GROUP BY ()'),
            ('RETURN PERCENTILE_CONT(1,EXISTS { MATCH (x) }) AS v'),
            ('RETURN COUNT(EXISTS { MATCH (x) WHERE COUNT(1)>0 }) AS v'),
            ('RETURN COUNT(EXISTS { MATCH (n) RETURN TRUE AS hit }) AS v'),
            ('RETURN COUNT(EXISTS { (n) }) AS v'),
            ('RETURN SUM(CAST(VALUE { RETURN 3 AS n } AS INT)) AS v'),
            ('RETURN COUNT(CASE WHEN TRUE THEN 1 ELSE TABLE { RETURN 1 AS n } END) AS v')
        ) AS b(q)
    LOOP
        BEGIN
            PERFORM FROM gql.request('USE gr ' || source) AS t(v jsonb);
            RAISE EXCEPTION 'expected 42000 for %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM = expected AND detail = 'Status: error: syntax error or access rule violation',
                source || ' -> ' || SQLERRM || ' / ' || detail;
        END;
    END LOOP;

    -- Independent reductions, and a procedure outside the operand, are legal.
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[2,5,10]::numeric[] FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) RETURN COUNT(e.x)+SUM(CAST(e.x AS INT)) AS v')
        AS t(v numeric));
    ASSERT (SELECT count(*) = 1 AND min(v) = 2 FROM gql.request(
        'USE gr RETURN COUNT(1) + COUNT(1) AS v')
        AS t(v numeric));
    ASSERT (SELECT count(*) = 1 AND min(v) = 1 FROM gql.request(
        'USE gr RETURN VALUE { RETURN COUNT(1) AS n } AS v')
        AS t(v bigint));
    ASSERT (SELECT count(*) = 1 AND bool_and(v) FROM gql.request(
        'USE gr RETURN EXISTS { MATCH (n) RETURN COUNT(*) AS n } AS v')
        AS t(v boolean));

    -- NEXT and a nested SELECT create new aggregation scopes. The outer
    -- aggregate must see scalars, including zero and NULL, never path IDs.
    ASSERT (SELECT count(*) = 1 AND min(v) = 4 FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) RETURN COUNT(e.x) AS h NEXT RETURN SUM(h) AS v GROUP BY ()')
        AS t(v numeric));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[1,1,2]::numeric[] FROM gql.request(
        'USE gr SELECT SUM(h) AS v FROM { SELECT COUNT(e.x) AS h FROM CURRENT_GRAPH MATCH (a:S)-[e:R]->{1,2}(b) }')
        AS t(v numeric));
    SET LOCAL pg_gql.legacy_select_grouping = on;
    ASSERT (SELECT count(*) = 1 AND min(v) = 4 FROM gql.request(
        'USE gr SELECT SUM(h) AS v FROM { SELECT COUNT(e.x) AS h FROM CURRENT_GRAPH MATCH (a:S)-[e:R]->{1,2}(b) }')
        AS t(v numeric));
    SET LOCAL pg_gql.legacy_select_grouping = off;
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[1,1,2]::numeric[] FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) RETURN COUNT(e.x) AS h NEXT RETURN SUM(h) AS v')
        AS t(v numeric));
    ASSERT (SELECT count(*) = 1 AND min(v) = 4 FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{0,2}(b) RETURN COUNT(e.x) AS h NEXT RETURN COUNT(h) AS v GROUP BY ()')
        AS t(v bigint));
    ASSERT (SELECT count(*) = 1 AND min(v) = 0 FROM gql.request(
        'USE gr OPTIONAL MATCH (a:Z)-[e:R]->{1,2}(b) RETURN COUNT(e.x) AS h NEXT RETURN COUNT(h) AS v GROUP BY ()')
        AS t(v bigint));
    ASSERT (SELECT count(*) = 1 AND min(v) = 3 FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{0,2}(b) RETURN SUM(CAST(e.x AS INT)) AS h NEXT RETURN COUNT(h) AS v GROUP BY ()')
        AS t(v bigint));
    ASSERT (SELECT count(*) = 1 AND min(v) = 4 FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) RETURN COUNT(e.x) AS h NEXT YIELD h AS c RETURN SUM(c) AS v GROUP BY ()')
        AS t(v numeric));
    ASSERT (SELECT count(*) = 1 AND min(v) = 2 FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) RETURN COUNT(e.x) AS h ORDER BY h DESC LIMIT 1 NEXT RETURN SUM(h) AS v GROUP BY ()')
        AS t(v numeric));
    ASSERT (SELECT count(*) = 1 AND min(v) = 4 FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) RETURN COUNT(e.x) AS h NEXT RETURN SUM(h) AS c GROUP BY () NEXT RETURN SUM(c) AS v GROUP BY ()')
        AS t(v numeric));
    ASSERT (SELECT count(*) = 1 AND min(v) = 13 FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) RETURN SUM(CAST(e.x AS INT)) AS h NEXT RETURN SUM(h) AS v GROUP BY ()')
        AS t(v numeric));
    ASSERT (SELECT count(*) = 1 AND min(v) = 3 FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) RETURN COUNT(e.x) AS h NEXT RETURN SUM(DISTINCT h) AS v GROUP BY ()')
        AS t(v numeric));

    -- Multiple levels of actual containment are flagged at each inner
    -- token. Positions count characters. GE09 alone is not an extension.
    source := '/* 和 */ MATCH (a)-[e:R]->{1,2}(b) RETURN SUM(COUNT(e)+MAX(e.x)) AS h ORDER BY SUM(COUNT(e)+1)';
    ASSERT ARRAY(SELECT character_position FROM gql.flag(source)
                 WHERE feature_id = 'PGGQL_NESTED_AGGREGATE' ORDER BY 1) =
           ARRAY[strpos(source,'COUNT(e)'),strpos(source,'MAX(e.x)'),strpos(source,'COUNT(e)+1')];
    source := 'RETURN SUM(AVG(MIN(1))) AS v';
    ASSERT ARRAY(SELECT character_position FROM gql.flag(source)
                 WHERE feature_id = 'PGGQL_NESTED_AGGREGATE' ORDER BY 1) =
           ARRAY[strpos(source,'AVG'),strpos(source,'MIN')];
    source := 'SELECT SUM(COUNT(e)) AS n FROM CURRENT_GRAPH MATCH ()-[e:R]->{1,2}()';
    ASSERT ARRAY(SELECT character_position FROM gql.flag(source)
                 WHERE feature_id = 'PGGQL_NESTED_AGGREGATE') = ARRAY[strpos(source,'COUNT')];
    FOR source IN VALUES ('RETURN COUNT(VALUE { RETURN 1 AS n }) AS v'),
                         ('RETURN COUNT(TABLE { RETURN 1 AS n }) AS v')
    LOOP
        ASSERT ARRAY(SELECT character_position FROM gql.flag(source)
                     WHERE feature_id = 'PGGQL_AGGREGATE_PROCEDURE_BODY') = ARRAY[14];
    END LOOP;
    FOR source IN VALUES ('RETURN SUM(1)+COUNT(1) AS v'),
        ('RETURN CASE WHEN TRUE THEN SUM(1) ELSE 0 END AS v'),
        ('MATCH ()-[e:R]->{1,2}() RETURN COUNT(e) AS n NEXT RETURN SUM(n) AS v GROUP BY ()')
    LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(source) WHERE feature_id = 'PGGQL_NESTED_AGGREGATE');
    END LOOP;
    source := 'RETURN CASE WHEN TRUE THEN SUM(1) ELSE 0 END AS v';
    ASSERT EXISTS (SELECT FROM gql.flag(source) WHERE feature_id = 'PGGQL_VERTICAL_AGGREGATE_SUBEXPRESSION');
    -- Exercise the pre-§20.1 extension explicitly, only within these assertions.
    SET LOCAL pg_gql.legacy_vertical_subexpressions = on;
    ASSERT (SELECT v = 1 FROM gql.request(source) AS t(v numeric));
    SET LOCAL pg_gql.legacy_vertical_subexpressions = off;
    PERFORM gql.request('DROP GRAPH gr');

    -- The legacy SQL API still accepts a vertical aggregate of horizontal results.
    PERFORM gql.create_graph('legacy');
    PERFORM gql.create_node('legacy','{}');
    PERFORM gql.create_node('legacy','{}');
    PERFORM gql.create_node('legacy','{}');
    PERFORM gql.create_edge('legacy','1','2','R','{"x":1}');
    PERFORM gql.create_edge('legacy','2','3','R','{"x":2}');
    PERFORM gql.create_edge('legacy','1','3','R','{"x":9}');
    ASSERT (SELECT count(*) = 1 AND min(v) = 5 FROM gql.query('legacy',
        'MATCH ()-[e:R]->{1,2}() RETURN SUM(COUNT(e)) AS v GROUP BY ()')
        AS t(v numeric));
    ASSERT (SELECT count(*) = 1 AND min(v) = 9 FROM gql.query('legacy',
        'MATCH ()-[e:R]->{1,2}() RETURN SUM(COUNT(e)+1) AS v GROUP BY ()')
        AS t(v numeric));
    ASSERT (SELECT count(*) = 1 AND min(v) = 20 FROM gql.query('legacy',
        'MATCH ()-[e:R]->{1,2}() RETURN SUM(COUNT(e.x)+SUM(CAST(e.x AS INT))) AS v GROUP BY ()')
        AS t(v numeric));
    ASSERT (SELECT count(*) = 1 AND min(v) = 3 FROM gql.query('legacy',
        'MATCH ()-[e:R]->{1,2}() RETURN SUM(DISTINCT COUNT(e)) AS v GROUP BY ()')
        AS t(v numeric));
    ASSERT (SELECT count(*) = 1 AND min(v) = 4 FROM gql.query('legacy',
        'MATCH ()-[e:R]->{1,2}() RETURN COUNT(COUNT(e)) AS v GROUP BY ()')
        AS t(v bigint));
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[1,3]::bigint[] FROM gql.query('legacy',
        'MATCH ()-[e:R]->{1,2}() RETURN COUNT(*) AS v GROUP BY COUNT(e) ORDER BY SUM(COUNT(e))')
        AS t(v bigint));

    BEGIN
        PERFORM FROM gql.query(NULL, 'RETURN SUM(SUM(2)) AS v') AS t(v numeric);
        RAISE EXCEPTION 'nested vertical aggregate accepted';
    EXCEPTION WHEN grouping_error THEN NULL;
    END;
    -- The direct SQL grouping switch cannot change request syntax.
    SET LOCAL pg_gql.legacy_return_grouping = on;
    ASSERT (SELECT count(*) = 1 AND min(v) = 5 FROM gql.query('legacy',
        'MATCH ()-[e:R]->{1,2}() RETURN SUM(COUNT(e)) AS v') AS t(v numeric));
    BEGIN
        PERFORM FROM gql.request('RETURN SUM(COUNT(1)) AS v') AS t(v numeric);
        RAISE EXCEPTION 'legacy grouping changed request syntax';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'a GQL aggregate cannot contain another aggregate';
    END;
    PERFORM gql.drop_graph('legacy');
END $$;
DROP EXTENSION pg_gql;
SELECT 'aggregate containment, separate stages and direct SQL extensions checked';
