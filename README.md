<div align="center">

# pggql

### High-Performance ISO GQL Graph Database Engine for PostgreSQL

<p>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT%20%2F%20PostgreSQL-blue.svg" alt="License: MIT / PostgreSQL"></a>
  <a href="https://www.iso.org/standard/76120.html"><img src="https://img.shields.io/badge/ISO%2FIEC%2039075%3A2024-GQL%20(236%2F236%20Annex%20D)-007ec6.svg" alt="ISO GQL"></a>
  <a href="https://www.postgresql.org/"><img src="https://img.shields.io/badge/PostgreSQL-18%20%7C%2019-336791.svg" alt="PostgreSQL 18 | 19"></a>
  <a href="https://hub.docker.com/r/rioriost/pggql"><img src="https://img.shields.io/badge/Docker%20Hub-rioriost%2Fpggql-2496ED?logo=docker&logoColor=white" alt="Docker Hub: rioriost/pggql"></a>
  <a href="formal/README.md"><img src="https://img.shields.io/badge/Verified-Lean%204%20%7C%20Frama--C%20%7C%20CBMC%20%7C%20TLA%2B-2ea44f.svg" alt="Formal Verification"></a>
</p>

<p>
  <strong>English</strong> | <a href="README.ja.md">日本語</a>
</p>

<p>
  <a href="#-what-is-pggql">Overview</a> •
  <a href="#-why-pggql">Features</a> •
  <a href="#-comparison-with-neo4j--apache-age">Comparison</a> •
  <a href="#-performance--benchmarks">Benchmarks</a> •
  <a href="#-user-guide">User Guide</a> •
  <a href="#-quick-start">Quick Start</a> •
  <a href="#-data-migration--bulk-loading-pggql-tools">Migration</a> •
  <a href="#-indexing--performance-tuning-for-operators">Tuning Guide</a> •
  <a href="#-developer-guide">Developer Guide</a> •
  <a href="#-documentation">Documentation</a>
</p>

</div>

---

## 🌐 What is pggql?

**pggql** (`CREATE EXTENSION pg_gql`) is a PostgreSQL-native property graph database extension built from the ground up for **ISO GQL (ISO/IEC 39075:2024 + Cor. 1:2026)**—the official international standard query language for property graphs.

Unlike bolt-on relational wrappers or external graph servers that require dual-database synchronization, **pggql embeds a dedicated graph storage and execution engine directly inside PostgreSQL**. It combines custom node and edge Table Access Methods (`gql_node` / `gql_edge`), compressed adjacency chunks (`chunk-v2`) with mutable deltas, a graph-aware cost-based optimizer, and hardware-speed C execution operators (`GqlBfsDirect`, `execute_fixed_count`, and parallel `GqlGraphScan` CustomScan). Every graph read and write participates natively in PostgreSQL **MVCC**, **WAL**, **Point-in-Time Recovery (PITR)**, **physical streaming replication**, **Serializable Snapshot Isolation (SSI)**, and **Row-Level Security (RLS)**.

---

## ✨ Why pggql?

- **Complete ISO GQL Standard Coverage**: Implements the ISO/IEC 39075:2024 + Cor. 1:2026 minimum conformance profile (`GC04` + `GG01`) and **all 236 Annex D optional feature IDs**—including schema-free open graphs (`ANY`), strict closed graph types (`PROPERTY GRAPH { ... }`), named graph types, rich path modes (`WALK`, `TRAIL`, `SIMPLE`, `ACYCLIC`), shortest-path selectors (`ALL SHORTEST`, `ANY SHORTEST`, `SHORTEST k`, `SHORTEST k GROUPS`), quantified & segmented paths, `CALL` procedures, `LET`/`FOR`/`FILTER`, and transactional mutations (`INSERT`, `SET`, `REMOVE`, `DETACH DELETE`).
- **Faster than Neo4j & Apache AGE**: Direct B-Tree bidirectional BFS (`GqlBfsDirect`), single-pass native pattern aggregation (`execute_fixed_count`), unrolled bounded path plans, and parallel `CustomScan` (`GqlGraphScan`) deliver lower traversal latency and **3×–14× higher concurrent ACID transaction throughput** than Apache AGE 1.8.0 and Neo4j 5.26.33 on LDBC SNB, LSQB, and BI workloads.
- **Native Table Access Methods & MVCC Storage**: Dedicated `gql_node` and `gql_edge` Table AMs store compact native records on standard 8 KiB PostgreSQL pages with heap-compatible MVCC headers, core TOAST integration, zero-copy inline attribute borrowing, and snapshot-safe batch adjacency compaction.
- **Fine-Grained Row-Level Security (RLS)**: Multi-tenant node and edge `USING` / `WITH CHECK` policies are enforced at every hop and pattern position—including inside native C BFS and single-pass aggregation operators—guaranteeing that traversals never leak or route through unauthorized vertices or edges.
- **Hybrid SQL + GQL Composition**: Invoke GQL seamlessly inside standard SQL queries with `PARALLEL SAFE` execution, planner cardinality support (`SUPPORT gql._query_support`), named parameters, and direct `DestTuplestore` result streaming.
- **Formally Verified Correctness & Safety**: Core GQL pattern matching, path modes, shortest-path selection, type-binding monotonicity, and optimizer equivalence rewrites are machine-checked in **Lean 4** (zero `sorry` axioms), complemented by **Frama-C WP (Z3)**, **CBMC**, and **TLA+** specifications.

