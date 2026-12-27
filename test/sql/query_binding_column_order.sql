-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
-- Named MATCH cases here retain local heading, descriptor and identity
-- evidence; this suite does not claim them as minimum-conformance witnesses.
-- It contains no anonymous root-MATCH minimum control.
DO $column_order$
BEGIN
    ASSERT (SELECT middle_value = 7 AND amount = 2 AND flag
        FROM gql.request($gql$
            SELECT CAST(m AS INTEGER) AS middle_value, CAST(z AS DECIMAL(3,0)) AS amount,
                   CAST(a AS BOOLEAN) AS flag
            FROM { SELECT CAST(2 AS DECIMAL(3,0)) AS z, TRUE AS a, CAST(7 AS INTEGER) AS m }
        $gql$) AS t(middle_value integer, amount numeric, flag boolean));
    ASSERT (SELECT at_right = 12 AND at_left = 8 AND at_middle = 5 AND rightmost = 11 AND leftmost = 3
        FROM gql.request($gql$
            SELECT CAST(p AS INTEGER) AS at_right, CAST(d AS INTEGER) AS at_left,
                   CAST(g AS INTEGER) AS at_middle, CAST(yy AS INTEGER) AS rightmost,
                   CAST(a AS INTEGER) AS leftmost
            FROM { SELECT 12 AS p, 5 AS g, 11 AS yy, 3 AS a, 8 AS d }
        $gql$) AS t(at_right integer, at_left integer, at_middle integer, rightmost integer, leftmost integer));
END $column_order$;
SELECT 'binding column order checked';

CREATE FUNCTION pg_temp.check_fixed_return_heading(text,text) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_fixed_return_heading' LANGUAGE C STRICT;

-- §§4.13.3 D1–D3 and 14.11. The declaration does not depend on a match.
DO $fixed_return_heading$
DECLARE
    populated text := 'MATCH (n:N)-[e:E]->(m:N) RETURN n AS z_node,e AS a_edge,TRUE AS m_flag';
    empty_result text := replace(populated,'[e:E]','[e:Absent]');
    page constant text := ' ORDER BY m_flag';
    actual record;
BEGIN
    PERFORM gql.request('CREATE GRAPH fixed_heading ANY');
    PERFORM gql.request('SESSION SET GRAPH fixed_heading');
    PERFORM gql.request('INSERT (:N)-[:E]->(:N)');
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(populated)
                 ORDER BY character_position,feature_id)=ARRAY['GA04@1'];
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(empty_result)
                 ORDER BY character_position,feature_id)=ARRAY['GA04@1'];
    ASSERT pg_temp.check_fixed_return_heading('fixed_heading',populated);
    ASSERT pg_temp.check_fixed_return_heading('fixed_heading',empty_result);
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(populated||page)
                 ORDER BY character_position,feature_id)=ARRAY['GA04@1'];
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(empty_result||page)
                 ORDER BY character_position,feature_id)=ARRAY['GA04@1'];
    ASSERT pg_temp.check_fixed_return_heading('fixed_heading',populated||page);
    ASSERT pg_temp.check_fixed_return_heading('fixed_heading',empty_result||page);
    SELECT * INTO STRICT actual FROM gql.request(populated)
        r(z_node gql.typed_node_value,a_edge gql.typed_edge_value,m_flag boolean);
    ASSERT (actual.z_node).id OPERATOR(gql.=) (actual.a_edge).source
        AND (actual.a_edge).label = 'E' AND actual.m_flag;
    ASSERT NOT EXISTS (SELECT FROM gql.request(empty_result)
        r(z_node gql.typed_node_value,a_edge gql.typed_edge_value,m_flag boolean));
    PERFORM gql.request('DROP GRAPH fixed_heading SESSION CLOSE');
END $fixed_return_heading$;
SELECT 'fixed RETURN heading checked';

CREATE FUNCTION pg_temp.check_fixed_result_nullability(text,text) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_fixed_result_nullability' LANGUAGE C STRICT;

