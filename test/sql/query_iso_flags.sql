-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;
SET pg_gql.allow_double_minus_comments = on;
SET pg_gql.allow_long_identifiers = on;

-- §§16.3 SR20 and 22.13 CR1. Root fixed MATCH compares complete
-- implicit headings, even without a graph or a reached candidate.
BEGIN;
CREATE ROLE flag_match_reader;
GRANT USAGE ON SCHEMA gql TO flag_match_reader;
SET LOCAL ROLE flag_match_reader;
DO $match_heading_flags$
DECLARE
    c record;
    q text;
    graph_name text;
    expected text[];
    observed text[];
BEGIN
    FOR c IN SELECT * FROM (VALUES
        ('MATCH (n) RETURN TRUE AS v', ARRAY[1]),
        ('MATCH (n:Missing) RETURN TRUE AS v', ARRAY[1]),
        ('/* 時 */ MATCH (n) RETURN TRUE AS v', ARRAY[9]),
        ('MATCH () RETURN TRUE AS v', ARRAY[]::integer[]),
        ('MATCH () MATCH () RETURN TRUE AS v', ARRAY[]::integer[]),
        ('MATCH (n) MATCH (n) RETURN TRUE AS v', ARRAY[1]),
        ('MATCH (a),(b) MATCH (b),(a) RETURN TRUE AS v', ARRAY[1]),
        ('MATCH (n) MATCH (m) RETURN TRUE AS v', ARRAY[1,11]),
        ('MATCH (n) MATCH () RETURN TRUE AS v', ARRAY[1,11]),
        ('MATCH () MATCH (n) RETURN TRUE AS v', ARRAY[10]),
        ('MATCH (n) RETURN 1=TRUE AS v', ARRAY[1,19]),
        ('MATCH (n) RETURN EXISTS { MATCH (m) RETURN TRUE AS v } AS v', ARRAY[1,27]),
        ('RETURN EXISTS { MATCH (n) RETURN TRUE AS v } AS v',ARRAY[17]),
        ('OPTIONAL MATCH (n) RETURN TRUE AS v', ARRAY[10]),
        ('OPTIONAL MATCH () RETURN TRUE AS v', ARRAY[]::integer[]),
        ('/* 時 */ OPTIONAL MATCH (n) RETURN TRUE AS v', ARRAY[18])
    ) t(source,expected) LOOP
        expected := ARRAY(SELECT 'GA04@'||pos FROM unnest(c.expected) t(pos));
        observed := ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(c.source)
                          ORDER BY character_position);
        ASSERT observed=expected,format('%s -> %s',c.source,observed);
        FOREACH graph_name IN ARRAY ARRAY[NULL::text,'','missing_flag_match_graph'] LOOP
            observed := ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(c.source,graph_name)
                              ORDER BY character_position);
            ASSERT observed=expected,format('%s -> %s',c.source,observed);
        END LOOP;
    END LOOP;
    -- Other input/scope constructors are not diagnosed by this bounded
    -- check. Their existing feature flags and comparison sites remain.
    FOREACH q IN ARRAY ARRAY[
        'MATCH (n) OPTIONAL MATCH (m) RETURN TRUE AS v',
        'OPTIONAL MATCH (n) MATCH (m) RETURN TRUE AS v',
        'MATCH (n) RETURN TRUE AS v UNION ALL MATCH (m) RETURN TRUE AS v',
        'MATCH (n) RETURN n NEXT MATCH (n) RETURN TRUE AS v',
        'LET x=1 MATCH (n) RETURN TRUE AS v',
        'MATCH (n) LET x=1 RETURN TRUE AS v',
        'FOR x IN [1] MATCH (n) RETURN TRUE AS v',
        'MATCH (n) YIELD n RETURN TRUE AS v',
        'USE missing_flag_match_graph MATCH (n) RETURN TRUE AS v',
        'RETURN EXISTS { (n) } AS v',
        'MATCH (n) RETURN VALUE { RETURN TRUE AS v } AS v',
        'MATCH (n) RETURN TABLE { RETURN TRUE AS v } AS v',
        'MATCH (n)-[n]->() RETURN TRUE AS v',
        'MATCH (n) MATCH ()-[n]->() RETURN TRUE AS v'
    ] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GA04'),q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'missing_flag_match_graph')
                           WHERE feature_id='GA04'),q;
    END LOOP;
END $match_heading_flags$;
ROLLBACK;

-- §14.4 SR4(f)(i) lowers an ordinary OPTIONAL MATCH through a simple
-- MATCH. GQ21 belongs to explicit blocks, not to this required syntax.
BEGIN;
CREATE FUNCTION pg_temp.check_optional_match_heading(text,text,integer) RETURNS boolean
AS '$libdir/pg_gql', 'pg_gql_test_optional_match_heading' LANGUAGE C STRICT;
DO $optional_match_heading_flags$
DECLARE
    c record;
    q text;
    graph_name text;
BEGIN
    PERFORM gql.request('CREATE GRAPH flag_optional_heading ANY');
    PERFORM gql.request('SESSION SET GRAPH flag_optional_heading');
    PERFORM gql.request('INSERT (:C20One {v:7}),(:C20Many {v:11}),(:C20Many {v:13})');

    FOR c IN SELECT * FROM (VALUES
        ('C20Missing', ARRAY[NULL::integer], ARRAY[true], ARRAY[true]),
        ('C20One', ARRAY[7], ARRAY[false], ARRAY[true]),
        ('C20Many', ARRAY[11,13], ARRAY[false,false], ARRAY[true,true])
    ) t(label, named_values, named_nulls, anonymous_values) LOOP
        q := format('OPTIONAL MATCH (n:%s) RETURN n.v AS v',c.label);
        ASSERT pg_temp.check_optional_match_heading('flag_optional_heading',q,1),q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@10'],q;
        FOREACH graph_name IN ARRAY ARRAY[NULL::text,'','missing_optional_heading','flag_optional_heading'] LOOP
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,graph_name))=ARRAY['GA04@10'],q;
        END LOOP;
        ASSERT ARRAY(SELECT (gql.unpack_numeric_scalar(v)).exact::integer
                     FROM gql.request(q) t(v gql.property_scalar) ORDER BY 1)
            IS NOT DISTINCT FROM c.named_values,q;
        q := format('OPTIONAL MATCH (n:%s) RETURN n IS NULL AS v',c.label);
        ASSERT ARRAY(SELECT v FROM gql.request(q) t(v boolean))
            IS NOT DISTINCT FROM c.named_nulls,q;

        q := format('OPTIONAL MATCH (:%s) RETURN TRUE AS v',c.label);
        ASSERT pg_temp.check_optional_match_heading('flag_optional_heading',q,0),q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'flag_optional_heading')),q;
        ASSERT ARRAY(SELECT v FROM gql.request(q) t(v boolean))
            IS NOT DISTINCT FROM c.anonymous_values,q;
    END LOOP;

    q := 'OPTIONAL MATCH (n:C20One)-[e:C20Missing]->(m) RETURN n AS v';
    ASSERT pg_temp.check_optional_match_heading('flag_optional_heading',q,3),q;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@10'],q;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_optional_heading'))=ARRAY['GA04@10'],q;
    ASSERT ARRAY(SELECT v IS NULL FROM gql.request(q) t(v gql.typed_node_value))=ARRAY[true],q;

    q := 'MATCH (:C20Missing) RETURN TRUE AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(v boolean)),q;
    q := 'MATCH (n:C20One) RETURN n.v AS v';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
    ASSERT ARRAY(SELECT (gql.unpack_numeric_scalar(v)).exact::integer
                 FROM gql.request(q) t(v gql.property_scalar))=ARRAY[7],q;

    FOR c IN SELECT * FROM (VALUES
        ('OPTIONAL { MATCH (n:C20Missing) } RETURN n AS v', ARRAY['GQ21@1']),
        ('OPTIONAL ( MATCH (n:C20Missing) ) RETURN n AS v', ARRAY['GQ21@1']),
        ('RETURN EXISTS { OPTIONAL MATCH (n:C20Missing) RETURN n AS v } AS v', ARRAY['GA04@26']),
        ('OPTIONAL MATCH (n:C20One) RETURN EXISTS { MATCH (m:C20Missing) RETURN m } AS v', ARRAY['GA04@10','GA04@43'])
    ) t(source, expected) LOOP
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(c.source))=c.expected,c.source;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(c.source,'flag_optional_heading'))=c.expected,c.source;
    END LOOP;

    -- The terminal OPTIONAL's inner MATCH sees the anonymous prefix's
    -- empty heading; flagging must not change its output bag.
    FOR c IN SELECT * FROM (VALUES
        ('MATCH (:C20One) OPTIONAL MATCH (n:C20One) RETURN n IS NULL AS v',
         ARRAY['GA04@26'], ARRAY[false]),
        ('MATCH (:C20One) OPTIONAL MATCH (n:C20One) RETURN EXISTS { MATCH (m:C20One) RETURN m } AS v',
         ARRAY['GA04@26','GA04@59'], ARRAY[true]),
        ('MATCH (:C20One) OPTIONAL MATCH (n:C20Many) RETURN n IS NULL AS v',
         ARRAY['GA04@26'], ARRAY[false,false]),
        ('MATCH (:C20One) OPTIONAL MATCH (n:C20Missing) RETURN n IS NULL AS v',
         ARRAY['GA04@26'], ARRAY[true]),
        ('MATCH (:C20Missing) OPTIONAL MATCH (n:C20One) RETURN n IS NULL AS v',
         ARRAY['GA04@30'], ARRAY[]::boolean[]),
        ('MATCH (:C20One) MATCH (:C20Many) OPTIONAL MATCH (n:C20One) RETURN n IS NULL AS v',
         ARRAY['GA04@43'], ARRAY[false,false]),
        ('/* 時 */ MATCH (:C20One) OPTIONAL MATCH (n:C20One) RETURN n IS NULL AS v',
         ARRAY['GA04@34'], ARRAY[false]),
        ('MATCH (:C20One) OPTIONAL MATCH (:C20One) RETURN TRUE AS v',
         ARRAY[]::text[], ARRAY[true]),
        ('MATCH (:C20One) OPTIONAL MATCH (:C20Missing) RETURN TRUE AS v',
         ARRAY[]::text[], ARRAY[true]),
        ('MATCH (:C20Missing) OPTIONAL MATCH (:C20One) RETURN TRUE AS v',
         ARRAY[]::text[], ARRAY[]::boolean[])
    ) t(source, expected_flags, expected_rows) LOOP
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(c.source)
                     ORDER BY feature_id,character_position)=c.expected_flags,c.source;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(c.source,'flag_optional_heading')
                     ORDER BY feature_id,character_position)=c.expected_flags,c.source;
        ASSERT ARRAY(SELECT v FROM gql.request(c.source) t(v boolean) ORDER BY v)
                     =c.expected_rows,c.source;
    END LOOP;
    q := 'MATCH (:C20One) OPTIONAL MATCH (n:C20One) RETURN 1=TRUE AS v';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                 ORDER BY feature_id,character_position)=ARRAY['GA04@26','GA04@51'],q;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_optional_heading')
                 ORDER BY feature_id,character_position)=ARRAY['GA04@26','GA04@51'],q;

    -- The public flag parser accepts wide syntax without setting the
    -- execution-side packed flag. Bound this slice by pattern/edge width.
    FOR c IN SELECT * FROM (VALUES
        ('MATCH ' || repeat('(),',126) || '() OPTIONAL MATCH (n) RETURN TRUE AS v',
         ARRAY['GA04@397']),
        ('MATCH ' || repeat('(),',127) || '() OPTIONAL MATCH (n) RETURN TRUE AS v',
         ARRAY[]::text[]),
        ('MATCH ' || repeat('()-[]->',63) || '() OPTIONAL MATCH (n) RETURN TRUE AS v',
         ARRAY['GA04@460']),
        ('MATCH ' || repeat('()-[]->',64) || '() OPTIONAL MATCH (n) RETURN TRUE AS v',
         ARRAY[]::text[])
    ) t(source, expected_flags) LOOP
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(c.source)
                     ORDER BY feature_id,character_position)=c.expected_flags,c.source;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(c.source,'flag_optional_heading')
                     ORDER BY feature_id,character_position)=c.expected_flags,c.source;
    END LOOP;

    -- Ineligible chains and explicitly written alternatives remain outside
    -- this flagger slice.
    FOREACH q IN ARRAY ARRAY[
        'MATCH (n:C20One) OPTIONAL MATCH (m:C20One) RETURN TRUE AS v',
        'OPTIONAL MATCH (:C20One) MATCH (n:C20One) RETURN TRUE AS v',
        'MATCH (:C20One) OPTIONAL MATCH (:C20One) OPTIONAL MATCH (n:C20One) RETURN TRUE AS v'
    ] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GA04'),q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'flag_optional_heading') WHERE feature_id='GA04'),q;
    END LOOP;
    q := 'MATCH (:C20One) OPTIONAL MATCH (n:C20One) YIELD n RETURN TRUE AS v';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GQ19@43'],q;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_optional_heading'))=ARRAY['GQ19@43'],q;
    q := 'MATCH (:C20One) OPTIONAL { MATCH (n:C20One) } RETURN TRUE AS v';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GQ21@17'],q;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_optional_heading'))=ARRAY['GQ21@17'],q;
END $optional_match_heading_flags$;

-- §§14.4 SR4(f)(i), 14.9, 14.10 SR4 and 16.3 SR20. A page changes
-- order or cardinality, not the two headings of the optional operand.
DO $optional_page_headings$
DECLARE
    c record;
    page text;
    q text;
    expected text[];
    n integer;
BEGIN
    FOR c IN SELECT * FROM (VALUES
        ('(:C20One)', '(n:C20Many)', 1, 2),
        ('(:C20Many)', '(n:C20Missing)', 1, 2),
        ('(:C20Missing)', '(n:C20One)', 1, 0),
        ('(:C20One)', '(:C20One)-[e:Arc]->(:C20Many)', 1, 1),
        ('(:C20One)', '(:C20Many)', 0, 2)
    ) AS cases(prefix,operand,fields,rows) LOOP
        FOREACH page IN ARRAY ARRAY[' ORDER BY z DESC,z','',' LIMIT 0',' ORDER BY z OFFSET 1 LIMIT 1'] LOOP
            q := format('MATCH %s OPTIONAL MATCH %s RETURN TRUE AS z%s',c.prefix,c.operand,page);
            expected := CASE WHEN c.fields=0 THEN ARRAY[]::text[]
                             ELSE ARRAY['GA04@'||strpos(q,'MATCH '||c.operand)] END;
            IF strpos(page,'OFFSET')>0 THEN
                expected := array_append(expected,'GQ12@'||strpos(q,'OFFSET'));
            END IF;
            IF strpos(page,'LIMIT')>0 THEN
                expected := array_append(expected,'GQ13@'||strpos(q,'LIMIT'));
            END IF;
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position)=expected,q;
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_optional_heading')
                         ORDER BY character_position)=expected,q;
            ASSERT pg_temp.check_optional_match_heading('flag_optional_heading',q,c.fields),q;
            n := CASE WHEN page=' LIMIT 0' THEN 0 WHEN strpos(page,'OFFSET')>0 THEN least(1,greatest(c.rows-1,0))
                      ELSE c.rows END;
            ASSERT ARRAY(SELECT z FROM gql.request(q) t(z boolean))=array_fill(true,ARRAY[n]),q;
        END LOOP;
    END LOOP;

    -- Before the first MATCH, between clauses and before RETURN.
    FOREACH q IN ARRAY ARRAY[
        'ORDER BY TRUE MATCH (:C20One) OPTIONAL MATCH (n:C20Many) RETURN TRUE AS z',
        'MATCH (:C20One) ORDER BY TRUE OPTIONAL MATCH (n:C20Many) RETURN TRUE AS z',
        'MATCH (:C20One) OPTIONAL MATCH (n:C20Many) ORDER BY n RETURN TRUE AS z',
        'MATCH (:C20One) LIMIT 1 OPTIONAL MATCH (n:C20Many) RETURN TRUE AS z'
    ] LOOP
        expected := ARRAY['GA04@'||strpos(q,'MATCH (n:')];
        IF strpos(q,'LIMIT')>0 THEN
            expected := array_prepend('GQ13@'||strpos(q,'LIMIT'),expected);
        END IF;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position)=expected,q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_optional_heading')
                     ORDER BY character_position)=expected,q;
        ASSERT pg_temp.check_optional_match_heading('flag_optional_heading',q,1),q;
        ASSERT (SELECT count(*)=2 AND bool_and(z) FROM gql.request(q) t(z boolean)),q;
    END LOOP;
END $optional_page_headings$;

-- §§16.3 SR20, 16.4 GR9 and 16.7 SR12. Predicates can remove candidates
-- without changing the headings compared before OPTIONAL null extension.
DO $optional_predicate_headings$
DECLARE
    c record;
    prefix text;
    operand text;
    q text;
    expected text[];
    rows_expected integer[];
    child_name text;
    next_name text;
BEGIN
    FOR c IN SELECT * FROM (VALUES
        ('TRUE', ARRAY[11,13]), ('FALSE', ARRAY[NULL::integer]),
        ('UNKNOWN', ARRAY[NULL::integer]), ('m.v=11', ARRAY[11]),
        ('m.v=7', ARRAY[NULL::integer]),
        ('EXISTS { MATCH (x:C20One) RETURN x }', ARRAY[11,13])
    ) t(condition,vals) LOOP
        FOREACH prefix IN ARRAY ARRAY['(:C20One)','(:C20Missing)'] LOOP
            FOREACH operand IN ARRAY ARRAY['(m:C20Many) WHERE %s','(m:C20Many WHERE %s)'] LOOP
                q := 'MATCH '||prefix||' OPTIONAL MATCH '||format(operand,c.condition)||' RETURN m.v AS v';
                expected := ARRAY['GA04@'||strpos(q,'MATCH (m:')];
                IF starts_with(operand,'(m:C20Many)') AND starts_with(c.condition,'EXISTS') THEN
                    expected := array_append(expected,'GA04@'||strpos(q,'MATCH (x:C20One)'));
                END IF;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                             ORDER BY character_position)=expected,q;
                IF strpos(q,'=')>0 THEN
                    expected := array_append(expected,'GA04@'||strpos(q,'='));
                END IF;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_optional_heading')
                             ORDER BY character_position)=expected,q;
                ASSERT pg_temp.check_optional_match_heading('flag_optional_heading',q,1),q;
                rows_expected := CASE WHEN prefix='(:C20One)' THEN c.vals ELSE ARRAY[]::integer[] END;
                ASSERT ARRAY(SELECT (gql.unpack_numeric_scalar(v)).exact::integer
                             FROM gql.request(q) t(v gql.property_scalar) ORDER BY 1)=rows_expected,q;
            END LOOP;
        END LOOP;
    END LOOP;

    -- Filtering the required input removes even the null-extended row.
    -- A child in an unselected arm must neither run nor contribute names.
    FOR c IN SELECT * FROM (VALUES
        ('MATCH (:C20One) WHERE FALSE OPTIONAL MATCH (m:C20Many)',1,ARRAY[]::boolean[]),
        ('MATCH (:C20One) OPTIONAL MATCH (m:C20Many) WHERE TRUE',1,ARRAY[true,true]),
        ('MATCH (:C20One) OPTIONAL MATCH (:C20Many) WHERE FALSE',0,ARRAY[true]),
        ('MATCH (:C20One) OPTIONAL MATCH (:C20Many) WHERE TRUE',0,ARRAY[true,true])
    ) t(source,fields,vals) LOOP
        q := c.source||' RETURN CASE WHEN FALSE THEN EXISTS { MATCH (x:C20One) RETURN 1/0 AS w } ELSE TRUE END AS v';
        expected := CASE WHEN c.fields=0 THEN ARRAY[]::text[] ELSE ARRAY['GA04@'||strpos(q,'MATCH (m:')] END;
        expected := array_append(expected,'GA04@'||strpos(q,'MATCH (x:C20One)'));
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=expected,q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_optional_heading'))=expected,q;
        ASSERT pg_temp.check_optional_match_heading('flag_optional_heading',q,c.fields),q;
        ASSERT ARRAY(SELECT v FROM gql.request(q) t(v boolean))=c.vals,q;
    END LOOP;

    -- A child may correlate on m or bind x locally. The following root
    -- MATCH still compares its candidate against just the parent's m.
    FOREACH child_name IN ARRAY ARRAY['m','x'] LOOP
        FOREACH next_name IN ARRAY ARRAY['m','x'] LOOP
            q := format('MATCH (m:C20Many) WHERE EXISTS { MATCH (%1$s:C20Many) RETURN TRUE AS hit }
                         MATCH (%2$s:C20Many) RETURN %2$s.v AS v',child_name,next_name);
            expected := ARRAY['GA04@1'];
            IF child_name='x' THEN
                expected := array_append(expected,'GA04@'||strpos(q,'MATCH (x:C20Many) RETURN TRUE'));
            END IF;
            IF next_name='x' THEN
                expected := array_append(expected,'GA04@'||strpos(q,'MATCH (x:C20Many) RETURN x.v'));
            END IF;
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position)=expected,q;
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_optional_heading')
                         ORDER BY character_position)=expected,q;
            rows_expected := CASE WHEN next_name='m' THEN ARRAY[11,13] ELSE ARRAY[11,11,13,13] END;
            ASSERT ARRAY(SELECT (gql.unpack_numeric_scalar(v)).exact::integer
                         FROM gql.request(q) t(v gql.property_scalar) ORDER BY 1)=rows_expected,q;
        END LOOP;
    END LOOP;
    -- NEXT changes the child's working table only.
    q := 'MATCH (:C20One) OPTIONAL MATCH (m:C20Many) WHERE EXISTS {
              MATCH (x:C20One) RETURN x NEXT MATCH (y:C20One) RETURN y } RETURN m IS NULL AS v';
    expected := ARRAY['GA04@26','GQ20@'||strpos(q,'NEXT')];
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                 ORDER BY character_position)=expected,q;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_optional_heading')
                 ORDER BY character_position)=expected,q;
    ASSERT pg_temp.check_optional_match_heading('flag_optional_heading',q,1),q;
    ASSERT ARRAY(SELECT v FROM gql.request(q) t(v boolean))=ARRAY[false,false],q;
END $optional_predicate_headings$;

-- §§19.4, 24.3. Only a written MATCH contributes a GPBT diagnostic.
-- The child record and unit table are the same in all three forms.
CREATE FUNCTION pg_temp.exists_match_heading(text,text,text,text,text,boolean)
RETURNS boolean AS '$libdir/pg_gql','pg_gql_test_exists_match_heading' LANGUAGE C STRICT;
DO $exists_match_headings$
DECLARE
    c record;
    site text;
    spelling text;
    probe text;
    q text;
    expected text[];
    result boolean[];