---

## ⚖️ Comparison with Neo4j & Apache AGE

| Capability | **pggql** (`pg_gql`) | **Apache AGE** | **Neo4j Community** |
| :--- | :--- | :--- | :--- |
| **Query Language Standard** | **ISO/IEC 39075:2024 GQL** (Minimum Conformance + all 236 Annex D features) | openCypher subset | Cypher (partial GQL compatibility) |
| **Deployment Architecture** | **In-process PostgreSQL Extension** (PostgreSQL 18 & 19) | In-process PostgreSQL Extension | Separate JVM Database Server |
| **Graph Schema Modes** | **Both** Schema-free Open Graphs (`ANY`) **and** Strict Closed Graph Types (DDL) | Schema-free labels | Schema-free with optional constraints |
| **Storage Engine** | **Dedicated Node/Edge Table AMs** + Compressed Adjacency (`chunk-v2`) + B-Tree | Standard PostgreSQL Heap + `agtype` | Custom Native Graph Store |
| **SQL + Graph Composition** | **Native SQL functions**, `PARALLEL SAFE`, planner `SUPPORT`, `CustomScan` | `cypher()` set-returning function | Requires external connector / FDW |
| **Transactions & Isolation** | **Full PostgreSQL ACID, MVCC, SSI (`SERIALIZABLE`), WAL & PITR** | PostgreSQL ACID & MVCC | Read Committed (default), separate WAL |
| **Multi-Tenant Security (RLS)** | **Native PostgreSQL Node & Edge RLS** enforced at every traversal hop | Manual underlying table policies | Enterprise Edition only (RBAC) |
| **Formal Verification** | **Lean 4** (semantics/optimizer) + **Frama-C / CBMC** (memory) + **TLA+** (concurrency) | None | None |
| **License** | **MIT / PostgreSQL** | Apache-2.0 | GPLv3 (Community) / Commercial |

---

## 🚀 Performance & Benchmarks

All benchmarks run in identical, isolated 2-CPU, 2-GiB Linux ARM64 virtual machines on Apple M4 Max (`PostgreSQL 18.7` for `pggql` and `Apache AGE 1.8.0`, and `Neo4j 5.26.33 Community`) using default graph schemas and verified against independent ordered result oracles. Full reproduction scripts and analysis are documented in [Neo4j and Apache AGE Comparison Environment](docs/engine_comparison_en.md).

### Read Traversal & Analytical Latency (Median in `ms` — Lower is Better)

| Benchmark Suite | Workload | Description | **pggql** | **Apache AGE 1.8.0** | **Neo4j 5.26.33** |
| :--- | :--- | :--- | ---: | ---: | ---: |
| **LDBC SNB** (SF 0.1) | `is3` | 1-hop friends ordered by creation date | **0.174 ms** | 4.655 ms | 0.677 ms |
| **LDBC SNB** (SF 0.1) | `ic9` | Friends & friends-of-friends latest 20 messages | **1.720 ms** | 237.419 ms | 31.894 ms |
| **LDBC SNB** (SF 0.1) | `ic13` | Unbounded shortest path on undirected `KNOWS` | **0.273 ms** | 4.922 ms | 0.543 ms |
| **LSQB** (SF 0.1) | `q1` | 4-hop directed chain count (`8,773,828` paths) | **34.493 ms** | 7,761.183 ms | 343.094 ms |
| **LSQB** (SF 0.1) | `q2` | 4-hop cycle with undirected closing edge (`82,990` matches) | **28.111 ms** | 2,092.058 ms | 108.161 ms |
| **LSQB** (SF 0.1) | `q4` | Star pattern with 3 directed arms (`784,511` matches) | **31.324 ms** | 282.486 ms | 486.963 ms |
| **LSQB** (SF 0.1) | `q5` | 3-hop chain with shared leaf labels (`1,079,722` matches) | **28.619 ms** | 304.912 ms | 385.097 ms |
| **BI Analytics** (SF 0.1) | `country_membership` | 3-hop grouped path & distinct person aggregation | **27.256 ms** | 493.863 ms | 32.752 ms |
| **BI Analytics** (SF 0.1) | `forum_replies` | Top-20 forums by reply volume & distinct posts | **29.786 ms** | 134.455 ms | 48.075 ms |
| **Shortest Path** (w=16) | `wide_all` | All shortest paths across branching diamond | **0.092 ms** | 0.095 ms | 0.790 ms |
| **Shortest Path** (w=16) | `wide_miss` | Unreachable endpoint search across full component | **0.118 ms** | 0.141 ms | 0.723 ms |
| **Pattern Matrix** (w=16) | `triangle` | Anchored 3-edge directed triangle closure | **0.207 ms** | 0.785 ms | 1.244 ms |

### Concurrent ACID Graph Transactions (Committed `TPS` — Higher is Better)

Durable (`fsync=on`, `synchronous_commit=on`) multi-statement graph transactions inserting nodes/edges, updating root revisions, and detaching/deleting obsolete items:

