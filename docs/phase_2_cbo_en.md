# Phase 2: Cost-Based Graph Query Planning

[日本語](phase_2_cbo_ja.md) · [Phase 2 scope and standards crosswalk](phase_2_features_en.md#phase-2-completion-scope)

**Proposal:** Keep PostgreSQL in charge of ordinary SQL access paths and join
order. In pggql, compare only a small set of graph-specific alternatives whose
costs can be distinguished with evidence. The existing
[automatic fixed-endpoint planner](phase_2ab_automatic_planning_en.md#adoption-in-the-normal-build)
is a first slice, not a CBO for whole multi-pattern queries. The
[reference evaluator](phase_2b_paths_en.md#mixed-fixed-and-quantified-segments)
now supports mixed and multiple bounded edge quantifiers and repeated fixed
subpaths. It does not choose among graph-specific strategies or introduce
public settings. The engine also chooses
[fixed-cycle counting](engine_comparison_en.md#automatic-fixed-cycle-count)
and [leaf aggregation](engine_comparison_en.md#native-gql-automatic-leaf-aggregation)
from ordinary PostgreSQL statistics. Those decisions do not change the
server's join settings or require additional indexes. The same approach
applies to [Q4/Q5 fixed-pattern counts](engine_comparison_en.md#automatic-q4-and-q5-fixed-pattern-counts):
fold the arms of a star or reuse equivalent leaf candidates across a chain.

## Planning and execution in other engines

| Engine | Plan-time choices | Search at execution time |
| --- | --- | --- |
| **Neo4j 5.26.33** | [Node-label, relationship-type and endpoint-label counts plus index selectivity](https://neo4j.com/docs/operations-manual/5/performance/statistics-execution-plans/) inform access, expansion and join choices. [IDP](https://github.com/neo4j/neo4j/blob/5.26.33/community/cypher/cypher-planner/src/main/scala/org/neo4j/cypher/internal/compiler/planner/logical/idp/SingleComponentPlanner.scala) assembles plans scored by [estimated cardinalities and operator costs](https://github.com/neo4j/neo4j/blob/5.26.33/community/cypher/cypher-planner/src/main/scala/org/neo4j/cypher/internal/compiler/planner/logical/CardinalityCostModel.scala). Estimated endpoint cardinality and pattern shape distinguish `ShortestPath` / `StatefulShortestPath(Into)` from `StatefulShortestPath(All)`. | [`Into` operators use bidirectional BFS for a pair; `All` searches from one source to multiple targets](https://neo4j.com/docs/cypher-manual/5/patterns/shortest-paths/#operators). The [`ShortestPath` runtime](https://github.com/neo4j/neo4j/blob/5.26.33/community/cypher/runtime-util/src/main/java/org/neo4j/internal/kernel/api/helpers/traversal/BiDirectionalBFSImpl.java#L189-L207) selects the smaller frontier independently of the plan-time statistics. |
| **Apache AGE 1.8.0 (PG18 release)** | The [Cypher transformer](https://github.com/apache/age/blob/e43dc1a12b78fba4acef9835b2b10379b8d243b4/src/backend/parser/cypher_clause.c#L5632) lowers fixed `MATCH` to label relations and endpoint joins, leaving scans and joins to PostgreSQL. The benchmark's shortest-path API uses set-returning functions; their BFS layers are not separate PostgreSQL join alternatives. | The [shortest-path functions](https://github.com/apache/age/blob/e43dc1a12b78fba4acef9835b2b10379b8d243b4/src/backend/utils/adt/age_vle.c#L2801-L2818) use adjacency arrays and run BFS from the supplied source. `ALL` keeps all equal-depth predecessors; [a lower bound beyond the shortest length triggers DFS fallback](https://github.com/apache/age/blob/e43dc1a12b78fba4acef9835b2b10379b8d243b4/src/backend/utils/adt/age_vle.c#L3297-L3310). |
| **DuckPGQ / Kùzu** | The [DuckPGQ paper](https://ir.cwi.nl/pub/33317/33317.pdf) describes lowering fixed patterns to SQL joins but using specialized functions for path finding. The [Kùzu paper](https://www.cidrdb.org/cidr2023/papers/p48-jin.pdf) describes dynamic programming for graph-pattern joins, using the number of factorized intermediate tuples as cost. | DuckPGQ batches many searches via multi-source BFS over CSR. It is an example of sharing work across many endpoints, not of choosing the direction of a single-pair search. |

The lesson from Neo4j is to **distinguish one known pair from one source with
many targets**. An estimate of one row does not prove a unique endpoint.
Prove it from a bound primary key or another applicable unique constraint,
or choose based on the endpoint set actually produced. When sharing BFS work
across pairs, do not merge visited vertices from distinct sources or pattern
states unless that is semantically valid.

## What PostgreSQL 18 statistics can provide

| Choice | Standard PostgreSQL inputs | Limits |
| --- | --- | --- |
| Anchor, fixed joins, access paths | `reltuples`, unique constraints, per-column most common values (MCVs), histograms and `n_distinct`. PostgreSQL can estimate queries using the node `labels` array and typed property expressions. | `ANALYZE` is approximate. Estimated output rows are not rows or pages scanned. Statistics alone establish neither path existence nor uniqueness. |
| Fan-out at a known endpoint | pggql already uses `source` / `target` MCVs, a residual average and estimated table size. Multivariate MCVs can help known `(source, label)` / `(target, label)` combinations when planned as restrictions on the edge table. | PostgreSQL 18 [does not use extended statistics for join selectivity](https://www.postgresql.org/docs/18/sql-createstatistics.html). `ndistinct` and histograms do not give each vertex's degree for an arbitrary frontier. |
| Multiple labeled hops | Estimates or measurements at one hop can provide an initial value for later layers. | Standard column statistics do not give cross-table endpoint-label and edge-type correlations, correlations across hops, destination overlap, or caller-visible degree under RLS. |

In PostgreSQL 18.7 on Apple Container, a `native-v2` fixture had 10,000 edges:
5,000 with `source = 1` and `label = 'HUB'`, the rest labeled `OTHER` across
100 other sources, and the same target for every edge. After `ANALYZE`,
the same scan's `EXPLAIN ANALYZE` estimate for `source = 1 AND label = 'HUB'` changed
from **2,500 to 5,000 rows** (5,000 actual) with
`CREATE STATISTICS ... (mcv) ON source, label`. This verifies availability
for a single-table restriction, not a traversal speedup or a better join
estimate. See the [PostgreSQL planner statistics documentation](https://www.postgresql.org/docs/18/planner-stats.html).

## Proposed pggql implementation

1. **Keep the existing SQL as the baseline.** Keep shared bindings, selector
   scope and predicate timing in the IR. Delegate indexed anchors and fixed
   joins to PostgreSQL. For mixed and multiple quantifiers, first implement an
   authoritative reference executor. If a selector applies to the whole
   path, do not minimize the quantified segments independently.
2. **Compare alternatives at quantifier boundaries.** For connected patterns
   where either direction is valid, compare expansion from a cheaper anchor,
   search between already bound endpoints, and eligible one-to-many sharing.
   Keep the existing cheap-query path. Estimate anchor rows, candidate edge
   reads, visible transitions, distinct next vertices, and retained prefixes
   and results separately. Where they read the same transitions, compare
   indexed probes and set-based joins for larger layers. Use `EXPLAIN` to
   compare alternative SQL estimates during evaluation, not to replan
   every candidate on each layer. Include planning, memory and spill costs;
   adjust estimates within the call using layer observations.
3. **Add graph statistics only for demonstrated gaps.** Compare standard
   statistics with bounded observations of caller-visible rows first. If
   recurring skew still causes poor choices, prototype direction- and
   edge-type-specific top-degree counts or degree distributions, then joint
   endpoint-label and edge-type counts, refreshed off the write path like
   `ANALYZE`. Defer per-edge count maintenance and PGM-index until they beat
   simpler alternatives.

Keep invoker ACLs, node and edge RLS and the caller's statement snapshot on
authoritative reads. Under active RLS, pggql-specific decisions use no global
degree or label-correlation hints and no observations from other roles.
Missing or stale statistics never eliminate a candidate. Preserve
post-selection `WHERE`, the tied path bag including parallel edges, and
logical ID order. [`max_states`](phase_2d_shortest_en.md#execution-and-resource-contract)
remains an execution-strategy work limit; estimates cannot relax it or turn
an error into partial results.

Before adoption, compare exact path bags with the authoritative reference on
the same data, covering literals and parameters, symmetric and asymmetric
hubs, convergence, few and many endpoints, missing and stale statistics,
RLS, and concurrent updates. Track planning time, execution p50/p95,
estimated and actual rows, edge/node scans and buffers, spills, and charged
states and limit failures. Do not adopt a more complex planner at the cost of
slower cheap queries. Custom Scan integration with outer SQL, parallel
execution and hundred-million-node validation are outside this proposal.
