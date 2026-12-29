-- SPDX-License-Identifier: MIT
\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;

-- GA04@1 on plain named root MATCH is an extension control, not
-- minimum-conformance evidence. RETURN-only and nested-MATCH controls
-- retain their own expected flag sets.
DO $$
BEGIN
    PERFORM gql.execute_ddl('CREATE GRAPH prop_json ANY');
    PERFORM gql.request('USE prop_json INSERT (:S)-[:R {x:1}]->(:M)-[:R {x:2}]->(:T)');
    PERFORM gql.request('CREATE GRAPH prop_map ANY');
    PERFORM gql.request($q$USE prop_map INSERT
        (:S {i:1,f:1e0,s:'abc'})-[:R {x:1,f:1e0}]->(:M {i:2,f:1.5e0,s:'def'})-[:R {x:2,f:2e0}]->(:T {i:3})$q$);
END $$;

-- §24.2(3), IV011. SQL supplies the GG01 property map. Check the bytes
-- after ordinary assignment through three expressions on each element.
-- These named root MATCH cases pin the candidate heading extension
-- separately from the property descriptor and frame assertions below.
CREATE FUNCTION pg_temp.property_result_heading(text,text) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_property_result_heading' LANGUAGE C STRICT;
DO $property_profile$
DECLARE
    frames gql.property_scalar[] := ARRAY[
        gql.pack_property_scalar(false),
        gql.pack_property_scalar('-2147483648'::integer),
        gql.pack_property_scalar(2147483647::integer),
        gql.pack_property_scalar('-0'::float8),
        gql.pack_property_scalar('5e-324'::float8),
        gql.pack_property_scalar('-1.7976931348623157e308'::float8),
        gql.pack_property_scalar(decode('65cc8100e69db1','hex')),
        gql.pack_property_scalar(9007199254740993::bigint),
        gql.pack_exact_scalar(('-'||repeat('9',131072)||'.'||repeat('9',16383))::numeric),
        gql.pack_exact_scalar(1e-16383::numeric),
        gql.pack_exact_scalar(('1.'||repeat('0',16383))::numeric), NULL];
    props gql.property_map;
    a gql.graphid;
    e gql.graphid;
    q text;
    r record;
    v gql.property_scalar;
    arm record;
    shape text;
    pattern text;
BEGIN
    PERFORM gql.request('CREATE GRAPH profile_g ANY');
    PERFORM gql.request('SESSION SET GRAPH profile_g');
    props := gql.pack_property_map(ARRAY(SELECT 'p'||i FROM generate_subscripts(frames,1) AS i),frames);
    INSERT INTO profile_g._ids(kind) VALUES ('n') RETURNING id INTO a;
    INSERT INTO profile_g.nodes(id, labels, properties) VALUES (a, ARRAY['A'], props);
    INSERT INTO profile_g._ids(kind) VALUES ('e') RETURNING id INTO e;
    INSERT INTO profile_g.edges(id, source, target, label, properties) VALUES (e,a,a,'R',props);
    FOR i IN 1..array_length(frames,1) LOOP
        q := format('MATCH (n:A)-[e:R]->() RETURN
            COALESCE(n.absent,n.p%1$s) AS a, CASE WHEN TRUE THEN e.p%1$s ELSE n.absent END AS b,
            NULLIF(e.p%1$s,n.absent) AS c, COALESCE(e.p12,e.p%1$s) AS d,
            CASE WHEN FALSE THEN e.absent ELSE n.p%1$s END AS f, NULLIF(n.p%1$s,e.p12) AS g',i);
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))
            =ARRAY['GA04@1'],q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'profile_g')
                     ORDER BY character_position)=ARRAY['GA04@1']||
            ARRAY(SELECT 'GV65@'||regexp_instr(q,'COALESCE|CASE|NULLIF',1,j)
                  FROM generate_series(1,6) AS positions(j) ORDER BY j),q;
        SELECT * INTO STRICT r FROM gql.request(q)
            AS t(a gql.property_scalar,b gql.property_scalar,c gql.property_scalar,
                 d gql.property_scalar,f gql.property_scalar,g gql.property_scalar);
        FOREACH v IN ARRAY ARRAY[r.a,r.b,r.c,r.d,r.f,r.g] LOOP
            ASSERT gql.property_scalar_send(v) IS NOT DISTINCT FROM gql.property_scalar_send(frames[i]),q;
        END LOOP;
    END LOOP;
    -- The value frames above do not distinguish the closed IV011
    -- descriptor from open ANY. Check the logical heading with and
    -- without MATCH rows, and again after publishing the input to NEXT.
    FOR arm IN SELECT * FROM (VALUES
        ('n.p1','TRUE'), ('(COALESCE(e,e)).p7','''fallback''')
    ) a(property, fallback) LOOP
        FOREACH shape IN ARRAY ARRAY[
            '%1$s',
            'CASE WHEN TRUE THEN %1$s ELSE %2$s END',
            'COALESCE(%1$s,%2$s)',
            'NULLIF(%1$s,%2$s)'
        ] LOOP
            FOREACH pattern IN ARRAY ARRAY['(n:A)-[e:R]->()', '(n:Absent)-[e:R]->()'] LOOP
                q := 'MATCH '||pattern||' RETURN '||format(shape,arm.property,arm.fallback)||' AS v';
                -- The same four-member descriptor is reached through
                -- direct access, singleton and closed combinations.
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'profile_g')
                             ORDER BY character_position,feature_id)
                    =ARRAY['GA04@1']||CASE WHEN shape='%1$s' THEN ARRAY[]::text[]
                       WHEN shape LIKE 'NULLIF%' THEN ARRAY['GV65@'||strpos(q,'NULLIF')]
                       ELSE ARRAY['GV65@'||(strpos(q,'RETURN ')+7),'GV67@'||(strpos(q,'RETURN ')+7)] END,q;
                ASSERT pg_temp.property_result_heading('profile_g',q),q;
                ASSERT pg_temp.property_result_heading('profile_g',q||' NEXT RETURN v AS v'),q;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
    PERFORM gql.request('DROP GRAPH profile_g');
END $property_profile$;

-- §4.16.5.2 D15. Computed static arms share a numeric destination.
-- Dynamic arms retain distinct numeric tags even for the same value.
CREATE FUNCTION pg_temp.numeric_admissibility() RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_numeric_admissibility' LANGUAGE C;
DO $numeric_admissibility$
DECLARE
    q text;
    args gql.parameter[];
    r record;
BEGIN
    ASSERT pg_temp.numeric_admissibility();
    PERFORM gql.request('SESSION SET GRAPH prop_map');
    q := 'RETURN CASE WHEN TRUE THEN 1/2 ELSE 1e0/2 END AS a,
                 COALESCE(1e0/2,1/2) AS b, COALESCE(1/2,1+1) AS c';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'prop_map')),q;
    SELECT * INTO STRICT r FROM gql.request(q) AS t(a float8,b float8,c numeric);
    ASSERT r.a=0.5 AND r.b=0.5 AND r.c=0.5 AND scale(r.c)=1000,q;
    SELECT ARRAY[ROW('n',gql.pack_node_reference('prop_map',id))::gql.parameter]
        INTO STRICT args FROM prop_map.nodes WHERE 'S'=ANY(labels);
    -- Direct IV011 arithmetic is the minimum case. The second
    -- projection combines dynamic results (GV65). Neither flag call
    -- receives the runtime types of the parameter array.
    FOREACH q IN ARRAY ARRAY[
        'RETURN $n.i/2 AS a,$n.f/2 AS b',
        'RETURN CASE WHEN TRUE THEN $n.i/2 ELSE $n.f/2 END AS a,
                COALESCE($n.f/2,$n.i/2) AS b'
    ] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'prop_map')),q;
        SELECT * INTO STRICT r FROM gql.request(q,args) AS t(a gql.property_scalar,b gql.property_scalar);
        ASSERT (gql.unpack_numeric_scalar(r.a)).exact=0.5 AND
               (gql.unpack_numeric_scalar(r.b)).approximate=0.5,q;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $numeric_admissibility$;
DROP FUNCTION pg_temp.numeric_admissibility();

-- §4.16.5.2, §20.7. The static suffix is itself a COALESCE even
-- when an earlier property is dynamic. Compare both execution paths.
-- §4.6.2 D5. Check the diagnostic in the handler and roll back
-- outside its subtransaction before continuing the same loop.
DO $numeric_sites$
DECLARE
    q text;
    pred text;
    pre text;
    detail text;
    msg text;
    result boolean;
    r record;
    x numeric;
    args gql.parameter[];
    largest numeric := (power(2::numeric,53)-1)*power(2::numeric,971);
    least_pos numeric := power(5::numeric,1074)*1e-1074::numeric;
