# Phase 2k: Combining Fixed MATCH Patterns

`gql.query` accepts up to four comma-separated fixed patterns in one `MATCH`,
with up to eight edge terms in total. Shared node or edge variables join
patterns by identity, regardless of textual order. Patterns without shared
variables form a Cartesian product, which predicates can filter. A common
label does not imply the same identity.
[Phase 2l](phase_2l_either_direction_en.md) also supports either-direction
terms within the same eight-edge total.

```sql
SELECT gql.create_graph('connected_example');
SELECT gql.create_node('connected_example', '{"name":"Ada"}');
SELECT gql.create_node('connected_example', '{"name":"Engine"}');
SELECT gql.create_node('connected_example', '{"name":"Grace"}');
SELECT gql.create_node('connected_example', '{"name":"London"}');
SELECT gql.create_edge('connected_example', '1', '2', 'MEMBER');
SELECT gql.create_edge('connected_example', '3', '2', 'LEADS');
SELECT gql.create_edge('connected_example', '2', '4', 'BASED_IN');

SELECT * FROM gql.query(
    'connected_example',
    'MATCH DIFFERENT EDGES membership = (person)-[:MEMBER]->(team),
           leadership = (manager)-[:LEADS]->(team),
           (team)-[:BASED_IN]->(office)
     WHERE GRAPH_ID(person) = $start
     RETURN NODE_IDS(membership), NODE_IDS(leadership), office.name',
    '{"start":1}'
) AS q(member_path gql.graphid[], lead_path gql.graphid[], office jsonb);
```

In this example both paths bind `team` to node 2; their ID arrays are
`{1,2}` and `{3,2}`. Repeated variables bind the same entity and must satisfy
all label and connectivity constraints. Each named path has its own `PATH_LENGTH`,
`NODE_IDS` and `EDGE_IDS` in left-to-right pattern order; a single-node pattern
has length zero and an empty edge array. Path names are unique in the `MATCH`
and cannot also name a node or edge.

The match mode goes immediately after `MATCH` and applies to all of its paths:

| Match mode | Effect |
| --- | --- |
| `DIFFERENT EDGES` | Each edge occurrence must have a different stored edge ID, even across paths or opposite traversals. Reusing an edge variable yields no match. Nodes may repeat. |
| `REPEATABLE ELEMENTS` | No graph-pattern-wide uniqueness constraint. This is also the behavior when the match mode is omitted. |

`DIFFERENT RELATIONSHIPS`, `DIFFERENT EDGE [BINDINGS]`, and
`DIFFERENT RELATIONSHIP [BINDINGS]` are synonyms for `DIFFERENT EDGES`.
`REPEATABLE ELEMENT [BINDINGS]` is a synonym for `REPEATABLE ELEMENTS`.

[Path modes](phase_2j_fixed_paths_en.md) still apply to each path independently.
For example, `MATCH REPEATABLE ELEMENTS TRAIL (...)` forbids edge reuse
within that trail, not across paths. These match modes also apply to
supported quantified matches and write inputs.

Every combination of matching bindings produces a row unless
`RETURN DISTINCT` merges equal projections. The planner uses parameterized SQL
joins on the authoritative tables, so every node and edge in the match,
including anonymous ones, is subject to the caller's RLS and statement
snapshot. Strict property casts are supported in `RETURN`; casts in `WHERE`
remain restricted to a single node pattern.

`max_rows` checks output after DISTINCT, not intermediate join work;
`max_states` only applies to quantified traversal. Explicit `ALL` is equivalent
to omitting the [search prefix](phase_2d_shortest_en.md).
`ANY` and shortest selectors apply to each path before joining
matches, checking cross-path edge uniqueness in `DIFFERENT EDGES`, and applying
clause `WHERE`, including in write inputs. Within-path edge uniqueness is
checked before selection. [`KEEP`](phase_2d_shortest_en.md#keep-g006-g007) can specify
a shared mode or selector instead of per-path prefixes. Ranked paths are
independent unless their inline predicates use
[singleton bindings or path metadata from other paths](phase_2m_boolean_where_en.md#non-local-inline-predicates-g041).
See [composing quantified paths](phase_2b_paths_en.md#composing-quantified-paths)
for matches containing a quantifier.
The read cardinality rule does not apply to
[SET/REMOVE/DELETE](phase_2e_mutations_en.md), which affect each target at most
once. [INSERT inputs](phase_2f_insert_en.md) have their own binding bound.
There is no storage format change.
