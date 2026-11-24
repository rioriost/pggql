# Phase 2m: Boolean WHERE Predicates

`WHERE` can combine comparisons, `expression IS [NOT] NULL` tests, and
[labeled predicates](phase_2h_node_labels_en.md) with `NOT`, `AND`, `OR`,
and parentheses. The tests bind tighter than `NOT`, then `AND`, then `OR`.
This applies to `gql.query` and the existing `MATCH` forms of `gql.execute`.
It does not add Boolean expressions to `RETURN` or mutation values.

```sql
SELECT * FROM gql.query(
    'people',
    'MATCH (n)
     WHERE NOT (n.disabled = TRUE) AND (n.region = $region OR n.region IS NULL)
     RETURN GRAPH_ID(n), n.name',
    '{"region":"APAC"}'
) AS q(id gql.graphid, name jsonb);
```

Only true predicates select rows. A comparison involving null produces
unknown, and `NOT` of unknown is still unknown. In the example, a missing
or JSON-null `disabled` property is therefore not selected. `IS NULL`
matches both a missing property and explicit JSON null, and `IS NOT NULL`
matches neither. Comparisons can use two supported expressions of the same
SQL type, such as `a.region = b.region`, without implicit type conversion.
`PATH_LENGTH` supports ordered integer comparisons as well as equality.
Parameters from every branch are resolved before execution.
Do not depend on SQL evaluation order or short-circuiting to guard a strict
property cast; the existing cast restrictions outside group expressions
still apply.

Clause and inline predicates share a budget of 32 leaf tests per query. An
entire labeled predicate counts as one test. Each predicate permits up to 32 nested `NOT`
operators and parenthesized groups along any branch, counted together.
A long `AND` or `OR` chain at one level does not count toward the nesting limit.

For quantified paths, only required top-level clause WHERE conjuncts referring solely
to the start node can reduce the seed set. A disjunction mixing the start
with the end or path stays intact. The full predicate qualifies complete
paths and does not change `max_states` accounting after seeding. Shortest
selectors still apply it after choosing the shortest path or ties.

