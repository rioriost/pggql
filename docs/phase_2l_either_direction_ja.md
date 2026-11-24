# Phase 2l: 保存方向を問わない固定長 MATCH

固定長の読取り `MATCH` で `(a)-[e]-(b)` を指定すると、保存された有向エッジを
どちら向きにも照合できる。`-[e]->` や `<-[e]-` と混在でき、カンマ区切りの
連結パターンにも使える。上限は従来どおり最大4パターン、全体で8エッジ項。
エッジの変数名とラベルは引き続き省略できる。

```sql
SELECT gql.create_graph('either_example');
SELECT gql.create_node('either_example', '{"name":"Ada"}');
SELECT gql.create_node('either_example', '{"name":"Grace"}');
SELECT gql.create_edge('either_example', '1', '2', 'KNOWS');

SELECT * FROM gql.query(
    'either_example',
    'MATCH p = (a)-[:KNOWS]-(b)
     WHERE GRAPH_ID(a) = $start
     RETURN b.name, NODE_IDS(p), EDGE_IDS(p)',
    '{"start":2}'
) AS q(neighbor jsonb, nodes gql.graphid[], edges gql.graphid[]);
```

この例ではノード2から Ada が見つかり、ノード ID は `{2,1}`、エッジ ID は `{3}`
となる。異なる端点の両方の並びがパターンを満たすとき、端点が匿名であっても、
射影に含まれなくても別々の照合となる。自己ループの向きは1通りだけ。
同じエッジ変数は同じ保存エッジを指すが、出現位置ごとに異なる向きにたどれる。
名前付きパスの情報は引き続き、構文の左から右の順で返す。

正本のエッジ表を `UNION ALL` で読み、逆向きの枝では自己ループを除く。
端点の等値結合を維持するため、PostgreSQL のプランナは既存の方向別索引を利用候補に
できる。どちらの向きでも、エッジと両端点には呼出し元の RLS と文 Snapshot が適用される。
`max_rows` が制限するのは DISTINCT 後の返却行数であり、結合の作業量ではない。

無向エッジを保存する機能は追加せず、保存形式も変更しない。
Phase 2s では[有界の量化パス](phase_2b_paths_ja.md)にも保存方向を問わない形式を追加した。
[SET／REMOVE／DELETE](phase_2e_mutations_ja.md) の照合にもこの形式を使える。
INSERT で作成するエッジには引き続き向きの指定が必要。
