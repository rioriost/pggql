# Phase 2a: 実験的な GQL 読取りフロントエンド

**状態:** Phase 2 の最初の実装単位であり、GQL エンジンの完成や ISO GQL 適合性の表明ではない。
以下の機能表を実行可能なサブセットの契約とする。
[Phase 1 の保存基盤](phase_1_storage_ja.md)を使う。
本ページは基盤部分を記述する。[Phase 2b](phase_2b_paths_ja.md)で、
有界の量化パスによる端点照合と、省略可能な `max_states` 引数を追加した。
[Phase 2c](phase_2c_path_metadata_ja.md) では名前付きパスと、型付きの長さ／ID 情報を追加した。
[Phase 2d](phase_2d_shortest_ja.md) では有界の端点対ごとの ALL／ANY SHORTEST 選択を追加した。
[Phase 2e](phase_2e_mutations_ja.md) では別の VOLATILE `gql.execute` により
SET／REMOVE／DELETE を追加したが、本読取り API は STABLE・読取り専用を維持する。
[Phase 2g](phase_2g_property_types_ja.md) では明示的なスカラープロパティ変換と、
ノード単体の照合での数値範囲条件を追加した。
[Phase 2h](phase_2h_node_labels_ja.md) ではネイティブなノードラベルとラベル照合を追加した。
[Phase 2j](phase_2j_fixed_paths_ja.md) では最大8個の有向エッジからなる固定長パスを追加した。
[Phase 2k](phase_2k_connected_patterns_ja.md) では同じ合計8エッジの範囲内で、
最大4個の固定長パターンを組み合わせられる。
[Phase 2l](phase_2l_either_direction_ja.md) では固定長の読取りに `-[e]-` を追加した。
[Phase 2m](phase_2m_boolean_where_ja.md) では論理条件と NULL 判定を追加した。
[Phase 2n](phase_2n_chunk_expand_ja.md) では条件を満たす量化パスの読取りに、
圧縮隣接データを使う経路を追加した。既定では使わない。

## SQL API

```sql
gql.query(
    graph text,
    query text,
    parameters jsonb DEFAULT '{}',
    max_rows integer DEFAULT 100000,
    max_states integer DEFAULT 100000
) RETURNS SETOF record
```

全引数は非 NULL。明示的な SQL 列定義リストを指定し、射影と列数・正確な型を一致させる。
SQL の列名は GQL の `AS` alias と異なってよい。
関数は STABLE、PARALLEL UNSAFE、SECURITY INVOKER とし、
同じ文の別の関数がグラフを変更した場合も、外側の文の Snapshot を使う。

```sql
CREATE EXTENSION pg_gql;
SELECT gql.create_graph('query_example');
SELECT gql.create_node('query_example', '{"name":"Ada"}');
SELECT gql.create_node('query_example', '{"name":"Grace"}');
SELECT gql.create_edge('query_example', '1', '2', 'KNOWS');

SELECT *
FROM gql.query(
    'query_example',
    'MATCH (a)-[e:KNOWS]->(b)
     WHERE GRAPH_ID(a) = $start
     RETURN GRAPH_ID(e) AS edge_id, b.name AS name',
    '{"start":1}'
) AS q(edge_id gql.graphid, name jsonb);
```

`GRAPH_ID` と `LABEL` は**このサブセット固有の橋渡し関数**であり、
ISO 適合性の表明ではない。
`GRAPH_ID(variable)` はグラフ内の `gql.graphid` を返し、
別グラフの同じ ID は引き続き異なる要素を表す。
`LABEL(edge)` は保存した text ラベルを返す。
`variable.key` は `id` や `label` というキーも含め、必ず JSONB プロパティを参照し、
要素の組込みフィールドとは解釈しない。変換を指定しないプロパティ射影は JSONB であり、
スキーマで型付けされた GQL 値ではない。

## 要素識別子

