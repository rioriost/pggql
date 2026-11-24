# Phase 2a: Experimental GQL Read Frontend

**Status:** The first Phase 2 slice, not completion of the GQL engine or a claim
of ISO GQL conformance. The feature matrix below defines the executable subset.
This slice uses the [Phase 1 storage baseline](phase_1_storage_en.md).
This page describes the baseline; [Phase 2b](phase_2b_paths_en.md) extends it
with bounded quantified endpoint matching and the optional `max_states` argument.
[Phase 2c](phase_2c_path_metadata_en.md) adds named paths and typed length/ID metadata.
[Phase 2d](phase_2d_shortest_en.md) adds bounded, pairwise ALL/ANY SHORTEST selection.
[Phase 2e](phase_2e_mutations_en.md) adds SET/REMOVE/DELETE through a separate
VOLATILE `gql.execute`; this read API remains STABLE and read-only.
[Phase 2g](phase_2g_property_types_en.md) adds explicit scalar property casts
and numeric range predicates on node-only matches.
[Phase 2h](phase_2h_node_labels_en.md) adds native node labels and label matching.
[Phase 2j](phase_2j_fixed_paths_en.md) adds directed fixed paths of up to eight edges.
[Phase 2k](phase_2k_connected_patterns_en.md) combines up to four fixed
patterns within the same eight-edge total.
[Phase 2l](phase_2l_either_direction_en.md) adds `-[e]-` to fixed reads.
[Phase 2m](phase_2m_boolean_where_en.md) adds Boolean predicates and null tests.
[Phase 2n](phase_2n_chunk_expand_en.md) adds an opt-in chunk expansion route
for eligible quantified reads.

## SQL API

```sql
gql.query(
    graph text,
    query text,
    parameters jsonb DEFAULT '{}',
    max_rows integer DEFAULT 100000,
    max_states integer DEFAULT 100000
) RETURNS SETOF record
```

All arguments are non-null. Supply an explicit SQL column-definition list;
its count and exact types must match the projections. SQL column names may
differ from GQL `AS` aliases. The function is STABLE, PARALLEL UNSAFE and
SECURITY INVOKER. It uses the outer statement snapshot, including when another
function modifies the graph within that statement.

```sql
CREATE EXTENSION pg_gql;
SELECT gql.create_graph('query_example');
SELECT gql.create_node('query_example', '{"name":"Ada"}');
SELECT gql.create_node('query_example', '{"name":"Grace"}');
SELECT gql.create_edge('query_example', '1', '2', 'KNOWS');

SELECT *
FROM gql.query(
    'query_example',
    'MATCH (a)-[e:KNOWS]->(b)
     WHERE GRAPH_ID(a) = $start
     RETURN GRAPH_ID(e) AS edge_id, b.name AS name',
    '{"start":1}'
) AS q(edge_id gql.graphid, name jsonb);
```

`GRAPH_ID` and `LABEL` are **project-specific bridge functions in this subset**,
not ISO conformance assertions. `GRAPH_ID(variable)` returns the graph-scoped
`gql.graphid`; equal IDs in different graphs still identify different entities.
`LABEL(edge)` returns the stored text label. `variable.key` always accesses a
JSONB property, including keys named `id` or `label`; it is not an intrinsic
entity field. Uncast property projections return JSONB, not schema-typed GQL values.

## Element identifiers

`ELEMENT_ID(variable)` (`G100`) returns a graph-scoped SQL `text` identifier
for one bound node or edge. The argument is an element variable reference,
not a property or an arbitrary expression. Treat the identifier as opaque
and do not compare it across graphs. For example, pass a previously returned
identifier as the string parameter in `WHERE ELEMENT_ID(n) = $id`.
The separate numeric `GRAPH_ID` API is unchanged.

- Use it in `RETURN`, inline predicates and clause `WHERE`. The existing
  predicate rules allow `=`, `<>` and null tests with element IDs. Equality
  and inequality accept string literals, JSON string parameters or other
  text expressions; ordered predicate operators are not supported for text.
