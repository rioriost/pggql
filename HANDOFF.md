# pggql 作業引き継ぎ

更新: 2026-12-10。対象は PostgreSQL 18.7 および 19.0 の実装。`main`／`origin/main` の基点は `4ab8dcc`。以下の最新実装はローカルのコミットに含まれている（未プッシュのため別端末で再開するならブランチごと引き継ぐこと）。

## ここから再開

**Phase 2（ISO GQL 最低適合 `GC04`＋`GG01`・追跡対象35件・Annex D 全236機能ID）、Phase 3（外側 SQL との統合最適化・並列探索・大規模運用・Neo4j / Apache AGE 以上の性能検証）、および Phase 4（Lean 4 等価性証明の拡充・RLS 下でのネイティブ演算子／並列 CustomScan 拡張・PostgreSQL 19 対応・CI/CD／セキュリティ／リリース基盤・公式ドキュメント体系の刷新）はすべて完了。**

**最新差分（Phase 4：Lean 4 形式検証拡充・RLS 対応ネイティブ演算子／並列 CustomScan・PostgreSQL 19 対応・CI/CD／セキュリティ体制・README／ドキュメント刷新）：** (1) Lean 4 による ISO GQL 形式仕様（`formal/PggqlSpec/`）において、`MatchMode.lean`（`DIFFERENT EDGES`／`REPEATABLE ELEMENTS` のパス連結・包含・単調性）、`TypeSystem.lean`（ISO GQL 値型束・暗黙変換の反射／推移／反対称性・3値論理 Kleene 代数と ド・モルガン則）、`RewriteEquiv.lean`（固定長パターンの向き反転・述語プッシュダウン・射影可換性・双方向 BFS frontier 分割の等価性）を追加し、`sorry` ゼロでビルドおよびエンジン照合（`make test-formal`、`make test-formal-engine`）を通過した。(2) RLS 有効下でも `node_has_usable_rls_Predicates`／`edge_has_usable_rls_predicates` を満たすポリシーを `RlsCompiledExpr` としてコンパイルし、C 直接 BFS（`GqlBfsDirect`）および `CustomScan`（並列ワーカー対応の `EstimateDSMCustomScan`／`InitializeDSMCustomScan`／`InitializeWorkerCustomScan` を含む）を実行可能にした（`src/query/shortest.c`、`src/query/execute.c`、`src/query/plan.c`）。(3) PostgreSQL 19 対応として、`TupleDescAttr`・`FunctionCallInfoBaseData`・`pg_fallthrough` 互換マクロ等を整備し、`make test`（PG 18.7）および `make test-pg19`（PG 19.0）の双方で SQL 27件・分離22件・TAP 90件が警告ゼロで通過することを確認した。(4) `.github/workflows/{ci,security,release}.yml`、`SECURITY.md`、`CONTRIBUTING.md`、およびユーザー向け／開発者向けセクションを分離し競合（Apache AGE・Neo4j）以上の構成に刷新した `README.md`／`README.ja.md` を整備した。

**先行差分（Phase 3：外側 SQL 統合最適化・並列探索・大規模運用・Neo4j 5.26.33 / Apache AGE 1.8.0 を上回る探索性能の達成）：** (1) Phase 3 を ISO GQL エンジンの外側 SQL 統合最適化・並列探索・大規模運用・性能検証と定義した（`docs/postgresql_iso_gql_engine_design_{ja,en}.md`、`docs/phase_2_features_{ja,en}.md`）。(2) 外側 SQL 統合・並列実行・運用基盤として、読取り専用関数（`gql.query`、`gql.Compilation`、`gql.compile`）の `PARALLEL SAFE` 化、外部 SQL プランナー向けの行数推定補助関数 `SUPPORT gql._query_support` の実装、SPI 結果の `DestTuplestore` 直接ストリーミング（`stream_result_rows`、`stream_path_rows`）、C キャッシュ化された `gql_graph_storage_version` による SQL 照会の排除、トランザクション内の `pg_statistic` エンドポイント統計キャッシュ（`GqlEndpointStatCache`）、およびネイティブ slot のバッファピン再利用を実装した。(3) 探索・集約アルゴリズム最適化として、B-Tree 直接走査による双方向 BFS と C 直接投影（`GqlBfsDirect`、`direct_project`）、`max_hops <= 4` の有界量化パスの非再帰展開（`emit_unrolled_paths`）、2ホップ逆方向閉路結合（`emit_unrolled_reverse_cycle`）、および `gql_heap_getnext` とインライン 1 バイトラベル判定を用いた1パスネイティブ固定パターン集約（`execute_fixed_count`：`GQL_FIXED_COUNT_STAR`、`GQL_FIXED_COUNT_SHARED_LEAF`、`GQL_FIXED_COUNT_LEAF`、`GQL_FIXED_COUNT_CHAIN`）を実装した。(4) これにより `bench-shortest`、`bench-patterns`、`bench-snb`、`bench-lsqb`（`q1` 34.5 ms、`q2` 28.1 ms、`q4` 31.3 ms、`q5` 28.6 ms）、`bench-analytics`（`country_membership` 27.3 ms、`forum_replies` 29.8 ms）、`bench-transactions` の全ベンチマークスイートにおいて Neo4j 5.26.33 および Apache AGE 1.8.0 を上回る性能を確認した（`docs/engine_comparison_{ja,en}.md`）。

**最新差分（Annex D 任意機能 Wave 3 全77件 `GE01`～`GE06`・`GE08`・`GD02`～`GD04`・`GC01`・`GC02`・`GG05`・`GG10`～`GG13`・`GG20`～`GG26`・`GV50`・`GV51`・`GA01`・`GA04`・`GH01`・`GS01`～`GS16`・`GT01`～`GT03`・`GQ20`・`GQ23`・`GP01`～`GP18`・`G030`～`G033`・`G039`・`G046`・`G080`～`G082`・`GH02` の並列実装と検証、ISO GQL Annex D 全236機能IDの実装完了）：** (1) グラフ参照・副クエリ・DDL・データ変更・値型拡張（Batch I）として、グラフ参照値式 `GRAPH ...`／`CURRENT_GRAPH`／`CURRENT_PROPERTY_GRAPH`（`GE01`～`GE03`）、グラフ・結合表・スカラー副クエリ `GRAPH {...}`／`TABLE {...}`／`VALUE {...}`（`GE04`～`GE06`）、参照値比較（`GE08`）、セット／削除ラベル変更と複雑式・単純式 `DELETE`（`GD02`～`GD04`）、スキーマ作成・削除 `CREATE/DROP SCHEMA`（`GC01`、`GC02`）、グラフ複製 `AS COPY OF`（`GG05`）、閉鎖グラフ型での要素型名・抽象型・継承・無向辺型・連結辺型・オープン要素型・デフォルト値（`GG10`～`GG13`、`GG20`～`GG26`）、リスト値型とコンストラクター `LIST [...]`（`GV50`、`GV51`）、IEEE 754 浮動小数点比較（`GA01`）、汎用比較（`GA04`）、外部オブジェクト参照（`GH01`）を実装した。(2) セッション・トランザクション・手続き・変数定義拡張（Batch J）として、`SESSION SET/RESET` 各種構文（`GS01`～`GS16`）、トランザクション制御 `START TRANSACTION`／`COMMIT`／`ROLLBACK`（`GT01`～`GT03`）、`NEXT YIELD` 句（`GQ20`）、`FOR` 複数列結合表ソース（`GQ23`）、インライン・名前付き手続き呼出し `CALL`・変数スコープ `(...)`・`YIELD`・`AT` スキーマ句・値／グラフ／結合表変数定義（`GP01`～`GP18`）を実装した。(3) 経路選択・簡略パスパターン・無向辺パターン拡張（Batch K）として、経路マルチセット選択 `|+|` と経路和集合 `|`（`G030`～`G033`）、簡略パスパターン式 `-/.../->` 等（`G039`、`G080`～`G082`）、隣接頂点パターン `(a)(b)`（`G046`）、および無向辺パターン `~[e]~`／`<~[e]~`／`~[e]~>`／`~`／`<~`／`~>`（`GH02`）を実装した。これにより ISO/IEC 39075:2024＋Cor. 1:2026 Annex D の全236機能IDが `pggql` に実装され、`test/sql/query_graph_ddl.sql` の回帰試験を含め PostgreSQL 18.7 上で SQL 27件、分離22件、TAP 90件がすべて通過した。

**先行差分（Annex D 任意機能 Wave 2 約58件 `G037`・`GF07`・`GF10`・`GF11`・`GA06`・`GV01`～`GV03`・`GV05`・`GV06`・`GV08`・`GV10`・`GV11`・`GV13`～`GV16`・`GV20`・`GV25`・`GV26`・`GV35`～`GV41`・`GV45`～`GV48`・`GV55`・`GV60`・`GV61`・`GV66`～`GV68`・`GV71`・`GV72`・`GQ02`～`GQ07`・`GQ09`～`GQ11`・`GQ21`・`GQ24` の並列実装と検証）：** (1) 経路・集約拡張として、疑問符付き経路量子化子 `?`（`G037`）、リスト集約 `COLLECT_LIST`（`GF10`）、および順序集合集約 `PERCENTILE_CONT`／`PERCENTILE_DISC`（`GF11`、`gql._percentile` 補助関数と `[0.0, 1.0]` 範囲外に対する `22003` 検査を含む）を実装した。(2) 値型・リテラル・バイト列・日時・期間拡張として、符号付き・符号なし整数型（`GV01`～`GV03`、`GV05`、`GV06`、`GV08`、`GV10`、`GV11`、`GV13`～`GV16`）、拡張浮動小数点型（`GV20`、`GV25`、`GV26`）、バイト列型・`X'...'` リテラル・バイト列連結・トリム・長関数（`GV35`～`GV38`、`GF07`）、日付・時刻・日時・期間型およびリテラル（`GV39`～`GV41`）、レコード型・コンストラクター `RECORD {...}`・フィールド参照（`GV45`～`GV48`）、ならびに `IS [NOT] TYPED <value type>`／`IS [NOT] :: <value type>` 型述語（`GA06`、および対象値型 `GV55`・`GV60`・`GV61`・`GV66`～`GV68`・`GV71`・`GV72`・`GV90`）を実装した。(3) クエリ構成・句構文として、中括弧 `{...}`／丸括弧 `(...)` 付き `OPTIONAL`（`GQ21`）、`LET` 変数定義文（`GQ09`）、`FOR ... IN ... [WITH ORDINALITY|OFFSET ...]` 文（`GQ10`、`GQ11`、`GQ24`）、および複合クエリ演算子 `OTHERWISE`・`UNION [ALL|DISTINCT|MAX]`・`EXCEPT [ALL|DISTINCT]`・`INTERSECT [ALL|DISTINCT]`（`GQ02`～`GQ07`、左結合の括弧付けを含む）を実装した。`test/sql/query_graph_ddl.sql` に回帰試験を追加し、PostgreSQL 18.7 上で SQL 27件、分離22件、TAP 90件がすべて通過した。

**先行差分（Annex D 任意機能31件 `GB03`・`GL05`～`GL11`・`GV04`・`GV07`・`GV09`・`GV12`・`GV17`～`GV19`・`GV21`～`GV24`・`GV30`～`GV32`・`G110`・`G112`～`G115`・`GF12`・`GF13`・`GQ08`・`GQ19` の並列実装と検証）：** (1) 字句・リテラル拡張として、`//` 二重斜線行コメント（`GB03`）、接尾辞 `m`／`M` 付き正確数リテラル（指数なし `GL05`・指数付き `GL06`）、接尾辞 `f`／`F`／`d`／`D` 付き近似数リテラル（指数なし `GL07`・指数付き `GL08`・単精度 `GL09`・倍精度 `GL10`）、およびバックスラッシュエスケープを行わない `@'...'`・`@"..."`・`` @`...` `` リテラル／区切り識別子（`GL11`）を実装した。(2) プロパティ型・キャスト構文拡張として、`[SIGNED] INT16`／`INTEGER16`（`GV04`）、`[SIGNED] INT32`／`INTEGER32`（`GV07`）、`[SIGNED] INT(p)`／`INTEGER(p)`（`GV09`）、`[SIGNED] INT64`／`INTEGER64`（`GV12`）、`DECIMAL[(p[,s])]`／`DEC[(p[,s])]`（`GV17`）、`SMALLINT`／`[SIGNED] SMALL INTEGER`（`GV18`）、`BIGINT`／`[SIGNED] BIG INTEGER`（`GV19`）、`FLOAT32`（`GV21`）、`FLOAT(p[,s])`（`GV22`）、`REAL`／`DOUBLE [PRECISION]`（`GV23`）、`FLOAT64`（`GV24`）、明示最小・最大長 `STRING(min, max)`（`GV30`・`GV31`）、`STRING(max)`／`VARCHAR(max)`（`GV31`）、および `CHAR[(fixed)]`（`GV32`）を `CAST` とグラフ型 DDL の双方および `gql.flag` 報告に対応させた。(3) グラフ要素述語・コレクション関数・句構文として、`e IS [NOT] DIRECTED`（`G110`）、`n IS [NOT] SOURCE|DESTINATION OF e`（`G112`）、`ALL_DIFFERENT(e1, e2, ...)`（`G113`）、`SAME(e1, e2, ...)`（`G114`）、`PROPERTY_EXISTS(elem, prop)`（`G115`）、経路・経路アクセサー・リストリテラルに対する `CARDINALITY(...)`（`GF12`）と `SIZE(...)`（`GF13`）、独立した `FILTER [WHERE] <search condition>` 文（`GQ08`）、および `MATCH <graph pattern> YIELD <yield item list>` 句（`GQ19`、`RETURN *` や後続句への束縛可視性制限を含む）を実装した。`test/sql/query.sql`・`test/sql/query_property_types.sql`・`test/sql/query_graph_ddl.sql` に回帰試験を追加し、PostgreSQL 18.7 上で SQL 27件、分離22件、TAP 90件がすべて通過した。

**先行差分（追跡対象35件の100%現行範囲完了、ならびに任意機能9件 `GL01`～`GL03`・`GF05`～`GF06`・`GE07`・`GF01`～`GF03` の実装）：** (1) 最低適合プロファイル（`GC04`＋`GG01`、10領域すべて完了）および Phase 2 追跡対象35件（`G041`・`G061`・`GQ17`・`GD01` を含む 35/35 件すべて「現行範囲で完了」）に続き、Annex D の任意機能として、一般のスカラー式（`RETURN`、`WHERE`、`CASE`、算術、引数など）における16進（`0x...`、`GL01`）・8進（`0o...`、`GL02`）・2進（`0b...`、`GL03`）整数リテラル（単項符号・数字区切り `_` 対応、ならびに `gql.flag` での報告）を `src/query/parse.c` の `value()` で有効化した。(2) 複数文字トリム関数 `GF05`（`BTRIM`、`LTRIM`、`RTRIM`）および明示形トリム関数 `GF06`（`TRIM([LEADING|TRAILING|BOTH] [trim_char] FROM source)`、1文字以外のトリム文字指定に対する `22027` 検査を含む）を通常の `text` と `U+0000` を含むフレーム付き UTF-8 文字列（`gql.property_scalar`、マルチバイト UTF-8 コードポイント対応）の双方および `gql.flag` 報告に対応させた。(3) 論理 `XOR`（`GE07`、述語とスカラー式の双方、3値論理と `OR` と同順位・`AND` より低順位の優先規則）、拡張数値関数 `GF01`（`ABS`、`MOD`、`FLOOR`、`CEIL`／`CEILING`、`SQRT`）、三角関数 `GF02`（`SIN`、`COS`、`TAN`、`COT`、`SINH`、`COSH`、`TANH`、`ASIN`、`ACOS`、`ATAN`、`DEGREES`、`RADIANS`）、および対数・指数・べき乗関数 `GF03`（`LN`、`LOG`、`LOG10`、`EXP`、`POWER`）を解析・計画・実行（静的式および型付き開放グラフ／JSONB グラフのオープンプロパティ、ならびに `22012`／`2201E`／`2201F`／`22003`／`42000` 診断と `gql.flag` 報告を含む）に実装した。`test/sql/query_graph_ddl.sql` に回帰試験を追加し、PostgreSQL 18.7 上で SQL 27件、分離22件、TAP 90件がすべて通過した。

**先行差分（明示的 `GROUP BY` における `MIN`／`MAX`・混合条件式の型付けと静的 `42000` 診断、`gql.request` でのデータ変更文 `GD01` 実行と `25G03`／`00001` 診断、および `GQ17`／`G041`／`G061` の量化パス・書込み述語およびオペランド診断拡張）：** (1) 最低適合プロファイル（`GC04`＋`GG01`）において、明示的 `GROUP BY`（`GROUP BY ()` を含む）を伴う `RETURN` の複合スカラー式（`grouped_unit_scalar`）で、オープンプロパティ・混合分岐条件式・要素参照に対する `MIN`／`MAX` の動的スカラー選択と比較（`json_scalar_choice`、`scalar_builtin_family`、`known_fixed_scalar_domain`）を保持し、`MIN`／`MAX` や `CAST` オペランド内のスカラー／型なし NULL プロパティ参照元に対する静的な `42000` 診断（`check_fixed_scalar_operands`、`resolve_result_expr_internal`、`resolve_result_layout`）を追加した。(2) 任意機能 `GD01` において、JSONB グラフに対するデータ変更文（`INSERT`、`SET`、`REMOVE`、`DELETE`、先行 `MATCH` の有無を問わない）を `gql.request` から実行できるようにし、`gql.parameter[]` のフレーム文字列・型付き NULL パラメーター（`resolve_value`、`resolve_write_expr`、`emit_write_property_object`）および `SET p = $props` での非オブジェクトに対する `22023`、`FINISH`（または `RETURN` 省略）時の列なし `Result: omitted`（`00001`）と `RETURN` 時の `Result: binding table`（`00000`）／`Result: empty binding table`（`02000`）、読取り専用 SQL トランザクションでの `25G03`（`Status: error: invalid transaction state - read-only GQL-transaction`）、および後続 `NEXT` の `0A000` と作業グラフ未設定時の `42000` に対応した。(3) 任意機能 `GQ17`／`G041`／`G061` において、横方向集約の複合オペランド（`SUM(e.weight + 'bad')`）および書込み式の静的 `42000` 型検査（`resolve_compound_members`、`resolve_write_expr`）、量化パス・書込みのインラインおよび句 `WHERE` での左辺リテラル／パラメーター比較反転（`'alice' = a.name`、`$start = a.name`、`2 <= PATH_LENGTH(p)`）、単一要素の `IS [NOT] NULL` と要素間等値・不等値比較（`a <> b`）、および `gql.request` での比較不能な型に対する静的 `42000` 診断に対応した。`test/sql/query_graph_ddl.sql` に回帰試験を追加し、PostgreSQL 18.7 上で SQL 27件、分離22件、TAP 90件がすべて通過した。

**先行差分（§14.9・§14.11・§16.17・§19.3・§19.4・§20.7・§20.9・§20.11・§20.21・§22.13～§22.19 の512スカラー項超の要素選択・単位表極値・単位表集約オペランド・入れ子分割復元・遅延ソートキー・ハイブリッド `graphid` 入力・最上位要素／要素参照射影・多項 `WHERE` 述語・グループ化 `RETURN` 前ソート・述語内リテラル整数加算再生／先頭整数積畳み込み・遅延選択算術シード静的型検査・512項超 `RETURN`／`GROUP BY`／`ORDER BY` の `42000`／`0A000` 診断優先度・`batched_fixed_match`＋`select_where`）：** 固定長の `gql.request` 読取り（複数のパック済み・混在スコープをまたぐ場合を含む）において、512スカラー項を超える幅広い条件式（探索・単純 `CASE`、`COALESCE`、`NULLIF`）およびそれを引数・部分式とする単位表の集合関数・入力 `ORDER BY` ソートキー・最上位 `RETURN` 要素射影・複数テスト `WHERE` 述語を SQL 項数上限に掛けずにコンパイル・評価できるようにした。具体的には、(1) 要素を選択する幅広い条件式（共有 SQL `EXISTS`／`NOT EXISTS` ラン `sql_case_run` を含む探索 `CASE` や `GQL_PROGRAM_UNIT_IDENTITY` 添字評価を含む）を直接の入力 `ORDER BY` ソートキー（`lower_fixed_sort_key`）および `RETURN`／入力 `ORDER BY` 内の単位表 `MIN`／`MAX`・`COUNT` のオペランド（`resolve_result_expr_internal` の `element_id_result`）として受理し、ソートキー・同一性比較・単純 `CASE` オペランド・プロパティ取得（`(<wide_edge_coalesce>).rank`、`(COALESCE(MIN(<wide_edge_coalesce>), d1)).rank`、`(COALESCE(NULLIF(<wide_edge_coalesce>, d0), MIN(d1), MAX(COALESCE(d0, d1)), MIN(<wide_edge_coalesce>))).rank` 等）を可能にした。(2) 最上位 `RETURN`（`RETURN DISTINCT`・終端 `ORDER BY`・ノード／辺複合値および `gql.node_reference`／`gql.edge_reference` 目標列を含む）において、512スカラー項を超える要素条件式、それを引数にとる単位表 `MIN`／`MAX`（供給された要素参照パラメーター `$anchorRef`／`$stepRef` と照合済み要素束縛を混在させた狭・広双方の条件式、および `COUNT`／`SUM`／`AVG`／グループ化集約の複合オペランド内の要素参照昇格・分割済み `new_unit_scalar_input` 子式および分割済み単純 `CASE` の `scalar->reference` の要素／要素参照解決を含む）、および幅広い要素条件式と単位表 `MIN`／`MAX` アーム（`MIN(a)`、`MAX(COALESCE(b, c))`、`MIN(<wide_elem_coalesce>)` 等）や非 SQL `EXISTS` プロシージャを混在させた512項超の外側 `COALESCE`／`CASE` 要素選択式を、`resolve_result_layout`（単位表極値オペランド `target` および複合オペランド集約に対する `prepare_mixed_references`・`plan_element_selector`・`can_pack_element_selector`・`staged_result_scalar(target)`、ならびに `wide_result_error` の前に `resolve_projection_aggregates` とグループ化 `RETURN` における `expr->unit_scalar` の `0A000` 検査を実行し、`query->group_by` の事前圧縮でも静的 `42000` 検査を `54000` より先行）・`resolve_result_order`（`RETURN DISTINCT` 非射影プロパティや未解決識別子等の静的 `42000` 検査を `wide_result_error` の `54000` より先行）・`resolve_staged_scalar_inputs`（分割済み `GQL_SCALAR_SIMPLE_CASE` の `scalar->reference` に対する `GQL_USE_OPEN_SCALAR` 降格）・`resolve_result_order_columns`（終端ソートキーの `compact_return_conditionals`）・`copy_element_choice_ids`・`plan_element_identity_selector`・`plan_element_selector`・`can_pack_element_selector`・`plan_compiled_matched_scalar`（`GQL_SCALAR_SIMPLE_CASE` の `graphid` アーム序数フォールバックを `scalar_type_for_context(expr->compound, true) == INT4OID` に限定）・`plan_scalar_program`／`eval_unit_program`／`boolean_program_simple_when`／`emit_scalar_conditional`（単純 `CASE` の要素参照選択値 `GQL_BOOL_INPUT_ELEMENT_REFERENCE`・要素参照結果アーム・固定長要素極値 `graphid` 選択値の `plan_scalar_program` および分割 `scalar->reference` 対応）・`plan_hybrid_scalar`／`emit_hybrid_program`／`emit_hybrid_conditional`（ハイブリッド単純 `CASE` での `graphid`／`matched_json_choice`／要素参照選択値および `case_selector` フレーム選択値 `framed_selector` 対応）・`compile_json_scalar_program`・`can_compile_json_result`・`collect_hybrid_inputs`・`emit_hybrid_input`（`GQL_SCALAR_SIMPLE_CASE` 選択値の `emit_hybrid_identity` フォールバック、ならびに `bind_result_expression_args`・`emit_result_operand`・`emit_result_expr` での `staged_result_scalar` オペランド解決を含む）で束縛添字選択プログラム（`element_results`／`element_else`、複数パック済みスコープでは `packed_element_selector`）または要素参照フレームにコンパイルして要素複合値または要素参照を構築するようにした。(3) 幅広いスカラー条件式（`EXISTS` を含む分割評価式を含む）を引数にとる単位表の `MIN`・`MAX`・`SUM`・`AVG`・`COUNT` で `operand->wide_result_sql` を保持し（`emit_binding_scalar_reference`）、外側の `COALESCE`／`CASE` による分割評価（`split_unit_scalar_inputs`）やコンパイル済み単位表集合関数（`compiled_unit_set`）のパラメーター束縛（`bind_compound_args`／`bind_result_input_args`）・ハイブリッド同一性／JSONB 選択出力（`emit_hybrid_identity`／`emit_matched_json_choice`）に引き回した。また、512項超の非 SQL 条件式を部分式に含む `unit_scalar`／縦方向集約オペランド／`deferred_sort_key` で外側全体が分割後も512項を超える場合（または SQL 参照を伴う外側の条件式が分割済みの幅広い子式を包む場合）、`restore_unit_scalar_inputs`／`try_split_unit_scalar_inputs` で内側の合成 `new_unit_scalar_input` ノードを元の複合 AST に戻して単一の `plan_compiled_matched_scalar`／ハイブリッド木として一括コンパイルするようにし、`scalar_has_exists`・`scalar_procedures_fit`・`outline_scalar_procedures`・`resolve_result_expr_internal`・`scalar_fits_terms`・`collect_hybrid_inputs`・`emit_hybrid_plain_choice`・`emit_hybrid_identity`・`boolean_program_value` でも分割評価済みの子参照（`wide_result_sql != NULL`）、単位表集合関数を含む複合式内の `EXISTS` プロシージャ、未選択アームの `unit_row_guard` 伝播、および512項超の複合オペランドを持つ縦方向集約・`compiled_unit_set`（`graphid` 型を含む）を直接受け渡せるようにした。(4) 512スカラー項を超える幅広い外側の `CASE`／`COALESCE` が内側に要素選択の単位表 `MIN`／`MAX`（`graphid` 型）をハイブリッド入力として持つ場合、`emit_hybrid_input`／`emit_hybrid_operator` で `emit_hybrid_identity` を通じて `int8`／`gql.graphid` として受け渡すようにした。(5) 集合関数と幅広い式（`EXISTS` を含む）を組み合わせた512スカラー項超の遅延入力 `ORDER BY` ソートキーを `resolve_deferred_sort_key` で解決できるようにし（`emit_deferred_sort_key` での JSONB `matched_json_choice` 選択コンパイルおよび複数パック済みスコープ対応を含む）、`resolve_staged_scalar_inputs` で分割された子式や単純 `CASE` 選択値にも `input_sort`（`order_key`）を伝播して `EXISTS` の `query->has_result_exists` を結果段（`!input_sort`）に限定した。(6) 個々の比較テストが512項以下で `WHERE` 全体の合計が512スカラー項を超える複合述語において、要素条件式のプロパティ取得（`(<med_edge_coalesce>).rank = 3`）や要素同一性比較（`<med_elem_coalesce> = b`）を含む副テストも `resolve_predicate_internal` で `compile_matched_values`／`compile_matched_json` を有効にした `mark_boolean_program_test` へフォールバックして真偽値プログラムにコンパイルするようにし、また先頭 `ORDER BY`（`query->projections == NIL` の `emit_initial_page_sequence`）、句間 `ORDER BY`（`visible_pattern_end != 0`）、およびバッチ入力ソート（`batched_input_order`）の評価で `query->has_hybrid_result`／`query->has_result_exists` や結果段別名 `i`／`unit_row_guard` を誤って設定せず（`plan_hybrid_frame` でも `unit_row_guard == NULL` 時は `plan->exists_row_guard` にフォールバック）、先頭 `ORDER BY` 内の512項超の要素／スカラー条件式（`EXISTS` や単位表 `MIN`／`MAX` を含む）および後続のグループ化 `RETURN`（`COUNT(*)`・明示 `GROUP BY` 等）が正しく評価されるようにした（`result_stage` ガード）。さらに、`SELECT ... FROM CURRENT_GRAPH { <batched_fixed_match> } WHERE ...` のように内部の複数パック済み固定長 `MATCH` が `batched_fixed_match` となる場合にも、`resolve_test`・`packed_fixed_result_row`・`emit_select_rows`・`emit_select_where`・`plan_nested_fixed`・`plan_query` で外側の `select_where` を受理・評価できるようにした。(7) `compact_leading_integer_term`・`compact_literal_additions`・`compact_literal_concat`・`parse_scalar_expr` で320項上限を超える述語文脈（句・インライン `WHERE`・プロパティマップおよび `EXISTS` 内述語）でも先頭整数積の畳み込み、リテラル整数加算再生、および ASCII 文字列リテラル連結の畳み込みを適用し、`replay`（`arithmetic_steps != NULL`）時は `parser->nscalar_terms` に縮約分の項数を加算し、純リテラル畳み込み時は `predicate->folded_terms`（`parser->folded_predicate_terms`）を記録することで、非固定・書込み述語の320項上限（`resolve_predicate_internal`）を維持しつつ共有 `EXISTS` 計画（`collect_exists_filter_slots`）でのスロット収集を妨げないようにした（また `compact_leading_integer_term` と `compact_literal_concat` のソーススロット開始位置を `parser->cursor` として先頭の `*`／`/`／`||` をスロット外に残し、`compact_literal_concat` でも `record_exists_scalar_literal` を記録して共有 `EXISTS` 計画で畳み込み済みの積・商・和・文字列連結接尾辞を区別できるようにした）。あわせて `boolean_program_value` で `expr->arithmetic_steps != NULL`（`captured_rhs_count == 0` の `GQL_BOOL_INPUT_INTEGER_ADDITIONS` を含む）を受理して幅広い `CASE`／`WHERE`／`ORDER BY` 内のバイトコード評価に対応した（`boolean_program_value` ではすべての取り込み一次式に対する `check_arithmetic_operand` をコンパイル可否判定の前に一括実行する）。また `scan_captured_primary` では単独の `NULL` 取り込みを `computed`（`captured_lazy_rhs` 対象シード）に限定して `CHAR_LENGTH(...)` 等の非取り込みシードが末尾 `+ NULL` で `captured_lazy_rhs` に入らないようにし、`capturable_additive_leaf` でも `capturable_additive_case_leaf` と同様に要素参照パラメーター（`bound_reference`）を除外して `NULLIF(d0.rank, $r)` が取り込み算術葉として誤受理されないようにし、`capturable_additive_seed` ではリテラル整数加算再生済み接頭辞（`arithmetic_steps != NULL && captured_rhs_count == 0`）も遅延選択算術のシードとして受理した。さらに `captured_lazy_rhs` の先頭 `CASE`／`COALESCE`／`NULLIF`・複合算術シードや括弧付き符号一次式を `compile_captured_arithmetic`（`program.arithmetic_inputs != NULL`）や `boolean_program_value` でコンパイルする際、および JSONB 格納プロパティ／選択値（`matched_json_choice`）や要素束縛と要素参照（`node_reference`／`edge_reference`）を比較・条件結合・真理値判定（`collect_fixed_element_case_test` の `WHEN IS TRUE`、`boolean_program_*`、`compile_boolean_*`、`emit_scalar_comparison`、`emit_hybrid_comparison`、`can_compile_matched_json`、`can_compile_json_case_when`、`check_conditional_result_types`）する際にも `check_conditional_result_types`・`check_scalar_comparison_types`・`check_open_reference_comparison`・`check_arithmetic_operand`（`boolean_program_operator_input`・`compile_boolean_operator_input`・`compile_boolean_chain_primary`）を実行し、不適合な分岐型や比較不能な `NULLIF`／要素参照オペランド・入れ子非数値条件葉を静的に `42000` で拒否するようにした。恒久回帰（`test/sql/query_graph_ddl.sql`）に非パック済みおよび3階層パック済みスコープをまたぐ512項超の要素選択ソートキー、単位表要素極値および直接要素条件式のソート・比較・プロパティ参照、最上位 `RETURN` での幅広い要素／要素参照射影と単位表極値（供給された要素参照パラメーターと照合済み要素を混在させた狭・広・パック済み条件式の単位表 `MIN`／`MAX` を含む）・非 SQL `EXISTS` 混在の512項超要素条件式（`RETURN DISTINCT`＋終端 `ORDER BY` を含む）、多項 `WHERE`＋句間／入力 `ORDER BY`（幅広い遅延ソートキー・`EXISTS` を含む）＋グループ化 `RETURN`（暗黙・明示 `GROUP BY`、ならびに非パック済みおよび3階層パック済みスコープでの明示 `GROUP BY` キー・グループ集約引数・`RETURN DISTINCT`・終端 `ORDER BY` キー・`SELECT ... FROM CURRENT_GRAPH { ... } WHERE ...` での512項超条件式・取り込み算術／連結・リテラル整数加算再生および `SubLink` の `LATERAL` 単一評価を含む）、512項超の非 SQL 条件式を入れ子に含む外側512項超の条件式・単位表集約式・遅延ソートキー、ハイブリッド `graphid` 入力を含む外側 `CASE`、単位表 `MIN`／`MAX`／`SUM`／`AVG`／`COUNT` と `EXISTS` 分割評価、述語・`EXISTS`・幅広い `CASE` 内の320／512項超リテラル整数加算再生と先頭整数積畳み込み、非取り込みシード＋取り込み加算＋`NULL`、リテラル整数加算再生シード＋遅延選択右項（および `NULL` 抑止）、ならびに `captured_lazy_rhs` シード・JSONB プロパティ／選択値と要素参照・要素束縛の比較／条件結合／真理値判定・512項超の `RETURN`／`GROUP BY`／`ORDER BY` 式に対する静的 `42000`／`0A000` 対照を両格納形式で追加し、PostgreSQL 18.7 上で SQL 27件、分離22件、TAP 90件がすべて通過した。

**先行差分（§4.7.3・§19.3・§20.9・§22.13～§22.14・§22.18～§22.19 の型なし `NULL` および複合オペランドの単位表 `MIN`／`MAX` の宣言型保持と要素／要素参照との結合）：** 固定長の `gql.request` 読取りにおいて、単位表（非グループ化 `RETURN` や行単位評価）の `MIN`／`MAX` が複合オペランド（`CASE`、`COALESCE`、`NULLIF` 等）を引数にとる場合、`scalar_type_for_context`・`gql_compatible_request_projection_type`・`scalar_builtin_family` で内側の自然型および組み込み型族（`InvalidOid` を含む）をそのまま保持するようにした。これにより、`MIN(NULL)` や `MAX(CASE WHEN FALSE THEN (NULL) ELSE NULL END)` などの型なし `NULL` 単位表極値は最上位射影でのみ既定の `boolean`（`default_null_type = true`、`list_member_ptr(query->projections, expr)` で判定）に解決され、比較・算術・文字列演算・条件式（`CASE`／`COALESCE`／`NULLIF`）の内部では型なし `NULL` として数値・文字列・論理値・動的プロパティ・要素変数（ノード／辺の複合射影・プロパティ参照・同一性比較）・供給された要素参照パラメーター（`$anchorRef`／`$stepRef`）のいずれとも `01G11` 警告を維持したまま結合できる。また、`emit_scalar_cast` で要素複合値および要素参照ドメイン（`gql.node_reference`／`gql.edge_reference`）への変換時に `(CASE WHEN <ref> IS NULL THEN NULL END)::%s` と外側でキャストすることで、PostgreSQL の `CASE` 型解決によるドメイン基底型（`gql.property_scalar`）への潰れを防いだ。一方、`MIN(1)` と文字列・要素参照の比較や条件分岐など静的に不適合な組合せは空入力・未選択分岐でも状態説明付きの `42000` を返す。恒久回帰（`test/sql/query_graph_ddl.sql`）に両格納形式での型なし `NULL` 単位表 `MIN`／`MAX` の射影・条件式・オープン算術／比較・要素変数／要素参照パラメーターとの結合および静的 `42000` 対照を追加し、PostgreSQL 18.7 上で SQL 27件、分離22件、TAP 90件がすべて通過した。

**先行差分（§4.7.3・§19.3・§20.7～§20.9・§20.20～§20.24・§22.13～§22.19 の動的プロパティを含むオープン値式の宣言組み込み型族の伝播と静的 `42000` 検査、および `read_bound_parameters` のハッシュ文脈）：** 固定長の `gql.request` 読取りにおいて、動的プロパティを含む算術（`n.rank + 1`、`-(n.rank)`）、文字列連結・関数（`n.missing || 'a'`、`UPPER(n.s)`）、論理式など演算子によって組み込みスカラー型族（数値・文字列・論理値）が定まるオープン値式（`open_value = true`）でも、`scalar_builtin_family`／`boolean_program_family`／`emit_scalar_cast` がその宣言型族を保持し、探索・単純 `CASE`、`COALESCE`、`NULLIF`、複合参照、およびオープン／JSONB の単位表 `MIN`／`MAX` を通じて下流へ伝播するようにした。真に動的な裸のプロパティ参照や動的値のままの分岐（`CASE WHEN FALSE THEN n.rank ELSE 3 END`）は引き続き実行時ドメイン検査の対象としつつ、型なしの `NULL` のみの条件式（`COALESCE(NULL, NULL)`、`CASE WHEN FALSE THEN (NULL) ELSE NULL END`）は文脈の既定型（`default_null_type`）を妨げない。また、算術オペランド（取り込み加算の左辺を含む）、文字列関数・連結オペランド、`LEFT`／`RIGHT` の切出し長でも既知の不適合な組み込み型族を注釈時に検査し、未選択分岐や空入力でも状態説明付きの `42000` を返す。あわせて `execute.c` の `read_bound_parameters` で `HASH_CONTEXT` に `CurrentMemoryContext` を明示した。恒久回帰（`test/sql/query_graph_ddl.sql`）に両格納形式でのオープン算術・文字列条件式・`NULLIF`／`COALESCE`・単純 `CASE`・単位 `MIN` の静的 `42000` 対照と動的アーム／型なし `NULL` 条件式の正常対照を追加し、PostgreSQL 18.7 上で SQL 27件、分離22件、TAP 90件がすべて通過した。

**先行差分（§14.9・§16.3・§16.17・§19.4・§20 の複数パック済み／混在スコープをまたぐ後段述語・ソートキー・取り込み算術／連結・縦／単位表集約引数・要素条件式・要素式・固定長経路式・任意照合経路・経路相関・要素参照式・要素参照条件式・入れ子 `SELECT`・束縛真偽値述語・多プローブ継承同一性結合でのパック済みレーン直接参照）：** 固定長 `MATCH` および相関 `EXISTS`（入れ子の `SELECT ... FROM <graph>` を含む）において、局所のパック済みスコープ（`batched_fixed_match`）や外側の複数パック済み／混在祖先スコープ（`packed_ambient`）を参照する後段の式（コンパイル済み・ハイブリッド・ネイティブ述語、32入力超の束縛真偽値述語 `emit_bound_boolean_predicate`／`emit_predicate_program_result`、インラインノード／辺述語、連続 `MATCH` 句のフィルター、先頭・入力・遅延・句間非ランク `ORDER BY` ソートキー `emit_fixed_match_stages`、複数スコープおよび外側パック済みスコープのみを参照する幅広い単純プロパティ入力ソート `emit_packed_property_sort`、取り込み算術 `arithmetic_steps`／`captured_lazy_rhs`／`emit_exists_arithmetic_inputs`、取り込み文字列連結 `concat_steps`、`RETURN` 射影、縦方向および単位表集約 `SUM`・`COUNT`・`MIN`・`MAX` 等のスカラーおよび要素IDオペランド `emit_result_stage`／`emit_binding_scalar_reference`／`emit_staged_scalar_reference`／`resolve_result_expr_internal`／`plan_compiled_matched_scalar`、幅広い要素条件式・要素参照条件式 `plan_element_selector`／`plan_packed_element_selector`、要素メタデータ式・ラベル述語 `ELEMENT_ID`・`IS LABELED`・`GRAPH_ID`・`LABEL`・`LABELS`、任意照合（`OPTIONAL MATCH`）を含む固定長経路式 `PATH_LENGTH`・`NODES`・`EDGES`・`NODE_IDS`・`EDGE_IDS`・`ELEMENTS`・経路値・経路 `IS [NOT] NULL`・経路 `=`／`<>` と単一走査の `gql._packed_path_ids`／`emit_packed_path`、入れ子・連続 `EXISTS` の経路相関 `plan_nested_fixed_match`／`emit_chain_ambient_join`／`emit_source_path_match`、要素参照式 `GQL_PACKED_INCARNATIONS`／`emit_packed_matched_reference`／`emit_staged_scalar_reference`／`$ref` 比較、入れ子 `SELECT` への外側パック済みスコープ伝播 `plan_select_input`／`resolve_exists_probe`／`plan_nested_fixed`、複数の相関 `EXISTS` プローブで合計1,664個超の外側束縛を参照し `capture == NULL` にフォールバックする継承同一性結合・固定長経路直積入力 `emit_fixed_product_input`／`emit_fixed_batches`／`emit_nested_element_join`／`emit_chain_ambient_join`、多表 `EXISTS` プローブの結合幅に応じたインライン予算の計上 `parse.c`／`reserve_inline_exists`、および段階評価・束縛スカラー入力 `emit_row_scalar_inputs`）で、展開済みの `g<N>` 別名や1束縛1列の複合 `result_inputs` への展開を行わず、各スコープのパック済みノード・辺配列（`w.nodes`／`w.edges`、`i.nodes`／`i.edges`、`packed.nodes`／`packed.edges`、または `gql_capture_<N>.nodes`／`.edges`）から直接プロパティ・ID・ラベル・要素複合値・経路・要素参照を構築する。JSONB 格納でも `emit_predicate_rows`／`emit_test`／`emit_predicate_operand`／`emit_node_filter_rows`／`emit_edge_filter_rows` にパック済みソースを引き回し、非公開の結果入力（`private_inputs`）を `deferred_result_inputs` に送ることで `qualified`／`page_input` の `LATERAL` 結合および複合列の肥大化を防ぐ。

1 GiBバックエンドアドレス空間制限（`ulimit -v 1048576`）下で、外側450辺・中間320辺・内側130辺の計900辺3階層パック済みスコープ、外側450辺パック済み・中間非パック済み（インライン述語および連続 `MATCH` 句を含む）・内側130辺パック済みの混在スコープ、複数スコープにまたがる取り込み算術・遅延選択算術・取り込み連結・算術差分 `EXISTS`・幅広い単純プロパティ `ORDER BY`、ならびに複数パック済みスコープをまたぐ `ELEMENT_ID`・`IS LABELED`・`GRAPH_ID`・`LABEL`・`LABELS`・任意照合を含む固定長経路式（`PATH_LENGTH`、`NODE_IDS`、`EDGE_IDS`、経路等値・相関）・要素参照式（`$ref` 比較・選択）・要素条件式および要素参照条件式（`plan_packed_element_selector`）・幅広いスカラーおよび要素ID条件式を引数とする単位表の `SUM`・`COUNT`・`MIN`／`MAX` と遅延／入力 `ORDER BY`・明示的 `GROUP BY` の幅広いキー／グループ集約引数／終端 `ORDER BY` キー（`SubLink` を含む非射影キーおよび `COUNT(DISTINCT ...)` 引数の `LATERAL` フェンスを含む）・32入力超の束縛真偽値述語・句間非ランク `ORDER BY`・170個の別々の相関 `EXISTS` プローブにまたがる1,700個の外側束縛の継承同一性結合を、通常長および2 MiBちょうど（2,097,152バイト）で検証し、`fixed_product_native` と `fixed_product_jsonb` の両格納形式で通過した。恒久回帰（`test/sql/query_graph_ddl.sql`）に両格納形式での複数階層パック済みスコープ（`multi_scope_packed`）、混在スコープ（`mixed_scope_packed`）、複数プローブ継承同一性結合（`multi_probe_packed`）、複数スコープ要素式・束縛真偽値述語（`multi_scope_element_exprs`・`packed_metadata_exprs`）、固定長経路式・経路相関・要素参照式（`packed_path_exprs`・`packed_ref_exprs`）、パック済み要素／要素参照条件式・入れ子 `SELECT`（`packed_elem_selector`・`packed_select_exists`）、パック済み任意照合経路・幅広い単位表集約と要素ID条件式ソート（`packed_optional_and_unit`）、複数のパック済みスコープをまたぐ複合入力ソートキー・要素／参照条件式・集約（`packed_composite_sort_and_aggs`）、および幅広い `GROUP BY`・グループ集約・終端 `ORDER BY`・多捕捉 `RETURN DISTINCT` の照合を追加し、PostgreSQL 18.7 上で SQL 27件、分離22件、TAP 90件がすべて通過した。

**先行差分（§16.3・§16.17・§19.4 の複数階層およびパック済み／非パック済み混在祖先スコープからの同時密取り込みとパック済み複合入力ソートキー）：** 固定長の相関 `EXISTS`（SQL 埋め込みおよびコンパイル済み述語・計画共有の別 SQL 文プローブ）で、複数の異なる祖先スコープ（`--placement multi_ancestor`・`shared_multi_ancestor`）や、パック済み祖先スコープと非パック済み祖先スコープの混在連鎖（`--placement mixed_ancestor`・`shared_mixed_ancestor`）から同時に束縛を取り込む場合も、パック済みスコープを束縛ごとの SQL 別名に展開せず、スコープ順のオフセット付き連結配列（`GqlFixedCaptureScope`／`GqlFixedCapture`）にまとめて受け渡す。ノードのみのパック済みスコープと経路のパック済みスコープを組み合わせる場合は、欠ける辺レーンを該当スコープ幅の `array_fill(NULL, ...)` で補い、後続スコープの要素添字を維持する。また、パック済み固定長 `MATCH` 直後の入力 `ORDER BY`（`emit_fixed_page_key_inputs`）で `scalar_program` を使う複合ソートキーにもパック済み行ソース（`w.nodes`／`w.edges`）を渡し、展開済み `g<N>` 別名への参照を避ける。

10万辺フィクスチャと1 GiBバックエンドアドレス空間制限下で、2階層のパック済み祖先スコープから同時に取り込む `multi_ancestor`・`shared_multi_ancestor`（各階層28,000辺の計56,000辺または各37,500ノードの計75,000ノード束縛）および、外側のパック済みスコープと中間の非パック済みスコープ（4辺・9束縛）から同時に取り込む `mixed_ancestor`・`shared_mixed_ancestor`（修正前は900辺／ノードでも非パック済み中間スコープのために別名展開へ戻り `53200` になっていた形）を、2 MiBちょうど（2,097,152バイト）で検証した。競合する局所候補下の単一 `MATCH`・略記の ID 探索（`pg18-minimum-fixed-single-seek.py`、900項および2 MiB境界、0.37～2.80秒、最大 RSS 235～442 MiB）と、連続句・略記の密な取り込み（`pg18-minimum-fixed-dense-capture.py`、900項および2 MiB境界、0.38～2.93秒、最大 RSS 251～471 MiB）が両格納形式ですべて通過した。全ケースで Flagger の報告はなく、両 API は1バイト超過を拒否した。恒久回帰（`test/sql/query_graph_ddl.sql`）に複数パック済み祖先スコープ（`multi_hit`）、ノード専用＋経路の異形状パック済み祖先スコープ（`cross_shape_hit`）、パック済み＋非パック済み混在祖先スコープ（`mixed_hit`）、およびパック済み固定長 `MATCH` 上の200オペランド `COALESCE` 入力ソートキー（`dense_sum_key`）を追加し、PostgreSQL 18.7 上で SQL 27件、分離22件、TAP 90件がすべて通過した。

**先行差分（§16.3・§19.4 の直近以外の祖先パック済みスコープおよび計画共有 `EXISTS` プローブでの密な取り込みと ID 探索）：** 中間の非パック済みスコープを挟む直近以外の祖先パック済みスコープ（`--placement ancestor`）や、計画を共有する別 SQL 文の `EXISTS` プローブ（`GqlExistsRun`／`--placement shared`・`shared_ancestor`）でも、束縛ごとの SQL 別名に展開せず祖先のパック済みノード・辺配列をそのまま受け渡し、適格な単一 `MATCH`・略記・連続句の ID 探索（`emit_fixed_node_product`／`emit_fixed_path_product`、走査ガード `exists_scan_guard` 対応）を使う。幅広い1パターンの略記 `EXISTS` は動的ラベル入力スロットに落とさず `source_slots` に残すことで、計画共有代表でも静的ラベルによる索引探索を維持する。

10万辺フィクスチャと1 GiBバックエンドアドレス空間制限下で、修正前に900辺で `53200` になっていた `--placement ancestor` は、2 MiBちょうど（56,000辺または75,000ノード束縛）の計56通り（単一 `MATCH`・略記、先頭／後方一致、不一致、NULL、適格な RLS、到達したインライン／句 `22012`）がすべて通った（0.13～1.64秒、最大 RSS 182～400 MiB、`pg18-minimum-fixed-single-seek-ancestor-boundary.log`）。計画共有プローブ（`shared`・`shared_ancestor`）も、競合する局所候補下の単一 `MATCH`・略記の計128通り（900辺／ノードおよび2 MiB境界の56,000辺／75,000ノード、最大 RSS 401 MiBまで、`pg18-minimum-fixed-single-seek-shared-boundary.log`）と、連続句・略記・句 `WHERE`・局所先行束縛を含む密な取り込みの計130通り（900辺／ノードおよび2 MiB境界、最大 RSS 437 MiBまで、`pg18-minimum-fixed-dense-capture-ancestor-shared.log`）がすべて通過した。全ケースで Flagger の報告はなく、両 API は1バイト超過を拒否した。恒久回帰（`test/sql/query_graph_ddl.sql`）に祖先スコープと計画共有プローブの密な取り込み照合を追加し、PostgreSQL 18.7 上で SQL 27件、分離22件、TAP 90件がすべて通過した（`pg18-minimum-fixed-ancestor-shared-regression.log`）。

**先行差分（§16.3・§19.4 の単一 `MATCH`／略記／任意照合の ID 探索と別 SQL 述語プローブの密な取り込み）：** 資格判定のない適格な単一 `MATCH`、`OPTIONAL MATCH`、グラフパターン略記の `EXISTS` でも、直近のパック済み外側のノード・辺 ID で局所候補を直接探索する（資格判定付きは従来どおり資格判定後にまとめて同一性照合し、NULL は再束縛しない）。また、直近のパック済みスコープから別 SQL 文として切り出すコンパイル済み述語の `EXISTS` プローブでも、束縛ごとの別名に展開せずパック済みノード・辺配列（`gql_capture_<N>.nodes`/`.edges`）をそのまま受け渡す。

多数の局所候補が競合する条件（80本の並行 `:Alt` 辺、または `:Head|Independent` ノード）で、両格納形式・2 MiBちょうど（実体の異なる56,000辺または75,000ノード束縛）の計98通り（単一 `MATCH`・略記・任意照合の先頭／後方一致、不一致、NULL、適格な RLS、到達したインライン・句の資格判定 `22012`）を確認した。修正前の130項ベースラインは2秒制限で24件中20件が `57014` で時間切れになったが、修正後は上限照合の全98件が2秒以内で完走した。別 SQL 実行のコンパイル済み述語プローブ（`--placement compiled`）も、修正前は900辺で1 GiB制限下に `53200`（全4ケース）になっていたが、修正後は900辺で最大 RSS 46～48 MiB、2 MiBちょうど（56,000辺／75,000ノード束縛）の計56通り（単一・略記、一致・不一致・NULL・RLS・到達したインライン／句 `22012`）がすべて通った（1.6～3.7秒、最大 RSS 190～432 MiB）。全ケースで Flagger の報告はなく、両 API は1バイト超過を拒否した。

再現は10万辺フィクスチャに続く `pg18-minimum-fixed-single-seek.py` に専用ゲスト名、`native`／`jsonb`、幅（`56000` または `75000 --shape nodes`）、`--source-limit 2097152`、`--placement projection`／`compiled`／`ancestor`、`--form single`／`short`／`optional`、`--mode`、`--rls` を指定する。証跡は `pg18-minimum-fixed-single-seek-{baseline,baseline-matrix,smoke,boundary,placement-baseline,compiled-boundary,regression,cleanup}.log`。最終版は PostgreSQL 18.7 上で SQL 27件、分離22件、TAP 90件をすべて通過（`LC_ALL=C.UTF-8` で実行）。専用ゲスト `pggql-single-seek-eb0e527a` の通算ピークは1,944,301,568バイト、`oom=0`／`oom_kill=0`。PostgreSQL を正常停止し、当該ゲストと `/tmp/pggql-single-seek-eb0e527a-meta`（5件の一時マウント用コピー）だけを削除した。

**先行差分（§16.3・§19.4 の密な相関 `EXISTS`）：** SQL に埋め込む固定長の `EXISTS` は、直近の外側のノード・辺配列を束縛ごとの SQL 別名に展開せずに参照する。適格な資格判定なしの連続句は局所の先行配列と併用して ID で探索する。資格判定付きの連続句、単一 `MATCH`、パターン略記、任意照合では既存の照合順序を維持して ID をまとめて比較する。ラベル付きの適格なノード専用の直積にも ID 探索を使い、後戻りで同じ条件の開始点の探索済み範囲を再走査しない。外側の NULL は再束縛しない。

両形式で相関する実体の異なる56,000辺と56,001経路ノード、またはラベル付き独立ノード束縛75,000個を、2 MiBちょうどで確認した。単一・複数句、略記、任意照合、句の `WHERE`、局所の先行束縛、37,000辺の多段スコープ、適格な RLS を含む100通り。不一致でも先に到達する `22012` の状態説明を維持した。全ケースで Flagger の報告はなく、両 API は1バイト超過を拒否した。連続形式の200辺の最大 RSS はネイティブ398,668 → 39,432 KiB、JSONB 376,724 → 39,788 KiB。修正前の900辺は全3形式・両格納形式で、専用バックエンドの1 GiB制限下で `53200` になった。ラベル付き75,000束縛の中間版は後戻りの再走査で55秒の制限に達し、修正後の一致は両形式とも0.4秒未満だった（非 RLS の各1回）。

両形式の10万辺フィクスチャに続く `pg18-minimum-fixed-dense-capture.py` に、専用ゲスト名、`native`／`jsonb`、`56000 --source-limit 2097152` を渡す。`--form chain`（既定）／`single`／`short`／`optional`／`clause`／`mixed`、`--mode`、`--rls` を切り替える。`nested` は37,000辺、ノード専用は `75000 --shape nodes`。後者の `--form mixed` は外側には辺配列がなく、局所の先行行だけが辺の ID を渡す対照。ログ `-baseline`、`-node-baseline`、`-node-backtrack`、`-verified-width`、`-scopes`、`-single-verified`、`-lanes` に測定を記録した。最終版は PostgreSQL 18.7 上で SQL 27件、分離22件、TAP 90件を通った（`-regression.log`）。専用ゲスト `pggql-fixed-dense-capture-eb0e527a` のピークは1,925,419,008バイト、OOM なし。両サーバーを正常停止し、当該ゲストと5件の一時マウント用コピーだけを削除した（`-cleanup.log`）。

並行の読み取り点検では、確認したスカラー関数の構文で未報告の拡張を再現できなかった。明示的・複数文字の `TRIM`（`GF06`／`GF05`）の未対応とは区別する。§24.6 全体は未完了。

**先行差分（§14.9・§16.17 の幅広い入力ソート）：** パック済み局所束縛の単純なプロパティを多数読む `ORDER BY` は、キーを配列で渡し、ノード・辺の配列を各行で展開してキーごとの順位を求める。記述順の順位で辞書式に整列し、同値、昇降順、NULL の位置、後続キーで到達する `22G04` を維持する。混在式の従来バッチは維持した。ベースラインでは、3,600個の異なる経路ノードのキーが、アドレス空間を1 GiBに制限したバックエンドで両形式とも `53200` になった。ホストやゲストの OOM kill ではない。

両形式で実体の異なる64,000辺、同じ数の局所プロパティキー、2 MiBちょうどの要求を確認した。単一行の対照は埋め草なしで2,089,837バイト、最大 RSS はネイティブ385,208 KiB、JSONB 396,112 KiB。後続 `MATCH`、固定長 `EXISTS`、辞書式の同順位と優先順位、昇降順・NULL の前後、等値の数値、空入力と任意照合の NULL 補完、後続キーの `22G04` を両形式で確認した。非所有者の RLS 下では、比較不能を起こす行を隠せば成功した。混在キーは3,600辺の対照で、`LIMIT 0` でも到達する `22012` を確認した。両 API は1バイト超過を拒否した。

両形式の10万辺フィクスチャに続く `pg18-minimum-fixed-dense-sort.sql` と `-bounded.py`（専用ゲスト名、格納形式、`64000 --source-limit 2097152`、必要に応じて `--mode`、`--rls`）で再現できる。同名の接頭辞の `-baseline.log`、`-verified-width.log`、`-rls.log`、`-regression.log` に結果を記録した。最終版は PostgreSQL 18.7 の SQL 27件、分離22件、TAP 90件を通過。専用ゲスト `pggql-fixed-capture-eb0e527a` の通算ピークは2,050,236,416バイト、OOM なし。PostgreSQL を正常停止し、当該ゲストと6件の一時マウント用コピーだけを取り除いた。ベースイメージと証跡は保持した（`pg18-minimum-fixed-capture-final-cleanup.log`）。

**並行差分（§18.2～§18.3・§24.6 のカタログ Flagger）：** 区切り付きのノード型局所別名と端点での別名参照を、各開始区切りに `PGGQL_DELIMITED_NODE_TYPE_ALIAS` として報告する。ノード型・エッジ型のパターンと句形式を確認した。実行時の受理、区切りなしの別名や区切り付きの要素型名・ラベル・プロパティキー、既存 ISO 機能 ID は変更しない（`pg18-minimum-catalog-alias-regression.log`）。§24.6 全体は未完了。

**先行差分（§16.3・§19.4 の資格判定なしの相関 `EXISTS`）：** 複数句の `EXISTS` でも、適格な `MATCH` は外側のノードと辺を ID で探索する。局所の先行句の束縛とも併用でき、外側の値が NULL なら再束縛しない。両形式・実体の異なる10万辺で、開始ノード、途中のノード、実体の辺の一致・不一致・NULL と、適格な RLS 下での一致・辺の不一致を各形に適用し、計32件が2 MiBちょうどで通った。Flagger の報告はなく、両 API は1バイト超過を拒否した。埋め草なしで2,089,016～2,089,068バイト。200辺の最大 RSS は、外側束縛のみでネイティブ125,112 → 39,736 KiB、JSONB 120,324 → 39,464 KiB。局所と外側の併用ではネイティブ122,800 → 39,460 KiB、JSONB 118,092 → 39,612 KiB。

両形式の10万辺フィクスチャに続く `pg18-minimum-fixed-outer-qualified.sql` で `shape=capture`／`mixed`、`width=100000`、`source_limit=2097152` と各 `layout`、`scope=match`／`miss`／`miss_node`／`miss_edge`／`null_root`／`null_node`／`null_edge` を指定する（`mixed` は `miss` と `null_root` を除く）。`rls=true` は一致と辺の不一致の対照。`pg18-minimum-fixed-capture-{baseline,routing,verified-width,regression}.log` に計測、探索経路、上限照合と、PostgreSQL 18.7 の SQL 27件、分離22件、TAP 90件を記録した。同時に多数の外側束縛を取り込む場合、その他の RLS 式、密な後段などは未完了。名前付き経路の継承（`G004`／`GA09`）と `SELECT` サブクエリの入力列（`GQ01`）は任意機能として分ける。

**先行差分（§16.3・§19.4 の資格判定付き相関 `EXISTS`）：** 複数句の `EXISTS` の先頭 `MATCH` が資格判定を持つ場合も、外側の束縛のために区間結合へ戻さず局所候補を ID で探索する。外側との同一性照合は資格判定の後に残す。両格納形式で、実体の異なる10万辺、2 MiBちょうどの外側ノード一致・不一致と、不一致でも先に到達する状態説明付き `22012` を確認した。埋め草なしで2,089,004～2,089,015バイト。Flagger の報告はなく、両 API は1バイト超過を拒否した。両テーブルの適格な RLS を有効にしても一致した。200辺での最大 RSS は、ネイティブ119,428 → 39,732 KiB、JSONB 115,248 → 40,612 KiB。

再現は同じ `pg18-minimum-fixed-outer-qualified.sql` に `shape=qualified`（既定）、`width=100000`、`source_limit=2097152` と各 `layout`、`scope=match`／`miss`／`late_error` を指定する。RLS 下は `scope=match` と `rls=true`。`-verified.log`、`-rls.log`、`-regression.log` が結果を記録し、この版も SQL 27件、分離22件、TAP 90件を通過した。

**先行差分（§16.3・§16.7 の RLS 下の幅）：** ノード・辺の読取りポリシーが確認済みの行内式だけなら、ID 探索と独立ノードの直積を使える。呼出し元の権限とスナップショットで PostgreSQL が実際の RLS 検査を行う。変動する関数、未確認の式、多次元配列構築、ポリシーフック、`row_security=off` は従来経路に残す。空の開始点から辺を走査しなかった場合も、辺ポリシーの作成・変更・削除が読取り側のコミットを待つことを確認した。

両格納形式・両テーブルの RLS が有効な非所有者で、2 MiBちょうどの10万辺と、可視ノード1個に対する20万の独立束縛がそれぞれ正しい1行を返した。10万辺の要求では必要な辺、または途中のノードを隠すと空になった。埋め草なしでそれぞれ2,088,975、1,888,945バイト。Flagger の報告はなく、両 API は1バイト超過を拒否した。200辺でのバックエンド最大 RSS は、ネイティブ95,020 → 41,488 KiB、JSONB 92,512 → 41,524 KiB。

10万辺のフィクスチャに続く `pg18-minimum-fixed-rls-width.sql` に各 `layout`、`width=100000` と `scope=visible`／`edge_miss`／`node_miss`、または `width=200000` と `scope=node_product`、いずれも `source_limit=2097152` を指定する。証跡は `pg18-minimum-fixed-rls-verified-width.log` と `-lock.log`。回帰では変動する辺ポリシーの呼出しが同一実体の65回の通過で1回のままであること、`row_security=off` では開始点が空でもエラーになることを確認した。`-volatile-nodes.log` では独立ノードの変動するポリシーを各形式で129回評価し、`-reference-types.log` ではグラフ間参照22件を確認した。

当時の専用ゲスト `pggql-fixed-rls-eb0e527a` のピークは1,999,990,784バイト、OOM なし。PostgreSQL を正常停止し、当該ゲストと4件のマウント用コピーだけを取り除いた。ベースイメージと証跡は保持した。

**先行差分（§16.3・§16.7 の複数継承）：** 同じグラフの適格な固定長照合では、資格判定がなければ先行行のパック済みノード・辺配列を各1回読み、継承した開始ノード、途中のノード、実体の辺を ID で照合する。ノードだけの句にも適用し、継承ごとの SQL 別名を生成しない。継承するどちらの配列でも必要な要素が NULL なら候補はなく、`OPTIONAL MATCH` は NULL を補う。多数の継承を資格判定の後で照合する場合も、局所候補と先行行の ID をまとめて比較し、別名に展開しない。資格判定と到達時の診断は同一性照合より先に行う。必要な表の `SELECT` 権限がない場合、外部列・継承する経路・動的走査入力では、既存の走査と資格判定を維持する。

両格納形式で、5万6千辺を辿った後、同じ5万6千辺と56,001ノードをすべて継承して逆順に辿る連続2句を2 MiBちょうどで確認した。埋め草なしでネイティブ2,083,778バイト、JSONB 2,083,713バイト。ノードだけの連続2句でも、115,000個すべてを逆順に継承した（埋め草なしで2,077,835バイト）。各要求は正しい1行を返し、Flagger の報告はなく、両 API は1バイト超過を拒否した。200辺でのバックエンド最大 RSS はネイティブ851,788 → 37,500 KiB、JSONB 779,368 → 36,736 KiB。修正前のネイティブ900辺は専用2 GiBゲスト内で OOM kill され、修正後は39,784 KiBで完走した。これはベースライン計測の1件で、修正後の上限照合で追加の OOM kill はなかった。

資格判定付きでも、同じ5万6千辺と56,001ノードを同じ向きの2句で、ノードだけの115,000束縛を逆順の2句で、両形式とも2 MiBちょうどで確認した。埋め草なしでネイティブ2,083,810バイト、JSONB 2,083,745バイト、ノードだけの対照は2,077,874バイト。先行束縛2個を交換すると空になること、同じ不一致でも到達する `22012` と状態説明を両形式・同上限で確認した。述語付き200辺の最大 RSS はネイティブ759,232 → 38,788 KiB、JSONB 692,216 → 38,200 KiB。回帰では、同端点の並行辺を区別し、RLS による不可視辺を除き、後続の同一性不一致で到達する資格判定を省かないことを確認した。

再現は下記の `pg18-minimum-fixed-connected-profile.sql` で10万辺を用意し、`pg18-minimum-fixed-multiple-input.sql` を `edges=56000`、`source_limit=2097152` と各 `layout` で実行する。`qualified=true` で述語付き、`scope=miss`／`late_error` で不一致と到達するエラーを照合する。ノードだけの対照は `pg18-minimum-fixed-inherited-nodes.sql` を `setup=1` で実行し、同じDBで `setup=0`、`nodes=115000`、`source_limit=2097152` と各 `layout`、`qualified` を指定する。

`pg18-minimum-fixed-qualified-input-final.log` に PostgreSQL 18.7 の SQL 27件、分離22件、TAP 90件、上限照合、実行中の取消と探索計画の解放、`IW019` のグラフ間参照22件を記録した。専用ゲスト `pggql-fixed-input-eb0e527a` の通算ピークは2,140,590,080バイト、OOM kill はベースライン計測の1件のみ。PostgreSQL を正常停止し、当該ゲストと一時マウント用のコピーだけを片付けた。独立点検では固定長読取りの追加の未報告拡張、必須文字列操作の診断、要求・セッションの開示の各確認範囲で新しい具体的な欠落は見つからなかった。最低適合全体の完了を示すものではない。

**先行差分（§16.3・§16.7 の辺再使用と継承）：** 適格な固定長経路で、再使用した辺を先行スロットの ID で照合する。別の向きスロットは同じ実体を使いつつ両方向を個別に照合し、ループは重複させない。同じ順序の端点が共有するスロットをハッシュで引く。これまでは辺の再使用を含む略記 `EXISTS` で、後続の独立経路が空でも候補を展開し、128 MiBの一時ファイル上限に達した。現在は再探索せず空を返す。当時は、資格判定のない句で最初の経路の開始ノードだけが継承される場合にその ID を直接探し、他の継承制約は従来経路に残した。述語付きの適格な句は局所候補を資格判定してから継承した同一性を照合する。

両形式で2 MiBちょうどの56,000辺の往復を照合した。有向の対照は55,999個、向きスロットを分けた対照は56,000個の辺変数を再使用する。単一経路・コンマ区切りとも通り、ネイティブは型付き辺参照との比較も通った。1本の実体の辺を、異なる端点名で157,000回、主に端点名を省いて299,000回辿る照合も同じ上限で通った（埋め草なしで2,086,958、2,093,070バイト）。10万の異なる辺では、継承ルートの一致・不一致、述語付きの一致、同一性が不一致でも到達する `22012` を確認し、5万辺ずつの連続2句も正しい1行を返した（埋め草なしで2,088,991～2,089,018バイト）。これらの対照で両 API は1バイト超過を拒否した。

900辺の資格判定なしの継承対照で、バックエンドの最大 RSS はネイティブ395,532 → 60,140 KiB、JSONB 379,136 → 55,188 KiB。ネイティブの56,000辺・別向きスロットの単一経路はハッシュ導入前4,553 ms、導入後1,786 ms（各1回、要求全体の時間）。実行中の読取りを別接続から取り消す対照では、両形式で保存済み探索計画が残らず、同じバックエンドで次の照合に成功した。900辺のRLS可視・不可視の対照も維持したが、RLS 下や一般の密な射影・継承で2 MiBを保証するものではない。

再現は下記の `pg18-minimum-fixed-connected-profile.sql` で両形式の10万辺を用意し、`pg18-minimum-fixed-shared-directed-edge.sql` に `edges=56000`、`source_limit=2097152` と各 `layout`、`split`、`oriented` を指定する。`pg18-minimum-fixed-dense-orientations.sql` は `edges=157000`／`named=true` または `edges=299000`／`named=false`。`pg18-minimum-fixed-inherited-root.sql` は `edges=100000`、`source_limit=2097152`、`scope=match`／`miss`／`qualified`／`late_error`。幅広い先行句からの継承は `scope=match` と `split_at=50000`。`pg18-minimum-fixed-active-cancel.py` は専用ゲスト名を引数に取り、SQLの別接続からその要求だけを取り消す。

`pg18-minimum-fixed-orientations-and-inherited-verified.log` は SQL 27件、分離22件、TAP 90件、上限・キャンセル・`IW019` のグラフ間参照22件を記録した。連続2句とRLSの対照は `pg18-minimum-fixed-dense-chain-and-rls.log`。PostgreSQL 18.7の専用ゲスト `pggql-fixed-connected-eb0e527a` の通算ピークは1,960,271,872バイト、OOM なし。PostgreSQL を正常停止し、当該ゲストだけが消えたことを確認済み。ゲストのイメージとセッションの検証記録は保持した。非算術の `IW021` は型候補の違いを結果で識別できる必須の例が今回の点検で見つからず、`NEXT` を含むカタログ文の拒否も最低適合の欠落ではない。一般の型選択、到達する必須の診断、開示は引き続き未完了。

**先行差分（§16.3・§16.7 の固定長経路）：** 幅広い公開読取りは、ノードと辺の記述上のスロットを合わせて128を超えるとパック方式を選ぶ。従来の辺項数だけでは、65辺の略記 `EXISTS` が遅延経路に入らず、後ろの独立成分が空でもタイムアウトした。同じグラフの適格な経路は、開始ノード・出辺・入辺の SQL 探索を使い回し、現在の先頭部分だけを保持する。空の独立成分で、それより前の候補の再探索を止める。同じ経路内または同じ句の別経路で再使用するノードは、先に得た ID とその位置のラベル条件で照合する。依存する経路が空でも、後から得る先行束縛で一致し得るので探索を続ける。ネイティブの照合済み参照には必要な世代を保持する。当時は RLS、継承、辺の再使用、共有動的入力で従来経路を使った。

両格納形式で2 MiBちょうどの、10万本の異なる辺、75,000辺＋独立ラベル付き束縛25,800個、5万辺の往復（同じノード変数を再使用）を照合した。埋め草なしは順に2,088,975、2,094,694、2,077,833バイト。復路を別のコンマ区切り経路にしても一致した（2,077,843バイト）。ネイティブの前二者は型付きノード・辺参照を比較する場合も2 MiBまで通り、両 API は1バイト超過を拒否した。同じ900辺を往復する測定のバックエンド最大 RSS はネイティブ519,804 → 64,348 KiB、JSONB 498,268 → 56,716 KiB。ネイティブの1,800辺＋独立900束縛と参照比較は795,308 → 67,368 KiB。いずれもバックエンド全体の値。従来経路の900辺の対照は、辺の再使用、継承した開始ノードの一致・不一致、RLS による可視・不可視の5例が両形式で一致したが、RLS 下や一般の密な後段を2 MiBまで検証したわけではない。

再現には `pg18-minimum-fixed-connected-profile.sql` を `-v setup=1 -v edges=100000 -v extra=0 -v layout=native -v source_limit=0` で実行し、同じDBで `setup=0`、`source_limit=2097152` と各レイアウト・幅を指定する。参照比較はネイティブに `-v references=1`。往復は同じDBで `pg18-minimum-fixed-shared-node-path.sql` に `-v edges=50000 -v source_limit=2097152` と各レイアウト、復路が別経路の対照には `-v split=true` を指定する。`pg18-minimum-fixed-connected-fallback.sql` は `-v edges=900` と各レイアウト。`pg18-minimum-fixed-connected-cleanup.sql` は両格納形式で36回ずつの早期成功・空結果と2回ずつの `22012` 後に探索計画が残らず、空の略記で実際にイテレータが完走したことを確認する。同名の接頭辞の `-snapshot.spec` では、非所有者の反復可能読取りが並行置換前の `{10}` を維持し、コミット後に `{11,12}` を返した。

`pg18-minimum-fixed-linked-node-path-verified.log` は SQL 27件、分離22件、TAP 90件と最終の幅・スナップショット・後片付け、`IW019` のグラフ間対照22件を記録した。PostgreSQL 18.7 の同じ2 GiBゲストのピークは1,960,271,872バイト、OOM なし。診断は、空または `RETURN` から始まる不正な `OPTIONAL` ブロックが状態説明付き `42000`、識別できる未対応ブロックは `0A000`。完了状態・カタログ診断の既存証拠と任意のトランザクション制御の除外は再確認したが、必須状態の全到達経路は未点検。次は辺の共有・継承・RLS の従来経路と密な後段で、同一性照合前の資格判定と到達時の診断を維持したまま実行幅を詰める。

**先行差分（§16.3・§16.7 の独立ノード照合）：** 同じグラフのラベル指定なしの独立ノードを、一つの SQL スナップショットでグラフ内 ID の順に探索し、要求された分だけ直積候補を作る。先頭と末尾、次に進める右端スロットだけを使い、ノード全件を配列化しない。`id` の即時・単列主キーと上記のポリシー要件を確認する。ラベル・辺・経路付き、継承の同一性・世代欄・スキャンガードのある場合は既存の区間計画を使う。全候補が必要な文脈では PostgreSQL が結果を保持・退避し得る。幅広い単一句の束縛解決にも従来の句別ハッシュを使い、計画のメモリコンテキストに置く。線形検索が残っていた試作では20万の異なる名前を照合する公開要求が約68秒でタイムアウトし、構造候補の SQL 単体は約50ミリ秒で完了した。修正後は要求終了後に束縛名テーブルが残らないことも確認した。

両格納形式で、2 MiBちょうどの疎な20万束縛と、62,000束縛それぞれのプロパティを使う真偽値の述語・射影が、単一ノードに対しそれぞれ1行を返した。ノード3個の対照でも、同じ2 MiB・20万束縛の述語なし `EXISTS` が最初の一致で成立した。両 API は1バイト超過を拒否した。再現は共有フィクスチャの最初の `COMMIT;` までに続けて `pg18-minimum-lazy-node-product-limit.sql` を `-v source_limit=2097152` と各 `-v layout=width_native`／`width_jsonb`、`-v shape=sparse -v width=200000`、または `-v shape=predicate`／`projection` と `-v width=62000` で実行する。`-v shape=exists -v width=200000` は `_ids` とノードを同じトランザクションで2組追加して実行する。7,000束縛のネイティブの計画統計 RSS は疎な参照で669,840 → 33,684 KiB、全束縛を使う述語で775,352 → 106,604 KiB（`pg18-minimum-lazy-node-product-verified-width.log`）。連結・混在パターンや他の密な実行段についての一般保証ではない。

`pg18-minimum-lazy-node-product.sql` は両格納形式で、3ノードの直積の多重度と先行束縛、3の129乗通りの最初の `EXISTS`、その後にも到達する `22012`、テーブル権限、129回の変動する RLS 検査、空ドメインの `OPTIONAL MATCH` を照合する。同名の `-snapshot.spec` は、並行挿入を反復可能読取り中には見ず（32行）、コミット後に見る（243行）ことを確認する。`pg18-minimum-fixed-physical-width.sql` は `-v width=1800` または `3600` と各 `-v layout=native`／`jsonb` で、混在する向きと遅い資格判定を含む単一経路と連続句を照合する。3,600辺では経路70,996バイト、3,601句120,303バイト。`pg18-minimum-lazy-node-product-final.log` は SQL 27件、分離22件、TAP 90件の通過を記録し、`-extra-width.log` は3,600辺と20万束縛の `EXISTS`、グラフ間参照22件を記録した。同じ2 GiB ゲスト全体のピークは1,991,168,000バイト、OOM なし。次は結合計画が残る形のメモリを、後段が必要としない候補を先読みせずに抑える。

**先行差分（§16.3・§16.7 の候補の結合計画）：** 既存の32束縛の候補区間の内側で最大4個の走査単位を作り、外側の結合には型付きの配列だけを渡す。既出の端点は同じ単位の走査、区間内の小配列、前区間の配列から読み分ける。PostgreSQL の計画設定と候補の遅延取得を維持する。ネイティブの7,000束縛を同じ幅で測ると、計画統計に現れたバックエンドの最大 RSS は、少数の束縛を参照する場合は1,552,604から669,840 KiB、全束縛を参照する場合は1,768,856から775,352 KiBに減った。旧計画で診断用に `join_collapse_limit=1` とすると低下したが、両方とも1 GiBを超えた。区間を8走査に細分した比較 SQL は7,000束縛で OOM kill。計画設定の変更は製品に入れていない。

`pg18-minimum-packed-grouped-candidates-12000.log` では PostgreSQL 18.7 の両格納形式が、単一ノードグラフで12,000個の独立束縛（108,950ソースバイト）、全12,000束縛のプロパティを比較する述語（385,816バイト）にそれぞれ1行を返し、Flagger の報告はなかった。四つの照合は別々のバックエンドで行い、2 GiB ゲストのピークは1,771,458,560バイト、OOM なし。共有フィクスチャの最初の `COMMIT;` までに続き、`pg18-minimum-packed-distinct-width.sql` を `-v nodes=12000 -v consumers=0` と `-v nodes=0 -v consumers=12000`、いずれも `-v edges=0 -v chains=0` および各 `-v layout=width_native`／`width_jsonb` で実行する。7,000束縛の同条件の旧・新測定は `pg18-minimum-packed-candidate-planner-profile.log` と `pg18-minimum-packed-grouped-candidates-first.log`。

`pg18-minimum-packed-grouped-candidates-verified.log` は、両格納形式で7,000束縛（221,794バイト）の真偽値射影を直接、資格判定後、入力整列後、任意照合と相関で照合した。新しい回帰は RLS 下の二つの可視要素から別区間の4組をすべて返すこと、最後の走査単位が空のときに述語を実行せず NULL を補うこと、述語のない `EXISTS` が129束縛の直積を全件生成せず最初の一致で成立することを確認する。`pg18-minimum-packed-candidate-exists.sql` は2行のノードを使うこの構造照合を両格納形式、4秒の制限で再現する。入力・終端の `LIMIT` は警告・例外を保持するため先行段を完了させる経路を含み、遅延取得の対照にはならない。幅広い候補の計画・配列保持コストは引き続き増える。2 MiB での一般の異なる束縛と他の実行段の密な入力は未確認であり、後段が必要としない直積を先読みせずに分割する。

同じ最終ログに、実体の異なる900辺と901句、2 MiBちょうどの反復、変動する RLS、到達した警告129件と主状態、グラフをまたぐ参照22件、および SQL 27件、分離22件、TAP 90件の通過を記録した。2 GiB ゲストのピークは1,348,382,720バイト、OOM なし。7,000入力の射影は共有フィクスチャの後、`pg18-minimum-packed-projection-chunks.sql` を `-v projection_width=7000` と各 `-v layout=width_native`／`width_jsonb` で実行する。

**並行差分（§24.6 の暗黙の集約）：** `gql.flag` は、射影が集合関数だけの `SELECT ... FROM` で `GROUP BY` を書かないとき、既存の `GQ01` とは別に `PGGQL_SELECT_IMPLICIT_GROUPING` を `SELECT` の位置に報告する。0行の入力も全体を集約する従来の結果、明示的な `GROUP BY`、`RETURN` の扱いは変えない。任意機能 `GQ01` の処理差の識別であり、その適合を主張しない。

**追加照合（§20.24 の切り出し長）：** `pg18-minimum-slice-float-precision.sql` で、PostgreSQL 18.7 の両格納形式、`extra_float_digits` の2設定で計36件、整数境界の直前・直後の二進64ビット値と NULL を確認した。§22.20 で正確数型・近似数型がともに候補なら正確数型が先だが、`LEFT`／`RIGHT` の切り出し長が等しければ結果から区別できない。`CHAR_LENGTH` の候補は文字列型であり、数値型の優先順位は検査しない。競合する非算術の候補を区別する証拠は引き続き必要。`22027` は明示形 `TRIM`（任意の `GF06`）で到達するため、既定の `TRIM` に対する最低適合の診断ではない。

**先行差分（幅広い固定長照合の述語・射影）：** プロパティマップ・グラフ内 ID・相関入力は、PostgreSQL の1レコードの属性数を超えた場合だけ型付きの入れ子レコードに分け、順序を保って評価する。コンパイル済みの述語と射影では、パック済みの局所束縛を別名に展開せず候補から直接読む。旧計画の1,800束縛の述語と射影、述語のレコード分割だけを試した計画の1,664束縛は、2 GiB ゲストでバックエンドが OOM kill された。この修正では PostgreSQL 18.7 の両格納形式で、単一ノードを参照する同じ述語に1,663・1,664・1,665・1,800・3,500・7,000個（最大221,816ソースバイト）、射影に1,800個（55,394バイト）の異なる束縛を確認した。欠損、比較不能 `22G04`、短絡、ノード・辺と ID の混在、相関 `EXISTS`、入力整列後の射影、任意照合の NULL 補完も照合した。

共有フィクスチャの最初の `COMMIT;` までに続き、`pg18-minimum-packed-predicate-chunks.sql`、`pg18-minimum-packed-projection-chunks.sql` を `-v layout=width_native`／`-v layout=width_jsonb` で実行する。幅は `pg18-minimum-packed-distinct-width.sql` を `-v nodes=0 -v edges=0 -v chains=0 -v consumers=7000` と各レイアウトで別々に実行する。境界は `pg18-minimum-packed-predicate-direct-input.log`、混在と3,500束縛は `pg18-minimum-packed-predicate-chunks-mixed.log`、述語だけを修正した時点での射影の失敗は `pg18-minimum-packed-predicate-next-width.log` に記録した。

`pg18-minimum-packed-scalar-width-verified.log` はこの照合に加え、実体の異なる900辺、901句、2 MiBちょうどの反復、RLS、129件の警告と完了状態、参照22件、および SQL 27件、分離22件、TAP 90件の通過を記録した。2 GiB ゲストのピークは2,048,032,768バイト、OOM なし。

**先行差分（互いに異なる固定長束縛の実行幅）：** 候補区間の明示的な `CROSS JOIN` で、PostgreSQL が独立した走査の結合順を探索する範囲を抑える。幅広い JSONB プロパティ比較には、既存の型検査付きスカラー評価を使う。旧計画では3,500個のコンマ区切りパターン、別の照合では JSONB の650個のプロパティ比較で2 GiB ゲストのバックエンドが OOM kill された。`pg18-minimum-packed-distinct-width-program.log` では PostgreSQL 18.7 の両格納形式で、1句7,000個の束縛（61,949バイト）、1述語で異なる束縛の比較1,000個、独立した束縛を持つ1,500連続句が単一ノードのグラフで正しい1行を返し、Flagger の報告はなかった。ピーク1,995,059,200バイト、OOM なし。

**最新差分（§4.9.3・§20.9 の連続照合における警告）：** 同じノードを再確認する最終句を残し、直前の句が持つ入力整列を省略しない。旧実装は129句の `ORDER BY COUNT(NULL)` で128件しか警告しなかった。`pg18-minimum-packed-match-chain-diagnostics.sql` は両格納形式で、整列・明示形 `EXISTS` 内の射影とも到達した129個から129件の `01G11` を確認した。主状態は非空なら `01G11`、後段の照合が空にした場合は `02000`。先頭が空なら警告はない。先行の共有フィクスチャを読み、`-v graph=width_native` と `-v graph=width_jsonb` で実行する。空の構造候補では `1 / 0` の局所述語を実行しない対照も回帰に追加した。

`pg18-minimum-packed-join-search-suite.log` は新旧の固定長照合・相関・RLS・型の照合と、SQL 27件、分離22件、TAP 90件の通過を記録した。2 GiB ゲストのピークは1,558,134,784バイト、OOM なし。より大きな束縛の照合は、共有フィクスチャに続く `pg18-minimum-packed-distinct-width.sql` を `-v nodes=7000 -v consumers=1000 -v edges=0 -v chains=1500` で、各格納形式の `-v layout=width_native`／`-v layout=width_jsonb` に対し別の接続で実行する。

**最新差分（§16.3・§16.7・§24.2 の固定長照合の実行幅）：** 公開要求の非選択・固定長 `MATCH`／`OPTIONAL MATCH` は、128エッジ項／128パターンを超えても拒否せず、候補を最大32束縛ずつ生成する。型付きの要素、世代、端点、任意経路の有無を配列で運び、評価に必要な別名だけを復元する。長い連続句は最大16句ずつ実行し、区間の出力を必要ならディスクに退避する。結合前の局所述語、NULL 補完、入力整列、相関 `EXISTS` を維持する。RLS が有効なら同じ束縛名でも可視性を再検査する。量化・選択・書込み・直接 SQL の上限は維持した。

`pg18-minimum-packed-match-chain-suite.log` は PostgreSQL 18.7 の両格納形式で、900本の実際に異なる辺を辿る固定長の単一照合と901句の連続照合、格納方向の混在、広い任意照合、遅い資格判定、相関、変動する RLS ポリシーを照合した。2,097,152バイトちょうどで262,139エッジ項、419,423コンマ区切りパターン、最上位262,139句・入れ子262,134句の同一束縛の反復がそれぞれ1行を返し、連続句の1バイト超過を拒否した。**これらは異なる束縛を高密度に並べた場合の実行を保証しない。** SQL 27件、分離22件、TAP 90件が通過し、2 GiB ゲストのピークは1,341,173,760バイト、OOM なし。

再現順は `pg18-minimum-fixed-width-and-reference-types.sql` の最初の `COMMIT;` まで、続いて `pg18-minimum-packed-fixed-match-density.sql`、`pg18-minimum-packed-fixed-match.sql`、`pg18-minimum-packed-fixed-match-line.sql`、`pg18-minimum-packed-match-chain.sql`、`pg18-minimum-packed-match-chain-density.sql`、`pg18-minimum-iw019-declared-containers.sql`、`pg18-minimum-iw021-string-operands.sql`、PGXS の `installcheck`。`IW019` は文字列の共通型、非互換スカラーの `42000`、任意のリスト／閉鎖レコード宣言と SQL JSONB の形状の違いを照合した。`IW021` は両形式で16件ずつ、`UPPER` と連結を `CHAR_LENGTH` に渡し、文字列・欠損・到達時の `22G03`・短絡を照合した。複数の実用型候補が競合する場合と、一般の共通型は未完了。

**先行差分（固定長照合の静的解析幅）：** `gql.flag` は非選択の固定長読取りで128エッジ項／128パターンの旧実行上限を適用しない。句ごとのスコープは束縛名を複製せず、元のパターン列の範囲を保つ。`pg18-minimum-fixed-width-flagger.sql` は2 MiBちょうどで299,588エッジ項の経路、699,041個のコンマ区切りパターン、最上位209,714句と `EXISTS` 内209,711句の連続照合を解析し、各1バイト超過を拒否した。名前付き経路を使った回帰で遅い位置の `G004` と自然結合 `GA09` も確認した。量化・選択・書込み・直接SQLの上限は維持した。先行 `pg18-minimum-fixed-width-flagger-suite.log` は発見位置の高密度照合、幅判定、参照22件、SQL 27件、分離22件、TAP 90件の通過を記録した。2 GiB ゲストのピークは1,497,255,936バイト、OOM なし。

**最新差分（§21.1・§24.6 の区切り付き変数）：** `gql.flag` は要素・経路・部分経路の宣言と変数参照の開始区切りを `PGGQL_DELIMITED_VARIABLE` として報告する。変数に解決した二重引用符付きの項目や整列キーも対象。対応する算術・連結が同じオペランドをまとめても、文字位置はソース上の各出現を報告する。ラベル、プロパティ名、パラメーター名、`AS` の別名宣言と文字列リテラルは対象外。補助試験のうち引用符付き変数を含むものは互換対照として扱い、最低適合の正例には通常の識別子を使う。`pg18-minimum-delimited-variables-verified.log` は PostgreSQL 18.7 上で個別の `query`・`query_graph_ddl`、SQL 27件、分離22件、TAP 90件の通過を記録した。2 GiB ゲストのピークは1,540,792,320バイト、OOM なし。

`pg18-minimum-delimited-variable-density.sql` は2 MiBちょうどの加算262,138出現と連結190,645出現を、両格納形式で照合する。複数バイト文字に続くコードポイント位置の全件に重複・漏れがなく、公開要求も期待値を返した（`-verified.log`）。

**旧実装の実行幅（履歴）：** `pg18-minimum-fixed-width-and-reference-types.sql` の旧検証 `-v wide_flagger=true` は、128項・128パターンの境界10件、129項目の公開要求による `54000` 14件、上限超過構文の静的解析10件を記録した。現在の固定長読取りには拒否を期待するブロックを使わない。`IL018` は量指定、`IL015` は結果レコード幅であり、固定長照合の上限を認める根拠ではない。

**追加照合（`IW019` のグラフをまたぐ開放要素参照）：** 同じローカルIDを持つ別々の型付きグラフを公開要求で作り、`CASE`／`COALESCE` の比較、参照先読取り、入力整列、型付きNULL、相関、到達時のみの `22G11` を照合した。異種のノード・辺参照を混ぜる型エラーは空入力でも `42000`。旧JSONBを作業グラフにする対照でも型付き引数を使用し、JSONB照合から同等の参照を得られるとはしていない。同じスクリプトの独立した参照ブロックと `pg18-minimum-fixed-width-flagger-suite.log` に22件の一致を記録した。一般の `IW019`・`IW021` は未完了。

**追加照合（§24.5.2 の `IL001`・`IL002`）：** PostgreSQL 18.7 の公開要求で作成した `native-typed-v3` で、ノードのラベル0個と16個、辺のラベル1個、ノード・辺それぞれ65,536個のプロパティと16 MiBちょうどのプロパティマップを SQL で格納し、公開要求で境界の値を読めることを確認した。SQL 格納は17ラベルのノード、空の辺ラベル、65,537番目のプロパティ、16 MiBを1バイト超えるマップを拒否した。明示的な NULL もプロパティ数に含む。JSONB は読取りの対照のみ。`pg18-minimum-graph-limits.sql` は単独で再現でき、`-verified.log` にピーク614,764,544バイト、OOM なしを記録した。格納実装の変更なし。

**追加照合（§16.7・§22.3 の固定長照合における辺方向）：** PostgreSQL 18.7 の公開要求で、必須の全方向・左向き・右向きの構文を組み合わせた332件と、左右いずれかの有向形 `G043` を含む252件に一致した。有向・無向の並行辺と自己ループ、1パス内・コンマ区切り・句間の辺変数の再使用、任意照合の NULL、短縮形と明示形の相関 `EXISTS`、RLS、66項の反復を照合した。JSONB は有向のみで比較した。`pg18-minimum-mixed-orientations.sql` は単独で再現でき、同名の `-verified.log` に関連 SQL 回帰4件とピーク1,313,067,008バイト、OOM なしを記録した。辺方向の実装は変更していない。

**並行差分（§14.9 の連続入力整列後に置けない形式）：** 固定長の `gql.request` は連続入力整列の後に未知の識別子、単独の波括弧付きクエリ、誤配置の `USE`・`NEXT`・`SESSION CLOSE` などがあれば状態説明付きの `42000` を返す。明示形の `EXISTS` 内では後続のデータ変更も不正。後続の単純な `OPTIONAL MATCH` は有効で、認識できる任意形式の `0A000` と直接 SQL の診断は維持した。先の辺方向照合と同じゲストで `query_graph_ddl` が通過した。

**最新差分（`GG01` の辺ラベル照合、§16.8・§21.3・§22.5）：** 辺の `label` 列に非決定的な ICU 照合順序を設定しても、GQL は復号後のラベル名を完全一致で比較する。以前は PostgreSQL 18.7 の両格納形式で、大小文字や正準等価な Unicode 表記の異なる辺まで一致したり、`OPTIONAL MATCH` が NULL を補わなかったりした。旧ログで20件の不一致、修正後は照合順序変更前後の52件すべてが一致。うち48件は Flagger 報告なし。決定的な既存列の索引と、非決定的な列に作成した `COLLATE "C"` 索引は、実際の計画で選ばれた。格納形式の変更はない。

**並行差分（§14.9 の連続入力整列後に置いた閉じ括弧）：** `gql.request` は固定長照合の連続入力整列の後に余分な `]`／`)` があれば、入れ子の明示クエリでも状態説明付きの `42000` を返す。両格納形式で正常系8件・不正系16件が一致（計12件が2 MiBちょうど）。直接 SQL と未対応の `FINISH` は `0A000` のまま。

再現は `pg18-minimum-edge-label-collation.sql` に `pg18-minimum-sort-delimiters.sql` を続け、`-v strict_result=true` で実行する。`pg18-minimum-edge-label-collation-suite.log` は SQL 27件、分離22件、TAP 90件と両照合を記録した。2 GiB ゲストのピークは1,429,458,944バイト、OOM なし。最低適合全体、診断・実装定義の棚卸しは引き続き未完了。

**追加照合（§16.3 の結合前の固定長照合）：** `pg18-minimum-fixed-match-qualification-strict.log` は PostgreSQL 18.7 の両格納形式で、拡張報告のない44件に一致した。再宣言された名前を局所候補から読むマップ・述語、継承のみの名前、空入力と任意照合の NULL 補完、明示形と短縮形の `EXISTS` を確認。結合できない候補でも到達した比較不能は `22G04`、空入力でも後続の束縛を使う式は状態説明付き `42000`。共有フィクスチャに続く `pg18-minimum-fixed-match-qualification.sql` を `-v strict_result=true` で実行する。照合の実装は変更していない。

**並行差分（§18.1・§24.6 の空のグラフ型）：** 公開要求で受理するインライン型と名前付き型の空定義 `{}` を、`gql.flag` が開き波括弧に `PGGQL_EMPTY_GRAPH_TYPE` として報告する。要求の受理、通常の空ではない型の ISO フラグと、最低適合で選んだ開放型 `ANY` は変更しない。`pg18-minimum-fixed-match-qualification-baseline.log` の `query_graph_ddl` で、各型が実際に作成されること、拡張位置、対照の報告を確認した。§24.6 全体は未完了。

**最新差分（§20.23・`IL013` のクラス0の連結境界）：** ICU と PostgreSQL の Unicode 版が一致する場合、NFC の左オペランドでは正準分解を持たないクラス0の文字より前を再検査しない。右の先頭とは引き続き合成する。旧 `pg18-minimum-zero-class-concat-baseline.log` では、ハングルの中声・終声を8,192回反復すると約1.7秒、2 MiBちょうどの8件は4秒の制限で中断した。最終 `pg18-minimum-zero-class-concat-verified.log` は PostgreSQL 18.7 の両格納形式で拡張報告のない12件（うち8件が2 MiBちょうど）を照合し、131,072文字の結果、先頭のハングルとベンガル文字の合成、超過1文字で状態説明付き `22001` を確認した。2 MiB の要求は最も遅いもので約18 ms。先行の幅広い Unicode・混在結合クラスの照合、`query` と TAP 90件も通過した。共有フィクスチャに続けて `pg18-minimum-zero-class-concat.sql` を `-v strict_result=true` で実行する。ICU の Unicode 版が異なる場合の実行時間は引き続き未検証。

**並行差分（§4.7.3・§14.9 の入力整列後に置いた `WHERE`）：** 固定長 `MATCH`／`OPTIONAL MATCH` の連続する入力整列の後に `WHERE` が現れたら、未対応機能ではなく状態説明付きの `42000` を返す。公開要求の両格納形式で、旧 `0A000` の6件（空の照合、`OPTIONAL MATCH`、明示形の `EXISTS`）と、既に `42000` だった4件を確認した。有効な `OPTIONAL MATCH` の対照は1行の `TRUE`。直接 SQL と任意の `FINISH` の診断は変えない。共有フィクスチャと `pg18-minimum-sort-continuation.sql` で再現でき、`-verified.log` に `query`・`query_graph_ddl`・`query_fixed_paths` と幅広い集約入力整列の通過を記録した。

**最新差分（§20.23・`IL013` の混在結合クラス）：** PostgreSQL と同じ Unicode 版の ICU がある場合、幅広い連結で正準分解を持たない結合文字と空文字の連続を、同一クラス内の順序を保ってまとめる。分解後の長さで途中結果の上限を保証できない箇所は個別に評価する。一時メモリは各正規化後に解放し、非 NFC のまま保持する規則、U+0000 の境界、段階ごとの切り詰めを変えない。

旧 `pg18-minimum-mixed-combining-marks-baseline.log` は、クラス202・230の2文字を8,192回連結すると両レイアウトの設定で約2秒、65,536回では2 GiB ゲストの OOM kill で接続断となったことを記録した。最終 `pg18-minimum-mixed-combining-marks-verified.log` では PostgreSQL 18.7 の両格納形式の照合行で、拡張報告のない24件（うち12件は2 MiBちょうど）が一致。文字数上限131,072の結果、先頭文字の合成、同一クラス内の順、U+0000、空文字、末尾空白、正準分解による長さ超過 `22001` を確認した。2 MiB の要求の実行は測定時に最大約16 ms。先行180件と192組の Unicode 照合、集約・整列の照合、SQL 27件、分離22件、TAP 90件も通過し、ピーク1,438,326,784バイト、OOM なし。共有フィクスチャに続けて `pg18-minimum-mixed-combining-marks.sql` を `-v strict_result=true` で実行する。ICU の Unicode 版が異なる場合と、まとめられない長い正規化境界の実行時間は未検証。

**先行差分（§16.17・§20.9 の幅広い集約オペランド）：** 固定長の入力整列で、単独の集約と複合キーの両方に、幅広い `CASE`、`COALESCE`、取り込んだ算術式を渡せる。幅広い集約オペランドを SQL に変換する前に型を決めるため、旧 JSONB グラフでも数値の `CASE` を誤って JSONB のまま `SUM`／`AVG` に渡さない。`pg18-minimum-wide-sort-aggregate-operand-baseline.log` の両形式12件で要求・Flagger が `54000`。最終 `pg18-minimum-wide-sort-aggregate-operand-verified.log` の28件は拡張報告なしで一致した。419,422回の加算を含む2 MiBちょうどの2件は、最後の項で状態説明付き `22012`。正確数と binary64 の整列、`RETURN SUM`、入れ子の先頭キー、静的 `42000`、NULL 警告12件と短絡を照合した。次段の照合の後までキー評価を遅らせない。先行の照合に続けて `pg18-minimum-wide-sort-aggregate-operand.sql` を `-v strict_result=true` で実行する。関連 SQL 3件も通過し、2 GiB ゲストのピークは1,312,059,392バイト、OOM なし。

**先行差分（§16.17・§20.9 の幅広い集約付き入力整列キー）：** 固定長・非選択型の公開要求と Flagger で、集約を含む複合キーを一括評価できる。集約と SQL へのフォールバックは整列段の現在行ごとに評価し、NULL 除外の `01G11` を維持する。`pg18-minimum-wide-aggregate-input-sort-verified.log` は PostgreSQL 18.7 の両格納形式で、拡張報告のない38件と任意構文の対照4件、整列の警告24件、1バイト超過の両 API による拒否を記録した。2 MiBちょうどの2件は実際に集約の比較を連ねたキー。先頭、`MATCH` 間、連続段、相関 `EXISTS`、`MIN(n).idx`、参照を返すキーと行順を確認した。後続の空照合で到達エラーは消えず、先行入力が空でも静的エラーは消えない。終端キーと直接 SQL は変更なし。

共有フィクスチャの最初の `COMMIT;`、`pg18-minimum-aggregate-declared-type.sql`、`pg18-minimum-gg01-stored-float.sql` に続けて `pg18-minimum-wide-aggregate-input-sort.sql` を `-v strict_result=true` で実行する。最後の照合はフィクスチャに行を追加する。先行48件と格納型の照合、`query`・`query_graph_ddl`・`query_fixed_paths` が通過した。2 GiB ゲストのピークは1,311,662,080バイト、OOM なし。

**並行差分（不正なカタログプログラムの診断）：** SQL の列定義リストが付いていても、カタログ文全体の構文を先に検査し、不正な文には状態説明付きの `42000` を返す。正しいカタログ文は引き続き列定義リストを拒否する。後続の `DROP GRAPH` が不完全なら、先行する作成の SQL DDL イベントトリガーが実行されないことを `query_graph_ddl` で確認した。

**先行差分（§20.9・`ID095` の単位表集約）：** 一括評価する `SUM` は `INTEGER` 引数を `BIGINT` の範囲に広げて後続の式に渡す。短い式では既に正しかった `-SUM($int_min)` が、520個の比較を連ねた射影では誤って `22003` になっていた。`MIN`／`MAX` の入力型、正確な `AVG`、NULL の警告や評価の短絡は維持。`pg18-minimum-aggregate-declared-type-verified.log` は PostgreSQL 18.7 の両格納形式で拡張報告のない48件（うち余白で2 MiBちょうどにした2件）、`01G11` 4件、`query`・`query_graph_ddl`・`query_fixed_paths` の通過を記録した。2 GiB ゲストのピークは1,311,924,224バイト、OOM なし。共有フィクスチャに続けて `pg18-minimum-aggregate-declared-type.sql` を `-v strict_result=true` で実行する。

**並行差分（§14.3・§14.9 の不完全な読取りと `GG01` の格納型）：** 固定長 `MATCH` の後に入力整列が連続し `RETURN` なしで終わる要求は、波括弧付きや65段の場合も状態説明付き `42000`。`query_graph_ddl` の有効な対照では従来どおり結果が返る。`pg18-minimum-gg01-stored-float.sql` では、格納した binary64 の `0.1` は正確数の `0.1` と不一致、binary64 引数と一致し、旧 JSONB の十進数代替値は逆の結果になった。インライン述語も一致件数が1対0だった。両形式で Flagger の報告はない。日英の点検表に、無損失の必須プロパティ型を保持できる候補は `native-typed-v3` であり、旧 JSONB は互換用であることを記録した。格納済みの数値型や U+0000 は旧形式から復元できず、最低適合全体は未完了。

**最新差分（§20.23 の Unicode・計算した一次式の長い連結）:** 固定長要求と Flagger で、通常の項数上限を超える平坦な `||` は、対応範囲の繰り返し一次式を初出順の一覧と出現順の列に分けて取り込む。対象は非 ASCII・U+0000 リテラル、パラメーター、照合プロパティ、それらを使う対応済みの文字列関数・条件式・括弧付きの式。集約、`EXISTS`、未対応の一次式は重複排除しない。異なる一次式の上限、圧縮前の幅で決める述語計画の適用範囲、直接 SQL の上限を維持する。相関本体の共有は取り込んだ出現順をリテラルの可変スロットに置換しない。

短いチェーンと同じく、全一次式を評価した後で NULL を判定し、非 NULL なら元の順に連結する。NFC の入力同士は PostgreSQL の正規化を使い、U+0000 や安全な境界の内側だけを処理する。ASCII 以外の安全な境界と同一結合クラスの最適化には、PostgreSQL と同じ Unicode 版の既存 ICU ビルドを使う。非 NFC の入力、U+0020 の段階ごとの切り詰め、到達する一次式のエラーを維持する。

旧 `pg18-minimum-wide-unicode-concat-baseline.log` は、幅520と2 MiBちょうどの96件で要求・Flagger が `54000` になったことを記録した。最終 `pg18-minimum-wide-unicode-concat-verified.log` は PostgreSQL 18.7 の両格納形式で180件（うち60件は2 MiBちょうど）、短い連結との Unicode 結果192組、先行918件、SQL 27件、分離22件、TAP 90件が通過。2 GiB ゲストのピークは1,438,724,096バイト、OOM なし。`pg18-minimum-signed-grouped-width.sql` の最初の `COMMIT;` に続けて `pg18-minimum-wide-unicode-concat.sql` を `-v strict_result=true` で実行する。同じ集合の一次式を異なる順に使った相関本体、Hangul の結合、U+0000、到達時の `22001`・`22011`・`22G03` と静的 `42000`、1バイト超過の拒否を確認した。

**並行差分（カタログ権限の事前検査と開示）:** `gql.create_graph(text)` の実行権限がない場合、書込み可能な開放グラフの句列や置換では、削除の DDL イベントトリガーが発生する前に SQL の `42501` を返す。イベントトリガーからロールバックされないシーケンスを進める回帰試験と、削除だけなら発生する対照が `query_graph_ddl` で通過した。直接 SQL は変更しない。日英の §24.5.2／§24.6 に、カタログパス、セッションの認可識別子と SQL の実効権限、空結果と結果省略、Flagger の認識と実行受理の違いを追記した。診断、開示と最低適合全体は未完了。

**先行差分（ASCII リテラルの長い連結）:** 固定長要求と Flagger は、括弧なしの連結で通常の項数上限を超える連続 ASCII リテラルを、文字数上限以内の単位にまとめる。旧 `pg18-minimum-flat-concat-baseline.log` の20件の `54000` を解消した。`pg18-minimum-flat-concat-parity.log` は両格納形式で66件（うち22件は2 MiBちょうど）を照合した。先行の述語・条件型・入力整列822件も通過した。`pg18-minimum-flat-concat-verified.log` では SQL 27件、分離22件、TAP 90件が通過し、2 GiB ゲストのピークは1,438,121,984バイト、OOM なし。共有フィクスチャに続けて `pg18-minimum-return-scope.sql` と `pg18-minimum-flat-concat.sql` を実行する。

**追加照合（§14.11 の `RETURN *`）:** 両格納形式の拡張報告のない30件が一致。列のない作業表と継承名だけの相関クエリでは、未選択の分岐内でも状態説明付き `42000`。列のある空表は0行、`RETURN ALL *` は名前の昇順で列を返した。ローカルな列だけを使う相関展開、匿名照合の多重度、単位表の集約も確認した。この点検によるコード変更はない（`pg18-minimum-return-scope.sql`、`pg18-minimum-flat-concat-verified.log`）。

**追加照合（§4.2.3.2 の接続断）:** PostgreSQL 18.7 の両格納形式で、ロック待ちの `gql.request` 読取りと、遅延制約トリガーで待機させた SQL の `COMMIT` のローカル接続を切断した。libpq は4件すべてで `PGRES_FATAL_ERROR`、`CONNECTION_BAD`、サーバー SQLSTATE なし。通常の読取り対照は `00000`。カタログ要求の `00001` はコミットではなく、その後の SQL コミットは応答が失われても別接続では確定済みだった。`40003`／`08007` は GQL クライアントによる検出・報告を区別し、後者の対象は GQL コミットコマンド（`GT01`）。SQL ブリッジには変換するクライアントがないことを日英のクエリー文書に開示した。証跡は `pg18-minimum-client-transport.log`、再現は共有フィクスチャと同名の `.c` を libpq でリンクする。2 GiB ゲストのピーク629,452,800バイト、OOM なし。実装変更は不要だった。

**追加照合（字句とカタログの事前検査）:** PostgreSQL 18.7 の公開要求で、両格納形式計396件が一致した。`White_Space` の全25文字を読取り・カタログ文の区切りに使い、ブロックコメントは内容に `/*` があっても最初の `*/` で終わった。§21.3 が指定する双方向制御文字9文字はコメントと未エスケープの文字列で状態説明付き `42000`、文字列の Unicode エスケープでは受理された。U+061C・U+200E・U+200F はこの9文字に含まれず、コメントと文字列で受理された。2 MiB ちょうどの不正なカタログ要求18件について、巻き戻らないシーケンスをイベントトリガーから更新する方法で、SQL DDL が一度も開始しないことを確認した。再現は共有フィクスチャに続けて `pg18-minimum-lexical-front-door.sql`。証跡は同名の `.log`、ピーク629,334,016バイト、OOM なし。実装変更は不要だった。

**追加照合（§24.5.3／§24.6 の経路計画設定）:** PostgreSQL 18.7 で15件を照合した。JSONB では通常の列挙、深さごとに隣接先を共有する列挙、幅優先探索が、同じ64本の3ホップの最短経路を返した。`auto_explain` の入れ子 SQL に実際の方式が現れた。圧縮隣接表はグラフを明示した直接 `gql.query` で使われ、同じ設定の `gql.request` では使われなかった。Flagger の構文報告と位置は設定によらず一致した。照合した量化要求は型付き格納で一貫して `0A000`。これは任意構文の制限であり、設定差ではない。拡張報告のない固定長の対照はすべて17行で、両格納形式で一致した。`pg18-minimum-flagger-path-options.sql` は単独で再現可能。証跡は同名の `-verified.log`、ピーク629,903,360バイト、OOM なし。実装変更は不要だった。

**追加照合（§24.5.3／§24.6 の固定長計数設定）:** `pg_gql.enable_fixed_cycle_count`／`pg_gql.enable_fixed_leaf_count` の切替えを PostgreSQL 18.7 で42項目照合した。両格納形式で、アンビエント要求のグループ化しない `COUNT(*)` は99,840行の `1`、明示的な全体グループでは1行の `99840`。JSONB で、従来のグループ化を指定した直接 SQL のサイクル集約と、公開要求の明示的な葉集約が実際に選択されたことを DEBUG 記録で確認した。無効時も結果・NULL グループキー・別個の参照の計数は同じで、空のグループ結果は `02000`、超過した文字列キーへの到達時は、葉集約の有無ともに状態説明付き `22001`。Flagger は計画設定を報告せず、構文上の `GA05`／`GV19`／`GQ15` と従来のグループ化を別に報告した。型付き格納でのグループキーの `CAST` は両設定で `0A000`（この任意構文の制限であり、計画設定の差ではない）。`pg18-minimum-flagger-fixed-count-options.sql` は単独で再現可能。証跡は同名の `-verified.log`、ピーク629,899,264バイト、OOM なし。実装変更は不要だった。

**追加照合（`IL013` の照合済みスカラープロパティ）:** PostgreSQL 18.7 の公開要求で、拡張報告のない78件（うち39件は2 MiBちょうど）が一致した。4バイトの Unicode 文字を131,072文字格納した値は両形式で利用でき、JSONB で末尾に U+0020 を1文字追加すると、到達した比較、マップ、NULL 判定、条件式、計算した参照元、入力整列、相関・非相関 `EXISTS` の射影で状態説明付き `22001`。空の照合と未選択分岐では検査しない。`pg18-minimum-signed-grouped-width.sql` の最初の `COMMIT;` に続けて `pg18-minimum-il013-property-read.sql` を実行する。証跡は `pg18-minimum-il013-property-read-verified.log`。実装変更は不要だった。文字列を使う全境界の点検ではない。

**最新差分（幅広い算術の `NULL` リテラルと数値の型結合）:** 既存の算術の取込みに、加減算の右項または乗除算の後続因子として `NULL` リテラルを加えた。加減算は該当する左側を、乗除算は項全体の演算を抑止する。括弧付きの独立した一次式、後続の到達する積、静的な比較型の検査は省略しない。

数値の型結合（§22.18～§22.19、`IL011`）の短い形と幅広い条件式336件が先に一致した。その後の `pg18-minimum-iw019-conditional-contexts-captured.log` で、`NULL` リテラルの後続因子を含む28件の `54000` を再現した。最終 `pg18-minimum-iw019-conditional-contexts-verified.log` は PostgreSQL 18.7 の両格納形式で、射影・句とインラインの述語・プロパティマップ・入力整列・相関クエリの計672件（うち224件は2 MiBちょうど）が拡張報告なしで一致したことを記録した。未選択の正確数・型付き NULL・除算が宣言上の位取りに寄与し、`NULLIF` が第1オペランドの位取りを保つことを、積の到達時の `22003`（小数部16,383桁超過）で区別した。`22012`・`42000` と NULL による抑止も照合した。先行2,988件と SQL 27件、分離22件、TAP 90件が通過。2 GiB ゲストのピーク1,428,058,112バイト、OOM なし。共有フィクスチャに続けて `pg18-minimum-iw019-conditional-contexts.sql` を `-v strict_result=true` で実行する。ファイル名の `iw019` は当初の監査名で、数値規則は文字列・参照の共通型の選択 `IW019` と区別する。

**先行差分（句・インライン述語とプロパティマップの算術）:** 固定長・非選択型の公開要求と Flagger で、通常のオペランド数を超えた対応範囲の加減算・乗除算を取り込み、元の順に評価する。異なるオペランド数には述語の既存上限を適用し、計画の適用範囲は圧縮前の幅で判断する。短い式、直接 SQL、異なる算術列を持つ `EXISTS` の区別を維持した。

旧 `pg18-minimum-captured-predicates-baseline.log` の48件の `54000` を解消した。最終 `pg18-minimum-captured-predicates-verified.log` は PostgreSQL 18.7 の両格納形式で、拡張報告のない72要求（うち24件は2 MiBちょうど）が一致したことを記録した。句・インライン・マップ・相関 `EXISTS` で、NULL の抑止、到達時の `22012`・`22G04`、空入力でも発生する静的な `42000` を照合した。先行2,868件と SQL 27件、分離22件、TAP 90件も通過。2 GiB ゲストのピーク1,428,221,952バイト、OOM なし。共有フィクスチャに続けて `pg18-minimum-captured-predicates.sql` を `-v strict_result=true` で実行する。短い述語を多数含む別の2 MiB 照合も両格納形式で通った（句・インライン各22,794分岐、入れ子15,419分岐、結果 `8`／`0` と1バイト超過、`pg18-minimum-captured-predicates-short-sharing.log`）。

**先行差分（入力 `ORDER BY` キーの算術）:** 固定長・非選択型の要求と Flagger で、入力整列キーの集約外の式に、射影と同じ上限付きの算術の取込みを適用した（集約のオペランドは最新差分で追加）。短い加減算、終端 `ORDER BY`、直接 SQL は従来経路のまま。先頭、最後の `MATCH` の後、連続する整列、`MATCH` の句間、相関 `EXISTS` 内で確認した。後続の照合が空でも先行する整列の到達エラーは発生する。

旧 `pg18-minimum-captured-input-sort-baseline.log` の52件の不一致を解消した。最終 `pg18-minimum-captured-input-sort-suite.log` は PostgreSQL 18.7 の両格納形式で、拡張報告のない78要求（うち26件は2 MiBちょうど）の一致を記録した。行順、NULL による左項の抑止、到達時の `22012`・`22G04`、空入力でも発生する静的な型・束縛エラー `42000` を照合した。先行の算術幅2,502件、入力整列段48件、SQL 27件、分離22件、TAP 90件も通過。2 GiB ゲストのピーク1,439,227,904バイト、OOM なし。共有フィクスチャと先行の照合に続けて `pg18-minimum-captured-input-sort.sql` を `-v strict_result=true` で実行する。フィクスチャに行を追加するので最後に実行する。

**先行差分（独立した乗除算の後続 `CASE` 因子）:** 固定長射影の長い乗除算で、単純なスカラー値と対応する条件からなる探索／単純 `CASE` を後続因子にできる。選ばれた型のまま、項全体の NULL 判定後に元の順で演算する。別の因子が NULL なら乗除算と項に属する単項符号は抑止するが、`CASE` の内部比較や括弧内の独立した符号の評価は抑止しない。

旧 `pg18-minimum-captured-case-product-factors-baseline.log` の156件の不一致を解消した。最終 `pg18-minimum-captured-case-product-factors-suite.log` は PostgreSQL 18.7 の両格納形式で、最上位、相関 `EXISTS`、520分岐の外側 `CASE` の270件（うち90件は2 MiBちょうど）が拡張報告なしで一致したことを記録した。binary64 の丸め、乗除算順、選ばれた文字列の変換を抑止する NULL、到達時の `22001`・`22003`・`22012`・`22G03`・`22G04` と静的な `42000` を照合した。先行2,232件と SQL 27件、分離22件、TAP 90件も通過。2 GiB ゲストのピーク1,438,420,992バイト、OOM なし。共有フィクスチャと先行の幅照合に続けて `pg18-minimum-captured-case-product-factors.sql` を `-v strict_result=true` で実行する。

**先行差分（加減算の右項にある `CASE` の複合条件）:** 探索 `CASE` の `AND`・`OR`・`NOT`、括弧付きの条件の真理値判定、単純 `WHEN` のカンマ区切りの候補・比較・NULL 判定を、固定長射影の右項やその積の因子で取り込む。条件と候補列全体で予算を共有し、異なる候補列を混同しない。通常のパーサーで演算子の優先順位を解決し、短絡する候補は実行しないが、静的な比較型・ブール型の不一致は省略しない。

旧 `pg18-minimum-captured-case-additive-predicates-baseline.log` の162件の不一致を解消した。最上位、相関 `EXISTS`、520分岐の外側 `CASE` について、PostgreSQL 18.7 の両格納形式で、拡張報告のない243件（うち81件は2 MiBちょうど）が一致した。UNKNOWN、比較や文字列長検査の到達・短絡、静的な `42000` を照合した。先行1,989件と SQL 27件、分離22件、TAP 90件も通過。2 GiB ゲストのピーク1,438,740,480バイト、OOM なし。共有フィクスチャと先行の幅照合に続けて `pg18-minimum-captured-case-additive-predicates.sql` を `-v strict_result=true` で実行する。証跡は同名の `-suite.log`。

**先行差分（加減算の右項にある `CASE`）:** 固定長射影の右項全体やその積の因子に、比較・NULL 判定・探索条件の真理値判定と単純なスカラー値からなる `CASE` を繰り返せる。本体全体で同じ式かどうかを判定し、異なる分岐や符号を混同しない。末尾側の NULL が抑止する比較やプロパティ読取りは実行せず、静的な型検査は省略しない。

旧 `pg18-minimum-captured-case-additions-baseline.log` の174件の不一致を解消した。最終 `pg18-minimum-captured-case-additions-suite.log` は PostgreSQL 18.7 の両格納形式で、最上位、相関 `EXISTS`、520分岐の外側 `CASE` の261件（うち87件は2 MiBちょうど）が拡張報告なしで一致したことを記録した。binary64 の丸め、算術の符号と順序、到達時の `22001`・`22G03`・`22G04`、評価を省略しても発生する `42000` を照合した。先行1,728件と SQL 27件、分離22件、TAP 90件も通過。2 GiB ゲストのピーク1,438,023,680バイト、OOM なし。共有フィクスチャの後、既存の幅の照合に続けて `pg18-minimum-captured-case-additions.sql` を `-v strict_result=true` で実行する。

**先行差分（加減算の先頭にある `CASE` のブール条件）:** 探索 `CASE` は単純なブール入力、比較、NULL・真理値判定、`AND`・`OR`・`NOT` の組合せを取り込む。単純 `CASE` は1つの `WHEN` に並べた複数の単純なオペランドを元の順に調べる。ブール条件全体も共有のノード予算に含める。先に評価した条件で結果が決まれば後続条件を実行しないが、静的な比較型・ブール型の不一致は省略せず、到達した動的値とは区別する。

旧 `pg18-minimum-captured-case-conditions-baseline.log` は短い対照99件が通り、長い式198件で要求・Flagger が `54000` になった。最終 `pg18-minimum-captured-case-conditions-suite.log` は PostgreSQL 18.7 の両格納形式で、拡張報告のない297件（うち99件は2 MiBちょうど）が一致したことを記録した。最上位、相関 `EXISTS`、520分岐の外側 `CASE` で、UNKNOWN、短絡、到達時の `22001`・`22G03`・`22G04` と、評価を省略しても発生する `42000` を照合した。先行1,431件、SQL 27件、分離22件、TAP 90件も通過。2 GiB ゲストのピーク1,438,281,728バイト、OOM なし。再現は下記と同じデータ準備に続けて `pg18-minimum-captured-case-conditions.sql` を `-v strict_result=true` で実行する。データを更新するため既存の幅の照合と組み合わせる場合は最後に実行する。

**先行差分（探索／単純 `CASE` を含む加減算の先頭式）:** 固定長射影の先頭式に、比較・NULL 判定と単純なスカラー値からなる `CASE` を置ける。すべての分岐で共有する入力予算を維持する。条件は数値に変換せず比較し、NULL の右項や先行する真の分岐によって実行されないプロパティの文字列長は検査しない。ただし宣言された比較型の不一致は評価前に `42000`。参照型のパラメーター、計算した比較オペランド、任意の結果式は取込みの範囲外。

旧 `pg18-minimum-captured-case-seeds-baseline.log` は短い対照が通り、長い式で150件の不一致を記録した。実装途中の `-static-first.log` では、末尾側の NULL で静的な比較型エラーを隠す16件を検出した。最終 `pg18-minimum-captured-case-seeds-suite.log` は、PostgreSQL 18.7 の両格納形式で、拡張報告のない297件（うち99件は2 MiBちょうど）が一致したことを記録した。最上位、相関 `EXISTS`、520分岐の外側 `CASE` で、選択した `FLOAT` の丸め、文字列同士の比較、到達時の `22001`・`22G03`・`22G04`、評価を省略しても発生する `42000` を照合した。先行1,134件と SQL 27件、分離22件、TAP 90件も通過。2 GiB ゲストのピーク1,438,146,560バイト、OOM なし。再現は下記と同じデータ準備に続けて `pg18-minimum-captured-case-seeds.sql` を `-v strict_result=true` で実行する。JSONB データを更新するので、既存の幅の照合と組み合わせる場合は最後に実行する。

**先行差分（`COALESCE`／`NULLIF` を含む加減算の先頭式）:** 固定長射影で、リテラル・パラメーター・直接のプロパティからなる `COALESCE`／`NULLIF` を先頭や先頭の算術式に置ける。先頭式全体のノード数を制限し、分岐ごとの構文解析予算を総入力数の代わりにしない。末尾側の NULL が先行項と先頭式を抑止する場合は、その比較も実行しない。

旧 `pg18-minimum-captured-conditional-seeds-baseline.log` は短い対照が通り、長い式で122件の不一致を記録した。最終 `pg18-minimum-captured-conditional-seeds-suite.log` は PostgreSQL 18.7 の両格納形式で、拡張報告のない新規201件（うち67件は2 MiBちょうど）の一致を記録した。最上位、相関 `EXISTS`、520分岐の外側 `CASE` で、選択した型、binary64 の丸め、先頭の正確数の位取り、到達・未到達の比較や文字列長、未束縛の `42000` を照合した。先行933件、SQL 27件、分離22件、TAP 90件も通過。2 GiB ゲストのピーク1,438,257,152バイト、OOM なし。再現は下記と同じデータ準備に続けて `pg18-minimum-captured-conditional-seeds.sql` を `-v strict_result=true` で実行する。データを更新するため他の検証の後に実行する。

**先行差分（`COALESCE`／`NULLIF` の加減算の右項）:** 固定長射影で、加減算の右項やその積の因子に、対応する単純な入力だけを取る `COALESCE`／`NULLIF` を繰り返せる。右項は末尾側から調べ、最後の NULL が抑止する左側の比較や計算を実行しない。JSONB の入力は未検査のまま評価器に渡し、実際に読むプロパティだけ文字列長を検査する。文字列パラメーターは比較に使え、未選択なら数値の型を変えない。選択した文字列を数値演算で消費すると `22G03`。複合引数、任意の先頭式や条件式、他の式文脈は引き続き点検する。

旧 `pg18-minimum-captured-conditional-additions-baseline.log` は短い対照が通り、長い式で要求84件・Flagger 96件が `54000` になった。実装途中のログ `-length-first.log` と `-framed-first.log` では、短い対照との差として未到達の文字列長検査4件と、文字列候補への静的な `42000` 24件を検出した。最終 `pg18-minimum-captured-conditional-additions-suite.log` は拡張報告のない195件（うち65件は2 MiBちょうど）、先行738件、SQL 27件、分離22件、TAP 90件の通過を記録した。PostgreSQL 18.7 の両格納形式で最上位・相関 `EXISTS`・520分岐の外側 `CASE` を確認し、JSONB では短い対照と同様に到達した長さ超過だけが状態説明付き `22001` となった。2 GiB ゲストのピーク1,438,113,792バイト、OOM なし。再現は下記と同じデータ準備に続けて `pg18-minimum-captured-conditional-additions.sql` を `-v strict_result=true` で実行する。データを更新するため他の検証の後に実行する。

**先行差分（`NULLIF` の後続因子）:** 固定長射影の長い乗除算で、単一プロパティ・要求パラメーター・対応する数値リテラル・単独の `NULL` からなる2引数の `NULLIF` を後続因子にできる。比較が真でない場合は第1オペランドの型を保つ。比較自体は一次式内で評価するため、別の NULL 因子は積の演算を抑止しても、内部の比較不能 `22G04` を隠さない。加減算の右項は直前に記録した。

旧 `pg18-minimum-captured-nullif-factors-baseline.log` は短い対照が通り、長い式で要求108件・Flagger 120件が `54000` になった。最終 `pg18-minimum-captured-nullif-factors-suite.log` は PostgreSQL 18.7 の両格納形式で、拡張報告のない180件（うち60件は2 MiBちょうど）の一致を記録した。同じ第1引数でも異なる比較相手を区別し、最上位、相関 `EXISTS`、520分岐の外側 `CASE` で、選択した `FLOAT` の丸め、異なる数値型間の等値比較、到達時の `22G03`／`22G04`、NULL ガード、未束縛の `42000` を照合した。先行558件、SQL 27件、分離22件、TAP 90件も通過。2 GiB ゲストのピーク1,437,843,456バイト、OOM なし。再現は下記と同じデータ準備に続けて `pg18-minimum-captured-nullif-factors.sql` を `-v strict_result=true` で実行する。

**先行差分（`COALESCE` の後続因子）:** 固定長射影の乗除算で、`*COALESCE(n.absent,$step)` のような計算を後続因子にできる。引数は照合済みの単一プロパティ、要求パラメーター、対応する数値リテラルに限る。同じ式を一次式として取り込み、選ばれた型のまま、項全体の NULL 判定を経て元の順に演算する。

旧 `pg18-minimum-captured-coalesce-factors-baseline.log` は短い対照が通り、長い式で要求84件・Flagger 96件が `54000` になった。最終 `pg18-minimum-captured-coalesce-factors-suite.log` は両格納形式で拡張報告のない144件（うち48件は2 MiBちょうど）の一致を記録した。最上位、相関 `EXISTS`、520分岐の外側 `CASE` で、選択順と binary64 の丸め、NULL でのゼロ除算・型変換の抑止、到達時の `22G03`、未束縛名の `42000` を照合した。先行672件、SQL 27件、分離22件、TAP 90件も通過。2 GiB ゲストのピーク1,437,949,952バイト、OOM なし。再現は下記と同じデータ準備に続けて `pg18-minimum-captured-coalesce-factors.sql` を `-v strict_result=true` で実行する。

**最新差分（括弧付きの加減算の右項）:** 固定長射影で `+(n.rank + $step)` や `+$step*(n.rank + $step)` を繰り返す場合も、単純な先頭値・算術に続けて取り込める。右項の一次式を末尾側から調べ、最初の NULL が抑止する左側は計算しない。残る符号・乗除算・加減算は元の順に適用する。計算しない右項でも未束縛名などは解析時に検出する。単純なオペランド以外の先頭式や、右項内の任意の入れ子算術は未対応。

旧 `pg18-minimum-captured-group-factors-baseline.log` の残り8件を解消した。最終 `pg18-minimum-captured-group-additions-suite.log` は PostgreSQL 18.7 の両格納形式で、拡張報告のない216件（うち72件は2 MiBちょうど）が一致した。最上位、相関 `EXISTS`、520分岐の外側 `CASE` で結果・位取り、binary64 の丸め、先行計算の抑止、到達時の `22012`・`22G03`、静的な `42000` と状態説明を照合した。先行456件、SQL 27件、分離22件、TAP 90件も通過。2 GiB ゲストのピーク1,438,134,272バイト、OOM なし。再現は下記と同じデータ準備に続けて `pg18-minimum-captured-group-additions.sql` を `-v strict_result=true` で実行する。

**最新差分（括弧付きの後続因子）:** 固定長射影の長い乗除算で、`*(n.rank - $step)` のように照合済みの単一プロパティ、要求パラメーター、対応する数値リテラルを `+`・`-`・`*` でつないだ括弧付きの因子を取り込む（§20.21）。異なる括弧内の計算は項全体の NULL 判定より前にそれぞれ評価し、外側の符号・乗除算は元の順に適用する。計算した参照元や条件式の因子はこの変更の範囲外。

旧 `pg18-minimum-captured-group-factors-baseline.log` の40件の `54000` のうち、この乗除算の差分で32件を解消した。残り8件の `+(n.rank + $step)` と `+$step*(n.rank + $step)` は直近の加減算差分で扱う。

`pg18-minimum-captured-group-factors-suite.log` は、PostgreSQL 18.7 の両格納形式で最上位・相関 `EXISTS`・520分岐の外側 `CASE` の198件（うち66件は2 MiBちょうど）が拡張報告なしで一致したことを記録した。同じプロパティから始まる異なる括弧式、括弧内で生じる `FLOAT` の丸め、項の NULL で抑止されるゼロ除算、独立して到達する `22G03`・`22012` と状態説明、短絡を確認した。先行258件も一致し、SQL 27件、分離22件、TAP 90件が通過。2 GiB ゲストのピーク1,437,573,120バイト、OOM なし。再現は下記と同じデータ準備に続けて `pg18-minimum-captured-group-factors.sql` を `-v strict_result=true` で実行する。

**最新差分（固定長射影の長い算術）:** `gql.request` の入れ子の射影でも、繰り返す乗除算・加減算を外側の射影と同じ評価器で順に実行する。乗除算の先頭には条件式や括弧付きの算術を置ける。先頭の独立した計算は項全体の NULL 判定より前に評価し、その後の演算順は変えない。短い式、直接 SQL、異なるオペランドの予算は維持した。同一の本体は共有できるが、取り込んだ演算列をオペランド一覧だけで同一視することはない。

旧 `pg18-minimum-captured-nested-arithmetic-baseline.log` の24件の `54000` を解消した。`pg18-minimum-captured-nested-arithmetic-suite.log` は、PostgreSQL 18.7 の両格納形式で拡張報告のない48件（うち16件は2 MiBちょうど）の一致を記録した。単位表・照合済み束縛・相関束縛、積の符号と加算結果、空入力、NULL での抑止、到達時の `22012` と状態説明、直接 SQL の上限と両 API の1バイト超過拒否を含む。先行132件、SQL 27件、分離22件、TAP 90件も通過した。2 GiB ゲストのピーク1,437,990,912バイト、OOM なし。再現は下記と同じデータ準備に続けて `pg18-minimum-captured-nested-arithmetic.sql` を `-v byte_limit=2097152 -v require_success=true` で実行する。

計算した先頭因子は、旧 `pg18-minimum-captured-product-seed-baseline.log` の24件の `54000` を解消した。最終 `pg18-minimum-captured-product-seed-suite.log` では、最上位・相関 `EXISTS`・520分岐の外側 `CASE` で、拡張報告のない126件（うち42件は2 MiBちょうど）が両格納形式で一致した。binary64 の丸め、先頭での独立した `22012`、到達時の `22G03`、NULL による抑止を確認した。先行180件と全回帰も再確認し、ピーク1,437,888,512バイト、OOM なし。再現は同じデータ準備に続けて `pg18-minimum-captured-product-seed.sql` を `-v require_success=true` で実行する。一般の後続因子や他の式文脈は引き続き点検する。

**追加照合（`IW021` と条件式で選んだ数値）:** PostgreSQL 18.7 の両格納形式で、拡張報告のない84要求が一致した。うち28件は外側 `CASE` に異なる58,554分岐を含む2 MiBちょうどの要求。探索／単純 `CASE`、`COALESCE`、`NULLIF` の動的な結果から、最小 `INTEGER`／`BIGINT` の符号反転 `22003`、乗算における位取り16,383の動的整数値の縮小、端数や `BIGINT` を超える整数値の位取り維持を照合した。静的な正確数、選択された `FLOAT`、NULL ガード、括弧付きの独立評価と短絡を対照にした。ネイティブで格納できない一般の正確数は要求パラメーターから、JSONB では照合プロパティからも供給した。`pg18-minimum-iw021-choice-operands-distinct.log` のピークは659,709,952バイト、OOM なし。再現は下記と同じデータ準備に続けて `pg18-minimum-iw021-choice-operands.sql` を `-v require_success=true` で実行する。データを更新するため他の検証と分ける。実装変更は不要だった。§4.12.6／§22.20 全体の実装・検証ではない。

**追加照合（診断の発生条件）:** PostgreSQL 18.7 の両格納形式で、拡張報告のない48要求（うち24件は空白で2 MiBちょうど）を照合し、不一致はなかった。未束縛は空入力・未選択分岐・入れ子でも状態説明付き `42000`。明示的な型付き NULL、存在しない開放プロパティ、文脈型のない射影 NULL は区別し、大小文字や見た目の似た文字だけが異なる名前は別々に解決した。暗黙の `TRIM` はタブを残し、動的な数値オペランドへの到達時だけ状態説明付き `22G03` を返した。`22027` は明示的な除去文字列（`GF06`）の長さ検査で、複数文字の `GF05` とは別。`2201E`／`2201F` は `GF03`。`42002` の診断レコード規則を未束縛名の発生条件とはみなさず、クライアント側の接続断検知に関わる `40003`／`08007` は要求の完了通知と区別して日英のクエリ文書に記録した。再現は下記と同じデータ準備に続けて `pg18-minimum-diagnostic-applicability.sql` を実行する。証跡は `pg18-minimum-diagnostic-applicability-baseline.log`、ピーク629,592,064バイト、OOM なし。実装変更は不要だった。必須診断全体は未確認。接続断は冒頭に追記した。

**最新差分（動的な条件式の `FLOAT`）:** JSONB 格納を読む固定長 `gql.request` で `CASE`／`COALESCE` が `FLOAT` を選ぶと、算術の手前で正確数へ変わらず、`NULLIF` を経由しても binary64 の丸め・範囲・ゼロの符号を保つ。選ばれた JSONB スカラーを `FLOAT` に強制せず、未選択の候補も従来どおり評価しない。互換の `jsonb` SQL 結果型を指定した場合は評価・整列・重複除去の後に変換する。直接 SQL と既存の明示的 `CAST` の単純な経路は維持した。この修正は一般の複合値や型候補の優先順位を実装するものではない。

旧 `pg18-minimum-conditional-float-carrier-baseline.log` は、JSONB で加算後の比較が偽、または符号反転が `22003` になった15件を記録した。同ログのパラメーター名に予約語を使った6件は不具合件数に含めない。`pg18-minimum-conditional-float-carrier-suite.log` では、PostgreSQL 18.7 の両格納形式で、拡張報告のない108要求（うち36件は2 MiBちょうど）が一致した。負のゼロと符号反転後の正のゼロのビット列、計算した参照元、入れ子クエリ、未選択の算術範囲超過の抑止、互換の SQL 結果型とキャストの7件も照合した。先行の168例、SQL 27件、分離22件、TAP 90件が通過。2 GiB ゲストのピーク1,437,876,224バイト、OOM なし。再現は `pg18-minimum-signed-grouped-width.sql` の最初の `COMMIT;` に続けて `pg18-minimum-conditional-float-carrier.sql` を `-v byte_limit=2097152 -v require_success=true` で実行する。

**最新差分（プロパティと要素参照の宣言型）:** 固定長 `gql.request` の注釈で、プロパティが要素参照を含まないことを両格納形式で検査する（§20.11、`IV011`）。単一束縛や計算した参照元から読んだプロパティと要素を比較する、条件式の結果に混在させる、またはプロパティを次のアクセスの参照元とする式は、空入力や未選択分岐でも状態説明付きの `42000` を返す。`NULLIF` では照合束縛を持たない参照型のパラメーターとの比較も評価前に検査する。格納値の変換と直接 SQL の診断は変更しない。

`pg18-minimum-property-reference-domain-baseline.log` の JSONB 70件の `0A000` と、`pg18-minimum-property-reference-extended-baseline.log` の `NULLIF` 3件（`42804`／`22P03`）を解消した。最終 `pg18-minimum-property-reference-suite.log` は PostgreSQL 18.7 の両格納形式で、射影・句とインラインの述語・入力整列・入れ子の射影、ノード・辺・参照型パラメーター、単純 `CASE` の比較候補と単位表の極値を含む計362例（うち92例は2 MiBちょうど）の一致を記録した。先行の文字列比較390例、SQL 27件、分離22件、TAP 90件も通過した。ピーク1,452,498,944バイト、OOM なし。再現は同じノードデータの準備に続けて `pg18-minimum-property-reference-domain.sql` と `pg18-minimum-property-reference-extended.sql` を `-v byte_limit=2097152` で実行する。

**最新差分（SQL 受け渡し型と条件式の宣言型）:** 固定長 `gql.request` の `CASE`／`COALESCE` が、無損失の文字列と動的な JSONB の結果候補を持つ場合、選ばれた JSONB の論理値・正確数・文字列は元の型族のまま `gql.property_scalar` に収める。文字列を必要とする演算だけが `22G03` を返し、通常の比較は型族に応じて `22G04` を返す。配列・オブジェクトはこの受け渡し型の範囲外。直接 SQL は変更しない。

旧 `pg18-minimum-conditional-string-carrier-boundary.log` は、未選択の `'x'` を同じ長さの `'\u0000'` に替えると JSONB で `22G03` または `42000` になる90対（うち30対は境界）を記録した。修正後の `pg18-minimum-conditional-string-carrier-suite.log` は、PostgreSQL 18.7 の両格納形式で720要求（うち240件は2 MiBちょうど）の差がなく、さらに60要求（うち20件は境界）で実際の数値・論理値・文字列バイト列・NULL、短絡、到達時の診断が期待どおりだった。先行646例、SQL 27件、分離22件、TAP 90件も通過。ピーク1,454,002,176バイト、OOM なし。再現は同じデータの準備に続けて `pg18-minimum-conditional-string-carrier.sql` と `pg18-minimum-conditional-string-values.sql` を `-v byte_limit=2097152` で実行する。後者は検証用データを更新するため最後に実行する。

追加の `pg18-minimum-conditional-string-residual-required.log` では、計算した参照元からのプロパティ読取り、入れ子の手続き、単位表の `MIN` と `COUNT`、`DISTINCT` と別名による整列を組み合わせ、両形式で拡張報告のない48要求（うち16件は2 MiBちょうど）が一致した。同じデータの準備に続けて `pg18-minimum-conditional-string-residual.sql` を `-v byte_limit=2097152` で実行する。ピーク674,840,576バイト、OOM なし。初回 `-residual-baseline.log` の12件の不一致は `PGGQL_VERTICAL_AGGREGATE_SUBEXPRESSION` に該当する2形式であり、必須範囲の48件とは分けて記録した。

条件式の値を直接 `DISTINCT`、別名による終端整列、入力整列に使う形と、`NULLIF`、算術、切出し長、真理値テストとの組合せも点検した。両格納形式で実際の行順、数値・無損失文字列・NULL、短絡、`22G03`／`22G04` と状態説明が全120要求（うち40件は2 MiBちょうど）で一致し、Flagger の拡張報告もなかった。`pg18-minimum-conditional-string-result-consumers-verified.log` は、この120件と上記48件をまとめて再確認した。ピーク749,047,808バイト、OOM なし。再現は同じデータの準備に続けて `pg18-minimum-conditional-string-residual.sql` と `pg18-minimum-conditional-string-result-order.sql` を `-v byte_limit=2097152 -v require_success=true` で実行する。追加の実装修正は不要だった。

**先行差分（条件式の無損失文字列）:** 固定長 `gql.request` の一括評価で、U+0000 を含む文字列と JSONB の照合プロパティを、探索／単純 `CASE` や `COALESCE` の結果候補に混在させられる。選択値の比較はそのまま行い、文字列の U+0000 と短絡を維持する。JSONB の結果候補の型族を保つ修正は直前に記録した。直接 SQL は変更しない。

旧ログ `pg18-minimum-conditional-nul-baseline.log` は JSONB の520分岐で `54000` とゲストの OOM kill を記録した。修正後は PostgreSQL 18.7 の両格納形式で、公開 `gql.request` の計380例（うち100例は2 MiBちょうど）が一致した。射影、句とインラインの述語、入力整列、入れ子の射影、`NULLIF`・正規化・文字数、到達時の `22G03` と状態説明、Flagger の非報告を含む。`pg18-minimum-conditional-nul-verified.log` は先行の360例、SQL 27件、分離22件、TAP 90件の通過も記録した。ピーク1,452,572,672バイト、OOM なし。再現は同じノードデータの準備に続けて `pg18-minimum-conditional-nul.sql` と `pg18-minimum-conditional-nul-width.sql` を `-v byte_limit=2097152` で実行する。最低適合全体は未完了。

**追加照合（無損失文字列の比較）:** 両格納形式で公開 `gql.request` の計390例（うち130例は2 MiBちょうど）が一致した。U+0000 を照合済みの文字列と左右両順で比較し、`UCS_BASIC` の非正規化、NULL、`NULLIF`、単純 `CASE` の比較候補、短絡、到達時の `22G04` と未到達でも静的な `42000` を確認した。`pg18-minimum-framed-string-comparison{.sql,-verified.log}`（`-v byte_limit=2097152`、直前と同じデータ、ピーク629,657,600バイト、OOMなし）。実装修正は不要だった。診断の点検表では、§20.8 のキャスト警告 `01004` と、§9.2 の明示的なグラフ切替え・データ変更に依存する診断を、最低範囲の直接の結果長・読取り専用カタログの診断と分けた。

同じ文字列を使う整列・重複除去でも計36例（うち12例は2 MiBちょうど）が一致した。U+0000、U+0020、U+00A0、重複文字列、NULL を混在させ、入力整列・終端の別名整列の行順、`DISTINCT` の値のバイト列を昇順／降順で照合した。`pg18-minimum-framed-string-order{.sql,-baseline.log}`（同じ準備、`-v byte_limit=2097152`、ピーク629,329,920バイト、OOMなし）。実装修正は不要だった。

**追加照合（幅広いプロパティマップの値式）:** PostgreSQL 18.7 の両格納形式で、公開 `gql.request` のノード・辺マップの計384例（うち128例は2 MiBちょうど）が一致した。探索／単純 `CASE`、`COALESCE`、正規化判定、文字列・正確数・NULL の照合、到達時の `22G03`／`22G04` と状態説明、短絡、Flagger の非報告を含む。最上位、後続の `MATCH`、明示的な `EXISTS` クエリ、グラフパターン略記を確認した。`pg18-minimum-wide-map-values-node-edge.log` のピークは724,041,728バイト、OOM なし。再現は同じノードデータの準備に続けて `pg18-minimum-wide-map-values.sql` を `-v exact_boundary=true` で実行する。初回 `-baseline.log` の24件は、後続 `MATCH` にラベルを付けず、自然結合前の候補にも述語が適用されることを見落とした期待値の誤り。実装修正は不要だった。

**最新差分（探索 `CASE`・`COALESCE` 内のプロパティ正規化判定）:** 固定長 `gql.request` の射影・述語では、単純 `CASE` や `EXISTS` の有無ではなく、既存の一括評価器が処理できるかで幅広い式を計画する。直接 SQL と、一括評価できず SQL に残す部分の予算は変更しない。

`pg18-minimum-wide-searched-boolean-baseline.log` の JSONB 射影・入れ子の射影で再現した24件の `54000` を解消した。最終ログ `pg18-minimum-wide-searched-boolean-verified.log` は、PostgreSQL 18.7 の両格納形式で、射影・句とインラインの述語・入力整列・入れ子の `EXISTS` の計360例（うち120例は2 MiBちょうど）の一致を記録した。論理否定や真理値テストで包む形、数値への到達時の `22G03` と説明、短絡、Flagger の非報告も含む。先行288例、SQL 27件、分離22件、TAP 90件も通過。2 GiB ゲストのピークは1,453,391,872バイト、OOM なし。再現は同じデータの準備に続けて `pg18-minimum-wide-searched-boolean.sql` を `-v max_width=2097152` で実行する。

同じ一括評価を単位表の `COUNT` と組み合わせると、JSONB で4件の `0A000` を再現した。一括評価の SQL を持つスカラー入力を、独立したスカラープログラムと同様に外側の段階付き式に渡すよう修正した。`pg18-minimum-wide-boolean-set-mix-verified.log` で計72例（うち24例は2 MiBちょうど）が両形式で一致し、NULL 除去の警告30件も照合した。先行の360例、SQL 27件、分離22件、TAP 90件も再確認した。2 GiB ゲストのピークは1,453,912,064バイト、OOM なし。再現は同じデータの準備に続けて `pg18-minimum-wide-boolean-set-mix.sql` を `-v byte_limit=2097152` で実行する。

**追加照合（プログラムの結果種別と診断）:** PostgreSQL 18.7 の両格納形式で、公開 `gql.request` の値、結果種別、完了状態、英語の状態説明、個別の警告件数と順序を計32例照合し、不一致はなかった。空の外側結果では警告より `02000` が優先し、空の `EXISTS` 本体だけでは外側の状態は変わらない。短い式と照合値を読む520分岐の一括評価で、入れ子の警告を確認した。警告に続く `22012` では成功通知を出さず、短絡・実行前の注釈エラー・カタログ結果の省略も一致した。再現は同じデータの準備に続けて `pg18-minimum-program-diagnostics.sql` を `-v extended=true` で実行し、`check-pg18-minimum-program-diagnostics.py pg18-minimum-program-diagnostics-extended.log 32` で検査する。OOM なし、ゲストは削除済み。必須の診断全体を確認したわけではない。

**追加照合（§22.19 の正確数の共通型）:** PostgreSQL 18.7 の両格納形式で、型付き正確数パラメーターを使う短い条件式と520分岐の外側 `CASE` 内で、値・位取り・診断を計48例照合した。未選択の正確数や型付き NULL、未選択のゼロ除算の宣言上の位取り、`NULLIF` の第1オペランドの位取り、空入力や動的な候補と混在する際の `42000` が一致した。任意機能 `GL04` の小数点付きリテラルは使っていない。`pg18-minimum-iw019-conditional-scales{.sql,-baseline.log}` を、同じデータ準備に続けて再現できる。一般の型結合全体の確認ではない。

**追加照合（非算術の動的プロパティ）:** `pg18-minimum-dynamic-predicate-contexts{.sql,-baseline.log}` の16式を、通常の射影、520分岐の `CASE`、句とインラインの述語、入力整列、入れ子の `EXISTS` で確認した。PostgreSQL 18.7 の両格納形式で計192例が一致し、真理値・NULL、`UCS_BASIC` の空白を補わない比較、単純 `CASE` の正規化判定、NUL 付き文字列、`22G03`／`22G04` と状態説明、未選択分岐を含む。各式の形の点検であり、動的な型候補全体の確認ではない。再現は `pg18-minimum-signed-grouped-width.sql` の最初の `COMMIT;` に続けて実行する。

**追加照合（静的 Flagger の開示）:** §24.6 に関し、パーサーが明示的に報告する `PGGQL_` の27識別子を日英文書に対応付けた。従来は名称を明記していなかった9件について、PostgreSQL 18.7 で報告する文字位置と対照での非報告を確認した（`pg18-minimum-flagger-disclosure{.sql,.log}`）。既知の報告 ID の照合であり、未検出の拡張や処理選択肢がないという結論ではない。

`pg18-minimum-flagger-processing-options-verified.log` は、§24.5.3／§24.6 の処理選択肢のうち `pg_gql.legacy_return_grouping` と `pg_gql.typed_open_graphs` の有効・無効を18項目で照合した。前者は直接 SQL の集約結果を変え、Flagger が `RETURN` の文字位置を報告するが、両格納形式で `gql.request` の単位表の結果は変えない。後者は直接 SQL の開放グラフ作成だけで格納形式を選び、公開要求ではどちらの設定でも `native-typed-v3` になる。同じデータの準備に続けて `pg18-minimum-flagger-processing-options.sql` で再現できる。ピーク629,551,104バイト、OOM なし。処理選択肢全体の監査は未完了。

**最新差分（非集約の複合入力キー）:** 固定長 `gql.request` と Flagger は、`EXISTS` や単純 `CASE` を含むかどうかだけでは、幅広い非集約の複合入力整列キーを拒否しない。一括評価と個別 SQL の共有予算は計画側で適用する。先頭と `MATCH` 間の整列では、一括評価に必要な入力行を評価器に渡す。直接 SQL の上限は変更しない。

`pg18-minimum-wide-input-sort-baseline.log` の14件の `54000` と `pg18-minimum-wide-input-sort-stages-alias-baseline.log` の8件の `42P01` を解消した。最終の `pg18-minimum-wide-input-sort-stages-verified.log` は、PostgreSQL 18.7 の両格納形式で探索 `CASE`・`COALESCE` と各整列段階の計90例（うち30例は2 MiBちょうど）の一致を記録した。先頭・`MATCH` 間・相関 `EXISTS`、スコープ外の束縛 `42000`、後続照合が空でも到達する `22012`／`22G04`、先行分岐による短絡を含む。先行272例、SQL 27件、分離22件、TAP 90件も通過した。2 GiB ゲストのピークは1,453,481,984バイト、OOM なし。再現は同じデータの準備に続けて `pg18-minimum-wide-input-sort-stages.sql` と `pg18-minimum-wide-input-sort.sql`（`-v require_fixed=true -v boundary=true`）を実行する。

**先行差分（幅広い単純 `CASE` を含む複合式）:** 固定長 `gql.request` では、単純 `CASE` が式の根にない場合も一括評価を選べる。`pg18-minimum-dynamic-simple-case-composition-baseline.log` の520分岐版で、両形式の入力整列と JSONB の射影に計24件の `54000` を再現した。修正後は括弧、否定、真理値テスト、等値比較、`COALESCE` を射影・句とインラインの述語・入力整列に置いた計240例が一致した。うち80例は2 MiBちょうど。短い式、520分岐、到達時の `22G03` と状態説明、Flagger の非報告を含む。`pg18-minimum-dynamic-simple-case-composition-verified.log` は先行の244例、SQL 27件、分離22件、TAP 90件の通過も記録した。2 GiB ゲストのピークは1,453,928,448バイト、OOM なし。再現は同じデータの準備に続けて `pg18-minimum-dynamic-simple-case-composition.sql` を `-v require_fixed=true -v boundary=true` で実行する。

`pg18-minimum-dynamic-simple-case-mixed{.sql,.log}` では、幅広い式を2つ含む要求を両格納形式で計32例照合した。うち16例は2 MiBちょうど。別名で整列する `DISTINCT`、入力整列と射影、句とインラインの述語、相関 `EXISTS` の複数列、短絡と到達時の `22G03` が一致し、Flagger は拡張を報告しなかった。ピーク629,895,168バイト、OOM なし。個別 SQL が必要な式との混在や、ほかの演算の幅は引き続き点検する。

**先行差分（幅広い単純 `CASE` の述語・入力整列）:** 固定長 `gql.request` は、`EXISTS` を含まない幅広い単純 `CASE` も句とインラインの述語、入力整列で一括評価する。JSONB の整列キーを生成する段階では、一括評価が使う照合束縛を SQL に含める。直接 SQL の整列キーの幅上限は維持した。

`pg18-minimum-dynamic-simple-case-placements-verified.log` は、PostgreSQL 18.7 の両格納形式で、句・インライン述語、入力整列、`EXISTS` 内の射影に2 MiBちょうどの55,185分岐を置いた16例を記録した。Flagger は拡張なし、文字列の結果と数値に対する状態説明付き `22G03` は全件一致。先行の射影36例と非算術192例、SQL 27件、分離22件、TAP 90件も通過した。2 GiB ゲストのピークは1,453,199,360バイト、OOM なし。`-alias-baseline.log` の JSONB 整列2件の `42P01` は解消した。再現は同じデータの準備に続けて `pg18-minimum-dynamic-simple-case-placements.sql` を実行する。

**先行差分（JSONB の選択値を使う単純 `CASE` の正規化判定）:** `gql.request` の固定長読取りで、`WHEN IS [NOT] [形式] NORMALIZED` を比較・NULL 判定と一括評価する（§19.7、§20.7）。幅が広い JSONB の単純 `CASE` は、手続き本体がなくても要求専用の評価器を使える。選択値を JSONB のまま一度だけ取得し、到達した正規化判定でだけ文字列として検査する。先行分岐で一致した場合は変換しない。直接 SQL は変更しない。

`pg18-minimum-dynamic-simple-case-width-{baseline,dispatch}.log` で、従来 JSONB の520分岐以上で `54000` となった12例と短い対照を含む計36例を PostgreSQL 18.7 の両形式で照合した。2 MiBちょうどで文字列の55,185件、NULL の61,678件、等値比較との混在34,951組、到達時の `22G03` と状態説明、未到達の正規化判定の抑止が一致した。非算術の192例も再確認し、SQL 27件、分離22件、TAP 90件が通過。2 GiB ゲストのピークは1,454,198,784バイト、OOM なし。再現は同じデータの準備に続けて `pg18-minimum-dynamic-simple-case-width.sql` を `-v require_fixed=true` で実行する。

**先行差分（区切り付きプロパティ参照を使う固定長算術）:** `gql.request` と `gql.flag` の圧縮経路では、束縛名とプロパティキーに区切りなし・バッククォート・二重引用符の名前を使える（§20.12、§20.21、§21.3）。通常の名前解析を使うので、エスケープ、予約語の検査、単独の二重引用符付き文字列との区別は維持する。

`pg18-minimum-captured-delimited-property-{baseline,verified}.log` の計16例で、PostgreSQL 18.7 の両格納形式を照合した。2 MiBちょうどの190,646加算は381,293になり、区切りの混在、キーのエスケープ、積、非数値 `22G03`、単独の文字列を加えた場合の `42000`、区切りなしの予約語キーの拒否も確認した。SQL 27件、分離22件、TAP 90件が通過。2 GiB ゲストのピークは1,453,543,424バイト、OOM なし。

**先行差分（Unicode 十進数字を使う固定長算術）:** `gql.request` と `gql.flag` の整数算術の圧縮は、ソースのバイト列ではなく字句解析済みの十進数字を数える（§20.21、§21.2）。ASCII と同じ式の形と桁数制限を適用し、ソース範囲、Flagger の文字位置、リテラルの型、直接 SQL は変更しない。

`pg18-minimum-unicode-arithmetic-width-{baseline,verified}.log` で、従来 `54000` になった幅の広い式を PostgreSQL 18.7 の両格納形式で照合した。2 MiBちょうどの699,046加算は1,398,093になり、4バイトの数字を使う積、単位因子、商の位取り1000、順次評価した `FLOAT`、ゼロ除数の `22012` と NULL 抑止、後続の `GL04` の位置も一致した。括弧付き符号の計40例も再確認し、SQL 27件、分離22件、TAP 90件が通過。2 GiB ゲストのピークは1,465,331,712バイト、OOM なし。

§24.5.2 の点検表を規格本体の実装定義項目 XML と突き合わせ、117件すべての識別子が日英の文書に現れることを確認した。識別子の記載は、適用範囲の判定や各選択の検証完了を意味しない。

**先行差分（括弧付き一次式の外側の符号）:** 固定長 `RETURN` の加減算・乗除算では、`-($p)`、`-(-$p)` や `-(1+2)` を繰り返し演算に取り込む（§20.21）。括弧の内外にある符号は別の演算として扱い、括弧内の独立したエラーと、外側の符号より先に左項を評価する規則を保つ。一般の計算済み一次式や、直接 SQL の上限は変更しない。

`pg18-minimum-signed-grouped-width-{baseline,verified}.log` の計40例で、PostgreSQL 18.7 の両格納形式で2 MiBちょうどの299,590右項、照合プロパティの数値と `22G03`、NULL 抑止、括弧内の `22003`、独立した除算の `22012`、括弧なしの二重符号の拒否を照合した。SQL 27件、分離22件、TAP 90件が通過。2 GiB ゲストのピークは1,453,277,184バイト、OOM なし。

**先行差分（加減算の右項の先頭にある単項符号）:** 固定長 `RETURN` では、先頭因子が `-$p` のような符号付きの右項も繰り返し演算として取り込む（§20.21）。減算直後の負号には、右項が単一因子なら区切りが必要で、乗除算項なら不要。NULL の右項による左辺の抑止と、後続の非 NULL 右項の単項演算は区別する。直接 SQL は変更しない。

`pg18-minimum-signed-additive-width-{baseline,verified}.log` で従来の `54000` と修正後を比較した。PostgreSQL 18.7 の両格納形式で、2 MiBちょうどの419,426右項、符号付き積・商、NULL 抑止と到達する `22003`・`22012`、短い式と同じ構文診断、コンパイル経路の `CASE`、`FLOAT` の負のゼロと正確数の位取り1000を照合した。SQL 27件、分離22件、TAP 90件が通過。2 GiB ゲストのピークは1,453,338,624バイト、OOM なし。

**先行差分（固定長算術の右項・因子の幅）:** `gql.request` と `gql.flag` で、繰り返す加減算の右項の種類、乗除算の因子の種類、加減算の一右項に含む因子の数を、個別の32件上限ではなく共有スカラー予算で制限する。単純な形は最大255件。符号や内部演算、別の右項も予算を消費する。演算のバイトコード形式、元の演算順、直接 SQL の上限は変更しない。

`pg18-minimum-captured-rhs-width-verified.log` は PostgreSQL 18.7 の両格納形式で、2 MiBちょうどの255種類のパラメーターを用いる375,870演算と、255因子の右項4,103回の加算を含む計18例の通過を記録した。255因子で最後が除算の回帰例では値と位取り1000を確認した。SQL 27件、分離22件、TAP 90件が通過。2 GiB ゲストのピークは1,465,774,080バイト、OOM なし、ゲストは削除済み。

**先行差分（グラフの削除要求でのカタログ種別検査）:** `gql.request` の `DROP GRAPH` は、名前がグラフ型を指す場合に状態説明付きの `42000` を返す（§4.7.3、§17.2）。`IF EXISTS`（任意の `GC05`）でも同じで、名前が存在しない場合の `01G03` とは区別する。先行する句で型を作成する場合も含めて実行前に検査し、先行句の SQL DDL イベントトリガーを発生させない。直接の `gql.execute_ddl` は変更しない。

`pg18-minimum-catalog-name-kind-{baseline,verified}.log` で、修正前に条件付き削除が書込み可能時は `01G03` で完了し、読取り専用時は `25G03` となる3形を再現し、修正後は両モードで `42000` になることを確認した。両格納形式で、二重の波括弧付きアンビエント読取りの1行と空結果、未完の波括弧、欠落パラメーター、カタログ句と混在する `NEXT` の拒否も追加照合した。PostgreSQL 18.7 の SQL 27件、分離22件、TAP 90件が通過。2 GiB ゲストのピークは1,454,120,960バイト、OOM なし。

**先行差分（条件式が返す正確数の宣言型）:** `gql.request` は探索／単純 `CASE`、`COALESCE`、`NULLIF` で、通常の `INTEGER` だけを返す場合も条件式の宣言型を一般の正確数とする（§20.7、§22.18～§22.19）。後続の単項反転はこの型を使い、裸の `INTEGER` の反転は従来どおり範囲を検査する。単に条件式の整数値を返すときに従来選べた SQL `integer` の受け渡し型は維持し、直接 SQL は変更しない。

`pg18-minimum-exact-conditional-type.sql` の計44例で、両格納形式の短い式、520分岐の式、入れ子の `EXISTS`、選択／未選択の演算エラーを照合した。修正前に両格納形式の短い式・幅広い式でそれぞれ5件の誤った `22003` を再現した（`pg18-minimum-exact-conditional-type-baseline.log`）。`pg18-minimum-exact-conditional-type-verified.log` は先行の文字列・算術境界と PostgreSQL 18.7 の SQL 27件、分離22件、TAP 90件の通過を記録した。2 GiB ゲストのピークは境界検証時750,309,376バイト、全回帰後1,466,695,680バイト、OOM なし。`NULLIF` のバイトコード変換を必要な整数型だけに絞った最終差分では、両格納形式の文字列・条件式100例と `query`／`query_graph_ddl` を再確認した（`pg18-minimum-exact-conditional-type-final.log`）。

**先行差分（動的な文字列オペランドの検査順）:** 固定長 `gql.request` の連結は、到達した動的な文字列一次式を連結演算の NULL 判定より先に検査する。`LEFT`／`RIGHT` は対象を評価してから長さを評価するので、不正な対象は長さが NULL やゼロ除算でも `22G03` を返す（§4.14.4、§20.23～§20.24）。NULL が連結の長さ超過や負の切り出し長の演算エラーを抑止する規則は維持する。通常の SQL 生成とバイトコードで、U+0000 を保持し、直接 SQL は変更しない。

`pg18-minimum-dynamic-string-primaries.sql` の短い式と520分岐の式を、両格納形式で計56例照合した。修正前に型付きの短い式と幅広い式でそれぞれ4件異なっていた（`pg18-minimum-dynamic-string-primaries-baseline-both.log`）。`pg18-minimum-dynamic-string-primaries-verified.log` は修正後の一致、先行の算術境界・診断例、PostgreSQL 18.7 の SQL 27件、分離22件、TAP 90件の通過を記録した。2 GiB ゲストのピークは境界検証時725,200,896バイト、全回帰後1,458,388,992バイト、OOM なし、ゲストは削除済み。

§21.3 の Unicode 16.0 識別子は `pg18-minimum-unicode-name-entrances.sql` で追加照合した。区切りなしの NFC・NFD・127文字の名前でグラフを作成・削除でき、Flagger は選択した `GC04`／`GG01` だけを報告した。型付き開放グラフのラベル・プロパティ・束縛・要求パラメーターの正例14件と、予約語の大文字正規形、書式制御、128文字の区切りなしの名前の拒否7件が通過した（`pg18-minimum-unicode-name-entrances.log`）。

PostgreSQL 18.7 Trixie の現行差分で `make test-unicode test-uca` を再実行した（`pg18-minimum-unicode-corpora-verified.log`）。Unicode 16.0 の正規化19,965行、XID 境界7,432件、大小文字2,981字、十進数字760字が一致した。ICU を既定とする DB で GQL が `UCS_BASIC` を使用することと、別の拡張 `gql.uca_compare` の CLDR 46 隣接比較204,518件・正準等価性59,895件も確認した。§24.2 の同期版の確認と、残る言語文脈での Unicode の点検は別に扱う。

**先行差分（両格納形式の動的な正確数）:** 旧 JSONB の固定長 `gql.request` でも、到達した正確数の算術オペランドを `INTEGER`、`BIGINT`、一般の正確数の順に選ぶ。最小整数の単項反転は型を広げず `22003`、整数を選んだ二項演算では位取りをゼロとして計算する。通常の SQL 生成、幅広い式のバイトコード、共有する固定長 `EXISTS` に適用し、後続 NULL による抑止と独立した括弧式の診断順を維持する。静的な正確数の位取り、プロパティの直接射影、直接 SQL は変更しない。

`pg18-minimum-iw021-legacy.sql` の15件ずつで、射影・句とインラインの述語・入力ソート・入れ子の `RETURN`、`INTEGER`／`BIGINT` の境界、非数値 `22G03`、選択後の位取りを PostgreSQL 18.7 の両格納形式で確認した。修正前の差は `pg18-minimum-iw021-legacy-baseline.log`。`pg18-minimum-iw021-legacy-verified.log` は先行の境界・診断例と SQL 27件、分離22件、TAP 90件の通過も記録した。2 GiB ゲストのピークは境界検証時726,675,456バイト、全回帰後1,458,298,880バイト、OOM なし、ゲストは削除済み。

**先行差分（符号付き因子・長い加算右項・独立した末尾の商）:** 固定長 `RETURN` の乗除算では、取り込んだパラメーターと照合プロパティにも単項符号を付けられる。符号を除いた一次式を先に読み、項全体の NULL 判定後、到達した因子に元の順で符号を適用する。括弧付きの符号や末尾因子内の十進整数の除算は独立して評価する。加減算の右項では、異なる右項で共有するスカラー項数の予算内で因子を取り込む。任意の計算済み因子や、入れ子の `EXISTS` への一般的なリプレイは引き続き対象外。

`pg18-minimum-captured-factor-residual.sql` で残っていた3件の `54000` は両格納形式で解消した。符号付きパラメーター171因子と五因子の加算右項51回は結果が一致し、末尾に括弧付きのゼロ除算を置いた255乗算は `gql.flag` が空で実行時は `22012`。`pg18-minimum-sort-defaults.sql` の最初の `COMMIT;` に続けて `pg18-minimum-captured-sign-boundary.sql` を実行し、2 MiBちょうどで符号付きパラメーター419,426因子、符号付き照合プロパティ233,012因子、五因子の右項190,648回など計28例を確認した。空入力では括弧内の商を評価せず、到達した `22003`・`22012`・`22G03`、NULL による抑止、正確数の位取り、`FLOAT` の負のゼロを維持した。両 API は1バイト超過を拒否した。

`pg18-minimum-captured-sign-verified.log` は先行の境界・診断例の再確認と、PostgreSQL 18.7 の SQL 27件、分離22件、TAP 90件の通過を記録した。2 GiB ゲストのピークは境界検証時706,932,736バイト、全回帰後1,437,876,224バイト。OOM なし、ゲストは削除済み。

**先行差分（長い乗除算と加減算の右積・右商）:** 入れ子の `EXISTS` の外にある固定長 `RETURN` は、単純な要求パラメーター・区切りなしの照合プロパティ・19桁以下の通常の十進整数・科学表記リテラルで始まる長い乗除算項に、最大32種類の因子を取り込む。個々の因子を括弧で囲め、対応する十進整数を `+`・`-`・`*` でつないだ括弧付き因子も対象。加減算の右項は最大32種類を取り込む。再結合せず元の順に演算し、同じ項の NULL は途中の `22003`、`22012`、旧 JSONB の変換を抑止する。括弧内の独立した計算は抑止しない。右項の演算は独立した左辺を評価した後で実行し、途中の NULL は後続の右項の演算を抑止しない。直接 SQL は変更しない。

両 API・両格納形式で、先行の `54000` 15形が通った。2 MiBちょうどの計40例では、非単位因子の乗算・除算各1,048,565回、照合プロパティ299,587因子、パラメーター積419,425項、括弧付き整数和349,521因子、三因子の右項139,806項、科学表記リテラル524,283乗算を確認した。入れ子の固定長 `RETURN` では正確数の先頭ゼロから始まる整数積を畳み、1,048,553乗算が通った。途中の丸め・`22003`・`22012` と NULL による抑止を維持し、両 API は1バイト超過を拒否した。再現は `pg18-minimum-sort-defaults.sql` の最初の `COMMIT;` に続けて `pg18-minimum-captured-product-boundary.sql`。

`pg18-minimum-captured-float-product-verified.log` は先行の混在加減算20例・診断順44例と、SQL 27件、分離22件、TAP 90件の通過も記録した。2 GiB ゲストのピークは境界検証時732,270,592バイト、全回帰後1,437,679,616バイト、OOM なし。評価コードは `GQL_BOOL_TERM_CAPTURED` で乗除算を従来の項ガードに接続する。加減算で NULL を含む場合、最後の NULL 右項までの左側を飛ばし、その後の右項の演算は実行する。

**先行差分（乗除算の NULL と診断順、混在加減算の整数リテラル）:** 通常の SQL 射影、幅広い条件式の評価コード、共有する固定長 `EXISTS` のいずれでも、旧 JSONB の数値一次式を生の値で NULL 判定する。数値への変換は演算に到達してから行う。括弧内で独立した一次式の評価エラーは抑止しない。右辺が `FLOAT` で左辺が正確数の加減算も、値を先に丸めず、右の乗除算項の演算より前に独立した左辺を評価する。直接 SQL は変更しない。

両格納形式で、未到達の変換を抑止する NULL、到達したゼロ除算 `22012`、到達した型変換 `22G03` を、短い式・520分岐の条件式・共有 `EXISTS` で計44例確認した。うち共有 `EXISTS` の12例は2 MiBちょうどで、両 API は1バイト超過を拒否した。再現は `pg18-minimum-sort-defaults.sql` の最初の `COMMIT;` に続けて `pg18-minimum-product-order.sql`。

入れ子の `EXISTS` の外にある固定長 `RETURN` の加減算は、要求パラメーター・照合プロパティと各19桁以下の通常の符号なし十進整数を、合わせて最大32種類取り込む。以前の `+$p+1`・`+n.rank+1` の128組は両 API とも通過した。追加の2 MiBちょうどの計8例では、パラメーターとリテラル419,427組、プロパティとリテラル233,012組、`FLOAT` の順次丸め419,424組、NULL で左辺を抑止する190,648組が両格納形式で通った。両 API は1バイト超過を拒否した。再現は `pg18-minimum-return-mixed-capture.sql`。

`pg18-minimum-product-order-and-literals-verified.log` は先行の境界12例、SQL 27件、分離22件、TAP 90件の通過を記録した。2 GiB ゲストのピークは境界検証時700,178,432バイト、全回帰後1,437,093,888バイト。OOM なし、ゲストは削除済み。

**先行差分（加減算の右辺に混在する照合プロパティと要求パラメーター）:** 入れ子の `EXISTS` の外にある固定長 `RETURN` は、要求パラメーターと区切りなしの `束縛.プロパティ` を同じ連鎖に最大32種類取り込む。プロパティは束縛名とプロパティ名の組で区別する。旧 JSONB は短い式でも生のプロパティを取り込み、右辺の NULL 判定と左辺評価の後、演算に到達したときにだけ数値に変換する。ネイティブ型付きと同じく、NULL があれば左辺のゼロ除算と未到達の型エラーを抑止し、左辺のゼロ除算に到達すれば `22012`、数値でないプロパティの演算に到達すれば `22G03` を返す。式の静的な型と束縛の検査は省略しない。

両格納形式で、旧来 `54000` だった混在加算128組・1,318バイトと異なる束縛のプロパティ128組・1,850バイトが通った。さらに2 MiBちょうどで、正確数の混在209,711組、異なる束縛149,792組、`FLOAT` の順次丸め209,709組、型付き NULL と欠落プロパティ各161,316組、明示 NULL 262,136組の計12例が通り、両 API は1バイト超過を拒否した。短い式、前段 `ORDER BY`、幅広い `CASE` も照合した。再現は `pg18-minimum-sort-defaults.sql` の最初の `COMMIT;` に続けて `pg18-minimum-return-mixed-capture.sql`。`pg18-minimum-return-mixed-capture-suite.log` は先行の単位因子付き10例、SQL 27件、分離22件、TAP 90件の通過も記録した。2 GiB ゲストのピークは境界検証時628,215,808バイト、全回帰後1,437,224,960バイト。OOM なし、ゲストは削除済み。

**先行差分（加減算の右辺の単位因子付きパラメーター）:** 入れ子の `EXISTS` の外にある固定長 `RETURN` では、捕捉した要求パラメーターを右辺で `1`・`-1` だけと掛け合わせる項も対象にする。元の構文項数で縮約の要否を判断し、積の符号を各加減算に反映する。位取り、`FLOAT` の順次丸め、右辺の `NULL` による左辺評価の抑止は変えない。割り算や単位でない因子を含む右項は通常どおり評価し、到達した `22012` を維持する。

両格納形式で2 MiBちょうどの計10例が通った。正確数419,427項、符号付きの異なるパラメーター174,761組、`FLOAT` の順次丸め174,760組、照合プロパティに続く419,421項、左辺のゼロ除算を `NULL` で抑止する419,427項。両 API は1バイト超過を拒否した。再現は `pg18-minimum-sort-defaults.sql` の最初の `COMMIT;` に続けて `pg18-minimum-return-unit-scaled-parameters.sql`。`pg18-minimum-return-unit-scaled-parameters-suite.log` は SQL 27件、分離22件、TAP 90件の通過を記録した。2 GiB ゲストのピークは境界検証時1,080,967,168バイト、全回帰後1,436,897,280バイト。OOM なし。

**先行差分（整数リテラルの混在乗除算と単位因子）:** 固定長 `RETURN` の加減算の右項に、各9桁以下の符号付き十進整数の乗除算が混在しても、途中値の絶対値が `int64` に収まり、末尾以外の除算が割り切れれば畳み込む。末尾の割り切れない商は位取り1000で丸めてから足す。入れ子の `EXISTS` の外で動的な先頭値に順次適用する際は、除算がすべて割り切れて最終値の絶対値が `int32` に収まる項だけを記録し、除算の有無を位取りとして各演算に渡す。先頭整数の `1`・`-1` による連続除算は、符号を保った単一の除算へ縮める。後続のゼロ除数や動的因子は元の乗除算項に残す。

両格納形式で2 MiBちょうどの14例が通った。混在項349,523加算、先頭の1,048,569除算、符号付き除算262,142組、正確数パラメーターに続く商524,284回、`FLOAT` の順次丸め262,142組、照合プロパティに続く混在項349,518回、末尾だけが割り切れない商349,523回。両 API は1バイト超過を拒否した。共有の固定長 `EXISTS` は出現ごとの除数を使い、後続 NULL によるゼロ除算の抑止と到達した `22012` も維持した。この段階のログ `pg18-minimum-return-mixed-literals-final.log` は SQL 27件、分離22件、TAP 90件の通過を記録した。2 GiB ゲストのピークは境界検証時1,081,774,080バイト、全回帰後1,436,966,912バイト。OOM なし。

入れ子の `EXISTS` の外では、先頭値が要求パラメーターか照合束縛の単一プロパティでも、`1`・`-1` だけを連続して掛ける形、または連続して割る形を一演算に縮める。同じ乗除算項の後続因子は元の位置に残す。初回の除算が起こす `22003`、`FLOAT` のゼロの符号、正確数の位取りを維持した。両格納形式でさらに2 MiBちょうどの計4例、要求パラメーター1,048,569乗算と照合プロパティ1,048,554除算が通り、両 API は1バイト超過を拒否した。再現は `pg18-minimum-sort-defaults.sql` の最初の `COMMIT;` に続けて `pg18-minimum-return-mixed-literals.sql`。最終ログ `pg18-minimum-return-unit-factors-suite.log` は SQL 27件、分離22件、TAP 90件の通過を記録した。2 GiB ゲストのピークは境界検証時1,082,171,392バイト、全回帰後1,436,954,624バイト。OOM なし。

**先行差分（異なる要求パラメーターを右辺に置く加減算）:** 入れ子の `EXISTS` の外にある固定長 `RETURN` では、加減算の右辺に連続する要求パラメーターを最大32種類まで取り込み、演算子と入力番号を記録する。宣言型と位取りは右辺の代表ノードから求め、実際の数値演算だけを元の順序で一つずつ適用する。いずれかの右辺が `NULL` なら左の値式は評価しない。未指定の入力は未選択分岐でも `42000`、非数値は空入力でも `42000`。

両格納形式で2 MiBちょうどの計8例が通った。正確数の交互349,523組、照合プロパティを左に置く349,518組、`FLOAT` と正確数が交互に現れる349,520組、左辺のゼロ除算を `NULL` で抑止する349,522組。両 API は1バイト超過を拒否した。32種類の入力、幅広い `CASE` 内での順次丸め、先行の単一入力と商の境界も再確認した。再現は `pg18-minimum-sort-defaults.sql` の最初の `COMMIT;` に続けて `pg18-minimum-return-interleaved-parameters.sql`。`pg18-minimum-return-interleaved-suite.log` は SQL 27件、分離22件、TAP 90件の通過を記録した。2 GiB ゲストのピークは境界検証時1,105,645,568バイト、全回帰後1,436,770,304バイト。OOM なし。

**先行差分（整数リテラルの単一除算）:** 整数リテラルで始まる固定長 `RETURN` の加減算の右項では、各9桁以下で単項符号を付けられる通常の十進整数同士の単一除算を、除数が非ゼロなら畳み込む。割り切れない商を既存の要求除算と同じ位取り1000で丸めてから足す。割り切れる商もその位取りを保つ。ゼロ除数、他の因子が続く商、先頭の除算、動的な先頭値への順次適用での商は対象外。到達時の `22012`、同じ乗除算項の後続 NULL による抑止、未選択の条件分岐が寄与する位取りを変えない。

両格納形式で2 MiBちょうどの計6例が通った。`+2/1` と `+1/3` は各524,284項、`MATCH` 後の符号付き商は174,759組。両 API は1バイト超過を拒否した。共有の固定長 `EXISTS` でも本体ごとの値を使った。再現は `pg18-minimum-sort-defaults.sql` の最初の `COMMIT;` に続けて `pg18-minimum-return-quotient-additions.sql`。`pg18-minimum-return-quotient-suite.log` は先行の積の境界、SQL 27件、分離22件、TAP 90件の通過も記録した。2 GiB ゲストのピークは境界検証時1,104,519,168バイト、全回帰後1,436,680,192バイト。OOM なし。

**先行差分（整数リテラルの乗算）:** 固定長 `RETURN` では、先頭の整数乗算連鎖と加減算の右にある整数積項も、必要に応じて項数上限より前に畳み込む。積の各因子は単項符号付きの通常の十進整数で9桁以下。先頭の連鎖だけは、最初の因子を19桁までそのまま残す。畳み込む部分の累積積の絶対値は `int64`、動的な先頭値への順次適用に使う積の絶対値はさらに `int32` に収まる必要がある。加減算の右項に除算が続く場合、その積は対象外。先頭の積に続く除算は同じ乗除算項に残るため、後続の NULL 因子によるゼロ除算の抑止を維持する。

両格納形式で2 MiBちょうどの計12例が通った。`+1*2` 524,284回、符号付き積174,759組、照合プロパティに続く積524,277項、一つの加算右項に1,048,568回の乗算、先頭から1,048,569回の乗算、積は収まるが合計が `int64` を超える104,856項。両 API は1バイト超過を拒否した。共有の固定長 `EXISTS` では本体ごとの畳み込み値を使い、到達したゼロ除算、および後続 NULL による抑止も確認した。再現は `pg18-minimum-sort-defaults.sql` の最初の `COMMIT;` に続けて `pg18-minimum-return-product-additions.sql`。`pg18-minimum-return-product-verified.log` は先行の算術境界と SQL 27件、分離22件、TAP 90件の通過を記録した。2 GiB ゲストのピークは境界検証時1,084,084,224バイト、全回帰後1,436,446,720バイト。OOM なし、使い捨てゲストは削除済み。

**先行差分（右辺が繰り返される加減算）:** 入れ子の `EXISTS` の外にある固定長 `RETURN` は、右辺に同じ要求パラメーターまたは区切りなしの `束縛.プロパティ` が続く場合、入力を一つにまとめ、演算子を元の順序で適用する。右辺が `NULL` なら左の値式は評価しない。異なる入力や乗除算が現れたら通常の解析へ戻る。両格納形式で2 MiBちょうどの計12例が通った。同じ正確数パラメーター699,046加算、`FLOAT` の結果を維持する349,520組の交互加減算、照合プロパティを左に置いた699,034加算、`NULL` パラメーター699,045加算、同じ照合プロパティ299,587加算、欠落プロパティ209,711加算。後者2種の `NULL` は左辺のゼロ除算を抑止し、未指定パラメーターは未選択分岐でも `42000`。両 API は1バイト超過を拒否した。

再現は `pg18-minimum-sort-defaults.sql` の最初の `COMMIT;` に続けて `pg18-minimum-return-repeated-parameter.sql`。`pg18-minimum-return-repeated-operand-verified.log` は先行の境界8例、SQL 27件、分離22件、TAP 90件の通過を記録した。2 GiB ゲストのピークは境界検証時1,079,685,120バイト、全回帰後1,436,848,128バイト。OOM なし、ゲストは停止済み。

**先行差分（パラメーター・照合プロパティに続く整数加減算）:** 入れ子の `EXISTS` の外にある固定長 `RETURN` では、先頭の要求パラメーターまたは照合束縛の単一プロパティに続く各9桁以下の通常の十進整数項を、項数上限に当たるときにバイトコードへ格納する。既存の二項演算を元の順序で一つずつ適用するので、合計を一度に加える場合と違い、途中の `22003`、`FLOAT` の丸め、開いた型の `IW021` を維持する。後続の乗除算はまとめない。通常の SQL 射影と幅広い条件式の一括評価で、同じ評価器を使う。再現は `pg18-minimum-sort-defaults.sql` の最初の `COMMIT;` に続けて `pg18-minimum-return-integer-replay.sql`。

両格納形式で、2 MiBちょうどの正確数・`FLOAT` パラメーター各1,048,569加算、照合プロパティ209,710組、欠落プロパティ1,048,553加算が通った。両 API は1バイト超過を拒否し、非数値プロパティには短い対照と同じ状態説明付き `22G03` を返した。後続の正確数パラメーターが `NULL` でも短絡しなかった既存の SQL 生成も修正し、短い式と長い式の両方で左側の `22003` を抑止した。`pg18-minimum-return-integer-replay-verified.log` は先行の境界26例、SQL 27件、分離22件、TAP 90件の通過を記録した。2 GiB ゲストのピークは境界検証時1,087,578,112バイト、全回帰後1,437,167,616バイト。OOM なし、ゲストは停止済み。

**先行差分（符号付き・19桁までの整数加減算）:** 固定長 `RETURN` の先頭加減算は、通常の十進整数リテラルを各19桁・単項符号付きまで畳み込む。途中値はソース上限から高々26桁なので、`int64` を超えた時点で累積値を `numeric` に広げても数値範囲のエラーを隠さない。後続の乗除算・その他のオペランドは通常どおり解析する。両格納形式で2 MiBちょうどの計8例が通った。単項負号から始まる1,048,569加算、10桁の190,646加算、累積値を広げる18桁の110,375加算、符号付き19桁を含む80,657組。両 API は1バイト超過を拒否した。共有の固定長 `EXISTS` でも、到達した出現箇所の符号付き合算値を使った。再現は `pg18-minimum-sort-defaults.sql` の最初の `COMMIT;` に続けて `pg18-minimum-return-signed-literal-additions.sql`。

`pg18-minimum-return-signed-literal-additions-verified.log` は先行の境界18例も再確認し、SQL 27件、分離22件、TAP 90件の通過を記録した。2 GiB ゲストのピークは境界検証時627,400,704バイト、全回帰後1,436,364,800バイト。OOM なし、ゲストは停止済み。

**幅監査の残件（一般の乗除算など）:** 従来の `+$p+$q` 128組・781バイト、`+1*2` 128回、先頭の `*1` 256回、`+2/1` 128回の再現は両 API とも通過した（`pg18-minimum-return-general-additions-baseline.sql`）。一般の連鎖を平坦に扱う場合、左結合の演算順、外側から評価する右側因子、NULL での独立な左辺評価の抑止、混在数値型と `IW021` を維持すること。一般の乗除算では、位取り・到達時の診断・乗除算項全体の NULL 判定を別途確認する。

`pg18-minimum-return-mixed-arithmetic-baseline.sql` で再現した7形はすべて通過した。最新の `pg18-minimum-mixed-additive-initial.log` にサイズと両 API の結果を記録した。

**短い混在加算の診断順:** 修正前の両格納形式の差は `pg18-minimum-mixed-additive-primary-order.{sql,log}`、修正後の一致は `pg18-minimum-mixed-additive-initial.log` に記録した。この修正は捕捉対象の平坦な加減算に限る。

**今回解消した再現（一般の乗除算）:** `pg18-minimum-captured-product-followup.sql` の、符号付き非単位因子171回（702バイト）、括弧付き先頭値・末尾因子（530・532バイト）、照合プロパティを因子とする加算右項128回（1,322バイト）、三因子の加算右項85回（612バイト）、括弧付き整数和128因子（785バイト）が両 API・両格納形式で通った。

`pg18-minimum-captured-factor-residual.sql` からは、科学表記リテラルの先頭値・因子（529・1,038バイト）、括弧付き整数積128因子（785バイト）、入れ子の固定長 `RETURN` の先頭ゼロからの255乗算（556バイト）も解消した。

同じ再現の符号付きパラメーター因子171回（1,386バイト）、五因子の加算右項51回（578バイト）、独立してゼロ除算する括弧因子に続く比較（534バイト）も冒頭の符号付き因子の差分で解消した。幅監査全体の完了を示すものではない。

同じ先行ログで再現した短い乗除算の診断差は修正済み。上限を緩和するときも、同じ項の NULL 判定を分断せず、左辺と右の乗除算項の演算順、各段での動的な数値型の選択と位取りを維持すること。

**先行差分（括弧・入れ子の整数加減算）:** `compact_literal_additions` は、固定長 `RETURN` の括弧付き因子、条件式、集合関数の引数、単位表・固定長照合の `EXISTS` 内でも、残りの構文解析予算を超える整数リテラルの先頭連鎖を畳み込む。入れ子では合算した部分のソース範囲を記録し、計画を共有しても各出現箇所の値を渡す。Flagger が集合関数の引数を `GQL_SCALAR_PROJECTION` として解析する経路にも適用する。両格納形式で2 MiBちょうどの計10例が通った。括弧付き1,048,555加算、選択する `CASE` 分岐1,048,553、`SUM` 引数1,048,567、単位表内1,048,553、固定長照合内1,048,535。両 API は1バイト超過を拒否した。2 MiBちょうどで、共有計画の2番目の本体だけにゼロ除算を置くと到達時は `22012`、短絡時はエラーなし。未選択分岐の型不一致は空入力でも `42000`。再現は `pg18-minimum-sort-defaults.sql` の最初の `COMMIT;` に続けて `pg18-minimum-return-nested-literal-additions.sql`。

`pg18-minimum-return-nested-literal-additions-verified.log` は先行の外側8例も再確認し、残り予算が減った括弧付き因子の255加算を含む SQL 27件、分離22件、TAP 90件の通過を記録した。2 GiB ゲストのピークは境界検証時627,355,648バイト、全回帰後1,436,057,600バイト。OOM なし、ゲストは停止済み。

**先行差分（平坦な整数リテラルの加減算）:** 外側の固定長 `RETURN` 項目を始める、各9桁以下の通常の十進整数リテラルの平坦な加減算は、項数上限に届く長さなら `compact_literal_additions` で畳み込む。2 MiBのソース長から全途中値が符号付き64ビット整数に正確に収まる。二項の正確数結果型を維持し、後続の乗除算・小数・その他のオペランドは通常どおり扱う。両格納形式で2 MiBちょうどの計8例が通った。単位表で1,048,569加算、固定長 `MATCH` 後で1,048,556加算、104,855組の交互加減算と最後の乗算、209,711減算。両 API は1バイト超過を拒否した。255・256・257・520加算、後続の小数の位取り、乗除算の優先順位、到達時の `22012`、単項負号前の区切り、直接 SQL の既存上限を確認した。再現は `pg18-minimum-sort-defaults.sql` の最初の `COMMIT;` に続けて `pg18-minimum-return-literal-additions.sql`。

`pg18-minimum-return-literal-additions-verified.log` は SQL 27件、分離22件、TAP 90件の通過を記録した。2 GiB ゲストのピークは1,436,217,344バイト、OOM なし。

**先行差分（`EXISTS` なしの幅広い参照射影）:** `MATCH` 後に520分岐の探索 `CASE` で受け取った参照を返却・比較・参照先読取りする約14,500バイトの要求は、両格納形式で拡張報告なしの `54000` だった。`resolve_result_expr` は `EXISTS` がなくても、この幅広い式を参照捕捉に対応する既存の評価経路に通す。ネイティブ型付きでは照合済み束縛との選択も可能。入れ子の `RETURN`、型付き NULL の選択と後続分岐の短絡を含む計11例が、両格納形式で2 MiBちょうど・59,915～59,917分岐まで通った。両 API は1バイト超過を拒否した。到達した `22012`、空入力でも異種参照を拒否する `42000`、不可視・削除済み参照はコピー可能だが到達した読取りでそれぞれ `42000`・`22G11` になることを確認した。

再現は `pg18-minimum-sort-defaults.sql` の最初の `COMMIT;` に続けて `pg18-minimum-return-mixed-width.sql`。`pg18-minimum-return-mixed-width-verified.log` は SQL 27件、分離22件、TAP 90件の通過を記録した。2 GiB ゲストのピークは1,436,057,600バイト、OOM なし。当時は単独の加算連鎖も3,041バイト（520加算）で両 API がパーサーの項数上限で `54000` を返した（`pg18-minimum-return-mixed-width-baseline.log`）。この形は上記の畳み込みで修正した。幅監査は継続する。

**追加監査（既定の整列）:** ICU が既定の PostgreSQL 18.7 で、ネイティブ型付き・旧 JSONB の各18件を拡張報告なしで照合した（§16.17、`IS001`）。固定長の入力整列と結果別名による末尾整列の両方で、NULL は昇順の末尾・降順の先頭。同じ値と複数の NULL の順序は第2キーで決まった。文字列の格納値・`CASE`・`TRIM` は SQL の既定順序 `a, B, Z` でなく `UCS_BASIC` の `B, Z, a` に従った（`pg18-minimum-sort-defaults.{sql,log}`）。実装変更なし。

**最新差分（固定長 `MATCH` 後の整列）:** 固定長・候補を選別しない要求では、`MATCH` の直後・句間・グループ化の前・固定長 `EXISTS` 内のいずれも、縮約後64段を超える整列を最大16段の SPI 文に分ける。`plan_read_page_batches` は全段を実行前に型検査し、`buffer_read_batches` は作業行と現在の順位だけをディスクに退避可能な一時関係で渡す。生成 SQL の構文木を使って各文に必要なパラメーターだけを割り当てる。入れ子は既存の分離 `EXISTS` を使い、現在の型付き捕捉と呼出し元のスナップショット・権限で到達時だけ実行する。空の先頭単位表と後続の無効なページ個数も区別する。`RETURN` のグループ化は入力整列キーの型を変えない。

両格納形式で2 MiBちょうどの12例が通った。外側の `RETURN` 前113,356段・句間113,354段・グループ化前の異なる算術キーを含む95,827段、固定長 `EXISTS` 内の非相関113,354段・相関付きの異なる算術キー72,694段・句間113,352段。両 API は1バイト超過を拒否した。64・65・256段、空入力と短絡、型検査 `42000`・結果記述子 `42804` の優先、状態説明付き `22012`、空入力に後続する不正な個数 `22G02`、異なる外側の束縛で異なる結果、`work_mem=64kB` の1,296行を確認した。直接 SQL は従来どおり64段まで。再現は `pg18-minimum-sort-defaults.sql` の最初の `COMMIT;`、`pg18-minimum-sort-read-batches.sql`、`sort_native` をホームグラフに戻して `SESSION CLOSE`、`pg18-minimum-sort-nested-read-batches.sql` の順。最低適合全体は未完了。

`pg18-minimum-sort-all-fixed-verified.log` は SQL 27件、分離22件、TAP 90件、両格納形式の呼出し元 RLS、到達した2行で各1件の `01G11` と主完了 `01G11`、空にした対照での警告なしと主完了 `00000` を記録した。2 GiB ゲストのピークは1,426,255,872バイト、OOM なし、ゲストは停止済み。

**先行差分（固定長 `EXISTS` 内の単位表）:** 要求の固定長・候補を選別しない `EXISTS` 内で、先頭の単位表の整列が縮約後64段を超える場合、最大32段ずつ SPI フラグメントに分ける。`plan_nested_initial_batches` が全段を型検査し、実際に到達した呼出しだけが `_run_initial_page_batches` で実行される。現在の外側の束縛を型付きで捕捉し、バッチ間で運ぶ作業状態は行の有無だけ。呼出し元のスナップショットと権限を使い、各計画を使用後に解放する。両格納形式で、相関なし139,807段・相関付き87,841段・外側の束縛を孫の `EXISTS` が読む87,838段の6例が2 MiBちょうどで通り、両 API は1バイト超過を拒否した。

到達時の状態説明付き `22012`、空入力と未選択分岐での抑止、静的 `42000`、空の単位表に後続する不正な `LIMIT` の `22G02`、`GA03` の位置を確認した。外側の2行に対して各1件の `01G11` が出て、空にした後の段では追加警告なし。直接 SQL は従来どおり64段まで。再現は `pg18-minimum-sort-nested-batches.sql`（`pg18-minimum-sort-defaults.sql` の最初の `COMMIT;` までに続けて実行）。`pg18-minimum-sort-nested-batches-verified.log` は SQL 27件、分離22件、TAP 90件、2 GiBゲストのピーク770,854,912バイト（境界検証直後）・1,435,852,800バイト（全回帰後）、OOM なしを記録した。

**前回の差分（要求の先頭の単位表）:** `gql.request` は §14.9 の先頭の単位表に対する非リテラル整列を、最大32段ずつ独立した SPI 文に分ける。全段を実行前に型検査し、結果記述子の照合後に実行する。後続の文は前段で残った単位行だけを受け取る。公開 API は2 MiBちょうどで、単位表だけの算術キー139,808段と、その後に `MATCH` が続く異なる算術キー110,411段（両格納形式）を受理し、1バイト超過は拒否した。到達時の状態説明付き `22012`、空入力時の算術・`EXISTS` の抑止、後段の名前エラー `42000`・不正な個数 `22G02` と結果記述子 `42804` の優先を確認。先行 `01G11` は一度出て、後段が空にした要求の主完了は `02000`。

再現は `pg18-minimum-sort-initial-batches.sql`（`pg18-minimum-sort-defaults.sql` の最初の `COMMIT;` までに続けて実行）。`pg18-minimum-sort-initial-batches-verified.log` は SQL 27件、分離22件、TAP 90件、前回のプロパティ整列の境界も再確認、2 GiBゲストのピーク1,426,272,256バイト・OOM なし。`gql_plan_initial_page` と `execute_initial_page` が段を分割する。直接 SQL は分割しない。

**先行差分（固定長 `MATCH` 後の整列の縮約）:** §14.9 の連続整列は、型付きリテラルに加え、固定長 `MATCH` 後のページングなしの段で、同じ束縛の単一プロパティを同じ昇降順・NULL の位置で並べる場合も縮約する。構文検査とフラグの記録は各段で行い、残した段は作業行のプロパティを評価する。`emit_fixed_ranked_pages` は作業行と現在の順位だけを次段へ渡す。未ページング段には別のページ用 CTE を生成しない。

PostgreSQL 18.7 の両格納形式で、固定長 `MATCH` 後・句間・固定長 `EXISTS` 内の6例が単一プロパティの連続整列を2 MiBちょうど（99,860～99,862段）まで受理し、両 API が1バイト超過を拒否した。元の `ORDER BY n.rank` 256段も通り、縮約できない昇降順交互の64段は通して65段で `54000`。ページで残る行、到達した比較不能の `22G04`、縮約された段の `GA03` の報告位置、先行リテラル整列の2 MiB境界8例も照合した。再現は `pg18-minimum-sort-stage-local.sql`（`pg18-minimum-sort-defaults.sql` の最初の `COMMIT;` までに続けて実行）。全回帰ログ `pg18-minimum-sort-stage-local-verified.log` は SQL 27件・分離22件・TAP 90件、2 GiBゲストのピーク1,426,145,280バイト・OOM なし。65段境界・元の256段・フラグ位置の個別再確認は `pg18-minimum-sort-stage-local-controls.log`。

この時点の縮約後64段上限は、上記の分割実行で固定長要求について置き換えた。単に旧上限を外した対照（プロパティ整列256段で強制終了）は `pg18-minimum-sort-stages-full.log`。

**追加監査（集合関数の NULL）:** PostgreSQL 18.7 の両格納形式で、拡張報告のない各15件を照合した（§20.7、§20.9、`pg18-minimum-set-null-reachability.log`）。`NULLIF(NULL, 1/0)` は、結果が NULL に限られても、到達した `COUNT`・`MIN`・`MAX(DISTINCT ...)` の引数で状態説明付き `22012`。入力整列や `EXISTS` 内でも同じで、空入力や短絡では到達しない。実際に NULL を除外した `COUNT`・`SUM`・`AVG` では `01G11` が個別警告と主完了の両方に現れる。数値型が決まらない `SUM(NULL)`・`AVG(NULL)` は `42000`。実装変更なし。

**追加監査（予約語）:** 訂正票適用後の予約語263語と実装表が一致し、重複なく整列済みであることを確認した。各語の大文字・小文字と Unicode の大文字変換で予約語になる2つの綴り、計528例は、裸の別名として両 API が拒否し、区切り付き別名として受理した。`SKIP` は互換正規化せず、裸の別名として有効（§21.3、`pg18-minimum-reserved-vocabulary.log`）。実装変更なし。

**追加監査（比較と相異性）:** PostgreSQL 18.7 の両格納形式で、拡張報告のない比較・`DISTINCT`・整列の15件ずつを照合した（§19.3、§22.12～§22.14、`pg18-minimum-comparison-boundary.log`）。宣言型の不一致は真偽型の `UNKNOWN` や空入力・未選択分岐・入れ子でも状態説明付き `42000`。型を持たない `NULL` との比較は `UNKNOWN` を返す。動的プロパティの真偽値と数値は到達時のみ比較不能で、比較・重複除去・整列に状態説明付き `22G04` を返す。同じ値の整数と近似数（JSONB では位取りの異なる数値）は同値かつ重複し、ネイティブの結果は選ばれた型タグを保持する。実装変更なし。

**最新差分 (`IW021`):** ネイティブ型付き固定長要求の二項演算は、動的な正確数オペランドを `INTEGER`、`BIGINT`、一般の正確数型の順で選び、選んだ型の位取りを使う。例えば位取り16,383の動的な整数値 `7` に正確数 `0.1` を掛けると、従来の `22003` ではなく `0.7` を返す。同じ値を静的な正確数として掛ける場合の `22003` と、直接 SQL・旧 JSONB の位取りは維持する。通常の計画と一括評価、両辺の位置、連鎖、端数や整数範囲外の値、NULL による演算の抑止を照合した。PostgreSQL 18.7 の SQL 27件、分離22件、TAP 90件が通過。2 MiBちょうどの41,941分岐で `0.7` を返し、`gql.request` と `gql.flag` は1バイト超過を拒否した（`pg18-iw021-binary-exact-{suite,boundary,legacy}.log`）。一般の候補順序と最低適合全体は未完了。

**追加監査（要求パラメーター）:** PostgreSQL 18.7 の両格納形式で拡張報告のない各8件を確認した。`$n` は同名の照合束縛と別で、入れ子の `EXISTS` にも要求ごとの値が届く。エスケープ、数字で始まる名前、合成済みと分解済みの名前、真偽型の NULL を照合した。未指定の値や大文字小文字だけが異なる名前は、空入力・未選択分岐・入れ子でも状態説明付き `42000` で、前の値や先頭ソートの警告を出さない。`01G11` を出した後に `22012` で失敗しても次の要求は `00000`。実装変更なし。

**先行差分（要求境界）:** `gql.request` は SQL の結果列数・型を先頭の `ORDER BY` より先に検査する。不一致は、先行していた `22012` や `01G11` を起こさずに `42804` を返す。これは SQL 受け渡しの修正で、GQL の型規則や直接 SQL の動作は変えない。§4.7.3・§4.9.3 の点検では、拡張報告のない先頭の `COUNT(NULL)` ソートの後で `MATCH` が空になる場合、個別警告 `01G11` と完了状態 `02000` が両立することを両格納形式で確認した。未定義の `RETURN` 束縛や同名グラフの作成は `42000` で拒否され、先行するソートや欠落グラフ削除の警告を発しない。PostgreSQL 18.7 の `query` と `query_graph_ddl` が通過。一般の要求・診断と最低適合は未完了。

**追加監査:** PostgreSQL 18.7 の ICU 既定データベースで、ネイティブ型付き・旧 JSONB の両形式について拡張フラグのない18件を確認した。`TRIM(CASE ...)` の入力・末尾ソートは SQL の既定順序と異なる `UCS_BASIC` に従い、末尾 U+0000 と `DISTINCT` を使う場合も値を保持する。`NULLIF` の第1引数が NULL 型ならノード・辺の比較相手から参照型を得ず、到達時の `22012` と短絡を区別する。`NULLIF(MIN(NULL), n)` など縦方向の集合関数を通常値式内で使う形には未対応の組み合わせがあるが、`PGGQL_VERTICAL_AGGREGATE_SUBEXPRESSION` の拡張であり、この必須範囲の判定に含めない。実装変更なし。

**先行差分（宣言型）:** 固定長 `gql.request` で参照パラメーターを含む入れ子の `CASE`／`COALESCE` をプロパティの参照元にする場合、子式の解決後に参照型を検査する（§20.7、§20.11、§22.18～§22.19）。従来 `0A000` だったノード・辺の混在や参照・動的プロパティの混在は、空入力や未選択分岐でも状態説明付き `42000` になる。同種の非 NULL 参照は値を読み、型付き NULL は NULL を返す。PostgreSQL 18.7 の SQL 27件、分離22件、TAP 90件が通過。2 GiB ゲストのピークは1,425,420,288バイト、OOM なし。この修正は宣言型全般や最低適合全体の完了を示すものではない。

**先行差分 (`IW021`):** ネイティブ型付き固定長要求で動的に得た正確数の単項 `+`／`-` は、丸めずに値を表せる `INTEGER`、`BIGINT`、一般の正確数型の順に選ぶ。従来 `2147483648.00` を返した動的 `-COALESCE(n.missing, $int_floor)`（引数 `-2147483648.00`）は状態説明付き `22003` を返す。静的に広い正確数型の引数、端数、整数範囲外の正確数、binary64、直接 SQL・JSONB 読取りを区別する。共有算術計画、分離計画を含む一括評価、2 MiBちょうどの到達・短絡（到達側46,602分岐）、両 API の1バイト超過拒否を確認。`pg18-iw021-unary-exact-{baseline,cured,suite}.log` を参照。最終の SQL 27件、分離22件、TAP 90件が通過し、2 GiBゲストのピークは1,435,848,704バイト、OOM なし。一般の候補順序、共用体正規化、格納代入は未完了。

**先行差分:** ネイティブ型付き開放グラフの固定長射影は、計算で選んだ照合済みノード／辺のプロパティ読取りも一括評価する。520出現すべてが計算した参照を読む従来の `54000` を解消した。2 MiBちょうどで、ノードを読む `COALESCE` 83,882引数と辺を読む探索 `CASE` 58,252分岐を確認。計画だけを共有し、到達した非 NULL 参照は毎回、呼出し元の RLS を適用して読む。揮発性 RLS で辺の513回の読取りがそれぞれ可視性を検査し、端点は `MATCH` の外で再検査されないことを確認した。符号付きゼロ、選択済み NULL、短絡、静的・実行時エラー、相関・分離 `EXISTS` を維持する。永続参照、JSONB 互換格納、個別 SQL が必要な選択式は一括評価の対象外。`IW021` の一般の候補選択は未検証。

照合済み参照を選ぶ `CASE` 内の固定長 `EXISTS` にも分離計画を使い、従来 `54000` だった520引数を実行できる。2 MiBちょうどで略記40,327出現と相関 `RETURN` 35,543出現が通り、両 API は1バイト超過を拒否した。到達した異なる521本体、同じ接続での入れ子の反復、未到達の静的エラー、到達時だけのゼロ除算と揮発性 RLS も確認した。

同じ評価方式を `NULLIF` の引数や単一分岐の `CASE` にも適用した。拡張報告なしの2 MiBちょうどで、`NULLIF` 59,917出現、略記を含む `CASE` 45,589出現、相関 `RETURN` を含む `CASE` 29,536出現、真偽値プロパティでガードした `CASE` 38,129出現が通る。任意機能 `G111` のラベル述語と組み合わせる例は、残余 SQL の幅上限が残る。

`EXISTS` を含む対応範囲の固定長入力整列キーも一括評価する。対照では従来520出現で両 API が `54000` だった。同じ形は2 MiBちょうどで、初期の単位表59,915出現、`MATCH` の間59,914出現、`RETURN` の直前59,915出現が通る。整列順とページング以前の評価、空入力での後続束縛の拒否、バッチ整列と入れ子、直接 SQL・末尾整列の従来制限を照合した。句・インラインの `WHERE` とプロパティマップでは、同じ `NULLIF` を従来の経路で4,096出現まで確認した。

外側の `EXISTS` が計画を共有する場合も、その幅の広い射影内で対応する `EXISTS` を分離できる。従来 `54000` の170出現と520出現を解消し、2 MiBちょうどで外側本体を2回、それぞれ `NULLIF` 29,724引数まで評価した。出現ごとの RLS と短絡、選んだ `FALSE` も行を返すこと、到達時のゼロ除算を確認。幅の広い射影外で照合用の値が変わる場合も各出現の値を使い、射影内のラベル・値の違いはソース共有で吸収しない。

要素を返す幅の広い射影は、`OPTIONAL MATCH` で導入した束縛も参照できる。対応する `CASE`／`COALESCE` の入力整列キーは選んだ `graphid` を返すため、分岐順ではなく ID 順になり、任意照合の NULL も保つ。従来 `0A000` だった170・520出現を解消し、2 MiBちょうどで探索 `CASE` 44,618条件、単純 `CASE` 59,915比較候補、`COALESCE` 49,928引数を確認した。binary64 で区別できない隣接 ID の順序、`MATCH` 間のバッチ整列、入れ子、後続束縛の拒否、到達時の評価エラーと両 API の1バイト超過拒否を照合した。再現は `pg18-wide-probe-{reference-results,element-sort-boundary}.sql`。コンパイルできない式や任意機能まで対応するものではない。

`EXISTS` の本体自体にも入力整列があると、要素キーの幅170・520で `54000` になっていた。入力整列のある固定長本体を、値が異なる本体の共有とは別に扱い、完全一致した本体だけ分離計画を共有する。初期・句間・射影前の整列と、同じ本体を28,339回評価する2 MiBちょうどの要求が通った。到達した整列のエラーは保持し、未到達の本体も静的に解決する。再現は `pg18-wide-probe-mixed-identity-audit.sql`。

`EXISTS` と同一グラフの照合済み要素を混ぜる幅の広い式では、同一性比較、NULL 判定、単純 `CASE` の選択値・比較候補をまとめて評価する。幅170・520の `54000`／`0A000` を解消した。2 MiBちょうどで、探索 `CASE` 31,298条件、入れ子の単純 `CASE` 38,127比較候補、入力整列の条件付き NULL 判定28,726出現、NULL を選択値とする単純 `CASE` 48,769比較候補を確認した。別名の同一性、任意照合の NULL、短絡、NULL 選択値でも到達した比較候補のエラーを維持する。再現は `pg18-wide-probe-{reference-tests,untyped-reference-null}.sql`。要素 ID 自体をスカラー結果に変換するものではない。

同じ形の `WHERE`、インライン条件、照合用プロパティマップ、入れ子の `EXISTS` 内の条件にも一括評価を適用した。拡張報告なしで両格納形式とも2 MiBちょうどまで通り、句の `WHERE` は探索 `CASE` 43,689条件、単純 `CASE` 42,797比較候補、条件付き NULL 判定26,885出現。JSONB マップでは真偽値側だけを一括評価し、キーとの等値比較と診断を保つ。到達時のゼロ除算、空入力での後続束縛の拒否、マップの欠落キーと比較不能な値を点検した。再現は `pg18-wide-probe-reference-predicates.sql`。

スカラーだけの条件も一括評価し、集合関数や入れ子の `EXISTS` を直接射影する固定長本体を、テキストが一致する場合の分離計画共有に加えた。値を変えるソース共有の対象は広げない。両格納形式で、句・インラインの条件、マップ、入れ子の条件および入力整列を2 MiBちょうどまで照合した。略記の最大55,186出現、`COUNT(*)` 30,839出現、入れ子の `EXISTS` 33,287出現。空の照合は偽、値が偽でも1行を返す本体は真。候補行をまたいでも到達した NULL 除外ごとに `01G11` を発し、未到達時には発しない。再現は `pg18-wide-probe-residual-filters.sql`。

計画を共有する `WHEN EXISTS` と `ELSE` 内の個別プローブが混在しても一括評価できる。共有側の `THEN` が同じ場合も異なる場合も対象。従来520出現で失敗した JSONB の照合用マップでは、真偽値の側だけを一括評価して等値比較を保つ。比較や要素を返す式は型付き SQL を保ち、その内側の真偽値の式を一括評価する。両格納形式で、句・インラインの条件、マップ、入れ子の条件、真偽値の比較、要素を返す `CASE` の NULL 判定を含む計20例が拡張報告なしで2 MiBちょうどまで通った（最大30,391出現）。選択した `UNKNOWN` や NULL 要素で `ELSE` に進まない。再現は `pg18-wide-probe-indexed-tail.sql`。

固定長 `RETURN` では、入れ子の `CASE` の結果や `NULLIF` の左右にある幅の広い要素式も、照合済みの ID で評価して選ばれた要素を取り出す。両格納形式で従来520出現の `54000` を解消し、2 MiBちょうどの拡張報告なしの12例が通った（最大44,618出現）。`EXISTS` の本体で `DISTINCT` 射影・射影名整列を使う例、未選択分岐の静的エラー、到達時のみのゼロ除算、揮発性 RLS の521回の判定も確認した。再現は `pg18-wide-probe-nested-element-results.sql`、回帰は `pg18-wide-probe-nested-element-results-suite.log`（SQL 27件、分離22件、TAP 90件）、追加境界・RLS は `pg18-wide-probe-nested-element-rls.log`。

スカラー `NULLIF` の左右が共有プローブと個別プローブを混在させても、第1引数を一度だけ評価し、比較が真でなければ型と位取りを保つ。両格納形式で2 MiBちょうど（最大30,837出現）。算術・文字列演算の条件付きオペランドにも一括評価を適用し、従来520出現で `54000` だった加算、乗算、`CHAR_LENGTH`、連結が、両格納形式で拡張報告なしに2 MiBちょうどまで通った（最大49,928出現）。SQL 演算子の型付けと NULL 短絡、および文字列内の U+0000 を維持する。再現は `pg18-wide-probe-{nullif-mixed-result,mixed-primaries}.sql`。

混在算術式は、入力整列、句・インラインの条件、照合用マップ、要素の同一性判定、`EXISTS` 本体で集合関数と組み合わせた射影でも確認した。従来 `0A000`／`54000` だった条件のほか、句 `WHERE` と要素比較では2 MiBで過大な SQL を生成し、2 GiB のゲストでバックエンドが OOM 終了した。修正後は両格納形式の拡張報告なしの22例が2 MiBちょうどで通り、両 API とも1バイト超過を拒否した。到達時の `01G11` とゼロ除算、未到達の短絡と静的解決も確認。`pg18-wide-probe-mixed-operator-contexts.sql` と `pg18-wide-probe-mixed-operator-contexts-final.log` を参照。

JSONB 互換格納で、計算した参照元からプロパティを読む幅の広い `COALESCE` と探索 `CASE` を、JSONB を保ったまま評価する。直接射影、`IS TRUE`、句 `WHERE`、入力整列、`EXISTS` 内の射影、および幅の広い参照元自体を、両格納形式の拡張報告なしの12例で2 MiBちょうどまで確認した（最大63,548出現）。同じ境界で、入れ子の `COALESCE` 33,823引数、探索 `CASE` 22,549分岐、射影・条件での比較、`NULLIF` の左右、直接の入力整列も JSONB で通った。両 API は1バイト超過を拒否し、JSON オブジェクトと NULL の扱い、比較規則、第1オペランドの型、従来の診断、JSONB の521回それぞれの RLS 判定を維持する。再現は `pg18-wide-probe-computed-source-contexts.sql` と `pg18-wide-probe-jsonb-choice-{nesting,consumers}.sql`。

単純 `CASE` でも幅の広い JSONB 選択値・比較値と、多数の計算した `WHEN` 候補を評価する。選択値は一度だけ、候補は記述順に評価し、選択した NULL、JSONB の等値比較、順序比較の `22G04`、到達しない式の静的解決を保つ。共有可能な分岐がない句 `WHERE` が従来の SQL に戻って起こした OOM も解消。句 `WHERE`、入力整列、`EXISTS` 内の射影を含む両格納形式の22例と、JSONB コンテナー結果の追加2例が2 MiBちょうどで通った。最大29,125の計算した比較候補を試し、揮発性 RLS で選択値1回・比較候補521回の読取りがそれぞれ可視性を判定した。単純 `CASE` の JSONB 結果を比較、`COALESCE`、`NULLIF`、別の単純 `CASE` に渡す10例と、真偽値 `CASE` を句・インライン `WHERE` で等値・真偽値判定に包む8例も、両格納形式で同じ境界まで通った。後者では従来2,500候補で OOM、修正後は27,592候補で真・NULL を区別する。再現は `pg18-wide-probe-jsonb-simple-case{,-dispatch,-composition,-where}.sql`。`pg18-wide-probe-jsonb-simple-case-final-suite.log` は計42例、SQL 27件、分離22件、TAP 90件、ピーク1,435,521,024バイト、OOM なし。

JSONB 比較候補を持つ単純 `CASE` の要素結果を `gql.graphid` のまま評価し、探索 `CASE`、`COALESCE`、`NULLIF` に重ねられるようにした。ノード・辺の射影、入力整列、プロパティ参照元、`EXISTS` 内の射影が両格納形式で2 MiBちょうどの24例を通過。選択した NULL は後続の比較と読取りを飛ばし、揮発性 RLS は521候補と選択したノードのプロパティを個別に判定した。`pg18-wide-probe-jsonb-element-consumers-suite.log` は前回の条件8例も再確認した。

計算したプロパティと現在行のプロパティが同じ幅広い選択式に混在しても、JSONB の値をそのまま扱う。現在行は再照合せず、揮発性 RLS で初回の照合1回と後続の計算した参照元520回だけが可視性を判定した。探索 `CASE` は条件の計画を共有しても選ばれた結果だけを評価し、選択した NULL と条件不成立を区別する。条件の前に通常の分岐がある場合や、探索 `CASE`・`COALESCE` で包む場合も対象。両格納形式で追加18例が2 MiBちょうどまで拡張報告なしで通った（最大40,328引数）。`pg18-wide-probe-jsonb-{row-mixture,shared-wrappers}.sql` で再現。`pg18-wide-probe-jsonb-shared-wrappers-suite.log` は先行例を含む50件の境界、SQL 27件、分離22件、TAP 90件が通過し、ピーク1,435,951,104バイト、OOM なし。

幅の広い JSONB 選択式を探索 `CASE` の条件や `NOT`／`AND` のオペランドに直接使える。JSONB 互換格納で従来520候補の `0A000` を解消し、真偽値・JSONB・要素を返す探索 `CASE`、論理演算、句・インラインの絞り込みを両格納形式で2 MiBちょうどの14例まで確認した。到達した非真偽値は `22G03`、短絡した値は変換しない。`pg18-wide-probe-jsonb-boolean-consumers-suite.log` の境界42例、SQL 27件、分離22件、TAP 90件が通った。

幅の広い JSONB 選択式を算術や文字列演算へ渡せる。JSONB 互換格納の520候補で加算・乗算・文字長・連結が `54000` になり、句 `WHERE` の算術では2 MiBちょうどでバックエンドが signal 9 で終了した。修正後は型変換を従来の演算側に残し、共有可能なガードがなくても幅の広い入力を個別に評価する。両格納形式で2 MiBちょうどの追加10例（各24,671候補）が通った。`pg18-wide-probe-jsonb-operator-consumers-final.log` は先行の真偽値14例を含む24件の境界と SQL 27件、分離22件、TAP 90件が通過し、ピーク1,434,574,848バイト、OOM なし。一般の `EXISTS` と最低適合全体は未完了。

入れ子の `EXISTS` 本体では、入力整列後の1行目が結果を返しても、2行目のゼロ除算を報告する。診断を起こさない対照は真を返す。両格納形式で2項・520項・2 MiBちょうど（24,670候補）を照合し、要求と Flagger は1バイト超過を拒否した。再現は `pg18-wide-probe-jsonb-multirow-witness.{sql,log}`。

多数の独立した JSONB 条件を持つ探索 `CASE` も一括評価する。真偽値、論理演算、等値・順序比較、NULL 判定、`NULLIF` を含む追加18例が、両格納形式で2 MiBちょうどまで拡張報告なしで通過した（最大27,961条件）。到達時の `22G03`／`22G04`、配列・オブジェクトの等値比較、短絡を確認した。揮発性 RLS は初回の照合1回と計算した参照元520回で適用され、現在行の条件は再照合しなかった。`pg18-wide-probe-jsonb-guard-dispatch-final.log` は計36件の境界、SQL 27件、分離22件、TAP 90件が通過し、ピーク1,435,901,952バイト、OOM なし。

各 `WHEN` 条件に算術・文字列演算がある探索 `CASE` の `54000` を解消した。JSONB 入力は演算の箇所で数値・文字列に変換し、比較と結果に使う値は JSONB のまま保つ。混合優先順位、符号付き因子、計算した `FLOAT` との混合、数値結果、同一要求の `WHERE` と複数列 `RETURN`、プロパティマップ、入れ子の `EXISTS` 射影を両格納形式で確認した。条件は最大28,339件。型エラー `22G03` と短絡、NULL の一次式判定、`FLOAT` のゼロ除算が後続の JSONB 型エラーより先に出ることを確認した。`pg18-wide-probe-jsonb-guard-operators-final.log` は先行の18例と診断対照を含む2 MiBちょうどの62件、SQL 27件、分離22件、TAP 90件が通過し、ピーク1,435,992,064バイト、OOM なし。要求と Flagger は1バイト超過を拒否した。

句 `WHERE` の単純 `CASE` が JSONB 照合対象と算術の比較候補をまとめて評価する。520分岐では従来も通ったが、JSONB 互換格納では2 MiBちょうどの27,593分岐でゲストのメモリ上限に当たり、バックエンドが signal 9 で終了した（`pg18-wide-probe-jsonb-simple-operator-comparands-boundary.log`）。修正後は両格納形式で数値・JSONB・要素の射影と句 `WHERE` の追加10例が2 MiBちょうどで通過した。`pg18-wide-probe-jsonb-simple-operator-comparands-suite.log` は全72件の境界、SQL 27件、分離22件、TAP 90件が通過し、ピーク1,435,529,216バイト、OOM なし。

固定長 `WHERE` では独立した条件の `EXISTS` 本体を述語単位で数え、対応する条件を一括評価する。従来ネイティブ格納の4,096項（270,381バイト）で2 GiBゲストの OOM kill に至った論理積は、両格納形式で2 MiBちょうどの31,774項まで通る。句・インラインの論理積、句の論理和、混在 `RETURN`、直接の `EXISTS` と NULL 判定の混合、相関した入れ子の12例で境界と1バイト超過の拒否を確認した。未到達の本体も静的に解決し、ゼロ除算は到達時だけ報告する。揮発性 RLS は到達した計算プロパティを毎回判定し、通常の現在行参照や短絡した参照では再判定しない。`pg18-wide-probe-jsonb-independent-clause-atoms-suite.log` は SQL 27件、分離22件、TAP 90件も通過し、ピーク1,434,628,096バイト、OOM なし。

通常の要素等値・不等値比較と NULL 判定も、既に解決された照合行の要素 ID でまとめて評価する。要素比較または存在判定を交互に挟む形はネイティブの4,096組で OOM kill に達したが、修正後は両格納形式の2 MiBちょうどまで通った（要素等値27,593組、存在判定24,965組、補完された NULL の判定26,213組）。通常のプロパティ比較・算術との混在、異なる値を持つ別束縛を参照する2つの `MATCH` 句、`OPTIONAL MATCH` から外側の束縛を参照する形も含めて16例を追加した。`pg18-wide-probe-clause-residual-suite.log` の計28境界と1バイト超過の拒否、SQL 27件、分離22件、TAP 90件が通過し、ピーク1,434,996,736バイト、OOM なし。修正前の対照は `pg18-wide-probe-clause-{residual,presence}-baseline.log`。

辺のインライン条件、端点のプロパティとの算術、入れ子内の辺のインライン条件、型付き要求パラメーターとの混在も、両格納形式で2 MiBちょうどの8例が通った（`pg18-wide-probe-clause-edge-boundary.log`、最大30,839項、ピーク723,369,984バイト、OOM なし）。

本体の文字列がすべて異なる場合も、両格納形式の平坦な `WHERE` で2 MiBちょうどを6例確認した。単独の `RETURN` は63,885本体、継承プロパティを使う相関 `MATCH` は29,280本体、計算したプロパティ条件の内部は31,942本体。`pg18-wide-probe-clause-distinct-boundary.log` のピークは1,060,782,080バイト、OOM なし。上記と合わせて今回の固定長述語の境界は42例。

JSONB の照合対象を持ちスカラーを返す単純 `CASE` も、別の選択式や演算に重ねて一括評価する。JSONB 互換格納で従来520候補の `54000` だった6形式は、両格納形式の2 MiBちょうどの12例（最大27,961候補）で通過した。JSONB の値と型付きスカラーが混在する `CASE`／`COALESCE` も、従来520候補の `0A000`／`54000` を解消し、JSONB 互換格納で同じ境界の6例（最大36,791引数）を確認した。選ばれたスカラーだけを JSONB に変換し、コンテナーと NULL は維持する。`pg18-wide-probe-jsonb-mixed-results-first.log` には到達時の診断と RLS の対照、SQL 27件、分離22件、TAP 90件の結果もある。残余の SQL を必要とする一般の `EXISTS` と最低適合全体は未完了。

拡張報告のない平坦な `AND`／`OR` の射影が520項で `54000` になっていた。固定長要求の `RETURN` と対応する入力整列キーでは、各オペランドの項数を検査し、論理列を評価順のまま平衡化する。両格納形式で2 MiBちょうどの8例が通り、射影名で整列する入れ子の `RETURN` は47,913本体、通常の射影と入力整列は46,849本体、`AND`／`OR` 混在は43,921本体に達した。両 API の1バイト超過拒否、三値論理、到達時だけのゼロ除算、RLS による早期短絡を確認した。共有探索 `CASE` が JSONB とスカラーを混ぜる46,601分岐も同じ境界で通り、選択した NULL と正確数の宣言スケールを維持した。再現は `pg18-wide-probe-residual-next.sql`、`pg18-wide-probe-residual-balanced-suite.log` は SQL 27件、分離22件、TAP 90件も通過し、ピーク1,425,113,088バイト、OOM なし。

同じ項数の問題が句・インラインの絞り込み、プロパティマップ、相関 `EXISTS` 内の `CASE` 条件にもあり、両格納形式の520項で `54000` を再現した。同じ平衡化を適用し、拡張報告なしで2 MiBちょうどの8例と1バイト超過の拒否を確認した（プロパティマップ72,312本体、句・インライン51,148本体）。JSONB マップの回帰では早期に確定した真が後続のゼロ除算を飛ばす。`pg18-wide-probe-nested-boolean-guards-{before,after}.log` を参照。修正後は SQL 27件、分離22件、TAP 90件も通過し、ピーク1,435,054,080バイト、OOM なし。

同一グラフ・同種の要素の順序比較も、解決済みの ID を使う固定長述語のプログラムに加えた。計算プロパティと混在すると修正前は4,096組（426,050バイト）でゲストが OOM kill に達したが、両格納形式で拡張報告なしの2 MiBちょうど（20,164組）まで通り、比較の向きと1バイト超過の拒否も確認した。`pg18-wide-probe-ordered-reference-mixed-{before,after}.log` を参照。修正後は SQL 27件、分離22件、TAP 90件が通過し、ピーク1,434,652,672バイト、OOM なし。

平坦な `RETURN` では、JSONB 互換格納で `EXISTS` と単位表の `COUNT`／`MIN` を混ぜた520組の `54000`／`0A000` を解消した。`MAX` の結果を算術に渡す形を含め、両格納形式で2 MiBちょうどの6例と1バイト超過の拒否を確認した（最多42,163本体）。`COUNT` は非 NULL の JSONB コンテナーを数え、到達した NULL 除外の `01G11` を1回だけ報告した。極値のコンテナー入力は従来と同じ診断で拒否する。集合関数のオペランド内に `EXISTS` を置く形は別で、要求が `42000` で拒否することも再確認した。`pg18-wide-probe-residual-unit-sets-suite.log` は SQL 27件、分離22件、TAP 90件も通過し、ピーク1,424,936,960バイト、OOM なし。

**最新差分:** 永続ノード・辺パラメーターを使う固定長射影にも一括評価を適用した。従来520出現で `54000` だった3形式を含め、ネイティブ型付き格納で拡張報告なしの10例が2 MiBちょうどで通り、両 API は1バイト超過を拒否した（最大46,602本体）。照合済み要素と比較するときもグラフ、ID、世代を含む参照の完全な同一性を保つ。同じ ID で再挿入しても古い参照の返却・比較で参照先を読まず、到達した読取りだけが `22G11` を返す。揮発性 RLS で到達した辺の520回の読取りがそれぞれ可視性を検査し、短絡時は検査せず、端点が不可視なら `42000` を返す。スカラーとの不適合な比較も短絡に関係なく静的に `42000` とする。再現は `pg18-wide-probe-durable-reference.sql`、境界照合は `pg18-wide-probe-durable-reference-boundary.log`（2 GiB、ピーク1,027,035,136バイト、OOM なし）。

平坦な射影で `EXISTS` と永続参照に対する単位表の `COUNT`／`MIN`／`MAX` を混ぜると、520組で `22P03`／`54000` だった。参照を値として数えるか返す一括評価により、参照型の入力整列を含む4例が拡張報告なしに2 MiBちょうどまで通った（最大41,941本体）。参照先は読み取らず、到達した NULL 除外だけが `01G11` を発する。再現は `pg18-wide-probe-durable-reference-consumers.sql`。`pg18-wide-probe-durable-reference-extended.log` では14件の境界と SQL 27件、分離22件、TAP 90件が通過し、ピーク1,435,283,456バイト、OOM なし。

照合済み要素に対する `MIN`／`MAX` を比較やプロパティ参照元に使う幅の広い射影も、同一性を保つ単位表の評価に載せた。ノード・辺、`COALESCE` をオペランドにする極値、対照の `COUNT` を含め、両格納形式で拡張報告なしの各6例が2 MiBちょうどで通り、両 API は1バイト超過を拒否した（最大43,689本体）。再現は `pg18-wide-probe-matched-unit-consumers.sql` と `pg18-wide-probe-matched-unit-consumers-boundary.log`（ピーク991,440,896バイト、OOM なし）。

**深い相関の修正:** 128束縛ずつ5層の入れ子で、最内層の `AND` が外側を参照する `EXISTS` を520回評価すると、異なる本体（31,826バイト）でも同じ本体（30,894バイト）でも2 GiBゲストで OOM kill になった。分離計画が参照する束縛だけを引数にし、一括評価ではプローブ間で入力列を共有する。前者の再現と大小・短絡の対照は `pg18-wide-probe-deep-captures-sparse.log` で通過した。後者を含め両格納形式で2 MiBちょうどの要求を確認した。5層では同一プローブ54,895回・異なる本体48,512件、1層で参照する束縛の組を変える場合は41,000件。両 API は1バイト超過を拒否した。到達時の除算エラーと未到達の静的な名前解決も維持する。再現は `pg18-wide-probe-deep-captures-boundary.sql` と `pg18-wide-probe-deep-capture-diversity.sql`。最終の `pg18-wide-probe-deep-captures-final.log` は必須形各41件、分離計画の境界、SQL 27件、分離22件、TAP 90件が通過し、ピーク1,437,208,576バイト、OOM なし。

**現状:** 対応範囲の固定長 `EXISTS` は、束縛の同一性と句ごとの可視範囲を保ちつつ、ローカル名、`RETURN *`、`MATCH`／`OPTIONAL MATCH` の連鎖、末尾整列を含む計画を共有できる。同じ優先順位の二項演算子は出現ごとに変えられ、未選択の条件式の候補からは宣言上の位取りだけを求める。句・インラインの `WHERE` では、比較の片側・両側や NULL 判定のオペランドにある括弧付きの算術式を評価コードにできる。比較演算子は一致させ、算術の入力は左右別々に渡す。無名要素を含むノード・辺の照合用プロパティマップの計算値も共有でき、キーが示すプロパティとは従来どおり等値比較する。対象は最大131,072桁の十進整数、二項 `+`・`-`・`*`・`/`、単項 `+`・`-` を使う算術。キャストのないプロパティを読む式のほか、二項演算の入力がすべて十進整数リテラルなら算術式全体を共有できる。十進整数は `_` と UTF-8 の Unicode 十進数字を使え、負号の後には空白やコメントを挟める。パーサーが得た正確数を使い、符号付き32ビットに収まらない値は長さ付きの正確数フレームで渡す。元のソース範囲と Flagger の位置は維持する。`SELECT` の外にある固定長 `MATCH` では、同じ作業グラフの異なるローカル束縛や継承束縛も読める。加減算の右項に属する一次式を先に評価し、NULL があれば左辺も省略する。なければ左辺の後に、右項の括弧なしの符号と乗除算を従来の順序で評価する。括弧内の符号式や算術は独立して評価するため、外側の項に NULL があっても括弧内でエラーになることがある。JSONB 互換格納では生の値で NULL を判定し、到達した演算でだけ数値に変換する。共有範囲は括弧内の途中で打ち切らず、対応できない後続の項には従来の SQL 評価と入力スロットを使う。別々の計画が必要な場合は、各段に最大16個の `WHEN` を持つ入れ子の SQL `CASE` で選択し、再登場する形は計画だけを再利用する。

句・インラインの `WHERE` と対応する `RETURN` 射影では、探索 `CASE` の `WHEN` を含む埋め込みの比較や `IS [NOT] NULL` にも、同じ算術共有処理を適用する。単純 `CASE` の `WHEN` の比較候補、探索・単純 `CASE` の `THEN`／`ELSE`、`NULLIF` の両方の引数、`COALESCE` の各引数にも使える。単純 `CASE` の照合対象と `NULLIF` の第1引数は一度だけ評価し、カンマで並べた比較候補は記述順に試す。比較演算子は固定する。`CASE` の結果、`NULLIF` の第1引数、`COALESCE` の引数、`RETURN` に直接書く算術式と行単位の集合関数の算術オペランドでは、宣言上の正確数の位取りが異なる算術は別の計画とする。集合関数は直接射影するほか、`SUM(...) + AVG(...)` や探索 `CASE` の条件に含められる。暗黙のグループ化を実行時に行単位の射影へ解決する場合は、入れ子の集合関数のオペランドでも継承した束縛を追跡する。未選択の結果や引数は宣言上の位取りを決めるために参照することがあるが、値は評価しない。到達しない条件は評価せず、`COALESCE` は最初の非 NULL 値で引数の評価を止める。評価コードは直接射影の列ごと、集合関数のオペランドごとに渡し、末尾整列の名前は対応する同じ射影列を指定する。

**符号付き算術:** 二項算術を囲む単項符号が根にあっても、十進整数だけの式なら既存の評価コードで共有する。従来 `54000` だった3例の513分岐が `8` を返し、2 MiBちょうどで順に単位表の射影23,301分岐、`MATCH` の射影19,418分岐、句の `WHERE` 19,972分岐が通る。符号を反転する対照、1バイト超過の拒否、到達時のゼロ除算と未到達時の短絡を照合した。末尾の整列キーの `EXISTS` は Flagger でも構文エラーとし、入力の整列キーは引き続き受け付ける。

**必須形の点検:** ネイティブ／JSONB 各41例で、略記、明示的な入れ子、句・インライン・照合用プロパティマップ・入力整列・射影での利用、3階層の相関、`OPTIONAL MATCH` の NULL 補完、候補の評価順、未到達の静的エラーを照合した。`GQ22` は直接の `MATCH` 文ブロックを制御し、これらの必須形には不要。参照を扱う単位表の集合関数の修正後も、両形式の41例、分離計画の境界、SQL 27件、分離22件、TAP 90件が通過した（`pg18-wide-probe-matched-unit-consumers-suite.log`、ピーク1,456,074,752バイト、OOM なし）。

**一般の `EXISTS` 本体:** 拡張報告のない84,321バイト・513種類の従来の `54000` を解消した。固定長アンビエント読取りは埋め込む本体を生成 SQL 文全体で数え、予算を超えた本体は静的に解決してから到達時に個別の SPI 計画で実行する。各出現の引数と型付きの相関値を渡し、呼出し元のスナップショットと RLS を使う。共有できない本体を2 MiBちょうどで9,866個（ガード付き）、16列で5,136出現を最上位と入れ子の両方で確認した。要求文と Flagger は1バイト超過を拒否する。入力整列キーの項数など独立した上限と、ISO 最低適合全体の残課題は変わらない。

共有する条件を持つ選択式は、通常の列と一緒に固定長 `RETURN` と入れ子の `EXISTS` で射影できる。両格納形式で幅広い式2列と通常の1列を2 MiBちょうどで確認した。入力整列の順序、`NULLIF` の第1引数、単純 `CASE` の比較候補を含む追加10例が通過した。`pg18-wide-probe-jsonb-shared-consumers{.sql,-boundary.log}` を参照。

先行の PostgreSQL 18.7 照合では、計算した参照元とその周囲の式の2 MiB境界19例と SQL 27件、分離22件、TAP 90件が通過した。2 GiB のゲストでピークは1,434,886,144バイト、OOM は0（`pg18-wide-probe-jsonb-choice-consumers-suite.log`）。混在オペランドの2 MiB境界30例、混在 `CASE` の境界20例、スカラー条件・入力整列40例、および必須形各41例も通った。揮発性の辺 RLS が到達した513出現でそれぞれ1回だけ実行され、辺または端点が不可視な場合は述語を評価しないことも確認した。

**前回の検証:** `MATCH`、整列、ページングのない `EXISTS { RETURN … }` では、十進整数だけを使う二項算術の直接射影で、宣言上の正確数の位取りが一致すれば構文木が異なっても計画を共有できる。2 MiBちょうどで算術を変える列が1列なら20,971分岐、2列なら14,979分岐が通る。到達した `RETURN` の全計算列の評価、未到達の短絡、複数列の診断順と位取りの分離を照合した。単純 `CASE` の照合対象にある `COALESCE`／`NULLIF`／入れ子の `CASE` 内の整数算術は、句・インライン・射影名整列で順に12,482／12,633／8,774分岐。両格納形式で131,072桁の Unicode／ASCII 整数の相殺も確認した。

### 再開順

1. **残る最低適合を条項単位で閉じる。** 必須の句と式の全組合せ、スキーマ宣言型と動的プロパティ型（特に競合する型候補の `IW021`）、Unicode・既定照合、プログラムと要求の意味論、診断・Flagger・§24.5.2 の開示が未完了。残課題の ID は `gql-iso-{return-mixed-width,schema-typing,typed-property-expressions,unicode-profile,program-semantics,diagnostics-flagger,minimum-scope}`。`return-mixed-width` は、固定長射影で個別の SQL を残す混在式を引き続き点検する。任意機能の量指定・選択パス、`SELECT`、キャスト、明示的ページングは分ける。
   `EXISTS` の幅は、コンパイルできない式が混ざる場合の残余 SQL 経路を点検する。520出現や4,096出現までの確認と、2 MiBちょうどの確認は区別する。
   JSONB 互換格納の選択式を個別 SQL が必要な式と混ぜる形は、複数列・複数条件での合計幅と診断順を引き続き点検する。読取りが JSONB を返す場合、値をスカラーフレームに強制変換せず、到達した参照だけを呼出し元の RLS で読むこと。
   独立した条件の修正前の OOM は `pg18-wide-probe-jsonb-independent-clause-atoms-baseline.log`。修正後は対応する SQL と `pg18-wide-probe-clause-residual.sql` を `-v max_width=100000` で実行すると、両格納形式の境界、要素比較・NULL 判定との混在、複数句のスコープと RLS を照合する。
   `COUNT(EXISTS { ... })` のように集合関数のオペランドに手続き本体を置く形は §20.9 の必須範囲外。`EXISTS` の本体で集合関数を射影する形とは分ける。

### 再現用の環境と記録

- 計算した照合参照は `files/pg18-computed-property-boundary.sql`、選択式内の `EXISTS` は同じファイルの最初の `COMMIT` に続けて `files/pg18-selector-exists-boundary.sql` を実行する。後者を含めて PostgreSQL 18.7 の SQL 27件、分離22件、TAP 90件が通過した（`files/pg18-selector-exists-suite.log`）。2 GiB ゲストの境界照合直後のピークは685,588,480バイト、OOM 0。従来の `54000` は `files/pg18-dynamic-type-mixed-baseline.log` の `wide/{case,coalesce}-computed-property` と `files/pg18-computed-property-selector-placement.log`。
- `NULLIF`／`CASE` 内の `EXISTS` は同じデータで `files/pg18-wide-probe-operands-boundary.sql` を `baseline=false` で実行する。旧ログ `files/pg18-wide-probe-operands-baseline.log` の先頭2形が520出現で `54000`。`files/pg18-selector-exists-projection-boundary.sql` は `COUNT` や入れ子の `EXISTS` 自体を本体が直接射影する場合の対照。入力整列は `files/pg18-wide-probe-{contexts,input-sort-boundary}.sql`。旧ログは `files/pg18-wide-probe-contexts-baseline.log`。
- 共有する外側本体の幅は、同じデータで `files/pg18-wide-probe-shared-ancestor.sql` を `baseline=false` で確認する。旧ログは `files/pg18-wide-probe-shared-ancestor-baseline.log` と `files/pg18-wide-probe-shared-ancestor-varying-baseline.log`。先行する射影・入力整列の境界も再実行し、SQL 27件、分離22件、TAP 90件が通過した（`files/pg18-wide-probe-shared-ancestor-suite.log`、ピーク1,434,116,096バイト、OOM 0）。
- 型と混在幅の照合は `files/pg18-dynamic-type-boundary.sql`。旧失敗は `files/pg18-dynamic-type-mixed-baseline.log`。型、空入力、相関、整列、ページング、RLS の照合と SQL 回帰5件は `files/pg18-dynamic-type-mixed-verified.log`、2 MiB の境界とメモリーは `files/pg18-dynamic-type-mixed-size.log`（ピーク661,086,208バイト、OOM 0）。独立照合は下記のラッパーに `psql -X -At -v ON_ERROR_STOP=1` を渡し、SQL ファイルを標準入力へ渡す。
- 現行の作業ツリーの全回帰は `make test TEST_BASE_IMAGE=pggql-test-base:pg18-trixie` で実行する。保持するのは PostgreSQL 18.7 Trixie のツールチェーンイメージ1件で、ソース更新ごとにタグを作らない。再作成は `make test-base-image TEST_BASE_IMAGE=pggql-test-base:pg18-trixie PG_IMAGE=docker.io/library/postgres:18.7-trixie`。ラッパーが読取り専用の入力を使い捨てゲストにコピーし、現行ソースでビルド・インストールする。キャッシュを指定しない `make test` はツールチェーンの一時タグを作り、成否に関わらずゲスト削除後にそのタグだけを削除する。[テストイメージの保持方針](docs/development_ja.md#テストイメージの保持方針)を参照。
- Apple Container 1.7.1 で一時タグとゲストの削除を成否両方で確認した。初回の使い捨て検証ではビルダーのメモリ指定の差で BuildKit が再作成されたため、以後のイメージ作成は既存ビルダーの割り当てを引き継ぐ。修正後はビルダーの起動時刻が変わらず、保持イメージからの SQL 27件・分離22件・TAP 90件も通過した。旧 `pggql-dev:pg18-iso-fixed-path-width-385` タグは現在の一覧にはなく、保持用には上記の検証済みツールチェーンを使う。ログは `apple-container-{temporary-base-tests,temporary-base-failure,toolchain-reuse-tests}.log`。
- 境界照合は `TEST_BASE_IMAGE=pggql-test-base:pg18-trixie sh tools/run-container-test.sh psql -X -At -v ON_ERROR_STOP=1` に、`pg18-iso-flat-match-predicates-boundary.sql` の最初の `COMMIT;` までと、各照合 SQL を順に渡す。TAP 単独では同じラッパーに `make -f Makefile.pgxs installcheck REGRESS= ISOLATION=` を渡す。外側のパイプと各試験の終了コードを保存する。メモリーも測る場合はゲストの `/sys/fs/cgroup/memory.{max,peak,events}` を記録する。TAP の停止失敗が再発したら `tmp_check/log/regress_log_002_storage` と `tmp_check/log/002_storage_storage.log`、ゲストのディスクを記録する。
- 今回の照合は `files/pg18-exists-{required-scope,distinct-logical,outlined,outlined-mixed-width}-boundary.sql`。`files/replay-pg18-exists-scope.sh` は旧照合と全回帰を同じ使い捨てゲストで実行し、論理条件の `pggql_test.baseline=false` で513本体の成功を確認する。旧失敗は `files/pg18-exists-distinct-logical-baseline.log`。列ごとの予算で16列がゲストのメモリー上限に当たった対照は `files/pg18-exists-outlined-placement.log`、文全体の予算で成功した結果は `files/pg18-exists-outlined-budget.log`、全回帰は `files/pg18-exists-outlined-suite.log`。
- `MATCH` のない単位表で直接射影する整数算術は `files/pg18-exists-arithmetic-unit-return-{boundary.sql,baseline.log,verified.log,suite.log}`。`baseline=true` は同じ構文木の対照と異なる構文木の旧失敗例を確認する。`baseline=false` はさらに2 MiB境界、位取りの分離、複数列の診断順、到達した第2列のエラー、末尾に小数点を付けた `GL04` の同形共有を検査する。
- 単純 `CASE` の照合対象にある整数だけの算術は `files/pg18-exists-arithmetic-case-selector-{boundary.sql,baseline.log,verified.log,suite.log}`。`baseline=true` では括弧付き照合対象の拒否、プロパティ付き算術の既存共有、513種類の旧失敗例を確認する。`baseline=false` ではさらに2 MiB境界、NULL、数値比較、短絡、診断と RLS を照合する。
- 複合 `RETURN` 式に含まれる行単位の集合関数の算術オペランドは `files/pg18-exists-arithmetic-embedded-set-{boundary.sql,baseline.log,verified.log,suite.log}`。`baseline=true` では513種類の旧失敗例、`baseline=false` では2 MiB境界、相関、同じ式の2つの引数、宣言上の位取り、診断順と端点 RLS を検査する。`ordinary embedded NULL` と `shared embedded NULL` の各区間の `WARNING:  01G11:` は1件。
- 直接射影する行単位の集合関数の算術オペランドは `files/pg18-exists-arithmetic-set-operand-{boundary.sql,baseline.log,verified.log,suite.log}`。`baseline=true` では513種類の旧失敗例、`baseline=false` では2 MiB境界（ネイティブの `COUNT(DISTINCT ...)` 16,256分岐、継承束縛を読む JSONB `AVG` 13,025分岐、別名で整列する JSONB `SUM`／`AVG` 11,214分岐）、型・位取り、診断順・NULL 除去・端点 RLS を検査する。`ordinary reached NULL`、`shared reached NULL`、`direct COUNT` の各区間で `WARNING:  01G11:` が1件ずつ出る。
- `RETURN` に直接書く算術式は `files/pg18-exists-arithmetic-projection-{boundary.sql,baseline.log,verified.log,suite.log}`。`baseline=true` では513種類の旧失敗例、`baseline=false` では2 MiB境界（単一列20,560分岐、継承束縛を読む入れ子13,443分岐、別名で整列する2列11,848分岐）、通常評価との一致、射影の単一評価と端点 RLS を検査する。
- `COALESCE` の引数は `files/pg18-exists-arithmetic-coalesce-{boundary.sql,baseline.log,suite.log}`。`baseline=true` では513種類の旧失敗例、`baseline=false` では2 MiB境界、通常評価との一致、選択引数の単一評価と端点 RLS を検査する。JSONB の宣言上の位取りは `test/sql/query_graph_ddl.sql` の恒久回帰で検査する。
- `CASE` の結果は `files/pg18-exists-arithmetic-case-results-{boundary.sql,baseline.log,verified.log,suite.log}`。`baseline=true` では513種類の旧失敗例、`baseline=false` では2 MiB境界、通常評価との一致、選択結果の単一評価と端点 RLS を検査する。JSONB の宣言上の位取りは `test/sql/query_graph_ddl.sql` の恒久回帰で検査する。
- `NULLIF` の第1引数は `files/pg18-exists-arithmetic-nullif-result-{boundary.sql,baseline.log,suite.log}`。`baseline=true` では513種類の旧失敗例、`baseline=false` では2 MiB境界、通常評価との一致、RLS による単一評価、JSONB 互換格納での未選択結果の宣言上の位取りを検査する。
- `NULLIF` の第2引数は `files/pg18-exists-arithmetic-nullif-{boundary.sql,baseline.log,suite.log}`。`baseline=true` では513種類の旧失敗例、`baseline=false` では2 MiB境界、通常評価との一致、RLS による第1引数の評価回数を検査する。
- 埋め込みの NULL 判定・単純 `CASE` の比較候補は `files/pg18-exists-arithmetic-case-null-and-simple-{boundary.sql,baseline.log,verified.log,suite.log}`。`baseline=true` では513種類の旧失敗例、`baseline=false` では2 MiB境界、通常評価との一致、RLS による照合対象の評価回数を検査する。
- 探索 `CASE` の比較は `files/pg18-exists-arithmetic-case-conditions-{boundary.sql,baseline.log,verified.log,suite.log}`。`baseline=true` では513種類の旧失敗例、`baseline=false` では同じ例の成功、2 MiB境界、通常評価との一致を照合する。全回帰ログには先行するマップ・算術の16本の境界照合の再実行も含む。各照合後に `SESSION CLOSE` して次に進める。
- プロパティマップの計算値は `files/pg18-exists-arithmetic-map-values-{boundary.sql,baseline.log,verified.log,suite.log}`。`baseline=true` では513種類の旧失敗例、`baseline=false` ではその結果、2 MiB境界、通常評価との一致を照合する。既存の `pg18-map-key-boundary.sql` と連結する際は、JSONB 互換グラフの作成をロールバックした直後に `SESSION CLOSE` を挿入する。
- 比較の左右の算術照合は `files/pg18-exists-arithmetic-predicands-{boundary.sql,baseline.log,verified.log,suite.log}`。`baseline=true` では513種類の旧失敗例、`baseline=false` ではその結果、2 MiB境界と通常評価との一致を検査する。
- 十進整数表記の照合は `files/pg18-exists-arithmetic-decimal-spelling-{boundary.sql,baseline.log,suite.log,regress.log}`。先行する連続 ASCII 整数の照合は `files/pg18-exists-arithmetic-wide-integer-{boundary.sql,baseline.log,verified.log,suite.log}`。`psql -v baseline=false` で新しい結果を検査する。旧照合を再実行する際は、解消済みの失敗を期待するブロックを除く。`pg18-exists-arithmetic-unary-sign-boundary.sql` の50～60行、`pg18-exists-arithmetic-{signed-integer,parentheses,multi-term}-boundary.sql` の各50～61行、`pg18-exists-arithmetic-{additive-property,leading-integer}-boundary.sql` の各50～62行、`pg18-exists-arithmetic-bindings-boundary.sql` の37～46行、`pg18-exists-arithmetic-product-boundary.sql` の36～45行、`pg18-exists-arithmetic-prefix-boundary.sql` の37～48行、`pg18-exists-division-program-boundary.sql` の35～45行、`pg18-exists-arithmetic-program-boundary.sql` の最初の `DO` ブロックが該当する。
- 今回の成果物は `$HOME/.copilot/session-state/eb0e527a-0f3e-4c41-a4b2-f35f2be25e90/files/`。算術の評価コードの照合 SQL とログは `pg18-exists-arithmetic-program-{boundary.sql,parity.log}`、全回帰は `pg18-exists-arithmetic-program-suite.log`（先行する照合はテストデータの誤りで中断し、修正後は別ログで通過）。旧512／513種類の境界は `pg18-exists-structure-budget-verified.log`。構造混在と宣言上の位取りの照合には `pg18-exists-{structure,declared-scale}-boundary.sql` の41行目以降を使う。乗除算は `pg18-multiplicative-operator-boundary.sql` の43行目以降、加減算は `pg18-additive-operator-boundary.sql` の34行目以降を使う。継承キーとマップの境界照合は `pg18-inherited-key-boundary.sql` と `pg18-map-key-boundary.sql`、射影・条件の照合は `pg18-computed-{keys,filter}-boundary.sql`。JSONB 互換グラフへ切り替えるときは、`SET LOCAL` でなくセッション認可ロールの `ALTER ROLE … SET pg_gql.home_graph` を実行してから `SESSION CLOSE` する。
- 前セッションの成果物は `$HOME/.copilot/session-state/cde25838-75b4-4c26-8060-cd6cd4de6a09/files/`。初期データは `pg18-iso-flat-match-predicates-boundary.sql`。既存の照合 SQL は `pg18-iso-exists-{property-keys,result-alias,scoped-sort-star-chain,scoped-rename}.sql`。`property-keys` の末尾の計算式は解消済みの旧失敗例。以前の停止時のログは `pg18-iso-exists-alias-property-tap-shutdown.log`。
- 関連ソースは [`parse.c`](src/query/parse.c)、[`query.h`](src/query/query.h)、[`plan.c`](src/query/plan.c)、恒久回帰は [`test/sql/query_graph_ddl.sql`](test/sql/query_graph_ddl.sql)。[開発手順](docs/development_ja.md)に Lean と Unicode 16.0／CLDR 46 UCA の再検証方法がある。Unicode 識別子・正規化・明示的な UCA 比較には検証済み範囲があるが、規格の適用箇所全体との照合は継続する。

## 実装・検証履歴

`gql.execute_ddl` では[ルートスキーマのパス](docs/phase_2_graph_ddl_ja.md)を使って同じグラフを作成・参照・削除できる。復号後127文字までのグラフ名を受け付け、必要に応じて格納スキーマを分ける。`gql.graphs` は論理名と `storage_schema` を表示する。DDL は外部ビューや無関係なテーブルを連鎖削除しない。`gql.request` の `native-typed-v3` では、`RESTRICT` で除去できない格納領域を残して GQL カタログから削除できる。直接 DDL の `RESTRICT` と SQL ヘルパー `gql.drop_graph(text)` の `CASCADE` は維持した。[引用符とエスケープ](docs/phase_2a_query_ja.md#対応機能表)も追加した。単引用符の文字列でバックスラッシュそのものを表すには `\\` が必要。GQL セッションの規則は未完了。

§12.1 のグラフ DDL は `CREATE` と `DROP` をセミコロンなしで連ねて実行できる。後続の句は同じ文の先行する変更を参照でき、失敗時は文全体をロールバックする。読取り専用トランザクションでは `25G03` を返す。`DROP GRAPH IF EXISTS` は存在しないグラフに警告 `01G03` を発行し、後続の句は実行する。

§4.7.3 と §12.4～§12.5 に従い、同名の論理グラフを通常の `CREATE GRAPH` で作成する場合と、存在しないグラフを通常の `DROP GRAPH` で削除する場合は `42000`。物理格納先の衝突と SQL ヘルパーの診断は変更しない。

`RETURN`／`SELECT` の結果列名は復号後に一意でなければならず、重複は `42000`（§4.7.3、§4.13.3、§4.15.4、§14.11）。`RETURN *` は宣言済みの入力列がない場合や `GROUP BY` と併記した場合も `42000`。入れ子の作業レコードの名前は入力列に含めない。

非選択の固定長アンビエント読取りでは、未定義・スコープ外の束縛に `42000` を返す（§4.7.3、§20.12）。単独の `RETURN`、句とインラインの `WHERE`、プロパティマップ、入力ソートキー、入れ子の `EXISTS` に適用する。束縛の可視範囲は変更しない。

作業グラフ上の非選択・固定長の読取りでは、パターン所属を可変長ビット集合で扱い、`MATCH`／`OPTIONAL MATCH` を通算で128パターン・128エッジ項まで受理する。パスの格納領域は項数に応じて確保し、1パスは64エッジ項まで。入れ子の `EXISTS` でも同じ上限を個別に適用し、後続句の束縛は先行する条件から見えない。`DIFFERENT EDGES` は同じ句の全パスで辺の同一性を検査する。既存の束縛・SQL 生成上限、量化・経路選択・`SELECT FROM` の照合ソース・書込みの4パターン／合計8エッジ項の上限は残る。一般の照合への適合は未確認。

この固定長読取りでは、述語の原子と照合用プロパティマップの項目を入れ子の `EXISTS` も含め合計256個まで指定できる。`SELECT`、量化・経路選択を伴う読取り、書込みは32個まで。スカラー式と計画パラメーターの上限は別に適用する。

`gql.request` の同じ固定長読取りでは、連続する `MATCH` や相関 `EXISTS` で同じ名前がノードと辺を指す場合も、入力行がなくても `42000` を返す（§4.7.3、§16.3、§22.13）。固定長 `EXISTS` で継承するパスと要素の衝突も同様。直接 SQL API の SQLSTATE と、型が一致する束縛の照合は変えない。

同じ範囲で、ノードとエッジに同じ変数名を宣言したグラフパターンは `42000`（§16.4 SR5）。コンマで区切った別パス、`OPTIONAL MATCH`、入れ子の `EXISTS` にも適用する。別のグラフパターン同士の型衝突は変更しない。

インライン条件の Flagger は、非選択・固定長のアンビエント `EXISTS` を介して別の束縛を参照する場合も、その `WHERE` に `G041` を報告する。内側で宣言した同名の結合変数や結果別名は外側参照と見なさず、後続の宣言で先行する参照を隠さない。実行は変更しない。

非選択の固定長読取りでは、数値型へ `CAST` した JSONB 格納プロパティとリテラル・要求パラメーターを比較するとき、相手を変換先の型に狭めない（§19.3）。正確な小数や `INTEGER` の範囲外の数値とも値で比較し、比較不能な非 NULL の動的なパラメーターには `22G04` を返す。型付き開放グラフのプロパティへの明示的な `CAST` は未対応（任意機能 `GA05`）。

[`gql.request`](docs/phase_2a_query_ja.md#リクエストのセッション) は、SQL のセッション認可ロールで最初の要求のコンテキストを初期化する（§4.5.2.2、§4.7.3）。固定のルートスキーマと空のセッションパラメーター辞書を用い、ホームグラフを同一性で保持する。権限と RLS は要求ごとの実効ロールで検査し、既存の `gql.query(NULL, …)` は作業グラフなしのまま。同じ入口で `gql.execute_ddl` が扱うグラフカタログ文を実行できる。カタログ要求は結果行を返さず、先行句も含めてエラー時にロールバックする。

単独または対応する読取り・カタログプログラム末尾の `SESSION CLOSE` は、結果を省略して論理 GQL セッションを終了する（§6、§7.3、§4.7.3）。先行処理の警告・エラーは維持し、エラー時は終了しない。次の要求でホームグラフを再解決する。セッション初期化時の時差（ID048）は `+00:00`。`gql.session_time_zone_displacement()` で確認でき、終了後は `NULL` となる。SQL の `TimeZone`、接続・トランザクション、直接 SQL API は変更しない。任意の時刻型機能、その他の GQL セッション・トランザクション機能、グラフデータ書込みとの統合は未完了。

対応する `gql.request` は主完了状態を PostgreSQL の `NOTICE` で返す（IW007、§4.8.4～§4.9）。空の束縛表 `02000` が要求内の警告に優先し、警告は行のある束縛表 `00000` と結果省略 `00001` に優先する。要求内の警告は規格の英語状態説明を `DETAIL` に添えた `WARNING` として別に出力する（IA002）。クライアントは `client_min_messages = notice` で完了通知を受け取り、`DETAIL` の1行目に結果種別、2行目に主完了状態の規格の英語説明（§4.9.2）を得る。SQL の結果形状、直接 API とカタログ実行権限は維持した。

経路選択のない固定長のアンビエント `gql.request` では、静的に型が分かる真偽値・文字列・`INTEGER`・正確数の式を `boolean`／`text`／`integer`／`numeric` で返せる。内部の JSONB キャリアは最終結果行で変換し、従来の `jsonb` 列定義も受け付ける。SQL の列定義による GQL の型推論や動的プロパティの変換は行わない。GQL の宣言結果型は公開しない（IA001）。内部の宣言型規則の検証とは区別する。
`gql.request` の `CASE` と `COALESCE` は、正確数の位取りが静的に分かる場合、候補から宣言型の最大の位取り（§22.19）を求め、選ばれた結果だけに反映する。`numeric`／`jsonb` 射影と後続の算術に適用し、16,383桁まで保持する。正確数の商は未選択の分岐でも宣言上の位取り1,000桁を使う。動的プロパティを含む一般の型・精度の推論と直接 SQL API は変更しない。

最上位の先頭ページでは、初期の単位行が残るかを `OFFSET`／`LIMIT` で判定して読取り全体を計画し、その後でソート式を評価する（§4.7.3）。非選択・固定長のアンビエント読取りでは、先頭・入力・末尾の不正な件数（固定長 `EXISTS` 内、リテラルの桁あふれ、過長文字列の型不一致を含む）も、未定義束縛や作業グラフ未設定などの注釈エラーを隠さない。有効なクエリの段階ごとの評価順と空入力の扱いは維持する。

`gql.request` は対応する読取り・カタログパーサーが検出した字句・構文エラーに `42000` を返す（§4.7.3）。パーサーが報告する `42000`、`22001`（U+0000 を含む過長リテラルも対象）、`22003` と読取り専用カタログ要求の `25G03` の `DETAIL` に規格の英語状態説明を添える（§4.9.2）。カタログ要求は実行前に文全体を構文検査し、実行経路は既存の SQL 関数とその `EXECUTE` 権限を引き続き使う。要求のページ件数（`22004`、`22G02`、`22G03`）と動的な JSONB オペランドの型の不一致（`22G03`）にも説明を添える。注釈エラーの優先順位、直接 SQL・Flagger・明示的なキャストの診断は変更しない。

グラフカタログ要求では、グラフの宣言・削除に続く余分なトークンや不完全な `AS COPY OF` の句も状態説明付きの `42000` で拒否する。任意のグラフデータ複製やカタログ手続呼び出しは引き続き未対応で、いずれのエラーでも先行するカタログ句は実行しない。

読取り要求でも、完結した `RETURN` の後の余分なトークン、右辺クエリのない集合演算、末尾セミコロン後の句を状態説明付きの `42000` で拒否する。識別できる未対応の連結・`NEXT`・トランザクション終了は `0A000` のまま。先行する結果式は評価せず、直接 SQL の診断は変更しない。

要求内の `RETURN` は、裸の束縛変数参照を除き `AS` 別名を必須とする（§14.11）。`EXISTS` 内や空入力でも、別名がなければ `42000` と状態説明を返す。二重引用符付きの束縛の暗黙別名、直接 SQL の無名項目拡張と Flagger は維持した。

`GROUP BY` のないアンビエント要求では、`DISTINCT` または集約を含む `RETURN` の末尾ソートは、集約の引数を除き結果別名に限定する（§14.10）。射影式と同じ式を書いても、改名前の参照を別名として扱わない。`RETURN` に集約も `GROUP BY` もない場合の集約キーと、末尾キー内の明示的な入れ子のクエリは、状態説明付きの `42000` を返す。直接 SQL、通常の非射影キー、集約引数が参照する入力スコープは変更しない。

`gql.request` のグラフ作成・削除では、単一のルートスキーマで解決できない親を指定すると `42000` と状態説明を返す（§12.4～§12.5、§17.1、§17.6）。`DROP GRAPH IF EXISTS` でも親の解決は必要。`TYPED` のない曖昧な `/Type`・`./Type` は、有効な `SESSION CLOSE` の直前でも従来どおり `0A000`。どちらのエラーでも先行句は実行せず、直接 SQL の診断は変更しない。

要求と Flagger の近似数リテラルは、最近接・偶数丸めで非ゼロ値を符号付きゼロに丸めることができる（§21.2、`IA005`）。最大有限値の検査、スカラー算術の指数範囲、直接 SQL でのアンダーフロー診断は変えない。

アンビエント要求の `RETURN` では、集約の引数に縦方向の集約を含めると、算術式・括弧・未選択の `CASE` 分岐を含め、注釈時に `42000` と状態説明を返す（§20.1、§20.9、§4.7.3）。対応する横方向の集約を引数全体に使う動作と直接 SQL の診断は変更しない。横方向の集約を含む複合引数は未対応。

固定長で経路選択を伴わない `gql.request` の読取りでは、通常の `WHERE` や入力の `ORDER BY`（先頭、`MATCH` 句の間、`RETURN` 前）でグループ変数を参照しない認識済みの集約に、状態説明付きの `42000` を返す（§20.1、§20.9、§4.7.3）。通常の値式の `COUNT(*)` はインライン条件でも拒否する。空入力、未選択の分岐、固定長の `EXISTS`、型付き開放グラフで確認した。対応する横方向の集約、`RETURN COUNT(*)`、直接 SQL、Flagger は変更しない。PostgreSQL 18.7 の全体試験と Lean の照合は `pggql-dev:pg18-iso-aggregate-annotation-149` で通過した。

`RETURN` 項目内でも、値式の括弧、`CAST` の引数、`CASE` の結果分岐、`COALESCE`、`NULLIF` が導入する通常の値式の `COUNT(*)` は、要求で状態説明付きの `42000` を返す（§20.9）。算術式、論理式をまとめる括弧、`CASE` の探索条件から直接参照する集約は引き続き使える。直接 SQL と Flagger は変更しない。PostgreSQL 18.7 の全体試験と Lean の照合は `pggql-dev:pg18-iso-return-count-scope-150` で通過した。

`gql.request` は `EXISTS` のグラフパターンと `MATCH` ブロックの短縮形にも展開後の制約を適用し、集約の引数と末尾のソートキーでは状態説明付きの `42000` を返す（§14.10、§19.4、§20.9）。通常の述語で認識済みの入れ子集約も `42000`。明示的なインライン `WHERE` には要素変数の宣言が必要で、匿名のプロパティマップは引き続き使える（§16.3、§16.7）。直接 SQL の拡張は維持し、集約内の短縮形は `PGGQL_AGGREGATE_EXISTS_SHORTHAND` で報告する。`IW011` の単一参照の選択を日英の点検表に追記した。`pggql-dev:pg18-iso-inline-annotation-152` で PostgreSQL 18.7 の SQL 27件、分離 22件、TAP 87件、Lean の照合、および型付き開放グラフでの再現試験が通過。最低適合全体の確認は未完了。

経路選択を伴わない固定長の `gql.request` では、インライン `WHERE` と `MATCH` のプロパティマップにも集約の注釈を適用する。認識済みの集約がグループ変数を参照しなければ、空入力・未選択の `CASE` 分岐・`EXISTS` 内でも状態説明付きの `42000` を返す（§16.3、§20.1）。量化パターンで未対応のインライン集約と直接 SQL の動作は変更しない。`pggql-dev:pg18-iso-inline-aggregate-153` で PostgreSQL 18.7 の SQL 27件、分離 22件、TAP 87件、Lean の照合、型付き開放グラフの診断と正常系が通過。

`gql.request` は末尾のソートキーを集約の後まで解析し、`GROUP BY` も `RETURN` 内の集約もない場合、または生成する `RETURN` 項目内の通常の値式に `COUNT(*)` がある場合に状態説明付きの `42000` を返す（§14.10、§20.9）。論理式をまとめる括弧は値式の境界ではない。`gql.flag` は複合キーの先頭にも `GQ14` と `GF20` を報告する。有効な複合集約キーの実行はまだ `0A000` で、単独の集約キーと直接 SQL の動作は変更しない。`pggql-dev:pg18-iso-terminal-sort-154` で PostgreSQL 18.7 の SQL 27件、分離 22件、TAP 87件、Lean の照合、型付き開放グラフの末尾ソート診断と正常系が通過。

`gql.request` と `gql.flag` のラベル式の上限を、要素に格納するラベル数（`IL001`）から分離した。ラベル名とワイルドカードを式ごとに合計256個まで受理し、257個は `54000`。直接 SQL の上限16個、格納上限、入れ子の深さ、ワイルドカードの `G074` は維持した。型付き開放グラフのノード・辺と入れ子の `EXISTS` で境界を確認した。§24.5.2 の点検表には `ID023`・`ID028` と `ID037` の具体値を記録した。PostgreSQL 18.7 の Apple Container イメージ `pggql-dev:pg18-iso-label-terms-155` で SQL 27件、分離 22件、TAP 87件、Lean の照合が通過。最低適合全体の確認は未完了。

読み取り専用トランザクションの `gql.request` は、`25G03` を返す前にグラフの存在と実効ロールの権限を検査する（§4.7.3、§12.1、§12.4～§12.5）。先行する句の変更をカタログに書き込まずに考慮し、条件なしの重複作成や存在しないグラフの削除、権限不足には状態説明付きの `42000` を返す。変更を伴わない有効な条件付き要求は `25G03`。直接 SQL の診断は維持した。`pggql-dev:pg18-iso-catalog-preflight-156` で PostgreSQL 18.7 の `query_graph_ddl`、SQL 27件、分離 22件、TAP 87件、Lean の照合が通過。

書き込み可能なトランザクションでも、開放グラフの作成とグラフの削除のみを連ねた `gql.request` は、実行前に全句の存在・権限を検査する。後続の句が `42000` で失敗する場合に、先行する句の警告や SQL DDL イベントトリガーが発生しない。論理グラフ名のロックを待つ要求は、先行トランザクションの確定後に検査し、実行時の検査も維持する。閉鎖型・名前付き型を含む書き込み可能な要求と直接 SQL の処理は変更しない。`pggql-dev:pg18-iso-catalog-sequence-157` で PostgreSQL 18.7 の `query_graph_ddl`、`storage_conditional_ddl`、SQL 27件、分離 22件、TAP 87件、Lean の照合が通過。§24.5.2 の点検表では診断レコードを任意の `GA08` と区別し、`ID085` の静的型選定を残課題にした。

`gql.flag` は `GF20` を、`RETURN` 後のソートキーの最外の値式に集約がある場合だけキーの先頭に1回報告する。`SELECT` 自身のページングに `GQ12`／`GQ13`、集約ソートに `GF20` は報告せず、射影で捨てた入力束縛をソートキーが参照する場合は参照位置に `GA07` を報告する（§5.3.2.1、§14.9～§14.12、§24.3）。`SELECT` の複合キーの `GQ14` と明示的な NULL 位置の `GA03` は維持した。Cor. 1 の §14.12 の修正で重複規則は削除されるが、`GROUP BY` の `GQ15` は §16.15 が適用される。クエリの実行と `SELECT` の `GQ16` の扱いは変更しない。`pggql-dev:pg18-iso-select-sort-flags-159` で PostgreSQL 18.7 の SQL 27件、分離 22件、TAP 87件、Lean の照合が通過。

`gql.request` の JSONB プロパティ読取りで、文字列長超過 `22001` とキャスト先の数値範囲超過 `22003` に §4.9.2 の状態説明を添える。射影、`WHERE` 用に合成する比較オペランド、`EXISTS` 内で末尾ページング前に評価するプロパティ、集約オペランドのキャストで、要求の診断を確認した。131,072 文字はマルチバイトでも受理し、直接 SQL の状態コードと説明は従来どおり。`pggql-dev:pg18-iso-property-status-162` で PostgreSQL 18.7 の SQL 27件、分離 22件、TAP 87件、Lean の照合が通過。

`gql.request` は、セッションが保持するグラフの参照先を削除・置換した後のアクセスに、状態説明付きの `22G11` を返す（§4.4.4、§4.9.2）。初期グラフが未設定の場合は `42000` のまま。削除のロールバック、同名置換、空入力と入れ子の `EXISTS` の注釈、グラフに依存しない要求と `SESSION CLOSE`、直接 SQL の同名グラフへのアクセスを確認した。`pggql-dev:pg18-iso-expired-session-graph-164` で PostgreSQL 18.7 の SQL 27件、分離 22件、TAP 87件、Lean の照合が通過。

`gql.request` の `RETURN` 項目そのものが `NULL` なら、括弧付きの場合も NULL 許容の `BOOLEAN` を選ぶ（§4.12.6、§21.2、`IA014`／`ID085`）。対応するアンビエント読取りは SQL の `boolean` または従来の `jsonb` で受け取れ、任意の SQL 型を推論に使わない。入れ子の `EXISTS`、別名による整列と重複除去、型付き開放グラフの各入力行の集約で確認した。算術や参照比較のオペランド、直接 SQL は変更しない。他の文脈での `NULL` の型決定は未完了。`pggql-dev:pg18-iso-null-return-type-165` で PostgreSQL 18.7 の SQL 27件、分離 22件、TAP 87件、Lean の照合が通過。

`gql.flag` は Cor. 1:2026 の §7.3 に従い、単独または読取り・カタログプログラム末尾の `SESSION CLOSE` を `GS18` として報告する。コメントや文字列には反応せず、文字位置は `SESSION` の先頭。フラグの検出だけではセッションを変更しない。`pggql-dev:pg18-iso-session-close-flags-166` で PostgreSQL 18.7 の SQL 27件、分離 22件、TAP 87件、Lean の照合が通過。

`gql.request` の `RETURN` は、文脈から型が決まらない NULL の既定型（NULL 許容の `BOOLEAN`）を、有効な `CASE`、`COALESCE`、`NULLIF` の結果にも適用する（§4.12.6、§20.7、§21.2、`IA014`／`ID085`）。既定型は射影項目にだけ適用し、条件式の分岐、算術・比較オペランドや参照の型推論は変えない。空の結果ページでも `NULLIF` の比較オペランドのエラーを報告し、直接 SQL の `jsonb` は維持した。`pggql-dev:pg18-iso-conditional-null-167` で PostgreSQL 18.7 の SQL 27件、分離 22件、TAP 87件、Lean の照合に加え、型付き開放グラフでの参照比較、入れ子の `EXISTS`、各入力行の集約で確認した。

`gql.request` の `RETURN` に射影する縦方向の `MIN`／`MAX` も、引数の型が決まらない NULL なら NULL 許容の `BOOLEAN` を既定とする（§20.9、§21.2）。従来の `jsonb`、引数の評価、`01G11` を維持する。型付き開放グラフで各入力行の集約、`DISTINCT`、別名整列、末尾 `LIMIT 0` に先行する評価エラーを確認した。`pggql-dev:pg18-iso-extremum-null-168` で PostgreSQL 18.7 の SQL 27件、分離 22件、TAP 87件、Lean の照合が通過。

`gql.flag` の `GG04` は §12.4 の `CREATE GRAPH ... LIKE` でのみ報告し、§12.6 の `CREATE GRAPH TYPE ... LIKE` には付けない。グラフ型の `GG02` と条件付き作成の `GC03` は維持し、名前解決や DDL 実行には影響しない。`pggql-dev:pg18-iso-like-flags-169` で PostgreSQL 18.7 の SQL 27件、分離 22件、TAP 87件、Lean の照合が通過。

`gql.request` の `DROP GRAPH` は、無関係な SQL スキーマが格納別名を占有していても論理グラフの有無で判定する（§12.5）。存在しなければ `42000`、`IF EXISTS` 付きでは `01G03` を返し、占有中のスキーマは変更しない。直接 SQL の DDL と作成時の格納衝突エラーは維持した。`pggql-dev:pg18-iso-drop-logical-alias-170` で PostgreSQL 18.7 の SQL 27件、分離 22件、TAP 87件、Lean の照合が通過。

`gql.request` の固定長アンビエント読取りは、同じグラフの同種の要素を選ぶ `CASE`、`COALESCE`、`NULLIF` を入力ソートキーにできる（§14.9、§16.17）。要素の内容は取得せず ID で比較する。型付き開放グラフの `RETURN` 前、`MATCH` の間、固定長 `EXISTS` の先頭と内側の `MATCH` 後で確認した。ノードと辺を混ぜる条件式は空入力でも `42000`、入力の複合キーには `GQ14` を付けない。`pggql-dev:pg18-iso-input-reference-sort-171` で PostgreSQL 18.7 の SQL 27件、分離 22件、TAP 87件、Lean の照合が通過。

`gql.request` の `CREATE GRAPH ... ANY` は、論理グラフが存在せず内部スキーマ名だけが占有されている場合、別名を割り当てる（§12.4）。先に試した格納名が空いても論理名で解決し、既存グラフの置換は格納名を維持する。無関係な SQL スキーマ、別名形式の論理名を持つ既存グラフ、直接 `gql.execute_ddl` の作成時の物理衝突診断は維持した。`pggql-dev:pg18-iso-request-storage-retry-173` で PostgreSQL 18.7 の SQL 27件、分離 22件、TAP 87件、Lean の照合が通過。172 ではカタログ文の連鎖、読取り専用時の重複判定、ホームグラフ経由の解決も確認した。

同じルートでグラフとグラフ型が名前を共有できないようにした（§4.2.5.3）。既存オブジェクトが別種なら `IF NOT EXISTS` や `OR REPLACE` でも `42000`。先に削除してから別種に名前を再利用でき、通常の SQL 型と `public` 以外のグラフ型はグラフ名を占有しない。混在する要求の事前検査と同名の同時作成にも適用し、SQL の DDL トリガーが別種を作成した場合も作成完了時に検出してロールバックする。`pggql-dev:pg18-iso-catalog-shared-names-175` で PostgreSQL 18.7 の SQL 27件、分離 22件、TAP 87件、Lean の照合が通過。

`gql.request` の固定長・非選択読取りでは、入力 `ORDER BY` の外側の集約を現在行ごとの単位表で評価する（§14.9、§16.17）。先頭、`RETURN` 前、`MATCH` の間、固定長 `EXISTS` 内で有効。複合キー、継承変数、選ばれない `CASE` 分岐、埋め込み U+0000 を保持する文字列、NULL 除去の `01G11` を確認した。`GROUP BY`、既存の水平集約、直接 SQL は変更しない。別の通常の値式に入った縦方向の集約は `42000` のまま。外側の集約を `GE09`、`GQ14`、`GF20` と誤判定しない。`pggql-dev:pg18-iso-input-aggregates-177` で PostgreSQL 18.7 の SQL 27件、分離 22件、TAP 87件、Lean の照合が通過。

§12.5 はカタログからグラフ記述子を削除するが、外部の PostgreSQL ビューの扱いは規定しない。ストレージ依存ビューがあると、要求 API の `DROP GRAPH` と `CREATE OR REPLACE GRAPH` は PostgreSQL の `2BP01` を返し、グラフとビューが残ることを確認した。ビューの削除後はグラフを削除できる。SQL/GQL 併用時の制約として日英の DDL 文書に明記した（`pg18-iso-catalog-sql-dependency-177.log`）。

固定長・非選択の `gql.request` では、先行キーだけで行順が決まっても後続の動的スカラーキーを比較可能か検査し、比較不能なら `22G04` を返す（§16.17、§19.3）。`RETURN` 前、`MATCH` の間、末尾ソート、相関 `EXISTS`、後続の空ページで確認した。検査対象はその段階に残った行だけで、直接 SQL は変更しない。`RETURN DISTINCT` は既存の比較を使うため、整列キーを繰り返しても同値の `INTEGER` と `FLOAT` は1行にまとまる。`pggql-dev:pg18-iso-distinct-sort-179` で PostgreSQL 18.7 の SQL 27件、分離22件、TAP 87件、Lean の照合が通過。動的キーの不具合は現行拡張の証拠であり、比較不能な宣言型の扱い（§22.14、§4.14.4）を別にせず最低適合の欠落とはみなさない。

末尾の `ORDER BY`（複合キーは任意機能 `GQ14`）が条件式で選んだ要素のプロパティを参照するとき、射影式と比較する際にプロパティ名も検査する。同じ要素式の異なるプロパティを射影しても、指定したキーで並べ替え、型付き開放グラフの比較不能値は `LIMIT 0` の前でも `22G04` と状態説明を返す。`pggql-dev:pg18-iso-property-sort-180`（PostgreSQL 18.7 Trixie）で SQL 27件、分離22件、TAP 87件、Lean の照合が通過。

末尾の複合 `ORDER BY`（`GQ14`）の式の再利用では、算術・連結の NULL 伝播を区切る括弧も区別する（§20.21、§20.23）。射影や先行キーに NULL を返す式があっても、別に評価すべきキーは `LIMIT 0` の前に `22012` または `22001` と状態説明を返す。評価の範囲を変えない括弧と直接 SQL の動作は維持した。`pggql-dev:pg18-iso-sort-scope-181`（PostgreSQL 18.7 Trixie）で SQL 27件、分離22件、TAP 87件、Lean の照合が通過。

`GC04`＋`GG01` の経路は、制約を課す閉鎖型・インライン型やコピー元のグラフを必要としない（§12.4）。181 上で5種のルート指定と開放型の表記を組み合わせた30系列について、`PROPERTY GRAPH` の作成・データ投入後の空グラフへの置換・削除、格納形式および `GC04`／`GG01` の静的フラグを確認した。開放グラフの必須のプロパティ・参照の意味論は別途点検が残る（`pg18-iso-open-graph-route-matrix-181.log`）。

固定長 `EXISTS` 内の `RETURN DISTINCT *` に続く二重引用符だけのキーは、展開後のローカル出力列に一致すれば列を参照する（§14.10–§14.11）。再掲された継承名は結果列にならず、静的 Flagger は同じパターンの後出の宣言と後続 `MATCH` の宣言を区別して `GQ14` を判定する。ノード・辺のインライン `WHERE` とプロパティマップ内の `EXISTS` では、`RETURN "名前"` がその要素自身を射影し、暗黙の別名を持つ。非ローカルなインライン参照（`G041`）は変更していない。`pggql-dev:pg18-iso-inline-quoted-return-183`（PostgreSQL 18.7 Trixie）で SQL 27件、分離22件、TAP 87件、Lean の照合が通過。

固定長の `gql.request` では、入力 `ORDER BY "名前"` もその段階で見える束縛と復号後に完全一致すれば名前参照になる（§14.9、§16.17、§21.3）。単引用符の文字列、名前に一致しないキー、後続の宣言、直接 SQL 読取りの動作は維持した。先頭、`MATCH` の間、入れ子のページ、正準等価でも一致しない名前、U+0000、継承参照の `G041` を確認した。`pggql-dev:pg18-iso-quoted-input-sort-184`（PostgreSQL 18.7 Trixie）で SQL 27件、分離22件、TAP 87件、Lean、正規化・XID・UCA の照合が通過。

末尾のソートで入れ子の `RETURN *` が出力しない継承変数を参照する場合、静的 Flagger は `GA07` と、最外の値式なら `GQ16` も報告する。内側で同じ名前を再掲しても適用し、ローカルな出力名は除外する。対応済みのスカラーキー `n.metric` と括弧付きの対照例で確認。未出力の要素そのものをキーにする経路は一部 `0A000` のままで、任意機能の範囲。`pggql-dev:pg18-iso-quoted-scope-final-186`（PostgreSQL 18.7 Trixie）で SQL 27件、分離22件、TAP 87件、Lean、正規化・XID・UCA の照合が通過。

181 で論理・比較・正規化の112件を、183 で型付き開放グラフのプロパティ・要素参照16件を確認した。後者は4種の保存型、明示的 NULL と欠落、NULL 参照、条件式の要素参照、そのプロパティ、相関 `EXISTS` を含む。これらは全体の宣言型・診断検証を完了するものではない（`pg18-iso-boolean-context-matrix-181-valid.log`、`pg18-iso-open-reference-property-core-183.log`）。

型付き開放グラフの固定長アンビエント `gql.request` では、プロパティの宣言上の値域が要素参照を含まないことを注釈に使う（`IV011`、§20.7、§20.11、§22.13～§22.14）。要素との比較、条件式の結果型の混在、プロパティを参照元とする再アクセスを、空入力や未選択分岐でも `42000` と状態説明で拒否する。単位表の `MIN`／`MAX` と多段アクセスも含む。格納値の種別は推測せず、動的スカラーの `22G04` と直接 SQL の診断は維持した。187 の独立プローブで宣言上の違反46件と対照9件が通過。最終版 `pggql-dev:pg18-iso-open-domain-188`（PostgreSQL 18.7 Trixie）で SQL 27件、分離22件、TAP 87件、Lean、正規化・XID・UCA の照合が通過。

`gql.request` で未認識の非予約語によるスカラー関数呼出しを、未対応機能と区別して `42000` と状態説明で拒否する（§4.7.3）。入れ子や未選択分岐でも関数名の位置を示す。未対応の `ABS` と直接 SQL は `0A000` のまま。`pggql-dev:pg18-iso-scalar-call-189`（PostgreSQL 18.7 Trixie、`174532cedd26`）で SQL 27件、分離22件、TAP 87件、Lean、正規化・XID・UCA が通過。`IA004`、`IA006` のリテラル変換と `IA010` の算術限界を別々に記録し、FLOAT リテラルの範囲端・中間値を独立の8件で照合した。188 の段階照合19件と、行の有無と射影値を区別した三段の `EXISTS` 10件も通過した。以前の入れ子プローブの警告2件は、内側が FALSE を射影したときに外側の `EXISTS` も FALSE と期待したオラクルの誤りだった。

型付き開放グラフの固定長 `gql.request` では、`SUM`／`AVG` のオペランドの宣言数値型を注釈で検査し、型が確定しなければ `0A000` ではなく `42000` と状態説明を返す（§20.9、§4.7.3）。直接のプロパティ、複合式、空入力、未選択分岐、入れ子、ソートキーで確認した。数値型が既知の式は従来どおり評価し、実行時の型不適合は `22G03` のまま。型付きプロパティの明示的な `CAST`、`COUNT`／`MIN`／`MAX`、直接 SQL は変更しない。`pggql-dev:pg18-iso-aggregate-domain-192`（PostgreSQL 18.7 Trixie、`75d2c5f57f1a`）で SQL 27件、分離22件、TAP 87件、Lean、正規化・XID・UCA が通過。独立照合は静的拒否10件と実行時の対照6件。

§24.5.2 の点検表で、`FLOAT` のリテラル変換（`IA004`／`IA006`）、`CASE`／`COALESCE` の暗黙の型変換（`IA005`／`IA006`）、算術を区別した。192 で条件式の丸め、範囲端、未選択分岐、比較を16件、通常スカラー型の表記と値を8件照合した（`pg18-iso-conditional-numeric-192-oracle.log`、`pg18-iso-scalar-type-forms-192-oracle.log`）。4種の正規名（`IV008`）と開放グラフの優先名（`ID089`～`ID091`）を日英の点検表に記録した。一般の数値代入・正確数型への近似、対応範囲外の型記述子はこの証拠に含まれない。

固定長の `gql.request` の入力 `ORDER BY MIN(n).weight` では、単位表の極値が返すグラフ ID を整数として参照先の検索に渡し、`42804` を起こさずにプロパティ値で並べ替える。`MATCH` 間、入れ子の局所・継承参照、比較式、辺、欠落した `OPTIONAL MATCH` の参照を含む。`pggql-dev:pg18-iso-input-reference-property-193`（PostgreSQL 18.7 Trixie）で SQL 27件、分離22件、TAP 87件、Lean、正規化・XID・UCA が通過。独立照合では binary64 で正確に表せない ID を使った型付き13件と JSONB 1件が通過（`pg18-iso-input-reference-property-193-strict.log`）。RLS 下でも可視行だけが整列し、隠れたノードは入れ子の `EXISTS` を真にしない（`pg18-iso-input-reference-property-193-rls.log`）。192 で基本パターン20件と `EXISTS` を含む式の文脈13件も一致した（`pg18-iso-core-{pattern,expr-context}-192-witness.log`）。

入力ソートキーそのものにある `MIN(n).weight` と、ソートキーの `CASE` の結果候補に書いた `MIN(n).weight` は集約のスコープが異なる。後者は独立した通常の値式であり、グループ変数がなければ静的に拒否する（§20.1、§20.7）。未選択の候補でも同じ。この拒否は整数 ID の受け渡しとは無関係。

193 の追加照合では、入力ソートの単純 `CASE` の選択式と `WHEN` の一次式にある参照極値を含む12件、`OPTIONAL MATCH` の NULL 補完・共有束縛・並行辺・相関 `EXISTS` の20件、条件式と文字・数値リテラルの20件、U+0000 を含むプロパティの正規化・比較・集約・ソートの18件が期待値と一致した。空照合・未選択分岐を含む静的型エラー21件も `42000` と状態説明が一致した（`pg18-iso-{input-extrema-case,optional-rebindings,core-literals-case,framed-string-expressions,core-annotation}-193-witness.log`）。Cor. 1 の §21.2 CR11.1 により、バイト文字列リテラルは `GV35`。その未対応は最低適合の不足ではなく、UTF-8 の文字列は引き続き必須範囲。

§24.5.2 の点検表に、結果レコードの64フィールド上限（`IL015`）、独自の要求完了副クラスを追加しない選択（`IE008`～`IE010`）、対応済みの固定長要求の動的オペランドで緩い型変換を行わない選択（`IW018`）を記録した。193 で明示列・`RETURN *` の64／65フィールド境界を確認した。型付き・JSONB の両格納形式で、実行時のスカラー型が違う8件は `22G03` と状態説明が一致し、正常系2件も通過した（`pg18-iso-choice-{il015,iw018}-193-oracle.log`）。

`gql.request` は予約語でも関数呼出しの構文を持たない `MATCH`、`INTEGER`、`LIMIT` などを `42000` と状態説明で拒否する。未選択分岐や入力が空の入れ子でも診断する。既知の未対応関数と直接 SQL・Flagger の従来の診断は維持した。194 の独立照合は不正な呼出し8件、任意の呼出し9件、API の対照2件、必須式2件。193 では入力ソートのスカラー極値15件、固定長パターンのプロパティマップ10件、既知の文字列の共通型9件（`IW019`、U+0000 と131,072文字の上限を含む）を追加確認した。`IW021` の一般の型優先順位は未検証。

`gql.request` と `gql.flag` でアンビエントクエリを囲む波括弧（§14.3）は、再帰する副クエリの深さに数えない。従来は括弧だけの33段、または括弧32段と `EXISTS` 1個の組合せでも `54000` になった。再帰する副クエリと直接 SQL API の32段制限は維持。`pggql-dev:pg18-iso-ambient-braces-195`（PostgreSQL 18.7 Trixie）で SQL 27件、分離22件、TAP 87件、Lean、正規化・XID・UCA の照合が通過した。32,768対の括弧を使った独立照合で、外側の束縛を継承する `EXISTS` の真偽、`GA03` の文字位置、不足した閉じ括弧の `42000` と状態説明を確認した（`pg18-iso-ambient-braces-195-oracle.log`）。

195 では実際に再帰する `EXISTS` も1・4・8・16・24・32段で、波括弧の有無にかかわらず結果が一致した。§4.3.5 の `IL001` はラベル数の下限・上限ともに実装定義のため、辺のラベル1個はその選択として記録した。ノード0・16個と辺1個の格納・照合、およびノード17個・辺0個の拒否を確認した（`pg18-iso-choice-il001-195-strict.log`）。

`gql.request` は `1 + * 2` など、スカラー式のオペランドを始められない演算子や区切り記号を `42000` と状態説明で拒否する。未選択の `CASE` 分岐や入力が空の `EXISTS` にも適用する。既知の未対応構文と直接 SQL・Flagger の診断は変更しない。`pggql-dev:pg18-iso-scalar-punctuation-196`（PostgreSQL 18.7 Trixie）で SQL 27件、分離22件、TAP 87件、Lean、正規化・XID・UCA の照合が通過した。独立照合では不正構文12件、未対応4件、正常5件、直接 SQL・Flagger の対照2件を確認し、マルチバイト文字・コメントの後と入れ子の式で不正な記号の位置も確認した（`pg18-iso-scalar-punctuation-196-{strict,position}.log`）。

固定長の `gql.request` は、比較やプロパティ参照元の注釈で `SUM`／`AVG` の結果を数値と判定する。単一要素の参照と比較した場合は、入力ソート、単純 `CASE`、入れ子の `EXISTS` でも `0A000` ではなく `42000` と状態説明を返す。`pggql-dev:pg18-iso-aggregate-reference-domain-197`（PostgreSQL 18.7 Trixie）で SQL 27件、分離22件、TAP 87件、Lean、正規化・XID・UCA の照合が通過した。型付きグラフの有効・空入力で不適合14件と正常5件を独立照合した（`pg18-iso-aggregate-reference-domain-197-strict.log`）。196 では、同一辺の再束縛、向きとラベル式、欠損した外側の束縛との相関、入れ子の `RETURN *` など18件で結果と空のフラグ一覧が一致した（`pg18-iso-core-context-196-probe.log`）。

`gql.request` と `gql.flag` で `("n").metric` のようなプロパティ参照元の二重引用符付き識別子を、括弧があっても束縛として扱う（§20.11、§21.3）。プロパティ参照のない括弧付き文字列と直接 SQL の解釈は変更しない。`pggql-dev:pg18-iso-quoted-property-source-198`（PostgreSQL 18.7 Trixie）で SQL 27件、分離22件、TAP 87件、Lean、正規化・XID・UCA の照合が通過した。ノード・辺、継承束縛、復号名など15件をフラグなしで確認し、無効な復号名と括弧の32／33段境界を含む対照5件も一致した（`pg18-iso-quoted-property-source-198-strict.log`）。

単純 `CASE` の照合対象と `WHEN` 候補で、`(n).metric` のように参照元だけを括弧で囲んだプロパティ参照を受け付ける（§20.2、§20.7、§20.11）。オペランド全体を囲む形式は従来どおり拒否する。直接 SQL と集約のスコープ・フラグは維持した。`pggql-dev:pg18-iso-case-property-source-199`（PostgreSQL 18.7 Trixie）で SQL 27件、分離22件、TAP 87件、Lean、正規化・XID・UCA の照合が通過した。独立照合では辺、継承束縛、欠損値、入力ソートを含む14件で結果と空のフラグ一覧が一致し、不正構文・不適合型7件の `42000`、深さ境界、任意構文と直接 SQL の対照も確認した（`pg18-iso-case-property-source-199-oracle.log`）。

固定長の要求では、比較や単純 `CASE` の中で、引数が型なしの NULL となる `MIN`／`MAX` の型を単一ノード・辺の比較相手から決める（§19.3、§20.7、§20.9、§21.2）。`MIN(UNKNOWN)` など型が決まっている場合の `42000`、引数の評価時のエラー、直接 SQL は変更しない。`pggql-dev:pg18-iso-null-extremum-context-200`（PostgreSQL 18.7 Trixie）で SQL 27件、分離22件、TAP 87件、Lean、正規化・XID・UCA の照合が通過した。独立照合は投影・相関など14件で結果と正確な警告回数が一致した。入力ソートも結果は一致したが、行非依存の `ORDER BY MIN(NULL)` では2行に対し `01G11` が1件にまとまる。199 と200で共通であり、行に依存する引数では2件になる。入力ソートの警告回数と他の型決定文脈は引き続き監査対象（`pg18-iso-null-extremum-context-200-{oracle,sort-baseline}.log`）。

固定長の要求の入力ソートでは、定数の引数でも集合関数の単位表を現在行に結び付け、NULL の除外ごとに `01G11` を返す（§16.17、§20.9）。先頭の集合関数付きソートも `LIMIT 0` の前に単位行を評価する。先行するページが空なら評価しない。`pggql-dev:pg18-iso-input-sort-unit-203`（PostgreSQL 18.7 Trixie）で SQL 27件、分離22件、TAP 87件、Lean、正規化・XID・UCA の照合が通過した。独立照合30件で結果・警告回数・完了状態が一致し、空入力とゼロ件制限の評価対照3件も確認した。200→203 で、2行の `ORDER BY MIN(NULL)` は警告1→2件、先頭ソートの `LIMIT 0` は0→1件。この時点では、相関しない `EXISTS` 全体の再利用が残っており、外側2行に対する独立した単位表の集約射影は両イメージとも1件、相関版は2件だった（`pg18-iso-input-sort-unit-203-{oracle,seed-nested-baseline}.log`）。

固定長・非選択のアンビエント要求では、NULL を除外し得る集合関数を含む `EXISTS` を現在の行に結び付け、外側に依存しない明示的な副クエリや述語付き短縮形でも `01G11` を保持する（§16.3、§19.4、§20.9）。後続の `MATCH` の候補を判定するときは、入力行を区別して `Memoize` による警告の共有を防ぐ。外側2行に対する独立した単位表の集約射影は203の1件から207の2件、内側に2照合ある場合は2件から4件。先頭の `AVG` と `LIMIT 0`、空入力、任意照合、未選択の `CASE` 分岐を含め、`pggql-dev:pg18-iso-exists-warning-207`（PostgreSQL 18.7 Trixie）の独立照合35件で結果・警告回数・完了状態が一致し、評価対照3件も通過した。SQL 27件、分離22件、TAP 87件、Lean、正規化・XID・UCA の照合が通過。外側に依存しない `COUNT(*)` の `EXISTS` は `InitPlan` による再利用を維持した（`pg18-iso-exists-warning-207-{tests,oracle,plans}.log`）。任意の焦点付き `SELECT` と直接 SQL は変更対象外。

固定長の `gql.request` では、`(NULL).p`、NULL しか返さない条件式、`MIN(NULL).p` など、ノード・辺の宣言型を決められないプロパティ参照元を注釈時に `42000` と状態説明で拒否する（§4.7.3、§20.11、§21.2）。空入力・未選択分岐・入れ子も含む。参照型が決まっている NULL のプロパティ取得と直接 SQL の診断は維持した。PostgreSQL 18.7 Trixie の `pggql-dev:pg18-iso-null-property-source-208` で SQL 27件、分離22件、TAP 87件、Lean、正規化・XID・UCA が通過。独立照合10件で207の `0A000` から208の `42000` への変化を確認し、`GC04`＋`GG01` のルート指定、重複作成時の事前注釈、置換後の空グラフ、削除の対照も両版で通過した（`*-null-property-oracle.log`）。最低適合全体の確認は未完了。

`gql.flag` は、自然結合の宣言型に経路全体が含まれる場合にも `GA09` を報告する（§16.3、§22.13）。新たに出力する経路だけでなく、先行する `MATCH` や外側から継承した作業束縛の経路も対象で、共通の結合キーである必要はない。明示的な比較は引き続き演算子の位置で報告する。局所部分経路、後続の定義、兄弟 `EXISTS` の経路は自然結合のフラグに混入しない。`pggql-dev:pg18-iso-ga09-joins-210`（PostgreSQL 18.7 Trixie、manifest list `sha256:4b1c7d5d4e6143798d4de00fb670c0469c2d59e48f55fc72a9130243d4197dfd`）で独立照合14件の `GA09` の文字位置と実行結果が一致し、208では暗黙のフラグがなく実行結果は同じだった。SQL 27件、分離22件、TAP 87件、Lean、正規化・XID・UCA も通過した。別のカタログ照合では、非所有ロールによる削除の `42000`、権限違反を含む列での先行 DDL の不成立、`SERIALIZABLE` で置換したグラフの元の識別子と行の復元を確認した（`pg18-iso-ga09-joins-210-{tests,ga09-oracle,catalog-oracle}.log`）。フラッガー全体と §24.5.2 の棚卸しは引き続き未完了。

`gql.flag` は、読取りの `RETURN` 項目内で値式の括弧、`CAST`、`COALESCE`、`NULLIF` または `CASE` の結果分岐が導入する通常の値式にある縦方向の集約を `PGGQL_VERTICAL_AGGREGATE_SUBEXPRESSION`、対応する水平集約を `GE09` として集約関数の位置で報告する。算術・文字関数のオペランドや論理式をまとめる括弧だけでは、その構文境界を作らない。末尾ソートの `GQ16` にも同じ境界判定を使う。`GA07`、実行と入れ子の `EXISTS` のスコープは変更しない。

`gql.flag` は、水平集約でグループの各要素に単独の変数参照ではない式を適用するとき、集約関数の位置で `GQ17` を報告する（§22.7）。`COUNT(e)`、明示的なリスト、内側の集約結果のみを引数に取る外側の集約は対象外。`pggql-dev:pg18-iso-gq17-aggregate-211`（PostgreSQL 18.7 Trixie、manifest list `sha256:2951554aebcefbfb2d725fff2458527416fe92d291075d14e19dcfa0aaf409f5`）で関連 SQL 回帰3件と独立照合11件が通過。210と比べ、該当する8件に `GQ17` が増え、読取り結果と書込み結果は一致した（`pg18-iso-gq17-aggregate-*oracle.log`）。別途210では、NULL を含むスカラー式358件と、匿名パターンの多重度・任意照合・相関 `EXISTS` を含む固定長の型付きグラフ39件が期待値と一致した（`pg18-iso-ga09-joins-210-{scalar,working}-matrix.log`）。

`IW021` の点検では、タグ付き SQL プロパティ値の読取りと動的型の優先順位を区別した。211では、値が等しい `INTEGER` と `FLOAT` でも射影はタグを保持し、比較と `DISTINCT` は数値で判定することを確認した。NULL を引数とする文字列連結と `LEFT`／`RIGHT` も、SQL の返却型に依存しない NULL 判定で照合した（`pg18-iso-gq17-aggregate-211-type-oracle.log`）。型優先順位の選択と最低適合全体の確認は未完了。

`gql.flag` は、名前付き `INSERT` 経路、空の `INSERT` プロパティ指定、1項目内で複数ラベルを `&` でつなぐ `SET`／`REMOVE` を、それぞれ独自の拡張として報告する（§13.3～§13.4、§16.5）。`SET n = {}` や個別のラベル項目には独自フラグを付けない。`pggql-dev:pg18-iso-write-flags-212`（PostgreSQL 18.7 Trixie、manifest list `sha256:446c30ec9af3af382ce1dec4ca4dc414406a719eefd6c349d7cdc28f4e2f6515`）で追加5件の文字位置が一致し、211と比べて実行結果と ISO フラグは不変。SQL 27件、分離22件、TAP 87件、Lean、Unicode 16.0 正規化・XID、CLDR 46 root/UCA も通過した（`pg18-iso-write-flags-212-{tests,comparison,oracle}.log`）。

`gql.flag` は、グループ変数の各要素にスカラー式を適用し、集約せずリストとして返す `RETURN` 項目の先頭を `PGGQL_GROUP_MEMBER_PROJECTION` として報告する。単独のリスト参照、明示的なグループアクセサー、集約結果のみを使う式には付けない。`pggql-dev:pg18-iso-group-projection-213`（PostgreSQL 18.7 Trixie、manifest list `sha256:459c714eed87e70a14b72603dced8a7e3e21ac198bd81f33bcdc0220bb901525`）で、文字位置57・80・126の3件だけが増え、212との読取り・書込み結果と既存フラグは一致した。SQL 27件、分離22件、TAP 87件、Lean、Unicode 正規化・XID・UCA が通過した（`pg18-iso-group-projection-213-{tests,projection-oracle}.log`）。

Unicode 16.0 の大小文字対応2,981コードポイントの完全な変換を `make test-unicode` に組み込んだ。SQL テキストと U+0000 を含むフレームで各5,962件を NFC 出力規則込みで比較し、GQL 要求で語末シグマの文脈依存変換を行わないことも確認した（`pg18-iso-group-projection-213-unicode-case.log`）。開放グラフの固定長 `MATCH` の自然結合も、共有ノード・辺の同一性、共有・非共有の NULL、空入力でも異種参照を `42000` で拒否することを7件で確認した（`pg18-iso-group-projection-213-iw021-joins.log`）。`IW021` 一般、Unicode と静的 Flagger を含む最低適合全体の確認は未完了。

単純 `CASE`（§20.7）の `WHEN IS TRUE` や `NORMALIZED` を欠いた `WHEN IS NFD` は、未選択の分岐や空入力でも `gql.request` で状態説明付きの `42000`、Flagger で `42601` を返す。認識した未対応の任意 `IS` 述語には `0A000` を維持し、直接 SQL は変更しない。`pggql-dev:pg18-iso-case-suffix-214` で独立照合12件と関連 SQL 回帰3件が通過した。

`gql.flag` は句レベルの `WHERE` でスカラー式をグループの各要素へ暗黙に適用するオペランドの先頭を `PGGQL_GROUP_MEMBER_PREDICATE` として報告する。単独のグループ参照、ホップのインライン条件、水平集約は対象外。`pggql-dev:pg18-iso-group-predicate-215`（PostgreSQL 18.7 Trixie、manifest list `sha256:868d0a9dac120bf07063557e9bfb95f125002eefc65f6fc614da9e67f470dd84`）では、読取りと書込みの両方で文字位置66・95の2件を追加し、214と既存フラグ・実行結果が一致した（`pg18-iso-group-predicate-{214,215}-oracle.log`）。SQL 27件、分離22件、TAP 87件、Lean、Unicode 正規化・大小文字変換・XID・UCA が通過した（`pg18-iso-group-predicate-215-tests.log`）。ソートキー、書込み値、入れ子グループの葉ごとの集約については、この変更での Flagger 対応を主張しない。

§21.2・§21.4 の十進数値トークンは UTF-8 の `Nd` を受理する。数字値の変換は数値トークン内に限り、基数接頭辞付き整数・16進エスケープ、識別子・文字列、Flagger の文字位置は変更しない。`pggql-dev:pg18-iso-unicode-digits-218`（PostgreSQL 18.7 Trixie、manifest list `sha256:bb707b3319ee452e27cb851a403c53167411882cc97a7e32a2fd2e07ebe50652`）で、Unicode 16.0 の全760字を整数・小数部・仮数部・指数部で UCD と照合した。異なる文字体系を混ぜた10件も ASCII と値・位取り・フラグ位置が一致した。SQL 27件、分離22件、TAP 87件、Lean、Unicode・UCA が通過した（`pg18-iso-unicode-digits-218-{tests,parity}.log`）。これは十進数字の字句規則の検証であり、最低適合全体の確認は未完了。

`gql.flag` は入力・末尾のソートキーでグループの各要素へ直接適用する式の先頭を `PGGQL_GROUP_MEMBER_SORT_KEY` として報告する。単独のリスト参照・明示的なグループアクセサー・集約結果・計算済みの射影別名には付けない。`pggql-dev:pg18-iso-group-sort-219`（PostgreSQL 18.7 Trixie、manifest list `sha256:b328ec4101a7780605f61c0994b251eab6d00286b3064b9aea532be5f6d02b0a`）で、読取りの入力55・末尾103、書込み前の入力55の位置にのみ追加し、218との既存フラグ、別名だけの対照、選ばれた行が一致した。関連 SQL 回帰3件も通過した（`pg18-iso-group-sort-218-baseline.log`、`pg18-iso-group-sort-219-{query,oracle}.log`）。書込み値と入れ子グループの葉ごとの集約はこの変更の対象外。

`gql.flag` は `INSERT`・`SET` の値式でグループの各要素へスカラー式を直接適用する場合に `PGGQL_GROUP_MEMBER_WRITE_VALUE` を報告する。置換マップではプロパティごとに判定する。`pggql-dev:pg18-iso-group-write-value-220`（PostgreSQL 18.7 Trixie、manifest list `sha256:368ab4f1b1639a47342754b488d4a5ebc5e046fe6bdcd84be57d8148bcd1f701`）で INSERT、単一 SET、置換 SET の各先頭75・61・63にだけ追加し、219との既存フラグと格納結果が一致した。SQL 27件、分離22件、TAP 87件、Lean、Unicode・UCA が通過した（`pg18-iso-group-write-value-220-{tests,oracle}.log`）。別に、入れ子の必須式14件で型の不一致10件が状態説明付き `42000`、有効な対照4件が真を返すことを219で確認した（`pg18-iso-219-core-annotation-probe.log`）。§21.2 のリテラルの丸め選択 `IA005` を日英の点検表に追加した。

`gql.flag` は、標準が一つの要素参照リストを集約する箇所（§22.6～§22.7）で、pggql が最内層リストごとに集約する場合に `PGGQL_GROUP_LEAF_AGGREGATE` を報告する。外側の反復に加えて内側の辺または部分経路が量化される場合が対象で、単独参照にも付く。`pggql-dev:pg18-iso-ragged-reduction-221`（PostgreSQL 18.7 Trixie、manifest list `sha256:b7b3078371ca5a485cd1e95c693692c5c9e4c4a661a6f41850547d91059d222a`）で新規6位置を確認し、220との既存フラグ・平坦な集約 `2`／`1`、入れ子の集約 `{1,1}` と格納値 `[1, 1]` が一致した。明示的なグループリストの集約は対象外。SQL 27件、分離22件、TAP 87件、Lean、Unicode・UCA が通過した（`pg18-iso-ragged-reduction-220-baseline.log`、`pg18-iso-ragged-reduction-221-{tests,oracle}.log`）。

§21.2 の `@` は開始引用符に隣接する場合だけ未対応の `GL11` の接頭辞として扱う。単独の `@`、空白・コメントを挟む形、引用符のない名前の前の `@` は `gql.request` で状態説明付きの `42000`。`pggql-dev:pg18-iso-raw-quote-prefix-222`（PostgreSQL 18.7 Trixie、manifest list `sha256:86e81125feeb8ae23fbbac9b3c41eed32f5246d1b154fd015bf5ec52a41fecae`）で不正な接頭辞5件と未対応の対照3件を照合し、SQL 27件、分離22件、TAP 87件、Lean、Unicode・UCA が通過した。別の固定長照合19件では、無名パターンの重複行、`OPTIONAL MATCH` の NULL、相関 `EXISTS`、プロパティと集約を確認した。`-[e]-` は向きを限定しないため、有向辺・無向辺各1本の両方向に一致する（`pg18-iso-raw-quote-prefix-222-{tests,oracle,ambient}.log`）。

同じ222で、§16.3 の候補評価を22件照合した。継承参照が NULL または局所候補と異なっていても、自然結合に先立つ `WHERE`・インライン条件・プロパティマップの候補評価は `22012` と状態説明を返し、相関 `EXISTS` 内でも同じ順序だった。入力または候補が空の場合と未選択の射影では誤って評価しない。別の列挙器では3ノード・5辺（有向および無向の自己ループを含む）の3種の必須辺方向を組み合わせ、2ホップ、コンマ区切り、連続 `MATCH`、`OPTIONAL MATCH` のノード・辺 ID と NULL の多重集合72件が一致した。§21.2～§21.3 の文字列とコメントの343件も一致した。制御文字・未割当文字・非文字・双方向制御文字の生の記述とエスケープを区別し、サロゲートと上限超過のエスケープは状態説明付き `42000` を確認した。いずれも実装変更なし（`pg18-iso-222-{match-qualification-probe,fixed-core-oracle,quote-repertoire-probe}.log`）。

§21.2～§21.3 の引用・コメントの外にある `\` を、`gql.request` で状態説明付き `42000` とする。`pggql-dev:pg18-iso-reverse-solidus-223`（PostgreSQL 18.7 Trixie、manifest list `sha256:366a61a2d6da2282254dfe4652f47623138b318110adf284eb1a7bac8b2c2087`）で、裸のオペランド、別名、未選択の `CASE`、空入力の `EXISTS`、カタログ名の直後の5件を修正した。引用内のエスケープ、コメント、未対応の経路構文、直接 SQL・Flagger の対照8件は222から変更なし。SQL 27件、分離22件、TAP 87件、Lean、Unicode・UCA が通過した（`pg18-iso-223-reverse-solidus-{baseline,oracle}.log`、`pg18-iso-reverse-solidus-223-tests.log`）。

`IA014`／`ID085` の点検では、222で裸の `NULL`・`CASE`・`COALESCE`・`NULLIF` を使う入力ソート（入れ子を含む）、文字列・比較の文脈による NULL 伝播、`COUNT` と極値の真偽値による23件の照合が一致した。数値宣言型を必要とする `SUM(NULL)` と `AVG(NULL)` は `42000` と状態説明を返した。この点検は SQL キャリアから一般の GQL 宣言型を推定するものではない（`pg18-iso-222-null-context-probe.log`）。

223の型付き開放グラフで、6文脈（`RETURN`、句の `WHERE`、インライン条件、入力ソート、明示形の `EXISTS` の `RETURN`、短縮形の `EXISTS` の `WHERE`）を照合した。スカラー式90件（フラグなし）、参照式102件、空入力での静的な `42000` と状態説明54件が一致。入力・`MATCH` の間・末尾の実際の行順14件と、ラベル式、プロパティマップ内の `EXISTS`、静的・動的な型診断の18件も一致した。`NULLIF(n,n).p` と型が決まらない `NULLIF(NULL,n).p` を区別し、非 NFC の連結は入力のコードポイント列を保持する（`IW017`）。実装変更なし。各照合は `pg18-iso-223-{core-context,reference-context,order-context,scalar-discrepancy}-probe.{sql,log}` に保存。一般の宣言型の結合、任意の入れ子、§24.6 全体は未完了。

§6・§9.2 のプログラム末尾の検査を読み取り・カタログ要求で共通化した。`COMMIT`／`ROLLBACK` の後に余分なトークンがある場合と、不完全な `NEXT`／`YIELD` は状態説明付き `42000`。認識できる未対応の後続構文は `0A000` のまま。223で再現した11件を `pggql-dev:pg18-iso-program-tail-224`（PostgreSQL 18.7 Trixie、manifest list `sha256:4be63bcb8b341dc94b15d1c4788fc2ace8ce8e669b65e0fda0b3a6b0e7503ae9`）で修正し、独立照合18件でカタログ・セッションの保持も確認した。SQL 27件、分離22件、TAP 87件、Lean、Unicode・UCA が通過した（`pg18-iso-224-program-tail-{baseline,oracle}.log`、`pg18-iso-program-tail-224-tests.log`）。未対応の後続文自体の構文・注釈は対象外。

224で §22.18～§22.19 の既知スカラー型の条件式を独立に29件照合した。正確数17件は未選択の除算・集約の宣言上の位取りと、整数部131,072桁・小数部16,383桁の同時保持を含む。近似数6件は binary64 のビット列で偶数丸めと符号付きゼロを、文字列・真偽値6件は U+0000、分解文字列と NULL の文脈を確認した。`NULLIF` の比較値の位取りは第1引数に移らない。実装変更なし（`pg18-iso-224-declared-combination-probe.{sql,log}`）。これらは値の照合であり、動的プロパティや §22.20 の最も特定的な静的型の選択は含まない。

`gql.request` は `?` をトークンとして扱い、スカラー式・別名・カタログ名や、ノード単体などの不正な位置に対して状態説明付き `42000` を返す。最小長が正の辺・括弧付き経路の `?` は引き続き未対応の `G037`（§16.7、`0A000`）。直接 SQL と Flagger は変更なし。224で再現した11件を `pggql-dev:pg18-iso-question-mark-225`（PostgreSQL 18.7 Trixie、manifest list `sha256:24eff0f0d557b5a0b3f89964c2f47c5878f834b0cee36f338273315e231e64b2`）で修正し、診断21件と対照2件を独立に照合した。SQL 27件、分離22件、TAP 87件、Lean、Unicode・UCA が通過した（`pg18-iso-225-question-mark-{baseline,oracle}.log`、`pg18-iso-question-mark-225-tests.log`）。

`~` を使えない位置の状態説明付き `42000` と、チルダ付きの照合・挿入・辺型パターンの未対応診断 `0A000` を区別する。複合区切り `<~`／`<~[`／`<~/` を経路側で識別し、直接 SQL・Flagger は変更しない。225で再現した誤分類14件を `pggql-dev:pg18-iso-tilde-226`（PostgreSQL 18.7 Trixie、manifest list `sha256:72faa0066ab8ae107feb5e5d727414dfb54f48cd6c249bf3889b818d371558c5`）で修正した。独立照合27件と対照2件、`?` の再照合、SQL 27件、分離22件、TAP 87件、Lean、Unicode・UCA が通過した（`pg18-iso-226-tilde-{baseline,oracle}.log`、`pg18-iso-tilde-226-tests.log`）。

225と226の固定長 `EXISTS` を23件照合した。2、4、8、16、32段で最外層のプロパティを読み、真偽の両方を確認した。同名の候補の資格付け、任意照合での継承参照と NULL、内側のソートを後続の空の `MATCH` が省略しないこと、空入力の静的な `42000` と実行時の `22012` の状態説明も一致した。エンジン変更なし（`pg18-iso-225-nested-scope-probe.{sql,log}`、`pg18-iso-226-nested-scope-recheck.log`）。

226で正確数リテラルを返せる一方、同じ値の要求パラメーターを `42804` で拒否する差異を再現した（§20.4、§22.1）。227で `gql.pack_exact_scalar(numeric)` と `gql.request` への正確数フレーム入力を追加した。格納プロパティと従来の `gql.query_typed` は引き続き拒否する。整数部131,072桁、スケール16,383、binary64 との精密比較、空入力での静的な `42000`、プロパティマップ・ソート・相関 `EXISTS` を独立照合した。`pggql-dev:pg18-iso-exact-parameter-227`（PostgreSQL 18.7 Trixie、manifest list `sha256:c0b06094a1a61d7e48bdea7563db75ea3af7644d31788ef5ca841d79e4adba24`）で SQL 27件、分離22件、TAP 87件、Lean、Unicode・UCA が通過した（`pg18-iso-exact-parameter-227-{boundaries,graph,tests}.log`）。

228で `gql.pack_null_parameter(regtype, exact_scale)` を追加し、要求の NULL に BOOLEAN、INTEGER、FLOAT、STRING、正確数の宣言型を付けられるようにした（§20.4、§22.1）。通常の SQL NULL は型指定なしのまま。未選択の条件式候補の型・スケール16,383、空の `MATCH` と入れ子での静的な `42000`、動的プロパティとの比較・相関 `EXISTS`、NULL 件数の `22004` と状態説明、フレームの往復と不正形式の拒否を確認した。従来の `gql.query_typed`・格納プロパティマップは型付き NULL フレームを拒否する。`pggql-dev:pg18-iso-null-parameter-228`（PostgreSQL 18.7 Trixie、manifest list `sha256:7714adc0c16c4202d899e44628b1d2230be60aaec8b2e0939caa77b4b0978d34`）で SQL 27件、分離22件、TAP 87件、Lean、Unicode・UCA が通過した（`pg18-iso-null-parameter-228-{boundaries,graph,tests}.log`）。

ノード・辺参照の要求パラメーターに先立ち、SQL の格納 API は [設計どおり](docs/phase_1_storage_en.md#graph-ownership-and-identity)、未確定の ID を同じ割当トランザクションで削除後に再利用できることを確認した（`pg18-iso-229-reference-id-reuse-baseline.log`）。参照転送では、グラフの置換だけでなくこの再挿入も区別し、以前の参照を新しい行に結び直してはならない。§4.4.4 では無効化された参照のコピーと参照先へのアクセスを区別し、後者は `22G11`。SQL の要素スナップショットはそのまま参照として扱えない。

229はこの前提を満たすため、要求で新規作成・置換する開放グラフに `native-typed-v3` を導入した。ノード `0x51`／辺 `0x52` の `_incarnation` UUID は挿入ごとに生成し、同じ ID の再挿入や挿入時の旧 UUID の指定でも変わる。通常の更新・`VACUUM FULL`・論理復元・物理バックアップでは保持する。独立照合ではサブトランザクションのロールバック、無向辺を除外する SQL `walk`、読取り時の RLS と旧3形式も確認した。`gql.execute_ddl` の従来形式と既存の要素結果型は変更していない。`pggql-dev:pg18-iso-element-incarnation-229`（PostgreSQL 18.7 Trixie、manifest list `sha256:0602dac091fe0d44c0eccc6709980cb781e8b7a6b9e60f2c9f697ef548c465f5`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-element-incarnation-229-{oracle,tests}.log`）。この列だけでは参照の転送・比較・アクセスは実装されない。

230で `gql.request` の `native-typed-v3` ノード・辺参照パラメーターを実装した（§4.4.4、§20.4、§22.1）。`gql.pack_node_reference`／`gql.pack_edge_reference` は現行の実効ロールから可視な行を指定し、スナップショットを持たない参照を返す。型付き NULL、コピー、同種の同一性・順序比較、条件式、選択された参照のプロパティ読取りに対応した。現行ロールの表権限・RLS を適用し、RLS で観測できない ID は存在を区別せず `42000` とする。独立照合で同一 ID 再挿入、更新、削除のロールバック、名前変更、グラフ置換、無効参照のコピーと読取り時の `22G11`、空の Flagger 結果、相関 `EXISTS`、旧形式と直接 SQL の互換境界を確認した。`pggql-dev:pg18-iso-reference-parameter-230`（PostgreSQL 18.7 Trixie、manifest list `sha256:bc9c4b4ae72cf5744acfc0ebe1fec74cc5c09090e806fd02c93081dae5cd2e8b`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-reference-parameter-230-{oracle,tests}.log`）。渡された参照と `MATCH` 束縛の比較・合成、および参照を受け取るすべての文脈の照合は未完了。

231で、渡された参照を `native-typed-v3` の固定長 `MATCH` の単一要素と比較・合成できるようにした。条件式、単位表の `MIN`／`MAX`、相関 `EXISTS`、無向辺の両方向、任意照合の型付き NULL を含む。独立照合38件の結果件数と、空入力の静的な異種参照エラー、同一 ID での再挿入、別グラフの同じ ID、RLS、従来の要素スナップショットを確認した。`pggql-dev:pg18-iso-mixed-reference-231`（PostgreSQL 18.7 Trixie、manifest list `sha256:2669c672be04bd48be636a222e193953617ede25c4c6e5bc6ae15bd4f3af75f5`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-mixed-reference-231-{oracle,tests}.log`）。旧形式、任意の `SELECT`、量指定付きの束縛はこの対応の対象外。

同じイメージで、依存 SQL ビューがあるグラフの削除・置換は `2BP01` となり、グラフとビューが残ることを確認した。ビューの削除後にはグラフを削除でき、保持していたグラフ参照は `22G11` になった（`pg18-iso-mixed-reference-231-catalog-dependency.log`）。§12.5 にない SQL 依存関係の制約を含め、残る完了条件を日英の機能文書に整理した。最低適合は未確認。

232で `gql.request` の `native-typed-v3` は、依存関係で `RESTRICT` が失敗した場合にも、SQL オブジェクトを維持したまま GQL カタログから削除・置換できるようになった（§12.4～§12.5）。旧参照は `22G11`、置換後は別スキーマの空グラフになる。依存のない場合の物理削除と直接 `gql.execute_ddl` の `2BP01` は維持した。ルート経路・開放型・グラフキーワードの90組、長名、複数句、権限、途中まで進んだ物理削除の巻き戻し、別セッションからの再作成を独立照合した。イベントトリガー内の無関係な `2BP01` はカタログ削除に読み替えない。`pggql-dev:pg18-iso-catalog-retirement-232`（PostgreSQL 18.7 Trixie、manifest list `sha256:4114a9f008c48432d4dc90436f988c83aef1613057b8ab2c58123d8ce2577a93`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-catalog-retirement-232-{route-matrix,oracle,races,tests}.log`）。旧格納形式の挙動は変更せず、最低適合全体の確認は継続する。

233では、`gql.request` のグラフ削除・置換で格納スキーマの `USAGE` または `_graph`・`nodes`・`edges` の `SELECT` が不足すると、`42000` と状態説明、必要な権限を返す（§4.2.4.2、§4.7.3）。別名を使う格納先、読取り専用との判定順序、後続句の権限不足で先行 DDL が実行されないことを独立照合した。直接 SQL の `42501` は維持。`pggql-dev:pg18-iso-catalog-acl-233`（PostgreSQL 18.7 Trixie、manifest list `sha256:f9e4b27d12a2ad45c82b4a7fe0f5022f41029a1733bb1fa1204f1a482c434190`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-catalog-acl-233-{oracle,tests}.log`）。同じイメージで必須 `EXISTS` の配置51件、束縛名を増やさない `OPTIONAL MATCH` 7件、静的・実行時エラー5件と、集合関数の型・範囲エラーを照合した（`pg18-iso-{exists-placements,scalar-precedence}-233-oracle.log`）。最低適合全体と `IW021` は未完了。

234では、`gql.request` の固定長・グループ化なしの `RETURN`／`RETURN *` で `native-typed-v3` の単一要素の束縛を直接射影するとき、SQL 結果列に参照型を指定できるようにした（§14.11）。従来のスナップショットと混在でき、直接 SQL の照会 API は変更していない。独立照合23件で照合方向、順序、重複、NULL、再利用、同一 ID での再挿入後の `22G11` を確認した。`pggql-dev:pg18-iso-reference-result-234`（PostgreSQL 18.7 Trixie、manifest list `sha256:8545f2d192765106c3e3f97f5e4d5f09c64e3d45aca85a0f28fc298c93ced04a`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-reference-result-234-{oracle,tests}.log`）。233 の追加照合15件では、固定長 `MATCH` の再宣言と候補の評価順、不一致、相関 `EXISTS` を確認した（`pg18-iso-binding-phase-233-oracle.log`）。

235では、同じ SQL 結果型の指定で、固定長 `MATCH` の束縛を選ぶ `CASE`、`COALESCE`、`NULLIF`、単位表の `MIN`／`MAX` からも永続参照を受け取れるようにした（§14.11）。スナップショットとの混在、`DISTINCT`、別名による順序、RLS、空入力の静的な型エラー、選ばれない分岐、`01G11`／`02000`／`00000`、更新と同一 ID の再挿入後の `22G11` を独立照合した。`pggql-dev:pg18-iso-reference-expression-235`（PostgreSQL 18.7 Trixie、manifest list `sha256:6ccbd61cceae5c2247e2bd2f05a1bd6331608f1be76029023e1a8af29223e95d`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-reference-expression-235-{baseline,oracle,status,tests}.log`）。同じ数値を表す `INTEGER`、正確数、`FLOAT` を別々に渡す照合では `MIN`／`SUM` が宣言型に従うことを確認したが、`IW021` の候補選択を検証するものではない（`pg18-iso-type-candidates-235-oracle.log`）。

236では、カタログ変更文を別の文と `NEXT` で連結する要求を、先行文の実行前に `42000` と状態説明で拒否するようにした（§9.2）。`NEXT` なしの連続カタログ句、読取り同士の未対応の `NEXT`、直接 SQL の動作は変更していない。`pggql-dev:pg18-iso-catalog-statement-block-236`（PostgreSQL 18.7 Trixie、manifest list `sha256:93df331eea489fab65838ff9d50cdfe44979ef6fd093783561f6fefef434012e`）で、イベントトリガーによる先行 DDL の未実行確認、読取り専用との判定順序、セッション維持、直接 SQL の診断を独立照合した。SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-catalog-statement-block-236-{baseline,oracle,tests}.log`）。

同じ236で、有向・無向の自己ループ、並行辺、繰り返し束縛、任意照合の NULL 拡張を22例で照合した（§16.3–§16.4、§22.3）。別グラフに同じノード／辺 ID を割り当てた照合では、渡された参照と `MATCH` 束縛を等値・大小比較、条件式、相関 `EXISTS`、`DISTINCT`、末尾ソートで区別できた（§19.3、§22.12）。参照の比較は権限取消し後も成功する一方、プロパティ読取りと未選択分岐内のアンビエント `MATCH` は `42000` と状態説明を返し、直接 SQL は `42501` のままだった（`pg18-iso-{fixed-loop-binding,reference-graph}-236-oracle.log`）。

237では、辺参照の発行とプロパティ読取りに、`MATCH` と同じ両端点の可視性を要求するようにした（§4.2.4.2、§4.4.4）。実効ロールの RLS を適用し、端点または辺の RLS が適用されて可視行がない場合は `42000`、RLS で隠れ得ない削除済み参照の読取りは `22G11` を返す。参照の比較や SQL 表の直接読取りは変更しない。236で発行と読取りの不一致を別々に再現し、237で始点・終点を個別に隠す場合、可視の自己ループ、可視性の回復、削除時の診断を照合した。`pggql-dev:pg18-iso-edge-reference-endpoints-237`（PostgreSQL 18.7 Trixie、manifest list `sha256:3f607535b1e8076ca3c349744e07c94cd4b65d72c454779cd3fcfb97f7617506`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-edge-reference-endpoints-237-{baseline,dereference-baseline,oracle,tests}.log`）。最低適合全体の確認は継続する。

238では、`gql.request` の `RETURN` が、宣言済みの64フィールド上限を超えると `42000` と状態説明を返すようにした（§4.7.3、§4.15.4 `IL015`）。明示列と `RETURN *` の両方を対象とし、空の照合や未評価の `EXISTS` 分岐内でも診断する。直接 SQL の照会 API と任意の `SELECT` の上限診断は `54000` のまま。237の再現に加え、238でちょうど64フィールドの実データ、匿名・重複束縛と外側の束縛を数えない `RETURN *`、65フィールドの診断、失敗後のセッション維持を独立照合した。`pggql-dev:pg18-iso-return-width-238`（PostgreSQL 18.7 Trixie、manifest list `sha256:24380052589cf98e9a6e08bd1bf92540e21651d5afbb362888bda1172337773f`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-return-width-238-{baseline,oracle,tests}.log`）。

239では、結果レコード用の64フィールド上限を `gql.request` の入力・末尾の `ORDER BY` と Flagger で流用しないようにした（§16.17）。65番目の入力キーによる実データの順序、271キーの末尾ソートと `DISTINCT`、入れ子でのキー検査と後続キーの `22G04` を照合した。結果レコード、直接 SQL、任意の `SELECT` の上限は変更していない。結果入力とキーを同じステージに置く `MATCH` では、255個の単純なキーと1投影は実行できるが、256キーと1投影では既存のステージ入力上限により `54000` となるため、最低適合の点検事項として残る。`pggql-dev:pg18-iso-sort-width-239`（PostgreSQL 18.7 Trixie、manifest list `sha256:dddd463f8ec4322403014881951352c13e3335cd18538530a9d3a88699509733`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-sort-width-239-{baseline,oracle,tests}.log`、`pg18-iso-sort-staged-budget-239.log`）。

同じ239で、127文字の Unicode 名をカタログ、束縛、ラベル、プロパティ、パラメーター、結果別名で照合した。正準等価な名前は区別され、不正な名前の45例は `42000` と状態説明を返した。三値論理の全9組では、リテラル・格納プロパティの演算、`CASE`、`WHERE`、インライン条件、プロパティマップ、相関 `EXISTS` の結果を照合した（`pg18-iso-{unicode-entrances,boolean-entrances}-239-oracle.log`）。Unicode プロファイルと最低適合全体の点検は継続する。

240–241では、固定長の `gql.request` のソートキーを経路実行用バッファの256入力上限から切り離し、パーサーの項数上限を `RETURN` と全キーの合計ではなく、キーごとに適用するようにした。601番目の入力キーによる行順、701キーの末尾ソート、複数段と相関 `EXISTS`、後半キーの `22G04`／`22012`、空の照合での `42000` を確認。単一式の項数上限、直接 SQL・`SELECT` の上限は維持した（`pg18-iso-sort-inputs-240-{baseline,oracle,tests}.log`、`pg18-iso-sort-terms-241-{baseline,oracle,tests}.log`）。

242では、最初の `ORDER BY` を単位表上では比較せず、全キーを評価するようにした（§14.9、§16.17）。キーごとの SQL 出力列が不要になり、1,700を超えるキー、相関した入れ子、末尾キーの例外、空になった後の評価抑止、`01G11` と `02000` の区別を確認した。`pggql-dev:pg18-iso-unit-sort-242`（PostgreSQL 18.7 Trixie、manifest list `sha256:ca0e82c8492ae82bfdc57b1af8b6334a2f1773ddc11f1c4361907f32e80f78ad`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-unit-sort-242-{baseline,oracle,tests}.log`）。この版の複数行を扱う `MATCH` では、単純なキー1,664個と1投影で空の照合でも `54011` になった（`pg18-iso-match-sort-target-width-242.log`）。

243では、明示的なグループ化のない固定長の `gql.request` で、複数行の入力 `ORDER BY` をキーの組に分け、後方の組の順位を前方の組の同順位解消に使うようにした（§16.17）。`RETURN` 前と `MATCH` 間で全キーを単一の SQL 出力リストに並べない。242で失敗する実データを使い、1,700を超えるキーの昇順・降順と NULL の位置、複数のページ、相関 `EXISTS`、`OPTIONAL MATCH` の NULL 拡張、末尾キーの `22G04`／`22012`、空入力の静的な `42000` を照合した。直接 SQL と `SELECT` の上限は維持した。`pggql-dev:pg18-iso-sort-batches-243`（PostgreSQL 18.7 Trixie、manifest list `sha256:bd0a3dc4089e3eed542fd602614a93ae862173d7596165ae284597fa9375dc37`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-sort-batches-243-{baseline,oracle,tests}.log`）。最低適合は未完了。

244では、固定長のアンビエント `gql.request` が使う SPI 計画の引数領域を必要に応じて拡張した。243で `54000` になった6,200キー超の入力 `ORDER BY` を、先頭、`RETURN` 前、`MATCH` 間、相関 `EXISTS` で確認した。末尾キーで行順が変わること、空入力・注釈エラー・ページ処理の順序、ICU を既定とする DB での U+0000 を含む `UCS_BASIC` 順序を照合した。直接 SQL と `SELECT` の上限は変更していない。`pggql-dev:pg18-iso-sort-args-244`（PostgreSQL 18.7 Trixie、manifest list `sha256:5efb6cb87ceae9f2af4c8ba69fcf091bf928234c03992bccee929b1d9cf95bf7`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過（`pg18-iso-sort-args-244-{baseline,oracle,batches,icu,tests}.log`）。

§24.5.2 の点検表では、制約付き要素型のキーラベル集合、時間型、外部参照などの選択と、`GC04`＋`GG01` の最低適合に適用する選択を区別した。任意の `ELEMENT_ID`（`ID076`、`G100`）はノード・辺の `text` 結果、文字列パラメーターとの等値、文字列順序、任意照合の NULL、静的フラグを確認した（`pg18-iso-disclosure-244-id076.log`）。最低適合全体、および実際に競合する型候補間の `IW021` は未完了。

245では、固定長のアンビエント `gql.request` で `EXISTS` 内のページ件数の検査を、そのページの実行時に移した（§16.18–§16.19、§20.3、§20.7）。244では未選択の `CASE` 分岐の負の `LIMIT` が `22G02` を返した。245では先頭、`MATCH` 間、`RETURN` 前後のページを確認し、未選択分岐と破棄された外側の行では件数を評価せず、到達した空のページでは `22004`／`22G02`／`22G03` と状態説明を返す。静的な `42000`、先行する除算の `22012`、901キーのソートでの `22G04`、直接 SQL の扱いを維持した。ページ指定は任意機能（`GQ12`／`GQ13`）であり、ここではコアの `CASE`・`EXISTS` との組み合わせを確認した。`pggql-dev:pg18-iso-nested-page-count-245`（PostgreSQL 18.7 Trixie、manifest list `sha256:8e08b0a87c85f572c47a842118c9ba768f5ec3b6da69936e934e514c6fb9754d`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-nested-page-count-{244-baseline,245-oracle,245-tests}.log`）。最低適合は未完了。

246では、開放グラフの作成・置換とグラフの削除のみを含む `gql.request` と `gql.flag` に、他の要求と同じ2 MiBのテキスト上限を適用した。直接 `gql.execute_ddl` と名前付き型・閉鎖型を含む文の64 KiB上限は維持した。245では64 KiB超で `54000` だった。同じルートの表記90通りを、作成・既存グラフの置換・存在しないグラフの `OR REPLACE` で照合し、重複拒否とロールバックも確認した。補助平面127文字の名前を使う129句・69,732バイトの要求は実際に作成と削除を実行し、静的フラグの位置は文字単位だった。2 MiBちょうどと1バイト超、後続エラー時の DDL 未実行、読み取り専用の診断も確認した。`pggql-dev:pg18-iso-catalog-request-bytes-246`（PostgreSQL 18.7 Trixie、manifest list `sha256:be08ae29c9b0a00de1adb8f0ab8ef5e47a7007d64979af37995f675ca0478f2b`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-catalog-request-bytes-{245-baseline,246-oracle,246-boundary,246-tests}.log`）。開放グラフのデータモデルと最低適合全体は未完了。

247では、固定長のアンビエント `gql.request` と Flagger で、`MATCH` の述語とプロパティマップを合わせた256項目の上限を外し、スカラー式の項数を述語の原子とマップの値ごとに数えるようにした。平坦な `AND`／`OR` は元の項順を保って平衡化する。246で拒否された要求に対し、最後の項で結果が変わる6,201個の述語、721項目のノード・辺マップ、三値論理、`OPTIONAL MATCH` と相関 `EXISTS`、末尾の静的 `42000` と評価時の `22012` を確認した。直接 SQL の256項目、`SELECT` と量化パターンの32項目、個々のスカラー式の上限は維持した。`pggql-dev:pg18-iso-wide-predicates-247`（PostgreSQL 18.7 Trixie、manifest list `sha256:4d2c94fabd90f5899d96686819d2ea89142afccc0607b31164e984ce657712cb`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-wide-fixed-request-predicates-{246-baseline,247-oracle,247-tests}.log`）。最低適合全体は未完了。

249では、固定長のアンビエント要求と Flagger で `RETURN` の512スカラー項上限を項目ごとに適用する（§14.11）。247では64列でも合算で `54000` になった。正確数リテラルだけの加減算では不要な NULL 検査用の入れ子 SQL を省き、単位表の `COUNT(*)` は引数の中間列を消費しない。64列で5,504回の加算、`MATCH` と相関 `EXISTS`、64列に含まれる256回の `COUNT(*)`、512項と513項、65列目の `42000` と状態説明、直接 SQL・`SELECT` の従来上限を確認した。NULL・混合数値・例外の11ケースは247と一致した。実データを持つ引数の中間列上限と最低適合全体は未完了。`pggql-dev:pg18-iso-return-term-budget-249`（PostgreSQL 18.7 Trixie、manifest list `sha256:986eb95507aaf3f03f817770863c574929d1f2bf66411e3db316ece20ee88e48`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-return-term-budget-{247-baseline,248-staging,249-oracle,249-arithmetic,249-tests}.log`）。

251では、グループ化のない固定長の `gql.request` で `RETURN` の中間列が256を超える場合、内部引数を条件成立後の行から使用箇所で評価する（§14.11、§20.9）。249で拒否された64列・256種類のプロパティ参照、未選択分岐と入力 `LIMIT 0`、末尾 `LIMIT 0` までに到達した `22012`、900キーの入力ソート、65列目の `42000`、RLS 端点、埋め込み NUL、耐久参照とスナップショットを確認した。OPTIONAL と相関 `EXISTS` の `01G11` は各2件だった。固定長のインライン `IS NULL`／`IS NOT NULL` が開放プロパティで無視される不具合も修正し、句の `WHERE` との一致、ノード・辺、相関、OPTIONAL の NULL 補完と RLS を確認した（§16.7、§19.5）。`pggql-dev:pg18-iso-return-inputs-251`（PostgreSQL 18.7 Trixie、manifest list `sha256:10f928e2018af1705b2c869e810b7e6652af93c10ccd4e9c392080a0662daba2`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-return-inputs-{249-baseline,251-oracle,251-tests}.log`、`pg18-iso-open-null-tests-249-baseline.log`）。最低適合全体は未完了。

252では、`gql.request` と Flagger のラベル式から256項目の個別上限を外し、共有の2 MiBソース上限を適用した（§16.8）。平坦な論理積・論理和を平衡化し、同じ演算子で連なる名前を配列の部分範囲で照合する。251では257項目を拒否した。252では10万個の異なる名前、混合演算6,201項目、2 MiBちょうどと1バイト超、ケースと NFC/NFD の区別、RLS、相関 `EXISTS`、`OPTIONAL MATCH`、ワイルドカードの文字位置を確認した。直接 SQL の16項目、入れ子深さ、格納ラベル数は変更していない。`pggql-dev:pg18-iso-wide-labels-252`（PostgreSQL 18.7 Trixie、manifest list `sha256:e9e90f6f21383909af6ce65ec369a314245fc7fa307f81650ee9a27f400cd1d3`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-wide-labels-{251-baseline,252-oracle,252-tests}.log`）。最低適合全体は未完了。

253では、複数の演算子を含む大きなラベル式を1つの引数にコンパイルし、PostgreSQL の述語列とパラメータ配列の繰返し展開を避ける。252は2 GiBの環境で、ラベル名20,001項目を含む混合式の実行時にバックエンドが signal 9 で終了した。253では2 MiBちょうど・838,851項目の混合式を実行し、末尾の真偽、辺と端点のRLS、相関 `EXISTS`、`OPTIONAL MATCH` のNULL、NFC/NFDの区別、名前のないワイルドカード式、Flagger の文字位置を確認した。単純な配列照合と直接 SQL の16項目上限は維持した。`pggql-dev:pg18-iso-mixed-labels-253`（PostgreSQL 18.7 Trixie、manifest list `sha256:5edf01905fc5a97856bfdef067428c64905f3a8a46ccd3251d644d7a91d0359a`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-mixed-labels-{252-baseline,253-oracle,253-uniform-parity,253-tests}.log`）。

254では長い UTF-8 文の位置を64バイトごとに索引化し、Flagger とパーサーの診断位置で文頭からの再走査を避ける。2 MiBちょうどの文で1,046,506件の `G074` の位置をすべて照合し、索引境界をまたぐ補助平面文字、末尾セミコロン、129件の Unicode カタログ句、上限を1バイト超えた場合の拒否を確認した。同じ Apple Container 条件（1 CPU、2 GiB）で80,000件の検出・集約は3回の中央値が4,594 msから9.4 msになった。`pggql-dev:pg18-iso-flag-offsets-254`（PostgreSQL 18.7 Trixie、manifest list `sha256:fcf0a9c73b05fdfa68a0800f29d2fc86531272689b57e938b03a1ffa61447737`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA と253の混合式照合が通過した（`pg18-iso-flag-offsets-{253-repeated,254-repeated,254-oracle,254-mixed-parity,254-tests}.log`）。最低適合全体は未完了。

255では、`gql.request` の末尾 `ORDER BY`（`GQ14`）が射影式や先行キーを再利用する際に、正確数値リテラルのスケールも比較する。254は `1` と `1.0` を同一視し、乗算結果の小数桁数が16,383から16,384になる場合の `22003` を見落とした（§16.17、§20.21）。255では、射影との重複、先行キーとの重複、相関しない `EXISTS` 内の末尾 `LIMIT 0`、先頭キーで各行の順序が決まる固定 `MATCH` で `22003` と状態説明を確認した。数値の等値比較、未選択分岐、空入力、同じスケールで異なる表記、直接 SQL は変更していない。`pggql-dev:pg18-iso-literal-scale-255`（PostgreSQL 18.7 Trixie、manifest list `sha256:ec9b8b7e964309aafe52e4bbb18d92875d45177d664f22249de0cb97e01b5e0a`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-literal-scale-{254-oracle,255-oracle,255-tests}.log`）。最低適合全体は未完了。

256では、`gql.request` の単独の乗除算でも、演算子を適用する前に `CASE` などの計算を伴う数値一次式を評価する（§20.21）。255では、もう一方が定数 NULL だと定数だけの `CASE` 内の `22012` が消え、行に依存する同等の式ではエラーになっていた。256の独立照合25件では、両位置の NULL、正確数と `FLOAT`、型付き NULL、`22003`、入れ子と `LIMIT 0`、空入力と未選択分岐を確認した。同じ数値式の演算子に対する NULL 処理と直接 SQL の評価は従来どおり。`pggql-dev:pg18-iso-arithmetic-primary-256`（PostgreSQL 18.7 Trixie、manifest list `sha256:b2afebfc45831528c7fe2e48a77df085ae4fd3309a9aec743b298892fd91cb93`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-arithmetic-primary-{255-oracle,256-oracle,256-tests}.log`）。

264では、非選択の固定長 `MATCH` で `gql.request` と Flagger が既存の全体予算128エッジ項を1パスに使える（§16.3、§16.7）。直接 SQL の1パス64項と、量化・経路選択・`SELECT`・書込みの従来上限は維持した。先行端点を使った走査、実体化した候補からの変数復元、幅広い内部カーソルだけの JIT 抑止により、計画中と統計のないグラフの JIT 有効時の両方で再現した OOM を解消した。呼出し元の `jit` は変わらない。129ノードの独立照合で128エッジの両方向、経路上の出現、相関 `EXISTS`、RLS、`OPTIONAL MATCH` のNULL補完、空入力での述語省略と後続の空 `MATCH` より先に返る `22012` を確認した。2 GiB のコンテナで照合のピークは約956 MiB、統計なしの照合は約921 MiBで、ともに OOM kill はなかった。`pggql-dev:pg18-iso-fixed-path-width-264`（PostgreSQL 18.7 Trixie、manifest list `sha256:915c609a96b949cd99a184c82cca93e9d4537e3d805081fc17a5fd8840ba536a`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-fixed-path-width-264-{oracle,chain,no-stats,tests}.log`）。最低適合全体は未完了。

265では、幅広い固定長照合の判定を、1本のパスの長さから `MATCH` 内の合計エッジ項数に拡張した（§16.3）。264では、同一の128エッジ経路を64項ずつ2パターンに分けると10秒でタイムアウトした。265の129ノード照合では、2パターンと2句の両方で1行、末尾ラベルが合わなければ0行、相関 `EXISTS` の真偽、`OPTIONAL MATCH` のNULL補完、後続の空照合に先行する `22012`、129項の拒否を確認した。2 GiB のコンテナで OOM kill はなかった。直接 SQL と量化・経路選択の上限は変えていない。`pggql-dev:pg18-iso-fixed-path-width-265`（PostgreSQL 18.7 Trixie、manifest list `sha256:212a60b15f1c4e19386dac53d84c65fee9f4dbefa8dbbd2feff5fce3a0dfa50b`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-fixed-pattern-width-{264-pattern,265-pattern,265-parity,265-tests}.log`）。

266では、固定長の要求で各パスの開始ノードも計画幅に含め、ノードだけのパターンにも既存の幅広い照合の対策を適用した。265では前後の句を含めて128パターンちょうどのノード照合が、スカラー `WHERE` を含むと2 GiB のコンテナで OOM kill になった。266では同じ照合が `22012` と状態説明を返し、単純な128パターン照合と合わせたピークは約282 MiBだった。統計のないグラフでも、末尾の束縛に依存する条件、空入力、`OPTIONAL MATCH` のNULL補完、相関 `EXISTS`、呼出し元の `jit` 設定維持を確認した。128パターンと128エッジ項を同時に使う照合は約1.49 GiB で通過した。129パターンの拒否と直接 SQL の既存動作は変えていない。`pggql-dev:pg18-iso-fixed-path-width-266`（PostgreSQL 18.7 Trixie、manifest list `sha256:f8e76a0341ef331255084aa281e6871cff4db786d45abe06c9eda8e97f0739c4`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-node-pattern-staging-{265-cgroup,266-oracle,266-semantics,266-no-stats,266-mixed,266-parity,266-tests}.log`）。最低適合全体は未完了。

267では、固定長の `gql.request` の入れ子 `EXISTS` が外側の変数を参照しながら、各スコープの束縛枠を独立に使う（§19.4）。266は5つのスコープで合計552枠まで通過し、553枠で `54000` になった。267は552・553・640枠で相関の真偽を確認し、絶対位置640のグループキー、空入力と未束縛名の静的 `42000`、直接 SQL の従来上限も確認した。2 GiB のコンテナで独立照合のピークは約255 MiB、OOM kill はなかった。`pggql-dev:pg18-iso-fixed-path-width-267`（PostgreSQL 18.7 Trixie、manifest list `sha256:30c017619c614ccb8dd06e9aaf3951d2d654b606317e04b2bff18fee5a821dab`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-exists-binding-slots-267-{oracle,scope,tests}.log`）。

同じ267で、開放グラフの作成・既存置換・新規置換を各90形式再検証した。さらに `DROP GRAPH`／`DROP PROPERTY GRAPH` と5種のルート接頭辞を、物理削除と SQL ビュー依存による論理削除の計20通りで照合した。ロールバック時の同一性とノード・辺参照の復活、再作成後の両参照の `22G11`、二度目の削除の `42000`、Flagger の `GC04` を確認した。削除と再作成を別々にコミットしても旧参照は無効で、依存ビューは引き続き旧格納領域を読めた（`pg18-iso-catalog-request-bytes-267-matrix.log`、`pg18-iso-catalog-drop-retirement-267-oracle.log`）。`GC04` + `GG01` のカタログ点検は完了したが、開放グラフのデータモデルと最低適合全体は未完了。

269では、同じラベル式を重複して囲む括弧（§16.8）を `gql.request` と `gql.flag` が反復処理する。267では32組まで通過し、33組で `54000` になった。269では2 MiBちょうどの文に含まれる1,048,551組を処理し、1バイト超過は両 API で拒否した。ノード照合と `EXISTS` 内の辺照合、演算の優先順位、Unicode コメント・区切り付き名を含む `G074` の位置、不正な式の `42000` を確認した。異なる式を囲む入れ子と直接 SQL の32段上限は維持した。独立照合のピークは2 GiB のコンテナで約173 MiB、OOM kill はなかった。`pggql-dev:pg18-iso-fixed-path-width-269`（PostgreSQL 18.7 Trixie、manifest list `sha256:1f6ec8a318d4adaff23bc30c5b987691306e1c788d751fd70f93c9ea810262ec`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-label-parentheses-267-baseline.log`、`pg18-iso-label-parentheses-269-{oracle,tests}.log`）。最低適合全体は未完了。

270では、括弧と否定で意味が変わるラベル式（§16.8）にも、`gql.request` と `gql.flag` でソース全体の2 MiB以外の深さ上限を設けない。269では各段に論理和を含む式が32段まで通り、33段で `54000` になった。270では解析と計画時の式の走査を反復化し、2 MiBちょうどで論理和と否定を含む419,421組および冗長な括弧1,048,558組を確認した。両 API で1バイト超過を拒否した。辺の `EXISTS`、NULL のままのラベル述語、合流するサブパスのラベル参照、射影とグループキーの等価性、Unicode の `G074` 位置、不正構文の `42000`、直接 SQL の16項目・32段上限も照合した。2 GiB のコンテナで最大深さの照合は約256 MiB、平坦な混合式838,851葉を含む RLS 照合は約305 MiBで、ともに OOM kill はなかった。`pggql-dev:pg18-iso-fixed-path-width-270`（PostgreSQL 18.7 Trixie、manifest list `sha256:117ac3cdc6246a4113f9e2e7357fb79611063e39558ca0e6736f2b192488a2fd`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-label-depth-269-baseline.log`、`pg18-iso-label-depth-270-{oracle,parity,flat-parity,tests}.log`）。最低適合全体は未完了。

272では、`gql.request` と `gql.flag` が同じ値式または探索条件だけを繰り返し囲む括弧を反復処理する（§20.2、§20.20）。270は値式を囲む括弧32組まで通り、33組で `54000` になった。272は2 MiBちょうどの `RETURN` で1,048,567組、`WHERE` で1,048,550組を処理し、両 API は1バイト超過を拒否した。算術の作用範囲と到達する `22012`、`WHERE` の真理値テスト、引用付き変数のプロパティと文字列リテラルの区別、Unicode コメントを含む `G074` の位置、不正構文の `42000` を確認した。異なる値式を囲む入れ子と直接 SQL の32段上限は維持した。2 GiB のコンテナで独立照合のピークは約175 MiB、OOM kill はなかった。`pggql-dev:pg18-iso-fixed-path-width-272`（PostgreSQL 18.7 Trixie、manifest list `sha256:d73a899e9f93eba7548a4ed067b81b595d5df4ac1821ab9e1d69fb75a8025789`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-value-parentheses-270-baseline.log`、`pg18-iso-value-parentheses-272-{oracle,tests}.log`）。最低適合全体は未完了。

274では、固定長の要求で同じ要素の真偽値プロパティを連ねた `AND`／`OR` を、項ごとの SQL 副問い合わせではなくマップの一括評価にした（§16.13、§20.20）。272では32,001項目でも JIT の有無にかかわらず2 GiB のコンテナで OOM kill が起きた。副問い合わせだけを省いた273も、JIT 無効・3 GiB で2 MiBちょうどの `OR` に失敗した。274は JIT の設定を変えず、2 MiBちょうどの262,138項目の `AND` と299,587項目の `OR` を解析・実行し、1バイト超過を両 API で拒否した。65,536個の異なるプロパティ、三値論理、相関 `EXISTS`、インライン条件、`OPTIONAL MATCH`、RLS、到達した `22G03` と静的 `42000` の状態説明、直接 SQL の従来上限を確認した。2 GiB のコンテナでピークは約601 MiB、OOM kill はなかった。`pggql-dev:pg18-iso-fixed-path-width-274`（PostgreSQL 18.7 Trixie、manifest list `sha256:5d4671109e36a769e16ac843ed0df2bdd51a5cbf3f225908915a3b5df2aabd22`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-flat-match-predicates-{272-baseline,272-nojit,273-boundary-nojit,274-boundary-rls,274-tests}.log`）。異なる束縛や複合式を混ぜた任意の探索条件のスケールと、最低適合全体は未検証。

275では、固定長要求でフレーム形式の真偽値プロパティを使う探索条件を、異なる束縛や `AND`／`OR`／`NOT`、真理値判定を含めて短絡評価する（§16.13、§20.20）。274では異なる束縛を交互に参照する2 MiBちょうどの262,135項目と、論理積と論理和を混ぜた246,717項目が、JIT 無効でも2 GiB のコンテナで OOM kill になった。275ではこの両方を Flagger と実行で確認し、末尾で真偽が変わる場合も通過した（ピーク約554 MiB）。三値論理、未評価枝と到達した `22G03`、静的 `42000`、相関、任意照合のNULL補完、RLS、TOAST、Unicode のキー、直接 SQL の従来上限も確認した。単一束縛の最大幅と65,536種類のキーも再検証した（ピーク約601 MiB）。`pggql-dev:pg18-iso-fixed-path-width-275`（PostgreSQL 18.7 Trixie、manifest list `sha256:ebd39b883da1929883d8ba39cb130d733650b13997085488bec8542437739ac8`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-mixed-boolean-width-{274-baseline,274-operators-baseline,275-extended,275-flat-parity,275-tests}.log`）。比較やその他の複合オペランドを大量に混ぜる場合と、最低適合全体は未検証。

276では、同じプログラムにフレーム付きプロパティの `IS [NOT] NULL`、プロパティ同士の比較、およびプロパティと真偽値定数または NULL の比較を加えた（§19.3、§19.5）。275では2 MiB の真偽値比較135,295項目で、JIT 無効でも2 GiB のコンテナで OOM kill が起きた。276では同じ式に加え、プロパティ同士の比較144,627項目、真偽値比較の論理積139,805項目、NULL 判定との混在99,861項目をいずれも2 MiBちょうどで検証した（ピーク約495 MiB、OOM kill なし）。末尾で結果が変わる場合、型付き真偽値パラメーター、正確数と FLOAT、U+0000 を含む文字列の順序、到達した `22G04`、三値論理、相関、任意照合、RLS、直接 SQL の従来上限も確認した。`pggql-dev:pg18-iso-fixed-path-width-276`（PostgreSQL 18.7 Trixie、manifest list `sha256:8b6337946e07f91b5e9a65322900d9767018d452b7bbd9abe50cf443eb852f10`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-null-comparison-width-275-baseline.log`、`pg18-iso-comparison-width-276-{verified,flat-parity,tests}.log`）。他の定数型、複合オペランドを含む一般の幅広い条件、最低適合全体は未検証。

281では、固定長要求でフレーム付きプロパティと左右どちらかのスカラー定数を比較するとき、型を保持する引数表を使い、長いバインド値は SPI 引数でも共有する（§19.3）。276では数値比較149,791項目が JIT 無効でも2 GiB で OOM kill になった。278では数値比較は通過したが、131,072文字の同じパラメーターを使う文字列比較135,295項目で OOM kill になった。279は文字列の複製を解消したが、評価のたびに UTF-8 を再検査するため85秒でタイムアウトした。281は到達したフレームをプログラムの評価ごとに一度だけ復号し、両方の要求を2 MiBちょうどで Flagger と実行に通した。末尾の真偽を変えた照合も含めて各約0.65秒・0.74秒、ピーク約755 MiB、OOM kill なし。正確数と FLOAT、符号付きゼロ、U+0000、型付き NULL、相関、任意照合、RLS、到達した `22G04`、直接 SQL の従来上限も確認した。`pggql-dev:pg18-iso-fixed-path-width-281`（PostgreSQL 18.7 Trixie、manifest list `sha256:f85985a4aef5f8dedc40434a7f7ca66730bbf37d432074f0845d528738b8df44`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-scalar-constant-width-{276-baseline,278-verified,279-verified,281-verified,281-parity,281-tests}.log`）。

284～285では、固定長要求の比較と NULL 判定に含まれるフレーム付き算術式を同じプログラムで評価する（§19.3、§19.5、§20.21）。281の `n.bad + 1` を含む116,505項目と、284の括弧なしの乗算を含む91,178項目はどちらも2 MiBちょうどで Flagger を通過したが、実行は JIT 無効でも2 GiB で OOM kill になった。285は両方を実行し、末尾を変えた真偽を確認した（各約0.81秒、ピーク約838 MiB、OOM kill なし）。加減算で右辺の NULL が左の除算を省略する場合と、乗除算が共有する一次式に NULL がある場合、括弧で独立した一次式が `22012` を返す場合を区別した。正確数と FLOAT、到達した `22G03`・`22G04`、空入力の静的 `42000`、相関、任意照合、RLS、直接 SQL の従来上限も確認した。`pggql-dev:pg18-iso-fixed-path-width-285`（PostgreSQL 18.7 Trixie、manifest list `sha256:98a1797322ff018b986844493919c0c2e6b082c3c57177b35ec5314c310b9189`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-compound-predicate-width-{281-baseline,283-null-scope,285-verified,285-parity,285-tests}.log`、`pg18-iso-shared-arithmetic-scope-{284-baseline,285-verified}.log`）。他の複合式と最低適合全体は未完了。

286～287では、固定長要求の比較と NULL 判定に含まれる `CHAR_LENGTH`／`CHARACTER_LENGTH` を一括評価する。285では2 MiBちょうどの76,257項目が JIT 無効でも2 GiB で OOM kill になり、286でも131,072文字の格納値で64,525項目を評価すると30秒でタイムアウトした。287は束縛とプロパティ名ごとに到達した文字数を同じ評価内で共有し、両方を Flagger と実行に通した。末尾の真偽を変えた照合も含め約0.43秒・0.35秒、ピーク約462 MiB、OOM kill なし。補助文字・U+0000・結合文字、NULL、正確数と FLOAT、到達した `22G03`、静的 `42000`、相関、任意照合、直接 SQL を確認した。`pggql-dev:pg18-iso-fixed-path-width-287`（PostgreSQL 18.7 Trixie、manifest list `sha256:c722582cae32751b7568c3800b9065d2a6d5eee0e0f1ba90e3c5434a366aa4c3`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-character-length-predicate-{285-baseline,286-long-property,287-verified,287-parity,287-tests}.log`）。他の複合式と最低適合全体は未完了。

288では、固定長要求の一括評価で、到達したプロパティのデータ部分を候補行のマップから直接参照し、復号結果を束縛とキーの組ごとに共有する。287では2 MiBちょうどの116,505比較で131,072文字の格納値を反復参照すると30秒でタイムアウトした。288では同じ要求と、末尾1文字だけ異なる同じ長さの格納値を別キーで比較する87,379項目をいずれも Flagger と実行に通した。末尾の真偽を変えた照合も含め約1.39秒・1.59秒。65,536種類のキー、最大文字数取得、算術の NULL とエラー、RLS、直接 SQL も再確認した。2 GiB のコンテナでその最大ピークは約839 MiB、OOM kill はなかった。`pggql-dev:pg18-iso-fixed-path-width-288`（PostgreSQL 18.7 Trixie、manifest list `sha256:0c5f2986cad5d8d1f53ac988584d6b0e38e1ef1784fa64fec5cc5108ad342241`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-stored-scalar-{287-baseline,288-wide-parity,288-distinct,288-arithmetic,288-tests}.log`）。

289～292では、固定長要求の比較と NULL 判定の文字列連結（§20.23）を一括評価する。288では2 MiBちょうどの83,884項目が JIT 無効でも2 GiB で OOM kill になり、289でも最大長の格納値で OOM kill が起きた。290は正規化の作業領域を演算ごとに解放し、候補行内の反復連結の結果を再利用する。短い値と最大長の格納値で各83,884項目、両辺の結果が最大長になる連結を含む49,931項目をいずれも2 MiBちょうどで検証した（約0.60秒・0.46秒・2.64秒）。290で OOM kill になった長いバインド値の74,896項目は、291で複合式も SPI 引数を共有し約0.51秒で通過した。NFC の連結境界と U+0000、末尾空白の切り詰め、共有 NULL 判定と括弧付き式の独立評価、到達した `22G03`・`22G04`・`22001`、静的 `42000`、相関、任意照合、直接 SQL を照合した。2 GiB のコンテナで算術などの回帰照合も含め最大ピーク約839 MiB、OOM kill なし。`pggql-dev:pg18-iso-fixed-path-width-292`（PostgreSQL 18.7 Trixie、manifest list `sha256:4458d44d5f9a07ae121da93d82a6d81710ae8dec17b72d720f30c3187fd92c57`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-concat-predicate-{288-baseline,289-max-value,290-verified,290-bound-baseline,291-oracle,291-parity,292-tests}.log`）。他の複合式と最低適合全体は未完了。

293～294では、固定長要求で `NORMALIZE` と `IS [NOT] [form] NORMALIZED`（§19.7、§20.24）を一括評価する。292では短い値の正規化比較と否定正規化述語の各63,548項目が、2 MiBちょうどで Flagger を通過しても JIT 無効・2 GiB で OOM kill になった。293では正規化と連結の作業領域を共有し、候補行内の反復演算の結果を再利用する。短い値の比較63,548項目、最大長の格納値の比較61,679項目、肯定・否定述語69,903・61,679項目、正規化後の文字数比較42,798項目をいずれも2 MiBちょうどで受理し、末尾の条件に応じた真・偽を全件確認した（5件の合計約1.35秒、ピーク約476 MiB、OOM kill なし）。全4正規形・既定の NFC、U+0000、UNKNOWN、到達時の `22001`・`22G03`・`22G04`、静的 `42000`、相関、任意照合、直接 SQL も照合した。294で永続回帰を含む SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（manifest list `sha256:d472cb421827d4ad9cd826b20bac75dc543bbcf866116c2e8698223808e60db1`、`pg18-iso-normalize-predicate-{292-baseline,293-oracle,293-parity,294-tests}.log`、`pg18-iso-normalized-predicate-292-baseline.log`）。

295では、同じプログラムで `UPPER`／`LOWER` と既定の `TRIM`（§20.24）も評価する。294では2 MiBちょうどの `TRIM` 比較87,379項目が Flagger を通過したが、JIT 無効・2 GiB で OOM kill になった。295ではこれに加え、短い値と最大長の格納値の大小文字変換、最大長の `TRIM`、`CHAR_LENGTH(UPPER(TRIM(...)))` を含む計6パターン（44,619～87,379項目）を2 MiBちょうどで検証した（計約3.48秒、正規化の再検証も含めピーク約585 MiB、OOM kill なし）。全 Unicode 大小文字変換、NFC、U+0000、U+0020 だけの除去、末尾空白だけの切り詰め、NULL、到達時の `22001`・`22G03`・`22G04`、静的 `42000`、相関、任意照合、直接 SQL も確認した。295で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（manifest list `sha256:5ea15241e5af558149d93990cbec676f50f32ce0d134bdd38429617df812cedd`、`pg18-iso-trim-predicate-294-baseline.log`、`pg18-iso-case-trim-predicate-295-{oracle,tests}.log`）。

296では、固定長要求の `LEFT`／`RIGHT`（§20.24）も一括評価する。295で JIT 無効・2 GiB のコンテナで OOM kill になった `LEFT` の80,657項目に加え、最大長の格納値、プロパティからの FLOAT 長、131,072桁のバインド長、入れ子の切り出しを含む計5パターン（34,379～80,657項目）を2 MiBちょうどで検証した。全件が Flagger を通過し、末尾に応じた真・偽を返した（計約2.73秒、正規化・大小文字変換・`TRIM` の再照合を含めピーク約684 MiB、OOM kill なし）。U+0000・補助文字、正確数と整数直前の FLOAT、負の長さの `22011`、NULL 伝播前に行う長さの型検査、`22G03`・`22G04`・`42000`、相関、任意照合、直接 SQL の差も確認した。`pggql-dev:pg18-iso-fixed-path-width-296`（PostgreSQL 18.7 Trixie、manifest list `sha256:be7d1f10f239584267dfc78c12306ce43e7e4d8ce601842231f81b5583e50837`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-slice-predicate-{295-baseline,296-verified,296-parity,296-tests}.log`）。一般の複合式と最低適合全体は未完了。

297～299では、固定長要求の `COALESCE`、探索／単純 `CASE`、`NULLIF`（§20.7）も一括評価する。296ではそれぞれ67,648・42,798・38,835・63,548項目を含む2 MiBちょうどの条件が Flagger を通過したが、JIT 無効・2 GiB で OOM kill になった。298では最大長の格納文字列とバインド文字列を使う例も含め8パターン（34,379～67,648項目）を受理し、末尾に応じた真・偽を返した（計約4.10秒、ピーク約458 MiB、OOM kill なし）。最初の非 NULL 値と真になる最初の `WHEN`、単純 `CASE` の被比較値の単一評価と複数選択肢、`NULLIF` の等価比較、U+0000、UNKNOWN、到達時の `22012`・`22G03`・`22G04`、静的 `42000`、相関、任意照合、直接 SQL を照合した。永続回帰を修正した299で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（manifest list `sha256:f602137df8de607029980a420a687ff183312dbc00beb61b6a451910b7cdc70f`、`pg18-iso-coalesce-predicate-296-baseline.log`、`pg18-iso-conditional-predicate-{296-case,296-simple-case,296-nullif,298-final-oracle,298-parity,299-tests}.log`）。

300～302では、固定長要求の句 `WHERE` で `COALESCE` の引数と `CASE` の `WHEN` 分岐を一括評価する。299では単一の `COALESCE` の129引数、探索 `CASE` の86 `WHEN`、単純 `CASE` の51 `WHEN` を `gql.flag` と `gql.request` が式項数制限の `54000` で拒否していた。302では平坦な引数・分岐を C スタックに積まずに計画し、対応する大きな条件式は述語の原子1個でも SQL に展開しない。2 MiBちょうどで、欠落引数209,709個、探索分岐116,505個、単純分岐104,853個、定数 NULL 引数最大419,419個を含む4形式を Flagger が受理し、実行では末尾に応じて真・偽を返した。1バイト超過は両 API で拒否した（実行と Flagger を含め計約2.19秒、2 GiB でピーク約474 MiB、OOM kill なし）。早期・末尾の選択、全 NULL、到達時の `22012`・`22G03`・`22G04`、空入力でも静的 `42000`、相関、任意照合、入れ子深さ、直接 SQL の従来上限も確認した。`pggql-dev:pg18-iso-fixed-path-width-302`（PostgreSQL 18.7 Trixie、manifest list `sha256:7483b525a748aaa7f3bc279c7a33c04f592e30cc373e51d46662e96fcc748d95`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-conditional-arguments-{299-baseline,300-staged,302-oracle,302-tests}.log`）。

303～305では、単純 `CASE` の一つの `WHEN` にカンマで並べる候補も、記述順と短絡を保ったまま平衡化する。301で両 API が `54000` を返した64個以上の候補に加え、2 MiBちょうどの4形式（349,511～524,268候補）の真・偽と1バイト超過を照合した。1桁数値を1,048,534個並べた例は303の2 GiBで OOM kill になったが、304では数値リテラルの構築領域を再利用し、`WHEN` 内で被比較値ノードを共有することで真・偽とも通過した。305のこれらと302の再照合でピーク約1.25 GiB、OOM kill なし。後続の比較エラーを短絡する場合と到達する場合、UNKNOWN、`IS NULL`、正規化判定、空入力でも静的 `42000`、相関、任意照合、直接 SQL も確認した（`pg18-iso-simple-case-alternatives-{301-baseline,303-oracle}.log`、`pg18-iso-simple-case-numeric-alternatives-{303,304}-oracle.log`、`pg18-iso-flat-conditional-305-parity.log`）。

305では同じ幅の扱いを固定長のノード・辺のインライン `WHERE` とプロパティマップにも適用した。304では両 API が `54000` で拒否した2 MiBちょうどの4形式を、305では末尾を変えた真・偽を含め受理し、1バイト超過は両 API が拒否した（約3.01秒、ピーク約894 MiB、OOM kill なし）。任意照合の NULL 補完、入れ子の `EXISTS`、直接 SQL の従来上限も確認した。`pggql-dev:pg18-iso-fixed-path-width-305`（PostgreSQL 18.7 Trixie、manifest list `sha256:0d4037a6343ed4c8bf0772b47028a1ee9e4455bafed8c4733500134e9431a8f1`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-inline-conditional-width-{304-baseline,305-oracle,305-tests}.log`）。

306～309では、固定長アンビエント `RETURN` の対応するスカラー射影にも同じ幅の扱いを適用した（§20.7、§14.11）。305では `COALESCE`・探索 `CASE`・単純 `CASE` の分岐列と選択肢列が512項で両 API とも `54000` になった。309では5形式で2 MiBちょうど、95,322～1,048,549個の繰り返し、真・偽・UNKNOWN と1バイト超過を照合した。正確数の共通スケール、binary64 の符号付きゼロ、U+0000、任意照合の NULL 補完、相関 `EXISTS` 内での射影、`DISTINCT`／`ORDER BY`、別列の単位表集約、空入力でも静的 `42000`、到達時の `22012`・`22G04`、直接 SQL の従来上限も確認した。2 GiB でピーク約1.19 GiB、OOM kill なし（`pg18-iso-return-conditional-width-{305-baseline,308-parity,309-oracle}.log`）。`pggql-dev:pg18-iso-fixed-path-width-309`（PostgreSQL 18.7 Trixie、manifest list `sha256:2fccb960a2ee0a9f0b9637eb671b8c523e9c8a37d1b8275c2a5738c69340d42c`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-return-conditional-width-309-tests.log`）。

310～311では、固定長アンビエント `RETURN` の `COALESCE` の型なし `NULL` 引数や、隣接する同一で値の変わらない引数・`WHEN` 分岐・単純 `WHEN` 内の候補を計画時に削減する。309で512引数と2 MiBを `54000` で拒否した `EXISTS` や束縛要素を選ぶ例を含め、311では9形式で2 MiBちょうどを受理し、両 API は1バイト超過を拒否した。任意照合の NULL 補完、相関、到達時の `22012`・`22G04`、空入力でも静的 `42000`、正確数の共通スケール、永続参照の同一性、直接 SQL の従来上限も確認した。2 GiB でピーク約830 MiB、OOM kill なし（`pg18-iso-return-conditional-mixed-311-oracle.log`）。従来の2 MiB述語・射影との照合と、SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA は `pggql-dev:pg18-iso-fixed-path-width-311`（PostgreSQL 18.7 Trixie、manifest list `sha256:a4b9670ac03c5c338debba1d622a7ab8790bbb40ea8238d1c4ebbc46215fe4ee`）で通過した（`pg18-iso-return-conditional-mixed-311-{parity,tests}.log`）。

312では単純 `CASE` の末尾に異種型の比較候補を置き、短絡時には要素を返し、到達時には `22G04` になる回帰を追加した。同じ全体試験が通過した（`pg18-iso-return-conditional-mixed-312-tests.log`）。

313～315では、311で512個と2 MiBちょうどを `54000` で拒否した3形式を解消した（`pg18-iso-return-conditional-mixed-311-irreducible.log`）。`COALESCE`／探索・単純 `CASE` は末尾の `EXISTS` より前のスカラー部分を一括評価し、分岐未選択と選択された NULL を区別するため、手続きは到達時だけ実行する。要素結果の `CASE` は被比較値と条件を評価して分岐番号を求め、選ばれたスナップショットや永続参照を SQL で返す。同一で値の変わらない要素結果は同じ番号を使うが、条件の評価順は変えない。

315は7形式で32個、512個、2 MiBちょうどを受理し、1バイト超過は両 API が拒否した。単純 `WHEN` の削減できない比較候補1,048,549個、ノード・辺のスナップショット、永続参照、`DISTINCT`／`ORDER BY`、相関・任意照合、到達時の `22012`・`22G04`、空入力でも静的 `42000`、直接 SQL の従来上限を確認した。2 GiB でピーク約1.19 GiB、OOM kill なし（`pg18-iso-return-conditional-mixed-315-oracle.log`）。従来の2 MiB述語・射影との照合と、SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA は `pggql-dev:pg18-iso-fixed-path-width-315`（PostgreSQL 18.7 Trixie、manifest list `sha256:e34fda5342655e51acce618f1b5dced4ff2cd8a49540164c7f53db7bd899f031`）で通過した（同 `315-parity`、`315-tests`）。

316～318では、315で512項を `54000` で拒否した4形式（`COALESCE` の先頭、探索 `CASE` の条件・結果にある `EXISTS`、および `NOT` 内の末尾 `EXISTS`）を解消した。連続したスカラー部分を一括評価し、SQL が必要な式は到達時だけ実行する。318では相関と選択された NULL の例を含む6形式で32個、512個、2 MiBちょうどを受理し、1バイト超過は両 API が拒否した。真偽の短絡、任意照合の NULL 補完、`DISTINCT`／`ORDER BY`、空入力での静的 `42000`、到達時の `22012`、正確数の共通スケールと `FLOAT` への丸め、U+0000、直接 SQL の従来上限も確認した。2 GiB でピーク約559 MiB、OOM kill なし（`pg18-iso-return-mixed-318-oracle.log`）。既存の2 MiBの照合と、SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA は `pggql-dev:pg18-iso-fixed-path-width-318`（PostgreSQL 18.7 Trixie、manifest list `sha256:9c3e561ef0c6a7c792a8ebeab16a768f7e617429c7933ecabb2173875c568a70`）で通過した（同 `318-parity`、`318-tests`）。

318でも、単純 `CASE` の `WHEN` 比較候補・`THEN` 結果、要素を返す探索 `CASE` の条件に `EXISTS` を置く場合、混在式を包む比較、SQL が必要な `WHEN` を連ねる場合の5形式は、32個を受理するが512個で `54000` になる。Flagger は拡張を報告しない（同 `318-oracle`）。入れ子集合関数 `MIN(1)` は別途 `PGGQL_VERTICAL_AGGREGATE_SUBEXPRESSION` の対象。最低適合全体は未完了。

319では、このうち単純 `CASE` の `WHEN`・`THEN`、要素結果の探索 `CASE`、混在式を包む比較の4形式を解消した。単純 `CASE` は被比較値を一度だけ評価し、一括評価と SQL で共有する。要素結果は引き続き分岐番号から選び、ノードのスナップショットと永続参照を保持する。参照の `DISTINCT`／`ORDER BY` を含む5例で32個、512個、2 MiBちょうどを受理し、1バイト超過は両 API が拒否した。短絡・相関、到達時の `22012`、空入力でも静的 `42000`、正確数と `FLOAT` および U+0000 の比較も確認した。未選択分岐の `01G11` は発生せず、被比較値の `01G11` は1回だけ発生した。2 GiBでピーク約1.15 GiB、OOM kill なし（`pg18-iso-return-mixed-319-{oracle,warnings}.log`）。既存の境界照合、SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA は `pggql-dev:pg18-iso-fixed-path-width-319`（PostgreSQL 18.7 Trixie、manifest list `sha256:1516484bc45a021877ef099a29b3ad184adef3784d0c19369856666c74305fea`）で通過した（同 `319-parity`、`319-tests`）。

SQL が必要な `WHEN EXISTS` を連ねる残例は、同じ条件でも異なる条件でも、319で170分岐を受理し171分岐で `54000` になる。56,678分岐で2 MiBちょうどの例も `gql.flag` は拡張として報告せず、`gql.request` は実行上限で拒否した（`pg18-iso-return-mixed-319-procedure-width.log`）。個々の手続きの評価を省略すると診断や行可視性に影響し得るため、同一テキストを理由には削減しない。

320～323では、値の変わらない同一の結果を返す隣接 `WHEN EXISTS` に対し、同じ固定長パターンの計画を共有する。同じ束縛・方向・単一ラベル位置を使うノードと辺が対象。相関と任意照合の NULL 補完を維持する。計画は共有しても、一致するまで条件を順に実行し、重複したラベルの判定結果も再利用しない。322の辺ラベル等値条件は PostgreSQL が可視行を一度だけ読む計画に変更し、揮発性 RLS の試験で1回しか方針を評価しなかった。323では各分岐の可視性を独立して評価させ、ノード・辺とも513回目で一致して停止し、端点が不可視な辺は一致しないことを確認した（`pg18-iso-return-mixed-322-edge-rls.log`、`pg18-iso-return-mixed-323-oracle.log`）。

323の2 MiBちょうどの検証では、同一ノードラベル56,678分岐、異なるノードラベル50,195分岐、相関ノード、辺ラベル、向きとラベル位置の切替え、2辺の経路での UTF-8 ラベル、任意照合の端点を受理した。1バイト超過は両 API が拒否する。選択された NULL、到達時の `22012`、空入力でも静的 `42000`、要素結果、入れ子評価、直接 SQL の従来上限も確認した。2 GiBでピーク約378 MiB、OOM kill なし（同 `323-oracle`）。既存の境界照合、SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA は `pggql-dev:pg18-iso-fixed-path-width-323`（PostgreSQL 18.7 Trixie、manifest list `sha256:d198298b3ee574cda430926f3af68695bf5b17cbe184dd2266fc4b76b49a8805`）で通過した（同 `323-parity`、`323-tests`）。個別計画を要する明示的な入れ子 `RETURN`、`THEN` の結果が交互に異なる例は引き続き `54000` になる。Flagger は拡張を報告しない。最低適合全体は未完了。

324～325では、隣接条件の `THEN` が異なる場合も、同じグラフパターンの計画から最初の一致番号を求め、選ばれたスカラー式または要素だけを評価する。通常の SQL が必要な `NULLIF` 内では従来の同一結果の一括処理を維持した。325は2 MiBちょうどで8形式（最大29,535組と最後の一致）を受理し、両 API は1バイト超過を拒否した。到達時の `22012`・`01G11`、空入力での静的 `42000`、選択された UNKNOWN、正確数のスケール、`FLOAT` の負ゼロ、U+0000、永続参照の `DISTINCT`／`ORDER BY` を確認した。2 GiBで境界照合のピーク446,484,480バイト、既存照合のピーク1,344,544,768バイト、OOM kill なし。SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA は `pggql-dev:pg18-iso-fixed-path-width-325`（PostgreSQL 18.7 Trixie、manifest list `sha256:390542d6f8082f49d9940ac77d921d73f794aeecad916444563536a71f96a1b6`）で通過した（`pg18-iso-return-mixed-325-{oracle,parity,warnings,tests}.log`）。325時点では明示的な入れ子 `RETURN` と経路方向の交互切替えは32回を受理するが171回で `54000` になり、Flagger は拡張を報告しない。最低適合全体は未完了。

326～329では、同一の単位表 `EXISTS { RETURN ... }` を連ねる探索 `CASE` にも計画共有を適用した。同一の本体は一度だけ注釈・計画するが、到達した手続きは外側の行と出現箇所ごとに実行する。329は2 MiBちょうどで3形式を受理し（最大43,689分岐）、両 API は1バイト超過を拒否した。外側からの参照と任意照合の NULL、選択された UNKNOWN、到達時の `22012`、空入力の静的 `42000` を確認した。単位表の `SUM` ではスキップ時0回、最初の一致で1回、5回すべて不一致なら5回の `01G11` を確認した。従来の8種の結果選択、相関、端点可視性、ノード・辺それぞれ513回の RLS 試験も通過し、2 GiBでピーク447,340,544バイト、OOM kill なしだった。

SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA は `pggql-dev:pg18-iso-fixed-path-width-329`（PostgreSQL 18.7 Trixie、manifest list `sha256:25189730cc23e6f6fb548725ed4d85203269e1e2c8ad6ca774d6e6b3b467b301`）で通過した（`pg18-iso-return-mixed-329-{oracle,warnings,ddl,tests}.log`）。向きが交互に変わる経路、または異なる単位表 `RETURN` 本体を交互に使う探索 `CASE` は、329でも32組を受理するが171組で `54000` になり、Flagger は拡張を報告しない。次の幅対応では異なる計画を最初の出現順に個別に注釈し、評価順・診断・権限を保ったまま実行時に呼び分ける必要がある。ISO 最低適合全体は未完了。

330～331では、隣接する探索 `WHEN EXISTS` が複数の計画を共有し、元の条件順に実行時に呼び分ける。固定長パターンの方向・束縛や単位表 `RETURN` 本体が混在しても、各計画を最初の出現順に個別に注釈する。331ではラベルがない固定長の略記も対象とし、相関しない可視性判定が分岐間で再利用されないようにした。1つの実行単位は16計画までで、新たな計画を追加する前に分割する。実行上限は異なる計画を個別に数える。

331は2 MiBちょうどで5形式（最大34,377組）を受理し、両 API は1バイト超過を拒否した。329で拒否した辺の向き・異なる単位表の交互切替えと、330で拒否したラベルなしの略記を解消した。最初の一致、選択された NULL、空入力の静的 `42000`、到達時の `22012`、到達回数に応じた `01G11`（0・1・5回）、有向辺とラベルなしの揮発性 RLS、不可視端点、直接 SQL の対照を確認した。2 GiBでピーク451,145,728バイト、OOM kill なし。SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA は `pggql-dev:pg18-iso-fixed-path-width-331`（PostgreSQL 18.7 Trixie、manifest list `sha256:4fd5d4a5675b6a34d9f50aa53fb95e21ea05fa8f76816ede4b61fe69ffd65d16`）で通過した（`pg18-iso-return-mixed-331-{oracle,tests}.log`）。より一般のパターン・手続きは個別計画の上限が残る。ISO 最低適合全体は未完了。

332～333では、固定長 `EXISTS` の共有計画が複数のラベル位置とノードのラベル連言を受け取れるようにした。対応する位置の個数が同じパターンを共有し、長さで区切った UTF-8 名を分岐ごとに渡す。331で512分岐を拒否した複数ラベル位置と連言を解消し、333ではラベル引数数が異なる計画の混在を含む3形式（最大30,838反復）を2 MiBちょうどで受理した。既存の方向・単位表・結果選択と両 API の1バイト超過拒否、警告0・1・5回、揮発性辺 RLS 513回と不可視端点を確認した。2 GiBで境界照合のピーク457,568,256バイト、OOM kill なし。SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA は `pggql-dev:pg18-iso-fixed-path-width-333`（PostgreSQL 18.7 Trixie、manifest list `sha256:cad5ed19234f6f786a55e868d4455801166286ed3dd4f6931857bc76cc1b5fbd`）で通過した（`pg18-iso-return-mixed-333-{oracle,multi-label-rls,tests}.log`）。ISO 最低適合全体は未完了。

334では、固定長 `EXISTS` の対応するラベル位置に論理式がある場合も計画を共有する。演算子・名前の異なる式を分岐ごとにコンパイルして渡し、単純ラベルの照合は変えない。333で32反復を受理し512反復を `54000` で拒否した、拡張報告のない2形式を2 MiBちょうどで受理した（最大14,363反復）。UTF-8 の正規化形の区別、任意照合の NULL、最初の一致、複数ラベル位置と警告0・1・5回、揮発性 RLS の513回と不可視端点を確認。両 API は1バイト超過を拒否した。2 GiBでピーク445,325,312バイト、OOM kill なし。SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA は `pggql-dev:pg18-iso-fixed-path-width-334`（PostgreSQL 18.7 Trixie、manifest list `sha256:9c55453aa073d4ee240ab853b003cb80e42032d98529a3e671f2ac8ef6021f30`）で通過した（`pg18-iso-return-mixed-333-boolean-label-baseline.log`、`pg18-iso-return-mixed-334-{oracle,tests}.log`）。

335では、単一の固定長パターンを使う同一の明示的な `EXISTS { MATCH ... RETURN ... }` も計画を共有する。計画を共有しても候補表と `RETURN` は到達した出現ごとに実行する。334で512反復を `54000` で拒否した2形式を2 MiBちょうどで受理した（最大15,767反復）。両 API の1バイト超過拒否、相関・任意照合、選択された NULL、空入力の静的 `42000`、到達時の `22012`、明示形の警告0・1・5回と揮発性 RLS の513回を確認した。2 GiBで境界照合のピーク448,909,312バイト、OOM kill なし。SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA は `pggql-dev:pg18-iso-fixed-path-width-335`（PostgreSQL 18.7 Trixie、manifest list `sha256:16895b938369e1d96b6f47199300ec6033826fc5069cd71607bf9c52ca03ba17`）で通過した（`pg18-iso-return-mixed-335-{oracle,tests}.log`）。明示的な `WHERE` 付き本体と、定数だけが異なる単位表 `RETURN` は32分岐を受理するが600分岐を `54000` で拒否し、Flagger は拡張を報告しない（同 `335-residual`）。ISO 最低適合全体は未完了。

336～337では、同一の `WHERE` やインラインフィルター付き本体に計画共有を広げた。ページングなしの単位表で正確数リテラルを1列返す `RETURN` は、値が異なっても診断なしで1行を返すため、同じ計画で存在判定できる。335が拒否した2形式を解消し、プロパティマップを含む3形式（最大47,094分岐）を2 MiBちょうどで実行した。空入力の静的 `42000`、到達時の `22012`、揮発性 RLS、ページングで空になる対照を確認した（`pg18-iso-return-mixed-336-oracle.log`）。SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA は回帰の SQL 構文を修正した `pggql-dev:pg18-iso-fixed-path-width-337`（PostgreSQL 18.7 Trixie、manifest list `sha256:fb7a962bfdac5eb616c8bb155d1fb88d16c2420380972f15ed7eea7a642d2509`）で通過した。

338では、複数パターン、固定長 `MATCH` 連鎖、`RETURN *` を含む同一本体も共有し、候補走査を分岐ごとに実行する。336が600分岐で拒否した3形式を2 MiBちょうどで実行した（最大37,447分岐）。相関・任意照合、空入力の静的 `42000`、後続照合が空でも先行する `WHERE` の `22012`、RLS 513回と不可視端点を確認した。従来の境界と警告回数も一致し、2 GiBでピーク451,817,472バイト、OOM kill なし。SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA は `pggql-dev:pg18-iso-fixed-path-width-338`（PostgreSQL 18.7 Trixie、manifest list `sha256:f7112df9896c59881d9d30cf4bd9c8ca4e85c978a0fceabcb98d64da3b249c3e`）で通過した（`pg18-iso-return-mixed-338-{oracle,tests}.log`）。

339では、同一の固定長本体に含まれる入れ子の `EXISTS` も対象とした。各共有計画の出現番号を別の SQL 名で管理し、内側まで外側の出現を伝える。2段の共有計画を含む3形式（最大33,286分岐）を2 MiBちょうどで実行し、相関、短絡、空入力の静的 `42000`、到達時の `22012`、内側の警告0・1・5回と揮発性 RLS 513回を確認した。2 GiBでピーク464,232,448バイト、OOM kill なし（`pg18-iso-return-mixed-339-oracle.log`）。同じ全体試験は `pggql-dev:pg18-iso-fixed-path-width-339`（PostgreSQL 18.7 Trixie、manifest list `sha256:47d1d340919caf651bb134a569bb9026931fb6f9ae351a6d1db71ddad325881c`）で通過した。

340では、末尾の `ORDER BY` が射影別名や `RETURN *` の変数を参照する同一本体も共有する。339が600分岐で拒否した2形式は2 MiBちょうどで通過した（最大32,262分岐）。未選択の不正なキーの静的 `42000` と、到達した比較不能キーの `22G04`、到達時だけの `01G11` を確認し、1バイト超過は両 API が拒否した。従来形式も実行し、2 GiBでピーク455,847,936バイト、OOM kill なし。SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA は `pggql-dev:pg18-iso-fixed-path-width-340`（PostgreSQL 18.7 Trixie、manifest list `sha256:8dc4bf6c3678bed900977f8c2247e3849774cc22d6b82da0dc7f1ed3714c8c5c`）で通過した（`pg18-iso-return-mixed-340-{oracle,tests}.log`）。算術式やプロパティ条件の引数が分岐ごとに異なる例は600分岐で `54000` になり、Flagger は拡張を報告しない（同 `340-residual`）。ISO 最低適合全体は未完了。

342では、ページングのない単位表で正確数リテラルの同形の算術式を返す本体と、固定長の略記で正確数リテラルのプロパティマップを使う本体を、値が異なっても共有できるようにした。パーサーが略記に補った `RETURN` は明示形と区別して共有する。343では単一の `FLOAT` リテラルを返す本体も対象に加えた。2 MiBちょうどで、異なる算術式45,587分岐、`FLOAT` 45,587分岐、相関付きプロパティマップ42,796分岐が通過した。1バイト超過は両 API が拒否した。最初の一致、選択された NULL、空入力の静的 `42000`、到達時だけの `22012`・`22G04`、プロパティ条件の RLS を各出現で評価して513回目で停止することを確認した。従来の境界と警告0・1・5回も維持し、2 GiBでピーク450,228,224バイト、OOM kill なし。SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA は `pggql-dev:pg18-iso-fixed-path-width-343`（PostgreSQL 18.7 Trixie、manifest list `sha256:060e034cc90db7b893b622560a6246a628b918347c43277f5f494f39b8e58fde`）で通過した（`pg18-iso-return-mixed-343-{oracle,tests}.log`）。明示的な `WHERE` 内の数値が分岐ごとに異なる例は、拡張報告なしでも600分岐で `54000` となる。ISO 最低適合全体は未完了。

344では、明示的な固定長 `EXISTS` 本体のソースが単純な `WHERE` の右辺の正確数リテラルだけで異なる場合も、各出現の値を渡して計画を共有する。相関と末尾整列、2句にわたる2オペランド、論理和と絞り込まれた `RETURN` の3形式が2 MiBちょうどで通過した（最大24,103分岐、`pg18-iso-return-mixed-344-{where,tests}.log`）。

345では、`WHERE` と略記のプロパティマップの共有を `FLOAT`・真偽値・文字列（U+0000 を含む）に広げ、ページングのない単位表の単一リテラルや正確数と `FLOAT` が混在する同形の算術式も共有する。344が600分岐で拒否した4形式と単位表の文字列射影を2 MiBちょうどで実行した（最大43,688分岐）。両 API は1バイト超過を拒否した。`extra_float_digits = -15` でも隣接する binary64 値を区別し、到達時のみの `22012`・`22G04`、空入力の静的 `42000`、選択された NULL、揮発性 RLS 513回、警告0・1・5回を確認した。従来の境界も再実行し、2 GiBでピーク466,309,120バイト、OOM kill なし。SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA は `pggql-dev:pg18-iso-fixed-path-width-345`（PostgreSQL 18.7 Trixie、manifest list `sha256:8d8cd9b25dd1570e17666f5ff16fe67105ed807fd94ef3e0c9e707b75ce5f67c`）で通過した（`pg18-iso-return-mixed-345-{oracle,tests}.log`）。ISO 最低適合全体は未完了。

346では、`extra_float_digits = -15` でも `WHERE` が隣接する binary64 値を区別することを SQL 回帰試験に追加した。347では、`gql.request` と `gql.flag` の `EXISTS` 固定32段上限を外し、PostgreSQL のスタック深度検査を使う。346が33段で `54000` を返した形式を含め、相関付きの32・33・64段で一致・不一致を確認した。64段の空入力でも静的 `42000`、到達時のみ `22012`。過度の深さでは両 API が `54001` を返し、その後も同じセッションを使えた。直接 SQL は32段上限を維持した。`pggql-dev:pg18-iso-fixed-path-width-347`（PostgreSQL 18.7 Trixie、manifest list `sha256:c5613774e370c6905f21ce900e1cd1a40818914460334e5cb440c162d2e5f250`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した。既存の2 MiB境界34件と RLS・警告の照合も通過した。最小正非正規・最大有限の `FLOAT`、正規化前の文字列、真偽値、到達時の `22G04` を追加確認した（`pg18-iso-exists-depth-347-{oracle,tests}.log`、`pg18-iso-return-mixed-347-{parity,scalar-edge}.log`）。

最小 `INTEGER` の単項符号反転は、型付き開放グラフの `RETURN`、`MIN`、`WHERE`、入れ子の `EXISTS` で状態説明付きの `22003` を返した。同じ大きさの `FLOAT` プロパティと広い正確数パラメーターは範囲超過しなかった（`pg18-iso-type-precedence-345-oracle.log`）。これは候補型が重なる場合の一般の `IW021` 選択の検証ではない。ISO 最低適合全体は未完了。

348では、`gql.request` と `gql.flag` の `WHERE` 論理条件の固定32段上限を外し、解析・計画・評価に PostgreSQL のスタック検査を適用した。347で33段から `54000` になった句、ノードと辺のインライン条件、相関付き `EXISTS` の4形式が256段まで通過した。三値論理、到達時のみの `22G03`、空入力の静的 `42000`、直接 SQL の32段上限を確認した。`max_stack_depth` 512 KiBで4,096段は両 API が `54001` を返し、同じセッションで後続の要求が通った。2 MiBちょうどの平坦な論理条件2形式と RLS も再照合し、2 GiBでピーク633,331,712バイト、OOM kill なし。`pggql-dev:pg18-iso-fixed-path-width-348`（PostgreSQL 18.7 Trixie、manifest list `sha256:68ae4ce87d98a5497233989bfc574e7022a9255490f58e6d630c6b1c9631ac0c`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-where-depth-{347,348-oracle-2,348-parity,348-tests}.log`）。スカラー式自体の入れ子上限は変更していない。

349では、末尾 `ORDER BY` で同じ射影列を指すキーを名前解決後にまとめる。最初の優先順位・NULL の位置、後続の動的ドメイン検査、未定義別名の静的な `42000` を維持した。PostgreSQL 18.7 Trixie ARM64 の2 GiBで、同じ2 MiB・220,000回の繰り返しの照合でピークが2,145,714,176から309,972,992バイトに減った。348は260,000回を Flagger で受理したが実行時に OOM kill、349は2 MiBちょうどの1,048,553回で正しい3行順を返した。補助ケースを含めピーク808,075,264バイト、OOM kill なし。両 API の1バイト超過拒否、`DISTINCT`、相関付き引用名 `RETURN *`、機能報告位置、`LIMIT 0` 前の `22G04`、整列付き `EXISTS` の従来の幅と深さを確認した。`pggql-dev:pg18-iso-fixed-path-width-349`（manifest list `sha256:40bddbe9daab8354bec2ff8a4bddba4eac5784e92d0cfa30da66b11841674eb2`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-terminal-repeated-keys-{348-baseline,348-limit,348-flag,349-oracle-2,349-matched,349-parity,349-tests}.log`）。直接 SQL と Flagger の動作は変更していない。

350では、ページングなしの単位表を返す `EXISTS` の計画共有を複数列に広げた。349が600分岐で `54000` を返した2列リテラル、U+0000 と混合算術の3列、2算術列と真偽値で `DISTINCT` の3形式が2 MiBちょうどで通過した（34,951・24,671・23,563分岐）。64列の本体2,430分岐も2 MiBちょうどで通過した。算術の各列に対応する値を渡し、到達時の第2列・第64列の `22012`、後続分岐の短絡、空入力の静的な `42000`、両 API の1バイト超過拒否を確認した。2 GiBでピーク469,381,120バイト、OOM kill なし。従来の1列の計画共有、整列付き `EXISTS`、2 MiB の末尾整列を再照合した。`pggql-dev:pg18-iso-fixed-path-width-350`（PostgreSQL 18.7 Trixie、manifest list `sha256:b790c098c78fe9751a9c263ee142cc9f641d5178072428244ea918bb4f374919`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-exists-unit-multi-{349-baseline,350-oracle-2,350-parity,350-tests}.log`）。

352では、`gql.request` と `gql.flag` のスカラー式を固定32段に代えて PostgreSQL のスタック深度で制限する。350が33段で `54000` になった算術と文字列関数の5形式が、`RETURN`、句とインラインの `WHERE`、入れ子の `EXISTS` で96段まで通過した。引用名のプロパティ参照、U+0000、到達時のみの `22012`、空入力の静的 `42000` を確認した。192 KiBでは480段で両 API が `54001` を返し、同じセッションで後続の要求が通った。既定設定では `WHERE` の254段と `RETURN` の511段が既存の256項・512項上限ちょうどで通り、1項超過は両 API とも `54000`。直接 SQL の32段制限は維持した。既存の2 MiB境界8形式を再照合し、2 GiBでピーク812,122,112バイト、OOM kill なし。`pggql-dev:pg18-iso-fixed-path-width-352`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:c04eb08e6b0e673114d0466736d6de1855ca37aacbd747bd336f60b2f798d8a3`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-scalar-expr-depth-{350-baseline,352-oracle,352-terms-2,352-tests}.log`）。ISO 最低適合全体は未完了。

353では、ページングなしの単位表を返す `EXISTS` の計画共有を文字列式へ広げた。352が600分岐で `54000` を返した大小文字変換、U+0000 の切り出しを含む2列、正規化・文字数・算術を含む `DISTINCT` の3形式が2 MiBちょうどで通過した（33,824・19,417・12,557分岐）。両 API の1バイト超過拒否、第2射影に到達した場合の `22011`、後続分岐の短絡、後続の不正なオペランドを空入力でも `42000` とすることを確認した。既存の算術・型付きリテラルの境界も再照合し、2 GiBでピーク473,505,792バイト、OOM kill なし。`pggql-dev:pg18-iso-fixed-path-width-353`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:5e39c932f50c41b89cee8e33a48c2858fe9346b095758ce49da4aa26e1aca2d4`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-exists-unit-string-{352-baseline,353-oracle,353-tests}.log`）。

354では、同一の安定した `THEN` を返す `WHEN EXISTS` の計画共有を幅の広い固定長述語にも適用した。353では2 MiBちょうどの句 `WHERE` で2 GiBコンテナのバックエンドが OOM kill された。354では句とインラインの両 `WHERE` が2 MiBちょうど・13,272分岐で通過し、同じ照合におけるピークは419,811,328バイト、OOM kill なし。U+0000 を保持した文字数に基づく到達時の `22012`、相関付き述語でのミスと呼出し元の端点 RLS、既存の平坦な論理条件・算術・文字列の境界も確認した。直接 SQL は変更なし。`pggql-dev:pg18-iso-fixed-path-width-354`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:cf7e86e578a8cf7753945aa96d889a7627ca2ac53a1f88984a1e30e0b8be7e4a`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-exists-unit-string-{353-predicates,354-oracle,354-parity,354-tests}.log`）。一般の異なる分岐結果を持つ述語と ISO 最低適合全体は未完了。

356では、対応する固定長のスカラー述語に最初の一致位置による `THEN` の評価を追加した。異なる結果を持つ2 MiBちょうどの句 `WHERE` は354では2 GiBで OOM kill された（ピーク2,142,998,528バイト）。356で句・インラインの `WHERE` と左右の比較が38,129分岐、入れ子の `EXISTS` 内では38,128分岐で通り、両 API は1バイト超過を `54000` で拒否した。4形式と追加の診断・互換性照合を合わせた2 GiBでのピークは401,854,464バイト、OOM kill なし。選択した `UNKNOWN` と `ELSE` の区別、空入力、到達時 `22012`／`22G03`、静的 `42000`、RLS による一致位置の変化を確認した。355で判明した SQL のみで評価する分岐の追加上限と要素参照の退行は356で解消し、後者と直接 SQL は従来経路を維持した。`pggql-dev:pg18-iso-fixed-path-width-356`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:4be01ab3531d4250451868a9733eaa6b36f5983e75d9bfc9157b8fa2f5fdcc47`）で従来の幅の照合、SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-where-indexed-exists-{354-baseline,356-oracle,356-parity,356-tests}.log`）。要素参照の異なる結果や共有できない本体の幅、および ISO 最低適合全体は引き続き未完了。

358では、単一要素の束縛変数や型なし `NULL` を返す `WHEN EXISTS` でも計画を共有する。共有計画が返す一致位置を結果スロットに写し、参照の比較・NULL 判定は従来の SQL 評価に残した。356では2 MiBちょうどの句 `WHERE` が2 GiBで OOM kill された（ピーク2,145,501,184バイト）。358では句および入れ子の `EXISTS` 内の句で41,940分岐、インラインで40,720分岐が通り、両 API は1バイト超過を `54000` で拒否した。3形式と追加の診断・RLS 照合を合わせたピークは433,393,664バイト、OOM kill なし。ノード・辺の同一性、選択した NULL（明示と任意照合由来）と `ELSE` の区別、到達時 `22012`、静的な `42000`、RLS による選択結果の変化を確認した。入れ子と連続する `MATCH` では、局所候補の述語評価後に継承 ID を結合する既存順序も変えていない。`pggql-dev:pg18-iso-fixed-path-width-358`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:6e12685d4d5adef656181168c5c76e2025315591cc3f846ea6afed32ecc2dd79`）で従来の幅の照合、SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-where-native-exists-{356-baseline,358-oracle,358-parity-2,358-tests}.log`）。一般の要素参照式を返す分岐や共有できない本体の幅、ISO 最低適合全体は未完了。

359では、上記の照合で見つかった要素結果の未定義束縛の診断を修正した。356と358では `CASE` の後続の未定義名が有効な他の分岐の参照型の解決を妨げ、誤って `0A000` となった。359では名前そのものを空入力でも `42000` と状態説明で拒否し、通常幅・広幅の回帰を追加した。`pggql-dev:pg18-iso-fixed-path-width-359`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:d1abc05e794e61ae19b72fa3349b3374b8c5815d139f2d54d3437c78eea54099`）で3形式の2 MiB境界、辺の参照比較、RLS、到達時エラーを再確認した（`pg18-iso-where-native-diagnostic-{356,358}.log`、`pg18-iso-where-native-exists-{359-oracle,359-tests}.log`）。

362では、固定長述語の共有対象を、要素束縛や型付き参照パラメータを使う一定規模までの `COALESCE`、`NULLIF`、探索／単純 `CASE` の結果にも広げた。すべての分岐を静的に検査し、同じ結果式を一つの SQL スロットにまとめる。359では計算結果を持つ2 MiBの句 `WHERE` が2 GiBで OOM kill され（ピーク2,145,615,872バイト）、`COALESCE` と `NULLIF` のみに対応した360でも入れ子の `CASE` が OOM kill された（ピーク2,147,188,736バイト）。362では5形式すべてが2 MiBちょうどで通り（28,532・33,552・28,530・23,172・21,398分岐）、両 API は1バイト超過を `54000` で拒否した。5形式と追加照合を合わせた2 GiBでのピークは409,698,304バイトで、OOM kill はなかった。明示・暗黙の NULL と不一致の区別、永続参照との比較、到達時の `22012`、空入力の静的な `42000`、呼出し元の RLS による選択結果の変化を確認した。直接 SQL は変更なし。`pggql-dev:pg18-iso-fixed-path-width-362`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:47b856965f9d2be64c3e0a8485f8820fd9b2c67f3a79fabc61a436e70ddd54b0`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-where-native-expr-{359-baseline,361-parity,362-oracle,362-tests}.log`、`pg18-iso-where-native-case-360-baseline.log`）。共有できない本体と一般の結果式、ISO 最低適合全体は未完了。

364では、明示的な `RETURN` を持つ固定長 `EXISTS` でも、ノード・辺のプロパティマップとインライン比較の同種リテラルを分岐ごとの入力にし、計画を共有する。それらの位置がソース順に並び、残りのソースが一致する本体が対象。パターンに共有の探索上限を超える条件があっても従来の句 `WHERE` だけの共有は試す。362で `54000` になったノードマップの26,546分岐に加え、インライン条件の27,961分岐と、連続する `MATCH` のマップと比較を含む11,587分岐が2 MiBちょうどで通った。両 API は1バイト超過を拒否した。2 GiBでピーク353,611,776バイト、OOM kill なし。U+0000、隣接するbinary64、呼出し元の端点 RLS、到達時の `22012`、空入力の静的な `42000` と、従来の句 `WHERE` の共有を確認した。直接 SQL は変更なし。`pggql-dev:pg18-iso-fixed-path-width-364`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:69845ab3aa4e8ebbbb17313a02f5bdb57f8a515ab3b71d86f5e6feb0ac91c0e6`）で従来の幅の照合、SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-exists-pattern-literals-{362-baseline,364-oracle,364-parity,364-tests}.log`）。一般の本体共有と ISO 最低適合全体は未完了。

365では、固定長 `EXISTS` の裸の `RETURN` リテラルを分岐ごとの入力にし、フィルターと併せて計画を共有する。グループ化・ページングはなく、末尾整列は射影名だけの場合が対象。正確数は位取りも一致させる。364で `54000` になった2 MiBちょうどの `DISTINCT`・末尾整列の20,764分岐と、インライン条件・U+0000 を含む文字列射影の21,620分岐が通過した。両 API は1バイト超過を拒否した。2 GiBでピーク351,948,800バイト、OOM kill なし。呼出し元の端点 RLS、到達時の `22012`、短絡、空入力の静的な `42000` と従来の幅の照合を確認した。直接 SQL は変更なし。`pggql-dev:pg18-iso-fixed-path-width-365`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:20d092b923c5fca58766333eb792bd6ecbc93ade39721eb9b48a47e80f928b09`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-exists-projection-literals-{364-baseline-2,365-oracle,365-parity,365-tests}.log`）。計算式内のリテラル共有および ISO 最低適合全体は未完了。

366では、固定長 `EXISTS` の `RETURN` で四則演算のリテラルオペランドも分岐ごとの入力にする。演算子や括弧などは一致させる。365が `54000` を返した2 MiBちょうどの23,301分岐で、後段の一致が自身の除数を使い、未到達のゼロ除算を評価しないことを確認した。到達時の `22012`、空入力の静的な `42000`、`extra_float_digits = -15` での隣接 binary64、365の2形式と両 API の1バイト超過拒否も確認した。2 GiBで新旧3形式と追加照合のピーク365,264,896バイト、OOM kill なし。`pggql-dev:pg18-iso-fixed-path-width-366`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:3112b2fb6cc50064c3a551a3247f8d21a513484a1a7d90af0e3eb507d3ceb4c5`）で従来の幅の照合、SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-exists-computed-projection-literals-{365-baseline-2,366-oracle,366-parity,366-tests}.log`）。一般の計算式と ISO 最低適合全体は未完了。

367では、固定長 `EXISTS` の `RETURN` で、対応する連結・文字数・正規化・大小文字変換・既定のトリム・`LEFT`／`RIGHT` のリテラルオペランドも共有する。366で `54000` だった U+0000・末尾整列付きの9,892分岐と、句 `WHERE` 内の通常文字列の13,529分岐が2 MiBちょうどで通過した。後者の366は応答しなくなったため、対象の使い捨てコンテナだけを停止した。両 API の1バイト超過拒否、選択した文字列での長さ計算、到達時の `22011`、短絡を確認した。2 GiBでピーク413,446,144バイト、OOM kill なし。`pggql-dev:pg18-iso-fixed-path-width-367`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:b7bbf1b7472dbcb037a49fb90b8f7c44897ad517091c17fb27594f4b7080b788`）で従来の幅の照合、SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-exists-matched-character-{366-baseline,367-oracle,367-parity,367-tests}.log`）。

368では、同じ固定長本体の探索／単純 `CASE` と `COALESCE`／`NULLIF` 内のリテラルも分岐ごとの入力にする。条件・結果・`ELSE` のソース順で収集し、射影の位置が重なる場合は既存のフィルター共有だけを試す。367で `54000` だった3形式が2 MiBちょうどで通過した（13,797・13,706・16,383分岐）。選択された NULL は内側の1行となり、未到達のゼロ除算は評価しない。到達時の `22012`、空入力の静的な `42000`、両 API の1バイト超過拒否を確認した。367の文字列2形式を含めた2 GiBでのピークは413,704,192バイト、OOM kill なし。`pggql-dev:pg18-iso-fixed-path-width-368`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:05d716afa87d38a65944bf47898ccfeafd556a9ae8594d1215cb6ee18522c39b`）で従来の幅と直接 SQL の照合、SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-exists-matched-conditional-{367-baseline,368-oracle,368-parity,368-tests}.log`）。共有できない本体と ISO 最低適合全体は未完了。

369では、固定長 `EXISTS` 本体の句・インライン `WHERE` で、対応する算術・文字列・条件式をたどった先のリテラルを分岐ごとの入力にする。既存の単純なプロパティ比較とマップの規則は維持した。368で `54000` だった句の左辺の算術式17,049分岐とインライン右辺の `CASE` 12,633分岐が2 MiBちょうどで通り、両 API は1バイト超過を拒否した。それぞれの条件が自身の値を使い、未到達のゼロ除算は評価せず、到達時は状態説明付きの `22012` を返す。368までの条件式と文字列式も含む2 GiBでのピークは413,892,608バイト、OOM kill なし。`pggql-dev:pg18-iso-fixed-path-width-369`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:db5d0bded3c06e41f950565c689d550db4c74ee83ccc816a76732ac83d3311fd`）で従来の幅・直接 SQL・呼出し元 RLS の照合、SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-exists-computed-filter-{368-baseline,369-oracle,369-parity,369-tests}.log`）。計画を共有できない本体と ISO 最低適合全体は未完了。

371では、§19.4 の丸括弧・波括弧によるグラフパターン略記でも、対応する算術式・条件式を含むフィルターの計画を共有する。369で `54000` だった句の算術式24,672分岐とインラインの `CASE` 14,563分岐が2 MiBちょうどで通り、両 API は1バイト超過を拒否した。先に一致した分岐の後は評価せず、到達したゼロ除算には状態説明付きの `22012` を返す。既存の単純マップ専用の入力はソース照合の入力と分離し、プロパティマップが到達した出現の値と呼出し元の RLS を使うことも再確認した。従来の式も含む2 GiBでのピークは435,179,520バイト、OOM kill なし。`pggql-dev:pg18-iso-fixed-path-width-371`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:b9a61d3ee4f51b85ed6d401e9e6ba95bf61d4cc7442277e52b06b9aeeab9daae`）で従来の幅・直接 SQL の照合、SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-exists-shorthand-filter-{369-baseline,371-oracle,371-parity,371-tests}.log`）。計画を共有できない本体と ISO 最低適合全体は未完了。

同じ371で、§21.3 の127文字境界を型付き開放グラフの名前解決で追加照合した。長い接頭辞が共通する名前を束縛・ラベル・プロパティ・パラメーター・別名に使い回し、相関 `EXISTS`、`RETURN *` の列順、末尾整列を型付き要求と JSONB 直接問い合わせで確認した。復号後に同じ結果別名は重複として拒否し、NFC と NFD および大小文字の違いは区別した。復号後128文字は辺ラベル・プロパティキー・入れ子の別名・パラメーターで拒否した（要求は状態説明付き `42000`、直接問い合わせと Flagger は `42622`）。実装は変更していない（`pg18-iso-unicode-name-entrances.sql`、`pg18-iso-unicode-name-entrances-371-oracle.log`）。Unicode プロファイルと ISO 最低適合全体は引き続き未完了。

同じ371で、単純 `OPTIONAL MATCH` と `RETURN`（§14.4、§14.11、§16.3、§19.4）の独立した35ケースを照合した。匿名照合の多重度、不成立時の新規列の NULL 補完、共有名と継承 NULL、`DISTINCT`、相関 `EXISTS` の `RETURN *` の列順を確認した。後段の照合が空でも到達した評価エラーを維持し、空入力や未選択分岐の16件の静的不正は状態説明付き `42000` を返した。任意機能の対照ケースだけに `G111` が報告された。この点検によるコード変更はない（`pg18-iso-optional-projection-branches.sql`、`pg18-iso-optional-projection-371.log`）。

373では、`MATCH` のない単位入力の `EXISTS { RETURN ... }` でも、条件式のリテラルを分岐ごとの入力として固定長計画を共有する。従来の算術・文字列式の単位入力専用経路とグラフパターン略記の専用経路は分離したまま。371で `54000` だった2 MiBちょうどの4形式が通った（探索 `CASE` 22,549分岐、射影名で整列する単純 `CASE` 20,164分岐、複数列の `DISTINCT` を伴う `COALESCE`／`NULLIF` 21,183分岐、U+0000・`FLOAT` を使う探索 `CASE` 17,476分岐）。先行するプロパティマップ付きの不成立分岐の後も自身の入力を使い、選択した NULL は内側の1行となる。未到達のゼロ除算は評価せず、到達時の `22012` と未選択分岐の静的な `42000` は状態説明を維持する。要求・Flagger の1バイト超過拒否と直接 SQL の項数上限も確認した。2 GiBで4形式のピーク444,694,528バイト、従来の照合は723,955,712バイト、OOM kill なし。`pggql-dev:pg18-iso-fixed-path-width-373`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:b5b442d8b4906e38d4ae59927810775ee391488d445e8593e714b27a2bb38348`）で従来の幅・RLS の照合、SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-exists-unit-conditional-{371-expanded,373-expanded,373-parity,373-tests}.log`）。一般の `EXISTS` と ISO 最低適合全体は未完了。

375では、述語に直接書いた入れ子の `EXISTS` でも、句 `WHERE` の対応済みリテラルを外側の分岐ごとの入力として使う。内側の収集が上限に当たっても、外側のマップなどの共有は失わない。373で `54000` だった2 MiBちょうどの等値比較11,335分岐と、3段の入れ子の算術比較7,681分岐が通った。どちらも最後の分岐だけが一致し、その値を変えるとすべて不成立となった。呼出し元の RLS で辺の端点が不可視なら不成立となること、到達時の `22012` と未到達時の短絡、要求と Flagger の1バイト超過拒否、直接 SQL の既存上限を確認した。2 GiBで独立照合のピーク322,072,576バイト、従来の照合は713,572,352バイト、OOM kill なし。`pggql-dev:pg18-iso-fixed-path-width-375`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:beea9a300f0f4fc8af416327fdc320f7d92f028caea757a8bf084381936f81db`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-exists-nested-literals-{373-expanded,375-oracle,375-parity,375-tests}.log`）。内側のマップや射影でリテラルを変える共有と ISO 最低適合全体は未完了。

376では、述語に直接書いた入れ子の `EXISTS` のパターンマップと射影にも同じ入力収集を適用した。各本体の収集を分離し、内側の上限やソース位置の競合で外側の入力を捨てない。375で `54000` だった2 MiBちょうどのマップ11,781分岐と条件付き射影8,811分岐が通った。最後の分岐の値だけを変えた不成立、選択された NULL の1行、到達時の `22012`、未到達本体の静的な `42000`、内外のマップと句 `WHERE` の入力位置、`DISTINCT` と射影名による整列、呼出し元 RLS、要求・Flagger の1バイト超過拒否を確認した。2 GiBで独立照合のピーク331,157,504バイト、従来の照合は713,437,184バイト、OOM kill なし。`pggql-dev:pg18-iso-fixed-path-width-376`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:2a476507b1f304d2f1dda60d82f208fd67309fe97da19e2de8b8f78a511dd973`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-exists-nested-body-literals-{375-distinct-baseline,376-expanded,376-parity,376-tests}.log`）。スカラー式の内部にさらに入れ子になった手続きの一般的な共有と ISO 最低適合全体は未完了。

377では、対応するスカラー式の中にある `EXISTS` にも、外側の分岐ごとの入力を渡す。376で `54000` だった2 MiBちょうどの3形式が通った（探索 `CASE` の述語8,738分岐、丸括弧付きの比較オペランド9,404分岐、`RETURN` の選択条件7,436分岐）。入力収集の上限を超える内側の `RETURN` は独立した分岐選択を維持する。最後の分岐だけの一致、全不成立、対象分岐で選んだ NULL の1行と到達時の `22012`、未到達分岐の短絡、入力の位置、呼出し元の端点 RLS、要求と Flagger の1バイト超過拒否、直接 SQL の既存上限を確認した。2 GiBで独立照合のピーク1,014,124,544バイト、従来の照合は447,578,112バイト、OOM kill なし。`pggql-dev:pg18-iso-fixed-path-width-377`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:fd09c57d8d97589b78493daddce404c513a6d3c1288bff1cbff8e7d81519ec69`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-exists-nested-scalar-{376-baseline,377-oracle,377-parity,377-tests}.log`）。一般の `EXISTS` と ISO 最低適合全体は未完了。

379では、明示的な固定長 `EXISTS` 本体のノード・辺のラベル条件も分岐ごとの入力にできる。同じ形式のラベル配列または論理条件を使い、変わらない条件は通常の計画経路を維持する。同位置のノードパターンを結合したラベル条件は単一のソース範囲にできないので、置換の対象外。377で `54000` だった2 MiBちょうどの明示的 `MATCH`／`RETURN` 20,164分岐、連続する `MATCH` 16,256分岐、入れ子の論理ラベル条件8,630分岐が通った。後続リテラルの入力位置、相関、端点 RLS、短絡、到達時の `22012` と状態説明、要求・Flagger の1バイト超過拒否、直接 SQL の既存上限も確認した。2 GiBで独立照合のピーク330,874,880バイト、従来の照合は1,022,754,816バイト、OOM kill なし。`pggql-dev:pg18-iso-fixed-path-width-379`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:a987c68fddfeb406d4af26d278511446668cb3a9ccaa597e38384c74ff0e29ec`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-exists-source-labels-{377-chain-baseline,379-oracle,379-parity,379-tests}.log`）。一般の `EXISTS` と ISO 最低適合全体は未完了。

380では、ソースを照合する固定長 `EXISTS` のラベル条件を、構文の形によらず一つの入力として渡す。ラベル数の異なる論理積と他の論理ラベル式を混在させられる。変わらない条件と構造照合専用の略記は従来経路を維持する。379で `54000` だった2 MiBちょうどの明示形14,567分岐と入れ子7,565分岐が通った。到達したラベルとリテラルを使うこと、選択された NULL の1行、短絡、状態説明付きの `22012` と未到達分岐の静的な `42000`、端点 RLS、要求・Flagger の1バイト超過拒否、直接 SQL の従来動作を確認した。2 GiBで独立照合のピーク348,704,768バイト、従来の照合は464,154,624バイト、OOM kill なし。`pggql-dev:pg18-iso-fixed-path-width-380`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:4ed8b58de5109d02079e48006cfbe346d20da1e7cea5f25e0b4ecc599f93555c`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-exists-label-shapes-{379-oracle,380-oracle,380-parity,380-tests}.log`）。一般の `EXISTS` と ISO 最低適合全体は未完了。

381では、固定長 `EXISTS` の `RETURN` で、行ごとの集合関数と、参照を返す極値からのプロパティ取得に分岐ごとのリテラルを渡す（§20.9、§20.11）。380で拡張フラグなしの `54000` だった2 MiBちょうどの3形式が通った。`COUNT(DISTINCT ...)` と射影名整列は15,231分岐、入れ子の単位クエリの `SUM` は12,098分岐、条件式が選ぶ参照の `MIN` は15,015分岐。最後の分岐だけの一致、全不成立、選択された NULL の1行、到達時の `22012`、未到達時も検出する静的 `42000`、`01G11` の1回と外側3行で3回、相関・端点 RLS、両 API の1バイト超過拒否と直接 SQL の既存上限を確認した。2 GiBで独立照合のピーク480,776,192バイト、従来の照合は1,025,396,736バイト、OOM kill なし。`pggql-dev:pg18-iso-fixed-path-width-381`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:dfbb6f0bc8d9122c9747f665d1ce1874fa67d7130a8959fea1957e4ccf55748e`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-exists-aggregate-operands-{380-oracle,381-oracle,381-multi,381-parity,381-tests}.log`）。一般の `EXISTS` と ISO 最低適合全体は未完了。

384では、グループ化のない固定長 `RETURN` の最上位の集合関数で、対応する引数の平坦な条件式を一括評価する（§20.7、§20.9）。381では要求と Flagger がどちらも `54000` を返した2 MiBちょうどの3形式が、拡張フラグなしで通った。探索 `CASE` を引数にした `SUM` は95,321分岐、単純 `WHEN` を使う `COUNT(DISTINCT ...)` は1,048,533比較項、`COUNT(COALESCE(...))` は104,856引数。単位入力と相関する入れ子、`SUM`／`AVG` の位取り、U+0000 文字列の `MIN`、短絡、状態説明付きの `22012` と `42000`、任意照合3行の `01G11` が重複除去と整列の前に3回出ることを確認した。空入力では警告せず、両 API は1バイト超過を拒否する。直接 SQL の上限と381の計画共有・相関・RLS 照合は維持。2 GiBで境界照合のピークは1,267,896,320バイト、OOM kill なし。`pggql-dev:pg18-iso-fixed-path-width-384`（PostgreSQL 18.7 Trixie ARM64、manifest list `sha256:fa4bbda4e8ca8440ca9bbe7be4ab9c7256cb98c27d985be7cb3a9931d0db3342`）で SQL 27件、分離22件、TAP 90件、Lean、Unicode・UCA が通過した（`pg18-iso-aggregate-conditional-width-{381-oracle,384-oracle,384-parity,384-tests}.log`）。より大きなスカラー射影式に入れた集合関数の広い引数と ISO 最低適合全体は未完了。

最終386ソースでは、外側の `RETURN` 式が通常の SQL の項数上限に収まる場合、その式内の集合関数の広い引数を独立に一括評価する。384で `54000` だった、探索 `CASE` 95,321分岐を含む2 MiBちょうどの `SUM(CASE ...) + 1` が、拡張フラグなしで結果 `8` を返した。同一式内の2引数、単位入力と相関、到達時の `22012`、未到達の `42000`、重複除去・整列前の `01G11`、空入力、55射影・275内部入力の遅延評価、両 API の1バイト超過拒否、直接 SQL の既存上限を確認した。ホストの空き容量不足で386イメージを起動できなかったため、既存の385イメージに最終ソースと回帰試験を読み取り専用でマウントして PostgreSQL 18.7 上で再ビルドした。SQL 27件、分離22件、TAP 90件、381と384の独立境界照合が通過し、Lean もビルドした。2 GiBで連続照合と回帰試験のピークは1,824,108,544バイト、OOM kill なし（`pg18-iso-aggregate-scalar-width-{384-oracle,386-mounted-tests,385-sibling-audit}.log`）。この時点では、集合関数の外側で広がる `SUM(7) + CASE ...` は拡張フラグなしの11,319バイトでも `54000` だった。

続く実装では、固定長でグループ化のない `RETURN` で、集合関数と同じ項目にある独立した条件式も一括評価する。385で `54000` だった2 MiBちょうどの探索 `CASE`、単純 `CASE`、`COALESCE` が、いずれも拡張フラグなしで `8` を返した。集合関数の引数（探索 `CASE` 44,000分岐）と隣の式（`COALESCE` 94,089引数）を同時に一括評価する2 MiBの照合も通過した。外側の短絡、到達時の `22012`、未到達分岐の静的な `42000`、正確値の位取り、U+0000 と FLOAT の負のゼロ、相関、55射影・275内部入力の遅延評価、重複除去・整列前の `01G11` と空入力、両 API の1バイト超過拒否、直接 SQL の既存上限を確認した。最新ソースをマウントした385イメージの PostgreSQL 18.7 で、SQL 27件、分離22件、TAP 90件、Unicode・UCA、381・384・386の境界照合が通過し、Lean もビルドした。2 GiBで新規境界照合のピークは1,524,895,744バイト、OOM kill なし。集合関数をセレクターに持つ単純 `CASE`（2,466バイト）と、集合関数を条件に含む探索 `CASE`（27,045バイト）は、短い対照が `8` を返す一方、長い形は拡張フラグなしでも `54000` だった。これらの混在形と ISO 最低適合全体は未完了（`pg18-iso-aggregate-sibling-width-*.log`）。

単純 `CASE` の選択値にスカラー集合関数を使う場合も、対応する `WHEN` 分岐を個別に一括評価する。選択値は到達時に SQL で一度だけ評価し、型付きの値を分岐に渡す。以前は2,466バイトで `54000` だったが、2 MiBちょうどで `SUM` と1,048,537比較項、`AVG` と149,791分岐の両方が拡張フラグなしで `8` を返した。比較順序と短絡、選ばれた NULL、正確値の位取り、U+0000 と FLOAT の負のゼロ、相関、55射影・275内部入力、到達時の `22012` と静的な `42000` を確認した。任意照合3行では選択値の `01G11` が重複除去・整列前に3回だけ出て、空入力では出ない。直接 SQL の既存上限と両 API の1バイト超過拒否も維持。最新ソースをマウントした385イメージの PostgreSQL 18.7 上で、SQL 27件、分離22件、TAP 90件、Unicode・UCA、既存の集合関数の境界照合と Lean が通過した。2 GiBの新規境界照合はピーク1,531,047,936バイト、OOM kill なし（`pg18-iso-aggregate-case-selector-{final-oracle,final-tests,unicode}.log`）。集合関数が `WHEN` 条件に多数現れる探索 `CASE` と ISO 最低適合全体は未完了。

探索 `CASE` の `WHEN` 条件にも、固定長でグループ化のない `RETURN` の集合関数を一括評価できるようにした。SQL の部分計画を分岐ごとに生成せず、到達した集合関数を現在行の単位表で評価し、結果や警告は共有しない。`COUNT` と `COUNT(DISTINCT ...)` は照合したノード・辺の同一性を直接使う。2 MiBちょうどのスカラー集合関数3形式と、ノード・辺を数える25,889ブロックが、拡張フラグなしで `8` を返した。入れ子の単純 `CASE`、相関、呼出し元の RLS、到達時の `22012` と未到達でも検出する `42000`、選択された NULL、正確値の位取り、U+0000、負のゼロ、任意照合3行での `01G11` 6回と空入力・短絡での警告なし、直接 SQL の上限と両 API の1バイト超過拒否を確認した。既存の385イメージに最終ソースをマウントした PostgreSQL 18.7 で SQL 27件、分離22件、TAP 90件、以前の単純 `CASE` と集合関数の境界照合、Unicode・UCA、Lean が通過した。2 GiBの境界照合でスカラー集合関数はピーク742,219,776バイト、要素の計数は664,444,928バイト、OOM kill なし（`pg18-iso-aggregate-searched-case-oracle.log`、`pg18-iso-aggregate-searched-count-identity-final-*.log`）。

この時点では、要素を選ぶ条件式を引数にした `COUNT(DISTINCT ...)`（54,112バイト）と、集合関数と `EXISTS` を同じ探索 `CASE` に混在させる形（27,079バイト）が拡張フラグなしでも `54000` だった（`pg18-iso-aggregate-searched-count-identity-residual.log`）。

続く実装では、`COUNT` と `COUNT(DISTINCT ...)` の引数の条件式が選ぶノード・辺も、内容を取得せず同一性で評価する。以前失敗した54,112バイトの形と、2 MiBちょうどでノードと辺の計数を混在させた19,598ブロックが、拡張フラグなしで `8` を返した。binary64 で区別できない隣接 ID の比較、相関、到達時の `22012`、空入力でも異種の要素を拒否する `42000`、任意照合3行で `01G11` が6回、空入力・短絡で警告なし、直接 SQL の上限、要求と Flagger の1バイト超過拒否を確認した。既存の385イメージにソースをマウントした PostgreSQL 18.7 上で、SQL 27件、分離22件、TAP 90件、以前の集合関数の境界照合と Lean が通過した。2 GiBで新規境界照合のピーク628,682,752バイト、OOM kill なし（`pg18-iso-aggregate-searched-count-conditional-final-{oracle,tests}.log`）。

集合関数を含む一括評価区間と固定長 `EXISTS` を同じ条件式で使えるようにした。SQL に残す手続きは到達時にだけ実行する。警告を発行できる評価器を使い、選ばれた NULL と不成立を区別する。以前失敗した27,079バイトの形と、2 MiBちょうどで `WHEN EXISTS`（46,601ブロック）、`EXISTS AND AVG(...)`（23,300ブロック）、`ELSE EXISTS`（39,567ブロック）を含む3形式が拡張フラグなしで通った。単純 `CASE` の選択値の共有、600個の共有プローブから選ばれた集合関数の結果、到達時の `22012`、未到達の手続きの静的な `42000`、選択された NULL、呼出し元の端点 RLS、任意照合3行に対する `01G11` 6回と空入力・短絡での警告なしも確認した。既存の385イメージに最終ソースをマウントした PostgreSQL 18.7 上で、SQL 27件、分離22件、TAP 90件、既存の集合関数・`EXISTS` 照合、Unicode・UCA、Lean が通過した。2 GiBで境界照合のピーク790,958,080バイト、OOM kill なし（`pg18-iso-aggregate-searched-exists-final-{oracle,tests,unicode}.log`）。集合関数と別個の `EXISTS` が600組交互に並ぶ33,679バイトの形は、短い対照が `8` を返す一方、拡張フラグなしでも `54000` になる。手続きを含む区間の一般化と ISO 最低適合全体は未完了。

続く実装では、固定長 `RETURN` の探索 `CASE` で、単位表の集合関数を含むスカラー条件を挟んでも、対応する単独の `WHEN EXISTS` が計画を共有する。分岐順と手続きの出現番号を別々に追跡し、最初に真となった分岐の結果だけを評価する。以前失敗した33,679バイトの形と、2 MiBちょうどで相関ラベルを変える18,557ブロックおよび明示本体のリテラルを変える18,234ブロックが、すべて拡張フラグなしで `8` を返した。選択された NULL、正確値の共通スケール、到達時の `22012` と未到達でも検出する `42000`、任意照合3行で `01G11` 6回と空入力・短絡での警告なし、相関・端点 RLS、同一プローブを再評価する揮発性 RLS、両 API の1バイト超過拒否、直接 SQL の既存上限を確認した。既存の385イメージに最終ソースをマウントした PostgreSQL 18.7 上で、SQL 27件、分離22件、TAP 90件、既存の集合関数照合、Unicode・UCA、Lean が通過した。2 GiBで既存照合も含めたピークは802,131,968バイト、OOM kill なし（`pg18-iso-aggregate-interleaved-exists-final-{oracle,tests,unicode}.log`）。単独の `EXISTS` ではなく `EXISTS {...} AND AVG(...)` を600分岐に含む29,445バイトの形は、拡張フラグなしでも `54000` になる。一般の手続きと ISO 最低適合全体は未完了。

探索 `CASE` の計画共有を、`AND`／`OR` の片側が単独の `EXISTS`、反対側が手続きを含まないスカラー条件の場合にも拡張した。短絡で手続き本体を実行しない場合も出現番号を進め、後続の分岐に正しいラベル・リテラルを渡す。以前失敗した29,445バイトの形に加え、2 MiBちょうどで `EXISTS AND AVG(...)` 42,798ブロック、スカラー条件に続く相関 `OR EXISTS` 34,950ブロック、両方向を組み合わせた19,239ブロックが、拡張フラグなしで `8` を返した。三値論理、選択された NULL、正確値の共通スケール、到達時の `22012` と未到達でも検出する `42000`、任意照合3行で `01G11` 6回と空入力で警告なし、相関・端点 RLS、到達ごとの揮発性 RLS、両 API の1バイト超過拒否、直接 SQL の既存上限を確認した。385イメージに最終ソースをマウントした PostgreSQL 18.7 上で、SQL 27件、分離22件、TAP 90件、既存の集合関数照合、Unicode・UCA、Lean が通過した。2 GiBで既存照合も含めたピークは832,065,536バイト、OOM kill なし（`pg18-iso-aggregate-compound-exists-final-{oracle,tests,unicode}.log`）。二つの `EXISTS` と `AVG(...)` を一つの論理積に置く600分岐は、44,445バイトで拡張フラグなしの `54000` になる。一般の手続きと ISO 最低適合全体は未完了。

固定長 `RETURN` のスカラー探索 `CASE` では、集合関数の有無にかかわらず、複数の固定長 `EXISTS` を含む `AND`・`OR`・`NOT` と真理値・NULL 判定でも計画を共有する。手続きの出現番号を命令に保持し、短絡でいくつか飛ばしても後続の入力をずらさない。分岐全体の計画が共有上限に収まらない場合は、その分岐の部分的な登録を取り消す。以前失敗した44,445バイトの形と、2 MiBちょうどの5形式（論理積28,339ブロック、入れ子の論理演算22,308、リテラルの切替え12,335、真理値判定24,964、集合関数なし35,544）が、拡張フラグなしで `8` を返した。三値論理27通りと真理値・NULL 判定24通りが SQL と一致し、選択された NULL、正確値の共通スケール、到達時の `22012`、未到達でも検出する `42000`、警告回数、相関・端点 RLS、同一分岐で到達ごとに評価される揮発性 RLS、両 API の1バイト超過拒否、直接 SQL の既存上限を確認した。PostgreSQL 18.7 上で SQL 27件、分離22件、TAP 90件と既存の境界照合が通過した。2 GiBで境界照合のピークは834,355,200バイト、OOM kill なし（`pg18-iso-multiprobe-guards-final-oracle-tests.log`）。ISO 最低適合全体は未完了。

同じソースで Lean と Unicode 16.0・CLDR 46 UCA も通過した（`pg18-iso-aggregate-multiprobe-guards-lean.log`、`pg18-iso-multiprobe-guards-final-unicode.log`）。明示 `EXISTS` のローカル束縛名だけを変える対照では32分岐が `8` を返すが、520分岐の50,681バイトは拡張フラグなしで `54000` になった。当時のソース照合はこの名前の違いを同一計画として扱わなかった（`pg18-iso-multiprobe-distinct-plan-boundary.log`）。

固定長 `MATCH` が1句で、グループ化・ページングのない `RETURN` に明示的な別名を指定する `EXISTS` では、ローカルなノード・辺の宣言と参照を対応づけて計画を共有する。継承する名前、結果別名、宣言・参照の同一性は保ち、入れ子の手続きにまたがる改名は対象外とする。以前失敗した520分岐・50,681バイトと、通常および区切り付き UTF-8 名を使う17,753分岐・2 MiBちょうどの要求が、拡張フラグなしで `8` を返した。束縛の繰返し、外側の名前との相関、ラベル・リテラルの切替え、到達時の `22012` と空入力でも検出する `42000`、端点 RLS と到達ごとの揮発性 RLS、両 API の1バイト超過拒否、直接 SQL の既存上限を確認した。現行のソース全体を Apple Container にマウントして PostgreSQL 18.7 上で、SQL 27件、分離22件、TAP 90件と既存の複数 `EXISTS` 境界照合が通過した。2 GiBで境界照合のピークは710,184,960バイト、OOM kill なし。Lean と Unicode 16.0 の XID 生成照合も通過した（`pg18-iso-exists-local-rename-{final,lean}.log`）。

この段階では、ローカル名が異なるパターン略記では31,657バイト、内側にさらに別の `EXISTS` があって改名した束縛を参照する場合は76,161バイトで、いずれも520分岐では拡張フラグなしの `54000` になった（`pg18-iso-exists-local-rename-residual.log`）。

その後、ローカル名の計画共有をグラフパターン略記と入れ子の `EXISTS` に広げた。略記の専用経路では同じ名前を繰り返す位置を比較し、ソース照合では宣言のスコープとそのスコープ内の番号を比較する。共有する本体の外から継承する名前は固定し、内側の同名宣言の相関関係は保つ。整列なしの `RETURN` では変数だけの射影も、末尾整列では明示的な射影別名だけを使うキーも対象とする。2 MiBちょうどで、マップ付き略記33,463分岐、インライン条件付き略記21,848分岐、内側から外側を参照する形13,924分岐、明示的な別名で整列する形15,326分岐、区切り付き変数をそのまま射影する形16,644分岐、相関宣言とノード・辺の改名を組み合わせる形9,396分岐が、いずれも拡張フラグなしで最後の分岐の `8` を返した。端点と揮発性 RLS、短絡、到達時の `22012`・`22G04`、空入力の静的な `42000`、両 API の1バイト超過拒否、直接 SQL の既存上限を確認した。

この段階のソースをマウントして PostgreSQL 18.7 上の SQL 27件、分離22件、TAP 90件と前段の境界照合が通過した。2 GiBで境界照合のピークは753,729,536バイト、全体でも OOM kill はなかった。当時は、改名に伴って暗黙の射影名で整列する形（53,173バイト）、`RETURN *`（44,549バイト）、連続する `MATCH`（63,573バイト）が、32分岐では通るが520分岐では拡張フラグなしの `54000` になった（`pg18-iso-exists-scoped-rename-bare-final.log`）。

その後、暗黙の射影名での末尾整列、継承列を除く `RETURN *`、固定長の `MATCH`／`OPTIONAL MATCH` の連鎖にもローカル名の計画共有を広げた。入れ子には現在の句までの宣言だけを渡し、`*` の列順が改名で変わっても整列キーは同じ束縛を参照する。以前失敗した520分岐の3形式と、2 MiBちょうどの8形式（暗黙名整列19,120分岐、明示・暗黙の区切り付き名の整列10,059、`*` 23,289、相関付き整列 `*` 15,217、連続 `MATCH` 16,223、`OPTIONAL MATCH` 併用10,874、連続 `MATCH` と整列 `*` 12,803、最初の句に入れ子と整列 `*` 11,888）が、拡張フラグなしで `8` を返した。後続名・未射影キーと継承列だけの `*` の静的エラー、到達時の `22012`、短絡、端点 RLS と到達ごとの揮発性 RLS、両 API の1バイト超過拒否、直接 SQL の既存上限を確認した。PostgreSQL 18.7 上で SQL 27件、分離22件、TAP 90件と前段の境界照合、Lean が通過した。2 GiBで境界照合のピークは769,241,088バイト、全体のピークは1,475,174,400バイトで OOM kill はなかった。異なるプロパティ名（43,617バイト）と異なる明示的な射影別名（57,029バイト）では、32分岐は通るが520分岐で拡張フラグなしの `54000` となる。一般の手続きと ISO 最低適合全体は未完了（`pg18-iso-exists-scoped-sort-star-chain-{verified,lean}.log`）。

明示的な射影別名は、構文解析時に重複を検査したうえで、末尾整列の参照先を列番号で照合する。単純な句の `WHERE` 比較・NULL 判定と直接射影では、ローカルなプロパティのキーを出現ごとに渡す。以前失敗した520分岐のプロパティ名（43,617バイト）と射影別名（57,029バイト）の両方が、拡張フラグなしで `8` を返した。2 MiBちょうどで、別名だけを変える整列18,429分岐、区切り付き名を混ぜる整列10,823分岐、入れ子で整列しない別名11,573分岐、単純比較のキー24,232分岐、区切り付きキーの NULL 判定12,571分岐、入れ子でキーとラベル・リテラルを変える11,211分岐、直接射影のキーと整列別名12,858分岐も同じ結果だった。未射影キー・重複別名と空入力の静的 `42000`、欠落キーと到達時の `22G04`、短絡、JSONB 互換グラフ、端点・揮発性 RLS、両 API の1バイト超過拒否、直接 SQL の既存上限を確認した。計算式 `RETURN q.propN + 1 AS val` は32分岐で通るが、520分岐・51,417バイトで拡張フラグなしの `54000` になる。一般の手続きと ISO 最低適合全体は未完了（`pg18-iso-exists-alias-property-final.log`）。

§24.5.2 の点検表に、開放要素参照の共通型（`IW019`）と格納代入の適用境界を追記した。212の照合では、任意照合の NULL を含む同種参照の `CASE`／`COALESCE` が選択した参照とプロパティ値を返し、ノードと辺の混在を空入力でも `42000` と状態説明で拒否した。型付き SQL 投入は §22.10 の GQL 格納代入ではなく、`gql.request` の `INSERT` は `0A000`（`pg18-iso-write-flags-212-choice-oracle.log`）。最低適合全体と最も特定的な静的値型・動的型補正の `IW021` は引き続き未完了。

§24.5.2 の点検表に、要求 API のプリンシパル、ホームスキーマ・グラフ、実効ロールの権限とトランザクション境界を追記した。PostgreSQL 18.7 上で、既定の `READ COMMITTED`、明示的な `SERIALIZABLE` でのカタログ要求のロールバック、SQL のコミットと暗黙トランザクション、DB 固有のホームグラフ設定と実効ロールの分離を確認した。点検表全体は未完了。

同じ点検表に `IL009`、`IL020`、`IW015`、`IW016`、`IV015` を追記した。空文字列同士の連結（リテラルと型付きパラメーター）、ルート直下のグラフ名と存在しないディレクトリの拒否、引用符付き認可名と実効ロールの分離を確認した。

`gql.request` は、グラフの作成に必要な DB の `CREATE` 権限、削除・置き換えに必要な格納スキーマの所有権、読取りに必要なスキーマの `USAGE` と格納表の `SELECT` 権限が不足する場合に `42000` を返す（§4.2.4.2、§4.7.3）。`DETAIL` に状態説明を添え、必要な権限の案内は `HINT` に載せる。実効ロールによる検査・RLS は維持し、直接 SQL API と SQL 関数の `EXECUTE` 権限不足は従来どおり `42501`。
`gql.request` で新規作成・置換する開放グラフは、無向辺と必須プロパティ型を保持する `native-typed-v3` 形式を使う（§4.3、§12.4）。`pg_gql.typed_open_graphs` は直接の `gql.execute_ddl` にだけ適用し、有効時は引き続き `native-typed-v2` を使う。既存のグラフは形式を変更せず読める。型付きグラフのデータ投入は引き続き SQL を使う。

型付き開放グラフで対応する論理演算・文字列演算・切り出し長は、動的な値の型が合わなければ `22G03`（Cor. 1:2026 訂正後の §4.14.4）を返す。`gql.request` では型付きの算術演算も含め、これらのエラーに状態説明を添える（§4.9.2）。比較不能の `22G04`、NULL の伝播、条件式の遅延評価と直接 SQL の診断は変更しない。
`gql.request` の固定長読取りでは、既定の JSONB グラフにもこれらと算術オペランドの実行時の型検査を適用する。明示的な `CAST` と直接 SQL API の診断は変更しない。
同じオペランドの不適合が静的に判明する場合は、空の入力や未選択の条件分岐でも `gql.request` は `42000`、直接 SQL API は `42804` を返す（§4.7.3）。
固定長のアンビエント要求では、静的に判明する単一要素の参照を `WHERE`、真理値検査、算術演算、文字列演算、`SUM`／`AVG` などのスカラーオペランドに使うと、同じく `42000` を返す（§20.9、§20.20–§20.24）。参照の NULL 検査と直接 SQL の診断は維持した。
スカラー比較（`WHERE` 内の直接のプロパティ `CAST` を含む）、`CASE`／`COALESCE` の結果型、単純 `CASE`／`NULLIF` 内部の比較でも、静的に判明する不適合は `gql.request` で `42000`。要求内の対応済みのスカラー比較、型付きプロパティパターン、整列、重複除去（`COUNT(DISTINCT ...)` を含む）、`MIN`／`MAX` で値が実行時に比較不能なら `22G04` の `DETAIL` に状態説明を添える。直接 SQL の診断は変更しない。

要求の対応済みの静的な型違反（数値・真偽値・文字列の演算、`SUM`／`AVG`、条件式の結果型、異種参照や参照とスカラーの混在）にも `42000` の状態説明を添える。直接 SQL の型違反と未対応機能の診断は変更しない。
要求内の正確数・`FLOAT`・混合・型付き動的プロパティのゼロ除算 `22012` と、作業グラフの欠落、変数の未定義・スコープ違反、共有する束縛の不適合、空の `RETURN *` に対する既存の注釈エラー `42000` にも状態説明を添える。直接 SQL の診断、NULL の伝播、条件分岐の遅延評価、RLS は維持した。
要求内の正確数の二項演算では、精度の超過、積の位取りの超過、非ゼロの商がゼロに丸められる場合も `22003` の状態説明を添える。型付き動的プロパティを含み、直接 SQL の診断は変えない。
要求内の `INTEGER`／`BIGINT` の最小値の符号反転にも `22003` の状態説明を添える。型付き動的 `INTEGER` プロパティに適用し、型の幅、NULL、直接 SQL、明示的な型変換の診断は維持する。
要求内の `FLOAT` スカラー算術では、非ゼロの結果の絶対値が `2^-1074` 未満なら、最小の非正規化数へ丸められる場合も `22003`（§20.21、`IL023`）。正確数との混合演算と型付き動的プロパティにも適用する。乗除算に加え、`FLOAT` 同士の加減算のオーバーフローや、混合加減算の結果を binary64 に変換する際の範囲エラーにも状態説明を添える。範囲内の丸め、符号付きゼロ、直接 SQL・明示的な型変換・集合関数の診断は変えない。

要求内の対応済みの数値式では、単純包含される数値一次式を一度だけ評価し、NULL ならその式の演算を行わない（§20.21）。`1 / 0 * NULL` と `1 / 0 + NULL` は NULL。括弧内と二項加減算の左側は別の数値式として扱い、`(1 / 0) * NULL` と `NULL + 1 / 0` は `22012` のまま。直接 SQL、条件式の遅延評価、除外した NULL の警告は維持する。
要求内の文字列演算では、連結・正規化・大小文字変換の結果長の超過（`22001`）と、負の切り出し長（`22011`）にも状態説明を添える（§4.9.2）。U+0000 を保持する形式を含み、直接 SQL の診断は変えない。

要求の `LEFT`／`RIGHT` と2項の `||` は、別のオペランドが NULL でも式自体の評価を省かない（§20.23～§20.24）。通常の文字列、U+0000 を含む文字列、入れ子の `EXISTS` が対象。NULL 判定後の負の長さ検査、未選択の条件分岐、直接 SQL の評価は従来どおり。

要求のスカラー比較も、NULL で未知になる前に両辺の式を評価する（§19.3）。真偽値、文字列、`FLOAT` の両辺と混在比較を含め、ゼロ除算は `22012` と状態説明を返す。直接 SQL は変更しない。状態説明は英語のみで追記せず、GQL の診断レコードを公開しない選択を記録した（`ID016`、`ID017`、`IV016`）。
カタログ要求のグラフ重複作成と存在しないグラフの削除（`42000`）にも状態説明を添える。権限の検査順、カタログ文の原子性、トリガー内を含めた直接 SQL の診断は変えない。
型付き開放グラフの固定長要求では、`CASE`／`COALESCE` に動的プロパティが含まれても、既知のスカラー型が衝突する結果候補は `42000`（§20.7、§22.18～§22.19）。空入力や入れ子の未選択分岐も検査する。有効な分岐の遅延評価と直接 SQL の動作は維持した。
`SUM`／`AVG` の引数の数値型を静的に確定できない場合も `gql.request` は `42000`（§20.9、§4.7.3）。直接 SQL の `42804` と他の集約関数の診断は変更しない。
固定長のアンビエント読取りでは、ノード参照とエッジ参照が静的に判明するオペランド間の等値・大小比較にも `42000` を返す（§4.4.4、§22.13～§22.14）。スカラー式内の単純 `CASE`／`NULLIF` による暗黙の比較も含む。同種の比較と直接 SQL の診断は維持した。
同じ範囲で、単一要素の参照と真偽値・文字列・数値の比較も、型が静的に分かれば `42000` を返す。両方のオペランド順、単純 `CASE` の候補リスト、プロパティアクセスの内側の `NULLIF`、相関 `EXISTS` を含む。動的プロパティの実際の種別や未対応の複合結果の型は推論しない。
固定長のアンビエント要求では、プロパティの参照元が真偽値・文字列・数値と静的に判明すると、空入力や入れ子の未選択分岐でも `42000` を返す（§20.11）。動的な参照元の扱いと直接 SQL の診断は維持した。
固定長のアンビエント要求の射影と、対応するプロパティ参照・比較では、`CASE`／`COALESCE` の結果候補を静的に検査し、ノードと辺、または要素と組み込みスカラーを組み合わせると `42000`（§22.19）。同種の参照を返す式は型なし `NULL` も受け取り、像の射影と同一性による順序付けを維持する。

同じ型付き開放グラフの固定長読取りで単項 `+`／`-` と二項 `+`／`-`／`*`／`/` を使える（§20.21）。単項演算は数値の種別と NULL を保持し、負号はゼロの符号を反転する。二項演算は正確数同士なら `numeric`、実行時に `FLOAT` を含むなら binary64 の結果を返す。固定長読取りの比較、プロパティマップ、条件式、重複除去、順序付け、`COUNT`／`MIN`／`MAX` でも結果を使える。格納形式は変更せず、動的な数値の結果は `gql.unpack_numeric_scalar` で取り出す。

§20.3 のページ件数は小数桁数が0の正確数 `bigint`（`ID062`）。`LIMIT`／`OFFSET`／`SKIP` の束縛済み NULL は `22004`、小数桁数が0の負数は `22G02`、型・桁数・上限の違反は `22G03`。数学上は整数の `1.0` や型付き `FLOAT` の `1` も受理しない。

固定長・非選択の既定の読取りでは、`RETURN DISTINCT` が JSONB または型付きオープンプロパティの各結果列を検査し、比較不能なスカラー値に `22G04` を返す（§14.11、§22.12）。先行キーの差や途中の NULL で後続列の不一致を見逃さない。固定長 `MATCH` の連鎖と `EXISTS` 内、末尾 `LIMIT 0` にも適用する。比較可能な JSON コンテナー、INTEGER と FLOAT の同値、要素の同一性と明示的な結果順は維持する。一般の構成値の比較は対象外。

同じ既定の読取り範囲の `COUNT(DISTINCT ...)` は JSONB スカラーをグループ内で比較し、数値と文字列などの比較不能な組み合わせに `22G04` を返す（§20.9）。末尾 `LIMIT 0` と固定長の `EXISTS` でもエラーを保持する。`COUNT(ALL ...)` や比較可能な重複値、NULL 除外の動作は維持する。

同じ範囲の `MIN`／`MAX` は、直接プロパティに加え、対応済みの条件式と JSONB パラメーターも既存の動的スカラー比較で評価する（§20.9）。結果は入力の SQL 型を保つ。比較不能な値には入れ子の `EXISTS` と末尾 `LIMIT 0` でも `22G04` を返す。一般の宣言型の結合やコンテナーの最小・最大は対象外。

明示的な `RETURN` リストと非選択・固定長の最上位の `RETURN *` の末尾 `ORDER BY` では、二重引用符付きの単独キーを復号後の出力名と完全一致で対応づける。結果列を参照する場合は Flagger も `GQ14` と判定しない。単引用符や一致しない名前、複合キーは従来どおり式として扱う。

非選択・固定長の `RETURN` では、別名がない二重引用符付きの単独項目を可視の `MATCH` 束縛と照合する。完全一致なら要素または経路を射影し、暗黙の別名を使う（§14.11）。結果リストや句の `WHERE` 内の固定長 `EXISTS` が継承した名前も対象。後続の句で宣言する名前、`AS` を明記した文字列、束縛に一致しない裸の文字列の扱いは変えない。

非選択・固定長の句の `WHERE` とインライン条件では、対応済みの `CAST` を指定したプロパティと、型変換なしまたは別の数値型を指定したプロパティを、SQL 型ではなく値で比較する（§19.3）。実行時に比較不能な値は、末尾 `LIMIT 0` でも `22G04` を返す。

短い論理グラフ名が通常の SQL スキーマと重なる場合にも、GQL DDL は管理別名に格納する。元の SQL スキーマを改名・削除しても既存のグラフは同じ別名に解決し、SQL の `gql.create_graph` で同じ論理名を二重に作成することはできない。

[文字列のスカラー式](docs/phase_2a_query_ja.md#照合行に対するスカラー式)では、Unicode 16.0 の4正規形の変換と判定、文字数、既定の `TRIM`、`UPPER`／`LOWER`、`LEFT`／`RIGHT` に対応。§20.24 の非負の小数長は、`gql.request` では指定長以内の文字位置までを返す。U+0000 を保持するフレームも対象。負数の `22011`、NULL、文字数での上限、直接 SQL の範囲内の小数長の拒否は変えない。UTF-8 の型付き文字列と複合式の文字列の大小比較は `UCS_BASIC`（空白の補完・暗黙の正規化なし）。区切りなし識別子は Unicode 16.0 の XID 文字を受け付け、GQL 内部名は127文字まで扱う。標準名には復号後の文字列をそのまま使う（IW023）。名前付きグラフ型とその SQL スキーマ修飾子の63バイト上限は残る。

一般パラメーターの `$` に続く名前、ノード・エッジ型名、束縛変数や別名は区切り付き表記に対応。一般パラメーター名は数字などの後続文字でも始められる。Cor. 1:2026 を反映した予約語検査は Unicode の大文字変換を使う。予約語を名前として使うには区切る。UTF-8 の名前は §21.3 の禁止文字をエスケープしても使えない。区切りなしの名前に混入した `XID_Continue` の書式制御文字も `42601` となり、`gql.parameter[]` のキーにも同じ文字集合の制約を適用する。IW014 は見た目の類似を判定しない方針とし、外見だけでは `42004` を返さない。

[`make test-unicode`](docs/development_ja.md#コマンド) は、公式 Unicode 16.0 データから XID テーブルの一致と4正規形の変換・判定を再検証する。U+0000 を含む型付きグラフの `gql.request`、コーパス Part 1 にない割り当て済みスカラー値、および区切りなし別名の先頭・後続の XID 境界7,432件も対象。PostgreSQL 18.7 の既存イメージ `pggql-dev:pg18-iso-like-flags-169` で全件を確認済み（実装変更なし）。
[`make test-uca`](docs/development_ja.md#コマンド) は、PostgreSQL 18.7 Trixie の ICU 76.1 で `gql.uca_compare` の CLDR 46 ルート照合を検証する。NFD を明示的に適用すると順序204,518件と正準等価性59,895件が一致する。Unicode 15.0 の Bookworm ICU 72.1 では `0A000`。既定の `UCS_BASIC` と名前解決は変更しておらず、CLDR ルート照合は GQL `UNICODE`（DUCET）ではない。

どの Unicode 正規形にも属さない UTF-8 文字列で、対応済みの比較・文字数・空白除去・切り出し・大文字小文字変換が、入力を先に正規化しないことを確認した（IA003）。U+0000 を保持する形式でも同じ。明示的な正規化・判定と連結の規則（IW017）は別。

§24.2 の Unicode 16.0.0 に同期する版は UTS #10 第51版、UAX #15 第56版、UAX #31 第41版。§4.16.3.2 と §22.16 で認められた既定照合 `UCS_BASIC` と、UTS #10 の根拠となる明示的な CLDR 46 ルート比較を分けて記録する。183 の `make test-uca` は、3レベルの重みと固定コーパスに加え、既定が ICU の DB でも GQL の述語、並べ替え、`DISTINCT`、極値がコードポイント順になることを確認した。これは DUCET や §24.2 全体の適合表明ではない。

`pggql-dev:pg18-iso-unicode-reference-179`（PostgreSQL 18.7 Trixie、ICU 76.1）で現行の SQL 27件、分離22件、TAP 87件、Lean の照合と、正規化・XID・CLDR 46 ルート照合の各コーパスを同じビルドで確認した。ICU の既定順序が `a`、`Z` になるデータベースでも、対応する要求の静的な `text` キーは `RETURN` 前、`MATCH` の間、末尾で `Z`、`a` の順になる。これは `UCS_BASIC` の証拠であり、GQL `UNICODE`（DUCET）または §24.2 の全面適合を示すものではない。

§21.3 の字句境界を実行と Flagger で共通に検査し、`1AS n` や `$"p"AS n` を要求では `42000`、直接 SQL・Flagger では `42601` とする。Unicode 空白とブロックコメントは区切りとして使え、引用文字列とキーワードの間には不要。完全形の辺の `-[`、`<-[`、`]-`、`]->` は単一トークンとして扱い、照合・挿入・グラフ型定義で途中の区切りを拒否する。符号なし整数トークンは `IL010` として最大131,072桁を認め、先頭のゼロを含めて数える（`_` と基数の接頭辞を除く）。超過は要求で `42000`、直接 SQL・Flagger で `54000`。小数・指数表記と用途ごとの値域は別に扱う。

§21.3 の識別子上限は復号後の127文字。超過時は読取り・カタログ要求で状態説明付きの `42000`、直接 SQL・Flagger で `42622`。二重引用符を文字列として使う位置では識別子の上限を適用しない。

カタログ要求では、グラフ型が必要な位置や最後の句の後に不正な区切り記号がある場合も、状態説明付きの `42000`。直接 SQL の診断は維持し、エラーが見つかった要求の先行句は実行しない。

要求の正確な小数リテラルを `numeric` の精度・位取りで表せない場合、未選択の条件分岐でも `22003` に状態説明を添える。直接 SQL の診断は変更しない。

§21.2 の接尾辞なし指数リテラルは、丸め前の値が binary64 の有限範囲を超えれば `22003` とする。絶対値が最大有限値に丸められる場合に限り、十進表記を正確な上限と比較する。範囲内の値、非正規化数、符号付きゼロは従来どおり。

比較演算子の位置では `x<-2` を `x < -2` と読み、照合パターンの `<-` は入向きの辺のまま。`RETURN`、単純 `CASE`、句とインラインの `WHERE`、Flagger がこの構文を共有する。括弧なしで同じ数値因子に単項符号を重ねると `42601`（§20.21）。`-(-2)` は有効。

§20.20 に従い、同じ論理因子に前置 `NOT` や真理値判定を重ねる場合、または `NOT` を含む式を比較のオペランドにする場合は括弧を要求する。`RETURN`、句とインラインの `WHERE`、入れ子の `EXISTS`、Flagger で構文違反を `42601` とし、真理値判定が前置 `NOT` より先に評価される規則は維持する。

§16.8 のラベル式では、ノード・エッジの照合パターンやラベル判定の `!!Label` を実行器・Flagger とも `42601` とする。`!(!Label)` と、括弧と否定を合わせた32段までの入れ子は引き続き使える。

§19.3 の比較を括弧なしで連鎖させると、二つ目の比較演算子で `42601` となる。`(a < b) = TRUE` と `a < b IS TRUE` は有効。§19.5 の NULL 判定では既存の `a + b IS NULL` なども引き続き実行できるが、Flagger は値式のプライマリではない入力を `IS` の位置に `PGGQL_NULL_TEST_EXPRESSION` として報告する。`ELEMENTS` 自体には §20.16 の二つの機能 ID `GF04` と `GV50` を報告する。

`TRUE = EXISTS { ... }` のような括弧のない述語を比較のオペランドにする既存構文では、実行結果を変えず、述語の先頭に `PGGQL_COMPARISON_PREDICATE_OPERAND` を報告する。括弧で囲んだ述語や、真理値判定に直接使う述語は対象外。

§22.13 の経路比較では、グラフパターンの条件で直接比較する二つの名前がともに見えている経路変数なら、演算子の位置に `GA09` を報告する。対応する部分経路や `EXISTS` の継承経路を含み、経路の長さ、要素の比較、NULL 判定、後続の `MATCH` で初めて宣言する経路は除く。

§20.9 に従い、集合関数の引数に明示的なクエリ本体を含めると、実行器・Flagger とも `42601`。グラフパターンを直接取る `EXISTS` は引数に使え、既定の `RETURN` では照合行ごとの単位表で評価する。

§20.7 の単純 `CASE` の照合対象や暗黙の等値比較のオペランドが値式のプライマリでない場合、実行は維持し、Flagger で式の先頭に `PGGQL_SIMPLE_CASE_EXPRESSION` を報告する。`WHEN = CHAR_LENGTH(...)` のような明示比較や検索 `CASE` の条件は対象外。

**長期目標は pggql 自身の実装全体の形式検証。** MGQL は採用せず、規格本文と適用訂正票から直接 [Lean 参照モデル](formal/README.md)を拡張する。モデルの証明、`make test-formal-engine` による実装との照合、本番コードの契約の検証を分け、未検証の範囲と PostgreSQL 側への前提を記録する。この目標は Phase 2 の完了条件にはしない。

[照合行のスカラー式](docs/phase_2a_query_ja.md#照合行に対するスカラー式)は、読取りの `RETURN`、集約の引数、グループ化・順序キー（固定長の照合句の間も含む）で利用できる。[固定長の `WHERE` とインライン条件](docs/phase_2a_query_ja.md#固定長-match-の-where-での複合比較)は、非選択の読取りに限り、単独・連鎖ともに明示的な型変換、型変換なしの大小比較、複合式の比較、NULL 判定、論理値式の直接指定、`IS [NOT] TRUE`／`FALSE`／`UNKNOWN` に対応。実行時の大小比較は `FALSE < TRUE` とし、比較不能な非 NULL 値には `22G04` を返す。段階評価する条件は可視の構造候補だけを評価し、インライン条件、句の `WHERE`、任意照合の補完の順に適用する。真理値判定は読取り結果や対応済みのソートキーでも使えるが、選択・量化パスや書込みでの一般化、静的型付け、数値型の昇格は未完了。

[数値リテラル](docs/phase_2g_property_types_ja.md#型と比較)は接尾辞なしの指数表記を有限の binary64 として扱う。型付き `FLOAT` を含む算術も binary64 とし、JSONB への保存時は表示精度に依存しない十進表現に変換する。複合比較、固定長の読取り、単純 `CASE`、`NULLIF` では、型付き `FLOAT` と正確数をそれぞれの実際の値で比較する。段階評価する等値・不等値ではスカラーの型が比較不能なら `22G04` を返し、可視の構造候補だけを評価する。従来の単純な等値条件など他の文脈、`CASE` などの結果型の決定、保存時の型の保持は未完了。オープングラフでは `-0e0` と整数の `0` が同じ JSONB 数値になり、`FLOAT` にキャストして読み戻しても負のゼロは復元できない。

非選択の固定長読取りでは、型変換なしのプロパティとリテラル・パラメーター・別の型変換なしのプロパティとの直接の `=`／`<>` にも比較可能性の検査を適用する。選択付き・量化パスや書込みの従来の比較は未変更。

文字列は復号したリテラル、参照した文字列パラメーター、評価したプロパティ値、GQL のプロパティ代入、`NORMALIZE`／`UPPER`／`LOWER`／`||` の正規化後の結果に131,072文字上限を適用する。代入時は入れ子になった JSONB 内の文字列も検証する。`NORMALIZE` は空白だけの超過でも `22001`、`UPPER`／`LOWER`／`||` は超過が U+0020 だけなら切り捨てる。最大長のエスケープ付きリテラルを許すためクエリ上限を2 MiBとし、DDL の64 KiB、パラメーターの1 MiBは維持した。従来の型変換なしの照合条件や SQL ストレージ API、要素全体の SQL 複合値は長さ検査の対象外。

[固定長パターンの `EXISTS`](docs/phase_2a_query_ja.md#固定長パターンの-exists) は、非選択・固定長の読取り句の `WHERE` と `RETURN` の射影で、パターンまたは照合ブロックを受け付ける。単独の `RETURN` でも使え、射影での存在判定は入力のページング後に行う。可視な内側の照合だけが成立に寄与し、共有変数は同じ要素または同じパス全体を指す必要がある。外側の行を増やさず、共有変数の NULL は再束縛しない。内側の条件は、外側にしかない単一要素変数や名前付きパスも参照できる。比較や `CASE` の内部でも使え、選ばれなかった `CASE` の分岐は評価しない。他の式の文脈と一般の入れ子クエリは未完了。

単一の固定長 `EXISTS` パターンで、内側だけの部分パス名と同位置のノード別名を使える。主変数・別名のいずれでも、共有名は候補の条件評価後にグラフと ID で照合する。任意照合で不成立なら外側の束縛を引き継ぎ、新しい名前だけを NULL にする。入れ子の `RETURN *` は継承した別名を含めない。部分パス名による相関と同位置の別名を含む照合句の連鎖は未対応。

波括弧内の入れ子クエリは、単独または固定長の `MATCH` / `OPTIONAL MATCH` の連鎖に続く明示的な `RETURN` に対応。先頭のページングは継承した束縛だけを参照し、句間のページングは次の照合より先に適用する。単位入力が消えた場合は任意照合の補完行もない。`DISTINCT`・グループ化・末尾のページングを反映した結果表に行が残るかを判定し、末尾のページングで `RETURN` の評価エラーを隠さない。短縮形 `GQ22` は波括弧・丸括弧の両方で `MATCH` / `OPTIONAL MATCH` の連鎖に対応し、ページングには明示的な `RETURN` が必要。`RETURN *` は内側で追加された列だけを返す。さらに内側の `EXISTS` も使用位置で可視な外側の名前を継承する（最大32段）。グラフの選択や一般化した照合は未完了。

非選択・固定長の読取りでは、ノード・辺のインライン述語でも `EXISTS` を使え、`CASE` などの式にも含められる。§19.5 の `IS [NOT] NULL` は単一ノード・辺・パスの有無を判定し、欠けたプロパティやゼロ長パスと区別する。宣言に従うプロパティ型付けは残る。[`gql.flag`](docs/phase_2_features_ja.md#静的-flagger) は既知の拡張構文と一部の任意機能を静的に報告する。処理の選択肢も含めた §24.6 全体の点検は未完了。

§16.3 のプロパティマップを非選択・固定長の読取りに追加。キーと対応するスカラー値の等値条件をすべて満たす候補だけを残す。無名のノード・辺も照合できるが `RETURN *` には現れない。

§20.7 のスカラー `CASE`、`COALESCE`、`NULLIF` では使われない分岐を評価しない。結果候補が数値型または NULL と分かり、`FLOAT` を含む `CASE`／`COALESCE` と、第1引数が `FLOAT` の `NULLIF` は `double precision` を返す。対応する型付きの値は `gql.property_scalar` で保持し、従来の JSONB 結果は変更しない。§22.18 の一般の結果型の結合と、JSONB に格納したプロパティの数値型の保持は未完了。値型述語（§19.6、`GA06`）は任意なので最低適合へ向けた優先対象ではない。

[§14.12 の `SELECT`](docs/phase_2a_query_ja.md#select) は、単位入力、現在・ホーム・名前で指定したグラフでの非選択・固定長 `MATCH`／`OPTIONAL MATCH`、および固定長の副クエリを入力にできる。ホームグラフの関連付けは `ALTER ROLE ... [IN DATABASE ...] SET pg_gql.home_graph` で設定する。入力ごとの ACL と RLS を適用し、要素と経路の照合・射影にはグラフの区別を保つ。副クエリでは出力名と型を外側に渡し、内部のページングは外側の `WHERE` より先に評価する。`EXISTS` は照合中なら入力側、外側の絞り込み・射影中なら外側のグラフを引き継ぐ。`EXISTS` 内の入力副クエリは外側の束縛を参照でき、入れ子の固定長パターンは同名のノード・辺・経路をグラフと ID で照合する。`SELECT WHERE` は任意照合の NULL 補完後、`HAVING` は対応する集約値とグループ化済みの値を求めた後に適用する。名前付き部分経路による相関と集約を含む一般の式は未対応。グラフパターンの `YIELD`（`GQ19`）は任意。

グラフ指定付き副クエリの先頭ページングは照合より前に入力行へ適用する。入れ子の `SELECT *` で名前付き束縛がなければ列数0の行を保持し、`DISTINCT` は入力が空でないときに1行を残す。SQL の列定義リストには列数0を指定できないため、外側の `SELECT` や `EXISTS` から利用する。修飾のないグラフ名が入力の束縛名と衝突すればグラフ変数参照として扱い、未対応エラーを返す。静的 Flagger には経路選択と集約・ソートの一部の任意機能、および旧来の経路接頭辞と、別名を欠く `RETURN` 式などの検出を追加した。

§14.3 の波括弧で囲む読取りクエリは、最上位、`EXISTS`、グラフ指定付き副クエリで現在のグラフと継承した束縛を保持する。`SELECT` は §14.3 の `GQ01` 対象で、照合ブロックの直接指定（単一 `MATCH` を含む）は `GQ22`。いずれも `gql.flag` が報告する。述語を含む `EXISTS` 短縮形は `RETURN TRUE` を補って照合を最後まで評価し、先に一致が見つかっても後続候補のエラーを隠さない。

`gql.query(NULL, ...)` は初期グラフを設定せず、グラフを使わない `RETURN` を単位入力で実行する。現在のグラフに対するグラフパターンや明示的な `CURRENT_GRAPH` は、入れ子のクエリでも `42000` を返す（§4.5.2、§16.4）。別のグラフを指定した `SELECT` 入力の権限検査と、書込みのグラフ指定要件は維持した。

[§20.9 の基本集約](docs/phase_2a_query_ja.md#グループ化と集約)は、正確数リテラルをキャストなしで受け付ける。`MIN`／`MAX` は論理値と型付き文字列に対応し、それぞれ `FALSE < TRUE` と UTF-8 の `UCS_BASIC` で比較する。通常のリテラル射影の SQL 型は変更しない。縦方向の集合関数は NULL の除外ごとに `01G11` を発行し、最上位の末尾ページングや固定長の `EXISTS` でも警告を保持する。動的プロパティの `SUM`／`AVG`、集約を含む一般の式、入れ子のフォーカス付きクエリを含む診断の全範囲の点検は残る。

集合関数の引数では、型が判明する `CASE`・`COALESCE`・`NULLIF` をキャストなしで使える。`UNKNOWN` は型なしの `NULL` と異なり真偽値型を持つため、`MIN(UNKNOWN)` も真偽値型の NULL を返す。`01G11` の検査には、グループを1件だけ返す末尾ページと、RLS による不可視行を含むケースを追加した。

縦方向の `MIN(NULL)` と `MAX(DISTINCT NULLIF(NULL, 1))` は型なしの NULL を受け付け、`jsonb` 列に SQL NULL を返す。引数を先に評価し、NULL を除外するごとに `01G11` を報告する。`SUM` と `AVG` の数値型要件は維持した。

`FLOAT` の `SUM`／`AVG` は、縦・横いずれの集約でも binary64 入力を正確数として合計し、途中の桁あふれや相殺による丸めを避ける。`SUM` は最終結果を binary64 の有限範囲と比較し、範囲外なら丸める前に `22003` を返す。`AVG` は正確な合計と残った非 NULL 値の個数の商を、一度だけ最近接・偶数丸めで binary64 に変換する。非ゼロの平均がゼロに丸まる場合は `22003`（§20.9、`ID097`）。

`gql.request` は、`SUM` の正確数または binary64 の最終結果が宣言型の範囲を超えた場合と、`AVG` の非ゼロの真値がゼロに丸まる場合に `22003` の状態説明を添える（§4.9.2、§20.9）。正確な加算、丸め、`DISTINCT`、NULL の除外、引数の型変換エラーと直接 SQL の診断は維持する。

`numeric` の `AVG` は単位作業表、グループ化、横方向のいずれでも、小数点以下16,383桁まで入力の位取りを維持する。合計が `numeric` の範囲を超えても平均を計算する。直接 SQL は通常の位取りでの従来の表現を維持する。`01G11` は従来どおり発行し、桁数の上限で非ゼロの結果がゼロに丸まる場合は `22003` を返す（§20.9、`ID096`）。

要求内の正確数の `AVG` は、引数の宣言上の位取りに19桁を加えた値を使う。上限は16,383桁で、それより狭い位取りが分からない正確数の型にも上限を使う。整数部は131,072桁まで。位取りは実行時の値に依存せず、条件式の型決定にも使う。単独 `RETURN` の未選択分岐にある単位表の集約引数を先行評価しない。選択された引数のエラーは末尾 `LIMIT 0` でも発生する。直接 SQL と `FLOAT` の平均の規則は変えない。

`off` の非選択・固定長の読取りでは、直接の `MIN(n)`／`MAX(e)` は単一ノード・エッジ参照をそのまま返す。固定長 `EXISTS` でも使え、型付き参照の `RETURN DISTINCT` はグラフ内の ID で重複を除く。`RETURN` のスカラー式でも NULL 判定や同一グラフ・同種の参照との比較に使える。任意照合の NULL は、引数・結果の `DISTINCT` や末尾の `LIMIT 0` があっても、除外のたびに `01G11` を報告する。複数行のグループやその他のスカラー式での参照の集約は未対応。

`RETURN` の明示・暗黙の別名は復号後の名前で重複を検査し、重複を `42701` とする（§4.15.4、§14.11）。別名を欠く式の既存拡張は維持した。

従来のグループ化が無効な固定長 `MATCH` 連鎖では、共有変数の句内候補と入力の束縛を分ける。§16.3 の順序どおり、句内の候補で述語を評価し、共有変数の結合をその後に行う。`OPTIONAL MATCH` の不成立時も入力の束縛を維持し、`RETURN *` に共有変数を重複させない。固定長 `EXISTS` 内の連鎖も対象。

`gql.request` と既定設定の直接 SQL API は、読取りのグループ化しない `RETURN` の集合関数を各入力行の単位表上で評価する（§4.8.2、§14.11、§20.9）。2件の一致なら `COUNT(*)` は `1` を2行返し、一致しなければ0行。固定長・量化の読取り、固定長 `EXISTS`、RLS、`DISTINCT`、末尾ページングに適用する。`pg_gql.legacy_return_grouping = on` は直接 SQL の読取りだけに適用し、`gql.request` の入れ子の `EXISTS` にも影響しない。`GROUP BY ()` は両設定で全体を集約し、`SELECT` と更新は設定の対象外。従来のグループ化が無効な非選択・固定長読取りでは、`SUM(...) + 1` や `CASE ... THEN COUNT(...)` のような集合関数を含む式も使える。選ばれなかった分岐はエラーも警告も発行せず、評価すべき式のエラーや警告は末尾のページで隠さない。明示的グループ化や量化・選択パターンの複合集約式と全体の適合は未完了。

型付きプロパティに向けて、`src/record.c` のコーデックを `gql.property_scalar` に接続した。論理値、符号付き32ビット整数、負のゼロを含む有限の binary64、U+0000 を含む UTF-8 の文字列を格納できる。バイナリ COPY と論理バックアップ・復元で型と値を保持する。UTF-8 データベースでは U+0000 を含む文字列の射影、直接比較、連結、文字数、正規化とその判定、大文字・小文字変換、既定の `TRIM`、`LEFT`・`RIGHT` に対応した。射影した列の `DISTINCT`・`ORDER BY` と、焦点付き `SELECT` の入れ子でも値を保持する。グラフの行と代入は引き続き JSONB を使い、すでに失われた情報は復元できない。

[`gql.query_typed`](docs/phase_2a_query_ja.md#パラメーターと型) は `gql.parameter[]` で4種の必須スカラーを読取りに渡す。`gql.query`／`gql.execute` は JSONB 引数を使う。いずれも、参照するパラメーターが欠落していれば実行前に `42000` を返す（§4.7.3、§22.1）。明示的な NULL は指定済みの値とし、静的 Flagger はパラメーターの値を必要としない。

`gql.property_map` は、名前を厳密な UTF-8 バイト順に整列した無損失のプロパティ集合を格納する。型付きノード `0x41`、辺 `0x32` を追加し、値を二重保存せず通常の列として TOAST・COPY・復元を使う。[`pg_gql.typed_open_graphs = on`](docs/phase_2g_property_types_ja.md#型付き開放グラフ) にすると、GQL DDL で型付き開放グラフを作れる。SQL からロードし、固定長パターンの `RETURN n.p` で `gql.property_scalar` として読める。`COUNT`（`DISTINCT` を含む）、直接の縦方向の `MIN`／`MAX`、最上位の `RETURN DISTINCT`、末尾の別名を使った `ORDER BY` に対応する。最小値・最大値は選んだ値の型と表現を保持し、`DISTINCT` は数値が等しい整数と FLOAT を重複として扱う。

型付き開放グラフの `native-typed-v2`／`native-typed-v3` では、辺の `directed` 列を偽にして SQL から無向辺をロードでき、辺レコード `0x42`／`0x52` と型付きスナップショットが方向を保持する。選別なしの固定長読取りでは `-[e]-` は無向辺にも照合し、有向パターンは除外する。自己ループは1回、異なる端点は許可された並びごとに照合する。それ以前の形式の辺は引き続き有向。量化・選別、型付き GQL 更新、無向辺専用の任意構文は未対応。

新規の型付き開放グラフでは、SQL の挿入・更新・COPY でノードと辺のラベルに識別子の禁止文字と127文字の上限を適用する。ノードのラベル数は0〜16、辺は1（`IL001`）。従来の JSONB グラフのチェックは変更しない。

新規の型付き開放グラフはノード・辺ともにプロパティを最大65,536個とし（`IL002`）、16 MiBのマップ上限とは別に SQL 保存時に検査する。既存のグラフに対する制約の追加や値型の変更は行わない。

型付きプロパティマップでは値の配列の SQL NULL を明示的な NULL 項目として保持する。読取りは欠落と同じく NULL を返すが、明示的な項目は要素スナップショットとプロパティ数に残る。バイナリマップ v2 はこの項目を持つ場合に限り使い、非 NULL マップの v1 表現はそのまま。型付きグラフへの GQL による書込みは未対応。

型付きプロパティを返す `CASE` と `COALESCE` は、結果が NULL に限られる計算式でも選ばれた場合は評価する。選ばれた条件式のゼロ除算は末尾の `LIMIT 0` があっても報告し、選ばれない分岐は評価しない。

固定長の参照比較・射影では、第1引数が型なしの NULL で、第2引数が既知のスカラー型または直接のプロパティ参照なら、`NULLIF` の結果を NULL として扱う。第2引数から参照の型を推定せず、演算の評価は省略しない。

型付きプロパティを比較、真偽値や NULL の判定、文字列関数、単純 `CASE` の照合対象および `NULLIF` の両引数に直接指定できる。`CASE`／`COALESCE`／`NULLIF` は対応する結果型をそのまま返し、選ばれなかった分岐を評価しない。固定長 `EXISTS` 内の直接射影・`DISTINCT`・結果別名による順序付けにも対応。固定長読取りの `RETURN` 前・末尾・`MATCH` 句間では動的プロパティを直接ソートできる。ノード、辺、パスの返却イメージは `gql.typed_*` の複合型で無損失に返し、直接指定した `RETURN DISTINCT` は要素の同一性とメンバーの並びで重複を除く。既存 JSONB 形式は変更せず、動的プロパティの型変換、代入は未対応。

これらの条件式を固定長読取りの縦方向の `COUNT`／`MIN`／`MAX` の引数に指定でき、`DISTINCT` の比較と NULL 除外の警告を維持する。単位表のスカラー式では、極値を `CHAR_LENGTH` などの対応する関数に直接渡せる。

無損失の文字列を両形式の `CASE`、`COALESCE`、`NULLIF`、`CAST(... AS STRING)` に接続した。縦方向の `MIN`・`MAX` は既存の `DISTINCT`、単位表、明示グループ化の規則を適用し、選んだ文字列の型と値を保持する。焦点付き `SELECT` の `HAVING` や固定長の相関 `EXISTS` でも、対応する値は JSONB に変換しない。固定長読取りの単位表では、定数の NULL 式でも、任意照合の不一致で補った行を含めて入力行ごとに `01G11` を報告する。末尾の `LIMIT 0` でも警告を省略しない。

非選択・固定長の既定の読取り `RETURN` は、縦方向の `MIN`／`MAX` にキャストなしで直接渡したスカラープロパティを評価する。型を推測せず、保存済みの数値・文字列・真偽値の比較で選んだ結果を `jsonb` で返す。比較不能な値は `22G04`、NULL の除外は `01G11` を報告する。JSONB にない型や符号の情報は復元しない。

静的 Flagger は、明示的な `RETURN` リストから除外された名前を末尾 `ORDER BY` で参照する場合、複合式や集約の引数も含め、各変数の文字位置で `GA07` を報告する。対応するキーの最外の値式から参照する場合は `GQ16` も報告し、条件式の結果や集約の引数など別の値式を挟む場合は付けない。Flagger 全体の検証は未完了。

非選択・固定長の既定の読取り `RETURN` では、末尾・`RETURN` 前・`MATCH` 間の `ORDER BY` に JSONB の型順ではなく GQL のスカラー比較を使う。文字列は `UCS_BASIC`、比較できない非 NULL の値は `22G04`。後続のページで結果がなくなる場合も比較する。明示的な `NULLS FIRST`／`LAST` は `GA03` として報告する。量化パス、`SELECT`、書込みの順序付けは変更していない。

クエリ先頭の単位表と、候補を選別しない固定長の読取りの `MATCH` 句の間および `RETURN` 前で、`EXISTS` 内も含めページング文を連続して指定できる。各段階は前段階の残存行を処理し、並べ替えのない段階は直前の段階の順序を保つ。単一ノード・辺の変数は `RETURN` 前、`MATCH` 間、相関副クエリの先頭で参照先 ID により並べ替える。

§20.21 の単項符号は、`INTEGER` など型が分かるオペランドの型を保持し、範囲外の結果を `22003` とする。`CASE`、`COALESCE`、`NULLIF` でも途中の SQL 表現でなく結果の型を使い、選ばれなかった分岐は評価しない。正確数の乗算では位取りの合計を保持し、小数部 16,383 桁を超える積は丸めず `22003` とする。要求内の正確数の商は精度132,072桁、位取り1,000桁（`ID067`）。最近接に一度だけ丸め、中間値は絶対値の大きい方へ丸める（`IA011`）。非ゼロの商がゼロに丸まる場合は `22003`。直接 SQL は PostgreSQL の可変位取りを維持する。型付き `FLOAT` と正確数の二項演算はオペランドを先に丸めず、数学的な結果を binary64 へ一度だけ丸める。混合乗除算は正確な整数比から最近接・偶数丸めを行い、丸め境界と非正規化数を扱う。

従来のグループ化が無効な最上位の固定長読取りでは、集約がない場合も `RETURN` と照合の評価を末尾ページで途中終了しない。`LIMIT 0` でも、評価すべき行のエラーを報告する。固定長 `RETURN` の直前や照合句間で `LIMIT` を指定した入力ページも、先行する照合とソートキーを評価してから行を切り詰め、残った行だけを後続の照合・射影に渡す。ページがない固定長照合の連鎖でも、後続の照合が0件になっても先行するスカラー述語を評価する。先頭ページングの診断には点検が残る。

非選択・固定長の読取りでは、`IS [NOT] NULL` で調べるプロパティにも131,072文字の上限（`22001`）を適用する。同一グラフのノード同士、辺同士は `WHERE` やスカラー結果、単純 `CASE` の判定で参照先を比較できる。大小比較にはグラフ内 ID の昇順を使う（IV002）。任意照合で束縛が欠けた場合や、参照を型なしの `NULL` リテラルと比較した場合は未知を返す。右辺が `NULL` の場合も、句とインラインの `WHERE` でスカラー比較の規則を使う。真偽値型の `UNKNOWN` はこの規則の対象外。
比較・NULL 判定と単純 `CASE` の照合では、同一グラフの同種の参照を返す `CASE`、`COALESCE`、`NULLIF` をプロパティの読み出しなしで評価できる。単位表の `MIN`／`MAX` は選んだ分岐でのみ評価する。

既定の非選択・固定長のグループ化なしの `RETURN`（固定長 `EXISTS` 内を含む）は、同種の参照を返す条件式を、JSONB または型付きの既存の要素型で射影する。任意照合の不一致は SQL NULL。条件式を行ごとに一度評価し、`DISTINCT` と末尾の別名ソートは選ばれた要素の ID を使う。空ページでも評価すべき行の `01G11` を保つ。一般の参照型の組合せや、グループ化した条件付き要素の射影は未対応。

固定長の `RETURN` では、集合関数を内包しない同一グラフの同種の参照条件式を `COUNT` の引数にできる。`COUNT(DISTINCT ...)` はプロパティを比較せず参照先で重複を除く。単位表とグループ化の両方に対応し、相関 `EXISTS` の `LIMIT 0` でも `01G11` を保持する。

固定長の読取りでは括弧付きの束縛や同一グラフの同種の参照条件式からプロパティを読める。既定のグループ化なしの `RETURN` では、`MIN(n).name` のような単位表の参照極値も使える。選んだ参照先のキーだけを呼出し元の権限で取得し、欠落は SQL NULL、型付きの値は元の表現で返す。RLS 下で単位表の除外警告を `LIMIT 0` でも保持する。

単位表の `MIN`／`MAX` は、同一グラフの同種の参照を選ぶ `CASE`・`COALESCE`・`NULLIF` も受け付ける。全体像の取得は射影に限り、比較やプロパティ参照には選んだ ID を使う。`DISTINCT`、末尾の別名ソート、相関 `EXISTS` と `LIMIT 0` でも、除外した NULL ごとの `01G11` を保持する。複数行のグループを対象とした参照極値は未対応。

照合のラベル論理積は同じ名前を繰り返せる。`INSERT` で保存するノードのラベル集合は引き続き重複を拒否する。固定長の照合では `(WHERE $enabled)` や `[WHERE -2 < +1]` のような匿名要素の条件も構文解析でき、区切り付きの変数名 `` `WHERE` `` とは区別する。§16.7 は宣言を要求するため、Flagger は匿名条件を `PGGQL_ANONYMOUS_INLINE_WHERE` として報告する。他の束縛を直接参照するインライン条件では `G041` も報告する。どちらも `WHERE` の文字位置を使う。

括弧付き経路の `WHERE` が、その経路外で宣言された要素を参照する場合は `G051` を報告する。`EXISTS` 内の経路条件から外側の要素を直接使う場合と、経路条件内の非選択・固定長のアンビエント `EXISTS` を介して参照する場合も対象。同じグラフパターンに後から現れる宣言は見えるが、後続の `MATCH` の宣言は見えない。局所宣言、経路変数および副クエリの結果別名は対象外。実行は変更しない。

§20.7 に従い、両形式の `CASE` には裸の `NULL` ではない結果式を一つ以上要求する。`UNKNOWN`、`(NULL)`、`CAST(NULL AS FLOAT)` は結果式として使える。§20.21 に従い、単一因子の負号が減算記号に続く場合には、区切りのない `1--2` を拒否する。実行と Flagger は構文規則を共有する。算術のオペランドが真偽値型または文字列型と静的に判明する場合は、選ばれない分岐や入力行がない場合でも `42804`。値に依存するエラーの遅延評価と、動的プロパティの既存動作は維持する。宣言型の検査全般は未完了。

`pg_gql.legacy_return_grouping = on` の場合、明示的にグループ化しない読取りで、射影または末尾の `ORDER BY` の最上位の集合関数が暗黙のグループ化を起こすと、`RETURN` の位置に `PGGQL_LEGACY_RETURN_GROUPING` を1回報告する。量化する辺・繰り返す経路内の宣言からグループ変数を特定し、水平集約と縦方向の集約を区別する。

§20.1 の `GE09` は、対応する `WHERE` 句・入力ソート・書込みの値式・別の集約関数の直接の引数にある集約を、その関数位置に報告する。`RETURN` 射影や末尾ソートの最上位の集約にはこの判定を適用しない。入力ソートには `GQ14` と `GF20` を報告しない。クエリの実行は変更していない。

`CASE`／`COALESCE` は静的に判明する真偽値・数値・文字列の異種結果を、論理式と条件は静的に判明する数値・文字列のオペランドを、それぞれ `42804` として拒否する。空の照合や未評価分岐で型違反を隠さず、型なし JSONB と型付きオープングラフの動的プロパティの扱いは維持する。一般の宣言型の結合は未対応。

文字列演算と正規化判定（単純 `CASE` の `WHEN` を含む）は静的に数値型・真偽値型と分かる文字列オペランドを、`LEFT`／`RIGHT` は静的に数値型でない長さを `42804` として拒否する。U+0000 を保持する形式にも適用し、負の長さなど値に依存するエラーは評価時のまま。

§19.3、§22.13～§22.14 に従い、段階評価する比較は、数値・文字列・真偽値のうち両側の型の系統が異なると静的に分かれば `42804` とする。単純 `CASE` と `NULLIF`、型付き NULL、空の入力、未選択の分岐にも適用する。型なし NULL と正確数・`FLOAT` の混合比較は引き続き扱え、動的な値の比較不能は評価時の `22G04` のまま。

§19.3 と §20.7 に従い、固定長の読取りの `CASE NULL WHEN n …` では、NULL 型の照合対象を各 `WHEN` のノード・辺・スカラーと独立に比較する。通常の比較は未知となり、`WHEN IS NULL` は一致する。NULL を返す計算式も既定の `RETURN` では末尾 `LIMIT 0` より前に評価する。型付き開放グラフの単位表の `MIN`／`MAX` と、入れ子の `EXISTS` でも使用できる。

§20.7 の `NULLIF` は第1引数が NULL 型なら、比較相手が別種の参照や動的なスカラーでも NULL 型のまま。`NULLIF(NULL, edge)` はノードと比較でき、単独射影の SQL 型は辺の像ではなく `jsonb`。同式を参照を返す条件式の分岐に指定しても、比較相手の評価と既定の末尾ページング前の診断は保持する。

静的 Flagger は、件数・量化境界の基数付き整数（`GL01`～`GL03`）と、小数点付きの正確数（`GL04`）を報告する。接尾辞なしの指数表記、整数の桁区切り、パラメーター名・コメント・文字列はこれらの対象外。実装済みの型変換・任意の型・関数に加え、明示的な照合モード、経路変数宣言、経路と辺の量化、括弧付き経路とその宣言・`WHERE` も[検出する](docs/phase_2_features_ja.md#静的-flagger)。ラベル式の `%` は `G074`、`IS [NOT] LABELED` と述語の `:` は `G111`。パターンにラベルを付ける `:` は `G111` ではない。

経路選択接頭辞は通常の経路（`G005`）と `KEEP`（`G007`）を区別し、モードだけの `KEEP` は `G006` とする。明示的なモードと `PATH` / `PATHS`（`G010`～`G014`）、括弧内のモード（`G049`）は入力中の位置でそれぞれ報告し、`KEEP` が複数の経路に適用されても重複させない。従来の接頭辞を変数の前に置く書式は `PGGQL_PATH_PREFIX_BEFORE_VARIABLE` を報告する。

有界・無界の量化子は出現位置で `G060`／`G061` を報告する。完全形の左右いずれかに向く辺と、対応している省略形は `G043`～`G045` とし、必須の完全形3種は報告しない。
辺が直接のノードパターンの代わりに括弧付き経路と隣接するときは、辺の開始位置に `G047` を一度報告する。両端が括弧付きの場合も一度だけ。照合の動作は変更しない。

グラフ DDL の静的 Flagger は `CREATE GRAPH`／`DROP GRAPH` を `GC04`、`ANY` のオープングラフ型を `GG01` として報告する。閉じたグラフ型の指定やグラフ型 DDL は `GG02` と区別する。
クエリとカタログ文の末尾セミコロンは実行時に従来どおり受理し、静的 Flagger はその位置に `PGGQL_TRAILING_SEMICOLON` を報告する。

§14.9 の入力ソートは、非選択・固定長の読取りの先頭、照合句間、`RETURN` の直前で `EXISTS` を直接またはスカラー式の中に指定できる。先頭では作業グラフと継承した名前を使い、照合句間では後続の束縛を参照しない。`RETURN` の後の末尾ソートでの入れ子クエリは引き続き拒否する。

§20.3 の `SESSION_USER` は、呼出し時点の PostgreSQL のセッション認可識別子を `text` で返す（`ID061`）。`SET SESSION AUTHORIZATION` は反映し、`SET ROLE` による実効ロールの変更は反映しない。RLS は従来どおり実効ロールを使う。GQL のセッション・プログラム仕様全体への対応ではない。

§20.23 の文字列連結は、UTF-8 で両方の入力が NFC なら結合境界も正規化し、未正規化の入力があれば表記を保持する（IW017）。上限は131,072文字（IL013）。超過した U+0020 のみ切り捨て（IV023）、他の文字は `22001`。文字列の上限の全境界への適用と、一般の宣言型検査は未完了。

要求内の括弧なしの連結列では、すべての一次式を一度ずつ評価してから連結する（§20.23）。末尾が NULL なら途中の連結で生じる長さエラーは発生しない。括弧内の評価で発生するエラー、左結合の段ごとの NFC 正規化と長さ制限、直接 SQL の挙動は維持する。U+0000 と型付きプロパティを含む式にも適用する。

## 性能改善を再開するとき

**SNB SF1 の IC13（固定端点間の最短距離）。** 過去の同条件3エンジン比較の p95 は pggql 19.222 ms、Apache AGE 148.870 ms、Neo4j 2.769 ms。後の pggql 単独比較では 15.713〜15.747 ms まで短縮したが、最新ビルドの3エンジン比較と書き込み混在時の再計測は未実施。

1. 組み込み索引のみで現行版の SF1 を計測し、遅い入力の双方向 BFS をプロファイルする。入口は [`src/query/shortest.c`](src/query/shortest.c) の `search_bidirectional` / `expand_layer` と、展開 SQL を作る [`src/query/plan.c`](src/query/plan.c)。
2. 端点索引で取得してからラベル不一致で捨てるエッジと、繰り返す端点確認を分けて測る。以前の計測ではここが主なコストだった。フロンティア ID を `ANY` でまとめる案は全クエリの p95 が悪化したため、同じ案をそのまま再試行しない。
3. 同じ入力・索引・設定で現行版と候補を比較する。最短距離だけでなく経路の多重度、可視性、RLS、探索状態の上限を維持する。採用前に SF1 の `KNOWS` 置換と IC6 / IC13 の混在負荷でも、読み取り p95 / p99、書き込み遅延、WAL を確認する。

[SF1 の実行計画](docs/engine_comparison_ja.md#sf1-の-ic6-と-ic13-の実行計画) · [混在負荷の手順](docs/engine_comparison_ja.md#エッジ置換中のsnb読み取り)

## 到達点と残る課題

| 対象 | 到達点 |
| --- | --- |
| SNB SF1 | IC6 の pggql 単独 p95 は 40.985〜41.116 ms。部分カバリング索引は混在時の読み取りを改善したが、約82 MiB の追加容量、約11% の WAL 増加、約50% の書き込み p95 悪化があり、既定にはしていない。IC9 の比較値は索引を使う GQL+SQL アダプターで、ネイティブ GQL の改善ではない。 |
| LSQB SF0.1 | Q1 は有向の固定長鎖を途中で集計する汎用プランを自動選択する。同一グラフの旧版は2回とも30秒で打ち切り、新版の p95 は 512.752 ms。別の3エンジン再計測では pggql / AGE / Neo4j が 534.110 / 5,530.286 / 353.619 ms。全エンジンで 8,773,828 件。Q2 は両端の候補を共有する現行プランを維持。追加の端点バッチ化は混在時の悪化で見送った。 |
| BI 型集計 SF0.1 | 3ホップの選択的な終端を先に処理し、2ホップでは既存の端点索引への探索をまとめる。最新の `forum_replies` の p95 は単独で約229 → 203〜209 ms、混在で約268 → 252〜256 ms。pggql の新旧比較のみで、AGE・Neo4j は未再計測。返信元の確認に伴う一時 I/O は残る。 |

性能の設計原則は、**ラベル名やベンチマークに依存しない選択を既定にし、追加索引やオプトイン設定を極力増やさない**こと。診断用の設定変更と既定性能、pggql 単独の新旧比較と同条件の3エンジン比較は分けて記録する。SNB・LSQB・BI 型集計は検算付きのサブセットで、監査済みスコアではない。

PG19 への移植は保留中。ISO/IEC 39075:2024 初版で照合した `G041`、`G061`、`GQ17`、`GD01` の範囲と残課題は[機能表](docs/phase_2_features_ja.md)を参照。Cor. 1:2026 を含む適合性の最終確認は未完了。規格 PDF はリポジトリに追加しない。
クエリー意味論の形式仕様は [Lean](formal/README.md) を使う。隣接チャンクでは、[TLA+](formal/tla/README.md) で並行更新とスナップショットの抽象モデルを、[CBMC](formal/cbmc/README.md) で varint のバイト列を、[Frama-C WP](formal/frama-c/README.md) で同じ C 実装の書き込み範囲・返却位置・停止性を検証する。

## 別の端末から実行

GitHub の非公開リポジトリへのアクセス権を持つアカウントでクローンする。基準環境は Apple Silicon、macOS 26 以降、Apple Container 1.7.1 以降。ベンチマークには Python 3 も必要。

```sh
git clone git@github.com:rioriost/pggql.git
cd pggql
container system start --enable-kernel-install
make test
```

SF1 を再開するときのコマンド:

```sh
make bench-snb SNB_SUITE=extended SNB_SCALE=1 MEMORY=4g
make image CPUS=4 MEMORY=4g
python3 tools/bench-snb-edge-writes.py pggql-dev:pg18 --scale 1 --mixed --edge-indexes ic6-partial
```

最初は既定の索引構成での3エンジン比較。最後は pggql の混在負荷比較で、追加索引なしのフェーズを現行版の既定性能として読む。部分索引は対照用であり、既定にはならない。

[開発環境とテスト](docs/development_ja.md) · [計測条件と結果（日本語）](docs/engine_comparison_ja.md) · [Benchmarks (English)](docs/engine_comparison_en.md) · [標準対応表と未対応項目](docs/phase_2_features_ja.md)