| Workload | Concurrency | **pggql (TPS / p95)** | **Apache AGE 1.8.0 (TPS / p95)** | **Neo4j 5.26.33 (TPS / p95)** |
| :--- | ---: | ---: | ---: | ---: |
| **Write-Only** | 1 client | **1,510 TPS** (0.90 ms) | 298 TPS (3.70 ms) | 445 TPS (5.63 ms) |
| **Write-Only** | 4 clients | **2,150 TPS** (2.77 ms) | 526 TPS (32.31 ms) | 1,190 TPS (9.91 ms) |
| **Write-Only** | 8 clients | **1,792 TPS** (6.91 ms) | 519 TPS (45.15 ms) | 1,670 TPS (24.32 ms) |
| **Mixed (75% Read / 25% Write)** | 1 client | **4,325 TPS** (0.91 ms) | 1,115 TPS (4.01 ms) | 653 TPS (6.74 ms) |
| **Mixed (75% Read / 25% Write)** | 4 clients | **7,197 TPS** (2.89 ms) | 1,905 TPS (32.73 ms) | 1,624 TPS (26.86 ms) |
| **Mixed (75% Read / 25% Write)** | 8 clients | **7,186 TPS** (6.59 ms) | 1,916 TPS (43.73 ms) | 2,193 TPS (36.83 ms) |

---

# 📖 User Guide

## 📦 Installation

**pggql** supports **PostgreSQL 18** and **PostgreSQL 19** on Linux and macOS.

### 1. Official Docker Hub Image (Recommended — PostgreSQL 18 & 19 Pre-installed)