- Use it as a `GROUP BY` or `ORDER BY` key and as an input to vertical
  `COUNT`, `MIN` or `MAX`, including `DISTINCT`. It is not numeric input
  for `SUM` or `AVG`. GQL comparisons and ordering of the identifier text
  use the bytewise `C` collation, not numeric `GRAPH_ID` order.
- In quantified patterns, singleton endpoints and fixed terms are valid
  arguments. A quantified edge or repeated-body variable denotes a single
  element inside its hop or iteration predicate, but outside it is a group
  variable. In results, `ELEMENT_ID` maps over a group and can be used as
  horizontal aggregate input. It does not accept a path.

The same scalar value is available for [SET and mutation results](phase_2e_mutations_en.md#properties-and-returned-images)
and [INSERT property values and results](phase_2f_insert_en.md#syntax)
under their existing binding limits.

## Singleton element values

`RETURN n` or `RETURN e` projects a bound singleton node or edge,
respectively. This works in fixed and quantified reads, including
singleton endpoints and fixed edge terms in a quantified pattern. Declare
the exact SQL composite type in the result column list:

```sql
SELECT (q.edge).id, (q.edge).source, (q.edge).properties, (q.target).labels
FROM gql.query('social', 'MATCH (a)-[e:KNOWS]->(b) RETURN e, b')
     AS q(edge gql.edge_value, target gql.node_value);
```

| SQL type | Fields in order |
| --- | --- |
| `gql.node_value` | `id gql.graphid`, `graph text`, `labels text[]`, `properties jsonb` |
| `gql.edge_value` | `id gql.graphid`, `graph text`, `source gql.graphid`, `target gql.graphid`, `label text`, `properties jsonb` |

`graph` is the matched graph's schema name at query time; IDs are scoped to
that graph. Edge endpoints are IDs in the **stored** direction, regardless of
how the pattern traversed the edge. Properties contain the whole JSONB object,
including any explicit JSON nulls. Values are snapshots of invoker-visible
matches, not live references; they contain no internal storage columns and
do not bypass graph permissions or RLS, including visibility of edge endpoints.

Grouping by the variable or a `RETURN` alias for it uses element identity,
as does implicit grouping of an element projection. `COUNT(n)` and
`COUNT(DISTINCT n)` still count by ID. `RETURN DISTINCT` deduplicates output
rows as usual; terminal `ORDER BY` can use a projected element or its alias,
which sorts by numeric ID within the graph. Use `GRAPH_ID(n)` to order by
identity without projecting the element. This slice does not support element
values as `MATCH` operands or general element expressions. `gql.execute`
also supports singleton projections in [`INSERT`](phase_2f_insert_en.md#visibility-privileges-and-atomicity)
and [`SET`/`REMOVE`/`DELETE`](phase_2e_mutations_en.md) under their existing
binding limits. [`INSERT`](phase_2f_insert_en.md#visibility-privileges-and-atomicity)
also supports typed MATCH and creation paths, and `GROUP_ELEMENTS` for MATCH groups.
A bare group variable still projects ordered `gql.graphid[]`.

## Supported-feature matrix

This table describes the Phase 2a baseline. See the
[current feature and test matrix](phase_2_features_en.md) for later additions.

| Feature | Implemented behavior |
| --- | --- |
| Node match | One named or anonymous node: `MATCH (n)` or `MATCH ()` |
| Fixed path | Exactly one bracketed directed edge: `(a)-[e]->(b)` or `(a)<-[e]-(b)` |
| Pattern labels | [Label expressions](phase_2h_node_labels_en.md) on nodes and edges, e.g. `[e:KNOWS]` or `[:KNOWS\|FOLLOWS]` |
| Reused node variable | `(n)-[e]->(n)` requires a self-loop |
| Filtering | `WHERE expression = value` or `<>`, joined only by `AND` |
| Expressions | `variable.key`, `GRAPH_ID(variable)`, `LABEL(edge)` |
| Values | Single-quoted strings, JSON-format numbers with optional minus, TRUE/FALSE/NULL, `$name` |
| Projection | `RETURN [DISTINCT] expression [AS alias]`, comma-separated |
| Duplicates | Multiset results; parallel edges remain distinct matches unless projected rows are DISTINCT |
| Ordering | Unspecified in the baseline; see [result pagination](#result-pagination) |
| Missing/null property | Missing keys and explicit JSON null both project as SQL NULL |
| Comparisons with null | SQL unknown; neither `=` nor `<>` selects such rows |

Keywords and bridge-function names are case-insensitive. Bare identifiers
and parameter names are case-sensitive ASCII names of at most 63 bytes.
Only node and edge labels and property keys can also be backtick-delimited,
for example `` MATCH (n:`Cost center`) RETURN n.`employee count` ``. The
decoded name is case-sensitive, nonempty, and at most 63 bytes in the
database encoding. Double an embedded backtick; use `\\`, `\n` and `\r` for
a backslash, newline and carriage return. The same spelling works in `INSERT`
labels and property maps and in `SET` and `REMOVE` property expressions.

Single-quoted string literals may contain database-encoded text; double a
single quote to escape it. In string literals, backslashes are literal. A
single terminal semicolon is allowed.

Outside this baseline: quantified paths (Phase 2b), named path metadata (Phase 2c),
node labels (Phase 2h), fixed multi-hop paths (Phase 2j), multiple fixed patterns
(Phase 2k), either-direction fixed terms (Phase 2l), and Boolean WHERE (Phase 2m).
Unsupported: undirected edge storage and abbreviated paths,
schema-typed GQL properties,
arithmetic, comments, other delimited identifier forms and SQL/PGQ.
Unsupported/malformed input raises an error;
unparsed text is never passed through as SQL.

## Grouping and aggregation

Fixed and quantified `gql.query` reads accept `GROUP BY` after the
`RETURN` list and before ordering and pagination. Keys can be singleton node
or edge variables, supported value expressions over MATCH bindings (projected
or not), or `RETURN` `AS` aliases. Every projection other than a vertical
aggregate must be covered. A bare node or edge key groups by `GRAPH_ID` and
covers scalar projections of that element, such as a property or label. An
`AS` alias takes precedence over a binding of the same name; an alias of an
element projection is also an identity key. Group variables use their ordered
ID arrays. A named path `p` or `ELEMENTS(p)` groups by its ordered node and edge
IDs, whether or not that expression is projected. `NODES(p)` and `EDGES(p)`
use only the ordered IDs of the selected member kind. These expressions
can also be grouped by their `RETURN` aliases.
Up to 64 keys are allowed, independently of the `RETURN` column limit.
Unprojected keys partition the matches but do not add output columns.
Without an explicit `GROUP BY`, a vertical aggregate in `RETURN` or the terminal
`ORDER BY` groups by the nonaggregate projections and projected horizontal aggregates.
`GROUP BY ()`, or vertical aggregation with no other grouping keys, yields one global
group even on empty input. With nonempty keys, empty input yields no groups.

```gql
MATCH (a)-[e:KNOWS]->(b)
RETURN GRAPH_ID(b) AS target, COUNT(*) AS visits, SUM(CAST(e.weight AS INTEGER)) AS weight
GROUP BY b, a.region ORDER BY visits DESC, target
```

`COUNT(*)` counts matched rows; `COUNT([ALL | DISTINCT] expression)` counts
nonnull values. A bare singleton node or edge is counted by identity.
`COUNT(p)` and `COUNT(ELEMENTS(p))` count matched paths; `DISTINCT` counts
unique ordered path identities. `COUNT(DISTINCT NODES(p))` and
`COUNT(DISTINCT EDGES(p))` deduplicate the corresponding member lists.
A grouping key or count operand alone does
not construct node or edge snapshots. Counts return SQL `bigint`.
`SUM`, `AVG`, `MIN`, and `MAX` take a scalar
expression with optional `ALL` or `DISTINCT`. They ignore nulls and return
null when no nonnull input remains. JSONB properties require a strict
`CAST` to a supported input type.

| Function | SQL input types | SQL result type |
| --- | --- | --- |
| `SUM` | `integer`, `bigint`, `numeric` | `bigint` for `integer` input; otherwise `numeric` |
| `AVG` | `integer`, `bigint`, `numeric` | `numeric` |
| `MIN`, `MAX` | `integer`, `bigint`, `numeric`, `text` | Same as input |

Scalar grouping follows PostgreSQL value semantics, including one group for null keys.
Strict casts of aggregation inputs and grouping keys apply only to qualified
matches. Grouping precedes final `DISTINCT` and pagination. Quantified reads
still charge `max_states` for traversal; qualified grouping input can spill
under `work_mem`. `max_rows` applies to the final results, not the rows
being aggregated.

Aggregates over a [group or member expression](phase_2b_paths_en.md#group-variables)
are horizontal: they operate within each match and do not imply grouping.
`COUNT` accepts the group itself. Scalar expressions must yield an input
type supported by the aggregate, using `CAST` for a bare JSON property
passed to `SUM`, `AVG`, `MIN`, or `MAX`. A horizontal result can be a
`GROUP BY` key or the input to one vertical aggregate, for example
`SUM(COUNT(e))` or `AVG(SUM(CAST(e.weight AS DECIMAL)))`. Each layer has
its own `ALL`/`DISTINCT` and null handling: a zero-hop match contributes
0 for `COUNT(e)` but null for `SUM(CAST(e.weight AS DECIMAL))`. Two
vertical aggregates cannot nest. Path selection and clause `WHERE`
precede horizontal evaluation. Input sort keys run before input paging;
horizontal expressions used for grouping or for the result run after it.
[`gql.execute`](phase_2e_mutations_en.md#grouping-mutation-results) also
supports horizontal results over the original match in staged writes.

## Result pagination

In `gql.query`, `[ORDER BY key [, ...]] [OFFSET count] [LIMIT count]` can appear
after `MATCH` and its optional `WHERE`, after `RETURN` and any `GROUP BY`, or
in both positions independently:

- **Before `RETURN`**: page the qualified matches after path selection and
  clause `WHERE`, but before projection, grouping, and `DISTINCT`. Sort keys
  are supported value expressions over MATCH bindings, including horizontal
  aggregates. `RETURN` aliases and vertical aggregates are not in scope.
- **After `RETURN`**: page the final results. Sort keys can be projected
  expressions or their GQL `AS` aliases, not SQL output column names.
  Without `RETURN DISTINCT`, ungrouped reads can also sort by expressions
  over MATCH bindings, including horizontal aggregates. Grouped reads can sort
  by unprojected grouping keys or vertical aggregates. A vertical aggregate
  used only for sorting can still establish implicit grouping; a horizontal
  aggregate sorts individual matches without grouping them.

Sort keys do not add output columns. Each key accepts `ASC`/`ASCENDING` or
`DESC`/`DESCENDING` and `NULLS FIRST` or `NULLS LAST`. Ascending defaults to nulls
last, descending to nulls first. `SKIP` is a synonym for `OFFSET`. Counts are
unsigned decimal, hexadecimal (`0x`), octal (`0o`), or binary (`0b`) integer
literals, with optional digit separators (`_`), or named parameters containing
nonnegative integral JSON numbers. The maximum is `9223372036854775807`.
An input `LIMIT 0` passes no matches to `RETURN`; a global `COUNT(*)` still returns zero.

```gql
MATCH (n) ORDER BY n.age DESC NULLS LAST, GRAPH_ID(n) LIMIT $size
RETURN GRAPH_ID(n) AS id ORDER BY id
```

To rank targets by frequency but return only their IDs:

```gql
MATCH ()-[:KNOWS]->(b)
RETURN GRAPH_ID(b) AS id ORDER BY COUNT(*) DESC, id LIMIT $size
```

Without a terminal `ORDER BY`, an ungrouped `RETURN` without `DISTINCT` preserves
input ordering for paging. Without an effective order, or among tied rows, page
membership is unspecified. Use an outer SQL `ORDER BY` to guarantee SQL output order.
`max_rows` applies to the final results; neither page bypasses `max_states`.
Strict casts in `RETURN` and terminal keys use only the matches passed to `RETURN`;
on quantified reads, a terminal page does not suppress those casts.

[`gql.execute`](phase_2e_mutations_en.md#pagination) accepts the same paging
syntax after `MATCH` and its optional `WHERE`, before the write clause, and
after `RETURN`. A terminal page does not change what is written. Writes
require terminal sort keys to be projected expressions or their `AS` aliases.

## Parameters and types

Parameters are an object with named keys, not positional SQL arguments.
Missing referenced keys are errors; unused keys are permitted. JSON null
becomes SQL NULL. Parameter values are bound, never interpolated.

| Left expression | Comparison value |
| --- | --- |
| `GRAPH_ID(...)` | A positive, integral JSON number through 9223372036854775807; `1.0` is accepted, fractional/overflow/string values are rejected |
| `LABEL(...)` | A JSON string, compared using PostgreSQL text semantics |
| `variable.key` | A JSONB value, compared using PostgreSQL JSONB equality rather than full GQL type/comparability rules |

Objects/arrays can be supplied as property parameters. There is no implicit
conversion between JSON numbers, strings and booleans. Null is allowed for
all comparison types. Baseline result columns must use `gql.graphid`, `text` or `jsonb`
as appropriate; Phase 2c adds `integer` and `gql.graphid[]` for path metadata.
Domains and alternate SQL types are not implicitly converted.

## Compilation, authorization and snapshots

`src/query/parse.c` is an independent bounded scanner/parser.
`query.h` defines a small pattern/filter/projection IR; `plan.c` resolves
variables and types, then lowers the resolved IR into qualified, parameterized
SQL. `execute.c` validates the graph and result descriptor, then runs the plan
through SPI as the caller. No supplied SQL fragments or arbitrary functions
are accepted.

Node/edge scans and one-hop expansion currently use ordinary SQL joins and the
PostgreSQL cost-based planner, including existing identity/directional/property
indexes where applicable. This is **not yet** a dedicated graph optimizer,
Custom Scan, or compressed-adjacency execution operator. The outer SQL planner
sees an opaque materialized function; outer filters and LIMIT do not push down.
Put selective predicates in the GQL WHERE clause.

Existing graph ACL/format/layout checks apply, including schema USAGE and
table SELECT on `_graph`, `nodes` and `edges`, even for a node-only match.
Every edge match joins its visible endpoints, including anonymous endpoints;
node and edge RLS therefore both apply. Fixed matches do not read private
adjacency. FORCE/BYPASSRLS and `row_security=off` retain PostgreSQL semantics.
Compilation/planning occurs per call: there is no cross-role or stale
ACL/policy/schema plan cache. RLS's performance tradeoff remains explicit.

## Resource and error contract

| Bound | Behavior |
| --- | --- |
| Query | At most 65536 bytes before detoasting |
| Parameter map | At most 1048576 bytes of uncompressed JSONB payload, excluding the varlena header |
| Projection/filter counts | At most 64 columns and 32 comparisons |
| Output | `max_rows` must be 1..1000000; an extra row after GQL pagination raises `54000`, never silently truncates |
| Materialization | SPI fetches at most 128 rows per batch; the result tuplestore spills under `work_mem` |

The whole result is materialized before SQL consumes it. Batches bound row
counts, not datum bytes, physical I/O or latency; PostgreSQL datum/allocation,
temporary-file, memory and `statement_timeout` limits still apply. Outer SQL
LIMIT does not bypass the row bound. Blocking locks and execution are
cancellable, and normal PostgreSQL error/subtransaction cleanup applies.

Syntax errors use `42601`, unsupported constructs generally `0A000`, undefined
variables `42703`, conflicting node/edge variables `42712`, type/shape mismatch
`42804`, missing/invalid parameters `22023`, numeric overflow `22003`, null
arguments `22004` and explicit resource ceilings `54000`. Native PostgreSQL
ACL/RLS, cancellation and temporary-file errors propagate unchanged.

Acceptance covers directions, duplicate edges/self-loops, parameters, nulls,
result typing, injection rejection, exact query/count/row boundaries, cursor
batches, actual spill and cleanup after resource errors, invoker ACL/RLS,
outer-statement visibility, READ COMMITTED and old snapshots across VACUUM.
TAP adds lock cancellation/reuse and toasted-property reads at logical WAL
level. This is feature-specific acceptance, not ISO certification, production
scale validation, or completion of Phase 2.
