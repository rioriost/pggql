# pggql 1.0.2 開発の引き継ぎ

## 最新の再開基準（2026-12-23、session parameter テスト helper 修正）

テスト helper と回帰の基準は `9096b28c1bfcc4e0b0440b2f0783411daac9e112`。
実行コアと台帳の判定は変更していない。従来の4構成の検証結果は
`7b302c81202702849acd035b47e092f3b3eadaa7` にのみ帰属する。

次節に記した `pg_gql_test_scalar_table_membership` の停止を、PG18.7/19.0 Bookworm の
`query_binding_tables` で再現した。一時 LOG は `lookup_json_parameter` に
`parameters=NULL`、名前 `membership_value` で入った直後の signal 11 を示した。
関数は非 NULL を前提に `parameters->root` を参照する。これはテスト helper の経路であり、
通常の `gql.request` のクラッシュを示すものではない。一時計測は撤去済み。

helper の計画側も通常要求と同様に空の bound parameter dictionary を渡し、保存済み
session 値を parse 時に解決するようにした。実行側は引き続き同じ session の `gql.request`
を使う。未設定名は明示的な missing parameter エラーとなる。永続回帰は scale 4 の実値
`1.2300` と typed NULL を検査し、公開型の decimal family、nullable、base、preferred、
radix、precision、scale と実際の値の membership・行数を照合する。実値 `2.4600` の尺度と
NULL、未設定時のエラー、parameter なしの既存経路も検査する。
PG18.7/19.0 Bookworm は修正前に signal 11、上記コミットでは対象 SQL 各1/1 成功。
台帳検査は21/21成功。test helper のみの変更のため今回4構成の全回帰は未実施。

§4.16.5.1 D8/D9 と §20.4 SR3 を含む部分125件の判定は変えていない。
全型・全入力・後着更新についての証明は未完了であり、P1・1.0.2 は未完。
次は次節の遅延入力 sites の未証明条件を必須到達性と分けて検討する。
main への取り込み、push、PR、タグ、リリースは行っていない。

## 前回の再開基準（2026-12-23、遅延入力型と repair の限定調査）

実装・台帳の基準は `0992041757d26afdd29db8fa7d48462ee716277a`
（実行検証コミット `7b302c81202702849acd035b47e092f3b3eadaa7`）。
今回、新しい必須不適合や実装修正候補は確認できず、追加コード・台帳判定の変更はない。
この後の更新は本ファイルのみ。main 未取り込み、push・PR・タグ・公開なし。
以前の4構成の検証結果は上記の実行検証コミットにのみ帰属する。

遅延入力の型解決と公開の分岐（有限なコード経路の分類であり全入力の証明ではない）:

| 入力・境界 | 呼出しと残る条件 |
| --- | --- |
| request/session parameter | `value` は bound dictionary の型付き値を採用し、辞書にない場合は session 値へ fallback。スカラー literal として解決し、NULL 正確数の尺度は `bound_exact_scale`、実数値は literal の尺度を使う。辞書や session の全 wire tag・文脈は未証明。 |
| select_input | `plan_query` / `plan_nested_fixed` は `plan_select_input` で producer を先に計画。`resolve_expression` は `resolve_select_input_column` で名前・carrier・owner を設定し、`source_column_row` / `source_column_descriptor` は producer の公開済み sites から論理型を読む。sites 不在、変換済み列、composite と frame の全経路で後から回復されることは未証明。明示 NEXT は GQ20 の任意機能。 |
| ambient / program_input | EXISTS は `resolve_exists_match` → `init_exists_types` で親の既知の入力・可視 MATCH prefix または group record を固定してから子を計画し、子の `resolve_working_types` に渡す。親 select_input sites 不在等では早期 return。相関 scalar、初期 page、group、共有 occurrence の全組合せにおける公開順序は未証明。 |
| expression → publication | `resolve_row_scalar_inputs` は参照を先に束縛してから比較 NULL と open 結果を解決。`scalar_type_for_context` は既知の source descriptor を JSONB carrier より優先し、`exact_operand_scale` / `scalar_request_exact_scale` は元の数値尺度を参照。`resolve_working_types` → `gql_projection_site_type` が公開記述子を作る。未知入力や unsupported 型は unresolved/ANY のまま残り得て、すべての後着更新を保証するものではない。 |
| 任意構成 | LET は GQ09、明示 NEXT は GQ20。TABLE/record、CALL/FOR と composite の入力にも別分岐があり、今回の最低必須証拠と混同しない。 |

PG18.7/19.0 Bookworm の一時計測では、同一の exact scale 4 の material parameter と typed NULL
について、直接 `$p * 2` と MATCH 中の EXISTS 子、および任意の LET/NEXT 対照を計画。
各公開フィールドが decimal family、nullable、base `EXACT NUMERIC DATA`、
`DECIMAL(131076,4)`、radix 10、precision 131076、scale 4 であることを個別に照合した。
直接式と MATCH/EXISTS 式の `gql.flag` は空。保存済み parameter の公開値 2.4600 と NULL を検査し、
追加の型検査式では値の `IS TYPED DECIMAL(131076,4)` も確認したが、その型検査式自体を
最低必須の証拠とはしない。全値・全書換え・後着入力の構造同一性や membership の証明ではない。
一時計測を撤去したため永続回帰件数は増えていない。

既存のテスト専用 `pg_gql_test_scalar_table_membership` に保存済み session parameter を含む
`RETURN $late * 1.00 AS v` を渡した試行は PG18/19 とも backend が signal 11 で停止した。
PG18 の一時計測では `working_query` の parse 後、`gql_plan_query` 内で停止した。
この helper は `parse_test_request` に parameter dictionary/JSON を渡さず、
`value` は parameter 名を未解決のまま残す一方、`lookup_json_parameter` は JSON 非 NULL を
前提とする。停止箇所の直接証明ではないが、この呼び方では helper の前提を満たさない。
通常の `gql.request` では同じ session 値の計算が両版で成功しており、
この観測を公開要求のクラッシュと断定しない。helper での当該 membership 検証は未成立。

並列の repair 調査は追加候補なし。§4.14.4.2 L1.8 は operand のない動的/開放 VE の
非空候補を `LET VAR=VE` で一度束縛し判定・cast に再利用、候補ゼロは ERROR。
複数 operand の個別束縛は隣接 §4.14.4.3 L2/L6 であり Cor.1 の修正後は 22G03。
required_scalar/cure_property、numeric frame、property scalar unary/binary、
numeric_primaries の pN と OFFSET 0、captured/wide replay、program、open conditional を分類した。
PG18/19 各36一時ケース（GA04 対照1を必須証拠から除外）で相関 COUNT の 01G11 を観測し、
operand 1出現4警告・別2出現8、選択1/3、空/未選択0、到達失敗の 22G03/22012 と先行警告を照合。
全候補・空候補・全 frame/dispatch と descriptor は未証明、partial 維持。

