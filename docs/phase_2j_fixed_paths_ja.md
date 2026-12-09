# Phase 2j: 固定長の複数ホップ MATCH

`gql.request` の作業グラフの非選択読取りでは、1本の固定長パスに128個を超えるエッジ項を
記述できる。直接 `gql.query` は従来どおり1パス64エッジ項まで。
経路選択・量化・書込みの上限は従来どおり。
エッジごとに向きと任意のラベルを指定でき、各位置でラベル条件や名前付き／匿名の
ノード・エッジを使える。途中の変数も参照できる。保存形式は変更しない。
固定長の要求では、各パスの開始ノードと各エッジ項を計画幅に数える。ノードだけの
複数パターンも対象になる。この合計が64を超えると、利用できる先行端点を使って新しい
走査を絞る。64エッジ項を超える1本のパスで同じエッジと同じ順序の名前付き端点を
再指定した場合、向きの検索は共有するが、パス上の出現は別々に数える。
従来の128項・128パターンを超える場合、走査を分割し、候補の段や句をまたいで束縛を
型付き配列に保持する。次の SQL 式が参照する束縛のみを別名として復元する。
局所述語は引き続き、入力から引き継いだ変数の同一性照合や `OPTIONAL MATCH` の
NULL 補完より先に評価する。[適合点検](phase_2_features_ja.md#最低適合範囲の点検242)では、
検証した高密度の要求と、異なる束縛を多数必要とする一般の場合を区別している。
これらの幅広い照合用の内部カーソルでは JIT を使わず、呼出し元の PostgreSQL の
設定は変更しない。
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
     WHERE GRAPH_ID(person) = $"start"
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
既存の `WHERE` 比較は任意の束縛変数を参照できる。厳密なプロパティ変換は `RETURN` のほか、
候補を選別しない固定長の読取り句の [WHERE の複合比較・NULL 判定](phase_2a_query_ja.md#固定長-match-の-where-での複合比較)
にも使える。

固定長パスでは `max_rows` を最終結果の返却行数に適用するが、中間結合の作業量は
制限しない。`max_states` は量化パスの探索だけが対象。固定長の読取りパターン1つには
[最短 selector](phase_2d_shortest_ja.md)を指定でき、同じ長さの候補から `WHERE` 節の前に選択する。
量化エッジと混在する場合は[量化パスの参照計画](phase_2b_paths_ja.md#固定長と量化の混在)
を使う。[固定長パスによる更新](phase_2e_mutations_ja.md)では、この照合で
対象変数を1つ選び、対象要素を最大1回ずつ更新できる。
グラフ専用の演算子や最適化の保証は追加しない。
