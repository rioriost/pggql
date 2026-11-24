# Phase 2k: 固定長 MATCH パターンの組合せ

`gql.query` は1つの `MATCH` にカンマ区切りで最大4個の固定長パターンを指定でき、
エッジ項は全体で最大8個。記述順にかかわらず、共有するノード・エッジ変数は同じ要素に
束縛する。共有変数で結び付かないパターン同士は直積を取り、条件で絞り込める。
ラベルが同じだけでは同じ要素を指すとは限らない。
[Phase 2l](phase_2l_either_direction_ja.md) では、保存方向を問わないエッジ項も
同じ合計8エッジの範囲内で利用できる。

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
     WHERE GRAPH_ID(person) = $start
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
厳密なプロパティ変換は `RETURN` で使えるが、`WHERE` では引き続き単一ノード
パターンに限る。

`max_rows` は DISTINCT 後の返却行数を制限し、中間結合の作業量は制限しない。
`max_states` は量化パスのみが対象。明示的な `ALL` は[検索接頭辞](phase_2d_shortest_ja.md)を
省略する場合と同じ。書込み入力も含め、`ANY` と最短選択をパスごとに行う。
結果を結合した後、`DIFFERENT EDGES` ではパス間のエッジ重複を除き、句全体の `WHERE` を
適用する。パス内のエッジ重複は経路選択前に除く。パスごとの接頭辞に代えて
[`KEEP`](phase_2d_shortest_ja.md#keep-g006-g007) で共通のモードや selector を指定できる。
順位付けを行うパスは、インライン条件で
[別パスの単一要素の束縛や経路情報](phase_2m_boolean_where_ja.md#非局所インライン条件g041)を参照する場合を除き、独立して選択する。
量化を含む照合は[量化パスの組合せ](phase_2b_paths_ja.md#量化パスの組合せ)を参照。
この返却行数の規則は読取りに限る。[SET／REMOVE／DELETE](phase_2e_mutations_ja.md) は
対象要素を最大1回ずつ更新し、[INSERT の入力照合](phase_2f_insert_ja.md)には独自の束縛行数上限がある。
保存形式は変更しない。
