# pggql パフォーマンス＆インデックスチューニングガイド

[English](tuning_guide_en.md) | **日本語**

`pggql` は **カスタム Index Access Method（Index AM）を一切必要とせず、PostgreSQL ネイティブのインデックス（`nbtree`・`gin`）と専用の Table Access Method（`graph_node_am`・`graph_edge_am`）の組み合わせだけで、Neo4j や Apache AGE と同等以上のグラフ探索・更新性能を発揮する**ように設計されています。

本ガイドでは、そのアーキテクチャ上の根拠を説明した上で、データベース管理者（DBA）・運用者がワークロード特性（OLTP 更新重視／マルチホップ探索重視／大規模分析重視）に合わせて `pggql` を最適化するための実践的なチューニング手法をまとめます。

---

## 目次

1. [なぜ PostgreSQL ネイティブのインデックスだけで十分なのか？](#1-なぜ-postgresql-ネイティブのインデックスだけで十分なのか)
2. [グラフ作成時に自動生成される標準スキーマとインデックス](#2-グラフ作成時に自動生成される標準スキーマとインデックス)
3. [ワークロード別：追加インデックスの設計レシピ](#3-ワークロード別追加インデックスの設計レシピ)
4. [統計情報（ANALYZE）・VACUUM・隣接チャンクのコンパクション](#4-統計情報analyzevacuum隣接チャンクのコンパクション)
5. [`pg_gql` 実行パラメータ（GUC）とクエリガードレール](#5-pg_gql-実行パラメータgucとクエリガードレール)
6. [PostgreSQL サーバーパラメータの推奨設定](#6-postgresql-サーバーパラメータの推奨設定)
7. [実行計画の診断（`EXPLAIN (ANALYZE, BUFFERS)` と `auto_explain`）](#7-実行計画の診断explain-analyze-buffers-と-auto_explain)

---

## 1. なぜ PostgreSQL ネイティブのインデックスだけで十分なのか？

グラフデータベースの中には、独自のインデックス構造やインメモリ隣接キャッシュを実装するものがあります。しかし PostgreSQL 拡張として動作する `pggql` では、**独自の Index AM を新設しないことが性能・信頼性・運用性のすべてにおいて最適解**となります。その技術的根拠は以下の 4 点にあります。

### 1.1 64-bit `gql.graphid` と C レベル直接 B-Tree 走査（`GqlBfsDirect`）

- `pggql` の頂点・エッジ識別子（`gql.graphid`）は固定長 64-bit 整数であり、PostgreSQL ネイティブ B-Tree（`nbtree`）の `btint8cmp` および `sortsupport`（`btint8sortsupport`）をそのまま利用します。文字列照合や可変長（varlena）デコードのオーバーヘッドなしに、CPU レジスタ比較だけで高速に探索されます。
- さらに固定端点の最短経路探索や有界ホップ探索では、C 実装の `CustomScan` オペレータ（`GqlBfsDirect`）が SQL/SPI を介さず、PostgreSQL の `nodes_pkey`・`outgoing`・`incoming` B-Tree インデックスを **C レベルで直接双方向走査**します。
- この結果、LDBC SNB (`is3`, `ic13`) や有界最短経路探索において **0.077〜0.186 ms** のレイテンシを達成し、Neo4j 5.26（0.594〜4.654 ms）およびバックエンド内キャッシュ再構築を伴う Apache AGE 1.8.0 を大きく上回ります。

### 1.2 インデックスオンリースキャン（`INCLUDE` カバリング列）によるヒープ参照ゼロの多段展開

- PostgreSQL の `nbtree` は `INCLUDE` 句による非キー属性のリーフページ保持と、Visibility Map（VM）を用いた **Index-Only Scan** をネイティブで備えています。
- `pggql` の標準エッジインデックス `outgoing (source, id) INCLUDE (target)` および `incoming (target, id) INCLUDE (source)` は、隣接頂点 ID（`target` / `source`）を B-Tree のリーフページ内に保持するため、**エッジテーブル本体（ヒープ）を一切読み込まずにインデックスページだけで多段ホップ展開が完結**します。

### 1.3 専用 Table AM（`graph_node_am` / `graph_edge_am`）による部分タプルデコードと 1 パスラベル判定

- エッジや頂点のプロパティ・ラベルへアクセスする必要がある場合でも、`pggql` は独自の Table AM（`graph_node_am`・`graph_edge_am`）によって以下を実行します。
  - **部分タプルデコード（Partial Tuple Decoding）**: クエリが必要とする属性列のみをデコードし、不要な `jsonb` プロパティ列の展開を完全にスキップします。
  - **1 バイトヘッダ varlena のインラインエッジラベル判定**: エッジ走査時に、端点やプロパティをデコードする前に 1 バイト長ヘッダのエッジラベルを 1 パスで照合します。
- これにより、追加のカスタムインデックスを一切作成しなくても、LSQB（`q1`〜`q5`）や LDBC SNB BI（`bi2`, `bi3`, `bi11`, `bi19`）の大規模集計で **Neo4j 比で最大 10 倍、Apache AGE 比で最大 225 倍**の性能を標準インデックスのみで達成しています。

### 1.4 カスタム Index AM を実装しない理由（書き込み増幅と運用リスクの回避）

仮に独自のグラフ専用 Index AM を実装した場合、以下のデメリットが発生します。

1. **OLTP 書き込み性能の劣化（Write Amplification）**:
   独自の二次インデックス構造を維持すると、エッジ挿入・削除時の WAL 生成量とページロック競合が増大します。`pggql` は最小限のネイティブ B-Tree 構成を採ることで、並行グラフトランザクションベンチマークにおいて **1,290〜2,065 書き込み TPS（4〜8 CPU 環境では最大 5,800+ TPS）・混合 5,777 TPS** を記録し、Neo4j（書き込み 444〜1,556 TPS）や Apache AGE（書き込み 292〜515 TPS）を圧倒しています。
2. **PostgreSQL コアエコシステムとの完全な互換性**:
   ネイティブの `nbtree` と `gin` を使うため、PostgreSQL 標準のクラッシュリカバリ（WAL）・ストリーミングレプリケーション・物理バックアップ・`CREATE INDEX CONCURRENTLY`・`VACUUM`・`amcheck`・パラレルスキャン・コストベースプランナのすべてがそのまま機能します。

---

## 2. グラフ作成時に自動生成される標準スキーマとインデックス

`CREATE PROPERTY GRAPH <graph>` または `SELECT gql.create_graph('<graph>')` を実行すると、スキーマ `<graph>` 内に以下のテーブルとネイティブインデックスが自動的に作成されます。

| テーブル | Access Method | 自動作成されるインデックス | 役割 |
| --- | --- | --- | --- |
| `<graph>.nodes` | `graph_node_am` | `nodes_pkey PRIMARY KEY (id)` | 頂点 ID（`gql.graphid`）による O(log N) 一意検索および `GqlBfsDirect` の頂点検証 |
| `<graph>.edges` | `graph_edge_am` | `edges_pkey PRIMARY KEY (id)`<br>`outgoing (source, id) INCLUDE (target)`<br>`incoming (target, id) INCLUDE (source)` | エッジ ID 検索、および出方向・入方向の **Index-Only Scan** / `GqlBfsDirect` 双方向探索 |
| `<graph>._ids` | `heap` | `_ids_pkey PRIMARY KEY (id)`<br>`_ids_id_kind_key UNIQUE (id, kind)` | グラフ内の一意 ID 台帳（`autovacuum_analyze_threshold = 1000` 設定済み） |
| `<graph>._adj_base` | `heap` | `_adj_base_pkey PRIMARY KEY (node_id, incoming, upper_id)` | コンパクション済み `chunk-v2` 隣接リストチャンク |
| `<graph>._adj_delta` | `heap` | `_adj_delta_pkey PRIMARY KEY (node_id, incoming, edge_id)` | エッジ追加・削除時の差分隣接ログ |

> **ポイント**: 単一ラベルまたはラベル無指定のグラフ探索、固定端点最短経路、および更新の多い OLTP ワークロードでは、**この標準インデックス構成のまま追加設定なしで最適に動作します**。

---

## 3. ワークロード別：追加インデックスの設計レシピ

運用のグラフ規模（数百万〜数億エッジ）やクエリ特性に応じて、PostgreSQL 標準の `CREATE INDEX [CONCURRENTLY]` でインデックスを追加できます。本体稼働中の本番環境では `CONCURRENTLY` の付与を推奨します。

### 3.1 レシピ 1：多様なエッジラベルを持つ大規模グラフでのラベル指定多段探索（カバリングインデックス）

**対象ワークロード**: 1 つの頂点に複数種類のラベルのエッジが多数接続されており（高次数）、クエリ内で常に `-[:KNOWS]->` や `-[:HAS_TAG]->` のようにエッジラベルを指定して 2〜4 ホップ以上の探索を行う場合（例：LDBC SNB Interactive `ic6`, `ic9`, `ic13`）。

標準の `outgoing (source, id) INCLUDE (target)` はラベル列を含まないため、異種ラベルが混在する高次数頂点ではエッジテーブルへの参照が発生する場合があります。以下の **ラベル付きカバリングインデックス**を追加すると、ラベル絞り込みを含めて完全に Index-Only Scan 化されます。

```sql
-- 出方向（source -> target）のラベル付きカバリングインデックス
CREATE INDEX CONCURRENTLY edge_path_by_source_label
    ON my_graph.edges (source, label) INCLUDE (target, id);

-- 入方向（target <- source）のラベル付きカバリングインデックス
CREATE INDEX CONCURRENTLY edge_path_by_target_label
    ON my_graph.edges (target, label) INCLUDE (source, id);
```

- **実測効果（LDBC SNB SF1: 308 万頂点・600 万エッジ）**:
  - `ic6` の p95 レイテンシが **54% 短縮**（36.5 ms → 16.9 ms）
  - `ic13`（固定端点最短経路）の p95 レイテンシが **89% 短縮**（43.2 ms → 4.6 ms）
- **書き込みトレードオフ**:
  - エッジ更新時の WAL 生成量が 1 コミットあたり約 **8.5%〜21.5%** 増加し、SF1 での追加インデックス容量は約 **661〜677 MiB** となります。読み取り比率の高い環境で特に有効です。

#### 書き込み負荷を抑える「部分カバリングインデックス（Partial Covering Index）」

特定のホットなエッジラベル（例：`KNOWS` と `HAS_TAG`）だけを高速化し、他ラベルの書き込みコストとインデックス容量を抑えたい場合は、PostgreSQL の `WHERE` 付き部分インデックスが有効です。

```sql
CREATE INDEX CONCURRENTLY idx_edges_knows_source
    ON my_graph.edges (source) INCLUDE (target, id)
    WHERE label = 'KNOWS';

CREATE INDEX CONCURRENTLY idx_edges_knows_target
    ON my_graph.edges (target) INCLUDE (source, id)
    WHERE label = 'KNOWS';
```

- **実測効果（LDBC SNB SF1 混合負荷）**:
  - 全エッジ対象のカバリングインデックス（677 MiB）に対して、容量を **82 MiB（約 1/8）**、追加 WAL を **+11%** に抑えながら、`ic6` の実処理 p95 を **46% 短縮**できます。

---

### 3.2 レシピ 2：特定のエッジラベル全体を起点とする分析・集計クエリ（ラベル先頭インデックス）

**対象ワークロード**: 始点 ID が固定されておらず、特定のエッジラベル全体を対象にパターン件数集計や結合を行う分析ワークロード（例：LSQB `q1`〜`q5`、BI バッチ集計）。

```sql
CREATE INDEX CONCURRENTLY edge_by_label_source
    ON my_graph.edges (label, source) INCLUDE (target, id);

CREATE INDEX CONCURRENTLY edge_by_label_target
    ON my_graph.edges (label, target) INCLUDE (source, id);
```

- `pg_gql.enable_fixed_leaf_count` や `pg_gql.enable_fixed_cycle_count` によるスター型・閉路カウント集約と組み合わさり、特定のエッジラベル区間だけを連続した Index-Only Scan で高速に走査できます。

---

### 3.3 レシピ 3：頂点ラベル（`labels`）での絞り込み高速化（GIN インデックス）

**対象ワークロード**: 多数の頂点ラベルが存在し、`MATCH (n:Person&Employee)` のように頂点ラベル条件から探索を開始するクエリが多い場合。

`<graph>.nodes` の `labels` 列は `text[]` 型であるため、GIN インデックスを作成できます。

```sql
CREATE INDEX CONCURRENTLY nodes_labels_gin_idx
    ON my_graph.nodes USING gin (labels);
```

---

### 3.4 レシピ 4：頂点・エッジのプロパティ検索（式インデックス／JSONB GIN インデックス）

**対象ワークロード**: `WHERE n.email = 'alice@example.com'` や `WHERE n.created >= 1700000000` のように、プロパティ条件で探索の起点頂点を絞り込むクエリ（これが最も一般的な OLTP クエリの入り口になります）。

#### (A) 特定プロパティの完全一致・範囲検索・ソート（B-Tree 式インデックス）

よく検索されるプロパティキーには、式インデックス（部分インデックス併用可）を作成します。

```sql
-- 文字列プロパティ（例: email）の検索用
CREATE INDEX CONCURRENTLY nodes_email_idx
    ON my_graph.nodes ((properties->>'email'))
    WHERE properties ? 'email';

-- 数値・タイムスタンププロパティ（例: created）の降順ソート＋範囲検索用
CREATE INDEX CONCURRENTLY nodes_created_idx
    ON my_graph.nodes (((properties->>'created')::bigint) DESC)
    WHERE properties ? 'created';
```

> **重要**: GQL クエリ内のプロパティ比較（例：`WHERE n.email = 'alice@example.com'`）や数値キャストに合わせることで、PostgreSQL プランナが自動的にこの B-Tree インデックスを選択し、起点頂点を数マイクロ秒で特定します。

#### (B) 任意の JSONB プロパティ包含検索（GIN インデックス）

検索対象のプロパティキーが動的に変わる場合は、`jsonb_path_ops` GIN インデックスを作成します。

```sql
CREATE INDEX CONCURRENTLY nodes_properties_gin_idx
    ON my_graph.nodes USING gin (properties jsonb_path_ops);
```

---

## 4. 統計情報（ANALYZE）・VACUUM・隣接チャンクのコンパクション

PostgreSQL のコストベースオプティマイザと Index-Only Scan の性能を引き出すため、以下の 3 つの運用メンテナンスを押さえてください。

### 4.1 バルクロード直後の `VACUUM (ANALYZE)`（必須）

グラフ作成直後（0 行〜数十行）に一度統計が取られた状態で大量の頂点・エッジを投入すると、統計情報が更新されるまでの間、プランナが小規模テーブル向けの順次走査（Seq Scan）や不適切な結合順序を選択することがあります。また、Visibility Map（VM）がセットされていないページでは Index-Only Scan 時にヒープ確認（Heap Fetch）が発生します。

大量データのロード完了後は、必ず以下を実行してください。

```sql
VACUUM (ANALYZE)
    my_graph.nodes,
    my_graph.edges,
    my_graph._ids,
    my_graph._adj_base,
    my_graph._adj_delta;
```

- **実測インパクト**: 並行書き込みベンチマークにおいて、初期状態から急成長した `_ids` 台帳に `ANALYZE` を適用するだけで、外部キー検査の実行計画が Seq Scan（341 バッファヒット / 1.379 ms）から Index Scan（4 バッファヒット / 0.002 ms）へ切り替わり、4 CPU 環境の書き込みスループットが **2,137 TPS → 5,856 TPS（約 2.7 倍）** に向上します（なお、`pggql` の新規グラフでは小規模時の早期誤学習を防ぐため `_ids` に `autovacuum_analyze_threshold = 1000` が標準設定されています）。

### 4.2 隣接リスト差分のコンパクション（`gql.compact`）

`pggql` はエッジの追加・削除時に `<graph>._adj_delta` テーブルへ差分を記録します。通常の B-Tree 経路探索では `edges` テーブルのインデックスを直接使うため即座に遅延することはありませんが、更新を繰り返すと `_adj_delta` が肥大化します。また、`pg_gql.enable_chunk_expand = on` を利用する場合は `_adj_base` への統合が必要です。

定期メンテナンス（cron や `pg_cron` 等）で `gql.compact()` を実行し、その後に `VACUUM` を行ってください。

```sql
-- 1 回の呼び出しで最大 1,024 チャンク分を _adj_delta から _adj_base へ統合
-- 戻り値（処理されたチャンク数）が 0 になるまで段階的に実行可能
SELECT gql.compact('my_graph', 1024);

-- 統合済みの差分タプル領域を回収
VACUUM (ANALYZE) my_graph._adj_base, my_graph._adj_delta;
```

- `gql.compact(p_graph, p_max_chunks)` の第 2 引数（デフォルト `128`、範囲 `1`〜`65536`）で 1 トランザクションあたりの処理量を制限できるため、本番トラフィックをブロックせずにオンラインで少しずつコンパクションを進められます。

---

## 5. `pg_gql` 実行パラメータ（GUC）とクエリガードレール

### 5.1 プランナ・エグゼキュータ GUC 一覧

通常はすべて既定値（`on`）のままで最適なプランが自動選択されます。診断や特定ワークロードの検証時にセッション単位（`SET`）または `postgresql.conf` で調整できます。

| GUC パラメータ | 既定値 | 説明 |
| --- | --- | --- |
| `pg_gql.enable_custom_scan` | `on` | `GqlBfsDirect` などの C ネイティブ `CustomScan` 演算子を有効化します。常時 `on` を推奨します。 |
| `pg_gql.enable_shortest_bfs` | `on` | 固定端点の最短経路・到達可能性クエリで双方向幅優先探索（BFS）を自動選択します。 |
| `pg_gql.enable_shortest_layer_expand` | `on` | 再帰経路列挙時にフロンティア層ごとの重複除去・近傍読み取り共有を有効化します。 |
| `pg_gql.enable_fixed_leaf_count` | `on` | 固定長パターンの `COUNT(*)` で末端葉の扇出を集約プッシュダウンします（LSQB 等で大幅高速化）。 |
| `pg_gql.enable_fixed_cycle_count` | `on` | 固定長閉路（三角形・四角形など）の `COUNT(*)` で閉路集約プッシュダウンを有効化します。 |
| `pg_gql.enable_chunk_expand` | `off` | `gql.compact()` 済みの `_adj_base` チャンクを用いた展開を有効化します（読み取り専用の静的グラフ向けオプション）。 |
| `pg_gql.home_graph` | `NULL` | セッションの既定グラフ名（`p_graph => NULL` または `SESSION SET GRAPH` と連動）。 |

### 5.2 `gql.query()` / `gql.execute()` の実行ガードレール引数

暴走クエリによるメモリ枯渇を防ぐため、`gql.query()` および `gql.execute()` は呼び出し時にリソース上限を指定できます（タイムアウトは PostgreSQL 標準の `statement_timeout` で制御します）。

```sql
SET LOCAL statement_timeout = '5s';

SELECT * FROM gql.query(
    p_graph      => 'my_graph',
    p_query      => 'MATCH p = ANY SHORTEST (a)-[:KNOWS]->{1,16}(b) WHERE GRAPH_ID(a) = 1 AND GRAPH_ID(b) = 999 RETURN PATH_LENGTH(p) AS hops',
    p_parameters => '{}'::jsonb,
    p_max_rows   => 10000,   -- 返却行数の上限（既定: 100000）
    p_max_states => 100000   -- 量化パス探索状態の最大展開数（既定: 100000）
) AS t(hops integer);
```

- 大規模グラフの BI クエリや深い探索を行う場合は、`p_max_rows`・`p_max_states` および `statement_timeout` をワークロードに合わせて引き上げてください。

---

## 6. PostgreSQL サーバーパラメータの推奨設定

`pggql` は PostgreSQL の共有バッファ・ハッシュ表・パラレルクエリ機構をそのまま活用します。`postgresql.conf` で以下のパラメータをチューニングすると効果的です。

| パラメータ | 推奨目安 | グラフ探索における効果 |
| --- | --- | --- |
| `shared_buffers` | 搭載 RAM の **25%〜40%** | `nodes`・`edges` および `outgoing` / `incoming` B-Tree インデックスをメモリ上に保持し、`GqlBfsDirect` や Index-Only Scan のディスク I/O を排除します。 |
| `work_mem` | **16MB〜64MB**（分析クエリ時はセッション単位で `128MB〜256MB`） | 多段ホップ展開時の Hash Join、再帰 CTE の作業テーブル、および `COUNT(DISTINCT ...)` 集約の一時ファイルスピル（Temp I/O）を防ぎます。 |
| `effective_cache_size` | 搭載 RAM の **50%〜75%** | OS ページキャッシュを含めた利用可能メモリ量をプランナに伝え、Index-Only Scan の選択率を高めます。 |
| `random_page_cost` | SSD / NVMe 環境では **`1.1`** | 既定値（`4.0`）は HDD 前提のため、SSD 環境で `1.1` に下げることで、グラフ探索時に適切な B-Tree インデックススキャンが選ばれやすくなります。 |
| `max_parallel_workers_per_gather` | **2〜4**（大規模集計時） | LSQB や BI クエリのような全グラフ走査・大規模パターン集計でパラレルワーカーによる並列実行を有効化します。短時間の OLTP 探索が中心の場合は `0`〜`2` で十分です。 |

---

## 7. 実行計画の診断（`EXPLAIN (ANALYZE, BUFFERS)` と `auto_explain`）

クエリが期待どおりインデックスや `CustomScan` を使用しているか確認するには、以下の診断方法を使用します。

### 7.1 外側 SQL プラン・`GqlGraphScan` CustomScan の確認

```sql
-- 1. gql.query() の外側プランとプランナ行数推定（SUPPORT 関数）の確認
EXPLAIN (ANALYZE, BUFFERS)
SELECT * FROM gql.query(
    'my_graph',
    'MATCH p = ANY SHORTEST (a {id: 1})-[:KNOWS]->{1,6}(b {id: 42}) RETURN PATH_LENGTH(p) AS hops'
) AS t(hops integer);

-- 2. グラフテーブル走査における並列対応 GqlGraphScan CustomScan の確認
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(properties) FROM my_graph.edges;
```

### 7.2 `auto_explain` による内部生成 SQL と B-Tree バッファヒットの計測

`gql.query()` 内部で SPI 実行される展開 SQL の物理プラン（`Index Only Scan` や `Heap Fetches`）を詳細に確認する場合は、PostgreSQL 標準の `auto_explain` を有効化します。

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

**チェックポイント**:
- 固定端点の最短経路や単一パス集計（`enable_shortest_bfs = on` / `enable_fixed_leaf_count = on`）では、内部 SPI クエリを発行せずに C レベルの直接 B-Tree 走査（`GqlBfsDirect` / `execute_fixed_count`）が高速に完了します。
- 多段パターン照合の内部 SQL で `Index Only Scan using outgoing on edges`（または追加したカバリングインデックス）が表示され、`Heap Fetches: 0`（またはごく少数）になっていれば、インデックスのみで展開されています。`Heap Fetches` が多い場合は `VACUUM (ANALYZE) my_graph.edges;` を実行して Visibility Map を更新してください。

---

## 関連ドキュメント

- [グラフエンジン性能比較（pggql vs. Neo4j vs. Apache AGE）](engine_comparison_ja.md)
- [システムアーキテクチャ・設計仕様書](postgresql_iso_gql_engine_design_ja.md)
- [専用 Table AM・MVCC・Compaction・RLS](phase_1_storage_ja.md)
- [コストベース最適化器・自動実行計画](phase_2_cbo_ja.md)
