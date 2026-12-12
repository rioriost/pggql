// SPDX-License-Identifier: MIT

import java.io.IOException;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.EnumMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.BrokenBarrierException;
import java.util.concurrent.CyclicBarrier;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.stream.Collectors;

final class BenchTransactions {
    private static final int LANES = 8;
    private static final String ACTOR = "bench_actor";

    enum Dialect {
        GQL, AGE, NEO4J;

        String id(String var) {
            return switch (this) {
                case GQL -> "GRAPH_ID(" + var + ")";
                case AGE -> "id(" + var + ")";
                case NEO4J -> "elementId(" + var + ")";
            };
        }

        String integer(String expr) {
            return this == GQL ? "CAST(" + expr + " AS INTEGER)" : expr;
        }

        Object key(String id) {
            return this == NEO4J ? id : Long.parseLong(id);
        }
    }

    enum Col { ID, INT, COUNT }
    enum Op { READ, INSERT, UPDATE, DELETE, COMMIT, READ_TX, WRITE_TX }

    interface Client extends AutoCloseable {
        void begin(boolean snapshot) throws SQLException;
        void commit() throws SQLException;
        List<List<String>> query(boolean write, String query, Map<String, Object> parameters, Col... columns)
                throws SQLException;
        default void flushStats() throws SQLException {}
        @Override void close() throws SQLException;
    }

    interface Store extends AutoCloseable {
        Dialect dialect();
        Client open(boolean actor) throws SQLException;
        void setup() throws SQLException;
        void prepare(boolean rls) throws SQLException;
        default void beforeMeasurement() throws SQLException, IOException {}
        default void endMeasurement() {}
        default void afterMeasurement()
                throws SQLException, IOException, InterruptedException, ExecutionException, TimeoutException {}
        @Override void close() throws SQLException;
    }

    private record Lane(String root, String item, int revision) {}
    private record Sample(Op transaction, long duration, long commit, long first, long update, long delete) {}
    private record Worker(Lane lane, long finished, List<Sample> samples) {}

    private final Store store;
    private final Dialect d;
    private final String create;

    private BenchTransactions(Store store) {
        this.store = store;
        d = store.dialect();
        create = d == Dialect.GQL ? " INSERT " : " CREATE ";
    }

    static void run(Store store, String[] args) throws Exception {
        int clients = Integer.parseInt(args[0]);
        String workload = args[1];
        int warmup = Integer.parseInt(args[2]);
        int samples = Integer.parseInt(args[3]);
        if (!List.of(1, 4, 8).contains(clients) || !List.of("write", "mixed", "rls").contains(workload)
                || warmup < 0 || samples < 4 || warmup % 4 != 0 || samples % 4 != 0
                || (workload.equals("rls") && store.dialect() != Dialect.GQL)) {
            throw new IllegalArgumentException("Invalid clients, workload or trial counts");
        }
        new BenchTransactions(store).measure(clients, workload, warmup, samples);
    }

    private String root(String suffix) {
        return "MATCH (r:Root)" + suffix + " WHERE " + d.id("r") + " = $id";
    }

    private Map<String, Object> id(String key) {
        return Map.of("id", d.key(key));
    }

    private static List<String> one(List<List<String>> rows) {
        if (rows.size() != 1)
            throw new IllegalStateException("Expected one matched row, got " + rows);
        return rows.get(0);
    }

    private static void expect(List<List<String>> rows, Object... values) {
        var expected = Arrays.stream(values).map(Object::toString).toList();
        if (!rows.equals(List.of(expected)))
            throw new IllegalStateException("Expected " + expected + ", got " + rows);
    }

    private Lane seed(Client c, int lane, String owner) throws Exception {
        c.begin(false);
        var props = "{lane:$lane, rev:0, owner:$owner}";
        var pair = one(c.query(true, create + "(r:Root " + props + ")-[:HAS_ITEM {rev:0, owner:$owner}]->"
                        + "(i:Item " + props + ") RETURN " + d.id("r") + ", " + d.id("i"),
                Map.of("lane", lane, "owner", owner), Col.ID, Col.ID));
        expect(c.query(true, root("") + create + "(r)-[:HAS_TAG {owner:$owner}]->"
                        + "(t:Tag {lane:$lane, owner:$owner}) RETURN " + d.integer("t.lane"),
                Map.of("id", d.key(pair.get(0)), "lane", lane, "owner", owner), Col.INT), lane);
        c.commit();
        return new Lane(pair.get(0), pair.get(1), 0);
    }

    private List<List<String>> read(Client c, Lane lane) throws Exception {
        return c.query(false, root("-[:HAS_TAG]->(t:Tag)") + " RETURN " + d.integer("t.lane"),
                id(lane.root()), Col.INT);
    }

