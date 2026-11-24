# Phase 2r: Node and Edge RLS Benchmark

`make bench-rls` measures the cost of applying node and edge SELECT policies
to the same quantified reads. It changes RLS only on a fresh synthetic graph
in a disposable, socket-only Apple Container cluster. It does not connect to
or change an existing database.

```sh
make bench-rls
make bench-rls BENCH_NODES=32768 BENCH_FANOUT=8192 BENCH_SAMPLES=12 CPUS=4 MEMORY=4g
```

The [expansion benchmark](phase_2o_expand_benchmark_en.md) defines the same
ring, hub, isolated seed and size options. Defaults are 8,192 workload
nodes, 4,096 outgoing hub edges, and 10 samples per workload and RLS mode.
Both modes use the same graph tables and the same non-owner `expand_reader`
role, with only the graph SELECT and schema USAGE grants needed by `gql.query`.
Chunk Expand is off throughout.

## What is compared

Both tables have a SELECT policy `properties->>'tenant' = current_user`.
All nodes and edges reachable by the measured queries belong to
`expand_reader`. One disconnected canary node and its self-loop belong
to a different tenant and are visible only with the policies disabled.
The benchmark checks each table's RLS state under the reader role and
verifies canary visibility, expected cardinality, and full result
multiset parity before timing. Fixture counts in the CSV exclude the canaries.

The owner changes table RLS flags outside the timer; the reader runs
matched RLS-off/on pairs in alternating order after one untimed execution
per mode. Each sample includes planning, execution and `gql.query`
materialization through a SQL count. The CSV contains eight timing rows:
minimum, median and maximum milliseconds for each of four workloads by
two RLS modes. `expected_states` is the fixture's calculated prefix
count and its configured state limit, not a measured counter.

This isolates the effect of row filtering **with unchanged path results**,
including any different access paths selected by PostgreSQL. It does
not measure how selective policies reduce traversal work, the cost of
write policies, concurrent traffic, or other engines. Real overhead
depends on the data, policy expression, indexes and workload. Shared
graphs still require policies on [both entity tables](phase_1_storage_en.md).

## Baseline observation

Two default runs used a Mac16,9 with Apple M4 Max (16 logical CPUs), 128 GiB
of RAM, macOS 27.2.1, and Apple Container 1.7.1. The Linux arm64 VM used
2 CPUs and 2 GiB with PostgreSQL 18.7 (Bookworm) and pg_gql 0.1.0; the OCI
image index digest was
`sha256:36a7a5a3c5ecada6825beff312eb0aac382a4b7db5f358eddb0b557859aabff1`.
Both runs used `shared_buffers=128MB`, `work_mem=4MB`, `fsync=on`, with
JIT and parallel gather disabled.

The table gives ranges of the two per-run medians (milliseconds, 10 samples
per median). A single value means the displayed medians agreed.

| Workload | RLS off | Node and edge RLS on |
| --- | ---: | ---: |
| `empty_1` | 0.118–0.119 | 0.127 |
| `ring_3` | 0.121–0.124 | 0.131–0.133 |
| `hub_1` | 3.505–3.562 | 4.709–4.938 |
| `hub_3` | 12.472–12.804 | 16.326–16.485 |

Comparing medians within each run gives about 34–39% more time for
`hub_1` and 29–31% more for `hub_3`. In a separate `auto_explain` run for
`hub_3`, the edge scan used the outgoing index in both modes. With RLS on,
PostgreSQL evaluated the tenant filter on edges and replaced index-only
node lookups with index scans that fetched rows to read their properties.