新しい実装差分がないため今回4構成を再実行していない。
§4.16.5.1 D8/D9 と §20.4 SR3 は部分のまま、P1・1.0.2完了を表明しない。
次は実際に後から sites が成立する未証明条件を必須到達性と分けて検討する。
array/ID 全般、異尺度・NULL長・MATCH GA04 の判定は変更していない。

## 前回の再開基準（2026-12-23、公開型境界の限定調査）

実装・台帳の基準は `77d94a6e7026db3e74bc024ba111307e5a3afccf`
（実行検証コミット `7b302c81202702849acd035b47e092f3b3eadaa7`）。
今回、新しい必須不適合や実装修正候補は確認できず、追加コード・台帳判定の変更はない。
この後の更新は本ファイルのみ。main 未取り込み、push・PR・タグ・公開なし。
前節以下の4構成の検証結果は上記の実行検証コミットにのみ帰属する。

型記述子の公開境界の分類（コードの分岐と限定観測であり、全入力の証明ではない）:

| 境界 | 保存・拒否・未証明の条件 |
| --- | --- |
| wide identity | 512項超は row scalar 解決後、graphid の場合 `plan_compiled_matched_scalar` を使い、失敗なら拒否。carrier の ID を論理要素型と同一視しない。画像と参照全種類の公開型は未証明。 |
| wide compiled/hybrid | 同じ row scalar と必要な choice frame 解決の後、scalar program または hybrid SQL を選ぶ。通常 projection adapter は通さない。closed union 変換済みで hybrid が必要な場合や非対応条件は拒否。個別型の論理記述子は後段で AST から得るが全 choice/frame・carrier 組合せの保存は未証明。 |
| staged | unit/horizontal の512項以下、要素 image、または program の element results で staged input を解決。非 image では operator carrier と open property flag を再設定し、image は既存 carrier を保持。全集約・要素分岐での記述子保存は未証明。 |
| lexical occurrence | shared EXISTS は代表 sites と unit input がある場合、要素 family、closed scalar heading、mixed lexical heading、star/shorthand の順に判定して各出現の sites を作る。該当しなければこの shortcut は `continue` し、sites の生成を保証しない。全 occurrence 形状と別経路の公開境界は未証明。 |
| publication | `resolve_working_types` は lexical heading を優先し、次に lexical binding、参照、`gql_projection_site_type` を利用。未確定の ambient record、select input sites、無名 projection 等では sites を作らない。物理 carrier は論理型の証明ではない。 |
| fallback | open property は property scalar、open arithmetic は正確数と浮動小数点の union、既定 NULL は default 型を使う。compound は `expression_descriptor`、それ以外の未対応 carrier は nullable ANY。未知値を狭い型に推測しないための fallback だが、実際に既知の型がこの経路に落ちないことは全 dispatch で未証明。 |

一時 C 計測を重ねた `query_minimum` は PG18.7/19.0 Bookworm で各成功。
180枝の row-dependent CASE について compiled 経路の真偽・文字・整数・同尺度正確数・
open property の5件、hybrid 経路の1件、staged unit MIN 算術1件を短い対照と比較し、
実際の経路フラグと公開型の `gql_type_precedence` が一致した。
同値 precedence は完全な構造同一性の証明ではなく、7例を全経路へ一般化しない。
計測は一時差分であり、永続回帰の件数は増えていない。

並列の名前調査は基準と同一ツリー `4914e85cd6b79df1b36b6f614aee94af6834a6cf`、
必須 capture 再現なし。`exists_probe` の2局所 WITH、sN/siN/cN の caller・lateral・修飾列、
`exists_depth` の copy/commit/reset を分類したが全経路は未証明。
特に `find_exists_capture` は siN を収集せず、`can_outline_exists` は ambient の is_select のみ
排除するため、NEXT 後の非 SELECT select_input と outlined EXISTS の接続が未決。
NEXT は任意経路であり必須不適合と断定しない。PG18/19 対象4 SQL 成功、SR22/SR23 は部分のまま。

並列の集約調査も新候補なし。`emit_result_expr` の COUNT(*)・staged scalar・要素/ID/image の
unit MIN/MAX・その他 unit-table COUNT/SUM/MIN/MAX を分類し、PG18/19 各103件の一時計測
（実行95、aggregate 内 procedure body の期待42000拒否8）を実施。
値・NULL除去警告・例外到達を照合したが、全型・中間範囲・nested 経路を証明しない。
GROUP BY・終端 ORDER・NaN は必須証拠に使用せず、永続回帰や合格数を増やさない。
新しい実装差分がないため今回4構成を再実行していない。

次は上記未証明分岐について、必須到達性と実際の公開型の完全な構造・規格条件を照合する。
遅延入力/array-ID 全般、異尺度・NULL長・MATCH GA04 は本調査で判定を変えていない。
部分規則を欠陥数へ換算せず、P1・1.0.2完了を表明しない。

## 前回の再開基準（2026-12-23、単位 AVG の行ごとの評価）

検証したコミットは `7b302c81202702849acd035b47e092f3b3eadaa7`、
ツリーは `0d7076976d5c41870a7555feb14d655b3cd1220c`。検証済み共通基準
`f9ec0ca083ec9a922ea8b45923abf8dba6531ee1` を直接の親とする集約修正
`aa5873ea7fc819029b50a59397d7028764224a61` を fast-forward 採用し、
§20.9 GR5 の根拠と `tap/005_client` 参照だけを追記した。
この後の引き継ぎ更新は文書のみで、実行・台帳の入力は変えない。
このブランチは `main` に未取り込み。push・PR・タグ・公開は行っていない。
以下の以前の記録は履歴であり、最新の再開基準ではない。

4行 MATCH の `RETURN AVG(NULLIF(1,1))+1` は、基準の PG18/19 で NULL 除去の
01G11 が4件でなく1件となっていた。§14.11 GR3b・§4.8.2・§20.9 GR5b に対応する
必須式の欠落であり、GROUP BY や終端の集約 ORDER BY に依存しない。
`emit_result_expr` の exact unit AVG 専用のスカラー早期 return を除去し、
他の集約と同じ局所単位表・checked `_avg_exact` 還元へ統一した。
既存の行・出現アンカーにより実際に行ごとに評価し、警告数だけの補正や
dummy 評価・VOLATILE 化はしていない。公開型の推論、AVG の宣言尺度、
SQL 補助関数・集約の定義は変更していない。