BEGIN
    PERFORM gql.request('SESSION SET GRAPH prop_map');
    FOREACH pre IN ARRAY ARRAY['',repeat('n.i=0 OR ',256)] LOOP
        FOREACH pred IN ARRAY ARRAY[
            'COALESCE(n.m,9007199254740993,1e0)=9007199254740992',
            'COALESCE(n.m,n.m,-9007199254740995,1e0)=-9007199254740996',
            'COALESCE(n.m,9007199254740993,n.m,1e0)=9007199254740993',
            'COALESCE(n.i,1/0,1e0)=1',
            'COALESCE(n.m,COALESCE(n.m,9007199254740993,1e0))<>9007199254740993',
            'COALESCE(n.m,1,1/2)=1'
        ] LOOP
            q := 'MATCH (n:S) RETURN '||pre||pred||' AS v';
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))
                =ARRAY['GA04@1'],q;
            SELECT v INTO STRICT result FROM gql.request(q) AS t(v boolean);
            ASSERT result,pred;
            q := 'MATCH (n:S) WHERE '||pre||pred||' RETURN TRUE AS v';
            SELECT v INTO STRICT result FROM gql.request(q) AS t(v boolean);
            ASSERT result,pred;
        END LOOP;
        -- Implicit conversion accepts an outlying source if it rounds
        -- to a nonzero finite endpoint. Strict stores below reject it.
        FOREACH x IN ARRAY ARRAY[largest+1,-largest-1,least_pos-1e-1075::numeric,-least_pos+1e-1075::numeric] LOOP
            args := ARRAY[ROW('x',gql.pack_exact_scalar(x))::gql.parameter,
                          ROW('y',gql.pack_exact_scalar(sign(x)*CASE WHEN abs(x)>1 THEN largest ELSE least_pos END))::gql.parameter];
            q := 'MATCH (n:S) RETURN '||pre||'COALESCE(n.m,$x,1e0)=$y AS v';
            SELECT v INTO STRICT result FROM gql.request(q,args) AS t(v boolean);
            ASSERT result,x;
        END LOOP;
        FOREACH x IN ARRAY ARRAY[1e-16383::numeric,-1e-16383::numeric,1e1000::numeric,-1e1000::numeric] LOOP
            args := ARRAY[ROW('x',gql.pack_exact_scalar(x))::gql.parameter];
            q := 'MATCH (n:S) RETURN '||pre||'COALESCE(n.m,$x,1e0)=0 AS v';
            BEGIN
                PERFORM FROM gql.request(q,args) AS t(v boolean);
                RAISE EXCEPTION 'accepted out-of-range selected value';
            EXCEPTION WHEN SQLSTATE '22003' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL, msg = MESSAGE_TEXT;
                ASSERT detail='Status: error: data exception - numeric value out of range' AND length(msg)<128;
            END;
            ROLLBACK;
            q := 'MATCH (n:S) RETURN '||pre||'COALESCE(n.i,$x,1e0)=1 AS v';
            ASSERT (SELECT v FROM gql.request(q,args) AS t(v boolean));
        END LOOP;
    END LOOP;
    args := ARRAY[ROW('x',gql.pack_exact_scalar(1e-16383::numeric))::gql.parameter];
    SELECT * INTO STRICT r FROM gql.request('MATCH (n:S) RETURN
        COALESCE(n.m,1,$x) AS a, COALESCE(n.m,1e0,$x) AS b,
        CASE WHEN TRUE THEN 1 ELSE $x END AS c',args)
        AS t(a gql.property_scalar,b gql.property_scalar,c numeric);
    ASSERT (gql.unpack_numeric_scalar(r.a)).exact=1 AND scale((gql.unpack_numeric_scalar(r.a)).exact)=16383;
    ASSERT gql.property_scalar_send(r.b)=gql.property_scalar_send(gql.pack_property_scalar(1::float8));
    ASSERT r.c=1 AND scale(r.c)=16383;
    PERFORM gql.request('SESSION CLOSE');
END $numeric_sites$;

-- §4.16.5.2. Repeated stable operands use an arithmetic roster.
-- Compare a single occurrence and a captured chain. The conversion
-- can be inside a captured primary or applied to the final result.
DO $captured_numeric_sites$
DECLARE
    width int;
    form text;
    suffix text;
    q text;
    x numeric;
    args gql.parameter[];
    msg text;
    detail text;
    got boolean;
    r record;
BEGIN
    PERFORM gql.request('SESSION SET GRAPH prop_map');
    FOREACH width IN ARRAY ARRAY[1,520] LOOP
        FOREACH x IN ARRAY ARRAY[9007199254740993::numeric,9007199254740995::numeric,
            -9007199254740993::numeric,-9007199254740995::numeric,
            1e1000::numeric,-1e1000::numeric,1e-16383::numeric,-1e-16383::numeric] LOOP
            args := ARRAY[ROW('x',gql.pack_exact_scalar(x))::gql.parameter,
                ROW('one',gql.pack_exact_scalar(1))::gql.parameter,
                ROW('zero',gql.pack_exact_scalar(0))::gql.parameter,
                ROW('want',gql.pack_exact_scalar(sign(x) * CASE WHEN abs(x)=9007199254740993
                    THEN 9007199254740992 ELSE 9007199254740996 END))::gql.parameter];
            FOREACH form IN ARRAY ARRAY[
                'CASE WHEN TRUE THEN $x'||repeat('+$zero',width)||' ELSE 0e0 END',
                'COALESCE($x'||repeat('*$one',width)||',0e0)',
                '0+COALESCE(n.m,$x,0e0)'||repeat('+$zero',width),
                '1*CASE WHEN n.i=1 THEN $x ELSE 0e0 END'||repeat('*$one',width)
            ] LOOP
                q := 'MATCH (n:S) RETURN '||form||'=$want AS v';
                BEGIN
                    SELECT v INTO STRICT got FROM gql.request(q,args) t(v boolean);
                    ASSERT abs(x) BETWEEN 1 AND 1e20 AND got,q;
                EXCEPTION WHEN SQLSTATE '22003' THEN
                    GET STACKED DIAGNOSTICS msg=MESSAGE_TEXT,detail=PG_EXCEPTION_DETAIL;
                    ASSERT abs(x) NOT BETWEEN 1 AND 1e20 AND length(msg)<128
                        AND detail='Status: error: data exception - numeric value out of range',q;
                END;
                IF abs(x) NOT BETWEEN 1 AND 1e20 THEN
                    ROLLBACK;
                END IF;
            END LOOP;
            -- A skipped conversion must neither overflow nor underflow.
            q := 'MATCH (n:S) RETURN COALESCE(n.i,$x'||repeat('+$zero',width)||',0e0)=1 AS v';
            SELECT v INTO STRICT got FROM gql.request(q,args) t(v boolean);
            ASSERT got,q;
        END LOOP;
        args := ARRAY[ROW('one',gql.pack_exact_scalar(1.00))::gql.parameter];
        suffix := repeat('*$one',width);
        q := 'RETURN CASE WHEN TRUE THEN 1 ELSE 1'||suffix||' END AS skipped,
            COALESCE(1'||suffix||',1) AS chosen,AVG(1'||suffix||') AS mean';
        SELECT * INTO STRICT r FROM gql.request(q,args) t(a numeric,b numeric,c numeric);
        ASSERT r.a=1 AND r.b=1 AND r.c=1 AND scale(r.a)=2*width AND scale(r.b)=2*width
            AND scale(r.c)=2*width+19,q;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $captured_numeric_sites$;

-- The quotient has scale 1000. Approach a half unit from either
-- side with the smallest supported decimal increment. At the maximum
-- AVG scale the two-row mean can likewise fall exactly at a midpoint.
DO $nearest_exact$
DECLARE
    unit numeric := 1e-1000::numeric;
    tiny numeric := 1e-16383::numeric;
    result numeric;
    args gql.parameter[];
    want numeric;
    q text;
    signum integer;
BEGIN
    FOREACH signum IN ARRAY ARRAY[-1,1] LOOP
        FOR offset_units IN -1..1 LOOP
            args := ARRAY[ROW('x',gql.pack_exact_scalar(signum*(3*unit+offset_units*tiny)))::gql.parameter];
            q := 'RETURN $x/2 AS v';
            SELECT v INTO STRICT result FROM gql.request(q,args) AS t(v numeric);
            want := signum*CASE WHEN offset_units<0 THEN unit ELSE 2*unit END;
            ASSERT result=want AND scale(result)=1000,offset_units;
        END LOOP;
        args := ARRAY[ROW('x',gql.pack_exact_scalar(signum*tiny))::gql.parameter,
                      ROW('y',gql.pack_exact_scalar(signum*2*tiny))::gql.parameter];
        q := 'USE prop_map MATCH (n) WHERE n.i=1 OR n.i=2 RETURN
              AVG(CASE WHEN n.i=1 THEN $x ELSE $y END) AS v GROUP BY ()';
        SELECT v INTO STRICT result FROM gql.request(q,args) AS t(v numeric);
        ASSERT result=signum*2*tiny AND scale(result)=16383,signum;
    END LOOP;
END $nearest_exact$;

-- §4.16.5.2, IA007. The last decimal in an exact quotient at scale
-- 1000 can absorb less than half a unit beyond either finite endpoint.
-- A carry at the tie would require a 131073rd integral digit.
DO $exact_endpoints$
DECLARE
    limit_at_scale numeric := (repeat('9',131072)||'.'||repeat('9',1000))::numeric;
    half_unit numeric := 5e-1001::numeric;
    last_place numeric := 1e-16383::numeric;
    arg gql.parameter[];
    got numeric;
    detail text;
    s integer;
BEGIN
    FOREACH s IN ARRAY ARRAY[-1,1] LOOP
        FOR side IN -1..1 LOOP
            arg := ARRAY[ROW('x',gql.pack_exact_scalar(s*(limit_at_scale+half_unit+side*last_place)))::gql.parameter];
            BEGIN
                SELECT v INTO STRICT got FROM gql.request('RETURN $x/1 AS v',arg) AS t(v numeric);
                ASSERT side<0 AND got=s*limit_at_scale AND scale(got)=1000;
            EXCEPTION WHEN SQLSTATE '22003' THEN
                GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                ASSERT side>=0 AND detail='Status: error: data exception - numeric value out of range';
            END;
            IF side>=0 THEN
                ROLLBACK;
            END IF;
        END LOOP;
    END LOOP;
END $exact_endpoints$;

-- §4.16.5.2, IA005/IA006. Use the last decimal place of the widest
-- exact input to distinguish a tie from its two neighbours. The first
-- and last ties are the boundaries for underflow and overflow.
DO $binary64_endpoints$
DECLARE
    least_unit numeric := power(5::numeric,1074)*1e-1074::numeric;
    half_unit numeric := power(5::numeric,1075)*1e-1075::numeric;
    overflow_tie numeric := (power(2::numeric,54)-1)*power(2::numeric,970);
    last_place numeric := 1e-16383::numeric;
    arg gql.parameter[];
    r record;
    item record;
    s integer;
    want text;
    q text;
    detail text;
    ok boolean;
BEGIN
    PERFORM gql.request('SESSION SET GRAPH prop_map');
    FOR item IN SELECT * FROM (VALUES
        (half_unit,NULL,NULL,'0000000000000001'),
        (power(2::numeric,52)*least_unit-half_unit,'000fffffffffffff','0010000000000000','0010000000000000'),
        (1-power(5::numeric,54)*1e-54::numeric,'3fefffffffffffff','3ff0000000000000','3ff0000000000000'),
        (1+power(5::numeric,53)*1e-53::numeric,'3ff0000000000000','3ff0000000000000','3ff0000000000001'),
        (overflow_tie,'7fefffffffffffff',NULL,NULL)
    ) AS t(tie,below,at_tie,above) LOOP
        FOR side IN -1..1 LOOP
            FOREACH s IN ARRAY ARRAY[-1,1] LOOP
                arg := ARRAY[ROW('x',gql.pack_exact_scalar(s*(item.tie+side*last_place)))::gql.parameter];
                want := CASE side WHEN -1 THEN item.below WHEN 0 THEN item.at_tie ELSE item.above END;
                IF want IS NOT NULL THEN
                    SELECT * INTO STRICT r FROM gql.request('MATCH (n:S) RETURN
                        CASE WHEN TRUE THEN $x ELSE 0e0 END AS a,
                        CASE n.i WHEN 1 THEN $x ELSE 0e0 END AS b,
                        COALESCE($x,0e0) AS c, COALESCE(n.m,$x,0e0) AS d',arg)
                        AS t(a float8,b float8,c float8,d gql.property_scalar);
                    ASSERT float8send(abs(r.a))=decode(want,'hex') AND sign(r.a)=s;
                    ASSERT float8send(r.b)=float8send(r.a) AND float8send(r.c)=float8send(r.a);
                    ASSERT gql.property_scalar_send(r.d)=gql.property_scalar_send(gql.pack_property_scalar(r.a));
                    arg := arg || ROW('y',gql.pack_property_scalar(r.a))::gql.parameter;
                ELSE
                    arg := arg || ROW('y',gql.pack_property_scalar(0::float8))::gql.parameter;
                END IF;
                FOREACH q IN ARRAY ARRAY[
                    'CASE WHEN TRUE THEN $x ELSE 0e0 END',
                    repeat('n.i=0 OR ',256)||'COALESCE(n.m,$x,0e0)'
                ] LOOP
                    BEGIN
                        SELECT v INTO STRICT ok FROM gql.request('MATCH (n:S) RETURN '||q||'=$y AS v',arg)
                            AS t(v boolean);
                        ASSERT want IS NOT NULL AND ok;
                    EXCEPTION WHEN SQLSTATE '22003' THEN
                        GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                        ASSERT want IS NULL AND detail='Status: error: data exception - numeric value out of range';
                        ASSERT length(SQLERRM)<128;
                    END;
                    IF want IS NULL THEN
                        ROLLBACK;
                    END IF;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $binary64_endpoints$;

-- Keep aggregation and arithmetic limits separate from implicit casts.
-- These two adjacent ties choose opposite endpoints for SUM and AVG.
DO $binary64_aggregates$
DECLARE
    s integer;
    q text;
    args gql.parameter[];
    r record;
    v numeric;
    expected numeric;
BEGIN
    FOREACH s IN ARRAY ARRAY[-1,1] LOOP
        FOREACH v IN ARRAY ARRAY[9007199254740992::numeric,9007199254740994::numeric] LOOP
            args := ARRAY[ROW('x',gql.pack_property_scalar((s*v)::float8))::gql.parameter,
                          ROW('y',gql.pack_property_scalar((s*(v+2))::float8))::gql.parameter,
                          ROW('z',gql.pack_property_scalar(s::float8))::gql.parameter];
            q := 'USE prop_map MATCH (n) WHERE n.i=1 OR n.i=2 RETURN
                SUM(CASE WHEN n.i=1 THEN $x ELSE $z END) AS a,
                AVG(CASE WHEN n.i=1 THEN $x ELSE $y END) AS b GROUP BY ()';
            SELECT * INTO STRICT r FROM gql.request(q,args) AS t(a float8,b float8);
            expected := s*CASE WHEN v=9007199254740992 THEN v ELSE v+2 END;
            ASSERT float8send(r.a)=float8send(expected::float8);
            ASSERT float8send(r.b)=float8send(expected::float8);
        END LOOP;
        FOREACH v IN ARRAY ARRAY[(power(2::numeric,53)-1)*power(2::numeric,971)+1,
                                 power(5::numeric,1074)*1e-1074::numeric-1e-16383::numeric] LOOP
            args := ARRAY[ROW('x',gql.pack_exact_scalar(s*v))::gql.parameter];
            BEGIN
                PERFORM FROM gql.request('RETURN $x+0e0 AS a',args) AS t(a float8);
                RAISE EXCEPTION 'accepted arithmetic outside the unrounded range';
            EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
END $binary64_aggregates$;

-- The staged planner resolves the static suffix after binding grouped
-- properties. No earlier property may be coerced to the suffix type.
DO $grouped_numeric_sites$
DECLARE
    q text;
    ok boolean;
    x gql.property_scalar;
    args gql.parameter[] := ARRAY[ROW('x',gql.pack_exact_scalar(9007199254740993))::gql.parameter];
BEGIN
    PERFORM gql.request('SESSION SET GRAPH prop_map');
    FOREACH q IN ARRAY ARRAY[
        'MATCH (n:S) RETURN COALESCE(n.m,$x,1e0)=9007199254740992 AS v GROUP BY n',
        'MATCH (n:S) RETURN COALESCE(n.m,$x,1e0)=MAX(9007199254740992) AS v GROUP BY n',
        'MATCH (n:S) RETURN COALESCE(n.m,n.m,$x,1e0)+0=9007199254740992 AS v GROUP BY n.m',
        'MATCH (n:S) RETURN COALESCE(n.m,$x,n.m,1e0)=9007199254740993 AS v GROUP BY n',
        'MATCH (n:S) RETURN CASE WHEN COALESCE(n.m,$x,1e0)=$x THEN FALSE ELSE TRUE END AS v GROUP BY n',
        'MATCH (n:S) RETURN n.m AS m NEXT RETURN COALESCE(m,$x,1e0)=9007199254740992 AS v GROUP BY m'
    ] LOOP
        SELECT v INTO STRICT ok FROM gql.request(q,args) AS t(v boolean);
        ASSERT ok,q;
    END LOOP;
    SELECT v INTO STRICT x FROM gql.request(
        'MATCH (n:S) RETURN COALESCE(n.m,1,1/2) AS v GROUP BY n') AS t(v gql.property_scalar);
    ASSERT (gql.unpack_numeric_scalar(x)).exact=1 AND scale((gql.unpack_numeric_scalar(x)).exact)=1000;
    PERFORM gql.request('SESSION CLOSE');
END $grouped_numeric_sites$;

-- §4.16.5.2 D14. Use a mathematically ordered set, including numbers
-- that would compare equal after a lossy cast to the other operand.
DO $numeric_comparability$
DECLARE
    frames gql.property_scalar[] := ARRAY[
        gql.pack_exact_scalar(-1e1000::numeric),
        gql.pack_property_scalar('-1.7976931348623157e308'::float8),
        gql.pack_exact_scalar(-9007199254740993::numeric),
        gql.pack_property_scalar(-9007199254740992::float8),
        gql.pack_property_scalar('-2147483648'::integer),
        gql.pack_property_scalar('-0'::float8),
        gql.pack_property_scalar(0),
        gql.pack_exact_scalar(0.000),
        gql.pack_exact_scalar(1e-16383::numeric),
        gql.pack_property_scalar('5e-324'::float8),
        gql.pack_exact_scalar(0.1),
        gql.pack_property_scalar(0.1::float8),
        gql.pack_exact_scalar(1.000),
        gql.pack_property_scalar(1),
        gql.pack_property_scalar(1::float8),
        gql.pack_property_scalar(2147483647),
        gql.pack_property_scalar(9007199254740992::float8),
        gql.pack_exact_scalar(9007199254740993::numeric),
        gql.pack_property_scalar('1.7976931348623157e308'::float8),
        gql.pack_exact_scalar(1e1000::numeric)];
    ranks int[] := ARRAY[1,2,3,4,5,6,6,6,7,8,9,10,11,11,11,12,13,14,15,16];
    width int := cardinality(frames);
    q text;
    expr text;
    suffix text;
    result record;
    lt int;
    rt int;
    seen int;
    id gql.graphid;
    idx int;
    checked boolean[];
    args gql.parameter[];
    ordering int[];
    comparison_prefix text;
BEGIN
    PERFORM gql.request('CREATE GRAPH cmp_nums ANY');
    PERFORM gql.request('SESSION SET GRAPH cmp_nums');
    FOR i IN 1..width LOOP
        FOR j IN 1..width LOOP
            INSERT INTO cmp_nums._ids(kind) VALUES ('n') RETURNING _ids.id INTO id;
            INSERT INTO cmp_nums.nodes(id,labels,properties)
                VALUES (id,ARRAY['A'],gql.pack_property_map(ARRAY['i','j','a','b'],ARRAY[
                    gql.pack_property_scalar(i),gql.pack_property_scalar(j),frames[i],frames[j]]));
        END LOOP;
    END LOOP;
    FOREACH expr IN ARRAY ARRAY[
        'n.a','MIN(n.a)','MAX(n.a)','CASE '||repeat('WHEN FALSE THEN n.b ',520)||'ELSE n.a END'
    ] LOOP
        suffix := CASE WHEN expr='MIN(n.a)' THEN ' GROUP BY n' ELSE '' END;
        q := format('MATCH (n:A) RETURN n.i AS i,n.j AS j,
            %1$s=n.b AS eq,%1$s<>n.b AS ne,%1$s<n.b AS lt,
            %1$s<=n.b AS le,%1$s>n.b AS gt,%1$s>=n.b AS ge%2$s',expr,suffix);
        IF suffix='' THEN
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))
                =ARRAY['GA04@1'],left(q,80);
        ELSE
            ASSERT (SELECT array_agg(feature_id||'@'||character_position ORDER BY character_position)
                    =ARRAY['GA04@1','GQ15@'||strpos(q,'GROUP BY')] FROM gql.flag(q)),q;
        END IF;
        seen := 0;
        checked := array_fill(false,ARRAY[width*width]);
        FOR result IN SELECT * FROM gql.request(q) t(i gql.property_scalar,j gql.property_scalar,
            eq bool,ne bool,lt bool,le bool,gt bool,ge bool) LOOP
            idx := ((gql.unpack_numeric_scalar(result.i)).exact::int-1)*width+
                (gql.unpack_numeric_scalar(result.j)).exact::int;
            ASSERT NOT checked[idx],idx;
            checked[idx] := true;
            lt := ranks[((gql.unpack_numeric_scalar(result.i)).exact)::int];
            rt := ranks[((gql.unpack_numeric_scalar(result.j)).exact)::int];
            ASSERT result.eq=(lt=rt) AND result.ne=(lt<>rt) AND result.lt=(lt<rt)
                AND result.le=(lt<=rt) AND result.gt=(lt>rt) AND result.ge=(lt>=rt),left(q,80);
            seen := seen+1;
        END LOOP;
        ASSERT seen=width*width AND false<>ALL(checked),seen;
    END LOOP;
    -- Simple CASE and NULLIF use comparison semantics too. A
    -- distinct projection uses the same numeric order for these
    -- finite non-NULL values despite different physical tags.
    q := 'MATCH (n:A) RETURN n.i AS i,n.j AS j,
        CASE n.a WHEN n.b THEN TRUE ELSE FALSE END AS cmpeq,
        NULLIF(n.a,n.b) IS NULL AS cmpnull';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))
        =ARRAY['GA04@1'],q;
    seen := 0;
    FOR result IN SELECT * FROM gql.request(q) t(i gql.property_scalar,j gql.property_scalar,
        same bool,missing bool) LOOP
        lt := ranks[(gql.unpack_numeric_scalar(result.i)).exact::int];
        rt := ranks[(gql.unpack_numeric_scalar(result.j)).exact::int];
        ASSERT result.same=(lt=rt) AND result.missing=(lt=rt),format('%s %s',lt,rt);
        seen := seen+1;
    END LOOP;
    ASSERT seen=width*width;
    q := 'MATCH (n:A) RETURN DISTINCT n.a AS v';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))
        =ARRAY['GA04@1'],q;
    ASSERT (SELECT count(*)=16 FROM gql.request(q) t(v gql.property_scalar));
    -- Exercise both mixed JSON/typed directions as well as the
    -- property/property comparisons. No implicit arithmetic conversion.
    FOR j IN 1..width LOOP
        args := ARRAY[ROW('p',frames[j])::gql.parameter];
        FOREACH comparison_prefix IN ARRAY ARRAY['',repeat('n.i=0 OR ',256)] LOOP
            q := format('MATCH (n:A) WHERE n.j=%s RETURN n.i AS i,
                %s n.a<$p AS lt, $p<n.a AS gt, $p=n.a AS eq',j,comparison_prefix);
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))
                =ARRAY['GA04@1'],j;
            seen := 0;
            FOR result IN SELECT * FROM gql.request(q,args) t(i gql.property_scalar,lt bool,gt bool,eq bool) LOOP
                lt := ranks[(gql.unpack_numeric_scalar(result.i)).exact::int];
                rt := ranks[j];
                ASSERT result.lt=(lt<rt) AND result.gt=(lt>rt) AND result.eq=(lt=rt),format('%s %s',lt,rt);
                seen := seen+1;
            END LOOP;
            ASSERT seen=width,seen;
        END LOOP;
    END LOOP;
    q := 'MATCH (n:A) WHERE n.j=1 RETURN n.i AS i,n.a AS a ORDER BY a';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))
        =ARRAY['GA04@1'],q;
    SELECT array_agg(ranks[(gql.unpack_numeric_scalar(i)).exact::int] ORDER BY ord)
        INTO ordering FROM ROWS FROM (gql.request(q) AS (i gql.property_scalar,a gql.property_scalar))
        WITH ORDINALITY AS z(i,a,ord);
    ASSERT ordering=ranks,ordering;
    PERFORM gql.request('SESSION CLOSE');
    PERFORM gql.request('DROP GRAPH cmp_nums');
