#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Check the actual PGXN payload, independently of the caller's working tree."""

import json
from pathlib import PurePosixPath
import re
import sys
from zipfile import ZipFile


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def check(archive, version):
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
        for sql in ("0.1.0--1.0.0", "1.0.0", f"1.0.0--{version}"):
            name = f"sql/pg_gql--{sql}.sql"
            read(name)
            require(name in pgxs, f"Missing PGXS installation rule for {name}")
        print(f"Validated {len(names)} archive entries for pggql {version}")


if __name__ == "__main__":
    check(*sys.argv[1:])