libpq は直接 AVG・算術の左右・ALL の省略/明示・DISTINCT・4入力・空入力・
未選択 CASE・RETURN DISTINCT と別名 ORDER BY・完走する EXISTS 子について
値と警告を照合する。回帰には複数の観測文脈を含むが、すべての集約引数型や
中間範囲・ネストした診断経路の証明ではない。
§20.9 SR6/SR8/GR3/GR5 は部分を維持した。

構文の追加調査 `a121ab0776f0db0b3f7bb5d71e8c0561895be03d` は a693a55 と同一ツリーで
取り込み不要。60入力の一時調査は既存型制約と拡張を区別したもので、新しい必須文法差分や
永続化済みの追加証拠ではない。§5.2 は部分。名前も追加候補なしで、
既採用 `6e47ac0c01ee86b5159ad409b7444b50361bf8ba` は今回の祖先であり再適用しなかった。
§21.3 SR22/SR23 は部分。診断 e691098 は引き続き未適用・保留。

同一コミットを PostgreSQL 18.7・19.0 × 通常 Bookworm/Unicode 同期で検証。
各構成で対象 SQL 10/10、全 SQL 48/48、隔離22/22、TAP 219/219、構成別 Unicode 試験が成功。
対象は従来7本に `query_ordinary_aggregates`・`query_nested_aggregates`・
`query_select_aggregates` を加えた。`query_semantics`・`query_type_resolution`・
`query_minimum` も含む。採用後の別途対象回帰でも PG18/19 の集約関連6 SQL と
TAP005各10件、同一台帳入力の21件が成功している。
Lean build、形式監査72件、`check_sites.py` 全体、2,508定理と5テスト定理の追加公理検査、
補正 ISO 索引照合も成功。check_sites は791構文・814境界・93キーと
ORDER 3,072件・容量遷移192件を含み、111規則経路・91サイトマスクまで完走した。

| 構成 | 必須規則の合格 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm | 1,196 / 1,325 | 125 | 4 | 6 / 12 |
| Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |

model・semantics は部分、`conformance_percent=null`。適用範囲と判定は全行不変。
Q382 との差分は以前の9証拠行と今回の GR5 の basis/tests のみ。
確認した実装修正と、なお未証明である125部分規則を区別し、部分規則数を欠陥数へ換算しない。
残件は前回の有限表にある型記述子の wide/hybrid・lexical・遅延入力・array/ID 境界、
集約の型/中間範囲/全診断経路、構文の未訪問サイト、実 C の生成イベント・競合集合と
スコープ寿命の接続。異尺度・実際に NULL となる長さ・MATCH GA04 は新根拠なし。
P1 と1.0.2実装全体の完了は表明しない。

679 Git blob を全照合したアーカイブ一覧 SHA-256 は
`07ce31dcc580aece1cbea99f140addc29ecc209aa99c61bf91b39c39f218e682`。
PG19 アーカイブ・Unicode 入力・イメージ一覧は Q382 と同一で、検証後も照合した。
実行入力 SHA-256 は `f0781e91ee6fb2ec5197e7ff2535006506e1f1146c74795b66995eb97be4f304`、
台帳入力は `c91fbd3f13c952b9b79ea6157d7ee7989adfa078b1d52097173dec0ede2b4c5f`。
規則表は Bookworm が `836304a17d92e7d4f7ce77cccbf8f18f1c7590ec004a5bc2fa138166219055f3`、
同期が `c4aeee82c272dfe87c47fdb390876f50d711c006eff0f5bdadc2a37118b12253`。

| 構成 | 対象 SQL ログ SHA-256 | 全回帰・Unicode ログ SHA-256 |
| --- | --- | --- |
| Bookworm 18.7 | `6ae4e357c2d668112443833f104c4b9dc35f8708db4d78030ea6108ffd34ce23` | `bb055607d9acbf3fc5d9c04f2302f4c14f2fce2534e746297cf80ce1b262db11` |
| Bookworm 19.0 | `e0cb99783a7828f04225249715b1936a725f75bff8b89112e1954bb55af16f2e` | `3e8ea09c90311ed22ec5529257eab26b7a50655d2ac66916e85efc47fdbee680` |
| Unicode 同期 18.7 | `369559ac980e0227e43f1f27874501bb39210743d179d6c16caf961183cc7ecc` | `feaba79f3aaab97e40861d201b408a90435565e426818733a67842bf596b8d25` |
| Unicode 同期 19.0 | `aef5a813f9d0763db110ab5e1a3b4713ff2df0f29df87a766c6ad981d73e6749` | `81f9b9f7dd50d88db694c0581eee9c5c9881be2de10f8e1bce9effab8cbe2494` |

形式検証ログ SHA-256 は `8d2077b65a06b9bea5e6ee4fcf48cb24df1fd276b4b33c2ef9894ec909281e75`、
来歴照合記録は `c1768c4640c0215ee1922e74e59ea649477a56067c5e4ddd26b59987b4efc320`。
今回作成したビルド・生ログ・展開物は作業用一時ディレクトリの清掃対象とし、
再開に必要な集計と指紋だけをこの記録に残す。

## 前回の再開基準（2026-12-23、型記述子・生成スロット検証）

検証したコミットは `fd538238e175a214d285d29a03053124465db0df`、
ツリーは `2848ec997bf8164a13749ee469d1f226336f03d7`。共通基準
`a693a55bb647c916c6e349eab28f8640d83af138` の上に、型修正
`24a8d28ec8a9243242c164b8c9426a0998158222`、生成名候補
`1d199ccde39cc19ac5938af360328490a6b28917` の差分取り込み
`6e47ac0c01ee86b5159ad409b7444b50361bf8ba`、判定を変えない根拠更新を載せた。
既採用の `d3e218b` / `361034e` は重複適用していない。
この後の引き継ぎ更新は文書のみ。このブランチは `main` に未取り込みであり、
push・PR・タグ・公開は行っていない。以下の以前の記録は履歴であり、最新基準ではない。

同一コミットの PostgreSQL 18.7・19.0 を通常 Bookworm と Unicode 同期の4構成で検証。
各構成で対象 SQL 7/7、全 SQL 48/48、隔離22/22、TAP 219/219 と構成別 Unicode
試験が成功。台帳21件、補正 ISO 索引照合、Lean build、形式監査72件、
`formal/check_sites.py` 全体、2,508定理と5個の名前付きテスト定理の追加公理検査も成功。
check_sites は791構文・814境界・93キーに加え、実 C の ORDER 選択3,072件と
匿名パス配列の容量遷移192件を Lean と照合し、末尾の111規則経路・91サイトマスクまで完走。

