# Phase 2l: Either-Direction Fixed MATCH

ISO/IEC 39075:2024 §16.7 and §22.3 distinguish `<-[e]->` (left or right
directed) from `-[e]-` (any direction, including undirected). They match the
same edges on directed-only graphs. In fixed non-selective reads of
[typed open graphs](phase_2g_property_types_en.md#typed-open-graphs), the
any-direction pattern also matches stored undirected edges; the other form
does not. `MATCH`
also accepts `-[e]->`, `<-[e]-` and the abbreviated `->`, `<-`, `<->` and `-`
forms with no binding or label on the edge. Fixed and quantified patterns may
mix these forms on legacy graphs. Tilde alternatives remain unsupported.
The [Lean comparison](../formal/README.md) checks direction semantics against
the model, and the [SQL regression](../test/sql/query_graph_ddl.sql) checks
fixed reads of a mixed graph.

```sql
SELECT gql.create_graph('either_example');
SELECT gql.create_node('either_example', '{"name":"Ada"}');
SELECT gql.create_node('either_example', '{"name":"Grace"}');
SELECT gql.create_edge('either_example', '1', '2', 'KNOWS');

SELECT * FROM gql.query(
    'either_example',
    'MATCH p = (a)-[:KNOWS]-(b)
     WHERE GRAPH_ID(a) = $"start"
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

The directed-only SQL `gql.walk` helper excludes undirected edges even when
using compacted adjacency. Phase 2s also adds either-direction terms to
[bounded quantified paths](phase_2b_paths_en.md) on legacy graphs.
[SET/REMOVE/DELETE](phase_2e_mutations_en.md) also accept either-direction
matches on legacy graphs. Typed open graphs still require SQL loading and
do not support GQL `INSERT` or quantified/selected path reads.
