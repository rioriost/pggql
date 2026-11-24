# Phase 2: グラフ問い合わせのコストベース最適化

[English](phase_2_cbo_en.md) · [Phase 2 の対象と標準対応表](phase_2_features_ja.md#phase-2-の完了範囲)

**提案:** PostgreSQL に通常の SQL のアクセスパスと結合順を任せ、
pggql は統計で費用差を判断できる少数のグラフ実行方式だけを比較する。
既存の[固定端点の自動計画](phase_2ab_automatic_planning_ja.md#通常ビルドへの採用)は
その最初の実装であり、複数パターン全体を扱う CBO ではない。
[参照実行](phase_2b_paths_ja.md#固定長と量化の混在)は、固定長エッジ、有界量化エッジ、
固定長の部分パターンの反復の混在に対応した。グラフ固有の方式の自動選択や公開設定は追加していない。
一方、[固定長閉路の件数集計](engine_comparison_ja.md#固定長閉路の件数集計自動選択)と
[末端集約](engine_comparison_ja.md#ネイティブgql末端集約の自動選択)は、通常の
PostgreSQL統計から自動的に選ぶ。サーバーの結合設定も索引も追加・変更しない。
[Q4・Q5型の固定パターン集計](engine_comparison_ja.md#q4q5の固定パターンカウント自動選択)も、
この方針で星形の枝を集約し、鎖の両端で同一の末端候補を再利用する。

## 他エンジンの計画と実行

| エンジン | 計画時に決めること | 実行時の探索 |
| --- | --- | --- |
| **Neo4j 5.26.33** | [ノードラベル・エッジ型・端点ラベル付きの件数と索引選択率](https://neo4j.com/docs/operations-manual/5/performance/statistics-execution-plans/)を使い、索引による起点取得、展開、結合などの候補を比較する。[IDP](https://github.com/neo4j/neo4j/blob/5.26.33/community/cypher/cypher-planner/src/main/scala/org/neo4j/cypher/internal/compiler/planner/logical/idp/SingleComponentPlanner.scala)で計画を組み立て、[行数と演算子別の費用](https://github.com/neo4j/neo4j/blob/5.26.33/community/cypher/cypher-planner/src/main/scala/org/neo4j/cypher/internal/compiler/planner/logical/CardinalityCostModel.scala)で比較する。推定端点数とパターン形状で `ShortestPath`／`StatefulShortestPath(Into)` と `StatefulShortestPath(All)` を使い分ける。 | [`Into` 系は端点対ごとの両側 BFS、`All` は始点から複数終点への片側探索](https://neo4j.com/docs/cypher-manual/5/patterns/shortest-paths/#operators)。`ShortestPath` の[実装](https://github.com/neo4j/neo4j/blob/5.26.33/community/cypher/runtime-util/src/main/java/org/neo4j/internal/kernel/api/helpers/traversal/BiDirectionalBFSImpl.java#L189-L207)は小さいフロンティアを選ぶ。これは計画時の統計とは別の判断。 |
| **Apache AGE 1.8.0（PG18 版）** | [Cypher の変換器](https://github.com/apache/age/blob/e43dc1a12b78fba4acef9835b2b10379b8d243b4/src/backend/parser/cypher_clause.c#L5632)が固定 `MATCH` をラベル別のリレーションと端点結合に下ろし、走査・結合は PostgreSQL が計画する。比較で使った最短経路 API は集合を返す関数で、内部の BFS 層を PostgreSQL の結合候補としては提示しない。 | [最短経路関数](https://github.com/apache/age/blob/e43dc1a12b78fba4acef9835b2b10379b8d243b4/src/backend/utils/adt/age_vle.c#L2801-L2818)は隣接配列を使い、指定した始点から BFS。`ALL` は同長の先行エッジを保持し、[下限が最短長を超えると DFS に切り替える](https://github.com/apache/age/blob/e43dc1a12b78fba4acef9835b2b10379b8d243b4/src/backend/utils/adt/age_vle.c#L3297-L3310)。 |
| **DuckPGQ / Kùzu** | [DuckPGQ の論文](https://ir.cwi.nl/pub/33317/33317.pdf)は、固定パターンを SQL 結合に下ろし、経路探索は専用の関数にする分担を示す。[Kùzu の論文](https://www.cidrdb.org/cidr2023/papers/p48-jin.pdf)では、固定パターンの結合計画を、因数分解した中間タプル数をコストとする動的計画法で比較する。 | DuckPGQ は CSR 上で複数の探索をまとめる MS-BFS を実装する。固定端点1対の探索方向を選ぶ方式ではなく、多数の起点／終点に対する処理を共有する参考例。 |

Neo4j の方式から採るべき点は、**端点が1対であることと、1始点から多数の終点を探すことを区別する**こと。
統計が「1件」と推定しても、端点が一意である証拠にはしない。主キー等値や適用可能な
一意制約と束縛で証明するか、実際に得た端点集合で方式を選ぶ。多数対で片側 BFS を共有する場合も、
開始点やパターン状態の異なる経路を、根拠なく同じ訪問済み頂点にまとめない。

## PostgreSQL 18 の統計でできること

| 判断 | 標準統計で利用可能な情報 | 限界 |
| --- | --- | --- |
| 起点、固定結合、索引 | `reltuples`、一意制約、列の頻出値（MCV）・ヒストグラム・`n_distinct`。ノードの `labels` 配列や、型付きのプロパティ式の推定を PostgreSQL に任せられる。 | `ANALYZE` の結果は近似。推定行数と走査する行・ページ数は異なる。統計だけではパスの有無も一意性も確定しない。 |
| 既知の端点のファンアウト | 今の pggql は `source`／`target` の MCV、残りの平均と表の推定行数を使う。同一エッジ表の既知の `(source, label)`／`(target, label)` には、条件をその表の絞込みとして計画できれば複数列 MCV を利用できる。 | PostgreSQL 18 の[拡張統計は表間の結合選択率に使われない](https://www.postgresql.org/docs/18/sql-createstatistics.html)。`ndistinct` やヒストグラムから、任意のフロンティアの各頂点の次数は分からない。 |
| ラベル付きの複数ホップ | 単ホップで得た推定や実測を次の層の初期値にできる。 | 端点ノードのラベル・属性とエッジ型の相関、複数ホップの相関、行き先の重複・合流、RLS による可視性は、標準の列統計だけでは推定できない。 |

PostgreSQL 18.7／Apple Container で `native-v2` のエッジ1万件を用意した。
5,000件は `source = 1` で `label = 'HUB'`、残りは別の100始点からの `OTHER`、
終点は全件共通とした。
`ANALYZE` 後の `EXPLAIN ANALYZE` では、同じ走査で推定 **2,500 → 5,000行**
（実測5,000行）になった。追加したのは `CREATE STATISTICS ... (mcv) ON source, label` のみ。
これは同一表の絞込みで利用可能という確認であり、探索の高速化や結合精度の改善を示すものではない。
背景は[プランナー統計の仕様](https://www.postgresql.org/docs/18/planner-stats.html)を参照。

## pggql での段階的な実装案

1. **既存 SQL を基準にする。** 固定パターンの共有変数、選択器の範囲、述語の適用順を IR に保持し、
   索引付きの起点取得と固定部分の結合は PostgreSQL に任せる。混在・複数量化はまず正本を使う
   参照実行を作る。選択器がパス全体に掛かるとき、各量化区間を独立に最短化しない。
2. **量化の境界だけを比較する。** 両側から進められる連結パターンで、安い起点からの展開、
   両端束縛後の探索、適格な場合の1始点・複数終点の共有を候補にする。
   小さい問い合わせは今の経路を維持する。推定は起点件数、候補エッジ読取り、
   返る可視遷移、次の異なる頂点、保持する prefix／結果を区別する。
   読む遷移が同じ場合には、既存の索引参照と大きな層の集合結合も比較する。
   `EXPLAIN` で候補 SQL の推定を比較するのは検証時に限り、実行時は各層で全候補を
   再計画しない。計画費用・メモリ・spill を含め、各層の実測で呼出し内だけ補正する。
3. **残る推定誤差にだけ独自統計を使う。** まず標準統計と、正本を同じ権限で読む上限付きの観測を比較する。
   同じ偏りで誤った計画を繰り返す場合に限り、方向・エッジ型別の高次数上位や次数分布、
   次いで端点ラベルとエッジ型の組合せを、`ANALYZE` 相当の非同期更新で試す。
   毎エッジ更新でのカウンタ維持や PGM-index は、より単純な統計に対する利点が出るまで採用しない。

ACL とノード・エッジ RLS は現状どおり正本を同じ文 Snapshot で読む経路で適用する。
RLS が適用される呼出しの pggql 独自の判断では、グローバルな次数・ラベル相関・
他ロールで観測した件数を使わない。欠落・古い統計を理由に候補を捨てない。
選択後の `WHERE`、同長経路と並行エッジの多重集合、経路上の ID 順は変えない。
[`max_states`](phase_2d_shortest_ja.md#実行方式と資源制限)は選択方式ごとの作業上限であり、
費用推定で上限を緩めたり、超過を部分結果にしたりしない。

採用前には、同一データで正本の参照実行と経路の多重集合を照合し、定数・パラメーター、
対称／非対称ハブ、合流、少数／多数端点、統計なし／古い統計、RLS、並行更新を含める。
`EXPLAIN` の推定と実測件数だけでなく、計画時間、実行 p50/p95、エッジ・ノードの走査と
バッファ、spill、状態数と上限到達を測る。短い経路を回帰させる複雑さは採用しない。
Custom Scan による外側 SQL との統合、並列化、数億ノードでの検証はこの案の対象外。
