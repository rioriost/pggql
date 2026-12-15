<div align="center">

# pggql

### PostgreSQL のための高速・高信頼 ISO GQL グラフデータベースエンジン

<p>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT%20%2F%20PostgreSQL-blue.svg" alt="License: MIT / PostgreSQL"></a>
  <a href="https://www.iso.org/standard/76120.html"><img src="https://img.shields.io/badge/ISO%2FIEC%2039075%3A2024-GQL%20(236%2F236%20Annex%20D)-007ec6.svg" alt="ISO GQL"></a>
  <a href="https://www.postgresql.org/"><img src="https://img.shields.io/badge/PostgreSQL-18%20%7C%2019-336791.svg" alt="PostgreSQL 18 | 19"></a>
  <a href="https://hub.docker.com/r/rioriost/pggql"><img src="https://img.shields.io/badge/Docker%20Hub-rioriost%2Fpggql-2496ED?logo=docker&logoColor=white" alt="Docker Hub: rioriost/pggql"></a>
  <a href="formal/README.md"><img src="https://img.shields.io/badge/Verified-Lean%204%20%7C%20Frama--C%20%7C%20CBMC%20%7C%20TLA%2B-2ea44f.svg" alt="Formal Verification"></a>
</p>

<p>
  <a href="README.md">English</a> | <strong>日本語</strong>
</p>

<p>
  <a href="#-pggql-とは">概要</a> •
  <a href="#-pggql-の特長">特長</a> •
  <a href="#-neo4j--apache-age-との比較">競合比較</a> •
  <a href="#-パフォーマンスとベンチマーク">ベンチマーク</a> •
  <a href="#-ユーザーガイド">ユーザーガイド</a> •
  <a href="#-クイックスタート">クイックスタート</a> •
  <a href="#-データ移行とバルクロードpggql-tools">データ移行</a> •
  <a href="#-インデクシングとパフォーマンスチューニング運用者向け">チューニングガイド</a> •
  <a href="#-開発者ガイド">開発者ガイド</a> •
  <a href="#-ドキュメント一覧">ドキュメント</a>
</p>

</div>

---

## 🌐 pggql とは？

**pggql**（`CREATE EXTENSION pg_gql`）は、プロパティグラフの国際標準クエリ言語である **ISO GQL（ISO/IEC 39075:2024 + Cor. 1:2026）** に準拠してゼロから設計・実装された、PostgreSQL ネイティブのグラフデータベース拡張です。

別プロセスのグラフデータベースとの二重管理や、単純な JSONB テーブルラッパーとは異なり、**pggql は PostgreSQL カーネル内部に専用のグラフストレージと実行エンジンを直接統合**します。ノード・エッジ専用の Table Access Method（`gql_node` / `gql_edge`）、圧縮隣接チャンク（`chunk-v2`）と更新差分デルタ、グラフ統計に基づくコストベース最適化器、そして C レベルの高速グラフ演算子（`GqlBfsDirect`、`execute_fixed_count`、並列対応 `GqlGraphScan` CustomScan）を備えています。すべてのグラフ読取り・書込みは、PostgreSQL 本体の **MVCC**、**WAL**、**PITR（ポイントインタイムリカバリ）**、**物理ストリーミングレプリケーション**、**直列化可能スナップショット分離（SSI）**、および **行レベルセキュリティ（RLS）** と完全に統合されて動作します。

---

## ✨ pggql の特長

- **国際標準 ISO GQL の包括的サポート**: ISO/IEC 39075:2024 + Cor. 1:2026 の最低適合プロファイル（`GC04` + `GG01`）および **Annex D の全 236 任意機能 ID** を実装。スキーマレスな開放グラフ（`ANY`）、厳格な型制約を持つ閉鎖グラフ（`PROPERTY GRAPH { ... }`）、名前付きグラフ型、パスモード（`WALK` / `TRAIL` / `SIMPLE` / `ACYCLIC`）、最短経路選択（`ALL SHORTEST` / `ANY SHORTEST` / `SHORTEST k` / `SHORTEST k GROUPS`）、量化・複合パス、`CALL` 手続き、`LET` / `FOR` / `FILTER`、トランザクショナルな更新（`INSERT` / `SET` / `REMOVE` / `DETACH DELETE`）を利用できます。
- **Neo4j および Apache AGE を上回る探索・更新性能**: B-Tree 直接走査による双方向 BFS（`GqlBfsDirect`）、1パスネイティブ固定パターン集約（`execute_fixed_count`）、有界量化パスの非再帰展開、並列 `CustomScan`（`GqlGraphScan`）により、LDBC SNB、LSQB、BI 分析クエリで低レイテンシを実現し、並行グラフトランザクションでは **Apache AGE 1.8.0 や Neo4j 5.26.33 の 3〜14 倍のコミットスループット**を達成しています。
- **専用 Table Access Method と MVCC ストレージ**: `gql_node` / `gql_edge` Table AM が標準 8 KiB PostgreSQL ページ上に heap 互換の MVCC ヘッダー付きネイティブレコードを格納。コア TOAST、インライン属性のゼロコピー参照、スナップショット安全なバッチ隣接 Compaction を備えます。
- **マルチテナント対応の行レベルセキュリティ（RLS）**: ノードおよびエッジに対する PostgreSQL の `USING` / `WITH CHECK` RLS ポリシーをすべての探索ホップで強制。ネイティブ C BFS や単一パス集約演算子の内部でも RLS 可視性キャッシュを適用し、権限のない頂点・辺を経由する情報漏えいを防止します。
- **SQL と GQL のシームレスなハイブリッド統合**: 標準 SQL クエリ内から `gql.query` / `gql.execute` / `gql.request` を直接呼び出し可能。`PARALLEL SAFE` 実行、プランナー行数推定フック（`SUPPORT gql._query_support`）、名前付きパラメーター、`DestTuplestore` による直接ストリーミングに対応しています。
- **形式手法による意味論・メモリ安全性の証明**: ISO GQL のパターン照合、パスモード、最短経路選択、型束縛単調性、および最適化変換の等価性を **Lean 4**（公理・`sorry` なし）で機械検証し、**Frama-C WP（Z3）**、**CBMC**、**TLA+** による検証を組み合わせています。

