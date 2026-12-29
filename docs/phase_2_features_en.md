# Phase 2: ISO GQL Feature and Test Matrix

[日本語](phase_2_features_ja.md)

This matrix describes the experimental pggql frontend on PostgreSQL 18.7 and 19.0.
It records implemented features, test evidence, and the ISO GQL feature matrix.
It is not a formal standards conformance claim. `make test` runs the SQL regressions,
isolation tests and TAP suites in Apple Container.

## Binding tables and scalar session values

The [binding table tests](../test/sql/query_binding_tables.sql) check the order of
explicit items and the ascending order of names in `RETURN *`, including local
`LET` variables. A bare `LET` reference keeps its name. In the supported
`NEXT` and inline `CALL` forms, `YIELD` projects the completed result, after
`DISTINCT` and paging. Hidden names cannot reach earlier columns.
[Fixed pattern tests](../test/sql/query_semantics.sql) cover repeated node, edge
and path names, candidate errors and an intervening limit. Quantified patterns,
adjacent node patterns and typed element aliases in a subsequent `LET` can
still give incorrect results or fail after `NEXT`.

[Session tests](../test/sql/query_minimum.sql) check that `SESSION SET VALUE`
preserves the scalar family and numeric scale of an existing parameter on
assignment of `NULL`. A new parameter without a contextual type defaults to
nullable Boolean. `UNKNOWN` has Boolean type even when used in property writes.

For fixed reads, a page after `NEXT` operates on the preceding table.
Earlier sort keys are resolved before later `LET` bindings are introduced.
Sequential sorts retain the source fields until projection, including when
the result is an aggregate. A leading or terminal `FILTER` on a simple fixed
match has a separate evaluation stage. Intermediate filters and filters with
multiple input stages or quantified patterns still have unsupported cases.

<a id="execution-scope"></a>

## Syntax flags and execution evidence