`ELEMENT_ID(variable)`（`G100`）は、束縛された単一ノードまたはエッジの識別子を
SQL の `text` として返す。引数は要素変数の参照に限り、プロパティや任意の式は指定できない。
識別子の書式には依存せず、異なるグラフの識別子は比較しない。
例えば、取得済みの識別子を文字列パラメーターとして `WHERE ELEMENT_ID(n) = $id` に渡せる。
数値の `GRAPH_ID` API は変更しない。

- `RETURN`、パターン内の述語、および句の `WHERE` で使える。既存の述語の規則に従い、
  `=`、`<>`、NULL 検査を指定できる。等値・不等値比較の相手は文字列リテラル、
  JSON 文字列パラメーター、または他の `text` 式。`text` の大小比較には対応しない。
- `GROUP BY` や `ORDER BY` のキー、縦方向の `COUNT`、`MIN`、`MAX` の入力にでき、
  `DISTINCT` も使える。数値を必要とする `SUM` や `AVG` の入力にはできない。
  GQL 内の比較や並べ替えはバイト単位の照合順序 `C` を使い、`GRAPH_ID` の数値順とは異なる。
- 量化パターンでは、単一の端点や固定長項を引数にできる。量化エッジや反復本体の変数は、
  ホップや反復を検査する述語の中では単一要素を指すが、その外ではグループ変数になる。
  結果では `ELEMENT_ID` をグループの各要素に適用し、横方向の集約にも渡せる。
  パスは指定できない。