---

## ⚖️ Neo4j / Apache AGE との比較

| 比較項目 | **pggql** (`pg_gql`) | **Apache AGE** | **Neo4j Community** |
| :--- | :--- | :--- | :--- |
| **クエリ言語規格** | **ISO/IEC 39075:2024 GQL**（最低適合 + Annex D 全236機能） | openCypher サブセット | Cypher（一部 GQL 互換） |
| **デプロイ形態** | **PostgreSQL プロセス内ネイティブ拡張**（PG 18 / 19） | PostgreSQL プロセス内拡張 | 独立した JVM データベースサーバー |
| **グラフスキーマ方式** | **開放グラフ（スキーマレス）と閉鎖グラフ型（厳格な型DDL）の双方** | スキーマレス（ラベル単位） | スキーマレス（任意制約） |
| **ストレージエンジン** | **専用 Node/Edge Table AM** + 圧縮隣接チャンク (`chunk-v2`) + B-Tree | 標準 Heap テーブル + `agtype` | 独自ネイティブストア |
| **SQL との統合性** | **ネイティブ SQL 関数**、`PARALLEL SAFE`、プランナー `SUPPORT`、`CustomScan` | `cypher()` 集合返却関数 | 外部コネクタ / FDW が必要 |
| **トランザクション・分離レベル** | **PostgreSQL ACID、MVCC、SSI (`SERIALIZABLE`)、WAL、PITR 完全対応** | PostgreSQL ACID / MVCC | Read Committed 既定、独自 WAL |
| **行レベルセキュリティ (RLS)** | **ノード・エッジ単位の PostgreSQL RLS を全探索ホップで強制** | 内部テーブルへの手動設定 | Enterprise 版のみ（RBAC） |
| **形式検証 (Formal Verification)** | **Lean 4**（意味論・最適化）+ **Frama-C / CBMC** + **TLA+** | なし | なし |
| **ライセンス** | **MIT / PostgreSQL** | Apache-2.0 | GPLv3 (Community) / 商用 |

---

## 🚀 パフォーマンスとベンチマーク

同一条件の 2 CPU・2 GiB Linux ARM64 仮想マシン（Apple M4 Max 上の Apple Container、`PostgreSQL 18.7` 上の `pggql` と `Apache AGE 1.8.0`、および `Neo4j 5.26.33 Community`）で、既定のグラフスキーマ・インデックスを用いて測定し、独立したオラクルで全結果行を検証した実測値です。再現手順と詳細な分析は [Neo4j および Apache AGE 比較環境](docs/engine_comparison_ja.md) を参照してください。

### 探索・分析クエリ応答時間（中央値 `ms` — 小さいほど高速）

| ベンチマーク | ワークロード | クエリ内容 | **pggql** | **Apache AGE 1.8.0** | **Neo4j 5.26.33** |
| :--- | :--- | :--- | ---: | ---: | ---: |
| **LDBC SNB** (SF 0.1) | `is3` | 友人の一覧（成立日時・ID順ソート） | **0.174 ms** | 4.655 ms | 0.677 ms |
| **LDBC SNB** (SF 0.1) | `ic9` | 友人・友人の友人による指定日時前の最新20件の投稿 | **1.720 ms** | 237.419 ms | 31.894 ms |
| **LDBC SNB** (SF 0.1) | `ic13` | 無向 `KNOWS` エッジ上の無界最短経路長 | **0.273 ms** | 4.922 ms | 0.543 ms |
| **LSQB** (SF 0.1) | `q1` | 4ホップ有向チェインの件数集計（`8,773,828` 件） | **34.493 ms** | 7,761.183 ms | 343.094 ms |
| **LSQB** (SF 0.1) | `q2` | 無向辺で閉じる4ホップ閉路の件数集計（`82,990` 件） | **28.111 ms** | 2,092.058 ms | 108.161 ms |
| **LSQB** (SF 0.1) | `q4` | 3本の有向枝を持つスターパターンの集計（`784,511` 件） | **31.324 ms** | 282.486 ms | 486.963 ms |
| **LSQB** (SF 0.1) | `q5` | 葉ラベルを共有する3ホップ鎖の集計（`1,079,722` 件） | **28.619 ms** | 304.912 ms | 385.097 ms |
| **BI 分析** (SF 0.1) | `country_membership` | 国別の3ホップ経路数とユニーク人物数のグループ集計 | **27.256 ms** | 493.863 ms | 32.752 ms |
| **BI 分析** (SF 0.1) | `forum_replies` | 返信数・ユニーク投稿数による上位20フォーラム抽出 | **29.786 ms** | 134.455 ms | 48.075 ms |
| **最短経路** (w=16) | `wide_all` | 分岐ダイヤモンドグラフ上の全最短経路列挙 | **0.092 ms** | 0.095 ms | 0.790 ms |
| **最短経路** (w=16) | `wide_miss` | 非連結端点に対する成分全体の到達不能確認 | **0.118 ms** | 0.141 ms | 0.723 ms |
| **パターン行列** (w=16) | `triangle` | 始点固定の3エッジ有向三角形パターン探索 | **0.207 ms** | 0.785 ms | 1.244 ms |

