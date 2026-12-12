#!/bin/sh
# SPDX-License-Identifier: MIT
#
# Build a PGXN-compliant distribution zip archive (pggql-<version>.zip).
# Validates META.json required fields and excludes development-only artifacts.

set -eu

VERSION="${1:-$(python3 -c 'import json; print(json.load(open("META.json"))["version"])')}"
OUT_DIR="${2:-.}"
ARCHIVE_PREFIX="pggql-${VERSION}"
OUT_ZIP="${OUT_DIR%/}/${ARCHIVE_PREFIX}.zip"

python3 - <<'PY'
import json
import pathlib
import sys

meta = json.loads(pathlib.Path("META.json").read_text(encoding="utf-8"))
required = ["name", "abstract", "version", "maintainer", "license", "provides", "meta-spec"]
missing = [k for k in required if k not in meta]
if missing:
    sys.exit(f"META.json missing required keys: {missing}")

provides = meta["provides"].get("pg_gql", {})
sql_file = provides.get("file", "")
if not sql_file or not pathlib.Path(sql_file).is_file():
    sys.exit(f"META.json provides.pg_gql.file does not exist: {sql_file}")

print(f"META.json validated: {meta['name']} {meta['version']} ({sql_file})")
PY

mkdir -p "$OUT_DIR"
git archive \
    --format=zip \
    --prefix="${ARCHIVE_PREFIX}/" \
    -o "$OUT_ZIP" \
    HEAD

echo "Built PGXN archive: $OUT_ZIP"
