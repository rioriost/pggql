# SPDX-License-Identifier: MIT

import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import json
import math
import os
from pathlib import Path
import re
import runpy
import subprocess
import sys
import tempfile
from typing import NamedTuple
from uuid import uuid4


HERE = Path(__file__).resolve().parent
BASELINE = "snb_baseline"
TRIAL = "snb_index_trial"
READY = "snb edge writes ready,"
CLIENTS = 4
SLOTS = 2048
WRITE_SWEEPS = 8
MIXED_SWEEPS = 56
MIXED_WRITERS = 2
READ_WORKLOADS = ("ic6", "ic13")
WRITE_RATE = 1000
READ_RATE = 4
READS_PER_CLIENT = 256
SECOND_US = 1_000_000
WINDOW_SECONDS = 100

PAIRS = f"""
CREATE TABLE public.write_pairs AS
SELECT (row_number() OVER (ORDER BY fingerprint, src, dst) - 1)::int AS slot,
       a.gid AS source, b.gid AS target, k.created
FROM (SELECT *, hashint8extended(src, 42) # hashint8extended(dst, 91) AS fingerprint
      FROM knows ORDER BY fingerprint, src, dst LIMIT {SLOTS}) AS k
JOIN person_key a ON a.id = k.src JOIN person_key b ON b.id = k.dst;
ALTER TABLE public.write_pairs ADD PRIMARY KEY (slot);
CREATE TABLE public.read_oracles (workload text, seq integer, expected jsonb, PRIMARY KEY (workload, seq));
CREATE TABLE public.read_queries AS TABLE workload;
VACUUM (ANALYZE) snb._ids, snb._adj_delta, public.write_pairs;
"""

SETUP = """
CREATE UNLOGGED TABLE public.write_slots AS
SELECT p.slot, e.source, e.target, e.id, p.created, 0 AS generation
FROM public.write_pairs p JOIN snb.edges e
  ON e.source OPERATOR(gql.=) p.source::gql.graphid
 AND e.target OPERATOR(gql.=) p.target::gql.graphid
WHERE e.label = 'KNOWS' AND e.properties = jsonb_build_object('created', p.created);
ALTER TABLE public.write_slots ADD PRIMARY KEY (slot);

CREATE FUNCTION public.replace_knows(integer) RETURNS void LANGUAGE plpgsql AS $body$
DECLARE
    slot_row public.write_slots%ROWTYPE;
    old_edge snb.edges%ROWTYPE;
BEGIN
    SELECT * INTO STRICT slot_row FROM public.write_slots WHERE slot = $1 FOR UPDATE;
    DELETE FROM snb.edges WHERE id OPERATOR(gql.=) slot_row.id RETURNING * INTO STRICT old_edge;
    IF old_edge.source OPERATOR(gql.<>) slot_row.source OR old_edge.target OPERATOR(gql.<>) slot_row.target
       OR old_edge.label <> 'KNOWS' OR old_edge.properties <> jsonb_build_object('created', slot_row.created) THEN
        RAISE EXCEPTION 'unexpected old edge in slot %', $1;
    END IF;
    UPDATE public.write_slots
       SET id = gql.create_edge('snb', slot_row.source, slot_row.target, 'KNOWS', old_edge.properties),
           generation = generation + 1
     WHERE slot = $1;
END
$body$;
"""

EDGE_INDEXES = {
    "covering-paths": (
        ("edge_path_by_target_label", "(target, label) INCLUDE (source, id)"),
        ("edge_path_by_source_label", "(source, label) INCLUDE (target, id)"),
    ),
    "ic6-partial": (
        ("ic6_knows_target", "(target) INCLUDE (source, id) WHERE label = 'KNOWS'"),
        ("ic6_knows_source", "(source) INCLUDE (target, id) WHERE label = 'KNOWS'"),
        ("ic6_tag_target", "(target) INCLUDE (source, id) WHERE label = 'HAS_TAG'"),
        ("ic6_tag_source", "(source) INCLUDE (target, id) WHERE label = 'HAS_TAG'"),
    ),
}

READ_CHECK = """
CREATE FUNCTION public.check_snb_read(query_name text, input_no integer) RETURNS void
LANGUAGE plpgsql STABLE AS $body$
DECLARE
    query_sql text;
    expected_rows jsonb;
    actual_rows jsonb;
BEGIN
    SELECT q.stmt, o.expected INTO STRICT query_sql, expected_rows
    FROM public.read_queries q JOIN public.read_oracles o USING (workload, seq)
    WHERE q.workload = query_name AND q.seq = input_no;
    EXECUTE format('SELECT coalesce(jsonb_agg(to_jsonb(r)), ''[]''::jsonb) FROM (%s) r', query_sql)
      INTO actual_rows;
    IF actual_rows IS DISTINCT FROM expected_rows THEN
        RAISE EXCEPTION 'ordered SNB read oracle mismatch for %, input %', query_name, input_no;
    END IF;
END
$body$;
"""

