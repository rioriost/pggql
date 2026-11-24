-- SPDX-License-Identifier: MIT
\set ON_ERROR_STOP on
SET client_min_messages = warning;
SET jit = off;
SET max_parallel_workers_per_gather = 0;
SET work_mem = '4MB';

\if :{?extended}
\else
\set extended off
\endif
\if :{?covering_edges}
\else
\set covering_edges off
\endif
\if :{?covering_paths}
\else
\set covering_paths off
\endif
CREATE TEMP TABLE person (id bigint PRIMARY KEY, first_name text NOT NULL, last_name text NOT NULL);
CREATE TEMP TABLE knows (src bigint NOT NULL, dst bigint NOT NULL, created bigint NOT NULL);
CREATE TEMP TABLE message (id bigint PRIMARY KEY, author bigint NOT NULL, created bigint NOT NULL, content text NOT NULL);
CREATE TEMP TABLE input (workload text, seq integer, a bigint, b bigint, PRIMARY KEY (workload, seq));
CREATE TEMP TABLE person_key (id bigint PRIMARY KEY, gid bigint NOT NULL);
CREATE TEMP TABLE message_key (id bigint PRIMARY KEY, gid bigint NOT NULL);
CREATE TEMP TABLE tag_key (id bigint PRIMARY KEY, gid bigint NOT NULL);
\copy person FROM '/fixture/person.csv' (FORMAT csv, HEADER)
\copy knows FROM '/fixture/knows.csv' (FORMAT csv, HEADER)
\copy message FROM '/fixture/message.csv' (FORMAT csv, HEADER, FORCE_NOT_NULL (content))
\copy input FROM '/fixture/parameters.csv' (FORMAT csv, HEADER)
\if :extended
CREATE TEMP TABLE reply (comment_id bigint PRIMARY KEY, parent_id bigint NOT NULL);
CREATE TEMP TABLE tag (id bigint PRIMARY KEY, name text UNIQUE NOT NULL);
CREATE TEMP TABLE post_tag (post_id bigint, tag_id bigint, PRIMARY KEY (post_id, tag_id));
\copy reply FROM '/fixture/reply.csv' (FORMAT csv, HEADER)
\copy tag FROM '/fixture/tag.csv' (FORMAT csv, HEADER)
\copy post_tag FROM '/fixture/post_tag.csv' (FORMAT csv, HEADER)
\endif