END $numeric_comparability$;

-- D15–18 and D27. No arithmetic operators are needed to assign a
-- static exact parameter to a FLOAT alternative and then reduce it.
DO $aggregate_assignment$
DECLARE
    args gql.parameter[];
    src text;
    agg text;
    v numeric;
    f float8;
    target numeric;
    q text;
    detail text;
    message text;
    item record;
BEGIN
    PERFORM gql.request('SESSION SET GRAPH prop_map');
    FOR item IN SELECT * FROM (VALUES
        (9007199254740993::numeric,9007199254740992::numeric),
        (9007199254740995::numeric,9007199254740996::numeric),
        (1e1000::numeric,NULL),(1e-16383::numeric,NULL)
    ) t(x,y) LOOP
        FOREACH v IN ARRAY ARRAY[item.x,-item.x] LOOP
            target := sign(v)*item.y;
            args := ARRAY[ROW('x',gql.pack_exact_scalar(v))::gql.parameter,
                ROW('nf',gql.pack_null_parameter('float8'))::gql.parameter];
            FOREACH src IN ARRAY ARRAY[
                'CASE WHEN n.i=1 THEN $x ELSE 0e0 END',
                'CASE n.i WHEN 1 THEN $x ELSE 0e0 END',
                'COALESCE($x,0e0)',
                'CASE WHEN TRUE THEN $x ELSE $nf END',
                'COALESCE($x,$nf)',
                'CASE WHEN n.i=1 THEN $x ELSE NULLIF(1e0,1e0) END',
                'COALESCE($x,CASE WHEN n.i=1 THEN NULL ELSE 0e0 END)',
                'CASE '||repeat('WHEN FALSE THEN 0e0 ',520)||'WHEN n.i=1 THEN $x ELSE 0e0 END'
            ] LOOP
                FOREACH agg IN ARRAY ARRAY['%s','MIN(%s)','MAX(%s)','SUM(%s)','AVG(%s)'] LOOP
                    q := 'MATCH (n:S) RETURN '||format(agg,src)||' AS x';
                    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))
                        =ARRAY['GA04@1'],left(q,84);
                    BEGIN
                        SELECT x INTO STRICT f FROM gql.request(q,args) r(x float8);
                        ASSERT target IS NOT NULL AND float8send(f)=float8send(target::float8),left(q,84);
                    EXCEPTION WHEN SQLSTATE '22003' THEN
                        GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL,message=MESSAGE_TEXT;
                        ASSERT target IS NULL AND length(message)<128 AND
                            detail='Status: error: data exception - numeric value out of range',left(q,84);
                    END;
                    IF target IS NULL THEN
                        ROLLBACK;
                    END IF;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $aggregate_assignment$;

