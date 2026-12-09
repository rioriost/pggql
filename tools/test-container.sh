#!/bin/sh
# SPDX-License-Identifier: MIT

set -eu

if [ "${1:-}" = --mounted-worktree ]; then
    jobs=$2
    shift 2
    worktree=$(mktemp -d /tmp/pggql-worktree.XXXXXXXX)
    cd "$worktree"
    cp -R /pggql-input/src /pggql-input/sql /pggql-input/test /pggql-input/LICENSES .
    cp /pggql-input/meta/Makefile.pgxs /pggql-input/meta/pg_gql.control \
        /pggql-input/meta/LICENSE /pggql-input/meta/NOTICE .
    make -s -f Makefile.pgxs clean
    make -s -j "$jobs" -f Makefile.pgxs
    make -s -f Makefile.pgxs install
    chown -R postgres:postgres .
    exec runuser -u postgres -- sh /pggql-input/meta/test-container.sh "$@"
fi

test_root=$(mktemp -d /tmp/pggql-test.XXXXXX)

cleanup()
{
    status=$?
    trap - 0 1 2 15
    if [ -f "$test_root/data/postmaster.pid" ]; then
        if ! pg_ctl -D "$test_root/data" -m fast -w stop; then
            status=1
        fi
    fi
    if [ "$status" -ne 0 ]; then
        if [ -f "$test_root/server.log" ]; then
            cat "$test_root/server.log" >&2
        fi
        for diff in regression.diffs output_iso/regression.diffs; do
            if [ -f "$diff" ]; then
                cat "$diff" >&2
            fi
        done
        for log in tmp_check/log/*.log; do
            if [ -f "$log" ]; then
                tail -n 80 "$log" >&2
            fi
        done
    fi
    exit "$status"
}

trap cleanup 0
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15

mkdir "$test_root/socket"
listen_addresses=
auth_host=reject
profile_options=
if [ "${PG_TEST_LOOPBACK:-0}" = 1 ]; then
    listen_addresses=127.0.0.1
    auth_host=trust
    export PG_TEST_SERVER_LOG="$test_root/server.log"
    if [ "${PG_TEST_TX_PROFILE:-0}" = 1 ]; then
        profile_options='-c shared_preload_libraries=pg_stat_statements -c pg_stat_statements.track=all -c track_wal_io_timing=on'
    fi
fi
initdb -D "$test_root/data" --no-locale --encoding=UTF8 \
    --auth-local=trust --auth-host="$auth_host" > "$test_root/initdb.log" 2>&1 || {
    cat "$test_root/initdb.log" >&2
    exit 1
}

export PGHOST="$test_root/socket"
export PGPORT=5432
export PGUSER=postgres
export PGDATABASE=postgres

pg_ctl -D "$test_root/data" -l "$test_root/server.log" \
    -o "-c listen_addresses='$listen_addresses' -c unix_socket_directories='$PGHOST' -c fsync=on $profile_options" \
    -w start
if [ "$#" -gt 0 ]; then
    "$@"
else
    make -f Makefile.pgxs installcheck
fi
