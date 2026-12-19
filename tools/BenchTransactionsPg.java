// SPDX-License-Identifier: MIT

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.TimeoutException;
import java.util.stream.Collectors;
import java.util.stream.IntStream;

import org.postgresql.util.PGobject;

final class BenchTransactionsPg implements BenchTransactions.Store {
    private static final String TABLES = "tx_bench.nodes, tx_bench.edges, tx_bench._ids, tx_bench._adj_delta";
    private final boolean age;
    private final boolean profiling = "1".equals(System.getenv("PG_TEST_TX_PROFILE"));
    private final boolean autoIds = "1".equals(System.getenv("PG_TEST_TX_AUTO_IDS"));
    private final boolean analyzeIds = "1".equals(System.getenv("PG_TEST_TX_ANALYZE_IDS"));
    private final boolean coveringPaths = "1".equals(System.getenv("PG_TEST_TX_COVERING_PATHS"));
    private BenchTransactionsProfile profile;
    private String walStart;
    private long lockStart;

    private BenchTransactionsPg(boolean age) {
        this.age = age;
    }

    public static void main(String[] args) throws Exception {
        try (var store = new BenchTransactionsPg(args[4].equals("age"))) {
            BenchTransactions.run(store, args);
        }
    }

    @Override public BenchTransactions.Dialect dialect() {
        return age ? BenchTransactions.Dialect.AGE : BenchTransactions.Dialect.GQL;
    }

    private Connection connect() throws SQLException {
        return DriverManager.getConnection("jdbc:postgresql://127.0.0.1:5432/postgres?prepareThreshold=1",
                "postgres", "");
    }

    private static void exec(Connection c, String sql) throws SQLException {
        try (var stmt = c.createStatement()) {
            stmt.execute(sql);
        }
    }

    private static void loadAge(Connection c) throws SQLException {
        exec(c, "LOAD 'age'; SET search_path = ag_catalog, pg_catalog, public");
    }

    private static String scalar(Connection c, String sql) throws SQLException {
        try (var stmt = c.createStatement(); var rs = stmt.executeQuery(sql)) {
            if (!rs.next())
                throw new SQLException("No result: " + sql);
            return rs.getString(1);
        }
    }

    @Override public void setup() throws SQLException {
        try (var c = connect()) {
            if (profiling) {
                if (age)
                    throw new IllegalArgumentException("Only pggql supports this profiling mode");
                exec(c, "CREATE EXTENSION pg_stat_statements");
            }
            if (age) {
                exec(c, "CREATE EXTENSION age");
                loadAge(c);
                exec(c, "SELECT create_graph('tx_bench')");
            } else {
                exec(c, "CREATE EXTENSION pg_gql");
                exec(c, "SELECT gql.create_graph('tx_bench')");
            }
            String extension = age ? "age" : "pg_gql";
            System.out.printf("# PostgreSQL %s / %s %s / JDBC %s / Java %s%n",
                    scalar(c, "SHOW server_version"), extension,
                    scalar(c, "SELECT extversion FROM pg_extension WHERE extname = '" + extension + "'"),
                    c.getMetaData().getDriverVersion(), Runtime.version());
            for (String setting : List.of("fsync", "synchronous_commit", "full_page_writes", "autovacuum",
                    "shared_buffers", "transaction_isolation"))
                System.out.printf("# %s=%s%n", setting, scalar(c, "SHOW " + setting));
            if (!"on".equals(scalar(c, "SHOW fsync")) || !"on".equals(scalar(c, "SHOW synchronous_commit")))
                throw new IllegalStateException("PostgreSQL durability must be enabled");
        }
    }