-- §§4.17.4.3 and 20.7. Count both branches without ordering the result.
DO $fixed_result_nullability$
DECLARE
    populated text := $gql$MATCH (n:N)-[:R]->(dest_node:N)
        RETURN CASE WHEN n=dest_node THEN TRUE END AS implicit_else,
               CASE WHEN n=dest_node THEN TRUE ELSE FALSE END AS explicit_else,
               NULLIF(TRUE,n=dest_node) AS nullified$gql$;
    empty_result text := replace(populated,'[:R]','[:AbsentRel]');
BEGIN
    PERFORM gql.request('CREATE GRAPH fixed_nullable ANY');
    PERFORM gql.request('SESSION SET GRAPH fixed_nullable');
    PERFORM gql.request('INSERT (dest_node:N)-[:R]->(dest_node),(:N)-[:R]->(dest_node)');
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(populated)
                 ORDER BY character_position,feature_id)=ARRAY['GA04@1'];
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(empty_result)
                 ORDER BY character_position,feature_id)=ARRAY['GA04@1'];
    ASSERT pg_temp.check_fixed_result_nullability('fixed_nullable',populated);
    ASSERT pg_temp.check_fixed_result_nullability('fixed_nullable',empty_result);
    ASSERT (SELECT count(*)=2
        AND count(*) FILTER (WHERE implicit_else IS TRUE AND explicit_else IS TRUE AND nullified IS NULL)=1
        AND count(*) FILTER (WHERE implicit_else IS NULL AND explicit_else IS FALSE AND nullified IS TRUE)=1
        FROM gql.request(populated) r(implicit_else boolean,explicit_else boolean,nullified boolean));
    ASSERT NOT EXISTS (SELECT FROM gql.request(empty_result)
        r(implicit_else boolean,explicit_else boolean,nullified boolean));
    PERFORM gql.request('DROP GRAPH fixed_nullable SESSION CLOSE');
END $fixed_result_nullability$;
SELECT 'fixed RETURN nullability checked';

CREATE FUNCTION pg_temp.check_optional_string_nullability(text,text) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_optional_string_nullability' LANGUAGE C STRICT;

-- §20.7 SR5. UPPER preserves the CASE or COALESCE result's STRING type
-- and nullability, including when the surrounding MATCH returns no rows.
DO $optional_string_nullability$
DECLARE
    populated constant text := $gql$MATCH (n:Src) OPTIONAL MATCH (n)-[:R]->(m:Dst)
        RETURN UPPER(CASE WHEN m IS NOT NULL THEN 'a' ELSE 'b' END) AS required_text,
               UPPER(CASE WHEN m IS NOT NULL THEN 'a' END) AS optional_text,
               UPPER(COALESCE(CASE WHEN m IS NOT NULL THEN 'a' END,'c')) AS fallback_text,
               UPPER(CASE WHEN (CASE WHEN m IS NOT NULL THEN 'a' END) IS NOT NULL
                          THEN CASE WHEN m IS NOT NULL THEN 'a' END ELSE 'c' END) AS expanded_text,
               UPPER(COALESCE(CASE WHEN m IS NOT NULL THEN 'a' END,
                              CASE WHEN m IS NOT NULL THEN 'd' END)) AS nullable_fallback,
               UPPER(COALESCE(NULL,'x','y')) AS contextual_fallback$gql$;
    empty_result constant text := replace(populated,':Src)',':AbsentSrc)');
BEGIN
    PERFORM gql.request('CREATE GRAPH fixed_string_choice ANY');
    PERFORM gql.request('SESSION SET GRAPH fixed_string_choice');
    PERFORM gql.request('INSERT (:Src)-[:R]->(:Dst),(:Src)');
    ASSERT NOT EXISTS (SELECT FROM gql.flag(populated));
    ASSERT NOT EXISTS (SELECT FROM gql.flag(empty_result));
    ASSERT pg_temp.check_optional_string_nullability('fixed_string_choice',populated);
    ASSERT pg_temp.check_optional_string_nullability('fixed_string_choice',empty_result);
    ASSERT (SELECT count(*)=2
        AND count(*) FILTER (WHERE required_text='A' AND optional_text='A'
            AND fallback_text='A' AND expanded_text='A' AND nullable_fallback='A' AND contextual_fallback='X')=1
        AND count(*) FILTER (WHERE required_text='B' AND optional_text IS NULL
            AND fallback_text='C' AND expanded_text='C' AND nullable_fallback IS NULL AND contextual_fallback='X')=1
        FROM gql.request(populated)
            t(required_text text,optional_text text,fallback_text text,expanded_text text,nullable_fallback text,contextual_fallback text));
    ASSERT NOT EXISTS (SELECT FROM gql.request(empty_result)
        t(required_text text,optional_text text,fallback_text text,expanded_text text,nullable_fallback text,contextual_fallback text));
