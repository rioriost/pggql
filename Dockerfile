# SPDX-License-Identifier: MIT

ARG PG_IMAGE=docker.io/library/postgres:18.7-bookworm

FROM ${PG_IMAGE} AS builder

RUN (test "${PG_MAJOR}" = 18 || test "${PG_MAJOR}" = 19) \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
        build-essential \
        libicu-dev \
        "postgresql-server-dev-${PG_MAJOR}" \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /build
COPY Makefile.pgxs pg_gql.control LICENSE NOTICE ./
COPY LICENSES/ LICENSES/
COPY src/ src/
COPY sql/ sql/
COPY test/record.c test/types.c test/
COPY tools/docker-entrypoint-initdb.sh tools/docker-entrypoint-initdb.sh

RUN make -f Makefile.pgxs \
    && make -f Makefile.pgxs install DESTDIR=/install \
    && install -Dm644 LICENSE /install/usr/local/share/doc/pggql/LICENSE \
    && install -Dm644 NOTICE /install/usr/local/share/doc/pggql/NOTICE \
    && install -d /install/usr/local/share/doc/pggql/LICENSES \
    && cp -R LICENSES/. /install/usr/local/share/doc/pggql/LICENSES/ \
    && install -Dm755 tools/docker-entrypoint-initdb.sh \
        /install/docker-entrypoint-initdb.d/10-pggql.sh

FROM ${PG_IMAGE} AS runtime

ARG PGGQL_VERSION=1.0.2-alpha1
ARG VCS_REF=unknown

LABEL org.opencontainers.image.title="pggql" \
      org.opencontainers.image.description="Native ISO/IEC 39075:2024 (GQL) Graph Database Engine for PostgreSQL" \
      org.opencontainers.image.source="https://github.com/rioriost/pggql" \
      org.opencontainers.image.url="https://github.com/rioriost/pggql" \
      org.opencontainers.image.version="${PGGQL_VERSION}" \
      org.opencontainers.image.revision="${VCS_REF}" \
      org.opencontainers.image.licenses="MIT"

COPY --from=builder /install/ /
