# pggql

[English](README.md)

ISO GQL（ISO/IEC 39075:2024）を目標とする、PostgreSQL ネイティブの
グラフエンジンプロジェクト。将来は SQL/PGQ と統合する。

**現在は `native-v2` ストレージ上の Phase 2 実験的読取り／書込みフロントエンド。未リリース。**
拡張は正の64ビット識別子 `gql.graphid`、グラフカタログ view、
グラフのライフサイクル／採番、ノード／エッジ更新、有界の有向探索を提供する。
専用 node／edge AM が、標準 PostgreSQL ページと heap 互換の MVCC ヘッダーを使い、
専用レコード本体を保存する。PostgreSQL 18.7 のトランザクション経路を適応し、
専用タプル slot とコア TOAST により、更新、索引、VACUUM、WAL、復旧を統合する。
有界の `chunk-v2` 圧縮隣接 Chunk、Mutable Delta、明示的なバッチ Compaction は
SQL の MVCC／SSI を維持する。ノード／エッジ RLS に対応し、
RLS 適用中および所有者以外の読取りは、非公開 Chunk でなく索引付きの正本 SQL を使う。
Chunk は大域的な ID の間隔でなく要素数で分割・局所統合し、
Compaction の1作業単位は最大2つの既存 Chunk と256版の Delta を統合する。
独立した SQL 参照モデルは引き続きテスト専用。
実ストレージの試験は並行処理、権限、再起動、論理／物理復元、standby、PITR を扱う。
独立した parser、解析済み IR、`gql.query(...)` により、
[実験的な MATCH／WHERE／RETURN サブセット](docs/phase_2a_query_ja.md)を、
パラメーター付き SQL と呼出し元の RLS／Snapshot で実行する。
名前付きパラメーターと型付き SQL 射影を利用できる。読取りでは束縛したノード・エッジを
[`gql.node_value`／`gql.edge_value`](docs/phase_2a_query_ja.md#単一のグラフ要素値)として返せる。
GQL フロントエンドは単一とする。[規格対応表と移行時の注意](docs/phase_2_features_ja.md)を参照。
クエリー意味論は ISO GQL を直接の根拠とする [Lean 参照仕様](formal/README.md)でモデル化し、
TLA+、CBMC、Frama-C で別の検証を補う。
[固定長 MATCH](docs/phase_2j_fixed_paths_ja.md) の非選択読取りでは `gql.request` の1パスに128個を
超えるエッジ項を連ねられる（直接 SQL では1パス64個まで）。
各ホップのラベル・向きを指定し、途中の変数を参照できる。
パスごとに `WALK`／`TRAIL`／`SIMPLE`／`ACYCLIC` も指定できる。
[複数パターンの MATCH](docs/phase_2k_connected_patterns_ja.md) では共有変数の有無にかかわらず、
作業グラフ上で非選択の固定長パターンを組み合わせられる。公開要求は直接 SQL の
パターン合計128個・記述上のエッジ項合計128個を超えて記述できる。
[保存方向を問わないエッジ項](docs/phase_2l_either_direction_ja.md)により、固定長の
読取りでは保存された有向エッジをどちら向きにも照合できる。
[WHERE の論理条件](docs/phase_2m_boolean_where_ja.md)により、読取り・書込みの
照合で `NOT`、`OR`、括弧、NULL 判定を利用できる。名前付き・匿名の要素に
インライン条件を指定でき、別の束縛も参照できる。
量化エッジの条件では、各ホップを先に束縛された単一要素と比較できる。
[量化パスによる端点照合](docs/phase_2b_paths_ja.md)では、
明示的な WALK／TRAIL／SIMPLE／ACYCLIC、保存方向を問わない探索、独立した探索状態数上限を利用できる。
無界の読取りには、エッジかノードの再訪制限、または
[条件を満たす単一エッジ項の最短 `WALK`](docs/phase_2d_shortest_ja.md#無界-walk)が必要。
[複数区間のパス](docs/phase_2b_paths_ja.md#固定長と量化の混在)では、固定長、量化エッジ、
固定長の部分パターンの反復を1本のパスに混在させられる。
量化しない括弧付き部分パスでは変数の束縛範囲を保ち、本体の `WHERE` は
経路選択前に候補を絞り込む。
反復本体全体の `WHERE` と要素のインライン `WHERE` では、同じ反復の束縛と外側で先に
束縛された単一要素を比較して、経路選択前に絞り込める。
[グループ変数](docs/phase_2b_paths_ja.md#グループ変数)は反復で束縛した要素の ID を反復順に返す。
パスごとの集約では `COUNT(group)` に加え、グループのプロパティに対する
`COUNT`、`SUM`、`AVG`、`MIN`、`MAX` を使え、必要に応じてスカラー型を明示する。
`SUM(COUNT(e))` のように、パスごとの集約結果を照合行全体の集約に渡せる。
[実験的な Chunk Expand](docs/phase_2n_chunk_expand_ja.md) は、適格な量化パスの読取りに
圧縮隣接データを使う非推奨の経路として残している。
`make bench-expand` で[両方の展開経路を比較測定](docs/phase_2o_expand_benchmark_ja.md)できる。
`make bench-rls` で[読取り時の RLS のコストを測定](docs/phase_2r_rls_benchmark_ja.md)できる。
[名前付きパス](docs/phase_2c_path_metadata_ja.md)は `PATH_LENGTH`、探索順の
`NODE_IDS`／`EDGE_IDS` 配列と、探索順を区別する等値比較に対応する。
パス値（`RETURN p`）、交互の要素列（`ELEMENTS(p)`）、
ノードのみ（`NODES(p)`）・エッジのみ（`EDGES(p)`）の列を型付きで返せる。
[パス検索接頭辞](docs/phase_2d_shortest_ja.md)では、全候補を保持する `ALL` と、
端点対ごとに選ぶ `ANY [k]`／`ALL SHORTEST`／`ANY SHORTEST`／`SHORTEST k`／
`SHORTEST k GROUPS` を使える。共通の selector やパスモードは `KEEP` でパターン列の後ろにも
指定できる。要素の再訪を許す固定長の照合では、パスごとに選択してからパターンを結合する。
句全体の `WHERE` は選択後に適用する。
適格な固定端点の量化 `ALL`／`ANY` は設定なしで幅優先探索を使う。
[`max_states` の上限](docs/phase_2d_shortest_ja.md#実行方式と資源制限)は
選ばれた実行方式に適用されるため、計画が変わると同じ値でも成否が変わり得る。
[結果のページング](docs/phase_2a_query_ja.md#結果のページング)では、`gql.query` の
`RETURN` 前後に `ORDER BY`、`OFFSET`／`SKIP`、`LIMIT` を指定できる。前者は経路選択と
`WHERE` の後の照合行、後者は[グループ化と集約](docs/phase_2a_query_ja.md#グループ化と集約)や
`DISTINCT` の後の結果を対象とする。`gql.execute` では書込み前のページングで照合した束縛を絞り、
`RETURN` 後のページングでは[グループ化した更新結果](docs/phase_2e_mutations_ja.md#更新結果のグループ化)
も含めて返却行だけを絞る。出力順の保証には外側の SQL の `ORDER BY` を使う。
[トランザクション対応の更新](docs/phase_2e_mutations_ja.md)では、別の VOLATILE
`gql.execute` で、固定長照合または有界量化パス1つに含まれる名前付きの
ノードまたはエッジの変数1つを SET／REMOVE／DELETE の対象にできる。どちらの照合でも、
読取りと同じ規則で `ANY [k]` や最短選択を指定できる。対象要素を最大1回ずつ更新し、
呼出し元の RLS と独立した更新件数／出力上限を適用する。SET は変更前の照合値を使った
プロパティの計算と、エッジの単一ラベルの置換に対応する。
[トランザクション対応のパターン INSERT](docs/phase_2f_insert_ja.md)では、最大4パスの
ノードと有向エッジを、`MATCH` の RLS 可視の束縛ごとに作成し、
照合したノード・エッジの値を使ってプロパティを計算できる。
5引数の API は単一束縛のまま、第6引数で上限付きの一括処理を利用できる。
`INSERT` でも固定長または有界量化の照合に同じ経路選択を指定できる。
量化 MATCH を使うすべての書込みで、第7引数に独立した探索状態数の上限を指定できる。
[明示的なプロパティ変換](docs/phase_2g_property_types_ja.md)では、JSONB 保存を変えず、
固定長・量化照合での厳密なスカラー型の返却、ノード単体の照合での数値比較、
SET／INSERT でコピーするプロパティの厳密な変換に対応する。
[ネイティブなノードラベル](docs/phase_2h_node_labels_ja.md)では、ラベル付き INSERT、
`MATCH` と `WHERE` のノード・エッジに対するラベル式とワイルドカード `%`、
ラベル判定の SQL `boolean` 射影、固定パターンでの `LABELS` 射影に対応する。
[ラベル別のプロパティ制約](docs/phase_2i_property_constraints_ja.md)では、
PostgreSQL の CHECK によって GQL と SQL の書込みに厳密な型と必須項目を適用する。
[グラフ型 DDL](docs/phase_2_graph_ddl_ja.md)では、開放グラフ（`ANY`）と、インライン型
（`PROPERTY GRAPH { ... }`）または再利用可能な名前付き型を持つ閉鎖グラフを作成できる。
閉鎖グラフは宣言したラベル、スカラープロパティ、
有向エッジの端点型を GQL と SQL の書込みに適用する。端点はノード型の局所別名または型名で
参照でき、有向エッジ型にも名前を付けられる。
完成した、または ISO 適合を表明する GQL エンジンではない。
グラフ値型、一般のパス式、より一般的な無界 `WALK`、重み付き探索、任意の MATCH に基づく書込み、
グラフ固有の CBO／Custom Scan、SQL/PGQ は未実装。
[トランザクショナルな保存基盤](docs/phase_1_storage_ja.md)を参照。
`native-v1` の開発 DB は再作成が必要。
監査対象の開発基準は PostgreSQL 18.7 に固定し、他の版には上流コードの更新と受け入れ試験を要求する。
ネイティブ行の変更は `wal_level = logical` を拒否する。
固定列の追加・削除・改名・型変更と、Table AM の変更には対応しない。
容量は数億ノード規模を設計条件とするが、その規模の実測は未実施。
性能数値は Neo4j／Apache AGE との比較測定後に決定する。
RLS はポリシー／端点検査と異なる読取り経路のコストを伴うテナント分離の仕組みであり、
開発中の形式互換性は不要とする。

## 開発

Apple Silicon、macOS 26 以降、
[Apple Container](https://github.com/apple/container) 1.7.1 以降を使用する。
Docker Desktop とホストへの PostgreSQL インストールは不要。

```sh
container system start --enable-kernel-install
make test
```

`make test` は PGXS で C 拡張をコンパイル・インストールし、非 root ユーザーで
SQL 回帰試験、isolation test、PostgreSQL TAP test を実行する。
使い捨てゲスト内で現行ソースをビルドし、終了時にゲストと一時イメージを削除する。
反復検証では[ツールチェーンイメージ](docs/development_ja.md#テストイメージの保持方針)を
再利用し、毎回のイメージ作成を省ける。

`make bench-snb` は [LDBC SNB Interactive v1 の読み取りサブセット](docs/engine_comparison_ja.md#ldbc-snb-interactive-v1-読み取りサブセット)
を pggql、Apache AGE、Neo4j で比較する。`SNB_SUITE=extended` で固定長の返信照合と
可変長パスを使うタグ集計を追加できる。
`SNB_SCALE=0.3` または `SNB_SCALE=1` でより大きな公開スナップショットを使える（既定は `0.1`）。

`make bench-lsqb` は[LSQB 部分グラフ照合クエリ](docs/engine_comparison_ja.md#labelled-subgraph-query-benchmark-lsqb)
を公開の期待件数と照合する。SF0.1ではQ4・Q5、`LSQB_SCALE=example` ではQ1・Q2・Q4・Q5を比較する。

`make bench-analytics MEMORY=4g` は同じ投影データで[BI型のグラフ集計](docs/engine_comparison_ja.md#bi型のグラフ集計)
を比較し、グループ別の件数と上位20件の順序を独立に検算する。

`make bench-transactions` は1・4・8接続で[グラフトランザクションのコミット性能](docs/engine_comparison_ja.md#グラフトランザクションの並行性能)
を比較する。

```sh
make psql
```

一時 DB 内で以下を実行できる。

```sql
CREATE EXTENSION pg_gql;
SELECT gql.version();
SELECT '9223372036854775807'::gql.graphid;
SELECT gql.create_graph('example');
SELECT gql.create_node('example') FROM generate_series(1, 2);
SELECT gql.create_edge('example', '1', '2', 'LINK');
SELECT * FROM gql.walk('example', '1', 3) ORDER BY depth, edge_ids;
SELECT gql.compact('example');
```

プロジェクト名は **pggql**、拡張／ライブラリ名は **pg_gql**、
固定 SQL スキーマは **gql** とし、設計書の提案 API と揃える。
拡張のインストールには PostgreSQL のスーパーユーザー権限が必要。

## ドキュメント

| 文書 | 英語 | 日本語 |
| --- | --- | --- |
| 設計ドラフト | [Design](docs/postgresql_iso_gql_engine_design_en.md) | [設計](docs/postgresql_iso_gql_engine_design_ja.md) |
| 設計レビュー | [Review](docs/design_review_en.md) | [レビュー](docs/design_review_ja.md) |
| Phase 1a: 識別子 | [Graph ID](docs/phase_1a_graphid_en.md) | [グラフID](docs/phase_1a_graphid_ja.md) |
| Phase 1b: SQL 参照モデル | [Reference model](docs/phase_1b_reference_en.md) | [参照モデル](docs/phase_1b_reference_ja.md) |
| Phase 1: トランザクショナルストレージ | [Storage and APIs](docs/phase_1_storage_en.md) | [ストレージ・API](docs/phase_1_storage_ja.md) |
| Phase 2: GQL・SQL/PGQ 対応 | [Scope and feature matrix](docs/phase_2_features_en.md) | [対象範囲・機能対応表](docs/phase_2_features_ja.md) |
| Phase 2: インラインのグラフ型 | [Graph DDL](docs/phase_2_graph_ddl_en.md) | [グラフ DDL](docs/phase_2_graph_ddl_ja.md) |
| Phase 2: 基本 CBO | [Cost-based planning](docs/phase_2_cbo_en.md) | [コストベース最適化](docs/phase_2_cbo_ja.md) |
| 開発・テスト | [Development](docs/development_en.md) | [開発・テスト](docs/development_ja.md) |

貢献時の方針は [CONTRIBUTING.md](CONTRIBUTING.md) を参照。

## ライセンス

独自コード・文書の基本ライセンスは [MIT License](LICENSE) とする。
PostgreSQL 由来の実装コードは PostgreSQL License と元の通知を維持する。
`src/native/pg/` に適応した PostgreSQL 18.7 の実装を同梱し、PostgreSQL License を維持する。
独自の統合コードは MIT。
適用範囲と帰属は [NOTICE](NOTICE) と
[上流ライセンス](LICENSES/PostgreSQL.txt)を参照。