BEGIN
    PERFORM gql.request('INSERT (:C85Start)-[:C85Link]->(:C85End)');
    FOR c IN SELECT * FROM (VALUES
        ('MATCH ()-[e:C85Link]->() ','e','()-[e:C85Link]->()','e',true,1,true),
        ('MATCH ()-[e:C85Link]->() ','e','()-[f:C85Link]->()','f',false,1,true),
        ('','','(:C20One)','',true,1,true),
        ('','','(q:C20Many)','q',false,1,true),
        ('MATCH (:C20One) ','','(q:C20Missing)','q',false,1,false),
        ('MATCH (m:C20Many) ','m','(m:C20Many)','m',true,2,true),
        ('MATCH (m:C20Many) ','m','(q:C20Many)','q',false,2,true),
        ('MATCH (m:C20Many) ','m','(:C20One)','',false,2,true),
        ('MATCH (m:C20Missing) ','m','(q:C20Many)','q',false,0,true),
        ('OPTIONAL MATCH (m:C20Missing) ','m','(m:C20Many)','m',true,1,false),
        ('OPTIONAL MATCH (m:C20Missing) ','m','(q:C20Many)','q',false,1,true),
        ('MATCH (m:C20Many),(b:C20One) ','m,b','(b:C20One),(m:C20Many)','b,m',true,2,true),
        ('MATCH (m:C20Many),(b:C20One) ','m,b','(m:C20Many)','m',false,2,true),
        ('MATCH (m:C20Many) ','m','(m:C20Many),(b:C20One)','m,b',false,2,true)
    ) t(prefix,outer_names,pattern,inner_names,comparable,cardinality,hit) LOOP
        FOREACH site IN ARRAY ARRAY['RETURN','ORDER BY'] LOOP
            FOREACH spelling IN ARRAY ARRAY['EXISTS { MATCH %s RETURN TRUE AS present }',
                                             'EXISTS { %s }','EXISTS (%s)'] LOOP
                probe := format(spelling,c.pattern);
                q := c.prefix||CASE site WHEN 'RETURN' THEN 'RETURN '||probe||' AS v'
                         ELSE 'ORDER BY '||probe||' RETURN TRUE AS v' END;
                expected := CASE WHEN c.outer_names='' THEN ARRAY[]::text[]
                                 ELSE ARRAY['GA04@'||strpos(c.prefix,'MATCH')] END;
                IF NOT c.comparable AND strpos(probe,'MATCH')>0 THEN
                    expected := array_append(expected,'GA04@'||(strpos(q,probe)+strpos(probe,'MATCH')-1));
                END IF;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                             ORDER BY character_position)=expected,q;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_optional_heading')
                             ORDER BY character_position)=expected,q;
                ASSERT pg_temp.exists_match_heading('flag_optional_heading',q,site,c.outer_names,
                                                    c.inner_names,c.comparable),q;
                result := ARRAY(SELECT v FROM gql.request(q) t(v boolean));
                ASSERT cardinality(result)=c.cardinality AND
                       (c.cardinality=0 OR result=array_fill(site='ORDER BY' OR c.hit,ARRAY[c.cardinality])),q;
            END LOOP;
        END LOOP;
    END LOOP;

    -- A later declaration cannot enter an earlier input sort key.
    q := 'MATCH (a:C20One) ORDER BY EXISTS { MATCH (a:C20One),(b:C20Many) RETURN TRUE AS ok }
          MATCH (b:C20Many) RETURN EXISTS { MATCH (b:C20Many),(a:C20One) RETURN TRUE AS ok } AS v';
    expected := ARRAY['GA04@1','GA04@'||strpos(q,'MATCH (a:C20One),(b:'),
                     'GA04@'||strpos(q,'MATCH (b:C20Many) RETURN EXISTS')];
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                 ORDER BY character_position)=expected,q;
    ASSERT pg_temp.exists_match_heading('flag_optional_heading',q,'ORDER BY','a','a,b',false),q;
    ASSERT pg_temp.exists_match_heading('flag_optional_heading',q,'RETURN','a,b','b,a',true),q;
    ASSERT ARRAY(SELECT v FROM gql.request(q) t(v boolean))=ARRAY[true,true],q;

    -- SR25 projects the referenced candidate fields, not the whole pattern.
    q := 'MATCH (a:C20One),(b:C20Many) WHERE EXISTS { MATCH (x:C20One) RETURN TRUE AS ok } RETURN TRUE AS v';
    expected := ARRAY['GA04@1','GA04@'||strpos(q,'MATCH (x:')];
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                 ORDER BY character_position)=expected,q;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_optional_heading')
                 ORDER BY character_position)=expected,q;
    ASSERT pg_temp.exists_match_heading('flag_optional_heading',q,'WHERE','','x',false),q;
    ASSERT ARRAY(SELECT v FROM gql.request(q) t(v boolean))=ARRAY[true,true],q;
    -- §19.4 SR3 adds only RETURN. A written MATCH remains subject to CR1.
    q := 'RETURN EXISTS { MATCH (q:C20One) } AS v';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY feature_id)
           =ARRAY['GA04@17','GQ22@17'],q;
    ASSERT (SELECT v FROM gql.request(q) t(v boolean)),q;
END $exists_match_headings$;

-- §§16.3 SR25, 19.4 GR1 and 22.6 GR7. The whole search condition
-- determines the child record, including references after EXISTS.
DO $where_exists_headings$
DECLARE
    c record;
    label text;
    spelling text;
    probe text;
    q text;
    expected text[];
    vals integer[];
BEGIN
    FOR c IN SELECT * FROM (VALUES
        ('%s',                                    '(:C20One)',             '',   '',   true, true),
        ('%s',                                    '(x:C20One)',            '',   'x',  false,true),
        ('%s',                                    '(x:C20Missing)',        '',   'x',  false,false),
        ('m IS NOT NULL AND %s',                  '(:C20One)',             'm',  '',   false,true),
        ('%s AND m IS NOT NULL',                  '(:C20One)',             'm',  '',   false,true),
        ('%s AND b IS NOT NULL',                  '(x:C20One)',            'b',  'x',  false,true),
        ('m IS NOT NULL AND %s',                  '(m:C20Many)',           'm',  'm',  true, true),
        ('%s AND m IS NOT NULL',                  '(m:C20One)',            'm',  'm',  true, false),
        ('m IS NOT NULL AND %s AND b IS NOT NULL','(m:C20Many)',           'm,b','m',  false,true),
        ('m IS NOT NULL AND %s AND b IS NOT NULL','(b:C20One),(m:C20Many)','m,b','b,m',true, true)
    ) cases(condition,pattern,outer_names,inner_names,comparable,hit) LOOP
        FOREACH label IN ARRAY ARRAY['C20Many','C20Missing'] LOOP
            FOREACH spelling IN ARRAY ARRAY['EXISTS { MATCH %s RETURN TRUE AS present }',
                                             'EXISTS { %s }','EXISTS (%s)'] LOOP
                probe := format(spelling,c.pattern);
                q := format('MATCH (m:%s),(b:C20One) WHERE %s RETURN m.v AS v',
                            label,format(c.condition,probe));
                expected := ARRAY['GA04@1'];
                IF NOT c.comparable AND strpos(probe,'MATCH')>0 THEN
                    expected := array_append(expected,'GA04@'||(strpos(q,probe)+strpos(probe,'MATCH')-1));
                END IF;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                             ORDER BY character_position)=expected,q;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_optional_heading')
                             ORDER BY character_position)=expected,q;
                ASSERT pg_temp.exists_match_heading('flag_optional_heading',q,'WHERE',c.outer_names,
                                                    c.inner_names,c.comparable),q;
                vals := CASE WHEN label='C20Many' AND c.hit THEN ARRAY[11,13] ELSE ARRAY[]::integer[] END;
                ASSERT ARRAY(SELECT (gql.unpack_numeric_scalar(v)).exact::integer
                             FROM gql.request(q) t(v gql.property_scalar) ORDER BY 1)=vals,q;
            END LOOP;
        END LOOP;
    END LOOP;

    -- Only the child's RETURN mentions m. The anonymous candidate still
    -- has no projected fields, irrespective of the child's output alias.
    FOR c IN SELECT * FROM (VALUES
        ('TRUE AS hit','',true), ('m AS captured','m',false)
    ) cases(item,outer_names,comparable) LOOP
        q := format('MATCH (m:C20Many),(b:C20One) WHERE EXISTS { MATCH (:C20One) RETURN %s } RETURN m.v AS v',
                    c.item);
        expected := CASE WHEN c.comparable THEN ARRAY['GA04@1']
                         ELSE ARRAY['GA04@1','GA04@'||strpos(q,'MATCH (:C20One)')] END;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position)=expected,q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_optional_heading')
                     ORDER BY character_position)=expected,q;
        ASSERT pg_temp.exists_match_heading('flag_optional_heading',q,'WHERE',c.outer_names,'',c.comparable),q;
        ASSERT ARRAY(SELECT (gql.unpack_numeric_scalar(v)).exact::integer
                     FROM gql.request(q) t(v gql.property_scalar) ORDER BY 1)=ARRAY[11,13],q;
    END LOOP;

    -- A previous clause contributes m even without a reference in WHERE.
    -- Redeclaring m removes it before projection into the child.
    FOR c IN SELECT * FROM (VALUES
        ('(:C20One)', '(:C20One)', 'm', '', false, 2),
        ('(:C20One)', '(m:C20Many)', 'm', 'm', true, 2),
        ('(m:C20Many)', '(:C20One)', '', '', true, 1)
    ) cases(second,child,outer_names,inner_names,comparable,roots) LOOP
        q := format('MATCH (m:C20Many) MATCH %s WHERE EXISTS { MATCH %s RETURN TRUE AS ok } RETURN m.v AS v',
                    c.second,c.child);
        expected := ARRAY['GA04@1'];
        IF c.roots=2 THEN
            expected := array_append(expected,'GA04@'||strpos(q,'MATCH (:C20One)'));
        END IF;
        IF NOT c.comparable THEN
            expected := array_append(expected,'GA04@'||(strpos(q,'EXISTS')+length('EXISTS { ')));
        END IF;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position)=expected,q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_optional_heading')
                     ORDER BY character_position)=expected,q;
        ASSERT pg_temp.exists_match_heading('flag_optional_heading',q,'WHERE',c.outer_names,
                                            c.inner_names,c.comparable),q;
        ASSERT ARRAY(SELECT (gql.unpack_numeric_scalar(v)).exact::integer
                     FROM gql.request(q) t(v gql.property_scalar) ORDER BY 1)=ARRAY[11,13],q;
    END LOOP;

    -- Current correlation on a repeated declaration alone is an observation.
    -- Whether it constitutes a reference to the parent's m remains open.
    q := 'MATCH (m:C20Many),(b:C20One) WHERE EXISTS { MATCH (m:C20One) RETURN TRUE AS ok } RETURN TRUE AS v';
    ASSERT pg_temp.exists_match_heading('flag_optional_heading',q,'WHERE','m','m',true),q;
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(v boolean)),q;
    -- The written query uses graph-pattern shorthands throughout.
    -- Record the current identity correlation separately from GA04.
    FOR c IN SELECT * FROM (VALUES
        ('EXISTS { (m:C20One) }',0), ('EXISTS { (x:C20One) }',2),
        ('EXISTS { (:C20One) }',2), ('m IS NOT NULL AND EXISTS { (m:C20One) }',0)
    ) cases(condition,hits) LOOP
        q := 'MATCH (:C20Many) RETURN EXISTS { (m:C20Many) WHERE '||c.condition||' } AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'flag_optional_heading')),q;
        ASSERT (SELECT count(*)=2 AND count(*) FILTER (WHERE v)=c.hits
                FROM gql.request(q) t(v boolean)),q;
    END LOOP;
END $where_exists_headings$;

-- §§16.3 SR25, 16.17 SR5 and 14.10 SR4. A child's sort key can be the
-- only reference to a parent field. A public result alias cannot be
-- counted as an additional reference to a same-named parent field.
DO $where_exists_order_headings$
DECLARE
    c record;
    label text;
    site text;
    child text;
    prefix text;
    q text;
    alias_name text;
    outer_names text;
    expected text[];
    pos integer;
    item text;
    vals integer[];
BEGIN
    FOR c IN SELECT * FROM (VALUES
        ('(:C20One)',     ''),
        ('(:C20Missing)', ''),
        ('(m:C20Many)',   'm'),
        ('(b:C20One)',    'b'),
        ('(x:C20One)',    'x')
    ) p(pattern,inner_name) CROSS JOIN (VALUES
        ('TRUE',                       ''),
        ('m IS NOT NULL',              'm'),
        ('b IS NOT NULL',              'b'),
        ('m IS NOT NULL,b IS NOT NULL','m,b')
    ) k(keys,refs) LOOP
        FOREACH label IN ARRAY ARRAY['C20Many','C20Missing'] LOOP
            prefix := format('MATCH (m:%s),(b:C20One) WHERE EXISTS { ',label);
            FOREACH site IN ARRAY ARRAY['initial','input','terminal','project','alias'] LOOP
                CONTINUE WHEN site IN ('project','alias') AND c.refs='m,b';
                alias_name := coalesce(nullif(c.refs,''),'ok');
                child := CASE site
                    WHEN 'initial' THEN format('ORDER BY %s MATCH %s RETURN TRUE AS ok',c.keys,c.pattern)
                    WHEN 'input' THEN format('MATCH %s ORDER BY %s RETURN TRUE AS ok',c.pattern,c.keys)
                    WHEN 'terminal' THEN format('MATCH %s RETURN TRUE AS ok ORDER BY %s',c.pattern,c.keys)
                    WHEN 'project' THEN format('MATCH %s RETURN %s AS ok',c.pattern,c.keys)
                    WHEN 'alias' THEN format('MATCH %s RETURN TRUE AS %s ORDER BY %s',c.pattern,alias_name,alias_name)
                END;
                q := prefix||child||' } RETURN m.v AS v';
                -- Record the planner's current identity correlation on a
                -- repeated m or b independently of explicit key references.
                outer_names := concat_ws(',',
                    CASE WHEN c.inner_name='m' OR (site<>'alias' AND strpos(c.refs,'m')>0) THEN 'm' END,
                    CASE WHEN c.inner_name='b' OR (site<>'alias' AND strpos(c.refs,'b')>0) THEN 'b' END);
                expected := ARRAY['GA04@1'];
                IF outer_names<>c.inner_name THEN
                    expected := array_append(expected,'GA04@'||(length(prefix)+strpos(child,'MATCH ')));
                END IF;
                IF site='terminal' THEN
                    pos := strpos(q,'ORDER BY ')+length('ORDER BY ');
                    FOREACH item IN ARRAY string_to_array(c.keys,',') LOOP
                        IF item='TRUE' THEN
                            expected := array_append(expected,'GQ14@'||pos);
                        ELSE
                            expected := expected||ARRAY['GA07@'||pos,'GQ14@'||pos,'GQ16@'||pos];
                        END IF;
                        pos := pos+length(item)+1;
                    END LOOP;
                END IF;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                             ORDER BY character_position,feature_id)=expected,q;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_optional_heading')
                             ORDER BY character_position,feature_id)=expected,q;
                IF site='alias' AND alias_name=c.inner_name THEN
                    BEGIN
                        PERFORM FROM gql.request(q) t(v gql.property_scalar);
                        RAISE EXCEPTION 'accepted conflicting fixed name in %',q;
                    EXCEPTION WHEN SQLSTATE '42000' THEN
                        ASSERT SQLERRM=format('GQL RETURN name "%s" conflicts with a fixed outer binding',alias_name),q;
                    END;
                    CONTINUE;
                END IF;
                ASSERT pg_temp.exists_match_heading('flag_optional_heading',q,'WHERE',outer_names,
                                                    c.inner_name,outer_names=c.inner_name),q;
                vals := CASE WHEN label='C20Many' AND c.pattern<>'(:C20Missing)'
                             THEN ARRAY[11,13] ELSE ARRAY[]::integer[] END;
                ASSERT ARRAY(SELECT (gql.unpack_numeric_scalar(v)).exact::integer
                             FROM gql.request(q) t(v gql.property_scalar) ORDER BY 1)=vals,q;
            END LOOP;
        END LOOP;
    END LOOP;

    -- Resolve m inside the terminal expression, even next to an
    -- unprojected b. Replaying the caller must still find that b
    -- after the planner moves the extra key into private storage.
    prefix := 'MATCH (m:C20Many),(b:C20One) WHERE EXISTS { ';
    FOR c IN SELECT * FROM (VALUES
        ('TRUE AS m',          'm IS NOT NULL',               ''),
        ('DISTINCT TRUE AS m', 'm IS NOT NULL',               ''),
        ('TRUE AS m',          'NOT m',                       ''),
        ('TRUE AS m',          'm IS NOT NULL,b IS NOT NULL', 'b'),
        ('TRUE AS m',          'b IS NOT NULL,m IS NOT NULL', 'b')
    ) t(items,keys,required) LOOP
        q := prefix||'MATCH (:C20One) RETURN '||c.items||' ORDER BY '||c.keys||' } RETURN m.v AS v';
        expected := ARRAY['GA04@1'];
        IF c.required='b' THEN
            expected := array_append(expected,'GA04@'||(length(prefix)+1));
        END IF;
        pos := strpos(q,'ORDER BY ')+length('ORDER BY ');
        FOREACH item IN ARRAY string_to_array(c.keys,',') LOOP
            IF item='b IS NOT NULL' THEN
                expected := expected||ARRAY['GA07@'||pos,'GQ14@'||pos,'GQ16@'||pos];
            ELSE
                expected := array_append(expected,'GQ14@'||pos);
            END IF;
            pos := pos+length(item)+1;
        END LOOP;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position,feature_id)=expected,q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_optional_heading')
                     ORDER BY character_position,feature_id)=expected,q;
        ASSERT pg_temp.exists_match_heading('flag_optional_heading',q,'WHERE',c.required,'',c.required=''),q;
        ASSERT ARRAY(SELECT (gql.unpack_numeric_scalar(v)).exact::integer
                     FROM gql.request(q) t(v gql.property_scalar) ORDER BY 1)=ARRAY[11,13],q;
    END LOOP;

    -- The property owner is the renamed node. A scalar alias is not
    -- an element owner and retains the existing conflict diagnostic.
    FOREACH item IN ARRAY ARRAY['x','DISTINCT x','TRUE'] LOOP
        q := prefix||'MATCH (x:C20One) RETURN '||item||' AS m ORDER BY m.v IS NOT NULL } RETURN m.v AS v';
        expected := ARRAY['GA04@1','GA04@'||(length(prefix)+1),'GQ14@'||strpos(q,'m.v IS')];
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position,feature_id)=expected,q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_optional_heading')
                     ORDER BY character_position,feature_id)=expected,q;
        IF item='TRUE' THEN
            BEGIN
                PERFORM FROM gql.request(q) t(v gql.property_scalar);
                RAISE EXCEPTION 'accepted conflicting property owner in %',q;
            EXCEPTION WHEN SQLSTATE '42000' THEN
                ASSERT SQLERRM='GQL RETURN name "m" conflicts with a fixed outer binding',q;
            END;
        ELSE
            ASSERT pg_temp.exists_match_heading('flag_optional_heading',q,'WHERE','','x',false),q;
            ASSERT ARRAY(SELECT (gql.unpack_numeric_scalar(v)).exact::integer
                         FROM gql.request(q) t(v gql.property_scalar) ORDER BY 1)=ARRAY[11,13],q;
        END IF;
    END LOOP;

    -- Only the initial key establishes a reference independent of
    -- the repeated declaration. Inspect the anonymous sibling too.
    FOREACH site IN ARRAY ARRAY['initial','input'] LOOP
        child := CASE site WHEN 'initial' THEN 'ORDER BY m IS NOT NULL MATCH (m:C20Many)'
                           ELSE 'MATCH (m:C20Many) ORDER BY m IS NOT NULL' END;
        q := prefix||child||' RETURN TRUE AS ok } AND EXISTS { MATCH (:C20One) RETURN TRUE AS ok } RETURN m.v AS v';
        expected := ARRAY['GA04@1'];
        IF site='initial' THEN
            expected := array_append(expected,'GA04@'||strpos(q,'MATCH (:C20One)'));
        END IF;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position,feature_id)=expected,q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_optional_heading')
                     ORDER BY character_position,feature_id)=expected,q;
        ASSERT ARRAY(SELECT (gql.unpack_numeric_scalar(v)).exact::integer
                     FROM gql.request(q) t(v gql.property_scalar) ORDER BY 1)=ARRAY[11,13],q;
    END LOOP;
END $where_exists_order_headings$;

-- §§16.3 SR25, 20.7, 20.12 SR10. A result arm can supply the only
-- free reference to a parent field, even when the arm is not reached.
-- Keep condition-only and selector-only uses outside this assertion.
DO $where_exists_case_headings$
DECLARE
    c record;
    label text;
    site text;
    prefix text;
    child text;
    q text;
    expected text[];
    vals integer[];
    pos integer;
    padding constant text := repeat('WHEN FALSE THEN FALSE ',260);
BEGIN
    FOR c IN SELECT * FROM (VALUES
        ('(:C20One)',    '','CASE WHEN TRUE THEN TRUE ELSE FALSE END',                       'ok',''),
        ('(:C20One)',    '','CASE WHEN TRUE THEN m IS NOT NULL ELSE FALSE END',              'ok','m'),
        ('(:C20One)',    '','CASE WHEN TRUE THEN TRUE ELSE m IS NOT NULL END',               'ok','m'),
        ('(:C20One)',    '','CASE WHEN FALSE THEN m IS NOT NULL END',                        'ok','m'),
        ('(:C20Missing)','', 'CASE TRUE WHEN FALSE THEN TRUE ELSE m IS NOT NULL END',        'ok','m'),
        ('(:C20One)',    '','CASE TRUE WHEN TRUE THEN m IS NOT NULL ELSE FALSE END',         'ok','m'),
        ('(:C20One)',    '','CASE TRUE WHEN FALSE THEN FALSE WHEN TRUE THEN m IS NOT NULL END','ok','m'),
        ('(:C20One)',    '','CASE WHEN FALSE THEN m IS NOT NULL ELSE b IS NOT NULL END',     'ok','m,b'),
        ('(:C20One)',    '','CASE TRUE WHEN TRUE THEN b IS NOT NULL WHEN FALSE THEN m IS NOT NULL END','ok','m,b'),
        ('(:C20One)',    '','CASE WHEN TRUE THEN CASE TRUE WHEN FALSE THEN TRUE ELSE m IS NOT NULL END END','ok','m'),
        ('(:C20One)',    '','COALESCE(NULL,CASE WHEN TRUE THEN m IS NOT NULL END)',          'ok','m'),
        ('(:C20One)',    '','CASE '||padding||'ELSE m IS NOT NULL END',                      'ok','m'),
        ('(:C20One)',    '','CASE TRUE '||padding||'WHEN TRUE THEN m IS NOT NULL END',       'ok','m'),
        -- An explicit sibling reference supplies the repeated name. The
        -- other arm alone proves that the child's heading is different.
        ('(m:C20Many)','m','CASE WHEN TRUE THEN m IS NOT NULL ELSE b IS NOT NULL END',       'ok','m,b'),
        ('(b:C20One)', 'b','CASE TRUE WHEN TRUE THEN b IS NOT NULL WHEN FALSE THEN m IS NOT NULL END','ok','m,b'),
        ('(x:C20One)', 'x','CASE WHEN TRUE THEN x IS NOT NULL ELSE FALSE END',               'ok',''),
        -- A terminal result alias hides m in either result arm, leaving b free.
        ('(:C20One)',    '','CASE WHEN TRUE THEN m IS NOT NULL ELSE FALSE END',              'm',''),
        ('(:C20One)',    '','CASE WHEN TRUE THEN m IS NOT NULL ELSE b IS NOT NULL END',      'm','b'),
        ('(:C20One)',    '','CASE TRUE WHEN TRUE THEN b IS NOT NULL ELSE m IS NOT NULL END', 'm','b')
    ) cases(pattern,inner_name,expr,output_name,outer_names) LOOP
        FOREACH label IN ARRAY ARRAY['C20Many','C20Missing'] LOOP
            prefix := format('MATCH (m:%s),(b:C20One) WHERE ',label)||
                CASE WHEN c.inner_name IN ('m','b') THEN c.inner_name||' IS NOT NULL AND ' ELSE '' END||
                'EXISTS { ';
            FOREACH site IN ARRAY ARRAY['project','initial','input','terminal'] LOOP
                CONTINUE WHEN c.output_name='m' AND site<>'terminal';
                CONTINUE WHEN c.inner_name='x' AND site='initial';
                child := CASE site
                    WHEN 'project' THEN format('MATCH %s RETURN %s AS ok',c.pattern,c.expr)
                    WHEN 'initial' THEN format('ORDER BY %s MATCH %s RETURN TRUE AS ok',c.expr,c.pattern)
                    WHEN 'input' THEN format('MATCH %s ORDER BY %s RETURN TRUE AS ok',c.pattern,c.expr)
                    WHEN 'terminal' THEN format('MATCH %s RETURN TRUE AS %s ORDER BY %s',c.pattern,c.output_name,c.expr)
                END;
                q := prefix||child||' } RETURN m.v AS v';
                expected := ARRAY['GA04@1'];
                IF c.outer_names<>c.inner_name THEN
                    expected := array_append(expected,'GA04@'||(length(prefix)+strpos(child,'MATCH ')));
                END IF;
                IF site='terminal' THEN
                    pos := length(prefix)+strpos(child,c.expr);
                    expected := array_append(expected,'GQ14@'||pos);
                    -- These variable occurrences are nested in result arms.
                    -- Only the child projection's public alias is retained.
                    LOOP
                        pos := regexp_instr(q,'[mbx] IS NOT NULL',pos);
                        EXIT WHEN pos=0;
                        IF substr(q,pos,1)<>c.output_name THEN
                            expected := array_append(expected,'GA07@'||pos);
                        END IF;
                        pos := pos+1;
                    END LOOP;
                END IF;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                             ORDER BY character_position,feature_id)=expected,q;
                ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_optional_heading')
                             ORDER BY character_position,feature_id)=expected,q;
                ASSERT pg_temp.exists_match_heading('flag_optional_heading',q,'WHERE',c.outer_names,
                                                    c.inner_name,c.outer_names=c.inner_name),q;
                vals := CASE WHEN label='C20Many' AND c.pattern<>'(:C20Missing)'
                             THEN ARRAY[11,13] ELSE ARRAY[]::integer[] END;
                ASSERT ARRAY(SELECT (gql.unpack_numeric_scalar(v)).exact::integer
                             FROM gql.request(q) t(v gql.property_scalar) ORDER BY 1)=vals,q;
            END LOOP;
        END LOOP;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $where_exists_case_headings$;

