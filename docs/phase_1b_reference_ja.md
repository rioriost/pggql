# Phase 1b: トランザクショナルな SQL 参照モデル

**状態:** テスト専用の heap 比較基準と SQL／分離制御／復旧試験基盤を用意。
この fixture 自体は `CREATE EXTENSION pg_gql` のインストール対象ではない。
拡張は現在、別の [native-v1 ストレージ](phase_1_storage_ja.md)も提供する。

[レビュー](design_review_ja.md)に従い、独自 Table AM や隣接ストアの前に
正しさの参照モデルを用意する。`test/reference/graph.sql` は通常の PostgreSQL の
heap relation、B-tree、外部キー、view、PL/pgSQL で実装する。
目標の物理格納形式ではなく、拡張インストールにも含めない。

## 参照モデルの契約

| 項目 | 参照モデルの動作 |
| --- | --- |
| グラフ識別 | 明示指定する正の bigint キーと、一意かつ空でないグラフ名 |
| 要素識別 | `(graph_id, gql.graphid)` をノード・エッジを通して一意にする |
| 所属 | すべての要素が存在するグラフを参照する |
| 端点 | 両端点をエッジと同じグラフのノードに限定する |
| ID 変更 | 要素のグラフ、ID、端点の変更を拒否する |
| ノード削除 | 参照するエッジがある間は `RESTRICT` |
| グラフ削除 | 要素を明示削除するまでは `RESTRICT` |
| トポロジー | 自己ループ、有向エッジ、異なる ID を持つ多重エッジ |
| 属性 | 非 NULL の JSONB オブジェクト。GQL ではなく SQL／JSONB の意味論 |
| トランザクション | PostgreSQL heap の MVCC、外部キーロック、SQL の SSI |

`gql_reference.elements` の行を要素の正本とする。
更新可能な `nodes`／`edges` view は端点の有無で行を区別する。
生成列の nullable な `node_id` キーをノード行にだけ設定し、
端点外部キーはこのキーを参照する。
これにより、別の ID 台帳を置かず、端点のノード限定とグラフ内の要素 ID 一意性を守る。
方向別の B-tree は正本行の索引であり、独立した MVCC ストアではない。

この簡潔な表現は比較基準のための便宜であり、
目標の専用ノード／エッジ Table AM を置き換える決定ではない。
ID はテストが明示指定し、採番、自動 cascade、ID 再利用方針、
公開更新 API は実装しない。
通常の管理者 DDL を本番グラフのライフサイクルとして制限するものでもない。
外部キー競合と serialization error は、黙って再試行せず呼出元に返す。

## 探索の比較基準

`gql_reference.walk(graph_id, start_id, max_hops, direction)` は、
長さゼロから指定上限までの各有向 walk を `(depth, node_id, edge_ids)` で返す。
参照モデルは上限 `0..3`、方向 `out`／`in` のみを明示的に受け付け、
不正値や NULL は結果を黙って切り詰めずエラーにする。
ゼロ以下のグラフキーも無効。

ゼロホップ行は、そのグラフに開始ノードが存在するときだけ返す。
エッジ ID を開始ノードにはできない。
多重エッジは Edge ID のパスで区別する。
ノード・エッジの再訪を許し、自己ループも1ステップとする。
ホップ上限により閉路があっても有限になる。
暗黙の順序はなく、比較時は深さと Edge ID パスでソートする。
これは明示した**有界 walk の参照意味論**であり、
ISO GQL 適合性や、将来のパスモード・最短経路・無制限クエリの決定ではない。

## 利用方法

新しい `make psql` セッション内で実行する。

```sql
CREATE EXTENSION pg_gql;
\i test/reference/graph.sql

INSERT INTO gql_reference.graphs VALUES (1, 'example');
INSERT INTO gql_reference.nodes (graph_id, id) VALUES (1, '1'), (1, '2');
INSERT INTO gql_reference.edges (graph_id, id, source, target, label)
VALUES (1, '10', '1', '2', 'LINK');

SELECT depth, node_id, edge_ids
FROM gql_reference.walk(1, '1', 3) ORDER BY depth, edge_ids;
```

スキーマは使い捨てのテスト DB 内だけに作られる。
拡張所有のカタログでも、アプリケーションの認可境界でもない。

## 検証基盤

| 試験 | 対象 |
| --- | --- |
| `reference` SQL 回帰試験 | 出／入方向、並列・自己ループ・閉路パス、グラフ分離、不正端点・ID 変更、RESTRICT 削除、SAVEPOINT と全体 rollback |
| `reference_integrity` isolation | 端点削除と挿入の並行実行、両コミット順と中止、READ COMMITTED と REPEATABLE READ |
| `reference_visibility` isolation | 自己更新、未コミット／中止された削除、READ COMMITTED の更新、新版コミットと VACUUM FREEZE をまたぐ旧 REPEATABLE READ Snapshot |
| `reference_serializable` isolation | 空の出／入方向探索後の競合挿入。どちらのコミット順でも片方を中止 |
| `test/t/001_reference.pl` TAP | immediate 停止／再起動、未コミットエッジの非表示、WAL 再生後のコミット済み出／入方向探索、全体 dump／restore、復元後の端点制約 |

isolation spec は共通 SQL と `.spec.in` のセッション／実行順序テンプレートから生成し、
全試験で同じスキーマ・探索定義を使用する。
生成 `.spec` と出力は Git の対象外とする。
TAP は PostgreSQL 付属のテストモジュールと Debian の `libipc-run-perl` を使用する。
復旧用ノードは `fsync`、full-page writes、synchronous commit を明示的に有効化し、
TCP 待受けを無効化し、試験対象トランザクションより前に checkpoint する。

`make test` で Apple Container 上の全試験を実行する。
例えば `make shell` 後に対象を絞る場合は以下を使用する。

```sh
sh tools/test-container.sh make -f Makefile.pgxs installcheck REGRESS=reference ISOLATION= TAP_TESTS=
sh tools/test-container.sh make -f Makefile.pgxs installcheck REGRESS= TAP_TESTS=
sh tools/test-container.sh make -f Makefile.pgxs installcheck REGRESS= ISOLATION=
```

TAP が意図的にクラッシュさせるのは自身の使い捨てクラスタのみ。
Container サービスを停止せず、ホストの DB ディレクトリに触れず、本番 DB も対象にしない。
失敗時は非ゼロで終了し、SQL／isolation の差分と TAP ログの末尾を表示する。

## 未解決のゲート

今回の成果は、SQL の期待結果と再現可能なテスト基盤の確立である。
将来の Table AM、Custom Scan、Compaction プロトコル、
Custom WAL の正しさを証明したわけではない。
特に SQL の Predicate Lock は、隣接関係の直接読取りへ自動継承されない。

新しい物理ストレージ形式には引き続き R1〜R6 のゲートを適用する。
R4 には具体的な**参照モデル上の** ID／削除契約と競合試験を用意した。
別の [native-v1 実装](phase_1_storage_ja.md)では採番、カタログ／ACL／RLS／DDL 方針、
有界隣接関係／Compaction、型付き SQL API、資源上限、その形式自身の PITR／物理バックアップ／
レプリケーション試験を提供するが、参照モデルだけで実証したものではない。
独自の複数ページ公開、GQL 意味論、性能閾値はこの参照モデルの範囲外とする。
