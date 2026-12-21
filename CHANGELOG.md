# Changelog

All notable changes to **`pggql`** (`pg_gql`) are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- Add a graph-aware overload of `gql.flag` for supported ordering keys.

## [1.0.1] - 2026-12-19

### Changed
- Preserve 1.0.0 grouping by default for SELECT, including NEXT SELECT, omitted GROUP BY and GROUP BY (). Set `pg_gql.legacy_select_grouping = off` for per-row aggregation. RETURN has its own setting.
- With `pg_gql.legacy_select_grouping = off`, SELECT DISTINCT checks intermediate keys and the HAVING result before filtering. Previously accepted references to local variables lost at grouping can now raise `42803`, and incomparable intermediate values can raise `22G04`.

### Added
- Extend typed and quantified path queries, nested assignment and aggregate handling. Document supported clauses and compatibility extensions in `docs/iso_select_ja.md` and `docs/iso_types_ja.md`.
- Check floating-point storage bits, temporal conversion and assignment retries against Lean and compare type ordering with C on both PostgreSQL versions.
- Check the server's Unicode 16.0 or 17.0 data and generate matching XID tables. Use ICU 76.1 for the independent CLDR 46 root comparison on both PostgreSQL versions. Exercise large combining sequences even with older ICU data.
- Record image digests and PostgreSQL extension versions for shortest-path benchmarks.
- Support session graph references and single-row constant binding tables in `gql.request`. Add static regression cases for 228 optional feature IDs from the 2024 catalog.

### Fixed
- Respect the PostgreSQL build's existing fortify setting and validate the citation version and release date against the packaged changelog.
- Separate automatic registry statistics from the original transaction benchmark's initial manual analysis. Report blocks accessed by foreign key checks in diagnostic runs.
- Keep node and edge types and their graph identity across SELECT subqueries. This restores presence and constrained type tests for projected elements in both property formats.
- Validate benchmark settings, reported answer sizes and server versions for each configuration before rendering the README tables.
- Preserve all pairwise comparisons in SAME and ALL_DIFFERENT predicates regardless of C argument evaluation order.
- Preserve dynamic property frames and outer variable scope in correlated SELECT queries. Evaluate correlated CASE branches only when selected.
- Preserve existing exact packing functions and their settings during extension updates. Test both the direct upgrade and the intermediate 1.0.0 step.
- Validate archive contents and release versions, derive shared-library dependencies from each package and test installation on a clean runtime. Keep development and prerelease images from replacing stable Docker tags.
- Reject unsupported graph parameters in catalog commands before they can reach a graph named `param_graph`. Keep `$$name` substitutions separate from `$name`.
- Apply session changes in order after validation, clear parameters on full reset and reject incompatible assignments. Preserve the graph selected in each query scope and distinguish graph literals from text in comparisons.
- Check individual member bounds in `IS TYPED` unions. Warn about stored expressions that still use floating-point packing during upgrade. Review these before resuming writes.
- Retain complete star label predicates under RLS by using ordinary SQL when the fast count cannot represent them.
- Enforce integer bounds, decimal precision and scale, and string lengths in casts and closed graph checks. After upgrading, owners can rebuild existing checks with `gql.revalidate_graph_type`.
- Keep scalar session literals until reset or close, resolve graph values against the query's working graph, and materialize single-row constant table expressions. Reject unsupported forms explicitly.
- Check generated Lean SQL on PostgreSQL 18 and 19 in CI and release builds. Generate the English and Japanese benchmark tables from recorded driver output.
- Reject non-element `DELETE` expressions before mutation, including property projections inside `VALUE`.
- Evaluate supported path alternatives independently. `|` deduplicates full paths and `|+|` keeps their multiplicity. Reject unsupported combinations before execution.
- Resolve and lock the source before `AS COPY OF` replacement. Reject self-replacement and preserve typed property maps and edge direction on compatible copies.
- Reject transaction control in `gql.request` with SQLSTATE `0A000`. Use PostgreSQL transactions around GQL calls.
- Restore exact `bigint` and `numeric` packing on upgrade from 0.1.0 or a 1.0.0 catalog missing these overloads (including RC2). After installing the 1.0.1 files, reconnect and run `ALTER EXTENSION pg_gql UPDATE TO '1.0.1'` in each database. Previously rounded values require a separate check against the original data.

## [1.0.0] - 2026-12-16