ROLLBACK;

-- Static witnesses for the 228 optional IDs in the 2024 feature catalog.
-- A witness pins the first relevant character, not execution semantics.
-- Other features may occur in the same statement. The controls below
-- independently check that literal graph/table references are not parameters.
DO $flags$
DECLARE
    item record;
    actual text[];
    required text[];
    seen text[] := '{}';
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('G002@7', $q$MATCH DIFFERENT EDGES (a)-[:LOOP]->{0,64}(b) WHERE GRAPH_ID(a) = 2 RETURN GRAPH_ID(b)$q$),
        ('G003@7', $q$MATCH REPEATABLE ELEMENTS (a)-[]->(b) RETURN a, b$q$),
        ('G004@7 GA09@1', $q$MATCH p = (n) RETURN p$q$),
        ('G005@7 G016@7', $q$MATCH ANY 1 (a)-[:T]->(b) RETURN a$q$),
        ('G006@21', $q$MATCH ()-[]->(), () KEEP WALK RETURN 1 AS n$q$),
        ('G007@20 G036@15 G061@15', $q$MATCH (a)-[]->+(b) KEEP ANY 1 RETURN a$q$),
        ('G010@7', $q$MATCH WALK (a)-[e]-{1}(b) RETURN LABELS(e)$q$),
        ('G011@7', $q$MATCH TRAIL (n)-[]->{1}(n) RETURN GRAPH_ID(n)$q$),
        ('G012@11', $q$MATCH p = SIMPLE ()-[:SELF]-() RETURN PATH_LENGTH(p)$q$),
        ('G013@11', $q$MATCH p = ACYCLIC (a:`Start`) RETURN PATH_LENGTH(p)$q$),
        ('G014@15', $q$MATCH (SIMPLE PATH ()-[]->()) KEEP ALL TRAIL PATHS RETURN 1 AS n$q$),
        ('G015@7', $q$MATCH ALL (n) SET n.marker = 'ok' RETURN DISTINCT n.marker$q$),
        ('G017@7', $q$MATCH ALL SHORTEST (a)-[:A]->{1,3}(b) RETURN a$q$),
        ('G018@7', $q$MATCH ANY SHORTEST (a)-[:A]->{1,3}(b) RETURN a$q$),
        ('G019@7', $q$MATCH SHORTEST 2 (a)-[:A]->{1,3}(b) RETURN a$q$),
        ('G020@7', $q$MATCH SHORTEST 2 GROUPS (a)-[:A]->{1,3}(b) RETURN a$q$),
        ('G030@21', $q$MATCH (a)-[:A]->(b) |+| (a)-[:A]->(b) RETURN GRAPH_ID(b)$q$),
        ('G031@30', $q$MATCH (a:X)-[:A]->{1,2}(b:Y) |+| (a)-[:B]->(b) RETURN GRAPH_ID(b)$q$),
        ('G032@21', $q$MATCH (a)-[:A]->(b) | (a)-[:A]->(b) RETURN GRAPH_ID(b)$q$),
        ('G033@21', $q$MATCH (a)-[:A]->(b) | (a)-[:B]->()-[:B]->(b) SET b.mark = 99$q$),
        ('G035@24', $q$MATCH (p = (a)-[]->(b)){2} RETURN GRAPH_ID(a)$q$),
        ('G037@23', $q$MATCH (a:Person)-[e]->? (b:Person) RETURN COUNT(*) AS cnt GROUP BY ()$q$),
        ('G038@7 G048@8', $q$MATCH (part = ()) RETURN *$q$),
        ('G039@10 G081@13', $q$MATCH (a)<-/<KNOWS>/->(b) RETURN a AS a, b AS b$q$),
        ('G041@27', $q$MATCH (a)-[WHERE $keep]->(WHERE a.score > 1) RETURN a$q$),
        ('G043@9', $q$MATCH ()<-[:Link]->() RETURN COUNT(*) AS n GROUP BY ()$q$),
        ('G044@10', $q$MATCH (n)<-(m) WHERE n.age<-2 RETURN m$q$),
        ('G045@9', $q$MATCH ()<->() RETURN COUNT(*) AS n GROUP BY ()$q$),
        ('G046@17', $q$MATCH (a:Person)(b:Person) RETURN a AS a, b AS b$q$),
        ('G047@21', $q$RETURN EXISTS { ((a)<-[e]-((b))) } AS hit$q$),
        ('G049@8', $q$MATCH (ACYCLIC (walk:`Start`)) RETURN GRAPH_ID(walk)$q$),
        ('G050@38', $q$MATCH (n) RETURN EXISTS { MATCH ((n) WHERE n.age = 4) RETURN n } AS hit$q$),
        ('G051@49', $q$MATCH WALK p = (:`Start`)-[e]->{1}() (()-[]->() WHERE GRAPH_ID(e) = 7){1} RETURN PATH_LENGTH(p)$q$),
        ('G060@14', $q$MATCH ()-[]->{1,2}() RETURN 1 AS answer$q$),
        ('G074@10 G111@22', $q$MATCH (n:%) RETURN n IS LABELED % AS labeled$q$),
        ('G080@10 G082@12', $q$MATCH (a)-/-KNOWS/->(b) RETURN a AS a, b AS b$q$),
        ('G100@18', $q$MATCH (n) RETURN ELEMENT_ID(n) AS id$q$),
        ('G110@56 G112@74 G113@119 G114@143 G115@158 GF12@188 GF13@242 GQ19@24', $q$MATCH p = (a)-[e]->(b) YIELD a, e, b, p FILTER WHERE e IS DIRECTED AND a IS SOURCE OF e AND b IS DESTINATION OF e AND ALL_DIFFERENT(a, b) AND SAME(a, a) AND PROPERTY_EXISTS(a, id) RETURN CARDINALITY(p) AS c1, CARDINALITY(ELEMENTS(p)) AS c2, SIZE(NODES(p)) AS s1, SIZE(EDGES(p)) AS s2, CARDINALITY([1, 2, 3]) AS c3, SIZE(LIST[1, 2]) AS s3$q$),
        ('GA01@8', $q$RETURN INFINITY AS inf, -INFINITY AS ninf, NAN AS nan_val$q$),
        ('GA03@40', $q$MATCH (n) RETURN n.val AS p ORDER BY p NULLS FIRST LIMIT 1$q$),
        ('GA04@13', $q$RETURN {a:1}={b:2} AS v$q$),
        ('GA05@8 GV02@18', $q$RETURN CAST(1 AS INT8) AS v$q$),
        ('GA06@10 GV65@19 GV66@19', $q$RETURN 1 IS TYPED ANY AS v$q$),
        ('GA07@40 GQ16@40', $q$MATCH (n) RETURN n AS renamed ORDER BY n$q$),
        ('GA08@8', $q$RETURN GQLSTATUS AS status$q$),
        ('GB01@13', $q$RETURN 1 AS aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa$q$),
        ('GB02@15', $q$RETURN 1 AS x -- comment$q$),
        ('GB03@15', $q$RETURN 1 AS x // comment$q$),
        ('GC01@1 GC02@15', $q$CREATE SCHEMA IF NOT EXISTS /my_gql_schema DROP SCHEMA IF EXISTS /my_gql_schema$q$),
        ('GC03@17', $q$DROP GRAPH TYPE IF EXISTS TypeCatalog.ordinary$q$),
        ('GC04@1', $q$DROP GRAPH g$q$),
        ('GC05@12', $q$DROP GRAPH IF EXISTS nongraph$q$),
        ('GD01@1', $q$INSERT (:Tag)$q$),
        ('GD02@18', $q$MATCH (n:B) SET n:B RETURN LABELS(n)$q$),
        ('GD03@24', $q$USE g MATCH (n) DELETE VALUE { RETURN n }$q$),
        ('GD04@25', $q$MATCH (n:Person) DELETE (n)$q$),
        ('GE01@5 GE04@5 GE08@5', $q$USE $$g RETURN 1 AS x$q$),
        ('GE02@10 GE05@10 GQ10@1 GQ23@1', $q$FOR x IN $$t RETURN x AS x$q$),
        ('GE03@8', $q$RETURN LET a = 2, b = 3 IN a * b + 1 END AS x$q$),
        ('GE06@8', $q$RETURN PATH [1, 2, 3] AS p$q$),
        ('GE07@13', $q$RETURN TRUE XOR FALSE AS a, CASE WHEN TRUE XOR TRUE THEN 1 ELSE 0 END AS b$q$),
        ('GE09@44', $q$MATCH ()-[e]->{1}(n) INSERT (:Tally {hits: COUNT(e)}) RETURN n$q$),
        ('GF01@8 GF02@22 GF03@35', $q$RETURN SQRT(4) AS r, COT(1) AS c, LN(1) AS l$q$),
        ('GF04@22', $q$MATCH p = (n) RETURN ELEMENTS(p) AS items$q$),
        ('GF05@8', $q$RETURN BTRIM('abc', 'a') AS v$q$),
        ('GF06@13', $q$RETURN TRIM(BOTH 'a' FROM 'abba') AS v$q$),
        ('GF07@8', $q$RETURN BTRIM(X'004100',X'00') AS b$q$),
        ('GF10@99 GF11@29', $q$MATCH (a)-[e]->? (b) RETURN PERCENTILE_CONT(a.age, 0.5) AS pc, PERCENTILE_DISC(a.age, 0.5) AS pd, COLLECT_LIST(a.name) AS cl$q$),
        ('GF20@26 GQ14@26', $q$RETURN 1 AS one ORDER BY COUNT(*)$q$),
        ('GG01@16', $q$CREATE GRAPH g ANY$q$),
        ('GG02@1', $q$DROP GRAPH TYPE Bare$q$),
        ('GG03@26', $q$CREATE GRAPH no_elements {}$q$),
        ('GG04@23', $q$CREATE GRAPH rejected LIKE bad_source$q$),
        ('GG05@25', $q$CREATE GRAPH g_copy ANY AS COPY OF g$q$),
        ('GG20@33', $q$CREATE GRAPH limits { NODE TYPE N LABEL N { s VARCHAR(1), d DECIMAL(3,1) } }$q$),
        ('GG21@58 GG23@172 GG25@30 GG26@132', $q$CREATE GRAPH TYPE gt_full AS { NODE TYPE Person (:Person => :Human { id :: INT64, name :: STRING }), NODE TYPE Company (:Company { id :: INT64 NOT NULL }), NODE TYPE Tag (=> :Tagged), (:Person)-[:REL]->(:Company), (:Company)-[:REL]->(:Person) }$q$),
        ('GG22@27', $q$CREATE GRAPH TYPE Bare { (:A) }$q$),
        ('GG24@100', $q$CREATE GRAPH mutation_replace_typed { (:Person {tenant STRING NOT NULL, score INTEGER NOT NULL}), (:Person)-[:LINK]->(:Person) }$q$),
        ('GH01@76', $q$CREATE GRAPH g_copy ANY AS COPY OF g_src CREATE GRAPH g_ext ANY AS COPY OF EXTERNAL '/ext/g'$q$),
        ('GH02@10', $q$INSERT ()~[:E]~()$q$),
        ('GL01@8 GL02@19 GL03@30', $q$RETURN 0x10 AS h, 0o10 AS o, 0b10 AS b$q$),
        ('GL04@8', $q$RETURN 0.1 AS x$q$),
        ('GL05@8 GL06@31', $q$RETURN 123m AS a, 1.25M AS b, 1.5e2m AS c, 2E-1M AS d$q$),
        ('GL07@8 GL08@28 GL09@8 GL10@19', $q$RETURN 1.5f AS a, 2D AS b, 1.5e2F AS c, 2E-1d AS d$q$),
        ('GL11@8', $q$RETURN @'example' AS txt$q$),
        ('GL12@8 GV41@8', $q$RETURN INTERVAL '2' DAY AS dur$q$),
        ('GP01@1 GP02@6', $q$CALL { RETURN 7 AS x } RETURN x$q$),
        ('GP03@6', $q$CALL (a) { RETURN 1 AS x } YIELD x AS y RETURN y AS y$q$),
        ('GP04@1', $q$CALL my_proc(1) RETURN 1 AS v$q$),
        ('GP05@226 GP06@236 GP07@249 GP08@274 GP09@319 GP10@284 GP11@321 GP12@331 GP13@356 GP16@211 GP17@226', $q$CALL { RETURN 1 AS x } RETURN x AS x UNION ALL CALL (a) { RETURN 1 AS x } YIELD x AS y RETURN y AS y UNION ALL CALL my_proc(TABLE { RETURN 1 AS a }, GRAPH CURRENT_GRAPH) YIELD out_col RETURN 1 AS v UNION ALL { AT HOME_SCHEMA VALUE x = 10 VALUE y = VALUE { RETURN 20 AS v } TABLE t = TABLE { RETURN 1 AS c } TABLE t2 = t GRAPH g = CURRENT_GRAPH GRAPH g2 = GRAPH { RETURN 1 AS d } RETURN x AS x } UNION ALL { CREATE GRAPH g_tmp ANY NEXT RETURN 1 AS v }$q$),
        ('GP14@14 GP15@39', $q$CALL my_proc(TABLE { RETURN 1 AS a }, GRAPH CURRENT_GRAPH) YIELD out_col RETURN 1 AS v$q$),
        ('GP18@20', $q$RETURN 1 AS v NEXT CREATE GRAPH scratch ANY$q$),
        ('GQ01@19', $q$RETURN EXISTS { { SELECT n FROM { SELECT 1 AS n } } } AS hit$q$),
        ('GQ02@16', $q$RETURN 10 AS x OTHERWISE RETURN 42 AS x$q$),
        ('GQ03@15', $q$RETURN 1 AS x UNION ALL RETURN 2 AS x$q$),
        ('GQ04@15', $q$RETURN 1 AS x EXCEPT DISTINCT RETURN 2 AS x$q$),
        ('GQ05@15', $q$RETURN 1 AS x EXCEPT ALL RETURN 2 AS x$q$),
        ('GQ06@15', $q$RETURN 1 AS x INTERSECT DISTINCT RETURN 2 AS x$q$),
        ('GQ07@15', $q$RETURN 1 AS x INTERSECT ALL RETURN 2 AS x$q$),
        ('GQ08@1', $q$FILTER TRUE RETURN TRUE AS hit$q$),
        ('GQ09@1', $q$LET item = TRUE RETURN item AS hit$q$),
        ('GQ11@49', $q$FOR r IN TABLE { RETURN 10 AS a, 20 AS b } WITH ORDINALITY ord RETURN r.a AS a, r.b AS b, ord$q$),
        ('GQ12@22', $q$RETURN COUNT(*) AS n OFFSET 1$q$),
        ('GQ13@15', $q$RETURN 1 AS x LIMIT 1$q$),
        ('GQ15@15', $q$RETURN 1 AS x GROUP BY x$q$),
        ('GQ17@32', $q$MATCH (a)-[e]->{1,2}(b) RETURN SUM(e.age) AS s$q$),
        ('GQ18@8', $q$RETURN VALUE { RETURN 42 AS v } AS ans$q$),
        ('GQ20@15', $q$RETURN 1 AS x NEXT YIELD x RETURN x$q$),
        ('GQ21@1', $q$OPTIONAL { MATCH (n) } RETURN TRUE AS v$q$),
        ('GQ22@17', $q$RETURN EXISTS { MATCH (a) MATCH (a)-[]->(b) } AS ok$q$),
        ('GQ24@125', $q$LET x = 1 LET y = x + 2 FOR z IN [10, 20] WITH ORDINALITY ord RETURN y + z + ord AS v UNION ALL FOR item IN ['a', 'b'] WITH OFFSET off RETURN off AS v$q$),
        ('GS01@1 GS12@24', $q$SESSION SET GRAPH $g = CURRENT_GRAPH$q$),
        ('GS02@1 GS13@25', $q$SESSION SET TABLE $t2 = $other_t$q$),
        ('GS03@1 GS14@24', $q$SESSION SET VALUE $v = 42$q$),
        ('GS04@1', $q$SESSION RESET$q$),
        ('GS05@1', $q$SESSION RESET SCHEMA$q$),
        ('GS06@1', $q$SESSION RESET PROPERTY GRAPH$q$),
        ('GS07@1', $q$SESSION RESET TIME ZONE$q$),
        ('GS08@1', $q$SESSION RESET ALL PARAMETERS$q$),
        ('GS10@32', $q$SESSION SET BINDING TABLE $t = TABLE { RETURN 1 AS a }$q$),
        ('GS11@24', $q$SESSION SET VALUE $v = VALUE { RETURN 1 AS x }$q$),
        ('GS15@1', $q$SESSION SET TIME ZONE '+09:00'$q$),
        ('GS16@1', $q$SESSION RESET PARAMETER $v$q$),
        ('GT01@1', $q$COMMIT$q$),
        ('GT02@19', $q$START TRANSACTION READ ONLY$q$),
        ('GT03@37', $q$USE g1 MATCH (n) RETURN n AS n NEXT USE g2 MATCH (m) RETURN m AS m$q$),
        ('GV01@18', $q$RETURN CAST(1 AS UINT8) AS v$q$),
        ('GV03@18', $q$RETURN CAST(1 AS UINT16) AS v$q$),
        ('GV04@18', $q$RETURN CAST(1 AS INT16) AS v$q$),
        ('GV05@18', $q$RETURN CAST(1 AS USMALLINT) AS v$q$),
        ('GV06@18', $q$RETURN CAST(1 AS UINT32) AS v$q$),
        ('GV07@18', $q$RETURN CAST(1 AS INT32) AS v$q$),
        ('GV08@18', $q$RETURN CAST(1 AS UINT) AS v$q$),
        ('GV09@18', $q$RETURN CAST(1 AS INT(9)) AS v$q$),
        ('GV10@18', $q$RETURN CAST(1 AS UBIGINT) AS v$q$),
        ('GV11@18', $q$RETURN CAST(1 AS UINT64) AS v$q$),
        ('GV12@18', $q$RETURN CAST(1 AS INT64) AS v$q$),
        ('GV13@18', $q$RETURN CAST(1 AS UINT128) AS v$q$),
        ('GV14@18', $q$RETURN CAST(1 AS INT128) AS v$q$),
        ('GV15@18', $q$RETURN CAST(1 AS UINT256) AS v$q$),
        ('GV16@18', $q$RETURN CAST(1 AS INT256) AS v$q$),
        ('GV17@18', $q$RETURN CAST(1 AS DECIMAL(3,1)) AS v$q$),
        ('GV18@18', $q$RETURN CAST(1 AS SMALLINT) AS v$q$),
        ('GV19@18', $q$RETURN CAST(1 AS BIGINT) AS v$q$),
        ('GV20@18', $q$RETURN CAST(1 AS FLOAT16) AS v$q$),
        ('GV21@18', $q$RETURN CAST(1 AS FLOAT32) AS v$q$),
        ('GV22@18', $q$RETURN CAST(1 AS FLOAT(32)) AS v$q$),
        ('GV23@18', $q$RETURN CAST(1 AS REAL) AS v$q$),
        ('GV24@18', $q$RETURN CAST(1 AS FLOAT64) AS v$q$),
        ('GV25@18', $q$RETURN CAST(1 AS FLOAT128) AS v$q$),
        ('GV26@18', $q$RETURN CAST(1 AS FLOAT256) AS v$q$),
        ('GV30@18', $q$RETURN CAST(1 AS STRING(1,2)) AS v$q$),
        ('GV31@18', $q$RETURN CAST(1 AS VARCHAR(2)) AS v$q$),
        ('GV32@18', $q$RETURN CAST(1 AS CHAR(2)) AS v$q$),
        ('GV35@18 GV38@18', $q$RETURN CAST(1 AS BINARY(2)) AS v$q$),
        ('GV36@18 GV37@18', $q$RETURN CAST(1 AS BYTES(1,4)) AS v$q$),
        ('GV39@8 GV40@32', $q$RETURN DATE '2026-04-12' AS d, TIMESTAMP '2026-04-12T10:20:30+09:00' AS t, DURATION 'P1D' AS p$q$),
        ('GV45@8', $q$RETURN RECORD { a: 1 } AS rec$q$),
        ('GV46@19 GV48@32', $q$RETURN 1 IS TYPED RECORD {a :: RECORD {b :: INT}} AS v$q$),
        ('GV47@19', $q$RETURN 1 IS TYPED ANY RECORD AS v$q$),
        ('GV50@8', $q$RETURN [1,2] AS items$q$),
        ('GV55@19', $q$RETURN 1 IS TYPED PATH AS v$q$),
        ('GV60@19', $q$RETURN 1 IS TYPED GRAPH AS v$q$),
        ('GV61@19', $q$RETURN 1 IS TYPED TABLE AS v$q$),
        ('GV67@19', $q$RETURN 1 IS TYPED ANY<INT | STRING> AS v$q$),
        ('GV68@19', $q$RETURN 1 IS TYPED PROPERTY VALUE AS v$q$),
        ('GV70@19 GV71@19', $q$RETURN 1 IS TYPED NULL AS v$q$),
        ('GV72@19', $q$RETURN 1 IS TYPED NOTHING AS v$q$),
        ('GV90@23', $q$RETURN 1 IS TYPED INT NOT NULL AS v$q$)
    ) AS cases(expected, statement) LOOP
        SELECT array_agg(feature_id || '@' || character_position)
            INTO actual FROM gql.flag(item.statement);
        required := string_to_array(item.expected, ' ');
        ASSERT actual @> required,
            format('missing %s in %s, got %s', required, item.statement, actual);
        seen := seen || required;
    END LOOP;
    ASSERT cardinality(seen) = 228 AND
        (SELECT count(DISTINCT split_part(code, '@', 1)) = 228 FROM unnest(seen) AS t(code));
    -- §7.2 SR 2 and CR 2, 6 (Cor. 1). Check complete flag sets
    -- independently of the one witness per feature above.
    FOR item IN SELECT * FROM (VALUES
        ('SESSION RESET', ARRAY['GS04@1']),
        ('SESSION RESET CHARACTERISTICS', ARRAY['GS04@1']),
        ('SESSION RESET ALL CHARACTERISTICS', ARRAY['GS04@1']),
        ('SESSION RESET ALL PARAMETERS', ARRAY['GS04@1','GS08@1']),
        ('SESSION RESET PARAMETERS', ARRAY['GS04@1','GS08@1']),
        ('SESSION RESET PARAMETER $v', ARRAY['GS16@1']),
        ('SESSION RESET $v', ARRAY['GS16@1']),
        ('FOR r IN TABLE { RETURN 10 AS a, 20 AS b } WITH ORDINALITY ord RETURN r.a AS a, r.b AS b, ord',
         ARRAY['GQ23@1','GQ11@49']),
        ('/* 時 */ SESSION RESET PARAMETERS SESSION RESET ALL PARAMETERS',
         ARRAY['GS04@9','GS08@9','GS04@34','GS08@34'])
    ) AS cases(statement, expected) LOOP
        SELECT array_agg(feature_id || '@' || character_position ORDER BY character_position, feature_id)
            INTO actual FROM gql.flag(item.statement);
        ASSERT actual = item.expected, format('%s -> %s', item.statement, actual);
    END LOOP;
    -- §§14.5 and 19.4. CALL is in an explicit query, including
    -- OPTIONAL CALL, and does not activate the MATCH shorthand flag.
    FOR item IN SELECT * FROM (VALUES
        ('RETURN EXISTS { CALL { RETURN 1 AS item } RETURN item } AS v', ARRAY['GP01@17','GP02@22']),
        ('RETURN EXISTS { CALL () { RETURN 1 AS item } RETURN item } AS v', ARRAY['GP01@17','GP03@22']),
        ('RETURN EXISTS { OPTIONAL CALL { RETURN 1 AS item } RETURN item } AS v', ARRAY['GP01@26','GP02@31']),
        ('RETURN EXISTS { CALL my_proc(1) RETURN TRUE AS item } AS v', ARRAY['GP04@17'])
    ) AS cases(statement, expected) LOOP
        SELECT array_agg(feature_id || '@' || character_position ORDER BY character_position, feature_id)
            INTO actual FROM gql.flag(item.statement);
        ASSERT actual IS NOT DISTINCT FROM item.expected,format('%s -> %s',item.statement,actual);
    END LOOP;
    -- §18.9, Cor. 1. A length bound belongs to the type, not a list value.
    FOR item IN SELECT * FROM (VALUES
        ('LIST<INT>[8]', ARRAY['GA06@10','GV50@19','GV51@28']),
        ('ARRAY<INT>', ARRAY['GA06@10','GV50@19']),
        ('INT LIST[8]', ARRAY['GA06@10','GV50@23','GV51@27']),
        ('INT ARRAY', ARRAY['GA06@10','GV50@23']),
        ('LIST[8]', ARRAY['GA06@10','GV50@19','GV51@23','GV65@19','GV66@19']),
        ('LIST<LIST<INT>[4]>[8]', ARRAY['GA06@10','GV50@19','GV50@24','GV51@33','GV51@37'])
    ) AS cases(type_name, expected) LOOP
        SELECT array_agg(feature_id || '@' || character_position ORDER BY feature_id, character_position)
            INTO actual FROM gql.flag('RETURN 1 IS TYPED ' || item.type_name || ' AS z');
        ASSERT actual = item.expected, format('%s -> %s', item.type_name, actual);
    END LOOP;
    ASSERT (SELECT array_agg(feature_id) = ARRAY['GV50'] FROM gql.flag('RETURN [1,2] AS z'));
    -- §14.2. Check the entire flag set for each operator, also in a nested
    -- scope. ALL implies the corresponding DISTINCT feature for EXCEPT
    -- and INTERSECT. UNION has one feature regardless of the quantifier.
    FOR item IN SELECT * FROM (VALUES
        ('OTHERWISE', ARRAY['GQ02']),
        ('UNION', ARRAY['GQ03']),
        ('UNION DISTINCT', ARRAY['GQ03']),
        ('UNION ALL', ARRAY['GQ03']),
        ('EXCEPT', ARRAY['GQ04']),
        ('EXCEPT DISTINCT', ARRAY['GQ04']),
        ('EXCEPT ALL', ARRAY['GQ04','GQ05']),
        ('INTERSECT', ARRAY['GQ06']),
        ('INTERSECT DISTINCT', ARRAY['GQ06']),
        ('INTERSECT ALL', ARRAY['GQ06','GQ07']),
        ('UNION MAX', ARRAY['PGGQL_UNION_MAX'])
    ) AS operators(op, ids) LOOP
        SELECT array_agg(feature_id ORDER BY feature_id) INTO actual
        FROM gql.flag('RETURN 1 AS x ' || item.op || ' RETURN 2 AS x');
        ASSERT actual = item.ids, item.op;
        SELECT array_agg(feature_id ORDER BY feature_id) INTO actual
        FROM gql.flag('CALL { RETURN 1 AS x ' || item.op || ' RETURN 2 AS x } RETURN x')
        WHERE character_position = 22;
        ASSERT actual = item.ids, item.op;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN 1 AS x UNION RETURN 2 AS x UNION DISTINCT RETURN 3 AS x')
                       WHERE feature_id <> 'GQ03');
    ASSERT (SELECT character_position = 35 FROM gql.flag(
        'RETURN 1 AS x UNION RETURN 2 AS x UNION ALL RETURN 3 AS x')
        WHERE feature_id = 'PGGQL_MIXED_QUERY_CONJUNCTIONS');
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN 1 AS v'));
    ASSERT (SELECT array_agg(feature_id) = ARRAY['GE01'] FROM gql.flag('RETURN CURRENT_GRAPH AS g'));
    ASSERT (SELECT array_agg(feature_id) = ARRAY['GE01'] FROM gql.flag('RETURN GRAPH ga AS g'));
    ASSERT (SELECT array_agg(feature_id) = ARRAY['GE02'] FROM gql.flag('RETURN TABLE { RETURN 1 AS x } AS t'));
    ASSERT (SELECT array_agg(feature_id ORDER BY feature_id) = ARRAY['GE01','GE04']
            FROM gql.flag('RETURN GRAPH $g AS g'));
    ASSERT (SELECT array_agg(feature_id ORDER BY feature_id) = ARRAY['GE02','GE05']
            FROM gql.flag('RETURN TABLE $t AS t'));
    -- Cor. 1:2026 §7. A graph parameter definition does not set the session graph.
    ASSERT (SELECT array_agg(feature_id) = ARRAY['GS09'] AND min(character_position) = 1
            FROM gql.flag('SESSION SET SCHEMA /'));
    ASSERT (SELECT array_agg(feature_id) = ARRAY['GS17'] AND min(character_position) = 9
            FROM gql.flag('/* 前 */ SESSION SET PROPERTY GRAPH ga'));
    ASSERT (SELECT array_agg(feature_id ORDER BY feature_id) = ARRAY['GS01','GS12']
            FROM gql.flag('SESSION SET GRAPH $g = ga'));
    ASSERT (SELECT array_agg(feature_id) = ARRAY['GS18'] AND min(character_position) = 1
            FROM gql.flag('SESSION CLOSE'));
