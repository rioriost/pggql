#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Inventory server-specific C definitions and their local WP contracts."""
import argparse
import csv
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[2]


def definitions(pg_config, gcc):
    """Ask GCC which definitions survive preprocessing with this server's headers."""
    def pg(arg):
        return subprocess.check_output([pg_config, arg], text=True).strip()

    print(pg("--version"), file=sys.stderr)
    includes = ["-I.", "-I" + pg("--includedir-server"), "-I" + pg("--includedir")]
    makefile = (ROOT / "Makefile.pgxs").read_text().replace("\\\n", " ")
    objects = re.search(r"^OBJS = (.+)$", makefile, re.M)[1].split()
    inputs = {Path(obj).with_suffix(".c") for obj in objects if obj.startswith("src/")}
    if inputs != {p.relative_to(ROOT) for p in (ROOT / "src").rglob("*.c")}:
        raise ValueError("review the production source inventory")
    with tempfile.TemporaryDirectory() as directory:
        aux = Path(directory) / "defs.aux"
        # Include the header-only libpq adapter as a separate translation unit.
        for source in [*sorted(inputs), Path("src/pggql_client.h")]:
            subprocess.run([gcc, "-O0", *includes, "-aux-info", aux, "-x", "c", "-c", source,
                            "-o", aux.with_suffix(".o")], cwd=ROOT, check=True)
            for line in aux.read_text().splitlines():
                if re.match(r"^/\* (?:\./)?src/[^:]+:\d+:[NO]F \*/", line):
                    yield line


def inventory(lines):
    entries = {}
    for line in lines:
        # GCC emits e.g. "sigjmp_buf (*frame (sigjmp_buf (*p)))".
        # The first parenthesis may introduce a pointer declarator.
        match = re.match(r"^/\* ((?:\./)?src/[^:]+):(\d+):[NO]F \*/ "
                         r"[^(]*?(?:\(\*+)?\b(\w+) \((?!\*)", line)
        if not match:
            raise ValueError("unexpected GCC definition: " + line[:90])
        source, number, name = match.groups()
        if name.startswith("pg_finfo_") or name == "Pg_magic_func":
            continue
        key = os.path.normpath(source), name
        if entries.setdefault(key, int(number)) != int(number):
            raise ValueError("ambiguous definition: " + name)
    if not entries:
        raise ValueError("no C definitions")
    return entries


