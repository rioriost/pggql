#!/bin/sh
# SPDX-License-Identifier: MIT

set -eu

mode=$1 pggql_image=$2 cpus=$3 memory=$4 width=$5 warmup=$6 samples=$7
container=${CONTAINER:-container}
bfs=${SHORTEST_BFS:-auto}
layer_expand=${SHORTEST_LAYER_EXPAND:-auto}
direction=${SHORTEST_DIRECTION:-out}
background=${SHORTEST_BACKGROUND:-0}
reachable=${SHORTEST_REACHABLE:-0}
cache_probe=${SHORTEST_AGE_CACHE_PROBE:-off}
either=false

case "$mode" in
    compare) age_image=$8 neo4j_image=$9 ;;
    single) ;;
    rls) bfs=auto layer_expand=auto ;;
    *) echo 'Expected compare, single or rls benchmark mode' >&2; exit 1 ;;
esac
case "$mode:$direction" in
    compare:out|single:out|rls:out) ;;
    rls:either) either=true ;;
    *) echo 'SHORTEST_DIRECTION must be out, or either in rls mode' >&2; exit 1 ;;
esac
case "$bfs" in
    auto|on|off) ;;
    *) echo 'SHORTEST_BFS must be auto, on, or off' >&2; exit 1 ;;
esac
case "$layer_expand" in
    auto|on|off) ;;
    *) echo 'SHORTEST_LAYER_EXPAND must be auto, on, or off' >&2; exit 1 ;;
esac
case "$mode:$cache_probe" in
    compare:on|compare:off|single:off|rls:off) ;;
    *) echo 'SHORTEST_AGE_CACHE_PROBE must be off, or on in compare mode' >&2; exit 1 ;;
esac
for value in "$width" "$warmup" "$samples" "$background"; do
    case "$value" in
        ''|*[!0-9]*) echo 'Width, warmup, samples and background size must be integers' >&2; exit 1 ;;
    esac
done
if [ "$width" -lt 2 ] || [ "$width" -gt 24 ] || [ "$warmup" -lt 1 ] || [ "$warmup" -gt 100 ] ||
   [ "$samples" -lt 1 ] || [ "$samples" -gt 200 ]; then
    echo 'Require width 2..24, warmup 1..100 and samples 1..200' >&2
    exit 1
fi
case "$background" in
    *[02468]) [ "$background" -le 100000 ] || background=invalid ;;
    *) background=invalid ;;
esac
if [ "$background" = invalid ]; then
    echo 'SHORTEST_BACKGROUND must be an even number of nodes from 0 to 100000' >&2
    exit 1
fi
case "$reachable" in
    ''|*[!0-9]*) reachable=invalid ;;
esac
if [ "$reachable" = invalid ] ||
   ! awk -v reachable="$reachable" -v background="$background" 'BEGIN { exit !(reachable <= background / 2) }'; then
    echo 'SHORTEST_REACHABLE must be an integer from 0 to SHORTEST_BACKGROUND / 2' >&2
    exit 1
fi

run()
{
    "$container" run --rm --network none --platform linux/arm64 --interactive \
        --cpus "$cpus" --memory "$memory" "$@"
}

bench_pg()
{
    engine=$1 image=$2 use_age=$3
    shift 3
    if [ "$use_age" = false ]; then
        if [ "$bfs" != auto ]; then set -- "$@" -v "bfs=$bfs"; fi
        if [ "$layer_expand" != auto ]; then set -- "$@" -v "layer_expand=$layer_expand"; fi
    fi
    if output=$(run "$image" sh tools/test-container.sh psql -X -qAt -v "width=$width" \
        -v "warmup=$warmup" -v "samples=$samples" -v "use_age=$use_age" -v "either=$either" "$@" \
        -v "background=$background" -v "reachable=$reachable" \
        -v "age_cache_probe=$cache_probe" \
        < tools/bench-shortest.sql); then
        printf '%s\n' "$output" | awk -v engine="$engine" -v warmup="$warmup" -v samples="$samples" \
            -v cache_probe="$cache_probe" '
            BEGIN { split("chain_any wide_any wide_all wide_miss", names) }
            /^version,/ { print "# " engine ": " substr($0, 9); versions++ }
            /^BENCH_BEGIN$/ { inside = 1 }
            /^BENCH_END$/ { inside = 0; ended = 1 }
            inside && /^Time: [0-9.]+ ms$/ {
                trial = int(count / 4) + 1
                if (trial > warmup && trial <= warmup + samples)
                    printf "sample,%s,%s,%d,%s\n", engine, names[count % 4 + 1], trial - warmup, $2
                count++
            }
            /^cache_sample,age,wide_all,/ { print; cache_samples++ }
            END {
                if (versions != 1 || !ended || count != 4 * (warmup + samples) + 1) {
                    print "Unexpected psql timing output for " engine > "/dev/stderr"
                    exit 1
                }
                if (engine == "age" && cache_probe == "on" && cache_samples != 2 * samples) {
                    print "Unexpected AGE cache timing output" > "/dev/stderr"
                    exit 1
                }
            }'
    else
        printf '%s\n' "$output" >&2
        exit 1
    fi
}

# Inspect the exact image references used by this run before timing.
set -- pggql "$pggql_image"
if [ "$mode" = compare ]; then set -- "$@" age "$age_image" neo4j "$neo4j_image"; fi
PYTHONDONTWRITEBYTECODE=1 python3 - "$@" <<'PYTHON'
import sys
sys.path.insert(0, "tools")
from bench_read import report_images
report_images(zip(sys.argv[1::2], sys.argv[2::2]))
PYTHON

printf '# width=%s warmup=%s samples=%s cpus=%s memory=%s bfs=%s mode=%s direction=%s background=%s reachable=%s age_cache_probe=%s layer_expand=%s\n' \
    "$width" "$warmup" "$samples" "$cpus" "$memory" "$bfs" "$mode" "$direction" "$background" "$reachable" "$cache_probe" "$layer_expand"
if [ "$mode" = rls ]; then
    bench_pg pggql_rls_off "$pggql_image" false -v rls=off
    bench_pg pggql_rls_on "$pggql_image" false -v rls=on
else
    bench_pg pggql "$pggql_image" false
    if [ "$mode" = compare ]; then
        bench_pg age "$age_image" true
        run "$neo4j_image" "$width" "$warmup" "$samples" "$background" "$reachable" </dev/null
    fi
fi
