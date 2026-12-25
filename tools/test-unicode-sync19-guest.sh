#!/bin/sh
# SPDX-License-Identifier: MIT

set -eu
if [ "$(dpkg --print-architecture)" != arm64 ] ||
   ! pg_config --version | grep -Eq '^PostgreSQL 19\.' ||
   ! grep -qx 'VERSION_CODENAME=bookworm' /etc/os-release; then
    echo "Expected an arm64 PostgreSQL 19 Bookworm test-base image" >&2
    exit 1
fi
cd "$(mktemp -d)"
root=$PWD
chmod 755 "$root"
mkdir tools
dpkg-deb -x /archives/bison.deb tools
dpkg-deb -x /archives/flex.deb tools
dpkg-deb -x /archives/m4.deb tools
export PATH="$root/tools/usr/bin:$PATH"
export BISON_PKGDATADIR="$root/tools/usr/share/bison"
export M4="$root/tools/usr/bin/m4"

tar -xzf /archives/icu.tar.gz
tar -xjf /archives/postgresql.tar.bz2
mkdir icu-build
cd icu-build
../icu/source/configure --prefix="$root/icu-install" --disable-tests --disable-samples
make -s -j4
make -s install
export LD_LIBRARY_PATH="$root/icu-install/lib"
export ICU_CFLAGS="-I$root/icu-install/include"
export ICU_LIBS="-L$root/icu-install/lib -licui18n -licuuc -licudata"
export LDFLAGS="-Wl,-rpath,$root/icu-install/lib"
cd "$root/postgresql-19.0"
./configure --prefix="$root/pg" --with-icu --without-readline --without-zlib
make -s -j4
make -s install
export PATH="$root/pg/bin:$PATH"
ldd "$root/pg/bin/postgres" | grep libicu

mkdir "$root/product"
cd "$root/product"
cp -R /in/src /in/sql /in/test /in/LICENSES .
mkdir tools
cp /in/Makefile.pgxs /in/pg_gql.control /in/LICENSE /in/NOTICE .
cp /in/tools/test-container.sh /in/tools/gen-unicode-xid.py /in/tools/iso_coverage.py /in/tools/build-private-icu.sh tools/
make -s -f Makefile.pgxs clean
make -s -j4 -f Makefile.pgxs
make -s -f Makefile.pgxs install
chown -R postgres:postgres "$root/product"
printf '\nUNICODE_SYNC_SUITE\n'
runuser -u postgres -- sh test/conformance/unicode.sh /ucd
