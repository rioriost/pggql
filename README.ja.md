<div align="center">

# pggql

### PostgreSQL で使える GQL プロパティグラフ

<p>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT%20%2F%20PostgreSQL-blue.svg" alt="License: MIT / PostgreSQL"></a>
  <a href="https://www.iso.org/standard/76120.html"><img src="https://img.shields.io/badge/ISO%2FIEC%2039075%3A2024-GQL-007ec6.svg" alt="ISO GQL"></a>
  <a href="https://www.postgresql.org/"><img src="https://img.shields.io/badge/PostgreSQL-18%20%7C%2019-336791.svg" alt="PostgreSQL 18 | 19"></a>
  <a href="https://hub.docker.com/r/rioriost/pggql"><img src="https://img.shields.io/badge/Docker%20Hub-rioriost%2Fpggql-2496ED?logo=docker&logoColor=white" alt="Docker Hub: rioriost/pggql"></a>
  <a href="formal/README.md"><img src="https://img.shields.io/badge/Models-Lean%204%20%7C%20Frama--C%20%7C%20CBMC%20%7C%20TLA%2B-2ea44f.svg" alt="Formal Verification"></a>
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

**pggql**（`CREATE EXTENSION pg_gql`）は PostgreSQL 内でプロパティグラフを扱う拡張です。ISO GQL（ISO/IEC 39075:2024）の一部を実装しています。