WRITE_SCRIPT = r"""
\set trial :trial + 1
\set slot :client_id + {clients} * ((:trial - 1) % {sweep})
SELECT public.replace_knows(:slot);
"""

READ_SCRIPT = r"""
\set trial :trial + 1
\set input_no 1 + ((:trial - 1) % 2)
\if :client_id = 0
SELECT public.check_snb_read('ic6', :input_no);
\else
SELECT public.check_snb_read('ic13', :input_no);
\endif
"""

def index_setup(scheme):
    return "\n".join(f"CREATE INDEX {name} ON snb.edges {definition};" for name, definition in EDGE_INDEXES[scheme])


def index_sizes(scheme):
    names = ", ".join(f"(to_regclass('snb.{name}'))" for name, _ in EDGE_INDEXES[scheme])
    return f"SELECT pg_relation_size(oid) FROM (VALUES {names}) AS indexes(oid);"


def fixture_sql(bench, work, fixture, scale, archives):
    graph, parameters = bench["extract_archives"](work, archives, scale)
    expected, counts = bench["prepare"](graph, parameters, fixture, 2, True)
    if len(expected) != 10 or counts[1] < SLOTS:
        raise ValueError(f"unexpected SNB fixture: {counts}, {len(expected)} read results")
    sql, marker, _ = (HERE / "bench-snb.sql").read_text().partition("SET statement_timeout = '30s';")
    if not marker:
        raise ValueError("SNB loader cutoff not found")
    sql += PAIRS
    for (name, seq), rows in expected.items():
        data = json.dumps(rows, ensure_ascii=False)
        if "$oracle$" in data:
            raise ValueError("oracle contains SQL quote delimiter")
        sql += f"INSERT INTO public.read_oracles VALUES ('{name}', {seq}, $oracle${data}$oracle$);\n"
    return sql, counts


class Timing(NamedTuple):
    client: int
    transaction: int
    latency_us: int
    scheduled_us: int
    finished_us: int
    lag_us: int