END $optional_string_nullability$;
SELECT 'fixed STRING nullability checked';

CREATE FUNCTION pg_temp.check_optional_element_row(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_optional_element_row' LANGUAGE C STRICT;

CREATE FUNCTION pg_temp.check_optional_next_heading(text,text) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_optional_next_heading' LANGUAGE C STRICT;

-- §4.13.3 D2. Reuse both left rows of the preceding fixture. Only
-- one has an optional witness, and the other must contain actual NULLs.
DO $optional_element_row$
DECLARE
    pattern constant text := 'MATCH (n:Src) OPTIONAL MATCH (n)-[e:R]->(m:Dst)';
    heading constant text := ' RETURN n AS src_node,e AS link_edge,m AS dst_node';
    populated constant text := pattern||heading;
    empty_result constant text := replace(populated,':Src)',':AbsentSrc)');
    required constant text := pattern||' MATCH (n)-[e:R]->(m:Dst)'||heading;
    next_required constant text := pattern||' RETURN n AS n,e AS e,m AS m'
        ||' NEXT MATCH (n)-[e:R]->(m:Dst)'||heading;
    source_ids gql.graphid[];
    optional_refs record;
    required_refs record;
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.flag(populated));
    ASSERT NOT EXISTS (SELECT FROM gql.flag(empty_result));
    ASSERT NOT EXISTS (SELECT FROM gql.flag(required));
    ASSERT pg_temp.check_optional_element_row('fixed_string_choice',populated,true);
    ASSERT pg_temp.check_optional_element_row('fixed_string_choice',empty_result,true);
    ASSERT pg_temp.check_optional_element_row('fixed_string_choice',required,false);
    ASSERT (SELECT array_agg(feature_id::text ORDER BY character_position) = ARRAY['GQ20']
        FROM gql.flag(next_required));
    ASSERT pg_temp.check_optional_next_heading('fixed_string_choice',next_required);
    ASSERT (SELECT count(*)=1 AND bool_and(
            (link_edge).source OPERATOR(gql.=) (src_node).id
            AND (link_edge).target OPERATOR(gql.=) (dst_node).id
            AND (link_edge).graph=(src_node).graph AND (link_edge).graph=(dst_node).graph)
        FROM gql.request(next_required)
            t(src_node gql.typed_node_value,link_edge gql.typed_edge_value,dst_node gql.typed_node_value));
    SELECT array_agg((src).id ORDER BY (src).id) INTO source_ids
        FROM gql.request('MATCH (n:Src) RETURN n') t(src gql.typed_node_value);
    ASSERT (SELECT count(*)=2
        AND array_agg((src_node).id ORDER BY (src_node).id)=source_ids
        AND bool_and((src_node).graph='fixed_string_choice')
        AND count(*) FILTER (WHERE (src_node).id IS NOT NULL
            AND link_edge IS NOT DISTINCT FROM NULL AND dst_node IS NOT DISTINCT FROM NULL)=1
        AND count(*) FILTER (WHERE (link_edge).source OPERATOR(gql.=) (src_node).id
            AND (link_edge).target OPERATOR(gql.=) (dst_node).id
            AND (link_edge).graph=(src_node).graph AND (link_edge).graph=(dst_node).graph)=1
        FROM gql.request(populated)
            t(src_node gql.typed_node_value,link_edge gql.typed_edge_value,dst_node gql.typed_node_value));
    ASSERT NOT EXISTS (SELECT FROM gql.request(empty_result)
        t(src_node gql.typed_node_value,link_edge gql.typed_edge_value,dst_node gql.typed_node_value));
    ASSERT (SELECT count(*)=1 AND bool_and(
            (link_edge).source OPERATOR(gql.=) (src_node).id
            AND (link_edge).target OPERATOR(gql.=) (dst_node).id)
        FROM gql.request(required)
            t(src_node gql.typed_node_value,link_edge gql.typed_edge_value,dst_node gql.typed_node_value));
    ASSERT (SELECT count(*)=2 AND count(src_node)=2
        AND count(*) FILTER (WHERE link_edge IS NULL AND dst_node IS NULL)=1
        AND count(*) FILTER (WHERE link_edge IS NOT NULL AND dst_node IS NOT NULL)=1
        FROM gql.request(populated)
            t(src_node gql.node_reference,link_edge gql.edge_reference,dst_node gql.node_reference));
    ASSERT NOT EXISTS (SELECT FROM gql.request(empty_result)
        t(src_node gql.node_reference,link_edge gql.edge_reference,dst_node gql.node_reference));
    SELECT * INTO STRICT optional_refs FROM gql.request(populated)
        t(src_node gql.node_reference,link_edge gql.edge_reference,dst_node gql.node_reference)
        WHERE link_edge IS NOT NULL AND dst_node IS NOT NULL;
    SELECT * INTO STRICT required_refs FROM gql.request('MATCH (n:Src)-[e:R]->(m:Dst)'||heading)
        t(src_node gql.node_reference,link_edge gql.edge_reference,dst_node gql.node_reference);
    ASSERT (SELECT identities_match IS TRUE FROM gql.request(
        'RETURN $src = $required_src AND $link = $required_link AND $dst = $required_dst AS identities_match',
        ARRAY[
            ROW('src',optional_refs.src_node)::gql.parameter,
            ROW('link',optional_refs.link_edge)::gql.parameter,
            ROW('dst',optional_refs.dst_node)::gql.parameter,
            ROW('required_src',required_refs.src_node)::gql.parameter,
            ROW('required_link',required_refs.link_edge)::gql.parameter,
            ROW('required_dst',required_refs.dst_node)::gql.parameter
        ]) t(identities_match boolean));
    PERFORM gql.request('DROP GRAPH fixed_string_choice SESSION CLOSE');