In reads and write inputs, clause `WHERE` supports both
[mapped group lists](phase_2b_paths_en.md#group-variables) and horizontal aggregates.
For example, `WHERE (e.price * e.units) = $totals` compares the entire list
against a JSON array parameter. Use `=` or `<>` with another mapped list of the
same SQL array type or a JSON array parameter on either side. Comparisons preserve order,
duplicates, null entries, and nesting; each null entry matches a null entry
in the same position. Comparing to a null list yields unknown, and an empty
list satisfies `IS NOT NULL`. Comparing whole lists does not align their
underlying groups for a compound expression.

`WHERE SUM(e.price * e.units) > $minimum`
filters each selected match by its own `e` group.
`COUNT`, `SUM`, `AVG`, `MIN`, and `MAX` can use supported group member expressions.
Use `IS [NOT] NULL`, compare two aggregate results of the same SQL type, or
compare a scalar aggregate on the left with a compatible literal or parameter.
Nested group results retain their array shape and can be compared for equality
or inequality with the same type. Vertical aggregates such as `COUNT(*)` and
mapped lists or aggregates in inline or repeated-body predicates are unsupported.

These expressions read the matched members after path selection and join
qualification, before input paging or writes. Filtering does not refill a selector's
quota. These predicates use segmented enumeration even for a single term;
the normal `max_states` limit applies.

For pattern `INSERT`, [standalone-node and fixed-path matches](phase_2f_insert_en.md)
can use Boolean predicates without ID equality. The number of visible
bindings must stay within the default singleton or explicit batch bound.

## Phase 2u: Inline node predicates

Read-only matches and fixed matches that drive writes accept
`(n:Label WHERE n.property = $value)`.
Node labels and the inline condition must all match; if a node
variable is reused in a fixed match, each occurrence's condition must match.
The same null, comparison and cast rules apply (strict casts in predicates
still require a single fixed node pattern).

For quantified paths, a start-local condition prunes seeds. An end-local
condition qualifies possible endpoints before shortest selection, including
zero-hop paths, but does not stop expansion through a nonmatching node or
discount the explored prefixes. A separate clause WHERE still runs after
shortest selection.

## Phase 2w: Inline edge predicates

An edge in a read match or fixed match that drives a write accepts
`[e:Label WHERE e.property = $value]`.
Both the label and predicate must match. If a fixed pattern reuses an edge,
every occurrence's predicate applies, regardless of traversal direction.
Strict casts in edge predicates are not supported.

```sql
SELECT * FROM gql.query(
    'people',
    'MATCH ALL SHORTEST TRAIL p =
     (a)-[e:KNOWS WHERE e.active = TRUE]->{1,4}(b)
     WHERE GRAPH_ID(a) = $start AND GRAPH_ID(b) = $finish
     RETURN PATH_LENGTH(p), EDGE_IDS(p)',
    '{"start":1,"finish":9}'
) AS q(hops integer, edges gql.graphid[]);
```

In a quantified term, a local predicate on `e` refers to one edge,
and is a [group variable](phase_2b_paths_en.md#group-variables) outside the
quantifier. Every hop must satisfy the predicate on the authoritative edge
row under the caller's policies and snapshot, including with Chunk Expand
or fixed-endpoint BFS. Rejected hops do not consume states. A zero-hop
match needs no edge. Unlike a clause `WHERE`, the edge predicate restricts
the candidate paths **before** shortest selection.

## Non-local inline predicates (`G041`)

In fixed patterns and on singleton elements outside quantified terms and
repeated bodies, an inline predicate may reference other bindings in the
same match or supported named path metadata. The enclosing node or edge
may be anonymous, as in `(a)-[:LINK WHERE a.region = b.region]->(b)`.

In comma-separated fixed reads and write inputs, a ranked path's inline
predicates may use singleton bindings and named path or subpath metadata
(`PATH_LENGTH`, `NODE_IDS`, and `EDGE_IDS`) from paths written before or after it:

```gql
MATCH q = ANY (a)-[f:LINK WHERE f.region = e.region AND EDGE_IDS(q) <> EDGE_IDS(p)]->(b),
      p = (a)-[e:LINK]->(b)
RETURN GRAPH_ID(e), GRAPH_ID(f)
```

Referenced paths are evaluated first. The predicate filters `q` before it
spends its quota for each input binding combination and ordered endpoint pair.
A variable present in `q` refers to its current candidate; other singleton
variables come from the first path in the query that binds them. A named path
or subpath uses that path's own IDs, even when it shares variables with `q`.
Circular ranking dependencies are rejected (`0A000`). Shared binding joins,
cross-path edge uniqueness, cross-path predicates on unranked paths, and
clause `WHERE` still follow selection and do not refill a quota.

In a quantified match, non-local tests on an outer singleton qualify complete
candidates before shortest selection using exact enumeration, without pruning
or refunding explored states. An individually quantified edge may instead
test the current edge against a singleton already bound to its left, as in
`(a)-[e WHERE e.region = a.region]->{1,3}(b)`. The predicate filters each hop
during enumeration or [eligible fixed-endpoint BFS](phase_2d_shortest_en.md#fixed-endpoint-breadth-first-search).
In eligible unbounded single-term `WALK`, hop predicates may use both
original endpoint images, in forward expansion and reverse reachability.
Endpoint predicates that depend only on those images qualify the pair
before traversal. Inline tests of the final `PATH_LENGTH` qualify
[length ranges](phase_2d_shortest_en.md#unbounded-walk) before selection.
ID-list comparisons enumerate histories only at depths where a list can
compare equal; the other depths use BFS.
In [composed quantified matches](phase_2b_paths_en.md#composing-quantified-paths),
a complete candidate can use bindings from other paths before its own
selection, provided the ranking dependencies are acyclic. Paths that do not
feed into ranking can use mutual references, evaluated on the join before
deduplication.
In a [repeated body](phase_2b_paths_en.md#bounded-subpath-repetition), non-local
inline predicates and the body `WHERE` may test bindings from the current
iteration, including `PATH_LENGTH`, `NODE_IDS`, and `EDGE_IDS` on slices
named inside that body, and singletons already bound before the body.
Predicates that need only available bindings apply before accepting the iteration.

Both kinds of term filter can also use the ordered ID lists of groups from
completed terms and `PATH_LENGTH`, `NODE_IDS`, or `EDGE_IDS` on a named subpath
that ends at or before the term's left boundary. Zero hops or repetitions
produce empty group lists, not null. For example:

```gql
MATCH (head = (a)-[links:LINK]->{0,2}(b))
      -[:LINK WHERE links = $links AND NODE_IDS(head) = $nodes]->{1,3}(c)
RETURN GRAPH_ID(c)
```

These lists and slices stay the same on each hop or iteration of the later
term. Inside their own term, element variables still refer to the current
hop or iteration, not the group being built. Term filters cannot use
unfinished subpaths, whole-path metadata, or later bindings during expansion.
In reads and eligible write inputs, an individually quantified edge or repeated
body can use those values from the complete candidate instead:

```gql
MATCH ALL SHORTEST TRAIL p = (a)-[e:LINK WHERE e.active = TRUE AND e.region = b.region
                                AND PATH_LENGTH(p) <> 1]->{0,3}(b)
RETURN GRAPH_ID(a), GRAPH_ID(b), PATH_LENGTH(p)
```

Top-level `AND` conjuncts are placed independently: `e.active = TRUE` can
reject a hop during expansion, while the other two conjuncts above wait
for a complete candidate. A later-dependent `OR` or `NOT` stays intact.
Before the candidate competes for selection, a deferred predicate must be
true for every hop of the edge term or every iteration of the body. A false
or unknown result rejects the candidate; a zero-hop or zero-repeat term has
nothing to test. In a body `WHERE` or inline predicate, body variables refer
to the single elements of the iteration being tested. Evaluation uses the
caller's visibility and statement snapshot. Deferred checks neither prune
prefixes nor refund states already counted. The restriction on strict property casts in multi-element
predicates is unchanged.

For path-selective or paged fixed single-target writes, the original
selected witness is rechecked against the current target tuple without
refilling the selection or page. In quantified matches, an independently
recheckable target condition can use the current target tuple. A condition
that mixes mutable target values with witness values, or tests them inside
an optional term, uses a batched write instead. It preserves the original
qualification and fails with `40001` if a target changes concurrently.
