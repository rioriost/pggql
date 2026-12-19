# SPDX-License-Identifier: MIT
"""Validate a complete run and render the same measurements in both READMEs."""

import argparse
import csv
import hashlib
import re
from decimal import Decimal
from itertools import product
from pathlib import Path
from statistics import median

ROOT = Path(__file__).resolve().parents[1]
RUN = ROOT / "docs" / "benchmarks" / "2026-12-19"
ENGINES = ("pg18", "pg19", "age", "neo4j")
HEADERS = ("pggql / PG 18.7", "pggql / PG 19.0", "AGE 1.8.0 / PG 18.7", "Neo4j 5.26.33")
# Per case: inputs, warmups and timed repetitions per input, exact driver names.
SUITES = {
    "shortest": (1, 10, 30, "chain_any wide_any wide_all wide_miss"),
    "patterns": (4, 10, 30, "fixed selective wide fork cycle bounded segmented distinct topn"),
    "snb": (8, 2, 6, "is3 ic9 ic13"),
    "lsqb": (1, 2, 6, "q1 q2 q4 q5"),
    "analytics": (1, 2, 6, "country_membership forum_replies"),
}


def require(condition, context):
    if not condition:
        raise ValueError(f"Invalid benchmark evidence: {context}")


# These two captured files predate image/version capture for shortest paths.
# Exempt only their exact bytes, so a fresh or edited run needs provenance.
LEGACY_SHORTEST = {
    "18": "07ce822b4e8fb78dae8ca39759f8d5d4866b3846ca5eefcc3ae056ec270adfd7",
    "19": "9858fb943fe3d3efefe319463e8c8e197f952d20347a60beb98944bd4241ef8c",
}


def check_images(path, suite, run, header, images):
    # A replacement CSV can have valid counts and versions but a different build.
    # Only the comparison engines use separate images for transaction drivers.
    tx = suite == "transactions"
    engines = ["age", "neo4j"] if run == "others" else ["pggql"]
    if suite == "shortest" and run == "18":
        engines.extend(["age", "neo4j"])
    if tx:
        expected = {f"{e}/{w}/{c}" for e, w, c in product(engines, ("write", "mixed"), (1, 4, 8))}
        prefix, suffix = "# case=", r" image=\S+ digest=(sha256:[0-9a-f]{64}) .+"
    else:
        expected = set(engines)
        prefix, suffix = "# image=", r" ref=\S+ digest=(sha256:[0-9a-f]{64}) platform=linux/arm64"
    for line in header:
        if not line.startswith(prefix):
            continue
        match = re.fullmatch(prefix + r"(\S+)" + suffix, line)
        require(match and match[1] in expected, (path, line))
        case, digest = match.groups()
        expected.remove(case)
        engine = case.split("/")[0]
        key = "pg" + run if engine == "pggql" else engine + ("-tx" if tx else "")
        require(images.setdefault(key, digest) == digest, (path, key, "inconsistent image digest"))
    require(not expected, (path, "missing image records", expected))


def check_read_settings(path, suite, run, header, warmup, trials):
    # Verify the fixture and tuning as well as how many samples were taken.
    timing = f"warmup={warmup} samples={trials} cpus=2 memory=2g"
    inputs, _, _, cases = SUITES[suite]
    options = []
    if suite == "shortest":
        mode = "compare" if run == "18" else "single"
        expected = (f"# width=16 {timing} bfs=auto mode={mode} direction=out background=0 "
                    "reachable=0 age_cache_probe=off layer_expand=auto")
    elif suite == "patterns":
        expected = f"# read patterns width=16 inputs={inputs} {timing}"
        require("# vertices=2112 link=6720 close=256" in header, path)
    elif suite == "snb":
        expected = f"# SNB Interactive v1 SF0.1 read subset suite=core parameters={inputs} {timing}"
        require("# persons=1528 knows=14073 messages=286744" in header, path)
        options = ["# pggql edge indexes: off"]
    else:
        queries = ",".join(cases.split())
        expected = f"# LSQB projected-FK dataset suite={suite} scale=0.1 queries={queries} {timing}"
        require("# vertices=424274 edges=1568605" in header, path)
        # A timing for a different answer is not comparable, even for the same fixture.
        answers = ((8773828, 82990, 784511, 1079722) if suite == "lsqb" else (96, 20))
        unit = "count" if suite == "lsqb" else "rows"
        expected_answers = [f"# {case} expected {unit}={value}" for case, value in zip(cases.split(), answers)]
        require([h for h in header if " expected " in h] == expected_answers, (path, "answer checks"))
        options = ["# pggql edge indexes: off", "# pggql join mode: default",
                   "# pggql fixed cycle count: auto", "# pggql fixed leaf count: auto"]
        # The comparison-only driver can print this option but never applies it.
        stats = "# pggql label statistics target: 2000"
        if run != "others" or stats in header:
            options.append(stats)
    settings = [line for line in header if "warmup=" in line]
    require(settings == [expected], (path, "read settings", settings))
    actual = [line for line in header if line.startswith("# pggql ") and ":" in line]
    require(sorted(actual) == sorted(options), (path, "pggql read options", actual))


