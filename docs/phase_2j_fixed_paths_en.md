# Phase 2j: Fixed Multi-Hop MATCH

On the working graph, non-selective fixed `gql.request` paths can exceed
128 written edge terms. Direct `gql.query` paths retain the 64-term limit.
Selective, quantified, and write paths retain their original limits.
Each term has its own direction and optional edge label. Label tests, named or
anonymous nodes and edges, and intermediate bindings work anywhere in the
chain. This extends the read frontend without changing the storage format.
For fixed request matches, the SQL planner counts each path's starting node
and each written edge term toward its width threshold of 64. This also covers
multiple node-only patterns. Above the threshold, the plan anchors each new
scan to an earlier endpoint when available. Within a path over 64 edge terms,
repeated uses of the same edge with the same ordered
named endpoints share one orientation lookup; they still count as separate
path occurrences. Beyond the earlier 128-term or 128-pattern boundary,
bounded scans carry typed arrays between candidate stages and across clauses.
Only the bindings needed by the next SQL expression are restored as aliases.
Local scalar qualification still precedes inherited identity joins and
optional fallback. The [conformance audit](phase_2_features_en.md#minimum-conformance-audit-242)
distinguishes checked high-density requests from general distinct-binding width.
The internal cursors for these wide matches run without JIT; the caller's
PostgreSQL setting is unchanged.
[Phase 2k](phase_2k_connected_patterns_en.md) extends fixed reads to multiple
patterns in the same `MATCH`.
[Phase 2l](phase_2l_either_direction_en.md) adds either-direction edge terms.

```sql
SELECT gql.create_graph('fixed_example');
SELECT gql.create_node('fixed_example', '{"name":"Ada"}');
SELECT gql.create_node('fixed_example', '{"name":"Engine"}');
SELECT gql.create_node('fixed_example', '{"name":"Grace"}');
SELECT gql.create_edge('fixed_example', '1', '2', 'MEMBER');
SELECT gql.create_edge('fixed_example', '3', '2', 'LEADS');

SELECT * FROM gql.query(
    'fixed_example',
    'MATCH p = ACYCLIC (person)-[:MEMBER]->(team)<-[lead:LEADS]-(manager)
     WHERE GRAPH_ID(person) = $"start"
     RETURN team.name, manager.name, LABEL(lead), NODE_IDS(p), EDGE_IDS(p)',
    '{"start":1}'
) AS q(team jsonb, manager jsonb, role_label text, nodes gql.graphid[], edges gql.graphid[]);
```

In the example, the node IDs are `{1,2,3}` and the edge IDs are `{4,5}`:
paths are reported left to right, regardless of stored edge direction.
`PATH_LENGTH`, `NODE_IDS`, and `EDGE_IDS` describe every position, including
repeats. A repeated node or edge variable refers to the same entity and must
satisfy every occurrence's label and connectivity conditions. Distinct or
anonymous variables do not by themselves require distinct identities. Parallel edges
produce separate matches unless `RETURN DISTINCT` merges their projections.

Fixed paths accept the same modes as bounded quantified paths:

| Mode | Repetition within one path |
| --- | --- |
| `WALK` | Nodes and edges may repeat; the same as omitting the mode on a fixed path. |
| `TRAIL` | Edge IDs must be distinct, regardless of traversal direction. Nodes may repeat. |
| `SIMPLE` | Node IDs must be distinct except that the first and last may be equal. |
| `ACYCLIC` | All node IDs must be distinct, including the first and last. |

`MATCH p = TRAIL (...)` and the original `MATCH TRAIL p = (...)` syntax both
work. The mode applies only to its own pattern in a comma-separated `MATCH`.
Use the [match mode](phase_2k_connected_patterns_en.md) `DIFFERENT EDGES` to
require distinct edges across paths. These rules also apply to fixed
`MATCH` clauses that qualify writes, not to the creation pattern in `INSERT`.

The planner lowers the chain to parameterized inner joins on the authoritative
node and edge tables. Every participating entity, including intermediate and
anonymous ones, must be visible under the caller's RLS and statement snapshot.
Existing `WHERE` comparisons can reference any bound variable. Strict property
casts work in `RETURN` and, for non-selective fixed reads, in
[compound WHERE comparisons and null tests](phase_2a_query_en.md#compound-comparisons-in-fixed-match-where).

On fixed paths, `max_rows` limits final returned rows, but does not
bound intermediate join work. `max_states` applies only to quantified
traversal. A single fixed read pattern accepts
[shortest selectors](phase_2d_shortest_en.md); every admitted path has the
same length, and selection precedes clause `WHERE`. Mixing fixed terms
with quantified terms uses the
[quantified reference plan](phase_2b_paths_en.md#mixed-fixed-and-quantified-segments).
[Fixed-path mutations](phase_2e_mutations_en.md) can use these joins to qualify
a single target variable, affecting each target at most once. There are no
new graph-specific operators or optimizer guarantees.
