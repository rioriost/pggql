# Phase 2j: Fixed Multi-Hop MATCH

`gql.query` matches a single fixed chain of up to eight directed edge terms.
Each term has its own direction and optional edge label. Label tests, named or
anonymous nodes and edges, and intermediate bindings work anywhere in the
chain. This extends the read frontend without changing the storage format.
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
     WHERE GRAPH_ID(person) = $start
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
casts work in `RETURN`, not in `WHERE` on a pattern containing edges.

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