| 構成 | 必須規則の合格 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm | 1,196 / 1,325 | 125 | 4 | 6 / 12 |
| Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |

両構成の model・semantics は部分、`conformance_percent=null`。Q382 から判定・適用範囲は
全行不変。前回から変更したのは §20.1 SR1 と §21.3 SR22/SR23 の根拠だけである。
§4.12.3 D1、§4.16.5.1 D8/D9、§14.11 SR11、§4.9.2 D5 も部分を維持する。
Q382 との差分は既存の §5.2 の5行と D5、および今回の3行の証拠欄のみと照合した。

実際のコミットから展開した679個の Git blob を全照合した。アーカイブ一覧 SHA-256 は
`8a12bae6583fae82867fa27e5ddac5b8acf674ca86d227cdad033da2b142d253`。
PG19 アーカイブ、Unicode 入力、イメージ一覧は Q382 と同一。
実行入力 SHA-256 は `d450eef9e806d48d0ea945df940e7dc1eccca25a3d4e982a4a0f6dfee353c0a0`、
台帳入力は `9da07da87631c8a9bfc6bd82f07cd81c0aa0182ff45aae43e3d971db7871e833`。
規則表 SHA-256 は Bookworm が
`bb8cbf56ecc662e4e2847e5ecaa7ebb28154c48978aa3a5287c60f47ca873676`、
Unicode 同期が `a86d6d58d0049757db41e42c2d92b00cf3c31b0ff102150da8691ebc6579eb60`。

| 構成 | 対象 SQL ログ SHA-256 | 全回帰・Unicode ログ SHA-256 |
| --- | --- | --- |
| Bookworm 18.7 | `efcd7668a32073de502ffd6d32bdc81fe2fa6bdf2b3dfc4bf79c876f2acdbed6` | `c63eed9bb280f6620971f5068ad4a9f90e9f9438e7be120a7273ec87756d4487` |
| Bookworm 19.0 | `c4be34dcb828109949b78fe52730b4529aa489a3930e468b3348b8eddb955668` | `d617b666a128f05ce00cdac13c81628261e7552fae91b944a397f19da1eb8119` |
| Unicode 同期 18.7 | `9a2da6692b4be00b4af2847b6d743aff64cdfc8770423077a60355b3dcc0b330` | `0a1ec0d71911c5d29b4f61dde79ff5bab4ca4aafa46cb2e067af9737c5b92d18` |
| Unicode 同期 19.0 | `c3633f772335f64e00bc190bc2e91ceb6cfba5a35983f9d4b630f41e935c1219` | `d9db4e88758037ffc9070fe58bd7ad51cd9afa484c4796c2448386526f07f934` |

形式検証ログ SHA-256 は `131ae40f6b08502c59229bbb7ace4fca1c7dc8033afa0908981843a0e2c42eba`、
4構成の来歴・判定照合記録は `4324efe340f80e4ec0234b9db73164e0243b0b8e6861ec9474e960863eff6652`。
再開に必要な集計・指紋をここに残し、生ログ・ビルド・展開物は作業用一時ディレクトリの
清掃対象とする。既存の他セッションのコンテナは対象にしない。

### 今回修正した欠落と採用範囲

`expression_descriptor` は SOURCE_COLUMN の既存論理宣言を family の許可リストで
捨てない。TABLE の RECORD 行宣言と既存 TABLE 宣言を区別し、TABLE の条件式を
開放 TABLE の早期 return に落とさず結果枝で結合する。`gql_projection_site_type` の
残りの COMPOUND は、物理 carrier の直前で共通の式記述子へ戻す。
既存の map_property 算術専用分岐は優先順位を保持した。

計算した要素のプロパティも、開放値なら raw property と同じ `gql_scalar_property_type`
（IV011）を返す。`MATCH (n:N) RETURN CASE WHEN TRUE THEN
(CASE WHEN TRUE THEN n ELSE n END).v ELSE 1 END AS v` と raw `n.v` の型不一致は、
この PROPERTY 修正だけを外した PG18 対照でも再現した。整数だけの公開回帰は
`gql.flag` が空で実値も一致する。根拠は計算した要素にも適用される §20.11 SR3(b) の
property domain であり、flag が空という理由だけで全条件の証明にはしない。

17種の値について検索 CASE・単純 CASE・COALESCE の直接式と2段 NEXT 継承を比較し、
先頭5種の standalone MIN/MAX を加えた61比較、計算した所有者の property、
nullable TABLE の CASE/NULLIF と内部数値フィールド尺度も確認した。
TABLE・record・NEXT 等の例には任意機能を含む。これらを P1 必須不適合の解消数には
数えず、共通の論理記述子経路を修正した隣接回帰として区別する。

生成名は `producerSlots` / `resolvedSlots` により任意の供給済み producer 行から
scope 下限・address の Nodup・role 順を導出する。ORDER は成功時の strict progress /
nonmembership と数値 fuel による停止を証明した。実 C から全 rows と g.jobs を作る
trace と permutation は未接続。全 lifetime、SQL namespace、C int/rendering、
catalog/OID/session/dynamic/Unicode の競合集合完全性も未証明のため SR22/SR23 は部分。

診断 `e69109860ee449db8f0eb7b354402465c5087f5d` は未適用・保留。再現した長い結果 ORDER
と混合 FLOAT の NaN 算術には任意機能があり、必須経路の同一欠落は未確認。
防御的 ERROR の存在や到達性不明を欠陥数へ置き換えない。

### 型 dispatch の有限棚卸しと残件

`src/query/query.h` の33 scalar kind と25 projection kind は次の一覧へ重複・漏れなく
対応付けた。接頭辞 `GQL_SCALAR_` / `GQL_EXPR_` は省略。
一覧 SHA-256 は `11628083ff8541b05cb17e3694d833583b60958f76aaafd7323bd3b8fff9c047`。
これは enum の全列挙であり、全 field 組合せ・再帰 AST・到達経路の証明ではない。