    private List<List<String>> state(Client c, Lane lane) throws Exception {
        return c.query(false, root("-[e:HAS_ITEM]->(i:Item)") + " RETURN " + d.integer("r.lane")
                        + ", " + d.integer("i.lane") + ", " + d.id("i") + ", " + d.integer("r.rev")
                        + ", " + d.integer("i.rev") + ", " + d.integer("e.rev"),
                id(lane.root()), Col.INT, Col.INT, Col.ID, Col.INT, Col.INT, Col.INT);
    }

    private void checkState(Client c, Lane lane, int i) throws Exception {
        expect(state(c, lane), i, i, lane.item(), lane.revision(), lane.revision(), lane.revision());
    }

    private List<List<String>> increment(Client c, Lane lane) throws Exception {
        return c.query(true, root("") + " SET r.rev = " + d.integer("r.rev + 1")
                + " RETURN " + d.integer("r.rev"), id(lane.root()), Col.INT);
    }

    private Sample write(Client c, Lane[] lanes, int i) throws Exception {
        long start = System.nanoTime();
        c.begin(false);
        Lane lane = lanes[i];
        int revision = lane.revision() + 1;
        long step = System.nanoTime();
        String item = one(c.query(true, root("") + create + "(r)-[:HAS_ITEM {rev:$rev, owner:$owner}]->"
                        + "(i:Item {lane:$lane, rev:$rev, owner:$owner}) RETURN " + d.id("i"),
                Map.of("id", d.key(lane.root()), "lane", i, "rev", revision, "owner", ACTOR), Col.ID)).get(0);
        long inserted = System.nanoTime();
        expect(increment(c, lane), revision);
        long updated = System.nanoTime();
        String delete = "MATCH (i:Item) WHERE " + d.id("i") + " = $id"
                + (d == Dialect.GQL ? " DETACH DELETE i RETURN CAST(i.rev AS INTEGER)"
                   : " WITH i, i.rev AS old DETACH DELETE i RETURN old");
        expect(c.query(true, delete, id(lane.item()), Col.INT), lane.revision());
        long deleted = System.nanoTime();
        c.commit();
        long end = System.nanoTime();
        lanes[i] = new Lane(lane.root(), item, revision);
        return new Sample(Op.WRITE_TX, end - start, end - deleted, inserted - step, updated - inserted, deleted - updated);
    }

    private Sample readTx(Client c, Lane root, int lane) throws Exception {
        long start = System.nanoTime();
        c.begin(false);
        long step = System.nanoTime();
        expect(read(c, root), lane);
        long received = System.nanoTime();
        c.commit();
        long end = System.nanoTime();
        return new Sample(Op.READ_TX, end - start, end - received, received - step, 0, 0);
    }

    private Sample next(Client c, Lane[] roots, Lane[] current, int lane, int clients, boolean mixed, int i)
            throws Exception {
        if (!mixed || i % 4 == 0)
            return write(c, current, lane);
        int target = (lane + i - i / 4) % clients;
        return readTx(c, roots[target], target);
    }

    private void verify(Client c, Lane[] lanes, int count) throws Exception {
        c.begin(false);
        String grouping = d == Dialect.GQL ? " GROUP BY ()" : "";
        expect(c.query(false, "MATCH (n) RETURN COUNT(*) AS n" + grouping, Map.of(), Col.COUNT), count * 3);
        expect(c.query(false, "MATCH ()-[]->() RETURN COUNT(*) AS n" + grouping, Map.of(), Col.COUNT), count * 2);
        for (int i = 0; i < count; i++) {
            expect(read(c, lanes[i]), i);
            checkState(c, lanes[i], i);
        }
        c.commit();
    }

    private void snapshot(Lane[] lanes) throws Exception {
        Lane before = lanes[0];
        try (Client reader = store.open(true); Client writer = store.open(true)) {
            reader.begin(true);
            checkState(reader, before, 0);
            write(writer, lanes, 0);
            checkState(reader, before, 0);
            reader.commit();
            reader.begin(false);
            checkState(reader, lanes[0], 0);
            reader.commit();
        }
        System.out.println("# snapshot=repeatable-read old image and next transaction new image verified");
    }