Official multi-architecture (`linux/amd64`, `linux/arm64`) images are published on Docker Hub at [`rioriost/pggql`](https://hub.docker.com/r/rioriost/pggql) with `pg_gql` pre-compiled and automatically enabled on database initialization (`CREATE EXTENSION IF NOT EXISTS pg_gql;`):

```bash
# Run PostgreSQL 18 with pggql pre-installed
docker run -d --name pggql-db \
  -e POSTGRES_PASSWORD=postgres \
  -p 5432:5432 \
  rioriost/pggql:pg18

# Connect with psql
docker exec -it pggql-db psql -U postgres
```

To run on **PostgreSQL 19**, use `rioriost/pggql:pg19`:

```bash
docker run -d --name pggql-pg19 \
  -e POSTGRES_PASSWORD=postgres \
  -p 5432:5432 \
  rioriost/pggql:pg19
```

| Docker Hub Tag | PostgreSQL Base Image | Description |
| :--- | :--- | :--- |
| `rioriost/pggql:latest`, `rioriost/pggql:pg18` | `postgres:18.x-bookworm` | Latest `pggql` on latest PostgreSQL 18 |
| `rioriost/pggql:pg19` | `postgres:19.x-bookworm` | Latest `pggql` on latest PostgreSQL 19 |
| `rioriost/pggql:<ver>-pg18.<minor>` | `postgres:18.<minor>-bookworm` | Pinned `pggql` and PostgreSQL 18 minor version |
| `rioriost/pggql:<ver>-pg19.<minor>` | `postgres:19.<minor>-bookworm` | Pinned `pggql` and PostgreSQL 19 minor version |

### 2. Install via Package Managers (Debian `.deb` / PGXN / Homebrew)

- **Debian / Ubuntu (`.deb` Binary Package from GitHub Releases)**
  ```bash
  # PostgreSQL 18 (replace 18 with 19 for PostgreSQL 19)
  curl -LO https://github.com/rioriost/pggql/releases/latest/download/postgresql-18-pggql_1.0.0-1_amd64.deb
  sudo apt-get install -y ./postgresql-18-pggql_1.0.0-1_amd64.deb
  ```
- **PGXN (`pgxnclient`)**
  ```bash
  pgxn install pggql
  ```
- **macOS (Homebrew Formula)**
  ```bash
  git clone https://github.com/rioriost/pggql.git
  brew install --build-from-source ./pggql/packaging/homebrew/pggql.rb
  ```

### 3. Build and Install from Source (PGXS)

Install PostgreSQL (18 or 19) including server development headers (`pg_config`), a C11 compiler (`gcc` or `clang`), ICU headers (`libicu-dev`), and `make`:

- **Ubuntu / Debian**
  ```bash
  sudo apt-get update
  sudo apt-get install -y build-essential libicu-dev postgresql-18 postgresql-server-dev-18
  ```
- **Fedora / RHEL / Rocky Linux**
  ```bash
  sudo dnf install -y gcc make libicu-devel postgresql18-server postgresql18-devel
  ```
- **macOS (Homebrew)**
  ```bash
  brew install icu4c postgresql@18
  ```

Clone the repository and install the extension using `Makefile.pgxs`:

```bash
git clone https://github.com/rioriost/pggql.git
cd pggql
make -f Makefile.pgxs
sudo make -f Makefile.pgxs install
```

If `pg_config` is not in your default `PATH`, pass `PG_CONFIG` explicitly:

```bash
make -f Makefile.pgxs PG_CONFIG=/usr/lib/postgresql/18/bin/pg_config
sudo make -f Makefile.pgxs PG_CONFIG=/usr/lib/postgresql/18/bin/pg_config install
```

### 4. Build Runtime or Development Containers Locally

On Apple Silicon macOS with [Apple Container](https://github.com/apple/container):

```bash
container system start --enable-kernel-install
make psql
```

Or build the clean production runtime image (`Dockerfile`) for PostgreSQL 18 and 19 locally:

```bash
make runtime-image runtime-image-pg19
make test-runtime-image
```

---

## ⚙️ Post-Installation Setup

In each database where you want to use **pggql**, enable the extension once as a PostgreSQL superuser:

```sql
CREATE EXTENSION pg_gql;
SELECT gql.version();
```

### Schema and Privilege Notes

- **Extension Schema**: `pg_gql` installs all types, catalog views, and entry-point functions into the dedicated `gql` schema. Unlike extensions that require altering `search_path` on every connection, `gql.*` functions can be called directly with schema qualification.
- **Security Note**: Install `CREATE EXTENSION pg_gql` before granting database-level `CREATE` privileges to untrusted roles. Each created graph provisions its backing storage tables in a managed graph schema and enforces standard PostgreSQL table ACLs and Row-Level Security (RLS) under the caller's privileges (`SECURITY INVOKER`).

---

## ⚡ Quick Start

### 1. Create a Property Graph

You can create a **schema-free open graph** (`ANY` property graph) or a **strictly typed closed graph** (`PROPERTY GRAPH { ... }`) using ISO GQL DDL:

```sql
-- Option A: Create an open property graph (accepts any labels and properties)
SELECT gql.execute_ddl('CREATE PROPERTY GRAPH social ANY');

-- Option B: Create a closed property graph with strict node, edge, and endpoint types
SELECT gql.execute_ddl($$
  CREATE PROPERTY GRAPH social_typed {
    NODE TYPE Person LABEL Person {
      name STRING NOT NULL,
      city STRING,
      age BIGINT
    },
    DIRECTED EDGE TYPE KNOWS LABEL KNOWS {
      since BIGINT NOT NULL
    } CONNECTING (Person TO Person)
  }
$$);
```

### 2. Insert Nodes and Directed Edges

Use `gql.execute` for transactional GQL mutations (`INSERT`, `SET`, `REMOVE`, `DELETE`):

```sql
-- Insert labeled nodes and directed edges in a single transactional statement
SELECT * FROM gql.execute(
  'social',
  $$
    INSERT (a:Person {name: 'Alice', city: 'Tokyo', age: 30})
             -[:KNOWS {since: 2021}]->
           (b:Person {name: 'Bob',   city: 'Osaka', age: 28}),
           (b)-[:KNOWS {since: 2023}]->
           (c:Person {name: 'Carol', city: 'Tokyo', age: 34})
    RETURN CAST(a.name AS STRING) AS alice,
           CAST(b.name AS STRING) AS bob,
           CAST(c.name AS STRING) AS carol
  $$
) AS t(alice text, bob text, carol text);
```

### 3. Query the Graph with `MATCH ... WHERE ... RETURN`

Use `gql.query` to run read-only ISO GQL queries and project strongly typed SQL columns:

```sql
SELECT * FROM gql.query(
  'social',
  $$
    MATCH (p:Person)-[e:KNOWS]->(friend:Person)
    WHERE p.name = $person_name
    RETURN CAST(friend.name AS STRING) AS friend_name,
           CAST(friend.city AS STRING) AS city,
           CAST(e.since AS BIGINT)     AS friends_since
    ORDER BY friends_since ASC
  $$,
  jsonb_build_object('person_name', 'Alice')
) AS t(friend_name text, city text, friends_since bigint);
```

### 4. Shortest Paths & Variable-Length Traversals

Find shortest paths or variable-length walks/trails using ISO GQL path modes (`WALK`, `TRAIL`, `SIMPLE`, `ACYCLIC`) and path selectors (`ANY SHORTEST`, `ALL SHORTEST`, `SHORTEST k`, `SHORTEST k GROUPS`):

```sql
SELECT * FROM gql.query(
  'social',
  $$
    MATCH p = ANY SHORTEST TRAIL (src:Person)-[:KNOWS]->{1,5}(dst:Person)
    WHERE src.name = 'Alice' AND dst.name = 'Carol'
    RETURN PATH_LENGTH(p) AS hops,
           NODE_IDS(p)    AS route_nodes,
           EDGE_IDS(p)    AS route_edges
  $$
) AS t(hops integer, route_nodes gql.graphid[], route_edges gql.graphid[]);
```

### 5. Update and Delete Graph Elements

```sql
-- Update properties on matched elements
SELECT * FROM gql.execute(
  'social',
  $$
    MATCH (p:Person WHERE p.name = 'Bob')
    SET p.city = 'Kyoto', p.age = CAST(p.age AS BIGINT) + 1
    RETURN CAST(p.name AS STRING) AS name,
           CAST(p.city AS STRING) AS new_city,
           CAST(p.age AS BIGINT)  AS new_age
  $$
) AS t(name text, new_city text, new_age bigint);

-- Detach and delete a node along with its incident edges
SELECT * FROM gql.execute(
  'social',
  $$
    MATCH (p:Person WHERE p.name = 'Carol')
    DETACH DELETE p
  $$
) AS t(deleted bigint);
```

### 6. Multi-Statement GQL Requests & Procedures (`gql.request`)

`gql.request` executes full ISO GQL session/transaction/catalog/query programs, including `CALL` procedures, `LET`, `FOR`, `FILTER`, `UNION`, and `NEXT` pipelines against the role's configured `pg_gql.home_graph`:

```sql
ALTER ROLE CURRENT_USER SET pg_gql.home_graph TO 'social';

SELECT *
FROM gql.request($$
  MATCH (p:Person)
  LET greeting = 'Hello, ' || CAST(p.name AS STRING)
  FILTER WHERE CAST(p.age AS BIGINT) >= 25
  RETURN greeting, CAST(p.city AS STRING) AS city
  ORDER BY greeting
$$) AS t(greeting text, city text);
```

---

## 🧰 Core SQL API Reference

| SQL Function / Type | Volatility / Parallel | Description |
| :--- | :--- | :--- |
| `gql.query(p_graph, p_query [, p_parameters [, p_max_rows [, p_max_states]]])` | `STABLE` / `PARALLEL SAFE` | Executes a read-only GQL query under caller ACL/RLS and returns typed SQL rows (`p_max_rows` and `p_max_states` default to `100000`). |
| `gql.query_typed(p_graph, p_query, p_parameters [, p_max_rows [, p_max_states]])` | `STABLE` / `PARALLEL SAFE` | Executes a read-only GQL query using lossless `gql.parameter[]` (`gql.property_scalar` / element references) instead of `jsonb`. |
| `gql.execute(p_graph, p_query [, p_parameters [, p_max_rows [, p_max_mutations [, p_max_bindings [, p_max_states]]]]])` | `VOLATILE` | Executes a transactional GQL mutation (`INSERT`, `SET`, `REMOVE`, `[DETACH] DELETE`) and returns `RETURN` rows or affected count (`p_max_rows` and `p_max_mutations` default to `100000`). |
| `gql.execute_ddl(p_statement)` | `VOLATILE` | Executes GQL catalog DDL (`CREATE/DROP PROPERTY GRAPH`, `CREATE/DROP PROPERTY GRAPH TYPE`). |
| `gql.request(p_query [, p_parameters [, p_max_rows [, p_max_states]]])` | `VOLATILE` | Executes a complete ISO GQL request (session commands, catalog DDL, queries, mutations, `NEXT` chains) and returns typed SQL rows. |
| `gql.flag(p_statement)` | `STABLE` / `PARALLEL SAFE` | Parses and validates a GQL statement and returns non-core ISO/IEC 39075 feature flags `(feature_id, character_position)`. |
| `gql.create_graph(p_graph)` / `gql.drop_graph(p_graph)` | `VOLATILE` | SQL lifecycle helpers to provision or drop a native graph schema. |
| `gql.compact(p_graph [, p_max_chunks])` | `VOLATILE` | Compacts up to `p_max_chunks` (default `128`) mutable adjacency delta neighborhoods into compressed `chunk-v2` adjacency pages. |
| `gql.walk(p_graph, p_start, p_max_hops [, p_direction [, p_max_results]])` | `STABLE` | Performs bounded breadth-first neighborhood traversal from `p_start` (`'out'`, `'in'`, or `'both'`). |
| `gql.graphid` | Scalar Type | Positive signed 64-bit stable element identifier independent of physical heap TIDs. |
| `gql.property_scalar` / `gql.property_map` | Binary Types | Lossless typed scalar (`bool`, `int4`, `int8`, `numeric`, `float8`, raw UTF-8) and sorted binary property map. |
| `gql.node_value` / `gql.edge_value` / `gql.path_value` | Composite Types | Strongly typed SQL representations of graph vertices, directed/undirected edges, and traversal paths. |

---

## 🔌 Using pggql with Application Drivers (`psycopg`, JDBC, etc.)

Because **pggql** is a native PostgreSQL extension, it works out of the box with **every standard PostgreSQL client driver** (`psycopg`, `asyncpg`, `JDBC`, `node-postgres`, `pgx`, `tokio-postgres`) with zero custom wire protocols.

### Transaction Semantics in Non-Autocommit Clients

All **pggql** operations—including `gql.execute_ddl`, `gql.create_graph`, `gql.execute`, and `gql.request`—are **fully transactional PostgreSQL writes**. Unlike systems that require per-session `LOAD` or `search_path` boilerplate, `pg_gql` functions live in the `gql` schema and participate directly in standard SQL transactions:

| Operation | Transactional? | Needs `COMMIT` in non-autocommit clients? |
| :--- | :---: | :---: |
| `SELECT gql.execute_ddl('CREATE PROPERTY GRAPH ...')` | **Yes** | **Yes** (rolls back cleanly if aborted) |
| `SELECT * FROM gql.execute('g', 'INSERT ...')` | **Yes** | **Yes** |
| `SELECT * FROM gql.query('g', 'MATCH ... RETURN ...')` | **Yes** (Snapshot Read) | No (read-only) |
| `SELECT gql.compact('g')` | **Yes** | **Yes** |

#### Python (`psycopg` v3) Example

```python
import json
import psycopg

with psycopg.connect("postgresql://postgres@localhost:5432/mydb") as conn:
    with conn.cursor() as cur:
        # DDL and writes commit atomically when exiting the `with conn:` block
        cur.execute("SELECT gql.execute_ddl('CREATE PROPERTY GRAPH IF NOT EXISTS app_graph ANY')")
        cur.execute(
            """
            SELECT * FROM gql.execute(
                'app_graph',
                $$
                  INSERT (u:User {name: $name})-[:FOLLOWS]->(v:User {name: $target})
                $$,
                %s::jsonb
            ) AS t(created bigint)
            """,
            (json.dumps({"name": "Alice", "target": "Bob"}),),
        )

        # Parameterized read query with typed SQL projection
        cur.execute(
            """
            SELECT * FROM gql.query(
                'app_graph',
                $$
                  MATCH (u:User WHERE u.name = $name)-[:FOLLOWS]->(f:User)
                  RETURN CAST(f.name AS STRING) AS followed_user
                $$,
                %s::jsonb
            ) AS t(followed_user text)
            """,
            (json.dumps({"name": "Alice"}),),
        )
        print(cur.fetchall())  # [('Bob',)]
```

#### Java (`JDBC`) Example

```java
try (Connection conn = DriverManager.getConnection("jdbc:postgresql://localhost:5432/mydb", "postgres", "")) {
    conn.setAutoCommit(false);
    try (PreparedStatement ps = conn.prepareStatement(
            "SELECT * FROM gql.query('app_graph', " +
            "  'MATCH (u:User WHERE u.name = $name)-[:FOLLOWS]->(f:User) RETURN CAST(f.name AS STRING) AS name', " +
            "  ?::jsonb) AS t(name text)")) {
        ps.setString(1, "{\"name\": \"Alice\"}");
        try (ResultSet rs = ps.executeQuery()) {
            while (rs.next()) {
                System.out.println(rs.getString("name"));
            }
        }
    }
    conn.commit();
}
```

---

## 🚚 Data Migration & Bulk Loading (pggql-tools)

To migrate existing graphs or bulk-load large datasets into **pggql**, use **[`pggql-tools`](https://github.com/rioriost/pggql-tools)**—the official resumable graph migration and equivalence-verification CLI ([Docker Hub: `rioriost/pggql-tools`](https://hub.docker.com/r/rioriost/pggql-tools)).

- **Supported Sources**: **CSV files**, **PostgreSQL relational tables/queries**, **Apache AGE**, **Neo4j (4.4+ / 5.x)**, and **Azure Cosmos DB (NoSQL & Apache Gremlin APIs)**.
- **Lossless, Crash-Safe Bulk Loading**: Resolves heterogeneous external IDs to `gql.graphid` without collisions, preserves 64-bit integers and exact `DECIMAL` properties losslessly (`native-typed-v3`), streams bounded-memory batches via PostgreSQL binary `COPY` into an isolated shadow graph with checkpointed resume, and runs `gql.compact()` before cutover.
- **3-Tier Equivalence Verification**: Validates structural counts and degree histograms, 100% canonical SHA-256 multiset digests across nodes and edges, and live `gql.query` traversals before publishing the migrated graph.

👉 **For installation, connector configuration (`job.yaml`), and CLI usage, see [`rioriost/pggql-tools`](https://github.com/rioriost/pggql-tools).**

---

## 📈 Indexing & Performance Tuning (For Operators)

**pggql** achieves traversal and transactional performance matching or exceeding Neo4j and Apache AGE **using PostgreSQL's native indexing (`nbtree` and `gin`) paired with dedicated Table Access Methods (`graph_node_am` and `graph_edge_am`)—without requiring a custom Index Access Method (Index AM)**:

- **Direct C-Level B-Tree Traversal (`GqlBfsDirect`)**: Fixed 64-bit `gql.graphid` keys use native `btint8cmp` / `btint8sortsupport`, and `GqlBfsDirect` traverses `nodes_pkey`, `outgoing`, and `incoming` B-Tree indexes directly from C without per-hop SQL/SPI overhead (`0.077–0.186 ms` shortest-path latency).
- **Zero-Heap-Fetch Multi-Hop Expansion**: Default `outgoing (source, id) INCLUDE (target)` and `incoming (target, id) INCLUDE (source)` covering B-Tree indexes satisfy multi-hop neighbor lookups via PostgreSQL **Index-Only Scans** without touching the `edges` table.
- **Partial Tuple Decoding & Low Write Amplification**: `graph_node_am` / `graph_edge_am` skip unused `jsonb` properties during scans and avoid custom secondary-index write amplification, sustaining **1,290–2,065 write-only TPS** (up to **5,800+ TPS** on 4–8 CPUs) and **5,777 mixed TPS**.

👉 **For workload-specific index recipes (covering label indexes, partial indexes, expression/GIN property indexes), post-bulk-load `VACUUM (ANALYZE)`, online `gql.compact()` maintenance, and `pg_gql.*` / `postgresql.conf` tuning, see the [Performance & Indexing Tuning Guide](docs/tuning_guide_en.md).**

---

# 🛠️ Developer Guide

## 🏗️ System Architecture

```mermaid
flowchart TD
    Client["SQL / Application Client (psql, psycopg, JDBC)"] --> API["SQL Entry Points (gql.request / gql.query / gql.execute)"]
    API --> Parser["ISO GQL Lexer, Parser & Semantic Analyzer (src/query/parse.c)"]
    Parser --> IR["Resolved Graph Relational IR & Static Type Checker"]
    IR --> CBO["Graph Cost-Based Optimizer & Endpoint Statistics Cache (src/query/plan.c)"]
    CBO --> DirectBFS["Direct B-Tree Bidirectional BFS (GqlBfsDirect)"]
    CBO --> FixedAgg["Single-Pass Native Pattern Aggregation (execute_fixed_count)"]
    CBO --> CustomScan["Parallel CustomScan Provider (GqlGraphScan)"]
    CBO --> UnrolledSQL["Unrolled / Recursive Parameterized SQL & DestTuplestore"]
    DirectBFS --> Storage["Dedicated Node & Edge Table AMs (gql_node / gql_edge)"]
    FixedAgg --> Storage
    CustomScan --> Storage
    UnrolledSQL --> Storage
    Storage --> Adj["Compressed Adjacency Chunks (chunk-v2) & Mutable Delta"]
    Storage --> PGCore["PostgreSQL 18 / 19 Core: MVCC, WAL, SSI, TOAST, B-Tree & RLS"]
    Adj --> PGCore
```

### Repository Structure

| Directory / File | Description |
| :--- | :--- |
| `src/pg_gql.c`, `src/storage.c` | Extension initialization, graph catalog lifecycle, ID allocation, and SQL entry points |
| `src/record.c`, `src/record.h` | Binary encoding/decoding for `native-v2` and `native-typed-v3` node and edge records |
| `src/adjacency.c` | `chunk-v2` varint-compressed adjacency lists, delta merging, and batch compaction |
| `src/native/` | Dedicated `gql_node` and `gql_edge` Table Access Methods, custom TupleTableSlots, and PostgreSQL 18/19 MVCC/WAL integration |
| `src/query/parse.c` | Full ISO/IEC 39075:2024 GQL lexer, recursive-descent parser, and semantic analyzer |
| `src/query/plan.c` | Graph cost-based planner, `GqlEndpointStatCache`, unrolled path generator, and SQL codegen |
| `src/query/execute.c` | Query execution, `execute_fixed_count`, parallel `GqlGraphScan` CustomScan, and `DestTuplestore` streaming |
| `src/query/shortest.c` | Direct B-Tree bidirectional BFS (`GqlBfsDirect`) with RLS visibility caching |
| `formal/` | **Lean 4** formal specification (`PggqlFormal.lean`), **Frama-C** ACSL contracts, **CBMC** harnesses, and **TLA+** models |
| `test/` | 27 SQL regression suites (`test/sql/`), 22 concurrency isolation specs (`test/specs/`), and 90 recovery/replication TAP tests (`test/t/`) |
| `tools/` | Reproducible container runners and benchmark suites against Apache AGE and Neo4j |

---

## 🧪 Building, Testing & Formal Verification

### Containerized Development Workflow (macOS Apple Silicon)

Using [Apple Container](https://github.com/apple/container) 1.7.1+, neither Docker Desktop nor a host PostgreSQL installation is required:

```bash
# Start the Apple Container runtime once
container system start --enable-kernel-install

# Run the full test suite (27 regression, 22 isolation, 90 TAP tests) on PostgreSQL 18
make test

# Run the full test suite on PostgreSQL 19
make test-pg19

# Retain a reusable base toolchain image for fast iterative test runs (~38s)
make test-base-image TEST_BASE_IMAGE=pggql-test-base:pg18-trixie
TEST_BASE_IMAGE=pggql-test-base:pg18-trixie make test
```

### Formal Verification & Standards Checks

```bash
# Build the Lean 4 ISO GQL formal specification and verify all theorems (--wfail, zero sorry)
make test-formal

# Differential testing: compare Lean 4 formal model outputs against a live PostgreSQL engine
make test-formal-engine

# Verify the C varint adjacency codec against its ACSL contract using Frama-C WP and Z3
make test-frama-c

# Verify Unicode 16.0 normalization, XID identifiers, and CLDR 46 UCA collation
make test-unicode UNICODE_DATA_DIR=/path/to/ucd
make test-uca UNICODE_DATA_DIR=/path/to/ucd
```

### Automated CI/CD & Docker Hub Image Pipeline

The GitHub Actions workflow [`.github/workflows/docker-publish.yml`](.github/workflows/docker-publish.yml) automatically builds, tests, and publishes official multi-architecture (`linux/amd64`, `linux/arm64`) images to Docker Hub (`rioriost/pggql`):

1. **Triggers**:
   - **New `pggql` version tags / releases** (`pggql-*`, `v*.*.*`) and changes on `main`.
   - **Upstream PostgreSQL 18 / 19 updates**: A daily scheduled check (`tools/resolve-pg-images.py`) queries Docker Hub's official `library/postgres` repository for new `18.x-bookworm` and `19.x-bookworm` releases or security rebuilds.
2. **Verification Gate**: Before any image is pushed, CI runs the full **27 SQL regression**, **22 isolation**, and **90 TAP recovery/replication tests** plus an end-to-end production container smoke test (`tools/test-runtime-image.sh`) on both PostgreSQL 18 and PostgreSQL 19.
3. **Repository Secrets Configuration**: Configure `DOCKERHUB_TOKEN` (Docker Hub Personal Access Token) and optional `DOCKERHUB_USERNAME` (defaults to `rioriost`) in GitHub Repository Secrets/Variables to enable live multi-arch pushing and README synchronization.

### Reproducing the Benchmarks (`pggql` vs. Apache AGE vs. Neo4j)

```bash
# Build comparison images (pggql, Apache AGE 1.8.0, Neo4j 5.26.33) and run smoke oracle checks
make compare-images
make compare-smoke

# LDBC SNB Interactive v1 read benchmark (scales: 0.1, 0.3, 1; suites: core, extended)
make bench-snb
make bench-snb SNB_SUITE=extended SNB_SCALE=1 MEMORY=4g

# LSQB subgraph matching & BI-style graph aggregation benchmarks
make bench-lsqb MEMORY=4g
make bench-analytics MEMORY=4g

# Bounded shortest-path, synthetic pattern matrix, RLS overhead, and concurrent ACID transactions
make bench-shortest
make bench-patterns
make bench-shortest-rls
make bench-transactions
```

---

## 📚 Documentation

| Category | Topic | English | 日本語 |
| :--- | :--- | :--- | :--- |
| **Architecture & Design** | System Architecture & Design Specification | [Architecture](docs/postgresql_iso_gql_engine_design_en.md) | [アーキテクチャ設計](docs/postgresql_iso_gql_engine_design_ja.md) |
| **Architecture & Design** | Design Review & Implementation Gates | [Design Review](docs/design_review_en.md) | [設計レビュー](docs/design_review_ja.md) |
| **Storage Engine** | Graph Identifiers (`gql.graphid`) | [Graph ID](docs/phase_1a_graphid_en.md) | [グラフID](docs/phase_1a_graphid_ja.md) |
| **Storage Engine** | Native Table AMs, MVCC, Compaction & RLS | [Transactional Storage](docs/phase_1_storage_en.md) | [トランザクショナルストレージ](docs/phase_1_storage_ja.md) |
| **Storage Engine** | SQL Reference Oracle (Test-Only) | [Reference Model](docs/phase_1b_reference_en.md) | [SQL参照モデル](docs/phase_1b_reference_ja.md) |
| **ISO GQL Language** | ISO GQL Feature Matrix & Conformance Coverage | [Feature Matrix](docs/phase_2_features_en.md) | [機能対応表](docs/phase_2_features_ja.md) |
| **ISO GQL Language** | Open & Closed Property Graph DDL | [Graph DDL](docs/phase_2_graph_ddl_en.md) | [グラフ型DDL](docs/phase_2_graph_ddl_ja.md) |
| **ISO GQL Language** | Core Queries (`MATCH` / `WHERE` / `RETURN`) | [Query Execution](docs/phase_2a_query_en.md) | [クエリ実行](docs/phase_2a_query_ja.md) |
| **ISO GQL Language** | Fixed, Quantified & Segmented Paths | [Path Patterns](docs/phase_2b_paths_en.md) | [量化・複合パス](docs/phase_2b_paths_ja.md) |
| **ISO GQL Language** | Shortest Paths & Search Selectors | [Shortest Paths](docs/phase_2d_shortest_en.md) | [最短経路探索](docs/phase_2d_shortest_ja.md) |
| **ISO GQL Language** | Transactional Mutations (`INSERT`/`SET`/`DELETE`) | [Mutations](docs/phase_2e_mutations_en.md) / [INSERT](docs/phase_2f_insert_en.md) | [更新操作](docs/phase_2e_mutations_ja.md) / [INSERT](docs/phase_2f_insert_ja.md) |
| **Optimization & Benchmarks** | Performance & Indexing Tuning Guide (For Operators) | [Tuning Guide](docs/tuning_guide_en.md) | [チューニングガイド](docs/tuning_guide_ja.md) |
| **Optimization & Benchmarks** | Cost-Based Optimizer & Automatic Planning | [CBO](docs/phase_2_cbo_en.md) / [Autoplan](docs/phase_2ab_automatic_planning_en.md) | [コストベース最適化](docs/phase_2_cbo_ja.md) / [自動計画](docs/phase_2ab_automatic_planning_ja.md) |
| **Optimization & Benchmarks** | Neo4j & Apache AGE Benchmarks | [Benchmarks](docs/engine_comparison_en.md) | [ベンチマーク比較](docs/engine_comparison_ja.md) |
| **Development & Formal** | Development, Testing & Formal Proofs | [Development](docs/development_en.md) / [Formal](formal/README.md) | [開発・テスト](docs/development_ja.md) / [形式検証](formal/README.md) |

---

## 🤝 Contributing & Security

We welcome issue reports, benchmark reproductions, documentation improvements, and code contributions!

- Read [CONTRIBUTING.md](CONTRIBUTING.md) for coding standards, PGXS build conventions, testing requirements, and Lean 4 / Frama-C verification workflows.
- Read [SECURITY.md](SECURITY.md) for vulnerability reporting procedures and security hardening policies.

---

## 📄 License

Project-owned code and documentation are licensed under the [MIT License](LICENSE).
Adapted PostgreSQL implementation files under `src/native/pg/` retain the [PostgreSQL License](LICENSES/PostgreSQL.txt) and upstream copyright notices. See [NOTICE](NOTICE) for full attribution details.