BEGIN;
\if :use_age
CREATE EXTENSION age;
LOAD 'age';
SET search_path = ag_catalog, pg_catalog, public;
SELECT create_graph('snb') \gset
SELECT create_vlabel('snb', 'Person') \gset
SELECT create_vlabel('snb', 'Message') \gset
SELECT create_elabel('snb', 'KNOWS') \gset
SELECT create_elabel('snb', 'HAS_CREATOR') \gset
WITH made AS (
    INSERT INTO snb."Person"(properties)
    SELECT jsonb_build_object('sid', id, 'first_name', first_name, 'last_name', last_name)::text::agtype
    FROM person RETURNING id, properties
)
INSERT INTO person_key
SELECT (properties->'"sid"')::bigint, id::text::bigint FROM made;
WITH made AS (
    INSERT INTO snb."Message"(properties)
    SELECT jsonb_build_object('sid', id, 'created', created, 'content', content)::text::agtype
    FROM message RETURNING id, properties
)
INSERT INTO message_key
SELECT (properties->'"sid"')::bigint, id::text::bigint FROM made;
INSERT INTO snb."KNOWS"(start_id, end_id, properties)
SELECT a.gid::text::graphid, b.gid::text::graphid, jsonb_build_object('created', k.created)::text::agtype
FROM knows k JOIN person_key a ON a.id = k.src JOIN person_key b ON b.id = k.dst;
INSERT INTO snb."HAS_CREATOR"(start_id, end_id)
SELECT m.gid::text::graphid, a.gid::text::graphid
FROM message i JOIN message_key m USING (id) JOIN person_key a ON a.id = i.author;
CREATE INDEX ON snb."KNOWS"(start_id);
CREATE INDEX ON snb."KNOWS"(end_id);
CREATE INDEX ON snb."HAS_CREATOR"(end_id);
\if :extended
SELECT create_vlabel('snb', 'Tag') \gset
SELECT create_elabel('snb', 'REPLY_OF') \gset
SELECT create_elabel('snb', 'HAS_TAG') \gset
WITH made AS (
    INSERT INTO snb."Tag"(properties)
    SELECT jsonb_build_object('sid', id, 'name', name)::text::agtype
    FROM tag RETURNING id, properties
)
INSERT INTO tag_key
SELECT (properties->'"sid"')::bigint, id::text::bigint FROM made;
INSERT INTO snb."REPLY_OF"(start_id, end_id)
SELECT c.gid::text::graphid, p.gid::text::graphid
FROM reply r JOIN message_key c ON c.id = r.comment_id JOIN message_key p ON p.id = r.parent_id;
INSERT INTO snb."HAS_TAG"(start_id, end_id)
SELECT p.gid::text::graphid, t.gid::text::graphid
FROM post_tag r JOIN message_key p ON p.id = r.post_id JOIN tag_key t ON t.id = r.tag_id;
CREATE INDEX ON snb."REPLY_OF"(end_id);
CREATE INDEX ON snb."HAS_TAG"(start_id);
CREATE INDEX ON snb."HAS_TAG"(end_id);
CREATE INDEX ON snb."HAS_CREATOR"(start_id);
\endif
COMMIT;
VACUUM (ANALYZE) snb."Person", snb."Message", snb."KNOWS", snb."HAS_CREATOR";
\if :extended
VACUUM (ANALYZE) snb."Tag", snb."REPLY_OF", snb."HAS_TAG";
SELECT format('loaded_extended,%s,%s,%s', (SELECT count(*) FROM snb."REPLY_OF"),
              (SELECT count(*) FROM snb."Tag"), (SELECT count(*) FROM snb."HAS_TAG"));
\endif

SELECT format('version,PostgreSQL %s / AGE %s', current_setting('server_version'), extversion)
FROM pg_extension WHERE extname = 'age';
SELECT format('loaded,%s,%s,%s', (SELECT count(*) FROM snb."Person"),
              (SELECT count(*) FROM snb."KNOWS"), (SELECT count(*) FROM snb."HAS_CREATOR"))
WHERE (SELECT count(*) FROM snb."Message") = (SELECT count(*) FROM message);

