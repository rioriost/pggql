// SPDX-License-Identifier: MIT

import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.sql.Connection;
import java.sql.SQLException;
import java.util.Arrays;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;

final class BenchTransactionsProfile implements AutoCloseable {
    private static final Path CGROUP = Path.of("/sys/fs/cgroup");
    private static final List<String> CPU_FIELDS =
            List.of("usage_usec", "user_usec", "system_usec", "nr_periods", "nr_throttled", "throttled_usec");
    private static final List<String> MEM_FIELDS = List.of("high", "max", "oom", "oom_kill");
    private final Connection monitor;
    private final Map<String, Long> waits = new TreeMap<>();
    private final ExecutorService executor = Executors.newSingleThreadExecutor();
    private Future<Integer> polls;
    private volatile boolean sampling;
    private LinuxCounters start;
    private LinuxCounters end;
    private double[] walStart;

    private static Path cgroupFile(String file) {
        Path resolved = CGROUP.resolve(file).normalize();
        if (!resolved.startsWith(CGROUP) || !CGROUP.equals(resolved.getParent()))
            throw new IllegalArgumentException("Unsafe cgroup file name: " + file);
        return resolved;
    }

    private record LinuxCounters(Map<String, Long> cpu, Map<String, Long> mem, List<Long> ticks) {
        static LinuxCounters read() throws IOException {
            try (var lines = Files.lines(Path.of("/proc/stat"))) {
                var totals = lines.findFirst().orElseThrow().trim().split("\\s+");
                if (!totals[0].equals("cpu") || totals.length < 9)
                    throw new IOException("Missing aggregate CPU ticks in /proc/stat");
                return new LinuxCounters(counters("cpu.stat"), counters("memory.events"),
                        Arrays.stream(totals).skip(1).map(Long::valueOf).toList());
            }
        }

        private static Map<String, Long> counters(String file) throws IOException {
            var totals = new TreeMap<String, Long>();
            for (String line : Files.readAllLines(cgroupFile(file))) {
                String[] pair = line.trim().split("\\s+");
                totals.put(pair[0], Long.parseLong(pair[1]));
            }
            return totals;
        }

        void reportSince(LinuxCounters baseline) {
            for (String key : CPU_FIELDS)
                System.out.printf("profile_linux,%s,%d%n", key, cpu.get(key) - baseline.cpu.get(key));
            for (String key : MEM_FIELDS)
                System.out.printf("profile_linux,mem_%s,%d%n", key, mem.get(key) - baseline.mem.get(key));
            System.out.printf("profile_linux,iowait_ticks,%d%n", ticks.get(4) - baseline.ticks.get(4));
            System.out.printf("profile_linux,steal_ticks,%d%n", ticks.get(7) - baseline.ticks.get(7));
        }
    }

    BenchTransactionsProfile(Connection monitor) {
        this.monitor = monitor;
    }

    void start() throws SQLException, IOException {
        try (var stmt = monitor.createStatement()) {
            stmt.execute("SET pg_stat_statements.track = none; SET statement_timeout = '5s'");
            stmt.execute("SELECT pg_stat_statements_reset()");
        }
        walStart = walCounters();
        System.out.printf("# Linux %s (%s); cgroup cpu.max=%s memory.max=%s; JVM CPUs=%d%n",
                System.getProperty("os.version"), System.getProperty("os.arch"),
                Files.readString(cgroupFile("cpu.max")).trim(), Files.readString(cgroupFile("memory.max")).trim(),
                Runtime.getRuntime().availableProcessors());
        start = LinuxCounters.read();
        sampling = true;
        polls = executor.submit(this::sampleWaits);
    }

    private int sampleWaits() throws SQLException, InterruptedException {
        int count = 0;
        try (var stmt = monitor.prepareStatement("""
                SELECT state, coalesce(wait_event_type || ':' || wait_event, 'none')
                FROM pg_stat_activity WHERE application_name = 'tx_bench_worker'
                """)) {
            while (sampling) {
                try (var rs = stmt.executeQuery()) {
                    while (rs.next())
                        waits.merge(rs.getString(1) + "/" + rs.getString(2), 1L, Long::sum);
                }
                count++;
                Thread.sleep(10);
            }
        }
        return count;
    }

    void stop() {
        sampling = false;
        try {
            end = LinuxCounters.read();
        } catch (IOException e) {
            throw new UncheckedIOException(e);
        }
    }

    private double[] walCounters() throws SQLException {
        try (var stmt = monitor.createStatement(); var rs = stmt.executeQuery("""
                SELECT writes, write_time, fsyncs, fsync_time FROM pg_stat_io
                WHERE backend_type = 'client backend' AND object = 'wal' AND context = 'normal'
                """)) {
            if (!rs.next())
                throw new SQLException("Missing client WAL I/O counters");
            return new double[]{rs.getLong(1), rs.getDouble(2), rs.getLong(3), rs.getDouble(4)};
        }
    }

    void report() throws SQLException, InterruptedException, ExecutionException, TimeoutException {
        int samples = polls.get(10, TimeUnit.SECONDS);
        end.reportSince(start);
        System.out.printf("profile_wait_polls,%d%n", samples);
        waits.forEach((state, count) -> System.out.printf("profile_wait,%s,%d%n", state, count));
        double[] wal = walCounters();
        System.out.printf(Locale.ROOT, "profile_wal,%.0f,%.3f,%.0f,%.3f%n", wal[0] - walStart[0],
                wal[1] - walStart[1], wal[2] - walStart[2], wal[3] - walStart[3]);
        try (var stmt = monitor.createStatement(); var rs = stmt.executeQuery("""
                SELECT toplevel, calls, total_exec_time, mean_exec_time, wal_bytes, query,
                       shared_blks_hit, shared_blks_read, queryid
                FROM (
                    SELECT *, row_number() OVER (PARTITION BY toplevel ORDER BY total_exec_time DESC, queryid) AS rank
                    FROM pg_stat_statements WHERE dbid = (SELECT oid FROM pg_database WHERE datname = current_database())
                ) AS timed
                WHERE rank <= 16 OR (NOT toplevel AND strpos(query, '"tx_bench"."_ids"') > 0
                                     AND strpos(query, 'FOR KEY SHARE') > 0)
                ORDER BY toplevel DESC, rank
                """)) {
            System.out.println("# profile_sql_blocks,scope,calls,shared_blks_hit,shared_blks_read,queryid,sql");
            while (rs.next()) {
                String scope = rs.getBoolean(1) ? "top" : "nested";
                long calls = rs.getLong(2);
                String query = rs.getString(6).replaceAll("\\s+", " ").replace("\"", "\"\"");
                System.out.printf(Locale.ROOT, "profile_sql,%s,%d,%.3f,%.4f,%s,\"%s\"%n",
                        scope, calls, rs.getDouble(3), rs.getDouble(4), rs.getBigDecimal(5).toPlainString(), query);
                System.out.printf(Locale.ROOT, "profile_sql_blocks,%s,%d,%d,%d,%d,\"%s\"%n",
                        scope, calls, rs.getLong(7), rs.getLong(8), rs.getLong(9), query);
            }
        }
    }

    @Override public void close() throws SQLException {
        sampling = false;
        executor.shutdownNow();
        try (monitor) {
            boolean terminated = false;
            try {
                terminated = executor.awaitTermination(10, TimeUnit.SECONDS);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            }
            if (!terminated) {
                monitor.abort(Runnable::run);
                throw new IllegalStateException("Profile sampler did not stop");
            }
        }
    }
}
