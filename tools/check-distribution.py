#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Check the actual PGXN payload, independently of the caller's working tree."""

import argparse
from datetime import date
import json
from pathlib import PurePosixPath
import re
from zipfile import ZipFile


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def check_citation(citation, changelog, version, release):
    """Check the repository's top-level CFF fields against the changelog."""
    def field(key):
        values = re.findall(rf"^{key}[ \t]*:(.*)$", citation, re.MULTILINE)
        if not values:
            return None
        require(len(values) == 1, f"Duplicate CITATION.cff {key}")
        value = re.fullmatch(r"""(["']?)([\w.-]+)\1""", values[0].strip())
        require(value, f"Invalid CITATION.cff {key}")
        return value[2]

    require(field("version") == version, "CITATION.cff version mismatch")
    published = field("date-released")
    entries = re.findall(rf"^## \[{re.escape(version)}\](.*)$", changelog, re.MULTILINE)
    if not release and published is None and not entries:
        require("## [Unreleased]" in changelog.splitlines(), "Missing unreleased changelog")
        return
    require(published, "Set CITATION.cff date-released before tagging")
    try:
        require(date.fromisoformat(published).isoformat() == published, "Use YYYY-MM-DD")
    except ValueError:
        raise SystemExit("Invalid CITATION.cff release date") from None
    require(entries == [" - " + published], "CHANGELOG.md release version or date mismatch")


def check(archive, version, release=False):
    require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:-(?:alpha|beta|rc)[0-9]+)?", version),
            "Invalid distribution version")
    prefix = f"pggql-{version}/"
    with ZipFile(archive) as z:
        names = set(z.namelist())
        require(len(names) == len(z.infolist()) and z.testzip() is None, "Duplicate or corrupt entries")
        for name in names:
            path = PurePosixPath(name)
            require(name.startswith(prefix) and ".." not in path.parts and
                    path.suffix.lower() not in {".pdf", ".pem", ".key", ".so", ".o", ".bc", ".pyc"} and
                    "iso39075" not in path.parts and ".lake" not in path.parts and
                    not path.name.startswith((".env", "id_rsa")), f"Unexpected archive entry {name}")

        def read(name):
            require(prefix + name in names, f"Missing archive member {name}")
            return z.read(prefix + name).decode()

        meta = json.loads(read("META.json"))
        for key in ("abstract", "maintainer", "license", "provides", "meta-spec"):
            require(meta.get(key), f"Missing META.json key {key}")
        item = meta["provides"]["pg_gql"]
        require(meta["name"] == "pggql" and meta["version"] == item["version"] == version,
                "Tag, META.json and pg_gql versions must agree")
        check_citation(read("CITATION.cff"), read("CHANGELOG.md"), version, release)
        read(item["file"])
        read(item["docfile"])
        control = read("pg_gql.control")
        require(re.findall(r"(?m)^default_version\s*=\s*'([^']+)'", control) == [version],
                "pg_gql.control version mismatch")
        require(f'cstring_to_text("{version}")' in read("src/pg_gql.c"), "C library version mismatch")
        require(f'version = "{version}"' in read("Trunk.toml"), "Trunk version mismatch")
        pgxs = read("Makefile.pgxs")
        for name in ("Makefile", "LICENSE", "NOTICE", "src/query/types.c", "src/query/unicode_xid_17.h",
                     "test/types.c", "formal/type_checks/probe.c"):
            read(name)
        sql_versions = ["0.1.0--1.0.0", "1.0.0", "1.0.0--1.0.1"]
        if version != "1.0.1":
            sql_versions.append(f"1.0.1--{version}")
        installed = re.findall(r"(?m)^DATA[ \t]*=[ \t]*(.*)$", pgxs.replace("\\\n", " "))
        require(len(installed) == 1, "Missing or duplicate PGXS DATA list")
        for sql in sql_versions:
            name = f"sql/pg_gql--{sql}.sql"
            read(name)
            require(name in installed[0].split(), f"Missing PGXS installation rule for {name}")
        print(f"Validated {len(names)} archive entries for pggql {version}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive")
    parser.add_argument("version")
    parser.add_argument("--release", action="store_true", help="require dated release metadata")
    check(**vars(parser.parse_args()))
