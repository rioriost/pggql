-- SPDX-License-Identifier: MIT

\set ECHO none
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
SET client_min_messages = warning;
CREATE EXTENSION pg_gql;
SET search_path = pg_catalog, gql;
CREATE ROLE gql_ddl_owner;
CREATE ROLE gql_ddl_writer;
SELECT format('GRANT CREATE ON DATABASE %I TO gql_ddl_owner', current_database()) \gexec
GRANT USAGE ON SCHEMA gql TO gql_ddl_owner, gql_ddl_writer;
SET ROLE gql_ddl_owner;

BEGIN;
SELECT gql.execute_ddl('CREATE GRAPH order :: GRAPH { (LABEL Tag) }') \gset
DO $$ BEGIN
    ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'order');
    ASSERT (SELECT id = '1' FROM gql.execute('order', 'INSERT (n:Tag) RETURN GRAPH_ID(n)')
            AS t(id gql.graphid));
    BEGIN
        PERFORM gql.create_edge('order', '1', '1', 'LINK');
        RAISE EXCEPTION 'a node-only type allowed an edge';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
END $$;
ROLLBACK;
DO $$ BEGIN
    ASSERT NOT EXISTS (SELECT FROM pg_namespace WHERE nspname = 'order');
END $$;

SELECT gql.execute_ddl('CREATE PROPERTY GRAPH IF NOT EXISTS order ANY PROPERTY GRAPH;') \gset
SELECT gql.execute_ddl('CREATE PROPERTY GRAPH IF NOT EXISTS order TYPED missing_type') \gset
SELECT gql.execute_ddl('CREATE GRAPH IF NOT EXISTS order { (:Alt) }') \gset
DO $$ BEGIN
    ASSERT gql.create_node('order', '{"untyped":[1,2]}') = '1';
    ASSERT to_regclass('"order"._edge_type_keys') IS NULL;
END $$;
SELECT gql.execute_ddl('DROP PROPERTY GRAPH IF EXISTS order') \gset
SELECT gql.execute_ddl('DROP PROPERTY GRAPH IF EXISTS order') \gset

CREATE SCHEMA nongraph;
CREATE TABLE nongraph.sentinel (value int);
DO $$ BEGIN
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH IF NOT EXISTS nongraph ANY');
        RAISE EXCEPTION 'an unrelated schema satisfied CREATE GRAPH IF NOT EXISTS';
    EXCEPTION WHEN wrong_object_type THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('DROP GRAPH IF EXISTS nongraph');
        RAISE EXCEPTION 'DROP GRAPH IF EXISTS accepted an unrelated schema';
    EXCEPTION WHEN wrong_object_type THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH nongraph ANY');
        RAISE EXCEPTION 'OR REPLACE accepted an unrelated schema';
    EXCEPTION WHEN wrong_object_type THEN NULL;
    END;
    ASSERT to_regclass('nongraph.sentinel') IS NOT NULL;
END $$;
DROP SCHEMA nongraph CASCADE;

DO $$
DECLARE open_type text;
BEGIN
    FOREACH open_type IN ARRAY ARRAY['ANY', ':: ANY GRAPH', 'TYPED ANY PROPERTY GRAPH'] LOOP
        PERFORM gql.execute_ddl('CREATE GRAPH if ' || open_type);
        ASSERT (SELECT id = '3' FROM gql.execute('if',
            'INSERT (:Unlisted&Second {untyped: 2})-[e:Unlisted]->() RETURN GRAPH_ID(e)',
            '{}', 1, 3) AS t(id gql.graphid)), 'open type syntax must not install a closed type';
        PERFORM gql.execute_ddl('DROP GRAPH if');
    END LOOP;
END $$;

DO $$ DECLARE
    constraint_name text;
BEGIN
    PERFORM gql.execute_ddl('CREATE GRAPH no_elements {}');
    BEGIN
        WITH reserved AS (INSERT INTO no_elements._ids (kind) VALUES ('n') RETURNING id)
        INSERT INTO no_elements.nodes (id) SELECT id FROM reserved;
        RAISE EXCEPTION 'a zero-type graph admitted an unlabeled node';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS constraint_name = CONSTRAINT_NAME;
        ASSERT constraint_name = 'gql_graph_type';
    END;
    BEGIN
        -- No endpoints can exist, so bypass the visibility trigger to reach the type check.
        ALTER TABLE no_elements.edges DISABLE TRIGGER edge_endpoints;
        WITH reserved AS (INSERT INTO no_elements._ids (kind) VALUES ('e') RETURNING id)
        INSERT INTO no_elements.edges (id, source, target, label)
        SELECT id, '1'::gql.graphid, '1'::gql.graphid, 'LINK' FROM reserved;
        RAISE EXCEPTION 'a zero-type graph admitted an edge';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS constraint_name = CONSTRAINT_NAME;
        ASSERT constraint_name = 'gql_graph_type';
    END;
    PERFORM gql.execute_ddl('DROP GRAPH no_elements');
END $$;

SELECT gql.execute_ddl($gql$
    CREATE PROPERTY GRAPH TypedGraph TYPED PROPERTY GRAPH {
        DIRECTED RELATIONSHIP TYPE Membership LABEL MEMBER_OF {since :: BIGINT NOT NULL, weight :: DECIMAL}
            CONNECTING (LABEL <- Type),
        NODE Type (IS Person {name :: STRING NOT NULL, age :: INTEGER, active BOOLEAN}),
        VERTEX TYPE LABEL (:Organization {name :: STRING}),
        (:Person)-[:LEADS]->(),
        ()-[:MENTIONS]->(:Organization),
        ()-[:FREE]->()
    };
$gql$) \gset

DO $$
DECLARE
    g constant text := 'TypedGraph';
    statement text;
    expected text;
    name text;
    labels text;
    properties text;
    bad_id gql.graphid;