END $optional_element_row$;
SELECT 'optional MATCH row membership checked';

CREATE FUNCTION pg_temp.check_reference_choice_nullability(text,text) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_reference_choice_nullability' LANGUAGE C STRICT;

DO $reference_choice_nullability$
DECLARE
    populated constant text := $gql$MATCH (n:Src)-[b:Base]->(m:Dst)
        OPTIONAL MATCH (n)-[e:Extra]->(s:ExtraDst)
        RETURN COALESCE(s,n) AS node_choice,
               CASE WHEN s IS NOT NULL THEN s ELSE n END AS node_expanded,
               COALESCE(n,s) AS node_reversed,
               COALESCE(n,m) AS node_material,
               COALESCE(e,b,e) AS edge_choice,
               CASE WHEN e IS NOT NULL THEN e ELSE
                   CASE WHEN b IS NOT NULL THEN b ELSE e END END AS edge_expanded,
               COALESCE(b,e) AS edge_reversed$gql$;
    empty_result constant text := replace(populated,':Src)',':AbsentSrc)');
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH fixed_reference_choice ANY');
    PERFORM gql.request('SESSION SET GRAPH fixed_reference_choice');
    PERFORM gql.request('INSERT (n:Src)-[:Base]->(:Dst),(n)-[:Extra]->(:ExtraDst),(:Src)-[:Base]->(:Dst)');
    FOREACH q IN ARRAY ARRAY[populated,empty_result] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q))
            AND NOT EXISTS (SELECT FROM gql.flag(q,'fixed_reference_choice')),q;
        ASSERT pg_temp.check_reference_choice_nullability('fixed_reference_choice',q),q;
        ASSERT (SELECT count(*)=CASE WHEN q=populated THEN 2 ELSE 0 END
            AND count(*) FILTER (WHERE (node_choice).id OPERATOR(gql.=) (node_expanded).id
                AND (node_reversed).id OPERATOR(gql.=) (node_material).id
                AND (edge_choice).id OPERATOR(gql.=) (edge_expanded).id
                AND (edge_reversed).label='Base') = count(*)
            AND count(*) FILTER (WHERE (edge_choice).label='Extra') =
                CASE WHEN q=populated THEN 1 ELSE 0 END
            FROM gql.request(q) t(
                node_choice gql.typed_node_value,node_expanded gql.typed_node_value,
                node_reversed gql.typed_node_value,node_material gql.typed_node_value,
                edge_choice gql.typed_edge_value,edge_expanded gql.typed_edge_value,
                edge_reversed gql.typed_edge_value)),q;
    END LOOP;
    PERFORM gql.request('DROP GRAPH fixed_reference_choice SESSION CLOSE');
