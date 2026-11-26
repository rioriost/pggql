# Phase 2: GQL Feature and Test Matrix with SQL/PGQ Crosswalk

[日本語](phase_2_features_ja.md)

This matrix describes the experimental pggql frontend on PostgreSQL 18.7.
It separates implemented features and tests from the ISO GQL and SQL/PGQ
crosswalk. Neither is a conformance claim. `make test` runs the SQL regressions,
isolation tests and TAP suites in Apple Container.

## Current implementation

| Area | Implemented and tested | Limits and deferred features | Acceptance evidence |
| --- | --- | --- | --- |
| SQL entry points and results | Invoker `gql.query` and transactional `gql.execute`; named JSONB parameters and up to 64 explicitly typed SQL result columns; `AS`, multiset results, `DISTINCT`, [read grouping and aggregates](phase_2a_query_en.md#grouping-and-aggregation), [grouped mutation results](phase_2e_mutations_en.md#grouping-mutation-results), and independent input and result pagination in [reads](phase_2a_query_en.md#result-pagination) and [writes](phase_2e_mutations_en.md#pagination) | No unprojected terminal sort keys with `DISTINCT` or writes, nesting of vertical aggregates, general clause chaining or SQL/PGQ; SQL output order requires outer `ORDER BY` | [`query`](../test/sql/query.sql), [`query_shortest`](../test/sql/query_shortest.sql), [`query_segmented_paths`](../test/sql/query_segmented_paths.sql), [`query_mutations`](../test/sql/query_mutations.sql) |
| Fixed read patterns | Up to four patterns and eight edge terms total; shared variables join by identity, and independent components form a Cartesian product. Directed and either-direction terms, parallel edges, self-loops, per-path `WALK`, `TRAIL`, `SIMPLE`, `ACYCLIC`, and graph-pattern-wide `DIFFERENT EDGES` and `REPEATABLE ELEMENTS` | No undirected edge storage. An either-direction read matches stored directed edges | [`query_fixed_paths`](../test/sql/query_fixed_paths.sql), [`storage_query_fixed_paths_visibility`](../test/specs/storage_query_fixed_paths_visibility.spec.in) |
| Labels and predicates | [Label expressions](phase_2h_node_labels_en.md) with Boolean operators, grouping, and `%` on nodes and edges; `IS [NOT] LABELED` and shorthand `:` in clause and inline `WHERE` and as Boolean projections in `RETURN`. Hop and iteration predicates can use already-bound outer variables during expansion or later bindings on the complete candidate in reads and bounded writes | Label predicates on single elements only. 32 tests across clause, inline, and body predicates, 32 levels of nesting per branch. Mutable target conditions in staged updates and deletes must be independently recheckable | [`query_labels`](../test/sql/query_labels.sql), [`query`](../test/sql/query.sql), [`query_shortest`](../test/sql/query_shortest.sql), [`query_segmented_paths`](../test/sql/query_segmented_paths.sql), [`storage_query_mutations`](../test/specs/storage_query_mutations.spec.in) |
| Quantified paths | Up to eight written edge terms mixing fixed terms, edge quantifiers, and [nested subpath repetitions](phase_2b_paths_en.md#bounded-subpath-repetition). Reads and staged writes may compose up to four paths. `WALK`, `TRAIL`, `SIMPLE` and `ACYCLIC`; either-direction terms choose orientation at each hop. Unbounded inputs require a reuse restriction or an eligible `WALK` with a finite selector quota | Finite components have a 64-hop bound per path. A repeated body must consume at least one hop per iteration. General history-dependent inline predicates in unbounded `WALK` are unsupported. State counts do not bound bytes or time | [`query_paths`](../test/sql/query_paths.sql), [`query_segmented_paths`](../test/sql/query_segmented_paths.sql), [`storage_query_paths_visibility`](../test/specs/storage_query_paths_visibility.spec.in) |
| Group variables | [Ordered bindings](phase_2b_paths_en.md#group-variables) from edge and path quantification; typed element arrays and ragged lists in reads and staged write results. Compound expressions can combine one-element-per-iteration groups from the same repeated body and use the same singleton `MATCH` value for every member. Clause `WHERE` compares whole mapped lists or uses horizontal aggregates that reduce each leaf independently | No implicit alignment of independent groups, or mapped lists or aggregates in inline predicates | [`query_paths`](../test/sql/query_paths.sql), [`query_segmented_paths`](../test/sql/query_segmented_paths.sql), [`query_pattern_insert`](../test/sql/query_pattern_insert.sql), [`query_mutations`](../test/sql/query_mutations.sql) |
| Named paths and path selection | Length, ordered IDs and [typed path and element-list projections](phase_2c_path_metadata_en.md). Explicit `ALL`, plus `ANY [k]` and unweighted shortest selectors per ordered endpoint pair. Fixed and supported quantified matches select each path before joining; selective `DIFFERENT EDGES` allows one path only. Clause `WHERE` follows selection. BFS for [eligible fixed-endpoint reads](phase_2d_shortest_en.md#fixed-endpoint-breadth-first-search) and for [unbounded single-term `WALK`](phase_2d_shortest_en.md#unbounded-walk) with a finite quota | Batched mutations can return original paths. Direct mutations return them only for a unique fixed match. No graph values, general path expressions, weighted search or guaranteed tie-breaking order | [`query_fixed_paths`](../test/sql/query_fixed_paths.sql), [`query_path_metadata`](../test/sql/query_path_metadata.sql), [`query_shortest`](../test/sql/query_shortest.sql), [`query_autoplan`](../test/sql/query_autoplan.sql), [`query_segmented_paths`](../test/sql/query_segmented_paths.sql), [`storage_query_shortest_visibility`](../test/specs/storage_query_shortest_visibility.spec.in), [`query_pattern_insert`](../test/sql/query_pattern_insert.sql), [`query_mutations`](../test/sql/query_mutations.sql) |
| Properties and types | JSONB properties, strict scalar casts in fixed and bounded quantified projections and SET/INSERT property values, label-scoped type/required checks via PostgreSQL `CHECK` | Predicate casts require a single fixed node; no schema-typed property storage or automatic typing in `RETURN` | [`query_property_types`](../test/sql/query_property_types.sql), [`query_property_constraints`](../test/sql/query_property_constraints.sql), [`storage_property_validation`](../test/specs/storage_property_validation.spec.in) |
| Graph DDL | Invoker [`gql.execute_ddl`](phase_2_graph_ddl_en.md) creates, replaces and drops open graphs, closed graphs and reusable named types, with optional `IF [NOT] EXISTS` for create/drop. Declarations can be copied from named types or closed graphs, or inferred from open graphs that fit the closed type rules, including empty graphs. Closed graphs enforce exact node label sets, single edge labels, scalar properties and directed endpoint pairs in GQL and SQL. An edge label can allow multiple non-overlapping pairs with the same property shape | No in-place type alteration, multi-label or undirected edge types, or graph data copying | [Inline types](../test/sql/query_graph_ddl.sql), [named types](../test/sql/query_graph_types.sql), [LIKE](../test/sql/query_graph_like.sql), [endpoint concurrency](../test/specs/storage_endpoint_types.spec.in), [type binding and copying concurrency](../test/specs/storage_graph_types.spec.in), [conditional and replacement DDL concurrency](../test/specs/storage_conditional_ddl.spec.in), [logical restore](../test/t/002_storage.pl) |
| Mutations | [Pattern `INSERT`](phase_2f_insert_en.md) creates nodes and up to eight directed edges across four paths per binding, reuses matched nodes, and computes properties from matched values. `max_bindings` permits up to 256. [SET/REMOVE/DELETE](phase_2e_mutations_en.md) accept multiple targets and affect each qualifying entity at most once. `DETACH DELETE` removes incident edges. `SET` can replace all properties and replace an edge's single label. `RETURN` can be replaced by explicit or implicit `FINISH` | INSERT does not accept quantified creation patterns. Property expressions support a scalar subset; edges cannot have multiple labels or no label | [`query_pattern_insert`](../test/sql/query_pattern_insert.sql), [`query_insert_rls`](../test/sql/query_insert_rls.sql), [`storage_query_insert`](../test/specs/storage_query_insert.spec.in), [`query_mutations`](../test/sql/query_mutations.sql), [`storage_query_mutations`](../test/specs/storage_query_mutations.spec.in) |
| Authorization and execution | Caller ACLs, node and edge RLS at every matched position and hop, statement snapshots; indexed authoritative expansion by default, deprecated Chunk Expand for eligible non-RLS owner reads | No private adjacency for RLS-active or non-owner reads; no general graph-specific cost-based planner, Custom Scan or outer SQL filter pushdown | [`storage_acl`](../test/sql/storage_acl.sql), [`storage_rls`](../test/sql/storage_rls.sql), [`query_paths`](../test/sql/query_paths.sql), [`storage_query_paths_visibility`](../test/specs/storage_query_paths_visibility.spec.in) |

## Phase 2 completion scope

- **Reads:** Include mixed fixed and quantified segments, multiple quantifiers
  in one path, and quantified subpatterns. Define whole-path modes and
  shortest selection, repetition group variables and predicate timing first.
  Build and test a reference executor over the authoritative tables before
  extending automatic strategy selection with the [foundational CBO](phase_2_cbo_en.md).
- **DDL and writes:** Include GQL graph-type DDL and general pattern writes.
  Enforce declared types and endpoint constraints in GQL and direct SQL;
  test transactional DDL and dump/restore. For writes, test bound and new
  elements, node and edge RLS, endpoint locking and statement atomicity.
  Updating results of a quantified read is distinct from the grammar of
  the `INSERT` pattern itself.
- **Standards coverage:** Track mandatory constructs and targeted optional
  features by clause or ID and implement as much as practicable in Phase 2.
  Review composition, value types, label expressions and aggregation as well;
  do not treat unassessed features or restricted subsets as conformant.
  **Keep all three deprecated settings through Phase 2.** Track SQL/PGQ here,
  but leave implementation, integration with outer SQL optimization,
  parallel traversal and operational integration to Phase 3. Capacity
  validation at hundreds of millions of nodes is not a Phase 2 goal.

## Migration from the former Fabric profile

Remove `SET pg_gql.fabric_compatibility` from clients, connection setup and
PostgreSQL configuration. It no longer selects a query dialect or blocks
writes. Use SQL privileges and PostgreSQL read-only transactions to enforce
read-only access. The old `FILTER` substitution, `ALL(member IN ... WHERE ...)`
pushdown and `CALL { FOR ... }` shortcut are no longer accepted by this
frontend. A clause `WHERE` filters after path selection; an inline predicate
within a selective path filters candidates before selection. These are not
interchangeable. See [predicate placement](phase_2m_boolean_where_en.md#non-local-inline-predicates-g041).

## Completion order for the 35 tracked feature IDs

The groups below rank the remaining implementation work, not ISO conformance.
**Scoped complete** means the feature's own behavior is verified in the
statement forms pggql supports; it does not cover missing enclosing syntax
or establish minimum GQL conformance.

| Status | Count | ISO GQL feature IDs | Main remaining work |
| --- | ---: | --- | --- |
| Scoped complete | 31 | `G002`–`G005`, `G010`–`G013`, `G017`–`G020`, `G035`, `G036`, `G038`, `G060`, `G074`, `G100`, `G111`, `GQ12`, `GQ13`, `GQ15`, `GC03`, `GC04`, `GC05`, `GE09`, `GF04`, `GG01`–`GG04` | See the individual scopes below. |
| Partial | 4 | `G041`, `G061`, `GQ17`, `GD01` | Wider predicate dependencies and unbounded traversal, remaining group expression contexts, and broader updates. |

## ISO GQL and SQL/PGQ crosswalk

The baselines are [ISO/IEC 39075:2024 (GQL)](https://www.iso.org/standard/76120.html)
with [Cor. 1:2026](https://www.evs.ee/en/iso-iec-39075-2024-cor-1-2026), and
[ISO/IEC 9075-16:2023 (SQL/PGQ)](https://www.iso.org/standard/79473.html).
For GQL, cite clauses for mandatory constructs and use the feature IDs
summarized in informative Annex D. GQL §24 Table 10, as corrected, makes
`GD01` a prerequisite for `GD02` (label changes) and `GD04` (`DELETE` with
simple expressions), not the reverse. SQL/PGQ IDs belong to that standard;
sharing an ID does not imply support for both. References for identifiers and clauses include the
[Fabric GQL matrix](https://learn.microsoft.com/en-us/fabric/graph/gql-conformance),
[Ultipa GQL matrix](https://www.ultipa.com/docs/gql/gql-conformance),
[BigQuery standards comparison](https://docs.cloud.google.com/bigquery/docs/graph-iso-standards),
and [the pinned SQL feature catalog from PostgreSQL's SQL/PGQ proposal](https://github.com/postgres/postgres/blob/2f094e7ac691abc9d2fe0f4dcf0feac4a6ce1d9c/src/backend/catalog/sql_features.txt).
The catalog is a source for IDs, not for shipping support. PostgreSQL
[reverted that implementation from 19](https://github.com/postgres/postgres/commit/2b9e1aff4d3d933ae8ee377fef22c2af9c7797e8).

**Partial** means a restricted implementation, **Scoped complete** is defined
above, and **Unassessed** means the conformance scope has not been checked.
Of the 35 tracked ISO GQL feature IDs, **31 are scoped complete, 4 remain
partial, and none are unimplemented. None are verified fully conformant**.
Outside that baseline, graph-pattern [`KEEP` (`G006`, `G007`)](phase_2d_shortest_en.md#keep-g006-g007)
has partial support: a common mode or selector for paths without their own
prefixes, subject to the same read and write limits as per-path prefixes.
The SQL/PGQ column maps the standards: **pggql implements none of these
as SQL/PGQ today**. Where there is no direct equivalent it records the
analogous SQL capability or the difference.

| ISO GQL clause or ID | SQL/PGQ ID or counterpart | pggql GQL implementation and gaps |
| --- | --- | --- |
| §14.4, §16.4, §16.7: `MATCH`, graph patterns and path concatenation | `G000`, `G034`, `G040`, `G042` | **Partial**. Connected and disconnected fixed and quantified paths in reads and staged writes, and fixed/quantified concatenation. No `OPTIONAL MATCH`. [Fixed tests](../test/sql/query_fixed_paths.sql), [segmented tests](../test/sql/query_segmented_paths.sql) |
| §16.4, §16.13: Graph patterns and `WHERE` | `G008` | **Partial**. Boolean clause predicates and inline predicates, including same-type expression comparisons. [Predicate tests](../test/sql/query.sql) |
| `G041`: Non-local element pattern predicates | `G041` | **Partial** (§16.7). Inline predicates can use other bindings in scope. Under §16.6, selective paths cannot refer to variables declared only by another path or share strict interior variables with another path. A non-selective path can test other paths, and clause `WHERE` filters after selection and the join. Predicate expressions and finite-control enumeration remain restricted. [Fixed tests](../test/sql/query_fixed_paths.sql), [segmented tests](../test/sql/query_segmented_paths.sql), [concurrent rechecks](../test/specs/storage_query_mutations.spec.in) |
| §16.8, `G074`: Label expressions and wildcard | `G070`–`G075` | **Scoped complete for `G074`**. `%` tests for a nonempty label set and composes with Boolean operators. It works in node and edge MATCH patterns introduced by `:` or `IS` and in supported labeled predicates. The surrounding label grammar still bounds names and nesting. [Label tests](../test/sql/query_labels.sql) |
| `G111`: Labeled predicate | `G111` | **Scoped complete**. `variable IS [NOT] LABELED expression` and `variable:expression` filter in clause and inline `WHERE` and return SQL `boolean` for single nodes and edges in reads and writes. Supported sort and grouping keys and `COUNT` arguments accept them. General Boolean result expressions remain outside the frontend. [Label tests](../test/sql/query_labels.sql) |
| `G002`: Different-edges match mode | `G002` | **Scoped complete**. `MATCH DIFFERENT EDGES` and its aliases enforce edge identity uniqueness across fixed paths and within one quantified path, including with selectors and in supported writes. With a selective path only one path is allowed; otherwise reuse is excluded across the join as well. [Fixed tests](../test/sql/query_fixed_paths.sql), [shortest tests](../test/sql/query_shortest.sql) |
| `G003`: Repeatable-elements match mode | `G003` (`G001` for the base mode) | **Scoped complete**. `MATCH REPEATABLE ELEMENTS` and `REPEATABLE ELEMENT [BINDINGS]` explicitly preserve repeatability unless a path mode restricts it. Applies to connected and disconnected fixed paths and supported quantified read and write inputs. [Fixed tests](../test/sql/query_fixed_paths.sql), [quantified tests](../test/sql/query_paths.sql) |
| `G010`–`G013`: `WALK`, `TRAIL`, `SIMPLE`, `ACYCLIC` | `G010`–`G013` | **Scoped complete**. All four modes accept optional `PATH`/`PATHS` per path, in `KEEP`, or in parenthesized subpaths. Local and outer constraints both apply, including on quantified terms and separately on each iteration of a repeated body. This covers fixed and terminating quantified reads and supported fixed and bounded writes. [Fixed tests](../test/sql/query_fixed_paths.sql), [segmented tests](../test/sql/query_segmented_paths.sql) |
| `G036`, `G060`: Edge quantification and bounded quantifiers | `G036`, `G060` | **Scoped complete**. `{n}`, `{min,max}`, and `{,max}` on supported edge terms and repeated bodies accept decimal, hexadecimal, octal and binary unsigned bounds with digit separators, within the 64-hop budget. Quantified edges expose ordered groups. Reads can compose fixed and quantified paths, with per-path selection before the join and a shared state budget. [Segmented tests](../test/sql/query_segmented_paths.sql) |
| `G035`: Quantified paths | `G035` | **Scoped complete**. Repeated bodies may nest and mix fixed and quantified edges within the path limits; each iteration must consume at least one hop. Nested groups preserve the order and empty lists of each invocation in reads and staged writes. Iteration predicates, modes and [`GROUP_PATHS`](phase_2c_path_metadata_en.md#order-multiplicity-and-comparison) use actual boundaries, including when an inner term makes zero hops. [Segmented tests](../test/sql/query_segmented_paths.sql) |
| `G038`: Parenthesized path pattern expression | `G038` | **Scoped complete**. Unquantified parentheses preserve binding scope, can nest, and share a node with adjacent patterns. All co-located names bind that node and all constraints apply. Named subpaths can enclose quantified terms and complete repetitions. A local mode and body `WHERE` qualify before the whole-path selector; parentheses do not introduce a local selector. [Fixed tests](../test/sql/query_fixed_paths.sql), [segmented tests](../test/sql/query_segmented_paths.sql) |
| `G061`: Unbounded quantifiers | `G061` | **Partial** (§16.11). `*`, `+`, `{,}` and `{m,}` work under an enclosing restrictive mode, `DIFFERENT EDGES`, or a supported selective path (§16.4). `DIFFERENT EDGES` with a selective path cannot include a second path. The [finite-control rules](phase_2d_shortest_en.md#unbounded-walk) limit supported predicates for unrestricted `WALK`; `max_states` applies without an implicit hop cutoff. [Path tests](../test/sql/query_paths.sql), [fixed tests](../test/sql/query_fixed_paths.sql), [shortest tests](../test/sql/query_shortest.sql) |
| `GQ17`: Element-wise group variable operations | Group bindings from quantification and related aggregates `G120`, `G840` | **Partial** (§22.7). A horizontal aggregate maps its supported scalar operand over exactly one group (§20.1, §20.9), with repeated references to that group and singleton operands allowed. Direct mapped projections, same-iteration multi-group mapping outside aggregates and per-leaf reduction of ragged lists are pggql extensions. [Segmented tests](../test/sql/query_segmented_paths.sql) |
| `GE09`: Horizontal aggregation | Related aggregates `G120`, `G840` | **Scoped complete** for supported group bindings and aggregates. Per-match `COUNT(group)` and `COUNT`, `SUM`, `AVG`, `MIN`, and `MAX` on compatible scalar member expressions. These accept `ALL`/`DISTINCT`, serve as grouping keys, sort keys, write property expressions or clause `WHERE` operands, and feed one type-compatible vertical aggregate. Clause predicates run after selection and joins; input sort keys run before input paging, grouping and result expressions afterward. [Path tests](../test/sql/query_paths.sql), [typed aggregate tests](../test/sql/query_property_types.sql), [ragged aggregate tests](../test/sql/query_segmented_paths.sql) |
| `G004`: Path variables | `G004` | **Scoped complete**. Whole paths and named subpaths can be compared by ordered identity in clause and inline predicates, including within a repeated iteration and across ranked fixed candidates. Reads and `INSERT` return, group or count these paths, including named creation paths. Fixed multi-target deletes return paths per selected binding; single-target writes require a unique fixed witness to return a path. [Path tests](../test/sql/query_path_metadata.sql), [INSERT tests](../test/sql/query_pattern_insert.sql), [mutation tests](../test/sql/query_mutations.sql) |
| `GF04`: Enhanced path functions | `G802` (`PATH_LENGTH`) | **Scoped complete** for bound paths. `PATH_LENGTH` gives the number of traversed edges. `ELEMENTS`, `NODES` and `EDGES` return the ordered typed member arrays in reads and supported path-valued write results. List grouping and `COUNT([DISTINCT] …)` use the applicable IDs without loading snapshots just for comparison. [Path tests](../test/sql/query_path_metadata.sql), [snapshot tests](../test/specs/storage_query_paths_visibility.spec.in), [INSERT tests](../test/sql/query_pattern_insert.sql), [mutation tests](../test/sql/query_mutations.sql) |
| `G005`: Path search prefix | `G005` | **Scoped complete**. A fixed or quantified path can specify explicit `ALL`, `ANY [k]`, or a shortest selector, with an optional path mode. Fixed path lists accept different prefixes per path and compose with both match modes. Selector-specific limits are tracked separately. [Selector tests](../test/sql/query_shortest.sql), [fixed tests](../test/sql/query_fixed_paths.sql) |
| `G017`, `G018`: All/any shortest path search | `G017`, `G018` | **Scoped complete**. `ALL SHORTEST` keeps all minimum ties and `ANY SHORTEST` keeps one per ordered pair in fixed reads and writes, supported quantified reads, and bounded quantified writes. Eligible single-term unbounded `WALK` also accepts anonymous or unfixed endpoints. Fixed matches select paths before joining, and path-dependent clause `WHERE` does not refill a selection. [Shortest tests](../test/sql/query_shortest.sql), [fixed tests](../test/sql/query_fixed_paths.sql), [segmented tests](../test/sql/query_segmented_paths.sql) |
| `G019`: Counted shortest paths | `G019` | **Scoped complete**. `SHORTEST k` selects up to `k` paths in increasing length per ordered pair in the same statement forms. In eligible unbounded `WALK`, reverse reachability and depth-keyed BFS distinguish an exhausted search from a cycle that can fill the remaining quota. Counts are nonnegative bigint literals. [Shortest tests](../test/sql/query_shortest.sql), [fixed tests](../test/sql/query_fixed_paths.sql), [INSERT tests](../test/sql/query_pattern_insert.sql) |
| `G020`: Counted shortest groups | `G020` | **Scoped complete**. `SHORTEST [k] GROUPS` selects every path at the first `k` distinct lengths per ordered pair; the count defaults to one. Eligible single-term unbounded `WALK` uses reverse reachability and depth-keyed BFS for multiple groups. Finite searches needing path history enumerate candidates. [Shortest tests](../test/sql/query_shortest.sql), [INSERT tests](../test/sql/query_pattern_insert.sql) |
| §14.3, §14.9, §14.11: Composition, ordering and results | `G900` `COLUMNS` and outer SQL projection and ordering | **Partial**. `ORDER BY` on MATCH expressions, including horizontal aggregates in reads, before `RETURN`; terminal ordering uses projections or aliases. Without `DISTINCT`, supported unprojected MATCH expressions, grouping keys, or vertical aggregates can also order results. No general clause chaining. [Projection tests](../test/sql/query.sql), [path tests](../test/sql/query_property_types.sql) |
| `GQ12`, `GQ13`: `OFFSET`/`SKIP` and `LIMIT` | Inner and outer SQL `OFFSET` and `LIMIT` | **Scoped complete**. Page qualified matches before projection or writes, and independently page results after `RETURN` and `DISTINCT`. Terminal paging cannot suppress writes. Counts accept all four unsigned integer literal bases and named parameters within the bigint range. General clause chaining remains unsupported. [Read tests](../test/sql/query.sql), [mutation tests](../test/sql/query_mutations.sql), [INSERT tests](../test/sql/query_pattern_insert.sql) |
| `GQ15`: Explicit grouping | Outer SQL `GROUP BY` | **Scoped complete**. Reads and writes group by singleton node/edge identity, supported projected or unprojected values, `AS` aliases, or `()` for a global group. Supports `COUNT` and typed scalar `SUM`, `AVG`, `MIN`, and `MAX` over match results or captured mutation images. Bare group variables and read path keys use ordered IDs; mapped values and horizontal aggregate keys use their result values. [Read tests](../test/sql/query.sql), [path tests](../test/sql/query_path_metadata.sql), [mutation tests](../test/sql/query_mutations.sql), [pattern INSERT tests](../test/sql/query_pattern_insert.sql) |
| §24.2 property type requirements | `G090` (property reference) | **Partial** (types and references). JSONB and selected strict casts only; standard type requirements are **unassessed**. [Type tests](../test/sql/query_property_types.sql) |
| `G100`: `ELEMENT_ID` | `G100` | **Scoped complete**. [Node and edge variables](phase_2a_query_en.md#element-identifiers) yield graph-scoped SQL `text`. Result expressions can map it over groups or pass each member's ID to a horizontal aggregate. `SET` and `INSERT` can store a singleton ID as a JSON string. Paths and arbitrary expressions are not element variable references. Numeric `GRAPH_ID` remains pggql-specific. [Query tests](../test/sql/query.sql), [quantified tests](../test/sql/query_segmented_paths.sql), [mutation tests](../test/sql/query_mutations.sql), [INSERT tests](../test/sql/query_pattern_insert.sql) |
| `GG01`: Graph with an open graph type | No direct equivalent | **Scoped complete**. `CREATE GRAPH ... ANY [GRAPH]` and `ANY PROPERTY GRAPH`, with optional `TYPED` or `::`, create graphs without element-type restrictions. [DDL tests](../test/sql/query_graph_ddl.sql) |
| `GG03`: Graph type inline specification | No direct equivalent | **Scoped complete** for supported element type declarations. `CREATE GRAPH` accepts a braced inline type, including `{}` with no element types, with optional `TYPED`/`::` and `GRAPH`/`PROPERTY GRAPH`; `CREATE GRAPH TYPE` also accepts an inline definition. The element type limits are tracked under `GG02`. [DDL tests](../test/sql/query_graph_ddl.sql), [named type tests](../test/sql/query_graph_types.sql), [LIKE tests](../test/sql/query_graph_like.sql) |
| `GG02`: Graph with a closed graph type | No direct equivalent. `G920`, `G924`, `G925` define graphs over SQL tables | **Scoped complete** for the directed single-label edge model. Inline and named closed types enforce exact node sets of zero to 16 labels, scalar properties and non-overlapping directed endpoint pairs with a shared property shape per edge label. Node and edge label implications and named, aliased and exact-set endpoint references are supported as [documented](phase_2_graph_ddl_en.md). `(=>)` references an unlabeled type; `()` is unrestricted. Edges with zero or multiple labels and undirected edge types remain unsupported. [Inline](../test/sql/query_graph_ddl.sql), [named](../test/sql/query_graph_types.sql) and [LIKE](../test/sql/query_graph_like.sql) DDL tests. |
| `GC04`: Graph management; §§12.4–12.7 | No direct equivalent | **Scoped complete**. Transactional `CREATE`, `CREATE OR REPLACE` and `DROP` are supported for graphs and named types, including `COPY OF` for types. Replacement installs an empty graph or a new type definition and does not cascade. Copying graph data (`GG05`) is a separate, untracked feature. [Graph tests](../test/sql/query_graph_ddl.sql), [type tests](../test/sql/query_graph_types.sql), [concurrency](../test/specs/storage_conditional_ddl.spec.in) |
| `GG04`: Graph type like a graph | No direct equivalent | **Scoped complete** for supported closed type declarations. `CREATE GRAPH ... LIKE` and `CREATE GRAPH TYPE ... LIKE` replay a closed graph's declaration or infer an empty, reusable type from a snapshot of an open graph. Inference keeps exact node label sets, every observed directed endpoint pair per edge label and optional scalar properties; an empty source yields `{}`. Active RLS, ambiguous metadata and unrepresentable data are rejected. No data is copied. [Derivation rules](phase_2_graph_ddl_en.md#deriving-a-type-from-a-graph), [LIKE tests](../test/sql/query_graph_like.sql), [snapshot and concurrent drop tests](../test/specs/storage_graph_like.spec.in). |
| `GC03`, `GC05`: Graph type and graph `IF [NOT] EXISTS` | No direct equivalent for GQL graph/type objects | **Scoped complete**. `IF NOT EXISTS` on supported graph/type creation and `IF EXISTS` on graph/type drop, with optional `PROPERTY`. Plain SQL object collisions, ACLs and dependencies still produce errors. [Graph tests](../test/sql/query_graph_ddl.sql), [type tests](../test/sql/query_graph_types.sql), [concurrency tests](../test/specs/storage_conditional_ddl.spec.in). |
| `GD01`: Updatable graphs; §13, §16.5 | No direct equivalent; use SQL DML on the underlying tables | **Partial**. Supported `INSERT`, `SET`, `REMOVE`, `DELETE` can end in `RETURN` or explicit or implicit `FINISH` (§13.1). SQL `gql.execute` exposes a count for `FINISH`, not GQL result rows. General statement composition, some insertion patterns and the full standard type and assignment rules remain outside this subset. Edge label replacement and JSON object parameters for replacing all properties are pggql extensions. [Pattern insert tests](../test/sql/query_pattern_insert.sql), [mutation tests](../test/sql/query_mutations.sql), [concurrent rechecks](../test/specs/storage_query_mutations.spec.in) |
| No direct equivalent (`gql.query` is a pggql-specific SQL API) | `G900`: `GRAPH_TABLE` | **Not applicable** to GQL. SQL/PGQ grammar, table mappings and integration with SQL are Phase 3. |

This table starts with implemented and planned features; it is not an
inventory of every ID. Update both languages together, record the relevant
normative requirements, syntax and semantic limits, and tests for success
and rejection. Track SQL/PGQ implementation and tests separately from GQL.
Similar syntax, another product's support, or a SQL workaround are not
evidence of conformance.

The four partial IDs were checked against the locally supplied first edition
of ISO/IEC 39075:2024. The rows above separate enforced rules, remaining
limitations and pggql extensions. Cross-check the full scope against the
corrigendum before marking them fully conformant. The ISO PDF itself is not
redistributed. The [Lean reference model](../formal/README.md) covers a subset
of these semantics, not ISO conformance or SQL-engine equivalence.

## What remains unvalidated

The [expansion benchmark](phase_2o_expand_benchmark_en.md) found the indexed
strategy faster in every measured case. The [RLS benchmark](phase_2r_rls_benchmark_en.md)
measured the additional cost of node and edge policies on the same result bag.
Neither establishes cross-engine targets or capacity at hundreds of millions
of nodes. The design calls for comparisons with Neo4j and Apache AGE using
equivalent semantics and documented resource settings before setting targets.
The [three-engine benchmark](engine_comparison_en.md#bounded-shortest-path-benchmark)
measures fixed-endpoint shortest queries and exposes the cost of exhaustively
enumerating highly branching prefixes. The
[100,000-node background test](engine_comparison_en.md#total-graph-size-at-a-fixed-search-footprint)
separates the impact of total graph size from reachable search work.
The [reachable fan-out test](engine_comparison_en.md#reachable-fan-out-at-a-fixed-graph-size)
keeps that graph size fixed and varies how many dead ends the start can reach.

[`max_states`](phase_2d_shortest_en.md#execution-and-resource-contract)
limits the strategy selected for each call. Enumeration counts every admitted
prefix; BFS counts initialized seeds, returned visible transitions, and
selected paths. A BFS probe that falls back to enumeration because of the lower
hop bound or too few ties shares the same budget. A plan change can change the
smallest successful bound; `54000` never returns a partial result. The old settings are
[deprecated during migration](phase_2d_shortest_en.md#migration-from-the-opt-in-settings).
