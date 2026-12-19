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

DO $$
DECLARE
    source text;
    q text := ' FROM gr MATCH (n)';
    paths text := ' FROM gr MATCH (a:S)-[e:R]->{1,2}(b)';
    implicit text := 'PGGQL_SELECT_IMPLICIT_GROUPING';
BEGIN
    PERFORM gql.request('CREATE GRAPH gr ANY');
    PERFORM gql.request('USE gr INSERT (:S {i:1})-[:R {x:1}]->(:M {i:2})-[:R {x:2}]->(:T {i:3})');
    PERFORM gql.request('USE gr MATCH (a:S),(b:T) INSERT (a)-[:R {x:9}]->(b)');

    -- §14.12 SR 27a. No FROM, including a working table supplied by NEXT.
    ASSERT ARRAY(SELECT v FROM gql.request('SELECT SUM(1)+1 AS v') AS t(v numeric)) = ARRAY[2]::numeric[];
    ASSERT (SELECT v = 2 FROM gql.query(NULL,'SELECT SUM(1)+1 AS v') AS t(v numeric));
    ASSERT (SELECT a = 2 AND b AND c = 3 AND d = 2 FROM gql.request(
        'SELECT 1+COUNT(*) AS a, COUNT(*)=1 AS b, AVG(1)+2 AS c, MIN(1)+1 AS d')
        AS t(a numeric,b boolean,c numeric,d numeric));
    ASSERT ARRAY(SELECT v FROM gql.request(
        'USE gr MATCH (n) RETURN GRAPH_ID(n) AS k NEXT SELECT COUNT(*)+1 AS v')
        AS t(v numeric)) = ARRAY[2,2,2]::numeric[];
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'USE gr MATCH (n:Missing) RETURN GRAPH_ID(n) AS k NEXT SELECT SUM(1)+1 AS v')
        AS t(v numeric));
    -- The producer keeps its JSONB carrier. Only a known scalar type can be recovered.
    ASSERT (SELECT v = 2 FROM gql.request(
        'SELECT SUM(x)+1 AS v FROM { SELECT 1 AS x }') AS t(v numeric));
    ASSERT (SELECT v = 3 FROM gql.request(
        'SELECT SUM(y)+1 AS v FROM { SELECT x AS y FROM { SELECT 2 AS x } }') AS t(v numeric));
    ASSERT (SELECT v = 1.5 FROM gql.request(
        'SELECT SUM(x)+1 AS v FROM { SELECT 0.5 AS x }') AS t(v numeric));
    -- Compatibility mode still groups the full input, including the empty bag.
    SET LOCAL pg_gql.legacy_select_grouping = on;
    ASSERT (SELECT v = 6 FROM gql.request(
        'SELECT COUNT(x)+SUM(x) AS v FROM { SELECT 1 AS x FROM gr MATCH (n) }') AS t(v numeric));
    ASSERT ARRAY(SELECT v FROM gql.request(
        'USE gr MATCH (n) RETURN 1 AS x NEXT SELECT SUM(x)+1 AS v') AS t(v numeric)) = ARRAY[4]::numeric[];
    ASSERT (SELECT count(*) = 1 AND bool_and(v IS NULL) FROM gql.request(
        'SELECT SUM(x)+1 AS v FROM { SELECT 1 AS x FROM gr MATCH (n:Missing) }') AS t(v numeric));
    ASSERT (SELECT v = 5 FROM gql.request(
        'SELECT SUM(x)+1 AS v FROM { SELECT SUM(1)+1 AS x FROM gr MATCH (n) }') AS t(v numeric));
    ASSERT (SELECT v FROM gql.request(
        'RETURN EXISTS { SELECT COUNT(*)+1 AS v FROM gr MATCH (n) } AS v') AS t(v boolean));

    -- Keep the aggregate bound to the input, even under arithmetic subqueries.
    FOR source IN VALUES (q), (q || ' GROUP BY ()')
    LOOP
        ASSERT (SELECT a=4 AND b=6 AND c=6 AND d=2 AND e=18 AND f=7 AND g=4 FROM gql.request(
            'SELECT SUM(1)+1 AS a, SUM(1)+COUNT(*) AS b, COUNT(*)+SUM(1) AS c,
                    SUM(DISTINCT 1)+1 AS d, SUM(1)*SUM(2) AS e,
                    SUM(CAST(n.i AS INT))+1 AS f, 1+COUNT(n.i) AS g' || source)
            AS t(a numeric,b numeric,c numeric,d numeric,e numeric,f numeric,g numeric)), source;
    END LOOP;
    ASSERT (SELECT v = 3 FROM gql.request('SELECT SUM(1)+1 AS v' || q || ' WHERE n.i>1') AS t(v numeric));
    ASSERT (SELECT v = 10 FROM gql.request(
        'SELECT CASE WHEN COUNT(*)=3 THEN 10 ELSE 0 END AS v' || q || ' NEXT RETURN v+0 AS v')
        AS t(v numeric));
    ASSERT (SELECT count(*)=1 AND bool_and(a IS NULL AND b=1 AND c) FROM gql.request(
        'SELECT SUM(1)+1 AS a, COUNT(*)+1 AS b, COUNT(*)=0 AS c FROM gr MATCH (:Missing)')
        AS t(a numeric,b numeric,c boolean));
    ASSERT (SELECT a=2 AND b=1 FROM gql.request(
        'SELECT COUNT(*)+1 AS a, COUNT(n.i)+1 AS b FROM gr OPTIONAL MATCH (n:Missing)')
        AS t(a numeric,b numeric));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'SELECT COUNT(*)+1 AS v FROM gr MATCH (n:Missing) GROUP BY n') AS t(v numeric));

    -- Grouped references, synthesized aggregates, ordering and the result page.
    ASSERT ARRAY(SELECT v FROM gql.request(
        'SELECT SUM(CAST(n.i AS INT))+1 AS v' || q ||
        ' GROUP BY n HAVING COUNT(*)+1=2 ORDER BY SUM(CAST(n.i AS INT))+2 DESC OFFSET 1 LIMIT 2')
        AS t(v numeric)) = ARRAY[3,2]::numeric[];
    ASSERT ARRAY(SELECT v FROM gql.request(
        'SELECT COUNT(*)+CAST(n.i AS INT) AS v' || q || ' GROUP BY n ORDER BY v DESC')
        AS t(v numeric)) = ARRAY[4,3,2]::numeric[];
    ASSERT (SELECT count(*)=3 AND bool_and(v=2) FROM gql.request(
        'SELECT GRAPH_ID(n) AS k, COUNT(*)+1 AS v' || q) AS t(k gql.graphid,v numeric));
    ASSERT (SELECT v=4 FROM gql.request(
        'SELECT SUM(1)+1 AS v' || q || ' HAVING SUM(1)+1=4 ORDER BY SUM(2)+1') AS t(v numeric));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'SELECT SUM(1)+1 AS v' || q || ' HAVING COUNT(*)>3') AS t(v numeric));
    ASSERT ARRAY(SELECT v FROM gql.request(
        'SELECT DISTINCT COUNT(*)+1 AS v' || q || ' GROUP BY n ORDER BY v')
        AS t(v numeric)) = ARRAY[2]::numeric[];

    ASSERT (SELECT v=4 FROM gql.request('SELECT SUM(1)+1 AS v' || paths) AS t(v numeric));
    ASSERT ARRAY(SELECT v FROM gql.request('SELECT COUNT(*)+1 AS v' || paths ||
        ' GROUP BY b ORDER BY v') AS t(v numeric)) = ARRAY[2,3]::numeric[];
    ASSERT ARRAY(SELECT v FROM gql.request('SELECT COUNT(e.x)+1 AS v' || paths)
        AS t(v numeric) ORDER BY v) = ARRAY[2,2,3]::numeric[];
    ASSERT (SELECT v=3 FROM gql.request(
        'SELECT SUM(1)+1 AS v FROM gr MATCH ANY SHORTEST (a:S)-[e:R]->{1,2}(b)') AS t(v numeric));

    source := 'SELECT SUM(1)+1 AS v, 1+COUNT(*) AS w' || q;
    ASSERT ARRAY(SELECT character_position FROM gql.flag(source) WHERE feature_id=implicit) = ARRAY[1];
    ASSERT ARRAY(SELECT character_position FROM gql.flag(
        'SELECT GRAPH_ID(n) AS k, SUM(1)+1 AS v' || q) WHERE feature_id=implicit) = ARRAY[1];
    FOR source IN VALUES ('SELECT SUM(1)+1 AS v'), (source || ' GROUP BY ()'),
        ('SELECT COUNT(e.x)+1 AS v' || paths),
        ('SELECT COUNT(e.x) AS v' || paths)
    LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(source) WHERE feature_id IN
            (implicit,'PGGQL_VERTICAL_AGGREGATE_SUBEXPRESSION')), source;
    END LOOP;
    FOR source IN VALUES ('SELECT SUM(1)+1 AS v' || q || ' GROUP BY v'),
        ('SELECT COUNT(*)+CAST(n.i AS INT) AS v' || q),
        ('SELECT COUNT(*)+CAST(n.i AS INT) AS v' || q || ' GROUP BY ()'),
        ('SELECT COUNT(*)+COUNT(e.x) AS v' || paths),
        ('SELECT SUM(1)+1 AS v' || q || ' GROUP BY () ORDER BY COUNT(*)+CAST(n.i AS INT)')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(v numeric);
            RAISE EXCEPTION 'accepted invalid grouping in %',source;
        EXCEPTION WHEN grouping_error THEN NULL;
        END;
    END LOOP;
    FOR source IN VALUES ('SELECT SUM(x)+1 AS v FROM { SELECT TRUE AS x }'),
        ('SELECT SUM(COUNT(1))+1 AS v'), ('SELECT (SUM(1))+1 AS v'),
        ('SELECT COALESCE(SUM(1),0)+1 AS v'), ('SELECT SUM(1)+1 AS v' || q || ' WHERE SUM(1)>0')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(v numeric);
            RAISE EXCEPTION 'accepted invalid aggregate in %',source;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    SET LOCAL pg_gql.legacy_vertical_subexpressions = on;
    ASSERT (SELECT v=2 FROM gql.request('SELECT COALESCE(SUM(1),0)+1 AS v') AS t(v numeric));
    PERFORM gql.request('DROP GRAPH gr');
END $$;
DROP EXTENSION pg_gql;
SELECT 'SELECT aggregate expressions, grouping, scope and result pages checked';
