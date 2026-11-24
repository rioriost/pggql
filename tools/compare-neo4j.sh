#!/bin/bash
# SPDX-License-Identifier: MIT

set -euo pipefail

work=$(mktemp -d)
export NEO4J_CONF="$work"
# The isolated VM does not resolve its own hostname through DNS.
printf '127.0.0.1 localhost %s\n' "$(hostname)" >"$work/hosts"
cat >"$work/neo4j.conf" <<CONF
server.directories.data=$work/data
server.directories.logs=$work/logs
server.directories.run=$work/run
server.default_listen_address=127.0.0.1
server.bolt.listen_address=127.0.0.1:7687
server.http.enabled=false
dbms.security.auth_enabled=false
dbms.usage_report.enabled=false
server.memory.heap.initial_size=256m
server.memory.heap.max_size=256m
server.memory.pagecache.size=128m
server.jvm.additional=-Djdk.net.hosts.file=$work/hosts
CONF
if [ -n "${NEO4J_BENCH_IMPORT:-}" ]; then
    printf 'server.directories.import=%s\n' "$NEO4J_BENCH_IMPORT" >>"$work/neo4j.conf"
fi

log="$work/console.log"
tini -s -g -- neo4j console </dev/null >"$log" 2>&1 &
server=$!
cleanup()
{
    status=$?
    trap - EXIT
    if kill -0 "$server" 2>/dev/null; then
        kill "$server"
        wait "$server" || true
    fi
    if [ "$status" -ne 0 ]; then
        cat "$log" >&2
        if [ -f "$work/logs/debug.log" ]; then
            tail -n 50 "$work/logs/debug.log" >&2
        fi
    fi
    exit "$status"
}
trap cleanup EXIT

deadline=$((SECONDS + 90))
until grep -Fq 'Started.' "$log"; do
    if ! kill -0 "$server" 2>/dev/null || [ "$SECONDS" -ge "$deadline" ]; then
        echo 'Neo4j did not become ready' >&2
        exit 1
    fi
    sleep 1
done

printf 'Neo4j %s\n' "$(neo4j --version)"
if [ "$#" -gt 0 ]; then
    JDK_JAVA_OPTIONS="-Djdk.net.hosts.file=$work/hosts" "$@"
    exit
fi

actual=$(JAVA_OPTS="-Djdk.net.hosts.file=$work/hosts" timeout 60 \
    cypher-shell --address bolt://127.0.0.1:7687 -d neo4j --non-interactive --format plain --fail-fast <<'CYPHER'
CREATE CONSTRAINT compare_vertex_key FOR (v:Vertex) REQUIRE v.k IS UNIQUE;
CREATE (a:Vertex {k: 1}), (b:Vertex {k: 2}), (c:Vertex {k: 3}),
       (d:Vertex {k: 4}), (:Vertex {k: 5}),
       (a)-[:LINK]->(b), (a)-[:LINK]->(b), (a)-[:LINK]->(c),
       (b)-[:LINK]->(d), (c)-[:LINK]->(d), (a)-[:DIRECT]->(d);

MATCH (a:Vertex {k: 1}), (d:Vertex {k: 4}), (e:Vertex {k: 5})
CALL (a, d) {
    MATCH p = ALL SHORTEST (a)-[:LINK]->{1,3}(d)
    RETURN collect(length(p)) AS ties
}
CALL (a, d) {
    MATCH p = ANY SHORTEST (a)-[:LINK]->{1,3}(d)
    RETURN collect(length(p)) AS one
}
CALL (a, d) {
    MATCH p = ALL SHORTEST (a)-[:LINK]->{1}(d)
    RETURN collect(length(p)) AS capped
}
CALL (a, d) {
    MATCH p = ALL SHORTEST (a)-[]->{1,3}(d)
    RETURN collect(length(p)) AS shortcut
}
CALL (a, d) {
    MATCH p = ALL SHORTEST (a)-[]->{2,3}(d)
    RETURN collect(length(p)) AS raised_min
}
CALL (a, e) {
    MATCH p = ALL SHORTEST (a)-[]->{1,3}(e)
    RETURN collect(length(p)) AS unreachable
}
CALL (a, d) {
    MATCH p = ALL SHORTEST (a)-[]->{1,3}(d)
    WHERE length(p) = 2
    RETURN collect(length(p)) AS post_filter
}
RETURN ties, one, capped, shortcut, raised_min, unreachable, post_filter;
CYPHER
)

expected='ties, one, capped, shortcut, raised_min, unreachable, post_filter
[2, 2, 2], [2], [], [1], [2, 2, 2], [], []'
if [ "$actual" != "$expected" ]; then
    printf 'Neo4j: expected\n%s\nGot\n%s\n' "$expected" "$actual" >&2
    exit 1
fi
printf '%s\n' 'Neo4j shortest-path checks passed'