-- A skipped exact branch can set a scale exceeding PostgreSQL's
-- ordinary numeric typmod limit. Retain every digit of the selected
-- value, including when the integer and fractional bounds meet.
DO $exact_assignment_scales$
DECLARE
    args gql.parameter[];
    src text;
    agg text;
    v numeric;
    got numeric;
    target_scale int;
    q text;
    places int;
BEGIN
    PERFORM gql.request('SESSION SET GRAPH prop_map');
    FOREACH places IN ARRAY ARRAY[0,2,1001,16364,16365,16383] LOOP
        FOREACH v IN ARRAY ARRAY[9007199254740993::numeric,-9007199254740993::numeric,
            (repeat('9',131072))::numeric] LOOP
            args := ARRAY[ROW('x',gql.pack_exact_scalar(v))::gql.parameter,
                ROW('pad',gql.pack_exact_scalar(round(0::numeric,places)))::gql.parameter,
                ROW('np',gql.pack_null_parameter('numeric',places))::gql.parameter];
            FOREACH src IN ARRAY ARRAY[
                'CASE WHEN n.i=1 THEN $x ELSE $pad END',
                'CASE n.i WHEN 1 THEN $x ELSE $pad END',
                'COALESCE($x,$pad)',
                'CASE WHEN TRUE THEN $x ELSE $np END',
                'COALESCE($x,$np)',
                'CASE WHEN n.i=1 THEN $x ELSE NULLIF($pad,$pad) END',
                'COALESCE($x,CASE WHEN n.i=1 THEN NULL ELSE $pad END)',
                'CASE '||repeat('WHEN FALSE THEN 0 ',520)||'WHEN n.i=1 THEN $x ELSE $pad END'
            ] LOOP
                FOREACH agg IN ARRAY ARRAY['%s','MIN(%s)','MAX(%s)','SUM(%s)','AVG(%s)'] LOOP
                    target_scale := CASE WHEN agg='AVG(%s)' THEN least(places+19,16383) ELSE places END;
                    q := 'MATCH (n:S) RETURN '||format(agg,src)||' AS x';
                    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))
                        =ARRAY['GA04@1'],left(q,84);
                    SELECT x INTO STRICT got FROM gql.request(q,args) r(x numeric);
                    ASSERT got=v AND scale(got)=target_scale,format('%s at scale %s got %s',
                        left(q,84),target_scale,scale(got));
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $exact_assignment_scales$;

-- A shared EXISTS predicate must respect the operands of each
-- occurrence. The final assignment can be selected or skipped.
-- The root has no fields. Each written child MATCH introduces n and
-- reports GA04 at its own position, even when the plan is reused.
DO $shared_numeric_assignment$
DECLARE
    args gql.parameter[];
    arm constant text :=
        'WHEN NOT EXISTS { MATCH (n:S) WHERE COALESCE(n.m,$one,0e0)=1 RETURN n } THEN 0 ';
    prefix constant text := 'RETURN CASE '||repeat(arm,520);
    positions constant text[] := ARRAY(
        SELECT 'GA04@'||(strpos(prefix,'MATCH')+i*length(arm))
        FROM generate_series(0,519) AS t(i) ORDER BY i)
        || ARRAY['GA04@'||(length(prefix)+length('WHEN EXISTS { ')+1)];
    v numeric;
    probe record;
    q text;
    got numeric;
    detail text;
    target numeric;
    item record;
BEGIN
    PERFORM gql.request('SESSION SET GRAPH prop_map');
    FOR item IN SELECT * FROM (VALUES
        (9007199254740993::numeric,9007199254740992::numeric),
        (9007199254740995::numeric,9007199254740996::numeric),
        (1e1000::numeric,NULL),(1e-16383::numeric,NULL)
    ) t(x,y) LOOP
        FOREACH v IN ARRAY ARRAY[item.x,-item.x] LOOP
            target := sign(v)*item.y;
            args := ARRAY[ROW('x',gql.pack_exact_scalar(v))::gql.parameter,
                ROW('one',gql.pack_exact_scalar(1))::gql.parameter,
                ROW('wanted',gql.pack_exact_scalar(coalesce(target,0)))::gql.parameter];
            FOR probe IN SELECT * FROM (VALUES
                ('COALESCE(n.m,$x,0e0)=$wanted',1,true),
                ('COALESCE(n.m,$x,0e0)=$x',0,true),
                ('COALESCE(n.i,$x,0e0)=1',1,false),
                ('COALESCE(n.i,$x,0e0)=0',0,false)
            ) t(src,want,reached) LOOP
                q := prefix||'WHEN EXISTS { MATCH (n:S) WHERE '||probe.src||' RETURN n } THEN 1 ELSE 0 END AS v';
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                             ORDER BY character_position)=positions,probe.src;
                BEGIN
                    SELECT x INTO STRICT got FROM gql.request(q,args) r(x numeric);
                    ASSERT (target IS NOT NULL OR NOT probe.reached) AND got=probe.want,probe.src;
                EXCEPTION WHEN SQLSTATE '22003' THEN
                    GET STACKED DIAGNOSTICS detail=PG_EXCEPTION_DETAIL;
                    ASSERT target IS NULL AND probe.reached AND
                        detail='Status: error: data exception - numeric value out of range',probe.src;
                END;
                IF target IS NULL AND probe.reached THEN
                    ROLLBACK;
                END IF;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
END $shared_numeric_assignment$;

-- §18.9 SR 29–46, Cor. 1 CR 17. The three syntax contexts must agree on
-- numeric domains regardless of spelling, SQL carrier or nullability.
DO $numeric_syntax$
DECLARE
    item record;
    spelling text;
    q text;
    upper_bound numeric;
    lower_bound numeric;
    got boolean;
    f float8;
    decl constant text := 'CREATE GRAPH TYPE gt AS { NODE TYPE A (:A { x :: %s }), NODE TYPE B (:B { x :: %s }) }';
