# SPDX-License-Identifier: MIT

import argparse
import json
import os
from pathlib import Path
import subprocess


PG_CLIENT = """
classes=$(mktemp -d)
driver=/usr/share/java/postgresql.jar
javac -proc:none -cp "$driver" -d "$classes" /fixture/BenchTransactions.java /fixture/BenchTransactionsPg.java \\
    /fixture/BenchTransactionsProfile.java
exec java -Xmx192m -cp "$classes:$driver" BenchTransactionsPg "$@"
"""

NEO_CLIENT = """
classes=$(mktemp -d)
driver='/var/lib/neo4j/lib/*'
javac -proc:none -cp "$driver" -d "$classes" /fixture/BenchTransactions.java /fixture/BenchTransactionsNeo.java
exec java -Xmx192m -cp "$classes:$driver" BenchTransactionsNeo "$@"
"""


def main():
    parser = argparse.ArgumentParser(description="Compare committed graph transactions in disposable ARM64 VMs.")
    parser.add_argument("pggql_image")
    parser.add_argument("age_image")
    parser.add_argument("neo4j_image")
    parser.add_argument("cpus")
    parser.add_argument("memory")
    parser.add_argument("--warmup", type=int, default=120, help="transactions per connection")
    parser.add_argument("--samples", type=int, default=1200, help="measured transactions per connection")
    parser.add_argument("--engines", nargs="+", choices=("pggql", "age", "neo4j"),
                        default=("pggql", "age", "neo4j"))
    parser.add_argument("--clients", nargs="+", type=int, choices=(1, 4, 8), default=(1, 4, 8))
    parser.add_argument("--workloads", nargs="+", choices=("write", "mixed", "rls"),
                        default=("write", "mixed", "rls"))
    parser.add_argument("--profile", action="store_true", help="collect separate pggql CPU, SQL, wait and WAL diagnostics")
    stats = parser.add_mutually_exclusive_group()
    stats.add_argument("--auto-ids", action="store_true",
                       help="leave pggql registry statistics to PostgreSQL, skipping the initial manual vacuum/analyze")
    stats.add_argument("--analyze-ids", action="store_true",
                       help="refresh pggql registry statistics between warmup and measurement")
    parser.add_argument("--pggql-edge-indexes", choices=("off", "covering-paths"), default="off",
                        help="add the two SNB covering-path indexes to the pggql fixture only")
    args = parser.parse_args()
    if args.warmup < 0 or args.samples < 4 or args.warmup % 4 or args.samples % 4:
        parser.error("warmup and samples must be multiples of four, with warmup >= 0 and samples >= 4")
    if "pggql" not in args.engines and set(args.workloads) == {"rls"}:
        parser.error("the rls workload requires pggql")
    if args.pggql_edge_indexes != "off" and "pggql" not in args.engines:
        parser.error("--pggql-edge-indexes covering-paths requires the pggql engine")
    for enabled, flag in ((args.profile, "--profile"), (args.analyze_ids, "--analyze-ids"),
                          (args.auto_ids, "--auto-ids")):
        if enabled and (args.engines != ["pggql"] or args.workloads != ["write"]):
            parser.error(f"{flag} requires --engines pggql --workloads write")
    container = os.environ.get("CONTAINER", "container")
    tools = Path(__file__).resolve().parent
    run = [container, "run", "--rm", "--network", "none", "--platform", "linux/arm64",
           "--cpus", args.cpus, "--memory", args.memory, "--volume", f"{tools}:/fixture:ro"]
    images = dict(pggql=args.pggql_image, age=args.age_image, neo4j=args.neo4j_image)
    print("# rate,engine,workload,clients,reads,writes,failed,retried,seconds,committed_tps,write_tps")
    print("# latency,engine,workload,clients,operation,samples,p95_ms,p99_ms")
    print("# pg_table,phase,relation,estimated_live,estimated_dead,autovacuums,total_bytes")
    if args.pggql_edge_indexes == "covering-paths":
        print("# pg_covering_index_bytes,bytes_after_vacuum")
    if args.profile:
        print("# profile_sql,scope,calls,total_exec_ms,mean_exec_ms,wal_bytes,sql")
        print("# profile_wal,writes,write_ms,fsyncs,fsync_ms")
    for engine in args.engines:
        image = images[engine]
        covering_paths = engine == "pggql" and args.pggql_edge_indexes == "covering-paths"
        (info,) = json.loads(subprocess.check_output([container, "image", "inspect", image], text=True))
        digest = info["configuration"]["descriptor"]["digest"]
        if engine == "neo4j":
            cmd = run + ["--entrypoint", "/bin/bash", "--user", "neo4j", image,
                         "/fixture/compare-neo4j.sh", "sh", "-eu", "-c", NEO_CLIENT, "bench"]
        else:
            env = []
            if args.profile:
                env += ["--env", "PG_TEST_TX_PROFILE=1"]
            if args.auto_ids:
                env += ["--env", "PG_TEST_TX_AUTO_IDS=1"]
            if args.analyze_ids:
                env += ["--env", "PG_TEST_TX_ANALYZE_IDS=1"]
            if covering_paths:
                env += ["--env", "PG_TEST_TX_COVERING_PATHS=1"]
            cmd = run + env + ["--env", "PG_TEST_LOOPBACK=1", image, "sh", "/fixture/test-container.sh",
                         "sh", "-eu", "-c", PG_CLIENT, "bench"]
        for workload in args.workloads:
            if workload == "rls" and engine != "pggql":
                continue
            for clients in args.clients:
                print(f"# case={engine}/{workload}/{clients} image={image} digest={digest} "
                      f"cpus={args.cpus} memory={args.memory} warmup={args.warmup} samples={args.samples}"
                      f"{' profile=on' if args.profile else ''}{' analyze_ids=on' if args.analyze_ids else ''}"
                      f"{' auto_ids=on' if args.auto_ids else ''}"
                      f"{' edge_indexes=covering-paths' if covering_paths else ''}",
                      flush=True)
                subprocess.run(cmd + [str(clients), workload, str(args.warmup), str(args.samples), engine],
                               check=True)


if __name__ == "__main__":
    main()