END $flags$;

-- §20.7 SR 5, §22.18 SR 2 and 9. Check the declared result even when a
-- branch can never be reached. CASE operand types and NULLIF's second
-- argument are not result types. A graph-free call cannot establish IV011;
-- named root MATCH below separately requires the heading extension.
-- §4.6.2 D5. End the transaction outside each exception block before the next procedure.
DO $case_type_flags$
DECLARE
    item record;
    q text;
    flags text[];
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ($q$RETURN CASE WHEN TRUE THEN 1 ELSE 'text' END AS v$q$, 8, '1'::jsonb),
        ($q$RETURN CASE WHEN FALSE THEN 1 ELSE 'text' END AS v$q$, 8, '"text"'::jsonb),
        ($q$RETURN CASE 0 WHEN 0 THEN 'text' WHEN 1 THEN FALSE END AS v$q$, 8, '"text"'::jsonb),
        ($q$RETURN CASE WHEN TRUE THEN -2 ELSE 'text' END AS v$q$, 8, '-2'::jsonb),
        ($q$RETURN CASE WHEN TRUE THEN (1) ELSE 'text' END AS v$q$, 8, '1'::jsonb),
        ($q$RETURN CASE WHEN TRUE THEN 1+1 ELSE UPPER('x') END AS v$q$, 8, '2'::jsonb),
        ($q$RETURN CASE WHEN TRUE THEN LOWER('X') ELSE 2*3 END AS v$q$, 8, '"x"'::jsonb),
        ($q$RETURN COALESCE(1+1, NOT TRUE) AS v$q$, 8, '2'::jsonb),
        ($q$/* 前 */ RETURN CASE WHEN TRUE THEN 'text' WHEN FALSE THEN 1 ELSE NULL END AS v$q$,
            16, '"text"'::jsonb),
        ($q$RETURN COALESCE(NULL, 1, 'text') AS v$q$, 8, '1'::jsonb),
        ($q$RETURN COALESCE(NULL, 'text', 1) AS v$q$, 8, '"text"'::jsonb),
        ($q$RETURN CASE WHEN TRUE THEN 0 ELSE COALESCE(1, 'text') END AS v$q$, 35, '0'::jsonb)
    ) AS probes(statement, position, expected) LOOP
        SELECT array_agg(feature_id || '@' || character_position ORDER BY feature_id, character_position)
            INTO flags FROM gql.flag(item.statement);
        ASSERT flags IS NOT DISTINCT FROM ARRAY['GV65@' || item.position, 'GV67@' || item.position],
            format('%s -> %s', item.statement, flags);
        ASSERT (SELECT v FROM gql.request(item.statement) AS t(v jsonb)) IS NOT DISTINCT FROM item.expected,
            item.statement;
    END LOOP;
    FOREACH q IN ARRAY ARRAY[
        'RETURN CASE WHEN TRUE THEN 1 ELSE 2e0 END AS v',
        'RETURN CASE WHEN TRUE THEN 1+1 ELSE 2e0*1 END AS v',
        'RETURN CASE WHEN TRUE THEN NULL ELSE 1+1 END AS v',
        'RETURN CASE WHEN TRUE THEN (NULL+1) ELSE 2 END AS v',
        'RETURN CASE WHEN FALSE THEN 1 END AS v',
        'RETURN CASE WHEN TRUE THEN NULL ELSE 1 END AS v',
        'RETURN CASE WHEN TRUE THEN 1 ELSE NULL END AS v',
        'RETURN COALESCE(NULL, 1, 2e0) AS v',
        'RETURN NULLIF(1, 2) AS v'
    ] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)), q;
    END LOOP;
    -- Extension controls, not minimum-conformance witnesses: {} joins
    -- the implicit {n} heading. Keep the absence of GV65/GV67 observable.
    FOREACH q IN ARRAY ARRAY[
        'MATCH (n:N) RETURN CASE WHEN n.b THEN n.i ELSE n.s END AS v',
        'MATCH (n:N) RETURN CASE WHEN n.b THEN 1 WHEN FALSE THEN n.i ELSE ''text'' END AS v',
        'MATCH (n:N) RETURN COALESCE(n.i, n.s) AS v',
        'MATCH (n:N) RETURN CASE WHEN n.b THEN n.i+1 ELSE UPPER(n.s) END AS v',
        'MATCH (n:N) RETURN COALESCE(n.i+1, UPPER(''str'')) AS v'
    ] LOOP
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
    END LOOP;
    -- The flagger inlines LET, without applying its declared conversion.
    -- A reference to a LET result needs its own declared-type analysis.
    FOREACH q IN ARRAY ARRAY[
        'LET x TYPED FLOAT = 1 RETURN CASE WHEN TRUE THEN x ELSE TRUE END AS v',
        'LET x TYPED FLOAT = -1 RETURN CASE WHEN TRUE THEN (x) ELSE TRUE END AS v',
        'LET x TYPED FLOAT = 1 RETURN CASE WHEN TRUE THEN +x ELSE TRUE END AS v',
        'LET x TYPED FLOAT = 1 RETURN CASE WHEN TRUE THEN x+1 ELSE TRUE END AS v'
    ] LOOP
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id IN ('GV65','GV67')), q;
    END LOOP;
    q := 'RETURN CASE '||repeat('WHEN FALSE THEN 1+1 ',1050)||$q$ELSE UPPER('last') END AS v$q$;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY feature_id) =
           ARRAY['GV65@8','GV67@8'];
    ASSERT (SELECT v = '"LAST"'::jsonb FROM gql.request(q) t(v jsonb));
    q := 'RETURN CASE 1 '||repeat('WHEN 2 THEN 1+1 ',1050)||$q$ELSE UPPER('last') END AS v$q$;
    ASSERT (SELECT v = '"LAST"'::jsonb FROM gql.request(q) t(v jsonb));

    -- A skipped arm participates in the static type, but does not run.
    q := 'RETURN CASE WHEN TRUE THEN 1+1 WHEN TRUE THEN 1/0 '||
         repeat('WHEN FALSE THEN 1/0 ',1050)||
         $q$ELSE UPPER('last') END AS v$q$;
    ASSERT (SELECT v = '2'::jsonb FROM gql.request(q) t(v jsonb));
    q := replace(q, 'WHEN TRUE THEN 1+1', 'WHEN TRUE THEN 1/0');
    BEGIN
        PERFORM FROM gql.request(q) t(v jsonb);
        RAISE EXCEPTION 'expected division by zero in the selected CASE arm';
    EXCEPTION WHEN division_by_zero THEN
        NULL;
    END;
    ROLLBACK;
    q := 'RETURN CASE WHEN TRUE THEN 1+1 '||repeat('WHEN FALSE THEN 0.00 ',1050)||
         $q$ELSE UPPER('last') END AS v$q$;
    ASSERT (SELECT v::text = '2.00' FROM gql.request(q) t(v jsonb));

    -- Keep the selected type tag and bytes when the alternatives need a frame.
    q := 'RETURN CASE '||repeat('WHEN FALSE THEN 1+1 ',1050)||
         $q$ELSE UPPER('a\u0000b') END AS v$q$;
    ASSERT (SELECT gql.property_scalar_send(v) =
                   gql.property_scalar_send(gql.pack_property_scalar(decode('410042','hex')))
            FROM gql.request(q) t(v gql.property_scalar));
    q := replace(q, 'RETURN CASE ', 'RETURN CASE WHEN TRUE THEN -0e0 ');
    ASSERT (SELECT gql.property_scalar_send(v) =
                   gql.property_scalar_send(gql.pack_property_scalar('-0'::float8))
            FROM gql.request(q) t(v gql.property_scalar));
    q := replace(q, 'WHEN TRUE THEN -0e0 ', 'WHEN TRUE THEN 1+1 WHEN FALSE THEN 0e0 ');
    ASSERT (SELECT gql.property_scalar_send(v) =
                   gql.property_scalar_send(gql.pack_property_scalar(2::float8))
            FROM gql.request(q) t(v gql.property_scalar));
    q := 'RETURN CASE '||repeat('WHEN FALSE THEN 1+1 ',1050)||'ELSE 2+3 END AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)),q;
    ASSERT (SELECT v=5 FROM gql.request(q) t(v numeric));
    ASSERT (SELECT v = 2e0 FROM gql.request('RETURN CASE WHEN FALSE THEN 1 ELSE 2e0 END AS v')
            AS t(v double precision));
    ASSERT (SELECT v IS NULL FROM gql.request('RETURN CASE WHEN TRUE THEN NULL ELSE 1 END AS v')
            AS t(v numeric));
    ASSERT (SELECT v = 1e0 FROM gql.request('RETURN COALESCE(NULL, 1, 2e0) AS v')
            AS t(v double precision));
END $case_type_flags$;

-- §§20.7 SR 5, 22.18 SR 2 and 22.19 SR 4. A fixed character
-- or length function can distinguish the result arms of a choice.
BEGIN;
DO $computed_choice_type_flags$
DECLARE
    item record;
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH choice_flags ANY');
    FOR item IN SELECT * FROM (VALUES
        ($q$RETURN CASE WHEN TRUE THEN TRUE ELSE LEFT('abc',1) END AS v$q$, 'true'::jsonb),
        ($q$RETURN CASE WHEN FALSE THEN FALSE ELSE RIGHT('abc',1) END AS v$q$, '"c"'::jsonb),
        ($q$RETURN CASE WHEN FALSE THEN TRUE ELSE 'a' || 'b' END AS v$q$, '"ab"'::jsonb),
        ($q$RETURN CASE WHEN FALSE THEN TRUE ELSE CHAR_LENGTH('é') END AS v$q$, '1'::jsonb),
        ($q$RETURN CASE 0 WHEN 0 THEN RIGHT('abc',2) ELSE 1 END AS v$q$, '"bc"'::jsonb),
        ($q$RETURN COALESCE(LEFT('abc',2),FALSE) AS v$q$, '"ab"'::jsonb),
        ($q$RETURN COALESCE('a' || 'b',FALSE) AS v$q$, '"ab"'::jsonb),
        ($q$RETURN COALESCE(CHAR_LENGTH('abc'),FALSE) AS v$q$, '3'::jsonb),
        ($q$RETURN CASE WHEN FALSE THEN TRUE ELSE CHAR_LENGTH(UPPER('é')) END AS v$q$, '1'::jsonb),
        ($q$RETURN CASE WHEN FALSE THEN TRUE ELSE LEFT(UPPER('abc'),1) END AS v$q$, '"A"'::jsonb),
        ($q$RETURN CASE WHEN FALSE THEN TRUE ELSE (UPPER('a') || 'b') END AS v$q$, '"Ab"'::jsonb),
        ($q$RETURN CASE WHEN FALSE THEN TRUE ELSE UPPER(LEFT('abc',1)) END AS v$q$, '"A"'::jsonb),
        ($q$RETURN CASE WHEN FALSE THEN TRUE ELSE ('a' || 'b' || 'c') END AS v$q$, '"abc"'::jsonb),
        ($q$RETURN CASE 0 WHEN 0 THEN RIGHT(LOWER('ABC'),1) ELSE 1 END AS v$q$, '"c"'::jsonb),
        ($q$RETURN COALESCE(UPPER(LEFT('abc',1)),FALSE) AS v$q$, '"A"'::jsonb)
    ) AS cases(statement,expected) LOOP
        ASSERT ARRAY(SELECT feature_id || '@' || character_position
                     FROM gql.flag(item.statement) ORDER BY feature_id)=ARRAY['GV65@8','GV67@8'],item.statement;
        ASSERT ARRAY(SELECT feature_id || '@' || character_position
                     FROM gql.flag(item.statement,'choice_flags') ORDER BY feature_id)
               =ARRAY['GV65@8','GV67@8'],item.statement;
        ASSERT (SELECT v IS NOT DISTINCT FROM item.expected FROM gql.request(item.statement) t(v jsonb)),
            item.statement;
    END LOOP;
    q := 'RETURN COALESCE(LEFT(''abc'',1),''z'') AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'choice_flags')),q;
    ASSERT (SELECT v='a' FROM gql.request(q) t(v text)),q;
    q := 'RETURN CASE WHEN TRUE THEN CHAR_LENGTH(''éx'') ELSE 3 END AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'choice_flags')),q;
    ASSERT (SELECT v=2 FROM gql.request(q) t(v numeric)),q;
    q := 'RETURN CASE WHEN FALSE THEN RIGHT(''abc'',1) ELSE CAST(NULL AS STRING) END AS v';
    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=ARRAY['GA05'] AND
           ARRAY(SELECT feature_id FROM gql.flag(q,'choice_flags'))=ARRAY['GA05'],q;
    ASSERT (SELECT v IS NULL FROM gql.request(q) t(v text)),q;
    q := 'RETURN CASE WHEN FALSE THEN CHAR_LENGTH(''abc'') ELSE CAST(NULL AS INT) END AS v';
    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q))=ARRAY['GA05'] AND
           ARRAY(SELECT feature_id FROM gql.flag(q,'choice_flags'))=ARRAY['GA05'],q;
    ASSERT (SELECT v IS NULL FROM gql.request(q) t(v int4)),q;
    q := 'RETURN CASE WHEN FALSE THEN ''z'' ELSE UPPER(LEFT(''abc'',1)) END AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'choice_flags')),q;
    ASSERT (SELECT v='A' FROM gql.request(q) t(v text)),q;
    q := 'RETURN CASE WHEN FALSE THEN 4 ELSE CHAR_LENGTH(UPPER(''é'')) END AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q)) AND NOT EXISTS (SELECT FROM gql.flag(q,'choice_flags')),q;
    ASSERT (SELECT v=1 FROM gql.request(q) t(v numeric)),q;
    q := 'MATCH (n:Choice) RETURN CASE WHEN FALSE THEN TRUE ELSE UPPER(LEFT(n.word,1)) END AS v';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'choice_flags'))=ARRAY['GA04@1'],q;
END $computed_choice_type_flags$;

-- §20.7 SR 1 b-d, SR 5 and §22.18 SR 2. Only the first NULLIF
-- argument supplies a result. COALESCE combines each suffix before
-- its preceding argument, even behind a non-null or unresolved one.
DO $nested_choice_flags$
DECLARE
    sample record;
    q text;
    expected text[];
    pos int;
    src text;
    suffix text;
BEGIN
    FOR sample IN SELECT * FROM (VALUES
        ('COALESCE(NULLIF(1,1),1,TRUE)', '1'::jsonb),
        ('COALESCE(1,NULLIF(1,2),TRUE)', '1'::jsonb),
        ('COALESCE(CASE WHEN FALSE THEN 1 END,TRUE)', 'true'::jsonb),
        ('COALESCE(CASE 1 WHEN 1 THEN 1 ELSE 2 END,TRUE)', '1'::jsonb),
        ('COALESCE(COALESCE(NULL,1),TRUE)', '1'::jsonb),
        ('COALESCE((1 IS NULL),1)', 'false'::jsonb),
        ('COALESCE((1=2),1)', 'false'::jsonb),
        ('COALESCE((TRUE AND FALSE),1)', 'false'::jsonb),
        ('COALESCE((FALSE OR TRUE),1)', 'true'::jsonb),
        ('COALESCE((NOT (1=2)),1)', 'true'::jsonb),
        ('COALESCE(("a" IS NORMALIZED),1)', 'true'::jsonb),
        ('CASE WHEN TRUE THEN NULLIF(1,2) ELSE TRUE END', '1'::jsonb),
        ('CASE 1 WHEN 1 THEN FALSE ELSE COALESCE(NULL,1) END', 'false'::jsonb)
    ) AS probes(expr,result) LOOP
        q := '/* 前 */ RETURN '||sample.expr||' AS v';
        pos := length('/* 前 */ RETURN ')+1;
        expected := ARRAY['GV65@'||pos,'GV67@'||pos];
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY 1)=expected,q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'choice_flags') ORDER BY 1)=expected,q;
        ASSERT (SELECT v FROM gql.request(q) t(v jsonb)) IS NOT DISTINCT FROM sample.result,q;
    END LOOP;
    -- Report each written choice once. An already dynamic child
    -- supplies no evidence of a second static mismatch in the parent.
    FOR sample IN SELECT * FROM (VALUES
        ('RETURN COALESCE(NULLIF(1,1),COALESCE(1,TRUE)) AS v',ARRAY[29]),
        ('RETURN COALESCE(1,TRUE,COALESCE(1,TRUE)) AS v',ARRAY[24]),
        ('RETURN COALESCE(COALESCE(1,TRUE),1,TRUE) AS v',ARRAY[8,17]),
        ('RETURN CASE WHEN TRUE THEN 0 ELSE COALESCE(1,TRUE) END AS v',ARRAY[35]),
        ('RETURN COALESCE($p,1,NULL,TRUE) AS v',ARRAY[8]),
        ('RETURN COALESCE(1,TRUE,$p) AS v',ARRAY[]::int[]),
        ('RETURN COALESCE(1,$p,TRUE) AS v',ARRAY[]::int[]),
        ('RETURN COALESCE(NULLIF(1,1e0),2,3e0) AS v',ARRAY[]::int[]),
        ('RETURN CASE 1 WHEN 1 THEN TRUE ELSE COALESCE(UNKNOWN,FALSE) END AS v',ARRAY[]::int[])
    ) AS probes(stmt,positions) LOOP
        q := sample.stmt;
        expected := ARRAY(SELECT flag||'@'||p FROM unnest(sample.positions) p
                          CROSS JOIN unnest(ARRAY['GV65','GV67']) flag ORDER BY p,flag);
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position,feature_id)=expected,q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'choice_flags')
                     ORDER BY character_position,feature_id)=expected,q;
    END LOOP;
    -- Preserve independent diagnostics for the operands.
    FOR sample IN SELECT * FROM (VALUES
        ('RETURN COALESCE(1,ABS(1),TRUE) AS v',ARRAY['GV65@8','GV67@8','GF01@19'],'1'::jsonb),
        ('RETURN COALESCE((FALSE XOR TRUE),1) AS v',ARRAY['GV65@8','GV67@8','GE07@24'],'true'::jsonb),
        ('RETURN COALESCE((1 IS TYPED INT),1) AS v',ARRAY['GV65@8','GV67@8','GA06@20'],'true'::jsonb)
    ) AS probes(stmt,flags,result) LOOP
        q := sample.stmt;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                     ORDER BY character_position,feature_id)=sample.flags,q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'choice_flags')
                     ORDER BY character_position,feature_id)=sample.flags,q;
        ASSERT (SELECT v=sample.result FROM gql.request(q) t(v jsonb)),q;
    END LOOP;
    PERFORM gql.request('USE choice_flags INSERT (:Choice {x:7}),(:Choice)');
    FOREACH src IN ARRAY ARRAY['MATCH (n:Choice) RETURN ','MATCH (n:Absent) RETURN '] LOOP
        pos := length(src)+1;
        FOREACH suffix IN ARRAY ARRAY['1,TRUE','NULL,1,NULL,TRUE','1+1,UPPER("s")','1,1e0','1,n.x'] LOOP
            q := src||'COALESCE(n.x,'||suffix||') AS v';
            expected := ARRAY['GA04@1'];
            IF suffix NOT IN ('1,1e0','1,n.x') THEN
                expected := expected||ARRAY['GV65@'||pos,'GV67@'||pos];
            END IF;
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                         ORDER BY character_position,feature_id)=expected,q;
            -- Even a statically compatible suffix combines with IV011.
            expected := ARRAY['GA04@1','GV65@'||pos,'GV67@'||pos];
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'choice_flags')
                         ORDER BY character_position,feature_id)=expected,q;
            ASSERT (SELECT count(*)=CASE WHEN src LIKE '%:Absent%' THEN 0 ELSE 2 END
                    FROM gql.request('USE choice_flags '||q) t(v gql.property_scalar)),q;
        END LOOP;
    END LOOP;
