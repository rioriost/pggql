// SPDX-License-Identifier: MIT

import com.fasterxml.jackson.databind.ObjectMapper;
import java.time.Duration;
import java.util.Locale;
import java.util.Map;
import org.neo4j.driver.AuthTokens;
import org.neo4j.driver.GraphDatabase;
import org.neo4j.driver.Session;
import org.neo4j.driver.SessionConfig;
import org.neo4j.driver.TransactionConfig;

class BenchSnb {
    private static final Map<String, String> QUERIES = Map.of(
        "is3", """
            MATCH (a:Person {sid:$a})-[e:KNOWS]-(f:Person)
            USING INDEX SEEK a:Person(sid)
            RETURN f.sid AS person_id, f.first_name AS first_name, f.last_name AS last_name, e.created AS created
            ORDER BY created DESC, person_id
            """,
        "ic6", """
            MATCH (a:Person {sid:$a})-[:KNOWS]-{1,2}(f:Person)
            USING INDEX SEEK a:Person(sid)
            WHERE a <> f
            WITH DISTINCT f
            MATCH (f)<-[:HAS_CREATOR]-(m:Message)-[:HAS_TAG]->(t:Tag {sid:$b}), (m)-[:HAS_TAG]->(o:Tag)
            USING INDEX SEEK t:Tag(sid)
            WHERE o <> t
            RETURN o.name AS tag_name, count(DISTINCT m) AS post_count
            ORDER BY post_count DESC, tag_name LIMIT 10
            """,
        "ic8", """
            MATCH (author:Person)<-[:HAS_CREATOR]-(reply:Message)-[:REPLY_OF]->(m:Message)-[:HAS_CREATOR]->(a:Person {sid:$a})
            USING INDEX SEEK a:Person(sid)
            RETURN author.sid AS person_id, author.first_name AS first_name, author.last_name AS last_name,
                   reply.sid AS comment_id, reply.content AS content, reply.created AS created
            ORDER BY created DESC, comment_id LIMIT 20
            """,
        "ic9", """
            MATCH (a:Person {sid:$a})-[:KNOWS]-{1,2}(f:Person)
            USING INDEX SEEK a:Person(sid)
            WHERE a <> f
            WITH DISTINCT f
            MATCH (f)<-[:HAS_CREATOR]-(m:Message)
            WHERE m.created < $b
            RETURN f.sid AS person_id, f.first_name AS first_name, f.last_name AS last_name,
                   m.sid AS message_id, m.content AS content, m.created AS created
            ORDER BY created DESC, message_id LIMIT 20
            """,
        "ic13", """
            MATCH (a:Person {sid:$a}), (b:Person {sid:$b})
            USING INDEX SEEK a:Person(sid)
            USING INDEX SEEK b:Person(sid)
            OPTIONAL MATCH p = ANY SHORTEST (a)-[:KNOWS]-{0,}(b)
            RETURN coalesce(length(p), -1) AS hops
            """);

    record Input(String workload, int seq, Map<String, Object> parameters) {}

    private static void load(Session session, String table, String body) {
        session.run("""
            LOAD CSV WITH HEADERS FROM 'file:///%s.csv' AS row
            CALL (row) {
                %s
            } IN TRANSACTIONS OF 5000 ROWS
            """.formatted(table, body)).consume();
    }

