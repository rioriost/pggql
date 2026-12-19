#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Offline checks for source/version selection and release artifacts."""
import json
from pathlib import Path
import runpy
import tempfile
import unittest
from zipfile import ZipFile


images = runpy.run_path("tools/resolve-pg-images.py")
check = runpy.run_path("tools/check-distribution.py")["check"]
version = json.loads(Path("META.json").read_text())["version"]


class Distribution(unittest.TestCase):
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
        files = ["META.json", "pg_gql.control", "Trunk.toml", "src/pg_gql.c", "Makefile.pgxs",
                 "README.md", "Makefile", "LICENSE", "NOTICE", "src/query/types.c",
                 "src/query/unicode_xid_17.h", "test/types.c", "formal/type_checks/probe.c"]
        files.extend(str(p) for p in Path("sql").glob("pg_gql--*.sql"))
        with tempfile.TemporaryDirectory() as work:
            artifact = Path(work) / "source.zip"
            for mutation in ("clean", "missing", "old", "restricted"):
                with ZipFile(artifact, "w") as z:
                    prefix = f"pggql-{version}/"
                    for name in files:
                        if mutation == "missing" and name.endswith(f"--{version}.sql"):
                            continue
                        data = Path(name).read_bytes()
                        if mutation == "old" and name == "pg_gql.control":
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