CREATE TEMP TABLE workload AS
SELECT i.workload, i.seq, CASE i.workload
    WHEN 'is3' THEN format($sql$
        SELECT person_id::bigint, first_name::text, last_name::text, created::bigint
        FROM cypher('snb', $cypher$
            MATCH (a:Person)-[e:KNOWS]-(f:Person) WHERE id(a) = %s
            RETURN f.sid AS person_id, f.first_name AS first_name, f.last_name AS last_name,
                   e.created AS created ORDER BY created DESC, person_id
        $cypher$) AS r(person_id agtype, first_name agtype, last_name agtype, created agtype)
    $sql$, a.gid)
    WHEN 'ic6' THEN format($sql$
        SELECT tag_name::text, post_count::bigint
        FROM cypher('snb', $cypher$
            MATCH (a:Person)-[:KNOWS*1..2]-(f:Person) WHERE id(a) = %1$s AND id(f) <> %1$s
            WITH DISTINCT f
            MATCH (f)<-[:HAS_CREATOR]-(m:Message)-[:HAS_TAG]->(t:Tag), (m)-[:HAS_TAG]->(o:Tag)
            WHERE id(t) = %2$s AND id(o) <> %2$s
            RETURN o.name AS tag_name, count(DISTINCT m) AS post_count
            ORDER BY post_count DESC, tag_name LIMIT 10
        $cypher$) AS r(tag_name agtype, post_count agtype)
    $sql$, a.gid, t.gid)
    WHEN 'ic8' THEN format($sql$
        SELECT person_id::bigint, first_name::text, last_name::text, comment_id::bigint,
               content::text, created::bigint
        FROM cypher('snb', $cypher$
            MATCH (author:Person)<-[:HAS_CREATOR]-(reply:Message)-[:REPLY_OF]->(m:Message)-[:HAS_CREATOR]->(a:Person)
            WHERE id(a) = %s
            RETURN author.sid AS person_id, author.first_name AS first_name, author.last_name AS last_name,
                   reply.sid AS comment_id, reply.content AS content, reply.created AS created
            ORDER BY created DESC, comment_id LIMIT 20
        $cypher$) AS r(person_id agtype, first_name agtype, last_name agtype, comment_id agtype,
                      content agtype, created agtype)
    $sql$, a.gid)
    WHEN 'ic9' THEN format($sql$
        SELECT person_id::bigint, first_name::text, last_name::text, message_id::bigint,
               content::text, created::bigint
        FROM cypher('snb', $cypher$
            MATCH (a:Person)-[:KNOWS*1..2]-(f:Person) WHERE id(a) = %1$s AND id(f) <> %1$s
            WITH DISTINCT f
            MATCH (f)<-[:HAS_CREATOR]-(m:Message) WHERE m.created < %2$s
            RETURN f.sid AS person_id, f.first_name AS first_name, f.last_name AS last_name,
                   m.sid AS message_id, m.content AS content, m.created AS created
            ORDER BY created DESC, message_id LIMIT 20
        $cypher$) AS r(person_id agtype, first_name agtype, last_name agtype, message_id agtype,
                      content agtype, created agtype)
    $sql$, a.gid, i.b)
    WHEN 'ic13' THEN format($sql$
        SELECT coalesce((SELECT age_length(path)::bigint FROM age_shortest_path(
            '"snb"', '%s', '%s', '"KNOWS"', '"any"', '0', NULL) AS path), -1) AS hops
    $sql$, a.gid, b.gid)
END AS stmt
FROM input i JOIN person_key a ON a.id = i.a
LEFT JOIN person_key b ON i.workload = 'ic13' AND b.id = i.b
LEFT JOIN tag_key t ON i.workload = 'ic6' AND t.id = i.b;

\else
CREATE EXTENSION pg_gql;
SELECT gql.create_graph('snb') \gset
INSERT INTO person_key
SELECT id, gql.create_node('snb', jsonb_build_object('sid', id, 'first_name', first_name, 'last_name', last_name))::bigint
FROM person;
INSERT INTO message_key
SELECT id, gql.create_node('snb', jsonb_build_object('sid', id, 'created', created, 'content', content))::bigint
FROM message;
\if :extended
INSERT INTO tag_key
SELECT id, gql.create_node('snb', jsonb_build_object('sid', id, 'name', name))::bigint FROM tag;
\endif
UPDATE snb.nodes SET labels = ARRAY[CASE WHEN properties ? 'first_name' THEN 'Person'
                                       WHEN properties ? 'name' THEN 'Tag' ELSE 'Message' END];
SELECT count(gql.create_edge('snb', a.gid::gql.graphid, b.gid::gql.graphid, 'KNOWS',
                             jsonb_build_object('created', k.created)))