BEGIN
    FOR item IN SELECT * FROM (VALUES
        (8, false, ARRAY['INT8','INTEGER8','SIGNED INTEGER8']),
        (16,false, ARRAY['SMALLINT','SMALL INTEGER','SIGNED SMALL INTEGER','INT16','INTEGER16','SIGNED INTEGER16']),
        (32,false, ARRAY['INT','INTEGER','SIGNED INTEGER','INT32','INTEGER32','SIGNED INTEGER32','INT(1)','INT(9)']),
        (64,false, ARRAY['BIGINT','BIG INTEGER','SIGNED BIG INTEGER','INT64','INTEGER64','SIGNED INTEGER64',
                        'INTEGER(10)','SIGNED INTEGER(18)']),
        (128,false,ARRAY['INT128','INTEGER128','SIGNED INTEGER128','INT(19)','INT(38)']),
        (256,false,ARRAY['INT256','INTEGER256','SIGNED INTEGER256','INT(39)','INT(255)']),
        (8, true, ARRAY['UINT8','UNSIGNED INTEGER8']),
        (16,true, ARRAY['USMALLINT','UNSIGNED SMALL INTEGER','UINT16','UNSIGNED INTEGER16']),
        (32,true, ARRAY['UINT','UNSIGNED INTEGER','UINT32','UNSIGNED INTEGER32','UINT(1)','UNSIGNED INTEGER(9)']),
        (63,true, ARRAY['UINT(10)','UNSIGNED INTEGER(18)']),
        (64,true, ARRAY['UBIGINT','UNSIGNED BIG INTEGER','UINT64','UNSIGNED INTEGER64']),
        (128,true,ARRAY['UINT128','UNSIGNED INTEGER128','UINT(19)','UINT(38)']),
        (256,true,ARRAY['UINT256','UNSIGNED INTEGER256','UINT(39)','UNSIGNED INTEGER(256)'])
    ) AS widths(bits,uns,names) LOOP
        upper_bound := trunc(power(2::numeric,item.bits - CASE WHEN item.uns THEN 0 ELSE 1 END));
        lower_bound := CASE WHEN item.uns THEN 0 ELSE -upper_bound END;
        FOREACH spelling IN ARRAY item.names LOOP
            ASSERT NOT EXISTS (SELECT FROM gql.flag(format(decl,item.names[1],spelling))
                               WHERE feature_id = 'GG26'), spelling;
            q := format('RETURN CAST(%1$s AS %3$s) = %1$s AND CAST(%2$s AS %3$s) = %2$s
                        AND %1$s IS TYPED %3$s AND %2$s IS TYPED %3$s
                        AND %4$s IS NOT TYPED %3$s AND %5$s IS NOT TYPED %3$s
                        AND NULL IS TYPED %3$s AND NULL IS NOT TYPED %3$s NOT NULL AS v',
                        lower_bound,upper_bound-1,spelling,lower_bound-1,upper_bound);
            SELECT v INTO STRICT got FROM gql.request(q) AS r(v boolean);
            ASSERT got, spelling;
            q := format('LET x TYPED %1$s = %2$s RETURN x = %2$s AS v',spelling,upper_bound-1);
            ASSERT (SELECT v FROM gql.request(q) AS r(v boolean)), q;
            q := format('LET x TYPED %s = %s RETURN x IS NULL AS v',spelling,upper_bound);
            BEGIN
                PERFORM v FROM gql.request(q) AS r(v boolean);
                RAISE EXCEPTION 'integer overflow accepted for %', q;
            EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
    ASSERT (SELECT a = 4294967295 AND b = 9223372036854775807 AND c = 18446744073709551615
        FROM gql.request('RETURN CAST(4294967295 AS UINT(9)) AS a,
             CAST(9223372036854775807 AS UINT(18)) AS b, CAST(18446744073709551615 AS UINT(19)) AS c')
        AS r(a bigint,b bigint,c numeric));
    FOR item IN SELECT * FROM (VALUES
        (true, ARRAY['REAL','FLOAT32','FLOAT(2)','FLOAT(2,0)','FLOAT(23,7)','FLOAT(23)']),
        (false,ARRAY['FLOAT','FLOAT64','DOUBLE','DOUBLE PRECISION','FLOAT(23,8)','FLOAT(24)',
                     'FLOAT(52,10)','FLOAT(53)'])
    ) AS bands(narrow,names) LOOP
        FOREACH spelling IN ARRAY item.names LOOP
            ASSERT NOT EXISTS (SELECT FROM gql.flag(format(decl,item.names[1],spelling))
                               WHERE feature_id = 'GG26'), spelling;
            q := format('RETURN CAST(1.000000059604644775390625000001 AS %s) AS v',spelling);
            SELECT v INTO STRICT f FROM gql.request(q) AS r(v float8);
            ASSERT f = CASE WHEN item.narrow THEN 1.00000011920928955078125::float8
                            ELSE 1.000000059604644775390625::float8 END, q;
            q := format('LET x TYPED %1$s = 1e-1 RETURN x IS TYPED FLOAT32 AS v',spelling);
            ASSERT (SELECT v = item.narrow FROM gql.request(q) AS r(v boolean)), q;
            q := format('RETURN 1e-1 IS TYPED %s AS v',spelling);
            ASSERT (SELECT v <> item.narrow FROM gql.request(q) AS r(v boolean)), q;
        END LOOP;
    END LOOP;
    FOR item IN SELECT * FROM (VALUES
        ('INT','FLOAT'), ('INT','INT NOT NULL'), ('INT64','UINT(18)'), ('UINT64','UINT(18)'),
        ('FLOAT32','FLOAT(24)'), ('FLOAT(23,7)','FLOAT(23,8)'), ('FLOAT','FLOAT NOT NULL'),
        ('DECIMAL(4,2)','DEC(4,1)'),
        -- Flag-only declarations must not collapse onto a SQL carrier.
        ('INT(256)','INT256'), ('UINT256','UINT(257)'), ('UINT(257)','INT(257)'),
        ('INT(256)','INT(257)'), ('INT(256)','INT(256) NOT NULL'),
        ('FLOAT(24,11)','FLOAT(24,10)'), ('FLOAT(53,0)','FLOAT64'), ('FLOAT64','FLOAT(54)'),
        ('FLOAT16','FLOAT256'), ('FLOAT128','FLOAT64'), ('FLOAT(54,11)','FLOAT(54,12)'),
        ('DECIMAL(2147483648)','DECIMAL'), ('DEC(2147483648)','DEC(2147483649)'),
        ('DEC(9223372036854775807,2147483648)','DEC(9223372036854775807,2147483649)')
    ) AS pairs(a,b) LOOP
        ASSERT EXISTS (SELECT FROM gql.flag(format(decl,item.a,item.b))
                       WHERE feature_id = 'GG26'), item.a || '/' || item.b;
    END LOOP;
    FOR item IN SELECT * FROM (VALUES
        ('DECIMAL(4,2)','DEC(4,2)'), ('DECIMAL(2147483648)','DEC(2147483648,0)'),
        ('INT(256)','SIGNED INTEGER(256)'), ('UINT(257)','UNSIGNED INTEGER(257)'),
        ('FLOAT16','FLOAT16'), ('FLOAT128','FLOAT(112,14)'), ('FLOAT(236,18)','FLOAT256')
    ) AS aliases(a,b) LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(format(decl,item.a,item.b))
                           WHERE feature_id = 'GG26'), item.a || '/' || item.b;
    END LOOP;
    ASSERT (SELECT v FROM gql.request('RETURN CAST(NULL AS FLOAT32) IS NULL AS v') AS r(v boolean));
    ASSERT (SELECT scale(v) = 1000 FROM gql.request('RETURN CAST(0 AS DEC(1000,1000)) AS v') AS r(v numeric));
    FOR item IN SELECT * FROM (VALUES
        ('INT(0)','42000'), ('INT(256)','54000'), ('UINT(257)','54000'),
        ('FLOAT(1)','42000'), ('FLOAT(54)','0A000'), ('FLOAT(53,0)','0A000'),
        ('FLOAT(2,11)','0A000'), ('DEC(0)','42000'), ('DECIMAL(131073)','54000'),
        ('DECIMAL(2,3)','42000')
    ) AS bad(name,code) LOOP
        q := format('RETURN 1 IS TYPED %s AS v',item.name);
        BEGIN
            PERFORM v FROM gql.request(q) AS r(v boolean);
            RAISE EXCEPTION 'invalid numeric declaration accepted for %', q;
        EXCEPTION WHEN OTHERS THEN ASSERT SQLSTATE = item.code, q || ' got ' || SQLSTATE;
        END;
    END LOOP;
    ASSERT (SELECT array_agg(feature_id ORDER BY feature_id) = ARRAY['GV09','GV17']
        FROM gql.flag('RETURN CAST(1 AS DECIMAL(3,1)) AS v') WHERE character_position = 18);
    ASSERT (SELECT array_agg(feature_id ORDER BY feature_id) = ARRAY['GV17']
        FROM gql.flag('RETURN CAST(1 AS DEC) AS v') WHERE character_position = 18);
    ASSERT (SELECT array_agg(feature_id ORDER BY feature_id) = ARRAY['GV22','PGGQL_FLOAT53']
        FROM gql.flag('RETURN CAST(1 AS FLOAT(53)) AS v') WHERE character_position = 18);
END $numeric_syntax$;

-- §4.16.5.2, §20.7–8. The selected integers straddle both orientations
-- of a binary64 tie above 2^53. These statements use the minimum profile.
DO $numeric_conditional$
DECLARE
    item record;
    result float8;
    q text;
    signum integer;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('RETURN CASE WHEN TRUE THEN 9007199254740993 ELSE 0e0 END AS v',9007199254740992),
        ('RETURN CASE 0 WHEN 1 THEN 0e0 ELSE 9007199254740995 END AS v',9007199254740996),
        ('RETURN COALESCE(-9007199254740993,0e0) AS v',-9007199254740992),
        ('RETURN COALESCE(-9007199254740995,0e0) AS v',-9007199254740996)
    ) AS t(q,want) LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(item.q)), item.q;
        SELECT v INTO STRICT result FROM gql.request(item.q) AS r(v float8);
        ASSERT result = item.want::float8, item.q;
    END LOOP;
    -- A wide exact arm sets the precision and even an unselected division
    -- sets the scale. No digits of the chosen integer may be dropped.
    FOREACH q IN ARRAY ARRAY[
        'RETURN CASE WHEN TRUE THEN 2147483648 ELSE 1/3 END AS v',
        'RETURN COALESCE(2147483648,1/3) AS v'
    ] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)), q;
        ASSERT (SELECT v = 2147483648 AND scale(v) = 1000 FROM gql.request(q) AS r(v numeric)), q;
    END LOOP;
    q := 'RETURN COALESCE(2' || repeat('0',308) || ',0e0) AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)), q;
    BEGIN
        PERFORM v FROM gql.request(q) AS r(v float8);
        RAISE EXCEPTION 'selected out of range value accepted';
    EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
    END;
    ROLLBACK;
    ASSERT (SELECT v = 0 FROM gql.request(
        'RETURN COALESCE(0e0,2' || repeat('0',308) || ') AS v') AS r(v float8));
    -- Exact division rounds the two half-unit ties away from zero at
    -- scale 1000. The next larger divisor would erase a nonzero result.
    FOREACH signum IN ARRAY ARRAY[-1,1] LOOP
        q := format('RETURN %s/2%s AS v',signum,repeat('0',1000));
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)), q;
        ASSERT (SELECT v = signum*1e-1000::numeric AND scale(v) = 1000
            FROM gql.request(q) AS r(v numeric)), q;
    END LOOP;
    BEGIN
        PERFORM v FROM gql.request('RETURN 1/2' || repeat('0',999) || '1 AS v') AS r(v numeric);
        RAISE EXCEPTION 'nonzero quotient rounded to zero';
    EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
    END;
    ROLLBACK;
END $numeric_conditional$;

-- §4.16.5.2 and §22.10 GR 4 b vii. Optional typed LET, including its
-- single-target, scalar-union and nested destinations.
DO $numeric_assignment$
DECLARE
    item record;
    q text;
    result float8;
    exact_result numeric;
    args gql.parameter[];
    max32 numeric := 340282346638528859811704183484516925440;
    min32 numeric := power(5::numeric,149) * 1e-149::numeric;
    max64 numeric := (power(2::numeric,53)-1) * power(2::numeric,971);
    min64 numeric := power(5::numeric,1074) * 1e-1074::numeric;