| Scalar kind | 記述子の入口・境界 |
| --- | --- |
| LITERAL | 文脈付き NULL、object/declared_type、自然型。bare NULL の結果既定値を区別 |
| REFERENCE | reference type、SOURCE_COLUMN の公開行、record property、集約特例。select_input_owner 等の前提が必要 |
| PROPERTY | 宣言された要素の property。open_value は IV011、所有者解決が先行 |
| CAST FIELD CONSTRUCTOR | 宣言・構築型・フィールド型。親の NULL 許容性と物理 frame の対応が必要 |
| NORMALIZE TRIM UPPER LOWER LEFT RIGHT CONCAT | 文字 source の型と補助引数の NULL 許容性。byte-string TRIM は別分岐 |
| NORMALIZED COMPARE IS_TEST TYPED_TEST NOT AND OR XOR | two-valued 判定を優先し、残りは自然型。比較中の文脈型と結果型を区別 |
| CASE SIMPLE_CASE COALESCE NULLIF | 結果枝の型結合、NULLIF の比較用型と独立した ELSE 宣言 |
| CASE_OPERAND | 単純 CASE selector の内部 placeholder。独立公開値としての全到達性は未証明 |
| CHAR_LENGTH BYTE_LENGTH ADD SUBTRACT MULTIPLY DIVIDE NUMERIC_FUNC | 符号・ABS の保存、算術の尺度・bounds、自然 carrier。未解決尺度は concrete descriptor ではない |

| Projection kind | 型の入口・残る条件 |
| --- | --- |
| VARIABLE ELEMENT ELEMENT_REFERENCE SOURCE_COLUMN | binding/公開行から取得。未解決 VARIABLE の残存と program_input/ambient 全経路は未証明 |
| PROPERTY | row/入力列、静的数値境界、map_property の順。計算所有者は scalar 側も参照 |
| GRAPH_ID ELEMENT_ID LABEL LABELED PATH_LENGTH | sort_reference_type と ID/image 特例を優先。残りは carrier。全 hidden 書換えの対応は未証明 |
| LABELS NODE_IDS EDGE_IDS PATH_VALUE PATH_ELEMENTS PATH_NODES PATH_EDGES PATH_IDENTITY GROUP_ELEMENTS GROUP_IDENTITY GROUP_PATHS PATH_GROUP_IDENTITY | PATH_VALUE/GROUP_ELEMENTS/GROUP_PATHS は binding 行も参照。array/ID の物理表現だけでは論理型を確定できない |
| AGGREGATE | unit MIN/MAX の operand、grouped reference、framed string、numeric scale/COUNT を分岐。全空入力・遅延入力の型伝播は未証明 |
| EXISTS | 参照なら非 NULL Boolean。共有・outline・lexical heading との全接続は別途必要 |
| COMPOUND | assignment_bounds/declared_type と reference/character/choice/numeric を優先。map_property の後も式記述子へ戻す |

公開までの順序は、`plan_scalar_tables` の子計画、select_input 計画、binding、
result layout、`resolve_result_expr_internal`、`resolve_result_expr` の frame/union 書換え、
request の `resolve_working_types`。最後の公開は lexical_heading、lexical singleton、
reference 特例を優先し、残りで `gql_projection_site_type` を呼ぶ。
select_input の sites が未準備等なら公開を行わない条件もあり、公開後の SQL 生成まで
含む全 alias/rewrite 不変性は未証明。

次は共通原因ごとに、(1) wide/compiled/hybrid/staged result と lexical snapshot の全境界、
(2) select_input/program_input/ambient の遅延型と exact scale の解決、
(3) array/ID carrier と論理 PATH/GROUP 宣言の必須到達条件を閉じる。
自然型が無効なら NULL、open value や曖昧 carrier なら ANY になる現在の分岐を、
一律に欠陥や不適合とは数えない。個別再現または全経路根拠で分類する。
生成名は実 C producer/counter の trace、構文は必須 CASE/比較/一般構文の実 C 接続、
集約は入力行ごとの評価・警告の実装差分を次の独立候補として調査中。
異尺度・実際に NULL となる長さ・MATCH GA04 は新根拠がないため判定を変えていない。
P1 は未完であり、この候補の通過を1.0.2実装完了とは扱わない。

## 前回の再開基準（2026-12-23、型・診断・検証器統合）

検証したコミットは `93109de9522ac465ecf8bf558755ba9e387ad462`、
ツリーは `64380c006e1a4db892aa944eee69f1712a193e40`。この作業ブランチは
`main` に未取り込み。以下の以前の記録は履歴であり、最新の再開基準ではない。
この後の引き継ぎ更新は文書のみであり、検証した実装・台帳の入力を変更しない。

同一コミットの PostgreSQL 18.7・19.0 各々を通常 Bookworm と Unicode 同期で検証。
4構成とも対象 SQL 7/7、全 SQL 48/48、隔離22/22、TAP 219/219 と構成別 Unicode
試験が成功。台帳検査21件、補正 ISO 索引照合、Lean build、形式監査70件も成功。
ソースアーカイブ678パスを各 Git blob と照合し、PG19 アーカイブ、Unicode 入力、
コンテナイメージ一覧を Q382 と照合した。実際のコミットから展開しており、
Q382 の直接の親を仮定していない。

| 構成 | 必須規則の合格 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm | 1,196 / 1,325 | 125 | 4 | 6 / 12 |
| Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |

両構成の model・semantics は部分、`conformance_percent` は `null`。Q382 から
規則判定の変更はない。§5.2 の5規則と §4.9.2 D5 は根拠・試験参照のみ変更。
実行入力 SHA-256 は
`0892f921d27cf0a39c1b81945820a478af06fc4666003118a400906335fdd237`、
台帳入力は `c725461fba4cb4b6331b7d537ccc067020c500f01eb7ac1f2b582ad7ca5a0cb4`。
規則表 SHA-256 は Bookworm が
`e972b4f53888a1bb4104f3c10046e590a7dd3af340ae177d6d3938bc6c8164d1`、
Unicode 同期が `20335d015108a6a5fdd9ff9bd22a6f4b529c6fba823775b50d6038631113b4a8`。

- 型: `d9dea270899c4418b27ccdd28886aba1c0130ce6` は継承数値列を CASE の
  直接結果枝に使う際の論理記述子と、継承レコードの数値フィールドへ単項符号・
  ABS を適用する際の親の NULL 許容性を保持する。修正前に PG18 で両欠落を再現し、
  正確数・FLOAT、NULL、複数 NEXT、単純・検索 CASE と公開値を回帰した。
  `expression_descriptor` の自然型・ANY へのフォールバック、
  `gql_projection_site_type` の複合式・集約・物理 carrier 分岐、
  書換え後の全式と遅延入力の対応は網羅証明ではない。
  §20.1 SR1、§4.12.3 D1、§4.16.5.1 D8/D9、§14.11 SR11 は部分を維持。
- 診断: `116ec0cb17d1ac17f5a7d2c8da3f59d204d2f73e` の取り込み
  `882847b4a6a6a7c8c554fde225c2b59c2534e2f8` は `gql.request` の2 MiB超に
  限定して 54000 に実装定義の例外説明を付加し、外側 SQL の 54000 は変換しない。
  境界・検査順・client への説明・次要求を確認。その他の明示 GQL 上限、
  property.c の防御的 22003、plan fallback、22003/22G03/22G04/42000 の条件と
  説明、§4.7.3 L1.4 は発生源別の分類が残るため §4.9.2 D5 は部分。
