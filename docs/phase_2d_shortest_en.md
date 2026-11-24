# Phase 2d: Path Search Prefixes and Unweighted Shortest Paths

**Status:** An experimental extension to [Phase 2b](phase_2b_paths_en.md) and
[Phase 2c](phase_2c_path_metadata_en.md), not a full shortest-path language,
graph-specific search algorithm or ISO GQL conformance claim.
The five-argument `gql.query` API and native storage are unchanged.

## Syntax and scope

Place the search selector and its count, if any, before the path mode.
An optional match mode precedes the path binding and search prefix:

```text
MATCH p = ALL WALK PATHS (a)-[:LABEL]->{0,3}(b)
MATCH p = ANY 2 TRAIL PATHS (a)-[:LABEL]->{1,6}(b)
MATCH p = ALL SHORTEST WALK PATHS (a)-[:LABEL]->{0,3}(b)
MATCH ANY SHORTEST TRAIL PATH (a)<-[:LABEL]-{1,6}(b)
MATCH DIFFERENT EDGES p = ALL SHORTEST (a)-[]->{2}(b)
MATCH p = SHORTEST 3 TRAIL PATHS (a)-[:LABEL]->{1,6}(b)
MATCH p = SHORTEST 2 TRAIL PATHS GROUPS (a)-[:LABEL]->{1,6}(b)
MATCH p = SHORTEST TRAIL GROUP (a)-[:LABEL]->{1,6}(b)
MATCH p = ANY SHORTEST (a)-[:LABEL]->(m)-[:LABEL]->(b)
MATCH REPEATABLE ELEMENTS p = ANY (a)-[:LABEL]->(b), q = SHORTEST 2 (b)-[:LABEL]->(c)
```

Explicit `ALL` is equivalent to omitting the search prefix: it keeps every
admissible path and is also allowed on comma-separated fixed patterns and supported
write inputs. Search prefixes and standalone path modes accept `PATH` or
`PATHS` after the mode, if present. For shortest length groups, `GROUP` or
`GROUPS` follows the mode and optional path noun. Existing counted forms
with suffixes before the mode, such as `SHORTEST 2 GROUPS TRAIL`, still work.

