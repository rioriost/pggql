-- SPDX-License-Identifier: MIT
\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;

-- §14.12 SR 11–16, 19, 21 and 27b. With no grouping list in the
-- synthesized RETURN, §14.11 GR 3b evaluates a unit table for each row.
-- Keep the graph across the two transaction-local setting checks.
DO $$
BEGIN
    PERFORM gql.request('CREATE GRAPH gr ANY');
    PERFORM gql.request('USE gr INSERT (:S {i:1})-[:R {x:1}]->(:M {i:2})-[:R {x:2}]->(:T {i:3})');
    PERFORM gql.request('USE gr MATCH (a:S),(b:T) INSERT (a)-[:R {x:9}]->(b)');
END $$;

-- §4.6.2 D5. A rollback after each failed procedure also resets SET LOCAL.
DO $$
DECLARE
    q text := ' FROM gr MATCH (n)';
    path text := ' FROM gr MATCH (a:S)-[e:R]->{1,2}(b)';
    source text;
    suffix text;
    next_count text := 'USE gr MATCH (n) RETURN 1 AS x NEXT SELECT COUNT(*) AS v';
    next_empty text := 'USE gr MATCH (n:Missing) RETURN 1 AS x NEXT SELECT COUNT(*) AS v';
    implicit_flag text := 'PGGQL_SELECT_IMPLICIT_GROUPING';
    empty_flag text := 'PGGQL_SELECT_EMPTY_GROUPING';