def check_read_versions(path, suite, run, header, lines):
    expected = []
    if run != "others":
        expected.append(("pggql", "18.7" if run == "18" else "19.0", "pg_gql 1.0.1"))
    if run == "others" or (suite == "shortest" and run == "18"):
        expected.append(("age", "18.7", "AGE 1.8.0"))
        prefix = "Neo4j " if suite == "shortest" else "# neo4j: Neo4j "
        require([line for line in lines if line.startswith(prefix)] == [prefix + "5.26.33"],
                (path, "Neo4j version"))
    for engine, version, extension in expected:
        versions = [line for line in header if line.startswith(f"# {engine}: ")]
        require(len(versions) == 1 and versions[0].startswith(f"# {engine}: PostgreSQL {version} ") and
                versions[0].endswith(" / " + extension), (path, engine, "server version"))


def check_transaction_cases(path, run, lines, warmup, trials):
    # Each case uses a fresh server. A correct version or durability flag in
    # another case must not mask a missing or inconsistent setting here.
    starts = [i for i, line in enumerate(lines) if line.startswith("# case=")]
    for start, end in zip(starts, starts[1:] + [len(lines)]):
        case = lines[start].split()[1].removeprefix("case=")
        require(lines[start].split()[4:] == ["cpus=2", "memory=2g", f"warmup={warmup}", f"samples={trials}"],
                (path, case, "transaction settings"))
        block = lines[start + 1:end]
        header = [line for line in block if line.startswith("# ")]
        neo = case.startswith("neo4j/")
        versions = [line for line in block if line.startswith("Neo4j ")]
        require(versions == (["Neo4j 5.26.33"] if neo else []), (path, case, "Neo4j version"))
        if neo:
            require(len(header) == 1 and header[0].startswith("# Bolt driver "), (path, case, "Bolt version"))
        else:
            version = "19.0" if run == "19" else "18.7"
            extension = "age 1.8.0" if run == "others" else "pg_gql 1.0.1"
            versions = [line for line in header if line.startswith("# PostgreSQL ")]
            require(len(versions) == 1 and versions[0].startswith(f"# PostgreSQL {version} ") and
                    f" / {extension} / JDBC " in versions[0], (path, case, "server version"))
            for setting in ("fsync=on", "synchronous_commit=on", "full_page_writes=on",
                            "autovacuum=on", "shared_buffers=128MB", "transaction_isolation=read committed"):
                prefix = "# " + setting.split("=")[0] + "="
                require([h for h in header if h.startswith(prefix)] == ["# " + setting], (path, case, setting))
        rows = [line for line in block if line.startswith(("rate,", "latency,"))]
        require(rows and all(line.split(",", 4)[1:4] == case.split("/") for line in rows),
                (path, case, "transaction rows"))


def records(directory, suite, warmup, trials, images):
    # The shortest-path driver includes both comparison engines in the PG18 file.
    fingerprint = None
    for run in (("18", "19") if suite == "shortest" else ("18", "19", "others")):
        path = directory / f"{suite}-{run}.csv"
        lines = path.read_text(encoding="utf-8").splitlines()
        header = [line for line in lines if line.startswith("#")]
        legacy = suite == "shortest" and hashlib.sha256(path.read_bytes()).hexdigest() == LEGACY_SHORTEST[run]
        if not legacy:
            check_images(path, suite, run, header, images)
        if suite == "transactions":
            check_transaction_cases(path, run, lines, warmup, trials)
        else:
            check_read_settings(path, suite, run, header, warmup, trials)
            if not legacy:
                check_read_versions(path, suite, run, header, lines)
            if suite != "shortest":
                inputs = sorted(line for line in header if line.startswith(("# archive=", "# fixture=")))
                count = {"patterns": 4, "snb": 2, "lsqb": 1, "analytics": 1}[suite]
                kind = "fixture" if suite == "patterns" else "archive"
                require(len(inputs) == len(set(inputs)) == count and
                        all(re.fullmatch(r"# " + kind + r"=\S+ sha256=[0-9a-f]{64}", line) for line in inputs),
                        (path, "input hashes"))
                require(fingerprint is None or fingerprint == inputs, (path, "inconsistent input hashes"))
                fingerprint = inputs
        for row in csv.reader(line for line in lines if not line.startswith("#")):
            if not row or row == ["Neo4j 5.26.33"]:
                continue
            if suite == "transactions" and (
                row[0] in ("pg_table", "pg_lock_waits_50ms", "pg_vacuum_ms", "pg_wal",
                           "server started", "server stopped")
                or row[0].startswith("waiting for server to ")
            ):
                continue
            require(len(row) >= 5, (path, row))
            if row[1] == "pggql":
                require(run in ("18", "19"), path)
                row[1] = "pg" + run
            else:
                require((run == "others" or (suite == "shortest" and run == "18"))
                        and row[1] in ("age", "neo4j"), (path, row))
            yield row


