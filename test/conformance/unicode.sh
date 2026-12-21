#!/bin/sh
# SPDX-License-Identifier: MIT
# Run in a freshly built PGXS tree as the unprivileged server user.
set -eu
ucd=${1:?provide the UCD and CLDR directory}
export PYTHONDONTWRITEBYTECODE=1
pg_config --version
python3 -c 'from tools.iso_coverage import fingerprint; print("Inputs SHA-256:", fingerprint())'
python3 tools/gen-unicode-xid.py --check < "$ucd/DerivedCoreProperties.txt"
python3 test/unicode/normalization.py --all-xid "$ucd" sh tools/test-container.sh psql -XqAt -v ON_ERROR_STOP=1
python3 test/unicode/collation.py "$ucd" sh tools/test-container.sh psql -XqAt -v ON_ERROR_STOP=1
echo "Unicode suite complete"
