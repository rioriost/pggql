# Phase 1a: Graph Identifier Foundation

**Status:** Implemented identifier slice of Phase 1, now used by
[native-v1 transactional storage](phase_1_storage_en.md).
Extension version `0.1.0` is still unreleased.

The [review](design_review_en.md) blocks a custom storage implementation until
its MVCC, adjacency, SSI, authorization, and lifecycle contracts are resolved.
A scalar identifier can be implemented independently, so it is the first
Phase 1 deliverable. This does not close the storage gates.

## Value contract

| Property | Contract |
| --- | --- |
| SQL name | `gql.graphid`, a distinct PostgreSQL base type |
| Representation | Same eight-byte storage and calling convention as PostgreSQL `bigint` |
| Domain | `1` through `9223372036854775807`; zero and negatives are invalid |
| Text input | PostgreSQL 18 bigint syntax, followed by the positive-range check |
| Text output | Canonical decimal digits |
| Binary I/O | Eight-byte signed integer in network byte order; checked on receive |
| Casts | Explicit casts to/from `bigint`; no implicit numeric coercion |
| Comparison | Numeric equality and ordering, not lexical ordering |
| Indexing | Default B-tree and hash operator classes, including seeded hash support |
| NULL | Normal SQL NULL, distinct from every valid ID |

The signed 64-bit representation provides 63 positive value bits. No label,
graph number, TID, or page location is packed into those bits. The type does not
allocate IDs, enforce column immutability, or ensure global uniqueness.
Graph membership and uniqueness within a graph are provided by the separate
storage contract; equal numbers in different graphs do not establish
entity identity. A primary key in the example enforces uniqueness only in that
ordinary SQL table.

Input syntax/range errors use PostgreSQL's standard `22P02`/`22003` SQLSTATEs.
The integer parser can report its underlying bigint representation in an error.
Malformed binary payload lengths are rejected by PostgreSQL's message reader.
`pg_input_is_valid` and `pg_input_error_info` support non-throwing text validation.

## Usage

Inside `make psql`:

```sql
CREATE EXTENSION pg_gql;
SET search_path = gql, public;

CREATE TEMP TABLE entity_ids (id gql.graphid PRIMARY KEY);
INSERT INTO entity_ids VALUES ('10'), ('2'), ('9223372036854775807');
SELECT id FROM entity_ids ORDER BY id;
SELECT 42::bigint::gql.graphid;
```

The operators live in `gql`; include that trusted schema in `search_path` or
qualify an operator as `OPERATOR(gql.=)`. The schema is not automatically opened
to PUBLIC. An administrator can grant `USAGE ON SCHEMA gql` to an application
role; this does not grant schema CREATE, superuser rights, or access to other
relations. Pure type operations run with the invoker's privileges and do not
access graph storage.

## Implementation and evidence

`src/graphid.c` supplies the positive-range validation and checked input/cast
entry points. SQL declarations reuse PostgreSQL's existing bigint output,
comparison, sort-support, and hash functions through internal-function aliases;
their implementation source is not copied. The type's representation is declared
with `LIKE = pg_catalog.int8` so those functions receive the expected layout.

The `graphid` regression case covers boundary/invalid text values, soft input
errors, explicit casts, canonical-key uniqueness, numeric ordering, actual
B-tree/hash scans, hash partition routing, binary COPY round-trips and rejected
zero/negative/short payloads, and use by a non-superuser with a schema grant.
These are type-integration tests, not evidence for a new Table AM's MVCC,
crash recovery, PITR, replication, or ISO GQL conformance.

This unreleased `0.1.0` installation script evolves in place; recreate disposable
development databases after changing it. There is no upgrade path or persistent
on-disk compatibility promise for this development snapshot.

## Storage integration

[Phase 1b](phase_1b_reference_en.md) now supplies the test-only heap reference
model and SQL/isolation/recovery infrastructure. [Phase 1 storage](phase_1_storage_en.md)
adds installed catalogs, allocation, mutation, dedicated native-record node/edge AMs,
B-tree indexes, bounded compressed adjacency/delta publication, compaction,
RLS and native SSI/recovery cases. Its `native-v1` format integrates standard
pages/MVCC headers, dedicated slots and core TOAST on PostgreSQL 18.7.
Storage acceptance applies R1–R6; scalar tests alone are not evidence for it.
GQL APIs and conformance remain
outside this scalar milestone.

Project-owned implementation and tests are MIT. Preserve the PostgreSQL License
and copyright notices in the adapted PostgreSQL 18.7 files under `src/native/pg/`;
the graphid implementation still independently aliases core int8 routines.
See [NOTICE](../NOTICE).
