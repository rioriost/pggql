# Phase 2c: 名前付きパス、パス値と順序付き ID 情報

**状態:** [Phase 2a](phase_2a_query_ja.md)／[Phase 2b](phase_2b_paths_ja.md) の
実験的な拡張であり、ISO GQL 適合性の表明ではない。
5引数の `gql.query` API とストレージ形式は変更しない。

## 構文と SQL 型

ノードパターンの前、明示モードがある場合はその後に、パス名を指定できる。

```text
MATCH p = (n)
MATCH p = (a)-[e:LABEL]->(b)
MATCH p = (a)<-[e:LABEL]-(b)
MATCH TRAIL p = (a)-[:LABEL]->{0,3}(b)
MATCH p = (a)-[:LABEL]->{0,2}(b) (tail = (b)-[:LABEL]->{1,2}(c))
RETURN PATH_LENGTH(p), NODES(tail), EDGES(tail)
```

既存のモード／量化規則を維持する。パス名を付けても暗黙のモードは導入せず、
[グループ束縛](phase_2b_paths_ja.md#グループ変数)とは独立して扱う。
固定長・量化の `MATCH` では、括弧内に付けた名前は実際のホップ位置を使い、囲まれた範囲だけを探索順に束縛する。
単一ノードや反復区間全体に名前を付けたり、名前付き部分パスを入れ子にしたりできる。反復本体の外では
パス全体の名前と同じ選択・書込みの制約が適用され、条件、整列、結果に使用できる。部分パスごとの選択枠はない。
名前付き部分パスを含む量化照合は複数区間の列挙を使い、区間の境界遷移も状態数に計上する。
[反復本体](phase_2b_paths_ja.md#部分パターンの有界反復)の条件では、本体内で宣言した部分パスの比較や
`PATH_LENGTH`、`NODE_IDS`、`EDGE_IDS` は検査中の反復の値を参照する。本体の外では単一パスとしては
未定義となり（`42703`）、結果には `GROUP_PATHS` を使う。`INSERT` の作成パターンでは括弧内のパス名は未対応。
パス名は他の変数と同じ、大文字小文字を区別する ASCII 識別子とし、
[Phase 2j の固定長パス](phase_2j_fixed_paths_ja.md)の途中の変数を含め、
他のパス変数・ノード変数・エッジ変数との衝突は `42712` とする。
射影の別名はパターン変数を宣言しない。

以下の式には束縛したパス変数を渡す。`PATH_LENGTH`、`NODE_IDS`、
`EDGE_IDS` は GQL の `WHERE`、[固定長のインライン条件](phase_2m_boolean_where_ja.md#非局所インライン条件g041)、
`RETURN` で使える。`NODE_IDS` と `EDGE_IDS` は pggql 固有。

| 式 | 正確な SQL 結果型 | 意味 |
| --- | --- | --- |
| `PATH_LENGTH(p)` | `integer` | 最大範囲でなく、実際に通過したエッジ数 |
| `NODE_IDS(p)` | `gql.graphid[]` | 始点から各通過ノードまでを探索順に並べた ID 列 |
| `EDGE_IDS(p)` | `gql.graphid[]` | 探索順のエッジ ID 列 |
| `p` | `gql.path_value` | `RETURN` の射影で、`nodes gql.node_value[]` と `edges gql.edge_value[]` を持つ複合型 |
| `ELEMENTS(p)` | `gql.path_element[]` | `RETURN` の射影で、ノードとエッジのスナップショットを交互に並べ、各項目の `node gql.node_value` と `edge gql.edge_value` の片方だけに値を入れる |
| `NODES(p)` | `gql.node_value[]` | `RETURN` の射影で、ノードのスナップショットを探索順に返す |
| `EDGES(p)` | `gql.edge_value[]` | `RETURN` の射影で、エッジのスナップショットを探索順に返す |
| `GROUP_PATHS(leg)` | `gql.path_value[]`、入れ子の反復では `jsonb[]` | `RETURN` の射影で、反復本体内の名前付き部分パスを探索順に並べたスナップショット。入れ子の場合は外側の反復ごとにまとめる |

これらを独立した SQL 関数としてインストールするわけではない。
関数名は大文字小文字を区別しない。
ノード／エッジの式にパス変数を渡した場合と、
パス情報の式にノード／エッジ変数を渡した場合は `42804`、
未定義変数は従来どおり `42703` とする。
domain や `bigint[]`／`bigint` などの別の SQL 結果型には暗黙変換しない。

Phase 2a の `query_example` を作成した後、以下を実行できる。

```sql
SELECT *
FROM gql.query(
    'query_example',
    'MATCH TRAIL p = (a)-[:KNOWS]->{0,3}(b)
     WHERE GRAPH_ID(a) = $"start" AND PATH_LENGTH(p) <> 0
     RETURN PATH_LENGTH(p), NODE_IDS(p), EDGE_IDS(p)',
    '{"start":1}'
) AS q(hops integer, node_ids gql.graphid[], edge_ids gql.graphid[]);

SELECT *
FROM gql.query(
    'query_example',
    'MATCH p = (a)-[:KNOWS]->(b) RETURN NODES(p), EDGES(p)'
) AS q(nodes gql.node_value[], edges gql.edge_value[]);
```

## 順序・多重性・比較

長さ `k` に対し、ノード列は `k+1` 要素、エッジ列は `k` 要素とする。
非空の配列は下限1の1次元配列であり、NULL 要素を持たない。
ゼロホップ／ノードだけのパスは、ノード ID が1つ、非 NULL の空エッジ配列、長さ0とする。
固定長の自己ループではノード ID が2回現れる。
入方向でも左のパターンノードが先頭になる。
エッジ `1 -> 2` を `(b)<-[e]-(a)` として照合すると、
ノード列は `[2,1]`、エッジ ID は同じとし、ID 順には並べ替えない。

WALK はノード／エッジ ID の再訪を保持し、
TRAIL はノードの再訪だけを、ACYCLIC はどちらも許さない。
並行エッジはノード列が一致しても、エッジ列は異なる。
DISTINCT は射影した SQL 値を比較するため、
`DISTINCT NODE_IDS(p)` で統合するパスを `DISTINCT EDGE_IDS(p)` は区別し得る。
配列内の順序とは独立して、結果行の順序は引き続き未規定とする。

句全体とインラインの条件では、`p = q` と `p <> q` で同じグラフの束縛済みパスを比較できる。
比較するのは順序付きのノード・エッジ ID であり、プロパティ値ではない。
探索方向を反転するか別の並行エッジを選ぶと、同じパスとは限らない。
`p IS [NOT] NULL` も使える。完成した `MATCH` のパスは非 NULL とする。
リテラル、パラメーター、ID 配列とは比較できない。インライン条件は既存の束縛・選択順に従う。

パス値と要素列は同じ順序と再訪した要素を保持し、エッジ値は保存時の向きを保持する。
`ELEMENTS(p)` は `2k+1` 項目、`NODES(p)` は `k+1` 項目、`EDGES(p)` は `k` 項目を返す。
ゼロホップのエッジ列は非 NULL の空配列となる。`p` と3つの要素列は
グループ化と `COUNT([DISTINCT] …)` に使用でき、キーや集約の入力だけに使う場合はスナップショットを読み込まない。
`p` と `ELEMENTS(p)` はパス全体の順序付き ID、`NODES(p)` と `EDGES(p)` は
それぞれ該当する要素列の順序付き ID で比較する。射影した式の `RETURN` の別名もグループ化キーに使える。
パス値はスナップショットであり、`MATCH` のオペランドとして再利用できる参照ではない。
型付きスナップショットの式は条件、入力の `ORDER BY`、`COUNT` 以外の集約には使えない。
条件にはパス変数同士の比較や ID 情報を使う。
これらの式は読取りと [`INSERT` の結果](phase_2f_insert_ja.md#可視性権限原子性)で使え、
`INSERT` では MATCH のパスと名前付き作成パスの両方を返せる。
[SET／REMOVE／DELETE](phase_2e_mutations_ja.md) でも、固定長の単独ノード、またはエッジを対象とする
有向1ホップの照合に使える。単一要素の射影が更新後の行を返す場合でも、パスに含まれる対象行は
書込み直前の値を持つ。パス構築式は未対応。
量化の[グループ変数](phase_2b_paths_ja.md#グループ変数)は引き続き ID 配列を返す。

`GROUP_PATHS` は読取りと段階実行の `INSERT` の結果に使える pggql 固有の式。
反復回数0では空配列となり、ノードだけの部分パスは1反復につきノード1個とエッジ0個のパスになる。
結果に出さない場合も、照合の重複排除では各部分パスの順序付きノード・エッジ ID 列でグループを比較する。
位置が異なっても、同じグループなら区別しない。`GROUP BY GROUP_PATHS(leg)` と
`COUNT([DISTINCT] GROUP_PATHS(leg))` はスナップショットを読み込まず、この同一性を使う。
射影したグループを `GROUP BY` に指定でき、`RETURN` の別名も使える。
`SET`／`REMOVE`／`DELETE`、条件、入力の `ORDER BY` はパスグループを扱わない。

パス情報を等値／非等値フィルターでも利用できる。

| 左辺の式 | 名前付きパラメーター／リテラルの契約 |
| --- | --- |
| `PATH_LENGTH(p)` | 符号付き32ビットの範囲の整数値を表す JSON number。`1.0` と負数は許可し、小数は丸めず拒否 |
| `NODE_IDS(p)`／`EDGE_IDS(p)` | 最大65要素の JSON 配列パラメーター。各値は非 NULL の正の64ビット整数 ID。順序を区別し、空配列は許可 |

GQL の配列リテラル構文は追加しない。
例えば `WHERE EDGE_IDS(p) = $ids` に対し `{"ids":[4,8]}` を指定する。
無界の読取りがより長いパスを返す場合でも、両方のパラメーターの上限は65要素とする。
この上限はパラメーターに適用し、結果の配列には適用しない。
値全体の JSON null／NULL は SQL NULL とし、`=` も `<>` もその行を選択しない。
スカラー／要素の型不一致は `42804`、小数／非正の ID は `22023`、
整数桁あふれは `22003`、65要素超過は `54000` とする。
参照したパラメーターが欠落していれば、実行前に `42000` を返す。

配列のスコープは引数のグラフであり、グラフのタグ、プロパティ、
保存エッジの向き、生存中／永続的なパスハンドルは含まない。
呼出しを跨いで ID を保持・比較する場合はグラフの同一性も保持する。
グラフ値、スキーマで型付けしたプロパティ、重み付き探索、
グラフ固有の CBO／Custom Scan、SQL/PGQ はこの実装単位の対象外とする。
[Phase 2d](phase_2d_shortest_ja.md) では ALL／ANY SHORTEST selector を追加し、
最小長／同長経路の選択を、パス情報フィルターも含む WHERE 節より前に適用する。
[Phase 2e](phase_2e_mutations_ja.md) は別の書込み API で固定パターンの
SET／REMOVE／DELETE を提供し、本読取り契約は変更しない。

## 実行・資源契約

解析でパスの名前と正確な SQL 型を IR に解決する。
固定長／ノードだけのパターンは長さ／配列を直接生成し、
再帰パスは次のノードとエッジを探索順に末尾追加する。
配列は式（パスの同一性によるグループ化や件数集約を含む）やモードが必要とする場合だけ保持する。
TRAIL／ACYCLIC の訪問済み検査でも同じ配列を再利用し、重複した訪問済み集合を持たない。
PATH_LENGTH だけなら、モードに必要な分を超えて ID を収集しない。

正本の RLS で可視な seed／エッジ／中間ノードだけが ID を生成する。
外側の文の Snapshot、ACL／FORCE／BYPASSRLS、読取り専用実行、
呼出しごとの計画作成を維持する。
パス値は経路選択と入力のページングまでは順序付き ID を保持し、その後
同じ Snapshot と実行者の ACL・RLS で正本の要素を取得する。
要求した要素を取得できない場合、パスや要素列を短縮せず `42501` を返す。
`WHERE` 節は完成した照合に適用し、prefix は除外しない。
`PATH_LENGTH(p) = 2` でも seed や1ホップ目を削除してはならない。
これらのフィルターで拒否した prefix や、後で DISTINCT で統合する重複も、
独立した `max_states` の計数に含める。`max_rows` は引き続き最終行を数える。

ID 情報の保持は深さに比例した datum／worktable／sort のコストを追加する。
状態数上限をバイト数／I/O／応答時間の上限に変えるものではない。
再帰 worktable、tuplesort、結果 tuplestore は PostgreSQL の `work_mem` による
spill、temporary file、割当て、取消しの動作を維持するが、
全体で1つのメモリー上限を共有するわけではない。
既存のクエリ長／パラメーター量／列数／フィルター数／ホップ数の上限も維持する。

`query_path_metadata` はノード／固定長／量化の束縛、両方向、長さ0、
端点の再利用、RLS 下での型付きパスと要素列、パスの同一性によるグループ化と件数集約、
全モードの具体的なエッジ列、配列 DISTINCT、厳密な結果／入力型、
正確な65要素／64ホップ境界、prefix 計数、実際の spill、
同一 backend でのエラー後の再利用を扱う。
テナント試験は両方向とロール変更後の、可視なノード／エッジ列の完全一致を検査する。
`storage_query_paths_visibility` は、エッジ置換／専用 VACUUM を跨ぐ
READ COMMITTED と古い Snapshot に対して、配列・長さ・型付き要素を検査する。
機能別の正当性試験であり、ISO 適合性や本番規模の認証ではない。
