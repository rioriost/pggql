# pggql Performance & Indexing Tuning Guide

**English** | [日本語](tuning_guide_ja.md)

`pggql` is architected to achieve **graph traversal and transactional performance matching or exceeding Neo4j and Apache AGE using PostgreSQL's native indexing (`nbtree` and `gin`) combined with dedicated Table Access Methods (`graph_node_am` and `graph_edge_am`)—without requiring a custom Index Access Method (Index AM)**.

This guide explains the architectural rationale behind that design and provides database administrators (DBAs) and operators with practical tuning recipes for OLTP write-heavy workloads, low-latency multi-hop traversals, and large-scale graph analytics.

---

## Table of Contents

1. [Why PostgreSQL Native Indexing Is Sufficient](#1-why-postgresql-native-indexing-is-sufficient)
2. [Default Schema and Indexes Created Automatically](#2-default-schema-and-indexes-created-automatically)
3. [Workload-Specific Native Index Recipes](#3-workload-specific-native-index-recipes)
4. [Statistics (`ANALYZE`), `VACUUM`, and Adjacency Compaction](#4-statistics-analyze-vacuum-and-adjacency-compaction)
5. [`pg_gql` Execution Parameters (GUCs) & Query Guardrails](#5-pg_gql-execution-parameters-gucs--query-guardrails)
6. [Recommended PostgreSQL Server Parameters](#6-recommended-postgresql-server-parameters)
7. [Diagnosing Execution Plans (`EXPLAIN (ANALYZE, BUFFERS)` & `auto_explain`)](#7-diagnosing-execution-plans-explain-analyze-buffers--auto_explain)

---

## 1. Why PostgreSQL Native Indexing Is Sufficient

Some graph databases introduce custom index structures or per-backend in-memory adjacency caches. In `pggql`, **relying on PostgreSQL's native `nbtree` and `gin` Index Access Methods rather than building a custom Index AM is the optimal choice for performance, write throughput, and operational reliability** for four fundamental reasons:

### 1.1 64-bit `gql.graphid` and Direct C-Level B-Tree Traversal (`GqlBfsDirect`)

- Vertex and edge identifiers (`gql.graphid`) are fixed-width 64-bit integers backed by PostgreSQL's native `btint8cmp` comparator and `btint8sortsupport`. Lookups compare 8-byte integers directly in CPU registers with zero varlena or collation overhead.
- For fixed-endpoint shortest-path and bounded-hop queries, `pggql`'s C-level `CustomScan` operator (`GqlBfsDirect`) bypasses per-hop SQL/SPI execution and **traverses `nodes_pkey`, `outgoing`, and `incoming` B-Tree indexes directly from C** using bidirectional breadth-first search.
- As a result, `pggql` delivers **0.077–0.186 ms** shortest-path latencies on LDBC SNB (`is3`, `ic13`) and bounded shortest-path benchmarks—outperforming both Neo4j 5.26 (`0.594–4.654 ms`) and Apache AGE 1.8.0 when graph cache rebuilds are required.

### 1.2 Zero-Heap-Fetch Multi-Hop Expansion via `INCLUDE` Covering Indexes

- PostgreSQL's `nbtree` natively supports non-key `INCLUDE` payload columns stored directly in B-Tree leaf pages, paired with Visibility Map (`VM`) checks for **Index-Only Scans**.
- `pggql`'s default edge indexes—`outgoing (source, id) INCLUDE (target)` and `incoming (target, id) INCLUDE (source)`—embed the neighbor vertex ID (`target` / `source`) in the index leaf tuple. Multi-hop expansions read neighbor IDs **purely from B-Tree leaf pages without touching the `edges` table**.

### 1.3 Dedicated Table AMs (`graph_node_am` / `graph_edge_am`) with Partial Tuple Decoding & 1-Pass Label Filtering

- When queries do inspect vertex or edge rows, `pggql`'s custom Table Access Methods (`graph_node_am` and `graph_edge_am`) eliminate heap bottlenecks:
  - **Partial Tuple Decoding**: Only the columns required by the query are decoded; `jsonb` property payloads are skipped entirely when scanning topology or labels.
  - **1-Pass Inline Edge Label Filtering**: Edge scans match 1-byte-header varlena edge labels inline before decoding endpoints or properties.
- With only the default indexes, `pggql` outperforms **Neo4j by up to 10x** and **Apache AGE by up to 225x** on LSQB (`q1`–`q5`) and LDBC SNB BI (`bi2`, `bi3`, `bi11`, `bi19`) workloads.

### 1.4 Why a Custom Index AM Would Be Counterproductive

Implementing a separate custom graph Index AM would introduce severe drawbacks:

1. **Higher OLTP Write Amplification**:
   Maintaining custom secondary graph index structures increases WAL volume and page-lock contention on every edge `INSERT` and `DELETE`. With its lean native B-Tree indexes, `pggql` achieves **1,290–2,065 write-only TPS** (up to **5,800+ TPS** on 4–8 CPUs) and **5,777 mixed read/write TPS**, far ahead of Neo4j (**444–1,556 write TPS**) and Apache AGE (**292–515 write TPS**).
2. **Full Compatibility with PostgreSQL's Storage Ecosystem**:
   Using native `nbtree` and `gin` preserves out-of-the-box support for crash recovery (WAL), streaming replication, physical backups, `CREATE INDEX CONCURRENTLY`, B-Tree deduplication, `VACUUM`, `amcheck` verification, parallel index scans, and the PostgreSQL cost-based query planner.

---

## 2. Default Schema and Indexes Created Automatically

Running `CREATE PROPERTY GRAPH <graph>` or `SELECT gql.create_graph('<graph>')` automatically provisions the `<graph>` schema with the following tables and native indexes:

| Table | Access Method | Default Indexes Created Automatically | Purpose |
| --- | --- | --- | --- |
| `<graph>.nodes` | `graph_node_am` | `nodes_pkey PRIMARY KEY (id)` | O(log N) vertex lookup by `gql.graphid` and vertex existence verification in `GqlBfsDirect` |
| `<graph>.edges` | `graph_edge_am` | `edges_pkey PRIMARY KEY (id)`<br>`outgoing (source, id) INCLUDE (target)`<br>`incoming (target, id) INCLUDE (source)` | Edge ID lookup and forward/reverse **Index-Only Scan** / `GqlBfsDirect` bidirectional traversal |
| `<graph>._ids` | `heap` | `_ids_pkey PRIMARY KEY (id)`<br>`_ids_id_kind_key UNIQUE (id, kind)` | Graph-wide identity ledger (configured with `autovacuum_analyze_threshold = 1000`) |
| `<graph>._adj_base` | `heap` | `_adj_base_pkey PRIMARY KEY (node_id, incoming, upper_id)` | Compacted `chunk-v2` adjacency list chunks |
| `<graph>._adj_delta` | `heap` | `_adj_delta_pkey PRIMARY KEY (node_id, incoming, edge_id)` | Differential adjacency log recorded on edge `INSERT` / `DELETE` |

> **Rule of Thumb**: For single-label or untyped traversals, fixed-endpoint shortest paths, and write-intensive OLTP workloads, **the default indexes require no additional index DDL**.

---

## 3. Workload-Specific Native Index Recipes

Depending on graph scale (millions to ratusan of millions of edges) and query patterns, operators can add standard PostgreSQL indexes using `CREATE INDEX [CONCURRENTLY]`. On live production systems, always include `CONCURRENTLY`.

### 3.1 Recipe 1: Multi-Label High-Fanout Traversals (Covering Label Indexes)

**Target Workload**: Graphs where high-degree vertices connect to many different edge labels, and queries filter by specific edge labels across 2–4+ hops (e.g., `-[:KNOWS]->` or `-[:HAS_TAG]->` in LDBC SNB Interactive `ic6`, `ic9`, `ic13`).

Because the default `outgoing (source, id) INCLUDE (target)` index does not include `label`, filtering by edge label on high-degree hubs may touch the `edges` table. Adding **label-aware covering indexes** turns multi-hop labeled traversals into pure Index-Only Scans:

```sql
-- Outgoing (source -> target) label-aware covering index
CREATE INDEX CONCURRENTLY edge_path_by_source_label
    ON my_graph.edges (source, label) INCLUDE (target, id);

-- Incoming (target <- source) label-aware covering index
CREATE INDEX CONCURRENTLY edge_path_by_target_label
    ON my_graph.edges (target, label) INCLUDE (source, id);
```

- **Measured Impact (LDBC SNB SF1: 3.08M vertices, 6.00M edges)**:
  - Cuts `ic6` p95 latency by **54%** (`36.5 ms` → `16.9 ms`).
  - Cuts `ic13` (fixed-endpoint shortest path) p95 latency by **89%** (`43.2 ms` → `4.6 ms`).
- **Write Trade-Off**:
  - Increases edge mutation WAL volume by **8.5%–21.5%** per commit and occupies **~661–677 MiB** on SF1. Recommended for read-heavy and mixed analytical/interactive deployments.

#### Lowering Write Overhead with Partial Covering Indexes

If only one or two edge labels dominate your critical read queries (e.g., `KNOWS` and `HAS_TAG`), use a PostgreSQL **partial covering index** (`WHERE label = '...'`) to avoid indexing cold edge types:

```sql
CREATE INDEX CONCURRENTLY idx_edges_knows_source
    ON my_graph.edges (source) INCLUDE (target, id)
    WHERE label = 'KNOWS';

CREATE INDEX CONCURRENTLY idx_edges_knows_target
    ON my_graph.edges (target) INCLUDE (source, id)
    WHERE label = 'KNOWS';
```

- **Measured Impact (LDBC SNB SF1 Mixed Read/Write)**:
  - Reduces additional index storage from **677 MiB to 82 MiB (~8x smaller)** and limits WAL overhead to **+11%** while still cutting `ic6` execution p95 by **46%**.

---

### 3.2 Recipe 2: Label-First Analytical Aggregations & Pattern Counting

**Target Workload**: Unanchored analytical queries that scan all edges of a given label to count star patterns, chains, or cycles (e.g., LSQB `q1`–`q5` and BI batch aggregations).

```sql
CREATE INDEX CONCURRENTLY edge_by_label_source
    ON my_graph.edges (label, source) INCLUDE (target, id);

CREATE INDEX CONCURRENTLY edge_by_label_target
    ON my_graph.edges (label, target) INCLUDE (source, id);
```

- Pairs with `pg_gql.enable_fixed_leaf_count` and `pg_gql.enable_fixed_cycle_count` so PostgreSQL scans a contiguous slice of the B-Tree for each edge label via an Index-Only Scan.

---

### 3.3 Recipe 3: Accelerating Vertex Label Filtering (GIN Index)

**Target Workload**: Graphs with many distinct vertex labels where queries frequently anchor on vertex label conjunctions such as `MATCH (n:Person&Employee)` without an ID predicate.

Because `<graph>.nodes.labels` is stored as `text[]`, a standard GIN index accelerates label containment lookups:

```sql
CREATE INDEX CONCURRENTLY nodes_labels_gin_idx
    ON my_graph.nodes USING gin (labels);
```

---

### 3.4 Recipe 4: Indexing Vertex and Edge Properties (Expression B-Tree & JSONB GIN Indexes)

**Target Workload**: Queries that locate starting vertices by property values, such as `WHERE n.email = 'alice@example.com'` or `WHERE n.created >= 1700000000`.

#### (A) Exact Match, Range Scans, and Ordering on Specific Properties (B-Tree Expression Index)

Create a B-Tree expression index (optionally partial) on frequently queried property keys:

```sql
-- Exact-match lookup on a string property (e.g., email)
CREATE INDEX CONCURRENTLY nodes_email_idx
    ON my_graph.nodes ((properties->>'email'))
    WHERE properties ? 'email';

-- Range scan + descending sort on a numeric/timestamp property (e.g., created)
CREATE INDEX CONCURRENTLY nodes_created_idx
    ON my_graph.nodes (((properties->>'created')::bigint) DESC)
    WHERE properties ? 'created';
```

#### (B) Ad-Hoc JSONB Property Containment Queries (GIN Index)

When queries filter on arbitrary combinations of `jsonb` properties, create a `jsonb_path_ops` GIN index:

```sql
CREATE INDEX CONCURRENTLY nodes_properties_gin_idx
    ON my_graph.nodes USING gin (properties jsonb_path_ops);
```

---

## 4. Statistics (`ANALYZE`), `VACUUM`, and Adjacency Compaction

To keep PostgreSQL's cost-based planner and Index-Only Scans running at peak efficiency, incorporate the following three maintenance practices:

### 4.1 Run `VACUUM (ANALYZE)` Immediately After Bulk Loads (Mandatory)

If a graph is analyzed while empty or tiny and then bulk-loaded with millions of vertices and edges, stale statistics can cause the planner to choose sequential scans or suboptimal join orders, and unset Visibility Map (`VM`) bits will force heap fetches during Index-Only Scans.

Always run `VACUUM (ANALYZE)` after bulk data ingestion:

```sql
VACUUM (ANALYZE)
    my_graph.nodes,
    my_graph.edges,
    my_graph._ids,
    my_graph._adj_base,
    my_graph._adj_delta;
```

- **Measured Impact**: In concurrent write benchmarks, updating statistics on a growing `_ids` ledger switches foreign-key validation from a cached Seq Scan (`341` buffer hits / `1.379 ms`) to an Index Scan (`4` buffer hits / `0.002 ms`), increasing 4-CPU write throughput from **2,137 TPS to 5,856 TPS (~2.7x)** (`pggql` also sets `autovacuum_analyze_threshold = 1000` on `_ids` by default to prevent premature tiny-table plans).

### 4.2 Compacting Differential Adjacency Logs (`gql.compact`)

Every edge `INSERT` and `DELETE` appends an entry to `<graph>._adj_delta`. While standard B-Tree traversals read `edges` indexes directly, heavy edge churn causes `_adj_delta` to grow over time, and `pg_gql.enable_chunk_expand = on` relies on compacted chunks in `_adj_base`.

Schedule periodic online compaction followed by `VACUUM`:

```sql
-- Compact up to 1,024 dirty adjacency chunks from _adj_delta into _adj_base per call.
-- Repeat until the returned count reaches 0.
SELECT gql.compact('my_graph', 1024);

-- Reclaim dead tuples from retired delta entries and old chunks
VACUUM (ANALYZE) my_graph._adj_base, my_graph._adj_delta;
```

- The second argument to `gql.compact(p_graph, p_max_chunks)` (default `128`, range `1`–`65536`) bounds the work per transaction so compaction can run incrementally alongside live traffic without long locks.

---

## 5. `pg_gql` Execution Parameters (GUCs) & Query Guardrails

### 5.1 Planner and Executor GUCs

All performance optimizations are enabled (`on`) by default. Operators can toggle them per session (`SET`) or in `postgresql.conf` for diagnostics or specialized workloads:

| GUC Parameter | Default | Description |
| --- | --- | --- |
| `pg_gql.enable_custom_scan` | `on` | Enables native C `CustomScan` operators such as `GqlBfsDirect`. Keep `on` in production. |
| `pg_gql.enable_shortest_bfs` | `on` | Automatically selects bidirectional B-Tree BFS for eligible fixed-endpoint shortest-path and reachability queries. |
| `pg_gql.enable_shortest_layer_expand` | `on` | Enables frontier layer deduplication and shared neighborhood reads during recursive path enumeration. |
| `pg_gql.enable_fixed_leaf_count` | `on` | Pushes down degree/fanout aggregation for leaf vertices in fixed-length `COUNT(*)` patterns. |
| `pg_gql.enable_fixed_cycle_count` | `on` | Pushes down cycle-closing aggregation for fixed-length cycle `COUNT(*)` queries (triangles, 4-cycles). |
| `pg_gql.enable_chunk_expand` | `off` | Uses compacted `_adj_base` (`chunk-v2`) adjacency chunks for expansion (optional for static, read-mostly graphs after `gql.compact()`). |
| `pg_gql.home_graph` | `NULL` | Default session graph name when `p_graph => NULL` or `SESSION SET GRAPH` is used. |

### 5.2 Per-Query Resource Guardrails in `gql.query()` & `gql.execute()`

To protect multi-tenant or user-facing systems from runaway traversals, pass explicit row/state bounds to `gql.query()` and combine with PostgreSQL's `statement_timeout`:

```sql
SET LOCAL statement_timeout = '5s';

SELECT * FROM gql.query(
    p_graph      => 'my_graph',
    p_query      => 'MATCH p = ANY SHORTEST (a)-[:KNOWS]->{1,16}(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 999 RETURN PATH_LENGTH(p) AS hops',
    p_parameters => '{}'::jsonb,
    p_max_rows   => 10000,   -- Maximum result rows returned (default: 100000)
    p_max_states => 100000   -- Maximum quantified-path states expanded (default: 100000)
) AS t(hops integer);
```

---

## 6. Recommended PostgreSQL Server Parameters

Because `pggql` executes inside PostgreSQL's storage and execution engine, standard `postgresql.conf` tuning directly benefits graph workloads:

| Parameter | Recommended Range | Impact on Graph Workloads |
| --- | --- | --- |
| `shared_buffers` | **25%–40%** of system RAM | Keeps `nodes`, `edges`, and the `outgoing` / `incoming` B-Tree indexes resident in memory for zero-I/O `GqlBfsDirect` and Index-Only Scans. |
| `work_mem` | **16MB–64MB** (`128MB–256MB` per session for heavy BI queries) | Prevents temporary file spills during multi-hop Hash Joins, recursive CTE working tables, and `COUNT(DISTINCT ...)` aggregations. |
| `effective_cache_size` | **50%–75%** of system RAM | Informs the planner of OS page cache availability, encouraging Index-Only Scans over sequential scans. |
| `random_page_cost` | **`1.1`** on SSD / NVMe storage | Lowers the assumed cost of random index page lookups from the HDD-era default (`4.0`), ensuring B-Tree index scans are chosen for selective graph traversals. |
| `max_parallel_workers_per_gather` | **2–4** for analytical queries | Enables parallel execution across full-graph scans and pattern aggregations (LSQB / BI). Set to `0`–`2` for high-concurrency sub-millisecond OLTP workloads. |

---

## 7. Diagnosing Execution Plans (`EXPLAIN (ANALYZE, BUFFERS)` & `auto_explain`)

Operators can inspect both the outer SQL plan (including `GqlGraphScan` `CustomScan`) and the nested SPI plans generated inside `gql.query()`:

### 7.1 Inspect Outer SQL Plans & `GqlGraphScan` CustomScan

```sql
-- 1. Verify outer SQL plan and planner row estimation (via SUPPORT gql._query_support)
EXPLAIN (ANALYZE, BUFFERS)
SELECT * FROM gql.query(
    'my_graph',
    'MATCH p = ANY SHORTEST (a {id: 1})-[:KNOWS]->{1,6}(b {id: 42}) RETURN PATH_LENGTH(p) AS hops'
) AS t(hops integer);

-- 2. Verify parallel-aware GqlGraphScan CustomScan on backing graph tables
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(properties) FROM my_graph.edges;
```

### 7.2 Profile Nested SQL Plans & Buffer Hits with `auto_explain`

To inspect the physical B-Tree index scans (`Index Only Scan` and `Heap Fetches`) inside `gql.query()`, enable PostgreSQL's built-in `auto_explain` module for nested statements:

```sql
LOAD 'auto_explain';
SET client_min_messages = 'log';
SET auto_explain.log_min_duration = 0;
SET auto_explain.log_nested_statements = on;
SET auto_explain.log_analyze = on;
SET auto_explain.log_buffers = on;

SELECT * FROM gql.query(
    'my_graph',
    'MATCH (a:Person {id: 1})-[:KNOWS]->{1,3}(b:Person) RETURN b.id AS id'
) AS t(id bigint);
```

**What to Look For**:
- **Direct C Execution (`GqlBfsDirect` / `execute_fixed_count`)**: Fixed-endpoint shortest-path queries and eligible fixed-pattern `COUNT(*)` queries execute directly against the B-Tree / Table AM in C without emitting nested SPI SQL statements.
- **`Index Only Scan using outgoing on edges` (with `Heap Fetches: 0`)**: Confirms that multi-hop SQL expansion is satisfied entirely from B-Tree leaf pages. If `Heap Fetches` is high, run `VACUUM (ANALYZE) my_graph.edges;` to refresh the Visibility Map.

---

## Related Documentation

- [Graph Engine Benchmark Report (`pggql` vs. Neo4j vs. Apache AGE)](engine_comparison_en.md)
- [System Architecture & Design Specification](postgresql_iso_gql_engine_design_en.md)
- [Transactional Storage, Table AMs, Compaction & RLS](phase_1_storage_en.md)
- [Cost-Based Optimizer & Automatic Planning](phase_2_cbo_en.md)
