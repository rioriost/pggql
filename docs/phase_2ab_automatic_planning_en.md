# Phase 2ab: Automatic traversal planning experiment

This is the historical experiment. See the [current public contract and
migration instructions](phase_2d_shortest_en.md#execution-and-resource-contract)
for the adopted defaults. The separate experimental build below applies only
to the pre-adoption source.

The engine, not the caller, should choose how to read or search a graph.
The experiment uses a separate build, without a new runtime setting. A normal
build retains all three existing settings and their defaults until adoption is
decided.

In the [comparison baseline](engine_comparison_en.md), Neo4j 5.26's
`ShortestPath` can expand the smaller of two frontiers without a caller hint.
`USING INDEX SEEK` controls how it binds an endpoint, not the search side.
AGE's shortest helpers start from the supplied source; `out`/`in`/`any`
describe the admissible edge orientation, not a search-side preference.

| Existing setting | Proposed replacement |
| --- | --- |
| `pg_gql.enable_chunk_expand` | Use the authoritative edge indexes in `gql.query`: they won every case in the [Expand comparison](phase_2o_expand_benchmark_en.md). Leave compressed storage, compaction, and `gql.walk` alone. |
| `pg_gql.enable_shortest_layer_expand` | Share neighbor reads for eligible enumerations only when a bounded sample on a larger graph shows substantial convergence. Emit and charge the same prefixes. |
| `pg_gql.enable_shortest_bfs` | Automatically use BFS for fixed, distinct endpoints in the initial supported slice. Use two frontiers when the estimated edge table size reaches 4,096 rows and one otherwise (including when this estimate is missing). Retain the authoritative enumerator outside the slice. |

## Search and compatibility

The first BFS slice is directed, has a positive upper hop bound and a lower
bound of zero or one, and has no inline `WHERE` or endpoint property expressions.
This avoids changing where strict property casts can raise errors. The
declared edge direction is reversed only for the target-side search; endpoint
filters, final predicates, and path IDs retain their original meaning. Both
frontiers use authoritative node and edge relations under the same statement
snapshot. The experimental choices require table-level `SELECT` on both
relations. With caller-active RLS, eligible BFS uses the single authoritative
frontier without consulting global statistics; layer sampling stays off.
Without table-level `SELECT`, the ordinary enumerator and PostgreSQL
permission checks apply. No private adjacency or persistent planner metadata
is read.

PostgreSQL's [single-column statistics](https://www.postgresql.org/docs/18/planner-stats.html)
on `source` and `target` can identify a hub from its most common value
frequency times the estimated edge count. Outside the MCV list, use average
residual frequency, not an assumption of zero edges. The large-hub fixture
estimated 50,023 vs. 1 transitions for the two roots (actual 50,017 vs. 3).
Subsequent scheduling uses each side's observed transitions per expanded
vertex and the new frontier size. The estimate determines which **complete
layer** to expand, never which paths to discard. The first intersection at
the current pair of depths is a shortest cut: every shortest path crosses
it once. All tied prefix/suffix combinations are kept for `ALL`; `ANY`
may pick a different tied path but does not retry if the final `WHERE` rejects it.

Layer sharing is considered only when enumeration can expand at least three
hops and the edge table passes the same size gate. Probe at most eight
returned edges at each of the first two hops per prefix; apply the label
test after those bounds. Share only if at least 32 sampled two-hop prefixes
end at at most half as many distinct vertices. The probe is only a cost
hint, not a row count or a visibility test for the actual query.

The proposed `max_states` contract is a cap on states charged by the chosen
algorithm, not a plan-independent count or a bound on physical I/O. BFS
charges each initialized root, each returned transition, and each selected
path before final filtering or deduplication. Enumeration still charges every
admitted prefix. At the limit, no partial result is returned on `54000`.
The same bound can succeed or fail differently under different plans; the
normal build keeps its existing behavior until this contract is adopted.

## Alternatives and adoption gate

Statistics describe the analyzed distribution, not the caller's visible
rows or scan cost. Multivariate MCVs can improve a bound label's restriction
estimate, but do not solve frontier join estimation. A pggql-specific summary
could keep high-degree vertices per direction and label, refreshed in batches
rather than maintained on each write. A [PGM-index](https://arxiv.org/abs/1910.06169)
could approximate degree by the difference in ranks at two duplicate-aware
adjacency boundaries. Two rank errors of at most ε give degree error of at
most 2ε **on the modeled data**; neither bound applies to concurrent writes,
label predicates, or RLS. Compare against standard statistics and simple
compressed summaries before adopting a learned model. No persistent
statistics or PGM-index are needed for this experiment.

The [weighted single-source result](https://arxiv.org/abs/2504.17033) avoids
distance ordering in a different problem; bounded unweighted BFS has no
priority queue to eliminate. [Bidirectional search](https://arxiv.org/abs/2410.14638v4)
is a closer reference; it does not predict PostgreSQL I/O or all-ties cost.
Choosing SQL shapes for large frontiers, including redundant ID bounds, is
another candidate that can preserve exact state counts and should be measured
separately rather than conflated with search direction.

Validate exact `ALL` path bags and ID order, legal `ANY` ties, exact and
one-less strategy-specific budgets, ACL/RLS and snapshot behavior. Compare
the same fixture on Apple Container against the normal enumerator and
opt-in BFS, including cheap paths, misses, both hub orientations, and
unavailable statistics. Seek at least a 2× median win on the large asymmetric
hub versus opt-in BFS and no regression of more than 10% or 0.10 ms (whichever
is larger) on cheap paths. For layer sharing, verify it preserves the prefix
threshold and pays back the probe on a converging fixture before adoption.

## Reproduction on Apple Container

```sh
make image IMAGE=pggql-autoplan-base:pg18
container build --file Containerfile --tag pggql-autoplan-exp:pg18 \
    --build-arg AUTOPLAN_EXPERIMENT=1 --cpus 2 --memory 2g .
container run --rm --network none --cpus 2 --memory 2g pggql-autoplan-exp:pg18 \
    sh tools/test-container.sh make -f Makefile.pgxs AUTOPLAN_EXPERIMENT=1 installcheck
container run --rm --network none --interactive --cpus 2 --memory 2g pggql-autoplan-exp:pg18 \
    sh tools/test-container.sh psql -X -qAt -v width=16 -v use_age=false \
    -v background=100000 -v reachable=50000 -v warmup=20 -v samples=30 \
    < tools/bench-shortest.sql
```

For comparison, use the baseline image as-is (enumeration) or with
`-v bfs=on` (legacy BFS). Omit both legacy options in the experimental image.
Use `-v mirror=true` to swap the logical endpoints and reverse the arrow
without changing the stored graph. For the layer probe, pass
`-v layer_probe=true -v reachable=0` to give the unreachable case a
three-hop minimum, and compare the baseline both without and with
`-v layer_expand=on`. Drop timings before the warmup cut and group the
remaining `BENCH_BEGIN`/`BENCH_END` samples in fixture order.
`-v symmetric_hubs=true` splits the attached leaves between start out-degree
and finish in-degree. `-v rls=true` measures under the fixture's reader role
with node and edge RLS active.

## Results and rollout

PostgreSQL 18.7, Linux ARM64 on Apple Container, 2 CPUs and 2 GiB. Width 16;
20 warmups and 30 measured statements per case, reported as median / p95
in milliseconds. Large cases use 100,000 background nodes.

| Case | Legacy comparator | Experiment |
| --- | ---: | ---: |
| `chain_any`, small graph (legacy BFS) | 0.315 / 0.385 | 0.304 / 0.314 |
| `wide_all`, all background nodes disconnected (legacy BFS) | 0.337 / 0.370 | 0.180 / 0.187 |
| `wide_all`, 5,000 attached leaves (legacy BFS) | 6.569 / 6.808 | 0.177 / 0.184 |
| `wide_all`, 50,000 attached leaves (legacy BFS) | 83.672 / 86.391 | 0.181 / 0.188 |
| `wide_all`, same 50,000 leaves with the query mirrored (legacy BFS) | 0.173 / 0.195 | 0.167 / 0.176 |
| `wide_all`, 25,000 leaves on each side (legacy BFS) | 64.867 / 68.691 | 53.722 / 55.014 |
| `wide_miss`, raised minimum, layer probe (legacy enumeration) | 87.282 / 88.859 | 35.307 / 35.888 |
| `wide_all`, disconnected background with node and edge RLS (legacy BFS) | 0.414 / 0.425 | 0.422 / 0.434 |

The large asymmetric query returns the same three two-hop paths at **9
states**, and rejects 8. The original forward BFS needed 50,280 states.
Forced layer sharing measured 32.235 / 32.603 ms for the layer-probe case;
automatic selection still cuts the legacy enumeration median by 60%.
The first RLS prototype fell back to enumeration and took 106.487 ms
median. Using only the caller's single frontier restored legacy BFS
performance without consulting global degree statistics.

The experimental build passed 19 SQL suites, 15 isolation suites, and 66
TAP assertions. The new SQL suite compares 576 directed path bags against
an independent recursive SQL oracle, plus parallel-edge cut, budget,
`DISTINCT`, `ANY`, ACL and RLS cases. The new isolation test holds the old
path across a concurrent replacement and `VACUUM (FREEZE, ANALYZE)` under
Repeatable Read, then sees the new path after commit. The normal build
passed its unchanged 21 SQL suites, 17 isolation suites, and 66 TAP
assertions.

The supported slice meets the performance gate and is a candidate for
adoption. This experiment did not change normal-build defaults. The initial
slice excluded either-direction searches, same-endpoint cycles, and raised
lower bounds, which still needed verification before promotion.

## Adoption in the normal build

The normal build now chooses BFS automatically for eligible queries, including
its single-frontier variants for cycles, either-direction edges, and raised bounds. It also
chooses neighbor sharing when a bounded sample predicts convergence during
enumeration. The three old settings are deprecated but remain accepted
during migration. See the [public `max_states` contract](phase_2d_shortest_en.md#execution-and-resource-contract).

On the same PostgreSQL 18.7 / Apple Container setup, the following figures
compare the promoted default (no settings) to the same source with the size
threshold for bidirectional BFS and neighbor sharing raised out of reach.
The comparator retains single-frontier BFS and unshared enumeration. Values
are median / p95 in ms, after 20 warmups and 30 samples.

| Case | Single frontier, no sharing | Automatic |
| --- | ---: | ---: |
| `wide_all`, 50,000 reachable leaves | 87.109 / 92.435 | 0.179 / 0.187 |
| `wide_all`, same graph, mirrored query | 0.164 / 0.166 | 0.166 / 0.174 |
| `wide_all`, 25,000 leaves on each side | 66.745 / 71.170 | 50.837 / 57.589 |
| `wide_miss`, lower-bound probe then enumeration | 79.656 / 85.915 | 32.459 / 34.644 |
| `wide_all`, either-direction, RLS off / on (medians) | 0.350 / 0.871 | 0.359 / 0.913 |

The `wide_miss` fixture now includes a direct shortcut below the three-hop
minimum so that it actually falls back to enumeration (`-v layer_probe=true`).
For the directed cycle, either-direction `TRAIL` cycle, raised-bound `WALK`,
and raised-bound `TRAIL` with fallback, the largest median difference was
0.002 ms. These are fixture measurements, not general latency guarantees.

The normal build compares 3,168 exact path bags against an independent SQL
oracle and passes 22 SQL suites, 18 isolation suites, and 66 TAP assertions.
The 50,000-leaf query still returns all three exact two-hop ties with
`max_states=9` and raises `54000` at 8.
