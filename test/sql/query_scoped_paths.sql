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
SET TIME ZONE 'America/Los_Angeles';

-- §4.6.2 D5. Keep the fixture when rolling back each failed procedure.
DO $$
DECLARE
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH gr ANY');
    PERFORM gql.request('USE gr INSERT (:S {i:1})-[:R {x:1}]->(:M {i:2})-[:R {x:2}]->(:T {i:3})');
    COMMIT;

    -- §14.4 and §16.3. Qualify before extending individual input rows.
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY['[1]'::jsonb,'[1,2]'::jsonb]
        FROM gql.request('USE gr OPTIONAL MATCH (a:S)-[e:R]->{1,2}(b)
            RETURN COLLECT_LIST(e.x) AS v') AS t(v jsonb));
    ASSERT (SELECT v=0 AND w='[]'::jsonb FROM gql.request('USE gr OPTIONAL MATCH (a:S)-[e:Z]->{0,2}(b)
        RETURN COUNT(e.x) AS v, COLLECT_LIST(e.x) AS w') AS t(v bigint,w jsonb));
    ASSERT (SELECT v IS NULL AND w IS NULL FROM gql.request('USE gr OPTIONAL MATCH (a:S)-[e:Z]->{1,2}(b)
        RETURN COUNT(e.x) AS v, COLLECT_LIST(e.x) AS w') AS t(v bigint,w jsonb));
    ASSERT (SELECT v FROM gql.request('USE gr OPTIONAL MATCH (a:S)-[e:R]->{1,2}(b)
        WHERE b.i=999 RETURN b.i IS NULL AS v') AS t(v boolean));
    ASSERT (SELECT u AND v FROM gql.request('USE gr MATCH (a:S) OPTIONAL MATCH (a)-[e:R]->{1,2}(b)
        WHERE b.i=999 RETURN a.i=1 AS u,b.i IS NULL AS v') AS t(u boolean,v boolean));
    ASSERT (SELECT array_agg(w ORDER BY v) = ARRAY['[2]'::jsonb,NULL] FROM gql.request(
        'USE gr MATCH (a:S)-[e:R]->{1,2}(b) OPTIONAL MATCH (b)-[f:R]->{1,2}(c) WHERE c.i=3
         RETURN COLLECT_LIST(e.x) AS v,COLLECT_LIST(f.x) AS w') AS t(v jsonb,w jsonb));
    ASSERT (SELECT v='[1]' AND w='[2]' FROM gql.request(
        'USE gr OPTIONAL MATCH (a:S)-[e:R]->{1,2}(b)-[f:R]->{1,2}(c)
         RETURN COLLECT_LIST(e.x) AS v,COLLECT_LIST(f.x) AS w') AS t(v jsonb,w jsonb));
    ASSERT (SELECT v IS NULL FROM gql.request(
        'USE gr OPTIONAL MATCH p = (a:S)-[e:Z]->{1,2}(b) RETURN PATH_LENGTH(p) AS v') AS t(v integer));

    -- §14.12, §16.13, §19.4. The SELECT filter sees the extended table.
    ASSERT NOT EXISTS (SELECT FROM gql.request('USE gr SELECT b.i AS v FROM CURRENT_GRAPH
        OPTIONAL MATCH (a:S)-[e:Z]->{1,2}(b) WHERE b IS NOT NULL') AS t(v gql.property_scalar));
    ASSERT (SELECT v='[1]' FROM gql.request('USE gr SELECT COLLECT_LIST(e.x) AS v, COUNT(e.x) AS sort_key FROM CURRENT_GRAPH
        OPTIONAL MATCH (a:S)-[e:R]->{1,2}(b) WHERE EXISTS { MATCH (b)-[f:R]->{1,2}(c:T) }
        ORDER BY sort_key LIMIT 1') AS t(v jsonb, sort_key bigint));
    ASSERT (SELECT v='[1,2]' FROM gql.request('USE gr SELECT COLLECT_LIST(e.x) AS v, COUNT(e.x) AS sort_key FROM CURRENT_GRAPH
        MATCH (a:S)-[e:R]->{1,2}(b) ORDER BY sort_key DESC LIMIT 1') AS t(v jsonb, sort_key bigint));
    -- The legacy planner also accepts discarded input variables inside sort keys.
    SET LOCAL pg_gql.legacy_select_grouping = on;
    ASSERT (SELECT v='[1]' FROM gql.request('USE gr SELECT COLLECT_LIST(e.x) AS v FROM CURRENT_GRAPH
        OPTIONAL MATCH (a:S)-[e:R]->{1,2}(b) WHERE EXISTS { MATCH (b)-[f:R]->{1,2}(c:T) }
        ORDER BY COUNT(e.x) LIMIT 1') AS t(v jsonb));
    ASSERT (SELECT v='[1,2]' FROM gql.request('USE gr SELECT COLLECT_LIST(e.x) AS v FROM CURRENT_GRAPH
        MATCH (a:S)-[e:R]->{1,2}(b) ORDER BY COUNT(e.x) DESC LIMIT 1') AS t(v jsonb));
    SET LOCAL pg_gql.legacy_select_grouping = off;
    ASSERT (SELECT v=1 FROM gql.request('USE gr SELECT COUNT(*) AS v FROM CURRENT_GRAPH
        OPTIONAL MATCH (a:S)-[e:R]->{1,2}(b) WHERE NOT EXISTS { MATCH (b)-[f:R]->{1,2}(c:T) }') AS t(v bigint));
    ASSERT (SELECT v='[1]' FROM gql.request('USE gr SELECT v FROM CURRENT_GRAPH {
        OPTIONAL MATCH (a:S)-[e:R]->{1,2}(b) RETURN COLLECT_LIST(e.x) AS v ORDER BY COUNT(e.x) LIMIT 1
        }') AS t(v jsonb));
    ASSERT (SELECT gql._property_frame_to_jsonb(v)='3' FROM gql.request('USE gr SELECT v FROM CURRENT_GRAPH {
        MATCH (a:S)-[e:R]->{1,2}(b) RETURN b.i AS v } WHERE v=3') AS t(v gql.property_scalar));
    ASSERT (SELECT array_agg(v ORDER BY v)=ARRAY[false,true,true] FROM gql.request('USE gr MATCH (a)
        RETURN EXISTS { MATCH (x:S)-[e:R]->{1,2}(b) WHERE b.i=a.i } AS v') AS t(v boolean));
    ASSERT (SELECT array_agg(v ORDER BY v)=ARRAY[false,true,true] FROM gql.request('USE gr MATCH (a)
        RETURN EXISTS { SELECT b.i AS v FROM CURRENT_GRAPH OPTIONAL MATCH (a)-[e:R]->{1,2}(b)
        WHERE b IS NOT NULL } AS v') AS t(v boolean));
    ASSERT (SELECT array_agg(v ORDER BY v)=ARRAY[false,false,true] FROM gql.request('USE gr MATCH (a)
        RETURN EXISTS { SELECT a.i AS v FROM CURRENT_GRAPH OPTIONAL MATCH (a)-[e:Z]->{1,2}(b)
        WHERE a.i=1 } AS v') AS t(v boolean));
    ASSERT (SELECT array_agg(v ORDER BY v)=ARRAY[false,false,false] FROM gql.request('USE gr MATCH (a)
        RETURN EXISTS { MATCH (a)-[e:R]->{1,2}(b) RETURN b.i AS v LIMIT 0 } AS v') AS t(v boolean));

    -- A single optional clause extends all of its patterns together.
    ASSERT (SELECT v IS NULL FROM gql.request('USE gr OPTIONAL MATCH
        (a:S)-[e:R]->{1,2}(b), (b)-[q:Z]->(c:T) RETURN COLLECT_LIST(e.x) AS v') AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v)=ARRAY['[1]'::jsonb,NULL,NULL] FROM gql.request(
        'USE gr MATCH (a) OPTIONAL MATCH (a)-[e:R]->{1,2}(b), (b)-[q:R]->(c:T)
         RETURN COLLECT_LIST(e.x) AS v') AS t(v jsonb));
    ASSERT (SELECT count(*)=0 FROM gql.request('USE gr SELECT COUNT(*) AS v FROM CURRENT_GRAPH
        MATCH DIFFERENT EDGES (a:S)-[e:R]->{1,2}(b), (a)-[q:R]->(c:M)') AS t(v bigint));
    ASSERT (SELECT v='[1]' FROM gql.request('USE gr SELECT COLLECT_LIST(e.x) AS v FROM CURRENT_GRAPH
        OPTIONAL MATCH (a:S)-[e:R]->{1,2}(b), (b)-[f:R]->{1,2}(c:T)
        WHERE EXISTS { MATCH (b:M) }') AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v)=ARRAY[false,false,true] FROM gql.request('USE gr MATCH (a)
        RETURN EXISTS { MATCH (x:S)-[e:R]->{1,2}(b)
            WHERE EXISTS { MATCH (b)-[z:R]->{1,2}(c:T) WHERE c.i=a.i } } AS v') AS t(v boolean));
    ASSERT (SELECT (v).directed AND (v).label='R' FROM gql.request(
        'USE gr OPTIONAL MATCH (a:S)-[q:R]->(x)-[e:R]->{1,2}(b) RETURN q AS v') AS t(v gql.typed_edge_value));
    ASSERT (SELECT v IS NULL FROM gql.request(
        'USE gr OPTIONAL MATCH (a:S)-[q:Z]->(x)-[e:R]->{1,2}(b) RETURN q AS v') AS t(v gql.typed_edge_value));
    ASSERT (SELECT v='[1,2]' FROM gql.request('USE gr SELECT COLLECT_LIST(e.x) AS v FROM CURRENT_GRAPH
        OPTIONAL MATCH ALL SHORTEST (a:S)-[e:R]->+(b:T)') AS t(v jsonb));
    ASSERT (SELECT gql._property_frame_to_jsonb(v)='3' FROM gql.request('USE gr SELECT b.i AS v
        FROM CURRENT_GRAPH MATCH (a:S)-[e:R]->{1,2}(b) ORDER BY b.i DESC LIMIT 1') AS t(v gql.property_scalar));

    -- Each SELECT source owns its group. The same ID can occur in both graphs.
    PERFORM gql.request('CREATE GRAPH gr2 ANY');
    PERFORM gql.request('USE gr2 INSERT (:S {i:1})-[:R {x:99}]->(:T {i:2})');
    ASSERT (SELECT v='[1]' FROM gql.request('USE gr2 SELECT COLLECT_LIST(e.x) AS v
        FROM gr MATCH (a:S)-[e:R]->{1,2}(b) WHERE b.i=2') AS t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY v)=ARRAY['[1]'::jsonb,'[1,2]'::jsonb] AND bool_and(w='[99]')
        FROM gql.request('SELECT COLLECT_LIST(e.x) AS v, COLLECT_LIST(f.x) AS w
        FROM gr MATCH (a:S)-[e:R]->{1,2}(b), gr2 MATCH (c:S)-[f:R]->{1,2}(d)') AS t(v jsonb,w jsonb));
    ASSERT (SELECT v FROM gql.request('RETURN EXISTS { SELECT COLLECT_LIST(e.x) AS v
        FROM gr MATCH (a:S)-[e:R]->{1,2}(b) WHERE b.i=3 } AS v') AS t(v boolean));
    PERFORM gql.request('DROP GRAPH gr2');

    -- A dependency on a peer pattern must be checked after joining its bindings.
    ASSERT (SELECT array_agg(v ORDER BY v)=ARRAY['[1]'::jsonb,'[1,2]'::jsonb] FROM gql.request(
        'USE gr SELECT COLLECT_LIST(e.x) AS v FROM CURRENT_GRAPH MATCH
         (a:S)-[e:R]->{1,2}(b), (c WHERE c.i=b.i)') AS t(v jsonb));
    ASSERT (SELECT v IS NULL FROM gql.request('USE gr SELECT COLLECT_LIST(e.x) AS v FROM CURRENT_GRAPH
        OPTIONAL MATCH (a:S)-[e:R]->{1,2}(b) WHERE b.i=99 WHERE b IS NULL') AS t(v jsonb));

    FOREACH q IN ARRAY ARRAY[
        'USE gr OPTIONAL MATCH (a)-[e:R]->{1,2}(b) RETURN b.i AS v',
        'USE gr MATCH (a) RETURN EXISTS { MATCH (a)-[e:R]->{1,2}(b) } AS v'
    ] LOOP
        BEGIN
            IF q LIKE '%EXISTS%' THEN
                PERFORM FROM gql.request(q,p_max_states=>1) AS t(v boolean);
            ELSE
                PERFORM FROM gql.request(q,p_max_states=>1) AS t(v gql.property_scalar);
            END IF;
            RAISE EXCEPTION 'state limit was lost in %',q;
        EXCEPTION WHEN SQLSTATE '54000' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;

    -- Selection precedes the clause filter. The longer path cannot replace the shortest.
    PERFORM gql.request('USE gr MATCH (a:S),(b:T) INSERT (a)-[:R {x:9}]->(b)');
    ASSERT (SELECT v IS NULL FROM gql.request('USE gr OPTIONAL MATCH ALL SHORTEST (a:S)-[e:R]->{1,2}(b:T)
        WHERE COUNT(e.x)=2 RETURN COLLECT_LIST(e.x) AS v') AS t(v jsonb));
END $$;

-- The SQL session zone and the current GQL displacement intentionally differ.
DO $$
DECLARE
    bad text;
BEGIN
    PERFORM gql.request($q$SESSION SET TIME ZONE '+09:30'$q$);
    ASSERT (SELECT v=timestamp '2024-01-01 11:00:00' FROM gql.request($q$
        RETURN DATETIME '2024-01-01T11:00:00' AS v$q$) AS t(v timestamp));
    ASSERT (SELECT v='2024-01-01T11:00:00+03:30' FROM gql.request($q$
        RETURN CAST(CASE 1 WHEN 1 THEN DATETIME '2024-01-01T11:00:00+03:30'
            ELSE LOCAL DATETIME '2020-02-05T00:00:00' END AS STRING) AS v$q$) AS t(v text));
    ASSERT (SELECT v='2024-01-01T11:00:00+03:30' FROM gql.request($q$
        RETURN CAST(NULLIF(ZONED DATETIME '2024-01-01T11:00:00+03:30',NULL) AS STRING) AS v$q$) AS t(v text));
    ASSERT (SELECT v=timestamp '2024-01-31 23:30:00' FROM gql.request($q$
        RETURN CAST(CASE WHEN FALSE THEN ZONED DATETIME '2024-01-01T11:00:00+03:30'
            ELSE ZONED DATETIME '2024-02-01T00:00:00-00:30' END AS LOCAL DATETIME) AS v$q$) AS t(v timestamp));
    ASSERT (SELECT v='["2024-01-01T14:30:00"]' FROM gql.request($q$
        LET x TYPED LIST<LOCAL DATETIME> = [COALESCE(NULL,ZONED DATETIME '2024-01-01T11:00:00+03:30')]
        RETURN x AS v$q$) AS t(v jsonb));
    ASSERT (SELECT v='["2024-01-01T11:00:00+09:30", "2024-01-01T11:00:00-03:30"]'
        FROM gql.request($q$RETURN [LOCAL DATETIME '2024-01-01T11:00:00',
            ZONED DATETIME '2024-01-01T11:00:00-03:30'] AS v$q$) AS t(v jsonb));
    ASSERT (SELECT v=timestamp '2024-01-01 07:30:00' FROM gql.request($q$
        RETURN CAST(CAST('2024-01-01T11:00:00-0330' AS ZONED DATETIME) AS LOCAL DATETIME) AS v$q$) AS t(v timestamp));
    ASSERT (SELECT v::time=time '11:00:00' AND extract(timezone FROM v)=-12600 FROM gql.request($q$
        RETURN CAST(ZONED DATETIME '2024-01-01T11:00:00-03:30' AS ZONED TIME) AS v$q$) AS t(v timetz));
    -- A time has no date to carry across midnight. Attach the GQL date after the shift.
    ASSERT (SELECT v=(statement_timestamp() AT TIME ZONE 'UTC' + interval '09:30')::date + time '01:30:00'
        FROM gql.request($q$RETURN CAST(ZONED TIME '23:30:00+02:00' AS LOCAL DATETIME) AS v$q$)
        AS t(v timestamp));
    ASSERT (SELECT v=time '14:30:00' FROM gql.request($q$
        RETURN CAST(ZONED TIME '11:00:00+03:30' AS LOCAL TIME) AS v$q$) AS t(v time));
    ASSERT (SELECT v='2024-01-01T11:00:00+00:00' FROM gql.request($q$
        RETURN CAST(DATETIME '2024-01-01T11:00:00Z' AS STRING) AS v$q$) AS t(v text));
    ASSERT (SELECT v='2024-01-02T05:44:59.5' FROM gql.request($q$
        RETURN CAST(CAST(ZONED DATETIME '2024-01-01T23:59:59.500+05:45' AS LOCAL DATETIME)
            AS STRING) AS v$q$) AS t(v text));
    ASSERT (SELECT v='["2024-01-01T12:00:00+03:30"]' FROM gql.request($q$
        RETURN [DATETIME '2024-01-01T11:00:00+03:30' + DURATION 'PT1H'] AS v$q$) AS t(v jsonb));
    ASSERT (SELECT v='2024-03-07T00:00:00-08:00' FROM gql.request($q$
        RETURN CAST(DURATION 'P1M' + ZONED DATETIME '2024-02-07T00:00:00-08:00' AS STRING) AS v$q$) AS t(v text));
    ASSERT (SELECT v=timestamp '2023-12-31 14:30:00' FROM gql.request($q$
        RETURN CAST(DATETIME '2024-01-01T11:00:00+03:30' - DURATION 'P1D' AS LOCAL DATETIME) AS v$q$) AS t(v timestamp));
    FOREACH bad IN ARRAY ARRAY['+01:60','+14:15','-99:00'] LOOP
        BEGIN
            PERFORM FROM gql.request(format('RETURN [DATETIME %L] AS v','2024-01-01T11:00:00'||bad)) AS t(v jsonb);
            RAISE EXCEPTION 'accepted invalid displacement %',bad;
        EXCEPTION WHEN SQLSTATE '22007' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    -- §19.3 and §22.11. Equal instants may carry different offsets.
    -- The later instant here sorts earlier if compared as local text.
    ASSERT (SELECT v FROM gql.request($q$
        RETURN ZONED DATETIME '2024-01-01T11:00:00-00:30' AS k
        NEXT RETURN k = ZONED DATETIME '2024-01-01T11:30:00+00:00' AND
                    k > ZONED DATETIME '2024-01-01T11:30:00+01:00' AND
                    k < ZONED DATETIME '2024-01-01T11:30:00.000001+00:00' AS v$q$) AS t(v boolean));
    ASSERT (SELECT v FROM gql.request($q$
        LET k = ZONED DATETIME '2024-01-01T00:00:00+14:00'
        RETURN CASE k WHEN ZONED DATETIME '2023-12-30T20:00:00-14:00'
                      THEN TRUE ELSE FALSE END AS v$q$) AS t(v boolean));
    ASSERT (SELECT v FROM gql.request($q$
        USE gr MATCH (n:S)
        RETURN NULLIF(ZONED DATETIME '2024-01-01T11:00:00-00:30',
                      ZONED DATETIME '2024-01-01T11:30:00+00:00') IS NULL AS v$q$) AS t(v boolean));
    ASSERT (SELECT v='2024-01-01T11:00:00-00:30' FROM gql.request($q$
        RETURN CAST(NULLIF(ZONED DATETIME '2024-01-01T11:00:00-00:30',
                           ZONED DATETIME '2024-01-01T11:00:00+00:00') AS STRING) AS v$q$) AS t(v text));
    ASSERT (SELECT v IS NULL FROM gql.request($q$
        RETURN CAST(NULL AS ZONED DATETIME) <> ZONED DATETIME '2024-01-01T11:00:00+00:00' AS v$q$) AS t(v boolean));
    -- NEXT retains the displacement for GQL consumers, including a
    -- second rename. A direct SQL projection still returns the instant.
    ASSERT (SELECT v='2024-01-01T00:00:00.5+09:30' FROM gql.request($q$
        RETURN CAST(LOCAL DATETIME '2024-01-01T00:00:00.5' AS ZONED DATETIME) AS k
        NEXT RETURN k AS d NEXT RETURN CAST(d AS STRING) AS v$q$) AS t(v text));
    ASSERT (SELECT v=timestamptz '2024-01-01 11:30:00+00' FROM gql.request($q$
        RETURN ZONED DATETIME '2024-01-01T11:00:00-00:30' AS k
        NEXT RETURN k AS v$q$) AS t(v timestamptz));
    ASSERT (SELECT v=timestamp '2024-01-01 10:30:00' FROM gql.request($q$
        RETURN ZONED DATETIME '2024-01-01T11:00:00-00:30' AS k
        NEXT RETURN CAST(k AS LOCAL DATETIME) AS v$q$) AS t(v timestamp));
    ASSERT (SELECT v='["2024-01-01T11:05:00-00:30"]' FROM gql.request($q$
        USE gr MATCH (n:S) RETURN ZONED DATETIME '2024-01-01T11:00:00-00:30' AS k
        NEXT RETURN [k + DURATION 'PT5M'] AS v$q$) AS t(v jsonb));
    ASSERT (SELECT v='2024-01-01T11:00:00+05:45' FROM gql.request($q$
        RETURN ZONED DATETIME '2024-01-01T11:00:00+05:45' AS k
        NEXT USE gr MATCH (n:S) RETURN CAST(COALESCE(k,NULL) AS STRING) AS v$q$) AS t(v text));
    ASSERT (SELECT v='2024-01-01T11:00:00-00:30' FROM gql.request($q$
        RETURN CASE WHEN TRUE THEN ZONED DATETIME '2024-01-01T11:00:00-00:30' ELSE NULL END AS k
        NEXT SELECT CAST(k AS STRING) AS v$q$) AS t(v text));
    ASSERT (SELECT v IS NULL FROM gql.request($q$
        RETURN CAST(NULL AS ZONED DATETIME) AS k
        NEXT RETURN CAST(k AS STRING) AS v$q$) AS t(v text));
    PERFORM gql.request('SESSION RESET TIME ZONE');
    PERFORM gql.request('DROP GRAPH gr');
END $$;
DROP EXTENSION pg_gql;
SELECT 'scoped typed paths and temporal displacements checked';