BEGIN
    ASSERT (SELECT owner = 'gql_ddl_owner'::regrole FROM gql.graphs WHERE graph_name = g);
    ASSERT (SELECT id = '1' FROM gql.execute(g,
            'INSERT (n:Person {name: ''Ana'', age: 20, active: TRUE}) RETURN GRAPH_ID(n)')
            AS t(id gql.graphid));
    WITH reserved AS (INSERT INTO "TypedGraph"._ids (kind) VALUES ('n') RETURNING id)
    INSERT INTO "TypedGraph".nodes (id, labels, properties)
    SELECT id, ARRAY['Organization'], '{"name":null}' FROM reserved;
    ASSERT (SELECT id = '3' FROM gql.execute(g,
            'MATCH (p),(o) WHERE GRAPH_ID(p) = 1 AND GRAPH_ID(o) = 2
             INSERT (p)-[e:MEMBER_OF {since: 2020, weight: 2.5}]->(o) RETURN GRAPH_ID(e)')
            AS t(id gql.graphid));

    FOR statement IN SELECT * FROM (VALUES
        ('INSERT (n:Person) RETURN GRAPH_ID(n)'),
        ('INSERT (n:Person {name: ''a'', age: 2147483648}) RETURN GRAPH_ID(n)'),
        ('INSERT (n:Person {name: ''a'', active: ''true''}) RETURN GRAPH_ID(n)'),
        ('INSERT (n:Person&Staff {name: ''a''}) RETURN GRAPH_ID(n)'),
        ('INSERT (n:person {name: ''a''}) RETURN GRAPH_ID(n)'),
        ('MATCH (n:Person) REMOVE n.name RETURN GRAPH_ID(n)'),
        ('MATCH (p),(o) WHERE GRAPH_ID(p) = 1 AND GRAPH_ID(o) = 2
          INSERT (p)-[e:MEMBER_OF {since: 1.5}]->(o) RETURN GRAPH_ID(e)'),
        ('MATCH (p),(o) WHERE GRAPH_ID(p) = 1 AND GRAPH_ID(o) = 2
          INSERT (p)-[e:Membership {since: 2020}]->(o) RETURN GRAPH_ID(e)')
    ) AS cases(s) LOOP
        BEGIN
            PERFORM * FROM gql.execute(g, statement) AS t(id gql.graphid);
            RAISE EXCEPTION 'accepted an invalid GQL write: %', statement;
        EXCEPTION WHEN check_violation THEN
            GET STACKED DIAGNOSTICS name = CONSTRAINT_NAME;
            ASSERT name = 'gql_graph_type';
        END;
    END LOOP;
    BEGIN
        UPDATE "TypedGraph".nodes SET labels = ARRAY['Person'] WHERE id = '2';
        RAISE EXCEPTION 'relabeling escaped the required property check';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE "TypedGraph".edges SET label = 'member_of' WHERE id = '3';
        RAISE EXCEPTION 'SQL edge update accepted an undeclared label';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    ASSERT (SELECT count(*) FROM "TypedGraph"._ids) = 3;
    ASSERT (SELECT weight = 2.5 FROM gql.query(g,
            'MATCH ()-[e:MEMBER_OF]->() RETURN CAST(e.weight AS DECIMAL)') AS t(weight numeric));
    BEGIN
        PERFORM * FROM gql.execute(g,
            'MATCH (o),(p) WHERE GRAPH_ID(o) = 2 AND GRAPH_ID(p) = 1
             INSERT (o)-[e:MEMBER_OF {since: 2020}]->(p) RETURN GRAPH_ID(e)') AS t(id gql.graphid);
        RAISE EXCEPTION 'a reversed typed edge passed GQL INSERT';
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS name = CONSTRAINT_NAME;
        ASSERT name = 'edge_source_type';
    END;
    BEGIN
        INSERT INTO "TypedGraph"._ids (kind) VALUES ('e') RETURNING id INTO bad_id;
        INSERT INTO "TypedGraph".edges (id, source, target, label, properties)
            VALUES (bad_id, '1', '1', 'MEMBER_OF', '{"since":2020}');
        RAISE EXCEPTION 'SQL edge INSERT accepted a wrong target type';
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS name = CONSTRAINT_NAME;
        ASSERT name = 'edge_target_type';
    END;
    BEGIN
        UPDATE "TypedGraph".nodes SET labels = ARRAY['Person'], properties = '{"name":"new"}' WHERE id = '2';
        RAISE EXCEPTION 'SQL relabel invalidated a typed target';
    EXCEPTION WHEN restrict_violation THEN
        GET STACKED DIAGNOSTICS name = CONSTRAINT_NAME;
        ASSERT name = 'edge_target_type';
    END;

    SELECT string_agg(format('(:L%s)', i), ',') INTO labels FROM generate_series(1, 63) AS i;
    SELECT string_agg(format('p%s :: STRING', i), ',') INTO properties FROM generate_series(1, 64) AS i;
    PERFORM gql.execute_ddl(rpad(format('CREATE GRAPH at_limit { %s, (:Last {%s}) }',
                                      labels, properties), 65536));
    ASSERT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'at_limit');
    PERFORM gql.execute_ddl('DROP GRAPH at_limit');

    FOR statement, expected IN SELECT * FROM (VALUES
        ('CREATE GRAPH rejected {,}', '42601'),
        ('CREATE GRAPH rejected { (:A), }', '42601'),
        ('CREATE GRAPH rejected ANY {}', '0A000'),
        ('CREATE GRAPH TYPE rejected', '42601'),
        ('CREATE GRAPH rejected { (:A), (:A) }', '42710'),
        ('CREATE GRAPH rejected { (:A & A) }', '42710'),
        ('CREATE GRAPH rejected { (:A & B), (IS B & A) }', '42710'),
        ('CREATE GRAPH rejected { NODE TYPE Name (:A), VERTEX Name (:B) }', '42710'),
        ('CREATE GRAPH rejected { NODE Name (alias :A), (alias :B) }', '42710'),
        ('CREATE GRAPH rejected { (Name :A), NODE Name (:B) }', '42710'),
        ('CREATE GRAPH rejected { NODE Name (:A & B), VERTEX Other (IS B & A) }', '42710'),
        ('CREATE GRAPH rejected { (name)-[:E]->(), NODE Name (:A) }', '42704'),
        ('CREATE GRAPH rejected { NODE Name (:A), ()-[:E]->(A) }', '42704'),
        ('CREATE GRAPH rejected { NODE Name (:A), (:Name)-[:E]->() }', '42704'),
        ('CREATE GRAPH rejected { NODE Name (alias :A), (Name)-[:E]->() }', '42704'),
        ('CREATE GRAPH rejected { NODE Name (:A)-[:E]->() }', '0A000'),
        ('CREATE GRAPH rejected { NODE TYPE Name LABEL A, VERTEX Name (:B) }', '42710'),
        ('CREATE GRAPH rejected { NODE LABEL A AS Alias, NODE Alias (:B) }', '42710'),
        ('CREATE GRAPH rejected { NODE LABELS A & B, (IS B & A) }', '42710'),
        ('CREATE GRAPH rejected { NODE IS A & A }', '42710'),
        ('CREATE GRAPH rejected { NODE LABEL A & B }', '42601'),
        ('CREATE GRAPH rejected { (), NODE TYPE Blank {p STRING} AS alias }', '42710'),
        ('CREATE GRAPH rejected { NODE TYPE }', '42601'),
        ('CREATE GRAPH rejected { NODE IMPLIES {p STRING} }', '42601'),
        ('CREATE GRAPH rejected { (IMPLIES {p STRING}) }', '42601'),
        ('CREATE GRAPH rejected { NODE IMPLIES }', '42601'),
        ('CREATE GRAPH rejected { (IMPLIES) }', '42601'),
        ('CREATE GRAPH rejected { NODE => }', '42601'),
        ('CREATE GRAPH rejected { NODE TYPE => AS Alias }', '42601'),
        ('CREATE GRAPH rejected { (=>), NODE Blank IMPLIES {p STRING} }', '42710'),
        ('CREATE GRAPH rejected { (=> {p STRING, p STRING}) }', '42710'),
        ('CREATE GRAPH rejected { (=> {p STRING}), (:B {p INTEGER}) }', '42804'),
        ('CREATE GRAPH rejected { NODE LABEL A IMPLIES p STRING }', '42601'),
        ('CREATE GRAPH rejected { (:A => B) }', '42601'),
        ('CREATE GRAPH rejected { (:A & A IMPLIES :B) }', '42710'),
        ('CREATE GRAPH rejected { (:A IMPLIES :B & B) }', '42710'),
        ('CREATE GRAPH rejected { (=> :A & A) }', '42710'),
        ('CREATE GRAPH rejected { (:A & B IMPLIES :B & C) }', '42710'),
        ('CREATE GRAPH rejected { (:A & B IMPLIES :C), NODE :B & A => :D }', '42710'),
        ('CREATE GRAPH rejected { (:A IMPLIES :B), NODE :B => :A }', '42710'),
        ('CREATE GRAPH rejected { (:B & A), NODE :A IMPLIES :B }', '42710'),
        ('CREATE GRAPH rejected { (:A), (:A IMPLIES :B) }', '42710'),
        ('CREATE GRAPH rejected { (:A IMPLIES :B), (:A) }', '42710'),
        ('CREATE GRAPH rejected { (:A & B =>), NODE LABELS B & A }', '42710'),
        ('CREATE GRAPH rejected { (:A IMPLIES :B), NODE LABEL A => }', '42710'),
        ('CREATE GRAPH rejected { (:A IMPLIES :B), (:B & A => :C) }', '42710'),
        ('CREATE GRAPH rejected { (:B & A), NODE => :A & B }', '42710'),
        ('CREATE GRAPH rejected { (=> :A & B), NODE :B & A => :C }', '42710'),
        ('CREATE GRAPH rejected { NODE :B & A => :C, (=> :A & B) }', '42710'),
        ('CREATE GRAPH rejected { (=> :A & B), (:A)-[:LINK]->() }', '42704'),
        ('CREATE GRAPH rejected { (:A IMPLIES :B), (:B)-[:LINK]->() }', '42704'),
        ('CREATE GRAPH rejected { (:A IMPLIES :B), (:B => :A)-[:LINK]->() }', '42704'),
        ('CREATE GRAPH rejected { (:A IMPLIES :B), ()-[:LINK]->(=> :A & B) }', '42704'),
        ('CREATE GRAPH rejected { (:A IMPLIES :B), (:A IMPLIES)-[:LINK]->() }', '42704'),
        ('CREATE GRAPH rejected { (:A =>), ()-[:LINK]->(:A => :B) }', '42704'),
        ('CREATE GRAPH rejected { (:A =>), ()-[:LINK]->(:A => {p STRING}) }', '0A000'),
        ('CREATE GRAPH rejected { (:A), (:A =>)-[:LINK]->() }', '42704'),
        ('CREATE GRAPH rejected { (:A), ()-[:LINK]->(LABEL IMPLIES :A) }', '0A000'),
        ('CREATE GRAPH rejected { (:A), (=> {p STRING})-[:LINK]->() }', '0A000'),
        ('CREATE GRAPH rejected { (:A), ()-[:LINK]->(=>) }', '42704'),
        ('CREATE GRAPH rejected { (:A IMPLIES :B), ()-[:LINK]->(:A => :A) }', '42710'),
        ('CREATE GRAPH rejected { (:A => :B)-[:LINK]->(), (:A IMPLIES :B), (:A IMPLIES :C) }', '42710'),
        ('CREATE GRAPH rejected { NODE :A {p STRING}, (:B {p INTEGER}) }', '42804'),
        ('CREATE GRAPH rejected { NODE Name :A AS Alias, DIRECTED EDGE :E CONNECTING (Name TO Alias) }', '42704'),
        ('CREATE GRAPH rejected { NODE Name :A AS Alias, (alias)-[:E]->() }', '42704'),
        ('CREATE GRAPH rejected { NODE A (:A), EDGE Same ()-[:E]->(), DIRECTED RELATIONSHIP TYPE Same :F CONNECTING (A TO A) }', '42710'),
        ('CREATE GRAPH rejected { NODE A (:A), EDGE First (:A)-[=> :E]->(), DIRECTED EDGE Second :E IMPLIES CONNECTING (A TO A) }', '42710'),
        ('CREATE GRAPH rejected { NODE A (:A), DIRECTED EDGE IMPLIES :E CONNECTING (A TO A), EDGE IMPLIES ()-[:F]->() }', '42710'),
        ('CREATE GRAPH rejected { NODE A (:A), DIRECTED EDGE LABELS LABEL IMPLIES CONNECTING (A TO A), EDGE LABELS ()-[:F]->() }', '42710'),
        ('CREATE GRAPH rejected { (:A), EDGE OnlyEdge (:A)-[:E]->(), ()-[:F]->(OnlyEdge) }', '42704'),
        ('CREATE GRAPH rejected { (:A), EDGE OnlyEdge (:A) }', '42601'),
        ('CREATE GRAPH rejected { (:A), EDGE OnlyEdge (:A)-[]->() }', '42601'),
        ('CREATE GRAPH rejected { (:A), DIRECTED EDGE OnlyEdge (:A)-[:E =>]-() }', '42601'),
        ('CREATE GRAPH rejected { (:A), UNDIRECTED EDGE OnlyEdge (:A)~[:E]~() }', '0A000'),
        ('CREATE GRAPH rejected { NODE A (:A), DIRECTED EDGE :E CONNECTING (A TO a) }', '42704'),
        ('CREATE GRAPH rejected { DIRECTED EDGE :E CONNECTING (Name -> alias), NODE Name (alias :A) }', '42704'),
        ('CREATE GRAPH rejected { NODE A (:A), DIRECTED EDGE :E CONNECTING (:A TO A) }', '42601'),
        ('CREATE GRAPH rejected { NODE A (:A), DIRECTED EDGE Missing CONNECTING (A TO A) }', '42601'),
        ('CREATE GRAPH rejected { NODE A (:A), EDGE :E CONNECTING (A TO A) }', '42601'),
        ('CREATE GRAPH rejected { NODE A (:A), UNDIRECTED EDGE :E IMPLIES CONNECTING (A TO A) }', '0A000'),
        ('CREATE GRAPH rejected { NODE A (:A), DIRECTED EDGE :E & F CONNECTING (A TO A) }', '42601'),
        ('CREATE GRAPH rejected { NODE A (:A), DIRECTED EDGE LABEL Key IMPLIES LABEL E CONNECTING (A TO A) }', '42601'),
        ('CREATE GRAPH rejected { NODE A (:A), DIRECTED EDGE TYPE => {p STRING} CONNECTING (A TO A) }', '42601'),
        ('CREATE GRAPH rejected { (:A), (:A)-[IMPLIES]->() }', '42601'),
        ('CREATE GRAPH rejected { (:A), (:A)-[:E => :E]->() }', '42601'),
        ('CREATE GRAPH rejected { (:A), (:A)-[=> :E & F]->() }', '42601'),
        ('CREATE GRAPH rejected { (:A & B), (:A)-[:LINK]->() }', '42704'),
        ('CREATE GRAPH rejected { (:A), EDGE Link ()-[:LINK & OTHER]->(:A) }', '42601'),
        ('CREATE GRAPH rejected { (:A {p :: STRING, p :: STRING}) }', '42710'),
        ('CREATE GRAPH rejected { (:A), ()-[:E IMPLIES {p STRING, p STRING}]->() }', '42710'),
        ('CREATE GRAPH rejected { NODE A (:A {p :: STRING}), DIRECTED EDGE IMPLIES => :E {p :: INTEGER} CONNECTING (A TO A) }', '42804'),
        ('CREATE GRAPH rejected { (:A {p :: DATE}) }', '0A000'),
        ('CREATE GRAPH rejected { (:A), (:Unknown)-[:LINK]->() }', '42704'),
        ('CREATE GRAPH rejected { (:A), ()-[:LINK]->(:a) }', '42704'),
        ('CREATE GRAPH rejected { (:A {p :: STRING})-[:LINK]->() }', '0A000'),
        ('CREATE GRAPH rejected { ({p STRING})-[:LINK]->() }', '0A000'),
        ('CREATE GRAPH rejected { ()-[{p STRING}]->() }', '42601'),
        ('CREATE GRAPH rejected { (:A), (:A)-[:LINK]->(:A), ()-[:LINK]->(:A) }', '42710'),
        ('CREATE GRAPH rejected GRAPH { (:A), ()<-[IS LINK]-(:a) }', '42704'),
        ('CREATE GRAPH rejected PROPERTY GRAPH { (:A), (:A)<-[IS LINK]->(:A) }', '42601'),
        ('CREATE GRAPH rejected ANY; DROP GRAPH TypedGraph', '0A000'),
        ('CREATE GRAPH TYPE rejected { (:A), (:Unknown)-[:LINK]->() }', '42704'),
        (format('CREATE GRAPH rejected { %s, (:A), ()-[:E]->() }', labels), '54000'),
        (format('CREATE GRAPH rejected { (:A {%s, extra :: STRING}) }', properties), '54000'),
        (format('CREATE GRAPH rejected { (:%s) }',
                (SELECT string_agg('L' || i, ' & ') FROM generate_series(1, 17) AS i)), '54000'),
        (format('CREATE GRAPH rejected { (:Key IMPLIES :%s) }',
                (SELECT string_agg('L' || i, ' & ') FROM generate_series(1, 16) AS i)), '54000'),
        ('CREATE GRAPH rejected ANY' || repeat(' ', 65536), '54000')
    ) AS cases(s,c) LOOP
        BEGIN
            PERFORM gql.execute_ddl(statement);
            RAISE EXCEPTION 'accepted an invalid graph definition';
        EXCEPTION WHEN syntax_error OR duplicate_object OR datatype_mismatch OR feature_not_supported
                       OR program_limit_exceeded OR undefined_object THEN
            ASSERT SQLSTATE = expected, format('%s: expected %s, got %s', left(statement, 100), expected, SQLSTATE);
        END;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM pg_namespace WHERE nspname = 'rejected');
END;
$$;

SELECT gql.execute_ddl($gql$
    CREATE GRAPH Member {
        DIRECTED EDGE TYPE Member :Member IMPLIES CONNECTING (active TO entry),
        RELATIONSHIP member (LABELS Active & Person)<-[IMPLIES :BACK]-(member),
        DIRECTED RELATIONSHIP TYPE LABELS LABELS CONNECTING (member -> active),
        DIRECTED EDGE LABEL LABEL CONNECTING CONNECTING (member TO entry),
        DIRECTED EDGE LABELS LABEL IMPLIES CONNECTING (member TO entry),
        DIRECTED EDGE LABELS LABEL => CONNECTING (member TO entry),
        DIRECTED EDGE TYPE => IS Anonymous CONNECTING (member TO entry),
        DIRECTED EDGE IS iMpLiEs LABEL NamedKeyword CONNECTING (member TO entry),
        NODE TYPE Member LABELS Person & Active AS active,
        VERTEX member IS Team,
        NODE TYPE :Member AS entry,
        (:Person),
        NODE LABEL LABEL AS AS,
        VERTEX LABELS LABEL AS,
        NODE TYPE Type :Type,
        NODE Is (:Pattern),
        (AS)-[:KEYWORDS]->(LABELS),
        (Type)-[:KEYWORD_TYPE]->(Is)
    }
$gql$) \gset
DO $$
DECLARE edge_label text;
BEGIN
    ASSERT (SELECT id = '3' FROM gql.execute('Member',
        'INSERT (:Active&Person)-[e:Member]->(:Member) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('Member',
        'INSERT (:Team)-[e:BACK]->(:Person&Active) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('Member',
        'INSERT (:Team)-[e:LABELS]->(:Person&Active) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('Member',
        'INSERT (:Team)-[e:CONNECTING]->(:Member) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    FOREACH edge_label IN ARRAY ARRAY['IMPLIES', 'LABEL', 'Anonymous', 'NamedKeyword'] LOOP
        ASSERT EXISTS (SELECT FROM gql.execute('Member',
            format('INSERT (:Team)-[e:%s]->(:Member) RETURN GRAPH_ID(e)', edge_label)) AS t(id gql.graphid)),
            edge_label;
    END LOOP;
    ASSERT EXISTS (SELECT FROM gql.execute('Member',
        'INSERT (:LABEL)-[e:KEYWORDS]->(:AS) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('Member',
        'INSERT (:Type)-[e:KEYWORD_TYPE]->(:Pattern) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    BEGIN
        PERFORM * FROM gql.execute('Member',
            'INSERT (:Person)-[e:Member]->(:Member) RETURN GRAPH_ID(e)') AS t(id gql.graphid);
        RAISE EXCEPTION 'a named source accepted a subset of its declared labels';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
END $$;
SELECT gql.execute_ddl('DROP GRAPH Member') \gset

SELECT gql.execute_ddl($gql$
    CREATE GRAPH key_context {
        (IMPLIES)-[:KEYWORD]->(LABEL),
        (LABEL)-[:DECLARED]->(IS),
        NODE LABEL IS AS IMPLIES,
        NODE TYPE IMPLIES (LABEL :NamedKey),
        NODE KeywordType (IS LABEL AliasKey IMPLIES :AliasExtra),
        NODE LABEL LABEL IMPLIES :PhraseExtra,
        NODE TYPE LABELS LABEL AS IMPLIES :PhraseFlag,
        (LABEL IMPLIES)
    }
$gql$) \gset
DO $$
DECLARE
    implied text;
BEGIN
    ASSERT EXISTS (SELECT FROM gql.execute('key_context',
        'INSERT (:IS)-[e:KEYWORD]->(:NamedKey) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('key_context',
        'INSERT (:NamedKey)-[e:DECLARED]->(:AliasKey&AliasExtra) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('key_context',
        'INSERT (:LABEL&PhraseExtra), (:PhraseFlag&AS), (IMPLIES:IMPLIES) RETURN LABELS(IMPLIES)')
        AS t(labels text[]) WHERE labels = ARRAY['IMPLIES']);

    SELECT string_agg('L' || i, ' & ') INTO implied FROM generate_series(1, 15) AS i;
    PERFORM gql.execute_ddl(format('CREATE GRAPH label_limit { (:Key => :%s) }', implied));
    ASSERT EXISTS (SELECT FROM gql.execute('label_limit',
        format('INSERT (n:Key & %s) RETURN LABELS(n)', implied)) AS t(labels text[])
        WHERE cardinality(labels) = 16);
    PERFORM gql.execute_ddl('DROP GRAPH label_limit');
END $$;
SELECT gql.execute_ddl('DROP GRAPH key_context') \gset

SELECT gql.execute_ddl($gql$
    CREATE GRAPH keyless {
        (IMPLIES)-[:CONTEXT]->(Named),
        ()-[:FREE_SOURCE]->(:B),
        (:C & A)-[:EXACT]->(phrase),
        DIRECTED EDGE LABEL BY_ALIAS CONNECTING (LABEL TO phrase),
        (=> :B),
        NODE IMPLIES :Keyword,
        NODE TYPE => LABEL Fresh,
        VERTEX TYPE IS IMPLIES LABELS Phase & Done AS phrase,
        NODE Named => :Named,
        NODE Pattern (LABEL IMPLIES LABELS A & C),
        (:A),
        ()
    }
$gql$) \gset
DO $$ BEGIN
    ASSERT EXISTS (SELECT FROM gql.execute('keyless',
        'INSERT (:Keyword)-[e:CONTEXT]->(:Named) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('keyless',
        'INSERT (:Fresh)-[e:FREE_SOURCE]->(:B) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('keyless',
        'INSERT (:C&A)-[e:EXACT]->(:Phase&Done) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('keyless',
        'INSERT (:A&C)-[e:BY_ALIAS]->(:Done&Phase) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    BEGIN
        PERFORM * FROM gql.execute('keyless',
            'INSERT (:A)-[e:EXACT]->(:Done&Phase) RETURN GRAPH_ID(e)') AS t(id gql.graphid);
        RAISE EXCEPTION 'a keyless type reference accepted a subset of its implied labels';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
END $$;
SELECT gql.execute_ddl('DROP GRAPH keyless') \gset

SELECT gql.execute_ddl($gql$
    CREATE GRAPH key_only {
        (:A & B IMPLIES {p STRING NOT NULL}),
        (:Bare =>),
        NODE LABEL Phrase IMPLIES,
        NODE LABEL TypedPhrase IMPLIES {p STRING NOT NULL},
        NODE TYPE NamedPattern (LABEL IS Pattern => {p STRING NOT NULL}),
        NODE TYPE IMPLIES (member LABEL Named IMPLIES),
        NODE TYPE NamedPhrase LABELS AS & Part => AS AS,
        NODE LABEL LABEL => AS Explicit,
        NODE IS LABEL IMPLIES AS Literal,
        NODE LABELS IS AS IMPLIES,
        NODE TYPE Blank (),
        (:B),
        (:A & B & Extra),
        DIRECTED EDGE LABEL BY_ALIAS CONNECTING (LABEL TO AS),
        DIRECTED EDGE LABEL FROM_BLANK CONNECTING (Blank TO Explicit),
        (IMPLIES)-[:KEYWORD]->(Literal),
        (member)-[:BARE]->(:Bare),
        (:B & A)-[:LINK]->(:Phrase),
        ()-[:FREE]->()
    }
$gql$) \gset
DO $$
DECLARE statement text;
BEGIN
    ASSERT EXISTS (SELECT FROM gql.execute('key_only',
        'INSERT (n:B&A {p: ''value''})-[:LINK]->(:Phrase) RETURN LABELS(n)')
        AS t(labels text[]) WHERE labels = ARRAY['A', 'B']);
    ASSERT EXISTS (SELECT FROM gql.execute('key_only',
        'INSERT (:Pattern {p: ''value''})-[e:BY_ALIAS]->(:Part&AS) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('key_only',
        'INSERT ()-[e:FROM_BLANK]->(:LABEL) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('key_only',
        'INSERT (:IS)-[e:KEYWORD]->(:IMPLIES) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('key_only',
        'INSERT (:Named)-[e:BARE]->(:Bare) RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT EXISTS (SELECT FROM gql.execute('key_only',
        'INSERT (:TypedPhrase {p: ''value''})-[e:FREE]->() RETURN GRAPH_ID(e)') AS t(id gql.graphid));

    BEGIN
        PERFORM * FROM gql.execute('key_only', 'INSERT (n:A&B) RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'a property-only implication did not enforce NOT NULL';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    FOR statement IN SELECT s FROM (VALUES
        ('INSERT (:B)-[e:LINK]->(:Phrase) RETURN GRAPH_ID(e)'),
        ('INSERT (:A&B&Extra)-[e:LINK]->(:Phrase) RETURN GRAPH_ID(e)'),
        ('INSERT ()-[e:LINK]->(:Phrase) RETURN GRAPH_ID(e)'),
        ('INSERT (:Bare)-[e:FROM_BLANK]->(:LABEL) RETURN GRAPH_ID(e)')
    ) AS cases(s) LOOP
        BEGIN
            PERFORM * FROM gql.execute('key_only', statement) AS t(id gql.graphid);
            RAISE EXCEPTION 'accepted an invalid endpoint for %', statement;
        EXCEPTION WHEN foreign_key_violation THEN NULL;
        END;
    END LOOP;
END $$;
SELECT gql.execute_ddl('DROP GRAPH key_only') \gset

SELECT gql.execute_ddl($gql$
    CREATE GRAPH endpoint_implications {
        (:Person & Employee IMPLIES LABELS Active & Staff)-[:ASSIGNED]->(=> IS Domestic & Team),
        DIRECTED EDGE TYPE Back (=> :Team & Domestic)<-[=> :REPORTS]-(:Employee & Person => :Staff & Active),
        (LABEL IMPLIES)-[:KEYWORD]->(IMPLIES),
        (IMPLIES)<-[:KEYWORD_BACK]-(LABEL IMPLIES IMPLIES),
        NODE EmployeeType (employee :Employee & Person => :Active & Staff {name STRING NOT NULL}),
        NODE TeamType :Team & Domestic,
        NODE OtherType (IMPLIES :Other),
        (:IMPLIES =>),
        (:Person & Employee & Staff),
        (:Person & Employee & Active & Staff & Extra),
        (:Team)
    }
$gql$) \gset
DO $$
DECLARE
    statement text;
    expected_constraint text;
    violated_constraint text;
BEGIN
    FOR statement IN SELECT s FROM (VALUES
        ('INSERT (:Employee&Person&Active&Staff {name: ''Ana''})-[e:ASSIGNED]->(:Team&Domestic) RETURN GRAPH_ID(e)'),
        ('INSERT (:Employee&Person&Active&Staff {name: ''Ana''})-[e:REPORTS]->(:Team&Domestic) RETURN GRAPH_ID(e)'),
        ('INSERT (:IMPLIES)-[e:KEYWORD]->(:Other) RETURN GRAPH_ID(e)'),
        ('INSERT (:IMPLIES)-[e:KEYWORD_BACK]->(:Other) RETURN GRAPH_ID(e)')
    ) AS cases(s) LOOP
        ASSERT EXISTS (SELECT FROM gql.execute('endpoint_implications', statement) AS t(id gql.graphid));
    END LOOP;
    FOR statement, expected_constraint IN SELECT * FROM (VALUES
        ('INSERT (:Employee&Person&Staff)-[e:ASSIGNED]->(:Domestic&Team) RETURN GRAPH_ID(e)', 'edge_source_type'),
        ('INSERT (:Employee&Person&Active&Staff&Extra)-[e:REPORTS]->(:Domestic&Team) RETURN GRAPH_ID(e)', 'edge_source_type'),
        ('INSERT (:Employee&Person&Active&Staff {name: ''Ana''})-[e:REPORTS]->(:Team) RETURN GRAPH_ID(e)', 'edge_target_type')
    ) AS cases(s, c) LOOP
        BEGIN
            PERFORM * FROM gql.execute('endpoint_implications', statement) AS t(id gql.graphid);
            RAISE EXCEPTION 'accepted an invalid endpoint for %', statement;
        EXCEPTION WHEN foreign_key_violation THEN
            GET STACKED DIAGNOSTICS violated_constraint = CONSTRAINT_NAME;
            ASSERT violated_constraint = expected_constraint;
        END;
    END LOOP;
END $$;
SELECT gql.execute_ddl('DROP GRAPH endpoint_implications') \gset

DO $$
DECLARE
    declaration text;
    endpoint text;
    property text;
BEGIN
    FOR declaration, endpoint, property IN SELECT * FROM (VALUES
        ('()', '()', ''),
        ('(blank)', '(blank)', ''),
        ('NODE TYPE Bare ()', '(Bare)', ''),
        ('NODE Bare', '(Bare)', ''),
        ('NODE TYPE LABEL AS blank', '(blank)', ''),
        ('(LABEL {note STRING NOT NULL})', '(LABEL)', '{note: ''value''}'),
        ('VERTEX TYPE {note STRING NOT NULL} AS blank', '(blank)', '{note: ''value''}'),
        ('({note STRING NOT NULL})', '()', '{note: ''value''}'),
        ('(=> {note STRING NOT NULL})', '()', '{note: ''value''}'),
        ('(IMPLIES => {note STRING NOT NULL})', '(IMPLIES)', '{note: ''value''}'),
        ('(LABEL => {note STRING NOT NULL})', '(LABEL)', '{note: ''value''}'),
        ('VERTEX TYPE => {note STRING NOT NULL} AS blank', '(blank)', '{note: ''value''}'),
        ('NODE TYPE IMPLIES => {note STRING NOT NULL}', '(IMPLIES)', '{note: ''value''}'),
        ('(=>)', '()', ''),
        ('(blank IMPLIES)', '(blank)', ''),
        ('NODE Named IMPLIES AS blank', '(blank)', '')
    ) AS cases(d, e, p) LOOP
        PERFORM gql.execute_ddl(format('CREATE GRAPH empty_shape { %s, %s-[:LINK]->() }',
                                       declaration, endpoint));
        ASSERT EXISTS (SELECT FROM gql.execute('empty_shape',
            format('INSERT (%s)-[e:LINK]->(%s) RETURN GRAPH_ID(e)', property, property))
            AS t(id gql.graphid)), declaration;
        PERFORM gql.execute_ddl('DROP GRAPH empty_shape');
    END LOOP;
END $$;

BEGIN;
DO $$
DECLARE
    loop_id gql.graphid;
    authority text;
BEGIN
    ASSERT (SELECT label = 'FREE' FROM gql.execute('TypedGraph',
        'MATCH ()-[e]->() WHERE GRAPH_ID(e) = 3 SET e:FREE, e = {} RETURN LABEL(e)') AS t(label text));
    UPDATE "TypedGraph".nodes SET labels = ARRAY['Person'], properties = '{"name":"relabeled"}' WHERE id = '2';
    ASSERT (SELECT label = 'LEADS' FROM gql.execute('TypedGraph',
        'MATCH ()-[e:FREE]->() SET e:LEADS RETURN LABEL(e)') AS t(label text));
    BEGIN
        PERFORM FROM gql.execute('TypedGraph',
            'MATCH (a)-[e:LEADS]->() SET a.name = ''rollback'', e:MENTIONS RETURN LABEL(e)') AS t(label text);
        RAISE EXCEPTION 'edge relabel failed to install its new target type';
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
        ASSERT authority = 'edge_target_type';
    END;
    ASSERT (SELECT label = 'LEADS' FROM "TypedGraph"._edge_type_keys WHERE id = '3');
    ASSERT NOT EXISTS (SELECT FROM "TypedGraph".nodes WHERE properties->>'name' = 'rollback');
    loop_id := gql.create_edge('TypedGraph', '2', '2', 'LEADS');
    ASSERT gql.delete_edge('TypedGraph', loop_id);
    ASSERT NOT EXISTS (SELECT FROM "TypedGraph"._edge_type_keys WHERE id = loop_id);
    ALTER TABLE "TypedGraph".edges DISABLE TRIGGER "00_edge_type_key";
    BEGIN
        PERFORM gql.create_edge('TypedGraph', '1', '2', 'FREE');
        RAISE EXCEPTION 'a native edge without an exact key row passed referential integrity';
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
        ASSERT authority = 'gql_edge_type_key';
    END;
END;
$$;
ROLLBACK;

BEGIN;
SELECT gql.execute_ddl('DROP GRAPH TypedGraph') \gset
DO $$ BEGIN
    ASSERT NOT EXISTS (SELECT FROM gql.graphs WHERE graph_name = 'TypedGraph');
END $$;
ROLLBACK;
DO $$ BEGIN
    ASSERT (SELECT count(*) FROM "TypedGraph".nodes) = 2;
    ASSERT (SELECT count(*) FROM pg_constraint WHERE conname = 'gql_graph_type' AND
            conrelid IN ('"TypedGraph".nodes'::regclass, '"TypedGraph".edges'::regclass)
            AND convalidated) = 2;
END $$;

ALTER TABLE "TypedGraph".nodes ENABLE ROW LEVEL SECURITY;
ALTER TABLE "TypedGraph".nodes FORCE ROW LEVEL SECURITY;
CREATE POLICY visible_person ON "TypedGraph".nodes USING (labels = ARRAY['Person']);
ALTER TABLE "TypedGraph".edges ENABLE ROW LEVEL SECURITY;
ALTER TABLE "TypedGraph".edges FORCE ROW LEVEL SECURITY;
CREATE POLICY visible_edge ON "TypedGraph".edges USING (true);
GRANT USAGE ON SCHEMA "TypedGraph" TO gql_ddl_writer;
GRANT SELECT ON "TypedGraph"._graph, "TypedGraph".nodes, "TypedGraph".edges TO gql_ddl_writer;
GRANT UPDATE (properties) ON "TypedGraph".nodes, "TypedGraph".edges TO gql_ddl_writer;
SET ROLE gql_ddl_writer;
DO $$
BEGIN
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH rejected ANY');
        RAISE EXCEPTION 'GQL DDL bypassed the database CREATE privilege';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH IF NOT EXISTS TypedGraph ANY');
        RAISE EXCEPTION 'conditional GQL DDL bypassed the database CREATE privilege';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('DROP GRAPH IF EXISTS TypedGraph');
        RAISE EXCEPTION 'GQL DDL bypassed graph ownership';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM gql.query('TypedGraph',
            'MATCH ()-[e:MEMBER_OF]->() RETURN GRAPH_ID(e)') AS t(id gql.graphid));
    ASSERT (SELECT id = '1' FROM gql.execute('TypedGraph',
            'MATCH (n:Person) SET n.age = 21 RETURN GRAPH_ID(n)') AS t(id gql.graphid));
    BEGIN
        PERFORM * FROM gql.execute('TypedGraph',
            'MATCH (n:Person) SET n.extra = 1 RETURN GRAPH_ID(n)') AS t(id gql.graphid);
        RAISE EXCEPTION 'an undeclared node property passed under forced RLS';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE "TypedGraph".edges SET properties = '{"since":null}' WHERE id = '3';
        RAISE EXCEPTION 'a null required edge property passed under forced RLS';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
END;
$$;
SET ROLE gql_ddl_owner;
ALTER POLICY visible_person ON "TypedGraph".nodes USING (id = '1');
ALTER POLICY visible_edge ON "TypedGraph".edges USING (id <> '3');
GRANT SELECT ON "TypedGraph"._edge_type_keys TO gql_ddl_writer;
GRANT SELECT, INSERT (kind) ON "TypedGraph"._ids TO gql_ddl_writer;
GRANT USAGE ON SEQUENCE "TypedGraph".id_seq TO gql_ddl_writer;
GRANT UPDATE (id, labels) ON "TypedGraph".nodes TO gql_ddl_writer;
GRANT INSERT ON "TypedGraph".edges TO gql_ddl_writer;
SET ROLE gql_ddl_writer;
DO $$
DECLARE
    authority text;
BEGIN
    ASSERT NOT EXISTS (SELECT FROM "TypedGraph".edges);
    ASSERT NOT EXISTS (SELECT FROM "TypedGraph"._edge_type_keys);
    BEGIN
        UPDATE "TypedGraph".nodes SET labels = ARRAY['Organization'], properties = '{}' WHERE id = '1';
        RAISE EXCEPTION 'a hidden incident edge lost its source type';
    EXCEPTION WHEN restrict_violation THEN
        GET STACKED DIAGNOSTICS authority = CONSTRAINT_NAME;
        ASSERT authority = 'edge_source_type';
    END;
    BEGIN
        PERFORM gql.create_edge('TypedGraph', '1', '2', 'MENTIONS');
        RAISE EXCEPTION 'a typed edge used an RLS-hidden endpoint';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
    ASSERT EXISTS (SELECT FROM gql.execute('TypedGraph',
        'MATCH (a) WHERE GRAPH_ID(a) = 1 INSERT (a)-[e:LEADS]->(a) RETURN GRAPH_ID(e)')
        AS t(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM "TypedGraph"._edge_type_keys);
END;
$$;
SET ROLE gql_ddl_owner;
SELECT gql.execute_ddl('DROP GRAPH TypedGraph') \gset
SELECT gql.execute_ddl('CREATE OR REPLACE PROPERTY GRAPH replace_graph TYPED GRAPH
    { (:A), (:B), EDGE Link (:A)-[:LINK]->(:B) }') \gset
SELECT id FROM gql.execute('replace_graph', 'INSERT (:A)-[e:LINK]->(:B) RETURN GRAPH_ID(e)',
    '{}', 1, 3) AS t(id gql.graphid) \gset
CREATE SCHEMA replacement_dependents;
CREATE VIEW replacement_dependents.graph_view AS SELECT id FROM replace_graph.nodes;
DO $$ BEGIN
    BEGIN
        PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH replace_graph ANY');
        RAISE EXCEPTION 'graph replacement dropped an external SQL view';
    EXCEPTION WHEN dependent_objects_still_exist THEN NULL;
    END;
    ASSERT (SELECT count(*) = 2 FROM replacement_dependents.graph_view);
    BEGIN
        PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH IF NOT EXISTS replace_graph ANY');
        RAISE EXCEPTION 'accepted both OR REPLACE and IF NOT EXISTS';
    EXCEPTION WHEN syntax_error THEN NULL;
    END;
END $$;
DROP VIEW replacement_dependents.graph_view;
BEGIN;
ALTER FUNCTION replace_graph._record_adjacency() SET SCHEMA replacement_dependents;
CREATE FUNCTION replace_graph._record_adjacency() RETURNS integer LANGUAGE sql AS 'SELECT 42';
DO $$ BEGIN
    BEGIN
        PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH replace_graph ANY');
        RAISE EXCEPTION 'graph replacement accepted an unrelated storage function';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
    END;
    ASSERT replace_graph._record_adjacency() = 42;
END $$;
ROLLBACK;
DROP SCHEMA replacement_dependents;
CREATE TABLE replace_graph.sentinel (value integer);
INSERT INTO replace_graph.sentinel VALUES (42);
DO $$ BEGIN
    BEGIN
        PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH replace_graph ANY');
        RAISE EXCEPTION 'graph replacement dropped an unrelated table';
    EXCEPTION WHEN dependent_objects_still_exist THEN NULL;
    END;
    ASSERT (SELECT value = 42 FROM replace_graph.sentinel);
    ASSERT (SELECT id = '3' FROM replace_graph.edges), 'failure must restore the original graph';
END $$;
DROP TABLE replace_graph.sentinel;
BEGIN READ ONLY;
DO $$ BEGIN
    BEGIN
        PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH replace_graph ANY');
        RAISE EXCEPTION 'graph replacement bypassed read-only transactions';
    EXCEPTION WHEN read_only_sql_transaction THEN NULL;
    END;
END $$;
ROLLBACK;
BEGIN;
SELECT gql.execute_ddl('CREATE OR REPLACE GRAPH replace_graph ANY') \gset
DO $$ BEGIN
    ASSERT NOT EXISTS (SELECT FROM replace_graph.nodes);
    ASSERT to_regclass('replace_graph._edge_type_keys') IS NULL;
    ASSERT gql.create_node('replace_graph', '{"arbitrary":1}') = '1';
END $$;
ROLLBACK;
DO $$ BEGIN
    ASSERT (SELECT id = '3' FROM replace_graph.edges), 'transaction rollback must restore the replaced graph';
    PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH replace_graph LIKE replace_graph');
    ASSERT NOT EXISTS (SELECT FROM replace_graph.edges);
    ASSERT (SELECT position('EDGE Link' IN _type_declaration) > 0 FROM replace_graph._graph);
    ASSERT (SELECT id = '3' FROM gql.execute('replace_graph',
        'INSERT (:A)-[e:LINK]->(:B) RETURN GRAPH_ID(e)', '{}', 1, 3) AS t(id gql.graphid)),
        'self LIKE must read the old declaration before replacement';
    BEGIN
        PERFORM gql.create_edge('replace_graph', '2', '1', 'LINK');
        RAISE EXCEPTION 'replacing with LIKE lost the endpoint restrictions';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
END $$;
GRANT USAGE ON SCHEMA replace_graph TO gql_ddl_writer;
GRANT SELECT ON replace_graph._graph, replace_graph.nodes, replace_graph.edges TO gql_ddl_writer;
RESET ROLE;
SELECT format('GRANT CREATE ON DATABASE %I TO gql_ddl_writer', current_database()) \gexec
SET ROLE gql_ddl_writer;
DO $$ BEGIN
    BEGIN
        PERFORM gql.execute_ddl('CREATE OR REPLACE GRAPH replace_graph ANY');
        RAISE EXCEPTION 'graph replacement bypassed graph ownership';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    ASSERT (SELECT id = '3' FROM replace_graph.edges);
END $$;
RESET ROLE;
SELECT format('REVOKE CREATE ON DATABASE %I FROM gql_ddl_writer', current_database()) \gexec
SET ROLE gql_ddl_owner;
SELECT gql.execute_ddl('DROP GRAPH replace_graph') \gset
RESET ROLE;
REVOKE USAGE ON SCHEMA gql FROM gql_ddl_owner, gql_ddl_writer;
SELECT format('REVOKE CREATE ON DATABASE %I FROM gql_ddl_owner', current_database()) \gexec
DROP ROLE gql_ddl_owner, gql_ddl_writer;
DO $$
DECLARE
    name text;
    edge gql.graphid;
BEGIN
    PERFORM gql.execute_ddl($gql$
        CREATE GRAPH variants {
            NODE A (:A), NODE B (:B), NODE C (:C),
            DIRECTED EDGE Link LABEL `M%$sync$` {since INTEGER NOT NULL, note STRING} CONNECTING (A TO B),
            EDGE Link (C)-[:`M%$sync$` {note STRING, since INTEGER NOT NULL}]->()
        }
    $gql$);
    PERFORM FROM gql.execute('variants', 'INSERT (a:A), (:B), (:C) RETURN GRAPH_ID(a)') AS q(id gql.graphid);
    PERFORM gql.create_edge('variants', '1', '2', 'M%$sync$', '{"since":2020}');
    SELECT id INTO STRICT edge FROM gql.execute('variants',
        'MATCH (a:C), (b:A) INSERT (a)-[e:`M%$sync$` {since: 2021}]->(b) RETURN GRAPH_ID(e)')
        AS q(id gql.graphid);
    BEGIN
        PERFORM gql.create_edge('variants', '1', '3', 'M%$sync$', '{"since":2020}');
        RAISE EXCEPTION 'independent source and target alternatives widened the declared pair';
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS name = CONSTRAINT_NAME;
        ASSERT name = 'edge_endpoint_pair';
    END;
    UPDATE variants.edges SET properties = '{"since":2022}' WHERE id = edge;
    ASSERT (SELECT properties = '{"since":2022}' FROM variants.edges WHERE id = edge);
    ASSERT (SELECT labels = ARRAY['B'] FROM gql.execute('variants',
        'MATCH (n:B) SET n:B RETURN LABELS(n)') AS q(labels text[]));
    BEGIN
        PERFORM FROM gql.execute('variants', 'MATCH (n:B) REMOVE n:B RETURN LABELS(n)')
            AS q(labels text[]);
        RAISE EXCEPTION 'GQL REMOVE bypassed the closed graph type';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        WITH reserved AS (INSERT INTO variants._ids (kind) VALUES ('e') RETURNING id)
        INSERT INTO variants.edges (id, source, target, label, properties)
        SELECT id, '2', '1', 'M%$sync$', '{"since":2020}' FROM reserved;
        RAISE EXCEPTION 'direct SQL inserted an undeclared typed pair';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
    BEGIN
        PERFORM gql.execute_ddl('CREATE GRAPH rejected {
            (:A), (:B), (:A)-[:NEXT {p INTEGER}]->(:B), (:B)-[:NEXT {p INTEGER NOT NULL}]->(:A)
        }');
        RAISE EXCEPTION 'accepted inconsistent property constraints for one edge label';
    EXCEPTION WHEN datatype_mismatch THEN NULL;
    END;
    ASSERT (SELECT id = '1' FROM gql.execute('variants',
        'MATCH (n:A) DETACH DELETE n RETURN GRAPH_ID(n)', '{}', 1, 3) AS q(id gql.graphid));
    ASSERT NOT EXISTS (SELECT FROM variants.edges) AND NOT EXISTS (SELECT FROM variants._edge_type_keys),
        'closed-graph detach must delete all incident edges and their endpoint keys';
    ASSERT (SELECT count(*) = 2 FROM variants.nodes), 'detaching a node does not delete its neighbors';
    PERFORM gql.execute_ddl('DROP GRAPH variants');
END $$;
DROP EXTENSION pg_gql;
SELECT 'GQL graph DDL checks passed';
