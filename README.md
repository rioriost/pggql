# pggql

[日本語](README.ja.md)

A PostgreSQL-native graph engine project targeting ISO GQL
(ISO/IEC 39075:2024), with future SQL/PGQ integration.

**Status: Phase 2 experimental read/write frontend on `native-v2` storage; unreleased.**
The extension installs positive 64-bit `gql.graphid` identifiers, a graph catalog
view, per-graph lifecycle and ID allocation, node/edge mutations, and bounded
directed traversal. Dedicated node/edge AMs store native record bodies on standard
PostgreSQL pages with heap-compatible MVCC headers. Adapted PostgreSQL 18.7
transaction paths, dedicated tuple slots and core TOAST integrate mutations,
indexes, VACUUM, WAL and recovery. Bounded `chunk-v2` compressed adjacency,
mutable deltas and explicit batch compaction retain SQL MVCC and SSI. Node/edge RLS is supported;
RLS-active and non-owner reads use indexed authoritative SQL, not private chunks.
Chunks split and locally merge by entry count, not global ID spacing; each
compaction work item combines at most two old chunks and 256 delta versions.
The independent SQL oracle remains test-only. Native-storage suites cover
concurrency, permissions, restart, logical/physical restore, standby and PITR.
An independent parser, resolved IR and `gql.query(...)` now execute an
[experimental MATCH/WHERE/RETURN subset](docs/phase_2a_query_en.md) using
parameterized SQL and the caller's RLS/snapshot, with named parameters and typed
SQL projections. A read can return a bound node or edge as
[`gql.node_value` or `gql.edge_value`](docs/phase_2a_query_en.md#singleton-element-values).
pggql uses one GQL frontend. See the [standards crosswalk and migration notes](docs/phase_2_features_en.md).
The [Lean reference specification](formal/README.md) models query semantics
directly from ISO GQL, alongside separate TLA+, CBMC, and Frama-C checks.
[Fixed-length MATCH](docs/phase_2j_fixed_paths_en.md) supports non-selective
paths beyond 128 written edge terms in `gql.request` (64 per path in direct SQL),
with per-hop labels, mixed directions, intermediate bindings, and explicit `WALK`,
`TRAIL`, `SIMPLE`, and `ACYCLIC` modes.
[Multi-pattern MATCH](docs/phase_2k_connected_patterns_en.md) combines
non-selective fixed patterns on the working graph, with or without shared
variables. Public requests can exceed the direct SQL totals of 128 patterns
and 128 written edge terms.
[Either-direction terms](docs/phase_2l_either_direction_en.md) let fixed reads
match a stored directed edge in either orientation.
[Boolean WHERE](docs/phase_2m_boolean_where_en.md) adds `NOT`, `OR`,
parentheses, and null tests to read and write matches. Inline predicates
on named or anonymous elements can reference other bindings. Quantified
edge predicates may compare each hop with already-bound singleton variables.
[Quantified endpoint matches](docs/phase_2b_paths_en.md) add explicit
WALK/TRAIL/SIMPLE/ACYCLIC modes, either-direction traversal and an independent
path-state ceiling. Unbounded reads require a reuse restriction or
[an eligible single-term shortest `WALK`](docs/phase_2d_shortest_en.md#unbounded-walk).
[Segmented paths](docs/phase_2b_paths_en.md#mixed-fixed-and-quantified-segments)
can mix fixed terms, edge quantifiers, and repeated fixed subpaths in one path.
An unquantified parenthesized subpath preserves binding scope;
its `WHERE` filters candidates before path selection.
Body-level and element-inline `WHERE` inside a repeated subpath can compare
bindings from the same iteration and already-bound outer singletons before
path selection.
[Group variables](docs/phase_2b_paths_en.md#group-variables) return the graph IDs
of repeated elements in iteration order. Per-path aggregates include
`COUNT(group)` and `COUNT`, `SUM`, `AVG`, `MIN`, and `MAX` over group properties
with explicit scalar casts where required. A per-path aggregate can feed
one aggregate across matches, such as `SUM(COUNT(e))`.
[Experimental Chunk Expand](docs/phase_2n_chunk_expand_en.md) retains a
deprecated compressed-adjacency route for eligible quantified reads.
Use `make bench-expand` to [compare both expansion routes](docs/phase_2o_expand_benchmark_en.md).
Use `make bench-rls` to [measure read-time RLS overhead](docs/phase_2r_rls_benchmark_en.md).
[Named paths](docs/phase_2c_path_metadata_en.md) support `PATH_LENGTH`,
ordered `NODE_IDS`/`EDGE_IDS` arrays, and equality by traversal identity.
Typed projections return the path (`RETURN p`), its interleaved members
(`ELEMENTS(p)`), or the separate `NODES(p)` and `EDGES(p)` lists.
[Path search prefixes](docs/phase_2d_shortest_en.md) include non-selective `ALL`
and pairwise `ANY [k]`, `ALL SHORTEST`, `ANY SHORTEST`, `SHORTEST k`, and
`SHORTEST k GROUPS`. `KEEP` can put a common selector or path mode after
the pattern list instead. In fixed matches with repeatable elements, each
path selects independently before the patterns are joined. Clause `WHERE`
follows selection.
Eligible quantified `ALL`/`ANY` reads with fixed endpoints use BFS automatically. The
[`max_states` limit](docs/phase_2d_shortest_en.md#execution-and-resource-contract)
applies to the chosen strategy; the same budget can succeed or fail after a plan change.
[Result pagination](docs/phase_2a_query_en.md#result-pagination) supports
`ORDER BY`, `OFFSET`/`SKIP`, and `LIMIT` before or after `RETURN` in `gql.query`.
The first pages the matched rows after path selection and `WHERE`; the second
pages the results after [grouping and aggregation](docs/phase_2a_query_en.md#grouping-and-aggregation)
and `DISTINCT`. In `gql.execute`, a page before the write limits matched
bindings, while a page after `RETURN` limits only the results, including
[grouped mutation results](docs/phase_2e_mutations_en.md#grouping-mutation-results).
Use an outer SQL `ORDER BY` to guarantee output order.
[Transactional mutations](docs/phase_2e_mutations_en.md) add a separate VOLATILE
`gql.execute` for SET/REMOVE/DELETE against one named node or edge in a
fixed match or one bounded quantified path. Both can use `ANY [k]`
and shortest selectors under the same rules as reads.
Each matched target is affected at most once, with
invoker RLS and independent affected-entity/output bounds. SET can compute
properties from old matched values and replace an edge's single label.
[Transactional pattern INSERT](docs/phase_2f_insert_en.md) creates nodes and
directed edges across up to four paths per RLS-visible `MATCH` binding and
can compute properties from matched nodes and edges. The
five-argument API remains single-binding; the sixth argument enables bounded
batches. `INSERT` accepts the same selectors on fixed or bounded quantified
matches. The seventh
argument sets an independent state budget for any quantified write.
[Explicit property casts](docs/phase_2g_property_types_en.md) add strictly
typed scalar results for fixed and quantified matches, numeric comparisons
on single-node matches, and strict casts of properties copied by SET or
INSERT without changing JSONB storage.
[Native node labels](docs/phase_2h_node_labels_en.md) add labeled INSERT,
Boolean label expressions with `%` wildcards on nodes and edges in `MATCH`
and `WHERE`, labeled predicates that project SQL `boolean`, and fixed-pattern
`LABELS` projections.
[Label-scoped property constraints](docs/phase_2i_property_constraints_en.md)
use PostgreSQL CHECKs to enforce strict scalar types and required values in
GQL and SQL writes.
[Graph-type DDL](docs/phase_2_graph_ddl_en.md) creates open graphs (`ANY`) and
closed graphs with inline (`PROPERTY GRAPH { ... }`) or reusable named types.
Closed graphs enforce declared labels, scalar properties, and directed
endpoint types on GQL and SQL writes. Endpoints can reference a node type by
its local alias or name. Directed edge types can also be named.
This is not a complete or ISO-conformant GQL engine. Graph value types,
general path expressions, more general unbounded `WALK`, weighted search,
writes driven by arbitrary matches, graph-specific CBO/Custom Scan and SQL/PGQ
remain unimplemented.
See the [transactional storage baseline](docs/phase_1_storage_en.md).
Development databases using `native-v1` must be recreated.
The audited development baseline is PostgreSQL 18.7; other versions require an
upstream-code update and acceptance pass. Native row mutations reject
`wal_level = logical`. Fixed native columns cannot be added, dropped, renamed or
retyped; changing the table AM is unsupported.
Capacity is designed toward hundreds of millions of nodes, not yet validated at
that scale. Numerical targets follow measured Neo4j/Apache AGE comparisons.
RLS trades additional policy/endpoint work and a different read path for tenant
isolation. Development-format compatibility is not required.

## Development

Use Apple Silicon, macOS 26 or later, and
[Apple Container](https://github.com/apple/container) 1.7.1 or later.
Docker Desktop and a host PostgreSQL installation are not required.

```sh
container system start --enable-kernel-install
make test
```

`make test` compiles and installs the C extension with PGXS and runs SQL
regressions, isolation tests, and PostgreSQL TAP tests as a non-root user.
It builds the current sources inside a disposable guest and removes the guest
and its temporary image on exit. For repeated runs, reuse a
[toolchain image](docs/development_en.md#test-image-retention) without building
a new image each time.

`make bench-snb` runs the [LDBC SNB Interactive v1 read subset](docs/engine_comparison_en.md#ldbc-snb-interactive-v1-read-subset)
against pggql, Apache AGE, and Neo4j. Add `SNB_SUITE=extended` to include
fixed-length reply matching and variable-length tag aggregation.
Use `SNB_SCALE=0.3` or `SNB_SCALE=1` for the larger published snapshots
(default: `0.1`).

`make bench-lsqb` checks [LSQB subgraph-matching queries](docs/engine_comparison_en.md#labelled-subgraph-query-benchmark-lsqb)
against published counts: Q4/Q5 at SF0.1 or Q1/Q2/Q4/Q5 with `LSQB_SCALE=example`.

`make bench-analytics MEMORY=4g` compares [BI-style graph aggregation](docs/engine_comparison_en.md#bi-style-graph-aggregation)
on the same projection, with independent checks of grouped counts and top-20 order.

`make bench-transactions` compares [committed graph transactions](docs/engine_comparison_en.md#concurrent-graph-transaction-benchmark)
at 1, 4 and 8 connections.

```sh
make psql
```

In that disposable database:

```sql
CREATE EXTENSION pg_gql;
SELECT gql.version();
SELECT '9223372036854775807'::gql.graphid;
SELECT gql.create_graph('example');
SELECT gql.create_node('example') FROM generate_series(1, 2);
SELECT gql.create_edge('example', '1', '2', 'LINK');
SELECT * FROM gql.walk('example', '1', 3) ORDER BY depth, edge_ids;
SELECT gql.compact('example');
```

The project name is **pggql**; the extension/library name is **pg_gql** and
its fixed SQL schema is **gql**, matching the design's proposed API.
Installing the extension requires a PostgreSQL superuser.

## Documentation

| Document | English | Japanese |
| --- | --- | --- |
| Architecture draft | [Design](docs/postgresql_iso_gql_engine_design_en.md) | [設計](docs/postgresql_iso_gql_engine_design_ja.md) |
| Design review | [Review](docs/design_review_en.md) | [レビュー](docs/design_review_ja.md) |
| Phase 1a: identifiers | [Graph ID](docs/phase_1a_graphid_en.md) | [グラフID](docs/phase_1a_graphid_ja.md) |
| Phase 1b: SQL reference | [Reference model](docs/phase_1b_reference_en.md) | [参照モデル](docs/phase_1b_reference_ja.md) |
| Phase 1: transactional storage | [Storage and APIs](docs/phase_1_storage_en.md) | [ストレージ・API](docs/phase_1_storage_ja.md) |
| Phase 2: GQL and SQL/PGQ crosswalk | [Scope and feature matrix](docs/phase_2_features_en.md) | [対象範囲・機能対応表](docs/phase_2_features_ja.md) |
| Phase 2: inline graph types | [Graph DDL](docs/phase_2_graph_ddl_en.md) | [グラフ DDL](docs/phase_2_graph_ddl_ja.md) |
| Phase 2: foundational CBO | [Cost-based planning](docs/phase_2_cbo_en.md) | [コストベース最適化](docs/phase_2_cbo_ja.md) |
| Development and testing | [Development](docs/development_en.md) | [開発・テスト](docs/development_ja.md) |

See [CONTRIBUTING.md](CONTRIBUTING.md) for contribution guidelines.

## License

[MIT License](LICENSE) by default for project-owned code and documentation.
PostgreSQL-derived implementation code must retain its PostgreSQL License and
upstream notices. The adapted PostgreSQL 18.7 files under `src/native/pg/` retain
the PostgreSQL License; independent integration code is MIT. See [NOTICE](NOTICE) and
[the upstream license](LICENSES/PostgreSQL.txt) for scope and attribution.
