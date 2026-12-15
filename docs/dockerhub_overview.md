# pggql (`pg_gql`) — Native ISO/IEC 39075:2024 (GQL) Graph Database Engine for PostgreSQL

[![ISO GQL](https://img.shields.io/badge/ISO%2FIEC_39075%3A2024-GQL_100%25_Conformant-0052CC?logo=postgresql&logoColor=white)](https://github.com/rioriost/pggql)
[![PostgreSQL](https://img.shields.io/badge/PostgreSQL-18_%7C_19-336791?logo=postgresql&logoColor=white)](https://github.com/rioriost/pggql)
[![Verified in Lean 4](https://img.shields.io/badge/Formal_Proofs-Lean_4_%7C_Frama--C_%7C_CBMC-2ea44f)](https://github.com/rioriost/pggql/tree/main/formal)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://github.com/rioriost/pggql/blob/main/LICENSE)

**`pggql`** (PostgreSQL extension name: **`pg_gql`**) embeds a dedicated **ISO/IEC 39075:2024 + Cor. 1:2026 (GQL)** property graph storage and query execution engine directly inside **PostgreSQL 18 and 19**.

Unlike external graph databases (such as Neo4j) that split transactional state across two engines, or openCypher translation wrappers over `jsonb`, `pggql` executes ISO GQL natively inside PostgreSQL using dedicated Node/Edge Table Access Methods (`gql_node`, `gql_edge`), varint delta-compressed adjacency lists (`chunk-v2`), parallel `CustomScan` operators, bidirectional B-Tree Breadth-First Search (`BFS`), and full PostgreSQL **Row-Level Security (`RLS`)**.

---

## Supported Tags and Architectures

All official `rioriost/pggql` images are multi-architecture manifests built for **`linux/amd64`** and **`linux/arm64`** (`apple/silicon`, AWS Graviton) on top of official `postgres:*-bookworm` images, with `pg_gql` pre-installed and automatically enabled on database initialization.

| Tag | PostgreSQL Version | Base Image | Architectures | Description |
| :--- | :--- | :--- | :--- | :--- |
| **`latest`**, **`pg18`**, **`pg18.7`** | PostgreSQL 18.7 | `postgres:18.7-bookworm` | `linux/amd64`, `linux/arm64` | Latest production-ready image on PostgreSQL 18 (Recommended) |
| **`pg19`**, **`pg19.0`** | PostgreSQL 19.0 | `postgres:19.0-bookworm` | `linux/amd64`, `linux/arm64` | Latest image on PostgreSQL 19 |
| **`1.0.0`**, **`1.0.0-pg18`**, **`1.0.0-pg18.7`** | PostgreSQL 18.7 | `postgres:18.7-bookworm` | `linux/amd64`, `linux/arm64` | Pinned `pggql 1.0.0` GA release for PostgreSQL 18 |
| **`1.0.0-pg19`**, **`1.0.0-pg19.0`** | PostgreSQL 19.0 | `postgres:19.0-bookworm` | `linux/amd64`, `linux/arm64` | Pinned `pggql 1.0.0` GA release for PostgreSQL 19 |

---

## Quick Start (30 Seconds)

### 1. Start a `pggql` Container

```bash
# PostgreSQL 18 (default / latest)
docker run -d \
  --name pggql \
  -e POSTGRES_PASSWORD=postgres \
  -p 5432:5432 \
  rioriost/pggql:latest

# Or PostgreSQL 19
docker run -d \
  --name pggql-pg19 \
  -e POSTGRES_PASSWORD=postgres \
  -p 5433:5432 \
  rioriost/pggql:pg19
```

During initial container startup (`initdb`), `/docker-entrypoint-initdb.d/10-pggql.sh` automatically enables `CREATE EXTENSION IF NOT EXISTS pg_gql;` in `POSTGRES_DB`, `postgres`, and `template1` (so any newly created database also has `pg_gql` pre-installed).

### 2. Run Your First ISO GQL Query

Connect with `psql`:

```bash
docker exec -it pggql psql -U postgres
```

Create a property graph, insert vertices and edges, and run ISO/IEC 39075:2024 GQL queries:

```sql
-- Verify extension version
SELECT gql.version();

-- 1. Create an open property graph (ISO GQL DDL)
SELECT gql.execute_ddl('CREATE PROPERTY GRAPH social ANY');

-- 2. Insert nodes and directed edges (ISO GQL DML)
SELECT * FROM gql.execute(
  'social',
  $gql$
    INSERT (a:Person {name: 'Alice', role: 'Architect',  city: 'Tokyo'})
             -[:KNOWS {since: 2021, weight: 1}]->
           (b:Person {name: 'Bob',   role: 'Engineer',   city: 'Osaka'}),
           (b)-[:KNOWS {since: 2023, weight: 2}]->
           (c:Person {name: 'Carol', role: 'Researcher', city: 'Kyoto'})
    RETURN CAST(a.name AS STRING) AS alice,
           CAST(b.name AS STRING) AS bob,
           CAST(c.name AS STRING) AS carol
  $gql$
) AS t(alice text, bob text, carol text);

-- 3. Pattern matching with typed projection
SELECT *
FROM gql.query(
  'social',
  $gql$
    MATCH (p:Person)-[e:KNOWS]->(friend:Person)
    WHERE p.name = 'Alice'
    RETURN CAST(friend.name AS STRING) AS friend_name,
           CAST(friend.city AS STRING) AS city,
           CAST(e.since AS BIGINT)     AS connected_since
  $gql$
) AS t(friend_name text, city text, connected_since bigint);

-- 4. Shortest path search (ISO GQL ANY SHORTEST)
SELECT *
FROM gql.query(
  'social',
  $gql$
    MATCH p = ANY SHORTEST (src:Person)-[:KNOWS]->{1,5}(dst:Person)
    WHERE src.name = 'Alice' AND dst.name = 'Carol'
    RETURN PATH_LENGTH(p) AS hops, NODE_IDS(p) AS route_nodes
  $gql$
) AS t(hops integer, route_nodes gql.graphid[]);
```

---

## Production Usage with Docker Compose

```yaml
services:
  pggql:
    image: rioriost/pggql:1.0.0-pg18
    container_name: pggql
    restart: unless-stopped
    ports:
      - "5432:5432"
    environment:
      POSTGRES_USER: postgres
      POSTGRES_PASSWORD: change_me_in_production
      POSTGRES_DB: appdb
    volumes:
      - pggql_data:/var/lib/postgresql/data
    command:
      - "postgres"
      - "-c"
      - "shared_buffers=2GB"
      - "-c"
      - "work_mem=64MB"
      - "-c"
      - "effective_cache_size=6GB"
      - "-c"
      - "random_page_cost=1.1"
      - "-c"
      - "max_parallel_workers_per_gather=4"

volumes:
  pggql_data:
```

### Environment Variables

Because `rioriost/pggql` extends the official [`postgres`](https://hub.docker.com/_/postgres) image directly, all standard PostgreSQL environment variables work out of the box:

- `POSTGRES_PASSWORD` (**required** unless `POSTGRES_HOST_AUTH_METHOD=trust` is set): Superuser password.
- `POSTGRES_USER` (optional, default: `postgres`): Superuser account name.
- `POSTGRES_DB` (optional, default: `$POSTGRES_USER`): Default database created on first startup (`pg_gql` is enabled automatically).
- `PGDATA` (optional): Custom data directory path inside the container.

---

## Key Capabilities

1. **100% ISO/IEC 39075:2024 + Cor. 1:2026 (GQL) Conformance**
   - Full mandatory minimum conformance (Section 23) plus all **236 Annex D optional features (`G002`–`GV90`)**.
   - Supports both schema-free (`CREATE PROPERTY GRAPH ... ANY`) and strictly typed closed property graphs (`CREATE PROPERTY GRAPH ... { NODE TABLES ..., EDGE TABLES ... }`).
   - Full path mode support (`WALK`, `TRAIL`, `SIMPLE`, `ACYCLIC`), search prefixes (`ALL PATHS`, `ANY PATH`, `ALL SHORTEST`, `ANY SHORTEST`, `SHORTEST k`, `SHORTEST k GROUPS`), and quantified path patterns (`{m,n}`, `+`, `*`).
2. **PostgreSQL-Native Storage & Indexing**
   - Dedicated Node (`gql_node`) and Edge (`gql_edge`) Table Access Methods with MVCC, WAL logging, crash recovery, and `VACUUM` integration.
   - `chunk-v2` varint delta-compressed adjacency lists + automatic out-of-line delta merging.
   - Bidirectional B-Tree Breadth-First Search (`BFS`) and parallel-safe `CustomScan` graph execution plans.
3. **Enterprise Security (`SECURITY INVOKER` + Row-Level Security)**
   - Executes strictly under caller privileges (`SECURITY INVOKER`) and enforces PostgreSQL `CREATE POLICY` Row-Level Security (`RLS`) across node/edge scans, `CustomScan` plans, parallel workers, and shortest-path traversals.
4. **Multi-Layered Formal Verification**
   - **Lean 4** (`formal/PggqlSpec`, zero `sorry`): Machine-checked proofs of pattern matching, path modes, type inference, optimizer rewrite equivalences, and RLS commutativity.
   - **Frama-C WP + Z3** & **CBMC**: Memory-safety and round-trip proofs for the C binary varint adjacency codec.

---

## Documentation & Resources

- **GitHub Repository**: <https://github.com/rioriost/pggql>
- **English README**: <https://github.com/rioriost/pggql/blob/main/README.md>
- **Japanese README (日本語)**: <https://github.com/rioriost/pggql/blob/main/README.ja.md>
- **Operator Performance & Indexing Tuning Guide (EN / JA)**:
  - [Performance & Indexing Tuning Guide (English)](https://github.com/rioriost/pggql/blob/main/docs/tuning_guide_en.md)
  - [インデックス設計・パフォーマンスチューニングガイド (日本語)](https://github.com/rioriost/pggql/blob/main/docs/tuning_guide_ja.md)
- **Data Migration & Bulk Loading (`pggql-tools`)**: <https://github.com/rioriost/pggql-tools> ([Docker Hub: `rioriost/pggql-tools`](https://hub.docker.com/r/rioriost/pggql-tools))
- **ISO/IEC 39075:2024 Conformance Matrix**: <https://github.com/rioriost/pggql/blob/main/docs/phase_2_features_en.md>
- **Security Policy**: <https://github.com/rioriost/pggql/blob/main/SECURITY.md>
- **License**: [MIT License](https://github.com/rioriost/pggql/blob/main/LICENSE)