def read_rows(directory, images):
    rows = []
    for suite, (inputs, warmup, trials, cases) in SUITES.items():
        keys = set(product(range(1, inputs + 1), range(1, trials + 1)))
        groups = {key: {} for key in product(cases.split(), ENGINES)}
        for row in records(directory, suite, warmup, trials, images):
            require(row[0] == "sample" and len(row) == (5 if suite == "shortest" else 6), row)
            group = groups[row[2], row[1]]
            key = (1 if suite == "shortest" else int(row[3]), int(row[-2]))
            ms = Decimal(row[-1])
            require(key in keys and key not in group and ms.is_finite() and ms > 0, row)
            group[key] = ms
        for case in cases.split():
            cells = [suite, f"`{case}`", str(len(keys))]
            for engine in ENGINES:
                group = groups[case, engine]
                require(group.keys() == keys, (suite, case, engine, keys - group.keys()))
                times = sorted(group.values())
                p95 = times[(95 * len(times) + 99) // 100 - 1]
                cells.append(f"{median(times):.4f} / {p95:.3f}")
            rows.append(cells)
    return rows


def transaction_rows(directory, images):
    rates, latency = {}, {}
    for row in records(directory, "transactions", 120, 1200, images):
        kind, engine, workload, clients, *values = row
        key = workload, int(clients), engine
        if kind == "rate":
            require(len(values) == 7 and key not in rates, row)
            rates[key] = values
        else:
            require(kind == "latency" and len(values) == 4 and (key, values[0]) not in latency, row)
            latency[key, values[0]] = values[1:]

    rows = []
    for workload, clients in product(("write", "mixed"), (1, 4, 8)):
        cells = [workload, str(clients)]
        total = 1200 * clients
        writes = (300 if workload == "mixed" else 1200) * clients
        for engine in ENGINES:
            key = workload, clients, engine
            reads, nw, failed, retried, elapsed, tps, write_tps = rates.pop(key)
            require(list(map(int, (reads, nw, failed, retried))) == [total - writes, writes, 0, 0], key)
            seconds = Decimal(elapsed)
            require(seconds.is_finite() and seconds > 0, key)
            for n, rate in ((total, Decimal(tps)), (writes, Decimal(write_tps))):
                # Elapsed seconds and rates are rounded independently by the driver.
                tolerance = Decimal("0.005") + rate * Decimal("0.0000005") / seconds
                require(rate.is_finite() and rate > 0 and abs(n / seconds - rate) <= tolerance, key)
            sizes = dict(write_tx=writes, insert=writes, update=writes, delete=writes, commit=total)
            if total > writes:
                sizes.update(read_tx=total - writes, read=total - writes)
            for op, expected in sizes.items():
                count, p95, p99 = latency.pop((key, op))
                require(int(count) == expected and Decimal(p99).is_finite()
                        and Decimal(p99) >= Decimal(p95) >= 0, (key, op))
                if op == "write_tx":
                    cells.append(f"{tps} / {p95}")
        rows.append(cells)
    require(not rates and not latency, "unexpected transaction records")
    return rows


def table(labels, rows):
    lines = [(*labels, *HEADERS), ("---", "---", *(["---:"] * (len(rows[0]) - 2))), *rows]
    return "\n".join("| " + " | ".join(row) + " |" for row in lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--check", action="store_true", help="reject stale or incomplete tables")
    mode.add_argument("--write", action="store_true", help="update the two generated sections")
    parser.add_argument("--data", type=Path, default=RUN)
    args = parser.parse_args()
    images = {}
    reads = read_rows(args.data, images)
    tx = transaction_rows(args.data, images)
    for lang, path in (("en", ROOT / "README.md"), ("ja", ROOT / "README.ja.md")):
        original = text = path.read_text(encoding="utf-8")
        for name, labels, rows in (
            ("reads", ("Suite", "Case", "n") if lang == "en" else ("系列", "ケース", "n"), reads),
            ("transactions", ("Workload", "Clients") if lang == "en" else ("負荷", "接続数"), tx),
        ):
            start, end = f"<!-- {name}:start -->", f"<!-- {name}:end -->"
            require(text.count(start) == text.count(end) == 1, (path, name))
            i = text.index(start) + len(start)
            text = text[:i] + "\n" + table(labels, rows) + "\n" + text[text.index(end, i):]
        if args.write:
            path.write_text(text, encoding="utf-8")
        elif text != original:
            raise SystemExit(f"{path.name} differs from the samples. Run tools/report-benchmarks.py --write")
    print(f"Verified {len(reads)} reads and {len(tx)} transaction cases per configuration.")


if __name__ == "__main__":
    main()
