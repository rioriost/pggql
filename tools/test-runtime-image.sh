#!/bin/sh
# SPDX-License-Identifier: MIT

set -eu

container=${CONTAINER:-docker}
if [ "$#" -lt 1 ] || [ -z "$1" ]; then
    printf 'Usage: %s <runtime-image-tag>\n' "$0" >&2
    exit 1
fi

image=$1
shift

"$container" run --rm -i -e POSTGRES_PASSWORD=postgres "$@" "$image" sh -ceu '
    docker-entrypoint.sh postgres -c listen_addresses="" >/tmp/pg-runtime-smoke.log 2>&1 &
    pid=$!
    trap "kill $pid 2>/dev/null || true; wait $pid 2>/dev/null || true" EXIT

    ready=0
    for _ in $(seq 1 120); do
        if grep -q "PostgreSQL init process complete; ready for start up\." /tmp/pg-runtime-smoke.log 2>/dev/null &&
            pg_isready -q -U postgres &&
            psql -U postgres -d postgres -X -qAt -c "SELECT gql.version()" >/dev/null 2>&1; then
            ready=1
            break
        fi
        sleep 0.5
    done

    if [ "$ready" -ne 1 ]; then
        cat /tmp/pg-runtime-smoke.log >&2
        exit 1
    fi

    out=$(psql -U postgres -d postgres -X -v ON_ERROR_STOP=1 -qAt <<-\EOSQL
        SELECT gql.execute_ddl($$CREATE PROPERTY GRAPH smoke_graph ANY$$);
        SELECT * FROM gql.execute(
            '\''smoke_graph'\'',
            $$INSERT (a:Person {name: '\''Alice'\''})-[:KNOWS]->(b:Person {name: '\''Bob'\''})
              RETURN CAST(a.name AS STRING) AS a, CAST(b.name AS STRING) AS b$$
        ) AS t(a text, b text);
        SELECT * FROM gql.request(
            $$USE smoke_graph
              MATCH (p:Person)-[:KNOWS]->(q:Person)
              RETURN CAST(p.name AS STRING) AS p, CAST(q.name AS STRING) AS q$$
        ) AS t(p text, q text);
EOSQL
    )
    expected=$(printf "\nAlice|Bob\nAlice|Bob")
    if [ "$out" != "$expected" ]; then
        printf "Unexpected runtime smoke output:\n%s\n" "$out" >&2
        exit 1
    fi
    psql -U postgres -d postgres -X -v ON_ERROR_STOP=1 -qAt
    printf "Runtime image smoke check passed (PG %s, pg_gql %s)\n" \
        "$(psql -U postgres -d postgres -X -qAt -c "SHOW server_version;")" \
        "$(psql -U postgres -d postgres -X -qAt -c "SELECT gql.version();")"
' < "$(dirname "$0")/../test/unicode/packaged.sql"
