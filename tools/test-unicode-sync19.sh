#!/bin/sh
# SPDX-License-Identifier: MIT

set -eu
root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd -P)
cd "$root"
image=${TEST_BASE_IMAGE:?set TEST_BASE_IMAGE to a PostgreSQL 19 Bookworm test-base image}
ucd=${1:?provide the Unicode 17.0 and CLDR 48 data directory}
if [ "$#" -ne 1 ]; then
    echo "usage: TEST_BASE_IMAGE=... sh tools/test-unicode-sync19.sh DATA_DIR" >&2
    exit 2
fi
ucd=$(CDPATH= cd -- "$ucd" && pwd -P)
python3 -B - "$ucd" <<'PY'
import hashlib
from pathlib import Path
import sys

sys.path.insert(0, "test/unicode")
from collation import CLDR_FILE, CLDR_PROFILES
from normalization import PROFILES, read_ucd

data = Path(sys.argv[1])
normalization = (data / "NormalizationTest.txt").read_bytes()
profile = PROFILES.get(hashlib.sha256(normalization).hexdigest())
if not profile or profile[0] != "17.0":
    raise SystemExit("expected the pinned Unicode 17.0 normalization corpus")
for name, digest in zip(("UnicodeData.txt", "DerivedCoreProperties.txt", "SpecialCasing.txt"), profile[1:]):
    read_ucd(data, name, digest)
if CLDR_PROFILES.get(hashlib.sha256((data / CLDR_FILE).read_bytes()).hexdigest()) != ("48", "17.0"):
    raise SystemExit("expected the pinned CLDR 48 collation corpus")
PY
container=${CONTAINER:-container}
work=$(mktemp -d "${TMPDIR:-/tmp}/pggql-sync19.XXXXXXXX")
cleanup() {
    status=$?
    trap - 0
    rm -rf "$work"
    exit "$status"
}
trap cleanup 0
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

download() {
    url=$1
    name=$2
    hash=$3
    curl -fsSL "$url" -o "$work/$name"
    actual=$(python3 -B -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$work/$name")
    if [ "$actual" != "$hash" ]; then
        echo "Unexpected SHA-256 for $name: $actual" >&2
        exit 1
    fi
}
download https://ftp.postgresql.org/pub/source/v19.0/postgresql-19.0.tar.bz2 postgresql.tar.bz2 a89fd70efbad6a08c7dbed8d4872e3af30170d9e5ca9dc7906523be95b4e692d
download https://deb.debian.org/debian/pool/main/i/icu/icu_78.3.orig.tar.gz icu.tar.gz 3a2e7a47604ba702f345878308e6fefeca612ee895cf4a5f222e7955fabfe0c0
download 'https://deb.debian.org/debian/pool/main/b/bison/bison_3.8.2+dfsg-1+b1_arm64.deb' bison.deb 00301cacacd98f2bece7cfc1d2eaf133596bfba4c5fd89d6bf5f8c3d51d62755
download https://deb.debian.org/debian/pool/main/f/flex/flex_2.6.4-8.2_arm64.deb flex.deb e457c7052b77de6526b417387d676b63e1b51d4be36be255cf868b2a3c8f23ed
download https://deb.debian.org/debian/pool/main/m/m4/m4_1.4.19-3_arm64.deb m4.deb 54238d48d2b7b90c9146d156cfa0d80254c4892730c5b57fce8dee0747127228

stamp=$(python3 -B -c 'from tools.iso_coverage import fingerprint; print(fingerprint())')
if ! "$container" run --rm --network none --cpus 4 --memory 5g --user root --entrypoint sh \
    -v "$root:/in:ro" -v "$work:/archives:ro" -v "$ucd:/ucd:ro" \
    "$image" /in/tools/test-unicode-sync19-guest.sh > "$work/run.log" 2>&1; then
    cat "$work/run.log" >&2
    exit 1
fi
cat "$work/run.log"
python3 -B - "$work/run.log" "$stamp" <<'PY'
from pathlib import Path
import sys
from tools.iso_coverage import check_unicode, fingerprint

text = Path(sys.argv[1]).read_text()
prefix, marker, suite = text.partition("\nUNICODE_SYNC_SUITE\n")
if not marker or "\nUNICODE_SYNC_SUITE\n" in suite or fingerprint() != sys.argv[2]:
    raise SystemExit("missing suite marker or source inputs changed")
check_unicode(suite, 19, sys.argv[2])
print("PG19 synchronized Unicode evidence validated for", sys.argv[2])
PY