- 生成名: `361034ec2299d3fad34de24ec89f82b99b5b864d` の取り込み
  `a1c9ceb09f63a7d422012d05b8e9e44ce1bb165a` は CASE 検証器を現行の実 C
  関数に接続し、`formal/check_sites.py` 全体が正常終了した。791構文生成規則と
  93個の具体キーを含む C/Lean 照合を確認。ただし生成役割の全イベント・匿名 ordinal
  alias、catalog/OID/session 等の実行時競合集合、各スコープの重複なしスケジュールは
  未証明であり、§21.3 SR22/SR23 は部分。旧記録の検証器未完走はこの版で解消したが、
  サンプルの成功を全入力空間の証明とはしない。

次は型記述子の各 AST kind・書換え・遅延入力から公開までの未証明経路、
生成名の競合集合と役割スケジュール、診断の発生源別状態・説明、構文の未訪問サイトを
共通原因ごとに確定する。異尺度の共用型、実際に NULL となる長さ、MATCH の GA04
適用範囲も未確定。P1 は未完であり、証拠が全条件を満たすまで部分判定を変更しない。

## 前回の再開基準（2026-12-23）

検証した実装・証拠の統合コミットは `325a52ba13c19195b193d7e5946a40a9511ec7e4`、
ツリーは `61e4bef04aa82816567184e10f2409b10294939c`。この作業ブランチの成果は
`main` に未取り込み。以下の以前の記録は履歴であり、再開時の基準ではない。

同一コミットを PostgreSQL 18.7・19.0 の通常 Bookworm と Unicode 同期の4構成で検証。
各構成で対象 SQL 7/7、全 SQL 48/48、隔離22/22、TAP 219/219 と構成別 Unicode 試験が成功。
台帳検査21件、形式監査テスト70件、Lean build・C/Lean 比較・定理の追加公理検査も成功した。

| 構成 | 必須規則の合格 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm | 1,196 / 1,325 | 125 | 4 | 6 / 12 |
| Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |

両構成の model・semantics は部分、`conformance_percent` は `null`。Q382 と規則判定の
変更はなく、§5.2 の5規則の根拠・試験参照のみが変わった。実行入力 SHA-256 は
`a47751def329feca46ac2a89831bde075bd2a667c84afef2104f2342a42ceb6f`、
台帳入力は `5425a61dc08a2efa913f655bbc5d32cfbef99bef3ca2a5d387dbbc95d704bd60`。
規則表 SHA-256 は Bookworm が
`312724afa11394e45d86b59cfe790b8030e904d18426ffadb3a06cfdfbccd981`、
Unicode 同期が `1fb6cc5e4b35a0009c07d24397dd37b7f0c306156007c74defe7a716123bc93b`。

- 型: `66cfadf55eed80392611836a1dc1822be422c28e` は継承レコードのプロパティを
  CASE の結果枝で参照する際、フィールドの尺度と親の NULL 許容性を保持する。複数 NEXT、
  TABLE、開放プロパティの記述子と公開値を回帰。§20.1 SR1、§4.12.3 D1、
  §4.16.5.1 D8/D9、§14.11 SR11 の全経路の証明ではなく部分を維持。
- 構文: `378cd5d7aeb543f321b6a63312e05c1c0fca37d8` は162入力の XML 導出と
  公開受理・C 構文木・字句を照合。選択・反復・省略の一例であり網羅率ではない。
  必須の未訪問親サイト、反復サイズや省略の組合せ等が残り、§5.2 は部分のまま。
- 生成名: `d3e218b908791bef9124f5dc8d7f79ebadd17114` は C の生成箇所を
  6役割へ対応付け、93個の具体キーを C と Lean で照合。全入力空間や全競合集合の
  完全性の証明ではなく、§21.3 SR22/SR23 は部分を維持する。
- 診断: `b82d217202c0bebab3ed8f07c42116e1e2435f42` は連続フレーム・子 EXISTS の
  警告順序、空結果・例外・次要求の初期化を libpq で追加確認。未分類ホストエラーと
  全ネスト経路が残るため §4.9.2 D5 は部分を維持する。

`formal/check_sites.py` 全体は未完走。基準 `c44e7d2` は private_sources の件数不一致で
停止し、生成名候補はそこを通過後 compiled_case の `parse_simple_when` の抽出引数不一致で
停止した。同一ソースを用いた基準・候補の compiled_case 単独比較は同じ3コンパイルエラー。
93キーの照合成功を全体完走とは扱わない。

次は型記述子の未確認の入口・書換え・公開経路、構文の未訪問サイト、生成名の競合集合、
診断のホストエラー・ネスト経路をそれぞれ仕様条件と実行経路に対応付けて検証する。
異尺度の共用型、実際に NULL となる長さ、MATCH の GA04 適用範囲も未確定のまま。
証拠が全条件を満たすまで部分判定を変更しない。

診断の優先残件は GQL 要求内の明示的失敗を主状態へ変換する境界。入力・パラメータ、
構文・権限、評価・SPI、受信・COMMIT・接続喪失の各発生源を出口と規格状態に対応付ける。
共通フレームは正常時に先頭警告を伝え、例外時に復元・再送出するが、各発生源の状態と
説明の正しさは別途根拠が必要。PG18 の観察では `gql.request` の2 MiB超は説明なしの
`54000`。これが受理前の SQL 引渡し拒否か、§23.1 の実装定義例外クラスを伴う
GQL 要求内の例外かを先に確定する。`54000` を一律変換しない。要求完了後の外側 SQL
エラーは GQL 要求外。`22003`・`22G03`・`22G04`・`42000` の発生源別の説明と条件、
§4.7.3 L1.4 も未確認であり D5 は部分を維持する。

## 2026-12-23 再開後の検証

この作業ブランチは `392500e` を親とし、その親の履歴統合ツリーは Q382 と同じ。
`faf26e1` は、COALESCE の長さに必ず材料値を返す引数がある場合の LEFT・RIGHT の
宣言型を修正した。修正前に宣言型の不一致を再現し、修正後に PG18.7・19.0 Bookworm の
対象 SQL 3本を確認した。`178f527` は補正 XML と ORDER BY の C 構文木を比較する
独立候補の取り込み。方向4表記・省略・複数キーと不正3例を照合し、選択した導出に現れた
必須生成規則は既存5コーパスの112から118になった。これは網羅率ではない。
§5.2 の5規則はいずれも部分判定を維持する。

