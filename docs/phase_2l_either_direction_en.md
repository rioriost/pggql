# Phase 2l: Either-Direction Fixed MATCH

In a fixed read `MATCH`, `(a)-[e]-(b)` matches a stored directed edge in either
orientation. It can be mixed with `-[e]->` and `<-[e]-`, and works in connected
comma-separated patterns under the existing limits of four patterns and
eight edge terms total. Edge names and labels remain optional.

```sql
SELECT gql.create_graph('either_example');
SELECT gql.create_node('either_example', '{"name":"Ada"}');
SELECT gql.create_node('either_example', '{"name":"Grace"}');
SELECT gql.create_edge('either_example', '1', '2', 'KNOWS');

SELECT * FROM gql.query(
    'either_example',
    'MATCH p = (a)-[:KNOWS]-(b)
     WHERE GRAPH_ID(a) = $start
     RETURN b.name, NODE_IDS(p), EDGE_IDS(p)',
    '{"start":2}'
) AS q(neighbor jsonb, nodes gql.graphid[], edges gql.graphid[]);
```

The example finds Ada from node 2, returning node IDs `{2,1}` and edge IDs
`{3}`. When both orders of distinct endpoints satisfy the pattern, they are
separate matches, even if the endpoints are anonymous or omitted from the
projection. A self-loop has only one orientation. A reused edge variable
identifies the same stored edge, but each occurrence can traverse it in a
different direction. Named path metadata remains in left-to-right pattern order.

The SQL lowering uses `UNION ALL` over the authoritative edge table, skipping
self-loops in the reverse branch and retaining endpoint equality joins so the
PostgreSQL planner can consider the existing directional indexes. Both
orientations use the caller's RLS and statement snapshot for the edge and its
endpoints. `max_rows` limits output after DISTINCT, not join work.

There is no undirected storage or change to the storage format. Phase 2s
also adds either-direction terms to [bounded quantified paths](phase_2b_paths_en.md).
[SET/REMOVE/DELETE](phase_2e_mutations_en.md) also accept either-direction
matches. New edges in INSERT still require a direction.
