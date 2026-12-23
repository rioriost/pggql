<div align="center">

# pggql

### GQL property graphs for PostgreSQL

<p>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT%20%2F%20PostgreSQL-blue.svg" alt="License: MIT / PostgreSQL"></a>
  <a href="https://www.iso.org/standard/76120.html"><img src="https://img.shields.io/badge/ISO%2FIEC%2039075%3A2024-GQL-007ec6.svg" alt="ISO GQL"></a>
  <a href="https://www.postgresql.org/"><img src="https://img.shields.io/badge/PostgreSQL-18%20%7C%2019-336791.svg" alt="PostgreSQL 18 | 19"></a>
  <a href="https://hub.docker.com/r/rioriost/pggql"><img src="https://img.shields.io/badge/Docker%20Hub-rioriost%2Fpggql-2496ED?logo=docker&logoColor=white" alt="Docker Hub: rioriost/pggql"></a>
  <a href="formal/README.md"><img src="https://img.shields.io/badge/Models-Lean%204%20%7C%20Frama--C%20%7C%20CBMC%20%7C%20TLA%2B-2ea44f.svg" alt="Formal Verification"></a>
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

**pggql** (`CREATE EXTENSION pg_gql`) implements a subset of ISO GQL (ISO/IEC 39075:2024) for property graphs inside PostgreSQL.