END $reference_choice_nullability$;
SELECT 'fixed reference nullability checked';

CREATE FUNCTION pg_temp.check_nullable_element_heading(text,text,text,text) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_nullable_element_heading' LANGUAGE C STRICT;

-- §20.7 SR 1 b) and SR 5. NULLIF on an element binding has the
-- same nullable reference type and values as its searched CASE.
DO $element_nullif_heading$
DECLARE
    projections constant text := $gql$ RETURN
        NULLIF(m,n) AS node_nullif,
        CASE WHEN m=n THEN NULL ELSE m END AS node_case,
        NULLIF(e,f) AS edge_nullif,
        CASE WHEN e=f THEN NULL ELSE e END AS edge_case,
        NULLIF(e,e) AS same_edge_nullif,
        CASE WHEN e=e THEN NULL ELSE e END AS same_edge_case$gql$;
    fixture record;
    adapter record;
    actual record;
    q text;
    expected_flags text[];
BEGIN
    PERFORM gql.request('CREATE GRAPH element_nullif ANY');
    PERFORM gql.request('SESSION SET GRAPH element_nullif');
    PERFORM gql.request('INSERT (a:Origin)-[:Link]->(b:Target),(a)-[:Link]->(a),
        (b)-[:Marker]->(:Tail),(a)-[:Marker]->(:Tail)');
    PERFORM gql.request('INSERT (:Origin)');
    FOR fixture IN SELECT * FROM (VALUES
        ('MATCH (n:Origin)-[e:Link]->(m)-[f:Marker]->(p)',false,2,1,2),
        ('MATCH (n:Origin) OPTIONAL MATCH (n)-[e:Link]->(m)-[f:Marker]->(p)',true,3,1,2),
        ('MATCH (n:AbsentOrigin)-[e:Link]->(m)-[f:Marker]->(p)',false,0,0,0)
    ) AS cases(prefix,optional,total,node_values,edge_values) LOOP
        q := fixture.prefix || projections;
        expected_flags := CASE WHEN fixture.optional THEN ARRAY[]::text[] ELSE ARRAY['GA04@1'] END;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position,feature_id)=expected_flags
            AND ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'element_nullif')
                      ORDER BY character_position,feature_id)=expected_flags,q;
        ASSERT pg_temp.check_nullable_element_heading('element_nullif',q,'inferred','NNEEEE'),q;
        FOR adapter IN SELECT * FROM (VALUES
            ('images','gql.typed_node_value','gql.typed_edge_value'),
            ('references','gql.node_reference','gql.edge_reference')
        ) AS layouts(name,node_type,edge_type) LOOP
            ASSERT pg_temp.check_nullable_element_heading('element_nullif',q,adapter.name,'NNEEEE'),q;
            EXECUTE format($sql$
                SELECT count(*) AS total, count(node_nullif) AS node_values,
                       count(edge_nullif) AS edge_values, count(same_edge_nullif) AS same_edge_values,
                       coalesce(bool_and(node_nullif::text IS NOT DISTINCT FROM node_case::text
                           AND edge_nullif::text IS NOT DISTINCT FROM edge_case::text
                           AND same_edge_nullif::text IS NOT DISTINCT FROM same_edge_case::text),TRUE)
                           AS agrees
                FROM gql.request(%1$L) t(node_nullif %2$s,node_case %2$s,
                    edge_nullif %3$s,edge_case %3$s,same_edge_nullif %3$s,same_edge_case %3$s)
            $sql$,q,adapter.node_type,adapter.edge_type) INTO STRICT actual;
            ASSERT actual.total=fixture.total AND actual.node_values=fixture.node_values
                AND actual.edge_values=fixture.edge_values AND actual.same_edge_values=0 AND actual.agrees,q;
        END LOOP;
    END LOOP;
    PERFORM gql.request('DROP GRAPH element_nullif SESSION CLOSE');
