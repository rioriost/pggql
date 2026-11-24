// SPDX-License-Identifier: MIT

import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import org.neo4j.driver.AuthTokens;
import org.neo4j.driver.GraphDatabase;
import org.neo4j.driver.SessionConfig;
import org.neo4j.driver.TransactionConfig;

class BenchShortest {
    record Case(String name, int start, int end, String selector, long rows, long hops) {}

    public static void main(String[] args) {
        int width = Integer.parseInt(args[0]);
        int warmup = Integer.parseInt(args[1]);
        int samples = Integer.parseInt(args[2]);
        int background = Integer.parseInt(args[3]);
        int reachable = Integer.parseInt(args[4]);
        int baseNodes = 10 + 4 * width;
        var cases = List.of(
            new Case("chain_any", 5, 10, "ANY", 1, 5),
            new Case("wide_any", 1, 2, "ANY", 1, 2),
            new Case("wide_all", 1, 2, "ALL", 3, 2),
            new Case("wide_miss", 1, 3, "ANY", 0, -1));
        var edges = new ArrayList<>(List.of(List.of(1, 4), List.of(4, 2), List.of(4, 2), List.of(4, 2)));
        for (int i = 5; i < 10; i++) {
            edges.add(List.of(i, i + 1));
        }
        for (int i = 0; i < width; i++) {
            edges.add(List.of(1, 11 + i));
        }
        for (int layer = 0; layer < 3; layer++) {
            for (int src = 0; src < width; src++) {
                for (int dst = 0; dst < width; dst++) {
                    edges.add(List.of(11 + layer * width + src, 11 + (layer + 1) * width + dst));
                }
            }
        }

        var config = TransactionConfig.builder().withTimeout(Duration.ofSeconds(30)).build();
        try (var driver = GraphDatabase.driver("bolt://127.0.0.1:7687", AuthTokens.none());
             var session = driver.session(SessionConfig.forDatabase("neo4j"))) {
            session.run("CREATE CONSTRAINT compare_vertex_key FOR (n:Vertex) REQUIRE n.k IS UNIQUE").consume();
            session.run("UNWIND range(1,$nodes) AS k CREATE (:Vertex {k:k})",
                        Map.of("nodes", baseNodes)).consume();
            session.run("UNWIND $edges AS e MATCH (a:Vertex {k:e[0]}), (b:Vertex {k:e[1]}) CREATE (a)-[:LINK]->(b)",
                        Map.of("edges", edges)).consume();
            for (int first = 1; first <= background / 2;) {
                boolean attach = first <= reachable;
                int last = Math.min(first + 4999, attach ? reachable : background / 2);
                var create = attach ? """
                    MATCH (a:Vertex {k:1})
                    UNWIND range($first,$last) AS i
                    CREATE (:Vertex {k:$base + 2*i - 1})
                    CREATE (a)-[:LINK]->(:Vertex {k:$base + 2*i})
                    """ : """
                    UNWIND range($first,$last) AS i
                    CREATE (:Vertex {k:$base + 2*i - 1})-[:LINK]->(:Vertex {k:$base + 2*i})
                    """;
                session.run(create, Map.of("first", first, "last", last, "base", baseNodes)).consume();
                first = last + 1;
            }
            if (session.run("MATCH (:Vertex) RETURN count(*)").single().get(0).asLong() != baseNodes + background ||
                session.run("MATCH ()-[:LINK]->() RETURN count(*)").single().get(0).asLong() != edges.size() + background / 2 ||
                session.run("MATCH (:Vertex {k:1})-[:LINK]->() RETURN count(*)").single().get(0).asLong() != width + 1 + reachable) {
                throw new IllegalStateException("fixture mismatch");
            }
            for (int trial = 1; trial <= warmup + samples; trial++) {
                for (var c : cases) {
                    var query = """
                        MATCH (a:Vertex {k:$start}), (b:Vertex {k:$finish})
                        USING INDEX SEEK a:Vertex(k)
                        USING INDEX SEEK b:Vertex(k)
                        MATCH p = %s SHORTEST (a)-[:LINK]->{1,6}(b)
                        RETURN count(p), coalesce(min(length(p)), -1), coalesce(max(length(p)), -1)
                        """.formatted(c.selector());
                    var params = Map.<String, Object>of("start", c.start(), "finish", c.end());
                    long started = System.nanoTime();
                    var row = session.run(query, params, config).single();
                    long elapsed = System.nanoTime() - started;
                    if (row.get(0).asLong() != c.rows() || row.get(1).asLong() != c.hops()
                            || row.get(2).asLong() != c.hops()) {
                        throw new IllegalStateException("unexpected " + c.name() + " result: " + row);
                    }
                    if (trial > warmup) {
                        System.out.printf(java.util.Locale.ROOT, "sample,neo4j,%s,%d,%.3f%n",
                                          c.name(), trial - warmup, elapsed / 1e6);
                    }
                }
            }
        }
    }
}
