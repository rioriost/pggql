# Phase 2o: Expansion Benchmark

`make bench-expand` compares the default authoritative edge join with
[experimental Chunk Expand](phase_2n_chunk_expand_en.md). It starts a fresh
socket-only PostgreSQL cluster in Apple Container and removes it on exit.
No existing database or installed extension is modified.

```sh
make bench-expand
make bench-expand BENCH_NODES=32768 BENCH_FANOUT=8192 BENCH_SAMPLES=12 CPUS=4 MEMORY=4g
```

Defaults are 8,192 nodes, hub fanout of 4,096, 10 samples per variant, and a VM
with 2 CPUs and 2 GiB of RAM. Supported fixture sizes are 8–250,000 nodes,
fanout from 1 through the smaller of 65,536 and `BENCH_NODES - 2`, and
1–100 samples. Build and cluster logs accompany the CSV result tables.
Record the host model, CPU, memory, OS, Container version and image digest
when comparing runs. The benchmark reports PostgreSQL and extension versions,
fixture sizes and relevant server settings.

## Workloads and method

Node 1 is an outgoing hub, node 2 is isolated, and all other nodes form a
directed ring. Hub edges enter the ring. Properties are empty and all edges
have the same `STEP` label. The fixture runs first with all adjacency in
delta and then after the same graph is fully compacted. The harness verifies
both layouts and analyzes the tables before timing.

| Workload | Query | Returned paths |
| --- | --- | --- |
| `empty_1` | Isolated seed, exactly one hop | 0 |
| `ring_3` | Ring seed, exactly three hops | 1 |
| `hub_1` | Hub seed, exactly one hop | Fanout |
| `hub_3` | Hub seed, exactly three hops | Fanout |

Each query is an ID-anchored `WALK` returning the endpoint and ordered edge
IDs. Before timing, the harness checks the full result multiset and expected
row count for both strategies. It alternates which strategy runs first in
each sample pair, sets explicit row/state limits, and reports minimum, median
and maximum milliseconds for each of the 16 layout/workload/strategy
combinations. `expected_states` is the fixture's calculated number of
prefixes (including the seed), used as the state limit, not a measured counter.

These are warm, single-session measurements. Each sample includes internal
planning, execution and `gql.query` materialization, with a surrounding SQL
count. It excludes data loading, compaction, client result transfer and
concurrent traffic. The owner is unfiltered: neither RLS overhead nor a
cross-engine baseline is measured. The benchmark does not establish a
production capacity or choose an expansion strategy automatically.
See the separate [node and edge RLS benchmark](phase_2r_rls_benchmark_en.md)
for an RLS-on/off comparison.

## Phase 2o baseline: hash deduplication

Two default runs, each with a fresh cluster, used a Mac16,9 with Apple M4 Max
(16 logical CPUs), 128 GiB RAM, macOS 27.2.1, and Apple Container 1.7.1.
The Linux arm64 VM used 2 CPUs and 2 GiB with PostgreSQL 18.7 (Bookworm)
and pg_gql 0.1.0; the OCI image index digest was
`sha256:a3ec25a04211b378d1508a863daa5097df1cc31dca8c65d1fe358fd2eda13910`.
Both runs used `shared_buffers=128MB`, `work_mem=4MB`, `fsync=on`, and
disabled JIT and parallel gather. The 12,286 edges initially occupied
24,572 delta rows; after compaction there were 16,396 base chunks and no deltas.

Values below are ranges of the two per-run medians (milliseconds, 10 samples
per median); a single value means the displayed medians were equal.

| Workload | Delta: indexed | Delta: chunk | Compacted: indexed | Compacted: chunk |
| --- | ---: | ---: | ---: | ---: |
| `empty_1` | 0.104–0.108 | 0.195–0.196 | 0.106–0.110 | 0.198–0.203 |
| `ring_3` | 0.111 | 0.209 | 0.109–0.111 | 0.204–0.210 |
| `hub_1` | 3.476–3.551 | 4.635–4.715 | 3.481–3.605 | 4.699–4.719 |
| `hub_3` | 12.712–12.867 | 165.062–168.074 | 12.562–12.931 | 166.874–169.844 |

The indexed route was faster in every measured case. In a separate
`auto_explain` run for compacted `hub_3`, both plans scanned the authoritative
outgoing edge index 8,193 times. The chunk plan also looked up and
deduplicated adjacency candidates and hash-joined them to those edge rows
for each expanded prefix. Compaction did not remove this duplicate work.

## Phase 2p: ordered candidate deduplication

Forcing candidate-keyed edge lookups alone did not materially improve
`hub_3` in a separate probe and slowed `hub_1`. Instead, Phase 2p retains
the planner-selected authoritative joins and replaces the per-prefix
`HashAggregate` with ordered deduplication (`Unique` over `Sort` in the
compacted `hub_3` plan). No planner settings are changed by the expansion.

Two more default runs used the same host, VM and database settings, with
image index digest
`sha256:b7f605a0078babf25b21b038cd0405d4100be9278d972dd1e1d6d6a20f9096df`.
The table again reports ranges of per-run medians in milliseconds.

| Workload | Delta: indexed | Delta: chunk | Compacted: indexed | Compacted: chunk |
| --- | ---: | ---: | ---: | ---: |
| `empty_1` | 0.107–0.113 | 0.201–0.204 | 0.104–0.106 | 0.194–0.198 |
| `ring_3` | 0.109–0.110 | 0.220–0.223 | 0.108–0.109 | 0.218–0.220 |
| `hub_1` | 3.486–3.502 | 4.329–4.375 | 3.418–3.575 | 4.176–4.216 |
| `hub_3` | 12.461–13.032 | 64.257–66.652 | 12.622–12.910 | 65.264–66.162 |

Compacted `hub_3` took about 60% less time with Chunk Expand than before.
The low-degree `ring_3` case was slightly slower with ordered
deduplication. The default indexed route was still faster in every measured
case; these results do not identify a general crossover point.

## Phase 2q: candidate membership

Phase 2q expresses candidate membership as `EXISTS` inside a lateral
neighborhood query. In the compacted `hub_3` plan this produced a
`Hash Right Semi Join` without a separate candidate sort. Putting the
same predicate directly on the recursive join instead used a subplan
that rescanned chunks for each edge and was slower.

Two default runs used the same host, VM and database settings, with
image index digest
`sha256:2b490a839a2d2dfd3cb75a27d94840d5be2130420469b63850b3d0234c3cdf1e`.
The table again reports ranges of per-run medians in milliseconds.

| Workload | Delta: indexed | Delta: chunk | Compacted: indexed | Compacted: chunk |
| --- | ---: | ---: | ---: | ---: |
| `empty_1` | 0.117–0.119 | 0.190–0.191 | 0.106 | 0.168–0.173 |
| `ring_3` | 0.110 | 0.179–0.180 | 0.110 | 0.177–0.179 |
| `hub_1` | 3.489–3.536 | 4.552–4.588 | 3.534–3.650 | 4.527–4.569 |
| `hub_3` | 12.688–13.072 | 20.299–21.322 | 12.600–12.931 | 21.690–22.151 |

Chunk Expand took about two thirds less time for compacted `hub_3` than
in Phase 2p, while `hub_1` was slightly slower. The indexed strategy
remained faster in every measured case and is still the default.