統合コミット `86aa77d67a34fd1e0431889dbd33185be89e6426`、
ツリー `8aa2b6a624db51550a60b0173ff71cf0466e0357` を PostgreSQL 18.7・19.0 の
Bookworm と Unicode 同期の4構成で検証した。各構成で対象 SQL 7/7、全 SQL 48/48、
隔離22/22、TAP 219/219。台帳テスト19件と補正 ISO 索引も成功した。
Bookworm は合格1,196/1,325・部分125・未検証4、§24.2 は6/12。
Unicode 同期は合格1,200/1,325・部分125・未検証0、§24.2 は10/12。
いずれも model・semantics は部分判定、`conformance_percent` は `null`。
Q382 との規則判定の差はなく、§5.2 の5規則の根拠と試験参照のみが変わった。

検証した実行入力 SHA-256 は `b02fd1f3b450011dd96a78f42173a4ad1d82973caa5096a7a6813899ee76c761`、
台帳入力は `5425a61dc08a2efa913f655bbc5d32cfbef99bef3ca2a5d387dbbc95d704bd60`。
ルール表の SHA-256 は Bookworm が `312724afa11394e45d86b59cfe790b8030e904d18426ffadb3a06cfdfbccd981`、
Unicode 同期が `1fb6cc5e4b35a0009c07d24397dd37b7f0c306156007c74defe7a716123bc93b`。
ソースアーカイブ678パスを Git の各 blob と照合し、Q382 のイメージ一覧、PG19 アーカイブ、
Unicode 入力、補正索引と一致を確認した。検証手順は Q382 の直接の親を仮定せず、
上記の実際のコミットから展開した。実行用の一時ラッパーだけを変更し、各コンテナの
一時ディレクトリでビルド・DB・ログを扱った。検証対象の追跡ファイルは変更していない。

| 構成 | 全回帰ログ SHA-256 | 対象 SQL ログ SHA-256 |
| --- | --- | --- |
| PG18.7 Bookworm | `4174e603af606c4ea3b8add6c78258522ad52af0997f0aedf4da8408713ab0a8` | `13dd670b221ced2ce1f4c5a21c97b489a83ed7c9c2c2266da6c1e3eca02f37f3` |
| PG19.0 Bookworm | `387d749dacde517fb03c4d5a8d1b8d8089909a3c6dc2afe90ede0a6a45f2f71a` | `7615b1422feb9283609685391d9bcf0344c31e39b87eaa6fa6d7f698cf32334d` |
| PG18.7 Unicode 同期 | `615473d416e8063c8b46ff0704bcb74d79fcca98ef7a111dd143cc3774c0ff61` | `f9b99078408cd7ea0a3fcb3a904be5e5f6a7f256369a7db926012530b1f90811` |
| PG19.0 Unicode 同期 | `f52fdc100fd973b0da23ea11f5f4d725edbda1843d995f6f7e3112be6d84ae7f` | `dc5b71cc6d740074546709f6bd10d82455370f62ab298321705dbc7a07028c01` |

異なる尺度を持つ動的結果枝については、GV65・GV67 の規則と最低適合側の静的結合の関係が
未確定のため修正していない。§20.24 で長さが実際に NULL の場合の宣言型も未解決。
§16.3 GR6(f)／§22.13 の静的型比較と後続の自然結合における値比較は別段階であり、
最初の MATCH の適用範囲、型呼称、CR1 と最低適合の関係は未確定。関連規則の部分判定を維持する。

## Q382 時点の引き継ぎ

2026-12-23 JST に利用者の指示で作業を一時停止した。作業ディレクトリは `~/Git_Managed/pggql`、現在のブランチはローカルの `main`。再開の基準は Q382 の検証済み実装 `e3244f047d4bd1e352f750d7460d91c156a84670`。

## 全体の目標と現在の目標

優先順は **P1 ISO GQL 最低適合 → P2 Lean → P3 Frama-C**。3項目すべてで検証済みの100%に達した時点を正式版 **1.0.2** とする。現在の開発版は `1.0.2-alpha1`、直近の正式版は `1.0.1`。リリース日設定、タグ作成、公開は別作業。

現在は **P1**。ISO/IEC 39075:2024 と Cor.1 の必須規則 **1,325件すべて**の合格を目指す。部分判定、未検証、別のソースツリーでの結果は合格件数から除外する。新しい候補ごとに、同一コミットを PostgreSQL 18.7・19.0 の通常 Bookworm と Unicode 同期の4構成で検証する。

| Q382 の環境 | 検証済み合格 | 部分判定 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| 通常 Bookworm | 1,196 / 1,325 | 125 | 4 | 6 / 12 |
| Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |

両環境で `24.2:model` と `24.2:semantics` は部分判定。台帳上のモデルの前提規則は合格299・部分57、意味論の前提規則は合格1,190・部分123。これらの前提集合は重複する。Bookworm の未検証4件は `24.2:2.version`、`24.2:2.UTS10`、`24.2:2.UAX15`、`24.2:2.UAX31`。P1 全体の `conformance_percent` は `null`。

## 完了した作業

- Q195 の実装 `5c05612` と、Q196 の当初の保存地点 `ab46ffe` を Git 履歴に保持。Q196 を再開して、COALESCE と等価な検索 CASE の宣言型、NULL 許容性、比較 NULL の文脈型を検証した。裸の NULL、括弧付き NULL、型付き NULL の区別を回帰に残した。
- `de20558` から着手した §19.10 の単純 CASE を Q211 `873e8c32d34ef641ede41b3ddbeb65b525184b96` で検証した。SOURCE／DESTINATION の両束縛と NULL の対照を含む。[Q211 照合記録](.local-work/p0/paused-handoff/evidence/current/q211-simple-case-endpoint-predicate-final/integrity.log)
- PR #9 の PG18.7 回帰修正 `7178667` と PR #10 の Release Gate 型比較修正 `4bcbe6a` は現行履歴に含まれる。
- Q375〜Q378 では単位集約を使う部分文字列の宣言型と、開放グラフの商・単項符号・積が持つ正確数の宣言尺度を確認した。Q376 で §4.12.8 D3 の型名一致を合格に更新した。
- Q379 `e54d542` で §4.17.4.2 D1 の入力宣言型の NULL 許容性整合を合格に更新した。Q380 `5716fb3` で加減算の確定尺度を保持し、Q381 `5e0e32f` と Q382 `e3244f0` で CASE・COALESCE が裸の NULL または共通の尺度を持つ算術結果枝を選ぶ場合の宣言型を修正した。
- Q382 の4構成で、各構成の対象 SQL 7/7、全 SQL 48/48、分離テスト22/22、TAP 219/219 が成功した。台帳テスト19件、補正済み ISO 索引、ソースアーカイブ678パス、検証入力・規則台帳・Unicode データ・PG19 アーカイブの指紋を照合した。[Q382 照合記録](.local-work/p0/paused-handoff/evidence/current/q382-equal-open-conditional-scales-final/integrity.log)

