# Phase 2: GQL の機能・試験と SQL/PGQ 対応表

[English](phase_2_features_en.md)

PostgreSQL 18.7 上で動く pggql の実験的フロントエンドの対応範囲を示す。
実装済みの機能・試験と、ISO GQL／SQL/PGQ の対応・未対応を分けて記録する。
いずれも標準適合性の表明ではない。
`make test` で SQL 回帰試験、分離試験、TAP を Apple Container 上で実行できる。

## 現在の実装

| 項目 | 実装・試験済み | 制限・未対応 | 受け入れ試験 |
| --- | --- | --- | --- |
| SQL API と結果 | 呼出し元の権限で実行する `gql.query` とトランザクション対応の `gql.execute`。名前付き JSONB パラメーター、型を明示する最大64列、`AS`、多重集合、`DISTINCT`、[読取りのグループ化と集約](phase_2a_query_ja.md#グループ化と集約)、[更新結果のグループ化](phase_2e_mutations_ja.md#更新結果のグループ化)、[読取り](phase_2a_query_ja.md#結果のページング)・[書込み](phase_2e_mutations_ja.md#ページング)で独立した入力と結果のページング | `DISTINCT` または書込みで射影しない式による末尾の並べ替え、縦方向の集約同士の入れ子、一般の句の連鎖、SQL/PGQ は未対応。SQL の出力順の保証には外側の `ORDER BY` が必要 | [`query`](../test/sql/query.sql)、[`query_shortest`](../test/sql/query_shortest.sql)、[`query_segmented_paths`](../test/sql/query_segmented_paths.sql)、[`query_mutations`](../test/sql/query_mutations.sql) |
| 固定長の読取り | 最大4パターン、全体で8エッジ項。共有変数は同じ要素で結合し、独立したパターンは直積を取る。有向／保存方向を問わないエッジ項、並行エッジ、自己ループ、パス単位の `WALK`／`TRAIL`／`SIMPLE`／`ACYCLIC`、照合全体の `DIFFERENT EDGES`／`REPEATABLE ELEMENTS` | 無向エッジの保存は未対応。保存方向を問わない読取りも有向エッジを照合する | [`query_fixed_paths`](../test/sql/query_fixed_paths.sql)、[`storage_query_fixed_paths_visibility`](../test/specs/storage_query_fixed_paths_visibility.spec.in) |
| ラベル・条件 | ノード・エッジに論理演算、括弧、`%` を使える[ラベル式](phase_2h_node_labels_ja.md)。WHERE 節とインライン `WHERE`、および `RETURN` の論理値射影で `IS [NOT] LABELED` と短縮形 `:` を使用可能。読取りと有界の書込みで、ホップや反復の条件は展開中に外側で先に束縛された変数を参照でき、完成した候補の後続の束縛も参照できる | ラベル条件は単一要素のみ。WHERE 節、インライン条件、反復本体の条件全体で32テスト、各分岐で入れ子32段まで。段階実行の更新・削除では、対象の可変条件を独立して再確認できる必要がある | [`query_labels`](../test/sql/query_labels.sql)、[`query`](../test/sql/query.sql)、[`query_shortest`](../test/sql/query_shortest.sql)、[`query_segmented_paths`](../test/sql/query_segmented_paths.sql)、[`storage_query_mutations`](../test/specs/storage_query_mutations.spec.in) |
| 量化パス | 固定長、量化エッジ、[入れ子の部分パターン反復](phase_2b_paths_ja.md#部分パターンの有界反復)を混在でき、記述上8エッジ項まで。読取りと段階的な書込みは最大4パスを組み合わせられる。`WALK`／`TRAIL`／`SIMPLE`／`ACYCLIC` で、保存方向を問わない項ではホップごとに方向を選ぶ。無界入力には再訪制限、または選択枠が有限の適格な `WALK` が必要 | 有界の項はパスごとに64ホップまで。各反復は1ホップ以上を消費する必要がある。無界 `WALK` の一般の履歴依存インライン条件は未対応。状態数はバイト数や時間の上限ではない | [`query_paths`](../test/sql/query_paths.sql)、[`query_segmented_paths`](../test/sql/query_segmented_paths.sql)、[`storage_query_paths_visibility`](../test/specs/storage_query_paths_visibility.spec.in) |
| グループ変数 | エッジやパスの量化から得た[順序付きの束縛](phase_2b_paths_ja.md#グループ変数)。読取りと段階的な書込みで型付き要素配列や可変長の入れ子リストを返す。複合式では同じ反復本体で1回につき1要素を束縛するグループ同士を組み合わせ、`MATCH` の単一要素の値を全メンバーで再利用できる。WHERE 節では変換したリスト全体の比較や、最内リストを個別に集約する横方向集約を使える | 独立したグループの暗黙の対応付け、インライン条件での変換済みリストや集約は未対応 | [`query_paths`](../test/sql/query_paths.sql)、[`query_segmented_paths`](../test/sql/query_segmented_paths.sql)、[`query_pattern_insert`](../test/sql/query_pattern_insert.sql)、[`query_mutations`](../test/sql/query_mutations.sql) |
| 名前付きパス・経路選択 | 長さ、探索順の ID、[型付きパス・要素列の射影](phase_2c_path_metadata_ja.md)。明示的な `ALL`、`ANY [k]`、非重み付き最短 selector。固定長と対応済みの量化照合では、パスごとの選択後に結合とパス間のエッジ重複検査を行う。句全体の `WHERE` は選択後。[適格な固定端点の読取り](phase_2d_shortest_ja.md#固定端点幅優先探索)および選択枠が有限の[単一エッジ項の無界 `WALK`](phase_2d_shortest_ja.md#無界-walk)で幅優先探索を使う | 一括書込みは元のパスを返せる。通常の書込みは固定長照合でパスが一意な場合に限る。グラフ値、一般のパス式、重み付き探索は未対応。同長経路を選ぶ順序は保証しない | [`query_fixed_paths`](../test/sql/query_fixed_paths.sql)、[`query_path_metadata`](../test/sql/query_path_metadata.sql)、[`query_shortest`](../test/sql/query_shortest.sql)、[`query_autoplan`](../test/sql/query_autoplan.sql)、[`query_segmented_paths`](../test/sql/query_segmented_paths.sql)、[`storage_query_shortest_visibility`](../test/specs/storage_query_shortest_visibility.spec.in)、[`query_pattern_insert`](../test/sql/query_pattern_insert.sql)、[`query_mutations`](../test/sql/query_mutations.sql) |
| プロパティと型 | JSONB プロパティ、固定長・有界量化の射影と SET／INSERT のプロパティ値での厳密なスカラー変換、PostgreSQL の `CHECK` によるラベル別の型・必須項目の制約 | 条件中の変換は固定パターンのノード1つだけ。スキーマで型付けした保存や `RETURN` での自動型付けは未対応 | [`query_property_types`](../test/sql/query_property_types.sql)、[`query_property_constraints`](../test/sql/query_property_constraints.sql)、[`storage_property_validation`](../test/specs/storage_property_validation.spec.in) |
| グラフ DDL | 呼出し元の権限で [`gql.execute_ddl`](phase_2_graph_ddl_ja.md) が開放グラフ、閉鎖グラフ、再利用可能な名前付きグラフ型を作成・置き換え・削除。`IF [NOT] EXISTS`、宣言の複製、閉鎖型で表せる開放グラフ（空も含む）からの型の導出に対応。閉鎖型のラベル・スカラープロパティ・有向端点の組を GQL・SQL の双方に適用。プロパティ宣言が同じで互いに重ならない端点の組をエッジラベルごとに複数宣言できる | 型をその場で変更する操作、複数ラベルまたは無向のエッジ型、グラフのデータの複製は未対応 | [インライン型](../test/sql/query_graph_ddl.sql)、[名前付き型](../test/sql/query_graph_types.sql)、[LIKE](../test/sql/query_graph_like.sql)、[端点の並行試験](../test/specs/storage_endpoint_types.spec.in)、[型の利用・複製の並行試験](../test/specs/storage_graph_types.spec.in)、[条件付き DDL と置き換えの並行試験](../test/specs/storage_conditional_ddl.spec.in)、[論理復元試験](../test/t/002_storage.pl) |
| 書込み | [パターン `INSERT`](phase_2f_insert_ja.md) は束縛ごとに最大4パスのノードと有向エッジ8項までを作成し、照合済みノードを再利用し、照合値からプロパティを計算できる。`max_bindings` の明示で最大256行。[SET／REMOVE／DELETE](phase_2e_mutations_ja.md) は複数の対象を指定でき、各要素を最大1回変更する。`DETACH DELETE` は接続エッジも削除する。`SET` はプロパティ全体とエッジの単一ラベルを置換できる。`RETURN` は省略可能 | INSERT は作成パターンの量化に未対応。プロパティ式は一部のスカラー式に限定。エッジをラベルなしや複数ラベルにはできない | [`query_pattern_insert`](../test/sql/query_pattern_insert.sql)、[`query_insert_rls`](../test/sql/query_insert_rls.sql)、[`storage_query_insert`](../test/specs/storage_query_insert.spec.in)、[`query_mutations`](../test/sql/query_mutations.sql)、[`storage_query_mutations`](../test/specs/storage_query_mutations.spec.in) |
| 権限と実行 | 呼出し元の ACL、各位置・各ホップでのノード／エッジ RLS、文の Snapshot。既定は索引付きの正本で展開し、RLS が適用されない適格な所有者の読取りには非推奨の Chunk Expand も残す | RLS 適用中や所有者以外は非公開隣接データを読まない。汎用のグラフ専用コストベース最適化、Custom Scan、外側の SQL フィルターの pushdown は未対応 | [`storage_acl`](../test/sql/storage_acl.sql)、[`storage_rls`](../test/sql/storage_rls.sql)、[`query_paths`](../test/sql/query_paths.sql)、[`storage_query_paths_visibility`](../test/specs/storage_query_paths_visibility.spec.in) |

## Phase 2 の完了範囲

- **読取り:** 固定長と量化の混在、1パス内の複数量化、部分パターンの量化を含める。
  パス全体のモードと最短経路選択、繰返しのグループ変数、述語の適用順を先に定義する。
  正本を読む参照実行と試験を作ってから、[基本 CBO](phase_2_cbo_ja.md) で自動選択を広げる。
- **定義と書込み:** GQL のグラフ型 DDL と一般化したパターン書込みを含める。
  宣言した型・端点制約を GQL と直接 SQL の双方で守り、型 DDL はトランザクションと
  dump／restore で検証する。書込みは束縛済み要素と新規要素の扱い、ノード・エッジ RLS、
  端点ロックと文全体の原子性を検証する。量化した読取り結果に対する更新と、`INSERT`
  パターン自体の構文は別に扱う。
- **標準対応:** 必須構文と対応を目指す任意機能を条項／ID ごとに追い、Phase 2 で可能な限り実装する。
  句の連鎖、値・型、ラベル式、集約なども点検し、未評価や制限を適合とみなさない。
  旧3設定は **Phase 2 完了まで非推奨のまま維持**する。SQL/PGQ は対応関係だけを整備し、
  実装・外側の SQL との統合最適化・並列探索・運用統合は Phase 3、数億ノードでの容量検証は
  Phase 2 の対象外とする。

## Fabric 互換プロファイル

セッションでは `SET pg_gql.fabric_compatibility = on`、トランザクション内だけなら `SET LOCAL` で有効にする。
既定値は `off`。読取り向けの GQL サブセットであり、権限制御ではない。すべての Fabric 環境・構成との
互換性や ISO GQL への適合を示すものではない。

| 対象 | プロファイルでの動作 |
| --- | --- |
| インライン述語（`G041`） | 固定長では、カンマで区切った別パターンを含め、他の束縛を参照できる。エッジを直接量化した場合はエッジ自身のみ参照できる。括弧付きの反復本体は量化していないエッジ1本に限り、条件からは反復内のエッジと両端ノードを参照できるが、外側の束縛は参照できない。数値プロパティは数値リテラル・パラメーター・他のプロパティと比較でき、プロパティ項ごとに数値の `+`／`-` を1つ指定できる。欠落した値と数値でない値は大小比較に一致しない。 |
| 無界量化（`G061`） | 再訪制限で探索を有限にできる場合に `*`、`+`、`{m,}`、`{,}` を使える。再訪制限のない無界 `WALK` は最短選択付きでも拒否する。有界の `WALK` は利用できる。 |
| グループ値（`GQ17`） | プロパティを直接射影すると順序付きリスト（キャストなしでは `jsonb[]`）になる。`COUNT(e)` は `bigint`、平坦なグループに対する `SUM(e.cost)` などのキャストなし数値集約は `numeric` を返す。空グループの `COUNT` は0、`SUM` は NULL。リストへの暗黙のスカラー演算は拒否する。要素ごとに計算するには `CALL { FOR step IN e RETURN SUM(step.cost + a.bonus) AS adjusted } RETURN adjusted` と書ける。この `CALL` は平坦なグループ1つを入力とし、選択済みの照合行ごとに集約を1つ計算する。出力別名は外側の `RETURN` に直接1回指定する。 |
| 更新句（`GD01`） | GQL の `INSERT`、`SET`、`REMOVE`、`DELETE`（`DETACH`／`NODETACH` を含む）を拒否する。SQL によるグラフの準備や保守には影響しない。 |

`RETURN` 前の句レベルの `WHERE` の代わりに `FILTER` を使え、経路選択後の結果を絞り込む。
エッジ `e` を直接量化した1項だけのパターンでは、`FILTER ALL(step IN e WHERE step.cost >= 6)` も使える。
同じ形の `ANY SHORTEST` で `MATCH ... WHERE ALL(...)` と書くと、要素のインライン条件と同様に
経路選択前の候補を絞り込む。他の句レベルの `WHERE` は適用順序を変えない。
一般の `MATCH` の連鎖、リスト述語、`CALL`／`FOR` の組み合わせには対応しない。

## 追跡対象35件の完成度と優先順位

以下は残る実装作業の順序であり、ISO 適合性の評価ではない。**現行範囲で完了**は、
pggql が対応する文の中で、その機能固有の構文と挙動を確認済みという意味とする。
未対応の親構文や GQL の最低適合要件まで満たすことを示すものではない。

| 完成度 | 件数 | ISO GQL 機能 ID | 主な残作業 |
| --- | ---: | --- | --- |
| 現行範囲で完了 | 31 | `G002`～`G005`、`G010`～`G013`、`G017`～`G020`、`G035`、`G036`、`G038`、`G060`、`G074`、`G100`、`G111`、`GQ12`、`GQ13`、`GQ15`、`GC03`、`GC04`、`GC05`、`GE09`、`GF04`、`GG01`～`GG04` | 各機能の対応範囲は下表を参照。 |
| 一部 | 4 | `G041`、`G061`、`GQ17`、`GD01` | 述語の依存関係と無界探索の拡張、要素単位の式を使える残りの文脈、更新の拡張。 |

## ISO GQL／SQL/PGQ 対応表

基準版は [ISO/IEC 39075:2024（GQL）](https://www.iso.org/standard/76120.html)
（[Cor. 1:2026](https://www.evs.ee/en/iso-iec-39075-2024-cor-1-2026) を反映）と
[ISO/IEC 9075-16:2023（SQL/PGQ）](https://www.iso.org/standard/79473.html)。
GQL の必須構文は条項、任意機能は参考 Annex D の ID を記す。訂正後の GQL §24 表10では、
`GD02`（ラベル変更）と `GD04`（単純式による `DELETE`）は `GD01` を前提とし、逆は成り立たない。
SQL/PGQ 欄の ID は SQL/PGQ 側のものであり、同じ番号でも両方の対応を主張しない。ID と条項は
[Fabric の GQL 対応表](https://learn.microsoft.com/en-us/fabric/graph/gql-conformance)、
[Ultipa の対応表](https://www.ultipa.com/docs/gql/gql-conformance)、
[BigQuery の規格比較](https://docs.cloud.google.com/bigquery/docs/graph-iso-standards) と
[PostgreSQL の SQL/PGQ 提案時の版固定カタログ](https://github.com/postgres/postgres/blob/2f094e7ac691abc9d2fe0f4dcf0feac4a6ce1d9c/src/backend/catalog/sql_features.txt)
で照合した。カタログは ID の出典であり、製品の対応状況ではない。
PostgreSQL 19 に一度入ったこの実装は[取り消されている](https://github.com/postgres/postgres/commit/2b9e1aff4d3d933ae8ee377fef22c2af9c7797e8)。

**一部**は制約付きで実装済み、**現行範囲で完了**は前節の定義、**未評価**は適合範囲を未精査。
追跡対象35件は、**現行範囲で完了31件、一部実装4件、未実装0件。規格への完全適合を確認した ID は0件**。
この集計外では、グラフパターンの [`KEEP`（`G006`、`G007`）](phase_2d_shortest_ja.md#keep-g006-g007)
にも一部対応する。個別の接頭辞がないパスに共通のモードや selector を指定でき、
読取り・書込みにはパスごとの接頭辞と同じ制限が適用される。
SQL/PGQ 欄は標準間の対応関係であり、**pggql では全行未実装**。直接対応がない場合は
SQL 側の類似機能または差分を記す。

| ISO GQL の条項／ID | SQL/PGQ の ID または対応 | pggql の GQL 実装と差分 |
| --- | --- | --- |
| §14.4、§16.4、§16.7: `MATCH`、グラフパターン、パス連結 | `G000`、`G034`、`G040`、`G042` | **一部**。読取りと段階的な書込みで連結・非連結の固定長／量化パスを組み合わせられ、パス内で固定長と量化を連結できる。`OPTIONAL MATCH` は未対応。[固定長試験](../test/sql/query_fixed_paths.sql)、[複数区間の試験](../test/sql/query_segmented_paths.sql) |
| §16.4、§16.13: グラフパターンと `WHERE` | `G008` | **一部**。節の論理条件とインライン条件。同じ型の式同士を比較できる。[条件試験](../test/sql/query.sql) |
| `G041`: 要素パターンの非局所条件 | `G041` | **一部**。順位付きパスは別パスの束縛や経路情報を選択前に参照できる。順位付けに影響しないパス同士は相互参照も可能。後続に依存するホップや反復の条件は完成候補で選択前に評価する。適格な無界 `WALK` は、[有限状態の条件](phase_2d_shortest_ja.md#無界-walk)の下で、同じ候補の区間同士、または先に評価した依存先の照合と、長さ・ID 列・経路の同一性を比較できる。依存先のパターンも構文上無界にできる。固定長の単一対象書込みは元の照合を再確認する。量化の一括書込みは省略可能な項を含め元の照合を使い、対象の行バージョンが変わると取り消す。順位付けの循環依存と同じ候補内の重ならない無界区間同士の比較は未対応。[固定長試験](../test/sql/query_fixed_paths.sql)、[最短経路試験](../test/sql/query_shortest.sql)、[複数区間の試験](../test/sql/query_segmented_paths.sql)、[並行時の再確認](../test/specs/storage_query_mutations.spec.in) |
| §16.8、`G074`: ラベル式とワイルドカード | `G070`～`G075` | **`G074` は現行範囲で完了**。`%` は空でないラベル集合を検査し、論理演算と組み合わせられる。ノード・エッジの `:`／`IS` MATCH ラベル式と、対応済みのラベル判定で使える。ラベル文法全体として名前と入れ子に制限あり。[ラベル試験](../test/sql/query_labels.sql) |
| `G111`: ラベル判定 | `G111` | **現行範囲で完了**。単一のノード・エッジに対し `変数 IS [NOT] LABELED 式` または `変数:式` で WHERE 節とインライン `WHERE` を絞り込め、読取り・書込みの返却では SQL の `boolean` を返せる。対応済みの並べ替えキー、グループ化キー、`COUNT` の引数にも使用可能。一般の論理式の射影は未対応。[ラベル試験](../test/sql/query_labels.sql) |
| `G002`: エッジの再訪を禁じる照合モード | `G002` | **現行範囲で完了**。`MATCH DIFFERENT EDGES` と同義表記は、固定長パス間や単一の量化パス内のエッジ ID の再訪を、経路選択や対応済みの書込みでも禁止する。複数の固定長パスでは、パス内の重複は経路選択前に、パス間の重複は選択結果の結合後に除く。[固定長試験](../test/sql/query_fixed_paths.sql)、[最短経路試験](../test/sql/query_shortest.sql) |
| `G003`: 要素の再訪を許す照合モード | `G003`（基本モード `G001`） | **現行範囲で完了**。`MATCH REPEATABLE ELEMENTS` と `REPEATABLE ELEMENT [BINDINGS]` はパスモードが制限しない限り再訪を許す。連結・非連結の固定長パスと、対応済みの量化読取り・書込み入力で使える。[固定長試験](../test/sql/query_fixed_paths.sql)、[量化試験](../test/sql/query_paths.sql) |
| `G010`～`G013`: `WALK`、`TRAIL`、`SIMPLE`、`ACYCLIC` | `G010`～`G013` | **現行範囲で完了**。4モードともパスごと、`KEEP`、または括弧付きの部分パスに指定でき、`PATH`／`PATHS` を付けられる。局所モードと外側の制約を両方適用し、量化項にも、反復本体の各反復にも適用できる。固定長・停止を保証できる量化の読取りと、対応済みの固定長・有界量化の書込みが対象。[固定長試験](../test/sql/query_fixed_paths.sql)、[複数区間の試験](../test/sql/query_segmented_paths.sql) |
| `G036`、`G060`: エッジの量化と有界量化子 | `G036`、`G060` | **現行範囲で完了**。対応するエッジ項と反復本体の `{n}`、`{min,max}`、`{,max}` は、64ホップの上限内で区切り付きの符号なし10進・16進・8進・2進整数を受け付ける。量化エッジは順序付きグループとなる。読取りでは固定長・量化パスを組み合わせ、パスごとに選択してから結合し、状態数の上限を共有する。[複数区間の試験](../test/sql/query_segmented_paths.sql) |
| `G035`: パスの量化 | `G035` | **現行範囲で完了**。パスの上限内で反復本体を入れ子にし、固定長・量化エッジを混在できる。各反復は1ホップ以上を消費する必要がある。読取りと段階的な書込みは、反復の順序と呼出しごとの空リストを保つ。反復条件・モード・[`GROUP_PATHS`](phase_2c_path_metadata_ja.md#順序多重性比較) は、内側の項が0ホップの場合も実際の境界に従う。[複数区間の試験](../test/sql/query_segmented_paths.sql) |
| `G038`: 括弧付きパスパターン式 | `G038` | **現行範囲で完了**。量化しない括弧は変数の束縛範囲を保ち、入れ子にでき、隣接するパターンと境界ノードを共有する。同じ位置の名前は同じノードを指し、条件はすべて適用する。名前付き部分パスは量化項や反復区間全体を囲める。局所モードと本体の `WHERE` はパス全体の選択前に適用し、括弧ごとの経路選択は行わない。[固定長試験](../test/sql/query_fixed_paths.sql)、[複数区間の試験](../test/sql/query_segmented_paths.sql) |
| `G061`: 無界量化子 | `G061` | **一部**。パス全体または局所の再訪制限の下で `*`、`+`、`{,}`、`{m,}` を指定できる。[再訪制限のない `WALK`](phase_2d_shortest_ja.md#無界-walk) は、選択枠が有限なら単一項の読取りでは幅優先探索、それ以外の適格な入力では有限状態による列挙を使う。後者は局所モード、単一要素束縛の再利用、ホップごとの同じ反復内の単一要素との比較、構文上の上限がある値や先に評価する依存先の経路との情報・同一性の比較を扱う。依存先も無界パターンにできる。無界区間同士でも、共有部分を除いた片方に上限があれば長さを、片方がもう片方を含めば同じ種類の ID 列や経路の同一性を比較できる。すべての段階的な書込みで、複数パスを含む適格な無界入力を使える。一般の履歴依存インライン条件は未対応。明示する下限は64まで、固定のホップ上限はなく `max_states` は適用する。[複数区間の試験](../test/sql/query_segmented_paths.sql)、[最短経路の試験](../test/sql/query_shortest.sql)、[挿入試験](../test/sql/query_pattern_insert.sql) |
| `GQ17`: グループ変数の要素ごとの演算 | 量化によるグループ束縛、関連する集約 `G120`、`G840` | **一部**。結果式、入力の並べ替えキー、書込みのプロパティ式、WHERE 節で、単一グループや、同じ反復本体で1回につき1要素を束縛するグループ同士にスカラー式を適用し、`MATCH` の単一要素の値を全メンバーで再利用できる。順序、多重性、欠落値、可変長の入れ子構造を保つ。WHERE 節では変換したリスト全体の等値・不等値比較や、最内リストを個別に集約する横方向集約を使える。独立したグループの対応付けは未対応。規格上の式の範囲と入れ子集約の意味は未確認。[複数区間の試験](../test/sql/query_segmented_paths.sql)、[挿入試験](../test/sql/query_pattern_insert.sql)、[更新試験](../test/sql/query_mutations.sql)、[更新時の RLS 試験](../test/sql/query_mutations_rls.sql) |
| `GE09`: 横方向集約 | 関連する集約 `G120`、`G840` | 対応済みの集約関数とグループ束縛について**現行範囲で完了**。照合ごとの `COUNT(group)` と、対応する型の要素単位の式に対する `COUNT`、`SUM`、`AVG`、`MIN`、`MAX` に対応。`ALL`／`DISTINCT` を指定でき、グループ化や並べ替えのキー、書込みのプロパティ式、WHERE 節の比較式、型が合う1段の縦方向集約への入力に使える。WHERE 節は経路選択と結合の後、入力の並べ替えキーは入力ページングより前、グループ化や結果の式はその後に評価する。[パス試験](../test/sql/query_paths.sql)、[型付き集約の試験](../test/sql/query_property_types.sql)、[可変長の集約試験](../test/sql/query_segmented_paths.sql) |
| `G004`: パス変数 | `G004` | **現行範囲で完了**。句全体とインラインの条件で、パス全体や名前付き部分パスを順序付きの同一性で比較できる。反復中の部分パスや、選択を伴う固定長の候補間でも比較できる。読取りと `INSERT` で、名前付き作成パスを含むパスの射影・グループ化・件数集約に対応。固定長の複数対象削除は束縛ごとにパスを返す。単一対象の書込みは対応する固定長パスが一意な場合に限りパスを返す。[パス試験](../test/sql/query_path_metadata.sql)、[INSERT 試験](../test/sql/query_pattern_insert.sql)、[更新試験](../test/sql/query_mutations.sql) |
| `GF04`: 拡張パス関数 | `G802`（`PATH_LENGTH`） | 束縛済みパスについて**現行範囲で完了**。`PATH_LENGTH` は通過エッジ数を返す。`ELEMENTS`、`NODES`、`EDGES` は読取りとパスを返せる書込みで、順序付きの型付き要素配列を返す。リストのグループ化と `COUNT([DISTINCT] …)` は該当する ID を使い、比較だけのためにスナップショットを読み込まない。[パス試験](../test/sql/query_path_metadata.sql)、[Snapshot の試験](../test/specs/storage_query_paths_visibility.spec.in)、[INSERT 試験](../test/sql/query_pattern_insert.sql)、[更新試験](../test/sql/query_mutations.sql) |
| `G005`: パスの検索接頭辞 | `G005` | **現行範囲で完了**。固定長・量化のパスに明示的な `ALL`、`ANY [k]`、最短 selector を指定でき、パスモードも併記できる。固定長パスの列にはパスごとに異なる接頭辞を指定でき、どちらの照合モードとも組み合わせられる。個別の selector の制限は別に追跡する。[経路選択の試験](../test/sql/query_shortest.sql)、[固定長試験](../test/sql/query_fixed_paths.sql) |
| `G017`、`G018`: 全／任意の最短経路の選択 | `G017`、`G018` | **現行範囲で完了**。固定長の読取り・書込み、対応済みの量化読取り、有界量化の書込みで、順序付き端点対ごとに `ALL SHORTEST` は最小長の全経路を、`ANY SHORTEST` は1本を選ぶ。条件を満たす単一エッジ項の無界 `WALK` でも、端点が匿名または固定されない場合に使える。固定長ではパスの選択後に結合し、経路依存の `WHERE` で除外した経路は選び直さない。[最短経路試験](../test/sql/query_shortest.sql)、[固定長試験](../test/sql/query_fixed_paths.sql)、[複数区間の試験](../test/sql/query_segmented_paths.sql) |
| `G019`: 本数指定付きの最短経路 | `G019` | **現行範囲で完了**。同じ文形式で `SHORTEST k` は順序付き端点対ごとに短い方から最大 `k` 本の経路を選ぶ。条件を満たす無界 `WALK` では、逆方向の到達可能性と深さを区別する幅優先探索により、候補の枯渇と残りの本数を満たせる閉路を区別する。個数は `bigint` 範囲の非負整数リテラル。[最短経路試験](../test/sql/query_shortest.sql)、[固定長試験](../test/sql/query_fixed_paths.sql)、[INSERT 試験](../test/sql/query_pattern_insert.sql) |
| `G020`: 個数指定付きの最短長グループ | `G020` | **現行範囲で完了**。`SHORTEST [k] GROUPS` は順序付き端点対ごとに短い方から相異なる `k` 個の長さを選び、その長さの経路をすべて返す。個数の既定は1。適格な単一エッジ項の無界 `WALK` では、逆方向の到達可能性と深さを区別する幅優先探索で複数グループを選ぶ。経路履歴が必要な有限探索では候補を列挙する。[最短経路試験](../test/sql/query_shortest.sql)、[INSERT 試験](../test/sql/query_pattern_insert.sql) |
| §14.3、§14.9、§14.11: 句の連鎖、順序、結果 | `G900` の `COLUMNS` と外側の SQL 射影・順序 | **一部**。`RETURN` 前は `MATCH` の束縛を参照する式で並べ替えられ、読取りでは横方向の集約も使える。末尾は射影式や別名を使い、`DISTINCT` がなければ射影しない対応済みの `MATCH` 式、グループ化キー、縦方向の集約も使える。一般の句の連鎖は未。[射影試験](../test/sql/query.sql)、[パス試験](../test/sql/query_property_types.sql) |
| `GQ12`、`GQ13`: `OFFSET`／`SKIP` と `LIMIT` | 内側と外側の SQL の `OFFSET` と `LIMIT` | **現行範囲で完了**。射影や書込みの前に適格な照合行を絞り、独立して `RETURN` と `DISTINCT` の後に結果を絞れる。末尾のページングは書込みを省略しない。件数には bigint の範囲内で符号なし10進・16進・8進・2進整数リテラルか名前付きパラメーターを使える。一般の句の連鎖は未対応。[読取り試験](../test/sql/query.sql)、[更新試験](../test/sql/query_mutations.sql)、[INSERT 試験](../test/sql/query_pattern_insert.sql) |
| `GQ15`: 明示的なグループ化 | 外側の SQL の `GROUP BY` | **現行範囲で完了**。読取り・書込みで、単一ノード・エッジの ID、射影の有無を問わず対応済みの値式、`AS` 別名、または全体をまとめる `()` を使える。照合結果や取得した更新イメージを `COUNT`、型付きスカラーの `SUM`、`AVG`、`MIN`、`MAX` で集約できる。グループ変数単体と読取りのパスキーは順序付き ID、要素単位の式と横方向集約のキーは計算結果で比較する。[読取り試験](../test/sql/query.sql)、[パス試験](../test/sql/query_path_metadata.sql)、[更新試験](../test/sql/query_mutations.sql)、[パターン INSERT 試験](../test/sql/query_pattern_insert.sql) |
| §24.2 のプロパティ型要件 | `G090`（プロパティ参照） | **一部**（型／参照）。JSONB と実装済みの厳密なキャストのみ。標準の型要件は未評価。[型試験](../test/sql/query_property_types.sql) |
| `G100`: `ELEMENT_ID` | `G100` | **現行範囲で完了**。[ノード・エッジ変数](phase_2a_query_ja.md#要素識別子)のグラフ内の識別子を SQL の `text` で返す。結果の式ではグループの各要素へ適用し、横方向集約の入力にもできる。`SET`／`INSERT` は単一要素の ID を JSON 文字列として保存できる。パスや任意の式は要素変数参照ではない。数値の `GRAPH_ID` は pggql 固有。[クエリ試験](../test/sql/query.sql)、[量化試験](../test/sql/query_segmented_paths.sql)、[更新試験](../test/sql/query_mutations.sql)、[INSERT 試験](../test/sql/query_pattern_insert.sql) |
| `GG01`: 開放型のグラフ | 直接対応なし | **現行範囲で完了**。`CREATE GRAPH ... ANY [GRAPH]` または `ANY PROPERTY GRAPH` で、要素型の制約を課さないグラフを作成する。`TYPED`／`::` は省略可。[DDL 試験](../test/sql/query_graph_ddl.sql) |
| `GG03`: グラフ型のインライン指定 | 直接対応なし | 対応済みの要素型宣言では**現行範囲で完了**。`CREATE GRAPH` は波括弧で囲んだインライン型（要素型なしの `{}` を含む）を受け付け、`TYPED`／`::` と `GRAPH`／`PROPERTY GRAPH` は省略可。`CREATE GRAPH TYPE` でもインライン定義を指定できる。要素型の制限は `GG02` で追跡する。[DDL 試験](../test/sql/query_graph_ddl.sql)、[名前付き型の試験](../test/sql/query_graph_types.sql)、[LIKE 試験](../test/sql/query_graph_like.sql) |
| `GG02`: 閉鎖型のグラフ | 直接対応なし。`G920`、`G924`、`G925` は SQL 表からのグラフ定義 | 有向・単一ラベルのエッジモデルで**現行範囲で完了**。インライン／名前付き閉鎖型はノードの0〜16個のラベルの完全一致、スカラープロパティ、エッジラベルごとに同じプロパティ形状を持つ重複しない有向端点の組を強制する。ラベル含意と、型名・別名・完全一致集合による端点参照は[仕様書](phase_2_graph_ddl_ja.md)のとおり。`(=>)` はラベルなしの型を参照し、`()` は制限しない。ラベルなし・複数ラベル・無向のエッジは未対応。[インライン型](../test/sql/query_graph_ddl.sql)、[名前付き型](../test/sql/query_graph_types.sql)、[LIKE](../test/sql/query_graph_like.sql) の DDL 試験。 |
| `GC04`: グラフ管理。§§12.4～12.7 | 直接対応なし | **現行範囲で完了**。グラフ・名前付き型のトランザクション内での `CREATE`、`CREATE OR REPLACE`、`DROP`（型の `COPY OF` を含む）に対応。置き換えは空のグラフまたは新しい型定義を作り、依存オブジェクトを連鎖削除しない。グラフのデータ複製（`GG05`）は追跡対象外の別機能。[グラフ試験](../test/sql/query_graph_ddl.sql)、[型試験](../test/sql/query_graph_types.sql)、[並行試験](../test/specs/storage_conditional_ddl.spec.in) |
| `GG04`: グラフに基づくグラフ型 | 直接対応なし | 対応済みの閉鎖型宣言で**現行範囲で完了**。`CREATE GRAPH ... LIKE` と `CREATE GRAPH TYPE ... LIKE` は閉鎖グラフの宣言を再利用するか、開放グラフの一つのスナップショットから型を導出する。ノードの完全一致ラベル集合、エッジラベルごとに観測した有向端点の全組、任意のスカラープロパティを保持し、空の開放グラフからは `{}` を導出する。RLS が有効な場合、メタデータが曖昧な場合、閉鎖型で表現できないデータは拒否する。データは複製しない。[導出規則](phase_2_graph_ddl_ja.md#グラフからの型の導出)、[LIKE 試験](../test/sql/query_graph_like.sql)、[スナップショットと並行削除の試験](../test/specs/storage_graph_like.spec.in)。 |
| `GC03`、`GC05`: グラフ型・グラフの `IF [NOT] EXISTS` | GQL のグラフ／型に直接対応する機能はない | **現行範囲で完了**。対応済みのグラフ・型の作成に `IF NOT EXISTS`、削除に `IF EXISTS` を指定でき、`PROPERTY` は省略可。SQL オブジェクトとの衝突、権限不足、依存関係のエラーは抑制しない。[グラフ試験](../test/sql/query_graph_ddl.sql)、[型試験](../test/sql/query_graph_types.sql)、[並行試験](../test/specs/storage_conditional_ddl.spec.in)。 |
| `GD01`: 更新可能なグラフ、§16.5: 挿入パターン | 直接対応なし。グラフの基になる表に SQL DML を適用 | **一部**。有向 `INSERT` は無界や複数パスを含む固定長・適格な量化入力を一括処理し、パターンの上限内で照合済みノードを再利用できる。`SET` と `INSERT` は単一要素の旧値、グループの要素単位の式、横方向集約、名前付きパスのメタデータを使い、比較・NULL 検査・条件付き `CASE` などでプロパティを計算できる。`SET` は型制約の下で、JSON オブジェクトのパラメーターから全プロパティを置換し、エッジの単一ラベルも置換できる。複数対象への変更は不可分で、異なるキーや同値の代入をまとめ、束縛間の矛盾を拒否する。`DETACH DELETE` は呼出し元の RLS と端点制約の下で接続エッジも削除する。`RETURN` を省略した書込みでは SQL に件数を返す。規格上の必須範囲は未確認。[パターン挿入試験](../test/sql/query_pattern_insert.sql)・[更新試験](../test/sql/query_mutations.sql)・[並行時の再確認](../test/specs/storage_query_mutations.spec.in) |
| 直接対応なし（pggql の `gql.query` は独自 SQL API） | `G900`: `GRAPH_TABLE` | **対象外**（GQL）。SQL/PGQ の文法、表マッピング、SQL との結合は Phase 3。 |

この表は現行・着手予定の機能から始めたもので、全 ID の棚卸しではない。
行の追加・変更時は日英を同時に更新し、規格本文の該当範囲、構文・意味論の制限、
成功／拒否を確認する試験を記す。PGQ 側の実装・試験は GQL と別に記録する。
同様の構文、互換製品の対応、または SQL での代替だけを根拠に「対応済み」としない。

公開プレビューと訂正票だけでは、一部対応の4件の要件を確定できない。完了とする前に、
訂正後の規格本文で、述語の依存関係と無界量化の規則（`G041`、`G061`）、
グループ式を使える範囲と集約の規則（`GQ17`）、必須の書込み構文と前提機能（`GD01`）を照合する。

## 未検証事項

[展開経路のベンチマーク](phase_2o_expand_benchmark_ja.md)では、測定したすべてのケースで
索引付きの正本が高速だった。[RLS のベンチマーク](phase_2r_rls_benchmark_ja.md)では、
同じ多重集合の結果に対するノード／エッジポリシーの追加コストを測定した。
どちらも、他エンジンとの性能目標や数億ノードでの容量を実証するものではない。
性能目標は、意味論を揃え、資源設定を明記した Neo4j／Apache AGE との比較後に定める。
[3エンジンのベンチマーク](engine_comparison_ja.md#有界最短経路ベンチマーク)では、
端点を固定した最短経路を測定し、分岐の多い探索での prefix 全列挙のコストを確認した。
[10万ノードの追加試験](engine_comparison_ja.md#探索範囲を固定したグラフサイズの比較)では、
グラフ全体の大きさの影響を、探索で到達できる範囲の影響と切り分ける。
[到達範囲の比較](engine_comparison_ja.md#グラフサイズを固定した到達範囲の比較)では、
そのサイズを固定し、始点から到達できる行き止まりの数を変える。

[`max_states`](phase_2d_shortest_ja.md#実行方式と資源制限) は呼出しごとに選んだ方式を
制限する。列挙では許容 prefix、幅優先探索では初期化した起点・返された可視な遷移・
選択済み経路を数える。ホップ数の下限や同長経路の不足で幅優先探索から列挙に
切り替えても予算は共通である。
計画が変わると成功する最小上限も変わり得るが、`54000` のときに部分結果は返さない。
旧設定は[移行期間中の非推奨機能](phase_2d_shortest_ja.md#旧設定からの移行)とする。
