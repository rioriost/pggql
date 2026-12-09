# Phase 2i: ラベル別のプロパティ制約

ネイティブなノード表・エッジ表の PostgreSQL `CHECK` 制約で保存値の規則を宣言する。
`gql.property_satisfies(jsonb, regtype, bool DEFAULT false)` は
[GQL のプロパティ変換](phase_2g_property_types_ja.md)と同じ厳密なスカラー型規則を使う。
プロパティを射影・変換しない書込みも含め、GQL と直接 SQL の双方に CHECK が適用される。

```sql
SELECT gql.create_graph('rules');

ALTER TABLE rules.nodes ADD CONSTRAINT person_age
    CHECK (CASE WHEN labels @> ARRAY['Person']
                THEN gql.property_satisfies(properties->'age', 'pg_catalog.int4', true)
                ELSE true END);

ALTER TABLE rules.edges ADD CONSTRAINT link_weight
    CHECK (CASE WHEN label COLLATE pg_catalog."C" = 'LINK'
                THEN gql.property_satisfies(properties->'weight', 'pg_catalog.numeric')
                ELSE true END);

SELECT * FROM gql.execute('rules',
    'INSERT (n:Person {age: 36}) RETURN CAST(n.age AS INTEGER)') AS t(age integer);
```

この例では、`Person` ノードには符号付き32ビットの整数 `age` が必須となる。
`LINK` エッジの `weight` は省略できるが、文字列としては保存できない。
`CASE` で対象ラベルだけを検査し、他のラベルの行ではプロパティを取り出さない。
複数のラベルを持つノードは、ラベル自体の更新時も含め、適用される制約すべてを満たす必要がある。

対応する基本型は `boolean`、`integer`、`bigint`、`numeric`、`double precision`、`text`。
キー欠落（`->` が返す SQL NULL）と JSON の `null` は、任意項目のみで許可する。
JSON 文字列 `"null"` は文字列として扱う。型不一致、小数を含む整数、範囲外の数値に対し、
述語は `false` を返す。`double precision` は [`FLOAT` の変換規則](phase_2g_property_types_ja.md#型と比較)に
従い、ゼロへのアンダーフローも拒否する。CHECK 違反は `23514` で文全体を取り消す。
型または必須フラグが NULL なら `22004`、未対応の型なら `0A000` とする。
`regtype` は基本型の識別子であり、精度・桁数は指定できない。保存値を暗黙変換しない。

## 検証と権限

通常の `ADD CONSTRAINT` は `ACCESS EXCLUSIVE` ロックで既存行を走査する。
データが入ったグラフでは `ADD CONSTRAINT ... CHECK (...) NOT VALID` により全件走査を
後回しにし、新規挿入・更新には直ちに規則を適用できる。旧データを修正した後で
`ALTER TABLE rules.nodes VALIDATE CONSTRAINT person_age` を実行する。
検証は `SHARE UPDATE EXCLUSIVE` ロックで走査し、通常の DML と並行できる。
SELECT の RLS ポリシーで可視な行だけでなく、保存済みの全行が検証対象となる。
制約の削除には `ALTER TABLE ... DROP CONSTRAINT` を使う。

所有権、トランザクショナルな DDL、dump／restore は PostgreSQL 標準の仕組みに従う。
GQL は引き続き呼出し元の権限で実行し、書込み権限と RLS に加えて CHECK が適用される。
新しい閉鎖グラフでは、[インラインのグラフ型 DDL](phase_2_graph_ddl_ja.md)が
同様の制約を生成する。独立したグラフスキーマのカタログや `RETURN` での自動型付けは未対応。
`native-v2` の保存形式は変更せず、プロパティは引き続き JSONB とする。
