# PostgreSQL 拡張エコシステム登録・広報ガイド

**[English](outreach_and_publishing_en.md)** | **[日本語](outreach_and_publishing_ja.md)**

本ドキュメントでは、**`pggql`** を PostgreSQL エクステンションとして広く認知・導入してもらうための各種レジストリ登録手順と、そのままコピー＆ペーストして利用できるリリース告知テンプレートをまとめています。

---

## 1. PGXN (PostgreSQL Extension Network) への登録

リポジトリ内マニフェスト: [`META.json`](../META.json)
アーカイブ生成スクリプト: [`tools/build-pgxn-archive.sh`](../tools/build-pgxn-archive.sh)（`make dist-pgxn`）

### 手順
1. **<https://manager.pgxn.org/account/register>** から PGXN Manager アカウントを申請します。
2. ローカルで PGXN 配布用 ZIP アーカイブを生成します（または GitHub Releases の `pggql-<version>.zip` を使用します）：
   ```bash
   make dist-pgxn
   ```
3. **<https://manager.pgxn.org/upload>** の Web フォーム、または CLI からアップロードします：
   ```bash
   pgxn_release --username <your-pgxn-user> pggql-1.0.0.zip
   ```
4. 登録完了後、世界中の PostgreSQL ユーザーが以下の1コマンドで導入できるようになります：
   ```bash
   pgxn install pggql
   ```

---

## 2. Trunk (`pgt.dev`) レジストリへの公開

リポジトリ内マニフェスト: [`Trunk.toml`](../Trunk.toml)

### 手順
1. **<https://pgt.dev>** に GitHub アカウントでサインインし、API トークンを発行します。
2. 以下のコマンドでビルド・公開します：
   ```bash
   trunk build
   trunk publish pg_gql --version 1.0.0
   ```

---

## 3. PostgreSQL 公式ニュース (`postgresql.org`) および `pgsql-announce` への投稿

PostgreSQL 公式ニュース（**<https://www.postgresql.org/account/news/>**）および **`pgsql-announce@lists.postgresql.org`** メーリングリストは、世界中の DBA、ディストリビューションメンテナ（PGDG `apt.postgresql.org` / `yum.postgresql.org`）、マネージド DB 事業者が購読する最も重要な公式告知チャネルです。

### 投稿用英文テンプレート（コピー＆ペースト用）

**件名 (Title):**
```text
pggql 1.0.0-rc1 Released: Native ISO/IEC 39075:2024 (GQL) Graph Database Engine for PostgreSQL 18 & 19
```

**本文 (Body):**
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

## 4. `awesome-postgres` および PostgreSQL Wiki への掲載

### `dhamaniasad/awesome-postgres` への Pull Request 追記行
<https://github.com/dhamaniasad/awesome-postgres> の **Extensions** セクションに以下の1行を追加して PR を作成します：

```markdown
- [pggql](https://github.com/rioriost/pggql) - Native ISO/IEC 39075:2024 (GQL) property graph database engine for PostgreSQL 18 & 19 with dedicated Node/Edge Table AMs, bidirectional BFS, Row-Level Security, and Lean 4 formal verification.
```

---

## 5. 技術コミュニティ発信テンプレート（Hacker News `Show HN` / Reddit `r/PostgreSQL` / Zenn・Qiita）

### Hacker News (`Show HN`) / Reddit (`r/PostgreSQL`) タイトル案
```text
Show HN: pggql – Native ISO/IEC 39075:2024 (GQL) Graph Engine for PostgreSQL 18 & 19, verified in Lean 4
```

### 日本語技術記事（Zenn / Qiita / ブログ）タイトル・構成案
- **タイトル案**:
  `PostgreSQL 18/19 ネイティブの ISO GQL グラフDB拡張「pggql」を開発し、Lean 4 で形式検証して Neo4j / Apache AGE と性能比較した話`
- **主要トピック**:
  1. **背景**: 2024年に国際標準化されたグラフ問い合わせ言語 **ISO/IEC 39075:2024 (GQL)** と、別プロセス型（Neo4j）・openCypher 変換型（Apache AGE）の課題
  2. **アーキテクチャ**: 専用 Node/Edge Table AM、`chunk-v2` 圧縮隣接リスト、双方向 B-Tree BFS、並列 `CustomScan`、行レベルセキュリティ（RLS）のネイティブ統合
  3. **性能検証**: LDBC SNB Interactive / LSQB / 最短経路探索 / OLTP トランザクションにおける **pggql vs Neo4j 5.26 vs Apache AGE 1.8.0** の再現可能なベンチマーク結果
  4. **多層形式検証**: Lean 4（`0 sorry`）によるパターン照合・パスモード・最適化等価性・RLS 可換性の機械検証と、Frama-C WP + Z3 / CBMC による C バイナリコーデックのメモリ安全性証明
  5. **10秒で試せるワンライナー**:
     ```bash
     docker run -d --name pggql -e POSTGRES_PASSWORD=postgres -p 5432:5432 rioriost/pggql:latest
     ```
