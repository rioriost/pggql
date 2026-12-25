#!/bin/sh
# SPDX-License-Identifier: MIT
#
# Build private PIC archives for the Linux PGXS build. Supply the original
# Debian ICU source tarball and an unused absolute installation prefix.
# Example: sh tools/build-private-icu.sh /inputs/icu_76.1.orig.tar.gz /opt/pggql/icu
# Then export PGGQL_ICU_PREFIX=/opt/pggql/icu for make and make install.

set -eu

pg_version=$("${PG_CONFIG:-pg_config}" --version)
case "$pg_version" in
    "PostgreSQL 18."*)
        version=76.1
        sha=dfacb46bfe4747410472ce3e1144bf28a102feeaa4e3875bac9b4c6cf30f4f3e
        ;;
    "PostgreSQL 19."*)
        version=78.3
        sha=3a2e7a47604ba702f345878308e6fefeca612ee895cf4a5f222e7955fabfe0c0
        ;;
    *)
        echo "Unsupported PostgreSQL version: $pg_version" >&2
        exit 1
        ;;
esac

if [ "$#" -eq 1 ] && [ "$1" = --archive-name ]; then
    echo "icu_${version}.orig.tar.gz"
    exit 0
fi
if [ "$#" -ne 2 ]; then
    echo "Usage: $0 --archive-name | <icu-source.tar.gz> <absolute-prefix>" >&2
    exit 2
fi
prefix=$2
case "$prefix" in
    *[!a-zA-Z0-9_./+-]*) echo "Invalid ICU prefix: $prefix" >&2; exit 2 ;;
    /*) ;;
    *) echo "Expected an absolute ICU prefix" >&2; exit 2 ;;
esac
if [ -e "$prefix" ]; then
    echo "ICU prefix must be new: $prefix" >&2
    exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp -- "$1" "$work/icu.tar.gz"
cd "$work"
printf '%s  icu.tar.gz\n' "$sha" | sha256sum -c -
tar -xzf icu.tar.gz
mkdir build
cd build
export CFLAGS='-O2 -fPIC -ffunction-sections -fdata-sections'
export CXXFLAGS="$CFLAGS"
../icu/source/configure --prefix="$prefix" --disable-shared --enable-static \
    --with-data-packaging=static --disable-tests --disable-samples --disable-extras
make -s -j "${JOBS:-4}"
make -s install DESTDIR="$work/stage"

# Only publish the headers, archives and license used by the extension.
mkdir -p "$(dirname "$prefix")"
mkdir "$prefix"
cp -R "$work/stage$prefix/include" "$prefix/"
mkdir "$prefix/lib"
for library in libicui18n.a libicuuc.a libicudata.a; do
    cp "$work/stage$prefix/lib/$library" "$prefix/lib/"
done
cp ../icu/LICENSE "$prefix/LICENSE"
cd "$prefix"
sha256sum lib/*.a LICENSE
