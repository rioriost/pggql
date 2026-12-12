#!/bin/sh
# SPDX-License-Identifier: MIT

set -eu

if [ "${PGGQL_SKIP_INITDB:-0}" = "1" ]; then
    exit 0
fi

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "${POSTGRES_DB:-postgres}" <<-EOSQL
    CREATE EXTENSION IF NOT EXISTS pg_gql;
EOSQL