    public static void main(String[] args) throws Exception {
        int warmup = Integer.parseInt(args[0]);
        int samples = Integer.parseInt(args[1]);
        boolean extended = Boolean.parseBoolean(args[2]);
        var json = new ObjectMapper();
        var config = TransactionConfig.builder().withTimeout(Duration.ofSeconds(30)).build();
        try (var driver = GraphDatabase.driver("bolt://127.0.0.1:7687", AuthTokens.none());
             var session = driver.session(SessionConfig.forDatabase("neo4j"))) {
            session.run("CREATE CONSTRAINT snb_person FOR (n:Person) REQUIRE n.sid IS UNIQUE").consume();
            session.run("CREATE CONSTRAINT snb_message FOR (n:Message) REQUIRE n.sid IS UNIQUE").consume();
            load(session, "person", """
                CREATE (:Person {sid:toInteger(row.id), first_name:row.first_name, last_name:row.last_name})
                """);
            load(session, "message", """
                MATCH (a:Person {sid:toInteger(row.author)})
                CREATE (:Message {sid:toInteger(row.id), created:toInteger(row.created),
                                  content:coalesce(row.content, '')})-[:HAS_CREATOR]->(a)
                """);
            load(session, "knows", """
                MATCH (a:Person {sid:toInteger(row.src)}), (b:Person {sid:toInteger(row.dst)})
                CREATE (a)-[:KNOWS {created:toInteger(row.created)}]->(b)
                """);
            long people = session.run("MATCH (:Person) RETURN count(*)").single().get(0).asLong();
            long messages = session.run("MATCH (:Message) RETURN count(*)").single().get(0).asLong();
            long creators = session.run("MATCH ()-[:HAS_CREATOR]->() RETURN count(*)").single().get(0).asLong();
            long knows = session.run("MATCH ()-[:KNOWS]->() RETURN count(*)").single().get(0).asLong();
            if (messages != creators) {
                throw new IllegalStateException("mismatched message and HAS_CREATOR counts");
            }
            System.out.printf("loaded,%d,%d,%d%n", people, knows, messages);
            if (extended) {
                session.run("CREATE CONSTRAINT snb_tag FOR (n:Tag) REQUIRE n.sid IS UNIQUE").consume();
                load(session, "tag", "CREATE (:Tag {sid:toInteger(row.id), name:row.name})");
                load(session, "reply", """
                    MATCH (c:Message {sid:toInteger(row.comment_id)}), (m:Message {sid:toInteger(row.parent_id)})
                    CREATE (c)-[:REPLY_OF]->(m)
                    """);
                load(session, "post_tag", """
                    MATCH (m:Message {sid:toInteger(row.post_id)}), (t:Tag {sid:toInteger(row.tag_id)})
                    CREATE (m)-[:HAS_TAG]->(t)
                    """);
                long replies = session.run("MATCH ()-[:REPLY_OF]->() RETURN count(*)").single().get(0).asLong();
                long tags = session.run("MATCH (:Tag) RETURN count(*)").single().get(0).asLong();
                long postTags = session.run("MATCH ()-[:HAS_TAG]->() RETURN count(*)").single().get(0).asLong();
                System.out.printf("loaded_extended,%d,%d,%d%n", replies, tags, postTags);
            }

            var inputs = session.run("""
                LOAD CSV WITH HEADERS FROM 'file:///parameters.csv' AS row
                RETURN row.workload AS workload, toInteger(row.seq) AS seq, toInteger(row.a) AS a, toInteger(row.b) AS b
                ORDER BY workload DESC, seq
                """).list(row -> new Input(row.get("workload").asString(), row.get("seq").asInt(),
                                           Map.of("a", row.get("a").asLong(), "b", row.get("b").asLong())));
            for (var input : inputs) {
                var rows = session.run(QUERIES.get(input.workload()), input.parameters(), config).list();
                System.out.printf("check,%s,%d,%s%n", input.workload(), input.seq(),
                                  json.writeValueAsString(rows.stream().map(row -> row.asMap()).toList()));
            }
            for (int trial = 0; trial < warmup + samples; trial++) {
                for (var input : inputs) {
                    long started = System.nanoTime();
                    session.run(QUERIES.get(input.workload()), input.parameters(), config).list();
                    long elapsed = System.nanoTime() - started;
                    System.out.printf(Locale.ROOT, "elapsed,%s,%d,%.3f%n", input.workload(), input.seq(), elapsed / 1e6);
                }
            }
        }
    }
}