END $element_nullif_heading$;
SELECT 'fixed element NULLIF heading checked';

CREATE FUNCTION pg_temp.check_child_return_heading(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_child_return_heading' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.check_count_sibling_heading(text,text) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_count_sibling_heading' LANGUAGE C STRICT;

-- §14.11 SR 11. A star propagates the child's working table, including
-- OPTIONAL MATCH nullability and excluding the inherited working record.
DO $child_return_heading$
DECLARE
    template constant text := $gql$MATCH (root_node:RootProbe)
        RETURN EXISTS {
            MATCH (root_node)-[seed_edge:Seed]->(base_node:BaseProbe)
            OPTIONAL MATCH (base_node)-[tail_edge:Tail]->(leaf_node:LeafProbe)
            RETURN %s
        } AS hit,root_node AS outer_value$gql$;
    use_star boolean;
    populated text;
    empty_child text;
    empty_result text;
BEGIN
    PERFORM gql.request('CREATE GRAPH child_heading ANY');
    PERFORM gql.request('SESSION SET GRAPH child_heading');
    PERFORM gql.request('INSERT (:RootProbe {expected:TRUE})-[:Seed]->(:BaseProbe)-[:Tail]->(:LeafProbe),
        (:RootProbe {expected:TRUE})-[:Seed]->(:BaseProbe),(:RootProbe {expected:FALSE})');
    FOREACH use_star IN ARRAY ARRAY[true,false] LOOP
        populated := format(template,CASE WHEN use_star THEN '*'
            ELSE 'tail_edge,seed_edge,leaf_node,base_node' END);
        empty_child := replace(populated,':BaseProbe)',':AbsentBaseProbe)');
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(populated))=ARRAY['GA04@1'],populated;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(empty_child))=ARRAY['GA04@1'],empty_child;
        ASSERT pg_temp.check_child_return_heading('child_heading',populated,use_star);
        ASSERT pg_temp.check_child_return_heading('child_heading',empty_child,use_star);
        ASSERT (SELECT count(*)=3 AND count(*) FILTER (WHERE hit)=2 AND
            bool_and(hit = (gql.property_scalar_send(gql.get_property_scalar((outer_value).properties,'expected'))
                = gql.property_scalar_send(gql.pack_property_scalar(TRUE))))
            FROM gql.request(populated) r(hit boolean,outer_value gql.typed_node_value)),populated;
        ASSERT (SELECT count(*)=3 AND bool_and(hit IS FALSE)
            FROM gql.request(empty_child) r(hit boolean,outer_value gql.typed_node_value)),empty_child;
    END LOOP;
    populated := 'MATCH (n:RootProbe) RETURN EXISTS { RETURN n AS x } AS hit,COUNT(*) AS c';
    empty_result := replace(populated,':RootProbe)',':AbsentRootProbe)');
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(populated))=ARRAY['GA04@1'],populated;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(empty_result))=ARRAY['GA04@1'],empty_result;
    ASSERT pg_temp.check_count_sibling_heading('child_heading',populated);
    ASSERT pg_temp.check_count_sibling_heading('child_heading',empty_result);
    ASSERT (SELECT count(*)=3 AND bool_and(hit IS TRUE AND c=1)
        FROM gql.request(populated) r(hit boolean,c bigint)),populated;
    ASSERT NOT EXISTS (SELECT FROM gql.request(empty_result) r(hit boolean,c bigint)),empty_result;
    PERFORM gql.request('DROP GRAPH child_heading SESSION CLOSE');
END $child_return_heading$;
SELECT 'child RETURN heading checked';

