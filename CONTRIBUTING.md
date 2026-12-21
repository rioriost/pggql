# Contributing to `pggql`

Thank you for your interest in contributing to **`pggql`**, the PostgreSQL-native ISO GQL (ISO/IEC 39075:2024 + Cor. 1:2026) graph engine.

Before changing storage formats, query operators, or SQL APIs, please review:
- **English:** [Architecture & Design](docs/postgresql_iso_gql_engine_design_en.md) · [Design Review](docs/design_review_en.md) · [Development Guide](docs/development_en.md) · [ISO GQL Feature Matrix](docs/phase_2_features_en.md)
- **日本語:** [アーキテクチャ設計書](docs/postgresql_iso_gql_engine_design_ja.md) · [設計レビュー](docs/design_review_ja.md) · [開発ガイド](docs/development_ja.md) · [ISO GQL 機能対応表](docs/phase_2_features_ja.md)

---

## 1. Architecture & Component Overview

```
pggql/
├── src/
│   ├── pg_gql.c              # Extension entry points, GUCs, SQL C functions
│   ├── graphid.c             # gql.graphid 64-bit logical identifier type
│   ├── storage.c / .h        # Graph catalog, schema DDL, endpoint statistics
│   ├── record.c / .h         # Native record binary codec & typed property frames
│   ├── adjacency.c / _varint # Versioned chunk-v2 adjacency & varint codec
│   ├── native/               # Dedicated Node/Edge Table Access Methods & MVCC
│   └── query/                # ISO GQL parser, analyzer, CBO planner, CustomScan, BFS
├── sql/                      # SQL API definitions, catalog tables and upgrade scripts
├── formal/
│   ├── PggqlFormal.lean      # Lean 4 models and proofs
│   ├── PggqlFormalTests.lean # Generated engine comparisons
│   ├── frama-c/              # Frama-C WP + Z3 ACSL memory-safety proofs
│   └── cbmc/                 # CBMC bounded model checking harnesses
├── test/                     # SQL regression (45), isolation (22), TAP (128)
└── tools/                    # Container test runners & 3-engine benchmark suites
```

---

## 2. Development Workflow & Prerequisites

### Prerequisites
- Use [Apple Container](https://github.com/apple/container) for the `make` commands below. For Docker, use the `Containerfile` build and run commands from [CI](.github/workflows/ci.yml).
- CI runs Lean and CBMC. The Frama-C checks run locally.
  - [Lean 4](https://lean-lang.org/) (`elan` / `lake`) for ISO GQL semantic proofs
  - [Frama-C](https://frama-c.com/) + `z3` for ACSL memory safety verification
  - [CBMC](https://www.cprover.org/cbmc/) for varint codec bounded model checking

### Building and Running Tests

The PostgreSQL test suites use temporary containers. You can run them without installing PostgreSQL on the host.

```sh
# Run the full test suite on PostgreSQL 18 (46 SQL regression suites, 22 isolation specs, 162 TAP tests)
make test

# Run the full test suite on PostgreSQL 19
make test-pg19

# Reuse a pre-built base toolchain image for fast iterative testing
make test-base-image TEST_BASE_IMAGE=pggql-test-base:pg18-bookworm
TEST_BASE_IMAGE=pggql-test-base:pg18-bookworm make test
```

---

## 3. Coding Standards & Engineering Rules

1. **PostgreSQL C Conventions:**
   - Write standard C compatible with PostgreSQL 18 and 19 (`PGXS` build via `Makefile.pgxs`).
   - Do not introduce external build systems or third-party C libraries without a demonstrated architectural need.
   - Use PostgreSQL memory contexts (`palloc`, `pfree`, `MemoryContextSwitchTo`), error reporting (`ereport`, `errcode`), and `CHECK_FOR_INTERRUPTS()` inside long-running loops.
   - Maintain zero compiler warnings under `-Wall -Wmissing-prototypes -Wpointer-arith -Wendif-labels -Wmissing-format-attribute -Wimplicit-fallthrough=5` and hardening flags (`-fstack-protector-strong -D_FORTIFY_SOURCE=2 -Wformat-security`).

2. **ISO GQL Semantics & Formal Verification:**
   - Derive language behavior directly from **ISO/IEC 39075:2024** and **Cor. 1:2026**, not ad-hoc heuristics.
   - When modifying path modes, pattern matching, type rules, or query rewrites, update the [Lean 4 specification](formal/README.md) (`formal/PggqlFormal.lean`) with zero `sorry` axioms and run:
     ```sh
     make test-formal
     make test-formal-engine
     ```
   - Record supported clauses, implementation-defined choices, and extensions in both [`docs/phase_2_features_en.md`](docs/phase_2_features_en.md) and [`docs/phase_2_features_ja.md`](docs/phase_2_features_ja.md).

3. **Storage, MVCC, and Memory Safety:**
   - When modifying the adjacency varint codec (`src/adjacency_varint.h`) or native record framing (`src/record.c`), verify both the [CBMC harness](formal/cbmc/README.md) and the [Frama-C WP contract](formal/frama-c/README.md):
     ```sh
     make test-frama-c
     ```
   - Any change to storage visibility, locking, or WAL must include corresponding `pg_isolation_regress` specs (`test/specs/*.spec.in`) and TAP crash/standby recovery checks (`test/t/*.pl`).

4. **Row-Level Security (RLS) & Privileges:**
   - Every query operator (including direct B-tree BFS, `CustomScan`, and parallel workers) must respect caller ACLs and active PostgreSQL RLS policies (`PERMISSIVE` and `RESTRICTIVE`). Never leak hidden vertices or edges as intermediate traversal shortcuts.

5. **Bilingual Documentation Parity:**
   - Keep English (`*_en.md`, `README.md`) and Japanese (`*_ja.md`, `README.ja.md`) documentation in strict parity, including architecture status, limitations, and benchmark numbers.

---

## 4. Submitting Pull Requests

1. **Focused Changes:** Keep pull requests scoped to a single feature, bug fix, or optimization slice.
2. **Verification Checklist:**
   - [ ] `make test` passes (PostgreSQL 18: 46 SQL regression suites, 22 isolation specs, 162 TAP tests)
   - [ ] `make test-pg19` passes (PostgreSQL 19: 46 SQL regression suites, 22 isolation specs, 162 TAP tests)
   - [ ] `make test-formal` and `make test-formal-engine` pass without warnings or `sorry`
   - [ ] `make test-frama-c` passes if storage/codec files were touched
   - [ ] Bilingual documentation (`docs/*_en.md` and `docs/*_ja.md`) updated
3. **Clean Workspace:** Never commit credentials, temporary database directories, core dumps, or benchmark datasets.

---

## 5. License

Project-owned contributions are licensed under the [MIT License](LICENSE).
When copying or adapting PostgreSQL core source files (such as `src/native/pg/*`), preserve upstream copyright notices and mark those files with `SPDX-License-Identifier: PostgreSQL`. See [NOTICE](NOTICE) and [LICENSES/PostgreSQL.txt](LICENSES/PostgreSQL.txt) for details.