END $nested_choice_flags$;

-- §20.7 SR 5, §20.21 SR 1-3, §20.24 and §22.18 SR 2. A numeric
-- expression and a Boolean require a union even if the numeric
-- expression is not selected or is represented by a compact program.
DO $operator_choice_flags$
DECLARE
    item record;
    q text;
    expr text;
    n int;
    expected text[];
    header constant text := '/* 和 */ RETURN ';
    pos constant int := length(header)+1;
BEGIN
    expected := ARRAY['GV65@'||pos,'GV67@'||pos];
    FOR item IN SELECT * FROM (VALUES
        ('1+2+3','6'::jsonb), ('1+(2*3)','7'::jsonb), ('(8-2)/3','2'::jsonb),
        ('-(-1)','1'::jsonb), ('+(2-1)','1'::jsonb), ('-(1+2)','-3'::jsonb),
        ('1e0+2*3','7'::jsonb), ('1+CHAR_LENGTH("é")','2'::jsonb),
        ('COALESCE(NULL,1)*3','3'::jsonb), ('2+NULLIF(3,4)','5'::jsonb),
        ('COALESCE(COALESCE(NULL,NULL),1)','1'::jsonb),
        ('COALESCE(CASE WHEN TRUE THEN (NULL) END,1)+1','2'::jsonb),
        ('CASE WHEN TRUE THEN CASE 1 WHEN 1 THEN (NULL) END ELSE 2 END','true'::jsonb),
        ('(CASE WHEN TRUE THEN 2 ELSE 1/0 END)+1','3'::jsonb),
        ('1+ -NULL','true'::jsonb), ('NULL+NULL+1','true'::jsonb),
        ('CHAR_LENGTH(NULL)+1','true'::jsonb), ('CHAR_LENGTH(TRIM(" ab "))','2'::jsonb),
        ('TRIM(" hi ")','"hi"'::jsonb), ('UPPER(TRIM(" ab "))','"AB"'::jsonb),
        ('LEFT("ab",1+0)','"a"'::jsonb), ('RIGHT("hé",COALESCE(1,2))','"é"'::jsonb),
        ('1'||repeat('*(1+0)',300)||repeat('+1',300),'301'::jsonb),
        ('1'||repeat('*NULL',300),'true'::jsonb),
        ('NULL'||repeat('+NULL',300)||'+1','true'::jsonb),
        ('"a"'||repeat('||UPPER("b")',300),to_jsonb('a'||repeat('B',300)))
    ) AS examples(operand,result) LOOP
        q := header||'COALESCE('||item.operand||',TRUE) AS v';
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY 1)=expected,q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'choice_flags') ORDER BY 1)=expected,q;
        ASSERT (SELECT v IS NOT DISTINCT FROM item.result FROM gql.request(q) t(v jsonb)),q;
    END LOOP;

    -- Cross the remaining term budget in all three syntactic forms.
    -- The same-family control must still expose a numeric column.
    FOREACH n IN ARRAY ARRAY[3,255,256,257,512] LOOP
        expr := '1'||repeat('+1',n-1);
        FOREACH q IN ARRAY ARRAY[
            header||'CASE WHEN TRUE THEN '||expr||' ELSE FALSE END AS v',
            header||'CASE 1 WHEN 1 THEN FALSE ELSE '||expr||' END AS v',
            header||'COALESCE('||expr||',FALSE) AS v'
        ] LOOP
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY 1)=expected,q;
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'choice_flags') ORDER BY 1)=expected,q;
            ASSERT (SELECT v=CASE WHEN position('CASE 1' in q)>0 THEN 'false'::jsonb ELSE to_jsonb(n) END
                    FROM gql.request(q) t(v jsonb)),q;
        END LOOP;
        q := header||'COALESCE('||expr||',0.00) AS v';
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=
               ARRAY['GL04@'||position('0.00' in q)],q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'choice_flags'))=
               ARRAY['GL04@'||position('0.00' in q)],q;
        ASSERT (SELECT v::text=n::text||'.00' FROM gql.request(q) t(v numeric)),q;
    END LOOP;

    -- Independent diagnostics and unresolved operands. No evaluation
    -- of an arithmetic operand is needed to determine its family.
    q := 'RETURN CASE WHEN TRUE THEN FALSE ELSE 1+1/0 END AS v';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY 1)=ARRAY['GV65@8','GV67@8'];
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'choice_flags') ORDER BY 1)=
           ARRAY['GV65@8','GV67@8'];
    ASSERT (SELECT NOT v::boolean FROM gql.request(q) t(v jsonb)),q;
    -- GA05 controls. A cast contributes the declared target family
    -- even when its value is NULL (§20.8 SR 5-6).
    FOR item IN SELECT * FROM (VALUES
        ('COALESCE(CAST(NULL AS INT),TRUE)', 'true'::jsonb),
        ('COALESCE(CAST(1 AS INTEGER)+2,TRUE)', '3'::jsonb),
        ('CASE WHEN TRUE THEN 1 ELSE CAST(NULL AS STRING) END', '1'::jsonb),
        ('CASE 1 WHEN 1 THEN CAST(NULL AS BOOL) ELSE 1 END', NULL::jsonb)
    ) AS casts(operand,result) LOOP
        q := header||item.operand||' AS v';
        expected := ARRAY['GA05@'||position('CAST(' in q),'GV65@'||pos,'GV67@'||pos];
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q) ORDER BY 1)=expected,q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'choice_flags') ORDER BY 1)=expected,q;
        ASSERT (SELECT v IS NOT DISTINCT FROM item.result FROM gql.request(q) t(v jsonb)),q;
    END LOOP;
    q := 'RETURN COALESCE(CAST(NULL AS INT),1e0) AS v';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA05@17'],q;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'choice_flags'))=ARRAY['GA05@17'],q;
    ASSERT (SELECT v=1 FROM gql.request(q) t(v double precision)),q;
    FOR item IN SELECT * FROM (VALUES
        ('RETURN COALESCE(TRIM(BOTH "a" FROM "abc"),TRUE) AS v',ARRAY['GF06@22','GV65@8','GV67@8']),
        ('RETURN COALESCE(BTRIM("abc","a"),TRUE) AS v',ARRAY['GF05@17','GV65@8','GV67@8']),
        ($q$RETURN COALESCE(DATETIME '2024-01-01T11:00:00+03:30' + DURATION 'PT1H',DATETIME '2024-01-01T11:00:00+03:30') AS v$q$,
         ARRAY['GV40@17','GV40@72','GV41@56'])
    ) AS controls(stmt,flags) LOOP
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(item.stmt) ORDER BY 1)=item.flags,item.stmt;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(item.stmt,'choice_flags') ORDER BY 1)
               =item.flags,item.stmt;
    END LOOP;
    FOREACH expr IN ARRAY ARRAY[
        'NULL+NULL','-NULL','1+$p+1','1'||repeat('+1',150)||'+$p'||repeat('+1',150),
        '1'||repeat('*1',300)||'*$p','LEFT("ab",$p)','TRIM($p)'
    ] LOOP
        q := header||'COALESCE('||expr||',FALSE) AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id IN ('GV65','GV67')),q;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'choice_flags') WHERE feature_id IN ('GV65','GV67')),q;
    END LOOP;
END $operator_choice_flags$;

-- §§20.7, 20.11 SR 3(b), 22.18 SR 2,7–9. IV011 alone and IV011
-- combined with STRING can normalize to the same final declaration.
DO $open_choice_flags$
DECLARE
    stmt text;
    src text;
    q text;
    x text;
    pos int;
    sample record;
    expected text[];
    observed text[];
BEGIN
    PERFORM gql.request('CREATE GRAPH choice_closed {(a:N {x STRING(12)}),(a)-[:R {x STRING(12)}]->(a)}');
    FOREACH src IN ARRAY ARRAY[
        '/* 蟻 */ MATCH (h:N) OPTIONAL MATCH (h)-[e:R]->(n:N) RETURN ',
        'MATCH (h:Absent) OPTIONAL MATCH (h)-[e:R]->(n:N) RETURN '
    ] LOOP
        pos := length(src)+1;
        FOREACH x IN ARRAY ARRAY['n.x','(n.x)','(n).x','e.x','(e.x)','(e).x'] LOOP
            FOR sample IN SELECT * FROM (VALUES
                ('@',0),('CASE WHEN @ IS NULL THEN 1 ELSE 0 END',0),
                ('NULLIF("a",@)',0),('NULLIF(@,"a")',1),
                ('COALESCE(@,@)',1),('COALESCE(NULL,@)',1),
                ('COALESCE(@,COALESCE(NULL,NULL))',1),
                ('COALESCE(@,CASE WHEN TRUE THEN (NULL) END)',1),
                ('COALESCE(@,COALESCE(NULL,$p))',1),
                ('COALESCE(@,COALESCE(COALESCE(NULL,$p),1))',1),
                ('COALESCE(@,COALESCE(COALESCE(NULL,NULL),1))',2),
                ('COALESCE(@,COALESCE(NULL,CAST(NULL AS INT32)))',2),
                ('COALESCE(@,COALESCE(NULL,UNKNOWN))',2),
                ('COALESCE(@,$p)',1),('COALESCE($p,@,1)',2),
                ('CASE WHEN FALSE THEN @ END',1),
                ('CASE 1 WHEN 1 THEN @ ELSE (NULL) END',1),
                ('COALESCE(@,"z")',2),('COALESCE(1,@)',2),
                ('CASE WHEN TRUE THEN 1 WHEN FALSE THEN @ ELSE NULL END',2),
                ('CASE 1 WHEN 1 THEN @ ELSE TRUE END',2),
                ('COALESCE(1,TRUE,@)',2),('COALESCE(@,CAST(NULL AS STRING))',2)
            ) AS f(body,n) LOOP
                stmt := replace(sample.body,'@',x);
                q := src||stmt||' AS v';
                expected := CASE sample.n WHEN 0 THEN ARRAY[]::text[] WHEN 1 THEN ARRAY['GV65@'||pos]
                    ELSE ARRAY['GV65@'||pos,'GV67@'||pos] END;
                observed := ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'choice_flags')
                                  WHERE feature_id IN ('GV65','GV67') ORDER BY feature_id);
                ASSERT observed=expected,format('%s expected %s got %s',q,expected,observed);
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q,'choice_closed') WHERE feature_id IN ('GV65','GV67')),q;
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id IN ('GV65','GV67')),q;
                ASSERT NOT EXISTS (SELECT FROM gql.flag(q,NULL::text) WHERE feature_id IN ('GV65','GV67')),q;
                ASSERT NOT EXISTS (SELECT FROM gql.flag('USE choice_closed '||q,'choice_flags')
                                   WHERE feature_id IN ('GV65','GV67')),q;
            END LOOP;
        END LOOP;
        -- The simple comparison and its WHEN operand share one position.
        q := src||'CASE NULL WHEN COALESCE(n.x,"z") THEN TRUE ELSE FALSE END AS v';
        pos := strpos(q,'COALESCE');
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'choice_flags') ORDER BY 1)
               =ARRAY['GA04@'||pos,'GV65@'||pos,'GV67@'||pos],q;
        q := src||'COALESCE(NULLIF(n.x,NULL),1) AS v';
        pos := strpos(q,'COALESCE');
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'choice_flags')
                     ORDER BY character_position,feature_id)
               =ARRAY['GV65@'||pos,'GV67@'||pos,'GV65@'||strpos(q,'NULLIF')],q;
    END LOOP;
END $open_choice_flags$;
ROLLBACK;

-- §5.3.7. Pin each public vendor ID independently of the implementation
-- table. A multibyte prefix distinguishes character positions from bytes.
DO $vendor_ids$
DECLARE
    probe record;
    stmt text;
    positions integer[];
    expected text[];
    actual text[];
BEGIN
    ASSERT current_setting('pg_gql.flag_vendor_ids') = 'off';
    FOR probe IN SELECT * FROM (VALUES
        ('V001', 'PGGQL_AGGREGATE_EXISTS_SHORTHAND', ARRAY[22],
            'RETURN COUNT(EXISTS { () }) AS hits'),
        ('V002', 'PGGQL_AGGREGATE_PROCEDURE_BODY', ARRAY[22],
            'RETURN COUNT(VALUE { RETURN 1 AS n }) AS v'),
        ('V003', 'PGGQL_ANONYMOUS_INLINE_WHERE', ARRAY[20,35],
            'MATCH (a)-[WHERE $keep]->(WHERE a.score > 1) RETURN a'),
        ('V004', 'PGGQL_COMPARISON_PREDICATE_OPERAND', ARRAY[16],
            'RETURN 1 IS NULL = FALSE AS hit'),
        ('V005', 'PGGQL_DELIMITED_NODE_TYPE_ALIAS', ARRAY[114,123],
            'CREATE GRAPH TYPE alias_type AS { NODE :A AS src, NODE :B AS dst, DIRECTED EDGE TYPE Link :E CONNECTING ("src" TO "dst") }'),
        ('V006', 'PGGQL_DELIMITED_VARIABLE', ARRAY[16,28],
            'MATCH ("元") RETURN "元"'),
        ('V007', 'PGGQL_ELEMENT_LABELS', ARRAY[26],
            'MATCH (n) RETURN LABELS(n) AS names'),
        ('V008', 'PGGQL_EMPTY_GRAPH_TYPE', ARRAY[41],
            'CREATE GRAPH TYPE empty_type AS {}'),
        ('V009', 'PGGQL_EMPTY_INSERT_PROPERTIES', ARRAY[26,46],
            'INSERT (a:Person {/*empty*/})-[:Link {}]->(b) RETURN a'),
        ('V010', 'PGGQL_GRAPH_ID', ARRAY[26],
            'MATCH (n) RETURN GRAPH_ID(n) AS id LIMIT 1'),
        ('V011', 'PGGQL_GROUP_ACCESSORS', ARRAY[36],
            'MATCH ()-[e]->{1}() RETURN GROUP_ELEMENTS(e) AS refs'),
        ('V012', 'PGGQL_GROUP_BY_EXPRESSION', ARRAY[66],
            'MATCH (n) RETURN n.age AS age, COUNT(*) AS hits GROUP BY n.age'),
        ('V013', 'PGGQL_GROUP_LEAF_AGGREGATE', ARRAY[73],
            'MATCH WALK (:Origin) ((a)-[e:LOOP]->{1}(b)){2} (:Origin) RETURN COUNT(e) AS per_leaf'),
        ('V014', 'PGGQL_GROUP_MEMBER_PREDICATE', ARRAY[37],
            'MATCH (n)-[e]->{1}(m) WHERE (e.rank + e.extra) = $mapped RETURN n'),
        ('V015', 'PGGQL_GROUP_MEMBER_PROJECTION', ARRAY[38],
            'MATCH (n)-[e]->{1}(m) RETURN e.rank AS ranks'),
        ('V016', 'PGGQL_GROUP_MEMBER_SORT_KEY', ARRAY[40],
            'MATCH (n)-[e]->{1}(m) ORDER BY e.rank DESC LIMIT 1 SET n.chosen = TRUE RETURN n'),
        ('V017', 'PGGQL_GROUP_MEMBER_WRITE_VALUE', ARRAY[46],
            'MATCH (n)-[e]->{1}(m) SET n.mapped = e.rank + 2 RETURN n'),
        ('V018', 'PGGQL_INSERT_PATH_NAME', ARRAY[16],
            'INSERT p = (a:Person)-[:Link]->(b) RETURN p'),
        ('V019', 'PGGQL_INTEGER_TYPE_ABBREVIATION', ARRAY[26],
            'RETURN CAST(1 AS SIGNED INT) = 1 AS ok'),
        ('V020', 'PGGQL_LEGACY_RETURN_GROUPING', ARRAY[19],
            'MATCH (n) RETURN COUNT(n) AS hits'),
        ('V021', 'PGGQL_MIXED_QUERY_CONJUNCTIONS', ARRAY[43],
            'RETURN 1 AS x UNION RETURN 2 AS x UNION ALL RETURN 3 AS x'),
        ('V022', 'PGGQL_MULTI_LABEL_UPDATE', ARRAY[24],
            'MATCH (n) SET n:Seen&Reviewed&Done FINISH'),
        ('V023', 'PGGQL_NESTED_AGGREGATE', ARRAY[44],
            'MATCH ()-[e:R]->{1,2}() RETURN SUM(COUNT(e)) AS n'),
        ('V024', 'PGGQL_NULL_TEST_EXPRESSION', ARRAY[22],
            'RETURN 1 + 2 IS NOT NULL AS ok'),
        ('V025', 'PGGQL_PATH_ACCESSORS', ARRAY[36],
            'MATCH p = ()-[]->() RETURN NODE_IDS(p) AS ids'),
        ('V026', 'PGGQL_PATH_PREFIX_BEFORE_VARIABLE', ARRAY[15],
            'MATCH ANY p = ()-[]->() RETURN p'),
        ('V027', 'PGGQL_PATH_SUFFIX_BEFORE_MODE', ARRAY[26],
            'MATCH SHORTEST 1 GROUPS TRAIL ()-[]->() RETURN COUNT(*) AS hits'),
        ('V028', 'PGGQL_SELECT_EMPTY_GROUPING', ARRAY[9],
            'SELECT COUNT(*) AS hits FROM { SELECT 1 AS x } GROUP BY ()'),
        ('V029', 'PGGQL_SELECT_GROUP_ALIAS', ARRAY[67],
            'SELECT n.k AS x, COUNT(*) AS c FROM gr MATCH (n) GROUP BY x'),
        ('V030', 'PGGQL_SELECT_GROUP_WITHOUT_AGGREGATE', ARRAY[9],
            'SELECT n FROM gr MATCH (n) GROUP BY n'),
        ('V031', 'PGGQL_SELECT_IMPLICIT_GROUPING', ARRAY[9],
            'SELECT x, COUNT(*) AS hits FROM { SELECT 1 AS x }'),
        ('V032', 'PGGQL_SET_PROPERTY_MAP_PARAMETER', ARRAY[27],
            'MATCH (n) SET n = $properties FINISH'),
        ('V033', 'PGGQL_SIMPLE_CASE_EXPRESSION', ARRAY[21],
            'RETURN CASE CHAR_LENGTH(''ab'') WHEN 2 THEN TRUE ELSE FALSE END AS sized'),
        ('V034', 'PGGQL_SQL_TYPE_SCHEMA', ARRAY[44],
            'CREATE GRAPH TYPE other_type_schema.shared_name { (:Tag) }'),
        ('V035', 'PGGQL_TRAILING_SEMICOLON', ARRAY[22],
            'SESSION CLOSE;'),
        ('V036', 'PGGQL_UNION_MAX', ARRAY[23],
            'RETURN 1 AS x UNION MAX RETURN 2 AS x'),
        ('V037', 'PGGQL_UNNAMED_RETURN_ITEM', ARRAY[29,36],
            'MATCH (n) RETURN n, n.age, (n), 1 AS one ORDER BY (n)'),
        ('V038', 'PGGQL_VERTICAL_AGGREGATE_SUBEXPRESSION', ARRAY[17],
            'RETURN (SUM(1)) AS v'),
        ('V039', 'PGGQL_ZERO_PATH_COUNT', ARRAY[24],
            'MATCH SHORTEST 0 GROUPS ()-[]->() RETURN COUNT(*) AS hits'),
        ('V040', 'PGGQL_FLOAT53', ARRAY[26],
            'RETURN CAST(1 AS FLOAT(53)) AS v'),
        ('V041', 'PGGQL_ZERO_PATH_UPPER_BOUND', ARRAY[22,32],
            'MATCH ()-[]->{0}()-[]->{0,0}()-[]->{0,1}() RETURN COUNT(*) AS hits')
    ) AS cases(vendor_id, sql_alias, offsets, source) LOOP
        stmt := '/* 元 */ ' || probe.source;
        PERFORM set_config('pg_gql.legacy_return_grouping',
                           CASE WHEN probe.vendor_id = 'V020' THEN 'on' ELSE 'off' END, true);
        SET LOCAL pg_gql.flag_vendor_ids = off;
        SELECT array_agg(character_position ORDER BY character_position)
                   FILTER (WHERE feature_id = probe.sql_alias),
               array_agg((CASE WHEN feature_id = probe.sql_alias THEN probe.vendor_id ELSE feature_id END)
                         || '@' || character_position ORDER BY ordinality)
            INTO positions, expected
            FROM gql.flag(stmt) WITH ORDINALITY;
        ASSERT positions = probe.offsets, format('%s positions %s', probe.sql_alias, positions);
        SET LOCAL pg_gql.flag_vendor_ids = on;
        SELECT array_agg(feature_id || '@' || character_position ORDER BY ordinality)
            INTO actual FROM gql.flag(stmt) WITH ORDINALITY;
        ASSERT actual = expected, format('%s expected %s got %s', stmt, expected, actual);
    END LOOP;
END $vendor_ids$;

-- §21.3. Check the delimiter itself and the feature at its point of use.
-- Every optional edge spelling has a minimal control with the same endpoints.
DO $delimiters$
DECLARE
    sample record;
    q text;
    flags text[];