CREATE FUNCTION pg_temp.check_fixed_row_membership(text,text,bigint) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_fixed_row_membership' LANGUAGE C STRICT;
CREATE FUNCTION pg_temp.fixed_match_packing(text,text) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_fixed_match_packing' LANGUAGE C STRICT;

-- §§4.13.3 D2 and 4.15.4 D24. One closed heading admits the dynamic property types
-- and the nullable conditional reference of every fixed MATCH result.
-- The GA04 diagnostics make these optional-feature controls.
DO $fixed_row_membership$
DECLARE
    populated constant text := $gql$MATCH (a:N)-[e:E]->(b:N)
        RETURN e.payload AS data_value,b AS dst_node,e AS link_edge,
            CASE WHEN a=b THEN a END AS loop_node,a AS src_node$gql$;
    empty_result text := replace(populated,'[e:E]','[e:Absent]');
    width int;
    copies int;
    path text;
    pad text;
    empty_input boolean;
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH fixed_row_member ANY');
    PERFORM gql.request('SESSION SET GRAPH fixed_row_member');
    PERFORM gql.request('INSERT (a:N)-[:E {payload:TRUE}]->(a),(a)-[:E {payload:''blue''}]->(b:N),
        (a)-[:E {payload:NULL}]->(b),(a)-[:E]->(b)');
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(populated)
                 ORDER BY character_position,feature_id)=ARRAY['GA04@1'];
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(empty_result)
                 ORDER BY character_position,feature_id)=ARRAY['GA04@1'];
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(populated,'fixed_row_member'))=ARRAY['GA04@1'];
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(empty_result,'fixed_row_member'))=ARRAY['GA04@1'];
    ASSERT pg_temp.check_fixed_row_membership('fixed_row_member',populated,4);
    ASSERT pg_temp.check_fixed_row_membership('fixed_row_member',empty_result,0);
    ASSERT (SELECT count(*)=4 AND count(DISTINCT (link_edge).id)=4 AND count(loop_node)=1
        AND count(*) FILTER (WHERE gql.property_scalar_send(data_value) =
            gql.property_scalar_send(gql.pack_property_scalar(TRUE)))=1
        AND count(*) FILTER (WHERE gql.property_scalar_send(data_value) =
            gql.property_scalar_send(gql.pack_property_scalar(convert_to('blue','UTF8'))))=1
        AND count(*) FILTER (WHERE data_value IS NULL)=2
        FROM gql.request(populated) r(data_value gql.property_scalar,dst_node gql.typed_node_value,
            link_edge gql.typed_edge_value,loop_node gql.typed_node_value,src_node gql.typed_node_value));

    -- Four slots precede the padding. The single loop contributes
    -- exactly one walk, independent of direction and witness count.
    PERFORM gql.request('INSERT (o:One)-[:Pad]->(o),(:Dup),(:Dup)');
    FOR width,copies,path,empty_input IN
        SELECT * FROM (VALUES (128),(129)) w(i) CROSS JOIN (VALUES (1),(2)) d(i)
        CROSS JOIN (VALUES ('(a:N)-[e:E]->(b:N)'),('(b:N)<-[e:E]-(a:N)')) p(pattern)
        CROSS JOIN (VALUES (false),(true)) x(missing)
    LOOP
        pad := CASE copies WHEN 1 THEN ',(:One)' ELSE ',(:Dup)' END ||
               CASE width WHEN 128 THEN ',(:One),(:One)'||repeat('-[:Pad]->()',61)
                          ELSE ',(:One)'||repeat('-[:Pad]->()',62) END;
        q := replace(populated,'(a:N)-[e:E]->(b:N)',path||pad);
        IF empty_input THEN q := replace(q,'[e:E]','[e:Absent]'); END IF;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'fixed_row_member'))=ARRAY['GA04@1'],q;
        ASSERT pg_temp.fixed_match_packing('fixed_row_member',q)=(width=129),q;
        ASSERT pg_temp.check_fixed_row_membership('fixed_row_member',q,
            CASE WHEN empty_input THEN 0 ELSE 4*copies END),q;
        ASSERT NOT EXISTS (
            WITH expected AS (
                SELECT gql.property_scalar_send(gql.get_property_scalar(properties,'payload')),
                       target,id,gql.property_map_send(properties),
                       CASE WHEN source OPERATOR(gql.=) target THEN source END,source,true
                FROM fixed_row_member.edges CROSS JOIN generate_series(1,copies)
                WHERE label='E' AND directed AND NOT empty_input
            ), actual AS (
                SELECT gql.property_scalar_send(data_value),(dst_node).id,(link_edge).id,
                       gql.property_map_send((link_edge).properties),(loop_node).id,(src_node).id,
                       ((src_node).graph='fixed_row_member' AND (dst_node).graph='fixed_row_member'
                        AND (link_edge).graph='fixed_row_member' AND (link_edge).label='E' AND (link_edge).directed
                        AND (src_node).labels=ARRAY['N'] AND (dst_node).labels=ARRAY['N']
                        AND (loop_node IS NOT DISTINCT FROM NULL OR
                             ((loop_node).graph='fixed_row_member' AND (loop_node).labels=ARRAY['N']))) IS TRUE
                FROM gql.request(q) r(data_value gql.property_scalar,dst_node gql.typed_node_value,
                    link_edge gql.typed_edge_value,loop_node gql.typed_node_value,src_node gql.typed_node_value)
            )
            (TABLE actual EXCEPT ALL TABLE expected) UNION ALL (TABLE expected EXCEPT ALL TABLE actual)
        ),q;
    END LOOP;
    PERFORM gql.request('DROP GRAPH fixed_row_member SESSION CLOSE');