FROM knows k JOIN person_key a ON a.id = k.src JOIN person_key b ON b.id = k.dst \gset
SELECT count(gql.create_edge('snb', m.gid::gql.graphid, a.gid::gql.graphid, 'HAS_CREATOR'))
FROM message i JOIN message_key m USING (id) JOIN person_key a ON a.id = i.author \gset
\if :extended
SELECT count(gql.create_edge('snb', c.gid::gql.graphid, p.gid::gql.graphid, 'REPLY_OF'))
FROM reply r JOIN message_key c ON c.id = r.comment_id JOIN message_key p ON p.id = r.parent_id \gset
SELECT count(gql.create_edge('snb', p.gid::gql.graphid, t.gid::gql.graphid, 'HAS_TAG'))
FROM post_tag r JOIN message_key p ON p.id = r.post_id JOIN tag_key t ON t.id = r.tag_id \gset
\endif
CREATE INDEX message_recency ON snb.nodes (((properties->>'created')::bigint) DESC, ((properties->>'sid')::bigint))
WHERE labels @> ARRAY['Message'];
\if :covering_paths
CREATE INDEX edge_path_by_target_label ON snb.edges (target, label) INCLUDE (source, id);
CREATE INDEX edge_path_by_source_label ON snb.edges (source, label) INCLUDE (target, id);
\elif :covering_edges
CREATE INDEX edge_by_target_label ON snb.edges (target, label) INCLUDE (source);
CREATE INDEX edge_by_source_label ON snb.edges (source, label) INCLUDE (target);
\endif
COMMIT;
VACUUM (ANALYZE) snb.nodes, snb.edges;

SELECT format('version,PostgreSQL %s / pg_gql %s', current_setting('server_version'), extversion)
FROM pg_extension WHERE extname = 'pg_gql';
SELECT format('loaded,%s,%s,%s', (SELECT count(*) FROM snb.nodes WHERE labels = ARRAY['Person']),
              count(*) FILTER (WHERE label = 'KNOWS'), count(*) FILTER (WHERE label = 'HAS_CREATOR'))
FROM snb.edges
HAVING (SELECT count(*) FROM snb.nodes WHERE labels = ARRAY['Message']) = (SELECT count(*) FROM message);
\if :extended
SELECT format('loaded_extended,%s,%s,%s', count(*) FILTER (WHERE label = 'REPLY_OF'),
              (SELECT count(*) FROM snb.nodes WHERE labels = ARRAY['Tag']),
              count(*) FILTER (WHERE label = 'HAS_TAG'))
FROM snb.edges;
\endif

