#!/bin/sh
# SPDX-License-Identifier: MIT
# Package a single committed tree. Inspect the zip itself before publishing it.
set -eu

version=${1:-$(python3 -c 'import json; print(json.load(open("META.json"))["version"])')}
out=${2:-.}
# Refuse stale source, including pending extension files not known to git.
if ! git diff --quiet HEAD -- . || [ -n "$(git ls-files --others --exclude-standard -- src sql test formal)" ]; then
    echo "PGXN archives use HEAD. Commit pending changes or build in a clean checkout." >&2
    exit 1
fi
mkdir -p "$out"
tmp=$(mktemp "$out/.pgxn.XXXXXXXX")
trap 'rm -f "$tmp"' EXIT
git archive --format=zip --prefix="pggql-$version/" -o "$tmp" HEAD

python3 tools/check-distribution.py "$tmp" "$version"
mv -f "$tmp" "$out/pggql-$version.zip"
echo "Built PGXN archive: $out/pggql-$version.zip"