BEGIN
    -- A fresh installation or an upgrade from 1.0.0 must preserve totals
    -- without requiring a SET in each client, including the empty result.
    ASSERT current_setting('pg_gql.legacy_select_grouping') = 'on';
    FOR suffix IN VALUES (''), (' GROUP BY ()')
    LOOP
        source := 'SELECT COUNT(*) AS v' || q || suffix;
        ASSERT ARRAY(SELECT v FROM gql.request(source) AS t(v bigint)) = ARRAY[3]::bigint[];
        ASSERT ARRAY(SELECT v FROM gql.query(NULL,source) AS t(v bigint)) = ARRAY[3]::bigint[];
        source := 'SELECT COUNT(*) AS v' || q || ' WHERE FALSE' || suffix;
        ASSERT ARRAY(SELECT v FROM gql.request(source) AS t(v bigint)) = ARRAY[0]::bigint[];
        ASSERT ARRAY(SELECT v FROM gql.query(NULL,source) AS t(v bigint)) = ARRAY[0]::bigint[];
    END LOOP;

    ASSERT ARRAY(SELECT v FROM gql.request(next_count) AS t(v bigint)) = ARRAY[3]::bigint[];
    ASSERT ARRAY(SELECT v FROM gql.request(next_empty) AS t(v bigint)) = ARRAY[0]::bigint[];
    ASSERT ARRAY(SELECT character_position FROM gql.flag(next_count) WHERE feature_id=implicit_flag)
        = ARRAY[strpos(next_count,'SELECT')];
    ASSERT NOT EXISTS (SELECT FROM gql.flag('SELECT COUNT(*) AS v') WHERE feature_id=implicit_flag);

    SET LOCAL pg_gql.legacy_select_grouping = off;
    ASSERT ARRAY(SELECT v FROM gql.request(next_count) AS t(v bigint)) = ARRAY[1,1,1]::bigint[];
    ASSERT NOT EXISTS (SELECT FROM gql.request(next_empty) AS t(v bigint));
    ASSERT NOT EXISTS (SELECT FROM gql.flag(next_count) WHERE feature_id=implicit_flag);
    FOR suffix IN VALUES (''), (' GROUP BY ()')
    LOOP
        source := 'SELECT COUNT(*) AS v' || q || suffix;
        ASSERT ARRAY(SELECT v FROM gql.request(source) AS t(v bigint)) = ARRAY[1,1,1]::bigint[];
        ASSERT ARRAY(SELECT v FROM gql.query(NULL,source) AS t(v bigint)) = ARRAY[1,1,1]::bigint[];
        ASSERT NOT EXISTS (SELECT FROM gql.flag(source) WHERE feature_id IN (implicit_flag,empty_flag));
        ASSERT NOT EXISTS (SELECT FROM gql.request(
            'SELECT COUNT(*) AS v' || q || ' WHERE FALSE' || suffix) AS t(v bigint));
        ASSERT NOT EXISTS (SELECT FROM gql.query(NULL,
            'SELECT SUM(1)+1 AS v FROM gr MATCH (:Missing)' || suffix) AS t(v numeric));
        ASSERT (SELECT a=1 AND b=0 AND c IS NULL FROM gql.request(
            'SELECT COUNT(*) AS a, COUNT(n.i) AS b, SUM(CAST(n.i AS INT))+1 AS c
             FROM gr OPTIONAL MATCH (n:Missing)' || suffix) AS t(a bigint,b bigint,c numeric));
        ASSERT ARRAY(SELECT v FROM gql.request(
            'SELECT SUM(DISTINCT CAST(n.i AS INT))+COUNT(*) AS v' || q || suffix || ' ORDER BY v')
            AS t(v numeric)) = ARRAY[2,3,4]::numeric[];
        ASSERT ARRAY(SELECT v FROM gql.request(
            'SELECT COUNT(*) AS v' || q || suffix || ' HAVING n.i>1 AND COUNT(n.i)=1')
            AS t(v bigint)) = ARRAY[1,1]::bigint[];
        ASSERT ARRAY(SELECT v FROM gql.request(
            'SELECT COUNT(*) AS v FROM gr OPTIONAL MATCH (n:Missing)' || suffix ||
            ' HAVING n IS NULL AND n.i IS NULL') AS t(v bigint)) = ARRAY[1]::bigint[];
        ASSERT NOT EXISTS (SELECT FROM gql.request('SELECT COUNT(*) AS v' || q || suffix ||
            ' HAVING NULL') AS t(v bigint));
        ASSERT ARRAY(SELECT v FROM gql.request(
            'SELECT COUNT(*) AS v' || q || suffix ||
            ' HAVING COUNT(*)=1 AND EXISTS { SELECT 1 AS x FROM gr MATCH (n:S) }')
            AS t(v bigint)) = ARRAY[1]::bigint[];
        ASSERT ARRAY(SELECT v FROM gql.request(
            'SELECT COUNT(*)+CAST(n.i AS INT) AS v' || q || suffix ||
            ' HAVING CAST(n.i AS INT)>1 AND COUNT(*)=1 ORDER BY v DESC OFFSET 1 LIMIT 1')
            AS t(v numeric)) = ARRAY[3]::numeric[];
        ASSERT (SELECT count(*)=3 AND bool_and(v=1 AND k='1'::jsonb) FROM gql.request(
            'SELECT 1 AS k, COUNT(*) AS v' || q || suffix || ' ORDER BY SUM(2)+1') AS t(k jsonb,v bigint));
        ASSERT ARRAY(SELECT v FROM gql.request(
            'SELECT DISTINCT COUNT(*) AS v' || q || suffix || ' ORDER BY v') AS t(v bigint)) = ARRAY[1]::bigint[];
        ASSERT NOT EXISTS (SELECT FROM gql.request(source || ' HAVING COUNT(*)>1') AS t(v bigint));
        ASSERT (SELECT v FROM gql.request(
            'RETURN EXISTS { ' || source || ' OFFSET 2 } AS v') AS t(v boolean));
        ASSERT NOT (SELECT v FROM gql.request(
            'RETURN EXISTS { SELECT COUNT(*) AS v FROM gr MATCH (:Missing)' || suffix || ' } AS v') AS t(v boolean));
        ASSERT ARRAY(SELECT v FROM gql.request(
            'SELECT SUM(x)+1 AS v FROM { SELECT 1 AS x' || q || ' }' || suffix)
            AS t(v numeric)) = ARRAY[2,2,2]::numeric[];
        ASSERT ARRAY(SELECT v FROM gql.request('SELECT COUNT(*)+COUNT(e.x) AS v' || path ||
            suffix || ' ORDER BY v') AS t(v numeric)) = ARRAY[2,2,3]::numeric[];
    END LOOP;
    ASSERT ARRAY(SELECT v FROM gql.request('SELECT COUNT(*) AS v' || path || ' GROUP BY b ORDER BY v')
        AS t(v bigint)) = ARRAY[1,2]::bigint[];
    ASSERT ARRAY(SELECT v FROM gql.request('SELECT COUNT(*) AS v FROM gr MATCH ANY SHORTEST
        (a:S)-[e:R]->{1,2}(b)') AS t(v bigint)) = ARRAY[1,1]::bigint[];
    ASSERT ARRAY(SELECT v FROM gql.request(
        'SELECT COUNT(*) AS v FROM gr MATCH (n), gr MATCH (n) NEXT RETURN v')
        AS t(v bigint)) = ARRAY[1,1,1]::bigint[];
    ASSERT (SELECT v=3 FROM gql.request('USE gr MATCH (n) RETURN COUNT(*) AS v GROUP BY ()')
        AS t(v bigint));

    ASSERT ARRAY(SELECT v FROM gql.request(
        'SELECT COUNT(e.x)+1 AS v' || path || ' HAVING COUNT(e.x)=2 AND COUNT(*)=1')
        AS t(v numeric)) = ARRAY[3]::numeric[];
    ASSERT ARRAY(SELECT v FROM gql.request(
        'SELECT COUNT(*) AS v' || path || ' HAVING COUNT(e.x)=2') AS t(v bigint)) = ARRAY[1]::bigint[];
    ASSERT ARRAY(SELECT v FROM gql.request(
        'SELECT COUNT(*) AS v FROM { SELECT 1 AS x' || q || ' } HAVING x=1')
        AS t(v bigint)) = ARRAY[1,1,1]::bigint[];
    ASSERT ARRAY(SELECT v FROM gql.request(
        'SELECT 1 AS v' || q || ' GROUP BY ()') AS t(v jsonb)) = ARRAY['1','1','1']::jsonb[];
    -- The non-aggregate scalar result survives the HAVING stage for
    -- the selected unit or explicit group and uses the chosen input row.
    ASSERT (SELECT count(*)=2 AND bool_and(k=5 AND v=1) FROM gql.request(
        'SELECT 2+3 AS k, COUNT(*) AS v' || q || ' HAVING n.i>1 AND COUNT(*)=1')
        AS t(k numeric,v bigint));
    ASSERT (SELECT count(*)=2 AND bool_and(k=7 AND v=1) FROM gql.request(
        'SELECT 3+4 AS k, COUNT(*) AS v FROM { SELECT CAST(n.i AS INT) AS x' || q ||
            ' } HAVING x>1 AND COUNT(*)=1') AS t(k numeric,v bigint));
    ASSERT (SELECT ARRAY_AGG(k ORDER BY k)=ARRAY[4,6]::numeric[] AND bool_and(v=1)
        FROM gql.request('SELECT CAST(n.i AS INT)*2 AS k, COUNT(*) AS v' || q ||
            ' GROUP BY n HAVING COUNT(*)=1 AND CAST(n.i AS INT)>1')
        AS t(k numeric,v bigint));
    FOR source IN VALUES (q), (' FROM { SELECT 1 AS x' || q || ' }')
    LOOP
        -- An ordinary item belongs to the last RETURN. An aggregating
        -- item and an aggregate sort key belong to the first one.
        ASSERT NOT EXISTS (SELECT FROM gql.request(
            'SELECT 1/0 AS k, COUNT(*) AS v' || source || ' HAVING FALSE ORDER BY k')
            AS t(k numeric,v bigint));
        ASSERT (SELECT count(*)=1 AND bool_and(k=2 AND v=1) FROM gql.request(
            'SELECT DISTINCT 1+1 AS k, COUNT(*) AS v' || source || ' HAVING TRUE ORDER BY k')
            AS t(k numeric,v bigint));
        BEGIN
            PERFORM FROM gql.request('SELECT COUNT(*)+1/0 AS v' || source || ' HAVING FALSE')
                AS t(v numeric);
            RAISE EXCEPTION 'skipped aggregating item for %', source;
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        SET LOCAL pg_gql.legacy_select_grouping = off;
        BEGIN
            PERFORM FROM gql.request('SELECT COUNT(*) AS v' || source || ' HAVING FALSE ORDER BY SUM(1/0)')
                AS t(v bigint);
            RAISE EXCEPTION 'skipped aggregate sort key for %', source;
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        SET LOCAL pg_gql.legacy_select_grouping = off;
    END LOOP;

    -- No implicit key or input variable survives the first RETURN/NEXT.
    FOR source IN VALUES ('SELECT GRAPH_ID(n) AS k, COUNT(*) AS v' || q),
        ('SELECT x+1 AS k, COUNT(*) AS v FROM { SELECT 1 AS x } GROUP BY ()'),
        ('SELECT COUNT(*) AS v' || q || ' HAVING v=1'),
        ('SELECT COUNT(*) AS v' || q || ' ORDER BY n'),
        ('SELECT COUNT(e.x) AS v' || path || ' ORDER BY COUNT(e.x)'),
        ('SELECT GRAPH_ID(b) AS k, COUNT(e.x) AS v' || path),
        ('SELECT COUNT(*) AS v' || q || ' ORDER BY CAST(n.i AS INT)'),
        ('SELECT COUNT(*) AS v' || q || ' ORDER BY SUM(CAST(n.i AS INT))'),
        ('SELECT 1 AS v' || path || ' ORDER BY COUNT(e.x)'),
        ('SELECT 1 AS v' || q || ' ORDER BY COUNT(*)')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(v bigint);
            RAISE EXCEPTION 'accepted invalid grouping in %', source;
        EXCEPTION WHEN grouping_error THEN NULL;
        END;
    END LOOP;

    SET LOCAL pg_gql.legacy_return_grouping = on;
    ASSERT ARRAY(SELECT v FROM gql.query(NULL,'SELECT COUNT(*) AS v' || q) AS t(v bigint))
        = ARRAY[1,1,1]::bigint[];
    SET LOCAL pg_gql.legacy_return_grouping = off;
    SET LOCAL pg_gql.legacy_select_grouping = on;
    FOR suffix IN VALUES (''), (' GROUP BY ()')
    LOOP
        source := '/* 前 */ SELECT COUNT(*) AS v' || q || suffix;
        ASSERT (SELECT v=3 FROM gql.request(source) AS t(v bigint));
        ASSERT (SELECT v=3 FROM gql.query(NULL,source) AS t(v bigint));
        ASSERT (SELECT v=0 FROM gql.request('SELECT COUNT(*) AS v' || q || ' WHERE FALSE' || suffix)
            AS t(v bigint));
        ASSERT ARRAY(SELECT character_position FROM gql.flag(source) WHERE feature_id =
            CASE WHEN suffix='' THEN implicit_flag ELSE empty_flag END) = ARRAY[strpos(source,'SELECT')];
    END LOOP;
    source := 'SELECT x, COUNT(*) AS v FROM { SELECT 1 AS x' || q || ' }';
    ASSERT (SELECT x='1'::jsonb AND v=3 FROM gql.request(source) AS t(x jsonb,v bigint));
    ASSERT ARRAY(SELECT character_position FROM gql.flag(source) WHERE feature_id=implicit_flag) = ARRAY[1];
    ASSERT ARRAY(SELECT character_position FROM gql.flag('SELECT 1 AS k' || q || ' ORDER BY COUNT(*)')
        WHERE feature_id=implicit_flag) = ARRAY[1];
    ASSERT ARRAY(SELECT v FROM gql.query('gr','MATCH (n) RETURN COUNT(*) AS v') AS t(v bigint))
        = ARRAY[1,1,1]::bigint[];
    ASSERT ARRAY(SELECT v FROM gql.request(next_count) AS t(v bigint)) = ARRAY[3]::bigint[];
    SET LOCAL pg_gql.legacy_select_grouping = off;
    ASSERT ARRAY(SELECT v FROM gql.request('SELECT COUNT(*) AS v' || q) AS t(v bigint))
        = ARRAY[1,1,1]::bigint[];
    ROLLBACK;
END $$;

-- Both transaction-local changes and a session RESET restore the default.
DO $$
BEGIN
    ASSERT current_setting('pg_gql.legacy_select_grouping') = 'on';
    SET pg_gql.legacy_select_grouping = off;
    ASSERT ARRAY(SELECT v FROM gql.request('SELECT COUNT(*) AS v FROM gr MATCH (n)') AS t(v bigint))
        = ARRAY[1,1,1]::bigint[];
    RESET pg_gql.legacy_select_grouping;
    ASSERT ARRAY(SELECT v FROM gql.request('SELECT COUNT(*) AS v FROM gr MATCH (n)') AS t(v bigint))
        = ARRAY[3]::bigint[];
    PERFORM gql.request('DROP GRAPH gr');
END $$;
DROP EXTENSION pg_gql;
SELECT 'SELECT unit rows, grouping scope and compatibility checked';