同じスカラー値を、既存の束縛範囲の制限のもとで[SET と更新結果](phase_2e_mutations_ja.md#プロパティと返却イメージ)、
[INSERT のプロパティ値と結果](phase_2f_insert_ja.md#構文)にも使える。

## 単一のグラフ要素値

`RETURN n` または `RETURN e` は、束縛された単一のノードまたは
エッジを返す。固定長・量化の読み取りに対応し、量化パターンの単一の端点や
固定長エッジ項も射影できる。結果の列リストには正確な SQL 複合型を指定する。

```sql
SELECT (q.edge).id, (q.edge).source, (q.edge).properties, (q.target).labels
FROM gql.query('social', 'MATCH (a)-[e:KNOWS]->(b) RETURN e, b')
     AS q(edge gql.edge_value, target gql.node_value);
```

| SQL 型 | フィールド（定義順） |
| --- | --- |
| `gql.node_value` | `id gql.graphid`、`graph text`、`labels text[]`、`properties jsonb` |
| `gql.edge_value` | `id gql.graphid`、`graph text`、`source gql.graphid`、`target gql.graphid`、`label text`、`properties jsonb` |

`graph` はクエリ実行時のグラフのスキーマ名で、ID の有効範囲はそのグラフ内。
パターンの走査方向によらず、エッジの端点 ID は**保存時の方向**で返す。
プロパティには明示的な JSON null を含む JSONB オブジェクト全体が入る。
値は実行者から見える照合結果のスナップショットで、後から読み直す参照ではない。
内部ストレージ列は含まず、エッジ両端の行可視性を含め、グラフの権限や RLS を迂回しない。

変数やその `RETURN` 別名をキーにすると、暗黙のグループ化の場合と同様に
要素の同一性でまとめる。`COUNT(n)` と `COUNT(DISTINCT n)` は引き続き ID で数える。
`RETURN DISTINCT` は通常どおり出力行の重複を除く。末尾の `ORDER BY` で射影した
要素やその別名を指定すると、グラフ内の数値 ID 順で並べる。要素を射影せずに
この順序を使う場合は `GRAPH_ID(n)` を指定する。`MATCH` のオペランドや一般の式に
要素値を使うことはできない。`gql.execute` の [`INSERT`](phase_2f_insert_ja.md#可視性権限原子性) と
[`SET`／`REMOVE`／`DELETE`](phase_2e_mutations_ja.md) でも、従来の束縛範囲の制限内で
単一要素を射影できる。[`INSERT`](phase_2f_insert_ja.md#可視性権限原子性) では、
MATCH のパスと作成パスの型付き射影、MATCH のグループに対する `GROUP_ELEMENTS` も使える。
グループ変数を単体で射影すると、引き続き順序付きの `gql.graphid[]` を返す。

## 対応機能表

この表は Phase 2a の基盤を示す。後から追加した機能は
[現行の機能・試験対応表](phase_2_features_ja.md)を参照。

| 機能 | 実装する動作 |
| --- | --- |
| ノード照合 | 名前付き／匿名の1ノード: `MATCH (n)` または `MATCH ()` |
| 固定長パス | 括弧付きの有向1エッジだけ: `(a)-[e]->(b)` または `(a)<-[e]-(b)` |
| パターンのラベル | `[e:KNOWS]`、`[:KNOWS\|FOLLOWS]` など、ノード・エッジの[ラベル式](phase_2h_node_labels_ja.md) |
| ノード変数の再利用 | `(n)-[e]->(n)` は自己ループだけに照合 |
| フィルター | `WHERE expression = value` または `<>`、連結は `AND` のみ |
| 式 | `variable.key`、`GRAPH_ID(variable)`、`LABEL(edge)` |
| 値 | 単引用符文字列、負号を許す JSON 形式の数値、TRUE／FALSE／NULL、`$name` |
| 射影 | `RETURN [DISTINCT] expression [AS alias]`、カンマ区切り |
| 重複 | 多重集合。並行エッジは別の照合とし、射影行の DISTINCT 指定時だけ重複排除 |
| 順序 | 基盤部分では未規定。[結果のページング](#結果のページング)を参照 |
| 欠落／null プロパティ | キー欠落と明示的 JSON null は、どちらも SQL NULL に射影 |
| null との比較 | SQL の unknown とし、`=` も `<>` もその行を選択しない |

キーワードと橋渡し関数名は大文字小文字を区別しない。
区切りなしの識別子とパラメーター名は、大文字小文字を区別する63バイト以下の ASCII 名とする。
ノードやエッジのラベルとプロパティキーに限り、
`` MATCH (n:`Cost center`) RETURN n.`employee count` `` のようにバッククォートで囲むこともできる。
復号後の名前は大文字小文字を区別し、DB のエンコーディングで1〜63バイトとする。
名前に含まれるバッククォートは二重化し、バックスラッシュ・改行・復帰には
それぞれ `\\`・`\n`・`\r` を使う。`INSERT` のラベルとプロパティマップや、
`SET` と `REMOVE` のプロパティ式でも同じ表記を使える。

単引用符で囲む文字列リテラルには DB のエンコーディングで表現できる文字を使え、
単引用符を二重化してエスケープする。文字列リテラルのバックスラッシュはそのまま扱う。
末尾のセミコロンは1つだけ許す。

基盤部分の対象外: 量化パス（Phase 2b）、名前付きパス情報（Phase 2c）、
ノードラベル（Phase 2h）、固定長の複数ホップ（Phase 2j）、複数の固定長パターン（Phase 2k）、
保存方向を問わない固定長エッジ項（Phase 2l）、WHERE の論理条件（Phase 2m）。
未対応: 無向エッジの保存、省略形のパス、
スキーマで型付けした GQL プロパティ、算術、
コメント、上記以外の区切り付き識別子、SQL/PGQ。
未対応／不正な入力はエラーとし、未解析の文字列を SQL として実行しない。

## グループ化と集約

固定長・量化の `gql.query` では、`RETURN` の射影リストの後、並べ替えや
ページングの前に `GROUP BY` を指定できる。キーには単一ノード・エッジの変数、射影の有無を問わず
`MATCH` の束縛を参照する対応済みの値式、または `RETURN` の `AS` 別名を使える。
縦方向の集約以外の射影はすべてキーでカバーする。ノード・エッジの変数を直接指定すると
`GRAPH_ID` でまとめ、その要素のプロパティやラベルなどのスカラー射影もカバーする。
同名の束縛と `AS` 別名があれば別名を優先する。要素の射影に付けた別名も同一性でまとめる。
グループ変数は順序付き ID 配列で比較する。名前付きパス `p` や `ELEMENTS(p)` は、
射影の有無を問わず、順序付きのノード・エッジ ID でまとめる。`NODES(p)` と `EDGES(p)` は
それぞれ該当する要素列の順序付き ID でまとめる。いずれも `RETURN` の別名を使える。
キーは `RETURN` の列数制限とは別に
最大64個まで指定できる。射影しないキーは照合行をグループに分けるが、出力列には
現れない。`GROUP BY` を省略し、`RETURN` または末尾の `ORDER BY` に縦方向の集約が
ある場合は、集約でない射影と横方向の集約の射影がキーになる。
`GROUP BY ()` やキーがない縦方向の集約は入力が空でも
全体で1グループになる。キーを指定した場合は、入力が空なら結果も空になる。

```gql
MATCH (a)-[e:KNOWS]->(b)
RETURN GRAPH_ID(b) AS target, COUNT(*) AS visits, SUM(CAST(e.weight AS INTEGER)) AS weight
GROUP BY b, a.region ORDER BY visits DESC, target
```

`COUNT(*)` は照合行を数え、`COUNT([ALL | DISTINCT] expression)` は非 NULL 値を数える。
単一ノード・エッジの変数は要素 ID で比較する。`COUNT(p)` と `COUNT(ELEMENTS(p))` は
照合したパスを数え、`DISTINCT` を指定すると順序付きのパスの同一性で重複を除く。
`COUNT(DISTINCT NODES(p))` と `COUNT(DISTINCT EDGES(p))` はそれぞれ該当する要素列の重複を除く。
集約の入力やグループ化キーだけに使う場合、ノードやエッジのスナップショットは生成しない。
件数の結果型は SQL の `bigint`。
`SUM`、`AVG`、`MIN`、`MAX` はスカラー式を受け取り、`ALL` または `DISTINCT` を指定できる。
NULL を無視し、非 NULL の入力がなければ NULL を返す。JSONB プロパティは、
対応する入力型への厳密な `CAST` が必要。

| 関数 | SQL 入力型 | SQL 結果型 |
| --- | --- | --- |
| `SUM` | `integer`、`bigint`、`numeric` | `integer` 入力では `bigint`、それ以外は `numeric` |
| `AVG` | `integer`、`bigint`、`numeric` | `numeric` |
| `MIN`、`MAX` | `integer`、`bigint`、`numeric`、`text` | 入力と同じ型 |

グループ化は PostgreSQL の値の比較規則に従い、NULL キーは同じグループにまとめる。
集約の入力とグループ化キーの厳密な型変換は、経路選択と条件適用を通過した行だけに行う。
集約は最終結果の `DISTINCT` とページングより前。量化パスでは探索を `max_states` に計上し、
条件を満たした入力は `work_mem` に応じて一時ファイルに書き出せる。
`max_rows` の対象は集約入力ではなく最終結果。

[グループや要素単位の式](phase_2b_paths_ja.md#グループ変数)の集約は横方向で、
照合ごとに評価し、暗黙にグループ化しない。`COUNT` はグループ変数自体も受け付ける。
スカラー式の型は集約の入力型に対応する必要があり、JSON プロパティをそのまま `SUM`、
`AVG`、`MIN`、`MAX` に渡す場合は `CAST` が必要。
横方向の集約結果は `GROUP BY` のキーにするか、`SUM(COUNT(e))` や
`AVG(SUM(CAST(e.weight AS DECIMAL)))` のように1段の縦方向の集約に渡せる。
`ALL`／`DISTINCT` と NULL は各段で独立して扱う。例えばゼロホップの照合では
`COUNT(e)` は0、`SUM(CAST(e.weight AS DECIMAL))` は NULL となる。
縦方向の集約同士は入れ子にできない。横方向の集約は経路選択と `WHERE` 節の後に評価する。
入力の並べ替えキーは入力ページングより前、グループ化や結果の式はその後に評価する。
[`gql.execute`](phase_2e_mutations_ja.md#更新結果のグループ化) でも、
段階的な書込みでは元の照合に対する横方向の集約を返せる。

## 結果のページング

`gql.query` では `[ORDER BY key [, ...]] [OFFSET count] [LIMIT count]` を
`MATCH` と省略可能な `WHERE` の後、`RETURN` と省略可能な `GROUP BY` の後、または
両方に独立して指定できる。

- **`RETURN` 前**: 経路選択と `WHERE` を通過した照合行を、射影・グループ化・`DISTINCT` の前に絞る。
  並べ替えキーは `MATCH` の束縛を参照する対応済みの値式とし、横方向の集約も使える。
  `RETURN` の別名と縦方向の集約は使えない。
- **`RETURN` 後**: 最終結果を絞る。並べ替えキーは射影した式か GQL の `AS` 別名とし、SQL 側の
  出力列名は使わない。`RETURN DISTINCT` がなければ、グループ化しない読取りでは `MATCH` の束縛を
  参照する値式（横方向の集約を含む）、グループ化する読取りでは射影しないグループ化キーや
  縦方向の集約も指定できる。並べ替えだけで使う縦方向の集約も暗黙のグループ化を行う。
  横方向の集約で照合行を並べ替えてもグループ化しない。

並べ替えキーは出力列に追加しない。キーごとに `ASC`／`ASCENDING` または `DESC`／`DESCENDING` と
`NULLS FIRST`／`NULLS LAST` を指定できる。既定では昇順で NULL が末尾、降順で先頭になる。
`SKIP` は `OFFSET` と同じ。
件数には符号なしの10進・16進（`0x`）・8進（`0o`）・2進（`0b`）整数リテラル、
または非負の整数値を持つ名前付き JSON 数値パラメーターを指定する。数字の区切りに `_` を使え、
最大値は `9223372036854775807`。`RETURN` 前の `LIMIT 0` は入力を空にするが、
全体を集約する `COUNT(*)` は0を返す。

```gql
MATCH (n) ORDER BY n.age DESC NULLS LAST, GRAPH_ID(n) LIMIT $size
RETURN GRAPH_ID(n) AS id ORDER BY id
```

照合件数の多い終点から順に、ID だけを返す例:

```gql
MATCH ()-[:KNOWS]->(b)
RETURN GRAPH_ID(b) AS id ORDER BY COUNT(*) DESC, id LIMIT $size
```

末尾の `ORDER BY` がなく、グループ化も `DISTINCT` も行わない場合、`RETURN` 後のページングは
入力順を引き継ぐ。順序を指定しない場合や、全キーが同順位の行のうちどれがページに入るかは未規定。
SQL の出力順を保証するには外側の `ORDER BY` が必要。
`max_rows` は最終結果が対象で、前後いずれのページングも `max_states` を迂回しない。
`RETURN` と末尾の並べ替えキーの厳密な型変換は `RETURN` に渡された行だけが対象で、
量化パスでは末尾のページングによって省略されない。

[`gql.execute`](phase_2e_mutations_ja.md#ページング) でも `MATCH` と省略可能な `WHERE` の後、
書込み句の前と、`RETURN` の後に同じページング構文を使える。末尾のページングは書込み対象を
変えない。末尾の並べ替えキーには、射影した式かその `AS` 別名を指定する。

## パラメーターと型

パラメーターは名前付きキーを持つ object とし、SQL の位置引数ではない。
参照したキーの欠落はエラー、未使用キーは許可、JSON null は SQL NULL とする。
値は文字列へ埋め込まず bind する。

| 左辺の式 | 比較値 |
| --- | --- |
| `GRAPH_ID(...)` | 9223372036854775807 までの正の整数値を表す JSON number。`1.0` は許可し、小数・桁あふれ・文字列は拒否 |
| `LABEL(...)` | JSON string。PostgreSQL の text の意味論で比較 |
| `variable.key` | JSONB 値。完全な GQL の型／比較可能性規則ではなく、PostgreSQL の JSONB 等値性で比較 |

object／array はプロパティ用パラメーターとして指定できる。
JSON の数値・文字列・真偽値を暗黙に相互変換しない。
どの比較型でも null を許す。基盤部分の結果列はそれぞれ `gql.graphid`、`text`、`jsonb` を要求する。
Phase 2c ではパス情報用の `integer` と `gql.graphid[]` を追加する。
domain や別の SQL 型に暗黙変換しない。

## コンパイル・権限・Snapshot

`src/query/parse.c` は独立した有界 scanner／parser。
`query.h` に小さなパターン／フィルター／射影 IR を定義し、
`plan.c` が変数・型を解決してから、修飾済み・パラメーター付き SQL へ下ろす。
`execute.c` がグラフと結果 descriptor を検証し、呼出し元として SPI で実行する。
SQL 断片の入力や任意の関数呼出しは受け付けない。

ノード／エッジ走査と1ホップ展開は現在、通常の SQL JOIN と PostgreSQL の
コストベースプランナを使い、適用可能な同一性／方向別／プロパティ索引を利用する。
**専用グラフ最適化器、Custom Scan、圧縮隣接関係による実行オペレータではない。**
外側の SQL プランナには materialize する不透明な関数として見え、
外側のフィルターや LIMIT は pushdown されない。選択的な条件は GQL WHERE に指定する。

既存の ACL／形式／layout 検査を適用し、ノードだけの照合でも、
schema USAGE と `_graph`、`nodes`、`edges` のテーブル SELECT を要求する。
すべてのエッジ照合で匿名端点を含め可視端点を JOIN し、
ノードとエッジの RLS をともに適用する。固定長照合では非公開隣接関係を読まない。
FORCE／BYPASSRLS と `row_security=off` は PostgreSQL の意味論を維持する。
コンパイル／計画は呼出しごとに実行し、ロールを跨いだ、
または古い ACL／ポリシー／schema に基づくプランキャッシュを持たない。
RLS の性能トレードオフは引き続き明示する。

## 資源・エラー契約

| 上限 | 動作 |
| --- | --- |
| クエリ | detoast 前の検査で最大65536バイト |
| パラメーターマップ | varlena ヘッダーを除く非圧縮 JSONB payload で最大1048576バイト |
| 射影／フィルター数 | 最大64列、32比較 |
| 出力 | `max_rows` は1〜1000000。GQL のページング後に追加の1行を検出すると `54000`。黙って切り捨てない |
| Materialize | SPI は最大128行ずつ取得し、結果 tuplestore は `work_mem` に従って spill |

SQL が消費する前に結果全体を materialize する。
バッチが制限するのは行数であり、datum のバイト数、物理 I/O、応答時間ではない。
PostgreSQL の datum／割当て、temporary file、メモリー、`statement_timeout` の制限も適用する。
外側の SQL LIMIT で行数上限を迂回できない。ロック待ちと実行は取消し可能とし、
エラー／子トランザクションの後始末は通常の PostgreSQL に従う。

構文エラーは `42601`、未対応機能は原則 `0A000`、
未定義変数は `42703`、ノード／エッジの変数衝突は `42712`、
型／形状不一致は `42804`、パラメーター欠落／不正は `22023`、
数値桁あふれは `22003`、NULL 引数は `22004`、明示的な資源上限は `54000`。
PostgreSQL 本来の ACL／RLS、取消し、temporary file エラーはそのまま伝える。

受け入れ試験は、方向、並行エッジ／自己ループ、パラメーター、null、
結果型、入力による SQL の注入拒否、正確なクエリ長／個数／行数境界、
cursor のバッチ、実際の spill、資源エラー後の後始末、
invoker ACL／RLS、外側の文の可視性、READ COMMITTED、
VACUUM を跨ぐ古い Snapshot を扱う。
TAP ではロック待ちの取消し／再利用と logical WAL レベルでの TOAST 属性読取りも扱う。
機能別の受け入れであり、ISO 認証、本番規模の実証、Phase 2 全体の完了ではない。
