# Phase 2k: 固定長 MATCH パターンの組合せ

直接 `gql.query` の作業グラフの非選択読取りでは、固定長パターン・記述上のエッジ項ともに
`MATCH`／`OPTIONAL MATCH` の全句で最大128個、1パスにつき64エッジ項まで。
`gql.request` はカンマ区切り・連続する句のどちらでもこの合計を超えられる。
[幅広い固定長照合の計画](phase_2j_fixed_paths_ja.md) では、要求の照合で複数パターンに
分かれたエッジ項も、ノードだけのパターンも計画幅に含める。
公開要求ではスコープごとに束縛を配列に保持し、`EXISTS` が外側から継承したスロットは
内部のスロットを消費しない。直接 SQL は従来どおり継承分も含めて最大552スロット。
量化・経路選択を含む照合、`SELECT FROM` の照合ソース、書込みは従来どおり最大4パターン、
全体で8エッジ項まで。
記述順にかかわらず、共有するノード・エッジ変数は同じ要素に
束縛する。共有変数で結び付かないパターン同士は直積を取り、条件で絞り込める。
ラベルが同じだけでは同じ要素を指すとは限らない。
[Phase 2l](phase_2l_either_direction_ja.md) では、保存方向を問わないエッジ項も利用できる。

```sql
SELECT gql.create_graph('connected_example');
SELECT gql.create_node('connected_example', '{"name":"Ada"}');
SELECT gql.create_node('connected_example', '{"name":"Engine"}');
SELECT gql.create_node('connected_example', '{"name":"Grace"}');
SELECT gql.create_node('connected_example', '{"name":"London"}');
SELECT gql.create_edge('connected_example', '1', '2', 'MEMBER');
SELECT gql.create_edge('connected_example', '3', '2', 'LEADS');
SELECT gql.create_edge('connected_example', '2', '4', 'BASED_IN');

SELECT * FROM gql.query(
    'connected_example',
    'MATCH DIFFERENT EDGES membership = (person)-[:MEMBER]->(team),
           leadership = (manager)-[:LEADS]->(team),
           (team)-[:BASED_IN]->(office)
     WHERE GRAPH_ID(person) = $"start"
     RETURN NODE_IDS(membership), NODE_IDS(leadership), office.name',
    '{"start":1}'
) AS q(member_path gql.graphid[], lead_path gql.graphid[], office jsonb);
```

この例では両方のパスで `team` がノード2を指し、ID 配列はそれぞれ `{1,2}` と
`{3,2}` になる。同じ変数は同じ要素を指し、すべての出現位置のラベル・接続条件を
満たす必要がある。名前付きパスごとに
`PATH_LENGTH`、`NODE_IDS`、`EDGE_IDS` を取得できる。順序は各パターンの左から右で、
ノードだけのパターンの長さは0、エッジ ID 配列は空になる。
パス名は `MATCH` 内で一意とし、ノード名やエッジ名と兼用できない。

`MATCH` の直後に照合モードを指定でき、照合内の全パスに適用する。

| 照合モード | 動作 |
| --- | --- |
| `DIFFERENT EDGES` | パスや探索方向をまたいでも、各エッジの出現位置は異なる保存済みエッジ ID を要求する。同じエッジ変数を再利用した場合は照合結果がない。ノードは再訪できる。 |
| `REPEATABLE ELEMENTS` | 照合全体には一意性制約を課さない。照合モードを省略した場合も同じ。 |

`DIFFERENT RELATIONSHIPS`、`DIFFERENT EDGE [BINDINGS]`、`DIFFERENT RELATIONSHIP [BINDINGS]`
は `DIFFERENT EDGES` と同義。`REPEATABLE ELEMENT [BINDINGS]` は `REPEATABLE ELEMENTS` と同義。

[パスモード](phase_2j_fixed_paths_ja.md)は引き続きパスごとに適用する。例えば
`MATCH REPEATABLE ELEMENTS TRAIL (...)` はそのパス内のエッジの再訪だけを禁止する。
照合モードは書込みの入力照合や、対応済みの量化照合にも適用する。

条件を満たす束縛の組み合わせごとに1行を返し、`RETURN DISTINCT` を指定した場合は
同じ射影結果をまとめる。正本テーブルへのパラメーター付き SQL 結合を使うため、匿名の
要素も含め、すべてのノード・エッジに呼出し元の RLS と文 Snapshot が適用される。
厳密なプロパティ変換は `RETURN` のほか、候補を選別しない固定長の読取り句の
[WHERE の複合比較・NULL 判定](phase_2a_query_ja.md#固定長-match-の-where-での複合比較)にも使える。

`max_rows` は DISTINCT 後の返却行数を制限し、中間結合の作業量は制限しない。
`max_states` は量化パスのみが対象。明示的な `ALL` は[検索接頭辞](phase_2d_shortest_ja.md)を
省略する場合と同じ。書込み入力も含め、`ANY` と最短選択をパスごとに行う。
結果は選択後に結合し、句全体の `WHERE` を適用する。`DIFFERENT EDGES` で選択対象パスがある場合は
単一パスに限る。それ以外はパス間でもエッジ重複を検査する。
パスごとの接頭辞の代わりに [`KEEP`](phase_2d_shortest_ja.md#keep-g006-g007) で共通のモードや
セレクターを指定できる。選択対象パスは[独立して評価する](phase_2m_boolean_where_ja.md#非局所インライン条件g041)。
量化を含む照合は[量化パスの組合せ](phase_2b_paths_ja.md#量化パスの組合せ)を参照。
この返却行数の規則は読取りに限る。[SET／REMOVE／DELETE](phase_2e_mutations_ja.md) は
対象要素を最大1回ずつ更新し、[INSERT の入力照合](phase_2f_insert_ja.md)には独自の束縛行数上限がある。
保存形式は変更しない。