[構文検査の回帰テスト](test/sql/query_iso_flags.sql)では、2024年版の任意機能 ID 228 件について、代表例での検出と文字位置を確認します。[機能・試験対応表](docs/phase_2_features_ja.md#execution-scope)に、構文を認識できる範囲、実行できる範囲、適合性の未確認事項をまとめています。最低適合の対象、試験結果、残課題は [§24.2 の条項別点検](docs/iso_24_2_ja.md)を参照してください。 [必須規則の台帳](test/conformance/README.md)では、両版の試験で確認した経路と、規則全体の判定を分けて集計しています。

ノード、辺、隣接情報を PostgreSQL に保存し、リレーショナルテーブルと同じトランザクションで更新できます。

---

## ✨ pggql の特長

- **GQL の対応範囲**には開放グラフ（`ANY`）、閉鎖グラフ型、パターン照合が含まれます。
- **実行計画**には双方向 BFS、固定パターンの件数集計、有界パスの展開があります。[実測結果](#-パフォーマンスとベンチマーク)はクエリ別・接続数別に掲載しています。
- **ストレージ**にはテーブルアクセスメソッド `graph_node_am` と `graph_edge_am` を使用し、PostgreSQL の MVCC と WAL を利用します。
- **行レベルセキュリティ**にはノードと辺の PostgreSQL ポリシーを使用します。複合ラベルを含む星形集計は通常の SQL で全条件を評価します。
- **SQL との連携**により、型付きパラメーターを渡し、`gql.query` の結果を PostgreSQL のテーブルと結合できます。
- **検証**には、Lean モデルの一部の性質の証明、生成 SQL と実装の照合、隣接情報の符号化に対する CBMC の有界検査を使用します。[検証範囲](formal/README.md)を参照してください。

---

## ⚖️ Neo4j / Apache AGE との比較

| 比較項目 | **pggql** (`pg_gql`) | **Apache AGE** | **Neo4j Community** |
| :--- | :--- | :--- | :--- |
| **クエリ言語** | ISO GQL の一部 | openCypher の一部 | Cypher（一部 GQL 互換） |
| **デプロイ形態** | **PostgreSQL プロセス内ネイティブ拡張**（PG 18 / 19） | PostgreSQL プロセス内拡張 | 独立した JVM データベースサーバー |
| **グラフスキーマ方式** | **開放グラフ（スキーマレス）と閉鎖グラフ型（厳格な型DDL）の双方** | スキーマレス（ラベル単位） | スキーマレス（任意制約） |
| **ストレージエンジン** | **専用 Node/Edge Table AM** + 圧縮隣接チャンク (`chunk-v2`) + B-Tree | 標準 Heap テーブル + `agtype` | 独自ネイティブストア |
| **SQL との統合性** | **ネイティブ SQL 関数**、`PARALLEL SAFE`、プランナー `SUPPORT`、`CustomScan` | `cypher()` 集合返却関数 | 外部コネクタ / FDW が必要 |
| **トランザクション・分離レベル** | **PostgreSQL ACID、MVCC、SSI (`SERIALIZABLE`)、WAL、PITR 完全対応** | PostgreSQL ACID / MVCC | Read Committed 既定、独自 WAL |
| **行レベルセキュリティ (RLS)** | **ノード・エッジ単位の PostgreSQL RLS を全探索ホップで強制** | 内部テーブルへの手動設定 | Enterprise 版のみ（RBAC） |
| **ライセンス** | **MIT / PostgreSQL** | Apache-2.0 | GPLv3 (Community) / 商用 |

---

## 🚀 パフォーマンスとベンチマーク

2026年12月19日に、[pggql 1.0.1 リリース候補 `1540636`](https://github.com/rioriost/pggql/tree/15406369770f5a0d1911cb22d33aa88baf49571d)の PostgreSQL 18.7・19.0 向け Debian パッケージを使って測定しました。共有の Apple M4 Max 上で Linux ARM64 の各 VM に 2 vCPU と 2 GiB を割り当て、各条件を1系列ずつ実行しました。[測定データと再現手順](docs/benchmarks/2026-12-19/)にはパッケージのハッシュとドライバーの設定も収録しています。掲載値はこの ARM64 環境での実測値です。amd64 では別途、動作を検証しました。

### 読取りの応答時間

各セルは全入力をまとめた **中央値 / p95（ms）** で、小さいほど高速です。`n` は各構成の計測回数です。最短経路と合成パターンは幅16で、入力ごとに10回の予備実行後に30回計測しました。SNB、LSQB、分析は SF 0.1 で、入力ごとに2回の予備実行後に6回計測しました。標本が6件の行では p95 が最大値になります。

<!-- reads:start -->
| 系列 | ケース | n | pggql / PG 18.7 | pggql / PG 19.0 | AGE 1.8.0 / PG 18.7 | Neo4j 5.26.33 |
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

PostgreSQL は JIT と並列ワーカーを無効にし、psql で計測しました。Neo4j は Java と Bolt を使いました。結果の検証に合格した計測値だけを掲載しています。最短経路では件数と長さの最小値・最大値を確認しました。pggql の SNB `ic9` は GQL、SQL、メッセージの新着順索引を併用します。LSQB の `q1` は7ホップ、`q4` は中心に辺が4本あるパターンです。pggql の LSQB 件数集計では従来の暗黙グループ化を有効にしました。PG18・19 ともに LSQB と分析ではノードと辺のラベル列の統計対象を 2,000 に設定しました。共有ホスト上で各条件を1系列ずつ測定したため、PostgreSQL のバージョンだけによる差は判定できません。

### コミット済みトランザクション

各セルは **全コミットの TPS / 書込みトランザクションの p95（ms）** です。接続ごとに120回の予備実行後、1,200回計測しました。書込み先の部分グラフは接続ごとに分かれています。`mixed` の読取りは各接続の部分グラフを巡回します。TPS は読取り75%と書込み25%の合計です。書込みの時間はコミット完了までを含みます。ドライバーが出力するのは集計値で、個々の取引時間は復元できません。PostgreSQL は JDBC、分離レベルは Read Committed で、fsync、同期コミット、フルページ書込みを有効にしました。Neo4j は Bolt を使いました。

<!-- transactions:start -->
| 負荷 | 接続数 | pggql / PG 18.7 | pggql / PG 19.0 | AGE 1.8.0 / PG 18.7 | Neo4j 5.26.33 |
| --- | --- | ---: | ---: | ---: | ---: |
| write | 1 | 1499.83 / 0.737 | 1609.39 / 0.711 | 298.68 / 3.496 | 429.59 / 6.078 |
| write | 4 | 2134.58 / 2.538 | 3041.87 / 1.513 | 520.47 / 32.502 | 1160.20 / 8.430 |
| write | 8 | 1882.69 / 5.724 | 3156.62 / 3.179 | 515.11 / 44.914 | 1607.53 / 17.088 |
| mixed | 1 | 4130.89 / 0.948 | 4271.75 / 0.867 | 1109.13 / 3.667 | 676.36 / 6.815 |
| mixed | 4 | 6619.54 / 2.542 | 7196.51 / 1.946 | 1918.12 / 33.438 | 1645.61 / 28.326 |
| mixed | 8 | 6890.94 / 4.811 | 7745.07 / 3.955 | 1951.28 / 43.532 | 2157.48 / 36.273 |
<!-- transactions:end -->

前回と比較できるよう、予備実行前に小さな ID 台帳の統計を手動で更新しています。その後の書込みで台帳が増えると、外部キー検査の負荷が高くなる場合があります。[PG18・19 の追加検証](docs/benchmarks/2026-12-19/registry/)では、統計更新を PostgreSQL に任せた場合と、予備実行後に再度更新した場合を比較しました。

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

以下の .deb は 1.0.1 公開後の Debian 12 amd64 向けです。公開前の検証や別の環境では、下記のソースビルドを使います。Homebrew の安定版は 1.0.0 を参照しています。

- **Debian 12（GitHub Releases の `.deb` バイナリパッケージ）**
  ```bash
  # PostgreSQL 18 用（PostgreSQL 19 の場合は 18 を 19 に読み替えてください）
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

#### 既存のデータベースを 1.0.1 に更新する場合

1.0.1 のライブラリと SQL ファイルをインストールしたら、接続プールを含め、旧ライブラリを読み込んだクライアントを再接続してください。0.1.0 または 1.0.0（RC2 を含む）を導入済みのデータベースごとに次の SQL を実行します。

```sql
ALTER EXTENSION pg_gql UPDATE TO '1.0.1';
SELECT extversion, gql.version() FROM pg_extension WHERE extname = 'pg_gql';
```

両方の値が `1.0.1` になったことを確認してください。更新後に解析する式では `bigint` と `numeric` を正確に格納できます。**書込みを再開する前に**、浮動小数点版の関数を使い続けている保存式を調べてください。依存関係があると更新時にも警告が出ます。

```sql
SELECT pg_catalog.pg_describe_object(classid, objid, objsubid) AS dependent
FROM pg_catalog.pg_depend
WHERE refclassid = 'pg_catalog.pg_proc'::pg_catalog.regclass
  AND refobjid = 'gql.pack_property_scalar(pg_catalog.float8)'::pg_catalog.regprocedure
  AND deptype = 'n';
```

意図して浮動小数点を使う式はそのままにします。意図しない変換があれば、ビューなどを元の DDL から再作成してください。PostgreSQL が復元した定義には古い `double precision` への変換が残る場合があります。動的 SQL は別途点検し、過去の丸めが疑われる値は元データと照合してください。

`ALTER EXTENSION` では既存の整数・正確数のパック関数に設定した権限、コスト、関数ごとの設定を保持します。別のデータベースに `pg_dump` から復元する場合は、拡張に含まれる関数の個別設定とコメントを別途記録し、復元後に再適用してください。

GQL の `SELECT` は、`NEXT` の後も含め、既定で 1.0.0 の集約動作を維持します。例えば `SELECT COUNT(*) AS hits FROM g MATCH (n)` は全体の件数を1行で返し、入力が空なら 0 を返します。`GROUP BY ()` を付けても同じです。トランザクション内で `SET LOCAL pg_gql.legacy_select_grouping = off` を指定すると入力行ごとの集約になり、ノードが2件なら 1 が2行、0件なら結果は0行になります。[SELECT の集約設定](docs/phase_2a_query_ja.md)は RETURN の設定とは独立しています。入力行ごとのモードでは、別名の参照範囲と二段階の DISTINCT も検査します。

`gql.request` を含むトランザクションは PostgreSQL 側で制御します。削除、経路の分岐、グラフのコピーには[実行上の制限](docs/phase_2_features_ja.md#write-safety)があります。

**開発版での数値型の変更**　更新前に、閉鎖グラフの保存済み宣言とデータを[新しい精度の規則](docs/phase_2_features_ja.md)と照合してください。
`INT(p)` と `UINT(p)` は二進精度を指定します。p が77以上の場合、以前は格納できた値が新しい値域を超えることがあります。
`FLOAT(24)` は倍精度になります。`FLOAT(1)`、符号付き255ビットまたは符号なし256ビットを超える精度の指定は移行前に見直してください。
引数なしの `CHAR` は1文字に限定されます。131,072文字を超える長さ指定も移行前に確認してください。
既存の CHECK 制約には更新前の範囲が残ります。再検証では保存済み宣言に新しい規則を適用します。

宣言が保存された既存の閉鎖グラフでは、更新後の保守時間帯にテーブル所有者がグラフごとに `SELECT gql.revalidate_graph_type('my_graph');` を実行してください。保存済みの宣言からノードと辺の制約を再作成し、全行を検査します。排他ロックが必要です。違反があれば変更は取り消されるため、データを確認・修正して再実行してください。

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

`gql.request` はセッション設定、カタログ DDL、読取り、更新、インラインの `CALL { ... }` に対応します。名前付き手続きの呼出しは `0A000` を返します。次の例ではロールのホームグラフを使います。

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
| `gql.request(p_query [, p_parameters [, p_max_rows [, p_max_states]]])` | `VOLATILE` | 対応するセッション設定、カタログ操作、問合せ、更新を実行します。 |
| `gql.flag(p_statement)` | `STABLE` / `PARALLEL SAFE` | 構文から機能 ID と位置を返します。実行時には未対応の構文も含みます。 |
| `gql.flag(p_statement, p_working_graph)` | `STABLE` / `PARALLEL RESTRICTED` | 指定した初期グラフの型を参照し、固定 MATCH と OPTIONAL MATCH で型を解決できる比較、単純 CASE の比較オペランド、ソートキーを検査します。 |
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

グラフの更新と DDL は呼出し元の PostgreSQL トランザクションに従います。`BEGIN`、`COMMIT`、`ROLLBACK` は SQL またはドライバーから実行してください。セッション値はトランザクションをまたいで接続に残ります。接続プールに返す前に `SESSION CLOSE` で消去してください。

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

pggql はグラフデータに PostgreSQL の索引を使います。適した索引構成はクエリや更新頻度によって変わります。

- **64-bit `gql.graphid` と C レベル直接 B-Tree 走査 (`GqlBfsDirect`)**: `btint8cmp` / `btint8sortsupport` によるレジスタ比較に加え、固定端点の最短経路探索では SQL/SPI を介さず `nodes_pkey`・`outgoing`・`incoming` B-Tree を C から直接双方向走査します（`0.077〜0.186 ms`）。
- カバリングインデックスを使用すると、可視性マップの状態に応じてインデックスオンリースキャンを利用できます。
- 二次索引の追加には書込みコストが伴います。変更後は読取りとコミットの両方を測定してください。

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
    DirectBFS --> Storage["専用 Node / Edge Table AM (graph_node_am / graph_edge_am)"]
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
| `src/native/` | `graph_node_am` / `graph_edge_am` 専用 Table AM、カスタム TupleTableSlot、PostgreSQL 18 / 19 MVCC・WAL 統合 |
| `src/query/parse.c` | 対応する GQL 構文の字句解析・再帰下降パーサー・意味解析器 |
| `src/query/plan.c` | グラフコストベース最適化器、`GqlEndpointStatCache`、非再帰パス展開、SQL コード生成 |
| `src/query/execute.c` | クエリ実行、`execute_fixed_count`、並列 `GqlGraphScan` CustomScan、`DestTuplestore` ストリーミング |
| `src/query/shortest.c` | RLS 可視性キャッシュ対応の B-Tree 直接走査双方向 BFS（`GqlBfsDirect`） |
| `formal/` | **Lean 4** 形式仕様（`PggqlFormal.lean`）、**Frama-C** ACSL 契約、**CBMC** ハーネス、**TLA+** モデル |
| `test/` | SQL 回帰テスト 46 本（`test/sql/`）、分離レベルテスト 22 本（`test/specs/`）、リカバリ・レプリケーション・更新・セッションの TAP テスト 162 本（`test/t/`） |
| `tools/` | コンテナテストランナーおよび Apache AGE / Neo4j 比較ベンチマークスイート |

---

## 🧪 ビルド・テスト・形式検証の実行手順

### コンテナベースの開発・テスト（macOS Apple Silicon）

[Apple Container](https://github.com/apple/container) 1.7.1 以降を使用することで、Docker Desktop やホスト上の PostgreSQL インストールなしに全テストを実行できます。

```bash
# Apple Container ランタイムの起動
container system start --enable-kernel-install

# PostgreSQL 18 上での全テスト実行（回帰 46 本、分離 22 本、TAP 162 本）
make test

# PostgreSQL 19 上での全テスト実行
make test-pg19

# ツールチェーンベースイメージを保持して高速に反復テストを実行（約 38 秒）
make test-base-image TEST_BASE_IMAGE=pggql-test-base:pg18-bookworm
TEST_BASE_IMAGE=pggql-test-base:pg18-bookworm make test
```

### 形式検証・規格適合チェック

```bash
# Lean 4 による ISO GQL 形式仕様のビルドと全定理の証明検証（--wfail, sorry なし）
make test-formal

# Lean 4 形式モデルと実 PostgreSQL エンジンの差分検証
make test-formal-engine

# 隣接リストの可変長整数、プロパティマップ、正確数、レコード形式の ACSL 契約を検証
make test-frama-c

# 正規化・識別子は PG18 で Unicode 16.0、PG19 で 17.0 を使用
# Trixie では CLDR 46 と Unicode 16.0、ICU 78.3 では CLDR 48 と Unicode 17.0 を使用
make test-unicode UNICODE_DATA_DIR=/path/to/ucd
make test-uca UNICODE_DATA_DIR=/path/to/ucd16-with-cldr46
```

### Docker Hub 自動ビルド・テスト・プッシュ CI/CD パイプライン

GitHub Actions ワークフロー [`.github/workflows/docker-publish.yml`](.github/workflows/docker-publish.yml) により、PostgreSQL 18 / 19 組込み済み公式イメージ（`rioriost/pggql`）のビルド・テスト・Docker Hub プッシュが自動化されています。

1. **自動起動トリガー**:
   - リリースタグは配布物の検証後に公開します。`main` へのプッシュではイメージを検査します。定期・手動の再ビルドには公開済みの最新安定版のソースを使います。
   - **PostgreSQL 18 / 19 のバージョンアップ**: 日次スケジュール実行される `tools/resolve-pg-images.py` が Docker Hub 公式 `library/postgres` の最新 `18.x-bookworm` / `19.x-bookworm` タグおよびイメージ更新日時を監視し、新バージョンまたはセキュリティ再ビルドを自動検知。
2. **品質ゲート**: プッシュ前に必ず解決された PostgreSQL 18 / 19 の各バージョン上で **SQL 回帰テスト 46 本・分離レベルテスト 22 本・TAP テスト 162 本**、および本番ランタイムイメージの起動・GQL 実行スモークテスト（`tools/test-runtime-image.sh`）を完走させます。
3. **シークレット設定**: GitHub リポジトリの Actions Secrets に `DOCKERHUB_TOKEN`（Docker Hub アクセストークン）を設定することで、`linux/amd64` / `linux/arm64` マルチアーキテクチャイメージのプッシュと Docker Hub 概要ページの自動同期が有効になります（ユーザー名は既定で `rioriost`、Variables の `DOCKERHUB_USERNAME` で変更可能）。

### ベンチマークスイートの再現手順（`pggql` vs. Apache AGE vs. Neo4j）

掲載値を確認するには `python3 tools/report-benchmarks.py --check` を実行します。[今回の実行条件とコマンド](docs/benchmarks/2026-12-19/)を参照してください。以下は条件を変えて試すための例です。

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

