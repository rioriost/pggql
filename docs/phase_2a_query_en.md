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
[Phase 2j](phase_2j_fixed_paths_en.md) adds directed fixed paths.
[Phase 2k](phase_2k_connected_patterns_en.md) combines non-selective fixed patterns,
with direct SQL totals of 128 patterns and 128 written edge terms.
[Phase 2l](phase_2l_either_direction_en.md) adds `-[e]-` to fixed reads.
[Phase 2m](phase_2m_boolean_where_en.md) adds Boolean predicates and null tests.
[Phase 2n](phase_2n_chunk_expand_en.md) adds an opt-in chunk expansion route
for eligible quantified reads.

## SQL API

```sql
gql.query(
    p_graph text,
    p_query text,
    p_parameters jsonb DEFAULT '{}',
    p_max_rows integer DEFAULT 100000,
    p_max_states integer DEFAULT 100000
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
     WHERE GRAPH_ID(a) = $"start"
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

## Standalone RETURN

`gql.query` accepts `RETURN` without `MATCH` (§4.3.6, §14.3, §14.11).
It projects the initial single row with no bindings, independent of graph
size. Pass SQL `NULL` as the first argument of `gql.query` to leave the working
graph unset. An ambient graph pattern then fails with `42000`, including
inside `EXISTS`; a nested `RETURN` without a pattern still works. A non-NULL
graph argument is always validated, and writes still require one. Nothing
can refer to an unbound `MATCH` variable, and a `MATCH` with no qualifying
candidates remains different from omitting `MATCH`.

```sql
SELECT *
FROM gql.query(NULL, 'RETURN CAST($n AS INTEGER) AS answer, COUNT(*) AS rows GROUP BY answer',
               '{"n":42}') AS q(answer integer, rows bigint);