The [flagger regression](../test/sql/query_iso_flags.sql) checks representative occurrences and character positions for all 228 optional feature IDs in the 2024 catalog. A statement can exercise multiple features. Most assertions check inclusion, with selected negative controls for extra flags. Additional controls check `GS09`, `GS17` and `GS18` from [Cor. 1 §7](https://www.iteh.asia/catalog/standards/iso/e9bee956-a206-4886-bbc7-97c3684e6f76/iso-iec-39075-2024-cor-1-2026). Verification of §24.2 minimum conformance, optional execution semantics and corrigendum changes remains incomplete.

`gql.flag` reports feature IDs and source positions. It does not execute a query, validate its data against the catalog or establish conformance. The [public API regressions](../test/sql/query_semantics.sql) cover the following cases.

| Feature | Recognized syntax | Execution and checks |
| --- | --- | --- |
| Session values | `GS03`, `GS14` | Send `SESSION SET VALUE $v = 42` to `gql.request` separately. Exact numbers, booleans and ordinary text literals persist on the connection. An initializer can copy a scalar parameter. A preceding SET takes priority over a supplied argument, which otherwise shadows the saved value for one request. A referenced argument must fit the declared type. Reassignment preserves int32 bounds and decimal scale through NULL and rejects precision loss with 22003. `IF NOT EXISTS` retains the value but still checks source names. Explicit type annotations, floating-point initializers, text containing U+0000 and general expressions remain unsupported. |
| Settings and resets | `GS04`–`GS09`, `GS15`–`GS18` | A request validates changes in order and applies them together on success. `SESSION RESET` and `SESSION RESET ALL CHARACTERISTICS` also clear parameters. Only the root schema is available. Time zone offsets accept `Z`, ±HH, ±HHMM and ±HH:MM up to ±14:00. |
| Graph references | `GS01`, `GS12`, `GE01`, `GE04` | `SESSION SET GRAPH $g = ga` retains graph identity for `USE $g` and `GRAPH $g`. Access after a drop or replacement fails with `22G11`. `CURRENT_GRAPH` uses the working graph of each branch or stage. SQL receives the name as a JSON string. Graph constructors are unsupported. |
| Binding tables | `GS02`, `GS10`, `GS13`, `GE02`, `GE05`, `GQ23` | After `SESSION SET TABLE $t = TABLE { RETURN 1 AS a }`, `RETURN TABLE $t AS t` yields `[{"a":1}]`. For `FOR r IN TABLE $t WITH ORDINALITY ord RETURN r.a AS a, ord AS j` declare SQL columns `a jsonb, j bigint`. This supports one row of aliased scalar constants and copies of such a table. Persistent named tables and general table subqueries are unsupported. |
| Procedures | Inline and named `CALL` | Inline calls execute through `gql.query`. Calling a named procedure such as `my_proc(1)` raises `0A000`. |
| Scalar types | `CAST`, `IS TYPED`, closed graph DDL | The regression checks both endpoints, overflow, fractions, Unicode lengths and byte lengths. `gql.execute_ddl` installs node and edge checks. GQL writes and direct SQL updates must satisfy the same checks. |
| Star counts | Label filters under RLS | The native counter accepts one plain edge label and at most one plain leaf label per arm. Compare the count with optimization on and off under a non-owner role, parallel edges, compound predicates and restricted node and edge visibility. |

`IS TYPED` checks the bounds of each member in forms such as `ANY<UINT8 | VARCHAR(1)>` and `UINT8 | UINT16`. Bounded unions in `CAST` and DDL are outside this support. Simple CASE also accepts WHEN IS TYPED. Direct list and record tests check element types, cardinality and fields recursively. Dynamic properties preserve exact and approximate numbers and U+0000. A direct graph value compares unequal to its name as text. The implementation-defined cross-family order (IV010) for recognized operands is scalar, graph, then binding table. Homogeneous `CASE` and `COALESCE` expressions preserve these references. Mixed graph, table and scalar result branches in those forms and explicit composite columns raise `0A000` where detected. The SQL carrier alone does not preserve the reference type. General expression coverage remains incomplete.

Integer suffixes give the bit width. For example, `INT8` covers −128 through 127 and `UINT8` covers 0 through 255.
The parameter in `INT(p)` or `UINT(p)` specifies a minimum number of binary magnitude bits.
Requests of 1–9, 10–18, 19–38 and 39 through the maximum select 32, 64, 128 and 256 bits respectively.
The maximum request is 255 for signed integers and 256 for unsigned integers. To keep existing SQL carriers,
`UINT(10)` through `UINT(18)` use 63 unsigned bits in a PostgreSQL `bigint`, with preferred name `UINT(18)`.
A value outside the requested decimal digit count can now fit the selected integer type.
Use `DECIMAL(p,s)` to limit decimal precision and scale. The integer part may have up to 131,072 digits and the fractional part up to 16,383 digits. A bounded exact assignment rejects overflow or lost nonzero digits with `22003`.
Bare `DECIMAL` retains the variable scale of SQL `numeric`. Text lengths count characters and binary lengths count octets.

A bare `CHAR` has length one. `CHAR(n)` and `STRING(n,n)` describe the same fixed interval.
`STRING` and `VARCHAR` accept zero through 131,072 characters. Explicit upper lengths above this limit are rejected.
A typed `LET` pads short inputs with spaces and can discard only U+0020 from the end.
Discarding any other character raises `22001`. Type predicates and graph constraints check the original length.
The flagger reports GV32 only for a written fixed length. Before rebuilding closed graph constraints,
check existing bare `CHAR` fields and declarations with lengths above 131,072.

An explicit CAST in `gql.request` pads short character strings on the right and truncates long
strings, reporting `01004` if any discarded character differs from U+0020. If the Boolean spelling
`TRUE` or `FALSE` exceeds the limit, the request fails with `22001`. A CAST from a string to Boolean
trims U+0020 at both ends and accepts `TRUE`, `FALSE` and `UNKNOWN` case-insensitively.
Any other spelling raises `22018`.

`FLOAT(p[,s])` accepts precision 2–52 and exponent scale 0–10. Precision up to 23 with scale omitted or at most 7
selects binary32. Larger supported requests select binary64. This changes the previous interpretation of precisions 1 and 24.
The one-argument `FLOAT(53)` remains a binary64 extension flagged as `PGGQL_FLOAT53` (V040).
The two GQL descriptors have precision and scale (23,7) and (52,10). The significands used in rounding have 24 and 53 bits.
`FLOAT32` and `REAL` use the SQL `float8` carrier. A cast or typed `LET` rounds exact input directly to the target format,
breaking ties to even. Floating widths 16, 128 and 256 are recognized only by the flagger.

After updating the extension, the table owner must run `SELECT gql.revalidate_graph_type('my_graph');` for each pre-existing closed graph with a stored declaration. It takes exclusive table locks, rebuilds both checks, and validates existing rows. A violation leaves the data and old constraints intact. Review invalid values before retrying. Open graphs and graphs without a saved declaration cannot use this operation.

<a id="write-safety"></a>

## Execution limits for writes and path alternatives

- Use concrete graph names in catalog operations. Unsupported graph parameters raise `0A000`. Executing a `$$name` substitution also raises `0A000` before it can access a parameter called `$name`.
- `gql.request` reports `0A000` for `START TRANSACTION`, `COMMIT` and `ROLLBACK`. Control the transaction through PostgreSQL or the driver. The flagger recognizes the GQL syntax.
- `DELETE` accepts a node or edge variable, including `(n)` and the identity projection `VALUE { RETURN n }`. Property access, computed values and subqueries with their own match or filter are rejected before writing.
- In a standalone `MATCH`, `|` deduplicates complete paths by node and edge ID sequences. `|+|` retains repetitions. Each branch matches its own sequence of anonymous hops or one bounded quantified hop, with common endpoint variables. Parallel edges remain distinct. All visited prefixes count toward `max_states` during recursive expansion.
- A simple one-hop label union can also preserve a shared edge variable. Nested fixed matches support one-hop alternatives with the same direction and require disjoint labels for multiset alternatives. Unsupported combinations, including mixed operators, branch-specific intermediate bindings and staged writes with branch-local target filters, fail before execution. Put common target filters in `WHERE`.
- Use `gql.execute_ddl` for `AS COPY OF`. Replacing the source itself raises `22023`. A copy into an open graph preserves the source format and edge direction. Copying a typed open graph into a closed graph is unsupported.

See the [SQL regressions](../test/sql/query_write_safety.sql), [upgrade tests](../test/t/003_upgrade.pl) and [Lean path comparisons](../formal/PggqlFormalTests.lean).

## Current implementation

| Area | Implemented and tested | Limits and deferred features | Acceptance evidence |
| --- | --- | --- | --- |
| SQL entry points and results | Invoker `gql.query` and transactional `gql.execute`; named JSONB parameters and up to 64 explicitly typed SQL result columns; `AS`, multiset results, `DISTINCT`, [read grouping and aggregates](phase_2a_query_en.md#grouping-and-aggregation), [grouped mutation results](phase_2e_mutations_en.md#grouping-mutation-results), and independent input and result pagination in [reads](phase_2a_query_en.md#result-pagination) and [writes](phase_2e_mutations_en.md#pagination) | No unprojected terminal sort keys with `DISTINCT` or writes, nesting of vertical aggregates, or general clause chaining; SQL output order requires outer `ORDER BY` | [`query`](../test/sql/query.sql), [`query_shortest`](../test/sql/query_shortest.sql), [`query_segmented_paths`](../test/sql/query_segmented_paths.sql), [`query_mutations`](../test/sql/query_mutations.sql) |
| Fixed read patterns | Non-selective `gql.request` reads on the working graph can exceed 128 patterns or written edge terms in one clause or across a chain. Shared variables join by identity, and independent components form a Cartesian product. Directed and either-direction terms, parallel edges, self-loops, per-path `WALK`, `TRAIL`, `SIMPLE`, `ACYCLIC`, and graph-pattern-wide `DIFFERENT EDGES` and `REPEATABLE ELEMENTS` | Direct SQL retains totals of 128 patterns and 128 edge terms, and 64 terms per path. Selective, quantified, and `SELECT FROM` match sources retain four patterns and eight written edge terms. The typed open layout matches undirected edges; legacy layouts store only directed edges | [`query`](../test/sql/query.sql), [`query_fixed_paths`](../test/sql/query_fixed_paths.sql), [`query_graph_ddl`](../test/sql/query_graph_ddl.sql), [`storage_rls`](../test/sql/storage_rls.sql) |
| Labels and predicates | [Label expressions](phase_2h_node_labels_en.md) with Boolean operators, grouping, and `%` on nodes and edges; `IS [NOT] LABELED` and shorthand `:` in clause and inline `WHERE` and as Boolean projections in `RETURN`. Hop and iteration predicates can use already-bound outer variables during expansion or later bindings on the complete candidate in reads and bounded writes | Label predicates on single elements only. Requests and the Flagger use the 2 MiB source budget without an additional label nesting limit; direct SQL limits each label expression to 16 terms and 32 levels. Clause, inline, and body predicates have separate budgets. Mutable target conditions in staged updates and deletes must be independently recheckable | [`query_labels`](../test/sql/query_labels.sql), [`query`](../test/sql/query.sql), [`query_shortest`](../test/sql/query_shortest.sql), [`query_segmented_paths`](../test/sql/query_segmented_paths.sql), [`storage_query_mutations`](../test/specs/storage_query_mutations.spec.in) |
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
- **Standards coverage:** Prioritize §24.2 minimum conformance and track it
  separately from targeted optional features, by clause or ID. Review
  composition, value types, label expressions and aggregation; do not treat
  unassessed features or restricted subsets as conformant.
  [ISO-based Lean modeling and proofs](../formal/README.md) are long-term
  work, not Phase 2 exit criteria.
  **Keep all three deprecated settings through Phase 2.** Advance outer SQL
  integration optimization, parallel traversal, large-scale operations, and
  performance verification (requiring traversal performance equal to or better
  than Neo4j and Apache AGE on equivalent graph data) in Phase 3, followed by
  formal verification expansion, RLS-aware native operators, parallel CustomScan,
  PostgreSQL 19 support, and release hardening in Phase 4.

## Minimum conformance audit (§24.2)

See the [clause review and executable checks (Japanese)](iso_24_2_ja.md) for the tested profile.
The [type rules audit (Japanese)](iso_types_ja.md) covers §§4.12–4.14 and 22.18–22.20.

The minimum covers the data model and requirements not gated by optional
features. The [full Cor. 1:2026](https://www.evs.ee/en/iso-iec-39075-2024-cor-1-2026)
replaces the first edition's graph-type alternative with **`GC00` or `GC04`**.
The corrected feature dependencies also require at least one of `GG01` or
`GG02` when using `GC04`; the candidate here is `GC04` with `GG01`.
An open graph has no constraining graph type (§12.4). Closed and inline
graph types (`GG02`, `GG03`) and graph sources (`GG05`) are not prerequisites
for this route. The required property and reference semantics for open graphs
remain in scope. Cor. 1 adds a `GV35` gate to byte string literals in §21.2;
they are not part of the minimum. The required `STRING`/`VARCHAR` type is a
character string type, including UTF-8 strings that contain U+0000.
The inventory below identifies boundaries and known blockers, not a clause-by-clause
sign-off or a conformance claim.

| Requirement | Current evidence and remaining work |
| --- | --- |
| Graph provisioning (§4.2.5, §12, §17, §24.2) | The `GC04` + `GG01` [catalog forms](phase_2_graph_ddl_en.md) are verified for the single-root catalog. `gql.request` creates, replaces, and drops open graphs transactionally, including names with up to 127 decoded characters (§21.3 without `GB01`). Unrelated SQL schemas do not occupy a logical graph name. When PostgreSQL `RESTRICT` prevents physical removal of `native-typed-v3` storage, the graph is still removed from the GQL catalog. Unconditional duplicate creation and missing-graph removal report `42000`; conditional removal (`GC05`) warns with `01G03` for an absent graph. This verification does not close the open-graph data model or profile-wide diagnostics. Automatic graph population (`GC00`) is not implemented. |
| Graph data model (§4, §17–§18, §19.3, §22.3, §22.12) | Fixed, non-selective reads compare same-graph nodes or edges by identity and order by graph-local ID. [Typed snapshots](phase_2g_property_types_en.md#typed-open-graphs) preserve whole properties; direct `RETURN DISTINCT`, explicit `GROUP BY`, and terminal `ORDER BY` on snapshot projections use element or ordered member identity. The new typed layout stores undirected edges and the core `-[e]-` pattern matches them in this scope. Optional undirected-only pattern syntax and the full graph-object, reference-value and property-type rules are not implemented. |
| Required property types (§4.16, §18.9, §24.2) | `STRING`/`VARCHAR`, `BOOLEAN`/`BOOL`, `INTEGER`/`INT`/`SIGNED INTEGER`, and binary64 `FLOAT` have [restricted DDL and cast support](phase_2g_property_types_en.md). [Typed open graphs](phase_2g_property_types_en.md#typed-open-graphs) preserve these kinds in storage and direct fixed-read projections. Catalog requests use that layout for new and replaced open graphs; JSONB remains the default for direct SQL creation APIs. Dynamic expressions, implicit schema typing and the full type, cast, and assignment rules remain incomplete. |
| Numeric literals, arithmetic and comparison (§19.3, §20.21, §21.2) | [Unsuffixed scientific literals](phase_2g_property_types_en.md#types-and-comparisons) and arithmetic with a typed `FLOAT` operand use finite binary64. Unary sign preserves known numeric operand types. Decimal point variants and digit separators are accepted; unsigned counts still require integer syntax. Compound and fixed-read comparisons between typed `FLOAT` and exact numbers preserve the numeric values. Exact multiplication preserves the sum of input scales; exact division uses PostgreSQL `numeric` rounding. Out-of-range products and nonzero quotients rounded to zero report `22003`. General type inference, remaining precision and scale rules, other comparison contexts, and preserving property types in open graphs remain incomplete. |
| Unicode (§19.3, §19.7, §20.24, §21, §24.2) | The UTF-8 lexer uses the server Unicode version (16.0 on PG18, 17.0 on PG19) for `White_Space` and `XID_Start`/`XID_Continue` (with the GQL underscore and format-control rules). It accepts bracketed comments and GQL escapes and checks decoded names for the prohibited §21.3 categories. Bare names use Unicode case normalization to exclude the corrected reserved-word set, including `TYPE`; general parameters also accept delimited names. The canonical name (IW023) is the exact decoded string. GQL graph names and internal names allow 127 characters; named graph types and their SQL schema qualifiers still have a PostgreSQL byte limit. Explicit `NORMALIZE` and normalization tests support all four forms using the server's Unicode tables. Supported typed and compound string comparisons use `UCS_BASIC`, without padding or implicit normalization. Full coverage of string comparison and unnormalized value semantics remains open. |
| Character string representation (§4.16.3, §18.9, §21.2) | Decoded literals, typed properties, referenced string parameters, evaluated scalar property values, and GQL property assignments enforce the 131,072-character maximum. The query text budget accommodates a fully escaped maximum-length UTF-8 literal. The [lossless SQL carrier](phase_2g_property_types_en.md#lossless-sql-transport) preserves U+0000 in literals and [`gql.query_typed` parameters](phase_2a_query_en.md#parameters-and-types), through supported projections, comparisons, character functions, conditionals and vertical extrema. The typed graph layout preserves U+0000 in stored properties and direct projections; JSONB cannot represent it. Legacy JSONB storage APIs, whole-element composites, and legacy uncast filters do not enforce the length bound. |
| Minimum query forms (§14–§16) | [Standalone `RETURN` and ambient query wrappers](phase_2a_query_en.md#standalone-return), [read-only `RETURN *`](phase_2a_query_en.md#star-projection), simple `OPTIONAL MATCH`, and [fixed clause chains](phase_2a_query_en.md#fixed-match-chains) cover parts of ambient queries. [Node and edge property maps](phase_2a_query_en.md#compound-comparisons-in-fixed-match-where) qualify fixed, non-selective reads. General expression and composition semantics remain incomplete. [`SELECT`](phase_2a_query_en.md#select) is focused (`GQ01`); `FILTER` (`GQ08`), `LET` (`GQ09`), bracketed `OPTIONAL` blocks (`GQ21`), `FINISH` (`GQ27`, added by Cor. 1), and inline and named calls (`GP01`/`GP04`) are also optional. |
| Scalar expressions (§20) | [Expressions on matched rows](phase_2a_query_en.md#scalar-expressions-on-matched-rows) support selected numeric, string and Boolean operations. `CASE` and `COALESCE` combine statically numeric arms to binary64 when a `FLOAT` arm is present; `NULLIF` preserves a `FLOAT` first operand. They do not evaluate unused arms. String functions include NFC-aware concatenation, character length, default `TRIM`, `UPPER`/`LOWER`, and `LEFT`/`RIGHT`. In requests, nonnegative fractional slice lengths keep whole character positions within the specified length. `NORMALIZE`, concatenation, and case conversion enforce 131,072 characters after normalization; only concatenation and case conversion may truncate excess U+0020. [Non-selective fixed reads](phase_2a_query_en.md#compound-comparisons-in-fixed-match-where) accept explicit casts, uncast scalar comparisons, compound comparisons, null and truth tests, and direct Boolean conditions in clause `WHERE` and inline predicates. Staged equality and ordering report `22G04` for incomparable non-null scalars. General expression contexts, result typing, numeric promotion and string length enforcement at other boundaries remain incomplete. |
| Existence and null predicates (§19.4–§19.5) | [Fixed-pattern `EXISTS`](phase_2a_query_en.md#fixed-pattern-exists) works in `WHERE`, inline node and edge conditions, input sort keys, and `RETURN` projections of fixed, non-selective reads, including inside scalar conditions such as `CASE`. It takes a graph pattern, a braced query with explicit `RETURN`, or the optional direct-block form (`GQ22`) with a sequence of `MATCH` and `OPTIONAL MATCH` clauses without paging. Shorthand with predicates retains errors after the first witness. Results reflect grouping, `DISTINCT` and paging; nested predicates can see enclosing bindings. A single fixed inner pattern can introduce its own subpaths and co-located aliases. `IS [NOT] NULL` tests singleton element and path bindings in supported contexts. Broader patterns and other expression contexts remain incomplete. |
| Basic aggregates (§4.8.2, §14.11, §20.9) | [`COUNT`, `SUM`, `AVG`, `MIN`, and `MAX`](phase_2a_query_en.md#grouping-and-aggregation) support selected typed inputs, including conditional results with a known scalar type, exact numeric literals without a cast, and Boolean and UCS_BASIC text extrema. Vertical set functions report `01G11` per eliminated null, including with top-level terminal paging and fixed `EXISTS`. The default evaluates supported ungrouped read `RETURN` items once per incoming row on a unit table; implicit grouping requires `pg_gql.legacy_return_grouping = on`. Fixed, non-selective reads allow scalar expressions containing set functions without evaluating unselected `CASE` arms. [Typed open graphs](phase_2g_property_types_en.md#typed-open-graphs) support direct vertical `COUNT(DISTINCT ...)` and lossless `MIN` and `MAX`, terminal alias ordering, explicit `GROUP BY`, `RETURN DISTINCT`, and terminal `ORDER BY` (including unprojected grouping keys and expressions functionally dependent on grouped elements) over typed element images, open properties (`gql.property_scalar`, including cross-type numeric value equality across `INT`/`FLOAT`/`EXACT`), and compound open scalar expressions, as well as compound vertical set-function scalar expressions under explicit `GROUP BY` (including >120-arm simple `CASE`). Other forms of aggregate expressions, dynamic property typing, and completion diagnostics across all nested queries remain incomplete. |
| Language and execution boundary (§6–§12, §19–§23) | The SQL DDL bridge executes consecutive graph DDL clauses atomically (§12.1), with `25G03` for a read-only transaction. [`SESSION_USER`](phase_2a_query_en.md#parameters-and-types) returns session authorization rather than the effective role. Missing referenced request parameters report `42000` before execution (§4.7.3, §22.1). Other ungated syntax, value semantics and diagnostics require audit. The SQL API is not a verified GQL program/session interface. Cor. 1 gates additional session commands (`GS09`, `GS17`, `GS18`); explicit transactions are `GT01`. |
| Implementation requirements (§24.5–§24.6) | [`gql.flag`](#static-flagger) reports selected extensions and optional syntax without executing GQL. A complete inventory of extensions and processing alternatives, implementation-defined behavior and required diagnostics remains open. |

### Remaining acceptance criteria

The minimum claim remains open until each applicable requirement has a
clause-level result. In addition to the evidence above, record these checks:

| Area | Evidence required to close it |
| --- | --- |
| Programs and requests (§4.7.3, §§6–§16) | Map each ungated form to an accepted program and a negative witness for each required rejection. Compare result cardinality, state changes, and completion status; verify no side effects on a request rejected before execution. |
| Correlated `EXISTS` (§16.3, §19.4) | The fixed-read audit covers graph-pattern shorthand, explicit nested queries, projections, clause and inline predicates, pattern maps and input sorts in both storage layouts. It checks cross-level bindings, NULL extension, static errors on empty input, and qualification errors before a later empty stage. Terminal sort keys reject nested queries. Bodies beyond the statement's inline budget are resolved statically and planned separately when reached, passing only referenced working bindings. At exactly 2 MiB in both layouts, five scopes with 128 bindings each evaluate 48,512 distinct correlated bodies, and a single scope evaluates 41,000 bodies with varying binding pairs. Independent text, expression and nesting limits still apply. |
| Schema, reference, and scalar typing (§4, §§18–§22) | Check declared types separately from observed values and SQL carriers. Compare same-kind references, NULLs, and invalidated referents across required expression contexts. Audit common types (`IW019`) and actual candidate types and precedence (`IW021`), including empty input and unused arms. |
| Unicode (§19, §21, §24.2) | Map the synchronized UTS #10, UAX #15, and UAX #31 claims to tests, separating optional UCA comparison from the language's default collation. Verify repertoire, name resolution, and string bounds in each required entrance to the language. |
| Diagnostics, Flagger, and disclosure (§4.9, §24.5–§24.6) | Check each reachable required status and description, including warning versus empty and omitted results. Enumerate accepted non-core syntax and static alternatives and verify each flag alongside a core control. Document every implementation-defined choice reachable in the declared profile, with a reason for each exclusion. |

The candidate for lossless stored properties is `native-typed-v3`, not
every layout that `gql.request` can read. PostgreSQL 18.7 public requests
compared a stored binary64 `0.1` with an exact `0.1` parameter and a
binary64 `0.1` parameter. The typed graph returned false and true,
respectively. The legacy JSONB graph, storing the decimal surrogate
`0.1`, returned true and false. Only the typed graph matched the inline
predicate against the binary64 parameter. Neither query form produced a
Flagger finding. Legacy JSONB is a compatibility layout: it loses the
stored numeric kind and cannot store U+0000. This is a storage limitation,
not a limit on the framed literals and parameters used with either layout.

For `GG01` label membership (§§16.8, 21.3, 22.5), fixed matches in both
layouts use the exact decoded label name, not case or Unicode equivalence
under the SQL column collation. The same applies in correlated `EXISTS` and
when a failed edge-label match null-extends an `OPTIONAL MATCH` row.

For fixed edge orientation (§16.7, §22.3), an independent PostgreSQL 18.7
oracle checked 332 unflagged requests and 252 optional `G043` controls.
It compared binding multiplicities for ordinary paths, comma-separated
and consecutive matches, `OPTIONAL MATCH`, and correlated `EXISTS`,
including parallel edges, self-loops, repeated edge variables, and RLS.
The native graph contained directed and undirected edges; the JSONB graph
was a directed-only control.

Non-selective fixed `gql.request` reads no longer impose the old 128-term
or 128-pattern parser ceiling (§§16.3, 16.7, 24.2). PostgreSQL 18.7
checks in both layouts covered 1,801 physical binding slots in one clause,
900 distinct edges in a single path and in a chain of 901 clauses, input
sorting, correlated `EXISTS`, qualification before inherited identity
joins, optional fallback, and RLS. A larger line with 3,600 distinct edges
and mixed traversal orientations also matched in a single path (70,996
source bytes) and 3,601 consecutive clauses (120,303 bytes), in both layouts.
At exactly 2 MiB both layouts returned
one row for 262,139 repeated edge terms, 419,423 repeated comma patterns,
and 262,139 top-level or 262,134 nested repetitions of `MATCH(n)`.
Intermediate rechecks of the same named node without filters or paging can
be elided only when RLS is inactive; the last clause remains so the
preceding clause retains its input page. In a separate singleton-graph
check, both layouts handled 12,000 independent bindings in one clause
(108,950 source bytes) and 1,500 distinct-binding clauses. Candidate batches
fence groups of at most four scans so the surrounding join sees packed
lanes rather than the individual scan columns, without changing PostgreSQL
planner settings. Wide single-clause name resolution shares the request-local
name index used by chains. Distinct, unlabelled singleton node patterns over
the same graph can enumerate their Cartesian product on demand using
graph-local ID seeks within one SQL snapshot. The optimized route requires
a simple primary key on `id`, eligible read policies if RLS is active, and
no inherited binding or incarnation lookup in that stage.
At 7,000 native bindings, the peak backend RSS reported by planner statistics
fell from 669,840 to 33,684 KiB for sparse input and from 775,352 to 106,604
KiB for a predicate that used every binding.

At exactly 2 MiB in both layouts, a single-node fixture returned the correct
result with 200,000 distinct bindings and a sparse predicate, and with
62,000 distinct bindings whose properties all contributed to a Boolean
predicate or projection. Both APIs rejected one byte over the limit.
Compiled operands read packed candidates directly and split wide records
without converting native maps to JSONB. The checks included the one-record
boundary, missing and incomparable operands, correlated captures, input
ordering, and optional null extension. With three visible nodes, the
optimized route preserved the complete result bag across stages. At
exactly 2 MiB, a predicate-free `EXISTS` over 200,000 independent bindings
found its first witness without exhausting the Cartesian product.
A repeatable-read check kept the old 32-row bag after a concurrent insert
and returned 243 rows after commit. Active volatile RLS still performed a
visibility check per binding in the singleton control.

Wide fixed reads choose packed planning by the written node and edge slots,
not the number of edge terms alone. Eligible fixed paths in one graph use
keyed SQL seeks for root nodes, outgoing edges, and incoming edges. The
iterator keeps only the current prefix. Top-level `MATCH` and predicate-free
shorthand `EXISTS` stop revisiting earlier paths once an independent
component is proved empty. Reused nodes and edges must match their original
IDs and the new occurrence's constraints. An edge can retain its original
identity and incarnation while a separate slot supplies a different path
orientation. Long paths find existing slots for the same ordered endpoints
without rescanning all earlier edge terms. If a dependent path misses, the
iterator can still try earlier bindings.

The iterator uses the caller's snapshot and privileges and requires simple
`id` primary keys. Inherited paths, `SELECT` input columns, and shared
dynamic scan inputs retain the existing route.

Both layouts verified a path of 100,000 distinct physical edges and a mixed
clause with 75,000 edges and 25,800 independent labelled nodes at exactly
2 MiB. The written queries before padding occupied 2,088,975 and 2,094,694
bytes. Native requests also reached that limit while comparing matched
node and edge references with typed parameters. Both layouts traversed
50,000 distinct physical edges out and back, reusing the node variables on
the return leg within one path or in a second comma-separated path
(2,077,833 and 2,077,843 bytes before padding). Both APIs rejected one byte
over the limit. At 900 out-and-back edges, native backend peak RSS fell
from 519,804 to 64,348 KiB; JSONB fell from 498,268 to 56,716 KiB. In the
native 1,800-edge mixed case with 900 additional bindings and typed reference
comparisons, it fell from 795,308 to 67,368 KiB. These are backend high-water
marks, not isolated planner allocations. Separate 900-edge controls verified
visible and hidden edges under active RLS in both layouts.

Both layouts also traversed 56,000 physical edges out and back at exactly
2 MiB, with 55,999 named reuses in the directed control and 56,000 when the
return leg used separate orientation slots. Both forms worked in one path
or in two comma-separated paths. A native request also compared a reused edge to a typed reference at the
limit. With one physical edge, both layouts handled 157,000 traversals with
distinct named endpoints and 299,000 with mostly anonymous endpoints at the
source limit. Before padding, these last two requests occupied 2,086,958 and
2,093,070 bytes.

With the same 2 MiB source length and a 100,000-edge path, both layouts checked
a matching inherited root, a nonmatching root, qualification followed by
identity matching, and reached `22012` before a failed identity match.
Splitting the line into two consecutive 50,000-edge clauses also returned
one row, with the second clause inheriting the join node from the first. For
the unqualified 900-edge inherited-root case, native backend peak RSS fell
from 395,532 to 60,140 KiB and JSONB from 379,136 to 55,188 KiB.
Canceling an active read from a second connection left no saved seek plans
and allowed another match on the same backend in both layouts.

For an eligible unqualified clause, keyed scans now use inherited root and
non-root nodes and physical edges directly from the packed predecessor row.
Each needed array is read once, without an SQL alias per identity check.
Required NULL inputs cannot be rebound; an optional clause still extends the
row with NULLs. Wide same-graph identity matching after a scalar qualifier
now compares the packed IDs at the paired slots instead of expanding SQL
aliases. The qualifier still runs on the local candidate first, including
when it raises `22012`.

At exactly 2 MiB, both layouts traversed 56,000 edges and retraced them in a
second clause, inheriting all 56,001 nodes and all 56,000 physical edges in
reverse order. The native case also compared typed references. Before
padding the sources occupied 2,083,778 bytes (native) and 2,083,713 bytes
(JSONB). A node-only pair of clauses inherited 115,000 distinct bindings in
reverse order at the same limit (2,077,835 bytes before padding). Each
request returned the expected single row, the Flagger reported nothing,
and both APIs rejected one byte over. At 200 edges in the two-clause case,
backend peak RSS fell from 851,788 to 37,500 KiB (native) and from 779,368 to
36,736 KiB (JSONB). The old native plan was killed at 900 edges in the
dedicated 2 GiB guest; the new plan completed at 39,784 KiB. With a scalar
qualifier, both layouts also matched the same 56,000 edges and all 56,001
nodes in two forward clauses, and 115,000 node-only bindings in reverse
order, at exactly 2 MiB. The qualified sources occupied 2,083,810 (native),
2,083,745 (JSONB), and 2,077,874 (node-only, both layouts) bytes before
padding. At the same limit, exchanging two incoming node bindings made the
qualified match empty, but a reached division by zero still reported
`22012` with its description in both layouts. At 200 edges, the qualified
request's backend peak RSS fell from 759,232 to 38,788 KiB (native) and
from 692,216 to 38,200 KiB (JSONB).

A qualified first `MATCH` in a multi-clause `EXISTS` can also use keyed
local scans before matching an enclosing binding. With 100,000 distinct
edges and exactly 2 MiB of source, both layouts returned true for the same
enclosing node and false for a different one. A reached division by zero
still reported `22012` with its description before the mismatch. The same
node matched under the eligible policies on both tables, and both APIs
rejected a one-byte excess.

An eligible unqualified `MATCH` in a multi-clause `EXISTS` can seek by
enclosing element identities, alone or with bindings from a preceding local
clause. At exactly 2 MiB and 100,000 distinct edges, both layouts correctly
handled matching, mismatched and NULL enclosing nodes and edges, including
matching and edge mismatch controls under eligible RLS. The Flagger reported
nothing for these forms, and both APIs rejected one byte over. At 200 edges
with local and enclosing inputs, backend peak RSS fell from 122,800 to
39,460 KiB (native) and from 118,092 to 39,612 KiB (JSONB).

Inline fixed `EXISTS` can reuse packed node and edge arrays across an
immediate or multiple ancestor scopes (including chains of multiple packed
scopes and mixed packed and unpacked ancestor scopes) without restoring a
SQL alias per captured binding. Eligible unqualified matches seek by those
IDs in chained and single-clause bodies, including graph-pattern shorthand,
and can combine them with local predecessor IDs in a chain. Qualified
matches still compare packed identities after qualification. Eligible
labeled node-only products also use keyed scans and reuse the exhausted ID
range of equal independent roots.

At exactly 2 MiB, both layouts correlated 56,000 distinct edges and
56,001 path nodes, and separately correlated 75,000 labeled independent
node bindings. The tests covered matching, different, and NULL enclosing
identities, qualified misses with reached `22012`, and caller RLS.
Separate controls used local predecessor bindings, clause `WHERE`,
another packed scope in a 37,000-edge nested read, non-immediate ancestor
packed scopes, simultaneous captures from multiple distinct ancestor scopes
(two packed ancestor scopes as well as mixed packed and unpacked ancestor
scopes), and plan-shared detached `EXISTS` runs (directly and inside
single, multi-scope, and mixed ancestor scopes). The Flagger was empty for
the tested forms, and both APIs rejected one byte over the limit. For a
200-edge chained capture, backend peak RSS fell from 398,668 to 39,432 KiB
(native) and from 376,724 to 39,788 KiB (JSONB).

With many competing local candidates, 98 cases at the same source limit
covered single `MATCH`, `OPTIONAL MATCH`, and graph-pattern shorthand in
both layouts. The fixtures used 56,000 captured physical edges or 75,000
captured node bindings and tested first and late matches, misses, NULL
bindings, eligible RLS, and reached inline and clause qualifiers. Optional
misses still extended the row with NULL. A 130-term baseline timed out in
20 of 24 cases at two seconds; only the early shorthand controls finished.
In the repaired boundary cases, the request took at most two seconds in
this fixture. Detached compiled-predicate and plan-shared `EXISTS` probes
from an immediate or multiple ancestor scopes also pass packed capture
arrays instead of unpacking per-binding aliases, and wide 1-pattern
shorthand probes keep static root and edge labels indexable; 56
compiled-predicate cases, 56 non-immediate ancestor cases, 128 plan-shared
cases (direct and ancestor), and simultaneous multi-scope and mixed
ancestor controls (`multi_ancestor`, `shared_multi_ancestor`,
`mixed_ancestor`, `shared_mixed_ancestor`) at 2 MiB covered single `MATCH`
and graph-pattern shorthand across both layouts (56,000 physical edges or
75,000 node bindings, including misses, NULL bindings, eligible RLS, and
reached inline and clause qualifiers), where 900-edge baselines hit `53200`
under a 1 GiB backend address-space limit. The Flagger gave no reports, and
both APIs rejected one byte over.

With active RLS, PostgreSQL still applies the caller's read policies in
both keyed path seeks and the independent node product. The optimizer only
reuses scans when all SELECT and ALL policy predicates are in a checked
set of row-local expressions, including Boolean tests and deterministic
text and text-array comparisons. Volatile or unrecognized expressions,
policy hooks and `row_security=off` keep the existing scan plan. Policy
creation, alteration and removal on the edge table waited for reader
commit even when a keyed path did not reach its edge scan.

At exactly 2 MiB, a non-owner matched 100,000 distinct edges with active
policies on both tables, and matched 200,000 independent bindings to a
single policy-visible node. Hiding a required node or edge made the
100,000-edge request empty. Both layouts produced the same outcomes; the
Flagger reported nothing, and both APIs rejected one byte over. At 200
edges with both policies active, backend peak RSS fell from 95,020 to
41,488 KiB (native) and from 92,512 to 41,524 KiB (JSONB).

These are scoped checks, not arbitrary connected or mixed execution at
2 MiB. A single input sort on 64,000 local path-node properties and
downstream `WHERE` (including inline predicates, multi-clause chains,
over-32-input bound Boolean predicates, compound predicates over
element-conditional properties and identities, captured arithmetic and
concatenation, and nested `SELECT`), `ORDER BY` (initial, input, deferred,
grouped-`RETURN` input, and non-ranked
inter-clause sorts, including multi-scope and ambient-only wide property
sorts), vertical and unit-table aggregate operands (including `SUM`,
`COUNT`, and `MIN`/`MAX` over wide scalar and element-identity conditional
operands), `CASE`/`COALESCE`/`NULLIF` element and
element-reference selectors (`plan_packed_element_selector` and property
access on mixed unit-table element extremums), element
expressions (`ELEMENT_ID`, `IS LABELED`, `GRAPH_ID`, `LABEL`, `LABELS`),
fixed-length path expressions including `OPTIONAL MATCH` paths
(`PATH_LENGTH`, `NODES`, `EDGES`, `NODE_IDS`,
`EDGE_IDS`, `ELEMENTS`, path comparisons, and path correlations), element
reference expressions (`GQL_PACKED_INCARNATIONS`),
and inherited identity joins across multiple `EXISTS` probes reading directly
from local and multi-scope or mixed-scope packed arrays without per-binding
SQL aliases passed in both layouts (see the input-sort checks below). Other RLS
expressions and other unverified downstream combinations remain open. Inherited named
paths (`G004`/`GA09`) and columns from
`SELECT` subqueries (`GQ01`) are optional and do not count as
minimum-conformance gaps. The source limit
is separate from `IL018` for quantifiers and
`IL015` for record width. `gql.flag` also inspected
299,588 edge terms, 699,041 comma patterns, and more than 209,000
consecutive clauses at the same source limit.

Read-only catalog requests still report `42000` for unconditional duplicate
creates and drops of missing graphs, as well as denied graph privileges.
`DROP GRAPH` on a name that identifies a graph type also reports `42000` with
its status description (§17.2), even with `IF EXISTS`; it does not issue the
missing-graph warning. The same kind check runs before any clause of a catalog
sequence, including when a preceding clause introduces the type.
Valid requests fail with `25G03` without applying any clause, including
conditional no-ops. In writable transactions, sequences of open-graph creates
and graph drops check graph existence and privileges before any clause runs
(§4.7.3, §12.1, §12.4–§12.5). This includes schema `USAGE` and table
`SELECT` needed to validate the existing storage on drop or replacement.
Denials report `42000` with status detail before running any DDL. This
precheck does not cover sequences that create graphs from closed or named types.

The open-graph catalog audit exercises 90 combinations of graph keywords,
type notation, and root paths for each of `CREATE`, replacement of an existing
graph, and `OR REPLACE` with no existing graph. It covers duplicate creation,
empty replacement with a new identity, dropping the graph, and rollback.
`gql.request` and `gql.flag` use the 2 MiB text budget for these catalog
statements. A 129-clause request with 127-character supplementary-Unicode
names exercises actual creation and deletion beyond 64 KiB, with Flagger
offsets counted in characters, not bytes.

The drop audit covers `DROP GRAPH` and `DROP PROPERTY GRAPH` with each of
the five root paths, with and without a dependent view (20 cases).
Rollback restores the graph identity and both node and edge references;
committed removal followed by recreation makes the old references report
`22G11`. A dependent PostgreSQL view does not block `gql.request` from
dropping or replacing a `native-typed-v3` graph (§12.4–§12.5) and can still
read the old SQL storage. A replacement is empty and uses a separate
storage schema. Direct `gql.execute_ddl` still reports `2BP01` for the same
dependency.

Node and edge [label expressions](phase_2h_node_labels_en.md) support
conjunction, disjunction, negation, and parentheses (§16.8). In `gql.request`
and `gql.flag`, expression width is governed by the shared source budget,
not the `IL001` storage cardinality. Flat operator chains are balanced, and
long uniform runs retain array-based matching. Large mixed expressions
compile to a single PostgreSQL argument rather than expanding into SQL
predicates. Regressions cover a 20,001-name node expression, nested edge
existence tests, and an optional match with a wildcard-only predicate.
Wildcards remain optional (`G074`).

In fixed reads of typed open graphs, `CASE`, `COALESCE`, and `NULLIF` can
return the chosen value without JSONB conversion. `COUNT`, `MIN`, and `MAX`
accept those results, including with `DISTINCT` on the operand.
Supported runtime checks of Boolean operands, string operands, and numeric
slice lengths raise `22G03` for an invalid value type (§4.14.4, Cor. 1:2026).
Fixed `gql.request` reads apply these runtime checks and arithmetic operand
checks to default JSONB graphs, without changing explicit casts or direct
SQL query diagnostics.
In both layouts, a focused check exercised Boolean negation and truth tests,
default trimming, character length, normalization predicates (including
simple `CASE`), substring operands, and scalar comparisons. The same
values and diagnostics were observed in projections, wide `CASE` results,
clause and inline predicates, input sorts, and nested `EXISTS`.
A wide simple `CASE` can also test normalization on a raw JSONB selector.
At exactly 2 MiB, both layouts handled 55,185 repeated normalization
tests on a matched or coalesced string, 61,678 tests on a null selector,
and mixtures of normalization and equality tests. Only a reached
normalization test checks that the selector is a string.
Clause and inline predicates, input sort keys, and projections within
`EXISTS` also handled 55,185 tests at exactly 2 MiB in both layouts.
A numeric selector still raised `22G03` with its status description in
each placement. Parentheses, negation, truth tests, equality, and
`COALESCE` around the same `CASE` also worked at 2 MiB in projections,
clause and inline predicates, and input sort keys.
Two such expressions shared the same 2 MiB request in projections,
predicates, input sorts, and correlated `EXISTS`, including ordered
`DISTINCT` results and a skipped invalid test.
Wide searched `CASE` and `COALESCE` can also test matched string properties
without using a simple `CASE` selector. Both layouts passed 360 cases
covering projections, clause and inline predicates, input sorts, and
projections within `EXISTS`, including 120 requests at exactly 2 MiB.
Reached numeric operands reported `22G03` with its status description;
unreached tests did not raise an error.
Mixing those compiled expressions with unit-table set functions in `RETURN`
also passed 72 cases across both layouts, including 24 at exactly 2 MiB.
This included `COUNT` before, after, beside, and around a compiled span,
with short-circuiting and NULL-elimination warnings.
Wide `CASE` and `COALESCE` results can also mix matched properties with
string literals containing U+0000. In JSONB graphs only a selected result
is packed into the lossless scalar carrier, keeping its Boolean, exact
numeric, or string kind. Either storage layout preserves the literal's
U+0000 and reports `22G03` with status detail for a reached non-string
result used by a string function. A 300-case check covered searched and
simple `CASE`, `COALESCE`, `NULLIF`, character length, and normalization
across projections, clause and inline predicates, input sorts, and nested
projections, including 100 requests at exactly 2 MiB.
Comparing a plain one-character fallback with U+0000 in those consumers
ran 720 requests (240 at exactly 2 MiB) without a difference in observed
values or diagnostics. Another 60 requests verified the selected scalar
kind, UTF-8 bytes, NULL, and reached or skipped type errors.
An additional 48 unflagged requests (16 at exactly 2 MiB) combined the
choices with computed property sources, nested queries, and unit-table
`MIN` and `COUNT`. A separate 120-request check (40 at exactly 2 MiB)
used the choices directly in `DISTINCT` and alias ordering and as inputs to
numeric operations, slice lengths, and truth tests. It checked the actual
row order, transformed values, and the `22G03` and `22G04` descriptions in
both layouts.
The same scalar carrier preserves a selected `FLOAT` beside a dynamic
JSONB result arm. Otherwise JSONB would turn the `FLOAT` into an exact
number before the consuming expression. Across both layouts, 108 unflagged
requests (36 at exactly 2 MiB) checked binary64 rounding, unary range,
the sign of zero, `NULLIF`, nested queries, and skipped overflow. A
compatible `jsonb` SQL result descriptor converts the scalar after
evaluation, ordering, and duplicate elimination.
Separate comparison checks ran 390 cases across both layouts, including
130 at exactly 2 MiB. They covered U+0000 ordering against a matched
string, unnormalized strings under `UCS_BASIC`, NULL propagation,
`NULLIF`, and a framed `WHEN` operand. A reached incompatible dynamic
value reported `22G04`, while a known type mismatch reported `42000`
even with empty input and a skipped branch.
Another 36 checks (12 at exactly 2 MiB) confirmed actual ascending and
descending row order and `DISTINCT` output bytes for these keys, including
NUL, an ordinary space, a nonbreaking space, duplicate strings, and NULL.
For node and edge property-map values, 384 cases across both layouts
matched, including 128 at exactly 2 MiB. The cases covered searched and
simple `CASE`, `COALESCE`, string, exact numeric and null values, and
reached or skipped dynamic type checks. They used top-level and successive
matches, explicit nested queries, and `EXISTS` pattern shorthand.
Static type mismatches found by these operand checks report `42000` in
`gql.request` (§4.7.3), including in nested reads and unused branches.
In fixed ambient requests, this includes known singleton element references
used as Boolean, arithmetic, string, or `SUM`/`AVG` operands
(§20.9, §20.20–§20.24).
The same applies to incompatible conditional result types (§22.18–§22.19).
Without GA04, explicit comparisons and simple `CASE` comparisons report
`42000` for incomparable declared types, even in an unselected arm
(§19.3, §22.13–§22.14, Cor.1 §20.7 SR2(g)).

The equality introduced by `NULLIF` does not itself require GA04
(§20.7 SR1(b), §24.3). In `gql.request`, a comparison across the Boolean,
string and numeric families raises `22G04` when execution reaches two
non-null values, as in `NULLIF(TRUE,1)`. If either operand is NULL,
the comparison yields Unknown and `NULLIF` returns its first argument.
pggql skips this comparison in an unselected `CASE` arm, a choice allowed
by §5.3.2.4 UA004.

In fixed reads of typed open graphs, a dynamically typed result arm does
not suppress diagnostics for conflicting known scalar types in `CASE`
or `COALESCE`. Open-value expressions whose built-in scalar family is
determined by an operator (such as `n.p + 1` or `n.p || 'a'`) also retain
that declared family through `CASE`, simple `CASE`, `COALESCE`, `NULLIF`,
and unit-table `MIN`/`MAX`, reporting `42000` on empty input or in unused
arms when paired with an incompatible comparison, conditional arm, or
arithmetic, string, slice-length, or Boolean operand. Direct SQL reads
retain heterogeneous framed results.
In fixed ambient requests, comparisons between a known singleton element
reference and a known built-in scalar type also report `42000`, including
in simple `CASE` and `NULLIF`.
Unary `+` and `-` on these properties preserve the numeric kind (§20.21).
Supported request arithmetic checks the simply contained numeric primaries
before applying that expression's operators. A null primary can therefore
null the expression without evaluating an earlier operation in the same term.
In the typed open graph profile, arithmetic applies the strict numeric
test when the operator is reached (§§4.14.4.2–3, 20.21). For example, if
`n.s` is a string and `n.m` is missing, both `n.s*n.m` and `{x:n.s}.x*n.m`
return NULL. Both reject the string with `22G03` when the other factor
is 1. This is the implementation's choice of when to apply the optional
repair. An unassigned record field used directly by a scalar operator
retains the original property tag, including for nested fields.
For a simple ungrouped `NEXT` (including `YIELD`), pggql keeps the frames
of open scalar leaves inside list and record constructors and of fields
projected individually. This preserves numeric tags through renaming and
allows direct field reads without converting sibling strings to JSONB.
The final SQL result can still request the previous JSONB, numeric or text
carrier for supported projections. Arithmetic now uses the retained type,
so a FLOAT calculation can return a different value or scale. Grouping,
set operations, producers with DISTINCT or ORDER BY, non-scalar leaves
and further projection of a nested record can still lose dynamic tags.
Legacy JSONB numeric conversion is part of the reached operator, not the
primary's NULL check. The guard does not suppress errors from evaluating
another computed primary, such as a `CASE` operand of multiplication or division. Direct SQL
retains its existing evaluation behavior.
Binary arithmetic on dynamic properties computes in `numeric` for two
exact operands and produces binary64 when a runtime operand is `FLOAT`.
These numeric operators report `22G03` for non-numeric inputs. Arithmetic
results are usable in supported predicates, projections, and vertical `COUNT`,
`MIN`, and `MAX` without changing the property map format.
CASE, COALESCE, list and record constructors share type descriptors with
type predicates (§§22.18–22.20). For example,
`CASE WHEN TRUE THEN [1] ELSE [2e0] END IS TYPED LIST<FLOAT>` is true.
Record fields combine by name regardless of declaration order. Top-level
RETURN can project heterogeneous alternatives independent of row values
as JSONB. Vertical and horizontal COUNT, MIN, MAX and COLLECT_LIST use the
combined type. Typed LET tries compatible destinations in precedence order.
Fixed-pattern SET can update multiple typed nodes and edges using their
original values for every right-hand side. SQL tests cover
constrained NODE, EDGE, GRAPH and TABLE references.
See [examples and limitations (Japanese)](iso_types_ja.md).
Supported request character concatenation checks all simply contained primaries
for NULL before applying the chain's concatenation operators (§20.23).
Parenthesized primaries keep their own evaluation and diagnostics.
For `gql.request`, `CASE` and `COALESCE` with statically known exact numeric
scales preserve the largest declared scale (§22.19), including in downstream
arithmetic. Branch selection remains lazy (including in `captured_lazy_rhs`
captured arithmetic with a leading `CASE`, `COALESCE`, `NULLIF`, parenthesized
signed conditional primary, or compound arithmetic seed, which still statically
rejects incompatible conditional arms and incomparable `NULLIF`/`CASE` operands
including open-value versus element-reference comparisons with `42000`; over-320/512-term literal integer addition replay, foldable
leading integer products, and ASCII string literal concatenation suffix folding
also work in fixed-read `WHERE`, `EXISTS`, and wide `CASE` expressions while
keeping compacted products, quotients, sums, and string suffixes distinct in
shared `EXISTS` plans and preserving the 320-term limit on non-fixed and write
predicates).
In fixed ambient results and supported property and comparison expressions,
the request planner rejects `CASE` or `COALESCE` arms that would combine known
node and edge types, or a known element reference and a known built-in scalar
type. `NULL` (including unit-table `MIN`/`MAX` over untyped `NULL` operands,
preserving `01G11`) and valid same-kind element or supplied element-reference
parameter results (including unit-table `MIN`/`MAX`, `COUNT`, and conditional
`SUM`/`AVG` operands over narrow, wide, split-unit, and packed conditionals that
mix matched elements with supplied element-reference parameters) are unaffected.
Explicit `GROUP BY` keys, grouped aggregate operands, `RETURN DISTINCT`
projections, terminal `ORDER BY` keys, and `SELECT ... FROM CURRENT_GRAPH { ... } WHERE ...`
over multi-packed-scope fixed `MATCH` blocks in fixed `gql.request` reads also
support over-512-term conditional compaction, captured arithmetic and
concatenation, literal integer addition replay, and hybrid/compiled evaluation,
evaluating unprojected `SubLink` keys and `COUNT(DISTINCT ...)` operands once
in a `LATERAL` fence while reporting static `42000` and `0A000` diagnostics
before the `54000` scalar-term limit on wide `RETURN`, `GROUP BY`, and
`ORDER BY` expressions.

The ambient linear query form (§14.3) accepts brace-enclosed read queries,
including wrapped queries in `EXISTS`. A fixed, non-selective request that
ends after `MATCH` and successive input sorts without a `RETURN` is a
static `42000` error with the status description, not a paging limit or an
unsupported-feature error. An invalid continuation, such as a misplaced
`WHERE`, stray identifier, or `NEXT` before `RETURN`, also reports `42000`,
including in `OPTIONAL MATCH` and explicit `EXISTS` queries. Recognized
optional continuations remain distinct from syntax errors. The direct SQL
diagnostic is unchanged. The SQL
read API accepts an omitted initial graph (`NULL`). Graph-independent queries
use the unit input, and ambient graph patterns require a working graph
(§4.5.2, §16.4). By contrast, `SELECT` is a focused linear query statement
gated by `GQ01`, including when nested. Direct
`EXISTS` match-block shorthand is gated by `GQ22`, even for one `MATCH`;
the bare graph-pattern form is not gated by `GQ22`. Cor. 1 leaves these gates intact.

Undefined and out-of-scope bindings in fixed, non-selective ambient reads
report `42000` (§4.7.3, §20.12), including in nested `EXISTS` and input sort
keys. This does not change binding visibility. Top-level leading sort
expressions run only after planning the remaining read, so they cannot
mask a binding or working-graph error detected during planning (§4.7.3).
`gql.request` also validates the SQL result descriptor before evaluating a
leading sort. A wrong SQL column count or type raises `42804` without
evaluating the sort keys or emitting warnings from them. This is a SQL
transport check, not a GQL typing rule, and does not change `gql.query`.
In an unflagged read with a leading `COUNT(NULL)` sort and an empty
subsequent `MATCH`, the request reports the `01G11` warning separately
and uses `02000` for the empty result (§4.9.3).

Buffered chains with input sorts or nested `EXISTS` projections on
PostgreSQL 18.7 emitted 129 warnings for 129 reached `COUNT(NULL)` operands
in both layouts, with primary
completion `01G11` for a nonempty result and `02000` when a later match
emptied it. An empty initial match emitted no warnings.

An unflagged set-function audit ran 15 requests per layout (§20.7, §20.9).
Although `NULLIF(NULL, 1/0)` cannot return a non-null value, reached
`COUNT`, `MIN`, and `MAX(DISTINCT ...)` operands still reported `22012`
with status detail, including in an input sort and a nested `EXISTS`.
Empty input and skipped branches did not evaluate the failing operand.
Actual NULL elimination by `COUNT`, `SUM`, and `AVG` produced both a
warning and the primary completion `01G11`; `SUM(NULL)` and `AVG(NULL)`
without a determined numeric operand type reported `42000`.

In both native typed and legacy JSONB layouts, eight unflagged request
cases checked parameter scope (§§4.7.2–4.7.3, §20.4, §22.1). `$n` can
change between calls and remains distinct from the `MATCH` binding `n`,
including inside a nested `EXISTS`. Escaped, extended, and case-distinct
names resolve by exact decoded spelling; composed and decomposed names
remain distinct. A typed Boolean NULL is a supplied value. An omitted
parameter does not reuse a previous value and reports `42000` even on
empty input or in an unused arm or nested query, without a warning
from an earlier sort. In a separate runtime control, a reached `01G11`
followed by `22012` did not leak into the next request's `00000` completion.

Declaring a name for both a node and an edge in one fixed graph pattern,
including in `OPTIONAL MATCH` and nested `EXISTS`, reports `42000` (§16.4).
For `gql.request`, this diagnostic also covers incompatible shared reference
types between fixed ambient `MATCH` clauses or a fixed `EXISTS` and its
enclosing scope, even with no incoming rows (§4.7.3, §16.3, §22.13).
A missing scalar operand before a closing delimiter or comma, or at the end
of a program, is a syntax error (`42000`), not an unsupported feature.
Punctuation that cannot start an operand and a `CREATE GRAPH` clause that
ends without a graph type are also syntax errors.
A bare `@` or one separated from the opening quote by whitespace or a
comment is a syntax error. An immediately adjacent `@` and opening quote
introduce a no-escape string literal or delimited identifier (`GL11`, §21.2).
A `\` outside a quoted sequence or comment is also a syntax error in a
request; quoted escapes and the direct SQL and Flagger diagnostics are unchanged.
In supported request syntax, `?` is a syntax error where no questioned path is permitted,
including as a scalar operand, alias, or graph name. A questioned edge or
parenthesized path of positive minimum length is still recognized as
unsupported (`G037`, §16.7).
Likewise, a tilde used as an operand, alias, or graph name is a syntax error.
Recognized tilde edge delimiters in match patterns, inserts, or edge type
patterns still report `0A000`; the tilde forms are not executed.
Malformed simple `CASE` suffixes such as `WHEN IS TRUE` or `WHEN IS NFD`
without `NORMALIZED` report `42000`, even in unused branches. Use `WHEN TRUE`
or `WHEN = TRUE` for equality. Recognized optional `IS` predicates that
are not implemented in simple `CASE` still report `0A000`.
For requests, read and graph-catalog programs report `42000` for an incomplete
`NEXT` continuation (including a malformed `YIELD` list) or extra tokens after
`COMMIT` or `ROLLBACK`. A catalog-modifying statement must be alone in its
statement block (§9.2). A catalog statement followed by `NEXT`, or a read
followed by `NEXT [YIELD ...] CREATE` or `DROP`, therefore reports `42000`,
not `0A000`. Consecutive catalog clauses without `NEXT` still form a single
statement. Other recognized unsupported continuations, such as a read
followed by `NEXT RETURN`, still report `0A000`. Neither error runs the
preceding program or closes the session; the boundary check does not parse
the unsupported next statement.

[`gql.request`](phase_2a_query_en.md#request-sessions) initializes a
session for the SQL session authorization role. The initial home graph
is retained by identity, graph privileges are checked as the effective role,
and the default session parameter dictionary is empty. Supported linear
graph catalog programs use the same boundary, return no rows, and are atomic
in the caller's PostgreSQL transaction. Supported parsers report lexical and
grammar errors as `42000` for requests. Denial of the underlying graph read,
create, or ownership privileges also reports `42000` with its standard
description in `DETAIL`; denial of `EXECUTE` on the SQL API remains `42501`.
An unset initial graph fails ambient graph access with `42000`. Access to a
session-held graph whose referent was dropped or replaced reports `22G11`
with its standard description instead (§4.4.4).
The direct SQL bridges retain their diagnostics. Standalone and terminal
`SESSION CLOSE` end the logical session on success, without disconnecting
PostgreSQL or ending the surrounding SQL transaction (§6, §7.3).
In both open-graph storage layouts, doubly braced ambient reads returned one
row (`00000`) or no rows (`02000`). An incomplete wrapper, an unbound
parameter on empty input, and a wrapped read followed by a catalog `NEXT`
reported `42000` with status detail before evaluation.
General program and session semantics remain incomplete.

`gql.request` always uses unit-table semantics for supported ungrouped reads,
including nested `EXISTS`. `pg_gql.legacy_return_grouping` affects only direct SQL.
Without legacy grouping, fixed chains qualify local
candidates before joining shared names to the incoming bindings (§16.3),
including in fixed `EXISTS`. Direct unit-table `MIN` and `MAX` preserve singleton
node and edge references and report `01G11` for nulls. They also accept
same-domain reference conditionals in fixed, ungrouped `RETURN`. Fixed, non-selective
reads also allow scalar properties, JSONB parameters, and supported scalar
conditionals as vertical `MIN` and `MAX` inputs. These extrema preserve the
operand's SQL type without inferring a GQL type from the rows.
Fixed `WHERE` and inline predicates compare a cast property with an uncast
property, or numeric properties cast to different types, by value (§19.3).
Fixed `RETURN` also compares JSONB-backed `COUNT(DISTINCT ...)` operands
within each group, reporting `22G04` for incompatible scalar kinds (§20.9).
Exact `AVG` divides the exact total before rounding, even when the total
exceeds `numeric` range (§20.9, `ID096`). Requests set the declared result
scale from the operand declaration, not the retained values. In standalone
requests, unselected conditional arms do not evaluate unit-table aggregate
operands. Compiled unit-table `SUM` of `INTEGER` preserves its widened
`BIGINT` result (`ID095`) in downstream arithmetic, including inside fixed
`EXISTS`. Negating a sum of the minimum `INTEGER` yields `2147483648`;
`MIN` and `MAX` of that input still retain the `INTEGER` range. Typed
`FLOAT` sums accumulate exact binary64 values and check the final range
before rounding (§20.9). Comparisons, null tests, and simple `CASE` selectors and comparands
can consume same-kind, same-graph references selected by `CASE`, `COALESCE`,
and `NULLIF`, including unit-table and explicitly grouped extrema (§19.3, §20.7).
Explicitly grouped `RETURN` compound scalar expressions also preserve dynamic
scalar selection and comparison for `MIN`/`MAX` over open properties and mixed
conditionals, and static `42000` diagnostics for invalid property sources inside
`MIN`/`MAX` and `CAST` operands. Fixed ungrouped
`RETURN` with legacy grouping off can project these conditionals, also in
fixed `EXISTS`. The selected image preserves its stored properties and uses
its ID for `DISTINCT` and terminal alias ordering. Fixed `RETURN` can also
pass such conditionals without nested set functions to `COUNT`; `COUNT(DISTINCT ...)`
uses reference identity, and eliminated nulls report `01G11`. General reference
typing remains incomplete. A [request SQL result column](phase_2a_query_en.md#parameters-and-types)
can carry the reference itself instead of an element snapshot (§14.11) for
a singleton `native-typed-v3` binding, a conditional that selects one (including
split over-512-term arms), or a
unit-table `MIN`/`MAX` of such a binding or conditional.
Fixed reads can access a property of a selected
same-domain reference (§20.11), including a unit-table extremum in ungrouped
`RETURN`. The selected property retains its original representation.
Fixed ambient requests reject statically known scalar property sources and
untyped null expressions used as property sources with `42000`, including
in nested queries and on empty input (§20.11, §21.2). A null value with a known
node or edge reference type still yields a null property. New
[typed open graphs](phase_2g_property_types_en.md#typed-open-graphs) enforce
the node and edge property count limit (`IL002`) at storage time.
Fixed ambient requests can also order input rows by a `CASE`, `COALESCE`,
or `NULLIF` that selects a node or edge from a single graph and element kind
(§14.9, §16.17). Wide element-selecting conditionals exceeding 512 scalar terms,
unit-table `MIN`/`MAX`/`COUNT` over them, and outer element conditionals combining wide
element-selecting arms, unit-table `MIN`/`MAX` arms, and shared-SQL or non-SQL `EXISTS`/`NOT EXISTS` predicates also work as input sort keys,
top-level `RETURN` element-value and element-reference projections (including
`RETURN DISTINCT` and terminal `ORDER BY`), identity comparisons, simple `CASE` operands, property sources,
and hybrid inputs inside enclosing wide `CASE`/`COALESCE` expressions, reading directly from
packed arrays when spanning multiple packed scopes. This includes inherited bindings in fixed `EXISTS` and does
not require `GQ14`, which applies to result sort keys.
Fixed non-selective `RETURN` queries use GQL scalar comparisons for terminal,
pre-`RETURN`, and inter-`MATCH` ordering, with `22G04` for incomparable keys
even before an empty page (§16.17, §19.3). Requests check later dynamic
scalar keys even when earlier keys already distinguish the rows.
Input and terminal `ORDER BY` in these requests do not share the
`RETURN` column limit or the result-expression term budget. The term limit applies
separately to each sort key, and fixed `gql.request` reads also compact and
evaluate wide conditional expressions (>512 scalar terms) in explicit
`GROUP BY` keys, grouped aggregate operands, and terminal `ORDER BY` keys
(fencing `SubLink`-bearing unprojected keys and `COUNT(DISTINCT ...)` operands
once via `LATERAL`). Sort keys in fixed requests stay in SQL rather
than consuming the path executor's 256-input budget. Initial ordering on the
unit table evaluates every key on the single surviving row without generating
one SQL column per key. For fixed requests without explicit grouping, wide
multirow input sorts use bounded batches before `RETURN` or the next `MATCH`,
including inside fixed `EXISTS`. The batches preserve lexicographic priority,
per-key NULL placement and dynamic-domain checks without putting all the keys
in one PostgreSQL target list. Fixed ambient request plans also grow their SQL
argument storage as needed, including for correlated subqueries. PostgreSQL
18.7 checks also exercised over 6,200 input keys. A wide input
sort on only local properties of a packed match can rank each key with
the GQL scalar comparator, then sort by those ranks in key order. It reads
the packed lanes without a SQL join alias or output column for every key.
Both layouts verified a single sort of 64,000 distinct path-node properties
at exactly 2 MiB (2,089,837 bytes before padding in the basic case).
Controls covered a following `MATCH`, fixed `EXISTS`, equal numeric values,
NULL placement, a reached `22G04` in a later key, and the same key with the
incompatible row hidden by RLS. Both APIs reject one byte over. This does
not cover arbitrary dense compound keys. The source and per-expression
limits still apply; the 64-key limit for direct SQL and `SELECT` is unchanged.
Eligible non-aggregate compound input keys can use the bounded scalar
compiler without containing `EXISTS`; on a packed fixed-length `MATCH`
or across multiple packed and mixed ancestor scopes,
their inputs also read directly from the packed arrays rather than unpacked
binding aliases. Searched `CASE` and `COALESCE`
worked at exactly 2 MiB in both layouts, including leading and inter-`MATCH`
sorts and correlated `EXISTS` bodies. Eligible wide compound keys can also
use aggregates over the unit table of each current row (§16.17, §20.9).
PostgreSQL 18.7 checks in both layouts covered a chain of aggregate
comparisons at exactly 2 MiB, correlated `EXISTS`, properties of an
element-valued `MIN`, and per-row `01G11` warnings. Both APIs rejected
one excess byte. Reached errors remain observable even when a later
match returns no rows. Wide `CASE`, `COALESCE`, and captured arithmetic can
also be operands of unit-table and vertical aggregates or compound set-function
expressions in input keys, ungrouped `RETURN`, and `RETURN` with explicit `GROUP BY`
(including conditionals exceeding 512 scalar terms, split expressions containing
`EXISTS`, enclosing over-512-term conditionals or unit-table and vertical aggregate expressions
wrapping nested over-512-term non-SQL conditionals, unit-table aggregates guarded by
`unit_row_guard` in unselected branches, and initial, inter-`MATCH`, or multi-packed-scope deferred input sort keys
combining set functions or `EXISTS` with over-512-term expressions). The aggregate receives the
operand's resolved scalar type rather than a JSONB projection carrier.
Terminal `ORDER BY` is unchanged.
Successive input `ORDER BY` statements (§14.9) have a stage limit separate
from the result column limit. In `gql.request` and `gql.flag`, successive
unpaged sorts with only typed literal keys treat every row as a peer; these
stages can be combined after parsing their keys and recording flags. Both APIs
accepted at least 149,793 such statements at exactly 2 MiB on the unit table, after or between
fixed `MATCH` clauses, and inside fixed `EXISTS` in both open-graph storage
layouts. Fixed-match sequences also combine unpaged sorts on the same plain
property, direction, and NULL placement. The retained stage still evaluates
the key and reports incomparable values. Both APIs accepted exactly 2 MiB
with at least 99,860 such stages after `MATCH`, between fixed `MATCH`
clauses, and inside fixed `EXISTS` in both layouts, and rejected an extra
byte. Long sequences on the initial unit table of a request or a fixed,
non-selective `EXISTS` are annotated before execution and run in SQL
batches of at most 32, passing only whether the unit row survived. `EXISTS`
batches receive typed captures from the current invocation. Both APIs
accepted exactly 2 MiB with 139,808 computed sort stages on the initial
unit table, 110,411 distinct arithmetic keys before `MATCH`, or 87,838
distinct keys correlated through an enclosing `EXISTS`. The graph cases
worked in both storage layouts, and both APIs rejected an extra byte.
Fixed, non-selective requests also split more than 64 retained stages after
or between `MATCH` clauses into SPI statements of at most 16 stages. This
works before grouped `RETURN` and inside fixed `EXISTS`. A spillable working
table carries each binding row and its current ordinal, not the previous sort
keys. The statements bind only the parameters they use. A nested sequence
uses the current invocation's captures and runs only when reached. At exactly
2 MiB, both layouts handled 113,356 alternating property sorts before
`RETURN`, 113,354 between `MATCH` clauses, 95,827 stages including distinct
arithmetic keys before grouped `RETURN`, and 72,694 distinct correlated
arithmetic keys after `MATCH` inside `EXISTS`. Both APIs rejected an extra
byte. The other fixed nested shapes reached 113,352 or more retained stages.
An enclosing `SELECT` (GQ01) prevents a nested `EXISTS` from using these
batches. When its initial or post-`MATCH` input sequence exceeds 64 retained
stages, the request planner reports `54000` with the request exception marker
and the description `error: program limit exceeded`.
Direct SQL retains its 64-stage limit without these reductions or batches.
For terminal `ORDER BY`, fixed requests reuse repeated projected-column keys
after name resolution, without dropping a later scalar domain check.
A PostgreSQL 18.7 check at exactly 2 MiB accepted 1,048,553 repetitions, kept
the first direction and later tie-breaker, and rejected one excess byte in
both the request and Flagger APIs. `DISTINCT`, correlated quoted `RETURN *`,
and `22G04` and `42000` diagnostics were checked separately.
Fixed ambient `RETURN` lists in requests and the Flagger also apply the
scalar term limit separately to each item, not to the result record as a
whole (§14.11). This includes nested `EXISTS`. See IL015 for SQL width limits.
In fixed-length `RETURN` and fixed, non-selective predicates (clause and inline `WHERE`, including inside `EXISTS`), a flat prefix of additions and subtractions of plain
decimal integer literals (up to 19 digits each, optionally signed) is folded
before the scalar term limit when necessary, while preserving the ordinary term limit on non-fixed and write predicates and evaluating folded or replayed integer additions inside wide bytecode conditionals, predicates, and input `ORDER BY` keys. The source budget bounds every
intermediate value well within the exact `numeric` range; the accumulator
widens when `int64` no longer suffices. At exactly 2 MiB, PostgreSQL 18.7 accepted
up to 1,048,569 additions and 209,711 subtractions in both layouts, as well as
80,657 pairs including signed 19-digit operands. Further
checks at that boundary covered parenthesized factors, `CASE` arms, `SUM`
operands, and `RETURN` inside unit-table and fixed-match `EXISTS`. In shared
plans each reached body binds its own folded value rather than the model's.
Foldable forms also include a leading integer product and integer products on
the right of addition or subtraction. The factors may have unary signs and have
up to nine decimal digits, except for the first factor of a leading product,
which is kept separately and may have up to 19. Every intermediate magnitude
in the collapsed part must fit `int64`. In both layouts, exactly 2 MiB
accommodated 1,048,569 leading multiplications and 524,284 added products.
The same boundary accommodated 524,284 added exact quotients and 349,523
added terms that mix multiplication and division. The factors follow the
same nine-digit bound, the intermediate magnitudes must fit `int64`, and
each division before the last operator must yield an integer. A final
fractional quotient is rounded at scale 1000 before summing; an integral
quotient still contributes that scale. A leading literal chain of divisions
by `1` or `-1` can collapse to one division, preserving its sign and scale.
A leading exact zero can retain a zero product with these integer factors
even when multiplying the factors separately would exceed the folding bound.
Both APIs rejected one more byte.
Outside nested `EXISTS`, a parameter or a direct matched property can also
start a run of multiplications by unit factors or a run of divisions by unit
factors. Either run collapses to one operation with the combined sign.
The same initial values can start a wide sequence of additive terms. The
evaluator applies those terms in order, preserving intermediate
overflow, `FLOAT` rounding, and open-property numeric conversions. It does not
add a single folded delta to the initial value.

In fixed request projections, including projections inside `EXISTS`,
a run of additive right terms
can capture up to 255 distinct simple terms within the shared scalar budget,
mixing request parameters, direct matched properties, and plain unsigned
decimal integers of up to 19 digits. The binding and property key independently
accept bare, backtick-delimited, or double-quoted names, including escapes.
A standalone double-quoted string is not a property reference.
A captured term can contain up to 255 factors of those forms, subject to the
shared scalar term budget for the distinct terms. The first and subsequent
factors can carry a unary sign, and individual primaries can be parenthesized.
For example, `-($p)`, `(-$p)`, and `-(-$p)` retain the signs on their
respective sides of the grouping boundary.
Subtraction followed by a single negative factor still requires a separator.
Parenthesized expressions joining supported decimal integers with `+`, `-`,
or `*` can also be captured as factors, as can scientific literals without
a decimal point.
A captured term led by an unsigned parameter can multiply it by one or more
signed unit literals; their combined sign is applied by its additive
operator. Each operator uses its own input in source order.
A captured `NULL` term, including a literal `NULL`, guards its left
expression, but does not suppress a unary sign or other operations in
subsequent terms. A literal `NULL` factor participates in the whole product's
NULL guard without suppressing independent primary evaluation. A wide
additive chain can also use a parenthesized calculation over matched
properties, parameters, and supported numeric literals, either as a right
term or inside its product. The same positions
accept `COALESCE` and `NULLIF` over the supported simple inputs described
below. The initial value can use simple operands, arithmetic, or bounded
`COALESCE` and `NULLIF` over literals, parameters, and direct properties.
It can also use a bounded searched or simple `CASE` with scalar leaves
as results. Searched conditions can use Boolean inputs, comparisons, NULL
and truth tests, and `AND`, `OR`, and `NOT`. Simple `CASE` can test several
values in one `WHEN`. The tests keep their short-circuit order, but declared
operand types are checked before evaluation, even if the `CASE` is skipped.
A right term or a factor of its product can also use a bounded searched or
simple `CASE` over literals, parameters other than element references, and
direct properties. Searched conditions can combine Boolean inputs,
comparisons, and NULL tests with `AND`, `OR`, `NOT`, and grouping; truth
tests can also use a grouped Boolean condition. A simple `WHEN` can list
several scalar candidates, comparisons, or NULL tests. The bounds apply
to the entire condition and candidate list, not to each part separately.
The right terms are examined from the end until a `NULL` term suppresses
its left prefix, including the initial value. The remaining operators run
in source order. Properties in an
unselected choice or an unreached term are not checked for string length;
reached comparisons and selected properties still enforce that limit.
A string-valued fallback does not change a selected number's kind; a
selected string reports `22G03` when a numeric operation reaches it. In the
legacy layout, captured JSONB properties are converted only when their operation
is reached, including in short sums. Both layouts accepted 209,711
property/parameter pairs, 149,792 pairs of properties on distinct
bindings, and 419,427 unit-scaled exact parameter terms at 2 MiB.
For the immediate integer replay path after a dynamic initial value,
every division must yield an integer and the final magnitude must fit
`int32`.
A long product or quotient can replay its individual operations. The first
primary can be a computed value, such as a conditional or parenthesized
arithmetic expression. Subsequent factors can capture up to 255 distinct
supported forms within the same budget. The term checks
all primaries for `NULL` before applying any unary sign or binary operator.
An independent computation inside a primary still runs before that guard.
A later factor may also group `+`, `-`, or `*` over simple matched
properties, parameters and supported numeric literals. The product evaluates
each distinct group as a primary and replays its outer operations in source
order. A later `COALESCE` factor can select among those same simple operands
without changing the selected value's numeric kind or the product's NULL
guard. A later `NULLIF` factor can compare two such operands or a bare `NULL`.
It preserves the first operand's kind when it does not select NULL. Its
comparison is part of the primary and still runs if a different NULL factor
guards the outer arithmetic. The bounded searched and simple `CASE` forms
described above can also be later factors of standalone products or
quotients. A NULL factor suppresses the product's operators, not comparisons
or other independent evaluation inside the `CASE` primary. Computed lookups,
compound choice arguments, and arbitrary nested arithmetic remain outside
this capture.
Plain integer terms and factors count Unicode decimal digits like ASCII
digits, not by their UTF-8 byte length. Source positions keep their original
character offsets.
Its last factor can be a parenthesized expression containing division of
bounded decimal integers; that computation remains independent of the
outer term's `NULL` guard.
At 2 MiB, both layouts handled 1,048,565 nonunit multiplications or divisions,
299,587 multiplications by a matched property, 419,425 added nonunit
parameter products, and 349,521 parenthesized literal sums as factors.
The checks included intermediate `22003`, reached `22012`, and guarded
errors. At exactly 2 MiB, both layouts replayed 375,870 operations over 255
distinct request parameters, added 4,103 right terms of 255 factors, and
applied 299,590 additive operations with operands of the form `-($p)` and
699,046 additions of a two-byte Unicode decimal digit, without extension
flags. Both layouts also replayed 190,646 additions of a matched property with
a backtick-delimited binding and a double-quoted key at exactly 2 MiB.
Within fixed `EXISTS` queries, long products and additions over request
parameters and matched properties now use that same ordered evaluator.
The source matcher leaves the captured sequence intact: it does not
parameterize a repeated expression from its deduplicated operand roster.
This keeps different captured sequences separate while still permitting
sharing of identical probe bodies.
The same bounded arithmetic capture applies to fixed, non-selective
input `ORDER BY` keys, including within aggregate operands and correlated
`EXISTS`. Outside aggregate operands, both PostgreSQL 18.7 layouts agreed
on 78 unflagged requests (26 at exactly 2 MiB) covering leading, successive, and inter-`MATCH`
sorts and keys after the last `MATCH`. At the same byte boundary, a `SUM`
operand with 419,422 repeated additions reached its last term and reported
division by zero in both layouts. A reached sort error is not hidden by a
later empty match. Short sums, terminal `ORDER BY`, and direct SQL retain
their previous parser paths.
Fixed, non-selective clause and inline predicates and property maps also
replay supported repeated arithmetic terms and factors once the normal
operand budget is exceeded. In both layouts, 72 unflagged requests (24
at exactly 2 MiB) checked these positions and correlated `EXISTS`, including
NULL guards, reached arithmetic and comparison errors, and static type and
scope errors on empty input. Captured operands still count as wide predicates
for plan eligibility. Direct SQL retains its ordinary limit.
Other operand shapes retain the ordinary limits.

Fixed ambient requests and the Flagger also coalesce over-budget runs of
adjacent ASCII-only string literals without U+0000 in flat `||` expressions
(§20.23). Other over-budget runs can replay repeated stable primaries,
including Unicode and U+0000 literals, parameters, matched properties,
and supported string functions, `COALESCE`, `NULLIF`, and parenthesized
expressions over these inputs. The distinct forms must fit the normal
expression budget.
Replay preserves each NFC seam, the per-step character limit and U+0020
truncation, and the flat chain's NULL guard. A parenthesized concatenation
or a reached primary error remains independent of that guard.
When ICU and PostgreSQL use the same Unicode version, replay can merge
successive plain combining marks by canonical class, retaining the order
within each class. It batches only where the decomposed length bounds
every intermediate result within the limit. Both layouts verified a
131,072-character mixed-class sequence at exactly 2 MiB, including starter
composition and U+0000 boundaries. In already normalized left text, replay
can also stop at a class-zero character with no canonical decomposition.
It still checks whether that character can compose with the right operand.
In both layouts, this bounded the normalization of Hangul and Bengali runs
at 2 MiB and preserved composition and the `22001` length check.
Seams still normalize individually when batching is unsafe, using reusable
scratch memory.
PostgreSQL 18.7 verified 180 requests (60 at exactly 2 MiB) across both layouts
in projections, input sorts, clause and inline predicates, property maps, and
correlated `EXISTS`. Uncaptured operands, including aggregates and `EXISTS`
used as primaries, and direct SQL retain their usual limits.

Unit-table `COUNT(*)` inside a request projection does not reserve a staged
operand column. If a fixed, ungrouped request would otherwise exceed 256
staged columns, private `RETURN` operands evaluate locally on each qualified
row instead of occupying separate columns. Per-item expression limits and
direct SQL staging limits are unchanged.
In that scope, `RETURN DISTINCT` also reports `22G04` for incomparable
JSONB-backed or typed open-property scalars in any projected column, even
without `ORDER BY` (§14.11, §22.12). General constructed values are not covered.
In both layouts, `RETURN *` rejects a unit input type and excludes bindings
that exist only in the enclosing working record, even when redeclared in an
inner match. An empty table with named columns still has a valid expansion.
`RETURN ALL *` projects its input columns in ascending name order (§14.11).
In `gql.request`, non-binding `RETURN` items without `AS` and vertical
aggregates within `RETURN` aggregate operands report `42000`, including
inside `EXISTS` and on empty input.
Fixed requests also report `42000` for recognized aggregates with no group
variable in `WHERE` (including inline predicates and property maps).
In contrast, an outer vertical aggregate in an input `ORDER BY` key uses
the current row and a unit table, independent of result grouping (§16.17).
By default, vertical aggregates inside ordinary value expressions in
sort keys, RETURN or SELECT report `42000` (§20.1, §20.9).
Recognized nested aggregates in ordinary predicates report `42000` rather
than PostgreSQL's grouping error, even with no matches. Requests also reject
shorthand `EXISTS` in aggregate operands and terminal sort keys, where its
expansion would introduce a prohibited nested procedure (§14.10, §19.4, §20.9).
An explicit inline element `WHERE` in a request requires an element variable
(§16.7). Anonymous node and edge property maps remain valid (§16.3).
In fixed reads, inline `IS NULL` and `IS NOT NULL` on open properties qualify
visible node or edge candidates before clause `WHERE` and optional null
extension. Missing properties therefore filter an inline candidate the same
way they do in a clause predicate.
Fixed ambient requests and the Flagger do not share the direct SQL
256-filter budget across `MATCH` predicates, property maps, or nested
`EXISTS`. Large Boolean conditions on framed properties can mix `AND`, `OR`,
negation and truth tests across different bindings without SQL expansion.
This includes null tests, comparisons between framed properties, and
comparisons to scalar literals or bound parameters on either side. They
retain three-valued logic and check the types of reached values. Each map
entry and predicate atom still has its own scalar term budget, except that
flat `COALESCE` arguments, consecutive `CASE` arms, and comma-separated simple
`WHEN` alternatives are not counted together in fixed predicates or pattern
property map values. A single eligible conditional can use the program;
per-expression and nesting bounds remain.
This also covers supported arithmetic, character length, string
concatenation, Unicode normalization, case conversion, default trimming,
and prefix/suffix extraction in comparisons and null tests on framed
properties, as well as `IS [NOT] [form] NORMALIZED` predicates and eligible
`COALESCE`, searched/simple `CASE`, and `NULLIF` conditions. Other compound
operands still use the ordinary SQL evaluator.
Eligible fixed ambient `RETURN` projections also support the flat conditional
lists (§20.7), including in a fixed nested query. Requests and the Flagger
accept them inside eligible scalar operands of vertical set functions
in ungrouped `RETURN` and `RETURN` with explicit `GROUP BY` (§20.9), including within bounded enclosing scalar
expressions (evaluated per group under explicit `GROUP BY`, while ungrouped non-aggregate references report `42000`). Eligible `CASE` and `COALESCE` subexpressions alongside a set
function can also use independently compiled inputs, while evaluation
remains conditional on reaching the subexpression. A simple `CASE` with a
scalar set-function result as its selector can pass the once-evaluated value to
compiled `WHEN` arms. A searched `CASE` can also compile eligible scalar set
functions in its `WHEN` conditions without evaluating skipped conditions or
coalescing warnings from separate evaluations. `COUNT` and `COUNT(DISTINCT ...)`
can count matched nodes or edges by identity without fetching element images,
including when an eligible conditional expression selects the element.
Compiled spans with set functions can also alternate with fixed `EXISTS`
conditions. In a fixed, ungrouped `RETURN`, eligible scalar searched `CASE`
conditions can share plans for multiple `EXISTS` operands combined with scalar tests by `AND`,
`OR`, `NOT`, and truth or null tests. Plans can also be shared across
intervening scalar conditions.
The first true condition wins in source order, preserving Boolean short
circuiting. Results and warnings are not shared. Remaining SQL is bounded,
and selecting a NULL arm does not enter the fallback.
Reached operands retain their type and are evaluated on each qualified row
before NULL elimination and projected-name sorting. Direct SQL keeps its
existing limits. The compiled
result retains the SQL representation, common exact scale, and nullable
Boolean or framed value. Before choosing an evaluator, fixed
requests compact untyped `NULL` arguments of `COALESCE` and adjacent identical
stable arguments, `WHEN` arms, and simple `WHEN` alternatives. This allows
some wide projections with nested `EXISTS` or element results to use the
ordinary SQL evaluator while preserving short-circuit order, static checks,
and result types. `COALESCE` and searched or simple `CASE` can compile runs of
scalar arguments, arms, or simple `WHEN` comparands separately from SQL-only
expressions such as `EXISTS`. A simple `CASE` evaluates its selector once, and
the compiled and SQL comparands use that same value. Boolean operators, null
and truth tests, and scalar comparisons can consume these mixed scalar
results. A procedure runs only if reached; a selected `CASE` arm returning
NULL does not fall through. For a `CASE` that returns a matched node or edge,
the program can select an arm number while SQL returns the corresponding image
or durable reference. Identical stable element results share an arm number.
Adjacent searched `WHEN EXISTS` arms can reuse fixed-pattern plans.
Patterns sharing a plan must have the same bindings and directions, with
no explicit graph and no filters other than labels and property maps with
supported scalar literals. Local node and edge names can differ if the
same positions still bind equal names and no inherited binding changes.
Corresponding label slots
use the same number of plain names or both use a Boolean label expression.
Label names and Boolean expressions can differ between arms. Corresponding
property maps can vary both their keys and values if they have the same
number of pairs and matching literal kinds at each position. The supported kinds are
exact numeric, `FLOAT`, Boolean, and strings (with and without U+0000 treated
separately). Eligible fixed `EXISTS` bodies can also reuse a plan, including multiple patterns, `MATCH`
chains, `WHERE`, inline filters, nested `EXISTS`, `RETURN *`, and terminal
`ORDER BY`. Their source can differ in corresponding node and edge label
filters, pattern-map keys and supported literals, the right
side of simple property comparisons, or supported scalar operands in clause
or inline `WHERE`. Exact-source sharing uses one compiled predicate per
varying label filter, so label conjunctions can have different lengths and
can mix with other Boolean label expressions. Eligible graph-pattern
shorthands and fixed `MATCH` or `OPTIONAL MATCH` chains can also vary local
node or edge names. Within a chain, nested procedures can see the current
and preceding clauses' declarations, but not later ones. An ungrouped
`RETURN` without `OFFSET` or `LIMIT` can project bare variables, expressions
with explicit aliases, or `*` over local columns. Explicit aliases can vary
if terminal `ORDER BY` keys still resolve to the same projected values.
A star still excludes inherited columns, even when they are redeclared.
Declarations and references must preserve binding identity, and bindings
inherited from outside the shared body must match.
Plain property reads in direct and supported computed projections,
simple clause `WHERE` comparisons and null tests, and supported computed
clause or inline `WHERE` filters can use a different key in each occurrence.
This includes inherited node and edge bindings when the reference still
resolves to the same binding.
Two reads with the same spelling in one arm can use different keys in another.
Map keys belong to the pattern position, including anonymous nodes and edges.
Explicit casts are not covered by this key sharing.
Unchanged label filters stay on their ordinary planning path. This includes the
braced and parenthesized graph-pattern shorthands (§19.4). Nested `EXISTS`
predicates, including those inside supported scalar expressions, can use
the enclosing arm's inputs for their own labels, pattern maps, filters,
and projections. Scalar items beyond the slot collection limits keep their
own planning paths.
Ungrouped, unpaged `RETURN` lists with no sort or only projected-name sort keys may differ
in bare literal items and literal operands. Supported scalar expressions
include arithmetic, concatenation, character length, normalization,
case conversion, default trimming, `LEFT`/`RIGHT`, searched and simple `CASE`,
`COALESCE`, and `NULLIF`. This includes operands of per-row set functions,
such as `COUNT(DISTINCT ...)`, and property reads from a reference-valued
`MIN` or `MAX`. In source-matched fixed bodies, `+` and `-` may differ at
corresponding binary positions, as may `*` and `/`. Each occurrence uses its
own exact result scale, including the declared scale of any unselected
conditional result. Operand grouping, precedence, and other operators must
match for operator-slot sharing. A fixed clause or inline `WHERE` can also
share a plan across different arithmetic trees on either or both sides of
a comparison, or as the operand of a null test. Each shared arithmetic
operand has its own program; the comparison operator must still match.
This also applies to embedded comparisons and `IS [NOT] NULL` tests in
clause or inline `WHERE` and supported `RETURN` projections, including
searched `CASE` conditions. A simple `CASE` can share arithmetic in its
`WHEN` comparands while evaluating its selector once and trying the
alternatives in order. Both forms of `CASE` can share arithmetic in
`THEN` and `ELSE`, and `COALESCE` can share arithmetic in any argument,
when the declared exact scales agree at corresponding positions. Unselected
results and arguments can contribute their declared scales without being
evaluated. `COALESCE` stops evaluating arguments at the first non-NULL value.
`NULLIF` can share arithmetic in either argument. The first argument also
requires matching declared exact scales. It is still evaluated once and
supplies the non-NULL result and its type.
The same sharing applies to computed node and edge property-map values,
including on anonymous elements. The map key still identifies the property
to compare to the computed value for equality.
Arithmetic directly projected by an eligible `RETURN` can also share a
plan across different trees when the declared exact scales match. This also
applies to the arithmetic operands of supported per-row set functions,
including `COUNT(DISTINCT ...)`, `SUM` and `AVG`, whether returned directly
or used within a `RETURN` expression such as `SUM(...) + AVG(...)` or
a searched `CASE` condition. The set function and quantifier must match.
Each operand has its own program. Evaluation order, exact `AVG` scale and
NULL elimination (`01G11`) are unchanged. Terminal `ORDER BY` must address
the same projected columns, even when aliases differ.
The supported expressions use binary `+`, `-`, `*`, or `/` and unary `+`
or `-`. A shared prefix can read uncast properties. A complete arithmetic
expression with a binary operator can also share a plan with no property
reads when all its inputs are decimal integer literals. This includes
arithmetic inside a `COALESCE`, `NULLIF`, or nested `CASE` used as a simple
`CASE` selector. It does not admit a parenthesized arithmetic expression as
the selector itself. Decimal integer literals may use
the full 131,072-digit token limit, with `_` separators and Unicode decimal
digits in UTF-8. The bytecode
uses the parser's exact value, not the source spelling. A minus read as part
of a literal may be separated from the digits by whitespace or comments.
Decimal points (including a trailing point) and exponents remain outside
this bytecode path.
The shared prefix can read properties of the same binding across several terms.
Integer literals may precede the first property, including in earlier
additive terms.
In scoped `MATCH` bodies using one working graph outside `SELECT`, these
reads may also come from different local or inherited bindings. Corresponding
reads must still resolve to the same bindings across shared bodies.
Each reached occurrence runs its own tree on its own property values. All
primaries in a product or quotient are checked for NULL before its operators
run. A NULL primary in an additive right term also suppresses the entire left
expression; otherwise left arithmetic runs before the right term's operators.
An unparenthesized unary sign runs with those operators, after the term's
NULL check. A parenthesized expression is a single primary: its own
evaluation, including any sign inside its parentheses, can raise an error
before the enclosing term checks for NULL. JSONB compatibility properties
are read before the NULL check and converted to numbers only by a reached
operator. The bytecode can cover just the left prefix of a longer
sum or difference, but does not stop partway through a parenthesized primary.
Terms beyond the prefix use ordinary SQL evaluation and source-slot sharing.
Corresponding literal kinds must match. Exact numeric literals inside
scalar expressions or `RETURN` items must also match in scale.
At exactly 2 MiB, the reference environment ran 26,546 arms with varying
node-map values, 27,961 with varying inline values, and 11,587 with maps and
comparisons in a `MATCH`
chain. It also ran 20,764 arms with varying map and numeric projection literals
under `DISTINCT` and terminal ordering, 21,620 with varying inline and
U+0000 string projection literals, and 23,301 with varying map and arithmetic
operands. Computed character projections reached 9,892 arms with U+0000 and
terminal ordering and 13,529 arms with ordinary strings in a clause predicate.
Conditional projections reached 13,797 searched `CASE` arms, 13,706 simple
`CASE` arms, and 16,383 `COALESCE`/`NULLIF` arms. A selected NULL still
contributes a row to the inner table.
Computed filters reached 17,049 arms with arithmetic in clause `WHERE`
and 12,633 with a `CASE` operand in inline `WHERE`, also at exactly 2 MiB.
At the same boundary, parenthesized shorthand with clause arithmetic
reached 24,672 arms and braced shorthand with inline `CASE` reached 14,563.
Direct nested predicates reached 11,335 arms with an inner equality,
7,681 arms with arithmetic in a three-level predicate, 11,781 arms with an
inner property map, and 8,811 arms with an inner conditional projection.
Nested `EXISTS` in scalar expressions reached 8,738 arms in a searched
`CASE` predicate, 9,404 in a parenthesized comparison operand, and 7,436
in a `RETURN` selector. The last arm matched using its own operands. A
selected NULL still counted as a row, and a reached division by zero
still failed.
At exactly 2 MiB, direct arithmetic projections reached 20,560 arms for
one column, 13,443 for a nested projection with an inherited input, and
11,848 for two columns sorted by their aliases.
At the same boundary, arithmetic operands of per-row set functions reached
16,256 arms for native `COUNT(DISTINCT ...)`, 13,025 for a nested JSONB
`AVG` with an inherited input, and 11,214 for JSONB `SUM` and `AVG` sorted
by their aliases.
Set functions in compound projections reached 15,767 arms with
`COUNT(DISTINCT ...) + 1`, 14,462 with `COUNT(...)` in a searched `CASE`
condition, 12,709 in a nested JSONB `AVG(...) * 1` with an inherited input,
and 11,983 with JSONB `SUM(...) + AVG(...)` sorted by its alias.
At exactly 2 MiB, simple `CASE` selectors containing only integer arithmetic
in the varied expression reached 12,482 arms with `COALESCE` in clause
`WHERE`, 12,633 with `NULLIF` in inline `WHERE`, and 8,774 with a nested
`CASE` in a sorted `RETURN`.
At exactly 2 MiB, renamed bodies reached 19,120 arms with implicit projected
sort keys, 23,289 with `RETURN *`, and 11,888 with both an inner procedure in
the first `MATCH` and a sorted star. The last arm used its own values.
At the same boundary, varying explicit aliases with projected-name sorting
reached 18,429 arms. Varying property keys reached 24,232 with simple
comparisons, 12,858 with sorted direct projections, and 15,246 with
arithmetic over `COALESCE`. In the computed projection, changing only
the last arm's second key changed a successful result into `22012`.
Varying keys in computed filters reached 18,922 arms with clause arithmetic
and 14,128 with inline `CASE`; changing only the last arm's second key
removed the match in both forms.
At exactly 2 MiB, computed filters with inherited keys reached 22,076
arms reading the outer `MATCH` binding and 15,138 reading a binding from
the enclosing `EXISTS`. In both cases the match depended on the last
arm's second key. Varying binary `+` and `-` at exactly 2 MiB reached 22,794
arms with clause or inline `WHERE` and 15,419 with a nested `EXISTS`.
Changing only the last subtraction to addition removed the match.
The 47,955-byte example with `*` and `/` also returns `8`, and at exactly
2 MiB the same clause, inline, and nested `WHERE` forms pass with the same
arm counts. Changing only the final division to multiplication removes the
match. The 53,185-byte `COALESCE` example with operators that affect the
declared scale now also returns `8`. At exactly 2 MiB, varying those operators
worked with 20,164 clause `COALESCE` arms, 17,772 inline searched `CASE` arms,
17,049 clause simple `CASE` arms, and 14,169 nested `COALESCE` arms. Changing
only the final division to multiplication removes the match. The
47,955-byte example cycling through 64 different six-operator `+`/`*` shapes
also returns `8`. At exactly 2 MiB, the mixed-precedence cases reached
22,794 arms with clause or inline `WHERE` and 15,419 with a nested `EXISTS`.
Changing only the final `+ 2 * 3` to `* 2 + 3` removes the match.
The 55,447-byte example with 513 distinct `+`/`*` trees now returns `8`.
Cycling through 1,024 trees at exactly 2 MiB reached 19,784 arms in clause
or inline `WHERE` and 13,980 in nested `EXISTS`. Replacing `* 1` with `/ 1`
also returns `8` for the 513-tree example and reaches the same arm counts
at 2 MiB. Changing the final matching operator pattern lets the next arm
run and report `22012` if it divides by zero. Adding a second property as
a separate additive term to the 513-tree example also returns `8` (59,551
bytes). With that term, at 2 MiB clause and inline `WHERE` each reached
18,395 arms and nested `EXISTS` reached 13,272. A missing property in the
right term suppressed a left division by zero; replacing it with a
non-NULL property restored `22012`. The 63,655-byte variant with two
references to the same binding in the first multiplicative term also returns
`8`. At exactly 2 MiB the two-property term passed with 18,395 clause or
inline `WHERE` arms and 13,272 nested `EXISTS` arms. A missing primary in
that term suppresses division by zero; a non-NULL replacement restores
`22012`. The corresponding 63,655-byte variant with two different bindings
in the same graph also returns `8` and reaches the same arm counts at 2 MiB.
The inline form still reports the optional cross-element feature `G041`.
Starting the first term with a literal (`2 * n.bad`) also yields `8` in the
61,603-byte, 513-tree variant. At exactly 2 MiB this form reached 19,064 arms
in clause and inline `WHERE` and 13,617 in nested `EXISTS`. In `1 / 0 * n.missing`,
the missing primary suppresses the literal division; replacing it with a
non-NULL property restores `22012`. Moving the first property to a later
additive term (`2 + n.bad`) also yields `8` in the 61,603-byte, 513-tree
example and reaches the same arm counts at exactly 2 MiB. In `1 / 0 + n.missing`,
the missing right primary suppresses the left quotient; a non-NULL property
restores `22012`. The same 61,603-byte example with `2 + n.bad + q.bad` and
variation after the second property also returns `8`. At exactly 2 MiB it
reaches 17,772 clause or inline `WHERE` arms and 12,945 nested `EXISTS` arms.
Putting that varying right expression in parentheses also returns `8`
in the 62,629-byte, 513-tree variant. At exactly 2 MiB this form reached
17,476 clause or inline `WHERE` arms and 12,787 nested `EXISTS` arms.
With `* -1 * -1` inside the parentheses, the 113,929-byte, 513-tree clause
and inline variants also return `8`, as does the 136,501-byte nested variant.
At exactly 2 MiB they reached 9,533 clause or inline `WHERE` arms and 7,944
nested `EXISTS` arms. Changing the sign of the final matching quotient
changes the result; a missing right property still suppresses division by
`-0`, while a non-NULL property restores `22012`. The 513-tree variant with
`q.bad * -q.bad` inside the parentheses also returns `8` (118,546 bytes for
clause or inline `WHERE`, 141,118 bytes for nested `EXISTS`). At exactly
2 MiB it reached 9,158 clause or inline arms and 7,682 nested arms. A missing
primary suppresses a bare sign's type or range error on a native property;
parenthesizing the sign makes that error visible. JSONB numeric conversion
still happens before the enclosing guard. With `1000000000` added to that
product, the 513-tree request now runs and returns `8` when the last
comparison matches (125,215 bytes before adjusting that comparison, or
147,787 bytes for nested `EXISTS`). At exactly 2 MiB it reached 8,666
clause or inline arms and 7,333 nested arms. Changing the reached literal
from `-9223372036854775809` to `-9223372036854775808` removes the match.
The clause variant with a decimal point in the product literal still
reports `54000` at 513 trees.
With `_` separators, Arabic-Indic digits, or mixed-script digits and
separators, the 513-tree clause, inline, and nested variants return `8`
(126,764, 130,355, and 152,414 bytes respectively). At exactly 2 MiB,
they reached 8,560, 8,322, and 7,109 arms. Changing the final Devanagari
digit from nine to eight removes the match. A separated 131,072-digit
integer written with supplementary-plane digits cancels exactly against
its ASCII counterpart in both storage layouts; 131,073 digits are rejected.
Both `.0` and a bare trailing `.` still report `GL04` and do not share
these differing arithmetic trees.
With arithmetic on the right of `>=`, or on both sides of `<`, the three
clause, inline, and nested comparisons that previously hit `54000` at 513
distinct trees now run. At exactly 2 MiB they reached 18,558, 12,945, and
10,180 arms respectively. Changing either of the reached arithmetic
operands can remove the match.
With the comparisons inside searched `CASE`, the 513-tree clause, inline,
and nested `RETURN` cases now return `8` instead of `54000`. At exactly
2 MiB they reached 10,645, 10,645, and 8,738 arms respectively. Changing
either reached operand independently changes the selected branch.
Embedded `IS NULL` in clause `WHERE`, `IS NOT NULL` in inline `WHERE`,
and simple `CASE` in clause `WHERE` and nested `RETURN` also run where
513 distinct trees previously hit `54000`. At exactly 2 MiB they reached
13,888, 13,189, 11,983, and 9,619 arms respectively.
Varying the arithmetic in `NULLIF`'s second argument also avoids the
513-tree limit in the checked clause `WHERE`, inline `WHERE`, and
nested `RETURN` forms. At exactly 2 MiB they reached 16,256, 16,256,
and 11,397 arms respectively.
Varying only the first argument's arithmetic also avoids that limit.
The same three forms reached 16,777, 16,777, and 11,650 arms at 2 MiB.
Different declared scales stay separate even if an enclosing `CASE`
does not select the `NULLIF` result.
At exactly 2 MiB, varying node and edge map keys and values reached 13,301
arms in explicit `MATCH`/`RETURN` bodies and 14,668 in graph-pattern shorthand.
Changing only the last arm's edge key, endpoint key, or node value removed the match.
Maps with 513 distinct arithmetic trees that previously hit `54000` now
run in all three checked forms. At exactly 2 MiB they reached 19,239 arms
with node maps, 16,256 with edge maps, and 15,196 with nested shorthand maps.
Changing only the reached map key or computed value removes the match.
At the same boundary, varying node and edge label filters reached 20,164
arms in explicit `MATCH`/`RETURN` bodies and 16,256 in `MATCH` chains.
Varying Boolean label filters in nested `EXISTS` reached 8,630 arms.
Mixing plain label conjunctions of different lengths and other Boolean
label expressions reached 14,567 explicit and 7,565 nested `EXISTS` arms.
At exactly 2 MiB, varying set-function operands reached 15,231 arms with
`COUNT(DISTINCT ...)` and projected-name sorting, 12,098 with `SUM` in a
nested unit query, and 15,015 with a property read from `MIN` of conditional
references. Each reached arm evaluates its own operands and reports its own
`01G11` warning when it eliminates a NULL.
Unit-input bodies without `MATCH` can share these conditional projection plans
as well. At exactly 2 MiB, checks covered 22,549 searched `CASE` arms with a
selected NULL, 20,164 simple `CASE` arms with a projected-name sort key, and
21,183 `COALESCE`/`NULLIF` arms with multiple items under `DISTINCT`. With
U+0000 literals and a `FLOAT` comparand, searched `CASE` reached 17,476 arms.
Each occurrence uses its own values without sharing results or evaluating
an operand before its predicate is reached.
This sharing excludes explicit `GROUP BY` and input paging.
A separate fast path shares plans for unpaged, unsorted unit-input bodies whose
projected items are supported literals or expressions built from them with arithmetic,
concatenation, character length, normalization, case conversion, default
trimming, and `LEFT`/`RIGHT`. The item count must match. A whole projected
arithmetic expression over decimal integers that contains a binary operation
can have a different tree if the corresponding declared exact scale agrees.
A unary sign may wrap that tree. Other items still
match by shape, literal kind, and exact operand scale. Each computed item
uses the operands of the reached occurrence. Two formerly failing 513-arm
requests now run, reaching 20,971 arms when one arithmetic column varies
and 14,979 when two vary at exactly 2 MiB. At the same boundary, root-signed
arithmetic reached 23,301 arms in unit projections, 19,418 in `MATCH`
projections, and 19,972 in clause `WHERE`. Earlier checks covered up to
34,951 arms and up to 64 items per arm for literal and arithmetic projections,
and up to 33,824 arms with character expressions. Reached items still report
division by zero or a negative slice length, and skipped items are not
evaluated. A run can alternate among distinct plans in source order. The
dispatcher uses nested SQL `CASE` expressions with at most 16 `WHEN` branches
each, so a recurring body shape does not consume the execution budget
again in the same run. Distinct plans still count toward the projection's
512-term execution budget.
In eligible scalar or element projections, only the first
matching arm's result is evaluated, even if the results differ. Each reached
condition still runs in order on each qualified row under invoker ACLs and RLS,
with its own diagnostics. Wrappers that use ordinary SQL can still share plans for an
identical stable result.
Wide fixed clause and inline predicates can also share nested plans. For
supported scalar operands, indexed dispatch evaluates only the first matching
`THEN`, even when the results differ. A selected `UNKNOWN` does not fall
through to `ELSE`. Eligible element results can also share plans. Repeated
result expressions reuse a slot for a singleton binding, a typed reference
parameter, untyped `NULL`, or a bounded `COALESCE`, `NULLIF`, or nested
`CASE` over those inputs. The selected expression stays in the ordinary SQL
predicate evaluator, retaining reference comparison and the distinction
between a selected `NULL` and a miss. At exactly 2 MiB, the
reference environment executed up to 38,129 arms with varying scalar results
and 41,940 with varying element bindings. It also executed up to 33,552 arms
with computed reference results and 21,398 arms with nested `CASE` and typed
reference parameters. The boundary checks covered clause and inline `WHERE`,
both sides of a comparison, and predicates inside nested `EXISTS`. Tests also
covered U+0000 character length, reached errors, and invoker RLS hiding an
inner endpoint and changing the selected arm. An undefined element binding
in a `THEN` arm reports `42000` even on empty input, rather than falling back
to an unsupported element image.
The execution budget still applies to the residual SQL work: many successive
arms with separately planned `EXISTS` conditions can raise `54000`, even if the
Flagger reports no language extension.
Successive sort and page statements are supported on the initial unit table
and, for fixed non-selective reads, between `MATCH` clauses or before `RETURN`.
These positions are also supported in fixed `EXISTS`.
In a single fixed inner pattern, secondary co-located aliases can match
inherited nodes by graph and ID, even when the primary name is local.
Implicit `RETURN` grouping is opt-in as required for nonstandard results
under §24.5.3. This does not resolve other conformance gaps.

For explicit normalization, the UTF-8 scalar API matched all 19,965 rows of
[Unicode 16.0 `NormalizationTest.txt`](https://www.unicode.org/Public/16.0.0/ucd/NormalizationTest.txt)
for all five source columns and four forms, including the normalization
predicates. The generated non-ASCII XID ranges match the Unicode 16.0
`DerivedCoreProperties.txt` exactly. [`make test-unicode`](development_en.md#commands)
reproduces these checks, including `gql.request` projection and predicates
on stored strings containing U+0000, the identity rule for assigned
scalar values outside Part 1 of the corpus, and 7,432 leading and continuation
boundary cases for bare aliases in `gql.request`. The same target checks `UPPER`
and `LOWER` for all 2,981 code points with case mappings in Unicode 16.0
`UnicodeData.txt` and the unconditional entries of `SpecialCasing.txt`.
It applies the NFC output rule to the expected results and checks both text and
framed strings containing U+0000. A GQL request verifies that lowercasing does
not use the contextual final sigma rule.
The same corpus target checks all 760 Unicode 16.0 decimal digits (`Nd`)
in exact integers, fractional digits, and scientific mantissas and exponents
(§21.2, §21.4). Only numeric tokens convert these digits to their ASCII
values; identifier spellings and Flagger positions remain unchanged.
All 263 corrected reserved words were checked as bare aliases, labels and
parameters, and as delimited parameters. An independent check exercised
both `gql.request` and `gql.flag` with all uppercase and lowercase spellings
and two Unicode case mappings to reserved words (528 spellings). Both APIs
rejected them as bare aliases and accepted them as delimited aliases.
`SKIP` remained a valid bare alias: compatibility normalization was not
applied. An ICU-default database check
confirmed that escapes decode to the same name while case, NFC vs. NFD, and
trailing spaces can distinguish names.
Independent request checks covered 127-character names in graph paths,
bindings, labels, properties (including live references), parameters, and
ordered result aliases. Canonically equivalent spellings remained distinct
in the catalog, property maps, and parameter dictionaries. Invalid decoded
names returned `42000` with status detail at all tested entrances.
Cross-context checks on a typed open graph used the same 127-character
prefix-sharing names as bindings, node and edge labels, property keys,
parameters, and result aliases. `gql.request` with typed parameters and
`gql.query` with JSONB both preserved exact name resolution through correlated
`EXISTS`, terminal alias ordering, and `RETURN *` column order. Escaped names
resolved to the same spelling; NFC/NFD and case variants stayed distinct.
At 128 decoded characters, an edge label, property key, nested result alias,
and parameter name each failed with `42000` and status detail in `gql.request`
and with `42622` in the direct query and Flagger APIs.
A PostgreSQL 18.7 spot check used the selected `GC04`/`GG01` catalog forms
with bare NFC, NFD, and 127-character graph names. It also checked distinct
names in fixed reads, an initial `XID_Continue` character in a parameter,
and rejection of reserved case forms, format controls, and overlong bare
graph and binding names. Both the request and Flagger reported `42000` for
those negative witnesses.
These comparisons are not proofs of the C implementation or evidence of
conformance for the entire Unicode profile.
The revisions synchronized with Unicode 16.0.0 are
[UTS #10 rev. 51](https://www.unicode.org/reports/tr10/tr10-51.html),
[UAX #15 rev. 56](https://www.unicode.org/reports/tr15/tr15-56.html), and
[UAX #31 rev. 41](https://www.unicode.org/reports/tr31/tr31-41.html).
`UCS_BASIC` is a valid GQL default collation but does not demonstrate UCA
conformance: it distinguishes canonically equivalent strings with different
code-point sequences. The explicit SQL extension function
`gql.uca_compare(gql.property_scalar, gql.property_scalar)` compares two
UTF-8 GQL strings, including strings with embedded U+0000, and returns
`-1`, `0`, or `1`. It uses the CLDR 46 or 48 root tailoring. GQL's default remains `UCS_BASIC`. The profile uses primary, secondary, and tertiary
weights and non-ignorable handling without an identical-level tie-break.
It explicitly applies NFD using the active ICU tables before comparison.
ICU 76.1's normalization mode alone missed canonical
equivalents in the Unicode 16.0 Tulu-Tigalari cases. Searching, matching,
and per-call tailoring are not exposed. The default GQL collation and name
resolution are unchanged. The function requires ICU data for Unicode and
UCA 16.0 with CLDR 46 or Unicode and UCA 17.0 with CLDR 48.
PostgreSQL 18.7 Trixie supplies this profile through ICU 76.1; Bookworm
reports Unicode 15.0 for ICU 72.1 and the function rejects that data with `0A000`.
[`make test-uca`](development_en.md#commands) reproduced all 204,518 adjacent
CLDR comparisons on valid UTF-8 scalar sequences and 59,895 canonical-equivalence
checks from the Unicode 16.0 normalization corpus on Trixie. The same test
checks each of the three weight levels independently. An ICU-default database
orders `a` before `Z` in SQL, but GQL uses code-point order for predicates,
input and terminal sort keys, `DISTINCT`, and extrema.
Trixie supplies Unicode 16.0 for the explicit ICU comparison on both servers.
For a synchronized PG19 test, PostgreSQL 19.0 was built with ICU 78.3.
CLDR 48 passed 206,267 adjacent and 60,102 canonical-equivalence checks.
The PG19 lexer, normalization and case conversion use Unicode 17.0. On PG19
the [Unicode tests](../test/unicode/normalization.py) checked 20,034 normalization
rows, 3,037 case-mapped code points, 770 decimal digits and 7,538 XID cases.
The collation test prints the server and ICU Unicode versions independently.
The server's combining classes keep the 65,536-step mark and Jamo
concatenation regressions active even when ICU uses an older Unicode version.
In both native typed and legacy JSONB open graphs, `gql.request` also ordered
`Zebra` before `a` when the key was a computed `TRIM(CASE ...)` string, in
input sorting and terminal alias sorting with and without `DISTINCT`.
A terminal `DISTINCT` sort retained the same order and the full UTF-8 bytes
when the computed strings ended in U+0000.

The UTS #10 evidence is scoped to the explicit comparison service: C1 uses
the selected CLDR 46 or 48 root table and canonical equivalence; C2 uses three
levels; the profile does not expose backward levels, shifted variable
weighting, or semi-stability (C3). Its version is UCA 16.0 or 17.0 (C4), and it
makes no search or matching claim (C5). GQL §4.16.3.2 and §22.16 permit
`UCS_BASIC` as the sole default, so this evidence does not depend on
switching the GQL language to DUCET. It is not a §24.2 sign-off.

### Documented implementation choices

This is a partial inventory for §24.5.2. The choices apply only in the
supported contexts described above, not to the full language.

| ISO IDs | pggql behavior |
| --- | --- |
| `IL001`, `IL002` | In `native-typed-v3` open graphs, label counts range from 0 to 16 for nodes and are exactly 1 for edges. The maximum is 65,536 properties per element, including explicit NULL members, with a separate 16 MiB map storage limit. PostgreSQL 18.7 public requests read values at these bounds in a request-created graph. SQL storage rejected 17 node labels, an empty edge label, 65,537 properties on either kind of element, and a map one byte over 16 MiB. Legacy JSONB was a read control, not a check of native storage limits. |
| `IL009` | Supported variable-length character string concatenation has a minimum result length of zero, including with framed strings. |
| `IL010`, `IL013`, `IV023` | An unsigned integer token may contain up to 131,072 digits, excluding separators and its radix prefix. Supported scalar strings have a 131,072-character limit, measured in characters, not bytes. In fixed `gql.request` reads, evaluated scalar property values are checked in projections, comparisons, map and inline predicates, input sorts, and explicit `EXISTS` query projections; an oversized legacy JSONB string reports `22001` even if only its trailing U+0020 exceeds the limit. No value is checked on an empty match or in a skipped arm. Where an operation permits truncation of excess whitespace, only U+0020 can be discarded. |
| `IL015` (record types) | A GQL record has at most 524,288 fields. A name shared by two records counts once after amendment. The 2 MiB source limit and expression limits can be reached earlier. Fixed, non-selective read requests and the Flagger allow up to 1,664 explicit `RETURN` items. Star expansion in the request follows the same bound. Private columns also consume SQL target slots. Exceeding the checked tuple limit raises `54000` with status detail in a request. A PostgreSQL column definition list accepts up to 1,600 columns. Direct SQL queries retain their 64-column limit. |
| `IL020`, `IW015`, `IW016` | The [request catalog](phase_2_graph_ddl_en.md) exposes one unnamed root schema, also the home and current schema. Bare `name`, `/name`, `./name`, `CURRENT_SCHEMA/name`, and `HOME_SCHEMA/name` address the same logical graph. Directory depth is zero: pggql does not create or populate GQL directories or provision graphs in the root automatically. PostgreSQL storage schemas are not GQL directories. |
| `ID022`, `IA015`, `IW014`, `IW023` | Supported UTF-8 comparisons use `UCS_BASIC` without padding. A canonical name is its exact decoded spelling. No pair of names is classified as visually confusable. |
| `IE003` | The UTF-8 bare-name profile follows UAX31-R1-2, with UAX31-R1-1 as its base. Use the server Unicode version’s `XID_Start` plus U+005F for Start, `XID_Continue` for Continue, and an empty Medial set. Remove the §21.3 forbidden categories from both sets (in particular `Cf` removes U+200C and U+200D). Require 1–127 characters and exclude spellings whose case-normal form is a reserved word. A bare general parameter name may also start with a Continue character. |
| `IV001` | Source text in the UTF-8 profile comprises U+0001 through U+D7FF and U+E000 through U+10FFFF, subject to token-specific restrictions. PostgreSQL `text` excludes U+0000. GQL string literals can represent it with a Unicode escape. |
| `IW006` | Each `gql.request` takes its parameter dictionary from a `gql.parameter[]` argument that is empty by default and one-dimensional if populated. Names are matched against the exact decoded GQL name, without case folding or normalization. Duplicate entries are rejected. A referenced name missing from both the request and the session reports `42000` with status detail. Direct SQL supplies parameters as a JSONB object (`gql.query`/`gql.execute`) or as `gql.parameter[]` (`gql.query_typed`). Both `gql.query_typed` and `gql.request` preserve the scale of exact numeric frames in that array. The request interface also accepts explicitly typed NULLs and node and edge references from `native-typed-v3` (§20.4, §22.1). A plain SQL NULL field carries no explicit parameter value type. When it overrides a saved scalar of the same name in `gql.request` it takes the saved declaration including the exact scale. For a SQL NULL with no saved or explicit type, the host chooses one nullable type per name, independent of projection order. That declaration also applies when the parameter occurs in a vertical aggregate argument or on the right of a property specification in a graph pattern. For a direct projection or binary arithmetic with a numeric literal or a differently named numeric parameter, numeric literals in comparisons and arithmetic take priority. Any approximate literal selects `FLOAT64`. Otherwise the greatest literal scale determines the `DECIMAL` scale. In the absence of such literals, the host uses the declared types of the other numeric parameters in binary arithmetic, including saved session parameters. Any `FLOAT64` selects `FLOAT64`, otherwise any `DECIMAL` selects `DECIMAL` with the greatest scale, and `INT32` alone selects `INT32`. Repeated comparisons alone do not trigger arithmetic inference. Binary arithmetic follows unary signs, `ABS` and vertical `MIN` and `MAX` on either side. It stops at explicit conversions and `COUNT` and respects the original order of operations even in compacted expressions. The same wrappers preserve the type of a numeric literal in comparisons. Character string and Boolean contexts select `STRING` and `BOOL`, respectively. An unframed SQL NULL used directly as the character input to `LEFT` or `RIGHT`, or as the source or trim character of a resolved character `TRIM`, takes `STRING`. Two unframed `TRIM` parameters select the character operation. A direct length parameter for a character or byte slice must be numeric. If comparisons, arithmetic and other evidence supply no numeric type, this host selects nullable `INT32`. Comparisons preserve explicit and saved declarations. If these rules leave a name unresolved, an explicit comparison or a simple `CASE` comparison can supply the type of the other parameter (`INT32`, `DECIMAL`, `FLOAT64`, `BOOL` or `STRING`). When explicit comparisons link differently named untyped SQL NULLs, the host uses known types in the group only for names still unresolved. The same numeric priority applies. A `NULLIF` comparison supplies a hint only in the absence of other evidence. When the only hints come from `NULLIF` and span more than one family (Boolean, string, numeric), the host uses nullable `BOOL`. Incompatible requirements, including arithmetic combined with a Boolean or string requirement, report `42000` even without a direct projection. The test `$p IS NULL` imposes no type constraint. Fixed requests can compare and combine supplied references with singleton `MATCH` bindings from `native-typed-v3`. |
| `IA014`, `ID085` | A `NULL` projected with no contextual type by a request `RETURN` defaults to nullable `BOOLEAN`, without `42001` (§4.12.6, §21.2). This covers bare and parenthesized `NULL`, valid `CASE`, `COALESCE`, and `NULLIF` with no other result type, and projected vertical `MIN`/`MAX` with such an operand (§20.9). A numeric or character result in another branch can supply the context instead. For example, `CASE WHEN FALSE THEN 's' END` yields a nullable string. `SUM(NULL)` and `AVG(NULL)` alone supply no unique numeric type and raise `42000`. A numeric branch such as `SUM(CASE WHEN TRUE THEN NULL ELSE 1 END)` provides the missing type. In supported `LET`, `NEXT` and inline `CALL` forms, later expressions see the selected type even when the SQL carrier is JSONB. Inference at other sites remains open. `GV71` (the `NULL` type syntax) remains outside this profile. |
| `IA019` | Bidirectional controls must be escaped in string literals and are not permitted in comments. |
| `IA020` | UTF-8 delimited identifiers may contain private-use characters (`Co`). These characters are not part of the bare-identifier repertoire. |
| `IA003` | Supported UTF-8 comparisons and string functions for length, trimming, slicing, and case conversion use the original code-point sequence of unnormalized strings rather than normalizing it first. This includes strings containing U+0000. |
| `IW017` | If either UTF-8 concatenation operand is not NFC, the result preserves the input code-point sequences without normalization, subject to the string length limit. |
| `ID061`, `ID086`, `IV002` | `SESSION_USER` is the session authorization name as a string. The implicit match mode permits repeatable elements. Supported comparisons of matched references of the same kind in one graph order them by ascending graph-local ID. When a comparison includes a supplied reference, same-kind references order by cluster system identifier, database OID, graph catalog relation OID, graph-local ID, then incarnation UUID bytes, all ascending. |
| `IW011` | In fixed non-selective reads of typed open graphs, the planner assigns singleton bindings the node or edge reference kind from the pattern, not from labels or observed rows. Misses in `OPTIONAL MATCH` can bind NULL without changing that kind. This choice does not cover group variables. |
| `ID001`, `IV015`, `IW002` | The PostgreSQL session authorization role is the GQL principal. Authorization identifiers use SQL role names, with PostgreSQL's regular and quoted identifier rules and its name limit (63 bytes in the reference build). PostgreSQL role management creates and removes these principals; pggql has no separate principal registry. |
| `ID002` | The principal's home schema is the root. A database-specific `ALTER ROLE ... SET pg_gql.home_graph` takes precedence over a global role setting; a plain `SET` does not configure the association. An unset or empty setting or a nonexistent named graph leaves the initial working graph unset. If present, the initial graph is pinned by identity. Neither changing the setting nor creating or replacing the named graph refreshes the initial choice. An ambient read that needs the unset graph reports `42000`; one that needs a dropped or replaced pinned graph reports `22G11`. |
| `ID003` | Each request uses the effective SQL role; privileges are not cached with the session. Reads apply storage schema and table ACLs and RLS. The role needs SQL `EXECUTE` on `gql.request` and, for catalog requests, on `gql.execute_ddl`. Creating or replacing an open graph requires database `CREATE` and `EXECUTE` on the storage helper `gql.create_graph(text)`. Dropping or replacing an existing graph requires storage schema ownership, graph read privileges and `EXECUTE` on `gql._check_graph` and `gql._graph_storage_version`. Single statements and sequences check these privileges before execution, including in read-only transactions. A host that catches this access error can commit earlier work. An event trigger that raises the same `42501` during the drop prevents commit. |
| `IW001` | A client opens a PostgreSQL connection and submits a program to `gql.request`. After the SQL arguments are accepted, the first call initializes the logical session before parsing GQL. The client can end it with `SESSION CLOSE` or by disconnecting. See the [libpq adapter](../src/pggql_client.h) for transaction diagnostics and [usage notes](client_status_ja.md). |
| `ID048`, `ID049`, `IW003` | [`gql.request`](phase_2a_query_en.md#request-sessions) starts with a `+00:00` time zone displacement independent of PostgreSQL `TimeZone`, and an empty session parameter dictionary. Request parameters do not carry over. A request under a different SQL session authorization starts a new session; `SET ROLE` alone does not. A successful standalone or terminal `SESSION CLOSE` ends the session without disconnecting or committing the SQL transaction. A failure in the preceding program does not close it. |
| `ID006`, `IE002`, `IE004`, `IW004`, `IW005` | In the reference environment PostgreSQL defaults to `READ COMMITTED`, `READ WRITE`, and `NOT DEFERRABLE`. Requests inherit PostgreSQL's transaction characteristics and isolation behavior. Use SQL `BEGIN`, `COMMIT`, and `ROLLBACK`; standalone SQL statements use implicit transactions. The SQL command result or error reports transaction termination, not the GQL request completion notice. |
| `IE002` (selection and visibility) | Each connection inherits `default_transaction_isolation`. Select a level per transaction with SQL `BEGIN ISOLATION LEVEL …` or `SET TRANSACTION ISOLATION LEVEL …` before the first query or data change. The GQL request uses the caller's transaction. A reader sees its own prior changes. Other readers see no uncommitted inserts. At `READ UNCOMMITTED` and `READ COMMITTED`, a commit during a statement becomes visible to the next statement. At `REPEATABLE READ` and `SERIALIZABLE`, the first snapshot persists through the transaction. Within a statement, a `MATCH` and its nested queries share the data snapshot. A rollback publishes no changes. A serialization failure (SQL `40001`) requires retrying the transaction. |
| `IE002` (catalog) | Concurrent catalog changes to the same graph name wait for the name lock and recheck the catalog. After a concurrent create commits, another create finds a duplicate. A drop or replacement at either read-committed level can use the new graph. With an older transaction snapshot, metadata newer than the snapshot raises `40001`. After rollback the name is free. Consecutive catalog clauses see earlier changes in the request. The graph OID and generation identify the instance. A saved reference to a replaced instance is stale (`22G11`). |
| `IW004`, `IW005` (error recovery and two-phase completion) | After an unhandled error, SQL rejects further queries with `25P02`. Both `COMMIT` and `PREPARE TRANSACTION` return a `ROLLBACK` tag. Recovery with SQL `ROLLBACK TO` or a PL/pgSQL exception handler discards inner changes and preserves the outer transaction and XID. Another connection can publish the prepared changes together with `COMMIT PREPARED` or discard them with `ROLLBACK PREPARED`. A graph snapshot conflict (`40001`) or a catalog name deadlock (`40P01`) in `gql.request` prevents commit and prepare even after recovery. Roll back and retry the transaction. A recovered deadlock in host SQL alone leaves this decision to the caller. The scope of implicit rollback and behavior between failure and transaction end remain partially verified. |
| §4.6.2 D5 | The host receives the original diagnostic when a GQL procedure fails. Even after savepoint or exception recovery, commit and prepare fail with SQLSTATE `40000`. This includes implicit and PL/pgSQL commits, even for reads or when only SQL changes remain. A LIMIT or OFFSET parameter error counts when reported during evaluation. Name resolution errors before execution, independent host SQL errors and warnings alone do not trigger this restriction. |
| §4.6.2 D5–6 (IW004) | After the host recovers, another procedure in the same transaction fails with host SQLSTATE `25P02`. This also covers conditional catalog operations that would otherwise do nothing. Name resolution and the SQL entry point's EXECUTE privilege check can still fail first. Standalone SESSION commands and direct SQL access remain available. A snapshot conflict or deadlock before execution vetoes commit but permits a later read. Roll back the entire transaction before retrying. |
| `IW004` (requests during termination) | The bridge rejects `gql.request` with SQLSTATE `25000` during host transaction termination, including the first request. It checks deferred firing at explicit COMMIT or `PREPARE TRANSACTION`, implicit commit and commits inside DO or CALL. `SET CONSTRAINTS IMMEDIATE` permits requests. The bridge also rejects requests while PostgreSQL materializes unread rows of a `WITH HOLD` cursor at commit or a procedure cursor at COMMIT or ROLLBACK. Earlier fetches and the next transaction can issue requests. Detection depends on PG18 and PG19 internals. Paths that hide the outer portal or deferred trigger memory contexts remain unverified. |
| `IW025` | One request can contain consecutive open-graph create, replace, and drop clauses without intervening semicolons. The bridge checks syntax, graph state, and catalog permissions before executing such a sequence; clauses run in order and see earlier changes. In a writable transaction, denied execution of `gql.create_graph(text)` for a create that would run reports SQL `42501` before any earlier drop or replacement can fire DDL event triggers. In a read-only transaction the catalog checks still run before `25G03`; an invalid name or denied catalog access can report `42000` first. Separate successful catalog requests can share the caller's SQL transaction and roll back together. |
| `IA001` | `gql.request` does not expose GQL-declared result types. For a read with a result, the caller declares the SQL columns and their transport types; the bridge checks their count and carrier compatibility. Catalog requests and requests ending in `SESSION CLOSE` omit the result and must be called without a SQL column definition list. |
| `IA002`, `IW007` | `gql.request` sends the primary completion code in the SQLSTATE field of a PostgreSQL `NOTICE`, with the result kind and standard English description in `DETAIL`. Without a request warning, a nonempty result is `00000`, an empty binding table is `02000`, and an omitted result is `00001`. The first recorded request warning (for example `01G03` for `DROP GRAPH IF EXISTS` on an absent graph) replaces `00000` or `00001`, but not `02000`. Request warnings are sent separately as PostgreSQL `WARNING`s with their descriptions in `DETAIL`, not as nested status objects. A failed request raises a SQL error instead of sending a completion notice. Selected errors include the status description: parser errors (`42000`, `22001`, `22003`), missing working graph and supported binding, aggregate scope, and type annotation errors (`42000`), duplicate graph creation and absent graph removal (`42000`), excess string length in results and JSONB property reads (`22001`), out-of-range JSONB property casts (`22003`), negative slice lengths (`22011`), scalar division by zero (`22012`), read-only catalog errors (`25G03`), invalid page counts (`22004`, `22G02`, `22G03`), dynamic operand type mismatches (`22G03`), and incomparable values in supported scalar comparisons, sorting, duplicate elimination, and extrema (`22G04`). |
| `ID016`, `ID017`, `IV016` | Where the request bridge supplies a GQL status description, it uses standard English without locale translation or appended condition text. PostgreSQL message fields are separate from that description. The bridge does not expose the diagnostic records of optional feature `GA08` (§4.9.2); required status codes and descriptions still need a full audit. |
| `IE005` (supported parsers) | Errors classified as syntax failures by the supported request parsers, and covered annotation failures, report `42000` with status detail. For numeric literals, this includes exceeding the supported exact precision or scale and exceeding the finite magnitude of the declared approximate type (§21.2 SR18, SR20). This rule also covers a non-root parent in `DROP GRAPH IF EXISTS /missing/name`, an incomplete `AS COPY OF` clause, and an empty `OPTIONAL` block or one that starts with `RETURN` (§14.4). Recognized but unsupported forms, such as a graph copy or `OPTIONAL { MATCH (n) }`, can report `0A000`; recognizing an optional construct does not validate its entire body. Request source exceeding 2 MiB raises implementation-defined `54000` with description `error: program limit exceeded`, not a syntax error. This is not a mapping for every SQLSTATE `54000`. Parameter-array construction, decoding and transport limits, and SQL function privilege errors retain their SQL integration diagnostics (see the [request boundary](client_status_ja.md)). The documented extensions are not a general fallback for invalid GQL. |
| `IE008`, `IE009`, `IE010` (request completion) | The request bridge does not define additional GQL warning, informational, or successful-completion subclasses. PostgreSQL can independently emit its own diagnostics. |
| `ID062` | Supported `LIMIT` and `OFFSET`/`SKIP` counts use exact scale-zero `bigint`. A bound NULL, negative exact scale-zero value, or invalid type or range reports `22004`, `22G02`, or `22G03`, respectively (§20.3). In fixed ambient requests, nested `EXISTS` checks these values when the page runs, after the preceding table has been evaluated. |
| `IS001` | Input and result sorts place NULL last in ascending order (the default) and first in descending order unless the key specifies `NULLS FIRST` or `NULLS LAST`. In an ICU-default PostgreSQL 18.7 database, 18 unflagged fixed-read requests per storage layout verified these defaults and secondary-key ordering of ties, including multiple NULLs, for direct, `CASE`, and `TRIM` string keys. Non-null strings followed `UCS_BASIC` (`B`, `Z`, `a`), not the SQL default (`a`, `B`, `Z`). |
| `IV011` | The typed open-graph property carrier stores Boolean, signed 32-bit integer, exact numeric (including all signed 64-bit integers), finite binary64 and UTF-8 string values. It preserves explicit NULL members. Both the native typed and JSONB open-graph property domains exclude element references; fixed requests check that distinction without inspecting stored values. General dynamic union typing is not implemented. |
| `IW018` (dynamic property operands) | Supported fixed request arithmetic, Boolean operations, character-string functions, and slice lengths require the corresponding runtime scalar family. They do not generate lax casts from lookalike values, such as a string containing decimal digits used as a number. This applies to typed and JSONB open graphs, independently of explicit `CAST`. Reached string primaries in concatenation and the source of `LEFT`/`RIGHT` are checked during operand evaluation, before the operator's NULL guard. |
| `IW019` (character strings) | For supported `CASE` and `COALESCE` with known character-string arms, the common type is the regular variable-length `STRING` with the documented limit, not a length inferred from the arms. The SQL carrier may differ to preserve U+0000. |
| `IW019` (open element references) | In fixed open-graph requests, the common type of supported same-kind `CASE` and `COALESCE` arms is the open node or edge reference type for that kind. Labels and graph identity do not create subtypes; an optional match can make the reference nullable. Tests on PostgreSQL 18.7 used references with the same local ID in two request-created typed graphs, covering comparisons, dereferences, input sorting, correlated queries, typed NULLs, and skipped versus reached deleted referents. Node and edge arms have no common reference type and are rejected during annotation, even on empty input. |
| `IW019` (declared container scope) | The checked list and closed-record declarations require optional syntax. Returning list or object shapes through direct SQL JSONB is not evidence that either is a declared GQL container type. This scope check does not close the general common-type audit. |
| `IW021` (dynamic exact arithmetic operands) | In supported fixed requests on either storage layout, exact arithmetic chooses the first exact type that contains each reached dynamic operand: `INTEGER`, `BIGINT`, then general exact numeric. A selected integer's range applies to unary signs before any broader result conversion; both integer types contribute scale zero to binary arithmetic. Static exact operands and general exact numeric candidates retain their scale. An arithmetic result keeps the range and scale selected by the operation, even when its value happens to fit a narrower integer. This also applies when another sign reverses a preceding negation. With only arithmetic results and NULL alternatives, `CASE` and `COALESCE` preserve the range and scale. A raw open property in any result arm can require another type selection, even if a different arm supplies the value. Only the first operand of `NULLIF` contributes to its result type. `BIGINT` uses a scale-zero exact SQL carrier. Bare property projections and direct SQL do not apply this selection. This is not a general precedence or assignment mechanism. |
| `IW021` (string operand controls) | In `UPPER` and concatenation inside `CHAR_LENGTH`, the tested dynamic operand requires a `STRING`. Both layouts returned the expected string result, propagated missing properties as NULL, and reported `22G03` with its status description for reached Boolean, integer, and floating-point inputs (a JSONB number surrogate in the legacy layout). Unselected arms did not cure their inputs. This checks a single candidate family, not the general precedence among multiple candidates. |
| `IW022` (inferred scalar results) | In fixed requests, non-null Boolean, string and numeric literals have material types. A scalar `CASE` with material results in every branch, including `ELSE`, preserves that property. An omitted `ELSE`, a `NULL` result arm or `NULLIF` keeps the result nullable. Same-family BOOL and STRING, statically combinable numeric types, and closed scalar unions of these types use the declared CASE result expressions to determine `COALESCE` nullability. Fixed NODE and EDGE choices with same-kind MATCH bindings also use their CASE result declarations. A nullable argument makes the declared result nullable even when a material argument is selected. Other families retain the existing inference from a guaranteed material argument. A single-row `MIN` or `MAX` inherits its operand type. `EXISTS`, `IS [NOT] NULL` and truth tests yield a material Boolean even under `NOT`. Ordinary comparisons and normalization tests can return UNKNOWN. The same distinction applies to predicates testing aggregate results. Element choices retain their reference family. A mandatory binding stays material through an optional match. New optional bindings can be NULL. Inference does not override explicit requirements. Unary signs preserve the numeric type across NEXT. Character operations preserve the source’s nullability and also allow NULL when a trim character or substring length can be NULL. A string containing U+0000 remains a string. |
| `ID023`, `IV008` | The regular representatives are `STRING`, `BOOLEAN`, `INT32` and `FLOAT64`. The STRING descriptor carries both length bounds. The regular names `INTEGER` and `FLOAT` retain their SQL carriers. |
| `ID089`, `ID090`, `ID091` (open graphs) | pggql uses `GRAPH`, `NODE`, and `EDGE` as the preferred terms for open graphs and their references, including `NODE REFERENCE` and `EDGE REFERENCE` as base type names. `PROPERTY GRAPH` is an alternative spelling for graph catalog commands and the open type. `gql.request` does not expose GQL type descriptors. |
| `ID028` | Signed regular `INTEGER` has binary precision 31 (excluding the sign) and scale zero. The `BIGINT` cast target has binary precision 63 and scale zero. The property carrier preserves its values in compact integer or exact numeric form without a separate BIGINT tag. |
| `ID037`, `ID079` | Regular `FLOAT` and unsuffixed scientific literals use finite IEEE binary64: binary precision 52 and exponent scale 10 in GQL terms, including subnormals and both signs of zero. |
| `IA004`–`IA006` (approximate literals) | For scientific literals of regular `FLOAT`, the request and Flagger convert the signed decimal value (mantissa times a power of ten) directly to binary64 (§4.16.5, §21.2). Conversion rounds to nearest with ties to even, including nonzero values rounded to signed zero. A magnitude beyond the finite bound is rejected before rounding. A request reports `42000` under IE005. The Flagger and direct SQL report `22003`. |
| `IA005`, `IA006` (implicit conditional casts) | In supported request `CASE` and `COALESCE` expressions with declared `FLOAT` result type, the selected exact number rounds to nearest binary64, ties to even (§20.7–§20.8). Unlike a literal, a selected value just beyond the finite magnitude bound can round back into range. A result that would overflow or round from nonzero to zero raises `22003` with the status description. Unselected arms are not converted. |
| `IA007` (exact division) | At the fixed quotient scale of 1,000, a magnitude less than half a unit (`5 × 10^-1001`) above the maximum rounds to the endpoint. An excess of half a unit or more raises `22003` for either sign. A nonzero quotient rounded to zero raises an arithmetic error independently of whether an in-range approximation exists. |
| `IL023` | The normal binary64 exponent range is -1022 through 1023; subnormals extend nonzero magnitudes down to `2^-1074`. `gql.request` scalar arithmetic reports `22003` for overflow and for nonzero magnitudes below `2^-1074`, even if they would round to that bound. Supported scalar `FLOAT` arithmetic attaches the status description, including mixed exact/`FLOAT` sums and differences. |
| `IA010`, `IA011`, `ID063`, `ID064`, `ID067` | Arithmetic involving `FLOAT` uses finite binary64 with the exponent limits above; exact dyadic arithmetic normally uses PostgreSQL `numeric`. Request exact division has precision 132,072 and fixed scale 1,000, with one rounding to nearest and ties away from zero. Direct SQL retains the variable quotient scale. Requests attach the `22003` description for exact precision overflow, loss of nonzero digits from an exact product, and a nonzero quotient rounding to zero. |
| `IA010`, `IL011` (exact `numeric`), `ID065`, `ID066` | SQL-visible exact addition, subtraction, and multiplication use the unconstrained PostgreSQL `numeric` range: up to 131,072 digits before the decimal point and 16,383 after it. Addition and subtraction declare the larger operand scale. Multiplication declares the sum of the scales. General exact results declare precision 131072 plus scale. A known product precision above 9223372036854775807 exceeds the implementation limit (SQLSTATE `54000`). Supported direct statically typed multiplication and binary addition/subtraction trees retain wider intermediates without rounding, for NULL tests, closed exact equality/ordering comparisons, and further operations in the same tree. Monadic signs on supported wider exact expressions preserve the primary's declared type and scale; ordinary-width and bounded unsigned sign checks are unchanged. A request result can be delivered at scale 16,383 when only trailing zeros fall beyond the carrier limit. Integral overflow or loss of any nonzero fractional digit at the numeric boundary raises `22003`. Division consuming wider values, captured replay, open operands, and projected/stored boundaries do not generally use the wider intermediate. The integer literal token limit is separate. |
| `ID068` | `CHAR_LENGTH` and `CHARACTER_LENGTH` return nullable signed 32-bit `INTEGER` (scale 0), including for typed UTF-8 strings containing U+0000. |
| `ID076` (optional `G100`) | Fixed singleton `ELEMENT_ID` uses a character string, carried as SQL `text`. The identifier is graph-scoped, string comparisons use `UCS_BASIC`, and an optional match miss yields NULL. |
| `ID059`, `ID095` | Scalar `COUNT` returns PostgreSQL `bigint`. Exact `SUM` uses `bigint` for `INTEGER` input and `numeric` for the other supported exact input types. The request interface attaches the `22003` status description if the final exact or `FLOAT` sum is out of range. |
| `ID096`, `ID097` | Request exact `AVG` declares an exact type with 131,072 integral digits. For a known operand scale in the PostgreSQL range, the declared scale adds 19 places up to 16,383. It retains a known operand scale above that limit. Material `numeric` results use a scale of at most 16,383, also the fallback when a narrower scale is unavailable. Direct SQL retains the existing value-dependent scale. `FLOAT` `SUM` and `AVG` return binary64. Requests include the `22003` description for a nonzero `AVG` that rounds to zero. |
| `IA012` | [`gql.flag`](#static-flagger) reports selected pggql extensions and processing options. By default it shows their historical SQL aliases (`PGGQL_*`). Set `pg_gql.flag_vendor_ids = on` for the [stable V001–V041 identifiers](../src/query/vendor_features.h) under §5.3.7. Standard IDs follow the concrete spellings in the specification. The setting preserves character positions and order. |

`IA023` defines the line terminator for simple comments, which are optional
(`GB02`, `GB03`); `--` (`GB02`) and `//` (`GB03`) terminated by LF, CR or CRLF are supported.
For compatibility, an unterminated final line comment is also accepted at
end of input. It does not contribute a newline to a separator.
The root catalog route does not require
constraining graph types, so this audit does not establish their normal
forms (`IV003`) or preferred names for their descriptors. The minimum profile
excludes optional data modifications (`GD01`). The separate [storage test](../test/sql/storage_record.sql)
uses `gql.request` to insert, update and remove properties on nodes and edges. Loading typed properties
through SQL binds an explicit value and is not GQL store assignment (§22.10).
In particular, that loading API does not exercise numeric assignment to a
narrower exact type (`IA005`–`IA007`, `IA021`) or assignment to a dynamic type.
The implicit conditional conversions in the table still apply to minimum-scope
read expressions; the optional explicit `CAST` forms are assessed separately.
`IE006` and `IE007` apply to catalog- and data-modifying GQL procedures in the
same transaction (`GP18`), not to SQL loading after catalog requests.
`IV010` applies only to universal comparison (`GA04`).
`ID004` applies to empty enumerated lists, not to the unit binding table.
`ID034` concerns the optional `DECIMAL` type names (`GV17`), not the exact
numeric carrier used for integer literals and arithmetic. `ID074` and
`ID075` concern `FLOOR` and `CEILING`, not the precision of basic arithmetic.
`IL018` applies to general path quantifiers, not fixed, unquantified matches.
The `IL015` limit for declared list types is outside this profile (`GV50`);
it is separate from the `RETURN` record-width limit above.
`IA013` concerns selective paths. `IL003` concerns key-label sets on
constraining element types. For `IA017`, typed SET raises `22G0M` for
repeated assignments to a property of the same element, even for equal
values (§13.3 GR 7 a). `IW012` concerns GQL insertion. The minimum route does not
require byte-string comparison (`IA016`), IEEE special values (`IA025`),
temporal values (`IA026`, `IL024`; `GV39`–`GV41`), path element lists or list ordinality
(`ID005`, `ID057`, `ID058`), advanced numeric functions and aggregates
(`ID069`, `ID070`, `ID098`, `ID099`), external object references (`IE001`),
or external procedures (`IW010`).
Other value-type normal forms (`IV008`) remain unverified where applicable.
The common-type selection `IW019` is separate from the static combination
rules for numeric and Boolean values (§22.19). Numeric combination uses
`IL011` or `ID037`; known Boolean arms combine as `BOOLEAN`.
Open dynamic union syntax is optional (`GV65`/`GV66`), so the documented
`IV011` property domain is not a definition of the open union's component
types (`IV012`/`IV014`). Typed SQL property values carry an explicit scalar
tag, and direct property projection does not reclassify the stored value.
The unary and binary arithmetic cases exercise overlapping candidates for
implicit dynamic curing (§4.14.4). The general `IW021` rules for the most
specific static value type (§4.12.6), dynamic union normal forms (§18.9),
and assignment to a dynamic type (§22.10) remain unverified.

For dynamic arithmetic operands selected by `CASE`, `COALESCE`, or
`NULLIF`, 84 unflagged public requests on PostgreSQL 18.7 agreed across
both layouts, including 28 requests of exactly 2 MiB with 58,554 distinct
outer `CASE` arms. Reached `INTEGER` and `BIGINT` minima reported `22003`
on negation, while a statically typed exact parameter and a selected
`FLOAT` retained their broader ranges. In multiplication, an integral
dynamic value within range contributed scale zero even when supplied at
scale 16,383. A fractional value, an integer outside `BIGINT`, and a
statically typed exact operand retained their scale and overflowed the
product scale. The witness used query parameters for general exact values
not storable in the native property map; JSONB also supplied these values
as matched properties. This exercises dynamic arithmetic, not stored
type tags or the full §22.20 ordering.

For `LEFT` and `RIGHT`, the length operand must be numeric (§20.24).
On PostgreSQL 18.7, 36 unflagged literal, parameter, and matched-string
checks in both layouts used binary64 lengths immediately around the
integer boundary and tested NULL propagation under two `extra_float_digits`
settings. They check the value used for slicing, not precedence among
candidate types representing the same length. Where both kinds are
eligible under §22.20, exact numeric candidates precede approximate ones;
a slice that receives the same length cannot distinguish this choice.
`CHAR_LENGTH` requires a string, so it is not an alternate numeric
precedence witness. The explicit `TRIM`
form (`GF06`), which can raise `22027` for a trim string of the wrong length,
is outside the minimum.

For numeric type combination (§§22.18–22.19, `IL011`), a check ran 48
requests with typed exact parameters in both layouts, using short and
compiled `CASE`, `COALESCE`, and `NULLIF`.
Unselected exact arms and typed nulls contributed their declared scale;
`NULLIF` kept the first operand's scale. An unselected division by zero
contributed scale 1,000 without running, and incompatible known arms
still reported `42000` on empty input or alongside a dynamic arm.
Another 672 unflagged requests (224 at exactly 2 MiB) checked the declared
scale through multiplication in projections, clause and inline predicates,
property maps, input sorts, and correlated queries in both layouts. The
scale was preserved in both wide conditionals and captured arithmetic.
At that checkpoint, reached product scales above 16,383 reported `22003`. A literal `NULL`
guarded the applicable operators but not an independent reached division
or static comparison validation. This is separate from the `IW019` choices
for supported string and reference supertypes.

An unflagged comparison audit ran 15 requests per layout on PostgreSQL 18.7
(§19.3, §§22.12–22.14). A declared mismatch returned `42000`, including with
typed Boolean `UNKNOWN`, empty input, an unused arm, and a nested query. An
untyped `NULL` comparison returned unknown. An encountered Boolean/number
mismatch in a dynamic property returned `22G04` with status detail in
predicates, `DISTINCT`, and sorting; an unreached mismatch did not fail.
Equal exact and approximate values in native typed storage, or equal JSONB
numbers with different scales in legacy storage, compared equal and
collapsed to one `DISTINCT` row. This does not establish universal comparison
(`GA04`).

An independent PostgreSQL 18.7 check bound `INTEGER`, exact `numeric` with
scale three, and `FLOAT` values that all represent 7. The operands compared
equal, but unit `MIN` retained their respective carriers and `SUM` used
the declared operand type. In particular, the exact result kept its scale.
This tests declared typing, not selection of the narrowest type containing
a value. Exact and approximate values do not compete in the same static
base type in §4.12.6, even when they compare equal. Numeric aggregate
overflow also cannot distinguish the precedence among exact numeric types:
the `22003` classification in §20.9 is the same either way.

For fixed open-graph `MATCH` natural joins (§4.4.1, §16.3), the candidate
records have fixed field names with open node or edge reference fields.
Labels constrain matching, not the reference types considered by the join.
Shared fields are checked for matching reference kinds during annotation and
joined by identity; a shared NULL does not match a reference, while a NULL in
an unshared field does not restrict the join. This is evidence for that
restricted join case, not a general `IW021` ordering for competing types.

Forty-four unflagged fixed-read requests on PostgreSQL 18.7 checked this
ordering in both layouts. Property maps and predicates read the local
candidate for a redeclared name and the incoming value for an inherited-only
name. A candidate rejected by identity still reports a reached `22G04`,
including inside `EXISTS`; an empty incoming table skips evaluation but
still rejects a future binding at annotation with `42000`. On an optional
miss, an inherited reference stays bound and an inherited NULL stays NULL.

On PostgreSQL 18.7, a typed open-graph fixture exercised scalar and reference
expressions in `RETURN`, clause and inline predicates, input ordering, and
explicit and shorthand `EXISTS`. Separate witnesses checked exact row order
for nullable Boolean keys, strings containing U+0000, and nested `EXISTS` keys.
Invalid static operands returned `42000` with status detail even on empty input.
For example, `NULLIF(n, n).p` yields NULL, but `NULLIF(NULL, n).p` does not
acquire a reference type from its comparand and is rejected. A property source
with nested `CASE` or `COALESCE` involving supplied references also rejects
incompatible result types on empty input and in skipped arms. Same-kind
branches retain their reference type, including a typed NULL. In both open
storage layouts, a null-typed first argument to `NULLIF` keeps the result
null-typed even when the comparand is a node or edge. A reached computed
comparand still reports its `22012`; a skipped expression does not run.
These checks do not cover all declared-type combinations or all uses of `EXISTS`.

Further fixed ambient `EXISTS` checks covered visibility from two to 32
nested scopes, shared-name qualification and optional fallback, and status
detail for an invalid binding on empty input and an evaluated division by
zero before a later empty `MATCH`. A 51-case placement matrix covered both
graph-pattern delimiters and the explicit nested query in clause predicates,
node and edge predicates and property maps, conditional and Boolean
expressions, projections, and input sort keys. A separate check verified that
`OPTIONAL MATCH` with no new binding names preserves all matches and emits
one fallback row only on a miss (§14.4). `RETURN NO BINDINGS` is an internal
rewrite, not accepted request syntax. Separate checks exercised as many as
64 nested correlated `EXISTS` predicates, including matches and misses.
The 64-level checks also verified static `42000` on empty input, `22012`
only when reached, and the unchanged direct SQL limit. Excessive depth
still reports PostgreSQL's `54001`. These checks do not cover optional
quantified or selective patterns.

For Boolean predicates (§16.13, §20.20), PostgreSQL 18.7 checks exercised up
to 256 nested `AND`/`OR` groups in clause `WHERE`, inline node and edge
predicates, and correlated `EXISTS`. The request API and Flagger no longer
reject these at 33 groups. Three-valued logic, skipped and reached `22G03`,
and static `42000` on empty input were preserved. With `max_stack_depth` set
to 512 KiB, both APIs returned `54001` for 4,096 nested groups, and the same
session accepted subsequent requests. Direct SQL retains the 32-level limit.

For scalar expressions (§20.2, §20.21, §20.24), requests and the Flagger also
use PostgreSQL stack checks instead of the fixed 32-level limit. Tests
exercised 96 nested arithmetic groups or character functions in `RETURN`,
`WHERE`, inline predicates, and nested `EXISTS`. Tests confirmed quoted
property sources, embedded U+0000, skipped and reached `22012`, and static
`42000` on empty input.
At `max_stack_depth` of 192 KiB, 480 nested functions returned `54001` in
both APIs without ending the session. Direct SQL still limits this nesting
to 32 levels. At the default stack setting, an unflagged comparison with
254 nested calls and a projection with 511 nested calls reached the current
256- and 512-term budgets, respectively. Both APIs rejected one more term
with `54000`.

Separate §22.18–§22.19 witnesses checked conditional results with known scalar
types. Exact results retained up to 131,072 integer digits at a scale of
16,383 from an unselected arm. Mixed numeric arms rounded to binary64,
including ties and signed zero. String results retained U+0000 and decomposed
characters. These value checks do not establish §22.20 type precedence.

For §4.12.6, only supported types that contain the value and share its
static base are candidates. Numeric comparison can consider an exact and an
approximate value equal without making their type candidates overlap. The
`NULL` fallback uses `ID085` separately. Set-function witnesses retained the
exact scale and the approximate kind in `MIN` and `MAX`. Intermediate
numeric overflow and string truncation reported `22003` and `22001` with
status detail (§20.9); this does not establish a general precedence
algorithm for overlapping candidates. Negation of the minimum signed
`INTEGER` in a typed open property reported `22003` with status detail in
`RETURN`, `MIN`, `WHERE`, and a nested `EXISTS`. A `FLOAT` property and a
wide exact parameter with the same magnitude did not overflow. These
checks demonstrate that unary evaluation does not silently widen the
stored `INTEGER`; they do not establish the general `IW021` order.

An unflagged dynamic `COALESCE` can produce the computed exact value
`-2147483648.00`. Both `INTEGER` and a wider exact type contain this value.
Unary negation of the dynamic result now selects `INTEGER` and reports
`22003`; negation of a statically typed exact parameter with the same value
still returns `2147483648.00`. Fractional values keep their scale, and
values outside the `BIGINT` range use the general exact type.

The same distinction holds when unary minus consumes a selected
`CASE`, `COALESCE`, or `NULLIF` result from a typed open property. A later
width check found that unflagged fixed projections could report `54000`
when wide conditionals included property access on computed references.
Native typed projections now compile eligible selectors of matched nodes
and edges and reuse the lookup plan for each reached occurrence. This
preserves the selected scalar kind, NULL semantics, evaluation order, and
per-read invoker RLS. The former 520-argument `54000` cases now work when
the matched-reference selector contains eligible fixed `EXISTS`. At 2 MiB
exactly, projections with 40,327 abbreviated probes or 35,543 correlated
explicit `RETURN` probes are accepted without extension flags. A separate
witness exercised 521 distinct reached probes, and repeated nested runs
checked capture and plan lifetimes. Other compilable operands can use
the same evaluator: at exactly 2 MiB, 59,917 `NULLIF` operands containing
`EXISTS` or 45,589 single-arm `CASE` arguments containing `EXISTS` passed
without extension flags. A guarded `CASE` on a Boolean property also
passed. SQL-only arms, including guards using the optional labeled predicate
(`G111`), retain the shared SQL budget.

Wide nested projections also compile eligible probes inside shared `EXISTS`
bodies. At exactly 2 MiB, two reached occurrences of the same enclosing body
each evaluated a projection with 29,724 `NULLIF` operands. Each occurrence
retains its own RLS checks, short-circuiting, and execution errors. Varying
a literal outside the wide projection still gives each enclosing occurrence
its own value; changing a nested probe inside it keeps that body distinct.

Element-valued projections with eligible `EXISTS` also passed at exactly
2 MiB: searched `CASE` with 44,617 repeated conditions, simple `CASE` with
59,914 repeated comparands, and `COALESCE` with 49,929 repeated arguments.
The tests checked the selected element identity, not just row count, including
references inherited from a preceding `OPTIONAL MATCH`.

Fixed input sort keys with eligible `EXISTS` also accept these flat lists.
At exactly 2 MiB, 59,915 occurrences worked on the initial unit table,
59,914 between `MATCH` clauses, and 59,915 before `RETURN`, all without
extension flags. Both APIs reject one further byte. The correlated key
cannot see future bindings, even on empty input. Terminal sort keys
continue to reject nested queries.

Element-valued input sort keys with eligible `EXISTS` preserve exact
graph ID order and NULLs. At 2 MiB exactly, searched `CASE` with 44,618
repeated conditions, simple `CASE` with 59,915 repeated comparands, and
`COALESCE` with 49,928 repeated arguments all ordered adjacent IDs above
the binary64 exact-integer boundary without extension flags. Both APIs
rejected one further byte. The checks also covered inter-`MATCH` batching,
nested sorts, and both storage layouts. A key with 28,339 repeated `EXISTS`
bodies that each sort their own input also passed at exactly 2 MiB.

Mixed `EXISTS` and matched-element tests also passed at exactly 2 MiB:
31,298 searched `CASE` conditions with identity equality, 38,127
element-valued simple `CASE` comparands in a nested projection, and
28,726 conditional presence tests in an input sort. The tests compared
aliases of the same element, covered NULL-extended bindings, and kept
unreached probes from evaluating. A NULL selector with 48,769 element
comparands also passed at that length. Both storage layouts passed wide cases.

Both storage layouts also accepted unflagged fixed predicates at exactly
2 MiB: clause `WHERE` with up to 43,689 conditions or 42,797 simple `CASE`
comparands, plus inline conditions, Boolean pattern-map values, and nested
`EXISTS` filters. Both APIs rejected one further byte.

Scalar-only conditions also passed at exactly 2 MiB in both layouts:
up to 55,186 shorthand probes, 30,839 probes with a direct `COUNT(*)`
projection, and 33,287 probes that directly project a nested `EXISTS`.
The checks covered inline and clause predicates, pattern maps, nested
filters, and input sort keys. A projected false `EXISTS` still supplies
a row, while an empty unit-grouped `MATCH` supplies none. Repeated reached
set-function bodies report `01G11` for each NULL elimination.

Both layouts also passed unflagged Boolean `CASE` predicates that mix
source-shared `WHEN EXISTS` arms with up to 30,391 independent probes in
`ELSE`, at exactly 2 MiB. The checks included clause and inline predicates,
pattern maps, nested filters, comparisons of the Boolean result, and
presence tests on an element-valued `CASE`. A selected `UNKNOWN` or NULL
element does not run `ELSE`; a missed run does.

Element-valued projections in both layouts also passed at exactly 2 MiB
with up to 44,618 probes inside a nested `CASE` result or either `NULLIF`
operand. The result uses matched identities, evaluates only the selected
branch, and still resolves skipped bodies. A volatile invoker policy
confirmed that all 521 reached occurrences of an identical body checked
visibility independently.

Scalar `NULLIF` also accepted a shared `CASE` with up to 30,837 independent
probes in either operand at exactly 2 MiB in both layouts. A NULL first
operand does not hide an error evaluating the second.
Projection checks at exactly 2 MiB also passed for addition and
multiplication (49,928 probes each), and for `CHAR_LENGTH` and
concatenation (44,616 each), with no extension flags in either layout.
The SQL operators keep their typing and evaluation rules; only the
wide conditional operands use the compiled frames.
Both layouts also passed at exactly 2 MiB with the mixed arithmetic
in input sort keys, clause and inline predicates, pattern maps, element
identity tests, and beside a set function projected inside `EXISTS`.
The 22 checks used up to 49,928 probes, without extension flags. Both
APIs rejected one additional byte, and reached set functions preserved
NULL elimination warnings.
Computed property sources passed another 12 unflagged checks at exactly
2 MiB in both layouts, including Boolean tests, filtering, input ordering,
and projection inside `EXISTS`. In JSONB compatibility storage, these
lookups retain JSONB values and existing diagnostics. A volatile policy
verified 521 separate visibility checks for reached lookups.
At the same boundary, JSONB projections also passed with 33,823 nested
`COALESCE` arguments or 22,549 searched `CASE` arms over computed properties.
Five more JSONB checks passed for projected and filtering comparisons,
either `NULLIF` operand, and direct input ordering with these choices.
Simple `CASE` passed 22 more unflagged checks at exactly 2 MiB across both
layouts, including clause `WHERE`, input ordering, and projection inside
`EXISTS`. The cases exercised a 40,327-argument selector or comparand and
up to 29,125 computed comparands. Two additional JSONB cases preserved
container equality and JSONB results. A volatile policy verified one
selector lookup and 521 separate comparand lookups on the compiled path.
Ten more unflagged checks at the same boundary covered using a simple
`CASE` result in comparison, `COALESCE`, `NULLIF`, or either operand
position of another simple `CASE`, across both layouts.
Clause and inline `WHERE` also passed equality and truth tests over a
Boolean simple `CASE` with 27,592 computed comparands at exactly 2 MiB
in both layouts. Selecting NULL still filtered out the row.
Another 24 unflagged checks at exactly 2 MiB covered node and edge
projection, node input ordering, computed property access, and projection
inside `EXISTS` across both layouts. A selected NULL skipped later
comparands and property lookup. A volatile policy verified 521 independent
comparand reads and a separate read of the selected node's property.
Eight more exact-boundary checks covered mixing computed properties with
current-row fallbacks and a shared guard with an independent identity
choice. The JSONB check with a volatile policy verified that only computed
lookups reapply invoker visibility.
Ten further unflagged checks at exactly 2 MiB covered an ordinary guard
before shared dispatch, searched `CASE` and `COALESCE` wrappers, and
comparison in clause `WHERE`, across both layouts.
A further ten exact-boundary checks verified mixed `RETURN` projections
at the top level and inside `EXISTS`, input sort order, `NULLIF`'s first
operand, and a simple `CASE` comparand.
Fourteen further checks used the choices directly as Boolean guards,
logical operands, or filters in the two layouts. The regression checks
also distinguish a reached non-Boolean value (`22G03`) from a skipped one.
Addition, multiplication, character length, concatenation, and arithmetic
in `WHERE` added ten exact-boundary checks in the two layouts. The JSONB
filter no longer inlines a wide operand when there is no shared guard.
In both layouts, a two-row `EXISTS` body at exactly 2 MiB still reported
division by zero on the second row, even though the first produced a result.
Eighteen additional checks at exactly 2 MiB covered independent JSONB
`WHEN` guards, including logical operations, comparisons, NULL tests, and
`NULLIF`. The reached type and comparison errors and the per-lookup invoker
visibility checks were preserved.
Within repeated guards, compiled arithmetic and string operators consume
the JSONB values with the same coercion as ordinary SQL. Boundary checks
covered scalar, raw JSONB and element results, filters, property maps,
projections within `EXISTS`, and mixed `WHERE` and `RETURN` in one request.
Mixed FLOAT/exact products preserve both primary evaluation order and
operator operand order; an earlier FLOAT division error is not replaced
by a later incompatible JSONB conversion.
Ten further exact-boundary checks used arithmetic in simple `CASE`
comparands. Compiling a raw JSONB selector and its arithmetic comparands
together prevents a clause `WHERE` from expanding 27,593 arms into SQL.
Twelve further 2 MiB checks exercised independent `EXISTS` tests in
conjunctions, disjunctions, inline filters, mixed projections and
correlated bodies in both storage layouts, reaching 31,774 terms.
A volatile RLS policy observed each reached computed property lookup,
but no extra visibility check for ordinary current-row properties or
for short-circuited lookups.
Another sixteen exact-boundary checks interleaved ordinary element and
property comparisons and NULL tests with compiled predicates, including
across separate `MATCH` and `OPTIONAL MATCH` scopes.
Eight more covered inline edge predicates, endpoint properties, nested
`EXISTS` and typed request parameters in both storage layouts.
The same boundary also held for distinct bodies in flat predicates:
63,885 standalone projections, 29,280 correlated matches, and 31,942
bodies inside computed property tests in each storage layout.
Scalar-valued simple `CASE` nested in wider expressions passed another
twelve exact-boundary checks in both layouts, including beside an ordinary
projection and inside a correlated `EXISTS`. In JSONB compatibility storage,
six more checks covered `CASE` and `COALESCE` mixing raw JSONB with exact,
approximate, and string results, including in an `EXISTS` projection.
Selected containers were preserved, and comparisons consumed the converted
scalar result only when reached.
Shared searched `CASE` dispatch also accepted 46,601 mixed arms at exactly
2 MiB, preserving a selected NULL or an exact scalar's declared scale.
Flat Boolean projections and input sort keys interleaving distinct `EXISTS`
bodies with scalar tests passed eight exact-boundary checks in both layouts.
A nested `RETURN` sorted by a projected name reached 47,913 bodies at
exactly 2 MiB. Both APIs rejected one further byte.
Both layouts also passed eight exact-boundary checks with flat `CASE`
guards in clause and inline filters, pattern maps, and a correlated
`EXISTS` filter. The pattern-map case reached 72,312 probes.
Clause `WHERE` also passed at exactly 2 MiB with 20,164 groups interleaving
ordered same-graph reference tests and computed property checks containing
`EXISTS`. Both layouts preserved the comparison direction and short circuiting.
Flat `RETURN` with `EXISTS` and `COUNT`, `MIN`, or `MAX` of a property
passed six more tests at exactly 2 MiB in both layouts, including arithmetic
over an extremum. In JSONB compatibility storage, `COUNT` counted a
container, reached NULL elimination emitted `01G11`, and `MIN` rejected a
container with the same diagnostic as the ordinary SQL evaluator.
Native typed requests passed ten more unflagged checks at exactly 2 MiB
with durable reference parameters, including reference selection and return
(up to 46,602 probes), identity and order comparisons, property reads, and
a nested `RETURN` sorted by its projected name. Both APIs rejected one more
byte. Durable comparison distinguishes replaced elements with the same ID;
only reached, non-NULL property reads check invoker visibility.
Without `EXISTS`, a 520-arm searched `CASE` over supplied references also
used to hit `54000` with no extension flag. Fixed requests now compile that
conditional when returning or comparing the selected reference, or reading
its property. Eleven checks across both working-graph layouts reached
59,915–59,917 arms at exactly 2 MiB, including a nested projection and a
selected typed NULL. Both APIs rejected one more byte. Copying a hidden
or deleted reference still succeeds; reaching its property read reports
`42000` or `22G11`, respectively.
Four more exact-boundary checks covered per-row `COUNT`, `MIN`, and `MAX`
over durable references and a reference-valued input sort key. A reached
NULL aggregate operand emitted `01G11`; a skipped operand did not.
Six checks per storage layout also reached exactly 2 MiB with matched-element
`COUNT`, `MIN`, and `MAX`, including comparison and computed property access
on extrema over a conditional element operand.

Exact numeric parameters to `gql.request` retained 131,072 integer digits
and a scale of 16,383. Separate checks verified exact-vs-binary64
comparison, property maps, correlated `EXISTS`, and that skipped
conditional arms contribute their declared scale. A page count with
nonzero scale is rejected as `22G03` even when its value is zero. This
does not add exact numeric frames to the stored property domain or
change the direct SQL parameter API.

### Static flagger

`gql.flag(statement)` parses query or graph DDL text without running it and
returns `feature_id` and the one-based `character_position` of each recognized
occurrence. In UTF-8, positions count Unicode code points, not bytes.
Flagging a form does not mean `gql.request` accepts it. For example, direct SQL
accepts `RETURN 1`, which the flagger reports as `PGGQL_UNNAMED_RETURN_ITEM`;
the request parser requires an alias for that expression.
Long UTF-8 statements reuse a position index so dense flags do not repeatedly
scan the entire prefix. For example:

```sql
SELECT * FROM gql.flag('MATCH (n) RETURN GRAPH_ID(n) AS id LIMIT 1')
ORDER BY character_position;
```

This reports `PGGQL_GRAPH_ID` and `GQ13`. The parser reports
`PGGQL_ELEMENT_LABELS` for `LABEL` and `LABELS`, `PGGQL_PATH_ACCESSORS`
for `NODES`, `EDGES`, `NODE_IDS`, and `EDGE_IDS`, and `PGGQL_GROUP_ACCESSORS`
for `GROUP_ELEMENTS` and `GROUP_PATHS`, at the function name.
`PGGQL_PATH_PREFIX_BEFORE_VARIABLE` marks a search or mode prefix before a
path declaration, `PGGQL_PATH_SUFFIX_BEFORE_MODE` marks a path or group
suffix before the mode, and `PGGQL_ZERO_PATH_COUNT` marks a zero selector count.
`PGGQL_ZERO_PATH_UPPER_BOUND` (V041) marks an explicit upper bound of zero
in a graph pattern quantifier, including `{0}` and `{0,0}`. A lower bound of
zero with a positive or omitted upper bound does not trigger this flag.
`PGGQL_DELIMITED_VARIABLE` marks the opening delimiter of a quoted variable
declaration or reference (§§16.7, 20.12, 21.1), including subpath names and
quoted sort keys resolved as variables. Identical operands in compacted
arithmetic or concatenation still report each source occurrence. It does
not mark a delimited label, property name, parameter name or `AS` alias
declaration in a query, or a token parsed as a string literal. Standard path findings
such as `G038` and `G048` are unchanged.
`PGGQL_GROUP_BY_EXPRESSION` marks a grouping key other than a bare binding.
`PGGQL_SET_PROPERTY_MAP_PARAMETER` marks the parameter in `SET n = $properties`.
`PGGQL_SQL_TYPE_SCHEMA` marks the dot in a SQL-qualified graph type name.
`PGGQL_EMPTY_GRAPH_TYPE` marks the opening brace of `{}` in inline and named
graph type definitions. It is an extension to §18.1, separate from the
standard open graph type `ANY`.
`PGGQL_DELIMITED_NODE_TYPE_ALIAS` marks the opening delimiter of each quoted
local node type alias or endpoint alias reference (§18.2–§18.3). Quoted graph
and element type names, labels and property keys do not use that extension.
`PGGQL_UNNAMED_RETURN_ITEM` marks a `RETURN` expression missing a required
alias, and `PGGQL_ANONYMOUS_INLINE_WHERE` marks anonymous element `WHERE`.
For writes, `PGGQL_INSERT_PATH_NAME` marks a path declaration in `INSERT`
(§16.5), and `PGGQL_EMPTY_INSERT_PROPERTIES` marks the opening brace of an
empty `INSERT` property specification. A `SET` replacement can use `{}` without
that flag. `PGGQL_MULTI_LABEL_UPDATE` marks the `:` or `IS` of a `SET` or
`REMOVE` item joining multiple labels with `&` (§13.3–§13.4); separate
single-label items do not use that extension. The ISO write flags are unchanged.
`PGGQL_INTEGER_TYPE_ABBREVIATION` marks the start of an extended integer spelling
such as `SIGNED INT`, `UNSIGNED INT32`, or `SMALL INT` (§18.9). Standard spellings
include `INT`, `SIGNED INTEGER`, `UNSIGNED INTEGER32`, and `SMALL INTEGER`.
Width and size flags still apply to the corresponding extensions.
`PGGQL_NULL_TEST_EXPRESSION` marks the `IS` of a null test on a non-primary
value expression, such as `n.age + 1 IS NULL` without parentheses (§19.5).
`PGGQL_COMPARISON_PREDICATE_OPERAND` marks an unparenthesized predicate used
as a comparison operand, such as `TRUE = EXISTS { ... }` (§19.3).
A parenthesized predicate or a predicate used directly in a truth test is not flagged.
`GA09` (§22.13) marks `=` and `<>` in graph-pattern predicates when both
operands resolve statically to visible path variables, including supported
local subpaths and inherited whole paths in `EXISTS`. Path metadata
comparisons, element comparisons and null tests do not themselves use this
flag. The flagger also reports `GA09` once at `MATCH` (at the start of the
pattern for bare `EXISTS` shorthand) when a whole path is yielded by the
pattern or already present in its working bindings. The natural join uses
the whole declared operand types, even when the path is not a shared key
(§16.3). A local subpath declaration alone does not add a join flag.
`PGGQL_SIMPLE_CASE_EXPRESSION` marks a non-primary simple `CASE` selector or
implicit equality operand, such as `CASE CHAR_LENGTH(s) WHEN 1 ...` (§20.7).
Explicit comparison operands and searched `CASE` conditions do not use that flag.
The default-off `pg_gql.legacy_return_grouping` is a processing alternative
for direct SQL queries, not a mode of `gql.request`. With it enabled, the flagger reports
`PGGQL_LEGACY_RETURN_GROUPING` once at the read `RETURN` without `GROUP BY`
when a top-level aggregate in the projection or a terminal `ORDER BY` key
establishes implicit grouping. In quantified patterns it distinguishes
horizontal aggregates over group variables from vertical aggregates over
constants, singleton bindings, or the result of a horizontal aggregate.
With `pg_gql.legacy_select_grouping = off`, `SELECT ... FROM` evaluates
aggregates per input row when the grouping list is absent or empty.
With the 1.0.0 compatibility setting (on by default),
`gql.flag` reports `PGGQL_SELECT_IMPLICIT_GROUPING` once for implicit grouping
at `SELECT`, including mixed items and compound vertical aggregates. This also
applies to vertical aggregates in `NEXT SELECT` without `FROM`. A standalone
`SELECT` without `FROM` gets no implicit grouping flag. A horizontal
aggregate alone supplies no implicit group. An explicit empty set reports
`PGGQL_SELECT_EMPTY_GROUPING` in compatibility mode. The ordinary `GQ01`
and explicit `GQ15` flags remain available in either mode.
For nonempty grouping lists, `PGGQL_SELECT_GROUP_ALIAS` marks a grouping
name introduced by the projection and absent from the input.
`PGGQL_SELECT_GROUP_WITHOUT_AGGREGATE` marks grouping without an
aggregating select item.
The `pg_gql.typed_open_graphs` setting selects `native-v2` (off) or
`native-typed-v2` (on) for direct SQL `gql.execute_ddl` open-graph creation;
`gql.request` always creates open graphs as `native-typed-v3`. This is a
storage selection at the SQL boundary, not a GQL syntax or request mode.
The same catalog text gets the same flags under either setting.
`pg_gql.enable_fixed_cycle_count` and `pg_gql.enable_fixed_leaf_count` permit
alternate execution plans for eligible fixed matches; they do not enable
syntax or select a different result. In an ambient `gql.request`, ungrouped
`COUNT(*)` still counts each input row on its unit table and does not use
the implicit whole-match cycle optimization. The optimizer skips these
count rewrites on graphs with an edge-direction column, including
`native-typed-v3`. On PostgreSQL 18.7, eligible JSONB reads were observed
using fixed-cycle aggregation in direct SQL with legacy grouping and
fixed-leaf aggregation in explicitly grouped requests. Turning off the
respective optimization preserved the checked counts, group keys, and
diagnostics. The flagger reports the syntax and the legacy grouping mode
independently of these planner settings.
The deprecated `pg_gql.enable_chunk_expand` requires an explicitly named
graph in direct SQL `gql.query`; switching it on does not enable compressed
adjacency expansion in `gql.request`. In eligible JSONB requests,
`pg_gql.enable_shortest_bfs` and `pg_gql.enable_shortest_layer_expand` can
change the plan without changing the static flags. On PostgreSQL 18.7,
breadth-first search, shared-layer enumeration, and plain enumeration
returned the same 64 tied shortest paths. The tested quantified requests
on `native-typed-v3` returned `0A000` with either setting; fixed reads on
both layouts were unchanged. [`max_states`](phase_2d_shortest_en.md#execution-and-resource-contract)
limits the work of the chosen strategy, not the result of a successful
request.
`GE09` (§20.1) marks aggregate functions in supported clause `WHERE`
predicates, write value expressions, and direct operands of other aggregates.
`GQ17` (§22.7) marks the aggregate name when it maps a non-bare operand
over a statically visible group binding, for example `COUNT(e.weight)` on a
quantified `e`. A bare `COUNT(e)`, an explicit `GROUP_ELEMENTS(e)` list, or an
outer aggregate that only consumes a reduced value does not use this flag.
`PGGQL_GROUP_LEAF_AGGREGATE` marks the aggregate name when it reduces each
leaf of a nested group separately. GQL binds one list of element references
for this operation (§22.6–§22.7); pggql preserves the enclosing repetitions
in the result. The flag applies to bare and mapped operands but not to a
flat group or an aggregate over an explicit group list.
The pggql extension `PGGQL_GROUP_MEMBER_PROJECTION` marks the start of a
`RETURN` item that directly maps a scalar expression over a group, returning
a list rather than reducing it. Plain group-list references, explicit group
accessors and expressions that only use aggregate results are not marked.
`PGGQL_GROUP_MEMBER_PREDICATE` similarly marks each operand of a graph
pattern's clause `WHERE` that implicitly maps a scalar expression over a
group, for example `e.weight = $weights`. It does not mark inline hop
conditions or horizontal aggregates.
`PGGQL_GROUP_MEMBER_SORT_KEY` marks the start of an input or terminal sort
key that directly maps a scalar expression over a group. Ordering by an
already computed result alias, a bare group list, or a reduction does not
add this flag.
`PGGQL_GROUP_MEMBER_WRITE_VALUE` marks the start of each `INSERT` or `SET`
property value that directly maps a scalar expression over a `MATCH` group,
including individual properties in a replacement map. A value that only
uses the result of a reduction is not marked.
In input `ORDER BY` and read `RETURN`, value-expression parentheses, `CAST`,
`COALESCE`, `NULLIF`, and `CASE` result arms can introduce ordinary value
expressions inside an aggregating expression. A horizontal aggregate there
is flagged as `GE09`; outer input aggregates do not require `GE09`, `GQ14`,
or `GF20`. The flagger reports `PGGQL_VERTICAL_AGGREGATE_SUBEXPRESSION`
for vertical aggregates in ordinary value expressions regardless of
`pg_gql.legacy_vertical_subexpressions`. This compatibility setting
applies to read projections and final sort keys.
Parentheses used just for Boolean grouping do not introduce this boundary.
`PGGQL_NESTED_AGGREGATE` marks each inner aggregate in an aggregate argument.
`PGGQL_AGGREGATE_PROCEDURE_BODY` marks the `VALUE` or `TABLE` keyword for a
braced subquery in an aggregate. Both forms violate §20.9 in `gql.request`.
Separate projections with `NEXT` to aggregate a previous result.
`PGGQL_AGGREGATE_EXISTS_SHORTHAND` reports the direct SQL extension that
permits graph-pattern or `MATCH`-block shorthand in an aggregate operand.
It marks `EXISTS`; the `GQ22` flag for a `MATCH` block is independent.
An aggregate in the outer expression of a `RETURN` item or a terminal
sort key is not flagged as `GE09` by this check. After `RETURN`, a sort key
reports `GF20` at its start only when an aggregate occurs in its outer
value expression (§14.10). Value-expression parentheses, `CAST`, `COALESCE`,
`NULLIF`, and `CASE` result arms separate that scope; Boolean grouping does not.
Complex keys still report `GQ14`, including recognized compound keys that the
engine does not execute. Input sort keys do not report `GQ14` or `GF20`.
Focused `SELECT` keys can report `GQ14` but not `GF20`. Its own `OFFSET`/`SKIP`
and `LIMIT` clauses do not report `GQ12` or `GQ13`: §14.12 has those clauses
directly, not as the §14.9 page statement. A bare
double-quoted terminal key matching a decoded output name from an explicit
`RETURN` list or a fixed, non-selective top-level `RETURN *` is a column
reference and does not report `GQ14`.
An unaliased double-quoted item matching a visible fixed, non-selective
`MATCH` binding is a bare binding, not an unnamed item. This includes
inherited names in fixed `EXISTS` in result lists and clause `WHERE`.
For `CREATE GRAPH scratch ANY DROP GRAPH scratch`, the flagger marks `GC04`
at `CREATE` and `DROP` and `GG01` at `ANY`, without checking whether `scratch`
exists. A trailing semicolon in a query or catalog statement reports
`PGGQL_TRAILING_SEMICOLON` at the semicolon. Semicolons in quoted text and
comments do not.
Standalone and terminal `SESSION CLOSE` report `GS18` at `SESSION`
(§7.3 as corrected by Cor. 1:2026). Flagging does not close the session.
With an explicit `RETURN` or `SELECT` list, each reference in a result sort key
to a name not projected as an alias reports `GA07` at the reference's position,
including in compound and aggregate expressions. For both statements `GQ16` also
reports such references in the outer value expression of supported keys, for example
`ORDER BY n.score + 1`. An intervening value expression, such as a `COALESCE`
argument, a `CASE` result, or a parenthesized value expression, still reports
`GA07` but not `GQ16`. For example, `ORDER BY (n.score = 1)` keeps both
flags, whereas `ORDER BY (n.score) = 1` reports `GA07` only.
These checks also cover statically visible inherited references omitted by
a nested `RETURN *`. Re-declaring such a name inside the nested `MATCH`
does not make it an output alias; local star outputs do not get these flags.
Standard feature IDs currently cover `OFFSET`/`SKIP`, `LIMIT`, explicit null placement (`GA03`),
`GROUP BY`, complex and aggregate sort keys, `SELECT`, direct `EXISTS` match
blocks, explicit match modes (`G002`, `G003`), path declarations (`G004`),
quantifiers on paths and edges (`G035`, `G036`), bounded and unbounded quantifier forms (`G060`, `G061`),
parenthesized paths with subpath declarations, mode prefixes, or local `WHERE`
(`G038`, `G048`–`G050`), path searches and `KEEP` (`G005`–`G007`),
explicit modes, `PATH`/`PATHS`, and selectors (`G010`–`G020`),
non-local inline predicates, including captures in fixed ambient `EXISTS`
(`G041`), and parenthesized path predicates that reference an element declared
outside that path (`G051`). `G051` covers direct references, including to
bindings inherited by `EXISTS`, and captures through fixed, non-selective
ambient `EXISTS` in the path predicate. Local declarations, path variables,
and nested result aliases do not count as non-local element references.
Other tracked features include
questioned paths (`G037`), path multiset alternation and path union (`G030`–`G033`), simplified path pattern expressions (`G039`, `G080`–`G082`), adjacent vertex patterns (`G046`), optional MATCH edge forms (`G043`–`G045`), undirected edges in INSERT and edge type declarations (`GH02`),
edges adjacent to parenthesized paths instead of direct node patterns (`G047`),
label wildcards (`G074`), directed predicates (`G110`), labeled predicates (`G111`), source/destination predicates (`G112`), `ALL_DIFFERENT` (`G113`), `SAME` (`G114`), `PROPERTY_EXISTS` (`G115`),
`ELEMENT_ID` (`G100`), graph reference value expressions and graph/binding-table subqueries (`GE01`–`GE06`), Boolean `XOR` (`GE07`), reference parameters (`GE08`), advanced numeric, trigonometric, and logarithmic functions (`GF01`–`GF03`), `PATH_LENGTH` (`GF04`), `ELEMENTS` (`GF04` and `GV50`), `BTRIM`/`LTRIM`/`RTRIM` (`GF05`), explicit `TRIM` (`GF06`), byte-string trim and length functions (`GF07`), `COLLECT_LIST` (`GF10`), `PERCENTILE_CONT`/`PERCENTILE_DISC` (`GF11`), `CARDINALITY` (`GF12`), `SIZE` (`GF13`),
composite query operators (`GQ02`–`GQ07`), `FILTER` statements (`GQ08`), `LET` statements (`GQ09`), `FOR` statements with `ORDINALITY`/`OFFSET` (`GQ10`, `GQ11`, `GQ23`, `GQ24`), `MATCH ... YIELD` (`GQ19`), `NEXT YIELD` (`GQ20`), braced/parenthesized `OPTIONAL` (`GQ21`), procedure calls, variable scope clauses, `AT` schema clauses, and value/graph/binding-table variable definitions (`GP01`–`GP18`), session and transaction management statements (`GS01`–`GS18`, `GT01`–`GT03`), IEEE 754 floating-point infinity/NaN comparisons (`GA01`), universal comparison (`GA04`), casts (`GA05`), value type predicates `IS [NOT] TYPED` (`GA06`), external object references (`GH01`),
signed and unsigned integer types (`GV01`–`GV16`, `GV18`, `GV19`), `DECIMAL[(p[,s])]`/`DEC[(p[,s])]` (`GV17`), approximate numeric types (`GV20`–`GV26`), explicit-length `STRING`/`VARCHAR`/`CHAR` (`GV30`–`GV32`), byte string types and literals (`GV35`–`GV38`), date, time, datetime, and duration types and literals (`GV39`–`GV41`), record types and constructors (`GV45`–`GV48`), list value types (`GV50`, `GV51`), path/graph/binding-table/dynamic-union/null/nothing value types (`GV55`, `GV60`, `GV61`, `GV66`–`GV68`, `GV71`, `GV72`), explicit `NOT NULL` (`GV90`),
`//` line comments (`GB03`), base-prefixed integer literals (`GL01`–`GL03`), exact literals with a decimal point (`GL04`), suffixed exact and approximate numeric literals (`GL05`–`GL10`), no-escape `@` literals and identifiers (`GL11`),
explicit write `FINISH`, writes, label changes, and `DELETE` with simple/subquery expressions (`GD01`–`GD04`), schema management (`GC01`, `GC02`), conditional graph and
graph-type DDL (`GC03`, `GC05`), graph management (`GC04`), open graph types (`GG01`),
and closed graph clauses, `AS COPY OF`, and extended graph-type DDL (`GG02`–`GG05`, `GG10`–`GG13`, `GG20`–`GG26`).
Parse errors use the flagger's parser diagnostics, not the request completion
bridge. It does not check whether the program's catalog objects exist or
whether the caller can execute the program, and does not access data or bound
parameter values. An empty result only means no currently tracked feature was
found.
This is not yet a complete §24.6 flagger or a conformance checker.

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
| Scoped complete | 35 | `G002`–`G005`, `G010`–`G013`, `G017`–`G020`, `G035`, `G036`, `G038`, `G041`, `G060`, `G061`, `G074`, `G100`, `G111`, `GQ12`, `GQ13`, `GQ15`, `GQ17`, `GC03`, `GC04`, `GC05`, `GD01`, `GE09`, `GF04`, `GG01`–`GG04` | See the individual scopes below. |
| Partial | 0 | — | All 35 tracked feature IDs are scoped complete. |

## ISO GQL feature matrix

The baseline is [ISO/IEC 39075:2024 (GQL)](https://www.iso.org/standard/76120.html)
with [Cor. 1:2026](https://www.evs.ee/en/iso-iec-39075-2024-cor-1-2026).
Cite clauses for mandatory constructs and use the feature IDs
summarized in informative Annex D. GQL §24 Table 10, as corrected, makes
`GD01` a prerequisite for `GD02` (label changes) and `GD04` (`DELETE` with
simple expressions), not the reverse. References for identifiers and clauses include the
[Fabric GQL matrix](https://learn.microsoft.com/en-us/fabric/graph/gql-conformance),
[Ultipa GQL matrix](https://www.ultipa.com/docs/gql/gql-conformance), and
[BigQuery standards comparison](https://docs.cloud.google.com/bigquery/docs/graph-iso-standards).

**Partial** means a restricted implementation, **Scoped complete** is defined
above, and **Unassessed** means the conformance scope has not been checked.
The 35 tracked IDs describe the limited scope of the original matrix. None are verified fully conformant. See the [current execution evidence](#execution-scope).
Outside that baseline, graph-pattern [`KEEP` (`G006`, `G007`)](phase_2d_shortest_en.md#keep-g006-g007),
path multiset alternation and path union (`G030`–`G033`), questioned paths (`G037`), simplified path pattern expressions (`G039`, `G080`–`G082`), adjacent vertex patterns (`G046`), undirected edges in INSERT and edge type declarations (`GH02`),
`//` line comments (`GB03`), base-prefixed integer literals (`GL01`–`GL03`, in counts and general scalar expressions), suffixed exact and approximate numeric literals (`GL05`–`GL10`), no-escape `@` string literals and delimited identifiers (`GL11`),
IEEE 754 floating-point comparisons (`GA01`), universal comparison (`GA04`), value type predicates `IS [NOT] TYPED` (`GA06`), external object references (`GH01`),
signed and unsigned integer, decimal, floating-point, string, byte-string, temporal, duration, record, list, path, graph, binding-table, dynamic-union, null, and nothing types and literals (`GV01`–`GV26`, `GV30`–`GV32`, `GV35`–`GV41`, `GV45`–`GV48`, `GV50`, `GV51`, `GV55`, `GV60`, `GV61`, `GV66`–`GV68`, `GV71`, `GV72`, `GV90`),
element predicates (`G110`: `IS [NOT] DIRECTED`, `G112`: `IS [NOT] SOURCE|DESTINATION OF`, `G113`: `ALL_DIFFERENT`, `G114`: `SAME`, `G115`: `PROPERTY_EXISTS`),
graph reference value expressions and graph/binding-table subqueries (`GE01`–`GE06`), Boolean `XOR` (`GE07`, in predicates and scalar value expressions), reference parameters (`GE08`),
advanced numeric functions (`GF01`: `ABS`, `MOD`, `FLOOR`, `CEIL`/`CEILING`, `SQRT`),
trigonometric functions (`GF02`: `SIN`, `COS`, `TAN`, `COT`, `SINH`, `COSH`, `TANH`, `ASIN`, `ACOS`, `ATAN`, `DEGREES`, `RADIANS`),
logarithmic, exponential, and power functions (`GF03`: `LN`, `LOG`, `LOG10`, `EXP`, `POWER`),
the multi-character trim functions `BTRIM`/`LTRIM`/`RTRIM` (`GF05`), explicit `TRIM([LEADING|TRAILING|BOTH] [trim_char] FROM source)` (`GF06`, including
on framed UTF-8 strings containing U+0000 and `22027` trim-character validation), byte-string trim and length functions (`GF07`: `BTRIM`/`LTRIM`/`RTRIM`/`TRIM`/`BYTE_LENGTH`/`OCTET_LENGTH`),
`COLLECT_LIST` (`GF10`), `PERCENTILE_CONT`/`PERCENTILE_DISC` (`GF11`), `CARDINALITY` (`GF12`), `SIZE` (`GF13`),
composite query operators (`GQ02`: `OTHERWISE`, `GQ03`: `UNION [DISTINCT|ALL]`, `GQ04`: `EXCEPT [DISTINCT]`, `GQ05`: `EXCEPT ALL`, `GQ06`: `INTERSECT [DISTINCT]`, `GQ07`: `INTERSECT ALL`),
`FILTER [WHERE]` statements (`GQ08`), `LET` statements (`GQ09`), `FOR` statements with `ORDINALITY`/`OFFSET` (`GQ10`, `GQ11`, `GQ23`, `GQ24`), `MATCH ... YIELD` (`GQ19`), `NEXT YIELD` (`GQ20`), braced/parenthesized `OPTIONAL` (`GQ21`),
procedure calls, variable scope clauses, `AT` schema clauses, and value/graph/binding-table variable definitions (`GP01`–`GP18`),
session and transaction syntax (`GS01`–`GS18`, `GT01`–`GT03`),
schema management (`GC01`, `GC02`), `AS COPY OF` and extended graph-type DDL (`GG05`, `GG10`–`GG13`, `GG20`–`GG26`), and `DELETE` expressions (`GD03`, `GD04`) are recognized by the flagger. The flagged forms include syntax with [execution limits](#write-safety). `KEEP` supplies
a common mode or selector for paths without their own
prefixes, subject to the same read and write limits as per-path prefixes.

**Implementation-defined choice:** the implicit match mode (§16.4, `ID086`)
is repeatable elements; explicit path modes can still restrict revisits.
If the standard admits more than one interpretation, record the clause,
the chosen behavior and its rationale separately from pggql extensions.

| ISO GQL clause or ID | pggql GQL implementation and gaps |
| --- | --- |
| §14.4, §16.4, §16.7: `MATCH`, graph patterns and path concatenation | **Partial**. Connected and disconnected fixed and quantified paths in reads and staged writes, and fixed/quantified concatenation. [Read-only `OPTIONAL MATCH`](phase_2a_query_en.md#optional-match) works standalone or in fixed, non-selective chains; a miss null-extends new bindings per incoming row. Optional blocks (`GQ21`) remain unsupported in legacy direct SQL entry points. [Query tests](../test/sql/query.sql), [fixed tests](../test/sql/query_fixed_paths.sql), [segmented tests](../test/sql/query_segmented_paths.sql) |
| §16.7, §22.3, `G043`–`G045`: Full and abbreviated edge patterns | **Outside the tracked 35.** `G044`'s basic `->`, `<-`, and `-` are accepted in `MATCH`. The legacy layouts support the left-or-right-directed `<-[e]->` and `<->`. In `MATCH`, `gql.flag` classifies tilde forms as `G043` (full) or `G045` (abbreviated). `GH02` covers undirected edge insertion and edge type declarations. The flagger recognizes those forms even though execution cannot create undirected edges. [Direction scope and Lean comparison](phase_2l_either_direction_en.md) |
| §16.4, §16.13: Graph patterns and `WHERE` | **Partial**. Boolean clause and inline predicates. Fixed, non-selective read clauses, including in chains, accept uncast scalar equality, inequality and ordering, compound comparisons, null and truth tests, and direct Boolean conditions. Broader expression contexts remain open. [Predicate tests](../test/sql/query.sql) |
| `G041`: Non-local element pattern predicates | **Scoped complete** (§16.7). Inline predicates can use other bindings in scope. Under §16.6, selective paths cannot refer to variables declared only by another path or share strict interior variables with another path. A non-selective path can test other paths, and clause `WHERE` filters after selection and the join. Quantified patterns and writes also accept singleton `IS [NOT] NULL`, element equality/inequality, left-hand literals/parameters in comparisons, and static `42000` for incompatible comparison types in `gql.request`. General history-dependent predicates in unbounded `WALK` follow the `G061` finite-control rules. [Fixed tests](../test/sql/query_fixed_paths.sql), [segmented tests](../test/sql/query_segmented_paths.sql), [DDL and request tests](../test/sql/query_graph_ddl.sql), [concurrent rechecks](../test/specs/storage_query_mutations.spec.in) |
| §16.8, `G074`: Label expressions and wildcard | **Scoped complete for `G074`**. `%` tests for a nonempty label set and composes with Boolean operators. It works in node and edge MATCH patterns introduced by `:` or `IS` and in supported labeled predicates. The surrounding label grammar still bounds names and nesting. [Label tests](../test/sql/query_labels.sql) |
| `G111`: Labeled predicate | **Scoped complete**. `variable IS [NOT] LABELED expression` and `variable:expression` filter in clause and inline `WHERE` and return SQL `boolean` for single nodes and edges in reads and writes. Supported sort and grouping keys and `COUNT` arguments accept them. General Boolean result expressions remain outside the frontend. [Label tests](../test/sql/query_labels.sql) |
| `G002`: Different-edges match mode | **Scoped complete**. `MATCH DIFFERENT EDGES` and its aliases enforce edge identity uniqueness across fixed paths and within one quantified path, including with selectors and in supported writes. With a selective path only one path is allowed; otherwise reuse is excluded across the join as well. [Fixed tests](../test/sql/query_fixed_paths.sql), [shortest tests](../test/sql/query_shortest.sql) |
| `G003`: Repeatable-elements match mode | **Scoped complete**. `MATCH REPEATABLE ELEMENTS` and `REPEATABLE ELEMENT [BINDINGS]` explicitly preserve repeatability unless a path mode restricts it. Applies to connected and disconnected fixed paths and supported quantified read and write inputs. [Fixed tests](../test/sql/query_fixed_paths.sql), [quantified tests](../test/sql/query_paths.sql) |
| `G010`–`G013`: `WALK`, `TRAIL`, `SIMPLE`, `ACYCLIC` | **Scoped complete**. All four modes accept optional `PATH`/`PATHS` per path, in `KEEP`, or in parenthesized subpaths. Local and outer constraints both apply, including on quantified terms and separately on each iteration of a repeated body. This covers fixed and terminating quantified reads and supported fixed and bounded writes. [Fixed tests](../test/sql/query_fixed_paths.sql), [segmented tests](../test/sql/query_segmented_paths.sql) |
| `G036`, `G060`: Edge quantification and bounded quantifiers | **Scoped complete**. `{n}`, `{min,max}`, and `{,max}` on supported edge terms and repeated bodies accept decimal, hexadecimal, octal and binary unsigned bounds with digit separators, within the 64-hop budget. Quantified edges expose ordered groups. Reads can compose fixed and quantified paths, with per-path selection before the join and a shared state budget. [Segmented tests](../test/sql/query_segmented_paths.sql) |
| `G035`: Quantified paths | **Scoped complete**. Repeated bodies may nest and mix fixed and quantified edges within the path limits; each iteration must consume at least one hop. Nested groups preserve the order and empty lists of each invocation in reads and staged writes. Iteration predicates, modes and [`GROUP_PATHS`](phase_2c_path_metadata_en.md#order-multiplicity-and-comparison) use actual boundaries, including when an inner term makes zero hops. [Segmented tests](../test/sql/query_segmented_paths.sql) |
| `G038`: Parenthesized path pattern expression | **Scoped complete**. Unquantified parentheses preserve binding scope, can nest, and share a node with adjacent patterns. All co-located names bind that node and all constraints apply. Named subpaths can enclose quantified terms and complete repetitions. A local mode and body `WHERE` qualify before the whole-path selector; parentheses do not introduce a local selector. [Fixed tests](../test/sql/query_fixed_paths.sql), [segmented tests](../test/sql/query_segmented_paths.sql) |
| `G061`: Unbounded quantifiers | **Scoped complete** (§16.11). `*`, `+`, `{,}` and `{m,}` work under an enclosing restrictive mode, `DIFFERENT EDGES`, or a supported selective path (§16.4). `DIFFERENT EDGES` with a selective path cannot include a second path. The [finite-control rules](phase_2d_shortest_en.md#unbounded-walk) limit supported predicates for unrestricted `WALK`; `max_states` applies without an implicit hop cutoff. [Path tests](../test/sql/query_paths.sql), [fixed tests](../test/sql/query_fixed_paths.sql), [shortest tests](../test/sql/query_shortest.sql) |
| `GQ17`: Element-wise group variable operations | **Scoped complete** (§22.7). A horizontal aggregate maps its supported scalar operand over exactly one group (§20.1, §20.9), with repeated references to that group and singleton operands allowed, static `42000` operand type checks in `gql.request`, and horizontal aggregate results participating in compound scalar expressions in `RETURN`, `GROUP BY`, vertical aggregate operands, and input or terminal `ORDER BY`. Direct mapped projections, same-iteration multi-group mapping outside aggregates and per-leaf reduction of ragged lists are pggql extensions. [Segmented tests](../test/sql/query_segmented_paths.sql), [DDL and request tests](../test/sql/query_graph_ddl.sql) |
| `GE09`: Horizontal aggregation | **Scoped complete** for supported group bindings and aggregates. Per-match `COUNT(group)` and `COUNT`, `SUM`, `AVG`, `MIN`, and `MAX` on compatible scalar member expressions. These accept `ALL`/`DISTINCT`, serve directly or within compound scalar expressions as projections, grouping keys, sort keys, write property expressions or clause `WHERE` operands, and feed one type-compatible vertical aggregate. Clause predicates run after selection and joins; input sort keys run before input paging, grouping and result expressions afterward. [Path tests](../test/sql/query_paths.sql), [typed aggregate tests](../test/sql/query_property_types.sql), [ragged aggregate tests](../test/sql/query_segmented_paths.sql) |
| `G004`: Path variables | **Scoped complete**. Whole paths and named subpaths can be compared by ordered identity in clause and inline predicates, including within a repeated iteration and across ranked fixed candidates. Reads and `INSERT` return, group or count these paths, including named creation paths. Fixed multi-target deletes return paths per selected binding; single-target writes require a unique fixed witness to return a path. [Path tests](../test/sql/query_path_metadata.sql), [INSERT tests](../test/sql/query_pattern_insert.sql), [mutation tests](../test/sql/query_mutations.sql) |
| `GF04`: Enhanced path functions | **Scoped complete** for bound paths. `PATH_LENGTH` gives the number of traversed edges. `ELEMENTS`, `NODES` and `EDGES` return the ordered typed member arrays in reads and supported path-valued write results. List grouping and `COUNT([DISTINCT] …)` use the applicable IDs without loading snapshots just for comparison. [Path tests](../test/sql/query_path_metadata.sql), [snapshot tests](../test/specs/storage_query_paths_visibility.spec.in), [INSERT tests](../test/sql/query_pattern_insert.sql), [mutation tests](../test/sql/query_mutations.sql) |
| `G005`: Path search prefix | **Scoped complete**. A fixed or quantified path can specify explicit `ALL`, `ANY [k]`, or a shortest selector, with an optional path mode. Fixed path lists accept different prefixes per path and compose with both match modes. Selector-specific limits are tracked separately. [Selector tests](../test/sql/query_shortest.sql), [fixed tests](../test/sql/query_fixed_paths.sql) |
| `G017`, `G018`: All/any shortest path search | **Scoped complete**. `ALL SHORTEST` keeps all minimum ties and `ANY SHORTEST` keeps one per ordered pair in fixed reads and writes, supported quantified reads, and bounded quantified writes. Eligible single-term unbounded `WALK` also accepts anonymous or unfixed endpoints. Fixed matches select paths before joining, and path-dependent clause `WHERE` does not refill a selection. [Shortest tests](../test/sql/query_shortest.sql), [fixed tests](../test/sql/query_fixed_paths.sql), [segmented tests](../test/sql/query_segmented_paths.sql) |
| `G019`: Counted shortest paths | **Scoped complete**. `SHORTEST k` selects up to `k` paths in increasing length per ordered pair in the same statement forms. In eligible unbounded `WALK`, reverse reachability and depth-keyed BFS distinguish an exhausted search from a cycle that can fill the remaining quota. Counts are nonnegative bigint literals. [Shortest tests](../test/sql/query_shortest.sql), [fixed tests](../test/sql/query_fixed_paths.sql), [INSERT tests](../test/sql/query_pattern_insert.sql) |
| `G020`: Counted shortest groups | **Scoped complete**. `SHORTEST [k] GROUPS` selects every path at the first `k` distinct lengths per ordered pair; the count defaults to one. Eligible single-term unbounded `WALK` uses reverse reachability and depth-keyed BFS for multiple groups. Finite searches needing path history enumerate candidates. [Shortest tests](../test/sql/query_shortest.sql), [INSERT tests](../test/sql/query_pattern_insert.sql) |
| §14.3, §14.9, §14.11, §16.3: Composition, ordering and results | **Partial**. [Fixed, non-selective `MATCH` chains](phase_2a_query_en.md#fixed-match-chains) preserve incoming bindings and row multiplicities across mandatory and optional clauses. Shared NULL bindings do not match material candidates. An intervening `ORDER BY` and page applies to the current working table. [An initial page](phase_2a_query_en.md#ordering-before-the-first-clause) applies to the unit table in reads. Other composition remains unsupported in legacy direct SQL entry points. `ORDER BY` on MATCH expressions, including horizontal aggregates in reads, can follow the last `MATCH` before `RETURN`; terminal ordering uses projections or aliases. Without `DISTINCT`, supported unprojected MATCH expressions, grouping keys, or vertical aggregates can also order results. [Query tests](../test/sql/query.sql), [path tests](../test/sql/query_property_types.sql) |
| `GQ12`, `GQ13`: `OFFSET`/`SKIP` and `LIMIT` | **Scoped complete**. Page qualified matches between supported read clauses or before projection or writes, and independently page results after `RETURN` and `DISTINCT`. Terminal paging cannot suppress writes. Counts accept all four unsigned integer literal bases and named parameters within the bigint range. General clause chaining remains unsupported in legacy direct SQL entry points. [Read tests](../test/sql/query.sql), [mutation tests](../test/sql/query_mutations.sql), [INSERT tests](../test/sql/query_pattern_insert.sql) |
| `GQ15`: Explicit grouping | **Scoped complete**. Reads and writes group by singleton node/edge identity, supported projected or unprojected values, `AS` aliases, or `()` for a global group. Supports `COUNT` and typed scalar `SUM`, `AVG`, `MIN`, and `MAX` over match results or captured mutation images. Bare group variables and read path keys use ordered IDs; mapped values and horizontal aggregate keys use their result values. [Read tests](../test/sql/query.sql), [path tests](../test/sql/query_path_metadata.sql), [mutation tests](../test/sql/query_mutations.sql), [pattern INSERT tests](../test/sql/query_pattern_insert.sql) |
| §24.2 property type requirements | **Partial** (types and references). JSONB storage, declared type checks, and explicit strict casts including binary64 `FLOAT`; automatic schema-typed access is missing in legacy JSONB layouts. [Type tests](../test/sql/query_property_types.sql), [graph DDL tests](../test/sql/query_graph_ddl.sql) |
| `G100`: `ELEMENT_ID` | **Scoped complete**. [Node and edge variables](phase_2a_query_en.md#element-identifiers) yield graph-scoped SQL `text`. Result expressions can map it over groups or pass each member's ID to a horizontal aggregate. `SET` and `INSERT` can store a singleton ID as a JSON string. Paths and arbitrary expressions are not element variable references. Numeric `GRAPH_ID` remains pggql-specific. [Query tests](../test/sql/query.sql), [quantified tests](../test/sql/query_segmented_paths.sql), [mutation tests](../test/sql/query_mutations.sql), [INSERT tests](../test/sql/query_pattern_insert.sql) |
| `GG01`: Graph with an open graph type | **Scoped complete**. `CREATE GRAPH ... ANY [GRAPH]` and `ANY PROPERTY GRAPH`, with optional `TYPED` or `::`, create graphs without element-type restrictions. [DDL tests](../test/sql/query_graph_ddl.sql) |
| `GG03`: Graph type inline specification | **Scoped complete** for supported element type declarations. `CREATE GRAPH` accepts a braced inline type with optional `TYPED`/`::` and `GRAPH`/`PROPERTY GRAPH`; `CREATE GRAPH TYPE` also accepts an inline definition. An empty `{}` is a pggql extension. The element type limits are tracked under `GG02`. [DDL tests](../test/sql/query_graph_ddl.sql), [named type tests](../test/sql/query_graph_types.sql), [LIKE tests](../test/sql/query_graph_like.sql) |
| `GG02`: Graph with a closed graph type | **Scoped complete** for the directed single-label edge model. Inline and named closed types enforce exact node sets of zero to 16 labels, scalar properties and non-overlapping directed endpoint pairs with a shared property shape per edge label. Node and edge label implications and named, aliased and exact-set endpoint references are supported as [documented](phase_2_graph_ddl_en.md). `(=>)` references an unlabeled type; `()` is unrestricted. Extended graph-type declarations (`GG10`–`GG13`, `GG20`–`GG26`) are supported via `gql.request`. [Inline](../test/sql/query_graph_ddl.sql), [named](../test/sql/query_graph_types.sql) and [LIKE](../test/sql/query_graph_like.sql) DDL tests. |
| `GC04`: Graph management; §§12.4–12.7 | **Scoped complete**. Transactional `CREATE`, `CREATE OR REPLACE` and `DROP` are supported for graphs and named types, including `COPY OF` for types. Graphs and root graph types share one name dictionary. Replacement installs an empty graph or a new type definition and does not cascade. Copying graph data (`GG05`) is supported via `gql.request`. [Graph tests](../test/sql/query_graph_ddl.sql), [type tests](../test/sql/query_graph_types.sql), [concurrency](../test/specs/storage_conditional_ddl.spec.in) |
| `GG04`: Graph type like a graph | **Scoped complete** for `CREATE GRAPH ... LIKE` with supported closed type declarations (§12.4). `CREATE GRAPH TYPE ... LIKE` shares the derivation under `GG02`, not `GG04` (§12.6). Both replay a closed graph's declaration or infer a reusable type from a snapshot of an open graph. Inference keeps exact node label sets, every observed directed endpoint pair per edge label and optional scalar properties; an empty source yields `{}`. Active RLS, ambiguous metadata and unrepresentable data are rejected. No data is copied. [Derivation rules](phase_2_graph_ddl_en.md#deriving-a-type-from-a-graph), [LIKE tests](../test/sql/query_graph_like.sql), [snapshot and concurrent drop tests](../test/specs/storage_graph_like.spec.in). |
| `GC03`, `GC05`: Graph type and graph `IF [NOT] EXISTS` | **Scoped complete**. `IF NOT EXISTS` on supported graph/type creation and `IF EXISTS` on graph/type drop, with optional `PROPERTY`. An unrelated SQL schema does not satisfy graph existence. Direct SQL storage collisions, ACLs and dependencies still produce errors. [Graph tests](../test/sql/query_graph_ddl.sql), [type tests](../test/sql/query_graph_types.sql), [concurrency tests](../test/specs/storage_conditional_ddl.spec.in). |
| `GD01`: Updatable graphs; §13, §16.5 | **Scoped complete**. Supported `INSERT`, `SET`, `REMOVE`, `DELETE` can end in `RETURN` or explicit or implicit `FINISH` (§13.1). In `gql.request`, `FINISH` (or omitted `RETURN`) produces columnless `Result: omitted` (`00001`), `RETURN` produces `00000`/`02000`, and a read-only SQL transaction reports `25G03`; direct SQL `gql.execute` continues to expose a count. General statement composition and direct mutations on `native-typed-v3` open graphs remain outside the legacy direct SQL subset. Edge label replacement and JSON object parameters for replacing all properties are pggql extensions. [Pattern insert tests](../test/sql/query_pattern_insert.sql), [mutation tests](../test/sql/query_mutations.sql), [DDL and request tests](../test/sql/query_graph_ddl.sql), [concurrent rechecks](../test/specs/storage_query_mutations.spec.in) |

This table starts with implemented and planned features; it is not an
inventory of every ID. Update both languages together, record the relevant
normative requirements, syntax and semantic limits, and tests for success
and rejection.
Similar syntax, another product's support, or a SQL workaround are not
evidence of conformance.

The four IDs `G041`, `G061`, `GQ17`, and `GD01` were checked against the locally supplied first edition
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