### Changed
- **General Availability (`1.0.0`) Release**:
  - Completed large-scale external graph migration validation with `pggql-tools` (including lossless 64-bit integer and arbitrary-precision `numeric` property preservation).
  - Promoted official multi-architecture (`linux/amd64`, `linux/arm64`) Docker Hub images (`rioriost/pggql:1.0.0`, `1.0.0-pg18`, `1.0.0-pg19`, `pg18`, `pg19`, `latest`), PGXN archive (`pggql-1.0.0.zip`), Debian binary packages (`postgresql-18-pggql_1.0.0-1_amd64.deb`, `postgresql-19-pggql_1.0.0-1_amd64.deb`), and Homebrew formula (`packaging/homebrew/pggql.rb`) to stable `1.0.0`.

### Fixed
- **SQL API Documentation & Quickstart Alignment**:
  - Audited and aligned all SQL function parameter names (`p_*`) and quickstart/driver SQL snippets across `README.md`, `README.ja.md`, `docs/dockerhub_overview.md`, and `docs/` with `sql/pg_gql--1.0.0.sql`.
- **SemVer Pre-Release Tag Ordering in Release Pipeline**:
  - Configured `versionsort.suffix` (`-alpha`, `-beta`, `-rc`) in `tools/resolve-pg-images.py` so stable release tags (`pggql-1.0.0`) sort above pre-release tags (`pggql-1.0.0-rc*`) during automated Docker Hub base-image rebuilds.

## [1.0.0-rc3] - 2026-12-13

### Added
- **64-Bit Integer (`bigint`) & Exact Decimal (`numeric`) Support in `gql.property_map` and `gql.property_scalar`**:
  - Added `gql.pack_property_scalar(pg_catalog.int8)` and `gql.pack_property_scalar(pg_catalog.numeric)` overloads so external 64-bit keys and exact decimal properties from Neo4j, Cosmos DB Gremlin API, and PostgreSQL relational tables can be stored losslessly in `gql.property_map` (`native-typed-v3` / `native-typed-v2` open graphs) and passed as typed query parameters (`gql.query_typed` / `gql.request`).
  - `bigint` inputs within `[-2147483647, 2147483647]` automatically use the compact 5-byte `GQL_PROPERTY_INT` (`0x12`) frame and fast comparison path without storage bloat or scan performance degradation; wider 64-bit integers and arbitrary-precision decimals use the `GQL_PROPERTY_EXACT` (`0x15`) frame.
- **Dedicated Docker Hub Repository Overview (`docs/dockerhub_overview.md`)**:
  - Added a standalone Docker Hub README with supported tags, 30-second quick start, GQL query examples, Docker Compose configuration, and `tools/sync-dockerhub-overview.py` synchronization helper.

## [1.0.0-rc2] - 2026-12-13

### Added
- **Official Multi-Architecture Docker Hub Images (`rioriost/pggql`)**:
  - Added production `Dockerfile`, `tools/docker-entrypoint-initdb.sh`, `tools/resolve-pg-images.py`, `tools/test-runtime-image.sh`, and automated `.github/workflows/docker-publish.yml` CI/CD pipeline for PostgreSQL 18 (`pg18`, `1.0.0-rc2-pg18`, `latest`) and PostgreSQL 19 (`pg19`, `1.0.0-rc2-pg19`) across `linux/amd64` and `linux/arm64`.
- **PostgreSQL Extension Ecosystem Packaging & Governance**:
  - Added PGXN distribution manifest (`META.json`, `tools/build-pgxn-archive.sh`), Trunk manifest (`Trunk.toml`), Debian `.deb` binary package builder (`tools/build-deb-package.sh`), and Homebrew formula (`packaging/homebrew/pggql.rb`).
  - Added SQL extension version `1.0.0` (`sql/pg_gql--1.0.0.sql`) and seamless upgrade script from `0.1.0` (`sql/pg_gql--0.1.0--1.0.0.sql`).
  - Added `CODE_OF_CONDUCT.md`, `CITATION.cff`, GitHub Issue/PR templates, and ecosystem outreach guides (`docs/outreach_and_publishing_en.md`, `docs/outreach_and_publishing_ja.md`).
- **Operator Performance & Indexing Tuning Guide**:
  - Added comprehensive English and Japanese operator tuning guides (`docs/tuning_guide_en.md`, `docs/tuning_guide_ja.md`) covering internal `chunk-v2` adjacency storage, bidirectional B-Tree BFS, label/property indexing strategies (B-Tree, composite B-Tree, GIN, partial indexes), PostgreSQL GUC parameters, and `VACUUM`/`ANALYZE` maintenance, linked directly from `README.md` and `README.ja.md`.

