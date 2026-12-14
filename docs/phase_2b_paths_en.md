# Phase 2b: Quantified Endpoint Matching

**Status:** An experimental extension to the [Phase 2a frontend](phase_2a_query_en.md),
not full GQL path support or an ISO GQL conformance claim. Native storage is unchanged.

## Syntax and API

```sql
gql.query(
    p_graph text,
    p_query text,
    p_parameters jsonb DEFAULT '{}',
    p_max_rows integer DEFAULT 100000,
    p_max_states integer DEFAULT 100000
) RETURNS SETOF record
```

The fifth argument bounds the chosen quantified-path strategy, separately
from output rows. Ordinary `MATCH` counts prefixes; see the
[shortest-path state contract](phase_2d_shortest_en.md#execution-and-resource-contract)
for shortest selectors.
All arguments are non-null. Both integer bounds must be 1..1000000.
`max_states` is validated but unused for fixed patterns, including
[Phase 2j multi-hop reads](phase_2j_fixed_paths_en.md).
This changes the unreleased SQL definition; recreate development databases.

```text
MATCH WALK    (a)-[:LABEL]->{min,max}(b)
MATCH TRAIL   (a)<-[:LABEL]-{min,max}(b)
MATCH SIMPLE  (a)-[:LABEL]-{min,max}(b)
MATCH ACYCLIC (a)-[]-{length}(b)
[WHERE ...]
RETURN [DISTINCT] ...
```

Mode names are case-insensitive. Specify `WALK`, `TRAIL`, `SIMPLE`, or `ACYCLIC`
as a prefix or in [`KEEP`](phase_2d_shortest_en.md#keep-g006-g007); omitting
the path mode defaults to `WALK`. See [unbounded quantifiers](#unbounded-quantifiers-g061)
for the rules on omitting an upper bound.
`DIFFERENT EDGES` prevents reuse of an edge across all hops, including fixed
terms and repeated bodies; it applies before shortest selection and in
addition to any path mode. Bounds are literal
unsigned integers. Bounded ranges are inclusive, with `0 <= min <= max <= 64`;
`{n}` means `{n,n}` and `{,n}` means `{0,n}`.
The label and either node variable may be omitted. Labels constrain every
traversed edge. A term may be outgoing, incoming, or either-direction.
See the [current feature matrix](phase_2_features_en.md) for WHERE/RETURN
expressions, parameters and SQL result types.

After creating `query_example` as in the Phase 2a example:

```sql
SELECT *
FROM gql.query(
    'query_example',
    'MATCH TRAIL (a)-[:KNOWS]->{0,3}(b)
     WHERE GRAPH_ID(a) = $"start"
     RETURN GRAPH_ID(b), b.name',
    '{"start":1}', 1000, 10000
) AS q(node_id gql.graphid, name jsonb);
```

The Phase 2b baseline projects endpoint values;
[Phase 2c](phase_2c_path_metadata_en.md) adds named paths, length/ID metadata
and typed path projections.
[Phase 2d](phase_2d_shortest_en.md) describes the bounded shortest selectors,
including counted paths and length groups. Selection precedes clause WHERE.
`RETURN` can [cast singleton properties](phase_2g_property_types_en.md)
after path selection and WHERE, before DISTINCT.
A named quantified edge may use an inline predicate, as in
`[e:KNOWS WHERE e.active = TRUE]`, and exposes a [group variable](#group-variables)
with or without the predicate. General path expressions, weighted shortest search,
and parameterized bounds remain unsupported.
[Pattern INSERT](phase_2f_insert_en.md#quantified-match-input) accepts
supported quantified matches with or without shortest selection.
[SET/REMOVE/DELETE](phase_2e_mutations_en.md#quantified-match) can use
quantified inputs to qualify singleton targets.
The [fixed-path frontend](phase_2j_fixed_paths_en.md) also accepts explicit
modes. Mode-free fixed patterns still permit repetition. Named paths in
both frontends accept prefixes after the name (`MATCH p = TRAIL ...`) as
well as before it (`MATCH TRAIL p = ...`).

## Unbounded quantifiers (`G061`)

`*`, `+`, `{,}` and `{m,}` omit the upper bound on an edge term or
subpath repetition. `*` and `{,}` start at zero; `+` starts at one. `gql.query`
accepts them with `TRAIL`, `SIMPLE`, `ACYCLIC` or `MATCH DIFFERENT EDGES`:
each hop consumes a new edge or node, except that `SIMPLE` can return to
its start once and then cannot take another hop. A repeated body must
consume at least one hop per iteration. Except for
[eligible `WALK` paths with a finite selector quota](phase_2d_shortest_en.md#unbounded-walk),
each unbounded term without a whole-path reuse restriction must be enclosed
by a local `TRAIL`, `SIMPLE`, or `ACYCLIC` range. The `TRAIL` here spans all iterations:

```gql
MATCH (part = TRAIL (a:Person) (()-[:KNOWS]->())+ (b:Person))
RETURN PATH_LENGTH(part)
```

A local mode on a repeated body can bound an unbounded edge inside it,
but not the number of iterations, because its history restarts each time.

No implicit 64-hop truncation applies. The finite terms still share a
64-hop bound, and any explicit lower bound is at most 64. Eligible unbounded
shortest reads use [breadth-first search](phase_2d_shortest_en.md#unbounded-walk);
other supported unbounded reads can enumerate candidates. `max_states` still applies and
raises an error rather than returning a partial result, even with `LIMIT 0`.
Eligible unbounded inputs can also qualify staged `INSERT` and batched
`SET`/`REMOVE`/`DELETE`. Writes use enumeration, not the read-side BFS.

## Mixed fixed and quantified segments

```text
MATCH ALL SHORTEST TRAIL p = (a:Person)-[e:KNOWS]->(m)
    -[:WORKS_WITH]-{0,3}(n)-[:KNOWS]->{1,2}(b:Person)
RETURN GRAPH_ID(e), GRAPH_ID(m), PATH_LENGTH(p), EDGE_IDS(p)
```

One quantified `MATCH` can contain up to eight edge terms. Each unquantified
term takes exactly one hop. Bounded quantifiers accept `{n}`, `{min,max}`, or
`{,max}` (lower bound zero). Bounds are unsigned decimal, `0x` hexadecimal,
`0o` octal, or `0b` binary literals, with optional digit separators (`_`).
Finite upper bounds plus fixed hops must sum to at most 64. Each written node is
matched at its boundary, including the same node again for a zero-length term.
Named outer boundary nodes and fixed edges are ordinary singleton bindings.

The outer mode, metadata, and shortest selector apply to the **whole path**. A
`SIMPLE` path can advance through zero-length terms after closing, but cannot
take another hop. Boundary and hop predicates apply before selection; clause
`WHERE` does not promote a longer path. Splits yielding the same path and
named bindings count as one match, but different paths or bindings still
produce duplicate rows unless `RETURN DISTINCT` removes them.

The reference plan reads the authoritative rows under the caller's ACL,
RLS, and statement snapshot. It uses neither the single-term optimizations
nor the deprecated switches. `max_states` charges each admitted seed, hop,
and boundary advance, including advances without a hop and states later
deduplicated or filtered. `max_rows` limits final output separately. The
single-edge example and accounting below are unchanged.

## Composing quantified paths

A read or staged write can mix fixed and quantified paths in one comma-separated `MATCH`
(up to four paths and eight written edge terms in total). Each path qualifies,
deduplicates and applies its selector independently. The selected paths join
on shared singleton bindings. `DIFFERENT EDGES` permits multiple paths only
without a selective path, and rejects edge reuse across them. Clause `WHERE`
applies to the join and never refills a selector quota.

These matches enumerate prefixes under one statement-wide `max_states`,
including prefixes from fixed components. For plain fixed-length read
components, the planner carries only the node properties or labels needed at
each boundary. It skips witness deduplication for independent components
without a selector: a fixed sequence of hops has no alternative split.
It still joins the visible node row at each hop and charges the same states.
An unrestricted unbounded `WALK` component needs a finite selector and local
traversal conditions.
Non-selective components can refer to another path's bindings inline. Two
non-selective paths can use mutual references to qualify the join before
deduplication. The state budget counts prefixes,
not joined combinations.

## Unquantified parenthesized paths

```text
MATCH ANY p = ((a:Person)-[e:KNOWS]->(b:Person) WHERE e.active = TRUE)
RETURN GRAPH_ID(a), GRAPH_ID(b), PATH_LENGTH(p)
```

An unquantified parenthesized subpath can contain a single node or a chain
of fixed or individually quantified edges. Parentheses do not change the
variables' binding scope. The optional `WHERE` before the closing
parenthesis is part of the pattern: it filters candidates before path selection,
unlike the enclosing `MATCH WHERE`. This also applies to supported write
inputs. A parenthesized subpath can supply an endpoint of an outer edge,
including an individually quantified edge. An unquantified subpath shares
one boundary node with an adjacent node pattern or unquantified subpath. For example,
`(a:Person) ((b:Employee)-[:WORKS_IN]->(t:Team))` binds `a` and `b` to the
same node and requires both labels. All boundary predicates must pass, and
the node appears once at that position in path results. The same applies
within each iteration of a repeated body; names there remain group variables
outside the body. A statement permits up to 32 additional node patterns
at shared positions and 32 levels of path parentheses.

In a fixed or quantified `MATCH`, a subpath can start with `WALK`, `TRAIL`,
`SIMPLE`, or `ACYCLIC`, optionally followed by `PATH` or `PATHS`:

```text
MATCH p = ANY (a:Person)-[:KNOWS]->(b:Person)
    (TRAIL PATH (x:Person)-[e:KNOWS]-(y:Person)-[f:KNOWS]-(z:Person))
RETURN EDGE_IDS(p)
```

Each local mode covers only the enclosed edge and node positions, including
both boundary nodes. Here `b` and `x` share one position, and the initial edge
may also occur in the `TRAIL` subpath. A local `SIMPLE` may close at its own
end without ending the outer path. Nested local modes and the outer mode all
apply before the outer selector ranks matches and before supported writes
qualify their input. A local `WALK` does not relax an outer restriction.
In quantified paths, a local mode covers only the hops inside its parentheses,
even when the preceding terms have variable lengths. A mode on the repeated body
applies separately to each iteration, including both boundary nodes. A mode on
an unquantified wrapper applies across all enclosed iterations. Quantified
matches with local restrictions use the segmented reference plan, not the
single-term optimizations.

The [OpenGQL grammar](https://github.com/opengql/grammar/blob/main/GQL.g4)
places the optional mode inside the opening parenthesis, after any subpath
variable declaration. In a fixed or quantified `MATCH`,
`(part = TRAIL (...)-[...]-(...))` binds only the enclosed path, including
its boundary nodes. These [subpath variables](phase_2c_path_metadata_en.md#syntax-and-sql-types)
may nest and do not introduce a separate selector. A named subpath can contain
quantified edges or enclose an entire repetition. A subpath name declared
inside a repeated body refers to the slice of the current iteration.

## Bounded subpath repetition

```text
MATCH ALL SHORTEST TRAIL p = (a:Person)
    ((:Person)-[:WORKS_IN]->(:Team)<-[:WORKS_IN]-(:Person)){1,3}
    (b:Person)
RETURN GRAPH_ID(a), GRAPH_ID(b), PATH_LENGTH(p), EDGE_IDS(p)
```

`((...)-[...]-(...)){m,n}` repeats a body that consumes at least one hop
per iteration. It can include quantified edge terms.
For example, `(()-[:A]->{0,2}()-[:B]->()){2}` consumes one
to three hops per iteration. Body predicates and named subpaths use the actual
boundaries. A zero-hop inner term skips its own inline `WHERE`, not the rest
of the body.
The end of each iteration is the start of the next, with both node patterns
required to match. A zero repetition skips all body predicates and consumes no
hops; the outer boundary patterns apply to the same node. A standalone
zero-repetition match with no written outer node produces no row. The upper
bound, if present, must be positive. The sum of finite edge bounds in the
body times the upper bound contributes to the path-wide 64-hop maximum. Count each written edge once
toward the eight-term limit.

Fixed terms, individually quantified edges, and nested repeated bodies can
share a single path. Each invocation starts with its own repetition count,
and each iteration must traverse at least one edge. The eight written
edge terms and 32 parenthesis levels are independent limits. Whole-path
mode, shortest selection and duplicate reduction work as for other segmented
paths. The reference plan charges each admitted iteration entry,
iteration end and body exit to `max_states`, even when a boundary does not
advance the path's hop count.

A `WHERE` before the body's closing parenthesis tests each completed iteration. In
`((a)-[e:KNOWS]->(b) WHERE a.region = b.region AND e.active = TRUE){1,3}`,
`a`, `b`, and `e` refer to single elements of that iteration. An inline
`WHERE` can also refer to other bindings in that iteration. Both forms can
reference outer singleton nodes, fixed edges, completed group ID lists, and
named subpath metadata already bound to the left of the body. They can also
use `PATH_LENGTH`, `NODE_IDS`, and `EDGE_IDS` on slices named inside the body:

```gql
MATCH WALK p = (a:Person)
    ((leg = ()-[:KNOWS]->())-[:KNOWS]->() WHERE EDGE_IDS(leg) <> $excluded){1,3}
    (b:Person)
RETURN EDGE_IDS(p)
```

`leg` refers to the first hop of the current iteration, not the first hop
of `p`. Outside the body, use `RETURN GROUP_PATHS(leg)` to get the ordered
array of slices, not a single path. The filters use the caller's visibility
and the statement snapshot, and apply to reads and bounded write inputs, subject to
[mutation rechecks](phase_2m_boolean_where_en.md#non-local-inline-predicates-g041).
Top-level `AND` conjuncts that use only available bindings run before the next
iteration. In both cases, conjuncts that depend on later bindings or complete
path metadata instead test each iteration on the complete candidate before path selection.
An inner predicate may use a singleton or named slice from its enclosing
iteration. These tests run on the complete candidate before path selection.
Zero repetitions skip the test. Rejected candidates still consume the states
used to reach them. Strict property casts in body predicates remain unsupported.

## Group variables

```text
MATCH WALK p = ((src:Person)-[work:WORKS_WITH WHERE work.active = TRUE]->(dst:Person)){1,3}
WHERE work <> $ignored
RETURN src, work, dst, PATH_LENGTH(p)
```

An edge with its own quantifier binds one list entry per hop. Inside a
repeated body, each named node or edge binds one entry per iteration. Using
the same name more than once in that body requires the same element within
each iteration, not across iterations. An element's own inline predicate
and the body `WHERE` see the current iteration's named elements as singletons.
Group names must not conflict with a singleton,
path name or another quantifier's group.

Outside the quantifier, a bare group name denotes the ordered list, even
for `{1}`. `gql.query` exposes this list as `gql.graphid[]` of element IDs,
not element values. Zero repetitions produce an empty, non-null list.
`RETURN` and `RETURN DISTINCT` accept group names; clause `WHERE` supports
`=` and `<>` against a JSON array parameter, and `IS [NOT] NULL`. Such a
clause predicate does not change shortest selection. `GRAPH_ID` still requires
a singleton binding.

In a read or staged write, `RETURN work.weight` maps the property over the ordered group
and returns `jsonb[]`. `RETURN CAST(work.weight AS INTEGER)` returns
`integer[]` by casting each member independently. Both preserve duplicate
members and use a null array entry for a missing property or JSON null.
`ELEMENT_ID(group)` and `LABEL(edgeGroup)` produce `text[]`,
`IS [NOT] LABELED` produces `boolean[]`, and `LABELS(nodeGroup)` produces
`jsonb[]` with one JSON label array per node. Expressions such as
`work.price * work.units + $fee` and `LABEL(work) || ':seen'` apply scalar
arithmetic, concatenation, comparisons, null tests, Boolean operators,
searched `CASE`, or `CAST` to each member.
A compound expression can reference the same group more than once. It can
also combine groups that bind exactly one element in each invocation of the
same repeated body outside a horizontal aggregate, for example
`RETURN e.weight * n.factor` for `n` and `e`
from `((n)-[e]->()){2,4}`. The pairing uses the iteration, not the lengths
of the result arrays, and preserves any enclosing repetition levels. Groups
from independent repetitions or separately quantified edge terms are not paired.
The same expression may use a scalar operand from a visible outer `MATCH`
singleton, such as `RETURN e.weight * a.factor` for
`MATCH (a) (()-[e]->()){2,4} ()`. The same `a.factor` is used for every `e`
of that match, even in nested groups. The singleton adds no members and
does not determine the shape; a compound mapping still requires a group.
This also applies to scalar references to fixed edges or singletons on a
different matched path.
Arithmetic yields `numeric`, concatenation
`text`, Boolean operations `boolean`, and `CASE` a JSONB value per member.
An empty group returns an empty array without evaluating scalar casts or operators.
Projection runs after path selection,
clause `WHERE` and input paging. `DISTINCT`, grouping and sorting compare
property values, not IDs. Reads and staged writes can use the mapping as an
input sort key; this evaluates it before input paging. Clause `WHERE` can
compare [whole mapped lists](phase_2m_boolean_where_en.md) or use horizontal
aggregates after path selection and join compatibility checks, before input
paging. Singleton operands use the same permissions, RLS and snapshot as the
group members. Their casts are evaluated only for members that use them;
terminal paging does not suppress errors from retained bindings. In batched
`SET` and staged `INSERT`, group results and property expressions use the
original `MATCH` values, including the singleton operands. Group expressions
cannot reference newly inserted variables.

For element values, use the pggql-specific `RETURN GROUP_ELEMENTS(work)`.
It returns `gql.node_value[]` for a node group or `gql.edge_value[]` for an
edge group, with the original order and duplicates and an empty array for an
empty group. Edges keep their stored direction. Values are read from the
authoritative rows using the caller's permissions, RLS and statement snapshot
after path selection, clause `WHERE` and input paging. Bare group names still
return IDs, and `ELEMENTS(p)` is reserved for paths.

`GROUP BY GROUP_ELEMENTS(work)` groups on the ordered IDs, as does a grouping
alias for a projected element list. `COUNT([DISTINCT] GROUP_ELEMENTS(work))`
counts group lists across matches, including empty lists; it does not read the
member values. Reads and staged writes support these projections and identity
operations. `GROUP_ELEMENTS` is not available in predicates or input ordering.

A named edge with its own quantifier inside a repeated body binds one list
per iteration. In reads and `INSERT` results, its bare name and
`GROUP_ELEMENTS` both return `jsonb[]`: one JSON array of graph ID strings or
edge records per iteration. A zero-hop term contributes `[]`, while zero
outer repetitions produce an empty SQL array. Element-wise projections
also preserve the per-iteration arrays. An inline predicate on the edge can
test each hop locally. Other predicates over this nested group are not supported.

A group bound in a nested repetition has one list per enclosing iteration.
Reads and staged writes return these ragged bindings as `jsonb[]`, including
for bare IDs, `GROUP_ELEMENTS`, element-wise projections, and `GROUP_PATHS`.
A child invocation with no iterations is `[]`, distinct from a child with one
iteration whose quantified edge list is empty (`[[]]`). Matches with the same
traversal and exposed binding values do not differ just because their internal
split points differ.

`RETURN COUNT(work)` counts group members within each matched path.
`COUNT(work.property)` counts nonnull property values across those members.
Both return SQL `bigint` and accept `ALL` or `DISTINCT`. `DISTINCT` compares
element identities or JSONB property values, respectively. Empty groups
count as zero, and missing properties and JSON null do not count.
`COUNT`, `SUM`, `AVG`, `MIN`, and `MAX` also accept supported scalar member
expressions, for example `SUM(DISTINCT CAST(work.weight AS INTEGER))` or
`SUM(work.price * work.units)`. Each aggregate can reference only one group.
The expression is evaluated before aggregate
`DISTINCT`. Input and result types
follow the [scalar aggregate rules](phase_2a_query_en.md#grouping-and-aggregation).
On an empty group or all-null inputs, `COUNT` returns zero and the other
aggregates return NULL. On a nested group, pggql reduces each innermost list
separately. One remaining level returns a typed SQL array; deeper results
return `jsonb[]` with nested JSON arrays. An empty list contributes `0` or
NULL at its original position, while no outer invocations yield an empty array.

Horizontal aggregates do not imply `GROUP BY`. They can be used directly or
inside compound scalar expressions in `RETURN`,
as `GROUP BY` keys, in either `ORDER BY` phase of a read, or as input sort keys
and property expressions in staged writes. In clause `WHERE`, they filter the
selected matches before input paging. Their results can
also feed [one vertical aggregate](phase_2a_query_en.md#grouping-and-aggregation)
(including within a compound scalar operand of the vertical aggregate)
that accepts the result type. A vertical numeric aggregate does not flatten
array results.
Typed group properties are read under the caller's
permissions, policies and statement snapshot and are cast after path selection
and clause `WHERE`. Input sort keys are cast before the input page; result
expressions are cast after it. A terminal page does not suppress errors on
its input matches.

In match reduction, the ordered contents of each group and the ordered node
and edge IDs of each named subpath are part of the match identity, whether
projected or not. Two splits of the same path that bind different values
remain different matches. Splits that differ only in offsets and bind the
same values still collapse; `RETURN DISTINCT` can also deduplicate projected
results.

## Executable path semantics

| Mode | Repeated edges | Repeated vertices |
| --- | --- | --- |
| WALK | Allowed | Allowed |
| TRAIL | Forbidden within one path | Allowed, including a return to the start |
| SIMPLE | Not independently restricted; reversing the first edge may close a path | Only the last vertex may repeat the start |
| ACYCLIC | Forbidden as a consequence of vertex uniqueness | Forbidden, including a positive-length return to the start |

Visited sets are per path, not global. Parallel edges create distinct matches;
different edge sequences with the same endpoints still produce duplicate rows.
DISTINCT deduplicates projected SQL values, not path identities, using PostgreSQL
type comparison (including JSONB numeric equality and equal SQL nulls).
Output order remains unspecified.

Since Phase 2s, `MATCH TRAIL p = (a)-[:KNOWS]-{1,3}(b)` can follow or reverse
a stored edge independently at each hop. A self-loop contributes only one
possible hop from its node. Reversal does not change `EDGE_IDS(p)`; a TRAIL
cannot traverse the same edge again in the opposite direction. `NODE_IDS(p)`
remains in traversal order. The same rules apply with shortest selectors.

In SIMPLE, returning to the start ends the path even if its length is below
`min` or the end fails its pattern predicates. It cannot be extended.

At length zero, each visible qualifying start node contributes one match whose
end is itself. No edge is examined for that match; even a nonexistent label
does not exclude it. `(n)-[]->{min,max}(n)` requires equal start/end identities,
not equality at intermediate steps. ACYCLIC therefore permits only its
zero-length matches when both endpoints reuse the same variable.

An inline start predicate and required start-only clause WHERE conjuncts are
applied before seeding. An inline end predicate is a pattern eligibility
condition, evaluated for each possible end, including the seed at zero hops.
It does not prune intermediate nodes; a nonmatching end does not block a
later match. The end predicate and reused-endpoint condition apply before
shortest selection. An inline edge predicate applies at every hop, before
admitting it, and does not disqualify a zero-hop match. Clause WHERE still
applies after shortest selection. See
[Boolean and inline WHERE](phase_2m_boolean_where_en.md).

## Authorization, snapshots and execution

This section describes prefix enumeration. Shortest selectors can instead
use [automatic breadth-first search](phase_2d_shortest_en.md#fixed-endpoint-breadth-first-search).
The resolved IR retains mode, bounds, direction and endpoint bindings.
It lowers to a parameterized recursive SQL query. Seeds read authoritative
nodes; every recursive hop joins authoritative edges and the next node with
the caller's ACL/RLS. Hidden intermediate nodes and hidden edges cannot connect
otherwise visible endpoints. The default uses no private adjacency.
[Phase 2n](phase_2n_chunk_expand_en.md) describes the deprecated
compressed-adjacency route, which still reads through SQL and rechecks authority.
Either-direction hops use two endpoint equality branches with `UNION ALL`,
skipping self-loops in the reverse branch. Each branch can use its own
directional index; Chunk Expand uses the corresponding adjacency
direction for each branch.
The original schema/table ACL checks, FORCE/BYPASSRLS, `row_security=off`,
STABLE caller-statement snapshot and per-call planning contracts still apply.

The SQL query streams all admitted prefixes, with a separate match flag instead
of a final WHERE or DISTINCT. The C executor counts prefixes before testing that
flag. It removes the internal flag from the typed SQL result. For DISTINCT it
uses PostgreSQL tuplesort, then materializes unique rows in the result tuplestore.
Recursive states carry endpoint properties only if needed by RETURN or clause
WHERE. Inline predicates are evaluated on the authoritative rows directly.
The PostgreSQL planner/indexes are used; there is no graph-specific CBO or
Custom Scan, and outer SQL filters/LIMIT still do not push down.

## Resource and error contract

In enumeration, one state is one admitted path prefix, including a zero-hop seed after start
filters. Prefixes below `min`, failing an end predicate or the reused-endpoint
condition, and duplicates later removed by DISTINCT **still count**.
Extensions rejected by mode, edge label, inline edge predicate or RLS
are not admitted states.
An extra state raises `54000`; it never becomes a silently incomplete answer.
`max_rows` independently bounds final matched rows, after DISTINCT if requested.
For example, one start with a single self-loop through 64 hops consumes 65 WALK
states, two TRAIL or SIMPLE states, or one ACYCLIC state.

SPI fetches at most 128 prefixes per batch and detects the extra state before
returning a result. The recursive worktables, DISTINCT sort and output
tuplestore may each spill under `work_mem`; it is not one combined memory budget.
Neither row/state limits nor hop bounds cap datum bytes, total memory, physical
scan work, I/O or latency. Large unanchored graphs can exceed the state ceiling
just by seeding. Use selective start predicates, `statement_timeout` and
PostgreSQL allocation/temporary-file limits. Cancellation and resource errors
propagate, with normal subtransaction/resource cleanup.

Malformed integer bounds use `42601`, unsupported modes/bindings/quantifiers
generally `0A000`, reversed bounds or invalid API bounds `22023`, and bounds
above 64 or exceeded row/state ceilings `54000`. Other Phase 2a and native
PostgreSQL errors remain unchanged.

`query_paths` covers zero hops, all four modes, cycles/self-loops/parallel
edges, directions/labels, endpoint filters, null/numeric DISTINCT, the exact
64-hop/state boundaries, maximum binding/result width, native TOAST properties,
outer-statement visibility, actual sort spill, cyclic-query cancellation and
same-backend reuse after errors. RLS cases include hidden intermediates,
edge-only policies, restrictive policies and role changes.
`storage_query_paths_visibility` checks multi-hop READ COMMITTED and old
REPEATABLE READ snapshots across edge replacement and native VACUUM.
These are correctness cases, not production-scale or ISO certification.
