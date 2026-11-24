// SPDX-License-Identifier: MIT

import java.time.Duration;
import java.util.List;
import java.util.Map;

import org.neo4j.driver.AuthTokens;
import org.neo4j.driver.Driver;
import org.neo4j.driver.GraphDatabase;
import org.neo4j.driver.Session;
import org.neo4j.driver.SessionConfig;
import org.neo4j.driver.Transaction;
import org.neo4j.driver.TransactionConfig;

final class BenchTransactionsNeo implements BenchTransactions.Store {
    private final Driver driver = GraphDatabase.driver("bolt://127.0.0.1:7687", AuthTokens.none());

    public static void main(String[] args) throws Exception {
        try (var store = new BenchTransactionsNeo()) {
            BenchTransactions.run(store, args);
        }
    }

    @Override public BenchTransactions.Dialect dialect() {
        return BenchTransactions.Dialect.NEO4J;
    }

    @Override public void setup() {
        driver.verifyConnectivity();
        System.out.printf("# Bolt driver %s / Java %s%n",
                Driver.class.getPackage().getImplementationVersion(), Runtime.version());
    }

    @Override public void prepare(boolean rls) {}

    @Override public BenchTransactions.Client open(boolean actor) {
        return new NeoClient(driver.session(SessionConfig.forDatabase("neo4j")));
    }

    private static final class NeoClient implements BenchTransactions.Client {
        private static final TransactionConfig CONFIG =
                TransactionConfig.builder().withTimeout(Duration.ofSeconds(30)).build();
        private final Session session;
        private Transaction tx;

        NeoClient(Session session) {
            this.session = session;
        }

        @Override public void begin(boolean snapshot) {
            tx = session.beginTransaction(CONFIG);
        }

        @Override public void commit() {
            tx.commit();
            tx.close();
            tx = null;
        }

        @Override public List<List<String>> query(boolean write, String query, Map<String, Object> parameters,
                                                   BenchTransactions.Col... columns) {
            return tx.run(query, parameters).list(row ->
                    row.values().stream().map(value -> String.valueOf(value.asObject())).toList());
        }

        @Override public void close() {
            try (session) {
                if (tx != null)
                    tx.close();
            }
        }
    }

    @Override public void close() {
        driver.close();
    }
}
