# SPDX-License-Identifier: MIT

ARG PG_IMAGE=docker.io/library/postgres:18.7-bookworm
FROM ${PG_IMAGE} AS test-base

RUN (test "${PG_MAJOR}" = 18 || test "${PG_MAJOR}" = 19) \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
        build-essential \
        libicu-dev \
        libipc-run-perl \
        "postgresql-server-dev-${PG_MAJOR}" \
    && apt-get clean

FROM test-base

WORKDIR /workspace
COPY Makefile.pgxs pg_gql.control LICENSE NOTICE ./
COPY LICENSES/ LICENSES/
COPY src/ src/
COPY sql/ sql/
COPY test/ test/
COPY formal/type_checks/ formal/type_checks/
COPY tools/test-container.sh tools/bench-expand-fixture.sql tools/bench-expand.sql tools/bench-rls.sql tools/

RUN make -f Makefile.pgxs \
    && make -f Makefile.pgxs install \
    && chown -R postgres:postgres /workspace

USER postgres
ENTRYPOINT []
CMD ["sh", "tools/test-container.sh"]
