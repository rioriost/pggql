#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Expand the 2024 numeric rule index, apply Cor.1 and join two PGXS runs.

A test witness is not a proof of every branch. Unknown applicability must
stay visible. Never infer a pass from the existence of a test file.
"""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import csv
from dataclasses import asdict, dataclass
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
DATA = ROOT / "test/conformance"
PROFILE = {"GC04", "GG01"}
# Corrections to top-level rule identities. A change below a top-level
# number invalidates evidence for the whole rule, not just one branch.
REMOVE = ("14.7:SR7", "14.12:CR3", "20.16:CR1", "20.26:CR2", "20.27:CR1")
ADD = {
    "7.1:CR1.1": "GS09", "7.1:CR1.2": "GS17", "7.3:CR1": "GS18",
    "14.7:SR12": "", "14.7:CR2": "GP05", "14.10:CR2-C1": "GQ27",
    "18.1:SR20.1": "", "18.1:SR20.2": "", "18.9:CR40.1": "GV51",
    "21.2:CR11.1": "GV35",
}
REPLACE = """
4.2.5.1:TEXT 4.2.5.3:TEXT 4.8.4:TEXT 4.13.2.3:TEXT 4.13.2.4:TEXT 4.13.2.5:TEXT
4.13.2.7:TEXT 4.14.4.2:L1.7 4.14.4.3:L1.5
7.2:CR6 7.2:CR7 14.7:SR11 14.10:SR4 14.11:SR10 14.12:SR12
15.1:SR8 15.1:SR9 16.8:SR4 17.1:BNF295 18.2:SR4 18.9:BNF413 18.9:SR89
18.9:CR3 18.9:CR4 18.9:CR14 18.9:CR15 18.9:CR16 18.9:CR17 18.9:CR35
20.7:SR2 20.8:GR4 20.9:GR3 20.9:GR7 20.11:GR3 20.15:GR1 20.16:GR1
20.22:GR7 20.22:GR8 20.26:CR1 21.2:CR7 21.2:CR12 21.3:BNF705 21.3:BNF717 21.3:BNF718 21.3:BNF719 21.3:BNF721
22.10:GR4 22.17:SR2
""".split()


@dataclass
class Rule:
    key: str
    feature: str = ""
    edition: str = "2024"
    scope: str = "review"
    section_choices: str = ""
    reason: str = ""
    tests: str = ""
    verdict: str = ""
    basis: str = ""
    result: str = "unverified"
    observed: bool = False


def index():
    rules = {}

    def insert(key, feature="", edition="2024"):
        if key in rules:
            raise ValueError(f"duplicate rule {key}")
        rules[key] = Rule(key, feature, edition)

    with (DATA / "2024.csv").open() as src:
        sections = list(csv.DictReader(src))
    if len({r["section"] for r in sections}) != 334 or len(sections) != 334:
        raise ValueError("incomplete clause inventory")
    production = 0
    for row in sections:
        section = row["section"]
        prefix = section + ":"
        if (section.split(".")[0] in ("4", "5", "23") and
                not any(other["section"].startswith(section + ".") for other in sections) and
                section != "23.2"):
            # Prose, diagrams and status tables are outstanding review units.
            # They are not individually numbered SR/GR clauses.
            insert(prefix + "TEXT")
        for _ in range(int(row["productions"])):
            production += 1
            insert(f"{prefix}BNF{production}")
        for code in row["conditions"].split():
            insert(prefix + code)
        for group, count in enumerate(row["lists"].split(), 1):
            for n in range(1, int(count) + 1):
                insert(f"{prefix}L{group}.{n}")
        for field, kind in (("syntax", "SR"), ("general", "GR")):
            for n in range(1, int(row[field]) + 1):
                insert(f"{prefix}{kind}{n}")
        for n, feature in enumerate(row["restrictions"].split(), 1):
            insert(f"{prefix}CR{n}", "" if feature == "-" else feature)
    if production != 814:
        raise ValueError("incomplete production index")
    # These restrictions occur outside the numbered CR lists (§5.3.7).
    insert("4.9.2:ICR1", "GA08")
    insert("4.2.5.3:ICR1", "GC00", "Cor.1")
    for key in REMOVE:
        del rules[key]
    for key, feature in ADD.items():
        insert(key, feature, "Cor.1")
    for key in REPLACE:
        rules[key].edition = "Cor.1"
    for rule in rules.values():
        if rule.feature:
            rule.scope = "relaxed" if rule.feature in PROFILE else "restriction"
        elif ":CR" in rule.key:
            rule.scope = "required"
    # Standalone requirements in unnumbered prose. P ordinals are local
    # to this inventory. Do not also count quotations, numbered lists,
    # notes, or the implicit feature gates above as prose rules.
    for sec, count in {
        "4.6.2": 1, "4.7.1": 1, "4.9.2": 1, "4.9.3": 1, "4.10.2.3": 1,
        "4.11.4": 1, "4.11.5": 3, "4.12.6": 1, "4.15.4": 1,
        "4.16.3.1": 3, "4.16.4": 1, "4.16.5.5": 1, "4.16.6.1": 1,
        "4.16.6.2": 1, "4.16.6.3": 1, "23.1": 1,
    }.items():
        for n in range(1, count + 1):
            insert(f"{sec}:P{n}")
    choices = {row["section"]: row["choices"] for row in sections}
    choices["4.8.4"] += " UA003"
    if len({name for ids in choices.values() for name in ids.split()}) != 137:
        raise ValueError("incomplete section choice mapping")
    for r in rules.values():
        r.section_choices = choices[r.key.split(":")[0]]
    # Separate the open-ended obligations from their concrete test cases.
    for name in ("model", "semantics", "1", "2.version", "2.UTS10", "2.UAX15",
                 "2.UAX31", "3.all", "3.string", "3.boolean", "3.integer", "3.float"):
        key = "24.2:" + name
        insert(key, edition="Cor.1" if name == "1" else "2024")
        rules[key].scope = "required"
    return rules


def check_isolation_wait(spec, expected, step):
    """Require a unique blocked step, completion and a checked final state."""
    schedules = [re.findall(r'"(\w+)"', line) for line in spec.splitlines()
                 if line.startswith("permutation ")]
    matching = [s for s in schedules if step in s]
    if len(matching) != 1 or matching[0].count(step) != 1:
        raise ValueError("missing or ambiguous isolation schedule: " + step)
    schedule = matching[0]
    prefix = " ".join(schedule) + "\n"
    runs = [s for s in expected.split("starting permutation: ")[1:] if s.startswith(prefix)]
    if len(runs) != 1:
        raise ValueError("missing isolation transcript: " + step)
    lines = runs[0].splitlines()
    final = schedule[-1]
    statements = re.findall(rf'^step "{final}" \{{ (.*) \}}$', spec, re.M)
    blocked = [i for i, line in enumerate(lines)
               if line.startswith(f"step {step}: ") and line.endswith(" <waiting ...>")]
    finished = [i for i, line in enumerate(lines) if line == f"step {step}: <... completed>"]
    if (len(statements) != 1 or "ASSERT " not in statements[0] or
            len(blocked) != 1 or len(finished) != 1 or blocked[0] >= finished[0] or
            f"step {final}: {statements[0]}" not in lines[finished[0]+1:] or
            any(line.startswith(("ERROR:", "FATAL:")) for line in lines)):
        raise ValueError("unchecked isolation outcome: " + step)


def check_witnesses(tests):
    for case in tests.split():
        name, block = case.split("/")
        if not all(re.fullmatch(r"[a-z0-9_]+", v) for v in (name, block)):
            raise ValueError(case)
        if name == "tap":
            if not (ROOT / f"test/t/{block}.pl").is_file():
                raise ValueError(case)
            continue
        sql_path = ROOT / f"test/sql/{name}.sql"
        spec = ROOT / f"test/specs/{name}.spec.in"
        if spec.is_file() and not sql_path.is_file():
            expected = ROOT / f"test/expected/{name}.out"
            check_isolation_wait(spec.read_text(), expected.read_text(), block)
            continue
        sql = sql_path.read_text()
        start = list(re.finditer(rf"^DO \${block}\$(?!\w)", sql, re.M))
        stop = list(re.finditer(rf"^END \${block}\$;$", sql, re.M))
        if (len(start) != 1 or len(stop) != 1 or
                not re.search(r"^SET plpgsql\.check_asserts = on;$", sql[:start[0].start()], re.M) or
                not re.search(r"^[ \t]*ASSERT ", sql[start[0].end():stop[0].start()], re.M)):
            raise ValueError(f"missing or unchecked SQL witness {case}")


def prose(rules):
    """Replace every text review unit with explicit, section-local decisions."""
    leaves = {key[:-5]: rules.pop(key) for key in list(rules) if key.endswith(":TEXT")}
    counts = Counter()
    for group in ("session", "values", "query"):
        with (DATA / f"prose-{group}.csv").open() as stream:
            data = csv.reader(stream)
            if next(data) != ["key", "scope", "tests", "reason", "verdict", "basis"]:
                raise ValueError("invalid prose header for " + group)
            for key, scope, tests, reason, verdict, basis in data:
                section = key.partition(":")[0]
                if section not in leaves:
                    raise ValueError("unknown prose section: " + key)
                counts[section] += 1
                if key != f"{section}:D{counts[section]}" or key in rules:
                    raise ValueError("non-consecutive prose rule: " + key)
                if scope not in ("required", "excluded", "reference", "review") or not reason.strip():
                    raise ValueError("invalid prose scope: " + key)
                if scope in ("reference", "excluded") and tests:
                    raise ValueError("tests on inactive prose rule: " + key)
                if (verdict not in ("", "pass", "partial", "fail")
                        or (verdict and scope != "required") or bool(verdict) != bool(basis.strip())
                        or (verdict == "pass" and not tests)):
                    raise ValueError("invalid prose decision: " + key)
                check_witnesses(tests)
                parent = leaves[section]
                rules[key] = Rule(key, edition=parent.edition, section_choices=parent.section_choices,
                                  scope=scope, reason=reason, tests=tests, verdict=verdict, basis=basis)
    if set(counts) != set(leaves):
        raise ValueError(f"missing prose review: {sorted(set(leaves) - set(counts))}")


def evidence(rules):
    prose(rules)
    seen = {k for k in rules if ":D" in k}
    for filename in ("evidence", "catalog", "query", "types", "expressions", "concepts"):
        with (DATA / (filename + ".csv")).open() as src:
            rows = csv.reader(src)
            if next(rows) != ["rules", "scope", "tests", "reason"]:
                raise ValueError(filename)
            records = list(rows)
        for keys, scope, tests, reason in records:
            if scope not in ("required", "excluded", "review") or not keys.split() or not reason.strip():
                raise ValueError(keys)
            if scope == "excluded" and tests:
                raise ValueError("excluded rule with evidence")
            check_witnesses(tests)
            for key in keys.split():
                rule = rules[key]
                if key.endswith(":TEXT") or key in seen or rule.feature or (rule.scope == "required" and scope != "required"):
                    raise ValueError(f"invalid classification {key}")
                seen.add(key)
                rule.scope, rule.tests, rule.reason = scope, tests, reason


    for name in ("decisions", "types-decisions", "expressions-decisions", "catalog-decisions",
                 "scalar-decisions", "decimal-decisions", "literal-decisions",
                 "numeric-syntax-decisions", "descriptor-decisions", "simple-decisions",
                 "open-decisions", "truth-decisions", "identifier-decisions", "delimiter-decisions",
                 "quoted-decisions", "pattern-decisions", "binding-decisions", "order-decisions",
                 "context-decisions", "site-decisions", "arithmetic-decisions",
                 "string-functions-decisions", "working-decisions",
                 "graph-resolution-decisions", "value-identity-decisions",
                 "predicate-decisions", "status-decisions"):
        with (DATA / (name + ".csv")).open() as src:
            rows = csv.reader(src)
            if next(rows) != ["rules", "verdict", "basis"]:
                raise ValueError("decisions header")
            decisions = list(rows)
        for keys, verdict, basis in decisions:
            if not keys.split() or verdict not in ("pass", "fail", "partial") or not basis.strip():
                raise ValueError(keys)
            for key in keys.split():
                r = rules[key]
                if (r.verdict or r.scope != "required" or
                        (verdict == "pass" and not r.tests and key not in UNICODE)):
                    raise ValueError("invalid review for " + key)
                r.verdict, r.basis = verdict, basis


UNICODE = {"24.2:2." + suffix for suffix in ("version", "UAX31", "UAX15", "UTS10")}

# SQL witnesses alone cannot establish UAX 15 normalization or the XID predicates.
NORMALIZATION = {"4.16.3.1:P2"}
XID = {"21.3:BNF712", "21.3:BNF713", "21.3:SR1", "21.3:SR2"}


def fingerprint():
    # Match the inputs copied into Containerfile and the mounted PGXS tree.
    digest = hashlib.sha256()
    files = [ROOT / f for f in ("Makefile.pgxs", "pg_gql.control", "tools/test-container.sh",
                               "tools/gen-unicode-xid.py", "tools/build-private-icu.sh",
                               "test/conformance/unicode.sh")]
    for folder, suffixes in (("src", (".h", ".c")), ("sql", (".sql",)),
                             ("test", (".c", ".sql", ".out", ".in", ".pl")),
                             ("test/unicode", (".py",))):
        files.extend(p for p in (ROOT / folder).rglob("*") if p.suffix in suffixes)
    for p in sorted(files):
        digest.update(p.relative_to(ROOT).as_posix().encode() + b"\0")
        digest.update(hashlib.sha256(p.read_bytes()).digest())
    return digest.hexdigest()


def review_fingerprint():
    digest = hashlib.sha256()
    for path in [Path(__file__), *sorted(DATA.glob("*.csv"))]:
        digest.update(path.name.encode() + b"\0")
        digest.update(hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()


def check_log(text, major):
    versions = re.findall(r"^PostgreSQL (\d+)\.\d+.*$", text, re.M)
    if versions != [str(major)] or re.search(r"^(?:not ok|Bail out!)", text, re.M):
        raise ValueError(f"invalid PG{major} test log")
    summaries = re.findall(r"^# All (\d+) tests passed\.$", text, re.M)
    if len(summaries) != 2 or re.findall(r"^Result: (.*)$", text, re.M) != ["PASS"]:
        raise ValueError("incomplete regression, isolation or TAP results")
    # Bind each numbered result to its own suite. An isolation result
    # cannot substitute for a missing regression with the same name.
    sections = re.split(r"^# All \d+ tests passed\.$", text, flags=re.M)
    makefile = (ROOT / "Makefile.pgxs").read_text().replace("\\\n", " ")
    cases = set()
    for suite, count, section in zip(("REGRESS", "ISOLATION"), summaries, sections):
        names = re.search(r"^" + suite + r" = (.*)$", makefile, re.M)[1].split()
        results = re.findall(r"^ok +(\d+) +- ([a-z_0-9]+) +\d+ ms[ \t]*$", section, re.M)
        if (len(names) != int(count) or len(names) != len(set(names)) or
                results != [(str(i), name) for i, name in enumerate(names, 1)]):
            raise ValueError(f"incomplete or inconsistent {suite} run")
        cases.update(names)
    if re.search(r"^ok +\d+ +- ", sections[-1], re.M):
        raise ValueError("unexpected results outside a suite")
    tap = re.findall(r"^test/t/([a-z0-9_]+)\.pl +\.+ ok\s*$", text, re.M)
    totals = re.findall(r"^Files=(\d+), Tests=([1-9]\d*),", text, re.M)
    # Count top-level assertions only. Pin the total independently of the
    # candidate log, including the plans in 007_enclosing and 008_agents.
    if (totals != [(str(len(tap)), "426")] or
            sorted(tap) != sorted(p.stem for p in (ROOT / "test/t").glob("*.pl"))):
        raise ValueError("missing or skipped TAP suites")
    return cases | {"tap/" + name for name in tap}


def check_unicode(text, major, stamp, *, server_only=False, bookworm_icu=False):
    if bookworm_icu and server_only:
        raise ValueError("the Bookworm ICU build requires the full Unicode suite")
    ucd, cldr, norm, ident, case, digits, adjacent, ties, differences, equivalent = {
        18: ("16.0", 46, 19965, 275446, 2981, 760, 204518, 25199, 20876, 59895),
        19: ("17.0", 48, 20034, 280248, 3037, 770, 206267, 25432, 21109, 60102),
    }[major]
    lines = text.splitlines()
    expected = [
        f"Inputs SHA-256: {stamp}",
        f"Unicode {ucd} normalization: {norm} corpus rows; {norm * 20} comparisons per path",
        f"Unicode {ucd} identity: {ident} assigned scalars outside Part 1, all four forms",
        f"Unicode {ucd} full case mapping: {case} points, {case * 2} comparisons per path",
        f"Unicode {ucd} decimal digits: {digits} code points in four numeric positions",
        f"Unicode {ucd} XID: 2224126 lexer cases",
    ]
    if server_only:
        expected.append("Server Unicode suite complete")
    else:
        host = "15.0" if bookworm_icu else ucd
        icu = {18: "76.1", 19: "78.3"}[major]
        expected += [
            f"Server Unicode {ucd}, host ICU Unicode {host}, "
            f"extension ICU/Unicode/UCA/CLDR {icu}/{ucd}/{ucd}/{cldr}.0",
            "UCS_BASIC vs ICU host: passed",
            f"CLDR {cldr} root: {adjacent} adjacent comparisons at tertiary strength",
            f"CLDR {cldr} identical: {adjacent} adjacent comparisons, {ties} tertiary ties, {differences} NFD differences",
            f"UCA {ucd} canonical equivalence: {equivalent} comparisons",
            "Unicode suite complete",
        ]
    markers = ("Inputs SHA-256:", "Unicode ", "Server Unicode ", "UCS_BASIC ", "CLDR ", "UCA ")
    if (re.findall(r"^PostgreSQL (\d+)\.\d+.*$", text, re.M) != [str(major)] or
            [line for line in lines if line.startswith(markers)] != expected or
            lines[-1] != expected[-1]):
        raise ValueError(f"incomplete or mismatched PG{major} Unicode suite")


def run(major, image, output, container, ucd=None, *, server_only=False, icu_source=None):
    before = fingerprint()
    log = output / f"pg{major}.log"
    volumes = ["src", "sql", "test", "LICENSES", "Makefile.pgxs", "pg_gql.control",
               "LICENSE", "NOTICE", "tools/test-container.sh"]
    if ucd:
        volumes += ["tools/gen-unicode-xid.py", "tools/iso_coverage.py", "tools/build-private-icu.sh"]
    mounts = [arg for n in volumes for arg in ("-v", f"{ROOT}/{n}:/in/{n}:ro")]
    if ucd:
        mounts += ["-v", f"{ucd.resolve(strict=True)}:/ucd:ro"]
    if icu_source:
        mounts += ["-v", f"{icu_source.resolve(strict=True)}:/icu.tar.gz:ro"]
    with log.open("wb") as f:
        subprocess.run([container, "run", "--rm", "--network", "none",
                        "--cpus", "4", "--memory", "4g", "--user", "root",
                        "--entrypoint", "sh", *mounts, image, "-ec", """
            pg_config --version
            cd "$(mktemp -d)"
            cp -R /in/. .
            if test "$2" = bookworm; then
                grep -qx VERSION_CODENAME=bookworm /etc/os-release
                export PGGQL_ICU_PREFIX=/opt/pggql/icu
                sh tools/build-private-icu.sh /icu.tar.gz "$PGGQL_ICU_PREFIX"
            fi
            make -s -f Makefile.pgxs clean
            make -s -j4 -f Makefile.pgxs
            make -s -f Makefile.pgxs install
            if test "$2" = bookworm; then
                module=$(pg_config --pkglibdir)/pg_gql.so
                cmp "$PGGQL_ICU_PREFIX/LICENSE" "$(pg_config --docdir)/extension/ICU-LICENSE.txt"
                readelf -d "$module" > dependencies.txt
                if grep 'NEEDED.*libicu' dependencies.txt; then exit 1; fi
                nm -D "$module" > dynamic.txt
                if grep -E ' (u_|ucol_|unorm2_|ulocdata_).*_[0-9]+$' dynamic.txt; then exit 1; fi
                sha256sum "$module" > module.sha256
                cat module.sha256
            fi
            chown -R postgres:postgres .
            if test "$2" = bookworm; then
                runuser -u postgres -- sh tools/test-container.sh psql -XqAt -v ON_ERROR_STOP=1 \
                    -c 'CREATE EXTENSION pg_gql' -f test/unicode/packaged.sql
            fi
            runuser -u postgres -- sh tools/test-container.sh
            if test -d /ucd; then
                echo "Unicode tests"
                runuser -u postgres -- sh test/conformance/unicode.sh /ucd "$1"
            fi
            if test "$2" = bookworm; then sha256sum --status -c module.sha256; fi
        """, "pggql-conformance", "--server-only" if server_only else "",
                        "bookworm" if icu_source else "shared"],
                       stdout=f, stderr=subprocess.STDOUT, check=True)
    if fingerprint() != before:
        raise ValueError("inputs changed while running tests")
    sql, marker, unicode_text = log.read_text().partition("\nUnicode tests\n")
    if bool(marker) != bool(ucd):
        raise ValueError("unexpected or missing Unicode suite")
    if ucd:
        check_unicode(unicode_text, major, before, server_only=server_only, bookworm_icu=bool(icu_source))
    return check_log(sql, major)


# Necessary checks for the two introductory obligations of 24.2. The
# standard gives no exhaustive list of data-model dependencies. The
# model subset is a review aid, never a sufficient condition for a pass.
MODEL_ROOTS = {"4.2", "4.3", "4.4", "4.12", "4.13", "4.14", "4.15",
               "4.16", "4.17", "5.3", "18.8", "18.9"}


def prerequisites(rules):
    for r in rules.values():
        section = r.key.partition(":")[0]
        if r.scope not in ("required", "review") or section == "24.2":
            continue
        if ".".join(section.split(".")[:2]) in MODEL_ROOTS:
            yield "24.2:model", r
        yield "24.2:semantics", r


def site_candidates(catalog):
    """§4.8.1. The unary test uses the full grammar, before feature selection.

    An explicit declaration can still override the default. Evidence about
    operator execution is separate from this structural prerequisite.
    """
    by_number = {key.split(":BNF")[1]: rule for key, rule in catalog.items() if ":BNF" in key}
    with (DATA / "site-arities.csv").open() as f:
        rows = list(csv.DictReader(f))
    if [row["production"] for row in rows] != list(map(str, range(1, len(by_number) + 1))):
        raise ValueError("incomplete or unordered site inventory")
    for row in rows:
        rule = by_number[row["production"]]
        counts = row["arities"]
        if counts not in {"0", "1", "2", "0 1", "0 2", "1 2", "0 1 2", "opaque"}:
            raise ValueError("invalid site arities for " + rule.key)
        condition = "opaque" if counts == "opaque" else "unary" if counts == "1" else "other"
        yield rule.key, rule.scope, counts, condition


SITE_FIELDS = ("source", "part", "path", "kind", "slots", "applies", "next_check")
SITE_INPUT = ("ir", "it")
SITE_OUTPUT = ("or", "ot", "result")
SITE_REVIEW = ("key", "scope", "arities", "structure", *SITE_INPUT, *SITE_OUTPUT,
               "input_review", "output_review", "related", "next_check", "probes", "runtime",
               "inherited_inputs", "inherited_outputs", "inheritance_runtime")


def site_overrides(catalog, rows=None):
    """Validate clause references. check_sites.py also verifies paths against the licensed XML."""
    if rows is None:
        with (DATA / "site-overrides.csv").open() as f:
            reader = csv.DictReader(f)
            if reader.fieldnames != list(SITE_FIELDS):
                raise ValueError("invalid site override header")
            rows = list(reader)
    sections = {key.split(":BNF")[1]: key.partition(":")[0]
                for key, rule in catalog.items() if ":BNF" in key and rule.scope == "required"}
    seen = set()
    for row in rows:
        if set(row) != set(SITE_FIELDS) or not all(v and v == v.strip() for v in row.values()):
            raise ValueError("incomplete site override")
        source, part, path, kind, slots, _, _ = (row[k] for k in SITE_FIELDS)
        route = path.split("/")
        if (source not in catalog or catalog[source].scope != "required" or ":SR" not in source
                or any(n not in sections for n in route)
                or sections[route[0]] != source.partition(":")[0]):
            raise ValueError(f"invalid site source or path {source} {path}")
        if (source, part, path) in seen:
            raise ValueError(f"duplicate site override {source} {part} {path}")
        seen.add((source, part, path))
        if kind in ("set", "case", "require"):
            names = slots.split()
            if not any(slots == " ".join(s for s in group if s in names)
                       for group in (SITE_INPUT, SITE_OUTPUT)):
                raise ValueError(f"invalid site slots {source} {slots}")
        elif kind not in ("rewrite", "derive") or slots != "-":
            raise ValueError(f"invalid site operation {source} {kind}")
    if not seen:
        raise ValueError("empty site override ledger")
    return rows


def site_probes(catalog, declarations, rows=None):
    """Bind individual declarations to C assertions reached by paired SQL witnesses."""
    header = ["source", "part", "path", "block"]
    if rows is None:
        with (DATA / "site-probes.csv").open() as f:
            reader = csv.DictReader(f)
            if reader.fieldnames != header:
                raise ValueError("invalid site probe header")
            rows = list(reader)
    if not rows:
        raise ValueError("empty site probes")
    known = {(row["source"], row["part"], row["path"]): row for row in declarations
             if row["kind"] in ("case", "set")}
    check = site_assertion(catalog)
    seen = set()
    for row in rows:
        if set(row) != set(header) or not all(row.values()):
            raise ValueError("incomplete site probe")
        key = tuple(row[k] for k in header)
        source, part, path, block = key
        if key in seen or key[:3] not in known:
            raise ValueError(f"unknown or duplicate site probe {key}")
        seen.add(key)
        case = check(block, [source])
        yield path.split("/")[-1], f"{source}/{part}@{path}={case}", catalog[source].observed


def site_assertion(catalog):
    """A runtime link needs a registered C assertion in its source SQL block."""
    suites = {name: (ROOT / f"test/sql/{name}.sql").read_text()
              for name in ("query_binding_tables", "query_minimum")}
    code = (ROOT / "test/types.c").read_text()

    def check(block, sources):
        # Leave the original suite implicit so every assertion has
        # one spelling and the duplicate check remains unambiguous.
        suite = "query_binding_tables"
        if "/" in block:
            suite, _, block = block.partition("/")
            if suite != "query_minimum" or not re.fullmatch(r"[a-z][a-z0-9_]*", block):
                raise ValueError(f"invalid site probe block {block}")
        sql = suites[suite]
        case = f"{suite}/{block}"
        for source in sources:
            if case not in catalog[source].tests.split():
                raise ValueError(f"site probe absent from source rule {source} {block}")
        check_witnesses(case)
        prefix, body = sql.split(f"DO ${block}$", 1)
        body = body.split(f"END ${block}$;", 1)[0]
        registration = (f"CREATE FUNCTION pg_temp.check_{block}() RETURNS boolean\n"
                        f"AS '$libdir/pg_gql', 'pg_gql_test_{block}' LANGUAGE C;")
        signature = f"\npg_gql_test_{block}(PG_FUNCTION_ARGS"
        defined = any(signature + suffix in code for suffix in (")\n{", " pg_attribute_unused())\n{"))
        if (registration not in prefix or f"\n    ASSERT pg_temp.check_{block}();" not in body or
                f"\nPG_FUNCTION_INFO_V1(pg_gql_test_{block});" not in code or not defined):
            raise ValueError(f"missing C site assertion {block}")
        return case

    return check


def explicit_sites(declarations):
    explicit = {}
    for row in declarations:
        if row["kind"] in ("set", "case"):
            direction = "input" if row["slots"].split()[0] in SITE_INPUT else "output"
            # An input override may be specific to the enclosing use.
            # A terminal page (127/126) differs from a simple page
            # (110/126). A declaration on the symbol itself covers both.
            route = row["path"].split("/")
            owner = route[-2] if direction == "input" and len(route) > 1 else None
            explicit.setdefault((owner, route[-1], direction), set()).add(row["source"])
    return explicit


def site_routes(grammar, required, declarations, defaults):
    """Group direct references by their production pair, never by text.

    A required pair need not itself be a required alternative. Preserve its
    multiplicity in the grammar, but do not infer reachability or a verdict.
    """
    numbers = {d.attrib["name"]: str(i) for i, d in enumerate(grammar, 1)}
    if len(numbers) != len(grammar):
        raise ValueError("duplicate grammar production")
    pairs = Counter()
    for i, definition in enumerate(grammar, 1):
        for ref in definition.find("rhs").iter("BNF"):
            child = numbers.get(ref.attrib["name"])
            if not child:
                raise ValueError("invalid immediate grammar reference")
            pairs[str(i), child] += 1
    for row in declarations:
        path = row["path"].split("/")
        if any(edge not in pairs for edge in zip(path, path[1:])):
            raise ValueError("invalid declaration route " + row["path"])
    overrides = explicit_sites(declarations)
    samples = {}
    for _, direction, link, hit in defaults:
        path, block = link.split("=")
        outer, inner = path.split("/")
        if (outer, inner) not in pairs:
            raise ValueError("invalid direct inheritance route " + path)
        samples[outer, inner, direction] = (block, hit)
    for (outer, inner), count in pairs.items():
        if outer not in required or inner not in required:
            continue
        for direction in ("input", "output"):
            if direction == "output" and required[outer] != "unary":
                continue
            target = inner if direction == "input" else outer
            sources = overrides.get((None, target, direction), set()) | overrides.get((outer, target, direction), set())
            block, hit = samples.get((outer, inner, direction), ("", False))
            if sources and block:
                raise ValueError("conflicting declaration and inheritance probe")
            status = "override" if sources else "sampled" if hit else "unverified" if block else "review"
            yield outer, inner, direction, count, status, " ".join(sorted(sources)), block


def site_position_counts(routes):
    """Count written XML references separately from grouped directions.

    A block for a pair cannot identify which of several grammar positions
    it exercised. Keep all such positions separate from single references,
    even for overrides. Neither count measures runtime repetitions.
    """
    counts = {"input": Counter(), "output": Counter()}
    for _, _, direction, references, status, _, _ in routes:
        counts[direction][status if references == 1 else "repeated"] += references
    return counts


def report_site_routes(catalog, xml, output):
    import runpy
    import xml.etree.ElementTree as ET

    indexer = runpy.run_path(str(DATA / "index.py"))
    source = xml.read_bytes()
    tree = ET.fromstring(source)
    indexer["check_arities"](tree)
    grammar = indexer["corrected_grammar"](tree)
    required = {key.split(":BNF")[1]: shape for key, level, _, shape in site_candidates(catalog)
                if level == "required"}
    declarations = site_overrides(catalog)
    rows = list(site_routes(grammar, required, declarations, site_defaults(catalog, declarations)))
    with output.open("w", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(("outer", "inner", "direction", "references", "status", "sources", "block"))
        writer.writerows(rows)
    return {"site_routes_sha256": hashlib.sha256(output.read_bytes()).hexdigest(),
            "site_xml_sha256": hashlib.sha256(source).hexdigest(),
            "site_route_counts": Counter(row[4] for row in rows),
            "site_position_counts": site_position_counts(rows)}


def site_defaults(catalog, declarations, rows=None):
    """§4.8.1 uses the child for input defaults and the parent for outputs.

    Only a manually reviewed edge may be sampled. A missing override alone
    gives no evidence. The XML audit independently checks direct containment.
    """
    header = ["outer", "inner", "direction", "absent", "block", "review"]
    if rows is None:
        with (DATA / "site-defaults.csv").open() as f:
            reader = csv.DictReader(f)
            if reader.fieldnames != header:
                raise ValueError("invalid site default header")
            rows = list(reader)
    required = {key.split(":BNF")[1]: shape for key, level, _, shape in site_candidates(catalog)
                if level == "required"}
    explicit = explicit_sites(declarations)
    seen = set()
    check = site_assertion(catalog)
    for row in rows:
        if set(row) != set(header) or not all(v and v == v.strip() for v in row.values()):
            raise ValueError("incomplete site default")
        parent, child, direction, absent, block, _ = (row[k] for k in header)
        edge = parent, child, direction
        if (parent not in required or child not in required or direction not in ("input", "output")
                or edge in seen):
            raise ValueError(f"invalid or duplicate site default {edge}")
        seen.add(edge)
        if direction == "input":
            if absent != "-":
                raise ValueError("an input probe cannot specify outgoing sites")
            target, clauses = child, (3, 4)
        else:
            if required[parent] != "unary":
                raise ValueError(f"output default needs a unary parent {parent}")
            # A present empty type counts as a declared result. Record
            # each missing outgoing descriptor separately (§4.8.1 D5–10).
            missing = set() if absent == "-" else set(absent.split())
            if missing and absent != " ".join(slot for slot in SITE_OUTPUT if slot in missing):
                raise ValueError(f"invalid absent sites {absent}")
            target = parent
            clauses = [n + (slot in missing) for n, slot in zip((5, 7, 9), SITE_OUTPUT)]
        if (None, target, direction) in explicit or (parent, target, direction) in explicit:
            raise ValueError(f"explicit declaration blocks default {edge}")
        sources = [f"4.8.1:D{n}" for n in clauses]
        if not all(catalog[k].scope == "required" for k in sources):
            raise ValueError("default rule outside required scope")
        case = check(block, sources)
        yield target, direction, f"{parent}/{child}={case}", all(catalog[k].observed for k in sources)
    if not seen:
        raise ValueError("empty site defaults")


def site_review(catalog):
    """Per required production, keep conditional declarations separate by source and route."""
    by_target = {}
    declarations = site_overrides(catalog)
    probes = {}
    for number, probe, observed in site_probes(catalog, declarations):
        probes.setdefault(number, []).append((probe, observed))
    for row in declarations:
        by_target.setdefault(row["path"].split("/")[-1], []).append(row)
    defaults = {}
    for number, direction, link, hit in site_defaults(catalog, declarations):
        defaults.setdefault(number, []).append((direction, link, hit))
    for key, scope, counts, shape in site_candidates(catalog):
        if scope != "required":
            continue
        fields = {s: [] for s in (*SITE_INPUT, *SITE_OUTPUT)}
        related, checks = [], []
        for row in by_target.get(key.split(":BNF")[1], []):
            ref = "{kind}:{source}/{part}@{path}".format(**row)
            if row["kind"] in ("set", "case"):
                for name in row["slots"].split():
                    fields[name].append(ref)
            else:
                related.append(ref)
            checks.append(row["next_check"])
        incoming = "mapped-paths" if any(fields[s] for s in SITE_INPUT) else "review-input"
        if any(fields[s] for s in SITE_OUTPUT):
            outgoing = "mapped-paths"
        elif shape == "opaque":
            outgoing = "unknown-arity"
            checks.append("Resolve the external production before judging inheritance")
        elif shape == "unary":
            outgoing = "review-unary"
            checks.append("Trace a child and rule out explicit outputs before inheriting")
        else:
            outgoing = "non-unary"
            checks.append("Determine which outputs exist independently of unary inheritance")
        if not related and incoming == "review-input" and outgoing != "mapped-paths":
            checks.append("Identify the execution context and any explicit inputs")
        recorded = probes.get(key.split(":BNF")[1], [])
        inherited = defaults.get(key.split(":BNF")[1], [])
        yield dict(key=key, scope=scope, arities=counts, structure=shape,
                   inherited_inputs=" ".join(v for d, v, _ in inherited if d == "input"),
                   inherited_outputs=" ".join(v for d, v, _ in inherited if d == "output"),
                   inheritance_runtime=("sampled" if inherited and all(x[2] for x in inherited)
                                        else "unverified"),
                   **{name: " ".join(refs) for name, refs in fields.items()},
                   input_review=incoming, output_review=outgoing, related=" ".join(related),
                   next_check=" | ".join(dict.fromkeys(checks)),
                   probes=" ".join(name for name, _ in recorded),
                   runtime="sampled" if recorded and all(hit for _, hit in recorded) else "unverified")


def evaluate(rules, passed, unicode_ok, *, server_unicode_ok=False):
    missing_unicode = set() if unicode_ok else UNICODE.copy()
    if not (unicode_ok or server_unicode_ok):
        missing_unicode.update(XID | NORMALIZATION)
    for r in rules.values():
        r.result = "unverified"
        r.observed = False
        if r.scope in ("excluded", "relaxed", "restriction", "reference"):
            r.result = r.scope
        elif (passed is not None and (r.tests or r.key in UNICODE)
              and r.key not in missing_unicode):
            if not all((case if case.startswith("tap/") else case.split("/")[0]) in passed for case in r.tests.split()):
                raise ValueError("evidence not run on both servers: " + r.key)
            r.observed = True
            r.result = "pass" if r.verdict == "pass" else "witnessed"
        if r.verdict in ("fail", "partial"):
            r.result = r.verdict
    # The two minimum-profile selections are conditional on the whole
    # selected branch. A stale review cannot override a lost prerequisite.
    for key, sections, names in (
        ("24.2:1", ("12.1", "12.4", "12.5", "17.1", "17.2", "17.3", "17.6"), ()),
        ("24.2:3.all", (), ("24.2:3.string", "24.2:3.boolean", "24.2:3.integer", "24.2:3.float")),
    ):
        if key not in rules or rules[key].result != "pass":
            continue
        deps = [r for r in rules.values() if r.scope == "required" and r.key.partition(":")[0] in sections]
        if (set(sections) != {r.key.partition(":")[0] for r in deps}
                or any(r.result != "pass" for r in deps)
                or any(k not in rules or rules[k].result != "pass" for k in names)):
            rules[key].result = "partial"
    dependencies = {}
    for key, child in prerequisites(rules):
        if key in rules:
            dependencies.setdefault(key, Counter())[child.result] += 1
    for key in ("24.2:model", "24.2:semantics"):
        if key in rules and rules[key].result == "pass" and set(dependencies.get(key, ())) != {"pass"}:
            rules[key].result = "partial"
    scope = Counter(r.scope for r in rules.values())
    result = Counter(r.result for r in rules.values())
    required = scope["required"]
    pending = scope["review"]
    confirmed = result["pass"]
    observed = sum(r.observed and r.scope == "required" for r in rules.values())
    return dict(scope=scope, result=result, required=required, pending=pending, prerequisites=dependencies,
                observed_required=observed, observed_percent=round(100 * observed / required, 4),
                classified_pass_percent=round(100 * confirmed / required, 4),
                confirmed=confirmed, progress_percent=round(100 * confirmed / (required + pending), 4),
                conformance_percent=(None if pending or passed is None or any(
                    r.scope == "required" and r.result not in ("pass", "fail") for r in rules.values()
                ) else round(100 * confirmed / required, 4)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--site-xml", type=Path, help="local 2024 BNF XML for the §4.8.1 route review")
    parser.add_argument("--container", default="container")
    parser.add_argument("--bases", nargs=2, metavar=("PG18", "PG19"))
    parser.add_argument("--jobs", type=int, choices=(1, 2), default=2,
                        help="maximum simultaneous PostgreSQL suites (default: 2)")
    parser.add_argument("--unicode-data", nargs=2, type=Path, metavar=("PG18", "PG19"))
    parser.add_argument("--unicode-server-only", action="store_true",
                        help="run server normalization and XID without claiming synchronized collation")
    parser.add_argument("--bookworm-icu", nargs=2, type=Path, metavar=("ICU76", "ICU78"),
                        help="build the Bookworm extension from pinned ICU source archives")
    parser.add_argument("--require-complete", action="store_true",
                        help="fail if any required rule or applicability review is open")
    args = parser.parse_args()
    if args.unicode_server_only and not args.unicode_data:
        parser.error("use --unicode-server-only with --unicode-data")
    if args.unicode_data and not args.bases:
        parser.error("use --unicode-data with --bases")
    if args.bookworm_icu and (not args.unicode_data or args.unicode_server_only):
        parser.error("--bookworm-icu requires the full --unicode-data suite")
    args.output.mkdir(exist_ok=True, parents=True)
    for name in ("rules.csv", "sections.csv", "prerequisites.csv", "sites.csv", "site-review.csv", "site-routes.csv", "result.json"):
        (args.output / name).unlink(missing_ok=True)
    stamp = fingerprint()
    review = review_fingerprint()
    archives = args.bookworm_icu or []
    archive_hashes = [hashlib.sha256(p.read_bytes()).hexdigest() for p in archives]
    catalog = index()
    evidence(catalog)
    passed = None
    if args.bases:
        with ThreadPoolExecutor(args.jobs) as pool:
            jobs = [pool.submit(run, major, image, args.output, args.container,
                                args.unicode_data[major - 18] if args.unicode_data else None,
                                server_only=args.unicode_server_only,
                                icu_source=archives[major - 18] if archives else None)
                    for major, image in enumerate(args.bases, 18)]
            passed = set.intersection(*(job.result() for job in jobs))
        if fingerprint() != stamp:
            sys.exit("inputs changed across PostgreSQL versions")
    if review_fingerprint() != review:
        sys.exit("review inputs changed during collection")
    server_unicode = bool(args.unicode_data)
    synchronized = server_unicode and not args.unicode_server_only
    summary = evaluate(catalog, passed, synchronized, server_unicode_ok=server_unicode)
    summary.update(inputs=stamp, review_sha256=review, bases=args.bases,
                   unicode=synchronized, server_unicode=server_unicode)
    if archives:
        if archive_hashes != [hashlib.sha256(p.read_bytes()).hexdigest() for p in archives]:
            sys.exit("ICU sources changed during collection")
        summary["bookworm_icu_sha256"] = dict(zip(("pg18", "pg19"), archive_hashes))
    if args.bases:
        summary["log_sha256"] = {
            path.name: hashlib.sha256(path.read_bytes()).hexdigest()
            for path in (args.output / "pg18.log", args.output / "pg19.log")
        }
    with (args.output / "rules.csv").open("w", newline="") as f:
        table = csv.DictWriter(f, list(Rule.__annotations__))
        table.writeheader()
        table.writerows(asdict(r) for r in catalog.values())
    with (args.output / "sections.csv").open("w", newline="") as f:
        fields = ("required", "review", "excluded", "relaxed", "restriction", "reference",
                  "unverified", "partial", "witnessed", "pass", "fail")
        table = csv.writer(f)
        table.writerow(("section", *fields))
        for section in sorted({k.split(":")[0] for k in catalog}, key=lambda x: list(map(int, x.split(".")))):
            group = [r for r in catalog.values() if r.key.startswith(section + ":")]
            counts = Counter(r.scope for r in group)
            counts.update(r.result for r in group if r.scope in ("required", "review"))
            table.writerow((section, *(counts[field] for field in fields)))
    with (args.output / "prerequisites.csv").open("w", newline="") as f:
        table = csv.writer(f)
        table.writerow(("claim", "key", "result"))
        for key, child in prerequisites(catalog):
            table.writerow((key, child.key, child.result))
    with (args.output / "sites.csv").open("w", newline="") as f:
        table = csv.writer(f)
        table.writerow(("key", "scope", "arities", "structure"))
        table.writerows(site_candidates(catalog))
    with (args.output / "site-review.csv").open("w", newline="") as f:
        table = csv.DictWriter(f, fieldnames=SITE_REVIEW)
        table.writeheader()
        table.writerows(site_review(catalog))
    for name in ("rules", "prerequisites", "sites", "site-review"):
        summary[name.replace("-", "_") + "_sha256"] = hashlib.sha256((args.output / (name + ".csv")).read_bytes()).hexdigest()
    if args.site_xml:
        summary.update(report_site_routes(catalog, args.site_xml, args.output / "site-routes.csv"))
    output = json.dumps(summary, indent=2, sort_keys=True)
    (args.output / "result.json").write_text(output + "\n")
    print(output)
    if args.require_complete and (summary["pending"] or summary["confirmed"] != summary["required"]):
        sys.exit("minimum profile incomplete")


if __name__ == "__main__":
    main()