def pgbench(run, kind, clients, iterations, rate=None):
    read = kind == "read"
    flags = ["-l", f"--log-prefix=/tmp/pggql-snb-edge-{kind}"] if kind != "warmup" else []
    cmd = ["env", "LC_ALL=C"]
    options = "PGOPTIONS=-c statement_timeout=30s"
    if rate is not None:
        flags.extend(("--rate", str(rate), "--random-seed", "63731" if read else "94271"))
        cmd = ["timeout", "--kill-after=5s", "180s", *cmd]
    if read:
        options += " -c jit=off -c max_parallel_workers_per_gather=0 -c work_mem=4MB"
    script = READ_SCRIPT if read else WRITE_SCRIPT.format(clients=clients, sweep=SLOTS // clients)
    out = run([*cmd, options, "pgbench", "-n", "-M", "prepared", "-c", str(clients), "-j", str(clients),
               "-t", str(iterations), "-D", "trial=0", "--exit-on-abort", "-f", "/dev/stdin",
               *flags, TRIAL], script)
    print(out, end="", flush=True)
    commits = iterations * clients
    if (not re.search(rf"^number of transactions actually processed: {commits}/{commits}$", out, re.M)
            or not re.search(r"^number of failed transactions: 0 \(", out, re.M)):
        raise ValueError(f"pgbench did not confirm all {commits} {kind} transactions")
    return out, commits


def read_timings(run, kind, clients, commits, paced):
    prefix = "/tmp/pggql-snb-edge-" + kind
    totals = []
    rows = run(["sh", "-ec", 'for file in "$1".*; do cat "$file"; rm "$file"; done',
                "bench", prefix]).splitlines()
    for row in rows:
        fields = row.split()
        if len(fields) != (7 if paced else 6):
            raise ValueError(f"unexpected pgbench log format: {row}")
        client, task, us, _, seconds, micros, *extra = map(int, fields)
        lag = extra[0] if paced else 0
        finished = seconds * SECOND_US + micros
        if not 0 <= lag <= us:
            raise ValueError(f"invalid pgbench timing: {row}")
        totals.append(Timing(client, task, us, finished - us, finished, lag))
    expected = {(client, n) for client in range(clients) for n in range(1, commits // clients + 1)}
    if len(totals) != commits or {(row.client, row.transaction) for row in totals} != expected:
        raise ValueError(f"{kind} log does not contain exactly one timing for each transaction")
    return totals


def tails(values):
    sorted_us = sorted(values)
    return [sorted_us[math.ceil(len(sorted_us) * q) - 1] / 1000 for q in (0.95, 0.99)]


def write_results(run, out, commits):
    rows = read_timings(run, "write", CLIENTS, commits, False)
    (tps,) = re.findall(r"^tps = ([0-9.]+) \(without initial connection time\)$", out, re.M)
    return (commits, float(tps), *tails(row.latency_us for row in rows))


def mixed_results(run, writes, reads):
    write_rows = read_timings(run, "write", MIXED_WRITERS, writes, True)
    read_rows = read_timings(run, "read", len(READ_WORKLOADS), reads, True)
    readers = {name: [row for row in read_rows if row.client == client]
               for client, name in enumerate(READ_WORKLOADS)}
    writers = [[row for row in write_rows if row.client == client] for client in range(MIXED_WRITERS)]
    active = [*writers, *readers.values()]
    start = max(min(row.scheduled_us for row in rows) for rows in active) + SECOND_US // 2
    end = start + WINDOW_SECONDS * SECOND_US
    covered_through = min(max(row.finished_us for row in rows) for rows in active)
    if end > covered_through:
        raise ValueError(f"mixed workload did not sustain a shared {WINDOW_SECONDS} s window")
    write_buckets = Counter((row.finished_us - start) // SECOND_US for row in write_rows)
    if any(not 0.85 * WRITE_RATE <= write_buckets[second] <= 1.15 * WRITE_RATE
           for second in range(WINDOW_SECONDS)):
        raise ValueError(f"write commits deviated more than 15% from {WRITE_RATE}/s in the shared window")

    def summarize(selected, completed):
        if not selected:
            raise ValueError("no timings for a mixed read input in the shared window")
        p95, p99 = tails(row.latency_us - row.lag_us for row in selected)
        lag95, _ = tails(row.lag_us for row in selected)
        response95, response99 = tails(row.latency_us for row in selected)
        return (len(selected), len(selected) / WINDOW_SECONDS, completed / WINDOW_SECONDS,
                p95, p99, lag95, response95, response99)

    results = {}
    for kind, rows in {"write": write_rows, **readers}.items():
        # Select by scheduled start so a slow transaction cannot disappear at the cutoff.
        selected = [row for row in rows if start <= row.scheduled_us < end]
        completed = [row for row in rows if start <= row.finished_us < end]
        expected = (WRITE_RATE if kind == "write" else READ_RATE / len(readers)) * WINDOW_SECONDS
        if (not 0.8 * expected <= len(selected) <= 1.2 * expected
                or not 0.8 * expected <= len(completed) <= 1.2 * expected):
            raise ValueError(f"{kind} did not sustain the shared window: "
                             f"{len(selected)} scheduled, {len(completed)} completed")
        if max(row.finished_us for row in selected) > covered_through:
            raise ValueError(f"a selected {kind} transaction finished after another client stopped")
        results[kind, "all"] = summarize(selected, len(completed))
        if kind in readers:
            for input_no in (1, 2):
                results[kind, input_no] = summarize(
                    [row for row in selected if 1 + (row.transaction - 1) % 2 == input_no],
                    sum(1 + (row.transaction - 1) % 2 == input_no for row in completed))
    return results


def verify(psql, generations, edge_counts):
    flags = psql(TRIAL, rf"""
SET statement_timeout = '30s';
SELECT (count(*) = {SLOTS} AND bool_and(generation = {generations}
        AND e.label = 'KNOWS' AND e.source OPERATOR(gql.=) s.source
        AND e.target OPERATOR(gql.=) s.target
        AND e.properties = jsonb_build_object('created', s.created))
        AND count(e.id) = {SLOTS})::int
FROM public.write_slots s LEFT JOIN snb.edges e ON e.id OPERATOR(gql.=) s.id;
SET jit = off;
SET max_parallel_workers_per_gather = 0;
SET work_mem = '4MB';
SELECT format('SELECT %L || COALESCE(((SELECT jsonb_agg(to_jsonb(r)) FROM (%s) r) = %L::jsonb)::text, ''null'');',
              format('%s,%s,', q.workload, q.seq), q.stmt, o.expected)
FROM public.read_queries q JOIN public.read_oracles o USING (workload, seq)
ORDER BY workload, seq \gexec
SELECT count(*) || ',' || count(*) FILTER (WHERE label = 'KNOWS') FROM snb.edges;
""").splitlines()
    expected = [f"{case},{seq},true" for case in ("ic13", "ic6", "ic8", "ic9", "is3") for seq in (1, 2)]
    if flags != ["1", *expected, edge_counts]:
        raise ValueError(f"edge state or SNB read oracle mismatch: {flags}")


def measure(container, vm, socket, mixed=False, edge_indexes="covering-paths"):
    def run(args, sql=None):
        cmd = [container, "exec", "--env", f"PGHOST={socket}", "--env", "PGUSER=postgres", vm]
        if sql is not None:
            cmd.insert(2, "--interactive")
        return subprocess.run(cmd + args, input=sql, text=True, stdout=subprocess.PIPE, check=True).stdout

    def psql(db, sql):
        return run(["psql", "-XqAt", "-v", "ON_ERROR_STOP=1", "-d", db, "-f", "-"], sql).strip()

    settings = psql("postgres", """
SELECT name || ',' || setting FROM pg_settings
WHERE name IN ('fsync', 'synchronous_commit', 'full_page_writes') ORDER BY name;
""")
    if settings.splitlines() != ["fsync,on", "full_page_writes,on", "synchronous_commit,on"]:
        raise ValueError(f"durability settings changed: {settings}")
    print(settings)
    counts = psql(BASELINE, "SELECT count(*) || ',' || count(*) FILTER (WHERE label = 'KNOWS') FROM snb.edges;")
    writers = MIXED_WRITERS if mixed else CLIENTS
    sweeps = MIXED_SWEEPS if mixed else WRITE_SWEEPS
    print(f"# indexed_phase_indexes={edge_indexes}", flush=True)
    if mixed:
        print(f"# mode=mixed writers={MIXED_WRITERS} readers={len(READ_WORKLOADS)} "
              f"write_rate={WRITE_RATE} read_rate={READ_RATE} window_seconds={WINDOW_SECONDS} "
              f"reads_per_client={READS_PER_CLIENT}", flush=True)
    print(f"# warmup_writes={SLOTS} measured_writes={sweeps * SLOTS}", flush=True)
    results = []
    for phase, indexed in enumerate((False, True, True, False), 1):
        psql("postgres", f"CREATE DATABASE {TRIAL} TEMPLATE {BASELINE} STRATEGY FILE_COPY;")
        try:
            psql(TRIAL, SETUP + (READ_CHECK if mixed else "")
                 + (index_setup(edge_indexes) if indexed else "") + "\nCHECKPOINT;")
            verify(psql, 0, counts)
            print(f"# phase={phase} indexes={edge_indexes if indexed else 'off'} baseline={counts}", flush=True)
            pgbench(run, "warmup", writers, SLOTS // writers)
            print(f"# cgroup before phase {phase}\n"
                  + run(["cat", "/sys/fs/cgroup/cpu.stat", "/sys/fs/cgroup/memory.events"]), end="", flush=True)
            start = psql(TRIAL, "SELECT pg_current_wal_insert_lsn();")
            if mixed:
                with ThreadPoolExecutor(max_workers=2) as pool:
                    writing = pool.submit(pgbench, run, "write", writers, sweeps * SLOTS // writers, WRITE_RATE)
                    reading = pool.submit(pgbench, run, "read", len(READ_WORKLOADS), READS_PER_CLIENT, READ_RATE)
                    out, writes = writing.result()
                    _, reads = reading.result()
            else:
                out, writes = pgbench(run, "write", writers, sweeps * SLOTS // writers)
            wal = int(psql(TRIAL, f"SELECT pg_wal_lsn_diff(pg_current_wal_insert_lsn(), '{start}')::bigint;"))
            print(f"# cgroup after phase {phase}\n"
                  + run(["cat", "/sys/fs/cgroup/cpu.stat", "/sys/fs/cgroup/memory.events"]), end="", flush=True)
            verify(psql, 1 + sweeps, counts)
            sizes = [int(size) for size in psql(TRIAL, index_sizes(edge_indexes)).splitlines() if size]
            if ((indexed and (len(sizes) != len(EDGE_INDEXES[edge_indexes]) or min(sizes) <= 0))
                    or (not indexed and sizes)):
                raise ValueError(f"{edge_indexes} indexes did not match the trial setting")
            bytes_on_disk = sum(sizes)
            if mixed:
                for (kind, input_no), (samples, *metrics) in mixed_results(run, writes, reads).items():
                    results.append(f"mixed_latency,{phase},{int(indexed)},{kind},{input_no},{samples},"
                                   + ",".join(f"{value:.3f}" for value in metrics))
                results.append(f"mixed_commits,{phase},{int(indexed)},{writes},{reads},"
                               f"{wal},{wal / writes:.2f},{bytes_on_disk}")
            else:
                commits, tps, p95, p99 = write_results(run, out, writes)
                results.append(f"edge_writes,{phase},{int(indexed)},{commits},{tps:.3f},{p95:.3f},{p99:.3f},"
                               f"{wal},{wal / commits:.2f},{bytes_on_disk}")
        finally:
            psql("postgres", f"DROP DATABASE {TRIAL};")
    if mixed:
        print("# mixed_latency,phase,indexed,workload,input,samples,scheduled_tps,completed_tps,"
              "service_p95_ms,service_p99_ms,lag_p95_ms,response_p95_ms,response_p99_ms")
        print("# mixed_commits,phase,indexed,writes,reads,wal_bytes,wal_bytes_per_write,index_bytes")
    else:
        print("# edge_writes,phase,indexed,commits,tps,p95_ms,p99_ms,wal_bytes,wal_bytes_per_commit,index_bytes")
    print("\n".join(results), flush=True)


def main():
    parser = argparse.ArgumentParser(description="Measure SNB edge indexes in PG18 under writes or mixed load.")
    parser.add_argument("pggql_image")
    parser.add_argument("--scale", choices=("0.1", "0.3", "1"), default="1")
    parser.add_argument("--archive-dir", type=Path, help="directory with the two official .tar.zst archives")
    parser.add_argument("--mixed", action="store_true", help="pace concurrent IC6, IC13 and KNOWS replacement clients")
    parser.add_argument("--edge-indexes", choices=EDGE_INDEXES, default="covering-paths",
                        help="indexes to install in the two indexed phases (default: %(default)s)")
    args = parser.parse_args()
    bench = runpy.run_path(str(HERE / "bench-snb.py"))
    container = os.environ.get("CONTAINER", "container")
    vm = f"pggql-snb-edge-writes-{uuid4().hex[:10]}"
    with tempfile.TemporaryDirectory(prefix="pggql-snb-edge-writes-") as directory:
        work = Path(directory).resolve()
        fixture = work / "fixture"
        fixture.mkdir()
        sql, counts = fixture_sql(bench, work, fixture, args.scale, args.archive_dir)
        setup = fixture / "setup.sql"
        setup.write_text(sql, encoding="utf-8")
        expected_load = {"loaded," + ",".join(map(str, counts[:3])),
                         "loaded_extended," + ",".join(map(str, counts[3:]))}
        print(f"# SNB SF{args.scale} VM=linux/arm64,4 CPUs,4 GiB slots={SLOTS} image={args.pggql_image}", flush=True)
        if not args.mixed:
            print(f"# mode=write writers={CLIENTS}", flush=True)
        cmd = [container, "run", "--rm", "--name", vm, "--network", "none", "--platform", "linux/arm64",
               "--cpus", "4", "--memory", "4g", "--volume", f"{fixture}:/fixture:ro", args.pggql_image,
               "sh", "tools/test-container.sh", "sh", "-ec",
               f"createdb {BASELINE}; "
               f"psql -XqAt -d {BASELINE} -v use_age=off -v extended=on -v covering_paths=off -f /fixture/setup.sql; "
               f'printf "{READY}%s\\n" "$PGHOST"; sleep 3600']
        with subprocess.Popen(cmd, text=True, stdout=subprocess.PIPE) as vm_process:
            try:
                loaded = set()
                for line in vm_process.stdout:
                    if line.startswith(READY):
                        if loaded != expected_load:
                            raise ValueError(f"expected graph counts {expected_load}, got {loaded}")
                        measure(container, vm, line[len(READY):].strip(), args.mixed, args.edge_indexes)
                        break
                    if line.startswith(("loaded,", "loaded_extended,")):
                        loaded.add(line.strip())
                    print(line, end="", flush=True)
                else:
                    raise RuntimeError(f"SNB VM exited before loading its baseline ({vm_process.wait()})")
            finally:
                if vm_process.poll() is None:
                    subprocess.run([container, "stop", vm], check=True)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, RuntimeError, subprocess.CalledProcessError) as error:
        sys.exit(f"SNB edge write benchmark: {error}")