### Changed
- **CI/CD Dependencies**:
  - Upgraded GitHub Actions workflows to Node 24 runtimes (`actions/checkout@v7`, `github/codeql-action@v4`, `docker/setup-qemu-action@v4`, `docker/setup-buildx-action@v4`, `docker/login-action@v4`, `docker/build-push-action@v7`, `softprops/action-gh-release@v3`, `peter-evans/dockerhub-description@v5`).

### Fixed
- **CodeQL Security & Quality Hardening (Zero Open Alerts)**:
  - Resolved all 234+ GitHub Code Scanning (`security-extended` and `security-and-quality`) alerts across `src/adjacency_varint.h`, `src/storage.c`, `src/record.c`, `src/native/pg/heapam.c`, `src/native/pg/heapam_handler.c`, `src/query/{ddl,shortest,parse,execute,property,plan}.c`, and `test/record.c`.
  - Fixed `ptrdiff_t` pointer-offset scaling in `src/adjacency_varint.h` (`gql_adj_varint_put_u64` / `gql_adj_varint_get_u64`) by using `size_t` byte cursor indices.
  - Fixed `scalar_builtin_family` conditional arm resolution in `src/query/plan.c` to prevent self-recursion on `COALESCE` expressions.
  - Hardened `.github/workflows/security.yml` compiler flags (`-U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=2`) and Clang `scan-build` invocation.

## [1.0.0-rc1] - 2026-12-12

### Added
- **ISO/IEC 39075:2024 + Cor. 1:2026 (GQL) frontend**:
  - Syntax flags for optional features. See the current feature matrix for execution limits.
  - Property graph DDL (`CREATE PROPERTY GRAPH ... ANY` open graphs and strictly typed closed graphs, `ALTER PROPERTY GRAPH`, `DROP PROPERTY GRAPH`) and DML (`INSERT`, `MATCH ... SET`, `REMOVE`, `DELETE`, `DETACH DELETE`).
  - Path modes (`WALK`, `TRAIL`, `SIMPLE`, `ACYCLIC`), search prefixes (`ALL PATHS`, `ANY PATH`, `ALL SHORTEST`, `ANY SHORTEST`, `SHORTEST k`, `SHORTEST k GROUPS`), quantified path patterns (`{m,n}`, `+`, `*`), and parenthesized path expressions with `WHERE` and `COST`.
  - GQL type syntax including temporal types (`DATE`, `TIME`, `ZONED TIME`, `LOCAL DATETIME`, `ZONED DATETIME`, `DURATION`), lists, records, byte strings, decimals, big integers/unsigned integers, and 3-valued logic (`BOOL`).
- **PostgreSQL-Native Storage & Execution Engine**:
  - Dedicated Node (`graph_node_am`) and Edge (`graph_edge_am`) Table Access Methods (Table AM) with native MVCC, WAL logging, crash recovery, and vacuum integration.
  - Versioned `chunk-v2` compressed adjacency lists with varint delta encoding and out-of-line delta merging.
  - Native cost-based query optimizer (CBO), PostgreSQL `CustomScan` operators, parallel-safe graph scan workers, and bidirectional B-Tree Breadth-First Search (`BFS`).
  - Full PostgreSQL Row-Level Security (`RLS`) enforcement across Table AM scans, CustomScan plans, parallel workers, and bidirectional BFS.
- **PostgreSQL 18 & 19 Compatibility**:
  - Built and verified against PostgreSQL 18 (`18.7-bookworm`) and PostgreSQL 19 (`19.0-bookworm`).
- **Multi-Layered Formal Verification**:
  - **Lean 4** (`formal/PggqlFormal.lean`): Machine-checked proofs (`0 sorry`) covering pattern matching, path modes, type rules, and selected optimizer rewrite equivalences.
  - **Frama-C WP + Z3** (`formal/frama-c`): ACSL memory-safety proofs for the varint codec.
  - **CBMC** (`formal/cbmc`): Bounded model checking for varint encode/decode round-trip and buffer bounds.
  - **TLA+** (`formal/tla`): Concurrent MVCC and adjacency compaction specifications.
- **Distribution & CI/CD**:
  - Official multi-architecture (`linux/amd64`, `linux/arm64`) Docker Hub images at [`rioriost/pggql`](https://hub.docker.com/r/rioriost/pggql) for PostgreSQL 18 and 19.
  - PGXN (`META.json`), Trunk (`Trunk.toml`), Debian `.deb` binary packaging, and Homebrew formula (`packaging/homebrew/pggql.rb`).