def proof_fingerprint():
    """Bind the log to local verification units, contracts and WP selection."""
    makefile = ROOT / "Makefile"
    target = makefile.read_text().split("\ntest-frama-c:\n", 1)[1].split("\n\n", 1)[0]
    paths = {ROOT / path for path in re.findall(r"formal/frama-c/[\w.-]+\.c\b", target)}
    if not paths:
        raise ValueError("no verification units")
    pending = list(paths)
    while pending:
        path = pending.pop()
        source = path.read_text()
        if path in (ROOT / "src/query/query.h", ROOT / "src/labels.h", ROOT / "src/query/status.c", ROOT / "src/graphid.c"):
            # Only the server compatibility section is excluded by this harness.
            source = re.sub(r"#ifndef __FRAMAC__.*?#endif /\* !__FRAMAC__ \*/", "", source, flags=re.S)
        for name in re.findall(r'^\s*#\s*include\s*"([^"]+)"', source, re.M):
            child = (path.parent / name).resolve()
            child.relative_to(ROOT)
            if child not in paths:
                paths.add(child)
                pending.append(child)
    digest = hashlib.sha256(target.encode())
    for path in sorted(paths):
        digest.update(path.relative_to(ROOT).as_posix().encode() + b"\0")
        digest.update(hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()


def check_fingerprint(log):
    stamps = re.findall(r"^WP inputs SHA-256: (.*)$", log, re.M)
    if stamps != [proof_fingerprint()] * 2:
        raise ValueError("WP log is incomplete or belongs to different verification inputs")
    start, report, end = log.split("WP inputs SHA-256: ")
    if "[wp] Proved goals:" in start or "[wp] Proved goals:" in end:
        raise ValueError("WP summary outside the verified run")
    return report


def contracts(log, entries):
    log = check_fingerprint(log)
    makefile = (ROOT / "Makefile").read_text()
    requested = {f for group in re.findall(r"^\s*-wp-fct ([a-zA-Z_0-9,]+)", makefile, re.M)
                 for f in group.split(",")}
    annotations = re.findall(r"^\[rte:annot\] annotating function (\w+)$", log, re.M)
    checked = set(annotations)
    if len(annotations) != len(checked):
        raise ValueError("duplicate WP function annotations")
    scores = re.findall(r"^\[wp\] Proved goals:[ \t]+(\d+) / (\d+)[ \t]*$", log, re.M)
    if (not requested or checked != requested or len(scores) != 1 or
            scores[0][0] != scores[0][1] or int(scores[0][0]) == 0):
        raise ValueError("WP proof set missing, changed or incomplete")
    # A truncated transcript can retain the summary and every ensures
    # clause while losing some of the individual safety obligations.
    goals = re.findall(r"^\[wp\] \[[^\]\n]+\] Goal (\w+) : (.*)$", log, re.M)
    proved = {key for key, status in goals if re.match(r"Valid(?: |$)", status)}
    if (len(goals) != int(scores[0][0]) or len(proved) != len(goals) or
            log.count("[wp] Proved goals:") != 1):
        raise ValueError("incomplete, duplicated or unproved individual WP goals")
    # WP names postconditions under a behavior after that behavior.
    # Require the whole partition, without accepting arbitrary prefixes
    # that could belong to a different function with a longer name.
    partitions = {
        "character_suffix_fits": (("strict", "truncate"), "strict_truncate"),
        "qualifies_length": (("qualified", "unconditional"), "qualified_unconditional"),
        "add_native_reference_domain": (("incompatible_oid", "matching_oid"), "incompatible_oid"),
        "bind_cached_child_input": (("different_prefix", "matching_prefix"), "different_prefix_matching"),
        "gql_type_variant": (("same", "copy"), "copy_same"),
        "refine_match_column": (("keep", "materialize"), "keep_materialize"),
        "emit_unframed_distinct_domain": (("native_bool", "deferred_case"),
                                           "deferred_case_native"),
        "copy_nullable_match_field": (("reuse", "copy"), "copy_reuse"),
        "table_projection_skip_metadata": (("keep_public", "other_string", "omit_metadata"),
                                           "keep_public_omit"),
    }
    for name in checked:
        prefix = "typed_" + name + "_"
        if name in partitions:
            cases, partition = partitions[name]
            required = {prefix + case + "_ensures" for case in cases}
            required.update(prefix + kind + "_" + partition
                            for kind in ("complete", "disjoint"))
            postcondition = required <= proved
        else:
            postcondition = any(re.fullmatch(prefix + r"ensures(?:_\w+)?", goal)
                                for goal in proved)
        if sum(n == name for _, n in entries) != 1 or not postcondition:
            raise ValueError("missing unique definition or proved postcondition: " + name)
    return checked


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pg-config", default="pg_config")
    parser.add_argument("--gcc", default="gcc")
    parser.add_argument("--wp-log", type=Path, help="successful make test-frama-c log for this tree")
    parser.add_argument("--definitions", type=Path, help="input from --emit-definitions in the PG build environment")
    parser.add_argument("--emit-definitions", action="store_true")
    parser.add_argument("--wp-fingerprint", action="store_true", help="identify verification inputs")
    args = parser.parse_args()
    if args.wp_fingerprint:
        print("WP inputs SHA-256: " + proof_fingerprint())
        return
    lines = (args.definitions.read_text().splitlines() if args.definitions
             else list(definitions(args.pg_config, args.gcc)))
    entries = inventory(lines)
    if args.emit_definitions:
        print("\n".join(lines))
        return
    if not args.wp_log:
        parser.error("--wp-log is required to count covered functions")
    checked = contracts(args.wp_log.read_text(), entries)
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["source", "line", "function", "local_wp_contract"])
    for (source, name), number in sorted(entries.items()):
        writer.writerow([source, number, name, int(name in checked)])
    print(f"Local WP contracts: {len(checked)}/{len(entries)} "
          f"({100 * len(checked) / len(entries):.4f}%)", file=sys.stderr)


if __name__ == "__main__":
    main()
