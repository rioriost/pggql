// SPDX-License-Identifier: MIT

import com.fasterxml.jackson.databind.ObjectMapper;
import java.time.Duration;
import java.util.Locale;
import org.neo4j.driver.AuthTokens;
import org.neo4j.driver.GraphDatabase;
import org.neo4j.driver.SessionConfig;
import org.neo4j.driver.TransactionConfig;

class BenchLsqb {
    record Input(String workload, int seq, String query) {}

    public static void main(String[] args) throws Exception {
        int warmup = Integer.parseInt(args[0]);
        int samples = Integer.parseInt(args[1]);
        var json = new ObjectMapper();
        var config = TransactionConfig.builder().withTimeout(Duration.ofSeconds(30)).build();
        try (var driver = GraphDatabase.driver("bolt://127.0.0.1:7687", AuthTokens.none());
             var session = driver.session(SessionConfig.forDatabase("neo4j"))) {
            session.run("CREATE CONSTRAINT lsqb_vertex FOR (n:Vertex) REQUIRE n.sid IS UNIQUE").consume();
            session.run("""
                LOAD CSV WITH HEADERS FROM 'file:///vertex.csv' AS row
                CALL (row) {
                    CREATE (:Vertex:$(row.label) {sid:toInteger(row.sid)})
                } IN TRANSACTIONS OF 5000 ROWS
                """).consume();
            session.run("""
                LOAD CSV WITH HEADERS FROM 'file:///edge.csv' AS row
                CALL (row) {
                    MATCH (a:Vertex {sid:toInteger(row.src)}), (b:Vertex {sid:toInteger(row.dst)})
                    CREATE (a)-[:$(row.label)]->(b)
                } IN TRANSACTIONS OF 5000 ROWS
                """).consume();
            long vertices = session.run("MATCH (:Vertex) RETURN count(*)").single().get(0).asLong();
            long edges = session.run("MATCH ()-->() RETURN count(*)").single().get(0).asLong();
            System.out.printf("loaded,%d,%d%n", vertices, edges);
            var inputs = session.run("""
                LOAD CSV WITH HEADERS FROM 'file:///parameters.csv' AS row
                RETURN row.workload AS workload, toInteger(row.seq) AS seq, row.neo AS query
                ORDER BY workload DESC, seq
                """).list(row -> new Input(row.get("workload").asString(), row.get("seq").asInt(),
                                           row.get("query").asString()));
            for (var input : inputs) {
                var rows = session.run(input.query(), config).list();
                System.out.printf("check,%s,%d,%s%n", input.workload(), input.seq(),
                                  json.writeValueAsString(rows.stream().map(row -> row.asMap()).toList()));
            }
            for (int trial = 0; trial < warmup + samples; trial++) {
                for (var input : inputs) {
                    long started = System.nanoTime();
                    session.run(input.query(), config).list();
                    long elapsed = System.nanoTime() - started;
                    System.out.printf(Locale.ROOT, "elapsed,%s,%d,%.3f%n", input.workload(), input.seq(), elapsed / 1e6);
                }
            }
        }
    }
}