The [flagger regression](test/sql/query_iso_flags.sql) checks example occurrences and positions for 228 optional feature IDs from the 2024 catalog. The [feature matrix](docs/phase_2_features_en.md#execution-scope) distinguishes syntax recognition from executable forms and lists open conformance questions. The [§24.2 audit (Japanese)](docs/iso_24_2_ja.md) tracks the minimum profile and its regression evidence. The [minimum conformance ledger](test/conformance/README.md) separates paths exercised on both server versions from reviewed rule verdicts.

Nodes, edges and adjacency data live in PostgreSQL and participate in the same transactions as relational tables.

---

## ✨ Why pggql?

- **GQL support** includes open graphs (`ANY`), closed graph types and pattern matching.
- **Query plans** include bidirectional BFS, fixed-pattern counts and bounded path expansion. The [benchmarks](#-performance--benchmarks) show results by query and client count.
- **Storage** uses the `graph_node_am` and `graph_edge_am` table access methods with PostgreSQL MVCC and WAL.
- **Row-level security** uses PostgreSQL policies on nodes and edges. Complex star predicates fall back to ordinary SQL so all labels are tested.
- **SQL integration** lets you join `gql.query` results with PostgreSQL tables and bind typed parameters.
- **Verification** includes Lean proofs for selected model properties, SQL comparisons against the engine, and bounded CBMC checks for the adjacency codec. See [verification scope](formal/README.md).

---

## ⚖️ Comparison with Neo4j & Apache AGE

| Capability | **pggql** (`pg_gql`) | **Apache AGE** | **Neo4j Community** |
| :--- | :--- | :--- | :--- |
| **Query language** | ISO GQL subset | openCypher subset | Cypher (partial GQL compatibility) |
| **Deployment Architecture** | **In-process PostgreSQL Extension** (PostgreSQL 18 & 19) | In-process PostgreSQL Extension | Separate JVM Database Server |
| **Graph Schema Modes** | **Both** Schema-free Open Graphs (`ANY`) **and** Strict Closed Graph Types (DDL) | Schema-free labels | Schema-free with optional constraints |
| **Storage Engine** | **Dedicated Node/Edge Table AMs** + Compressed Adjacency (`chunk-v2`) + B-Tree | Standard PostgreSQL Heap + `agtype` | Custom Native Graph Store |
| **SQL + Graph Composition** | **Native SQL functions**, `PARALLEL SAFE`, planner `SUPPORT`, `CustomScan` | `cypher()` set-returning function | Requires external connector / FDW |
| **Transactions & Isolation** | **Full PostgreSQL ACID, MVCC, SSI (`SERIALIZABLE`), WAL & PITR** | PostgreSQL ACID & MVCC | Read Committed (default), separate WAL |
| **Multi-Tenant Security (RLS)** | **Native PostgreSQL Node & Edge RLS** enforced at every traversal hop | Manual underlying table policies | Enterprise Edition only (RBAC) |
| **License** | **MIT / PostgreSQL** | Apache-2.0 | GPLv3 (Community) / Commercial |

---

## 🚀 Performance & Benchmarks

We measured [pggql 1.0.1 candidate `1540636`](https://github.com/rioriost/pggql/tree/15406369770f5a0d1911cb22d33aa88baf49571d) on 19 December 2026 using its Debian packages for PostgreSQL 18.7 and 19.0. We ran one series per configuration on a shared Apple M4 Max with 2 vCPUs and 2 GiB per Linux ARM64 VM. The [samples and reproduction steps](docs/benchmarks/2026-12-19/) include package hashes and driver settings. These timings apply to this ARM64 host. We tested amd64 separately for correctness.

### Read latency

Cells show **median / p95 in milliseconds** across all inputs. Lower is faster. `n` is the number of timed queries per configuration. Shortest paths and synthetic patterns used width 16 and 10 warmups plus 30 timings per input. SNB, LSQB and analytics used SF 0.1 and 2 warmups plus 6 timings per input. With six observations the reported p95 is the maximum.

<!-- reads:start -->
| Suite | Case | n | pggql / PG 18.7 | pggql / PG 19.0 | AGE 1.8.0 / PG 18.7 | Neo4j 5.26.33 |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| shortest | `chain_any` | 30 | 0.0410 / 0.047 | 0.0410 / 0.046 | 0.0400 / 0.045 | 1.7205 / 3.393 |
| shortest | `wide_any` | 30 | 0.0400 / 0.045 | 0.0400 / 0.045 | 0.0420 / 0.048 | 1.6985 / 6.727 |
| shortest | `wide_all` | 30 | 0.0400 / 0.045 | 0.0400 / 0.045 | 0.0570 / 0.062 | 1.7400 / 7.825 |
| shortest | `wide_miss` | 30 | 0.0390 / 0.044 | 0.0390 / 0.044 | 0.0400 / 0.042 | 1.5440 / 2.874 |
| patterns | `fixed` | 120 | 0.1520 / 0.184 | 0.1430 / 0.176 | 0.2605 / 0.282 | 0.5840 / 1.606 |
| patterns | `selective` | 120 | 0.0820 / 0.106 | 0.0780 / 0.095 | 0.1760 / 0.189 | 0.6140 / 1.726 |
| patterns | `wide` | 120 | 0.1795 / 0.222 | 0.1695 / 0.192 | 0.3665 / 0.406 | 0.8010 / 2.281 |
| patterns | `fork` | 120 | 0.5925 / 0.870 | 0.5560 / 0.800 | 1.2355 / 1.567 | 1.1005 / 4.089 |
| patterns | `cycle` | 120 | 0.1010 / 0.128 | 0.0950 / 0.109 | 0.4570 / 0.484 | 0.4950 / 1.990 |
| patterns | `bounded` | 120 | 0.1735 / 0.213 | 0.1625 / 0.184 | 0.1710 / 0.203 | 0.6460 / 3.066 |
| patterns | `segmented` | 120 | 0.1950 / 0.243 | 0.1840 / 0.209 | 0.1865 / 0.206 | 0.5785 / 1.689 |
| patterns | `distinct` | 120 | 0.1500 / 0.182 | 0.1420 / 0.165 | 0.2670 / 0.288 | 0.5060 / 1.362 |
| patterns | `topn` | 120 | 0.1720 / 0.204 | 0.1620 / 0.188 | 0.3220 / 0.347 | 0.5585 / 1.393 |
| snb | `is3` | 48 | 0.1710 / 0.199 | 0.1710 / 0.184 | 4.8875 / 5.477 | 1.3855 / 3.580 |
| snb | `ic9` | 48 | 1.7920 / 2.003 | 1.7860 / 2.018 | 262.3525 / 287.613 | 38.8530 / 47.676 |
| snb | `ic13` | 48 | 0.5670 / 0.912 | 0.5375 / 0.911 | 5.3530 / 6.411 | 1.6020 / 5.297 |
| lsqb | `q1` | 6 | 35.6585 / 36.841 | 33.5035 / 34.708 | 6058.2725 / 6067.626 | 340.9240 / 348.940 |
| lsqb | `q2` | 6 | 27.8955 / 28.535 | 27.7500 / 28.402 | 2092.1605 / 2093.776 | 106.5505 / 109.769 |
| lsqb | `q4` | 6 | 32.4580 / 33.209 | 32.2450 / 33.887 | 296.6365 / 300.435 | 490.9705 / 495.783 |
| lsqb | `q5` | 6 | 29.0750 / 29.715 | 28.2190 / 28.815 | 310.6505 / 313.397 | 387.5835 / 397.057 |
| analytics | `country_membership` | 6 | 27.3895 / 28.095 | 28.8970 / 29.309 | 537.2730 / 553.490 | 33.6595 / 38.161 |
| analytics | `forum_replies` | 6 | 29.8730 / 30.637 | 30.5150 / 31.989 | 143.1170 / 149.147 | 48.1465 / 49.535 |
<!-- reads:end -->

PostgreSQL used psql with JIT and parallel query workers disabled. Neo4j used Java and Bolt. The drivers rejected results that failed validation before reporting timings. Shortest-path checks cover count and minimum and maximum length. SNB `ic9` combines GQL, SQL and an index on recent messages. LSQB `q1` spans seven edges and `q4` has four incident edges. The pggql LSQB counts use legacy implicit grouping. Both pggql runs use a statistics target of 2,000 on LSQB node and edge labels, including analytics. These single series on a shared host cannot isolate the effect of the PostgreSQL version.

### Committed transactions

Cells show **total committed TPS / write transaction p95 in milliseconds**. Each connection ran 120 warmups and 1,200 timed transactions. Writes target a separate graph component per connection. In `mixed`, reads rotate across components. TPS includes both reads (75%) and writes (25%). Write latency includes commit. The driver retains percentiles only, so individual transaction timings cannot be recovered. The PostgreSQL runs used JDBC, read committed isolation, and enabled fsync, synchronous commit and full-page writes. Neo4j used Bolt.

<!-- transactions:start -->
| Workload | Clients | pggql / PG 18.7 | pggql / PG 19.0 | AGE 1.8.0 / PG 18.7 | Neo4j 5.26.33 |
| --- | --- | ---: | ---: | ---: | ---: |
| write | 1 | 1499.83 / 0.737 | 1609.39 / 0.711 | 298.68 / 3.496 | 429.59 / 6.078 |
| write | 4 | 2134.58 / 2.538 | 3041.87 / 1.513 | 520.47 / 32.502 | 1160.20 / 8.430 |
| write | 8 | 1882.69 / 5.724 | 3156.62 / 3.179 | 515.11 / 44.914 | 1607.53 / 17.088 |
| mixed | 1 | 4130.89 / 0.948 | 4271.75 / 0.867 | 1109.13 / 3.667 | 676.36 / 6.815 |
| mixed | 4 | 6619.54 / 2.542 | 7196.51 / 1.946 | 1918.12 / 33.438 | 1645.61 / 28.326 |
| mixed | 8 | 6890.94 / 4.811 | 7745.07 / 3.955 | 1951.28 / 43.532 | 2157.48 / 36.273 |
<!-- transactions:end -->

The comparison keeps the original manual statistics update on the small ID registry before warmup. As writes accumulate, this can increase the cost of foreign key checks. [Separate PG18 and PG19 diagnostics](docs/benchmarks/2026-12-19/registry/) show the effect of leaving registry statistics to PostgreSQL or refreshing them after warmup.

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

The Debian example targets Debian 12 amd64 after the 1.0.1 release. Use the source build below for pre-release testing or other platforms. The stable Homebrew formula still targets 1.0.0.

- **Debian 12 (`.deb` Binary Package from GitHub Releases)**
  ```bash
  # PostgreSQL 18 (replace 18 with 19 for PostgreSQL 19)
  version=1.0.1
  package="postgresql-18-pggql_${version}-1_amd64.deb"
  base="https://github.com/rioriost/pggql/releases/download/pggql-$version"
  curl -fLO "$base/$package" && curl -fLO "$base/$package.sha256" &&
    sha256sum -c "$package.sha256" && sudo apt-get install -y "./$package"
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

#### Updating existing databases to 1.0.1

After installing the 1.0.1 library and SQL files, reconnect all clients that loaded the old library, including connection pools. In each database with 0.1.0 or 1.0.0 (including RC2), run

```sql
ALTER EXTENSION pg_gql UPDATE TO '1.0.1';
SELECT extversion, gql.version() FROM pg_extension WHERE extname = 'pg_gql';
```

Both versions should read `1.0.1`. New expressions now resolve the exact `bigint` and `numeric` overloads. **Before resuming writes**, check for stored expressions that still call the floating-point overload. The upgrade warns if these dependencies exist.

```sql
SELECT pg_catalog.pg_describe_object(classid, objid, objsubid) AS dependent
FROM pg_catalog.pg_depend
WHERE refclassid = 'pg_catalog.pg_proc'::pg_catalog.regclass
  AND refobjid = 'gql.pack_property_scalar(pg_catalog.float8)'::pg_catalog.regprocedure
  AND deptype = 'n';
```

Keep intentional floating-point calls. For unintended conversions, recreate the affected view or expression from its original DDL. A definition reconstructed by PostgreSQL may include the old cast to `double precision`. Review dynamic SQL separately and check previously rounded values against the original data.

`ALTER EXTENSION` preserves privileges, cost and per-function settings on existing integer and numeric packing functions. Before restoring a `pg_dump` into a separate database, record custom settings and comments on extension member functions and reapply them after restore.

GQL `SELECT` retains the 1.0.0 grouping defaults, including after `NEXT`. For example, `SELECT COUNT(*) AS hits FROM g MATCH (n)` returns one total, including zero on empty input. The same applies with `GROUP BY ()`. To evaluate the aggregate once per input row, use `SET LOCAL pg_gql.legacy_select_grouping = off` in a transaction. With two nodes this gives two rows of 1, and with no nodes it gives no rows. [SELECT grouping](docs/phase_2a_query_en.md) is independent of the RETURN setting. The per-row mode also enables the stricter alias scope and two-stage DISTINCT checks.

Use PostgreSQL transaction commands around calls to `gql.request`. See the [execution limits](docs/phase_2_features_en.md#write-safety) for DELETE, path alternatives and graph copies.

**Unreleased numeric type changes.** Before upgrading a closed graph, review its saved declaration and values against the [new precision rules](docs/phase_2_features_en.md).
`INT(p)` and `UINT(p)` now request binary precision. For p ≥ 77 some previously accepted values exceed the new range.
`FLOAT(24)` now selects double precision. Replace `FLOAT(1)` and requests above 255 signed or 256 unsigned bits before migration.
Bare `CHAR` now requires exactly one character. Review declared string bounds above 131,072 before migration.
Existing CHECK constraints keep their old bounds until rebuilt. Revalidation uses the saved declaration under the new rules.

For each existing closed graph with a saved declaration, run `SELECT gql.revalidate_graph_type('my_graph');` as the table owner after upgrading. This rebuilds the node and edge checks from the stored declaration and scans existing rows under exclusive locks. A violation rolls back both replacements. Review and correct invalid data before retrying.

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

`gql.request` supports session commands, catalog DDL, reads, writes and inline `CALL { ... }`. Named procedures raise `0A000`. The following example uses the role’s configured home graph.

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
| `gql.request(p_query [, p_parameters [, p_max_rows [, p_max_states]]])` | `VOLATILE` | Executes supported GQL session, catalog, query and mutation requests. |
| `gql.flag(p_statement)` | `STABLE` / `PARALLEL SAFE` | Reports syntax feature IDs and positions. Execution can still fail. |
| `gql.flag(p_statement, p_working_graph)` | `STABLE` / `PARALLEL RESTRICTED` | Uses the named initial graph to check declared types for supported comparisons, simple CASE operands and sort keys in fixed MATCH and OPTIONAL MATCH. |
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

Graph writes and DDL participate in the caller’s PostgreSQL transaction. Issue `BEGIN`, `COMMIT` and `ROLLBACK` through SQL or the client driver. Session values persist on the connection across transaction boundaries. Use `SESSION CLOSE` before reusing a pooled connection.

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

pggql uses PostgreSQL indexes for graph data. The best layout depends on the query and update mix.

- **Direct C-Level B-Tree Traversal (`GqlBfsDirect`)**: Fixed 64-bit `gql.graphid` keys use native `btint8cmp` / `btint8sortsupport`, and `GqlBfsDirect` traverses `nodes_pkey`, `outgoing`, and `incoming` B-Tree indexes directly from C without per-hop SQL/SPI overhead (`0.077–0.186 ms` shortest-path latency).
- Covering indexes allow index-only scans when the visibility map permits them.
- Secondary indexes add write work. Measure both reads and commits after changing them.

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
    DirectBFS --> Storage["Dedicated Node & Edge Table AMs (graph_node_am / graph_edge_am)"]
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
| `src/native/` | Dedicated `graph_node_am` and `graph_edge_am` Table Access Methods, custom TupleTableSlots, and PostgreSQL 18/19 MVCC/WAL integration |
| `src/query/parse.c` | Lexer, recursive-descent parser and semantic checks for the supported GQL subset |
| `src/query/plan.c` | Graph cost-based planner, `GqlEndpointStatCache`, unrolled path generator, and SQL codegen |
| `src/query/execute.c` | Query execution, `execute_fixed_count`, parallel `GqlGraphScan` CustomScan, and `DestTuplestore` streaming |
| `src/query/shortest.c` | Direct B-Tree bidirectional BFS (`GqlBfsDirect`) with RLS visibility caching |
| `formal/` | **Lean 4** formal specification (`PggqlFormal.lean`), **Frama-C** ACSL contracts, **CBMC** harnesses, and **TLA+** models |
| `test/` | 46 SQL regression suites (`test/sql/`), 23 concurrency isolation specs (`test/specs/`), and 219 recovery, replication, upgrade and session TAP tests (`test/t/`) |
| `tools/` | Reproducible container runners and benchmark suites against Apache AGE and Neo4j |

---

## 🧪 Building, Testing & Formal Verification

### Containerized Development Workflow (macOS Apple Silicon)

Using [Apple Container](https://github.com/apple/container) 1.7.1+, neither Docker Desktop nor a host PostgreSQL installation is required:

```bash
# Start the Apple Container runtime once
container system start --enable-kernel-install

# Run the full test suite (46 regression, 23 isolation, 219 TAP tests) on PostgreSQL 18
make test

# Run the full test suite on PostgreSQL 19
make test-pg19

# Retain a reusable base toolchain image for fast iterative test runs (~38s)
make test-base-image TEST_BASE_IMAGE=pggql-test-base:pg18-bookworm
TEST_BASE_IMAGE=pggql-test-base:pg18-bookworm make test
```

### Formal Verification & Standards Checks

```bash
# Build the Lean 4 ISO GQL formal specification and verify all theorems (--wfail, zero sorry)
make test-formal

# Differential testing: compare Lean 4 formal model outputs against a live PostgreSQL engine
make test-formal-engine

# Check ACSL contracts for adjacency varints, property maps, exact scalars and record layouts
make test-frama-c

# Use the server UCD for normalization and XID (PG18 16.0, PG19 17.0).
# Trixie uses CLDR 46/UCD 16.0. ICU 78.3 uses CLDR 48/UCD 17.0.
make test-unicode UNICODE_DATA_DIR=/path/to/ucd
make test-uca UNICODE_DATA_DIR=/path/to/ucd16-with-cldr46
```

### Automated CI/CD & Docker Hub Image Pipeline

The GitHub Actions workflow [`.github/workflows/docker-publish.yml`](.github/workflows/docker-publish.yml) automatically builds, tests, and publishes official multi-architecture (`linux/amd64`, `linux/arm64`) images to Docker Hub (`rioriost/pggql`):

1. **Triggers**:
   - Release tags publish after the release gate. Pushes to `main` test the images. Scheduled and manual rebuilds use the latest published stable release's source.
   - **Upstream PostgreSQL 18 / 19 updates**: A daily scheduled check (`tools/resolve-pg-images.py`) queries Docker Hub's official `library/postgres` repository for new `18.x-bookworm` and `19.x-bookworm` releases or security rebuilds.
2. **Verification Gate**: Before any image is pushed, CI runs the full **46 SQL regression**, **23 isolation**, and **219 TAP tests** plus an end-to-end production container smoke test (`tools/test-runtime-image.sh`) on both PostgreSQL 18 and PostgreSQL 19.
3. **Repository Secrets Configuration**: Configure `DOCKERHUB_TOKEN` (Docker Hub Personal Access Token) and optional `DOCKERHUB_USERNAME` (defaults to `rioriost`) in GitHub Repository Secrets/Variables to enable live multi-arch pushing and README synchronization.

### Reproducing the Benchmarks (`pggql` vs. Apache AGE vs. Neo4j)

Run `python3 tools/report-benchmarks.py --check` to verify the published tables. See [exact settings and commands for this run](docs/benchmarks/2026-12-19/). The examples below explore other settings.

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