P2 の履歴値は360見出し中266に部分的な直接対応、うち261に名前付き定理。Lean と実行可能な C の意味保存を全体で検証する作業が残る。[Lean 監査](docs/lean_audit_ja.md)・[pdd-kit の制約](docs/pdd_kit_ja.md)

P3 の履歴値は Q182 の局所 WP 証明義務13,931/13,931、選択659関数。関数分母は PG18 が2,941、PG19 が2,947。P2・P3 の履歴値は当時の入力に対応するため、Q382 を基準に全体の棚卸しと実行を改めて行う。[Q182 記録](.local-work/p0/paused-handoff/evidence/historical/round182/README.md)・[Frama-C の手順](formal/frama-c/README.md)

## 作業中の内容と未確定点

- Q382 の後続候補は読み取り調査の段階。正確数の宣言尺度が異なる動的な結果枝について、§22.18 の型結合と §18.9 SR89(d)・(h) の正規化を照合した。GV65・GV67 を使う閉じた共用体では、現在の正規化方針に沿う候補として尺度1,000と2,000の DECIMAL 成分と FLOAT64 成分がある。最低適合台帳での SR2 と任意機能側の規則の関係が残るため、機能フラグが空という事実だけでこの型を最低適合の必須結果とは判定しない。実装変更と四構成の検証は未着手。
- §20.1 SR1 は、普通のスカラー式と文の省略結果の型を区別できるところまで確認した。継承フィールドと書き換え後の全値式へ適用できる証拠が残るため部分判定。§4.12.3 D1 と §4.16.5.1 D8・D9 も、公開記述子の完全性を引き続き確認する。
- §16.3 GR6(f) の単位行からの最初の名前付き MATCH と §22.13 の整合、実際に長さが NULL になる場合の §20.24 SR1 と GR1(c) の整合は未確定。§24.2 の他の必須残件は各環境の `rules.csv` と `prerequisites.csv` を起点にする。
- 過去の隔離・中断調査には各記録に記載した切り分けを適用する。今回の引き継ぎ時点では実行中の検証コンテナはない。

## ローカル main と作業履歴

- 統合前のローカル `main` は `aacc129`。Q382 へ進めた後、旧試行・比較用の31ブランチの履歴を `248a52104a875d4629ece54e8ccfef2470620dd1` でマージした。作業ブランチ166本すべての統合前の先端が `main` の祖先にある。旧試行の親コミットを保持し、使用する実装は検証済みの採用版とした。[統合前のブランチ一覧](.local-work/p0/paused-handoff/local-branches-before.tsv)・[旧試行と採用コミットの対応](.local-work/p0/paused-handoff/archived-branch-correspondence.tsv)
- Q382 と履歴統合コミットのツリー ID はともに `8deedef16dac0f6b0f2dc5159e399e19e4add46b`。この引き継ぎ文書のコミットは文書差分を加える。検証済みソースの基準コミットは `e3244f0`。
- 追加 worktree はすべて `.local-work/p0/` 以下にある。Q197 のローカル観察用 `test/types.c` 差分と SQL・ログ、Q310 の Python キャッシュは元の作業ツリーに保持した。[worktree 一覧](.local-work/p0/paused-handoff/worktrees-before.txt)・[Q197 の観察用差分](.local-work/p0/paused-handoff/q197-local-probe.patch)

## 再開手順

1. `~/Git_Managed/pggql` で `git status --short --branch` を確認し、`git diff --name-only e3244f0..main` が引き継ぎ文書だけであることを照合する。リモートを取り込む場合は、新しい変更を確認してから検証対象のソースを確定する。
2. [ローカルの検証記録](.local-work/p0/paused-handoff/P1-Q303-Q382.md) と [§24.2 の台帳](docs/iso_24_2_ja.md) を読み、残件の規則と通常の実行経路を選ぶ。実装候補は検証済み基準から `git switch -c codex/p1-<topic> e3244f0` で分岐できる。これにより、旧検証手順が要求する候補の直接の親コミットと、基準の検証記録を一致させられる。
3. `.local-work/p0/q382-verify/` に使用した検証手順がある。新候補用に複製し、親コミット、基準ツリー、意図した台帳の差分を設定する。対象回帰、全回帰、規則集計を PostgreSQL 18.7・19.0 × 通常 Bookworm・Unicode 同期で通す。成功した候補のコミットとツリーを固定してから `main` へ取り込み、取り込み後の実行・台帳入力の指紋も比較する。
4. 必要なローカル素材は `.local-work/p0/base/pg19.tar.gz`、`.local-work/p0/sync/`、`.local-work/p0/iso.txt`、`.local-work/p0/cor.txt`、`.local-work/p0/cor.pdf` と `docs/ISO_IEC_39075_2024.pdf`・`docs/iso39075/`。コンテナが必要なら `tools/build-test-base-image.sh` と検証手順にあるバージョン指定を確認する。

Q382 の照合用指紋

| 種別 | SHA-256 |
| --- | --- |
| 実行入力 | `de3b3d2b186622940da3f71d0eb99aef9421b03dc483a9cc491b99cf7198537b` |
| 台帳入力 | `8eac6ffabebf0400f1469e47b5e90a049b3a27d1babc6bae95bf85b33e8317a6` |

## 証拠の保管場所

プロジェクトの検証記録を `.local-work/p0/paused-handoff/evidence/` に複製した。現在の作業の記録は [current](.local-work/p0/paused-handoff/evidence/current/)、Q195 までの検証と形式監査の既存記録は [historical](.local-work/p0/paused-handoff/evidence/historical/)。[コピーの照合ログ](.local-work/p0/paused-handoff/evidence-copy-check.log) にある **49,381ファイル**と124リンクを元の記録と比較した。Q195 の確定値は [round195 の照合ログ](.local-work/p0/paused-handoff/evidence/historical/round195/integrity.log) にある。Q382 の規則台帳は [Bookworm](.local-work/p0/paused-handoff/evidence/current/q382-equal-open-conditional-scales-final/bookworm/rules.csv) と [Unicode 同期](.local-work/p0/paused-handoff/evidence/current/q382-equal-open-conditional-scales-final/paired/rules.csv) の各ファイルを参照する。

`.local-work/` とローカルの規格資料は Git 管理外にある。この Mac の `~/Git_Managed/pggql` を移す場合は、Git 履歴と作業ディレクトリ全体を一緒に引き継ぐ。