### 並行 ACID グラフトランザクション性能（コミット済み `TPS` — 大きいほど高速）

永続化設定（`fsync=on`, `synchronous_commit=on`）を有効にした状態で、ノード・エッジの挿入、リビジョン更新、旧要素の `DETACH DELETE` を行うトランザクションベンチマーク結果です。

| ワークロード | 同時接続数 | **pggql (TPS / p95)** | **Apache AGE 1.8.0 (TPS / p95)** | **Neo4j 5.26.33 (TPS / p95)** |
| :--- | ---: | ---: | ---: | ---: |
| **書込み専用 (Write-Only)** | 1 接続 | **1,510 TPS** (0.90 ms) | 298 TPS (3.70 ms) | 445 TPS (5.63 ms) |
| **書込み専用 (Write-Only)** | 4 接続 | **2,150 TPS** (2.77 ms) | 526 TPS (32.31 ms) | 1,190 TPS (9.91 ms) |
| **書込み専用 (Write-Only)** | 8 接続 | **1,792 TPS** (6.91 ms) | 519 TPS (45.15 ms) | 1,670 TPS (24.32 ms) |
| **混合 (読取り75% / 書込み25%)** | 1 接続 | **4,325 TPS** (0.91 ms) | 1,115 TPS (4.01 ms) | 653 TPS (6.74 ms) |
| **混合 (読取り75% / 書込み25%)** | 4 接続 | **7,197 TPS** (2.89 ms) | 1,905 TPS (32.73 ms) | 1,624 TPS (26.86 ms) |
| **混合 (読取り75% / 書込み25%)** | 8 接続 | **7,186 TPS** (6.59 ms) | 1,916 TPS (43.73 ms) | 2,193 TPS (36.83 ms) |

---

# 📖 ユーザーガイド

## 📦 インストール方法

**pggql** は Linux および macOS 上の **PostgreSQL 18** と **PostgreSQL 19** をサポートしています。

### 1. Docker Hub 公式イメージの利用（推奨 — PostgreSQL 18 / 19 組込み済み）