BEGIN
    FOR sample IN SELECT * FROM (VALUES
        ('-[]-', 'GA04@1'), ('<-[]-', 'GA04@1'), ('-[]->', 'GA04@1'),
        ('<-[]->', 'G043@10 GA04@1'), ('~[]~', 'G043@10 GA04@1'),
        ('<~[]~', 'G043@10 GA04@1'), ('~[]~>', 'G043@10 GA04@1'),
        ('-', 'G044@10 GA04@1'), ('<-', 'G044@10 GA04@1'), ('->', 'G044@10 GA04@1'),
        ('<->', 'G045@10 GA04@1'), ('~', 'G045@10 GA04@1'),
        ('<~', 'G045@10 GA04@1'), ('~>', 'G045@10 GA04@1'),
        ('-/L/-', 'G080@10 GA04@1'), ('<-/L/-', 'G080@10 GA04@1'), ('-/L/->', 'G080@10 GA04@1'),
        ('<-/L/->', 'G039@10 GA04@1'), ('~/L/~', 'G039@10 GA04@1'), ('<~/L/~', 'G039@10 GA04@1'),
        ('~/L/~>', 'G039@10 GA04@1'), ('-/L|+|M/->', 'G080@10 GA04@1'),
        ('-/<L/-', 'G080@10 G082@12 GA04@1'), ('-/L>/-', 'G080@10 G082@13 GA04@1'),
        ('-/-L/-', 'G080@10 G082@12 GA04@1'), ('-/<L>/-', 'G080@10 G081@12 GA04@1'),
        ('-/~L/-', 'G080@10 G081@12 GA04@1'), ('-/<~L/-', 'G080@10 G081@12 GA04@1'),
        ('-/~L>/-', 'G080@10 G081@12 GA04@1'), ('-[]->?', 'G037@15')
    ) AS examples(edge, expected) LOOP
        q := 'MATCH (a)' || sample.edge || '(b) RETURN a';
        flags := ARRAY(SELECT feature_id || '@' || character_position
                       FROM gql.flag(q) ORDER BY feature_id);
        ASSERT flags = string_to_array(sample.expected,' '), format('%s got %s',q,flags);
    END LOOP;
    -- Cor. 1 moves |+| into the delimiter class. A juxtaposed separator is unnecessary.
    ASSERT ARRAY(SELECT feature_id || '@' || character_position
                 FROM gql.flag('MATCH (a)-[:L]->(b)|+|(a)-[:T]->(b) RETURN a')) = ARRAY['G030@20','GA04@1'];
    ASSERT ARRAY(SELECT feature_id FROM gql.flag('MATCH ()-/L|+|T/-() RETURN 1 AS n')) = ARRAY['G080'];
    ASSERT ARRAY(SELECT feature_id FROM gql.flag('INSERT ()~[:E]~()') ORDER BY 1) = ARRAY['GD01','GH02'];
    FOR sample IN SELECT * FROM (VALUES
        ('(A)~[:E]~(A)',33), ('UNDIRECTED EDGE E (A)~[:E]~(A)',30),
        ('UNDIRECTED EDGE E :E CONNECTING (A~A)',30)
    ) AS examples(edge, pos) LOOP
        q := 'CREATE GRAPH g {NODE A (:A), ' || sample.edge || '}';
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GH02') = ARRAY[sample.pos],q;
    END LOOP;
    -- Recognizing GH02 cannot silently insert or declare directed edges.
    FOREACH q IN ARRAY ARRAY['INSERT ()~[:E]~()', 'CREATE GRAPH g {NODE A (:A), (A)~[:E]~(A)}'] LOOP
        BEGIN
            PERFORM gql.request(q);
            RAISE EXCEPTION 'executed an unsupported undirected edge in %',q;
        EXCEPTION WHEN feature_not_supported THEN
            ASSERT SQLERRM LIKE 'undirected GQL edge %', SQLERRM;
        END;
    END LOOP;
    ASSERT ARRAY(SELECT character_position FROM gql.flag(
        'CREATE GRAPH g {NODE A (:A=>:B)}') WHERE feature_id = 'GG21') = ARRAY[27];
    ASSERT NOT EXISTS (SELECT FROM gql.flag('CREATE GRAPH g::ANY') WHERE feature_id NOT IN ('GC04','GG01'));
    ASSERT (SELECT ok FROM gql.request(
        $q$RETURN 1<2 AND 1<=2 AND 2>1 AND 2>=1 AND 2<>1 AND 1=1 AND
            -3<-2 AND 4/-2=-2 AND 'A'||'B'='AB' AS ok$q$) AS t(ok boolean));
    -- A parent step is one delimiter even though the root cannot have a parent.
    BEGIN
        PERFORM gql.request('CREATE GRAPH ../invalid ANY');
        RAISE EXCEPTION 'parent above the catalog root accepted';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'GQL directory path climbs above the catalog root', SQLERRM;
    END;
    FOREACH q IN ARRAY ARRAY[
        'MATCH ()- []->() RETURN 1 AS v','MATCH ()-[] ->() RETURN 1 AS v',
        'MATCH ()<- []-() RETURN 1 AS v','MATCH ()<-[] -() RETURN 1 AS v',
        'MATCH ()-/T/ ->() RETURN 1 AS v','MATCH ()-/T/~() RETURN 1 AS v',
        'MATCH ()~/T/-() RETURN 1 AS v','MATCH ()<~/T/~>() RETURN 1 AS v',
        'MATCH ()-/T/ -() RETURN 1 AS v','MATCH ()~/T/ ~>() RETURN 1 AS v',
        'RETURN 1< =2 AS v','RETURN 1> =2 AS v','RETURN 1< >2 AS v',
        $q$RETURN 'A'| |'B' AS v$q$,'CREATE GRAPH invalid: :ANY'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(q) AS t(v boolean);
            RAISE EXCEPTION 'accepted a malformed delimiter in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
END $delimiters$;

CREATE FUNCTION pg_temp.decimal_digits() RETURNS text
AS '$libdir/pg_gql', 'pg_gql_test_decimal_digits' LANGUAGE C;
DO $terminals$
DECLARE
    digits text := pg_temp.decimal_digits();
    q text;
    block text;
    other_chars text;
    seen integer := 0;
BEGIN
    -- Every Unicode scalar fits the source repertoire. Exercise one plane at
    -- a time in comments. SQL text cannot carry a zero byte and the profile
    -- forbids nine bidi controls in comments, so use literal escapes for those.
    FOR plane IN 0..16 LOOP
        SELECT string_agg(chr(cp),'' ORDER BY cp) INTO other_chars
        FROM generate_series(plane*65536, (plane+1)*65536-1) AS all_cp(cp)
        WHERE cp <> 0 AND cp NOT BETWEEN 55296 AND 57343
          AND cp NOT BETWEEN 8234 AND 8238 AND cp NOT BETWEEN 8294 AND 8297;
        seen := seen + char_length(other_chars);
        ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN/*' || other_chars || '*/TRUE AS ok'));
    END LOOP;
    ASSERT seen = 1114112 - 2048 - 9 - 1;
    ASSERT (SELECT ok FROM gql.request(
        $q$RETURN CHAR_LENGTH('\u0000\u202a\u202b\u202c\u202d\u202e\u2066\u2067\u2068\u2069')=10 AS ok$q$) AS t(ok boolean));

    -- §21.4. All Nd characters for this server's Unicode release. Test both
    -- endpoints of every run in addition to embedding the whole run after 1.
    ASSERT length(digits) = CASE WHEN current_setting('server_version_num')::int >= 190000 THEN 770 ELSE 760 END;
    ASSERT left(digits,10) = '0123456789';
    FOR i IN 0..length(digits)/10-1 LOOP
        block := substr(digits,10*i+1,10);
        q := format('RETURN 1%s=10123456789 AND %s=0 AND %s=9 AS ok',
                    block,left(block,1),right(block,1));
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q)), q;
        ASSERT (SELECT ok FROM gql.request(q) AS t(ok boolean)), q;
    END LOOP;
    ASSERT (SELECT ok FROM gql.request('RETURN 1.٢e٠=1.2e0 AND １２٣=123 AS ok') AS t(ok boolean));
    ASSERT (SELECT ok FROM gql.request(
        'RETURN 0b1010=10 AND 0o76543210=16434824 AND 0xAf=175 AS ok') AS t(ok boolean));
    FOR i IN 0..15 LOOP
        q := format($q$RETURN '\u004%s'='\u004%s' AND '\u004%s'='%s' AS ok$q$,
                    to_hex(i),upper(to_hex(i)),to_hex(i),chr(64+i));
        ASSERT (SELECT ok FROM gql.request(q) AS t(ok boolean)),q;
    END LOOP;
    ASSERT (SELECT ok FROM gql.request(
        $q$ReTuRn UPPER('abcdefghijklmnopqrstuvwxyz')='ABCDEFGHIJKLMNOPQRSTUVWXYZ'
            AND LOWER('ABCDEFGHIJKLMNOPQRSTUVWXYZ')='abcdefghijklmnopqrstuvwxyz'
            AND "\u0041"='A' AND '東😀'='\u6771\U01F600'
            AND CHAR_LENGTH('\u0000\U10FFFF')=2 AS _v$q$) AS t(ok boolean));
    ASSERT (SELECT ok FROM gql.request(
        $q$RETURN @'\n'='\\n' AND $p+2*3=7 AS `_v`$q$, ARRAY[ROW('p',gql.pack_property_scalar(1))::gql.parameter]) AS t(ok boolean));
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(
        'MATCH (n:X&!Y|Z) RETURN EXISTS {(n)-[]->()} AS v'))=ARRAY['GA04@1'];
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag('MATCH (n:%) RETURN n')
                 ORDER BY feature_id)=ARRAY['G074@10','GA04@1'];
    FOREACH q IN ARRAY ARRAY['1²','1Ⅿ','0b2','0o8','0xG',$q$'\u00G0'$q$,$q$'\u０000'$q$] LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN ' || q || ' AS v') AS t(v numeric);
            RAISE EXCEPTION 'accepted invalid digit in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
END $terminals$;
DROP FUNCTION pg_temp.decimal_digits();

-- §§16.17 SR1 and 22.14 CR1. The declared property domain depends on
-- the initial graph, even if the query would produce no match.
-- Plain named root MATCH controls below independently require heading
-- GA04s; they are extension controls, not minimum witnesses. Preserve
-- the separate comparison, ordering and extrema operand diagnostics.
BEGIN;
DO $flag_graph_order_types$
DECLARE
    direct constant text := 'MATCH (n:FlagProbe) ORDER BY n.word RETURN n';
    parent_match constant text := 'MATCH (a:FlagProbe)-[e:Arc]->(b) ';
    query text;
    key_position integer;
    without_graph record;
    comparison record;
    fixture record;
    heading integer[];
BEGIN
    PERFORM gql.request('CREATE GRAPH flag_order_open ANY');
    PERFORM gql.request('CREATE GRAPH flag_order_closed { (:FlagProbe {word STRING}) }');
    PERFORM set_config('pg_gql.typed_open_graphs','off',true);
    PERFORM gql.execute_ddl('CREATE GRAPH flag_order_legacy ANY');

    FOR fixture IN SELECT * FROM (VALUES
        (direct, ARRAY[1]),
        ('MATCH (n:FlagProbe) ORDER BY (n.word) RETURN n', ARRAY[1]),
        ('MATCH (n:FlagProbe)-[e:Arc]->(m) RETURN e.word AS sort_word ORDER BY sort_word', ARRAY[1]),
        ('MATCH (n:FlagProbe) MATCH (m:FlagProbe)-[e:Arc]->(n) ORDER BY e.word RETURN m', ARRAY[1,21]),
        ('OPTIONAL MATCH (n:FlagProbe)-[e:Arc]->(m) RETURN m.word AS sort_word ORDER BY sort_word', ARRAY[10])
    ) AS cases(statement,heading) LOOP
        query := fixture.statement;
        key_position := strpos(query,'ORDER BY ') + length('ORDER BY ');
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(query)) =
            ARRAY(SELECT 'GA04@'||p FROM unnest(fixture.heading) AS positions(p)),query;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(query,'flag_order_open') WHERE feature_id = 'GA04')
            = ARRAY[key_position]||fixture.heading,query;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(query,'flag_order_legacy') WHERE feature_id = 'GA04')
            = ARRAY[key_position]||fixture.heading,query;
    END LOOP;

    -- §§14.9 and 22.13–14. OFFSET/LIMIT do not change the ambient
    -- graph. Keep the comparison or ordering flag separate from MATCH.
    FOR fixture IN SELECT * FROM (VALUES
        ('m.word AS z ORDER BY z DESC', 'z DESC'),
        ('m.word=''a'' AS z', '='),
        ('CASE m.word WHEN ''a'' THEN TRUE ELSE FALSE END AS z', '''a'''),
        ('MIN((m.word)) AS z', '(m.word)'),
        ('MAX((m.word)) AS z', '(m.word)')
    ) AS cases(projection,operand) LOOP
        query := 'MATCH (:FlagProbe) OPTIONAL MATCH (m:FlagProbe) RETURN ' ||
                 fixture.projection || ' OFFSET 0 LIMIT 0';
        key_position := strpos(query,fixture.operand);
        heading := ARRAY[strpos(query,'MATCH (m:')];
        ASSERT ARRAY(SELECT character_position FROM gql.flag(query) WHERE feature_id='GA04')=heading,query;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(query,'flag_order_closed')
                     WHERE feature_id='GA04')=heading,query;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(query,'flag_order_open')
                     ORDER BY character_position)=ARRAY['GA04@'||heading[1],'GA04@'||key_position,
                     'GQ12@'||strpos(query,'OFFSET'),'GQ13@'||strpos(query,'LIMIT')],query;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(query,'flag_order_legacy')
                     WHERE feature_id='GA04' ORDER BY character_position)=heading||key_position,query;
    END LOOP;

    query := 'MATCH (m:FlagProbe) RETURN COALESCE(m.word,1) AS z LIMIT 1';
    ASSERT ARRAY(SELECT feature_id FROM gql.flag(query,'flag_order_open') ORDER BY feature_id)
           =ARRAY['GA04','GQ13','GV65','GV67'],query;

    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(direct,'flag_order_closed'))=ARRAY['GA04@1'];
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(direct,NULL::text))=ARRAY['GA04@1'];
    ASSERT NOT EXISTS (SELECT FROM gql.flag(
        'USE flag_order_closed ' || direct,'flag_order_open') WHERE feature_id = 'GA04');
    ASSERT ARRAY(SELECT character_position FROM gql.flag(
        'MATCH (n:FlagProbe) RETURN n.word IS TRUE AS mark ORDER BY mark',
        'flag_order_open') WHERE feature_id = 'GA04')=ARRAY[1];

    query := parent_match || 'RETURN EXISTS { MATCH (k:FlagProbe)
        ORDER BY k.word,e.word RETURN k } AS hit';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(query,'flag_order_open')
        WITH ORDINALITY AS f(feature_id,character_position,ord)
        ORDER BY ord) = ARRAY['GA04@'||strpos(query,'k.word'),'GA04@'||strpos(query,'e.word'),'GA04@1','GA04@'||strpos(query,'MATCH (k:FlagProbe)')],query;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(query))=ARRAY['GA04@1','GA04@'||strpos(query,'MATCH (k:FlagProbe)')],query;

    query := parent_match || 'RETURN EXISTS { MATCH (k:FlagProbe)
        RETURN k.word AS local_key ORDER BY local_key } AS hit,
        e.word AS outer_key ORDER BY outer_key';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(query,'flag_order_legacy')
        WITH ORDINALITY AS f(feature_id,character_position,ord)
        ORDER BY ord) = ARRAY['GA04@'||(strpos(query,'ORDER BY local_key')+length('ORDER BY ')),
        'GA04@'||(strpos(query,'ORDER BY outer_key')+length('ORDER BY ')),'GA04@1','GA04@'||strpos(query,'MATCH (k:FlagProbe)')],query;

    query := 'RETURN EXISTS { USE flag_order_closed MATCH (k:FlagProbe)
        RETURN k.word AS local_key ORDER BY local_key } AS hit';
    ASSERT ARRAY(SELECT feature_id FROM gql.flag(query,'flag_order_open')) =
        ARRAY(SELECT feature_id FROM gql.flag(query)),query;
    ASSERT EXISTS (SELECT FROM gql.flag(query,'flag_order_open') WHERE feature_id = 'GQ01');

    -- §14.10 SR4(c). A terminal property key uses the projected owner
    -- if present. GA04 is independent of the key's other feature flags.
    FOREACH query IN ARRAY ARRAY[
        'MATCH (n:FlagProbe) RETURN n AS x ORDER BY n.word',
        'MATCH (n:FlagProbe) RETURN n AS x ORDER BY x.word',
        'MATCH (n:FlagProbe) RETURN n AS x ORDER BY (x.word)',
        'MATCH (n:FlagProbe) RETURN n AS x ORDER BY (x).word',
        'MATCH (n:FlagProbe) RETURN n AS x ORDER BY (COALESCE(x,x)).word',
        'MATCH (n:FlagProbe) RETURN n AS x ORDER BY (CASE WHEN TRUE THEN x ELSE x END).word',
        'MATCH (n:Absent) RETURN DISTINCT n AS x ORDER BY (x).word',
        'MATCH (n:FlagProbe) RETURN DISTINCT * ORDER BY (n).word',
        parent_match || 'RETURN e AS x ORDER BY (x).word',
        'OPTIONAL MATCH (n:Absent) RETURN n AS x ORDER BY (x).word'
    ] LOOP
        key_position := strpos(query,'ORDER BY ') + length('ORDER BY ');
        SELECT array_agg(feature_id ORDER BY feature_id,character_position) AS features,
               array_agg(character_position ORDER BY feature_id,character_position) AS positions
        INTO without_graph FROM gql.flag(query) WHERE feature_id<>'GA04';
        -- The comparison belongs to MATCH, after an ordinary OPTIONAL
        -- prefix when present; it is independent of the ORDER BY key.
        heading := CASE WHEN query LIKE 'OPTIONAL %' THEN ARRAY[10] ELSE ARRAY[1] END;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(query) WHERE feature_id='GA04')=heading,query;
        ASSERT EXISTS (SELECT FROM gql.flag(query) WHERE feature_id = 'GQ14'),query;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(query,'flag_order_open') WHERE feature_id = 'GA04')
            = ARRAY[key_position]||heading,query;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(query,'flag_order_legacy') WHERE feature_id = 'GA04')
            = ARRAY[key_position]||heading,query;
        ASSERT (SELECT array_agg(feature_id ORDER BY feature_id,character_position) = without_graph.features
                       AND array_agg(character_position ORDER BY feature_id,character_position) = without_graph.positions
                FROM gql.flag(query,'flag_order_open') WHERE feature_id <> 'GA04'),query;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(query,'flag_order_closed') WHERE feature_id='GA04')=heading,query;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(query,NULL::text) WHERE feature_id='GA04')=heading,query;
    END LOOP;

    FOR fixture IN SELECT * FROM (VALUES
        ('MATCH (n:FlagProbe) RETURN n AS x ORDER BY CAST((x).word AS STRING)', ARRAY[1]),
        ('MATCH (n:FlagProbe) RETURN DISTINCT n AS x ORDER BY n.word', ARRAY[1]),
        ('MATCH (n:FlagProbe) RETURN RECORD {word:''ant''} AS n ORDER BY (n).word', ARRAY[1]),
        ('USE flag_order_closed MATCH (n:FlagProbe) RETURN n AS x ORDER BY (x).word', ARRAY[]::integer[])
    ) AS cases(statement,heading) LOOP
        query := fixture.statement;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(query,'flag_order_open') WHERE feature_id='GA04')
            =fixture.heading,query;
    END LOOP;

    -- The sort compares Boolean keys. A comparison inside the key
    -- applies its own declared operand checks at the operator.
    FOR comparison IN SELECT * FROM (VALUES
        ('x.word < ''m''', ' < '),
        ('(x).word = ''m''', ' = '),
        ('(x.word) <> ''m''', ' <> '),
        ('(COALESCE(x,x)).word < ''m''', ' < '),
        ('(x.word) = (NULL)', ' = ')
    ) AS cases(key, token) LOOP
        query := 'MATCH (n:FlagProbe) RETURN n AS x ORDER BY ' || comparison.key;
        key_position := strpos(query,comparison.token) + 1;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(query,'flag_order_open') WHERE feature_id = 'GA04')
            = ARRAY[key_position,1],query;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(query,'flag_order_legacy') WHERE feature_id = 'GA04')
            = ARRAY[key_position,1],query;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(query,'flag_order_closed') WHERE feature_id='GA04')=ARRAY[1],query;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(query) WHERE feature_id='GA04')=ARRAY[1],query;
    END LOOP;

    FOREACH query IN ARRAY ARRAY[
        'MATCH (n:FlagProbe) RETURN n AS x ORDER BY CAST((x).word AS STRING) < ''m''',
        'MATCH (n:FlagProbe) RETURN DISTINCT n AS x ORDER BY n.word < ''m''',
        'MATCH (n:FlagProbe) RETURN RECORD {word:''ant''} AS n ORDER BY (n).word < ''m''',
        'MATCH (n:FlagProbe) RETURN TRUE AS n ORDER BY n = TRUE'
    ] LOOP
        ASSERT ARRAY(SELECT character_position FROM gql.flag(query,'flag_order_open') WHERE feature_id='GA04')=ARRAY[1],query;
    END LOOP;

    query := 'MATCH (n:FlagProbe) RETURN DISTINCT n AS x ORDER BY (x).word < ''m''';
    ASSERT ARRAY(SELECT character_position FROM gql.flag(query,'flag_order_open') WHERE feature_id = 'GA04')
        = ARRAY[strpos(query,' < ') + 1,1],query;

    query := 'RETURN 1 AS x ORDER BY x = TRUE';
    ASSERT ARRAY(SELECT character_position FROM gql.flag(query) WHERE feature_id = 'GA04')
        = ARRAY[strpos(query,' = ') + 1],query;

    -- MIN sees the input n, which is shadowed by a string in RETURN.
    query := 'MATCH (n:FlagProbe) RETURN ''ant'' AS n ORDER BY MIN(n.word < ''m'')';
    ASSERT ARRAY(SELECT character_position FROM gql.flag(query,'flag_order_open') WHERE feature_id = 'GA04')
        = ARRAY[strpos(query,' < ') + 1,1],query;
    ASSERT ARRAY(SELECT character_position FROM gql.flag(query,'flag_order_closed') WHERE feature_id='GA04')=ARRAY[1],query;

    BEGIN
        PERFORM FROM gql.flag(direct,'');
        RAISE EXCEPTION 'accepted an empty working graph name';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
END $flag_graph_order_types$;
ROLLBACK;

-- §22.14 SR 1–2. Comparisons, sort keys and extrema have separate
-- operand sites even in one query. COUNT does not order its operand.
BEGIN;
DO $ordering_sites$
DECLARE
    fixture record;
    observed integer[];
    q text;
BEGIN
    PERFORM gql.request('CREATE GRAPH ordering_sites ANY');
    PERFORM gql.request('SESSION SET GRAPH ordering_sites');
    PERFORM gql.request($gql$INSERT (:Probe {word:'a'}),(:Probe {word:'bb'}),(:Probe {word:'ccc'})$gql$);

    FOR fixture IN VALUES
        ('<',ARRAY[false,false,true]),('<=',ARRAY[false,true,true]),
        ('>',ARRAY[true,false,false]),('>=',ARRAY[true,true,false]),
        ('=',ARRAY[false,true,false]),('<>',ARRAY[true,false,true])
    LOOP
        q := format('MATCH (n:Probe) ORDER BY CHAR_LENGTH(n.word),n.word IS NULL
            RETURN MIN(CHAR_LENGTH(n.word)) AS lo,MAX(CHAR_LENGTH(n.word)) AS hi,
                COUNT(n.word) AS copies,CHAR_LENGTH(n.word) %s 2 AS hit
            ORDER BY lo DESC,hi',fixture.column1);
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'ordering_sites'))=ARRAY['GA04@1'],q;
        ASSERT (SELECT array_agg(lo ORDER BY ord)=ARRAY[3,2,1]
                AND bool_and(hi=lo AND copies=1)
                AND array_agg(hit ORDER BY ord)=fixture.column2
                FROM ROWS FROM (gql.request(q) AS (lo integer,hi integer,copies bigint,hit boolean))
                WITH ORDINALITY t(lo,hi,copies,hit,ord)),q;
    END LOOP;

    -- Open property controls locate the checks for each ordering
    -- operand, without treating the Boolean RETURN key as open.
    FOR fixture IN VALUES
        (' MIN(n.min_input) AS lo,MAX(n.max_input) AS hi,COUNT(n.count_input) AS copies,n.cut <= 2 AS hit'),
        (' n.cut <= 2 AS hit,MIN(n.min_input) AS lo,MAX(n.max_input) AS hi,COUNT(n.count_input) AS copies')
    LOOP
        q := 'MATCH (n:Probe) ORDER BY n.sort_first,n.sort_last DESC RETURN'||fixture.column1||' ORDER BY hit';
        SELECT array_agg(character_position ORDER BY character_position) INTO observed
        FROM gql.flag(q,'ordering_sites') WHERE feature_id='GA04';
        ASSERT observed = (SELECT array_agg(pos ORDER BY pos) FROM unnest(ARRAY[
            1,strpos(q,'n.sort_first'),strpos(q,'n.sort_last'),strpos(q,'n.min_input'),
            strpos(q,'n.max_input'),strpos(q,' <= ')+1]) t(pos)),format('%s emitted %s',q,observed);
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $ordering_sites$;
ROLLBACK;

-- §§22.13 and 22.14 CR1. Written comparisons use the native open
-- property's declared domain even when the reached value is a string.
DO $flag_graph_comparison_types$
DECLARE
    open_graph constant text := 'flag_compare_open';
    closed_graph constant text := 'flag_compare_closed';
    source constant text := 'MATCH (n:FlagProbe) ';
    comparator text;
    q text;
    expected integer[];
    observed integer[];
    switches text[];
