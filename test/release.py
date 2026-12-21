#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Offline checks for source/version selection and release artifacts."""
import csv
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile
import unittest
from zipfile import ZipFile


images = runpy.run_path("tools/resolve-pg-images.py")
distribution = runpy.run_path("tools/check-distribution.py")
check = distribution["check"]
version = json.loads(Path("META.json").read_text())["version"]


class Distribution(unittest.TestCase):
    def test_fortify_flags(self):
        # Model PGXS merging the server's options after the project sets PG_CFLAGS.
        # Release checks also run before PostgreSQL headers have been installed.
        with tempfile.TemporaryDirectory() as work:
            pgxs = Path(work) / "pgxs.mk"
            pgxs.write_text(
                "override CFLAGS := $(SERVER_CFLAGS) $(PG_CFLAGS)\n"
                "override CPPFLAGS := $(PG_CPPFLAGS) $(SERVER_CPPFLAGS)\n"
                "show-flags:\n\t@echo '$(CFLAGS) $(CPPFLAGS)'\n")
            for setting, expected in (
                ("SERVER_CPPFLAGS=", ["-D_FORTIFY_SOURCE=2"]),
                ("SERVER_CPPFLAGS=-D_FORTIFY_SOURCE=3", ["-D_FORTIFY_SOURCE=3"]),
                ("SERVER_CFLAGS=-D_FORTIFY_SOURCE=1", ["-D_FORTIFY_SOURCE=1"]),
                ("PG_CPPFLAGS=-U_FORTIFY_SOURCE", ["-U_FORTIFY_SOURCE"]),
                ("PG_CFLAGS=-D_FORTIFY_SOURCE=0", ["-D_FORTIFY_SOURCE=0"]),
                ("HARDEN_CFLAGS=-Werror", []),
            ):
                with self.subTest(setting=setting):
                    cmd = ["make", "-s", "-f", "Makefile.pgxs", "PG_CONFIG=true",
                           f"PGXS={pgxs}", setting, "show-flags"]
                    # Keep callers' MAKEFLAGS and build options out of the fixture.
                    env = {"PATH": os.environ.get("PATH", os.defpath)}
                    flags = subprocess.check_output(cmd, text=True, env=env).split()
                    self.assertEqual([f for f in flags if "_FORTIFY_SOURCE" in f], expected)

    def test_citation_dates(self):
        verify = distribution["check_citation"]
        pending = f'version: "{version}"\n'
        published = pending + 'date-released: "2024-02-29"\n'
        dated = f"## [{version}] - 2024-02-29\n"
        verify(pending, "## [Unreleased]", version, False)
        verify(published, dated, version, True)
        for citation, changes, release in (
            (pending, "## [Unreleased]", True),
            (pending, dated, False),
            (published, "## [Unreleased]", False),
            (published.replace(version, "0.0.0"), dated, False),
            (published + pending, dated, True),
            (published, dated.replace("29", "28"), True),
            (published.replace("29", "30"), dated.replace("29", "30"), True),
        ):
            with self.subTest(citation=citation, changes=changes, release=release):
                with self.assertRaises(SystemExit):
                    verify(citation, changes, version, release)

    def test_benchmark_build_identity(self):
        report = runpy.run_path("tools/report-benchmarks.py")
        check_images = report["check_images"]
        directory = report["RUN"]
        images_used = {}
        read = directory / "patterns-18.csv"
        check_images(read, "patterns", "18", read.read_text().splitlines(), images_used)
        tx = directory / "transactions-18.csv"
        headers = [s for s in tx.read_text().splitlines() if s.startswith("# case=")]
        check_images(tx, "transactions", "18", headers, images_used)
        other = headers[0].replace(images_used["pg18"], "sha256:" + "0" * 64)
        for bad in (headers[1:], [headers[1]] + headers[1:], [other] + headers[1:]):
            with self.assertRaises(ValueError):
                check_images(tx, "transactions", "18", bad, images_used)

    def test_registry_profiles(self):
        directory = Path("docs/benchmarks/2026-12-19")
        profiles = directory / "registry"
        table = (profiles / "README.md").read_text().splitlines()
        for pg in (18, 19):
            raw = (directory / f"transactions-{pg}.csv").read_text().splitlines()
            base, = (s for s in raw if s.startswith("# case=pggql/write/8 "))
            version, = {s for s in raw if s.startswith("# PostgreSQL ")}
            for mode, option in (("initial", ""), ("auto", " auto_ids=on"), ("refresh", " analyze_ids=on")):
                name = f"rc{pg}-{mode}"
                lines = (profiles / f"{name}.csv").read_text().splitlines()
                self.assertEqual([s for s in lines if s.startswith("# case=")], [base + " profile=on" + option])
                self.assertIn(version, lines)
                rows = [r for r in csv.reader(lines) if r]
                rate, = [r for r in rows if r[0] == "rate"]
                self.assertEqual(rate[1:8], ["pggql", "write", "8", "0", "9600", "0", "0"])
                self.assertEqual(sum(r[0] == "pg_analyze_ids_ms" for r in rows), int(mode == "refresh"))
                # Count logical accesses for the registry only. The node endpoint
                # check is also FOR KEY SHARE, but belongs to a different table.
                cpu = {r[1]: r[2] for r in rows if r[0] == "profile_linux"}
                fk = {}
                for kind in ("profile_sql_blocks", "profile_sql"):
                    self.assertTrue(any(r[0] == kind and r[1] == "nested" and
                                        "INSERT INTO tx_bench._ids" in r[-1] for r in rows))
                    fk[kind] = [r for r in rows if r[0] == kind and r[1] == "nested"
                                and '"tx_bench"."_ids"' in r[-1] and "FOR KEY SHARE" in r[-1]]
                if pg == 19 and not any(fk.values()):
                    # No separately observed registry FK statement in this capture.
                    metrics = "— | — | — | —"
                else:
                    for records in fk.values():
                        calls = sum(int(r[2]) for r in records)
                        self.assertEqual(calls, 19200, name)
                    blocks = sum(int(r[3]) + int(r[4]) for r in fk["profile_sql_blocks"])
                    times = sum(float(r[3]) for r in fk["profile_sql"])
                    metrics = f"{calls:,} | {blocks:,} | {blocks/calls:.3f} | {times/calls:.4f}"
                self.assertIn(f"| [{name}]({name}.csv) | {metrics} | "
                              f"{cpu['nr_throttled']} / {cpu['nr_periods']} |", table)

    def test_registry_controls(self):
        # Diagnostic flags must never silently change a mixed or cross-engine run.
        base = ["python3", "tools/bench-transactions.py", "pg", "age", "neo", "2", "2g"]
        for args in (["--auto-ids"], ["--auto-ids", "--engines", "pggql", "--workloads", "mixed"],
                     ["--auto-ids", "--analyze-ids", "--engines", "pggql", "--workloads", "write"]):
            with self.subTest(args=args):
                result = subprocess.run(base + args, capture_output=True, text=True,
                                        env=dict(os.environ, CONTAINER="unused-in-argument-checks"))
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertIn("--auto-ids", result.stderr)

    def test_benchmark_metadata(self):
        report = runpy.run_path("tools/report-benchmarks.py")

        def validate(directory):
            used = {}
            self.assertEqual(len(report["read_rows"](directory, used)), 22)
            self.assertEqual(len(report["transaction_rows"](directory, used)), 6)

        # Only the original December 17 shortest-path files omit image information.
        validate(report["RUN"].parent / "2026-12-17")
        with tempfile.TemporaryDirectory() as work:
            directory = Path(work)
            for source in report["RUN"].glob("*.csv"):
                shutil.copyfile(source, directory / source.name)
            validate(directory)
            for name, good, bad in (
                ("patterns-18", "width=16", "width=19"),
                ("snb-others", "SF0.1", "SF0.3"),
                ("snb-19", "parameters=8", "parameters=2"),
                ("lsqb-19", "join mode: default", "join mode: hash-preferred"),
                ("analytics-18", "edge indexes: off", "edge indexes: covering"),
                ("analytics-19", "scale=0.1", "scale=1.0"),
                ("analytics-19", " sha256=", " sha256=0"),
                ("snb-18", "# pggql: PostgreSQL", "# pggql: PostgreSQL 19.0 / pg_gql 1.0.1\n# pggql: PostgreSQL"),
                ("lsqb-others", "q1 expected count=8773828", "q1 expected count=0"),
                ("analytics-19", "forum_replies expected rows=20", "forum_replies expected rows=19"),
                ("transactions-others", "Neo4j 5.26.33\n", ""),
                ("transactions-18", "shared_buffers=128MB", "shared_buffers=256MB"),
                ("transactions-others", "age 1.8.0 / JDBC", "age 1.8.8 / JDBC"),
                ("transactions-18", "transaction_isolation=read committed", "transaction_isolation=serializable"),
                ("transactions-19", "samples=1200", "samples=1200 profile=on"),
                ("transactions-18", "samples=1200", "samples=1200 auto_ids=on"),
                ("transactions-19", "rate,pggql,write,1,", "rate,pggql,write,4,"),
                ("shortest-18", "chain_any,1,", "chain_any,2,"),
            ):
                with self.subTest(name=name, bad=bad):
                    path = directory / (name + ".csv")
                    original = path.read_text()
                    self.assertIn(good, original)
                    path.write_text(original.replace(good, bad, 1))
                    try:
                        with self.assertRaises(ValueError):
                            validate(directory)
                    finally:
                        path.write_text(original)

    def test_tags(self):
        detect = images["detect_pggql_version"]
        for prefix in ("v", "pggql-", "refs/tags/pggql-"):
            self.assertEqual(detect(prefix + version), version)
        with self.assertRaises(ValueError):
            detect("pggql-broken")
        with self.assertRaises(ValueError):
            images["resolve_latest_pg_tag"](18, override_tag="19.0-bookworm")

    def test_prereleases_do_not_replace_stable_tags(self):
        tags = images["compute_docker_tags"]
        for major, default in (("18", True), ("19", False)):
            args = (major, major + ".0", default)
            stable = tags("test", "1.0.1", *args)
            self.assertEqual("test:latest" in stable, default)
            self.assertIn("test:pg" + major, stable)
            for suffix in ("alpha1", "beta2", "rc3"):
                pre = tags("test", "1.0.1-" + suffix, *args)
                self.assertTrue(pre and all(suffix in t for t in pre))

    def test_archive(self):
        files = ["META.json", "CITATION.cff", "CHANGELOG.md",
                 "pg_gql.control", "Trunk.toml", "src/pg_gql.c", "Makefile.pgxs",
                 "README.md", "Makefile", "LICENSE", "NOTICE", "src/query/types.c",
                 "src/query/unicode_xid_17.h", "test/types.c", "formal/type_checks/probe.c"]
        files.extend(str(p) for p in Path("sql").glob("pg_gql--*.sql"))
        with tempfile.TemporaryDirectory() as work:
            artifact = Path(work) / "source.zip"
            previous_migration = "sql/pg_gql--0.1.0--1.0.0.sql"
            for mutation in ("clean", "missing", "missing_ancestor", "uninstalled",
                             "old", "citation", "restricted"):
                with ZipFile(artifact, "w") as z:
                    prefix = f"pggql-{version}/"
                    for name in files:
                        if mutation == "missing" and name.endswith(f"--{version}.sql"):
                            continue
                        if mutation == "missing_ancestor" and name == previous_migration:
                            continue
                        data = Path(name).read_bytes()
                        if mutation == "uninstalled" and name == "Makefile.pgxs":
                            data = data.replace(previous_migration.encode(), b"")
                        if mutation == "old" and name == "pg_gql.control":
                            data = data.replace(version.encode(), b"0.0.1")
                        if mutation == "citation" and name == "CITATION.cff":
                            data = data.replace(version.encode(), b"0.0.1")
                        z.writestr(prefix + name, data)
                    if mutation == "restricted":
                        z.writestr(prefix + "docs/iso39075/test.xml", "")
                if mutation == "clean":
                    check(artifact, version)
                else:
                    with self.assertRaises(SystemExit):
                        check(artifact, version)


if __name__ == "__main__":
    unittest.main()
