#!/bin/sh
# SPDX-License-Identifier: MIT
#
# Build a Debian binary package (postgresql-<major>-pggql_<version>_<arch>.deb)
# inside a PostgreSQL 18 or 19 container image.
#
# Usage:
#   CONTAINER=docker sh tools/build-deb-package.sh [18|19] [version] [output-dir]

set -eu

CONTAINER="${CONTAINER:-docker}"
PG_MAJOR="${1:-18}"
RAW_VERSION="${2:-1.0.0}"
OUT_DIR="${3:-.}"

DEB_VERSION=$(printf '%s' "$RAW_VERSION" | sed 's/^pggql-//; s/^v//; s/-rc/~rc/; s/-alpha/~alpha/; s/-beta/~beta/')

case "$PG_MAJOR" in
    18)
        PG_IMAGE="${PG_IMAGE:-docker.io/library/postgres:18.7-bookworm}"
        ;;
    19)
        PG_IMAGE="${PG_IMAGE:-docker.io/library/postgres:19.0-bookworm}"
        ;;
    *)
        echo "Unsupported PostgreSQL major version: $PG_MAJOR (expected 18 or 19)" >&2
        exit 1
        ;;
esac

mkdir -p "$OUT_DIR"
ABS_OUT_DIR=$(cd "$OUT_DIR" && pwd)

"$CONTAINER" build \
    --target builder \
    --build-arg "PG_IMAGE=${PG_IMAGE}" \
    -f Dockerfile \
    -t "pggql-deb-builder:pg${PG_MAJOR}" .

"$CONTAINER" run --rm \
    -v "${ABS_OUT_DIR}:/out" \
    -e "PG_MAJOR=${PG_MAJOR}" \
    -e "DEB_VERSION=${DEB_VERSION}" \
    "pggql-deb-builder:pg${PG_MAJOR}" \
    sh -ceu '
        ARCH=$(dpkg --print-architecture)
        PKG_NAME="postgresql-${PG_MAJOR}-pggql"
        STAGE="/tmp/${PKG_NAME}_${DEB_VERSION}-1_${ARCH}"
        rm -rf "$STAGE"
        mkdir -p "$STAGE/DEBIAN"
        cp -a /install/usr "$STAGE/"

        cat > "$STAGE/DEBIAN/control" <<EOF
Package: ${PKG_NAME}
Version: ${DEB_VERSION}-1
Section: database
Priority: optional
Architecture: ${ARCH}
Depends: postgresql-${PG_MAJOR}, libc6, libicu72 | libicu76
Maintainer: rioriost <https://github.com/rioriost/pggql>
Homepage: https://github.com/rioriost/pggql
Description: Native ISO/IEC 39075:2024 (GQL) Graph Database Engine for PostgreSQL ${PG_MAJOR}
 pggql (pg_gql) embeds a dedicated ISO/IEC 39075:2024 + Cor. 1:2026 (GQL)
 property graph storage and query execution engine directly inside PostgreSQL.
EOF

        dpkg-deb --build --root-owner-group "$STAGE" "/out/${PKG_NAME}_${DEB_VERSION}-1_${ARCH}.deb"
        ls -lh "/out/${PKG_NAME}_${DEB_VERSION}-1_${ARCH}.deb"
    '