BEGIN
    PERFORM gql.request('CREATE GRAPH flag_compare_open ANY');
    PERFORM gql.request('CREATE GRAPH flag_compare_closed { (:FlagProbe {word STRING}) }');
    PERFORM gql.request('USE flag_compare_closed INSERT (:FlagProbe {word:''ant''})');
    PERFORM gql.request('SESSION SET GRAPH flag_compare_open');
    PERFORM gql.request($gql$INSERT
        (:FlagProbe {word:'ant'})-[:FlagArc {word:'ant'}]->(:FlagEnd),(:FlagBool {word:TRUE})$gql$);

    FOREACH comparator IN ARRAY ARRAY['=','<>','<','<=','>','>='] LOOP
        FOREACH q IN ARRAY ARRAY[
            source||format('RETURN n.word %s ''ant'' AS v',comparator),
            source||format('WHERE n.word %s ''ant'' RETURN TRUE AS v',comparator)
        ] LOOP
            expected := ARRAY[strpos(q,'n.word ')+length('n.word ')];
            ASSERT ARRAY(SELECT character_position FROM gql.flag(q,open_graph)
                WHERE feature_id='GA04') = expected||ARRAY[1],q;
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,closed_graph))=ARRAY['GA04@1'],q;
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,NULL::text))=ARRAY['GA04@1'],q;
        END LOOP;
    END LOOP;

    FOREACH comparator IN ARRAY ARRAY['','>= '] LOOP
        q := source||'RETURN CASE n.word WHEN '||comparator||'''ant'' THEN TRUE ELSE FALSE END AS v';
        expected := ARRAY[strpos(q,'WHEN ')+length('WHEN ')];
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,open_graph)
            WHERE feature_id='GA04') = expected||ARRAY[1],q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,closed_graph))=ARRAY['GA04@1'],q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
    END LOOP;

    -- One comparison is already known to be incompatible without a
    -- graph. Report it only once and count the multibyte prefix as text.
    q := source||$gql$RETURN '蟻' AS prefix, n.word = 'ant' AS ordinary,
        (CASE WHEN TRUE THEN n.word ELSE TRUE END) <> 'ant' AS known$gql$;
    expected := ARRAY[strpos(q,'= '),strpos(q,'<> ')];
    observed := ARRAY(SELECT character_position FROM gql.flag(q,open_graph)
        WHERE feature_id='GA04' ORDER BY character_position);
    ASSERT observed = ARRAY[1]||expected,format('%s expected %s got %s',q,ARRAY[1]||expected,observed);
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q,closed_graph)
        WHERE feature_id='GA04') = ARRAY[expected[2],1],q;
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q)
        WHERE feature_id='GA04') = ARRAY[expected[2],1],q;

    FOREACH q IN ARRAY ARRAY[
        'MATCH (n:FlagProbe WHERE n.word = ''ant'') RETURN TRUE AS v',
        'MATCH ()-[e:FlagArc WHERE e.word <> ''ant'']->() RETURN TRUE AS v'
    ] LOOP
        expected := ARRAY[strpos(q,'.word ')+length('.word ')];
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,open_graph)
            WHERE feature_id='GA04') = expected||ARRAY[1],q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,closed_graph))=ARRAY['GA04@1'],q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
    END LOOP;
    q := source||$gql$RETURN CASE WHEN n.word = 'ant' THEN 'yes' ELSE 'no' END AS mark,
        n.word AS sort_word ORDER BY sort_word$gql$;
    expected := ARRAY[strpos(q,'= '),strpos(q,'ORDER BY ')+length('ORDER BY ')];
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q,open_graph)
        WHERE feature_id='GA04' ORDER BY character_position) = ARRAY[1]||expected,q;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,closed_graph))=ARRAY['GA04@1'],q;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;

    q := 'USE flag_compare_closed '||source||'RETURN n.word = ''ant'' AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q,open_graph) WHERE feature_id='GA04'),q;

    -- An explicit graph inside EXISTS changes that scope. A written
    -- comparison in the enclosing RETURN still reads the initial graph.
    FOREACH q IN ARRAY ARRAY[
        source||$gql$RETURN n.word = 'ant' AS matched,
            EXISTS { USE flag_compare_closed MATCH (x:FlagProbe) WHERE x.word <> 'bat' RETURN TRUE AS hit } AS switched$gql$,
        source||$gql$RETURN EXISTS {
            USE flag_compare_closed MATCH (x:FlagProbe) WHERE x.word <> 'bat' RETURN TRUE AS hit } AS switched,
            n.word >= 'ant' AS matched$gql$
    ] LOOP
        expected := ARRAY[strpos(q,'n.word ')+length('n.word '),1];
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,open_graph)
            WHERE feature_id='GA04') = expected,q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,open_graph)
                     WHERE feature_id<>'GA04') = ARRAY['GQ01@'||strpos(q,'USE')],q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,closed_graph))
            = ARRAY['GQ01@'||strpos(q,'USE'),'GA04@1'],q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))
            = ARRAY['GQ01@'||strpos(q,'USE'),'GA04@1'],q;
    END LOOP;
    ASSERT (SELECT switched IS TRUE AND matched IS TRUE FROM gql.request(q) t(switched boolean,matched boolean)),q;

    -- CURRENT_GRAPH keeps the enclosing scope, even when an outer
    -- query changed graphs relative to the explicit flag context.
    FOREACH q IN ARRAY ARRAY[
        $gql$USE CURRENT_GRAPH MATCH (n:FlagProbe) RETURN n.word = 'ant' AS v$gql$,
        $gql$RETURN EXISTS {
            USE CURRENT_GRAPH MATCH (n:FlagProbe) WHERE n.word = 'ant' RETURN TRUE AS hit } AS v$gql$
    ] LOOP
        expected := ARRAY[strpos(q,'n.word ')+length('n.word ')];
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,open_graph)
            WHERE feature_id='GA04') = expected,q;
        ASSERT ARRAY(SELECT feature_id FROM gql.flag(q,closed_graph)) = ARRAY['GQ01'],q;
        ASSERT ARRAY(SELECT feature_id FROM gql.flag(q)) = ARRAY['GQ01'],q;
        ASSERT (SELECT v IS TRUE FROM gql.request(q) t(v boolean)),q;
    END LOOP;
    q := source||$gql$RETURN EXISTS { USE flag_compare_closed RETURN EXISTS {
        USE CURRENT_GRAPH MATCH (x:FlagProbe) WHERE x.word = 'ant' RETURN TRUE AS hit } AS nested } AS switched,
        n.word = 'ant' AS matched$gql$;
    expected := ARRAY[strpos(q,'n.word ')+length('n.word '),1];
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q,open_graph)
        WHERE feature_id='GA04') = expected,q;
    switches := ARRAY['GQ01@'||strpos(q,'USE'),'GQ01@'||strpos(q,'USE CURRENT_GRAPH'),
                      'GT03@'||strpos(q,'USE CURRENT_GRAPH')];
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,open_graph)
                 WHERE feature_id<>'GA04')=switches,q;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,closed_graph))
        =switches||ARRAY['GA04@1'],q;
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))
        =switches||ARRAY['GA04@1'],q;
    ASSERT (SELECT switched IS TRUE AND matched IS TRUE FROM gql.request(q) t(switched boolean,matched boolean)),q;

    -- The declared type still has incomparable pairs when both
    -- occurrences read the same property in the same row.
    FOREACH q IN ARRAY ARRAY[
        source||'RETURN n.word = n.word AS v',
        source||'RETURN n.word < n.word AS v'
    ] LOOP
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,open_graph)
            WHERE feature_id='GA04') = ARRAY[strpos(q,'n.word ')+length('n.word '),1],q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,closed_graph))=ARRAY['GA04@1'],q;
    END LOOP;
    q := source||'RETURN CAST(n.word AS STRING) = ''ant'' AS v';
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q,open_graph) WHERE feature_id='GA04')=ARRAY[1],q;

    -- §24.3. Comparisons introduced by the property specification or
    -- NULLIF do not acquire a flag from the equivalent written syntax.
    FOREACH q IN ARRAY ARRAY[
        'MATCH (n:FlagProbe {keep:n.word = ''ant''}) RETURN TRUE AS v',
        source||'RETURN NULLIF(n.word = ''ant'',FALSE) IS NULL AS v'
    ] LOOP
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,open_graph)
            WHERE feature_id='GA04') = ARRAY[strpos(q,'= '),1],q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,closed_graph))=ARRAY['GA04@1'],q;
    END LOOP;
    q := 'MATCH (:FlagProbe {word:''ant''}) RETURN TRUE AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q,open_graph)),q;
    ASSERT (SELECT v IS TRUE FROM gql.request(q) t(v boolean)),q;
    q := 'MATCH (n:FlagBool) RETURN NULLIF(n.word,TRUE) IS NULL AS v';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,open_graph) ORDER BY 1)
           =ARRAY['GA04@1','GV65@'||strpos(q,'NULLIF')],q;
    ASSERT (SELECT v IS TRUE FROM gql.request(q) t(v boolean)),q;
    COMMIT;
    FOR q,expected IN VALUES
        ('MATCH (:FlagProbe {word:TRUE}) RETURN TRUE AS v',ARRAY[]::integer[]),
        (source||'RETURN NULLIF(n.word,TRUE) IS NULL AS v',ARRAY[1])
    LOOP
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,open_graph) WHERE feature_id='GA04')=expected,q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,open_graph) WHERE feature_id<>'GA04')
               =CASE WHEN strpos(q,'NULLIF')>0 THEN ARRAY['GV65@'||strpos(q,'NULLIF')] ELSE ARRAY[]::text[] END,q;
        BEGIN
            PERFORM FROM gql.request(q) t(v boolean);
            RAISE EXCEPTION 'implicit comparison accepted incompatible values: %',q;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
        ROLLBACK;
        q := replace(q,':FlagProbe',':AbsentFlagProbe');
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,open_graph) WHERE feature_id='GA04')=expected,q;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,open_graph) WHERE feature_id<>'GA04')
               =CASE WHEN strpos(q,'NULLIF')>0 THEN ARRAY['GV65@'||strpos(q,'NULLIF')] ELSE ARRAY[]::text[] END,q;
        ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(v boolean)),q;
    END LOOP;
END $flag_graph_comparison_types$;

-- §9.2 SR 8–12. NEXT supplies a new working table without changing
-- the initial graph of the producer. Check positions, not just IDs.
DO $flag_initial_graph_next$
DECLARE
    prefix constant text := '/* 例 */ MATCH (n:FlagProbe) RETURN ';
    start_pos constant int := length(prefix)+1;
    item record;
    suffix text;
    q text;
    syntax text[];
    expected text[];
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('n.word = 1', ARRAY['GA04@'||(start_pos+length('n.word '))]),
        ('MIN(n.word)', ARRAY['GA04@'||(start_pos+length('MIN('))]),
        ('NULLIF(n.word,1)', ARRAY['GV65@'||start_pos]),
        ('COALESCE(n.word,1)', ARRAY['GV65@'||start_pos,'GV67@'||start_pos]),
        ('CASE WHEN n.word = 1 THEN n.word ELSE 1 END',
            ARRAY['GV65@'||start_pos,'GV67@'||start_pos,'GA04@'||(start_pos+length('CASE WHEN n.word '))]),
        ('CASE n.word WHEN 1 THEN n.word ELSE 1 END',
            ARRAY['GV65@'||start_pos,'GV67@'||start_pos,'GA04@'||(start_pos+length('CASE n.word WHEN '))])
    ) t(expr,sites) LOOP
        FOREACH suffix IN ARRAY ARRAY['',' NEXT RETURN v',' NEXT RETURN 1 AS k NEXT RETURN k'] LOOP
            q := prefix||item.expr||' AS v'||suffix;
            -- GA04 on the MATCH heading has a separate syntactic scope.
            IF suffix='' THEN
                syntax := ARRAY['GA04@'||strpos(q,'MATCH')];
                expected := syntax||item.sites;
            ELSE
                syntax := ARRAY['GQ20@'||strpos(q,'NEXT')];
                IF strpos(suffix,'NEXT RETURN k')>0 THEN
                    syntax := array_append(syntax,'GQ20@'||strpos(q,'NEXT RETURN k'));
                END IF;
                expected := item.sites||syntax;
            END IF;
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_compare_open')
                         ORDER BY character_position,feature_id)=expected,q;
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_compare_closed'))=syntax,q;
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=syntax,q;
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,NULL::text))=syntax,q;
        END LOOP;
    END LOOP;

    -- The first comparison is in scope even when the consumer has
    -- a same-named element. Do not assume its property declaration.
    FOREACH q IN ARRAY ARRAY[
        prefix||'n.word = 1 AS v NEXT MATCH (n:FlagProbe) RETURN COALESCE(n.word,1) AS w',
        'RETURN EXISTS { MATCH (n:FlagProbe) WHERE n.word = 1 RETURN TRUE AS ok } AS v NEXT RETURN v'
    ] LOOP
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_compare_open')
                     ORDER BY character_position)=ARRAY['GA04@'||strpos(q,'='),'GQ20@'||strpos(q,'NEXT')],q;
    END LOOP;
    q := prefix||'n.word AS v ORDER BY v NEXT RETURN v';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_compare_open')
                 ORDER BY character_position)=ARRAY['GA04@'||strpos(q,'v NEXT'),'GQ20@'||strpos(q,'NEXT')],q;

    -- Neither a later MATCH nor an explicitly switched EXISTS needs
    -- metadata for the initial graph.
    q := 'RETURN 1 AS v NEXT MATCH (n:FlagProbe) RETURN COALESCE(n.word,1) AS w';
    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q,'missing_flag_match_graph'))=ARRAY['GQ20'],q;
    q := 'RETURN EXISTS { USE flag_compare_closed MATCH (n:FlagProbe) WHERE n.word = 1 '||
         'RETURN TRUE AS ok } AS v NEXT RETURN v';
    ASSERT ARRAY(SELECT feature_id FROM gql.flag(q,'missing_flag_match_graph'))=ARRAY['GQ01','GQ20'],q;
END $flag_initial_graph_next$;

DO $flag_graph_comparison_nulls$
DECLARE
    open_graph constant text := 'flag_compare_open';
    closed_graph constant text := 'flag_compare_closed';
    source constant text := 'MATCH (n:FlagProbe) ';
    fixture record;
    q text;
    expected integer[];
BEGIN
    -- §§21.2 SR67, 22.13 CR1 and 22.14 CR1. Literal NULL and typed
    -- NULL still compare as UNKNOWN at runtime. The graph's declared
    -- property domain requires GA04 for the written comparisons.
    FOR fixture IN SELECT * FROM (VALUES
        (source||'RETURN n.word = NULL AS v','= ',ARRAY[NULL::boolean]),
        (source||'RETURN (NULL) < n.word AS v','< ',ARRAY[NULL::boolean]),
        ('MATCH (n:AbsentFlagProbe) RETURN n.word = NULL AS v','= ',ARRAY[]::boolean[]),
        (source||'WHERE NULL = n.word RETURN TRUE AS v','= ',ARRAY[]::boolean[]),
        (source||'WHERE n.word >= (NULL) RETURN TRUE AS v','>= ',ARRAY[]::boolean[]),
        (source||'RETURN CASE n.word WHEN NULL THEN TRUE ELSE FALSE END AS v','NULL THEN',ARRAY[false]),
        (source||'RETURN CASE n.word WHEN = (NULL) THEN TRUE ELSE FALSE END AS v','= ',ARRAY[false]),
        (source||'RETURN CASE NULL WHEN n.word THEN TRUE ELSE FALSE END AS v','n.word THEN',ARRAY[false]),
        (source||'RETURN (COALESCE(n,n)).word <> (NULL) AS v','<> ',ARRAY[NULL::boolean]),
        ('MATCH ()-[e:FlagArc]->() RETURN NULL = (COALESCE(e,e)).word AS v','= ',ARRAY[NULL::boolean]),
        (source||'RETURN n.word = UNKNOWN AS v','= ',ARRAY[NULL::boolean]),
        (source||'RETURN n.word = CAST(NULL AS STRING) AS v','= ',ARRAY[NULL::boolean]),
        (source||$q$RETURN COALESCE(n.word,'ant') = NULL AS v$q$,'= ',ARRAY[NULL::boolean]),
        (source||$q$RETURN (NULL) < CASE WHEN TRUE THEN n.word ELSE 'ant' END AS v$q$,'< ',ARRAY[NULL::boolean]),
        (source||'RETURN NULLIF(n.word,(NULL)) <> (NULL) AS v','<> ',ARRAY[NULL::boolean]),
        (source||$q$RETURN CASE NULL WHEN COALESCE(n.word,'ant') THEN TRUE ELSE FALSE END AS v$q$,
         'COALESCE',ARRAY[false]),
        (source||$q$RETURN CASE COALESCE(n.word,'ant') WHEN = (NULL) THEN TRUE ELSE FALSE END AS v$q$,
         '= ',ARRAY[false]),
        ($q$MATCH (n:AbsentFlagProbe) RETURN COALESCE(n.word,'ant') = (NULL) AS v$q$,'= ',ARRAY[]::boolean[]),
        ('MATCH (n:FlagBool) RETURN n.word = FALSE AS v','= ',ARRAY[false])
    ) AS cases(statement,marker,result) LOOP
        q := fixture.statement;
        expected := ARRAY[strpos(q,fixture.marker)];
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,open_graph)
            WHERE feature_id='GA04') = expected||ARRAY[1],q;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,closed_graph) WHERE feature_id='GA04')=ARRAY[1],q;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=ARRAY[1],q;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,NULL::text) WHERE feature_id='GA04')=ARRAY[1],q;
        ASSERT ARRAY(SELECT v FROM gql.request(q) t(v boolean)) IS NOT DISTINCT FROM fixture.result,q;
    END LOOP;

    FOR q,expected IN VALUES
        (source||'RETURN n.word = $arg AS v',ARRAY[1]),
        (source||'RETURN ($arg) < n.word AS v',ARRAY[1]),
        ('RETURN $arg = (NULL) AS v',ARRAY[]::integer[]),
        (source||'RETURN n.word IS NULL AS v',ARRAY[1]),
        (source||'RETURN CAST(n.word AS STRING) = (NULL) AS v',ARRAY[1]),
        ('RETURN ''ant'' = NULL AS v',ARRAY[]::integer[]),
        ('RETURN NULL = NULL AS v',ARRAY[]::integer[])
    LOOP
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,open_graph) WHERE feature_id='GA04')=expected,q;
    END LOOP;
    q := source||'RETURN (CASE WHEN TRUE THEN 1 ELSE ''ant'' END) = NULL AS v';
    expected := ARRAY[strpos(q,'= ')];
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q,open_graph) WHERE feature_id='GA04') = expected||ARRAY[1],q;
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04') = expected||ARRAY[1],q;

    -- §24.3. NULL in implicit comparisons adds no GA04 flag.
    q := source||'RETURN NULLIF(n.word,(NULL)) IS NOT NULL AS v';
    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,open_graph) ORDER BY 1)
           =ARRAY['GA04@1','GV65@'||strpos(q,'NULLIF')],q;
    ASSERT (SELECT v IS TRUE FROM gql.request(q) t(v boolean)),q;
    q := 'MATCH (:FlagProbe {word:NULL}) RETURN TRUE AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(q,open_graph)),q;
    ASSERT NOT EXISTS (SELECT FROM gql.request(q) t(v boolean)),q;
    PERFORM gql.request('SESSION RESET GRAPH');
END $flag_graph_comparison_nulls$;

-- §§20.9 SR 8 c), 22.13 and 22.14 CR 1. Distinguish the initial
-- pattern's GA04 from the comparison against an open property.
DO $extremum_comparison_flags$
DECLARE
    source record;
    item record;
    fn text;
    arg text;
    agg text;
    peer text;
    q text;
    flags text[];
    result boolean[];
    n int := 0;
BEGIN
    PERFORM gql.request('SESSION SET GRAPH flag_compare_open');
    FOR source IN SELECT * FROM (VALUES
            ('MATCH (n:FlagProbe) ','n.word',1),
            ('MATCH (n:AbsentFlagProbe) ','n.word',0),
            ('MATCH (n:FlagProbe) ','(n).word',1),
            ('MATCH ()-[e:FlagArc]->() ','e.word',1)
    ) s(prefix,property,rows) LOOP
        FOREACH fn IN ARRAY ARRAY['MIN','MAX'] LOOP
            FOREACH arg IN ARRAY ARRAY['NULL','(NULL)','ALL NULL','DISTINCT (NULL)','UNKNOWN'] LOOP
                agg := fn||'('||arg||')';
                peer := source.property;
                FOR item IN SELECT * FROM (VALUES
                        ('# = @','= ',NULL::boolean),('@ <> #','<> ',NULL),
                        ('# < @','< ',NULL),('@ >= #','>= ',NULL),
                        ('CASE # WHEN @ THEN TRUE ELSE FALSE END',peer||' THEN',false),
                        ('CASE @ WHEN = # THEN TRUE ELSE FALSE END','= ',false)
                ) t(body,marker,answer) LOOP
                    q := source.prefix||'RETURN '||replace(replace(item.body,'#',agg),'@',peer)||' AS v';
                    flags := ARRAY['GA04@1','GA04@'||strpos(q,item.marker)];
                    ASSERT ARRAY(SELECT feature_id||'@'||character_position
                                 FROM gql.flag(q,'flag_compare_open') ORDER BY character_position)=flags,q;
                    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
                    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,NULL::text))=ARRAY['GA04@1'],q;
                    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_compare_closed'))=ARRAY['GA04@1'],q;
                    result := ARRAY(SELECT v FROM gql.request(q) t(v boolean));
                    ASSERT result IS NOT DISTINCT FROM CASE WHEN source.rows=0 THEN ARRAY[]::boolean[]
                                                           ELSE ARRAY[item.answer] END,q;
                    n := n+1;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=240,n;
    PERFORM gql.request('SESSION RESET GRAPH');

    -- A mixed CASE has the same incompatible pair with no graph in
    -- scope. Keep both feature flags on the CASE, even at a shared offset.
    FOREACH peer IN ARRAY ARRAY['CASE WHEN TRUE THEN TRUE ELSE 1 END',
                               'CASE WHEN FALSE THEN TRUE ELSE 1 END'] LOOP
        FOREACH fn IN ARRAY ARRAY['MIN(#)','MAX(#)','MIN(DISTINCT #)'] LOOP
            FOREACH arg IN ARRAY ARRAY['NULL','(NULL)'] LOOP
                agg := replace(fn,'#',arg);
                FOR item IN SELECT * FROM (VALUES
                        ('# = @','= '),('@ = #','= '),('# < @','< '),('@ > #','> '),
                        ('CASE # WHEN @ THEN TRUE ELSE FALSE END',peer),
                        ('CASE @ WHEN = # THEN TRUE ELSE FALSE END','= ')
                ) t(body,marker) LOOP
                    q := 'RETURN '||replace(replace(item.body,'#',agg),'@',peer)||' AS v';
                    flags := ARRAY(SELECT id||'@'||strpos(q,token) FROM (VALUES
                        ('GA04',item.marker),('GV65',peer),('GV67',peer)
                    ) f(id,token) ORDER BY strpos(q,token),id);
                    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q)
                                 ORDER BY character_position,feature_id)=flags,q;
                    ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_compare_open')
                                 ORDER BY character_position,feature_id)=flags,q;
                    n := n+1;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=312,n;
END $extremum_comparison_flags$;

-- §§20.7, 20.9 SR 8 c), 22.13 and 22.14. Only the result positions
-- of a choice constrain the declaration compared outside it.
DO $null_choice_comparisons$
DECLARE
    peer text;
    fn text;
    arg text;
    item record;
    q text;
    marked text;
    pos integer;
    site integer;
    n integer := 0;
    other integer[];
    expected integer[];
BEGIN
    FOREACH peer IN ARRAY ARRAY['n.word','CASE WHEN TRUE THEN TRUE ELSE 1 END',
        'CASE WHEN FALSE THEN TRUE ELSE 1 END','CASE WHEN TRUE THEN TRUE ELSE UNKNOWN END'] LOOP
        FOREACH fn IN ARRAY ARRAY['#','MIN(#)','MAX(ALL #)','MIN(DISTINCT #)'] LOOP
            FOREACH arg IN ARRAY ARRAY['COALESCE(NULL,NULL)','COALESCE(NULL,(NULL),NULL)',
                'NULLIF(NULL,1)','NULLIF(NULL,TRUE)','COALESCE(NULLIF(NULL,1),NULL)',
                'NULLIF(COALESCE(NULL,NULL),1)','CASE WHEN TRUE THEN (NULL) ELSE NULL END',
                'CASE 1 WHEN 1 THEN NULL ELSE (NULL) END'] LOOP
                FOR item IN SELECT * FROM (VALUES
                    ('# ~= @'),('@ ~<> #'),('# ~< @'),('@ ~>= #'),
                    ('CASE # WHEN ~@ THEN TRUE ELSE FALSE END'),
                    ('CASE @ WHEN ~= # THEN TRUE ELSE FALSE END'),
                    ('~NULLIF(#,@) IS NULL')
                ) t(body) LOOP
                    marked := CASE WHEN peer='n.word' THEN 'MATCH (n:FlagProbe) ' ELSE '' END ||
                        'RETURN '||replace(replace(item.body,'#',replace(fn,'#',arg)),'@',peer)||' AS v';
                    pos := strpos(marked,'~');
                    q := replace(marked,'~','');
                    site := CASE WHEN item.body LIKE '~NULLIF%' OR peer LIKE '%UNKNOWN%' THEN NULL ELSE pos END;
                    other := CASE WHEN peer='n.word' THEN ARRAY[1] ELSE ARRAY[]::integer[] END;
                    expected := CASE WHEN site IS NULL THEN other ELSE other||site END;
                    IF peer<>'n.word' THEN other := expected; END IF;
                    ASSERT ARRAY(SELECT character_position::integer FROM gql.flag(q)
                                 WHERE feature_id='GA04' ORDER BY 1)=other,q;
                    ASSERT ARRAY(SELECT character_position::integer FROM gql.flag(q,'flag_compare_open')
                                 WHERE feature_id='GA04' ORDER BY 1)=expected,q;
                    ASSERT ARRAY(SELECT character_position::integer FROM gql.flag(q,'flag_compare_closed')
                                 WHERE feature_id='GA04' ORDER BY 1)=other,q;
                    n := n+1;
                END LOOP;
            END LOOP;
        END LOOP;
    END LOOP;
    ASSERT n=896,n;
END $null_choice_comparisons$;

-- §21.2 SR67. A direct NULL can take a numeric comparison context.
-- After RETURN, compare the published ID085 declaration instead.
DO $published_null_comparisons$
DECLARE
    arg text;
    fixture record;
    marked text;
    q text;
    expected integer[];
BEGIN
    FOREACH arg IN ARRAY ARRAY['NULL','(NULL)','COALESCE(NULL,NULL)','NULLIF(NULL,NULL)',
        'NULLIF(NULL,1)','CASE WHEN TRUE THEN (NULL) ELSE (NULL) END','MIN(NULL)','MAX((NULL))'] LOOP
        FOR fixture IN SELECT * FROM (VALUES
            ('RETURN 1 = # AS v'),
            ('RETURN 1 AS x, # AS y ORDER BY x, y'),
            ('RETURN 1 AS x, # AS y ORDER BY x = NULL'),
            ('RETURN 1 AS x, # AS y ORDER BY x ~= y'),
            ('RETURN DISTINCT 1 AS x, # AS y ORDER BY y ~< x'),
            ('RETURN 1 AS x, # AS y NEXT RETURN (x) ~<> (y) AS v'),
            ('RETURN 1 AS x, # AS y NEXT RETURN CASE x WHEN ~y THEN TRUE ELSE FALSE END AS v'),
            ('RETURN # AS y NEXT RETURN y AS z NEXT RETURN z ~>= 1 AS v'),
            ('RETURN # AS y NEXT RETURN y = TRUE AS v')
        ) f(body) LOOP
            marked := replace(fixture.body,'#',arg);
            q := replace(marked,'~','');
            expected := CASE WHEN strpos(marked,'~') > 0 THEN ARRAY[strpos(marked,'~')]
                             ELSE ARRAY[]::integer[] END;
            ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=expected,q;
            ASSERT ARRAY(SELECT character_position FROM gql.flag(q,'flag_compare_open')
                         WHERE feature_id='GA04')=expected,q;
        END LOOP;
        q := 'RETURN '||arg||' AS y NEXT RETURN y = TRUE AS v';
        ASSERT (SELECT count(*)=1 AND count(v)=0 FROM gql.request(q) t(v boolean)),q;
        q := 'RETURN '||arg||' AS y NEXT RETURN y = 1 AS v';
        BEGIN
            PERFORM v FROM gql.request(q) t(v boolean);
            RAISE EXCEPTION 'accepted incompatible published types in %',q;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            ASSERT SQLERRM='GQL comparison operands have incompatible types',q;
        END;
    END LOOP;
    FOREACH arg IN ARRAY ARRAY['CAST(NULL AS INT)','NULLIF(1,NULL)','COALESCE(NULL,1)'] LOOP
        q := 'RETURN '||arg||' AS y NEXT RETURN y = 1 AS v';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id='GA04'),q;
    END LOOP;
    q := 'RETURN CAST(NULL AS BOOL) AS y NEXT RETURN y = 1 AS v';
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=ARRAY[strpos(q,'=')],q;
END $published_null_comparisons$;
SELECT gql.request('DROP GRAPH flag_compare_open DROP GRAPH flag_compare_closed');

-- §§20.9 SR8b and 22.14 CR1. MIN and MAX compare the declared
-- operand domain even when the input is empty or contains only strings.
BEGIN;
DO $flag_extrema_operands$
DECLARE
    open_graph constant text := 'flag_extrema_open';
    closed_graph constant text := 'flag_extrema_closed';
    source constant text := 'MATCH (n:FlagProbe) RETURN ';
    fixture record;
    q text;
    label text;
    operand text;
    low_word text;
    high_word text;
BEGIN
    PERFORM gql.request('CREATE GRAPH flag_extrema_open ANY');
    PERFORM gql.request('CREATE GRAPH flag_extrema_closed { (:FlagProbe {word STRING(12)}) }');
    PERFORM gql.request($gql$USE flag_extrema_open INSERT (:FlagProbe {word:'zebra'}), (:FlagProbe {word:'ant'})$gql$);

    FOR fixture IN SELECT * FROM (VALUES
        (source||'MIN(n.word) AS lo','n.word'),
        (source||'MAX(DISTINCT (n).word) AS hi','(n).word'),
        (source||'MIN(ALL (COALESCE(n,n)).word) AS lo','(COALESCE'),
        ('MATCH (n:AbsentProbe) RETURN MAX(n.word) AS hi','n.word'),
        ('MATCH ()-[e:AbsentEdge]->() RETURN MIN((e.word)) AS lo','(e.word)'),
        (source||'CASE WHEN FALSE THEN MIN(n.word) ELSE ''other'' END AS lo','n.word')
    ) cases(query,operand) LOOP
        q := fixture.query;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,open_graph) WHERE feature_id='GA04') =
            ARRAY[strpos(q,fixture.operand),1],q;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,closed_graph) WHERE feature_id='GA04')=ARRAY[1],q;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=ARRAY[1],q;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,NULL::text) WHERE feature_id='GA04')=ARRAY[1],q;
    END LOOP;

    q := source||'COUNT(*) AS c ORDER BY MAX((n.word))';
    ASSERT strpos(q,'(n.word)') = ANY(ARRAY(SELECT character_position FROM gql.flag(q,open_graph)
        WHERE feature_id='GA04')),q;

    q := 'RETURN MAX(CASE WHEN TRUE THEN ''ant'' ELSE FALSE END) AS hi';
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04') =
        ARRAY[strpos(q,'CASE')],q;
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q,open_graph) WHERE feature_id='GA04') =
        ARRAY[strpos(q,'CASE')],q;

    FOR fixture IN SELECT * FROM (VALUES
        (source||'MIN(CAST(n.word AS STRING(12))) AS lo,MAX(''zebra'') AS hi',ARRAY[1]),
        (source||'MIN(CAST((n.word) AS STRING(12))) AS lo,MAX((CAST(n.word AS STRING))) AS hi',ARRAY[1]),
        (source||'MIN((LET w TYPED STRING = n.word IN w END)) AS lo',ARRAY[1]),
        (source||'MAX(n.word IS TRUE) AS hi,COUNT(DISTINCT n.word) AS c',ARRAY[1]),
        ('USE flag_extrema_closed '||source||'MIN((n.word)) AS lo,MAX((n.word)) AS hi',ARRAY[]::integer[])
    ) AS cases(statement,heading) LOOP
        q := fixture.statement;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,open_graph) WHERE feature_id='GA04')=fixture.heading,q;
    END LOOP;

    FOREACH label IN ARRAY ARRAY['FlagProbe','AbsentProbe'] LOOP
        -- Grouping the source or the value leaves the declared IV011
        -- operand domain intact, including with multiple wrappers.
        FOREACH operand IN ARRAY ARRAY['n.word','(n).word','(n.word)','((n.word))'] LOOP
            q := format('MATCH (n:%1$s) RETURN MIN(ALL %2$s) AS lo,MAX(DISTINCT %2$s) AS hi GROUP BY ()',label,operand);
            ASSERT ARRAY(SELECT character_position FROM gql.flag(q,open_graph)
                WHERE feature_id='GA04' ORDER BY character_position) =
                ARRAY[1,strpos(q,'MIN(ALL ')+length('MIN(ALL '),strpos(q,'MAX(DISTINCT ')+length('MAX(DISTINCT ')],q;
            ASSERT ARRAY(SELECT character_position FROM gql.flag(q,closed_graph) WHERE feature_id='GA04')=ARRAY[1],q;
            ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04')=ARRAY[1],q;
            SELECT convert_from((gql.unpack_property_scalar(v.lo)).utf8,'UTF8'),
                   convert_from((gql.unpack_property_scalar(v.hi)).utf8,'UTF8') INTO STRICT low_word,high_word
            FROM gql.request('USE '||open_graph||' '||q) v(lo gql.property_scalar,hi gql.property_scalar);
            IF label = 'FlagProbe' THEN
                ASSERT ROW(low_word,high_word) IS NOT DISTINCT FROM ROW('ant','zebra'),q;
            ELSE
                ASSERT ROW(low_word,high_word) IS NULL,q;
            END IF;
        END LOOP;
    END LOOP;
END $flag_extrema_operands$;
ROLLBACK;

-- §§14.11 SR11, 16.17 SR1 and 20.9 SR8. Implicit grouping must
-- preserve the domain of each published alias at both written sites.
BEGIN;
DO $aggregate_alias_order$
DECLARE
    src text;
    quantifier text;
    expr text;
    extra text;
    q text;
    heading int[];
    sites int[];
    actual text[];
    expected text[];
BEGIN
    PERFORM gql.request('CREATE GRAPH alias_open ANY');
    PERFORM gql.request('CREATE GRAPH alias_closed { (:FlagProbe {word STRING(12)}) }');
    PERFORM gql.request($gql$USE alias_open INSERT (:FlagProbe {word:'x'}), (:FlagProbe {word:'y'})$gql$);

    FOREACH src IN ARRAY ARRAY['MATCH (p:FlagProbe)','MATCH (p:Absent)','OPTIONAL MATCH (p:Absent)'] LOOP
    FOREACH quantifier IN ARRAY ARRAY['','DISTINCT '] LOOP
    FOREACH expr IN ARRAY ARRAY['p.word','MIN(p.word)','MAX((p.word))','MIN((p).word)',
                                 'MIN(CASE WHEN TRUE THEN p.word ELSE NULL END)',
                                 'MIN(CAST(p.word AS STRING(12)))'] LOOP
    FOREACH extra IN ARRAY ARRAY['',',COUNT(*) AS cnt'] LOOP
        q := src||' RETURN '||quantifier||expr||' AS v'||extra||' ORDER BY v DESC,v ASC';
        heading := ARRAY[strpos(q,'MATCH')];
        sites := heading;
        IF expr NOT LIKE '%CAST%' THEN
            sites := ARRAY[strpos(q,'ORDER BY v')+9,strpos(q,',v ASC')+1] || heading;
            IF expr <> 'p.word' THEN
                sites := ARRAY[strpos(q,expr)+4] || sites;
            END IF;
        END IF;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,'alias_open') WHERE feature_id='GA04') = sites,q;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,'alias_closed') WHERE feature_id='GA04') = heading,q;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id='GA04') = heading,q;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,NULL::text) WHERE feature_id='GA04') = heading,q;

        q := 'USE alias_open '||q;
        IF extra = '' THEN
            IF expr LIKE '%CAST%' THEN
                actual := ARRAY(SELECT v FROM gql.request(q) t(v text));
            ELSE
                actual := ARRAY(SELECT convert_from((gql.unpack_property_scalar(v)).utf8,'UTF8')
                                FROM gql.request(q) t(v gql.property_scalar));
            END IF;
        ELSE
            IF expr LIKE '%CAST%' THEN
                actual := ARRAY(SELECT coalesce(v,'?')||cnt FROM gql.request(q) t(v text,cnt bigint));
            ELSE
                actual := ARRAY(SELECT coalesce(convert_from((gql.unpack_property_scalar(v)).utf8,'UTF8'),'?')||cnt
                                FROM gql.request(q) t(v gql.property_scalar,cnt bigint));
            END IF;
        END IF;
        expected := CASE WHEN src = 'MATCH (p:Absent)' THEN ARRAY[]::text[]
                         WHEN src LIKE 'OPTIONAL%' THEN ARRAY[CASE WHEN extra <> '' THEN '?1' END]
                         WHEN extra = '' THEN ARRAY['y','x'] ELSE ARRAY['y1','x1'] END;
        ASSERT actual IS NOT DISTINCT FROM expected,q;
    END LOOP;
    END LOOP;
    END LOOP;
    END LOOP;
END $aggregate_alias_order$;
ROLLBACK;

-- §§16.17 SR1 and 20.11 SR3. Parentheses and same-kind fixed
-- reference choices keep the open property comparison domain.
BEGIN;
DO $computed_property$
DECLARE
    source constant text := 'MATCH (a:First196)-[e:Left196]->(b:Middle196)-[f:Right196]->(c:Last196) ';
    fixture record;
    mode text;
    q text;
    expected integer[];
    observed integer[];
    words text[];
BEGIN
    PERFORM gql.request('CREATE GRAPH flag_property196 ANY');
    PERFORM gql.request('CREATE GRAPH flag_property_closed196 { (:First196 {word STRING, choose BOOL}) }');
    PERFORM gql.request('SESSION SET GRAPH flag_property196');
    PERFORM gql.request($gql$INSERT
        (:First196 {word:'zebra',choose:TRUE})-[:Left196 {word:'zebra'}]->(:Middle196 {word:'bat'})-[:Right196 {word:'cat'}]->(:Last196),
        (:First196 {word:'yak',choose:FALSE})-[:Left196 {word:'elk'}]->(:Middle196 {word:'ant'})-[:Right196 {word:'ant'}]->(:Last196)$gql$);

    FOR fixture IN
        SELECT expr, sorted FROM (VALUES
            ('a.word', ARRAY['yak','zebra']),
            ('(a).word', ARRAY['yak','zebra']),
            ('((a)).word', ARRAY['yak','zebra']),
            ('(e).word', ARRAY['elk','zebra']),
            ('(CASE WHEN a.choose IS TRUE THEN a ELSE b END).word', ARRAY['ant','zebra']),
            ('(CASE WHEN a.choose IS TRUE THEN e ELSE f END).word', ARRAY['ant','zebra']),
            ('(COALESCE(a,b)).word', ARRAY['yak','zebra']),
            ('(COALESCE(e,f)).word', ARRAY['elk','zebra']),
            ('(CASE WHEN a.choose IS TRUE THEN a END).word', ARRAY['zebra',NULL]),
            ('(COALESCE(CASE WHEN a.choose IS TRUE THEN a END,b)).word', ARRAY['ant','zebra'])
        ) x(expr, sorted)
    LOOP
        FOREACH mode IN ARRAY ARRAY['input','alias'] LOOP
            q := source || CASE mode WHEN 'input'
                THEN 'ORDER BY '||fixture.expr||' RETURN '||fixture.expr||' AS key_word'
                ELSE 'RETURN '||fixture.expr||' AS key_word ORDER BY key_word' END;
            expected := ARRAY[strpos(q,'ORDER BY ')+length('ORDER BY '),1];
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q))=ARRAY['GA04@1'],q;
            observed := ARRAY(SELECT character_position FROM gql.flag(q,'flag_property196')
                WHERE feature_id='GA04');
            ASSERT observed = expected, format('%s expected %s got %s',q,expected,observed);
            ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(q,'flag_property_closed196'))=ARRAY['GA04@1'],q;
            SELECT array_agg(convert_from((gql.unpack_property_scalar(key_word)).utf8,'UTF8') ORDER BY pos)
            INTO words FROM ROWS FROM (gql.request(q) AS (key_word gql.property_scalar))
                WITH ORDINALITY AS t(key_word,pos);
            ASSERT words IS NOT DISTINCT FROM fixture.sorted,
                format('%s expected %s got %s',q,fixture.sorted,words);
        END LOOP;
    END LOOP;
    -- A property read after a null-complemented MATCH still declares IV011.
    q := 'MATCH (a:First196) OPTIONAL MATCH (a)-[e:Absent196]->(b)
          RETURN (COALESCE(b,a)).word AS key_word ORDER BY key_word';
    expected := ARRAY[strpos(q,'ORDER BY ')+length('ORDER BY ')];
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q,'flag_property196')
        WHERE feature_id='GA04') = expected,q;
    SELECT array_agg(convert_from((gql.unpack_property_scalar(key_word)).utf8,'UTF8') ORDER BY pos)
    INTO words FROM ROWS FROM (gql.request(q) AS (key_word gql.property_scalar)) WITH ORDINALITY AS t(key_word,pos);
    ASSERT words IS NOT DISTINCT FROM ARRAY['yak','zebra'],q;

    FOR fixture IN SELECT * FROM (VALUES
        (source||'RETURN CAST((a).word AS STRING) AS key_word ORDER BY key_word',ARRAY[1]),
        (source||'RETURN (COALESCE(a,$other)).word AS key_word ORDER BY key_word',ARRAY[1]),
        (source||'RETURN LET x TYPED STRING = (a).word IN x END AS key_word ORDER BY key_word',ARRAY[1]),
        (source||'RETURN LET x TYPED STRING = CASE WHEN TRUE THEN
            (CASE WHEN a.choose IS TRUE THEN a ELSE b END).word END IN x END AS key_word ORDER BY key_word',ARRAY[1]),
        ('USE flag_property_closed196 MATCH (a:First196) RETURN (a).word AS key_word ORDER BY key_word',ARRAY[]::integer[])
    ) AS cases(statement,heading) LOOP
        q := fixture.statement;
        -- The initializer combines IV011 before the typed LET converts
        -- it. Its result does not change the domain of the ordering key.
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,'flag_property196') WHERE feature_id='GV65')
            = CASE WHEN strpos(q,'= CASE')>0 THEN ARRAY[strpos(q,'CASE')] ELSE ARRAY[]::integer[] END,q;
        ASSERT ARRAY(SELECT feature_id FROM gql.flag(q,'flag_property196') WHERE feature_id<>'GV65') =
            ARRAY(SELECT feature_id FROM gql.flag(q)),q;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(q,'flag_property196') WHERE feature_id='GA04')=fixture.heading,q;
    END LOOP;
    -- A folded LET with known heterogeneous arms has an unconditional
    -- GA04. The second key needs the open-graph argument.
    q := source||'RETURN LET v TYPED ANY<BOOL | STRING> =
        CASE WHEN TRUE THEN TRUE ELSE ''ant'' END IN v END AS mixed_key,
        (a).word AS key_word ORDER BY mixed_key,key_word';
    expected := ARRAY[strpos(q,'ORDER BY ')+length('ORDER BY '),1];
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q)
        WHERE feature_id='GA04') = expected,q;
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q,'flag_property_closed196')
        WHERE feature_id='GA04') = expected,q;
    ASSERT ARRAY(SELECT character_position FROM gql.flag(q,'flag_property196')
        WHERE feature_id='GA04' ORDER BY character_position) =
        ARRAY[1,expected[1],strpos(q,',key_word')+1],q;

    PERFORM gql.request('SESSION RESET GRAPH');
END $computed_property$;
ROLLBACK;

-- §§16.17 SR1 and 20.7 SR5. A WHERE restriction preserves the
-- declared property domain. A CASE condition does not type its result.
BEGIN;
DO $order_declared_flow$
DECLARE
    active bool;
    args gql.parameter[];
    stmt text;
    words text[];
BEGIN
    PERFORM gql.request('CREATE GRAPH declared_order197 ANY');
    PERFORM gql.request('SESSION SET GRAPH declared_order197');
    PERFORM gql.request($gql$INSERT
        (:OrderProbe197 {word:'zebra',keep:TRUE}), (:OrderProbe197 {word:'ant',keep:TRUE}),
        (:OrderProbe197 {word:FALSE,keep:FALSE})$gql$);
    FOREACH active IN ARRAY ARRAY[true,false] LOOP
        args := ARRAY[ROW('enabled',gql.pack_property_scalar(active))::gql.parameter];
        stmt := 'MATCH (n:OrderProbe197) WHERE n.keep IS TRUE AND $enabled IS TRUE
                 RETURN n.word AS word_key ORDER BY word_key';
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(stmt))=ARRAY['GA04@1'],stmt;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(stmt,'declared_order197')
            WHERE feature_id='GA04') = ARRAY[strpos(stmt,'ORDER BY ')+length('ORDER BY '),1],stmt;
        SELECT array_agg(convert_from((gql.unpack_property_scalar(word_key)).utf8,'UTF8') ORDER BY pos)
        INTO words FROM ROWS FROM (gql.request(stmt,args) AS (word_key gql.property_scalar))
            WITH ORDINALITY AS t(word_key,pos);
        ASSERT words IS NOT DISTINCT FROM CASE WHEN active THEN ARRAY['ant','zebra'] ELSE NULL END,stmt;

        stmt := 'MATCH (n:OrderProbe197) RETURN CASE WHEN n.keep IS TRUE AND $enabled IS TRUE
                 THEN ''shown'' ELSE ''hidden'' END AS key_value ORDER BY key_value';
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(stmt,'declared_order197'))=ARRAY['GA04@1'],stmt;
        SELECT array_agg(key_value ORDER BY pos) INTO words
        FROM ROWS FROM (gql.request(stmt,args) AS (key_value text)) WITH ORDINALITY AS t(key_value,pos);
        ASSERT words IS NOT DISTINCT FROM
            CASE WHEN active THEN ARRAY['hidden','shown','shown'] ELSE ARRAY['hidden','hidden','hidden'] END,stmt;
    END LOOP;
    PERFORM gql.request('SESSION RESET GRAPH');
END $order_declared_flow$;
ROLLBACK;

-- §§14.10 SR4(c) and 19.3 SR2. A terminal comparison must use the
-- current RETURN column, even when NEXT supplied a same-named field.
DO $terminal_sort_next_alias$
DECLARE
    fixture record;
    expected integer[];
BEGIN
    FOR fixture IN SELECT * FROM (VALUES
        ($q$RETURN FALSE AS x NEXT RETURN 's' AS x ORDER BY x = 's'$q$, ' = ', false),
        ($q$RETURN 's' AS x NEXT RETURN FALSE AS x ORDER BY x = 's'$q$, ' = ', true),
        ($q$RETURN FALSE AS a NEXT RETURN a AS b NEXT RETURN b AS x ORDER BY x = 's'$q$, ' = ', true),
        ($q$RETURN FALSE AS x NEXT RETURN CASE WHEN x IS FALSE THEN 's' ELSE 't' END AS x ORDER BY x = 's'$q$,
         ' = ', false),
        ($q$RETURN FALSE AS x NEXT RETURN RECORD {word:'s'} AS x ORDER BY x.word = TRUE$q$, ' = ', true),
        ($q$RETURN RECORD {word:FALSE} AS x NEXT RETURN RECORD {word:'s'} AS x ORDER BY x.word < 't'$q$,
         ' < ', false),
        ($q$RETURN FALSE AS x NEXT RETURN 's' AS x ORDER BY MIN(x = 's')$q$, ' = ', true),
        ($q$RETURN FALSE AS x NEXT RETURN DISTINCT 's' AS v ORDER BY x = 's'$q$, ' = ', false)
    ) AS cases(statement, token, needs_ga04) LOOP
        expected := CASE WHEN fixture.needs_ga04 THEN ARRAY[strpos(fixture.statement,fixture.token) + 1]
                         ELSE ARRAY[]::integer[] END;
        ASSERT ARRAY(SELECT character_position FROM gql.flag(fixture.statement) WHERE feature_id = 'GA04')
            = expected,fixture.statement;
    END LOOP;

    ASSERT (SELECT count(*)=1 AND bool_and(x='s') FROM gql.request(
        $q$RETURN FALSE AS x NEXT RETURN 's' AS x ORDER BY x = 's'$q$) t(x text));
END $terminal_sort_next_alias$;

RESET pg_gql.allow_double_minus_comments;
RESET pg_gql.allow_long_identifiers;
DROP EXTENSION pg_gql;
SELECT 'flag positions checked';