`ANY [k]` and shortest selectors support fixed read patterns, including
node-only matches and [comma-separated fixed patterns](phase_2k_connected_patterns_en.md),
and supported quantified read patterns.
[Terminating unbounded reads](phase_2b_paths_en.md#unbounded-quantifiers-g061)
are supported, including [eligible unrestricted `WALK`](#unbounded-walk).
[Mixed and multiply quantified paths](phase_2b_paths_en.md#mixed-fixed-and-quantified-segments)
select on the full path, not separately at each boundary.
`INSERT`, `SET`, `REMOVE` and `DELETE` accept these selectors on fixed
or supported quantified inputs, including composed matches.
In pggql's comma-separated matches, each path selects before joining on
shared bindings. A ranked path in a read or write input can filter using
[singleton bindings or selected path metadata from another path](phase_2m_boolean_where_en.md#non-local-inline-predicates-g041).
Referenced paths are evaluated first, regardless of textual order; the quota
then applies separately for each such input. `DIFFERENT EDGES`
excludes repeated edges within a path before ranking and filters conflicting
combinations after the join.
A conflict does not refill a path's quota. This composition rule describes
pggql behavior, not an ISO conformance claim.
The default path mode is `WALK`. Unbounded reads require a reuse restriction
or an eligible [shortest `WALK`](#unbounded-walk).
Malformed selector prefixes are syntax errors (`42601`).
Naming a path remains optional, but is required for path metadata expressions.
Omitting the selector preserves the existing all-admissible-path behavior.

After the [Phase 2a example](phase_2a_query_en.md) setup:

```sql
SELECT *
FROM gql.query(
    'query_example',
    'MATCH ALL SHORTEST TRAIL p = (a)-[:KNOWS]->{0,6}(b)
     WHERE GRAPH_ID(a) = $start AND GRAPH_ID(b) = $end
     RETURN PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p)',
    '{"start":1,"end":2}', 1000, 10000
) AS q(hops integer, node_ids gql.graphid[], edge_ids gql.graphid[]);
```

## `KEEP` (`G006`, `G007`)

`KEEP` puts a common path mode, selector, or both after the pattern list and
before the clause `WHERE`. It applies to each path, not to
the joined rows. Name paths in the list, not in `KEEP`. pggql rejects
combining `KEEP` with any path's own prefix, including explicit `ALL` (`0A000`).

```text
MATCH p = (a)-[:LABEL]->+(b) KEEP ACYCLIC WHERE GRAPH_ID(a) = 1
RETURN PATH_LENGTH(p)

MATCH REPEATABLE ELEMENTS p = (a)-[:LABEL]->(b), q = (b)-[:LABEL]->(c)
KEEP ANY 2 TRAIL PATHS
RETURN EDGE_IDS(p), EDGE_IDS(q)
```

The same read and write restrictions apply as for per-path prefixes. In
particular, `KEEP` can supply the terminating mode for an unbounded read
or batched mutation.

## Pairwise minimum and ties

`ANY [k]` and shortest selectors operate **per ordered actual start/end ID
pair**, not across the entire query. Anonymous or unprojected
endpoints still participate in the pair. Incoming patterns use the left pattern
node as the start, preserving traversal order in the metadata arrays.

Candidate paths must satisfy the pattern's labels, inline node and edge predicates,
direction, mode, min/max bounds, reused-endpoint constraint and caller-visible
nodes/edges.

`ANY` selects one admissible path from each pair; `ANY k` selects up to `k` of
them. Paths need not be shortest, and neither the chosen paths nor their
ordering are guaranteed across calls. `k` is a nonnegative integer literal
through 9223372036854775807, with the same bases and digit separators as
[quantifier bounds](phase_2b_paths_en.md#mixed-fixed-and-quantified-segments).
Parameters are not supported as selector counts. `ANY 0` selects none.

Shortest selectors rank paths by unweighted edge count.
The minimum is taken **within those bounds**, not over all paths in the graph.
For example, `{2,3}` may select a two-hop path even if a direct edge exists.
With a zero lower bound, a visible seed's zero-hop path ranks first for its same-node
pair if it satisfies both endpoint patterns, including when the edge label
has no matches.
With a positive lower bound, WALK/TRAIL/SIMPLE can instead select positive-length
cycles; ACYCLIC cannot return to its start.

`ALL SHORTEST` keeps every minimum-length candidate, including parallel-edge
alternatives. `ANY SHORTEST` chooses one arbitrary minimum-length candidate per
pair. `SHORTEST k` takes up to `k` paths, taking longer ones if fewer than `k`
are tied at the minimum. `SHORTEST k GROUPS` takes all paths in the first
`k` distinct lengths. `SHORTEST 1` has the same selection rule as `ANY SHORTEST`.
`SHORTEST 1 GROUPS` and its count-omitted form `SHORTEST GROUPS` keep all
minimum-length ties, like `ALL SHORTEST`. Selecting a number of paths requires
a count. Both counted forms take a nonnegative integer literal through
9223372036854775807; zero selects none. If a path count cuts through ties,
no lowest-ID or stable winner is promised.

In a fixed pattern, all admissible paths have the same length, even if a
shorter route outside the pattern exists. `ALL SHORTEST` and positive group
counts keep all such paths. For a positive path quota,
the fixed join plan ranks candidates per pair with a SQL window; it does
not explore other lengths or use BFS.

The logical order is:

1. Admit paths using the pattern and caller ACL/RLS.
2. Collapse duplicate splits and apply the selector per endpoint pair.
3. Apply clause WHERE, then any [input page](phase_2a_query_en.md#result-pagination).
4. Project or group `RETURN`, apply `DISTINCT` and any terminal page, and enforce
   `max_rows` on the final rows.

In particular, WHERE does **not** make a longer candidate a substitute:
if an admissible one-hop shortest path fails `PATH_LENGTH(p) = 2`, a two-hop path
is not returned instead. `ANY` and `ANY SHORTEST` do not retry when the chosen
path fails a path-dependent `WHERE`. Use `ALL` to test every admissible path
or `ALL SHORTEST` to test every minimum-length tie.
Required start-node-only conjuncts may be pushed into the seeds because they have the
same truth value for every path in a pair. Required predicates that depend only
on the endpoints can reject a whole pair before sorting without changing the
selection for other pairs. A path-dependent `OR` or `NOT` is not split. In the enumerator,
required end predicates do not prune expansion or reduce
`max_states` accounting.

Distinct paths can have identical projections; their rows remain duplicated
unless RETURN DISTINCT removes them. DISTINCT happens after pairwise selection,
so equal projections from different endpoint pairs can also merge.
Use an outer SQL `ORDER BY` to guarantee result-row order.

## Execution and resource contract

`max_states` caps work charged by the execution strategy chosen for the
call. It is an integer from 1 through 1,000,000 (default 100,000), separate
from `max_rows`. It is not a plan-independent path count or a limit on
physical I/O, memory in bytes, or elapsed time. The same value may succeed
or raise `54000` after a change in strategy, statistics or data; no partial
result is returned on error. Exact shortest selection and tie rules do not
depend on estimates. Fixed (unquantified) patterns do not use this budget.

Among quantified reads, eligible fixed-endpoint `ANY SHORTEST`, `ALL SHORTEST`,
`SHORTEST k`, and `SHORTEST k GROUPS` can use breadth-first search automatically.
`ANY [k]` and other ineligible quantified cases
enumerate admissible prefixes using the authoritative recursive SQL. For selective
prefixes, a spill-capable PostgreSQL tuplesort
groups candidates that pass the pattern and required endpoint conditions by
start ID, end ID and depth. The C executor then applies the selector before
applying the remaining WHERE conditions. It does not depend on recursive
output order.

RLS-visible seeds, edges and every intermediate node determine the candidate
set before selection. A hidden shortcut cannot suppress a longer
visible path, and hidden IDs must not appear in path metadata. Invoker ACL,
FORCE/BYPASSRLS, read-only execution, per-call planning and the caller-statement
snapshot remain unchanged. Automatic planning uses no private adjacency.
[Legacy chunk expansion](phase_2n_chunk_expand_en.md) is temporarily available under the
same ownership and RLS prerequisites as for other quantified reads; it adds
no privileged candidate pass.

Enumeration counts every admitted prefix after seed pruning: zero-hop
seeds, below-minimum prefixes, longer alternatives, rejected endpoint/WHERE
matches, and paths later collapsed by selection or DISTINCT all count.
Even `ANY 0` or a final single DISTINCT row can exceed the state ceiling.
Neither early truncation nor partial successful results are introduced.
The existing query, parameter, result-type, column, filter and hop limits apply.
For [segmented paths](phase_2b_paths_en.md#mixed-fixed-and-quantified-segments),
each admitted boundary advance is also a state, even at zero hops.

Recursive worktables, the candidate sort, optional terminal DISTINCT sort and
result tuplestore retain PostgreSQL allocation, `work_mem` spill,
`temp_file_limit` and cancellation behavior. Each can consume its own budget;
`work_mem` and the prefix ceiling are not one combined byte/I/O/time limit.
Candidate tuples include projected values and any needed path arrays, so
wide properties and long paths add materialization and temporary-I/O costs.

### Neighbor sharing during enumeration

The enumerator can share reads within a depth of a directed shortest query
with fixed endpoints and an upper bound of at least three. The caller needs
table-level `SELECT` on both tables, with no active node or edge RLS. A
bounded sample on a sufficiently large edge table must show substantial
convergence. This can apply after a BFS probe falls back to enumeration.

The recursive SQL takes the distinct end IDs of prefixes at the current
depth and joins their edges and destination nodes from the authoritative
tables. It then joins those hops back to **every** prefix, independently
checking each prefix's history. This does not prune prefixes or change
their `max_states` charge. It also does not change invoker ACLs, the snapshot,
or the selection and WHERE ordering. No graph data is cached across layers
or calls.

Materializing each layer and its hops can add temporary I/O and planning
overhead; see the [automatic planning experiment](phase_2ab_automatic_planning_en.md).

## Fixed-endpoint breadth-first search

`ANY SHORTEST` and `SHORTEST 1` can use this optimization to select one minimum
path; `ALL SHORTEST`, `SHORTEST 1 GROUPS` and `SHORTEST GROUPS` can use it
to select every minimum tie. Counted paths and multiple groups have
additional eligibility rules below. Mandatory conjuncts in inline node `WHERE`
predicates, the clause `WHERE`, or a mix of the two, must give both endpoint
IDs using `GRAPH_ID(...) = ...` with non-null literals or parameters. One ID suffices
when the same node variable is used at both ends. An equality under `OR` or
`NOT` does not fix an endpoint. The caller needs table-level `SELECT` on the
node and edge tables; otherwise the enumerator uses ordinary privilege checks.
An [inline hop predicate](phase_2m_boolean_where_en.md#non-local-inline-predicates-g041)
can use the current edge and the original start node. The forward frontier
uses the start node's captured values at every depth, not the current
frontier node's values. Inline predicates that need later bindings or
path metadata still use exact enumeration. Quantified paths with local
mode restrictions or named subpaths use the segmented enumerator.
Eligible single-term reads can omit the upper limit when the match or path
mode restricts reuse, or in the [unbounded `WALK`](#unbounded-walk) case below.
Reconstruction and selection apply no implicit 64-hop cap; `max_states`
still limits the search.

For minimum-layer searches with distinct IDs, a lower hop bound of 0 or 1, and at least one hop allowed,
removing a cycle makes a valid shorter path, so the minimum path cannot
repeat a vertex. The breadth-first executor expands a distinct
frontier per depth directly against the authoritative node and edge tables
with invoker ACL, RLS and the caller's statement snapshot. There is no shared
or persistent graph cache. It stops after the first layer reaching the end
(or an empty frontier or the hop limit), keeping one predecessor for `ANY`
or all equal-depth predecessors when selecting multiple paths, including parallel
edges. Only selected shortest paths are reconstructed. When the edge table
is estimated to have at least 4,096 rows, eligible directed queries can expand
from both endpoints. So can an unbounded either-direction `WALK` selecting
one minimum with distinct fixed endpoints, a lower bound of 0 or 1, and no
deferred qualification. The latter reuses one SQL plan in both directions
and estimates the initial degree from both edge endpoint columns. The
engine chooses each complete next layer using those estimates and observed
expansion work. The two sides join at a single shortest-path cut so minimum
ties are accounted for once. Two-sided planning requires table-level
`SELECT` on both tables, no caller-active RLS, and no inline edge predicate.

For either-direction expansion with an unbranched frontier, if row security
applies to the caller on either table, the generated SQL joins visible next
nodes to matching edges separately in each direction. Otherwise it retains
the lateral expansion. Both plans read the same tables with the same policies
and snapshot; see the [RLS benchmark](engine_comparison_en.md#rls-cost-in-fixed-endpoint-bfs).

For equal IDs with a zero lower bound (including `{0}`), the visible node
must satisfy both endpoint patterns. The zero-hop path needs no expansion,
but still checks edge privileges. Selecting more paths or length groups
can require further expansion or enumeration.

For equal IDs with a lower bound of 1, BFS can use a return to the start as
a terminal step without putting it back on the frontier. In a minimum
directed cycle, each prefix ending away from the start is already a shortest
path to that vertex; a shorter prefix would shorten the cycle. Either-direction
`WALK` and `SIMPLE` also work: a self-loop or immediate reversal is the shortest
possible return. `ACYCLIC` cannot return to its start and emits no rows
without expanding, still checking edge privileges.

Either-direction `TRAIL` tracks the first edge as well as the vertex in
each BFS state, and permits a return only through a different edge (a
self-loop needs no return step). Within a first-edge branch, the minimum
return cannot repeat an intermediate vertex. This preserves triangle and
longer cycles whose branches meet, and two-hop cycles formed by distinct
parallel edges. A vertex can be expanded once per first edge, so cost can
grow with the number of visible edges incident to the start, not with the
number of intermediate path prefixes.

With bounded unrestricted `WALK` and a lower bound of 2 or more, the visited key
is the vertex and its depth. The same vertex can be reached again at a different depth,
including either endpoint. Arrivals below the lower bound remain eligible
for expansion, but not for selection. The executor stops at the first
eligible depth reaching the finish. This expands each vertex at most once
per layer, rather than once per path prefix.

For `TRAIL`, `SIMPLE`, `ACYCLIC`, or `DIFFERENT EDGES` with a lower bound of 2 or more, the
executor first finds the minimum as if the lower bound were 1. If no
path exists within the upper bound, or the minimum is already in range,
BFS completes the query. If the minimum is too short, a longer path
could still qualify: the executor falls back to history-aware
enumeration with the original hop range. Chunk Expand still uses bounded
enumeration directly.

Clause `WHERE` and both pagination stages still apply after selection.
A rejected shortest path is not replaced by a longer path, and `ANY` does
not retry failed ties.

For `SHORTEST k` with `k > 1`, eligible bounded single-term `WALK` without
edge-distinctness constraints can select across depths. The forward
frontier is keyed by vertex and depth. It takes all paths from earlier
eligible depths and only enough ties from the final depth to meet the
quota. If the frontier empties or reaches the hop bound first, it returns
fewer paths.

A bidirectional plan still uses its first shortest-path cut if the cut
fills the quota or reaches the upper hop bound. If that cut falls short
before the bound, eligible `WALK` restarts with a depth-keyed forward
frontier. Searches that require per-path reuse constraints still probe
the minimum layer (or cut) and fall back to enumeration if longer
candidates are needed. Neither restart emits the probe's paths; the
probe and the restarted search share `max_states`. If the cap cannot fit
even one BFS seed and the quota, the executor uses enumeration directly.
Tie order is not guaranteed, and `WHERE` does not refill the quota.

For `SHORTEST k GROUPS` with `k > 1`, eligible bounded single-term `WALK`
queries without edge-distinctness constraints use a forward frontier keyed
by vertex and depth. The executor selects the first `k` depths in range that
reach the end, including zero hops when allowed. It retains every tie at each
selected depth and stops at the quota, an empty frontier, or the hop bound.
Missing depths do not count as groups. `WHERE` and pagination cannot replace
discarded groups. Multiple groups that require per-path reuse constraints
still use enumeration.

When no expression needs the node or edge ID sequence, BFS can count all
selected ties at a depth without reconstructing the paths. The endpoints
and length are identical for those ties, so the shared filter and projection
are evaluated once per batch; every selected path is charged and each
qualifying row is emitted with its full multiplicity. Ungrouped
`RETURN DISTINCT` without input pagination can instead pass just one row
per selected depth. Counts saturate above the number of paths that can fit
in `max_states`. Path-dependent expressions still use normal reconstruction.
See the [counted projection benchmark](engine_comparison_en.md#counted-projection-for-shortest-path-bags).

With BFS, `max_states` counts each initialized seed (one or two),
each visible edge transition returned by expansion after any hop filter
(including already visited destinations and parallel edges), and each
selected path before `WHERE` or `DISTINCT`. For branched `TRAIL`, a
transition is counted separately per first-edge branch, even for a
rejected reversal. For depth-keyed `WALK`,
transitions are counted at every expanded depth, including below the lower
bound. If BFS falls back, the probe's seed and transitions and the
enumerator's prefixes share the same `max_states`; probe paths
are not counted as selected paths. In this case the search may cost
more than direct enumeration. A zero-hop path costs exactly two states.
Crossing the bound raises `54000`, without partial results.
The visited table and predecessor records live in per-call memory bounded
by the state count; they do not spill. PostgreSQL SQL operations and output
still have their usual resource limits. The tested lower-bound `TRAIL`
fallback needs eight states instead of five with direct enumeration.

### Unbounded `WALK`

A segmented or composed path can use the same finite selectors with local
hop tests, singleton references, and comparisons of full-path length or ID
lists to constants. Repeated bodies can reuse singletons and test the current
iteration's singleton values, including tests that compare every edge of a
quantified term to a singleton in its iteration. Named subpaths, both at the
outer level and inside a repetition, can compare their length or their node
or edge ID sequence to a constant or parameter. A length test may compare
two paths or slices when at least one has a syntactic upper bound or is
from an earlier dependency in the same `MATCH`. An earlier dependency may
itself be unbounded: the maximum depth of its complete candidates supplies
an upper bound for its witnesses. The actual matched length still qualifies
the walk separately for each witness.
Two unbounded slices of the same candidate can also compare lengths if
canceling their shared terms leaves a bounded remainder on at least one side.
Two ID sequences can test equality or inequality under the same bound rules.
This includes slices of the same candidate and of dependency witnesses.
Two unbounded sequences of the same kind can also be compared when one span
contains the other: the lists are equal exactly when the containing span adds
no hops.
Named paths can also use equality or inequality under these restrictions:
identity compares both actual ordered ID lists, so traversing the same edge
in the opposite direction does not make the paths equal.
Tests that depend on later bindings qualify each completed candidate before
ranking. Circular ranking dependencies and comparisons between two disjoint,
unbounded spans of the same candidate are unsupported.
Local `TRAIL`, `SIMPLE` and `ACYCLIC` apply only within their ranges.
General history-dependent inline predicates remain unsupported.
The bound uses visible graph elements, the pattern's control states,
the possible local mode histories, qualified edge sets and reused
singleton values, and the selector quota. Full-path tests contribute a
depth cutoff; subpath tests contribute saturated counters, including for
unmatched terms of overlapping slices, matched prefixes of a constant or
fixed witness sequence, or bounded ID histories for local comparisons.
Iteration-local state resets per invocation.
Components enumerate in dependency order when inline tests reference another
path, then select before the composed join. All prefixes share `max_states`;
many competing prefixes can exhaust that budget before selection.

A read with a single quantified edge term can omit the hop upper bound
without restricting reuse if it uses `ANY [k]`, `ANY SHORTEST`, `ALL SHORTEST`,
`SHORTEST k`, or `SHORTEST [k] GROUPS`. Endpoint IDs need not
be fixed: the search runs separately for each visible ordered pair that
satisfies the endpoint patterns and required endpoint-only predicates.
An explicit lower bound can be at most 64; this does not limit the result length.
For example:

```gql
MATCH SHORTEST 3 WALK p = (a:Person)-[:KNOWS]->{3,}(b:Person)
WHERE GRAPH_ID(a) = $start
RETURN EDGE_IDS(p)
```

This shape always uses BFS, even when `pg_gql.enable_shortest_bfs`
is `off`; it never falls back to enumeration. For minimum-length search
with lower bound `m` above 1,
the visited key is the vertex and `min(depth, m)`. Arrivals below `m` can
still expand, even at the finish. At or above `m`, an earlier arrival at
the same vertex dominates any later one: either can take the same suffix,
but the earlier one yields a shorter eligible path. Selectors that keep
all ties retain every path at the first eligible depth. Each vertex is
expanded at most once per key, so a cycle cannot keep the frontier alive.
An exhausted frontier returns no paths.

For `ANY k`, `SHORTEST k` and `SHORTEST k GROUPS` with `k > 1`, a reverse search first finds the vertices
that can reach the destination using visible, qualifying hops. Forward BFS
then distinguishes exact depths and only expands vertices in that set.
If there is no viable cycle, layers eventually run out and any remaining
quota is left unfilled. If a viable cycle can be reached from the start,
repeating it gives arbitrarily long walks to the destination: the search
stops when the quota fills or `max_states` is exceeded. The reverse seed
and transitions, forward seed and examined transitions, and selected paths
share the state budget across pairs, even for unreachable pairs. Use endpoint
labels or filters to limit searches on large graphs. For `ANY k` the
executor is free to choose the shortest paths, and for `SHORTEST k GROUPS`
it counts distinct lengths and retains all ties. A zero quota returns no
matches without traversing the graph.

Both searches use the same caller-visible snapshot and the same hop
predicate, which may reference either original endpoint. Endpoint and hop
inline predicates can also compare the final `PATH_LENGTH(p)` with an integer
literal or parameter. The search visits disjoint length ranges in increasing
order. Within each range the length tests have fixed truth values, so one
endpoint check and one hop predicate qualify all candidates in the range.
The ranges share the pair's selection quota and each range check counts
toward the statement's `max_states`. An empty walk satisfies a hop predicate
vacuously, but it must still pass endpoint predicates.

For example:

```gql
MATCH p = SHORTEST 2 GROUPS WALK (a)-[e:KNOWS WHERE PATH_LENGTH(p) >= 3
    AND e.region = a.region]->+(b)
RETURN EDGE_IDS(p)
```

Inline `NODE_IDS(p)` and `EDGE_IDS(p)` comparisons can also use an ID-list
parameter. Only one depth can have the corresponding list length, so the
executor enumerates complete histories just at those exceptional depths.
It charges every prefix explored there, even if the path does not qualify.
At other depths a list cannot compare equal, and the search uses BFS.
`max_states` still applies, but list parameter limits do not cap path length.
Path-dependent clause `WHERE` still runs after selection, without refilling
the quota.

## Bounded cycle traversal order

A read of the form `MATCH TRAIL (a)-[:LINK]->{1,2}(c)-[:CLOSE]->(a)
WHERE GRAPH_ID(a) = $a` can start at the closing edge instead of the
quantified term. Both terms must be anonymous, have different single edge
labels, and point in the same direction. The anchor must be a non-null
literal or parameter in the clause `WHERE`. Named paths, inline predicates,
local modes, composed patterns, path selectors other than `ALL`, Fabric mode,
and mutations retain the original traversal.

Automatic reversal requires table-level `SELECT` on nodes and edges, no
caller-active RLS, and statistics for an edge table estimated at 4,096 rows
or more. The estimated starting degree must be at least 32 and at least three
times the reverse estimate. The reverse endpoint column must have
most-common-value statistics with a peak estimated degree no higher than 32;
a small reverse starting degree alone does not qualify a graph with a
reverse hub. These estimates are cost hints, not filters or bounds on I/O.

The recursive enumerator still reads the authoritative graph in the statement
snapshot and charges every generated state against `max_states`. It restores
the original edge order in the path key before deduplication and paging.
Parallel-edge multiplicity and singleton bindings are unchanged. The number
of states can differ because fewer prefixes may be visited, so an exact
`max_states` threshold remains plan-dependent.

## Migration from the opt-in settings

Remove `pg_gql.enable_shortest_bfs`, `pg_gql.enable_shortest_layer_expand`, and
`pg_gql.enable_chunk_expand` assignments from application and server
configuration for automatic planning. All three deprecated settings remain
accepted through Phase 2. With Chunk Expand left `off`,
setting BFS and layer sharing both `off` temporarily restores authoritative
prefix enumeration where it is supported. For those two settings, `on` permits automatic selection,
it does not pin a plan. Explicitly enabling Chunk Expand retains the legacy route where
eligible. Existing callers with a tightly tuned `max_states` should handle
`54000` explicitly and use a bound appropriate to their resource policy.

## Acceptance and deferred work

`query_shortest` covers parallel/diamond ties, paths longer than 64 hops,
both directions, all modes,
anonymous endpoint grouping, zero-hop/cycle/lower-bound semantics, WHERE timing,
DISTINCT/output/prefix limits, 64-column results, actual spill/error cleanup,
cancellation/reuse and same-statement write visibility. Role changes verify
that a hidden direct edge and hidden intermediate node cannot change the
visible shortest result. The BFS cases cover the exact state budget,
inline and mixed endpoint ID constraints, batched reconstruction of
parallel-edge ties, exact state budgets for indistinguishable `DISTINCT`
ties, zero-hop metadata, lower-bound fallback with a shared state budget,
endpoint filters, RLS and ACLs. A hop filter that reads the start node
returns the same three paths in 12 BFS states versus 88 enumerated prefixes.
An inline edge filter removes
a visible shortcut before selection while preserving both visible shortest
ties and excluding paths hidden by RLS. The either-direction RLS cases
also check mixed edge orientations, hidden nodes and edges, a self-loop
counted once, and the error with `row_security=off`. For counted paths, a
direct edge plus 144 two-hop alternatives needs 28 states to select two
paths with depth-keyed `WALK`, instead of 172 states with the `TRAIL`
probe and enumeration on the same graph.
The directed cycle fixture needs 10 BFS states instead of 357 enumerated
prefixes. The either-direction `TRAIL` case on the same graph needs 23 BFS
states instead of 40 enumerated prefixes and preserves four shortest
results, counting both directions. With two self-loops and a bound of
10–12 hops, `ANY SHORTEST WALK` needs 22 BFS states instead of 8,191
enumerated prefixes to return a 10-hop path. Selecting the first three length
groups on the same loops with bounds 0–10 needs 12 BFS states instead of
2,047 enumerated prefixes to return all seven ties. `storage_query_shortest_visibility`
checks shortest lengths and exact ID arrays for distinct endpoints and for
positive cycles with BFS and enumeration across edge replacement and native
VACUUM under READ COMMITTED and REPEATABLE READ.
`query_autoplan` checks exact path bags against an independent SQL enumerator,
and `storage_query_autoplan_visibility` covers bidirectional BFS across
concurrent edge replacement and vacuum.

More general unbounded `WALK`, weighted search, other shortest selectors, graph
values, general path expressions, graph-specific CBO/Custom Scan and SQL/PGQ
remain unimplemented. These cases are feature-specific correctness acceptance,
not standards certification or hundred-million-node capacity measurements.
[Pattern INSERT](phase_2f_insert_en.md#path-selection-for-insert) and
[SET/REMOVE/DELETE](phase_2e_mutations_en.md#path-selection-for-mutation-inputs) use the
same selection rules. Quantified write inputs enumerate candidates before
writing; fixed write inputs use SQL selection.
