# SPDX-License-Identifier: MIT

import csv
import json
import os
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys
from collections import Counter


def safe_child_path(directory, filename):
    base = Path(directory).resolve()
    if "/" in filename or "\\" in filename or filename in ("", ".", ".."):
        raise ValueError(f"unsafe relative file name: {filename}")
    target = (base / filename).resolve()
    if not target.is_relative_to(base):
        raise ValueError(f"path escapes base directory: {filename}")
    return target


def extract_tar_safely(archive, destination, extra_args=()):
    base = Path(destination).resolve()
    listing = subprocess.run(
        ["tar", "-tf", str(archive)],
        check=True,
        text=True,
        encoding="utf-8",
        stdout=subprocess.PIPE,
    )
    for raw_member in listing.stdout.splitlines():
        member = PurePosixPath(raw_member)
        if member.is_absolute() or ".." in member.parts:
            raise ValueError(f"unsafe archive member path in {archive}: {raw_member}")
        if not (base / member).resolve().is_relative_to(base):
            raise ValueError(f"archive member escapes destination in {archive}: {raw_member}")
    subprocess.run(
        ["tar", "--no-same-owner", "--no-same-permissions", "-xf", str(archive), "-C", str(base), *extra_args],
        check=True,
    )


def write_table(directory, name, columns, rows):
    with safe_child_path(directory, f"{name}.csv").open("w", encoding="utf-8", newline="") as stream:
        writer = csv.writer(stream, lineterminator="\n")
        writer.writerow(columns)
        writer.writerows(rows)


def row_bag(rows):
    return Counter(tuple(sorted(row.items())) for row in rows)


def run_engine(args, engine, image, fixture, expected, counts, sql, java_class, pg_vars, java_args, unordered):
    cmd = [
        os.environ.get("CONTAINER", "container"), "run", "--rm", "--network", "none",
        "--platform", "linux/arm64", "--cpus", args.cpus, "--memory", args.memory,
        "--volume", f"{fixture}:/fixture:ro",
    ]
    if engine == "neo4j":
        cmd += [
            "--entrypoint", "/bin/bash", "--env", "NEO4J_BENCH_IMPORT=/fixture", image,
            "compare-neo4j.sh", "java", "-cp", "/var/lib/neo4j/lib/*", java_class,
            str(args.warmup), str(args.samples), *java_args,
        ]
        sql = None
    else:
        cmd += [
            "--interactive", image, "sh", "tools/test-container.sh", "psql", "-X", "-qAt", "-f", "-",
            "-v", "use_age=" + ("on" if engine == "age" else "off"),
            "-v", f"warmup={args.warmup}", "-v", f"samples={args.samples}",
        ]
        for variable in pg_vars:
            cmd += ["-v", variable]
    print(f"Running {engine} ...", file=sys.stderr, flush=True)
    result = subprocess.run(cmd, input=sql, text=True, encoding="utf-8", stdout=subprocess.PIPE)
    if result.returncode:
        print(result.stdout[-8000:], file=sys.stderr)
        result.check_returncode()

    workload_keys = sorted(sorted(expected), key=lambda key: key[0], reverse=True)
    checked = set()
    timings = []
    versions = []
    loaded = {}
    for line in result.stdout.split("\n"):
        if line.startswith("check,"):
            _, workload, seq, payload = line.split(",", 3)
            key = workload, int(seq)
            actual = json.loads(payload)
            if key not in expected or key in checked:
                raise ValueError(f"{engine}: unexpected or repeated validation case {key}")
            rows = expected[key]
            if workload in unordered:
                want, got = row_bag(rows), row_bag(actual)
                if want != got:
                    missing = next(iter(want - got), None)
                    extra = next(iter(got - want), None)
                    raise ValueError(f"{engine} {key}: expected {len(rows)} rows, got {len(actual)}; "
                                     f"missing row: {missing!r}; extra row: {extra!r}")
            elif actual != rows:
                mismatch = next((i for i, (a, b) in enumerate(zip(rows, actual)) if a != b),
                                min(len(rows), len(actual)))
                raise ValueError(f"{engine} {key}: expected {len(rows)} rows, got {len(actual)}; "
                                 f"first difference at row {mismatch + 1}: "
                                 f"expected {rows[mismatch:mismatch + 1]!r}, got {actual[mismatch:mismatch + 1]!r}")
            checked.add(key)
        elif line.startswith("Time: "):
            match = re.fullmatch(r"Time: (\d+\.\d+) ms(?: \([^)]+\))?", line)
            if match is None:
                raise ValueError(f"{engine}: unexpected psql timing {line!r}")
            timings.append(float(match[1]))
        elif line.startswith("elapsed,"):
            _, workload, seq, ms = line.split(",")
            key = workload, int(seq)
            if key != workload_keys[len(timings) % len(workload_keys)]:
                raise ValueError(f"{engine}: unexpected timing order for {key}")
            timings.append(float(ms))
        elif line.startswith(("loaded,", "loaded_extended,")):
            tag, *values = line.split(",")
            if tag in loaded:
                raise ValueError(f"{engine}: repeated fixture check {tag}")
            loaded[tag] = tuple(map(int, values))
        elif line.startswith("version,") or line.startswith("Neo4j "):
            versions.append(line)
    if loaded != counts:
        raise ValueError(f"{engine}: expected graph counts {counts}, got {loaded}")
    if checked != expected.keys():
        raise ValueError(f"{engine}: missing result checks {expected.keys() - checked}")
    total = (args.samples + args.warmup) * len(workload_keys)
    # psql also times the SELECT that generated the statements, after executing them.
    if len(timings) != total + (engine != "neo4j"):
        raise ValueError(f"{engine}: expected {total} query timings, got {len(timings)} including harness")
    output = [f"# {engine}: {version.removeprefix('version,')}" for version in versions]
    for i in range(args.warmup * len(workload_keys), total):
        workload, seq = workload_keys[i % len(workload_keys)]
        trial = i // len(workload_keys) - args.warmup + 1
        output.append(f"sample,{engine},{workload},{seq},{trial},{timings[i]:.3f}")
    return output


def report_images(engines):
    container = os.environ.get("CONTAINER", "container")
    for engine, image in engines:
        data = subprocess.check_output([container, "image", "inspect", image], text=True)
        (info,) = json.loads(data)
        digest = info["configuration"]["descriptor"]["digest"]
        print(f"# image={engine} ref={image} digest={digest} platform=linux/arm64", flush=True)


def compare(args, fixture, expected, counts, sql_file, java_class, *, pg_vars=(), java_args=(), unordered=()):
    if len(set(args.engines)) != len(args.engines):
        raise ValueError("engine names must be unique")
    engines = [(name, getattr(args, name + "_image")) for name in args.engines]
    report_images(engines)
    sql = sql_file.read_text(encoding="utf-8")
    outputs = [run_engine(args, engine, image, fixture, expected, counts, sql, java_class,
                          pg_vars, java_args, unordered) for engine, image in engines]
    for output in outputs:
        print("\n".join(output))