BEGIN
    -- GQ15 puts all three rows in one group. Check both directions
    -- of nearest rounding in the exact AVG implementation.
    ASSERT (SELECT v = 0.3333333333333333333 AND scale(v) = 19
        FROM gql.request('USE prop_map MATCH (n) RETURN AVG(CASE WHEN n.i=1 THEN 1 ELSE 0 END)
                          AS v GROUP BY ()') AS r(v numeric));
    ASSERT (SELECT v = -0.6666666666666666667 AND scale(v) = 19
        FROM gql.request('USE prop_map MATCH (n) RETURN AVG(CASE WHEN n.i=1 THEN 0 ELSE -1 END)
                          AS v GROUP BY ()') AS r(v numeric));
    ASSERT (SELECT v = 1.5 FROM gql.request(
        'USE prop_map MATCH (n:M) LET x TYPED FLOAT32 = n.f RETURN x AS v') AS r(v float8));
    ASSERT (SELECT v = 2 FROM gql.request(
        'USE prop_map MATCH (n:M) LET x TYPED INT = n.i RETURN x AS v') AS r(v numeric));
    ASSERT (SELECT v IS NULL FROM gql.request(
        'USE prop_map MATCH (n:M) LET x TYPED FLOAT = n.missing RETURN x AS v') AS r(v float8));
    -- Exact numbers just either side of a binary32 halfway value must
    -- not first round onto that halfway value in binary64.
    FOR item IN SELECT * FROM (VALUES
        (1.000000059604644775390625,       1),
        (1.000000059604644775390625000001, 1.00000011920928955078125),
        (1.000000178813934326171874999999, 1.00000011920928955078125),
        (1.000000178813934326171875,       1.0000002384185791015625),
        (-1.000000059604644775390625000001,-1.00000011920928955078125),
        (min32,min32),(-max32,-max32),(0,0)
    ) AS t(n,want) LOOP
        q := format('LET x TYPED FLOAT32 = %s+0 RETURN x AS v',item.n);
        SELECT v INTO STRICT result FROM gql.request(q) AS r(v float8);
        ASSERT result = item.want::float8, q;
        args := ARRAY[ROW('p',gql.pack_property_scalar(item.n))::gql.parameter];
        SELECT v INTO STRICT result FROM gql.request('LET x TYPED FLOAT32 = $p RETURN x AS v',args) AS r(v float8);
        ASSERT result = item.want::float8, q;
    END LOOP;
    ASSERT (SELECT v = '1.7976931348623157e308'::float8
        FROM gql.request('LET x TYPED FLOAT = ' || max64 || ' RETURN x AS v') AS r(v float8));
    ASSERT (SELECT v = '5e-324'::float8
        FROM gql.request('LET x TYPED FLOAT = ' || min64 || ' RETURN x AS v') AS r(v float8));
    ASSERT (SELECT v FROM gql.request('LET x TYPED INT8|FLOAT32 = 1.000000059604644775390625000001
        RETURN x = 1.00000011920928955078125 AS v') AS r(v boolean));
    ASSERT (SELECT (v->>0)::float8 = 1.00000011920928955078125::float8
        FROM gql.request('LET x TYPED LIST<FLOAT32> = [1.000000059604644775390625000001]
                          RETURN x AS v') AS r(v jsonb));
    ASSERT (SELECT v FROM gql.request('LET x TYPED DECIMAL(4,2)|FLOAT = 1e-1
        RETURN x IS TYPED FLOAT AS v') AS r(v boolean));
    -- Binary64 0.1 is not exactly decimal 0.10. It takes 55 places.
    ASSERT (SELECT v = 0.1000000000000000055511151231257827021181583404541015625
        FROM gql.request('LET x TYPED DECIMAL(56,55) = 1e-1 RETURN x AS v') AS r(v numeric));
    ASSERT (SELECT v = 9223372036854774784
        FROM gql.request('LET x TYPED INT64 = 9223372036854774784e0 RETURN x AS v') AS r(v numeric));
    FOREACH q IN ARRAY ARRAY['0.25e0','0.250000'] LOOP
        SELECT v INTO STRICT exact_result FROM gql.request(
            'LET x TYPED DECIMAL(5,3) = ' || q || ' RETURN x AS v') AS r(v numeric);
        ASSERT exact_result = 0.25 AND scale(exact_result) = 3, q;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'FLOAT32 = ' || (max32+1),
        'FLOAT32 = ' || (-max32-1),
        'FLOAT32 = ' || (min32-1e-150::numeric),
        'FLOAT = ' || (max64+1),
        'FLOAT = ' || (min64-1e-1075::numeric),
        'FLOAT32 = 1.1e-45',
        'FLOAT32 = 1e100',
        'INT8 = 128',
        'INT8 = -129',
        'INT8 = 127.00000000000000000001',
        'INT64 = 9223372036854775808e0',
        'DECIMAL(4,2) = 1e-1',
        'DECIMAL(4,2) = 99.999',
        'DECIMAL(4,2) = -100.00'
    ] LOOP
        BEGIN
            PERFORM v FROM gql.request('LET x TYPED ' || q || ' RETURN x IS NULL AS v') AS r(v boolean);
            RAISE EXCEPTION 'lossy assignment accepted for %', q;
        EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
        END;
        ROLLBACK;
    END LOOP;
END $numeric_assignment$;

-- §22.10 GR 4 b vii, IA021. Check the binary64 source before narrowing
-- it to binary32, including the SQL and closed graph storage paths.
DO $float32_bounds$
DECLARE
    f float8;
    minimum constant float8 := power(2::float8,-149);
    maximum constant float8 := 340282346638528859811704183484516925440::float8;
BEGIN
    PERFORM gql.execute_ddl('CREATE GRAPH prop_float32 { (:A { f :: FLOAT32 }) }');
    FOREACH f IN ARRAY ARRAY[0, minimum, -minimum, maximum, -maximum, 1.5e-45::float8] LOOP
        ASSERT gql._check_type_bounds(f,6,0,32) = f::float4::float8, f;
        ASSERT gql.property_satisfies(to_jsonb(f),'float8',true,6,0,32), f;
        WITH reserved AS (INSERT INTO prop_float32._ids(kind) VALUES ('n') RETURNING id)
        INSERT INTO prop_float32.nodes(id,labels,properties)
        SELECT id, ARRAY['A'], jsonb_build_object('f',f) FROM reserved;
    END LOOP;
    FOREACH f IN ARRAY ARRAY[1.1e-45::float8, -1.1e-45::float8, 3.41e38::float8, -3.41e38::float8] LOOP
        BEGIN
            PERFORM gql._check_type_bounds(f,6,0,32);
            RAISE EXCEPTION 'out-of-range FLOAT32 accepted for %', f;
        EXCEPTION WHEN SQLSTATE '22003' THEN NULL;
        END;
        ASSERT gql._check_type_bounds(f,ARRAY[6,0,32,0,0,0]) = f, f;
        ASSERT NOT gql.property_satisfies(to_jsonb(f),'float8',false,6,0,32), f;
        BEGIN
            WITH reserved AS (INSERT INTO prop_float32._ids(kind) VALUES ('n') RETURNING id)
            INSERT INTO prop_float32.nodes(id,labels,properties)
            SELECT id, ARRAY['A'], jsonb_build_object('f',f) FROM reserved;
            RAISE EXCEPTION 'out-of-range FLOAT32 stored for %', f;
        EXCEPTION WHEN check_violation THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT count(*) = 6 FROM prop_float32.nodes);
    PERFORM gql.execute_ddl('DROP GRAPH prop_float32');
END $float32_bounds$;

-- §20.9 GR 5 a, §22.7. Use the same two-member group in both stores.
-- Test membership before JSON projection erases the integral FLOAT tag.
DO $$
DECLARE
    g text;
    prefix text;
    item record;
    hit boolean;
BEGIN
    FOREACH g IN ARRAY ARRAY['prop_json','prop_map'] LOOP
        prefix := 'USE ' || g || ' MATCH WALK (a:S)-[e:R]->{2}(b:T) RETURN ';
        FOR item IN SELECT * FROM (VALUES
            ('COLLECT_LIST(CASE WHEN e.x=1 THEN 1e0 ELSE ''x'' END) IS TYPED LIST<FLOAT|STRING>',true),
            ('COLLECT_LIST(CASE e.x WHEN 1 THEN 1e0 ELSE ''s'' END) IS TYPED LIST<INT|STRING>',false),
            ('COLLECT_LIST(CASE WHEN e.x=1 THEN 1 ELSE ''s'' END) IS TYPED LIST<INT>|LIST<STRING>',false),
            ('COLLECT_LIST(CASE WHEN e.x=1 THEN 1e0 ELSE DATE ''2026-12-18'' END) IS TYPED LIST<DATE|FLOAT>',true),
            ('COLLECT_LIST(CASE WHEN e.x=1 THEN [1e0] ELSE ''s'' END) IS TYPED LIST<LIST<INT>|STRING>',false),
            ('COLLECT_LIST(COALESCE(CASE WHEN e.x=1 THEN 1e0 END, ''s'')) IS TYPED LIST<FLOAT|STRING>',true),
            ('MAX(CASE WHEN e.x>0 THEN DATE ''2026-12-18'' ELSE ''s'' END) IS TYPED DATE',true),
            ('MAX(CASE WHEN e.x>0 THEN 1e0 ELSE ''x'' END) IS TYPED INT',false),
            ('MIN(CASE WHEN e.x>0 THEN 1e0 ELSE ''x'' END) IS TYPED FLOAT',true)
        ) AS cases(expr,expected) LOOP
            SELECT v INTO STRICT hit FROM gql.request(prefix || item.expr || ' AS v') AS t(v boolean);
            ASSERT hit=item.expected, g || ' ' || item.expr;
        END LOOP;
        ASSERT (SELECT v=2 FROM gql.request(prefix ||
            $q$COUNT(DISTINCT CASE WHEN e.x=1 THEN 1 ELSE 's' END) AS v$q$) AS t(v bigint));
        ASSERT (SELECT v=2 FROM gql.request(prefix ||
            $q$COUNT(CASE WHEN e.x=1 THEN 1 WHEN e.x>4 THEN 's' END) AS v$q$) AS t(v bigint));
        ASSERT (SELECT v='[1,null]'::jsonb FROM gql.request(prefix ||
            $q$COLLECT_LIST(CASE WHEN e.x=1 THEN 1 WHEN e.x>4 THEN 's' END) AS v$q$) AS t(v jsonb));
        ASSERT (SELECT v='[1,"s"]'::jsonb FROM gql.request(prefix ||
            $q$COLLECT_LIST(CASE WHEN e.x=1 THEN 1 ELSE 's' END) AS v$q$) AS t(v jsonb));
        ASSERT (SELECT v='[]'::jsonb FROM gql.request('USE ' || g ||
            $q$ MATCH WALK (a:S)-[e:R]->{0,1}(b:S) RETURN
            COLLECT_LIST(CASE WHEN e.x=1 THEN 1 ELSE 's' END) AS v$q$) AS t(v jsonb));
        BEGIN
            PERFORM FROM gql.request(prefix ||
                $q$MIN(CASE WHEN e.x=1 THEN 1 ELSE 'x' END) AS v$q$) AS t(v jsonb);
            RAISE EXCEPTION 'incomparable MIN succeeded';
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
        BEGIN
            PERFORM FROM gql.request(prefix ||
                $q$MIN(CASE WHEN e.x=1 THEN DATE '2026-12-18' ELSE 's' END) AS v$q$) AS t(v jsonb);
            RAISE EXCEPTION 'DATE and STRING were compared as strings';
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
        BEGIN
            PERFORM FROM gql.request(prefix ||
                $q$SUM(CASE WHEN e.x>0 THEN 1 ELSE 'x' END) AS v$q$) AS t(v numeric);
            RAISE EXCEPTION 'non-numeric SUM succeeded';
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT v FROM gql.request(prefix ||
        $q$COLLECT_LIST(CASE WHEN e.x=1 THEN e.f ELSE 'a' END) IS TYPED LIST<FLOAT|STRING> AS v$q$) AS t(v boolean));
    ASSERT (SELECT NOT v FROM gql.request(prefix ||
        $q$COLLECT_LIST(CASE WHEN e.x=1 THEN e.f ELSE 'a' END) IS TYPED LIST<INT|STRING> AS v$q$) AS t(v boolean));
    ASSERT (SELECT v='["s",2]'::jsonb FROM gql.request(prefix ||
        $q$COLLECT_LIST(CASE WHEN e.x=1 THEN 's' WHEN e.x=2 THEN e.x ELSE FALSE END) AS v$q$) AS t(v jsonb));
    ASSERT (SELECT NOT v FROM gql.request(prefix ||
        $q$COLLECT_LIST(CASE WHEN e.x=1 THEN 1 WHEN e.x>4 THEN 's' END)
            IS TYPED LIST<INT NOT NULL|STRING NOT NULL> AS v$q$) AS t(v boolean));
    ASSERT (SELECT v=1 FROM gql.request(prefix ||
        'COUNT(DISTINCT CASE WHEN e.x=1 THEN e.x ELSE 1e0 END) AS v') AS t(v bigint));
    ASSERT (SELECT v FROM gql.request(prefix ||
        'COLLECT_LIST(DISTINCT CASE WHEN e.x=1 THEN e.x ELSE 1e0 END) IS TYPED LIST<INT>[1] AS v') AS t(v boolean));
    ASSERT (SELECT v FROM gql.request(prefix ||
        $q$COLLECT_LIST(CASE WHEN e.x=1 THEN e.f ELSE DATE '2026-12-18' END)
            IS TYPED LIST<FLOAT|DATE> AS v$q$) AS t(v boolean));
    ASSERT (SELECT NOT v FROM gql.request(prefix ||
        $q$COLLECT_LIST(CASE WHEN e.x=1 THEN e.f ELSE DATE '2026-12-18' END)
            IS TYPED LIST<INT|DATE> AS v$q$) AS t(v boolean));
    UPDATE prop_map.edges SET directed=false;
    ASSERT NOT EXISTS (SELECT FROM gql.request(prefix || 'COUNT(e.x) AS v') AS t(v bigint));
    UPDATE prop_map.edges SET directed=true;
    ROLLBACK;
END $$;

-- §22.10 GR 4 b i. Test the actual conversion, not only the source tag.
DO $$
DECLARE
    q text;
    hit boolean;
    args gql.parameter[];
BEGIN
    FOREACH q IN ARRAY ARRAY[
        'LET x TYPED INT8|FLOAT = 0.25+0 RETURN x IS TYPED FLOAT',
        'LET x TYPED FLOAT|INT8 = 1e0+0 RETURN x IS TYPED INT',
        'LET x TYPED INT8|FLOAT = 127+1 RETURN x IS TYPED FLOAT',
        'LET x TYPED INT64|FLOAT = 9007199254740994e0 RETURN x = 9007199254740994',
        'LET x TYPED INT8|FLOAT = CASE WHEN FALSE THEN 1/0 ELSE 2.5 END RETURN x IS TYPED FLOAT',
        'LET x TYPED INT8|FLOAT|BOOL = CASE WHEN FALSE THEN 2.5 ELSE FALSE END RETURN x IS TYPED BOOL',
        'LET x TYPED DECIMAL(4,2)|FLOAT = 1.123+0 RETURN x IS TYPED FLOAT',
        'LET x TYPED DECIMAL(4,2)|FLOAT = 1.25+0 RETURN x IS TYPED DECIMAL',
        'LET x TYPED INT8|FLOAT = CAST(NULL AS INT) RETURN x IS NULL',
        'LET x TYPED CHAR(3)|CHAR(5) = ''é'' RETURN x = ''é  ''',
        'LET x TYPED VARCHAR(1)|VARCHAR(3) = ''abc '' RETURN x = ''abc''',
        'LET x TYPED BINARY(2)|BINARY(4) = X''41'' RETURN x = X''4100''',
        'LET x TYPED BINARY(2)|BINARY(4) = X''414243'' RETURN x = X''41424300''',
        'LET x TYPED BINARY(2)|BINARY(4) = X''414200'' RETURN x = X''4142''',
        'LET x TYPED LIST<INT8|FLOAT> = CASE WHEN TRUE THEN [1.25] ELSE [2] END RETURN x IS TYPED LIST<FLOAT>',
        'LET x TYPED LIST<INT8|FLOAT> = [1e0,2e0] RETURN x IS TYPED LIST<INT>',
        'LET x TYPED LIST<INT8|FLOAT> = [1.25,2] RETURN x IS NOT TYPED LIST<INT>|LIST<FLOAT>',
        'LET x TYPED LIST<INT8>|LIST<FLOAT> = [1.25,2] RETURN x IS TYPED LIST<FLOAT>',
        'LET x TYPED LIST<INT8>[1]|LIST<FLOAT> = [1,NULL] RETURN x IS TYPED LIST<INT>[1]',
        'LET x TYPED LIST<INT8>[1]|LIST<FLOAT> = [1,2] RETURN x IS TYPED LIST<FLOAT>',
        'LET x TYPED RECORD {a INT8|FLOAT,b STRING} = {b:''b'',a:1.5} RETURN x.a IS TYPED FLOAT',
        'LET x TYPED RECORD {a INT8,b INT8}|RECORD {a FLOAT,b FLOAT} = {b:2.5,a:1}
            RETURN x IS TYPED RECORD {a FLOAT,b FLOAT}'
    ] LOOP
        SELECT v INTO STRICT hit FROM gql.request(q || ' AS v') AS t(v boolean);
        ASSERT hit, q;
    END LOOP;
    args := ARRAY[ROW('p',gql.pack_property_scalar(1.5::numeric))::gql.parameter];
    ASSERT (SELECT v FROM gql.request('LET x TYPED INT8|FLOAT = $p RETURN x IS TYPED FLOAT AS v',
        args) AS t(v boolean));
    ASSERT (SELECT count(*)=3 AND count(*) FILTER (WHERE i)=1 AND count(*) FILTER (WHERE f)=1
        AND count(*) FILTER (WHERE missing)=1
        FROM gql.request('USE prop_map MATCH (n) LET x TYPED INT8|FLOAT = n.f
            RETURN x IS TYPED INT NOT NULL AS i, x IS TYPED FLOAT NOT NULL AS f, x IS NULL AS missing')
        AS t(i boolean,f boolean,missing boolean));
    ASSERT (SELECT count(*)=3 AND bool_and(v) FROM gql.request('USE prop_map MATCH (n)
        LET x TYPED INT8|FLOAT = n.i+0.25 RETURN x IS TYPED FLOAT AS v') AS t(v boolean));
    PERFORM gql.request('USE prop_json MATCH (n:S) LET x TYPED INT8|FLOAT=1.5 SET n.v=x');
    ASSERT (SELECT properties->'v'='1.5'::jsonb FROM prop_json.nodes WHERE labels=ARRAY['S']);
    ASSERT (SELECT v='[1]'::jsonb FROM gql.request(
        'LET x TYPED LIST<INT8>[1] = [1,NULL] RETURN x AS v') AS t(v jsonb));
END $$;

-- An error in the source must propagate unchanged. When all eligible
-- destinations fail, report the first one in type precedence order.
DO $$
DECLARE
    item record;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('LET x TYPED INT8|FLOAT = 1/0 RETURN x IS TYPED INT','22012'),
        ('LET x TYPED INT8|FLOAT32 = 1e100+1 RETURN x IS TYPED FLOAT','22003'),
        ('LET x TYPED BINARY(2)|BINARY(3) = X''41424344'' RETURN x IS TYPED BYTES','22001'),
        ('LET x TYPED CHAR(2)|CHAR(3) = ''abcd'' RETURN x IS TYPED STRING','22001'),
        ('LET x TYPED LIST<INT8 NOT NULL> = [1,NULL] RETURN x IS TYPED LIST<INT>','22004'),
        ('LET x TYPED LIST<INT8>[1]|LIST<FLOAT32> = [1,1e100] RETURN x IS TYPED LIST<INT>','2202F'),
        ('LET x TYPED LIST<FLOAT32>|LIST<INT8>[1] = [1,1e100] RETURN x IS TYPED LIST<INT>','2202F'),
        ('LET x TYPED INT8|FLOAT = CASE WHEN TRUE THEN 1 ELSE ''s'' END RETURN TRUE','42000'),
        ('USE prop_map MATCH (n:S) LET x TYPED INT8|FLOAT = n.s RETURN x IS TYPED INT','22G03'),
        ('USE prop_map MATCH (n:M) LET x TYPED INT8|STRING = n.f RETURN x IS TYPED INT','22003')
    ) AS cases(q,expected) LOOP
        BEGIN
            PERFORM FROM gql.request(item.q || ' AS v') AS t(v boolean);
            RAISE EXCEPTION 'invalid assignment succeeded';
        EXCEPTION WHEN OTHERS THEN
            ASSERT SQLSTATE=item.expected, item.q || ' returned ' || SQLSTATE || ' ' || SQLERRM;
        END;
        ROLLBACK;
    END LOOP;
END $$;

-- §13.3. One statement swaps two properties, writes a different type
-- to an edge and changes labels. RETURN must see the final images.
DO $$
DECLARE
    image record;
    q text;
    original text[];
BEGIN
    SELECT * INTO STRICT image FROM gql.request($q$USE prop_map MATCH (a:S)-[e:R]->(b:M)
        SET a.i=b.i, b.i=a.i, e.x=CASE WHEN a.i=1 THEN a.f ELSE b.s END, a.k=NULL,
            a:Seen, e:Changed RETURN a AS a, b AS b, e AS e$q$)
        AS t(a gql.typed_node_value,b gql.typed_node_value,e gql.typed_edge_value);
    ASSERT gql._property_frame_to_jsonb(gql.get_property_scalar((image.a).properties,'i'))='2'::jsonb;
    ASSERT gql._property_frame_to_jsonb(gql.get_property_scalar((image.b).properties,'i'))='1'::jsonb;
    ASSERT gql._property_map_has_key((image.a).properties,'k')
        AND gql.get_property_scalar((image.a).properties,'k') IS NULL;
    ASSERT 'Seen'=ANY((image.a).labels) AND (image.e).label='Changed' AND (image.e).directed;
    ASSERT (SELECT v FROM gql.request('USE prop_map MATCH (a:S)-[e:Changed]->(b:M)
        RETURN e.x IS TYPED FLOAT NOT NULL AS v') AS t(v boolean));
    ASSERT (SELECT v FROM gql.request('USE prop_map MATCH (a:S)-[e:Changed]->(b:M)
        LET x TYPED INT8|FLOAT = a.f SET a.c=x, b.d=x, e.note=b.s
        RETURN a.c IS TYPED INT NOT NULL AND b.d=1 AND e.note=b.s AS v') AS t(v boolean));
    ASSERT (SELECT i AND j AND s FROM gql.request('USE prop_map MATCH (a:S)-[e:Changed]->(b:M)
        RETURN a.c IS TYPED INT NOT NULL AS i, b.d IS TYPED INT NOT NULL AS j,
        e.note IS TYPED STRING NOT NULL AS s') AS t(i boolean,j boolean,s boolean));
    COMMIT;

    -- IA017 alternative a. Even equal values count as a repeated assignment.
    SELECT array_agg(properties::text ORDER BY id) INTO original FROM prop_map.nodes;
    FOREACH q IN ARRAY ARRAY[
        'MATCH (a:S),(b:S),(z:T) SET a.i=1,b.i=1,z.touched=TRUE',
        'MATCH (a:S)-[e:Changed]->(b:M),(c:S) SET e.x=7,a.i=2,c.i=3',
        'MATCH (a:S),(b:S) SET b={i:5},a.i=4',
        'MATCH (a:S),(b) SET a.i=5'
    ] LOOP
        BEGIN
            PERFORM gql.request('USE prop_map ' || q);
            RAISE EXCEPTION 'multiple assignments accepted for %', q;
        EXCEPTION WHEN SQLSTATE '22G0M' THEN NULL;
        END;
        ASSERT (SELECT original=array_agg(properties::text ORDER BY id) FROM prop_map.nodes),q;
        ROLLBACK;
    END LOOP;
    BEGIN
        PERFORM gql.request('USE prop_map MATCH (a:S)-[e:Changed]->(b:M) SET a.i=9,e.x=1/0,b.i=8');
        RAISE EXCEPTION 'invalid RHS succeeded';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ASSERT (SELECT original=array_agg(properties::text ORDER BY id) FROM prop_map.nodes);
    ROLLBACK;
    ASSERT (SELECT v FROM gql.request('USE prop_map MATCH (a:S)-[e:Changed]->(b:M)
        RETURN e.x IS TYPED FLOAT NOT NULL AS v') AS t(v boolean));
    FOREACH q IN ARRAY ARRAY[
        'MATCH (a:S),(b:M) SET a.i=1,b.i=2,a.i=3',
        'MATCH (a:S),(b:M) SET a={},b.i=1,a.x=3'
    ] LOOP
        BEGIN
            PERFORM gql.request('USE prop_map ' || q);
            RAISE EXCEPTION 'duplicate syntactic target accepted';
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;

    -- The binding order differs from the order of the SET items.
    PERFORM gql.request('USE prop_map MATCH (a:S),(b:S),(z:T)
        SET b.before=1, a={copied:b.f}, b.after=3, z:Done');
    ASSERT (SELECT v FROM gql.request('USE prop_map MATCH (n:S)
        RETURN n IS TYPED (:S&Seen {copied FLOAT,after INT}) AS v') AS t(v boolean));
    ASSERT (SELECT v FROM gql.request('USE prop_map MATCH (n:Done)
        RETURN n.i IS TYPED INT NOT NULL AS v') AS t(v boolean));
    PERFORM gql.request('USE prop_map MATCH (a:S),(b:M) SET b={},a={}');
    ASSERT (SELECT count(*)=2 AND bool_and(gql._property_map_cardinality(properties)=0)
        FROM prop_map.nodes WHERE labels && ARRAY['S','M']);
    ROLLBACK;
END $$;

DO $$
BEGIN
    PERFORM gql.request('DROP GRAPH prop_map');
    PERFORM gql.execute_ddl('DROP GRAPH prop_json');
END $$;
-- §4.16.5.1. Preserve the declared precision and scale through
-- continuation boundaries and inspect the descriptor before SQL casts.
CREATE FUNCTION pg_temp.continued_numeric_descriptor(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql','pg_gql_test_aggregate_site' LANGUAGE C STRICT;
DO $continued_numeric_descriptors$
DECLARE
    item record;
    statement text;
    exact_values numeric[];
    scales integer[];
BEGIN
    PERFORM gql.execute_ddl('CREATE GRAPH continued_numeric {
        (:N {a DECIMAL(9,4) NOT NULL, b INT8 NOT NULL, f FLOAT32})}');
    PERFORM gql.request(
        'USE continued_numeric INSERT (:N {a:0.0001,b:3,f:1e0}),(:N {a:1.10,b:4,f:2e0})');
    FOR item IN SELECT * FROM (VALUES
        ('RETURN n.a+1.00 AS v','DECIMAL(131076,4)',4,ARRAY[1.0001,2.1000]::numeric[]),
        ('RETURN n.a AS a NEXT RETURN a*1.00 AS v','DECIMAL(131078,6)',6,ARRAY[0.0001,1.10]::numeric[]),
        ('RETURN {x:n.a} AS a NEXT RETURN a.x*1.000 AS v',
         'DECIMAL(131079,7)',7,ARRAY[0.0001,1.10]::numeric[]),
        ('RETURN CASE WHEN TRUE THEN n.a ELSE CAST(NULL AS DECIMAL(9,6)) END AS v',
         'DECIMAL(131078,6)',6,ARRAY[0.0001,1.10]::numeric[]),
        ('RETURN AVG(n.a) AS v GROUP BY ()','DECIMAL(131095,23)',23,ARRAY[0.55005]::numeric[]),
        ('RETURN SUM(n.b) AS v GROUP BY ()','DECIMAL(131072,0)',0,ARRAY[7]::numeric[])
    ) t(source, preferred, declared_scale, expected) LOOP
        statement := 'USE continued_numeric MATCH (n:N) ' || item.source;
        ASSERT pg_temp.continued_numeric_descriptor(statement,item.preferred,true), statement;
        SELECT array_agg(v ORDER BY v), array_agg(scale(v) ORDER BY v)
            INTO exact_values, scales FROM gql.request(statement) AS t(v numeric);
        ASSERT exact_values IS NOT DISTINCT FROM item.expected AND
               scales IS NOT DISTINCT FROM array_fill(item.declared_scale,ARRAY[cardinality(item.expected)]),
               statement;
    END LOOP;
    statement := 'USE continued_numeric MATCH (n:N)
        RETURN CASE WHEN TRUE THEN n.f ELSE n.a END AS v';
    ASSERT pg_temp.continued_numeric_descriptor(statement,'FLOAT64',true);
    ASSERT (SELECT array_agg(v ORDER BY v) = ARRAY[1,2]::float8[]
            FROM gql.request(statement) AS t(v float8));
    PERFORM gql.request('DROP GRAPH continued_numeric');
END $continued_numeric_descriptors$;
DROP FUNCTION pg_temp.continued_numeric_descriptor(text,text,boolean);

-- A wide, non-compacted CASE compiles its node-parameter property and
-- Boolean consumer together. No named MATCH heading is needed.
DO $compiled_boolean_membership$
DECLARE
    item record;
    shape record;
    args gql.parameter[];
    frame gql.property_scalar;
    source text;
    expression text := 'CASE ' || repeat('WHEN 0=1 THEN FALSE ',102) ||
        'ELSE NOT $n.p END';
    expected boolean;
    observed boolean[];
    message text;
    detail text;
BEGIN
    PERFORM gql.request('CREATE GRAPH compiled_bool ANY');
    PERFORM gql.request('SESSION SET GRAPH compiled_bool');
    PERFORM gql.request(
        'INSERT (:T {p:TRUE}),(:F {p:FALSE}),(:S {p:''str''}),(:I {p:7})');
    PERFORM gql.request('INSERT (:M),(:Many),(:Many)');
    COMMIT;
    FOR item IN SELECT * FROM (VALUES
        ('T',true,true), ('F',true,false), ('S',false,NULL::boolean),
        ('I',false,NULL::boolean), ('M',NULL::boolean,NULL::boolean)
    ) t(label, boolean_member, value) LOOP
        SELECT ARRAY[ROW('n',gql.pack_node_reference('compiled_bool',id))::gql.parameter]
            INTO STRICT args FROM compiled_bool.nodes WHERE item.label=ANY(labels);
        ASSERT gql._element_reference_kind((args[1]).value)='n';
        SELECT v INTO STRICT frame
            FROM gql.request('RETURN $n.p AS v',args) t(v gql.property_scalar);
        ASSERT gql.property_scalar_send(frame) IS NOT DISTINCT FROM
            gql.property_scalar_send(gql._reference_property((args[1]).value,'p'));
        ASSERT gql._scalar_is_typed(frame,29,ARRAY[]::integer[])
            IS NOT DISTINCT FROM CASE WHEN item.label='M' THEN NULL::boolean ELSE true END;
        ASSERT gql._scalar_is_typed(frame,1,ARRAY[]::integer[])
            IS NOT DISTINCT FROM item.boolean_member;
        expected := NOT item.value;
        FOR shape IN SELECT * FROM (VALUES
            ('',1), ('MATCH (:Many) ',2), ('MATCH (:Absent) ',0)
        ) t(prefix, rows) LOOP
            source := shape.prefix || 'RETURN ' || expression || ' AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(source)),source;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(source,'compiled_bool')),source;
            IF item.boolean_member IS FALSE AND shape.rows>0 THEN
                BEGIN
                    PERFORM FROM gql.request(source,args) t(v boolean);
                    RAISE EXCEPTION 'a reached compiled Boolean operand accepted %',item.label;
                EXCEPTION WHEN SQLSTATE '22G03' THEN
                    GET STACKED DIAGNOSTICS message=MESSAGE_TEXT, detail=PG_EXCEPTION_DETAIL;
                    ASSERT message='GQL Boolean expression requires a Boolean operand',message;
                    ASSERT detail='Status: error: data exception - invalid value type',detail;
                END;
                ROLLBACK;
            ELSE
                SELECT COALESCE(array_agg(v),ARRAY[]::boolean[]) INTO observed
                    FROM gql.request(source,args) t(v boolean);
                ASSERT observed IS NOT DISTINCT FROM array_fill(expected,ARRAY[shape.rows]),
                    item.label || ': ' || source;
            END IF;
            source := shape.prefix || 'RETURN CASE WHEN TRUE THEN TRUE ' ||
                repeat('WHEN 0=1 THEN FALSE ',102) || 'ELSE NOT $n.p END AS v';
            ASSERT NOT EXISTS (SELECT FROM gql.flag(source)),source;
            ASSERT NOT EXISTS (SELECT FROM gql.flag(source,'compiled_bool')),source;
            SELECT COALESCE(array_agg(v),ARRAY[]::boolean[]) INTO observed
                FROM gql.request(source,args) t(v boolean);
            ASSERT observed IS NOT DISTINCT FROM array_fill(true,ARRAY[shape.rows]),
                item.label || ': ' || source;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION CLOSE');
    PERFORM gql.request('DROP GRAPH compiled_bool');
END $compiled_boolean_membership$;

DROP EXTENSION pg_gql;
SELECT 'type propagation checked';