END $fixed_row_membership$;
SELECT 'fixed RETURN row membership checked';

CREATE FUNCTION pg_temp.check_fixed_operand_value_type(text,text,boolean) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_fixed_operand_value_type' LANGUAGE C STRICT;

-- §20.1 SR 1. A scalar aggregate operand has a value type in all three
-- fixed plans, including when OPTIONAL supplies NULL or no row is present.
DO $fixed_value_expression_types$
DECLARE
    items constant text := $gql$ RETURN m AS bound_node,
        CASE WHEN m IS NOT NULL THEN TRUE END AS direct_value,
        MIN(CASE WHEN m IS NOT NULL THEN TRUE END) AS aggregate_value$gql$;
    fixture record;
    query text;
    expected_flags text[];
BEGIN
    PERFORM gql.request('CREATE GRAPH operand_sites ANY');
    PERFORM gql.request('SESSION SET GRAPH operand_sites');
    PERFORM gql.request('INSERT (:Src)-[:R]->(:Dst),(:Src)');
    FOR fixture IN SELECT * FROM (VALUES
        ('MATCH (n:Src)-[:R]->(m:Dst)',false,1,0),
        ('MATCH (n:Src) OPTIONAL MATCH (n)-[:R]->(m:Dst)',true,2,1),
        ('MATCH (n:Absent)-[:R]->(m:Dst)',false,0,0)
    ) AS f(pattern,optional,total,nulls) LOOP
        query := fixture.pattern || items;
        expected_flags := CASE WHEN fixture.optional THEN ARRAY[]::text[] ELSE ARRAY['GA04@1'] END;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(query)
                     ORDER BY character_position,feature_id)=expected_flags,query;
        ASSERT pg_temp.check_fixed_operand_value_type('operand_sites',query,fixture.optional),query;
        ASSERT (SELECT count(*)=fixture.total
            AND count(*) FILTER (WHERE bound_node IS NULL AND direct_value IS NULL
                AND aggregate_value IS NULL)=fixture.nulls
            AND count(*) FILTER (WHERE (bound_node).id IS NOT NULL AND direct_value IS TRUE
                AND aggregate_value IS TRUE)=fixture.total-fixture.nulls
            FROM gql.request(query)
                r(bound_node gql.typed_node_value,direct_value boolean,aggregate_value boolean)),query;
    END LOOP;
    PERFORM gql.request('DROP GRAPH operand_sites SESSION CLOSE');
END $fixed_value_expression_types$;
SELECT 'fixed value expression types checked';
DROP EXTENSION pg_gql;