Docker Hub の [`rioriost/pggql`](https://hub.docker.com/r/rioriost/pggql) にて、`pg_gql` をプリインストールし初回起動時に自動で `CREATE EXTENSION IF NOT EXISTS pg_gql;` を有効化するマルチアーキテクチャ（`linux/amd64`, `linux/arm64`）公式イメージを公開しています。

```bash
# PostgreSQL 18 + pggql 組込み済みイメージの起動
docker run -d --name pggql-db \
  -e POSTGRES_PASSWORD=postgres \
  -p 5432:5432 \
  rioriost/pggql:pg18

# psql で接続
docker exec -it pggql-db psql -U postgres
```

**PostgreSQL 19** を使用する場合は `rioriost/pggql:pg19` を指定します。

```bash
docker run -d --name pggql-pg19 \
  -e POSTGRES_PASSWORD=postgres \
  -p 5432:5432 \
  rioriost/pggql:pg19
```

| Docker Hub タグ | ベース PostgreSQL イメージ | 内容 |
| :--- | :--- | :--- |
| `rioriost/pggql:latest`, `rioriost/pggql:pg18` | `postgres:18.x-bookworm` | 最新版 `pggql` + 最新 PostgreSQL 18 |
| `rioriost/pggql:pg19` | `postgres:19.x-bookworm` | 最新版 `pggql` + 最新 PostgreSQL 19 |
| `rioriost/pggql:<ver>-pg18.<minor>` | `postgres:18.<minor>-bookworm` | `pggql` バージョンおよび PG 18 マイナーバージョン固定 |
| `rioriost/pggql:<ver>-pg19.<minor>` | `postgres:19.<minor>-bookworm` | `pggql` バージョンおよび PG 19 マイナーバージョン固定 |

### 2. パッケージマネージャーによるインストール（Debian `.deb` / PGXN / Homebrew）

- **Debian / Ubuntu（GitHub Releases の `.deb` バイナリパッケージ）**
  ```bash
  # PostgreSQL 18 用（PostgreSQL 19 の場合は 18 を 19 に読み替えてください）
  curl -LO https://github.com/rioriost/pggql/releases/latest/download/postgresql-18-pggql_1.0.0-1_amd64.deb
  sudo apt-get install -y ./postgresql-18-pggql_1.0.0-1_amd64.deb
  ```
- **PGXN (`pgxnclient`)**
  ```bash
  pgxn install pggql
  ```
- **macOS（Homebrew Formula）**
  ```bash
  git clone https://github.com/rioriost/pggql.git
  brew install --build-from-source ./pggql/packaging/homebrew/pggql.rb
  ```

### 3. ソースコードからのビルド・インストール（PGXS）

PostgreSQL（18 または 19）のサーバーおよび開発ヘッダー（`pg_config`）、C11 コンパイラ（`gcc` または `clang`）、ICU 開発ヘッダー（`libicu-dev`）、`make` をインストールします。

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

リポジトリをクローンし、`Makefile.pgxs` を用いて拡張をビルド・インストールします。

```bash
git clone https://github.com/rioriost/pggql.git
cd pggql
make -f Makefile.pgxs
sudo make -f Makefile.pgxs install
```

`pg_config` が `PATH` に含まれていない場合は、`PG_CONFIG` を明示的に指定してください。

```bash
make -f Makefile.pgxs PG_CONFIG=/usr/lib/postgresql/18/bin/pg_config
sudo make -f Makefile.pgxs PG_CONFIG=/usr/lib/postgresql/18/bin/pg_config install
```

### 4. ローカルでのコンテナビルド・実行

Apple Silicon 搭載の macOS 環境では、[Apple Container](https://github.com/apple/container) を使って即座に対話環境を起動できます。

```bash
container system start --enable-kernel-install
make psql
```

本番用の軽量ランタイムイメージ（`Dockerfile`）をローカルでビルド・検証する場合は以下を実行します。

```bash
make runtime-image runtime-image-pg19
make test-runtime-image
```

---

## ⚙️ インストール後の初期設定

**pggql** を利用するデータベースで、PostgreSQL スーパーユーザーとして一度だけ拡張を有効化します。

```sql
CREATE EXTENSION pg_gql;
SELECT gql.version();
```

### スキーマと権限に関する注意事項

- **専用スキーマ (`gql`)**: `pg_gql` はすべての型・カタログビュー・API 関数を `gql` スキーマにインストールします。接続ごとに `LOAD` や `SET search_path` を実行する必要はなく、`gql.*` 修飾名でそのまま呼び出せます。
- **セキュリティ上の注意**: 他のロールにデータベースの `CREATE` 権限を付与する**前**に `CREATE EXTENSION pg_gql` を実行してください。各グラフは管理用スキーマ内に専用テーブルを作成し、呼び出し元ユーザーのテーブル ACL および行レベルセキュリティ（RLS）に従って安全に実行（`SECURITY INVOKER`）されます。

---

## ⚡ クイックスタート

### 1. プロパティグラフの作成

ISO GQL の DDL を用いて、**スキーマレスな開放グラフ（`ANY`）** または **厳格な型制約を持つ閉鎖グラフ（`PROPERTY GRAPH { ... }`）** を作成できます。

```sql
-- 方法 A: 開放プロパティグラフの作成（任意のラベル・プロパティを格納可能）
SELECT gql.execute_ddl('CREATE PROPERTY GRAPH social ANY');

-- 方法 B: 閉鎖プロパティグラフの作成（ノード型・エッジ型・端点制約・必須属性を厳格に検証）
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

### 2. ノードと有向エッジの挿入 (`INSERT`)

`gql.execute` を使用して、トランザクション内でノードとエッジを挿入します。

```sql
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

### 3. パターン照合クエリ (`MATCH ... WHERE ... RETURN`)

`gql.query` で読み取り専用の ISO GQL クエリを実行し、型付きの SQL 列として結果を取得します。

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

### 4. 最短経路探索と可変長パス (`SHORTEST` / 量指定子)

ISO GQL のパスモード（`WALK`, `TRAIL`, `SIMPLE`, `ACYCLIC`）および最短経路セレクタ（`ANY SHORTEST`, `ALL SHORTEST`, `SHORTEST k`, `SHORTEST k GROUPS`）を利用できます。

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

### 5. プロパティ更新と要素削除 (`SET` / `REMOVE` / `DETACH DELETE`)

```sql
-- 照合した要素のプロパティを更新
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

-- ノードとそれに接続するすべてのエッジを一括削除
SELECT * FROM gql.execute(
  'social',
  $$
    MATCH (p:Person WHERE p.name = 'Carol')
    DETACH DELETE p
  $$
) AS t(deleted bigint);
```

### 6. 複合 GQL プログラムと手続き呼び出し (`gql.request`)

`gql.request` は、ロールに設定された `pg_gql.home_graph` 等を対象に、セッション制御、カタログ DDL、`CALL` 手続き、`LET`、`FOR`、`FILTER`、`UNION`、`NEXT` パイプラインを含む完全な ISO GQL プログラムを実行します。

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

## 🧰 主要 SQL API リファレンス

| SQL 関数 / 型 | 揮発性 / 並列対応 | 説明 |
| :--- | :--- | :--- |
| `gql.query(p_graph, p_query [, p_parameters [, p_max_rows [, p_max_states]]])` | `STABLE` / `PARALLEL SAFE` | 呼び出し元の ACL / RLS 下で読み取り専用 GQL クエリを実行し、型付き SQL 行を返します（`p_max_rows`・`p_max_states` の既定値は `100000`）。 |
| `gql.query_typed(p_graph, p_query, p_parameters [, p_max_rows [, p_max_states]])` | `STABLE` / `PARALLEL SAFE` | `jsonb` の代わりに無損失の `gql.parameter[]`（`gql.property_scalar` / 要素参照）を受け取って読み取り専用 GQL クエリを実行します。 |
| `gql.execute(p_graph, p_query [, p_parameters [, p_max_rows [, p_max_mutations [, p_max_bindings [, p_max_states]]]]])` | `VOLATILE` | トランザクション対応の GQL 更新文（`INSERT`, `SET`, `REMOVE`, `[DETACH] DELETE`）を実行します（`p_max_rows`・`p_max_mutations` の既定値は `100000`）。 |
| `gql.execute_ddl(p_statement)` | `VOLATILE` | GQL カタログ DDL（`CREATE/DROP PROPERTY GRAPH`, `CREATE/DROP PROPERTY GRAPH TYPE`）を実行します。 |
| `gql.request(p_query [, p_parameters [, p_max_rows [, p_max_states]]])` | `VOLATILE` | セッション設定・DDL・クエリ・更新・`NEXT` 連鎖を含む ISO GQL リクエストを実行し、型付き SQL 行を返します。 |
| `gql.flag(p_statement)` | `STABLE` / `PARALLEL SAFE` | GQL 文の構文を検査し、使用する非コアの ISO/IEC 39075 機能コード `(feature_id, character_position)` を返します。 |
| `gql.create_graph(p_graph)` / `gql.drop_graph(p_graph)` | `VOLATILE` | ネイティブグラフを作成・削除する SQL ライフサイクル関数です。 |
| `gql.compact(p_graph [, p_max_chunks])` | `VOLATILE` | 更新差分（`_adj_delta`）を最大 `p_max_chunks`（既定 `128`）単位で圧縮隣接チャンク（`chunk-v2`）へ統合します。 |
| `gql.walk(p_graph, p_start, p_max_hops [, p_direction [, p_max_results]])` | `STABLE` | `p_start` を起点に有界な幅優先探索を実行します（`p_direction` は `'out'` / `'in'` / `'both'`）。 |
| `gql.graphid` | スカラー型 | 物理 TID に依存しない正の符号付き 64 ビット論理グラフ要素 ID。 |
| `gql.property_scalar` / `gql.property_map` | バイナリ型 | 無損失の型付きスカラー（`bool`, `int4`, `int8`, `numeric`, `float8`, 生 UTF-8）およびソート済みバイナリプロパティマップ。 |
| `gql.node_value` / `gql.edge_value` / `gql.path_value` | 複合型 | ノード・有向/無向エッジ・探索パスを表す SQL 複合型。 |

---

## 🔌 各種言語ドライバからの利用（`psycopg`、JDBC など）

**pggql** は純粋な PostgreSQL 拡張として動作するため、独自の通信プロトコルや専用 SDK を必要とせず、**すべての標準 PostgreSQL ドライバ**（Python `psycopg` / `asyncpg`、Java `JDBC`、Node.js `pg`、Go `pgx`、Rust `tokio-postgres` など）からそのまま利用できます。

### 非オートコミット接続におけるトランザクションの扱い

`gql.execute_ddl`、`gql.create_graph`、`gql.execute`、`gql.request` を含むすべての変更操作は、**PostgreSQL の標準トランザクション管理下**で動作します。接続ごとの `LOAD` や `SET search_path` が不要なため、暗黙トランザクションの罠（savepoint 問題）も発生しません。

| 実行文 | トランザクション対象 | 非オートコミット時に他セッションへの公開に `COMMIT` が必要か？ |
| :--- | :---: | :---: |
| `SELECT gql.execute_ddl('CREATE PROPERTY GRAPH ...')` | **はい** | **必要**（ロールバック時はグラフ作成も取り消されます） |
| `SELECT * FROM gql.execute('g', 'INSERT ...')` | **はい** | **必要** |
| `SELECT * FROM gql.query('g', 'MATCH ... RETURN ...')` | **はい**（Snapshot 読取り） | 不要（読み取り専用） |
| `SELECT gql.compact('g')` | **はい** | **必要** |

#### Python (`psycopg` v3) の実装例

```python
import json
import psycopg

with psycopg.connect("postgresql://postgres@localhost:5432/mydb") as conn:
    with conn.cursor() as cur:
        # `with conn:` ブロック終了時に DDL とデータ更新が原子的に COMMIT される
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

        # パラメーター付き GQL 読み取りと型付き SQL 射影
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

#### Java (`JDBC`) の実装例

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

## 🚚 データ移行とバルクロード（pggql-tools）

既存のグラフデータベースやリレーショナルテーブルから **pggql** へのデータ移行・大規模バルクロードには、公式移行・等価性検証ツールキット **[`pggql-tools`](https://github.com/rioriost/pggql-tools)**（[日本語ドキュメント](https://github.com/rioriost/pggql-tools/blob/main/README.ja.md) / [Docker Hub: `rioriost/pggql-tools`](https://hub.docker.com/r/rioriost/pggql-tools)）を利用できます。

- **対応データソース**: **CSV ファイル**、**PostgreSQL テーブル／SQL クエリ**、**Apache AGE**、**Neo4j（4.4+ / 5.x）**、**Azure Cosmos DB（NoSQL API / Apache Gremlin API）**。
- **無損失・再開可能な高速バルクロード**: 異種システム間の外部 ID から `gql.graphid` への決定論的マッピング、64 ビット整数や任意精度 `DECIMAL` を含む属性の無損失格納（`native-typed-v3`）、PostgreSQL バイナリ `COPY` による省メモリストリーミング、チェックポイントからのクラッシュ再開、シャドウグラフへのロードと `gql.compact()` 実行後の無停止切り替えに対応しています。
- **3段階の等価性検証**: 公開前に、構造カウント・次数分布の照合、全ノード・全エッジの正規化 SHA-256 マルチセットダイジェスト一致、および実 `gql.query` トラバーサル検証を実行できます。

👉 **インストール方法、`job.yaml` のコネクタ設定例、CLI コマンドの詳細は [`rioriost/pggql-tools`（日本語 README）](https://github.com/rioriost/pggql-tools/blob/main/README.ja.md) を参照してください。**

---

## 📈 インデクシングとパフォーマンスチューニング（運用者向け）

**pggql** は、独自のカスタム Index Access Method（Index AM）を実装せず、**PostgreSQL ネイティブのインデックス（`nbtree`・`gin`）と専用の Table Access Method（`graph_node_am`・`graph_edge_am`）の組み合わせだけで、Neo4j や Apache AGE と同等以上の探索・更新性能を発揮する**設計となっています。

- **64-bit `gql.graphid` と C レベル直接 B-Tree 走査 (`GqlBfsDirect`)**: `btint8cmp` / `btint8sortsupport` によるレジスタ比較に加え、固定端点の最短経路探索では SQL/SPI を介さず `nodes_pkey`・`outgoing`・`incoming` B-Tree を C から直接双方向走査します（`0.077〜0.186 ms`）。
- **カバリングインデックスによるヒープ参照ゼロの多段展開**: グラフ作成時に自動生成される `outgoing (source, id) INCLUDE (target)` および `incoming (target, id) INCLUDE (source)` により、PostgreSQL ネイティブの **Index-Only Scan** でエッジテーブル本体に触れずに高速展開します。
- **部分タプルデコードと低い書き込み増幅**: `graph_node_am` / `graph_edge_am` が不要な `jsonb` プロパティ展開をスキップしつつ、二次インデックス肥大化による書き込み増幅を抑えることで、**1,290〜2,065 書き込み TPS（4〜8 CPU 環境で最大 5,800+ TPS）・混合 5,777 TPS** を実現します。

👉 **多様なエッジラベルを持つ大規模グラフ向けのカバリングインデックス／部分インデックス設計、プロパティ検索用の式・GIN インデックス、バルクロード後の `VACUUM (ANALYZE)`、`gql.compact()` の運用手順、`pg_gql.*` GUC および `postgresql.conf` の推奨設定については、[パフォーマンス＆インデックスチューニングガイド](docs/tuning_guide_ja.md) を参照してください。**

---

# 🛠️ 開発者ガイド

## 🏗️ システムアーキテクチャ

```mermaid
flowchart TD
    Client["SQL / アプリケーションクライアント (psql, psycopg, JDBC)"] --> API["SQL エントリポイント (gql.request / gql.query / gql.execute)"]
    API --> Parser["ISO GQL 字句解析・構文解析・意味解析器 (src/query/parse.c)"]
    Parser --> IR["解決済み Graph Relational IR・静的型検査"]
    IR --> CBO["グラフコストベース最適化器・エンドポイント統計キャッシュ (src/query/plan.c)"]
    CBO --> DirectBFS["B-Tree 直接走査 双方向 BFS (GqlBfsDirect)"]
    CBO --> FixedAgg["1パスネイティブ固定パターン集約 (execute_fixed_count)"]
    CBO --> CustomScan["並列対応 CustomScan プロバイダ (GqlGraphScan)"]
    CBO --> UnrolledSQL["非再帰展開 / 再帰 SQL 生成 & DestTuplestore 直接ストリーミング"]
    DirectBFS --> Storage["専用 Node / Edge Table AM (gql_node / gql_edge)"]
    FixedAgg --> Storage
    CustomScan --> Storage
    UnrolledSQL --> Storage
    Storage --> Adj["圧縮隣接チャンク (chunk-v2) & 更新差分デルタ"]
    Storage --> PGCore["PostgreSQL 18 / 19 コア基盤: MVCC, WAL, SSI, TOAST, B-Tree & RLS"]
    Adj --> PGCore
```

### ディレクトリ構成

| ディレクトリ / ファイル | 役割 |
| :--- | :--- |
| `src/pg_gql.c`, `src/storage.c` | 拡張モジュール初期化、グラフカタログ管理、ID 採番、SQL API エントリポイント |
| `src/record.c`, `src/record.h` | `native-v2` / `native-typed-v3` ノード・エッジレコードのバイナリエンコード・デコード |
| `src/adjacency.c` | `chunk-v2` varint 圧縮隣接リスト、デルタマージ、バッチ Compaction |
| `src/native/` | `gql_node` / `gql_edge` 専用 Table AM、カスタム TupleTableSlot、PostgreSQL 18 / 19 MVCC・WAL 統合 |
| `src/query/parse.c` | ISO/IEC 39075:2024 GQL 字句解析・再帰下降パーサー・意味解析器 |
| `src/query/plan.c` | グラフコストベース最適化器、`GqlEndpointStatCache`、非再帰パス展開、SQL コード生成 |
| `src/query/execute.c` | クエリ実行、`execute_fixed_count`、並列 `GqlGraphScan` CustomScan、`DestTuplestore` ストリーミング |
| `src/query/shortest.c` | RLS 可視性キャッシュ対応の B-Tree 直接走査双方向 BFS（`GqlBfsDirect`） |
| `formal/` | **Lean 4** 形式仕様（`PggqlFormal.lean`）、**Frama-C** ACSL 契約、**CBMC** ハーネス、**TLA+** モデル |
| `test/` | SQL 回帰テスト 27 本（`test/sql/`）、分離レベルテスト 22 本（`test/specs/`）、リカバリ・レプリケーション TAP テスト 90 本（`test/t/`） |
| `tools/` | コンテナテストランナーおよび Apache AGE / Neo4j 比較ベンチマークスイート |

---

## 🧪 ビルド・テスト・形式検証の実行手順

### コンテナベースの開発・テスト（macOS Apple Silicon）

[Apple Container](https://github.com/apple/container) 1.7.1 以降を使用することで、Docker Desktop やホスト上の PostgreSQL インストールなしに全テストを実行できます。

```bash
# Apple Container ランタイムの起動
container system start --enable-kernel-install

# PostgreSQL 18 上での全テスト実行（回帰 27 本、分離 22 本、TAP 90 本）
make test

# PostgreSQL 19 上での全テスト実行
make test-pg19

# ツールチェーンベースイメージを保持して高速に反復テストを実行（約 38 秒）
make test-base-image TEST_BASE_IMAGE=pggql-test-base:pg18-trixie
TEST_BASE_IMAGE=pggql-test-base:pg18-trixie make test
```

### 形式検証・規格適合チェック

```bash
# Lean 4 による ISO GQL 形式仕様のビルドと全定理の証明検証（--wfail, sorry なし）
make test-formal

# Lean 4 形式モデルと実 PostgreSQL エンジンの差分検証
make test-formal-engine

# Frama-C WP と Z3 による varint 隣接エンコーダの ACSL 契約検証
make test-frama-c

# Unicode 16.0 正規化・識別子 (XID) および CLDR 46 UCA 照合順序の検証
make test-unicode UNICODE_DATA_DIR=/path/to/ucd
make test-uca UNICODE_DATA_DIR=/path/to/ucd
```

### Docker Hub 自動ビルド・テスト・プッシュ CI/CD パイプライン

GitHub Actions ワークフロー [`.github/workflows/docker-publish.yml`](.github/workflows/docker-publish.yml) により、PostgreSQL 18 / 19 組込み済み公式イメージ（`rioriost/pggql`）のビルド・テスト・Docker Hub プッシュが自動化されています。

1. **自動起動トリガー**:
   - **`pggql` のバージョンアップ**: 新しいリリースタグ（`pggql-*`, `v*.*.*`）または `main` ブランチへの変更プッシュ時。
   - **PostgreSQL 18 / 19 のバージョンアップ**: 日次スケジュール実行される `tools/resolve-pg-images.py` が Docker Hub 公式 `library/postgres` の最新 `18.x-bookworm` / `19.x-bookworm` タグおよびイメージ更新日時を監視し、新バージョンまたはセキュリティ再ビルドを自動検知。
2. **品質ゲート**: プッシュ前に必ず解決された PostgreSQL 18 / 19 の各バージョン上で **SQL 回帰テスト 27 本・分離レベルテスト 22 本・リカバリ/レプリケーション TAP テスト 90 本**、および本番ランタイムイメージの起動・GQL 実行スモークテスト（`tools/test-runtime-image.sh`）を完走させます。
3. **シークレット設定**: GitHub リポジトリの Actions Secrets に `DOCKERHUB_TOKEN`（Docker Hub アクセストークン）を設定することで、`linux/amd64` / `linux/arm64` マルチアーキテクチャイメージのプッシュと Docker Hub 概要ページの自動同期が有効になります（ユーザー名は既定で `rioriost`、Variables の `DOCKERHUB_USERNAME` で変更可能）。

### ベンチマークスイートの再現手順（`pggql` vs. Apache AGE vs. Neo4j）

```bash
# 比較用コンテナイメージ（pggql, Apache AGE 1.8.0, Neo4j 5.26.33）の作成とスモーク検証
make compare-images
make compare-smoke

# LDBC SNB Interactive v1 読み取りベンチマーク（scale: 0.1, 0.3, 1 / suite: core, extended）
make bench-snb
make bench-snb SNB_SUITE=extended SNB_SCALE=1 MEMORY=4g

# LSQB 部分グラフ照合・BI 型グラフ集計ベンチマーク
make bench-lsqb MEMORY=4g
make bench-analytics MEMORY=4g

# 最短経路、合成パターン行列、RLS オーバーヘッド、並行 ACID トランザクションの比較
make bench-shortest
make bench-patterns
make bench-shortest-rls
make bench-transactions
```

---

## 📚 ドキュメント一覧

| カテゴリ | トピック | 英語 (English) | 日本語 |
| :--- | :--- | :--- | :--- |
| **アーキテクチャ・設計** | システムアーキテクチャ・設計仕様書 | [Architecture](docs/postgresql_iso_gql_engine_design_en.md) | [アーキテクチャ設計](docs/postgresql_iso_gql_engine_design_ja.md) |
| **アーキテクチャ・設計** | 設計レビューと実装前ゲート | [Design Review](docs/design_review_en.md) | [設計レビュー](docs/design_review_ja.md) |
| **ストレージ基盤** | グラフ識別子型 (`gql.graphid`) | [Graph ID](docs/phase_1a_graphid_en.md) | [グラフID](docs/phase_1a_graphid_ja.md) |
| **ストレージ基盤** | 専用 Table AM・MVCC・Compaction・RLS | [Transactional Storage](docs/phase_1_storage_en.md) | [トランザクショナルストレージ](docs/phase_1_storage_ja.md) |
| **ストレージ基盤** | SQL 参照モデル（テスト専用オラクル） | [Reference Model](docs/phase_1b_reference_en.md) | [SQL参照モデル](docs/phase_1b_reference_ja.md) |
| **ISO GQL 言語仕様** | ISO GQL 機能対応表・適合範囲 | [Feature Matrix](docs/phase_2_features_en.md) | [機能対応表](docs/phase_2_features_ja.md) |
| **ISO GQL 言語仕様** | 開放・閉鎖プロパティグラフ型 DDL | [Graph DDL](docs/phase_2_graph_ddl_en.md) | [グラフ型DDL](docs/phase_2_graph_ddl_ja.md) |
| **ISO GQL 言語仕様** | 基本クエリ (`MATCH` / `WHERE` / `RETURN`) | [Query Execution](docs/phase_2a_query_en.md) | [クエリ実行](docs/phase_2a_query_ja.md) |
| **ISO GQL 言語仕様** | 固定長・量化・複合セグメントパス | [Path Patterns](docs/phase_2b_paths_en.md) | [量化・複合パス](docs/phase_2b_paths_ja.md) |
| **ISO GQL 言語仕様** | 最短経路探索・セレクタ | [Shortest Paths](docs/phase_2d_shortest_en.md) | [最短経路探索](docs/phase_2d_shortest_ja.md) |
| **ISO GQL 言語仕様** | トランザクショナル更新 (`INSERT`/`SET`/`DELETE`) | [Mutations](docs/phase_2e_mutations_en.md) / [INSERT](docs/phase_2f_insert_en.md) | [更新操作](docs/phase_2e_mutations_ja.md) / [INSERT](docs/phase_2f_insert_ja.md) |
| **最適化・性能検証** | パフォーマンス＆インデックスチューニングガイド（運用者向け） | [Tuning Guide](docs/tuning_guide_en.md) | [チューニングガイド](docs/tuning_guide_ja.md) |
| **最適化・性能検証** | コストベース最適化器・自動実行計画 | [CBO](docs/phase_2_cbo_en.md) / [Autoplan](docs/phase_2ab_automatic_planning_en.md) | [コストベース最適化](docs/phase_2_cbo_ja.md) / [自動計画](docs/phase_2ab_automatic_planning_ja.md) |
| **最適化・性能検証** | Neo4j / Apache AGE 性能比較ベンチマーク | [Benchmarks](docs/engine_comparison_en.md) | [ベンチマーク比較](docs/engine_comparison_ja.md) |
| **開発・形式検証** | 開発手順・テスト・Lean 4 / Frama-C 形式検証 | [Development](docs/development_en.md) / [Formal](formal/README.md) | [開発・テスト](docs/development_ja.md) / [形式検証](formal/README.md) |

---

## 🤝 コントリビューション・セキュリティ

バグ報告、ベンチマーク検証、ドキュメント改善、プルリクエストを歓迎します。

- コーディング規約、PGXS ビルド方針、テスト要件、Lean 4 / Frama-C 検証フローについては [CONTRIBUTING.md](CONTRIBUTING.md) を参照してください。
- 脆弱性の報告手順やセキュリティポリシーについては [SECURITY.md](SECURITY.md) を参照してください。

---

## 📄 ライセンス

プロジェクト独自のコードおよびドキュメントは [MIT License](LICENSE) の下で提供されます。
`src/native/pg/` 配下の PostgreSQL 由来コードは [PostgreSQL License](LICENSES/PostgreSQL.txt) および上流の著作権表示を維持します。詳細は [NOTICE](NOTICE) を参照してください。

