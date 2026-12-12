# PostgreSQL Extension Ecosystem Registration & Outreach Guide

**[English](outreach_and_publishing_en.md)** | **[日本語](outreach_and_publishing_ja.md)**

This guide provides step-by-step instructions and ready-to-use templates for registering and announcing **`pggql`** across the PostgreSQL extension ecosystem.

---

## 1. Registering on PGXN (PostgreSQL Extension Network)

Repository manifest: [`META.json`](../META.json)
Archive builder: [`tools/build-pgxn-archive.sh`](../tools/build-pgxn-archive.sh) (`make dist-pgxn`)

### Steps
1. Request a PGXN Manager account at **<https://manager.pgxn.org/account/register>** (if not already registered).
2. Build the PGXN distribution zip archive locally (or download `pggql-<version>.zip` from GitHub Releases):
   ```bash
   make dist-pgxn
   ```
3. Upload `pggql-1.0.0.zip` via **<https://manager.pgxn.org/upload>** or via CLI:
   ```bash
   pgxn_release --username <your-pgxn-user> pggql-1.0.0.zip
   ```
4. Once indexed, users worldwide can install `pggql` via:
   ```bash
   pgxn install pggql
   ```

---

## 2. Publishing to Trunk (`pgt.dev`)

Repository manifest: [`Trunk.toml`](../Trunk.toml)

### Steps
1. Sign in at **<https://pgt.dev>** with your GitHub account and generate an API token.
2. Build and publish the extension package:
   ```bash
   trunk build
   trunk publish pg_gql --version 1.0.0
   ```

---

## 3. PostgreSQL Official News (`postgresql.org`) & `pgsql-announce`

PostgreSQL Official News (**<https://www.postgresql.org/account/news/>**) and the **`pgsql-announce@lists.postgresql.org`** mailing list are the primary announcement channels read by DBAs, extension packagers (PGDG `apt.postgresql.org` / `yum.postgresql.org`), and cloud providers.

### Copy-Paste Draft for PostgreSQL News / `pgsql-announce`

**Title:**
```text
pggql 1.0.0-rc1 Released: Native ISO/IEC 39075:2024 (GQL) Graph Database Engine for PostgreSQL 18 & 19
```

**Body:**
```text
We are pleased to announce the release of pggql (pg_gql) 1.0.0-rc1, an open-source (MIT License) PostgreSQL extension that embeds a native ISO/IEC 39075:2024 + Cor. 1:2026 (GQL) property graph storage and query execution engine directly inside PostgreSQL 18 and 19.

Key Highlights:
* Full ISO/IEC 39075:2024 (GQL) Coverage: Implements all mandatory minimum conformance requirements (Section 23) and all 236 Annex D optional features (G002-GV90), supporting both schema-free (ANY) and strictly typed closed property graphs.
* PostgreSQL-Native Storage & Execution: Built on dedicated Node and Edge Table Access Methods (Table AM), versioned chunk-v2 varint-compressed adjacency lists, a cost-based graph query optimizer, parallel CustomScan operators, and bidirectional B-Tree Breadth-First Search (BFS).
* Enterprise Security & ACID Governance: Runs under caller privileges (SECURITY INVOKER) with native PostgreSQL MVCC, WAL crash recovery, and full Row-Level Security (RLS) enforcement across graph pattern matching and shortest-path traversal.
* Multi-Layered Formal Verification: Core pattern matching, path modes (WALK, TRAIL, SIMPLE, ACYCLIC), type rules, optimizer rewrites, and RLS commutativity are formally verified in Lean 4 (zero sorry), complemented by Frama-C WP + Z3 and CBMC memory-safety proofs for the binary varint codec.
* Multi-Arch Docker Hub & Binary Packages: Official linux/amd64 and linux/arm64 images for PostgreSQL 18 and 19 are available at docker.io/rioriost/pggql alongside Debian (.deb), PGXN, and Homebrew packages.

Links:
* GitHub Repository: https://github.com/rioriost/pggql
* Docker Hub: https://hub.docker.com/r/rioriost/pggql
* Release Notes & Packages: https://github.com/rioriost/pggql/releases/tag/pggql-1.0.0-rc1
* License: MIT
```

---

## 4. Submitting to `awesome-postgres` & PostgreSQL Wiki

### `dhamaniasad/awesome-postgres` Pull Request Entry
Add under the **Extensions** section of <https://github.com/dhamaniasad/awesome-postgres>:

```markdown
- [pggql](https://github.com/rioriost/pggql) - Native ISO/IEC 39075:2024 (GQL) property graph database engine for PostgreSQL 18 & 19 with dedicated Node/Edge Table AMs, bidirectional BFS, Row-Level Security, and Lean 4 formal verification.
```

---

## 5. Community Launch Template (`Show HN` / `r/PostgreSQL`)

**Title:**
```text
Show HN: pggql – Native ISO/IEC 39075:2024 (GQL) Graph Engine for PostgreSQL 18 & 19, verified in Lean 4
```

**Summary Points:**
1. **Why we built `pggql`**: Existing graph approaches either require running a separate database (Neo4j) or rely on openCypher translation over JSONB (Apache AGE). With ISO/IEC 39075:2024 (GQL) standardized as the official international graph query language, `pggql` brings native ISO GQL execution directly into PostgreSQL 18 and 19.
2. **How it works under the hood**:
   - Dedicated Node (`gql_node`) and Edge (`gql_edge`) Table Access Methods (Table AM)
   - `chunk-v2` varint delta-compressed adjacency lists + out-of-line delta compaction
   - Bidirectional B-Tree BFS and parallel `CustomScan` operators
   - Full Row-Level Security (`RLS`) integration on nodes and edges
3. **Formal Verification**:
   - Lean 4 proofs (`formal/PggqlSpec`, zero `sorry`) for ISO GQL pattern matching, path modes, optimizer equivalence, and RLS commutativity
   - Frama-C WP + Z3 and CBMC proofs for the C binary varint codec
4. **Try it in 10 seconds**:
   ```bash
   docker run -d --name pggql -e POSTGRES_PASSWORD=postgres -p 5432:5432 rioriost/pggql:latest
   ```
