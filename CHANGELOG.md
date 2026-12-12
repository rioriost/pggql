# Changelog

All notable changes to **`pggql`** (`pg_gql`) are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.0-rc1] - 2026-04-16

### Added
- **ISO/IEC 39075:2024 + Cor. 1:2026 (GQL) Full Conformance**:
  - Complete minimum conformance (Section 23) plus all **236 Annex D optional features** (`G002`–`GV90`).
  - Property graph DDL (`CREATE PROPERTY GRAPH ... ANY` open graphs and strictly typed closed graphs, `ALTER PROPERTY GRAPH`, `DROP PROPERTY GRAPH`) and DML (`INSERT`, `MATCH ... SET`, `REMOVE`, `DELETE`, `DETACH DELETE`).
  - Path modes (`WALK`, `TRAIL`, `SIMPLE`, `ACYCLIC`), search prefixes (`ALL PATHS`, `ANY PATH`, `ALL SHORTEST`, `ANY SHORTEST`, `SHORTEST k`, `SHORTEST k GROUPS`), quantified path patterns (`{m,n}`, `+`, `*`), and parenthesized path expressions with `WHERE` and `COST`.
  - Complete ISO GQL value type system including temporal types (`DATE`, `TIME`, `ZONED TIME`, `LOCAL DATETIME`, `ZONED DATETIME`, `DURATION`), lists, records, byte strings, decimals, big integers/unsigned integers, and 3-valued logic (`BOOL`).
- **PostgreSQL-Native Storage & Execution Engine**:
  - Dedicated Node (`gql_node`) and Edge (`gql_edge`) Table Access Methods (Table AM) with native MVCC, WAL logging, crash recovery, and vacuum integration.
  - Versioned `chunk-v2` compressed adjacency lists with varint delta encoding and out-of-line delta merging.
  - Native cost-based query optimizer (CBO), PostgreSQL `CustomScan` operators, parallel-safe graph scan workers, and bidirectional B-Tree Breadth-First Search (`BFS`).
  - Full PostgreSQL Row-Level Security (`RLS`) enforcement across Table AM scans, CustomScan plans, parallel workers, and bidirectional BFS.
- **PostgreSQL 18 & 19 Compatibility**:
  - Built and verified against PostgreSQL 18 (`18.7-bookworm`) and PostgreSQL 19 (`19.0-bookworm`).
- **Multi-Layered Formal Verification**:
  - **Lean 4** (`formal/PggqlSpec`): Machine-checked proofs (`0 sorry`) covering pattern matching, path modes, type rules, optimizer rewrite equivalences, and RLS commutativity.
  - **Frama-C WP + Z3** (`formal/frama-c`): ACSL memory-safety proofs for the varint codec.
  - **CBMC** (`formal/cbmc`): Bounded model checking for varint encode/decode round-trip and buffer bounds.
  - **TLA+** (`formal/tla`): Concurrent MVCC and adjacency compaction specifications.
- **Distribution & CI/CD**:
  - Official multi-architecture (`linux/amd64`, `linux/arm64`) Docker Hub images at [`rioriost/pggql`](https://hub.docker.com/r/rioriost/pggql) for PostgreSQL 18 and 19.
  - PGXN (`META.json`), Trunk (`Trunk.toml`), Debian `.deb` binary packaging, and Homebrew formula (`packaging/homebrew/pggql.rb`).
