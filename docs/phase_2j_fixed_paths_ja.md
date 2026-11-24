# Phase 2j: 固定長の複数ホップ MATCH

`gql.query` は最大8個の有向エッジを連ねた1本の固定長パスに照合できる。
エッジごとに向きと任意のラベルを指定でき、各位置でラベル条件や名前付き／匿名の
ノード・エッジを使える。途中の変数も参照できる。保存形式は変更しない。
[Phase 2k](phase_2k_connected_patterns_ja.md) では同じ `MATCH` に複数の固定長パターンを指定できる。
[Phase 2l](phase_2l_either_direction_ja.md) では保存方向を問わないエッジ項にも対応する。

```sql
SELECT gql.create_graph('fixed_example');
SELECT gql.create_node('fixed_example', '{"name":"Ada"}');
SELECT gql.create_node('fixed_example', '{"name":"Engine"}');
SELECT gql.create_node('fixed_example', '{"name":"Grace"}');
SELECT gql.create_edge('fixed_example', '1', '2', 'MEMBER');
SELECT gql.create_edge('fixed_example', '3', '2', 'LEADS');

SELECT * FROM gql.query(
    'fixed_example',
    'MATCH p = ACYCLIC (person)-[:MEMBER]->(team)<-[lead:LEADS]-(manager)
     WHERE GRAPH_ID(person) = $start
     RETURN team.name, manager.name, LABEL(lead), NODE_IDS(p), EDGE_IDS(p)',
    '{"start":1}'
) AS q(team jsonb, manager jsonb, role_label text, nodes gql.graphid[], edges gql.graphid[]);
```

この例のノード ID は `{1,2,3}`、エッジ ID は `{4,5}` となる。
保存されたエッジの向きにかかわらず、パスは構文の左から右の順で返す。
`PATH_LENGTH`、`NODE_IDS`、`EDGE_IDS` は、同じ要素の再訪も含めて各位置を表す。
同じノード変数またはエッジ変数を再利用した場合は同じ要素を指し、各位置のラベル・
接続条件をすべて満たす必要がある。別名や匿名であるだけでは異なる要素を要求しない。
並行エッジは別々の照合となり、`RETURN DISTINCT` は同じ射影結果をまとめる。

固定長パスでも有界量化パスと同じモードを使える。

| モード | パス内の再訪 |
| --- | --- |
| `WALK` | ノード・エッジともに再訪可。固定長パスでの省略時と同じ。 |
| `TRAIL` | 探索方向にかかわらずエッジ ID の再訪は不可。ノードは再訪可。 |
| `SIMPLE` | 始点と終点が同一の場合を除き、ノード ID の再訪は不可。 |
| `ACYCLIC` | 始点・終点を含め、ノード ID の再訪は不可。 |

`MATCH p = TRAIL (...)` と従来の `MATCH TRAIL p = (...)` の両方を使える。
カンマ区切りの `MATCH` では、パスモードは指定したパスだけに適用する。
パスをまたいでエッジを一意にするには[照合モード](phase_2k_connected_patterns_ja.md)
`DIFFERENT EDGES` を使う。書込みの入力となる固定長 `MATCH` にも適用するが、
`INSERT` の作成パターンには適用しない。

パターンは正本のノード表・エッジ表へのパラメーター付き内部結合に変換する。
途中や匿名の要素を含め、呼出し元の RLS と文 Snapshot で全要素が可視であることを要求する。
既存の `WHERE` 比較は任意の束縛変数を参照できる。厳密なプロパティ変換は `RETURN` では
使えるが、エッジを含むパターンの `WHERE` では使えない。

固定長パスでは `max_rows` を最終結果の返却行数に適用するが、中間結合の作業量は
制限しない。`max_states` は量化パスの探索だけが対象。固定長の読取りパターン1つには
[最短 selector](phase_2d_shortest_ja.md)を指定でき、同じ長さの候補から `WHERE` 節の前に選択する。
量化エッジと混在する場合は[量化パスの参照計画](phase_2b_paths_ja.md#固定長と量化の混在)
を使う。[固定長パスによる更新](phase_2e_mutations_ja.md)では、この照合で
対象変数を1つ選び、対象要素を最大1回ずつ更新できる。
グラフ専用の演算子や最適化の保証は追加しない。
