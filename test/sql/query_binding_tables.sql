-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
-- Named MATCH cases retain local/extension evidence; an empty flag array
-- for a guarded scope does not establish minimum conformance.
SET search_path = pg_catalog, gql;
SELECT gql.request('CREATE GRAPH bag ANY');
SELECT gql.request('SESSION SET GRAPH bag');
SELECT gql.request('INSERT (:N {k:1}),(:N {k:2}),(:N {k:3})');

-- §14.11 GR 3 b) and GR 4. The unit aggregate runs at each
-- occurrence, even when every projected row has the same value.
SET client_min_messages = warning;
\set VERBOSITY sqlstate
\echo nine occurrences before DISTINCT
DO $return_occurrences$
DECLARE
    q text;
BEGIN
    q := 'MATCH (n:N),(:N) RETURN DISTINCT n AS x,COUNT(n.missing) AS c ORDER BY x,c';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'],q;
    ASSERT (SELECT count(*)=3 AND count(DISTINCT (x).id)=3 AND bool_and(c=0)
            FROM gql.request(q) t(x gql.typed_node_value,c bigint));
END $return_occurrences$;
\echo one selected probe per row
DO $return_split$
DECLARE
    q text;
BEGIN
    q := 'MATCH (n:N) RETURN DISTINCT COALESCE(' ||
         repeat('NULLIF(EXISTS { RETURN TRUE AS v },TRUE),',520) ||
         'EXISTS { RETURN COUNT(n.missing) AS x }, EXISTS { RETURN COUNT(NULL) AS y }) AS hit';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
    ASSERT (SELECT count(*)=1 AND bool_and(hit) FROM gql.request(q) t(hit boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request(replace(q,'(n:N)','(n:Missing)')) t(hit boolean));
END $return_split$;

-- GQ13 and GQ20. The page belongs to a child statement, so a host
-- cursor cannot drain its input. A later empty result still requires
-- every earlier RETURN to finish, including the last input row.
\echo three discarded rows before NEXT
BEGIN;
DO $return_child_page$
DECLARE
    q text;
BEGIN
    q := 'MATCH (n:N) RETURN COUNT(n.missing) AS c LIMIT 0 NEXT RETURN c';
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(c bigint));
    BEGIN
        PERFORM FROM gql.request('MATCH (n:N) RETURN 1/0 AS x LIMIT 0 NEXT RETURN x') t(x numeric);
        RAISE EXCEPTION 'terminal LIMIT suppressed a failed RETURN';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
END $return_child_page$;
ROLLBACK;
\echo three correlated evaluations before NEXT
DO $return_child_order$
BEGIN
    ASSERT (SELECT count(*)=1 AND bool_and(hit) FROM gql.request(
        'MATCH (n:N) RETURN EXISTS { RETURN COUNT(n.missing) AS c } AS hit
         ORDER BY hit OFFSET 1 LIMIT 1 NEXT RETURN hit') t(hit boolean));
    ASSERT (SELECT (x).id::text='2' FROM gql.request(
        'MATCH (n:N) RETURN n AS x ORDER BY x DESC OFFSET 1 LIMIT 1 NEXT RETURN x')
            t(x gql.typed_node_value));
END $return_child_order$;
\echo six evaluations in two paged branches
DO $return_branch_page$
BEGIN
    ASSERT (SELECT count(*)=1 AND min(c)=0 FROM gql.request(
        'MATCH (n:N) RETURN COUNT(n.missing) AS c LIMIT 1 UNION ALL
         MATCH (m:N) RETURN COUNT(m.missing) AS c LIMIT 0') t(c bigint));
END $return_branch_page$;
\set VERBOSITY default
SET client_min_messages = error;

CREATE FUNCTION pg_temp.check_binding_layout(boolean) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_binding_layout' LANGUAGE C STRICT;

-- §§15.1–2. CALL sees a scoped single-row record. The caller retains
-- even unimported columns, and OPTIONAL fills an empty result once per row.
DO $inline_call$
DECLARE
    q text;
BEGIN
    FOREACH q IN ARRAY ARRAY[
        'CALL (missing) { RETURN 1 AS x } RETURN x',
        'RETURN 1 AS x NEXT CALL () { RETURN x+1 AS y } RETURN y',
        'RETURN 1 AS x NEXT CALL (x,x) { RETURN x+1 AS y } RETURN y',
        'RETURN 1 AS x,2 AS z NEXT CALL (z) { RETURN x+1 AS y } RETURN y',
        'LET x=1 CALL () { RETURN x+1 AS y } RETURN y',
        'RETURN 1 AS x NEXT LET z=x+1 CALL (z) { RETURN x+1 AS y } RETURN y',
        'RETURN 1 AS x NEXT CALL () { RETURN 2 AS x } RETURN x',
        'RETURN 1 AS x NEXT OPTIONAL CALL (x) { RETURN x AS y LIMIT 0 } YIELD y AS x RETURN x'
    ] LOOP
        BEGIN
            PERFORM * FROM gql.request(q) AS t(v numeric);
            RAISE EXCEPTION 'invalid CALL scope accepted for %', q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT (x,y) = (1,2) FROM gql.request(
        'RETURN 1 AS x NEXT CALL (x) { RETURN x+1 AS y } RETURN x,y') t(x numeric,y numeric));
    ASSERT (SELECT (x,y,z) = (1,3,2) FROM gql.request(
        'RETURN 1 AS x,2 AS z NEXT CALL (z) { RETURN z+1 AS v } YIELD v AS y RETURN x,y,z')
        t(x numeric,y numeric,z numeric));
    ASSERT (SELECT (x,y) = (1,2) FROM gql.request(
        'RETURN 1 AS x NEXT CALL { CALL (x) { RETURN x+1 AS z } RETURN z AS y } RETURN x,y')
        t(x numeric,y numeric));
    ASSERT (SELECT count(*)=2 AND bool_and(x=1) AND array_agg(y ORDER BY y)=ARRAY[2,4]::numeric[]
        FROM gql.request('RETURN 1 AS x NEXT CALL (x) { RETURN x+1 AS y UNION ALL RETURN x+3 AS y }
            RETURN x,y') t(x numeric,y numeric));
    ASSERT (SELECT count(*)=1 AND count(v)=0 FROM gql.request(
        'OPTIONAL CALL { RETURN 1 AS v LIMIT 0 } RETURN v') t(v numeric));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'CALL { RETURN 1 AS v LIMIT 0 } RETURN v') t(v numeric));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'RETURN 1 AS x LIMIT 0 NEXT OPTIONAL CALL () { RETURN 2 AS y } RETURN x,y')
        t(x numeric,y numeric));
    ASSERT (SELECT count(*)=3 AND count(y)=1 AND max(y)=3 AND
        bool_and((x=2)=(y IS NOT NULL)) FROM gql.request(
        'MATCH (n:N) RETURN CAST(n.k AS INT) AS x NEXT OPTIONAL CALL (x)
            { FILTER x=2 RETURN x+1 AS y } RETURN x,y') t(x int,y numeric));
    ASSERT (SELECT count(*)=3 FROM gql.request(
        'MATCH (:N) CALL () { RETURN 1 AS x } RETURN x') t(x numeric));
    ASSERT (SELECT count(*)=3 AND count(DISTINCT v)=3 AND bool_and(v=y)
        FROM gql.request('MATCH (n:N) CALL (n) { MATCH (m:N) WHERE m.k=n.k RETURN m }
            RETURN CAST(n.k AS INT) AS v,CAST(m.k AS INT) AS y') t(v int,y int));
    ASSERT (SELECT y=12 FROM gql.request(
        'MATCH (n:N) FILTER n.k=2 LET z=10 CALL (n,z) { RETURN CAST(n.k AS INT)+z AS y } RETURN y')
        t(y numeric));
    ASSERT (SELECT count(*)=3 AND count(DISTINCT v)=3 AND bool_and(x=1 AND y=2)
        FROM gql.request('RETURN 1 AS x NEXT CALL { MATCH (n:N) CALL (x) { RETURN x+1 AS y }
            RETURN * } RETURN x,y,CAST(n.k AS INT) AS v') t(x numeric,y numeric,v int));
    ASSERT (SELECT count(*)=3 AND count(DISTINCT v)=3 FROM gql.request(
        'MATCH (n:N) CALL (n) { MATCH (n) RETURN CAST(n.k AS INT) AS v } RETURN v') t(v int));
    ASSERT (SELECT count(*)=9 AND count(DISTINCT (v,w))=9 FROM gql.request(
        'MATCH (n:N) CALL () { MATCH (m:N) RETURN m }
            RETURN CAST(n.k AS INT) AS v,CAST(m.k AS INT) AS w') t(v int,w int));
    ASSERT (SELECT count(*)=3 AND count(DISTINCT z)=3 AND bool_and(y=z+1)
        FROM gql.request('MATCH (n:N) LET z=CAST(n.k AS INT)
            CALL (z) { RETURN z+1 AS y } RETURN z,y') t(z int,y numeric));
    ASSERT (SELECT (x,z,y)=(1,2,3) FROM gql.request(
        'RETURN 1 AS x NEXT LET z=x+1 CALL (z) { RETURN z+1 AS y } RETURN x,z,y')
        t(x numeric,z numeric,y numeric));
    -- The SQL API historically treats scope lists as syntax only.
    ASSERT (SELECT x='1' FROM gql.query('bag',
        'CALL (missing) { RETURN 1 AS x } RETURN x') t(x jsonb));
    ASSERT (SELECT x='1' FROM gql.query_typed('bag',
        'CALL (missing) { RETURN 1 AS x } RETURN x',ARRAY[]::gql.parameter[]) t(x jsonb));
END $inline_call$;

-- §§9.2, 14.2 and 15.2. NEXT replaces the table but keeps the fixed
-- record. An unimported caller name may be bound locally and discarded.
DO $inline_next$
DECLARE
    q text;
BEGIN
    ASSERT (SELECT z=2 FROM gql.request(
        'CALL { RETURN 1 AS x NEXT RETURN x+1 AS z } RETURN z') t(z numeric));
    ASSERT (SELECT (x,z)=(1,4) FROM gql.request(
        'RETURN 1 AS x NEXT CALL (x) { RETURN x+1 AS a NEXT YIELD a AS v
            RETURN v+x AS b NEXT RETURN b+x AS z } RETURN x,z') t(x numeric,z numeric));
    ASSERT (SELECT (x,z)=(1,4) FROM gql.request(
        'RETURN 1 AS x NEXT CALL () { RETURN 4 AS x NEXT RETURN x AS z } RETURN x,z')
        t(x numeric,z numeric));
    ASSERT (SELECT (x,z)=(1,2) FROM gql.request(
        'RETURN 1 AS x NEXT CALL { RETURN x AS a NEXT CALL (x,a) { RETURN x+a AS b }
            RETURN b AS z } RETURN x,z') t(x numeric,z numeric));
    ASSERT (SELECT (x,z)=(1,5) FROM gql.request(
        'RETURN 1 AS x NEXT CALL { VALUE v=2 RETURN x+v AS a NEXT RETURN a+v AS z }
            RETURN x,z') t(x numeric,z numeric));
    ASSERT (SELECT (x,z)=(1,2) FROM gql.request(
        'RETURN 1 AS x NEXT CALL { SELECT x AS a NEXT SELECT a+x AS z } RETURN x,z')
        t(x numeric,z numeric));
    ASSERT (SELECT (x,a)=(1,1) FROM gql.request(
        'RETURN 1 AS x NEXT CALL { RETURN x AS a NEXT RETURN * } RETURN *') t(a numeric,x numeric));
    ASSERT (SELECT x=1 AND z IS NULL FROM gql.request(
        'RETURN 1 AS x NEXT OPTIONAL CALL { RETURN x AS a LIMIT 0 NEXT RETURN a AS z }
            RETURN x,z') t(x numeric,z numeric));
    ASSERT (SELECT array_agg(z ORDER BY z)=ARRAY[2,4,6]::numeric[] FROM gql.request(
        'MATCH (n:N) CALL (n) { MATCH (n) RETURN CAST(n.k AS INT) AS a
            NEXT MATCH (n) RETURN a+CAST(n.k AS INT) AS z } RETURN z') t(z numeric));
    ASSERT (SELECT array_agg(z ORDER BY z)=ARRAY[2,3,3,4]::numeric[] FROM gql.request(
        'RETURN 1 AS x NEXT CALL { RETURN x AS a UNION ALL RETURN x+1 AS a
            NEXT RETURN a+x AS b UNION ALL RETURN a+2 AS b NEXT RETURN b AS z }
            RETURN z') t(z numeric));
    ASSERT (SELECT y=3 FROM gql.request(
        'RETURN 1 AS x NEXT CALL (x) { RETURN x AS a NEXT LET z=x+a
            CALL (z) { RETURN z+1 AS b } RETURN b AS y } RETURN y') t(y numeric));
    ASSERT (SELECT count(*)=1 AND bool_and(v='[{"a":1}]'::jsonb) FROM gql.request(
        'CALL { RETURN TABLE { RETURN 1 AS a } AS tbl NEXT RETURN tbl AS v
            UNION ALL RETURN tbl AS v } RETURN DISTINCT v') t(v jsonb));
    FOREACH q IN ARRAY ARRAY[
        'RETURN 1 AS x NEXT CALL () { RETURN 1 AS a NEXT RETURN a+x AS z } RETURN z',
        'RETURN 1 AS x NEXT CALL { RETURN 1 AS a NEXT YIELD a AS x RETURN x AS z } RETURN z',
        'RETURN 1 AS x NEXT CALL { RETURN 1 AS x NEXT YIELD x AS a RETURN a AS z } RETURN z',
        'RETURN 1 AS x NEXT CALL { RETURN x AS a NEXT LET x=2 RETURN x AS z } RETURN z',
        'RETURN 1 AS x NEXT CALL { VALUE x=2 RETURN x AS a NEXT RETURN a AS z } RETURN z',
        'CALL { VALUE v=1 VALUE v=2 RETURN v AS z } RETURN z',
        'CALL { VALUE v=1 RETURN 1 AS a NEXT YIELD a AS v RETURN v AS z } RETURN z',
        'CALL { LET v=2 RETURN 1 AS a NEXT RETURN a+v AS z } RETURN z',
        'CALL { RETURN 1 AS a NEXT YIELD a AS b RETURN a+b AS z } RETURN z',
        'CALL { RETURN 1 AS a NEXT RETURN a AS b NEXT RETURN a AS z } RETURN z',
        'CALL { RETURN 1 AS a NEXT LET v=2 RETURN v AS z UNION ALL RETURN v AS z } RETURN z',
        'CALL { RETURN 1 AS a NEXT SELECT a AS z } RETURN z',
        'CALL { RETURN 1 AS a NEXT RETURN a AS z UNION ALL SELECT a AS z } RETURN z',
        'RETURN 1 AS x NEXT CALL { RETURN x AS a NEXT CALL (a) { RETURN x+a AS z }
            RETURN z } RETURN z'
    ] LOOP
        BEGIN
            PERFORM * FROM gql.request(q) AS t(z numeric);
            RAISE EXCEPTION 'invalid inline scope accepted for %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT array_agg(feature_id::text ORDER BY character_position)=ARRAY['GP01','GP03','GQ20']
        FROM gql.flag('CALL (x) { RETURN x+1 AS y NEXT RETURN y AS z } RETURN z'));
    -- The historical SQL APIs retain their original grammar.
    q := 'CALL { RETURN 1 AS y NEXT RETURN y AS z } RETURN z';
    BEGIN
        PERFORM * FROM gql.query('bag',q) t(z jsonb);
        RAISE EXCEPTION 'legacy query accepted nested NEXT';
    EXCEPTION WHEN SQLSTATE '42601' THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.query_typed('bag',q,ARRAY[]::gql.parameter[]) t(z jsonb);
        RAISE EXCEPTION 'legacy query_typed accepted nested NEXT';
    EXCEPTION WHEN SQLSTATE '42601' THEN NULL;
    END;
END $inline_next$;

-- §§9.2, 10.3, 15.2. A child imports the computed VALUE, not the
-- initializer or any other field needed by the defining procedure.
-- §4.6.2 D5. End the transaction outside each exception block before the next procedure.
DO $inline_value$
DECLARE
    q text;
BEGIN
    ASSERT (SELECT y=3 FROM gql.request(
        'RETURN 1 AS x NEXT CALL (x) { VALUE v=x+1 RETURN x AS a NEXT
            CALL (v) { RETURN v+1 AS y } RETURN y } RETURN y') t(y numeric));
    ASSERT (SELECT (x,y)=(1,4) FROM gql.request(
        'RETURN 1 AS x NEXT CALL (x) { VALUE v=x+1 VALUE w=v+1 RETURN x AS a NEXT
            CALL (w) { RETURN w+1 AS y } RETURN y } RETURN x,y') t(x numeric,y numeric));
    ASSERT (SELECT y=4 FROM gql.request(
        'RETURN 1 AS x NEXT CALL (x) { VALUE v=x+1 CALL (v) { VALUE w=v+1
            CALL (w) { RETURN w+1 AS y } RETURN y } RETURN y } RETURN y') t(y numeric));
    ASSERT (SELECT y=22 FROM gql.request(
        'CALL { VALUE v=1 RETURN v AS a NEXT CALL () { VALUE v=20 RETURN v+1 AS b }
            RETURN v+b AS y } RETURN y') t(y numeric));
    ASSERT (SELECT array_agg(y ORDER BY y)=ARRAY[1,2,3] FROM gql.request(
        'MATCH (n:N) CALL (n) { VALUE v=n CALL (v) { MATCH (v) RETURN CAST(v.k AS INT) AS y }
            RETURN y } RETURN y') t(y int));
    ASSERT (SELECT array_agg(y ORDER BY y)=ARRAY[2,3,4]::numeric[] FROM gql.request(
        'MATCH (n:N) CALL (n) { VALUE v=CAST(n.k AS INT) CALL (v) { RETURN v+1 AS y }
            RETURN y } RETURN y') t(y numeric));
    ASSERT (SELECT array_agg(y ORDER BY y)=ARRAY[2,3]::numeric[] FROM gql.request(
        'CALL { VALUE v=1 FOR n IN [1,2] CALL (v,n) { RETURN v+n AS y } RETURN y } RETURN y')
        t(y numeric));
    ASSERT (SELECT y=2 FROM gql.request(
        'CALL { VALUE v=1 SELECT v+n AS y FROM { SELECT v AS n } } RETURN y') t(y numeric));
    ASSERT (SELECT y=2 FROM gql.request(
        'CALL { VALUE v=1 RETURN v AS n NEXT ORDER BY n LIMIT 1 CALL (n,v) { RETURN v+n AS y }
            RETURN y } RETURN y') t(y numeric));
    ASSERT (SELECT y=3 FROM gql.request(
        'RETURN 1 AS x NEXT CALL (x) { VALUE v=VALUE { RETURN x+1 AS a }
            CALL (v) { RETURN v+1 AS y } RETURN y } RETURN y') t(y numeric));
    -- Fresh per parent, stable across later declarations and child scopes.
    ASSERT (SELECT count(*)=3 AND bool_and(y='[{"a":1}]'::jsonb) FROM gql.request(
        'MATCH (n:N) CALL (n) { VALUE v=TABLE { RETURN 1 AS a } RETURN v AS t }
            RETURN DISTINCT t AS y') t(y jsonb));
    ASSERT (SELECT y FROM gql.request(
        'CALL { VALUE v=TABLE { RETURN 1 AS a } VALUE w=v CALL (w) { RETURN w AS t }
            RETURN v=t AS y } RETURN y') t(y bool));
    ASSERT (SELECT NOT y FROM gql.request(
        'CALL { VALUE v=TABLE { RETURN 1 AS a } VALUE w=TABLE { RETURN 1 AS a }
            RETURN v=w AS y } RETURN y') t(y bool));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'RETURN 1 AS x LIMIT 0 NEXT CALL (x) { VALUE v=1/0 RETURN 1 AS y } RETURN y')
        t(y numeric));
    ASSERT (SELECT y=3 FROM gql.request(
        'RETURN 1 AS x NEXT CALL (x) { VALUE v TYPED INT8=x+1 RETURN v+1 AS y } RETURN y')
        t(y numeric));
    FOREACH q IN ARRAY ARRAY[
        'RETURN 1 AS x NEXT CALL (x) { VALUE v=x+1 RETURN x AS a NEXT
            CALL (v) { RETURN v+x AS y } RETURN y } RETURN y',
        'RETURN 1 AS x NEXT CALL (x) { VALUE v=x+1 RETURN x AS a NEXT
            CALL (v) { RETURN v+a AS y } RETURN y } RETURN y',
        'RETURN 1 AS x NEXT CALL (x) { VALUE v=x+1 RETURN x AS a NEXT
            CALL () { RETURN v+1 AS y } RETURN y } RETURN y',
        'CALL { VALUE v=1 VALUE w=v+1 CALL (w) { RETURN v+w AS y } RETURN y } RETURN y',
        'CALL { VALUE v=1 RETURN 2 AS y } RETURN v',
        'CALL { VALUE v=v+1 RETURN v AS y } RETURN y',
        'CALL { VALUE v=w+1 VALUE w=2 RETURN v AS y } RETURN y',
        'CALL { VALUE v=1 RETURN 2 AS a NEXT VALUE w=2 RETURN v+w AS y } RETURN y',
        'CALL { VALUE v TYPED STRING=1 RETURN 1 AS y } RETURN y'
    ] LOOP
        BEGIN
            PERFORM * FROM gql.request(q) AS t(y numeric);
            RAISE EXCEPTION 'invalid local VALUE accepted for %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    -- A nonempty call evaluates its declarations even when unused.
    BEGIN
        PERFORM * FROM gql.request('CALL { VALUE v=1/0 RETURN 1 AS y LIMIT 0 } RETURN y') t(y numeric);
        RAISE EXCEPTION 'initializer skipped by empty result';
    EXCEPTION WHEN SQLSTATE '22012' THEN NULL;
    END;
    ROLLBACK;
    BEGIN
        PERFORM * FROM gql.request('CALL { VALUE v TYPED INT8=200 RETURN 1 AS y } RETURN y') t(y numeric);
        RAISE EXCEPTION 'unused out-of-range assignment skipped';
    EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
    END;
    ROLLBACK;
    BEGIN
        PERFORM * FROM gql.request('CALL { VALUE v TYPED INT NOT NULL=NULL RETURN 1 AS y } RETURN y') t(y numeric);
        RAISE EXCEPTION 'unused required VALUE accepted NULL';
    EXCEPTION WHEN SQLSTATE '22004' THEN NULL;
    END;
    ROLLBACK;
END $inline_value$;

-- §§14.8, 20.17 and 22.18. Compute the list element type once, across
-- all branches, and keep the position variable out of that calculation.
DO $for_list$
DECLARE
    q text;
BEGIN
    ASSERT (SELECT array_agg(y ORDER BY y)=ARRAY[2,3]::numeric[] FROM gql.request(
        'FOR n IN [1,1+1] RETURN n+1 AS y') t(y numeric));
    ASSERT (SELECT array_agg(n ORDER BY i)=ARRAY[2,1,2,4]::numeric[] AND
        array_agg(i ORDER BY i)=ARRAY[1,2,3,4]::bigint[] FROM gql.request(
        'FOR n IN [1+1,1,2,2+2] WITH ORDINALITY i RETURN n,i') t(n numeric,i bigint));
    ASSERT (SELECT array_agg(y ORDER BY y)=ARRAY[1,3]::numeric[] FROM gql.request(
        'FOR n IN [1,1+1] WITH OFFSET i RETURN n+i AS y') t(y numeric));
    ASSERT (SELECT v=3 FROM gql.request(
        'FOR n IN [1,1+1] RETURN SUM(n) AS v GROUP BY ()') t(v numeric));
    -- Mixed-case tokens identify the ten set functions, including those
    -- lowered through a dedicated PostgreSQL expression.
    ASSERT (SELECT c=3 AND s=6 AND a=2 AND lo=1 AND hi=3 AND
                   cl @> '[1,2,3]'::jsonb AND jsonb_array_length(cl)=3 AND
                   ss=1 AND abs(sp-sqrt(2.0/3.0))<1e-12 AND pc=1.5 AND pd=1
            FROM gql.request($gql$
                FOR x IN [1e0,2e0,3e0]
                RETURN CoUnT(*) AS c, SuM(x) AS s,
                       AvG(x) AS a, MiN(x) AS lo,
                       MaX(x) AS hi, CoLlEcT_LiSt(x) AS cl,
                       StDdEv_SaMp(x) AS ss,
                       StDdEv_PoP(x) AS sp,
                       PeRcEnTiLe_CoNt(x, 0.25) AS pc,
                       PeRcEnTiLe_DiSc(x, 0.25) AS pd
                GROUP BY ()
            $gql$) AS t(c bigint,s float8,a float8,lo float8,hi float8,cl jsonb,
                        ss float8,sp float8,pc float8,pd float8));

    ASSERT (SELECT count(*)=4 AND count(n)=2 AND sum(n)=3 FROM gql.request(
        'FOR n IN [NULL,1,1+1,NULL] RETURN n') t(n numeric));
    ASSERT (SELECT array_agg(n ORDER BY n)=ARRAY[1,2,4]::float8[] FROM gql.request(
        'FOR n IN [1,2e0,3+1] RETURN n') t(n float8));
    ASSERT (SELECT count(*)=3 AND bool_and(b) FROM gql.request(
        'FOR n IN [1+1,3,4e0] RETURN n NEXT RETURN n IS TYPED FLOAT AS b') t(b bool));
    ASSERT (SELECT count(*)=3 AND count(*) FILTER (WHERE b)=2 FROM gql.request(
        'FOR n IN [1,2e0,"x"] RETURN n NEXT RETURN n IS TYPED FLOAT AS b') t(b bool));
    ASSERT (SELECT jsonb_agg(n ORDER BY i)='[1,2,"x"]'::jsonb FROM gql.request(
        'FOR n IN [1,2e0,"x"] WITH ORDINALITY i RETURN n,i') t(n jsonb,i bigint));
    ASSERT (SELECT array_agg(n ORDER BY n)=ARRAY['one','two'] FROM gql.request(
        'FOR n IN ["one","t"||"wo"] RETURN n') t(n text));
    ASSERT (SELECT count(*)=2 AND bool_and(n) FROM gql.request(
        'FOR n IN [TRUE,1=1] RETURN n') t(n bool));
    ASSERT (SELECT count(*)=2 AND bool_and(y) FROM gql.request(
        'FOR n IN [LOCAL TIME ''11:13:00'',ZONED TIME ''11:13:00+01:00'']
            RETURN n IS TYPED ZONED TIME AS y') t(y bool));
    ASSERT (SELECT array_agg(y ORDER BY y)=ARRAY[2,3]::numeric[] FROM gql.request(
        'CALL { VALUE v=1 FOR n IN [v,v+1] RETURN n+v AS y } RETURN y') t(y numeric));
    ASSERT (SELECT array_agg(y ORDER BY y)=ARRAY[3,4,5]::numeric[] FROM gql.request(
        'RETURN 1 AS x NEXT CALL (x) { VALUE v=x+1 RETURN v AS a NEXT
            FOR n IN [x,v,a+1] RETURN n+a AS y } RETURN y') t(y numeric));
    ASSERT (SELECT count(*)=2 AND bool_and(y=n+1) FROM gql.request(
        'FOR n IN [1,1+1] CALL (n) { VALUE v=n+1 RETURN v AS y } RETURN n,y')
        t(n numeric,y numeric));
    ASSERT (SELECT array_agg(y ORDER BY y)=ARRAY[2,3,4,5]::numeric[] FROM gql.request(
        'RETURN 1 AS x UNION ALL RETURN 2 AS x NEXT FOR n IN [x,x+1] RETURN x+n AS y')
        t(y numeric));
    ASSERT (SELECT count(*)=6 AND count(DISTINCT (k,v))=6 FROM gql.request(
        'MATCH (n:N) FOR v IN [CAST(n.k AS INT),CAST(n.k AS INT)+1]
            RETURN CAST(n.k AS INT) AS k,v') t(k int,v numeric));
    ASSERT (SELECT count(*)=4 AND count(DISTINCT(n,i))=4 AND bool_and(v=n+i-1)
        FROM gql.request('FOR n IN [1,1+1] FOR v IN [n,n+1] WITH ORDINALITY i RETURN n,v,i')
        t(n numeric,v numeric,i bigint));
    ASSERT NOT EXISTS (SELECT FROM gql.request('FOR n IN [] WITH OFFSET i RETURN i') t(i bigint));
    ASSERT (SELECT c=0 FROM gql.request('FOR n IN [] RETURN COUNT(*) AS c GROUP BY ()') t(c bigint));
    ASSERT (SELECT array_agg(feature_id::text ORDER BY character_position)=ARRAY['GQ10','GV50','GQ24']
        FROM gql.flag('FOR n IN [] WITH OFFSET i RETURN i'));
    FOREACH q IN ARRAY ARRAY[
        'RETURN 1 AS n NEXT FOR n IN [1,2] RETURN n',
        'RETURN 1 AS x NEXT FOR n IN [1,2] WITH ORDINALITY x RETURN n'
    ] LOOP
        BEGIN
            PERFORM * FROM gql.request(q) t(n jsonb);
            RAISE EXCEPTION 'conflicting FOR name accepted for %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT sum(y)=5 FROM gql.query('bag',
        'FOR n IN [1,2] RETURN n+1 AS y') t(y numeric));
    ASSERT (SELECT sum(y)=5 FROM gql.query_typed('bag',
        'FOR n IN [1,2] RETURN n+1 AS y',ARRAY[]::gql.parameter[]) t(y numeric));
END $for_list$;

-- §14.8 SR7 and GR2. Each list expression sees the fixed record and
-- the current table row, even when the table is the implicit unit.
DO $for_fixed_record$
DECLARE
    test record;
    hit boolean[];
BEGIN
    PERFORM gql.request('CREATE GRAPH for_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH for_probe');
    PERFORM gql.request('INSERT (:N&Single {k:1}),(:N {k:2}),(:N {k:3})');
    FOR test IN VALUES
        ('SELECT EXISTS { FOR item IN [CAST(n.k AS INT),CAST(n.k AS INT)+10]
            RETURN item NEXT FILTER item=1 RETURN item } AS v FROM for_probe MATCH (n:N)',
            ARRAY[false,false,true]),
        ('SELECT EXISTS { MATCH (m:Single) FOR item IN [CAST(n.k AS INT),CAST(n.k AS INT)+10] WITH ORDINALITY idx
            RETURN item,idx NEXT FILTER idx=2 AND item=11 RETURN item } AS v FROM for_probe MATCH (n:N)',
            ARRAY[false,false,true]),
        ('SELECT EXISTS { MATCH (m:Single) FOR item IN [CAST(n.k AS INT)+CAST(m.k AS INT)] RETURN item
            NEXT FILTER item=2 RETURN item } AS v FROM for_probe MATCH (n:N)', ARRAY[false,false,true]),
        ('SELECT EXISTS { MATCH (m:Single) FOR item IN [n.k] RETURN item NEXT FILTER item=1 RETURN item } AS v
            FROM for_probe MATCH (n:N)', ARRAY[false,false,true]),
        ('MATCH (n:N) RETURN CAST(n.k AS INT) AS k NEXT RETURN EXISTS { MATCH (m:Single)
            FOR item IN [k,k+10] RETURN item NEXT FILTER item=1 RETURN item } AS v', ARRAY[false,false,true]),
        ('SELECT EXISTS { MATCH (m:N) FOR item IN [CAST(n.k AS INT),CAST(n.k AS INT)+CAST(m.k AS INT)]
            RETURN item OFFSET 5 } AS v FROM for_probe MATCH (n:N)', ARRAY[true,true,true]),
        ('SELECT EXISTS { MATCH (m:N) FOR item IN [CAST(n.k AS INT),CAST(n.k AS INT)+CAST(m.k AS INT)]
            RETURN item OFFSET 6 } AS v FROM for_probe MATCH (n:N)', ARRAY[false,false,false]),
        ('SELECT EXISTS { MATCH (m:Single) FOR item IN [] RETURN item } AS v FROM for_probe MATCH (n:N)',
            ARRAY[false,false,false]),
        ('SELECT EXISTS { MATCH (m:Missing) FOR item IN [CAST(n.k AS INT)/0] RETURN item } AS v
            FROM for_probe MATCH (n:N)', ARRAY[false,false,false]),
        ('SELECT EXISTS { MATCH (m:Single) CALL () { FOR n IN [1,2] RETURN * }
            YIELD n AS item RETURN item OFFSET 1 } AS v FROM for_probe MATCH (n:N)', ARRAY[true,true,true])
    LOOP
        SELECT array_agg(v ORDER BY v) INTO hit FROM gql.request(test.column1) AS t(v boolean);
        ASSERT hit IS NOT DISTINCT FROM test.column2,test.column1;
    END LOOP;
    ASSERT (SELECT array_agg(v ORDER BY v) FROM gql.request('MATCH (n:N) RETURN n,1 AS one
        NEXT YIELD one FOR n IN [one,one+1] RETURN n AS v') AS t(v numeric)) = ARRAY[1,1,1,2,2,2]::numeric[];
    FOR test IN VALUES
        ('SELECT EXISTS { MATCH (m:Single) FOR n IN [CAST(n.k AS INT)] RETURN m } AS v FROM for_probe MATCH (n:N)',
            'GQL FOR variable "n" conflicts with an input binding'),
        ('SELECT EXISTS { MATCH (m:Single) FOR item IN [1] WITH ORDINALITY n RETURN m } AS v FROM for_probe MATCH (n:N)',
            'GQL FOR variable "n" conflicts with an input binding'),
        ('SELECT EXISTS { MATCH (m:Single) FOR m IN [1] RETURN m } AS v FROM for_probe MATCH (n:N)',
            'GQL FOR variable "m" conflicts with an input binding'),
        ('SELECT EXISTS { MATCH (m:Single) FOR item IN [CAST(n.k AS INT)] RETURN *
            NEXT YIELD n RETURN n } AS v FROM for_probe MATCH (n:N)', 'undefined GQL YIELD column "n"')
    LOOP
        BEGIN
            PERFORM FROM gql.request(test.column1) AS t(v boolean);
            RAISE EXCEPTION 'invalid FOR heading accepted in %',test.column1;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM = test.column2,test.column1;
        END;
    END LOOP;
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.request('DROP GRAPH for_probe');
END $for_fixed_record$;

-- §§14.5 and 19.4. An inline CALL can begin an explicit EXISTS query.
DO $call_first_exists$
DECLARE
    test record;
    hit boolean[];
BEGIN
    PERFORM gql.request('CREATE GRAPH call_first_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH call_first_probe');
    PERFORM gql.request('INSERT (:N&Single {k:1}),(:N {k:2}),(:N {k:3})');
    PERFORM gql.request('MATCH (a:Single),(b:N) WHERE b.k=2 INSERT (a)-[:R]->(b)');
    COMMIT;
    FOR test IN SELECT * FROM (VALUES
        ('RETURN EXISTS { CALL { RETURN 1 AS item } RETURN item } AS v', ARRAY[true]),
        ('RETURN EXISTS { CALL { RETURN 1 AS item LIMIT 0 } RETURN item } AS v', ARRAY[false]),
        ('RETURN EXISTS { LIMIT 0 CALL { RETURN 1/0 AS item } RETURN item } AS v', ARRAY[false]),
        ('RETURN EXISTS { LIMIT 1 CALL { RETURN 1 AS item } RETURN item } AS v', ARRAY[true]),
        ('RETURN EXISTS { LIMIT 0 OPTIONAL CALL { RETURN 1/0 AS item } RETURN item } AS v', ARRAY[false]),
        ('RETURN EXISTS { LIMIT 1 OPTIONAL CALL { RETURN 1 AS item LIMIT 0 }
            FILTER item IS NULL RETURN item } AS v', ARRAY[true]),
        ('RETURN EXISTS { OFFSET 1 CALL { VALUE x=1/0 RETURN x AS item } RETURN item } AS v', ARRAY[false]),
        ('RETURN EXISTS { LIMIT 0 CALL {
            RETURN 1/0 AS x NEXT RETURN x AS item } RETURN item } AS v', ARRAY[false]),
        ('RETURN EXISTS { LIMIT 0 CALL {
            SELECT x AS item FROM { SELECT 1/0 AS x } } RETURN item } AS v', ARRAY[false]),
        ('RETURN EXISTS { LIMIT 0 CALL {
            RETURN 1 AS item LIMIT 0 OTHERWISE RETURN 1/0 AS item } RETURN item } AS v', ARRAY[false]),
        ('RETURN EXISTS { LIMIT 0 CALL { MATCH (n:N) WHERE 1/0=1
            RETURN COUNT(n) AS item } RETURN item } AS v', ARRAY[false]),
        ('RETURN EXISTS { LIMIT 1 CALL { MATCH (n:N) WHERE n.k=1
            RETURN COUNT(n) AS item } RETURN item } AS v', ARRAY[true]),
        ('RETURN EXISTS { LIMIT 1 MATCH (n:Single) CALL (n) { RETURN CAST(n.k AS INT) AS item }
            FILTER n.k=item RETURN item } AS v', ARRAY[true]),
        ('RETURN EXISTS { LIMIT 0 CALL { RETURN 1 AS x }
            CALL () { RETURN 1/0 AS item } RETURN item } AS v', ARRAY[false]),
        ('RETURN EXISTS { OPTIONAL CALL { RETURN 1 AS item LIMIT 0 }
            FILTER item IS NULL RETURN item } AS v', ARRAY[true]),
        ('RETURN EXISTS { CALL { RETURN 1 AS item } MATCH (n:N) WHERE n.k=item RETURN n } AS v', ARRAY[true]),
        ('RETURN EXISTS { CALL { RETURN 1 AS item } RETURN item NEXT FILTER item>1 RETURN item } AS v', ARRAY[false]),
        ('RETURN EXISTS { CALL { RETURN 1 AS raw_item } YIELD raw_item AS item FILTER item=1 RETURN item } AS v',
            ARRAY[true]),
        ('SELECT EXISTS { CALL { MATCH (n:Single) RETURN 1 AS item } RETURN item }
            AS v FROM call_first_probe MATCH (n:N)', ARRAY[false,false,true]),
        ('SELECT EXISTS { CALL (n) { MATCH (n:Single) RETURN 1 AS item } RETURN item }
            AS v FROM call_first_probe MATCH (n:N)', ARRAY[false,false,true]),
        ('SELECT EXISTS { CALL () { MATCH (n:Single) RETURN 1 AS item } RETURN item }
            AS v FROM call_first_probe MATCH (n:N)', ARRAY[true,true,true]),
        ('SELECT EXISTS { OPTIONAL CALL (n) { MATCH (n:Single) RETURN 1 AS item }
            FILTER item IS NULL RETURN item } AS v FROM call_first_probe MATCH (n:N)', ARRAY[false,true,true]),
        ('SELECT EXISTS { CALL { VALUE k = CAST(n.k AS INT) FILTER k=1 RETURN 1 AS item } RETURN item }
            AS v FROM call_first_probe MATCH (n:N)', ARRAY[false,false,true]),
        ('MATCH (n:N) WHERE EXISTS { CALL { FILTER n.k=1 CALL { RETURN TRUE AS t } RETURN t AS item }
            RETURN item } RETURN TRUE AS v', ARRAY[true]),
        ('MATCH (n:N) LET x=n RETURN EXISTS {
            CALL { MATCH (m:N WHERE m=x AND m.k=1) RETURN TRUE AS item }
            RETURN item } AS v', ARRAY[false,false,true]),
        ('MATCH ()-[e:R]->() LET x=e RETURN EXISTS {
            CALL { MATCH ()-[r:R]->() WHERE r=x RETURN TRUE AS item }
            RETURN item } AS v', ARRAY[true]),
        ('MATCH (n:N) LET x=n RETURN EXISTS {
            CALL { MATCH (m:N) WHERE m=x RETURN CAST(m.k AS INT) AS k
                NEXT FILTER k=1 AND x.k=1 RETURN k AS item }
            RETURN item } AS v', ARRAY[false,false,true]),
        ('OPTIONAL MATCH (n:Missing) LET x=n RETURN EXISTS {
            CALL { MATCH (m:N) WHERE m=x RETURN TRUE AS item }
            RETURN item } AS v', ARRAY[false])
    ) AS cases(q,want) LOOP
        SELECT array_agg(v ORDER BY v) INTO hit FROM gql.request(test.q) AS t(v boolean);
        ASSERT hit IS NOT DISTINCT FROM test.want,test.q;
    END LOOP;
    FOR test IN SELECT * FROM (VALUES
        ('RETURN EXISTS (CALL { RETURN 1 AS item } RETURN item) AS v', '42000',
            'GQL EXISTS with CALL requires braces'),
        ('RETURN EXISTS (OPTIONAL CALL { RETURN 1 AS item }) AS v', '42000',
            'GQL EXISTS with CALL requires braces'),
        ('RETURN EXISTS { CALL { RETURN 1 AS item } } AS v', '42000',
            'GQL EXISTS with CALL requires RETURN'),
        ('RETURN EXISTS { OPTIONAL CALL { RETURN 1 AS item } } AS v', '42000',
            'GQL EXISTS with CALL requires RETURN'),
        ('RETURN EXISTS { CALL my_proc(1) RETURN TRUE AS item } AS v', '0A000',
            'GQL named procedure CALL is not supported'),
        ('RETURN EXISTS { OPTIONAL CALL my_proc(1) RETURN TRUE AS item } AS v', '0A000',
            'GQL OPTIONAL CALL is not supported'),
        ('RETURN EXISTS { LIMIT 1 CALL { RETURN 1/0 AS item } RETURN item } AS v', '22012',
            'division by zero'),
        ('RETURN EXISTS { LIMIT 0 CALL { RETURN missing AS item } RETURN item } AS v',
            '42000', 'undefined GQL variable "missing"'),
        ('SELECT EXISTS { CALL () { RETURN n AS item } RETURN item }
            AS v FROM call_first_probe MATCH (n:N)', '42000', 'undefined GQL variable "n"'),
        ('RETURN EXISTS { CALL { INSERT (:N {k:7}) RETURN 1 AS item } RETURN item } AS v',
            '42000', 'expected a GQL clause keyword')
    ) AS cases(q,code,message) LOOP
        BEGIN
            PERFORM FROM gql.request(test.q) AS t(v boolean);
            RAISE EXCEPTION 'invalid CALL inside EXISTS accepted in %',test.q;
        EXCEPTION WHEN OTHERS THEN
            ASSERT SQLSTATE = test.code AND SQLERRM = test.message,test.q;
        END;
        ROLLBACK;
    END LOOP;
    BEGIN
        PERFORM FROM gql.request('RETURN EXISTS { LIMIT $p CALL { RETURN 1/0 AS item } RETURN item } AS v',
            ARRAY[ROW('p',gql.pack_property_scalar(-1))::gql.parameter]) AS t(v boolean);
        RAISE EXCEPTION 'invalid initial CALL page count accepted';
    EXCEPTION WHEN SQLSTATE '22G02' THEN NULL;
    END;
    ROLLBACK;
    ASSERT (SELECT NOT v FROM gql.request('RETURN EXISTS { LIMIT $p CALL {
        RETURN 1/0 AS item } RETURN item } AS v',
        ARRAY[ROW('p',gql.pack_property_scalar(0))::gql.parameter]) AS t(v boolean));
    ASSERT ARRAY(SELECT v FROM gql.request('MATCH (n:N) RETURN CASE WHEN n.k<0 THEN
        EXISTS { LIMIT $p CALL { RETURN 1/0 AS item } RETURN item } ELSE FALSE END AS v',
        ARRAY[ROW('p',gql.pack_property_scalar(-1))::gql.parameter]) AS t(v boolean)) = ARRAY[false,false,false];
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.request('DROP GRAPH call_first_probe');
END $call_first_exists$;

-- §4.15.4 and §16.3. A projected alias replaces a node value while
-- two inherited bindings still supply the hidden ordering expressions.
DO $record_amendment$
DECLARE
    q text;
BEGIN
    ASSERT (SELECT array_agg(ARRAY[x,b,c] ORDER BY pos) = ARRAY[[-1,1,1],[-1,1,2],[-1,1,3],[-1,2,1]]
        FROM ROWS FROM (gql.request('MATCH (x:N),(y:N) MATCH (x:N),(z:N)
            RETURN -CAST(x.k AS INT) AS x, CAST(y.k AS INT) AS b, CAST(z.k AS INT) AS c
            ORDER BY x DESC, y.k, z.k LIMIT 4') AS (x int,b int,c int)) WITH ORDINALITY t(x,b,c,pos));
    ASSERT (SELECT count(*) = 27 AND count(DISTINCT (a,b,c)) = 27
        FROM gql.request('MATCH (x:N),(y:N) MATCH (x:N),(z:N)
            RETURN CAST(x.k AS INT) AS a, CAST(y.k AS INT) AS b, CAST(z.k AS INT) AS c') t(a int,b int,c int));
    -- §4.15.4 and §14.10. Read a cyclic rename from one input row.
    -- ORDER BY resolves the new bindings, including inside CAST, while
    -- a non-projected key still reads the original input column.
    q := 'MATCH (x:N),(y:N) MATCH (y),(z:N)
          RETURN x AS y,y AS z,z AS x ORDER BY CAST(x.k AS INT),y.k,z.k';
    ASSERT (SELECT count(*)=27 AND bool_and(
        gql.get_property_scalar((x).properties,'k')=gql.pack_property_scalar(1+((pos-1)/9)::int)
        AND gql.get_property_scalar((y).properties,'k')=gql.pack_property_scalar(1+(((pos-1)/3)%3)::int)
        AND gql.get_property_scalar((z).properties,'k')=gql.pack_property_scalar(1+((pos-1)%3)::int))
        FROM ROWS FROM (gql.request(q) AS
            (y gql.typed_node_value,z gql.typed_node_value,x gql.typed_node_value))
            WITH ORDINALITY t(y,z,x,pos)),q;
    q := 'MATCH (x:N),(y:N) MATCH (y),(z:N)
          RETURN CAST(x.k AS INT) AS y,CAST(y.k AS INT) AS x ORDER BY x*10+y,z.k';
    ASSERT (SELECT count(*)=27 AND bool_and(
        x=1+(pos-1)/9 AND y=1+((pos-1)/3)%3)
        FROM ROWS FROM (gql.request(q) AS (y int,x int)) WITH ORDINALITY t(y,x,pos)),q;
    BEGIN
        PERFORM FROM gql.request('MATCH (n:N) RETURN n AS x
            ORDER BY EXISTS { MATCH (m:N) WHERE m.k=x.k RETURN TRUE AS v }') t(x gql.typed_node_value);
        RAISE EXCEPTION 'accepted a nested query in a terminal sort key';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM LIKE '%terminal sort key cannot contain a nested query%',SQLERRM;
    END;
END $record_amendment$;

-- §14.2 (optional conjunctions). Set operators align names after each
-- branch has evaluated its own sort and page, not by SQL position.
DO $record_combination$
DECLARE
    q text;
BEGIN
    ASSERT (SELECT count(*) = 2 AND bool_and((x,y) IN ((1,2),(4,3))) AND count(DISTINCT x) = 2
        FROM gql.request('RETURN 1 AS x,2 AS y UNION ALL RETURN 3 AS y,4 AS x') t(x numeric,y numeric));
    ASSERT (SELECT count(*) = 2 AND min(x) = -3 AND max(y) = 3
        FROM gql.request('RETURN 0 AS x,0 AS y UNION ALL MATCH (n:N)
            RETURN CAST(n.k AS INT) AS y,-CAST(n.k AS INT) AS x ORDER BY y DESC LIMIT 1') t(x numeric,y numeric));
    ASSERT (SELECT count(*) = 2 AND bool_and(y = (x = 1))
        FROM gql.request('RETURN TRUE AS y,1 AS x UNION ALL RETURN 2 AS x,FALSE AS y') t(y boolean,x numeric));
    ASSERT (SELECT count(*) = 2 AND bool_and(x = '"bag"') AND sum(y) = 3
        FROM gql.request('RETURN GRAPH bag AS x,1 AS y UNION ALL RETURN 2 AS y,GRAPH bag AS x') t(x jsonb,y numeric));
    ASSERT (SELECT x = 4 AND y = 3 FROM gql.request(
        'MATCH (:Missing) RETURN 1 AS x,2 AS y OTHERWISE RETURN 3 AS y,4 AS x') t(x numeric,y numeric));
    ASSERT (SELECT x = 1 AND y = 2 FROM gql.request(
        'RETURN 1 AS x,2 AS y INTERSECT RETURN 2 AS y,1 AS x') t(x numeric,y numeric));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'RETURN 1 AS x,2 AS y EXCEPT RETURN 2 AS y,1 AS x') t(x numeric,y numeric));
    ASSERT (SELECT array_agg(x ORDER BY x) = ARRAY[1,2,3]::float8[] FROM gql.request(
        'RETURN 1 AS x UNION ALL RETURN 2e0 AS x UNION ALL RETURN 3 AS x') t(x float8));
    ASSERT (SELECT count(*) = 2 AND bool_and(b) FROM gql.request(
        'RETURN 1 AS x UNION ALL RETURN 2e0 AS x NEXT RETURN x IS TYPED FLOAT AS b') t(b boolean));
    ASSERT (SELECT count(*) = 2 AND count(v) = 1 AND max(v) = 1 FROM gql.request(
        'RETURN 1 AS v UNION ALL RETURN NULL AS v') t(v numeric));
    FOREACH q IN ARRAY ARRAY[
        'RETURN 1 AS x UNION ALL RETURN 2 AS y',
        'RETURN 1 AS x UNION ALL RETURN TRUE AS x',
        'RETURN 1 AS x UNION ALL RETURN 2 AS x UNION ALL RETURN TRUE AS x',
        'MATCH (:Missing) RETURN 1 AS x OTHERWISE RETURN CAST(NULL AS BOOL) AS x',
        'RETURN {a:1} AS v UNION ALL RETURN {a:TRUE} AS v',
        'MATCH (:Missing) RETURN [1] AS v UNION ALL RETURN [TRUE] AS v'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) t(v jsonb);
            RAISE EXCEPTION 'accepted mismatched columns in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
END $record_combination$;

DO $table_layout$
BEGIN
    ASSERT pg_temp.check_binding_layout(TRUE);
    ASSERT pg_temp.check_binding_layout(FALSE);
    ASSERT (SELECT v FROM gql.request('RETURN {} IS TYPED RECORD {} AS v') AS t(v boolean));
    ASSERT (SELECT NOT v FROM gql.request('RETURN {a:TRUE} IS TYPED RECORD {} AS v') AS t(v boolean));
    ASSERT (SELECT v FROM gql.request('RETURN {z:1,a:TRUE} IS TYPED RECORD {a BOOL,z INT} AS v') AS t(v boolean));
    ASSERT (SELECT NOT v FROM gql.request('RETURN {z:1,a:TRUE} IS TYPED RECORD {a BOOL} AS v') AS t(v boolean));
    ASSERT (SELECT NOT v FROM gql.request('RETURN {z:1,a:TRUE} IS TYPED RECORD {a BOOL,x INT} AS v') AS t(v boolean));
    ASSERT (SELECT NOT v FROM gql.request('RETURN {z:1,a:TRUE} IS TYPED RECORD {a BOOL,z BOOL} AS v') AS t(v boolean));
    BEGIN
        PERFORM FROM gql.request('RETURN {} IS TYPED RECORD {x INT,x BOOL} AS v') AS t(v boolean);
        RAISE EXCEPTION 'duplicate field type name accepted';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
END $table_layout$;

-- §18.8 SR 2. Match headings by field name, with independent row,
-- reference and field nullabilities. Keep projected values in SQL order.
DO $table_normal_form$
DECLARE
    item record;
    hit boolean;
BEGIN
    FOR item IN VALUES
        ('RETURN TABLE { RETURN TRUE AS z, 1 AS a } IS TYPED TABLE {a INT, z BOOL}', true),
        ('RETURN TABLE { RETURN 1 AS a, TRUE AS z } IS TYPED BINDING TABLE {z BOOL, a INT} NOT NULL', true),
        ('RETURN TABLE { RETURN TRUE AS z, 1 AS a } IS TYPED TABLE {a BOOL, z INT}', false),
        ('RETURN TABLE { RETURN NULL AS z, 1 AS a } IS TYPED TABLE {a INT, z BOOL} NOT NULL', true),
        ('RETURN TABLE { RETURN NULL AS z, 1 AS a } IS TYPED TABLE {a INT, z BOOL NOT NULL}', false),
        ('RETURN NULL IS TYPED TABLE {z BOOL, a INT}', true),
        ('RETURN NULL IS TYPED TABLE {z BOOL, a INT} NOT NULL', false),
        ('RETURN TABLE { RETURN TRUE AS z, 1 AS a } AS t NEXT RETURN t IS TYPED TABLE {a INT, z BOOL}', true),
        ('RETURN TABLE { RETURN TRUE AS z, 1 AS a } AS t NEXT RETURN t IS TYPED TABLE {a BOOL, z INT}', false)
    LOOP
        SELECT v INTO STRICT hit FROM gql.request(item.column1 || ' AS v') AS r(v boolean);
        ASSERT hit IS NOT DISTINCT FROM item.column2, item.column1;
    END LOOP;
    ASSERT (SELECT z AND a=1 FROM gql.request('RETURN TRUE AS z, 1 AS a NEXT RETURN z,a') r(z boolean,a numeric));
    ASSERT (SELECT z AND a=1 FROM gql.request('RETURN TRUE AS z, 1 AS a NEXT RETURN *') r(a numeric,z boolean));
END $table_normal_form$;

CREATE FUNCTION pg_temp.check_literal_table_row() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_literal_table_row' LANGUAGE C;

DO $literal_table_row$
BEGIN
    ASSERT pg_temp.check_literal_table_row();
    ASSERT (SELECT t='[{"b":true,"s":"x","i":1,"d":1.250,"f":1.25,"n":null}]'::jsonb
        FROM gql.request($q$RETURN TABLE { RETURN TRUE AS b,'x' AS s,1 AS i,1.250 AS d,
            1.25e0 AS f,NULL AS n } AS t NEXT RETURN t$q$) AS r(t jsonb));
    ASSERT (SELECT v FROM gql.request($q$
        RETURN {t:TABLE { RETURN 1.250 AS x,FALSE AS y }} AS a NEXT RETURN
            a IS TYPED RECORD {t TABLE {x DECIMAL(5,3) NOT NULL,y BOOL NOT NULL} NOT NULL} AS v$q$) AS r(v boolean));
    ASSERT (SELECT v FROM gql.request($q$
        RETURN TABLE { RETURN UNKNOWN AS x } AS t NEXT
            RETURN t IS TYPED TABLE {x BOOL} NOT NULL AND
                   t IS NOT TYPED TABLE {x BOOL NOT NULL} AS v$q$) AS r(v boolean));
END $literal_table_row$;

-- §§4.13.3 and 14.12. An empty result still has a static heading.
DO $next_headings$
DECLARE
    item record;
    q text;
    r record;
BEGIN
    FOR item IN VALUES
        ('RETURN %s',1),
        ('RETURN %s LIMIT 0',0),
        ('MATCH (:Absent) RETURN %s',0),
        ('MATCH (n:N) WHERE FALSE RETURN %s',0),
        ('SELECT %s',1),
        ('SELECT %s FROM bag MATCH (n:N)',3),
        ('SELECT %s FROM bag MATCH (n:Absent)',0),
        ('SELECT DISTINCT %s,1 AS b FROM bag MATCH (n:N) ORDER BY b',1),
        ('MATCH (a:N)-[e]->{0,1}(b) RETURN %s',3),
        ('MATCH (a:N)-[e]->{0,1}(b) RETURN %s LIMIT 0',0),
        ('SELECT %s FROM bag MATCH (a:N)-[e]->{0,1}(b)',3)
    LOOP
        q := format(item.column1,$q$ {a:1e0,d:DATE '2020-01-01'} AS x$q$)
             || ' NEXT RETURN x AS y NEXT RETURN y.a IS TYPED FLOAT AS f,
                    y.d IS TYPED DATE AS d,y.d IS TYPED STRING AS s';
        SELECT count(*) AS n,count(*) FILTER (WHERE f AND d AND NOT s) AS ok
        INTO r FROM gql.request(q) t(f boolean,d boolean,s boolean);
        ASSERT r.n=item.column2 AND r.ok=r.n,q;
        q := format(item.column1,'{x:1} AS r,{x:TRUE} AS t') || ' NEXT RETURN r=t AS v';
        BEGIN
            PERFORM FROM gql.request(q) t(v boolean);
            RAISE EXCEPTION 'accepted incompatible component types in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM='GQL comparison operands have incompatible component types',q;
        END;
    END LOOP;
END $next_headings$;

-- Preserve the selected union tag and the original datetime offset.
DO $next_images$
DECLARE
    template text;
    q text;
    r record;
BEGIN
    FOREACH template IN ARRAY ARRAY[
        'SELECT %s',
        'SELECT %s FROM bag MATCH (a:N)',
        'MATCH (a:N)-[e]->{0,1}(b) RETURN %s',
        'SELECT %s FROM bag MATCH (a:N)-[e]->{0,1}(b)'
    ] LOOP
        q := format(template,$q$ZONED DATETIME '2024-01-01T11:00:00-00:30' AS k,
             CASE WHEN TRUE THEN 1e0 ELSE TRUE END AS x$q$)
             || ' NEXT RETURN CAST(k AS STRING) AS s,k AS v,x IS TYPED FLOAT AS f';
        SELECT count(*) AS n,count(*) FILTER (WHERE s='2024-01-01T11:00:00-00:30'
                AND v=timestamptz '2024-01-01 11:30:00+00' AND f) AS ok
          INTO r FROM gql.request(q) t(s text,v timestamptz,f boolean);
        ASSERT r.n>0 AND r.ok=r.n,q;
    END LOOP;
END $next_images$;

-- §§14.2 and 14.12. Choose a common SQL carrier after matching names.
DO $mixed_columns$
BEGIN
    ASSERT (SELECT count(*)=2 AND count(v)=1 AND bool_and(v) FROM gql.request(
        'RETURN 1=1 AS v UNION ALL RETURN UNKNOWN AS v') t(v boolean));
    ASSERT (SELECT count(*)=2 AND count(v)=1 AND bool_and(v) FROM gql.request(
        'RETURN NULL AS v UNION ALL RETURN 1=1 AS v') t(v boolean));
    ASSERT (SELECT count(*)=2 AND bool_and(v=(s='a')) FROM gql.request($q$
        RETURN TRUE AS v,CAST('a' AS STRING) AS s
        UNION ALL RETURN 'b' AS s,1=0 AS v$q$) t(v boolean,s text));
    ASSERT (SELECT count(*)=1 AND bool_and(s='a') FROM gql.request($q$
        RETURN 'a' AS s UNION DISTINCT RETURN CAST('a' AS STRING) AS s$q$) t(s text));
END $mixed_columns$;

-- §§19.3 and 22.12. Keep a representative's displacement but compare
-- instants, even when sorting local times would reverse the order.
DO $offset_keys$
DECLARE
    q text;
    vals text[];
BEGIN
    FOR q IN VALUES ('SELECT DISTINCT %s'),('SELECT DISTINCT %s ORDER BY k')
    LOOP
        SELECT array_agg(v) INTO vals FROM gql.request(format(q,$q$CASE WHEN n.k=1
            THEN ZONED DATETIME '2024-01-01T11:00:00-00:30'
            ELSE ZONED DATETIME '2024-01-01T11:30:00+00:00' END AS k FROM bag MATCH (n:N)$q$)
            ||' NEXT RETURN CAST(k AS STRING) AS v') t(v text);
        ASSERT cardinality(vals)=1 AND vals[1] IN ('2024-01-01T11:00:00-00:30','2024-01-01T11:30:00+00:00'),q;
    END LOOP;
    SELECT array_agg(v ORDER BY i) INTO vals FROM ROWS FROM (gql.request($q$
        SELECT CASE WHEN n.k=1 THEN ZONED DATETIME '2024-01-01T11:00:00-00:30'
            ELSE ZONED DATETIME '2024-01-01T11:30:00+01:00' END AS k
        FROM bag MATCH (n:N) ORDER BY k NEXT RETURN CAST(k AS STRING) AS v$q$)
        AS (v text)) WITH ORDINALITY t(v,i);
    ASSERT vals=ARRAY['2024-01-01T11:30:00+01:00','2024-01-01T11:30:00+01:00','2024-01-01T11:00:00-00:30'];
END $offset_keys$;

-- §4.3.6, §14.11. Occurrences of equal rows remain separate until DISTINCT.
DO $table_rows$
DECLARE
    q text;
BEGIN
    ASSERT (SELECT count(*) = 1 AND bool_and(v) FROM gql.request('RETURN TRUE AS v') AS t(v boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request('MATCH (:Absent) RETURN TRUE AS v') AS t(v boolean));
    ASSERT (SELECT count(*) = 3 AND bool_and(v) FROM gql.request('MATCH (:N) RETURN TRUE AS v') AS t(v boolean));
    ASSERT (SELECT count(*) = 3 AND bool_and(v) FROM gql.request('MATCH (:N) RETURN ALL TRUE AS v') AS t(v boolean));
    ASSERT (SELECT count(*) = 1 AND bool_and(v) FROM gql.request('MATCH (:N) RETURN DISTINCT TRUE AS v') AS t(v boolean));
    ASSERT (SELECT count(*) = 1 AND bool_and(v IS NULL)
            FROM gql.request('MATCH (:N) RETURN DISTINCT NULL AS v') AS t(v boolean));
    ASSERT (SELECT count(*) = 9 AND count(DISTINCT ((l).id::text,(r).id::text)) = 9
            FROM gql.request('MATCH (x:N) MATCH (y:N) RETURN x AS l,y AS r')
                AS t(l gql.typed_node_value,r gql.typed_node_value));
    ASSERT (SELECT count(*) = 3 AND bool_and((l).id = (r).id)
            FROM gql.request('MATCH (x:N) MATCH (x:N) RETURN x AS l,x AS r')
                AS t(l gql.typed_node_value,r gql.typed_node_value));
    ASSERT (SELECT count(*) = 3 AND bool_and(c = 1) FROM gql.request(
        'MATCH (x:N) RETURN CAST(x.k AS INT) AS k,COUNT(*) AS c GROUP BY k') AS t(k int,c bigint));
    ASSERT (SELECT count(*) = 3 AND bool_and(c = 1) FROM gql.request(
        'MATCH (x:N) RETURN COUNT(*) AS c GROUP BY x') AS t(c bigint));
    ASSERT (SELECT c = 0 FROM gql.request(
        'MATCH (x:Absent) RETURN COUNT(*) AS c GROUP BY ()') AS t(c bigint));
    FOR q IN VALUES
        ('MATCH (x:N) RETURN CAST(x.k AS INT) AS z ORDER BY z DESC'),
        ('MATCH (x:N) ORDER BY x.k DESC RETURN CAST(x.k AS INT) AS z'),
        ('MATCH (x:N) RETURN DISTINCT CAST(x.k AS INT) AS z ORDER BY z DESC')
    LOOP
        ASSERT (SELECT array_agg(z::int ORDER BY pos) = ARRAY[3,2,1]
                FROM ROWS FROM (gql.request(q) AS (z int)) WITH ORDINALITY t(z,pos)), q;
    END LOOP;
END $table_rows$;

-- §§4.3.6 and 14.11. A RETURN reuses the heading of * but builds a
-- new table. Keep occurrences aligned across input and final windows,
-- including nested projections and hidden order keys.
DO $table_stages$
DECLARE
    q text;
BEGIN
    ASSERT (SELECT array_agg((z).id::text ORDER BY i) = ARRAY['2','3']
                   AND bool_and(a IS NULL)
            FROM ROWS FROM (gql.request(
                'MATCH (z:N) OPTIONAL MATCH (a:Absent) ORDER BY z.k DESC LIMIT 2
                 RETURN ALL * ORDER BY z.k')
                AS (a gql.typed_node_value,z gql.typed_node_value)) WITH ORDINALITY t(a,z,i));
    FOR q IN VALUES
        ('MATCH (n:N),(:N) ORDER BY n.k OFFSET 2 LIMIT 5
          RETURN ALL n AS x,CAST(n.k AS INT) AS y ORDER BY y DESC'),
        ('MATCH (n:N),(:N) ORDER BY n.k OFFSET 2 LIMIT 5
          RETURN n AS x,CAST(n.k AS INT) AS y ORDER BY n.k DESC')
    LOOP
        ASSERT (SELECT array_agg(y ORDER BY i) = ARRAY[3,2,2,2,1]
                       AND bool_and((x).id::text::int = y)
                FROM ROWS FROM (gql.request(q) AS (x gql.typed_node_value,y int))
                    WITH ORDINALITY t(x,y,i)),q;
    END LOOP;
    ASSERT (SELECT array_agg(y ORDER BY i) = ARRAY[3,2,1]
                   AND bool_and((x).id::text::int = y)
            FROM ROWS FROM (gql.request(
                'MATCH (n:N),(:N) ORDER BY n.k OFFSET 2 LIMIT 5
                 RETURN DISTINCT n AS x,CAST(n.k AS INT) AS y ORDER BY y DESC')
                AS (x gql.typed_node_value,y int)) WITH ORDINALITY t(x,y,i));
    ASSERT (SELECT count(*) = 3 AND bool_and(hit = (k >= 2))
            FROM gql.request(
                'MATCH (n:N) ORDER BY n.k DESC
                 RETURN EXISTS { MATCH (m:N) WHERE m.k <= n.k ORDER BY m.k DESC
                     RETURN DISTINCT CAST(m.k AS INT) AS z ORDER BY z OFFSET 1 } AS hit,
                     CAST(n.k AS INT) AS k ORDER BY k') t(hit boolean,k int));
    -- Repeated equivalent probes share a plan. The final correlated
    -- probe must retain its own order and page boundary.
    q := 'MATCH (n:N) RETURN COALESCE(' ||
         repeat('NULLIF(EXISTS { MATCH (m:N) RETURN m ORDER BY m.k },TRUE),',520) ||
         'EXISTS { MATCH (m:N) WHERE m.k <= n.k RETURN m ORDER BY m.k OFFSET 1 }) AS hit,
          CAST(n.k AS INT) AS k ORDER BY k';
    ASSERT (SELECT count(*)=3 AND bool_and(hit = (k >= 2))
            FROM gql.request(q) t(hit boolean,k int));
    -- Keep two images of the same binding across a spilled final
    -- projection, hidden key removal and both page boundaries.
    PERFORM set_config('work_mem','64kB',true);
    q := 'MATCH (n:N),(:N),(:N),(:N),(:N) ORDER BY n.k DESC OFFSET 4 LIMIT 230
          RETURN n AS x,n AS y,' || quote_literal(repeat('p',1024)) ||
         ' AS pad ORDER BY n.k OFFSET 1 LIMIT 228';
    ASSERT (SELECT count(*)=228 AND bool_and(
                (x).id = (y).id AND (x).id::text::int = CASE WHEN i<=71 THEN 1 WHEN i<=152 THEN 2 ELSE 3 END
                AND pad=repeat('p',1024))
            FROM ROWS FROM (gql.request(q)
                AS (x gql.typed_node_value,y gql.typed_node_value,pad text)) WITH ORDINALITY t(x,y,pad,i));
    -- GE02 exercises SQL boundary conversion on a shared reference.
    ASSERT (SELECT a=b AND a='[{"k":1}]'::jsonb AND r=jsonb_build_object('t',a) AND same
            FROM gql.request('RETURN TABLE { RETURN 1 AS k } AS x NEXT
                 RETURN x AS a,x AS b,RECORD {t:x} AS r,x=x AS ok')
                 t(a jsonb,b jsonb,r jsonb,same boolean));
END $table_stages$;

-- §§14.10 and 14.11. GQ14 permits property keys. DISTINCT retains
-- the projected owner, not another input with the same spelling.
DO $distinct_element_order$
DECLARE
    q text;
BEGIN
    FOR q IN VALUES
        ('MATCH (z:N),(:N) RETURN DISTINCT * ORDER BY z.k DESC'),
        ('MATCH (z:N),(:N) RETURN DISTINCT z ORDER BY z.k DESC'),
        ('MATCH (n:N),(:N) RETURN DISTINCT n AS z ORDER BY z.k DESC'),
        ('MATCH (n:N),(:N) RETURN DISTINCT n AS z ORDER BY z.k DESC,z'),
        ('MATCH (n:N),(z:N) WHERE z.k=1 RETURN DISTINCT n AS z ORDER BY z.k DESC'),
        ('MATCH (n:N) RETURN n AS v NEXT RETURN DISTINCT v AS z ORDER BY z.k DESC')
    LOOP
        ASSERT (SELECT array_agg((x).id::text ORDER BY i) = ARRAY['3','2','1']
                FROM ROWS FROM (gql.request(q) AS (x gql.typed_node_value))
                     WITH ORDINALITY t(x,i)),q;
    END LOOP;
    q := 'MATCH (z:N) OPTIONAL MATCH (a:Absent) ORDER BY z.k DESC LIMIT 2
          RETURN DISTINCT * ORDER BY z.k';
    ASSERT (SELECT array_agg((z).id::text ORDER BY i) = ARRAY['2','3']
                   AND bool_and(a IS NULL)
            FROM ROWS FROM (gql.request(q)
                AS (a gql.typed_node_value,z gql.typed_node_value)) WITH ORDINALITY t(a,z,i));
    q := 'MATCH (z:N) RETURN DISTINCT * ORDER BY z.k';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                 ORDER BY character_position,feature_id) =
           ARRAY['GA04@1','GQ14@'||strpos(q,'z.k')];
    ASSERT (SELECT (x).id='2' FROM gql.request(
        'MATCH (z:N),(:N) RETURN DISTINCT z ORDER BY z.k DESC OFFSET 1 LIMIT 1')
        t(x gql.typed_node_value));
    q := 'MATCH (z:N),(y:N) RETURN DISTINCT * ORDER BY z.k DESC,' ||
         repeat('z.k,z,',1900) || 'y.k';
    ASSERT (SELECT array_agg((z).id::text || (y).id::text ORDER BY i) =
                       ARRAY['31','32','33','21','22','23','11','12','13']
            FROM ROWS FROM (gql.request(q) AS (y gql.typed_node_value,z gql.typed_node_value))
                 WITH ORDINALITY t(y,z,i));
    -- The second result is a property of the original z. ORDER BY z.k
    -- must read the renamed element instead of reusing that expression.
    ASSERT (SELECT array_agg((z).id::text ORDER BY i)=ARRAY['3','2','1']
                   AND count(DISTINCT gql.property_scalar_send(y))=1
            FROM ROWS FROM (gql.request(
                'MATCH (n:N),(z:N) WHERE z.k=1 RETURN DISTINCT n AS z,z.k AS y ORDER BY z.k DESC')
                AS (z gql.typed_node_value,y gql.property_scalar)) WITH ORDINALITY t(z,y,i));
    ASSERT (SELECT count(*)=3 AND bool_and(hit=(k>=2)) FROM gql.request(
        'MATCH (n:N) RETURN EXISTS { MATCH (m:N),(:N) WHERE m.k <= n.k
             RETURN DISTINCT * ORDER BY m.k DESC OFFSET 1 } AS hit,CAST(n.k AS INT) AS k')
        t(hit boolean,k int));
    FOR q IN VALUES
        ('MATCH (z:N),(m:N) RETURN DISTINCT z ORDER BY m.k'),
        ('MATCH (z:N) RETURN DISTINCT z AS x ORDER BY z.k'),
        ('MATCH (z:Missing) RETURN DISTINCT z AS x ORDER BY z.k'),
        ('MATCH (n:N) RETURN EXISTS { MATCH (n),(m:N) RETURN DISTINCT * ORDER BY n.k } AS hit')
    LOOP
        BEGIN
            IF q LIKE '%EXISTS%' THEN
                PERFORM FROM gql.request(q) t(hit boolean);
            ELSE
                PERFORM FROM gql.request(q) t(x gql.typed_node_value);
            END IF;
            RAISE EXCEPTION 'out-of-scope DISTINCT sort owner accepted in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query('bag','MATCH (z:N) RETURN DISTINCT z ORDER BY z.k')
            AS t(z gql.typed_node_value);
        RAISE EXCEPTION 'changed the legacy query scope';
    EXCEPTION WHEN feature_not_supported THEN
        ASSERT SQLERRM='GQL ORDER BY keys must be projected with RETURN DISTINCT', SQLERRM;
    END;
END $distinct_element_order$;

-- Explicit lists are positional. Star sorts decoded names, including fields
-- introduced by LET, and does not inherit declaration or SQL alias order.
DO $column_order$
DECLARE
    q text;
    result record;
    fields text;
    cols text;
    detail text;
    rows bigint;
BEGIN
    ASSERT (SELECT a = 3 AND z = 1 FROM gql.request('RETURN 3 AS z,1 AS a') AS t(a numeric,z numeric));
    ASSERT (SELECT a = 1 AND z = 3 FROM gql.request('LET z=3,a=1 RETURN *') AS t(a numeric,z numeric));
    ASSERT (SELECT a AND z = 3 FROM gql.request('LET z=3 LET a=TRUE RETURN ALL *') AS t(a boolean,z numeric));
    ASSERT (SELECT a = 1 AND z = 3 FROM gql.request('RETURN 3 AS z,1 AS a NEXT RETURN *') AS t(a numeric,z numeric));
    SELECT * INTO STRICT result FROM gql.request(
        'MATCH (z:N),(a:N) WHERE z.k=3 AND a.k=1 RETURN *')
        AS t(a gql.typed_node_value,z gql.typed_node_value);
    ASSERT (result.a).id = '1' AND (result.z).id = '3';
    SELECT * INTO STRICT result FROM gql.request(
        'MATCH (東:N),(a:N),(Z:N) WHERE a.k=1 AND Z.k=2 AND 東.k=3 RETURN *')
        AS t(z gql.typed_node_value,a gql.typed_node_value,e gql.typed_node_value);
    ASSERT (result.z).id = '2' AND (result.a).id = '1' AND (result.e).id = '3';
    ASSERT (SELECT count(*) = 3 AND bool_and(a AND z = 3 AND n IS NOT NULL)
            FROM gql.request('MATCH (n:N) LET z=3, a=TRUE RETURN *')
            AS t(a boolean,n gql.typed_node_value,z numeric));
    SELECT string_agg(format('x%s=%s',i,i),',' ORDER BY i DESC) INTO fields FROM generate_series(1,64) AS i;
    EXECUTE format('SELECT * FROM gql.request(%L) AS t(%s)','LET '||fields||' RETURN *',
            (SELECT string_agg('c'||i||' numeric',',' ORDER BY i) FROM generate_series(1,64) AS i))
        INTO STRICT result;
    ASSERT result.c1 = 1 AND result.c2 = 10 AND result.c64 = 9;
    SELECT string_agg('c'||i||' numeric',',' ORDER BY i) INTO cols FROM generate_series(1,64) AS i;
    EXECUTE format('SELECT * FROM gql.request($1) t(a boolean,%s)',cols)
        INTO STRICT result USING 'LET '||fields||',extra=TRUE RETURN *';
    ASSERT result.a AND result.c1=1 AND result.c2=10 AND result.c64=9;
    EXECUTE format('SELECT count(*) FROM gql.request($1) t(n gql.typed_node_value,%s)
                    WHERE n IS NOT NULL AND c1=1 AND c2=10 AND c64=9',cols)
        INTO rows USING 'MATCH (n:N) LET '||fields||' RETURN *';
    ASSERT rows=3;

    -- The GQL heading and its private SQL targets are separate budgets.
    SELECT string_agg('TRUE AS c'||i,',' ORDER BY i),string_agg('c'||i||' boolean',',' ORDER BY i)
        INTO fields,cols FROM generate_series(1,1600) AS i;
    FOREACH q IN ARRAY ARRAY['RETURN DISTINCT '||fields||' ORDER BY c1600 DESC',
                              'MATCH (n:Absent) RETURN '||fields,
                              'MATCH (n:Absent) RETURN '||fields||' GROUP BY n']
    LOOP
        EXECUTE format('SELECT count(*) FROM gql.request($1) t(%s) WHERE c1 AND c1600',cols) INTO rows USING q;
        ASSERT rows=(CASE WHEN q LIKE 'RETURN%' THEN 1 ELSE 0 END);
    END LOOP;
    fields := fields||','||(SELECT string_agg('TRUE AS c'||i,',' ORDER BY i) FROM generate_series(1601,1664) i);
    q := 'RETURN '||fields;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q));
    ASSERT (SELECT hit FROM gql.request('RETURN EXISTS { '||q||' } AS hit') t(hit boolean));
    ASSERT (SELECT hit FROM gql.request(q||' NEXT RETURN * NEXT RETURN c1664') t(hit boolean));
    BEGIN
        PERFORM FROM gql.request('RETURN EXISTS { '||q||',TRUE AS c1665 } AS hit') t(hit boolean);
        RAISE EXCEPTION 'physical target limit was not enforced';
    EXCEPTION WHEN program_limit_exceeded THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT SQLERRM='too many GQL result columns' AND detail='Status: error: program limit exceeded',SQLERRM;
    END;
    SELECT string_agg('n AS c'||i,',' ORDER BY i) INTO fields FROM generate_series(1,832) AS i;
    q := 'MATCH (n:Absent) RETURN '||fields;
    ASSERT NOT EXISTS (SELECT FROM gql.request(q||' NEXT RETURN TRUE AS hit') t(hit boolean));
    BEGIN
        PERFORM FROM gql.request(q||',n AS c833 NEXT RETURN TRUE AS hit') t(hit boolean);
        RAISE EXCEPTION 'private references exceeded the physical target limit';
    EXCEPTION WHEN program_limit_exceeded THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT SQLERRM='too many GQL result inputs' AND detail='Status: error: program limit exceeded',SQLERRM;
    END;
    FOR q IN VALUES ('LET v=TRUE RETURN * GROUP BY v'),('RETURN *'),('MATCH () RETURN *'),
        ('RETURN (TRUE)'),('RETURN 1 AS a,2 AS "a"')
    LOOP
        BEGIN
            PERFORM FROM gql.request(q) AS t(v boolean);
            RAISE EXCEPTION 'accepted invalid binding table %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
END $column_order$;

-- Only the final column needs SQL conversion. Reuse the output row
-- across NULLs both in the receiver and in the buffered page cursor.
DO $wide_projection$
DECLARE
    cols text;
    defs text;
    prefix text;
    q text;
    vals numeric[];
BEGIN
    PERFORM gql.request('CREATE GRAPH wide_return {NODE TYPE N LABEL N {a FLOAT64}}');
    PERFORM gql.request('SESSION SET GRAPH wide_return');
    PERFORM gql.request('INSERT (:N {a:1.5e0}),(:N {a:NULL}),(:N {a:3.5e0})');
    SELECT string_agg('TRUE AS c'||i,',' ORDER BY i),string_agg('c'||i||' boolean',',' ORDER BY i)
        INTO cols,defs FROM generate_series(1,256) i;
    FOREACH prefix IN ARRAY ARRAY['',repeat(' ORDER BY n.a ASC NULLS LAST LIMIT 3',65)] LOOP
        q := 'MATCH (n:N)'||prefix||' RETURN '||cols||',n.a+n.a AS lastval';
        EXECUTE format('SELECT array_agg(lastval ORDER BY lastval) FROM gql.request($1) t(%s,lastval numeric) WHERE c1 AND c256',defs)
            INTO vals USING q;
        ASSERT vals IS NOT DISTINCT FROM ARRAY[3,7,NULL]::numeric[];
    END LOOP;
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.request('DROP GRAPH wide_return');
END $wide_projection$;

-- §14.7 SR11-12 (Cor.1). A statement publishes all definitions at once.
-- SQL callers of query and query_typed retain sequential alias expansion.
DO $let_initializers$
DECLARE
    q text := 'LET x=1,y=x+2 RETURN y';
BEGIN
    ASSERT (SELECT v = 3 FROM gql.query('bag',q) AS t(v numeric));
    ASSERT (SELECT v = 3 FROM gql.query_typed('bag',q,ARRAY[]::gql.parameter[]) AS t(v numeric));
    q := 'LET x=1 LET y=x+2 RETURN y';
    ASSERT (SELECT v = 3 FROM gql.request(q) AS t(v numeric));
    ASSERT (SELECT array_agg(character_position::int ORDER BY character_position) = ARRAY[1,9]
            FROM gql.flag(q) WHERE feature_id = 'GQ09');
    ASSERT (SELECT v = 3 FROM gql.request('LET x=1,y=2 LET v=x+y RETURN v') AS t(v numeric));
    ASSERT (SELECT v = 2 FROM gql.request('LET x=1,y=LET x=2 IN x END RETURN y') AS t(v numeric));
    ASSERT (SELECT v = 2 FROM gql.request('LET x=1,y=VALUE { LET x=2 RETURN x } RETURN y') AS t(v numeric));
    ASSERT (SELECT v = 3 FROM gql.request('LET x=1 LET y=VALUE { LET z=2 RETURN z } LET z=3 RETURN z')
            AS t(v numeric));
    ASSERT (SELECT v = 1 FROM gql.request('LET x=1,y={x:3}.x RETURN x') AS t(v numeric));
    FOR q IN VALUES
        ('LET x=1,y=x+2 RETURN y'),
        ('LET x=y+2,y=1 RETURN x'),
        ('LET x=x+1 RETURN x'),
        ('LET x=1,"x"=2 RETURN x'),
        ('LET x=1 LET x=2 RETURN x'),
        ('MATCH (n:N) LET n=1 RETURN 2 AS v'),
        ('RETURN 1 AS x NEXT LET x=2 RETURN x'),
        ('LET x=1 LET y=LET x=2 IN x END RETURN y'),
        ('LET "x"=1,y=x RETURN 2 AS v'),
        ('LET x=1,y=x.k RETURN 2 AS v'),
        ('LET x=1,y=ELEMENT_ID(x) RETURN 2 AS v'),
        ('LET x=1,y=CAST(x AS INT) RETURN 2 AS v'),
        ('LET x=1,y=CASE WHEN FALSE THEN x ELSE 2 END RETURN y'),
        ('LET x=1,y=VALUE { RETURN x } RETURN y'),
        ('LET x=1,y=VALUE { LET z=x RETURN 2 AS v } RETURN y'),
        ('LET x=1,y=LET n=x IN 1 END RETURN 2 AS v'),
        ('LET x=1,y=[x] RETURN 2 AS v'),
        ('LET x=1,y={u:x}.u RETURN 2 AS v')
    LOOP
        BEGIN
            PERFORM FROM gql.request(q) AS t(v numeric);
            RAISE EXCEPTION 'request accepted invalid LET %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.flag(q);
            RAISE EXCEPTION 'flag accepted invalid LET %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
END $let_initializers$;

-- §9.2, §16.14. The completed source must survive YIELD unchanged.
DO $table_copy$
DECLARE
    q text;
BEGIN
    FOR q IN VALUES
        ('MATCH (n:N) RETURN DISTINCT TRUE AS hit,n AS item NEXT YIELD hit RETURN hit'),
        ('CALL { MATCH (n:N) RETURN DISTINCT TRUE AS hit,n AS item } YIELD hit RETURN hit'),
        ('MATCH (n:N) RETURN * NEXT YIELD n AS p RETURN p IS NOT NULL AS hit')
    LOOP
        ASSERT (SELECT count(*) = 3 AND bool_and(hit) FROM gql.request(q) AS t(hit boolean)),q;
    END LOOP;
    ASSERT (SELECT c = 3 FROM gql.request(
        'MATCH (n:N) RETURN DISTINCT TRUE AS hit,n AS item NEXT YIELD hit RETURN COUNT(*) AS c GROUP BY ()')
        AS t(c bigint));
    FOR q IN VALUES
        ('RETURN 1 AS x,2 AS y ORDER BY y NEXT YIELD x RETURN x'),
        ('CALL { RETURN 1 AS x,2 AS y ORDER BY y } YIELD x RETURN x'),
        ('RETURN 1 AS "a b" NEXT YIELD "a b" AS x RETURN x'),
        ('RETURN 1 AS y NEXT YIELD y AS z RETURN z NEXT YIELD z AS x RETURN x')
    LOOP
        ASSERT (SELECT x = 1 FROM gql.request(q) AS t(x numeric)),q;
    END LOOP;
    ASSERT (SELECT bool_and((n).id = (y).id) AND count(*) = 3 FROM gql.request(
        'MATCH (n:N) LET y=n RETURN n,y NEXT RETURN n,y') AS t(n gql.typed_node_value,y gql.typed_node_value));
    ASSERT (SELECT y = 1 FROM gql.request('RETURN 1 AS x NEXT LET y=x RETURN y NEXT RETURN y') AS t(y numeric));
    ASSERT (SELECT a = 1 AND b = 1 FROM gql.request(
        'RETURN 1 AS v NEXT YIELD v AS b,v AS a RETURN *') AS t(a numeric,b numeric));
    ASSERT (SELECT v::int = 2 FROM gql.request(
        'MATCH (n:N) RETURN CAST(n.k AS INT) AS x,CAST(n.k AS INT) AS y ORDER BY y DESC OFFSET 1 LIMIT 1 NEXT YIELD x AS v RETURN v')
        AS t(v int));
    FOR q IN VALUES ('RETURN 1 AS x NEXT YIELD missing,x RETURN x'),
        ('RETURN 1 AS x NEXT YIELD x AS a,x AS a RETURN a'),
        ('RETURN 1 AS x,2 AS y NEXT YIELD x RETURN y'),
        ('RETURN 41 AS secret,2 AS y NEXT YIELD y RETURN secret'),
        ('RETURN 1 AS x NEXT YIELD x AS y RETURN x'),
        ('RETURN 1 AS x NEXT RETURN x AS y NEXT RETURN x'),
        ('RETURN 1 AS x NEXT LET y=x RETURN y NEXT RETURN x'),
        ('RETURN 1 AS x NEXT LET y=x RETURN y+1'),
        ('CALL { RETURN 41 AS secret,2 AS y } YIELD y RETURN secret'),
        ('CALL { RETURN 1 AS x } YIELD missing,x RETURN x'),
        ('CALL { RETURN 1 AS x } YIELD x AS y,x AS y RETURN y')
    LOOP
        BEGIN
            PERFORM FROM gql.request(q) AS t(v numeric);
            RAISE EXCEPTION 'accepted invalid YIELD %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
END $table_copy$;

-- §14.9 and §16.16–17. The second key disambiguates nulls and peers.
-- Check actual emitted positions independently of PostgreSQL's input order.
SELECT gql.request('INSERT (:S {i:1,s:''a'',b:TRUE}),(:S {i:2,s:''Z'',b:FALSE}),(:S {i:3})');
SELECT gql.request('INSERT (:S {i:4,s:''a'',b:FALSE}),(:S {i:5,b:TRUE})');

CREATE FUNCTION pg_temp.check_order_keys() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_order_keys' LANGUAGE C;

DO $sort_keys$
DECLARE
    spec record;
    q text;
    ids int[];
BEGIN
    ASSERT pg_temp.check_order_keys();
    FOR spec IN VALUES
        ('n.s,n.i DESC',ARRAY[2,4,1,5,3]),
        ('n.s ASC,n.i DESCENDING',ARRAY[2,4,1,5,3]),
        ('n.s ASCENDING,n.i DESC',ARRAY[2,4,1,5,3]),
        ('n.s DESCENDING,n.i ASC',ARRAY[3,5,1,4,2]),
        ('n.s DESC NULLS LAST,n.i ASC',ARRAY[1,4,2,3,5]),
        ('n.s NULLS FIRST,n.i DESC',ARRAY[5,3,2,4,1]),
        ('n.b,n.i',ARRAY[2,4,1,5,3]),
        ('n.b DESC,n.i',ARRAY[3,1,5,2,4]),
        ('n.b,n.s,n.i DESC',ARRAY[2,4,1,5,3]),
        ('n.missing,n.i',ARRAY[1,2,3,4,5]),
        ('n.i DESC,n.i ASC',ARRAY[5,4,3,2,1]),
        ('COUNT(*),n.i DESC',ARRAY[5,4,3,2,1]),
        ('MAX(n.s),n.i DESC',ARRAY[2,4,1,5,3]),
        ('CAST(n.i AS INT)+1 DESC',ARRAY[5,4,3,2,1])
    LOOP
        q := 'MATCH (n:S) ORDER BY '||spec.column1||' RETURN CAST(n.i AS INT) AS i';
        SELECT array_agg(i ORDER BY pos) INTO ids FROM ROWS FROM (gql.request(q) AS (i int))
            WITH ORDINALITY t(i,pos);
        ASSERT ids = spec.column2,format('%s emitted %s',q,ids);
    END LOOP;
    -- Ordering cannot invent or drop copies, even when all sort keys tie.
    ASSERT (SELECT count(*) = 5 AND count(DISTINCT i) = 5 FROM gql.request(
        'MATCH (n:S) ORDER BY n.missing RETURN CAST(n.i AS INT) AS i') AS t(i int));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'MATCH (n:Missing) ORDER BY n.s RETURN n') AS t(n gql.typed_node_value));
    FOR q IN VALUES
        ('MATCH (n:S) RETURN CAST(n.i AS INT) AS i,n.s AS s ORDER BY s,i DESC'),
        ('MATCH (n:S) RETURN CAST(n.i AS INT) AS i,n.s AS s ORDER BY s ASCENDING,i DESCENDING')
    LOOP
        ASSERT (SELECT array_agg(i ORDER BY pos) = ARRAY[2,4,1,5,3]
                FROM ROWS FROM (gql.request(q) AS (i int,s gql.property_scalar))
                     WITH ORDINALITY t(i,s,pos)), q;
    END LOOP;
    FOR q IN VALUES
        ('MATCH (n:S) ORDER BY n.s,n.i DESC RETURN CAST(n.i AS INT) AS i NEXT RETURN i'),
        ('MATCH (n:S) RETURN CAST(n.i AS INT) AS i,n.s AS s NEXT ORDER BY s,i DESC RETURN i'),
        ('MATCH (n:S) RETURN CAST(n.i AS INT) AS i,n.s AS s NEXT YIELD i,s ORDER BY s,i DESC RETURN i')
    LOOP
        ASSERT (SELECT array_agg(i ORDER BY pos) = ARRAY[2,4,1,5,3]
                FROM ROWS FROM (gql.request(q) AS (i int)) WITH ORDINALITY t(i,pos)), q;
    END LOOP;
END $sort_keys$;

-- §16.17 GR 1. Edge identities deliberately disagree with source node
-- order. Keep all ties except the last key and observe the row ordinal.
DO $sort_references$
DECLARE
    prefix constant text := 'MATCH (n:N)-[e:E]->(:N) ';
    spec record;
    q text;
    ids int[];
    width text;
    pad text;
BEGIN
    PERFORM gql.request('CREATE GRAPH sort_refs ANY');
    PERFORM gql.request('SESSION SET GRAPH sort_refs');
    PERFORM gql.request('INSERT (a:N {i:1,k:1,b:FALSE,s:''a''}),(b:N {i:2,k:1.0,b:TRUE,s:''a ''})-[:E {j:1}]->(a),
        (c:N {i:3,k:1e0})-[:E {j:2}]->(b),(a)-[:E {j:3}]->(c)');
    PERFORM gql.request('INSERT (:One)');
    FOR spec IN VALUES
        ('n DESC,e',ARRAY[3,2,1]),
        ('n.k,n.b DESC,e',ARRAY[3,2,1]),
        ('n.k DESC,n.s,n',ARRAY[1,2,3]),
        ('n.missing,n.k,e DESC',ARRAY[1,3,2]),
        ('e DESC,n',ARRAY[1,3,2]),
        ('MIN(n),MAX(e) DESC',ARRAY[1,2,3]),
        ('MAX(e),MIN(n) DESC',ARRAY[2,3,1]),
        ('n.i=2,e DESC',ARRAY[1,3,2]),
        ('CASE WHEN n.i=2 THEN NULL ELSE n END DESC,e',ARRAY[2,3,1]),
        ('CASE WHEN n.i=2 THEN NULL ELSE e END,n',ARRAY[3,1,2]),
        ('CASE WHEN n.i=2 THEN n ELSE NULL END,e DESC',ARRAY[2,1,3]),
        ('EXISTS { MATCH (m:N) WHERE m.i<n.i RETURN m },e DESC',ARRAY[1,3,2])
    LOOP
        FOREACH width IN ARRAY ARRAY['',repeat('ORDER BY TRUE ',66)] LOOP
            q := prefix || width || 'ORDER BY ' || spec.column1 || ' RETURN n';
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position)=
                CASE WHEN starts_with(spec.column1,'EXISTS ') THEN ARRAY['GA04@1','GA04@'||strpos(q,'MATCH (m:N)')]
                     ELSE ARRAY['GA04@1'] END,q;
            SELECT array_agg((n).id::text::int ORDER BY pos) INTO ids FROM ROWS FROM (
                gql.request(q) AS (n gql.typed_node_value)) WITH ORDINALITY t(n,pos);
            ASSERT ids IS NOT DISTINCT FROM spec.column2,format('%s emitted %s',q,ids);
        END LOOP;
    END LOOP;
    FOR spec IN VALUES
        ('RETURN n AS a,e AS b ORDER BY a DESC,b',ARRAY[3,2,1]),
        ('RETURN n AS a,e AS b ORDER BY b DESC,a',ARRAY[1,3,2]),
        ('RETURN DISTINCT n AS a,e AS b ORDER BY b,a DESC',ARRAY[2,3,1])
    LOOP
        q := prefix || spec.column1;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'], q;
        SELECT array_agg((a).id::text::int ORDER BY pos) INTO ids FROM ROWS FROM (
            gql.request(q) AS (a gql.typed_node_value,b gql.typed_edge_value)) WITH ORDINALITY t(a,b,pos);
        ASSERT ids IS NOT DISTINCT FROM spec.column2,format('%s emitted %s',q,ids);
    END LOOP;
    SELECT string_agg('n.blank'||i||',e.blank'||i||',','' ORDER BY i) INTO pad
      FROM generate_series(1,430) t(i);
    FOREACH width IN ARRAY ARRAY['',repeat(',(:One)',128)] LOOP
        q := rtrim(prefix) || width || ' ORDER BY ' || pad || 'n.k,e.j DESC,n.i RETURN n';
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'], q;
        SELECT array_agg((n).id::text::int ORDER BY pos) INTO ids FROM ROWS FROM (
            gql.request(q) AS (n gql.typed_node_value)) WITH ORDINALITY t(n,pos);
        ASSERT ids IS NOT DISTINCT FROM ARRAY[1,3,2],format('wide sort emitted %s',ids);
    END LOOP;
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.request('DROP GRAPH sort_refs');
END $sort_references$;

-- §16.17. A deferred key still has the current input row, even when
-- the final projection neither includes nor names the source element.
DO $amended_sort$
DECLARE
    q text;
    prefix text;
    row_case record;
    ids int[];
BEGIN
    FOREACH prefix IN ARRAY ARRAY[
        'MATCH (n:N) RETURN n AS n NEXT ',
        'MATCH (n:N) RETURN n AS n NEXT MATCH (u:N) WHERE u.k=2 ',
        'MATCH (n:N) RETURN n AS n NEXT MATCH (n) ',
        'MATCH (n:N) RETURN n AS n NEXT ORDER BY n.k '
    ] LOOP
        FOR row_case IN VALUES
            ('COUNT(n)',ARRAY[1,2,3]),
            ('COUNT(DISTINCT n.k)',ARRAY[1,2,3]),
            ('SUM(CAST(n.k AS INT))',ARRAY[3,2,1]),
            ('MIN(n.k)',ARRAY[3,2,1]),
            ('CASE WHEN COUNT(*)=1 THEN n.k ELSE 1/0 END',ARRAY[3,2,1]),
            ('CASE WHEN MIN(n)=n THEN n.k ELSE 1/0 END',ARRAY[3,2,1]),
            ('CASE WHEN COUNT(n)=1 AND EXISTS {
                MATCH (m:N) WHERE m.k=n.k AND m.k=2 RETURN NULL AS v
              } THEN 1 ELSE 0 END',ARRAY[2,1,3])
        LOOP
            q := prefix || 'ORDER BY ' || row_case.column1 ||
                ' DESC,n.k RETURN CAST(n.k AS INT) AS k';
            SELECT array_agg(k ORDER BY pos) INTO ids
                FROM ROWS FROM (gql.request(q) AS (k int)) WITH ORDINALITY t(k,pos);
            ASSERT ids IS NOT DISTINCT FROM row_case.column2,format('%s emitted %s',q,ids);
        END LOOP;
    END LOOP;
    q := 'MATCH (n:N) RETURN n, CAST(n.k AS INT) AS k NEXT
          ORDER BY SUM(k) DESC OFFSET 1 LIMIT 1 RETURN CAST(n.k AS INT) AS i';
    ASSERT (SELECT count(*)=1 AND min(i)=2 FROM gql.request(q) t(i int));
    q := 'MATCH (n:Missing) RETURN n NEXT ORDER BY COUNT(n) RETURN TRUE AS hit';
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(hit boolean));
END $amended_sort$;

-- §16.17 SR 5 e). A computed alias key and a directly projected key
-- share this ORDER BY, including the latter's dynamic property mode.
DO $projected_order_types$
BEGIN
    PERFORM gql.request('CREATE GRAPH sort_alias_types ANY');
    PERFORM gql.request('USE sort_alias_types INSERT
        (:N {k:2,w:10}),(:N {k:1,w:6}),(:N {k:2,w:2})');
    ASSERT (SELECT array_agg(k ORDER BY pos)=ARRAY[2,2,1]
                   AND array_agg(gql._property_frame_to_jsonb(w)::int ORDER BY pos)=ARRAY[2,10,6]
        FROM ROWS FROM (gql.request(
            'USE sort_alias_types MATCH (n:N) RETURN CAST(n.k AS INT) AS k,n.w AS w
             ORDER BY k+0 DESC,w') AS (k int,w gql.property_scalar)) WITH ORDINALITY t(k,w,pos));
    ASSERT (SELECT array_agg(k ORDER BY pos)=ARRAY[2,2,1]
                   AND array_agg(w ORDER BY pos)=ARRAY[10,2,6]
        FROM ROWS FROM (gql.request(
            'USE sort_alias_types MATCH (n:N)
             RETURN CAST(n.k AS INT) AS k,CAST(n.w AS INT) AS w ORDER BY k+0 DESC,w DESC')
            AS (k int,w int)) WITH ORDINALITY t(k,w,pos));
    PERFORM gql.request('DROP GRAPH sort_alias_types');
END $projected_order_types$;


-- §§4.8.1–2 and 16.17. Inherited names exist before the first MATCH
-- and remain visible through an independent EXISTS in each sort key.
CREATE FUNCTION pg_temp.check_page_bindings() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_page_bindings' LANGUAGE C;

DO $page_bindings$
DECLARE
    q text;
BEGIN
    ASSERT pg_temp.check_page_bindings();
    q := 'ORDER BY TRUE OFFSET 0 LIMIT 1 ORDER BY TRUE LIMIT 0 RETURN 1 AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(v numeric)),q;
    q := 'RETURN 1 AS i,TRUE AS b NEXT ORDER BY b,i OFFSET 0 LIMIT 1
          ORDER BY i OFFSET 0 LIMIT 1 RETURN i AS v ORDER BY v';
    ASSERT (SELECT v=1 FROM gql.request(q) t(v numeric)),q;
    q := 'MATCH (n:N) OFFSET 1 MATCH (m:N) LIMIT 2 RETURN n LIMIT 1';
    ASSERT (SELECT count(*)=1 FROM gql.request(q) t(n gql.typed_node_value)),q;
    q := 'MATCH (n:N) RETURN DISTINCT n AS a ORDER BY a.k OFFSET 0 LIMIT 2';
    ASSERT (SELECT count(*)=2 FROM gql.request(q) t(a gql.typed_node_value)),q;
    q := 'MATCH (n:N),(m:N) RETURN n AS a ORDER BY a.k,m.k';
    ASSERT (SELECT count(*)=9 AND count(DISTINCT (a).id)=3
            FROM gql.request(q) t(a gql.typed_node_value)),q;
    -- Wide chains keep a clause boundary instead of retaining all
    -- intermediate prefix types. Demand the sort scope at the last key.
    SELECT string_agg(format('MATCH (n%s:Missing) LIMIT 1 ',i),'' ORDER BY i)
        INTO q FROM generate_series(1,160) i;
    ASSERT NOT EXISTS (SELECT FROM gql.request(q||'RETURN TRUE AS v') t(v boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request(q||
        'ORDER BY EXISTS { RETURN COUNT(n160) AS v } MATCH (m:Missing) RETURN TRUE AS v') t(v boolean));
    BEGIN
        PERFORM FROM gql.request(q||
            'ORDER BY EXISTS { RETURN TRUE AS n160 } MATCH (m:Missing) RETURN TRUE AS v') t(v boolean);
        RAISE EXCEPTION 'missing correlated name in wide page prefix';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM LIKE '%conflicts with a fixed outer binding%', SQLERRM;
    END;
END $page_bindings$;

-- §14.10 SR 4 c i 2 A III. A child aggregate or DISTINCT limits the outer ORDER BY heading.
CREATE FUNCTION pg_temp.check_contained_return_order(text,boolean) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_contained_return_order' LANGUAGE C STRICT;
DO $contained_return_order$
DECLARE
    form record;
    route record;
    q text;
    expected_flags text[];
BEGIN
    FOR form IN SELECT * FROM (VALUES
        ('RETURN TRUE AS hit',true,true),
        ('RETURN EXISTS { RETURN ''COUNT(*) DISTINCT GROUP BY'' AS c } AS hit',true,true),
        ('WHERE EXISTS { RETURN COUNT(*) AS c } RETURN TRUE AS hit',true,true),
        ('RETURN EXISTS { RETURN COUNT(*) AS c } AS hit',false,true),
        ('RETURN EXISTS { MATCH (m:Missing) RETURN DISTINCT m AS k } AS hit',false,false),
        ('RETURN EXISTS { RETURN EXISTS { RETURN COUNT(*) AS c } AS d } AS hit',false,true)
    ) forms(source,auxiliary,expected) LOOP
        FOR route IN SELECT * FROM (VALUES ('N',3),('Missing',0)) routes(label,rows) LOOP
            q := format('MATCH (n:%s) %s ORDER BY hit',route.label,form.source);
            expected_flags := CASE WHEN strpos(form.source,'MATCH (m:Missing)')>0
                THEN ARRAY['GA04@1','GA04@'||strpos(q,'MATCH (m:Missing)')] ELSE ARRAY['GA04@1'] END;
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position)=expected_flags
               AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'bag')
                         ORDER BY character_position)=expected_flags,q;
            ASSERT pg_temp.check_contained_return_order(q,form.auxiliary),q;
            ASSERT (SELECT count(*)=route.rows AND count(*) FILTER (WHERE hit=form.expected)=route.rows
                    FROM gql.request(q) t(hit boolean)),q;
        END LOOP;
    END LOOP;
END $contained_return_order$;

CREATE FUNCTION pg_temp.check_sort_children() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_sort_children' LANGUAGE C;

DO $sort_children$
DECLARE
    prefix text;
    body text;
    q text;
BEGIN
    ASSERT pg_temp.check_sort_children();
    BEGIN
        PERFORM FROM gql.request(
            'ORDER BY EXISTS { MATCH (n:N) RETURN EXISTS { RETURN 1 AS n } AS ok }
             RETURN TRUE AS root') t(hit boolean);
        RAISE EXCEPTION 'root sort child accepted a duplicate field';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM LIKE '%conflicts with a fixed outer binding%', SQLERRM;
    END;
    ASSERT (SELECT hit FROM gql.request(
        'ORDER BY EXISTS { MATCH (n:N) RETURN EXISTS { RETURN 1 AS v } AS ok }
         RETURN TRUE AS root') t(hit boolean));
    ASSERT (SELECT count(*)=3 AND bool_and(hit) FROM gql.request(
        'MATCH (n:N) RETURN EXISTS { MATCH (m:N) RETURN MIN(n) AS lo ORDER BY MIN(n) } AS hit')
        t(hit boolean));
    FOREACH body IN ARRAY ARRAY['COUNT(*) AS c', 'COUNT(*) AS c GROUP BY ()'] LOOP
        q := 'MATCH (n:N) ORDER BY EXISTS { RETURN 1 AS n } MATCH (m:N) RETURN ' || body;
        BEGIN
            PERFORM FROM gql.request(q) t(c bigint);
            RAISE EXCEPTION 'later grouping bypassed a sort key scope check';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM LIKE '%conflicts with a fixed outer binding%', SQLERRM;
        END;
        ASSERT (SELECT sum(c)=9 FROM gql.request(replace(q, 'RETURN 1 AS n', 'RETURN COUNT(n) AS m'))
                t(c bigint));
    END LOOP;
    FOREACH prefix IN ARRAY ARRAY['', 'ORDER BY TRUE ', repeat('ORDER BY TRUE ',66)] LOOP
        FOREACH body IN ARRAY ARRAY['RETURN 1 AS n','MATCH (m:Missing) RETURN 1 AS n'] LOOP
            q := 'MATCH (n:Missing) RETURN EXISTS { ' || prefix ||
                 'ORDER BY EXISTS { ' || body || ' } MATCH (r:N) RETURN TRUE AS x } AS hit';
            BEGIN
                PERFORM FROM gql.request(q) t(hit boolean);
                RAISE EXCEPTION 'sort child accepted a duplicate field in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                ASSERT SQLERRM LIKE '%conflicts with a fixed outer binding%', SQLERRM;
            END;
        END LOOP;
        -- The name r is local to a later MATCH, not a fixed field of the key.
        q := 'MATCH (n:N) RETURN EXISTS { ' || prefix ||
             'ORDER BY EXISTS { RETURN CASE WHEN COUNT(n)=1 THEN 1 ELSE 1/0 END AS r }
              MATCH (r:N) RETURN TRUE AS ok } AS hit';
        ASSERT (SELECT count(*)=3 AND bool_and(hit) FROM gql.request(q) t(hit boolean)),q;
    END LOOP;
END $sort_children$;

-- §14.10 SR4. The mandatory alias form sees the visible output only.
-- In a correlated query, the outer binding remains in the fixed record.
DO $alias_sort_scope$
DECLARE
    q text;
BEGIN
    q := 'MATCH (n:N) RETURN n AS r,COUNT(*) AS c ORDER BY r DESC,c';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'];
    ASSERT (SELECT count(*)=3 AND bool_and(c=1) AND
            array_agg((r).id ORDER BY pos)=array_agg((r).id ORDER BY (r).id DESC)
            FROM ROWS FROM (gql.request(q) AS (r gql.typed_node_value,c bigint))
            WITH ORDINALITY t(r,c,pos));
    q := 'MATCH (n:N) RETURN EXISTS {
        MATCH (m:N) RETURN m AS v ORDER BY v DESC } AS hit ORDER BY hit';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                 ORDER BY character_position)=ARRAY['GA04@1','GA04@'||strpos(q,'MATCH (m:N)')],q;
    ASSERT (SELECT count(*)=3 AND bool_and(hit) FROM gql.request(q) t(hit boolean));
    BEGIN
        PERFORM FROM gql.request('MATCH (n:N) RETURN COUNT(*) AS c ORDER BY n') t(c bigint);
        RAISE EXCEPTION 'discarded sort name visible outside the aggregate';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
END $alias_sort_scope$;

-- GF20. Cor.1 permits sort aggregates after an aggregate RETURN.
-- The synthesized columns affect the order but not the result heading.
DO $hidden_extrema$
DECLARE
    spec record;
    q text;
    ids int[];
BEGIN
    q := 'MATCH (n:N) RETURN EXISTS {
          MATCH (m:N) RETURN COUNT(*) AS c ORDER BY MIN(n) } AS hit';
    ASSERT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GF20');
    ASSERT (SELECT count(*)=3 AND bool_and(hit) FROM gql.request(q) t(hit boolean));
    FOR spec IN VALUES
        ('MIN(n)',ARRAY[1,2,3]),
        ('MAX(n) DESC',ARRAY[3,2,1]),
        ('MIN(DISTINCT n) DESC',ARRAY[3,2,1]),
        ('MIN(COALESCE(n,n)) DESC',ARRAY[3,2,1]),
        ('MAX(CASE WHEN n.k=1 THEN NULL ELSE n END) DESC',ARRAY[1,3,2])
    LOOP
        q := 'MATCH (n:N) RETURN CAST(n.k AS INT) AS i, COUNT(*) AS c ORDER BY '||spec.column1;
        SELECT array_agg(i ORDER BY pos) INTO ids FROM ROWS FROM (gql.request(q)
            AS (i int,c bigint)) WITH ORDINALITY t(i,c,pos) WHERE c=1;
        ASSERT ids IS NOT DISTINCT FROM spec.column2,format('%s emitted %s',q,ids);
    END LOOP;
    ASSERT (SELECT count(*)=1 AND min(c)=1 FROM gql.request(
        'OPTIONAL MATCH (n:Miss) RETURN COUNT(*) AS c ORDER BY MIN(n)') t(c bigint));
    ASSERT (SELECT count(*)=1 AND min(c)=3 FROM gql.request(
        'MATCH (n:N) RETURN COUNT(*) AS c GROUP BY () ORDER BY MAX(n)') t(c bigint));
    ASSERT (SELECT array_agg(i ORDER BY pos)=ARRAY[3,2,1] FROM ROWS FROM (gql.request(
        'MATCH (n:N) RETURN n NEXT RETURN CAST(n.k AS INT) AS i, COUNT(*) AS c ORDER BY MIN(n) DESC')
        AS (i int,c bigint)) WITH ORDINALITY t(i,c,pos));
    PERFORM gql.request('CREATE GRAPH sort_extrema ANY');
    PERFORM gql.request('USE sort_extrema INSERT (:A)-[:E {k:1}]->(:B),(:A)-[:E {k:2}]->(:B)');
    ASSERT (SELECT array_agg(i ORDER BY pos)=ARRAY[2,1] FROM ROWS FROM (gql.request(
        'USE sort_extrema MATCH (:A)-[e:E]->(:B) RETURN CAST(e.k AS INT) AS i,
         COUNT(*) AS c ORDER BY MAX(e) DESC') AS (i int,c bigint)) WITH ORDINALITY t(i,c,pos));
    BEGIN
        PERFORM FROM gql.request('MATCH (n:N) RETURN n AS x UNION ALL
            USE sort_extrema MATCH (a:A) RETURN a AS x NEXT RETURN COUNT(*) AS c ORDER BY MIN(x)') t(c bigint);
        RAISE EXCEPTION 'mixed graph column sorted by local identity';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    PERFORM gql.request('DROP GRAPH sort_extrema');
END $hidden_extrema$;

-- OFFSET and LIMIT also exercise optional GQ12/GQ13. The unpaged
-- counterparts above establish the mandatory ordering cases separately.
DO $page_inputs$
DECLARE
    q text;
    prefix constant text := 'MATCH (n:S) RETURN CAST(n.i AS INT) AS i ';
    spec record;
    ids int[];
BEGIN
    FOR q IN VALUES
        ('MATCH () ORDER BY 1 ORDER BY 2 LET item = TRUE RETURN item AS hit'),
        ('MATCH () ORDER BY 1 ORDER BY 2 RETURN TRUE AS hit NEXT RETURN TRUE AS hit')
    LOOP
        ASSERT (SELECT count(*) = 8 AND bool_and(hit) FROM gql.request(q) AS t(hit boolean)), q;
    END LOOP;
    ASSERT (SELECT count(*) = 2 FROM gql.request(prefix||'NEXT LIMIT 2 RETURN i') AS t(i int));
    ASSERT (SELECT count(*) = 3 FROM gql.request(prefix||'NEXT OFFSET 2 RETURN i') AS t(i int));
    ASSERT (SELECT count(*) = 1 FROM gql.request(prefix||'NEXT ORDER BY 1 LIMIT 1 RETURN i') AS t(i int));
    ASSERT (SELECT count(*) = 0 FROM gql.request(prefix||'NEXT LIMIT 0 RETURN i') AS t(i int));
    ASSERT (SELECT c = 2 FROM gql.request(prefix||'NEXT ORDER BY i DESC LIMIT 2 RETURN COUNT(*) AS c GROUP BY ()')
            AS t(c bigint));
    ASSERT (SELECT c = 9 FROM gql.request(prefix||'NEXT ORDER BY i DESC LIMIT 2 RETURN SUM(i) AS c GROUP BY ()')
            AS t(c bigint));
    FOR spec IN VALUES
        ('NEXT ORDER BY i DESC LIMIT 2 RETURN *',ARRAY[5,4]),
        ('NEXT ORDER BY i DESC SKIP 1 LIMIT 2 RETURN i',ARRAY[4,3]),
        ('NEXT ORDER BY i DESC LIMIT 3 ORDER BY i LIMIT 2 RETURN i',ARRAY[3,4]),
        ('NEXT ORDER BY i DESC LIMIT 3 ORDER BY i LIMIT 2 RETURN i NEXT RETURN i',ARRAY[3,4]),
        ('NEXT ORDER BY i DESC LIMIT 3 LET j=i ORDER BY j LIMIT 2 RETURN j',ARRAY[3,4]),
        ('NEXT ORDER BY i DESC OFFSET 3 LIMIT 9223372036854775807 RETURN i',ARRAY[2,1]),
        ('NEXT ORDER BY i OFFSET 9223372036854775807 LIMIT 9223372036854775807 RETURN i',ARRAY[]::int[])
    LOOP
        q := prefix||spec.column1;
        SELECT ARRAY(SELECT i FROM ROWS FROM (gql.request(q) AS (i int)) WITH ORDINALITY t(i,pos)
                     ORDER BY pos) INTO ids;
        ASSERT ids = spec.column2,format('%s emitted %s',q,ids);
    END LOOP;
    FOR q IN VALUES
        ('MATCH (n:S) RETURN n AS x NEXT ORDER BY x.i DESC LIMIT 3 ORDER BY x.i LIMIT 2 MATCH (x) RETURN CAST(x.i AS INT) AS i'),
        ('MATCH (n:S) RETURN n AS x NEXT MATCH (x) ORDER BY x.i DESC LIMIT 3 ORDER BY x.i LIMIT 2 RETURN CAST(x.i AS INT) AS i'),
        ('MATCH (n:S) ORDER BY n.i DESC LIMIT 3 ORDER BY n.i LIMIT 2 RETURN n AS x NEXT RETURN CAST(x.i AS INT) AS i'),
        ('MATCH (n:S) ORDER BY n.i DESC LIMIT 3 LET j=n.i ORDER BY j LIMIT 2 MATCH (n) RETURN CAST(n.i AS INT) AS i'),
        ('CALL { MATCH (n:S) RETURN CAST(n.i AS INT) AS i } ORDER BY i DESC LIMIT 3 ORDER BY i LIMIT 2 RETURN i')
    LOOP
        ASSERT (SELECT array_agg(i ORDER BY pos) = ARRAY[3,4] FROM ROWS FROM (gql.request(q) AS (i int))
                WITH ORDINALITY t(i,pos)), q;
    END LOOP;
    ASSERT (SELECT array_agg(i ORDER BY pos) = ARRAY[5,4]::numeric[] FROM ROWS FROM (gql.request(
        'MATCH (n:S) ORDER BY n.i DESC LIMIT 3 LET k=CAST(n.i AS INT) ORDER BY k LIMIT 2 LET r=k+1 ORDER BY r DESC RETURN r')
        AS (i numeric)) WITH ORDINALITY t(i,pos));
    FOR q IN VALUES
        ('MATCH (n:S) ORDER BY y LIMIT 3 LET y=CAST(n.i AS INT) RETURN y'),
        (prefix||'NEXT YIELD i AS x ORDER BY i RETURN x'),
        (prefix||'NEXT ORDER BY missing LIMIT 0 RETURN i')
    LOOP
        BEGIN
            PERFORM FROM gql.request(q) AS t(i int);
            RAISE EXCEPTION 'late or hidden name resolved in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
END $page_inputs$;

-- §14.1–3, §14.10. The result carries the ordered projection.
-- GQ14/GQ16 extensions use sort-only fields but do not publish them.
DO $result_scope$
DECLARE
    q text;
BEGIN
    FOR q IN VALUES
        ('{ MATCH (n:S) RETURN CAST(n.i AS INT) AS i ORDER BY i DESC }'),
        ('MATCH (n:S) RETURN CAST(n.i AS INT) AS n ORDER BY n DESC')
    LOOP
        ASSERT (SELECT array_agg(i ORDER BY pos) = ARRAY[5,4,3,2,1]
                FROM ROWS FROM (gql.request(q) AS (i int)) WITH ORDINALITY t(i,pos)), q;
    END LOOP;
    FOR q IN VALUES
        ('MATCH (n:S) RETURN CAST(n.i AS INT) AS i ORDER BY n.s,i DESC'),
        ('MATCH (n:S) RETURN CAST(n.i AS INT) AS i ORDER BY n.s,i DESC NEXT RETURN *')
    LOOP
        ASSERT (SELECT array_agg(i ORDER BY pos) = ARRAY[2,4,1,5,3]
                FROM ROWS FROM (gql.request(q) AS (i int)) WITH ORDINALITY t(i,pos)), q;
    END LOOP;
    -- Cor.1 allows a sort aggregate with an explicit group even when
    -- there is no aggregate among the projected items, and vice versa.
    ASSERT (SELECT array_agg(encode(gql.property_scalar_send(k),'hex') ORDER BY pos)
                   IS NOT DISTINCT FROM ARRAY['1100','1101',NULL]::text[]
            FROM ROWS FROM (gql.request(
                'MATCH (n:S) RETURN n.b AS k GROUP BY k ORDER BY COUNT(*) DESC,k')
                AS (k gql.property_scalar)) WITH ORDINALITY t(k,pos));
    ASSERT (SELECT count(*) = 5 AND bool_and(c = 1) FROM gql.request(
        'MATCH (n:S) RETURN COUNT(*) AS c ORDER BY COUNT(*)') AS t(c bigint));
    FOR q IN VALUES
        ('MATCH (n:S) RETURN DISTINCT CAST(n.i AS INT) AS i ORDER BY n.s,i DESC'),
        ('MATCH (n:S) RETURN CAST(n.i AS INT) AS i ORDER BY COUNT(*)'),
        ('MATCH (n:S) RETURN CAST(n.i AS INT) AS i ORDER BY EXISTS { MATCH (m:S) }'),
        ('MATCH (n:S) RETURN CAST(n.i AS INT) AS i ORDER BY n.s,i DESC NEXT RETURN n')
    LOOP
        BEGIN
            PERFORM FROM gql.request(q) AS t(i int);
            RAISE EXCEPTION 'invalid result scope accepted in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
END $result_scope$;

-- §22.12–14 and §24.2. Compare stored values, including two boundary
-- decimal frames. A tag or a scale alone does not determine distinctness.
-- §§14.10, 16.17, 22.14. Resolve each key before folding the
-- selected arm, including through a preceding NEXT output.
DO $sort_bindings$
DECLARE
    q text;
    pos int;
    prefix constant text := 'RETURN CASE WHEN TRUE THEN 1 ELSE FALSE END AS v NEXT ';
BEGIN
    FOREACH q IN ARRAY ARRAY[
        -- The inner key sees the outer WHERE candidate or NEXT
        -- heading. No projection of the enclosing RETURN is visible.
        'MATCH (n) WHERE EXISTS { MATCH (z) ORDER BY CASE WHEN TRUE THEN n ELSE 1 END
                                  RETURN TRUE AS w } RETURN TRUE AS v',
        'MATCH (n) MATCH (n)-[e]->(m) WHERE EXISTS { RETURN TRUE AS w
                                  ORDER BY CASE WHEN TRUE THEN e ELSE m END } RETURN TRUE AS v',
        'RETURN 1 AS x NEXT RETURN EXISTS { MATCH (z) ORDER BY CASE WHEN TRUE THEN x ELSE FALSE END
                                            RETURN TRUE AS w } AS v',
        'RETURN 1 AS x NEXT RETURN * NEXT RETURN EXISTS { RETURN EXISTS {
            MATCH (w) ORDER BY CASE WHEN TRUE THEN x ELSE FALSE END RETURN TRUE AS w } AS z } AS v',
        prefix || 'ORDER BY v RETURN v',
        'MATCH (n) RETURN EXISTS { RETURN CASE WHEN TRUE THEN n ELSE FALSE END AS x ORDER BY x } AS hit',
        'RETURN TRUE AS n NEXT MATCH (a)-[e]->{1,2}(b) RETURN CASE WHEN TRUE THEN n ELSE 1 END AS x ORDER BY x',
        'MATCH (a)-[e]->{1,2}(b) RETURN CASE WHEN TRUE THEN a ELSE 1 END AS x ORDER BY x',
        prefix || 'RETURN v AS x ORDER BY x',
        prefix || 'RETURN * ORDER BY v',
        prefix || 'RETURN v AS v ORDER BY v',
        prefix || 'RETURN v AS w NEXT RETURN w AS z ORDER BY z',
        'RETURN 1 AS v NEXT RETURN CASE WHEN TRUE THEN v ELSE FALSE END AS a ORDER BY a',
        'RETURN 1 AS z NEXT RETURN TRUE AS z ORDER BY CASE WHEN TRUE THEN MIN(z) ELSE FALSE END',
        'RETURN 1 AS v NEXT RETURN * NEXT RETURN * ORDER BY CASE WHEN TRUE THEN v ELSE FALSE END',
        'MATCH (n:M) ORDER BY CASE WHEN TRUE THEN n ELSE 1 END RETURN n',
        'MATCH (n:M)-[e]->(m) ORDER BY CASE WHEN TRUE THEN e ELSE n END RETURN n',
        'MATCH (n:M) RETURN n AS v ORDER BY CASE WHEN TRUE THEN v ELSE 1 END',
        'MATCH (n:M) RETURN n AS v NEXT RETURN v AS w ORDER BY CASE WHEN TRUE THEN w ELSE FALSE END',
        'RETURN 1 AS x ORDER BY CASE WHEN TRUE THEN X''AA'' ELSE ''AA'' END',
        'RETURN 1 AS x ORDER BY CASE WHEN TRUE THEN DATE ''2020-01-01'' ELSE ''2020-01-01'' END',
        'RETURN 1 AS x ORDER BY CASE WHEN TRUE THEN DURATION ''P1M'' ELSE DURATION ''P1D'' END'
    ] LOOP
        pos := strpos(q,'ORDER BY ') + length('ORDER BY ');
        IF q = 'MATCH (n:M) ORDER BY CASE WHEN TRUE THEN n ELSE 1 END RETURN n' THEN
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position,feature_id)=ARRAY['GA04@1','GA04@22'],q;
        ELSIF q = 'MATCH (n:M)-[e]->(m) ORDER BY CASE WHEN TRUE THEN e ELSE n END RETURN n' THEN
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position,feature_id)=ARRAY['GA04@1','GA04@31'],q;
        ELSIF q = 'MATCH (n:M) RETURN n AS v ORDER BY CASE WHEN TRUE THEN v ELSE 1 END' THEN
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position,feature_id)=ARRAY['GA04@1','GA04@36','GQ14@36'],q;
        ELSE
            ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04'
                         ORDER BY character_position) =
                CASE WHEN starts_with(q,'MATCH (n) MATCH ') THEN ARRAY[1,11,pos]
                     WHEN starts_with(q,'MATCH (n) WHERE EXISTS') THEN ARRAY[1,strpos(q,'MATCH (z)'),pos]
                     WHEN starts_with(q,'MATCH (n) ') THEN ARRAY[1,pos]
                     ELSE ARRAY[pos] END,q;
        END IF;
    END LOOP;
    -- The aggregate orders the mixed NEXT input, and the sort key
    -- orders the aggregate result. The projected v cannot type MIN(v).
    q := prefix || 'RETURN 1 AS v ORDER BY MIN(v)';
    pos := strpos(q,'ORDER BY ') + length('ORDER BY ');
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04'
                 ORDER BY character_position) = ARRAY[pos,pos+4],q;
    FOREACH q IN ARRAY ARRAY[
        'MATCH (n) WHERE EXISTS { MATCH (z) ORDER BY CASE WHEN TRUE THEN n ELSE z END
                                  RETURN TRUE AS w } RETURN TRUE AS v',
        'RETURN TRUE AS x NEXT RETURN EXISTS { MATCH (z) ORDER BY CASE WHEN TRUE THEN x ELSE FALSE END
                                               RETURN TRUE AS w } AS v',
        'RETURN 1 AS x NEXT RETURN TRUE AS x NEXT RETURN EXISTS { MATCH (z)
                           ORDER BY CASE WHEN TRUE THEN x ELSE FALSE END RETURN TRUE AS w } AS v',
        'RETURN 1 AS x NEXT RETURN EXISTS { RETURN TRUE AS x
                           ORDER BY CASE WHEN TRUE THEN x ELSE FALSE END } AS v',
        prefix || 'RETURN 1 AS v ORDER BY v',
        'MATCH (a)-[e]->{1,2}(b) RETURN CASE WHEN TRUE THEN a ELSE b END AS x ORDER BY x',
        'MATCH (n) RETURN EXISTS { RETURN TRUE AS n ORDER BY CASE WHEN TRUE THEN n ELSE FALSE END } AS hit',
        prefix || 'RETURN 1 AS x NEXT RETURN TRUE AS v ORDER BY v',
        'RETURN 1 AS v NEXT RETURN TRUE AS v ORDER BY CASE WHEN TRUE THEN v ELSE FALSE END',
        'MATCH (n:M),(m:M) ORDER BY CASE WHEN TRUE THEN n ELSE m END RETURN n',
        'MATCH (n:M) RETURN n AS v ORDER BY CASE WHEN TRUE THEN v ELSE n END',
        'RETURN 1 AS x ORDER BY CASE WHEN TRUE THEN X''AA'' ELSE X''BB'' END',
        'RETURN 1 AS x ORDER BY CASE WHEN TRUE THEN LOCAL TIME ''01:02:03'' ELSE ZONED TIME ''01:02:03+01:00'' END',
        'RETURN 1 AS x ORDER BY CASE WHEN TRUE THEN LOCAL DATETIME ''2020-01-01T01:02:03'' ELSE ZONED DATETIME ''2020-01-01T01:02:03+01:00'' END'
    ] LOOP
        IF q = 'MATCH (n:M),(m:M) ORDER BY CASE WHEN TRUE THEN n ELSE m END RETURN n' THEN
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position,feature_id)=ARRAY['GA04@1'],q;
        ELSIF q = 'MATCH (n:M) RETURN n AS v ORDER BY CASE WHEN TRUE THEN v ELSE n END' THEN
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position,feature_id)=ARRAY['GA04@1','GQ14@36','GA07@63'],q;
        ELSIF starts_with(q,'MATCH (n) WHERE EXISTS') THEN
            ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04'
                         ORDER BY character_position)=ARRAY[1,strpos(q,'MATCH (z)')],q;
        ELSIF starts_with(q,'MATCH (n) ') THEN
            ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=ARRAY[1],q;
        ELSE
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GA04'),q;
        END IF;
    END LOOP;
    -- Byte operators keep their domain through a projected name.
    FOREACH q IN ARRAY ARRAY['LEFT(v,1)','RIGHT(v,1)','TRIM(v)','v||v','LEFT(v||v,1)'] LOOP
        q := 'RETURN X''31FF'' AS v NEXT RETURN CASE WHEN TRUE THEN ' || q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q || ' ELSE X''00'' END AS w ORDER BY w') WHERE feature_id='GA04'),q;
        q := q || ' ELSE ''00'' END AS w ORDER BY w';
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04') = ARRAY[length(q)],q;
    END LOOP;
    q := 'RETURN 1 AS v NEXT ' || repeat('RETURN CASE WHEN TRUE THEN v ELSE v END AS v NEXT ',32)
         || 'RETURN v AS z ORDER BY z, CASE WHEN TRUE THEN z ELSE FALSE END, z';
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')
           = ARRAY[strpos(q,'ORDER BY z, ')+length('ORDER BY z, ')],q;
END $sort_bindings$;

CREATE TEMP TABLE before_nodes AS SELECT id FROM bag.nodes;
DO $order_domains$
DECLARE
    hi constant numeric := (repeat('9',131072) || '.' || repeat('9',16383))::numeric;
    lo constant numeric := ('-0.' || repeat('0',16382) || '1')::numeric;
    args gql.parameter[] := ARRAY[ROW('hi',gql.pack_exact_scalar(hi))::gql.parameter,
                                 ROW('lo',gql.pack_exact_scalar(lo))::gql.parameter];
    stmt text;
    r record;
BEGIN
    PERFORM gql.request('INSERT (:D {i:1,x:1}),(:D {i:2,x:1.00}),(:D {i:3,x:1e0})');
    PERFORM gql.request('INSERT (:D {i:4,x:$lo}),(:D {i:5,x:$hi}),(:D {i:6,x:NULL}),(:D {i:7})',args);
    ASSERT (SELECT array_agg(i ORDER BY pos) = ARRAY[4,3,2,1,5,7,6]
            FROM ROWS FROM (gql.request('MATCH (n:D) ORDER BY n.x,n.i DESC RETURN CAST(n.i AS INT) AS i')
                AS (i int)) WITH ORDINALITY t(i,pos));
    ASSERT (SELECT count(*) = 4 AND count(x) = 3
            FROM gql.request('MATCH (n:D) RETURN DISTINCT n.x AS x ORDER BY x') AS t(x gql.property_scalar));
    SELECT * INTO STRICT r FROM gql.request(
        'MATCH (n:D) RETURN COUNT(DISTINCT n.x) AS c, MIN(n.x) AS low, MAX(n.x) AS high GROUP BY ()')
        AS t(c bigint,low gql.property_scalar,high gql.property_scalar);
    ASSERT r.c = 3;
    ASSERT gql.property_scalar_send(r.low) = gql.property_scalar_send(gql.pack_exact_scalar(lo));
    ASSERT gql.property_scalar_send(r.high) = gql.property_scalar_send(gql.pack_exact_scalar(hi));
    ASSERT (SELECT count(*) = 3 FROM gql.request(
        'MATCH (n:D) WHERE n.x = 1 RETURN n') AS t(n gql.typed_node_value));
    ASSERT (SELECT count(*) = 3 FROM gql.request(
        'MATCH (n:D) WHERE n.x > $lo AND n.x < $hi RETURN n',args) AS t(n gql.typed_node_value));
    ASSERT (SELECT count(*) = 7 FROM gql.request(
        'MATCH (n:D) MATCH (s:S) RETURN DISTINCT n') AS t(n gql.typed_node_value));
    ASSERT (SELECT count(*) = 3 FROM gql.request(
        'MATCH (n:S) RETURN DISTINCT n.b AS b') AS t(b gql.property_scalar));
    ASSERT (SELECT count(*) = 3 FROM gql.request(
        'MATCH (n:S) RETURN DISTINCT n.s AS s') AS t(s gql.property_scalar));
    PERFORM gql.request('INSERT (:M {i:1,x:TRUE}),(:M {i:2,x:1}),(:M {i:3,x:''text''})');
    COMMIT;
    FOR stmt IN VALUES
        ('MATCH (n:M) RETURN DISTINCT n ORDER BY n.x'),
        ('MATCH (n:M) RETURN DISTINCT * ORDER BY n.i,n.x LIMIT 0')
    LOOP
        BEGIN
            PERFORM FROM gql.request(stmt) AS t(n gql.typed_node_value);
            RAISE EXCEPTION 'incomparable element properties accepted in %',stmt;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    FOR stmt IN VALUES
        ('MATCH (n:M) ORDER BY n.x RETURN CAST(n.i AS INT) AS i'),
        ('MATCH (n:M) ORDER BY n.x LIMIT 0 RETURN CAST(n.i AS INT) AS i'),
        ('MATCH (n:M) RETURN DISTINCT n.x AS x'),
        ('MATCH (n:M) RETURN MIN(n.x) AS x GROUP BY ()'),
        ('MATCH (n:M) RETURN MAX(n.x) AS x GROUP BY ()'),
        ('MATCH (n:M) WHERE n.x = 1 RETURN CAST(n.i AS INT) AS i'),
        ('MATCH (n:M) WHERE n.x < 1 RETURN CAST(n.i AS INT) AS i')
    LOOP
        BEGIN
            IF stmt LIKE '% AS i' THEN
                PERFORM FROM gql.request(stmt) AS t(i int);
            ELSE
                PERFORM FROM gql.request(stmt) AS t(x gql.property_scalar);
            END IF;
            RAISE EXCEPTION 'incomparable values accepted in %',stmt;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
END $order_domains$;
DELETE FROM bag.nodes WHERE id NOT IN (SELECT id FROM pg_temp.before_nodes);
DROP TABLE pg_temp.before_nodes;

CREATE FUNCTION pg_temp.check_request_context() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_request_context' LANGUAGE C;

-- §4.8.1–2. The same prepared call must not reuse a result or a
-- diagnostic from an earlier evaluation, including after an exception.
DO $result_sites$
DECLARE
    stmt text;
    bad text;
    expected boolean;
    n int;
    ok boolean;
BEGIN
    FOREACH expected IN ARRAY ARRAY[true,false,true] LOOP
        stmt := 'RETURN COALESCE(' ||
            repeat('NULLIF(EXISTS { RETURN TRUE AS x }, TRUE),',520) ||
            'EXISTS { RETURN 1 / 1 AS x }) AS ok';
        IF NOT expected THEN
            bad := replace(stmt,'1 / 1','1 / 0');
            BEGIN
                PERFORM FROM gql.request(bad) t(ok boolean);
                RAISE EXCEPTION 'suppressed a failing result evaluation';
            EXCEPTION WHEN division_by_zero THEN NULL;
            END;
            ROLLBACK;
            stmt := 'MATCH (w:Missing) RETURN TRUE AS ok';
        END IF;
        SELECT count(*),bool_and(t.ok) INTO n,ok FROM gql.request(stmt) t(ok boolean);
        ASSERT n = expected::int AND ok IS NOT DISTINCT FROM NULLIF(expected,false);
    END LOOP;
    ASSERT (SELECT count(*)=1 AND count(v)=0 FROM gql.request(
        'RETURN UNKNOWN AS v') t(v boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'MATCH (w:Missing) RETURN UNKNOWN AS v') t(v boolean));
    ASSERT (SELECT count(*)=1 AND count(v)=0 FROM gql.request(
        'OPTIONAL MATCH (w:Missing) RETURN w AS v') t(v gql.typed_node_value));
    PERFORM gql.request('RETURN UNKNOWN AS v SESSION CLOSE');
    PERFORM gql.request('SESSION SET GRAPH bag');
    ASSERT (SELECT count(*)=3 FROM gql.request('MATCH (w:N) RETURN w AS v')
        t(v gql.typed_node_value));
END $result_sites$;

-- §4.17.1 D4. An SQL cursor retains the published rows while another
-- request evaluates fresh working sites with its own arguments.
DO $result_cursor_scope$
DECLARE
    stmt constant text := 'MATCH (n:S)
        RETURN CASE WHEN n.s = ''a'' THEN ''a'' WHEN n.s = ''Z'' THEN ''z'' ELSE ''absent'' END AS tone,
        EXISTS { MATCH (n) WHERE $cursor_gate AND n.b IS TRUE RETURN ''witness'' AS child_value } AS hit,
        CASE WHEN $cursor_word = ''first'' THEN ''first''
             WHEN $cursor_word = ''second'' THEN ''second'' ELSE ''stored'' END AS caption';
    published refcursor;
    observed record;
    expected record;
BEGIN
    PERFORM gql.request('SESSION SET VALUE $cursor_gate = FALSE SESSION SET VALUE $cursor_word = ''stored''');
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(stmt))=ARRAY['GA04@1'],stmt;
    OPEN published FOR
        SELECT tone,hit,caption FROM gql.request(stmt,
            ARRAY[ROW('cursor_gate',gql.pack_property_scalar(TRUE))::gql.parameter,
                  ROW('cursor_word',gql.pack_property_scalar(convert_to('first','UTF8')))::gql.parameter])
            AS t(tone text,hit boolean,caption text)
        ORDER BY tone COLLATE "C",hit;
    FETCH NEXT FROM published INTO observed;
    ASSERT FOUND AND (observed.tone,observed.hit,observed.caption)
        IS NOT DISTINCT FROM ('a'::text,FALSE,'first'::text);

    ASSERT (SELECT array_agg(tone ORDER BY tone COLLATE "C") = ARRAY['a','a','absent','absent','z']
                   AND count(*) FILTER (WHERE hit IS FALSE AND caption = 'second') = 5
            FROM gql.request(stmt,
                ARRAY[ROW('cursor_word',gql.pack_property_scalar(convert_to('second','UTF8')))::gql.parameter])
                AS t(tone text,hit boolean,caption text));
    FOR expected IN SELECT * FROM (VALUES ('a',TRUE),('absent',FALSE),('absent',TRUE),('z',FALSE))
            AS expected_rows(tone,hit) LOOP
        FETCH NEXT FROM published INTO observed;
        ASSERT FOUND AND (observed.tone,observed.hit,observed.caption)
            IS NOT DISTINCT FROM (expected.tone,expected.hit,'first'::text);
    END LOOP;
    FETCH NEXT FROM published INTO observed;
    ASSERT NOT FOUND;
    CLOSE published;
    ASSERT (SELECT ok FROM gql.request('RETURN $cursor_word = ''stored'' AND NOT $cursor_gate AS ok')
            AS t(ok boolean));
    PERFORM gql.request('SESSION RESET PARAMETER $cursor_gate SESSION RESET PARAMETER $cursor_word');
END $result_cursor_scope$;

-- §4.7–4.9 and §22.1. Only referenced names must agree with the
-- session. Their request descriptors apply even to an unevaluated arm.
DO $request_context$
DECLARE
    f gql.property_scalar;
    a gql.parameter[];
    stmt constant text := 'MATCH (n:N) RETURN $b IS TRUE AS b,
        EXISTS { MATCH (n) WHERE $s = ''old'' RETURN TRUE AS witness } AS s';
BEGIN
    ASSERT pg_temp.check_request_context();
    ASSERT NOT EXISTS (SELECT FROM gql.request('RETURN TRUE AS v LIMIT 0') t(v boolean));
    ASSERT (SELECT count(*) = 1 AND bool_and(v) FROM gql.request('{ RETURN TRUE AS v }') t(v boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request('RETURN 1 AS x LIMIT 0 NEXT RETURN x') t(x numeric));
    ASSERT (SELECT count(*) = 1 FROM gql.request('RETURN 1 AS x') t(x numeric));
    PERFORM gql.request('SESSION SET VALUE $v = 42 SESSION SET VALUE $s = ''old''
                         SESSION SET VALUE $b = UNKNOWN SESSION SET VALUE $d = 123.40');
    FOREACH f IN ARRAY ARRAY[gql.pack_property_scalar(true), gql.pack_null_parameter('boolean'),
        gql.pack_property_scalar('7'::bytea), gql.pack_property_scalar(2::double precision),
        gql.pack_null_parameter('gql.node_reference'), gql.pack_exact_scalar(1.23),
        gql.pack_null_parameter('numeric',1)] LOOP
        a := ARRAY[ROW('v', f)::gql.parameter];
        ASSERT (SELECT x FROM gql.request('RETURN TRUE AS x',a) t(x boolean));
        BEGIN
            PERFORM FROM gql.request('RETURN CASE WHEN TRUE THEN TRUE ELSE $v IS NULL END AS x',a)
                t(x boolean);
            RAISE EXCEPTION 'accepted an incompatible request parameter';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM = 'incompatible type for GQL request parameter "v"', SQLERRM;
        END;
        ASSERT (SELECT x = 42 FROM gql.request('RETURN $v AS x') t(x numeric));
    END LOOP;
    a := ARRAY[ROW('v',gql.pack_property_scalar(7))::gql.parameter,
        ROW('s',gql.pack_property_scalar('new'::bytea))::gql.parameter,
        ROW('b',gql.pack_property_scalar(true))::gql.parameter,
        ROW('d',gql.pack_exact_scalar(5.6))::gql.parameter];
    ASSERT (SELECT v = 7 AND s AND b AND d = 5.6 FROM gql.request(
        'RETURN $v AS v, $s = ''new'' AS s, $b AS b, $d AS d',a)
        t(v integer,s boolean,b boolean,d numeric));
    ASSERT (SELECT v = 42 AND s AND b AND d = 123.40 FROM gql.request(
        'RETURN $v AS v, $s = ''old'' AS s, $b IS NULL AS b, $d AS d')
        t(v numeric,s boolean,b boolean,d numeric));
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(stmt))=ARRAY['GA04@1'],stmt;
    FOR step IN 1..4 LOOP
        a := ARRAY[]::gql.parameter[];
        IF step = 2 THEN
            a := ARRAY[ROW('b',gql.pack_property_scalar(true))::gql.parameter,
                       ROW('s',gql.pack_null_parameter('text'))::gql.parameter];
        ELSIF step = 4 THEN
            PERFORM gql.request('SESSION SET VALUE $b = TRUE SESSION SET VALUE $s = ''new''');
        END IF;
        ASSERT (SELECT count(*) = 3 AND bool_and(b = (step IN (2,4)) AND s = (step IN (1,3)))
                FROM gql.request(stmt,a) t(b boolean,s boolean)),step;
    END LOOP;
    PERFORM gql.request('SESSION SET VALUE $d = NULL SESSION SET VALUE $s = NULL');
    ASSERT (SELECT d AND s FROM gql.request('RETURN $d IS NULL AS d, $s IS NULL AS s',
        ARRAY[ROW('d',gql.pack_null_parameter('numeric',2))::gql.parameter,
              ROW('s',gql.pack_null_parameter('text'))::gql.parameter]) t(d boolean,s boolean));
    BEGIN
        PERFORM FROM gql.request('RETURN $d IS NULL AS d',
            ARRAY[ROW('d',gql.pack_null_parameter('numeric',3))::gql.parameter]) t(d boolean);
        RAISE EXCEPTION 'session NULL lost the declared scale';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'incompatible type for GQL request parameter "d"', SQLERRM;
    END;
    ASSERT (SELECT d FROM gql.request('RETURN $d IS NULL AS d') t(d boolean));
    ASSERT (SELECT count(*) = 1 FROM gql.request('RETURN TRUE AS ok') t(ok boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request('LIMIT 0 RETURN TRUE AS ok') t(ok boolean));
    ASSERT (SELECT count(*) = 1 FROM gql.request('RETURN TRUE AS ok') t(ok boolean));
    PERFORM gql.request('SESSION RESET ALL PARAMETERS');
    ASSERT pg_temp.check_request_context();
    ASSERT NOT EXISTS (SELECT FROM gql.request('RETURN TRUE AS v LIMIT 0') t(v boolean));
    ASSERT (SELECT count(*) = 1 AND bool_and(v) FROM gql.request('{ RETURN TRUE AS v }') t(v boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request('RETURN 1 AS x LIMIT 0 NEXT RETURN x') t(x numeric));
    ASSERT (SELECT count(*) = 1 FROM gql.request('RETURN 1 AS x') t(x numeric));
END $request_context$;

-- §§20.4 and 22.1 SR5. Resolve dynamic parameter names during annotation.
DO $parameter_annotation$
DECLARE
    inputs gql.parameter[] := ARRAY[
        ROW('i',gql.pack_property_scalar(-2147483648))::gql.parameter,
        ROW('d',gql.pack_exact_scalar(7.120))::gql.parameter,
        ROW('a',gql.pack_property_scalar('-0'::float8))::gql.parameter,
        ROW('b',gql.pack_property_scalar(false))::gql.parameter,
        ROW('s',gql.pack_property_scalar(decode('610062','hex')))::gql.parameter,
        ROW('ni',gql.pack_null_parameter('integer'))::gql.parameter,
        ROW('nd',gql.pack_null_parameter('numeric',3))::gql.parameter,
        ROW('nf',gql.pack_null_parameter('double precision'))::gql.parameter,
        ROW('nb',gql.pack_null_parameter('boolean'))::gql.parameter,
        ROW('ns',gql.pack_null_parameter('text'))::gql.parameter,
        ROW('u',NULL)::gql.parameter,
        ROW('é',gql.pack_property_scalar(1))::gql.parameter,
        ROW('é',gql.pack_property_scalar(2))::gql.parameter,
        ROW('k X',gql.pack_property_scalar(3))::gql.parameter,
        ROW('ẋ',gql.pack_property_scalar(4))::gql.parameter,
        ROW('b\z',gql.pack_property_scalar(5))::gql.parameter
    ];
    scenario record;
    q text;
    err text;
    p text := 'MATCH (n:N) RETURN $a AS a,$b AS b,$d AS d,$i AS i,$s AS s';
BEGIN
    FOREACH q IN ARRAY ARRAY[p,p||' NEXT RETURN a,b,d,i,s',
        p||' NEXT RETURN * NEXT RETURN *',
        'MATCH (n:N) RETURN MAX($a) AS a,MIN($b) AS b,MIN($d) AS d,MAX($i) AS i,MAX($s) AS s']
    LOOP
        IF q = p OR q = 'MATCH (n:N) RETURN MAX($a) AS a,MIN($b) AS b,MIN($d) AS d,MAX($i) AS i,MAX($s) AS s' THEN
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position,feature_id)=ARRAY['GA04@1'],q;
        ELSE
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id <> 'GQ20'), (SELECT jsonb_agg(z) FROM gql.flag(q) z);
        END IF;
        ASSERT (SELECT count(*)=3 AND bool_and(i=-2147483648 AND scale(d)=3 AND d=7.120
            AND encode(float8send(a),'hex')='8000000000000000' AND NOT b
            AND gql.property_scalar_send(s)=gql.property_scalar_send(gql.pack_property_scalar(decode('610062','hex'))))
            FROM gql.request(q,inputs) t(a float8,b boolean,d numeric,i integer,s gql.property_scalar)),q;
    END LOOP;
    q := 'MATCH (n:N) RETURN SUM($d) AS x GROUP BY ()';
    ASSERT (SELECT x = 21.360 AND scale(x) = 3 FROM gql.request(q,inputs) t(x numeric));
    q := 'MATCH (n:N) RETURN AVG($d) AS x GROUP BY ()';
    ASSERT (SELECT x = 7.120 AND scale(x) >= 3 FROM gql.request(q,inputs) t(x numeric));
    ASSERT (SELECT x IS NULL FROM gql.request(replace(q,'(n:N)','(n:Missing)'),inputs) t(x numeric));
    q := 'MATCH (n:N) RETURN MIN($a) AS x GROUP BY ()';
    ASSERT (SELECT encode(float8send(x),'hex') = '8000000000000000'
        FROM gql.request(q,inputs) t(x float8));
    q := 'SELECT MAX($s) AS x FROM bag MATCH (n:N) GROUP BY ()';
    ASSERT (SELECT gql.property_scalar_send(x) = gql.property_scalar_send(gql.pack_property_scalar(decode('610062','hex')))
        FROM gql.request(q,inputs) t(x gql.property_scalar));
    q := 'RETURN $ni IS NULL AS i,$nd IS NULL AS d,$nf IS NULL AS f,
                 $nb IS NULL AS b,$ns IS NULL AS s,$u IS NULL AS u';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q));
    ASSERT (SELECT i AND d AND f AND b AND s AND u FROM gql.request(q,inputs) t(i bool,d bool,f bool,b bool,s bool,u bool));
    q := $q$MATCH (n:N) RETURN $é AS a,$é AS b,$"k X" AS c,$ẋ AS d,$"b\\z" AS e$q$;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'];
    ASSERT (SELECT count(*)=3 AND bool_and(a=1 AND b=2 AND c=3 AND d=4 AND e=5)
            FROM gql.request(q,inputs) t(a int,b int,c int,d int,e int));
    FOR scenario IN VALUES
        ('RETURN $missing AS x', NULL),
        ('RETURN CASE WHEN TRUE THEN 1 ELSE $missing END AS x', NULL),
        ('RETURN COALESCE(1,$missing) AS x', NULL),
        ('RETURN NULLIF(1,$missing) AS x', NULL),
        ('RETURN CASE 1 WHEN 1 THEN 1 WHEN $missing THEN 2 ELSE 3 END AS x', NULL),
        ('MATCH (n:Missing) RETURN $missing AS x', NULL),
        ('MATCH (n:Missing) WHERE $missing = 1 RETURN TRUE AS ok', NULL),
        ('MATCH (n:N WHERE $missing = 1) RETURN TRUE AS ok', NULL),
        ('MATCH (n:Missing) RETURN TRUE AS x ORDER BY $missing', 'GQ14'),
        ('MATCH (n:Missing) ORDER BY $missing RETURN TRUE AS x', NULL),
        ('RETURN EXISTS { MATCH (n:Missing) RETURN $missing AS x } AS x', NULL),
        ('MATCH (n:Missing) RETURN $i AS x NEXT RETURN $missing AS x', 'GQ20'),
        ('RETURN CASE WHEN TRUE THEN 1 '||repeat('WHEN FALSE THEN 2 ',530)||'ELSE $missing END AS x', NULL),
        ('RETURN COALESCE(1, '||repeat('NULL, ',520)||'$missing) AS x', NULL)
    LOOP
        q := scenario.column1;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position,feature_id) =
            CASE WHEN q LIKE 'MATCH %' AND strpos(q,' NEXT ')=0 AND scenario.column2='GQ14'
                    THEN ARRAY['GA04@1','GQ14@'||strpos(q,'$missing')]
                 WHEN q LIKE 'MATCH %' AND strpos(q,' NEXT ')=0 THEN ARRAY['GA04@1']
                 WHEN q LIKE 'RETURN EXISTS %' THEN ARRAY['GA04@'||strpos(q,'MATCH (n:Missing)')]
                 WHEN scenario.column2='GQ20' THEN ARRAY['GQ20@'||strpos(q,'NEXT')]
                 ELSE ARRAY[]::text[] END, left(q,90);
        BEGIN
            PERFORM FROM gql.request(q,inputs) t(x text);
            RAISE EXCEPTION 'missing binding accepted in %',left(q,90);
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS err = MESSAGE_TEXT;
            ASSERT err LIKE '%missing GQL parameter "missing"%', left(q,90)||' => '||err;
        END;
    END LOOP;
END $parameter_annotation$;

-- The rightmost preceding SET has precedence over the original request.
-- A failure in a later SET must leave the persistent dictionary unchanged.
DO $parameter_sources$
DECLARE
    params gql.parameter[] := ARRAY[ROW('seed',gql.pack_exact_scalar(12.30))::gql.parameter,
        ROW('txt',gql.pack_property_scalar('new'::bytea))::gql.parameter,
        ROW('flag',gql.pack_property_scalar(false))::gql.parameter,
        ROW('ival',gql.pack_property_scalar(7))::gql.parameter,
        ROW('null_dec',gql.pack_null_parameter('numeric',2))::gql.parameter,
        ROW('null_s',gql.pack_null_parameter('text'))::gql.parameter];
    cmd text;
BEGIN
    PERFORM gql.request('SESSION SET VALUE $seed = 42.00');
    PERFORM gql.request('SESSION SET VALUE $copy1 = $seed SESSION SET VALUE $seed = 1
                         SESSION SET VALUE $copy2 = $seed SESSION SET VALUE $seed = 2.10
                         SESSION SET VALUE $copy3 = $seed SESSION SET VALUE $s = $txt
                         SESSION SET VALUE $f = $flag SESSION SET VALUE $i = $ival
                         SESSION SET VALUE $n = $null_dec SESSION SET VALUE $z = $null_s', params);
    ASSERT (SELECT a = 12.30 AND b = 1 AND scale(b) = 2 AND c = 2.10 AND s
        AND NOT f AND i = 7 AND n AND z FROM gql.request(
        'RETURN $copy1 AS a, $copy2 AS b, $copy3 AS c, $s = ''new'' AS s,
                $f AS f, $i AS i, $n IS NULL AS n, $z IS NULL AS z')
        t(a numeric,b numeric,c numeric,s boolean,f boolean,i integer,n boolean,z boolean));
    PERFORM gql.request('SESSION SET VALUE $j = $i SESSION SET VALUE $i = NULL
                         SESSION SET VALUE $j = 2147483647 SESSION SET VALUE $k = $arg',
        ARRAY[ROW('arg',gql.pack_null_parameter('integer'))::gql.parameter]);
    ASSERT (SELECT i IS NULL AND j = 2147483647 AND k IS NULL FROM gql.request(
        'RETURN $i AS i, $j AS j, $k AS k') t(i integer,j integer,k integer));
    BEGIN
        PERFORM gql.request('SESSION SET VALUE $i = 2147483648');
        RAISE EXCEPTION 'lost INT32 bounds across NULL';
    EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.request('RETURN $k AS x',
            ARRAY[ROW('k',gql.pack_exact_scalar(12345678912345))::gql.parameter]) t(x numeric);
        RAISE EXCEPTION 'lost INT32 bounds for a typed NULL';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    PERFORM gql.request('SESSION SET VALUE $k = -2147483648 SESSION SET VALUE $i = $k');
    ASSERT (SELECT i = -2147483648 FROM gql.request('RETURN $i AS i') t(i integer));
    PERFORM gql.request('SESSION SET VALUE $n = 1 SESSION SET VALUE $seed = $n
                         SESSION SET VALUE $z = $s');
    ASSERT (SELECT d = 1 AND scale(d) = 2 AND z FROM gql.request(
        'RETURN $seed AS d, $z = ''new'' AS z') t(d numeric,z boolean));
    ASSERT (SELECT d = 12.30 FROM gql.request('RETURN $seed AS d',params) t(d numeric));
    PERFORM gql.request('SESSION SET VALUE $seed = NULL SESSION SET VALUE $copy3 = $seed
                         SESSION SET VALUE $seed = 1.2300');
    ASSERT (SELECT d = 1.23 AND scale(d) = 2 AND n FROM gql.request(
        'RETURN $seed AS d, $copy3 IS NULL AS n') t(d numeric,n boolean));
    BEGIN
        PERFORM gql.request('SESSION SET VALUE $s = ''bad'' SESSION SET VALUE $seed = 1.234');
        RAISE EXCEPTION 'lossy reassignment changed the declared scale';
    EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
    END;
    FOREACH cmd IN ARRAY ARRAY['SESSION SET VALUE $f = $seed',
        'SESSION SET VALUE $copy1 = $missing',
        'SESSION SET VALUE $copy1 = $f'] LOOP
        BEGIN
            PERFORM gql.request('SESSION SET VALUE $s = ''bad'' ' || cmd);
            RAISE EXCEPTION 'invalid reference in %',cmd;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT d = 1.23 AND s AND NOT f FROM gql.request(
        'RETURN $seed AS d, $s = ''new'' AS s, $f AS f') t(d numeric,s boolean,f boolean));
    PERFORM gql.request('SESSION SET GRAPH $graph_arg = CURRENT_GRAPH
                         SESSION SET TABLE $table_arg = TABLE { RETURN 1 AS a }');
    FOREACH cmd IN ARRAY ARRAY['SESSION SET VALUE IF NOT EXISTS $seed = $missing',
        'SESSION SET VALUE IF NOT EXISTS $seed = $seed',
        'SESSION SET GRAPH $graph_copy = $graph_arg', 'SESSION SET TABLE $table_copy = $table_arg'] LOOP
        BEGIN
            PERFORM gql.request(cmd, ARRAY[ROW('seed',gql.pack_property_scalar(true))::gql.parameter,
                ROW('graph_arg',gql.pack_property_scalar(true))::gql.parameter,
                ROW('table_arg',gql.pack_property_scalar(true))::gql.parameter]);
            RAISE EXCEPTION 'skipped parameter annotation for %',cmd;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    PERFORM gql.request('SESSION SET VALUE IF NOT EXISTS $seed = $seed',params);
    ASSERT (SELECT d = 1.23 FROM gql.request('RETURN $seed AS d') t(d numeric));
    PERFORM gql.request('SESSION RESET ALL PARAMETERS');
END $parameter_sources$;

CREATE FUNCTION pg_temp.check_site_types() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_site_types' LANGUAGE C;

DO $site_types$
DECLARE
    ty text;
BEGIN
    ASSERT pg_temp.check_site_types();
    FOREACH ty IN ARRAY ARRAY['LIST[1]','LIST<ANY>[1]','ARRAY[1]','ARRAY<ANY>[1]'] LOOP
        ASSERT (SELECT x = '[1]'::jsonb FROM gql.request(
            'LET x TYPED '||ty||' = [1,NULL] RETURN x AS x') t(x jsonb)),ty;
        ASSERT (SELECT x FROM gql.request('RETURN [1,2] IS NOT TYPED '||ty||' AS x') t(x boolean)),ty;
        BEGIN
            PERFORM FROM gql.request('LET x TYPED '||ty||' = [1,2] RETURN x AS x') t(x jsonb);
            RAISE EXCEPTION 'accepted a non-null excess element for %',ty;
        EXCEPTION WHEN SQLSTATE '2202F' THEN NULL;
        END;
        ROLLBACK;
        ASSERT (SELECT x FROM gql.request('LET x TYPED '||ty||' | LIST<FLOAT> = [1,2]
            RETURN x IS TYPED LIST<FLOAT> AS x') t(x boolean)),ty;
        ASSERT (SELECT x = '{"v":[1]}'::jsonb FROM gql.request(
            'LET x TYPED RECORD {v '||ty||'} = {v:[1,NULL]} RETURN x AS x') t(x jsonb)),ty;
    END LOOP;
    ASSERT (SELECT x FROM gql.request('RETURN [1,TRUE] IS TYPED LIST[2] AS x') t(x boolean));
    ASSERT (SELECT x FROM gql.request('RETURN [1,2] IS TYPED LIST[1]|LIST[2] AS x') t(x boolean));
END $site_types$;

-- §22.16, ID022. Keep UCS_BASIC inside the request even when the host
-- asks for case-insensitive output and regards distinct spellings as equal.
DO $default_order$
DECLARE
    r record;
BEGIN
    PERFORM gql.request($q$INSERT (:C {i:1,s:'A'}),(:C {i:2,s:'a'}),(:C {i:3,s:'é'})$q$);
    PERFORM gql.request($q$INSERT (:C {i:4,s:'é'}),(:C {i:5,s:'Z'}),(:C {i:6,s:'A'})$q$);
    ASSERT (SELECT a AND b AND c FROM gql.request(
        $q$RETURN 'a' > 'Z' AS a, 'é' > 'é' AS b, 'A' <> 'a' AS c$q$) t(a boolean,b boolean,c boolean));
    ASSERT (SELECT array_agg(i ORDER BY pos) = ARRAY[1,6,5,2,4,3]
        FROM ROWS FROM (gql.request('MATCH (n:C) ORDER BY n.s,n.i RETURN CAST(n.i AS INT) AS i')
            AS (i int)) WITH ORDINALITY t(i,pos));
    SELECT * INTO STRICT r FROM gql.request('MATCH (n:C)
        RETURN COUNT(DISTINCT n.s) AS cnt, MIN(n.s) AS lo, MAX(n.s) AS hi GROUP BY ()')
        t(cnt bigint,lo gql.property_scalar,hi gql.property_scalar);
    ASSERT r.cnt = 5;
    ASSERT gql.property_scalar_send(r.lo) = gql.property_scalar_send(gql.pack_property_scalar('A'::bytea));
    ASSERT gql.property_scalar_send(r.hi) = gql.property_scalar_send(gql.pack_property_scalar('é'::bytea));
    IF EXISTS (SELECT FROM pg_collation WHERE collprovider = 'i') THEN
        CREATE COLLATION gql.site_fold (provider = icu, locale = 'und-u-ks-level2', deterministic = false);
        ASSERT (SELECT count(*) = 5 AND count(DISTINCT s) = 3 AND
                array_agg(s COLLATE "C" ORDER BY pos) = ARRAY['A','Z','a','é','é']
            FROM ROWS FROM (gql.request(
                'MATCH (n:C) RETURN DISTINCT CAST(n.s AS STRING) AS s ORDER BY s')
                AS (s text COLLATE gql.site_fold)) WITH ORDINALITY t(s,pos));
        DROP COLLATION gql.site_fold;
    END IF;
END $default_order$;

-- §20.21 SR 2, GR 3 and 5. Monadic minus checks the declared factor
-- domain, including when the host carrier is wider than the GQL type.
DO $factor_bounds$
DECLARE
    expr text;
BEGIN
    FOREACH expr IN ARRAY ARRAY['-CAST(-128 AS INT8)', '-CAST(-32768 AS INT16)',
        '-CAST(-2147483648 AS INT32)', '-CAST(1 AS UINT8)', '-CAST(2 AS UINT16)',
        '-(+CAST(7 AS UINT8))', '-(-CAST(-128 AS INT8))'] LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN '||expr||' AS x') t(x integer);
            RAISE EXCEPTION 'missed unary overflow in %',expr;
        EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    FOREACH expr IN ARRAY ARRAY['-CAST(-9223372036854775808 AS INT64)', '-CAST(1 AS UINT32)'] LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN '||expr||' AS x') t(x bigint);
            RAISE EXCEPTION 'missed bigint overflow in %',expr;
        EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    FOREACH expr IN ARRAY ARRAY['-CAST(1 AS UINT64)', '-CAST(-128 AS INT8) + 1'] LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN '||expr||' AS x') t(x numeric);
            RAISE EXCEPTION 'missed intermediate overflow in %',expr;
        EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
    BEGIN
        PERFORM FROM gql.request('RETURN -CAST(-128 AS INT8) = 128 AS x') t(x boolean);
        RAISE EXCEPTION 'lost unary bounds in comparison';
    EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
    END;
    ROLLBACK;
    ASSERT (SELECT a = 0 AND b = 127 AND c = -128 AND d = -1.20 AND scale(d) = 2
        FROM gql.request('RETURN -CAST(0 AS UINT8) AS a, -CAST(-127 AS INT8) AS b,
                          +CAST(-128 AS INT8) AS c, -CAST(1.20 AS DECIMAL(4,2)) AS d')
            t(a integer,b integer,c integer,d numeric));
    ASSERT (SELECT a = 7 AND b IS NULL FROM gql.request(
        'RETURN CASE WHEN TRUE THEN 7 ELSE -CAST(-128 AS INT8) END AS a,
                -CAST(-128 AS INT8) + CAST(NULL AS INT) AS b') t(a numeric,b numeric));
END $factor_bounds$;

-- The producer can transport a narrow domain in an int4, bigint or
-- numeric column. Check the site even in a replayed chain of operations.
DO $factor_inputs$
DECLARE
    item record;
    detail text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('CAST(-128 AS INT8)','-x','int'),
        ('CAST(-32768 AS INT16)','-(x)','int'),
        ('CAST(1 AS UINT8)','-(+x)','int'),
        ('CAST(1 AS UINT16)','-x','int'),
        ('CAST(1 AS UINT32)','-x','bigint'),
        ('CAST(1 AS UINT64)','-x','numeric'),
        ('CAST(1 AS UINT8)','-x*2','numeric'),
        ('CAST(-128 AS INT8)','-x + 1','numeric'),
        ('CAST(1 AS UINT32)','CASE WHEN TRUE THEN -x ELSE 0 END','numeric'),
        ('CAST(-128 AS INT8)','-x'||repeat('+1',90),'numeric'),
        ('CAST(-128 AS INT8)','-x'||repeat('*1',90),'numeric')
    ) t(val,op,carrier)
    LOOP
        BEGIN
            EXECUTE format('SELECT v FROM gql.request(%L) t(v %s)',
               'RETURN '||item.val||' AS a NEXT RETURN a AS x NEXT RETURN '||item.op||' AS v',
               item.carrier);
            RAISE EXCEPTION 'missed overflow for % in %',item.val,item.op;
        EXCEPTION WHEN SQLSTATE '22003' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - numeric value out of range';
        END;
        ROLLBACK;
    END LOOP;
    ASSERT (SELECT a=127 AND b=0 AND c=128 AND d=7 AND e IS NULL
        FROM gql.request('RETURN CAST(-127 AS INT8) AS x,CAST(0 AS UINT8) AS y,
                CAST(-128 AS INT8) AS z,CAST(NULL AS INT8) AS u
            NEXT RETURN -x AS a,-y AS b,-(z+0) AS c,CASE WHEN FALSE THEN -z ELSE 7 END AS d,-u AS e')
            t(a int,b int,c numeric,d numeric,e int));
END $factor_inputs$;

-- Mandatory profile. No explicit cast, closed schema, group or NEXT.
DO $factor_primary$
DECLARE
    q text;
    detail text;
BEGIN
    PERFORM gql.request('CREATE GRAPH factor_core ANY');
    PERFORM gql.request('SESSION SET GRAPH factor_core');
    PERFORM gql.request('INSERT (:N {k:-2147483648,u:-127,wide:-2147483649})');
    COMMIT;
    q := 'MATCH (n:N) RETURN -MIN(n.u)=127 AS a,+MAX(n.k)=-2147483648 AS b,
        -MAX(n.wide)=2147483649 AS c';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'];
    ASSERT (SELECT a AND b AND c FROM gql.request(q) t(a boolean,b boolean,c boolean));
    FOREACH q IN ARRAY ARRAY['-MIN(n.k)','-MAX(n.k)','1 + -n.k'||repeat('+1',90),
        '1 * -n.k'||repeat('*1',540)]
    LOOP
        q := 'MATCH (n:N) RETURN '||q||' AS v';
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'];
        BEGIN
            PERFORM FROM gql.request(q) t(v gql.property_scalar);
            RAISE EXCEPTION 'missed property overflow in %',q;
        EXCEPTION WHEN SQLSTATE '22003' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - numeric value out of range';
        END;
        ROLLBACK;
    END LOOP;
    ASSERT (SELECT a IS NULL AND b IS NULL FROM gql.request(
        'MATCH (n:N) RETURN -MIN(n.missing) AS a,-MIN(n.k)+NULL AS b')
        t(a gql.property_scalar,b gql.property_scalar));
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.request('DROP GRAPH factor_core');
END $factor_primary$;

-- §20.21 SR2 and GR3,5. MIN and MAX keep the primary's domain even
-- inside an expression. A dyadic operation introduces a separate domain.
DO $factor_extrema$
DECLARE
    item record;
    detail text;
BEGIN
    PERFORM gql.request('CREATE GRAPH factor_any ANY');
    PERFORM gql.request('SESSION SET GRAPH factor_any');
    PERFORM gql.request('INSERT (:N {k:-128,u:1,ok:-127})');
    COMMIT;
    FOR item IN SELECT * FROM (VALUES
        ('RETURN -MIN(CAST(-128 AS INT8)) AS v','int'),
        ('RETURN -MAX(CAST(1 AS UINT64)) AS v','numeric'),
        ('RETURN -MAX(CAST(1 AS UINT256)) AS v','numeric'),
        ('MATCH (n:N) RETURN -MIN(CAST(n.k AS INT8)) AS v','int'),
        ('MATCH (n:N) RETURN -MAX(CAST(n.u AS UINT8)) AS v','int'),
        ('MATCH (n:N) RETURN -MIN(CAST(n.k AS INT8)) AS v GROUP BY ()','int'),
        ('MATCH (n:N) RETURN -MIN(CAST(n.k AS INT8)) = 128 AS v','bool'),
        ('MATCH (n:N) RETURN -MIN(CAST(n.k AS INT8))'||repeat('+1',90)||' AS v','numeric'),
        ('MATCH (n:N) RETURN n AS m NEXT RETURN -CAST(m.k AS INT8) AS v','int'),
        ('MATCH (n:N) RETURN CAST(n.k AS INT8) AS x NEXT RETURN -MIN(x) AS v','int'),
        ('MATCH (n:N) RETURN MAX(CAST(n.u AS UINT8)) AS x NEXT RETURN -x AS v','int')
    ) t(q,carrier)
    LOOP
        BEGIN
            EXECUTE format('SELECT v FROM gql.request(%L) t(v %s)',item.q,item.carrier);
            RAISE EXCEPTION 'lost aggregate bounds in %',item.q;
        EXCEPTION WHEN SQLSTATE '22003' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - numeric value out of range',item.q;
        END;
        ROLLBACK;
    END LOOP;
    ASSERT (SELECT a=127 AND b=-128 AND c=128 AND d=7 FROM gql.request(
        'MATCH (n:N) RETURN -MIN(CAST(n.ok AS INT8)) AS a,+MAX(CAST(n.k AS INT8)) AS b,
          -MAX(CAST(n.k AS INT8)+0) AS c,-MAX(CAST(n.k AS INT8)+121) AS d')
        t(a int,b int,c numeric,d numeric));
    ASSERT (SELECT v IS NULL FROM gql.request(
        'MATCH (n:Absent) RETURN -MIN(CAST(n.k AS INT8)) AS v GROUP BY ()') t(v int));
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.request('DROP GRAPH factor_any');
END $factor_extrema$;

-- Optional GG02. A closed graph carries its integer widths separately
-- from JSONB. Long right-hand factors run in the deferred evaluator.
DO $closed_factors$
DECLARE
    expr text;
    detail text;
BEGIN
    PERFORM gql.request('CREATE GRAPH factor_closed {
        NODE TYPE N LABEL N { k INT8, u UINT8, wide INT64, ok INT8 } }');
    PERFORM gql.request('SESSION SET GRAPH factor_closed');
    PERFORM gql.request('INSERT (:N {k:-128,u:1,wide:-2147483648,ok:-127})');
    COMMIT;
    FOREACH expr IN ARRAY ARRAY['-n.k','-n.u','-(+n.k)','-n.k+0','-MIN(n.k)','-MAX(n.u)',
        '1 + -n.k'||repeat('+1',90),'1 * -n.k'||repeat('*1',540),
        '1 + -n.u'||repeat('+1',540),'CASE WHEN TRUE THEN -n.k ELSE 1 END',
        'n.k AS x NEXT RETURN x AS y NEXT RETURN -y',
        'n AS m NEXT RETURN -m.k','n AS m NEXT RETURN m.k AS x NEXT RETURN -x',
        '+n.k AS x NEXT RETURN -x','MIN(n.k) AS x NEXT RETURN -x']
    LOOP
        BEGIN
            PERFORM FROM gql.request('MATCH (n:N) RETURN '||expr||' AS v') t(v numeric);
            RAISE EXCEPTION 'missed closed domain overflow in %',expr;
        EXCEPTION WHEN SQLSTATE '22003' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - numeric value out of range',expr;
        END;
        ROLLBACK;
    END LOOP;
    BEGIN
        PERFORM FROM gql.request('MATCH (n:N) WHERE -n.k=128 RETURN 1 AS v') t(v numeric);
        RAISE EXCEPTION 'missed closed property overflow in predicate';
    EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
    END;
    ROLLBACK;
    ASSERT (SELECT a=127 AND b=2147483648 AND c=128 AND d=128 AND e=-1 AND f IS NULL
        FROM gql.request('MATCH (n:N) RETURN -n.ok AS a,-n.wide AS b,-(n.k+0) AS c,
            -CAST(n.k AS INT16) AS d,-CAST(n.u AS INT16) AS e,-n.k + CAST(NULL AS INT8) AS f')
            t(a numeric,b numeric,c numeric,d int,e int,f numeric));
    ASSERT (SELECT v=2147484189 FROM gql.request(
        'MATCH (n:N) RETURN 1 + -n.wide'||repeat('+1',540)||' AS v') t(v numeric));
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.request('DROP GRAPH factor_closed');
END $closed_factors$;

-- §20.21. Approximate properties of an open graph retain their numeric
-- domain through an extremum, a unary sign and conditional evaluation.
DO $float_primary$
DECLARE
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH float_core ANY');
    PERFORM gql.request('SESSION SET GRAPH float_core');
    PERFORM gql.request('INSERT (:N {a:0.1e0,b:TRUE})');
    q := 'MATCH (n:N) RETURN -MIN(n.a) = -0.1e0 AS a,+MAX(n.a) = 0.1e0 AS b';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'];
    ASSERT (SELECT a AND b FROM gql.request(q) t(a boolean,b boolean));
    q := 'MATCH (n:N) RETURN (CASE WHEN n.b THEN -n.a ELSE n.a/0 END) = -0.1e0 AS c';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'];
    ASSERT (SELECT c FROM gql.request(q) t(c boolean));
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.request('DROP GRAPH float_core');
END $float_primary$;

-- Optional GG02. JSONB carrier values must not turn a chain of binary64
-- additions into exact base-ten arithmetic. Cover both compiled evaluators.
DO $float_factors$
DECLARE
    q text;
    f float8 := 0.1::real::float8;
    length int;
BEGIN
    PERFORM gql.request('CREATE GRAPH float_site {
        NODE TYPE N LABEL N { a FLOAT32, b FLOAT64, c INT8 } }');
    PERFORM gql.request('SESSION SET GRAPH float_site');
    PERFORM gql.request('INSERT (:N {a:0.1,b:0.1,c:1})');
    FOREACH length IN ARRAY ARRAY[0,90,540]
    LOOP
        q := 'MATCH (n:N) RETURN n.b+n.b+n.b'||repeat('+0',length)||' AS v';
        ASSERT (SELECT v=0.30000000000000004::float8 FROM gql.request(q) t(v float8)),q;
    END LOOP;
    FOREACH q IN ARRAY ARRAY['-n.a','-MIN(n.a)','-MAX(n.a)',
        'n.a AS x NEXT RETURN -x','n.a AS x NEXT RETURN -MIN(x)',
        'n.a AS x NEXT RETURN x AS y NEXT RETURN -MAX(y)',
        'CASE WHEN n.c=1 THEN -n.a ELSE n.b/0 END',
        'CASE WHEN n.c=1 THEN -n.a ELSE n.c END']
    LOOP
        ASSERT (SELECT v=-f FROM gql.request('MATCH (n:N) RETURN '||q||' AS v') t(v float8)),q;
    END LOOP;
    ASSERT (SELECT x=f AND y=f AND z=1 AND w=1 FROM gql.request(
        'MATCH (n:N) RETURN MIN(CASE WHEN n.c=1 THEN n.a ELSE n.b END) AS x,
        MAX(COALESCE(n.a,n.b)) AS y,SUM(n.c) AS z,AVG(n.c) AS w GROUP BY ()')
        t(x float8,y float8,z numeric,w numeric));
    -- Keep previous SQL carriers available without changing evaluation.
    ASSERT (SELECT x=0.30000000000000004 AND y='0.1'::jsonb FROM gql.request(
        'MATCH (n:N) RETURN n.b+n.b+n.b AS x, MIN(n.b) AS y GROUP BY n.b')
        t(x numeric,y jsonb));
    ASSERT (SELECT v::float8=-f FROM gql.request(
        'MATCH (n:N) RETURN MIN(n.a) AS x NEXT RETURN -x AS v') t(v numeric));
    ASSERT (SELECT v::float8=-f FROM gql.request(
        'MATCH (n:N) RETURN CASE WHEN TRUE THEN -n.a ELSE -n.b END AS v') t(v jsonb));
    PERFORM gql.request('SESSION SET GRAPH bag');
    ASSERT (SELECT v::float8=-f FROM gql.request(
        'SELECT DISTINCT -n.a AS v FROM float_site MATCH (n:N) ORDER BY v DESC LIMIT 1')
        t(v numeric));
    ASSERT (SELECT v='0.1'::jsonb FROM gql.request(
        'SELECT MIN(n.b) AS v FROM float_site MATCH (n:N)') t(v jsonb));
    PERFORM gql.request('DROP GRAPH float_site');
END $float_factors$;

-- §14.11 SR4, GR4 and §22.12. The grouping operands of RETURN are
-- the projected fields. The DISTINCT inside an aggregate is separate.
-- Commit the shared fixture before testing failing requests.
DO $distinct_fields_setup$
BEGIN
    PERFORM gql.request('CREATE GRAPH distinct_rows ANY');
    PERFORM gql.request('SESSION SET GRAPH distinct_rows');
    PERFORM gql.request('INSERT (:D {k:1,x:1}),(:D {k:2,x:1.00}),(:D {k:3,x:1e0})');
    PERFORM gql.request('INSERT (:D {k:4,x:NULL}),(:D {k:5}),(:D {k:6,x:2})');
    PERFORM gql.request('INSERT (:M {k:1,x:TRUE}),(:M {k:2,x:1}),(:M {k:3,x:''abc''})');
END $distinct_fields_setup$;

DO $distinct_fields$
DECLARE
    q text;
    suffix text;
    detail text;
BEGIN
    FOREACH suffix IN ARRAY ARRAY['n.x AS v','ALL n.x AS v']
    LOOP
        q := 'MATCH (n:D) RETURN '||suffix;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'],q;
        ASSERT (SELECT count(*)=6 AND count(v)=4 FROM gql.request(q) t(v gql.property_scalar)),q;
    END LOOP;
    FOREACH suffix IN ARRAY ARRAY['n.x','CASE WHEN TRUE THEN n.x ELSE NULL END',
        'MIN(DISTINCT n.x)','MAX(ALL n.x)']
    LOOP
        q := 'MATCH (n:D) RETURN DISTINCT '||suffix||' AS v';
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'],q;
        ASSERT (SELECT count(*)=3 AND count(v)=2 FROM gql.request(q) t(v gql.property_scalar)),q;
        q := 'MATCH (n:M) RETURN DISTINCT n.k AS k,'||suffix||' AS v';
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'],q;
        BEGIN
            PERFORM FROM gql.request(q) t(k gql.property_scalar,v gql.property_scalar);
            RAISE EXCEPTION 'unique leading field hid incomparable values in %',q;
        EXCEPTION WHEN SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - values not comparable',q;
        END;
        ROLLBACK;
    END LOOP;
    q := 'MATCH (n:D) RETURN DISTINCT n.k AS k,n.x AS v';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'],q;
    ASSERT (SELECT count(*)=6 AND count(v)=4 FROM gql.request(q) t(k gql.property_scalar,v gql.property_scalar));
    q := 'MATCH (n:D) RETURN DISTINCT COUNT(DISTINCT n.x) AS c';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'],q;
    ASSERT (SELECT array_agg(c ORDER BY c)=ARRAY[0,1]::bigint[] FROM gql.request(q) t(c bigint));
    q := 'MATCH (n:M) RETURN ALL COUNT(DISTINCT n.x) AS c';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'],q;
    ASSERT (SELECT count(*)=3 AND bool_and(c=1) FROM gql.request(q) t(c bigint));
END $distinct_fields$;

-- §§14.11 GR3–4, 22.11 GR2d and 22.12 GR2. Numerically equal rows
-- have complementary exact/FLOAT tags. Keep one complete input row,
-- not independently chosen field representatives, in either column order.
DO $distinct_whole_rows$
DECLARE
    expected text[];
    observed text[];
    expected_all text[];
    swapped boolean;
    adjacent int;
    quantifier text;
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH distinct_whole_rows ANY');
    PERFORM gql.request('SESSION SET GRAPH distinct_whole_rows');
    PERFORM gql.request('INSERT (:N {x:9007199254740992,y:1e0}),(:N {x:9007199254740992e0,y:1})');
    -- SQL scalar packers form an independent, tag-preserving oracle.
    SELECT array_agg(encode(gql.property_scalar_send(x),'hex')||':'||
                     encode(gql.property_scalar_send(y),'hex') ORDER BY i)
    INTO expected FROM (VALUES
        (1,gql.pack_exact_scalar(9007199254740992),gql.pack_property_scalar(1::float8)),
        (2,gql.pack_property_scalar(9007199254740992::float8),gql.pack_exact_scalar(1)),
        (3,gql.pack_exact_scalar(9007199254740993),gql.pack_property_scalar(1::float8))
    ) AS fixed(i,x,y);
    FOR adjacent IN 0..1 LOOP
        IF adjacent=1 THEN
            PERFORM gql.request('INSERT (:N {x:9007199254740993,y:1e0})');
        END IF;
        SELECT array_agg(v ORDER BY v) INTO expected_all
        FROM unnest(expected[1:2+adjacent]) AS fixed(v);
        FOREACH swapped IN ARRAY ARRAY[false,true] LOOP
            FOREACH quantifier IN ARRAY ARRAY['ALL','DISTINCT'] LOOP
                q := format('MATCH (n:N) RETURN %s n.%s AS a,n.%s AS b',quantifier,
                            CASE WHEN swapped THEN 'y' ELSE 'x' END,
                            CASE WHEN swapped THEN 'x' ELSE 'y' END);
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'],q;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'distinct_whole_rows') ORDER BY character_position,feature_id)=ARRAY['GA04@1'],q;
                SELECT array_agg(k ORDER BY k) INTO observed FROM (
                    SELECT encode(gql.property_scalar_send(CASE WHEN swapped THEN b ELSE a END),'hex')||':'||
                           encode(gql.property_scalar_send(CASE WHEN swapped THEN a ELSE b END),'hex') AS k
                    FROM gql.request(q) AS t(a gql.property_scalar,b gql.property_scalar)
                ) AS normalized;
                IF quantifier='ALL' THEN
                    ASSERT observed=expected_all,q;
                ELSE
                    ASSERT cardinality(observed)=1+adjacent AND
                           (SELECT count(*)=1 FROM unnest(observed) AS representatives(k)
                            WHERE k=ANY(expected[1:2])) AND
                           (adjacent=0 OR expected[3]=ANY(observed)),q;
                END IF;
            END LOOP;
        END LOOP;
    END LOOP;
    q := 'MATCH (n:Missing) RETURN DISTINCT n.x AS a,n.y AS b';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'],q;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'distinct_whole_rows') ORDER BY character_position,feature_id)=ARRAY['GA04@1'],q;
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) AS t(a gql.property_scalar,b gql.property_scalar)),q;
    PERFORM gql.request('SESSION SET GRAPH distinct_rows');
    PERFORM gql.request('DROP GRAPH distinct_whole_rows');
END $distinct_whole_rows$;

CREATE TEMP TABLE before_edges AS SELECT id FROM bag.edges;
CREATE TEMP TABLE before_nodes AS SELECT id FROM bag.nodes;
-- An anonymous MATCH has the same empty heading as the unit input.
-- Each occurrence produces the same three values, including a typed
-- NULL in the middle. An empty input contributes no representative.
DO $distinct_anonymous_rows$
DECLARE
    q text;
    src record;
    quantifier text;
    n int;
BEGIN
    FOR src IN SELECT * FROM (VALUES
        ('MATCH (:D) ',6),('MATCH (:Absent) ',0),('OPTIONAL MATCH (:Absent) ',1)
    ) AS inputs(prefix,nrows) LOOP
        FOREACH quantifier IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
            n := CASE WHEN quantifier='DISTINCT ' THEN least(src.nrows,1) ELSE src.nrows END;
            q := src.prefix||'RETURN '||quantifier||'CASE WHEN TRUE THEN NULL ELSE FALSE END AS b';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'distinct_rows')),q;
            ASSERT (SELECT count(*)=n AND count(b)=0 FROM gql.request(q) t(b boolean)),q;
            q := src.prefix||'RETURN '||quantifier||
                 'COALESCE(NULL,1) AS z,CASE WHEN TRUE THEN NULL ELSE FALSE END AS b,'||
                 'CASE WHEN FALSE THEN "a" ELSE "b" END AS a';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'distinct_rows')),q;
            ASSERT (SELECT count(*)=n AND count(*) FILTER
                          (WHERE z=1 AND b IS NULL AND a='b')=n
                    FROM gql.request(q) t(z numeric,b boolean,a text)),q;
            q := 'RETURN EXISTS { '||q||' } AS hit';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'distinct_rows')),q;
            ASSERT (SELECT hit=(n>0) FROM gql.request(q) t(hit boolean)),q;
        END LOOP;
    END LOOP;
END $distinct_anonymous_rows$;

-- §§14.11 GR 4 and 22.12 GR 2. Compare all three fields before
-- discarding a row. A retained row must have occurred as a whole.
DO $distinct_dynamic_rows$
DECLARE
    -- Use PostgreSQL's wire and UTF-8 functions independently of the
    -- extension's comparison operators. 0x13 is FLOAT64, 0x15 is exact.
    f constant text := '13'||encode(float8send(1::float8),'hex');
    d constant text := '15'||encode(convert_to('1.00','UTF8'),'hex');
    i constant text := '15'||encode(convert_to('1','UTF8'),'hex');
    j constant text := '15'||encode(convert_to('2','UTF8'),'hex');
    variants constant text[] := ARRAY[f||':'||d||':'||i,i||':'||f||':'||d,d||':'||i||':'||f];
    fixed constant text[] := ARRAY['-:'||i||':'||f,f||':-:'||i,i||':'||i||':-',i||':'||i||':'||j,'-:-:-'];
    expected text[];
    observed text[];
    term text;
    cols text[];
    perm int[];
    items text;
    quantifier text;
    q text;
    nested text;
    cut int;
    n int;
    detail text;
BEGIN
    PERFORM gql.request('INSERT (:Triples {x:1e0,y:1.00,z:1}),(:Triples {y:1,z:1e0}),(:Triples)');
    PERFORM gql.request('INSERT (:Triples {u:1,v:1e0,w:1.00}),(:Triples {u:1e0,w:1}),(:Triples {x:1,v:1,z:2})');
    PERFORM gql.request('INSERT (:Triples {u:1.00,y:1,w:1e0}),
                                (:Triples {x:1,y:1}),(:Triples)');
    PERFORM gql.request('INSERT (:BadTriple {x:1,y:1,z:4}),(:BadTriple {x:2,z:3}),
                                (:BadTriple {u:3,v:TRUE,w:2}),(:BadTriple {x:4,v:"s",w:1})');
    COMMIT;
    SELECT array_agg(v ORDER BY v) INTO expected
    FROM unnest(variants||fixed||ARRAY['-:-:-']) AS t(v);
    -- Direct named MATCH and positive OFFSET are optional controls.
    -- Each IV011 pair requires GV65 at the original choice position.
    -- OFFSET (GQ12) preserves all three property domains inside EXISTS.
    FOREACH term IN ARRAY ARRAY['COALESCE(n.x,n.u)','CASE WHEN n.x IS NULL THEN n.u ELSE n.x END'] LOOP
        cols := ARRAY[term,translate(term,'xu','yv'),translate(term,'xu','zw')];
        FOREACH perm SLICE 1 IN ARRAY ARRAY[[1,2,3],[2,1,3],[3,2,1],[1,3,2],[2,3,1],[3,1,2]] LOOP
            items := cols[perm[1]]||' AS a,'||cols[perm[2]]||' AS b,'||cols[perm[3]]||' AS c';
            FOREACH quantifier IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
                q := 'MATCH (n:Triples) RETURN '||quantifier||items;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'distinct_rows')
                             ORDER BY character_position)=ARRAY['GA04@1','GV65@'||strpos(q,cols[perm[1]]),
                                 'GV65@'||strpos(q,cols[perm[2]]),'GV65@'||strpos(q,cols[perm[3]])],q;
                SELECT array_agg(raw ORDER BY raw) INTO observed FROM (
                    SELECT array_to_string(ARRAY[r[array_position(perm,1)],r[array_position(perm,2)],
                                                  r[array_position(perm,3)]],':','-') AS raw FROM (
                        SELECT ARRAY[encode(gql.property_scalar_send(a),'hex'),
                                     encode(gql.property_scalar_send(b),'hex'),
                                     encode(gql.property_scalar_send(c),'hex')] AS r
                        FROM gql.request(q) t(a gql.property_scalar,b gql.property_scalar,c gql.property_scalar)
                    ) sent
                ) normalized;
                IF quantifier='DISTINCT ' THEN
                    n := 6;
                    ASSERT cardinality(observed)=n AND fixed <@ observed AND observed && variants,q;
                ELSE
                    n := 9;
                    ASSERT observed=expected,q;
                END IF;
                FOREACH cut IN ARRAY ARRAY[0,n-1,n] LOOP
                    nested := 'RETURN EXISTS { '||q||CASE WHEN cut=0 THEN '' ELSE ' OFFSET '||cut END||' } AS hit';
                    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(nested)
                                 ORDER BY character_position)=
                           ARRAY['GA04@'||strpos(nested,'MATCH (n:Triples)')] ||
                           CASE WHEN cut=0 THEN ARRAY[]::text[] ELSE ARRAY['GQ12@'||strpos(nested,'OFFSET')] END,nested;
                    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(nested,'distinct_rows')
                                 ORDER BY character_position)=
                           ARRAY['GA04@'||strpos(nested,'MATCH (n:Triples)'),
                                 'GV65@'||strpos(nested,cols[perm[1]]),'GV65@'||strpos(nested,cols[perm[2]]),
                                 'GV65@'||strpos(nested,cols[perm[3]])] ||
                           CASE WHEN cut=0 THEN ARRAY[]::text[] ELSE ARRAY['GQ12@'||strpos(nested,'OFFSET')] END,nested;
                    ASSERT (SELECT hit=(cut<n) FROM gql.request(nested) t(hit boolean)),nested;
                END LOOP;
            END LOOP;
            -- A unique leading column does not excuse an incompatible
            -- later column. NULL is between the material domains.
            q := 'MATCH (n:BadTriple) RETURN DISTINCT '||items;
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'distinct_rows')
                         ORDER BY character_position)=ARRAY['GA04@1','GV65@'||strpos(q,cols[perm[1]]),
                             'GV65@'||strpos(q,cols[perm[2]]),'GV65@'||strpos(q,cols[perm[3]])],q;
            nested := 'RETURN EXISTS { '||q||' } AS hit';
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(nested))=
                ARRAY['GA04@'||strpos(nested,'MATCH (n:BadTriple)')],nested;
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(nested,'distinct_rows')
                         ORDER BY character_position)=ARRAY['GA04@'||strpos(nested,'MATCH (n:BadTriple)'),
                             'GV65@'||strpos(nested,cols[perm[1]]),
                             'GV65@'||strpos(nested,cols[perm[2]]),'GV65@'||strpos(nested,cols[perm[3]])],nested;
            BEGIN
                PERFORM FROM gql.request(q) t(a gql.property_scalar,b gql.property_scalar,c gql.property_scalar);
                RAISE EXCEPTION 'missing 22G04 in %',q;
            EXCEPTION WHEN SQLSTATE '22G04' THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                ASSERT detail='Status: error: data exception - values not comparable',q;
            END;
            ROLLBACK;
            BEGIN
                PERFORM FROM gql.request(nested) t(hit boolean);
                RAISE EXCEPTION 'missing 22G04 in %',nested;
            EXCEPTION WHEN SQLSTATE '22G04' THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                ASSERT detail='Status: error: data exception - values not comparable',nested;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
END $distinct_dynamic_rows$;

-- §14.11 GR4. Each path occurs twice, via the anonymous node.
-- Two targets have equivalent properties but distinct identities.
DO $distinct_reference_rows$
DECLARE
    src text;
    quantifier text;
    q text;
    child text;
    form record;
    rows_expected int;
    err text;
BEGIN
    PERFORM gql.request('INSERT (:RepeatRow),(:RepeatRow)');
    PERFORM gql.request('INSERT (h:Owner)-[:Link]->(:Good {x:1}), (h)-[:Link]->(:Good {x:2}),
                                (h)-[:Link]->(:Good {y:1e0}), (h)-[:Link]->(:Good)');
    PERFORM gql.request('INSERT (h:Owner)-[:Link]->(:Bad {x:1}), (h)-[:Link]->(:Bad),
                                (h)-[:Link]->(:Bad {y:TRUE})');
    COMMIT;
    src := 'MATCH (h:Owner)-[e:Link]->(n:Good),(:RepeatRow) RETURN ';
    FOREACH quantifier IN ARRAY ARRAY['','ALL ','DISTINCT '] LOOP
        rows_expected := CASE WHEN quantifier='DISTINCT ' THEN 4 ELSE 8 END;
        q := src||quantifier||'*';
        ASSERT (SELECT count(*)=rows_expected AND count(DISTINCT (e).id)=4
                       AND count(DISTINCT (h).id)=1 AND count(DISTINCT (n).id)=4
                FROM gql.request(q) t(e gql.typed_edge_value,h gql.typed_node_value,n gql.typed_node_value)),q;
        q := src||quantifier||'h AS owner,COALESCE(n.x,n.y) AS v';
        ASSERT (SELECT count(*)=CASE WHEN quantifier='DISTINCT ' THEN 3 ELSE 8 END
                       AND count(DISTINCT (owner).id)=1 AND count(*) FILTER (WHERE v IS NULL)=rows_expected/4
                FROM gql.request(q) t(owner gql.typed_node_value,v gql.property_scalar)),q;
        q := src||quantifier||'COALESCE(n.x,n.y) AS v,COALESCE(n,h) AS target';
        ASSERT (SELECT count(*)=rows_expected AND count(DISTINCT (target).id)=4
                       AND count(*) FILTER (WHERE v IS NULL)=rows_expected/4
                FROM gql.request(q) t(v gql.property_scalar,target gql.typed_node_value)),q;
        q := src||quantifier||'CASE WHEN n.x IS NULL THEN NULL ELSE e END AS ref,COALESCE(n.x,n.y) AS v';
        ASSERT (SELECT count(*)=rows_expected AND count(DISTINCT (ref).id)=2
                       AND count(*) FILTER (WHERE (ref).id IS NULL)=rows_expected/2
                FROM gql.request(q) t(ref gql.typed_edge_value,v gql.property_scalar)),q;
    END LOOP;
    -- A unique image key never makes the other column comparable.
    FOR form IN SELECT * FROM (VALUES
        ('n AS ref,COALESCE(n.x,n.y) AS v','ref gql.typed_node_value,v gql.property_scalar'),
        ('COALESCE(n.x,n.y) AS v,n AS ref','v gql.property_scalar,ref gql.typed_node_value'),
        ('e AS ref,COALESCE(n.x,n.y) AS v','ref gql.typed_edge_value,v gql.property_scalar'),
        ('COALESCE(n.x,n.y) AS v,e AS ref','v gql.property_scalar,ref gql.typed_edge_value')
    ) AS cols(items,layout) LOOP
        q := replace(src,'n:Good','n:Bad')||'DISTINCT '||form.items;
        child := 'RETURN EXISTS { '||q||' } AS hit';
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(child))=
            ARRAY['GA04@'||strpos(child,'MATCH (h:Owner)')],child;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(child,'distinct_rows')
                     ORDER BY character_position)=
            ARRAY['GA04@'||strpos(child,'MATCH (h:Owner)'),'GV65@'||strpos(child,'COALESCE')],child;
        BEGIN
            EXECUTE 'SELECT * FROM gql.request($1) t('||form.layout||')' USING q;
            RAISE EXCEPTION 'missed field comparison in %',q;
        EXCEPTION WHEN SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS err=PG_EXCEPTION_DETAIL;
            ASSERT err='Status: error: data exception - values not comparable',q;
        END;
        ROLLBACK;
        BEGIN
            PERFORM FROM gql.request(child) t(hit boolean);
            RAISE EXCEPTION 'missed field comparison in %',child;
        EXCEPTION WHEN SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS err=PG_EXCEPTION_DETAIL;
            ASSERT err='Status: error: data exception - values not comparable',child;
        END;
        ROLLBACK;
    END LOOP;
END $distinct_reference_rows$;
DELETE FROM bag.edges WHERE id NOT IN (SELECT id FROM pg_temp.before_edges);
DROP TABLE pg_temp.before_edges;
DELETE FROM bag.nodes WHERE id NOT IN (SELECT id FROM pg_temp.before_nodes);
DROP TABLE pg_temp.before_nodes;

-- §22.12 GR2 f. The SQL btree order covers all tags but a GQL
-- DISTINCT cannot silently rank incompatible dynamic values.
DO $distinct_domains$
DECLARE
    q text;
    term text;
    detail text;
    caught int := 0;
BEGIN
    FOREACH term IN ARRAY ARRAY[
        'n.x','CASE WHEN TRUE THEN n.x ELSE NULL END','COALESCE(n.x,NULL)',
        'MIN(n.x)','MAX(n.x)','MIN(DISTINCT n.x)',
        'CASE '||repeat('WHEN FALSE THEN NULL ',520)||'ELSE n.x END'
    ] LOOP
        FOREACH q IN ARRAY ARRAY[
            'MATCH (n:M) RETURN DISTINCT '||term||' AS v',
            'MATCH (n:M) RETURN DISTINCT '||term||' AS v ORDER BY v',
            'MATCH (n:M) RETURN DISTINCT '||term||' AS v LIMIT 1',
            'MATCH (n:M) RETURN DISTINCT '||term||' AS v LIMIT 0',
            'RETURN EXISTS { MATCH (n:M) RETURN DISTINCT '||term||' AS v } AS hit'
        ] LOOP
            BEGIN
                IF q LIKE 'RETURN EXISTS%' THEN
                    PERFORM FROM gql.request(q) AS t(hit boolean);
                ELSE
                    PERFORM FROM gql.request(q) AS t(v gql.property_scalar);
                END IF;
                RAISE EXCEPTION 'missed 22G04 %',left(q,83);
            EXCEPTION WHEN SQLSTATE '22G04' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT detail = 'Status: error: data exception - values not comparable',q;
                caught := caught+1;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
    ASSERT caught = 35, caught::text;
END $distinct_domains$;

-- §22.12. Unknown equality of two structured values is distinct
-- from equality of keys used for duplicate elimination.
DO $distinct_containers$
DECLARE
    term text;
    q text;
    detail text;
    x jsonb;
    y jsonb;
    z jsonb;
    xy int;
    yx int;
    n int;
    terms jsonb[] := ARRAY['{"x":1}'::jsonb,'{"x":2}','{"x":1.0}','{"x":null}'];
BEGIN
    FOREACH term IN ARRAY ARRAY['{x:n.x}', '[n.x]', '{x:[n.x]}','[{x:n.x}]'] LOOP
        q := 'MATCH (n:M) RETURN DISTINCT '||term||' AS v';
        BEGIN
            PERFORM FROM gql.request(q) t(v jsonb);
            RAISE EXCEPTION 'no 22G04 %',q;
        EXCEPTION WHEN SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - values not comparable',q;
        END;
        ROLLBACK;
        q := 'MATCH (n:M) RETURN DISTINCT n.k AS k, '||term||' AS v';
        BEGIN
            PERFORM FROM gql.request(q) t(k gql.property_scalar,v jsonb);
            RAISE EXCEPTION 'missed 22G04 %',q;
        EXCEPTION WHEN SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - values not comparable',q;
        END;
        ROLLBACK;
        q := 'MATCH (n:D) RETURN DISTINCT '||term||' AS v';
        SELECT count(*) INTO n FROM gql.request(q) AS t(v jsonb);
        ASSERT n=3, q||' produced '||n;
        q := 'MATCH (n:D) RETURN DISTINCT n.k AS k, '||term||' AS v';
        ASSERT (SELECT count(*)=6 FROM gql.request(q) t(k gql.property_scalar,v jsonb)),q;
    END LOOP;
    FOREACH x IN ARRAY terms LOOP
        FOREACH y IN ARRAY terms LOOP
            xy := gql._request_sort_scalars(x,y);
            yx := gql._request_sort_scalars(y,x);
            ASSERT sign(xy) = -sign(yx), format('%s vs %s gave %s and %s',x,y,xy,yx);
            ASSERT (xy=0) = (x=y);
            FOREACH z IN ARRAY terms LOOP
                IF xy <= 0 AND gql._request_sort_scalars(y,z) <= 0 THEN
                    ASSERT gql._request_sort_scalars(x,z) <= 0;
                END IF;
            END LOOP;
        END LOOP;
    END LOOP;
END $distinct_containers$;

-- §22.12 GR2. A materialized constructor can be represented by a
-- property_scalar[] between stages, including when NEXT discards it.
DO $distinct_frames$
DECLARE
    term text;
    prefix text;
    suffix text;
    q text;
    detail text;
    seen int := 0;
BEGIN
    FOREACH term IN ARRAY ARRAY['{x:n.x}','[n.x]','{x:[n.x]}','[{x:n.x}]',
                                '{k:n.k,x:n.x}','{k:n.k,x:[n.x]}'] LOOP
        FOREACH prefix IN ARRAY ARRAY['','n.k AS k, '] LOOP
            FOREACH suffix IN ARRAY ARRAY['',' NEXT RETURN 1 AS hit',
                                          ' NEXT RETURN v',' NEXT RETURN v IS NULL AS hit'] LOOP
                q := 'MATCH (n:M) RETURN DISTINCT '||prefix||term||' AS v'||suffix;
                BEGIN
                    IF suffix LIKE '%RETURN 1%' THEN
                        PERFORM FROM gql.request(q) t(hit numeric);
                    ELSIF suffix LIKE '%IS NULL%' THEN
                        PERFORM FROM gql.request(q) t(hit boolean);
                    ELSIF prefix='' OR suffix<>'' THEN
                        PERFORM FROM gql.request(q) t(v jsonb);
                    ELSE
                        PERFORM FROM gql.request(q) t(k gql.property_scalar,v jsonb);
                    END IF;
                    RAISE EXCEPTION 'missed 22G04 %',q;
                EXCEPTION WHEN SQLSTATE '22G04' THEN
                    GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                    ASSERT detail='Status: error: data exception - values not comparable',q;
                    seen := seen+1;
                END;
                ROLLBACK;
            END LOOP;
            q := 'MATCH (n:D) RETURN DISTINCT '||prefix||term||' AS v NEXT RETURN v';
            ASSERT (SELECT count(*)=CASE WHEN prefix='' AND term NOT LIKE '%n.k%' THEN 3 ELSE 6 END
                    FROM gql.request(q) t(v jsonb)),q;
        END LOOP;
    END LOOP;
    ASSERT seen=48;
END $distinct_frames$;


-- §§14.11 GR 3–4, 22.15. Compare the complete row after both
-- aggregates have visited both the absent and explicit NULL values.
SET client_min_messages = warning;
\set VERBOSITY sqlstate
\echo two nulls in each of two projected aggregates
DO $return_distinct_keys$
DECLARE
    q text;
BEGIN
    q := 'MATCH (n:D) RETURN DISTINCT n.x AS raw,MIN(n.x) AS lo,COUNT(n.x) AS c ORDER BY raw';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'],q;
    ASSERT (SELECT count(*)=3 AND count(raw)=2 AND count(lo)=2
                   AND count(*) FILTER (WHERE raw IS NULL AND lo IS NULL AND c=0)=1
                   AND count(*) FILTER (WHERE c=1 AND
                       gql.property_scalar_send(raw)=gql.property_scalar_send(lo))=2
            FROM gql.request(q) t(raw gql.property_scalar,lo gql.property_scalar,c bigint));
END $return_distinct_keys$;
\set VERBOSITY default
SET client_min_messages = error;

-- GQ20 and explicit grouping. YIELD consumes the deduplicated records
-- but does not itself remove duplicates after narrowing a record.
BEGIN;
DO $distinct_aliases$
DECLARE
    q text;
    r record;
BEGIN
    q := 'MATCH (n:D) RETURN DISTINCT n.k AS k,n.x AS v NEXT YIELD v AS x RETURN ';
    ASSERT (SELECT count(*)=6 AND count(x)=4 FROM gql.request(q||'ALL x') t(x gql.property_scalar));
    ASSERT (SELECT count(*)=3 AND count(x)=2 FROM gql.request(q||'DISTINCT x') t(x gql.property_scalar));
    SELECT * INTO STRICT r FROM gql.request(q||
        'COUNT(*) AS a,COUNT(x) AS b,COUNT(DISTINCT x) AS c GROUP BY ()') t(a bigint,b bigint,c bigint);
    ASSERT r.a=6 AND r.b=4 AND r.c=2;
    ASSERT (SELECT count(*)=3 AND count(x)=2 FROM gql.request(
        'MATCH (n:D) RETURN n.x AS y NEXT RETURN DISTINCT y AS x') t(x gql.property_scalar));
    ASSERT (SELECT count(*)=6 AND count(x)=4 FROM gql.request(
        'MATCH (n:D) RETURN ALL n.x AS y NEXT RETURN y AS x') t(x gql.property_scalar));
    ASSERT (SELECT count(*)=3 AND count(x)=2 FROM gql.request(
        'MATCH (n:D) RETURN DISTINCT n.x AS y NEXT RETURN ALL y AS x') t(x gql.property_scalar));
    BEGIN
        PERFORM FROM gql.request('MATCH (n:M) RETURN n.x AS x NEXT RETURN COUNT(DISTINCT x) AS c GROUP BY ()')
            t(c bigint);
        RAISE EXCEPTION 'COUNT(DISTINCT) accepted incomparable values in one group';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
END $distinct_aliases$;
ROLLBACK;

-- An identity key includes the owner when a column spans graphs.
-- COUNT has an integer result even when its operand is an element image.
DO $distinct_owners$
DECLARE
    kind text;
    q text;
    r record;
BEGIN
    PERFORM gql.request('CREATE GRAPH distinct_other ANY');
    PERFORM gql.request('USE distinct_other INSERT (:D {k:1,x:1})');
    q := 'USE distinct_rows MATCH (n:D) WHERE n.k=1 RETURN n AS v UNION ALL
        USE distinct_other MATCH (m:D) RETURN m AS v NEXT RETURN ';
    FOREACH kind IN ARRAY ARRAY['DISTINCT v','DISTINCT v ORDER BY v','DISTINCT MIN(v) AS y',
        'v AS x NEXT RETURN DISTINCT x','MAX(v) AS y NEXT RETURN DISTINCT y']
    LOOP
        ASSERT (SELECT count(*)=2 AND count(DISTINCT (x).id)=1 AND
            array_agg((x).graph ORDER BY (x).graph)=ARRAY['distinct_other','distinct_rows'] AND
            bool_and((x).labels=ARRAY['D'] AND (x).properties IS NOT NULL)
            FROM gql.request(q||kind) t(x gql.typed_node_value)),kind;
    END LOOP;
    ASSERT (SELECT count(*)=2 AND bool_and(c=1) FROM gql.request(q||
        'v,COUNT(*) AS c GROUP BY v') t(x gql.typed_node_value,c bigint));
    ASSERT (SELECT count(*)=2 AND bool_and(c=1) FROM gql.request(q||
        'DISTINCT v,COUNT(v) AS c') t(x gql.typed_node_value,c bigint));
    SELECT * INTO STRICT r FROM gql.request(q||
        'COUNT(v) AS a,COUNT(DISTINCT v) AS b GROUP BY ()') t(a bigint,b bigint);
    ASSERT r.a=2 AND r.b=2;
    SELECT * INTO STRICT r FROM gql.request(q||
        'DISTINCT COUNT(v) AS a,COUNT(DISTINCT v) AS b') t(a bigint,b bigint);
    ASSERT r.a=1 AND r.b=1;
    q := replace(q,'USE distinct_other MATCH (m:D)','USE distinct_rows MATCH (m:D) WHERE m.k=1');
    SELECT * INTO STRICT r FROM gql.request(q||
        'COUNT(v) AS a,COUNT(DISTINCT v) AS b GROUP BY ()') t(a bigint,b bigint);
    ASSERT r.a=2 AND r.b=1;
    ASSERT (SELECT count(*)=1 FROM gql.request(q||'DISTINCT v') t(x gql.typed_node_value));
    q := 'USE distinct_rows OPTIONAL MATCH (n:Absent) RETURN n AS v UNION ALL
        USE distinct_other OPTIONAL MATCH (m:Absent) RETURN m AS v NEXT RETURN ';
    ASSERT (SELECT count(*)=1 AND count(x)=0 FROM gql.request(q||'DISTINCT v') t(x gql.typed_node_value));
    ASSERT (SELECT c=0 FROM gql.request(q||'COUNT(DISTINCT v) AS c GROUP BY ()') t(c bigint));
    PERFORM gql.request('USE distinct_rows INSERT (:Z)-[:Z]->(:Z)');
    PERFORM gql.request('USE distinct_other INSERT (:Z)-[:Z]->(:Z)');
    q := 'USE distinct_rows MATCH ()-[n:Z]->() RETURN n AS v UNION ALL
        USE distinct_other MATCH ()-[m:Z]->() RETURN m AS v NEXT RETURN ';
    ASSERT (SELECT count(*)=2 AND count(DISTINCT (x).graph)=2 AND bool_and((x).label='Z')
        FROM gql.request(q||'DISTINCT v') t(x gql.typed_edge_value));
    ASSERT (SELECT c=2 FROM gql.request(q||'COUNT(DISTINCT v) AS c GROUP BY ()') t(c bigint));
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.request('DROP GRAPH distinct_other');
    PERFORM gql.request('DROP GRAPH distinct_rows');
END $distinct_owners$;

-- §4.3.6, §16.3 GR6. An independent multiset comparison includes
-- anonymous witnesses, coincident bindings and repeated physical rows.
CREATE FUNCTION pg_temp.scalar_table_membership(text,bigint) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_scalar_table_membership' LANGUAGE C STRICT;

CREATE FUNCTION pg_temp.scalar_table_membership(text,bigint,integer) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_scalar_table_membership' LANGUAGE C STRICT;

DO $session_parameter_membership$
DECLARE
    item gql.property_scalar;
    actual numeric;
    material boolean;
    missing_message text;
BEGIN
    FOREACH material IN ARRAY ARRAY[true,false]
    LOOP
        item := CASE WHEN material THEN gql.pack_exact_scalar(1.2300)
                     ELSE gql.pack_null_parameter('numeric',4) END;
        PERFORM gql.request('SESSION SET VALUE $membership_value = $membership_value',
            ARRAY[ROW('membership_value',item)::gql.parameter]);
        ASSERT pg_temp.scalar_table_membership('RETURN $membership_value * 2 AS v',1,4);
        SELECT v INTO actual FROM gql.request('RETURN $membership_value * 2 AS v') t(v numeric);
        IF material THEN
            ASSERT actual = 2.4600 AND scale(actual) = 4;
        ELSE
            ASSERT actual IS NULL;
        END IF;
    END LOOP;
    PERFORM gql.request('SESSION RESET PARAMETER $membership_value');
    BEGIN
        PERFORM pg_temp.scalar_table_membership('RETURN $membership_value * 2 AS v',1,4);
        RAISE EXCEPTION 'missing session parameter was accepted';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS missing_message = MESSAGE_TEXT;
        ASSERT missing_message = 'missing GQL parameter "membership_value"';
    END;
    ASSERT pg_temp.scalar_table_membership('RETURN 1.2300 * 2 AS v',1);
END $session_parameter_membership$;

CREATE FUNCTION pg_temp.string_projection_membership(text,text,integer,bigint) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_string_projection_membership' LANGUAGE C STRICT;

-- A nullable STRING is preserved through native SQL, a scalar program and
-- hybrid SQL before the request adapter publishes it as SQL text.
DO $string_projection_membership$
DECLARE
    arms text;
    exprs text[];
    prefix text;
    q text;
    expected_rows bigint;
    expected text;
    mode integer;
BEGIN
    PERFORM gql.request('CREATE GRAPH string_membership ANY');
    PERFORM gql.request('SESSION SET GRAPH string_membership');
    PERFORM gql.request('INSERT (:N),(:N),(:One)');
    SELECT string_agg(format('WHEN $m = ''x%s'' THEN ''x'' ',i),'')
        INTO arms FROM generate_series(1,520) AS i;
    exprs := ARRAY[
        'CASE WHEN $m = ''abc'' THEN UPPER(''ab'') ELSE NULL END',
        'CASE '||arms||' WHEN $m = ''abc'' THEN UPPER(''ab'') ELSE NULL END',
        'CASE '||arms||' WHEN EXISTS { MATCH (:One) WHERE $m = ''abc'' RETURN TRUE AS v } '||
        'THEN UPPER(''ab'') WHEN EXISTS { MATCH (:Absent) RETURN FALSE AS v } '||
        'THEN ''x'' ELSE NULL END'];
    FOREACH expected IN ARRAY ARRAY['AB',NULL::text] LOOP
        PERFORM gql.request(CASE WHEN expected IS NULL THEN 'SESSION SET VALUE $m = ''zzz'''
                                 ELSE 'SESSION SET VALUE $m = ''abc''' END);
        FOR mode IN 0..2 LOOP
            FOREACH prefix IN ARRAY ARRAY['MATCH (:N)','MATCH (:One)','MATCH (:Absent)'] LOOP
                expected_rows := CASE prefix WHEN 'MATCH (:N)' THEN 2 WHEN 'MATCH (:One)' THEN 1 ELSE 0 END;
                q := prefix||' RETURN '||exprs[mode+1]||' AS v';
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q));
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'string_membership'));
                ASSERT pg_temp.string_projection_membership('string_membership',q,mode,expected_rows);
                ASSERT (SELECT count(*)=expected_rows AND
                    COALESCE(bool_and(v IS NOT DISTINCT FROM expected),true)
                    FROM gql.request(q) t(v text));
                BEGIN
                    PERFORM FROM gql.request(q) t(v boolean);
                    RAISE EXCEPTION 'STRING result accepted a BOOLEAN SQL column';
                EXCEPTION WHEN datatype_mismatch THEN
                    NULL;
                END;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET PARAMETER $m');
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.drop_graph('string_membership');
END $string_projection_membership$;

CREATE FUNCTION pg_temp.json_scalar_projection(text,text,bigint) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_json_scalar_projection' LANGUAGE C STRICT;

-- Compare native and adapted output against the planned dynamic field.
DO $json_scalar_projection$
DECLARE
    q constant text := 'MATCH (n:Adapter) RETURN CASE WHEN n.k=1 THEN 1.5e0 ELSE n.v END AS v';
    missing constant text := 'MATCH (n:AdapterMissing) RETURN CASE WHEN n.k=1 THEN 1.5e0 ELSE n.v END AS v';
BEGIN
    PERFORM gql.create_graph('projection_adapter');
    PERFORM gql.request('SESSION SET GRAPH projection_adapter');
    PERFORM gql.request('INSERT (:Adapter {k:1}),(:Adapter {k:1}),
        (:Adapter {k:2,v:''a''}),(:Adapter {k:3})');
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'];
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(missing) ORDER BY character_position,feature_id)=ARRAY['GA04@1'];
    ASSERT pg_temp.json_scalar_projection('projection_adapter',q,4);
    ASSERT pg_temp.json_scalar_projection('projection_adapter',missing,0);
    ASSERT (SELECT count(*)=4 AND count(*) FILTER (WHERE v='1.5'::jsonb)=2
        AND count(*) FILTER (WHERE v='"a"'::jsonb)=1 AND count(*) FILTER (WHERE v IS NULL)=1
        FROM gql.request(q) t(v jsonb));
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.drop_graph('projection_adapter');
END $json_scalar_projection$;

DO $table_joins$
DECLARE
    prefix text;
    q text;
    suffix text;
    item record;
    expected_flags text[];
BEGIN
    PERFORM gql.request('CREATE GRAPH join_rows ANY');
    PERFORM gql.request('SESSION SET GRAPH join_rows');
    PERFORM gql.request('INSERT (:S {k:1,v:TRUE})-[:E {k:1}]->(:T),
        (:S {k:2,v:2})-[:E {k:2}]->(:T),(:S {k:3,v:3e0})-[:E {k:3}]->(:T)');
    PERFORM gql.request('INSERT (:S {k:4,v:''s''})-[:E {k:4}]->(:T),
        (:S {k:5,v:NULL})-[:E {k:5}]->(:T),(:S {k:6})');
    ASSERT (SELECT array_agg(k ORDER BY i)=ARRAY[5,4,3,2,1] AND count(DISTINCT (z).id)=5
            FROM ROWS FROM (gql.request(
                'MATCH (a:S)-[e:E]->(:T),(:S) RETURN DISTINCT e AS z,CAST(a.k AS INT) AS k ORDER BY z.k DESC')
                AS (z gql.typed_edge_value,k int)) WITH ORDINALITY t(z,k,i));
    ASSERT (SELECT array_agg(k ORDER BY i)=ARRAY[6,1,2,3,4,5] AND count(z)=5
            FROM ROWS FROM (gql.request(
                'MATCH (a:S) OPTIONAL MATCH (a)-[e:E]->(:T)
                 RETURN DISTINCT e,CAST(a.k AS INT) AS k ORDER BY e.k NULLS FIRST')
                AS (z gql.typed_edge_value,k int)) WITH ORDINALITY t(z,k,i));
    FOREACH prefix IN ARRAY ARRAY[
        'MATCH (a:S)-[e:E]->(b:T) MATCH (b)<-[e]-(a)',
        'MATCH (a:S) MATCH (a)-[e:E]->(b:T) MATCH (b)',
        'MATCH (b:T) MATCH (a:S)-[e:E]->(b) MATCH (a)-[e]->(b)',
        'MATCH (a:S) OPTIONAL MATCH (a)-[e:E]->(b:T) MATCH (b)',
        'MATCH (a:S) ORDER BY a.k DESC MATCH (a)-[e:E]->(b:T)',
        'MATCH (a:S)'||repeat(' MATCH (a)',16)||' MATCH (a)-[e:E]->(b:T)',
        'MATCH (a:S) MATCH (a)-[e:E]->(b:T) WHERE EXISTS { (b)<-[e]-(a) }']
    LOOP
        q := prefix||' MATCH (:T) RETURN a,e,b,a.v AS v';
        IF prefix LIKE '%OPTIONAL%' THEN
            expected_flags := ARRAY[]::text[];
        ELSIF prefix LIKE 'MATCH (a:S)-[e:E]%' THEN
            expected_flags := ARRAY['GA04@1','GA04@'||strpos(q,'MATCH (:T)')];
        ELSIF prefix LIKE 'MATCH (b:T) MATCH %' THEN
            expected_flags := ARRAY['GA04@1','GA04@'||strpos(q,'MATCH (a:S)-[e:E]'),
                                    'GA04@'||strpos(q,'MATCH (:T)')];
        ELSIF prefix LIKE 'MATCH (a:S) MATCH (a)-[e:E]% MATCH (b)' THEN
            expected_flags := ARRAY['GA04@1','GA04@'||strpos(q,'MATCH (a)-[e:E]'),
                                    'GA04@'||strpos(q,'MATCH (b)'), 'GA04@'||strpos(q,'MATCH (:T)')];
        ELSIF prefix LIKE 'MATCH (a:S) ORDER BY %'
              OR prefix LIKE 'MATCH (a:S) MATCH (a)-[e:E]% WHERE EXISTS %'
              OR prefix LIKE 'MATCH (a:S) MATCH (a) MATCH (a)%' THEN
            expected_flags := ARRAY['GA04@1','GA04@'||strpos(q,'MATCH (a)-[e:E]'),
                                    'GA04@'||strpos(q,'MATCH (:T)')];
        ELSE
            RAISE EXCEPTION 'unclassified table-join fixture: %',prefix;
        END IF;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position,feature_id)=expected_flags,q;
        ASSERT NOT EXISTS (
            WITH observed AS MATERIALIZED (
                SELECT (a).id AS l,(e).id AS m,(b).id AS r,gql.property_scalar_send(v) AS bytes
                FROM gql.request(q) t(a gql.typed_node_value,e gql.typed_edge_value,
                                      b gql.typed_node_value,v gql.property_scalar)
            ), expected AS MATERIALIZED (
                SELECT a.id AS l,e.id AS m,b.id AS r,
                       gql.property_scalar_send(gql.get_property_scalar(a.properties,'v')) AS bytes
                FROM join_rows.nodes a JOIN join_rows.edges e ON e.source=a.id
                JOIN join_rows.nodes b ON e.target=b.id CROSS JOIN join_rows.nodes witness
                WHERE 'T'=ANY(witness.labels)
            )
            (TABLE observed EXCEPT ALL TABLE expected) UNION ALL (TABLE expected EXCEPT ALL TABLE observed)),q;
    END LOOP;
    FOREACH suffix IN ARRAY ARRAY['MATCH (a)-[e:E]->(b:T)','MATCH (b:T)<-[e:E]-(a)']
    LOOP
        q := 'MATCH (a:S) '||suffix||' RETURN a.k=e.k AS ok,e.k AS k ORDER BY k DESC';
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position,feature_id)=ARRAY['GA04@1','GA04@'||strpos(q,suffix)],q;
        ASSERT (SELECT bool_and(ok) AND array_agg(k ORDER BY pos)=
                    ARRAY[gql.pack_exact_scalar(5),gql.pack_exact_scalar(4),gql.pack_exact_scalar(3),
                          gql.pack_exact_scalar(2),gql.pack_exact_scalar(1)]
                FROM ROWS FROM (gql.request(q) AS (ok boolean,k gql.property_scalar))
                    WITH ORDINALITY t(ok,k,pos)),q;
    END LOOP;
    q := 'MATCH (a:S) OPTIONAL MATCH (a)-[e:E]->(b:T) RETURN a,e,b,a.v AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT (SELECT count(*)=6 AND count(a)=6 AND count(e)=5 AND count(b)=5 AND count(v)=4
        FROM gql.request(q) t(a gql.typed_node_value,e gql.typed_edge_value,
                              b gql.typed_node_value,v gql.property_scalar));
    -- Project away a used sort key without changing the row whose
    -- dynamic value and two element references the consumer observes.
    q := 'MATCH (a:S)-[e:E]->(b:T) ORDER BY e.k RETURN a,b,a.v AS v';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'],q;
    ASSERT (SELECT count(*)=5 AND bool_and((l).id=e.source AND (r).id=e.target AND
          gql.property_scalar_send(v) IS NOT DISTINCT FROM
          gql.property_scalar_send(gql.get_property_scalar((l).properties,'v')))
        FROM ROWS FROM (gql.request(q) AS
            (l gql.typed_node_value,r gql.typed_node_value,v gql.property_scalar))
            WITH ORDINALITY t(l,r,v,pos)
        JOIN join_rows.edges e ON gql.get_property_scalar(e.properties,'k')=gql.pack_exact_scalar(pos)),q;
    q := 'MATCH (a:S) MATCH (a:T) RETURN a';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'],q;
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(a gql.typed_node_value));

    -- The advertised field accepts each original tag, including NULL,
    -- when dynamic expressions and input paging feed the same table.
    FOR item IN VALUES
        ('MATCH (n:S) RETURN n.v AS v', 6),
        ('MATCH (n:S) RETURN n.v AS x NEXT RETURN x AS v', 6),
        ('MATCH (n:S) RETURN n NEXT RETURN n.v AS v', 6),
        ('MATCH (n:S) RETURN CASE WHEN n.k=2 THEN n.v ELSE NULL END AS v', 6),
        ('MATCH (n:S) RETURN CASE WHEN n.k=1 THEN 1.5e0 ELSE n.v END AS v', 6),
        ('MATCH (n:S) RETURN CASE WHEN n.k=1 THEN ''あ'' WHEN n.k=2 THEN ''z'' ELSE NULL END AS v', 6),
        ('MATCH (n:S) RETURN COALESCE(n.v,FALSE) AS v', 6),
        ('MATCH (n:S) RETURN MIN(n.v) AS v', 6),
        ('MATCH (n:S) RETURN MAX(n.v) AS v', 6),
        ('MATCH (n:S) RETURN MIN(CASE WHEN n.k=2 THEN n.v ELSE NULL END) AS v', 6),
        ('MATCH (n:S WHERE n.k=2 OR n.k=3) RETURN n.v+1 AS v', 2),
        ('MATCH (n:S) RETURN NULLIF(n.v,n.v) AS v', 6),
        ('MATCH (n:S) ORDER BY n.k RETURN n.v AS v LIMIT 3', 3),
        ('MATCH (n:Missing) RETURN n.v AS v', 0),
        ('MATCH (n:S) RETURN EXISTS { MATCH (m:S) WHERE m.k=n.k RETURN TRUE AS r } AS v', 6)
    LOOP
        ASSERT pg_temp.scalar_table_membership('USE join_rows '||item.column1,item.column2), item.column1;
    END LOOP;

    -- Complete equal headings with different declaration orders.
    -- A parallel anonymous edge supplies a second, indistinguishable occurrence.
    PERFORM gql.request('MATCH (a:S WHERE a.k=1)-[e:E WHERE e.k=1]->(b:T) INSERT (a)-[:E]->(b)');
    COMMIT;
    FOREACH prefix IN ARRAY ARRAY[
        'MATCH (b:T),(a:S) MATCH (a)-[:E]->(b)',
        'MATCH (b:T),(a:S) MATCH (b)<-[:E]-(a)',
        'MATCH (a:S)-[:E]->(b:T) MATCH (b),(a)'
    ] LOOP
        q := prefix||' RETURN CAST(a.k AS INT) AS k';
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position,feature_id)=ARRAY['GA04@1','GA05@'||strpos(q,'CAST')],q;
        ASSERT (SELECT array_agg(k ORDER BY k)=ARRAY[1,1,2,3,4,5]
                FROM gql.request(q) t(k int)),q;
    END LOOP;
    q := 'MATCH (b:T),(a:S) OPTIONAL MATCH (a)-[:E]->(b) RETURN TRUE AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT (SELECT count(*)=31 AND bool_and(v) FROM gql.request(q) t(v boolean)),q;
    q := 'MATCH (:S) MATCH ()-[:E]->() RETURN TRUE AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT (SELECT count(*)=36 AND bool_and(v) FROM gql.request(q) t(v boolean)),q;
    q := 'MATCH (a:S) OPTIONAL MATCH (b:Missing) MATCH (a)-[:E]->(b) RETURN TRUE AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(v boolean)),q;

    -- The order chosen within the first MATCH cannot move its remaining
    -- diagnostics past the next clause, even if the next input is empty.
    FOR item IN VALUES
        ('MATCH (a:S) WHERE 1/(2-a.k)>0 MATCH (b:S) WHERE b.v=1 RETURN TRUE AS v', '22012'),
        ('MATCH (a:S WHERE 1/(2-a.k)>0) MATCH (b:S) WHERE b.v=1 RETURN TRUE AS v', '22012'),
        ('MATCH (a:S WHERE 1/(2-a.k)>0) MATCH (b:Missing) RETURN TRUE AS v', '22012'),
        ('MATCH (a:S) WHERE 1/(7-a.k)>0 MATCH (b:S) WHERE b.v=1 RETURN TRUE AS v', '22G04')
    LOOP
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(item.column1)
                     ORDER BY character_position,feature_id)=
            ARRAY['GA04@1','GA04@'||strpos(item.column1,'MATCH (b:')], item.column1;
        BEGIN
            PERFORM FROM gql.request(item.column1) t(v boolean);
            RAISE EXCEPTION 'missing diagnostic in %', item.column1;
        EXCEPTION WHEN SQLSTATE '22012' OR SQLSTATE '22G04' THEN
            ASSERT SQLSTATE=item.column2, item.column1;
        END;
        ROLLBACK;
    END LOOP;
    q := 'MATCH (a:Missing) MATCH (b:S) WHERE 1/0=0 RETURN TRUE AS v';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                 ORDER BY character_position,feature_id)=ARRAY['GA04@1','GA04@'||strpos(q,'MATCH (b:')],q;
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(v boolean)),q;
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.request('DROP GRAPH join_rows');
END $table_joins$;

CREATE FUNCTION pg_temp.check_record_width(integer) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_record_width' LANGUAGE C STRICT;

-- §4.15.4 IL015. SQL column counts are independent of logical row width.
DO $record_width$
DECLARE
    q text;
    n int;
    fields text;
    shape text;
BEGIN
    ASSERT pg_temp.check_record_width(0);
    FOR n IN 1..2 LOOP
        BEGIN
            PERFORM pg_temp.check_record_width(n);
            RAISE EXCEPTION 'accepted too many record fields in mode %',n;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM='GQL record exceeds 524288 fields';
        END;
    END LOOP;
    SELECT string_agg(format('(f%s:Absent)',i),',') INTO fields FROM generate_series(1,65) i;
    q := 'MATCH '||fields||' RETURN TRUE AS v';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'];
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(v bool));
    SELECT string_agg(format('f%s:%s',i,i),',' ORDER BY i),
           string_agg(format('f%s INT',i),',' ORDER BY i DESC)
        INTO fields,shape FROM generate_series(1,65) i;
    q := 'RETURN {'||fields||'} IS TYPED RECORD {'||shape||'} AS v';
    ASSERT (SELECT v FROM gql.request(q) t(v bool));
    ASSERT (SELECT r->>'f65'='65' FROM gql.request('RETURN {'||fields||'} AS r') t(r jsonb));
END $record_width$;

-- §§4.15.4, 19.3. Transporting a closed record through JSONB must
-- preserve field types, even on an empty branch and across a rename.
DO $record_columns$
DECLARE
    q text;
    r record;
BEGIN
    FOREACH q IN ARRAY ARRAY[
        'RETURN {a:1} AS x,{b:1} AS y NEXT RETURN x=y AS v',
        'RETURN {a:1} AS x NEXT RETURN x={a:TRUE} AS v',
        'MATCH (:Missing) RETURN {a:1} AS x,{a:TRUE} AS y NEXT RETURN x=y AS v',
        'RETURN {a:DATE ''2020-01-01''} AS x,{a:''2020-01-01''} AS y NEXT RETURN x=y AS v',
        'RETURN {a:[{d:TRUE}]} AS x,{a:[{d:1}]} AS y NEXT RETURN x AS i,y AS j NEXT RETURN i=j AS v',
        'RETURN {a:1} AS x,{b:1} AS y NEXT RETURN NULLIF(x,y) IS NULL AS v'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) t(v boolean);
            RAISE EXCEPTION 'accepted incompatible projected fields in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM='GQL comparison operands have incompatible component types',q;
        END;
    END LOOP;
    SELECT * INTO STRICT r FROM gql.request(
        'RETURN {a:1e0,b:DATE ''2020-01-01''} AS x NEXT RETURN x AS y NEXT RETURN
         y IS TYPED RECORD {b DATE,a FLOAT} AS a, y.a IS TYPED FLOAT AS b,
         y.b IS TYPED DATE AS c, y.b IS TYPED STRING AS d') t(a boolean,b boolean,c boolean,d boolean);
    ASSERT r.a AND r.b AND r.c AND NOT r.d;
    ASSERT (SELECT v IS NULL FROM gql.request(
        'RETURN {a:1,b:NULL} AS x,{b:NULL,a:1e0} AS y NEXT RETURN x=y AS v') t(v boolean));
    ASSERT (SELECT v FROM gql.request(
        'RETURN {a:1,b:TRUE} AS x,{b:TRUE,a:1e0} AS y NEXT RETURN x=y AS v') t(v boolean));
    ASSERT (SELECT v FROM gql.request('RETURN {a:1e0} AS x NEXT RETURN x.a AS z
        NEXT RETURN z IS TYPED FLOAT AS v') t(v boolean));
END $record_columns$;

-- §§4.15.4, 19.3, 20.7 and 22.13. The selector's field types apply
-- to every comparison, including a skipped WHEN and an empty input.
DO $record_pairs$
DECLARE
    q text;
BEGIN
    FOREACH q IN ARRAY ARRAY[
        'RETURN CASE WHEN TRUE THEN {a:1} ELSE {b:1} END = {a:1} AS v',
        'RETURN CASE WHEN TRUE THEN {a:1} ELSE {b:1} END AS x NEXT RETURN x=x AS v',
        'RETURN CASE {a:1} WHEN {b:1} THEN TRUE ELSE FALSE END AS v',
        'RETURN CASE {a:1} WHEN {a:1},{a:TRUE} THEN TRUE ELSE FALSE END AS v',
        'RETURN CASE {d:DATE ''2024-01-01''} WHEN {d:''2024-01-01''} THEN TRUE END AS v',
        'RETURN CASE [{a:1}] WHEN [{a:1}] THEN TRUE WHEN [{b:1}] THEN FALSE END AS v',
        'RETURN {a:1} AS x,{a:TRUE} AS y NEXT RETURN CASE x WHEN y THEN TRUE END AS v',
        'MATCH (:Missing) RETURN {a:1} AS x NEXT RETURN CASE x WHEN {b:1} THEN TRUE END AS v'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) t(v boolean);
            RAISE EXCEPTION 'accepted a mismatched WHEN operand in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM='GQL comparison operands have incompatible component types',q;
        END;
    END LOOP;
    ASSERT (SELECT v FROM gql.request('RETURN CASE {a:1,b:TRUE} WHEN {b:FALSE,a:1},
        {b:TRUE,a:1e0} THEN TRUE ELSE FALSE END AS v') t(v boolean));
    ASSERT (SELECT v FROM gql.request('RETURN CASE {a:NULL} WHEN {a:NULL}
        THEN FALSE ELSE TRUE END AS v') t(v boolean));
    ASSERT (SELECT count(*)=6 AND count(DISTINCT x)=3 FROM gql.request(
        'MATCH (n:N) RETURN n.k AS x UNION ALL MATCH (m:N) RETURN m.k AS x')
        t(x gql.property_scalar));
    BEGIN
        PERFORM FROM gql.request('MATCH (n:N) RETURN n.k AS x,1 AS y
            UNION ALL MATCH (m:N) RETURN m.k AS x,FALSE AS y')
            t(x gql.property_scalar,y boolean);
        RAISE EXCEPTION 'a dynamic property hid incompatible sibling fields';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.request('RETURN CASE WHEN TRUE THEN 1 ELSE FALSE END AS x
            UNION ALL RETURN 2 AS x') t(x jsonb);
        RAISE EXCEPTION 'accepted non-comparable alternatives in a combined field';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM LIKE 'GQL composite query branches must have matching names%';
    END;
END $record_pairs$;

-- §22.13 SR 1. Exercise equality and inequality together with the
-- identity join of two whole headings with the same canonical names.
DO $equality_operations$
DECLARE
    q text := 'MATCH (x:N),(y:N) MATCH (y),(x) RETURN x=y AS eq,x<>y AS ne';
BEGIN
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'],q;
    ASSERT (SELECT count(*)=9 AND count(*) FILTER (WHERE eq)=3
        AND count(*) FILTER (WHERE ne)=6 AND bool_and(eq<>ne)
        FROM gql.request(q) t(eq boolean,ne boolean));
    ASSERT (SELECT count(*)=9 AND bool_and(eq) FROM gql.request(
        'MATCH (:N) MATCH (:N) RETURN TRUE=TRUE AS eq') t(eq boolean));
END $equality_operations$;

-- Two shared names keep their node and edge types. Every occurrence
-- survives the amendment, including two fields with swapped aliases.
DO $record_roles$
DECLARE
    q text;
BEGIN
    q := 'MATCH (x:N),(y:N) MATCH (x),(y) RETURN x AS y,y AS x,x.k AS a,y.k AS b';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'],q;
    ASSERT (SELECT count(*)=9 AND count(DISTINCT ((x).id,(y).id))=9 AND
             bool_and(gql.get_property_scalar((y).properties,'k')=a AND gql.get_property_scalar((x).properties,'k')=b)
            FROM gql.request(q) t(y gql.typed_node_value,x gql.typed_node_value,a gql.property_scalar,b gql.property_scalar));
    q := 'MATCH (a:Absent)-[e:E]->(b:T) MATCH (b)<-[e]-(a) RETURN TRUE AS ok';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'],q;
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(ok bool));
    FOREACH q IN ARRAY ARRAY[
        'MATCH (a:Absent)-[e:E]->(b:T) MATCH (a)<-[b]-(e) RETURN TRUE AS ok',
        'MATCH (a:Absent)-[e:E]->(b:T) MATCH (e)-[a]->(b) RETURN TRUE AS ok'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) t(ok bool);
            RAISE EXCEPTION 'accepted incompatible element roles in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
END $record_roles$;

DO $record_transfers$
BEGIN
    ASSERT (SELECT count(*)=2 AND bool_and(a AND b AND NOT c) FROM gql.request(
        'RETURN {n:1} AS x, TRUE AS flag UNION ALL RETURN FALSE AS flag,{n:2e0} AS x
         NEXT RETURN x IS TYPED RECORD {n FLOAT} AS a,x.n IS TYPED FLOAT AS b,x.n IS TYPED INT AS c')
        t(a bool,b bool,c bool));
    ASSERT (SELECT v FROM gql.request(
        'LET r TYPED RECORD {a RECORD {n FLOAT},b INT} = {b:NULL,a:{n:2}}
         RETURN r IS TYPED RECORD {b INT,a RECORD {n FLOAT}} AS v') t(v bool));
END $record_transfers$;

CREATE FUNCTION pg_temp.check_working_types() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_working_types' LANGUAGE C;

CREATE FUNCTION pg_temp.check_disjoint_sites(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_disjoint_sites' LANGUAGE C STRICT;

DO $working_disjoint$
DECLARE
    prefer boolean;
BEGIN
    FOREACH prefer IN ARRAY ARRAY[false,true] LOOP
        ASSERT pg_temp.check_disjoint_sites('a','A',prefer);
        ASSERT pg_temp.check_disjoint_sites('a','ab',prefer);
        ASSERT pg_temp.check_disjoint_sites('é',U&'e\0301',prefer);
        BEGIN
            PERFORM pg_temp.check_disjoint_sites('é',U&'\00e9',prefer);
            RAISE EXCEPTION 'accepted overlapping working sites';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM = 'GQL working record and table share a field name';
        END;
    END LOOP;
END $working_disjoint$;

DO $working_types$
BEGIN
    ASSERT pg_temp.check_working_types();
    -- A star uses the canonical input heading, with both structural
    -- field types available in the following query.
    ASSERT (SELECT a AND d AND f FROM gql.request($q$
        RETURN {d:DATE '2020-01-01',f:1e0} AS z,TRUE AS a
        NEXT RETURN * NEXT RETURN a,z.d IS TYPED DATE AS d,z.f IS TYPED FLOAT AS f
    $q$) t(a boolean,d boolean,f boolean));
    ASSERT (SELECT count(*)=2 AND bool_and(f) FROM gql.request($q$
        RETURN 1 AS z UNION ALL RETURN 2e0 AS z
        NEXT RETURN * NEXT RETURN z IS TYPED FLOAT AS f
    $q$) t(f boolean));
    -- ID085 is independent of the legacy SQL result carrier.
    ASSERT (SELECT count(*) = 1 AND count(v) = 0 FROM gql.request(
        'RETURN NULL AS v NEXT RETURN *') t(v boolean));
    ASSERT (SELECT count(*) = 1 AND count(v) = 0 FROM gql.request(
        'RETURN NULL AS v NEXT RETURN *') t(v jsonb));
    ASSERT (SELECT count(*) = 1 AND count(v) = 0 FROM gql.request(
        'SELECT NULL AS v') t(v jsonb));
    ASSERT (SELECT array_agg(v ORDER BY pos) = ARRAY[3,2] AND bool_and(flag)
        FROM ROWS FROM (gql.request(
        'MATCH (n:N) RETURN CAST(n.k AS INT) AS z,TRUE AS a ORDER BY n.k DESC,n.k LIMIT 2')
        AS (v int,flag boolean)) WITH ORDINALITY t(v,flag,pos));
    ASSERT (SELECT array_agg(v ORDER BY pos) = ARRAY[2,1] AND bool_and(flag)
        FROM ROWS FROM (gql.request(
        'MATCH (n:N) RETURN CAST(n.k AS INT) AS z,TRUE AS a ORDER BY n.k DESC OFFSET 1 NEXT YIELD z,a RETURN *')
        AS (flag boolean,v int)) WITH ORDINALITY t(flag,v,pos));
    ASSERT (SELECT count(*) = 0 FROM gql.request(
        'MATCH (n:N) WHERE FALSE RETURN n NEXT RETURN *') t(n gql.typed_node_value));
    ASSERT (SELECT count(*) = 3 AND bool_and(e IS NULL AND (n).id IS NOT NULL)
        FROM gql.request('MATCH (n:N) OPTIONAL MATCH (n)-[e]->() RETURN e,n NEXT RETURN *')
        t(e gql.typed_edge_value, n gql.typed_node_value));
    ASSERT (SELECT count(*)=3 AND bool_and(((p).nodes[1]).id=(n).id
        AND ((part).nodes[1]).id=(n).id AND cardinality((part).edges)=0)
        FROM gql.request('MATCH p = (part = (n:N)) YIELD part,n,p RETURN *')
        t(n gql.typed_node_value,p gql.typed_path_value,part gql.typed_path_value));
    ASSERT (SELECT count(*)=3 AND bool_and(cardinality((p).nodes)=1 AND q IS NULL)
        FROM gql.request('MATCH p = (n:N) OPTIONAL MATCH q = (n)-[e]->() RETURN p,q')
        t(p gql.typed_path_value,q gql.typed_path_value));
    ASSERT (SELECT count(*)=3 AND bool_and(cardinality((p).nodes)=1)
        FROM gql.request('MATCH p = (n:N) OPTIONAL MATCH p = (:Missing) RETURN p')
        t(p gql.typed_path_value));
    ASSERT (SELECT count(*)=3 AND bool_and((a).id=(z).id)
        FROM gql.request('MATCH (z:N)((a))((z)) RETURN a,z')
        t(a gql.typed_node_value,z gql.typed_node_value));
    ASSERT (SELECT v=1.20 AND scale(v)=21 FROM gql.request(
        'MATCH (z:N)((a)) RETURN 1.20 AS x NEXT RETURN AVG(x) AS v GROUP BY ()') t(v numeric));
    ASSERT (SELECT v=1.20 AND scale(v)=21 FROM gql.request(
        'MATCH (n:N)'||repeat(',(n)',128)||' RETURN 1.20 AS x NEXT RETURN AVG(x) AS v GROUP BY ()')
        t(v numeric));
END $working_types$;

-- §14.1 SR 2–4. Preserve the caller's field type when a correlated
-- MATCH narrows it, both before and after hidden sort columns disappear.
CREATE FUNCTION pg_temp.check_output_sites() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_output_sites' LANGUAGE C;

DO $output_sites$
BEGIN
    ASSERT pg_temp.check_output_sites();
    ASSERT (SELECT n IS NULL AND NOT hit FROM gql.request(
        'OPTIONAL MATCH (n:Missing) RETURN n, EXISTS { MATCH (n) RETURN TRUE AS v } AS hit')
        t(n gql.typed_node_value,hit boolean));
    ASSERT (SELECT count(*)=3 AND bool_and(hit) FROM gql.request(
        'OPTIONAL MATCH (n:N) RETURN EXISTS { MATCH (n),(m:N) RETURN TRUE AS v ORDER BY m.k } AS hit')
        t(hit boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'MATCH (n:Missing) RETURN TRUE AS v ORDER BY n.k') t(v boolean));
    ASSERT (SELECT count(*)=1 AND count(v)=0 FROM gql.request(
        'RETURN UNKNOWN AS v ORDER BY v') t(v boolean));
END $output_sites$;

-- §4.8.1 and §14.2. The expression returns the outgoing table of its
-- primary. A table containing UNKNOWN is distinct from an empty table.
DO $primary_sites$
DECLARE
    q text;
    item record;
    actual boolean[];
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('RETURN UNKNOWN AS v',ARRAY[NULL]::boolean[]),
        ('MATCH (n:Missing) RETURN UNKNOWN AS v',ARRAY[]::boolean[]),
        ('MATCH (n:N) RETURN DISTINCT UNKNOWN AS v',ARRAY[NULL]::boolean[]),
        ('MATCH (:N) RETURN EXISTS { MATCH (:N) RETURN UNKNOWN AS u } AS v ORDER BY v',
         ARRAY[true,true,true]),
        ('MATCH (n:N) RETURN EXISTS { MATCH (n) RETURN UNKNOWN AS u } AS v ORDER BY v',
         ARRAY[true,true,true]),
        ('MATCH (n:N) RETURN EXISTS { MATCH (n:Missing) RETURN UNKNOWN AS u } AS v ORDER BY v',
         ARRAY[false,false,false]),
        ('MATCH (n:N) RETURN EXISTS { RETURN EXISTS { MATCH (n) RETURN TRUE AS k } AS u } AS v',
         ARRAY[true,true,true])
    ) s(stmt,want) LOOP
        q := item.stmt;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position,feature_id) =
            CASE WHEN starts_with(q,'MATCH (n:')
                 THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END,q;
        SELECT coalesce(array_agg(v ORDER BY pos),ARRAY[]::boolean[]) INTO actual
        FROM ROWS FROM(gql.request(q) AS (v boolean)) WITH ORDINALITY AS t(v,pos);
        ASSERT actual IS NOT DISTINCT FROM item.want,q;
    END LOOP;
END $primary_sites$;

-- §14.11 SR 10–14 and GR 3 b),4,7. The output of RETURN is a new
-- table. Each aggregate sees one row while fixed outer fields remain
-- visible to it. Inspect both the descriptors and the consumed values.
CREATE FUNCTION pg_temp.check_return_rows() RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_return_rows' LANGUAGE C;

DO $return_rows$
DECLARE
    q text;
BEGIN
    ASSERT pg_temp.check_return_rows();
    q := 'MATCH (n:N),(m:N) RETURN MIN(n) AS lo, MAX(m) AS hi,
          COUNT(*) AS c,COUNT(DISTINCT n) AS d,COUNT(NULLIF(n,m)) AS different';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'];
    ASSERT (SELECT count(*)=9 AND count(DISTINCT ((lo).id,(hi).id))=9
            AND bool_and(c=1 AND d=1 AND different=((lo).id<>(hi).id)::int)
        FROM gql.request(q) t(lo gql.typed_node_value,hi gql.typed_node_value,
                              c bigint,d bigint,different bigint));
    q := 'MATCH (n:N),(m:N) RETURN DISTINCT MIN(n) AS item, COUNT(*) AS c';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'];
    ASSERT (SELECT count(*)=3 AND count(DISTINCT (item).id)=3 AND bool_and(c=1)
        FROM gql.request(q) t(item gql.typed_node_value,c bigint));
    q := 'MATCH (n:Missing) RETURN COUNT(*) AS c';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY character_position,feature_id)=ARRAY['GA04@1'];
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(c bigint));
    q := 'OPTIONAL MATCH (n:Missing) RETURN MIN(n) AS lo,COUNT(n) AS c,COUNT(*) AS d';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@10'];
    ASSERT (SELECT lo IS NULL AND c=0 AND d=1
        FROM gql.request(q) t(lo gql.typed_node_value,c bigint,d bigint));
    q := 'MATCH (n:N) RETURN EXISTS { MATCH (m:Missing) RETURN COUNT(n) AS c } AS a,
          EXISTS { OPTIONAL MATCH (n:Miss),(m:Miss)
            RETURN EXISTS { RETURN MIN(n) AS lo,MAX(m) AS hi,
              CASE WHEN n IS NULL OR m IS NOT NULL THEN 1/0 ELSE 1 END AS guard } AS inner_hit } AS b,
          COUNT(*) AS c';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
    ASSERT (SELECT count(*)=3 AND bool_and(NOT a AND b AND c=1)
        FROM gql.request(q) t(a boolean,b boolean,c bigint));
END $return_rows$;

-- §4.8.2. An inherited variable stays fixed. A child with no
-- local names cannot expand RETURN *, even for an empty parent.
DO $child_tables$
DECLARE
    q text;
BEGIN
    FOREACH q IN ARRAY ARRAY[
        'MATCH (n:N) ORDER BY n RETURN EXISTS { RETURN * } AS hit',
        'MATCH (n:Missing) RETURN EXISTS { RETURN * } AS hit',
        'MATCH (n:N) RETURN EXISTS { MATCH (n) RETURN * } AS hit',
        'MATCH (n:N) RETURN EXISTS { MATCH (m:N) RETURN EXISTS { RETURN * } AS k } AS hit'
    ] LOOP
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position)=
            CASE WHEN strpos(q,'MATCH (m:N)')>0 THEN ARRAY['GA04@1','GA04@'||strpos(q,'MATCH (m:N)')]
                 ELSE ARRAY['GA04@1'] END,q;
        BEGIN
            PERFORM FROM gql.request(q) t(hit boolean);
            RAISE EXCEPTION 'child inherited a parent column in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM LIKE '%RETURN * requires at least one named input column%',SQLERRM;
        END;
    END LOOP;
    q := 'MATCH (n:N) ORDER BY n RETURN EXISTS { MATCH (n),(m:N) RETURN * } AS a,
          EXISTS { RETURN n AS x } AS b,COUNT(*) AS c';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
    ASSERT (SELECT count(*)=3 AND bool_and(a AND b AND c=1)
            FROM gql.request(q) t(a boolean,b boolean,c bigint));
END $child_tables$;

-- §§5.3.2.6, 14.11, 16.3 and 16.14. An explicit MATCH YIELD still
-- matches names present in the incoming record or NEXT heading.
DO $implicit_overlap$
DECLARE
    q text;
    spelling text;
    test record;
    hit boolean[];
BEGIN
    PERFORM gql.request('CREATE GRAPH yield_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH yield_probe');
    PERFORM gql.request('INSERT (:N&Single {k:1}),(:N {k:2}),(:N {k:3})');
    FOR test IN VALUES
        ('MATCH (n:N) RETURN EXISTS { MATCH (n:Single),(m:N) %s RETURN m AS m } AS v'),
        ('MATCH (n:N) RETURN EXISTS { MATCH (m:N) WHERE m.k=n.k RETURN m NEXT YIELD m
            MATCH (m:Single),(p:N) %s RETURN p } AS v'),
        ('MATCH (n:N) RETURN EXISTS { MATCH (n:Single),(m:N) %s RETURN * NEXT YIELD m AS x RETURN x } AS v')
    LOOP
        FOREACH spelling IN ARRAY ARRAY['',CASE WHEN test.column1 LIKE '%(p:N)%' THEN 'YIELD p' ELSE 'YIELD m' END] LOOP
            q := format(test.column1,spelling);
            SELECT array_agg(v ORDER BY v) INTO hit FROM gql.request(q) AS t(v boolean);
            ASSERT hit IS NOT DISTINCT FROM ARRAY[false,false,true],q;
            ASSERT (SELECT count(*) FROM gql.flag(q) WHERE feature_id='GQ19') = (spelling <> '')::integer,q;
        END LOOP;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'MATCH (n:N) RETURN n AS a NEXT YIELD a AS a MATCH (a:Single),(m:N) YIELD m RETURN CAST(a.k AS INT) AS v',
        'MATCH (n:N) RETURN n AS a NEXT RETURN * NEXT MATCH (a:Single),(m:N) YIELD m RETURN CAST(a.k AS INT) AS v',
        'MATCH (n:N) CALL (n) { MATCH (n:Single),(m:N) YIELD m RETURN m } RETURN CAST(n.k AS INT) AS v'
    ] LOOP
        ASSERT ARRAY(SELECT v FROM gql.request(q) AS t(v int)) = ARRAY[1,1,1],q;
    END LOOP;
    -- A removed field or a name omitted from an explicit CALL scope
    -- does not turn an identically named new pattern variable into an import.
    q := 'MATCH (n:N) CALL () { MATCH (n:Single),(m:N) YIELD m RETURN * }
        YIELD m AS result RETURN CAST(result.k AS INT) AS v';
    ASSERT (SELECT array_agg(v ORDER BY v) FROM gql.request(q) AS t(v int)) = ARRAY[1,1,1,2,2,2,3,3,3],q;
    q := 'MATCH (n:N) RETURN n AS kept NEXT MATCH (n:Single),(m:N) YIELD m RETURN *';
    ASSERT (SELECT count(*) = 9 FROM gql.request(q) AS t(kept gql.typed_node_value,m gql.typed_node_value)),q;
    q := 'MATCH (n:N) RETURN EXISTS {
        MATCH (n:Single),(m:N) YIELD m RETURN * NEXT YIELD n RETURN n } AS v';
    BEGIN
        PERFORM FROM gql.request(q) AS t(v boolean);
        RAISE EXCEPTION 'fixed record name became a column in %',q;
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'undefined GQL YIELD column "n"',q;
    END;
    -- The SELECT projection is parsed before its FROM names are known.
    FOREACH q IN ARRAY ARRAY[
        'SELECT EXISTS { MATCH (n:Single),(m:N) YIELD m RETURN m } AS v FROM yield_probe MATCH (n:N)',
        'SELECT EXISTS { MATCH (n:Single WHERE n.k=1),(m:N) WHERE m.k=n.k YIELD m RETURN m } AS v
            FROM yield_probe MATCH (n:N)',
        'SELECT EXISTS { MATCH (n:Single),(m:N) YIELD m RETURN m } AS v
            FROM { SELECT n FROM yield_probe MATCH (n:N) }',
        'SELECT EXISTS { MATCH (m:N) WHERE m.k=n.k RETURN m NEXT YIELD m AS x
            MATCH (n:Single),(p:N) YIELD p RETURN p } AS v FROM yield_probe MATCH (n:N)',
        'SELECT EXISTS { SELECT m FROM yield_probe MATCH (m:N)
            WHERE EXISTS { MATCH (n:Single),(p:N) YIELD p RETURN p } } AS v FROM yield_probe MATCH (n:N)',
        'SELECT EXISTS { SELECT DISTINCT EXISTS { MATCH (n:Single),(m:Single),(p:N) YIELD p RETURN p } AS hit
            FROM yield_probe MATCH (m:N) OFFSET 1 } AS v FROM yield_probe MATCH (n:N)'
    ] LOOP
        SELECT array_agg(v ORDER BY v) INTO hit FROM gql.request(q) AS t(v boolean);
        ASSERT hit IS NOT DISTINCT FROM ARRAY[false,false,true],q;
        ASSERT (SELECT count(*) FROM gql.flag(q) WHERE feature_id='GQ19') = 1,q;
    END LOOP;
    FOR test IN VALUES
        ('CALL (m) { RETURN m AS item } RETURN item'),
        ('OPTIONAL CALL (m) { MATCH (miss:Missing) RETURN miss AS item } RETURN item'),
        ('FOR item IN [CAST(m.k AS INT)] RETURN item'),
        ('CALL (m) { RETURN m AS item } RETURN item NEXT YIELD item RETURN item'),
        ('FOR item IN [1] RETURN item NEXT YIELD item RETURN item')
    LOOP
        FOREACH spelling IN ARRAY ARRAY['','YIELD m'] LOOP
            q := 'SELECT EXISTS { MATCH (n:Single),(m:N) ' || spelling || ' ' || test.column1 ||
                ' } AS v FROM yield_probe MATCH (n:N)';
            SELECT array_agg(v ORDER BY v) INTO hit FROM gql.request(q) AS t(v boolean);
            ASSERT hit IS NOT DISTINCT FROM ARRAY[false,false,true],q;
        END LOOP;
    END LOOP;
    -- A CALL with an explicitly empty scope can declare its own n.
    q := 'SELECT EXISTS { MATCH (m:Single) CALL () { MATCH (n:Single) RETURN n AS item }
        RETURN item } AS v FROM yield_probe MATCH (n:N)';
    SELECT array_agg(v ORDER BY v) INTO hit FROM gql.request(q) AS t(v boolean);
    ASSERT hit IS NOT DISTINCT FROM ARRAY[true,true,true],q;
    q := 'SELECT EXISTS { MATCH (m:Single) CALL () { MATCH (n:Single) RETURN * }
        YIELD n AS item RETURN item } AS v FROM yield_probe MATCH (n:N)';
    SELECT array_agg(v ORDER BY v) INTO hit FROM gql.request(q) AS t(v boolean);
    ASSERT hit IS NOT DISTINCT FROM ARRAY[true,true,true],q;
    q := 'SELECT EXISTS { MATCH (m:Single) CALL () { RETURN n AS item }
        RETURN item } AS v FROM yield_probe MATCH (n:N)';
    BEGIN
        PERFORM FROM gql.request(q) AS t(v boolean);
        RAISE EXCEPTION 'empty CALL scope imported n in %',q;
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'undefined GQL variable "n"',q;
    END;
    q := 'SELECT EXISTS { MATCH (n:Missing),(m:N) CALL (m) { RETURN 1/0 AS item }
        RETURN item } AS v FROM yield_probe MATCH (n:N)';
    SELECT array_agg(v ORDER BY v) INTO hit FROM gql.request(q) AS t(v boolean);
    ASSERT hit IS NOT DISTINCT FROM ARRAY[false,false,false],q;
    q := 'SELECT 1 AS n, EXISTS { MATCH (n:Single),(m:N) YIELD m RETURN n } AS v
        FROM yield_probe MATCH (other:N)';
    BEGIN
        PERFORM FROM gql.request(q) AS t(n numeric,v boolean);
        RAISE EXCEPTION 'projection alias became an input binding in %',q;
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'undefined GQL variable "n"',q;
    END;
    -- Explicit CALL imports can name fields of the fixed outer record
    -- as well as columns of the current working table.
    FOREACH q IN ARRAY ARRAY[
        'SELECT EXISTS { MATCH (m:Single) CALL (n) { MATCH (n:Single) RETURN 1 AS item }
            RETURN item } AS v FROM yield_probe MATCH (n:N)',
        'SELECT EXISTS { MATCH (m:Single) CALL (m,n) { MATCH (m:Single),(n:Single) RETURN m AS item }
            RETURN item } AS v FROM yield_probe MATCH (n:N)',
        'SELECT EXISTS { MATCH (m:Single) CALL (n,m) { MATCH (m:Single),(n:Single) RETURN m AS item }
            RETURN item } AS v FROM yield_probe MATCH (n:N)',
        'MATCH (n:N) RETURN n AS a NEXT RETURN EXISTS { MATCH (m:Single)
            CALL (a) { MATCH (a:Single) RETURN 1 AS item } RETURN item } AS v',
        'MATCH (n:N) RETURN CAST(n.k AS INT) AS a NEXT RETURN EXISTS { MATCH (m:Single)
            CALL (a) { FILTER a=1 RETURN TRUE AS item } RETURN item } AS v',
        'SELECT EXISTS { MATCH (m:Single) CALL (n) { MATCH (p:Single) RETURN p NEXT
            MATCH (n:Single),(r:N) RETURN * } YIELD r RETURN r } AS v FROM yield_probe MATCH (n:N)',
        'SELECT EXISTS { MATCH (m:Single) CALL (n) { MATCH (n:Single),(p:N) RETURN * }
            YIELD p RETURN p } AS v FROM yield_probe MATCH (n:N)'
    ] LOOP
        SELECT array_agg(v ORDER BY v) INTO hit FROM gql.request(q) AS t(v boolean);
        ASSERT hit IS NOT DISTINCT FROM ARRAY[false,false,true],q;
    END LOOP;
    FOR test IN VALUES
        ('SELECT EXISTS { MATCH (m:N) CALL (n) { RETURN * } RETURN TRUE AS item } AS v FROM yield_probe MATCH (n:N)',
            'GQL RETURN * requires at least one named input column'),
        ('SELECT EXISTS { MATCH (m:Single) CALL (n) { MATCH (n:Single),(p:N) RETURN * }
            YIELD n RETURN n } AS v FROM yield_probe MATCH (n:N)', 'undefined GQL YIELD column "n"')
    LOOP
        BEGIN
            PERFORM FROM gql.request(test.column1) AS t(v boolean);
            RAISE EXCEPTION 'fixed import escaped its procedure in %',test.column1;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM = test.column2,test.column1;
        END;
    END LOOP;
    -- §15.2 SR 3. The omitted scope imports the fixed outer record.
    -- Keep the request extension's existing implicit working-table imports.
    FOREACH q IN ARRAY ARRAY[
        'SELECT EXISTS { MATCH (m:Single) CALL { MATCH (n:Single) RETURN 1 AS item }
            RETURN item } AS v FROM yield_probe MATCH (n:N)',
        'SELECT EXISTS { MATCH (m:Single) CALL { FILTER n.k=m.k RETURN 1 AS item }
            RETURN item } AS v FROM yield_probe MATCH (n:N)',
        'SELECT EXISTS { FILTER TRUE CALL { MATCH (n:Single) RETURN 1 AS item }
            RETURN item } AS v FROM yield_probe MATCH (n:N)',
        'SELECT EXISTS { MATCH (m:Single) CALL { CALL (n,m) { FILTER n.k=m.k RETURN TRUE AS inner_item }
            RETURN inner_item AS item } RETURN item } AS v FROM yield_probe MATCH (n:N)',
        'SELECT EXISTS { MATCH (m:Single) CALL { MATCH (n:Single),(p:N) RETURN * }
            YIELD p RETURN p } AS v FROM yield_probe MATCH (n:N)',
        'MATCH (n:N) RETURN CAST(n.k AS INT) AS a NEXT RETURN EXISTS { MATCH (m:Single)
            CALL { FILTER a=1 RETURN TRUE AS item } RETURN item } AS v',
        'MATCH (n:N) OPTIONAL MATCH (miss:Missing) RETURN miss,n NEXT RETURN EXISTS {
            MATCH (m:Single) CALL { FILTER miss IS NULL AND m.k=n.k RETURN TRUE AS item } RETURN item } AS v',
        'SELECT EXISTS { MATCH (m:Single) CALL { FILTER PATH_LENGTH(p)=0 AND n.k=m.k RETURN TRUE AS item }
            RETURN item } AS v FROM yield_probe MATCH p=(n:N)'
    ] LOOP
        SELECT array_agg(v ORDER BY v) INTO hit FROM gql.request(q) AS t(v boolean);
        ASSERT hit IS NOT DISTINCT FROM ARRAY[false,false,true],q;
        ASSERT (SELECT count(*) FROM gql.flag(q) WHERE feature_id='GP02') = 1,q;
    END LOOP;
    q := 'SELECT EXISTS { MATCH (m:Single) OPTIONAL CALL { MATCH (n:Single) RETURN n AS item }
        FILTER item IS NULL RETURN TRUE AS v } AS v FROM yield_probe MATCH (n:N)';
    SELECT array_agg(v ORDER BY v) INTO hit FROM gql.request(q) AS t(v boolean);
    ASSERT hit IS NOT DISTINCT FROM ARRAY[false,true,true],q;
    q := 'SELECT EXISTS { MATCH (m:Single) CALL { MATCH (n:Single),(p:N) RETURN * }
        YIELD n RETURN n } AS v FROM yield_probe MATCH (n:N)';
    BEGIN
        PERFORM FROM gql.request(q) AS t(v boolean);
        RAISE EXCEPTION 'implicit fixed import escaped its procedure in %',q;
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'undefined GQL YIELD column "n"',q;
    END;
    -- §§15.2 and 16.3. A MATCH predicate can read its current row
    -- through a procedure, including the procedure's earlier statements.
    FOR test IN SELECT * FROM (VALUES
        ('MATCH (n:N) WHERE EXISTS { MATCH (m:Single) CALL { FILTER n.k=m.k RETURN 1 AS item }
            RETURN item }', ARRAY[1]),
        ('MATCH (n:N WHERE EXISTS { MATCH (m:Single) CALL { FILTER n.k=m.k RETURN 1 AS item }
            RETURN item })', ARRAY[1]),
        ('MATCH (b:Single) MATCH (n:N) WHERE EXISTS { MATCH (m:Single)
            CALL { FILTER n.k=m.k AND b.k=m.k RETURN 1 AS item } RETURN item }
            MATCH (later:N) WHERE later.k=n.k', ARRAY[1]),
        ('MATCH (n:N) WHERE EXISTS { MATCH (m:Single) CALL (n,m) { FILTER n.k=m.k RETURN 1 AS item }
            RETURN item }', ARRAY[1]),
        ('MATCH (n:N) WHERE EXISTS { MATCH (m:Single) CALL { MATCH (n:Single) RETURN 1 AS item }
            RETURN item }', ARRAY[1]),
        ('MATCH (n:N) WHERE EXISTS { MATCH (m:Single) CALL () { MATCH (n:Single) RETURN 1 AS item }
            RETURN item }', ARRAY[1,2,3]),
        ('MATCH (n:N) WHERE EXISTS { MATCH (m:Single) CALL {
            CALL { FILTER n.k=m.k RETURN 1 AS x } RETURN x AS item } RETURN item }', ARRAY[1]),
        ('MATCH (n:N) WHERE EXISTS { MATCH (m:Single) CALL {
            CALL (n,m) { FILTER n.k=m.k RETURN 1 AS x } RETURN x AS item } RETURN item }', ARRAY[1]),
        ('MATCH (n:N) WHERE EXISTS { MATCH (m:Single) CALL {
            SELECT 1 AS item FROM { SELECT 1 AS n } WHERE n=1 } RETURN item }', ARRAY[1,2,3]),
        ('MATCH (n:N) WHERE CASE WHEN FALSE THEN EXISTS { MATCH (m:Single) CALL {
            FILTER n.k=m.k RETURN 1/0 AS item } RETURN item LIMIT 1 } ELSE TRUE END', ARRAY[1,2,3]),
        ('MATCH (n:N) WHERE EXISTS { MATCH (m:Missing) CALL {
            FILTER n.k=1 RETURN 1/0 AS item } RETURN item }', ARRAY[]::int[]),
        ('MATCH (n:N) WHERE EXISTS { MATCH (m:Single) OPTIONAL CALL {
            MATCH (n:Single) RETURN 1 AS item } FILTER item IS NULL RETURN TRUE AS v }', ARRAY[2,3]),
        ('MATCH (n:N) WHERE EXISTS { MATCH (m:Single) CALL {
            FILTER n.k=m.k RETURN TRUE AS x
            NEXT RETURN x AS item UNION ALL RETURN x AS item } RETURN item }', ARRAY[1]),
        ('MATCH (n:N) WHERE EXISTS { MATCH (m:Single) CALL {
            RETURN FALSE AS item LIMIT 0 OTHERWISE FILTER n.k=m.k RETURN TRUE AS item }
            RETURN item }', ARRAY[1]),
        ('MATCH (n:N) WHERE EXISTS { MATCH (m:Single) CALL {
            VALUE picked = n.k FILTER picked=m.k RETURN TRUE AS item } RETURN item }', ARRAY[1]),
        ('MATCH (n:N) WHERE EXISTS { MATCH (m:Single) CALL {
            VALUE n = 1 FILTER n=1 RETURN TRUE AS item } RETURN item }', ARRAY[1,2,3])
    ) cases(prefix,want) LOOP
        q := test.prefix || ' RETURN CAST(n.k AS INT) AS v';
        ASSERT ARRAY(SELECT v FROM gql.request(q) AS t(v int) ORDER BY v) = test.want,q;
    END LOOP;
    FOR test IN SELECT * FROM (VALUES
        ('MATCH (n:N) WHERE EXISTS { MATCH (m:Single) CALL {
            FILTER later.k=m.k RETURN 1 AS item } RETURN item } MATCH (later:N)', 'later'),
        ('MATCH (n:N) WHERE EXISTS { MATCH (m:Single) CALL () {
            FILTER n.k=1 RETURN 1 AS item } RETURN item }', 'n')
    ) cases(prefix,missing) LOOP
        q := test.prefix || ' RETURN CAST(n.k AS INT) AS v';
        BEGIN
            PERFORM FROM gql.request(q) AS t(v int);
            RAISE EXCEPTION 'out-of-scope name accepted in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM = format('undefined GQL variable "%s"',test.missing),q;
        END;
    END LOOP;
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.request('DROP GRAPH yield_probe');
END $implicit_overlap$;

-- §15.1 SR 9 in Cor.1 protects the whole incoming record before scope restriction.
DO $call_result_conflicts$
DECLARE
    stmt text;
    flags boolean[];
BEGIN
    PERFORM gql.request('CREATE GRAPH call_check ANY');
    PERFORM gql.request('SESSION SET GRAPH call_check');
    PERFORM gql.request('INSERT (:N&Single {k:1}),(:N {k:2}),(:N {k:3})');
    FOREACH stmt IN ARRAY ARRAY[
        'SELECT EXISTS { MATCH (m:Single) CALL () { RETURN 1 AS n }
         RETURN n AS item } AS v FROM call_check MATCH (n:N)',
        'SELECT EXISTS { MATCH (m:Single) CALL (m) { RETURN 1 AS n }
         RETURN n AS item } AS v FROM call_check MATCH (n:N)',
        'SELECT EXISTS { MATCH (m:Single) OPTIONAL CALL () { RETURN 1 AS n }
         RETURN n AS item } AS v FROM call_check MATCH (n:N)',
        'SELECT EXISTS { MATCH (m:Missing) CALL () { RETURN 1 AS n }
         RETURN n AS item } AS v FROM call_check MATCH (n:N)',
        'MATCH (n:N) RETURN n.k AS a NEXT RETURN EXISTS { MATCH (m:Single)
         CALL () { RETURN 1 AS a } RETURN a AS item } AS v',
        'SELECT EXISTS { MATCH (m:Single) CALL () { RETURN 1 AS p }
         RETURN p AS item } AS v FROM call_check MATCH p=(n:N)',
        'SELECT EXISTS { MATCH (m:Single) CALL () { RETURN 1 AS n }
         RETURN n AS item NEXT RETURN item } AS v FROM call_check MATCH (n:N)'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(stmt) AS t(v boolean);
            RAISE EXCEPTION 'accepted a conflicting fixed name in %',stmt;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM LIKE 'GQL CALL output "%" conflicts with an input column', SQLERRM;
        END;
    END LOOP;
    stmt := 'SELECT EXISTS { MATCH (m:Single) CALL () {
         CALL () { RETURN 1 AS n } RETURN n AS item } RETURN item } AS v FROM call_check MATCH (n:N)';
    SELECT array_agg(v ORDER BY v) INTO flags FROM gql.request(stmt) AS t(v boolean);
    ASSERT flags = ARRAY[true,true,true],stmt;
    stmt := 'SELECT EXISTS { MATCH (m:Single) CALL () { MATCH (n:Single) RETURN n AS item }
         RETURN item } AS v FROM call_check MATCH (n:N)';
    SELECT array_agg(v ORDER BY v) INTO flags FROM gql.request(stmt) AS t(v boolean);
    ASSERT flags = ARRAY[true,true,true],stmt;
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.request('DROP GRAPH call_check');
END $call_result_conflicts$;

-- GQ12 makes the number of rows in a projected EXISTS observable.
-- GQ15 uses a partition even when the grouping list is empty.
DO $return_partitions$
BEGIN
    ASSERT (SELECT count(*)=3 AND bool_and(a AND NOT b AND NOT c AND d)
        FROM gql.request('MATCH (n:N) RETURN
          EXISTS { MATCH (m:N) RETURN COUNT(n) AS c OFFSET 2 } AS a,
          EXISTS { MATCH (m:N) RETURN COUNT(n) AS c OFFSET 3 } AS b,
          EXISTS { MATCH (m:N) RETURN DISTINCT MIN(n) AS lo OFFSET 1 } AS c,
          EXISTS { MATCH (m:N) RETURN DISTINCT MIN(n) AS lo,MAX(m) AS hi OFFSET 2 } AS d')
          t(a boolean,b boolean,c boolean,d boolean));
    ASSERT (SELECT lo IS NULL AND c=0 FROM gql.request(
        'MATCH (n:Missing) RETURN MIN(n) AS lo,COUNT(*) AS c GROUP BY ()')
        t(lo gql.typed_node_value,c bigint));
END $return_partitions$;

-- A compacted CASE may reuse a representative for equal computation
-- shapes. A later projection still has to respect every fixed record.
DO $return_aliases$
DECLARE
    body text;
    q text;
    detail text;
    arm text;
BEGIN
    FOREACH body IN ARRAY ARRAY[
        'RETURN TRUE AS %s',
        'RETURN 1+2 AS %s',
        'RETURN COUNT(*) AS %s',
        'MATCH (m:N) RETURN COUNT(*) AS %s',
        'MATCH (m:N) RETURN m AS %s',
        'MATCH (m:N) RETURN EXISTS { RETURN TRUE AS %s } AS hit'
    ] LOOP
        arm := 'WHEN EXISTS { '||format(body,'ok')||' } THEN TRUE ';
        q := 'MATCH (n:N) RETURN CASE '||repeat(arm,520)||
            'WHEN EXISTS { '||format(body,'other')||' } THEN TRUE ELSE FALSE END AS v';
        ASSERT (SELECT count(*)=3 AND bool_and(v) FROM gql.request(q) t(v boolean)),body;
        q := replace(q,'AS other',CASE WHEN body LIKE '%EXISTS%' THEN 'AS m' ELSE 'AS n' END);
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position)=
            ARRAY['GA04@1']||ARRAY(SELECT 'GA04@'||(strpos(q,'MATCH (m:N)')+i*length(arm))
                                   FROM generate_series(0,520) i
                                   WHERE starts_with(body,'MATCH ') ORDER BY i),body;
        BEGIN
            PERFORM FROM gql.request(q) t(v boolean);
            RAISE EXCEPTION 'shared alias escaped RETURN validation in %',body;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM LIKE 'GQL RETURN name % conflicts with a fixed outer binding'
                AND detail='Status: error: syntax error or access rule violation',body;
        END;
    END LOOP;
END $return_aliases$;

-- §5.3.2.4. Compare both parenthesizations with the implicit grouping.
-- Use PostgreSQL for the independent arithmetic and truth tables. The
-- operands avoid inexact division in both orders. XOR belongs to GE07.
DO $operator_order$
DECLARE
    op text;
    op2 text;
    terms text[];
    arg text;
    lhs text;
    rhs text;
    grouped text;
    a text;
    b text;
    c text;
    n numeric;
    expected numeric;
    answer boolean;
    truth boolean;
    actual text;
BEGIN
    FOREACH op IN ARRAY ARRAY['+','-','*','/'] LOOP
        FOREACH op2 IN ARRAY ARRAY['+','-','*','/'] LOOP
            lhs := format('(24 %s 6) %s 2',op,op2);
            rhs := format('24 %s (6 %s 2)',op,op2);
            grouped := CASE WHEN op IN ('+','-') AND op2 IN ('*','/') THEN rhs ELSE lhs END;
            terms := ARRAY[format('24 %s 6 %s 2',op,op2),lhs,rhs];
            FOREACH arg IN ARRAY terms LOOP
                EXECUTE 'SELECT '||replace(CASE WHEN arg=terms[1] THEN grouped ELSE arg END,'24','24.0')
                    INTO STRICT expected;
                SELECT v INTO STRICT n FROM gql.request('RETURN '||arg||' AS v') t(v numeric);
                ASSERT n IS NOT DISTINCT FROM expected, arg;
            END LOOP;
        END LOOP;
    END LOOP;
    FOREACH op IN ARRAY ARRAY['AND','OR','XOR'] LOOP
        FOREACH op2 IN ARRAY ARRAY['AND','OR','XOR'] LOOP
            FOR a,b,c IN SELECT x,y,z FROM unnest(ARRAY['TRUE','FALSE','UNKNOWN']) x,
                unnest(ARRAY['TRUE','FALSE','UNKNOWN']) y, unnest(ARRAY['TRUE','FALSE','UNKNOWN']) z LOOP
                lhs := format('(%s %s %s) %s %s',a,op,b,op2,c);
                rhs := format('%s %s (%s %s %s)',a,op,b,op2,c);
                grouped := CASE WHEN op<>'AND' AND op2='AND' THEN rhs ELSE lhs END;
                terms := ARRAY[format('%s %s %s %s %s',a,op,b,op2,c),lhs,rhs];
                FOREACH arg IN ARRAY terms LOOP
                    actual := CASE WHEN arg=terms[1] THEN grouped ELSE arg END;
                    EXECUTE 'SELECT '||replace(replace(actual,'UNKNOWN','NULL::boolean'),'XOR','<>')
                        INTO STRICT truth;
                    SELECT v INTO STRICT answer FROM gql.request('RETURN '||arg||' AS v') t(v boolean);
                    ASSERT answer IS NOT DISTINCT FROM truth, arg;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT (SELECT v FROM gql.request(
        'RETURN NOT 2 + 3 * 4 = 20 AND (2 + 3) * 4 = 20 AS v') t(v boolean));
    ASSERT (SELECT v FROM gql.request(
        'RETURN NOT UNKNOWN IS TRUE AND (NOT UNKNOWN) IS UNKNOWN AS v') t(v boolean));
    ASSERT (SELECT v FROM gql.request(
        $$RETURN 'a' || 'b' || 'c' = 'abc' AND 'abc' = 'a' || ('b' || 'c') AS v$$) t(v boolean));
END $operator_order$;

-- §5.3.2.4. Evaluate the same operator tree through the scalar, WHERE
-- and element predicate parsers. PostgreSQL supplies the typed oracle.
DO $predicate_order$
DECLARE
    op text;
    expr text;
    term text;
    form text;
    stmt text;
    expected int[];
    observed int[];
    expected_values boolean[];
    actual_values boolean[];
    nterms int;
    goal int;
    item gql.property_scalar;
BEGIN
    PERFORM gql.request('CREATE GRAPH order_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH order_probe');
    PERFORM gql.request('INSERT (:W {k:1}),(:W {k:2}),(:W {k:3})');
    FOREACH op IN ARRAY ARRAY['=', '<>', '<', '<=', '>', '>='] LOOP
        FOREACH expr IN ARRAY ARRAY[
            'NOT -v + 2 * 3 @ 4 IS TRUE AND v = 2 OR v = 3',
            '(NOT (-v + 2) * 3 @ 4) IS TRUE AND (v = 2 OR v = 3)',
            'NOT (v - 2 - 1 @ 0 OR v = 2) AND v < 3',
            '(v - (2 - 1) @ 0 OR v = 2) AND v < 3',
            'NOT v @ 2 IS UNKNOWN AND (v + 2 * 2 = 5 OR v = 3)',
            'NOT (v @ 2 AND v < 3) IS NOT FALSE OR v = 1',
            'v @ 2 OR v = 2 AND v > 1 OR v = 3 AND v = 1',
            '(v @ 2 OR v = 2) AND (v > 1 OR v = 3) AND v = 1'
        ] LOOP
            expr := replace(expr,'@',op);
            EXECUTE format('SELECT array_agg(v ORDER BY v) FILTER (WHERE t),
                             array_agg(t ORDER BY v)
                             FROM (SELECT v, (%s) AS t FROM generate_series(1,3) v) s',expr)
                INTO STRICT expected,expected_values;
            term := replace(expr,'v','w.k');
            stmt := format('MATCH (w:W) RETURN w.k AS k, %s AS ok',term);
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(stmt) ORDER BY character_position,feature_id)=ARRAY['GA04@1'],stmt;
            SELECT array_agg(ok ORDER BY n) INTO actual_values
                FROM gql.request(stmt) t(k gql.property_scalar,ok boolean)
                LEFT JOIN generate_series(1,3) n ON k = gql.pack_exact_scalar(n);
            ASSERT actual_values IS NOT DISTINCT FROM expected_values, stmt;
            FOREACH form IN ARRAY ARRAY[
                'MATCH (w:W) WHERE %s RETURN w.k AS k',
                'MATCH (w:W WHERE %s) RETURN w.k AS k'
            ] LOOP
                stmt := format(form, term);
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(stmt) ORDER BY character_position,feature_id)=ARRAY['GA04@1'],stmt;
                SELECT array_agg(n ORDER BY n) INTO observed FROM gql.request(stmt) t(k gql.property_scalar)
                    LEFT JOIN generate_series(1,3) n ON k = gql.pack_exact_scalar(n);
                ASSERT observed IS NOT DISTINCT FROM expected, stmt;
            END LOOP;
            -- A different constant on each occurrence must survive
            -- sharing a plan for the subqueries.
            FOREACH form IN ARRAY ARRAY['EXISTS { %s }', 'EXISTS (%s)',
                'EXISTS { MATCH %s RETURN TRUE AS hit }'] LOOP
                stmt := format('RETURN %s AS a, %s AS b, %s AS c',
                    format(form,'(w:W) WHERE w.k=1 AND ('||term||')'),
                    format(form,'(w:W) WHERE w.k=2 AND ('||term||')'),
                    format(form,'(w:W) WHERE w.k=3 AND ('||term||')'));
                -- Only the explicit MATCH has a binding table in the written syntax.
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(stmt)
                             ORDER BY character_position)=
                    CASE WHEN strpos(form,'MATCH ')>0 THEN
                        ARRAY(SELECT 'GA04@'||strpos(stmt,'MATCH (w:W) WHERE w.k='||i)
                              FROM generate_series(1,3) i ORDER BY i)
                    ELSE ARRAY[]::text[] END,stmt;
                SELECT ARRAY[a,b,c] INTO STRICT actual_values
                    FROM gql.request(stmt) t(a boolean,b boolean,c boolean);
                ASSERT actual_values IS NOT DISTINCT FROM expected_values, stmt;
            END LOOP;
        END LOOP;
    END LOOP;
    -- Cross expression capture thresholds with a low-precedence suffix
    -- and a parenthesized product. The two groupings give different rows.
    FOREACH nterms IN ARRAY ARRAY[1,31,32,33,511,512,513,600] LOOP
        FOREACH expr IN ARRAY ARRAY[
            'w.k'||repeat(' + 2 * 3 - 5', nterms),
            '(w.k'||repeat(' + 2 - 1', nterms)||') * 2'
        ] LOOP
            goal := 2+nterms;
            IF left(expr,1) = '(' THEN goal := 2*goal; END IF;
            stmt := format('MATCH (w:W) WHERE %s = %s AND (FALSE OR TRUE) RETURN w.k AS k',
                           expr,goal);
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(stmt) ORDER BY character_position,feature_id)=ARRAY['GA04@1'],stmt;
            SELECT k INTO STRICT item FROM gql.request(stmt) t(k gql.property_scalar);
            ASSERT item = gql.pack_exact_scalar(2),left(stmt,120);
        END LOOP;
    END LOOP;
    -- §20.23 recomposes NFC operands at the join. U+0301 alone is NFD
    -- but the resulting U+00E9 is not. The test applies to the whole string.
    stmt := $$RETURN NOT 'e' || '\u0301' IS NFD NORMALIZED AND
                     ('e' || '\u0301') IS NFC NORMALIZED AND
                     ('a' || 'b') IS NOT NULL AS ok$$;
    ASSERT NOT EXISTS (SELECT FROM gql.flag(stmt)),stmt;
    ASSERT (SELECT ok FROM gql.request(stmt) t(ok boolean)), stmt;
    stmt := 'RETURN SUM(1 + 2 * 3) AS a, SUM((1 + 2) * 3) AS b';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(stmt)),stmt;
    ASSERT (SELECT a=7 AND b=9 FROM gql.request(stmt) t(a numeric,b numeric)),stmt;
    -- Explicit grouping is supplemental.
    stmt := 'MATCH (w:W) '||stmt||' GROUP BY ()';
    ASSERT (SELECT a=21 AND b=27 FROM gql.request(stmt) t(a numeric,b numeric)),stmt;
    FOREACH expr IN ARRAY ARRAY['w.k - w.k * 2', '(w.k - w.k) * 2'] LOOP
        FOREACH form IN ARRAY ARRAY[
            'MATCH (w:W) ORDER BY %s, w.k RETURN w.k AS k',
            'MATCH (w:W) RETURN w.k AS k ORDER BY %s, k'
        ] LOOP
            stmt := format(form,expr);
            IF form LIKE '%RETURN%ORDER BY%' THEN
                -- Grouping nests both references. Only references at
                -- the top level of the sort expression require GQ16.
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(stmt)
                             ORDER BY character_position,feature_id) =
                    CASE WHEN left(expr,1)='('
                         THEN ARRAY['GA04@1','GQ14@38','GA07@39','GA07@45']
                         ELSE ARRAY['GA04@1','GA07@38','GQ14@38','GQ16@38','GA07@44','GQ16@44'] END,stmt;
            ELSE
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(stmt) ORDER BY character_position,feature_id)=ARRAY['GA04@1'],stmt;
            END IF;
            SELECT array_agg(n ORDER BY pos) INTO observed
                FROM ROWS FROM (gql.request(stmt) AS (k gql.property_scalar)) WITH ORDINALITY t(k,pos)
                LEFT JOIN generate_series(1,3) n ON k = gql.pack_exact_scalar(n);
            expected := CASE WHEN left(expr,1)='(' THEN ARRAY[1,2,3] ELSE ARRAY[3,2,1] END;
            ASSERT observed IS NOT DISTINCT FROM expected,stmt;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.request('DROP GRAPH order_probe');
END $predicate_order$;

DO $group_alias_error$
DECLARE
    src text;
BEGIN
    FOREACH src IN ARRAY ARRAY[
        'RETURN COUNT(*) AS c GROUP BY c',
        'MATCH (n:N) RETURN COUNT(*) AS c GROUP BY c',
        'RETURN COUNT(*) + 1 AS c GROUP BY c'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(src) AS t(c bigint);
            RAISE EXCEPTION 'accepted %', src;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.request('MATCH (n:N) RETURN n AS item, COUNT(*) AS c GROUP BY ()')
            AS t(item gql.typed_node_value, c bigint);
        RAISE EXCEPTION 'accepted an ungrouped field';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(NULL, 'RETURN COUNT(*) AS c GROUP BY c') AS t(c bigint);
        RAISE EXCEPTION 'legacy query accepted an aggregate grouping key';
    EXCEPTION WHEN grouping_error THEN NULL;
    END;
    ASSERT (SELECT c = 1 FROM gql.request('RETURN COUNT(*) AS c GROUP BY ()') AS t(c bigint));
END $group_alias_error$;

-- §5.2. The licensed XML recognizer in test/conformance/index.py
-- independently checks these whole programs, including the negatives.
CREATE TEMP TABLE derivation_evidence (
    corpus text, source text, valid boolean, public_accepted boolean, ast text, lexemes text,
    token_value text,
    PRIMARY KEY (corpus, source)
);

DO $grammar_derivation$
DECLARE
    item record;
    ok boolean;
BEGIN
    PERFORM gql.request('SESSION SET GRAPH bag');
    FOR item IN SELECT * FROM (VALUES
        ('MATCH (n) RETURN n IS NULL AS x', true, 1),
        ('MATCH (n) WHERE NOT n IS NULL RETURN TRUE AS x', true, 1),
        ('MATCH (n) OPTIONAL MATCH (m) WHERE FALSE RETURN n IS NULL AS x, m IS NULL AS y', true, 2),
        ('MATCH (n) RETURN EXISTS { MATCH (m) WHERE n IS NOT NULL RETURN m IS NULL AS hit } AS x', true, 1),
        ('MATCH (n) WHERE RETURN TRUE AS x', false, 1),
        ('MATCH (n) OPTIONAL MATCH RETURN n AS x', false, 1),
        ('SESSION CLOSE', true, 0),
        ('SESSION RESET', true, 0),
        ('SESSION RESET PARAMETERS SESSION RESET ALL PARAMETERS', true, 0),
        ('SESSION RESET GRAPH SESSION CLOSE', true, 0),
        ('SESSION RESET PROPERTY GRAPH SESSION RESET ALL PARAMETERS SESSION RESET CHARACTERISTICS', true, 0),
        ('SESSION RESET ALL PARAMETERS SESSION RESET ALL PARAMETERS SESSION CLOSE', true, 0),
        ('SESSION SET GRAPH bag SESSION SET GRAPH bag SESSION RESET GRAPH SESSION RESET GRAPH SESSION CLOSE', true, 0),
        ('RETURN TRUE AS x SESSION CLOSE', true, 0),
        ('RETURN EXISTS { RETURN TRUE AS w } AS x', true, 1),
        ('{ { RETURN TRUE AS x, FALSE AS y } }', true, 2),
        ('RETURN TRUE AS x', true, 1),
        ('RETURN ALL ((TRUE)) AS x', true, 1),
        ('RETURN DISTINCT TRUE AS x, FALSE AS y', true, 2),
        ('RETURN TRUE AS x, FALSE AS y, TRUE AS z', true, 3),
        ('rEtUrN((tRuE)) aS Aa_x2', true, 1),
        ('RETURN (TRUE) AS root0, FALSE AS root_1', true, 2),
        ('return exists { return true as inner_value } as outer_value', true, 1),
        ('RETURN TRUE AS node', true, 1),
        ('RETURN FALSE AS x NEXT RETURN TRUE AS x NEXT RETURN ALL FALSE AS x', true, 1),
        ('RETURN CASE WHEN FALSE THEN TRUE WHEN TRUE THEN UNKNOWN ELSE FALSE END AS hit', true, 1),
        ('RETURN CASE WHEN FALSE THEN TRUE WHEN TRUE THEN UNKNOWN END AS hit', true, 1),
        ('RETURN (UNKNOWN) AS low, ((NULL)) AS later', true, 2),
        ('RETURN COALESCE((NULL), (UNKNOWN), TRUE) AS hit', true, 1),
        ('SESSION', false, 0),
        ('SESSION RESET ALL', false, 0),
        ('SESSION RESET PROPERTY', false, 0),
        ('SESSION RESET GRAPH SESSION SET GRAPH bag', false, 0),
        ('SESSION CLOSE SESSION CLOSE', false, 0),
        ('RETURN', false, 1),
        ('RETURN DISTINCT ALL TRUE AS x', false, 1),
        ('RETURN ((TRUE) AS x', false, 1),
        ('RETURN(TRUE)ASx', false, 1),
        ('RETURN TRUE AS x,', false, 1),
        ('RETURN TRUE AS x,, FALSE AS y', false, 2),
        ('RETURN CASE WHEN TRUE THEN UNKNOWN ELSE END AS hit', false, 1),
        ('RETURN COALESCE(NULL,UNKNOWN,) AS hit', false, 1),
        ('RETURN TRUE AS x NEXT', false, 1)
    ) AS c(src, valid, width)
    LOOP
        ok := true;
        BEGIN
            CASE item.width
                WHEN 0 THEN PERFORM gql.request(item.src);
                WHEN 1 THEN PERFORM FROM gql.request(item.src) t(x boolean);
                WHEN 2 THEN PERFORM FROM gql.request(item.src) t(x boolean, y boolean);
                WHEN 3 THEN PERFORM FROM gql.request(item.src) t(x boolean, y boolean, z boolean);
            END CASE;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ok := false;
        END;
        ASSERT ok = item.valid, item.src;
        IF item.valid THEN
            IF item.src IN ('MATCH (n) RETURN n IS NULL AS x',
                            'MATCH (n) WHERE NOT n IS NULL RETURN TRUE AS x',
                            'MATCH (n) RETURN EXISTS { MATCH (m) WHERE n IS NOT NULL RETURN m IS NULL AS hit } AS x') THEN
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(item.src)
                             ORDER BY character_position,feature_id)=
                    CASE WHEN strpos(item.src,'MATCH (m)')>0
                         THEN ARRAY['GA04@1','GA04@'||strpos(item.src,'MATCH (m)')]
                         ELSE ARRAY['GA04@1'] END,item.src;
            ELSE
                PERFORM FROM gql.flag(item.src);
                ASSERT NOT FOUND OR item.src NOT LIKE 'MATCH (%',item.src;
            END IF;
        END IF;
        INSERT INTO derivation_evidence (corpus, source, valid, public_accepted)
            VALUES ('grammar', item.src, item.valid, ok);
    END LOOP;
    ASSERT (SELECT array_agg(ARRAY[x,y]) = ARRAY[[NULL::boolean,NULL::boolean]]
            FROM gql.request('RETURN (UNKNOWN) AS low, ((NULL)) AS later') t(x boolean,y boolean));
    PERFORM gql.request('SESSION SET GRAPH bag');
END $grammar_derivation$;

CREATE FUNCTION pg_temp.literal_token_spans(text) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_literal_tokens' LANGUAGE C STRICT;

-- §5.2. The XML recognizer checks each literal before combining the
-- complete lexemes in the program derivation. Both recognizers must agree
-- with the same token boundaries, including lexically valid rejections.
DO $literal_derivation$
DECLARE
    item record;
    ok boolean;
    value text;
    spans text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ($q$RETURN 7 AS v$q$, true, 'numeric', '7', 'word:0-6 integer:7-8 word:9-11 word:12-13'),
        ($q$RETURN 1_2_3 AS v$q$, true, 'numeric', '123', 'word:0-6 extended-integer:7-12 word:13-15 word:16-17'),
        ($q$RETURN 123 AS v$q$, true, 'numeric', '123', 'word:0-6 integer:7-10 word:11-13 word:14-15'),
        ($q$RETURN '' AS v$q$, true, 'text', '', 'word:0-6 single-quoted:7-9 word:10-12 word:13-14'),
        ($q$RETURN "" AS v$q$, true, 'text', '', 'word:0-6 double-quoted:7-9 word:10-12 word:13-14'),
        ($q$RETURN 'Ab' AS v$q$, true, 'text', 'Ab', 'word:0-6 single-quoted:7-11 word:12-14 word:15-16'),
        ($q$RETURN "aB" AS v$q$, true, 'text', 'aB', 'word:0-6 double-quoted:7-11 word:12-14 word:15-16'),
        ($q$RETURN 'A B' AS v$q$, true, 'text', 'A B', 'word:0-6 single-quoted:7-12 word:13-15 word:16-17'),
        ($q$RETURN 'A''b' AS v$q$, true, 'text', $value$A'b$value$, 'word:0-6 single-quoted:7-13 word:14-16 word:17-18'),
        ($q$RETURN "A""b" AS v$q$, true, 'text', 'A"b', 'word:0-6 double-quoted:7-13 word:14-16 word:17-18'),
        ($q$RETURN 'A\nb' AS v$q$, true, 'text', E'A\nb', 'word:0-6 single-quoted:7-13 word:14-16 word:17-18'),
        ($q$RETURN '''' AS v$q$, true, 'text', $value$'$value$, 'word:0-6 single-quoted:7-11 word:12-14 word:15-16'),
        ($q$RETURN 7E0 AS v$q$, true, 'float', '7', 'word:0-6 scientific:7-10 word:11-13 word:14-15'),
        ($q$RETURN 1.e-1 AS v$q$, true, 'float', '0.1', 'word:0-6 scientific:7-12 word:13-15 word:16-17'),
        ($q$RETURN .5E+1 AS v$q$, true, 'float', '5', 'word:0-6 scientific:7-12 word:13-15 word:16-17'),
        ($q$RETURN -1_2.5e1 AS v$q$, true, 'float', '-125', 'word:0-6 minus:7-8 scientific:8-15 word:16-18 word:19-20'),
        ($q$RETURN 1__2 AS v$q$, false, 'numeric', NULL, NULL),
        ($q$RETURN 12AS v$q$, false, 'numeric', NULL, NULL),
        ($q$RETURN 1 2 AS v$q$, false, 'numeric', NULL, 'word:0-6 integer:7-8 integer:9-10 word:11-13 word:14-15'),
        ($q$RETURN 1e AS v$q$, false, 'float', NULL, NULL),
        ($q$RETURN 1e+ AS v$q$, false, 'float', NULL, NULL),
        ($q$RETURN 'A\Nb' AS v$q$, false, 'text', NULL, NULL),
        ($q$RETURN 'A' 'b' AS v$q$, false, 'text', NULL, 'word:0-6 single-quoted:7-10 single-quoted:11-14 word:15-17 word:18-19'),
        ($q$RETURN 1 e0 AS v$q$, false, 'float', NULL, 'word:0-6 integer:7-8 word:9-11 word:12-14 word:15-16'),
        ($q$RETURN 1 E 0 AS v$q$, false, 'float', NULL, 'word:0-6 integer:7-8 word:9-10 integer:11-12 word:13-15 word:16-17'),
        ($q$RETURN 1 E -1 AS v$q$, false, 'float', NULL, 'word:0-6 integer:7-8 word:9-10 minus:11-12 integer:12-13 word:14-16 word:17-18')
    ) AS cases(src, valid, carrier, expected, lexemes)
    LOOP
        BEGIN
            spans := pg_temp.literal_token_spans(item.src);
        EXCEPTION WHEN SQLSTATE '42000' THEN
            spans := NULL;
        END;
        ASSERT spans IS NOT DISTINCT FROM item.lexemes, item.src;
        ok := true;
        BEGIN
            CASE item.carrier
                WHEN 'numeric' THEN
                    SELECT v::text INTO STRICT value FROM gql.request(item.src) t(v numeric);
                WHEN 'text' THEN
                    SELECT v INTO STRICT value FROM gql.request(item.src) t(v text);
                WHEN 'float' THEN
                    SELECT v::text INTO STRICT value FROM gql.request(item.src) t(v float8);
            END CASE;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ok := false;
        END;
        ASSERT ok = item.valid, item.src;
        IF ok THEN
            ASSERT value IS NOT DISTINCT FROM item.expected, item.src;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(item.src)), item.src;
        END IF;
        INSERT INTO derivation_evidence (corpus, source, valid, public_accepted)
            VALUES ('literal', item.src, item.valid, ok);
    END LOOP;
END $literal_derivation$;

CREATE FUNCTION pg_temp.quoted_tokens(text) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_quoted_tokens' LANGUAGE C STRICT;

-- §21.2 SR 40–52. The lexer bytes and public result must agree independently.
DO $lexical_derivation$
DECLARE
    item record;
    decoded text;
    actual text;
    ok boolean;
BEGIN
    PERFORM gql.request('CREATE GRAPH lexical_evidence ANY');
    PERFORM gql.request('SESSION SET GRAPH lexical_evidence');
    PERFORM gql.request('INSERT (:`a``b` {`a``b`:7}),(:ab {ab:7}),(:a {a:7})');
    ASSERT pg_temp.quoted_tokens($q$RETURN '' AS v NEXT RETURN 'A' AS v$q$) = ':41';
    FOR item IN SELECT * FROM (VALUES
        ($q$RETURN '\\' AS v$q$, '5c', 'text'),
        ($q$RETURN '\'' AS v$q$, '27', 'text'),
        ($q$RETURN '\"' AS v$q$, '22', 'text'),
        ($q$RETURN '\`' AS v$q$, '60', 'text'),
        ($q$RETURN '\t' AS v$q$, '09', 'text'),
        ($q$RETURN '\b' AS v$q$, '08', 'text'),
        ($q$RETURN '\n' AS v$q$, '0a', 'text'),
        ($q$RETURN '\r' AS v$q$, '0d', 'text'),
        ($q$RETURN '\f' AS v$q$, '0c', 'text'),
        ($q$RETURN '\u0041' AS v$q$, '41', 'text'),
        ($q$RETURN '\U01F600' AS v$q$, 'f09f9880', 'text'),
        ($q$RETURN "\u0061\n" AS v$q$, '610a', 'text'),
        ($q$RETURN 'Ab''c' AS v$q$, '41622763', 'text'),
        ($q$RETURN '' AS v$q$, '', 'text'),
        ($q$RETURN "" AS v$q$, '', 'text'),
        ($q$RETURN "a" AS v$q$, '61', 'text'),
        ($q$RETURN "A""b" AS v$q$, '412262', 'text'),
        ($q$MATCH (n:`a``b`) RETURN n.`a``b` AS v$q$, '616062:616062', 'name'),
        ($q$MATCH (n:`a\u0062`) RETURN n.`ab` AS v$q$, '6162:6162', 'name'),
        ($q$MATCH (n:`a\`b`) RETURN n.`a``b` AS v$q$, '616062:616062', 'name'),
        ($q$MATCH (n:`a`) RETURN n.`a` AS v$q$, '61:61', 'name'),
        ($q$MATCH (n:"ab") RETURN n."ab" AS v$q$, '6162:6162', 'name'),
        ($q$RETURN '\u12' AS v$q$, NULL, 'text'),
        ($q$RETURN '\x' AS v$q$, NULL, 'text')
    ) AS cases(src, expected, carrier)
    LOOP
        BEGIN
            decoded := pg_temp.quoted_tokens(item.src);
        EXCEPTION WHEN SQLSTATE '42000' THEN
            decoded := NULL;
        END;
        ASSERT decoded IS NOT DISTINCT FROM item.expected, item.src;
        ok := true;
        BEGIN
            IF item.carrier = 'text' THEN
                SELECT encode(convert_to(v, 'UTF8'), 'hex') INTO STRICT actual
                    FROM gql.request(item.src) t(v text);
                ASSERT actual = item.expected, item.src;
            ELSE
                SELECT (gql.unpack_numeric_scalar(v)).exact::text INTO STRICT actual
                    FROM gql.request(item.src) t(v gql.property_scalar);
                ASSERT actual = '7', item.src;
            END IF;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ok := false;
        END;
        ASSERT ok = (item.expected IS NOT NULL), item.src;
        IF ok THEN
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(item.src)
                         ORDER BY character_position,feature_id) =
                CASE WHEN item.carrier='name' THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END, item.src;
        END IF;
        INSERT INTO derivation_evidence (corpus, source, valid, public_accepted, token_value)
            VALUES ('lexical', item.src, item.expected IS NOT NULL, ok, decoded);
    END LOOP;
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.request('DROP GRAPH lexical_evidence');
END $lexical_derivation$;

CREATE FUNCTION pg_temp.case_syntax(text) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_case_syntax' LANGUAGE C STRICT;

-- §5.2 and §20.7. Compare the parsed branch structure with the XML
-- derivation and confirm the selected value through the public request.
DO $case_derivation$
DECLARE
    item record;
    shape text;
    value boolean;
    ok boolean;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ($q$RETURN CASE WHEN FALSE THEN FALSE WHEN TRUE THEN TRUE ELSE UNKNOWN END AS v$q$, 'CASE WHEN FALSE THEN FALSE WHEN TRUE THEN TRUE ELSE UNKNOWN END', true),
        ($q$RETURN CASE WHEN FALSE THEN TRUE WHEN UNKNOWN THEN TRUE END AS v$q$, 'CASE WHEN FALSE THEN TRUE WHEN UNKNOWN THEN TRUE END', NULL),
        ($q$RETURN CASE WHEN FALSE THEN TRUE ELSE NULL END AS v$q$, 'CASE WHEN FALSE THEN TRUE ELSE NULL END', NULL),
        ($q$RETURN COALESCE(UNKNOWN,FALSE) AS v$q$, 'COALESCE ( UNKNOWN , FALSE )', false),
        ($q$RETURN COALESCE(NULL,UNKNOWN,TRUE,FALSE) AS v$q$, 'COALESCE ( NULL , UNKNOWN , TRUE , FALSE )', true),
        ($q$RETURN CASE WHEN TRUE THEN TRUE ELSE END AS v$q$, NULL, NULL),
        ($q$RETURN COALESCE() AS v$q$, NULL, NULL),
        ($q$RETURN COALESCE(TRUE) AS v$q$, NULL, NULL),
        ($q$RETURN COALESCE(TRUE,FALSE,) AS v$q$, NULL, NULL)
    ) AS cases(src, ast, expected)
    LOOP
        BEGIN
            shape := pg_temp.case_syntax(item.src);
        EXCEPTION WHEN SQLSTATE '42000' THEN
            shape := NULL;
        END;
        ASSERT shape IS NOT DISTINCT FROM item.ast, item.src;
        ok := true;
        BEGIN
            SELECT v INTO STRICT value FROM gql.request(item.src) t(v boolean);
            ASSERT item.ast IS NOT NULL, item.src;
            ASSERT value IS NOT DISTINCT FROM item.expected, item.src;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ok := false;
            ASSERT item.ast IS NULL, item.src;
        END;
        IF shape IS NOT NULL THEN
            ASSERT NOT EXISTS (SELECT FROM gql.flag(item.src)), item.src;
        END IF;
        INSERT INTO derivation_evidence (corpus, source, valid, public_accepted, ast)
            VALUES ('case', item.src, item.ast IS NOT NULL, ok, shape);
    END LOOP;
END $case_derivation$;

-- §20.7. Connect the required simple-CASE productions and their repeat/
-- option sites to the pre-planning C tree and the public result.
DO $simple_case_derivation$
DECLARE
    item record;
    shape text;
    value boolean;
    ok boolean;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ($q$RETURN CASE TRUE WHEN FALSE, UNKNOWN, TRUE THEN FALSE ELSE UNKNOWN END AS v$q$, 'CASE TRUE WHEN FALSE, UNKNOWN, TRUE THEN FALSE ELSE UNKNOWN END', false),
        ($q$RETURN CASE TRUE WHEN FALSE, TRUE THEN TRUE ELSE FALSE END AS v$q$, 'CASE TRUE WHEN FALSE, TRUE THEN TRUE ELSE FALSE END', true),
        ($q$RETURN CASE FALSE WHEN TRUE THEN TRUE WHEN FALSE THEN FALSE END AS v$q$, 'CASE FALSE WHEN TRUE THEN TRUE WHEN FALSE THEN FALSE END', false),
        ($q$RETURN CASE TRUE WHEN THEN TRUE END AS v$q$, NULL, NULL)
    ) AS cases(src, ast, expected)
    LOOP
        BEGIN
            shape := pg_temp.case_syntax(item.src);
        EXCEPTION WHEN SQLSTATE '42000' THEN
            shape := NULL;
        END;
        ASSERT shape IS NOT DISTINCT FROM item.ast, item.src;
        ok := true;
        BEGIN
            SELECT v INTO STRICT value FROM gql.request(item.src) t(v boolean);
            ASSERT item.ast IS NOT NULL, item.src;
            ASSERT value IS NOT DISTINCT FROM item.expected, item.src;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ok := false;
            ASSERT item.ast IS NULL, item.src;
        END;
        INSERT INTO derivation_evidence (corpus, source, valid, public_accepted, ast)
            VALUES ('simple_case', item.src, item.ast IS NOT NULL, ok, shape);
    END LOOP;
END $simple_case_derivation$;

CREATE FUNCTION pg_temp.pattern_syntax(text) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_pattern_syntax' LANGUAGE C STRICT;

-- §§16.7–8. Distinct endpoint and label sets expose direction and precedence.
DO $pattern_derivation$
DECLARE
    item record;
    shape text;
    actual int[];
    ok boolean;
BEGIN
    PERFORM gql.request('CREATE GRAPH pattern_evidence ANY');
    PERFORM gql.request('SESSION SET GRAPH pattern_evidence');
    PERFORM gql.request('INSERT (:P&A {k:1,z:1,w:3}),(:P&B&C {k:2,z:1,w:3}),
                                (:P&B {k:3,z:2,w:3}),(:P&C {k:4,z:2,w:3})');
    PERFORM gql.request('MATCH (a:P),(b:P) WHERE a.k=1 AND b.k=2 INSERT (a)-[:R {k:7,z:9}]->(b)');
    PERFORM gql.request('MATCH (a:P),(b:P) WHERE a.k=2 AND b.k=3 INSERT (a)-[:R {k:8,z:9}]->(b)');
    PERFORM gql.request('MATCH (a:P),(b:P) WHERE a.k=4 AND b.k=1 INSERT (a)-[:R {k:9,z:8}]->(b)');
    FOR item IN SELECT * FROM (VALUES
        ($q$MATCH (a) RETURN a.k AS v$q$, 'N(a,_,_)', ARRAY[1,2,3,4]),
        ($q$MATCH (a:P) RETURN a.k AS v$q$, 'N(a,P,_)', ARRAY[1,2,3,4]),
        ($q$MATCH (a IS P&A) RETURN a.k AS v$q$, 'N(a,&[P,A],_)', ARRAY[1]),
        ($q$MATCH (a:P&A|B&C) RETURN a.k AS v$q$, 'N(a,|[&[P,A],&[B,C]],_)', ARRAY[1,2]),
        ($q$MATCH (a:(P&A|B)&C) RETURN a.k AS v$q$, 'N(a,&[|[&[P,A],B],C],_)', ARRAY[2]),
        ($q$MATCH (a:P&!C) RETURN a.k AS v$q$, 'N(a,&[P,![C]],_)', ARRAY[1,3]),
        ($q$MATCH (a:P {k:2}) RETURN a.k AS v$q$, 'N(a,P,map[k=2])', ARRAY[2]),
        ($q$MATCH (a:P {k:2,z:1}) RETURN a.k AS v$q$, 'N(a,P,map[k=2,z=1])', ARRAY[2]),
        ($q$MATCH (a:P {k:2,z:1,w:3}) RETURN a.k AS v$q$, 'N(a,P,map[k=2,z=1,w=3])', ARRAY[2]),
        ($q$MATCH (a:P WHERE a.k=3) RETURN a.k AS v$q$, 'N(a,P,where[a.k=3])', ARRAY[3]),
        ($q$MATCH (a:P)-[e:R {k:7,z:9}]->(b:P) RETURN a.k AS v$q$, 'N(a,P,_) E(>,e,R,map[k=7,z=9]) N(b,P,_)', ARRAY[1]),
        ($q$MATCH (a:P)<-[e:R]-(b:P) RETURN a.k AS v$q$, 'N(a,P,_) E(<,e,R,_) N(b,P,_)', ARRAY[1,2,3]),
        ($q$MATCH (a:P)-[e:R]-(b:P) RETURN a.k AS v$q$, 'N(a,P,_) E(-,e,R,_) N(b,P,_)', ARRAY[1,1,2,2,3,4]),
        ($q$MATCH (a:P)-[:R]->(b:P)-[:R]->(c:P) RETURN a.k AS v$q$, 'N(a,P,_) E(>,_,R,_) N(b,P,_) E(>,_,R,_) N(c,P,_)', ARRAY[1,4]),
        ($q$MATCH (a:P)-[e:R WHERE e.k=7]->(b:P) RETURN a.k AS v$q$, 'N(a,P,_) E(>,e,R,where[e.k=7]) N(b,P,_)', ARRAY[1]),
        ($q$MATCH (a:P {k:}) RETURN a.k AS v$q$, NULL, NULL),
        ($q$MATCH (a:P&) RETURN a.k AS v$q$, NULL, NULL),
        ($q$MATCH (a:P)-[e:R](b:P) RETURN a.k AS v$q$, NULL, NULL)
    ) AS cases(src, ast, expected)
    LOOP
        BEGIN
            shape := pg_temp.pattern_syntax(item.src);
        EXCEPTION WHEN SQLSTATE '42000' THEN
            shape := NULL;
        END;
        ASSERT shape IS NOT DISTINCT FROM item.ast, item.src || ': ' || coalesce(shape, 'rejected');
        ok := true;
        BEGIN
            SELECT array_agg((gql.unpack_numeric_scalar(v)).exact::int
                             ORDER BY (gql.unpack_numeric_scalar(v)).exact)
                INTO actual FROM gql.request(item.src) t(v gql.property_scalar);
            ASSERT item.ast IS NOT NULL AND actual IS NOT DISTINCT FROM item.expected, item.src;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ok := false;
            ASSERT item.ast IS NULL, item.src;
        END;
        IF item.ast IS NOT NULL THEN
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(item.src) ORDER BY character_position,feature_id)=ARRAY['GA04@1'], item.src;
        END IF;
        INSERT INTO derivation_evidence (corpus, source, valid, public_accepted, ast)
            VALUES ('pattern', item.src, item.ast IS NOT NULL, ok, shape);
    END LOOP;
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.request('DROP GRAPH pattern_evidence');
END $pattern_derivation$;

CREATE FUNCTION pg_temp.aggregate_syntax(text) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_aggregate_syntax' LANGUAGE C STRICT;

-- §20.9. The ungrouped input is a unit table; no explicit GROUP is used.
DO $aggregate_derivation$
DECLARE
    item record;
    shape text;
    value numeric;
    ok boolean;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ($q$RETURN COUNT(*) AS v$q$, 'COUNT[STAR]', 1),
        ($q$RETURN COUNT(2) AS v$q$, 'COUNT[ALL,2]', 1),
        ($q$RETURN COUNT(ALL 2) AS v$q$, 'COUNT[ALL,2]', 1),
        ($q$RETURN COUNT(DISTINCT 2) AS v$q$, 'COUNT[DISTINCT,2]', 1),
        ($q$RETURN SUM(2+3) AS v$q$, 'SUM[ALL,+[2,3]]', 5),
        ($q$RETURN SUM(ALL 2) AS v$q$, 'SUM[ALL,2]', 2),
        ($q$RETURN SUM(DISTINCT 2) AS v$q$, 'SUM[DISTINCT,2]', 2),
        ($q$RETURN AVG(2) AS v$q$, 'AVG[ALL,2]', 2),
        ($q$RETURN AVG(ALL 2) AS v$q$, 'AVG[ALL,2]', 2),
        ($q$RETURN AVG(DISTINCT 2) AS v$q$, 'AVG[DISTINCT,2]', 2),
        ($q$RETURN MIN(2) AS v$q$, 'MIN[ALL,2]', 2),
        ($q$RETURN MIN(ALL 2) AS v$q$, 'MIN[ALL,2]', 2),
        ($q$RETURN MIN(DISTINCT 2) AS v$q$, 'MIN[DISTINCT,2]', 2),
        ($q$RETURN MAX(2) AS v$q$, 'MAX[ALL,2]', 2),
        ($q$RETURN MAX(ALL 2) AS v$q$, 'MAX[ALL,2]', 2),
        ($q$RETURN MAX(DISTINCT 2) AS v$q$, 'MAX[DISTINCT,2]', 2),
        ($q$RETURN SUM() AS v$q$, NULL, NULL),
        ($q$RETURN SUM(2 AS v$q$, NULL, NULL),
        ($q$RETURN SUM(2,) AS v$q$, NULL, NULL),
        ($q$RETURN SUM(*) AS v$q$, NULL, NULL),
        ($q$RETURN COUNT(DISTINCT *) AS v$q$, NULL, NULL),
        ($q$RETURN COUNT(ALL DISTINCT 2) AS v$q$, NULL, NULL)
    ) AS cases(src, ast, expected)
    LOOP
        BEGIN
            shape := pg_temp.aggregate_syntax(item.src);
        EXCEPTION WHEN SQLSTATE '42000' THEN
            shape := NULL;
        END;
        ASSERT shape IS NOT DISTINCT FROM item.ast, item.src || ': ' || coalesce(shape, 'rejected');
        ok := true;
        BEGIN
            IF item.ast LIKE 'COUNT[%' THEN
                SELECT v INTO STRICT value FROM gql.request(item.src) t(v bigint);
            ELSE
                SELECT v INTO STRICT value FROM gql.request(item.src) t(v numeric);
            END IF;
            ASSERT item.ast IS NOT NULL AND value IS NOT DISTINCT FROM item.expected, item.src;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ok := false;
            ASSERT item.ast IS NULL, item.src;
        END;
        IF item.ast IS NOT NULL THEN
            ASSERT NOT EXISTS (SELECT FROM gql.flag(item.src)), item.src;
        END IF;
        INSERT INTO derivation_evidence (corpus, source, valid, public_accepted, ast)
            VALUES ('aggregate', item.src, item.ast IS NOT NULL, ok, shape);
    END LOOP;
END $aggregate_derivation$;

CREATE FUNCTION pg_temp.expression_syntax(text) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_expression_syntax' LANGUAGE C STRICT;

DO $expression_derivation$
DECLARE
    item record;
    shape text;
    actual text;
    wanted text;
    ok boolean;
    args gql.parameter[] := ARRAY[ROW('p',gql.pack_exact_scalar(7))::gql.parameter,
                                  ROW('ab',gql.pack_exact_scalar(11))::gql.parameter];
BEGIN
    PERFORM gql.request('CREATE GRAPH syntax_evidence ANY');
    PERFORM gql.request('SESSION SET GRAPH syntax_evidence');
    PERFORM gql.request('INSERT (:S {k:7})-[:R {k:11}]->(:T {k:9})');
    FOR item IN SELECT * FROM (VALUES
        ($q$RETURN 1=2 AS v$q$, '=[1,2]', 'false', 'boolean'),
        ($q$RETURN 1<>2 AS v$q$, '<>[1,2]', 'true', 'boolean'),
        ($q$RETURN 1<2 AS v$q$, '<[1,2]', 'true', 'boolean'),
        ($q$RETURN 2>1 AS v$q$, '>[2,1]', 'true', 'boolean'),
        ($q$RETURN 1<=1 AS v$q$, '<=[1,1]', 'true', 'boolean'),
        ($q$RETURN 1>=2 AS v$q$, '>=[1,2]', 'false', 'boolean'),
        ($q$RETURN TRUE IS TRUE AS v$q$, 'IS_TRUE[TRUE]', 'true', 'boolean'),
        ($q$RETURN TRUE IS NOT TRUE AS v$q$, 'IS_NOT_TRUE[TRUE]', 'false', 'boolean'),
        ($q$RETURN FALSE IS FALSE AS v$q$, 'IS_FALSE[FALSE]', 'true', 'boolean'),
        ($q$RETURN FALSE IS NOT FALSE AS v$q$, 'IS_NOT_FALSE[FALSE]', 'false', 'boolean'),
        ($q$RETURN UNKNOWN IS UNKNOWN AS v$q$, 'IS_UNKNOWN[UNKNOWN]', 'true', 'boolean'),
        ($q$RETURN UNKNOWN IS NOT UNKNOWN AS v$q$, 'IS_NOT_UNKNOWN[UNKNOWN]', 'false', 'boolean'),
        ($q$RETURN 'a' IS NORMALIZED AS v$q$, 'NORMALIZED[NFC,S[61]]', 'true', 'boolean'),
        ($q$RETURN '\u00e9' IS NFC NORMALIZED AS v$q$, 'NORMALIZED[NFC,S[c3a9]]', 'true', 'boolean'),
        ($q$RETURN '\u00e9' IS NFD NORMALIZED AS v$q$, 'NORMALIZED[NFD,S[c3a9]]', 'false', 'boolean'),
        ($q$RETURN '\u00e9' IS NFKC NORMALIZED AS v$q$, 'NORMALIZED[NFKC,S[c3a9]]', 'true', 'boolean'),
        ($q$RETURN '\u00e9' IS NFKD NORMALIZED AS v$q$, 'NORMALIZED[NFKD,S[c3a9]]', 'false', 'boolean'),
        ($q$RETURN 'a' IS NOT NORMALIZED AS v$q$, 'NOT[NORMALIZED[NFC,S[61]]]', 'false', 'boolean'),
        ($q$RETURN '\u00e9' IS NOT NFC NORMALIZED AS v$q$, 'NOT[NORMALIZED[NFC,S[c3a9]]]', 'false', 'boolean'),
        ($q$RETURN '\u00e9' IS NOT NFD NORMALIZED AS v$q$, 'NOT[NORMALIZED[NFD,S[c3a9]]]', 'true', 'boolean'),
        ($q$RETURN '\u00e9' IS NOT NFKC NORMALIZED AS v$q$, 'NOT[NORMALIZED[NFKC,S[c3a9]]]', 'false', 'boolean'),
        ($q$RETURN '\u00e9' IS NOT NFKD NORMALIZED AS v$q$, 'NOT[NORMALIZED[NFKD,S[c3a9]]]', 'true', 'boolean'),
        ($q$RETURN TRUE OR FALSE AND FALSE AS v$q$, 'OR[TRUE,AND[FALSE,FALSE]]', 'true', 'boolean'),
        ($q$RETURN (TRUE OR FALSE) AND FALSE AS v$q$, 'AND[(OR[TRUE,FALSE]),FALSE]', 'false', 'boolean'),
        ($q$RETURN NOT TRUE AND FALSE OR TRUE AS v$q$, 'OR[AND[NOT[TRUE],FALSE],TRUE]', 'true', 'boolean'),
        ($q$RETURN CHAR_LENGTH('abc') AS v$q$, 'LEN[S[616263]]', '3', 'integer'),
        ($q$RETURN CHARACTER_LENGTH('') AS v$q$, 'LEN[S[]]', '0', 'integer'),
        ($q$RETURN 'a'||'b'||'c' AS v$q$, '||[||[S[61],S[62]],S[63]]', 'abc', 'text'),
        ($q$RETURN 'a'||('b'||'c') AS v$q$, '||[S[61],(||[S[62],S[63]])]', 'abc', 'text'),
        ($q$RETURN 'a'||'' AS v$q$, '||[S[61],S[]]', 'a', 'text'),
        ($q$RETURN LEFT('abcd',2) AS v$q$, 'LEFT[S[61626364],2]', 'ab', 'text'),
        ($q$RETURN RIGHT('abcd',2) AS v$q$, 'RIGHT[S[61626364],2]', 'cd', 'text'),
        ($q$MATCH (n:S)-[e:R]->(m:T) RETURN n AS v$q$, 'VAR[n]', 'NODE_ID', 'node'),
        ($q$MATCH (n:S)-[e:R]->(m:T) RETURN e AS v$q$, 'VAR[e]', 'EDGE_ID', 'edge'),
        ($q$MATCH (n:S)-[e:R]->(m:T) RETURN e.k AS v$q$, 'PROPERTY[e,k]', '11', 'property'),
        ($q$MATCH (n:S)-[e:R]->(m:T) RETURN CASE n WHEN n THEN TRUE ELSE FALSE END AS v$q$, 'SIMPLE[VAR[n],CASE[=[OPERAND,VAR[n]],TRUE,FALSE]]', 'true', 'boolean'),
        ($q$MATCH (n:S)-[e:R]->(m:T) RETURN CASE n WHEN m THEN TRUE ELSE FALSE END AS v$q$, 'SIMPLE[VAR[n],CASE[=[OPERAND,VAR[m]],TRUE,FALSE]]', 'false', 'boolean'),
        ($q$RETURN $`p` AS v$q$, 'P[p]', '7', 'numeric'),
        ($q$RETURN $"p" AS v$q$, 'P[p]', '7', 'numeric'),
        ($q$RETURN $`a\u0062` AS v$q$, 'P[ab]', '11', 'numeric'),
        ($q$RETURN $`p`+$`ab` AS v$q$, '+[P[p],P[ab]]', '18', 'numeric'),
        ($q$RETURN SESSION_USER AS v$q$, 'USER', 'SESSION_USER', 'text'),
        ($q$RETURN 1< AS v$q$, NULL, NULL, 'boolean'),
        ($q$RETURN 1< =2 AS v$q$, NULL, NULL, 'boolean'),
        ($q$RETURN TRUE IS NOT AS v$q$, NULL, NULL, 'boolean'),
        ($q$RETURN 'a' IS NFC AS v$q$, NULL, NULL, 'boolean'),
        ($q$RETURN CHAR_LENGTH() AS v$q$, NULL, NULL, 'numeric'),
        ($q$RETURN LEFT('abc') AS v$q$, NULL, NULL, 'text'),
        ($q$RETURN 'a'|| AS v$q$, NULL, NULL, 'text'),
        ($q$RETURN CHAR_LENGTH('a',1) AS v$q$, NULL, NULL, 'numeric')
    ) AS cases(src, ast, expected, carrier)
    LOOP
        BEGIN
            shape := pg_temp.expression_syntax(item.src);
        EXCEPTION WHEN SQLSTATE '42000' THEN
            shape := NULL;
        END;
        ASSERT shape IS NOT DISTINCT FROM item.ast, item.src || ': ' || coalesce(shape,'rejected');
        ok := true;
        BEGIN
            CASE item.carrier
                WHEN 'boolean' THEN SELECT v::text INTO STRICT actual FROM gql.request(item.src,args) t(v boolean);
                WHEN 'integer' THEN SELECT v::text INTO STRICT actual FROM gql.request(item.src,args) t(v integer);
                WHEN 'numeric' THEN SELECT v::text INTO STRICT actual FROM gql.request(item.src,args) t(v numeric);
                WHEN 'text' THEN SELECT v INTO STRICT actual FROM gql.request(item.src,args) t(v text);
                WHEN 'node' THEN SELECT (v).id::text INTO STRICT actual FROM gql.request(item.src,args) t(v gql.typed_node_value);
                WHEN 'edge' THEN SELECT (v).id::text INTO STRICT actual FROM gql.request(item.src,args) t(v gql.typed_edge_value);
                WHEN 'property' THEN SELECT (gql.unpack_numeric_scalar(v)).exact::text INTO STRICT actual
                    FROM gql.request(item.src,args) t(v gql.property_scalar);
            END CASE;
            CASE item.expected
                WHEN 'NODE_ID' THEN SELECT id::text INTO STRICT wanted FROM syntax_evidence.nodes WHERE 'S'=ANY(labels);
                WHEN 'EDGE_ID' THEN SELECT id::text INTO STRICT wanted FROM syntax_evidence.edges;
                WHEN 'SESSION_USER' THEN wanted := SESSION_USER::text;
                ELSE wanted := item.expected;
            END CASE;
            ASSERT item.ast IS NOT NULL AND actual IS NOT DISTINCT FROM wanted,
                item.src || ': public=' || coalesce(actual,'NULL') || ', expected=' || coalesce(wanted,'NULL');
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ok := false;
            ASSERT item.ast IS NULL, item.src || ': unexpected public rejection: ' || SQLERRM;
        END;
        IF ok THEN
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(item.src)
                         ORDER BY character_position,feature_id) =
                CASE WHEN item.src LIKE 'MATCH (n:S)-[e:R]->(m:T) RETURN %'
                     THEN ARRAY['GA04@1'] ELSE ARRAY[]::text[] END, item.src;
        END IF;
        INSERT INTO derivation_evidence (corpus, source, valid, public_accepted, ast)
            VALUES ('expression',item.src,item.ast IS NOT NULL,ok,shape);
    END LOOP;
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.request('DROP GRAPH syntax_evidence');
END $expression_derivation$;

CREATE FUNCTION pg_temp.catalog_syntax(text) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_catalog_syntax' LANGUAGE C STRICT;

DO $catalog_derivation$
DECLARE
    item record;
    shape text;
    ok boolean;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ($q$CREATE GRAPH syntax_target ANY$q$, 'CREATE[syntax_target,0,0]', true),
        ($q$CREATE PROPERTY GRAPH syntax_target ANY GRAPH$q$, 'CREATE[syntax_target,0,0]', true),
        ($q$CREATE GRAPH syntax_target TYPED ANY PROPERTY GRAPH$q$, 'CREATE[syntax_target,0,0]', true),
        ($q$CREATE GRAPH syntax_target :: ANY$q$, 'CREATE[syntax_target,0,0]', true),
        ($q$CREATE OR REPLACE GRAPH syntax_target ANY$q$, 'CREATE[syntax_target,0,1]', true),
        ($q$CREATE OR REPLACE PROPERTY GRAPH syntax_target TYPED ANY GRAPH$q$, 'CREATE[syntax_target,0,1]', true),
        ($q$CREATE GRAPH CURRENT_SCHEMA/syntax_target ANY$q$, 'CREATE[syntax_target,0,0]', true),
        ($q$CREATE GRAPH HOME_SCHEMA/syntax_target ANY$q$, 'CREATE[syntax_target,0,0]', true),
        ($q$CREATE GRAPH ./syntax_target ANY$q$, 'CREATE[syntax_target,0,0]', true),
        ($q$CREATE GRAPH `syntax_target` ANY$q$, 'CREATE[syntax_target,0,0]', true),
        ($q$DROP GRAPH syntax_target$q$, 'DROP[syntax_target,0,0]', false),
        ($q$DROP PROPERTY GRAPH /syntax_target$q$, 'DROP[syntax_target,0,0]', false),
        ($q$CREATE GRAPH syntax_target ANY DROP GRAPH syntax_target CREATE GRAPH syntax_target :: ANY$q$, 'CREATE[syntax_target,0,0] DROP[syntax_target,0,0] CREATE[syntax_target,0,0]', true),
        ($q$CREATE GRAPH syntax_target$q$, NULL, false),
        ($q$CREATE PROPERTY syntax_target ANY$q$, NULL, false),
        ($q$CREATE GRAPH syntax_target ANY GRAPH GRAPH$q$, NULL, false),
        ($q$DROP GRAPH syntax_target ANY$q$, NULL, false),
        ($q$CREATE GRAPH syntax_target ANY DROP GRAPH$q$, NULL, false)
    ) AS cases(src, ast, present)
    LOOP
        IF item.src LIKE 'DROP %' THEN
            PERFORM gql.request('CREATE GRAPH syntax_target ANY');
        END IF;
        BEGIN
            shape := pg_temp.catalog_syntax(item.src);
        EXCEPTION WHEN SQLSTATE '42000' THEN
            shape := NULL;
        END;
        ASSERT shape IS NOT DISTINCT FROM item.ast, item.src || ': ' || coalesce(shape,'rejected');
        ok := true;
        BEGIN
            PERFORM gql.request(item.src);
            ASSERT item.ast IS NOT NULL, item.src;
            ASSERT (to_regnamespace('syntax_target') IS NOT NULL)=item.present, item.src;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ok := false;
            ASSERT item.ast IS NULL, item.src;
        END;
        IF ok THEN
            ASSERT NOT EXISTS (SELECT FROM gql.flag(item.src) WHERE feature_id NOT IN ('GC04','GG01')), item.src;
        END IF;
        IF to_regnamespace('syntax_target') IS NOT NULL THEN
            PERFORM gql.request('DROP GRAPH syntax_target');
        END IF;
        INSERT INTO derivation_evidence (corpus, source, valid, public_accepted, ast)
            VALUES ('catalog',item.src,item.ast IS NOT NULL,ok,shape);
    END LOOP;
END $catalog_derivation$;

CREATE FUNCTION pg_temp.sort_syntax(text) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_sort_syntax' LANGUAGE C STRICT;

-- §16.16–17. Compare the XML sort list with the C tree before planning.
DO $sort_derivation$
DECLARE
    item record;
    shape text;
    actual numeric[];
    ok boolean;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ($q$RETURN 1 AS x, 2 AS y ORDER BY x$q$, 'x:ASC'),
        ($q$RETURN 1 AS x, 2 AS y ORDER BY x ASC$q$, 'x:ASC'),
        ($q$RETURN 1 AS x, 2 AS y ORDER BY x ASCENDING$q$, 'x:ASC'),
        ($q$RETURN 1 AS x, 2 AS y ORDER BY x DESC$q$, 'x:DESC'),
        ($q$RETURN 1 AS x, 2 AS y ORDER BY x DESCENDING$q$, 'x:DESC'),
        ($q$RETURN 1 AS x, 2 AS y ORDER BY y DESC, x ASC$q$, 'y:DESC,x:ASC'),
        ($q$RETURN 1 AS x, 2 AS y ORDER BY x, y DESCENDING$q$, 'x:ASC,y:DESC'),
        ($q$RETURN 1 AS x, 2 AS y ORDER BY$q$, NULL),
        ($q$RETURN 1 AS x, 2 AS y ORDER BY x,$q$, NULL),
        ($q$RETURN 1 AS x, 2 AS y ORDER BY x DESC ASC$q$, NULL)
    ) AS cases(src, ast)
    LOOP
        BEGIN
            shape := pg_temp.sort_syntax(item.src);
        EXCEPTION WHEN SQLSTATE '42000' THEN
            shape := NULL;
        END;
        ASSERT shape IS NOT DISTINCT FROM item.ast, item.src;
        ok := true;
        IF shape IS NOT NULL THEN
            SELECT ARRAY[x, y] INTO STRICT actual FROM gql.request(item.src) t(x numeric, y numeric);
            ASSERT actual = ARRAY[1, 2]::numeric[], item.src;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(item.src)), item.src;
        ELSE
            BEGIN
                PERFORM FROM gql.request(item.src) t(x numeric, y numeric);
                RAISE EXCEPTION 'public request accepted invalid sort: %', item.src;
            EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
            END;
            ok := false;
        END IF;
        INSERT INTO derivation_evidence (corpus, source, valid, public_accepted, ast)
            VALUES ('sort', item.src, item.ast IS NOT NULL, ok, shape);
    END LOOP;
END $sort_derivation$;

CREATE FUNCTION pg_temp.arithmetic_syntax(text) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_arithmetic_syntax' LANGUAGE C STRICT;

-- §5.2 and §20.21. Check each pair of dyadic operators with both
-- explicit groupings and with no parentheses. Two equal-value unary
-- cases put the sign on different nodes.
DO $arithmetic_derivation$
DECLARE
    item record;
    source text;
    shape text;
    value numeric;
    ok boolean;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('12+3+2', '+[+[12,3],2]', 17),
        ('(12+3)+2', '+[(+[12,3]),2]', 17),
        ('12+(3+2)', '+[12,(+[3,2])]', 17),
        ('12+3-2', '-[+[12,3],2]', 13),
        ('(12+3)-2', '-[(+[12,3]),2]', 13),
        ('12+(3-2)', '+[12,(-[3,2])]', 13),
        ('12+3*2', '+[12,*[3,2]]', 18),
        ('(12+3)*2', '*[(+[12,3]),2]', 30),
        ('12+(3*2)', '+[12,(*[3,2])]', 18),
        ('12+3/2', '+[12,/[3,2]]', 13.5),
        ('(12+3)/2', '/[(+[12,3]),2]', 7.5),
        ('12+(3/2)', '+[12,(/[3,2])]', 13.5),
        ('12-3+2', '+[-[12,3],2]', 11),
        ('(12-3)+2', '+[(-[12,3]),2]', 11),
        ('12-(3+2)', '-[12,(+[3,2])]', 7),
        ('12-3-2', '-[-[12,3],2]', 7),
        ('(12-3)-2', '-[(-[12,3]),2]', 7),
        ('12-(3-2)', '-[12,(-[3,2])]', 11),
        ('12-3*2', '-[12,*[3,2]]', 6),
        ('(12-3)*2', '*[(-[12,3]),2]', 18),
        ('12-(3*2)', '-[12,(*[3,2])]', 6),
        ('12-3/2', '-[12,/[3,2]]', 10.5),
        ('(12-3)/2', '/[(-[12,3]),2]', 4.5),
        ('12-(3/2)', '-[12,(/[3,2])]', 10.5),
        ('12*3+2', '+[*[12,3],2]', 38),
        ('(12*3)+2', '+[(*[12,3]),2]', 38),
        ('12*(3+2)', '*[12,(+[3,2])]', 60),
        ('12*3-2', '-[*[12,3],2]', 34),
        ('(12*3)-2', '-[(*[12,3]),2]', 34),
        ('12*(3-2)', '*[12,(-[3,2])]', 12),
        ('12*3*2', '*[*[12,3],2]', 72),
        ('(12*3)*2', '*[(*[12,3]),2]', 72),
        ('12*(3*2)', '*[12,(*[3,2])]', 72),
        ('12*3/2', '/[*[12,3],2]', 18),
        ('(12*3)/2', '/[(*[12,3]),2]', 18),
        ('12*(3/2)', '*[12,(/[3,2])]', 18),
        ('12/3+2', '+[/[12,3],2]', 6),
        ('(12/3)+2', '+[(/[12,3]),2]', 6),
        ('12/(3+2)', '/[12,(+[3,2])]', 2.4),
        ('12/3-2', '-[/[12,3],2]', 2),
        ('(12/3)-2', '-[(/[12,3]),2]', 2),
        ('12/(3-2)', '/[12,(-[3,2])]', 12),
        ('12/3*2', '*[/[12,3],2]', 8),
        ('(12/3)*2', '*[(/[12,3]),2]', 8),
        ('12/(3*2)', '/[12,(*[3,2])]', 2),
        ('12/3/2', '/[/[12,3],2]', 2),
        ('(12/3)/2', '/[(/[12,3]),2]', 2),
        ('12/(3/2)', '/[12,(/[3,2])]', 8),
        ('-2*+3', '*[u-[2],u+[3]]', -6),
        ('-(2*3)', 'u-[(*[2,3])]', -6),
        ('++2', NULL, NULL),
        ('2+*3', NULL, NULL),
        ('2/', NULL, NULL),
        ('(1+2', NULL, NULL),
        ('1 2', NULL, NULL)
    ) AS cases(expr, ast, expected)
    LOOP
        source := 'RETURN ' || item.expr || ' AS v';
        BEGIN
            shape := pg_temp.arithmetic_syntax(source);
        EXCEPTION WHEN SQLSTATE '42000' THEN
            shape := NULL;
        END;
        ASSERT shape IS NOT DISTINCT FROM item.ast, source || ' AST: ' || coalesce(shape, 'rejected');
        ok := true;
        BEGIN
            SELECT v INTO STRICT value FROM gql.request(source) t(v numeric);
            ASSERT item.expected IS NOT NULL AND value IS NOT DISTINCT FROM item.expected, source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ok := false;
            ASSERT item.ast IS NULL, source;
        END;
        IF item.ast IS NOT NULL THEN
            ASSERT NOT EXISTS (SELECT FROM gql.flag(source)), source;
        END IF;
        INSERT INTO derivation_evidence (corpus, source, valid, public_accepted, ast)
            VALUES ('arithmetic', source, item.ast IS NOT NULL, ok, shape);
    END LOOP;
END $arithmetic_derivation$;

CREATE FUNCTION pg_temp.character_syntax(text) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_character_syntax' LANGUAGE C STRICT;

-- §5.2 and §20.24. Check the written tokens as well as the effective
-- function, including the implicit NFC and short TRIM defaults.
DO $character_derivation$
DECLARE
    item record;
    shape text;
    value text;
    ok boolean;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ($q$RETURN LEFT('Ab c',2) AS v$q$, $q$LEFT('Ab c',2)$q$, 'Ab', 'word:0-6 word:7-11 punctuation:11-12 single-quoted:12-18 punctuation:18-19 integer:19-20 punctuation:20-21 word:22-24 word:25-26'),
        ($q$RETURN RIGHT('Ab c',2) AS v$q$, $q$RIGHT('Ab c',2)$q$, ' c', 'word:0-6 word:7-12 punctuation:12-13 single-quoted:13-19 punctuation:19-20 integer:20-21 punctuation:21-22 word:23-25 word:26-27'),
        ($q$RETURN UPPER('Ab c') AS v$q$, $q$UPPER('Ab c')$q$, 'AB C', 'word:0-6 word:7-12 punctuation:12-13 single-quoted:13-19 punctuation:19-20 word:21-23 word:24-25'),
        ($q$RETURN UPPER('aB c') AS v$q$, $q$UPPER('aB c')$q$, 'AB C', 'word:0-6 word:7-12 punctuation:12-13 single-quoted:13-19 punctuation:19-20 word:21-23 word:24-25'),
        ($q$RETURN LOWER('Ab c') AS v$q$, $q$LOWER('Ab c')$q$, 'ab c', 'word:0-6 word:7-12 punctuation:12-13 single-quoted:13-19 punctuation:19-20 word:21-23 word:24-25'),
        ($q$RETURN TRIM(' Ab ') AS v$q$, $q$TRIM(' Ab ')$q$, 'Ab', 'word:0-6 word:7-11 punctuation:11-12 single-quoted:12-18 punctuation:18-19 word:20-22 word:23-24'),
        ($q$RETURN NORMALIZE('Ab c') AS v$q$, $q$NORMALIZE('Ab c',NFC)$q$, 'Ab c', 'word:0-6 word:7-16 punctuation:16-17 single-quoted:17-23 punctuation:23-24 word:25-27 word:28-29'),
        ($q$RETURN NORMALIZE('Ab c',NFC) AS v$q$, $q$NORMALIZE('Ab c',NFC)$q$, 'Ab c', 'word:0-6 word:7-16 punctuation:16-17 single-quoted:17-23 punctuation:23-24 word:24-27 punctuation:27-28 word:29-31 word:32-33'),
        ($q$RETURN NORMALIZE('Ab c',NFD) AS v$q$, $q$NORMALIZE('Ab c',NFD)$q$, 'Ab c', 'word:0-6 word:7-16 punctuation:16-17 single-quoted:17-23 punctuation:23-24 word:24-27 punctuation:27-28 word:29-31 word:32-33'),
        ($q$RETURN NORMALIZE('Ab c',NFKC) AS v$q$, $q$NORMALIZE('Ab c',NFKC)$q$, 'Ab c', 'word:0-6 word:7-16 punctuation:16-17 single-quoted:17-23 punctuation:23-24 word:24-28 punctuation:28-29 word:30-32 word:33-34'),
        ($q$RETURN NORMALIZE('Ab c',NFKD) AS v$q$, $q$NORMALIZE('Ab c',NFKD)$q$, 'Ab c', 'word:0-6 word:7-16 punctuation:16-17 single-quoted:17-23 punctuation:23-24 word:24-28 punctuation:28-29 word:30-32 word:33-34'),
        ($q$RETURN UPPER(TRIM(' ab ')) AS v$q$, $q$UPPER(TRIM(' ab '))$q$, 'AB', 'word:0-6 word:7-12 punctuation:12-13 word:13-17 punctuation:17-18 single-quoted:18-24 punctuation:24-25 punctuation:25-26 word:27-29 word:30-31'),
        ($q$RETURN TRIM(UPPER(' ab ')) AS v$q$, $q$TRIM(UPPER(' ab '))$q$, 'AB', 'word:0-6 word:7-11 punctuation:11-12 word:12-17 punctuation:17-18 single-quoted:18-24 punctuation:24-25 punctuation:25-26 word:27-29 word:30-31'),
        ($q$RETURN LEFT('Ab c') AS v$q$, NULL, NULL, 'word:0-6 word:7-11 punctuation:11-12 single-quoted:12-18 punctuation:18-19 word:20-22 word:23-24'),
        ($q$RETURN RIGHT('Ab c',) AS v$q$, NULL, NULL, 'word:0-6 word:7-12 punctuation:12-13 single-quoted:13-19 punctuation:19-20 punctuation:20-21 word:22-24 word:25-26'),
        ($q$RETURN LOWER('x','y') AS v$q$, NULL, NULL, 'word:0-6 word:7-12 punctuation:12-13 single-quoted:13-16 punctuation:16-17 single-quoted:17-20 punctuation:20-21 word:22-24 word:25-26'),
        ($q$RETURN TRIM() AS v$q$, NULL, NULL, 'word:0-6 word:7-11 punctuation:11-12 punctuation:12-13 word:14-16 word:17-18'),
        ($q$RETURN NORMALIZE('a',) AS v$q$, NULL, NULL, 'word:0-6 word:7-16 punctuation:16-17 single-quoted:17-20 punctuation:20-21 punctuation:21-22 word:23-25 word:26-27'),
        ($q$RETURN NORMALIZE('a',NFX) AS v$q$, NULL, NULL, 'word:0-6 word:7-16 punctuation:16-17 single-quoted:17-20 punctuation:20-21 word:21-24 punctuation:24-25 word:26-28 word:29-30')
    ) AS cases(src, ast, expected, lexemes)
    LOOP
        ASSERT pg_temp.literal_token_spans(item.src) = item.lexemes, item.src;
        BEGIN
            shape := pg_temp.character_syntax(item.src);
        EXCEPTION WHEN SQLSTATE '42000' THEN
            shape := NULL;
        END;
        ASSERT shape IS NOT DISTINCT FROM item.ast, item.src || ' AST: ' || coalesce(shape, 'rejected');
        ok := true;
        BEGIN
            SELECT v INTO STRICT value FROM gql.request(item.src) t(v text);
            ASSERT item.expected IS NOT NULL AND value IS NOT DISTINCT FROM item.expected, item.src;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ok := false;
            ASSERT item.ast IS NULL, item.src;
        END;
        IF item.ast IS NOT NULL THEN
            ASSERT NOT EXISTS (SELECT FROM gql.flag(item.src)), item.src;
        END IF;
        INSERT INTO derivation_evidence (corpus, source, valid, public_accepted, ast)
            VALUES ('character', item.src, item.ast IS NOT NULL, ok, shape);
    END LOOP;
END $character_derivation$;

DO $derivation_tokens$
DECLARE
    item record;
    spans text;
BEGIN
    FOR item IN SELECT corpus, source FROM derivation_evidence LOOP
        BEGIN
            spans := pg_temp.literal_token_spans(item.source);
        EXCEPTION WHEN SQLSTATE '42000' THEN
            spans := NULL;
        END;
        UPDATE derivation_evidence SET lexemes = spans
            WHERE corpus = item.corpus AND source = item.source;
    END LOOP;
    ASSERT (SELECT count(*) = 298 FROM derivation_evidence);
END $derivation_tokens$;

CREATE FUNCTION pg_temp.token_occurrences(text, boolean) RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_literal_tokens' LANGUAGE C STRICT;

CREATE TEMP TABLE token_occurrence_evidence AS
    SELECT corpus, source, NULL::text AS tokens FROM derivation_evidence;

DO $token_boundaries$
DECLARE
    item record;
    actual text;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ($q$  RETURN /*é*/ 'é' AS x  $q$, 'c3a9'),
        ($q$	RETURN 'a' AS x
  $q$, '61'),
        ($q$RETURN 'é' AS x /*unterminated$q$, NULL)
    ) AS cases(src, expected)
    LOOP
        BEGIN
            SELECT encode(convert_to(x,'UTF8'),'hex') INTO STRICT actual
                FROM gql.request(item.src) t(x text);
            ASSERT item.expected IS NOT NULL AND actual=item.expected, item.src;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT item.expected IS NULL, item.src;
        END;
        INSERT INTO token_occurrence_evidence (corpus,source) VALUES ('boundary',item.src);
    END LOOP;
END $token_boundaries$;

DO $token_occurrences$
DECLARE
    item record;
    trace text;
BEGIN
    FOR item IN SELECT corpus, source FROM token_occurrence_evidence LOOP
        BEGIN
            trace := pg_temp.token_occurrences(item.source,true);
        EXCEPTION WHEN SQLSTATE '42000' THEN
            trace := NULL;
        END;
        UPDATE token_occurrence_evidence SET tokens=trace
            WHERE corpus=item.corpus AND source=item.source;
    END LOOP;
END $token_occurrences$;

\if :{?token_evidence}
COPY (SELECT * FROM token_occurrence_evidence ORDER BY corpus,source)
    TO :'token_evidence' WITH CSV HEADER;
\endif
DROP TABLE token_occurrence_evidence;

\if :{?derivation_evidence}
COPY (SELECT * FROM derivation_evidence ORDER BY corpus, source)
    TO :'derivation_evidence' WITH CSV HEADER;
\endif
DROP TABLE derivation_evidence;

CREATE TEMP TABLE separator_evidence (
    source text PRIMARY KEY, public_state text, public_value boolean,
    feature text, token_state text, tokens text
);

DO $separator_occurrences$
DECLARE
    item record;
    source text;
    public_state text;
    public_value boolean;
    token_state text;
    trace text;
    feature text;
BEGIN
    PERFORM set_config('pg_gql.allow_double_minus_comments', 'on', true);
    FOR item IN SELECT * FROM (VALUES
        ($q$RETURN/**/TRUE AS v$q$, 'ok', 'mandatory'),
        ($q$/*é*/ RETURN<LF>TRUE AS v /*end*/$q$, 'ok', 'mandatory'),
        ($q$RETURN/*one*//*two*/TRUE AS v$q$, 'ok', 'mandatory'),
        ($q$RETURN/*first<LF>line*/TRUE AS v$q$, 'ok', 'mandatory'),
        ($q$RETURN<TAB>TRUE AS v<CR><LF>$q$, 'ok', 'mandatory'),
        ($q$RETURN//note<LF>TRUE AS v$q$, 'ok', 'GB03'),
        ($q$RETURN--note<CR><LF>TRUE AS v$q$, 'ok', 'GB02'),
        ($q$RETURN TRUE AS v//tail$q$, 'ok', 'GB03-eof'),
        ($q$RETURNTRUE AS v$q$, 'parse-error', 'mandatory'),
        ($q$RETURN 1AS v$q$, 'lex-error', 'mandatory'),
        ($q$RETURN TRUE AS v /*open$q$, 'lex-error', 'mandatory'),
        ($q$RETURN/*a*/TRUE AS v/*/$q$, 'lex-error', 'mandatory')
    ) AS cases(src, outcome, expected_feature)
    LOOP
        source := replace(replace(replace(item.src, '<TAB>', chr(9)), '<CR>', chr(13)), '<LF>', chr(10));
        public_state := '00000';
        public_value := NULL;
        feature := '';
        BEGIN
            SELECT v INTO STRICT public_value FROM gql.request(source) AS t(v boolean);
        EXCEPTION WHEN SQLSTATE '42000' THEN
            public_state := SQLSTATE;
        END;
        ASSERT (item.outcome = 'ok' AND public_state = '00000' AND public_value)
            OR (item.outcome <> 'ok' AND public_state = '42000'), source;
        IF item.outcome = 'ok' THEN
            SELECT coalesce(string_agg(DISTINCT feature_id, ',' ORDER BY feature_id), '')
                INTO feature FROM gql.flag(source) WHERE feature_id IN ('GB02', 'GB03');
            ASSERT feature = replace(item.expected_feature, '-eof', '')
                OR (item.expected_feature = 'mandatory' AND feature = ''), source;
        END IF;
        token_state := '00000';
        trace := NULL;
        BEGIN
            trace := pg_temp.token_occurrences(source,true);
        EXCEPTION WHEN SQLSTATE '42000' THEN
            token_state := SQLSTATE;
        END;
        ASSERT (item.outcome = 'lex-error') = (token_state = '42000'), source;
        INSERT INTO separator_evidence VALUES (source,public_state,public_value,feature,token_state,trace);
    END LOOP;
END $separator_occurrences$;
\if :{?separator_evidence}
COPY (SELECT * FROM separator_evidence ORDER BY source)
    TO :'separator_evidence' WITH CSV HEADER;
\endif
DROP TABLE separator_evidence;

-- §14.10 SR 4 c). RETURN aliases in compound sort keys have the same
-- scope as bare aliases. Hidden bindings stay available without DISTINCT.
DO $compound_return_order$
DECLARE
    q text;
    item record;
    actual numeric[];
    prefix constant text := 'MATCH (n:N) LET k=4-CAST(n.k AS INT) RETURN ';
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('CAST(n.k AS INT)+0 AS k ORDER BY k+0',ARRAY[1,2,3]),
        ('CAST(n.k AS INT)+0 AS k ORDER BY CASE WHEN k>1 THEN k ELSE 4 END',ARRAY[2,3,1]),
        ('CAST(n.k AS INT)+0 AS v ORDER BY k+0',ARRAY[3,2,1]),
        ('CAST(n.k AS INT)+0 AS v ORDER BY CASE WHEN k>1 THEN k ELSE 4 END',ARRAY[2,1,3]),
        ('k ORDER BY k+0 DESC',ARRAY[3,2,1]),
        ('k AS k ORDER BY CASE WHEN k>1 THEN k ELSE 4 END',ARRAY[2,3,1]),
        ('CAST(n.k AS INT)+0 AS n ORDER BY n+0 DESC',ARRAY[3,2,1]),
        ('CAST(n.k AS INT)+0 AS k ORDER BY k-CAST(n.k AS INT),n.k DESC',ARRAY[3,2,1]),
        ('CAST(n.k AS INT)+0 AS k ORDER BY n.k DESC,k+0',ARRAY[3,2,1]),
        ('CAST(n.k AS INT)+0 AS k GROUP BY n ORDER BY k+0 DESC',ARRAY[3,2,1]),
        ('DISTINCT CAST(n.k AS INT)+0 AS k ORDER BY k+0 DESC OFFSET 1 LIMIT 1',ARRAY[2]),
        ('DISTINCT CAST(n.k AS INT)+0 AS k ORDER BY k+0 DESC NEXT RETURN k',ARRAY[3,2,1])
    ) t(body,want) LOOP
        q := prefix||item.body;
        SELECT array_agg(v ORDER BY pos) INTO actual
        FROM ROWS FROM(gql.request(q) AS (v numeric)) WITH ORDINALITY AS t(v,pos);
        ASSERT actual=item.want::numeric[],q||' '||actual::text;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'CAST(n.k AS INT)+0 AS k ORDER BY k+missing',
        'DISTINCT CAST(n.k AS INT)+0 AS k ORDER BY k+CAST(n.k AS INT)'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(prefix||q||' LIMIT 0') t(v numeric);
            RAISE EXCEPTION 'unbound hidden input in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    -- An unchanged element retains its original identity comparison.
    ASSERT (SELECT count(*)=3 FROM gql.request('MATCH (n:N) RETURN n ORDER BY n=n')
            AS t(n gql.typed_node_value));
    ASSERT (SELECT array_agg(v ORDER BY pos)=ARRAY[3,2,1]::numeric[]
            FROM ROWS FROM(gql.request(
                'MATCH (n:N) RETURN n,CAST(n.k AS INT)+0 AS k ORDER BY n=n,k+0 DESC')
                AS (n gql.typed_node_value,v numeric)) WITH ORDINALITY AS t(n,v,pos));
END $compound_return_order$;

-- §14.10 SR 4 c). Preserve graph identity and shadow same-name inputs
-- when an element is renamed. Only the k=1 edge returns to its source.
DO $renamed_element_order$
DECLARE
    q text;
    item record;
    actual numeric[];
    prefix constant text := 'MATCH (n:M)-[e:E]->(b) RETURN ';
BEGIN
    PERFORM gql.request('CREATE GRAPH sort_images ANY');
    PERFORM gql.request('SESSION SET GRAPH sort_images');
    PERFORM gql.request('INSERT (a:M {k:1})-[e:E {k:1}]->(a),(b:M {k:2})-[f:E {k:2}]->(a),(c:M {k:3})-[g:E {k:3}]->(a)');
    FOR item IN SELECT * FROM (VALUES
        ('n AS m','m=m,m.k+0',ARRAY[1,2,3]),
        ('DISTINCT n AS m','CASE m WHEN m THEN 0 ELSE 1 END,m.k',ARRAY[1,2,3]),
        ('DISTINCT n','n IS NULL,n.k+0',ARRAY[1,2,3]),
        ('n AS b','b.k',ARRAY[1,2,3]),
        ('n AS b','b.k+0',ARRAY[1,2,3]),
        ('n AS m','m=b DESC',ARRAY[1,3,2]),
        ('n AS m','CASE m WHEN b THEN 0 ELSE 1 END',ARRAY[1,3,2]),
        ('n AS m','m.k+v',ARRAY[1,2,3]),
        ('DISTINCT n AS m','NULLIF(m,m) IS NULL,m.k+0',ARRAY[1,2,3]),
        ('n AS m','CASE m WHEN IS NULL THEN 1 ELSE 0 END,m.k+0',ARRAY[1,2,3])
    ) t(proj,keyexpr,want) LOOP
        q := prefix||item.proj||',CAST(n.k AS INT)+0 AS v ORDER BY '||item.keyexpr||',v DESC';
        SELECT array_agg(v ORDER BY pos) INTO actual
        FROM ROWS FROM(gql.request(q) AS (m gql.typed_node_value,v numeric)) WITH ORDINALITY AS t(m,v,pos);
        ASSERT actual=item.want::numeric[],q||' '||actual::text;
    END LOOP;
    ASSERT (SELECT array_agg(v ORDER BY pos)=ARRAY[1,3,2]::numeric[]
            FROM ROWS FROM(gql.request(prefix||'n AS m,CAST(n.k AS INT)+0 AS v GROUP BY n,b ORDER BY m=b DESC,v DESC')
                AS (m gql.typed_node_value,v numeric)) WITH ORDINALITY AS s(m,v,pos));
    FOREACH q IN ARRAY ARRAY['m=t DESC','CASE m WHEN t THEN 0 ELSE 1 END','COALESCE(m,t)=t DESC'] LOOP
        SELECT array_agg(v ORDER BY pos) INTO actual
        FROM ROWS FROM(gql.request(prefix||'DISTINCT n AS m,b AS t,CAST(n.k AS INT)+0 AS v ORDER BY '||q||',v DESC')
            AS (m gql.typed_node_value,t gql.typed_node_value,v numeric)) WITH ORDINALITY AS s(m,t,v,pos);
        ASSERT actual=ARRAY[1,3,2]::numeric[],q||' '||actual::text;
    END LOOP;
    ASSERT (SELECT array_agg(v ORDER BY pos)=ARRAY[1,2,3]::numeric[]
            FROM ROWS FROM(gql.request(prefix||'DISTINCT e AS f,CAST(n.k AS INT)+0 AS v ORDER BY f=f,f.k+0')
                AS (f gql.typed_edge_value,v numeric)) WITH ORDINALITY AS s(f,v,pos));
    FOREACH q IN ARRAY ARRAY['n AS m ORDER BY m=1','n AS m ORDER BY m=e','DISTINCT n AS m ORDER BY m=b'] LOOP
        BEGIN
            PERFORM FROM gql.request(prefix||q||' LIMIT 0') t(m gql.typed_node_value);
            RAISE EXCEPTION 'invalid element sort accepted in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.request('DROP GRAPH sort_images');
END $renamed_element_order$;

-- §14.10 SR 4 c), §14.11 GR 3–4. ORDER BY extends a grouped
-- DISTINCT with all grouping names, then removes those private fields.
DO $group_order_fields$
DECLARE
    q text;
    item record;
    actual bigint[];
    prefix text;
BEGIN
    PERFORM gql.request('CREATE GRAPH sort_groups ANY');
    PERFORM gql.request('SESSION SET GRAPH sort_groups');
    PERFORM gql.request('INSERT (a:J {k:1}),(b:J {k:2}),(c:J {k:2}),(d:J {k:3})');
    PERFORM gql.request('INSERT (e:J {k:3}),(f:J {k:3}),(g:J {k:4}),(h:J {k:4})');
    FOREACH prefix IN ARRAY ARRAY[
        'MATCH (n:J) RETURN CAST(n.k AS INT) AS k NEXT ',
        'MATCH (n:J) LET k=CAST(n.k AS INT) '
    ] LOOP
        prefix := prefix||'RETURN DISTINCT COUNT(*) AS c GROUP BY k';
        -- Only the two groups with count 2 collapse without ORDER BY.
        ASSERT (SELECT array_agg(c ORDER BY c)=ARRAY[1,2,3]::bigint[]
                FROM gql.request(prefix) AS t(c bigint));
        FOR item IN SELECT * FROM (VALUES
            ('c',ARRAY[1,2,2,3]),
            ('k',ARRAY[1,2,3,2]),
            ('k DESC',ARRAY[2,3,2,1]),
            ('k+0 OFFSET 1 LIMIT 2',ARRAY[2,3]),
            ('k+0 NEXT RETURN *',ARRAY[1,2,3,2]),
            ('COUNT(*) DESC,k',ARRAY[3,2,2,1])
        ) s(body,want) LOOP
            q := prefix||' ORDER BY '||item.body;
            SELECT array_agg(c ORDER BY pos) INTO actual
            FROM ROWS FROM(gql.request(q) AS (c bigint)) WITH ORDINALITY AS t(c,pos);
            ASSERT actual=item.want::bigint[],q||' '||actual::text;
        END LOOP;
        BEGIN
            PERFORM FROM gql.request(prefix||' ORDER BY k NEXT RETURN k') AS t(k int);
            RAISE EXCEPTION 'grouping field leaked into NEXT in %',prefix;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    PERFORM gql.request('INSERT (a:M {k:1})-[e:E]->(a),(b:M {k:2})-[f:E]->(a),(c:M {k:3})-[g:E]->(a)');
    prefix := 'MATCH (n:M)-[e:E]->(b) RETURN DISTINCT n AS m,CAST(n.k AS INT)+0 AS v GROUP BY n,b ORDER BY ';
    ASSERT (SELECT array_agg(v ORDER BY pos)=ARRAY[1,3,2]::numeric[]
            FROM ROWS FROM(gql.request(prefix||'m=b DESC,v DESC')
                AS (m gql.typed_node_value,v numeric)) WITH ORDINALITY AS t(m,v,pos));
    ASSERT (SELECT array_agg(v ORDER BY pos)=ARRAY[1,2,3]::numeric[]
            FROM ROWS FROM(gql.request(prefix||'b.k+0,n.k')
                AS (m gql.typed_node_value,v numeric)) WITH ORDINALITY AS t(m,v,pos));
    BEGIN
        PERFORM FROM gql.request(prefix||'e LIMIT 0') AS t(m gql.typed_node_value,v numeric);
        RAISE EXCEPTION 'non-grouping field accepted';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    -- Maximum visible heading plus all 64 private grouping names.
    SELECT format('MATCH (n:M) RETURN %s NEXT RETURN DISTINCT %s GROUP BY %s ORDER BY k64 DESC',
                  string_agg('CAST(n.k AS INT) AS k'||i,',' ORDER BY i),
                  string_agg('COUNT(*) AS c'||i,',' ORDER BY i),
                  string_agg('k'||i,',' ORDER BY i)),
           string_agg('c'||i||' bigint',',' ORDER BY i) INTO q,prefix
    FROM generate_series(1,64) AS g(i);
    EXECUTE format('SELECT array_agg(c64) FROM gql.request($1) AS t(%s)',prefix) INTO actual USING q;
    ASSERT actual=ARRAY[1,1,1]::bigint[];
    ASSERT (SELECT count(*)=3 FROM gql.request(q||' NEXT RETURN c1,c64') AS t(c1 bigint,c64 bigint));
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.request('DROP GRAPH sort_groups');
END $group_order_fields$;

-- §14.10 SR 4 c V (Cor. 1), VII. A hidden aggregate participates in
-- DISTINCT before sorting. The final heading contains only public items.
DO $distinct_terminal_aggregate$
DECLARE
    prefix constant text := 'MATCH (n:M)-[e:E]->(b) RETURN DISTINCT ';
    item record;
    q text;
    actual bigint[];
BEGIN
    PERFORM gql.request('CREATE GRAPH sort_aggregates ANY');
    PERFORM gql.request('SESSION SET GRAPH sort_aggregates');
    PERFORM gql.request('INSERT (a:M {k:1})-[e:E {k:3}]->(a),(b:M {k:2})-[f:E {k:1}]->(a),(c:M {k:3})-[g:E {k:2}]->(a)');
    FOR item IN SELECT * FROM (VALUES
        ('COUNT(*) AS z ORDER BY COUNT(e)',ARRAY[1]),
        ('COUNT(*) AS z ORDER BY SUM(CAST(e.k AS INT))',ARRAY[1,1,1]),
        ('COUNT(*) AS z GROUP BY () ORDER BY COUNT(e)',ARRAY[3]),
        ('COUNT(*) AS z GROUP BY n,b ORDER BY COUNT(e)',ARRAY[1,1,1]),
        ('COUNT(*) AS z GROUP BY n ORDER BY COUNT(e) DESC NEXT RETURN *',ARRAY[1,1,1]),
        ('COUNT(*) AS z GROUP BY n ORDER BY MIN(e),MAX(n)',ARRAY[1,1,1]),
        ('COUNT(*) AS z GROUP BY n.k ORDER BY COUNT(e)',ARRAY[1]),
        ('SUM(CAST(n.k AS INT)) AS z ORDER BY SUM(CAST(e.k AS INT))',ARRAY[2,3,1]),
        ('SUM(CAST(n.k AS INT)) AS z ORDER BY AVG(CAST(e.k AS INT)) DESC',ARRAY[1,3,2]),
        ('SUM(CAST(n.k AS INT)) AS z ORDER BY MAX(CAST(e.k AS INT)) OFFSET 1 LIMIT 1',ARRAY[3]),
        ('SUM(CAST(n.k AS INT)) AS z ORDER BY COUNT(DISTINCT e.k),z+0 DESC',ARRAY[3,2,1]),
        ('SUM(CAST(n.k AS INT)) AS z GROUP BY n ORDER BY COUNT(*),MIN(CAST(e.k AS INT))',ARRAY[2,3,1])
    ) s(body,want) LOOP
        q := prefix||item.body;
        SELECT array_agg(z ORDER BY pos) INTO actual
        FROM ROWS FROM(gql.request(q) AS (z bigint)) WITH ORDINALITY AS t(z,pos);
        ASSERT actual=item.want::bigint[],q||' '||actual::text;
    END LOOP;
    -- An explicit group by itself permits an aggregate in ORDER BY.
    ASSERT (SELECT array_agg(z ORDER BY pos)=ARRAY[2,3,1]::numeric[]
            FROM ROWS FROM(gql.request(prefix||'CAST(n.k AS INT)+0 AS z GROUP BY n ORDER BY SUM(CAST(e.k AS INT))')
                AS (z numeric)) WITH ORDINALITY AS t(z,pos));
    FOREACH q IN ARRAY ARRAY[
        'CAST(n.k AS INT)+0 AS z ORDER BY COUNT(e)',
        'COUNT(*) AS z GROUP BY n ORDER BY COUNT(e),b.k'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(prefix||q||' LIMIT 0') AS t(z numeric);
            RAISE EXCEPTION 'invalid aggregate context in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    -- EXISTS sees the cardinality of the extended DISTINCT before OFFSET.
    ASSERT (SELECT hit FROM gql.request('RETURN EXISTS { '||prefix||
        'COUNT(*) AS z GROUP BY n,b ORDER BY COUNT(e) OFFSET 1 } AS hit') AS t(hit boolean));
    ASSERT (SELECT hit FROM gql.request('RETURN EXISTS { '||prefix||
        'COUNT(*) AS z ORDER BY SUM(CAST(e.k AS INT)) OFFSET 1 } AS hit') AS t(hit boolean));
    ASSERT (SELECT count(*)=3 AND bool_and(NOT hit) FROM gql.request('MATCH (n:M) RETURN EXISTS { '||prefix||
        'COUNT(*) AS z ORDER BY SUM(CAST(e.k AS INT)) OFFSET 1 } AS hit') AS t(hit boolean));
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.request('DROP GRAPH sort_aggregates');
END $distinct_terminal_aggregate$;

-- §14.10 SR 4 c VII. The complete aggregate expression, including
-- arithmetic and predicates, is evaluated by the extended RETURN.
DO $compound_terminal_aggregate$
DECLARE
    prefix constant text := 'MATCH (n:M)-[e:E]->(b) RETURN ';
    item record;
    q text;
    actual bigint[];
BEGIN
    PERFORM gql.request('CREATE GRAPH compound_keys ANY');
    PERFORM gql.request('SESSION SET GRAPH compound_keys');
    PERFORM gql.request('INSERT (a:M {k:1})-[e:E {k:3}]->(a),(b:M {k:2})-[f:E {k:1}]->(a),(c:M {k:3})-[g:E {k:2}]->(a)');
    FOR item IN SELECT * FROM (VALUES
        ('COUNT(*) AS z GROUP BY n,b ORDER BY COUNT(e)+1',ARRAY[1,1,1]),
        ('DISTINCT COUNT(*) AS z GROUP BY n,b ORDER BY COUNT(e)+1',ARRAY[1,1,1]),
        ('COUNT(*) AS z GROUP BY () ORDER BY COUNT(e)+1',ARRAY[3]),
        ('SUM(CAST(n.k AS INT)) AS z ORDER BY COUNT(e)+z DESC',ARRAY[3,2,1]),
        ('DISTINCT SUM(CAST(n.k AS INT)) AS z ORDER BY COUNT(e)+z DESC',ARRAY[3,2,1]),
        ('DISTINCT SUM(CAST(n.k AS INT)) AS z ORDER BY COUNT(e)-z',ARRAY[3,2,1]),
        ('DISTINCT SUM(CAST(n.k AS INT)) AS z ORDER BY SUM(CAST(e.missing AS INT))+z,z DESC',ARRAY[3,2,1]),
        ('DISTINCT SUM(CAST(n.k AS INT)) AS z ORDER BY SUM(CAST(e.k AS INT))-0.125,z',ARRAY[2,3,1]),
        ('DISTINCT SUM(CAST(n.k AS INT)) AS z GROUP BY n ORDER BY SUM(CAST(e.k AS INT))+z',ARRAY[2,1,3]),
        ('DISTINCT COUNT(*) AS z ORDER BY SUM(CAST(e.k AS INT))*0+z',ARRAY[1]),
        ('DISTINCT COUNT(*) AS z ORDER BY SUM(CAST(e.k AS INT))>z',ARRAY[1,1]),
        ('DISTINCT COUNT(*) AS z ORDER BY SUM(CAST(e.k AS INT))-z',ARRAY[1,1,1]),
        ('DISTINCT COUNT(*) AS z GROUP BY n ORDER BY SUM(CAST(e.k AS INT))*0+z',ARRAY[1,1,1]),
        ('DISTINCT COUNT(*) AS z ORDER BY SUM(CAST(e.k AS INT))>z OFFSET 1 NEXT RETURN *',ARRAY[1]),
        ('DISTINCT SUM(CAST(n.k AS INT)) AS z ORDER BY COUNT(e)+z DESC,z OFFSET 1 LIMIT 1',ARRAY[2]),
        ('SUM(CAST(n.k AS INT)) AS z GROUP BY n ORDER BY SUM(CAST(e.k AS INT))+z',ARRAY[2,1,3]),
        ('SUM(CAST(n.k AS INT)) AS z ORDER BY SUM(CAST(e.k AS INT))+1',ARRAY[2,3,1]),
        ('SUM(CAST(n.k AS INT)) AS z GROUP BY n ORDER BY MAX(CAST(e.k AS INT))+COUNT(*) DESC',ARRAY[1,3,2]),
        ('SUM(CAST(n.k AS INT)) AS z GROUP BY n ORDER BY COUNT(e)+1,n.k DESC',ARRAY[3,2,1]),
        ('DISTINCT SUM(CAST(n.k AS INT)) AS z GROUP BY n ORDER BY AVG(CAST(e.k AS INT))*2 OFFSET 1 LIMIT 1',ARRAY[3]),
        ('SUM(CAST(n.k AS INT)) AS z GROUP BY n.k ORDER BY COUNT(e)+0 DESC,z+0 DESC NEXT RETURN *',ARRAY[3,2,1]),
        ('DISTINCT COUNT(*) AS z ORDER BY SUM(CAST(e.k AS INT))*0',ARRAY[1]),
        ('DISTINCT COUNT(*) AS z ORDER BY SUM(CAST(e.k AS INT))>1',ARRAY[1,1]),
        ('DISTINCT COUNT(*) AS z ORDER BY SUM(CAST(e.k AS INT))+1',ARRAY[1,1,1])
    ) s(body,want) LOOP
        q := prefix||item.body;
        SELECT array_agg(z ORDER BY pos) INTO actual
        FROM ROWS FROM(gql.request(q) AS (z bigint)) WITH ORDINALITY AS t(z,pos);
        ASSERT actual=item.want::bigint[],q||' '||actual::text;
    END LOOP;
    ASSERT (SELECT hit FROM gql.request('RETURN EXISTS { '||prefix||
        'DISTINCT COUNT(*) AS z ORDER BY SUM(CAST(e.k AS INT))>1 OFFSET 1 } AS hit') AS t(hit boolean));
    ASSERT (SELECT NOT hit FROM gql.request('RETURN EXISTS { '||prefix||
        'DISTINCT COUNT(*) AS z ORDER BY SUM(CAST(e.k AS INT))*0 OFFSET 1 } AS hit') AS t(hit boolean));
    FOREACH q IN ARRAY ARRAY[
        'CAST(n.k AS INT)+0 AS z ORDER BY COUNT(e)+1',
        'COUNT(*) AS z ORDER BY COUNT(e)+n.k'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(prefix||q||' LIMIT 0') AS t(z numeric);
            RAISE EXCEPTION 'invalid aggregate context in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    -- Grouping aliases are available to the aggregate item. An
    -- aggregate RETURN item cannot itself be a grouping alias (Cor. 1).
    ASSERT (SELECT array_agg(z ORDER BY pos)=ARRAY[2,1,3]::numeric[] FROM ROWS FROM(
        gql.request(prefix||'DISTINCT CAST(n.k AS INT)+0 AS z GROUP BY z ORDER BY SUM(CAST(e.k AS INT))+z')
        AS (z numeric)) WITH ORDINALITY AS t(z,pos));
    BEGIN
        PERFORM FROM gql.request(prefix||'DISTINCT COUNT(*) AS z GROUP BY z ORDER BY COUNT(e)+z LIMIT 0')
            AS t(z bigint);
        RAISE EXCEPTION 'an aggregate result became a grouping name';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    ASSERT (SELECT NOT hit FROM gql.request('RETURN EXISTS { '||prefix||
        'DISTINCT COUNT(*) AS z ORDER BY SUM(CAST(e.k AS INT))*0+z OFFSET 1 } AS hit') AS t(hit boolean));
    -- Equal prefixes must remain tied across SQL target list boundaries.
    SELECT string_agg('COUNT(e)+'||i,',' ORDER BY i) INTO q FROM generate_series(1,1699) t(i);
    ASSERT (SELECT array_agg(z ORDER BY pos)=ARRAY[3,2,1]::bigint[] FROM ROWS FROM(
        gql.request(prefix||'DISTINCT SUM(CAST(n.k AS INT)) AS z GROUP BY n ORDER BY '||q||',z DESC')
        AS (z bigint)) WITH ORDINALITY AS t(z,pos));
    ASSERT (SELECT count(*)=2 FROM gql.request(prefix||'DISTINCT COUNT(*) AS z ORDER BY '||
        q||',SUM(CAST(e.k AS INT))>z') t(z bigint));
    ASSERT (SELECT count(*)=1 FROM gql.request(prefix||'DISTINCT COUNT(*) AS z ORDER BY '||
        repeat('COUNT(e)+z,',1699)||'SUM(CAST(e.k AS INT))*0+z') t(z bigint));
    PERFORM gql.request('SESSION SET GRAPH bag');
    PERFORM gql.request('DROP GRAPH compound_keys');
END $compound_terminal_aggregate$;

-- §§4.8.1–2. The source heading carries declared types by position.
-- Each resulting occurrence gets its own inherited SELECT record.
\echo typed correlated SELECT sources
DO $correlated_select_sources$
BEGIN
    ASSERT (SELECT a AND z=2 FROM gql.request($gql$
        SELECT CAST(a AS BOOLEAN) AS a, CAST(z AS DECIMAL(3,0)) AS z
        FROM { SELECT CAST(2 AS DECIMAL(3,0)) AS z, TRUE AS a }
    $gql$) t(a boolean,z numeric)), 'source lookup retains types and producer column positions';

    ASSERT (SELECT hit FROM gql.request($gql$
        SELECT EXISTS { SELECT v FROM { SELECT CAST(NULL AS BOOLEAN) AS v }
                        WHERE v IS NULL } AS hit
        FROM { SELECT TRUE AS v }
    $gql$) t(hit boolean)), 'the closest source supplies the typed null';

    ASSERT (SELECT count(*)=3 AND count(*) FILTER (WHERE hit)=2 FROM gql.request($gql$
        SELECT EXISTS { SELECT m FROM { SELECT TRUE AS m } WHERE x=TRUE } AS hit
        FROM CURRENT_GRAPH { FOR x IN [TRUE,TRUE,FALSE] RETURN x }
    $gql$) t(hit boolean)), 'a correlated result retains both identical input occurrences';
END $correlated_select_sources$;

-- The visible RETURN alias names its producer ordinal after YIELD.
DO $result_column_ordinals$
BEGIN
    ASSERT (SELECT array_agg(prior_key ORDER BY pos)=ARRAY[1,2,3]::numeric[]
                   AND array_agg(other ORDER BY pos)=ARRAY[3,2,1]::numeric[]
        FROM ROWS FROM (gql.request($q$
            FOR x IN [1,2,3] RETURN x+0 AS z,4-x AS a
            NEXT YIELD a AS prior_key,z AS visible
            RETURN visible+0 AS prior_key,prior_key+0 AS other ORDER BY prior_key
        $q$) AS (prior_key numeric,other numeric)) WITH ORDINALITY t(prior_key,other,pos));
    ASSERT (SELECT array_agg(a ORDER BY pos)=ARRAY[4,3,2]::numeric[]
                   AND array_agg(b ORDER BY pos)=ARRAY[1,2,3]::numeric[]
        FROM ROWS FROM (gql.request(
            'FOR x IN [1,2,3] RETURN x+1 AS a,4-x AS b ORDER BY x+1 DESC')
            AS (a numeric,b numeric)) WITH ORDINALITY t(a,b,pos));
END $result_column_ordinals$;

-- Each intermediate sort supplies a different fixed MATCH prefix
-- to its correlated child. The second child uses both visible nodes.
DO $cached_sort_input$
BEGIN
    PERFORM gql.request('CREATE GRAPH cache_prefix_fixture ANY');
    PERFORM gql.request('USE cache_prefix_fixture INSERT (:N {v:1}),(:N {v:2})');
    ASSERT (SELECT ok FROM gql.request($q$
        USE cache_prefix_fixture MATCH (n:N)
        ORDER BY EXISTS { MATCH (m:N) WHERE m.v=n.v AND m.v=2 RETURN TRUE AS hit } DESC LIMIT 1
        MATCH (k:N)
        ORDER BY EXISTS { MATCH (m:N) WHERE m.v=k.v AND m.v=1 AND n.v=2 RETURN TRUE AS hit } DESC LIMIT 1
        MATCH (z:N) WHERE z.v=1 RETURN n.v=2 AND k.v=1 AS ok
    $q$) t(ok boolean));
    PERFORM gql.request('DROP GRAPH cache_prefix_fixture');
END $cached_sort_input$;

-- An imported field and reordered YIELD keep their published types,
-- including the null-extended output of an empty OPTIONAL CALL.
DO $call_heading_types$
BEGIN
    ASSERT (SELECT n=7 AND a='live' AND b=8 FROM gql.request($q$
        RETURN CAST(7 AS INT) AS n NEXT
        CALL (n) { RETURN CAST(n+1 AS INT) AS qty, CAST('live' AS STRING) AS tag }
        YIELD tag AS a,qty AS b RETURN n,a,b
    $q$) t(n int,a text,b int));
    ASSERT (SELECT n=7 AND a IS NULL AND b IS NULL FROM gql.request($q$
        RETURN CAST(7 AS INT) AS n NEXT
        OPTIONAL CALL (n) { RETURN CAST(n+1 AS INT) AS qty, CAST('live' AS STRING) AS tag LIMIT 0 }
        YIELD tag AS a,qty AS b RETURN n,a,b
    $q$) t(n int,a text,b int));
END $call_heading_types$;

SELECT gql.request('DROP GRAPH bag SESSION CLOSE');

-- §§14.11 and 15.1. Preserve producer ordinals with prefix-sharing
-- aliases over two successive renames. RETURN * publishes name order.
DO $yield_column_ordinals$
DECLARE
    result record;
BEGIN
    SELECT * INTO STRICT result FROM gql.request(
        'RETURN 11 AS x, TRUE AS xa, 22 AS y, FALSE AS ya
         NEXT YIELD y AS c2, xa AS a, ya AS a2, x AS c RETURN c2,a,a2,c
         NEXT YIELD c2 AS slot2, a AS flag, c AS slot, a2 AS flag2
         RETURN *') t(flag boolean,flag2 boolean,slot numeric,slot2 numeric);
    ASSERT result.flag IS TRUE AND result.flag2 IS FALSE;
    ASSERT result.slot=11 AND result.slot2=22;

    SELECT * INTO STRICT result FROM gql.request(
        'CALL () { RETURN 11 AS x, TRUE AS xa, 22 AS y, FALSE AS ya }
         YIELD y AS c2, xa AS a, ya AS a2, x AS c
         RETURN *') t(a boolean,a2 boolean,c numeric,c2 numeric);
    ASSERT result.a IS TRUE AND result.a2 IS FALSE;
    ASSERT result.c=11 AND result.c2=22;

    -- Compare full UTF-8 names, including prefixes and the two
    -- distinct spellings of an accented name.
    SELECT * INTO STRICT result FROM gql.request(
        'RETURN 6 AS `𠮷`,3 AS `é`,4 AS `é`,1 AS `a`,2 AS `aa`,5 AS `東`
         NEXT RETURN *') t(a numeric, aa numeric, decomposed numeric,
                           accent numeric, cjk numeric, supplementary numeric);
    ASSERT result.a=1 AND result.aa=2 AND result.decomposed=4
           AND result.accent=3 AND result.cjk=5 AND result.supplementary=6;

    SELECT * INTO STRICT result FROM gql.request(
        'RETURN 6 AS `𠮷`,3 AS `é`,4 AS `é`,1 AS `a`,2 AS `aa`,5 AS `東`
         NEXT YIELD `é` AS accent,`a` AS a,`aa` AS aa,`東` AS cjk,
                    `é` AS decomposed,`𠮷` AS supplementary RETURN *')
        t(a numeric, aa numeric, accent numeric, cjk numeric,
          decomposed numeric, supplementary numeric);
    ASSERT result.a=1 AND result.aa=2 AND result.decomposed=4
           AND result.accent=3 AND result.cjk=5 AND result.supplementary=6;
END $yield_column_ordinals$;

-- §11.2 GR 1 a) ii). A queried TABLE references the completed table.
DO $table_query_fixture$
BEGIN
    PERFORM gql.request('CREATE GRAPH table_query_probe ANY');
    PERFORM gql.request('SESSION SET GRAPH table_query_probe');
    PERFORM gql.request('INSERT (:N {k: 1,rank: 2}),(:N {k: 2,rank: 1}),(:N {k: 3,rank: 3})');
    PERFORM gql.request('SESSION SET TABLE $stored = TABLE { RETURN 1 AS a }
                    SESSION SET TABLE $shared = $stored');
END $table_query_fixture$;

DO $queried_table_rows$
DECLARE
    example record;
    actual jsonb;
    args gql.parameter[] := ARRAY[ROW('p',gql.pack_exact_scalar(2))::gql.parameter];
BEGIN
    FOR example IN SELECT * FROM (VALUES
        ('RETURN TABLE { RETURN 1 AS a } AS t','[{"a":1}]'),
        ('RETURN TABLE { RETURN $p+1 AS a } AS t','[{"a":3}]'),
        ('SELECT TABLE { RETURN $p+1 AS a } AS t','[{"a":3}]'),
        ('RETURN TABLE { SELECT $p+1 AS a } AS t','[{"a":3}]'),
        ('RETURN TABLE { RETURN 1 AS a LIMIT 0 } AS t','[]'),
        ('RETURN TABLE { FILTER FALSE RETURN 1 AS a } AS t','[]'),
        ('RETURN TABLE { FOR item IN [] RETURN 1 AS a } AS t','[]'),
        ('RETURN TABLE { FOR item IN [4,2,3,1,1] RETURN item AS a ORDER BY a OFFSET 1 LIMIT 3 } AS t',
            '[{"a":1},{"a":2},{"a":3}]'),
        ('RETURN TABLE { FOR item IN [3,1,1,2] RETURN item AS a ORDER BY a } AS t',
            '[{"a":1},{"a":1},{"a":2},{"a":3}]'),
        ('RETURN TABLE { FOR rowvar IN TABLE $stored RETURN rowvar.a AS a } AS t','[{"a":1}]'),
        ('RETURN TABLE { SELECT a FROM { USE CURRENT_GRAPH FOR item IN [1,2] RETURN item AS a } ORDER BY a DESC } AS t',
            '[{"a":2},{"a":1}]'),
        ('RETURN TABLE { MATCH (n:N) RETURN CAST(n.k AS INT) AS a ORDER BY n.rank } AS t',
            '[{"a":2},{"a":1},{"a":3}]'),
        ('RETURN TABLE { MATCH (n:Absent) RETURN CAST(n.k AS INT) AS a } AS t','[]'),
        ('RETURN TABLE { OPTIONAL MATCH (n:Absent) RETURN CAST(n.k AS INT) AS a } AS t','[{"a":null}]'),
        ('RETURN TABLE { MATCH (n:N) RETURN COUNT(*) AS "size" GROUP BY () } AS t','[{"size":3}]'),
        ('RETURN TABLE { RETURN $p+1 AS "Number", UPPER(''value'') AS "Text" } AS t',
            '[{"Number":3,"Text":"VALUE"}]'),
        ('RETURN TABLE { RETURN $p+1 AS "column_123456789012345678901234567890123456789012345678901234567890_x",
            UPPER(''value'') AS "column_123456789012345678901234567890123456789012345678901234567890_y" } AS t',
            '[{"column_123456789012345678901234567890123456789012345678901234567890_x":3,
               "column_123456789012345678901234567890123456789012345678901234567890_y":"VALUE"}]')
    ) t(q,rows_value) LOOP
        SELECT t INTO STRICT actual FROM gql.request(example.q,args) r(t jsonb);
        ASSERT actual IS NOT DISTINCT FROM example.rows_value::jsonb,example.q || ' => ' || actual::text;
    END LOOP;
    ASSERT (SELECT v FROM gql.request(
        'RETURN TABLE { RETURN CAST($p+1 AS INT) AS a LIMIT 0 } IS TYPED TABLE {a INT} AS v',
        args) r(v boolean));
    ASSERT (SELECT v FROM gql.request('RETURN TABLE { FOR item IN [1,2.5]
        RETURN item AS a ORDER BY a } IS NOT TYPED TABLE {a INT} AS v') r(v boolean));
    ASSERT (SELECT empty_ok AND mixed_ok FROM gql.request('RETURN
        TABLE { RETURN CAST(1 AS INT) AS a LIMIT 0 } AS empty_ref,
        TABLE { FOR item IN [1,2.5] RETURN item AS a ORDER BY a } AS mixed_ref
        NEXT RETURN empty_ref IS TYPED TABLE {a INT} AS empty_ok,
            mixed_ref IS NOT TYPED TABLE {a INT} AS mixed_ok') r(empty_ok boolean,mixed_ok boolean));
END $queried_table_rows$;

-- §4.13.3. Test every public row, including rows after a valid first row.
DO $table_row_predicates$
BEGIN
    ASSERT (SELECT first_ok AND late_bad AND nested_bad
        FROM gql.request('RETURN
            TABLE { FOR item IN [1,2.5] RETURN item AS a ORDER BY a LIMIT 1 } AS first_ref,
            TABLE { FOR item IN [1,2.5] RETURN item AS a ORDER BY a } AS full_ref
            NEXT RETURN first_ref,full_ref,RECORD {t:full_ref} AS wrapped_ref
            NEXT RETURN first_ref IS TYPED TABLE {a INT} AS first_ok,
                full_ref IS NOT TYPED TABLE {a INT} AS late_bad,
                wrapped_ref IS NOT TYPED RECORD {t TABLE {a INT}} AS nested_bad')
                 r(first_ok boolean,late_bad boolean,nested_bad boolean));
    ASSERT (SELECT empty_ok AND nullable_ok AND required_bad
        FROM gql.request('RETURN
            TABLE { RETURN CAST(NULL AS BOOL) AS k LIMIT 0 } AS empty_ref,
            TABLE { FOR item IN [TRUE,NULL] RETURN CAST(item AS BOOL) AS k ORDER BY k NULLS LAST } AS null_ref
            NEXT RETURN empty_ref IS TYPED TABLE {k BOOL NOT NULL} AS empty_ok,
                null_ref IS TYPED TABLE {k BOOL} AS nullable_ok,
                null_ref IS NOT TYPED TABLE {k BOOL NOT NULL} AS required_bad')
                 r(empty_ok boolean,nullable_ok boolean,required_bad boolean));
END $table_row_predicates$;

DO $table_identity$
BEGIN
    ASSERT (SELECT same AND apart AND one='[{"a":1}]'::jsonb
        FROM gql.request('RETURN TABLE $stored=TABLE $shared AS same_ref,
            TABLE { RETURN 1 AS a }<>TABLE $stored AS other_ref,TABLE $shared AS rows_value')
            r(same boolean,apart boolean,one jsonb));
    ASSERT (SELECT same AND apart AND chosen AND wrap=jsonb_build_object('t','[]'::jsonb)
        FROM gql.request('RETURN TABLE { RETURN 1 AS a LIMIT 0 } AS first_ref,
            TABLE { RETURN 1 AS a LIMIT 0 } AS second_ref
        NEXT RETURN first_ref=first_ref AS same_ref,first_ref<>second_ref AS other_ref,
            CASE first_ref WHEN second_ref THEN FALSE WHEN first_ref THEN TRUE ELSE FALSE END AS chosen_ref,
            RECORD {t:first_ref} AS wrapped_table') r(same boolean,apart boolean,chosen boolean,wrap jsonb));
    ASSERT (SELECT same AND apart AND chosen AND rows_value='[{"a":1},{"a":2},{"a":3}]'::jsonb
        FROM gql.request('RETURN TABLE { FOR item IN [3,2,1] RETURN item AS a ORDER BY a } AS first_ref,
            TABLE { FOR item IN [3,2,1] RETURN item AS a ORDER BY a } AS second_ref
        NEXT RETURN first_ref=first_ref AS same_ref,first_ref<>second_ref AS other_ref,
            CASE second_ref WHEN first_ref THEN FALSE WHEN second_ref THEN TRUE ELSE FALSE END AS chosen_ref,
            first_ref AS rows_value') r(same boolean,apart boolean,chosen boolean,rows_value jsonb));
END $table_identity$;

DO $table_evaluation$
DECLARE
    skipped gql.parameter[] := ARRAY[
        ROW('take',gql.pack_property_scalar(false))::gql.parameter,
        ROW('divisor',gql.pack_exact_scalar(0))::gql.parameter];
    selected gql.parameter[] := ARRAY[
        ROW('take',gql.pack_property_scalar(true))::gql.parameter,
        ROW('divisor',gql.pack_exact_scalar(0))::gql.parameter];
    choose text := 'RETURN CASE WHEN $take THEN TABLE { RETURN 1/$divisor AS a }
        ELSE TABLE { RETURN 7 AS a } END AS t';
BEGIN
    ASSERT (SELECT t='[{"a":7}]'::jsonb FROM gql.request(choose,skipped) r(t jsonb));
    ASSERT (SELECT t='[{"a":7}]'::jsonb FROM gql.request(
        'RETURN CASE WHEN FALSE THEN TABLE { RETURN 1/0 AS a }
            ELSE TABLE { RETURN 7 AS a } END AS t') r(t jsonb));
    ASSERT (SELECT t='[{"a":7}]'::jsonb FROM gql.request(
        'RETURN COALESCE(TABLE { RETURN 7 AS a }, TABLE { RETURN 1/$divisor AS a }) AS t',
        skipped) r(t jsonb));
    BEGIN
        PERFORM t FROM gql.request(choose,selected) r(t jsonb);
        RAISE EXCEPTION 'selected TABLE must propagate division SQLSTATE';
    EXCEPTION WHEN division_by_zero THEN
        NULL;
    END;
    ROLLBACK;
    BEGIN
        PERFORM t FROM gql.request(
            'RETURN TABLE { RETURN 1/$divisor AS a } AS t',selected) r(t jsonb);
        RAISE EXCEPTION 'direct TABLE must propagate division SQLSTATE';
    EXCEPTION WHEN division_by_zero THEN
        NULL;
    END;
    ROLLBACK;
END $table_evaluation$;

SELECT gql.request('DROP GRAPH table_query_probe SESSION CLOSE');

-- §11.2. Both TABLE producers keep their scalar carriers and exposed heading.
DO $table_scalar_carriers$
DECLARE
    example record;
    display_digits integer;
    literal_rows jsonb;
    queried_rows jsonb;
    direct_ok boolean;
    forwarded_ok boolean;
BEGIN
    FOREACH display_digits IN ARRAY ARRAY[1,-3] LOOP
        PERFORM set_config('extra_float_digits',display_digits::text,true);
        FOR example IN SELECT * FROM (VALUES
            ('TRUE','CAST(TRUE AS BOOL)','BOOL','STRING','true'),
            ('''plain text''','CAST(''plain text'' AS STRING)','STRING','BOOL','plain text'),
            ('1','CAST(1 AS INT)','INT','BOOL','1'),
            ('1.250','CAST(1.250 AS DECIMAL(5,3))','DECIMAL(5,3)','FLOAT','1.250'),
            ('1.2345678901234567e0','CAST(1.2345678901234567e0 AS FLOAT)','FLOAT','DECIMAL(18,16)',
                '1.2345678901234567')
        ) r(literal_value,queried_value,expected_type,wrong_type,expected_value) LOOP
            SELECT r.literal_rows,r.queried_rows INTO STRICT literal_rows,queried_rows
            FROM gql.request(format('RETURN TABLE { RETURN %s AS k } AS literal_rows,
                TABLE { RETURN %s AS k } AS queried_rows',example.literal_value,example.queried_value))
                r(literal_rows jsonb,queried_rows jsonb);
            ASSERT literal_rows=queried_rows
                AND literal_rows->0->>'k'=example.expected_value
                AND queried_rows->0->>'k'=example.expected_value,
                format('%s, extra_float_digits %s: %s vs %s',example.expected_type,display_digits,
                    literal_rows,queried_rows);
            SELECT ok INTO STRICT direct_ok FROM gql.request(format(
                'RETURN TABLE { RETURN %1$s AS k } IS TYPED TABLE {k %2$s}
                    AND TABLE { RETURN %1$s AS k } IS NOT TYPED TABLE {k %3$s} AS ok',
                example.queried_value,example.expected_type,example.wrong_type)) r(ok boolean);
            ASSERT direct_ok,example.expected_type;
            SELECT ok INTO STRICT forwarded_ok FROM gql.request(format(
                'RETURN TABLE { RETURN %s AS k } AS literal_rows,
                        TABLE { RETURN %s AS k } AS queried_rows
                 NEXT RETURN literal_rows IS TYPED TABLE {k %s}
                         AND queried_rows IS TYPED TABLE {k %s}
                         AND queried_rows IS NOT TYPED TABLE {k %s} AS ok',
                example.literal_value,example.queried_value,example.expected_type,
                example.expected_type,example.wrong_type)) r(ok boolean);
            ASSERT forwarded_ok,example.expected_type;
        END LOOP;
    END LOOP;
END $table_scalar_carriers$;

DO $table_parameter_probe$
DECLARE
    args gql.parameter[] := ARRAY[ROW('p',gql.pack_exact_scalar(2.300))::gql.parameter];
BEGIN
    PERFORM gql.request('SESSION SET VALUE $p = 8.000');
    ASSERT (SELECT before_value=5.000 AND after_value=2.300
                   AND literal_rows='[{"v":2.300}]'::jsonb
                   AND queried_rows='[{"z":5.000,"first_arg":2.300,"last_arg":2.300}]'::jsonb
        FROM gql.request('RETURN 5.000 AS before_value,
             TABLE { RETURN $p AS v } AS literal_rows,
             TABLE { RETURN 5.000 AS z, $p AS first_arg,
                 CAST($p AS DECIMAL(5,3)) AS last_arg } AS queried_rows,
             CAST($p AS DECIMAL(5,3)) AS after_value',args)
             r(before_value numeric,literal_rows jsonb,queried_rows jsonb,after_value numeric));
    ASSERT (SELECT v=8.000 FROM gql.request('RETURN CAST($p AS DECIMAL(5,3)) AS v') r(v numeric));
    PERFORM gql.request('SESSION CLOSE');
END $table_parameter_probe$;

DO $table_terminal_heading$
DECLARE
    q text;
BEGIN
    FOR q IN VALUES
        ('RETURN TABLE { RETURN CAST(11 AS INT) AS z, CAST(TRUE AS BOOL) AS a LIMIT 1 } AS t'),
        ('SELECT TABLE { SELECT CAST(11 AS INT) AS z, CAST(TRUE AS BOOL) AS a
            FROM { SELECT TRUE AS seed } LIMIT 1 } AS t')
    LOOP
        ASSERT (SELECT t='[{"z":11,"a":true}]'::jsonb FROM gql.request(q) r(t jsonb)),q;
        ASSERT (SELECT ok FROM gql.request(q||' NEXT RETURN t IS TYPED TABLE {a BOOL,z INT}
                                              AND t IS NOT TYPED TABLE {a INT,z BOOL} AS ok')
                    r(ok boolean)),q;
    END LOOP;
    ASSERT (SELECT nullable_ok AND required_ok AND missing_ok
        FROM gql.request('RETURN TABLE { RETURN CAST(NULL AS BOOL) AS k } AS t
            NEXT RETURN t IS TYPED TABLE {k BOOL} AS nullable_ok,
                 t IS NOT TYPED TABLE {k BOOL NOT NULL} AS required_ok,
                 t IS NOT TYPED TABLE {other BOOL} AS missing_ok')
                 r(nullable_ok boolean,required_ok boolean,missing_ok boolean));
END $table_terminal_heading$;

-- §14.8. Expand a transferred TABLE into its typed, ordered row occurrences.
DO $for_reference$
DECLARE
    spelling text;
    q text;
    flags text[];
    prefix text := 'RETURN CAST(42 AS INT) AS carried, TABLE {
        FOR item IN [2,1,2] RETURN CAST(item AS INT) AS z, CAST(TRUE AS BOOL) AS a ORDER BY z DESC } AS t ';
    expected jsonb := '[{"z":2,"a":true},{"z":2,"a":true},{"z":1,"a":true}]';
BEGIN
    FOREACH spelling IN ARRAY ARRAY['t','TABLE t','TABLE VARIABLE t','BINDING TABLE t'] LOOP
        q := prefix || ' NEXT FOR row_value IN '||spelling||' WITH ORDINALITY position_idx
            RETURN row_value AS v, position_idx AS pos, CAST(carried AS INT) AS carried,
                row_value IS TYPED RECORD {z INT NOT NULL,a BOOL NOT NULL}
                  AND row_value IS NOT TYPED RECORD {z BOOL,a INT} AS ok
            ORDER BY pos';
        SELECT ARRAY(SELECT feature_id FROM gql.flag(q)) INTO flags;
        ASSERT 'GQ23'=ANY(flags) AND 'GQ11'=ANY(flags),q;
        ASSERT (SELECT jsonb_agg(v ORDER BY pos)=expected
                     AND array_agg(pos ORDER BY pos)=ARRAY[1,2,3]::bigint[]
                     AND bool_and(ok AND carried=42)
            FROM gql.request(q) r(v jsonb,pos bigint,carried int,ok boolean)),q;
    END LOOP;
    q := prefix||' NEXT YIELD carried,t AS renamed
        FOR row_value IN TABLE renamed WITH OFFSET offset_idx
        RETURN CAST(row_value.z AS INT) AS z, offset_idx AS pos ORDER BY pos';
    ASSERT (SELECT array_agg(z ORDER BY pos)=ARRAY[2,2,1]
        AND array_agg(pos ORDER BY pos)=ARRAY[0,1,2]::bigint[]
        FROM gql.request(q) r(z int,pos bigint)),q;
    ASSERT (SELECT jsonb_agg(v ORDER BY pos)=expected
        FROM ROWS FROM (gql.request(prefix||'NEXT FOR row_value IN TABLE t RETURN row_value AS v')
             AS (v jsonb)) WITH ORDINALITY r(v,pos));
    ASSERT (SELECT ok FROM gql.request(
        'RETURN TABLE { RETURN CAST(1.25e0 AS FLOAT) AS f LIMIT 1 } AS t
         NEXT FOR row_value IN t
         RETURN row_value IS TYPED RECORD {f FLOAT}
            AND row_value IS NOT TYPED RECORD {f DECIMAL(5,2)} AS ok') r(ok boolean));
END $for_reference$;

-- Each FOR adds its row and any requested position to the public width.
DO $for_width_and_position$
DECLARE
    public_fields text;
    example record;
    q text;
BEGIN
    SELECT string_agg(format('CAST(%s AS INT) AS p%s',i,i),', ' ORDER BY i)
    INTO public_fields FROM generate_series(1,61) AS n(i);
    FOR example IN VALUES ('WITH ORDINALITY',ARRAY[1,2]), ('WITH OFFSET',ARRAY[0,1]) LOOP
        q := 'RETURN ' || public_fields || ', TABLE {
                FOR item IN [3,9] RETURN CAST(item AS INT) AS v ORDER BY v DESC } AS source_table
            NEXT FOR row_value IN TABLE source_table ' || example.column1 || ' position_idx
            RETURN CAST(row_value.v AS INT) AS score,
                   CAST(position_idx AS INT) AS pos, CAST(p61 AS INT) AS last_input ORDER BY pos';
        ASSERT (SELECT array_agg(score ORDER BY pos)=ARRAY[9,3] AND
                       array_agg(pos ORDER BY pos)=example.column2 AND bool_and(last_input=61)
                FROM gql.request(q) r(score int,pos int,last_input int)),example.column1;
    END LOOP;
    q := 'RETURN ' || public_fields || ', CAST(62 AS INT) AS p62, TABLE { RETURN 5 AS v } AS source_table
        NEXT FOR row_value IN TABLE source_table
        RETURN CAST(row_value.v AS INT) AS score, CAST(p62 AS INT) AS last_input';
    ASSERT (SELECT score=5 AND last_input=62 FROM gql.request(q) r(score int,last_input int));
END $for_width_and_position$;

DO $for_output_heading$
BEGIN
    ASSERT (SELECT array_agg(score ORDER BY pos)=ARRAY[7,4] AND
                   array_agg(pos ORDER BY pos)=ARRAY[1,2] AND bool_and(parent_value=73 AND heading_ok)
        FROM gql.request('RETURN CAST(73 AS INT) AS carried, TABLE {
            FOR item IN [4,7] RETURN CAST(item AS INT) AS n, CAST(FALSE AS BOOL) AS flag ORDER BY n DESC } AS source_table
            NEXT FOR row_value IN TABLE source_table WITH ORDINALITY place
            RETURN place, row_value AS moved, carried AS retained
            NEXT RETURN retained AS parent_value, CAST(moved.n AS INT) AS score,
                CAST(place AS INT) AS pos, moved IS TYPED RECORD {flag BOOL NOT NULL,n INT NOT NULL} AS heading_ok
            ORDER BY pos') r(parent_value int,score int,pos int,heading_ok boolean));
END $for_output_heading$;

-- A private MATCH reference must not displace the public TABLE ordinal.
DO $for_public_columns$
DECLARE
    q text := 'MATCH (n:K) RETURN CAST(n.k AS INT) AS z_carried,n AS kept,
               TABLE { RETURN 1 AS v } AS a_table
               NEXT FOR row_value IN TABLE a_table WITH ORDINALITY position_idx
               MATCH (kept) RETURN z_carried AS carried, CAST(row_value.v AS INT) AS item,
                   CAST(position_idx AS INT) AS pos,CAST(kept.k AS INT) AS node_key
               ORDER BY carried,pos';
BEGIN
    PERFORM gql.request('CREATE GRAPH for_public_columns ANY');
    PERFORM gql.request('SESSION SET GRAPH for_public_columns');
    PERFORM gql.request('INSERT (:K {k:5}),(:K {k:8})');
    ASSERT (SELECT array_agg(carried ORDER BY carried,pos)=ARRAY[5,8] AND
                   array_agg(item ORDER BY carried,pos)=ARRAY[1,1] AND
                   array_agg(pos ORDER BY carried,pos)=ARRAY[1,1] AND
                   bool_and(carried=node_key)
            FROM gql.request(q) r(carried int,item int,pos int,node_key int));
    PERFORM gql.request('DROP GRAPH for_public_columns');
    PERFORM gql.request('SESSION CLOSE');
END $for_public_columns$;

DO $published_named_table_ordinal$
BEGIN
    ASSERT (SELECT carried=44 AND NOT flag AND typed_heading AND
                table_record='{"z_amount":7,"a_flag":true}'::jsonb
            FROM gql.request($gql$
                RETURN CAST(44 AS INT) AS z_value,
                    TABLE { RETURN CAST(7 AS INT) AS z_amount, CAST(TRUE AS BOOL) AS a_flag } AS a_table,
                    CAST(FALSE AS BOOL) AS m_flag
                NEXT FOR table_item IN TABLE a_table
                RETURN CAST(z_value AS INT) AS carried, m_flag AS flag,
                    table_item IS TYPED RECORD {a_flag BOOL NOT NULL,z_amount INT NOT NULL} AS typed_heading,
                    table_item AS table_record
            $gql$) t(carried int,flag bool,typed_heading bool,table_record jsonb));

    ASSERT (SELECT order_score=31 AND flag FROM gql.request($gql$
        RETURN CAST(31 AS INT) AS z, CAST(TRUE AS BOOL) AS a
        NEXT RETURN CAST(z AS INT) AS order_score, a AS flag ORDER BY order_score
    $gql$) t(order_score int,flag bool));
    ASSERT (SELECT amount=42 AND flag FROM gql.request($gql$
        SELECT CAST(a_col AS INT) AS amount, z_flag AS flag
        FROM { SELECT CAST(TRUE AS BOOL) AS z_flag, CAST(42 AS INT) AS a_col }
    $gql$) t(amount int,flag bool));
END $published_named_table_ordinal$;

DO $for_empty_and_legacy$
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.request('RETURN TABLE {
          RETURN CAST(9 AS INT) AS z LIMIT 0 } AS t
        NEXT FOR row_value IN TABLE t WITH ORDINALITY position_idx
          RETURN row_value AS v, position_idx AS pos') r(v jsonb,pos bigint));
    ASSERT NOT EXISTS (SELECT FROM gql.request('RETURN TABLE {
          RETURN CAST(9 AS INT) AS z } AS t LIMIT 0
        NEXT FOR row_value IN TABLE t RETURN row_value AS v') r(v jsonb));
    ASSERT NOT EXISTS (SELECT FROM gql.request(
        'OPTIONAL CALL () { RETURN TABLE { RETURN 6 AS z } AS t LIMIT 0 }
         YIELD t RETURN t NEXT FOR row_value IN TABLE t RETURN row_value AS v') r(v jsonb));
    ASSERT (SELECT v='{"z":6}'::jsonb FROM gql.request(
        'RETURN TABLE { RETURN 6 AS z } AS t NEXT FOR row_value IN t RETURN row_value AS v') r(v jsonb));
    ASSERT (SELECT z=5 AND pos=0 FROM gql.request(
        'FOR row_value IN TABLE { RETURN 5 AS z } WITH OFFSET offset_idx
            RETURN CAST(row_value.z AS INT) AS z, CAST(offset_idx AS INT) AS pos') r(z int,pos int));
    PERFORM gql.request('SESSION SET TABLE $single = TABLE { RETURN 5 AS z }');
    ASSERT (SELECT z=5 AND pos=1 FROM gql.request(
        'FOR row_value IN TABLE $single WITH ORDINALITY position_idx
            RETURN CAST(row_value.z AS INT) AS z, CAST(position_idx AS INT) AS pos') r(z int,pos int));
    PERFORM gql.request('SESSION CLOSE');
END $for_empty_and_legacy$;

-- §§11.2 and 14.8. An independent TABLE produces typed FOR row values.
DO $direct_for_table$
DECLARE
    spelling text;
    q text;
    flags text[];
    args gql.parameter[] := ARRAY[ROW('p',gql.pack_exact_scalar(2))::gql.parameter];
    expected jsonb := '[{"z":4,"a":true},{"z":4,"a":true},{"z":2,"a":true}]';
    body text := '{ FOR item IN [4,2,4]
        RETURN CAST(item AS INT) AS z, CAST(TRUE AS BOOL) AS a ORDER BY z DESC }';
BEGIN
    FOREACH spelling IN ARRAY ARRAY['TABLE','BINDING TABLE'] LOOP
        q := 'FOR row_value IN '||spelling||' '||body||' WITH ORDINALITY position_idx
            RETURN row_value AS v, position_idx AS pos,
                row_value IS TYPED RECORD {z INT NOT NULL,a BOOL NOT NULL}
                AND row_value IS NOT TYPED RECORD {z BOOL,a INT} AS ok
            ORDER BY pos';
        SELECT ARRAY(SELECT feature_id FROM gql.flag(q)) INTO flags;
        ASSERT 'GQ23'=ANY(flags) AND 'GQ11'=ANY(flags) AND NOT 'GE02'=ANY(flags),q;
        ASSERT (SELECT jsonb_agg(v ORDER BY pos)=expected
                   AND array_agg(pos ORDER BY pos)=ARRAY[1,2,3]::bigint[]
                   AND bool_and(ok)
                FROM gql.request(q) r(v jsonb,pos bigint,ok boolean)),q;
    END LOOP;
    q := 'FOR row_value IN TABLE '||body||' WITH OFFSET offset_idx
        RETURN CAST(row_value.z AS INT) AS z, offset_idx AS pos ORDER BY pos';
    ASSERT (SELECT array_agg(z ORDER BY pos)=ARRAY[4,4,2]
                   AND array_agg(pos ORDER BY pos)=ARRAY[0,1,2]::bigint[]
            FROM gql.request(q) r(z int,pos bigint)),q;
    ASSERT (SELECT jsonb_agg(v ORDER BY pos)=expected
        FROM ROWS FROM (gql.request('FOR row_value IN TABLE '||body||' RETURN row_value AS v')
              AS (v jsonb)) WITH ORDINALITY r(v,pos));
    ASSERT (SELECT jsonb_agg(row_value ORDER BY position_idx)=expected
                   AND array_agg(position_idx ORDER BY position_idx)=ARRAY[1,2,3]::bigint[]
        FROM gql.request('FOR row_value IN TABLE '||body||'
            WITH ORDINALITY position_idx RETURN * ORDER BY position_idx')
            r(position_idx bigint,row_value jsonb));
    ASSERT (SELECT jsonb_agg(v ORDER BY pos)='[{"z":1},{"z":2},{"z":3}]'::jsonb
                   AND array_agg(pos ORDER BY pos)=ARRAY[1,2,3]::bigint[]
        FROM gql.request('FOR row_value IN TABLE {
              FOR item IN [1,3,2,3] RETURN CAST(4-item AS INT) AS z
              ORDER BY item DESC OFFSET 1 LIMIT 3
            } WITH ORDINALITY position_idx
          RETURN row_value AS v, position_idx AS pos ORDER BY pos') r(v jsonb,pos bigint));
    ASSERT (SELECT v='{"z":3,"f":1.25}'::jsonb AND pos=0 AND ok
        FROM gql.request('FOR row_value IN TABLE {
              RETURN CAST($p+1 AS INT) AS z, CAST(1.25e0 AS FLOAT) AS f
            } WITH OFFSET offset_idx
          RETURN row_value AS v, offset_idx AS pos,
              row_value IS TYPED RECORD {z INT,f FLOAT}
              AND row_value IS NOT TYPED RECORD {z INT,f DECIMAL(5,2)} AS ok',args)
              r(v jsonb,pos bigint,ok boolean));
    ASSERT (SELECT v='{"z":2}'::jsonb
        FROM gql.request('FOR row_value IN TABLE { SELECT CAST($p AS INT) AS z }
             RETURN row_value AS v',args) r(v jsonb));
    ASSERT (SELECT NOT EXISTS (SELECT FROM gql.request(
        'FOR row_value IN TABLE { RETURN CAST($p AS INT) AS z LIMIT 0 }
            WITH ORDINALITY position_idx RETURN row_value AS v, position_idx AS pos',args)
            r(v jsonb,pos bigint)));
    ASSERT (SELECT NOT EXISTS (SELECT FROM gql.request(
        'FOR row_value IN TABLE { FOR item IN [] RETURN 1 AS z }
            RETURN *') r(row_value jsonb)));
END $direct_for_table$;

DO $direct_for_legacy$
BEGIN
    ASSERT (SELECT unqualified=5 AND qualified=5 AND pos=0
        FROM gql.request('FOR row_value IN TABLE { RETURN 5 AS z } WITH OFFSET offset_idx
            RETURN CAST(z AS INT) AS unqualified, CAST(row_value.z AS INT) AS qualified,
                   CAST(offset_idx AS INT) AS pos') r(unqualified int,qualified int,pos int));
    PERFORM gql.request('SESSION SET TABLE $single = TABLE { RETURN 5 AS z }');
    ASSERT (SELECT value_num=5 AND pos=1
        FROM gql.request('FOR row_value IN TABLE $single WITH ORDINALITY position_idx
            RETURN CAST(row_value.z AS INT) AS value_num, CAST(position_idx AS INT) AS pos')
            r(value_num int,pos int));
    PERFORM gql.request('SESSION CLOSE');
END $direct_for_legacy$;

-- §11.2. Preserve a native datetime producer's displacement before SQL
-- can reduce its zoned timestamp to an instant.
\echo queried TABLE native datetime carriers
DO $direct_for_native_datetime$
DECLARE
    zone_name text;
    actual record;
    direct_field jsonb;
    direct_query text := $gql$
        FOR r IN TABLE { MATCH (n:NativeDateRow)
            RETURN ZONED DATETIME '2025-12-31T23:30:00-02:00' AS d }
        RETURN r.d AS d
    $gql$;
    row_query text := $gql$
        FOR r IN TABLE { MATCH (n:NativeDateRow) RETURN
            DATE '2025-12-31' AS date_val,
            LOCAL TIME '08:09:10' AS local_clock,
            ZONED TIME '12:34:56+05:30' AS zoned_clock,
            LOCAL DATETIME '2025-12-31T23:30:00' AS local_stamp,
            ZONED DATETIME '2025-12-31T23:30:00-02:00' AS stamp,
            CAST(NULL AS ZONED DATETIME) AS nullable_stamp }
        RETURN r IS TYPED RECORD {date_val DATE,local_clock LOCAL TIME,zoned_clock ZONED TIME,
            local_stamp LOCAL DATETIME,stamp ZONED DATETIME,nullable_stamp ZONED DATETIME} AS typed_ok,
            r.stamp = ZONED DATETIME '2026-01-01T01:30:00+00:00' AS same_instant,
            r AS row_image
    $gql$;
BEGIN
    PERFORM gql.request('CREATE GRAPH table_native_date ANY');
    PERFORM gql.request('SESSION SET GRAPH table_native_date');
    PERFORM gql.request('INSERT (:NativeDateRow)');
    FOREACH zone_name IN ARRAY ARRAY['UTC','America/St_Johns'] LOOP
        PERFORM set_config('TimeZone',zone_name,true);
        SELECT d INTO STRICT direct_field FROM gql.request(direct_query) t(d jsonb);
        ASSERT direct_field = '"2025-12-31T23:30:00-02:00"'::jsonb,zone_name;
        SELECT * INTO STRICT actual FROM gql.request(row_query)
          t(typed_ok boolean,same_instant boolean,row_image jsonb);
        ASSERT actual.typed_ok AND actual.same_instant AND actual.row_image =
          '{"date_val":"2025-12-31","local_clock":"08:09:10","zoned_clock":"12:34:56+05:30",
            "local_stamp":"2025-12-31T23:30:00","stamp":"2025-12-31T23:30:00-02:00","nullable_stamp":null}'::jsonb,
          format('%s: %s',zone_name,actual);
    END LOOP;
    PERFORM gql.request('DROP GRAPH table_native_date SESSION CLOSE');
END $direct_for_native_datetime$;

-- Dated choices keep their closed types. A transported zoned datetime keeps
-- its displacement for projection and compares by its instant.
DO $direct_for_datetime$
DECLARE
    zone_name text;
    r record;
    q text := $gql$
        FOR row_value IN TABLE {
            FOR n IN [1] RETURN
                CASE WHEN n=1 THEN DATE '2025-04-02' ELSE DATE '2025-04-01' END AS d,
                CASE WHEN n=1 THEN ZONED TIME '12:34:56+05:30' ELSE ZONED TIME '12:34:57+05:30' END AS t,
                CASE WHEN n=1 THEN ZONED DATETIME '2025-04-02T12:34:56+05:30'
                     ELSE ZONED DATETIME '2025-04-02T12:34:57+05:30' END AS z
        }
        RETURN row_value IS TYPED RECORD {d DATE,t ZONED TIME,z ZONED DATETIME} AS good_type,
            row_value IS NOT TYPED RECORD {d STRING,t STRING,z STRING} AS disjoint_type,
            row_value.z = ZONED DATETIME '2025-04-02T07:04:56+00:00' AS same_instant,
            row_value.z < ZONED DATETIME '2025-04-02T07:04:57+00:00' AS precedes,
            row_value.z = CAST(NULL AS ZONED DATETIME) AS unknown_result,
            row_value AS out_row
    $gql$;
BEGIN
    FOREACH zone_name IN ARRAY ARRAY['UTC','America/St_Johns'] LOOP
        PERFORM set_config('TimeZone',zone_name,true);
        SELECT * INTO STRICT r FROM gql.request(q)
            t(good_type boolean,disjoint_type boolean,same_instant boolean,precedes boolean,
              unknown_result boolean,out_row jsonb);
        ASSERT r.good_type AND r.disjoint_type AND r.same_instant AND r.precedes
               AND r.unknown_result IS NULL AND
               r.out_row = '{"d":"2025-04-02","t":"12:34:56+05:30","z":"2025-04-02T12:34:56+05:30"}',
               format('%s: %s',zone_name,r);
    END LOOP;
END $direct_for_datetime$;

-- A timestamp-shaped string is still compared as STRING after FOR.
DO $direct_for_string_comparison$
BEGIN
    ASSERT (SELECT different AND literal_match FROM gql.request($gql$
        FOR row_value IN TABLE {
            FOR n IN [1] RETURN
                CASE WHEN n=1 THEN '2025-04-02T12:34:56+05:30'
                     ELSE '2025-04-02T12:34:57+05:30' END AS z
        }
        RETURN row_value.z <> '2025-04-02T07:04:56+00:00' AS different,
               row_value.z = '2025-04-02T12:34:56+05:30' AS literal_match
    $gql$) t(different bool, literal_match bool));
END $direct_for_string_comparison$;

-- A typed nullable field supplies its ordinary JSON representation to the
-- same comparison key as the non-null fields.
DO $nullable_zoned_comparison_key$
DECLARE
    zone_name text;
    q text := $gql$
        FOR r IN TABLE {
            FOR i IN [1,2,3] RETURN
                CASE WHEN i=1 THEN CAST(NULL AS ZONED DATETIME)
                     WHEN i=2 THEN ZONED DATETIME '2025-12-31T23:30:00-02:00'
                     ELSE ZONED DATETIME '2025-12-31T23:30:01-02:00' END AS d
        }
        RETURN r = {d:ZONED DATETIME '2026-01-01T01:30:00+00:00'} AS same_instant,
               r AS projected
    $gql$;
BEGIN
    FOREACH zone_name IN ARRAY ARRAY['UTC','America/St_Johns'] LOOP
        PERFORM set_config('TimeZone',zone_name,true);
        ASSERT (
            SELECT count(*) = 3
                AND count(*) FILTER (WHERE same_instant IS NULL AND projected = '{"d":null}') = 1
                AND count(*) FILTER (WHERE same_instant AND
                    projected = '{"d":"2025-12-31T23:30:00-02:00"}') = 1
                AND count(*) FILTER (WHERE NOT same_instant AND
                    projected = '{"d":"2025-12-31T23:30:01-02:00"}') = 1
            FROM gql.request(q) t(same_instant boolean, projected jsonb)
        ), zone_name;
    END LOOP;
END $nullable_zoned_comparison_key$;

-- §§4.15.3–4 and 19.3. Compare zoned datetime members by instant.
DO $zoned_datetime_components$
DECLARE
    first_value constant text := $v$ZONED DATETIME '2025-12-31T23:30:00-02:00'$v$;
    same_value constant text := $v$ZONED DATETIME '2026-01-01T01:30:00+00:00'$v$;
    later_value constant text := $v$ZONED DATETIME '2026-01-01T01:30:00.000001+00:00'$v$;
    tz text;
    sample record;
    query_text text;
BEGIN
    PERFORM gql.request('CREATE GRAPH component_clock ANY');
    PERFORM gql.request('SESSION SET GRAPH component_clock');
    PERFORM gql.request('INSERT (:ClockRow)');
    FOREACH tz IN ARRAY ARRAY['UTC', 'America/St_Johns'] LOOP
        PERFORM set_config('TimeZone', tz, true);
        FOR sample IN SELECT * FROM (VALUES
            ('RETURN {d:%s} = {d:%s} AS ok', first_value, same_value, true),
            ('RETURN [%s] = [%s] AS ok', first_value, same_value, true),
            ('RETURN {d:[{k:%s}],ord:1} = {ord:1,d:[{k:%s}]} AS ok', first_value, same_value, true),
            ('RETURN {d:[%s]} AS l,{d:[%s]} AS r NEXT RETURN l = r AS ok', first_value, same_value, true),
            ('RETURN {d:%s} = {d:%s} AS ok', first_value, later_value, false),
            ('RETURN {d:%s} <> {d:%s} AS ok', first_value, same_value, false),
            ('RETURN {d:%s} = {d:CAST(NULL AS ZONED DATETIME)} AS ok', first_value, same_value, NULL::boolean),
            ('RETURN {d:%s,ord:1} = {ord:2,d:CAST(NULL AS ZONED DATETIME)} AS ok', first_value, same_value, false),
            ('RETURN {%s} = {%s} AS ok', $s$d:'2025-12-31T23:30:00-02:00'$s$, $s$d:'2026-01-01T01:30:00+00:00'$s$, false),
            ('RETURN NULLIF({d:%s}, {d:%s}) IS NULL AS ok', first_value, same_value, true),
            ('RETURN CASE {d:%s} WHEN {d:%s} THEN TRUE ELSE FALSE END AS ok', first_value, same_value, true)
        ) t(pattern,left_operand,right_operand,wanted) LOOP
            query_text := format(sample.pattern,sample.left_operand,sample.right_operand);
            ASSERT (SELECT ok IS NOT DISTINCT FROM sample.wanted FROM gql.request(query_text) t(ok boolean)),
                format('%s in %s',query_text,tz);
        END LOOP;

        query_text := format('
            FOR r IN TABLE { MATCH (n:ClockRow) RETURN %s AS d }
            RETURN r = {d:%s} AND {d:%s} = r AND r <> {d:%s} AS ok,
                   r AS original_row',first_value,same_value,same_value,later_value);
        ASSERT (SELECT ok AND original_row = '{"d":"2025-12-31T23:30:00-02:00"}'::jsonb
            FROM gql.request(query_text) t(ok boolean,original_row jsonb)),tz;
        query_text := format($gql$
            FOR r IN TABLE { MATCH (n:ClockRow)
                RETURN [{d:%s,tag:'2025-12-31T23:30:00-02:00'}] AS items }
            RETURN r = {items:[{d:%s,tag:'2025-12-31T23:30:00-02:00'}]}
               AND r <> {items:[{d:%s,tag:'2026-01-01T01:30:00+00:00'}]} AS ok,
               r AS original_row
        $gql$,first_value,same_value,same_value);
        ASSERT (SELECT ok AND original_row =
            '{"items":[{"d":"2025-12-31T23:30:00-02:00","tag":"2025-12-31T23:30:00-02:00"}]}'::jsonb
            FROM gql.request(query_text) t(ok boolean,original_row jsonb)),tz;
        query_text := format('RETURN NULLIF({d:%s},{d:%s}) AS original_row',first_value,later_value);
        ASSERT (SELECT original_row = '{"d":"2025-12-31T23:30:00-02:00"}'::jsonb
            FROM gql.request(query_text) t(original_row jsonb)),tz;
    END LOOP;
    PERFORM gql.request('DROP GRAPH component_clock SESSION CLOSE');
END $zoned_datetime_components$;

-- §19.3. Closed composite values use the same zoned time coordinate as
-- scalar equality. Day boundaries remain visible in that coordinate.
DO $zoned_time_components$
DECLARE
    tz text;
BEGIN
    FOREACH tz IN ARRAY ARRAY['UTC','America/St_Johns'] LOOP
        PERFORM set_config('TimeZone',tz,true);
        ASSERT (SELECT same_time AND different_day AND null_result IS NULL FROM gql.request($gql$
            RETURN {t:[ZONED TIME '12:34:56+05:30']} = {t:[ZONED TIME '07:04:56+00:00']} AS same_time,
                   {t:ZONED TIME '23:30:00-01:00'} <> {t:ZONED TIME '00:30:00+00:00'} AS different_day,
                   {t:ZONED TIME '07:04:56+00:00'} = {t:CAST(NULL AS ZONED TIME)} AS null_result
        $gql$) r(same_time bool,different_day bool,null_result bool)),tz;
        ASSERT (SELECT same_time AND different_text AND original_row =
                '{"t":"12:34:56+05:30","tag":"12:34:56+05:30"}'::jsonb
            FROM gql.request($gql$
                RETURN {t:ZONED TIME '12:34:56+05:30',tag:'12:34:56+05:30'} AS l,
                       {t:ZONED TIME '07:04:56+00:00',tag:'12:34:56+05:30'} AS r
                NEXT RETURN l=r AS same_time,
                    l <> {t:ZONED TIME '07:04:56+00:00',tag:'07:04:56+00:00'} AS different_text,
                    l AS original_row
            $gql$) r(same_time bool,different_text bool,original_row jsonb)),tz;
    END LOOP;
END $zoned_time_components$;

-- §§19.3 and 20.7. The comparison uses the resolved temporal field
-- type. NULLIF publishes the first operand with its original displacement.
DO $zoned_temporal_abbreviations$
DECLARE
    zone_name text;
    sample record;
    route record;
    actual record;
    q text;
    projection constant text := ' RETURN CASE %1$s WHEN %2$s THEN TRUE ELSE FALSE END AS matched,
        NULLIF(%1$s,%2$s) IS NULL AS equal_null, NULLIF(%1$s,%3$s) AS retained';
BEGIN
    PERFORM gql.request('CREATE GRAPH abbreviation_clock ANY');
    PERFORM gql.request('SESSION SET GRAPH abbreviation_clock');
    PERFORM gql.request('INSERT (:ClockRow)');
    FOREACH zone_name IN ARRAY ARRAY['UTC','America/St_Johns'] LOOP
        PERFORM set_config('TimeZone',zone_name,true);
        FOR sample IN SELECT * FROM (VALUES
            ($v$ZONED TIME '12:34:56+05:30'$v$, $v$ZONED TIME '07:04:56+00:00'$v$,
             $v$ZONED TIME '07:04:57+00:00'$v$, '12:34:56+05:30'),
            ($v$ZONED DATETIME '2025-12-31T23:30:00-02:00'$v$,
             $v$ZONED DATETIME '2026-01-01T01:30:00+00:00'$v$,
             $v$ZONED DATETIME '2026-01-01T01:30:01+00:00'$v$, '2025-12-31T23:30:00-02:00')
        ) t(literal,same_value,other_value,display) LOOP
            FOR route IN SELECT * FROM (VALUES
                ('LET rec={clock_val:%s}', 'rec.clock_val'),
                ('FOR r IN TABLE { MATCH (:ClockRow) RETURN %s AS clock_val }', 'r.clock_val'),
                ('RETURN %s AS clock_val NEXT', 'clock_val')
            ) t(prefix,operand) LOOP
                q := format(route.prefix,sample.literal) ||
                     format(projection,route.operand,sample.same_value,sample.other_value);
                SELECT * INTO STRICT actual FROM gql.request(q)
                    r(matched boolean,equal_null boolean,retained jsonb);
                ASSERT actual.matched AND actual.equal_null
                    AND actual.retained = to_jsonb(sample.display),
                    format('%s in %s gave %s',q,zone_name,actual);
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('DROP GRAPH abbreviation_clock SESSION CLOSE');
END $zoned_temporal_abbreviations$;

-- A zoned-time field transported through a table keeps its displayed offset
-- and contributes its comparison key, including for a typed NULL.
DO $zoned_time_table_keys$
DECLARE
    zone_name text;
BEGIN
    FOREACH zone_name IN ARRAY ARRAY['UTC','America/St_Johns'] LOOP
        PERFORM set_config('TimeZone',zone_name,true);
        ASSERT (
            SELECT count(*) = 3
                AND count(*) FILTER (WHERE same_time IS NULL AND projected = '{"t":null}') = 1
                AND count(*) FILTER (WHERE same_time AND
                    projected = '{"t":"12:34:56.000001+05:30"}') = 1
                AND count(*) FILTER (WHERE NOT same_time AND
                    projected = '{"t":"12:34:56.000002+05:30"}') = 1
            FROM gql.request($gql$
                FOR r IN TABLE {
                    FOR i IN [1,2,3] RETURN
                        CASE WHEN i=1 THEN CAST(NULL AS ZONED TIME)
                             WHEN i=2 THEN ZONED TIME '12:34:56.000001+05:30'
                             ELSE ZONED TIME '12:34:56.000002+05:30' END AS t
                }
                RETURN r = {t:ZONED TIME '07:04:56.000001+00:00'} AS same_time,
                       r AS projected
            $gql$) t(same_time boolean, projected jsonb)
        ), zone_name;
    END LOOP;
END $zoned_time_table_keys$;

-- §4.4.1 D1. A retained result must keep its values when another
-- request rebinds the arguments and selects a different graph.
DO $value_copy$
DECLARE
    q constant text :=
        'MATCH (n)-[e:CopyLink]->() ' ||
        'ORDER BY CASE WHEN EXISTS { (n:CopyFirst) } THEN 1 ELSE 2 END ' ||
        'RETURN CASE WHEN TRUE THEN n END AS nr,COALESCE(NULL,e) AS er,' ||
        '$qword AS w,$qnumber AS d,$qfloat AS f,$qgate AND EXISTS { (n) } AS b,$qnull AS v';
    sql constant text :=
        'SELECT * FROM gql.request($1,$2) ' ||
        't(nr gql.node_reference,er gql.edge_reference,w gql.property_scalar,d numeric,f float8,b boolean,v numeric)';
    first_args gql.parameter[] := ARRAY[
        ROW('qword',gql.pack_property_scalar(decode('610062','hex')))::gql.parameter,
        ROW('qnumber',gql.pack_exact_scalar(9007199254740993.4500))::gql.parameter,
        ROW('qfloat',gql.pack_property_scalar('-0'::float8))::gql.parameter,
        ROW('qgate',gql.pack_property_scalar(TRUE))::gql.parameter,
        ROW('qnull',gql.pack_null_parameter('numeric',4))::gql.parameter
    ];
    second_args constant gql.parameter[] := ARRAY[
        ROW('qword',gql.pack_property_scalar(decode('630064','hex')))::gql.parameter,
        ROW('qnumber',gql.pack_exact_scalar(-17.070))::gql.parameter,
        ROW('qfloat',gql.pack_property_scalar('0'::float8))::gql.parameter,
        ROW('qgate',gql.pack_property_scalar(FALSE))::gql.parameter,
        ROW('qnull',gql.pack_exact_scalar(12.3400))::gql.parameter
    ];
    graph_name text;
    original refcursor;
    replacement refcursor;
    old_row record;
    new_row record;
BEGIN
    FOREACH graph_name IN ARRAY ARRAY['copy_value_a','copy_value_b'] LOOP
        PERFORM gql.request('CREATE GRAPH '||graph_name||' ANY');
        PERFORM gql.request('SESSION SET GRAPH '||graph_name);
        PERFORM gql.request(format('INSERT (:CopyFirst {owner:%1$L})-[:CopyLink {owner:%1$L}]->(:Target),' ||
            '(:CopySecond {owner:%1$L})-[:CopyLink {owner:%1$L}]->(:Target)',graph_name));
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,graph_name))=ARRAY['GA04@1'],q;
    END LOOP;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
    PERFORM gql.request('SESSION SET GRAPH copy_value_a');
    OPEN original FOR EXECUTE sql USING q,first_args;
    FETCH NEXT FROM original INTO old_row;
    ASSERT FOUND AND old_row.b IS TRUE;

    first_args := second_args;
    PERFORM gql.request('SESSION SET GRAPH copy_value_b');
    OPEN replacement FOR EXECUTE sql USING q,second_args;
    FETCH NEXT FROM replacement INTO new_row;
    ASSERT FOUND;
    FETCH NEXT FROM original INTO old_row;
    ASSERT FOUND;
    ASSERT (gql.unpack_property_scalar(old_row.w)).utf8=decode('610062','hex') AND
        old_row.d=9007199254740993.4500 AND scale(old_row.d)=4 AND
        encode(float8send(old_row.f),'hex')='8000000000000000' AND old_row.b IS TRUE AND old_row.v IS NULL;
    ASSERT (gql.unpack_property_scalar(new_row.w)).utf8=decode('630064','hex') AND
        new_row.d=-17.070 AND scale(new_row.d)=3 AND
        encode(float8send(new_row.f),'hex')='0000000000000000' AND new_row.b IS FALSE AND new_row.v=12.3400;
    ASSERT (gql.unpack_property_scalar(gql._reference_property(old_row.nr,'owner'))).utf8=convert_to('copy_value_a','UTF8') AND
        (gql.unpack_property_scalar(gql._reference_property(old_row.er,'owner'))).utf8=convert_to('copy_value_a','UTF8') AND
        (gql.unpack_property_scalar(gql._reference_property(new_row.nr,'owner'))).utf8=convert_to('copy_value_b','UTF8') AND
        (gql.unpack_property_scalar(gql._reference_property(new_row.er,'owner'))).utf8=convert_to('copy_value_b','UTF8');
    CLOSE original;
    CLOSE replacement;
    PERFORM gql.request('SESSION RESET GRAPH');
    PERFORM gql.request('DROP GRAPH copy_value_a');
    PERFORM gql.request('DROP GRAPH copy_value_b');
END $value_copy$;

DROP EXTENSION pg_gql;
SELECT 'binding tables checked';
