# Phase 2n: 圧縮隣接 Chunk を使う実験的な Expand

`gql.query` の有界量化パスは通常、始点または終点で正本のエッジ表を結合する。
[自動選択への移行期間](phase_2d_shortest_ja.md#旧設定からの移行)は、非推奨の
`pg_gql.enable_chunk_expand = on` を指定すると、適格な読取りでは引き続き
`chunk-v2` の Base Chunk と Delta から候補を列挙できる。

```sql
BEGIN;
SET LOCAL pg_gql.enable_chunk_expand = on;
SELECT * FROM gql.query(
    'people',
    'MATCH TRAIL p = (a)-[:KNOWS]->{1,3}(b)
     WHERE GRAPH_ID(a) = $"start"
     RETURN GRAPH_ID(b), EDGE_IDS(p)',
    '{"start":1}'
) AS q(id gql.graphid, edges gql.graphid[]);
COMMIT;
```

利用条件は `gql.walk` と同じで、グラフの所有権と対象表の SELECT 権限があり、
対象表で行のフィルタリングが適用されていないこと。条件を満たさない場合は
正本エッジを結合する経路を使う。非所有者や、`FORCE ROW LEVEL SECURITY` が
効く所有者を含め RLS の適用を受ける呼出し元は、`gql.query` で非公開隣接データを
読まない。PostgreSQL の権限検査と `row_security=off` の動作は維持する。
固定長照合、0ホップだけのパターン、書込みは設定の影響を受けない。

Phase 2q 以降、`gql.query` は近傍ごとに `EXISTS` を使い、正本エッジの ID と
反対側の端点が Base または有効な Delta の候補にあることを確認する。展開元と
展開先のノード、エッジのラベルは引き続き正本テーブルで照合する。両層に同じ
候補があってもエッジは重複せず、削除済みエッジの候補も一致しない。これにより
候補を別途ソートせずに半結合で照合できる。実際の計画は PostgreSQL が選ぶ。

[保存方向を問わないエッジ項](phase_2b_paths_ja.md)では入・出方向の近傍を別々に
照合し、入方向の枝から自己ループを除く。両方の枝とも通常の PostgreSQL の走査で、
同じ文 Snapshot と通常の MVCC／SSI を使う。SECURITY DEFINER、バッファの直接読取り、
新たな保存形式は導入しない。
`gql.walk` の展開実装は変更していない。

パスモード、ラベル条件、最短経路の選択規則、状態数・出力の上限は正本を使う
prefix 列挙と同じで、幅優先探索の計数は使わない。
`ANY SHORTEST` が選ぶ同長経路は変わり得る。状態数上限は隣接候補の検査件数を
制限しない。高次数ノードでは引き続き追加の処理や spill が発生し得る。
[`make bench-expand`](phase_2o_expand_benchmark_ja.md) で両経路を比較測定できる。
性能の保証やコストに基づく自動選択は行わない。
