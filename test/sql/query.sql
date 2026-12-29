-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = error;
SET plpgsql.check_asserts = on;
CREATE EXTENSION pg_gql;
SET search_path = public, gql;
DO $$
DECLARE
    statement_text constant text :=
        '/* ' || chr(26085) ||
        ' */ MATCH (n) RETURN EXISTS { RETURN GRAPH_ID(n) AS id LIMIT 1 } AS present SKIP 0';
BEGIN
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position) =
                   ARRAY['GA04', 'PGGQL_GRAPH_ID', 'GQ13', 'GQ12']
                   AND array_agg(character_position ORDER BY character_position) =
                   ARRAY[strpos(statement_text, 'MATCH'), strpos(statement_text, 'GRAPH_ID'), strpos(statement_text, 'LIMIT'),
                         strpos(statement_text, 'SKIP')]
            FROM gql.flag(statement_text)),
        'flags include nested occurrences and report one-based character rather than byte positions';
    ASSERT (SELECT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(q)
                         ORDER BY character_position) =
                   ARRAY['GA04@' || strpos(q, 'MATCH'),
                         'PGGQL_DELIMITED_VARIABLE@' || strpos(q, '`GRAPH_ID`'),
                         'PGGQL_DELIMITED_VARIABLE@' || (strpos(q, 'RETURN `GRAPH_ID`') + length('RETURN '))]
            FROM (VALUES ($gql$/* 前 */ MATCH (`GRAPH_ID`)
                RETURN `GRAPH_ID`, 'LIMIT 1' AS note /* GRAPH_ID(fake) */$gql$)) AS input(q)),
        'only the variable declaration and reference are flagged, not the quoted builtin name or comment';
    ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                   AND character_position = strpos(q, 'MATCH'))
            FROM (VALUES ($gql$
                MATCH (n:`LIMIT`) RETURN n.`GRAPH_ID` AS `MATCH`, "LIMIT 1" AS note, $`p name` AS arg
            $gql$)) AS input(q), LATERAL gql.flag(q)),
        'delimited labels, properties, aliases and parameters remain standard apart from the heading flag';
    ASSERT (SELECT bool_and(actual = expected)
            FROM (VALUES
                ('MATCH (n)' || repeat('-[e]-(n)', 129) || ' RETURN n', ARRAY['GA04@1']),
                ('MATCH (n)' || repeat(', (n)', 128) || ' RETURN n', ARRAY['GA04@1']),
                (repeat('MATCH (n) ', 129) || 'RETURN n', ARRAY['GA04@1']),
                ('RETURN EXISTS { (n)' || repeat('-[e]-(n)', 129) || ' } AS hit', ARRAY[]::text[])
            ) AS source(q, expected),
            LATERAL (SELECT COALESCE(array_agg(feature_id || '@' || character_position
                                               ORDER BY character_position, feature_id),
                                     ARRAY[]::text[]) AS actual
                     FROM gql.flag(q)) AS flags),
        'fixed syntax can be inspected beyond the execution width, with exact heading flags';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id) =
                   ARRAY['GA09', 'G004', 'GA09']
            FROM (VALUES ('MATCH ' || repeat('(), ', 129) || 'p = () MATCH (n) RETURN n')) AS input(q),
                 LATERAL gql.flag(q)),
        'named paths past 128 patterns still participate in the flagger working scope';
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN SESSION_USER AS actor')),
        'session authorization is a mandatory value specification';
    ASSERT NOT EXISTS (
        SELECT FROM (VALUES
            ('/* 前 */ sEsSiOn /* separator */ cLoSe', 'sEsSiOn', ARRAY['GS18']),
            ($gql$RETURN 'SESSION CLOSE' AS marker /* SESSION CLOSE */ SeSSiOn CLOSE;$gql$,
             'SeSSiOn', ARRAY['GS18', 'PGGQL_TRAILING_SEMICOLON']),
            ('CREATE GRAPH `前` ANY DROP GRAPH `前` SESSION CLOSE',
             'SESSION', ARRAY['GC04', 'GG01', 'GC04', 'GS18'])
        ) AS cases(q, marker, features)
        WHERE ARRAY(SELECT feature_id FROM gql.flag(q) ORDER BY character_position, feature_id)
              IS DISTINCT FROM features
           OR ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id = 'GS18')
              IS DISTINCT FROM ARRAY[strpos(q, marker)]),
        'Cor. 1 flags actual SESSION CLOSE commands at SESSION in standalone, read, and catalog programs';
    ASSERT (SELECT array_agg(feature_id) = ARRAY['PGGQL_TRAILING_SEMICOLON']
                   AND array_agg(character_position) = ARRAY[min(strpos(q, '};') + 1)]
            FROM (VALUES ($gql$/* 前; */ { RETURN ';' AS marker }; /* after; */$gql$)) AS input(q),
                 LATERAL gql.flag(q)),
        'only the trailing semicolon in a wrapped query is flagged, at its character position';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'PGGQL_TRAILING_SEMICOLON') = ARRAY[length(q)]
            FROM (VALUES ('CREATE GRAPH `前` ANY DROP GRAPH `前`;')) AS input(q)),
        'catalog sequences flag only the statement terminator, not the clause boundaries';
    ASSERT (SELECT marker = '";"'::jsonb
            FROM gql.query(NULL, $gql${ RETURN ';' AS marker };$gql$) AS r(marker jsonb)),
        'a trailing semicolon remains executable';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position) =
                   ARRAY['GA09', 'G004', 'GA05', 'GV19', 'GA05', 'G100', 'GF04']
                   AND array_agg(character_position ORDER BY character_position) =
                   ARRAY[min(strpos(q, 'MATCH')), min(strpos(q, 'p =')), min(strpos(q, 'CaSt')),
                         min(strpos(q, 'BIGINT')), min(strpos(q, 'CAST(')),
                         min(strpos(q, 'ELEMENT_ID')), min(strpos(q, 'PATH_LENGTH'))]
            FROM (VALUES ($gql$
                MATCH p = (n) RETURN CaSt(n.age AS BIGINT) AS age, CAST($x AS SIGNED INTEGER) AS i,
                    ELEMENT_ID(n) AS id, PATH_LENGTH(p) AS hops, 'CAST BIGINT' AS note
            $gql$)) AS input(q), LATERAL gql.flag(q)),
        'flag supported casts, optional types, and graph functions without touching bindings';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id) =
                   ARRAY['GC04', 'GG02', 'GG03', 'GG22', 'GV17', 'GV90']
            FROM gql.flag('CREATE GRAPH never_created_by_flag {
                (:Tag {cost DECIMAL NOT NULL, rate FLOAT, name VARCHAR, active BOOL}) }')),
        'flag only the optional type and nullability in a supported graph declaration';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id) =
                   ARRAY['G036', 'G060', 'GL03', 'GL01', 'GL04', 'GL04', 'GL04', 'GQ12', 'GL02']
                   AND array_agg(character_position ORDER BY character_position, feature_id) =
                   ARRAY[min(strpos(q, '{0b1')), min(strpos(q, '{0b1')), min(strpos(q, '0b1')),
                         min(strpos(q, '0x2')), min(strpos(q, '1.25')),
                         min(strpos(q, '.5 AS')), min(strpos(q, '5. AS')),
                         min(strpos(q, 'OFFSET')), min(strpos(q, '0o1'))]
            FROM (VALUES ($gql$
                MATCH ()-[]->{0b1,0x2}() RETURN -1.25 AS frac, .5 AS small_num, 5. AS trailing_dot,
                    1_000 AS exact_val, 1.25E0 AS approx, $0x_data AS param, '0o5' AS note
                OFFSET 0o1 /* 4.2 */
            $gql$)) AS input(q), LATERAL gql.flag(q)),
        'optional numeric notation is flagged at the literal, not at signs, names, or text';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id) =
                   ARRAY['GA09', 'G002', 'G004', 'G038', 'G048', 'G036', 'G060', 'G050', 'G035', 'G060']
                   AND array_agg(character_position ORDER BY character_position, feature_id) =
                   ARRAY[min(strpos(q, 'MATCH')), min(strpos(q, 'DIFFERENT')), min(strpos(q, 'journey')),
                         min(strpos(q, '(leg')), min(strpos(q, 'leg =')), min(strpos(q, '{1}')),
                         min(strpos(q, '{1}')), min(strpos(q, 'WHERE')),
                         min(strpos(q, '{2}')), min(strpos(q, '{2}'))]
            FROM (VALUES ($gql$
                MATCH DIFFERENT EDGES journey = (leg = (a)-[]->{1}(b) WHERE a.age IS NOT NULL){2}
                RETURN journey
            $gql$)) AS input(q), LATERAL gql.flag(q)),
        'quantified edges, quantified subpaths, and both kinds of path declarations have different flags';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id = 'G051'
                         ORDER BY character_position) = ARRAY[strpos(q, 'WHERE COALESCE')]
            FROM (VALUES ($gql$
                /* 前 */ MATCH ((a)-[e]->(b) WHERE COALESCE(a.age, `外`.age) = e.age OR `外` IS NULL),
                    (`外`) RETURN a
            $gql$)) AS input(q)),
        'a later element declaration in the same graph pattern is non-local, flagged once at WHERE';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id = 'G051')
                   = ARRAY[strpos(q, 'WHERE earlier')]
            FROM (VALUES ($gql$
                MATCH (earlier)
                MATCH ((a)-[e]->(b) WHERE earlier IS NOT NULL AND a.age = e.age) RETURN b
            $gql$)) AS input(q)),
        'a predicate using an element from a preceding MATCH requires G051';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id = 'G051')
                   = ARRAY[strpos(q, 'WHERE local_node')]
            FROM (VALUES ($gql$
                MATCH p = ((local_node)((a)-[e]->(b) WHERE local_node.age = a.age)
                           WHERE e.age = local_node.age AND PATH_LENGTH(p) > 0
                                 AND EXISTS { (other) }), (other)
                RETURN p
            $gql$)) AS input(q)),
        'nested path boundaries preserve local declarations and exclude path names and nested query locals';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id = 'G051')
                   = ARRAY[strpos(q, 'WHERE inner_node.age')]
            FROM (VALUES ($gql$
                /* 前 */ MATCH (`外`)
                RETURN EXISTS { RETURN EXISTS {
                    MATCH ((inner_node) WHERE inner_node.age = `外`.age OR `外` IS NULL)
                    RETURN inner_node
                } AS nested_hit } AS hit
            $gql$)) AS input(q)),
        'a direct subpath predicate inside nested EXISTS sees enclosing element declarations';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id = 'G051')
                   = ARRAY[strpos(q, 'WHERE b.age')]
            FROM (VALUES ($gql$
                MATCH (a WHERE EXISTS { MATCH ((b) WHERE b.age = later.age) RETURN b }),
                      (later) RETURN a
            $gql$)) AS input(q)),
        'nested subpath predicates see elements declared later in the same enclosing graph pattern';
    ASSERT NOT EXISTS (
        SELECT FROM (VALUES
            ('MATCH (n) RETURN EXISTS { MATCH ((n) WHERE n.age = 4) RETURN n } AS hit'),
            ('MATCH p = (n) RETURN EXISTS { MATCH ((b) WHERE PATH_LENGTH(p) > 0) RETURN b } AS hit'),
            ('MATCH (a WHERE EXISTS { MATCH ((b) WHERE b.age = later.age) RETURN b })
              MATCH (later) RETURN a')
        ) AS input(q), LATERAL gql.flag(q) WHERE feature_id = 'G051'),
        'local elements, inherited path names and names from a later MATCH do not use G051';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id = 'G051'
                         ORDER BY character_position)
                   = ARRAY[strpos(q, 'WHERE EXISTS { (b)'), strpos(q, 'WHERE EXISTS { MATCH')]
            FROM (VALUES ($gql$
                /* 前 */ MATCH ((a) WHERE EXISTS { (b) WHERE b.age = `外`.age AND `外` IS NOT NULL }),
                    ((c) WHERE EXISTS { MATCH (d) RETURN EXISTS { (e {age: `外`.age}) } AS hit }),
                    (`外`) RETURN a, c
            $gql$)) AS input(q)),
        'nested shorthand and explicit EXISTS capture a non-local element once per path WHERE';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id = 'G051')
                   = ARRAY[strpos(q, 'WHERE EXISTS')]
            FROM (VALUES ($gql$
                MATCH (outside), ((a) WHERE EXISTS {
                    MATCH (b) WHERE b.age = outside.age MATCH (outside) RETURN b
                }) RETURN a
            $gql$)) AS input(q)),
        'a later inner MATCH does not hide a capture in an earlier inner predicate';
    ASSERT NOT EXISTS (
        SELECT FROM (VALUES
            ('MATCH (outside), ((a) WHERE EXISTS { (outside) WHERE outside.age = a.age }) RETURN a'),
            ('MATCH (outside), ((a) WHERE EXISTS {
                 MATCH (b) RETURN b AS outside ORDER BY outside
              }) RETURN a')
        ) AS input(q), LATERAL gql.flag(q) WHERE feature_id = 'G051'),
        'nested local elements and output aliases do not count as captures from outside the path';
    ASSERT (SELECT array_agg(feature_id) = ARRAY['G003']
            FROM gql.flag('MATCH REPEATABLE ELEMENTS (a)-[]->(b) RETURN a, b')),
        'the explicit repeatable match mode is distinct from the implicit default';
    ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04' AND character_position = 1)
            FROM gql.flag('MATCH ()<-[]-()-[]-()-[]->(b) RETURN b')),
        'basic fixed paths need none of the path shape flags apart from the heading flag';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position) =
                   ARRAY['GA04', 'G044', 'G044', 'G044', 'G045', 'G043']
                   AND array_agg(character_position ORDER BY character_position) =
                   ARRAY[min(strpos(q, 'MATCH')), min(strpos(q, '->')),
                         min(strpos(q, '<-()')), min(strpos(q, ' -()')) + 1,
                         min(strpos(q, '<->')), min(strpos(q, '<-[]->'))]
            FROM (VALUES ('/* 前 */ MATCH ()->()<-() -() <->() <-[]->(b) RETURN b'))
                 AS input(q), LATERAL gql.flag(q)),
        'abbreviated edges and the optional full edge have distinct flags at their opening tokens';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id = 'G047'
                         ORDER BY character_position)
                   = ARRAY[strpos(q, '-[e]'), strpos(q, '-[f]'), strpos(q, '-[r]')]
            FROM (VALUES ('/* 前 */ MATCH ((a))-[e]->(b)-[f]->((c))-[r]-((d)) RETURN b')) AS input(q)),
        'concise edges are flagged once at their opening token, whether one or both neighbors are subpaths';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id = 'G047')
                   = ARRAY[strpos(q, '<-[e]')]
            FROM (VALUES ('RETURN EXISTS { ((a)<-[e]-((b))) } AS hit')) AS input(q)),
        'the Flagger sees concise edges in nested graph patterns and subpaths';
    ASSERT NOT EXISTS (SELECT FROM gql.flag('MATCH ((a)) (b)-[e]->(c), ((d)-[f]->(g)) RETURN e')
                      WHERE feature_id = 'G047'),
        'direct node neighbors do not need G047 even with other parentheses in the path';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id = 'G047'
                         ORDER BY character_position)
                   = ARRAY[strpos(q, '-[e]'), strpos(q, '-[f]')]
            FROM (VALUES ('MATCH ((a)-[]->(b)){1,2}-[e]->(c)-[f]->{1,2}((d)),
                                 (x)-[r]->{1,2}(y) RETURN c')) AS input(q)),
        'quantified subpath neighbors still need G047, but a bare edge quantifier does not';
    ASSERT (SELECT count(*) = 4 AND bool_and(n = 2 AND ids = ARRAY['G036', 'G061'])
            FROM (SELECT quantifier, count(*) AS n, array_agg(feature_id ORDER BY feature_id) AS ids
                  FROM (VALUES ('*'), ('+'), ('{,}'), ('{1,}')) AS input(quantifier),
                       LATERAL gql.flag('MATCH DIFFERENT EDGES ()-[]->' || quantifier || '() RETURN 1 AS one')
                  WHERE character_position = length('MATCH DIFFERENT EDGES ()-[]->') + 1
                  GROUP BY quantifier) AS flags),
        'all four supported unbounded quantifier forms require G061, not G060';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position) =
                   ARRAY['GA04', 'G074', 'G111', 'G074', 'G111']
                   AND array_agg(character_position ORDER BY character_position) =
                   ARRAY[min(strpos(q, 'MATCH')), min(strpos(q, '%]')), min(strpos(q, 'IS NOT')),
                         min(strpos(q, 'LABELED %')) + length('LABELED '), min(strpos(q, ':Label AS'))]
            FROM (VALUES ($gql$
                MATCH (n:Label)-[e IS %]->() WHERE n IS NOT LABELED %
                RETURN e:Label AS has_label, 'IS LABELED %' AS note
            $gql$)) AS input(q), LATERAL gql.flag(q)),
        'optional label predicates and wildcards are flagged at their own tokens';
    ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04' AND character_position = 1)
            FROM gql.flag('MATCH (n:`%`&!Hidden) RETURN n, ''n:%'' AS note')),
        'ordinary pattern labels, a delimited percent label, and string text are not optional predicates';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'PGGQL_NULL_TEST_EXPRESSION' ORDER BY character_position)
                   = ARRAY[strpos(q, 'IS NOT NULL)'), strpos(q, 'IS NOT NULL AND ('),
                         strpos(q, 'IS NULL AS len_missing'), strpos(q, 'IS NOT NULL AS arithmetic_ok')]
            FROM (VALUES ($gql$/* 前 */
                MATCH p = (n WHERE -1 IS NOT NULL)
                WHERE PATH_LENGTH(p) IS NOT NULL AND (n.age + 1) IS NOT NULL
                RETURN CHAR_LENGTH('a') IS NULL AS len_missing, (1 < 2) IS NULL AS pred_missing,
                       1 + 2 IS NOT NULL AS arithmetic_ok, n.age IS NULL AS prop_missing
            $gql$)) AS input(q)),
        'only null tests without a primary operand are extensions, reported at their IS token';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'PGGQL_COMPARISON_PREDICATE_OPERAND' ORDER BY character_position)
                   = ARRAY[strpos(q, '1 IS NULL'), strpos(q, '''e'' IS NOT NORMALIZED'),
                           strpos(q, 'EXISTS { RETURN TRUE'), strpos(q, 'EXISTS { () } = TRUE')]
            FROM (VALUES ($gql$/* 前 */
                RETURN 1 IS NULL = FALSE AS null_hit, 'e' IS NOT NORMALIZED = FALSE AS norm_hit,
                       TRUE = EXISTS { RETURN TRUE AS witness } AS right_hit,
                       EXISTS { () WHERE EXISTS { () } = TRUE } AS nested_hit,
                       (EXISTS { () }) = TRUE AS wrapped, 1 IS NULL IS FALSE AS truth_hit
            $gql$)) AS input(q)),
        'bare predicates used as comparison operands are flagged where the operand begins';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'GA09' AND substr(q, character_position, 1) IN ('=', '<')
                         ORDER BY character_position)
                   = ARRAY[strpos(q, '= `経路`'), strpos(q, '<> (`経路`)'), strpos(q, '= (p)')]
            FROM (VALUES ($gql$/* 前 */
                MATCH `経路` = (a WHERE `経路` = `経路`)
                MATCH p = (a) WHERE (p) <> (`経路`)
                RETURN EXISTS { q = (b) WHERE q = (p) } AS hit
            $gql$)) AS input(q)),
        'GA09 marks only explicit path comparisons at their operators, including inherited paths';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'GA09' AND substr(q, character_position, 1) = '=')
                   = ARRAY[strpos(q, '= part')]
            FROM (VALUES ('MATCH whole = (part = (a)) WHERE whole = part RETURN a')) AS input(q)),
        'a named fixed subpath is a path operand';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'GA09' AND substr(q, character_position, 1) = '=')
                   = ARRAY[strpos(q, '= q')]
            FROM (VALUES ('MATCH p = (a WHERE EXISTS { (b) WHERE p = q }), q = (a) RETURN a')) AS input(q)),
        'nested qualification sees later path declarations in the same graph pattern';
    ASSERT NOT EXISTS (
        SELECT FROM (VALUES
            ('MATCH p = (a)-[e]->(b), q = (b)-[f]->(a)
              WHERE a = b OR e <> f OR PATH_LENGTH(p) = PATH_LENGTH(q) OR p IS NULL RETURN a'),
            ('MATCH (a) WHERE EXISTS { (b) WHERE later = later } MATCH later = (a) RETURN a'),
            ('MATCH (a) WHERE EXISTS { p = (b) WHERE GRAPH_ID(b) = 1 } AND p = p RETURN a')
        ) AS input(q), LATERAL gql.flag(q)
        WHERE feature_id = 'GA09' AND substr(q, character_position, 1) IN ('=', '<')),
        'metadata, element comparisons, null tests, and names outside the scope do not need GA09';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'GA09' ORDER BY character_position)
                   = ARRAY[strpos(q, 'MATCH `経路`'), strpos(q, 'MATCH (m'),
                           strpos(q, '(other)'), strpos(q, '(again)')]
            FROM (VALUES ($gql$/* 前 */
                MATCH `経路` = (n), spare_path = (n)
                OPTIONAL MATCH (m WHERE EXISTS { (other) })
                RETURN EXISTS { (again) } AS hit
            $gql$)) AS input(q)),
        'a natural join reports GA09 once if it yields or carries a whole path, even without shared keys';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id = 'GA09')
                   = ARRAY[strpos(q, 'MATCH p')]
            FROM (VALUES ('MATCH (n WHERE EXISTS { (m) }) MATCH p = (n) RETURN n')) AS input(q)),
        'a path introduced by a later MATCH is not in the incoming or yielded type of an earlier join';
    ASSERT NOT EXISTS (
        SELECT FROM (VALUES
            ('MATCH (part = (n)) RETURN n'),
            ('MATCH (n) MATCH (m) RETURN EXISTS { (n) } AS hit')
        ) AS input(q), LATERAL gql.flag(q) WHERE feature_id = 'GA09'),
        'neither local-only subpaths nor element-only working records trigger GA09 on joins';
    ASSERT (SELECT ARRAY(SELECT feature_id FROM gql.flag(q)
                         WHERE character_position >= strpos(q, 'ELEMENTS(p)')
                         ORDER BY character_position, feature_id)
                   = ARRAY['GF04', 'GV50', 'PGGQL_NULL_TEST_EXPRESSION', 'GF04', 'GV50']
            FROM (VALUES ('MATCH p = (n)
                           RETURN ELEMENTS(p) IS NULL AS unwrapped, (ELEMENTS(p)) IS NULL AS wrapped'))
                 AS input(q)),
        'ELEMENTS needs both the enhanced path and list features, independently of the null test';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'PGGQL_SIMPLE_CASE_EXPRESSION' ORDER BY character_position)
                   = ARRAY[strpos(q, 'CHAR_LENGTH('), strpos(q, 'EXISTS')]
            FROM (VALUES ($gql$/* 前 */
                RETURN CASE CHAR_LENGTH('ab') WHEN 2 THEN TRUE ELSE FALSE END AS sized,
                       CASE TRUE WHEN EXISTS { RETURN TRUE AS witness } THEN TRUE ELSE FALSE END AS found,
                       CASE 2 WHEN = CHAR_LENGTH('ab') THEN TRUE END AS explicit_comparison,
                       CASE WHEN EXISTS { RETURN TRUE AS witness } THEN TRUE END AS searched
            $gql$)) AS input(q)),
        'only the simple CASE selector and implicit equality operand require a primary';
    ASSERT (SELECT r.sized = 'true'::jsonb AND r.found = 'true'::jsonb
            FROM gql.query(NULL, $gql$
                RETURN CASE CHAR_LENGTH('ab') WHEN 2 THEN TRUE ELSE FALSE END AS sized,
                       CASE TRUE WHEN EXISTS { RETURN TRUE AS witness } THEN TRUE ELSE FALSE END AS found
            $gql$) AS r(sized jsonb, found jsonb)),
        'flagging simple CASE extensions leaves execution unchanged';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position) =     ARRAY['GA04', 'G041', 'G041']
                   AND array_agg(character_position ORDER BY character_position) =
    ARRAY[min(strpos(q, 'MATCH')), min(strpos(q, 'WHERE COALESCE')),
          min(strpos(q, 'WHERE b.z'))]
            FROM (VALUES ($gql$
                MATCH (元 WHERE 元.z = 1)
                    -[e WHERE COALESCE(e.n, 元.n) = e.n OR e.n = b.n]->(b WHERE b.z = 元.z)
                WHERE 元.z = b.z RETURN 元, e, b
            $gql$)) AS input(q), LATERAL gql.flag(q)),
        'one G041 per non-local element predicate at its WHERE, not on the clause predicate';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id) =
                   ARRAY['GA04', 'PGGQL_ANONYMOUS_INLINE_WHERE', 'G041',
                         'PGGQL_ANONYMOUS_INLINE_WHERE']
                   AND array_agg(character_position ORDER BY character_position) =
                   ARRAY[min(strpos(q, 'MATCH')), min(strpos(q, 'WHERE $keep')),
                         min(strpos(q, 'WHERE a.score')),
                         min(strpos(q, 'WHERE a.score'))]
            FROM (VALUES ('MATCH (a)-[WHERE $keep]->(WHERE a.score > 1) RETURN a'))
                 AS input(q), LATERAL gql.flag(q)),
        'anonymous inline predicates are extensions whether or not they need G041';
    ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04' AND character_position = 1)
            FROM gql.flag(
        'MATCH (a WHERE EXISTS { (b WHERE b.n = 1) }) RETURN a')),
        'a name declared and tested in a nested graph pattern is not a non-local use in the outer WHERE';
    ASSERT (SELECT array_agg(character_position) = ARRAY[min(strpos(q, 'WHERE EXISTS'))]
            FROM (VALUES ($gql$
                MATCH (a WHERE EXISTS { MATCH (c) WHERE c.k = b.k RETURN c })-[]->(b) RETURN a
            $gql$)) AS input(q), LATERAL gql.flag(q) WHERE feature_id = 'G041'),
        'a fixed nested query can capture a non-local element from the enclosing inline predicate';
    ASSERT (SELECT array_agg(character_position) = ARRAY[min(strpos(q, 'WHERE d.k'))]
            FROM (VALUES ($gql$
                MATCH (a WHERE EXISTS { MATCH (c) WHERE EXISTS { (d WHERE d.k = c.k) } RETURN c })
                  -[]->(b) RETURN a
            $gql$)) AS input(q), LATERAL gql.flag(q) WHERE feature_id = 'G041'),
        'a reference captured only from the intermediate query does not make the outer WHERE non-local';
    ASSERT NOT EXISTS (SELECT FROM (VALUES
            ('MATCH (a WHERE EXISTS { MATCH (b) WHERE b.k = 1 RETURN b })-[]->(b) RETURN a'),
            ('MATCH (a WHERE EXISTS { MATCH (c) RETURN c AS b ORDER BY b })-[]->(b) RETURN a')
        ) AS input(q), LATERAL gql.flag(q) WHERE feature_id = 'G041'),
        'an inner declaration joined by name and a terminal sort alias are not outer references';
    ASSERT (SELECT array_agg(character_position) = ARRAY[min(strpos(q, 'WHERE EXISTS'))]
            FROM (VALUES ($gql$
                MATCH (a WHERE EXISTS { ORDER BY b.k MATCH (b) RETURN b })-[]->(b) RETURN a
            $gql$)) AS input(q), LATERAL gql.flag(q) WHERE feature_id = 'G041'),
        'a later inner declaration does not hide a capture in an initial sort key';
    ASSERT (SELECT array_agg(character_position ORDER BY character_position) =
                   ARRAY[min(strpos(q, 'MATCH (a)')), min(strpos(q, 'OPTIONAL'))]
            FROM (VALUES ($gql$/* 前 */ RETURN
                EXISTS { MATCH (a) MATCH (a)-[]->(b) } AS in_braces,
                EXISTS (OPTIONAL MATCH (b:Missing) MATCH (a)) AS in_parens,
                EXISTS { MATCH (c) MATCH (c) RETURN c } AS explicit_query
            $gql$)) AS input(q), LATERAL gql.flag(q)
            WHERE feature_id = 'GQ22'),
        'each direct match block is flagged once at its first clause, regardless of delimiter';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id) =
                   ARRAY['GC04', 'GC05', 'GG02', 'GG04', 'GC04', 'GC05']
            FROM gql.flag('CREATE GRAPH IF NOT EXISTS never_created_by_flag LIKE /not_a_graph
                           DROP GRAPH IF EXISTS never_created_by_flag')),
        'flagging an ordered DDL program does not look up its graph references';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position) = ARRAY['GG02', 'GC03', 'GG02']
                   AND array_agg(character_position ORDER BY character_position) =
                   ARRAY[min(strpos(q, 'CREATE')), min(strpos(q, 'IF NOT EXISTS')), min(strpos(q, 'DROP'))]
            FROM (VALUES ($gql$/* 型 */
                CREATE PROPERTY GRAPH TYPE IF NOT EXISTS derived LIKE /not_a_graph
                DROP GRAPH TYPE derived
            $gql$)) AS input(q), LATERAL gql.flag(q)),
        'creating a graph type with LIKE does not require the GG04 graph creation feature';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position) =
                   ARRAY['GC04', 'GG01', 'GC04', 'GG02']
                   AND array_agg(character_position ORDER BY character_position) =
                   ARRAY[min(strpos(q, 'CREATE')), min(strpos(q, 'ANY')),
                         min(strpos(q, 'DROP PROPERTY')), min(strpos(q, 'DROP GRAPH TYPE'))]
            FROM (VALUES ($gql$
                CREATE OR REPLACE PROPERTY GRAPH /probe TYPED ANY PROPERTY GRAPH
                DROP PROPERTY GRAPH /probe
                DROP GRAPH TYPE /closed_type
            $gql$)) AS input(q), LATERAL gql.flag(q)),
        'graph provisioning and its open type are distinguished from graph-type DDL';
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'never_created_by_flag'),
        'the flagger never creates a graph';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position) =
                   ARRAY['GD01', 'PGGQL_SET_PROPERTY_MAP_PARAMETER', 'GQ27']
            FROM gql.flag('MATCH (n) SET n = $properties FINISH')),
        'data modification is inspected without parameter values or execution';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id) = ARRAY[
                       'GD01', 'PGGQL_DELIMITED_VARIABLE', 'PGGQL_INSERT_PATH_NAME',
                       'PGGQL_EMPTY_INSERT_PROPERTIES', 'PGGQL_EMPTY_INSERT_PROPERTIES',
                       'PGGQL_DELIMITED_VARIABLE']
                   AND array_agg(character_position ORDER BY character_position, feature_id) = ARRAY[
                       min(strpos(q, 'INSERT')), min(strpos(q, '`経路` =')), min(strpos(q, '`経路` =')),
                       min(strpos(q, '{/*')), min(strpos(q, '{}')), min(strpos(q, 'RETURN ') + length('RETURN '))]
            FROM (VALUES ('/* 前 */ INSERT `経路` = (a:Person {/*empty*/})-[:Link {}]->(b) RETURN `経路`'))
                 AS input(q), LATERAL gql.flag(q)),
        'named creation paths and empty node and edge INSERT maps flag each occurrence';
    ASSERT NOT EXISTS (
        SELECT FROM (VALUES
            ('INSERT (n:Person&Member {name: ''{}''}) RETURN n'),
            ('MATCH (n) SET n = {}, n:Seen, n IS Reviewed FINISH'),
            ('MATCH (n) REMOVE n:Seen, n IS Reviewed FINISH')) AS input(q), LATERAL gql.flag(q)
        WHERE feature_id LIKE 'PGGQL%'),
        'nonempty INSERT maps, empty replacement maps and separate label items are standard';
    ASSERT NOT EXISTS (
        SELECT FROM (VALUES
            ('MATCH (n) SET n:Seen&Reviewed&Done, n IS Published FINISH', ':Seen'),
            ('MATCH (n) REMOVE n IS Reviewed & Done, n:Draft FINISH', 'IS Reviewed')
        ) AS input(q, marker)
        WHERE ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id = 'PGGQL_MULTI_LABEL_UPDATE')
              IS DISTINCT FROM ARRAY[strpos(q, marker)]
           OR (SELECT count(*) FROM gql.flag(q) WHERE feature_id = 'GD02') <> 2),
        'each conjunctive update flags once at its label introducer, separately from GD02';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id) =
                   ARRAY['G005', 'G020', 'PGGQL_ZERO_PATH_COUNT', 'PGGQL_PATH_SUFFIX_BEFORE_MODE', 'G011']
            FROM gql.flag('MATCH SHORTEST 0 GROUPS TRAIL ()-[]->() RETURN COUNT(*) AS hits')),
        'legacy search prefixes report the optional selector and both extensions';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id) =
                   ARRAY['GA09', 'G004', 'G005', 'G015', 'G010', 'G014', 'G004', 'G013']
                   AND array_agg(character_position ORDER BY character_position, feature_id) =
                   ARRAY[min(strpos(q, 'MATCH')), min(strpos(q, 'p =')), min(strpos(q, 'ALL')), min(strpos(q, 'ALL')),
                         min(strpos(q, 'WALK')), min(strpos(q, 'PATHS')), min(strpos(q, 'q =')),
                         min(strpos(q, 'ACYCLIC'))]
            FROM (VALUES ('/* 前 */ MATCH p = ALL WALK PATHS ()-[]->(), q = ACYCLIC () RETURN p, q'))
                 AS input(q), LATERAL gql.flag(q)),
        'path searches and explicit modes report independently at their own positions';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id) =
                   ARRAY['G038', 'G012', 'G049', 'G014', 'G007', 'G015', 'G011', 'G014']
                   AND array_agg(character_position ORDER BY character_position, feature_id) =
                   ARRAY[min(strpos(q, '(SIMPLE')), min(strpos(q, 'SIMPLE')), min(strpos(q, 'SIMPLE')),
                         min(strpos(q, 'PATH ')), min(strpos(q, 'KEEP')), min(strpos(q, 'ALL')),
                         min(strpos(q, 'TRAIL')), min(strpos(q, 'PATHS'))]
            FROM (VALUES ('MATCH (SIMPLE PATH ()-[]->()) KEEP ALL TRAIL PATHS RETURN 1 AS n'))
                 AS input(q), LATERAL gql.flag(q)),
        'a local path mode and KEEP search report their own grammar features';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position) = ARRAY['G006', 'G010']
            FROM gql.flag('MATCH ()-[]->(), () KEEP WALK RETURN 1 AS n')),
        'a single KEEP mode is flagged once, not repeated for each path';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id) =
                   ARRAY['GA09', 'G005', 'G016', 'PGGQL_PATH_PREFIX_BEFORE_VARIABLE', 'G004']
            FROM gql.flag('MATCH ANY p = ()-[]->() RETURN p')),
        'placing a search before the path declaration is a legacy extension';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id) =
                   ARRAY['GA04', 'GQ15', 'PGGQL_GROUP_BY_EXPRESSION', 'GF20', 'GQ14']
                   AND min(character_position) = 1
            FROM gql.flag('MATCH (n) RETURN n.age AS age, COUNT(*) AS hits
                           GROUP BY n.age ORDER BY COUNT(*)')),
        'aggregate sort keys require two features and non-variable grouping is an extension';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position) = ARRAY['GA04', 'GQ15']
                   AND min(character_position) = 1
            FROM gql.flag('MATCH (n) RETURN n GROUP BY n ORDER BY n')),
        'bare binding keys are not complex grouping or ordering expressions';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id) =
                   ARRAY['GA04', 'GA07', 'GQ16']
                   AND bool_and(character_position = strpos(q, '元 DESC'))
                       FILTER (WHERE feature_id <> 'GA04')
                   AND bool_or(feature_id = 'GA04' AND character_position = strpos(q, 'MATCH'))
            FROM (VALUES ($gql$
                MATCH (元)-[]->(n) ORDER BY 元 RETURN 元 AS retained, n
                ORDER BY retained, n, 元 DESC
            $gql$)) AS input(q), LATERAL gql.flag(q)),
        'only the discarded terminal binding uses pre-projection flags, at its character position';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'GA07' ORDER BY character_position) = ARRAY[
                       strpos(q, '`元`.score +'),
                       strpos(q, 'GRAPH_ID(`元`)') + length('GRAPH_ID('),
                       strpos(q, '`元`.bonus')
                   ]
            FROM (VALUES ($gql$
                MATCH (`元`)-[]->(n) ORDER BY `元`.score
                RETURN n AS retained, COUNT(*) AS hits
                ORDER BY CASE WHEN retained.score > 0 THEN `元`.score + 1 ELSE 0 END,
                         GRAPH_ID(`元`), SUM(`元`.bonus)
            $gql$)) AS input(q)),
        'discarded bindings in compound and aggregate terminal keys are flagged at each reference';
    ASSERT NOT EXISTS (SELECT FROM gql.flag($gql$
        MATCH (`元`) RETURN `元` AS retained ORDER BY COALESCE(retained.score, 0)
    $gql$) WHERE feature_id = 'GA07'), 'a reference via a projected alias is not discarded';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'GQ16' ORDER BY character_position) = ARRAY[
                       strpos(q, '`元`.score'),
                       strpos(q, '`元`.sign'),
                       strpos(q, '`元`.match_code'),
                       strpos(q, '`元`.comparison_code'),
                       strpos(q, 'ELEMENT_ID(`元`)') + length('ELEMENT_ID(')
                   ]
            FROM (VALUES ($gql$
                MATCH (`元`)-[]->(n) ORDER BY `元`.age
                RETURN n AS retained, COUNT(*) AS hits
                ORDER BY `元`.score + retained.score,
                         (`元`.offset_value) + 1, (`元`.age),
                         CASE WHEN `元`.sign > 0 THEN `元`.choice ELSE `元`.fallback END,
                         CASE `元`.match_code WHEN `元`.comparison_code THEN 0 END,
                         COALESCE(`元`.maybe, 0), NULLIF(`元`.penalty, 0),
                         CAST(`元`.typed_value AS INTEGER), SUM(`元`.bonus), ELEMENT_ID(`元`)
            $gql$)) AS input(q)),
        'GQ16 reports unprojected references in the outer value expression only';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'GQ16' ORDER BY character_position) =
                       ARRAY[strpos(q, '`元`.age')]
               AND ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'GA07' ORDER BY character_position) =
                       ARRAY[strpos(q, '`元`.age'), strpos(q, '`元`.rank'),
                             strpos(q, '`元`.score'), strpos(q, '`元`.ready')]
            FROM (VALUES ($gql$
                MATCH (`元`) RETURN 1 AS one
                ORDER BY (`元`.age = 1), (`元`.rank) = 1, (`元`.score = 1) IS NULL,
                         CASE WHEN CAST(`元`.ready AS BOOLEAN) THEN 1 ELSE 0 END
            $gql$)) AS input(q)),
        'Boolean grouping keeps GQ16 scope, but value parentheses and CAST do not';
    ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04' AND character_position = 1)
            FROM gql.flag('MATCH (n) RETURN * ORDER BY n')),
        'star projection preserves its retained binding apart from the heading flag';
    ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04' AND character_position = 1)
            FROM gql.flag('MATCH (n) ORDER BY n DESC ORDER BY n RETURN n')),
        'consecutive ORDER BY statements with bare keys need only the heading flag';
    ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04' AND character_position = 1)
            FROM gql.flag('MATCH (n) ORDER BY n DESC ORDER BY n MATCH (n) RETURN n')),
        'consecutive inter-MATCH sorts need only the heading flag';
    ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04' AND character_position = 1)
            FROM gql.flag('MATCH (n) ORDER BY n.age + 1 RETURN n')),
        'a complex input sort key needs only the heading flag, not the terminal sort feature GQ14';
    ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04' AND character_position = 1)
            FROM gql.flag('MATCH (n) ORDER BY EXISTS { (m {idx: n.idx + 1}) } RETURN n')),
        'bare pattern EXISTS in an input sort adds no diagnostic to the outer heading';
    ASSERT (SELECT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(q)
                         ORDER BY character_position) = ARRAY['GA04@1','GA04@'||strpos(q,'MATCH (m')]
            FROM (VALUES ('MATCH (n) ORDER BY EXISTS { MATCH (m {idx: n.idx + 1}) RETURN m } RETURN n')) AS input(q)),
        'a braced query with RETURN in an input key is not the optional direct MATCH-block shorthand';
    ASSERT (SELECT ARRAY(SELECT feature_id FROM gql.flag(q)
                         ORDER BY character_position, feature_id) = ARRAY['GA04', 'GA03']
                   AND ARRAY(SELECT character_position FROM gql.flag(q)
                             ORDER BY character_position, feature_id) =
                       ARRAY[strpos(q, 'MATCH'), strpos(q, 'NULLS LAST')]
            FROM (VALUES ($gql$MATCH (元) RETURN 元 ORDER BY 元 DESC NULLS LAST$gql$)) AS input(q)),
        'explicit null placement, not DESC, requires GA03';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position) =
                   ARRAY['GA04', 'PGGQL_UNNAMED_RETURN_ITEM', 'PGGQL_UNNAMED_RETURN_ITEM', 'GQ14']
                   AND bool_or(feature_id = 'GA04' AND character_position = 1)
            FROM gql.flag('MATCH (n) RETURN n, n.age, (n), 1 AS one ORDER BY (n)')),
        'alias and ordering flags distinguish bare bindings from parenthesized references';
    ASSERT (SELECT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(q)
                         ORDER BY character_position) =
                   ARRAY['GQ22@'||strpos(q,'OPTIONAL'),'GA04@'||strpos(q,'MATCH (a) }'),
                         'GA04@'||strpos(q,'MATCH (a) RETURN')]
            FROM (VALUES ('RETURN EXISTS { OPTIONAL MATCH (a) } AS direct,
                                 EXISTS { MATCH (a) RETURN a } AS explicit,
                                 EXISTS { (a) } AS pattern')) AS input(q)),
        'only the direct MATCH block form requires GQ22';
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position) = ARRAY['GQ01', 'GQ01']
            FROM gql.flag('RETURN EXISTS { { SELECT n FROM { SELECT 1 AS n } } } AS hit')),
        'SELECT is a focused query even underneath an ambient wrapper';
    SET LOCAL pg_gql.legacy_select_grouping = on;
    ASSERT (SELECT array_agg(feature_id ORDER BY character_position, feature_id) =
                   ARRAY['GQ01', 'PGGQL_SELECT_IMPLICIT_GROUPING', 'GQ01', 'GQ14', 'GA03']
            FROM gql.flag('SELECT COUNT(*) AS hits FROM { SELECT 1 AS one }
                           ORDER BY COUNT(*) NULLS LAST OFFSET 0 LIMIT 1')),
        'SELECT paging and aggregate keys do not use the features of ambient RETURN paging';
    ASSERT (SELECT (SELECT hits = 0 FROM gql.request(q) AS t(hits bigint))
               AND ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(q)
                         ORDER BY character_position, feature_id) =
                   ARRAY['GQ01@' || strpos(q, 'sElEcT'),
                         'PGGQL_SELECT_IMPLICIT_GROUPING@' || strpos(q, 'sElEcT'),
                         'GQ01@' || strpos(q, 'SELECT')]
            FROM (VALUES ('/* 前 */ sElEcT COUNT(*) AS hits FROM { SELECT 1 AS x } WHERE FALSE'))
                 AS input(q)),
        'implicit whole-input grouping keeps the empty-input count and flags SELECT once';
    ASSERT NOT EXISTS (
        SELECT FROM (VALUES
            ('SELECT COUNT(*) AS hits', ARRAY['GQ01']),
            ('SELECT COUNT(*) AS hits FROM { SELECT 1 AS x } GROUP BY ()', ARRAY['GQ01', 'PGGQL_SELECT_EMPTY_GROUPING', 'GQ01', 'GQ15']),
            ('SELECT x, COUNT(*) AS hits FROM { SELECT 1 AS x }', ARRAY['GQ01', 'PGGQL_SELECT_IMPLICIT_GROUPING', 'GQ01'])
        ) AS input(q, features)
        WHERE ARRAY(SELECT feature_id FROM gql.flag(q) ORDER BY character_position, feature_id)
              IS DISTINCT FROM features),
        'legacy grouping flags distinguish omitted and empty grouping from unit input';
    SET LOCAL pg_gql.legacy_select_grouping = off;
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'GA07' ORDER BY character_position) =
                   ARRAY[strpos(q, 'sortkey,'), strpos(q, 'sortkey +')]
            FROM (VALUES ($gql$/* 元 */ SELECT n = 1 AS projected
                           FROM { SELECT 1 AS n, 2 AS sortkey }
                           ORDER BY sortkey, sortkey + 1, projected$gql$)) AS input(q)),
        'SELECT sort keys flag discarded input bindings and keep projected aliases unflagged';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'GE09' ORDER BY character_position) =
                   ARRAY[strpos(q, 'COUNT(e)'), strpos(q, 'AVG(CAST'), strpos(q, 'COUNT(DISTINCT')]
            FROM (VALUES ($gql$
                MATCH (`元`)-[e]->{1}(n) WHERE COUNT(e) = 1
                ORDER BY MAX(CAST(e.rank AS INTEGER)), SUM(AVG(CAST(e.rank AS INTEGER)))
                RETURN SUM(COUNT(DISTINCT e.rank)) AS total
            $gql$)) AS input(q)),
        'GE09 marks horizontal predicates and inner aggregates, not outer sort or RETURN aggregates';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                       WHERE feature_id = 'GQ17' ORDER BY character_position) =
                 ARRAY[strpos(q, 'COUNT(e.rank)'), strpos(q, 'SUM(CAST(e.rank'),
                       strpos(q, 'COUNT(DISTINCT e.rank)'), strpos(q, 'COUNT((e))'),
                       strpos(q, 'MAX(CAST(e.rank')]
            FROM (VALUES ($gql$/* 元 */
              MATCH (n)-[e]->{1}(m) WHERE COUNT(e.rank) > 0
              ORDER BY SUM(CAST(e.rank AS INTEGER))
              RETURN SUM(COUNT(DISTINCT e.rank)) AS total, COUNT((e)) AS wrapped,
                     COUNT(n.rank) AS singleton
              ORDER BY MAX(CAST(e.rank AS INTEGER))
            $gql$)) AS input(q)),
        'GQ17 locates each mapped aggregate, not a vertical aggregate of a reduction or singleton';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id = 'GQ17')
                 = ARRAY[strpos(q, 'SUM(`辺`.rank')]
            FROM (VALUES ($gql$
              MATCH (n)-[`辺`]->{1}(m) SET n.rank = SUM(`辺`.rank + 1) FINISH
            $gql$)) AS input(q)),
        'GQ17 also locates a write value aggregate over a delimited group binding';
    ASSERT NOT EXISTS (
        SELECT FROM gql.flag($gql$
            MATCH (n)-[e]->{1}(m) RETURN COUNT(DISTINCT e) AS refs,
              COUNT(GROUP_ELEMENTS(e)) AS lists, COUNT('e.rank') AS strings
        $gql$) WHERE feature_id = 'GQ17'),
        'plain group references, explicit lists and strings do not map a member expression';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'PGGQL_GROUP_LEAF_AGGREGATE' ORDER BY character_position) =
                   ARRAY[strpos(q, 'COUNT(`辺`)'), strpos(q, 'COUNT(DISTINCT `辺`)'),
                         strpos(q, 'COUNT(`辺`.rank)')]
               AND ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id = 'GQ17') =
                   ARRAY[strpos(q, 'COUNT(`辺`.rank)')]
            FROM (VALUES ($gql$/* 元 */
                MATCH WALK (:Origin) ((a)-[`辺`:LOOP]->{1}(b)){2} (:Origin)
                RETURN COUNT(`辺`) AS per_leaf, COUNT(DISTINCT `辺`) AS uniq,
                       COUNT(`辺`.rank) AS mapped, COUNT(a) AS flat,
                       COUNT(GROUP_ELEMENTS(`辺`)) AS lists
            $gql$)) AS input(q)),
        'nested edge quantification flags bare and mapped reductions, not flat groups or explicit lists';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'PGGQL_GROUP_LEAF_AGGREGATE' ORDER BY character_position) =
                   ARRAY[strpos(q, 'COUNT(`辺`) DESC'), strpos(q, 'COUNT(DISTINCT `辺`)')]
            FROM (VALUES ($gql$/* 元 */
                MATCH WALK (:Origin) ((()-[`辺`:LOOP]->()){1}){2} (n:Origin)
                ORDER BY COUNT(`辺`) DESC LIMIT 1
                SET n.tally = COUNT(DISTINCT `辺`) RETURN n
            $gql$)) AS input(q)),
        'nested body reductions are flagged in both read input sort keys and write values';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'PGGQL_GROUP_MEMBER_PROJECTION' ORDER BY character_position) =
                   ARRAY[strpos(q, '`辺`.rank AS'), strpos(q, '(`辺`.rank +'), strpos(q, 'ELEMENT_ID(')]
               AND ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id = 'GQ17') =
                   ARRAY[strpos(q, 'COUNT(`辺`.rank')]
            FROM (VALUES ($gql$/* 元 */
                MATCH (n)-[`辺`]->{1}(m)
                RETURN `辺`.rank AS direct, (`辺`.rank + `辺`.extra) AS sum_value,
                       ELEMENT_ID(`辺`) AS ids, COUNT(`辺`.rank) + 1 AS reduced,
                       `辺`, GROUP_ELEMENTS(`辺`) AS refs, n.rank AS singleton, '`辺`.rank' AS literal
            $gql$)) AS input(q)),
        'direct group-member projections are flagged once per item, not at reductions or list references';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'PGGQL_GROUP_MEMBER_PROJECTION') =
                   ARRAY[strpos(q, 'e.rank AS')]
            FROM (VALUES ('MATCH (n)-[e]->{1}(m) INSERT (:Witness) RETURN e.rank AS ranks')) AS input(q)),
        'write RETURN items also flag direct group-member projections';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'PGGQL_GROUP_MEMBER_SORT_KEY' ORDER BY character_position) =
                   ARRAY[strpos(q, '(`辺`.rank),'), strpos(q, '(`辺`.rank +')]
            FROM (VALUES ($gql$/* 元 */
                MATCH (n)-[`辺`]->{1}(m)
                ORDER BY (`辺`.rank), n.rank, `辺`, GROUP_ELEMENTS(`辺`), COUNT(`辺`.rank)
                RETURN `辺`.rank + 1 AS ranks ORDER BY (`辺`.rank + 1), ranks
            $gql$)) AS input(q)),
        'mapped input and terminal sort keys flag their first character, not aliases, lists or reductions';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'PGGQL_GROUP_MEMBER_SORT_KEY') =
                   ARRAY[strpos(q, 'e.rank DESC')]
            FROM (VALUES ('MATCH (n)-[e]->{1}(m) ORDER BY e.rank DESC LIMIT 1
                           SET n.chosen = TRUE RETURN n')) AS input(q)),
        'a pre-write mapped sort key is flagged before paging';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'PGGQL_GROUP_MEMBER_WRITE_VALUE' ORDER BY character_position) =
                   ARRAY[strpos(q, '(`辺`.rank +'), strpos(q, '`辺`.rank}')]
            FROM (VALUES ($gql$/* 元 */
                MATCH (n)-[`辺`]->{1}(m)
                INSERT (n)-[:WITNESS {a: (`辺`.rank + 1), b: SUM(`辺`.rank + 0)}]->
                       (:Witness {p: `辺`.rank}) RETURN n.rank AS original
            $gql$)) AS input(q)),
        'mapped edge and node INSERT values are flagged at their first character, not reductions';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'PGGQL_GROUP_MEMBER_WRITE_VALUE' ORDER BY character_position) =
                   ARRAY[strpos(q, 'CASE WHEN'), strpos(q, '`辺`.rank + 2')]
            FROM (VALUES ($gql$/* 元 */
                MATCH (n)-[`辺`]->{1}(m)
                SET n.mapped = CASE WHEN `辺`.rank > 0 THEN `辺`.rank ELSE 0 END,
                    m = {p: `辺`.rank + 2, one: n.rank, s: '`辺`.rank'}
                RETURN `辺`.rank AS ranks
            $gql$)) AS input(q)),
        'SET maps each value once, independently of RETURN projections, strings and singleton values';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'PGGQL_GROUP_MEMBER_PREDICATE' ORDER BY character_position) =
                   ARRAY[strpos(q, '(`辺`.rank +'), strpos(q, 'CAST(`辺`.rank')]
               AND ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id = 'GQ17') =
                   ARRAY[strpos(q, 'COUNT(`辺`.rank')]
            FROM (VALUES ($gql$/* 元 */
                MATCH (n)-[`辺` WHERE `辺`.rank > 0]->{1}(m)
                WHERE (`辺`.rank + `辺`.extra) = $mapped
                  AND $ranks = CAST(`辺`.rank AS INTEGER)
                  AND `辺` = $ids AND COUNT(`辺`.rank) > n.rank
                RETURN n
            $gql$)) AS input(q)),
        'MATCH WHERE flags each implicitly mapped operand, not inline singletons, bare lists or reductions';
    ASSERT NOT EXISTS (
        SELECT FROM gql.flag('ORDER BY COUNT(*) MATCH (n) ORDER BY SUM(1) + 1
                             MATCH (n) ORDER BY (MAX(1) = 1) RETURN n')
        WHERE feature_id IN ('GE09', 'GQ14', 'GF20')),
        'outer input sort aggregates require neither ordinary nor terminal sort features';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id = 'GE09') =
                   ARRAY[strpos(q, 'COUNT(e)')]
            FROM (VALUES ('MATCH ()-[e]->{1}(n) INSERT (:Tally {hits: COUNT(e)}) RETURN n')) AS input(q)),
        'GE09 marks a horizontal write value expression';
    ASSERT NOT EXISTS (
        SELECT FROM (VALUES ('MATCH (n) RETURN COUNT(n) AS hits ORDER BY COUNT(*)'),
                            ('MATCH ()-[e]->{1}() RETURN COUNT(e) AS hits'),
                            ('SELECT COUNT(*) AS hits')) AS input(q), LATERAL gql.flag(q)
        WHERE feature_id = 'GE09'),
        'top-level projection aggregates and their terminal sort counterparts are not GE09 syntax';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'GF20' ORDER BY character_position) = starts
               AND ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'GQ14' ORDER BY character_position) = starts
               AND NOT EXISTS (SELECT FROM gql.flag(q) WHERE feature_id = 'GE09')
            FROM (VALUES ('/* 元 */ RETURN COUNT(*) AS hits
                          ORDER BY COUNT(*) + 1, (COUNT(*) = 1), 2 + SUM(1)')) AS input(q),
                 LATERAL (SELECT ARRAY[strpos(q, 'COUNT(*) +'), strpos(q, '(COUNT(*) ='),
                                       strpos(q, '2 + SUM')] AS starts) AS expected),
        'aggregate and complex sort flags mark the whole key in character positions';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'GF20' ORDER BY character_position) =
                   ARRAY[strpos(q, 'CASE WHEN SUM(5)'), strpos(q, '(SUM(7) ='), strpos(q, 'SUM(8) +')]
            FROM (VALUES ($gql$/* 元 */ RETURN SUM(1) AS total ORDER BY
                (SUM(2)), CAST(SUM(3) AS INTEGER),
                CASE WHEN TRUE THEN SUM(4) ELSE 0 END, CASE WHEN SUM(5) = 5 THEN 1 ELSE 0 END,
                COALESCE(SUM(6), 1), (SUM(7) = 7), SUM(8) + SUM(9)
            $gql$)) AS input(q)),
        'GF20 skips aggregates in nested value expressions and reports once per qualifying key';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'PGGQL_VERTICAL_AGGREGATE_SUBEXPRESSION'
                         ORDER BY character_position) =
                   ARRAY[strpos(q, 'SUM(2)'), strpos(q, 'SUM(3)'), strpos(q, 'SUM(4)'),
                         strpos(q, 'AVG(5)'), strpos(q, 'MAX(6)'), strpos(q, 'MIN(7)'), strpos(q, 'SUM(8)'),
                         strpos(q, 'COUNT(9)'), strpos(q, 'COUNT(10)')]
            FROM (VALUES ($gql$/* 元 */
                RETURN (SUM(2)) AS wrapped, CAST(SUM(3) AS INTEGER) AS converted,
                       CASE WHEN (COUNT(4) = 1) THEN SUM(4)
                            WHEN COUNT(5) = 1 THEN 0 ELSE AVG(5) END AS chosen,
                       COALESCE(0, MAX(6), MIN(7)) AS fallback, NULLIF(8, SUM(8)) AS checked,
                       (COUNT(9)) = 1 AS numeric_comparison, (COUNT(10) = 1) IS NULL AS null_test
            $gql$)) AS input(q)),
        'nested vertical aggregates are extensions at the aggregate token, excluding Boolean grouping';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q) WHERE feature_id = 'GE09')
                   = ARRAY[strpos(q, 'COUNT(e)')]
            FROM (VALUES ('/* 元 */ MATCH ()-[e]->{1}() RETURN (COUNT(e)) AS hits, COUNT(*) AS rows'))
                 AS input(q)),
        'a horizontal aggregate in a parenthesized value expression requires GE09';
    ASSERT NOT EXISTS (SELECT FROM gql.flag($gql$
        RETURN SUM(2) + 1 AS computed, UPPER(MIN('a')) AS word,
               EXISTS { RETURN SUM(3) AS witness } AS found,
               (COUNT(4) = 1) AS compared, NOT (COUNT(5) = 1) AS inverted,
               (COUNT(6) = 1) IS TRUE AS confirmed,
               CASE WHEN (MIN(TRUE)) AND (COUNT(*) = 1) THEN TRUE ELSE FALSE END AS ready
    $gql$) WHERE feature_id IN ('PGGQL_VERTICAL_AGGREGATE_SUBEXPRESSION', 'GE09')),
        'arithmetic, character functions, and Boolean grouping keep their scope; EXISTS starts its own';
    BEGIN
        PERFORM FROM gql.flag('MATCH (n) RETURN GRAPH_ID(n) LIMIT');
        RAISE EXCEPTION 'a malformed statement returned feature flags';
    EXCEPTION WHEN syntax_error THEN NULL;
    END;
    ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04' AND character_position = 1)
            FROM gql.flag('MATCH (n) RETURN COUNT(n) AS hits')),
        'default unit-table aggregation needs only the independent heading diagnostic';
    ASSERT NOT EXISTS (SELECT FROM gql.flag('MATCH (n) RETURN n ORDER BY COUNT(*)')
                       WHERE feature_id = 'PGGQL_LEGACY_RETURN_GROUPING'),
        'a terminal sort aggregate is not a legacy group when the option is off';
    ASSERT NOT EXISTS (SELECT FROM gql.flag('MATCH ()-[e]->{1}() RETURN COUNT(1) AS hits')
                       WHERE feature_id = 'PGGQL_LEGACY_RETURN_GROUPING'),
        'quantified vertical aggregates are not legacy groups when the option is off';
    SET LOCAL pg_gql.legacy_return_grouping = on;
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'PGGQL_LEGACY_RETURN_GROUPING') = ARRAY[strpos(q, 'RETURN COUNT')]
            FROM (VALUES ($gql$
                RETURN EXISTS { MATCH (`元`) RETURN COUNT(`元`) AS hits ORDER BY COUNT(*) } AS present
            $gql$)) AS input(q)),
        'projection and sorting together flag the nested RETURN character position only once';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'PGGQL_LEGACY_RETURN_GROUPING') = ARRAY[strpos(q, 'RETURN `元`')]
            FROM (VALUES ($gql$
                RETURN EXISTS { MATCH (`元`) RETURN `元` ORDER BY COUNT(*) } AS present
            $gql$)) AS input(q)),
        'a terminal sort aggregate alone flags the nested RETURN at its character position';
    ASSERT NOT EXISTS (
        SELECT FROM (VALUES ('MATCH ()-[e]->{1}() RETURN COUNT(*) AS hits'),
                            ('MATCH ()-[e]->{1}() RETURN COUNT(1) AS hits'),
                            ('MATCH ()-[e]->{1}(n) RETURN COUNT(n) AS hits'),
                            ('MATCH ()-[e]->{1}(n) RETURN SUM(CAST(n.age AS INTEGER) + 1) AS hits'),
                            ('MATCH ()-[e]->{1}() RETURN SUM(COUNT(e)) AS hits'),
                            ('MATCH ()-[e]->{1}() RETURN COUNT(DISTINCT GROUP_ELEMENTS(e)) AS hits'),
                            ('MATCH ()-[e]->{1}(n) RETURN n ORDER BY COUNT(n)')) AS input(q)
        WHERE ARRAY(SELECT character_position FROM gql.flag(q)
                    WHERE feature_id = 'PGGQL_LEGACY_RETURN_GROUPING') <> ARRAY[strpos(q, 'RETURN')]),
        'quantified vertical projection and sort aggregates flag RETURN exactly once';
    ASSERT NOT EXISTS (
        SELECT FROM (VALUES ('MATCH ()-[e]->{1}() RETURN COUNT(e) AS hits'),
                            ('MATCH ()-[e]->{1}() RETURN COUNT(e.rank) AS hits'),
                            ('MATCH ()-[e]->{1}() RETURN SUM(CAST(e.rank AS INTEGER) + 1) AS hits'),
                            ('MATCH WALK () (()-[e]->(n)){2} RETURN COUNT(n) AS hits'),
                            ('MATCH ()-[e]->{1}(n) RETURN n ORDER BY COUNT(e)'),
                            ('MATCH (n) RETURN COUNT(*) AS hits GROUP BY ()'),
                            ('MATCH (n) RETURN TRUE AS hit GROUP BY () ORDER BY COUNT(*)'),
                            ('SELECT COUNT(*) AS hits'),
                            ('MATCH (n) RETURN n')) AS input(q), LATERAL gql.flag(q)
        WHERE feature_id = 'PGGQL_LEGACY_RETURN_GROUPING'),
        'horizontal, explicit, SELECT and nonaggregating results are not legacy RETURN groups';
END;
$$;
DO $$
DECLARE
    invalid text;
    adjacent constant text := 'RETURN' || chr(160) ||
        $gql$1/* gap */AS n, 'yes'AS note, $"p"+1 AS sum_value$gql$;
BEGIN
    ASSERT (SELECT n = '1'::jsonb AND note = '"yes"'::jsonb AND sum_value = 3
            FROM gql.query(NULL, adjacent, '{"p":2}')
            AS t(n jsonb, note jsonb, sum_value numeric)),
        'Unicode space and comments separate tokens; string and operator delimiters need no spaces';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(adjacent));
    FOREACH invalid IN ARRAY ARRAY[$gql$RETURN 1AS n$gql$,
                                   $gql$RETURN $"p"AS n$gql$,
                                   $gql$RETURN$p AS n$gql$,
                                   U&'RETURN 1 AS a\200Cb',
                                   U&'RETURN $p\200Dq AS n'] LOOP
        BEGIN
            PERFORM FROM gql.query(NULL, invalid, jsonb_build_object('p', 2, U&'p\200Dq', 2))
                AS t(n jsonb);
            RAISE EXCEPTION 'invalid lexical input executed: %', invalid;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.flag(invalid);
            RAISE EXCEPTION 'invalid lexical input passed flagging: %', invalid;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;
END;
$$;
DO $$
DECLARE
    source constant text := U&'RETURN \0661_\0968 AS n, .\0662\0966 AS fraction,
        \+01D7E3e-\0662 AS approx, -\0969 = -3 AS x\0661 LIMIT \0661';
    unicode_sum constant text := 'RETURN ' || U&'\0661' || repeat(U&'+\+01D7DA', 520);
    invalid text;
    detail text;
BEGIN
    ASSERT (SELECT n = '12'::jsonb AND fraction::text = '0.20' AND approx = 0.01 AND hit
        FROM gql.request(source) AS t(n jsonb, fraction jsonb, approx double precision, hit boolean)),
        'Unicode decimal digits retain their values and scale in mixed-script tokens';
    -- One token consumes a two-, three- and four-byte decimal digit.
    ASSERT (SELECT ok FROM gql.request(U&'RETURN \0661\FF12\+01D7D1=123
        AND 0b1010=10 AND 0o17=15 AND 0xAf=175 AS ok') AS t(ok boolean));
    ASSERT ARRAY(SELECT format('%s@%s', feature_id, character_position)
        FROM gql.flag(source) ORDER BY character_position) =
        ARRAY['GL04@' || strpos(source, U&'.\0662'), 'GQ13@' || strpos(source, 'LIMIT')],
        'the Flagger positions count original code points, not normalized bytes';
    ASSERT NOT EXISTS (SELECT FROM gql.request(U&'RETURN 1 AS n LIMIT \0966') AS t(n jsonb)),
        'a Unicode zero is a zero row count';
    ASSERT (SELECT s = to_jsonb(U&'\0661'::text)
        FROM gql.request(U&'RETURN ''\0661'' AS `\0661`') AS t(s jsonb)),
        'Unicode decimal digits in strings and delimited names retain their spelling';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(unicode_sum || ' AS v'));
    ASSERT (SELECT v = 1041 FROM gql.request(unicode_sum || ' AS v') AS t(v numeric)),
        'Unicode decimal literals share the wide literal sum path';
    ASSERT (SELECT character_position = length(unicode_sum) + 2
        FROM gql.flag(unicode_sum || '+2.0 AS v') WHERE feature_id = 'GL04'),
        'a wide Unicode sum preserves the character position in the remaining input';
    ASSERT (SELECT v = power(2::numeric, 257) FROM gql.request(
        'RETURN ' || U&'\+01D7DA' || repeat(U&'*\0662', 256) || ' AS v') AS t(v numeric)),
        'Unicode decimal literals can seed and supply a captured product';
    FOREACH invalid IN ARRAY ARRAY[
        U&'RETURN \0661_ AS n', U&'RETURN \0661AS n',
        U&'RETURN 1e_\0662 AS n', U&'RETURN 1 AS n LIMIT 0x1\0662',
        U&'RETURN 1 AS n LIMIT \0660x1', U&'RETURN 1 AS \0661',
        U&'RETURN \00B2 AS n', U&'RETURN ''\\u00\06620'' AS s'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(invalid) AS t(n jsonb);
            RAISE EXCEPTION 'a request accepted an invalid Unicode numeric spelling: %', invalid;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
        END;
    END LOOP;
END;
$$;
DO $integer_limit$
DECLARE
    max_digits constant integer := 131072;
    unicode_zeroes constant text := repeat(U&'\+01D7E2', max_digits - 1);
    over_limit constant text := repeat('0', max_digits) || '1';
    source text;
    state text;
    detail text;
BEGIN
    ASSERT (SELECT n::text = repeat('9', max_digits)
            FROM gql.query(NULL, 'RETURN ' || repeat('9_', max_digits - 1) || '9 AS n')
            AS t(n jsonb)),
        'the widest unsigned integer retains every digit, without counting separators';
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN ' || over_limit || 'e0 AS n')),
        'the unsigned integer bound does not apply to a scientific mantissa';
    ASSERT (SELECT n = '1'::jsonb FROM gql.request('RETURN ' || repeat('0_', max_digits - 1) || '1 AS n')
        AS t(n jsonb)), 'request integer bounds count digits but not separators';
    ASSERT (SELECT n = 1 FROM gql.request('RETURN ' || over_limit || 'e0 AS n')
        AS t(n double precision)), 'the integer token limit does not constrain the scientific mantissa';
    ASSERT (SELECT n = '1'::jsonb FROM gql.request('RETURN ' || unicode_zeroes || '1 AS n')
        AS t(n jsonb)), 'the unsigned integer bound counts Unicode digits rather than bytes';
    FOREACH source IN ARRAY ARRAY[
        'RETURN ' || over_limit || ' AS n',
        'RETURN ' || unicode_zeroes || '01 AS n',
        'RETURN 1 AS n LIMIT ' || over_limit
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(n jsonb);
            RAISE EXCEPTION 'a request accepted an overlength integer token';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
            ASSERT state = '42000' AND detail = 'Status: error: syntax error or access rule violation',
                state || ': ' || detail;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(NULL, 'RETURN ' || over_limit || ' AS n') AS t(n jsonb);
        RAISE EXCEPTION 'a small value with too many integer digits was accepted';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.flag('RETURN 1 AS n LIMIT ' || over_limit);
        RAISE EXCEPTION 'flagging accepted too many digits in an integer count';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
END $integer_limit$;
-- §4.6.2 D5. End the transaction outside each exception block before the next procedure.
DO $$
DECLARE
    source text;
    state text;
    detail text;
BEGIN
    FOR source IN VALUES ('/* unterminated'),
                         ('RETURN 1 AS'),
                         ('RETURN 1'),
                         ('RETURN COUNT(*)'),
                         ('RETURN EXISTS { LIMIT 0 RETURN "no binding" } AS hit'),
                         ('RETURN EXISTS { RETURN 1 AS v'),
                         ('RETURN 1 AS v LIMIT 1_'),
                         ('RETURN ^'),
                         ('RETURN @'),
                         ($gql$RETURN @ 'text' AS v$gql$),
                         ($gql$RETURN @/* gap */"text" AS v$gql$),
                         ($gql$RETURN TRUE AS @name$gql$),
                         ($gql$RETURN CASE WHEN TRUE THEN TRUE ELSE @name END AS v$gql$),
                         ($gql$RETURN \ AS v$gql$),
                         ($gql$RETURN TRUE AS \name$gql$),
                         ($gql$RETURN CASE WHEN TRUE THEN TRUE ELSE \FALSE END AS v$gql$),
                         ('RETURN ? AS v'),
                         ('RETURN TRUE AS ?'),
                         ('RETURN CASE WHEN TRUE THEN TRUE ELSE ? END AS v'),
                         ('MATCH (n)? RETURN n AS v'),
                         ('MATCH (n)-[]->{1}?() RETURN n AS v'),
                         ('MATCH (n) (()-[]->{0,1}())? () RETURN n AS v'),
                         ('OPTIONAL () RETURN TRUE AS v'),
                         ('MATCH (n) OPTIONAL { /* empty */ } RETURN n AS v'),
                         ('OPTIONAL { RETURN TRUE AS v } RETURN TRUE AS v'),
                         ('RETURN ~ AS v'),
                         ('RETURN TRUE AS ~'),
                         ('RETURN EXISTS { LIMIT 0 RETURN 1 <~ 2 AS x } AS v'),
                         ('MATCH (n)-[e]~() RETURN n AS v'),
                         ('RETURN' || chr(8203) || ' 1 AS v'),
                         ('RETURN made_up(1) AS v'),
                         ('RETURN CASE WHEN TRUE THEN 1 ELSE made_up(2) END AS v'),
                         ('RETURN EXISTS { RETURN made_up(1) AS v } AS hit'),
                         ('RETURN mAtCh(1) AS v'),
                         ('RETURN CASE WHEN TRUE THEN 1 ELSE INTEGER(2) END AS v'),
                         ('RETURN EXISTS { LIMIT 0 RETURN LIMIT(1) AS v } AS hit'),
                         ('RETURN 1 + * 2 AS v'),
                         ('RETURN 1 >= = 2 AS v'),
                         ('RETURN CASE WHEN TRUE THEN 1 ELSE (|| ''x'') END AS v'),
                         ('RETURN CASE TRUE WHEN IS TRUE THEN TRUE ELSE FALSE END AS v'),
                         ('RETURN CASE WHEN TRUE THEN TRUE ELSE CASE UNKNOWN WHEN IS NOT UNKNOWN THEN FALSE END END AS v'),
                         ('RETURN EXISTS { LIMIT 0 RETURN CASE ''x'' WHEN IS NFD THEN TRUE END AS x } AS v'),
                         ('RETURN EXISTS { LIMIT 0 RETURN . AS n } AS v'),
                         ('RETURN EXISTS { () WHERE TRUE AND 1 > / 2 } AS v'),
                         ('RETURN (NULL).p AS v'),
                         ('RETURN CASE WHEN TRUE THEN 1 ELSE COALESCE(NULL, NULL).p END AS v'),
                         ('RETURN EXISTS { LIMIT 0 RETURN NULLIF(NULL, 5).p AS v } AS hit'),
                         ('RETURN MIN(NULL).p AS v'),
                         ('RETURN 1 AS v ]'),
                         ('RETURN 1 / 0 AS v stray'),
                         ('{ RETURN 1 AS v } WHERE TRUE'),
                         (repeat('{', 33) || 'RETURN 1 AS v' || repeat('}', 32)),
                         ('RETURN 1 AS v RETURN 2 AS v'),
                         ('RETURN 1 AS v UNION ALL'),
                         ('RETURN 1 AS v OTHERWISE SESSION CLOSE'),
                         ('RETURN 1 AS v NEXT YIELD'),
                         ('RETURN 1 AS v NEXT YIELD v'),
                         ('RETURN 1 AS v NEXT YIELD v AS RETURN v'),
                         ('RETURN 1 AS v NEXT YIELD v, RETURN v'),
                         ('{ RETURN 1 / 0 AS v } NEXT CREATE GRAPH scratch ANY'),
                         ('RETURN 1 / 0 AS v NEXT YIELD v AS x DROP GRAPH scratch SESSION CLOSE'),
                         ('RETURN 1 AS v COMMIT stray'),
                         ('RETURN 1 AS v; SESSION CLOSE'),
                         ('RETURN 1 AS v; UNION RETURN 2 AS v')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(v jsonb);
            RAISE EXCEPTION 'a malformed read request was accepted: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
            ASSERT state = '42000' AND detail = 'Status: error: syntax error or access rule violation',
                state || ': ' || detail || ': ' || source;
        END;
    END LOOP;
    ASSERT 'GQ21' IN (SELECT feature_id FROM gql.flag('OPTIONAL { MATCH (n) } RETURN TRUE AS v')),
        'a well-formed OPTIONAL block is recognized as GQ21';
    ASSERT (SELECT hit FROM gql.request($gql$RETURN /* \ */ '\\' = '\u005C' AS hit$gql$)
            AS t(hit boolean)), 'backslashes in quoted escapes and comments remain valid';
    FOR source IN VALUES ('RETURN CASE TRUE WHEN IS FALSE THEN FALSE END AS v'),
                         ('RETURN CASE ''x'' WHEN IS THEN TRUE END AS v')
    LOOP
        BEGIN
            PERFORM FROM gql.flag(source);
            RAISE EXCEPTION 'the Flagger accepted a malformed simple CASE IS predicate: %', source;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT truth AND missing AND normalized FROM gql.request($gql$
        RETURN CASE TRUE WHEN = TRUE THEN TRUE END AS truth,
               CASE NULL WHEN IS NULL THEN TRUE END AS missing,
               CASE 'e\u0301' WHEN IS NOT NFC NORMALIZED THEN TRUE END AS normalized
    $gql$) AS t(truth boolean, missing boolean, normalized boolean)),
        'comparison, null, and normalization suffixes remain valid in simple CASE';
    FOREACH source IN ARRAY ARRAY['RETURN 1e309 AS n', 'RETURN -1.7976931348623158e308 AS n'] LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(n double precision);
            RAISE EXCEPTION 'a request accepted an out-of-range FLOAT literal';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
        END;
    END LOOP;
    ASSERT (SELECT n::numeric = '1e-16383'::numeric AND scale(n::numeric) = 16383
            FROM gql.request('RETURN 0.' || repeat('0', 16382) || '1 AS n') AS t(n jsonb)),
        'an exact literal at the scale limit retains its declared scale';
    FOREACH source IN ARRAY ARRAY[
        'RETURN 0 + ' || repeat('9', 131073) || '.0 AS n',
        'RETURN CASE WHEN TRUE THEN 1 ELSE -0.' || repeat('0', 16383) || '1 END AS n LIMIT 0'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(n numeric);
            RAISE EXCEPTION 'a request accepted an exact literal outside the numeric range';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
        END;
        BEGIN
            PERFORM FROM gql.query(NULL, source) AS t(n numeric);
            RAISE EXCEPTION 'the direct interface accepted an out-of-range exact literal';
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = '', detail;
        END;
    END LOOP;
    ASSERT (SELECT n = 131072 FROM gql.request(
        format($gql$RETURN CHAR_LENGTH('\u0000%s') AS n$gql$, repeat(chr(128578), 131071)))
        AS t(n integer)), 'a NUL and multibyte characters count as one each';
    source := repeat('ORDER BY TRUE ORDER BY FALSE ', 1000) || 'RETURN TRUE AS hit';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(source));
    ASSERT (SELECT hit FROM gql.request(source) AS t(hit boolean)),
        'consecutive literal sorts do not consume result columns or SQL stages';
    BEGIN
        PERFORM FROM gql.query(NULL, source) AS t(hit boolean);
        RAISE EXCEPTION 'a direct query no longer enforces the input paging stage limit';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    source := 'ORDER BY 1 + 1 ' || repeat('ORDER BY TRUE ', 65);
    BEGIN
        PERFORM FROM gql.request(source || 'ORDER BY 1 / 0 RETURN TRUE AS hit') AS t(hit boolean);
        RAISE EXCEPTION 'the last input sort did not run';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    ASSERT NOT EXISTS (SELECT FROM gql.request(source || 'LIMIT 0 ORDER BY 1 / 0 RETURN TRUE AS hit')
        AS t(hit boolean)), 'a stage after empty paging must not evaluate its key';
    source := repeat('ORDER BY 1 + 1 ', 65);
    ASSERT NOT EXISTS (SELECT FROM gql.flag(source || 'RETURN TRUE AS hit'));
    ASSERT (SELECT hit FROM gql.request(source || 'RETURN TRUE AS hit') AS t(hit boolean)),
        'the top-level unit row survives multiple batches of evaluated sort stages';
    ASSERT NOT EXISTS (SELECT FROM gql.request('OFFSET 1 ' || source
        || 'ORDER BY 1 / 0 RETURN TRUE AS hit') AS t(hit boolean)),
        'later batches cannot regain a unit row removed by an earlier page';
    BEGIN
        PERFORM FROM gql.request(source || 'ORDER BY 1 / 0 RETURN TRUE AS hit') AS t(hit boolean);
        RAISE EXCEPTION 'an evaluated sort in a later batch was skipped';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request('ORDER BY 1 / 0 ' || source
            || 'ORDER BY missing.rank RETURN TRUE AS hit') AS t(hit boolean);
        RAISE EXCEPTION 'a later sort name error did not precede execution of the first batch';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    FOR source IN VALUES (format($gql$RETURN '%s' AS v$gql$, repeat('x', 131073))),
                         (format($gql$RETURN '\u0000%s' AS v$gql$, repeat(chr(128578), 131072)))
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(v jsonb);
            RAISE EXCEPTION 'a request accepted an overlength string literal';
        EXCEPTION WHEN string_data_right_truncation THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - string data, right truncation', detail;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.request('RETURN 1 AS v LIMIT 9223372036854775808') AS t(v jsonb);
        RAISE EXCEPTION 'request syntax handling hid a page-count data exception';
    EXCEPTION WHEN SQLSTATE '22G03' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - invalid value type', detail;
    END;
    ROLLBACK;
    FOR source IN VALUES ('LIMIT 9223372036854775808 RETURN missing AS v'),
                         ('RETURN EXISTS { LIMIT 9223372036854775808 RETURN missing AS x } AS v')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(v jsonb);
            RAISE EXCEPTION 'a request accepted an invalid return binding: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE;
            ASSERT state = '42000', state || ': ' || source;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(NULL, 'RETURN 1 AS') AS t(v jsonb);
        RAISE EXCEPTION 'a malformed explicit-graph read was accepted';
    EXCEPTION WHEN syntax_error THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = '', detail;
    END;
    ASSERT (SELECT v = '[1,2]'::jsonb FROM gql.request('RETURN [1, 2] AS v') AS t(v jsonb));
    ASSERT (SELECT v = '{"k":1}'::jsonb FROM gql.request('RETURN { k: 1 } AS v') AS t(v jsonb));
    FOR source IN VALUES ('RETURN SIZE(1) AS v'),
                         ('INSERT ()~[:Link]~()'),
                         ('MATCH ()-[e]->() RETURN CASE e WHEN IS DIRECTED THEN TRUE END AS v'),
                         ('MATCH (n)-[e]->() RETURN CASE n WHEN IS SOURCE OF e THEN TRUE END AS v'),
                         ('RETURN 1 AS v ROLLBACK SESSION CLOSE')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(v jsonb);
            RAISE EXCEPTION 'an unsupported request was accepted: %', source;
        EXCEPTION WHEN feature_not_supported THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = '', detail;
        END;
    END LOOP;
    ASSERT gql.session_time_zone_displacement() IS NOT DISTINCT FROM '+00:00',
        'failed reads with an invalid or unsupported continuation do not close the session';
    ASSERT (SELECT v = '1'::jsonb FROM gql.request('RETURN 1 AS v;') AS t(v jsonb)),
        'failed syntax checks leave the session ready for the next request';
    FOR source IN VALUES ('RETURN 1 AS v stray'), ('RETURN made_up(1) AS v'), ('RETURN @'),
                         ('RETURN ? AS v'), ('RETURN ~ AS v'),
                         ('RETURN MATCH(1) AS v'), ('RETURN 1 + * 2 AS v'),
                         ('RETURN 1 AS v NEXT CREATE GRAPH scratch ANY')
    LOOP
        BEGIN
            PERFORM FROM gql.query(NULL, source) AS t(v jsonb);
            RAISE EXCEPTION 'a direct query accepted unsupported syntax: %', source;
        EXCEPTION WHEN feature_not_supported THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = '', detail;
        END;
    END LOOP;
    ASSERT (SELECT v = '1'::jsonb FROM gql.query(NULL, 'RETURN 1') AS t(v jsonb))
        AND ARRAY(SELECT feature_id FROM gql.flag('RETURN 1')) = ARRAY['PGGQL_UNNAMED_RETURN_ITEM'],
        'direct SQL keeps the flagged unnamed RETURN extension';
    FOR source IN VALUES ('LIMIT 0 RETURN (COUNT(*)) AS hits'),
                         ('RETURN CAST(COUNT(*) AS INTEGER) AS hits'),
                         ('RETURN CASE WHEN TRUE THEN 1 ELSE COUNT(*) END AS hits'),
                         ('RETURN COALESCE(1, COUNT(*)) AS hits'),
                         ('RETURN NULLIF(COUNT(*), 0) AS hits'),
                         ('RETURN EXISTS { RETURN CASE WHEN FALSE THEN COUNT(*) ELSE 1 END AS n } AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(v jsonb);
            RAISE EXCEPTION 'a request accepted COUNT(*) in an ordinary RETURN value expression: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
            ASSERT state = '42000' AND SQLERRM = 'GQL COUNT(*) requires an aggregating value expression'
                AND detail = 'Status: error: syntax error or access rule violation',
                state || ': ' || detail || ': ' || source;
        END;
    END LOOP;
    ASSERT (SELECT hits = 1 AND more = 2 AND grouped AND searched FROM gql.request(
        'RETURN COUNT(*) AS hits, COUNT(*) + 1 AS more, (COUNT(*) = 1) AND TRUE AS grouped,
                CASE WHEN COUNT(*) = 1 THEN TRUE ELSE FALSE END AS searched')
        AS t(hits bigint, more numeric, grouped boolean, searched boolean)),
        'aggregate arithmetic and Boolean grouping stay in the aggregating expression';
    ASSERT (SELECT hits = 1 FROM gql.query(NULL, 'RETURN (COUNT(*)) AS hits') AS t(hits bigint))
        AND 'PGGQL_VERTICAL_AGGREGATE_SUBEXPRESSION' IN
            (SELECT feature_id FROM gql.flag('RETURN (COUNT(*)) AS hits')),
        'the direct SQL extension and its static flag are unchanged';
    FOR source IN VALUES ('RETURN SUM(SUM(2)) AS total'),
                         ('RETURN SUM(1 + SUM(2)) AS total'),
                         ('RETURN SUM(SUM(2) + 1) AS total'),
                         ('RETURN SUM((AVG(1))) AS total GROUP BY ()'),
                         ('RETURN EXISTS { LIMIT 0 RETURN SUM(AVG(1)) AS total } AS hit'),
                         ('RETURN EXISTS { LIMIT 0 RETURN SUM(CASE WHEN TRUE THEN 1 ELSE SUM(2) END) AS total } AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(v jsonb);
            RAISE EXCEPTION 'a request accepted an invalid nested aggregate: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
            ASSERT state = '42000' AND SQLERRM = 'a GQL aggregate cannot contain another aggregate'
                AND detail = 'Status: error: syntax error or access rule violation',
                state || ': ' || detail || ': ' || source;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(NULL, 'RETURN SUM(SUM(2)) AS total') AS t(total numeric);
        RAISE EXCEPTION 'direct SQL accepted a nested vertical aggregate';
    EXCEPTION WHEN grouping_error THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = '', detail;
    END;
    BEGIN
        PERFORM FROM gql.query(NULL, 'RETURN SUM(1 + SUM(2)) AS total') AS t(total numeric);
        RAISE EXCEPTION 'direct SQL accepted an unsupported compound aggregate operand';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
END;
$$;
DO $$
DECLARE
    source text;
    state text;
    detail text;
BEGIN
    -- §20.7 SR 1(b). The implicit comparison with UNKNOWN
    -- returns Unknown. The explicit comparison below still needs GA04.
    source := 'RETURN NULLIF(UNKNOWN, 1) IS NULL AS hit';
    ASSERT (SELECT hit FROM gql.request(source) AS t(hit boolean)), source;
    BEGIN
        PERFORM FROM gql.query(NULL, source) AS t(hit boolean);
        RAISE EXCEPTION 'a direct query accepted incompatible NULLIF operands';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    FOR source IN VALUES ('RETURN NOT 1 AS hit'),
                         ('RETURN CHAR_LENGTH(1) > 0 AS hit'),
                         ($gql$RETURN LEFT('text', FALSE) = 't' AS hit$gql$),
                         ('RETURN CASE WHEN FALSE THEN 1 + FALSE ELSE 0 END = 0 AS hit'),
                         ('RETURN EXISTS { RETURN 1 + FALSE AS invalid } AS hit'),
                         ('RETURN UNKNOWN = 1 AS hit'),
                         ($gql$RETURN (CASE 1 WHEN 's' THEN FALSE END) IS NOT NULL AS hit$gql$),
                         ('RETURN SUM(TRUE) = 0 AS hit'),
                         ($gql$RETURN CASE WHEN FALSE THEN AVG('str') ELSE 0 END = 0 AS hit$gql$),
                         ('RETURN EXISTS { LIMIT 0 RETURN SUM(FALSE) AS invalid } AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'a request accepted a statically invalid operand: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
            ASSERT state = '42000' AND detail = 'Status: error: syntax error or access rule violation',
                state || ': ' || detail || ': ' || source;
        END;
        BEGIN
            PERFORM FROM gql.query(NULL, source) AS t(hit boolean);
            RAISE EXCEPTION 'a direct query accepted a statically invalid operand: %', source;
        EXCEPTION WHEN datatype_mismatch THEN
            IF source = 'RETURN UNKNOWN = 1 AS hit' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT detail = 'Cannot compare boolean and numeric.', detail;
            END IF;
        END;
    END LOOP;
    -- §19.5 accepts a union-valued primary. The legacy SQL entry point
    -- still enforces a single result family for these expressions.
    FOR source IN VALUES ($gql$RETURN (CASE WHEN TRUE THEN 7 ELSE 'str' END) IS NOT NULL AS hit$gql$),
                         ('RETURN COALESCE(NULL, TRUE, 7) IS NOT NULL AS hit')
    LOOP
        ASSERT (SELECT hit FROM gql.request(source) t(hit boolean)),source;
        BEGIN
            PERFORM FROM gql.query(NULL, source) AS t(hit boolean);
            RAISE EXCEPTION 'a direct query accepted mixed conditional results: %',source;
        EXCEPTION WHEN datatype_mismatch THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT missing AND more FROM gql.request(
        'RETURN (NULL = 1) IS UNKNOWN AS missing, 0.1E0 > 0.1 AS more')
        AS t(missing boolean, more boolean)), 'untyped NULL and mixed numeric comparisons stay legal';
    ASSERT (SELECT exact_sum = 1.25 AND float_avg = 3::double precision FROM gql.request(
        'RETURN SUM(1.25) AS exact_sum, AVG(3E0) AS float_avg')
        AS t(exact_sum numeric, float_avg double precision)), 'numeric operands remain valid';
END;
$$;
DO $$
DECLARE
    opens constant text := repeat('{', 4096);
    closes constant text := repeat('}', 4096);
    body constant text := 'RETURN EXISTS { RETURN FALSE AS witness } AS hit';
    recursive_query constant text := repeat('RETURN EXISTS { ', 64)
        || 'RETURN TRUE AS hit' || repeat(' } AS hit', 64);
    source text;
BEGIN
    FOREACH source IN ARRAY ARRAY[opens || body || closes,
        'RETURN EXISTS {' || opens || 'RETURN FALSE AS witness' || closes || '} AS hit']
    LOOP
        ASSERT (SELECT hit FROM gql.request(source) AS q(hit boolean)),
            'ambient braces do not consume nested execution depth';
        ASSERT NOT EXISTS (SELECT FROM gql.flag(source)),
            'ambient braces do not consume Flagger depth or require a feature';
    END LOOP;
    ASSERT (SELECT hit FROM gql.request(opens || recursive_query || closes) AS q(hit boolean)),
        'requests accept more than 32 actual nested EXISTS predicates';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(recursive_query)),
        'Flagger parses deeper EXISTS predicates without an extension';
    BEGIN
        PERFORM FROM gql.query(NULL, recursive_query) AS q(hit boolean);
        RAISE EXCEPTION 'direct SQL accepted more than 32 recursive EXISTS predicates';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT SQLERRM = 'GQL EXISTS nesting exceeds 32 levels', SQLERRM;
    END;
END;
$$;
DO $$
DECLARE
    source constant text := 'RETURN ' || repeat('LOWER(', 96) || '''A''' || repeat(')', 96)
        || ' = ''a'' AS hit';
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.flag(source)),
        'nested character functions do not require an extension';
    ASSERT (SELECT hit FROM gql.request(source) AS q(hit boolean)),
        'requests execute character functions nested beyond 32 levels';
    BEGIN
        PERFORM FROM gql.query(NULL, source) AS q(hit boolean);
        RAISE EXCEPTION 'direct SQL accepted more than 32 levels of scalar expression nesting';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT SQLERRM = 'GQL scalar expression nesting exceeds 32 levels', SQLERRM;
    END;
END;
$$;
DO $$
DECLARE
    prefix constant text := 'RETURN 7' || repeat('+999999999-999999998', 260);
    chain constant text := '1' || repeat('+1', 260);
    signed_chain constant text := 'RETURN -9223372036854775808' ||
        repeat('+9999999999999999999- -1000000000+ -2', 260);
    products constant text := 'RETURN 1' || repeat('+2*3-4* -2', 128);
    quotients constant text := '1' || repeat('+2/3-6/ -3', 128);
    mixed_terms constant text := 'RETURN 1' || repeat('+6/3*5-3*2/ -4', 128);
    leading_product constant text := 'RETURN -7' || repeat('* -1', 257);
    leading_divisions constant text := 'RETURN -7' || repeat('/ -1', 257);
    wide_total constant numeric :=
        -9223372036854775808::numeric + 260 * (9999999999999999999::numeric + 1000000000 - 2);
    witness constant text := 'NOT EXISTS { RETURN 1/((' || chain || '%s)-262) AS v }';
    nested constant text := 'RETURN CASE WHEN ' || format(witness, '+2') ||
        ' THEN FALSE WHEN ' || format(witness, '+%s') || ' THEN FALSE ELSE TRUE END AS hit';
    detail text;
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.flag(prefix || '+2*3 AS v'));
    ASSERT (SELECT v = 273 AND scale(v) = 0
            FROM gql.request(prefix || '+2*3 AS v') AS q(v numeric)),
        'a wide exact sum keeps the signs, result type, and higher-precedence final term';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(signed_chain || '+ -3*2 AS v'));
    ASSERT (SELECT v = wide_total - 6 AND scale(v) = 0
            FROM gql.request(signed_chain || '+ -3*2 AS v') AS q(v numeric)),
        'signed factors and 19-digit inputs keep exact arithmetic and precedence';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(products || ' AS v'));
    ASSERT (SELECT v = 1793 AND scale(v) = 0
            FROM gql.request(products || ' AS v') AS q(v numeric)),
        'wide additions include bounded products of signed integer factors';
    ASSERT (SELECT v = 1793 + 999999999::numeric * 999999999 * 999999999
            FROM gql.request(products || '+999999999*999999999*999999999 AS v') AS q(v numeric)),
        'the first product that does not fit remains an ordinary exact term';
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN ' || quotients || ' AS v'));
    ASSERT (SELECT q.v = s.v AND scale(q.v) = 1000
            FROM gql.request('RETURN ' || quotients || ' AS v') AS q(v numeric),
                 gql.request('RETURN 1+(2/3+2)*128 AS v') AS s(v numeric)),
        'wide exact quotient terms preserve each rounding and both signs';
    ASSERT (SELECT v = 7 AND scale(v) = 1000 FROM gql.request(
        'RETURN CASE WHEN TRUE THEN 7 ELSE 1' || repeat('+2/1', 128) || ' END AS v') AS q(v numeric)),
        'a folded integer quotient contributes its scale even when not evaluated';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(mixed_terms || ' AS v'));
    ASSERT (SELECT v = 1473 AND scale(v) = 1000
            FROM gql.request(mixed_terms || ' AS v') AS q(v numeric)),
        'mixed terms fold integral intermediate quotients and fractional final quotients';
    ASSERT (SELECT q.v = s.v + t.v AND scale(q.v) = 1000
            FROM gql.request('RETURN ' || quotients || '+2/3*3 AS v') AS q(v numeric),
                 gql.request('RETURN ' || quotients || ' AS v') AS s(v numeric),
                 gql.request('RETURN 2/3*3 AS v') AS t(v numeric)),
        'a nonintegral intermediate quotient still rounds before the following factor';
    ASSERT (SELECT v IS NULL FROM gql.request('RETURN ' || quotients || '+2/0*$absent AS v',
        ARRAY[ROW('absent', gql.pack_null_parameter('numeric'))::gql.parameter]) AS q(v numeric)),
        'a zero divisor and a later NULL factor retain the same product guard';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(leading_product || '+2 AS v'));
    ASSERT (SELECT v = 9 AND scale(v) = 0 FROM gql.request(leading_product || '+2 AS v') AS q(v numeric)),
        'a leading product keeps the sign of each factor and precedes addition';
    ASSERT (SELECT v IS NULL FROM gql.request(leading_product || '/0*$absent AS v',
        ARRAY[ROW('absent', gql.pack_null_parameter('numeric'))::gql.parameter]) AS q(v numeric)),
        'a leading fold does not split the following product primary NULL guard';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(leading_divisions || '+2 AS v'));
    ASSERT (SELECT v = 9 AND scale(v) = 1000 FROM gql.request(leading_divisions || '+2 AS v') AS q(v numeric)),
        'a leading run of unit divisors keeps its sign and quotient scale';
    ASSERT (SELECT v IS NULL FROM gql.request(leading_divisions || '/0*$absent AS v',
        ARRAY[ROW('absent', gql.pack_null_parameter('numeric'))::gql.parameter]) AS q(v numeric)),
        'unit division folding preserves the NULL guard across a zero divisor';
    ASSERT (SELECT v = 1 + 260 * 999999999999999999::numeric AND scale(v) = 0
            FROM gql.request('RETURN 1' || repeat('+999999999999999999', 260) || ' AS v') AS q(v numeric)),
        'the folded subtotal widens when individually narrow terms overflow int64';
    ASSERT (SELECT feature_id = 'GL04' AND character_position = length(prefix) + 2
            FROM gql.flag(prefix || '+0.125 AS v')),
        'the Flagger still locates an optional literal after the compacted prefix';
    ASSERT (SELECT v = 783 FROM gql.request('RETURN (' || chain || ')*3 AS v') AS q(v numeric)),
        'a compacted sum inside a parenthesized factor keeps its precedence';
    ASSERT (SELECT v = 512 FROM gql.request('RETURN 2*(1' || repeat('+1', 255) || ') AS v') AS q(v numeric)),
        'a factor compacts against the remaining budget of its containing expression';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(format(nested, '3')));
    ASSERT (SELECT hit FROM gql.request(format(nested, '3')) AS q(hit boolean)),
        'both reached compacted sums leave nonempty nested queries';
    BEGIN
        PERFORM FROM gql.request(format(nested, '1')) AS q(hit boolean);
        RAISE EXCEPTION 'a shared plan reused the value of the previous compacted sum';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request(products || '-2*3/0 AS v') AS q(v numeric);
        RAISE EXCEPTION 'a wide exact sum hid a reached division by zero';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request('RETURN ' || quotients || '+2/0 AS v') AS q(v numeric);
        RAISE EXCEPTION 'a wide quotient sum hid a reached zero divisor';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request(leading_divisions || '/0 AS v') AS q(v numeric);
        RAISE EXCEPTION 'a wide unit division run hid a reached zero divisor';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.query(NULL, prefix || ' AS v') AS q(v numeric);
        RAISE EXCEPTION 'direct SQL accepted a wide exact sum';
    EXCEPTION WHEN program_limit_exceeded THEN
        ASSERT SQLERRM = 'too many GQL scalar expression terms', SQLERRM;
    END;
END;
$$;
DO $$
DECLARE
    wide constant text := '$seed' || repeat('+1', 520);
    alternating constant text := '$seed' || repeat('+1-1', 260);
    args gql.parameter[];
    detail text;
BEGIN
    args := ARRAY[ROW('seed', gql.pack_exact_scalar(0.25::numeric))::gql.parameter];
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN ' || wide || ' AS v'));
    ASSERT (SELECT v = 526.25 AND scale(v) = 2
            FROM gql.request('RETURN ' || wide || '+2*3 AS v', args) AS q(v numeric)),
        'a parameter-led sequence preserves exact scale and product precedence';
    ASSERT (SELECT v = 255.25 AND scale(v) = 2
            FROM gql.request('RETURN $seed' || repeat('+2*3', 128) || '-513 AS v', args) AS q(v numeric)),
        'a parameter-led sequence applies each bounded product to the seed in order';
    ASSERT (SELECT v = 1024.25 AND scale(v) = 1000 FROM gql.request(
        'RETURN $seed' || repeat('+6/3*5-4/2', 128) || ' AS v', args) AS q(v numeric)),
        'replayed integer quotients keep the exact scale of each operand';
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN $seed' || repeat('* -1', 257) || ' AS v'));
    ASSERT (SELECT v = -0.25 AND scale(v) = 2 FROM gql.request(
        'RETURN $seed' || repeat('* -1', 257) || ' AS v', args) AS q(v numeric)),
        'a parameter-led unit product retains the parameter scale and factor signs';
    ASSERT (SELECT v = -0.25 AND scale(v) = 1000 FROM gql.request(
        'RETURN $seed' || repeat('/ -1', 257) || ' AS v', args) AS q(v numeric)),
        'a parameter-led unit quotient retains quotient scale and factor signs';
    BEGIN
        PERFORM FROM gql.request('RETURN $seed' || repeat('/ -1', 257) || ' AS v',
            ARRAY[ROW('seed', gql.pack_exact_scalar(('0.' || repeat('0',1000) || '1')::numeric))::gql.parameter])
            AS q(v numeric);
        RAISE EXCEPTION 'a compressed unit quotient lost its initial underflow';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - numeric value out of range', detail;
    END;
    ROLLBACK;
    ASSERT (SELECT v = 520.25 FROM gql.request('RETURN CASE ' ||
        repeat('WHEN FALSE THEN 0 ', 520) || 'ELSE ' || wide || ' END AS v', args) AS q(v numeric)),
        'compiled wide conditionals retain the ordered addition sequence';
    args := ARRAY[ROW('seed', gql.pack_property_scalar(9007199254740992::float8))::gql.parameter];
    ASSERT (SELECT v = 9007199254740992::float8
            FROM gql.request('RETURN ' || wide || ' AS v', args) AS q(v float8)),
        'each addition rounds before the next, rather than adding a folded delta';
    ASSERT (SELECT v = 9007199254740991::float8 FROM gql.request(
        'RETURN $seed' || repeat('+2/2-4/4', 128) || ' AS v', args) AS q(v float8)),
        'quotient terms replay rather than folding away distinct FLOAT operations';
    args := ARRAY[ROW('seed', gql.pack_property_scalar(0::float8))::gql.parameter];
    ASSERT (SELECT float8send(q.v) = float8send(s.v)
            FROM gql.request('RETURN $seed' || repeat('* -1', 257) || ' AS v', args) AS q(v float8),
                 gql.request('RETURN $seed * -1 AS v', args) AS s(v float8)),
        'a parameter-led FLOAT product preserves the sign of zero';
    args := ARRAY[ROW('seed', gql.pack_exact_scalar(repeat('9', 131072)::numeric))::gql.parameter];
    ASSERT (SELECT hit FROM gql.request(
        'RETURN CASE WHEN TRUE THEN TRUE ELSE (' || alternating || ') = $seed END AS hit', args)
            AS q(hit boolean)), 'a skipped chain is not evaluated';
    ASSERT (SELECT v IS NULL FROM gql.request('RETURN ' || alternating || '+$absent AS v',
        args || ROW('absent', gql.pack_null_parameter('numeric'))::gql.parameter) AS q(v numeric)),
        'a later NULL primary keeps the preceding overflowing chain unevaluated';
    ASSERT (SELECT v IS NULL FROM gql.request('RETURN $seed+1+$absent AS v',
        args || ROW('absent', gql.pack_null_parameter('numeric'))::gql.parameter) AS q(v numeric)),
        'the NULL guard also applies below the replay threshold';
    BEGIN
        PERFORM FROM gql.request('RETURN ' || alternating || ' AS v', args) AS q(v numeric);
        RAISE EXCEPTION 'a wide addition skipped an overflowing intermediate value';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - numeric value out of range', detail;
    END;
    ROLLBACK;
END;
$$;
DO $$
DECLARE
    wide constant text := repeat('+$step', 520);
    alternating constant text := repeat('+$step-$step', 260);
    interleaved constant text := repeat('+$step-$other', 128);
    unit_scaled constant text := repeat('+$step* -1', 128);
    signed_right constant text := repeat('+- $step', 520);
    args gql.parameter[] := ARRAY[ROW('step', gql.pack_exact_scalar(1::numeric))::gql.parameter];
    roster_args gql.parameter[];
    additive_roster text;
    product_roster text;
    wide_right constant text := 'RETURN 1' || repeat('+$step' || repeat('*2', 253) || '/2', 2) || ' AS v';
    detail text;
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN 1' || wide || ' AS v'));
    ASSERT (SELECT v = 523 FROM gql.request('RETURN 1' || wide || '+$step*2 AS v', args) AS q(v numeric)),
        'a repeated parameter run does not consume the following product term';
    ASSERT (SELECT v = 524 FROM gql.request('RETURN 1' || wide || '+$other AS v',
        args || ROW('other', gql.pack_exact_scalar(3::numeric))::gql.parameter) AS q(v numeric)),
        'a different parameter retains its own binding in the compacted run';
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN 1' || unit_scaled || ' AS v'));
    ASSERT (SELECT v = -125 FROM gql.request(
        'RETURN 1' || unit_scaled || '+$step*1*2 AS v', args) AS q(v numeric)),
        'unit-scaled terms keep the effective sign and leave a nonunit product intact';
    ASSERT (SELECT v = 9007199254740991::float8 FROM gql.request(
        'RETURN 9007199254740992E0' || repeat('+$step*1+$step* -1', 64) || ' AS v', args) AS q(v float8)),
        'unit-scaled terms preserve each rounded FLOAT operation';
    ASSERT (SELECT v IS NULL FROM gql.request('RETURN 1/0' || unit_scaled || ' AS v',
        ARRAY[ROW('step', gql.pack_null_parameter('numeric'))::gql.parameter]) AS q(v numeric)),
        'a NULL parameter in a unit product still guards the independent left term';
    BEGIN
        PERFORM FROM gql.request('RETURN 1' || unit_scaled || '+$step*1/0 AS v', args) AS q(v numeric);
        RAISE EXCEPTION 'a compacted parameter product hid a reached zero divisor';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN 1' || interleaved || ' AS v'));
    ASSERT (SELECT v = 257 FROM gql.request('RETURN 1' || repeat('+$step+1', 128) || ' AS v',
        args) AS q(v numeric)), 'a plain decimal operand can interleave with a captured parameter';
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN $step' || repeat('*2', 255) || ' > 0 AS v'));
    ASSERT (SELECT v = power(2::numeric, 255) AND scale(v) = 1000 FROM gql.request(
        'RETURN $step' || repeat('*2', 256) || '/2 AS v', args) AS q(v numeric)),
        'a long product keeps its exact value and the final divisor sets its scale';
    ASSERT (SELECT v = 257 FROM gql.request('RETURN 1' || repeat('+$step*2', 128) || ' AS v',
        args) AS q(v numeric)), 'repeated nonunit RHS products do not exhaust the scalar term budget';
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN 1' || signed_right || ' AS v'));
    ASSERT (SELECT v = -519 FROM gql.request('RETURN 1' || signed_right || ' AS v', args) AS q(v numeric)),
        'single signed right factors fit in a wide sum';
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN 1' || repeat('+-($step)', 520) || ' AS v'));
    ASSERT (SELECT v = 1 FROM gql.request('RETURN 1' || repeat('+-(-$step)+(-$step)', 260) || ' AS v',
        args) AS q(v numeric)), 'inner and outer signs occupy different positions in the roster';
    ASSERT (SELECT v = -power(2::numeric, 171) FROM gql.request(
        'RETURN $step' || repeat('* -(1+1)', 171) || ' AS v', args) AS q(v numeric)),
        'an outer unary sign applies to the whole grouped primary in a wide product';
    ASSERT (SELECT v = 521 FROM gql.request('RETURN 1' || repeat('--$step*2', 260) || ' AS v',
        args) AS q(v numeric)), 'adjacent minus tokens are allowed before a product, not a single factor';
    BEGIN
        PERFORM FROM gql.flag('RETURN 1' || signed_right || '--$step AS v');
        RAISE EXCEPTION 'a compacted sum accepted adjacent subtraction and unary minus on a single factor';
    EXCEPTION WHEN syntax_error THEN NULL;
    END;
    ASSERT (SELECT float8send(v) = float8send('-0'::float8) FROM gql.request(
        'RETURN -0E0' || signed_right || ' AS v',
        ARRAY[ROW('step', gql.pack_property_scalar(0::float8))::gql.parameter]) AS q(v float8)),
        'a signed right factor preserves negative FLOAT zero';
    BEGIN
        PERFORM FROM gql.request('RETURN 1' || signed_right || '+$absent+- $min_value AS v',
            args || ARRAY[ROW('absent', gql.pack_null_parameter('numeric'))::gql.parameter,
                          ROW('min_value', gql.pack_property_scalar('-2147483648'::integer))::gql.parameter])
            AS q(v numeric);
        RAISE EXCEPTION 'a NULL prefix hid a later standalone unary overflow';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - numeric value out of range', detail;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.request('RETURN 1/0' || repeat('+-($step)', 520) || '+-(-$min_value) AS v',
            args || ROW('min_value', gql.pack_property_scalar('-2147483648'::integer))::gql.parameter)
            AS q(v numeric);
        RAISE EXCEPTION 'a compacted term deferred an error inside a grouped primary';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - numeric value out of range', detail;
    END;
    ROLLBACK;
    ASSERT (SELECT v = -power(2::numeric, 171) FROM gql.request(
        'RETURN $step' || repeat('* -2', 171) || ' AS v', args) AS q(v numeric)),
        'signed literal factors keep their sign in a wide product';
    ASSERT (SELECT v FROM gql.request('RETURN ($step)' || repeat('*2', 255) ||
        '*(2) > 0 AS v', args) AS q(v boolean)),
        'parentheses around simple primaries do not exhaust the scalar term budget';
    ASSERT (SELECT v = power(2::numeric, 128) FROM gql.request(
        'RETURN 1' || repeat('*(1+1)*(1*2)', 64) || ' AS v') AS q(v numeric)),
        'bounded exact arithmetic inside factors remains separate from the product';
    ASSERT (SELECT float8send(v) = float8send('-0'::float8) FROM gql.request(
        'RETURN 0E0' || repeat('* -2E0', 255) || ' AS v') AS q(v float8)),
        'scientific literal factors preserve ordered FLOAT arithmetic and signed zero';
    ASSERT (SELECT v FROM gql.request('RETURN EXISTS { RETURN 0' ||
        repeat('*2', 255) || ' = 0 AS witness } AS v') AS q(v boolean)),
        'a literal zero product also fits inside a fixed nested RETURN';
    ASSERT (SELECT v = 43.5 AND scale(v) = 1000 FROM gql.request(
        'RETURN 1' || repeat('+$step*2/4', 85) || ' AS v', args) AS q(v numeric)),
        'a captured right term keeps the order and scale of several operators';
    ASSERT (SELECT v = 6120 FROM gql.request(
        'RETURN 0' || repeat('+$step*2*3*4*5', 51) || ' AS v', args) AS q(v numeric)),
        'a captured right term can contain five factors';
    ASSERT (SELECT v = -31 AND scale(v) = 2 FROM gql.request('RETURN 1' || interleaved || ' AS v',
        args || ROW('other', gql.pack_exact_scalar(1.25::numeric))::gql.parameter) AS q(v numeric)),
        'interleaved right operands retain their different values and exact scale';
    ASSERT (SELECT v = 9007199254740991::float8 FROM gql.request(
        'RETURN CASE ' || repeat('WHEN FALSE THEN 0 ', 520) ||
        'ELSE 9007199254740992' || interleaved || ' END AS v',
        ARRAY[ROW('step', gql.pack_property_scalar(1::float8))::gql.parameter,
              ROW('other', gql.pack_exact_scalar(1::numeric))::gql.parameter]) AS q(v float8)),
        'compiled interleaved operations promote to FLOAT and round in source order';
    ASSERT (SELECT v IS NULL FROM gql.request('RETURN 1/0' || interleaved || ' AS v',
        args || ROW('other', gql.pack_null_parameter('numeric'))::gql.parameter) AS q(v numeric)),
        'a distinct NULL right operand guards an overflowing or failing seed';
    BEGIN
        PERFORM FROM gql.request('RETURN 1' || interleaved || ' AS v LIMIT 0',
            args || ROW('other', gql.pack_property_scalar(TRUE))::gql.parameter) AS q(v numeric);
        RAISE EXCEPTION 'a nonnumeric captured operand was accepted on empty input';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
    END;
    ASSERT (SELECT v = 9007199254740991::float8
            FROM gql.request('RETURN 9007199254740992E0' || alternating || ' AS v', args) AS q(v float8)),
        'a repeated operand does not permit folding away distinct FLOAT operations';
    ASSERT (SELECT v = 521 FROM gql.request('RETURN CASE ' || repeat('WHEN FALSE THEN 0 ', 520) ||
        'ELSE 1' || wide || ' END AS v', args) AS q(v numeric)),
        'the compiled path also applies each operator to the repeated operand';
    SELECT array_agg(ROW('p' || i, gql.pack_exact_scalar(
               (CASE i WHEN 128 THEN 2 WHEN 255 THEN 3 ELSE 1 END)::numeric))::gql.parameter ORDER BY i),
           string_agg('+$p' || i, '' ORDER BY i), string_agg('*$p' || i, '' ORDER BY i)
      INTO roster_args, additive_roster, product_roster FROM generate_series(1, 255) AS s(i);
    additive_roster := 'RETURN 1' || repeat(additive_roster, 2) || ' AS v';
    product_roster := 'RETURN 1' || repeat(product_roster, 2) || ' AS v';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(additive_roster));
    ASSERT NOT EXISTS (SELECT FROM gql.flag(product_roster));
    ASSERT (SELECT v = 517 FROM gql.request(additive_roster, roster_args) AS q(v numeric)),
        'distinct additive terms share the scalar budget without a separate roster cap';
    ASSERT (SELECT v = 36 FROM gql.request(product_roster, roster_args) AS q(v numeric)),
        'product factors keep indices above 127 and at the end of the roster';
    ASSERT NOT EXISTS (SELECT FROM gql.flag(wide_right));
    ASSERT (SELECT v = 1 + power(2::numeric, 253) AND scale(v) = 1000
        FROM gql.request(wide_right, args) AS q(v numeric)),
        'a captured right term uses the shared budget and keeps its final divisor';
    args := ARRAY[ROW('step', gql.pack_null_parameter('numeric'))::gql.parameter];
    ASSERT (SELECT v IS NULL FROM gql.request('RETURN 1/0' || wide || ' AS v', args) AS q(v numeric)),
        'a repeated NULL parameter guards the unparenthesized left term';
    args := ARRAY[ROW('step', gql.pack_property_scalar(TRUE))::gql.parameter];
    BEGIN
        PERFORM FROM gql.request('RETURN 1' || wide || ' AS v LIMIT 0', args) AS q(v numeric);
        RAISE EXCEPTION 'a repeated nonnumeric parameter was accepted on empty input';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
    END;
END;
$$;
DO $$
DECLARE
    wide constant text := 'CASE ' || repeat('WHEN FALSE THEN FALSE ', 520) || 'ELSE ';
    product constant text := '$step' || repeat('*2', 255);
    sum constant text := '1' || repeat('+$step*2', 128);
    signed_product constant text := '$step' || repeat('* -$step', 171);
    args constant gql.parameter[] :=
        ARRAY[ROW('step', gql.pack_exact_scalar(1::numeric))::gql.parameter,
              ROW('minimum', gql.pack_property_scalar('-2147483648'::integer))::gql.parameter,
              ROW('missing', gql.pack_null_parameter('numeric'))::gql.parameter];
    prefix text;
    suffix text;
    expr text;
BEGIN
    FOREACH prefix IN ARRAY ARRAY['', wide] LOOP
        suffix := CASE WHEN prefix = '' THEN '' ELSE ' END' END || ' AS v';
        ASSERT (SELECT v FROM gql.request('RETURN ' || prefix ||
            signed_product || ' = -1' || suffix, args) AS q(v boolean)),
            'signed parameter factors retain their signs in either evaluator';
        ASSERT (SELECT v FROM gql.request('RETURN ' || prefix ||
            '(' || product || '* -$minimum*$missing) IS NULL' || suffix, args) AS q(v boolean)),
            'NULL guards a signed factor before negation of the minimum integer';
        ASSERT (SELECT v FROM gql.request('RETURN ' || prefix ||
            '(1/0+' || product || '*$missing) IS NULL' || suffix, args) AS q(v boolean)),
            'the compressed right term checks NULL before evaluating the additive left side';
        ASSERT (SELECT v FROM gql.request('RETURN ' || prefix ||
            '(' || product || '/0*$missing) IS NULL' || suffix, args) AS q(v boolean)),
            'the same product checks a later NULL before applying any operators';
        FOREACH expr IN ARRAY ARRAY['(' || product || '/0)*$missing', sum || '+$missing+$step/0',
            product || '*(1/0)', '($missing)' || repeat('*2', 255) || '*(1/0)',
            product || '/0* -$minimum'] LOOP
            BEGIN
                PERFORM FROM gql.request('RETURN ' || prefix ||
                    '(' || expr || ') IS NULL' || suffix, args) AS q(v boolean);
                RAISE EXCEPTION 'a compressed expression suppressed a reached operator';
            EXCEPTION WHEN division_by_zero THEN NULL;
            END;
            ROLLBACK;
        END LOOP;
        FOREACH expr IN ARRAY ARRAY['1E308*1E308+' || product || '/0',
            product || '* -$minimum/0',
            '($missing)' || repeat('*2', 255) || '*(-$minimum)'] LOOP
            BEGIN
                PERFORM FROM gql.request('RETURN ' || prefix ||
                    '(' || expr || ') IS NULL' || suffix, args) AS q(v boolean);
                RAISE EXCEPTION 'a compressed expression suppressed a reached overflow';
            EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
            END;
            ROLLBACK;
        END LOOP;
    END LOOP;
END;
$$;
DO $$
DECLARE
    source text;
    state text;
    detail text;
BEGIN
    FOR source IN VALUES ('RETURN CASE WHEN FALSE THEN EXISTS { () } ELSE FALSE END AS hit'),
                         ('RETURN missing IS NULL AS hit LIMIT 0'),
                         ('RETURN EXISTS { RETURN * } AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'a request accepted an invalid graph context or binding: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
            ASSERT state = '42000' AND detail = 'Status: error: syntax error or access rule violation',
                state || ': ' || detail || ': ' || source;
        END;
        BEGIN
            PERFORM FROM gql.query(NULL, source) AS t(hit boolean);
            RAISE EXCEPTION 'a direct query accepted an invalid graph context or binding: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
            ASSERT state = '42000' AND detail = '', state || ': ' || detail || ': ' || source;
        END;
    END LOOP;
END;
$$;
DO $$
DECLARE
    amount constant numeric := 9007199254740993.00000000000000000100;
    parameters constant gql.parameter[] :=
        ARRAY[ROW('amount', gql.pack_exact_scalar(amount))::gql.parameter];
    detail text;
BEGIN
    ASSERT (SELECT v = amount AND scale(v) = scale(amount)
                   AND total = amount AND scale(total) = scale(amount)
                   AND NOT same_float AND t.found
        FROM gql.request('RETURN $amount AS v, SUM($amount) AS total,
                                $amount = 9007199254740992e0 AS same_float,
                                EXISTS { RETURN CASE WHEN $amount > 9007199254740993
                                                     THEN TRUE ELSE 1 / 0 = 0 END AS witness } AS found',
                         parameters)
        AS t(v numeric, total numeric, same_float boolean, found boolean)),
        'exact request parameters retain scale, exceed INTEGER and FLOAT precision, and bind in nested reads';
    ASSERT NOT EXISTS (SELECT FROM gql.request('RETURN 1 AS v LIMIT $take',
        ARRAY[ROW('take', gql.pack_exact_scalar(0::numeric))::gql.parameter]) AS t(v numeric));
    BEGIN
        PERFORM FROM gql.request('RETURN 1 AS v LIMIT $take',
            ARRAY[ROW('take', gql.pack_exact_scalar(0.0::numeric))::gql.parameter]) AS t(v numeric);
        RAISE EXCEPTION 'a request accepted a nonzero-scale exact page count';
    EXCEPTION WHEN SQLSTATE '22G03' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - invalid value type', detail;
    END;
    ROLLBACK;
END;
$$;
DO $$
DECLARE
    parameters constant gql.parameter[] :=
        ARRAY[ROW('int_min', gql.pack_property_scalar((-2147483648)::integer))::gql.parameter];
    source constant text := 'RETURN TRUE' || repeat(' AND -SUM($int_min) = 2147483648', 520);
    detail text;
BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.flag(source || ' AS v'));
    ASSERT (SELECT v FROM gql.request(source || ' AS v', parameters) AS q(v boolean)),
        'compiled unit SUM must preserve its widened result when applying unary minus';
    BEGIN
        PERFORM FROM gql.request(source || ' AND -MIN($int_min) = 2147483648 AS v', parameters) AS q(v boolean);
        RAISE EXCEPTION 'a compiled unit MIN did not preserve its INTEGER result';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - numeric value out of range', detail;
    END;
    ROLLBACK;
END;
$$;
DO $$
DECLARE
    parameters constant gql.parameter[] := ARRAY[
        ROW('truth', gql.pack_null_parameter('boolean'))::gql.parameter,
        ROW('whole', gql.pack_null_parameter('integer'))::gql.parameter,
        ROW('approx', gql.pack_null_parameter('double precision'))::gql.parameter,
        ROW('word', gql.pack_null_parameter('text'))::gql.parameter,
        ROW('amount', gql.pack_null_parameter('numeric', 9))::gql.parameter
    ];
    source text;
    detail text;
BEGIN
    ASSERT (SELECT b IS NULL AND i IS NULL AND f IS NULL AND s IS NULL AND v IS NULL
        FROM gql.request('RETURN $truth AS b, $whole AS i, $approx AS f, $word AS s, $amount AS v',
                         parameters)
        AS t(b boolean, i integer, f double precision, s gql.property_scalar, v numeric)),
        'typed request NULLs project as SQL NULL in their declared type';
    ASSERT (SELECT v = 7 AND scale(v) = 9 AND f = 2 AND len = 2 AND hit
        FROM gql.request($gql$RETURN COALESCE($amount, 7) AS v,
                                     CASE WHEN FALSE THEN $approx ELSE 2 END AS f,
                                     CHAR_LENGTH(COALESCE($word, '\u0000a')) AS len,
                                     EXISTS { RETURN CASE WHEN ($whole = 0) IS NULL
                                                          THEN 1 ELSE 1 / 0 END AS test } AS hit$gql$,
                         parameters)
        AS t(v numeric, f double precision, len integer, hit boolean)),
        'NULL arms contribute type and scale even when not selected';
    FOR source IN VALUES ('RETURN ($truth + 1) IS NULL AS hit LIMIT 0'),
                         ('RETURN ($word = 1) IS NULL AS hit LIMIT 0'),
                         ('RETURN EXISTS { RETURN COALESCE($amount, TRUE) AS bad } AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source, parameters) AS t(hit boolean);
            RAISE EXCEPTION 'a request disregarded a NULL parameter type: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
        END;
    END LOOP;
    ASSERT (SELECT fallback = 1 FROM gql.request('RETURN COALESCE($p, 1) AS fallback',
        ARRAY[ROW('p', NULL)::gql.parameter]) AS t(fallback numeric)),
        'the legacy SQL NULL field remains context-typed';
    BEGIN
        PERFORM FROM gql.request('RETURN 1 AS v LIMIT $amount', parameters) AS t(v numeric);
        RAISE EXCEPTION 'a request accepted a NULL page count';
    EXCEPTION WHEN null_value_not_allowed THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - null value not allowed', detail;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.query_typed(NULL, 'RETURN $truth AS b', parameters) AS t(b boolean);
        RAISE EXCEPTION 'direct SQL accepted a typed NULL parameter';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        PERFORM gql.pack_property_map(ARRAY['p'], ARRAY[gql.pack_null_parameter('integer')]);
        RAISE EXCEPTION 'a parameter frame was stored in a graph property map';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
END;
$$;
DO $$
DECLARE
    midpoint constant numeric := gql._float_to_exact_numeric('5e-324'::double precision) * 0.5;
    step constant numeric := '1e-1075'::numeric;
    tiny constant text := 'RETURN -1e-4_00 AS n';
    detail text;
BEGIN
    ASSERT (SELECT encode(float8send(below), 'hex') = '0000000000000000'
               AND encode(float8send(at_tie), 'hex') = '8000000000000000'
               AND encode(float8send(above), 'hex') = '0000000000000001'
        FROM gql.request(format('RETURN %se0 AS below, -%se0 AS at_tie, %se0 AS above',
                                 midpoint - step, midpoint, midpoint + step))
            AS t(below double precision, at_tie double precision, above double precision)),
        'nearest-even literal conversion around the midpoint preserves signed zero';
    ASSERT (SELECT encode(float8send(n), 'hex') = '8000000000000000'
            FROM gql.request(tiny) AS t(n double precision));
    ASSERT NOT EXISTS (SELECT FROM gql.flag(tiny));
    BEGIN
        PERFORM FROM gql.query(NULL, tiny) AS t(n double precision);
        RAISE EXCEPTION 'direct SQL no longer rejects a FLOAT literal that rounds to zero';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = '', detail;
    END;
END;
$$;
DO $$
DECLARE
    source text;
    detail text;
BEGIN
    FOR source IN VALUES ('RETURN (1 / 0.0) IS NULL AS hit'),
                         ('RETURN (1e0 / -0e0) IS NULL AS hit'),
                         ('RETURN (1e0 / 0) IS NULL AS hit'),
                         ('RETURN EXISTS { RETURN 1.0 / -0e0 AS v } AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'a request divided by zero: %', source;
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail || ': ' || source;
        END;
        ROLLBACK;
        BEGIN
            PERFORM FROM gql.query(NULL, source) AS t(hit boolean);
            RAISE EXCEPTION 'a direct query divided by zero: %', source;
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = '', detail || ': ' || source;
        END;
    END LOOP;
    ASSERT (SELECT exact_null AND float_null AND skipped AND quotient = 0.5
        FROM gql.request('RETURN (NULL / 0) IS NULL AS exact_null,
                                 (NULLIF(1e0, 1e0) / -0e0) IS NULL AS float_null,
                                 CASE WHEN FALSE THEN (1e0 / 0e0) = 0e0 ELSE TRUE END AS skipped,
                                 1e0 / 2e0 AS quotient')
        AS t(exact_null boolean, float_null boolean, skipped boolean, quotient double precision)),
        'NULL division, lazy branches, and nonzero division keep their existing results';
    FOR source IN VALUES
        ($gql$RETURN CASE WHEN 1 / 0 = 0 THEN 'a' ELSE 'b' END = NULL AS hit$gql$),
        ($gql$RETURN NULL < CASE WHEN 1 / 0 = 0 THEN 'a' ELSE 'b' END AS hit$gql$),
        ($gql$RETURN UNKNOWN = CASE WHEN 1 / 0 = 0 THEN TRUE ELSE FALSE END AS hit$gql$),
        ($gql$RETURN CASE WHEN 1 / 0 = 0 THEN '\u0000a' ELSE '\u0000b' END > NULL AS hit$gql$),
        ($gql$RETURN CASE WHEN 1 / 0 = 0 THEN 1e0 ELSE 2e0 END < NULL AS hit$gql$),
        ($gql$RETURN CAST(NULL AS FLOAT) < CASE WHEN 1 / 0 = 0 THEN 1e0 ELSE 2e0 END AS hit$gql$)
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'a request skipped a comparison predicand: %', source;
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail || ': ' || source;
        END;
        ROLLBACK;
        ASSERT (SELECT hit IS NULL FROM gql.query(NULL, source) AS t(hit boolean)),
            'direct SQL changed NULL-comparison evaluation: ' || source;
    END LOOP;
    ASSERT (SELECT unknown_comparison IS NULL AND exact_order AND float_order
        FROM gql.request($gql$
            RETURN CAST(NULL AS FLOAT) < 1e0 AS unknown_comparison,
                   0.1 < 0.1e0 AS exact_order, -1e0 < 1e0 AS float_order
        $gql$) AS t(unknown_comparison boolean, exact_order boolean, float_order boolean)),
        'comparison still preserves Unknown and binary64 ordering';
END;
$$;
DO $$
DECLARE
    source text;
    detail text;
BEGIN
    FOR source IN VALUES ('RETURN (1 / 0 * NULL * 7) IS NULL AS hit'),
                         ('RETURN (1 / 0 + NULL) IS NULL AS hit'),
                         ('RETURN (1e0 / 0e0 * (NULL + 2)) IS NULL AS hit'),
                         ('RETURN (1e0 / 0 + 1 / 0 * NULL) IS NULL AS hit')
    LOOP
        ASSERT (SELECT hit FROM gql.request(source) AS t(hit boolean)), source;
        BEGIN
            PERFORM FROM gql.query(NULL, source) AS t(hit boolean);
            RAISE EXCEPTION 'a direct query no longer evaluates division: %', source;
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
    END LOOP;
    FOR source IN VALUES ('RETURN (NULL + 1 / 0) IS NULL AS hit'),
                         ('RETURN ((1 / 0) * NULL) IS NULL AS hit'),
                         ('RETURN (1 / 0 * COALESCE(NULL, 5)) IS NULL AS hit'),
                         ('RETURN (NULL * CASE WHEN 1 / 0 > 0 THEN 2 END) IS NULL AS hit'),
                         ('RETURN (CASE WHEN 1 / 0 > 0 THEN 2e0 END / NULL) IS NULL AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'NULL masked an error outside its numeric expression: %', source;
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
        END;
        ROLLBACK;
    END LOOP;
    ASSERT (SELECT hit FROM gql.request('RETURN CASE WHEN FALSE THEN
        (NULL * CASE WHEN 1 / 0 > 0 THEN 2 END) IS NULL ELSE TRUE END AS hit')
        AS t(hit boolean)), 'a multiplication in an unselected arm still does not evaluate its primaries';
    ASSERT (SELECT hit FROM gql.query(NULL, 'RETURN (NULL * CASE WHEN 1 / 0 > 0 THEN 2 END) IS NULL AS hit')
        AS t(hit boolean)), 'direct SQL retains NULL handling for computed operands';
    ASSERT (SELECT hit FROM gql.request('RETURN DISTINCT 2 + 3 = 5 AS hit
        ORDER BY ((2) + 3 = 5)') AS t(hit boolean)),
        'parentheses that do not change the arithmetic scope still permit result reuse';
    source := format('RETURN %s(1 + 2%s * 3) = 9 AS hit', repeat('(', 1024), repeat(')', 1024));
    ASSERT (SELECT hit FROM gql.request(source) AS t(hit boolean))
        AND NOT EXISTS (SELECT FROM gql.flag(source)),
        'redundant value parentheses are core without eliding the inner addition scope';
    BEGIN
        PERFORM FROM gql.request(format('RETURN (%s1 / 0%s * NULL) IS NULL AS hit',
            repeat('(', 1024), repeat(')', 1024))) AS t(hit boolean);
        RAISE EXCEPTION 'a redundant parenthesis run changed the scope of NULL arithmetic';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    FOR source IN VALUES
        ('RETURN (1 / 0 * NULL) IS NULL AS hit ORDER BY ((1 / 0) * NULL) IS NULL LIMIT 0'),
        ('RETURN TRUE AS hit ORDER BY (1 / 0 * NULL) IS NULL, ((1 / 0) * NULL) IS NULL')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'a sort key reused an expression with a different arithmetic scope: %', source;
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
        END;
        ROLLBACK;
    END LOOP;
END;
$$;
DO $$
DECLARE
    expr text;
    detail text;
BEGIN
    FOREACH expr IN ARRAY ARRAY[
        '1e-323 * -0.49999999999999994e0',
        '5e-324 / 1.0000000000000002e0',
        '5e-324 * 0.75',
        '5e-324 / 1.5',
        format('0e0 - 0.%s4', repeat('0', 323)),
        format('5e-324 - 0.%s1', repeat('0', 323))
    ] LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN ' || expr || ' AS v') AS q(v double precision);
            RAISE EXCEPTION 'a request rounded an out-of-range exponent into range: %', expr;
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - numeric value out of range', detail || ': ' || expr;
        END;
        ROLLBACK;
        ASSERT (SELECT float8send(abs(v)) = decode('0000000000000001', 'hex')
            FROM gql.query(NULL, 'RETURN ' || expr || ' AS v') AS q(v double precision)),
            'direct SQL still rounds to the least subnormal: ' || expr;
    END LOOP;
    FOREACH expr IN ARRAY ARRAY[
        '5e-324 / 3e0',
        '5e-324 * 0.1',
        '1e308 * 2e0',
        '1e308 / 0.5',
        '1e308 + 1e308',
        '-1e308 - 1e308',
        format('1e308 + 1%s', repeat('0', 308)),
        format('0e0 - 0.%s1', repeat('0', 324)),
        format('2e-323 - 0.%s19', repeat('0', 322))
    ] LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN ' || expr || ' AS v') AS q(v double precision);
            RAISE EXCEPTION 'a request FLOAT result exceeded its exponent range: %', expr;
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - numeric value out of range', detail || ': ' || expr;
        END;
        ROLLBACK;
        BEGIN
            PERFORM FROM gql.query(NULL, 'RETURN ' || expr || ' AS v') AS q(v double precision);
            RAISE EXCEPTION 'a direct query accepted an out-of-range FLOAT result: %', expr;
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = '', detail || ': ' || expr;
        END;
    END LOOP;
    ASSERT (SELECT float8send(at_min) = decode('0000000000000001', 'hex')
               AND float8send(rounded) = decode('0000000000000001', 'hex')
               AND float8send(mixed) = decode('0000000000000001', 'hex')
               AND float8send(difference) = decode('0000000000000001', 'hex')
               AND float8send(cancelled) = decode('0000000000000000', 'hex')
               AND float8send(zero) = decode('8000000000000000', 'hex')
        FROM gql.request(format('RETURN 1e-323 / 2e0 AS at_min, 5e-324 * 1.25e0 AS rounded,
                                 1e-323 * 0.5 AS mixed, -0e0 + -0e0 AS zero,
                                 1e-323 - 5e-324 AS difference, 1e308 - %s AS cancelled',
                                 gql._float_to_exact_numeric(1e308::double precision)))
        AS q(at_min double precision, rounded double precision, mixed double precision, zero double precision,
             difference double precision, cancelled double precision)),
        'the exponent floor admits in-range subnormals, mixed cancellation, and signed zero';
END;
$$;
DO $$
DECLARE
    largest constant text := repeat('9', 131072);
    smallest constant text := '0.' || repeat('0', 16382) || '1';
    sample record;
    source text;
    detail text;
BEGIN
    FOR sample IN VALUES
        ('addition', largest || ' + 1'),
        ('subtraction', '-' || largest || ' - 1'),
        ('product magnitude', largest || ' * 10'),
        ('quotient magnitude', largest || ' / 0.1'),
        ('product scale', smallest || ' * 0.1'),
        ('quotient rounded to zero', smallest || ' / 10')
    LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN ' || sample.column2 || ' AS v') AS q(v numeric);
            RAISE EXCEPTION 'exact arithmetic exceeded the supported range: %', sample.column1;
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - numeric value out of range',
                detail || ': ' || sample.column1;
        END;
        ROLLBACK;
        BEGIN
            PERFORM FROM gql.query(NULL, 'RETURN ' || sample.column2 || ' AS v') AS q(v numeric);
            RAISE EXCEPTION 'a direct query accepted an out-of-range exact result: %', sample.column1;
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = '', detail || ': ' || sample.column1;
        END;
    END LOOP;
    ASSERT (SELECT digits = largest::numeric AND scale(digits) = 1000
                   AND fine = smallest::numeric AND scale(fine) = 16383
                   AND quotient = ('0.' || repeat('6', 999) || '7')::numeric AND scale(quotient) = 1000
            FROM gql.request(format('RETURN %s / 1 AS digits, %s * 1 AS fine, 2 / 3 AS quotient',
                 largest, smallest)) AS q(digits numeric, fine numeric, quotient numeric)),
        'exact quotients retain 131072 integral digits and round once at scale 1000';
    ASSERT (SELECT quotient = 2::numeric / 3 AND scale(quotient) = scale(2::numeric / 3)
            FROM gql.query(NULL, 'RETURN 2 / 3 AS quotient') AS q(quotient numeric)),
        'direct SQL retains PostgreSQL quotient scale';
    FOR sample IN VALUES
        ('RETURN (%1$s * 1) IS NULL AS hit ORDER BY (%1$s * %2$s) IS NULL', false),
        ('RETURN TRUE AS hit ORDER BY (%1$s * 1) IS NULL, (%1$s * %2$s) IS NULL', true),
        ('RETURN EXISTS { RETURN (%1$s * 1) IS NULL AS unused
          ORDER BY (%1$s * %2$s) IS NULL LIMIT 0 } AS hit', false)
    LOOP
        ASSERT (SELECT hit IS NOT DISTINCT FROM sample.column2
                FROM gql.request(format(sample.column1, smallest, '1.0')) AS q(hit boolean)),
            sample.column1;
        ASSERT (SELECT hit IS NOT DISTINCT FROM sample.column2
                FROM gql.request(format(sample.column1, smallest, '0.1')) AS q(hit boolean)),
            sample.column1;
    END LOOP;
    FOR source IN VALUES
        ('RETURN (%1$s * 1) IS NULL AS hit ORDER BY (%1$s * %2$s)'),
        ('RETURN TRUE AS hit ORDER BY (%1$s * 1) IS NULL, (%1$s * %2$s)'),
        ('RETURN EXISTS { RETURN (%1$s * 1) IS NULL AS unused
          ORDER BY (%1$s * %2$s) LIMIT 0 } AS hit')
    LOOP
        -- The extra scale from 1.0 contributes only a trailing zero.
        PERFORM FROM gql.request(format(source, smallest, '1.0')) AS q(hit boolean);
        BEGIN
            PERFORM FROM gql.request(format(source, smallest, '0.1')) AS q(hit boolean);
            RAISE EXCEPTION 'a sort expression failed to report a lost fractional digit: %', source;
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - numeric value out of range',
                detail || ': ' || source;
        END;
        ROLLBACK;
    END LOOP;
    ASSERT (SELECT hit FROM gql.request('RETURN DISTINCT 1.0 = 1 AS hit ORDER BY 01.0 = 1')
        AS q(hit boolean)), 'equivalent exact literals of the same scale still permit result reuse';
    ASSERT (SELECT hit FROM gql.query(NULL, 'RETURN DISTINCT 1 = 1 AS hit ORDER BY 1.0 = 1')
        AS q(hit boolean)), 'direct SQL retains value-based result reuse';
END;
$$;
DO $$
DECLARE
    half constant text := '0.' || repeat('0', 999) || '5';
    unit constant numeric := ('0.' || repeat('0', 999) || '1')::numeric;
BEGIN
    ASSERT (SELECT pos = unit AND neg = -unit AND scale(pos) = 1000 AND scale(neg) = 1000
            FROM gql.request(format('RETURN %s / 10 AS pos, -%s / 10 AS neg', half, half))
                AS q(pos numeric, neg numeric)),
        'an exact half at the last declared position rounds away from zero';
    ASSERT (SELECT chosen = 7 AND scale(chosen) = 1000
                   AND scale(product_arm) = 1004 AND product_arm = 1
            FROM gql.request('RETURN CASE WHEN TRUE THEN 7 ELSE 1 / 0 END AS chosen,
                              COALESCE(1, (1 / 0) * 0.0002) AS product_arm')
                 AS q(chosen numeric, product_arm numeric)),
        'unused quotient arms contribute declared scale without being evaluated';
END;
$$;
DO $$
BEGIN
    ASSERT (SELECT seen IS TRUE AND chosen IS FALSE AND missing IS NULL
                   AND caption = '東京' AND amount = 1.2500 AND scale(amount) = 4
                   AND count_value = 7 AND envelope = 'true'::jsonb
            FROM gql.request($gql$
                RETURN TRUE AS seen, CASE WHEN TRUE THEN FALSE END AS chosen,
                       UNKNOWN AS missing, '東京' AS caption, 1.2500 AS amount,
                       CASE WHEN TRUE THEN CAST(7 AS INTEGER) END AS count_value,
                       TRUE AS envelope
            $gql$) AS t(seen boolean, chosen boolean, missing boolean, caption text,
                         amount numeric, count_value integer, envelope jsonb)),
        'known scalar results use native carriers without losing scale or changing JSONB compatibility';
    ASSERT NOT EXISTS (SELECT FROM gql.request('RETURN TRUE AS flag LIMIT 0') AS t(flag boolean)),
        'a well-typed empty result does not need a value to resolve its carrier';
    ASSERT (SELECT u.utf8 = decode('610062', 'hex')
            FROM gql.request($gql$RETURN TRUE AS flag, 'a\u0000b' AS payload$gql$)
                 AS q(flag boolean, payload gql.property_scalar),
                 LATERAL gql.unpack_property_scalar(q.payload) AS u WHERE q.flag),
        'native and lossless framed results can share a row';
    ASSERT (SELECT flag IS NULL AND contextual IS NULL AND witness
            FROM gql.request('RETURN NULL AS flag, NULL + 1 AS contextual,
                              EXISTS { RETURN DISTINCT (NULL) AS item ORDER BY item } AS witness')
                 AS t(flag boolean, contextual numeric, witness boolean)),
        'bare NULL defaults to Boolean even in a nested RETURN, not in numeric context';
    ASSERT (SELECT flag IS NULL
            FROM gql.request('RETURN DISTINCT (NULL) AS flag ORDER BY flag LIMIT 1') AS t(flag boolean)),
        'parentheses, distinctness and alias sorting retain the NULL result carrier';
    ASSERT (SELECT flag IS NULL
            FROM gql.request('RETURN NULL AS flag') AS t(flag jsonb)),
        'the fallback Boolean result still supports the JSONB transport';
    BEGIN
        PERFORM FROM gql.request('RETURN NULL AS flag LIMIT 0') AS t(flag integer);
        RAISE EXCEPTION 'a SQL record declaration overrode the GQL NULL result type';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(NULL, 'RETURN NULL AS flag') AS t(flag boolean);
        RAISE EXCEPTION 'direct SQL accepted the request-only Boolean NULL result carrier';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(NULL, 'RETURN TRUE AS flag') AS t(flag boolean);
        RAISE EXCEPTION 'the direct SQL representation changed';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
END;
$$;
DO $$
BEGIN
    ASSERT (SELECT searched IS NULL AND simple_value IS NULL AND coalesced IS NULL AND compared IS NULL
            FROM gql.request($gql$
                RETURN DISTINCT CASE WHEN TRUE THEN (NULL) END AS searched,
                       CASE 0 WHEN 0 THEN NULL ELSE (NULL) END AS simple_value,
                       COALESCE((NULL), CASE WHEN FALSE THEN (NULL) END, (NULL)) AS coalesced,
                       NULLIF((NULL), 5) AS compared ORDER BY coalesced
            $gql$) AS t(searched boolean, simple_value boolean, coalesced boolean, compared boolean)),
        'conditional RETURN results without a contextual type default to nullable BOOLEAN';
    ASSERT (SELECT chosen = 1 AND scale(chosen) = 2 AND contextual IS NULL AND framed = 'text'
            FROM gql.request($gql$
                RETURN COALESCE(CASE WHEN TRUE THEN (NULL) END, 1.00) AS chosen,
                       COALESCE((NULL), (NULL)) + 1 AS contextual,
                       CASE WHEN TRUE THEN 'text' ELSE NULLIF((NULL), 5) END AS framed
            $gql$) AS t(chosen numeric, contextual numeric, framed text)),
        'the fallback does not type conditional arms or operands that have their own context';
    BEGIN
        PERFORM FROM gql.request('RETURN NULLIF((NULL), 1 / 0) AS v LIMIT 0') AS t(v boolean);
        RAISE EXCEPTION 'a conditional result type discarded evaluation of a NULLIF comparand';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    BEGIN
        PERFORM FROM gql.query(NULL, 'RETURN CASE WHEN TRUE THEN (NULL) END AS v') AS t(v boolean);
        RAISE EXCEPTION 'direct SQL accepted the request-only Boolean conditional result carrier';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
END;
$$;
DO $$
BEGIN
    ASSERT (SELECT searched = 1 AND scale(searched) = 3
                   AND simple = 1.2 AND scale(simple) = 4
                   AND coalesced = 2 AND scale(coalesced) = 1
                   AND product = 2 AND scale(product) = 5
                   AND skipped = 4 AND scale(skipped) = 3
                   AND missing IS NULL AND approx = 1::double precision
            FROM gql.request($gql$
                RETURN CASE WHEN TRUE THEN 1 ELSE 2.000 END AS searched,
                       CASE 0 WHEN 0 THEN 1.2 ELSE 4.5000 END AS simple_value,
                       COALESCE(NULLIF(1.0, 1), 2) AS coalesced,
                       (CASE WHEN TRUE THEN 2 ELSE 3.000 END) * 1.00 AS product_value,
                       CASE WHEN TRUE THEN 4 ELSE CAST('unused' AS INTEGER) + 1.230 END AS skipped,
                       CASE WHEN FALSE THEN 1.000 END AS missing,
                       CASE WHEN TRUE THEN 1 ELSE 2e0 END AS approx
            $gql$) AS t(searched numeric, simple numeric, coalesced numeric,
                         product numeric, skipped numeric, missing numeric, approx double precision)),
        'exact conditional results carry the maximum declared scale without evaluating skipped arms';
    ASSERT (SELECT v = 1 AND scale(v) = 16383
            FROM gql.request(format('RETURN COALESCE(1, 0.%s1) AS v', repeat('0', 16382)))
                AS t(v numeric)),
        'the largest supported scale can pad a shorter exact branch';
    -- Exercise the pre-§20.1 extension explicitly, only within these assertions.
    SET LOCAL pg_gql.legacy_vertical_subexpressions = on;
    ASSERT (SELECT a = 1 AND scale(a) = 3 AND b = 2 AND scale(b) = 2
                   AND c = 4.1 AND scale(c) = 5
            FROM gql.request('RETURN COALESCE(1, SUM(4.000)) AS a, COALESCE(2, MAX(3.00)) AS b,
                COALESCE(MIN(4.1), 5.00000) AS c') AS t(a numeric, b numeric, c numeric)),
        'exact SUM, MIN, and MAX contribute their operand scales to a conditional result';
    ASSERT (SELECT i = 3 AND scale(i) = 19 AND d = 2.50 AND scale(d) = 21
                   AND skipped = 1 AND scale(skipped) = 1019 AND f = 2
            FROM gql.request('RETURN AVG(CAST(3 AS INTEGER)) AS i, AVG(2.50) AS d,
                COALESCE(1, AVG(1 / 0)) AS skipped, AVG(2e0) AS f')
                AS t(i numeric, d numeric, skipped numeric, f double precision)),
        'a skipped AVG contributes its declared scale without evaluating its operand';
    BEGIN
        PERFORM FROM gql.request('RETURN COALESCE(NULL, AVG(1 / 0)) AS mean LIMIT 0') AS t(mean numeric);
        RAISE EXCEPTION 'a terminal limit suppressed a selected standalone aggregate error';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    SET LOCAL pg_gql.legacy_vertical_subexpressions = on;
    SET LOCAL pg_gql.legacy_vertical_subexpressions = off;
    ASSERT (SELECT mean = tiny::numeric AND scale(mean) = 16383
            FROM (VALUES ('0.' || repeat('0', 16382) || '1')) AS input(tiny)
            CROSS JOIN LATERAL gql.request(format('RETURN AVG(%s) AS mean', tiny)) AS t(mean numeric)),
        'exact AVG retains the largest input scale without exceeding numeric range';
    ASSERT (SELECT v::text = '3.00' FROM gql.request('RETURN COALESCE(3, 5.00) AS v') AS t(v jsonb))
        AND (SELECT v::text = '3' FROM gql.query(NULL, 'RETURN COALESCE(3, 5.00) AS v') AS t(v jsonb)),
        'the legacy JSONB carrier in requests preserves scale without changing the direct SQL API';
END;
$$;
DO $$
DECLARE g text := 'query "graph';
        invalid text;
BEGIN
    PERFORM gql.create_graph(g);
    ASSERT (SELECT rows = 1 AND present = 1 AND missing = 0 FROM gql.query(g,
        'RETURN COUNT(*) AS rows, COUNT(7) AS present, COUNT(NULL) AS missing')
        AS t(rows bigint, present bigint, missing bigint)),
        'standalone RETURN sees one input row even on an empty graph';
    ASSERT (SELECT total = 9007199254740993 AND mean = 2 AND scale(mean) = scale(2::numeric / 1)
                    AND least_value = 'Z' AND greatest_value
        FROM gql.query(g, $gql$
            RETURN SUM(9007199254740993) AS total, AVG(2) AS mean,
                   MIN('Z') AS least_value, MAX(TRUE) AS greatest_value
        $gql$) AS t(total numeric, mean numeric, least_value text, greatest_value boolean)),
        'aggregate literal operands retain their natural scalar types without explicit casts';
    ASSERT (SELECT least_value IS NULL AND greatest_value IS NULL FROM gql.query(g,
        'RETURN MIN(UNKNOWN) AS least_value, MAX(CASE WHEN TRUE THEN UNKNOWN END) AS greatest_value')
        AS t(least_value boolean, greatest_value boolean)),
        'UNKNOWN is a Boolean null even as the only typed result of a CASE operand';
    BEGIN
        PERFORM FROM gql.query(NULL, 'RETURN MAX(CASE WHEN 1 / 0 > 0 THEN (NULL) END) LIMIT 0')
            AS t(greatest_value jsonb);
        RAISE EXCEPTION 'a null-typed extremum skipped evaluation of its operand';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ASSERT (SELECT answer = 42 AND rows = 1 FROM gql.query(g,
        'SELECT ALL CAST($n AS INTEGER) AS answer, COUNT(*) AS rows;', '{"n":42}')
        AS t(answer integer, rows bigint)), 'SELECT without FROM uses the unit input';
    PERFORM gql.create_node(g, '{"name":"Ada","age":30,"null_value":null}');
    PERFORM gql.create_node(g, '{"name":"Bob","age":40,"truth":true,"nested":{"x":1}}');
    PERFORM gql.create_node(g, '{"name":"Eve","age":-1.5}');
    PERFORM gql.create_edge(g, '1', '2', 'KNOWS', '{"rank":1}');
    PERFORM gql.create_edge(g, '1', '2', 'KNOWS', '{"rank":2}');
    PERFORM gql.create_edge(g, '2', '2', 'LOOP');
    PERFORM gql.create_edge(g, '2', '1', 'BACK');
    ASSERT (SELECT count(*) = 2 FROM gql.query(g,
        'MATCH (a) /* before */ -[e:KNOWS /* inside filler */]-> /* after */ (b) RETURN e')
        AS t(e gql.edge_value)),
        'separators are legal between whole edge delimiters and neighboring tokens';
    FOREACH invalid IN ARRAY ARRAY[
        'MATCH ()- [e]->() RETURN e',
        'MATCH ()<-/* split */[e]-() RETURN e',
        'MATCH ()-[e] ->() RETURN e',
        'MATCH ()-[e]/* split */-() RETURN e'
    ] LOOP
        BEGIN
            PERFORM FROM gql.query(g, invalid) AS t(e gql.edge_value);
            RAISE EXCEPTION 'a split edge delimiter executed: %', invalid;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.flag(invalid);
            RAISE EXCEPTION 'flagging accepted a split edge delimiter: %', invalid;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;
    PERFORM gql.compact(g);
END;
$$;
RESET pg_gql.legacy_return_grouping;
DO $$
DECLARE g constant text := 'scalar_extrema_probe';
        source text;
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g, '{"s":"a","b":true,"x":2,"mixed":"2","container":{"a":1}}');
    PERFORM gql.create_node(g, '{"s":"Z","b":false,"x":-3,"mixed":2}');
    PERFORM gql.create_node(g, '{"s":"Z","b":false,"x":-3,"mixed":2}');
    PERFORM gql.create_node(g, '{"s":null}');
    ASSERT (SELECT least = '"Z"'::jsonb AND greatest = '"a"'::jsonb
                AND min_bool = 'false'::jsonb AND max_bool = 'true'::jsonb
                AND min_num = '-3'::jsonb AND max_num = '2'::jsonb
            FROM gql.query(g,
                'MATCH (n) RETURN MIN(DISTINCT n.s) AS least, MAX(n.s) AS greatest,
                    MIN(n.b) AS min_bool, MAX(n.b) AS max_bool,
                    MIN(n.x) AS min_num, MAX(DISTINCT n.x) AS max_num GROUP BY ()')
            AS t(least jsonb, greatest jsonb, min_bool jsonb, max_bool jsonb, min_num jsonb, max_num jsonb)),
        'dynamic extrema preserve scalar values and use GQL comparison rather than JSONB type ordering';
    ASSERT (SELECT least = '"Z"'::jsonb AND greatest = '7'::jsonb AND low_num = '-3'::jsonb
            FROM gql.query(g,
                'MATCH (n) RETURN MIN(DISTINCT NULLIF(n.s, NULL)) AS least,
                    MAX(CASE WHEN n.x IS NOT NULL THEN n.x ELSE $fallback END) AS greatest,
                    MIN(COALESCE(n.x, 0)) AS low_num GROUP BY ()', '{"fallback":7}')
            AS t(least jsonb, greatest jsonb, low_num jsonb)),
        'dynamic conditional operands use the same ordering as direct properties';
    ASSERT (SELECT highest = '"Z"'::jsonb FROM gql.query(NULL,
        'RETURN MAX($provided) AS highest', '{"provided":"Z"}') AS t(highest jsonb)),
        'a JSONB request parameter can be the sole operand of a vertical extremum';
    ASSERT (SELECT a.utf8 = decode('5a00', 'hex') AND b.utf8 = decode('6100', 'hex')
        FROM gql.query(g,
            $gql$MATCH (n) RETURN MIN(DISTINCT n.s || '\u0000') AS least,
                   MAX(n.s || '\u0000') AS greatest GROUP BY ()$gql$)
        AS q(least gql.property_scalar, greatest gql.property_scalar),
        LATERAL gql.unpack_property_scalar(q.least) AS a,
        LATERAL gql.unpack_property_scalar(q.greatest) AS b),
        'vertical extrema order framed strings and ignore absent operands';
    ASSERT (SELECT array_agg(encode(s.utf8, 'hex') ORDER BY q.payload) = ARRAY['5a00','5a00','6100','c3bf']
        FROM gql.query(g, $gql$
            MATCH (n) RETURN COALESCE(MIN(n.s || '\u0000'), '\u00FF') AS payload
        $gql$) AS q(payload gql.property_scalar), LATERAL gql.unpack_property_scalar(q.payload) AS s),
        'framed unit extrema compose with conditionals and retain one result per input';
    ASSERT (SELECT count(*) = 1 AND bool_and(s.utf8 = decode('5a00', 'hex'))
        FROM gql.query(g, $gql$
            SELECT MIN(x) AS least
            FROM CURRENT_GRAPH { MATCH (n) RETURN n.s || '\u0000' AS x }
            HAVING MIN(x) = 'Z\u0000'
        $gql$) AS q(least gql.property_scalar), LATERAL gql.unpack_property_scalar(q.least) AS s),
        'default SELECT keeps extrema comparisons framed in HAVING';
    SET LOCAL pg_gql.legacy_select_grouping = off;
    ASSERT (SELECT count(*) = 2 AND bool_and(s.utf8 = decode('5a00', 'hex'))
        FROM gql.query(g, $gql$
            SELECT MIN(x) AS least
            FROM CURRENT_GRAPH { MATCH (n) RETURN n.s || '\u0000' AS x }
            HAVING MIN(x) = 'Z\u0000'
        $gql$) AS q(least gql.property_scalar), LATERAL gql.unpack_property_scalar(q.least) AS s),
        'focused SELECT keeps extrema comparisons framed in HAVING';
    SET LOCAL pg_gql.legacy_select_grouping = on;
    ASSERT (SELECT row_count = 4 AND absent = 1 AND valid = 3
            FROM (SELECT count(*) AS row_count, count(*) FILTER (WHERE absent) AS absent,
                         count(*) FILTER (WHERE least = raw AND greatest = raw) AS valid
                  FROM gql.query(g,
                      'MATCH (n) RETURN n.s AS raw, MIN(n.s) AS least, MAX(n.s) AS greatest,
                         MIN(n.s) IS NULL AS absent')
                  AS t(raw jsonb, least jsonb, greatest jsonb, absent boolean)) AS counts),
        'ungrouped extrema see one input row and can be used inside a scalar expression';
    ASSERT ARRAY(SELECT v FROM gql.query(g,
        'MATCH (n) WHERE n.x = CAST(n.x AS INTEGER) RETURN n.x AS v ORDER BY v')
        AS t(v jsonb)) = ARRAY['-3', '-3', '2']::jsonb[],
        'a JSONB number and a typed number compare by value in clause WHERE';
    ASSERT ARRAY(SELECT v FROM gql.query(g,
        'MATCH (n WHERE CAST(n.x AS INTEGER) >= n.x
                        AND CAST(n.x AS DECIMAL) = CAST(n.x AS INTEGER))
         RETURN n.x AS v ORDER BY v') AS t(v jsonb)) = ARRAY['-3', '-3', '2']::jsonb[],
        'inline comparisons are symmetric and allow different comparable numeric SQL types';
    ASSERT ARRAY(SELECT v FROM gql.query(g,
        'MATCH (n WHERE CAST(n.x AS INTEGER) <> -2.5)
         WHERE CAST(n.x AS INTEGER) < 2147483648
           AND CAST(n.x AS INTEGER) > -2.5 AND -2.5 < CAST(n.x AS INTEGER)
         RETURN n.x AS v') AS t(v jsonb)) = ARRAY['2']::jsonb[],
        'a numeric property cast does not narrow exact literals in either comparison direction';
    ASSERT ARRAY(SELECT v FROM gql.query(g,
        'MATCH (n) WHERE CAST(n.x AS INTEGER) > $threshold RETURN n.x AS v',
        '{"threshold":-2.5}') AS t(v jsonb)) = ARRAY['2']::jsonb[],
        'JSON parameters retain their exact numeric values in a fixed predicate';
    ASSERT ARRAY(SELECT v FROM gql.query_typed(g,
        'MATCH (n WHERE CAST(n.x AS INTEGER) < $threshold)
         WHERE CAST(n.x AS INTEGER) >= 0 RETURN n.x AS v',
        ARRAY[ROW('threshold', gql.pack_property_scalar(2.0000000000000004::float8))::gql.parameter])
        AS t(v jsonb)) = ARRAY['2']::jsonb[],
        'typed request parameters retain their binary64 values in fixed inline predicates';
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n) WHERE CAST(n.x AS INTEGER) < $threshold RETURN n.x AS v LIMIT 0',
            '{"threshold":"2"}') AS t(v jsonb);
        RAISE EXCEPTION 'a fixed page hid a dynamic numeric versus string comparison error';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n) WHERE CAST(n.x AS INTEGER) <> n.mixed RETURN n.x AS v LIMIT 0')
            AS t(v jsonb);
        RAISE EXCEPTION 'a fixed page hid an incomparable typed and dynamic scalar pair';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ASSERT (SELECT is_present FROM gql.query(g,
        'RETURN EXISTS { MATCH (n) RETURN MIN(n.x) AS least GROUP BY () } AS is_present')
        AS t(is_present boolean)), 'dynamic extrema also work in ambient nested reads';
    ASSERT (SELECT unique_values = 2 AND all_values = 3 AND mixed_values = 3 FROM gql.query(g,
        'MATCH (n) RETURN COUNT(DISTINCT n.x) AS unique_values, COUNT(n.x) AS all_values,
            COUNT(n.mixed) AS mixed_values GROUP BY ()') AS t(unique_values bigint, all_values bigint, mixed_values bigint)),
        'COUNT DISTINCT removes comparable duplicates and nulls; COUNT ALL accepts mixed kinds';
    ASSERT (SELECT count(*) = 2 AND bool_and(n = 1) FROM gql.query(g,
        'MATCH (n) RETURN n.container AS bucket, COUNT(DISTINCT n.mixed) AS retained GROUP BY bucket')
        AS t(bucket jsonb, n bigint)), 'distinct operands are compared only within a group';
    FOR source IN VALUES
        ('MATCH (n) RETURN COUNT(DISTINCT n.mixed) AS retained GROUP BY ()'),
        ('MATCH (n) RETURN COUNT(DISTINCT NULLIF(n.mixed, NULL)) AS retained GROUP BY () LIMIT 0')
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(retained bigint);
            RAISE EXCEPTION 'COUNT DISTINCT accepted incomparable JSONB scalar operands: %', source;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(g,
            'RETURN EXISTS { MATCH (n) RETURN COUNT(DISTINCT n.mixed) AS retained GROUP BY () LIMIT 0 } AS hit')
            AS t(hit boolean);
        RAISE EXCEPTION 'a fixed EXISTS suppressed a COUNT DISTINCT comparison error';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n) RETURN MAX(n.mixed) AS greatest GROUP BY () LIMIT 0')
            AS t(greatest jsonb);
        RAISE EXCEPTION 'a terminal page suppressed a dynamic extremum comparison error';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'RETURN EXISTS {
                 MATCH (n) RETURN MAX(NULLIF(n.mixed, NULL)) AS greatest GROUP BY () LIMIT 0
             } AS hit') AS t(hit boolean);
        RAISE EXCEPTION 'a nested page suppressed a dynamic conditional extremum comparison error';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n) WHERE GRAPH_ID(n) = 1 RETURN MIN(n.container) AS least')
            AS t(least jsonb);
        RAISE EXCEPTION 'a single container bypassed dynamic extremum operand validation';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$
DECLARE g constant text := 'scalar_sort_probe';
        source text;
        expected_flags text[];
        legacy_state text;
        legacy_detail text;
        expected_message text;
        detail text;
BEGIN
    PERFORM gql.create_graph(g);
    PERFORM gql.create_node(g,
        '{"k":"a","mixed":"2","idx":1,"containers":{"a":1},"iw_floor":-2147483648.00,"iw_exact":7.000}'
            ::jsonb || jsonb_build_object('too_long', repeat('a', 131073)));
    PERFORM gql.create_node(g, '{"k":"Z","mixed":2,"idx":2,"containers":[1,2]}');
    PERFORM gql.create_node(g, '{"k":"Z","mixed":2,"idx":3,"containers":[1,2]}');
    PERFORM gql.create_node(g, '{"k":null,"idx":4}');
    ASSERT (SELECT count(*) = 16 AND count(DISTINCT id) = 4
        FROM gql.query(g, 'MATCH (n)' || repeat(', (n)', 126) ||
            ', (m) RETURN GRAPH_ID(m) AS id') AS t(id gql.graphid)),
        '128 path patterns preserve shared bindings and independent witnesses';
    ASSERT (SELECT count(*) = 3 AND count(k) = 2 FROM gql.query(g,
        'MATCH (n) MATCH (n) RETURN DISTINCT n.k AS k') AS t(k jsonb)),
        'an unordered DISTINCT keeps one NULL and collapses equal strings in a fixed chain';
    FOR source IN VALUES
        ('MATCH (n) RETURN DISTINCT n.mixed AS k'),
        ('MATCH (n) MATCH (n) RETURN DISTINCT n.mixed AS k LIMIT 0')
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(k jsonb);
            RAISE EXCEPTION 'DISTINCT accepted incomparable dynamic scalars: %', source;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(g,
            'RETURN EXISTS { MATCH (n) RETURN DISTINCT n.mixed AS k LIMIT 0 } AS hit')
            AS t(hit boolean);
        RAISE EXCEPTION 'a fixed EXISTS suppressed a DISTINCT comparison error';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    FOR source IN VALUES
        ('MATCH (n) RETURN DISTINCT n.idx AS idx, n.mixed AS k'),
        ('MATCH (n) MATCH (n) RETURN DISTINCT n.idx AS idx, n.mixed AS k ORDER BY idx, k LIMIT 0')
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(idx jsonb, k jsonb);
            RAISE EXCEPTION 'a leading key masked incomparable fields in DISTINCT: %', source;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(g,
            'RETURN EXISTS { MATCH (n) RETURN DISTINCT n.idx AS idx, n.mixed AS k LIMIT 0 } AS hit')
            AS t(hit boolean);
        RAISE EXCEPTION 'a fixed EXISTS suppressed a DISTINCT record comparison error';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ASSERT (SELECT count(*) = 3 AND count(k) = 2 AND count(items) = 2 FROM gql.query(g,
        'MATCH (n) RETURN DISTINCT n.k AS k, n.containers AS items') AS t(k jsonb, items jsonb)),
        'comparable DISTINCT records retain one null pair and the JSON container extension';
    ASSERT ARRAY(SELECT k FROM gql.query(g,
        'MATCH (n) RETURN DISTINCT n.k AS k ORDER BY k') AS t(k jsonb))
        IS NOT DISTINCT FROM ARRAY['"Z"'::jsonb, '"a"'::jsonb, NULL],
        'scalar ordering uses UCS_BASIC and ascending nulls last after DISTINCT';
    ASSERT ARRAY(SELECT k FROM gql.query(g,
        'MATCH (n) RETURN DISTINCT n.k AS k ORDER BY k DESC NULLS LAST') AS t(k jsonb))
        IS NOT DISTINCT FROM ARRAY['"a"'::jsonb, '"Z"'::jsonb, NULL],
        'descending ordering and explicit null placement use the same scalar comparison';
    ASSERT ARRAY(SELECT idx FROM gql.query(g,
        'MATCH (n) RETURN n.idx AS idx, n.mixed AS k ORDER BY idx, k') AS t(idx jsonb, k jsonb))
        = ARRAY['1'::jsonb, '2'::jsonb, '3'::jsonb, '4'::jsonb],
        'later keys are not compared when an earlier key differs';
    ASSERT (SELECT k = '"Z"'::jsonb FROM gql.query(g,
        'MATCH (n) ORDER BY n.k LIMIT 1 RETURN n.k AS k') AS t(k jsonb)),
        'the pre-RETURN page takes the first ordered match';
    ASSERT (SELECT k = '"a"'::jsonb FROM gql.query(g,
        'MATCH (n) ORDER BY n.k DESC NULLS LAST LIMIT 1 OPTIONAL MATCH (:Missing)
         RETURN n.k AS k') AS t(k jsonb)),
        'an inter-MATCH page preserves the chosen incoming row across optional fallback';
    ASSERT ARRAY(SELECT idx FROM gql.query(g,
        'MATCH (n) ORDER BY n.idx DESC LIMIT $take
         ORDER BY n.mixed, n.idx DESC LIMIT 2 OFFSET 1 RETURN n.idx AS idx',
         '{"take":3}') AS t(idx jsonb)) = ARRAY['2'::jsonb],
        'a later sort sees only the retained rows, and OFFSET without sort preserves that order';
    ASSERT ARRAY(SELECT idx FROM gql.query(g,
        'MATCH (n) ORDER BY n.idx DESC LIMIT 2 ORDER BY n.idx RETURN n.idx AS idx')
        AS t(idx jsonb)) = ARRAY['3'::jsonb, '4'::jsonb],
        'RETURN without its own sort inherits the last input order';
    ASSERT ARRAY(SELECT (n).id FROM gql.query(g,
        'MATCH (n) ORDER BY n DESC ORDER BY n RETURN n') AS t(n gql.node_value))
        = ARRAY['1', '2', '3', '4']::gql.graphid[],
        'successive sorts work without optional sort keys or paging clauses';
    ASSERT (SELECT (n).id = '4' FROM gql.query(g,
        'MATCH (n) ORDER BY n DESC LIMIT 1 MATCH (n) RETURN n') AS t(n gql.node_value)),
        'an inter-MATCH sort can also order singleton nodes without projecting properties';
    ASSERT (SELECT idx = '2'::jsonb AND missing IS NULL FROM gql.query(g,
        'MATCH (n) ORDER BY n.idx DESC LIMIT 3
         ORDER BY n.mixed, n.idx DESC LIMIT 2 OFFSET 1
         OPTIONAL MATCH (m:Missing) RETURN n.idx AS idx, m AS missing')
        AS t(idx jsonb, missing gql.node_value)),
        'successive inter-MATCH stages preserve the retained row and optional fallback';
    ASSERT (SELECT hit AND NOT skipped FROM gql.query(g,
        'LIMIT 1 LIMIT 1 MATCH (n) WHERE n.idx = 2
         RETURN EXISTS { ORDER BY n ORDER BY n.idx LIMIT 1
                         MATCH (n) ORDER BY n.idx DESC ORDER BY n
                         MATCH (n) WHERE n.idx = 2 RETURN n } AS hit,
                EXISTS { OFFSET 1 ORDER BY 1 / 0 OPTIONAL MATCH (m) RETURN m } AS skipped')
        AS t(hit boolean, skipped boolean)),
        'leading and inter-MATCH stages preserve correlated bindings without reseeding empty input';
    ASSERT (SELECT hit AND NOT nested_excess FROM gql.query(g,
        'MATCH (n) ORDER BY n.idx LIMIT 2 ORDER BY n.idx DESC LIMIT 1
         RETURN EXISTS { ORDER BY n MATCH (n) WHERE n.idx = 2 RETURN TRUE AS yes } AS hit,
                EXISTS { MATCH (m) ORDER BY m.idx LIMIT 2 ORDER BY m.idx DESC LIMIT 1
                         RETURN m.idx AS idx OFFSET 1 } AS nested_excess')
        AS t(hit boolean, nested_excess boolean)),
        'successive stages preserve bindings for EXISTS and work inside an EXISTS body';
    ASSERT (SELECT idx = '4'::jsonb FROM gql.query(g,
        'MATCH (n) ORDER BY n.idx OFFSET 2
         ORDER BY EXISTS { (m {idx: n.idx + 1}) } LIMIT 1 RETURN n.idx AS idx')
        AS t(idx jsonb)),
        'a correlated EXISTS key orders the matches retained by a previous input page';
    ASSERT (SELECT idx = '4'::jsonb FROM gql.query(g,
        'MATCH (n) ORDER BY n.idx OFFSET 2
         ORDER BY CASE WHEN EXISTS { MATCH (m {idx: n.idx + 1}) RETURN m } THEN 1 ELSE 0 END LIMIT 1
         MATCH (n {idx: 4}) RETURN n.idx AS idx') AS t(idx jsonb)),
        'an inter-MATCH sort can use EXISTS in a conditional after an earlier page';
    ASSERT (SELECT count(*) = 4 AND bool_and(hit) FROM gql.query(g,
        'MATCH (n) RETURN EXISTS {
            ORDER BY CASE WHEN EXISTS { (m {idx: n.idx}) } THEN 0 ELSE 1 / 0 END
            RETURN TRUE AS yes
         } AS hit') AS t(hit boolean)),
        'a nested leading sort evaluates EXISTS with inherited bindings and lazy CASE arms';
    ASSERT (SELECT hit FROM gql.query(NULL,
        'ORDER BY EXISTS { RETURN TRUE AS yes } RETURN TRUE IS TRUE AS hit') AS t(hit boolean)),
        'a graph-independent EXISTS is legal in a leading sort on the unit input';
    ASSERT (SELECT idx = '2'::jsonb FROM gql.query(g,
        'ORDER BY CASE WHEN EXISTS { (m {idx: $key}) } THEN 0 ELSE 1 / 0 END
         MATCH (n {idx: $key}) RETURN n.idx AS idx', '{"key":2}') AS t(idx jsonb)),
        'a leading sort subquery uses the API working graph and parameter values';
    ASSERT (SELECT hit FROM gql.query(g,
        'MATCH p = (n {idx: 1}) RETURN EXISTS {
            OPTIONAL MATCH p = (:Missing)
            ORDER BY CASE WHEN EXISTS { () WHERE PATH_LENGTH(p) = 0 } THEN 0 ELSE 1 / 0 END
            MATCH (m {idx: 1}) RETURN m
         } AS hit') AS t(hit boolean)),
        'an inter-MATCH key retains the inherited path after an optional miss';
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n) ORDER BY n.idx LIMIT 2
             ORDER BY EXISTS { (m {idx: later.idx}) } MATCH (later) RETURN n')
            AS t(n gql.node_value);
        RAISE EXCEPTION 'a sort-key subquery saw a binding introduced by the next MATCH';
    EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
    END;
    FOR source IN VALUES
        ('ORDER BY EXISTS { RETURN 1 / 0 AS bad } RETURN 7 AS x'),
        ('MATCH (n) ORDER BY EXISTS { RETURN 1 / (n.idx - 4) AS bad } LIMIT 0 RETURN 7 AS x'),
        ('MATCH (n) ORDER BY EXISTS { RETURN 1 / (n.idx - 4) AS bad } LIMIT 0 MATCH (:Missing)
          RETURN 7 AS x')
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(x jsonb);
            RAISE EXCEPTION 'an input page suppressed a sort-key subquery error: %', source;
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'OFFSET 1 ORDER BY EXISTS { RETURN 1 / 0 AS bad } RETURN 7 AS x') AS t(x jsonb)),
        'a leading sort on an empty input does not evaluate EXISTS';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (n) LIMIT 0 ORDER BY EXISTS { RETURN 1 / 0 AS bad } RETURN 7 AS x') AS t(x jsonb)),
        'a later sort before RETURN does not evaluate EXISTS on a discarded row';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n) RETURN n ORDER BY EXISTS { RETURN TRUE AS yes }')
            AS t(n gql.node_value);
        RAISE EXCEPTION 'a terminal sort accepted a nested query';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    FOR source IN VALUES ('MATCH (n) RETURN n.mixed AS k ORDER BY k LIMIT 0'),
                         ('MATCH (n) RETURN n.k AS k ORDER BY n.mixed DESC'),
                         ('MATCH (n) ORDER BY n.mixed LIMIT 0 RETURN n.k AS k'),
                         ('MATCH (n) ORDER BY n.mixed LIMIT 1 RETURN n.k AS k'),
                         ('MATCH (n) ORDER BY n.mixed ORDER BY n.idx LIMIT 0 RETURN n.k AS k'),
                         ('MATCH (n) ORDER BY n.idx ORDER BY n.mixed LIMIT 0 RETURN n.k AS k'),
                         ('MATCH (n) ORDER BY n.mixed LIMIT 0 ORDER BY n.idx
                           MATCH (:Missing) RETURN n.k AS k'),
                         ('MATCH (n) ORDER BY n.idx ORDER BY n.mixed LIMIT 0
                           MATCH (:Missing) RETURN n.k AS k'),
                         ('MATCH (n) ORDER BY n.mixed LIMIT 0 MATCH (:Missing) RETURN n.k AS k')
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(k jsonb);
            RAISE EXCEPTION 'a fixed result page ordered incompatible property types: %', source;
        EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN EXISTS {
            MATCH (n) RETURN n.mixed AS k ORDER BY k OFFSET 4
        } AS hit') AS t(hit boolean);
        RAISE EXCEPTION 'a nested result page hid incomparable sort keys';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;

    CREATE ROLE gql_scalar_sort_reader;
    ALTER ROLE gql_scalar_sort_reader SET pg_gql.home_graph TO 'scalar_sort_probe';
    GRANT USAGE ON SCHEMA gql, scalar_sort_probe TO gql_scalar_sort_reader;
    GRANT SELECT ON ALL TABLES IN SCHEMA scalar_sort_probe TO gql_scalar_sort_reader;
    COMMIT;
    SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
    FOR source, expected_flags IN VALUES
        ('/* 前 */ OPTIONAL MATCH (`leg` = ()) RETURN 1 AS one',
         ARRAY['G038@24', 'G048@25', 'PGGQL_DELIMITED_VARIABLE@25']),
        ('/* 前 */ OPTIONAL MATCH ("leg" = ()) RETURN 1 AS one',
         ARRAY['G038@24', 'G048@25', 'PGGQL_DELIMITED_VARIABLE@25']),
        ('/* 前 */ OPTIONAL MATCH (leg = ()) RETURN 1 AS one', ARRAY['G038@24', 'G048@25']),
        ('/* 前 */ OPTIONAL MATCH () RETURN 1 AS one', ARRAY[]::text[])
    LOOP
        ASSERT (SELECT count(*) = 4 AND bool_and(one = '1'::jsonb)
            FROM gql.request(source) AS t(one jsonb)), source;
        ASSERT ARRAY(SELECT feature_id || '@' || character_position FROM gql.flag(source)
                     ORDER BY character_position, feature_id) = expected_flags, source;
    END LOOP;
    DECLARE
        args constant gql.parameter[] :=
            ARRAY[ROW('step', gql.pack_exact_scalar(1.25::numeric))::gql.parameter,
                  ROW('missing', gql.pack_null_parameter('numeric'))::gql.parameter,
                  ROW('text_hint', gql.pack_property_scalar(convert_to('a', 'UTF8')))::gql.parameter];
        head constant text := 'MATCH (n WHERE n.idx = 1) RETURN ';
        wide constant text := 'CASE ' || repeat('WHEN FALSE THEN FALSE ', 520) || 'ELSE ';
        wide_key constant text := wide || 'TRUE END';
        normalized_arms constant text := repeat(' WHEN IS NOT NFD NORMALIZED THEN FALSE', 520);
        shared_arm constant text := 'WHEN EXISTS { MATCH (n WHERE n.idx = 1)
                WHERE (n.idx/1*n.idx) IS NULL RETURN n } THEN FALSE ';
        shared constant text := 'RETURN CASE ' || repeat(shared_arm, 520);
        shared_flags constant text[] := ARRAY(
            SELECT 'GA04@'||(length('RETURN CASE ') + strpos(shared_arm,'MATCH') + i*length(shared_arm))
            FROM generate_series(0,520) t(i) ORDER BY i);
        prefix text;
        suffix text;
        expr text;
    BEGIN
        source := 'MATCH (n WHERE n.idx = 3) RETURN 1' ||
            repeat('+n.idx-n.mixed+$step+1', 128) || ' AS v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT (SELECT v = 417 AND scale(v) = 2 FROM gql.request(source, args) AS t(v numeric)),
            'captured properties, parameters and literals retain their values and scale';
        source := head || '1' || repeat('+"n".`idx`-n."idx"', 260) || '+0E0 AS v';
        ASSERT (SELECT count(*) = 261
                    AND count(*) FILTER (WHERE feature_id = 'PGGQL_DELIMITED_VARIABLE') = 260
                    AND count(*) FILTER (WHERE feature_id = 'GA04'
                                        AND character_position = strpos(source, 'MATCH')) = 1
                FROM gql.flag(source));
        ASSERT (SELECT v = 1 FROM gql.request(source) AS t(v float8)),
            'wide arithmetic resolves delimited bindings and property names';
        FOR occurrences IN 1 .. 260 BY 259 LOOP
            prefix := '/* 前 */ ' || head || 'CHAR_LENGTH(""';
            suffix := ' || COALESCE(`n`."k", "n")';
            source := prefix || repeat(suffix, occurrences) || ') AS v';
            ASSERT (SELECT count(*) = occurrences + 1
                           AND count(*) FILTER (WHERE feature_id = 'GA04'
                                               AND character_position = strpos(source, 'MATCH')) = 1
                           AND array_agg(character_position ORDER BY character_position)
                               FILTER (WHERE feature_id = 'PGGQL_DELIMITED_VARIABLE') =
                           ARRAY(SELECT length(prefix) + strpos(suffix, '`n`') + i * length(suffix)
                                 FROM generate_series(0, occurrences - 1) AS i ORDER BY i)
                    FROM gql.flag(source)),
                'speculative and compacted concatenation each flag only the actual variable occurrences';
            ASSERT (SELECT v = occurrences FROM gql.request(source) AS t(v integer)),
                'repeated concatenation preserves delimited property reads and literal fallbacks';
        END LOOP;
        BEGIN
            PERFORM FROM gql.request(head || '1' || repeat('+"n".`idx`', 520)
                || '+ "idx"+0E0 AS v') AS t(v float8);
            RAISE EXCEPTION 'a standalone double-quoted string was captured as a property';
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
        source := head || 'CASE COALESCE(n.absent,n.k)' || normalized_arms ||
            ' WHEN = ''a'' THEN TRUE ELSE FALSE END AS v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT (SELECT v FROM gql.request(source) AS t(v boolean)),
            'wide normalization tests leave the raw selector available to later comparisons';
        ASSERT (SELECT v FROM gql.request(replace(replace(source,
            ' RETURN CASE', ' RETURN COALESCE(CASE'), ' END AS v', ' END,FALSE) IS TRUE AS v'))
            AS t(v boolean)), 'a wide compiled CASE can feed another scalar operation';
        ASSERT (SELECT v FROM gql.request(replace(replace(source,
            ' RETURN CASE', ' WHERE CASE'), ' END AS v', ' END RETURN TRUE AS v')) AS t(v boolean)),
            'clause predicates compile wide comparisons and normalization tests on the same JSONB selector';
        source := head || 'NOT (CASE ' ||
            repeat('WHEN n.k IS NOT NFC NORMALIZED THEN TRUE ', 520) || 'ELSE FALSE END) AS v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT (SELECT v FROM gql.request(source) AS t(v boolean)),
            'wide searched CASE can normalize a JSONB property within a compound result';
        expr := 'CHAR_LENGTH(CASE ' || repeat('WHEN n.idx <> 1 THEN n.idx ', 520) ||
            $gql$ELSE 'x\u0000y' END) = 3$gql$;
        source := head || expr || ' AS v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT (SELECT v FROM gql.request(source) AS t(v boolean)),
            'a wide string CASE preserves NUL and skips incompatible JSONB results';
        ASSERT (SELECT v FROM gql.request('MATCH (n WHERE n.idx = 1 AND ' || expr ||
            ') RETURN TRUE AS v') AS t(v boolean)),
            'an inline predicate compiles the same lossless string choice';
        source := 'MATCH (n) WHERE 0' ||
            repeat('+CASE n.idx WHEN 1,4 THEN 2 ELSE 1 END', 520) ||
            ' = 1040 RETURN n.idx AS v ORDER BY v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT ARRAY(SELECT v FROM gql.request(source) AS t(v jsonb))
            = ARRAY['1'::jsonb, '4'::jsonb],
            'a wide captured predicate qualifies the matching rows';
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(v jsonb);
            RAISE EXCEPTION 'a direct SQL predicate accepted wide arithmetic';
        EXCEPTION WHEN program_limit_exceeded THEN NULL;
        END;
        prefix := 'EXISTS { MATCH (m WHERE m.idx = 1) WHERE 0%s = 520 RETURN TRUE AS x }';
        source := head || format(prefix, repeat('+CASE WHEN m.idx = 1 THEN 1 ELSE 0 END', 520)) ||
            ' AND NOT ' || format(prefix, repeat('-CASE WHEN m.idx = 1 THEN 1 ELSE 0 END', 520)) || ' AS v';
        ASSERT (SELECT v FROM gql.request(source) AS t(v boolean)),
            'fixed EXISTS bodies distinguish different operators over the same captured operand';
        BEGIN
            PERFORM FROM gql.request('MATCH (n WHERE 1' ||
                repeat('/CASE WHEN n.idx = 1 THEN 0 ELSE 1 END', 520) ||
                ' = 1) MATCH (:Absent) RETURN TRUE AS v') AS t(v boolean);
            RAISE EXCEPTION 'a later empty match hid a reached predicate error';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        ASSERT (SELECT v AND amount = 1
            FROM gql.request(head || $gql$COALESCE(n.idx, '\u0000') = 1 AS v,
                COALESCE(n.idx, '\u0000') AS chosen$gql$) AS t(v boolean, chosen gql.property_scalar),
            LATERAL gql.unpack_numeric_scalar(chosen) AS result(amount)),
            'an unused lossless fallback does not turn a selected number into a string';
        source := head || '(CASE ' || repeat('WHEN n.idx IS NULL THEN n.idx ', 520) ||
            $gql$WHEN n.idx = 1 THEN n.idx ELSE '\u0000' END) IS NOT NULL AS v$gql$;
        ASSERT (SELECT v FROM gql.request(source) AS t(v boolean)),
            'a wide mixed choice can test the presence of a selected JSONB number';
        ASSERT (SELECT v FROM gql.request(head ||
            'COALESCE(n.absent, 9007199254740992E0) + 1 = 9007199254740992E0 AS v') AS t(v boolean)),
            'a FLOAT chosen beside a JSONB property still rounds as binary64';
        source := head || '-NULLIF(COALESCE(' || repeat('n.absent, ', 520) ||
            '-2147483648E0), 0) > 0 AS v';
        ASSERT (SELECT v FROM gql.request(source) AS t(v boolean)),
            'a wide conditional and NULLIF retain the FLOAT range for unary signs';
        ASSERT (SELECT v = '2'::jsonb
            FROM gql.request(head || 'COALESCE(n.absent, 2E0) AS v') AS t(v jsonb)),
            'a FLOAT choice still supports the legacy JSONB result descriptor';
        ASSERT (SELECT v = 2
            FROM gql.request(head || 'CAST(COALESCE(n.absent, 2E0) AS FLOAT) AS v') AS t(v float8)),
            'the existing explicit cast from a JSONB choice remains available';
        prefix := 'EXISTS { MATCH (n WHERE n.idx = 1) RETURN 1 / CASE WHEN n.idx';
        suffix := ' = -1 THEN 1 ELSE 0 END AS x }';
        source := prefix || repeat('* -n.idx', 521) || suffix;
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag('RETURN ' || source || ' AS v'))
            = ARRAY['GA04@'||strpos('RETURN '||prefix,'MATCH')];
        ASSERT (SELECT v FROM gql.request('RETURN ' || source || ' AS v') AS t(v boolean)),
            'a nested projection replays the signed factors in order';
        BEGIN
            PERFORM FROM gql.request('RETURN ' || source || ' AND ' ||
                prefix || repeat('* -n.idx', 520) || suffix || ' AS v') AS t(v boolean);
            RAISE EXCEPTION 'a second nested projection skipped its different product';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        source := head || 'COALESCE(n.absent, n.idx + 1)' ||
            repeat('* -n.idx', 521) || ' = -2 AS v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT (SELECT v FROM gql.request(source) AS t(v boolean)),
            'a computed first primary is evaluated before replaying a wide product';
        source := head || '2' || repeat('* -(n.idx + $step - $step)', 521) || ' = -2 AS v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT (SELECT v FROM gql.request(source, args) AS t(v boolean)),
            'a grouped property calculation can be a repeated signed factor';
        source := head || '9007199254740992' || repeat('*COALESCE(n.absent,1E0)', 520) ||
            ' + 1 = 9007199254740992E0 AS v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT (SELECT v FROM gql.request(source) AS t(v boolean)),
            'a repeated COALESCE factor preserves the chosen approximate value';
        source := head || '(1 / 0' || repeat('*NULLIF(n.idx,$step)*NULLIF(n.idx,1)', 520) ||
            ') IS NULL AS v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT (SELECT v FROM gql.request(source, args) AS t(v boolean)),
            'distinct NULLIF comparands are preserved and a NULL factor suppresses division';
        source := head || '9007199254740992' ||
            repeat('*CASE n.idx WHEN 0,1,n.too_long THEN 1E0 ELSE n.absent END', 520)
            || ' + 1 = 9007199254740992E0 AS v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT (SELECT v FROM gql.request(source) AS t(v boolean)),
            'a repeated CASE factor preserves a selected FLOAT and skips later comparisons';
        source := head || '(1 / 0' ||
            repeat('*CASE WHEN TRUE THEN n.k ELSE 1 END', 520) || ' * $missing) IS NULL AS v';
        ASSERT (SELECT v FROM gql.request(source, args) AS t(v boolean)),
            'a NULL factor suppresses division and numeric conversion of other CASE results';
        source := head || '(1' ||
            repeat('/CASE WHEN TRUE THEN 0 ELSE n.idx END', 520) || ' * NULL) IS NULL AS v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT (SELECT v FROM gql.request(source) AS t(v boolean)),
            'a literal NULL factor guards a wide chain of zero divisors';
        ASSERT (SELECT v FROM gql.request(head || '((1 / 0)' ||
            repeat('+CASE n.idx WHEN 1 THEN 1 ELSE 0 END', 520) || ' + NULL) IS NULL AS v')
            AS t(v boolean)), 'a literal NULL addend guards the left prefix';
        BEGIN
            PERFORM FROM gql.request(head || '((1 / 0)' ||
                repeat('*CASE WHEN TRUE THEN 1 ELSE 0 END', 520) || ' * (-NULL)) IS NULL AS v')
                AS t(v boolean);
            RAISE EXCEPTION 'a literal NULL factor suppressed an independent primary';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        BEGIN
            PERFORM FROM gql.request(head || '(1' ||
                repeat('*CASE WHEN n.too_long IS NOT NULL THEN 1 ELSE 0 END', 520) ||
                ' * $missing) IS NULL AS v', args) AS t(v boolean);
            RAISE EXCEPTION 'a NULL factor suppressed the condition inside CASE';
        EXCEPTION WHEN string_data_right_truncation THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - string data, right truncation', detail;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        BEGIN
            PERFORM FROM gql.request(head || '(1' || repeat('*NULLIF(n.k,$step)', 520) ||
                ' * $missing) IS NULL AS v', args) AS t(v boolean);
            RAISE EXCEPTION 'a NULL factor suppressed the comparison inside NULLIF';
        EXCEPTION WHEN SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - values not comparable', detail;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        source := repeat('*(n.idx + 0)', 520);
        ASSERT (SELECT v FROM gql.request(head || '(1 / 0' || source ||
            ' * $missing) IS NULL AS v', args) AS t(v boolean)),
            'a NULL primary suppresses the wide term operators';
        BEGIN
            PERFORM FROM gql.request(head || '(1' || replace(source, 'n.idx', 'n.k') ||
                ' * $missing) IS NULL AS v', args) AS t(v boolean);
            RAISE EXCEPTION 'a NULL primary suppressed an independent calculation';
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid value type', detail;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        source := head || '0' || repeat('+$step*(n.idx + $step)', 520) || ' AS v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT (SELECT v = 1462.5 AND scale(v) = 4 FROM gql.request(source, args) AS t(v numeric)),
            'a grouped property calculation in a wide additive right product retains its exact scale';
        source := head || 'COALESCE(n.absent,n.idx,$step)' || repeat('+(n.idx+$step)', 520) || ' AS v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT (SELECT v = 1171 AND scale(v) = 2 FROM gql.request(source, args) AS t(v numeric)),
            'a conditional seed with stable inputs can precede wide grouped addition';
        source := head || '(NULLIF(n.k,$step)' || repeat('+COALESCE(n.absent,$step)', 520);
        ASSERT (SELECT v FROM gql.request(source || ' + NULLIF(NULL,2)) IS NULL AS v', args) AS t(v boolean)),
            'a NULL right term also suppresses a comparison in the seed';
        BEGIN
            PERFORM FROM gql.request(source || ') IS NULL AS v', args) AS t(v boolean);
            RAISE EXCEPTION 'a reached NULLIF seed did not compare its operands';
        EXCEPTION WHEN SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - values not comparable', detail;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        source := head || 'CASE n.k WHEN $text_hint THEN $step WHEN n.too_long THEN 0 END' ||
            repeat('+NULLIF($step,0)', 520) || ' AS v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT (SELECT v = 651.25 AND scale(v) = 2 FROM gql.request(source, args) AS t(v numeric)),
            'a simple CASE seed compares nonnumeric values and skips an unreached comparand';
        source := head || '(CASE WHEN n.too_long IS NOT NULL THEN 1 ELSE 0 END' ||
            repeat('+(n.idx+$step)', 520);
        ASSERT (SELECT v FROM gql.request(source || ' + NULLIF(NULL,2)) IS NULL AS v', args) AS t(v boolean)),
            'a NULL right term also suppresses the searched CASE condition';
        BEGIN
            PERFORM FROM gql.request(source || ') IS NULL AS v', args) AS t(v boolean);
            RAISE EXCEPTION 'a reached CASE condition did not validate its property';
        EXCEPTION WHEN string_data_right_truncation THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - string data, right truncation', detail;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        BEGIN
            PERFORM FROM gql.request(head || '(CASE 1 WHEN $text_hint THEN 2 ELSE 0 END' ||
                repeat('+NULLIF($step,0)', 520) || ' + NULLIF(NULL,2)) IS NULL AS v', args) AS t(v boolean);
            RAISE EXCEPTION 'a NULL right term hid an invalid declared CASE comparison';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
        END;
        source := head || 'CASE WHEN (FALSE AND n.too_long IS NOT NULL)
            OR (n.absent IS UNKNOWN AND NOT FALSE) THEN 2 ELSE 0 END' ||
            repeat('+NULLIF(1,0)', 520) || ' = 522 AS v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT (SELECT v FROM gql.request(source) AS t(v boolean)),
            'a wide CASE condition short-circuits and preserves Boolean UNKNOWN';
        source := head || 'CASE n.idx WHEN 1,n.too_long THEN 2 ELSE 0 END' ||
            repeat('+NULLIF(1,0)', 520) || ' = 522 AS v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT (SELECT v FROM gql.request(source) AS t(v boolean)),
            'a wide simple CASE skips the other WHEN values after the first match';
        BEGIN
            PERFORM FROM gql.request(head || '(CASE WHEN TRUE OR (1 = $text_hint) THEN 2 ELSE 0 END' ||
                repeat('+NULLIF(1,0)', 520) || ' + NULLIF(NULL,2)) IS NULL AS v', args) AS t(v boolean);
            RAISE EXCEPTION 'a skipped CASE operand hid an invalid declared comparison';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
        END;
        source := head || '0' || repeat(
            '+CASE n.k WHEN $text_hint THEN 2 END-$step*(-CASE n.k WHEN $text_hint THEN 4 END)', 520)
            || ' AS v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT (SELECT v = 3640 AND scale(v) = 2 FROM gql.request(source, args) AS t(v numeric)),
            'wide additive CASE terms distinguish their results and preserve signed products';
        source := head || '0' || repeat(
            '+CASE n.idx WHEN 0,1,n.too_long THEN 2 ELSE 0 END
             -CASE WHEN (n.absent OR n.idx = 1 AND TRUE) IS TRUE THEN 1 ELSE 0 END', 520)
            || ' = 520 AS v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT (SELECT v FROM gql.request(source) AS t(v boolean)),
            'wide additive CASE terms preserve Boolean precedence and skip later WHEN candidates';
        source := repeat('+CASE WHEN n.too_long IS NOT NULL THEN 2 ELSE 0 END', 520);
        ASSERT (SELECT v FROM gql.request(head || '(0' || source ||
            ' + NULLIF(NULL,2)) IS NULL AS v') AS t(v boolean)),
            'a later NULL skips earlier CASE terms';
        BEGIN
            PERFORM FROM gql.request(head || '(0 + NULLIF(NULL,2)' || source ||
                ') IS NULL AS v') AS t(v boolean);
            RAISE EXCEPTION 'a reached CASE term did not validate its property';
        EXCEPTION WHEN string_data_right_truncation THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - string data, right truncation', detail;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        BEGIN
            PERFORM FROM gql.request(head || '(0' ||
                repeat('+CASE 1 WHEN 1,$text_hint THEN 2 ELSE 0 END', 520) ||
                ' + NULLIF(NULL,2)) IS NULL AS v', args) AS t(v boolean);
            RAISE EXCEPTION 'a skipped CASE term hid an invalid declared comparison';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: syntax error or access rule violation', detail;
        END;
        source := head || '1' || repeat('+COALESCE(n.idx,n.too_long)', 520) || ' = 521 AS v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT (SELECT v FROM gql.request(source) AS t(v boolean)),
            'a wide addition does not validate unselected COALESCE inputs';
        source := head || '1' || repeat('+COALESCE(n.idx,$text_hint)', 520) || ' = 521 AS v';
        ASSERT (SELECT v FROM gql.request(source, args) AS t(v boolean)),
            'an unused string parameter does not change the selected numeric kind';
        source := repeat('+NULLIF(n.idx,n.too_long)', 520);
        ASSERT (SELECT v FROM gql.request(head || '((1 / 0)' || source ||
            ' + NULLIF(NULL,2)) IS NULL AS v') AS t(v boolean)),
            'a later NULL skips earlier conditional comparisons as well as the seed';
        BEGIN
            PERFORM FROM gql.request(head || '(1' || source || ') IS NULL AS v') AS t(v boolean);
            RAISE EXCEPTION 'a reached NULLIF did not validate the length of its comparand';
        EXCEPTION WHEN string_data_right_truncation THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - string data, right truncation', detail;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        source := repeat('+(n.k + $step)', 520);
        ASSERT (SELECT v FROM gql.request(head || '((1 / 0)' || source ||
            ' + (n.absent + $step)) IS NULL AS v', args) AS t(v boolean)),
            'a final NULL right term skips earlier grouped primaries and the seed';
        BEGIN
            PERFORM FROM gql.request(head || '(0 + (n.absent + $step)' ||
                source || ') IS NULL AS v', args) AS t(v boolean);
            RAISE EXCEPTION 'a NULL right term suppressed a later grouped primary';
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid value type', detail;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        BEGIN
            PERFORM FROM gql.request(head || replace(expr, '<> 1', '= 1') || ' AS v')
                AS t(v boolean);
            RAISE EXCEPTION 'a reached numeric result was accepted by a wide string CASE';
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid value type', detail;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        expr := 'COALESCE(%s' || repeat('(n.idx IS NFC NORMALIZED), ', 520) || 'FALSE)';
        ASSERT (SELECT v FROM gql.request(head || 'EXISTS { RETURN ' || format(expr, 'TRUE, ') ||
            ' AS x } AS v') AS t(v boolean)), 'a wide nested COALESCE skips invalid property operands';
        BEGIN
            PERFORM FROM gql.request(head || 'EXISTS { RETURN ' || format(expr, '') ||
                ' AS x } AS v') AS t(v boolean);
            RAISE EXCEPTION 'a wide nested COALESCE accepted a numeric normalization operand';
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid value type', detail;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        source := head || 'COUNT(n.k) = 1 AND COALESCE(' ||
            repeat('(n.k IS NFC NORMALIZED AND UNKNOWN), ', 520) || 'TRUE) AS v';
        ASSERT (SELECT v FROM gql.request(source) AS t(v boolean)),
            'a staged set function can combine with a compiled JSONB scalar';
        source := replace(source, 'n.k IS NFC', 'n.idx IS NFC');
        ASSERT (SELECT NOT v FROM gql.request(replace(source, 'COUNT(n.k) = 1', 'COUNT(n.k) = 0'))
            AS t(v boolean)), 'the set condition can short-circuit a compiled JSONB scalar';
        BEGIN
            PERFORM FROM gql.request(source) AS t(v boolean);
            RAISE EXCEPTION 'a reached compiled scalar beside a set function accepted a numeric operand';
        EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        source := 'MATCH (n) ORDER BY (CASE n.k' || normalized_arms ||
            ' WHEN = ''a'' THEN FALSE ELSE TRUE END) = TRUE, n.idx DESC RETURN n.idx AS v';
        ASSERT ARRAY(SELECT v FROM gql.request(source) AS t(v jsonb))
            = ARRAY['1'::jsonb, '4'::jsonb, '3'::jsonb, '2'::jsonb],
            'wide JSONB input sort keys see the match bindings and order the rows';
        ASSERT ARRAY(SELECT v FROM gql.request('MATCH (n) ORDER BY CASE ' ||
            repeat('WHEN n.k = ''unused'' THEN FALSE ', 520) ||
            'WHEN n.k = ''a'' THEN FALSE ELSE TRUE END, n.idx DESC RETURN n.idx AS v') AS t(v jsonb))
            = ARRAY['1'::jsonb, '4'::jsonb, '3'::jsonb, '2'::jsonb],
            'the bounded input sort planner also accepts searched CASE on matched properties';
        ASSERT (SELECT v FROM gql.request('ORDER BY ' || wide_key ||
            ' MATCH (n WHERE n.idx = 1) ORDER BY ' || wide_key ||
            ' MATCH (n) RETURN TRUE AS v') AS t(v boolean)),
            'leading and inter-MATCH sort stages supply inputs to compiled keys';
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(v jsonb);
            RAISE EXCEPTION 'a direct SQL input sort accepted a wide scalar';
        EXCEPTION WHEN program_limit_exceeded THEN NULL;
        END;
        source := 'MATCH (n) ORDER BY 0' ||
            repeat('+CASE n.idx WHEN 1,4 THEN 2 ELSE 1 END', 520) ||
            ' DESC, n.idx RETURN n.idx AS v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT ARRAY(SELECT v FROM gql.request(source) AS t(v jsonb))
            = ARRAY['1'::jsonb, '4'::jsonb, '2'::jsonb, '3'::jsonb],
            'a wide captured input sort orders rows by the replayed key';
        BEGIN
            PERFORM FROM gql.request('MATCH (n WHERE n.idx = 1) ORDER BY 1' ||
                repeat('/CASE WHEN n.idx = 1 THEN 0 ELSE 1 END', 520) ||
                ' MATCH (:Absent) RETURN TRUE AS v') AS t(v boolean);
            RAISE EXCEPTION 'a later empty MATCH hid a reached wide sort error';
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        expr := repeat($gql$|| ''$gql$, 520);
        source := $gql$RETURN CHAR_LENGTH('e'$gql$ || expr || $gql$ || '\u0301') AS v$gql$;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(source));
        ASSERT (SELECT v = 1 FROM gql.request(source) AS t(v integer)),
            'a wide ASCII literal run preserves normalization at its boundary';
        BEGIN
            PERFORM FROM gql.query(NULL, source) AS t(v integer);
            RAISE EXCEPTION 'a direct SQL projection accepted a wide concatenation';
        EXCEPTION WHEN program_limit_exceeded THEN NULL;
        END;
        source := 'MATCH (n) WHERE n.idx = 1 AND CHAR_LENGTH(n.k' || expr ||
            ') = 1 RETURN TRUE AS v';
        ASSERT (SELECT v FROM gql.request(source) AS t(v boolean)),
            'a wide literal run qualifies a matched property in WHERE';
        prefix := format($gql$'%s'%s || 'b'$gql$, repeat('a', 131072), expr);
        ASSERT (SELECT v FROM gql.request('RETURN (' || prefix || ' || NULL) IS NULL AS v')
            AS t(v boolean)),
            'NULL suppresses truncation in the same flat concatenation';
        BEGIN
            PERFORM FROM gql.request('RETURN ((' || prefix || ') || NULL) IS NULL AS v') AS t(v boolean);
            RAISE EXCEPTION 'NULL suppressed truncation in a separate concatenation';
        EXCEPTION WHEN string_data_right_truncation THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - string data, right truncation', detail;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        expr := repeat($gql$||'\u0301'||'\u0300'$gql$, 260);
        source := $gql$RETURN RIGHT('e'$gql$ || expr ||
            $gql$,2) = '\u0301\u0300' AS v$gql$;
        ASSERT NOT EXISTS (SELECT FROM gql.flag(source));
        ASSERT (SELECT v FROM gql.request(source) AS t(v boolean)),
            'a retained combining mark blocks composition of a subsequent mark of the same class';
        DECLARE
            repetitions constant integer := 65536;
        BEGIN
            source := $gql$RETURN ('a'$gql$ || repeat($gql$||'\u0327\u0301'$gql$, repetitions)
                || ') = $combining_result AS v';
            ASSERT (SELECT v FROM gql.request(source,
                ARRAY[ROW('combining_result', gql.pack_property_scalar(convert_to(
                    U&'\00E1' || repeat(U&'\0327', repetitions) || repeat(U&'\0301', repetitions - 1),
                    'UTF8')))::gql.parameter]) AS t(v boolean)),
                'a combining segment reorders marks and composes its starter';
        END;
        source := $gql$RETURN CHAR_LENGTH('e'$gql$ ||
            repeat($gql$||'\u0000'$gql$, 520) || $gql$||'\u0301') AS v$gql$;
        ASSERT (SELECT v = 522 FROM gql.request(source) AS t(v integer)),
            'replayed U+0000 literals block NFC composition and retain their length';
        expr := repeat('||LEFT(n.k,0)', 520);
        source := 'MATCH (n) WHERE n.idx = 1 AND CHAR_LENGTH(n.k' || expr ||
            ') = 1 RETURN TRUE AS v';
        ASSERT (SELECT v FROM gql.request(source) AS t(v boolean)),
            'a wide concatenation can replay stable computed primaries in a predicate';
        BEGIN
            PERFORM FROM gql.request(head || '(n.k' || expr ||
                '|| NULL || (LEFT(''x'', -1) || ''b'')) IS NULL AS v') AS t(v boolean);
            RAISE EXCEPTION 'a flat chain NULL suppressed a reached grouped string primary';
        EXCEPTION WHEN substring_error THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - substring error', detail;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        source := head || 'CASE n.idx' || normalized_arms || ' ELSE FALSE END AS v';
        ASSERT (SELECT v FROM gql.request(replace(source, 'CASE n.idx', 'CASE n.idx WHEN 1 THEN TRUE'))
            AS t(v boolean)), 'a match skips later normalization tests on the numeric selector';
        BEGIN
            PERFORM FROM gql.request(source) AS t(v boolean);
            RAISE EXCEPTION 'a reached normalization test accepted a numeric selector';
        EXCEPTION WHEN SQLSTATE '22G03' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - invalid value type', detail;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        BEGIN
            PERFORM FROM gql.request(replace(replace(source,
                ' RETURN CASE', ' ORDER BY CASE'), ' END AS v', ' END RETURN TRUE AS v')) AS t(v boolean);
            RAISE EXCEPTION 'a wide input sort skipped a reached normalization test';
        EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        source := head || '1' || repeat('*n.idx', 255) || ' = 1 AS v';
        ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                    AND character_position = strpos(source, 'MATCH'))
                FROM gql.flag(source));
        ASSERT (SELECT v FROM gql.request(source) AS t(v boolean)),
            'repeated legacy factors keep their exact result';
        source := head || '1' || repeat('+$step*n.idx', 128) || ' AS v';
        ASSERT (SELECT v = 161 AND scale(v) = 2 FROM gql.request(source, args) AS t(v numeric)),
            'a repeated product can read a raw matched property as its second factor';
        source := head || 'n.iw_exact*$step AS v';
        ASSERT (SELECT v = 8.75 AND scale(v) = 2 FROM gql.request(source, args) AS t(v numeric)),
            'a dynamic JSONB integer contributes the selected integer scale';
        ASSERT (SELECT v = 8.75 AND scale(v) = 5
            FROM gql.query(g, source, '{"step":1.25}') AS t(v numeric)),
            'direct SQL keeps the original JSONB numeric scale';
        FOREACH prefix IN ARRAY ARRAY['', wide] LOOP
            suffix := CASE WHEN prefix = '' THEN '' ELSE ' END' END || ' AS v';
            ASSERT (SELECT v FROM gql.request(head || prefix ||
                 '1/0+$missing+n.k IS NULL' || suffix, args) AS t(v boolean)),
                'a NULL parameter suppresses the left term and the invalid raw property conversion';
            BEGIN
                PERFORM FROM gql.request(head || prefix ||
                    '1/0+$step+n.k IS NULL' || suffix, args) AS t(v boolean);
                RAISE EXCEPTION 'a raw property conversion preceded the reached zero divisor';
            EXCEPTION WHEN division_by_zero THEN NULL;
            END;
            ROLLBACK;
            SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
            BEGIN
                PERFORM FROM gql.request(head || prefix ||
                    '1+$step+n.k IS NULL' || suffix, args) AS t(v boolean);
                RAISE EXCEPTION 'a reached raw property conversion ignored its invalid type';
            EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
            END;
            ROLLBACK;
            SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
            ASSERT (SELECT v FROM gql.request(head || prefix ||
                 '(1/0*n.k*$missing) IS NULL' || suffix, args) AS t(v boolean)),
                'a NULL factor suppresses both arithmetic and conversion in its product';
            ASSERT (SELECT v FROM gql.request(head || prefix ||
                 '(-n.iw_floor*$missing) IS NULL' || suffix, args) AS t(v boolean)),
                'the NULL guard suppresses overflow from negating a cured integer factor';
            BEGIN
                PERFORM FROM gql.request(head || prefix ||
                    '((-n.iw_floor)*$missing) IS NULL' || suffix, args) AS t(v boolean);
                RAISE EXCEPTION 'a grouped dynamic INTEGER was widened instead of reporting overflow';
            EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
            END;
            ROLLBACK;
            SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
            ASSERT (SELECT v FROM gql.request(head || prefix ||
                 '(1/0*n.k' || repeat('*n.idx', 255) || '*$missing) IS NULL' || suffix,
                 args) AS t(v boolean)),
                'captured legacy factors remain raw until the term guard succeeds';
            FOREACH expr IN ARRAY ARRAY['1/0*n.k', '1/0+n.k*1E0', '(1/0)*n.k*$missing'] LOOP
                BEGIN
                    PERFORM FROM gql.request(head || prefix ||
                        '(' || expr || ') IS NULL' || suffix, args) AS t(v boolean);
                    RAISE EXCEPTION 'an earlier division was not reached: %', expr;
                EXCEPTION WHEN division_by_zero THEN NULL;
                END;
                ROLLBACK;
                SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
            END LOOP;
            BEGIN
                PERFORM FROM gql.request(head || prefix ||
                    '(1*n.k) IS NULL' || suffix, args) AS t(v boolean);
                RAISE EXCEPTION 'a reached product accepted a nonnumeric property';
            EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
            END;
            ROLLBACK;
            SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        END LOOP;
        source := shared || 'WHEN EXISTS { MATCH (n WHERE n.idx = 1)
            WHERE (n.k/0*n.absent) IS NULL RETURN n } THEN TRUE ELSE FALSE END AS v';
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(source)
                     ORDER BY character_position) = shared_flags;
        ASSERT (SELECT v FROM gql.request(source) AS t(v boolean)),
            'shared EXISTS arithmetic checks for NULL before converting a property';
        source := shared || 'WHEN EXISTS { MATCH (n WHERE n.idx = 1)
            WHERE (-n.iw_floor/0) IS NULL RETURN n } THEN TRUE ELSE FALSE END AS v';
        ASSERT ARRAY(SELECT feature_id||'@'||character_position FROM gql.flag(source)
                     ORDER BY character_position) = shared_flags;
        BEGIN
            PERFORM FROM gql.request(source) AS t(v boolean);
            RAISE EXCEPTION 'shared EXISTS did not select the same exact candidate before negation';
        EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
    END;
    source := 'MATCH (n) ORDER BY n.idx DESC ' || repeat('ORDER BY TRUE ', 65)
        || 'ORDER BY n.idx RETURN n.idx AS idx';
    ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                AND character_position = strpos(source, 'MATCH'))
            FROM gql.flag(source));
    ASSERT ARRAY(SELECT idx FROM gql.request(source) AS t(idx jsonb)) = ARRAY['1','2','3','4']::jsonb[],
        'literal-only stages do not interfere with row-dependent sort order';
    ASSERT (SELECT hit FROM gql.request('RETURN EXISTS { MATCH (n) '
        || repeat('ORDER BY TRUE ', 65) || 'RETURN n } AS hit') AS t(hit boolean)),
        'a fixed nested query can also have more than 64 input sorts';
    source := repeat('ORDER BY n.idx DESC ', 65);
    ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04' AND character_position = 1)
            FROM gql.flag('MATCH (n) ' || source || 'RETURN n.idx AS idx'));
    ASSERT ARRAY(SELECT idx FROM gql.request('MATCH (n) ' || source
        || 'OFFSET 1 LIMIT 2 RETURN n.idx AS idx') AS t(idx jsonb)) = ARRAY['3','2']::jsonb[],
        'identical property stages preserve the order of the surviving page';
    ASSERT (SELECT idx FROM gql.request('MATCH (n) ' || source
        || 'LIMIT 1 MATCH (n) RETURN n.idx AS idx') AS t(idx jsonb)) = '4'::jsonb,
        'an inter-MATCH page sees the order from the last identical sort';
    ASSERT (SELECT hit FROM gql.request('RETURN EXISTS { MATCH (n) ' || source
        || 'LIMIT 1 MATCH (n WHERE n.idx = 4) RETURN n } AS hit') AS t(hit boolean)),
        'an EXISTS body applies the next MATCH to the retained binding';
    source := repeat('ORDER BY n.idx + 1 ', 65);
    ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04' AND character_position = 1)
            FROM gql.flag('MATCH (n) RETURN EXISTS { ' || source
        || 'RETURN TRUE AS yes } AS hit'));
    ASSERT (SELECT count(*) = 4 FROM gql.request('MATCH (n) RETURN EXISTS { ' || source
        || 'RETURN TRUE AS yes } AS hit') AS t(hit boolean) WHERE hit),
        'nested initial batches can read the captured binding in every stage';
    ASSERT (SELECT count(*) = 4 FROM gql.request('MATCH (n) RETURN NOT EXISTS { OFFSET 1 '
        || source || 'ORDER BY 1/0 RETURN TRUE AS yes } AS hit') AS t(hit boolean) WHERE hit),
        'empty nested initial batches do not evaluate later sort keys';
    BEGIN
        PERFORM FROM gql.request('MATCH (n) RETURN EXISTS { ' || source
            || 'ORDER BY 1/(n.idx - 1) RETURN TRUE AS yes } AS hit') AS t(hit boolean);
        RAISE EXCEPTION 'a reached nested sort was not evaluated';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
    BEGIN
        PERFORM FROM gql.request('MATCH (n) ' || repeat('ORDER BY n.mixed ', 65)
            || 'RETURN TRUE AS hit') AS t(hit boolean);
        RAISE EXCEPTION 'a repeated sort hid incomparable values';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ROLLBACK;
    SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
    source := 'MATCH (n) ' || repeat('ORDER BY n.idx ORDER BY n.idx DESC ', 32)
        || 'ORDER BY n.idx';
    ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                AND character_position = strpos(source, 'MATCH'))
            FROM gql.flag(source || ' RETURN n.idx AS idx'));
    ASSERT ARRAY(SELECT idx FROM gql.request(source || ' RETURN n.idx AS idx') AS t(idx jsonb))
        = ARRAY['1','2','3','4']::jsonb[], '65 retained sorts use the last direction';
    ASSERT (SELECT hits FROM gql.request(source || ' LIMIT 2 RETURN COUNT(*) AS hits GROUP BY ()')
        AS t(hits bigint)) = 2, 'grouping consumes the final working table';
    ASSERT (SELECT hits FROM gql.request('MATCH (n) ORDER BY n.idx+1 '
        || 'LIMIT 2 RETURN COUNT(*) AS hits GROUP BY ()') AS t(hits bigint)) = 2,
        'dynamic input sort keys do not inherit RETURN grouping';
    ASSERT (SELECT idx FROM gql.request('MATCH (n) ORDER BY -n.idx LIMIT 1 MATCH (n) RETURN n.idx AS idx')
        AS t(idx jsonb)) = '4'::jsonb, 'a dynamic inter-MATCH sort ranks the current bindings';
    ASSERT ARRAY(SELECT idx FROM gql.request(source || ' LIMIT 1 MATCH (n WHERE n.idx = 1) '
        || repeat('ORDER BY n.idx+1 ', 65) || 'RETURN n.idx AS idx') AS t(idx jsonb)) = ARRAY['1']::jsonb[],
        'a later MATCH and sort consume the paged bindings in order';
    ASSERT NOT EXISTS (SELECT FROM gql.request('LIMIT 0 ' || source
        || ' ORDER BY 1/0 MATCH (n) RETURN TRUE AS hit') AS t(hit boolean)),
        'an empty unit table does not evaluate detached inter-MATCH keys';
    ASSERT (SELECT count(*) = 4 FROM gql.request('MATCH (n) RETURN EXISTS { MATCH (m) '
        || repeat('ORDER BY m.idx+n.idx ', 65)
        || 'LIMIT 1 MATCH (m WHERE m.idx = 1) '
        || repeat('ORDER BY m.idx+n.idx ', 65) || 'RETURN FALSE AS v } AS hit')
        AS t(hit boolean) WHERE hit),
        'nested batches capture an outer row and preserve inner bindings across MATCH';
    ASSERT (SELECT hit FROM gql.request('RETURN NOT EXISTS { LIMIT 0 ' || source
        || ' ORDER BY 1/0 MATCH (n) RETURN n } AS hit') AS t(hit boolean)),
        'a nested initial page must run before detached MATCH stages';
    ASSERT (SELECT hit FROM gql.request('RETURN CASE WHEN TRUE THEN TRUE ELSE EXISTS { ' || source
        || ' ORDER BY 1/0 RETURN n } END AS hit') AS t(hit boolean)),
        'short-circuited nested stages must not run';
    BEGIN
        PERFORM FROM gql.request('RETURN EXISTS { ' || source
            || ' ORDER BY 1/(n.idx-1) LIMIT 0 RETURN n } AS hit') AS t(hit boolean);
        RAISE EXCEPTION 'a reached nested batched sort was not evaluated before LIMIT 0';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
    ASSERT ARRAY(SELECT idx FROM gql.request('MATCH (n) '
        || repeat('ORDER BY n.idx ORDER BY n.idx DESC ', 8)
        || 'OFFSET 1 LIMIT 2 ' || repeat('ORDER BY n.idx DESC ORDER BY n.idx ', 24)
        || 'RETURN n.idx AS idx') AS t(idx jsonb)) = ARRAY['2','3']::jsonb[],
        'a paging-only batch head keeps the preceding rank';
    BEGIN
        PERFORM FROM gql.query(g, source || ' RETURN TRUE AS hit') AS t(hit boolean);
        RAISE EXCEPTION 'direct SQL no longer enforces the retained stage limit';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.request(source || ' ORDER BY 1/(n.idx - 1) LIMIT 0 RETURN TRUE AS hit')
            AS t(hit boolean);
        RAISE EXCEPTION 'a reached batched sort was not evaluated before LIMIT 0';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ROLLBACK;
    SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
    ASSERT NOT EXISTS (SELECT FROM gql.request(source
        || ' LIMIT 0 ORDER BY 1/(n.idx - 1) RETURN TRUE AS hit') AS t(hit boolean)),
        'an empty batched table does not evaluate later sort keys';
    source := 'MATCH (n) WHERE ' || repeat('n IS NOT NULL AND ', 520)
        || 'n.idx = 4 RETURN n.idx AS idx';
    ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                AND character_position = strpos(source, 'MATCH'))
            FROM gql.flag(source));
    ASSERT ARRAY(SELECT idx FROM gql.request(source) AS t(idx jsonb)) = ARRAY['4'::jsonb],
        'a wide conjunction must evaluate its last predicate';
    BEGIN
        PERFORM FROM gql.query(g, source) AS t(idx jsonb);
        RAISE EXCEPTION 'a direct query no longer enforces the fixed filter limit';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT hit FROM gql.request(
        'RETURN EXISTS { MATCH (n WHERE ' || repeat('n IS NULL OR ', 520)
        || 'n.idx = 4) RETURN TRUE AS v } AS hit') AS t(hit boolean)),
        'a wide inline disjunction in EXISTS must reach its last predicate';
    BEGIN
        PERFORM FROM gql.request('MATCH (n:Missing) WHERE ' || repeat('n IS NOT NULL AND ', 520)
            || 'missing IS NULL RETURN TRUE AS hit') AS t(hit boolean);
        RAISE EXCEPTION 'an empty match hid a name error at the end of a wide predicate';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    DECLARE
        count_value gql.property_scalar;
        count_args gql.parameter[];
        expected_state text;
        description text;
    BEGIN
        FOR source, count_value, expected_state, description IN VALUES
            ('LIMIT $take RETURN TRUE AS v', gql.pack_property_scalar(-1),
             '22G02', 'negative limit value'),
            ('MATCH (:Missing) OFFSET $take RETURN TRUE AS v', NULL::gql.property_scalar,
             '22004', 'null value not allowed'),
            ('MATCH (n) LIMIT $take MATCH (:Missing) RETURN TRUE AS v',
             gql.pack_property_scalar(1::float8), '22G03', 'invalid value type'),
            ('MATCH (:Missing) RETURN TRUE AS v LIMIT $take',
             gql.pack_exact_scalar(9223372036854775808::numeric), '22G03', 'invalid value type')
        LOOP
            count_args := ARRAY[ROW('take', count_value)::gql.parameter];
            ASSERT (SELECT hit FROM gql.request(
                format('RETURN CASE WHEN FALSE THEN EXISTS { %s } ELSE TRUE END AS hit', source),
                count_args) AS t(hit boolean)), 'an unselected EXISTS must not evaluate its counts';
            BEGIN
                PERFORM FROM gql.request(format('RETURN EXISTS { %s } AS hit', source), count_args)
                    AS t(hit boolean);
                RAISE EXCEPTION 'an evaluated EXISTS accepted an invalid count: %', source;
            EXCEPTION WHEN SQLSTATE '22G02' OR SQLSTATE '22004' OR SQLSTATE '22G03' THEN
                GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
                ASSERT SQLSTATE = expected_state AND detail = 'Status: error: data exception - ' || description,
                    SQLSTATE || ', ' || detail || ': ' || source;
            END;
            ROLLBACK;
            SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        END LOOP;
        count_args := ARRAY[ROW('take', gql.pack_property_scalar(-1))::gql.parameter];
        ASSERT NOT EXISTS (SELECT FROM gql.request(
            'MATCH (n) LIMIT 0 RETURN EXISTS { LIMIT $take RETURN n.idx AS v } AS hit', count_args)
            AS t(hit boolean)), 'a discarded outer row does not evaluate the nested count';
        BEGIN
            PERFORM FROM gql.request(
                'RETURN CASE WHEN FALSE THEN EXISTS { LIMIT $take RETURN missing AS v }
                             ELSE TRUE END AS hit', count_args) AS t(hit boolean);
            RAISE EXCEPTION 'an invalid nested count hid an annotation error';
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.request(
                'RETURN EXISTS { RETURN 1 / 0 AS v LIMIT $take } AS hit', count_args) AS t(hit boolean);
            RAISE EXCEPTION 'an invalid terminal count hid an earlier nested result error';
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
    END;
    FOR source, legacy_detail IN VALUES
        ('MATCH (n) ORDER BY n.mixed LIMIT 0 MATCH (:Missing) RETURN n.k AS k',
         'Scalar comparisons require two numbers, two strings, or two Booleans.'),
        ('MATCH (n) RETURN n.mixed AS k ORDER BY k DESC LIMIT 0',
         'Scalar comparisons require two numbers, two strings, or two Booleans.'),
        ('MATCH (n) RETURN DISTINCT n.mixed AS k LIMIT 0',
         'Scalar comparisons require two numbers, two strings, or two Booleans.'),
        ('MATCH (n) RETURN DISTINCT n.idx AS idx, n.mixed AS k ORDER BY idx LIMIT 0',
         'A DISTINCT result column contains incompatible value kinds.'),
        ('MATCH (n) RETURN COUNT(DISTINCT n.mixed) AS hits GROUP BY () LIMIT 0',
         'Scalar comparisons require two numbers, two strings, or two Booleans.'),
        ('MATCH (n) RETURN MIN(n.mixed) AS least GROUP BY () LIMIT 0',
         'Scalar comparisons require two numbers, two strings, or two Booleans.')
    LOOP
        source := format('RETURN EXISTS { %s } AS hit', source);
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'a request accepted incomparable JSONB result values: %', source;
        EXCEPTION WHEN SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - values not comparable', detail || ': ' || source;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(hit boolean);
            RAISE EXCEPTION 'a direct query accepted incomparable JSONB result values: %', source;
        EXCEPTION WHEN SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = legacy_detail, detail || ': ' || source;
        END;
    END LOOP;
    ASSERT ARRAY(SELECT k FROM gql.request(
        'MATCH (n) RETURN DISTINCT n.k AS k ORDER BY k DESC NULLS LAST, k') AS t(k jsonb))
        IS NOT DISTINCT FROM ARRAY['"a"'::jsonb, '"Z"'::jsonb, NULL],
        'repeating a DISTINCT sort key preserves code-point order, equality, and NULL placement';
    BEGIN
        PERFORM FROM gql.request('MATCH (n) RETURN DISTINCT n.mixed AS k ORDER BY k, k LIMIT 0')
            AS t(k jsonb);
        RAISE EXCEPTION 'a repeated DISTINCT key hid incompatible values';
    EXCEPTION WHEN SQLSTATE '22G04' THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - values not comparable', detail;
    END;
    ROLLBACK;
    SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
    FOR source IN VALUES
        ('MATCH (n) ORDER BY n.idx, n.mixed RETURN n.idx AS idx'),
        ('MATCH (n) ORDER BY n.idx, MIN(n.mixed) LIMIT 0 RETURN n.idx AS idx'),
        ('MATCH (n) ORDER BY n.idx, n.mixed MATCH (:Missing) RETURN n.idx AS idx'),
        ('MATCH (n) ORDER BY n.idx, n.mixed LIMIT 0 ORDER BY n.idx MATCH (n) RETURN n.idx AS idx'),
        ('MATCH (n) RETURN n.idx AS idx ORDER BY idx, n.mixed LIMIT 0')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(idx jsonb);
            RAISE EXCEPTION 'a leading sort key hid incompatible values in a later key: %', source;
        EXCEPTION WHEN SQLSTATE '22G04' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - values not comparable', source;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
    END LOOP;
    ASSERT ARRAY(SELECT idx FROM gql.request(
        'MATCH (n) ORDER BY n.idx OFFSET 1 ORDER BY n.idx DESC, n.mixed
         MATCH (n) RETURN n.idx AS idx ORDER BY idx DESC') AS t(idx jsonb))
        = ARRAY['4'::jsonb, '3'::jsonb, '2'::jsonb],
        'independent sort domains apply only to rows retained at that stage';
    ASSERT (SELECT count(*) = 4 FROM gql.query(g,
        'MATCH (n) ORDER BY n.idx, n.mixed RETURN n.idx AS idx') AS t(idx jsonb)),
        'direct SQL retains lexicographic short-circuiting';
    FOR source, legacy_state IN VALUES
        ('MATCH (n:Missing) WHERE SUM(1) = 1 RETURN TRUE AS hit', '42803'),
        ('MATCH (n) WHERE FALSE AND COUNT(n) = 1 RETURN TRUE AS hit', '42803'),
        ('MATCH (n) WHERE (CASE WHEN FALSE THEN SUM(1) ELSE 1 END) = 1 RETURN TRUE AS hit', '42803'),
        ('MATCH (n) WHERE COUNT(*) = 1 RETURN TRUE AS hit', '42803'),
        ('MATCH (n WHERE COUNT(*) = 1) RETURN TRUE AS hit', '0A000'),
        ('MATCH (n:Missing WHERE MAX(n.idx) = 1) RETURN TRUE AS hit', '0A000'),
        ('MATCH (:Missing {idx: CASE WHEN TRUE THEN 1 ELSE SUM(1) END}) RETURN TRUE AS hit', '0A000'),
        ('RETURN EXISTS { ()-[e {idx: COUNT(e)}]->() } AS hit', '0A000'),
        ('MATCH (n) WHERE SUM(SUM(1)) = 1 RETURN TRUE AS hit', '42803'),
        ('MATCH (n:Missing) WHERE SUM(1 + SUM(1)) = 1 RETURN TRUE AS hit', '42803'),
        ('MATCH (n) WHERE SUM(1) = 1 MATCH (m) RETURN TRUE AS hit', '0A000'),
        ('ORDER BY CASE WHEN FALSE THEN COUNT(*) ELSE 1 END RETURN TRUE AS hit', '0A000'),
        ('RETURN EXISTS { MATCH (n) WHERE SUM(1) = 1 RETURN TRUE AS yes } AS hit', '42803')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'a request accepted an aggregate without a group binding: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLSTATE = '42000' AND detail = 'Status: error: syntax error or access rule violation', source;
        END;
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(hit boolean);
            RAISE EXCEPTION 'a direct query accepted an aggregate without a group binding: %', source;
        EXCEPTION WHEN OTHERS THEN
            ASSERT SQLSTATE = legacy_state, SQLSTATE || ': ' || SQLERRM || ': ' || source;
        END;
    END LOOP;
    FOR source IN VALUES
        ('ORDER BY COUNT(*) RETURN TRUE AS hit'),
        ('MATCH (n:Missing) ORDER BY SUM(1) LIMIT 0 RETURN TRUE AS hit'),
        ('MATCH (n) ORDER BY COUNT(n) MATCH (n) RETURN TRUE AS hit'),
        ('RETURN EXISTS { ORDER BY COUNT(1) RETURN TRUE AS witness } AS hit')
    LOOP
        PERFORM FROM gql.request(source) AS t(hit boolean);
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(hit boolean);
            RAISE EXCEPTION 'a direct query accepted a vertical input sort aggregate: %', source;
        EXCEPTION WHEN feature_not_supported THEN NULL;
        END;
    END LOOP;
    ASSERT ARRAY(SELECT idx FROM gql.request(
        'MATCH (n) ORDER BY (COUNT(*) = 1), AVG(CAST(n.idx AS INTEGER)) + SUM(1) DESC LIMIT 2
         RETURN n.idx AS idx') AS t(idx jsonb)) = ARRAY['4'::jsonb, '3'::jsonb],
        'compound input keys use one unit table per current record';
    source := 'MATCH (n) ORDER BY TRUE' || repeat(' AND COUNT(*) = 1', 520)
        || ' AND MIN(n).idx > 2 DESC, n.idx RETURN n.idx AS idx';
    ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                AND character_position = strpos(source, 'MATCH'))
            FROM gql.flag(source));
    ASSERT ARRAY(SELECT idx FROM gql.request(source) AS t(idx jsonb)) =
        ARRAY['3','4','1','2']::jsonb[], 'wide aggregate keys rank the current bindings';
    source := 'MATCH (n) ORDER BY SUM(CASE' || repeat(' WHEN FALSE THEN 0', 520)
        || ' WHEN n.idx > 2 THEN 1 ELSE 0 END) DESC, n.idx RETURN n.idx AS idx';
    ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'GA04'
                AND character_position = strpos(source, 'MATCH'))
            FROM gql.flag(source));
    ASSERT ARRAY(SELECT idx FROM gql.request(source) AS t(idx jsonb)) =
        ARRAY['3','4','1','2']::jsonb[], 'a wide SUM operand retains its declared numeric type';
    BEGIN
        PERFORM FROM gql.request('MATCH (n) ORDER BY TRUE' || repeat(' AND COUNT(*) = 1', 520)
            || ' AND 1/(n.idx-4) = 0 MATCH (:Missing) RETURN TRUE AS hit') AS t(hit boolean);
        RAISE EXCEPTION 'a later empty MATCH hid a wide input sort error';
    EXCEPTION WHEN division_by_zero THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - division by zero', detail;
    END;
    ROLLBACK;
    SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
    ASSERT (SELECT hits = 2 FROM gql.request(
        'MATCH (n) ORDER BY MIN(n.idx) DESC LIMIT 2 RETURN COUNT(*) AS hits GROUP BY ()') AS t(hits bigint)),
        'the sort does not change the terminal explicit group';
    ASSERT (SELECT hit FROM gql.request(
        'MATCH (n {idx: 4}) RETURN EXISTS {
            ORDER BY MAX(n.idx) MATCH (m) ORDER BY MIN(m.idx) DESC LIMIT 1
            MATCH (m) WHERE m.idx = n.idx RETURN TRUE AS witness
         } AS hit') AS t(hit boolean)),
        'nested leading and inter-MATCH keys see inherited and local bindings';
    ASSERT (SELECT count(*) = 4 FROM gql.request(
        'MATCH (n) ORDER BY CASE WHEN COUNT(*) = 1 THEN n.idx ELSE 1 / 0 END
         RETURN TRUE AS hit') AS t(hit boolean)),
        'an aggregate in a CASE condition does not force the unselected arm';
    FOR source IN VALUES
        ('MATCH (n) ORDER BY SUM(1 / (n.idx - 4)) LIMIT 0 RETURN TRUE AS hit'),
        ('MATCH (n) ORDER BY SUM(1 / (n.idx - 4)) MATCH (:Missing) RETURN TRUE AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'a later empty table hid an input sort error: %', source;
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', source;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
    END LOOP;
    FOR source IN VALUES
        ('MATCH (n) ORDER BY (SUM(1)) LIMIT 0 RETURN TRUE AS hit'),
        ('MATCH (n) ORDER BY CASE WHEN TRUE THEN 1 ELSE MAX(1) END RETURN TRUE AS hit'),
        ('MATCH (n) ORDER BY SUM(SUM(1)) RETURN TRUE AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'a request accepted a nested ordinary input aggregate: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: syntax error or access rule violation', source;
        END;
    END LOOP;
    ASSERT (SELECT count(*) = 4 AND bool_and(hits = 0) FROM gql.request(
        'MATCH WALK (n)-[e]->{0,1}(m) WHERE COUNT(e) = 0
         ORDER BY COUNT(e) RETURN COUNT(e) AS hits') AS t(hits bigint)),
        'ordinary WHERE and input ORDER BY can still aggregate a MATCH group variable';
    FOR source IN VALUES
         ('MATCH (a)-[e]->{1}(b WHERE COUNT(e) = 1) RETURN TRUE AS hit'),
         ('MATCH WALK ((a)-[e WHERE COUNT(e) = 1]->()){1}(b) RETURN TRUE AS hit')
    LOOP
         BEGIN
             PERFORM FROM gql.request(source) AS t(hit boolean);
             RAISE EXCEPTION 'a request executed an unsupported inline group aggregate: %', source;
         EXCEPTION WHEN feature_not_supported THEN
             ASSERT SQLERRM = 'GQL aggregates in inline element conditions are not supported', SQLERRM;
         END;
    END LOOP;
    FOR source IN VALUES
        ('LIMIT 0 RETURN COUNT(EXISTS { () }) AS hits'),
        ('RETURN COUNT(EXISTS ( () )) AS hits'),
        ('RETURN COUNT(EXISTS { MATCH () }) AS hits'),
        ('RETURN COUNT(EXISTS { MATCH () RETURN TRUE AS yes }) AS hits'),
        ('RETURN EXISTS { RETURN COUNT(CASE WHEN TRUE THEN TRUE ELSE EXISTS { () } END) AS n } AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(v jsonb);
            RAISE EXCEPTION 'a request accepted an aggregate with a nested procedure: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM = 'GQL aggregate operands cannot contain a procedure body'
                AND detail = 'Status: error: syntax error or access rule violation', detail || ': ' || source;
        END;
    END LOOP;
    ASSERT (SELECT count(*) = 1 FROM gql.request(
        'ORDER BY EXISTS { () } RETURN EXISTS { RETURN COUNT(*) AS n } AS hit') AS t(hit boolean)
        WHERE hit), 'a shorthand input sort and an aggregate declared within a nested read are valid';
    ASSERT (SELECT hits = 1 FROM gql.query(g,
        'RETURN COUNT(EXISTS { () }) AS hits') AS t(hits bigint)),
        'direct SQL keeps the shorthand aggregate operand extension';
    ASSERT (SELECT feature_id = 'PGGQL_AGGREGATE_EXISTS_SHORTHAND' AND character_position = 14
        FROM gql.flag('RETURN COUNT(EXISTS { () }) AS hits')),
        'the Flagger identifies the direct SQL shorthand operand at EXISTS';
    FOR source IN VALUES
        ('MATCH (WHERE TRUE) RETURN TRUE AS hit'),
        ('OPTIONAL MATCH (:Missing WHERE TRUE) RETURN TRUE AS hit'),
        ('MATCH ()-[WHERE TRUE]->() RETURN TRUE AS hit'),
        ('RETURN EXISTS { (WHERE TRUE) } AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'a request accepted an anonymous inline WHERE: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM = 'a GQL inline WHERE requires an element variable declaration'
                AND detail = 'Status: error: syntax error or access rule violation', detail || ': ' || source;
        END;
    END LOOP;
    ASSERT (SELECT count(*) = 1 FROM gql.request(
        'MATCH ({idx: 1}) RETURN TRUE AS hit') AS t(hit boolean))
        AND (SELECT count(*) = 1 FROM gql.request(
            'MATCH (n WHERE n.idx = 1) RETURN TRUE AS hit') AS t(hit boolean)),
        'anonymous property maps and predicates on named elements are unaffected';
    ASSERT (SELECT count(*) = 4 FROM gql.query(g,
        'MATCH (WHERE TRUE) RETURN TRUE AS hit') AS t(hit jsonb)),
        'direct SQL keeps the flagged anonymous inline WHERE extension';
    FOR source IN VALUES
        ('RETURN 1 AS one ORDER BY COUNT(*)'),
        ('MATCH (n:Missing) RETURN DISTINCT n ORDER BY COUNT(*) LIMIT 0'),
        ('MATCH (n) RETURN DISTINCT n AS renamed ORDER BY n LIMIT 9223372036854775808'),
        ('MATCH (n) RETURN DISTINCT n.idx + 1 AS idx ORDER BY n.idx + 1'),
        ('MATCH (n:Missing) RETURN n AS renamed, COUNT(*) AS hits ORDER BY (n) LIMIT 0'),
        ('MATCH (n) RETURN CASE WHEN TRUE THEN COUNT(*) ELSE 0 END AS hits ORDER BY n.idx'),
        ('MATCH (n:Missing) RETURN n ORDER BY EXISTS { () } LIMIT 0'),
        ('MATCH (n:Missing) RETURN n ORDER BY CASE WHEN EXISTS { RETURN TRUE AS yes } THEN 1 ELSE 0 END LIMIT 0')
    LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN EXISTS { ' || source || ' } AS hit') AS t(hit boolean);
            RAISE EXCEPTION 'a request accepted an out-of-scope terminal sort key: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLSTATE = '42000' AND detail = 'Status: error: syntax error or access rule violation', source;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.flag('RETURN TRUE AS hit ORDER BY EXISTS { () }');
        RAISE EXCEPTION 'the flagger accepted a nested procedure in a terminal sort key';
    EXCEPTION WHEN syntax_error THEN
        ASSERT SQLERRM = 'a GQL terminal sort key cannot contain a nested query', SQLERRM;
    END;
    FOR source, expected_message IN VALUES
        ('MATCH (n:Missing) RETURN n ORDER BY COUNT(*) + 1 LIMIT 0',
         'GQL ORDER BY aggregates require aggregation or GROUP BY in RETURN'),
        ('RETURN 1 AS one ORDER BY 1 + COUNT(*)',
         'GQL ORDER BY aggregates require aggregation or GROUP BY in RETURN'),
        ('LIMIT 0 RETURN COUNT(*) AS hits ORDER BY (COUNT(*))',
         'GQL COUNT(*) requires an aggregating value expression'),
        ('RETURN COUNT(*) AS hits ORDER BY COALESCE(COUNT(*), 0)',
         'GQL COUNT(*) requires an aggregating value expression'),
        ('RETURN COUNT(*) AS hits ORDER BY CASE WHEN TRUE THEN 1 ELSE COUNT(*) END',
         'GQL COUNT(*) requires an aggregating value expression'),
        ('RETURN COUNT(*) AS hits ORDER BY 1 + COUNT(EXISTS { () })',
         'a GQL terminal sort key cannot contain a nested query'),
        ('MATCH (n) RETURN COUNT(*) AS hits ORDER BY n.idx + COUNT(*)',
         'GQL ORDER BY variable "n" is not a RETURN alias')
    LOOP
        BEGIN
            PERFORM FROM gql.request('RETURN EXISTS { ' || source || ' } AS hit') AS t(hit boolean);
            RAISE EXCEPTION 'a request accepted an invalid aggregate sort expression: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLERRM = expected_message AND detail = 'Status: error: syntax error or access rule violation',
                SQLERRM || ': ' || source;
        END;
    END LOOP;
    FOR source IN VALUES ('RETURN COUNT(*) AS hits ORDER BY COUNT(*) + 1'),
                         ('RETURN COUNT(*) AS hits ORDER BY (COUNT(*) = 1)')
    LOOP
        ASSERT (SELECT array_agg(hits)=ARRAY[1::bigint] FROM gql.request(source) AS t(hits bigint)),source;
    END LOOP;
    ASSERT EXISTS (SELECT FROM gql.query(g,
        'MATCH (n) RETURN DISTINCT n AS renamed ORDER BY n') AS t(renamed gql.node_value)),
        'direct SQL can still reuse a projection by its original expression';
    BEGIN
        PERFORM FROM gql.request('MATCH (n) RETURN DISTINCT n.idx AS n, n.idx + 1 AS k ORDER BY n.idx + 1')
            AS t(n jsonb, k jsonb);
        RAISE EXCEPTION 'a computed sort key used an input hidden by a RETURN alias';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    ASSERT EXISTS (SELECT FROM gql.request(
        'MATCH (n) RETURN n AS renamed ORDER BY n') AS t(renamed gql.node_value))
        AND (SELECT count(*) = 4 AND bool_and(hits = 1) FROM gql.request(
            'MATCH (n) RETURN COUNT(*) AS hits ORDER BY COUNT(n)') AS t(hits bigint))
        AND (SELECT hits = 4 FROM gql.request(
            'MATCH (n) RETURN COUNT(*) AS hits GROUP BY () ORDER BY COUNT(n)') AS t(hits bigint)),
        'ordinary hidden keys and grouped and ungrouped aggregate operands retain their input scope';
    FOR source IN VALUES ('MATCH (n:Missing) RETURN n.k'),
                         ('MATCH (n:Missing) RETURN (n)')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(v jsonb);
            RAISE EXCEPTION 'a request accepted a non-binding RETURN item without AS: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLSTATE = '42000' AND SQLERRM = 'a GQL RETURN expression requires an AS alias'
                AND detail = 'Status: error: syntax error or access rule violation', source;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.request($gql$
            MATCH ("row\u0020item") RETURN EXISTS { RETURN "row item" } AS hit
        $gql$) AS t(hit boolean);
        RAISE EXCEPTION 'inherited name accepted as an implicit result alias';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM LIKE 'GQL RETURN name % conflicts with a fixed outer binding', SQLERRM;
    END;
    ASSERT EXISTS (SELECT FROM gql.request('MATCH (n) RETURN n') AS t(n gql.node_value))
        AND (SELECT bool_and(hit) FROM gql.request($gql$
            MATCH ("row\u0020item") RETURN EXISTS { RETURN `row item` AS inner_item } AS hit
        $gql$) AS t(hit boolean)),
        'local bindings get implicit aliases and an inherited decoded name can be renamed';
    RESET SESSION AUTHORIZATION;
    PERFORM gql.create_node(g, jsonb_build_object(
        'name', 'length check', 'at_limit', repeat(chr(128578), 131072),
        'oversized', repeat(chr(128578), 131073), 'wide', 2147483648));
    COMMIT;
    SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
    ASSERT (SELECT hit FROM gql.request(
        'MATCH (n {name: ''length check''})
         RETURN CHAR_LENGTH(n.at_limit) = 131072 AS hit') AS t(hit boolean)),
        'the property limit measures characters rather than bytes';
    FOR source, legacy_state, expected_message IN VALUES
        ('MATCH (n) RETURN (n).oversized IS NULL AS hit', '22001', 'string data, right truncation'),
        ('MATCH (n) WHERE n.oversized = ''x'' RETURN 1 = 1 AS hit', '22001', 'string data, right truncation'),
        ('RETURN EXISTS { MATCH (n) RETURN n.oversized AS v LIMIT 0 } AS hit',
         '22001', 'string data, right truncation'),
        ('MATCH (n) RETURN CAST(n.wide AS INTEGER) IS NULL AS hit', '22003', 'numeric value out of range')
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(hit boolean);
            RAISE EXCEPTION 'a request accepted an out-of-range JSONB graph property: %', source;
        EXCEPTION WHEN string_data_right_truncation OR numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLSTATE = legacy_state
                AND detail = 'Status: error: data exception - ' || expected_message, source;
        END;
        ROLLBACK;
        SET LOCAL SESSION AUTHORIZATION gql_scalar_sort_reader;
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(hit boolean);
            RAISE EXCEPTION 'a direct query accepted an out-of-range JSONB graph property: %', source;
        EXCEPTION WHEN string_data_right_truncation OR numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT SQLSTATE = legacy_state AND detail = '', source;
        END;
    END LOOP;
    RESET SESSION AUTHORIZATION;
    REVOKE USAGE ON SCHEMA gql FROM gql_scalar_sort_reader;
    PERFORM gql.drop_graph(g);
    DROP ROLE gql_scalar_sort_reader;
END;
$$;
DO $$
DECLARE g constant text := 'query "graph';
        fine_value constant numeric := ('0.' || repeat('0', 16382) || '1')::numeric;
        source text;
BEGIN
    FOR source IN VALUES ('RETURN 1 AS x, 2 AS x'),
                         ('MATCH (n:Missing) RETURN n, n'),
                         ($gql$MATCH (n) RETURN 1 AS `\u006E`, n$gql$)
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(a jsonb, b jsonb);
            RAISE EXCEPTION 'duplicate named RETURN columns were accepted: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(NULL, $gql$
            LIMIT 0 RETURN EXISTS { RETURN 1 AS v, 2 AS "\u0076" } AS hit
        $gql$) AS t(hit boolean);
        RAISE EXCEPTION 'a discarded input hid duplicate aliases in EXISTS';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'duplicate GQL RETURN alias "v"';
    END;
    ASSERT (SELECT (a).id = '1' AND b = '2'::jsonb FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 1 RETURN n, 2 AS N') AS t(a gql.node_value, b jsonb)),
        'case-distinct RETURN aliases remain distinct';
    ASSERT (SELECT spaced = 3 AND commented = 3 AND parenthesized = 3 FROM gql.query(NULL,
        'RETURN 1- -2 AS spaced, 1-/* separator */-2 AS commented, 1-(-2) AS parenthesized')
        AS t(spaced numeric, commented numeric, parenthesized numeric)),
        'whitespace, comments and parentheses distinguish subtraction from unary minus';
    ASSERT (SELECT hit AND NOT miss AND simple_hit = 'true'::jsonb AND nested = 2
        FROM gql.query(NULL, 'RETURN -3<-2 AS hit, 0<-/* threshold */2 AS miss,
            CASE 0 WHEN <-2 THEN FALSE ELSE TRUE END AS simple_hit, -(-2) AS nested')
        AS t(hit boolean, miss boolean, simple_hit jsonb, nested numeric)),
        'a comparison can touch a negative operand, including in simple CASE';
    ASSERT (SELECT array_agg((edge).id) = ARRAY['6']::gql.graphid[]
        FROM gql.query(g, 'MATCH (n WHERE -n.age<-35)<-[e]-(m)
            WHERE (-m.age)<-$cutoff RETURN e', '{"cutoff":35}') AS t(edge gql.edge_value)),
        'inline and parenthesized comparisons do not change the incoming edge syntax';
    ASSERT ARRAY(SELECT feature_id FROM gql.flag('MATCH (n)<-(m) WHERE n.age<-2 RETURN m')
                 ORDER BY character_position, feature_id) = ARRAY['GA04', 'G044']
        AND ARRAY(SELECT character_position FROM gql.flag('MATCH (n)<-(m) WHERE n.age<-2 RETURN m')
                  ORDER BY character_position, feature_id) = ARRAY[1, 10],
        'the Flagger sees an abbreviated edge only in the pattern';
    FOR source IN VALUES ('RETURN 1--2 AS v'),
                         ('RETURN --2 AS v'),
                         ('RETURN + -2 AS v')
    LOOP
        BEGIN
            PERFORM FROM gql.query(NULL, source) AS t(v numeric);
            RAISE EXCEPTION 'invalid unary sign boundary executed: %', source;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.flag(source);
            RAISE EXCEPTION 'flagger accepted an invalid unary sign boundary: %', source;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT rhs_not AND nested_not AND with_and AND wrapped AND NOT unwrapped
        FROM gql.query(NULL, 'RETURN TRUE = (NOT FALSE) AS rhs_not, NOT (NOT TRUE) AS nested_not,
            TRUE AND NOT FALSE OR FALSE AS with_and, (NOT UNKNOWN) IS UNKNOWN AS wrapped,
            NOT UNKNOWN IS UNKNOWN AS unwrapped')
        AS t(rhs_not boolean, nested_not boolean, with_and boolean, wrapped boolean, unwrapped boolean)),
        'parentheses allow NOT inside another factor or comparison without changing truth-test precedence';
    ASSERT (SELECT count(*) = 3 FROM gql.query(g,
        'MATCH (n WHERE NOT (NOT TRUE)) WHERE NOT (NOT TRUE) AND TRUE = (NOT FALSE) RETURN n')
        AS t(n gql.node_value)),
        'parenthesized Boolean operands work in clause and inline predicates';
    FOR source IN VALUES ('RETURN NOT NOT TRUE AS v'),
                         ('RETURN TRUE = NOT FALSE AS v'),
                         ('RETURN NOT TRUE IS TRUE IS TRUE AS v'),
                         ('MATCH (n) WHERE TRUE = NOT FALSE RETURN n'),
                         ('MATCH (n) WHERE NOT TRUE IS TRUE IS TRUE RETURN n'),
                         ('MATCH (n WHERE NOT NOT TRUE) RETURN n'),
                         ('RETURN EXISTS { () WHERE NOT NOT TRUE } AS v')
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(v boolean);
            RAISE EXCEPTION 'invalid Boolean factor boundary executed: %', source;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.flag(source);
            RAISE EXCEPTION 'flagger accepted an invalid Boolean factor boundary: %', source;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT (lhs AND rhs AND truth_hit AND legacy_hit) FROM gql.query(NULL,
        'RETURN (1 < 2) = TRUE AS lhs, TRUE = (1 < 2) AS rhs,
                1 < 2 IS TRUE AS truth_hit, 1 + 2 IS NOT NULL AS legacy_hit')
        AS t(lhs boolean, rhs boolean, truth_hit boolean, legacy_hit boolean)),
        'a parenthesized comparison supplies a Boolean operand, and truth and extended null tests still work';
    ASSERT (SELECT count(*) = 3 FROM gql.query(g,
        'MATCH (n WHERE (1 < 2) = TRUE) WHERE TRUE = (1 < 2) RETURN n') AS t(n gql.node_value)),
        'parenthesized comparisons also work as inline and clause operands';
    ASSERT (SELECT t.null_hit AND t.norm_hit AND t.right_hit AND t.nested_hit AND t.wrapped AND t.truth_hit
        FROM gql.query(g, $gql$
            RETURN 1 IS NULL = FALSE AS null_hit, 'e' IS NOT NORMALIZED = FALSE AS norm_hit,
                   TRUE = EXISTS { RETURN TRUE AS witness } AS right_hit,
                   EXISTS { () WHERE EXISTS { () } = TRUE } AS nested_hit,
                   (EXISTS { () }) = TRUE AS wrapped, 1 IS NULL IS FALSE AS truth_hit
        $gql$) AS t(null_hit boolean, norm_hit boolean, right_hit boolean,
                    nested_hit boolean, wrapped boolean, truth_hit boolean)),
        'flagging bare comparison operands preserves existing evaluation and standard forms';
    FOR source IN VALUES ('RETURN 1 < 2 = TRUE AS hit'),
                         ('RETURN -3<-2 <> FALSE AS hit'),
                         ('MATCH (n:Nonexistent) WHERE 1 < 2 = TRUE RETURN n'),
                         ('MATCH (n WHERE TRUE = TRUE = TRUE) RETURN n'),
                         ('RETURN EXISTS { () WHERE 1 < 2 = TRUE } AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(hit boolean);
            RAISE EXCEPTION 'unparenthesized comparison chain executed: %', source;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.flag(source);
            RAISE EXCEPTION 'flagger accepted an unparenthesized comparison chain: %', source;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT array_agg(hits) FROM gql.query(g,
        'MATCH (n) RETURN COUNT(*) AS hits') AS t(hits bigint)) = ARRAY[1,1,1]::bigint[],
        'each matched row has a fresh unit working table';
    ASSERT (SELECT mean = fine_value AND scale(mean) = 16383
            FROM gql.query(NULL, 'RETURN AVG(DISTINCT CAST($tiny AS DECIMAL)) AS mean',
                           jsonb_build_object('tiny', fine_value)) AS t(mean numeric)),
        'a standalone exact AVG preserves the full scale of its only input';
    ASSERT (SELECT count(*) = 3
                   AND bool_and(mean IS NOT DISTINCT FROM -fine_value AND scale(mean) = 16383)
            FROM gql.query(g,
                'MATCH (n) RETURN AVG(CASE WHEN n IS NOT NULL THEN -CAST($tiny AS DECIMAL) ELSE 0 END) + 0 AS mean',
                jsonb_build_object('tiny', fine_value)) AS t(mean numeric)),
        'a compound exact AVG result preserves the full value on every input row';
    ASSERT (SELECT array_agg(hits) FROM gql.query(g,
        'MATCH (n) RETURN DISTINCT COUNT(*) AS hits') AS t(hits bigint)) = ARRAY[1]::bigint[],
        'DISTINCT applies to the per-row results';
    ASSERT (SELECT array_agg(total ORDER BY id) = ARRAY[7,7,2]::numeric[]
                   AND array_agg(positive ORDER BY id) = ARRAY[true,true,false]
        FROM gql.query(g, $gql$
            MATCH (n) RETURN GRAPH_ID(n) AS id,
                             SUM(CASE WHEN n.age > 0 THEN 7 ELSE 2 END) AS total,
                             MIN(n.age > 0) AS positive
        $gql$) AS t(id gql.graphid, total numeric, positive boolean)),
        'vertical set-function operands see the individual input record';
    ASSERT (SELECT age = '40'::jsonb AND hits = 1 FROM gql.query(g,
        'MATCH (n) ORDER BY GRAPH_ID(n) OFFSET 1 LIMIT 1
         RETURN n.age AS age, COUNT(*) AS hits') AS t(age jsonb, hits bigint));
    ASSERT (SELECT array_agg(hits) FROM gql.query(g,
        'MATCH WALK ()-[]->{1}() RETURN COUNT(*) AS hits') AS t(hits bigint)) =
        ARRAY[1,1,1,1]::bigint[], 'the buffered path result also uses a unit table per row';
    ASSERT (SELECT array_agg(hits) FROM gql.query(g,
        'MATCH WALK ()-[e]->{1}() RETURN COUNT(e) AS hits ORDER BY COUNT(*)') AS t(hits bigint)) =
        ARRAY[1,1,1,1]::bigint[], 'a horizontal RETURN aggregate permits a terminal aggregate';
    ASSERT (SELECT hits FROM gql.query(g,
        'MATCH (n) RETURN COUNT(*) AS hits GROUP BY ()') AS t(hits bigint)) = 3,
        'an explicit group still aggregates the actual working table';
    ASSERT (SELECT array_agg((first_node).id ORDER BY (first_edge).id) = ARRAY['1','1']::gql.graphid[]
                AND array_agg((first_edge).id ORDER BY (first_edge).id) = ARRAY['4','5']::gql.graphid[]
                AND bool_and((first_node).properties ->> 'name' = 'Ada')
        FROM gql.query(g, 'MATCH (n)-[e:KNOWS]->()
            RETURN MIN(n) AS first_node, MAX(DISTINCT e) AS first_edge')
        AS t(first_node gql.node_value, first_edge gql.edge_value)),
        'reference extrema retain their referents and the incoming row multiplicity';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (n:Missing) RETURN MAX(n) AS absent') AS t(absent gql.node_value)),
        'an empty match does not create an input row for a unit-table extremum';
    ASSERT (SELECT hit FROM gql.query(g, 'MATCH (n) WHERE GRAPH_ID(n) = 1
        RETURN EXISTS { RETURN MIN(n) AS bound } AS hit') AS t(hit boolean)),
        'unit-table extrema can use a reference inherited by a nested query';
    ASSERT (SELECT NOT empty_input AND enough AND NOT past_end FROM gql.query(g, $gql$
        RETURN EXISTS { MATCH (:Missing) RETURN COUNT(*) AS hits } AS empty_input,
               EXISTS { MATCH (n) RETURN COUNT(*) AS hits OFFSET 1 } AS enough,
               EXISTS { MATCH (n) RETURN COUNT(*) AS hits OFFSET 3 } AS past_end
        $gql$) AS t(empty_input boolean, enough boolean, past_end boolean)),
        'nested ungrouped RETURN has the same row cardinality, including empty input';
    ASSERT (SELECT array_agg(value ORDER BY id) = ARRAY[61,81,-2]::numeric[] FROM gql.query(g, $gql$
        MATCH (n) RETURN GRAPH_ID(n) AS id,
            SUM(CAST(n.age AS DECIMAL)) + n.age + COUNT(*) AS result_value
        $gql$) AS t(id gql.graphid, value numeric)),
        'set functions and ordinary references see the same individual input row';
    ASSERT (SELECT total = 41 AND approximate = 1.75 FROM gql.query(g, $gql$
        MATCH (n) ORDER BY GRAPH_ID(n) OFFSET 1 LIMIT 1
        RETURN SUM(CAST(n.age AS INTEGER)) + COUNT(*) AS total,
               MAX(1.25E0) + 0.5E0 AS approximate ORDER BY COUNT(n)
        $gql$) AS t(total numeric, approximate double precision)),
        'input paging precedes aggregate expressions and a nested aggregate permits aggregate sorting';
    ASSERT (SELECT keep_row AND NOT empty_input AND NOT empty_seed FROM gql.query(g, $gql$
        RETURN EXISTS { MATCH (n) RETURN SUM(7) + COUNT(*) AS result_value OFFSET 2 } AS keep_row,
               EXISTS { MATCH (:Missing) RETURN COUNT(*) + 1 AS result_value } AS empty_input,
               EXISTS { LIMIT 0 RETURN 1 / COUNT(NULL) AS result_value } AS empty_seed
        $gql$) AS t(keep_row boolean, empty_input boolean, empty_seed boolean)),
        'nested projection evaluates exactly once per surviving unit table';
    ASSERT (SELECT safe = '1'::jsonb FROM gql.query(g, $gql$
        MATCH (n) WHERE GRAPH_ID(n) = 2
        RETURN CASE WHEN COUNT(*) = 1 THEN 1 ELSE SUM(CAST(n.nested AS INTEGER)) END AS safe
        $gql$) AS t(safe jsonb)), 'an unselected aggregate branch does not evaluate its operand cast';
    ASSERT (SELECT unknown_result IS NULL AND parenthesized IS NULL
                   AND explicit_type IS NULL AND else_value = '7'::jsonb
            FROM gql.query(NULL, 'RETURN CASE WHEN TRUE THEN UNKNOWN END AS unknown_result,
                                         CASE 1 WHEN 2 THEN NULL ELSE (NULL) END AS parenthesized,
                                         CASE WHEN TRUE THEN NULL ELSE CAST(NULL AS FLOAT) END AS explicit_type,
                                         CASE WHEN FALSE THEN NULL ELSE 7 END AS else_value')
                 AS t(unknown_result jsonb, parenthesized jsonb, explicit_type double precision,
                      else_value jsonb)),
        'CASE accepts NULL-valued result expressions and an expression in ELSE alone';
    FOR source IN VALUES ('RETURN CASE WHEN TRUE THEN NULL END AS v'),
                         ('RETURN CASE 1 WHEN 2 THEN NULL WHEN 3 THEN NULL ELSE NULL END AS v'),
                         ('RETURN CASE WHEN TRUE THEN 7 ELSE CASE WHEN FALSE THEN NULL END END AS v')
    LOOP
        BEGIN
            PERFORM FROM gql.query(NULL, source) AS t(v jsonb);
            RAISE EXCEPTION 'CASE without a result expression was accepted: %', source;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.flag(source);
            RAISE EXCEPTION 'flagger accepted CASE without a result expression: %', source;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;
    FOR source IN VALUES ('RETURN CASE WHEN TRUE THEN 7 ELSE ''str'' + 1 END AS v'),
                         ($gql$RETURN CASE WHEN TRUE THEN 7 ELSE 1 + '\u0000' END AS v$gql$),
                         ('RETURN CASE WHEN TRUE THEN 7 ELSE -UNKNOWN END AS v'),
                         ('MATCH (:Missing) RETURN CASE WHEN TRUE THEN 7 ELSE 1 + CAST(NULL AS BOOLEAN) END AS v')
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(v jsonb);
            RAISE EXCEPTION 'a statically nonnumeric arithmetic operand was accepted: %', source;
        EXCEPTION WHEN datatype_mismatch THEN NULL;
        END;
    END LOOP;
    FOR source IN VALUES ('RETURN CASE WHEN TRUE THEN 7 ELSE ''str'' END AS v'),
                         ('RETURN CASE 1 WHEN 1 THEN TRUE ELSE 7 END AS v'),
                         ('RETURN COALESCE(NULL, TRUE, 7) AS v'),
                         ('RETURN CASE WHEN TRUE THEN 7 ELSE CASE WHEN 1 THEN 2 END END AS v'),
                         ('RETURN CASE WHEN TRUE THEN TRUE ELSE NOT ''true'' END AS v'),
                         ('RETURN CASE WHEN TRUE THEN TRUE ELSE (1 IS UNKNOWN) END AS v'),
                         ('OPTIONAL MATCH (n:Missing) WHERE ''true'' RETURN 7 AS v')
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(v jsonb);
            RAISE EXCEPTION 'a statically invalid conditional or Boolean expression was accepted: %', source;
        EXCEPTION WHEN datatype_mismatch THEN NULL;
        END;
    END LOOP;
    FOR source IN VALUES ('RETURN (UNKNOWN = 1) IS UNKNOWN AS hit'),
                         ('RETURN (CASE WHEN TRUE THEN TRUE ELSE 1 < ''s'' END) IS NOT NULL AS hit'),
                         ('RETURN (CASE 1 WHEN 1 THEN TRUE WHEN ''s'' THEN FALSE END) IS NOT NULL AS hit'),
                         ('RETURN (NULLIF(UNKNOWN, 1)) IS NULL AS hit'),
                         ('MATCH (n:Missing) WHERE UNKNOWN = (1 + 0) RETURN TRUE IS TRUE AS hit'),
                         ('MATCH (n WHERE (1 + 0) = FALSE) RETURN TRUE IS TRUE AS hit')
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(hit boolean);
            RAISE EXCEPTION 'a comparison with incompatible declared scalar types was accepted: %', source;
        EXCEPTION WHEN datatype_mismatch THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT unknown_number AND unknown_string AND more FROM gql.query(g, $gql$
        RETURN (NULL = 1) IS UNKNOWN AS unknown_number,
               ('s' = NULL) IS UNKNOWN AS unknown_string, 0.1E0 > 0.1 AS more
        $gql$) AS t(unknown_number boolean, unknown_string boolean, more boolean)),
        'null-typed operands and mixed exact/approximate numbers are still comparable';
    ASSERT (SELECT checked = '1'::jsonb FROM gql.query(g, $gql$
        MATCH (n) WHERE GRAPH_ID(n) = 1 OPTIONAL MATCH (n)-[:Missing]->(peer)
        RETURN CASE WHEN EXISTS { (n)-[:KNOWS]->() } AND peer IS NULL THEN COUNT(*)
                    ELSE 1 / COUNT(peer) END AS checked
        $gql$) AS t(checked jsonb)), 'conditional operands see inherited and optional bindings';
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN 1 / COUNT(NULL) AS result_value LIMIT 0') AS t(value numeric);
        RAISE EXCEPTION 'a terminal limit hid a composite aggregate expression error';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n) WHERE 1 / (n.age - 40) > 0 RETURN n LIMIT 0') AS t(n gql.node_value);
        RAISE EXCEPTION 'a terminal limit hid a MATCH predicate error';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, $gql$
            MATCH (n) RETURN GRAPH_ID(n) AS id, 1 / (n.age - 40) AS result_value
            ORDER BY id LIMIT 1
        $gql$, '{}', 1) AS t(id gql.graphid, result_value numeric);
        RAISE EXCEPTION 'a filled terminal page hid a later projection error';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, $gql$
        MATCH (n) ORDER BY GRAPH_ID(n) LIMIT 0 RETURN 1 / (n.age - 40) AS result_value LIMIT 1
        $gql$) AS t(result_value numeric)), 'an input page still removes rows before result evaluation';
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n) WHERE 1 / (n.age - 40) IS NOT NULL LIMIT 0 RETURN n') AS t(n gql.node_value);
        RAISE EXCEPTION 'a zero input limit hid a preceding MATCH predicate error';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n) WHERE 1 / (n.age - 40) IS NOT NULL LIMIT 1 RETURN n') AS t(n gql.node_value);
        RAISE EXCEPTION 'a filled input page hid a later MATCH predicate error';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n) ORDER BY 1 / (n.age - 40) LIMIT 0 RETURN n') AS t(n gql.node_value);
        RAISE EXCEPTION 'an empty input page hid its own sort key error';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, $gql$
        LIMIT 0 MATCH (n) WHERE 1 / (n.age - 40) IS NOT NULL LIMIT 1
        RETURN 1 / 0 AS result_value
        $gql$) AS t(result_value numeric)), 'an empty initial page suppresses later evaluation';
    ASSERT (SELECT (n).id = '2' FROM gql.query(g,
        'MATCH (n) RETURN n ORDER BY GRAPH_ID(n) OFFSET 1 LIMIT 1', '{}', 1) AS t(n gql.node_value)),
        'the drained terminal page applies the output bound only to returned rows';
    ASSERT (SELECT array_agg(value) = ARRAY[4]::numeric[]
        FROM gql.query(g, 'MATCH (n) RETURN COUNT(*) + 1 AS result_value GROUP BY ()') AS t(value numeric)),
        'explicit grouping evaluates a compound vertical set function over the group, not a unit table';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n) RETURN n ORDER BY COUNT(*)') AS t(n gql.node_value);
        RAISE EXCEPTION 'a sort aggregate introduced its own grouping in unit-table mode';
    EXCEPTION WHEN grouping_error THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH WALK ()-[e]->{1}(b) RETURN b ORDER BY COUNT(e)') AS t(b gql.node_value);
        RAISE EXCEPTION 'a horizontal aggregate appeared only in ORDER BY in unit-table mode';
    EXCEPTION WHEN grouping_error THEN NULL;
    END;
END;
$$;
DO $$
DECLARE g constant text := 'query "graph';
DECLARE q text;
BEGIN
    FOREACH q IN ARRAY ARRAY[
        'MATCH (a) WHERE 1 / (a.age - 40) IS NOT NULL LIMIT 0 MATCH (b) RETURN b',
        'MATCH (a) WHERE 1 / (a.age + 1.5) IS NOT NULL LIMIT 1 MATCH (b) RETURN b',
        'MATCH (a) WHERE 1 / (a.age - 40) IS NOT NULL LIMIT 0 MATCH (b:Missing) RETURN b',
        'MATCH (a) ORDER BY 1 / (a.age - 40) LIMIT 0 MATCH (b) RETURN b',
        'MATCH (a) WHERE 1 / (a.age - 40) IS NOT NULL OFFSET 1
           MATCH (b) LIMIT 0 MATCH (c:Missing) RETURN c']
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, q) AS t(n gql.node_value);
            RAISE EXCEPTION 'a later match or page hid an earlier evaluation error: %', q;
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN EXISTS {
            MATCH (a) ORDER BY 1 / (a.age - 40) LIMIT 0 MATCH (:Missing) RETURN TRUE AS yes
        } AS hit') AS t(hit boolean);
        RAISE EXCEPTION 'an empty nested MATCH hid an earlier sort-key error';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (a) LIMIT 0 OPTIONAL MATCH (b) WHERE 1 / 0 > 0 RETURN 1 / 0 AS result_value')
        AS t(result_value numeric)), 'no later predicate or projection runs on an empty page';
    ASSERT (SELECT (a).id = '3' AND b IS NULL FROM gql.query(g,
        'MATCH (a) OPTIONAL MATCH (a)-[:KNOWS]->(b)
         ORDER BY a.age + b.age DESC NULLS FIRST, GRAPH_ID(a) DESC LIMIT 1
         MATCH (a) RETURN a, b') AS t(a gql.node_value, b gql.node_value)),
        'a finite page preserves compound sort order and optional fallback';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH (a) ORDER BY GRAPH_ID(a) DESC LIMIT $take MATCH (a) OFFSET $skipped
         MATCH (a) RETURN DISTINCT GRAPH_ID(a) AS id ORDER BY id ASC LIMIT 1',
        '{"take":2,"skipped":0}') AS t(id gql.graphid)),
        'successive page boundaries preserve bindings and terminal order';
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (a) WHERE 1 / (a.age - 40) IS NOT NULL
             MATCH (b) WHERE GRAPH_ID(b) = 9999 RETURN a') AS t(n gql.node_value);
        RAISE EXCEPTION 'a later empty point lookup masked an unpaged MATCH diagnostic';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 9999 OPTIONAL MATCH (b) WHERE 1 / 0 > 0 RETURN b')
        AS t(n gql.node_value)), 'an empty earlier match still prevents later evaluation';
    FOREACH q IN ARRAY ARRAY[
        'MATCH (a) WHERE GRAPH_ID(a) = 1 MATCH (a) WHERE 1 / (a.age - 40) IS NOT NULL RETURN a',
        'MATCH (a) WHERE GRAPH_ID(a) = 1 OPTIONAL MATCH (a WHERE 1 / (a.age - 40) IS NOT NULL) RETURN a',
        'OPTIONAL MATCH (a:Missing) MATCH (a) WHERE 1 / (a.age - 40) IS NOT NULL RETURN a']
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, q) AS t(a gql.node_value);
            RAISE EXCEPTION 'joining an inherited identity hid a local predicate error: %', q;
        EXCEPTION WHEN division_by_zero THEN NULL;
        END;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (a:Missing) OPTIONAL MATCH (a) WHERE 1 / (a.age - 40) IS NOT NULL RETURN a')
        AS t(a gql.node_value)), 'an empty working table does not visit local candidates';
    ASSERT (SELECT (a).id = '1' AND b IS NULL FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 1 OPTIONAL MATCH (a), (b) WHERE GRAPH_ID(a) = 2
         MATCH (a) RETURN *') AS t(a gql.node_value, b gql.node_value)),
        'late joining keeps the first binding and exposes a shared name only once';
    ASSERT (SELECT (a).id = '1' FROM gql.query(g,
        'MATCH (a) MATCH (a), (a) RETURN * ORDER BY GRAPH_ID(a) LIMIT 1') AS t(a gql.node_value)),
        'shared names keep their identity with or without a staged predicate';
    ASSERT (SELECT array_agg(id ORDER BY id) = ARRAY['4','5']::gql.graphid[] FROM gql.query(g,
        'MATCH p = (a)-[e:KNOWS]->(b) MATCH (b)<-[e]-(a) WHERE PATH_LENGTH(p) = 1
         RETURN GRAPH_ID(e) AS id') AS t(id gql.graphid)),
        'shared edges keep their identity and earlier paths remain visible';
    FOREACH q IN ARRAY ARRAY[
        'MATCH (a) WHERE GRAPH_ID(b) = 2 MATCH (b) RETURN a',
        'MATCH (a) WHERE PATH_LENGTH(p) = 1 MATCH p = (a)->() RETURN a']
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, q) AS t(a gql.node_value);
            RAISE EXCEPTION 'a MATCH predicate accepted a future binding: %', q;
        EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN EXISTS {
            MATCH (a) WHERE GRAPH_ID(a) = 1 MATCH (a) WHERE 1 / (a.age - 40) IS NOT NULL
            RETURN TRUE AS yes
        } AS hit') AS t(hit boolean);
        RAISE EXCEPTION 'a shared binding hid a nested candidate error';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, $gql$
            MATCH (a) WHERE GRAPH_ID(a) = 1
            RETURN EXISTS { (peer)((a WHERE 1 / (a.age - 40) IS NOT NULL)) }
            $gql$) AS t(hit boolean);
        RAISE EXCEPTION 'a shared secondary alias hid a local candidate error';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
END;
$$;
SET client_min_messages = warning;
\set VERBOSITY sqlstate
SELECT least IS NULL, greatest IS NULL FROM gql.query(NULL,
    'RETURN MIN(NULL), MAX(DISTINCT NULLIF(NULL, 1))') AS t(least jsonb, greatest jsonb);
SELECT least IS NULL, greatest IS NULL FROM gql.request(
    'RETURN MIN(ALL (NULL)) AS least, MAX(DISTINCT NULLIF((NULL), 5)) AS greatest')
    AS t(least boolean, greatest boolean);
SELECT greatest FROM gql.request(
    'RETURN MAX(CASE WHEN TRUE THEN (NULL) END) AS greatest LIMIT 0') AS t(greatest boolean);
SELECT least IS NULL FROM gql.request('RETURN MIN(NULL) AS least') AS t(least jsonb);
SELECT greatest IS NULL FROM gql.query(NULL,
    'RETURN MAX($provided) AS greatest', '{"provided":null}') AS t(greatest jsonb);
SELECT age, hits FROM gql.query('query "graph',
    'MATCH (n) RETURN n.age AS age, COUNT(DISTINCT n.null_value) AS hits ORDER BY age OFFSET 1 LIMIT 1',
    '{}', 1) AS t(age jsonb, hits bigint);
SELECT hits FROM gql.query('query "graph',
    'MATCH (:Missing) RETURN COUNT(NULL) AS hits') AS t(hits bigint);
-- The CASE evaluates a null-eliminating set function only on the chosen row.
SELECT total FROM gql.query('query "graph', $gql$
    MATCH (n) RETURN (CASE WHEN GRAPH_ID(n) = 1 THEN COUNT(n.null_value) ELSE COUNT(*) END) + 0 AS total
    LIMIT 0
$gql$) AS t(total numeric);
-- An optional NULL reference is eliminated even when no result row is returned.
SELECT a FROM gql.query('query "graph',
    'OPTIONAL MATCH (n:Missing) RETURN MIN(DISTINCT n) AS a LIMIT 0') AS t(a gql.node_value);
SELECT a::text IS NULL, b::text IS NULL FROM gql.query('query "graph',
    'OPTIONAL MATCH ()-[e:Missing]->(n) RETURN MAX(n) AS a, MIN(e) AS b')
    AS t(a gql.node_value, b gql.edge_value);
SELECT least FROM gql.query('query "graph',
    'MATCH (n) WHERE GRAPH_ID(n) = 1 RETURN MIN(DISTINCT n.null_value) AS least LIMIT 0')
    AS t(least jsonb);
-- The same constant NULL operand is eliminated separately on each unit table.
SELECT least FROM gql.query('query "graph', $gql$
    MATCH () RETURN MIN(DISTINCT NULLIF('\u0000', '\U000000')) AS least LIMIT 0
$gql$) AS t(least gql.property_scalar);
SELECT hits FROM gql.query('query "graph', $gql$
    MATCH () RETURN COUNT(DISTINCT NULLIF(1, 1)) AS hits LIMIT 0
$gql$) AS t(hits bigint);
SELECT rows, hits FROM gql.query('query "graph', $gql$
    OPTIONAL MATCH (:Missing) RETURN COUNT(*) AS rows, COUNT(DISTINCT NULLIF(1, 1)) AS hits
$gql$) AS t(rows bigint, hits bigint);
SELECT mean IS NULL FROM gql.query('query "graph',
    'OPTIONAL MATCH (n:Missing) RETURN AVG(DISTINCT CAST(n.age AS DECIMAL)) AS mean')
    AS t(mean numeric);
-- The same compiled body must produce a warning on each reached occurrence.
SELECT 'wide nested aggregate', hit FROM gql.request('RETURN COALESCE(' ||
    repeat('NULLIF(EXISTS { RETURN COUNT(*) AS witness }, TRUE),', 520) ||
    repeat('NULLIF(EXISTS { RETURN COUNT(NULL) AS witness }, TRUE),', 2) ||
    'TRUE, EXISTS { RETURN COUNT(NULL) AS witness }) AS hit') AS t(hit boolean);
\set VERBOSITY default
SET pg_gql.legacy_return_grouping = on;
DO $$ BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.query('query "graph',
        'MATCH (n) RETURN 1 / (n.age - 40) AS result_value LIMIT 0') AS t(result_value numeric)),
        'legacy terminal paging still pushes the SQL limit down';
END $$;
SET client_min_messages = warning;
\set VERBOSITY sqlstate
-- SQL null and JSON null are each diagnosed before DISTINCT ignores them.
SELECT n FROM gql.query('query "graph',
    'MATCH (n) WHERE GRAPH_ID(n) = 1 OR GRAPH_ID(n) = 2 RETURN COUNT(DISTINCT n.null_value) AS n')
    AS t(n bigint);
-- The final page must not hide operands, but an empty initial page has none.
SELECT n FROM gql.query('query "graph', 'RETURN COUNT(NULL) AS n LIMIT 0') AS t(n bigint);
SELECT n FROM gql.query('query "graph', 'LIMIT 0 RETURN COUNT(NULL) AS n') AS t(n bigint);
SELECT name, hits FROM gql.query('query "graph',
    'MATCH (n) RETURN n.name AS name, COUNT(n.null_value) AS hits ORDER BY name OFFSET 1 LIMIT 1',
    '{}', 1) AS t(name jsonb, hits bigint);
SELECT hit FROM gql.query('query "graph',
    'RETURN EXISTS { RETURN SUM(CAST(NULL AS INTEGER)) AS n LIMIT 0 } AS hit') AS t(hit boolean);
-- An optional fallback is a real input row; COUNT(*) still has no operand.
SELECT rows, bound FROM gql.query('query "graph',
    'OPTIONAL MATCH (n:Missing) RETURN COUNT(*) AS rows, COUNT(n) AS bound')
    AS t(rows bigint, bound bigint);
SELECT n FROM gql.query('query "graph',
    'MATCH WALK ()-[:LOOP]->{1}(b) RETURN COUNT(b.missing) AS n LIMIT 0') AS t(n bigint);
SELECT n FROM gql.query('query "graph',
    'MATCH WALK ()-[e:LOOP]->{1}() RETURN COUNT(e.rank) AS n') AS t(n bigint);
\set VERBOSITY default
SET client_min_messages = error;
DO $$
DECLARE g constant text := 'query "graph';
BEGIN
    -- Preserve the historical whole-input SELECT assertions in this block.
    SET LOCAL pg_gql.legacy_select_grouping = on;
    ASSERT (SELECT hits = 2 FROM gql.query(g,
        '{ { MATCH ()-[:KNOWS]->() RETURN COUNT(*) AS hits } };') AS t(hits bigint)),
        'bare nested query statements preserve the ambient graph and multiplicity';
    ASSERT (SELECT n = '1'::jsonb FROM gql.query(g,
        repeat('{ ', 32) || 'RETURN 1 AS n' || repeat(' }', 32)) AS t(n jsonb)),
        'the last permitted ambient wrapper level is accepted';
    ASSERT (SELECT (n).id = '1' AND present AND NOT discarded FROM gql.query(g, $gql$
        MATCH (n) WHERE GRAPH_ID(n) = 1
        RETURN n, EXISTS { { MATCH (n)-[:KNOWS]->(peer) RETURN peer OFFSET 1 } } AS present,
                  EXISTS { { LIMIT 0 OPTIONAL MATCH (m) RETURN m } } AS discarded
        $gql$) AS t(n gql.node_value, present boolean, discarded boolean)),
        'ambient wrappers preserve imported bindings and nested input and terminal pages';
    ASSERT (SELECT hits = 2 FROM gql.query(g, $gql$
        SELECT COUNT(*) AS hits
        FROM CURRENT_GRAPH { { SELECT * FROM CURRENT_GRAPH MATCH ()-[:KNOWS]->() } }
        $gql$) AS t(hits bigint)),
        'a graph-prefixed source may use an ambient wrapper around a focused query';
    BEGIN
        PERFORM FROM gql.query(g, '{ RETURN 1 AS n; }') AS t(n jsonb);
        RAISE EXCEPTION 'a statement terminator was accepted inside an ambient query';
    EXCEPTION WHEN syntax_error THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, repeat('{ ', 33) || 'RETURN 1 AS n' || repeat(' }', 33)) AS t(n jsonb);
        RAISE EXCEPTION 'nested ambient queries exceeded the nesting bound';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT age = '30'::jsonb FROM gql.query(g,
        'SELECT DISTINCT n.age AS age FROM CURRENT_GRAPH MATCH (n)
         WHERE n.age > 0 ORDER BY age OFFSET 0 LIMIT 1') AS t(age jsonb));
    ASSERT (SELECT (n).id = '1' AND yes FROM gql.query(g,
        'SELECT n, EXISTS { SELECT n.age AS age } AS yes
         FROM CURRENT_GRAPH MATCH (n) WHERE GRAPH_ID(n) = 1') AS t(n gql.node_value, yes boolean)),
        'SELECT accepts an implicit alias for a binding and a correlated SELECT in EXISTS';
    ASSERT (SELECT (n).id = '2' FROM gql.query(g,
        'SELECT * FROM CURRENT_PROPERTY_GRAPH MATCH (n) WHERE GRAPH_ID(n) = 2')
        AS t(n gql.node_value));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'SELECT n FROM CURRENT_GRAPH OPTIONAL MATCH (n) WHERE GRAPH_ID(n) = 99')
        AS t(n gql.node_value)), 'SELECT WHERE must not create an optional fallback';
    ASSERT (SELECT hits = 1 AND missing = 0 FROM gql.query(g,
        'SELECT COUNT(*) AS hits, COUNT(PATH_LENGTH(p)) AS missing
         FROM CURRENT_GRAPH OPTIONAL MATCH p = (n)
         WHERE GRAPH_ID(n) = 99 WHERE p IS NULL') AS t(hits bigint, missing bigint)),
        'a separate SELECT WHERE sees the nullable row after MATCH WHERE';
    ASSERT (SELECT hits = 1 FROM gql.query(g,
        'SELECT COUNT(*) AS hits FROM CURRENT_GRAPH OPTIONAL MATCH (n:Missing) WHERE n IS NULL')
        AS t(hits bigint)), 'a sole WHERE after OPTIONAL MATCH sees the null extension';
    ASSERT (SELECT age = '30'::jsonb AND hits = 1 FROM gql.query(g,
        'SELECT n.age AS age, COUNT(*) AS hits FROM CURRENT_GRAPH MATCH (n)
         GROUP BY n HAVING n.age > 0 AND COUNT(*) = 1 ORDER BY age LIMIT 1')
        AS t(age jsonb, hits bigint)),
        'HAVING uses grouped values and filters before the result page';
    ASSERT (SELECT hits = 3 FROM gql.query(g,
        'SELECT COUNT(*) AS hits FROM CURRENT_GRAPH MATCH (n)
         HAVING COUNT(n.age) = $expected AND MAX(0.1E0) > 0.1',
        '{"expected":3}') AS t(hits bigint)),
        'hidden aggregates keep their SQL types, including exact mixed FLOAT comparisons';
    ASSERT (SELECT hits = 0 FROM gql.query(g,
        'SELECT COUNT(*) AS hits FROM CURRENT_GRAPH MATCH (:Missing)
         HAVING COUNT(*) = 0') AS t(hits bigint)),
        'HAVING can keep the implicit group formed over empty input';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'SELECT COUNT(*) AS hits FROM CURRENT_GRAPH MATCH (:Missing)
         HAVING MAX(0.1E0) > 0') AS t(hits bigint)), 'UNKNOWN HAVING discards a group';
    ASSERT (SELECT shared AND extended AND NOT has_path FROM gql.query(g, $gql$
        MATCH (n) WHERE GRAPH_ID(n) = 1
        RETURN EXISTS { SELECT * FROM CURRENT_GRAPH OPTIONAL MATCH (n:Missing) },
               EXISTS { SELECT p FROM CURRENT_GRAPH OPTIONAL MATCH p = (n)-[]->(b)
                        WHERE GRAPH_ID(n) = 99 WHERE p IS NULL },
               EXISTS { SELECT p FROM CURRENT_GRAPH OPTIONAL MATCH p = (n)-[]->(b)
                        WHERE GRAPH_ID(n) = 99 WHERE p IS NOT NULL }
        $gql$) AS t(shared boolean, extended boolean, has_path boolean)),
        'nested SELECT preserves inherited names and filters after optional fallback';
    ASSERT (SELECT retained AND NOT paged FROM gql.query(g, $gql$
        RETURN EXISTS { SELECT COUNT(*) AS hits FROM CURRENT_GRAPH MATCH (n)
                        HAVING COUNT(*) > 2 },
               EXISTS { SELECT COUNT(*) AS hits FROM CURRENT_GRAPH MATCH (n)
                        HAVING COUNT(*) > 2 OFFSET 1 }
        $gql$) AS t(retained boolean, paged boolean)),
        'nested SELECT applies HAVING and terminal paging before testing existence';
    ASSERT (SELECT hits = 2 FROM gql.query(g, $gql$
        SELECT COUNT(*) AS hits
        FROM CURRENT_GRAPH MATCH (a), p = (a)-[:KNOWS]->(b) WHERE GRAPH_ID(a) = 1,
             ./`query "graph` MATCH (b)
        WHERE GRAPH_ID(b) = 2 AND PATH_LENGTH(p) = 1
        $gql$) AS t(hits bigint)),
        'SELECT distinguishes paths from sources and joins shared elements without multiplying them';
    ASSERT (SELECT hits = 1 FROM gql.query(g, $gql$
        SELECT COUNT(*) AS hits
        FROM CURRENT_GRAPH OPTIONAL MATCH (a) WHERE a.age < 0 AND GRAPH_ID(a) = 99,
             CURRENT_PROPERTY_GRAPH MATCH (b)
        WHERE a IS NULL AND GRAPH_ID(b) = 2
        $gql$) AS t(hits bigint)),
        'a nonfinal WHERE qualifies its own optional match before the final SELECT filter';
    ASSERT (SELECT (a).id = '1' AND (b).id = '2' FROM gql.query(g, $gql$
        SELECT *
        FROM CURRENT_GRAPH MATCH (a)-[:KNOWS]->(b),
             CURRENT_GRAPH MATCH (a)
        LIMIT 1
        $gql$) AS t(a gql.node_value, b gql.node_value)),
        'SELECT star yields each declared name only once across sources';
    ASSERT (SELECT hits = 2 FROM gql.query(g, $gql$
        SELECT COUNT(*) AS hits
        FROM { SELECT * FROM CURRENT_GRAPH MATCH ()-[:KNOWS]->() }
        WHERE TRUE
        $gql$) AS t(hits bigint)),
        'SELECT star with no named bindings preserves match multiplicity in a source';
    ASSERT (SELECT kept AND NOT paged AND NOT missing AND optional_row FROM gql.query(g, $gql$
        RETURN EXISTS { SELECT DISTINCT * FROM CURRENT_GRAPH MATCH ()-[:KNOWS]->() },
               EXISTS { SELECT DISTINCT * FROM CURRENT_GRAPH MATCH ()-[:KNOWS]->() OFFSET 1 },
               EXISTS { SELECT DISTINCT * FROM CURRENT_GRAPH MATCH (:Missing) },
               EXISTS { SELECT DISTINCT * FROM CURRENT_GRAPH OPTIONAL MATCH (:Missing) }
        $gql$) AS t(kept boolean, paged boolean, missing boolean, optional_row boolean)),
        'zero-column DISTINCT retains one row only for nonempty input, before paging';
    ASSERT (SELECT hits = 2 FROM gql.query(g, $gql$
        SELECT COUNT(*) AS hits
        FROM CURRENT_GRAPH MATCH p = ()-[:KNOWS]->(),
             CURRENT_GRAPH MATCH p = ()-[:KNOWS]->()
        $gql$) AS t(hits bigint)),
        'a repeated path name correlates the entire path, not just its endpoints';
    ASSERT (SELECT yes FROM gql.query(g, $gql$
        MATCH (n) WHERE GRAPH_ID(n) = 1
        RETURN EXISTS {
            SELECT * FROM CURRENT_GRAPH MATCH (n)-[:KNOWS]->(b),
                          CURRENT_GRAPH MATCH (n) WHERE b.age = 40
        }
        $gql$) AS t(yes boolean)),
        'multiple SELECT sources preserve correlation from EXISTS';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, $gql$
        SELECT COUNT(*) AS hits FROM CURRENT_GRAPH MATCH ()-[:KNOWS]->()
        HAVING FALSE
        $gql$) AS t(hits bigint)), 'a count optimization must not bypass HAVING';

    BEGIN
        PERFORM FROM gql.query(g, 'SELECT 1') AS t(n jsonb);
        RAISE EXCEPTION 'a SELECT literal was accepted without a result alias';
    EXCEPTION WHEN syntax_error THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'SELECT (n) FROM CURRENT_GRAPH MATCH (n)') AS t(n gql.node_value);
        RAISE EXCEPTION 'a parenthesized SELECT expression was treated as a bare binding';
    EXCEPTION WHEN syntax_error THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'SELECT 1 AS x, 2 AS x') AS t(x jsonb, y jsonb);
        RAISE EXCEPTION 'duplicate SELECT aliases were accepted';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'SELECT a FROM CURRENT_GRAPH MATCH (a) WHERE b.age = 40,
             CURRENT_GRAPH MATCH (b)') AS t(a gql.node_value);
        RAISE EXCEPTION 'a SELECT source could read a variable declared only in a later source';
    EXCEPTION WHEN undefined_column THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'SELECT COUNT(*) AS hits FROM CURRENT_GRAPH MATCH (n) HAVING hits > 0') AS t(hits bigint);
        RAISE EXCEPTION 'HAVING incorrectly resolved a SELECT output alias';
    EXCEPTION WHEN grouping_error THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'SELECT SUM(1 / (GRAPH_ID(n) - 1)) AS total FROM CURRENT_GRAPH MATCH (n) HAVING FALSE')
            AS t(total numeric);
        RAISE EXCEPTION 'HAVING skipped projection of an aggregating item';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
END;
$$;
DO $$
DECLARE
    g constant text := 'query "graph';
    long_name constant text := repeat('a', 65);
BEGIN
    ASSERT (SELECT score = 42 AND precise AND float8send(negative_zero) = decode('8000000000000000', 'hex')
        FROM gql.query(g, $gql$
            SELECT x + $delta AS score, f > 0.1 AS precise,
                   CASE WHEN z = 0 THEN z ELSE 1E0 END AS negative_zero
            FROM { SELECT x, 0.1E0 AS f, -0E0 AS z FROM { SELECT CAST($datum_number AS INTEGER) AS x } }
            WHERE x < $upper_bound AND f > 0.1
        $gql$, '{"datum_number":40,"delta":2,"upper_bound":41}')
        AS t(score numeric, precise boolean, negative_zero double precision)),
        'nested source parameters and native FLOAT operands keep their types and values';
    ASSERT (SELECT hits = 1 AND age = 30 FROM gql.query(g, $gql$
        SELECT COUNT(n) AS hits, CAST(n.age AS INTEGER) AS age
        FROM CURRENT_GRAPH { MATCH (n) RETURN n ORDER BY GRAPH_ID(n) LIMIT 2 }
        WHERE n.age > 0 GROUP BY CAST(n.age AS INTEGER)
        HAVING COUNT(*) = 1 ORDER BY age LIMIT 1
        $gql$) AS t(hits bigint, age integer)),
        'source paging precedes outer filtering, grouping and paging';
    ASSERT (SELECT (p).edges = edges AND ids = ARRAY['1'::gql.graphid, '2'::gql.graphid]
            AND (n).id = '1' AND name = 'Ada' AND hop = 1
        FROM gql.query(g, $gql$
            SELECT p, n, NODE_IDS(p) AS ids, EDGES(p) AS edges, CAST(n.name AS STRING) AS name,
                   PATH_LENGTH(p) AS hop
            FROM CURRENT_PROPERTY_GRAPH { MATCH p = (a)-[:KNOWS]->() RETURN a AS n, p }
            WHERE GRAPH_ID(n) = 1 AND PATH_LENGTH(p) > 0 LIMIT 1
        $gql$) AS t(p gql.path_value, n gql.node_value, ids gql.graphid[], edges gql.edge_value[],
                     name text, hop integer)),
        'source aliases retain element and path images and support their metadata';
    ASSERT (SELECT hits = 1 AND present = 0 FROM gql.query(g, $gql$
        SELECT COUNT(*) AS hits, COUNT(n) AS present
        FROM CURRENT_GRAPH { OPTIONAL MATCH p = (n:Missing) RETURN n, p }
        WHERE n IS NULL AND p IS NULL
        $gql$) AS t(hits bigint, present bigint)), 'outer predicates see an optional source null extension';
    ASSERT (SELECT hits = 0 FROM gql.query(g, $gql$
        SELECT COUNT(*) AS hits FROM CURRENT_GRAPH { MATCH (n:Missing) RETURN n }
        $gql$) AS t(hits bigint)), 'empty subquery input is not the unit input';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, $gql$
        SELECT 1 / k AS guarded FROM { SELECT 0 AS k } WHERE k <> 0
        $gql$) AS t(guarded numeric)), 'an outer filter qualifies rows before strict projections';
    ASSERT (SELECT k = 30 AND higher AND NOT paged FROM gql.query(g, $gql$
        SELECT k, EXISTS { MATCH (m) WHERE m.age > k RETURN m } AS higher,
               EXISTS { RETURN EXISTS { RETURN k } OFFSET 1 } AS paged
        FROM { SELECT CAST(30 AS INTEGER) AS k }
        WHERE EXISTS { MATCH (m) WHERE m.age = k RETURN m }
        $gql$) AS t(k integer, higher boolean, paged boolean)),
        'SELECT predicates and projections correlate with the subquery output across EXISTS scopes';
    ASSERT (SELECT result_age = 30 AND same_element AND NOT same_age FROM gql.query(g, $gql$
        SELECT CAST(hit.age AS INTEGER) AS result_age,
               EXISTS { MATCH (m) WHERE GRAPH_ID(m) = GRAPH_ID(hit) RETURN m } AS same_element,
               EXISTS { MATCH (m) WHERE m.age > hit.age AND m.age <= hit.age RETURN m } AS same_age
        FROM CURRENT_GRAPH { MATCH (n) WHERE GRAPH_ID(n) = 1 RETURN n AS hit }
        $gql$) AS t(result_age integer, same_element boolean, same_age boolean)),
        'EXISTS can read element metadata and properties from a SELECT subquery alias';
    ASSERT (SELECT keep_row AND NOT reject_row FROM gql.query(g, $gql$
        SELECT EXISTS { SELECT p FROM { SELECT 20 AS p } WHERE p < k } AS keep_row,
               EXISTS { SELECT p FROM { SELECT 40 AS p } WHERE p < k } AS reject_row
        FROM { SELECT 30 AS k }
        $gql$) AS t(keep_row boolean, reject_row boolean)),
        'inner and outer SELECT input columns use separate binding scopes';
    ASSERT (SELECT (n).id = '1' AND focused AND paged AND NOT dropped FROM gql.query(g, $gql$
        MATCH (n) WHERE GRAPH_ID(n) = 1
        RETURN n, EXISTS { SELECT v FROM { SELECT CAST(n.age AS INTEGER) AS v }
                           WHERE v + n.age = 60 } AS focused,
                  EXISTS { SELECT rank_value FROM CURRENT_GRAPH {
                               MATCH (n)-[e:KNOWS]->()
                               RETURN CAST(e.rank AS INTEGER) AS rank_value
                               ORDER BY rank_value DESC LIMIT $cap
                           } WHERE rank_value = 2 } AS paged,
                  EXISTS { SELECT rank_value FROM CURRENT_GRAPH {
                               MATCH (n)-[e:KNOWS]->()
                               RETURN CAST(e.rank AS INTEGER) AS rank_value
                               ORDER BY rank_value DESC LIMIT $cap
                           } WHERE rank_value = 1 } AS dropped
        $gql$, '{"cap":1}') AS t(n gql.node_value, focused boolean, paged boolean, dropped boolean)),
        'SELECT sources import MATCH bindings and apply their own page before the outer filter';
    ASSERT (SELECT repeated AND NOT filtered FROM gql.query(g, $gql$
        SELECT EXISTS { SELECT v FROM CURRENT_GRAPH { MATCH (hit) RETURN CAST(hit.age AS INTEGER) AS v }
                        WHERE v = 30 } AS repeated,
               EXISTS { SELECT v FROM { SELECT n.age AS v FROM CURRENT_GRAPH MATCH (n) WHERE n.age > hit.age }
                        WHERE v = 30 } AS filtered
        FROM CURRENT_GRAPH { MATCH (n) WHERE GRAPH_ID(n) = 1 RETURN n AS hit }
        $gql$) AS t(repeated boolean, filtered boolean)),
        'graph-prefixed and focused sources can import an enclosing projected element';
    ASSERT (SELECT matched FROM gql.query(g, $gql$
        MATCH (n) WHERE GRAPH_ID(n) = 1
        RETURN EXISTS { SELECT v FROM CURRENT_GRAPH {
                            MATCH (a)((peer))(part = ()-[:KNOWS]->())
                            WHERE GRAPH_ID(peer) = GRAPH_ID(n)
                            RETURN PATH_LENGTH(part) AS v
                        } WHERE v = 1 } AS matched
        $gql$) AS t(matched boolean)),
        'local co-located aliases and subpaths in a source keep their own bindings';
    ASSERT (SELECT rows = 0 FROM gql.query(g, $gql$
        SELECT rows FROM CURRENT_GRAPH { OFFSET 1 OPTIONAL MATCH () RETURN COUNT(*) AS rows }
        $gql$) AS t(rows bigint)), 'a discarded source seed cannot produce optional fallback';
    ASSERT (SELECT kept AND NOT skipped FROM gql.query(g, $gql$
        MATCH (n) WHERE GRAPH_ID(n) = 1
        RETURN EXISTS { SELECT v FROM CURRENT_GRAPH {
                            ORDER BY n.age SKIP 0 RETURN n.age AS v
                        } WHERE v = 30 } AS kept,
               EXISTS { SELECT v FROM CURRENT_GRAPH {
                            ORDER BY n.age SKIP 1 MATCH (n) RETURN n.age AS v
                        } } AS skipped
        $gql$) AS t(kept boolean, skipped boolean)),
        'source initial sorting sees inherited bindings, and skipping removes their seed before MATCH';
    BEGIN
        PERFORM FROM gql.query(g, $gql$
            SELECT EXISTS { SELECT p FROM { SELECT p AS p } } AS circular_name
            FROM { SELECT 1 AS k }
        $gql$) AS t(circular_name boolean);
        RAISE EXCEPTION 'a SELECT input saw its own pending output';
    EXCEPTION WHEN undefined_column THEN NULL;
    END;
    ASSERT (SELECT missing FROM gql.query(g, $gql$
        SELECT EXISTS { SELECT p FROM { SELECT 1 AS p } WHERE n IS NULL } AS missing
        FROM { SELECT m AS n FROM CURRENT_GRAPH OPTIONAL MATCH (m:Missing) }
        $gql$) AS t(missing boolean)), 'an inherited optional source NULL survives into nested SELECT';
    ASSERT (SELECT node_hit AND edge_hit AND path_hit AND NOT reversed AND retained FROM gql.query(g, $gql$
        SELECT EXISTS { MATCH (hit) RETURN hit } AS node_hit,
               EXISTS { MATCH ()-[link]->() } AS edge_hit,
               EXISTS { MATCH p = ()-[:KNOWS]->() RETURN p } AS path_hit,
               EXISTS { MATCH p = ()<-[:KNOWS]-() RETURN p } AS reversed,
               EXISTS { OPTIONAL MATCH (hit:Missing) MATCH (hit)-[:KNOWS]->(peer) RETURN peer } AS retained
        FROM CURRENT_GRAPH { MATCH p = (hit)-[link:KNOWS]->() RETURN hit, link, p LIMIT 1 }
        $gql$) AS t(node_hit boolean, edge_hit boolean, path_hit boolean, reversed boolean, retained boolean)),
        'repeated source bindings match identity and path order, and survive optional fallback';
    ASSERT (SELECT NOT rebound FROM gql.query(g, $gql$
        SELECT EXISTS { MATCH (hit) } AS rebound
        FROM CURRENT_GRAPH { OPTIONAL MATCH (n:Missing) RETURN n AS hit }
        $gql$) AS t(rebound boolean)), 'a missing projected element is not rebound by an inner pattern';
    BEGIN
        PERFORM FROM gql.query(g, $gql$
            SELECT EXISTS { SELECT 1 / k AS broken FROM { SELECT 0 AS k } LIMIT 0 } AS paged
        $gql$) AS t(paged boolean);
        RAISE EXCEPTION 'a terminal EXISTS limit suppressed evaluation of the SELECT result';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ASSERT (SELECT a = '1'::jsonb AND z = '2'::jsonb FROM gql.query(g,
        'SELECT * FROM { SELECT 2 AS z, 1 AS `' || long_name || '` }') AS t(a jsonb, z jsonb)),
        'star uses exact source names in canonical order, independent of PostgreSQL identifier length';

    BEGIN
        PERFORM FROM gql.query(g, 'SELECT n FROM CURRENT_GRAPH { MATCH (n) RETURN n AS other }')
            AS t(n gql.node_value);
        RAISE EXCEPTION 'a SELECT subquery leaked an unprojected name';
    EXCEPTION WHEN undefined_column THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'SELECT * FROM CURRENT_GRAPH { RETURN 1 AS v, 2 AS v }')
            AS t(a jsonb, b jsonb);
        RAISE EXCEPTION 'a SELECT subquery accepted duplicate source names';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'SELECT * FROM CURRENT_GRAPH { RETURN 1 }') AS t(n jsonb);
        RAISE EXCEPTION 'a SELECT subquery accepted an unnamed source expression';
    EXCEPTION WHEN syntax_error THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, $gql$
            SELECT EXISTS { MATCH (hit) RETURN hit } AS repeated
            FROM { SELECT 1 AS hit }
        $gql$) AS t(repeated boolean);
        RAISE EXCEPTION 'a projected scalar was accepted as an element declaration';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
END;
$$;
DO $$
DECLARE g constant text := 'query "graph';
BEGIN
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH (n) WHERE EXISTS { q = (n)-[:KNOWS]->() WHERE PATH_LENGTH(q) = 1 }
         RETURN GRAPH_ID(n)') AS t(id gql.graphid)),
        'EXISTS can qualify a named inner path';
    ASSERT (SELECT array_agg(rank) = ARRAY['2'::jsonb] FROM gql.query(g,
        'MATCH p = ()-[e:KNOWS]->()
         WHERE EXISTS { MATCH p = ()-[f:KNOWS]->() WHERE f.rank >= $minimum AND PATH_LENGTH(p) = 1 }
         RETURN e.rank', '{"minimum":2}') AS t(rank jsonb)),
        'shared paths agree on the sequence of edges, not just length and endpoints';
    ASSERT (SELECT hits = 2 FROM gql.query(g,
        'MATCH p = ()-[:KNOWS]->() WHERE NOT EXISTS { p = ()<-[:KNOWS]-() } RETURN COUNT(*)')
        AS t(hits bigint)), 'a reversed traversal is not the same path';
    ASSERT (SELECT hits = 2 FROM gql.query(g,
        'MATCH p = ()-[:KNOWS]->()
         WHERE EXISTS (q = ()-[:KNOWS]->() WHERE p = q AND PATH_LENGTH(p) + PATH_LENGTH(q) = 2)
         RETURN COUNT(*)') AS t(hits bigint)),
        'an inner condition can compare an outer-only path and use its metadata';
    ASSERT (SELECT hits = 1 FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 3
         OPTIONAL MATCH p = (n)-[:KNOWS]->(peer)
         MATCH (n) WHERE NOT EXISTS { p = ()-[:KNOWS]->() }
         AND EXISTS { () WHERE p IS NULL AND (PATH_LENGTH(p) + 1) IS NULL }
         RETURN COUNT(*)') AS t(hits bigint)),
        'a missing optional path remains NULL and cannot be rebound inside EXISTS';
    ASSERT (SELECT hits = 2 AND bound = 2 FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 1
         OPTIONAL MATCH p = (n)-[:KNOWS]->(peer) WHERE EXISTS { p = ()-[:KNOWS]->() }
         RETURN COUNT(*), COUNT(PATH_LENGTH(p))') AS t(hits bigint, bound bigint)),
        'an EXISTS on the current optional candidate can see its material path';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n) WHERE EXISTS { n = ()-[:KNOWS]->() } RETURN COUNT(*)')
            AS t(hits bigint);
        RAISE EXCEPTION 'EXISTS accepted an outer node variable as a path';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n) WHERE EXISTS { () WHERE PATH_LENGTH(p) = 1 }
             MATCH p = (n)-[:KNOWS]->() RETURN COUNT(*)') AS t(hits bigint);
        RAISE EXCEPTION 'EXISTS could see an outer path before it entered scope';
    EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
    END;
END;
$$;
DO $$
DECLARE g constant text := 'query "graph';
BEGIN
    ASSERT (SELECT hits = 1 FROM gql.query(g,
        'MATCH (a), (b) WHERE EXISTS { (a)-[:KNOWS]->(b) } RETURN COUNT(*)')
        AS t(hits bigint)), 'multiple inner witnesses must not multiply the outer row';
    ASSERT (SELECT hits = 2 FROM gql.query(g,
        'MATCH (a)-[:KNOWS]->(b) WHERE EXISTS ((b)-[:BACK]->(a)) RETURN COUNT(*)')
        AS t(hits bigint)), 'correlation must preserve both bindings and outer multiplicity';
    ASSERT (SELECT hits = 2 FROM gql.query(g,
        'MATCH ()-[e]->() WHERE EXISTS { ()<-[e:KNOWS]-() } RETURN COUNT(*)')
        AS t(hits bigint)), 'a correlated edge is matched by identity, not traversal orientation';
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH (a) WHERE EXISTS { MATCH (a)-[e:KNOWS]->(b) WHERE e.rank >= $rank }
         RETURN GRAPH_ID(a)', '{"rank":2}') AS t(id gql.graphid)),
        'a single inner MATCH can qualify its own candidates using parameters';
    ASSERT (SELECT array_agg(b ORDER BY b) = ARRAY['1', '3']::gql.graphid[] FROM gql.query(g,
        'MATCH (a), (b) WHERE EXISTS { MATCH (a)-[:KNOWS]->(peer) WHERE peer.age > b.age }
         RETURN GRAPH_ID(b)') AS t(b gql.graphid)),
        'a strict inner predicate uses both a shared node and an outer-only property';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH (a) WHERE EXISTS { (b WHERE b.name = a.name)-[:BACK]->() }
         RETURN GRAPH_ID(a)') AS t(id gql.graphid)),
        'an inner element predicate can read an outer-only property';
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH (a) ORDER BY GRAPH_ID(a) LIMIT 1
         MATCH (a) WHERE EXISTS { (b WHERE b.age = a.age)-[:KNOWS]->() }
         RETURN GRAPH_ID(a)') AS t(id gql.graphid)),
        'an inherited property survives paging before the enclosing MATCH';
    ASSERT (SELECT hits = 2 FROM gql.query(g,
        'MATCH (a) WHERE (EXISTS (MATCH (a)-[:KNOWS]->()) IS NOT TRUE) RETURN COUNT(*)')
        AS t(hits bigint)), 'the result of EXISTS is a non-null Boolean';
    ASSERT (SELECT hits = 2 FROM gql.query(g,
        'MATCH (a) WHERE EXISTS { (a)-[:KNOWS]->() } = FALSE
         AND TRUE = EXISTS { ()-[:LOOP]->() } RETURN COUNT(*)')
        AS t(hits bigint)), 'comparison can use an EXISTS result on either side';
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH (a) WHERE CASE WHEN a.age < 100 THEN EXISTS { (a)-[:KNOWS]->() }
                             ELSE EXISTS { (b) WHERE b.nested > 1 } END
         RETURN GRAPH_ID(a)') AS t(id gql.graphid)),
        'an EXISTS in a skipped CASE result is not evaluated';
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (a) WHERE CASE WHEN a.age < 0 THEN EXISTS { (b) WHERE b.nested > 1 }
                                  ELSE FALSE END RETURN COUNT(*)') AS t(hits bigint);
        RAISE EXCEPTION 'a selected CASE arm did not evaluate its EXISTS';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ASSERT (SELECT hits = 0 FROM gql.query(g,
        'MATCH (a) WHERE NOT EXISTS { ()-[:LOOP]->() } RETURN COUNT(*)')
        AS t(hits bigint)), 'NOT EXISTS also works without outer references';
    ASSERT (SELECT hits = 3 FROM gql.query(g,
        'MATCH (a) WHERE EXISTS { (b)-[:BACK]->() }
         MATCH (b) WHERE GRAPH_ID(b) = 1 RETURN COUNT(*)') AS t(hits bigint)),
        'inner variables are not correlated to later outer declarations';
    ASSERT (SELECT hits = 0 FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 3 OPTIONAL MATCH (a)-[:KNOWS]->(b)
         MATCH (a) WHERE EXISTS { (b) } RETURN COUNT(*)') AS t(hits bigint)),
        'EXISTS cannot rebind a NULL outer variable';
    ASSERT (SELECT hits = 1 FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 3 OPTIONAL MATCH (a)-[e:KNOWS]->(b)
         MATCH (a) WHERE EXISTS { (n) WHERE b.age IS NULL AND (e IS NOT LABELED %) IS UNKNOWN }
         RETURN COUNT(*)') AS t(hits bigint)),
        'outer-only NULL properties and labeled predicates retain their NULL semantics';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (a) WHERE EXISTS { ()-[a]->() } RETURN COUNT(*)')
            AS t(hits bigint);
        RAISE EXCEPTION 'EXISTS accepted a node variable as an edge';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (a) WHERE EXISTS { (a)-[:KNOWS]->(b) } RETURN GRAPH_ID(b)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'EXISTS exposed its local variable to the outer query';
    EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (a) WHERE EXISTS { (n) WHERE n.age = b.age } MATCH (b) RETURN COUNT(*)')
            AS t(hits bigint);
        RAISE EXCEPTION 'EXISTS could see an outer variable before it entered scope';
    EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
    END;
END;
$$;
DO $$
DECLARE g constant text := 'query "graph';
BEGIN
    ASSERT (SELECT yes AND NOT no FROM gql.query(g,
        'RETURN EXISTS { ()-[:LOOP]->() }, EXISTS (MATCH (:Missing))')
        AS t(yes boolean, no boolean)), 'standalone RETURN can project existence and nonexistence';
    ASSERT (SELECT array_agg(flag ORDER BY id) = ARRAY[true, false] FROM gql.query(g,
        'MATCH (a) WHERE a.age > $cutoff
         RETURN GRAPH_ID(a), EXISTS { MATCH ()-[:KNOWS]->(peer) WHERE peer.age > a.age + $margin }',
        '{"cutoff":0,"margin":1}') AS t(id gql.graphid, flag boolean)),
        'a projection preserves outer properties and parameters across scalar WHERE and RETURN';
    ASSERT (SELECT array_agg(flag ORDER BY rank) = ARRAY[false, true] FROM gql.query(g,
        'MATCH p = ()-[e:KNOWS]->()
         RETURN e.rank, EXISTS { p = ()-[f:KNOWS]->() WHERE f.rank >= 2 }')
        AS t(rank jsonb, flag boolean)), 'projection correlates a whole path including parallel edges';
    ASSERT (SELECT NOT shared AND missing FROM gql.query(g,
        'OPTIONAL MATCH p = ()-[:Missing]->(b)
         RETURN EXISTS { (b) }, EXISTS { () WHERE PATH_LENGTH(p) IS NULL }')
        AS t(shared boolean, missing boolean)),
        'a standalone optional fallback cannot rebind its node and its path length is NULL';
    ASSERT (SELECT NOT shared AND missing FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 3
         OPTIONAL MATCH p = (a)-[:KNOWS]->(b) ORDER BY GRAPH_ID(a) LIMIT 1
         MATCH (a)
         RETURN EXISTS { p = ()-[:KNOWS]->() }, EXISTS { () WHERE b.age IS NULL AND PATH_LENGTH(p) IS NULL }')
        AS t(shared boolean, missing boolean)),
        'optional path and element state survive an intervening page and another MATCH';
    ASSERT (SELECT NOT flag FROM gql.query(g,
        'MATCH (a) ORDER BY GRAPH_ID(a) LIMIT 1 RETURN EXISTS { () WHERE a.nested > 1 }')
        AS t(flag boolean)), 'input paging excludes the row with the incomparable outer property';
    ASSERT (SELECT count(*) = 0 FROM gql.query(g,
        'MATCH (a:Missing) RETURN EXISTS { (b) WHERE b.nested > 1 }')
        AS t(flag boolean)), 'an empty input evaluates no projection, even if EXISTS is uncorrelated';
    ASSERT (SELECT flag IS TRUE FROM gql.query(g,
        'RETURN (CASE WHEN TRUE THEN EXISTS { () } ELSE EXISTS { (b) WHERE b.nested > 1 } END) IS TRUE')
        AS t(flag boolean)), 'a skipped CASE branch does not evaluate its EXISTS';
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (a) ORDER BY GRAPH_ID(a) OFFSET 1 LIMIT 1
             RETURN EXISTS { () WHERE a.nested > 1 }') AS t(flag boolean);
        RAISE EXCEPTION 'a surviving row did not evaluate its EXISTS projection';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ASSERT (SELECT array_agg(hits ORDER BY linked) = ARRAY[2, 1]::bigint[] FROM gql.query(g,
        'MATCH (a) RETURN EXISTS { (a)-[:KNOWS]->() } AS linked, COUNT(*) AS hits
         GROUP BY linked ORDER BY linked') AS t(linked boolean, hits bigint)),
        'the projected Boolean is a grouping and ordering key via its alias';
    ASSERT (SELECT hits = 2 FROM gql.query(g,
        'MATCH ()-[e:KNOWS]->() RETURN COUNT(EXISTS { ()-[e:KNOWS]->() })')
        AS t(hits bigint)), 'a supported vertical aggregate can consume projected existence';
END;
$$;
DO $$
DECLARE g constant text := 'query "graph';
DECLARE source text;
BEGIN
    SET LOCAL pg_gql.legacy_return_grouping = off;
    ASSERT (SELECT array_agg(linked ORDER BY id) = ARRAY[true, false, false] AND bool_and(hits = 1)
        FROM gql.query(g,
            'MATCH (a) RETURN GRAPH_ID(a) AS id,
                 MIN(EXISTS { (a)-[:KNOWS]->() }) AS linked,
                 COUNT(DISTINCT EXISTS ((a)-[:KNOWS]->())) AS hits')
            AS t(id gql.graphid, linked boolean, hits bigint)),
        'graph-pattern EXISTS operands are evaluated for each unit-table aggregate';
    ASSERT (SELECT NOT missing AND nested FROM gql.query(g,
        'RETURN MIN(EXISTS { (:Missing) }) AS missing,
                EXISTS { RETURN MIN(EXISTS { (:Missing) }) AS checked } AS nested')
        AS t(missing boolean, nested boolean)),
        'an explicit query may follow a set function and contain its own set function';
    FOR source IN VALUES
        ('RETURN MIN(EXISTS { RETURN TRUE AS hit }) AS m'),
        ('RETURN MIN(CASE WHEN FALSE THEN EXISTS { MATCH () RETURN TRUE AS hit }
                          ELSE TRUE END) AS m LIMIT 0'),
        ('RETURN MIN(EXISTS { SELECT TRUE AS hit }) AS m'),
        ('RETURN MIN(EXISTS { { RETURN TRUE AS hit } }) AS m'),
        ('RETURN MIN(EXISTS { () WHERE EXISTS { RETURN TRUE AS hit } }) AS m')
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(m boolean);
            RAISE EXCEPTION 'a set function accepted a procedure body: %', source;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
        BEGIN
            PERFORM FROM gql.flag(source);
            RAISE EXCEPTION 'the Flagger accepted a procedure body in a set function: %', source;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;
END;
$$;
DO $$
DECLARE g constant text := 'query "graph';
BEGIN
    ASSERT (SELECT unit_row AND NOT skipped AND NOT limited FROM gql.query(g,
        'RETURN EXISTS { RETURN NULL }, EXISTS { RETURN 1 OFFSET 1 }, EXISTS { RETURN 1 LIMIT 0 }')
        AS t(unit_row boolean, skipped boolean, limited boolean)),
        'a nested RETURN is evaluated on unit input and tests rows rather than values';
    ASSERT (SELECT grouped AND NOT ungrouped FROM gql.query(g,
        'RETURN EXISTS { MATCH (:Missing) RETURN COUNT(*) }, EXISTS { MATCH (:Missing) RETURN 1 }')
        AS t(grouped boolean, ungrouped boolean)),
        'an aggregate can produce a row even when the inner MATCH has no witness';
    ASSERT (SELECT duplicates AND NOT deduplicated FROM gql.query(g,
        'RETURN EXISTS { MATCH ()-[:KNOWS]->() RETURN TRUE OFFSET 1 },
                EXISTS { MATCH ()-[:KNOWS]->() RETURN DISTINCT TRUE OFFSET 1 }')
        AS t(duplicates boolean, deduplicated boolean)),
        'terminal OFFSET counts the result after RETURN DISTINCT';
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH (a) WHERE EXISTS { MATCH (a)-[e:KNOWS]->() WHERE e.rank >= $minimum
                                  RETURN e.rank OFFSET $discard_count }
         RETURN GRAPH_ID(a)', '{"minimum":1,"discard_count":1}') AS t(id gql.graphid)),
        'shared node identity constrains the nested result before terminal paging';
    ASSERT (SELECT array_agg(flag ORDER BY id) = ARRAY[true, false, true] FROM gql.query(g,
        'MATCH (a) RETURN GRAPH_ID(a), EXISTS {
            MATCH (b) WHERE b.age > a.age + $margin RETURN a.age + b.age OFFSET $discard_count
         }', '{"margin":0,"discard_count":0}') AS t(id gql.graphid, flag boolean)),
        'correlation can read inherited properties in both the inner condition and projection';
    ASSERT (SELECT array_agg(rank ORDER BY rank) = ARRAY['2'::jsonb] FROM gql.query(g,
        'MATCH p = ()-[e:KNOWS]->()
         WHERE EXISTS { MATCH p = ()-[f:KNOWS]->() WHERE f.rank > 1 RETURN f.rank }
         RETURN e.rank') AS t(rank jsonb)), 'explicit RETURN retains complete shared path identity';
    ASSERT (SELECT paged AND skipped FROM gql.query(g,
        'RETURN EXISTS { MATCH (b) ORDER BY GRAPH_ID(b) LIMIT 1 RETURN 1 / (GRAPH_ID(b) - 2) },
                (CASE WHEN TRUE THEN TRUE ELSE EXISTS { RETURN 1 / 0 } END) IS TRUE')
        AS t(paged boolean, skipped boolean)),
        'only surviving input rows and selected CASE arms are evaluated';
    BEGIN
        PERFORM FROM gql.query(g,
            'RETURN EXISTS { MATCH (b) RETURN 1 / (GRAPH_ID(b) - 2) AS v
                             ORDER BY v LIMIT 0 }') AS t(flag boolean);
        RAISE EXCEPTION 'a terminal page suppressed an error in the inner RETURN table';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (a) WHERE GRAPH_ID(a) = 1 RETURN EXISTS { RETURN 1 / (a.age - 30) }')
            AS t(flag boolean);
        RAISE EXCEPTION 'an inner RETURN without MATCH ignored the inherited record';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN EXISTS (RETURN 1)') AS t(flag boolean);
        RAISE EXCEPTION 'a nested query with RETURN must use braces';
    EXCEPTION WHEN syntax_error THEN NULL;
    END;
END;
$$;
DO $$
DECLARE g constant text := 'query "graph';
BEGIN
    ASSERT (SELECT shorthand AND fallback AND NOT input_empty FROM gql.query(g,
        'RETURN EXISTS (OPTIONAL MATCH (:Missing)),
                EXISTS { OPTIONAL MATCH (:Missing) RETURN 1 },
                EXISTS { OPTIONAL MATCH (:Missing) OFFSET 1 RETURN 1 }')
        AS t(shorthand boolean, fallback boolean, input_empty boolean)),
        'optional matching produces one fallback row before input paging, even in shorthand';
    ASSERT (SELECT array_agg(has_peer ORDER BY id) = ARRAY[true, false, false]
               AND bool_and(has_fallback AND NOT has_rebound AND NOT has_empty_input)
        FROM gql.query(g,
            'MATCH (a) RETURN GRAPH_ID(a) AS id,
                EXISTS { MATCH (a)-[:KNOWS]->(peer) MATCH (peer) } AS has_peer,
                EXISTS (OPTIONAL MATCH (missing:Missing) MATCH (a)) AS has_fallback,
                EXISTS { OPTIONAL MATCH (missing:Missing) MATCH (missing) } AS has_rebound,
                EXISTS (MATCH (:Missing) OPTIONAL MATCH (a)) AS has_empty_input')
        AS t(id gql.graphid, has_peer boolean, has_fallback boolean,
             has_rebound boolean, has_empty_input boolean)),
        'direct blocks use correlated joins and do not rebind optional nulls or revive empty input';
    BEGIN
        PERFORM FROM gql.query(g,
            'RETURN EXISTS { MATCH (a) LIMIT 0 MATCH (b) } AS invalid')
            AS t(flag boolean);
        RAISE EXCEPTION 'a direct EXISTS block accepted paging between its MATCH clauses';
    EXCEPTION WHEN syntax_error THEN NULL;
    END;
    BEGIN
        SET LOCAL pg_gql.legacy_return_grouping = off;
        PERFORM FROM gql.query(g,
            'RETURN EXISTS (MATCH (b) WHERE 1 / (GRAPH_ID(b) - 2) > 0
                            MATCH (:Missing)) AS fails')
            AS t(flag boolean);
        RAISE EXCEPTION 'an empty later MATCH hid an earlier predicate error in a direct EXISTS block';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ASSERT (SELECT bool_and(has_row)
        AND array_agg(has_second ORDER BY id) = ARRAY[true, false, false] FROM gql.query(g,
        'MATCH (a)
         RETURN GRAPH_ID(a),
                EXISTS { OPTIONAL MATCH (a)-[:KNOWS]->(peer) RETURN peer },
                EXISTS { OPTIONAL MATCH (a)-[:KNOWS]->(peer) RETURN peer OFFSET 1 }')
        AS t(id gql.graphid, has_row boolean, has_second boolean)),
        'correlation preserves all real matches and creates one row only for an unmatched input';
    ASSERT (SELECT NOT has_second FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 3 OPTIONAL MATCH (a)-[:KNOWS]->(b)
         RETURN EXISTS { OPTIONAL MATCH (b)-[:KNOWS]->(peer) RETURN peer OFFSET 1 }')
        AS t(has_second boolean)), 'optional matching never rebinds an inherited NULL';
    ASSERT (SELECT duplicates AND NOT deduplicated AND fallback FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         RETURN EXISTS { MATCH (a)-[:KNOWS]->(b) RETURN * OFFSET 1 },
                EXISTS { MATCH (a)-[:KNOWS]->(b) RETURN DISTINCT * OFFSET 1 },
                EXISTS { OPTIONAL MATCH (a)-[:Missing]->(b) RETURN * }')
        AS t(duplicates boolean, deduplicated boolean, fallback boolean)),
        'nested star exposes new bindings and preserves projection multiplicity and fallback';
    ASSERT (SELECT array_agg(hit ORDER BY id) = ARRAY[true, false] FROM gql.query(g, $gql$
        MATCH (a) WHERE GRAPH_ID(a) = 1 OR GRAPH_ID(a) = 3
        RETURN GRAPH_ID(a) AS id, EXISTS { (a)((peer))(part = ()-[:KNOWS]->()) } AS hit
        $gql$) AS t(id gql.graphid, hit boolean)),
        'inner names do not interfere with a mandatory bare pattern sharing the primary node';
    ASSERT (SELECT hit AND fallback AND star_hit FROM gql.query(g, $gql$
        MATCH (a) WHERE GRAPH_ID(a) = 1
        RETURN EXISTS { MATCH (a)((peer))(part = ()-[:KNOWS]->())
                        WHERE GRAPH_ID(peer) = GRAPH_ID(a) AND PATH_LENGTH(part) = 1
                        RETURN part OFFSET 1 } AS hit,
               EXISTS { OPTIONAL MATCH (a:Missing)((peer))((other_peer))
                        RETURN CASE WHEN peer IS NULL AND other_peer IS NULL AND a IS NOT NULL
                                    THEN TRUE ELSE 1 / 0 > 0 END AS checked } AS fallback,
               EXISTS { OPTIONAL MATCH (a:Missing)((peer)) RETURN * } AS star_hit
        $gql$) AS t(hit boolean, fallback boolean, star_hit boolean)),
        'local subpaths and aliases remain in scope, including new aliases on optional fallback';
    ASSERT (SELECT array_agg(hit ORDER BY id) = ARRAY[true, false, false] FROM gql.query(g, $gql$
        MATCH (a)
        RETURN GRAPH_ID(a) AS id, EXISTS { (peer)((a))-[:KNOWS]->() } AS hit
        $gql$) AS t(id gql.graphid, hit boolean)),
        'a shared secondary name constrains a bare pattern with a local primary';
    ASSERT (SELECT array_agg(hit ORDER BY id) = ARRAY[false, false] FROM gql.query(g, $gql$
        MATCH (a)-[:KNOWS]->(b)
        RETURN GRAPH_ID(b) AS id,
               EXISTS { MATCH (peer)((a))((b)) RETURN peer } AS hit
        $gql$) AS t(id gql.graphid, hit boolean)),
        'co-located shared names must all agree on the candidate identity';
    ASSERT (SELECT bool_and(hit) AND count(*) = 3 FROM gql.query(g, $gql$
        MATCH (a)((b))
        RETURN EXISTS { MATCH (peer)((a))((b)) RETURN peer } AS hit
        $gql$) AS t(hit boolean)),
        'distinct inherited names may agree on one node identity';
    ASSERT (SELECT matched AND fallback AND star_hit FROM gql.query(g, $gql$
        MATCH (a) WHERE GRAPH_ID(a) = 1
        RETURN EXISTS { MATCH (peer)((a))-[:KNOWS]->()
                        WHERE GRAPH_ID(peer) = GRAPH_ID(a) RETURN peer OFFSET 1 } AS matched,
               EXISTS { OPTIONAL MATCH (peer:Missing)((a))((local_peer))
                        RETURN CASE WHEN peer IS NULL AND local_peer IS NULL AND a IS NOT NULL
                                    THEN TRUE ELSE 1 / 0 > 0 END AS checked } AS fallback,
               EXISTS { MATCH (peer)((a)) RETURN * } AS star_hit
        $gql$) AS t(matched boolean, fallback boolean, star_hit boolean)),
        'shared aliases qualify locally, and optional fallback null-extends only new names';
    ASSERT (SELECT NOT hit AND fallback FROM gql.query(g, $gql$
        OPTIONAL MATCH (a:Missing)
        RETURN EXISTS { (peer)((a)) } AS hit,
               EXISTS { OPTIONAL MATCH (peer)((a))
                        RETURN CASE WHEN peer IS NULL AND a IS NULL
                                    THEN TRUE ELSE 1 / 0 > 0 END AS checked } AS fallback
        $gql$) AS t(hit boolean, fallback boolean)),
        'an inherited NULL secondary alias cannot be rebound';
    BEGIN
        PERFORM FROM gql.query(g, $gql$
            MATCH (a)-[:KNOWS]->(b)
            RETURN EXISTS { MATCH (a)((b)) RETURN * }
            $gql$) AS t(hit boolean);
        RAISE EXCEPTION 'nested RETURN star included an inherited secondary alias';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, $gql$
            MATCH ()-[a:KNOWS]->()
            RETURN EXISTS { MATCH (peer)((a)) RETURN peer }
            $gql$) AS t(hit boolean);
        RAISE EXCEPTION 'a shared node alias accepted an inherited edge';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ASSERT (SELECT bool_and(still_distinct) FROM gql.query(g,
        'MATCH p = ()-[:KNOWS]->()
         RETURN EXISTS { MATCH REPEATABLE ELEMENTS p = ()-[:KNOWS]->(), q = ()-[:KNOWS]->()
                         RETURN DISTINCT * OFFSET 1 }')
        AS t(still_distinct boolean)),
        'nested star can expose a newly declared full path';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (a) RETURN EXISTS { MATCH (a) RETURN * }') AS t(flag boolean);
        RAISE EXCEPTION 'nested RETURN star included an inherited element in its expansion';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH p = ()-[:KNOWS]->() RETURN EXISTS { OPTIONAL MATCH p = (:Missing) RETURN * }')
            AS t(flag boolean);
        RAISE EXCEPTION 'nested RETURN star included an inherited path in its expansion';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (a) WHERE GRAPH_ID(a) = 2
             RETURN EXISTS { OPTIONAL MATCH (a)-[:KNOWS]->(peer) RETURN 1 / (a.age - 40) }')
            AS t(flag boolean);
        RAISE EXCEPTION 'optional fallback lost the inherited shared element';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH p = ()-[:KNOWS]->()
             RETURN EXISTS { OPTIONAL MATCH p = (:Missing) RETURN 1 / (PATH_LENGTH(p) - 1) }')
            AS t(flag boolean);
        RAISE EXCEPTION 'optional fallback lost the inherited shared path';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'RETURN EXISTS { OPTIONAL MATCH p = (:Missing)-[e]->()
                 RETURN 1 / (CASE WHEN PATH_LENGTH(p) IS NULL AND (e IS LABELED %) IS UNKNOWN
                                 THEN 0 ELSE 1 END) }') AS t(flag boolean);
        RAISE EXCEPTION 'new optional path and edge bindings are not NULL on fallback';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'RETURN EXISTS { OPTIONAL MATCH (b) WHERE b.nested > 1 }') AS t(flag boolean);
        RAISE EXCEPTION 'optional shorthand skipped an error in the inner match';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'RETURN EXISTS { (n) WHERE COALESCE(n.nested, n.age) > 0 } AS hit') AS t(hit boolean);
        RAISE EXCEPTION 'a successful witness hid an incomparable value in EXISTS shorthand';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (a) WHERE GRAPH_ID(a) = 1
             RETURN EXISTS (MATCH (a)-[e:KNOWS WHERE e.rank / (2 - e.rank) > 0]->()) AS hit')
            AS t(hit boolean);
        RAISE EXCEPTION 'a successful witness hid a later inline predicate error';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
END;
$$;
DO $$
DECLARE g constant text := 'query "graph';
BEGIN
    ASSERT (SELECT duplicates AND NOT deduplicated FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         RETURN EXISTS { MATCH (a)-[:KNOWS]->(b) MATCH (b)-[:BACK]->(a) RETURN * OFFSET 1 },
                EXISTS { MATCH (a)-[:KNOWS]->(b) MATCH (b)-[:BACK]->(a) RETURN DISTINCT * OFFSET 1 }')
        AS t(duplicates boolean, deduplicated boolean)),
        'nested MATCH clauses correlate the same inherited node independently and preserve multiplicity';
    ASSERT (SELECT not_rebound AND retained FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 2
         RETURN NOT EXISTS { OPTIONAL MATCH (a)-[:KNOWS]->(b) MATCH (b) RETURN b },
                EXISTS { OPTIONAL MATCH (a)-[:KNOWS]->(b)
                         MATCH (a)-[:BACK]->(c) WHERE GRAPH_ID(b) IS NULL AND c.age < a.age RETURN c }')
        AS t(not_rebound boolean, retained boolean)),
        'a later MATCH cannot rebind a NULL local variable but can match a preserved inherited node';
    ASSERT (SELECT paged AND NOT displaced FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         RETURN EXISTS { MATCH (b) WHERE a.age = 30 ORDER BY b.age + a.age DESC LIMIT 1
                         MATCH (a)-[:KNOWS]->(b) WHERE 1 / (b.age - 30) > 0 RETURN b },
                EXISTS { MATCH (b) ORDER BY b.age + a.age LIMIT 1
                         MATCH (a)-[:KNOWS]->(b) WHERE 1 / (b.age - 30) > 0 RETURN b }')
        AS t(paged boolean, displaced boolean)),
        'an inner page reads the inherited record before a later clause declares the same name';
    ASSERT (SELECT array_agg(flag ORDER BY rank) = ARRAY[false, true] FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 1 OPTIONAL MATCH p = (a)-[e:KNOWS]->()
         RETURN e.rank, EXISTS { MATCH (b) WHERE PATH_LENGTH(p) = 1 LIMIT 1
            OPTIONAL MATCH p = ()-[f:KNOWS]->() WHERE f.rank > 1 AND PATH_LENGTH(p) = 1
            MATCH (b) WHERE GRAPH_ID(f) IS NOT NULL AND PATH_LENGTH(p) = 1 RETURN b }')
        AS t(rank jsonb, flag boolean)),
        'local and inherited optional paths use distinct presence flags and match by full identity';
    BEGIN
        PERFORM FROM gql.query(g,
            'RETURN EXISTS { MATCH (a) WHERE b.age = a.age MATCH (b) RETURN b }') AS t(flag boolean);
        RAISE EXCEPTION 'an earlier inner MATCH saw a local variable before its declaration';
    EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
    END;
    ASSERT (SELECT present FROM gql.query(g,
        'RETURN EXISTS { MATCH (a) MATCH (b) } AS present') AS t(present boolean)),
        'direct blocks without predicates still evaluate every match clause';
END;
$$;
DO $$
DECLARE g constant text := 'query "graph';
BEGIN
    ASSERT (SELECT unit_row AND NOT fallback AND grouped AND duplicate_rows FROM gql.query(g,
        'RETURN EXISTS { LIMIT 1 RETURN NULL },
                EXISTS { OFFSET $discard_count OPTIONAL MATCH (b:Missing) RETURN * },
                EXISTS { LIMIT 0 MATCH (b) WHERE 1 / 0 = 0
                         OPTIONAL MATCH (b) RETURN COUNT(*) },
                EXISTS { LIMIT 1 MATCH ()-[:KNOWS]->() RETURN TRUE OFFSET 1 }',
        '{"discard_count":1}') AS t(unit_row boolean, fallback boolean, grouped boolean, duplicate_rows boolean)),
        'initial paging acts on the unit input, not the matches or the grouped result';
    ASSERT (SELECT has_match AND NOT skipped FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         RETURN EXISTS { ORDER BY a.age + $margin MATCH (a) RETURN GRAPH_ID(a) },
                EXISTS { ORDER BY 1 / (a.age - 30) LIMIT 0 RETURN 1 / 0 }',
        '{"margin":1}') AS t(has_match boolean, skipped boolean)),
        'a leading sort uses inherited bindings and does not evaluate eliminated rows';
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (a) WHERE GRAPH_ID(a) = 1
             RETURN EXISTS { ORDER BY 1 / (a.age - 30) OFFSET 1
                             MATCH (:Missing) RETURN TRUE }')
            AS t(flag boolean);
        RAISE EXCEPTION 'a leading inner OFFSET hid an error in its inherited sort key';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'RETURN EXISTS { ORDER BY PATH_LENGTH(p) LIMIT 0 MATCH p = ()->() RETURN p }')
            AS t(flag boolean);
        RAISE EXCEPTION 'a leading inner sort saw a path before its declaration';
    EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
    END;
END;
$$;
DO $$
DECLARE g constant text := 'query "graph';
BEGIN
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH (a)
         WHERE EXISTS { MATCH (b)
           WHERE EXISTS { MATCH (a)-[e:KNOWS]->(b)
                          WHERE e.rank > $minimum AND b.age > a.age RETURN e }
           RETURN b }
         RETURN GRAPH_ID(a)', '{"minimum":1}') AS t(id gql.graphid)),
        'a deeper predicate inherits names from both surrounding queries and binds root parameters';
    ASSERT (SELECT surviving AND NOT truncated FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         RETURN EXISTS { MATCH (b) ORDER BY GRAPH_ID(b) LIMIT 2
                         RETURN DISTINCT EXISTS { (a)-[:KNOWS]->(b) } OFFSET 1 },
                EXISTS { MATCH (b) ORDER BY GRAPH_ID(b) LIMIT 1
                         RETURN DISTINCT EXISTS { (a)-[:KNOWS]->(b) } OFFSET 1 }')
        AS t(surviving boolean, truncated boolean)),
        'a nested projection computes deeper EXISTS only after its own input page';
    ASSERT (SELECT array_agg(flag ORDER BY id) = ARRAY[true, false] FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 1 OR GRAPH_ID(a) = 2 OPTIONAL MATCH p = (a)-[:KNOWS]->()
         RETURN DISTINCT GRAPH_ID(a), EXISTS {
           MATCH (b) WHERE GRAPH_ID(b) = 3 OPTIONAL MATCH q = (b)-[:BACK]->()
           MATCH (b) WHERE EXISTS {
             MATCH (c) WHERE GRAPH_ID(c) = 2
             OPTIONAL MATCH r = (c)-[:BACK]->()
             MATCH (c) WHERE PATH_LENGTH(p) = 1 AND q IS NULL
                       AND PATH_LENGTH(r) = 1 AND EXISTS { p = ()-[:KNOWS]->() }
             RETURN c
           } RETURN b
         }') AS t(id gql.graphid, flag boolean)),
        'optional path flags from multiple levels coexist, and missing inherited paths stay NULL';
    ASSERT (SELECT bool_and(has_row) FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 2
         RETURN EXISTS { OPTIONAL MATCH (a)-[:KNOWS]->(b)
           MATCH (a) WHERE EXISTS { MATCH (a)-[:BACK]->(c)
                              WHERE b IS NULL AND c.age < a.age RETURN c }
           RETURN b }') AS t(has_row boolean)),
        'a later declaration cannot hide the retained inherited value from a child predicate';
    ASSERT (SELECT skipped FROM gql.query(g,
        'RETURN EXISTS { RETURN CASE WHEN TRUE THEN TRUE
                  ELSE EXISTS { MATCH (c) WHERE 1 / 0 = 0 RETURN c } END }')
        AS t(skipped boolean)),
        'a deeper EXISTS in an unselected CASE arm is not evaluated';
    BEGIN
        PERFORM FROM gql.query(g,
            'RETURN EXISTS { MATCH (a) WHERE EXISTS { MATCH (b) WHERE c.age > b.age RETURN b }
                             MATCH (c) RETURN c }') AS t(flag boolean);
        RAISE EXCEPTION 'a deeper inner MATCH saw a name declared in a later outer clause';
    EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'RETURN ' || repeat('EXISTS { RETURN ', 33) || 'TRUE' || repeat(' }', 33))
            AS t(flag boolean);
        RAISE EXCEPTION 'EXISTS accepted nesting beyond its resource bound';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
END;
$$;
DO $$
DECLARE g constant text := 'query "graph';
BEGIN
    ASSERT (SELECT hits = 3 FROM gql.query(g,
        'MATCH (n) WHERE n IS NOT NULL AND n.absent IS NULL RETURN COUNT(*)') AS t(hits bigint)),
        'an element is not null just because its properties are absent';
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH (a) OPTIONAL MATCH p = (a)-[e:KNOWS]->(b)
         MATCH (a) WHERE a IS NOT NULL AND b IS NOT NULL AND e IS NOT NULL AND p IS NOT NULL
         RETURN DISTINCT GRAPH_ID(a)') AS t(id gql.graphid)),
        'a later clause null-tests element and path bindings without rebinding them';
    ASSERT (SELECT missing AND NOT present AND answer = '7'::jsonb FROM gql.query(g,
        'OPTIONAL MATCH p = (a)-[e:Missing]->(b)
         RETURN (a IS NULL) AND (e IS NULL) AND (p IS NULL), b IS NOT NULL,
                CASE WHEN p IS NULL THEN 7 ELSE 1 / 0 END')
        AS t(missing boolean, present boolean, answer jsonb)),
        'NULL tests produce Boolean values and do not hydrate optional elements or paths';
    ASSERT (SELECT has_path FROM gql.query(g,
        'MATCH p = (a) WHERE GRAPH_ID(a) = 1 RETURN p IS NOT NULL') AS t(has_path boolean)),
        'a zero-length path is not a NULL path';
END;
$$;
DO $$
DECLARE g constant text := 'query "graph';
BEGIN
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH (a WHERE EXISTS { (a)-[:KNOWS]->() } AND NOT EXISTS { (a)-[:BACK]->() })
         RETURN GRAPH_ID(a)') AS t(id gql.graphid)),
        'a node inline condition uses the local candidate and composes with Boolean operators';
    ASSERT (SELECT rank = '2'::jsonb FROM gql.query(g,
        'MATCH ()-[e:KNOWS WHERE EXISTS { ()-[e]->() WHERE e.rank = $rank }]->()
         RETURN e.rank', '{"rank":2}') AS t(rank jsonb)),
        'inline EXISTS correlates by the exact edge ID, not just its endpoints';
    ASSERT (SELECT missing FROM gql.query(g,
        'OPTIONAL MATCH (a WHERE EXISTS { (a)-[:Missing]->() })
         WHERE EXISTS { RETURN 1 / 0 } RETURN a IS NULL') AS t(missing boolean)),
        'an inline rejection prevents clause WHERE evaluation and triggers NULL extension';
    ASSERT (SELECT array_agg(flag ORDER BY id) = ARRAY[true, false, false] FROM gql.query(g,
        'MATCH (a) OPTIONAL MATCH p = (a)-[e:KNOWS WHERE EXISTS { ()-[e]->() WHERE e.rank = 1 }]->(b)
         RETURN GRAPH_ID(a), p IS NOT NULL') AS t(id gql.graphid, flag boolean)),
        'an inline condition filters the optional clause before producing a fallback per incoming row';
    ASSERT (SELECT hits = 0 FROM gql.query(g,
        'MATCH (a) ORDER BY GRAPH_ID(a) OFFSET 3
         OPTIONAL MATCH (a WHERE EXISTS { RETURN 1 / 0 })-[:KNOWS]->()
         RETURN COUNT(*)') AS t(hits bigint)),
        'a later optional inline EXISTS is not evaluated after an empty input page';
    ASSERT (SELECT t.found AND NOT missing FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         RETURN EXISTS { MATCH (a WHERE EXISTS { (a)-[:KNOWS]->() }) RETURN a },
                EXISTS { MATCH (a WHERE EXISTS { (a)-[:BACK]->() }) RETURN a }')
         AS t(found boolean, missing boolean)),
        'deeper inline EXISTS sees local candidates before joining inherited identities';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH (n WHERE n.age > 35 AND (n.truth OR n.absent) IS TRUE) RETURN GRAPH_ID(n)')
        AS t(id gql.graphid)),
        'inline scalar ordering and truth tests qualify fixed node candidates';
    ASSERT (SELECT rank = '2'::jsonb FROM gql.query(g,
        'MATCH ()-[e:KNOWS WHERE (e.rank + 1) = $minimum AND
          (CASE WHEN e.rank > 0 THEN EXISTS { ()-[e]->() WHERE e.rank = 2 }
                ELSE EXISTS { RETURN 1 / 0 } END) IS TRUE]->()
         RETURN e.rank', '{"minimum":3}') AS t(rank jsonb)),
        'an inline CASE uses only its selected branch and passes edge identity into EXISTS';
    ASSERT (SELECT array_agg(flag ORDER BY id) = ARRAY[true, false, false] FROM gql.query(g,
        'MATCH (a) OPTIONAL MATCH p = (a)-[e:KNOWS WHERE COALESCE(e.rank, 0) > 1]->(b)
         WHERE (b.age + 1) > 40 RETURN GRAPH_ID(a), p IS NOT NULL')
        AS t(id gql.graphid, flag boolean)),
        'inline and clause scalar conditions both run before optional NULL extension';
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (a WHERE EXISTS { MATCH (b) WHERE c.age > b.age RETURN b })
             MATCH (c) RETURN a') AS t(a gql.node_value);
        RAISE EXCEPTION 'inline EXISTS saw a variable declared only in a later clause';
    EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (a WHERE a.age + b.age > 60) MATCH (b) RETURN a')
            AS t(a gql.node_value);
        RAISE EXCEPTION 'an inline scalar expression saw a variable declared only in a later clause';
    EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH ()-[e WHERE EXISTS { RETURN TRUE }]->{1,2}() RETURN COUNT(*)') AS t(hits bigint);
        RAISE EXCEPTION 'quantified edge accepted an unsupported inline EXISTS';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (a WHERE a.age + 1 > 0) SET a.active = TRUE RETURN a.active') AS t(active jsonb);
        RAISE EXCEPTION 'a write accepted an unsupported compound inline condition';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
END;
$$;
DO $$
DECLARE g constant text := 'query "graph';
BEGIN
    ASSERT (SELECT (b).id = '2' FROM gql.query(g,
        'MATCH ({name: $person})-[:KNOWS {rank: 1 + 1}]->(b {age: 40, truth: true})
         RETURN *', '{"person":"Ada"}') AS t(b gql.node_value)),
        'anonymous property maps qualify each element without adding output columns';
    ASSERT (SELECT rank = '2'::jsonb FROM gql.query(g,
        'MATCH (a {name: ''Ada''})
         MATCH (a)-[e:KNOWS {rank: a.age / 15}]->(b {name: b.name})
         RETURN e.rank') AS t(rank jsonb)),
        'a map value can use scalar expressions and earlier bindings';
    ASSERT (SELECT missing AND NOT nested FROM gql.query(g,
        'MATCH (a {name: ''Ada''})
         OPTIONAL MATCH (a)-[e:KNOWS {rank: NULL}]->(b)
         WHERE EXISTS { RETURN 1 / 0 }
         RETURN e IS NULL, EXISTS { (a {age: a.absent}) }')
        AS t(missing boolean, nested boolean)),
        'NULL equality does not match; the rejected map precedes clause WHERE and permits optional fallback';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (a {age: b.age}) MATCH (b) RETURN a')
            AS t(a gql.node_value);
        RAISE EXCEPTION 'a property map saw a variable declared only in a later clause';
    EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (a {}) RETURN a') AS t(a gql.node_value);
        RAISE EXCEPTION 'an empty MATCH property map was accepted';
    EXCEPTION WHEN syntax_error THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH ({age: ''30''}) RETURN COUNT(*)') AS t(hits bigint);
        RAISE EXCEPTION 'a staged property map compared a number with a string';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
END;
$$;
DO $$
DECLARE g constant text := 'query "graph';
BEGIN
    ASSERT (SELECT prefix AND lexical AND supplementary AND unnormalized AND absent IS NULL
        FROM gql.query(g,
            $gql$RETURN 'a' < 'a ', 'z' > 'aa', '\uE000' <= '\U010000',
                        '\u00E9' >= 'e\u0301', NULL < 3$gql$)
        AS t(prefix boolean, lexical boolean, supplementary boolean, unnormalized boolean, absent boolean)),
        'ordered strings use scalar order, without space padding or implicit normalization';
    ASSERT (SELECT unpadded AND unnormalized AND missing IS NULL AND objects_equal
        FROM gql.query(g,
            $gql$RETURN 'a' <> 'a ', '\u00E9' <> 'e\u0301', $null_value = 'a', $obj1 = $obj2$gql$,
            '{"null_value":null,"obj1":{"x":1,"y":2},"obj2":{"y":2,"x":1}}')
        AS t(unpadded boolean, unnormalized boolean, missing boolean, objects_equal boolean)),
        'staged equalities retain SQL unknown on null, unpadded text, and JSON object equality';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        $gql$MATCH (n) WHERE CAST(n.name AS STRING) > 'Ada' AND CAST(n.name AS STRING) <= $cap
             RETURN GRAPH_ID(n)$gql$, '{"cap":"Bob"}') AS t(id gql.graphid)),
        'a typed text predicate can order a parameter against a property';
    ASSERT (SELECT matches = 2 FROM gql.query(g,
        $gql$MATCH (a)-[]->(b) WHERE (a.name || '') < (b.name || '')
             RETURN COUNT(*)$gql$) AS t(matches bigint)),
        'compound text comparison preserves multiplicity across both bindings';
    ASSERT (SELECT id = '3' FROM gql.query(g,
        $gql$MATCH (n) WHERE (n.name || '') > $name RETURN GRAPH_ID(n)$gql$, '{"name":"Bob"}')
        AS t(id gql.graphid)), 'compound comparisons use the runtime types of parameters';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH (n) WHERE n.age > $cutoff AND n.name <= $cap RETURN GRAPH_ID(n)',
        '{"cutoff":30,"cap":"Bob"}') AS t(id gql.graphid)),
        'a fixed WHERE can order uncast numeric and string properties against parameters';
    ASSERT (SELECT hits = 2 FROM gql.query(g,
        'MATCH (a)-[:KNOWS]->(b) WHERE a.age < b.age AND b.truth > FALSE RETURN COUNT(*)')
        AS t(hits bigint)), 'uncast comparisons can use both bindings or compare Booleans';
    ASSERT (SELECT hits = 2 FROM gql.query(g,
        'MATCH (a)-[e:KNOWS WHERE e.rank <> $rank]->(b)
         WHERE a.age <> b.age RETURN COUNT(*)', '{"rank":0}') AS t(hits bigint)),
        'direct inequalities compare visible values in inline and clause predicates';
    ASSERT (SELECT hits = 3 FROM gql.query(g,
        'MATCH (a), (b) WHERE a = b RETURN COUNT(*) AS hits') AS t(hits bigint)),
        'node equality uses identity across independently bound variables';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (n) WHERE n = NULL RETURN n') AS t(n gql.node_value)),
        'a node compared with a null literal does not qualify';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n) WHERE n = (UNKNOWN) RETURN n') AS t(n gql.node_value);
        RAISE EXCEPTION 'a Boolean UNKNOWN was treated as an untyped NULL in a reference comparison';
    EXCEPTION WHEN feature_not_supported THEN
        NULL;
    END;
    ASSERT (SELECT count(*) = 3 FROM gql.query(g,
        'MATCH (n) WHERE (TRUE = UNKNOWN) IS UNKNOWN RETURN GRAPH_ID(n)') AS t(id gql.graphid)),
        'a comparison of Boolean values retains the null value of UNKNOWN';
    ASSERT (SELECT count(*) = 3 FROM gql.query(g, $gql$
        MATCH (n WHERE (n <> NULL) IS UNKNOWN)
        WHERE (n <= (NULL)) IS UNKNOWN AND (NULL < n) IS UNKNOWN RETURN n
        $gql$) AS t(n gql.node_value)),
        'inline and clause predicates return unknown for reference comparisons on either side of NULL';
    ASSERT (SELECT count(*) = 3 AND bool_and(t.missing) FROM gql.query(g, $gql$
        MATCH (a) OPTIONAL MATCH (a)-[e:KNOWS WHERE e = NULL]->()
        RETURN e IS NULL AS missing
        $gql$) AS t(missing boolean)),
        'an unknown inline edge comparison permits optional fallback';
    ASSERT (SELECT count(*) = 3 AND bool_and(missing) FROM gql.query(g,
        'MATCH (n) WHERE (n = NULLIF(NULL, 1)) IS UNKNOWN
         RETURN (NULLIF(NULL, FALSE) < n) IS UNKNOWN')
         AS t(missing boolean)),
        'a scalar NULLIF comparand does not determine the type of its null result';
    ASSERT (SELECT count(*) = 3 AND bool_and(missing) FROM gql.query(g,
        'MATCH (n) WHERE (n = NULLIF(NULL, n.age)) IS UNKNOWN
         RETURN (NULLIF(NULL, n.name) = n) IS UNKNOWN')
         AS t(missing boolean)),
        'a JSONB property comparand does not determine the type of a null NULLIF result';
    ASSERT (SELECT count(*) = 3 AND bool_and(ordered) FROM gql.query(g, $gql$
        MATCH (a), (b) WHERE a < b RETURN b > a AND a <= b AND NOT (a >= b) AS ordered
        $gql$) AS t(ordered boolean)), 'predicate and scalar ordering agree on the node identity order';
    ASSERT (SELECT count(*) = 3 AND bool_and(ordered = '1'::jsonb) FROM gql.query(g, $gql$
        MATCH (a), (b) WHERE CASE a WHEN < b THEN TRUE ELSE FALSE END
        RETURN CASE b WHEN a, < a THEN 1 / 0 WHEN > a THEN 1 END AS ordered
        $gql$) AS t(ordered jsonb)), 'simple CASE compares reference identity and skips unused results';
    ASSERT (SELECT hits = 2 FROM gql.query(g, $gql$
        MATCH (a)-[e:KNOWS WHERE e = e]->(b), (a)-[f:KNOWS]->(b)
        WHERE e <> f RETURN COUNT(*) AS hits
        $gql$) AS t(hits bigint)), 'distinct parallel edges have different referents';
    ASSERT (SELECT count(*) = 4 AND bool_and(equal_ref) FROM gql.query(g, $gql$
        MATCH (a)-[e:KNOWS]->(b), (a)-[f:KNOWS]->(b)
        RETURN CASE e WHEN f THEN TRUE ELSE FALSE END = (e = f) AS equal_ref
        $gql$) AS t(equal_ref boolean)), 'simple and searched CASE agree for parallel edge references';
    ASSERT (SELECT count(*) = 2 AND bool_and(compared = 'true'::jsonb) FROM gql.query(g, $gql$
        MATCH (a)-[:KNOWS]->(b)
        OPTIONAL MATCH (b)-[:Missing]->(c)
        RETURN CASE WHEN a <> b THEN (b = c) IS UNKNOWN ELSE FALSE END AS compared
        $gql$) AS t(compared jsonb)), 'nested scalar equality retains NULL from an optional miss';
    ASSERT (SELECT count(*) = 2 AND bool_and(result = '1'::jsonb) FROM gql.query(g, $gql$
        MATCH (a)-[:KNOWS]->(b)
        OPTIONAL MATCH (b)-[:Missing]->(c)
        RETURN CASE c WHEN a, NULL THEN 0 WHEN IS NULL THEN 1 ELSE 2 END AS result
        $gql$) AS t(result jsonb)), 'only the simple CASE null predicate matches an unbound reference';
    ASSERT (SELECT count(*) = 2 AND bool_and(result = '7'::jsonb AND hit)
        FROM gql.query(g, $gql$
            MATCH (a)-[e:KNOWS]->(b)
            WHERE CASE NULLIF(NULL, a.age) WHEN < b THEN FALSE ELSE TRUE END
            RETURN CASE NULL WHEN a, e, 1 THEN 1 / 0 WHEN IS NULL THEN 7 END AS result,
                   EXISTS { RETURN CASE NULL WHEN a THEN 1 ELSE 2 END AS witness } AS hit
        $gql$) AS t(result jsonb, hit boolean)),
        'null-typed CASE selectors compare independently with nodes, edges and scalars';
    ASSERT (SELECT count(*) = 2 AND bool_and(same_ref AND missing_ref AND unknown_ref) FROM gql.query(g, $gql$
        MATCH (a)-[:KNOWS]->(b)
        OPTIONAL MATCH (b)-[:Missing]->(c)
        WHERE COALESCE(c, NULLIF(a, b)) = a AND NULLIF(a, b) IS NOT NULL
        RETURN COALESCE(c, a) = (CASE WHEN a <> b THEN a ELSE b END) AS same_ref,
               (CASE WHEN TRUE THEN c WHEN 1 / 0 = 0 THEN a ELSE b END) IS NULL AS missing_ref,
               (NULLIF(COALESCE(c, b), b) = b) IS UNKNOWN AS unknown_ref
        $gql$) AS t(same_ref boolean, missing_ref boolean, unknown_ref boolean)),
        'element conditionals use identity and preserve optional NULLs and lazy arms';
    SET LOCAL pg_gql.legacy_return_grouping = off;
    ASSERT (SELECT count(*) = 2 AND bool_and(compared AND matched AND (chosen).id = node_id AND missing IS NULL)
        FROM gql.query(g, $gql$
            MATCH (n)-[e:KNOWS]->()
            WHERE (NULLIF(NULL, $input) = n) IS UNKNOWN
            RETURN (n = NULLIF(NULL, e)) IS UNKNOWN AS compared,
                   (CASE n WHEN NULLIF(NULL, e) THEN FALSE ELSE TRUE END) IS TRUE AS matched,
                   NULLIF(n, NULLIF(NULL, e)) AS chosen, NULLIF(NULL, e) AS missing,
                   GRAPH_ID(n) AS node_id
        $gql$, '{"input":"not a reference"}')
        AS t(compared boolean, matched boolean, chosen gql.node_value, missing jsonb, node_id gql.graphid)),
        'a null-typed NULLIF does not take its result type from an edge or scalar comparand';
    BEGIN
        PERFORM FROM gql.query(g, $gql$
            MATCH (n)-[e:KNOWS]->()
            RETURN COALESCE(NULLIF(NULL, CASE WHEN 1 / 0 = 0 THEN e END), n) AS picked LIMIT 0
        $gql$) AS t(picked gql.node_value);
        RAISE EXCEPTION 'a null-typed NULLIF suppressed evaluation of its edge comparand';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, $gql$
            MATCH (n)
            RETURN CASE NULLIF(CASE WHEN 1 / 0 = 0 THEN (NULL) END, n.age)
                        WHEN n THEN 1 ELSE 2 END AS result LIMIT 0
        $gql$) AS t(result jsonb);
        RAISE EXCEPTION 'a computed null CASE selector hid division by zero';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ASSERT (SELECT (chosen).id = '1' AND (chosen).properties->>'name' = 'Ada'
                       AND missing IS NOT DISTINCT FROM NULL
            FROM gql.query(g, $gql$
                MATCH (a WHERE GRAPH_ID(a) = 1) OPTIONAL MATCH (b:Missing)
                RETURN COALESCE(b, a) AS chosen, NULLIF(a, COALESCE(b, a)) AS missing
            $gql$) AS t(chosen gql.node_value, missing gql.node_value)),
        'legacy conditional snapshots retain payloads and genuine SQL nulls';
    ASSERT (SELECT (chosen).id = '1' AND missing IS NOT DISTINCT FROM NULL
            FROM gql.query(g, $gql$
                MATCH (n WHERE GRAPH_ID(n) = 1)
                RETURN COALESCE(NULLIF(NULL, 1), n),
                       CASE WHEN TRUE THEN NULLIF(NULL, 'abc') ELSE n END
            $gql$) AS t(chosen gql.node_value, missing gql.node_value)),
        'computed NULL arms can be combined with a reference image without typing their comparands as references';
    BEGIN
        PERFORM FROM gql.query(g, $gql$
            MATCH (n WHERE GRAPH_ID(n) = 1)
            RETURN COALESCE(NULLIF(CASE WHEN 1 / 0 > 0 THEN (NULL) END, 1), n) LIMIT 0
        $gql$) AS t(chosen gql.node_value);
        RAISE EXCEPTION 'a computed NULLIF used as a reference did not report division by zero';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    ASSERT (SELECT name = '"Ada"'::jsonb AND missing IS NULL
            FROM gql.query(g, $gql$
                MATCH (a WHERE GRAPH_ID(a) = 1) OPTIONAL MATCH (b:Missing)
                WHERE (a).name = 'Ada'
                RETURN COALESCE(b, a).name AS name, NULLIF(a, a).name AS missing
            $gql$) AS t(name jsonb, missing jsonb)),
        'legacy conditional property sources preserve JSONB and the null reference';
    ASSERT (SELECT (chosen).id = expected.id
            FROM gql.query(g, $gql$
                MATCH (a)-[e:KNOWS]->(b), (a)-[f:KNOWS]->(b)
                RETURN DISTINCT COALESCE(NULLIF(e, f), f) AS chosen ORDER BY chosen DESC LIMIT 1
            $gql$) AS t(chosen gql.edge_value),
            gql.query(g, 'MATCH ()-[e:KNOWS]->() RETURN GRAPH_ID(e) AS id ORDER BY id DESC LIMIT 1')
                AS expected(id gql.graphid)),
        'legacy conditional edge images are deduplicated and sorted by referent';
    SET LOCAL pg_gql.legacy_return_grouping = on;
    ASSERT (SELECT hits = 1 FROM gql.query(g, $gql$
        MATCH (a) WHERE GRAPH_ID(a) = 1 AND EXISTS { (b) WHERE b = a }
        RETURN COUNT(*) AS hits
        $gql$) AS t(hits bigint)), 'element equality can compare a local and an inherited binding';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n) RETURN CASE n WHEN n, 1 THEN TRUE END AS result')
            AS t(result jsonb);
        RAISE EXCEPTION 'a simple CASE silently compared an element reference to an integer';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    ASSERT (SELECT a = '1' AND b IS NULL FROM gql.query(g,
        'MATCH (a WHERE a.name = ''Ada'')
         OPTIONAL MATCH (a)-[:KNOWS]->(b) WHERE b.missing <> $`value`
         RETURN GRAPH_ID(a), GRAPH_ID(b)', '{"value":1}') AS t(a gql.graphid, b gql.graphid)),
        'unknown inequality does not prevent optional fallback';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n) WHERE n.age = $`value` RETURN COUNT(*)',
            '{"value":"30"}') AS t(hits bigint);
        RAISE EXCEPTION 'a direct property equality silently compared different scalar types';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (a WHERE a.name <> a.age) RETURN COUNT(*)') AS t(hits bigint);
        RAISE EXCEPTION 'an inline property inequality silently compared different scalar types';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH (n) WHERE CAST(n.truth AS BOOLEAN) >= TRUE RETURN GRAPH_ID(n)')
        AS t(id gql.graphid)), 'an explicit Boolean cast also allows ordering';
    ASSERT (SELECT hits = 3 FROM gql.query(g,
        'MATCH (n) WHERE FALSE < TRUE AND NULL IS NULL RETURN COUNT(*)') AS t(hits bigint)),
        'reserved Boolean and null literals remain values on the left of a comparison or test';
    ASSERT (SELECT yes AND NOT no AND NOT negated AND NOT unknown_result
        FROM gql.query(g, 'RETURN FALSE < TRUE IS TRUE, TRUE IS NOT TRUE,
                                  NOT UNKNOWN IS UNKNOWN, UNKNOWN IS FALSE')
        AS t(yes boolean, no boolean, negated boolean, unknown_result boolean)),
        'truth tests bind more tightly than NOT and are never null';
    ASSERT (SELECT id = '2' AND flag = 'true'::jsonb AND missing IS NULL FROM gql.query(g,
        'MATCH (n) ORDER BY n.truth IS TRUE DESC LIMIT 1 RETURN GRAPH_ID(n), TRUE, NULL')
        AS t(id gql.graphid, flag jsonb, missing jsonb)),
        'truth tests can sort qualifying rows and reserved literals can be returned from a match';
    ASSERT (SELECT a = '1' AND b IS NULL FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 1 OPTIONAL MATCH (n)-[:KNOWS]->(m)
         WHERE m.missing < TRUE RETURN GRAPH_ID(n), GRAPH_ID(m)')
        AS t(a gql.graphid, b gql.graphid)), 'an unknown ordering test leaves one optional fallback';
    ASSERT (SELECT hits = 0 FROM gql.query(g,
        'MATCH (n:Missing) WHERE n.nested < 1 RETURN COUNT(*)') AS t(hits bigint)),
        'an incomparable property on a nonmatching node must not be evaluated';
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN $item < 2', '{"item":"1"}') AS t(result boolean);
        RAISE EXCEPTION 'ordered scalar comparison accepted a string and a number';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN $item <> 2', '{"item":"1"}') AS t(result boolean);
        RAISE EXCEPTION 'scalar inequality accepted a string and a number';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n) WHERE n.nested < 1 RETURN COUNT(*)') AS t(hits bigint);
        RAISE EXCEPTION 'ordered scalar comparison accepted an object and a number';
    EXCEPTION WHEN SQLSTATE '22G04' THEN NULL;
    END;
END;
$$;
DO $$
DECLARE
    g constant text := 'query "graph';
    cp integer;
BEGIN
    FOR cp IN SELECT unnest(ARRAY[9,10,11,12,13,32,133,160,5760,8232,8233,8239,8287,12288])
              UNION ALL SELECT generate_series(8192, 8202)
    LOOP
        ASSERT (SELECT n = 1 FROM gql.query(g,
            format('MATCH%1$s(n)%1$sWHERE%1$sGRAPH_ID%1$s(n)%1$s=%1$s1%1$sRETURN%1$sCOUNT(*)', chr(cp)))
            AS t(n bigint)), format('unrecognized White_Space code point %s', cp);
    END LOOP;
    ASSERT (SELECT n = 2 FROM gql.query(g,
        '/* leading */ MATCH p/* assignment */=(/* subpath */ ()-[:KNOWS]->())
         WHERE PATH_LENGTH /* call */ (p) = 1 RETURN COUNT(*); /* trailing */')
        AS t(n bigint)), 'comments separate tokens in path and function lookahead';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH (n) WHERE n/* property qualifier */.truth RETURN GRAPH_ID(n)') AS t(id gql.graphid)),
        'a separator can follow a variable qualifier';
    ASSERT (SELECT quot = 4 AND marker = '/*value*/' FROM gql.query(g,
        'RETURN 8 /* operand */ / /* operand */ 2 AS quot, ''/*value*/'' || '''' AS marker')
        AS t(quot numeric, marker text)), 'comments must not consume division operators or string contents';
END;
$$;
DO $$
DECLARE
    g constant text := 'query "graph';
    xid_name constant text := chr(8472) || chr(183) || '2';
    unicode16_start constant text := chr(67008);
    stem constant text := repeat(chr(67008), 126);
    source text;
BEGIN
    ASSERT (SELECT id = '1' FROM gql.query(g,
        format('MATCH (%1$s) WHERE %1$s.name = $%2$s RETURN GRAPH_ID(%1$s) AS %2$s',
               xid_name, unicode16_start),
        jsonb_build_object(unicode16_start, 'Ada')) AS t(id gql.graphid)),
        'XID includes Other_ID characters and Unicode 16 supplementary-plane letters';
    ASSERT (SELECT paths = 2 FROM gql.query(g,
        format('MATCH p = (%s/* binding */ = ()-[:KNOWS]->()) RETURN COUNT(*)', xid_name))
        AS t(paths bigint)), 'a Unicode name can start a subpath binding';
    ASSERT ARRAY(SELECT id FROM gql.query(g,
        format('MATCH (%1$s) RETURN GRAPH_ID(%1$s) AS %2$s, %1$s.age AS %3$s ORDER BY %3$s DESC',
               stem || unicode16_start, stem || 'a', stem || 'b'))
        AS t(id gql.graphid, age jsonb)) = ARRAY['2', '1', '3']::gql.graphid[],
        '127-character variables and aliases with the same prefix remain distinct';
    ASSERT (SELECT n = '7'::jsonb FROM gql.query(g, 'RETURN $' || stem || unicode16_start,
        jsonb_build_object(stem || unicode16_start, 7)) AS t(n jsonb)),
        'a parameter name may contain 127 supplementary-plane characters';
    ASSERT (SELECT n = '7'::jsonb FROM gql.query(g, format('RETURN $%sx', chr(769)),
        jsonb_build_object(chr(769) || 'x', 7)) AS t(n jsonb)),
        'an extended parameter name can start with a continuation-only character';
    ASSERT (SELECT digit_name = '1'::jsonb AND quoted_name = '2'::jsonb AND reserved_name = '3'::jsonb
            FROM gql.query(g, $gql$RETURN $1st, $"a\u0022b", $`TYPE`$gql$,
                           '{"1st": 1, "a\"b": 2, "TYPE": 3, "type": 4}')
            AS t(digit_name jsonb, quoted_name jsonb, reserved_name jsonb)),
        'parameter tokens use the exact decoded name, including delimited TYPE';
    ASSERT (SELECT n = 1 FROM gql.query(g, $gql$MATCH (n) LIMIT $`page size` RETURN COUNT(*)$gql$,
        '{"page size": 1}') AS t(n bigint)),
        'a delimited parameter can supply a page count';
    ASSERT (SELECT key = '8'::jsonb AND ordinary = '9'::jsonb FROM gql.query(g,
              'RETURN $"sEt", $label', '{"sEt":8,"label":9}') AS t(key jsonb, ordinary jsonb)),
        'reserved names can be delimited and non-reserved keywords stay usable';
    ASSERT (SELECT (item).id = '2' AND hop = 1 AND age = '30'::jsonb AND literal = '"TYPE"'::jsonb
            FROM gql.query(g, $gql$
                MATCH `return` = ("T\u0059PE")-["edge item":KNOWS]->(`item`)
                WHERE "TYPE".name = "Ada" AND GRAPH_ID("edge item") = 4
                RETURN `item`, PATH_LENGTH("return") AS "hop count", `TYPE`.age AS `age at start`,
                       "TYPE" AS `literal`
                ORDER BY `age at start`
            $gql$) AS t(item gql.node_value, hop integer, age jsonb, literal jsonb)),
        'quoted bindings and aliases work without changing double-quoted string literals';
    ASSERT ARRAY(SELECT age FROM gql.query(g, $gql$
        MATCH (n) RETURN 0 AS "a\u0022ge", n.age AS "a\u0022ge "
        ORDER BY "a""ge", "a""ge " DESC
    $gql$) AS t(tied jsonb, age jsonb)) = ARRAY['40', '30', '-1.5']::jsonb[],
        'bare double-quoted sort keys resolve to the exact decoded output names';
    ASSERT (SELECT count(*) = 1 AND bool_and(feature_id = 'PGGQL_DELIMITED_VARIABLE')
            FROM gql.flag($gql$RETURN 1 AS "a\u0022ge" ORDER BY "a""ge"$gql$)),
        'the sort reference is delimited, not the alias declaration or complex sort';
    ASSERT (SELECT count(*) = 4 AND bool_and(feature_id = 'GQ14') FROM gql.flag($gql$
        RETURN 1 AS "age" ORDER BY 'age', "age ", "age\u0000", "age" || ''
    $gql$)), 'string literals, nonmatching names and compound keys remain expressions';
    ASSERT (SELECT (projected).id = '2' AND literal = '"row item"'::jsonb
            FROM gql.query(g, $gql$
                MATCH ("row\u0020item") WHERE GRAPH_ID("row item") = 2
                RETURN "row item", "row item" AS literal
            $gql$) AS t(projected gql.node_value, literal jsonb)),
        'an unaliased quoted binding projects the matching element, while AS keeps the literal';
    ASSERT (SELECT (SELECT count(*) FROM gql.flag(q)) = 7
                   AND (SELECT count(*) FROM gql.flag(q)
                        WHERE feature_id = 'PGGQL_DELIMITED_VARIABLE') = 6
                   AND (SELECT count(*) FROM gql.flag(q)
                        WHERE feature_id = 'GA04' AND character_position = strpos(q, 'MATCH')) = 1
            FROM (VALUES ($gql$
                MATCH ("left")-["edge item"]->("right") RETURN "edge item", "right" ORDER BY "right"
            $gql$)) AS input(q)),
        'delimited variables do not also get the unnamed-item or complex sort flags';
    ASSERT (SELECT hit FROM gql.query(g, $gql$
        OPTIONAL MATCH ("row\u0020item":Missing)
        RETURN EXISTS { RETURN DISTINCT "row item" ORDER BY `row item` } AS hit
    $gql$) AS t(hit boolean)),
        'a nested quoted projection supplies an implicit alias for an inherited NULL binding';
    ASSERT (SELECT count(*) = 5
                   AND count(*) FILTER (WHERE feature_id = 'PGGQL_DELIMITED_VARIABLE') = 4
                   AND count(*) FILTER (WHERE feature_id = 'GA04' AND character_position = 10) = 1 FROM gql.flag($gql$
        MATCH ("row\u0020item")
        WHERE EXISTS { RETURN EXISTS { RETURN "row item" ORDER BY "row item" } AS hit }
        RETURN "row item"
    $gql$)), 'nested RETURN scopes and terminal alias sorting use the inherited decoded name';
    ASSERT ARRAY(SELECT feature_id FROM gql.flag($gql$
        MATCH (n) WHERE EXISTS { RETURN "later row" }
        MATCH ("later row") RETURN n
    $gql$) ORDER BY feature_id) = ARRAY['GA04', 'GA04', 'PGGQL_DELIMITED_VARIABLE', 'PGGQL_UNNAMED_RETURN_ITEM'],
        'a name declared in a later MATCH is not visible in an earlier nested RETURN';
    ASSERT ARRAY(SELECT feature_id FROM gql.flag($gql$
        MATCH ("Row item") RETURN EXISTS { RETURN "row item" } AS hit
    $gql$) ORDER BY feature_id) = ARRAY['GA04', 'PGGQL_DELIMITED_VARIABLE', 'PGGQL_UNNAMED_RETURN_ITEM'],
        'an inherited name must match the exact decoded spelling';
    BEGIN
        PERFORM FROM gql.query(g, $gql$
            MATCH ("row item") RETURN EXISTS { RETURN "row item", 1 AS "row item" } AS hit
        $gql$) AS t(hit boolean);
        RAISE EXCEPTION 'a duplicate inherited quoted alias was accepted';
    EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
    END;
    ASSERT ARRAY(SELECT (projected).id FROM gql.query(g,
        'MATCH ("row item") RETURN * ORDER BY "row item" DESC')
        AS t(projected gql.node_value)) = ARRAY['3', '2', '1']::gql.graphid[],
        'a quoted key sorts a binding projected by top-level RETURN star';
    ASSERT (SELECT (SELECT count(*) FROM gql.flag(q)) = 3
                   AND (SELECT count(*) FROM gql.flag(q)
                        WHERE feature_id = 'PGGQL_DELIMITED_VARIABLE') = 2
                   AND (SELECT count(*) FROM gql.flag(q)
                        WHERE feature_id = 'GA04' AND character_position = strpos(q, 'MATCH')) = 1
            FROM (VALUES ('MATCH ("row item") RETURN * ORDER BY "row item"')) AS input(q)),
        'a quoted top-level star output is a bare sort key';
    ASSERT (SELECT count(*) = 3 AND bool_and(value = '"other name"'::jsonb)
            FROM gql.query(g, 'MATCH ("row item") RETURN "other name"') AS t(value jsonb)),
        'a quoted string without a matching binding retains the unnamed projection extension';
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH ("row item") RETURN "row item", 1 AS "row item"')
            AS t(projected gql.node_value, n jsonb);
        RAISE EXCEPTION 'a duplicate implicit quoted alias was accepted';
    EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
    END;
    ASSERT (SELECT hits = 2 FROM gql.query(g, $gql$
        MATCH `route` = ("sub path" /* assignment */ = ()-[:KNOWS]->())
        WHERE PATH_LENGTH("sub path") = 1 RETURN COUNT(*)
        $gql$) AS t(hits bigint)), 'a delimited name can introduce a subpath';
    ASSERT (SELECT ARRAY(SELECT character_position FROM gql.flag(q)
                         WHERE feature_id = 'PGGQL_DELIMITED_VARIABLE' ORDER BY character_position) =
                   ARRAY[strpos(q, '`route`'), strpos(q, '"sub path"'),
                         strpos(q, 'PATH_LENGTH("sub path"') + length('PATH_LENGTH(')]
            FROM (VALUES ($gql$MATCH `route` = ("sub path" = ()-[:KNOWS]->())
                WHERE PATH_LENGTH("sub path") = 1 RETURN COUNT(*) AS hits$gql$)) AS input(q)),
        'whole paths, subpaths and references flag their opening delimiters';
    ASSERT (SELECT composed = '1'::jsonb AND decomposed = '2'::jsonb AND padded = '3'::jsonb
        FROM gql.query(g, $gql$
            SELECT `caf\u00E9`, `cafe\u0301`, `caf\u00E9 `
            FROM { SELECT 1 AS "caf\u00E9", 2 AS "cafe\u0301", 3 AS "caf\u00E9 " }
        $gql$) AS t(composed jsonb, decomposed jsonb, padded jsonb)),
        'subquery names match their decoded spelling without normalization or padding';
    FOR source IN VALUES ('RETURN $""'), ('RETURN $ /* gap */ x'), ('RETURN $tYpE'),
                         ('MATCH (Type) RETURN COUNT(*)'),
                         ('MATCH (:type) RETURN COUNT(*)'), ('RETURN 1 AS TYPE'),
                         ('MATCH (n) RETURN n.rEtUrN'), ('MATCH (:aLtEr) RETURN 1'),
                         ('MATCH rEtUrN = (n) RETURN COUNT(*)'), ('RETURN 1 AS cLoSe'),
                         ($gql$MATCH ("") RETURN COUNT(*)$gql$),
                         ($gql$RETURN 1 AS "invalid\u200D"$gql$),
                         (format('RETURN $%set', chr(383))),
                         (format('MATCH (%soat) RETURN COUNT(*)', chr(64258)))
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(value jsonb);
            RAISE EXCEPTION 'invalid GQL identifier was accepted: %', source;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN `COUNT`(*)') AS t(n bigint);
        RAISE EXCEPTION 'a delimited identifier invoked a built-in keyword function';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, format('MATCH (n%sx) RETURN COUNT(*)', chr(8205))) AS t(n bigint);
        RAISE EXCEPTION 'a format control was allowed inside a bare identifier';
    EXCEPTION WHEN syntax_error THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, format('MATCH (%s) RETURN COUNT(*)', repeat(chr(67008), 128)))
        AS t(n bigint);
        RAISE EXCEPTION 'a 128-character identifier was accepted';
    EXCEPTION WHEN name_too_long THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, format('RETURN 1 AS "%s"', repeat(chr(67008), 128))) AS t(n jsonb);
        RAISE EXCEPTION 'a 128-character delimited result alias was accepted';
    EXCEPTION WHEN name_too_long THEN NULL;
    END;
END;
$$;
DO $$
DECLARE
    boundary constant text := repeat(chr(67008), 127);
    source text;
    state text;
    detail text;
BEGIN
    ASSERT (SELECT n = '1'::jsonb FROM gql.request('RETURN 1 AS ' || boundary) AS t(n jsonb)),
        'the identifier limit counts Unicode characters, not bytes';
    ASSERT (SELECT n = to_jsonb(boundary || 'x')
            FROM gql.request('RETURN "' || boundary || 'x" AS n') AS t(n jsonb)),
        'a double-quoted string is not subject to the identifier limit';
    FOREACH source IN ARRAY ARRAY[
        'RETURN 1 AS ' || boundary || 'x',
        'RETURN 1 AS "' || boundary || 'x"',
        $gql$RETURN $"$gql$ || repeat($gql$\u0061$gql$, 128) || '"'
    ] LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(n jsonb);
            RAISE EXCEPTION 'a request accepted an overlength identifier';
        EXCEPTION WHEN SQLSTATE '42000' THEN
            GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
            ASSERT state = '42000' AND detail = 'Status: error: syntax error or access rule violation',
                state || ': ' || detail;
        END;
        BEGIN
            PERFORM FROM gql.flag(source);
            RAISE EXCEPTION 'Flagger accepted an overlength identifier';
        EXCEPTION WHEN name_too_long THEN NULL;
        END;
    END LOOP;
END;
$$;
DO $$
DECLARE
    g constant text := 'query "graph';
    source text;
BEGIN
    ASSERT (SELECT escaped = concat(chr(26481), chr(128578), chr(9), chr(8),
               chr(10), chr(13), chr(12), chr(92), chr(39), chr(34), chr(96))
               AND doubled = 'A"B'
        FROM gql.query(g, $gql$RETURN '\u6771\U01F642\t\b\n\r\f\\\'\"\`' || "" AS escaped,
                              "A""B" || '' AS doubled$gql$)
        AS t(escaped text, doubled text)), 'quoted strings decode single scalars and literal delimiters';
    ASSERT (SELECT rows = 1 FROM gql.query(g,
        $gql$MATCH (n WHERE n."na\u006de" = "Ada") RETURN COUNT(*)$gql$)
        AS t(rows bigint)), 'a double-quoted token is a key or value according to its position';
    ASSERT (SELECT rows = 1 FROM gql.query(g,
        $gql$MATCH (n) WHERE ("Ada" || "") = n."name" RETURN COUNT(*)$gql$)
        AS t(rows bigint)), 'compound WHERE lookahead recognizes a double-quoted value';
    ASSERT (SELECT allowed = chr(8205) FROM gql.query(g, $gql$RETURN "\u200D" || ''$gql$)
        AS t(allowed text)), 'disallowing format controls in names does not disallow them in strings';
    ASSERT (SELECT u.utf8 = decode('6100f09f998200', 'hex') AND q.chars = 4
        FROM gql.query(NULL, $gql$
            RETURN 'a\u0000\U01F642\U000000' AS original,
                   CHAR_LENGTH("a\u0000\U01F642\U000000") AS chars
        $gql$) AS q(original gql.property_scalar, chars int),
        LATERAL gql.unpack_property_scalar(q.original) AS u),
        'escaped U+0000 is preserved and counts as a character in literals';
    ASSERT (SELECT u.utf8 = decode('006d00', 'hex')
        FROM gql.query(g,
            $gql$MATCH () RETURN "\u0000m\u0000" AS original LIMIT 1$gql$)
            AS q(original gql.property_scalar),
        LATERAL gql.unpack_property_scalar(q.original) AS u);
    ASSERT (SELECT prefix AND suffix AND same_bytes AND NOT unequal AND not_absent AND unknown_result IS NULL
        FROM gql.query(NULL, $gql$
            RETURN '' < '\u0000' AS prefix, 'a\u0000z' > 'a\u0000x' AS suffix,
                   'a\u0000b' = 'a\U000000b' AS same_bytes,
                   '\u0000' <> '\U000000' AS unequal,
                   '\u0000' IS NOT NULL AS not_absent, '\u0000' = $missing AS unknown_result
        $gql$, '{"missing":null}') AS t(prefix bool, suffix bool, same_bytes bool, unequal bool,
                                       not_absent bool, unknown_result bool)),
        'scalar comparisons use all UTF-8 bytes and preserve three-valued null semantics';
    ASSERT (SELECT hits = 1 FROM gql.query(g,
        $gql$MATCH (n) WHERE CAST(n.name AS STRING) < 'Ada\u0000' RETURN COUNT(*) AS hits$gql$)
        AS t(hits bigint)), 'a fixed predicate compares a text property with a zero-containing literal';
    ASSERT (SELECT count(*) = 1 AND bool_and(s.utf8 = decode('61007a', 'hex'))
        FROM gql.query(g, $gql$MATCH () RETURN DISTINCT 'a\u0000z' AS x ORDER BY x DESC$gql$)
             AS t(x gql.property_scalar), LATERAL gql.unpack_property_scalar(t.x) AS s),
        'SQL DISTINCT and ORDER BY can consume the framed string projection';
    ASSERT (SELECT s.utf8 = decode('61007a', 'hex') AND q.chars = 3 AND q.after_nul
        FROM gql.query(NULL, $gql$
            SELECT x AS y, CHAR_LENGTH(x) AS chars, 'a\u0000x' < x AS after_nul
            FROM { SELECT 'a\u0000z' AS x } WHERE x IS NOT NULL AND x < 'ab'
        $gql$) AS q(y gql.property_scalar, chars int, after_nul bool),
             LATERAL gql.unpack_property_scalar(q.y) AS s),
        'a focused SELECT preserves the carrier when reading its source column';
    ASSERT (SELECT a.utf8 = decode('00c3a90078', 'hex')
                   AND b.utf8 = decode('65cc810065cc81', 'hex')
                   AND q.chars = 4 AND q.missing IS NULL
        FROM gql.query(NULL, $gql$
            SELECT x || '\u0301\u0000x' AS composed,
                   'e\u0301\u0000e' || '\u0301' AS decomposed,
                   CHAR_LENGTH((x || '\u0301') || '\u0000x') AS chars,
                   x || NULL AS missing
            FROM { SELECT '\u0000e' AS x }
        $gql$) AS q(composed gql.property_scalar, decomposed gql.property_scalar,
                    chars int, missing gql.property_scalar),
        LATERAL gql.unpack_property_scalar(q.composed) AS a,
        LATERAL gql.unpack_property_scalar(q.decomposed) AS b),
        'concatenation normalizes the seam only when both inputs are NFC and propagates NULL';
    ASSERT (SELECT a.utf8 = decode('65cc810041cc8a', 'hex')
                   AND b.utf8 = decode('41004949', 'hex')
                   AND q.is_nfd AND q.is_not_nfc
        FROM gql.query(NULL, $gql$
            SELECT d, NORMALIZE('\uFF21\u0000\u2161', NFKC) AS k,
                   d IS NFD NORMALIZED AS is_nfd, d IS NOT NFC NORMALIZED AS is_not_nfc
            FROM { SELECT NORMALIZE('\u00E9\u0000\u212B', NFD) AS d }
        $gql$) AS q(d gql.property_scalar, k gql.property_scalar, is_nfd bool, is_not_nfc bool),
        LATERAL gql.unpack_property_scalar(q.d) AS a,
        LATERAL gql.unpack_property_scalar(q.k) AS b),
        'normalization applies the chosen form independently on each side of zero';
    ASSERT (SELECT a.utf8 = decode('535300c784', 'hex')
                   AND b.utf8 = decode('69cc8700c786', 'hex')
                   AND c.utf8 = decode('f09f998200', 'hex')
                   AND d.utf8 = decode('0078', 'hex')
                   AND q.empty_count = 0 AND q.missing IS NULL
        FROM gql.query(NULL, $gql$
            RETURN UPPER('\u00DF\u0000\u01C5') AS upper_text,
                   LOWER('\u0130\u0000\u01C5') AS lower_text,
                   LEFT(TRIM(' \U01F642\u0000x '), 2) AS prefix,
                   RIGHT('\U01F642\u0000x', 2) AS suffix,
                   CHAR_LENGTH(RIGHT('\u0000', 0)) AS empty_count,
                   LEFT('\u0000', NULL) AS missing
        $gql$) AS q(upper_text gql.property_scalar, lower_text gql.property_scalar,
                    prefix gql.property_scalar, suffix gql.property_scalar,
                    empty_count int, missing gql.property_scalar),
        LATERAL gql.unpack_property_scalar(q.upper_text) AS a,
        LATERAL gql.unpack_property_scalar(q.lower_text) AS b,
        LATERAL gql.unpack_property_scalar(q.prefix) AS c,
        LATERAL gql.unpack_property_scalar(q.suffix) AS d),
        'case mapping, trimming and slicing preserve zero and multibyte boundaries';
    BEGIN
        PERFORM FROM gql.query(NULL, $gql$RETURN RIGHT('\u0000', -1) AS bad_slice$gql$)
            AS t(bad_slice gql.property_scalar);
        RAISE EXCEPTION 'a zero-containing substring accepted a negative length';
    EXCEPTION WHEN substring_error THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(NULL, $gql$RETURN '\u0000' < 1e0 AS incompatible$gql$)
            AS t(incompatible bool);
        RAISE EXCEPTION 'a zero-containing string compared to a number';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(NULL, $gql$RETURN CAST('a\u0000b' AS INTEGER) AS result_number$gql$)
            AS t(result_number int);
        RAISE EXCEPTION 'a zero-containing string silently entered a JSONB-only expression';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(NULL, $gql$SELECT CAST(x AS INTEGER) AS result_number FROM { SELECT 'a\u0000b' AS x }$gql$)
            AS t(result_number int);
        RAISE EXCEPTION 'a zero-containing source column silently entered a JSONB-only expression';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    ASSERT (SELECT a.utf8 = decode('6100', 'hex') AND b.utf8 = convert_to('café', 'UTF8')
                   AND c.utf8 = decode('00', 'hex') AND q.unmatched IS NULL
                   AND q.nulled IS NULL AND q.chars = 1
        FROM gql.query(NULL, $gql$
            SELECT CASE WHEN TRUE THEN CAST(x AS STRING) ELSE CAST($bad AS STRING) END AS stored,
                   CASE WHEN FALSE THEN x ELSE $preferred END AS plain,
                   COALESCE(NULLIF(x, 'a\U000000'), '\u0000', CAST($bad AS STRING)) AS fallback,
                   CASE WHEN FALSE THEN x END AS unmatched,
                   NULLIF(x, x) AS nulled,
                   CHAR_LENGTH(RIGHT(NULLIF(x, NULL), 1)) AS chars
            FROM { SELECT 'a\u0000' AS x }
        $gql$, '{"bad":42,"preferred":"café"}')
        AS q(stored gql.property_scalar, plain gql.property_scalar, fallback gql.property_scalar,
             unmatched gql.property_scalar, nulled gql.property_scalar, chars int),
        LATERAL gql.unpack_property_scalar(q.stored) AS a,
        LATERAL gql.unpack_property_scalar(q.plain) AS b,
        LATERAL gql.unpack_property_scalar(q.fallback) AS c),
        'conditions preserve framed results, pack selected plain strings and do not evaluate skipped casts';
    ASSERT (SELECT equal_hit = '1'::jsonb AND ordered_hit AND normalized_hit AND nullif_result = '"a"'::jsonb
        FROM gql.query(NULL, $gql$
            RETURN CASE 'a\u0000' WHEN 'a', 'a\U000000' THEN CAST(1 AS INTEGER) END AS equal_hit,
                   CASE 'a\u0000' WHEN IS NULL THEN FALSE WHEN > 'a' THEN TRUE ELSE FALSE END IS TRUE AS ordered_hit,
                   CASE CAST('\u0000e\u0301' AS STRING)
                       WHEN IS NFC NORMALIZED THEN FALSE
                       WHEN IS NFD NORMALIZED THEN TRUE END IS TRUE AS normalized_hit,
                   NULLIF('a', 'a\u0000') AS nullif_result
        $gql$) AS q(equal_hit jsonb, ordered_hit bool, normalized_hit bool, nullif_result jsonb)),
        'simple CASE and NULLIF compare framed selectors in the same string domain as plain text';
    ASSERT (SELECT s.utf8 = decode('6100', 'hex')
        FROM gql.query(g, $gql$
            MATCH (n) WHERE GRAPH_ID(n) = 1
            RETURN CASE WHEN n.age = 30 THEN 'a\u0000' ELSE n.name END AS payload
        $gql$) AS q(payload gql.property_scalar), LATERAL gql.unpack_property_scalar(q.payload) AS s),
        'row-backed conditionals retain length-aware strings';
    ASSERT (SELECT matching AND NOT different
        FROM gql.query(g, $gql$
            SELECT EXISTS { MATCH () WHERE x = 'a\u0000' RETURN x LIMIT 1 } AS matching,
                   EXISTS { MATCH () WHERE CHAR_LENGTH(x) = 1 RETURN x } AS different
            FROM { SELECT 'a\u0000' AS x }
        $gql$) AS t(matching bool, different bool)),
        'correlated EXISTS reads a framed source column without a JSONB roundtrip';
    BEGIN
        PERFORM FROM gql.query(NULL, $gql$RETURN COALESCE($choice, '\u0000') AS payload$gql$,
                               '{"choice":123}') AS q(payload gql.property_scalar);
        RAISE EXCEPTION 'a selected non-string was coerced to a framed string';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    FOR source IN VALUES
        ($gql$RETURN "\q"$gql$),
        ($gql$RETURN "\u12"$gql$),
        ($gql$RETURN '\uD800'$gql$),
        ($gql$RETURN '\U110000'$gql$),
        (format('RETURN "%s"', chr(8))),
        (format('RETURN "%s"', chr(888))),
        (format('RETURN "%s"', chr(8238)))
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(value jsonb);
            RAISE EXCEPTION 'invalid quoted value accepted: %', source;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;
    FOR source IN VALUES
        ($gql$RETURN 1 AS "a\u0000suffix"$gql$),
        ($gql$MATCH (:`a\U000000suffix`) RETURN COUNT(*)$gql$),
        ($gql$RETURN $"a\u0000suffix"$gql$),
        ($gql$MATCH (n) RETURN n."a\tb"$gql$),
        ($gql$MATCH (:`a\u200Db`) RETURN COUNT(*)$gql$),
        ($gql$RETURN $"a\u00A0b"$gql$),
        ($gql$RETURN $`a\u2028b`$gql$),
        ($gql$RETURN $`a\u2029b`$gql$),
        ($gql$RETURN $"a\u0378b"$gql$),
        (format('RETURN $"a%sb"', chr(160)))
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(value jsonb);
            RAISE EXCEPTION 'forbidden character in delimited identifier was accepted: %', source;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;
END;
$$;
DO $$
DECLARE
    g constant text := 'query "graph';
    params constant gql.parameter[] := ARRAY[
        ROW('flag', gql.pack_property_scalar(TRUE))::gql.parameter,
        ROW('whole', gql.pack_property_scalar('-2147483648'::integer))::gql.parameter,
        ROW('zero', gql.pack_property_scalar('-0'::float8))::gql.parameter,
        ROW('large', gql.pack_property_scalar(9007199254740992::float8))::gql.parameter,
        ROW('a"b', gql.pack_property_scalar(decode('6100c3a9', 'hex')))::gql.parameter,
        ROW('missing_value', NULL)::gql.parameter,
        ROW('page', gql.pack_property_scalar(2))::gql.parameter
    ];
    source text;
    detail text;
BEGIN
    SET LOCAL pg_gql.legacy_return_grouping = off;
    ASSERT (SELECT q.flag AND q.whole = '-2147483648'::integer
                   AND float8send(q.zero) = decode('8000000000000000', 'hex')
                   AND q.delta = '-1'::float8 AND q.equal_text AND q.characters = 3
                   AND q.missing AND s.utf8 = decode('6100c3a9', 'hex')
        FROM gql.query_typed(NULL, $gql$
            RETURN $flag AS flag, $whole AS whole, $zero AS zero,
                   $large - 9007199254740993 AS delta,
                   $"a\u0022b" = 'a\u0000\u00E9' AS equal_text,
                   CHAR_LENGTH($"a\u0022b") AS characters, $missing_value IS NULL AS missing,
                   COALESCE($missing_value, $"a\u0022b") AS payload
        $gql$, params) AS q(flag boolean, whole integer, zero float8, delta float8,
                            equal_text boolean, characters integer, missing boolean, payload gql.property_scalar),
        LATERAL gql.unpack_property_scalar(q.payload) AS s),
        'bound mandatory types retain integer width, binary64 bits and exact UTF-8 bytes';
    ASSERT (SELECT q.chosen = 3 AND q.coalesced = -2 AND q.nulled IS NULL
                   AND q.lazy_result = -2 AND float8send(q.signed_zero) = decode('0000000000000000', 'hex')
        FROM gql.query_typed(NULL, $gql$
            RETURN +CASE WHEN $flag THEN CHAR_LENGTH('abc') ELSE $page END AS chosen,
                   -COALESCE(NULL, $page) AS coalesced, -NULLIF($page, $page) AS nulled,
                   -CASE WHEN $flag THEN $page ELSE -NULLIF($whole, $page) END AS lazy_result,
                   -NULLIF($zero, 1) AS signed_zero
        $gql$, params) AS q(chosen integer, coalesced integer, nulled integer,
                            lazy_result integer, signed_zero float8)),
        'unary signs preserve conditional value types without evaluating an unused arm';
    FOR source IN VALUES ('-NULLIF($whole, $page)'),
                         ('-COALESCE(NULL, $whole)'),
                         ('-CASE WHEN $flag THEN $whole ELSE $page END'),
                         ('-CASE $flag WHEN TRUE THEN $whole END')
    LOOP
        ASSERT (SELECT hit = 2147483648 AND scale(hit) = 0
                FROM gql.request('RETURN ' || source || ' AS hit', params) AS q(hit numeric)),
            'a request conditional combines regular INTEGER arms to general exact numeric';
        ASSERT (SELECT hit FROM gql.request('RETURN CASE ' ||
                repeat('WHEN FALSE THEN FALSE ', 520) || 'ELSE (' || source ||
                ') = 2147483648 END AS hit', params) AS q(hit boolean)),
            'compiled conditionals use the same common exact type';
        BEGIN
            PERFORM FROM gql.query_typed(NULL, 'RETURN ' || source || ' AS hit', params) AS q(hit integer);
            RAISE EXCEPTION 'a unary sign widened a known INTEGER result: %', source;
        EXCEPTION WHEN numeric_value_out_of_range THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = '', detail || ': ' || source;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.request('RETURN -$whole AS v', params) AS q(v integer);
        RAISE EXCEPTION 'a request widened a regular INTEGER without a conditional';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - numeric value out of range', detail;
    END;
    ROLLBACK;
    SET LOCAL pg_gql.legacy_return_grouping = off;
    BEGIN
        PERFORM FROM gql.request('RETURN -CAST(-9223372036854775808 AS BIGINT) AS v') AS q(v bigint);
        RAISE EXCEPTION 'a request widened a BIGINT under unary minus';
    EXCEPTION WHEN numeric_value_out_of_range THEN
        GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
        ASSERT detail = 'Status: error: data exception - numeric value out of range', detail;
    END;
    ROLLBACK;
    SET LOCAL pg_gql.legacy_return_grouping = off;
    ASSERT (SELECT negated = -2 AND missing IS NULL AND lazy = '-2147483648'::integer
            FROM gql.request('RETURN -$page AS negated, -NULLIF($page, $page) AS missing,
                CASE WHEN $flag THEN +$whole ELSE -$whole END AS lazy', params)
            AS q(negated integer, missing numeric, lazy integer)),
        'request unary signs retain width and NULL propagation and skip unused branches';
    ASSERT (SELECT bool_and(q.least = '-2147483648'::integer AND q.result IS TRUE)
                   AND count(*) = 2 AND bool_and(s.utf8 = decode('6100c3a9', 'hex'))
        FROM gql.query_typed(g, $gql$
            MATCH (n) WHERE (GRAPH_ID(n) = $page OR GRAPH_ID(n) = 1) AND $flag
            RETURN MIN($whole) AS least, MIN($"a\u0022b") AS payload,
                   EXISTS { MATCH () WHERE $zero = 0 AND $flag RETURN TRUE LIMIT $page } AS result
            LIMIT $page
        $gql$, params) AS q(least integer, payload gql.property_scalar, result boolean),
        LATERAL gql.unpack_property_scalar(q.payload) AS s),
        'typed bindings reach predicates, nested queries, unit aggregates and pagination';
    BEGIN
        PERFORM FROM gql.query_typed(NULL, 'RETURN $Flag', params) AS q(result boolean);
        RAISE EXCEPTION 'a missing case-distinct parameter was accepted';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query_typed(NULL, 'RETURN $flag', params || params[1]) AS q(result boolean);
        RAISE EXCEPTION 'a duplicate typed parameter name was accepted';
    EXCEPTION WHEN duplicate_object THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query_typed(NULL, 'RETURN $flag',
            params || ROW(U&'p\200Dq', gql.pack_property_scalar(TRUE))::gql.parameter)
            AS q(result boolean);
        RAISE EXCEPTION 'a typed parameter name contained a Unicode format control';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.flag('RETURN $not_bound AS v'));
    ASSERT NOT EXISTS (SELECT FROM gql.query(NULL,
        'LIMIT 0 RETURN EXISTS { RETURN $nested AS v } AS answer',
        '{"nested":null}') AS q(answer boolean)), 'explicit JSON null is a supplied binding';
    BEGIN
        PERFORM FROM gql.query('missing_parameter_graph',
            'LIMIT 0 RETURN EXISTS { RETURN $nested AS v } AS answer') AS q(answer boolean);
        RAISE EXCEPTION 'an unused nested reference was not annotated before accessing the graph';
    EXCEPTION WHEN SQLSTATE '42000' THEN
        ASSERT SQLERRM = 'missing GQL parameter "nested"';
    END;
END;
$$;
SET statement_timeout = '10s';
DO $$
DECLARE
    repetitions constant integer := 65536;
    source text;
BEGIN
    source := $gql$RETURN ('\u1100'$gql$ || repeat($gql$||'\u1161\u11A8'$gql$, repetitions)
        || ') = $expected AS v';
    ASSERT (SELECT v FROM gql.request(source,
        ARRAY[ROW('expected', gql.pack_property_scalar(convert_to(
            U&'\AC01' || repeat(U&'\1161\11A8', repetitions - 1), 'UTF8')))::gql.parameter])
        AS q(v boolean)), 'wide concatenation composes the initial Hangul syllable and retains the Jamo run';
END;
$$;
RESET statement_timeout;
DO $$
DECLARE
    g constant text := 'query "graph';
    source text;
BEGIN
    ASSERT (SELECT nfc = chr(233) AND nfd = 'e' || chr(769) AND
                   nfkc = '1' || chr(233) AND nfkd = '1e' || chr(769)
            FROM gql.query(g,
                $gql$RETURN NORMALIZE('e\u0301'), NORMALIZE('\u00E9', nfd),
                            NORMALIZE('\u2460e\u0301', NFKC), NORMALIZE('\u2460\u00E9', NFKD)$gql$)
            AS t(nfc text, nfd text, nfkc text, nfkd text));
    ASSERT (SELECT is_nfc AND is_nfd AND is_not_nfkc AND is_nfkd AND
                   missing_value IS NULL AND missing_test IS NULL
            FROM gql.query(g,
                $gql$RETURN "\u00E9" IS NORMALIZED, 'e\u0301' IS NFD NORMALIZED,
                            '\u2460' IS NOT NFKC NORMALIZED,
                            NORMALIZE('\u2460\u00E9', NFKD) IS NFKD NORMALIZED,
                            NORMALIZE(NULL), NULL IS NOT NORMALIZED$gql$)
            AS t(is_nfc boolean, is_nfd boolean, is_not_nfkc boolean, is_nfkd boolean,
                 missing_value text, missing_test boolean));
    ASSERT (SELECT length = 2 AND trimmed = chr(9) || chr(160) AND
                   missing_length IS NULL AND missing_trim IS NULL
            FROM gql.query(g,
                $gql$RETURN CHAR_LENGTH('e\u0301'), TRIM(' \t\u00A0 '),
                            CHARACTER_LENGTH(NULL), TRIM(NULL)$gql$)
            AS t(length integer, trimmed text, missing_length integer, missing_trim text));
    ASSERT (SELECT caps = 'S' || chr(346) || chr(452) || chr(66560) AND
                   lower = chr(496) || 'i' || chr(775) || chr(454) AND
                   decomposed = 'E' || chr(769) AND greek = chr(959) || chr(963) AND
                   missing IS NULL
            FROM gql.query(g,
                $gql$RETURN UPPER('\u00DF\u0301\u01C5\U010428'), LOWER('J\u030C\u0130\u01C5'),
                            UPPER('e\u0301'), LOWER('\u039F\u03A3'), LOWER(NULL)$gql$)
            AS t(caps text, lower text, decomposed text, greek text, missing text)),
        'Unicode case conversion expands characters, handles titlecase, and preserves NFC inputs only';
    ASSERT (SELECT id = '1' FROM gql.query(g,
        $gql$MATCH (n) WHERE NOT (n.name || 'e\u0301') IS NORMALIZED
              RETURN GRAPH_ID(n) ORDER BY NORMALIZE(n.name) LIMIT 1$gql$)
        AS t(id gql.graphid)), 'normalization predicates bind before NOT and use scalar sort keys';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH (n) WHERE LOWER(n.name) = ''bob'' RETURN GRAPH_ID(n) ORDER BY UPPER(n.name)')
        AS t(id gql.graphid)), 'case conversion can use row properties in predicates and sort keys';
    ASSERT (SELECT rows = 2 AND bound = 0 FROM gql.query(g,
        $gql$MATCH (a) WHERE GRAPH_ID(a) = 1 OR GRAPH_ID(a) = 2
              OPTIONAL MATCH (a)-[:KNOWS]->(b) WHERE b.missing IS NOT NFD NORMALIZED
              RETURN COUNT(*), COUNT(b)$gql$)
        AS t(rows bigint, bound bigint)), 'normalization of missing input does not suppress optional fallback';
    ASSERT (SELECT rows = 0 FROM gql.query(g,
        'MATCH (n:Missing) WHERE $input_text IS NORMALIZED RETURN COUNT(*)', '{"input_text":42}') AS t(rows bigint)),
        'an empty match does not evaluate a strict normalization test';
    ASSERT (SELECT value = '"ok"'::jsonb FROM gql.query(NULL,
        'RETURN CASE WHEN TRUE THEN ''ok'' ELSE LEFT(''abc'', -1) END') AS t(value jsonb)),
        'a valid slice in an unselected branch does not evaluate its length';
    FOR source IN VALUES ('RETURN CASE WHEN TRUE THEN ''ok'' ELSE LOWER(TRUE) END AS v'),
                         ('RETURN CASE WHEN TRUE THEN ''ok'' ELSE ''a'' || 7 END AS v'),
                         ('RETURN CASE WHEN TRUE THEN ''ok'' ELSE LEFT(''abc'', ''1'') END AS v'),
                         ('RETURN CASE WHEN TRUE THEN 7 ELSE CHAR_LENGTH(CAST(NULL AS BOOLEAN)) END AS v'),
                         ('RETURN CASE WHEN TRUE THEN 7 ELSE CASE 42 WHEN IS NORMALIZED THEN 1 ELSE 2 END END AS v')
    LOOP
        BEGIN
            PERFORM FROM gql.query(NULL, source) AS t(v jsonb);
            RAISE EXCEPTION 'a statically invalid string operand was accepted: %', source;
        EXCEPTION WHEN datatype_mismatch THEN NULL;
        END;
    END LOOP;
    FOR source IN VALUES ($gql$RETURN CASE WHEN TRUE THEN '\u0000' ELSE 7 || '\u0000' END AS v$gql$),
                         ($gql$RETURN CASE WHEN TRUE THEN '\u0000' ELSE RIGHT('\u0000', TRUE) END AS v$gql$)
    LOOP
        BEGIN
            PERFORM FROM gql.query(NULL, source) AS t(v gql.property_scalar);
            RAISE EXCEPTION 'a statically invalid framed string expression was accepted: %', source;
        EXCEPTION WHEN datatype_mismatch THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (n:Missing) WHERE 42 IS NORMALIZED RETURN COUNT(*)') AS t(rows bigint);
        RAISE EXCEPTION 'an empty match hid a statically non-string normalization operand';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN NORMALIZE($input_text)', '{"input_text":42}') AS t(value text);
        RAISE EXCEPTION 'NORMALIZE accepted a number as a string';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN UPPER(42)') AS t(value text);
        RAISE EXCEPTION 'UPPER accepted a number as a string';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN NORMALIZE(''text'', ''NFC'')') AS t(value text);
        RAISE EXCEPTION 'NORMALIZE accepted a string literal as a normal form';
    EXCEPTION WHEN syntax_error THEN NULL;
    END;
END;
$$;
DO $$
DECLARE
    g constant text := 'query "graph';
    prefix constant text := repeat(chr(128578), 131071);
    accented constant text := repeat(chr(233), 65536);
    sharp_s constant text := repeat(chr(223), 65536);
    source text;
    payload text;
    probe text;
    detail text;
BEGIN
    ASSERT (SELECT literal_length = 131072 AND parameter_length = 131072 FROM gql.query(g,
        format($gql$RETURN CHAR_LENGTH('%s'), CHAR_LENGTH($maximum)$gql$,
               repeat($esc$\U01F642$esc$, 131072)),
        jsonb_build_object('maximum', prefix || chr(128578)))
        AS t(literal_length integer, parameter_length integer)),
        'both an escaped literal and a multibyte string parameter can reach the character limit';
    BEGIN
        PERFORM FROM gql.query(g, format($gql$RETURN '%s'$gql$, repeat('x', 131073))) AS t(value jsonb);
        RAISE EXCEPTION 'a string literal exceeded the character limit';
    EXCEPTION WHEN string_data_right_truncation THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN $oversize',
            jsonb_build_object('oversize', prefix || chr(128578) || ' ')) AS t(value jsonb);
        RAISE EXCEPTION 'a string parameter exceeded the character limit';
    EXCEPTION WHEN string_data_right_truncation THEN NULL;
    END;
    ASSERT (SELECT nfc = chr(233) AND hangul = chr(44032) AND nfd = 'e' || chr(769) || 'x'
                   AND absent IS NULL
            FROM gql.query(g,
                $gql$RETURN 'e' || '\u0301', '\u1100' || '\u1161', 'e\u0301' || 'x', NULL || 'x'$gql$)
            AS t(nfc text, hangul text, nfd text, absent text)),
        'NFC inputs compose across the join; unnormalized input and NULL keep their semantics';
    ASSERT (SELECT id = '1' FROM gql.query(g,
        $gql$MATCH (a WHERE a.name || '\u0301' = 'Ad\u00E1') RETURN GRAPH_ID(a)$gql$)
        AS t(id gql.graphid)), 'row-backed predicates use the same concatenation';
    ASSERT (SELECT exact = prefix || chr(233) AND spaces = exact FROM gql.query(g,
        $gql$RETURN $prefix || '\u0301', $prefix || '\u0301   '$gql$,
        jsonb_build_object('prefix', prefix || 'e')) AS t(exact text, spaces text)),
        'the limit is measured in Unicode characters after normalization; only the excess spaces are removed';
    ASSERT (SELECT plain IS NULL AND framed IS NULL AND normalized = 'éx'
            FROM gql.request(format($gql$
                RETURN '%s' || 'xy' || NULL AS plain,
                       '%s' || 'xy' || '\u0000' || NULL AS framed,
                       'e' || '\u0301' || 'x' AS normalized
            $gql$, prefix, prefix)) AS t(plain text, framed gql.property_scalar, normalized text)),
        'a null primary suppresses earlier operations in the same string expression';
    FOR source IN VALUES
        ($gql$RETURN CHAR_LENGTH(CASE WHEN 1 / 0 = 0 THEN 'a' ELSE 'b' END || NULL) AS n$gql$),
        ($gql$RETURN CHAR_LENGTH(NULL || CASE WHEN 1 / 0 = 0 THEN '\u0000a' ELSE '\u0000b' END) AS n$gql$)
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(n integer);
            RAISE EXCEPTION 'a NULL concatenation primary suppressed evaluation of the other primary: %', source;
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail || ': ' || source;
        END;
        ROLLBACK;
    END LOOP;
    FOR source IN VALUES
        (format($gql$RETURN ('%s' || 'xy') || NULL AS v$gql$, prefix)),
        (format($gql$RETURN NULL || ('%s' || 'xy') AS v$gql$, prefix)),
        (format($gql$RETURN '%s' || 'xy' || '' AS v$gql$, prefix)),
        (format($gql$RETURN '%1$s' || 'xy' || NULL AS v
                     ORDER BY ('%1$s' || 'xy') || NULL LIMIT 0$gql$, prefix))
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(v text);
            RAISE EXCEPTION 'a request suppressed a string overflow outside the NULL scope';
        EXCEPTION WHEN string_data_right_truncation THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - string data, right truncation', detail;
        END;
        ROLLBACK;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(NULL, format($gql$RETURN '%s' || 'xy' || NULL AS v$gql$, prefix))
            AS t(v text);
        RAISE EXCEPTION 'direct SQL changed its evaluation of string concatenation';
    EXCEPTION WHEN string_data_right_truncation THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, $gql$RETURN $prefix || 'x \u00A0'$gql$,
            jsonb_build_object('prefix', prefix)) AS t(value text);
        RAISE EXCEPTION 'concatenation silently lost non-truncating whitespace';
    EXCEPTION WHEN string_data_right_truncation THEN NULL;
    END;
    ASSERT (SELECT nfd = repeat('e' || chr(769), 65536)
                   AND upper_value = repeat('S', 131072)
        FROM gql.query(g, 'RETURN NORMALIZE($accented, NFD), UPPER($sharp_s)',
            jsonb_build_object('accented', accented, 'sharp_s', sharp_s || '   '))
        AS t(nfd text, upper_value text)),
        'normalization and case mapping measure the expanded result; UPPER may discard excess U+0020';
    FOR source, payload IN VALUES
        ('RETURN NORMALIZE($input, NFD)', accented || ' '),
        ('RETURN UPPER($input)', sharp_s || chr(160)),
        ('RETURN LOWER($input)', repeat(chr(304), 65537))
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, source, jsonb_build_object('input', payload)) AS t(value text);
            RAISE EXCEPTION '% silently lost an over-limit suffix', source;
        EXCEPTION WHEN string_data_right_truncation THEN NULL;
        END;
    END LOOP;
    FOR probe, source IN VALUES
        ('text concatenation', format($gql$'%s' || 'x \u00A0'$gql$, prefix)),
        ('framed concatenation', format($gql$'\u0000%s' || 'x'$gql$, prefix)),
        ('text normalization', format($gql$NORMALIZE('%s ', NFD)$gql$, accented)),
        ('framed normalization', format($gql$NORMALIZE('\u0000%s', NFD)$gql$, accented)),
        ('text uppercase', format($gql$UPPER('%s%s')$gql$, sharp_s, chr(160))),
        ('framed lowercase', format($gql$LOWER('\u0000%s')$gql$, repeat(chr(304), 65536)))
    LOOP
        source := 'RETURN CHAR_LENGTH(' || source || ') AS n';
        BEGIN
            PERFORM FROM gql.request(source) AS t(n integer);
            RAISE EXCEPTION 'a request accepted an over-limit result: %', probe;
        EXCEPTION WHEN string_data_right_truncation THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - string data, right truncation', probe || ': ' || detail;
        END;
        ROLLBACK;
        BEGIN
            PERFORM FROM gql.query(NULL, source) AS t(n integer);
            RAISE EXCEPTION 'a direct query accepted an over-limit result: %', probe;
        EXCEPTION WHEN string_data_right_truncation THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = '', probe || ': ' || detail;
        END;
    END LOOP;
END;
$$;
DO $$
DECLARE
    g constant text := 'query "graph';
    source text;
    detail text;
BEGIN
    ASSERT (SELECT prefix IS NULL AND suffix IS NULL AND oversize = 'é'
            FROM gql.query(g, 'RETURN LEFT(NULL, -1), RIGHT(''abc'', NULL), LEFT(''é'', 1.5)')
            AS t(prefix text, suffix text, oversize text)),
        'NULL precedes the negative length check, and oversize is measured in characters';
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH (n) WHERE RIGHT(n.name, $`count` + 1) = ''da''
         RETURN GRAPH_ID(n) ORDER BY LEFT(n.name, $`count`)', '{"count":1}') AS t(id gql.graphid)),
        'substring operands can use properties and computed lengths in comparisons and sort keys';
    ASSERT (SELECT n = 0 FROM gql.query(g,
        'MATCH (n:Missing) WHERE RIGHT(''x'', -1) = ''x'' RETURN COUNT(*)') AS t(n bigint)),
        'substring is not evaluated against absent candidates';
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN RIGHT('''', -0.5)') AS t(value text);
        RAISE EXCEPTION 'a negative substring length was accepted';
    EXCEPTION WHEN substring_error THEN NULL;
    END;
    FOR source IN VALUES ($gql$RETURN CHAR_LENGTH(LEFT('abc', -1)) AS n$gql$),
                         ($gql$RETURN CHAR_LENGTH(RIGHT('\u0000x', -0.5)) AS n$gql$)
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(n integer);
            RAISE EXCEPTION 'a request accepted a negative substring length: %', source;
        EXCEPTION WHEN substring_error THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - substring error', detail || ': ' || source;
        END;
        ROLLBACK;
        BEGIN
            PERFORM FROM gql.query(NULL, source) AS t(n integer);
            RAISE EXCEPTION 'a direct query accepted a negative substring length: %', source;
        EXCEPTION WHEN substring_error THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = '', detail || ': ' || source;
        END;
    END LOOP;
    ASSERT (SELECT missing IS NULL AND skipped = 'ok'
        FROM gql.request($gql$RETURN LEFT(NULL, -1) AS missing,
            CASE WHEN FALSE THEN RIGHT('x', -1) ELSE 'ok' END AS skipped$gql$)
        AS t(missing text, skipped text)), 'NULL propagation and skipped branches keep their existing results';
    FOR source IN VALUES
        ($gql$RETURN CHAR_LENGTH(LEFT(CASE WHEN 1 / 0 = 0 THEN 'a' ELSE 'b' END, NULLIF(1,1))) AS n$gql$),
        ($gql$RETURN CHAR_LENGTH(RIGHT(CASE WHEN 1 / 0 = 0 THEN '\u0000a' ELSE '\u0000b' END, NULLIF(1,1))) AS n$gql$),
        ($gql$RETURN CHAR_LENGTH(LEFT(NULL, CASE WHEN 1 / 0 = 0 THEN 1 ELSE 2 END)) AS n$gql$),
        ($gql$
            RETURN CHAR_LENGTH(CASE
                WHEN EXISTS { RETURN RIGHT(CASE WHEN 1 / 0 = 0 THEN 'a' ELSE 'b' END, NULLIF(1,1)) AS t LIMIT 0 }
                THEN 'yes' ELSE 'no' END) AS n
        $gql$)
    LOOP
        BEGIN
            PERFORM FROM gql.request(source) AS t(n integer);
            RAISE EXCEPTION 'a NULL slice operand suppressed evaluation: %', source;
        EXCEPTION WHEN division_by_zero THEN
            GET STACKED DIAGNOSTICS detail = PG_EXCEPTION_DETAIL;
            ASSERT detail = 'Status: error: data exception - division by zero', detail || ': ' || source;
        END;
        ROLLBACK;
    END LOOP;
    ASSERT (SELECT n IS NULL FROM gql.query(NULL,
        $gql$RETURN CHAR_LENGTH(LEFT(CASE WHEN 1 / 0 = 0 THEN 'a' ELSE 'b' END, NULL)) AS n$gql$)
        AS t(n integer)), 'direct SQL retains strict slice evaluation';
    ASSERT (SELECT prefix = 'é' AND suffix = '猫' AND subunit = '' AND clipped = 'é猫'
        FROM gql.request($gql$RETURN LEFT('é猫', 1.75) AS prefix,
            RIGHT('é猫', 1.9999999999999998E0) AS suffix,
            RIGHT('é猫', 0.75) AS subunit, LEFT('é猫', 2.25) AS clipped$gql$)
        AS t(prefix text, suffix text, subunit text, clipped text)),
        'requests keep whole character positions, even for binary64 immediately below an integer';
    ASSERT (SELECT (gql.unpack_property_scalar(prefix)).utf8 = decode('00e78cab', 'hex')
               AND (gql.unpack_property_scalar(suffix)).utf8 = decode('e78cab41', 'hex')
        FROM gql.request($gql$RETURN LEFT('\u0000猫A', 2.75) AS prefix,
            RIGHT('\u0000猫A', $length) AS suffix$gql$,
            ARRAY[ROW('length', gql.pack_property_scalar(2.9999999999999996::double precision))::gql.parameter])
        AS t(prefix gql.property_scalar, suffix gql.property_scalar)),
        'fractional slicing also counts framed UTF-8 code points, including NUL';
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN LEFT(''abc'', 2.5)') AS t(value text);
        RAISE EXCEPTION 'a fractional substring length within the string was accepted';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN LEFT(''abc'', ''1'')') AS t(value text);
        RAISE EXCEPTION 'a nonnumeric substring length was accepted';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
END;
$$;
DO $$
DECLARE
    g text := 'query "graph';
    source text;
BEGIN
    ASSERT ARRAY(SELECT s FROM gql.query(g, 'RETURN DISTINCT $prefix || '' row'' AS s', '{"prefix":"one"}')
        AS t(s text)) = ARRAY['one row'], 'standalone RETURN is independent of graph cardinality';
    ASSERT (SELECT value = 7 AND flag = 'true'::jsonb AND missing IS NULL
        FROM gql.query(g, 'RETURN CAST(7 AS INTEGER) AS answer, TRUE AS flag, NULL AS missing')
        AS t(value int, flag jsonb, missing jsonb));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, 'RETURN COUNT(*) AS n OFFSET 1') AS t(n bigint));
    ASSERT (SELECT n = 1 FROM gql.query(g, 'RETURN COUNT(*) AS n ORDER BY COUNT(1)') AS t(n bigint));
    ASSERT (SELECT answer = 7 AND present AND NOT absent
        FROM gql.query(NULL, $gql$
            { RETURN CAST($n AS INTEGER) AS answer,
                     EXISTS { RETURN TRUE AS witness } AS present,
                     EXISTS { LIMIT 0 RETURN TRUE AS witness } AS absent }
        $gql$, '{"n":7}') AS t(answer int, present boolean, absent boolean)),
        'omitting the initial graph preserves the unit table through ambient queries';
    ASSERT EXISTS (SELECT FROM gql.query(NULL,
        'SELECT n FROM ./`query "graph` MATCH (n)')
        AS t(n gql.node_value)), 'an explicit SELECT graph does not need an ambient graph';
    ASSERT (SELECT value = '7'::jsonb FROM gql.query(NULL,
        'SELECT k AS answer FROM { SELECT 7 AS k }') AS t(value jsonb)),
        'a graph-independent nested SELECT does not need an ambient graph';
    FOREACH source IN ARRAY ARRAY[
        'MATCH (n) RETURN n',
        'MATCH ()-[]->{1,2}() RETURN 1 AS answer',
        'LIMIT 0 MATCH (n) RETURN n',
        'RETURN EXISTS { () } AS present',
        'RETURN CASE WHEN FALSE THEN EXISTS { () } ELSE FALSE END AS present',
        'SELECT k AS answer FROM CURRENT_GRAPH { RETURN 7 AS k }'
    ] LOOP
        BEGIN
            PERFORM FROM gql.query(NULL, source) AS t(value jsonb);
            RAISE EXCEPTION 'a graph-dependent query was accepted with no working graph: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN 7 AS answer ORDER BY COUNT(*)') AS t(value jsonb);
        RAISE EXCEPTION 'standalone RETURN allowed ORDER BY to introduce aggregation';
    EXCEPTION WHEN grouping_error THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(NULL, 'RETURN n AS item LIMIT 0') AS t(item gql.node_value);
        RAISE EXCEPTION 'an empty terminal page bypassed standalone binding validation';
    EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
    END;
    ASSERT (SELECT id = '1' AND rows = 2 FROM gql.query(g,
        'MATCH p = (a)-[:KNOWS]->(b)
         MATCH (b)-[:BACK]->(c WHERE GRAPH_ID(c) = GRAPH_ID(a))
         WHERE PATH_LENGTH(p) = 1 RETURN GRAPH_ID(c), COUNT(*)') AS t(id gql.graphid, rows bigint));
    ASSERT (SELECT rows = 4 FROM gql.query(g,
        'MATCH (a)-[:KNOWS]->(b)
         MATCH DIFFERENT EDGES (a)-[:KNOWS]->(b), (a)-[:KNOWS]->(b)
         RETURN COUNT(*)') AS t(rows bigint)), 'edge uniqueness is local to the second clause';
    ASSERT (SELECT rows = 0 FROM gql.query(g,
        'MATCH (a:Missing) MATCH (b) RETURN COUNT(*)') AS t(rows bigint));
    ASSERT (SELECT rows = 1 FROM gql.query(g,
        'MATCH ()-[:KNOWS]->(b) MATCH (b)-[:BACK]->() LIMIT 1 RETURN COUNT(*)')
        AS t(rows bigint));
    ASSERT (SELECT rows = 3 FROM gql.query(g,
        repeat('MATCH (n) ', 5) || 'RETURN COUNT(*)') AS t(rows bigint));
    BEGIN
        PERFORM FROM gql.query(g, repeat('MATCH (n) ', 129) || 'RETURN COUNT(*)') AS t(rows bigint);
        RAISE EXCEPTION 'a MATCH chain exceeded the query-wide pattern bound';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    FOR source IN VALUES
        ('MATCH (a) WHERE GRAPH_ID(b) = 1 MATCH (b) RETURN GRAPH_ID(a)'),
        ('MATCH (a WHERE GRAPH_ID(b) = 1) MATCH (b) RETURN GRAPH_ID(a)'),
        ('MATCH (a) WHERE PATH_LENGTH(p) = 1 MATCH p = (a)->(b) RETURN GRAPH_ID(a)'),
        ('MATCH (a) WHERE CASE WHEN 1 = 0 THEN b.age ELSE a.age END > 0
         MATCH (b) RETURN GRAPH_ID(a)'),
        ('MATCH (a) WHERE CASE WHEN TRUE THEN TRUE ELSE b.truth END
         MATCH (b) RETURN GRAPH_ID(a)'),
        ('MATCH (a) WHERE GRAPH_ID(b) = 1 IS FALSE MATCH (b) RETURN GRAPH_ID(a)'),
        ('MATCH (a) WHERE PATH_LENGTH(p) + 1 = 2 MATCH p = (a)->(b) RETURN GRAPH_ID(a)'),
        ('MATCH (a) ORDER BY GRAPH_ID(b) MATCH (b) RETURN GRAPH_ID(a)'),
        ('MATCH (a) ORDER BY PATH_LENGTH(p) MATCH p = (b) RETURN GRAPH_ID(a)'),
        ('MATCH (part = (a)) ORDER BY PATH_LENGTH(part) MATCH (a) RETURN GRAPH_ID(a)'),
        ('MATCH (a) ORDER BY CASE WHEN 1 = 0 THEN b.age ELSE a.age END LIMIT 0
         MATCH (b) RETURN GRAPH_ID(a)'),
        ('MATCH (a) ORDER BY 1 + PATH_LENGTH(p) MATCH p = (b) RETURN GRAPH_ID(a)'),
        ('MATCH (part = (a)) ORDER BY 1 + PATH_LENGTH(part) MATCH (a) RETURN GRAPH_ID(a)'),
        ('MATCH (a) ORDER BY GRAPH_ID(id) + 1 MATCH (a) RETURN GRAPH_ID(a) AS id')
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(id gql.graphid);
            RAISE EXCEPTION 'a MATCH chain accepted an out-of-scope variable: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
        END;
    END LOOP;
    FOR source IN VALUES
        ('OPTIONAL MATCH (a)-[]->{1}(b) MATCH (b) RETURN GRAPH_ID(a)'),
        ('MATCH (a) OPTIONAL MATCH ANY (a)->(b) MATCH (b) RETURN GRAPH_ID(a)'),
        ('MATCH (a) OPTIONAL MATCH (a)-[]->{1}(b) RETURN GRAPH_ID(a)'),
        ('MATCH (a) MATCH (a)-[]->{1}(b) RETURN GRAPH_ID(a)'),
        ('MATCH ANY (a)->(b) MATCH (b) RETURN GRAPH_ID(a)'),
        ('MATCH (a) ORDER BY GRAPH_ID(a) LIMIT 1 MATCH (a)-[]->{1}(b) RETURN GRAPH_ID(a)'),
        ('MATCH (a) ORDER BY COUNT(*) MATCH (b) RETURN GRAPH_ID(a)')
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(id gql.graphid);
            RAISE EXCEPTION 'an unsupported MATCH chain was accepted: %', source;
        EXCEPTION WHEN feature_not_supported THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.execute(g, 'MATCH (a) MATCH (b) DELETE a RETURN GRAPH_ID(a)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'a write accepted a MATCH chain';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
END;
$$;
DO $$
DECLARE g text := 'query "graph';
BEGIN
    ASSERT (SELECT n = 3 FROM gql.query(g,
        'MATCH (n) WHERE UNKNOWN IS UNKNOWN AND TRUE IS NOT FALSE RETURN COUNT(*)') AS t(n bigint));
    ASSERT (SELECT n = 1 FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 2 IS TRUE RETURN COUNT(*)') AS t(n bigint)),
        'a truth test wraps the typed comparison, not its right operand';
    ASSERT (SELECT n = 2 FROM gql.query(g,
        'MATCH (n) WHERE NOT n.truth IS TRUE AND (NOT n.truth) IS UNKNOWN RETURN COUNT(*)')
        AS t(n bigint)), 'an unparenthesized truth test binds before NOT';
    ASSERT (SELECT n = 2 FROM gql.query(g,
        'MATCH (n) WHERE CASE WHEN n.truth = TRUE IS UNKNOWN THEN TRUE ELSE FALSE END IS TRUE
         RETURN COUNT(*)') AS t(n bigint)), 'truth tests work within a searched CASE';
    ASSERT (SELECT n = 2 AND bound = 2 FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         OPTIONAL MATCH (a)-[:KNOWS]->(b) WHERE (a.truth OR b.missing) IS UNKNOWN
         RETURN COUNT(*), COUNT(b)') AS t(n bigint, bound bigint)),
        'testing for unknown can qualify every parallel candidate without fallback';
    ASSERT (SELECT n = 0 FROM gql.query(g,
        'MATCH p = (n:Missing) WHERE (PATH_LENGTH(p) / PATH_LENGTH(p) > 0) IS UNKNOWN RETURN COUNT(*)')
        AS t(n bigint)), 'an empty match does not evaluate the tested condition';
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH p = ()-[]->{1,2}() WHERE PATH_LENGTH(p) = 1 IS TRUE RETURN COUNT(*)') AS t(n bigint);
        RAISE EXCEPTION 'a truth test was accepted for a quantified pattern';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
END;
$$;
DO $$
DECLARE
    g text := 'query "graph';
    source text;
    page_case record;
    page_params jsonb := jsonb_build_object('negative', -1, 'empty', NULL, 'wrong', true,
                                           'long', repeat('x', 131073));
BEGIN
    ASSERT (SELECT n = 7 FROM gql.query(g,
        'ORDER BY $key + 1 DESC, CAST(8 AS INTEGER) SKIP $`skip` LIMIT $take
         RETURN CAST(7 AS INTEGER) AS n', '{"key":2,"skip":0,"take":1}') AS t(n int));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'LIMIT 0 RETURN 1 / 0 AS answer') AS t(value numeric)),
        'RETURN cannot evaluate a scalar on an eliminated unit row';
    ASSERT (SELECT n = 0 FROM gql.query(g,
        'OFFSET 1 RETURN COUNT(*)') AS t(n bigint));
    ASSERT (SELECT n = 0 FROM gql.query(g,
        'LIMIT $zero ORDER BY 1 / 0 OPTIONAL MATCH (x) RETURN COUNT(*)',
        '{"zero":0}') AS t(n bigint)),
        'a later leading sort must not evaluate on a discarded seed';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'SELECT n FROM CURRENT_GRAPH { OFFSET 1 ORDER BY 1 / 0 MATCH (n) RETURN n }')
        AS t(n gql.node_value)), 'an uncorrelated subquery must not evaluate a discarded seed either';
    BEGIN
        PERFORM FROM gql.query(g, 'ORDER BY 1 / 0 LIMIT 1 LIMIT 0 RETURN COUNT(*)') AS t(n bigint);
        RAISE EXCEPTION 'a later leading LIMIT 0 hid an earlier sort-key error';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    FOR source IN VALUES
        ('ORDER BY 1 / 0 RETURN missing AS answer'),
        ('ORDER BY 1 / 0 RETURN EXISTS { () } AS answer')
    LOOP
        BEGIN
            PERFORM FROM gql.query(NULL, source) AS t(answer boolean);
            RAISE EXCEPTION 'a leading sort accepted an invalid query: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
        END;
    END LOOP;
    FOR page_case IN SELECT * FROM (VALUES
        (NULL::text, 'LIMIT $negative RETURN missing AS answer'),
        (NULL::text, 'LIMIT $negative MATCH (n) RETURN n AS answer'),
        (NULL::text, 'RETURN missing AS answer OFFSET $empty'),
        (NULL::text, 'LIMIT $long RETURN missing AS answer'),
        (NULL::text, 'LIMIT 9223372036854775808 RETURN missing AS answer'),
        (NULL::text, 'RETURN EXISTS { LIMIT $negative RETURN missing AS v } AS answer'),
        (NULL::text, 'RETURN EXISTS { LIMIT 0x8000_0000_0000_0000 RETURN missing AS v } AS answer'),
        (g, 'MATCH (n) LIMIT $wrong MATCH (m) RETURN missing AS answer'),
        (g, 'MATCH (n) OFFSET $empty RETURN missing AS answer')
    ) AS cases(graph, source)
    LOOP
        BEGIN
            PERFORM FROM gql.query(page_case.graph, page_case.source, page_params) AS t(answer boolean);
            RAISE EXCEPTION 'a bad count hid a request annotation error: %', page_case.source;
        EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(NULL, 'LIMIT $long RETURN 1 AS answer', page_params) AS t(answer jsonb);
        RAISE EXCEPTION 'a string of excessive length was not rejected by the page count type check';
    EXCEPTION WHEN SQLSTATE '22G03' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(NULL, 'RETURN $long AS answer', page_params) AS t(answer jsonb);
        RAISE EXCEPTION 'a string projection no longer checked the string length';
    EXCEPTION WHEN string_data_right_truncation THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (a) LIMIT 0 ORDER BY CASE WHEN FALSE THEN b.age ELSE a.age END
             MATCH (b) RETURN b') AS t(b gql.node_value);
        RAISE EXCEPTION 'a later paging stage saw a binding introduced by the next MATCH';
    EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
    END;
    ASSERT (SELECT n = 0 FROM gql.query(g,
        'LIMIT 0 MATCH ()-[:KNOWS]->() RETURN COUNT(*)') AS t(n bigint));
    ASSERT (SELECT n = 0 FROM gql.query(g,
        'LIMIT 0 MATCH (x) WHERE CAST(x.age AS INTEGER) > 0 RETURN COUNT(*)') AS t(n bigint)),
        'an empty initial page must not cast properties in a match predicate';
    ASSERT (SELECT n = 2 FROM gql.query(g,
        'LIMIT 1 OPTIONAL MATCH ()-[:KNOWS]->() RETURN COUNT(*)') AS t(n bigint)),
        'the initial limit is not a limit on matches';
    ASSERT (SELECT n = 1 AND bound = 0 FROM gql.query(g,
        'ORDER BY TRUE OPTIONAL MATCH (x:Missing) RETURN COUNT(*), COUNT(x)')
        AS t(n bigint, bound bigint));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'OFFSET 1 OPTIONAL MATCH (x:Missing) RETURN *') AS t(x gql.node_value)),
        'a missing input row cannot produce an optional fallback';
    ASSERT (SELECT n = 0 FROM gql.query(g,
        'LIMIT 0 OPTIONAL MATCH (x) LIMIT 1 MATCH (y) RETURN COUNT(*)') AS t(n bigint)),
        'an initial page is independent of intervening pages';
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'ORDER BY 99 LIMIT 1 MATCH (x) ORDER BY GRAPH_ID(x) LIMIT 2
         MATCH (x) RETURN GRAPH_ID(x) AS id ORDER BY id LIMIT 1') AS t(id gql.graphid));
    FOR source IN VALUES
        ('ORDER BY GRAPH_ID(n) LIMIT 0 MATCH (n) RETURN COUNT(*)'),
        ('ORDER BY PATH_LENGTH(p) MATCH p = ()->() RETURN COUNT(*)'),
        ('ORDER BY CAST(n.age AS INTEGER) + 1 MATCH (n) RETURN COUNT(*)'),
        ('ORDER BY later RETURN COUNT(*) AS later')
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(n bigint);
            RAISE EXCEPTION 'a leading sort accepted an out-of-scope name: %', source;
        EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(g, 'ORDER BY COUNT(*) RETURN COUNT(*)') AS t(n bigint);
        RAISE EXCEPTION 'a leading sort accepted an aggregate';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'ORDER BY CAST(1.5 AS INTEGER) MATCH (x:Missing) RETURN COUNT(*)')
            AS t(n bigint);
        RAISE EXCEPTION 'a leading page hid an invalid key';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'OFFSET $`skip` RETURN COUNT(*)', '{"skip":-1}') AS t(n bigint);
        RAISE EXCEPTION 'a leading page accepted a negative offset';
    EXCEPTION WHEN SQLSTATE '22G02' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'ORDER BY $missing LIMIT 0 RETURN COUNT(*)') AS t(n bigint);
        RAISE EXCEPTION 'a leading page hid a missing parameter';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'LIMIT 0 RETURN 7') AS t(n int);
        RAISE EXCEPTION 'a missing input row bypassed result type validation';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    FOR source IN VALUES ('LIMIT 1 INSERT (:New)'), ('LIMIT 0 MATCH (x) DELETE x')
    LOOP
        BEGIN
            PERFORM FROM gql.execute(g, source) AS t(n bigint);
            RAISE EXCEPTION 'a leading page accepted a write: %', source;
        EXCEPTION WHEN feature_not_supported THEN NULL;
        END;
    END LOOP;
END;
$$;
DO $$
DECLARE
    g text := 'query "graph';
    invalid text;
BEGIN
    ASSERT (SELECT adjusted_age = 60 AND text_value = 'Ada!' AND active
        FROM gql.query(g,
            'MATCH (a)-[e:KNOWS]->(b)
             WHERE GRAPH_ID(e) = 4
             RETURN a.age + b.age - 10 AS adjusted_age,
                    a.name || $suffix AS text_value, a.age < b.age AS active', '{"suffix":"!"}')
        AS t(adjusted_age numeric, text_value text, active boolean)),
        'singleton scalar expressions use the values from the same matched row';
    ASSERT (SELECT present = 3 AND missing = 0 AND total = 73 FROM gql.query(g,
        'MATCH (n) RETURN COUNT(1) AS present, COUNT(n.missing || ''!'') AS missing,
                          SUM(CASE WHEN n.age > 0 THEN n.age + 1 ELSE 1 END + 0) AS total')
        AS t(present bigint, missing bigint, total numeric));
    ASSERT (SELECT NOT least_bool AND greatest_bool AND least_text = 'Z' AND greatest_text = 'a'
                   AND total = 18014398509481986 AND mean = 2
        FROM gql.query(g, $gql$
            MATCH (n)
            RETURN MIN(DISTINCT CASE WHEN n.age > 0 THEN TRUE ELSE FALSE END) AS least_bool,
                   MAX(COALESCE(NULLIF(FALSE, FALSE), n.age > 0)) AS greatest_bool,
                   MIN(CASE WHEN n.age > 0 THEN 'Z' ELSE 'a' END) AS least_text,
                   MAX(COALESCE(NULL, CASE WHEN n.age > 0 THEN 'Z' ELSE 'a' END)) AS greatest_text,
                   SUM(CASE WHEN n.age > 0 THEN 9007199254740993 ELSE 0 END) AS total,
                   AVG(CASE 3 WHEN 3 THEN NULLIF(2, 1) END) AS mean
        $gql$) AS t(least_bool boolean, greatest_bool boolean, least_text text, greatest_text text,
                    total numeric, mean numeric)),
        'set functions infer conditional result types before comparing or summing values';
    ASSERT (SELECT least_bool IS NULL AND greatest_bool IS NULL
        FROM gql.query(g,
            'OPTIONAL MATCH (n:Missing)
             RETURN MIN(CASE WHEN n.age > 0 THEN TRUE END) AS lo, MAX(n.age > 0) AS hi')
        AS t(least_bool boolean, greatest_bool boolean)),
        'Boolean extrema return null when all operands are null';
    ASSERT (SELECT n = 1 AND value = '"fallback"'::jsonb FROM gql.query(g,
        'OPTIONAL MATCH (x:Missing)
         RETURN CASE WHEN x.age IS NULL THEN ''fallback'' ELSE x.age END AS answer, COUNT(1) AS n')
        AS t(value jsonb, n bigint)), 'a fallback row still evaluates scalar expressions';
    ASSERT (SELECT n = 0 FROM gql.query(g,
        'LIMIT 0 OPTIONAL MATCH (x:Missing) RETURN COUNT(1 / 0) AS n') AS t(n bigint)),
        'a missing input row cannot evaluate a constant aggregate argument';
    ASSERT (SELECT value = 31 FROM gql.query(g,
        'MATCH (n) ORDER BY GRAPH_ID(n) LIMIT 1 RETURN CAST(n.age AS INTEGER) + 1 AS answer')
        AS t(value numeric)), 'RETURN evaluates only after the input page';
    ASSERT (SELECT value = 41 FROM gql.query(g,
        'MATCH (n) ORDER BY n.age + 1 DESC LIMIT 1 RETURN n.age + 1 AS answer ORDER BY answer')
        AS t(value numeric));
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n) ORDER BY CAST(n.age AS INTEGER) + 1 LIMIT 1 RETURN GRAPH_ID(n)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'input paging hid an invalid compound sort key';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    ASSERT (SELECT value = 41 FROM gql.query(g,
        'MATCH (n) RETURN n.age + 1 AS answer ORDER BY n.age * 2 DESC LIMIT 1')
        AS t(value numeric)), 'terminal hidden order keys can be scalar expressions';
    ASSERT (SELECT n = 2 FROM gql.query(g,
        'MATCH (n) RETURN COUNT(*) AS n GROUP BY n.age > 0 ORDER BY n DESC LIMIT 1')
        AS t(n bigint)), 'the hidden group key must separate positive and negative ages';
    ASSERT (SELECT value = 30 FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 1
         RETURN CASE WHEN n.age < 0 THEN 1 / 0 ELSE n.age END + 0 AS answer')
        AS t(value numeric)), 'a discarded CASE branch cannot raise a scalar error';
    ASSERT (SELECT picked = '7'::jsonb AND unequal = '"x"'::jsonb AND null_left IS NULL AND equal IS NULL
        FROM gql.query(g, 'RETURN COALESCE(NULL, NULLIF(5, 5), 7, 1 / 0),
                                  NULLIF(''x'', NULL), NULLIF(NULL, 5), NULLIF(5, 5.0)')
        AS t(picked jsonb, unequal jsonb, null_left jsonb, equal jsonb)),
        'CASE abbreviations handle unknown equality, numeric equality and lazy fallback';
    ASSERT (SELECT id = '2' AND picked = '40'::jsonb FROM gql.query(g,
        'MATCH (n) WHERE COALESCE(n.null_value, n.age) >= 40
         RETURN GRAPH_ID(n), COALESCE(n.age, CAST(n.name AS INTEGER))')
        AS t(id gql.graphid, picked jsonb)),
        'COALESCE treats absent properties as NULL but does not cast an unused fallback';
    ASSERT (SELECT array_agg(band ORDER BY id) = ARRAY['"adult"', '"senior"', '"other"']::jsonb[]
        FROM gql.query(g,
            'MATCH (n) RETURN GRAPH_ID(n),
                 CASE n.age WHEN >= 20 + 20 THEN ''senior'' WHEN 30, 31 THEN ''adult'' ELSE ''other'' END')
        AS t(id gql.graphid, band jsonb)),
        'simple CASE uses ordered tests and a list of alternative equality operands';
    ASSERT (SELECT null_match = '2'::jsonb AND no_match IS NULL AND normalization = '3'::jsonb
        FROM gql.query(g, $gql$
            RETURN CASE NULL WHEN NULL THEN 1 WHEN IS NULL THEN 2 END,
                   CASE 5 WHEN 6 THEN 1 END,
                   CASE 'e\u0301' WHEN IS NOT NFC NORMALIZED THEN 3 END
        $gql$) AS t(null_match jsonb, no_match jsonb, normalization jsonb)),
        'simple CASE has implicit ELSE NULL, ordinary equality, and null and normalization tests';
    ASSERT (SELECT chosen = '"yes"'::jsonb AND skipped = '7'::jsonb FROM gql.query(g,
        'RETURN CASE 2 WHEN 2 THEN CASE ''a'' WHEN ''a'' THEN ''yes'' END
                       WHEN = CAST(1 / 0 AS INTEGER) THEN ''never'' END,
                CASE WHEN TRUE THEN 7 ELSE CASE CAST(1 / 0 AS INTEGER) WHEN 0 THEN 1 END END')
        AS t(chosen jsonb, skipped jsonb)),
        'the first matching WHEN wins and nested CASE selectors stay lazy';
    BEGIN
        PERFORM FROM gql.query(g, 'RETURN COALESCE(NULL, 1 / 0)') AS t(value jsonb);
        RAISE EXCEPTION 'a required COALESCE fallback hid its evaluation error';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    FOR invalid IN VALUES ('RETURN COALESCE(1)'), ('RETURN NULLIF(1, 2, 3)')
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, invalid) AS t(value jsonb);
            RAISE EXCEPTION 'CASE abbreviation accepted invalid arity: %', invalid;
        EXCEPTION WHEN syntax_error THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (x:Missing) RETURN later.age + 1 AS answer') AS t(value numeric);
        RAISE EXCEPTION 'a row expression resolved an unbound name';
    EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (x:Missing) RETURN $missing + 1 AS answer') AS t(value numeric);
        RAISE EXCEPTION 'an empty match bypassed parameter validation';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
END;
$$;
DO $$
DECLARE g text := 'query "graph';
BEGIN
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[4,5]::bigint[]
        FROM gql.query(g,
            'MATCH p = (a)-[e:KNOWS]->(b)
             WHERE (a.age + $delta) <= b.age AND PATH_LENGTH(p) + 1 = 2
               AND $name = a.name || b.name
             RETURN GRAPH_ID(e)', '{"delta":10,"name":"AdaBob"}') AS t(id gql.graphid)),
        'compound comparisons use the same path and preserve parallel edges';
    ASSERT (SELECT rows = 2 FROM gql.query(g,
        'MATCH DIFFERENT EDGES (a)-[e:KNOWS]->(b), (a)-[f:KNOWS]->(b)
         WHERE 1 / (GRAPH_ID(e) - GRAPH_ID(f)) <> 0 RETURN COUNT(*)') AS t(rows bigint)),
        'compound WHERE must not evaluate candidates that repeat an edge';
    ASSERT (SELECT id = '3' FROM gql.query(g,
        'MATCH (n) WHERE (CASE WHEN n.age < 0 THEN n.name
                              ELSE n.name || ''!'' END) = ''Eve''
          AND (CASE WHEN n.age < 0 THEN n.missing ELSE CAST(n.age AS INTEGER) END) IS NULL
         RETURN GRAPH_ID(n)') AS t(id gql.graphid)),
        'a CASE branch can return a missing value without casting an unused expression';
    ASSERT (SELECT num_nonnulls(a, b, hops) = 0 FROM gql.query(g,
        'OPTIONAL MATCH p = (a)-[:KNOWS]->(b)
         WHERE a.missing + 1 > 0 OR a.age + b.age > 99
         RETURN GRAPH_ID(a), GRAPH_ID(b), PATH_LENGTH(p)')
        AS t(a gql.graphid, b gql.graphid, hops integer)),
        'unknown WHERE is rejected before optional NULL extension';
    ASSERT (SELECT n = 0 FROM gql.query(g,
        'LIMIT 0 OPTIONAL MATCH (x) WHERE 1 / 0 > 0 RETURN COUNT(*)') AS t(n bigint)),
        'an empty input must not evaluate a constant comparison or seed an optional match';
    ASSERT (SELECT n = 0 FROM gql.query(g,
        'MATCH p = (n:Missing) WHERE PATH_LENGTH(p) / PATH_LENGTH(p) > 0 RETURN COUNT(*)')
        AS t(n bigint)), 'a path-dependent expression can compile to a constant on fixed patterns';
    ASSERT (SELECT n = 1 AND bound = 0 FROM gql.query(g,
        'OPTIONAL MATCH (n:Missing) WHERE 1 / 0 > 0 RETURN COUNT(*), COUNT(n)')
        AS t(n bigint, bound bigint)), 'a constant comparison must not evaluate an empty matching bag';
    ASSERT (SELECT n = 3 FROM gql.query(g,
        'MATCH (n) WHERE TRUE RETURN COUNT(*)') AS t(n bigint));
    ASSERT (SELECT n = 0 FROM gql.query(g,
        'MATCH (n) WHERE NOT UNKNOWN OR FALSE RETURN COUNT(*)') AS t(n bigint)),
        'negating unknown must not turn it into true';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH (a)-[:KNOWS]->(n) WHERE (n.truth AND $include) AND NOT (a.age + 0 > n.age)
         RETURN DISTINCT GRAPH_ID(n)', '{"include":true}') AS t(id gql.graphid)),
        'Boolean properties and parameters compose with existing comparisons';
    ASSERT (SELECT n = 3 AND bound = 0 FROM gql.query(g,
        'MATCH (a) OPTIONAL MATCH (b) WHERE CAST(b.truth AS BOOLEAN) AND $include
         RETURN COUNT(*), COUNT(b)', '{"include":null}') AS t(n bigint, bound bigint)),
        'unknown Boolean parameters cause one optional miss per input';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH (n) WHERE CASE WHEN n.truth THEN TRUE ELSE UNKNOWN END RETURN GRAPH_ID(n)')
        AS t(id gql.graphid)),
        'a searched CASE can supply the condition itself';
    ASSERT (SELECT n = 1 AND bound = 0 FROM gql.query(g,
        'OPTIONAL MATCH (n:Missing) WHERE CAST(n.name AS BOOLEAN) RETURN COUNT(*), COUNT(n)')
        AS t(n bigint, bound bigint)), 'a missing candidate must not evaluate a Boolean conversion';
    BEGIN
        PERFORM FROM gql.query(g, 'OPTIONAL MATCH (n) WHERE n.name RETURN COUNT(*)') AS t(n bigint);
        RAISE EXCEPTION 'a non-Boolean property was accepted as an optional condition';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH p = ()-[]->{1,2}() WHERE TRUE RETURN COUNT(*)') AS t(n bigint);
        RAISE EXCEPTION 'a Boolean value condition was accepted for a quantified pattern';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (n) WHERE 1 / 0 > 0 RETURN COUNT(*)') AS t(n bigint);
        RAISE EXCEPTION 'a constant comparison failed to evaluate on an existing candidate';
    EXCEPTION WHEN division_by_zero THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'OPTIONAL MATCH (x) WHERE CAST(x.age AS INTEGER) + 1 > 0 RETURN GRAPH_ID(x)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'optional fallback masked an error on a qualified candidate';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (x:Missing) WHERE x.age + $missing > 0 RETURN GRAPH_ID(x)') AS t(id gql.graphid);
        RAISE EXCEPTION 'an empty match bypassed predicate parameter validation';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (x) WHERE CASE WHEN 1 = 0 THEN missing.age ELSE x.age END > 0 RETURN GRAPH_ID(x)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'a skipped CASE branch bypassed predicate name resolution';
    EXCEPTION WHEN SQLSTATE '42000' THEN ASSERT SQLSTATE = '42000', SQLSTATE || ': ' || SQLERRM;
    END;
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (x) WHERE COUNT(*) + 1 > 0 RETURN GRAPH_ID(x)') AS t(id gql.graphid);
        RAISE EXCEPTION 'a fixed scalar predicate accepted a vertical aggregate';
    EXCEPTION WHEN grouping_error THEN NULL;
    END;
END;
$$;
DO $$
DECLARE
    g text := 'query "graph';
    source text;
BEGIN
    ASSERT (SELECT n = 3 FROM gql.query(g,
        'MATCH (a) LIMIT 1 MATCH (b) RETURN COUNT(*)') AS t(n bigint)),
        'a page restricts the working table, not the result of the next join';
    ASSERT (SELECT n = 2 FROM gql.query(g,
        'MATCH (a)-[:KNOWS]->(b) ORDER BY GRAPH_ID(b) MATCH (b) RETURN COUNT(*)') AS t(n bigint)),
        'a standalone intervening sort preserves the working-table bag';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (a) ORDER BY GRAPH_ID(a) DESC LIMIT 1 MATCH (a)-[:KNOWS]->(b) RETURN GRAPH_ID(a)')
        AS t(id gql.graphid)), 'a later MATCH cannot refill the page';
    ASSERT (SELECT rows = 2 AND bound = 2 FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) <> 3 ORDER BY CAST(a.age AS INTEGER) SKIP $`skip` LIMIT $take
         MATCH (a)<-[:KNOWS]-(b) RETURN COUNT(*), COUNT(b)', '{"skip":1,"take":1}')
        AS t(rows bigint, bound bigint)), 'strict sort keys run after the current clause qualifies';
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) <> 3
         ORDER BY CAST(a.age AS INTEGER) + 1 LIMIT 1
         MATCH (a) RETURN GRAPH_ID(a)') AS t(id gql.graphid)),
        'a compound key must not cast a row filtered by the current clause';
    FOR source IN VALUES ('CAST(a.age AS INTEGER)'), ('CAST(a.age AS INTEGER) + 1')
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, 'MATCH (a) ORDER BY ' || source ||
                ' LIMIT 1 MATCH (a) WHERE GRAPH_ID(a) <> 3 RETURN COUNT(*)') AS t(n bigint);
            RAISE EXCEPTION 'a later filter masked an invalid sort key in the consumed page: %', source;
        EXCEPTION WHEN invalid_parameter_value THEN NULL;
        END;
    END LOOP;
    ASSERT (SELECT id = '3' FROM gql.query(g,
        'MATCH (a) ORDER BY CASE WHEN GRAPH_ID(a) = 3 THEN 0
                                ELSE CAST(a.age AS INTEGER) END LIMIT 1
         MATCH (a) RETURN GRAPH_ID(a)') AS t(id gql.graphid)),
        'a skipped CASE branch must not cast an invalid property';
    ASSERT (SELECT n = 0 FROM gql.query(g,
        'MATCH (a) ORDER BY 1 / 0 LIMIT 0 MATCH (b) RETURN COUNT(*)') AS t(n bigint)),
        'an unused constant sort expression is not evaluated';
    ASSERT (SELECT n = 0 FROM gql.query(g,
        'OFFSET 1 MATCH (a) ORDER BY 1 / 0 LIMIT 1 OPTIONAL MATCH (b) RETURN COUNT(*)') AS t(n bigint)),
        'a leading empty page must not evaluate later sort keys or seed an optional match';
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (a) ORDER BY $missing + 1 LIMIT 0 MATCH (b) RETURN COUNT(*)') AS t(n bigint);
        RAISE EXCEPTION 'an unused page bypassed parameter validation';
    EXCEPTION WHEN SQLSTATE '42000' THEN NULL;
    END;
    ASSERT (SELECT id = '5' AND value = 42 FROM gql.query(g,
        'MATCH p = (a)-[e:KNOWS]->(b)
         ORDER BY e.rank * $scale + PATH_LENGTH(p) DESC, a.name || b.name LIMIT 1
         MATCH (b)-[:BACK]->(a) ORDER BY -(a.age + b.age) LIMIT 1
         MATCH (a) RETURN GRAPH_ID(e), b.age + $scale AS answer', '{"scale":2}')
        AS t(id gql.graphid, value numeric)),
        'multiple compound keys and pages retain the same bindings and literal arguments';
    ASSERT (SELECT id = '3' AND bound = 0 FROM gql.query(g,
        'MATCH (a) OPTIONAL MATCH (a)-[:KNOWS]->(b)
         ORDER BY a.age + b.age NULLS FIRST, GRAPH_ID(a) DESC LIMIT 1
         MATCH (a) RETURN GRAPH_ID(a), COUNT(b)') AS t(id gql.graphid, bound bigint)),
        'computed NULL sort keys preserve optional misses';
    ASSERT (SELECT (a).id = '1' AND (b).id = '2' AND (e).id = '5' AND (f).id = '7'
        FROM gql.query(g,
            'MATCH (a)-[e:KNOWS]->(b) ORDER BY GRAPH_ID(e) DESC LIMIT 1
             MATCH (b)-[f:BACK]->(a) ORDER BY a.name LIMIT 1
             MATCH (a) RETURN *')
        AS t(a gql.node_value, b gql.node_value, e gql.edge_value, f gql.edge_value)),
        'multiple page boundaries retain bindings for later sort keys and projection';
    ASSERT (SELECT id = '5' AND ns::text = '{2,1}' FROM gql.query(g,
        'MATCH p = (a)-[e:KNOWS]-(b) WHERE GRAPH_ID(a) = 2
         ORDER BY GRAPH_ID(e) DESC LIMIT 1
         MATCH (a)<-[e:KNOWS]-(b) RETURN GRAPH_ID(e), NODE_IDS(p)')
        AS t(id gql.graphid, ns gql.graphid[])),
        'a paged edge can be reused with its original endpoints and orientation';
    ASSERT (SELECT (c).id = '3' AND num_nonnulls(a, b, e, p) = 0 FROM gql.query(g,
        'OPTIONAL MATCH p = (a)-[e:Missing]->(b)
         ORDER BY PATH_LENGTH(p) NULLS FIRST LIMIT 1
         OPTIONAL MATCH (b) ORDER BY GRAPH_ID(b) LIMIT 1
         MATCH (c) WHERE PATH_LENGTH(p) IS NULL AND GRAPH_ID(c) = 3 RETURN *')
        AS t(a gql.node_value, b gql.node_value, c gql.node_value, e gql.edge_value, p gql.path_value)),
        'an optional miss crosses a page without acquiring a path or a node on redeclaration';
    ASSERT (SELECT n = 0 FROM gql.query(g,
        'MATCH (a) LIMIT 0 OPTIONAL MATCH (b) RETURN COUNT(*)') AS t(n bigint)),
        'an optional match does not seed an empty paged table';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH (a) ORDER BY GRAPH_ID(a) DESC LIMIT 2 MATCH (a)
         ORDER BY GRAPH_ID(a) DESC RETURN GRAPH_ID(a) AS id ORDER BY id ASC LIMIT 1')
        AS t(id gql.graphid)), 'intervening and terminal order use separate inputs';
END;
$$;
DO $$
DECLARE g text := 'query "graph';
BEGIN
    ASSERT (SELECT id = '5' AND from_path = 1 AND back_path = 1 FROM gql.query(g,
        'MATCH p = (a)-[e:KNOWS]->(b) WHERE a.age + e.rank > $`floor`
         OPTIONAL MATCH q = (b)-[:BACK]->(c)
         WHERE a.age + c.age + PATH_LENGTH(p) + PATH_LENGTH(q) = 62
         ORDER BY e.rank + 0 DESC LIMIT $take
         MATCH (a)-[e:KNOWS]->(b) WHERE a.name || b.name = ''AdaBob''
         RETURN GRAPH_ID(e), PATH_LENGTH(p), PATH_LENGTH(q)', '{"floor":30,"take":1}')
        AS t(id gql.graphid, from_path integer, back_path integer)),
        'strict filters and intermediate paging preserve shared elements and path witnesses';
    ASSERT (SELECT source = '1' AND num_nonnulls(target, hops, redeclared) = 0 FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         OPTIONAL MATCH p = (a)-[:KNOWS]->(b) WHERE a.missing + 1 > 0
         OPTIONAL MATCH r = (b) WHERE 1 / 0 > 0
         MATCH (c) WHERE (PATH_LENGTH(p) + 1) IS NULL AND GRAPH_ID(c) + 1 = 2
         RETURN GRAPH_ID(a), GRAPH_ID(b), PATH_LENGTH(p), PATH_LENGTH(r)')
        AS t(source gql.graphid, target gql.graphid, hops integer, redeclared integer)),
        'each optional miss preserves previous bindings and cannot be rebound or tested as a candidate';
    ASSERT (SELECT n = 0 FROM gql.query(g,
        'MATCH (:Missing) OPTIONAL MATCH (b) WHERE 1 / 0 > 0 RETURN COUNT(*)') AS t(n bigint)),
        'an empty incoming table must not evaluate an independent clause or seed an optional match';
    ASSERT (SELECT source IS NULL AND target = '1' FROM gql.query(g,
        'OPTIONAL MATCH (a:Missing)
         MATCH (b) WHERE (a.age + 1) IS NULL AND GRAPH_ID(b) + 1 = 2
         RETURN GRAPH_ID(a), GRAPH_ID(b)') AS t(source gql.graphid, target gql.graphid)),
        'an all-NULL incoming row still participates in matches that do not redeclare it';
    ASSERT (SELECT n = 1 AND bound = 0 FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         OPTIONAL MATCH (b:Missing) WHERE 1 / 0 > 0 RETURN COUNT(*), COUNT(b)')
        AS t(n bigint, bound bigint)), 'a rejected candidate must not evaluate a constant comparison';
    ASSERT (SELECT n = 2 FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) = 1
         MATCH DIFFERENT EDGES (a)-[e:KNOWS]->(b), (a)-[f:KNOWS]->(b)
         WHERE 1 / (GRAPH_ID(e) - GRAPH_ID(f)) <> 0 RETURN COUNT(*)')
        AS t(n bigint)), 'a compound WHERE cannot see combinations excluded by the current match mode';
    BEGIN
        PERFORM FROM gql.query(g,
            'MATCH (a) WHERE CAST(a.age AS INTEGER) + 1 > 0
             MATCH (a) WHERE GRAPH_ID(a) <> 3 RETURN COUNT(*)') AS t(n bigint);
        RAISE EXCEPTION 'a later filter masked an invalid predicate in a consumed match stage';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
END;
$$;
DO $$
DECLARE g text := 'query "graph';
BEGIN
    ASSERT (SELECT rows = 3 AND bound = 2 AND kept = 3 FROM gql.query(g,
        'MATCH (a) WHERE GRAPH_ID(a) <> 3
         MATCH (a)
         OPTIONAL MATCH (a)-[e:KNOWS]->(b) WHERE a.name <> b.name
         RETURN COUNT(*), COUNT(b), COUNT(a)') AS t(rows bigint, bound bigint, kept bigint)),
        'a fallback row is added only if no optional match qualified';
    ASSERT (SELECT rows = 2 AND bound = 0 AND kept = 2 FROM gql.query(g,
        'MATCH (a)-[e:KNOWS]->(b)
         OPTIONAL MATCH DIFFERENT EDGES q = (a)-[e]->(b), (a)-[e]->(b)
         RETURN COUNT(*), COUNT(PATH_LENGTH(q)), COUNT(e)') AS t(rows bigint, bound bigint, kept bigint)),
        'shared edges stay bound even when the optional clause has no new element bindings';
    ASSERT (SELECT array_agg(path_ids::bigint[] ORDER BY id) = ARRAY[[2,1],[2,1]]::bigint[][]
        FROM gql.query(g,
            'MATCH (a)-[e:KNOWS]->(b) OPTIONAL MATCH p = (b)<-[e]->(a)
             RETURN GRAPH_ID(e), NODE_IDS(p)') AS t(id gql.graphid, path_ids gql.graphid[])),
        'a reused edge identity can have a different optional path orientation';
    ASSERT (SELECT rows = 0 FROM gql.query(g,
        'MATCH (a:Missing) OPTIONAL MATCH (b) RETURN COUNT(*)') AS t(rows bigint)),
        'a missing mandatory input does not seed an optional match';
    ASSERT (SELECT count(*) = 2 AND bool_and(src = '1' AND dst = '2') FROM gql.query(g,
        'MATCH (a) OPTIONAL MATCH (a)-[:KNOWS]->(b) MATCH (b) RETURN GRAPH_ID(a), GRAPH_ID(b)')
        AS t(src gql.graphid, dst gql.graphid)),
        'a later MATCH on a shared name joins material identities, not NULLs';
    ASSERT (SELECT count(*) = 1 AND bool_and(id = '1' AND old_id IS NULL) FROM gql.query(g,
        'OPTIONAL MATCH p = (a)-[:Missing]->(b)
         MATCH (c) WHERE PATH_LENGTH(p) IS NULL AND EDGE_IDS(p) IS NULL AND GRAPH_ID(c) = 1
         RETURN GRAPH_ID(c), GRAPH_ID(b)') AS t(id gql.graphid, old_id gql.graphid)),
        'a later MATCH can see NULL path metadata from the leading optional clause';
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[2,3]::bigint[] FROM gql.query(g,
        'MATCH (a) OPTIONAL MATCH (a)-[:KNOWS]->(b) OPTIONAL MATCH p = (b)
         MATCH (c) WHERE PATH_LENGTH(p) IS NULL AND GRAPH_ID(c) = GRAPH_ID(a)
         RETURN GRAPH_ID(c)') AS t(id gql.graphid)),
        'redeclaring a NULL in a second optional clause does not create a matched zero-edge path';
    ASSERT (SELECT rows = 0 FROM gql.query(g,
        'OPTIONAL MATCH ()-[e:Missing]->()
         MATCH (a) WHERE e IS NOT LABELED % RETURN COUNT(*)') AS t(rows bigint)),
        'a label predicate on a NULL binding must not produce true through negation';
    ASSERT (SELECT count(*) = 3 AND count(hops) = 1 AND count(edges) = 1
                   AND bool_and(CASE WHEN id = '1' THEN hops = 0 AND cardinality(edges) = 0
                                     ELSE hops IS NULL AND edges IS NULL END)
        FROM gql.query(g,
            'MATCH (a) OPTIONAL MATCH p = (a) WHERE GRAPH_ID(a) = 1
             RETURN GRAPH_ID(a), PATH_LENGTH(p), EDGE_IDS(p)')
        AS t(id gql.graphid, hops integer, edges gql.graphid[])),
        'a missed path is NULL, unlike a matched path containing no edges';
    ASSERT (SELECT id = '2' AND target IS NULL FROM gql.query(g,
        'MATCH (a) OPTIONAL MATCH (a)-[:KNOWS]->(b)
         ORDER BY GRAPH_ID(b) NULLS FIRST, GRAPH_ID(a) LIMIT 1 RETURN GRAPH_ID(a), GRAPH_ID(b)')
        AS t(id gql.graphid, target gql.graphid)),
        'input pagination includes optional fallback rows';
    ASSERT (SELECT id = '1' AND num_nonnulls(node, edge, path, age, labeled) = 0
        FROM gql.query(g,
            'MATCH (a) WHERE GRAPH_ID(a) = 1
             OPTIONAL MATCH p = (a)-[e:KNOWS]->(b) WHERE a.name = b.name
             RETURN GRAPH_ID(a), b, e, p, CAST(b.age AS INTEGER), e IS NOT LABELED %')
        AS t(id gql.graphid, node gql.node_value, edge gql.edge_value, path gql.path_value,
             age integer, labeled boolean));
    BEGIN
        PERFORM FROM gql.execute(g, 'MATCH (a) OPTIONAL MATCH (b) REMOVE a.age RETURN GRAPH_ID(a)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'a write accepted correlated OPTIONAL MATCH';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
END;
$$;
DO $$
DECLARE
    g text := 'query "graph';
    source text;
    expected_state text;
    definitions text;
    rows bigint;
BEGIN
    ASSERT (SELECT count(*) = 2 AND bool_and((a).id = '2' AND (z).id = '1')
        FROM gql.query(g, 'MATCH (z)-[:KNOWS]->(a) RETURN ALL *')
        AS t(a gql.node_value, z gql.node_value)), 'star orders columns by name and keeps duplicate rows';
    ASSERT (SELECT count(*) = 1 FROM gql.query(g, 'MATCH (z)-[:KNOWS]->(a) RETURN DISTINCT *')
        AS t(a gql.node_value, z gql.node_value));
    ASSERT (SELECT (a).id = '3' AND (z).id = '3' FROM gql.query(g,
        'MATCH (z)((a)), (a) RETURN * ORDER BY a DESC OFFSET 0 LIMIT 1')
        AS t(a gql.node_value, z gql.node_value)),
        'shared names are emitted once, but distinct co-located names are both visible';
    ASSERT (SELECT count(*) = 2 AND bool_and((a).id = '2' AND (z).id = '1'
                    AND ((p).edges[1]).id = (e).id)
        FROM gql.query(g, 'MATCH p = (part = (z)-[e:KNOWS]->(a)), (a)<-[e]->(z) RETURN *')
        AS t(a gql.node_value, e gql.edge_value, p gql.path_value, z gql.node_value)),
        'partial paths and orientation witnesses are not output columns';
    ASSERT (SELECT count(*) = 3 AND count(a) = 2 AND count(e) = 2 AND count(p) = 2
                    AND bool_and(CASE WHEN (z).id = '3' THEN num_nonnulls(a, e, p) = 0
                                      ELSE (a).id = '2' AND ((p).edges[1]).id = (e).id END)
        FROM gql.query(g, 'MATCH (z) WHERE GRAPH_ID(z) <> 2
                           OPTIONAL MATCH p = (z)-[e:KNOWS]->(a) RETURN *')
        AS t(a gql.node_value, e gql.edge_value, p gql.path_value, z gql.node_value)),
        'new optional bindings remain typed NULLs on a miss';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g, 'MATCH (a:Missing) RETURN *') AS t(a gql.node_value));
    FOR source, expected_state IN VALUES
        ('RETURN *', '42000'), ('MATCH () RETURN *', '42000'), ('MATCH (part = ()) RETURN *', '42000'),
        ('MATCH (a) RETURN * GROUP BY a', '42000'), ('MATCH (a) RETURN * GROUP', '42601'),
        ('MATCH (a) RETURN *, a', '42601'), ('MATCH (a) RETURN a, *', '42601'),
        ('MATCH (a) RETURN * AS a', '42601')
    LOOP
        BEGIN
            PERFORM FROM gql.query(g, source) AS t(a gql.node_value);
            RAISE EXCEPTION 'invalid RETURN star was accepted: %', source;
        EXCEPTION WHEN syntax_error OR SQLSTATE '42000' THEN
            ASSERT SQLSTATE = expected_state, format('%s: %s (%s)', source, SQLERRM, SQLSTATE);
        END;
    END LOOP;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH (a) RETURN * ORDER BY COUNT(*)') AS t(a gql.node_value);
        RAISE EXCEPTION 'RETURN star allowed ORDER BY to introduce aggregation';
    EXCEPTION WHEN grouping_error THEN NULL;
    END;
    BEGIN
        PERFORM FROM gql.execute(g, 'INSERT (a) RETURN *') AS t(a gql.node_value);
        RAISE EXCEPTION 'a write accepted RETURN star';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    -- Nine singleton nodes, 31 co-located names and 24 group variables.
    source := 'MATCH (n01:Missing)' || (SELECT string_agg(format('((n%s))', n), '' ORDER BY n)
        FROM generate_series(10, 40) AS n) || (SELECT string_agg(
        format(' ((n%s)-[n%s]->(n%s)){1} (n0%s)', 40 + n, 48 + n, 56 + n, n + 1), '' ORDER BY n)
        FROM generate_series(1, 8) AS n);
    SELECT string_agg(format('c%s gql.%s', n, CASE WHEN n <= 40 THEN 'node_value' ELSE 'graphid[]' END),
                      ', ' ORDER BY n)
    INTO definitions FROM generate_series(1, 64) AS n;
    EXECUTE format('SELECT count(*) FROM gql.query($1, $2) AS t(%s)', definitions)
        INTO rows USING g, source || ' RETURN *';
    ASSERT rows = 0, 'star accepts the maximum result width even when there are no rows';
    BEGIN
        PERFORM FROM gql.query(g, source || '((n65)) RETURN *') AS t(a gql.node_value);
        RAISE EXCEPTION 'RETURN star exceeded the query-wide column bound';
    EXCEPTION WHEN program_limit_exceeded THEN
        IF SQLERRM <> 'too many GQL result columns' THEN RAISE; END IF;
    END;
END;
$$;
DO $$
DECLARE
    g text := 'query "graph';
    ids bigint[];
    names jsonb[];
    node_id text;
    edge_id text;
BEGIN
    SELECT array_agg(id::bigint ORDER BY id) INTO ids
    FROM gql.query(g, 'MATCH (n) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
    ASSERT ids = ARRAY[1,2,3]::bigint[];
    SELECT array_agg(name ORDER BY name) INTO names
    FROM gql.query(g, 'mAtCh (n) WHERE n.age <> 40 AND n.name <> ''Eve'' RETURN n.name AS who;')
        AS t(name jsonb);
    ASSERT names = ARRAY['"Ada"'::jsonb];
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH (a)-[e:KNOWS]->(b) WHERE GRAPH_ID(a) = $id RETURN GRAPH_ID(e), b.name, LABEL(e)',
        '{"id":1.0}') AS t(id gql.graphid, name jsonb, label text)
        WHERE name = '"Bob"'::jsonb AND label = 'KNOWS') = 2;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH (a)-[:KNOWS]->(b) RETURN DISTINCT GRAPH_ID(b)') AS t(id gql.graphid)) = 1;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH (b)<-[e:KNOWS]-(a) WHERE a.age = 30 RETURN GRAPH_ID(b)') AS t(id gql.graphid)) = 2;
    ASSERT (SELECT id FROM gql.query(g,
        'MATCH (n)-[e]->(n) RETURN GRAPH_ID(e)') AS t(id gql.graphid)) = '6';
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH ()-[e]->() WHERE LABEL(e) = $label RETURN GRAPH_ID(e)', '{"label":"BACK"}')
        AS t(id gql.graphid)) = 1;
    SELECT t.node_id, t.edge_id INTO STRICT node_id, edge_id FROM gql.query(g,
        'MATCH ()-[e]->(b) WHERE GRAPH_ID(e) = 4 RETURN ELEMENT_ID(b), ELEMENT_ID(e)')
        AS t(node_id text, edge_id text);
    ASSERT node_id <> edge_id;
    ASSERT (SELECT array_agg(id) = ARRAY['4']::gql.graphid[] FROM gql.query(g,
        'MATCH ()-[e:KNOWS WHERE ELEMENT_ID(e) = $edge]->(b)
         WHERE ELEMENT_ID(b) = $node RETURN GRAPH_ID(e)',
        jsonb_build_object('edge',edge_id,'node',node_id),1) AS t(id gql.graphid)),
        'the string identifier must select the same edge even when a parallel edge exists';
    ASSERT (SELECT dst = node_id AND visits = 2 AND first_edge = edge_id AND last_edge <> edge_id
        FROM gql.query(g,
            'MATCH (a)-[e]->(b)
             WHERE ELEMENT_ID(a) <> ELEMENT_ID(b) AND ELEMENT_ID(e) IS NOT NULL
             RETURN ELEMENT_ID(b) AS dst, COUNT(DISTINCT ELEMENT_ID(e)) AS visits,
                    MIN(ELEMENT_ID(e)), MAX(ELEMENT_ID(e))
             GROUP BY ELEMENT_ID(b) ORDER BY visits DESC, dst LIMIT 1', '{}', 1)
        AS t(dst text, visits bigint, first_edge text, last_edge text));
    IF EXISTS (SELECT FROM pg_collation WHERE collprovider = 'i') THEN
        CREATE COLLATION query_identity_cmp
            (provider = icu, locale = 'und', deterministic = false, rules = '&1=2 &A=B');
        ASSERT (SELECT count(*) = 3 AND count(DISTINCT id) = 2 FROM gql.query(g,
            'MATCH WALK (n)-[]->{0}(n) RETURN DISTINCT ELEMENT_ID(n)')
            AS t(id text COLLATE query_identity_cmp)),
            'quantified DISTINCT must not merge identities under the SQL output collation';
        ASSERT (SELECT count(*) = 3 FROM gql.execute(g,
            'MATCH (n) REMOVE n.identity_probe RETURN DISTINCT ELEMENT_ID(n)')
            AS t(id text COLLATE query_identity_cmp)),
            'mutation DISTINCT must not merge identities under the SQL output collation';
        ASSERT (SELECT count(*) = 3 AND count(DISTINCT first_letter) = 2 FROM gql.query(g,
            'MATCH WALK (n)-[]->{0}(n) RETURN DISTINCT LEFT(n.name, 1)')
            AS t(first_letter text COLLATE query_identity_cmp)),
            'quantified DISTINCT must use GQL equality for text, not the SQL output collation';
        DROP COLLATION query_identity_cmp;
    END IF;
    BEGIN
        PERFORM FROM gql.query(g, 'MATCH p = (n) RETURN ELEMENT_ID(p)') AS t(id text);
        RAISE EXCEPTION 'ELEMENT_ID accepted a path variable';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH (n) WHERE n.missing = NULL RETURN GRAPH_ID(n)') AS t(id gql.graphid)) = 0;
    ASSERT (SELECT bool_and(absent IS NULL AND explicit_null IS NULL)
        FROM gql.query(g, 'MATCH (n) RETURN n.missing, n.null_value')
        AS t(absent jsonb, explicit_null jsonb));
    ASSERT (SELECT id FROM gql.query(g,
        'MATCH (n) WHERE n.age = -1.5 RETURN GRAPH_ID(n)') AS t(id gql.graphid)) = '3';
    ASSERT (SELECT id FROM gql.query(g,
        'MATCH (n) WHERE n.truth = TRUE AND n.nested = $object RETURN GRAPH_ID(n)',
        '{"object":{"x":1}}') AS t(id gql.graphid)) = '2';
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH (n) WHERE n.name = $name RETURN GRAPH_ID(n)',
        jsonb_build_object('name', '''; DROP SCHEMA gql CASCADE; --'))
        AS t(id gql.graphid)) = 0;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH (n) RETURN GRAPH_ID(n)', '{}', 3) AS t(id gql.graphid)) = 3;
    ASSERT (SELECT count(*) FROM gql.query(g,
        rpad('MATCH (n) RETURN GRAPH_ID(n)',2097152,' ')) AS t(id gql.graphid)) = 3;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = $id RETURN GRAPH_ID(n)',
        '{"id":9223372036854775807}') AS t(id gql.graphid)) = 0;
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH (n) WHERE n.name = ''O''''Brien'' RETURN GRAPH_ID(n)') AS t(id gql.graphid)) = 0;
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 1 OR GRAPH_ID(n) = 2 AND NOT n.truth = TRUE RETURN GRAPH_ID(n)')
        AS t(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (n) WHERE (GRAPH_ID(n) = 1 OR GRAPH_ID(n) = 2) AND NOT n.truth = TRUE RETURN GRAPH_ID(n)')
        AS t(id gql.graphid));
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) = ARRAY[1,2]::bigint[] FROM gql.query(g,
        'MATCH (n) WHERE n.null_value IS NULL AND (n.truth IS NOT NULL OR n.name = ''Ada'') RETURN GRAPH_ID(n)')
        AS t(id gql.graphid));
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH (n) WHERE NOT n . truth IS NULL AND CAST(n.missing AS INTEGER) IS NULL RETURN GRAPH_ID(n)')
        AS t(id gql.graphid));
    ASSERT (SELECT id = '3' AND truth IS NULL FROM gql.query(g,
        'MATCH (n) RETURN CAST(n.truth AS BOOLEAN) AS flag, GRAPH_ID(n)
         ORDER BY flag DESCENDING NULLS LAST, GRAPH_ID(n) DESC SKIP $`skip` LIMIT $take',
        '{"skip":1,"take":1}',1) AS t(truth boolean,id gql.graphid)),
        'sort by RETURN aliases and expressions before selecting the page';
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH ()-[]->(b) RETURN DISTINCT GRAPH_ID(b) AS id ORDER BY id DESC OFFSET 1 LIMIT 1',
        '{}',1) AS t(id gql.graphid)), 'terminal paging follows DISTINCT';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH (n) RETURN GRAPH_ID(n) ORDER BY n.age DESC LIMIT 1',
        '{}',1) AS t(id gql.graphid)), 'a raw property can order a page without becoming a result column';
    ASSERT (SELECT id = '5' FROM gql.query(g,
        'MATCH ()-[e]->(b) RETURN GRAPH_ID(e) AS id
         ORDER BY CAST(b.age AS INTEGER) DESC, id OFFSET 1 LIMIT 1',
        '{}',1) AS t(id gql.graphid)), 'a hidden sort cast must not read an unmatched node';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (n) RETURN GRAPH_ID(n) OFFSET 0x7fff_ffff_ffff_ffff') AS t(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (n) RETURN GRAPH_ID(n) LIMIT 0') AS t(id gql.graphid));
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH ()-[]->(b) OFFSET 3 RETURN DISTINCT GRAPH_ID(b)', '{}',1)
        AS t(id gql.graphid)) = 1, 'input OFFSET counts matches before DISTINCT';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH (n) ORDER BY n.age SKIP $`skip` LIMIT $`size`
         RETURN GRAPH_ID(n) AS id ORDER BY id DESC LIMIT 1', '{"skip":1,"size":2}',1)
        AS t(id gql.graphid)), 'input and result windows sort and page independently';
    ASSERT (SELECT id = '1' FROM gql.query(g,
        'MATCH (n) ORDER BY n.age DESC RETURN GRAPH_ID(n) OFFSET 1 LIMIT 1', '{}',1)
        AS t(id gql.graphid)), 'a plain RETURN retains input order for terminal paging';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH (n) ORDER BY GRAPH_ID(n) SKIP 0b_1 LIMIT 0o1 RETURN GRAPH_ID(n) OFFSET 0_0 LIMIT 01', '{}',1)
        AS t(id gql.graphid)), 'pages accept base-prefixed and separated unsigned integer literals';
    ASSERT (SELECT visits = 0 FROM gql.query(g,
        'MATCH (n) LIMIT 0 RETURN COUNT(*)', '{}',1) AS t(visits bigint)),
        'an empty input page still returns a global aggregate row';
    ASSERT (SELECT visits = 3 AND ranked = 2 AND targets = 1 FROM gql.query(g,
        'MATCH ()-[e]->(b) WHERE GRAPH_ID(b) = 2
         RETURN COUNT(*) AS visits, COUNT(e.rank), COUNT(DISTINCT b) GROUP BY ()',
        '{}',1) AS t(visits bigint,ranked bigint,targets bigint));
    ASSERT (SELECT visits = 0 FROM gql.query(g,
        'MATCH (n:Missing) RETURN COUNT(*) GROUP BY ()') AS t(visits bigint));
    ASSERT (SELECT visits = 3 AND id = '2' AND name = 'Bob' FROM gql.query(g,
        'MATCH ()-[]->(b)
         RETURN COUNT(*) AS visits, GRAPH_ID(b) AS id, CAST(b.name AS STRING) AS name
         GROUP BY id, name ORDER BY visits DESC LIMIT 1', '{}',1)
        AS t(visits bigint,id gql.graphid,name text));
    ASSERT (SELECT count(*) FROM gql.query(g,
        'MATCH ()-[]->(b) RETURN GRAPH_ID(b) AS id GROUP BY id') AS t(id gql.graphid)) = 2;
    ASSERT (SELECT array_agg(visits ORDER BY visits) FROM gql.query(g,
        'MATCH ()-[]->(b) RETURN b.missing, COUNT(*) GROUP BY b')
        AS t(missing jsonb,visits bigint)) = ARRAY[1,3]::bigint[],
        'equal projected values must not merge different node identities';
    ASSERT (SELECT visits = 2 AND label = 'KNOWS' FROM gql.query(g,
        'MATCH ()-[e:KNOWS]-() RETURN LABEL(e), COUNT(*) AS visits
         GROUP BY e ORDER BY GRAPH_ID(e) LIMIT 1', '{}', 1)
        AS t(label text,visits bigint)), 'each parallel edge is its own group across orientations';
    ASSERT (SELECT array_agg(visits ORDER BY visits) FROM gql.query(g,
        'MATCH ()-[]->(b) RETURN COUNT(*) GROUP BY CAST(b.age AS INTEGER)')
        AS t(visits bigint)) = ARRAY[1,3]::bigint[],
        'a hidden cast key must not read the isolated node with a fractional age';
    ASSERT (SELECT visits = 1 FROM gql.query(g,
        'MATCH ()-[]->(b) RETURN COUNT(*) GROUP BY CAST(b.age AS INTEGER)
         ORDER BY CAST(b.age AS INTEGER) LIMIT 1', '{}',1) AS t(visits bigint)),
        'a grouped page can order by its unprojected cast key';
    ASSERT (SELECT array_agg(id::bigint ORDER BY id) FROM gql.query(g,
        'MATCH ()-[e]->(b) RETURN GRAPH_ID(b) AS id GROUP BY id, e.rank')
        AS t(id gql.graphid)) = ARRAY[1,2,2,2]::bigint[],
        'unprojected keys partition even a RETURN with no aggregate';
    ASSERT (SELECT visits = 2 FROM gql.query(g,
        'MATCH ()-[e]->() RETURN DISTINCT COUNT(*) AS visits
         GROUP BY e.rank ORDER BY visits OFFSET 1 LIMIT 1', '{}',1) AS t(visits bigint)),
        'the two singleton groups collapse before pagination; the null group has two matches';
    ASSERT NOT EXISTS (SELECT FROM gql.query(g,
        'MATCH (n:Missing) RETURN COUNT(*) GROUP BY n.age') AS t(visits bigint));
    ASSERT (SELECT visits = 3 AND id = '2' FROM gql.query(g,
        'MATCH ()-[]->(b) RETURN GRAPH_ID(b) AS id, COUNT(*) ORDER BY COUNT(*) DESC LIMIT 1',
        '{}',1) AS t(id gql.graphid,visits bigint));
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH ()-[]->(b) RETURN GRAPH_ID(b) AS id ORDER BY COUNT(*) DESC, id LIMIT 1',
        '{}',1) AS t(id gql.graphid)),
        'an unprojected vertical sort aggregate establishes implicit grouping';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH ()-[]->(b) RETURN GRAPH_ID(b) AS id GROUP BY id
         ORDER BY SUM(CAST(b.age AS INTEGER)) DESC LIMIT 1', '{}',1) AS t(id gql.graphid)),
        'a hidden aggregate cast sees joined matches, not the isolated fractional age';
    ASSERT (SELECT id = '2' FROM gql.query(g,
        'MATCH ()-[e]->(b) RETURN GRAPH_ID(b) AS id GROUP BY id
         ORDER BY COUNT(DISTINCT e.rank) DESC LIMIT 1', '{}',1) AS t(id gql.graphid));
    ASSERT (SELECT unique_ages = 70 AND mean_age = 37.5 AND first_name = 'Ada'
                   AND best_rank = 2 AND total_age = 150 FROM gql.query(g,
        'MATCH ()-[e]->(b)
         RETURN SUM(DISTINCT CAST(b.age AS INTEGER)), AVG(ALL CAST(b.age AS BIGINT)),
                MIN(CAST(b.name AS STRING)), MAX(CAST(e.rank AS INTEGER)), SUM(CAST(b.age AS BIGINT))
         GROUP BY ()', '{}', 1)
        AS t(unique_ages bigint, mean_age numeric, first_name text, best_rank integer, total_age numeric));
    ASSERT (SELECT total IS NULL AND mean IS NULL FROM gql.query(g,
        'MATCH (n:Missing) RETURN SUM(CAST(n.age AS INTEGER)), AVG(CAST(n.age AS DECIMAL))')
        AS t(total bigint, mean numeric)), 'implicit global aggregation returns null on empty input';
    ASSERT (SELECT id = '2' AND total = 120 FROM gql.query(g,
        'MATCH ()-[]->(b) RETURN GRAPH_ID(b), SUM(CAST(b.age AS INTEGER)) AS total
         ORDER BY SUM(CAST(b.age AS INTEGER)) DESC LIMIT 1', '{}', 1)
        AS t(id gql.graphid, total bigint));
END;
$$;
DO $$
DECLARE g constant text := 'query "graph';
BEGIN
    ASSERT (SELECT (node).id = '1' AND (node).graph = g AND (node).labels = ARRAY[]::text[]
                   AND (node).properties = '{"name":"Ada","age":30,"null_value":null}'::jsonb
            FROM gql.query(g, 'MATCH (n) WHERE GRAPH_ID(n) = 1 RETURN n')
            AS t(node gql.node_value));
    ASSERT (SELECT (edge).id = '4' AND (edge).graph = g AND (edge).source = '1'
                   AND (edge).target = '2' AND (edge).label = 'KNOWS'
                   AND (edge).properties = '{"rank":1}'::jsonb
            FROM gql.query(g, 'MATCH ANY SHORTEST (b)<-[e:KNOWS]-(a) RETURN e')
            AS t(edge gql.edge_value)), 'ranked incoming matches preserve stored direction';
    ASSERT ARRAY(SELECT (node).id::bigint FROM gql.query(g,
            'MATCH ()-[]->(b) RETURN DISTINCT b AS node ORDER BY node DESC LIMIT 2')
            AS t(node gql.node_value)) = ARRAY[2,1]::bigint[];
    ASSERT (SELECT (node).id = '2' AND name = '"Bob"'::jsonb AND visits = 3 AND unique_nodes = 1
            FROM gql.query(g, 'MATCH ()-[]->(b)
                RETURN b AS node, b.name, COUNT(*), COUNT(DISTINCT b)
                GROUP BY node ORDER BY GRAPH_ID(b) DESC LIMIT 1')
            AS t(node gql.node_value, name jsonb, visits bigint, unique_nodes bigint));
    ASSERT ARRAY(SELECT visits FROM gql.query(g,
            'MATCH ()-[]->(b) RETURN b, COUNT(*) ORDER BY b')
            AS t(node gql.node_value, visits bigint)) = ARRAY[1,3]::bigint[];
    BEGIN
        PERFORM FROM gql.execute(g, 'MATCH p = (n)-[]->() SET n.unexpected = TRUE RETURN p') AS t(v gql.path_value);
        RAISE EXCEPTION 'SET RETURN accepted a path that does not depend uniquely on its target';
    EXCEPTION WHEN feature_not_supported THEN
        ASSERT SQLERRM = 'GQL mutation RETURN can reference only the target in this MATCH';
    END;
END;
$$;
DO $$
DECLARE
    text_query text;
    columns text;
    row_count bigint;
    actual text;
    detail text;
    test_case record;
BEGIN
    ASSERT (SELECT id = '1' FROM gql.query('query "graph',
        'MATCH (n) WHERE GRAPH_ID(n) = 01 RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    FOR test_case IN SELECT * FROM (VALUES
        ('MATCH (n) RETURN GRAPH_ID(m)', '42000'),
        ('MATCH (n WHERE n.age = missing.age) RETURN GRAPH_ID(n)', '42000'),
        ('MATCH (n WHERE n.age = GRAPH_ID(n)) RETURN GRAPH_ID(n)', '42804'),
        ('MATCH (n)-[n]->(b) RETURN GRAPH_ID(n)', '42000'),
        ('MATCH (n) OPTIONAL MATCH (b)-[b]->(c) RETURN GRAPH_ID(n)', '42000'),
        ('MATCH (n) WHERE EXISTS { ()<-[e]-(), (e) } RETURN GRAPH_ID(n)', '42000'),
        ('MATCH (n) MATCH ()-[n]->() RETURN GRAPH_ID(n)', '42712'),
        ('MATCH (n) RETURN LABEL(n)', '42804'),
        ('MATCH (n) RETURN n', '42804'),
        ('MATCH p = (n) RETURN p', '42804'),
        ('MATCH (n) WHERE missing IS NOT NULL RETURN GRAPH_ID(n)', '42000'),
        ('MATCH (n) RETURN MIN(n)', '0A000'),
        ('MATCH (n) RETURN GRAPH_ID(n); DROP SCHEMA gql CASCADE', '0A000'),
        ('LIMIT 9223372036854775808 RETURN', '42000'),
        ('RETURN 1 AS x,', '42000'),
        ('RETURN (1 + ) AS x', '42000'),
        ('RETURN COALESCE(1, ) AS x', '42000'),
        ('RETURN EXISTS { RETURN } AS x', '42000'),
        ('MATCH (n {age: }) RETURN n', '42000'),
        ('MATCH (n) WHERE GRAPH_ID(n) = $missing RETURN GRAPH_ID(n)', '42000'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 1.5 RETURN GRAPH_ID(n)', '22023'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 0 RETURN GRAPH_ID(n)', '22023'),
        ('MATCH (n) WHERE GRAPH_ID(n) = 9223372036854775808 RETURN GRAPH_ID(n)', '22003'),
        ('MATCH (n) WHERE GRAPH_ID(n) = ''1'' RETURN GRAPH_ID(n)', '42804'),
        ('MATCH (n) WHERE ELEMENT_ID(n) = 1 RETURN GRAPH_ID(n)', '42804'),
        ('MATCH (n) RETURN ELEMENT_ID(n.age)', '42601'),
        ('MATCH (n) WHERE n.name = ''unterminated RETURN GRAPH_ID(n)', '42601'),
        ('MATCH (n) RETURN DISTINCT GRAPH_ID(n) ORDER BY n.age', '0A000'),
        ('MATCH (n) RETURN GRAPH_ID(n) ORDER BY missing.age', '42000'),
        ('MATCH (n) RETURN COUNT(*) GROUP BY n.age ORDER BY n.name', '42803'),
        ('MATCH (n) RETURN GRAPH_ID(n) ORDER BY n.age, COUNT(*)', '42803'),
        ('MATCH (n) RETURN GRAPH_ID(n) GROUP BY ()', '42803'),
        ('MATCH (n) RETURN GRAPH_ID(n) GROUP BY n.age', '42803'),
        ('MATCH (n) RETURN COUNT(*) GROUP BY missing.age', '42000'),
        ('MATCH (n) RETURN GRAPH_ID(n), n.age AS age GROUP BY age', '42803'),
        ('MATCH (n) RETURN COUNT(*) AS visits GROUP BY visits', '42803'),
        ('MATCH (n) RETURN SUM(*)', '42601'),
        ('MATCH (n) RETURN DISTINCT MIN(CAST(n.age AS DECIMAL)) ORDER BY MAX(CAST(n.age AS DECIMAL))', '0A000'),
        ('MATCH (n) RETURN GRAPH_ID(n) AS id, n.age AS id ORDER BY id', '42000'),
        ('MATCH (n) RETURN GRAPH_ID(n) LIMIT 1.0', '42601'),
        ('MATCH (n) ORDER BY id RETURN GRAPH_ID(n) AS id', '42000'),
        ('MATCH (n) ORDER BY COUNT(*) RETURN GRAPH_ID(n)', '0A000'),
        ('MATCH (n) OFFSET $missing LIMIT 0 RETURN GRAPH_ID(n)', '42000'),
        ('MATCH (n) RETURN GRAPH_ID(n) OFFSET -1', '42601'),
        ('MATCH (n) RETURN GRAPH_ID(n) OFFSET $missing LIMIT 0', '42000'),
        ('MATCH (n) RETURN GRAPH_ID(n) LIMIT 0x8000_0000_0000_0000', '22G03'),
        ('MATCH (n) RETURN GRAPH_ID(n) LIMIT 0b102', '42601'),
        ('MATCH (n) RETURN GRAPH_ID(n) LIMIT 1__0', '42601'),
        ('MATCH (n) RETURN GRAPH_ID(n) /* unterminated', '42601'),
        (format('MATCH (n) /* %s */ RETURN GRAPH_ID(n)', chr(8238)), '42601'),
        (format('MATCH%s(n) RETURN GRAPH_ID(n)', chr(8203)), '0A000'),
        ('MATCH (n) WHERE NOT (n.name IS NULL OR ) RETURN GRAPH_ID(n)', '42601'),
        ('MATCH (n) WHERE n.name IS NOT TRUE RETURN GRAPH_ID(n)', '42804'),
        ('MATCH (n) WHERE n.name IS NOT NULL OR GRAPH_ID(n) = $missing RETURN GRAPH_ID(n)', '42000')
    ) AS cases(query, state)
    LOOP
        actual := NULL;
        BEGIN
            PERFORM * FROM gql.query('query "graph', test_case.query) AS t(id gql.graphid);
        EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS actual = RETURNED_SQLSTATE;
        END;
        ASSERT actual IS NOT DISTINCT FROM test_case.state,
            format('query %s returned SQLSTATE %s, expected %s',
                test_case.query, actual, test_case.state);
    END LOOP;
    FOR test_case IN SELECT * FROM (VALUES
        ('null', '22004'), ('-1', '22G02'), ('-9223372036854775809', '22G02'),
        ('0.5', '22G03'), ('1.0', '22G03'), ('-1.0', '22G03'),
        ('"1"', '22G03'), ('[1]', '22G03'), ('9223372036854775808', '22G03')
    ) AS cases(count, state)
    LOOP
        actual := NULL;
        BEGIN
            PERFORM FROM gql.query('query "graph', 'MATCH (n) RETURN GRAPH_ID(n) LIMIT $`count`',
                jsonb_build_object('count',test_case.count::jsonb)) AS t(id gql.graphid);
        EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS actual = RETURNED_SQLSTATE;
        END;
        ASSERT actual IS NOT DISTINCT FROM test_case.state,
            format('JSONB page count %s returned %s, expected %s',
                test_case.count, actual, test_case.state);
    END LOOP;
    FOR test_case IN SELECT * FROM (VALUES
        (NULL::gql.property_scalar, '22004', 'null value not allowed',
            'SKIP $`count` RETURN 1 AS v'),
        (gql.pack_property_scalar(-1), '22G02', 'negative limit value',
            'RETURN 1 AS v OFFSET $`count`'),
        (gql.pack_property_scalar(1::float8), '22G03', 'invalid value type',
            'RETURN CASE WHEN EXISTS { LIMIT $`count` RETURN 1 AS x } THEN 1 ELSE 0 END AS v'),
        (gql.pack_property_scalar(decode('00', 'hex')), '22G03', 'invalid value type',
            'RETURN 1 AS v LIMIT $`count`')
    ) AS cases(count, state, description, source)
    LOOP
        actual := NULL;
        detail := NULL;
        BEGIN
            PERFORM FROM gql.query_typed(NULL, 'SKIP $`count` RETURN 1',
                ARRAY[ROW('count', test_case.count)::gql.parameter]) AS t(v jsonb);
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS actual = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
        END;
        ASSERT actual IS NOT DISTINCT FROM test_case.state AND detail = '',
            format('typed page count %s returned %s, expected %s',
                test_case.count, actual, test_case.state);
        actual := NULL;
        detail := NULL;
        BEGIN
            PERFORM FROM gql.request(test_case.source,
                ARRAY[ROW('count', test_case.count)::gql.parameter]) AS t(v jsonb);
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS actual = RETURNED_SQLSTATE, detail = PG_EXCEPTION_DETAIL;
        END;
        ROLLBACK;
        ASSERT actual IS NOT DISTINCT FROM test_case.state
            AND detail = 'Status: error: data exception - ' || test_case.description,
            format('request %s returned %s, %s', test_case.source, actual, detail);
    END LOOP;
    ASSERT EXISTS (SELECT FROM gql.query(NULL, 'RETURN 1 LIMIT $`count`',
        '{"count":9223372036854775807}') AS t(v jsonb));
    ASSERT NOT EXISTS (SELECT FROM gql.query(NULL, 'OFFSET 0x7fff_ffff_ffff_ffff RETURN 1')
        AS t(v jsonb));
    ASSERT EXISTS (SELECT FROM gql.query_typed(NULL, 'SKIP $`count` RETURN 1',
        ARRAY[ROW('count', gql.pack_property_scalar(0))::gql.parameter]) AS t(v jsonb));
    BEGIN
        PERFORM * FROM gql.query('query "graph', 'MATCH (n) RETURN n.name') AS t(name text);
        RAISE EXCEPTION 'accepted a wrong result type';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.query('query "graph', 'MATCH (n) RETURN GRAPH_ID(n)', '{}', 2)
            AS t(id gql.graphid);
        RAISE EXCEPTION 'silently truncated the result';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.query('query "graph', 'MATCH (n) RETURN GRAPH_ID(n)', '[]')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted a non-object parameter map';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.query('query "graph',
            rpad('MATCH (n) RETURN GRAPH_ID(n)',2097153,' ')) AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted an oversized query';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.query('query "graph', 'MATCH (n) RETURN GRAPH_ID(n)',
            jsonb_build_object('large', repeat('x',1048576))) AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted oversized parameters';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    ASSERT (SELECT count(*) FROM gql.query('query "graph',
        'MATCH (n) RETURN GRAPH_ID(n)') AS t(id gql.graphid)) = 3;
    SELECT string_agg('GRAPH_ID(n)', ',') INTO text_query FROM generate_series(1,64);
    SELECT string_agg(format('c%s gql.graphid', i), ',') INTO columns FROM generate_series(1,64) AS i;
    EXECUTE format('SELECT count(*) FROM gql.query(%L,%L) AS t(%s)',
        'query "graph', 'MATCH (n) RETURN ' || text_query, columns) INTO row_count;
    ASSERT row_count = 3;
    BEGIN
        EXECUTE format('SELECT * FROM gql.query(%L,%L) AS t(%s)',
            'query "graph', 'MATCH (n) RETURN ' || text_query || ',GRAPH_ID(n)', columns);
        RAISE EXCEPTION 'accepted more than 64 projections';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    text_query := repeat('GRAPH_ID(n) = 1 AND ', 255);
    ASSERT ARRAY(SELECT id::bigint FROM gql.query('query "graph',
        'MATCH (n) WHERE ' || text_query || 'GRAPH_ID(n) = 1 RETURN GRAPH_ID(n)')
        AS t(id gql.graphid)) = ARRAY[1]::bigint[];
    ASSERT NOT EXISTS (SELECT FROM gql.query('query "graph',
        'MATCH (n) WHERE ' || text_query || 'GRAPH_ID(n) = 2 RETURN GRAPH_ID(n)')
        AS t(id gql.graphid)), 'the 256th filter still affects the result';
    BEGIN
        PERFORM * FROM gql.query('query "graph',
            'MATCH (n) WHERE ' || text_query || 'GRAPH_ID(n) = 1 OR n.missing IS NULL RETURN GRAPH_ID(n)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted more than 256 filters in a fixed read';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    BEGIN
        PERFORM * FROM gql.query('query "graph',
            'MATCH ANY (n) WHERE ' || repeat('GRAPH_ID(n) = 1 AND ', 32) || 'GRAPH_ID(n) = 1 RETURN GRAPH_ID(n)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted more than 32 filters in a selective read';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    text_query := repeat('NOT (', 16) || 'GRAPH_ID(n) = 1' || repeat(')', 16);
    ASSERT (SELECT id = '1' FROM gql.query('query "graph',
        'MATCH (n) WHERE ' || text_query || ' RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    BEGIN
        PERFORM * FROM gql.query('query "graph',
            'MATCH (n) WHERE (' || text_query || ') RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'accepted more than 32 levels of WHERE nesting';
    EXCEPTION WHEN program_limit_exceeded THEN NULL;
    END;
    WITH made AS MATERIALIZED (
        SELECT gql.create_node('query "graph') AS id
    )
    SELECT count(*) INTO row_count FROM made CROSS JOIN LATERAL
        gql.query('query "graph', 'MATCH (n) WHERE GRAPH_ID(n) = $id RETURN GRAPH_ID(n)',
            jsonb_build_object('id', made.id::bigint)) AS t(id gql.graphid);
    ASSERT row_count = 0, 'GQL must use the outer statement snapshot';
    ASSERT (SELECT count(*) FROM gql.query('query "graph',
        'MATCH (n) RETURN GRAPH_ID(n)') AS t(id gql.graphid)) = 4;
END;
$$;
DO $$
BEGIN
    PERFORM gql.create_node('query "graph',
        jsonb_build_object('payload', repeat(md5(i::text),64)))
    FROM generate_series(1,257) AS i;
END;
$$;
SET work_mem = '64kB';
SET temp_file_limit = 0;
DO $$
BEGIN
    BEGIN
        PERFORM * FROM gql.query('query "graph', 'MATCH (n) RETURN n.payload') AS t(value jsonb);
        RAISE EXCEPTION 'GQL did not exercise the spill path';
    EXCEPTION WHEN configuration_limit_exceeded THEN NULL;
    END;
END;
$$;
RESET temp_file_limit;
DO $$
DECLARE
    rows bigint;
    bytes bigint;
BEGIN
    SELECT count(value), sum(octet_length(value #>> '{}')) INTO rows, bytes
    FROM gql.query('query "graph', 'MATCH (n) RETURN n.payload') AS t(value jsonb);
    ASSERT rows = 257 AND bytes = 257 * 2048;
END;
$$;
RESET work_mem;
DO $$
DECLARE g text := 'query "graph';
BEGIN
    ASSERT (SELECT count(*) = 2 AND count(DISTINCT id) = 1 FROM gql.query(g,
        'OPTIONAL MATCH (a)-[:KNOWS]->(b) RETURN GRAPH_ID(b)') AS t(id gql.graphid));
    ASSERT (SELECT rows = 1 AND bound = 0 FROM gql.query(g,
        'OPTIONAL MATCH (n) WHERE GRAPH_ID(n) = 9999 RETURN COUNT(*), COUNT(n)')
        AS t(rows bigint, bound bigint));
    ASSERT (SELECT count(*) = 1 AND count(age) = 0 AND count(labeled) = 0 FROM gql.query(g,
        'OPTIONAL MATCH (n:Missing) RETURN CAST(n.age AS INTEGER), n IS LABELED Missing')
        AS t(age integer, labeled boolean));
    ASSERT (SELECT rows = 0 FROM gql.query(g,
        'OPTIONAL MATCH (n:Missing) LIMIT 0 RETURN COUNT(*)') AS t(rows bigint));
    BEGIN
        PERFORM FROM gql.execute(g, 'OPTIONAL MATCH (n:Missing) DELETE n RETURN GRAPH_ID(n)')
            AS t(id gql.graphid);
        RAISE EXCEPTION 'a write accepted OPTIONAL MATCH';
    EXCEPTION WHEN feature_not_supported THEN NULL;
    END;
    ASSERT (SELECT count(*) = 2 FROM gql.query(g, 'OPTIONAL { MATCH (a)-[:KNOWS]->(b) } RETURN GRAPH_ID(b)') AS t(id gql.graphid));
END;
$$;
DO $$
DECLARE
    g constant text := 'string_property_bounds';
    maximum constant text := repeat(chr(128578), 131072);
    first_node gql.graphid;
    last_node gql.graphid;
    test_case record;
BEGIN
    PERFORM gql.create_graph(g);
    first_node := gql.create_node(g, jsonb_build_object('payload', maximum));
    last_node := gql.create_node(g, jsonb_build_object('payload', maximum || ' '));
    PERFORM gql.create_edge(g, first_node, last_node, 'LINK');

    ASSERT (SELECT s = to_jsonb(maximum) FROM gql.query(g,
        'MATCH (n) ORDER BY GRAPH_ID(n) LIMIT 1 RETURN n.payload') AS t(s jsonb)),
        'the largest legal multibyte property survives paging before projection';
    ASSERT (SELECT count(*) = 2 AND bool_and(s = '"safe"'::jsonb) FROM gql.query(g,
        'MATCH (n) RETURN CASE WHEN FALSE THEN CAST(n.payload AS STRING) ELSE ''safe'' END')
        AS t(s jsonb)), 'an unused CASE branch must not validate the property';
    ASSERT (SELECT s IS NULL FROM gql.query(g,
        'OPTIONAL MATCH (n:Missing) RETURN n.payload') AS t(s jsonb)),
        'a missing optional binding has no string to validate';
    ASSERT (SELECT hits = 1 FROM gql.query(g,
        'MATCH (n) WHERE GRAPH_ID(n) = 1 AND n.payload IS NOT NULL RETURN COUNT(*)') AS t(hits bigint)),
        'a direct null test validates only the admitted property at the character limit';
    ASSERT (SELECT id IS NULL FROM gql.query(g,
        'OPTIONAL MATCH (n:Missing WHERE n.payload IS NOT NULL) RETURN GRAPH_ID(n)') AS t(id gql.graphid)),
        'an inline null test does not evaluate a nonmatching property or the fallback row';

    FOR test_case IN SELECT * FROM (VALUES
        ('MATCH (n) RETURN n.payload', 'jsonb'),
        ('MATCH (n) RETURN CAST(n.payload AS STRING)', 'text'),
        ('MATCH (n WHERE n.payload = ''short'') RETURN COUNT(*)', 'bigint'),
        ('MATCH (n) WHERE n.payload IS NOT NULL RETURN COUNT(*)', 'bigint'),
        ('OPTIONAL MATCH (n WHERE n.payload IS NULL) RETURN GRAPH_ID(n)', 'gql.graphid'),
        ('MATCH (n) RETURN COUNT(*) GROUP BY n.payload', 'bigint'),
        ('MATCH ()-[:LINK]->{1}(b) RETURN b.payload', 'jsonb'),
        ('MATCH ()-[:LINK]->{1}(b) LIMIT 1 RETURN b.payload', 'jsonb')
    ) AS cases(statement, result_type)
    LOOP
        BEGIN
            EXECUTE format('SELECT * FROM gql.query($1, $2) AS t(s %s)', test_case.result_type)
                USING g, test_case.statement;
            RAISE EXCEPTION 'did not reject an oversized property: %', test_case.statement;
        EXCEPTION WHEN string_data_right_truncation THEN NULL;
        END;
    END LOOP;
    PERFORM gql.drop_graph(g);
END;
$$;
DO $$ BEGIN PERFORM gql.drop_graph('query "graph'); END $$;
DROP EXTENSION pg_gql;
SELECT 'GQL query checks passed';