    @Override public void prepare(boolean rls) throws SQLException {
        try (var c = connect()) {
            if (age) {
                loadAge(c);
                for (String label : List.of("HAS_ITEM", "HAS_TAG")) {
                    exec(c, "CREATE INDEX ON tx_bench.\"" + label + "\" (start_id)");
                    exec(c, "CREATE INDEX ON tx_bench.\"" + label + "\" (end_id)");
                }
                exec(c, "VACUUM (ANALYZE) tx_bench.\"Root\", tx_bench.\"Item\", tx_bench.\"Tag\", "
                        + "tx_bench.\"HAS_ITEM\", tx_bench.\"HAS_TAG\"");
            } else {
                if (coveringPaths) {
                    exec(c, """
                            CREATE INDEX edge_path_by_target_label ON tx_bench.edges (target, label) INCLUDE (source, id);
                            CREATE INDEX edge_path_by_source_label ON tx_bench.edges (source, label) INCLUDE (target, id);
                            """);
                }
                if (rls) {
                    exec(c, """
                            CREATE ROLE bench_actor NOLOGIN;
                            GRANT USAGE ON SCHEMA gql, tx_bench TO bench_actor;
                            GRANT SELECT ON tx_bench._graph, tx_bench._ids TO bench_actor;
                            GRANT INSERT (kind) ON tx_bench._ids TO bench_actor;
                            GRANT USAGE ON SEQUENCE tx_bench.id_seq TO bench_actor;
                            GRANT SELECT, INSERT, DELETE ON tx_bench.nodes, tx_bench.edges TO bench_actor;
                            GRANT UPDATE (properties) ON tx_bench.nodes TO bench_actor;
                            ALTER TABLE tx_bench.nodes ENABLE ROW LEVEL SECURITY;
                            ALTER TABLE tx_bench.edges ENABLE ROW LEVEL SECURITY;
                            CREATE POLICY tenant_nodes ON tx_bench.nodes USING (properties->>'owner' = current_user);
                            CREATE POLICY tenant_edges ON tx_bench.edges USING (properties->>'owner' = current_user);
                            """);
                }
                // The compatibility workload analyzes the tiny ID registry up front.
                // Leave it untouched in the automatic-statistics control, as a new
                // graph would be. VACUUM alone would also set its row estimate.
                if (autoIds) {
                    exec(c, "VACUUM (ANALYZE) tx_bench.nodes, tx_bench.edges, tx_bench._adj_delta");
                    String rows = scalar(c, "SELECT reltuples FROM pg_class WHERE oid='tx_bench._ids'::regclass");
                    if (Double.parseDouble(rows) != -1)
                        throw new IllegalStateException("The new ID registry already has a row estimate: " + rows);
                } else {
                    exec(c, "VACUUM (ANALYZE) " + TABLES);
                }
            }
        }
    }

    @Override public BenchTransactions.Client open(boolean actor) throws SQLException {
        var c = connect();
        try {
            exec(c, "SET statement_timeout = '30s'; SET jit = off; SET max_parallel_workers_per_gather = 0");
            if (age) {
                loadAge(c);
            } else {
                exec(c, "SET log_lock_waits = on; SET deadlock_timeout = '50ms'");
            }
            if (profiling)
                exec(c, "SET application_name = 'tx_bench_worker'");
            if (actor) {
                exec(c, "SET ROLE bench_actor");
                if (!"true".equals(scalar(c, "SELECT (current_user = 'bench_actor' "
                        + "AND row_security_active('tx_bench.nodes') "
                        + "AND row_security_active('tx_bench.edges'))::text"))) {
                    throw new SQLException("Expected RLS on both native tables under bench_actor");
                }
            }
            c.setAutoCommit(false);
            return new PgClient(c);
        } catch (SQLException e) {
            try {
                c.close();
            } catch (SQLException close) {
                e.addSuppressed(close);
            }
            throw e;
        }
    }

    private final class PgClient implements BenchTransactions.Client {
        private final Connection c;
        private boolean snapshot;

        PgClient(Connection c) {
            this.c = c;
        }

        @Override public void begin(boolean nextSnapshot) throws SQLException {
            if (snapshot != nextSnapshot) {
                c.setTransactionIsolation(nextSnapshot ? Connection.TRANSACTION_REPEATABLE_READ
                        : Connection.TRANSACTION_READ_COMMITTED);
                snapshot = nextSnapshot;
            }
        }

        @Override public void commit() throws SQLException {
            c.commit();
        }

        @Override public List<List<String>> query(boolean write, String query, Map<String, Object> parameters,
                                                   BenchTransactions.Col... columns) throws SQLException {
            String types = IntStream.range(0, columns.length).mapToObj(i -> "c" + i + " " + (age ? "agtype"
                    : switch (columns[i]) {
                        case ID -> "gql.graphid";
                        case INT -> "integer";
                        case COUNT -> "bigint";
                    })).collect(Collectors.joining(", "));
            String call = age ? "cypher" : write ? "gql.execute" : "gql.query";
            String sql = "SELECT * FROM " + call + "('tx_bench', $graph$" + query + "$graph$, ?"
                    + (age ? "" : "::jsonb") + ") AS r(" + types + ")";
            // Distinguish the three wrappers in pg_stat_statements, which ignores the GQL string literal.
            if (profiling) {
                if (query.contains(" DETACH DELETE "))
                    sql += " OFFSET 0";
                else if (query.contains(" SET r.rev "))
                    sql += " LIMIT ALL";
            }
            String json = parameters.entrySet().stream().map(e -> jsonValue(e.getKey()) + ":" + jsonValue(e.getValue()))
                    .collect(Collectors.joining(",", "{", "}"));
            try (var stmt = c.prepareStatement(sql)) {
                if (age) {
                    var value = new PGobject();
                    value.setType("agtype");
                    value.setValue(json);
                    stmt.setObject(1, value);
                } else {
                    stmt.setString(1, json);
                }
                try (var rs = stmt.executeQuery()) {
                    var rows = new ArrayList<List<String>>();
                    while (rs.next()) {
                        var row = new ArrayList<String>(columns.length);
                        for (int i = 1; i <= columns.length; i++)
                            row.add(rs.getString(i));
                        rows.add(row);
                    }
                    return rows;
                }
            }
        }

