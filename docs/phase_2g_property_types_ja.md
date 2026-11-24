# Phase 2g: 明示的なスカラープロパティ型

`gql.query` と `gql.execute` は、特定の JSONB スカラーに対する厳密な
`CAST(variable.key AS type)` に対応する。これは実験的なクエリ式であり、
スキーマ宣言、保存形式の変更、ISO GQL の CAST 適合性の表明ではない。
変換を指定しない `variable.key` は引き続き JSONB を返し、既存の JSONB 等値規則を使う。

## 型と比較

| CAST の対象型 | 厳密な SQL 型 | 受け付ける非 null の JSON 値 |
| --- | --- | --- |
| `BOOLEAN` | `boolean` | `true` または `false` |
| `INTEGER` | `integer` | 符号付き32ビットの範囲に収まる整数値 |
| `BIGINT` | `bigint` | 符号付き64ビットの範囲に収まる整数値 |
| `DECIMAL` | `numeric` | PostgreSQL の数値精度の範囲に収まる JSON 数値。型修飾子なし |
| `STRING` | `text` | JSON の引用符を取り除いた文字列 |

`CAST` と対象型名は大文字小文字を区別しない。プロパティの欠落と JSON null は
SQL NULL となる。JSON 文字列 `"null"` は文字列であり、null ではない。
数値・文字列・真偽値を暗黙に相互変換しない。配列とオブジェクトはスカラーではない。
JSON 型の不一致は `42804`、小数からの整数変換は `22023`、整数の桁あふれは `22003` とする。
例えば `1.0` は INTEGER に変換できるが、`1.5` や `"1"` は変換できず、丸めも行わない。
精度・位取りの指定、ドメイン、異なる SQL 結果型は受け付けない。

WHERE の右辺はスカラーリテラルか名前付き JSONB パラメーターとし、左辺と同じ規則で
変換する。5型すべてで `=` と `<>`、INTEGER／BIGINT／DECIMAL ではさらに
`<`、`<=`、`>`、`>=` を使用できる。null との比較は引き続き unknown とする。
文字列比較は PostgreSQL の照合順序に従い、RETURN DISTINCT は射影後の SQL 値を比較する。

例えば [Phase 2a の環境](phase_2a_query_ja.md)を作成した後、以下を実行できる。

```sql
SELECT gql.set_properties('query_example', '1', '{"name":"Ada","age":36}');

SELECT *
FROM gql.query(
    'query_example',
    'MATCH (n) WHERE CAST(n.age AS INTEGER) >= $min
     RETURN GRAPH_ID(n), CAST(n.name AS STRING), CAST(n.age AS INTEGER)',
    '{"min":30}'
) AS t(id gql.graphid, name text, age integer);
```

## 対応範囲と評価

- **RETURN:** 固定長と[有界の量化パス](phase_2b_paths_ja.md)で束縛した、途中の名前付きノードや
  固定エッジを含む単一のノード・エッジに対応する。量化パスの読取りでは、パスを選択し
  WHERE 節を満たした結果だけを `DISTINCT` の前に変換する。グループ変数はリストであり、
  単一要素のプロパティは参照できない。[更新／削除](phase_2e_mutations_ja.md) と
  [INSERT](phase_2f_insert_ja.md) の返却イメージも、既存の対応範囲内で変換できる。
- **WHERE:** ノード更新を含め、単一ノードパターンに対応する。
  照合全体の可視性を確認する前に型エラーを発生させないため、
  エッジを含む照合や複数パターンでの CAST 条件は拒否する。
  可視ノードに対する論理条件の評価順は SQL が保証しないため、別の条件による短絡評価に依存しないこと。
- **書込み:** SET の右辺とパターン INSERT のプロパティマップでは、量化照合を含め、
  参照できる MATCH プロパティに CAST を使える。参照範囲は変わらず、結果は JSONB スカラーとして
  保存する。コピー元が欠落または null なら、SET ではキーを削除し、INSERT では省略する。
  CAST を代入先には使えない。変換エラーは書込み文全体を取り消す。
  保存する JSONB プロパティも検証するには
  [Phase 2i の制約](phase_2i_property_constraints_ja.md)を宣言する。

SQL 式では修飾済みの非 leakproof 変換関数を使う。量化パスの読取りでは、列挙でも自動 BFS でも
照合後に同じ変換規則を適用する。任意の SQL 型や式は受け付けない。
呼出し元 ACL、RLS、Snapshot、資源上限は維持する。CAST の使用は索引利用を保証しない。
`query_property_types` は厳密な型、数値境界、不正値、TOAST 文字列、パス選択と WHERE の後の変換、
RLS、書込みの rollback を扱う。`query_shortest` は BFS を必要とする探索状態数の上限で型付き射影を検査する。
`storage_query_mutations` は並行更新時の CAST 条件の再評価と、待機後の対象行から取得した値の変換を検査する。
GQL のスキーマ DDL や専用の保存形式・索引は別の課題とする。
