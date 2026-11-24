# Phase 1b: Transactional SQL Reference Model

**Status:** Test-only heap oracle and SQL/isolation/recovery infrastructure.
This fixture is not installed by `CREATE EXTENSION pg_gql`.
The extension now separately provides [native-v1 storage](phase_1_storage_en.md).

The [review](design_review_en.md) requires a correctness reference before a
custom Table AM or adjacency store is implemented. `test/reference/graph.sql`
provides that reference using ordinary PostgreSQL heap relations, B-tree indexes,
foreign keys, views, and PL/pgSQL. It is not the proposed physical storage layout
and is not installed with the extension.

## Reference contracts

| Area | Reference behavior |
| --- | --- |
| Graph identity | Explicit positive bigint key and unique nonempty graph name |
| Entity identity | `(graph_id, gql.graphid)` is unique across nodes and edges |
| Membership | Every entity references an existing graph |
| Endpoints | Both endpoints must be nodes in the same graph as the edge |
| Identity changes | Changing an entity's graph, ID, or endpoints is rejected |
| Node deletion | `RESTRICT` while any edge references the node |
| Graph deletion | `RESTRICT` until its entities are explicitly removed |
| Topology | Self-loops, directed edges, and parallel edges with different IDs |
| Properties | Non-null JSONB objects using SQL/JSONB semantics, not GQL semantics |
| Transactions | PostgreSQL heap MVCC, foreign-key locks, and SQL SSI |

`gql_reference.elements` holds the authoritative row for each entity.
The updatable `nodes` and `edges` views distinguish rows by absent/present
endpoints. A generated nullable `node_id` key is populated only for node rows;
the endpoint foreign keys reference that key. This enforces node-only endpoints
and a graph-wide entity-ID namespace without a second ID registry. Directional
B-tree indexes are indexes on these rows, not independent MVCC stores.

This compact representation is an oracle convenience, not a decision to replace
the target's separate node/edge Table AMs. IDs are supplied by test workloads;
there is no allocator, automatic cascade, ID-reuse policy, or public mutation API.
Ordinary administrative DDL is not restricted into a production graph lifecycle.
Foreign-key conflicts and serialization errors are surfaced, not silently retried.

## Traversal oracle

`gql_reference.walk(graph_id, start_id, max_hops, direction)` returns
`(depth, node_id, edge_ids)` for every directed walk of length zero through the
requested maximum. The reference explicitly accepts only maximums `0..3` and
directions `out`/`in`; invalid or null arguments raise errors rather than silently
truncating results. Nonpositive graph keys are invalid.

The zero-hop row exists only when the starting node exists in the selected graph.
An edge ID cannot be used as a starting node. Parallel edges remain distinct
through their edge-ID paths. Repeated nodes and edges are allowed, and a
self-loop contributes one step. The hop bound makes cycles finite.
Results have no implicit ordering; comparisons sort by depth and edge-ID path.
These are explicit **bounded-walk oracle semantics**, not ISO GQL conformance
or a decision about future GQL path modes, shortest paths, or unbounded queries.

## Usage

Inside a fresh `make psql` session:

```sql
CREATE EXTENSION pg_gql;
\i test/reference/graph.sql

INSERT INTO gql_reference.graphs VALUES (1, 'example');
INSERT INTO gql_reference.nodes (graph_id, id) VALUES (1, '1'), (1, '2');
INSERT INTO gql_reference.edges (graph_id, id, source, target, label)
VALUES (1, '10', '1', '2', 'LINK');

SELECT depth, node_id, edge_ids
FROM gql_reference.walk(1, '1', 3) ORDER BY depth, edge_ids;
```

The schema remains only in that disposable test database. It is neither an
extension-owned catalog nor an application authorization boundary.

## Validation infrastructure

| Suite | Coverage |
| --- | --- |
| `reference` SQL regression | In/out walks, parallel/self-loop/cyclic paths, graph isolation, invalid endpoints and identity changes, RESTRICT deletion, SAVEPOINT and full rollback |
| `reference_integrity` isolation | Concurrent endpoint deletion versus insertion, both commit orders and aborts, READ COMMITTED and REPEATABLE READ |
| `reference_visibility` isolation | Own writes, uncommitted/aborted deletion, READ COMMITTED refresh, old REPEATABLE READ snapshot across commit and VACUUM FREEZE |
| `reference_serializable` isolation | Empty outgoing/incoming reads followed by conflicting inserts; either commit order must abort one transaction |
| `test/t/001_reference.pl` TAP | Immediate shutdown/restart, uncommitted edge invisibility, committed in/out walks after WAL replay, full dump/restore, restored endpoint constraint |

Isolation specs are generated from the shared SQL fixture and `.spec.in`
session/permutation templates, so all suites use the same schema and traversal
definitions. Generated `.spec` files and outputs are ignored by Git.
TAP uses PostgreSQL's supplied test modules and Debian's `libipc-run-perl`.
Recovery nodes explicitly enable `fsync`, full-page writes, and synchronous
commit, disable TCP listening, and checkpoint before the transactions under test.

`make test` runs all suites in Apple Container. To run one suite after
`make shell`, for example:

```sh
sh tools/test-container.sh make -f Makefile.pgxs installcheck REGRESS=reference ISOLATION= TAP_TESTS=
sh tools/test-container.sh make -f Makefile.pgxs installcheck REGRESS= TAP_TESTS=
sh tools/test-container.sh make -f Makefile.pgxs installcheck REGRESS= ISOLATION=
```

The TAP test deliberately crashes only its own disposable cluster. It does not
stop Container services, touch host database directories, or test a production
database. Failures retain a nonzero exit status and print SQL/isolation
differences and the tails of TAP logs.

## Gates still open

This milestone establishes expected SQL results and reproducible test machinery.
It does not prove a future Table AM, Custom Scan, compaction protocol, or custom
WAL implementation correct. In particular, SQL's predicate locking does not
transfer automatically to direct adjacency reads.

R1–R6 remain gates for new physical storage formats. R4 has a concrete
**reference** identity/deletion contract and race cases. The separate
[native-v1 implementation](phase_1_storage_en.md) supplies installed allocation,
catalog/ACL/RLS/DDL policies, bounded adjacency/compaction, typed SQL APIs,
resource bounds, and its own
PITR/physical-backup/replication cases; none are established by this oracle alone.
Custom multi-page publication, GQL semantics and performance thresholds remain
outside the reference milestone.
