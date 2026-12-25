#!/bin/sh
# SPDX-License-Identifier: MIT
# Test the shipped package on the server image without build dependencies.
set -eu
image=${1:?PostgreSQL runtime image}
package=${2:?Debian package}
version=${3:?expected extension version}
dir=$(cd "$(dirname "$package")" && pwd)
file=$(basename "$package")
probes=$(cd "$(dirname "$0")/../test/unicode" && pwd)
"${CONTAINER:-docker}" run --rm --network none -i \
    -v "$probes:/probes:ro" \
    -v "$dir:/packages:ro" -e "DEB_FILE=$file" -e "EXPECTED_VERSION=$version" \
    "$image" sh -ceu '
        dpkg-deb -f "/packages/$DEB_FILE" Package Version Architecture Depends
        dpkg -i "/packages/$DEB_FILE"
        cd /tmp
        initdb=$(command -v initdb)
        pg_ctl=$(command -v pg_ctl)
        runuser -u postgres -- "$initdb" -D /tmp/check-db -A trust --no-locale -E UTF8 >/dev/null
        runuser -u postgres -- "$pg_ctl" -D /tmp/check-db -o "-h \"\" -k /tmp" -l /tmp/check-db/start.log -w start
        result=$(psql -h /tmp -U postgres -X -qAt -v ON_ERROR_STOP=1)
        runuser -u postgres -- "$pg_ctl" -D /tmp/check-db -m fast -w stop
        echo "Catalog and library versions: $result"
        test "$result" = "$EXPECTED_VERSION|$EXPECTED_VERSION"
    ' <<'SQL'
CREATE EXTENSION pg_gql;
\i /probes/packaged.sql
SELECT extversion,gql.version() FROM pg_extension WHERE extname='pg_gql';
SQL
