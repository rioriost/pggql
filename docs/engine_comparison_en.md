# Neo4j and Apache AGE Comparison Environment

[日本語](engine_comparison_ja.md)

On Apple Silicon with Apple Container running:

```sh
make compare-images
make compare-smoke
```

`compare-images` keeps the official Neo4j **5.26.33 Community** image and
builds **Apache AGE 1.8.0** from the checksum-verified [PG18 release
archive](https://archive.apache.org/dist/age/PG18/1.8.0/) on the same
PostgreSQL 18.7 base as pggql. Both run as Linux ARM64. `compare-smoke`
starts a fresh VM per engine with `--network none`, no host mounts, and
no published ports. AGE uses a Unix socket and Neo4j uses Bolt on VM
loopback. Test-only authentication settings and data are discarded on exit;
the images remain available for reuse. `CPUS` and `MEMORY` default to 2
and 2 GiB; `AGE_IMAGE` allows a separate build tag for each worktree.

## What the smoke test compares

The fixture has a directed diamond with a parallel edge, a one-hop shortcut
of a different type, and an isolated vertex. Both engines test equivalent
queries over the same graph:

| Case | Expected path lengths |
| --- | --- |
| All shortest, `LINK` only | `[2, 2, 2]` |
| One arbitrary shortest, `LINK` only | `[2]` |
| `LINK` only, upper bound 1 | `[]` |
| All edge types, range 1–3 | `[1]` |
| All edge types, range 2–3 | `[2, 2, 2]` |
| Unreachable endpoint | `[]` |
| All edge types, range 1–3, then keep only length 2 | `[]` |

Use Neo4j's [Cypher `ALL SHORTEST` / `ANY SHORTEST` selectors](https://neo4j.com/docs/cypher-manual/5/patterns/shortest-paths/),
not the legacy `shortestPath()` functions: they do not have the same
filter or lower-bound rules. AGE uses the native `age_all_shortest_paths`
and `age_shortest_path` SQL functions; apply post-selection predicates to
their returned rows. The [AGE 1.8.0 implementation](https://github.com/apache/age/blob/PG18/v1.8.0-rc0/src/backend/utils/adt/age_vle.c#L2803)
uses BFS for the ordinary case but falls back to depth-first path enumeration
if the nearest path is below the lower bound. That fallback cannot combine
multiple relationship types in an explicit type filter; the fixture instead
leaves the type unrestricted for this case.

The smoke fixture does not distinguish path uniqueness modes or test RLS
equivalence. The pggql
[`max_states` contract](phase_2d_shortest_en.md#execution-and-resource-contract) is not
equivalent to a hop bound or early search termination in either engine.

## LDBC SNB Interactive v1 read subset

```sh
make bench-snb
make bench-snb SNB_SUITE=extended
make bench-snb SNB_SUITE=extended SNB_SCALE=1 MEMORY=4g
```

Requires Python 3.9+, `curl`, and `tar` with Zstandard support on the host.
The benchmark verifies the SHA-256 digests of the public
[snapshot and substitution parameters for the selected scale](https://ldbcouncil.org/benchmarks/snb/datasets/#snb-interactive-v1),
then projects the Person and Message nodes and the KNOWS and HAS_CREATOR edges
into one fixture for all engines. `extended` adds Tag nodes plus the direct
REPLY_OF and post HAS_TAG edges; the default `core` keeps the original
projection. The projected CSVs are mounted read-only
in disposable Apple Container VMs with no network. No benchmark data is
kept in the repository. Images can be reused with `tools/bench-snb.py`
directly with `--suite core` or `--suite extended`. `SNB_SCALE` (or `--scale`)
selects `0.1` (default), `0.3`, or `1`. `--archive-dir` accepts a directory
containing the two official archives for that scale with their original
filenames. Use the same scale, suite, inputs and VM resources to compare
engine revisions.

| Read | Suite | Query |
| --- | --- | --- |
| `is3` | Both | A person's friends, ordered by when they became friends, then by person ID |
| `ic6` | Extended | Top 10 other tags on posts with the input tag, by distinct post count from friends and friends of friends (excluding the starting person) |
| `ic8` | Extended | The 20 latest immediate replies to the starting person's posts or comments, with each reply's author |
| `ic9` | Both | Latest 20 messages strictly before the input date by distinct friends or friends of friends, excluding the starting person |
| `ic13` | Both | Unbounded shortest distance on undirected KNOWS edges, or -1 if disconnected |

The [Interactive v1 reference queries](https://github.com/ldbc/ldbc_snb_interactive_v1_impls)
define the result columns and ordering. The benchmark uses the first eight
distinct published inputs for each complex read and uses the IC9 persons for IS3.
An independent oracle checks every result row in order, not just row counts.
`SNB_PARAMETERS`, `SNB_WARMUP`, and `SNB_SAMPLES` adjust the number of inputs,
warmup rounds, and measured rounds (defaults: 8, 2, 6; up to 15 published inputs).
A round includes each query/input pair once. Output is
`sample,engine,workload,parameter,round,milliseconds`, with suite, dataset
hashes, and image digests in comment lines. Use the same suite for a
before/after comparison: the extra edges in `extended` can affect even
the common queries.

The timings are warm client-observed latencies, excluding loading, ID
mapping, and validation, with RLS off. PostgreSQL uses reused psql sessions
over Unix sockets and Neo4j a reused driver session over Bolt with indexed
person and tag lookups. pggql and AGE use pre-resolved graph IDs; AGE uses its
native shortest-path function for IC13. For IC9, pggql uses GQL to find
distinct friends, then SQL scans a benchmark-only message date/ID index and
checks authors against that set using the graph's own edge table. It stops
after 20 qualifying messages and only then fetches the names and content.
Index creation is part of the untimed load. This is a benchmark query
rewrite, not a change to the GQL planner.
These are equivalent results, not identical operators or plan-cache
behavior. This read-only subset is **not an audited LDBC result** and does
not measure mixed read/write throughput.

On Apple M4 Max (macOS 27.2.1, Apple Container 1.7.1) with 2 CPUs and
2 GiB per VM, the projected snapshot contains 1,528 people, 14,073 KNOWS
relationships, and 286,744 messages with one HAS_CREATOR edge each. The
baseline run produced 48 samples per case and engine across the eight inputs.
Values are median / nearest-rank p95 in ms.

| Read | pggql (PostgreSQL 18.7) | Apache AGE 1.8.0 (PostgreSQL 18.7) | Neo4j 5.26.33 |
| --- | ---: | ---: | ---: |
| `is3` | 0.246 / 0.329 | 4.882 / 5.578 | 1.680 / 3.422 |
| `ic9` | 1,217.141 / 1,341.442 | 252.476 / 290.303 | 41.181 / 49.521 |
| `ic13` | 38.968 / 51.067 | 5.408 / 6.439 | 1.637 / 3.773 |

In a matched pggql rerun on the same eight inputs with two warmup rounds
and six measured rounds, IC9 went from **1,215.199 / 1,322.127 ms** with the
original adapter to **2.786 / 3.254 ms** with the indexed query. The original
adapter returned all distinct candidate messages from `gql.query` before
SQL could filter and take 20.

With the IC9 rewrite in place, the matched IC13 rerun went from
**39.316 / 44.975 ms** to **1.785 / 2.718 ms** after pggql enabled
[bidirectional BFS for eligible unbounded walks](phase_2d_shortest_en.md#fixed-endpoint-breadth-first-search).
In the same rerun, AGE measured **5.441 / 7.007 ms** and Neo4j
**1.768 / 3.868 ms** on IC13. No IC13 adapter or index change was needed.
The eight timed IC13 inputs all had paths of two or three hops; these
timings do not characterize disconnected pairs or longer walks.

The extended fixture adds 151,043 REPLY_OF edges, 16,080 tags, and 51,118
HAS_TAG edges. On the same host and engine versions, all three engines matched
the oracle for all 15 inputs per case. The extended run used four
warmup rounds and 14 measured rounds (210 samples per case and engine):

```sh
make bench-snb SNB_SUITE=extended SNB_PARAMETERS=15 SNB_WARMUP=4 SNB_SAMPLES=14
```

| Read | pggql median / p95 (ms) | AGE median / p95 (ms) | Neo4j median / p95 (ms) |
| --- | ---: | ---: | ---: |
| `is3` | 0.213 / 0.247 | 4.680 / 5.385 | 0.673 / 1.585 |
| `ic6` | 4.254 / 5.075 | 2.537 / 3.043 | 23.729 / 30.138 |
| `ic8` | 6.797 / 13.482 | 7.579 / 12.140 | 1.410 / 2.711 |
| `ic9` (pggql GQL+SQL) | 2.257 / 2.895 | 235.061 / 279.696 | 33.203 / 41.124 |
| `ic13` | 1.406 / 2.380 | 4.877 / 5.881 | 0.807 / 1.463 |

An initial IC6 query with clause-level ID predicates hit pggql's one-million
state budget: the composed paths generated states before joining and applying
those predicates. Inline ID predicates made the tag-first query runnable at
the same budget, at **177.541 / 406.001 ms** in a matched run. The final IC6
query expands the starting person's acquaintances once per input, then joins
that stream to two patterns independently seeded by the requested tag. It
still counts distinct posts per co-occurring tag. This reduced pggql latency
to **4.254 / 5.075 ms** without changing the engine, indexes, or budget.

### Scaling the Interactive read subset

The scale runs use the same `extended` adapters, two CPUs, and 4 GiB per
VM. Each uses the first eight distinct published parameter sets for its own scale,
two warmup rounds and six measured rounds (48 samples per case and engine).
Scale factors use different graphs and inputs, so this is not a
same-parameter growth curve. Loading, index creation and ordered oracle
validation remain outside timing.

| Scale | People | KNOWS | Messages / HAS_CREATOR | REPLY_OF | Tags | Post HAS_TAG |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 0.1 | 1,528 | 14,073 | 286,744 | 151,043 | 16,080 | 51,118 |
| 0.3 | 3,514 | 44,760 | 848,047 | 523,222 | 16,080 | 179,499 |
| 1 | 9,892 | 180,623 | 3,055,774 | 2,052,169 | 16,080 | 713,258 |

Values are median / nearest-rank p95 in milliseconds. IC9 is still
GQL+SQL on pggql; the other pggql cases use native GQL.

| Scale | Read | pggql | AGE | Neo4j |
| ---: | --- | ---: | ---: | ---: |
| 0.1 | `is3` | 0.225 / 0.262 | 4.893 / 5.541 | 1.227 / 2.743 |
| 0.1 | `ic6` | 4.528 / 5.323 | 2.761 / 3.322 | 29.655 / 37.997 |
| 0.1 | `ic8` | 7.834 / 14.125 | 8.588 / 12.398 | 2.405 / 4.213 |
| 0.1 | `ic9` | 2.359 / 2.735 | 256.541 / 275.736 | 39.478 / 47.418 |
| 0.1 | `ic13` | 1.691 / 2.607 | 5.101 / 6.354 | 1.349 / 2.544 |
| 0.3 | `is3` | 0.241 / 0.304 | 14.756 / 25.476 | 1.200 / 2.981 |
| 0.3 | `ic6` | 11.326 / 13.557 | 8.200 / 9.057 | 154.468 / 179.083 |
| 0.3 | `ic8` | 31.405 / 42.474 | 33.565 / 41.745 | 4.916 / 7.495 |
| 0.3 | `ic9` | 5.635 / 6.882 | 1,039.686 / 1,099.954 | 147.217 / 156.873 |
| 0.3 | `ic13` | 2.008 / 3.774 | 43.669 / 45.070 | 1.333 / 3.545 |
| 1 | `is3` | 0.319 / 0.455 | 58.547 / 94.341 | 1.074 / 2.843 |
| 1 | `ic6` | 37.209 / 46.172 | 31.151 / 2,616.512 | 2,176.904 / 2,690.492 |
| 1 | `ic8` | 2.108 / 2.551 | 1.903 / 2.092 | 1.333 / 3.139 |
| 1 | `ic9` | 18.252 / 21.213 | 5,449.298 / 5,769.283 | 903.039 / 955.998 |
| 1 | `ic13` | 13.390 / 19.222 | 137.189 / 148.870 | 1.300 / 2.769 |

All three scales passed ordered result validation before timing. The IC8
inputs at SF1 had only 1–13 direct replies each, versus 3,064–6,082 at
SF0.3; its lower latency is not a scaling improvement. IC6 had the largest
absolute rise in pggql p95. Its selected tags occurred on 241–811 posts
at SF1, versus 9–46 at SF0.1. IC13 had the largest gap to a faster engine
at SF1: 19.222 ms on pggql versus 2.769 ms on Neo4j.

### IC6 and IC13 at SF1

Nested `EXPLAIN ANALYZE` on the original SF1 fixture showed that both reads
expanded `KNOWS` through endpoint indexes that also fetched unrelated edges.
In IC6 input 4, the incoming acquaintance scan rejected about 25,400 edges
across 12 probes. The three pattern streams emitted 15,330 states, versus
1,449 for IC6 input 1 in the separate SF0.1 profile. A native rewrite that
merged the tag-seeded patterns into a walk with a repeated creator edge
passed the SF0.1 oracle but raised p95 from 5.434 to 9.717 ms; it was not adopted.

In IC13 input 8, the largest bidirectional BFS layer emitted 2,973 valid
transitions. Its seven incoming probes rejected about 16,700 non-`KNOWS`
edges. That single layer used 19,799 shared buffers and 16.874 ms in the
instrumented run.

```sh
make bench-snb SNB_SUITE=extended SNB_SCALE=1 MEMORY=4g SNB_PGGQL_EDGE_INDEXES=covering-paths
```

`covering-paths` adds `(target, label) INCLUDE (source, id)` and
`(source, label) INCLUDE (target, id)` to the pggql fixture. Unlike the
IC8 `covering` option below, it covers the edge IDs that IC6 needs to track
paths. Neither option changes the default graph schema.

An unchanged/indexed/indexed/unchanged run on the SF1 fixture used two CPUs
and 4 GiB, eight inputs per workload, three warmup and seven measured rounds.
All four phases passed the ordered oracle. Values are p95 in ms.

| Read | Unchanged 1 | Indexed 1 | Indexed 2 | Unchanged 2 |
| --- | ---: | ---: | ---: | ---: |
| `is3` | 0.460 | 0.260 | 0.335 | 0.488 |
| `ic6` | 49.581 | 22.648 | 24.682 | 53.170 |
| `ic8` | 2.448 | 2.630 | 2.564 | 2.557 |
| `ic9` | 22.463 | 4.991 | 5.341 | 23.542 |
| `ic13` | 19.685 | 2.219 | 2.444 | 21.352 |

IC6 and IC13 p95 fell by about 54% and 89% respectively. The IC6 input 4
streams still emitted 15,330 states, but edge scans were index-only and
shared buffer accesses dropped from 61,161 to 37,289. For the largest BFS
layer of IC13 input 1, the 2,997 transitions were unchanged while shared
buffer accesses fell from 17,338 to 7,163. The indexes added about 658 MiB
at SF1. A separate [SF1 edge replacement experiment](#edge-replacement-on-the-populated-snb-graph)
measured their write cost.

### Native tuple projection with built-in edge indexes

Native table scans now decode the requested attribute prefix directly
instead of reconstructing a heap tuple for a narrow projection. For
example, reading an edge's endpoints and label does not copy its
properties. This is automatic for existing graphs too; it changes neither
the on-disk format nor the index layout.

The matched PG18.7 SF0.1 and SF1 runs used 4 CPUs, 4 GiB, 4 MB `work_mem`,
and JIT and parallel query disabled. Each phase validated 40 ordered
results and used two warmup and 16 measured rounds across eight inputs per
workload. IC9 still uses the hybrid adapter and its message recency index.
Times are p95 in ms, in old/new/new/old order.

| Scale | Read | Old 1 | New 1 | New 2 | Old 2 |
| ---: | --- | ---: | ---: | ---: | ---: |
| 0.1 | `ic6` | 5.719 | 5.226 | 5.006 | 5.785 |
| 0.1 | `ic13` | 2.719 | 2.177 | 2.134 | 2.865 |
| 0.1 | `ic8` | 14.927 | 13.896 | 13.495 | 15.010 |
| 0.1 | `ic9` (GQL+SQL) | 3.367 | 2.747 | 2.719 | 3.311 |
| 0.1 | `is3` | 0.337 | 0.325 | 0.290 | 0.339 |
| 1 | `ic6` | 50.227 | 45.426 | 45.883 | 49.508 |
| 1 | `ic13` | 18.877 | 16.792 | 16.553 | 19.512 |
| 1 | `ic8` | 2.758 | 2.433 | 2.443 | 2.488 |
| 1 | `ic9` (GQL+SQL) | 24.488 | 21.866 | 22.190 | 24.602 |
| 1 | `is3` | 0.504 | 0.476 | 0.509 | 0.535 |

In the adjacent SF1 phase pairs, IC6 p95 fell 7–10% and IC13 p95 fell
11–15%. The change still reads the edge rows; it does not replace the
index-only scans enabled by the optional covering indexes.

Batching undirected IC13 frontier IDs with `= ANY(...)` instead of
unnesting the array produced the same transitions in 23 sampled layers.
However, after the slot change, a separate SF1 old/new/new/old run of the
complete native query raised IC13 p95 from 16.039–16.131 ms to
17.749–17.797 ms. All ordered results matched. The batched plan was not
adopted.

The separate durable SF0.1 edge-replacement control verified 16,384 commits
per phase with four writers and the built-in indexes.

| Write metric | Old 1 | New 1 | New 2 | Old 2 |
| --- | ---: | ---: | ---: | ---: |
| Commits/s | 11,505 | 11,359 | 10,823 | 11,292 |
| p95 (ms) | 0.428 | 0.428 | 0.454 | 0.440 |
| p99 (ms) | 0.579 | 0.566 | 0.604 | 0.584 |
| WAL bytes/commit | 1,807.93 | 1,807.00 | 1,806.82 | 1,806.90 |

Write latency and WAL per commit were close in this control.
These are not concurrent read/write results.

### Fixed components of composed paths

In a composed read, a plain fixed-length component now carries only the
node properties or labels needed at each boundary. Independent components
without a selector skip the redundant witness deduplication sort. Node
visibility checks and prefix accounting are unchanged. The native slot
also reuses the validated column layout when its descriptor is fixed.
These changes use the existing indexes and apply automatically.

The matched SF1 comparison used the same PG18.7 settings and ordered
oracles as the tuple projection experiment. The baseline already had tuple
projection. Each phase matched all 40 results; p95 is in ms.

| Read | Old 1 | New 1 | New 2 | Old 2 |
| --- | ---: | ---: | ---: | ---: |
| `ic6` | 43.979 | 40.985 | 41.116 | 43.593 |
| `ic13` | 16.027 | 15.747 | 15.713 | 16.164 |
| `ic8` | 2.368 | 2.351 | 2.394 | 2.345 |
| `ic9` (GQL+SQL) | 21.367 | 20.910 | 20.841 | 21.318 |
| `is3` | 0.456 | 0.434 | 0.459 | 0.452 |

IC6 p95 fell 5.7–6.8%. In input 4, the two tag-seeded components still
emitted 3,245 and 5,286 states respectively, but two node lookups became
index-only using the existing node primary key. A separate attempt to
unroll the fixed components into nonrecursive stages matched all results
but raised SF1 IC6 p95 from 45.0–47.5 ms to 120.8–121.9 ms: the planner
underestimated the tag streams and repeatedly sorted one inside a nested
loop. It was not adopted. These are read-only timings.

### IC8 covering-index experiment

```sh
make bench-snb SNB_SUITE=extended MEMORY=4g SNB_PGGQL_EDGE_INDEXES=covering
```

This opt-in (`--pggql-edge-indexes covering` in the runner) adds
`(target, label) INCLUDE (source)` and `(source, label) INCLUDE (target)`
indexes to the pggql fixture only, outside timing. The default `off` retains
the graph's original indexes; do not mix the two settings in a scale series.

On SF0.1 with two CPUs and 4 GiB, an unchanged/covering/covering/unchanged
run validated all eight inputs for all five reads in each phase, then used
three warmup and seven measured rounds per input. The table shows p95 in ms.

| Read | Unchanged 1 | Covering 1 | Covering 2 | Unchanged 2 |
| --- | ---: | ---: | ---: | ---: |
| `is3` | 0.306 | 0.236 | 0.252 | 0.299 |
| `ic6` | 6.100 | 4.277 | 3.999 | 5.743 |
| `ic8` | 16.461 | 11.701 | 11.704 | 15.201 |
| `ic9` | 3.209 | 1.717 | 1.683 | 3.437 |
| `ic13` | 2.873 | 0.829 | 0.896 | 2.762 |

For IC8 input 1, the warm nested plan evaluated 2,114 reply candidates
before returning 20. Both incoming expansions and the outgoing author
lookup changed to index-only scans with zero heap fetches, cutting the
internal plan's shared-buffer hits from 47,730 to 39,700. This does not
eliminate the remaining node lookups or change the GQL. IC8 p95 fell
23–29%; the indexes added 46.5 MiB at SF0.1. Write overhead was not
measured, so this is not a change to the default graph schema.

## Labelled Subgraph Query Benchmark (LSQB)

```sh
make bench-lsqb MEMORY=4g
make bench-lsqb LSQB_SCALE=example MEMORY=4g
```

This is a slice of the [LSQB developer microbenchmark](https://github.com/ldbc/lsqb),
not part of SNB Interactive or BI and not an audited score. The runner checks
the SHA-256 of the public SF0.1 projected-FK archive or the pinned repository
snapshot containing the example fixture. It loads the vertex and edge types
used by Q1 (fixed chain), Q2 (cycle), Q4 (fork), and Q5 (distinct tag
identities), preserving endpoint types, directions and row multiplicity.
Q4 and Q5 omit the abstract
`Message` label: the projected `REPLY_OF` files already restrict its target
to a `Post` or `Comment`. The same graph patterns run in pggql GQL and in
AGE and Neo4j Cypher. The LSQB runner opts into legacy `RETURN` grouping
on pggql to keep the implicit-group count plans comparable with earlier runs.

The example runs all four cases. In SF0.1 diagnostics before automatic
aggregation, pggql Q1/Q2 hit the 30-second per-query timeout. SF0.1 still
runs Q4/Q5 by default to preserve that comparison. Pass
`--queries q1` or `--queries q2` to `tools/bench-lsqb.py` to rerun either case.

The runner checks graph counts and each scalar query result against the
[upstream expected counts](https://github.com/ldbc/lsqb/blob/3e455f6255cbbf017f0bcb0144b50d3f1b582f58/expected-output/expected-output.csv).
AGE indexes both endpoints of each relationship table. The pggql runner now
uses only indexes created with the graph by default. To reproduce the
index layout of the initial comparisons, use `LSQB_PGGQL_EDGE_INDEXES=covering`
or `--pggql-edge-indexes covering` to add the two label-leading indexes.
This applies to both `bench-lsqb` and `bench-analytics`.
Loading and checks are outside the measured rounds. Use `LSQB_WARMUP` and
`LSQB_SAMPLES` to set the number of rounds, or pass `--archive` to
`tools/bench-lsqb.py` to reuse a local copy. Host requirements are the same
as for `bench-snb`.

The example projection had 25 vertices and 50 edges; SF0.1 had 424,274
vertices and 1,568,605 edges. All selected cases matched the expected
counts on PostgreSQL 18.7 (pg_gql 0.1.0 and AGE 1.8.0) and Neo4j 5.26.33.
With the benchmark-only covering indexes, the table gives median /
nearest-rank p95 in ms from six measured rounds
after two warmup rounds, at 2 CPUs and 4 GiB per VM. With only six rounds
p95 is the observed maximum. Treat these as initial measurements on a
shared host, not a scaling comparison between the example and SF0.1.

| Scale | Read | pggql | AGE | Neo4j |
| --- | --- | ---: | ---: | ---: |
| example | `q1` | 17.924 / 18.679 | 24.979 / 25.517 | 2.424 / 3.802 |
| example | `q2` | 2.196 / 2.440 | 1.507 / 1.591 | 2.500 / 3.757 |
| example | `q4` | 1.964 / 2.067 | 2.317 / 2.398 | 2.560 / 14.780 |
| example | `q5` | 0.991 / 1.104 | 0.917 / 1.018 | 2.560 / 4.227 |
| 0.1 | `q4` | 2,225.485 / 2,530.041 | 300.925 / 318.824 | 477.241 / 482.027 |
| 0.1 | `q5` | 1,692.381 / 1,833.877 | 323.760 / 330.678 | 359.473 / 362.721 |

For the nested SQL plans, run `make bench-lsqb MEMORY=4g LSQB_PGGQL_PROFILE=on`
or pass `--pggql-profile on` to the runner. This runs `auto_explain` for
pggql after the timed rounds. The extra executions log actual rows, loops
and buffers to stderr; their durations are not part of the benchmark.

In the SF0.1 profile, Q4's final join was estimated at one row but returned
784,511. PostgreSQL started from `Person` and estimated two `LIKES` edges per
probe; execution averaged 95.53. The edge scans already had zero heap
fetches, but nested loops still incurred about 9.55 million shared-buffer
accesses. Q5 showed the same pattern: 90 estimated versus 1,079,722 actual
rows and about 8.35 million shared-buffer accesses. These counts include
repeated accesses to the same buffers.

Before automatic selection, a pggql-only comparison on the same data, indexes and GQL ran
`default → no-nestloop → no-nestloop → default`. Each phase had two warmup
and six measured rounds and returned the exact expected counts.

| SF0.1 read | Default 1 p95 | Loops discouraged 1 p95 | Loops discouraged 2 p95 | Default 2 p95 |
| --- | ---: | ---: | ---: | ---: |
| `q4` | 2,275.229 | 846.059 | 786.413 | 2,321.390 |
| `q5` | 1,689.910 | 510.670 | 453.402 | 1,752.966 |

Latencies are in ms. With nested loops discouraged, Q4 and Q5 chose hash
joins and used about 55,000 and 36,000 shared-buffer accesses, respectively.
The estimates were still wrong, and the plans spilled to temporary files
at the unchanged 4 MB `work_mem`. This is an opt-in diagnostic
(`LSQB_PGGQL_JOIN_MODE=no-nestloop`), not a global planner recommendation.
This diagnostic did not change any engine's default settings.

To reproduce the historical four-query diagnostic below, pass
`--pggql-join-mode hash-preferred --queries q1 q2 q4 q5 --pggql-edge-indexes covering`
to `tools/bench-lsqb.py`. To measure Q1 with current defaults instead, pass `--queries q1`
without the join or index overrides.
The join mode discourages merge joins and raises `work_mem` to 32 MB
per operation for the pggql read session; the 30-second timeout is unchanged.
With this diagnostic setting, all three engines matched the expected counts
for all four queries, including 8,773,828 for Q1 and 82,990 for Q2. The following
is a separate comparison, not a change to the default run. It uses the same
2 CPUs, 4 GiB, two warmup rounds and six measured rounds as above.

| SF0.1 read | pggql (`hash-preferred`) | AGE | Neo4j |
| --- | ---: | ---: | ---: |
| `q1` | 3,762.015 / 3,832.723 | 5,082.457 / 5,225.170 | 376.227 / 414.841 |
| `q2` | 5,412.530 / 5,579.950 | 2,059.654 / 2,102.990 | 117.911 / 134.168 |
| `q4` | 572.847 / 586.206 | 283.074 / 305.703 | 522.643 / 559.057 |
| `q5` | 477.120 / 505.250 | 303.318 / 307.623 | 421.278 / 452.240 |

Values are median / nearest-rank p95 in ms. Q2 still shows the largest
pggql-to-Neo4j gap in this run.

### Automatic Q4 and Q5 fixed-pattern counts

PostgreSQL's join estimates cannot capture the correlation between
relationship labels and endpoint node labels. Rather than replacing the
general join estimator, pggql avoids repeated label checks for two shapes of
scalar `COUNT(*)`:

- **Q4 shape:** For a star with an unlabeled hub, at least three independent
  directed arms, and at least two labeled leaves, count qualified matches
  per arm and hub. Sum the products across hubs where every arm matches.
- **Q5 shape:** For a three-edge chain whose leaf edges have the same label,
  direction relative to the leaf, and leaf node label, qualify the shared
  leaf candidates and the middle edge before joining. Reuse the leaf rows for
  both ends, keeping parallel edges and any `GRAPH_ID` inequality between the
  terminal nodes.

Ordinary `ANALYZE` statistics enable these plans only for broad inputs. Small
or unknown inputs, unsupported predicates, restricted table
access, and active row-level security (RLS) use the ordinary plan. The engine
does not add indexes or change join settings. Use
`pg_gql.enable_fixed_leaf_count = off` or `--pggql-fixed-leaf-count off` for
diagnostic comparisons.

The same SF0.1 fixture ran on PostgreSQL 18.7 in a 2-CPU, 4-GiB Apple
Container guest, with default joins, 4 MB `work_mem`, JIT off, and no
parallel workers. For each index layout, phases were `off → default →
default → off`, with two warmups and six timed runs per phase. The table
gives each phase's p95 in ms (the maximum of six). Every run returned
784,511 for Q4 and 1,079,722 for Q5.

| Index layout | Case | Disabled | Default |
| --- | --- | ---: | ---: |
| Only indexes created with the graph | `q4` | 9,208.948 / 9,067.629 | 739.127 / 742.721 |
| Only indexes created with the graph | `q5` | 3,001.458 / 2,953.613 | 879.241 / 872.506 |
| With two benchmark-only indexes | `q4` | 2,281.591 / 2,334.573 | 512.286 / 508.808 |
| With two benchmark-only indexes | `q5` | 1,739.960 / 1,802.990 | 418.733 / 390.847 |

Without the extra indexes, the untimed profiles showed shared-buffer
accesses falling from 14,351,272 to 38,604 for Q4 and from 10,648,591 to
243,617 for Q5. The final Q4 aggregate received 5,864 hubs instead of
784,511 paths. Both new plans still used temporary I/O at 4 MB. A point
lookup and ID-anchored versions of Q4 and Q5 kept the ordinary plan.
The controls were also rerun with matching IDs and 60 measured runs per
setting. With built-in indexes, anchored Q5 p95 rose by 0.151 ms in one
pair and fell by 0.063 ms in the other.

### Automatic fixed-cycle count

An alternative native plan supports a plain scalar `COUNT(*)` over a simple fixed cycle: one
single-label undirected edge closes a chain of at least two directed
edges. The plan groups open matches and stored closing edges by unordered
endpoint pair and multiplies their counts. It preserves parallel edges
and counts each closing self-loop once per open match. Queries with active
RLS, restricted table access, predicates, path selection, distinct-edge
constraints or paging keep the ordinary plan. The engine uses existing
`ANALYZE` statistics by default to choose this plan only when the closing
label is sizable and no more common than any label in the chain. Small
inputs, missing statistics, complex label filters, and rare node labels keep the
ordinary join. Set `pg_gql.enable_fixed_cycle_count = off` for comparisons
or diagnosis; setting it to `on` does not bypass the cost checks.

Before automatic adoption, in a pggql-only SF0.1 run on the same loaded fixture, only the
option changed between `off → on → on → off`. With `hash-preferred`, two
warmup rounds and six measured rounds per phase, Q2 p95 was
**5,871.997 → 388.237 → 401.593 → 5,635.810 ms** (93% lower in both pairs).
All executions returned 82,990. Q1, Q4, Q5 and fixed point-lookup controls
showed no reproducible p95 regression. With default PostgreSQL join
settings and the option on, Q2 p95 was 1,004.283 ms.

In separate plans with `hash-preferred`, the old join produced 17,140,309
intermediate rows and read and wrote 399,667 temporary blocks each. The
new plan fed 125,596 rows to the endpoint aggregate without spilling.
To run optimized Q2 in the three-engine runner:

```sh
make compare-bench-images MEMORY=4g
python3 tools/bench-lsqb.py pggql-dev:pg18 pggql-age:pg18-age1.8.0 \
    pggql-neo4j-bench:5.26.33 2 4g --scale 0.1 --queries q2
```

For earlier Q2 measurements after automatic adoption, see
[Default performance without additional indexes](#default-performance-without-additional-indexes).

#### Sharing the leaves of a three-link prefix

When the open chain has exactly three directed links, both outer edges can
share one set of candidates if their edge label, direction relative to the
leaf, and leaf node label match. The central edge is qualified against both
of its node label sets before joining the shared leaves. Each match still
counts separately, including parallel edges. The plan requires a single
well-represented label per node binding (at least 512 estimated nodes);
additional, different labels on the same binding keep the existing
fixed-cycle plan. No indexes or PostgreSQL join settings change.

On the same loaded LSQB SF0.1 graph in a PostgreSQL 18.7 Apple Container
VM (2 CPUs, 4 GiB), only the pggql build changed. The graph used built-in
indexes, `work_mem` was 4 MB, and JIT and parallel query were off. There
were two warmup and eight measured runs per phase; p95 is the maximum in
each phase (ms).

| Case | Old 1 | New 1 | New 2 | Old 2 |
| --- | ---: | ---: | ---: | ---: |
| Q2 | 1,394.724 | 644.759 | 584.360 | 1,376.754 |
| Point lookup | 0.389 | 0.300 | 0.288 | 0.363 |

Q2 p95 fell by 54–58% and every execution returned 82,990. In separate
profiles, shared buffer accesses fell from 4,765,785 to 70,563. The new
plan read and wrote 5,790 temporary blocks each at 4 MB. These are
pggql-only measurements; AGE and Neo4j were not rerun.

#### Why the shared leaf scan remains the default

An experimental build batched qualified middle endpoint IDs and used the
existing endpoint index to fetch leaf edges. On a fresh pinned SF0.1 load,
with the PostgreSQL 18.7 settings above, all Q2 executions still returned
82,990. In a focused repeat with four warmups and 36 samples per phase,
the p95 went from 484.877–491.622 ms in the baseline to 448.303–449.687 ms
in the experiment (7.5–8.5% lower). The shared leaf input fell from
387,926 to 128,377 rows, but total shared-buffer accesses barely changed
and the plan performed more shared-buffer reads.

In two mixed runs with Q2, Q4, Q5, both BI queries and a point lookup,
`forum_replies` median was 7–15% slower with the experiment in both
phase orders. Q2's focused gain did not justify the mixed-workload cost,
so the experiment was removed. These were pggql-only measurements.

#### Counting fixed-chain prefixes

For an eligible directed, fixed-length chain of at least four hops that
allows element reuse and returns only `COUNT(*)`, pggql combines prefixes
reaching the same node ID and propagates their multiplicities instead of
enumerating complete paths. Each parallel edge still contributes
separately, and node and edge label checks still apply. Label statistics
estimate which direction has more prefixes converging at an intermediate
node before another broad hop. Rare labels, extra predicates, restrictions
that need witness identities (such as `DIFFERENT EDGES`), and active
row-level security keep the ordinary plan. No extra index or opt-in
setting is needed.

On the same loaded SF0.1 graph (PostgreSQL 18.7, 2 CPUs, 4 GiB, built-in
indexes only, `work_mem=4MB`, default join settings, JIT and parallel query
off), the previous native Q1 plan hit the 30-second timeout in both attempts.
The new plan returned the expected 8,773,828 on every attempt. After three
warmups, 24 measured executions gave a median of 461.895 ms and p95 of
512.752 ms.
Interleaved with Q2/Q4/Q5, both BI queries, and a point lookup, Q1 p95 was
461.710 ms over 12 samples. In the separate old → new → new → old
control-only comparison (three warmups and 12 samples per phase), the
same six controls returned exact results; paired median differences were
within 4% for the graph scans and 0.02 ms for the point lookup.

A separate Q1 profile recorded about 1.56 million shared-buffer accesses
and 1,017 reads and 1,021 writes of temporary blocks. The before/after
measurement is pggql-only.

In a fresh three-engine run with `--queries q1 --warmup 3 --samples 24`
and no pggql index or join overrides, all three engines matched the
expected count of 8,773,828. Each Apple Container VM had 2 CPUs and 4 GiB.

| LSQB SF0.1 Q1 | Median (ms) | p95 (ms) |
| --- | ---: | ---: |
| pggql on PostgreSQL 18.7 | 508.192 | 534.110 |
| AGE 1.8.0 on PostgreSQL 18.7 | 5,359.770 | 5,530.286 |
| Neo4j 5.26.33 | 338.656 | 353.619 |

## BI-style graph aggregation

```sh
make bench-analytics MEMORY=4g
make bench-analytics LSQB_SCALE=example MEMORY=4g
```

This separate suite reuses the checked LSQB projected-FK graph and indexes.
It does not run official LDBC BI, LSQB, or SNB Interactive queries. It
compares native GQL with AGE and Neo4j Cypher without changing the default
LSQB suite or the extension's settings.

| Case | Group and counts | Result order |
| --- | --- | --- |
| `country_membership` | Per country, forum membership paths through people and cities, and distinct people on those paths | Country ID |
| `forum_replies` | Per forum, direct replies to its posts and distinct posts receiving those replies; comment-to-comment replies are excluded | Top 20 by path count descending, then forum ID ascending |

The IDs are the same deterministic fixture IDs (`sid`) in all engines.
The Python oracle computes multiplicities from the source CSV relationships
and counts unique entity IDs separately; it does not execute the queries.
The runner checks the graph counts and the full ordered result (all rows
for the country case and all returned top-20 rows for the forum case) before
emitting timings. Loading and result checks are untimed. The defaults are
2 CPUs, two warmup rounds, six measured rounds, and a 30-second per-query
limit. Use `--suite analytics` with `tools/bench-lsqb.py` to select cases or
reuse a local `--archive`.

All three engines matched the oracle on both fixtures. SF0.1 returned 96
country groups and 20 ranked forums. The initial result below uses the
benchmark-only pggql covering indexes and gives median / nearest-rank p95
in ms on one shared host, with 2 CPUs and 4 GiB per VM,
default PostgreSQL join settings and 4 MB `work_mem`. Engine versions are
PostgreSQL 18.7 with pg_gql 0.1.0 or AGE 1.8.0, and Neo4j 5.26.33.

| SF0.1 case | pggql | AGE | Neo4j |
| --- | ---: | ---: | ---: |
| `country_membership` | 645.922 / 653.060 | 538.762 / 558.818 | 33.356 / 47.026 |
| `forum_replies` | 411.172 / 424.351 | 143.618 / 150.727 | 48.029 / 51.786 |

In a separate untimed pggql profile, the country join estimated one row
and produced 273,866; the forum join estimated 752 and produced 107,461.
In both cases, repeated index probes drove most buffer accesses and
the pre-aggregation sorts spilled. The final top-20 sort stayed in
memory (27 kB). The profile isolates the expensive part before
ranking, rather than attributing the gap to the top-20 operation.

### Isolating join choice from sort memory

A pggql-only run on one loaded SF0.1 fixture changed `enable_nestloop` and
`work_mem` independently under the same VM limits. Merge and hash joins
remained enabled. The order was A → B → C → D → D → C → B → A, with two warmup and six measured
rounds per phase. Both ordered result sets and a fixed node lookup matched
their oracles on every execution. The table gives the two phase p95s in
execution order for each setting (ms).

| Setting | Nested loops | `work_mem` | `country_membership` | `forum_replies` |
| --- | --- | ---: | ---: | ---: |
| A | Enabled | 4 MB | 700.706 / 646.472 | 473.478 / 413.008 |
| B | Discouraged | 4 MB | 497.593 / 480.230 | 332.388 / 330.637 |
| C | Discouraged | 32 MB | 453.764 / 477.299 | 299.516 / 317.272 |
| D | Enabled | 32 MB | 646.833 / 652.511 | 452.300 / 398.353 |

At 4 MB, discouraging loops cut the country p95 by 26–29% and the forum
p95 by 20–30%. Shared-buffer accesses fell from about 3.30 million to
40,400 for the country query and from 1.65 million to 31,600 for the forum
query, even though the new joins spilled at 4 MB. Raising `work_mem` to
32 MB eliminated temporary I/O in the profiles, but with loops enabled
the country p95 ranged from 8% lower to 1% higher. The combined
settings did not produce a reproducible regression in the point lookup.

To repeat individual cells, use `LSQB_PGGQL_JOIN_MODE=default` or
`no-nestloop` with `LSQB_PGGQL_WORK_MEM_MB=4` or `32`. For example:

```sh
make bench-analytics MEMORY=4g LSQB_PGGQL_JOIN_MODE=no-nestloop LSQB_PGGQL_WORK_MEM_MB=32
```

The direct runner flag is `--pggql-work-mem-mb`. It applies only to
pggql's benchmark read session, after the join mode's default memory
setting. `work_mem` is a base allowance per operation, not per
connection; hash operations can apply a multiplier. These results do
not justify changing the server default.

### SQL prototype: count leaf edges before joining

With normal join settings and 4 MB `work_mem`, a separate ABBA compared
the emitted SQL with a rewrite that counts matching leaf edges per
person or post before joining the rest of the pattern. It retained
label checks, `COUNT(DISTINCT ...)`, and the materialization that keeps
strict property casts above all match joins. All ordered rows matched the
oracle. The country p95 went from 643.763–653.060 ms to 96.461–99.153 ms
(about 85% lower); the input to final grouping fell from 273,866 to
1,691 rows with no temporary I/O. The forum p95 dropped from
409.274–416.492 ms to 329.939–332.430 ms (19–20%), but the rewrite still
spilled. These SQL prototype timings are separate from the native
measurements below.

### Native GQL: automatic leaf aggregation

The alternative plan applies to a single directed, fixed two- or
three-edge walk without predicates or input paging. The query must group
explicitly by one endpoint's `BIGINT` property and return that key,
`COUNT(*)`, and `COUNT(DISTINCT ...)` of the node next to the opposite
endpoint. The edge at that opposite endpoint must specify a single
label, as must the other edge in a two-edge walk. The plan checks leaf
labels before counting, sums those counts per group, and keeps the
strict-cast barrier and final ordering and paging. Other query shapes,
active row-level security, and roles without table-level
read privileges use the ordinary plan.
The engine chooses it by default when ordinary `ANALYZE` statistics for the
edge labels and neighboring node suggest that preaggregation will serve a
broad join. Small inputs, missing statistics, complex label filters, and rare node labels
keep the ordinary plan. Use `pg_gql.enable_fixed_leaf_count = off` or the
runner's `--pggql-fixed-leaf-count off` for comparisons.

Before automatic adoption, the initial three-edge-only implementation
was measured in one loaded SF0.1 VM
with default joins, 4 MB `work_mem`, JIT off, and no parallel workers.
Only this flag changed (`off → on → on → off`). Each phase had two
warmup and six measured rounds. All 96 results matched their oracles,
including both ordered aggregations and a fixed node lookup. The table
gives the two phase p95s in execution order for each setting (ms).

| Case | Off | On |
| --- | ---: | ---: |
| `country_membership` | 701.869 / 653.305 | 109.567 / 108.496 |
| `forum_replies` | 448.198 / 430.037 | 456.499 / 444.471 |
| Fixed node lookup | 0.265 / 0.212 | 0.237 / 0.215 |

Country p95 fell by 83–85%. In the untimed native profile, input to the
final grouping fell from 273,866 to 1,691 rows, shared-buffer accesses
fell from 3.30 million to about 31,900, and temporary I/O disappeared.
The forum and lookup controls kept their original plans, and a
country query with an explicit endpoint predicate also used the fallback.

#### Two-edge forum ranking

For two hops, the engine also groups endpoint pairs when a usable
non-partial B-tree index already leads with the edge label and covers both
endpoints. Before the batched endpoint plan below, omitting that index
left only leaf aggregation. When grouping
endpoint pairs, it first counts replies by post, then sums those
weights by `(forum ID, post ID)` before looking up the remaining node
labels. Parallel edges on either side still contribute to the path count.
Distinct posts are counted across the final property group, not separately
per forum ID, so forums with the same property value may share a post.
Strict property casts still run only after a complete match.

A separate SF0.1 run used the same settings and phase order. All 128
results matched their oracles. Phase p95s are in ms:

| Case | Off | On |
| --- | ---: | ---: |
| `forum_replies` | 435.273 / 428.388 | 229.186 / 223.801 |
| `country_membership` | 671.225 / 691.084 | 109.342 / 104.804 |
| Single-forum ranking with an endpoint predicate | 3.591 / 3.669 | 3.646 / 3.607 |
| Fixed node lookup | 0.200 / 0.248 | 0.190 / 0.177 |

Forum p95 fell by 46.5–48.6%. In the native profile, post index probes
fell from 172,438 to 20,916, inputs to final grouping fell from 107,461
to 20,916, and shared-buffer accesses fell from 1.65 million to about
106,000. The pre-aggregation sort no longer spilled, but the hash join
that validates reply-source labels still used temporary I/O. The two
selective controls used their original plans.

#### Default performance without additional indexes

On the same loaded SF0.1 fixture, the two benchmark-only label-leading
indexes were temporarily removed, leaving only the indexes created with the
graph. PostgreSQL 18.7 ran in a 2-CPU, 4-GiB Apple Container guest, with
default join settings, 4 MB `work_mem`, JIT off, and no parallel workers.
Phases were `off → default → default → off`, with two warmups and six
measured runs per phase. The table shows each phase's p95 in ms (the
maximum of six). Q2's disabled side
instead shows two earlier attempts on the same fixture and index layout,
each capped at 30 seconds.

| Case | Disabled | Default |
| --- | ---: | ---: |
| LSQB `q2` | Both attempts timed out at 30 s | 1,853.129 / 1,863.891 |
| `country_membership` | 1,248.400 / 1,271.533 | 498.025 / 516.211 |
| `forum_replies` | 805.486 / 804.882 | 695.504 / 646.227 |

Q2 returned the expected count of 82,990, and both BI-style results matched
their ordered oracles. The fixed node lookup and the country query with an
explicit endpoint ID used the ordinary plan. Rare node-label controls also
use the ordinary plan. Grouping endpoint pairs did not help the two-hop
query without extra indexes, so this run used leaf aggregation alone
on the built-in index layout.

#### Native tuple decoding on the default index layout

Native slots now borrow inline, one-byte-header datums from the physical
tuple rather than allocating and copying them on every scan. Four-byte and
external datums still use aligned copies. This changes neither the on-disk
format nor the indexes or settings needed.

A separate, bulk-loaded copy of the pinned SF0.1 fixture used PostgreSQL
18.7 in a 2-CPU, 4-GiB Apple Container guest with the same settings as above.
Only the decoder changed between baseline, new, new, and baseline phases.
With three warmups and 12 measurements per phase, the p95 of a SQL
`REPLY_OF` edge count fell from 90.10–90.60 to 70.65–73.32 ms, and that of
the `Comment` node count fell from 42.80–43.37 to 36.84–38.71 ms. BI medians
fell in that run, but BI p95s were inconclusive.

A BI-only repeat used three warmups and 24 measurements per phase. All
executions matched the independent ordered oracles. Latencies are in ms:

| Workload | Baseline p50 | New p50 | Baseline p95 | New p95 |
| --- | ---: | ---: | ---: | ---: |
| `country_membership` | 199.766 / 200.851 | 173.591 / 171.856 | 208.695 / 209.623 | 179.693 / 180.377 |
| `forum_replies` | 275.607 / 280.455 | 245.251 / 245.144 | 284.023 / 288.394 | 254.849 / 261.057 |

The paired p95 reductions were about 14% and 9–10%, respectively. These are
pggql-only results on a separately loaded copy, not updates to the matched
three-engine comparison.

#### Selective tail in a three-hop grouped count

With the built-in indexes, a three-hop leaf count can materialize the two
hops on the grouped endpoint's side before joining the weighted leaf. The
planner requires a much smaller grouped endpoint and low estimated fanout
on that side. PostgreSQL still chooses the scans and joins for those hops.
No additional index or setting is needed.

On a fresh load of the pinned SF0.1 fixture, PostgreSQL 18.7 ran with the
same 2 CPUs, 4 GiB and query settings as above. In `baseline → new → new →
baseline` order, each phase used three warmups and 24 measured executions.
All ordered results matched their independent oracles. Latencies are in ms:

| Workload | Baseline p50 | New p50 | Baseline p95 | New p95 |
| --- | ---: | ---: | ---: | ---: |
| `country_membership` | 168.692 / 168.649 | 139.942 / 139.747 | 184.264 / 177.851 | 152.726 / 151.093 |
| `forum_replies` (unchanged plan) | 238.716 / 236.804 | 238.786 / 236.847 | 254.261 / 249.923 | 259.784 / 251.431 |
| Country count restricted to one endpoint ID (unchanged plan) | 111.647 / 110.984 | 110.749 / 110.965 | 124.668 / 122.901 | 119.117 / 119.578 |

Country p95 fell by 15–17%. In separate execution plans, the middle
edge switched from outgoing probes rejecting about 107 rows per probe
to incoming probes with no label rejects on this fixture. Shared-buffer
accesses in the grouped query fell from 153,007 to 42,673. This was a
pggql-only before/after test.

#### Batched endpoint probes in a two-hop grouped count

With an endpoint-leading B-tree, eligible two-hop leaf counts can probe
the other edge in sorted batches of at most 16,384 middle IDs, then fetch
each distinct grouped endpoint once. The planner uses label statistics
to select this shape when many middle nodes are expected to share the
grouped endpoints and estimated edge fanout is limited. Every edge and
node still qualifies under the statement snapshot, and parallel edges
retain their multiplicity. No additional index or configuration is needed.

On a fresh pinned SF0.1 load under the same PostgreSQL 18.7 guest and
query settings, each phase of `baseline → new → new → baseline` used
three warmups and 24 measured runs. All ordered results matched their
independent oracles. Latencies are in ms:

| Workload | Baseline p50 | New p50 | Baseline p95 | New p95 |
| --- | ---: | ---: | ---: | ---: |
| `forum_replies` | 237.317 / 237.656 | 203.873 / 201.430 | 245.989 / 247.485 | 216.547 / 213.581 |
| `country_membership` (unchanged plan) | 139.851 / 138.156 | 137.947 / 136.493 | 146.629 / 141.823 | 149.025 / 144.356 |
| Forum count restricted to one endpoint ID (unchanged plan) | 3.184 / 3.180 | 3.188 / 3.157 | 3.320 / 3.298 | 3.409 / 3.556 |

Forum p95 fell by 12–14%. In separate execution plans, the container-edge
index searches fell from 20,916 to 540 and shared-buffer accesses in the
ranking fell from 136,778 to 34,630. Reply-source validation still used
the same temporary I/O. Only pggql was remeasured.

#### Less work per batched endpoint

When the node table has only its ordinary ID primary key and no
inheritance children, the batched plan tests a single requested node
label with scalar membership (`label = ANY(labels)`). The grouped leaf
counts joined to that primary key already yield one row per middle ID,
so batching can use those rows without deduplicating them again. Label
expressions keep their existing evaluation, and additional node indexes
keep the original SQL so PostgreSQL can still use a label index.

On the same pinned SF0.1 load within each before/after pair, a PostgreSQL
18.7 guest (2 CPUs, 4 GiB) used only built-in indexes, default joins,
`work_mem=4MB`, and no JIT or parallel query. In each phase of
`new → old → old → new`, there were three warmups and 24 focused samples
or 20 mixed samples. All results matched the oracles.

| `forum_replies` p95 (ms) | Old 1 | New 1 | Old 2 | New 2 |
| --- | ---: | ---: | ---: | ---: |
| Focused | 229.881 | 202.843 | 229.178 | 209.010 |
| Mixed | 268.474 | 255.695 | 268.454 | 252.333 |

Forum p95 fell by 9–12% focused and 5–6% mixed. The mixed controls
(Q1/Q2/Q4/Q5, country aggregation, the forum query restricted to one ID,
and a point lookup) kept their results; p95 differences were within 4%.
The forum profile still read and wrote 841 temporary blocks each.
These measurements compare pggql builds only.

#### Reference: with benchmark-only indexes

Keeping the two benchmark indexes in the same procedure let the two-hop
query also group endpoint pairs. The disabled Q2 values are two earlier
attempts, not p95s; the other values are phase p95s as above (ms).
These indexes are not created by default.

| Case | Disabled | Default |
| --- | ---: | ---: |
| LSQB `q2` | 23,248.891 / 22,635.911 (earlier attempts) | 873.719 / 898.906 |
| `country_membership` | 709.266 / 721.373 | 107.495 / 111.808 |
| `forum_replies` | 484.051 / 448.608 | 238.870 / 262.413 |

The two controls that kept the ordinary plan were rerun with 60 measured
samples per setting. With built-in indexes, point lookup p95 went from
0.321 to 0.297 ms and endpoint-filtered grouping from 158.803 to
153.149 ms. With the benchmark indexes, those values went from 0.316 to
0.349 ms and from 140.769 to 142.885 ms, respectively.

## Synthetic read-pattern benchmark

```sh
make bench-patterns
make bench-patterns PATTERN_WIDTH=48
```

Requires Python 3.9+; no dataset download is needed. The same deterministic
CSV fixture is loaded into each disposable, networkless VM. It has 64
disjoint groups, each with a root, a layer of intermediate vertices, and
a layer of leaves. `PATTERN_WIDTH` (default 16, range 8–64) sets the size
of each layer. Roots have a parallel outgoing edge, intermediates share
leaves, and some leaves link back to the root. Four roots exercise
different intermediate out-degrees (`floor(width / 4)` through
`floor(width / 4) + 3`).

| Case | Query |
| --- | --- |
| `fixed` | Two fixed outgoing hops, returning the leaf ID per match |
| `selective` | Same two hops, constrained to one reachable leaf |
| `wide` | Same matches as `fixed`, adding a 1 KiB text property to each row |
| `fork` | Ordered pairs of distinct leaves from the same intermediate |
| `cycle` | Two fixed hops, then one edge closing the cycle at the root |
| `bounded` | One or two hops on `LINK`, returning the reached vertex IDs |
| `segmented` | One or two `LINK` hops, then one `CLOSE` edge to the root |
| `distinct` | The `fixed` leaf IDs with duplicates removed |
| `topn` | Top eight leaves by match count, breaking ties by leaf ID |

An adjacency-list oracle checks full results as multisets (including
parallel-edge multiplicity) and checks `topn` in order. `PATTERN_WARMUP`
and `PATTERN_SAMPLES` default to 10 and 30 rounds. Every round executes
each case for all four roots. Only validated runs emit
`sample,engine,workload,parameter,round,milliseconds` rows; comment lines
record fixture hashes, counts, and engine versions and image digests.
As with SNB, the numbers are warm client-observed latencies with RLS off.
PostgreSQL and AGE use pre-resolved root IDs and psql over a Unix socket;
Neo4j uses an indexed root lookup and the Java driver over Bolt. Loading,
ID mapping and result verification are untimed. This is a diagnostic
pattern matrix, not a standardized benchmark.

On the same Apple M4 Max host and engine versions as the SNB comparison, with
2 CPUs and 2 GiB per VM, each case matched the oracle on all four inputs
at both widths. Width 16 has 2,112 vertices and 6,976 edges; width 48
has 6,208 vertices and 45,376 edges. Values are median / nearest-rank p95
in ms over 120 samples per case, width, and engine.

| Width | Case | pggql | AGE | Neo4j |
| ---: | --- | ---: | ---: | ---: |
| 16 | `fixed` | 0.338 / 0.373 | 0.265 / 0.297 | 0.661 / 2.389 |
| 16 | `selective` | 0.227 / 0.249 | 0.181 / 0.205 | 0.567 / 0.995 |
| 16 | `wide` | 0.377 / 0.404 | 0.376 / 0.423 | 0.853 / 2.579 |
| 16 | `fork` | 1.357 / 1.691 | 1.269 / 1.610 | 1.091 / 2.594 |
| 16 | `cycle` | 0.502 / 0.550 | 0.464 / 0.502 | 0.576 / 1.202 |
| 16 | `bounded` | 0.331 / 0.373 | 0.184 / 0.218 | 0.707 / 1.932 |
| 16 | `segmented` | 0.750 / 0.823 | 0.198 / 0.237 | 0.611 / 1.327 |
| 16 | `distinct` | 0.336 / 0.360 | 0.274 / 0.299 | 0.583 / 1.326 |
| 16 | `topn` | 0.366 / 0.400 | 0.328 / 0.360 | 0.611 / 1.044 |
| 48 | `fixed` | 0.919 / 0.996 | 0.677 / 0.737 | 1.205 / 2.509 |
| 48 | `selective` | 0.246 / 0.274 | 0.196 / 0.234 | 0.923 / 2.228 |
| 48 | `wide` | 1.123 / 1.254 | 1.290 / 1.440 | 1.518 / 4.675 |
| 48 | `fork` | 11.000 / 13.109 | 10.425 / 12.794 | 7.016 / 11.514 |
| 48 | `cycle` | 0.790 / 0.851 | 0.634 / 0.687 | 0.774 / 1.639 |
| 48 | `bounded` | 1.190 / 1.290 | 0.671 / 0.735 | 1.218 / 2.032 |
| 48 | `segmented` | 2.838 / 3.162 | 0.456 / 0.499 | 0.851 / 1.732 |
| 48 | `distinct` | 0.898 / 0.974 | 0.683 / 0.758 | 0.728 / 3.048 |
| 48 | `topn` | 0.986 / 1.074 | 0.746 / 0.807 | 0.731 / 2.712 |

`segmented` and `cycle` return the same multiset on this fixture: only
leaves have a `CLOSE` edge. On the highest-degree width-48 input, a separate
nested `EXPLAIN ANALYZE` showed that pggql's `cycle` starts from 12 incoming
`CLOSE` edges. `segmented` instead produces 1,935 recursive states, including
term advances, to return the same 183 rows. The inner plans recorded 1,558
and 4,875 shared buffer hits, respectively. `fork` takes longer in absolute
terms at this width, but returns 6,468–10,290 rows per input and is close to
AGE. This makes segmented traversal the first engine optimization target
from this matrix.

In a separate matched pggql diagnostic at width 48 (20 warmup and 60 measured
rounds), reversing the same cycle to
`MATCH TRAIL (a:Vertex)<-[:CLOSE]-(c:Vertex)<-[:LINK]-{1,2}(a)` preserved the
result multiset on all four inputs and reduced median / p95 from
**2.835 / 3.096 ms** to **1.176 / 1.270 ms**. Starting from the selective
`CLOSE` step motivated [automatic reversal for eligible bounded cycles](phase_2d_shortest_en.md#bounded-cycle-traversal-order).

With the same benchmark query, a matched pggql run before and after the
planner change used 20 warmup and 60 measured rounds (240 samples per case
and width). At width 48, `segmented` improved from **2.862 / 3.378 ms** to
**1.298 / 1.567 ms** (54% lower p95). For the highest-degree input, the
recursive state count fell from 1,935 to 571 for the same 183 rows. At width
16, where the original direction was retained, it measured
**0.747 / 0.830 ms** before and
**0.743 / 0.857 ms** after. No pggql control case regressed by more than
the larger of 10% or 0.10 ms at p95. A repeat at width 48 with the final
build measured **2.835 / 3.117 ms** before and **1.281 / 1.398 ms** after.

## Concurrent graph transaction benchmark

```sh
make bench-transactions
```

Each engine/workload/connection count runs in a fresh networkless ARM64 VM.
The benchmark starts with eight independent groups; each root has one
current item and one fixed tag. In one transaction a writer inserts the
next item and its edge, increments the root's revision, and detaches and
deletes the previous item. The application uses native GQL or Cypher, not
SQL DML. Each writer owns a different root. Mixed workloads run exactly
one write and three read transactions per four, even at one connection.
Readers traverse the fixed tag edge of an active root. They share the
database with writers but do not require a stronger isolation model than
the engines' defaults. These cases do not measure same-key writer
contention, large graphs, or snapshot equivalence across engines.

The Java client reuses one session per worker and sends transactions
back-to-back. `TX_WARMUP` and `TX_SAMPLES` default to 120 and 1,200
transactions per connection; both must be multiples of four, with at
least four measured transactions. PostgreSQL uses JDBC over loopback
with `fsync=on`, `synchronous_commit=on` and default autovacuum; Neo4j uses
the bundled Bolt driver and default transaction durability. JDBC, Bolt
and their JVMs are part of the end-to-end results, not controlled away.
The runner records overall and write-only committed TPS, and nearest-rank
p95/p99 for read and write transactions, individual statements and
commit. Setup, warmup and final verification are untimed. No retries are
issued; a failed or unconfirmed transaction aborts the case rather than
being counted as a commit.

The oracle checks affected rows during writes, and after commit checks
the exact current item IDs, all revisions, endpoints, and node and edge
counts, including inactive roots. The pggql-only `rls` case reruns the
mixed workload under a non-owner subject to policies on both tables. It
checks that a hidden group stays invisible and unchanged, and separately
holds a `REPEATABLE READ` snapshot over another connection's commit to
verify that the reader sees the old version until it opens a new
transaction. The pggql-only diagnostics report the cluster WAL LSN
delta, logged heavyweight-lock waits crossing 50 ms, relation sizes and
estimated tuple counts before and after a manual `VACUUM (ANALYZE)`.
The WAL delta can include background activity, and a zero lock-wait
count does not rule out shorter waits or lightweight locks. These
diagnostic counters are not cross-engine comparisons.

On the Apple M4 Max with 2 CPUs and 2 GiB per VM, PostgreSQL 18.7
(`pg_gql` 0.1.0, AGE 1.8.0) and Neo4j Community 5.26.33 completed
all 18 comparison cases and three pggql-only controls. Each table cell
shows total committed TPS / write-transaction p95 / p99 (ms).
In mixed cases, committed write TPS is one quarter of total TPS.

| Workload | Sessions | pggql | AGE | Neo4j |
| --- | ---: | ---: | ---: | ---: |
| Write-only | 1 | 1,290 / 0.900 / 1.495 | 292 / 3.699 / 4.282 | 444 / 5.626 / 9.207 |
| Write-only | 4 | 2,065 / 2.768 / 28.465 | 515 / 32.309 / 38.742 | 1,104 / 9.914 / 31.391 |
| Write-only | 8 | 1,736 / 6.909 / 36.333 | 508 / 45.154 / 50.985 | 1,556 / 24.320 / 37.693 |
| Mixed | 1 | 3,367 / 0.906 / 1.925 | 1,044 / 4.012 / 4.333 | 663 / 6.736 / 9.771 |
| Mixed | 4 | 5,476 / 2.890 / 28.291 | 1,886 / 32.733 / 39.924 | 1,610 / 26.863 / 38.262 |
| Mixed | 8 | 5,777 / 6.586 / 35.749 | 1,913 / 43.734 / 48.904 | 2,132 / 36.832 / 44.902 |

At eight connections, pggql's mixed read-transaction p95/p99 was
1.196/3.532 ms; the separate RLS case recorded 5,598 total TPS and
1.217/3.651 ms. This case verifies behavior, not an isolated measurement
of policy overhead. The eight-connection pggql write-only case logged
22.77 MB of WAL for 9,600 measured commits (about 2.37 kB per commit)
and no heavyweight-lock waits above 50 ms. Manual vacuum cleared the
estimated dead tuples but left about 21,000 live rows each in `_ids`
and `_adj_delta`, including warmup writes; vacuum does not replace
adjacency compaction. Insert and update p99 were 30.988 and 28.863 ms,
versus 12.497 ms for commit. In a separate pggql write-only repeat,
throughput again fell from four to eight connections (2,047 to 1,569 TPS);
eight-connection transaction p99 was 38.278 ms.

### Diagnosing saturated pggql writes

After building the benchmark images, run the same pggql case without
instrumentation for throughput and latency, then repeat with `--profile`.
Compare different CPU allocations in separate VMs; do not run them in
parallel on the same host.

```sh
python3 tools/bench-transactions.py pggql-transaction:pg18 unused unused 2 2g \
  --engines pggql --workloads write --clients 4 8 --warmup 480 --samples 2400
python3 tools/bench-transactions.py pggql-transaction:pg18 unused unused 2 2g \
  --engines pggql --workloads write --clients 4 8 --warmup 480 --samples 2400 --profile
```

In the opt-in pass, Linux cgroup counters cover the whole workload,
including the client. A separate connection polls worker wait state about
every 10 ms; counts are samples, not wait duration, and `active/none`
can include a worker waiting to be scheduled. `pg_stat_statements` reports
execution means for INSERT, SET and DETACH DELETE and the most expensive
nested statements, including the ID-registry check even when it is cheap.
Nested times and WAL can overlap with their parent
statement; do not add them up. PG18 `pg_stat_io` supplies client-backend
WAL write and sync totals, not per-commit latency. Use client-observed
commit p95/p99 for the latter. Quota and wait sampling, nested statement
tracking and I/O timing can perturb the run; use the uninstrumented run
for headline performance.

On Debian 12 (Linux 6.18.56, ARM64) with PostgreSQL 18.7, the original
eight-writer case used 480 warmup and 2,400 measured transactions per
connection. Raising the CPU quota reduced the tails without changing the
engine, fixture, or durability:

| CPU quota | Committed TPS | Write p95 (ms) | Write p99 (ms) | Throttled periods in separate profile |
| ---: | ---: | ---: | ---: | ---: |
| 2 | 1,068–1,139 | 33.089–34.891 | 39.829–41.496 | 186 / 187 |
| 4 | 2,136–2,302 | 6.040–7.066 | 17.038–17.995 | 93 / 95 |
| 8 | 3,435 | 3.165 | 3.481 | 0 / 55 |

Part of the earlier four-vs-eight difference was write volume. With both
cases held to 3,840 warmup and 19,200 measured commits in total, a four-CPU
quota yielded 1,874 TPS with four writers versus 2,136–2,302 with eight.
At an eight-CPU quota the equal-volume comparison was 1,919 versus
3,435 TPS.

With eight CPUs and no throttling, the profile still showed INSERT at
1.563 ms on average, versus 0.086 ms for SET and 0.149 ms for DETACH DELETE.
The nested PostgreSQL foreign-key lookup on `_ids` took 0.608 ms twice
per transaction; the adjacency delta upsert took 0.010 ms per call.
An `auto_explain` probe in one persistent backend showed why: the cached
foreign-key plan kept a sequential scan chosen for the tiny table after
the registry reached 46,118 rows. It discarded 46,117 rows, hit 341
shared buffers, and took 1.379 ms. Refreshing only `_ids` statistics
made the same lookup use its existing index (four buffer hits, 0.002 ms).
No locks, constraints, or durability settings were changed.

In the matched A/B, `--analyze-ids` ran one `ANALYZE tx_bench._ids` after
warmup, on the same live worker sessions, in a separate connection.
It took 3.3–3.8 ms outside the timed interval. Two uninstrumented runs
per setting at each quota compared 19,200 verified commits per run:

| CPU quota | Committed TPS, before → after | Write p95 (ms), before → after | Write p99 (ms), before → after |
| ---: | ---: | ---: | ---: |
| 2 | 1,092–1,155 → 2,689–2,838 | 33.121–34.446 → 3.201–3.541 | 40.162–41.189 → 33.333–33.716 |
| 4 | 2,137–2,428 → 5,764–5,856 | 5.372–7.383 → 1.913–1.925 | 17.220–18.001 → 7.186–8.693 |

This earlier A/B tested a manual maintenance step, not a write-path
change or a recommendation to analyze on every transaction.

A longer diagnostic run on PG18.7 (4 CPU, 4 GiB, eight persistent writers)
kept the benchmark's initial manual analysis at 40 registry rows but did
not analyze again during the timed phase. The first automatic VACUUM and
ANALYZE occurred 57.2–61.3 seconds into the observation, with an estimated
125,740 registry rows. Just before that pass the run was at about 589 commits/s
and the foreign-key check averaged 889 shared buffers per call. In the
first full observation interval after the pass the same connections
reached about 5,562 commits/s and 4.9 shared buffers per call. A second
automatic pass left the per-call buffer cost near five. The fixture
verified all 576,000 measured commits. These are diagnostic intervals,
not uninstrumented headline throughput.

In a separate idle-then-burst probe, the foreign-key check used a
sequential scan after ordinary autoanalyze at 80 registry rows. A registry with
`autovacuum_analyze_threshold = 1000` remained unanalyzed and used its
existing index. After both registries grew to 1,030 rows, both were
automatically analyzed and used index scans without manual maintenance.
New graphs now set this threshold on `_ids` only; a manual analysis of
a tiny registry, as in the standard benchmark setup above, is not
prevented by the threshold.

Uninstrumented write runs reproduced the observed 80-row starting
states by analyzing only the old-setting registry before warmup. Two
ABBA sequences used the same eight writers, 480 warmup transactions
per writer and 19,200 verified measured commits per run. The second
sequence synchronized the workers' first eight warmup writes. Two
additional pairs started with either no registry statistics or
current statistics at 2,080 rows.

| Registry at startup | Old → new committed TPS | Old → new write p95 (ms) |
| --- | ---: | ---: |
| 80 rows, idle-then-burst states | 3,067–5,930 → 5,733–5,836 | 1.885–2.802 → 1.948–1.955 |
| 80 rows, neither analyzed | 5,710 → 5,902 | 1.948 → 1.917 |
| 2,080 rows, both analyzed | 5,700 → 5,803 | 1.983 → 1.958 |

Only one of the four old-setting idle-then-burst runs was slow; this
change protects against that startup failure mode, not a general
increase in steady-state throughput. All 12 runs recorded about
2,371–2,374 WAL bytes per commit and no heavyweight-lock waits of 50 ms
or longer. No indexes, constraints or durability settings changed.

### Write cost of covering edge indexes

`TX_PGGQL_EDGE_INDEXES=covering-paths` adds the two SNB covering-path
indexes to the pggql transaction fixture only. It does not change
the graph schema by default or index the AGE and Neo4j fixtures.
To repeat the pggql-only comparison with the transaction image:

```sh
for indexes in off covering-paths covering-paths off; do
  python3 tools/bench-transactions.py pggql-transaction:pg18 unused unused 4 2g \
    --engines pggql --workloads write --clients 1 8 --warmup 800 --samples 4800 \
    --analyze-ids --pggql-edge-indexes "$indexes" || break
done
```

Each run used a fresh ARM64 PostgreSQL 18.7 VM with four CPUs and 2 GiB,
with `fsync`, `synchronous_commit`, and `full_page_writes` enabled.
Both settings analyzed `_ids` after warmup, outside measurement.
All 172,800 measured commits and their final graph states were verified.
The table gives ranges across the two runs per setting; WAL is
the cluster-level LSN difference divided by measured commits.

| Writers | Indexes | Committed TPS | Transaction p95 / p99 (ms) | WAL bytes/commit |
| ---: | --- | ---: | ---: | ---: |
| 1 | Off | 1,477–1,533 | 0.763–0.811 / 0.885–0.916 | 2,365 |
| 1 | Covering paths | 1,518–1,540 | 0.769–0.772 / 0.882–0.908 | 2,568 |
| 8 | Off | 5,371–5,426 | 2.074–2.119 / 7.954–8.450 | 2,372 |
| 8 | Covering paths | 5,362–5,391 | 2.105–2.123 / 7.526–7.558 | 2,575 |

WAL grew by about 202 bytes per commit (8.5%); the throughput ranges
overlapped at both concurrency levels. The two extra indexes occupied
0.65 MiB after vacuum with one writer and 4.94–4.95 MiB with eight.
This workload repeatedly replaces edges while keeping only 16 live edges;
its results do not transfer directly to SF1.

#### Edge replacement on the populated SNB graph

```sh
make image MEMORY=4g
python3 tools/bench-snb-edge-writes.py pggql-dev:pg18
```

This pggql-only diagnostic uses the checksummed SNB Interactive extended
projection, not the official SNB update stream. It loads once and copies
the same PostgreSQL database before each of four consecutive phases
(`off → on → on → off`). A networkless ARM64 VM has four CPUs and 4 GiB.
Four clients use disjoint sets of 2,048 sampled `KNOWS` edges in total.
Each transaction replaces one edge via SQL `DELETE` by ID and
`gql.create_edge`, preserving its orientation and `created` property;
the new edge gets a new ID. An unlogged slot table tracks the IDs without
adding WAL for those bookkeeping updates. Each phase warms every slot
once, then measures eight replacements per slot (16,384 commits).
The runner checks exact replacement counts and edge properties, the live
edge counts, and two inputs each for IS3, IC6, IC8, IC9, and IC13 before
and after the phase. Loading, database copies, index creation, and these
checks are outside the measured interval. Durability is on.

On PostgreSQL 18.7, the SF1 projection had 3,081,746 nodes and 6,001,824
edges, including 180,623 `KNOWS` edges. All 65,536 measured commits passed
verification; no cgroup CPU throttling or OOM events were recorded during
measurement. WAL is the cluster-level LSN difference per commit.

| Phase | Indexes | Committed TPS | Transaction p95 / p99 (ms) | WAL bytes/commit |
| ---: | --- | ---: | ---: | ---: |
| 1 | Off | 10,546 | 0.494 / 0.612 | 1,946 |
| 2 | Covering paths | 9,138 | 0.514 / 0.748 | 2,364 |
| 3 | Covering paths | 10,292 | 0.522 / 0.661 | 2,366 |
| 4 | Off | 11,960 | 0.405 / 0.544 | 1,948 |

The indexes added 661.5 MiB after the replacements and increased WAL
per commit by about 21.5%. Both indexed runs had lower TPS and higher
p95 than both unindexed runs, although the size of the latency and
throughput penalty varied. This samples `KNOWS` replacements only; it
is not a concurrent read/write score or a recommendation to enable the
indexes by default.

#### SNB reads during edge replacement

```sh
python3 tools/bench-snb-edge-writes.py pggql-dev:pg18 --mixed
```

The mixed mode uses the same database cloning and durability settings as the
write-only diagnostic. Two writers offer 1,000 `KNOWS` replacements/s and
commit 56 replacements per slot (114,688 total per phase) after warmup.
Two other clients each run one workload (IC6 or IC13), alternating its first
two inputs for 256 requests per client at a combined target of 4 reads/s.
Read and write arrivals use separate, fixed pgbench seeds. Every read checks
the full ordered result against the independent fixture oracle in the same
statement; a mismatch fails the phase.

The `mixed_latency` rows select requests scheduled in a shared 100-second
window, beginning 0.5 seconds after the last client enters its schedule.
The runner checks completed rates as well as scheduled rates, requires
write commits within 15% of the write target in each second, and rejects
a window if any selected request outlasts a client. The CSV reports
service time (including the read oracle check), schedule lag, and
response time from the scheduled start, with separate rows for each read
input. `mixed_commits` reports whole-phase counts, cluster WAL per write,
and covering-index bytes. Use `--scale 0.1` for a smaller validation run.

The initial SF1 pilot at 32 reads/s was rejected: some unindexed IC6 reads
ran beyond the final write commit. The slower schedule and longer shared
window were applied to both index settings; the rejected pilot is not
part of the comparison.

The SF1 run used PostgreSQL 18.7 and pg_gql 0.1.0 on an Apple Silicon host
(Mac16,9); the guest ran Debian 12.15 and Linux 6.18.56 with 4 CPUs and
4 GiB. All four phases verified 458,752 writes and 2,048 reads. The shared
windows sustained 999.19–999.23 write commits/s, 2.24–2.25 IC6 reads/s,
and 1.99 IC13 reads/s. Each window scheduled 225 IC6 and 199 IC13 reads
(99–113 per input). No cgroup CPU throttling or OOM events were recorded
during measurement. Times below exclude schedule lag.

| Phase | Indexes | Write p95 / p99 (ms) | IC6 p95 / p99 (ms) | IC13 p95 / p99 (ms) | WAL bytes/write |
| ---: | --- | ---: | ---: | ---: | ---: |
| 1 | Off | 0.811 / 1.950 | 386.7 / 416.8 | 42.5 / 47.1 | 2,061 |
| 2 | Covering paths | 1.026 / 2.398 | 39.9 / 41.8 | 9.1 / 11.5 | 2,318 |
| 3 | Covering paths | 0.953 / 2.111 | 368.8 / 393.5 | 8.4 / 10.1 | 2,413 |
| 4 | Off | 0.845 / 2.011 | 403.0 / 415.4 | 40.1 / 46.2 | 2,050 |

IC13 p95 fell about 79% on average and improved on both inputs in both
indexed phases. IC6 improved in both indexed phases, but the gain varied
widely: with schedule lag included, its p95 was 44 ms in one indexed
phase and 1.12 s in the other, versus 1.43–1.49 s unindexed. The indexes
added about 677 MiB and increased cluster WAL per write by about 15%
on average. With only two inputs per read and one fixed offered load,
these results do not measure peak capacity or justify changing the default.

##### IC6 partial covering indexes

```sh
python3 tools/bench-snb-edge-writes.py pggql-dev:pg18 --mixed --edge-indexes ic6-partial
```

This option replaces the two all-edge covering indexes in the indexed
phases with four partial indexes. For each of `KNOWS` and `HAS_TAG`, it
builds `(target) INCLUDE (source, id)` and `(source) INCLUDE (target, id)`
with an equality predicate on that label. It leaves the native GQL query,
the ordinary endpoint indexes, and the default schema unchanged.

In a read-only SF0.1 screening run with eight ordered-oracle inputs and
eight samples per input, the native IC6 p95 went from 5.525 to 3.711 ms.
The nested plan used index-only scans on both `KNOWS` indexes and both
`HAS_TAG` indexes. In a separate SF1 read-only screening run with two
inputs and eight samples per input, native IC6 p95 was 49.590 ms without
extra indexes, 18.572 ms with partial indexes, and 17.497 ms with the
two all-edge indexes. For input 1, the nested plan recorded 26,561 shared
buffer accesses with partial indexes versus 39,368 without. A hybrid GQL+SQL
rewrite was not faster than native GQL at SF1 and was not adopted.

The earlier slow mixed profile used the same endpoint scan as the faster
plan, but one 465 ms execution wrote 618 shared buffers; the incoming
`KNOWS` scan alone accounted for 541. A separate instrumented run
observed `DataFileRead` and `DataFileWrite` waits in the unindexed IC6
backend, but did not reproduce the hundreds-of-milliseconds spike.

The uninstrumented SF1 comparison used the same 100-second windows and
read inputs as the all-edge study. It sustained 999.18–999.23 write
commits/s, 2.25 IC6 reads/s, and 1.99 IC13 reads/s in all four phases,
verifying 458,752 writes and 2,048 ordered read results. No cgroup CPU
throttling or OOM events were recorded. Times exclude schedule lag.

| Phase | Indexes | Write p95 / p99 (ms) | IC6 p95 / p99 (ms) | IC13 p95 / p99 (ms) | WAL bytes/write |
| ---: | --- | ---: | ---: | ---: | ---: |
| 1 | Off | 0.891 / 2.395 | 71.2 / 73.7 | 43.6 / 47.9 | 1,954 |
| 2 | IC6 partial | 1.275 / 2.578 | 39.0 / 42.1 | 8.6 / 10.5 | 2,171 |
| 3 | IC6 partial | 1.502 / 2.645 | 37.7 / 39.9 | 8.9 / 10.0 | 2,166 |
| 4 | Off | 0.964 / 2.413 | 71.0 / 76.8 | 42.3 / 57.7 | 1,955 |

IC6 service p95 fell 46% on average, and the p95 including schedule lag
fell from 93–97 ms to 43–45 ms. Both inputs improved in both indexed
phases. The partial indexes occupied about 82 MiB, compared with 677 MiB
in the separate all-edge run. In the matched partial-index run, WAL per
write rose about 11% and write service p95 about 50%; this is a read/write
trade-off, not a new default. The earlier IC6 spike did not recur in
either unindexed phase, so this comparison does not establish that the
partial indexes eliminate it.

## Bounded shortest-path benchmark

```sh
make bench-shortest
```

The target builds the three images, then runs them sequentially in disposable
ARM64 VMs. It emits `sample,engine,workload,sample_number,milliseconds` rows.
`SHORTEST_WIDTH` (default 16, range 2–24) sets the size of each layer in the
branching fixture. `SHORTEST_WARMUP` and `SHORTEST_SAMPLES` default to 10 and 30
per workload. The benchmark uses
[automatic fixed-endpoint planning](phase_2d_shortest_en.md#fixed-endpoint-breadth-first-search)
by default, without setting either GUC. Use `SHORTEST_BFS=off SHORTEST_LAYER_EXPAND=off` for the
legacy prefix enumerator. The historical results below predate automatic
planning, so `on` then selected the opt-in implementations. Set `IMAGE`,
`AGE_IMAGE`, and `NEO4J_BENCH_IMAGE` to use
separate tags for concurrent worktrees or before/after runs.

All three engines run the same directed fixture and validate the path count
and minimum/maximum length for each case. With the default settings, the graph
has 74 nodes and 793 edges. Each query has specific start and end nodes, follows only
outgoing `LINK` edges, and accepts lengths 1–6. On this acyclic fixture the
engines' different rules on repeated nodes or edges cannot change the results.

| Workload | Expected result |
| --- | --- |
| `chain_any` | One five-hop path along a chain |
| `wide_any` | One of three tied two-hop paths |
| `wide_all` | All three two-hop ties, including paths distinguished by parallel edges |
| `wide_miss` | No path to an isolated endpoint |

In the `wide_*` cases the start also reaches four width-16 layers, but none
of those branches can reach the requested endpoint.

The standard samples are warm, single-client, per-statement elapsed times with one aggregate
result row. They exclude loading and validation. pggql and AGE use reused
psql sessions over Unix sockets, with PostgreSQL 18.7, `fsync=on`, `work_mem=4MB`,
JIT and query parallelism disabled. AGE resolves IDs before timing and uses
its warm backend graph context. pggql filters on graph IDs, checks graph
metadata and plans generated SQL on each call; chunk expansion is off and
`max_states` is one million. Neo4j uses a reused Java driver session over
loopback Bolt, property index seeks for the endpoints, a cached plan,
a 256 MiB heap and a 128 MiB page cache. The current benchmark requires
`USING INDEX SEEK` for both endpoints. These differences matter, especially
below a millisecond: the timings are not ratios for isolated search operators.
The three-engine timings do not cover RLS, cold storage or concurrent load,
and it does not establish a production latency or capacity target.

### PostgreSQL 18.7 baseline with automatic planning

```sh
make bench-shortest SHORTEST_WARMUP=100 SHORTEST_SAMPLES=60
make bench-shortest SHORTEST_WARMUP=100 SHORTEST_SAMPLES=60 SHORTEST_BACKGROUND=100000 SHORTEST_REACHABLE=50000
```

Width 16, Linux ARM64 on Apple M4 Max (macOS 27.2.1, Apple Container 1.7.1),
2 CPUs and 2 GiB per VM. Each cell is median / nearest-rank p95 in ms from
60 samples after 100 warmups per case. These are measurements before the
counted projection change below; pggql and AGE both use PostgreSQL 18.7.

| Fixture | Workload | pggql | Apache AGE 1.8.0 | Neo4j 5.26.33 |
| --- | --- | ---: | ---: | ---: |
| Standard | `chain_any` | 0.356 / 0.411 | 0.057 / 0.071 | 0.796 / 2.312 |
| Standard | `wide_any` | 0.382 / 0.424 | 0.056 / 0.077 | 0.802 / 2.025 |
| Standard | `wide_all` | 0.387 / 0.438 | 0.075 / 0.096 | 0.817 / 1.702 |
| Standard | `wide_miss` | 0.808 / 0.932 | 0.051 / 0.073 | 0.811 / 3.127 |
| 50,000 reachable leaves | `chain_any` | 0.280 / 0.303 | 0.084 / 0.125 | 1.125 / 3.459 |
| 50,000 reachable leaves | `wide_any` | 0.186 / 0.208 | 4.984 / 5.299 | 4.654 / 16.162 |
| 50,000 reachable leaves | `wide_all` | 0.185 / 0.210 | 6.258 / 6.751 | 5.292 / 13.399 |
| 50,000 reachable leaves | `wide_miss` | 0.137 / 0.160 | 4.732 / 5.317 | 4.818 / 16.460 |

AGE is faster on the standard fixture. On all three `wide_*` cases with the
hub, pggql is faster than both comparators: its existing bidirectional
planner can avoid expanding the hub. This does not generalize to other
graph topologies or search shapes.

### Counted projection for shortest-path bags

The pggql-only fixture has two directed five-hop chains on 12 nodes with
`LINK` edges. One has one edge per hop; the other has eight parallel edges
per hop. A fixed-endpoint `MATCH ALL SHORTEST TRAIL p = (a)-[:LINK]->{1,6}(b)`
returns `PATH_LENGTH(p)` on both chains and `EDGE_IDS(p)` separately on the
parallel chain. An outer SQL `count(*)` checks one row or 32,768 rows as
appropriate (`max_rows=32768`, `max_states=1000000`).

| Workload | Reconstruct paths | Count paths and repeat the projected row |
| --- | ---: | ---: |
| One path, `PATH_LENGTH` | 0.284 / 0.345 | 0.287 / 0.341 |
| 32,768 paths, `PATH_LENGTH` | 3.609 / 4.101 | 2.198 / 2.325 |
| 32,768 paths, `EDGE_IDS` | 6.458 / 7.076 | 6.520 / 6.703 |

Each cell is median / p95 in ms, pooled from two runs per build on the
same VM settings, reversing the build order for the second pair. Each run
interleaved the three workloads for 20 warmups and 60 samples per case.
The 32,768-row `PATH_LENGTH` query improved by 39% at the median and 43%
at p95. The other medians moved by about 1%. A separate paired pggql rerun
of the standard and hub fixtures found median changes of at most 0.010 ms
across the eight cases.

Eligible BFS queries count path multiplicity without storing or walking
predecessors when no expression needs the path IDs. They evaluate the
shared filter and projection once per batch, while preserving duplicate
rows and the per-path `max_states` charge. Queries that need path IDs
still reconstruct the paths.

### Results at width 16

Measured on Apple M4 Max (16 logical CPUs, 128 GiB, macOS 27.2.1,
Apple Container 1.7.1) with 2 CPUs and 2 GiB per VM. Each cell reports
median / p95 in ms from 30 samples after 10 warmups; p95 is the nearest-rank
95th percentile. The pggql baseline is from a separate run of the same
fixture and settings, before moving required endpoint predicates ahead
of the shortest-candidate sort. The Neo4j values here and in the original BFS
comparison below predate the seek hints.

| Workload | pggql before | pggql after | Neo4j 5.26.33 | Apache AGE 1.8.0 |
| --- | ---: | ---: | ---: | ---: |
| `chain_any` | 1.024 / 1.117 | 0.944 / 1.227 | 1.699 / 4.756 | 0.045 / 0.048 |
| `wide_any` | 39.549 / 40.733 | 33.925 / 38.109 | 1.746 / 3.982 | 0.048 / 0.058 |
| `wide_all` | 39.656 / 40.389 | 33.994 / 39.296 | 1.935 / 5.079 | 0.064 / 0.070 |
| `wide_miss` | 39.776 / 40.211 | 34.027 / 40.200 | 1.783 / 3.759 | 0.046 / 0.050 |

The change cut pggql's median times by about 14% in the branching cases.
For `wide_all`, 69,908 candidates used to enter the sort; now only the three
that reach the specified end do. At 4 MiB `work_mem`, a separate instrumented
run showed total temporary I/O falling from 1,046 read and 1,845 written
blocks to 720 read and 1,518 written. But the recursive CTE still emits all
69,909 admitted prefixes, including the seed. Raising `work_mem` to 32 MiB
eliminated the spill in this fixture, but the tuned query still spent about
40 ms in the CTE scan under instrumentation. Exhaustive enumeration, not
just spilling or sorting, is the main remaining bottleneck.

At the time, the default counted all admitted prefixes. The opt-in
fixed-endpoint BFS avoided that enumeration with a different `max_states`
accounting rule.

### Fixed-endpoint BFS versus the default

The same width-16 fixture and VM settings were used in paired runs of the
same pggql build with `SHORTEST_BFS=off` and `SHORTEST_BFS=on`.
Times are median / p95 in ms from 30 samples after 10 warmups.

| Workload | Default | BFS | Minimum BFS `max_states` |
| --- | ---: | ---: | ---: |
| `chain_any` | 1.257 / 1.336 | 0.385 / 0.407 | 7 |
| `wide_any` | 42.828 / 43.849 | 0.436 / 0.449 | 278 |
| `wide_all` | 42.592 / 43.925 | 0.442 / 0.470 | 280 |
| `wide_miss` | 42.448 / 43.552 | 1.105 / 1.149 | 789 |

`wide_all` was about 96 times faster and `wide_miss` about 38 times faster.
For `wide_all`, BFS counted the seed, 276 visible edge transitions and three
selected paths, instead of enumerating 69,909 prefixes. In the BFS run, the
same `wide_all` workload took 2.174 ms in Neo4j and 0.065 ms in AGE (medians).
The measurement boundaries and no-RLS limitation above still apply.

#### Indistinguishable shortest ties

This pggql-only comparison keeps BFS on in both builds. A directed six-hop
chain on seven nodes has either one edge per hop (control) or eight parallel
edges per hop (262,144 shortest paths). The fixed-endpoint query uses
`ALL SHORTEST WALK` with bounds `{1,6}` and
`RETURN DISTINCT PATH_LENGTH(p), b.name`, so either fixture returns one
row. Both builds accept the tie case at 262,193 states (one seed, 48
transitions, 262,144 paths) and reject it one state lower.

| Workload | Reconstruct before DISTINCT | Count ties |
| --- | ---: | ---: |
| One path | 0.450 / 0.523 | 0.300 / 0.380 |
| 262,144 ties | 69.285 / 71.895 | 0.310 / 0.371 |

Values are median / p95 in ms from two runs per build, each with 10 warmups
and 30 samples, on the same Apple Container setup with RLS and Chunk Expand
off. Counting the ties was about 223 times faster in this fixture. This
does not accelerate queries that need individual paths or change how many
states are charged. The single-path control stayed below 1 ms; its small
absolute shift is not evidence of a general speedup.

### Total graph size at a fixed search footprint

```sh
make bench-shortest SHORTEST_BFS=on SHORTEST_WARMUP=100 SHORTEST_AGE_CACHE_PROBE=on
make bench-shortest SHORTEST_BFS=on SHORTEST_WARMUP=100 SHORTEST_AGE_CACHE_PROBE=on SHORTEST_BACKGROUND=100000
```

`SHORTEST_BACKGROUND` (default 0, even values up to 100,000) adds pairs of
nodes, each with one outgoing `LINK` and disconnected from the search by
default. The largest fixture at width 16 has 100,074 nodes and 50,793 edges.
The queried endpoints, reachable edges and expected results do not change
with the default placement. The size setting also works with `make bench-shortest-rls`.

The optional `SHORTEST_AGE_CACHE_PROBE=on` emits
`cache_sample,age,wide_all,phase,sample_number,milliseconds` rows after the
standard samples. Each pair times the same query first after resetting AGE's
per-backend adjacency cache (`rebuild`), then immediately again (`reuse`).
These are server-side timings that exclude the reset itself. PostgreSQL
buffers and the OS cache are not flushed, so this is not a cold-storage test.

On the same Apple M4 Max and VM settings, `wide_all` returned three two-hop
paths at both sizes. Each cell below is median / p95 in ms from 30 samples.
The standard comparison used 100 warmups per case; the default pggql run
used 10 warmups with `SHORTEST_BFS=off` at both sizes. The cache probe ran
after the standard warm samples.

| `wide_all` measurement | 74 nodes / 793 edges | 100,074 nodes / 50,793 edges |
| --- | ---: | ---: |
| pggql, default enumeration | 34.483 / 41.393 | 82.425 / 84.518 |
| pggql, opt-in BFS | 0.332 / 0.357 | 0.335 / 0.345 |
| Neo4j, endpoint seeks | 1.278 / 3.364 | 0.935 / 2.082 |
| AGE, standard warm sample | 0.081 / 0.089 | 0.087 / 0.091 |
| AGE cache probe, rebuild | 0.096 / 0.108 | 12.720 / 13.227 |
| AGE cache probe, reuse | 0.044 / 0.046 | 0.057 / 0.064 |

Two planner effects matter for interpreting the numbers. Default pggql
enumerated 69,909 prefixes at both sizes, but PostgreSQL switched from hash
joins to nested loops at the larger size. One instrumented run counted
69,909 outgoing edge index probes and 69,908 destination node index probes;
temporary I/O was unchanged. For Neo4j, without seek hints the large fixture
scanned the entire property index for both endpoints. `PROFILE` showed 22
database accesses in `ShortestPath` at either size, but total accesses
rose from 99 to 200,172. The table uses explicit seeks so that those full
scans do not dominate the comparison.

AGE's warm results do not include building its backend adjacency cache.
The rebuild cost grew even though the reachable subgraph did not. The
other two engines in this comparison did not show a warm `wide_all`
slowdown with bounded BFS and indexed endpoints. That does not predict
behavior on larger reachable components, under concurrent load, or with
graphs larger than available memory.

### Reachable fan-out at a fixed graph size

```sh
make bench-shortest SHORTEST_BFS=on SHORTEST_WARMUP=100 SHORTEST_BACKGROUND=100000 SHORTEST_REACHABLE=50000
```

`SHORTEST_REACHABLE` (default 0, at most `SHORTEST_BACKGROUND / 2`) moves
that many background edges to start at node 1, leaving their old sources
isolated and their destinations as dead ends in the directed benchmark.
This keeps total nodes and edges, endpoints, and expected results fixed,
but grows the outgoing frontier of the three `wide_*` cases. The
`chain_any` control starts in a separate component. The parameter also
works with `make bench-shortest-rls`.

At width 16 with 100,000 background nodes, `wide_all` returned three
two-hop paths at every setting. Values are median / p95 in ms from 30
samples after 100 warmups on the same Apple Container setup. The pggql
default-enumeration control used 10 warmups.

| `wide_all` measurement | 0 reachable leaves | 5,000 reachable leaves | 50,000 reachable leaves |
| --- | ---: | ---: | ---: |
| pggql, default enumeration | 83.754 / 85.086 | — | 143.081 / 146.494 |
| pggql, opt-in BFS | 0.331 / 0.360 | 6.732 / 7.000 | 78.504 / 81.555 |
| Neo4j, endpoint seeks | 0.860 / 2.419 | 1.473 / 6.043 | 4.833 / 12.005 |
| AGE, warm adjacency cache | 0.096 / 0.118 | 0.576 / 0.608 | 6.283 / 7.643 |

With 50,000 leaves, the `wide_miss` medians were 78.578 ms for pggql BFS,
4.447 ms for Neo4j, and 4.803 ms for AGE. The `chain_any` control stayed
below 1.1 ms median across all engines. These timings isolate one
high-degree start vertex, not dense or general reachable-subgraph scaling.

The pggql `wide_all` state bounds rose from 280 to 50,280 for BFS and
from 69,909 to 119,909 for enumeration. One instrumented BFS run returned
50,017 transitions in its first layer. In the next layer PostgreSQL
estimated 50,793 rows where only 259 matched, and scanned and hashed all
100,074 destination nodes again. Adding redundant minimum and maximum
source-ID predicates in an isolated second-layer SQL probe cut execution
from 22.663 to 2.915 ms (medians of six runs) at 50,000 leaves, but did not
help at 5,000. It is not an executor change.

Reversing the arrow and swapping the fixed endpoints manually preserved
the lengths and multiplicity for this query. The diagnostic took eight
states and had a 0.168 ms median (10 warmups, 30 samples). The executor
used at the time did not switch directions. Automatic planning can now
choose which frontier to expand under the strategy-specific state budget.

### Neighbor sharing during enumeration

```sh
make bench-shortest SHORTEST_BFS=off SHORTEST_LAYER_EXPAND=on SHORTEST_BACKGROUND=100000
```

At the time of this experiment, `SHORTEST_LAYER_EXPAND` defaulted to
`off`, and the comparison target accepted `on` only with BFS off.
On the current build, the flags above disable BFS and permit
[automatic neighbor sharing](phase_2d_shortest_en.md#neighbor-sharing-during-enumeration)
for eligible pggql queries; they do not force that plan.

The paired pggql-only measurements used the same build and VM settings,
with Chunk Expand and RLS off, 10 warmups and 30 samples per case. Values
are median / p95 in ms; background nodes are disconnected from the search.

| Width | Background nodes | Workload | Default enumeration | Shared reads |
| ---: | ---: | --- | ---: | ---: |
| 16 | 0 | `wide_all` | 36.683 / 40.242 | 38.687 / 40.310 |
| 16 | 0 | `wide_miss` | 36.352 / 41.246 | 38.757 / 41.324 |
| 16 | 100,000 | `wide_all` | 82.672 / 89.330 | 32.117 / 32.816 |
| 16 | 100,000 | `wide_miss` | 82.142 / 85.822 | 32.122 / 32.741 |
| 24 | 0 | `wide_all` | 198.923 / 202.835 | 211.483 / 240.597 |
| 24 | 0 | `wide_miss` | 198.665 / 213.338 | 209.297 / 231.096 |
| 24 | 100,000 | `wide_all` | 423.969 / 452.676 | 160.178 / 167.260 |
| 24 | 100,000 | `wide_miss` | 422.378 / 463.716 | 160.859 / 175.088 |

With the background, these branching medians fell by 61–62%. Without it,
they rose by 5–7%. The chain control stayed below 2 ms (median) in all
runs. At width 16 with the background, a nested `EXPLAIN ANALYZE` for
`wide_all` showed 69,909 emitted prefixes with either plan. Outgoing edge
index searches fell from 69,909 to 67 and destination node index searches
from 69,908 to 788; temporary blocks written in the recursive query rose
from 1,517 to 2,236. This trades repeated reads for materialization
without eliminating any prefixes.

### RLS cost in fixed-endpoint BFS

```sh
make bench-shortest-rls
```

This pggql-only benchmark runs the four cases with BFS enabled as the same
non-owner `shortest_reader`, once with node and edge RLS off and once with
both on. The policies check `properties->>'tenant' = current_user`. An
isolated node and self-loop belonging to another tenant verify that both
policies hide rows without changing any timed path result. At width 16 the
fixture has 75 physical nodes and 794 edges including those canaries.
The benchmark uses the same VM and timing settings as above and emits
`pggql_rls_off` and `pggql_rls_on` samples.

| Workload, width 16 | Before tuning, RLS on | Tuned, RLS off | Tuned, RLS on |
| --- | ---: | ---: | ---: |
| `chain_any` | 0.344 / 0.389 | 0.310 / 0.334 | 0.280 / 0.301 |
| `wide_any` | 0.907 / 0.938 | 0.338 / 0.352 | 0.494 / 0.575 |
| `wide_all` | 0.913 / 0.927 | 0.341 / 0.364 | 0.497 / 0.535 |
| `wide_miss` | 2.939 / 2.978 | 0.764 / 0.792 | 1.222 / 1.239 |

Values are median / p95 in ms from 30 samples after 10 warmups.
Under RLS, PostgreSQL estimated one qualifying row and chose a nested loop
that rescanned the frontier's `unnest` 793 times in one layer of `wide_miss`.
Directed BFS now tests edge endpoint membership with `= ANY(array)` instead
of joining the expanded array. It still uses the same node and edge tables,
ACLs, policies, snapshot, and state budget. The change cut the active-RLS
`wide_miss` median by 58% at width 16 and by 72% at width 24
(7.947 to 2.217 ms).

At width 16 the tuned branching queries still cost 46–60% more with both
policies on. The chain case is below 0.4 ms in all configurations; its small
median differences do not establish an RLS speedup. These results cover one
tenant policy and synthetic graph, not RLS equivalence across engines or
general scaling.

#### Either-direction expansion

```sh
make bench-shortest-rls SHORTEST_DIRECTION=either SHORTEST_WIDTH=16
make bench-shortest-rls SHORTEST_DIRECTION=either SHORTEST_WIDTH=24
```

The pggql-only benchmark substitutes `-[:LINK]-` for `-[:LINK]->`, with the
same expected results and timing settings. At width 16, an RLS plan rescanned
the old lateral expansion 1,258 times in a single layer. With active RLS and
a frontier containing each vertex only once, expansion now applies
`= ANY(array)` and joins the visible destination nodes inside each
`UNION ALL` arm. The incoming arm still excludes self-loops already emitted
by the outgoing arm. This SQL shape avoids the profiled rescans; it changes
neither visibility nor how transitions are counted.

| Workload | Width | Before, RLS on | Tuned, RLS on | Before, RLS off | Tuned, RLS off |
| --- | ---: | ---: | ---: | ---: | ---: |
| `wide_all` | 16 | 9.488 / 10.003 | 0.879 / 0.912 | 0.361 / 0.399 | 0.360 / 0.416 |
| `wide_miss` | 16 | 43.383 / 45.624 | 2.648 / 2.774 | 0.948 / 1.107 | 0.959 / 1.052 |
| `wide_all` | 24 | 29.134 / 31.222 | 1.623 / 1.809 | 0.505 / 0.523 | 0.515 / 0.570 |
| `wide_miss` | 24 | 137.788 / 142.353 | 5.448 / 5.936 | 1.631 / 1.706 | 1.660 / 1.792 |

Values are median / p95 in ms from 30 samples after 10 warmups. Applying the
new expansion without RLS regressed some cases, so those reads retain the
lateral plan; the measured no-RLS medians changed by less than 4% across all
four cases at these widths. The same-endpoint `TRAIL` frontier also retains
the lateral plan because it must distinguish visits to the same vertex via
different first edges. The three-engine comparison remains directed.

At width 16 with 100,000 disconnected background nodes, the same
either-direction BFS still returned the expected results under RLS. The
`wide_miss` median was 1.871 ms with RLS and 0.923 ms without, versus 2.646
and 0.928 ms with no background. These are matched warm runs, not a general
scaling result for other RLS policies or graph shapes.

## Phase 3 Unified Execution and Benchmark Summary

Phase 3 introduced six execution and integration optimizations across the
native graph engine without altering default graph schemas or indexes:

1. **Direct B-tree BFS (`GqlBfsDirect`)**: Fixed-endpoint shortest-path and
   bounded/unbounded walk/trail searches probe the native `nodes_pkey` and
   `edges_source_idx` / `edges_target_idx` B-trees directly when RLS is inactive
   and the caller holds `SELECT` privileges, bypassing per-layer SPI queries
   and reconstructing paths directly in C (`direct_project`).
2. **Unrolled bounded paths (`emit_unrolled_paths`)**: Quantified path queries
   with `max_hops <= 4` and no `REPEATABLE ELEMENTS` requirement emit unrolled
   `UNION ALL` branches of direct index-nested-loop joins instead of a
   `WITH RECURSIVE` CTE, and stream rows directly into the result tuplestore
   via a custom `DestReceiver` (`DestTuplestore`).
3. **Two-hop reverse cycle lookup (`emit_unrolled_reverse_cycle`)**: Triangle and
   cycle patterns with an anchored start vertex probe the closing edge by
   `(source = n2.id AND target = n0.id)` on the existing endpoint index instead
   of scanning all edges beginning at `n0`.
4. **Per-transaction endpoint statistics cache (`GqlEndpointStatCache`)**:
   Caches `pg_statistic` MCVs, histograms, and label frequencies per graph
   relation within a transaction to eliminate repeated `SysCache` lookups and
   decompression during planning.
5. **Single-pass native fixed-pattern aggregation (`execute_fixed_count`)**:
   Scalar `COUNT(*)` over stars (`q4`), shared-leaf 3-hop chains (`q5`),
   shared-leaf 4-cycles (`q2`), and multi-hop directed chains (`q1`), as well
   as grouped leaf aggregations (`country_membership`, `forum_replies`), scan
   the native node and edge tables once via `gql_heap_getnext`, inspecting
   inline 1-byte varlena edge labels before decoding endpoints.
6. **Outer SQL and parallel integration**: Exposed `SUPPORT gql._query_support`
   for planner row estimation, marked read-only entry points (`gql.query`,
   `gql.Compilation`, `gql.compile`) `PARALLEL SAFE`, and replaced the SQL-level
   storage version query with a C-backed `gql_graph_storage_version` cache.

Under identical 2-CPU, 2-GiB Apple Container VMs (PostgreSQL 18.7 / `pg_gql`
0.1.0, Apache AGE 1.8.0 on PostgreSQL 18.7, and Neo4j 5.26.33 Community),
`pggql` achieved equal or lower latency (and higher transaction throughput)
than both Neo4j and Apache AGE across all benchmark suites:

| Suite | Case | `pggql` | Apache AGE 1.8.0 | Neo4j 5.26.33 |
| --- | --- | ---: | ---: | ---: |
| `bench-shortest` (width 16, median ms) | `chain_any` | **0.077** | 0.088 | 0.594 |
| `bench-shortest` (width 16, median ms) | `wide_any` | **0.082** | 0.097 | 0.728 |
| `bench-shortest` (width 16, median ms) | `wide_all` | **0.092** | 0.095 | 0.790 |
| `bench-shortest` (width 16, median ms) | `wide_miss` | **0.118** | 0.141 | 0.723 |
| `bench-patterns` (width 16, median ms) | `hop2` | **0.232** | 0.440 | 0.684 |
| `bench-patterns` (width 16, median ms) | `hop3` | **0.659** | 1.988 | 2.633 |
| `bench-patterns` (width 16, median ms) | `var13` | **0.750** | 1.716 | 1.662 |
| `bench-patterns` (width 16, median ms) | `filter_hop3` | **0.215** | 0.746 | 1.622 |
| `bench-patterns` (width 16, median ms) | `triangle` | **0.207** | 0.785 | 1.244 |
| `bench-snb` (SF 0.1 core, median ms) | `is3` | **0.174** | 4.655 | 0.677 |
| `bench-snb` (SF 0.1 core, median ms) | `ic9` | **1.720** | 237.419 | 31.894 |
| `bench-snb` (SF 0.1 core, median ms) | `ic13` | **0.273** | 4.922 | 0.543 |
| `bench-lsqb` (SF 0.1, default indexes, median ms) | `q1` | **34.493** | 7,761.183 | 343.094 |
| `bench-lsqb` (SF 0.1, default indexes, median ms) | `q2` | **28.111** | 2,092.058 | 108.161 |
| `bench-lsqb` (SF 0.1, default indexes, median ms) | `q4` | **31.324** | 282.486 | 486.963 |
| `bench-lsqb` (SF 0.1, default indexes, median ms) | `q5` | **28.619** | 304.912 | 385.097 |
| `bench-analytics` (SF 0.1, default indexes, median ms) | `country_membership` | **27.256** | 493.863 | 32.752 |
| `bench-analytics` (SF 0.1, default indexes, median ms) | `forum_replies` | **29.786** | 134.455 | 48.075 |
| `bench-transactions` (tx/s) | `write` (1 / 4 / 8 clients) | **1,510 / 2,150 / 1,792** | 298 / 526 / 519 | 445 / 1,190 / 1,670 |
| `bench-transactions` (tx/s) | `mixed` (1 / 4 / 8 clients) | **4,325 / 7,197 / 7,186** | 1,115 / 1,905 / 1,916 | 653 / 1,624 / 2,193 |

