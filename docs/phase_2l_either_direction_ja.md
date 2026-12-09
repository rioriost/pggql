# Phase 2l: 保存方向を問わない固定長 MATCH

ISO/IEC 39075:2024 §16.7・§22.3 は、`<-[e]->`（左右いずれかの有向）と
`-[e]-`（無向を含む任意方向）を区別する。有向辺のみを格納するグラフでは同じ辺に照合する。
[型付き開放グラフ](phase_2g_property_types_ja.md#型付き開放グラフ)の選別を伴わない固定長の
読取りでは、任意方向の形式だけが格納済みの無向辺にも照合する。
`MATCH` は `-[e]->`、`<-[e]-` のほか、変数束縛や
ラベルを付けない `->`、`<-`、`<->`、`-` の短縮形も受け付ける。固定長と量化の
どちらでも従来のグラフ上で混在できる。チルダを含む形式は未対応。
[Lean との比較](../formal/README.md)で方向の意味論をモデルと比較し、
[SQL 回帰試験](../test/sql/query_graph_ddl.sql)で無向辺を含む混在グラフの固定長読取りを確認する。

```sql
SELECT gql.create_graph('either_example');
SELECT gql.create_node('either_example', '{"name":"Ada"}');
SELECT gql.create_node('either_example', '{"name":"Grace"}');
SELECT gql.create_edge('either_example', '1', '2', 'KNOWS');

SELECT * FROM gql.query(
    'either_example',
    'MATCH p = (a)-[:KNOWS]-(b)
     WHERE GRAPH_ID(a) = $"start"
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

有向辺を対象とする SQL の `gql.walk` は、圧縮隣接リストを使う場合も無向辺を除外する。
Phase 2s では従来のグラフ上で[有界の量化パス](phase_2b_paths_ja.md)にも保存方向を問わない
形式を追加し、[SET／REMOVE／DELETE](phase_2e_mutations_ja.md) の照合にも使える。
型付き開放グラフは引き続き SQL からロードし、GQL の `INSERT` や量化・選別を伴う照合は未対応。