CREATE TEMP TABLE workload AS
SELECT i.workload, i.seq, CASE i.workload
    WHEN 'is3' THEN format($sql$
        SELECT * FROM gql.query('snb', $gql$
            MATCH (a:Person)-[e:KNOWS]-(f:Person) WHERE GRAPH_ID(a) = $a
            RETURN CAST(f.sid AS BIGINT) AS person_id, CAST(f.first_name AS STRING),
                   CAST(f.last_name AS STRING), CAST(e.created AS BIGINT) AS created
            ORDER BY created DESC, person_id
        $gql$, '{"a":%s}', 1000000, 1000000)
        AS r(person_id bigint, first_name text, last_name text, created bigint)
    $sql$, a.gid)
    WHEN 'ic6' THEN format($sql$
        -- Seed each composed pattern independently before joining its bindings.
        SELECT * FROM gql.query('snb', $gql$
            MATCH TRAIL (a:Person WHERE GRAPH_ID(a) = $a)-[:KNOWS]-{1,2}(f:Person WHERE GRAPH_ID(f) <> $a),
                        (t:Tag WHERE GRAPH_ID(t) = $tag)<-[:HAS_TAG]-(m:Message)-[:HAS_CREATOR]->(f),
                        (t:Tag WHERE GRAPH_ID(t) = $tag)<-[:HAS_TAG]-(m)-[:HAS_TAG]->(o:Tag WHERE GRAPH_ID(o) <> $tag)
            RETURN CAST(o.name AS STRING) AS tag_name, COUNT(DISTINCT m) AS post_count
            GROUP BY tag_name ORDER BY post_count DESC, tag_name LIMIT 10
        $gql$, '{"a":%s,"tag":%s}', 10, 1000000) AS r(tag_name text, post_count bigint)
    $sql$, a.gid, t.gid)
    WHEN 'ic8' THEN format($sql$
        SELECT * FROM gql.query('snb', $gql$
            MATCH (author:Person)<-[:HAS_CREATOR]-(reply:Message)-[:REPLY_OF]->(m:Message)-[:HAS_CREATOR]->(a:Person)
            WHERE GRAPH_ID(a) = $a
            RETURN CAST(author.sid AS BIGINT) AS person_id, CAST(author.first_name AS STRING),
                   CAST(author.last_name AS STRING), CAST(reply.sid AS BIGINT) AS comment_id,
                   CAST(reply.content AS STRING), CAST(reply.created AS BIGINT) AS created
            ORDER BY created DESC, comment_id LIMIT 20
        $gql$, '{"a":%s}', 20, 1000000)
        AS r(person_id bigint, first_name text, last_name text, comment_id bigint, content text, created bigint)
    $sql$, a.gid)
    WHEN 'ic9' THEN format($sql$
        WITH friends AS (
            SELECT id FROM gql.query('snb', $gql$
                MATCH TRAIL (a:Person)-[:KNOWS]-{1,2}(f:Person)
                WHERE GRAPH_ID(a) = $a AND GRAPH_ID(f) <> $a RETURN DISTINCT GRAPH_ID(f)
            $gql$, '{"a":%s}', 1000000, 1000000) AS r(id gql.graphid)
        ), recent AS MATERIALIZED (
            SELECT author.id AS friend_key, m.id AS message_key,
                   (m.properties->>'sid')::bigint AS message_id, (m.properties->>'created')::bigint AS created
            FROM snb.nodes m
            CROSS JOIN LATERAL (
                SELECT e.target AS id FROM snb.edges e
                WHERE e.source OPERATOR(gql.=) m.id AND e.label = 'HAS_CREATOR'
                  AND e.target OPERATOR(gql.=) ANY (ARRAY(SELECT id FROM friends))
                -- Keep recency as the outer scan so LIMIT can stop it.
                OFFSET 0
            ) author
            WHERE m.labels @> ARRAY['Message'] AND (m.properties->>'created')::bigint < %s
            ORDER BY created DESC, message_id LIMIT 20
        )
        SELECT (f.properties->>'sid')::bigint AS person_id, f.properties->>'first_name' AS first_name,
               f.properties->>'last_name' AS last_name, r.message_id, m.properties->>'content' AS content, r.created
        FROM recent r JOIN snb.nodes f ON f.id OPERATOR(gql.=) r.friend_key
        JOIN snb.nodes m ON m.id OPERATOR(gql.=) r.message_key
        ORDER BY r.created DESC, r.message_id
    $sql$, a.gid, i.b)
    WHEN 'ic13' THEN format($sql$
        SELECT coalesce((SELECT hops FROM gql.query('snb', $gql$
            MATCH ANY SHORTEST WALK p = (a:Person)-[:KNOWS]-{0,}(b:Person)
            WHERE GRAPH_ID(a) = $a AND GRAPH_ID(b) = $b RETURN PATH_LENGTH(p)
        $gql$, '{"a":%s,"b":%s}', 1, 1000000) AS r(hops integer)), -1) AS hops
    $sql$, a.gid, b.gid)
END AS stmt
FROM input i JOIN person_key a ON a.id = i.a
LEFT JOIN person_key b ON i.workload = 'ic13' AND b.id = i.b
LEFT JOIN tag_key t ON i.workload = 'ic6' AND t.id = i.b;
\endif

SET statement_timeout = '30s';
SELECT format('SELECT %L || coalesce(jsonb_agg(to_jsonb(r))::text, ''[]'') FROM (%s) r;',
              format('check,%s,%s,', workload, seq), stmt)
FROM workload ORDER BY workload DESC, seq \gexec

\o /dev/null
\timing on
SELECT stmt FROM generate_series(1, :warmup + :samples) AS trial CROSS JOIN workload
ORDER BY trial, workload DESC, seq \gexec
\timing off
\o
