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
        ('G039@12 G080@10 G081@12', $q$MATCH (a)-/<KNOWS/-(b) RETURN a AS a, b AS b$q$),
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
        ('G082@12', $q$MATCH (a)-/-KNOWS/->(b) RETURN a AS a, b AS b$q$),
        ('G100@18', $q$MATCH (n) RETURN ELEMENT_ID(n) AS id$q$),
        ('G110@56 G112@74 G113@119 G114@143 G115@158 GF12@188 GF13@242 GQ19@24', $q$MATCH p = (a)-[e]->(b) YIELD a, e, b, p FILTER WHERE e IS DIRECTED AND a IS SOURCE OF e AND b IS DESTINATION OF e AND ALL_DIFFERENT(a, b) AND SAME(a, a) AND PROPERTY_EXISTS(a, id) RETURN CARDINALITY(p) AS c1, CARDINALITY(ELEMENTS(p)) AS c2, SIZE(NODES(p)) AS s1, SIZE(EDGES(p)) AS s2, CARDINALITY([1, 2, 3]) AS c3, SIZE(LIST[1, 2]) AS s3$q$),
        ('GA01@8', $q$RETURN INFINITY AS inf, -INFINITY AS ninf, NAN AS nan_val$q$),
        ('GA03@40', $q$MATCH (n) RETURN n.val AS p ORDER BY p NULLS FIRST LIMIT 1$q$),
        ('GA04@8', $q$RETURN [1, 2] = [1, 2] AS eq, [1, 2] <> [1, 3] AS ne, {a: 1} = RECORD {a: 1} AS req$q$),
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
        ('GH02@10', $q$MATCH (a)~[e1]~(b)<~[e2]~(c)~[e3]~>(d), (a)~(b)<~(c)~>(d) RETURN a AS a$q$),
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
        ('GQ24@122', $q$LET x = 1, y = x + 2 FOR z IN [10, 20] WITH ORDINALITY ord RETURN y + z + ord AS v UNION ALL FOR item IN ['a', 'b'] WITH OFFSET off RETURN off AS v$q$),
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
RESET pg_gql.allow_double_minus_comments;
RESET pg_gql.allow_long_identifiers;
DROP EXTENSION pg_gql;
SELECT 'flag positions checked';
