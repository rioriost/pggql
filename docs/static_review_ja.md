# リリース候補の静的解析レビュー

対象は [8499477](https://github.com/rioriost/pggql/commit/8499477902f3f3ce83ba32dfe542f81dbab9e28b) の [Security Audit](https://github.com/rioriost/pggql/actions/runs/50446123811) で報告された全60件。
ファイルと行番号は修正前のリポジトリ上の位置を示す。PostgreSQL のヘッダー内で報告されたものは呼び出し元を示す。
同じ原因でも報告位置ごとに記録した。診断件数には同一原因の別経路、内部の不変条件に依存する処理、可読性やコメントへの指摘も含む。

## 修正と検証の範囲

[初回の実装とテストの変更](https://github.com/rioriost/pggql/commit/e1843df2f1317c36bb80c0fcec2108d7cee643fe) では、省略できる入力は専用の分岐に分け、必須入力の欠落は参照前に検出する。
解析対象や検査規則の除外は追加していない。修正途中の Clang 19 で新たに報告された `resolve_union_operand` の入力欠落も同じ変更で検査した。この追加指摘は下の41件には含めていない。

- [問い合わせの回帰 SQL](../test/sql/query_static_review.sql) で集約・比較・別名・経路・要素制約・更新・セッション変更の結果と異常系を検査する。
- [格納処理の回帰 SQL](../test/sql/storage_native.sql) で SQL NULL を含むマップ、空のラベル、行ロック、更新、CLUSTER、VACUUM FULL の結果を検査する。
- [型結合の C テスト](../test/types.c) は [型解決の回帰 SQL](../test/sql/query_type_resolution.sql) から実行する。

SQL で通常生成されない破損した内部計画の全経路を故障注入で再現したわけではない。これらは生成側と使用側の確認および再解析で検査し、対応する正規の入力が通ることを回帰テストで確認する。

[初回の再解析](https://github.com/rioriost/pggql/actions/runs/50450808041) では CodeQL が6件を報告した。
関数への説明が不足していた4件は、関数内の型判断と名前解決の根拠も記載した。
`emit_element_shape` は要素と両端点で共用し、名前付きの型を含む場合にグラフ宣言を一度だけ取得するよう変更した。
[端点のテスト](../test/sql/query_type_flow.sql) に、始点と終点が逆の場合と未定義の終点名も追加した。
新たな指摘は `plan.c:4513` の閉じた共用型の結合結果。
`gql_combine_types` が結合不能を NULL で返すのは静的結合モードに限るが、閉じた共用型でこの前提が崩れた場合も参照前に内部エラーとする。

### 未使用と報告された関数の実行確認

PostgreSQL 18.7 で GCC の `-O0 --coverage` を使い、`query_static_review`、`query_type_flow`、`query_fixed_paths` の同じ3本を修正前後の実装で実行した。
修正前の実装には検査用に修正後の SQL と期待出力を適用した。次の数はこの実行で gcov が記録した呼び出し回数である。

| 関数 | 修正前 | 修正後 |
| --- | ---: | --- |
| `merge_path_node` | 86 | 共有境界の処理を `append_path_node` に統合 |
| `emit_select_having` | 2 | HAVING の条件生成に統合 |
| `emit_element_shape` | 81 | 81（要素47、始点17、終点17） |

## Clang の 41 件

| 修正前の位置 | 検査規則 | 判定と対応 |
| --- | --- | --- |
| `src/native/pg/heapam.c:4227` | `deadcode.DeadStores` | 更新先の空き容量は論理タプルの長さで判定済みで、符号化で長さが増えないことも検査済み。以後使われない長さの再代入を削除した。 |
| `src/native/pg/heapam.c:5618` | `deadcode.DeadStores` | 可視性マップのロック解放を共通の終了処理に移し、解放後のフラグ再代入を削除した。ヒープより先に解放する順序を維持した。 |
| `src/native/pg/heapam_handler.c:932` | `core.NullDereference` | CLUSTER と VACUUM FULL でインデックス走査を選ぶ条件を一度だけ評価する。開始、読み出し、終了で同じ条件を使い、未初期化の走査記述子を渡さない。 |
| `src/native/slot.c:95` | `core.NullDereference` | タプルを所有するスロットで実体が欠落していれば、実体化済みとして戻る前に内部エラーにする。 |
| `src/query/ddl.c:102` | `core.NonNullParamChecker` | グラフ型の作成・削除と名前付きの型を使うグラフ作成では、型名とスキーマ名を検査してから名前解決とロック取得を行う。 |
| `src/query/execute.c:5428` | `core.CallAndMessage` | MATCH を伴わない INSERT では暗黙の入力が1件あっても照合済みタプルはない。端点ロック要求があれば MATCH の行記述子を確認し、不整合な計画での未初期化タプル参照を防ぐ。 |
| `src/query/execute.c:5896` | `core.NonNullParamChecker` | セッションの辞書を検索する際、参照元の名前がなければ文字列長を求める前に停止する。名前付き項目が未登録の場合とは区別した。 |
| `src/query/parse.c:3291` | `core.NullDereference` | 数値リテラルの入力失敗時に、PostgreSQL がエラー詳細を返さなければ内部エラーで停止する。詳細がある場合の範囲外エラーと再送出は維持した。 |
| `src/query/parse.c:13542` | `core.NullDereference` | GROUP BY 別名を遅延判定するとき、対象の SELECT が欠けていれば親スコープの走査前に停止する。最上位の SELECT に親がない場合は引き続き許可する。 |
| `src/query/parse.c:15624` | `core.NullDereference` | 単独の要素制約をノード型、エッジ型に分け、両リストが空なら先頭要素を取得する前に停止する。空のグラフ型を受け付ける処理は別に維持した。 |
| `src/query/plan.c:3414` | `core.NullDereference` | 右辺を省略する存在検査と COUNT は左辺の型判定で完了し、右辺の診断位置を参照しない。 |
| `src/query/plan.c:3419` | `core.NullDereference` | 二項比較だけが左右のグラフと要素種別の一致を検査するよう分岐した。 |
| `src/query/plan.c:6967` | `core.NullDereference` | 結果式を解決する入口で計画の存在を検査し、段階的な集約の解決に引き渡す。 |
| `src/query/plan.c:7156` | `core.NullDereference` | 幅広い結果式のコンパイルと代替評価に同じ必須の計画を使用し、任意扱いの分岐を除去した。 |
| `src/query/plan.c:7441` | `core.NullDereference` | `COUNT(*)` を横方向集約のオペランド解決前に処理し、入力を欠く不正な集約は内部エラーにした。 |
| `src/query/plan.c:7477` | `core.NullDereference` | 入力のない集約を先に処理し、通常の集約で入力の存在を Assert に依存しないようにした。 |
| `src/query/plan.c:8296` | `core.NullDereference` | 計画を省略できるプロパティ出力で、通常の値とマップの型変換に同じ要求モード判定を使用する。 |
| `src/query/plan.c:8453` | `core.uninitialized.Assign` | 反復パスのない入れ子グループと深さの上限超過を拒否し、配列への格納後にのみ再帰処理を開始する。 |
| `src/query/plan.c:11914` | `core.NullDereference` | 必須の式を変換する関数と、比較の右辺に限られるリテラルの生成を分離した。 |
| `src/query/plan.c:13694` | `core.NullDereference` | 反復フレーム、反復パス、部分経路の欠落をリリースビルドでも検出する。 |
| `src/query/plan.c:14183` | `core.NullDereference` | `COUNT(*)` の命令はヘッダーのみを出力して完了する。入力型と SUM の拡幅は引数のある集約でのみ扱う。 |
| `src/query/plan.c:15264` | `core.NullDereference` | パック済み入力がない場合の通常列への切替を関数入口に集約した。従来の下位関数による判定より先に NULL を除外する。 |
| `src/query/plan.c:15457` | `core.NullDereference` | 定数プールの作成は親プランのパラメータを引き継ぐため、プラン欠落時には割り当て前に内部エラーを返す。 |
| `src/query/plan.c:16621` | `core.NullDereference` | 経路述語の左辺は必須、右辺式のみ任意と明示した。左辺がない場合は探索前に内部エラーを返す。 |
| `src/query/plan.c:18601` | `core.NullDereference` | スカラー参照の欠落を引数束縛の入口で検出し、分位点と集約の処理に同じ検査済み参照を渡す。 |
| `src/query/plan.c:21379` | `deadcode.DeadStores` | 全分岐で上書きされる UNION の初期値を削除した。OTHERWISE では左辺を再利用し、使用後に他の分岐と同様に領域を解放する。 |
| `src/query/plan.c:23448` | `core.NullDereference` | 固定長パターンのノード配列と一括探索の始点を使用前に確認し、欠落を内部エラーにした。 |
| `src/query/plan.c:23922` | `core.NullDereference` | 検索 CASE の WHEN 条件と必須スカラー入力の欠落を検出する。省略可能な ELSE の扱いは維持した。 |
| `src/query/plan.c:25594` | `core.UndefinedBinaryOperatorResult` | 積の位取りを決める前に、初項と右辺の存在、演算列の長さ、各因子番号の範囲を確認する。 |
| `src/query/plan.c:29506` | `core.NullDereference` | JSON の真偽値を生成できるか判断する前に式と IS 検査の対象を確認する。対応する入力があるときだけ評価用の構造体を作る。 |
| `src/query/plan.c:30201` | `core.uninitialized.Assign` | INSERT の集約プロパティがない場合は戻る。最初の対象を特定した時点で SQL バッファを初期化し、列数から初期化済みかを推測する処理を除いた。 |
| `src/query/plan.c:32383` | `core.NullDereference` | 外側の束縛を参照する際に、対応表またはその割り当てがなければ束縛番号を含む内部エラーにした。 |
| `src/query/plan.c:33774` | `core.NullDereference` | 同じ MATCH 節内の全パターンに対して節の開始時に確定したモードを使い、節配列の再検索を削除した。 |
| `src/query/plan.c:36087` | `core.CallAndMessage` | ORDER BY の一時バッファ使用判定を実際の書き込み先に統一した。初期化時と使用時で異なる経路を選択できない。 |
| `src/query/property.c:3081` | `core.NullDereference` | EXISTS 用の実行情報が欠けた場合に呼ぶ invalid_boolean_program を C11 の `_Noreturn` と宣言し、異常時は後続のリスト参照に進まない契約を明示した。 |
| `src/query/property.c:3785` | `core.NullDereference` | CASE の入力値がない場合も同じ非復帰関数で不正な式を拒否する。CASE の外から入力値を参照する命令を回帰試験に加えた。 |
| `src/query/shortest.c:943` | `core.NullDereference` | 片側探索には逆方向の頂点がない。逆方向の親リストは頂点の存在を確認して取得し、経路の全長と分割位置の整合性を通常ビルドでも検査する。 |
| `src/query/shortest.c:967` | `core.NullDereference` | 経路を復元して分割位置を越える際には、検査済みの逆方向の親リストを使う。片側探索では分割位置が終点となる。 |
| `src/record.c:1170` | `core.NullDereference` | SQL NULL は専用の印と長さを格納する。非 NULL のときだけバイト列を取り出し、長さがある場合に型付き NULL と要素参照のタグを拒否する。 |
| `src/record.c:1362` | `core.NullDereference` | エッジのラベルが欠けていれば可変長データのヘッダーを読む前に拒否する。ラベルを省く旧形式のノードには適用しない。 |
| `src/record.c:1393` | `deadcode.DeadStores` | プロパティの書き込み終了位置を計算済みのレコード長と照合する。従来は Assert のないビルドで戻り値が使われなかった。 |

## CodeQL の 19 件

| 修正前の位置 | 検査規則 | 判定と対応 |
| --- | --- | --- |
| `src/query/execute.c:5979` | `cpp/poorly-documented-function` | apply_session_edits で、同じ要求内の先行変更を参照する順序、権限・型・サイズの検査、検査完了後にセッションへ反映する仕組みとメモリの寿命を説明した。 |
| `src/query/parse.c:4755` | `cpp/unused-static-function` | 未使用と報告された merge_path_node には実際に呼び出し元が1つある。共有境界での名前、ラベル、述語の統合を append_path_node にまとめ、独立した補助関数を削除した。 |
| `src/query/parse.c:7352` | `cpp/complex-condition` | MATCH 後の連続したページ指定を独立した判定関数に整理した。次の MATCH・OPTIONAL に渡すリクエストと、固定長で経路選択のない入力を RETURN に渡す場合を分けた。 |
| `src/query/plan.c:707` | `cpp/complex-condition` | 経路未発見、通常の経路、同一 MATCH 内でのみ見える外部変数を順に判定する。 |
| `src/query/plan.c:1342` | `cpp/poorly-documented-function` | SELECT の入力列を優先する名前解決、型付き要素の所属グラフ、型不一致の扱いを文書化した。 |
| `src/query/plan.c:1807` | `cpp/long-switch` | 要素の種別ごとの型決定からマップのプロパティ処理を独立させ、分岐を短縮した。 |
| `src/query/plan.c:1817` | `cpp/complex-condition` | マップの直接射影とソート可否を共通条件、SELECT、RETURN の順で判定する。 |
| `src/query/plan.c:3877` | `cpp/poorly-documented-function` | 型検査、要素の同一性比較、NULLIF の射影で異なる要素情報が必要な理由を文書化した。 |
| `src/query/plan.c:7317` | `cpp/complex-condition` | 動的なプロパティを入力に許す縦方向集約の条件を集約種別と利用箇所ごとに分離した。 |
| `src/query/plan.c:7492` | `cpp/complex-condition` | MIN と MAX の JSONB 入力について横方向集約の ANY 型と縦方向集約の値の比較規則を分離した。 |
| `src/query/plan.c:12174` | `cpp/complex-condition` | 経路述語のグループ式、局所条件、集約と経路長の比較を個別に判定する。 |
| `src/query/plan.c:12219` | `cpp/complex-condition` | 固定パターンの経路同一性比較を先に除外し、通常の式と SELECT 入力列の判定を分けた。 |
| `src/query/plan.c:17848` | `cpp/poorly-documented-function` | LET の代入互換性を確認する段階、構築式への型伝播、動的な候補選択と元の値を保持する理由を関数の説明に追加した。 |
| `src/query/plan.c:19293` | `cpp/inconsistent-null-check` | `COUNT(*)` は専用の生成経路で扱うため、通常の集約入力生成時にはオペランドが必要と明示し、行単位の評価判定を該当分岐に移した。 |
| `src/query/plan.c:26112` | `cpp/poorly-documented-function` | JSON 型検査で宣言型と要素タグを使う理由、入れ子の NULL 許容性とフィールド欠落の区別を関数の説明に追加した。 |
| `src/query/plan.c:26984` | `cpp/unused-static-function` | 未使用と報告されたが、旧27075・27085・27090行で要素と両端点の制約を生成するため関数を維持し、役割の説明と端点の一致・不一致を確認する回帰例を追加した。 |
| `src/query/plan.c:27889` | `cpp/unused-static-function` | 旧20742・20745行で呼び出されていた HAVING 専用の薄い関数を条件生成関数に統合した。計算済み列と式を直接評価する経路の両方を維持した。 |
| `src/query/types.c:679` | `cpp/poorly-documented-function` | 静的な型結合における型区分、NULL 許容性、位取り、参照の一致、再帰の規則を記述した。結合不能を表すポインタと GQL の NULL 型を区別した。 |
| `src/query/types.c:709` | `cpp/long-switch` | 長さ、リスト、レコードの結合を小さな関数に分け、型ごとの分岐を短くした。入れ子の幅・NULL 許容性とフィールド数の不一致をテストした。 |