        @Override public void flushStats() throws SQLException {
            if (!age) {
                exec(c, "SELECT pg_stat_force_next_flush()");
                c.commit();
            }
        }

        @Override public void close() throws SQLException {
            c.close();
        }
    }

    private static String jsonValue(Object value) {
        if (value instanceof Integer || value instanceof Long)
            return value.toString();
        if (value instanceof String text && text.matches("[a-z_]+"))
            return "\"" + text + "\"";
        throw new IllegalArgumentException("Invalid fixture parameter: " + value);
    }

    private static long lockWaits() throws IOException {
        String raw = System.getenv("PG_TEST_SERVER_LOG");
        if (raw == null || raw.isBlank())
            throw new IllegalStateException("PG_TEST_SERVER_LOG is not set");
        Path path = Path.of(raw).normalize();
        for (Path part : path) {
            if ("..".equals(part.toString()))
                throw new IllegalArgumentException("Unsafe server log path: " + raw);
        }
        if (!Files.isRegularFile(path))
            throw new IllegalArgumentException("Server log is not a regular file: " + path);
        try (var lines = Files.lines(path)) {
            return lines.filter(line -> line.contains("still waiting for")).count();
        }
    }

    @Override public void beforeMeasurement() throws SQLException, IOException {
        if (!age) {
            try (var c = connect()) {
                if (analyzeIds) {
                    long started = System.nanoTime();
                    exec(c, "ANALYZE tx_bench._ids");
                    System.out.printf(Locale.ROOT, "pg_analyze_ids_ms,%.3f%n", (System.nanoTime() - started) / 1e6);
                }
                walStart = scalar(c, "SELECT pg_current_wal_insert_lsn()");
                lockStart = lockWaits();
            }
            if (profiling) {
                profile = new BenchTransactionsProfile(connect());
                profile.start();
            }
        }
    }

    @Override public void endMeasurement() {
        if (profile != null)
            profile.stop();
    }

    private static void stats(Connection c, String when) throws SQLException {
        try (var stmt = c.createStatement(); var rs = stmt.executeQuery("""
                SELECT relname, n_live_tup, n_dead_tup, autovacuum_count, pg_total_relation_size(relid)
                FROM pg_stat_user_tables WHERE schemaname = 'tx_bench'
                AND relname IN ('nodes', 'edges', '_ids', '_adj_delta') ORDER BY relname
                """)) {
            while (rs.next())
                System.out.printf("pg_table,%s,%s,%d,%d,%d,%d%n", when, rs.getString(1),
                        rs.getLong(2), rs.getLong(3), rs.getLong(4), rs.getLong(5));
        }
    }

    @Override public void afterMeasurement()
            throws SQLException, IOException, InterruptedException, ExecutionException, TimeoutException {
        if (!age) {
            try (var c = connect()) {
                if (profile != null)
                    profile.report();
                String bytes = scalar(c, "SELECT (pg_current_wal_insert_lsn() - '" + walStart + "'::pg_lsn)::bigint");
                System.out.printf("pg_wal,%s%npg_lock_waits_50ms,%d%n", bytes, lockWaits() - lockStart);
                stats(c, "before_vacuum");
                long started = System.nanoTime();
                exec(c, "VACUUM (ANALYZE) " + TABLES);
                System.out.printf(Locale.ROOT, "pg_vacuum_ms,%.3f%n", (System.nanoTime() - started) / 1e6);
                stats(c, "after_vacuum");
                if (coveringPaths) {
                    System.out.printf("pg_covering_index_bytes,%s%n", scalar(c, """
                            SELECT pg_relation_size('tx_bench.edge_path_by_target_label')
                                 + pg_relation_size('tx_bench.edge_path_by_source_label')
                            """));
                }
            }
        }
    }

    @Override public void close() throws SQLException {
        if (profile != null)
            profile.close();
    }
}