    private void measure(int clients, String workload, int warmup, int samples) throws Exception {
        boolean mixed = !workload.equals("write");
        boolean rls = workload.equals("rls");
        store.setup();
        Lane[] roots = new Lane[LANES + (rls ? 1 : 0)];
        try (Client c = store.open(false)) {
            for (int i = 0; i < roots.length; i++)
                roots[i] = seed(c, i, i < LANES ? ACTOR : "hidden");
        }
        store.prepare(rls);
        try (Client c = store.open(rls)) {
            verify(c, roots, LANES);
            if (rls) {
                c.begin(false);
                if (!read(c, roots[LANES]).isEmpty() || !state(c, roots[LANES]).isEmpty()
                        || !increment(c, roots[LANES]).isEmpty())
                    throw new IllegalStateException("RLS exposed or modified a hidden lane");
                c.commit();
            }
        }

        long[] started = new long[1];
        var start = new CyclicBarrier(clients, () -> {
            try {
                store.beforeMeasurement();
            } catch (SQLException | IOException e) {
                throw new IllegalStateException("Cannot capture pre-measurement diagnostics", e);
            }
            started[0] = System.nanoTime();
        });
        var stop = new CyclicBarrier(clients, store::endMeasurement);
        var workers = new ArrayList<Future<Worker>>();
        var pool = Executors.newFixedThreadPool(clients);
        var results = new ArrayList<Worker>();
        try {
            for (int i = 0; i < clients; i++) {
                int lane = i;
                workers.add(pool.submit(() -> {
                    Lane[] current = roots.clone();
                    var timings = new ArrayList<Sample>(samples);
                    try (Client c = store.open(rls)) {
                        for (int j = 0; j < warmup; j++)
                            next(c, roots, current, lane, clients, mixed, j);
                        c.flushStats();
                        start.await(120, TimeUnit.SECONDS);
                        for (int j = 0; j < samples; j++)
                            timings.add(next(c, roots, current, lane, clients, mixed, j));
                        long finished = System.nanoTime();
                        stop.await(120, TimeUnit.SECONDS);
                        c.flushStats();
                        return new Worker(current[lane], finished, timings);
                    } catch (InterruptedException e) {
                        Thread.currentThread().interrupt();
                        throw new IllegalStateException("Lane " + lane + ": interrupted; "
                                + timings.size() + " measured commits before failure; no retries", e);
                    } catch (SQLException | BrokenBarrierException | TimeoutException e) {
                        throw new IllegalStateException("Lane " + lane + ": failed or unconfirmed transaction/run; "
                                + timings.size() + " measured commits before failure; no retries", e);
                    }
                }));
            }
            for (var worker : workers)
                results.add(worker.get());
        } finally {
            pool.shutdownNow();
        }
        long finished = results.stream().mapToLong(Worker::finished).max().orElseThrow();
        store.afterMeasurement();
        Lane[] finalLanes = roots.clone();
        for (int i = 0; i < clients; i++) {
            finalLanes[i] = results.get(i).lane();
            int expected = (warmup + samples) / (mixed ? 4 : 1);
            if (finalLanes[i].revision() != expected)
                throw new IllegalStateException("Expected revision " + expected + " at lane " + i);
        }
        try (Client c = store.open(rls)) {
            verify(c, finalLanes, LANES);
        }
        if (rls) {
            snapshot(finalLanes);
            try (Client c = store.open(false)) {
                verify(c, finalLanes, LANES + 1);
            }
            System.out.println("# rls=active for nodes and edges; hidden lane unchanged and invisible to caller");
        }
        report(results, (finished - started[0]) / 1e9, clients, workload);
    }

    private void report(List<Worker> workers, double seconds, int clients, String workload) {
        var totals = Arrays.stream(Op.values()).collect(Collectors.toMap(op -> op, op -> new ArrayList<Long>(),
                (a, b) -> a, () -> new EnumMap<>(Op.class)));
        for (var worker : workers) {
            for (var sample : worker.samples()) {
                totals.get(sample.transaction()).add(sample.duration());
                totals.get(Op.COMMIT).add(sample.commit());
                if (sample.transaction() == Op.READ_TX) {
                    totals.get(Op.READ).add(sample.first());
                } else {
                    totals.get(Op.INSERT).add(sample.first());
                    totals.get(Op.UPDATE).add(sample.update());
                    totals.get(Op.DELETE).add(sample.delete());
                }
            }
        }
        String engine = switch (d) {
            case GQL -> "pggql";
            case AGE -> "age";
            case NEO4J -> "neo4j";
        };
        int reads = totals.get(Op.READ_TX).size();
        int writes = totals.get(Op.WRITE_TX).size();
        System.out.printf(Locale.ROOT, "rate,%s,%s,%d,%d,%d,0,0,%.6f,%.2f,%.2f%n",
                engine, workload, clients, reads, writes, seconds, (reads + writes) / seconds, writes / seconds);
        for (var entry : totals.entrySet()) {
            var elapsed = entry.getValue();
            if (!elapsed.isEmpty()) {
                elapsed.sort(null);
                System.out.printf(Locale.ROOT, "latency,%s,%s,%d,%s,%d,%.3f,%.3f%n", engine, workload,
                        clients, entry.getKey().name().toLowerCase(Locale.ROOT), elapsed.size(),
                        percentile(elapsed, 95), percentile(elapsed, 99));
            }
        }
    }

    private static double percentile(List<Long> sorted, int percentile) {
        return sorted.get((int) Math.ceil(sorted.size() * percentile / 100.0) - 1) / 1e6;
    }
}
