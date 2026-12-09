# Phase 2n: Experimental Chunk Expand

Bounded quantified `gql.query` matches normally join the authoritative edge
table by its source or target. During the
[migration to automatic planning](phase_2d_shortest_en.md#migration-from-the-opt-in-settings),
the deprecated `pg_gql.enable_chunk_expand = on` setting still lets eligible
reads enumerate candidates from `chunk-v2` base chunks and deltas.

```sql
BEGIN;
SET LOCAL pg_gql.enable_chunk_expand = on;
SELECT * FROM gql.query(
    'people',
    'MATCH TRAIL p = (a)-[:KNOWS]->{1,3}(b)
     WHERE GRAPH_ID(a) = $"start"
     RETURN GRAPH_ID(b), EDGE_IDS(p)',
    '{"start":1}'
) AS q(id gql.graphid, edges gql.graphid[]);
COMMIT;
```

The same eligibility check as `gql.walk` requires graph ownership, SELECT
access to the participating tables, and no active row filtering on those
tables. If that check fails, the query uses the authoritative edge join.
Non-owners and callers subject to RLS, including owners subject to `FORCE ROW
LEVEL SECURITY`, do not read private adjacency through `gql.query`. PostgreSQL
privilege checks and `row_security=off` semantics still apply. Fixed matches,
zero-hop-only patterns, and mutations are unaffected by the setting.

Since Phase 2q, `gql.query` uses `EXISTS` within each neighborhood to
check an authoritative edge's ID and other endpoint against the combined
base and present delta candidates. The current endpoint, next node, and
edge label still use the authoritative tables. A candidate repeated in
both layers cannot multiply an edge, and a stale candidate for a deleted
edge cannot match. This allows a semijoin without a separate candidate
sort. PostgreSQL chooses the actual plan.

An [either-direction term](phase_2b_paths_en.md) checks outgoing and incoming
neighborhoods separately, excluding self-loops from the incoming branch.
Both branches use regular PostgreSQL scans under the same statement
snapshot and the normal MVCC and SSI machinery. No security definer,
raw-buffer scan, or new storage format is introduced. `gql.walk`
retains its existing expansion implementation.

This route uses the same path modes, label filters, shortest selection and
limits as authoritative prefix enumeration, rather than BFS counting.
`ANY SHORTEST` may choose a different equal-length path. The limit on
path states does not cap the number of adjacency candidates examined;
a high-degree neighborhood can still require additional work or spill.
[`make bench-expand`](phase_2o_expand_benchmark_en.md) measures the strategies
side by side. The switch makes no performance guarantee and does not choose
a strategy by cost.
