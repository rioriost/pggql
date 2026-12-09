# Phase 2c: Named Paths, Values and Ordered ID Metadata

**Status:** An experimental extension to [Phase 2a](phase_2a_query_en.md) and
[Phase 2b](phase_2b_paths_en.md), not an ISO GQL conformance claim.
The five-argument `gql.query` API and native storage are unchanged.

## Syntax and SQL types

A path may be named before the node pattern, after an explicit mode if present:

```text
MATCH p = (n)
MATCH p = (a)-[e:LABEL]->(b)
MATCH p = (a)<-[e:LABEL]-(b)
MATCH TRAIL p = (a)-[:LABEL]->{0,3}(b)
MATCH p = (a)-[:LABEL]->{0,2}(b) (tail = (b)-[:LABEL]->{1,2}(c))
RETURN PATH_LENGTH(p), NODES(tail), EDGES(tail)
```

The mode/quantifier rules still apply. Naming a path does not introduce
an implicit mode and is independent of [group bindings](phase_2b_paths_en.md#group-variables).
In a fixed or quantified `MATCH`, a name inside path parentheses binds
only the enclosed range in traversal order, using the actual hop offsets.
A subpath can contain just one node, other named subpaths, or a full repetition. Outside
repeated bodies it participates in predicates, sorting and results like a whole-path name, subject to
the same selection and write restrictions. It has no separate selection quota.
Quantified matches with named subpaths use segmented enumeration, including
its boundary-state accounting. In the predicates of a
[repeated body](phase_2b_paths_en.md#bounded-subpath-repetition), path comparisons
and `PATH_LENGTH`, `NODE_IDS`, and `EDGE_IDS` on local subpaths see the current iteration.
Outside the body these names do not identify a single path (`42703`); use
`GROUP_PATHS` in results. Naming subpaths in `INSERT` creation patterns
remains unsupported.
Path names use the same case-sensitive ASCII identifier rules as other variables
and cannot collide with any other path, node or edge variable (`42712`),
including intermediate bindings in a [Phase 2j fixed path](phase_2j_fixed_paths_en.md).
Projection aliases do not declare pattern variables.

These expressions require a bound path variable.
`PATH_LENGTH`, `NODE_IDS`, and `EDGE_IDS` are available in GQL `WHERE`,
[fixed inline predicates](phase_2m_boolean_where_en.md#non-local-inline-predicates-g041),
and `RETURN`;
`NODE_IDS` and `EDGE_IDS` are pggql extensions.

| Expression | Exact SQL result type | Meaning |
| --- | --- | --- |
| `PATH_LENGTH(p)` | `integer` | Actual traversed edge count, not the maximum bound |
| `NODE_IDS(p)` | `gql.graphid[]` | Start node followed by each visited node, in traversal order |
| `EDGE_IDS(p)` | `gql.graphid[]` | Traversed edge IDs in traversal order |
| `p` | `gql.path_value` | `RETURN` projection: composite with `nodes gql.node_value[]` and `edges gql.edge_value[]` |
| `ELEMENTS(p)` | `gql.path_element[]` | `RETURN` projection: interleaved element snapshots, with one of `node gql.node_value` and `edge gql.edge_value` set in each entry |
| `NODES(p)` | `gql.node_value[]` | `RETURN` projection: node snapshots in traversal order |
| `EDGES(p)` | `gql.edge_value[]` | `RETURN` projection: edge snapshots in traversal order |
| `GROUP_PATHS(leg)` | `gql.path_value[]`, or `jsonb[]` for nested repetitions | `RETURN` projection: ordered snapshots of the named repeated subpath, grouped by enclosing iteration when nested |

These are not separately installed SQL functions. Function names are
case-insensitive. Node/edge expressions cannot consume a path variable, and path
metadata expressions cannot consume node/edge variables (`42804`); undefined
variables remain `42703`.
Domains and alternate SQL result types, including `bigint[]` and `bigint`,
are not implicitly converted.

After the Phase 2a `query_example` setup:

```sql
SELECT *
FROM gql.query(
    'query_example',
    'MATCH TRAIL p = (a)-[:KNOWS]->{0,3}(b)
     WHERE GRAPH_ID(a) = $"start" AND PATH_LENGTH(p) <> 0
     RETURN PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p)',
    '{"start":1}'
) AS q(hops integer, node_ids gql.graphid[], edge_ids gql.graphid[]);

SELECT *
FROM gql.query(
    'query_example',
    'MATCH p = (a)-[:KNOWS]->(b) RETURN NODES(p), EDGES(p)'
) AS q(nodes gql.node_value[], edges gql.edge_value[]);
```

## Order, multiplicity and comparison

For length `k`, node IDs contain `k+1` elements and edge IDs contain `k`.
Nonempty arrays are one-dimensional with lower bound 1 and no null elements.
A zero-hop/node-only path has one node ID, an empty non-null edge array and
length 0. A fixed self-loop contains the node ID twice. For an incoming match,
the left pattern node is still first: matching an edge `1 -> 2` as
`(b)<-[e]-(a)` produces nodes `[2,1]` and the same edge ID, not sorted IDs.

WALK preserves repeated edge/node IDs; TRAIL permits repeated nodes but not
repeated edges; ACYCLIC permits neither. Parallel edges yield equal node sequences
but different edge sequences. DISTINCT compares projected SQL values:
`DISTINCT NODE_IDS(p)` may merge paths that `DISTINCT EDGE_IDS(p)` keeps separate.
Result-row order remains unspecified, independently of array element order.

In clause and inline predicates, `p = q` and `p <> q` compare two bound
paths in the same graph by their ordered node and edge IDs, not by property
values. Reversing the traversal or choosing a different parallel edge can
change the result. `p IS [NOT] NULL` also works; completed `MATCH` paths are
non-null. Path comparisons do not accept literals, parameters or ID arrays.
Inline predicates follow the usual binding and selection order.

Typed paths and lists preserve the same order and repeated members. Edge
values retain their stored direction. `ELEMENTS(p)` has `2k+1` entries;
`NODES(p)` has `k+1` and `EDGES(p)` has `k`, including an empty non-null
edge list at zero hops. Grouping and `COUNT([DISTINCT] …)` can use `p` or
any of the three list projections without reading snapshots just for the
key or aggregate operand. `p` and `ELEMENTS(p)` use the full ordered path
identity; `NODES(p)` and `EDGES(p)` use only their own ordered IDs. Projected
expressions can also be grouped by their `RETURN` aliases.
Typed paths are snapshots, not handles that can be reused as `MATCH` operands.
The typed snapshot expressions are not inputs to predicates, input ordering
or aggregates other than `COUNT`; use path comparisons or ID metadata in
predicates. Reads and
[`INSERT` results](phase_2f_insert_en.md#visibility-privileges-and-atomicity)
support them; this includes both MATCH and named creation paths in `INSERT`.
[SET, REMOVE and DELETE](phase_2e_mutations_en.md) also support them for a
fixed single node or a fixed directed one-hop match targeting its edge.
Those paths contain the target's pre-write row, even when a separate
singleton projection returns the updated row. Path constructors remain
unsupported. Quantified [group variables](phase_2b_paths_en.md#group-variables)
still return ID arrays.

`GROUP_PATHS` is a pggql extension for read and staged `INSERT` results.
Zero repetitions yield an empty array, while a node-only slice gives each
iteration a path with one node and no edges. The ordered node and edge IDs of
each member determine path group identity in match reduction, even if the group
is not returned. Equal groups at different offsets do not distinguish matches.
`GROUP BY GROUP_PATHS(leg)` and `COUNT([DISTINCT] GROUP_PATHS(leg))` use that
identity without loading element snapshots. The same group can be a projected
grouping key or use its `RETURN` alias. `SET`/`REMOVE`/`DELETE`, predicates, and
input `ORDER BY` do not consume path groups.

Equality/inequality filters can use the metadata:

| Left expression | Named parameter/literal contract |
| --- | --- |
| `PATH_LENGTH(p)` | Integral JSON number within signed 32-bit range; `1.0` and negatives are valid, fractions are rejected without rounding |
| `NODE_IDS(p)` / `EDGE_IDS(p)` | A JSON array parameter of at most 65 non-null positive integral 64-bit graph IDs; order matters; empty arrays are allowed |

Array literals are not added to the GQL grammar; use a named JSONB parameter,
for example `WHERE EDGE_IDS(p) = $ids` with `{"ids":[4,8]}`.
The common parameter ceiling is 65 for either array, even when an unbounded
read returns a longer path. The limit applies to parameters, not result arrays.
Whole-value JSON null/NULL becomes SQL NULL, so `=` and `<>` do not select it.
Wrong scalar/element types use `42804`, fractional/nonpositive IDs use `22023`,
integer overflow uses `22003`, and arrays above 65 elements use `54000`.
Missing referenced parameters report `42000` before execution.

The arrays are scoped to the graph argument: they do not carry a graph tag,
properties, stored edge orientations or a live/durable path handle.
Keep the graph identity when retaining or comparing these IDs across calls.
Graph values, schema-typed properties, weighted search, graph-specific
CBO/Custom Scan and SQL/PGQ remain outside this slice.
[Phase 2d](phase_2d_shortest_en.md) adds ALL/ANY SHORTEST selectors;
their minimum/tie selection precedes clause WHERE, including metadata filters.
[Phase 2e](phase_2e_mutations_en.md) exposes fixed-pattern SET/REMOVE/DELETE
through a separate write API, without changing this read contract.

## Execution and resource contract

Analysis resolves the named path and exact SQL types in the IR. Fixed/node-only
patterns synthesize their length/arrays directly. Recursive paths append the next
node and edge in traversal order. Arrays are carried only when expressions
(including identity grouping or counting) or the mode require them.
TRAIL/ACYCLIC reuse these same arrays for visited checks
instead of keeping duplicate visited collections. PATH_LENGTH alone does not
force collection of IDs beyond what the mode requires.

Only authoritative RLS-visible seeds/edges/intermediate nodes contribute IDs.
The caller-statement snapshot, ACL/FORCE/BYPASSRLS, read-only execution and per-call
planning contracts are unchanged. Typed projections carry ordered IDs through
path selection and input pagination, then read the member images from the
authoritative tables under the same snapshot and invoker ACLs and RLS.
If any requested member cannot be projected, the query raises `42501` rather
than returning a truncated path or list. Clause `WHERE` applies to complete
matches, not prefixes: `PATH_LENGTH(p) = 2` cannot prune the seed or first hop.
The independent `max_states` counter still includes prefixes rejected by these
filters or later collapsed by DISTINCT. `max_rows` still counts final rows.

ID metadata adds depth-proportional datum and worktable/sort costs. It does not
make the state ceiling a byte/I/O/time ceiling. Recursive worktables, tuplesort
and result tuplestores retain PostgreSQL `work_mem` spill, temporary-file,
allocation and cancellation behavior; the budgets are not one combined memory
limit. The existing query/parameter/column/filter/hop ceilings still apply.

`query_path_metadata` covers node/fixed/quantified bindings, both directions,
zero hops, repeated endpoints, typed paths and interleaving under RLS,
identity grouping and counts, explicit edge sequences for all modes, array
DISTINCT, strict result/parameter typing, exact 65-element/64-hop limits,
prefix accounting, real spill and same-backend reuse after errors.
Tenant tests assert exact visible node/edge arrays in both directions and after
role changes. `storage_query_paths_visibility` checks the arrays, length and
typed members against READ COMMITTED and old snapshots across edge replacement
and native VACUUM.
These are feature-specific correctness cases, not ISO or production-scale certification.