```

In this form, uncast literals and parameters project as `jsonb` (GQL `NULL`
becomes SQL NULL); casts and supported scalar operators use their exact SQL
types. `RETURN ALL` is the explicit default; `DISTINCT` deduplicates results.
Terminal `ORDER BY` cannot introduce aggregation on its own
(Cor. 1:2026, §14.10). The older `MATCH` result syntax still allows a sort
aggregate to establish grouping as a pggql extension. Read `FINISH` (`GQ27`)
is not implemented.

A read query can be wrapped in braces as an ambient linear query statement,
for example `{ MATCH (n:Person) RETURN n }`. Wrappers preserve the current
graph, incoming bindings and result shape; they also work around supported
queries inside `EXISTS` and graph-prefixed `SELECT` sources. In `gql.request`
and `gql.flag`, these braces do not count toward the recursive subquery
nesting limit. The source length limit and the direct SQL query API's
wrapper limit still apply. Only the complete SQL API input may end in `;`,
not an inner query.

## SELECT

`SELECT` (§14.12) is a focused query and requires optional feature `GQ01`
under §14.3. A standalone `SELECT` without `FROM` starts with one row.
By default, `NEXT SELECT COUNT(*) AS hits` counts rows from the previous
statement and returns a single zero for empty input. With
`pg_gql.legacy_select_grouping = off`, it returns one `1` per input row
and no rows for empty input. A nested `EXISTS { ... }` may also use `SELECT`.
A bare binding can use its own name. Other expressions require `AS`, and
aliases must be unique.

```sql
SELECT *
FROM gql.query('query_example',
    'SELECT DISTINCT n.name AS name
     FROM CURRENT_GRAPH OPTIONAL MATCH (n:Person)
     WHERE n.name IS NOT NULL ORDER BY name LIMIT 10')
AS q(name jsonb);
```

`FROM` accepts comma-separated fixed, non-selective `MATCH` and
`OPTIONAL MATCH` sources, which can use different graphs. Each source names
`CURRENT_GRAPH` (or `CURRENT_PROPERTY_GRAPH`), `HOME_GRAPH` (or
`HOME_PROPERTY_GRAPH`), or a catalog-root graph such as `/people` or
`` ./`My Graph` ``. A bare regular name that matches an incoming binding
is a variable reference (§11.1), even if its value is NULL. Graph variable
references are not supported; qualify the catalog name as `./people` or
delimit it as `` `people` `` to select the catalog graph explicitly.
With a NULL initial graph, `CURRENT_GRAPH` (including its alternate
spelling) fails with `42000`; a catalog-qualified or home graph source can
still select its own graph. Each source uses its own permissions and row
visibility. Elements and paths retain their source graph: matching the same
binding across sources requires both the graph and its local identity to
agree. An `EXISTS` inside a source match uses that source as its current
graph. An `EXISTS` in the outer `SELECT` filter or projection uses the
ambient graph unless it names another source explicitly.
Configure a home graph with
`ALTER ROLE role_name [IN DATABASE db_name] SET pg_gql.home_graph TO 'graph_name'`.
This is the exact logical catalog name, not a GQL path. The current effective
role's database-specific setting takes precedence over its role-wide setting.
An unset or empty effective setting leaves the role without a home graph;
session `SET` does not change this association. Normal graph permissions and
row-level security still apply.

`SELECT *` returns each declared name once. If none are declared, it retains
the rows with zero columns; `DISTINCT` collapses those rows to one if any
exist. Zero-column rows can be counted in an enclosing `SELECT` or tested
with `EXISTS`; the `gql.query` SQL column-definition list cannot describe
them directly. A `WHERE` on a nonfinal source
qualifies that match. On the final source, a sole `WHERE` filters the combined
rows, including NULL extensions; with two `WHERE` clauses, the first
qualifies the final match itself.
With an aggregating select item, `HAVING` can compare aggregates (including
ones not projected), grouped scalars and properties of grouped elements.
For example, `GROUP BY n HAVING n.i>1` needs no projection of `n.i`. It does not see select item aliases. Only
groups for which the condition is true survive, before result sorting and
paging.

An aggregating item can be a compound expression directly containing a
vertical aggregate (§14.12). The following query returns the SQL `numeric` value `2`.

```sql
SELECT v FROM gql.request('SELECT SUM(1)+1 AS v') AS t(v numeric);
```

`SELECT SUM(x)+1 AS v FROM { SELECT 1 AS x }` also returns `2`.
When a subquery or `NEXT` passes a value in a SQL `jsonb` column, the
aggregate recovers the scalar type if the original expression determines
it. Specify a type for a dynamic numeric graph property, as in
`SUM(CAST(n.i AS INT))`.

By default, `pg_gql.legacy_select_grouping` is on for both `gql.request`
and `gql.query`. This keeps the grouping behavior of 1.0.0. A vertical
aggregate in `SELECT ... FROM` groups by the other items if `GROUP BY`
is omitted. With no such items, or with `GROUP BY ()`, it aggregates the
whole input. For example, `SELECT COUNT(*) AS hits FROM gr MATCH (n)`
returns a single row with `3` for three matches or `0` for no matches.
This setting is independent of `pg_gql.legacy_return_grouping`.

To use the ISO grouping rules within a transaction, run
`SET LOCAL pg_gql.legacy_select_grouping = off`. In this mode, omitting
`GROUP BY` and writing `GROUP BY ()` in `SELECT ... FROM` both leave
the first `RETURN` ungrouped (§14.12 SR 12b, 21 and 27b).
Each input row supplies a unit table. With three matches,
`SELECT COUNT(*) AS hits FROM gr MATCH (n)` returns three rows containing
`1`. With no matches it returns no rows. An unmatched `OPTIONAL MATCH`
supplies a null-extended row. Use `MATCH (n) RETURN COUNT(*) AS hits GROUP BY ()`
on the working graph for a single total, including zero on empty input.

The first projection evaluates the entire aggregating item, so
`SELECT COUNT(*)+CAST(n.i AS INT) AS v FROM gr MATCH (n)` can read `n.i`.
`HAVING` can also use the current input, including tests such as
`HAVING n.i IS NOT NULL AND COUNT(*)=1` and correlated `EXISTS`.
An ordinary item in the last
projection needs a grouping key to retain a local variable across `NEXT`.
For example, add `GROUP BY n` to `SELECT GRAPH_ID(n) AS k, COUNT(*) AS hits FROM gr MATCH (n)`.
Without grouping keys, sort by a projected alias or an expression without
direct input references. For a quantified path, project `COUNT(e.x) AS hops`
and use `ORDER BY hops`. See the [regression tests](../test/sql/query_select_grouping.sql).

With the setting off, an aggregating `SELECT DISTINCT ... FROM` removes duplicates
twice. The first key includes grouping keys, aggregating items, aggregating
sort expressions and the truth value of `HAVING`. After filtering, only
output columns determine duplicates. Reusing an outer typed node or edge
name in a correlated `EXISTS` matches the same element. Grouping also
restricts local variables used inside the final projection's subqueries.
See the [examples and limitations](iso_select_ja.md) in Japanese.

A fixed match on a typed graph can return nodes, edges and dynamic
properties directly as `gql.typed_node_value`, `gql.typed_edge_value` and
`gql.property_scalar`. For example,
`SELECT DISTINCT n AS person FROM gr MATCH (n) ORDER BY person.age`
deduplicates by node identity and then sorts by age. Only the node is
returned. With `SELECT DISTINCT n.age AS age`, use `ORDER BY age+1` for
a computed key. An expression that needs a discarded value such as
`n.name` raises `42000`.

With ordinary `SELECT` or `SELECT ALL`, the query
`SELECT n.age+1 AS age FROM gr MATCH (n) ORDER BY age+n.score DESC`
returns only `age` as `gql.property_scalar`. If an alias shares an input
name, a bare key prefers the alias and a compound expression prefers
the input. With `GROUP BY age` and `COUNT(*) AS c`, the ISO rules
accept `ORDER BY c` and `ORDER BY age+1`. Both `ORDER BY c+1` and
`ORDER BY (c)` raise `42803`. Grouping prefers an input over a conflicting
alias. With `SELECT -i AS i, COUNT(*) AS c` and `GROUP BY i`, a bare
`ORDER BY i` sorts on the output, while `ORDER BY (i)` uses the input.
Grouping by a new alias or an expression and explicit nonempty grouping
without an aggregating item remain extensions. The default compatibility setting retains
alias-first grouping and the previous sort-key scope. See the [regression cases](../test/sql/query_select_distinct.sql).

`FROM` can instead use one graph-prefixed `{ [MATCH ...] RETURN ... }`
subquery with fixed, non-selective patterns, or a focused `{ SELECT ... }`
subquery without a graph prefix. Only the subquery's output names are visible
to the outer `SELECT`. Non-bare `RETURN` items must be named with `AS`, and
the source names must be unique. For example:

```gql
SELECT CAST(person.name AS STRING) AS name
FROM /people { MATCH (n:Person) RETURN n AS person }
WHERE person.age > 18
```

The inner query applies its own grouping, filtering and paging before its
binding table feeds the outer query. Scalar SQL types and the graph identity
of node, edge and path values survive this boundary. A `SELECT` with a
subquery source can appear inside `EXISTS`. In the filter or projection of
a `SELECT`, a nested fixed `EXISTS` can read source scalars and supported
element or path attributes by their output names. For example:

```gql
SELECT person.name AS name
FROM /people { MATCH (n:Person) RETURN n AS person }
WHERE EXISTS { MATCH (m:Person) WHERE m.age > person.age RETURN m }
```

The inner match here uses the ambient graph, not `/people`. A nested fixed
pattern can also repeat the name of a projected node, edge or path. It must
match in the same graph with the same element ID or ordered path identity;
a NULL binding cannot be rebound. Inside `EXISTS`, both graph-prefixed and
focused subquery sources can use incoming bindings. The subquery cannot see
its own pending output names. It evaluates its own filters and pages for each
incoming row. Leading `ORDER BY`, `OFFSET` and `LIMIT` in a graph-prefixed
source apply to that incoming row before any match or optional fallback.
A graph prefix changes the graph scanned, not the identity of an imported
element. In a single fixed pattern, a secondary co-located node alias can
also match an inherited node. Named subpath correlation is not supported.
Explicit graph-pattern `YIELD` (`GQ19`) is optional and is also unsupported.

## Ordering before the first clause

Reads can start with one or more stages of `ORDER BY`, `OFFSET` (or `SKIP`), and/or `LIMIT`
before the first `MATCH`, `OPTIONAL MATCH`, or a standalone `RETURN`
(ISO §4.3.6, §14.3 and §14.9). These stages start from a single zero-column
input row, not the subsequent match results. Once removed, the initial row
does not reach later stages. Sort keys can use supported
constant and parameter expressions, but cannot refer to later bindings,
or `RETURN` aliases. In fixed, non-selective `gql.request` reads, these keys
can also use outer aggregates over the initial unit table.

```gql
ORDER BY 7 OFFSET 1
OPTIONAL MATCH (n:Person)
RETURN COUNT(*) AS rows GROUP BY ()
```

This returns `0`: a positive offset or zero limit removes the unit row.
There is no optional fallback or path traversal without an incoming row,
but the explicit global aggregate still sees the empty input. Without
`GROUP BY ()`, the default would return no rows. Bounds and name scope
are validated even for an empty page. The read is planned before evaluating
leading sort expressions, so a runtime sort error cannot mask a later
binding or working-graph error found during planning (§4.7.3).
Leading pages on writes are not supported.

## Star projection

`RETURN [ALL | DISTINCT] *` in reads expands to `name AS name` for each
named column of the incoming working table (ISO §14.11 and §16.3). Columns
are in ascending name order: byte order, equivalent to Unicode scalar
order in UTF-8. A shared name appears once;
distinct names at the same node position remain separate. Anonymous
elements and subpath names are not columns. Named whole paths and element
groups are columns and use the same SQL types as explicit projections of
those variables.

```sql
SELECT *
FROM gql.query('query_example', 'MATCH (z)-[e:KNOWS]->(a) RETURN *')
AS q(a gql.node_value, e gql.edge_value, z gql.node_value);
```

An empty match still has its declared columns, and `OPTIONAL MATCH` can
return NULL in those columns. `RETURN *` reports `42000` if the input has
no named columns or if it is combined with `GROUP BY` (§4.7.3, §14.11).
It cannot be combined with other return items, and a terminal `ORDER BY`
cannot introduce aggregation. Writes still require explicit projections
to return bindings.

A bare binding in a `RETURN` list supplies its own alias. Explicit and implicit
aliases must be unique after decoding identifier escapes (§4.15.4, §14.11).
For example, `RETURN n, n AS another_node` is valid, but `RETURN n, n` raises `42000`.
The same diagnostic applies to duplicate result aliases in `SELECT`.
In a fixed, non-selective read, an unaliased double-quoted item refers to a
`MATCH` binding when the decoded names match exactly:
`MATCH ("row item") RETURN "row item"`. This includes names inherited by
fixed `EXISTS` in an enclosing `RETURN` list or clause `WHERE`, and the
element's own name in its inline `WHERE` or property map. A later `MATCH`
does not make its names visible in an earlier clause. With an explicit
`AS`, the same double-quoted expression remains a string; use backticks to
rename the binding.

## Fixed MATCH chains

`gql.query` and `gql.request` accept consecutive `MATCH` and `OPTIONAL MATCH`
clauses on the same graph (a subset of ISO/IEC 39075:2024 §14.3, §14.4,
§14.9 and §16.3):

```gql
MATCH (a)-[:KNOWS]->(b)
MATCH (b)-[:KNOWS]->(c) WHERE GRAPH_ID(a) <> GRAPH_ID(c)
RETURN GRAPH_ID(a), GRAPH_ID(c)
```

Each clause carries forward the previous bindings and their multiplicities.
Reusing a node or edge variable requires the same element. Conditions can use
bindings from the current or earlier clauses, not later ones. `DIFFERENT EDGES`
applies within its own clause only. `RETURN` sees bindings from the entire chain.

Direct SQL still limits the chain to 128 path patterns and 128 written
edge terms across all clauses, with at most 64 edge terms per path.
Non-selective fixed `gql.request` chains can exceed those totals by carrying
compact binding rows across clauses. General dense distinct-binding execution
at the request source limit is not yet established.
The chain is read-only and fixed-length, without selective path queries
such as `ANY` or `SHORTEST`. Repeated declarations of a path variable and
co-located node aliases are not supported. Both clause `WHERE` and inline
conditions accept [fixed-match scalar predicates](#compound-comparisons-in-fixed-match-where).
Without legacy grouping, each fixed read clause evaluates
scalar predicates on its own visible structural candidates before joining
shared names to the incoming bindings (§16.3). A conflicting identity cannot
hide a local predicate error. `OPTIONAL MATCH` supplies nulls for new names
only after that join finds no match. A later empty join cannot bypass earlier
scalar predicate evaluation.

A clause can be followed by `ORDER BY`, `OFFSET` (or `SKIP`), and `LIMIT`
before the next `MATCH` or `OPTIONAL MATCH`. They apply to the entire current
working table, not to each row separately or to the result of the next join.
Sort keys can use supported [scalar expressions](#scalar-expressions-on-matched-rows),
including compound expressions over already bound names, property casts
and whole-path metadata (§16.17). They cannot reference bindings introduced
by later clauses, `RETURN` aliases, or subpaths. In fixed, non-selective
`gql.request` reads, outer aggregates evaluate on a unit table for each row.
In fixed ambient `gql.request` reads, input sort keys can also use `CASE`,
`COALESCE`, or `NULLIF` to select same-kind references from one graph. The key
orders the selected element by its ID without fetching its image. This also
works for inherited bindings in fixed `EXISTS`.
Keys are evaluated after the current clause qualifies its rows, including
optional fallback, not after a later match has filtered them. Duplicates and
optional NULLs cross the page unchanged. A subsequent match does not
guarantee the page's row order. Without legacy grouping,
a fixed read `RETURN`, including one inside `EXISTS`, finishes each such
working table before the next match. A finite page evaluates its keys and
conditions even with `LIMIT 0` or a later match that finds no rows. Later
clauses evaluate only the surviving rows. With legacy mode explicitly `on`, a page
the next clause does not consume can still skip evaluation.

```gql
MATCH (a)-[e:KNOWS]->(b)
ORDER BY a.age + b.age DESC NULLS LAST, GRAPH_ID(e) LIMIT 10
OPTIONAL MATCH (b)-[:KNOWS]->(c)
RETURN GRAPH_ID(a), GRAPH_ID(c)
```

## OPTIONAL MATCH

`gql.query` accepts a standalone `OPTIONAL MATCH` in place of `MATCH`
(ISO/IEC 39075:2024 §14.4 and §15.1). Fixed and quantified patterns use their
ordinary matching, permissions, path selection and clause `WHERE`. If at
least one binding qualifies, all qualifying bindings are returned with their
original multiplicities. Otherwise the clause yields one row with SQL NULL
for every introduced binding, including paths and groups. If `WHERE` rejects
every selected shortest path, no longer path is substituted. A NULL group is
different from the empty edge group of a successful zero-hop match.

The fallback row is added before any post-`MATCH` paging or `RETURN` aggregation.
For example, `OPTIONAL MATCH (n:Missing) RETURN COUNT(*), COUNT(n)` returns
`1, 0` when the label has no visible matches. Errors, including a state-limit
error, are not treated as missing matches. `OPTIONAL MATCH` cannot be used in a
write. `OPTIONAL` blocks (`GQ21`) are not supported.

A [fixed `MATCH` chain](#fixed-match-chains) can mix mandatory and optional
matches in any order, with the same fixed, non-selective limits:

```gql
MATCH (a)
OPTIONAL MATCH p = (a)-[:KNOWS]->(b)
MATCH (c) WHERE PATH_LENGTH(p) IS NULL AND GRAPH_ID(c) = GRAPH_ID(a)
RETURN GRAPH_ID(c), GRAPH_ID(b)
```

For each incoming row, including duplicates, all qualifying optional matches
are kept. If none qualify, existing bindings stay intact and only new
bindings are NULL. An empty incoming table remains empty. The optional
clause's predicates, endpoints, and row-level security checks determine
qualification before null extension.

Later predicates can test a carried NULL, as `PATH_LENGTH(p) IS NULL` does
above. Redeclaring a shared element variable is different: `MATCH (b)`
requires the incoming `b` to equal the candidate node. A NULL `b` cannot join
to any node and is not rebound. If that later clause is optional, the row is
kept on a miss and `b` stays NULL.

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
  text expressions; direct ordered predicate operators on `ELEMENT_ID` are not supported.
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

`graph` is the matched graph's decoded name at query time; IDs are scoped to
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

The types above are for JSONB graphs. In [typed open graphs](phase_2g_property_types_en.md#typed-open-graphs),
fixed ungrouped reads use `gql.typed_node_value` and `gql.typed_edge_value`,
with `properties gql.property_map` and otherwise identical fields.

Without legacy grouping, a fixed, non-selective
ungrouped `RETURN` can project `CASE`, `COALESCE`, and `NULLIF` over singleton
references of one kind in one graph, including in fixed `EXISTS`. The selected
element uses the same SQL type as a direct projection; an absent result is
SQL NULL. `RETURN DISTINCT` and terminal ordering by the result alias use the
selected element's ID without re-evaluating the conditional.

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
| Values | Single- or double-quoted strings, decimal numbers and unsuffixed scientific literals, TRUE/FALSE/NULL, `$name` |
| Projection | `RETURN [ALL\|DISTINCT] *` or a comma-separated list of `expression [AS alias]` |
| Duplicates | Multiset results; parallel edges remain distinct matches unless projected rows are DISTINCT |
| Ordering | Unspecified in the baseline; see [result pagination](#result-pagination) |
| Missing/null property | Missing keys and explicit JSON null both project as SQL NULL |
| Comparisons with null | SQL unknown; neither `=` nor `<>` selects such rows |

Keywords and bridge-function names are case-insensitive; identifiers are
case-sensitive, not automatically normalized, and limited to 127 decoded
characters (§21.3). An overlength identifier reports `42000` with its status
description in `gql.request`, including catalog requests. Direct SQL and
Flagger retain `42622`.
In UTF-8 databases, a regular identifier starts with `_` or an
`XID_Start` character (Unicode 16.0 on PG18 and 17.0 on PG19) and continues with `XID_Continue` characters, excluding
format controls. A format control within an otherwise valid bare name or
general parameter name is a syntax error (`42601`).
In other database encodings, bare names are ASCII only.
Binding and path declarations, result aliases, labels and property keys
can also be double-quoted or backtick-delimited.
Delimiters on a variable declaration or reference are a pggql extension
reported as `PGGQL_DELIMITED_VARIABLE`. Delimited result alias declarations,
labels, and property names do not use that extension.
For example, `` MATCH ("TYPE":`Cost center`) RETURN `TYPE`.`employee count` AS "head count" ``.
In an expression where a double-quoted token could also be a string literal,
it is normally a string; backticks always identify a standalone binding.
In `gql.request` and `gql.flag`, a lone double-quoted token inside parentheses
is a binding when followed by property access: `("item").cost` is equivalent
to `"item".cost`. Without the property access, `("item")` is still a string.
In addition to the unaliased `RETURN` case above, a bare terminal `ORDER BY`
key after an explicit `RETURN` list refers to an exact decoded alias.
The same applies after `RETURN *` in fixed, non-selective reads, including
inside `EXISTS`. Inherited bindings omitted by a nested `RETURN *` do not
become output names, even if the nested `MATCH` mentions them again.
For example, `RETURN n.age AS "head count" ORDER BY "head count"` sorts by that
column. In fixed `gql.request` reads a bare input `ORDER BY "name"` likewise
refers to a matching binding in scope at that page; later declarations do
not make it a reference. Direct SQL read APIs retain the string interpretation
for input keys. Use single quotes for a literal of the same spelling.
This naming syntax also works in
`INSERT`, `SET` and `REMOVE`. A general parameter name follows
`$` without a separator. It can start with a continuation character
(`$1st`), or be delimited (`` $`page size` `` or `$"page size"`). The SQL
parameter object uses the exact decoded name as the key.

Reserved words, including `TYPE` as corrected by Cor. 1:2026, cannot be
used as bare names. The check uses each character's Unicode uppercase
mapping, not the database locale. It does not change name equality or make
non-ASCII spellings valid keywords. Delimit reserved names without changing
their spelling, for example `` (`TYPE`:`Start`) `` or `$"start"`.

The canonical name is the exact decoded spelling (IW023). For supported
UTF-8 names this matches `UCS_BASIC` (ID022) without padding (IA015): `café`
and `"caf\u00E9"` identify the same name, but `"cafe\u0301"` and `"café "`
are distinct. This does not depend on the database's default collation.
The visual-confusability policy (IW014) does not classify any pair of names
as confusable; similar-looking names do not raise `42004`.
`gql.query` and `gql.execute` accept decoded graph names of up to 127 characters;
see [graph DDL](phase_2_graph_ddl_en.md) for storage schema mapping. Output column names on the SQL side are those
declared by the caller, even if GQL aliases are longer.

Inside either a string literal or a delimited name, double the surrounding
quote to include it, or use the backslash escapes (`\\`, `\'`, `\"`, `` \` ``,
`\t`, `\b`, `\n`, `\r`, `\f`, `\u` with four hex digits, or `\U` with six).
Unicode escapes must identify a scalar representable in the database
encoding, except that a UTF-8 string literal can escape U+0000 with the
[lossless SQL carrier](phase_2g_property_types_en.md#lossless-sql-transport).
Raw unassigned characters, non-whitespace controls and §21.3 bidi
controls must be escaped in UTF-8 strings. In UTF-8 delimited identifiers,
controls, format characters, unassigned code points and separators other
than U+0020 are rejected even when escaped (§21.3). Private-use characters
are allowed (IA020). Outside UTF-8, the decoded name check only rejects
ASCII controls. Compared with the earlier subset, literal backslashes in
single-quoted strings must now be doubled. A single terminal semicolon is
allowed.

Whitespace and `/* ... */` comments can separate tokens in queries and graph
DDL (§21.3). A separator is required between adjacent keywords, bare names,
numbers, or parameter references. For example, `1AS n` is invalid, but
`1/* comment */AS n` and `'yes'AS note` are valid. UTF-8 databases accept the
Unicode `White_Space` repertoire.
Full edge delimiters `-[`, `<-[`, `]-`, and `]->` are single tokens (§16.7).
Whitespace or comments can surround them but cannot split them.
Bracketed comments end at the first `*/` and do not nest. In UTF-8, the
bidirectional controls listed for comments in §21.3 are rejected (IA019).
Optional `--` and `//` line comments are not supported.

On PostgreSQL 18.7, 396 public requests across both storage layouts
verified all 25 `White_Space` characters and the nine GQL bidirectional
controls. The controls were rejected in comments and unescaped string
literals with `42000`, and accepted as Unicode escapes in strings.
All 18 malformed catalog requests of exactly 2 MiB stopped before any
SQL DDL began.

Outside this baseline: quantified paths (Phase 2b), named path metadata (Phase 2c),
node labels (Phase 2h), fixed multi-hop paths (Phase 2j), multiple fixed patterns
(Phase 2k), either-direction fixed terms (Phase 2l), and Boolean WHERE (Phase 2m).
Unsupported: undirected-only pattern syntax, abbreviated paths,
and schema-typed GQL properties.
Unsupported/malformed input raises an error;
unparsed text is never passed through as SQL.

## Scalar expressions on matched rows

Read `RETURN` accepts supported arithmetic, `||`, comparisons, Boolean
operators, scalar `CASE`, `COALESCE`, and `NULLIF` over literals,
parameters, and scalar values of singleton bindings (ISO §14.11, §20.7,
§20.20, §20.21 and §20.23). For example:

```gql
MATCH (a)-[:KNOWS]->(b)
RETURN a.age + b.age AS years, a.name || ' / ' || b.name AS names
```

When subtracting a single negated factor, separate the minus signs with
whitespace or a bracketed comment, or parenthesize the factor (§20.21).
A numeric factor accepts one unary sign; use parentheses for `-(-2)`.
In a comparison, `x<-2` means `x < -2`; within a graph pattern, `<-`
continues to denote an incoming edge.
A Boolean factor allows one prefix `NOT` and one truth test (§20.20).
Use parentheses for `NOT (NOT flag)` or `flag = (NOT other_flag)`.
To compare a comparison result, write `(a < b) = TRUE` (§19.3);
`a < b = TRUE` is a syntax error. A truth test such as `a < b IS TRUE`
does not require those parentheses.
In `gql.request` and `gql.flag`, consecutive parentheses enclosing the same
value or search condition are processed as one group without recursive
descent through every pair. The grouping still delimits arithmetic, Boolean
tests, and property references. Scalar expressions and `WHERE` predicates
use PostgreSQL's stack limit; expression term limits still apply. Direct SQL
retains its fixed 32-level nesting limits.
For portable null tests, apply `IS [NOT] NULL` to a value primary,
for example `(a + b) IS NOT NULL` (§19.5). The unparenthesized form
remains available as an extension.
Arithmetic rejects statically Boolean or string operands (`42804`), even in
unselected `CASE` arms. Value errors such as division by zero still occur
only when the arithmetic is evaluated.

Supported, directly lowered, statically exact request arithmetic can retain
wide fractional intermediates through multiplication, addition, subtraction,
and division without first converting each intermediate to SQL `numeric`.
Division keeps the declared scale of 1000 (ID067), rounding ties away from
zero (IA011). A nonzero quotient rounded to zero or an integer precision
overflow raises `22003`; a reached zero divisor raises `22012`.
This does not extend wide arithmetic across projection or storage boundaries,
open operands, or captured/replayed arithmetic paths.

Untyped literals and parameters return `jsonb`. Unsuffixed scientific
literals and arithmetic with a typed `FLOAT` operand return `double precision`;
other arithmetic returns `numeric`. Apart from the lossless carrier case
above, concatenation returns `text`. Scalar
comparisons and Boolean operators return `boolean`. Decoded string literals
and referenced string parameters accept up to 131,072 characters (IL013);
longer values raise `22001`. The 2 MiB query text budget accommodates even
a maximum-length literal written with Unicode escapes. The same limit applies
when a scalar expression evaluates a stored property, including strings inside
a returned JSONB property value. Uncast properties still use JSONB, not static
ISO type inference. SQL storage APIs and whole-element SQL composites are not
subject to that check.
Missing and null properties, including
those on an optional miss, are NULL inputs. Expressions are also available
as aggregate inputs and supported grouping and sort keys, including
`ORDER BY` between fixed match clauses. An input sort evaluates its keys
on the qualifying rows before its page; `RETURN` expressions use the
page that survives. Unqualified paths and policy-hidden graph rows are not
evaluated by the sort or by `RETURN`.

`COALESCE` takes at least two operands and evaluates only up to the first
non-NULL value. `NULLIF(a, b)` returns NULL if the values compare equal,
and otherwise returns `a`. Both forms of `CASE` and `COALESCE` return
`double precision` if their result arms are known numeric or NULL and at
least one is `FLOAT`. Only the selected arm contributes a value; an exact
numeric result converts to binary64 and a `FLOAT` result preserves its sign
of zero. For comparable operands, `NULLIF` returns `double precision`
if its first operand is `FLOAT`; the second operand does not determine the
result type. In `gql.request`, known exact arms combine to general exact
numeric with the maximum declared scale (§22.19), even when all are regular
`INTEGER`. `NULLIF` uses the scale of its first operand. A subsequent
operation uses the combined type; negating the same `INTEGER` outside
the conditional still checks the integer range. A conditional whose
string result can contain U+0000 uses `gql.property_scalar`; other results
retain `jsonb` unless explicitly converted. Simple `CASE`
supports equality, comparisons such as `WHEN >= 40`, null and
normalization tests, and comma-separated alternatives per `WHEN`.
In `gql.request` and `gql.flag`, a property reference such as `(n).metric`
can be the selector or a `WHEN` alternative (§20.2, §20.7, §20.11).
The parentheses enclose the property source, not the entire operand.
Simple `CASE` comparisons and `NULLIF` use the scalar comparison rules,
including exact mixed `FLOAT`/decimal comparison. Incompatibility detected
statically yields `42804`; incomparable non-NULL dynamic values yield `22G04`.
The first matching branch wins; an omitted `ELSE` gives NULL. At least one
`THEN` or `ELSE` result must be an expression other than a bare `NULL` (§20.7).
`CASE` and `COALESCE` reject a mix of statically known Boolean, numeric,
and string result families with `42804` (§22.18–§22.19). Untyped JSONB
operands keep their existing behavior; typed open properties still use the
dynamic carrier. Element and value-type predicates (`GA06` for value-type
tests) in `WHEN`, and general combination of result types, are not yet supported.

Supported read results and sort keys also accept `IS [NOT] TRUE`, `FALSE`,
and `UNKNOWN`. A truth test always returns true or false and binds more
tightly than `NOT`; use parentheses to test a combined Boolean expression.
Boolean expressions and conditions reject statically numeric or string
operands (`42804`), including in unselected `CASE` branches (§20.20).

On UTF-8 databases, `NORMALIZE(value [, form])` returns normalized `text`,
and `value IS [NOT] [form] NORMALIZED` tests a string's form (§19.7, §20.24).
The default is `NFC`; `NFD`, `NFKC` and `NFKD` are also supported. Both
operations require a string and return NULL on a NULL input, including
`IS NOT NORMALIZED`. PostgreSQL 18.7 uses Unicode 16.0 normalization tables.
PostgreSQL 19.0 uses Unicode 17.0. If `NORMALIZE` produces more than 131,072 characters (IL013), it
raises `22001`, even if the excess consists only of spaces. These operations
do not change how other expressions compare strings or how names are resolved.

For an unnormalized UTF-8 string, supported comparisons, length, trimming,
slicing, and case conversion operate on the original code-point sequence
without normalizing it first (IA003). This also applies to the lossless
carrier for strings containing U+0000.

String `||` (§20.23) normalizes the joined result to NFC when both operands
are NFC in UTF-8. If either operand is not NFC, it preserves the joined
spelling (IW017). In `gql.request`, a NULL primary in an unparenthesized
concatenation chain makes the whole string expression NULL before applying
the concatenation operators, but not before evaluating the primaries. This
also applies to a single `||`. On either storage layout, evaluation includes
checking that each non-NULL dynamic primary is a string (`22G03`).
Parenthesized subexpressions are evaluated separately, so their errors are
not suppressed. Direct SQL keeps its existing evaluation rules. The result limit is
131,072 characters (IL013); it discards only excess U+0020 spaces (IV023) and
raises `22001` if any other character would be lost.

`CHAR_LENGTH` and `CHARACTER_LENGTH` count characters, not bytes or grapheme
clusters. `TRIM(value)` removes only U+0020 spaces from both ends.
In UTF-8 databases, `UPPER(value)` and `LOWER(value)` use the server’s Unicode
character-by-character mappings, including titlecase letters and
one-to-many mappings. They are locale-independent, do not apply
word-context rules such as Greek final sigma, and normalize the result to
NFC only if the input was already NFC. Like concatenation, case conversion
enforces the limit after normalization and discards only excess U+0020.
Other string value boundaries do not yet all enforce this limit.

`LEFT(value, length)` and `RIGHT(value, length)` take a prefix or suffix
of that many characters (§20.24). In `gql.request`, the source is evaluated
and checked before the length; both arguments must be evaluated before
either NULL value makes the result NULL. With non-NULL values, a negative
length raises `22011`, zero produces the empty string, and a length exceeding
the character count returns the original string.
In `gql.request`, a nonnegative fractional length keeps whole character positions within that
length, counting from the start or the end. This is equivalent to rounding
down after the negative check and clamp. Direct SQL query APIs still reject
in-range fractional lengths. String operations reject statically numeric
or Boolean string operands, and `LEFT`/`RIGHT` reject statically nonnumeric lengths (`42804`),
even with empty input or in a skipped `CASE` arm (§§19.7, 20.21–20.24).
Untyped operands are checked when evaluated. Explicit `TRIM(... FROM ...)`
is not supported here.

For scalar operations through `gql.request`, excess result length in
concatenation, normalization, or case conversion (`22001`) and a negative slice
length (`22011`) include their status descriptions in `DETAIL` (§4.9.2).
This covers both SQL `text` and lossless UTF-8 string values. Direct SQL
keeps its existing diagnostics.

## Compound comparisons in fixed MATCH WHERE

The clause-level `WHERE` of a non-selective, fixed-length `MATCH` or
`OPTIONAL MATCH` accepts compound operands in comparisons and `IS [NOT] NULL`
tests, both standalone and in fixed chains. It also accepts Boolean-valued
expressions directly, including properties, parameters, `CAST` and `CASE`,
normalization tests, and truth tests (`IS [NOT] TRUE`, `FALSE`, or `UNKNOWN`)
(§16.13, §19.1, §20.20).

Fixed ambient requests evaluate large conditions on framed properties
without generating SQL for each atom. A program can read multiple elements
and combine Boolean properties, null tests, and comparisons between
properties or with scalar literals and bound parameters on either side.
Repeated references to a framed property or a large bound string share its
decoded value within one evaluation of the program. Property values borrow
their payloads from the candidate's maps.
Conditions can mix `AND`, `OR`, `NOT` and truth tests, including inline
conditions and nested `EXISTS`. Requests and the Flagger use PostgreSQL's stack
limit instead of a fixed 32-level limit for Boolean nesting in `WHERE`.
Direct SQL retains the 32-level limit. Comparisons and null tests can also batch
arithmetic on framed properties and numeric constants. Supported shapes
include left-associative additive or multiplicative chains and parenthesized
operands such as `(n.age + 1) * n.weight`. An unparenthesized product or
quotient chain checks its shared primaries for NULL before applying any
operator; arithmetic inside a parenthesized primary has its own evaluation
scope. The program also supports `NORMALIZE` and `IS [NOT] [form] NORMALIZED`
on framed properties in all four normalization forms, as well as `UPPER`,
`LOWER`, default `TRIM`, `LEFT`, and `RIGHT`. `CHAR_LENGTH` and
`CHARACTER_LENGTH` count Unicode scalars, including U+0000, in a decoded
property or a supported string expression. String concatenation (`||`) in batched
comparisons and null tests preserves NFC seam normalization and the common
NULL guard of an unparenthesized chain. Repeated string operations can reuse
their results within one candidate's evaluation. Eligible `COALESCE`,
searched and simple `CASE`, and `NULLIF` expressions also use this program.
`COALESCE` and `CASE` evaluate only the arguments or arms needed for their
result; simple `CASE` evaluates its selector once, and `NULLIF` compares both
operands with the same equality rules as a predicate. In clause-level and
inline `WHERE` and pattern property maps, fixed requests and the Flagger do
not charge flat `COALESCE` arguments, successive `WHEN` arms, or comma-separated
alternatives in one simple `WHEN` against a shared scalar term budget.
Alternatives keep their source order. A single eligible conditional can use
the program even if it is the only atom. Fixed ambient projections and
predicates choose bounded evaluation for eligible wide expressions, not just
ones containing simple `CASE` or `EXISTS`. In particular, normalization tests
on matched JSONB properties can be compiled within searched `CASE` and
`COALESCE`, without evaluating unreached arms or arguments. Individual scalar
expressions and SQL-only portions still have term and stack limits.
In wide fixed request predicates,
adjacent searched `WHEN EXISTS` arms can share eligible nested plans.
Matching fixed bodies may vary supported literals within arithmetic,
character, or conditional operands in clause or inline `WHERE`. Exact
numeric literals within these expressions must match in scale. Each reached
predicate uses its own values. The `THEN` expressions can differ for supported
scalar operands and element results. The latter include singleton bindings, typed reference parameters,
untyped `NULL`, and bounded `COALESCE`, `NULLIF`, and nested `CASE` expressions
over them, with Boolean logic, equality, inequality, or NULL tests in their
conditions. Identical element result expressions share a SQL result slot,
without skipping validation of any arm. Evaluation follows source order.
A selected `UNKNOWN` or `NULL` does not proceed to later arms. The direct SQL
API is unchanged.
Fixed ambient `RETURN` also accepts these flat lists in eligible scalar
projections. It evaluates compiled expressions after row qualification and
optional null extension, retaining Boolean `UNKNOWN`, the common exact
numeric scale, binary64 signed zero, and framed string and property values.
In native typed open graphs, wide scalar `CASE` and `COALESCE` projections
can compile a property read whose source selects a matched node or edge
from one graph, such as `COALESCE(n, NULL).key`. The evaluator skips the
lookup for a NULL source and reuses a parameterized plan, not a row or
visibility decision, for each reached lookup. A hidden or missing row gives
NULL, as in the direct matched-row SQL lookup; an edge property read does
not qualify its endpoints again. A selected NULL is a result in `CASE` but
continues to the next argument in `COALESCE`. A wide fixed projection can
also compile eligible single `EXISTS` predicates into its scalar evaluator,
including in a matched-reference selector, a `NULLIF` operand, or separate
`CASE` arguments. The evaluator runs a detached plan only when reached.
Identical bodies within one projection can share the plan and capture layout,
not the result. This also applies inside a shared enclosing `EXISTS`: its
occurrence guard and any varying inputs outside the wide projection remain
in effect. A change to a nested body inside the wide projection is not
masked by source sharing. Compiled conditions can compare matched singleton
identities within one graph and element kind, test their presence, or use
them as simple `CASE` selectors and comparands. A NULL selector does not
match an element by equality, but reached comparands still run. The
identities stay inside the evaluator; only the scalar result leaves it.
Durable references and other arms requiring residual SQL still share that
SQL term budget. A wide element-returning `CASE` can also compile eligible
probes in its conditions or comparands.
An eligible element-returning `COALESCE` evaluates matched singleton
identities from one graph, skips NULL identities, and returns the selected
binding. This does not read the selected element again or reuse probe results.
An element-valued projection can also compile a wide `EXISTS` expression
inside a `CASE` result or a `NULLIF` operand, using matched identities
without materializing the unselected element images.
Fixed ungrouped requests and the Flagger also accept these lists inside
eligible scalar operands of set functions in `RETURN`. A set function
can be a whole item or appear inside an enclosing scalar expression that
fits the ordinary SQL term budget. The operand is evaluated only if reached,
on the current row's unit table before NULL elimination and result ordering.
Eligible complete `CASE` or `COALESCE` expressions alongside a set function
can also be compiled independently, with their own type and scale. The
surrounding SQL still chooses whether to evaluate each compiled expression,
including those that use the hybrid evaluator for matched JSONB properties.
For a simple `CASE` with a scalar set-function result as its selector and
compilable `WHEN` arms, SQL evaluates the selector once and passes its value
to the compiled arms. Searched `CASE` can also compile eligible scalar set
functions directly in its `WHEN` conditions. Each reached function runs on
the current row's unit table and reports its own NULL-elimination warning
when applicable. `COUNT` and `COUNT(DISTINCT ...)` accept a matched node or
edge directly or through an eligible conditional expression, using its
nullable identity rather than its element image.
Within the budget for the remaining SQL, compiled set-function spans can
alternate with fixed `WHEN EXISTS` conditions or precede an `ELSE EXISTS`
fallback. In a wide scalar searched `CASE` in fixed, ungrouped `RETURN`,
eligible `WHEN` conditions can reuse fixed `EXISTS` plans across intervening
scalar conditions, with or without set functions. An eligible
condition can use `AND`, `OR`, `NOT`, and truth or null tests to combine
multiple `EXISTS` operands with procedure-free scalar conditions. Evaluation preserves
three-valued short circuiting and processes each reached operand with its
own inputs in source order under invoker privileges. A selected NULL is a
result, not a miss.
Eligible fixed `EXISTS` shorthands and `MATCH` or `OPTIONAL MATCH` chains
may share plans despite different local node or edge names, including
delimited names. Repeated declarations and correlated uses must refer to
the same bindings, and an inner `EXISTS` cannot see declarations from a later
clause. Ungrouped `RETURN` without `OFFSET` or `LIMIT` can project bare
variables or `*` over noninherited columns. Terminal sort keys must target
the same projected values by their implicit or explicit names. Explicit
aliases may vary, and renaming may change the column order of `*`.
Bindings inherited from outside the shared body must match. For local or
inherited nodes and edges, plain property keys can vary in a direct or
supported computed projection, a simple clause `WHERE` comparison or null
test, or a supported computed clause or inline `WHERE` filter. Each reached
lookup uses its own key.
Source-matched bodies can also vary binary `+` and `-`, or `*` and `/`, at
corresponding positions without changing operand grouping. A conditional uses
the declared scales of its occurrence's result expressions, including
unselected ones, without evaluating them.
In clause and inline `WHERE`, plans can also be shared when precedence or
grouping differs in arithmetic that uses binary `+`, `-`, `*`, or `/` and
unary `+` or `-` with decimal integer literals of up to 131,072 digits.
These literals can use `_` separators and, in UTF-8, Unicode decimal
digits. A negative literal may have whitespace or comments after the minus.
Literals with a decimal point or exponent do not enter this different-tree sharing.
Whole binary arithmetic expressions over integer literals can share a plan
without reading any properties. A shared prefix can also read uncast
properties across multiple terms, which can follow literal-only additive
terms. The properties can come from the same binding, or from
different local or inherited bindings in fixed `MATCH` bodies using one
working graph outside `SELECT`. Corresponding reads must still resolve to
the same binding across shared bodies. This applies to either or both sides
of a comparison and to the operand of a null test. The comparison operator
must still match. Each reached occurrence uses its own expression tree on
each side. Eligible comparisons and null tests in searched `CASE` conditions
in `WHERE` or `RETURN` share these plans too. Simple `CASE` can share the
arithmetic in its `WHEN` comparands and inside a selector expressed as
`COALESCE`, `NULLIF`, or another `CASE`. It still evaluates the selector
once and skips unreached alternatives. Either form of `CASE` can share arithmetic
in its `THEN` and `ELSE` results, and `COALESCE` can share arithmetic in any
argument, when the declared exact scales agree at corresponding positions.
`CASE` evaluates only the selected result, and `COALESCE` evaluates
arguments only through the first non-NULL value.
`NULLIF` can share arithmetic in either argument. The first argument still
runs once; its shared programs must preserve the declared exact scale.
The same sharing applies to the arithmetic value of a node or edge
pattern-map entry, without changing its equality check. Arithmetic directly
projected by an eligible `RETURN` shares a plan when declared exact scales
match, with a separate program for each column. This includes arithmetic
operands of supported per-row set functions, including within a `RETURN`
expression such as `SUM(...) + AVG(...)` or a searched `CASE` condition.
Each operand gets its own program. The function and quantifier must match,
and NULL-elimination warnings and exact `AVG` scale are unchanged.
Terminal sort keys still refer to the same projected columns by name.
An unpaged, unsorted `EXISTS { RETURN ... }` without `MATCH` can likewise
share different whole arithmetic trees over decimal integers at corresponding
projection positions and matching scales. A tree must contain a binary
operation and may have a unary sign at its root. It still evaluates every computed
column of a reached `RETURN` and none of an unreached one.
A NULL primary suppresses the operations in its product or quotient, and
in an additive right term it also suppresses the left expression. Otherwise
left arithmetic still precedes the right term's operators. That includes
the application of an unparenthesized unary sign. A parenthesized
operand, such as `(-n.age)`, is evaluated as one primary before the enclosing
term checks for NULL. In JSONB compatibility storage, the NULL check uses
the raw value; numeric conversion runs only for a reached operator. The planner can share just
the left prefix of a longer sum or difference, without splitting any
parenthesized primary. Later terms remain on the ordinary SQL path.
Other differing shapes use separate plans.
Recurring plans are reused within the same run without reordering or caching
predicate results.
The projection's execution budget still applies to distinct plans. A request
can reach that budget before the source limit, even with no flags.
Pattern maps also use each occurrence's keys and supported values by node or
edge position, even for anonymous elements. Explicit casts keep their original
planning paths.
The direct SQL API and explicit grouping retain their existing limits.
Missing or null properties preserve three-valued logic. Reached non-Boolean
operands still report `22G03` in Boolean positions, and incomparable
non-null comparisons still report `22G04`. Direct SQL retains its existing
evaluation and filter limits.

```gql
MATCH (a)-[:KNOWS]->(b)
OPTIONAL MATCH (b)-[:KNOWS]->(c)
WHERE c.active IS NOT FALSE AND a.age + c.age >= $minAge
RETURN a.name AS sourceName, c.name AS targetName
```

Ordering in these clauses also accepts a property without a cast, as in
`WHERE a.age < b.age`. The same rules apply to compound comparisons in
scalar result expressions: numbers compare numerically, Booleans with
`FALSE < TRUE`, and strings bytewise. In UTF-8 the byte order is Unicode
scalar order (`UCS_BASIC`, ID022), without padding (IA015) or implicit
normalization (IA003). In compound comparisons, operands of different known
numeric, string, or Boolean families are rejected with `42804`, even for typed
nulls, on empty input, or in skipped `CASE` arms. This also applies to the
comparisons implied by simple `CASE` and `NULLIF`. Otherwise a NULL operand
yields unknown. In `gql.request`, scalar comparison evaluates both operand
expressions before applying this NULL rule (§19.3); direct SQL is unchanged.
In compound comparisons,
property maps, and direct comparisons of uncast properties with literals,
parameters or other properties, `=`, `<>`, and ordering raise `22G04`
for incomparable non-NULL operands. In these fixed predicates, a JSONB-backed
property with a supported `CAST` can be compared with an uncast property.
Properties cast to a numeric type compare by value with other numeric casts,
literals, and request parameters. The other operand is not narrowed to the
cast's type, so `CAST(n.age AS INTEGER) < 30.5` compares with the exact decimal.
An incomparable non-NULL dynamic parameter raises `22G04`. When comparing a
typed `FLOAT` with an exact number, the comparison uses the actual binary64
value, not its rounded JSON spelling. Equality between two JSON containers
remains a pggql extension.
Direct comparisons that are not staged, such as those in selected or
quantified paths or writes, keep their earlier rules.
In fixed, non-selective reads, comparisons of two singleton node variables
or two singleton edge variables from the same graph use referent identity.
Ordering uses ascending graph-local ID (IV002). These comparisons work in
`WHERE`, inline conditions, scalar results, and simple `CASE` tests such as
`CASE a WHEN b THEN ...` or `CASE a WHEN < b THEN ...`. Comparing a missing optional
binding or comparing a reference with an untyped `NULL` literal yields unknown.
The Boolean literal `UNKNOWN` is not an untyped `NULL`.
`WHEN IS NULL` can match a missing binding.
Comparisons, `IS [NOT] NULL`, and simple `CASE` selectors and `WHEN` comparisons
also accept results of `CASE`, `COALESCE`, and `NULLIF` over references of one
kind in one graph, with NULL allowed.
With a null-typed selector, simple `CASE` compares each `WHEN` independently:
node, edge, and scalar comparands all yield unknown, and `WHEN IS NULL` matches.
Computed null selectors still evaluate and can raise errors.
In these fixed reads, `NULLIF` with a null-typed first operand stays
null-typed, even when its comparand is a node, edge, or dynamic scalar.
For instance, `COALESCE(NULLIF(NULL, edge), person)` returns `person`;
the edge is evaluated but does not determine the result type. A standalone
projection of `NULLIF(NULL, edge)` can use the SQL `jsonb` carrier for the
null result, not an edge image. A request can also use its default Boolean
result type in the ambient read scope described below.
For example, `COALESCE(peer, person) = person` checks identity without reading
properties.
A direct condition must yield a Boolean or NULL; strings and numbers are not coerced
to Boolean. `UNKNOWN` is a Boolean NULL, and `NOT`, `AND`, and `OR`
use three-valued logic. A truth test always returns true or false. For
example, `NOT c.active` remains unknown when `c.active` is missing, but
`c.active IS NOT TRUE` is true. Truth tests bind more tightly than `NOT`;
use parentheses to test a combined condition such as `(a.active OR c.active)`.
The condition can reference current and earlier bindings only. It is evaluated
on compatible candidates after pattern and visibility checks, including inline
conditions. Only true retains a candidate. For each incoming row with no
qualifying candidate, `OPTIONAL MATCH` preserves the old bindings and fills
the new ones with NULL, without re-evaluating the condition.
An empty incoming table stays empty.

`n IS NULL`, `e IS NOT NULL`, and `p IS NULL` test the bindings themselves
(§19.5), not their properties or path length. They work in supported
fixed-pattern predicates and scalar projections, including for inherited
bindings in `EXISTS`. A present element with no properties and a present
zero-length path are both non-NULL.

Node and edge inline conditions in these fixed reads also accept uncast
comparisons, compound predicates, explicit casts, direct Boolean conditions,
and truth tests. These operations qualify visible structural candidates
before clause `WHERE` and optional fallback. This does not extend to selective
or quantified paths, or writes; existing quantified group predicates retain
their rules. `XOR`, full static typing and numeric promotion, and aggregates
inside scalar operators are not supported here.

In the same fixed reads, node and edge property maps (§16.3) are shorthand
for AND-combined equality conditions, including on anonymous elements:

```gql
MATCH ({name: $person})-[e:KNOWS {rank: $base + 1}]->(b {active: true})
RETURN e.rank, b.name
```

Map values can use supported scalar expressions and in-scope bindings.
A missing property or NULL operand does not match. Anonymous elements do
not add columns to `RETURN *`. The map applies before the clause `WHERE`
and optional fallback.

## Fixed-pattern EXISTS

In a fixed, non-selective read, `EXISTS` accepts a fixed graph pattern,
optionally preceded by `MATCH`, inside braces or parentheses. It can be
used in clause `WHERE`, input sort keys, and `RETURN` projections, including
a standalone `RETURN`:

```gql
MATCH (a)
RETURN GRAPH_ID(a), EXISTS { MATCH ()-[:KNOWS]->(b) WHERE b.age > a.age } AS has_older_peer
```

The inner match runs on the same graph and respects visibility of both
edges and nodes. Shared element variables must identify the same element.
Shared named paths must have the same ordered nodes and edges, not just
the same endpoints. Neither can rebind a NULL from `OPTIONAL MATCH`.
A matching witness yields true; no witness yields false. When shorthand
contains an inline predicate or clause `WHERE`, it evaluates the inner
match as if followed by `RETURN TRUE`: an earlier witness does not hide a
later predicate error. Inner matches never introduce result bindings or
duplicate outer rows. Adjacent `WHEN EXISTS` arms in fixed requests may
share the plan for either shorthand when the graph patterns differ only
in supported filter literals. Each reached arm still evaluates its own
predicate on visible candidates. `EXISTS` can be a
Boolean operand in comparisons, truth tests, and `CASE` expressions.
An `EXISTS` in an unselected `CASE` arm is not evaluated. `RETURN` evaluates
existence only on rows that survive any input `ORDER BY`/`OFFSET`/`LIMIT`,
including NULL-extended rows from `OPTIONAL MATCH`. A projected existence
result can be used as a grouping or ordering key through its alias.
In fixed ambient `gql.request` reads, the runtime count checks for `OFFSET`
and `LIMIT` inside `EXISTS` follow the same rule. A reached page checks its
counts even on an empty inner table. Static annotation, including parameter
and binding name resolution, still covers unselected arms.

For a wide fixed `EXISTS` inlined into its immediate enclosing packed
scope, or detached from that scope as a compiled-predicate probe, shared
node and edge IDs can stay in packed arrays. Eligible
unqualified chained and single `MATCH` bodies and pattern shorthand seek
by those IDs instead of enumerating local combinations that would fail the
identity check. A qualifier still runs before the late identity check, and
NULL enclosing bindings cannot be rebound.

Input `ORDER BY` can use `EXISTS` directly or inside a scalar expression.
A leading sort uses only inherited bindings, and an inter-`MATCH` sort
cannot see names introduced by later clauses. A sort before `RETURN` sees
the rows retained by preceding pages. A terminal sort after `RETURN`
cannot contain an `EXISTS` subquery directly; project it and order by its
alias instead.

In a fixed, non-selective read, an inline node or edge condition also accepts
`EXISTS` as a predicate, including under `NOT`, `AND`, and `OR`:

```gql
MATCH (a WHERE EXISTS { (a)-[:KNOWS]->() })
RETURN a
```

The condition tests visible structural candidates before clause `WHERE`
and before optional matching fills unmatched bindings with NULL. As in
clause `WHERE`, an inline `EXISTS` can be used inside a scalar expression
such as `CASE`, whose unselected branches are not evaluated.

Fixed ambient requests can compile eligible wide predicates that combine
`EXISTS` with matched-element equality, presence tests, or simple `CASE`
comparands. This also applies to Boolean values in pattern property maps.
The map still compares the computed value with the named property,
including on JSONB compatibility storage. Unreached bodies are resolved
statically but not executed.
Eligible scalar-only filters can use the same evaluation path. Fixed bodies
with a directly projected set function or nested `EXISTS` can share a plan
when their text is identical. Each reached occurrence still checks table
nonemptiness and emits its own warnings.
In an eligible Boolean `CASE`, a run of `WHEN EXISTS` arms that share a
plan can coexist with independent compiled probes in `ELSE`, whether the
shared arms return the same or different values. The first selected result,
including `UNKNOWN`, still stops dispatch.
An element-valued `CASE` retains its typed SQL result and can compile a
Boolean expression inside a selected arm without changing the element it returns.
Both operands of a scalar `NULLIF` can contain a mix of shared and independent
probes. The first operand is evaluated once and retains its type and scale
when the operands are unequal.
Arithmetic and supported string operators can keep their typed SQL
evaluation while using compiled frames for wide conditional operands.
Primary evaluation, NULL short-circuiting, and embedded U+0000 are preserved.
The same mix works in eligible input sort keys, filters, pattern maps, and
element identity tests. A unit set function in the projection of an `EXISTS`
body can use its existing SQL evaluator when its operand is not compilable.
A computed property source can select its matched element using `EXISTS`.
On native typed storage, eligible wide expressions can also select, return,
compare, and read properties from durable node or edge parameters. A
comparison uses the full reference identity, not a graph-local ID. Only a
reached, non-NULL property source is dereferenced; the normal invoker RLS,
edge endpoint visibility, and deleted-referent diagnostics still apply.
Fixed `RETURN` projections can compile wide conditionals over a supplied
reference even without `EXISTS`, including when the working graph uses JSONB
compatibility storage. That does not change how legacy matched elements
are exported.
Per-row `COUNT`, `MIN`, and `MAX` can also consume durable references in
eligible expressions, without reading the referent.
In both storage layouts, per-row `MIN` and `MAX` of matched elements retain
their identity when compared or used as a computed property source.
In JSONB compatibility storage, eligible wide `COALESCE` and searched
`CASE` expressions over these reads preserve the JSONB values rather than
converting them to scalar frames. Each reached lookup still uses the
invoker's row visibility.
Comparisons and `NULLIF` can consume these choices while keeping their
ordinary SQL comparison rules and result types. In an eligible simple `CASE`,
these choices can supply the selector or `WHEN` comparands. The selector is
evaluated once, comparands are tried in source order, and a selected NULL
still ends the search. JSONB containers remain comparable for equality,
but not for ordered comparisons. The JSONB result of a simple `CASE` can
itself be used in a comparison, `COALESCE`, `NULLIF`, or another simple `CASE`.
An eligible `CASE` over these operands can also return a node or edge.
Projection, input ordering, and computed property access retain the element
identity, including when a searched `CASE`, `COALESCE`, or `NULLIF` wraps it.
An ordinary property in the same choice reads the current matched row
without another visibility check. Shared searched `CASE` guards still
select their arm before evaluating its result or the independent `ELSE`.
These choices can also supply a Boolean guard or logical operand. A reached
non-Boolean value still reports `22G03`; short-circuited operands are not cast.
Wide searched `CASE` can also compile independent JSONB guards containing
logical operations, equality, ordering, NULL tests, or `NULLIF`.
Arithmetic and character operators can also consume the JSONB values,
including inside independent wide `WHEN` guards. Conversion happens
at the consuming operator; raw choices and comparisons keep their JSONB
values. Compiled arithmetic preserves the NULL guard over primaries and
the evaluation order of mixed FLOAT and exact products.
In clause `WHERE`, a simple `CASE` can also keep its JSONB selector while
compiling arithmetic in its `WHEN` comparands.
Compiled simple `CASE` can combine `WHEN IS [NOT] [form] NORMALIZED`
with comparison and null tests on the same JSONB selector. Fixed reads
can compile this form in projections, clause and inline predicates, and
input sort keys, including within Boolean operations or `COALESCE`.
A reached normalization test checks the string type (`22G03` on mismatch)
and treats a null selector as unknown. Earlier matches skip later tests.
Scalar-valued simple `CASE` expressions with JSONB selectors can also be
nested in compiled choices or used as operands. When a compiled `CASE` or
`COALESCE` has a JSONB result and mixes raw properties with supported typed
scalars, only the selected typed result is converted to JSONB. Selected
JSONB values, including containers, pass through unchanged.
Wide clause and inline predicates can compile independent tests containing
fixed `EXISTS` bodies together, including inside a correlated `EXISTS`.
Ordinary same-graph element comparisons and NULL tests can share the program
without hydrating element values. Ordering uses graph-local IDs. The tests
still resolve in their own lexical scope and short-circuit in source order.
Sharing a plan does not share its result or the invoker visibility checks
for computed property lookups.
Flat `AND` and `OR` operands containing `EXISTS` also work in fixed `RETURN`
projections, eligible input sort keys, and `CASE` guards in clause and
inline filters and pattern maps. The parser bounds individual operands and
balances each run without changing precedence or the order of three-valued
short-circuit evaluation.
In JSONB compatibility storage, these flat projections can mix `EXISTS`
with unit-table `COUNT`, `MIN`, or `MAX` of a raw property. `COUNT` counts a
non-NULL container, whereas an extremum still requires a scalar. Reached
NULL operands retain the set-function warning.

A braced nested query can also specify its own `RETURN`, either on the unit
input or after a chain of fixed, non-selective `MATCH` and `OPTIONAL MATCH`
clauses. A leading `ORDER BY`/`OFFSET`/`LIMIT` applies to the unit input, not
the matches. Leading sort keys can see inherited bindings but not variables
declared by later clauses. If the leading page removes the unit row, even an
optional match has no input row to extend. An intervening page applies
before the next match. The direct match-block shorthand (`GQ22`) accepts a
sequence of fixed, non-selective `MATCH` and `OPTIONAL MATCH` clauses in braces
or parentheses. Paging requires an explicit `RETURN`. If no visible witness
agrees with the inherited bindings, an optional clause keeps one row and fills
only new bindings with NULL before paging. Shared elements and paths retain
their inherited values outside the declaring
clause. The Boolean tests whether the nested query returns any rows,
not whether a projected value is true or non-NULL. With legacy grouping,
an ungrouped `COUNT(*)` returns one row even if the `MATCH` finds nothing.
Without legacy grouping, it returns no rows in that case. `DISTINCT`
and terminal paging can change the answer. The engine evaluates the explicit
projection before applying the terminal page, so even `LIMIT 0` does not
suppress a projection error. `RETURN *` expands only the columns introduced
by the inner match, not inherited fields. An empty expansion is an error.

In a request, adjacent `WHEN EXISTS` arms can share plans for matching
unit-input bodies that vary only in supported projection literals, including
inside `CASE`, `COALESCE`, and `NULLIF`. The shared plan uses the reached arm's
literals, even after an earlier pattern miss. This requires no grouping or
paging and, if ordered, projected-name sort keys.

Supported inner predicates can reference singleton nodes, edges, and
named full paths in scope outside `EXISTS` but not declared by the current match.
An inner declaration takes precedence inside the inner predicates; matching
the shared identity is a separate condition. Further `EXISTS` predicates
in a clause `WHERE`, input sort, or `RETURN` inherit the names visible at their point of
use, including names from more than one enclosing query. For nested `EXISTS`,
`gql.request` and `gql.flag` use PostgreSQL's stack-depth protection rather
than a fixed 32-level limit. Direct SQL retains the 32-level limit.
When adjacent `WHEN EXISTS` arms share a fixed plan, nested `EXISTS`
predicates can use the current arm's label filters and literals in eligible
pattern maps, filters, and projections. In exact-source sharing, corresponding
label filters can vary in conjunction length or Boolean expression shape.
The same applies to nested `EXISTS`
inside supported scalar expressions within the slot collection limits.
Supported `RETURN` literals include operands of per-row set functions and
operands of reference extrema used as property sources, without explicit
grouping or paging and with only projected-name sort keys if ordered.
Sharing the plan does not share results or warnings, or bypass correlation
or invoker RLS.

Fixed ambient reads in `gql.request` budget embedded `EXISTS` bodies across
the whole generated SQL statement, not per projection column. The request
resolves all bodies before execution and plans each reached detached body
separately. Detached plans receive only the referenced working-row bindings,
including bindings needed by nested probes and NULLs from prior optional
matches. Compiled predicates and projections share input columns across probes
with different captures, but each reached probe runs under the caller's
policies. Skipped bodies are still checked for name and type errors.
Eligible non-aggregate compound input keys also use the bounded compiler
without `EXISTS`, including searched `CASE` and `COALESCE`.
Eligible fixed input sort keys that contain
`EXISTS` can also compile flat `CASE` or `COALESCE` lists, on the initial unit
table, between `MATCH` clauses, or before `RETURN`. They still use the
bindings visible at the sort. When a compilable key selects a matched
singleton element of one kind in the same graph, the evaluator returns the
selected `graphid` directly. Ordering uses that exact ID, not an arm number,
and preserves NULL from an unmatched optional binding. Eligible fixed
`EXISTS` bodies may themselves have input sorts. Exact copies can share the
detached plan, but each reached occurrence evaluates its own sort. Individual
expression and nesting limits remain, as do the ordinary per-key term limit for
keys outside this scope and the ban on nested queries in terminal sort keys.

A single fixed inner pattern may introduce
local named subpaths and co-located node aliases. Each shared node name,
primary or secondary, must match the candidate's graph and ID after local
predicates qualify it. An optional miss null-extends only new names.
Correlation by a named subpath,
co-located aliases in `MATCH` chains, selective and quantified patterns,
graph selection with `USE` (`GQ01`), and other expression contexts remain
unsupported.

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
In `gql.request` and by default in direct SQL queries, supported read `RETURN`
items without `GROUP BY` follow the ISO GQL unit-table rule (§4.8.2, §14.11,
§20.9): each incoming row supplies its bindings and a unit working table.
Thus `MATCH (n) RETURN COUNT(*) AS hits` returns `1` per match, or no rows when
nothing matches. `DISTINCT` and terminal paging apply to these results.
Use `GROUP BY ()` to aggregate the whole input or `GROUP BY key` to aggregate
within partitions. For legacy queries, `SET pg_gql.legacy_return_grouping = on`
opts back into implicit grouping by nonaggregate projections (including
projected horizontal aggregates). With no keys this produces one global
group, even on empty input. This implicit grouping rule does not apply to
`gql.request` (including nested `EXISTS`), `SELECT`, writes, or explicit groups.
Without legacy grouping, a top-level fixed read
evaluates its result even outside the terminal page, including with
`LIMIT 0`. A finite input page immediately
before `RETURN` evaluates the preceding match and input sort keys before
truncating, then evaluates the projections only for retained rows.

With legacy grouping off, `COUNT(DISTINCT expression)` in a fixed,
non-selective `RETURN` compares JSONB-backed scalar operands within each
group and raises `22G04` for incompatible kinds, including before `LIMIT 0`
and in fixed `EXISTS`. `COUNT(ALL expression)` does not compare the values.

In this mode, fixed, non-selective reads also allow set functions inside scalar
`RETURN` expressions, such as `SUM(CAST(n.age AS INTEGER)) + COUNT(*)`. Ordinary
references in the expression see the same incoming row. An unselected `CASE`
arm does not evaluate its set function or emit a null-elimination warning.
In a standalone `gql.request` `RETURN`, unselected `CASE` or `COALESCE`
arms also skip evaluation of compound unit-table aggregate operands.
This also works in fixed braced `EXISTS` queries. Aggregate expressions with
explicit grouping, legacy grouping, or selective or quantified patterns
are not supported.

Direct SQL accepts graph-pattern `EXISTS` shorthand in set-function
operands, such as `MIN(EXISTS { (a)-[:KNOWS]->() })`. The Flagger reports
`PGGQL_AGGREGATE_EXISTS_SHORTHAND`. Under §20.9, `gql.request` rejects
procedure bodies, including expanded shorthand, in a set-function operand
with `42000`, even inside a skipped `CASE` arm. Direct SQL and the Flagger
reject an explicit `EXISTS` query body there with `42601`.

In the same fixed read mode, direct `MIN(n)` and `MAX(e)` projections accept
singleton node and edge references. A non-null operand is returned unchanged
using the graph's SQL snapshot type; each eliminated null reports `01G11`.
They also work in fixed `EXISTS`. In scalar `RETURN` expressions, null tests
and comparisons (including simple `CASE` comparisons) can consume reference
extrema without hydrating properties. The compared references must be of the
same element kind and graph. Multi-row groups and other scalar consumers of
reference extrema are not supported. `RETURN DISTINCT`
deduplicates typed reference extrema by identity and still reports every
eliminated null before deduplication and terminal paging.

```gql
MATCH (a)-[e:KNOWS]->(b)
RETURN GRAPH_ID(b) AS target, COUNT(*) AS visits, SUM(CAST(e.weight AS INTEGER)) AS weight
GROUP BY b, a.region ORDER BY visits DESC, target
```

`COUNT(*)` counts working-table rows; `COUNT([ALL | DISTINCT] expression)` counts
nonnull values. A bare singleton node or edge is counted by identity.
For a bare property in a typed open graph, `DISTINCT` compares stored values
using GQL equality, not the carrier type's SQL ordering.
`COUNT(p)` and `COUNT(ELEMENTS(p))` count matched paths; `DISTINCT` counts
unique ordered path identities. `COUNT(DISTINCT NODES(p))` and
`COUNT(DISTINCT EDGES(p))` deduplicate the corresponding member lists.
A grouping key or count operand alone does
not construct node or edge snapshots. Counts return SQL `bigint`.
`SUM`, `AVG`, `MIN`, and `MAX` take a scalar
expression with optional `ALL` or `DISTINCT`. They ignore nulls and return
null when no nonnull input remains. A vertical set function warns with
SQLSTATE `01G11` for each null operand, before `DISTINCT` if specified.
In fixed unit-table `RETURN` and fixed request input sorts, a constant null
operand warns for each input row where the set function is evaluated,
including the row produced by an unmatched `OPTIONAL MATCH`. `COUNT(*)`,
horizontal aggregates and empty input do not warn. Input sorts with a set
function evaluate the rows before `LIMIT 0`, including the initial unit row.
Top-level terminal paging preserves warnings from the evaluated rows. In
fixed ambient `gql.request` reads, `EXISTS` preserves set-function warnings
for each invocation, even if the inner query does not reference an outer
binding. This includes an invocation while testing a `MATCH` candidate.
An unselected `CASE` arm still does not evaluate the subquery.
Numeric, string, and Boolean operands retain their scalar types when known
from literals or compatible result arms of `CASE` and `COALESCE`. `NULLIF`
uses the type of its first operand. A literal `NULL` or an omitted `ELSE`
does not determine the type, but `UNKNOWN` is a Boolean null (§4.4.4, §21.2).
`MIN(UNKNOWN)` returns a SQL `boolean` null. A vertical `MIN` or `MAX` with a
null-typed operand, such as `MIN(NULL)`, still evaluates the operand before
null elimination. For a `gql.request` `RETURN` item in the fixed ambient
read scope, the operand and result default to nullable `BOOLEAN` (§20.9,
§21.2). The caller can receive SQL NULL as `boolean` or the original `jsonb`;
direct SQL keeps `jsonb`. In fixed request comparisons and simple `CASE`,
an untyped null `MIN` or `MAX` can also take its type from a singleton
node or edge comparand. The set function still evaluates its operand and
reports `01G11`; a typed null such as `MIN(UNKNOWN)` remains Boolean.
`SUM` and `AVG` still require a numeric operand type.
Ordinary literal projections keep their existing SQL representation.
With legacy grouping off, fixed, non-selective reads also accept dynamic
scalar operands in vertical `MIN` and `MAX`, including properties, JSONB
request parameters, and supported `CASE`, `COALESCE`, and `NULLIF` expressions.
Results keep the operand's carrier (`jsonb` or `gql.property_scalar`) without
inferring a type from the rows. The comparison uses the numeric, string, or
Boolean values and raises `22G04` for incomparable values. Containers are
not supported as dynamic extrema. Untyped `SUM` and `AVG` operands still
require a `CAST` where supported.

| Function | SQL input types | SQL result type |
| --- | --- | --- |
| `SUM` | `integer`, `bigint`, `numeric`, `double precision` | `bigint` for `integer`, `double precision` for `double precision`, otherwise `numeric` |
| `AVG` | `integer`, `bigint`, `numeric`, `double precision` | `double precision` for `double precision`, otherwise `numeric` |
| `MIN`, `MAX` | `integer`, `bigint`, `numeric`, `double precision`, `text`, `boolean`; `jsonb` or `gql.property_scalar` for supported dynamic scalar operands | Same as input |

Exact `AVG` divides the exact total without requiring that the total itself
fit in a `numeric` value. For `gql.request`, a known operand scale up to
16,383 gains up to 19 decimal places, with a cap of 16,383. A known operand
scale above 16,383 is inherited by the result's GQL declaration. When the
operand scale is unavailable, the result uses 16,383. The GQL declaration
allows 131,072 integral digits (`ID096`) and governs conditional typing
independently of the rows or values. PostgreSQL `numeric` carries material
results at a scale of at most 16,383.
Direct SQL `AVG` of `numeric` operands preserves at least the largest
retained input scale, including after operand `DISTINCT`. At ordinary scales
it uses PostgreSQL's quotient representation when that does not lose a
nonzero result. Otherwise it adds enough decimal places for the operand
count, capped at 16,383 fractional digits, and rounds once to nearest, with
ties away from zero. A nonzero mean that would round to zero at that limit
raises `22003`. A unit-table average preserves its sole operand's exact
value.

`SUM` of `FLOAT` accumulates the exact binary64 operand values before rounding
the result to binary64. An exact sum outside the finite range raises `22003`
before rounding; an out-of-range intermediate total does not.
In `gql.request`, a `SUM` result outside its declared exact or binary64 range
includes the standard `22003` status description (§4.9.2, §20.9).
Operand errors and direct SQL diagnostics are unchanged.

Boolean extrema use `FALSE < TRUE`. Text extrema use `UCS_BASIC` in UTF-8
regardless of the SQL database's default collation.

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
`GROUP BY` key. The direct SQL extension also accepts one vertical
aggregate over it, such as `SUM(COUNT(e))` or `AVG(SUM(CAST(e.weight AS DECIMAL)))`.
`gql.request` rejects such nesting with `42000`. Use separate statements
such as `RETURN COUNT(e) AS h NEXT RETURN SUM(h) AS total GROUP BY ()`. Each layer has
its own `ALL`/`DISTINCT` and null handling: a zero-hop match contributes
0 for `COUNT(e)` but null for `SUM(CAST(e.weight AS DECIMAL))`. Two
vertical aggregates cannot nest. Path selection and clause `WHERE`
precede horizontal evaluation. Input sort keys run before input paging;
horizontal expressions used for grouping or for the result run after it.
[`gql.execute`](phase_2e_mutations_en.md#grouping-mutation-results) also
supports horizontal results over the original match in staged writes.

## Result pagination

In `gql.query`, `[ORDER BY key [, ...]] [OFFSET count] [LIMIT count]` can appear
between supported [fixed MATCH clauses](#fixed-match-chains), before `RETURN`,
and after `RETURN` and any `GROUP BY`:

- **Before `RETURN`**: page the qualified matches after path selection and
  clause `WHERE`, but before projection, grouping, and `DISTINCT`. Sort keys
  are supported value expressions over MATCH bindings, including horizontal
  aggregates. `RETURN` aliases are not in scope. Fixed, non-selective
  `gql.request` reads also accept outer vertical aggregates on each row.
  In a fixed, non-selective query, a bare node or edge key sorts by referent ID.
  An eligible wide sort of local node and edge properties reads the packed
  bindings directly. It preserves key priority, direction, NULL placement,
  and comparability checks on every key without making each key a SQL column.
  Fixed, non-selective reads also accept consecutive stages before `RETURN`
  and between `MATCH` clauses, including inside `EXISTS`. Each stage sees
  only the rows retained by its predecessor. A stage without `ORDER BY`
  retains the previous stage's order. `gql.request` and `gql.flag` combine
  successive unpaged sorts on typed literals where every row is a peer,
  and successive unpaged fixed-match sorts on the same plain property with
  the same direction and NULL placement. Syntax checks and flag reports
  still cover each written sort. After consecutive fixed-match input sorts,
  an invalid continuation, such as a stray token, misplaced `WHERE`, or
  premature `SESSION CLOSE`, fails with `42000` and status detail, including
  inside explicit `EXISTS` queries. Recognized optional forms such as
  `FINISH` still report `0A000` in this position. Fixed, non-selective requests
  annotate long sequences before execution, including in `EXISTS`.
  Unit-table batches run at most 32 stages at a time; after `MATCH`, sequences
  with more than 64 retained stages run at most 16 at a time, carrying the
  working bindings and the current ordinal in a spillable table. This also
  applies between `MATCH` clauses and before grouped `RETURN`. Nested batches
  use the current outer bindings and run only when the `EXISTS` is reached.
  Direct SQL does not reduce stages or use these batches and retains its
  64-stage limit.
  Successive stages are not supported after `RETURN`.
- **After `RETURN`**: page the final results. Sort keys can be projected
  expressions or their GQL `AS` aliases, not SQL output column names.
  Without `RETURN DISTINCT`, ungrouped reads can also sort by expressions
  over MATCH bindings, including horizontal aggregates. Grouped reads can sort
  by unprojected grouping keys or vertical aggregates. With legacy grouping off,
  a sort aggregate requires explicit grouping or an aggregate in `RETURN`
  (Cor. 1:2026, §14.10). A horizontal aggregate sorts individual matches rather
  than grouping them. A sort on a conditional element reference's property
  uses the specified property, even if a different property of that same
  reference is projected. Requests do not reuse a projected value or earlier
  key when parentheses change the scope of NULL propagation in arithmetic or
  concatenation, or when exact literals have different scales (`1` versus
  `1.0`). Different scales can raise an arithmetic error even though the
  numbers themselves compare equal (§20.21, §20.23).
  In a `gql.request` read, repeated keys naming the same projected column
  retain its first direction and null placement. The planner also retains
  one later occurrence for the scalar comparability check described below.
  Flagger still sees every written key.

Sort keys do not add output columns. Each key accepts `ASC`/`ASCENDING` or
`DESC`/`DESCENDING` and `NULLS FIRST` or `NULLS LAST` (`GA03`).
Ascending defaults to nulls last, descending to nulls first (`IS001`).
With legacy grouping off, fixed, non-selective `RETURN` queries compare
numbers by value, strings in `UCS_BASIC` order, and `FALSE` before `TRUE`
in all three positions. Comparing incompatible non-null scalar keys raises
`22G04`, even when a following page returns no rows. In `gql.request`, each
later dynamic scalar key is checked on the current rows even when earlier
keys already determine their order. Direct SQL retains its previous
lexicographic comparison behavior. This does not change PostgreSQL JSONB
ordering, the extension's ordering of two JSON containers, or scalar
ordering in quantified reads, `SELECT`, or writes.

In the same fixed read scope, `RETURN DISTINCT` checks each JSONB-backed or
typed open-property result column for scalar comparability. An earlier key
that differs, or an intervening null, does not mask incompatible non-null
values. They raise `22G04` even without `ORDER BY`, before `LIMIT 0`, and in
fixed `EXISTS` queries. JSON arrays and objects still compare with each other
as an extension. Without `ORDER BY` no result order is guaranteed.

`SKIP` is a synonym for `OFFSET`. Counts are
unsigned decimal, hexadecimal (`0x`), octal (`0o`), or binary (`0b`) integer
literals with optional digit separators (`_`), or named parameters containing
exact numbers with scale zero: a JSONB number with PostgreSQL scale zero, or
a typed `INTEGER`. The maximum is `9223372036854775807` (`ID062`). A bound
NULL raises `22004`; a negative scale-zero parameter raises `22G02`.
A parameter of the wrong type or with nonzero scale, or any count above the
maximum, raises `22G03` (§20.3). An unbound parameter name still raises `42000`.
String parameters used as counts fail the type check regardless of length;
the string length limit still applies when used as a string value.
In fixed, non-selective ambient reads, annotation errors such as an undefined
binding or missing working graph take precedence over these count errors
(§4.7.3). This applies to leading, input, and terminal pages, including in
fixed ambient `EXISTS`.
An input `LIMIT 0` passes no matches to `RETURN`; a global `COUNT(*)` still
returns zero, while a per-row `COUNT(*)` has no rows to evaluate.

```gql
MATCH (n) ORDER BY n.age DESC NULLS LAST, GRAPH_ID(n) LIMIT $"size"
RETURN GRAPH_ID(n) AS id ORDER BY id
```

To rank targets by frequency but return only their IDs:

```gql
MATCH ()-[:KNOWS]->(b)
RETURN GRAPH_ID(b) AS id GROUP BY b ORDER BY COUNT(*) DESC, id LIMIT $"size"
```

Without a terminal `ORDER BY`, an ungrouped `RETURN` without `DISTINCT` preserves
input ordering for paging. Without an effective order, or among tied rows, page
membership is unspecified. Use an outer SQL `ORDER BY` to guarantee SQL output order.
`max_rows` applies to the final results; paging does not bypass `max_states`.
Strict casts in `RETURN` and terminal keys use only the matches passed to `RETURN`;
on quantified reads, a terminal page does not suppress those casts.

[`gql.execute`](phase_2e_mutations_en.md#pagination) accepts the same paging
syntax after `MATCH` and its optional `WHERE`, before the write clause, and
after `RETURN`. A terminal page does not change what is written. Writes
require terminal sort keys to be projected expressions or their `AS` aliases.

## Parameters and types

`SESSION_USER` is a character string (§20.3, `ID061`), returned as SQL
`text`. It reads PostgreSQL's session authorization identifier at each
invocation, so `SET SESSION AUTHORIZATION` changes it but `SET ROLE` does
not. Privilege checks and row policies still use the effective SQL role.

Parameters are an object with named keys, not positional SQL arguments.
A reference to a missing key reports `42000` before execution, even in an
unevaluated expression (§4.7.3, §22.1). Unused keys are permitted. JSON
null is a supplied binding and becomes SQL NULL. Parameter values are
bound, never interpolated.

For lossless scalar input, use `gql.query_typed(p_graph, p_query, p_parameters[, p_max_rows, p_max_states])`.
It takes a one-dimensional `gql.parameter[]` of `(name text, value
gql.property_scalar)` pairs instead of a JSONB object. Names match the exact
decoded parameter name. Duplicate names, names outside the decoded identifier
repertoire, and missing referenced names are errors; a NULL value is a bound
GQL null. A bare typed parameter projects
as SQL `boolean`, `integer`, `numeric`, `double precision`, or `gql.property_scalar`
for a string, even if the string has no U+0000. As with `gql.query`, a NULL
graph runs a query without an initial working graph.

```sql
SELECT s.utf8
FROM gql.query_typed(NULL, 'RETURN $payload AS payload', ARRAY[
    ROW('payload', gql.pack_property_scalar(decode('410042', 'hex')))::gql.parameter
]) AS q(payload gql.property_scalar)
CROSS JOIN LATERAL gql.unpack_property_scalar(q.payload) AS s;
```

Typed input uses the existing read expression support; it does not add
operations for framed strings in JSONB-only contexts. JSON objects and
arrays, and named mutation parameters, use the JSONB API.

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

## Request sessions

For reads, `gql.request(p_query[, p_parameters, p_max_rows, p_max_states])` uses
the SQL record result and lossless `gql.parameter[]` inputs of
`gql.query_typed`, but takes no graph argument. Set the home graph as an
administrator:

```sql
ALTER ROLE analyst SET pg_gql.home_graph TO 'people';
-- Run as the session authorization role analyst, not merely with SET ROLE.
SELECT id FROM gql.request('MATCH (n) RETURN GRAPH_ID(n) AS id') AS t(id gql.graphid);
```

For an exact numeric parameter, use `gql.pack_exact_scalar(numeric)` or `gql.pack_property_scalar(numeric)` as the
value in a `gql.parameter` pair. A request preserves the value and scale,
without narrowing it to regular `INTEGER` or converting it to `FLOAT`.
This carrier is accepted by `gql.request`, `gql.query_typed`, and stored
property maps (`gql.property_map`) (§20.4, §22.1).

Use `gql.pack_null_parameter(declared_type, exact_scale)` for a NULL with
an explicit declared type. Pass a SQL `regtype`: `boolean`, `integer`,
`double precision`, `text` (GQL `STRING`), `numeric`, `gql.node_reference`,
or `gql.edge_reference`. The optional exact
scale defaults to 0; only `numeric` allows a nonzero scale, up to 16,383.
For example, `ROW('amount', gql.pack_null_parameter('numeric', 4))::gql.parameter`
binds a NULL exact number with scale 4. The declaration applies to every
reference to that parameter. When a plain SQL NULL overrides
a saved scalar of the same name, `gql.request` uses the saved type for
all references, including the scale of an exact number. The saved value
is unchanged. Without a saved declaration each use can still take a contextual type.
Use a typed NULL frame to supply one declared type per parameter.
These frames are available for request parameters.

For an element in a `native-typed-v3` graph, bind
`gql.pack_node_reference(graph_name, id)` or `gql.pack_edge_reference(graph_name, id)`
in a `gql.parameter` value. These constructors require graph read privileges
and a row visible to the effective SQL role. A reference can be copied through
a projection of type `gql.node_reference` or `gql.edge_reference`, for example:

```sql
SELECT ref FROM gql.request('RETURN $person AS ref',
    ARRAY[ROW('person', gql.pack_node_reference('people', '1'))::gql.parameter])
    AS t(ref gql.node_reference);
```

The value identifies a row incarnation in its database, not a snapshot or
an authorization token. Copying or comparing supplied references does not
access the row. `$person.name` reads the current visible row in the request
snapshot and returns a lossless `gql.property_scalar`. Deletion, same-ID
reinsertion, or graph replacement invalidates the old reference; accessing
its referent raises `22G11` when its deletion is observable. Issuing or
dereferencing an edge reference requires the edge and both endpoints to be
visible, just like `MATCH`. If no visible row is found and RLS applies to the
referent or an edge endpoint, access reports `42000` without distinguishing
an absent row from a hidden one.
Fixed `gql.request` reads can compare supplied references with singleton
`MATCH` bindings from `native-typed-v3`, including in correlated `EXISTS`.
The supplied reference can be from another graph in the same database.
Equal graph-local IDs do not make those references equal, and `DISTINCT`
preserves the two identities. A property read through either reference
still requires the current role's access to its graph.
To return a reference instead of a snapshot, declare the corresponding
SQL result column as `gql.node_reference` or `gql.edge_reference`. This works
for singleton bindings in `RETURN` or `RETURN *`, and for `CASE`, `COALESCE`,
`NULLIF`, and unit-table `MIN`/`MAX` that select those bindings. The SQL
column type does not turn an otherwise untyped GQL `NULL` into a reference.
You can mix snapshot and reference columns in one result.

```sql
SELECT ref FROM gql.request(
    'MATCH (n:Person) RETURN MIN(COALESCE(n, NULL)) AS ref ORDER BY ref')
    AS t(ref gql.node_reference);
```

An unmatched `OPTIONAL MATCH` binding contributes a typed NULL. This
alternate SQL result format applies to fixed, ungrouped `gql.request`
reads of `native-typed-v3` elements, not to the direct SQL query APIs,
optional `SELECT`, or quantified bindings.

The first request on a PostgreSQL connection initializes the session
(§4.5.2.2, §4.7.3). The SQL session authorization role is its principal.
The catalog has a fixed root home schema. The role's database-specific home
graph setting overrides its global setting; a plain `SET` does not change
the association. An unset, empty, or nonexistent home graph leaves the
initial graph unset. The session keeps the initial graph by identity, not
name; changing the setting or replacing the graph does not rebind it.
An ambient pattern with no configured working graph raises `42000`. If the
session's graph has been dropped or replaced, accessing that reference raises
`22G11` with its standard status description (§4.4.4, §4.9.2). Rolling back
the drop restores access to the original graph. Graph-independent requests
still work, including `SESSION CLOSE` to pick up the replacement on the next
request.
Each graph access checks privileges and RLS using the effective SQL role.
For reads through `gql.request`, denial of graph schema `USAGE` or table
`SELECT` on graph metadata, nodes, or edges reports `42000`
(§4.2.4.2, §4.7.3), with the status description in `DETAIL` (§4.9.2) and
the missing privilege in `HINT`. Direct SQL queries retain `42501`. This
does not change RLS visibility or the PostgreSQL privileges needed to call the SQL API.

The client uses a dedicated PostgreSQL connection per GQL session. A change
in SQL session authorization between requests starts a new session; `SET ROLE`
does not. The session time zone displacement defaults to `+00:00` (`ID048`),
independent of PostgreSQL's `TimeZone`. The read-only SQL function
`gql.session_time_zone_displacement()` inspects the current authorization's
session without starting one; it returns SQL `NULL` before the first request
and after `SESSION CLOSE`. `SESSION SET TIME ZONE '+09:00'` changes the displacement.
`SESSION RESET TIME ZONE` restores the default. The session dictionary
starts empty (`ID049`). Values stored with `SESSION SET` persist until reset
or close. Explicit request arguments apply to one request.

Each `RETURN` item in a request needs an `AS` alias unless it is a bare
binding reference (§14.11). This also applies inside `EXISTS` and to
parenthesized references. A missing alias reports `42000` with its standard
description in `DETAIL`. Direct SQL still accepts the unnamed-item
extension, which `gql.flag` reports as `PGGQL_UNNAMED_RETURN_ITEM`.

For an ambient request without `GROUP BY`, a terminal `ORDER BY` after
`RETURN DISTINCT` or a `RETURN` containing an aggregate can reference only
result aliases outside aggregate operands (§14.10). An aggregate sort key
requires a `RETURN` aggregate or `GROUP BY`. An explicit nested query
in an `EXISTS` sort expression is also rejected. These errors report
`42000` with its status description before paging. In the alias-only
scope, expressions over renamed or computed aliases are not supported;
use the alias as the whole key. Direct SQL retains its previous behavior
and diagnostics.

Requests report `42000` for an aggregate inside another aggregate,
including a horizontal inner aggregate (§20.9). An aggregate directly
inside an ordinary value expression must refer to exactly one group
variable (§20.1 SR 7). For example, `RETURN SUM(1)+2 AS v` succeeds.
`RETURN (SUM(1)+2) AS v` and `RETURN COALESCE(SUM(1),0) AS v` report
`42000` by default. This also applies to SELECT, unselected branches
and empty inputs. To separate the operations, use
`RETURN SUM(1) AS s NEXT RETURN COALESCE(s,0) AS v`.

For legacy read projections and final sort keys, use
`SET LOCAL pg_gql.legacy_vertical_subexpressions = on` in a transaction.
It defaults to off. Restrictions on `COUNT(*)`, nested aggregates,
predicates, input keys and write values remain in effect. Direct
`gql.query` keeps its existing extensions.

For fixed ambient reads, a recognized aggregate in ordinary `WHERE`,
an inline predicate, or a `MATCH` property map without a group variable
reports `42000` with its status description (§4.7.3, §16.3, §20.1).
This check also applies inside fixed `EXISTS`, on empty input, and in
unselected branches. A request rejects `COUNT(*)` in ordinary expressions,
including inline conditions (§20.9).

In `gql.request`, each input `ORDER BY` key is an aggregating value expression
in a fixed, non-selective read. A vertical aggregate such as `COUNT(*)` or
`MIN(n.score)` uses a separate unit table for each row being sorted and can
appear inside arithmetic or a Boolean condition (§14.9, §16.17). This is
independent of how the final `RETURN` groups rows. An aggregate inside a
separate ordinary value expression, such as a cast operand, value parentheses,
or a `CASE` result arm, remains subject to the ordinary-expression rules,
as it is in `RETURN`. Supported horizontal aggregates and the direct SQL
behavior are unchanged.

Input sort keys also retain their numeric operand requirements before any
rows are read, including leading sorts and sorts between packed MATCH stages.
For example, `ORDER BY -NULL` and `ORDER BY 1, -NULL` report `42000`, even on
empty input; ordering supplies no numeric type to the signed NULL. Bare
`ORDER BY NULL` and numeric-context keys such as `ORDER BY (-NULL) + 1e0`
remain valid. The same check applies to local CASE and COALESCE operands.

Requests also reject an `EXISTS` in an aggregate operand or in a terminal
sort key with `42000`, including graph-pattern and direct `MATCH`-block shorthand:
both rewrite to a nested query (§14.10, §19.4, §20.9). `EXISTS` in an input sort
key and aggregates defined inside an otherwise valid nested query are unaffected.
Direct SQL still accepts the shorthand as an aggregate operand.

For terminal reads, a sort expression containing an aggregate requires
`GROUP BY` or an aggregate in `RETURN`. `gql.request` applies the ordinary
`COUNT(*)` restriction to the key as a synthesized `RETURN` item (§14.10,
§20.9): `ORDER BY (COUNT(*))` is invalid, but the parentheses in
`ORDER BY (COUNT(*) = 1)` only group a Boolean expression. Valid compound
aggregate keys such as the latter still report `0A000`; bare aggregate keys
retain their previous execution support.

An explicit inline `WHERE` on a node or edge in a request must declare an
element variable (§16.7). Anonymous property maps still work. Direct SQL
retains anonymous inline `WHERE`, reported by `gql.flag`.

In ambient reads with fixed patterns and no path selection, statically typed
Boolean, text, `INTEGER`, and exact numeric expressions normally carried as JSONB
can also be declared with their native SQL type. For example:
`SELECT * FROM gql.request('RETURN TRUE AS flag') AS t(flag boolean)`.
The original `jsonb` declaration still works. The SQL record declaration does
not determine the GQL type. When a `RETURN` item has no contextual type,
a bare or parenthesized `NULL` or a valid null-only conditional such as
`CASE WHEN TRUE THEN (NULL) END` defaults to nullable `BOOLEAN` (§4.12.6,
§21.2). It can be received as SQL `boolean` or `jsonb` in this scope. The
fallback does not affect a conditional whose result expressions supply a type,
nor does it affect contextual `NULL` operands, dynamic properties, lossless
framed strings, or the direct SQL query APIs.

The same entry point accepts the graph catalog statements supported by
[`gql.execute_ddl`](phase_2_graph_ddl_en.md), including consecutive `CREATE`
and `DROP` clauses. Submit them as `SELECT gql.request('CREATE GRAPH scratch ANY')`
without a SQL column definition list. A catalog request returns no rows
(§12.1); warnings and errors use PostgreSQL diagnostics. It requires
`EXECUTE` on `gql.execute_ddl` and checks catalog privileges as the effective
role. Session initialization precedes catalog changes: creating a previously
absent home graph does not set the working graph for that session.

`SELECT gql.request('SESSION CLOSE')` ends the logical GQL session without
disconnecting PostgreSQL (§6, §7.3, §4.7.3). `SESSION CLOSE` can also follow
a supported read or catalog program, without an intervening semicolon.
The preceding activity still runs and can warn or fail, but a successful
close omits its result, so do not provide a SQL column definition list.
A failed request does not close the session. The next request initializes
the home graph, default parameters, and default time zone on the same connection. Closing
does not commit or roll back the caller's SQL transaction. Direct SQL query
and DDL APIs do not execute session commands.

For the supported programs, `gql.request` sends the primary completion status
as a PostgreSQL `NOTICE` with message `GQL request completion` and the
GQLSTATUS in the SQLSTATE field (IW007, §4.8.4–§4.9). A populated binding
table reports `00000`, an empty binding table `02000`, and an omitted
catalog or session close result `00001`. A GQL warning from the request takes
precedence over `00000` or `00001`, but not over `02000`. Request warnings are sent separately as
PostgreSQL `WARNING`s (IA002), with the original message and standard English
status description in `DETAIL`. Warnings from direct SQL calls stay unchanged.
`NULLIF` and `COALESCE` may reuse the first operand's value in the predicate and
the selected result. Two written occurrences in a searched `CASE` can therefore
emit an additional instance of the same warning. The primary completion status
is the same in this case (§4.9.2 IA002, §4.9.3 UA002, §5.3.2.4, §20.7 SR 1).
A failed request sends the PostgreSQL error instead of
a completion notice. The first line of `DETAIL` distinguishes `Result: binding table`,
`Result: empty binding table`, and `Result: omitted` even if a warning is primary.
The second line, `Status: …`, gives the primary condition's standard English
description (§4.9.2), such as `note: no data`.
Clients should execute one request per SQL statement and allow `NOTICE`
messages (`client_min_messages = notice`); `psql` can show the status code with
`\set VERBOSITY sqlstate`. The notice describes request execution, not a commit of the
surrounding SQL transaction. The GQL-declared result type is not exposed
to the client (IA001); the caller's column definitions describe SQL carriers.

On PostgreSQL 18.7, 32 public request cases across both storage layouts
matched the expected result values, result kinds, status codes and
descriptions, and warning counts and order. The cases include an empty
`EXISTS` body, warnings in short and compiled nested reads, `02000` taking
precedence over a warning, a reached exception after a warning, static
validation of a skipped body, and catalog result omission. This is not a
full inventory of required diagnostics.

Another 48 public requests on PostgreSQL 18.7 (24 exactly 2 MiB) checked
annotation and reached operands in both layouts, with no Flagger reports.
Missing parameters reported `42000` with its standard description even
on empty input or in a skipped arm or nested query (§4.7.3, §22.1). An
explicitly supplied typed NULL was accepted, an absent open property read
as NULL, and an untyped projected NULL used the `IA014` choice rather than
`42001`. Case-distinct and visually similar parameter names resolved
independently (`IW014`/`IW023`), without `42004`. The `42002` diagnostic
record rule specifies how to describe that subclass, not when to raise it
for an unbound name.

For the `GC04` + `GG01` minimum audit, distinguish the result-length
exception `22001` from `01004`, whose §20.8 triggers are casts (`GA05`).
The `22027` length check in §20.24 can fail only for an explicitly supplied
trim string (`GF06`); core `TRIM(value)` defaults to U+0020. Multi-character
trim (`GF05`) has separate rules. In the 48 cases above, implicit trim
removed spaces but preserved tabs, rejected a reached numeric operand
with `22G03` and its description, and did not evaluate a skipped operand.
The `2201E` and `2201F` rules apply to logarithm and power (`GF03`).
The `25G01` start-transaction check uses `GT01`; the `25G02` check requires
data-modifying procedures (`GD01`) in addition to catalog procedures.
Supported data-modifying statements (`INSERT`, `SET`, `REMOVE`, `DELETE`) on
JSONB graphs also run through `gql.request`, reporting `Result: omitted`
(`00001`) when ending in `FINISH` or without `RETURN`, `Result: binding table`
(`00000`) or `Result: empty binding table` (`02000`) with `RETURN`, and `25G03`
with its status description in a read-only SQL transaction.
The `25G04` check concerns a change between explicit `USE` graphs (§9.2),
not two ambient requests in a SQL transaction.

§4.2.3.2 permits detection of transport loss and specifies distinct
conditions when detected during a GQL statement (`40003`) or a GQL commit
command (`08007`). The SQL bridge does not supply a GQL-aware client that
maps connection loss to these conditions. With PostgreSQL 18.7 and libpq,
severing the local socket during a blocked public read or a blocked SQL
`COMMIT` produced a fatal libpq result with no server SQLSTATE in both
storage layouts. Before the lost commit response, the catalog request
had already sent `00001`; a separate connection later observed that the
transaction committed. Neither the notice nor the transport error tells
the disconnected client the commit outcome. SQL `COMMIT` is not the GQL
commit command, and the GQL command conditions `2D000` and class `40`
(§8.3–§8.4) are separate from PostgreSQL transaction errors.

Both catalog and read requests participate in the caller's PostgreSQL
transaction. Outside an explicit SQL transaction, PostgreSQL handles the
statement's implicit transaction. Use SQL `BEGIN` with the desired transaction
characteristics and SQL `COMMIT` or `ROLLBACK` to group requests and determine
whether their catalog changes persist; GQL transaction commands are not
implemented. A single request does not commit the caller's transaction.

Lexical and grammatical errors identified by the supported parsers
use `42000` for requests (§4.7.3), including invalid UTF-8 source characters,
unexpected tokens after a complete read, a set operation without a
right-hand query, and unrecognized scalar calls. A reserved word does not
make a call recognizable: for example, `MATCH(1)` and `INTEGER(2)` are
syntax errors even inside a skipped `CASE` arm. Misplaced operators where
a scalar operand is required, as in `1 + * 2`, also report `42000`.
An optional trailing semicolon ends the request; it
cannot separate a read from another clause or `SESSION CLOSE`.
Recognizable but unsupported syntax, such as `ABS`, query conjunctions,
`NEXT` between reads, and transaction commands, still reports `0A000`.
Joining a catalog modification to another statement with `NEXT` is invalid
and reports `42000` (§9.2). Direct SQL also retains `0A000` for unrecognized
scalar calls. The parser includes the
standard English status description for `42000`, `22001`, and `22003` in
`DETAIL`, preserving the source position. This includes overlength literals
with or without U+0000. Request reads of JSONB properties also include the
description for string length violations (`22001`) and out-of-range property
casts (`22003`). Read-only catalog requests include the description
for `25G03`. Request page-count errors (`22004`, `22G02`, `22G03`) and
dynamic operand type mismatches (`22G03`) in supported JSONB and typed graph
expressions also include the description.
For fixed ambient reads, annotation errors still take precedence over
invalid page counts. Recognized unsupported constructs, such as raw strings
and query conjunctions, remain unsupported. Direct SQL query calls and
explicit casts keep their existing diagnostics.
In fixed, non-selective ambient `MATCH` chains and correlated `EXISTS`, a
shared binding declared as both a node and an edge is rejected with `42000`
before matching, even with no incoming rows (§4.7.3, §16.3, §22.13).
The same applies to a nested overlap between a path and an element.
Fixed ambient requests also report `42000` for equality and ordering
comparisons between statically known node and edge reference operands
or between a known singleton element reference and a known Boolean, string,
or numeric operand (§4.4.4, §22.13–§22.14). The check treats `SUM` and `AVG`
results as numeric (§20.9), including in input sort keys. It also checks
implicit comparisons in simple `CASE` and `NULLIF`. All these checks run
even with no incoming rows. Untyped `NULL`
does not determine an operand type; this check does not infer a type for
dynamic properties. Same-kind reference comparisons and direct SQL
diagnostics are unchanged.
In the same scope, a known singleton element reference used where a Boolean,
number, or string is required reports `42000` before evaluation. This includes
`WHERE`, truth tests, searched `CASE`, arithmetic, string functions, and
`SUM`/`AVG`. Reference null tests and direct SQL diagnostics are unchanged.
Conversely, using a statically known scalar as the source of a property
reference also reports `42000` (§20.11), even in an unused branch or on empty
input. This check does not infer a type for a dynamic property source.
For fixed ambient projections and supported property and comparison
expressions, `CASE` and `COALESCE` also report `42000` for incompatible known
element result types (§22.19). This covers node and edge arms or an element
and a built-in scalar arm, not an element and untyped `NULL`.
These operand and conditional-result errors include the `42000` status
description in `DETAIL` (§4.9.2). This also applies to static type errors for
the supported scalar operators and nonnumeric `SUM`/`AVG` operands.
The same description accompanies `42000` annotation errors for a missing
working graph, unresolved or out-of-scope bindings, incompatible shared
bindings, and `RETURN *` with no named input columns. Direct SQL keeps its
original diagnostics.
`gql.request` supports [selected session commands and graph writes](phase_2_features_en.md#execution-scope).
Send settings separately from queries and writes. Use PostgreSQL for
transaction control. `gql.query(NULL, …)` leaves the working graph unset.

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
| Query and request text | At most 2 MiB before detoasting, including catalog requests consisting of open-graph creates and graph drops. Direct `gql.execute_ddl` and other catalog forms retain the 64 KiB limit. |
| Parameter map | At most 1048576 bytes of uncompressed JSONB payload, excluding the varlena header |
| Projections | The direct SQL API supports 64 columns. Fixed, non-selective read requests allow up to 1,664 SQL targets including private columns, with up to 1,600 columns in a PostgreSQL column definition list. Fixed ambient `RETURN` in `gql.request` and `gql.flag` applies the 512-scalar-term parse budget to each item separately, including inside `EXISTS`. Flat `COALESCE` arguments, successive `WHEN` arms, and comma-separated simple `WHEN` alternatives do not share that parse budget; individual expressions and actual nesting remain bounded. Execution removes redundant stable parts and can compile scalar spans around `EXISTS` in `COALESCE` and searched or simple `CASE`, including within one simple `WHEN` and in eligible element-returning `CASE` expressions. Adjacent `WHEN EXISTS` arms can share plans for shorthand fixed patterns with compatible label and property-map positions, eligible fixed bodies with varying map keys and supported property-map, clause or inline `WHERE`, or `RETURN` literals, or unpaged unit-table bodies with matching projection counts and compatible literal, arithmetic, and character expressions. Whole binary decimal-integer projections in those unit-table bodies can vary by tree. In fixed matches, varying `RETURN` literals can be whole items or operands of supported arithmetic, character and conditional expressions; this requires no grouping or paging and, if ordered, projected-name sort keys. Supported literals are exact numeric, `FLOAT`, Boolean, or strings, with and without U+0000 treated separately; corresponding kinds must match, as must exact numeric projection scales. Eligible projections evaluate the `THEN` of the first matching arm, even if results differ; reached conditions use their own operands and run in order under invoker RLS. Parts that still need separate SQL are subject to the execution budget. Fixed, ungrouped requests that would need more than 256 staged columns evaluate private `RETURN` operands at use on qualified rows. Direct SQL retains its shared term and staging limits. |
| Filters | Fixed ambient `gql.request` reads and `gql.flag` do not impose an aggregate atom count on `MATCH` predicates and property maps, including nested `EXISTS`. The scalar term limit applies separately to each predicate atom and each map value; flat `COALESCE` arguments, successive `WHEN` arms, and comma-separated simple `WHEN` alternatives do not share that budget. Direct SQL retains the 256-atom fixed-read limit and its scalar term limit. `SELECT`, quantified and selective reads, and writes retain the 32-filter limit for their subtrees. Source size and nesting limits still apply. |
| Output | `max_rows` must be 1..1000000; an extra row after GQL pagination raises `54000`, never silently truncates |
| Materialization | SPI fetches at most 128 rows per batch; the result tuplestore spills under `work_mem` |

In fixed `RETURN`, long flat addition and subtraction prefixes
of plain decimal integer literals of at most 19 digits each, optionally
signed, are folded before the term limit. This also applies inside parenthesized
factors, conditional expressions, set-function operands, and nested `RETURN`.
A shared `EXISTS` plan binds each body's own folded value. This also covers
leading integer products and integer products on the right of addition or
subtraction. The collapsed factors must be plain signed or unsigned decimal
integers of at most nine digits, with all intermediate magnitudes fitting
`int64`. A leading product keeps its first factor separately, with up to 19
digits. A leading literal chain of divisions by `1` or `-1` also keeps its
first factor and collapses the signed divisors into one division.
A leading exact zero permits folding a product of the supported integer
factors even if their separate product would exceed the folding bound.
An additive right operand can mix multiplication and division of the
nine-digit factors if all intermediate quotients are integral and no
divisor is zero. A fractional final quotient is rounded at scale 1000
before summing, and integral quotients still contribute that scale.
Outside nested `EXISTS`, a leading request parameter or direct matched
property can be followed by repeated multiplication by `1` or `-1`, or
repeated division by `1` or `-1`. Each prefix collapses to one operation.
The same initial values can be followed by wide additive sequences of
optionally signed integer terms of up to nine digits, or products or
quotients whose final magnitude fits `int32` and whose divisions are
integral. These terms are evaluated in their original order, not folded
into the leading operand. A run of additive right terms can capture up to 255
distinct simple terms within the shared scalar budget, mixing request parameters,
direct matched properties, and plain unsigned decimal integers of up to 19
digits. Either part of a property reference can use a bare, backtick-delimited,
or double-quoted name, with the usual escape rules. A double-quoted string
without a property lookup is not captured as a property. Each term may contain
up to 255 such factors joined by multiplication
or division, subject to the shared scalar term budget for the distinct terms.
The first and subsequent factors can carry a unary sign, and individual
primaries can be parenthesized. A sign applied to a parenthesized primary
does not move into that primary. Subtraction still requires a separator
before the unary minus of a single negative factor.
Parenthesized expressions joining supported decimal integers with `+`, `-`,
or `*` can also be captured as factors, as can scientific literals without
a decimal point. The integer fast paths count Unicode decimal digits rather
than source bytes and preserve source positions.
Each captured term led by an unsigned parameter can include multiplication
by any number of `1` or `-1` factors. Each additive operator uses its input
and the resulting sign in source order. A null captured term suppresses
evaluation of its left expression, but not unary signs or other operators
in later right terms. Captured legacy
JSONB properties are converted only when their arithmetic operation is
reached, even in short sums.
A long product with a simple parameter, matched property, integer, or
scientific literal seed can similarly capture up to 255 distinct simple factors
within that budget.
It applies unary signs, multiplications and divisions in order after the
entire term's null check, preserving intermediate rounding, scale, and
reached errors. Its last factor can be a parenthesized expression containing
division of bounded decimal integers, evaluated independently of that check.
The limits for other operand shapes and direct SQL are unchanged.

The whole result is materialized before SQL consumes it. Batches bound row
counts, not datum bytes, physical I/O or latency; PostgreSQL datum/allocation,
temporary-file, memory and `statement_timeout` limits still apply. Outer SQL
LIMIT does not bypass the row bound. Blocking locks and execution are
cancellable, and normal PostgreSQL error/subtransaction cleanup applies.

An undefined or out-of-scope binding in a fixed, non-selective ambient read
reports `42000` (§4.7.3, §20.12), including in nested `EXISTS` and input sort
keys. Other binding resolution paths can still report `42703`.
The same fixed reads reject a variable declared as both a node and an edge
in the same graph pattern with `42000` (§16.4), including across comma-separated
paths. This does not change binding conflicts between separate patterns in
different clauses or query scopes.
For `gql.request`, supported Boolean, arithmetic, string, and slice-length
operand checks distinguish static type mismatches (`42000`) from wrong
runtime operand types (`22G03`). Detected static scalar comparison and
conditional result incompatibilities also report `42000`, distinct from
runtime incomparability (`22G04`). Direct SQL read calls retain `42804` for
these static mismatches; explicit casts and SQL result-shape errors are unchanged.
Other syntax errors can use `42601`, unsupported constructs generally use
`0A000`, type/shape mismatch `42804`, missing referenced parameters `42000`,
invalid parameter input `22023`, numeric overflow `22003`, null arguments
`22004` and explicit resource ceilings `54000`. Native PostgreSQL
ACL/RLS, cancellation and temporary-file errors propagate unchanged.

Acceptance covers directions, duplicate edges/self-loops, parameters, nulls,
result typing, injection rejection, exact query/count/row boundaries, cursor
batches, actual spill and cleanup after resource errors, invoker ACL/RLS,
outer-statement visibility, READ COMMITTED and old snapshots across VACUUM.
TAP adds lock cancellation/reuse and toasted-property reads at logical WAL
level. This is feature-specific acceptance, not ISO certification, production
scale validation, or completion of Phase 2.
