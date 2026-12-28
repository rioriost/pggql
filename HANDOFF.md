<a id="p1-null580"></a>
## P1　正確数の中間値と単位集約・EXISTS（2026-12-29 JST）

`codex/p1-plan-470e17a` の `33c22ef` から継続した。ローカル main は `470e17a`。
検証候補 `0a3e67eef84cdf37dadb9d2e3d924495b751b994`（tree `4dd139384f839159e440aef68a862e5cf5b80fd9`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null580/0a3e67e/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-null580/0a3e67e/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した MATCH の INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §4.16.5.1 D9 と §4.16.5.2 D19

- [判定根拠](docs/iso_24_2_ja.md)と[台帳差分](.local-work/p0/p1-null580/0a3e67e/bookworm/delta.json)。
  8 規則の根拠と試験を更新した。宣言尺度、選択した実値に必要な桁数、SQL 出力時の上限を分ける。
- [回帰](test/sql/query_minimum.sql)で未選択枝を計算式にした 528 件と、小数を選ぶ 600 件を調べた。
  後者は 360 件を正確に出力し、有効な小数桁が 16,383 を超えた 240 件は出力時に 22003。
  直接式 120 件は GQL 内で比較と差の計算ができる。整数を選ぶ 900 件は INT・INT64 への変換、
  符号・ABS・MIN・MAX と NEXT の前後を含む。両方の flag が空の 150 件と任意機能の対照を区別した。
- [プランナ](src/query/plan.c)は閉じた正確数の算術式全体を検査し、単位集約から比較へ広い中間値を渡す。
  異なる尺度の選択式を含む 320 件で、OPTIONAL の行に依存しない式も検査した。
  §19.4 では行数だけを使う子の式を評価し、SQL 型と NULL 状態を保つ。DISTINCT と直接の列整列は
  行に依存しない場合に限定し、計算した整列キーには実値を渡す。90 件と GQ14 の 3 件を検査した。
- 開放属性を使う 64 件で、積の尺度の上限 32,766 と、先に 2 で割る場合の確定尺度 17,383 を区別した。
  [配布モジュールの観察](.local-work/p0/p1-null582/README.md)と[比較結果](.local-work/p0/p1-null582/check.log)。
  [修正前](.local-work/p0/p1-null571/18/aggs.log)の早すぎる 22003 が集約比較 520 件中 160 件と
  子の 288 件中 63 件で解消した。式の整列キー 144 件、NULL・警告など 240 件と既存の 504 件も照合した。
  差分の確認に使った過去の結果や、未対応の式を含む観察は合格に算入しない。

### 次の候補　§19.5 GR2～3 と §20.21 GR5

[整数の対照](.local-work/p0/p1-null583/README.md)と[再現 SQL](.local-work/p0/p1-null583/par.sql)。
尺度 16,383 の正確数と整数引数の半分を掛けた結果は、単位 MIN・MAX・SUM・AVG の直後に比較できる。
同じ式の IS NULL と IS NOT NULL は任意機能なしの 48 件で判定前に 22003。
[選択式等の対照](.local-work/p0/p1-null583/nul.sql)でも 120 件で再現した。
NULL 述語が結果を受け取った後の真理値と、受け取る前の算術の誤りを区別する。
[PG18 の試作](.local-work/p0/p1-null584/README.md)と[差分](.local-work/p0/p1-null584/source.patch)は未採用。
直接の述語で改善した範囲を再点検し、警告、空入力、ゼロ除算も含めて回帰を追加する。
[明示 CAST](.local-work/p0/p1-null583/casts.sql)と NEXT を使った任意機能の例は別に扱う。

次いで [開放属性の積](.local-work/p0/p1-null582/open.sql)を調べる。両版で 720 件中、整数属性を使った
32 件が比較や NULL 判定などの前に 22003。リテラルの 1 とノード・辺の属性にある 1 を比較し、
§4.14.4.3 L1.6 と §20.21 GR1・4～6 に照らして正確数成分の表現範囲、近似数のアンダーフロー、
欠落値、非数値の 22G03 と未評価の枝を区別する。D9・D19 と §20.21 SR2 は部分のまま。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null580/0a3e67e/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null580/0a3e67e/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null580/0a3e67e/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null580/0a3e67e/groups329.log)、[追加の数値試験](.local-work/p0/p1-null580/0a3e67e/scales.log)と[丸めの対照](.local-work/p0/p1-null580/0a3e67e/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null580/0a3e67e/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null580/0a3e67e/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
共有 ICU 72 の未検証は §24.2 の Unicode 版、UTS #10、UAX #15、UAX #31。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-null580/0a3e67e/open.csv)。モデルは合格 306・部分 50、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-null580/0a3e67e/routes.log)は
標本 150、明示指定 27、要審査 630。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null580/0a3e67e/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-null580/0a3e67e/audits.log)、
[抽出した C コード](.local-work/p0/p1-null580/0a3e67e/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null580/0a3e67e/storage.log)も通過した。
[Lean の SQL 対照](.local-work/p0/p1-null580/0a3e67e/lean-range329.log)は各版 5,142 ブロック、
5,157 比較と CAST の診断 18 組、要求の診断 19 組が一致した。
[Lean と各版の型比較](.local-work/p0/p1-null580/0a3e67e/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null580/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 409.3 MiB を削除した。
[削除記録](.local-work/p0/p1-null580/0a3e67e/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null580/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
[補助照合](.local-work/p0/p1-null580/verify157.py)は同じトランザクションに追加された
2 ブロックも名前と SHA-256 で確認するように更新し、両版で再実行した。
[セッション検査](.local-work/p0/p1-null580/verify122.py)は全構成の TAP ログ保存後に再実行した。
試作の中間生成物 217.7 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-null580/storage71.sh)、[配布物](.local-work/p0/p1-null580/supplement69.sh)、
[型比較](.local-work/p0/p1-null580/type119.sh)、[libpq](.local-work/p0/p1-null580/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null580/client133.sh)、[単位 AVG](.local-work/p0/p1-null580/client135.sh)、[広い尺度](.local-work/p0/p1-null580/client139.sh)、[集約の中間値](.local-work/p0/p1-null580/client140.sh)、[極値と BOOL](.local-work/p0/p1-null580/client144.sh)、[論理式と診断](.local-work/p0/p1-null580/client147.sh)、[積と比較位置](.local-work/p0/p1-null580/client151.sh)、[単位極値](.local-work/p0/p1-null580/client154.sh)、[投影と変換](.local-work/p0/p1-null580/client157.sh)、[グループ集約](.local-work/p0/p1-null580/client159.sh)、[極値と比較相手](.local-work/p0/p1-null580/client164.sh)、[長さと単位極値](.local-work/p0/p1-null580/client169.sh)、[独立した算術式](.local-work/p0/p1-null580/client174.sh)、[極値を含む比較](.local-work/p0/p1-null580/client181.sh)、[積と集約](.local-work/p0/p1-null580/client186.sh)、[固定の加減算](.local-work/p0/p1-null580/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null580/client197.sh)、[参照プロパティ](.local-work/p0/p1-null580/client201.sh)、[行数の検査](.local-work/p0/p1-null580/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null580/count206.sh)、[参照の診断](.local-work/p0/p1-null580/client214.sh)、[分離水準](.local-work/p0/p1-null580/client218.sh)、[取引回復](.local-work/p0/p1-null580/client222.sh)、[接続の分離](.local-work/p0/p1-null580/client228.sh)、[参照と重複排除](.local-work/p0/p1-null580/client233.sh)、[要求引数の型族](.local-work/p0/p1-null580/client238.sh)、[要求引数の宣言](.local-work/p0/p1-null580/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-null580/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-null580/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-null580/client262.sh)、[符号と選択式](.local-work/p0/p1-null580/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-null580/client275.sh)、[集約引数の宣言](.local-work/p0/p1-null580/client289.sh)、[極値の外側の算術](.local-work/p0/p1-null580/client297.sh)、[別名の数値引数](.local-work/p0/p1-null580/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-null580/client311.sh)、[異名引数の比較](.local-work/p0/p1-null580/client316.sh)、[暗黙比較](.local-work/p0/p1-null580/client325.sh)、[数値リテラル](.local-work/p0/p1-null580/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-null580/client345.sh)、[単位集約](.local-work/p0/p1-null580/client354.sh)、[算術の長さ](.local-work/p0/p1-null580/client365.sh)、[符号付きの単位極値](.local-work/p0/p1-null580/client374.sh)、[整数変換と比較](.local-work/p0/p1-null580/client381.sh)、[暗黙比較と集約引数](.local-work/p0/p1-null580/client391.sh)、[単純 CASE の単位極値](.local-work/p0/p1-null580/client400.sh)、[整数と広い正確数](.local-work/p0/p1-null580/client408.sh)、[参照型と集約](.local-work/p0/p1-null580/client416.sh)、[検索 CASE と値の継承](.local-work/p0/p1-null580/client424.sh)、[補助監査](.local-work/p0/p1-null580/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `ba705c4deafc1198aea4e8cebdd0e3aa5c495ea864d99b96fa9b2e200c056a37`
- ソースアーカイブ `c6707fb7e7c7adebbea638e216ab6f256667509a890809bf389b7286b37c7b1e`
- 実行入力 `c9668fc3c22b15097eb0a5fe4e951be1661efe6fea86519bf7c0a3368a0efe41`
- 台帳入力 `c5b7c526e2a50d8cc830e4b4df92e9038800ddd1a0afabba2856f803c59225e2`
- [証拠一覧](.local-work/p0/p1-null580/evidence.sha256) `58a9e3bbaeacdb5375230031e9aa9438b23f4b5f8df9da716c72ef680928632c`

<a id="p1-null568"></a>
## P1　値の同一性と数値の代入可否（2026-12-29 JST）

`codex/p1-plan-470e17a` の `55b10b8` から継続した。ローカル main は `470e17a`。
検証候補 `54c3d1491b68f4298609621ecf9d67b29ae17e9c`（tree `78db87e58b9f175600f089bd9b841414cbecec6f`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null568/54c3d14/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-null568/54c3d14/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した MATCH の INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §22.11 GR2 と §4.16.5.2 D15

- [判定根拠](docs/iso_24_2_ja.md)と[台帳差分](.local-work/p0/p1-null568/54c3d14/bookworm/delta.json)。
  最低適合でこの 2 件を部分から合格に変更した。§22.11 GR1 は試験の追加のみ。実行コードの変更はない。
- [条件式の回帰](test/sql/query_type_resolution.sql)の `identity_copies` では
  9 組の引数、NULL の全配置、単位行・空入力・匿名反復と RETURN の 3 形式で計 432 件を確認した。
  正確数と近似数は数値が等しくても同一でない。比較結果に加えて、各出力を元の引数と別々に照合した。
  [端点の回帰](test/sql/query_minimum.sql)の `open_model_probe` では方向指定なしで平行辺 2 本は 4 件、
  ループは 1 件になった。欄名で対応する作業行、参照の世代と正準名の検査も結び付けた。
- [型検査](test/types.c)では通常代入の数値族を双方向に調べ、IV011 の文字列と真偽値を負の対照とした。
  [数値の回帰](test/sql/query_type_propagation.sql)は計算した静的な選択式と開放属性の二つの商を検査する。
  静的な混合 CASE は結果型への変換が先行する。動的な商の明示結合は GV65 の対照。
  §22.10 の格納代入、§4.17.3 D3～5 の全経路、§22.12 GR2 の重複判定と区別した。
- [追加検査](.local-work/p0/p1-null570/README.md)は各版の Bookworm 配布モジュールで実行した。
  [値 960 件・NULL 768 件](.local-work/p0/p1-null570/audit.log)、
  [宣言と出力 6,480 件・整数の選択式など 1,920 件](.local-work/p0/p1-null570/check.log)を照合。
  選択式内の縦方向集約 480 件は 42000 を確認した。予約語を使った予備試験と
  AVG の期待尺度に ID096 の上限を適用しなかった途中版を成功数から外した。
- [選ぶ側を小数とした追加検査](.local-work/p0/p1-null570/fraction.sql)では正負の積と
  単位集約を含む各版 600 件を照合した。うち 360 件は SQL の値と尺度が一致し、
  240 件は有効な小数桁が 16,383 桁を超え、公開時に 22003 となった。
  直接式 120 件は公開前の比較と減算に成功した。4構成の正式回帰にはまだ含めていない。

### 次の候補　§4.16.5.2 D19 と §4.16.5.1 D9

[計算した別枝](.local-work/p0/p1-null570/verified.sql)と
[整数 CAST の対照](.local-work/p0/p1-null570/ints.sql)および小数の検査を回帰に移す。
未選択枝が決める尺度と、実値が必要とする小数桁数を区別する。16,383 桁の境界前後で
計算した積を直接、CASE、COALESCE、単位集約に通し、SQL に渡す前の比較・減算と
公開時の値・22003 を照合する。開放属性の既知の宣言上限と実行時まで保留する尺度を
混同しない。GA05、GV12、GQ20、GF01 と明示的な動的結合は任意機能の対照とする。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null568/54c3d14/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null568/54c3d14/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null568/54c3d14/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null568/54c3d14/groups329.log)、[追加の数値試験](.local-work/p0/p1-null568/54c3d14/scales.log)と[丸めの対照](.local-work/p0/p1-null568/54c3d14/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null568/54c3d14/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null568/54c3d14/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
共有 ICU 72 の未検証は §24.2 の Unicode 版、UTS #10、UAX #15、UAX #31。
追加の 1 件は §23.1 D9。新たに個別の 2 件が合格した。

[部分 117 件](.local-work/p0/p1-null568/54c3d14/open.csv)。モデルは合格 306・部分 50、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-null568/54c3d14/routes.log)は
標本 150、明示指定 27、要審査 630。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null568/54c3d14/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-null568/54c3d14/audits.log)、
[抽出した C コード](.local-work/p0/p1-null568/54c3d14/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null568/54c3d14/storage.log)も通過した。
[Lean の SQL 対照](.local-work/p0/p1-null568/54c3d14/lean-range329.log)は各版 5,142 ブロック、
5,157 比較と CAST の診断 18 組、要求の診断 19 組が一致した。
[Lean と各版の型比較](.local-work/p0/p1-null568/54c3d14/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null568/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 409.2 MiB を削除した。
[削除記録](.local-work/p0/p1-null568/54c3d14/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null568/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
試作の中間生成物 61.9 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-null568/storage71.sh)、[配布物](.local-work/p0/p1-null568/supplement69.sh)、
[型比較](.local-work/p0/p1-null568/type119.sh)、[libpq](.local-work/p0/p1-null568/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null568/client133.sh)、[単位 AVG](.local-work/p0/p1-null568/client135.sh)、[広い尺度](.local-work/p0/p1-null568/client139.sh)、[集約の中間値](.local-work/p0/p1-null568/client140.sh)、[極値と BOOL](.local-work/p0/p1-null568/client144.sh)、[論理式と診断](.local-work/p0/p1-null568/client147.sh)、[積と比較位置](.local-work/p0/p1-null568/client151.sh)、[単位極値](.local-work/p0/p1-null568/client154.sh)、[投影と変換](.local-work/p0/p1-null568/client157.sh)、[グループ集約](.local-work/p0/p1-null568/client159.sh)、[極値と比較相手](.local-work/p0/p1-null568/client164.sh)、[長さと単位極値](.local-work/p0/p1-null568/client169.sh)、[独立した算術式](.local-work/p0/p1-null568/client174.sh)、[極値を含む比較](.local-work/p0/p1-null568/client181.sh)、[積と集約](.local-work/p0/p1-null568/client186.sh)、[固定の加減算](.local-work/p0/p1-null568/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null568/client197.sh)、[参照プロパティ](.local-work/p0/p1-null568/client201.sh)、[行数の検査](.local-work/p0/p1-null568/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null568/count206.sh)、[参照の診断](.local-work/p0/p1-null568/client214.sh)、[分離水準](.local-work/p0/p1-null568/client218.sh)、[取引回復](.local-work/p0/p1-null568/client222.sh)、[接続の分離](.local-work/p0/p1-null568/client228.sh)、[参照と重複排除](.local-work/p0/p1-null568/client233.sh)、[要求引数の型族](.local-work/p0/p1-null568/client238.sh)、[要求引数の宣言](.local-work/p0/p1-null568/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-null568/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-null568/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-null568/client262.sh)、[符号と選択式](.local-work/p0/p1-null568/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-null568/client275.sh)、[集約引数の宣言](.local-work/p0/p1-null568/client289.sh)、[極値の外側の算術](.local-work/p0/p1-null568/client297.sh)、[別名の数値引数](.local-work/p0/p1-null568/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-null568/client311.sh)、[異名引数の比較](.local-work/p0/p1-null568/client316.sh)、[暗黙比較](.local-work/p0/p1-null568/client325.sh)、[数値リテラル](.local-work/p0/p1-null568/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-null568/client345.sh)、[単位集約](.local-work/p0/p1-null568/client354.sh)、[算術の長さ](.local-work/p0/p1-null568/client365.sh)、[符号付きの単位極値](.local-work/p0/p1-null568/client374.sh)、[整数変換と比較](.local-work/p0/p1-null568/client381.sh)、[暗黙比較と集約引数](.local-work/p0/p1-null568/client391.sh)、[単純 CASE の単位極値](.local-work/p0/p1-null568/client400.sh)、[整数と広い正確数](.local-work/p0/p1-null568/client408.sh)、[参照型と集約](.local-work/p0/p1-null568/client416.sh)、[検索 CASE と値の継承](.local-work/p0/p1-null568/client424.sh)、[補助監査](.local-work/p0/p1-null568/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `49ca927259aaa7d1dc990a7f31c646e169911790a56f2eaab16f9eef190837ce`
- ソースアーカイブ `d0f097ecf04e7a16df44b9567c568fe3f63799f83ce3345917470c9edb4752af`
- 実行入力 `e458777c0b73e226a77ceea88e6cb0c603aa438ae521f505d6fe8034174efe3c`
- 台帳入力 `ee849fd2b74efcccc498b3c195f2e4fed5bf13b46c85c43953bc502d7644a0c1`
- [証拠一覧](.local-work/p0/p1-null568/evidence.sha256) `aa1667a3b16095cea53191272b0a5080bf26dcf4cfec0e45d501ae51566b2565`

<a id="p1-null560"></a>
## P1　数値の同一性と重複排除、空のフィールドを伴う投影（2026-12-28 JST）

`codex/p1-plan-470e17a` の `a502660` から継続した。ローカル main は `470e17a`。
検証候補 `1b6b36612a24bfa4cb5746585bc54a7a0c84b08a`（tree `07f568c0fe056ea428d33fa9fc3bfe9ee1154b5a`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null560/1b6b366/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-null560/1b6b366/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した MATCH の INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §22.11 GR2、§22.12 GR2 と §14.11 GR4

- 正確数 `1.00` と近似数 `1e0` は種類が違うが数値は等しく、DISTINCT で 1 行になる。
  正確数 `0.1` と近似数 `0.1e0` は同じ JSONB に見えても数値が異なる。
  [修正前](.local-work/p0/p1-null552/18/tree.log)は `{a:n.a,z:[]}` を NEXT に渡すと
  近似数の型を失い、別の値まで 1 行にまとめていた。
- [プランナ](src/query/plan.c)で固定のレコード内の空リストや空レコードを構成情報から復元し、
  他の欄の数値の種類を保持する。終端 DISTINCT の NEXT 入力と明示グループにも適用した。
  §16.15 GR1 に従い比較不能な固定キーでは 22G04 を確認した。
  可変長の子を持つ行を固定幅と判定した[試作](.local-work/p0/p1-null557/README.md)を改め、
  入れ子の末尾をたどって判定する。長さが異なる LIST の比較可能性全般は未確定。
- [追加回帰](test/sql/query_type_resolution.sql)の `numeric_identity_parameters` は
  匿名 MATCH 等 36 件の行数と送信値を確認し、両方のフラグ検査で追加機能の報告なし。
  `numeric_identity_frames` は型の配置を逆にした 2 列で、入力にあった行が丸ごと残ることを検査した。
  名前付きの先頭 MATCH、NEXT、明示 GROUP BY、構成値、型述語を含む検査は任意機能の対照。
- [配布モジュールの数値検査](.local-work/p0/p1-null562/README.md)では
  [両版各 1,800 件](.local-work/p0/p1-null562/check.log)を分数による計算と照合した。
  72 組中 32 組は同値。符号付きゼロ、0.1 の前後、2^53 付近、最小非正規数、最大有限値を含む。
- [パラメーター対照](.local-work/p0/p1-null563/README.md)では両版で
  [値 960 件と NULL の配置 768 件](.local-work/p0/p1-null563/audit.log)を確認した。
  受取型の指定を誤った試験、予約語を別名とした試験と途中版は成功数に含めていない。
  [台帳差分](.local-work/p0/p1-null560/1b6b366/bookworm/delta.json)は
  §14.11 GR4、§22.11 GR1～2、§22.12 GR2 の試験または根拠のみ。
  §22.11 GR2・§22.12 GR2 は部分を維持した。

### 次の候補　§22.11 GR2 の適用範囲と §4.16.5.2 D15

[値の同一性](docs/iso_24_2_ja.md)では、§3.6.6 の変換後の代入、§4.3.5 の端点、
作業行のフィールドごとの対応を確認する。明示的な構成値を含まない最低適合でも行は残る。
[反復と列順の予備試験](.local-work/p0/p1-null563/checkval.sql)と
[NULL の対照](.local-work/p0/p1-null563/nulls.sql)を回帰に移し、
既存の参照・作業行の検査と Lean の `record_identity` の前提を照合する。
日時値を含む投影と空レコードを含む選択式の反例は別に残す。任意機能の失敗だけで
最低適合の判定を決めない。§22.12 の整列・複合比較や §4.17.3 の全経路も独立に扱う。
D15 では計算値、IV011、暗黙の LET、式・作業欄・公開欄の数値成分を分類し、
通常代入と §20.7 GR2 の暗黙 CAST、§22.10 の格納代入を区別する。


[Lean の SQL 対照](.local-work/p0/p1-null560/1b6b366/lean-range329.log)は各版 5,142 ブロック、
5,157 比較と CAST の診断 18 組、要求の診断 19 組が一致した。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null560/1b6b366/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null560/1b6b366/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null560/1b6b366/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null560/1b6b366/groups329.log)、[追加の数値試験](.local-work/p0/p1-null560/1b6b366/scales.log)と[丸めの対照](.local-work/p0/p1-null560/1b6b366/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null560/1b6b366/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,207 / 1,326 | 119 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,203 / 1,326 | 119 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null560/1b6b366/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,206、部分 119、未検証 0。追加対照は合格 1,202、部分 119、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 119 件](.local-work/p0/p1-null560/1b6b366/open.csv)。モデルは合格 305・部分 51、
意味論は合格 1,197・部分 117。[807 方向](.local-work/p0/p1-null560/1b6b366/routes.log)は
標本 150、明示指定 27、要審査 630。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null560/1b6b366/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-null560/1b6b366/audits.log)、
[抽出した C コード](.local-work/p0/p1-null560/1b6b366/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null560/1b6b366/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-null560/1b6b366/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null560/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 409.0 MiB を削除した。
[削除記録](.local-work/p0/p1-null560/1b6b366/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null560/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
試作の中間生成物 155.3 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-null560/storage71.sh)、[配布物](.local-work/p0/p1-null560/supplement69.sh)、
[型比較](.local-work/p0/p1-null560/type119.sh)、[libpq](.local-work/p0/p1-null560/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null560/client133.sh)、[単位 AVG](.local-work/p0/p1-null560/client135.sh)、[広い尺度](.local-work/p0/p1-null560/client139.sh)、[集約の中間値](.local-work/p0/p1-null560/client140.sh)、[極値と BOOL](.local-work/p0/p1-null560/client144.sh)、[論理式と診断](.local-work/p0/p1-null560/client147.sh)、[積と比較位置](.local-work/p0/p1-null560/client151.sh)、[単位極値](.local-work/p0/p1-null560/client154.sh)、[投影と変換](.local-work/p0/p1-null560/client157.sh)、[グループ集約](.local-work/p0/p1-null560/client159.sh)、[極値と比較相手](.local-work/p0/p1-null560/client164.sh)、[長さと単位極値](.local-work/p0/p1-null560/client169.sh)、[独立した算術式](.local-work/p0/p1-null560/client174.sh)、[極値を含む比較](.local-work/p0/p1-null560/client181.sh)、[積と集約](.local-work/p0/p1-null560/client186.sh)、[固定の加減算](.local-work/p0/p1-null560/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null560/client197.sh)、[参照プロパティ](.local-work/p0/p1-null560/client201.sh)、[行数の検査](.local-work/p0/p1-null560/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null560/count206.sh)、[参照の診断](.local-work/p0/p1-null560/client214.sh)、[分離水準](.local-work/p0/p1-null560/client218.sh)、[取引回復](.local-work/p0/p1-null560/client222.sh)、[接続の分離](.local-work/p0/p1-null560/client228.sh)、[参照と重複排除](.local-work/p0/p1-null560/client233.sh)、[要求引数の型族](.local-work/p0/p1-null560/client238.sh)、[要求引数の宣言](.local-work/p0/p1-null560/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-null560/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-null560/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-null560/client262.sh)、[符号と選択式](.local-work/p0/p1-null560/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-null560/client275.sh)、[集約引数の宣言](.local-work/p0/p1-null560/client289.sh)、[極値の外側の算術](.local-work/p0/p1-null560/client297.sh)、[別名の数値引数](.local-work/p0/p1-null560/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-null560/client311.sh)、[異名引数の比較](.local-work/p0/p1-null560/client316.sh)、[暗黙比較](.local-work/p0/p1-null560/client325.sh)、[数値リテラル](.local-work/p0/p1-null560/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-null560/client345.sh)、[単位集約](.local-work/p0/p1-null560/client354.sh)、[算術の長さ](.local-work/p0/p1-null560/client365.sh)、[符号付きの単位極値](.local-work/p0/p1-null560/client374.sh)、[整数変換と比較](.local-work/p0/p1-null560/client381.sh)、[暗黙比較と集約引数](.local-work/p0/p1-null560/client391.sh)、[単純 CASE の単位極値](.local-work/p0/p1-null560/client400.sh)、[整数と広い正確数](.local-work/p0/p1-null560/client408.sh)、[参照型と集約](.local-work/p0/p1-null560/client416.sh)、[検索 CASE と値の継承](.local-work/p0/p1-null560/client424.sh)、[補助監査](.local-work/p0/p1-null560/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `6a3ebe5c50b5666e0a01591cb5e905b81dac706170901255c9e2ea8210761d5b`
- ソースアーカイブ `05b18e8b0f226397362c834c56e3c6f4ca23391027c9222eefb2d23fe96c354f`
- 実行入力 `172da80e34ec2378d7a1a8e0da21490f77bb68927af5cf203af403884ec5f132`
- 台帳入力 `dcb4c0014264639c1eaba4d5625b5c2af9a85ceca7de131d855915664c42e1f5`
- [証拠一覧](.local-work/p0/p1-null560/evidence.sha256) `d74354c1c082431da358fa15a6a6a5c66e55d54e6a4cb9f83ce8999cb2823c4c`

<a id="p1-null548"></a>
## P1　開放プロパティの変換元と自然結合の型候補（2026-12-28 JST）

`codex/p1-plan-470e17a` の `cc1a94f` から継続した。ローカル main は `470e17a`。
検証候補 `3130b0b7689e6dec92d1263e9536537033f816ff`（tree `8ecc4e641fe09ff1d229819b2ced75374e6847aa`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null548/3130b0b/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-null548/3130b0b/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した MATCH の INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §4.12.6 D1～2、§4.14.1 D3 と §22.20

- [IV011 の変換元](src/query/property.c)は JSONB 化の前に値を読み取る。正確数の選択を維持し、
  真偽値は BOOLEAN、文字列は符号位置数 n に対する STRING(0,max(1,n)) とする。
  §22.20 SR5(f) と IW021 に従い最大長、次いで最小長を比べる。近似数は丸めずに
  表せるときだけ FLOAT32、他は FLOAT64。代入時の値域検査と区別した。
  [型の検査](test/types.c)と[回帰](test/sql/query_type_resolution.sql)では
  空文字、埋め込みゼロ、結合文字、浮動小数点の境界、直接式、CASE、COALESCE、NEXT を扱う。
- [配布用の追加検査](.local-work/p0/p1-null550/README.md)では両版とも
  [近似数 1,711 件](.local-work/p0/p1-null550/check.log)中 570 件が FLOAT32。
  ±2^e（−149～127）と隣接値を含む。文字列 33 件、真偽値 2 件、
  [正確数 334 件](.local-work/p0/p1-null550/source.log)も独立の計算と一致した。
- §20.9 GR3 の集約結果の型族と、§4.14.4 で生成する CASE の変換先は別に扱う。
  近似数の文字列化と U+0000 の PostgreSQL text への変換は未対応。
  参照、作業レコード、すべての使用箇所は確定していない。上記 3 件は部分を維持する。
- `2a15a00` は WP ハーネスから引数型が見えず[中止](.local-work/p0/p1-null542/README.md)。
  [前方宣言](src/query/query.h)を加えた候補で全構成を再ビルドした。

### §4.3.6 D20・D24 を部分に戻した理由

[順位の循環](docs/iso_24_2_ja.md)を同じノードまたは辺を含む作業行でも確認した。
`join_record_candidates` では一欄の行が四つの閉鎖レコード型すべてに属する。
§22.20 SR5 の数値と文字列の優先順位が共用型を介して循環し、全候補を順序付けられない。
これらの型を §4.12.6 の候補から外せるかは未確定。宣言型が決まった場合の
§4.15.4 D13 の試験だけでは、最特定型を前提とする自然結合の要件を満たすとはいえない。
結合の実行動作は変更していない。[台帳差分](.local-work/p0/p1-null548/3130b0b/bookworm/delta.json)は
上記 2 件の判定と、計 5 件の根拠・試験である。

### 次の候補　§22.11 GR2(d)、§22.12 GR2 と §14.11 GR4

[配布用の予備試験](.local-work/p0/p1-null551/README.md)で正確数 1.00 と近似数 1e0 を
逆の順に持つ 2 欄を用意した。[各版の単一列 40 件と複数列 56 件](.local-work/p0/p1-null551/check.log)で、
通常投影では両方の型が残り、DISTINCT と GROUP BY では各組が 1 行になった。
残った型の組み合わせは入力に存在した。選択される特定の行を固定せず、
型の保持と重複排除を独立に回帰で確認する。任意機能を含む予備試験を最低適合に算入しない。


[Lean の SQL 対照](.local-work/p0/p1-null548/3130b0b/lean-range329.log)は各版 5,142 ブロック、
5,157 比較と CAST の診断 18 組、要求の診断 19 組が一致した。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null548/3130b0b/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null548/3130b0b/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null548/3130b0b/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null548/3130b0b/groups329.log)、[追加の数値試験](.local-work/p0/p1-null548/3130b0b/scales.log)と[丸めの対照](.local-work/p0/p1-null548/3130b0b/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null548/3130b0b/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,207 / 1,326 | 119 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,203 / 1,326 | 119 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null548/3130b0b/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,206、部分 119、未検証 0。追加対照は合格 1,202、部分 119、未検証 4。
追加の 1 件は §23.1 D9。§4.3.6 D20・D24 を合格から部分に戻した。

[部分 119 件](.local-work/p0/p1-null548/3130b0b/open.csv)。モデルは合格 305・部分 51、
意味論は合格 1,197・部分 117。[807 方向](.local-work/p0/p1-null548/3130b0b/routes.log)は
標本 150、明示指定 27、要審査 630。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null548/3130b0b/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-null548/3130b0b/audits.log)、
[抽出した C コード](.local-work/p0/p1-null548/3130b0b/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null548/3130b0b/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-null548/3130b0b/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null548/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 408.9 MiB を削除した。
[削除記録](.local-work/p0/p1-null548/3130b0b/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null548/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査・試作・棄却候補の中間生成物 102.9 MiB と再生成を確認した試験入力 10.4 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-null548/storage71.sh)、[配布物](.local-work/p0/p1-null548/supplement69.sh)、
[型比較](.local-work/p0/p1-null548/type119.sh)、[libpq](.local-work/p0/p1-null548/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null548/client133.sh)、[単位 AVG](.local-work/p0/p1-null548/client135.sh)、[広い尺度](.local-work/p0/p1-null548/client139.sh)、[集約の中間値](.local-work/p0/p1-null548/client140.sh)、[極値と BOOL](.local-work/p0/p1-null548/client144.sh)、[論理式と診断](.local-work/p0/p1-null548/client147.sh)、[積と比較位置](.local-work/p0/p1-null548/client151.sh)、[単位極値](.local-work/p0/p1-null548/client154.sh)、[投影と変換](.local-work/p0/p1-null548/client157.sh)、[グループ集約](.local-work/p0/p1-null548/client159.sh)、[極値と比較相手](.local-work/p0/p1-null548/client164.sh)、[長さと単位極値](.local-work/p0/p1-null548/client169.sh)、[独立した算術式](.local-work/p0/p1-null548/client174.sh)、[極値を含む比較](.local-work/p0/p1-null548/client181.sh)、[積と集約](.local-work/p0/p1-null548/client186.sh)、[固定の加減算](.local-work/p0/p1-null548/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null548/client197.sh)、[参照プロパティ](.local-work/p0/p1-null548/client201.sh)、[行数の検査](.local-work/p0/p1-null548/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null548/count206.sh)、[参照の診断](.local-work/p0/p1-null548/client214.sh)、[分離水準](.local-work/p0/p1-null548/client218.sh)、[取引回復](.local-work/p0/p1-null548/client222.sh)、[接続の分離](.local-work/p0/p1-null548/client228.sh)、[参照と重複排除](.local-work/p0/p1-null548/client233.sh)、[要求引数の型族](.local-work/p0/p1-null548/client238.sh)、[要求引数の宣言](.local-work/p0/p1-null548/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-null548/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-null548/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-null548/client262.sh)、[符号と選択式](.local-work/p0/p1-null548/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-null548/client275.sh)、[集約引数の宣言](.local-work/p0/p1-null548/client289.sh)、[極値の外側の算術](.local-work/p0/p1-null548/client297.sh)、[別名の数値引数](.local-work/p0/p1-null548/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-null548/client311.sh)、[異名引数の比較](.local-work/p0/p1-null548/client316.sh)、[暗黙比較](.local-work/p0/p1-null548/client325.sh)、[数値リテラル](.local-work/p0/p1-null548/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-null548/client345.sh)、[単位集約](.local-work/p0/p1-null548/client354.sh)、[算術の長さ](.local-work/p0/p1-null548/client365.sh)、[符号付きの単位極値](.local-work/p0/p1-null548/client374.sh)、[整数変換と比較](.local-work/p0/p1-null548/client381.sh)、[暗黙比較と集約引数](.local-work/p0/p1-null548/client391.sh)、[単純 CASE の単位極値](.local-work/p0/p1-null548/client400.sh)、[整数と広い正確数](.local-work/p0/p1-null548/client408.sh)、[参照型と集約](.local-work/p0/p1-null548/client416.sh)、[検索 CASE と値の継承](.local-work/p0/p1-null548/client424.sh)、[補助監査](.local-work/p0/p1-null548/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `07f9f21413d30152add5eb1539ac0358d64b21ca56840ce2970677e23bad9b6f`
- ソースアーカイブ `6ecea0c29c4e4d0ad8a071c510a49e8d0113fefd9247047354382be66eb049cc`
- 実行入力 `07616bf7526716e0fc898e088e4c060351caf9c917dfe151dbae51b405f6c006`
- 台帳入力 `c1edffac185448d9956b37f5178329e67bd20929be125e8ecb9e0d5389335155`
- [証拠一覧](.local-work/p0/p1-null548/evidence.sha256) `cd86c949cfbe39024cef8b7d059885e8c9fd4417b712ab288d682bd1ff6eec70`

<a id="p1-null528"></a>
## P1　正確数の変換元、NEXT の比較と広い宣言尺度（2026-12-28 JST）

`codex/p1-plan-470e17a` の `9fdd5f1` から継続した。ローカル main は `470e17a`。
検証候補 `092f8d58ffd96818493b5322f979f4a16a56c463`（tree `a79adf1f75f30493c3e68d90e95f5bdad701454f`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null528/092f8d5/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-null528/092f8d5/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した MATCH の INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §4.12.6 D1～2、§22.20 SR5(h) と §20.8 GR4(b),(j)

- [正確数の変換元](src/query/property.c)では、整数部の桁数 k と必要な最小尺度 s から
  DECIMAL(max(1,k+s),s) を求める。尺度 0 のときは値域に収まる符号付き・符号なし
  整数と実効精度を比べる。INT64 と UINT(18) の同順位は IW021 に従う。
  [型を読み出す検査](test/types.c)と[回帰](test/sql/query_type_resolution.sql)で
  整数の境界 72 値と末尾ゼロを含む値、精度 147,455 と尺度 16,383 の端を比較した。
- [構文解析](src/query/parse.c)と[計画](src/query/plan.c)で、文字列化まで変換元の
  タグまたは静的な尺度を保持する。開放プロパティの `7.2500` は `7.25`、静的な
  DECIMAL(6,4) の同値は `7.2500`。数値が収まらなければ 22001。未選択枝は評価しない。
  NULL 値は GR2 で先に扱う。GV71 なしの ID085 とリテラルの文脈型は区別する。
  明示 CAST は GA05 の対照。生成 CASE の算術の変換先を最特定型から決める変更はしていない。
- `fa372c0` は SET 後の文字列 CAST も複合式にしたため、6 構成の query_graph_ddl で
  0A000 となり[棄却](.local-work/p0/p1-null525/README.md)した。後続 4 本の失敗は
  拡張が残った影響。更新文の直接投影に限り従来のプロパティ参照への変換を維持した。
  一部の補助試験と集計の待機を停止し、修正候補を全構成で再ビルドした。

### §4.16.5.1 D9、§20.21 SR2 と §21.2 SR67(b)

- NEXT の公開列で数値型が確定していれば、単項符号を介しても比較相手の NULL に
  その宣言型の NULL 許容版を与える。実際の値が NULL でも同じ。尺度 16,383 と
  1 の積やその AVG は宣言尺度 16,384 のまま、値を表せる場合に限り格納尺度を
  16,383 にできる。文字列化では末尾ゼロを復元して長さを調べる。
- [両版の配布モジュールの補助試験](.local-work/p0/p1-null530/README.md)で
  [各 334 値の変換元](.local-work/p0/p1-null530/source.log)と
  [各 288 件の算術](.local-work/p0/p1-null530/arith.log)が独立の期待値と一致した。
  [文字列化と比較](.local-work/p0/p1-null530/probe.log)では各版 320 件のうち
  9fdd5f1 から 224 件が変化した。別の既存 CAST 96 件では 16 件が 42804 から成功に変わった。
  比較の宣言型は直接 36 件が維持され、NEXT の 108 件では fa372c0 で欠けていた注釈がすべて期待型に一致した。
  直接の比較だけが両形式の gql.flag で空。NEXT は GQ20。広い尺度の 108 件には
  集約を直接 CAST に入れると 42000 になる 36 件を含む。FLOAT64 からの文字列化も
  42804 のままであり、これらの観測を合格件数には加えない。
- [台帳差分](.local-work/p0/p1-null528/092f8d5/bookworm/delta.json)は
  §4.12.6 D1～2、§4.16.5.1 D9、§20.21 SR2、§21.2 SR67 の試験と根拠だけ。
  動的な尺度や全式の文脈型が確定したとはいえず、5 件とも部分を維持した。

[補助検査の初回集計](.local-work/p0/p1-null532/README.md)では PG19 の数値試験の
ログ出力が終わる前に集計を開始し、完了後に再照合した。別の bool101 にも
整数を文字列に変換する 8 件があり、旧期待値 42804 が残っていた。
[比較処理の差分](.local-work/p0/p1-null532/verify102.diff)を保存し、元の SQL と
診断位置を照合した上で、[各版 759 件](.local-work/p0/p1-null532/check.log)を再確認した。

### 次の候補　§4.12.6 D1～2 と §4.14.1 D3

IV011 の残る BOOLEAN、STRING、FLOAT で、格納タグ、値を含む静的型、§22.20 の先頭を分けて調べる。
[配布モジュールの事前検査](.local-work/p0/p1-null531/check.py)では
[各版とも](.local-work/p0/p1-null531/check.log) FLOAT 49 件中 16 件が丸めなしで FLOAT32 に属した。
±0、最小非正規値とその半分、2^24+1、0.1、最大有限値の近傍を含む。STRING は空文字、
埋め込みゼロ、結合列、長さの上下限を含む 33 件、BOOLEAN は 2 件の所属判定が一致した。
この検査は型の選択順や全使用箇所を検証していない。
§20.9 GR3 で必要な区別と、§4.14.4 の生成 CASE による変換先の選択を照合する。
参照型と作業レコードでは §4.3.6 D20、§4.15.4 と既存の閉鎖レコードの順位循環も検討する。
IV011 の静的成分だけで §4.12.6 全体を合格にしない。

[Lean の SQL 対照](.local-work/p0/p1-null528/092f8d5/lean-range329.log)は各版 5,142 ブロック、
5,157 比較と CAST の診断 18 組、要求の診断 19 組が一致した。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null528/092f8d5/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null528/092f8d5/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null528/092f8d5/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null528/092f8d5/groups329.log)、[追加の数値試験](.local-work/p0/p1-null528/092f8d5/scales.log)と[丸めの対照](.local-work/p0/p1-null528/092f8d5/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null528/092f8d5/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null528/092f8d5/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-null528/092f8d5/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-null528/092f8d5/routes.log)は
標本 150、明示指定 27、要審査 630。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null528/092f8d5/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-null528/092f8d5/audits.log)、
[抽出した C コード](.local-work/p0/p1-null528/092f8d5/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null528/092f8d5/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-null528/092f8d5/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null528/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 408.8 MiB を削除した。
[削除記録](.local-work/p0/p1-null528/092f8d5/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null528/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査・試作・棄却候補の中間生成物 617.4 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-null528/storage71.sh)、[配布物](.local-work/p0/p1-null528/supplement69.sh)、
[型比較](.local-work/p0/p1-null528/type119.sh)、[libpq](.local-work/p0/p1-null528/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null528/client133.sh)、[単位 AVG](.local-work/p0/p1-null528/client135.sh)、[広い尺度](.local-work/p0/p1-null528/client139.sh)、[集約の中間値](.local-work/p0/p1-null528/client140.sh)、[極値と BOOL](.local-work/p0/p1-null528/client144.sh)、[論理式と診断](.local-work/p0/p1-null528/client147.sh)、[積と比較位置](.local-work/p0/p1-null528/client151.sh)、[単位極値](.local-work/p0/p1-null528/client154.sh)、[投影と変換](.local-work/p0/p1-null528/client157.sh)、[グループ集約](.local-work/p0/p1-null528/client159.sh)、[極値と比較相手](.local-work/p0/p1-null528/client164.sh)、[長さと単位極値](.local-work/p0/p1-null528/client169.sh)、[独立した算術式](.local-work/p0/p1-null528/client174.sh)、[極値を含む比較](.local-work/p0/p1-null528/client181.sh)、[積と集約](.local-work/p0/p1-null528/client186.sh)、[固定の加減算](.local-work/p0/p1-null528/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null528/client197.sh)、[参照プロパティ](.local-work/p0/p1-null528/client201.sh)、[行数の検査](.local-work/p0/p1-null528/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null528/count206.sh)、[参照の診断](.local-work/p0/p1-null528/client214.sh)、[分離水準](.local-work/p0/p1-null528/client218.sh)、[取引回復](.local-work/p0/p1-null528/client222.sh)、[接続の分離](.local-work/p0/p1-null528/client228.sh)、[参照と重複排除](.local-work/p0/p1-null528/client233.sh)、[要求引数の型族](.local-work/p0/p1-null528/client238.sh)、[要求引数の宣言](.local-work/p0/p1-null528/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-null528/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-null528/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-null528/client262.sh)、[符号と選択式](.local-work/p0/p1-null528/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-null528/client275.sh)、[集約引数の宣言](.local-work/p0/p1-null528/client289.sh)、[極値の外側の算術](.local-work/p0/p1-null528/client297.sh)、[別名の数値引数](.local-work/p0/p1-null528/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-null528/client311.sh)、[異名引数の比較](.local-work/p0/p1-null528/client316.sh)、[暗黙比較](.local-work/p0/p1-null528/client325.sh)、[数値リテラル](.local-work/p0/p1-null528/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-null528/client345.sh)、[単位集約](.local-work/p0/p1-null528/client354.sh)、[算術の長さ](.local-work/p0/p1-null528/client365.sh)、[符号付きの単位極値](.local-work/p0/p1-null528/client374.sh)、[整数変換と比較](.local-work/p0/p1-null528/client381.sh)、[暗黙比較と集約引数](.local-work/p0/p1-null528/client391.sh)、[単純 CASE の単位極値](.local-work/p0/p1-null528/client400.sh)、[整数と広い正確数](.local-work/p0/p1-null528/client408.sh)、[参照型と集約](.local-work/p0/p1-null528/client416.sh)、[検索 CASE と値の継承](.local-work/p0/p1-null528/client424.sh)、[補助監査](.local-work/p0/p1-null528/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `5cff0410663d2031461a6b8f4faca6488d9380532cc353b7231bfa1ef8e16c44`
- ソースアーカイブ `e8cc265d6df7a9857d2d3974685a4d3bbf46718cac3ba4f18a38d3850cf61117`
- 実行入力 `2f33faaf0e6de1d67baf09cf681aec6777cf6226c0bd4cef11a0a5509fc0f908`
- 台帳入力 `30a4f926f9b3d7adee868269a0f6612176243342e7b90e17cf53cdd1f4e67f17`
- [証拠一覧](.local-work/p0/p1-null528/evidence.sha256) `4f90e29f64af25c40bd06d15d69c6e3b428639899c62fed98a9274ed8605af50`

<a id="p1-null508"></a>
## P1　開放プロパティと CASE・COALESCE の整数枝、符号の宣言型（2026-12-28 JST）

`codex/p1-plan-470e17a` の `8f2b651` から継続した。ローカル main は `470e17a`。
検証候補 `7b58f4c5a9474b2f28c1d404c3545b20e87fc590`（tree `40f8bf8e19624ff9c7f58b798df0fe77aa2959d8`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null508/7b58f4c/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-null508/7b58f4c/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した MATCH の INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §20.7 GR2、§20.21 SR2、§22.18 SR6、§22.19 SR4(d)、§22.20 SR6

[前回](HANDOFF.md#p1-null484)に続き、§22.20 の各呼出元で候補集合と返却列を調べた。
[変更 10 ファイル](.local-work/p0/p1-null509/evidence.sha256)。
[型の結合](src/query/types.c)と[評価計画](src/query/plan.c)を修正した。

- 開放プロパティの算術を選ぶ CASE で、未評価の枝を整数リテラルから
  CHAR_LENGTH や INT への CAST に変えるだけで、選択値が再び INT32 に狭まった。
  `n.x` が −2147483648 で `n.b` が真なら、`-(CASE WHEN n.b THEN n.x+0 ELSE CHAR_LENGTH('a') END)`
  の結果は 2147483648。誤った 22003 を解消した。積の末尾のゼロが消える経路も直した。
  整数枝が一つでも静的な区分は一般の正確数に結合する。選択した枝だけを変換し、
  未加工の開放プロパティを含む場合の候補の再選択は残した。COALESCE の接尾部より前の
  各整数枝にも、入れ子の CASE と同じ型の結合を適用した。
- [SQL 回帰](test/sql/query_type_resolution.sql)の integer_choice_domains は
  16 式 × 3 演算 × 8 経路。辞書の参照、直接式、NEXT、長い CASE、MIN・MAX 経由で
  値・尺度・範囲外診断を照合した。GA04、GA05、GF01、GQ20 を含む対照を最低適合の合格に加算しない。
  [内部試験](test/types.c)で COALESCE の 3 引数 1,331 組を入れ子と比較した。
  §18.9 SR89(j) の IV011 から渡る 4 成分を直接点検し、別に 4,096 部分集合と
  広い精度の 24 部分列で重複・順序・再適用を検査した。
- [初回の候補](.local-work/p0/p1-null500/d4cb1d2/bookworm/target-pg18.log) `d4cb1d2` は
  単項符号でも型が二成分になるとした追加試験の誤りで失敗した。
  [計測](.local-work/p0/p1-null504/18/minimum.log)で、単項符号では SR2 により元の尺度 0、
  尺度 16383、FLOAT64 が残ることを確認した。二項演算の SR1 と分け、直接式と NEXT、
  通常入力と空入力のそれぞれで成分の型・尺度・NULL 許容性を検査するよう直した。
  [試作と失敗の記録](.local-work/p0/p1-null506/README.md)を残し、新候補で全構成を再ビルドした。
- [通常 Bookworm の配布モジュールの補足検査](.local-work/p0/p1-null510/README.md)は
  [各版 1,872 件](.local-work/p0/p1-null510/compare.log)。修正前との差は 92、254、105 件で
  計 451 件。フラグを測った後二組のうち 7 件は 1 引数・2 引数の両方でフラグが空だった。
  [台帳差分](.local-work/p0/p1-null508/7b58f4c/bookworm/delta.json)は §20.7 GR2、§20.21 SR2、
  §22.19 SR4、§22.20 SR6 の根拠と試験のみ。全候補・全経路の確認が残り、4 件とも部分を維持した。

[補助検査の再照合](.local-work/p0/p1-null507/README.md)で、choices63 と shared93 の
過去の内部診断にある test/types.c の行番号を更新した。両版で各 144 件と 8 件の
条件式と診断本文を照合した。これらは既存の負の対照であり、適合の合格例に含めない。

### 次の候補　§4.12.6 D1～2 と §4.14.4.2～3 の候補集合

§20.8 GR4(b) の変換元と、演算のために選ぶ変換先を分けて調べる。
[別ビルドの事前検査](.local-work/p0/p1-null511/README.md)で、正確数の一部の静的型から
値を含む候補を抽出した。両版とも [334 値](.local-work/p0/p1-null511/verify.log)で
入力順を反転し、各型の重複と NULL 許容版を混ぜても、基数のべき乗で求めた順位に一致した。
この集合の先頭は `1.00` で DECIMAL(1,0)、−128 で INT8、255 で UINT8。
優先順位が並ぶ INT64 と UINT(18) の順は実装の対照とした。
[配布モジュール](.local-work/p0/p1-null512/README.md)では
[各 288 件](.local-work/p0/p1-null512/check.log)で辞書の参照を直接使う式と NEXT を対照にした。
`−128.000` を単項符号で反転すると 128、INT32・INT64 の負の下限では 22003 となる。
この観測から最特定型を逆算しない。次は同順位、整数と小数の境界、NULL と ID085 を区別し、
実際の変換元の決定と演算の候補の範囲を照合する。§4.12.6 D1～2 は部分を維持する。

[Lean の SQL 対照](.local-work/p0/p1-null508/7b58f4c/lean-range329.log)は各版 5,142 ブロック、
5,157 比較と CAST の診断 18 組、要求の診断 19 組が一致した。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null508/7b58f4c/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null508/7b58f4c/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null508/7b58f4c/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null508/7b58f4c/groups329.log)、[追加の数値試験](.local-work/p0/p1-null508/7b58f4c/scales.log)と[丸めの対照](.local-work/p0/p1-null508/7b58f4c/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null508/7b58f4c/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null508/7b58f4c/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-null508/7b58f4c/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-null508/7b58f4c/routes.log)は
標本 150、明示指定 27、要審査 630。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null508/7b58f4c/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-null508/7b58f4c/audits.log)、
[抽出した C コード](.local-work/p0/p1-null508/7b58f4c/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null508/7b58f4c/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-null508/7b58f4c/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null508/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 408.6 MiB を削除した。
[削除記録](.local-work/p0/p1-null508/7b58f4c/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null508/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査・試作・棄却候補の中間生成物 889.1 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-null508/storage71.sh)、[配布物](.local-work/p0/p1-null508/supplement69.sh)、
[型比較](.local-work/p0/p1-null508/type119.sh)、[libpq](.local-work/p0/p1-null508/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null508/client133.sh)、[単位 AVG](.local-work/p0/p1-null508/client135.sh)、[広い尺度](.local-work/p0/p1-null508/client139.sh)、[集約の中間値](.local-work/p0/p1-null508/client140.sh)、[極値と BOOL](.local-work/p0/p1-null508/client144.sh)、[論理式と診断](.local-work/p0/p1-null508/client147.sh)、[積と比較位置](.local-work/p0/p1-null508/client151.sh)、[単位極値](.local-work/p0/p1-null508/client154.sh)、[投影と変換](.local-work/p0/p1-null508/client157.sh)、[グループ集約](.local-work/p0/p1-null508/client159.sh)、[極値と比較相手](.local-work/p0/p1-null508/client164.sh)、[長さと単位極値](.local-work/p0/p1-null508/client169.sh)、[独立した算術式](.local-work/p0/p1-null508/client174.sh)、[極値を含む比較](.local-work/p0/p1-null508/client181.sh)、[積と集約](.local-work/p0/p1-null508/client186.sh)、[固定の加減算](.local-work/p0/p1-null508/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null508/client197.sh)、[参照プロパティ](.local-work/p0/p1-null508/client201.sh)、[行数の検査](.local-work/p0/p1-null508/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null508/count206.sh)、[参照の診断](.local-work/p0/p1-null508/client214.sh)、[分離水準](.local-work/p0/p1-null508/client218.sh)、[取引回復](.local-work/p0/p1-null508/client222.sh)、[接続の分離](.local-work/p0/p1-null508/client228.sh)、[参照と重複排除](.local-work/p0/p1-null508/client233.sh)、[要求引数の型族](.local-work/p0/p1-null508/client238.sh)、[要求引数の宣言](.local-work/p0/p1-null508/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-null508/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-null508/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-null508/client262.sh)、[符号と選択式](.local-work/p0/p1-null508/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-null508/client275.sh)、[集約引数の宣言](.local-work/p0/p1-null508/client289.sh)、[極値の外側の算術](.local-work/p0/p1-null508/client297.sh)、[別名の数値引数](.local-work/p0/p1-null508/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-null508/client311.sh)、[異名引数の比較](.local-work/p0/p1-null508/client316.sh)、[暗黙比較](.local-work/p0/p1-null508/client325.sh)、[数値リテラル](.local-work/p0/p1-null508/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-null508/client345.sh)、[単位集約](.local-work/p0/p1-null508/client354.sh)、[算術の長さ](.local-work/p0/p1-null508/client365.sh)、[符号付きの単位極値](.local-work/p0/p1-null508/client374.sh)、[整数変換と比較](.local-work/p0/p1-null508/client381.sh)、[暗黙比較と集約引数](.local-work/p0/p1-null508/client391.sh)、[単純 CASE の単位極値](.local-work/p0/p1-null508/client400.sh)、[整数と広い正確数](.local-work/p0/p1-null508/client408.sh)、[参照型と集約](.local-work/p0/p1-null508/client416.sh)、[検索 CASE と値の継承](.local-work/p0/p1-null508/client424.sh)、[補助監査](.local-work/p0/p1-null508/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `a2a8bbfe49e6aa5dd678cdff0271440461c7b17e604dd6d3672fc0f5cec1932c`
- ソースアーカイブ `55be7a6885507403769eff3bb132cc94036c2a13a8e3b813563a9ef6ce5ba5e7`
- 実行入力 `e1c95b0dbeb5c7fc768fd1304da81a44bd95abf1a98c77ce94fc0f69e4b9e084`
- 台帳入力 `05a8b88833d60954f03fc728849a4450dcf137f0a1f795a0142925bbec6a2043`
- [証拠一覧](.local-work/p0/p1-null508/evidence.sha256) `3f87dac375e82cea2e60fbbb4d971f4dfc056dbe03d6059ddc4c145fe018b9bb`

<a id="p1-null484"></a>
## P1　行セキュリティポリシー内の SQL 診断と GQL 要求の主状態（2026-12-28 JST）

`codex/p1-plan-470e17a` の `b8d773a` から継続した。ローカル main は `470e17a`。
検証候補 `06eaa5b82413ff1416b9f1dd66f2251495de2789`（tree `07cf94d6a4fffbb82241188d18eba06b259b8e9c`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null484/06eaa5b/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-null484/06eaa5b/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した MATCH の INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §4.9.2 D5 と §23.1

[前回](HANDOFF.md#p1-null476)の[対照](.local-work/p0/p1-null479/README.md)で見つけた
SQL の例外・警告が GQL 要求の主状態に混入する経路を修正した。[差分 14 件](.local-work/p0/p1-null485/evidence.sha256)。

- [実行時](src/query/execute.c)に診断用の非ゼロの識別子を要求ごとに必要なときだけ生成する。
  [生成 SQL](src/query/plan.c)の集約・NULL 消去・算術に int8 定数で渡す。
  これは権限検査やディスパッチのトークンには使わない。この定数を含む SPI 計画は再利用しない。
  [集約](src/query/property.c)では実際の引数末尾の定数と照合する。
  部分集約で引数が遷移状態に置き換わるため、識別子付きの SUM と AVG は並列制限付きとし、
  結合関数を付けない。既存の SQL 集約の並列設定は [回帰](test/sql/query_autoplan.sql)で区別した。
- 直接 SQL の既存シグネチャと識別子の不一致は、SQLSTATE と詳細を保ってホスト側で扱う。
  [クライアント](test/client.c)と [TAP](test/t/005_client.pl)で先行警告、内側の例外の捕捉、
  本来の要求エラー、PQclear 後の状態と次要求の復帰を照合した。
  [拡張 SQL](sql/pg_gql--1.0.1--1.0.2-alpha1.sql)の追加定義が必要で、
  既に旧 1.0.2-alpha1 を導入した環境の共有ライブラリだけを差し替えても動作しない。
  [更新時の注意](docs/client_status_ja.md)を参照。
- [配布用の両版](.local-work/p0/p1-null486/README.md)で SQL 48 件と libpq 32 件を照合。
  [差分 11 件](.local-work/p0/p1-null486/changes.log)は AVG の尺度 0・19・16383、整数 SUM、
  除算の例外に誤って付いた要求の印と記録が消えた 10 件と、内側で NULL を除去しても
  外側の主状態が 00000 のままとなる 1 件。警告通知は残る。
  [別の識別子など](.local-work/p0/p1-null487/README.md)各 1,200 件と、
  本来の SUM・AVG の 22003 各 6 件も通過した。
  [1.0.1 からの更新](.local-work/p0/p1-null488/README.md)で追加 8 定義の所属と並列設定、
  診断の新規作成時との一致を検査した。これらは通常 Bookworm の補足試験。
- [試作](.local-work/p0/p1-null480/README.md)と[その対照](.local-work/p0/p1-null481/README.md)、
  [改訂版](.local-work/p0/p1-null482/README.md)と[その対照](.local-work/p0/p1-null483/README.md)は合格に含めていない。
  [台帳差分](.local-work/p0/p1-null484/06eaa5b/bookworm/delta.json)は D5 と 22003・22012・01G11 の根拠、01G11 の試験。
  22012 と 01G11 は合格を維持した。ホストからの直接呼出しの全域や集約の上限超過は未確定。
  D5 と 22003 は部分を維持した。ホスト固有の操作が最低適合で必須とは推定しない。

[補助計測の修正と初回の記録](.local-work/p0/p1-null490/README.md)。
2 引数だけを監視していた計測関数に新しい第 3 引数を転送し、該当するバッチを両版で再実行した。
[積と警告の対照](.local-work/p0/p1-null484/06eaa5b/product131.log)は従来の期待値で各 252 件と 756 件が一致。
エラーの文脈に載る生成 SQL にも引数が増えた。[SQL 18 件](.local-work/p0/p1-null484/06eaa5b/diagnostics.log)と
[libpq 256 件](.local-work/p0/p1-null484/06eaa5b/nested127.log)は、挿入位置と非ゼロの int8 値を確認して
残りの全文と診断を照合した。最初の失敗は合格に含めない。次回もこの検査を引き継ぐ。

### 次の候補　§22.20 SR6 の型列の返却と終了

[型順序](src/query/types.c)と[検査](test/types.c)の入力集合を §4.12.6・§4.14.4.2～3・
§18.9 SR89(j) の各呼出元と照合する。生成される正確数の尺度、IV011 と静的成分、
NULL 許容性と別に構築した同値型を混ぜ、要素の脱落・重複、順序、再適用時の結果を確認する。
[試験を追加した事前ビルド](.local-work/p0/p1-null489/README.md)では通常 Bookworm の各版で
IV011 と静的成分などの 4,096 部分集合と、精度の 32・64 ビット境界を含む数値型の
24 通りの部分列が期待順に一致した。4 構成の検証結果に加算していない。
次は各呼出元で候補の形成と暗黙の選択を照合する。必須範囲の到達性が不明な循環や任意機能のケースは分ける。

[Lean の SQL 対照](.local-work/p0/p1-null484/06eaa5b/lean-range329.log)は各版 5,142 ブロック、
5,157 比較と CAST の診断 18 組、要求の診断 19 組が一致した。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null484/06eaa5b/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null484/06eaa5b/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null484/06eaa5b/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null484/06eaa5b/groups329.log)、[追加の数値試験](.local-work/p0/p1-null484/06eaa5b/scales.log)と[丸めの対照](.local-work/p0/p1-null484/06eaa5b/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null484/06eaa5b/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null484/06eaa5b/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-null484/06eaa5b/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-null484/06eaa5b/routes.log)は
標本 150、明示指定 27、要審査 630。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null484/06eaa5b/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-null484/06eaa5b/audits.log)、
[抽出した C コード](.local-work/p0/p1-null484/06eaa5b/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null484/06eaa5b/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-null484/06eaa5b/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null484/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 408.3 MiB を削除した。
[削除記録](.local-work/p0/p1-null484/06eaa5b/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null484/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 66.3 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-null484/storage71.sh)、[配布物](.local-work/p0/p1-null484/supplement69.sh)、
[型比較](.local-work/p0/p1-null484/type119.sh)、[libpq](.local-work/p0/p1-null484/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null484/client133.sh)、[単位 AVG](.local-work/p0/p1-null484/client135.sh)、[広い尺度](.local-work/p0/p1-null484/client139.sh)、[集約の中間値](.local-work/p0/p1-null484/client140.sh)、[極値と BOOL](.local-work/p0/p1-null484/client144.sh)、[論理式と診断](.local-work/p0/p1-null484/client147.sh)、[積と比較位置](.local-work/p0/p1-null484/client151.sh)、[単位極値](.local-work/p0/p1-null484/client154.sh)、[投影と変換](.local-work/p0/p1-null484/client157.sh)、[グループ集約](.local-work/p0/p1-null484/client159.sh)、[極値と比較相手](.local-work/p0/p1-null484/client164.sh)、[長さと単位極値](.local-work/p0/p1-null484/client169.sh)、[独立した算術式](.local-work/p0/p1-null484/client174.sh)、[極値を含む比較](.local-work/p0/p1-null484/client181.sh)、[積と集約](.local-work/p0/p1-null484/client186.sh)、[固定の加減算](.local-work/p0/p1-null484/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null484/client197.sh)、[参照プロパティ](.local-work/p0/p1-null484/client201.sh)、[行数の検査](.local-work/p0/p1-null484/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null484/count206.sh)、[参照の診断](.local-work/p0/p1-null484/client214.sh)、[分離水準](.local-work/p0/p1-null484/client218.sh)、[取引回復](.local-work/p0/p1-null484/client222.sh)、[接続の分離](.local-work/p0/p1-null484/client228.sh)、[参照と重複排除](.local-work/p0/p1-null484/client233.sh)、[要求引数の型族](.local-work/p0/p1-null484/client238.sh)、[要求引数の宣言](.local-work/p0/p1-null484/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-null484/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-null484/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-null484/client262.sh)、[符号と選択式](.local-work/p0/p1-null484/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-null484/client275.sh)、[集約引数の宣言](.local-work/p0/p1-null484/client289.sh)、[極値の外側の算術](.local-work/p0/p1-null484/client297.sh)、[別名の数値引数](.local-work/p0/p1-null484/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-null484/client311.sh)、[異名引数の比較](.local-work/p0/p1-null484/client316.sh)、[暗黙比較](.local-work/p0/p1-null484/client325.sh)、[数値リテラル](.local-work/p0/p1-null484/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-null484/client345.sh)、[単位集約](.local-work/p0/p1-null484/client354.sh)、[算術の長さ](.local-work/p0/p1-null484/client365.sh)、[符号付きの単位極値](.local-work/p0/p1-null484/client374.sh)、[整数変換と比較](.local-work/p0/p1-null484/client381.sh)、[暗黙比較と集約引数](.local-work/p0/p1-null484/client391.sh)、[単純 CASE の単位極値](.local-work/p0/p1-null484/client400.sh)、[整数と広い正確数](.local-work/p0/p1-null484/client408.sh)、[参照型と集約](.local-work/p0/p1-null484/client416.sh)、[検索 CASE と値の継承](.local-work/p0/p1-null484/client424.sh)、[補助監査](.local-work/p0/p1-null484/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `ae4353a565437444c68de5bf49d6304ed927a2f2750fdfb2177c458152fd7326`
- ソースアーカイブ `10ed2d4d2838e985d298ce3cd7b480856d4a98ea60aad6c1b980cb90e00462e1`
- 実行入力 `b411f0162d87518dc124e295b6c05e48926f8c3fe076538bdb722dc62179791a`
- 台帳入力 `41218443171084a8736544076e226347ee46159fe1288c3e20354850d4f3c10c`
- [証拠一覧](.local-work/p0/p1-null484/evidence.sha256) `dfa0f60901680e6a11198a082d63198bc049ab2da618c50ac9366e7b0fa754b2`

<a id="p1-null476"></a>
## P1　共有する EXISTS の NULL 許容列、列順と BOOL の畳み込み（2026-12-28 JST）

`codex/p1-plan-470e17a` の `9519903` から継続した。ローカル main は `470e17a`。
検証候補 `2e370b393687c58def4982cf2b530884e8705c90`（tree `341391f6c07472475aa7311243dadf648e958100`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null476/2e370b3/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-null476/2e370b3/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した MATCH の INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §14.11 SR11 と §19.4 GR1

[前候補の観察](HANDOFF.md#p1-null468)を受け、[3 ファイル](.local-work/p0/p1-null477/evidence.sha256)を修正した。
[プランナ](src/query/plan.c)では同じ MATCH を共有する場合でも、各出現で明示した結果列の型を決める。
実値の BOOL は真偽値を確認し、値のない射影では UNKNOWN と BOOL の NULL、
§21.2 SR67(b) と ID085 による既定型を使う裸の NULL を扱う。省略形が補う TRUE は 1 列で非 NULL。
行があれば NULL や FALSE を返しても EXISTS は真であり、DISTINCT は列型を変えない。

- [回帰](test/sql/query_minimum.sql)の shared_nullable_witness では、裸と括弧付き NULL、UNKNOWN、
  保存済みの BOOL に再設定した NULL、同じ別名で異なる NULL 許容性、2 列の結果を比較した。
  通常・ALL・DISTINCT と空・非空の子の計 36 組で、[型検査](test/types.c)が
  各 180 箇所を独立した 2 枝と照合する。レコードの正規順と記述順の両方を検査する。
- shared_folded_witness は任意機能の VALUE と型付き LET を使う 6 組で、実値に畳み込んだ BOOL と
  両形式の機能フラグを検査する。[配布モジュール](.local-work/p0/p1-null478/check.log)でも
  両版で通常の対照 64 組と追加の 20 組が一致し、前候補で欠けた 12 組の宣言を確認した。
  セッション設定・GQ18・GE03・GV90 は任意機能の対照。GA05 の明示 CAST は今回の修正対象外。
- [台帳差分](.local-work/p0/p1-null476/2e370b3/bookworm/delta.json)は前候補から変更なし。
  [その前からの変更](.local-work/p0/p1-null468/984b4c3/bookworm/delta.json)は SR11 と GR1 の根拠と試験。
  他の式やスコープの確認が残り SR11 は部分のまま。GR1 は合格を維持する。
  [前候補の検証記録](.local-work/p0/p1-null468/984b4c3/integrity.log)は別に保存した。
  前候補の照合終了前に補助検査 131 と台帳の比較が始まり、証跡が未確定のため停止した。
  前候補の保存済み 2,776 ファイルの指紋を確認し、両検査を再実行した。
  前候補でも展開コピーとパッケージ等 408.1 MiB と再生成可能な試験入力 9.7 MiB を削除済み。

### 次の候補　§4.9.2 D5 と §23.1

[先行調査](.local-work/p0/p1-null475/README.md)と[今回の対照](.local-work/p0/p1-null479/README.md)。
SELECT ポリシーが内部 SQL 関数を直接呼ぶと、AVG・SUM・除算のエラーが外側の要求に帰属する。
各版で入れ子の 32 件中、誤った要求例外の印が 10 件、主警告への混入が 1 件。
次の正常要求は復帰した。SQLSTATE と詳細を保持し、真正な要求だけに印を付けるために、
尺度や関数の引数の個数だけで発生元を区別せず、要求の評価計画と照合する方法を検討する。
[クライアント](test/client.c)と [TAP](test/t/005_client.pl)では、先行警告の有無、
捕捉後の要求例外、次の正常要求を照合する。外側の構文はフラグなしでも、内部 SQL の直接呼出しが
最低適合で必須とは推定しない。§4.9.2 D5 と §23.1 の未解決の判定は部分を維持する。

[Lean の SQL 対照](.local-work/p0/p1-null476/2e370b3/lean-range329.log)は各版 5,142 ブロック、
5,157 比較と CAST の診断 18 組、要求の診断 19 組が一致した。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null476/2e370b3/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null476/2e370b3/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null476/2e370b3/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null476/2e370b3/groups329.log)、[追加の数値試験](.local-work/p0/p1-null476/2e370b3/scales.log)と[丸めの対照](.local-work/p0/p1-null476/2e370b3/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null476/2e370b3/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null476/2e370b3/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-null476/2e370b3/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-null476/2e370b3/routes.log)は
標本 150、明示指定 27、要審査 630。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null476/2e370b3/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-null476/2e370b3/audits.log)、
[抽出した C コード](.local-work/p0/p1-null476/2e370b3/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null476/2e370b3/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-null476/2e370b3/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null476/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 408.1 MiB を削除した。
[削除記録](.local-work/p0/p1-null476/2e370b3/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null476/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 238.6 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-null476/storage71.sh)、[配布物](.local-work/p0/p1-null476/supplement69.sh)、
[型比較](.local-work/p0/p1-null476/type119.sh)、[libpq](.local-work/p0/p1-null476/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null476/client133.sh)、[単位 AVG](.local-work/p0/p1-null476/client135.sh)、[広い尺度](.local-work/p0/p1-null476/client139.sh)、[集約の中間値](.local-work/p0/p1-null476/client140.sh)、[極値と BOOL](.local-work/p0/p1-null476/client144.sh)、[論理式と診断](.local-work/p0/p1-null476/client147.sh)、[積と比較位置](.local-work/p0/p1-null476/client151.sh)、[単位極値](.local-work/p0/p1-null476/client154.sh)、[投影と変換](.local-work/p0/p1-null476/client157.sh)、[グループ集約](.local-work/p0/p1-null476/client159.sh)、[極値と比較相手](.local-work/p0/p1-null476/client164.sh)、[長さと単位極値](.local-work/p0/p1-null476/client169.sh)、[独立した算術式](.local-work/p0/p1-null476/client174.sh)、[極値を含む比較](.local-work/p0/p1-null476/client181.sh)、[積と集約](.local-work/p0/p1-null476/client186.sh)、[固定の加減算](.local-work/p0/p1-null476/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null476/client197.sh)、[参照プロパティ](.local-work/p0/p1-null476/client201.sh)、[行数の検査](.local-work/p0/p1-null476/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null476/count206.sh)、[参照の診断](.local-work/p0/p1-null476/client214.sh)、[分離水準](.local-work/p0/p1-null476/client218.sh)、[取引回復](.local-work/p0/p1-null476/client222.sh)、[接続の分離](.local-work/p0/p1-null476/client228.sh)、[参照と重複排除](.local-work/p0/p1-null476/client233.sh)、[要求引数の型族](.local-work/p0/p1-null476/client238.sh)、[要求引数の宣言](.local-work/p0/p1-null476/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-null476/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-null476/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-null476/client262.sh)、[符号と選択式](.local-work/p0/p1-null476/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-null476/client275.sh)、[集約引数の宣言](.local-work/p0/p1-null476/client289.sh)、[極値の外側の算術](.local-work/p0/p1-null476/client297.sh)、[別名の数値引数](.local-work/p0/p1-null476/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-null476/client311.sh)、[異名引数の比較](.local-work/p0/p1-null476/client316.sh)、[暗黙比較](.local-work/p0/p1-null476/client325.sh)、[数値リテラル](.local-work/p0/p1-null476/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-null476/client345.sh)、[単位集約](.local-work/p0/p1-null476/client354.sh)、[算術の長さ](.local-work/p0/p1-null476/client365.sh)、[符号付きの単位極値](.local-work/p0/p1-null476/client374.sh)、[整数変換と比較](.local-work/p0/p1-null476/client381.sh)、[暗黙比較と集約引数](.local-work/p0/p1-null476/client391.sh)、[単純 CASE の単位極値](.local-work/p0/p1-null476/client400.sh)、[整数と広い正確数](.local-work/p0/p1-null476/client408.sh)、[参照型と集約](.local-work/p0/p1-null476/client416.sh)、[検索 CASE と値の継承](.local-work/p0/p1-null476/client424.sh)、[補助監査](.local-work/p0/p1-null476/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `b9176945fbb94147f98cdd45167c447bf1cee04d9ecc383b9ffa9f8643323f5f`
- ソースアーカイブ `014d9d52e7d096eb4b75a956f3d5d84040bc678c5acb4bd7fc8331e1192737f2`
- 実行入力 `7af511c4e6134860792f9dee12e30bcba8d78d3cf013e954cecff48248f468b7`
- 台帳入力 `343aee89f6e48f9c932f760f4b21984289ddb8ef48255e24f7d043b153e7bdc6`
- [証拠一覧](.local-work/p0/p1-null476/evidence.sha256) `3931159edc664afc25d6ddc876fc09cd864b1af0f3122c95e1fc64839b737136`

<a id="p1-null468"></a>
## P1　共有する EXISTS の NULL 許容列と列順（2026-12-28 JST）

`b38d70e` からの候補 `984b4c3` は**採用保留**。
[変更した 8 ファイル](.local-work/p0/p1-null469/evidence.sha256)で、
§14.11 SR11 と §19.4 GR1 に関する回帰を追加した。
[規格の照合](.local-work/p0/p1-null463/review.md)では、型を指定する相手がない裸の NULL と
括弧付き NULL は §21.2 SR67(b) と ID085 により NULL 許容の BOOL になる。
UNKNOWN は真理値として型が決まり、保存済みの BOOL に再設定する NULL には既存の型がある。
省略形が補う TRUE は引き続き非 NULL。列値が NULL でも行があれば EXISTS は真である。

[最初の試作](.local-work/p0/p1-null467/README.md)では DISTINCT で型情報が欠落した。
[2 列の試作](.local-work/p0/p1-null470/README.md)でレコードの正規順と記述順を取り違えた検査を
[修正](.local-work/p0/p1-null471/README.md)した。試作は合格に算入しない。
[回帰](test/sql/query_minimum.sql)の shared_nullable_witness は 6 組の射影、2 種の入力、通常・ALL・DISTINCT。
[型検査](test/types.c)は各組で 180 箇所と独立した 2 枝のレコード型・列順・別名・NULL 許容性を比較する。

4 構成で対象 SQL 11 件と単独 TAP 10 件が通過した。
一方、[追加の照合](.local-work/p0/p1-null472/README.md)では、両版とも
VALUE と型付き LET の計 12 組で従来存在した子の型情報を失う。公開結果とフラグは同一。
[前候補](.local-work/p0/p1-null473/README.md)と[修正の試作](.local-work/p0/p1-null474/README.md)では
通常の BOOL 8 組と合わせて各版 20 組で一致した。
次の候補では実値の BOOL と値を持たない NULL の条件を分ける。GQ18、GE03・GV90 は任意機能。
修正後に 4 構成の全検証をやり直す。P1 の合格数は更新しない。

<a id="p1-null460"></a>
## P1　共有する EXISTS の明示的な BOOL 結果列（2026-12-28 JST）

`codex/p1-plan-470e17a` の `84032fb` から継続した。ローカル main は `470e17a`。
検証候補 `afb897034cd07b3779cf28397b0d56df808391c5`（tree `fd86679e3d8e1ab2256eeed64d518806f5d06b11`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null460/afb8970/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-null460/afb8970/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した MATCH の INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §19.4 と §14.11 SR11

[前回の列数修正](HANDOFF.md#p1-null452)を含む。[8 ファイルの差分](.local-work/p0/p1-null461/evidence.sha256)。
§19.4 SR2～3 が補う TRUE と、利用者が書いた RETURN を分けた。直接の MATCH ブロックは GQ22 の対照。
[プランナ](src/query/plan.c)で、同じ構造の MATCH を共有する場合に明示した FALSE を
TRUE と同様に扱い、出現ごとに非 NULL の BOOL 列を宣言する。暗黙の射影は TRUE を維持する。
§19.4 GR1 に従い、子が FALSE を返す行を持てば EXISTS は真になる。

- [回帰](test/sql/query_minimum.sql)の shared_boolean_witness と witness_scope は
  匿名と名前付き、単位表、空入力、非空入力、セッション変数などが対象。
  [型検査](test/types.c)は 180 箇所を、独立した 2 枝の別名・宣言型・NULL 許容性と照合し、
  出現ごとに異なる結果表があることを確認する。
- [初期試作](.local-work/p0/p1-null458/README.md)でセッション変数を追加すると、
  公開要求 2 件の成功後に内部検査で PG18.7 の隔離クラスターのバックエンドが signal 11 で終了した。
  [再試験](.local-work/p0/p1-null459/README.md)では両プランに公開要求と同じ空の引数辞書を渡し、
  セッションを参照できるようにした。両版で同じ SQL が完走した。
- [配布モジュールの対照](.local-work/p0/p1-null462/check.log)は各版 64 組。
  以前失敗した FALSE の 32 組を含め、全件で宣言と値を確認した。フラグなしは 8 組。
  公開 API のセッション対照は各版 6 件。非 NULL 専用の検査で NULL を渡した 2 件は
  [別の計測](.local-work/p0/p1-null464/README.md)で扱う。
  [台帳差分](.local-work/p0/p1-null460/afb8970/bookworm/delta.json)は SR11 と GR1 の根拠と試験。
  SR11 は部分、GR1 は合格を維持する。
- [補助検査の行番号](.local-work/p0/p1-null466/README.md)は test/types.c の変更で 9 行移動した。
  同じ検査式の位置を特定し、既存の未解決対照を含めて元の出力を再照合した。

### 次の候補

[規格の照合](.local-work/p0/p1-null463/review.md)は §21.2 SR67 と ID085、§7.1、§14.11 SR11 が対象。
裸の NULL の既定型と、保存済みの型を文脈に使う場合を分ける。
[補助計測](.local-work/p0/p1-null464/check.log)で、裸の NULL とセッションの NULL は
各 180 箇所中 179 箇所で型情報が欠けた。独立した枝は NULL 許容の BOOL。
[試作](.local-work/p0/p1-null465/README.md)は括弧付き NULL と UNKNOWN も含む各版 36 組。
[未統合の差分](.local-work/p0/p1-null465/plan.patch)で共有する結果列を照合した。
両版で、問合せ本体にフラグがない 32 組の 5,760 箇所が独立した枝と一致した。
セッション設定は別途任意機能に当たる。GA05 の CAST(NULL AS BOOL) は各版 714 箇所の欠落が残る。
任意機能の対照と試作は合格に算入しない。

[Lean の SQL 対照](.local-work/p0/p1-null460/afb8970/lean-range329.log)は各版 5,142 ブロック、
5,157 比較と CAST の診断 18 組、要求の診断 19 組が一致した。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null460/afb8970/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null460/afb8970/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null460/afb8970/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null460/afb8970/groups329.log)、[追加の数値試験](.local-work/p0/p1-null460/afb8970/scales.log)と[丸めの対照](.local-work/p0/p1-null460/afb8970/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null460/afb8970/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null460/afb8970/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-null460/afb8970/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-null460/afb8970/routes.log)は
標本 150、明示指定 27、要審査 630。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null460/afb8970/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-null460/afb8970/audits.log)、
[抽出した C コード](.local-work/p0/p1-null460/afb8970/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null460/afb8970/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-null460/afb8970/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null460/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 408.0 MiB を削除した。
[削除記録](.local-work/p0/p1-null460/afb8970/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null460/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 95.8 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-null460/storage71.sh)、[配布物](.local-work/p0/p1-null460/supplement69.sh)、
[型比較](.local-work/p0/p1-null460/type119.sh)、[libpq](.local-work/p0/p1-null460/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null460/client133.sh)、[単位 AVG](.local-work/p0/p1-null460/client135.sh)、[広い尺度](.local-work/p0/p1-null460/client139.sh)、[集約の中間値](.local-work/p0/p1-null460/client140.sh)、[極値と BOOL](.local-work/p0/p1-null460/client144.sh)、[論理式と診断](.local-work/p0/p1-null460/client147.sh)、[積と比較位置](.local-work/p0/p1-null460/client151.sh)、[単位極値](.local-work/p0/p1-null460/client154.sh)、[投影と変換](.local-work/p0/p1-null460/client157.sh)、[グループ集約](.local-work/p0/p1-null460/client159.sh)、[極値と比較相手](.local-work/p0/p1-null460/client164.sh)、[長さと単位極値](.local-work/p0/p1-null460/client169.sh)、[独立した算術式](.local-work/p0/p1-null460/client174.sh)、[極値を含む比較](.local-work/p0/p1-null460/client181.sh)、[積と集約](.local-work/p0/p1-null460/client186.sh)、[固定の加減算](.local-work/p0/p1-null460/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null460/client197.sh)、[参照プロパティ](.local-work/p0/p1-null460/client201.sh)、[行数の検査](.local-work/p0/p1-null460/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null460/count206.sh)、[参照の診断](.local-work/p0/p1-null460/client214.sh)、[分離水準](.local-work/p0/p1-null460/client218.sh)、[取引回復](.local-work/p0/p1-null460/client222.sh)、[接続の分離](.local-work/p0/p1-null460/client228.sh)、[参照と重複排除](.local-work/p0/p1-null460/client233.sh)、[要求引数の型族](.local-work/p0/p1-null460/client238.sh)、[要求引数の宣言](.local-work/p0/p1-null460/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-null460/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-null460/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-null460/client262.sh)、[符号と選択式](.local-work/p0/p1-null460/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-null460/client275.sh)、[集約引数の宣言](.local-work/p0/p1-null460/client289.sh)、[極値の外側の算術](.local-work/p0/p1-null460/client297.sh)、[別名の数値引数](.local-work/p0/p1-null460/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-null460/client311.sh)、[異名引数の比較](.local-work/p0/p1-null460/client316.sh)、[暗黙比較](.local-work/p0/p1-null460/client325.sh)、[数値リテラル](.local-work/p0/p1-null460/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-null460/client345.sh)、[単位集約](.local-work/p0/p1-null460/client354.sh)、[算術の長さ](.local-work/p0/p1-null460/client365.sh)、[符号付きの単位極値](.local-work/p0/p1-null460/client374.sh)、[整数変換と比較](.local-work/p0/p1-null460/client381.sh)、[暗黙比較と集約引数](.local-work/p0/p1-null460/client391.sh)、[単純 CASE の単位極値](.local-work/p0/p1-null460/client400.sh)、[整数と広い正確数](.local-work/p0/p1-null460/client408.sh)、[参照型と集約](.local-work/p0/p1-null460/client416.sh)、[検索 CASE と値の継承](.local-work/p0/p1-null460/client424.sh)、[補助監査](.local-work/p0/p1-null460/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `533e520b5398ae34e94681afa4f3d1f3c6eb8bf139b254db9c93c6ae7fb646a9`
- ソースアーカイブ `510569b23960b6399b6ae8d7743aee8a23a508ae9a8c641733aa975097fa04ff`
- 実行入力 `77064941ca320811cd63182b5009af8f02d17954b5d72a181c3c34089d6f6ca4`
- 台帳入力 `70573b19a97079de1806017a75a8d6a89c17ea72735f58b5f28115237fc92eeb`
- [証拠一覧](.local-work/p0/p1-null460/evidence.sha256) `9250a0f51494a0d2f61ffb49b0bd4c199a8b7bbc6c38753ebcdfba83dbed54c3`

<a id="p1-null452"></a>
## P1　固定長の読取りで RETURN が扱う列数（2026-12-28 JST）

`codex/p1-plan-470e17a` の `830da86` から継続した。ローカル main は `470e17a`。
検証候補 `34bb9810995b773b75a36dfcef17e899fe92542f`（tree `4fd8c0453ff1bc84b6ca42104af2d86452db2b54`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null452/34bb981/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-null452/34bb981/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した MATCH の INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §14.11 の項目と §4.15.4 のレコード型

[規格](.local-work/p0/p1-null448/review.md)、[実行器](.local-work/p0/p1-null449/review.md)、
[構文解析とプラン](.local-work/p0/p1-null450/review.md)、[15 ファイルの差分](.local-work/p0/p1-null453/evidence.sha256)。
IL015 は 524,288 フィールド。65 列目を一律に 42000 とする処理を直した。
固定長・非選択の読取り要求で、明示した項目と星印展開は PostgreSQL の物理投影の範囲で扱う。
フラガーの明示リストも拡張。SQL の列定義リストは 1,600 列、内部の投影は非公開列を含め 1,664 列。
直接 SQL の照会は 64 列のまま。変更、パスのストリーム処理、CALL などには別の上限がある。

- [実行器](src/query/execute.c)で結果の型変換用の行を受取幅に応じて確保し、行ごとに再利用する。
  パスと書込みの固定バッファの前提も検査した。NEXT の見出しを扱う ACSL の上限とモデルを合わせた。
- [試作](.local-work/p0/p1-null451/README.md)で、入力ページがないのに広い結果で
  page_ordinal を参照する 42703 を確認。入力ページのある場合に限定した。
  未投影の GROUP BY のキーをパス用の 256 列に制限せず、NEXT で渡す非公開の参照も
  物理幅の検査に含めた。832 組は通過し 833 組は 54000 と状態説明を返した。
- [束縛表](test/sql/query_binding_tables.sql)と[要求](test/sql/query_graph_ddl.sql)の回帰を更新。
  [配布物](.local-work/p0/p1-null454/check.log)で各版 130 件のうち従来 42000 の 65 件と
  フラガーで 54000 の 22 件が成功。別に各版 136 件と 36 組、257 列目だけを変換する 2 経路を照合した。
  一部重複あり。[台帳の変更](.local-work/p0/p1-null452/34bb981/bookworm/delta.json)は
  §4.15.4 P1 と §14.11 SR6 の根拠、同 SR11 の根拠と試験。SR11 は引き続き部分。
- [任意機能の診断](.local-work/p0/p1-null455/README.md)は各版 24 件。親の入力がない CALL と
  OPTIONAL CALL の 4 件では 54000 の説明と要求の印が欠ける。GP01・GP03 の対照で未修正。
  FOR と YIELD の制限の確認も残る。§4.9.2 D5 は部分。

### 次の候補

[共有する EXISTS の検査](.local-work/p0/p1-null456/README.md)で、明示した RETURN FALSE の
32 件が各版とも宣言の検査に失敗し、うち 4 件はフラグなし。180 枝と独立した 2 枝の値は一致した。
[未統合の差分](.local-work/p0/p1-null457/plan.patch)では明示した BOOL リテラルを両方許し、
省略形は TRUE に限定した。[試作](.local-work/p0/p1-null457/check.log)では両版 64 件が一致。
§19.4 SR2～3・GR1 と §14.11 SR11 を照合し、明示と省略、匿名と名前付き、空入力で回帰を加える。
試作の結果は合格に算入しない。

[Lean の SQL 対照](.local-work/p0/p1-null452/34bb981/lean-range329.log)は各版 5,142 ブロック、
5,157 比較と CAST の診断 18 組、要求の診断 19 組が一致した。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null452/34bb981/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null452/34bb981/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null452/34bb981/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null452/34bb981/groups329.log)、[追加の数値試験](.local-work/p0/p1-null452/34bb981/scales.log)と[丸めの対照](.local-work/p0/p1-null452/34bb981/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null452/34bb981/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null452/34bb981/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-null452/34bb981/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-null452/34bb981/routes.log)は
標本 150、明示指定 27、要審査 630。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null452/34bb981/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-null452/34bb981/audits.log)、
[抽出した C コード](.local-work/p0/p1-null452/34bb981/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null452/34bb981/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-null452/34bb981/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null452/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 408.0 MiB を削除した。
[削除記録](.local-work/p0/p1-null452/34bb981/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null452/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 71.5 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-null452/storage71.sh)、[配布物](.local-work/p0/p1-null452/supplement69.sh)、
[型比較](.local-work/p0/p1-null452/type119.sh)、[libpq](.local-work/p0/p1-null452/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null452/client133.sh)、[単位 AVG](.local-work/p0/p1-null452/client135.sh)、[広い尺度](.local-work/p0/p1-null452/client139.sh)、[集約の中間値](.local-work/p0/p1-null452/client140.sh)、[極値と BOOL](.local-work/p0/p1-null452/client144.sh)、[論理式と診断](.local-work/p0/p1-null452/client147.sh)、[積と比較位置](.local-work/p0/p1-null452/client151.sh)、[単位極値](.local-work/p0/p1-null452/client154.sh)、[投影と変換](.local-work/p0/p1-null452/client157.sh)、[グループ集約](.local-work/p0/p1-null452/client159.sh)、[極値と比較相手](.local-work/p0/p1-null452/client164.sh)、[長さと単位極値](.local-work/p0/p1-null452/client169.sh)、[独立した算術式](.local-work/p0/p1-null452/client174.sh)、[極値を含む比較](.local-work/p0/p1-null452/client181.sh)、[積と集約](.local-work/p0/p1-null452/client186.sh)、[固定の加減算](.local-work/p0/p1-null452/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null452/client197.sh)、[参照プロパティ](.local-work/p0/p1-null452/client201.sh)、[行数の検査](.local-work/p0/p1-null452/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null452/count206.sh)、[参照の診断](.local-work/p0/p1-null452/client214.sh)、[分離水準](.local-work/p0/p1-null452/client218.sh)、[取引回復](.local-work/p0/p1-null452/client222.sh)、[接続の分離](.local-work/p0/p1-null452/client228.sh)、[参照と重複排除](.local-work/p0/p1-null452/client233.sh)、[要求引数の型族](.local-work/p0/p1-null452/client238.sh)、[要求引数の宣言](.local-work/p0/p1-null452/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-null452/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-null452/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-null452/client262.sh)、[符号と選択式](.local-work/p0/p1-null452/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-null452/client275.sh)、[集約引数の宣言](.local-work/p0/p1-null452/client289.sh)、[極値の外側の算術](.local-work/p0/p1-null452/client297.sh)、[別名の数値引数](.local-work/p0/p1-null452/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-null452/client311.sh)、[異名引数の比較](.local-work/p0/p1-null452/client316.sh)、[暗黙比較](.local-work/p0/p1-null452/client325.sh)、[数値リテラル](.local-work/p0/p1-null452/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-null452/client345.sh)、[単位集約](.local-work/p0/p1-null452/client354.sh)、[算術の長さ](.local-work/p0/p1-null452/client365.sh)、[符号付きの単位極値](.local-work/p0/p1-null452/client374.sh)、[整数変換と比較](.local-work/p0/p1-null452/client381.sh)、[暗黙比較と集約引数](.local-work/p0/p1-null452/client391.sh)、[単純 CASE の単位極値](.local-work/p0/p1-null452/client400.sh)、[整数と広い正確数](.local-work/p0/p1-null452/client408.sh)、[参照型と集約](.local-work/p0/p1-null452/client416.sh)、[検索 CASE と値の継承](.local-work/p0/p1-null452/client424.sh)、[補助監査](.local-work/p0/p1-null452/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `452764678d188ea4f8e23d3f7df0ffd795c6dee47b6953d1dbfdf2ec3efb487a`
- ソースアーカイブ `7715fb0d8a7e388d2f6fb0f98eb474f78024b58c71cca1825de8716a33666aa6`
- 実行入力 `c3e0c7730172be4518ebe88fcf40d328d2512071510ba5af1e8c12cf3aeb12a6`
- 台帳入力 `4c41e327da03b3b992361cb6866954b7cb6b867f94f4807b7218c8a297283272`
- [証拠一覧](.local-work/p0/p1-null452/evidence.sha256) `d266b4e10845c3434c97aa0e7af9390e659b00db910a0d1cfc7522ff6b5c4081`

<a id="p1-null436"></a>
## P1　直接 SQL の例外と GQL 要求の主状態（2026-12-28 JST）

`codex/p1-plan-470e17a` の `dcbcdc4` から継続した。ローカル main は `470e17a`。
検証候補 `d734d4b874cde8922dd8925fee89d44b98fa1c6a`（tree `b3e8f9c77b111f757fb7ed7fe40a015bdc26782f`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null436/d734d4b/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-null436/d734d4b/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した MATCH の INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §4.9.2 D5 と直接 SQL

[規格の照合](.local-work/p0/p1-null434/review.md)と[6 ファイルの差分](.local-work/p0/p1-null437/evidence.sha256)。
§4.9.2 D5 は当該実行の主状態の記録と IA002 に基づく追加通知を扱う。
§4.9.3 の選択順と、§23.1 および各式の条件を発生させる側の判定は別に審査する。

- SELECT ポリシーが実行する gql.query と gql.query_typed で、文字列代入の 22001 が外側の
  GQL 要求から送出されたように見えていた。[実行処理](src/query/execute.c)で直接 SQL の呼出し中は
  要求例外の印と[要求の警告記録](src/query/request_dispatch.h)を抑止する。SQLSTATE と説明は維持する。
  例外を捕捉した後は、同じコードでも要求の条件を再び記録する。要求の多重開始を拒否する処理は維持した。
- [試作](.local-work/p0/p1-null435/README.md)では修正前の両版で TAP 005 第 2 検査が失敗し、修正後は通過。
  [ポリシー](test/t/005_client.pl)と[クライアント](test/client.c)に回帰を追加。
  同じ接続で必須のサーバー側 13 コードを検査し、通知順と主状態、結果解放・保存点回復後の保持、
  次の要求での初期化を照合した。取引と通信の 40000、40003、08007 も結果解放後を確認した。
- [別の対照](.local-work/p0/p1-null438/README.md)は配布物で各版 74 件（重複あり）。
  トリガーで呼ぶ gql.execute の INSERT でも再現した。誤った要求マーカーは各版 10 件から 0 件に減り、
  SQLSTATE、主メッセージ、詳細は一致した。直接 SQL の NULL 除去は外側の主状態を変えなかった。
- [台帳の差分](.local-work/p0/p1-null436/d734d4b/bookworm/delta.json)は D5 の根拠だけ。**部分を維持**。
  [逆引き](.local-work/p0/p1-null441/README.md)では [一般の 1,076 箇所](.local-work/p0/p1-null434/sites.csv)、
  [直接のコードなど 44 箇所](.local-work/p0/p1-null432/review.md)、
  [報告関数を使う 156 箇所](.local-work/p0/p1-null441/calls.csv)を区別した。
  ソース上の位置を照合したもので、各分岐の到達条件・動的なコード値と通知先の確認が残る。

### 補助調査と次の審査

[AVG の規格と実装](.local-work/p0/p1-null439/review.md)および[件数上限の試作](.local-work/p0/p1-null440/README.md)。
台帳作成後に、最低適合の単位集約では非 NULL 入力が最大 1 件であることを照合した。
各版 15 件ずつ 2 組。フラグなしの AVG(1)、AVG(1e0)、AVG(1+1) は 2 行で別々の結果を返した。
既存の集約状態の件数を人工的に上限へ置いた場合、GROUP BY () では次の非 NULL で 22003 になり、
要求の印と説明が欠けた。GQ15 の任意対照。実際に 2^63 行を投入した結果ではない。

[追加の診断](.local-work/p0/p1-null445/README.md)は各版 129 件。フラグなしの 46 件のうち
20 件が 42000、5 件が 22012 で、25 件とも要求の印と説明を確認した。
[MOD の規格](.local-work/p0/p1-null442/review.md)と[実装](.local-work/p0/p1-null443/review.md)、
[実測](.local-work/p0/p1-null445/mod-observations.csv)は別に扱う。124 件中、開放値で FLOAT や
正の尺度を持つ値を渡すと 30 件で説明のない 42601 になった。全件で GF01 が報告される。
拒否時の規格上のコードは未確定。G110・G112 の型違いとともに P1 へ加算しない。

[要求と直接 SQL の境界](.local-work/p0/p1-null447/README.md)を各版 36 組で調べた。
明示した結果列が 63・64 列の場合は成功し、65・256・257 列では要求が 42000、
直接 SQL と gql.flag が 54000 になった。各組の次の要求は正常終了した。
次は §14.11、§4.15.4、§23.1 の適用範囲と 64 列の制限を照合する。
[前回の EXISTS と RETURN * の調査](HANDOFF.md#p1-null424)も未完了。

[Lean の SQL 対照](.local-work/p0/p1-null436/d734d4b/lean-range329.log)は各版 5,142 ブロック、5,157 比較と
CAST の診断 18 組、要求の診断 19 組が一致した。
[追加対照の TAP 007](.local-work/p0/p1-null446/README.md) は共有 ICU 72 の PG19 のログに
負の経過時間が 1 行あり、初回の照合で読み落とした。時刻の読み取りだけを修正し、
各構成とも元ログで全 600 行が一致した。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null436/d734d4b/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null436/d734d4b/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null436/d734d4b/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null436/d734d4b/groups329.log)、[追加の数値試験](.local-work/p0/p1-null436/d734d4b/scales.log)と[丸めの対照](.local-work/p0/p1-null436/d734d4b/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null436/d734d4b/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null436/d734d4b/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-null436/d734d4b/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-null436/d734d4b/routes.log)は
標本 150、明示指定 27、要審査 630。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null436/d734d4b/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-null436/d734d4b/audits.log)、
[抽出した C コード](.local-work/p0/p1-null436/d734d4b/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null436/d734d4b/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-null436/d734d4b/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null436/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 407.9 MiB を削除した。
[削除記録](.local-work/p0/p1-null436/d734d4b/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null436/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 78.3 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-null436/storage71.sh)、[配布物](.local-work/p0/p1-null436/supplement69.sh)、
[型比較](.local-work/p0/p1-null436/type119.sh)、[libpq](.local-work/p0/p1-null436/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null436/client133.sh)、[単位 AVG](.local-work/p0/p1-null436/client135.sh)、[広い尺度](.local-work/p0/p1-null436/client139.sh)、[集約の中間値](.local-work/p0/p1-null436/client140.sh)、[極値と BOOL](.local-work/p0/p1-null436/client144.sh)、[論理式と診断](.local-work/p0/p1-null436/client147.sh)、[積と比較位置](.local-work/p0/p1-null436/client151.sh)、[単位極値](.local-work/p0/p1-null436/client154.sh)、[投影と変換](.local-work/p0/p1-null436/client157.sh)、[グループ集約](.local-work/p0/p1-null436/client159.sh)、[極値と比較相手](.local-work/p0/p1-null436/client164.sh)、[長さと単位極値](.local-work/p0/p1-null436/client169.sh)、[独立した算術式](.local-work/p0/p1-null436/client174.sh)、[極値を含む比較](.local-work/p0/p1-null436/client181.sh)、[積と集約](.local-work/p0/p1-null436/client186.sh)、[固定の加減算](.local-work/p0/p1-null436/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null436/client197.sh)、[参照プロパティ](.local-work/p0/p1-null436/client201.sh)、[行数の検査](.local-work/p0/p1-null436/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null436/count206.sh)、[参照の診断](.local-work/p0/p1-null436/client214.sh)、[分離水準](.local-work/p0/p1-null436/client218.sh)、[取引回復](.local-work/p0/p1-null436/client222.sh)、[接続の分離](.local-work/p0/p1-null436/client228.sh)、[参照と重複排除](.local-work/p0/p1-null436/client233.sh)、[要求引数の型族](.local-work/p0/p1-null436/client238.sh)、[要求引数の宣言](.local-work/p0/p1-null436/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-null436/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-null436/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-null436/client262.sh)、[符号と選択式](.local-work/p0/p1-null436/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-null436/client275.sh)、[集約引数の宣言](.local-work/p0/p1-null436/client289.sh)、[極値の外側の算術](.local-work/p0/p1-null436/client297.sh)、[別名の数値引数](.local-work/p0/p1-null436/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-null436/client311.sh)、[異名引数の比較](.local-work/p0/p1-null436/client316.sh)、[暗黙比較](.local-work/p0/p1-null436/client325.sh)、[数値リテラル](.local-work/p0/p1-null436/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-null436/client345.sh)、[単位集約](.local-work/p0/p1-null436/client354.sh)、[算術の長さ](.local-work/p0/p1-null436/client365.sh)、[符号付きの単位極値](.local-work/p0/p1-null436/client374.sh)、[整数変換と比較](.local-work/p0/p1-null436/client381.sh)、[暗黙比較と集約引数](.local-work/p0/p1-null436/client391.sh)、[単純 CASE の単位極値](.local-work/p0/p1-null436/client400.sh)、[整数と広い正確数](.local-work/p0/p1-null436/client408.sh)、[参照型と集約](.local-work/p0/p1-null436/client416.sh)、[検索 CASE と値の継承](.local-work/p0/p1-null436/client424.sh)、[補助監査](.local-work/p0/p1-null436/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `d29de5f2f3f2594c25974cb825efd6d380f491e5569cc853a67068beedf558d2`
- ソースアーカイブ `41abebb660f5c8f805ceeada5fdffb96c59c0f9138f09d58dd168a83401b5f9b`
- 実行入力 `c4d9732e470f53a47d40a3cba0a4cf827cd4e2303d2986c7c9275faf9d8485f6`
- 台帳入力 `8cff182e331bba84d42e431d1c6ddd688924e1198af222e67a8207f2426e0450`
- [証拠一覧](.local-work/p0/p1-null436/evidence.sha256) `14254b2654ba67a5016ad9263693542eca0c9d41ea2fbd666796f526adafa185`

<a id="p1-null424"></a>
## P1　検索 CASE・リテラル・プロパティの継承と文法上の出現位置（2026-12-28 JST）

`codex/p1-plan-470e17a` の `cfd0a31` から継続した。ローカル main は `470e17a`。
検証候補 `3e735c90def347504916c23c2c256da094524acf`（tree `768c6491d4bddbf5105ad829e2252c4c30ce6004`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null424/3e735c9/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-null424/3e735c9/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した MATCH の INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §4.8.1 D3・4・6・8・9 と式の構文

[実装と審査の境界](docs/iso_24_2_ja.md)、[9 ファイルの差分](.local-work/p0/p1-null423/evidence.sha256)。
[回帰](test/sql/query_minimum.sql)と[型の検査](test/types.c)で、入力の整列キーに渡す行追加後のレコードと
単位表、RETURN に渡す行追加前のレコードと表、評価時の行を区別した。
融合された中間節点は実際の計画の入力と葉から再構成した。全節点を直接観測したとは扱わない。

- 検索 CASE は入力 10・出力 5 方向。§20.7 SR5 で型を定める BNF465 の出力は除いた。
  §5.3.2.6 と Cor.1 適用後の §20.7 SR1・2 に従って略記と単純 CASE を検索 CASE と比較し、
  置換で消える 14 方向を保留した。未選択の 1/2 と 1/0 で尺度 1000 になるケース、
  FALSE セレクター、COALESCE の第 2 引数を選ぶ場合、2 行の異なるキーと結果を検査した。
- リテラルは入力 8・出力 8 方向。2^53+1、末尾ゼロ、指数、真理値、空文字列と引用符を検査した。
  キーと RETURN には異なる値を置き、値が空表で観測できない場合も宣言を確認した。
- プロパティは入力 4・出力 3 方向。ノード・辺と OPTIONAL、プロパティの欠落を対照に、
  §20.11 SR3(b) の IV011 の成員の順序、NULL 許容性、正確数の尺度を確認した。

[事前試作](.local-work/p0/p1-null422/README.md)の後、[配布物](.local-work/p0/p1-null424/3e735c9/null424.log)でも
各版 CASE 74 件、リテラル 32 件、プロパティ 48 件を検査した。
[台帳の差分](.local-work/p0/p1-null424/3e735c9/bookworm/delta.json)は 13 件の試験と理由、うち 5 件で根拠も更新。
合格 6 件・部分 7 件の判定は不変。標本は 38 方向増え、明示指定の試験を 6 件追加した。
[文法の位置別集計](tools/iso_coverage.py)では入力 590 箇所中、単一の参照は標本 89、明示指定 12、要審査 393。
同じ親子が複数回現れる 96 箇所は別枠。出力は 272 箇所中、標本 55、明示指定 14、要審査 203。

### 次の調査

[§4.9.2 D5](.local-work/p0/p1-null428/review.md) の [libpq 試作](.local-work/p0/p1-null430/README.md)では各版 37 要求で
必須のサーバー側 13 コードを照合した。先行警告が異なる順で出る場合と主状態、SQL 側の失敗、結果解放後の保持、
次の要求での回復を確認した。[中断の対照](.local-work/p0/p1-null430/client.diff)も TAP 005 で両版通過した。
[報告箇所の逆引き](.local-work/p0/p1-null431/README.md)で ereport 611 件を抽出した。
直接コードを含む 41 件と動的な 3 件を優先し、先行する例外、直接 SQL と GQL 要求の境界を調べる。

[EXISTS の規格照合](.local-work/p0/p1-null427/review.md)と[単独ノードの試作](.local-work/p0/p1-null429/README.md)。
各版 116 件のうち、欄の順序を固定した 32 件は §4.15.4 の集合と実装順を区別して再照合した。
残る 4 件は長い CASE で RETURN * の宣言が代表の出現にしかなかった。
[限定した変更](.local-work/p0/p1-null429/plan.c.diff)で WHERE のない 2 件の各出現が宣言を保持した。
異なるローカル名を交互に使う追加 32 件中、長い 16 件でも各 1 から 180 箇所になった。値と機能報告は不変。
相関条件の 2 件は未対応。共有自体が規格違反かどうかは未確定。

[非公開の集約列](.local-work/p0/p1-null425/README.md)は各版 42 対照・504 件で独立射影の型と一致した。
以上の追加試作は合格に含めない。

[Lean の SQL 対照](.local-work/p0/p1-null424/3e735c9/lean-range329.log)は各版 5,142 ブロック、5,157 比較と
CAST の診断 18 組、要求の診断 19 組が一致した。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null424/3e735c9/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null424/3e735c9/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null424/3e735c9/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null424/3e735c9/groups329.log)、[追加の数値試験](.local-work/p0/p1-null424/3e735c9/scales.log)と[丸めの対照](.local-work/p0/p1-null424/3e735c9/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null424/3e735c9/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null424/3e735c9/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-null424/3e735c9/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-null424/3e735c9/routes.log)は
標本 150、明示指定 27、要審査 630。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null424/3e735c9/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-null424/3e735c9/audits.log)、
[抽出した C コード](.local-work/p0/p1-null424/3e735c9/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null424/3e735c9/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-null424/3e735c9/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null424/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 407.8 MiB を削除した。
[削除記録](.local-work/p0/p1-null424/3e735c9/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null424/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 180.0 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-null424/storage71.sh)、[配布物](.local-work/p0/p1-null424/supplement69.sh)、
[型比較](.local-work/p0/p1-null424/type119.sh)、[libpq](.local-work/p0/p1-null424/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null424/client133.sh)、[単位 AVG](.local-work/p0/p1-null424/client135.sh)、[広い尺度](.local-work/p0/p1-null424/client139.sh)、[集約の中間値](.local-work/p0/p1-null424/client140.sh)、[極値と BOOL](.local-work/p0/p1-null424/client144.sh)、[論理式と診断](.local-work/p0/p1-null424/client147.sh)、[積と比較位置](.local-work/p0/p1-null424/client151.sh)、[単位極値](.local-work/p0/p1-null424/client154.sh)、[投影と変換](.local-work/p0/p1-null424/client157.sh)、[グループ集約](.local-work/p0/p1-null424/client159.sh)、[極値と比較相手](.local-work/p0/p1-null424/client164.sh)、[長さと単位極値](.local-work/p0/p1-null424/client169.sh)、[独立した算術式](.local-work/p0/p1-null424/client174.sh)、[極値を含む比較](.local-work/p0/p1-null424/client181.sh)、[積と集約](.local-work/p0/p1-null424/client186.sh)、[固定の加減算](.local-work/p0/p1-null424/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null424/client197.sh)、[参照プロパティ](.local-work/p0/p1-null424/client201.sh)、[行数の検査](.local-work/p0/p1-null424/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null424/count206.sh)、[参照の診断](.local-work/p0/p1-null424/client214.sh)、[分離水準](.local-work/p0/p1-null424/client218.sh)、[取引回復](.local-work/p0/p1-null424/client222.sh)、[接続の分離](.local-work/p0/p1-null424/client228.sh)、[参照と重複排除](.local-work/p0/p1-null424/client233.sh)、[要求引数の型族](.local-work/p0/p1-null424/client238.sh)、[要求引数の宣言](.local-work/p0/p1-null424/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-null424/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-null424/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-null424/client262.sh)、[符号と選択式](.local-work/p0/p1-null424/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-null424/client275.sh)、[集約引数の宣言](.local-work/p0/p1-null424/client289.sh)、[極値の外側の算術](.local-work/p0/p1-null424/client297.sh)、[別名の数値引数](.local-work/p0/p1-null424/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-null424/client311.sh)、[異名引数の比較](.local-work/p0/p1-null424/client316.sh)、[暗黙比較](.local-work/p0/p1-null424/client325.sh)、[数値リテラル](.local-work/p0/p1-null424/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-null424/client345.sh)、[単位集約](.local-work/p0/p1-null424/client354.sh)、[算術の長さ](.local-work/p0/p1-null424/client365.sh)、[符号付きの単位極値](.local-work/p0/p1-null424/client374.sh)、[整数変換と比較](.local-work/p0/p1-null424/client381.sh)、[暗黙比較と集約引数](.local-work/p0/p1-null424/client391.sh)、[単純 CASE の単位極値](.local-work/p0/p1-null424/client400.sh)、[整数と広い正確数](.local-work/p0/p1-null424/client408.sh)、[参照型と集約](.local-work/p0/p1-null424/client416.sh)、[検索 CASE と値の継承](.local-work/p0/p1-null424/client424.sh)、[補助監査](.local-work/p0/p1-null424/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `558ab82bfd623a2cf45307b8224c54dc27e8f7bac6587481942d7e31ac08bdd1`
- ソースアーカイブ `1b96a46c4c689e5b5eb1a6f968a2f623ae531d4017fdc0871c7e10163ec4947d`
- 実行入力 `656ea40eaad3a79c1b9d3f24a78e9ba48ba9c27e624e960793bb77f5a3a209ea`
- 台帳入力 `883866df742f8515bc1046799f0f715320c60d195985233793b741ba98d23382`
- [証拠一覧](.local-work/p0/p1-null424/evidence.sha256) `4e447903a4e595339f4ff3ddd026d7a1f5738767682ef261b04a9e702621634a`

<a id="p1-null416"></a>
## P1　参照型を引数に取る集約と入出力の継承（2026-12-28 JST）

`codex/p1-plan-470e17a` の `ac6855d` から継続した。ローカル main は `470e17a`。
検証候補 `b0fb53e46fd7dea4ac29fff1058e202efb71df00`（tree `1a0999518f1f22d98c01e3ff162a933101208d38`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null416/b0fb53e/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-null416/b0fb53e/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した MATCH の INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### 集約で参照を ID に変換した後の宣言

[プランナ](src/query/plan.c)で、COUNT・MIN・MAX が同じグラフの参照を ID で扱うときに
条件式が返すノード・辺の区別を保存した。引数の NULL 許容性は評価用の行と各結果式から復元する。
明示 GRAPH_ID は対象外。§20.9 SR6 の引数宣言と GR5(b) の行ごとの評価を分け、
§20.7 SR5 により選択されなかった OPTIONAL の変数も宣言に反映する。
[13 ファイルの差分](.local-work/p0/p1-null417/evidence.sha256)を保存した。

[COUNT の試作](.local-work/p0/p1-null405/README.md)では各版で RETURN 612 件、整列キー 306 件の
引数が ANY になった。[MIN と MAX の比較](.local-work/p0/p1-null414/README.md)では
各版 1,584 件中、RETURN 1,224 件で ANY から NODE または EDGE に復元した。
整列キーでは既に同じ型で、612 件で内部の識別だけが変わった。値と機能報告は不変。
試作の件数は候補の合格に含めない。

[回帰](test/sql/query_minimum.sql)と[プランの検査](test/types.c)を追加した。
[各版の配布モジュール](.local-work/p0/p1-null416/b0fb53e/null416.log)でも次を確認した。

- `aggregate_inheritance` は 250 件。§4.8.1 D3・4・6・8・9 と §20.9 SR6・7(b)・8(c,d) を照合した。
  BNF454 → 455 → 479 の入力と出力、479 → 480 → 443 の入力を検査した。
  COUNT(*) は一般集合関数の引数を持たない。出力レコード・表の省略と結果の型を別々に検査した。
- `reference_aggregate_sites` は 2,376 件。うち 468 件は両方の flag で機能報告なし。
  単独の射影と集約引数の宣言、整列キー、空入力、OPTIONAL、DISTINCT、
  COUNT の結果と MIN・MAX の参照値、明示 GRAPH_ID を照合した。
  初回の名前付き MATCH での GA04 の解釈は確定していない。

[台帳差分](.local-work/p0/p1-null416/b0fb53e/bookworm/delta.json)は 9 件の根拠・理由・試験。
§20.9 SR7 は合格を維持し、残る 8 件は部分を維持した。

### 次の調査

[CASE](.local-work/p0/p1-null418/review.md)、
[リテラル](.local-work/p0/p1-null419/review.md)、
[プロパティ](.local-work/p0/p1-null420/review.md)で既定の継承経路を調べている。
[別の試作](.local-work/p0/p1-null415/README.md)は各版 48 件、32 件、48 件。
§5.3.2.6 の置換後に適用する規則と、書かれた構文で確認できる標本を区別する。
候補に含めていないため、合格にも標本の総数にも加えていない。

[Lean の SQL 対照](.local-work/p0/p1-null416/b0fb53e/lean-range329.log)は各版 5,142 ブロック、5,157 比較と
CAST の診断 18 組、要求の診断 19 組が一致した。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null416/b0fb53e/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null416/b0fb53e/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null416/b0fb53e/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null416/b0fb53e/groups329.log)、[追加の数値試験](.local-work/p0/p1-null416/b0fb53e/scales.log)と[丸めの対照](.local-work/p0/p1-null416/b0fb53e/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null416/b0fb53e/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null416/b0fb53e/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-null416/b0fb53e/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-null416/b0fb53e/routes.log)は
標本 112、明示指定 27、要審査 668。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null416/b0fb53e/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-null416/b0fb53e/audits.log)、
[抽出した C コード](.local-work/p0/p1-null416/b0fb53e/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null416/b0fb53e/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-null416/b0fb53e/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null416/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 407.1 MiB を削除した。
[削除記録](.local-work/p0/p1-null416/b0fb53e/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null416/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 179.5 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-null416/storage71.sh)、[配布物](.local-work/p0/p1-null416/supplement69.sh)、
[型比較](.local-work/p0/p1-null416/type119.sh)、[libpq](.local-work/p0/p1-null416/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null416/client133.sh)、[単位 AVG](.local-work/p0/p1-null416/client135.sh)、[広い尺度](.local-work/p0/p1-null416/client139.sh)、[集約の中間値](.local-work/p0/p1-null416/client140.sh)、[極値と BOOL](.local-work/p0/p1-null416/client144.sh)、[論理式と診断](.local-work/p0/p1-null416/client147.sh)、[積と比較位置](.local-work/p0/p1-null416/client151.sh)、[単位極値](.local-work/p0/p1-null416/client154.sh)、[投影と変換](.local-work/p0/p1-null416/client157.sh)、[グループ集約](.local-work/p0/p1-null416/client159.sh)、[極値と比較相手](.local-work/p0/p1-null416/client164.sh)、[長さと単位極値](.local-work/p0/p1-null416/client169.sh)、[独立した算術式](.local-work/p0/p1-null416/client174.sh)、[極値を含む比較](.local-work/p0/p1-null416/client181.sh)、[積と集約](.local-work/p0/p1-null416/client186.sh)、[固定の加減算](.local-work/p0/p1-null416/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null416/client197.sh)、[参照プロパティ](.local-work/p0/p1-null416/client201.sh)、[行数の検査](.local-work/p0/p1-null416/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null416/count206.sh)、[参照の診断](.local-work/p0/p1-null416/client214.sh)、[分離水準](.local-work/p0/p1-null416/client218.sh)、[取引回復](.local-work/p0/p1-null416/client222.sh)、[接続の分離](.local-work/p0/p1-null416/client228.sh)、[参照と重複排除](.local-work/p0/p1-null416/client233.sh)、[要求引数の型族](.local-work/p0/p1-null416/client238.sh)、[要求引数の宣言](.local-work/p0/p1-null416/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-null416/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-null416/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-null416/client262.sh)、[符号と選択式](.local-work/p0/p1-null416/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-null416/client275.sh)、[集約引数の宣言](.local-work/p0/p1-null416/client289.sh)、[極値の外側の算術](.local-work/p0/p1-null416/client297.sh)、[別名の数値引数](.local-work/p0/p1-null416/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-null416/client311.sh)、[異名引数の比較](.local-work/p0/p1-null416/client316.sh)、[暗黙比較](.local-work/p0/p1-null416/client325.sh)、[数値リテラル](.local-work/p0/p1-null416/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-null416/client345.sh)、[単位集約](.local-work/p0/p1-null416/client354.sh)、[算術の長さ](.local-work/p0/p1-null416/client365.sh)、[符号付きの単位極値](.local-work/p0/p1-null416/client374.sh)、[整数変換と比較](.local-work/p0/p1-null416/client381.sh)、[暗黙比較と集約引数](.local-work/p0/p1-null416/client391.sh)、[単純 CASE の単位極値](.local-work/p0/p1-null416/client400.sh)、[整数と広い正確数](.local-work/p0/p1-null416/client408.sh)、[参照型と集約](.local-work/p0/p1-null416/client416.sh)、[補助監査](.local-work/p0/p1-null416/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `87aaa8138c11dc2cc3f5d47146943a7750df05edba2de0e5912b695881b5c626`
- ソースアーカイブ `fce87c5420cd2ddb55183bf5fe86346dc236063f8e7b3225bc6a573103d15197`
- 実行入力 `dd3967aae4fce01e73dd519f8a687d6476406c599b4a5e39ce114f299edad531`
- 台帳入力 `3bee2b0c59efb919c2553cc476bb05e9bd5c3b0d0b99ccc37d8e17585c3b9a28`
- [証拠一覧](.local-work/p0/p1-null416/evidence.sha256) `fff36585aa649d804db5bb8e2d2f5a22a9d9e975b91108ecf7619488e5a0edb5`

<a id="p1-null408"></a>
## P1　整数と広い正確数の CASE・COALESCE（2026-12-28 JST）

`codex/p1-plan-470e17a` の `78ad2c7` から継続した。ローカル main は `470e17a`。
検証候補 `032a16f4bbf5ea8b1446b0062e59708277a11c07`（tree `2b1cd0a39080df9e12f2d906b8d0232f88fa7132`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null408/032a16f/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-null408/032a16f/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した MATCH の INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### 正確数の内部計算と SQL 列での出力

[実装](src/query/plan.c)と[回帰](test/sql/query_minimum.sql)を更新した。
[12 ファイルの差分](.local-work/p0/p1-null409/evidence.sha256)を保存した。
§4.16.5.3 の二進整数と浮動小数点数はいずれも基数 2 と記録される。
`wide_exact_choice` では型族を使って近似数を区別する。静的な正確数の枝を持つ
CASE・COALESCE は、整数の枝があっても広い尺度のまま評価できる。
開放型、和型、動的な代入候補がある場合の制限は維持した。

- `wide_integer_choices` は 648 件。セレクターのある CASE と検索 CASE、COALESCE で
  結果の精度・尺度、値、機能報告、診断を確認した。うち空入力 216 件で整列キーと
  RETURN の加算内部の宣言も照合した。§20.7 GR2、§22.19 SR4(d) に従い、
  尺度 16383 の正確数と 1/2 の積を選ぶ場合、整数の枝との結果は DECIMAL(148455,17383) となる。
- `wide_integer_boundaries` は 144 件。§4.16.5.2 D15・19 に照らし、尺度 15383、15384、16383 の
  正確数と 1/2 および 1/3 の積を使用した。直接式と NEXT の出力で、2^53+1 の一の位、
  小数の末尾までの実値、空入力 48 件、SQL に格納できない場合の 22003 の 24 件を確認した。
- `wide_integer_widths` は任意機能の対照 26 件。明示 CAST で符号付き 6 幅と
  符号なし 7 幅の両端を試し、選択順を入れ替えた。

[両版の配布モジュール](.local-work/p0/p1-null408/032a16f/null408.log)で
[旧候補と比較した試作](.local-work/p0/p1-null402/README.md)と同じ結果を得た。
各版 648 件中、114 件で 22003 が解消し、正値を確認した。うち両方の flag で無診断は 78 件、
明示 CAST の対照は 36 件。既存の成功 516 件と FLOAT64 変換時の範囲外 18 件は不変。
[符号・丸め・集約 306 件、出力 144 件](.local-work/p0/p1-null403/README.md)も照合した。
これらと[事前検査](.local-work/p0/p1-null404/README.md)には重複がある。
[台帳差分](.local-work/p0/p1-null408/032a16f/bookworm/delta.json)は 11 件の根拠、理由、試験。
いずれも部分を維持した。

### 次の調査

[COUNT の宣言](.local-work/p0/p1-null405/README.md)を §20.9 SR6 と §4.8.1 に照らして調べた。
集約が条件式をローカルな ID に変換すると、独立した射影で NODE・EDGE になる式が
RETURN 612 件と整列キー 306 件で ANY になった。両版とも同じ結果である。
[別の試作](.local-work/p0/p1-null405/plan.c.diff)では参照の種別を保持し、評価行で NULL 許容性を復元した。
[回帰案](.local-work/p0/p1-null411/README.md)は集約の 250 計画と COUNT の 792 件。
このうち COUNT の 156 件は両方の flag で無診断。試作と本検証は区別する。

[開放プロパティの追加観察](.local-work/p0/p1-null410/README.md)では各版 1,050 件中、
正確数の範囲外 243 件、比較不能 18 件。いずれもグラフを指定した flag が GV65 を報告した。
IV011 への代入と SQL 上の値の制約を区別し、動的な型候補の経路を調べる。
この観察と COUNT の試作は合格に算入しない。

[Lean の SQL 対照](.local-work/p0/p1-null408/032a16f/lean-range329.log)は各版 5,142 ブロック、5,157 比較と
CAST の診断 18 組、要求の診断 19 組が一致した。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null408/032a16f/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null408/032a16f/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null408/032a16f/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null408/032a16f/groups329.log)、[追加の数値試験](.local-work/p0/p1-null408/032a16f/scales.log)と[丸めの対照](.local-work/p0/p1-null408/032a16f/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null408/032a16f/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null408/032a16f/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-null408/032a16f/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-null408/032a16f/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null408/032a16f/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-null408/032a16f/audits.log)、
[抽出した C コード](.local-work/p0/p1-null408/032a16f/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null408/032a16f/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-null408/032a16f/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null408/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 406.7 MiB を削除した。
[削除記録](.local-work/p0/p1-null408/032a16f/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null408/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 179.2 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-null408/storage71.sh)、[配布物](.local-work/p0/p1-null408/supplement69.sh)、
[型比較](.local-work/p0/p1-null408/type119.sh)、[libpq](.local-work/p0/p1-null408/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null408/client133.sh)、[単位 AVG](.local-work/p0/p1-null408/client135.sh)、[広い尺度](.local-work/p0/p1-null408/client139.sh)、[集約の中間値](.local-work/p0/p1-null408/client140.sh)、[極値と BOOL](.local-work/p0/p1-null408/client144.sh)、[論理式と診断](.local-work/p0/p1-null408/client147.sh)、[積と比較位置](.local-work/p0/p1-null408/client151.sh)、[単位極値](.local-work/p0/p1-null408/client154.sh)、[投影と変換](.local-work/p0/p1-null408/client157.sh)、[グループ集約](.local-work/p0/p1-null408/client159.sh)、[極値と比較相手](.local-work/p0/p1-null408/client164.sh)、[長さと単位極値](.local-work/p0/p1-null408/client169.sh)、[独立した算術式](.local-work/p0/p1-null408/client174.sh)、[極値を含む比較](.local-work/p0/p1-null408/client181.sh)、[積と集約](.local-work/p0/p1-null408/client186.sh)、[固定の加減算](.local-work/p0/p1-null408/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null408/client197.sh)、[参照プロパティ](.local-work/p0/p1-null408/client201.sh)、[行数の検査](.local-work/p0/p1-null408/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null408/count206.sh)、[参照の診断](.local-work/p0/p1-null408/client214.sh)、[分離水準](.local-work/p0/p1-null408/client218.sh)、[取引回復](.local-work/p0/p1-null408/client222.sh)、[接続の分離](.local-work/p0/p1-null408/client228.sh)、[参照と重複排除](.local-work/p0/p1-null408/client233.sh)、[要求引数の型族](.local-work/p0/p1-null408/client238.sh)、[要求引数の宣言](.local-work/p0/p1-null408/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-null408/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-null408/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-null408/client262.sh)、[符号と選択式](.local-work/p0/p1-null408/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-null408/client275.sh)、[集約引数の宣言](.local-work/p0/p1-null408/client289.sh)、[極値の外側の算術](.local-work/p0/p1-null408/client297.sh)、[別名の数値引数](.local-work/p0/p1-null408/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-null408/client311.sh)、[異名引数の比較](.local-work/p0/p1-null408/client316.sh)、[暗黙比較](.local-work/p0/p1-null408/client325.sh)、[数値リテラル](.local-work/p0/p1-null408/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-null408/client345.sh)、[単位集約](.local-work/p0/p1-null408/client354.sh)、[算術の長さ](.local-work/p0/p1-null408/client365.sh)、[符号付きの単位極値](.local-work/p0/p1-null408/client374.sh)、[整数変換と比較](.local-work/p0/p1-null408/client381.sh)、[暗黙比較と集約引数](.local-work/p0/p1-null408/client391.sh)、[単純 CASE の単位極値](.local-work/p0/p1-null408/client400.sh)、[整数と広い正確数](.local-work/p0/p1-null408/client408.sh)、[補助監査](.local-work/p0/p1-null408/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `36a8ca33b091265c51994c7253d93b5846890fc52cf4ac6caa00e49993036d6b`
- ソースアーカイブ `97a24caf7d92aa8c5bb656e65288e7446d06be420631cb619f3e8e45bc554e66`
- 実行入力 `9521c35c95a7d7df2d94793fa7d46cbe9e0bda0bac1bc5b745e802b40fc32f36`
- 台帳入力 `fd7589beddf3887ceb597cb4786f78ef971b02030c51d2aa4a8fb6d43f3220aa`
- [証拠一覧](.local-work/p0/p1-null408/evidence.sha256) `f80ee52aa6ad75b3cecefe235a6c3d72452545d37d97653f66b4b3e049985458`

<a id="p1-null400"></a>
## P1　単純 CASE の単位極値と比較宣言（2026-12-28 JST）

`codex/p1-plan-470e17a` の `87ffa92` から継続した。ローカル main は `470e17a`。
検証候補 `ddb07119bbfa5f20343bdc8106890359d0d2cd9d`（tree `5eb7f8811d2c10b7d959bf8bce664e6664f00ac6`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null400/ddb0711/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-null400/ddb0711/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した MATCH の INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### 単純 CASE の比較相手と単位集約

[実装](src/query/plan.c)と[回帰](test/sql/query_minimum.sql)を更新した。
[変更した14ファイル](.local-work/p0/p1-null401/evidence.sha256)の差分を保存した。
Cor.1 の §20.7 SR2 に基づき、セレクターと各 WHEN の比較に共通する文脈型を調べる。
後続の WHEN やコンマで列挙した候補も調べてから、裸の NULL と単位集約の MIN・MAX に型を付ける。
たとえば `CASE NULL WHEN = MIN(NULL) THEN TRUE WHEN 1e0 THEN TRUE ELSE FALSE END` は、
セレクター、集約の引数と結果がすべて NULL 許容の FLOAT64 となり、公開列は非 NULL の BOOL となる。

- `simple_extremum_peers` 576 件では選択子側と WHEN 側を交換し、明示比較を対照に
  [検査関数](test/types.c)で各位置の型と NULL 許容性を確認した。
- `case_extremum_parameters` 174 件は INT32、FLOAT64、DECIMAL、STRING の要求引数を
  実値と型付き NULL で検査した。
- `case_extremum_signs` 72 件は ID085 の既定 BOOL や非数値しか根拠がない場合、
  符号付きの単位極値や NULL を 42000 とする。先に一致する WHEN と空入力も含む。

[配布モジュールの追加検査](.local-work/p0/p1-null400/ddb0711/null400.log)では各版 300 件中
144 件の宣言を補い、値、状態と機能報告を維持した。このうち 96 件は集約外にも裸の NULL がある。
符号付きの 480 件では数値の根拠がない 186 件で算術の 42000 を確認した。
[試作](.local-work/p0/p1-null397/README.md)と本検証の件数は重複する。
[従来の追加試験](.local-work/p0/p1-null400/check62.py)の mixed57 では直前の候補から
144 件に注釈が増え、32 件は実行前の 42000 に変わった。旧期待で停止したため、
この 176 件を式別に指定し、消える警告の数も照合して再実行した。
宣言が競合する場合、二項式からの逆算、単位以外の集約は保留する。
[台帳差分](.local-work/p0/p1-null400/ddb0711/bookworm/delta.json)は根拠、理由、試験の 11 件。
§19.3 GR2、§20.7 SR2 は合格を維持し、他の 9 件は部分を維持した。

### 次の調査

[試作と観察](.local-work/p0/p1-null402/README.md)は今回の合格に含めていない。
[各版 648 件](.local-work/p0/p1-null402/check.log)で、尺度 16383 の正確数
`$x = 10^-16383` の積 `$x*(1/2)` を選ぶ CASE・COALESCE を 0 と比較した。
未選択の枝が 1 なら成功するのに、CHAR_LENGTH や整数パラメーターなどを使うと 22003 になる。
[二進整数を正確数とする試作](.local-work/p0/p1-null402/plan.c.diff)では
各版 114 件が正値を返した。うち 78 件は両 flag で無診断、36 件は任意の明示 CAST。
他の成功 516 件と近似数での範囲外 18 件は不変。
[回帰案の事前検査](.local-work/p0/p1-null403/README.md)は同じ試作で 648 件、
符号・丸め・集約 306 件、直接と NEXT の公開 144 件を両版で確認した。
期待値の numeric 化による誤診断を避けて文字列で照合し、空入力 48 件と公開時の 22003 の 24 件を区別した。
§4.16.5.2 D15・19、§4.16.5.3、§20.7 GR2 と §22.19 SR4(d) を照合し、
宣言尺度 17383 と公開時の格納制約、近似数への丸めを区別する。

[別の試作](.local-work/p0/p1-null398/aggregate.c)では整列キーと RETURN の 250 計画を調べた。
COUNT の引数を独立した射影と比べると直接のノード・辺変数 36 件は一致し、
条件式 216 件は RETURN 側で型族の検査に失敗した。要求自体は成功した。
整列キー側を独立に調べ、グラフ ID への置換前後で宣言を確認する。名前付き MATCH は GA04 の対照。

[Lean の SQL 対照](.local-work/p0/p1-null400/ddb0711/lean-range329.log)は各版 5,142 ブロック、5,157 比較と
CAST の診断 18 組、要求の診断 19 組が一致した。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null400/ddb0711/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null400/ddb0711/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null400/ddb0711/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null400/ddb0711/groups329.log)、[追加の数値試験](.local-work/p0/p1-null400/ddb0711/scales.log)と[丸めの対照](.local-work/p0/p1-null400/ddb0711/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null400/ddb0711/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null400/ddb0711/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-null400/ddb0711/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-null400/ddb0711/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null400/ddb0711/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-null400/ddb0711/audits.log)、
[抽出した C コード](.local-work/p0/p1-null400/ddb0711/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null400/ddb0711/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-null400/ddb0711/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null400/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 406.5 MiB を削除した。
[削除記録](.local-work/p0/p1-null400/ddb0711/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null400/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 223.8 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-null400/storage71.sh)、[配布物](.local-work/p0/p1-null400/supplement69.sh)、
[型比較](.local-work/p0/p1-null400/type119.sh)、[libpq](.local-work/p0/p1-null400/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null400/client133.sh)、[単位 AVG](.local-work/p0/p1-null400/client135.sh)、[広い尺度](.local-work/p0/p1-null400/client139.sh)、[集約の中間値](.local-work/p0/p1-null400/client140.sh)、[極値と BOOL](.local-work/p0/p1-null400/client144.sh)、[論理式と診断](.local-work/p0/p1-null400/client147.sh)、[積と比較位置](.local-work/p0/p1-null400/client151.sh)、[単位極値](.local-work/p0/p1-null400/client154.sh)、[投影と変換](.local-work/p0/p1-null400/client157.sh)、[グループ集約](.local-work/p0/p1-null400/client159.sh)、[極値と比較相手](.local-work/p0/p1-null400/client164.sh)、[長さと単位極値](.local-work/p0/p1-null400/client169.sh)、[独立した算術式](.local-work/p0/p1-null400/client174.sh)、[極値を含む比較](.local-work/p0/p1-null400/client181.sh)、[積と集約](.local-work/p0/p1-null400/client186.sh)、[固定の加減算](.local-work/p0/p1-null400/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null400/client197.sh)、[参照プロパティ](.local-work/p0/p1-null400/client201.sh)、[行数の検査](.local-work/p0/p1-null400/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null400/count206.sh)、[参照の診断](.local-work/p0/p1-null400/client214.sh)、[分離水準](.local-work/p0/p1-null400/client218.sh)、[取引回復](.local-work/p0/p1-null400/client222.sh)、[接続の分離](.local-work/p0/p1-null400/client228.sh)、[参照と重複排除](.local-work/p0/p1-null400/client233.sh)、[要求引数の型族](.local-work/p0/p1-null400/client238.sh)、[要求引数の宣言](.local-work/p0/p1-null400/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-null400/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-null400/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-null400/client262.sh)、[符号と選択式](.local-work/p0/p1-null400/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-null400/client275.sh)、[集約引数の宣言](.local-work/p0/p1-null400/client289.sh)、[極値の外側の算術](.local-work/p0/p1-null400/client297.sh)、[別名の数値引数](.local-work/p0/p1-null400/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-null400/client311.sh)、[異名引数の比較](.local-work/p0/p1-null400/client316.sh)、[暗黙比較](.local-work/p0/p1-null400/client325.sh)、[数値リテラル](.local-work/p0/p1-null400/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-null400/client345.sh)、[単位集約](.local-work/p0/p1-null400/client354.sh)、[算術の長さ](.local-work/p0/p1-null400/client365.sh)、[符号付きの単位極値](.local-work/p0/p1-null400/client374.sh)、[整数変換と比較](.local-work/p0/p1-null400/client381.sh)、[暗黙比較と集約引数](.local-work/p0/p1-null400/client391.sh)、[単純 CASE の単位極値](.local-work/p0/p1-null400/client400.sh)、[補助監査](.local-work/p0/p1-null400/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `c43f80eb0f6fd0eb62c016d1f64cccac28dc4d716fc6ed255abbd045dc9e86ef`
- ソースアーカイブ `8b2586a1d1c4ed8903601ee8378b2afd5113e1431273db7455fdcda76f3d12ba`
- 実行入力 `c725dfac0c97e70c0c2f0973cdf70f37988b2d8675b78d900b77f62bbb0fc5be`
- 台帳入力 `c7ef15658cc5449ba41d545d0aa01e3dece75d8ecb5b9543bdb85c8a07c23c7d`
- [証拠一覧](.local-work/p0/p1-null400/evidence.sha256) `812c4ecfd28dc631077b2a301709f4d5a904ebfe6b28a8b9fddf3b0d58887f84`

<a id="p1-null391"></a>
## P1　暗黙比較と集約内の NULL の文脈型（2026-12-28 JST）

`codex/p1-plan-470e17a` の `ad48d14` から継続した。ローカル main は `470e17a`。
検証候補 `a501156c52e27eec2b89a36c1868e7158c38f231`（tree `7e4c0b6f365c19797bd994c7b305933ce32682b7`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null391/a501156/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-null391/a501156/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した MATCH の INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### 単純 CASE・NULLIF と比較の文脈

[プランナ](src/query/plan.c)は §20.7 SR1・SR2（Cor.1）の等価な比較で、要求辞書にある
ノード・辺参照のプロパティから得た型を明示比較と共通の処理で調べる。符号の下にある
CASE・COALESCE でも、各枝の数値型と尺度が確定している場合は同じ扱いにする。
NULLIF の比較と結果の出現箇所は区別する。§21.2 SR67 で独立に宣言が分かる相手の
NULL 許容型を使うのはこの実装の方針である。型が競合する WHEN や尺度の上限しか
分からない積からは型を決めず、ID085 の BOOL も一律に補わない。

[回帰](test/sql/query_minimum.sql)に次の 4 ブロックを追加した。[検査関数](test/types.c)で
値だけでは区別できない型注釈、尺度、NULL 許容性も確認する。

- `reference_implicit_peers` は 624 件と複数 WHEN・コンマ列の 336 件。比較の順序も入れ替えた。
- `extremum_numeric_peers` は 432 件。§20.9 SR6・8(c) と §20.21 SR2 のもとで
  単位 MIN・MAX の NULL 引数と結果、符号を、数値の要求引数および型付き NULL と照合した。
- `extremum_saved_peers` は 80 件。IW006 の SQL NULL は保存済みの宣言がある場合と
  ない場合を区別する。保存は INT32・DECIMAL。要求引数の FLOAT64 は検証したが、
  [セッションへの保存](.local-work/p0/p1-null389/18/float-session.log)は未対応である。
- `signed_set_sites` は 360 文、結果 1,080 列。COUNT・SUM・AVG・MIN・MAX、
  指定なし・ALL・DISTINCT、単位入力と匿名 MATCH の 2 行・0 行で、
  入力行における引数、集約結果、正負の符号と公開列の型を区別して値と照合した。

[両版の配布モジュール](.local-work/p0/p1-null391/a501156/null391.log)で
[試作との差分](.local-work/p0/p1-null390/README.md)も確認した。
旧候補との比較で有効な 1,138 件中 696 件、数値引数 1,512 件中 288 件の注釈が改善した。
比較の結果・状態・機能報告は維持した。既存の[比較対照](.local-work/p0/p1-null391/a501156/null381.log)
4,288 件中、同じ商を返す枝の 336 件も型が判明した。未注釈を含む対照を合格数に足さない。
事前の台帳検査で既存ブロック名との重複を検出し、新規分を改名して候補を作成した。

[台帳差分](.local-work/p0/p1-null391/a501156/bookworm/delta.json)は根拠・理由・試験の 13 件。
§19.3 GR2、§20.7 SR2、§20.9 SR7 は合格を維持し、残る 10 件は部分を維持した。

### 次の調査

[単純 CASE と単位集約](.local-work/p0/p1-null394/README.md)の[各版 300 件](.local-work/p0/p1-null394/check.log)で、
非 BOOL の比較相手を持つ 144 件の MIN・MAX 内の NULL に型が付かない。
うち 96 件は集約外の裸の NULL にも注釈がない。明示比較、単純 CASE の直接の NULL、
BOOL を対照とした。配布物の結果に加え、集約引数の直接検査には候補外の検査関数を使った。
この観察は合格に算入しない。§20.7 SR2 と §20.9 SR6・8(c)、§21.2 SR67 を照合し、
共通の数値宣言があるときの型の伝播と、WHEN 同士の宣言の競合を切り分ける。
`1+(-NULL)` の内側の NULL の宣言、§4.16.5.2 D15・19 の通常代入も残っている。

[Lean の SQL 対照](.local-work/p0/p1-null391/a501156/lean-range329.log)は各版 5,142 ブロック、5,157 比較と
CAST の診断 18 組、要求の診断 19 組が一致した。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null391/a501156/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null391/a501156/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null391/a501156/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null391/a501156/groups329.log)、[追加の数値試験](.local-work/p0/p1-null391/a501156/scales.log)と[丸めの対照](.local-work/p0/p1-null391/a501156/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null391/a501156/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null391/a501156/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-null391/a501156/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-null391/a501156/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null391/a501156/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-null391/a501156/audits.log)、
[抽出した C コード](.local-work/p0/p1-null391/a501156/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null391/a501156/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-null391/a501156/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null391/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 406.2 MiB を削除した。
[削除記録](.local-work/p0/p1-null391/a501156/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null391/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 134.0 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-null391/storage71.sh)、[配布物](.local-work/p0/p1-null391/supplement69.sh)、
[型比較](.local-work/p0/p1-null391/type119.sh)、[libpq](.local-work/p0/p1-null391/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null391/client133.sh)、[単位 AVG](.local-work/p0/p1-null391/client135.sh)、[広い尺度](.local-work/p0/p1-null391/client139.sh)、[集約の中間値](.local-work/p0/p1-null391/client140.sh)、[極値と BOOL](.local-work/p0/p1-null391/client144.sh)、[論理式と診断](.local-work/p0/p1-null391/client147.sh)、[積と比較位置](.local-work/p0/p1-null391/client151.sh)、[単位極値](.local-work/p0/p1-null391/client154.sh)、[投影と変換](.local-work/p0/p1-null391/client157.sh)、[グループ集約](.local-work/p0/p1-null391/client159.sh)、[極値と比較相手](.local-work/p0/p1-null391/client164.sh)、[長さと単位極値](.local-work/p0/p1-null391/client169.sh)、[独立した算術式](.local-work/p0/p1-null391/client174.sh)、[極値を含む比較](.local-work/p0/p1-null391/client181.sh)、[積と集約](.local-work/p0/p1-null391/client186.sh)、[固定の加減算](.local-work/p0/p1-null391/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null391/client197.sh)、[参照プロパティ](.local-work/p0/p1-null391/client201.sh)、[行数の検査](.local-work/p0/p1-null391/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null391/count206.sh)、[参照の診断](.local-work/p0/p1-null391/client214.sh)、[分離水準](.local-work/p0/p1-null391/client218.sh)、[取引回復](.local-work/p0/p1-null391/client222.sh)、[接続の分離](.local-work/p0/p1-null391/client228.sh)、[参照と重複排除](.local-work/p0/p1-null391/client233.sh)、[要求引数の型族](.local-work/p0/p1-null391/client238.sh)、[要求引数の宣言](.local-work/p0/p1-null391/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-null391/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-null391/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-null391/client262.sh)、[符号と選択式](.local-work/p0/p1-null391/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-null391/client275.sh)、[集約引数の宣言](.local-work/p0/p1-null391/client289.sh)、[極値の外側の算術](.local-work/p0/p1-null391/client297.sh)、[別名の数値引数](.local-work/p0/p1-null391/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-null391/client311.sh)、[異名引数の比較](.local-work/p0/p1-null391/client316.sh)、[暗黙比較](.local-work/p0/p1-null391/client325.sh)、[数値リテラル](.local-work/p0/p1-null391/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-null391/client345.sh)、[単位集約](.local-work/p0/p1-null391/client354.sh)、[算術の長さ](.local-work/p0/p1-null391/client365.sh)、[符号付きの単位極値](.local-work/p0/p1-null391/client374.sh)、[整数変換と比較](.local-work/p0/p1-null391/client381.sh)、[暗黙比較と集約引数](.local-work/p0/p1-null391/client391.sh)、[補助監査](.local-work/p0/p1-null391/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `fe4075baaddb1506eeb1549d86e838f116fb5de7e67a93d637f7fcd71a06734e`
- ソースアーカイブ `171505eed24a0c3664bd7a2fe77a0ed35d5b1e7d39f4f1345fe33ad914aff8cb`
- 実行入力 `67dcfab66eaef0b7dd04bdf12d9df924852986e15ea45730cf01424b8eefb0a6`
- 台帳入力 `9861e8920027642026366a23ed95662ce585fdbd23311a24d789feff06be3df9`
- [証拠一覧](.local-work/p0/p1-null391/evidence.sha256) `b1c368c763c4bf4f5ced630eae69bd167f71406b5c4abc7c700dafd787f12014`

<a id="p1-null381"></a>
## P1　要求引数のプロパティの整数変換と比較の文脈型（2026-12-28 JST）

`codex/p1-plan-470e17a` の `3483c8c` から継続した。ローカル main は `470e17a`。
検証候補 `5ecfe945d76918dd0cdfeff8fbe4061943cb831b`（tree `d5d06085019f7e9b2d50482b75fbbb976342c9e1`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null381/5ecfe94/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-null381/5ecfe94/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した MATCH の INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §20.11 SR3(b)、§20.21、§21.2 SR67 と §22.13 SR2

[プランナ](src/query/plan.c)で、要求辞書に束縛したノード・辺参照の開放プロパティを識別する。
明示整数変換では直接のプロパティと NEXT 経由の投影で元の型を変換直前まで保持する。
[reference_integer_casts](test/sql/query_minimum.sql) は 558 件。INT・INT64 の宣言と尺度 0、
符号と単位 MIN・MAX、型付き NULL の所有者、空入力、未選択枝を調べた。
該当の変換に到達すると文字列の形式エラーは 22018、真偽値は 22G03、範囲外は 22003 になる。
GA05・GV12・GF01・GQ20 は任意機能の対照。小数の丸め規則全体には一般化しない。

[reference_peer_context](test/sql/query_minimum.sql) は 672 件。等価・非等価比較の
両側に裸の NULL と括弧付き NULL を置いた。この実装では独立に確定する比較相手の
NULL 許容型を使う。生のプロパティは IV011、商の尺度は 1000、尺度 16383 の引数との
加減算は 16383。§20.9 SR8(c) の単位極値、符号、ABS を経由する場合も検査した。
尺度 4 の引数との積は上限 16387 だけが判明し、その上限を確定尺度に使わない。
[検査関数](test/types.c)で型の成分に加えて尺度の確定状態と上限を比較し、
積では注釈が未設定の NULL が実際に存在することも検査する。これは保留中の実装の検査である。
生成 CASE の最終型や文脈型の一般則は未確定。両 flag は辞書を受け取らず、GA04 の網羅性も未確定。
台帳は 11 規則の根拠を更新し、合格 3 件、部分 8 件を維持した。

[配布モジュールの追加検査](.local-work/p0/p1-null381/5ecfe94/null381.log)は各版で
[修正前](.local-work/p0/p1-null372/check.log)の 1,560 組の差を解消し、MATCH との 1,800 組で値と SQLSTATE が一致した。
分岐 600 件、型付き NULL の参照 200 件、比較 4,288 件（型注釈を確認した 2,944 件と
未確定などの対照 1,344 件）も確認した。確認できない注釈を合格には含めない。

[補助検査の手順](.local-work/p0/p1-null381/README.md)では、過去の試験に合わせた二つの検査が初回に停止した。
[広い尺度の照合](.local-work/p0/p1-null381/verify201.py)は辞書の明示 CAST 288 件で
旧記録の 0A000 を確認し、その組だけ修正後の宣言、値の先頭 12 文字と尺度 16382・16383、
両 flag を照合した。その他の観測は一致した。
[投影の照合](.local-work/p0/p1-null381/verify157.py)は同じトランザクション内の ROLLBACK の前に
今回の 558 件を含むブロックが入ったため、新旧の SQL を区別した。
両検査と後続処理は同一の配布物で通過した。

### 次の調査　暗黙比較と集約内の NULL

[対象外の構文を分けた計測](.local-work/p0/p1-null383/README.md)では各版 1,138 件で
実行時の結果は期待どおりだった。[型の照合](.local-work/p0/p1-null383/check.log)で
696 件が期待した注釈数と異なった。単純 CASE と NULLIF の暗黙比較で 264 件、
同じ宣言の商を返す CASE・COALESCE の明示比較で 144 件、暗黙比較で 288 件。
[試作差分](.local-work/p0/p1-null385/plan.c.diff)は文脈型の共通処理に判定を移し
[両版の試作](.local-work/p0/p1-null385/check.log)で差がなくなった。複数 WHEN が異なる型を
要求するときと未確定の積を含むときの影響を調べる。

[辞書引数を渡せる検査用ビルド](.local-work/p0/p1-null386/README.md)の
各版 1,512 件中 288 件で `-MIN(NULL) = $p` などの集約引数に型注釈が付かない。
XX000 は検査関数の診断で、要求自体は NULL または空を返した。
[追加の差分](.local-work/p0/p1-null387/additional.diff)で型の判明した数値を使うと
[試作の検査](.local-work/p0/p1-null387/check.log)が通った。
[適用順と制限](.local-work/p0/p1-null387/README.md)を参照。すべて候補外の試作であり合格に含めない。

[集約と符号](.local-work/p0/p1-null384/README.md)は今回の配布物で各版 1,080 件。
量化指定なし・ALL・DISTINCT、単位入力・匿名 MATCH・空入力について出力宣言、値と件数を確認した。
入力行の引数自体の型と実体の尺度は引き続き検査する。
[Lean の SQL 対照](.local-work/p0/p1-null381/5ecfe94/lean-range329.log)は各版 5,142 ブロック、5,157 比較と
CAST の診断 18 組、要求の診断 19 組が一致した。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null381/5ecfe94/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null381/5ecfe94/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null381/5ecfe94/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null381/5ecfe94/groups329.log)、[追加の数値試験](.local-work/p0/p1-null381/5ecfe94/scales.log)と[丸めの対照](.local-work/p0/p1-null381/5ecfe94/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null381/5ecfe94/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null381/5ecfe94/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-null381/5ecfe94/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-null381/5ecfe94/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null381/5ecfe94/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-null381/5ecfe94/audits.log)、
[抽出した C コード](.local-work/p0/p1-null381/5ecfe94/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null381/5ecfe94/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-null381/5ecfe94/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null381/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 406.0 MiB を削除した。
[削除記録](.local-work/p0/p1-null381/5ecfe94/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null381/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 200.9 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-null381/storage71.sh)、[配布物](.local-work/p0/p1-null381/supplement69.sh)、
[型比較](.local-work/p0/p1-null381/type119.sh)、[libpq](.local-work/p0/p1-null381/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null381/client133.sh)、[単位 AVG](.local-work/p0/p1-null381/client135.sh)、[広い尺度](.local-work/p0/p1-null381/client139.sh)、[集約の中間値](.local-work/p0/p1-null381/client140.sh)、[極値と BOOL](.local-work/p0/p1-null381/client144.sh)、[論理式と診断](.local-work/p0/p1-null381/client147.sh)、[積と比較位置](.local-work/p0/p1-null381/client151.sh)、[単位極値](.local-work/p0/p1-null381/client154.sh)、[投影と変換](.local-work/p0/p1-null381/client157.sh)、[グループ集約](.local-work/p0/p1-null381/client159.sh)、[極値と比較相手](.local-work/p0/p1-null381/client164.sh)、[長さと単位極値](.local-work/p0/p1-null381/client169.sh)、[独立した算術式](.local-work/p0/p1-null381/client174.sh)、[極値を含む比較](.local-work/p0/p1-null381/client181.sh)、[積と集約](.local-work/p0/p1-null381/client186.sh)、[固定の加減算](.local-work/p0/p1-null381/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null381/client197.sh)、[参照プロパティ](.local-work/p0/p1-null381/client201.sh)、[行数の検査](.local-work/p0/p1-null381/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null381/count206.sh)、[参照の診断](.local-work/p0/p1-null381/client214.sh)、[分離水準](.local-work/p0/p1-null381/client218.sh)、[取引回復](.local-work/p0/p1-null381/client222.sh)、[接続の分離](.local-work/p0/p1-null381/client228.sh)、[参照と重複排除](.local-work/p0/p1-null381/client233.sh)、[要求引数の型族](.local-work/p0/p1-null381/client238.sh)、[要求引数の宣言](.local-work/p0/p1-null381/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-null381/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-null381/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-null381/client262.sh)、[符号と選択式](.local-work/p0/p1-null381/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-null381/client275.sh)、[集約引数の宣言](.local-work/p0/p1-null381/client289.sh)、[極値の外側の算術](.local-work/p0/p1-null381/client297.sh)、[別名の数値引数](.local-work/p0/p1-null381/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-null381/client311.sh)、[異名引数の比較](.local-work/p0/p1-null381/client316.sh)、[暗黙比較](.local-work/p0/p1-null381/client325.sh)、[数値リテラル](.local-work/p0/p1-null381/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-null381/client345.sh)、[単位集約](.local-work/p0/p1-null381/client354.sh)、[算術の長さ](.local-work/p0/p1-null381/client365.sh)、[符号付きの単位極値](.local-work/p0/p1-null381/client374.sh)、[整数変換と比較](.local-work/p0/p1-null381/client381.sh)、[補助監査](.local-work/p0/p1-null381/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `e49eae4607dae0603e5b46062ac54db3235105c5be837dec0396911c1301c8bb`
- ソースアーカイブ `b485021798243094f5db4f1dd7230d4d0fe4e8d72fc34f1c974f345983752f2b`
- 実行入力 `01a3f66594d114aa1bccccefae3f5f1e2e3a29a840a658d009bc927c150049fc`
- 台帳入力 `de980f78126499a5eb83a727f0101eaeed3b022a9fe165c96650acbbf9b3a53a`
- [証拠一覧](.local-work/p0/p1-null381/evidence.sha256) `7ed4f30a245132f6758a89aecc97d942b13a5ffbe2ffb7a57a0b9dca3ed3106f`

<a id="p1-null374"></a>
## P1　単位 MIN・MAX の引数と符号付き結果の宣言（2026-12-28 JST）

`codex/p1-plan-470e17a` の `831031b` から継続した。ローカル main は `470e17a`。
検証候補 `be9891cbad72175607c97331ab9f64304044f2ff`（tree `56553077642761d1549e9d33e44ec8c83e3d9754`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null374/be9891c/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-null374/be9891c/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した MATCH の INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §20.2、§20.9 SR6・8、§20.21 SR2 と §4.16.5.1 D9

[検査関数](test/types.c)で単位 MIN・MAX の参照を合成式で包むと、元の数値 2 成分が
プロパティの 4 成分に変わり、各版 96 件で誤って不一致になった。
実際の集約参照を RETURN 行から、引数を集約入力行から調べるようにし、
符号を付けた列と対照列の集約種別、型、NULL 許容性、確定尺度と未確定の上限を比較した。
製品の実行コードはこの候補では変更していない。

[reference_signed_extrema](test/sql/query_minimum.sql) はノードと辺の要求引数を使う。
各版で正確数・近似数・欠損・型付き NULL と空入力を含む 720 通りを確認した。
CASE の選択枝の値が尺度 16383 でも、他方の積が上限 16387 ならその上限が残る。
うち ABS の 144 通りは GF01 の対照。§20.1 SR7・§20.2 により `-MIN((x))` と、
通常の値式が集約を囲む `-(MIN(x))` を分けた。後者など 48 通りは両 flag で
`PGGQL_VERTICAL_AGGREGATE_SUBEXPRESSION` を確認し、グループ変数なしで `42000` となった。
台帳は 10 規則の根拠だけを変更し、既存の合格 6 件と部分 4 件を維持した。

[配布用モジュール](.local-work/p0/p1-null374/be9891c/null374.log)でも両版で過去の観測 1,080 件を取り直した。
[独立の警告検査](.local-work/p0/p1-null369/check.py)の 864 要求を再実行し、実値 192、空入力 288、
NULL 除去 96、括弧付きの拒否 288 を照合した。単独 48 要求で警告各 1 件、2 列 48 要求で各 2 件。
計 144 件の警告と 96 件の完了通知を分けた。警告を抑制する通常の SQL 回帰だけで
§23.1 の 01G11 を判定しない。

### 次の調査　要求辞書の参照を使う比較と整数 CAST

[今回の追加観測](.local-work/p0/p1-null372/check.log)で、裸の NULL と
`$n.x/2`、`-MIN($n.x/2)` などを比較した。結果が NULL になる一方、検査関数は比較相手の宣言型を NULL の注釈として確認できなかった。
§21.2 SR67・§22.13 SR2 と照合し、確定した商と加算、上限しか分からない積を区別する。
`gql.flag` は要求辞書を受け取らない。無診断だけで GA04 の適合を判定しない。
生成 CASE の最終型や裸の NULL の一般的な文脈型は未確定である。

[ホスト引数](.local-work/p0/p1-null372/host.sql)と [MATCH](.local-work/p0/p1-null372/match.sql)で、
各版 1,800 組のうち 1,560 組に差があった。直接の整数変換などで `0A000` が 1,440 件、
生のプロパティを NEXT に渡した後で文字列・BOOL の変換に `42804` が 120 件。
これは [従来の MATCH の対照](.local-work/p0/p1-null374/be9891c/integer-casts.log)とは異なる経路である。
[プランナ](src/query/plan.c)の `request_integer_literal_cast` は、この参照やその投影元を
開放プロパティとして扱っていない。整数変換を出力する箇所と、JSONB へ変換する前に
CAST の入力へ降りる箇所の両方がこの判定を使う。
GA05・GV12・GQ20・GF01 は任意機能の対照として扱う。

[候補外の試作差分](.local-work/p0/p1-null377/plan.c.diff)は辞書から取得した参照の明示 CAST と
明示比較の一部を扱う。[両版の試作結果](.local-work/p0/p1-null377/check.log)では 1,800 組で
値と SQLSTATE が一致し、尺度 0 と両 flag を確認した。
[分岐 600 件と辺の比較](.local-work/p0/p1-null377/extra.log)で、分岐は SQL 側の型を合わせた guard を用いた。
空入力と未選択枝での例外抑止、選択枝での値と診断を MATCH と照合した。
[適用条件](.local-work/p0/p1-null377/README.md)と[観測手順](.local-work/p0/p1-null372/README.md)を参照。
試作は 4 構成の合格に算入しない。実装の適用範囲を審査し、追跡対象の回帰に組み込む。

### 検証の補足

Bookworm PG18 の初回 ICU ビルド中に依存ファイルの時刻が 0.0051 秒先との警告が出た。
[再ビルド](.local-work/p0/p1-null378/check.log)で警告が出ないことと試験の一致を確認した。
[比較](.local-work/p0/p1-null378/compare.log)では ICU 207 ファイルは同一で、リンクしたモジュールの
差はデバッグ用の一時ディレクトリ名と GNU ビルド ID だけだった。
[Lean の SQL 対照](.local-work/p0/p1-null374/be9891c/lean-range329.log)は各版 5,142 ブロック、5,157 比較と
CAST の診断 18 組、要求の診断 19 組が一致した。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null374/be9891c/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null374/be9891c/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null374/be9891c/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null374/be9891c/groups329.log)、[追加の数値試験](.local-work/p0/p1-null374/be9891c/scales.log)と[丸めの対照](.local-work/p0/p1-null374/be9891c/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null374/be9891c/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null374/be9891c/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-null374/be9891c/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-null374/be9891c/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null374/be9891c/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-null374/be9891c/audits.log)、
[抽出した C コード](.local-work/p0/p1-null374/be9891c/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null374/be9891c/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-null374/be9891c/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null374/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 406.0 MiB を削除した。
[削除記録](.local-work/p0/p1-null374/be9891c/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null374/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 328.5 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-null374/storage71.sh)、[配布物](.local-work/p0/p1-null374/supplement69.sh)、
[型比較](.local-work/p0/p1-null374/type119.sh)、[libpq](.local-work/p0/p1-null374/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null374/client133.sh)、[単位 AVG](.local-work/p0/p1-null374/client135.sh)、[広い尺度](.local-work/p0/p1-null374/client139.sh)、[集約の中間値](.local-work/p0/p1-null374/client140.sh)、[極値と BOOL](.local-work/p0/p1-null374/client144.sh)、[論理式と診断](.local-work/p0/p1-null374/client147.sh)、[積と比較位置](.local-work/p0/p1-null374/client151.sh)、[単位極値](.local-work/p0/p1-null374/client154.sh)、[投影と変換](.local-work/p0/p1-null374/client157.sh)、[グループ集約](.local-work/p0/p1-null374/client159.sh)、[極値と比較相手](.local-work/p0/p1-null374/client164.sh)、[長さと単位極値](.local-work/p0/p1-null374/client169.sh)、[独立した算術式](.local-work/p0/p1-null374/client174.sh)、[極値を含む比較](.local-work/p0/p1-null374/client181.sh)、[積と集約](.local-work/p0/p1-null374/client186.sh)、[固定の加減算](.local-work/p0/p1-null374/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null374/client197.sh)、[参照プロパティ](.local-work/p0/p1-null374/client201.sh)、[行数の検査](.local-work/p0/p1-null374/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null374/count206.sh)、[参照の診断](.local-work/p0/p1-null374/client214.sh)、[分離水準](.local-work/p0/p1-null374/client218.sh)、[取引回復](.local-work/p0/p1-null374/client222.sh)、[接続の分離](.local-work/p0/p1-null374/client228.sh)、[参照と重複排除](.local-work/p0/p1-null374/client233.sh)、[要求引数の型族](.local-work/p0/p1-null374/client238.sh)、[要求引数の宣言](.local-work/p0/p1-null374/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-null374/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-null374/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-null374/client262.sh)、[符号と選択式](.local-work/p0/p1-null374/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-null374/client275.sh)、[集約引数の宣言](.local-work/p0/p1-null374/client289.sh)、[極値の外側の算術](.local-work/p0/p1-null374/client297.sh)、[別名の数値引数](.local-work/p0/p1-null374/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-null374/client311.sh)、[異名引数の比較](.local-work/p0/p1-null374/client316.sh)、[暗黙比較](.local-work/p0/p1-null374/client325.sh)、[数値リテラル](.local-work/p0/p1-null374/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-null374/client345.sh)、[単位集約](.local-work/p0/p1-null374/client354.sh)、[算術の長さ](.local-work/p0/p1-null374/client365.sh)、[符号付きの単位極値](.local-work/p0/p1-null374/client374.sh)、[補助監査](.local-work/p0/p1-null374/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `896afe64a3b615e44f5bd925b7d4ba9141e25ec3ec858ca50a135c54b4225048`
- ソースアーカイブ `bcd36b89cd6becdc8493cfddf12c0a5a376396590b2b74bdeb8022069b97e386`
- 実行入力 `30362cd842a6e3428dfe05f8fc18b38f0bf4ae3fbfa478f3987b8c5faf2ec110`
- 台帳入力 `985fc318314f03674ad57c54423341f5e790cc92c2de76942a6eb5c2c9a4b666`
- [証拠一覧](.local-work/p0/p1-null374/evidence.sha256) `aee6e76af823ba084200ab487b5c597aecc233c9786824b6f544c5af6629ed8d`

<a id="p1-null365"></a>
## P1　共有する EXISTS の NULL を含む算術と符号付きの尺度上限（2026-12-28 JST）

`codex/p1-plan-470e17a` の `16fa887` から継続した。ローカル main は `470e17a`。
検証候補 `61a73fb431110647732e1582c95caad030d8bf8e`（tree `1d768fb06a769d58fdd13dc76e2a8ef0560b096a`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null365/61a73fb/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-null365/61a73fb/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §21.2 SR67、§20.21 SR2～3、§20.9 SR8、§20.24 SR1 と §14.11 SR11

[プランナ](src/query/plan.c)で EXISTS の計画を共有するとき、閉じた算術式の各入力を確認する。
符号付きも含む裸の NULL があれば式全体に数値宣言があることを要求する。
NULLIF の比較相手と CASE のセレクターから算術結果の型を決めない。
例えば `NULLIF(NULL,1e0)+1` では比較の FLOAT64 と、結果の DECIMAL(131072,0) を区別する。
裸の NULL 自体に数値宣言や尺度 0 が付くとは断定しない。

[回帰](test/sql/query_minimum.sql)の shared_exists_null_lengths で LEFT・RIGHT の長さを直接指定し、
MIN・MAX・SUM・AVG・COUNT を経由する場合とも照合した。単位行、匿名の 2 行、任意一致、空入力で
計 480 通りの 180 出現を独立した対照と比較した。無型のままの 144 通りは両方で `42000` を確認した。
[変更前との比較](.local-work/p0/p1-null362/check.log)は各版 384 件中 240 件で不足した宣言を復元し、
両 flag、実行結果と要求ごとの警告数は不変だった。別の 184 件では初期の試作から 16 件をさらに復元した。
このうち CASE の構文エラー 16 件は合格に算入しない。[比較条件](.local-work/p0/p1-null362/README.md)。

[型検査](test/types.c)と reference_signed_scale_limits は開放ノード・辺の引数で、
正確数、近似数、欠損値、型付き NULL、空入力を含む 432 通り、符号 648 個を検査した。
未確定の上限 16383 と 16387、確定尺度 16383 と 1000 について、一次式から各符号、公開列までを照合した。
[配布物での再現](.local-work/p0/p1-null365/61a73fb/null365.log)も確認した。7 規則は根拠のみを更新し、部分を維持した。

[ゼロ除算と NULL](.local-work/p0/p1-null363/README.md)は各版 1,200 件。加算の左再帰と乗除算の項の違いを確認した。
`1/0+NULL` は NULL、`NULL+1/0` は `22012`。§5.3.2.4 UA004 で不要部分の例外は実装依存である。

### 次の調査　符号直下の単位 MIN・MAX

[配布物での調査](.local-work/p0/p1-null366/check.log)は各版 840 件。
`-MIN($n.x*$p)` などを含む [216 件](.local-work/p0/p1-null366/agg.sql)はすべて要求が成功したが、
96 件で検査関数が参照を合成した複合式で包み、数値 2 成分を生のプロパティ 4 成分として再判定した。
[別ビルドの診断](.local-work/p0/p1-null367/check.log)では参照先と引数を直接調べると両方とも 2 成分で、
上限 16387 も一致した。製品側の出力宣言の破損は観測していない。
[検査関数の調査記録](.local-work/p0/p1-null367/README.md)は合格に算入しない。
[集約入力行を使う試作](.local-work/p0/p1-null368/types.c.diff)は各版 840 件で
上の 96 件だけを解消した。[追加 240 件](.local-work/p0/p1-null368/terms.sql)では
引数・単位 MIN/MAX・符号・公開列の尺度上限が一致し、うち 48 件の ABS は GF01 の対照。
[試作での結果](.local-work/p0/p1-null368/check.log)も今回の合格に含めない。
次は期待値を明示した回帰に組み込み、実値・型・警告を同じ候補で再検証する。
§20.1 SR7・§20.2 により `-(MIN(...))` は別の通常の値式を導入する。
グループ変数がない場合の拒否と、引数を囲む `-MIN((...))` の受理を分ける。

[Lean の SQL 対照](.local-work/p0/p1-null365/61a73fb/lean-range329.log)は各版 5,142 ブロック、5,157 比較と
CAST の診断 18 組、要求の診断 19 組が一致した。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null365/61a73fb/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null365/61a73fb/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null365/61a73fb/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null365/61a73fb/groups329.log)、[追加の数値試験](.local-work/p0/p1-null365/61a73fb/scales.log)と[丸めの対照](.local-work/p0/p1-null365/61a73fb/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null365/61a73fb/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null365/61a73fb/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-null365/61a73fb/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-null365/61a73fb/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null365/61a73fb/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-null365/61a73fb/audits.log)、
[抽出した C コード](.local-work/p0/p1-null365/61a73fb/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null365/61a73fb/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-null365/61a73fb/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null365/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 405.8 MiB を削除した。
[削除記録](.local-work/p0/p1-null365/61a73fb/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null365/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 249.0 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-null365/storage71.sh)、[配布物](.local-work/p0/p1-null365/supplement69.sh)、
[型比較](.local-work/p0/p1-null365/type119.sh)、[libpq](.local-work/p0/p1-null365/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null365/client133.sh)、[単位 AVG](.local-work/p0/p1-null365/client135.sh)、[広い尺度](.local-work/p0/p1-null365/client139.sh)、[集約の中間値](.local-work/p0/p1-null365/client140.sh)、[極値と BOOL](.local-work/p0/p1-null365/client144.sh)、[論理式と診断](.local-work/p0/p1-null365/client147.sh)、[積と比較位置](.local-work/p0/p1-null365/client151.sh)、[単位極値](.local-work/p0/p1-null365/client154.sh)、[投影と変換](.local-work/p0/p1-null365/client157.sh)、[グループ集約](.local-work/p0/p1-null365/client159.sh)、[極値と比較相手](.local-work/p0/p1-null365/client164.sh)、[長さと単位極値](.local-work/p0/p1-null365/client169.sh)、[独立した算術式](.local-work/p0/p1-null365/client174.sh)、[極値を含む比較](.local-work/p0/p1-null365/client181.sh)、[積と集約](.local-work/p0/p1-null365/client186.sh)、[固定の加減算](.local-work/p0/p1-null365/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null365/client197.sh)、[参照プロパティ](.local-work/p0/p1-null365/client201.sh)、[行数の検査](.local-work/p0/p1-null365/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null365/count206.sh)、[参照の診断](.local-work/p0/p1-null365/client214.sh)、[分離水準](.local-work/p0/p1-null365/client218.sh)、[取引回復](.local-work/p0/p1-null365/client222.sh)、[接続の分離](.local-work/p0/p1-null365/client228.sh)、[参照と重複排除](.local-work/p0/p1-null365/client233.sh)、[要求引数の型族](.local-work/p0/p1-null365/client238.sh)、[要求引数の宣言](.local-work/p0/p1-null365/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-null365/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-null365/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-null365/client262.sh)、[符号と選択式](.local-work/p0/p1-null365/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-null365/client275.sh)、[集約引数の宣言](.local-work/p0/p1-null365/client289.sh)、[極値の外側の算術](.local-work/p0/p1-null365/client297.sh)、[別名の数値引数](.local-work/p0/p1-null365/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-null365/client311.sh)、[異名引数の比較](.local-work/p0/p1-null365/client316.sh)、[暗黙比較](.local-work/p0/p1-null365/client325.sh)、[数値リテラル](.local-work/p0/p1-null365/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-null365/client345.sh)、[単位集約](.local-work/p0/p1-null365/client354.sh)、[算術の長さ](.local-work/p0/p1-null365/client365.sh)、[補助監査](.local-work/p0/p1-null365/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `5a9e71af1a6ae55fdf8cc6acd6931f4cf24ce7225f1ccb05e9887882cf670729`
- ソースアーカイブ `0d4bd0e63c1fe7d2d9afbb40838d478c8291532cb923c94b82752ed43bb96d7f`
- 実行入力 `c2466dbb62c22fc1cd844b21dcc5857c10df694edd17adf16f79f86b691936f3`
- 台帳入力 `3f40b833a77adc1efc6c1e872221d1b1fcd2902128186c71482bc96ba2267d8f`
- [証拠一覧](.local-work/p0/p1-null365/evidence.sha256) `21acb9fc7f3405fbe741da7a0cd1c42d4add7fb69af999742a6bd8a5477ea6c2`

<a id="p1-unit354"></a>
## P1　共有する EXISTS の単位集約と文字列の宣言（2026-12-28 JST）

`codex/p1-plan-470e17a` の `c0ec042` から継続した。ローカル main は `470e17a`。
検証候補 `e05af97dd07281eb2ba1ad797cf26337f427e67a`（tree `b521536213bc8b31712a25ba9a11a7c14705bd9d`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-unit354/e05af97/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-unit354/e05af97/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §4.8.2 D4～5、§14.11 SR11・GR3、§19.4 GR1、§20.9 SR6・8、§20.24 SR1

[計画処理](src/query/plan.c)で、単独の RETURN が複合式の中に含む垂直集約にも、
単独の集約と同じ入力の確認を行う。共有される EXISTS の各出現に、親の可視レコードと単位表、
その出現の列名と宣言型を保持する。相関は検証済みの単一要素に限定し、横集約や入れ子の集約を除いた。
実装上の構造体の個数自体は規格要件ではない。

[回帰](test/sql/query_minimum.sql)では、親の件数と独立な `LEFT('ab',COUNT(*))` などを調べた。
さらに `MIN(1/1)` と `MIN(1/0)` を別の枝に置くと、共有演算を使う先頭の宣言だけが NULL 許容になっていた。
IW022 に従い、成功時の NULL の可能性は各出現に書かれた被演算子から求める。
未選択の枝と空入力では除算せず、到達時に `22012` を返す。
[型検査](test/types.c)で共有 180 出現と独立計画 2 出現を照合した。
[配布モジュールの再検査](.local-work/p0/p1-unit354/e05af97/unit354.log)は各版で閉じた引数の 200 組、
相関する単一ノード・辺の 48 組、繰り返し経路の小さい対照 2 組を確認した。
開放プロパティを使う MIN・MAX の GA04 の位置と、名前付き MATCH の位置を区別した。

[前後の観察](.local-work/p0/p1-unit352/check.log)には、明示 CAST の GA05 と繰り返し経路の大きな式が
上限の `54000` に達した例も含む。これらは必須の合格に数えない。[比較条件](.local-work/p0/p1-unit352/README.md)。
台帳 8 件の根拠を更新した。§4.8.2 D5 と §19.4 GR1 は既存の合格、他の 6 件は部分を維持した。

### 次の調査　§21.2 SR67 と §20.21 SR2～3 の文脈型

[今回の両版での観察](.local-work/p0/p1-unit355/null.sql)で、`LEFT('ab',1+NULL)` など 40 件と、
`MIN(1+NULL)` などを長さに使う 200 件で、共有された式の宣言か入力の検査が失敗した。
返却値は一致している。数値の相手がある裸の NULL・括弧付き NULL・符号付き NULL と、
型が決まらず ID085 の対象になる式を区別する。
[候補外の試作](.local-work/p0/p1-unit356/plan.diff)ではこの 240 件で独立計画と出力宣言が一致した。
[確認結果](.local-work/p0/p1-unit356/check.log)では対照の 96 件と拒否の 48 件、
両 flag、実行結果、要求ごとの警告数を維持した。[試作手順](.local-work/p0/p1-unit356/README.md)。
各 NULL の文脈型と尺度、未選択枝や空入力の診断、実装の適用範囲の審査と同一候補の 4 構成検証が残る。
試作は今回の合格に算入しない。

[符号と集約の対照](.local-work/p0/p1-unit355/README.md)では各版 120 組、600 式で出力宣言が一致した。
§4.16.5.1 D9 と §20.21 SR2 の残件には、動的な正確数成分を表す `deferred_exact_scale` と
`deferred_scale_limit` の一次式・各符号・公開列での照合がある。尺度の上限 16383 と確定尺度 16383 を区別する。
`gql_type_precedence` の一致だけでは両者を区別できない。

[動的尺度の診断版](.local-work/p0/p1-unit358/check.log)は各版 288 件で、ノード・辺のプロパティを使う
算術の一次式、432 個の符号、符号なしの列と公開列を比較した。未確定の上限 16383・16387 と
確定した尺度 16383・1000 を区別した。[条件と残件](.local-work/p0/p1-unit358/README.md)。
製品コードと別の検査用変更を使ったため今回の合格には含めない。

### 検証の補足

Unicode 同期の PG19 で `plan.o` の更新時刻が 0.11 秒先との警告が出た。
[同じソースのクリーンビルド](.local-work/p0/p1-unit357/check.log)で警告なしに
対象・全回帰、分離、TAP、Unicode 試験を再確認した。
補助検査 95・186・270 は型検査の追加で 46 行移動した同じ検査式を確認し、参照行を修正後に両版で再照合した。
[Lean の SQL 対照](.local-work/p0/p1-unit354/e05af97/lean-range329.log)は各版 5,142 ブロック、5,157 比較と
CAST の診断 18 組、要求の診断 19 組が一致した。

### 同一候補の検証

[照合記録](.local-work/p0/p1-unit354/e05af97/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-unit354/e05af97/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-unit354/e05af97/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-unit354/e05af97/groups329.log)、[追加の数値試験](.local-work/p0/p1-unit354/e05af97/scales.log)と[丸めの対照](.local-work/p0/p1-unit354/e05af97/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-unit354/e05af97/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-unit354/e05af97/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-unit354/e05af97/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-unit354/e05af97/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-unit354/e05af97/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-unit354/e05af97/audits.log)、
[抽出した C コード](.local-work/p0/p1-unit354/e05af97/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-unit354/e05af97/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-unit354/e05af97/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-unit354/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 405.6 MiB を削除した。
[削除記録](.local-work/p0/p1-unit354/e05af97/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-unit354/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 248.0 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-unit354/storage71.sh)、[配布物](.local-work/p0/p1-unit354/supplement69.sh)、
[型比較](.local-work/p0/p1-unit354/type119.sh)、[libpq](.local-work/p0/p1-unit354/client127.sh)、
[集約の通知検査](.local-work/p0/p1-unit354/client133.sh)、[単位 AVG](.local-work/p0/p1-unit354/client135.sh)、[広い尺度](.local-work/p0/p1-unit354/client139.sh)、[集約の中間値](.local-work/p0/p1-unit354/client140.sh)、[極値と BOOL](.local-work/p0/p1-unit354/client144.sh)、[論理式と診断](.local-work/p0/p1-unit354/client147.sh)、[積と比較位置](.local-work/p0/p1-unit354/client151.sh)、[単位極値](.local-work/p0/p1-unit354/client154.sh)、[投影と変換](.local-work/p0/p1-unit354/client157.sh)、[グループ集約](.local-work/p0/p1-unit354/client159.sh)、[極値と比較相手](.local-work/p0/p1-unit354/client164.sh)、[長さと単位極値](.local-work/p0/p1-unit354/client169.sh)、[独立した算術式](.local-work/p0/p1-unit354/client174.sh)、[極値を含む比較](.local-work/p0/p1-unit354/client181.sh)、[積と集約](.local-work/p0/p1-unit354/client186.sh)、[固定の加減算](.local-work/p0/p1-unit354/client192.sh)、[格納尺度の上限](.local-work/p0/p1-unit354/client197.sh)、[参照プロパティ](.local-work/p0/p1-unit354/client201.sh)、[行数の検査](.local-work/p0/p1-unit354/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-unit354/count206.sh)、[参照の診断](.local-work/p0/p1-unit354/client214.sh)、[分離水準](.local-work/p0/p1-unit354/client218.sh)、[取引回復](.local-work/p0/p1-unit354/client222.sh)、[接続の分離](.local-work/p0/p1-unit354/client228.sh)、[参照と重複排除](.local-work/p0/p1-unit354/client233.sh)、[要求引数の型族](.local-work/p0/p1-unit354/client238.sh)、[要求引数の宣言](.local-work/p0/p1-unit354/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-unit354/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-unit354/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-unit354/client262.sh)、[符号と選択式](.local-work/p0/p1-unit354/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-unit354/client275.sh)、[集約引数の宣言](.local-work/p0/p1-unit354/client289.sh)、[極値の外側の算術](.local-work/p0/p1-unit354/client297.sh)、[別名の数値引数](.local-work/p0/p1-unit354/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-unit354/client311.sh)、[異名引数の比較](.local-work/p0/p1-unit354/client316.sh)、[暗黙比較](.local-work/p0/p1-unit354/client325.sh)、[数値リテラル](.local-work/p0/p1-unit354/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-unit354/client345.sh)、[単位集約](.local-work/p0/p1-unit354/client354.sh)、[補助監査](.local-work/p0/p1-unit354/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `084cfcf7cbd989b986bf9e3c55682818bef3f8ecdf676cb0673307757d1b295b`
- ソースアーカイブ `e068f182a100647c75b8f76781def8388f62981a4b5e44f5b6e760141cd040ee`
- 実行入力 `b5bb96a44bd331331e8aec34566dd5e03f4e9103e4123f3fda14c7e538639cda`
- 台帳入力 `f3d94061d68fec05811bb2478afa209888e8c7b399daeba1f26efa64bb77a104`
- [証拠一覧](.local-work/p0/p1-unit354/evidence.sha256) `1a0ce7c73eebedf2955c7650bda9634acd5b53758abf1676fb6198e58d9388d5`

<a id="p1-slice345"></a>
## P1　LEFT・RIGHT・TRIM で型指定のない SQL NULL 引数に与える宣言型（2026-12-28 JST）

`codex/p1-plan-470e17a` の `54c0463` から継続した。ローカル main は `470e17a`。
検証候補 `d3f4c2a443633ba0076a1a1bc1ebfcbee6baaead`（tree `7cad00d0dadf82d8fa3858fffca8728f77a30a4e`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-slice345/d3f4c2a/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[数値リテラルの診断](HANDOFF.md#p1-order335)も再検査した。

[整数の対照](.local-work/p0/p1-slice345/d3f4c2a/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §20.4 SR3、§20.21 SR3、§20.24 SR1、§22.1 SR5 と IW006

[引数の型の収集](src/query/parse.c)では、明示型と保存型のない SQL NULL の辞書項目を
文字列 LEFT・RIGHT の入力、文字列 TRIM の入力と除去文字に直接使うとき、NULL 許容 STRING に決める。
同じ名前を独立に投影しない場合も、SQL の受取型は明示 STRING NULL と同じ `gql.property_scalar` になる。
両方とも未指定の TRIM は文字列を選ぶ。CAST の内部、バイト列と判明した式、型が分からない参照にこの決定を広げない。

長さに直接使う引数は数値型を要求する。既知の比較・算術の宣言型を尊重し、
他に数値型を決める根拠がない場合に [IW006](docs/phase_2_features_ja.md) で NULL 許容 INT32 を選択した。
具体的な型はホストの選択である。
`LEFT($p,$p)` は空入力・未選択枝でも `42000`。
裸の NULL リテラルには §21.2 SR67 と ID085、型付き NULL にはその宣言型が適用される。

[回帰](test/sql/query_minimum.sql)では、文字列の投影 140、誤った受取型の拒否 100、
明示した不適合型の拒否 100、単独・未選択枝・CAST・BYTES などの対照 37 と数値長を照合した。
[旧実装](.local-work/p0/p1-slice341/18/combined.log)は STRING の宣言検査に両版で失敗した。
[事前検査](.local-work/p0/p1-slice342/check.log)は各版 1,040 件と 1,860 件に受取型を変えた 3 組各 1,040 件を加え、延べ 6,020 件。
変更は型指定のない引数に限定され、[候補の配布モジュール](.local-work/p0/p1-slice345/d3f4c2a/slice345.log)で全件再現した。
[台帳の差分](.local-work/p0/p1-slice345/d3f4c2a/bookworm/delta.json)は上記 4 規則の理由・根拠・試験参照のみ。
一般の派生式や共有後の各出現の型、NULL 許容性が残り、4 件とも部分判定とした。
[Lean 4.28.0 と SQL](.local-work/p0/p1-slice345/d3f4c2a/lean-range329.log) も
各版 5,142 ブロック・5,157 比較、CAST 18 件・要求 19 件の診断列が一致した。

### 次の調査　§4.8.2 D4、§14.11 SR11・GR3、§19.4、§20.9 と §20.24 SR1

[両版の観察](.local-work/p0/p1-slice346/check.log)では、同じ CASE 内で共有される EXISTS の
`RETURN LEFT('ab',COUNT(*)) AS a` など 54 件で、180 出現中 1 件だけに計画時の型情報があった。
残りの出現には入力レコードもなく、対照の 18 件では全 180 出現で独立計画と照合できた。値は一致した。
構造体の個数は規格要件ではない。未選択の枝を実行せず、出現別に入力・別名・宣言型を保つかを確かめる。
明示 CAST は GA05 の対照であり、NEXT 前後の差だけで NULL 許容性の誤りとしない。

[候補外の差分](.local-work/p0/p1-slice348/plan.diff)は閉じた単位集約を含む複合式の宣言を解決する。
[別ビルドの観察](.local-work/p0/p1-slice348/check.log)では、両版で 54 件と、重複を含む拡張試験の 184 件について
同じ式の独立計画と単純な対照の両方で出力の別名と宣言型が一致した。返却値、要求単位の警告数、16 件の拒否を維持した。
次回は各子の入力レコードと親の可視範囲も直接照合し、未到達枝の非評価と相関・横集約の対照を追加する。
[試作手順](.local-work/p0/p1-slice348/README.md)。この試作の結果は合格に算入していない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-slice345/d3f4c2a/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-slice345/d3f4c2a/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-slice345/d3f4c2a/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-slice345/d3f4c2a/groups329.log)、[追加の数値試験](.local-work/p0/p1-slice345/d3f4c2a/scales.log)と[丸めの対照](.local-work/p0/p1-slice345/d3f4c2a/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-slice345/d3f4c2a/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-slice345/d3f4c2a/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-slice345/d3f4c2a/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-slice345/d3f4c2a/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-slice345/d3f4c2a/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-slice345/d3f4c2a/audits.log)、
[抽出した C コード](.local-work/p0/p1-slice345/d3f4c2a/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-slice345/d3f4c2a/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-slice345/d3f4c2a/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-slice345/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 405.4 MiB を削除した。
[削除記録](.local-work/p0/p1-slice345/d3f4c2a/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-slice345/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 135.9 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-slice345/storage71.sh)、[配布物](.local-work/p0/p1-slice345/supplement69.sh)、
[型比較](.local-work/p0/p1-slice345/type119.sh)、[libpq](.local-work/p0/p1-slice345/client127.sh)、
[集約の通知検査](.local-work/p0/p1-slice345/client133.sh)、[単位 AVG](.local-work/p0/p1-slice345/client135.sh)、[広い尺度](.local-work/p0/p1-slice345/client139.sh)、[集約の中間値](.local-work/p0/p1-slice345/client140.sh)、[極値と BOOL](.local-work/p0/p1-slice345/client144.sh)、[論理式と診断](.local-work/p0/p1-slice345/client147.sh)、[積と比較位置](.local-work/p0/p1-slice345/client151.sh)、[単位極値](.local-work/p0/p1-slice345/client154.sh)、[投影と変換](.local-work/p0/p1-slice345/client157.sh)、[グループ集約](.local-work/p0/p1-slice345/client159.sh)、[極値と比較相手](.local-work/p0/p1-slice345/client164.sh)、[長さと単位極値](.local-work/p0/p1-slice345/client169.sh)、[独立した算術式](.local-work/p0/p1-slice345/client174.sh)、[極値を含む比較](.local-work/p0/p1-slice345/client181.sh)、[積と集約](.local-work/p0/p1-slice345/client186.sh)、[固定の加減算](.local-work/p0/p1-slice345/client192.sh)、[格納尺度の上限](.local-work/p0/p1-slice345/client197.sh)、[参照プロパティ](.local-work/p0/p1-slice345/client201.sh)、[行数の検査](.local-work/p0/p1-slice345/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-slice345/count206.sh)、[参照の診断](.local-work/p0/p1-slice345/client214.sh)、[分離水準](.local-work/p0/p1-slice345/client218.sh)、[取引回復](.local-work/p0/p1-slice345/client222.sh)、[接続の分離](.local-work/p0/p1-slice345/client228.sh)、[参照と重複排除](.local-work/p0/p1-slice345/client233.sh)、[要求引数の型族](.local-work/p0/p1-slice345/client238.sh)、[要求引数の宣言](.local-work/p0/p1-slice345/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-slice345/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-slice345/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-slice345/client262.sh)、[符号と選択式](.local-work/p0/p1-slice345/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-slice345/client275.sh)、[集約引数の宣言](.local-work/p0/p1-slice345/client289.sh)、[極値の外側の算術](.local-work/p0/p1-slice345/client297.sh)、[別名の数値引数](.local-work/p0/p1-slice345/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-slice345/client311.sh)、[異名引数の比較](.local-work/p0/p1-slice345/client316.sh)、[暗黙比較](.local-work/p0/p1-slice345/client325.sh)、[数値リテラル](.local-work/p0/p1-slice345/client329.sh)、[文字列引数と長さ](.local-work/p0/p1-slice345/client345.sh)、[補助監査](.local-work/p0/p1-slice345/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `c83a60c41cc8df11378aac7aeda6c7b045964841d5f6eca305ac50d920a55f1c`
- ソースアーカイブ `2ce76fa61b332d069cac4ccff5111418e55a623c7ebef6024eb167e28fb5ddf8`
- 実行入力 `790a7849c136aa0c19348ce22ad34c3a1c11dd2d00f9823e26f0bda91a14a1bf`
- 台帳入力 `7c640d5df85cd604bb1a2e5373beb3032b525c79a30e44c3abf2023a9431be1d`
- [証拠一覧](.local-work/p0/p1-slice345/evidence.sha256) `75ed90bc604f6b992c657f014817b53b4235e6447faedb0986225f628b8953d3`

<a id="p1-order335"></a>
## P1　数値リテラルの診断と正確数の中間尺度（2026-12-28 JST）

`codex/p1-plan-470e17a` の `23f3925` から継続した。ローカル main は `470e17a`。
検証候補 `e45b7d921ac17e6701eb1c1a726e15732667117b`（tree `379bfb5e0737c5252bd51243e35e57611cd51c67`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-order335/e45b7d9/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[NULLIF の暗黙比較](HANDOFF.md#p1-null325)も再検査した。

[整数の対照](.local-work/p0/p1-order335/e45b7d9/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §4.7.3 L1.4(e)、§5.3.2.3 IE005、§21.2 SR18・20 と §23.1

[字句解析](src/query/parse.c)では要求の数値リテラルが表現範囲を超えた場合、
専用の例外指定がない構文規則の違反として `42000` と診断詳細を返す。IE005 に基づくこの実装の選択である。
空入力、未選択枝、先行する除算があっても要求の形成段階で検出する。複数の違反の一般的な優先順は規定していない。
§4.7.3 L1.7(a) UW001 と §4.9.3 を区別し、文字列からの CAST と算術の範囲外は到達時に `22003`、
直接 SQL と両フラガーのリテラルは要求用の詳細を付けず `22003` を維持した。

[旧実装との比較](.local-work/p0/p1-order328/check.log)は各版で新規 101 件と既存の numeric_literals を検査。
[候補の配布物](.local-work/p0/p1-order335/e45b7d9/order329.log)で同じ検査と、重複を含む 264、280、340 件の観察を再現した。
旧実装からの変化は各 60、25、25 件の要求のリテラル診断に限る。
[SQL 回帰](test/sql/query_semantics.sql)と[クライアント](test/client.c)でコードと詳細を検査した。
[台帳の変更](.local-work/p0/p1-order335/e45b7d9/bookworm/delta.json)は根拠・理由・試験参照のみ。
§21.2 SR18・20 は合格、§4.7.3 L1.4 と §23.1 の 42000・22003 は部分を維持した。
§6 SR7 の矛盾も未解決である。

### 不合格候補からの修正と Lean の再照合

[初回 b0073b0](.local-work/p0/p1-order329/b0073b0/failure.log) は全構成と共有 ICU の対照で
[query_static_review](test/sql/query_static_review.sql) が `1.0e131072M` に旧診断を期待して失敗した。
[追加の Lean 比較](.local-work/p0/p1-wide331/check.log)でも両版で 14 件ずつ不一致。初回を合格に含めず、
期待値を修正して全構成を再ビルドした。旧候補の残りの照合は打ち切り、失敗ログを圧縮して保存した。

[Lean](formal/PggqlFormal.lean) と[独立照合](formal/check_sql.py)では、
§20.21 SR1 と GR5 の中間値と SQL への出力を分けた。尺度 8,192 同士の積が尺度 16,384 で収まる場合、
後続の NULL との乗算は NULL、ゼロ除算は `22012`。SQL 出力で尺度 16,383 を超えて非ゼロ桁を失う場合は `22003`。
中間の記述子とバッファには十分な資源を仮定した。リテラルの丸め前の範囲も検査したが、正確数の格納上限全体は証明していない。
LEFT・RIGHT の長さが裸の NULL の場合は一意の数値型を得られず ID085 の BOOL で `42000`、
`CAST(NULL AS INT)` では NULL となる例を各 12 件照合した。
[Lean 4.28.0 と SQL](.local-work/p0/p1-order335/e45b7d9/lean-range329.log) は
各版 5,142 ブロック・5,157 比較、CAST 18 件・要求 19 件の診断列が一致した。

### 次の調査　§20.4 SR3、§20.24、§22.1 SR5 と IW006

[配布物の観察](.local-work/p0/p1-slice339/check.log)では、型情報のない SQL NULL 引数を直接投影と
LEFT・RIGHT・TRIM の文字列入力で共有すると、投影が BOOL のままになる。
[試作差分](.local-work/p0/p1-slice340/parse.diff)と[回帰案](.local-work/p0/p1-slice340/block.sql)は候補外。
[別ビルド](.local-work/p0/p1-slice340/check.log)では各版で STRING の 140 件と誤った受取型・明示型の拒否各 100 件が通った。
長さの数値型、BYTES、未解決の相手、NULL 許容性を検討し、型未指定の引数と裸の NULL を区別する。

### 同一候補の検証

[照合記録](.local-work/p0/p1-order335/e45b7d9/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-order335/e45b7d9/icu329.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-order335/e45b7d9/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-order335/e45b7d9/groups329.log)、[追加の数値試験](.local-work/p0/p1-order335/e45b7d9/scales.log)と[丸めの対照](.local-work/p0/p1-order335/e45b7d9/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-order335/e45b7d9/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-order335/e45b7d9/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-order335/e45b7d9/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-order335/e45b7d9/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-order335/e45b7d9/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 75 件](.local-work/p0/p1-order335/e45b7d9/audits.log)、
[抽出した C コード](.local-work/p0/p1-order335/e45b7d9/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-order335/e45b7d9/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-order335/e45b7d9/type329.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-order335/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 405.3 MiB を削除した。
[削除記録](.local-work/p0/p1-order335/e45b7d9/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-order335/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
初回の不合格候補・事前検査・試作の中間生成物 550.0 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-order335/storage71.sh)、[配布物](.local-work/p0/p1-order335/supplement69.sh)、
[型比較](.local-work/p0/p1-order335/type119.sh)、[libpq](.local-work/p0/p1-order335/client127.sh)、
[集約の通知検査](.local-work/p0/p1-order335/client133.sh)、[単位 AVG](.local-work/p0/p1-order335/client135.sh)、[広い尺度](.local-work/p0/p1-order335/client139.sh)、[集約の中間値](.local-work/p0/p1-order335/client140.sh)、[極値と BOOL](.local-work/p0/p1-order335/client144.sh)、[論理式と診断](.local-work/p0/p1-order335/client147.sh)、[積と比較位置](.local-work/p0/p1-order335/client151.sh)、[単位極値](.local-work/p0/p1-order335/client154.sh)、[投影と変換](.local-work/p0/p1-order335/client157.sh)、[グループ集約](.local-work/p0/p1-order335/client159.sh)、[極値と比較相手](.local-work/p0/p1-order335/client164.sh)、[長さと単位極値](.local-work/p0/p1-order335/client169.sh)、[独立した算術式](.local-work/p0/p1-order335/client174.sh)、[極値を含む比較](.local-work/p0/p1-order335/client181.sh)、[積と集約](.local-work/p0/p1-order335/client186.sh)、[固定の加減算](.local-work/p0/p1-order335/client192.sh)、[格納尺度の上限](.local-work/p0/p1-order335/client197.sh)、[参照プロパティ](.local-work/p0/p1-order335/client201.sh)、[行数の検査](.local-work/p0/p1-order335/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-order335/count206.sh)、[参照の診断](.local-work/p0/p1-order335/client214.sh)、[分離水準](.local-work/p0/p1-order335/client218.sh)、[取引回復](.local-work/p0/p1-order335/client222.sh)、[接続の分離](.local-work/p0/p1-order335/client228.sh)、[参照と重複排除](.local-work/p0/p1-order335/client233.sh)、[要求引数の型族](.local-work/p0/p1-order335/client238.sh)、[要求引数の宣言](.local-work/p0/p1-order335/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-order335/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-order335/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-order335/client262.sh)、[符号と選択式](.local-work/p0/p1-order335/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-order335/client275.sh)、[集約引数の宣言](.local-work/p0/p1-order335/client289.sh)、[極値の外側の算術](.local-work/p0/p1-order335/client297.sh)、[別名の数値引数](.local-work/p0/p1-order335/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-order335/client311.sh)、[異名引数の比較](.local-work/p0/p1-order335/client316.sh)、[暗黙比較](.local-work/p0/p1-order335/client325.sh)、[数値リテラル](.local-work/p0/p1-order335/client329.sh)、[補助監査](.local-work/p0/p1-order335/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `b555c8b050ce401600703b5ddaa2b21ad892b8700f6ac45f0d7d2f7dc4b26b8a`
- ソースアーカイブ `32655b67a1884ad53ef46c6756a1d39e476e1e7c1dc3df012111132f9ae059ac`
- 実行入力 `62d7cd6858b6847e16e5c7af31e236f634f3ebb335e73c04abac83b949b1c4c4`
- 台帳入力 `b18bd9ea5c2fd30afb6f23ce2b03e0902188507c4e240a3aee23d7ce1d39cffb`
- [証拠一覧](.local-work/p0/p1-order335/evidence.sha256) `5fdfce16d681fa3e1d9b0b28cae9e02a6b6dce7b5613b07d7791f0dd08eba922`

<a id="p1-null325"></a>
## P1　NULLIF の数値と非数値の暗黙比較（2026-12-28 JST）

`codex/p1-plan-470e17a` の `107acc3` から継続した。ローカル main は `470e17a`。
検証候補 `29fd3e02177744be4f75e90261cc2820f8d973bf`（tree `6135065f4e1da37e92c6955336f445607de13d16`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null325/29fd3e0/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[異名引数の比較](HANDOFF.md#p1-chain316)も再検査した。

[整数の対照](.local-work/p0/p1-null325/29fd3e0/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §20.7 SR1(b)、§19.3 GR2、§22.13 CR1、§24.3 と IW006

[旧実装](.local-work/p0/p1-null318/check.log)は `NULLIF(TRUE,1)` を計画時に拒否し、空入力や未選択枝も `42000` にしていた。
§5.3.1 D6 と §24.3 では展開前に適合規則を適用する。NULLIF による検索 CASE への展開には、
単純 CASE の Cor.1 SR2(g) のような再適用の指定がない。[計画処理](src/query/plan.c)と
合成した等号で BOOL・STRING・数値の間の暗黙比較を区別した。
どちらかが NULL なら Unknown で第 1 引数を返す。比較不能な非 NULL 値の組を実際に比較した場合に `22G04` を報告する。
未選択枝を評価しないのは UA004 の実装選択。明示比較と単純 CASE の GA04、直接 SQL の型検査は維持した。

[試作](.local-work/p0/p1-null320/check.log)では型指定のない SQL NULL の共有 63 件のうち 24 件が `42000` だった。
[パーサー](src/query/parse.c)では、他に根拠がなく NULLIF の相手が異なる種類の型を示すとき、
[IW006](docs/phase_2_features_ja.md) の既定の NULL 許容 BOOL を指定した。
CAST などの派生式も含め、上記の型の暗黙比較を必須の型制約から外した。
[修正後](.local-work/p0/p1-null324/check.log)は 21 件が解消し、明示的な要求が競合する 3 件だけが `42000`。

最初の候補 `ac80884` は[対象回帰で不合格](.local-work/p0/p1-null322/failed.log)。
[query](test/sql/query.sql) に残っていた `NULLIF(UNKNOWN,1)` を、BOOL の NULL が返る要求と
型不一致になる直接 SQL に分けた。後続試験の拡張作成エラーは先行試験の中断による。
不合格候補は合格に含めず、[削除前の指紋](.local-work/p0/p1-null322/removed.json)を保存し、
展開コピーとパッケージ等 713 点を削除した。

`29fd3e0` で再構築した。[回帰](test/sql/query_minimum.sql) の `nullif_numeric_order` は
16 文脈 104 件。`nullif_numeric_comparison` は第 1 引数の型・値 144 件と共有引数 4 件。
[配布モジュール](.local-work/p0/p1-null325/29fd3e0/null325.log)でも各版の 252 件、
共有引数 63 件、追加の比較 1,500 件、結果 1,800 件、到達順 448 件、バイナリ 200 件、短い式と 520 回反復の 90 件を照合した。
重複する対照を含む。負のゼロ、尺度 4 の DECIMAL、NUL を含む STRING を保持した。
[従来の共有引数](.local-work/p0/p1-null325/29fd3e0/observed245.log)の 10 件と
[暗黙比較](.local-work/p0/p1-null325/29fd3e0/observed316.log)の 6 件も、旧 `42000` からの変更内容を確認した。
初回の補助照合では、混在する型の 496 件中 4 件が旧結果と異なった。明示 STRING NULL に対して
`gql.property_scalar` のみ成功し、受取型が異なる 3 件は `42804` と確認した。
また、900 件中 36 件で比較対象が数値で第 1 出力列が明示 BOOL NULL だった。
5 種類の受取型と両フラガーを照合し、BOOL だけが成功して、NULLIF の引数順と行数に応じた結果を返した。
これらの条件を補助検査に明記して再照合した。
[台帳の変更](.local-work/p0/p1-null325/29fd3e0/bookworm/delta.json)は試験参照と根拠だけ。
§4.16.8 D9、§19.3 GR2 は合格、§5.3.1 D6、§20.7 SR1、§23.1 22G04 は部分を維持した。
構造型・参照型、幅の広い正確数、派生式全般の型推定は未確定。

### 次の調査　§4.7.3 L1.4(e) と数値リテラルの範囲

[不合格候補での観察](.local-work/p0/p1-order323/check.log)は両版で要求 88 件、両フラガー各 88 件。
`RETURN 1e309 AS v,` でも単独と同じ `22003`。§21.2 SR18・20 は構文規則で、
専用例外の指定がない場合は §4.7.3 L1.4(e) で `42000` を検討する。
[29fd3e0 の両配布物](.local-work/p0/p1-order326/check.log)でも再現した。
[別コピーでの試作](.local-work/p0/p1-order327/parse.diff)ではこの診断だけを `42000` に変更した。
[両版での比較](.local-work/p0/p1-order327/check.log)は重複を含む 264、280、340 件。
各 60、25、25 件のリテラルの診断が変わり、他の観察結果は保持された。
`CAST('1e309' AS INT)` と乗除算の範囲外は到達時に `22003`。この試作は候補と合格数に含めていない。
§5.3.2.3 IE005、§4.7.3 L1.7(a) UW001、実行時の文字列 CAST・算術、直接 SQL とフラガーを区別し、
[SQL](test/sql/query_semantics.sql)・[クライアント](test/client.c)・[Lean](formal/PggqlFormal.lean)・[独立照合](formal/check_sql.py)を突き合わせる。
§6 SR7 は省略と占有の矛盾が Cor.1 でも解消されず、部分のままとする。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null325/29fd3e0/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null325/29fd3e0/icu325.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null325/29fd3e0/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null325/29fd3e0/groups325.log)、[追加の数値試験](.local-work/p0/p1-null325/29fd3e0/scales.log)と[丸めの対照](.local-work/p0/p1-null325/29fd3e0/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null325/29fd3e0/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null325/29fd3e0/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-null325/29fd3e0/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-null325/29fd3e0/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null325/29fd3e0/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-null325/29fd3e0/audits.log)、
[抽出した C コード](.local-work/p0/p1-null325/29fd3e0/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null325/29fd3e0/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-null325/29fd3e0/type325.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null325/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 405.3 MiB を削除した。
[削除記録](.local-work/p0/p1-null325/29fd3e0/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null325/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 266.5 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-null325/storage71.sh)、[配布物](.local-work/p0/p1-null325/supplement69.sh)、
[型比較](.local-work/p0/p1-null325/type119.sh)、[libpq](.local-work/p0/p1-null325/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null325/client133.sh)、[単位 AVG](.local-work/p0/p1-null325/client135.sh)、[広い尺度](.local-work/p0/p1-null325/client139.sh)、[集約の中間値](.local-work/p0/p1-null325/client140.sh)、[極値と BOOL](.local-work/p0/p1-null325/client144.sh)、[論理式と診断](.local-work/p0/p1-null325/client147.sh)、[積と比較位置](.local-work/p0/p1-null325/client151.sh)、[単位極値](.local-work/p0/p1-null325/client154.sh)、[投影と変換](.local-work/p0/p1-null325/client157.sh)、[グループ集約](.local-work/p0/p1-null325/client159.sh)、[極値と比較相手](.local-work/p0/p1-null325/client164.sh)、[長さと単位極値](.local-work/p0/p1-null325/client169.sh)、[独立した算術式](.local-work/p0/p1-null325/client174.sh)、[極値を含む比較](.local-work/p0/p1-null325/client181.sh)、[積と集約](.local-work/p0/p1-null325/client186.sh)、[固定の加減算](.local-work/p0/p1-null325/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null325/client197.sh)、[参照プロパティ](.local-work/p0/p1-null325/client201.sh)、[行数の検査](.local-work/p0/p1-null325/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null325/count206.sh)、[参照の診断](.local-work/p0/p1-null325/client214.sh)、[分離水準](.local-work/p0/p1-null325/client218.sh)、[取引回復](.local-work/p0/p1-null325/client222.sh)、[接続の分離](.local-work/p0/p1-null325/client228.sh)、[参照と重複排除](.local-work/p0/p1-null325/client233.sh)、[要求引数の型族](.local-work/p0/p1-null325/client238.sh)、[要求引数の宣言](.local-work/p0/p1-null325/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-null325/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-null325/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-null325/client262.sh)、[符号と選択式](.local-work/p0/p1-null325/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-null325/client275.sh)、[集約引数の宣言](.local-work/p0/p1-null325/client289.sh)、[極値の外側の算術](.local-work/p0/p1-null325/client297.sh)、[別名の数値引数](.local-work/p0/p1-null325/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-null325/client311.sh)、[異名引数の比較](.local-work/p0/p1-null325/client316.sh)、[暗黙比較](.local-work/p0/p1-null325/client325.sh)、[補助監査](.local-work/p0/p1-null325/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `205f8a2e11cbe1e0a7edac6b03dd60a8762e3b07e4c0b46e108ffc6818f4146c`
- ソースアーカイブ `4970d4060f60e93e74f3c72256c66e355b6a4b8bf6e19b68cb6a7f55b889968b`
- 実行入力 `455deaec8bb0839ba349935e1849ff687ebe02ff84c99bf138e329fbcfaa2d3e`
- 台帳入力 `98a5d128c738942a37aa35b4144245c0c304dbed98e0adb2a13dec05bbced223`
- [証拠一覧](.local-work/p0/p1-null325/evidence.sha256) `b4078eef337aed04e2e7c2201a9849707517c6fd3419c051011ab7c3b844dbc5`

<a id="p1-chain316"></a>
## P1　異なる名前の要求引数を比較する場合の宣言型（2026-12-28 JST）

`codex/p1-plan-470e17a` の `c83069b` から継続した。ローカル main は `470e17a`。
検証候補 `094d791a699a2ad2675d8ccf698c9746444a3dfc`（tree `ad015235945b1ea04473311dbcb4ff727a7f7a1d`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-chain316/094d791/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[プロパティ指定の引数](HANDOFF.md#p1-map311)も再検査した。

[整数の対照](.local-work/p0/p1-chain316/094d791/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §19.3 SR2、§22.13～14、§20.4 SR3、§22.1 SR5 と IW006

[修正前](.local-work/p0/p1-pvt312/check.log)の `RETURN $p AS v,$p=$f AS m` は、p に型指定も保存型もない SQL NULL、
f に既知のスカラーを渡すと、出力列では p が BOOL、比較内では型未確定になった。
規格が要求するのは同じ辞書項目の宣言の一致と比較可能性であり、
異なる名前の数値型や尺度まで統一する規定はない。具体的な補完方法を [IW006](docs/phase_2_features_ja.md) に記載した。

[パーサー](src/query/parse.c)で、明示型・保存型、各名前のリテラルや算術などの要求を優先する。
その後、明示比較・単純 CASE の既知の相手から型を補う。INT32、DECIMAL、FLOAT64、BOOL、STRING が対象。
未確定の名前同士が比較でつながる場合は、隣接する確定済みの名前を境界にして候補を集める。
循環があっても同じ名前は一度だけ調べる。両端が DECIMAL と FLOAT64 の場合、
中間の名前を FLOAT64 としても両端の宣言は変えない。数値では FLOAT64、最大尺度の DECIMAL、INT32 の順に選ぶ。
保存 STRING の NULL は直接参照と上書きで PostgreSQL の格納型が異なる。どちらも STRING と判定した。

[最初の試作](.local-work/p0/p1-pvt313/check.log)で未確定だった連鎖 192 件は
[両版で解消](.local-work/p0/p1-chain314/check.log)した。NULLIF の暗黙比較は最後の補助情報に限る。
[中間版](.local-work/p0/p1-chain315/check.log)で BOOL と STRING だけが競合し、計画時に `42000` になった 2 件は
既定の BOOL を明示的に与えて修正した。
また、`NULLIF($p,99)` の尺度 0 の宣言が決まり、共有した EXISTS の 2 形式で
従来の 91 箇所から全 180 箇所に列宣言の検査を広げた。単独の計画と宣言を比較している。

[回帰](test/sql/query_minimum.sql)の `comparison_parameter_peers` は直接 240 件、連鎖・循環 120 件、
明示 BOOL との衝突 32 件。`comparison_parameter_sites` と[内部検査](test/types.c)は保存型 96 件のほか、
複数の型、暗黙比較と 16 個の中間変数を含む 8 形式で各出現の格納型・尺度・NULL を確認する。
[旧パーサーでは両版で失敗](.local-work/p0/p1-chain317/check.log)し、修正後は追加の 16,145 件を照合した。
[配布物](.local-work/p0/p1-chain316/094d791/chain316.log)も各版で新回帰、受取型 4,500 通り、混在 20 件、共有 EXISTS 45 件を確認した。
[過去の比較条件](.local-work/p0/p1-chain316/094d791/observed304.log)では未指定の型を BOOL とした旧記録と
48 件の差があり、すべて明示 FLOAT64 の対照と一致した。両版で比較式・引数・行数・両フラグを照合した。
[追加検査](.local-work/p0/p1-chain316/094d791/observed245.log)の 10 件では同じ `42000` の診断が
引数への要求の競合から、計画時の比較型の不一致に変わった。
[台帳差分](.local-work/p0/p1-chain316/094d791/bookworm/delta.json)は §20.4 SR3 と §22.1 SR5 の根拠と試験参照。
派生式、参照型、連鎖一般は部分を維持した。

### 次の調査　NULLIF の数値と非数値の暗黙比較

[配布物](.local-work/p0/p1-null318/check.log)では `NULLIF(TRUE,1)` などの異種比較を計画時に `42000` とする。
片側が NULL のとき、空入力や未選択枝でも発生する。§5.3.1・§24.3 に従い、展開前の適合規則と
展開で生じる等号の実行時規則を区別する。§20.7 SR1(b) に単純 CASE の Cor.1 SR2(g) と同じ再適用の指定はない。
GA04 非対応では §4.16.8・§19.3 GR2 により、片側が NULL なら Unknown で第 1 引数を返す。
本質的に比較できない非 NULL 値同士を実際に比較すると `22G04`。未選択枝は §5.3.2.4 UA004 と実装の選択を分ける。
明示比較・単純 CASE は §22.13 CR1 の検査を維持する。

[計画処理だけを変更した試作](.local-work/p0/p1-null319/plan.diff)では、
[両版](.local-work/p0/p1-null319/check.log)で 1,500 件中 288 件、結果列 1,800 件中 576 件の `42000` が
成功または `22G04` に変わった。重複する対照を含む。第 2 引数が型付き NULL の 200 件は、
負のゼロ、NUL を含む STRING、尺度 4 の大きな DECIMAL を含め、直接返す場合とバイナリが一致。
[16 種類の外側の文脈](.local-work/p0/p1-null319/order.sql)で、先行するゼロ除算や空入力も照合した。
[短い式と 520 回反復](.local-work/p0/p1-null319/hybrid.sql)の結果は一致したが、すべての計画経路は確認していない。
`emit_hybrid_comparison` の合成した等号、`check_request_null_pair`、広い正確数、構造型、参照型を分けて調べ、
`static_order` の `NULLIF(TRUE,1)` を到達条件別に検査する。試作は候補にも合格数にも含めていない。

### 同一候補の検証

初回の照合時に追加実行の TAP 007 のログが未完成だった。両版の 007 と 008 の完了後に照合を再実行した。
[照合記録](.local-work/p0/p1-chain316/094d791/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-chain316/094d791/icu316.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-chain316/094d791/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-chain316/094d791/groups316.log)、[追加の数値試験](.local-work/p0/p1-chain316/094d791/scales.log)と[丸めの対照](.local-work/p0/p1-chain316/094d791/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-chain316/094d791/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-chain316/094d791/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-chain316/094d791/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-chain316/094d791/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-chain316/094d791/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-chain316/094d791/audits.log)、
[抽出した C コード](.local-work/p0/p1-chain316/094d791/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-chain316/094d791/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-chain316/094d791/type316.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-chain316/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 405.2 MiB を削除した。
[削除記録](.local-work/p0/p1-chain316/094d791/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-chain316/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 266.5 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-chain316/storage71.sh)、[配布物](.local-work/p0/p1-chain316/supplement69.sh)、
[型比較](.local-work/p0/p1-chain316/type119.sh)、[libpq](.local-work/p0/p1-chain316/client127.sh)、
[集約の通知検査](.local-work/p0/p1-chain316/client133.sh)、[単位 AVG](.local-work/p0/p1-chain316/client135.sh)、[広い尺度](.local-work/p0/p1-chain316/client139.sh)、[集約の中間値](.local-work/p0/p1-chain316/client140.sh)、[極値と BOOL](.local-work/p0/p1-chain316/client144.sh)、[論理式と診断](.local-work/p0/p1-chain316/client147.sh)、[積と比較位置](.local-work/p0/p1-chain316/client151.sh)、[単位極値](.local-work/p0/p1-chain316/client154.sh)、[投影と変換](.local-work/p0/p1-chain316/client157.sh)、[グループ集約](.local-work/p0/p1-chain316/client159.sh)、[極値と比較相手](.local-work/p0/p1-chain316/client164.sh)、[長さと単位極値](.local-work/p0/p1-chain316/client169.sh)、[独立した算術式](.local-work/p0/p1-chain316/client174.sh)、[極値を含む比較](.local-work/p0/p1-chain316/client181.sh)、[積と集約](.local-work/p0/p1-chain316/client186.sh)、[固定の加減算](.local-work/p0/p1-chain316/client192.sh)、[格納尺度の上限](.local-work/p0/p1-chain316/client197.sh)、[参照プロパティ](.local-work/p0/p1-chain316/client201.sh)、[行数の検査](.local-work/p0/p1-chain316/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-chain316/count206.sh)、[参照の診断](.local-work/p0/p1-chain316/client214.sh)、[分離水準](.local-work/p0/p1-chain316/client218.sh)、[取引回復](.local-work/p0/p1-chain316/client222.sh)、[接続の分離](.local-work/p0/p1-chain316/client228.sh)、[参照と重複排除](.local-work/p0/p1-chain316/client233.sh)、[要求引数の型族](.local-work/p0/p1-chain316/client238.sh)、[要求引数の宣言](.local-work/p0/p1-chain316/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-chain316/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-chain316/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-chain316/client262.sh)、[符号と選択式](.local-work/p0/p1-chain316/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-chain316/client275.sh)、[集約引数の宣言](.local-work/p0/p1-chain316/client289.sh)、[極値の外側の算術](.local-work/p0/p1-chain316/client297.sh)、[別名の数値引数](.local-work/p0/p1-chain316/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-chain316/client311.sh)、[異名引数の比較](.local-work/p0/p1-chain316/client316.sh)、[補助監査](.local-work/p0/p1-chain316/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `4d579d8cebcb9d6694a3d7a653e61e9c25d0cacb5c9a7789fac8d6e2b08e448c`
- ソースアーカイブ `0f63f8e8302d93472449a3a65ea9f74b231db3dc4fa95764c39531ad65511dad`
- 実行入力 `dad80495f1779e63425895439d54caa12741b054efa836f1c30a3e00f43a918b`
- 台帳入力 `58cdbe1f7d0fda3d22ee3578a1938060d816611d71175c73fd7cbe06813aa418`
- [証拠一覧](.local-work/p0/p1-chain316/evidence.sha256) `cd5253e84aeddf0bed1d65f11c5f9e1d22f2bc06602cc28b60a9509b2e3a6e37`

<a id="p1-map311"></a>
## P1　MATCH のプロパティ指定に含まれる動的パラメーター（2026-12-28 JST）

`codex/p1-plan-470e17a` の `c4ca856` から継続した。ローカル main は `470e17a`。
検証候補 `626f9708968c22a07c394d3beb13c91bde0ed3f8`（tree `ff9a0e91f1d2897119f0cca1eb86f40353e09aab`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-map311/626f970/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[別名の数値引数](HANDOFF.md#p1-peer304)も再検査した。

[整数の対照](.local-work/p0/p1-map311/626f970/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §16.3 SR21(h)～(j)、§20.4 SR3、§22.1 SR5 と IW006

型を指定しない SQL NULL を p に渡すと、`MATCH (:N {v:CHAR_LENGTH($p)}) RETURN $p+1e0 AS m` で
同じ名前への文字列と数値の要求が衝突しても、空入力などで診断が出なかった。
[明示 WHERE との比較](.local-work/p0/p1-peer307/check.log)では `WHERE n.v=(CHAR_LENGTH($p))` が `42000` になった。

[パーサー](src/query/parse.c)で、プロパティ指定の値式からも要求引数の出現を集める。
暗黙の等価比較への展開で、記述された値式と公開列は同じ辞書を参照する。
[IW006](docs/phase_2_features_ja.md) に基づき、未評価の CASE 枝や空入力も含めて計画前に型を決める。
§24.3 の暗黙比較に GA04 を追加しない。明示 WHERE のフラグは別に照合した。

[試作](.local-work/p0/p1-map308/check.log)では 720 文中 24 件、重複を含む拡張版 1,296 文中 32 件が
`42000` に変わった。半数はオプションなし。[公開列](.local-work/p0/p1-map309/check.log)は 672 文中 40 件で
BOOL から文字列・正確数・近似数に変わり、うち 16 件は無印だった。
[回帰](test/sql/query_minimum.sql)の `property_parameter_uses` で、匿名・名前付きのノードと辺、
明示 WHERE、同名 120 件、異名 120 件、型の矛盾 48 件を確認した。
[型検査](test/types.c)は計画前に保存した式の引数と結果の宣言、NULL 許容性、格納型と尺度を照合する。
[旧パーサーでは両版で失敗](.local-work/p0/p1-map310/check.log)し、修正後は
[配布物](.local-work/p0/p1-map311/626f970/map311.log)でも各版 288 件、追加の述語 2,016 件と受取型 2,688 通りが一致した。
[台帳の差分](.local-work/p0/p1-map311/626f970/bookworm/delta.json)は §20.4 SR3 と §22.1 SR5 の根拠と試験参照。
両方とも部分を維持した。§16.3 SR21 の判定は変えていない。

追加の照合で、検査用コードの追加により `test/types.c` の診断行が 56 行ずれた。
[積](.local-work/p0/p1-map311/verify186.py)の 96 件と[符号](.local-work/p0/p1-map311/verify270.py)の 230 件は、
両版で新旧の検査式が同一であることを確認し、該当の診断行だけを対応付けて再照合した。

### 次の調査　異なる名前の比較と辞書の宣言

`RETURN $p AS v,$p=$f AS m` で p に型指定のない SQL NULL、f に既知の値または型付き NULL を渡す。
[両版の検査](.local-work/p0/p1-pvt312/check.log)で異名の比較 720 文の内部の p が型未確定だった。
投影を含む 480 文で公開型は BOOL。§19.3 SR2・§22.13 の比較可能性は、相手と同じ型や尺度の選択までは要求しない。
異名間の補完方法は IW006 の選択として検討する。§20.7 と §24.3 に従い
[NULLIF の暗黙比較](.local-work/p0/p1-peer306/check.log)を明示比較・単純 CASE と分ける。

[次回用の試作](.local-work/p0/p1-pvt313/parse.diff)は、リテラルや算術から宣言を決められないときに
比較相手の既知の型を使う。[両版の記録](.local-work/p0/p1-pvt313/check.log)で 720 文が型付き対照に一致。
各版 900 文・4,500 通りのうち、公開列の受取型が変わるのは 192 文。
明示 BOOL で失敗する 180 文と、暗黙の BOOL・STRING 比較を含む NULLIF 12 文を区別する。
PG18 の保存型を調べる試作ログに終了通知が混入したため、再実行した 240 件を照合した。
複数の式を組み合わせた 2,640 文では `$p=$q AS a,$q=$f AS m` など、別名を介する 192 文で p の内部型が未確定。
試作は候補・合格件数に含めていない。
[生成規則](.local-work/p0/p1-map311/626f970/bookworm/site-routes.csv)の必須経路 BNF455 → 457 → 459 → 460 について、
引数の指定順、式の順序、複数の相手、未評価枝と変換境界を含めて宣言の共有を再検査する。

### 同一候補の検証

[照合記録](.local-work/p0/p1-map311/626f970/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-map311/626f970/icu311.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-map311/626f970/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-map311/626f970/groups311.log)、[追加の数値試験](.local-work/p0/p1-map311/626f970/scales.log)と[丸めの対照](.local-work/p0/p1-map311/626f970/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-map311/626f970/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-map311/626f970/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-map311/626f970/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-map311/626f970/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-map311/626f970/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-map311/626f970/audits.log)、
[抽出した C コード](.local-work/p0/p1-map311/626f970/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-map311/626f970/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-map311/626f970/type311.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-map311/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 405.0 MiB を削除した。
[削除記録](.local-work/p0/p1-map311/626f970/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-map311/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 133.1 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-map311/storage71.sh)、[配布物](.local-work/p0/p1-map311/supplement69.sh)、
[型比較](.local-work/p0/p1-map311/type119.sh)、[libpq](.local-work/p0/p1-map311/client127.sh)、
[集約の通知検査](.local-work/p0/p1-map311/client133.sh)、[単位 AVG](.local-work/p0/p1-map311/client135.sh)、[広い尺度](.local-work/p0/p1-map311/client139.sh)、[集約の中間値](.local-work/p0/p1-map311/client140.sh)、[極値と BOOL](.local-work/p0/p1-map311/client144.sh)、[論理式と診断](.local-work/p0/p1-map311/client147.sh)、[積と比較位置](.local-work/p0/p1-map311/client151.sh)、[単位極値](.local-work/p0/p1-map311/client154.sh)、[投影と変換](.local-work/p0/p1-map311/client157.sh)、[グループ集約](.local-work/p0/p1-map311/client159.sh)、[極値と比較相手](.local-work/p0/p1-map311/client164.sh)、[長さと単位極値](.local-work/p0/p1-map311/client169.sh)、[独立した算術式](.local-work/p0/p1-map311/client174.sh)、[極値を含む比較](.local-work/p0/p1-map311/client181.sh)、[積と集約](.local-work/p0/p1-map311/client186.sh)、[固定の加減算](.local-work/p0/p1-map311/client192.sh)、[格納尺度の上限](.local-work/p0/p1-map311/client197.sh)、[参照プロパティ](.local-work/p0/p1-map311/client201.sh)、[行数の検査](.local-work/p0/p1-map311/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-map311/count206.sh)、[参照の診断](.local-work/p0/p1-map311/client214.sh)、[分離水準](.local-work/p0/p1-map311/client218.sh)、[取引回復](.local-work/p0/p1-map311/client222.sh)、[接続の分離](.local-work/p0/p1-map311/client228.sh)、[参照と重複排除](.local-work/p0/p1-map311/client233.sh)、[要求引数の型族](.local-work/p0/p1-map311/client238.sh)、[要求引数の宣言](.local-work/p0/p1-map311/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-map311/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-map311/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-map311/client262.sh)、[符号と選択式](.local-work/p0/p1-map311/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-map311/client275.sh)、[集約引数の宣言](.local-work/p0/p1-map311/client289.sh)、[極値の外側の算術](.local-work/p0/p1-map311/client297.sh)、[別名の数値引数](.local-work/p0/p1-map311/client304.sh)、[プロパティ指定の引数](.local-work/p0/p1-map311/client311.sh)、[補助監査](.local-work/p0/p1-map311/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `0ef52309908c20f0f3960fc154e68779144c506224521ce7ec5399a7a606a580`
- ソースアーカイブ `b04f7eee820aca834d6ceea613235bd4f70ca7a0a1ee075fd5a8388fd5d8b56b`
- 実行入力 `62e6579bd7980f9c47b9f4185224567c9c6456d1f1f1eb22410f16bb1da3d983`
- 台帳入力 `09f488be451cdf183fc5a57d92438837dd212b7ef0e35965a23199641a882230`
- [証拠一覧](.local-work/p0/p1-map311/evidence.sha256) `7c7d0d79c4180124f7350a40fedeb8fe2aa92df750d0db4c9b2cbb854f2a7c80`

<a id="p1-peer304"></a>
## P1　別の数値引数と保存型による動的パラメーターの宣言（2026-12-28 JST）

`codex/p1-plan-470e17a` の `4292c23` から継続した。ローカル main は `470e17a`。
検証候補 `e3eb73c5dd87bc07932bd4394c29294b4025b2cd`（tree `0d6ba99cd1d9f31e68d321242b021bf49bdb0c88`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-peer304/e3eb73c/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[極値と長い算術式](HANDOFF.md#p1-outer297)も再検査した。

[整数の対照](.local-work/p0/p1-peer304/e3eb73c/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §20.4 SR3、§22.1 SR5、§20.21 SR3 と IW006

[修正前](.local-work/p0/p1-peer299/check.log)は `RETURN $p AS v,$p+$f AS m` で、
型指定も保存型もない SQL NULL を p、既知の数値を f にすると、v が BOOL、算術の p が型未確定になった。
§20.4 SR3 と §22.1 SR5 により、同じ辞書の同じ名前には一つの静的な型を与える。
§20.21 SR3 は数値型を要求する。異なる名前の型をどう選ぶかは [IW006](docs/phase_2_features_ja.md) で決めた。

[パーサー](src/query/parse.c)は、リテラルと他の引数の宣言を別々に集める。
比較や算術の数値リテラルがあれば従来どおり優先する。なければ二項算術の相手の宣言を使う。
保存型や型付き NULL を含め、FLOAT64、最大尺度の DECIMAL、INT32 の順に選ぶ。
投影の有無にかかわらず、真理値や文字列を同時に要求する場合は `42000` を返す。
[試作](.local-work/p0/p1-peer301/README.md)で残っていた比較併用 108 件、MIN の内側の矛盾 72 件、
保存型の漏れ 36 件は[両版で解消した](.local-work/p0/p1-peer302/check.log)。
保存された十進数と数値リテラルが併存する 3 件でもリテラルを優先した。
90 件では診断の文言が変わり、状態コードは `42000` を維持した。

[回帰](test/sql/query_minimum.sql)の `numeric_parameter_peers` と[型検査](test/types.c)は
単一の相手 72 件、複数の相手やリテラル 72 件、保存型 8 件、競合 12 件。
[旧パーサーでは失敗](.local-work/p0/p1-peer303/check.log)し、修正後は各版で 164 件と 5,220 件の追加観測を照合した。
PG19 の検査用モジュール完成前に試行した 1 回は除外し、ビルド後に再実行した。
[配布物](.local-work/p0/p1-peer304/e3eb73c/peer304.log)で各版 164 件と受取型 2,304 通りが一致した。
[台帳差分](.local-work/p0/p1-peer304/e3eb73c/bookworm/delta.json)は上記 3 件の根拠と試験参照。すべて部分を維持した。

### 次の調査　§16.3 SR21(h)、§20.4 SR3、§22.1 SR5

[プロパティ指定の対照](.local-work/p0/p1-peer307/check.log)で
`MATCH (:N {v:CHAR_LENGTH($p)}) RETURN $p+1e0 AS m` などが型の矛盾を見逃した。
文字列を要求する値式と数値算術が同じ名前を参照する。匿名ノードと辺の無印 8 件、名前付きの 8 件で発生した。
明示 WHERE では 8 件が `42000` となる。真理値テストは `n.v=($p IS TRUE)` と書いて比較の範囲を揃える。
[試作](.local-work/p0/p1-map308/parse.diff)は要素のプロパティ指定からも値式の引数を集める。
[両版の試験](.local-work/p0/p1-map308/check.log)で 720 文中 24 件、重複を含む拡張版 1,296 文中 32 件が
`42000` に変わった。うち半数はオプションなし。別の [672 文](.local-work/p0/p1-map309/check.log)では
公開列が BOOL から文字列・正確数・近似数に変わった 40 件のうち 16 件は無印だった。
この試作は候補にも合格数にも含めない。次は同名の各出現の宣言、別の名前、型付き NULL、未評価枝、空入力を照合する。

[生成規則の経路](.local-work/p0/p1-peer304/e3eb73c/bookworm/site-routes.csv)と[適用範囲](test/conformance/expressions.csv)では、
動的パラメーターの必須経路は BNF455 → 457 → 459 → 460。BNF458 の消費先は任意の経路数やページ指定である。
`value()` での辞書取得に加え、[構文解析](src/query/parse.c)で生成・複製した各式の参照が
プランナで同じ宣言を使うかを調べる。宣言の共有と、変換結果から入力への型推定は区別する。

[異なる名前の比較](.local-work/p0/p1-peer305/check.log)でも、型指定のない引数の投影は BOOL で受け取れるのに
明示 BOOL では失敗する例が 180 組ある。比較可能性は相手と同じ型や尺度を選ぶことまでは要求しない。
[型を明示した 1,500 文](.local-work/p0/p1-peer306/check.log)では、NULLIF の暗黙の BOOL と STRING の比較は、
両方が非 NULL で到達した 4 件が `22G04` になった。§24.3 と §20.7 により明示比較と区別する。
別名間の推定の連鎖、比較や派生式を含むすべての参照の静的型は未確定である。

### 同一候補の検証

[照合記録](.local-work/p0/p1-peer304/e3eb73c/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-peer304/e3eb73c/icu304.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-peer304/e3eb73c/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-peer304/e3eb73c/groups304.log)、[追加の数値試験](.local-work/p0/p1-peer304/e3eb73c/scales.log)と[丸めの対照](.local-work/p0/p1-peer304/e3eb73c/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-peer304/e3eb73c/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-peer304/e3eb73c/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-peer304/e3eb73c/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-peer304/e3eb73c/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-peer304/e3eb73c/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-peer304/e3eb73c/audits.log)、
[抽出した C コード](.local-work/p0/p1-peer304/e3eb73c/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-peer304/e3eb73c/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-peer304/e3eb73c/type304.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-peer304/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 404.9 MiB を削除した。
[削除記録](.local-work/p0/p1-peer304/e3eb73c/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-peer304/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 177.1 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-peer304/storage71.sh)、[配布物](.local-work/p0/p1-peer304/supplement69.sh)、
[型比較](.local-work/p0/p1-peer304/type119.sh)、[libpq](.local-work/p0/p1-peer304/client127.sh)、
[集約の通知検査](.local-work/p0/p1-peer304/client133.sh)、[単位 AVG](.local-work/p0/p1-peer304/client135.sh)、[広い尺度](.local-work/p0/p1-peer304/client139.sh)、[集約の中間値](.local-work/p0/p1-peer304/client140.sh)、[極値と BOOL](.local-work/p0/p1-peer304/client144.sh)、[論理式と診断](.local-work/p0/p1-peer304/client147.sh)、[積と比較位置](.local-work/p0/p1-peer304/client151.sh)、[単位極値](.local-work/p0/p1-peer304/client154.sh)、[投影と変換](.local-work/p0/p1-peer304/client157.sh)、[グループ集約](.local-work/p0/p1-peer304/client159.sh)、[極値と比較相手](.local-work/p0/p1-peer304/client164.sh)、[長さと単位極値](.local-work/p0/p1-peer304/client169.sh)、[独立した算術式](.local-work/p0/p1-peer304/client174.sh)、[極値を含む比較](.local-work/p0/p1-peer304/client181.sh)、[積と集約](.local-work/p0/p1-peer304/client186.sh)、[固定の加減算](.local-work/p0/p1-peer304/client192.sh)、[格納尺度の上限](.local-work/p0/p1-peer304/client197.sh)、[参照プロパティ](.local-work/p0/p1-peer304/client201.sh)、[行数の検査](.local-work/p0/p1-peer304/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-peer304/count206.sh)、[参照の診断](.local-work/p0/p1-peer304/client214.sh)、[分離水準](.local-work/p0/p1-peer304/client218.sh)、[取引回復](.local-work/p0/p1-peer304/client222.sh)、[接続の分離](.local-work/p0/p1-peer304/client228.sh)、[参照と重複排除](.local-work/p0/p1-peer304/client233.sh)、[要求引数の型族](.local-work/p0/p1-peer304/client238.sh)、[要求引数の宣言](.local-work/p0/p1-peer304/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-peer304/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-peer304/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-peer304/client262.sh)、[符号と選択式](.local-work/p0/p1-peer304/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-peer304/client275.sh)、[集約引数の宣言](.local-work/p0/p1-peer304/client289.sh)、[極値の外側の算術](.local-work/p0/p1-peer304/client297.sh)、[別名の数値引数](.local-work/p0/p1-peer304/client304.sh)、[補助監査](.local-work/p0/p1-peer304/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `cffdc4eae1a285f5f6346564f853911235f2aba45aa5e8c534e0973652abc2de`
- ソースアーカイブ `fad39a680a530d92e1bf299e35f25af97fae133ed2cdf1746b1f170f441a1398`
- 実行入力 `072d2787c8ecd446053d25a8ff3aaa5b9e5bc2f9694a9424f7ff8e6042b4fb78`
- 台帳入力 `99895008fd72e46f870d9ca9218c0a07f3ffe2e12488b231f7ecee871173b285`
- [証拠一覧](.local-work/p0/p1-peer304/evidence.sha256) `739d0bba5d5696eeef1d13c4d750dbc3d6d207e9136eda9747ad7b64ac726427`

<a id="p1-outer297"></a>
## P1　極値の外側の算術と長い式の動的パラメーター（2026-12-28 JST）

`codex/p1-plan-470e17a` の `0303404` から継続した。ローカル main は `470e17a`。
検証候補 `8608ef6fd2672a1cb5ab3bc82fbca60f6cefa8c4`（tree `c9929f6adf7a136b42ca78f49710ca00c7399dc0`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-outer297/8608ef6/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[集約引数](HANDOFF.md#p1-uses289)も再検査した。

[整数の対照](.local-work/p0/p1-outer297/8608ef6/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §20.4 SR3、§22.1 SR5、§20.9 SR6・8、§20.21 SR2～3

[修正前](.local-work/p0/p1-hidden292/check.log)は `RETURN $p AS v,MIN($p)+1e0 AS m` で
型指定も保存型もない SQL NULL を渡すと、v は BOOL、引数の一次式は型未確定、m は FLOAT64 になった。
BOOL を明示した NULL なら算術で `42000` となる。
同じ辞書の同じ名前には一つの宣言を与える。MIN・MAX と符号は引数の宣言型を引き継ぐ。
[パーサー](src/query/parse.c)は二項算術から符号、ABS（GF01）、縦集約 MIN・MAX をたどる。
[IW006](docs/phase_2_features_ja.md) によるホスト側の選択で、上の例は v と一次式も FLOAT64 となる。
正確数の宣言を与えた場合は和だけが FLOAT64 になる。COUNT や明示 CAST は境界とする。

[最初の試作](.local-work/p0/p1-outer294/check.log)では、長い式の圧縮によって
短い対照との宣言差が 4,320 件中 405 件、単位の積などで 1,440 件中 99 件あった。
圧縮前の演算の組を記録し、`1e0+$p` と `1e0+$p*1` を区別した。
後者の相手は 1 なので尺度 0 の十進数になる。[両版で差は 0 件](.local-work/p0/p1-outer295/check.log)。

[回帰](test/sql/query_minimum.sql)の `extremum_parameter_peers` と[検査関数](test/types.c)で
初期と MATCH 後の整列、RETURN、終端の整列について空入力と行のある入力を調べた。
[検査用ビルド](.local-work/p0/p1-outer296/check.log)は各版 7,848 件の観測と一致し、旧版では新しい回帰が失敗した。
[配布物](.local-work/p0/p1-outer297/8608ef6/outer297.log)で各版 252 件と受取型 1,296 通りを検証した。
[台帳差分](.local-work/p0/p1-outer297/8608ef6/bookworm/delta.json)は上記 6 件の根拠と試験参照で、すべて部分を維持した。

### 次の調査　§20.4 SR3、§22.1 SR5、§20.21 SR3 と IW006

[配布物の観測](.local-work/p0/p1-peer298/README.md)は各版 768 文、受取型 2,304 通り。
`RETURN $p AS v,$p+$f AS m` のように演算相手が別の数値引数の場合、
型指定のない NULL の v は BOOL で受け取れるが明示 BOOL なら算術で診断となる。
オプションなしの例でこの差は別引数との算術 48 件、比較 60 件、複合式との算術 12 件。
[内部の宣言](.local-work/p0/p1-peer299/check.log)は各版 3,456 件中 360 件で数値引数を相手にしても未確定だった。
[試作](.local-work/p0/p1-peer300/parse.diff)は他の手掛かりがない二項算術で相手の宣言を使う。
[両版の試験](.local-work/p0/p1-peer300/check.log)でこの 360 件と配布物に対応する 48 件だけが変化した。
[追加試験](.local-work/p0/p1-peer301/check.log)で試作の不足を確認した。各版 756 件中、直接投影がない
`RETURN $p=1 AS b,$p+$f AS m` など 108 件で一次式の宣言が未確定であり、
`RETURN $p IS TRUE AS b,MIN($p)+$f AS m` など 72 件で型の矛盾を見逃した。
[保存型の対照](.local-work/p0/p1-peer301/saved.sql) 240 件中 36 件では相手を配列から省くと
保存 INT32 や保存 DECIMAL NULL の型が伝わらなかった。
別引数の具体的な型を使うのは IW006 の実装選択である。既存の数値リテラルの優先を保つ。
型を介した連鎖、比較と派生式の扱いは未確定。試作を候補と合格数に含めない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-outer297/8608ef6/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-outer297/8608ef6/icu297.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-outer297/8608ef6/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-outer297/8608ef6/groups297.log)、[追加の数値試験](.local-work/p0/p1-outer297/8608ef6/scales.log)と[丸めの対照](.local-work/p0/p1-outer297/8608ef6/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-outer297/8608ef6/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-outer297/8608ef6/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-outer297/8608ef6/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-outer297/8608ef6/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-outer297/8608ef6/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-outer297/8608ef6/audits.log)、
[抽出した C コード](.local-work/p0/p1-outer297/8608ef6/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-outer297/8608ef6/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-outer297/8608ef6/type297.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-outer297/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 404.8 MiB を削除した。
[削除記録](.local-work/p0/p1-outer297/8608ef6/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-outer297/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 309.6 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-outer297/storage71.sh)、[配布物](.local-work/p0/p1-outer297/supplement69.sh)、
[型比較](.local-work/p0/p1-outer297/type119.sh)、[libpq](.local-work/p0/p1-outer297/client127.sh)、
[集約の通知検査](.local-work/p0/p1-outer297/client133.sh)、[単位 AVG](.local-work/p0/p1-outer297/client135.sh)、[広い尺度](.local-work/p0/p1-outer297/client139.sh)、[集約の中間値](.local-work/p0/p1-outer297/client140.sh)、[極値と BOOL](.local-work/p0/p1-outer297/client144.sh)、[論理式と診断](.local-work/p0/p1-outer297/client147.sh)、[積と比較位置](.local-work/p0/p1-outer297/client151.sh)、[単位極値](.local-work/p0/p1-outer297/client154.sh)、[投影と変換](.local-work/p0/p1-outer297/client157.sh)、[グループ集約](.local-work/p0/p1-outer297/client159.sh)、[極値と比較相手](.local-work/p0/p1-outer297/client164.sh)、[長さと単位極値](.local-work/p0/p1-outer297/client169.sh)、[独立した算術式](.local-work/p0/p1-outer297/client174.sh)、[極値を含む比較](.local-work/p0/p1-outer297/client181.sh)、[積と集約](.local-work/p0/p1-outer297/client186.sh)、[固定の加減算](.local-work/p0/p1-outer297/client192.sh)、[格納尺度の上限](.local-work/p0/p1-outer297/client197.sh)、[参照プロパティ](.local-work/p0/p1-outer297/client201.sh)、[行数の検査](.local-work/p0/p1-outer297/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-outer297/count206.sh)、[参照の診断](.local-work/p0/p1-outer297/client214.sh)、[分離水準](.local-work/p0/p1-outer297/client218.sh)、[取引回復](.local-work/p0/p1-outer297/client222.sh)、[接続の分離](.local-work/p0/p1-outer297/client228.sh)、[参照と重複排除](.local-work/p0/p1-outer297/client233.sh)、[要求引数の型族](.local-work/p0/p1-outer297/client238.sh)、[要求引数の宣言](.local-work/p0/p1-outer297/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-outer297/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-outer297/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-outer297/client262.sh)、[符号と選択式](.local-work/p0/p1-outer297/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-outer297/client275.sh)、[集約引数の宣言](.local-work/p0/p1-outer297/client289.sh)、[極値の外側の算術](.local-work/p0/p1-outer297/client297.sh)、[補助監査](.local-work/p0/p1-outer297/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `9203fbb78f5ace3efdb4518b65bb73110fba9cf07ca3ba6e156a0fd1b10216de`
- ソースアーカイブ `99b32aca9ae1a8512c13648c527ce6d5de31230ed0df896689c83693fcdd1513`
- 実行入力 `78af8a46bc375c6d9631c92cfa67b16387aa6b5facdb0f880c3984918a75492c`
- 台帳入力 `d61356fb8fec15f5a9ef171f64ddf47c31b126ac1583f831a2719a9593e36d84`
- [証拠一覧](.local-work/p0/p1-outer297/evidence.sha256) `037edc196a0540e60e5c8810820138e8d23ef8b91f00795c2a374f97c4373e23`

<a id="p1-uses289"></a>
## P1　集約引数と反復した数値式の動的パラメーター（2026-12-28 JST）

`codex/p1-plan-470e17a` の `2372dfc` から継続した。ローカル main は `470e17a`。
検証候補 `48efc220ed29c759c2dcb8b494cf69a274674b34`（tree `04f6aea3b0d7ea1a333e5ee1a02ed3ae76d00db4`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-uses289/48efc22/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[NULLIF の暗黙比較](HANDOFF.md#p1-inner275)も再検査した。

[整数の対照](.local-work/p0/p1-uses289/48efc22/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。
`7514c59` で修正した INT（INT32）・INT64 の尺度 0 を符号・ABS・MIN・MAX と NEXT で再確認した。
§4.16.5.1 D9 と §20.21 SR2 は部分のままである。

### §20.4 SR3、§22.1 SR5、§20.9 SR6・8

同じ辞書の同名引数は縦集約の中でも同じ宣言型を使う。
[修正前](.local-work/p0/p1-aggregate281/README.md)は `RETURN $p AS v,$p+1e0 AS b,MIN($p) AS m` に
型指定も保存型もない SQL NULL を渡すと、v は FLOAT64、m は BOOL になった。
[パーサー](src/query/parse.c)は集約を読み終えた段階で引数を収集し、
直接投影がないときも二項算術に数値リテラルの相手があり、集めた手掛かりが数値だけなら
[IW006](docs/phase_2_features_ja.md) の規約で宣言を共有する。具体的な型選択はホストの規約である。

[初回候補](.local-work/p0/p1-uses285/README.md) `fcb47fa` の出現数による判定は不合格。
`NULLIF($p,99)` を含む EXISTS の反復と独立した対照で宣言が異なった。
比較だけでも推定する[試作](.local-work/p0/p1-uses286/check.log)では共有する計画の件数が変わった。
[算術に限定した試作](.local-work/p0/p1-uses287/check.log)で既存の検査を維持し、候補を更新して再ビルドした。

[回帰](test/sql/query_minimum.sql)の `parameter_aggregate_arguments` は各版 61 件。
[検査関数](test/types.c)で COUNT を含む集約引数の一次式、式全体、公開列を別々に検査した。
[旧パーサー](.local-work/p0/p1-uses283/check.log)では両版で一次式の検査が失敗した。
[観測用ビルド](.local-work/p0/p1-uses288/check.log)では各版で集約引数 22 件の漏れが解消し、
宣言の比較 780 件中 90 件が変化した。集約の対照 216 件、既存の 4,757 件は変わらなかった。
[配布物](.local-work/p0/p1-uses289/48efc22/uses289.log)でも、集約の受取型 216 通りで同名の 30 組、
算術の受取型 720 通りで直接投影の有無による 24 組の差が解消した。
[台帳差分](.local-work/p0/p1-uses289/48efc22/bookworm/delta.json)は上記 4 件の根拠と試験参照だけで、部分を維持した。

### 次の調査　§20.9 SR6・8、§20.21 SR2～3 と IW006

[入力の整列キーと NEXT の比較](.local-work/p0/p1-hidden290/README.md)各版 720 文に続き、
[集約の外側の算術](.local-work/p0/p1-hidden291/hidden.sql)を各版 432 文、受取型 1,296 通りで検査した。
[無印の 45 組](.local-work/p0/p1-hidden291/check.log)で、`RETURN $p AS v,MIN($p)+1e0 AS m` などの
v を boolean で受け取れるが、BOOL を明示した NULL では算術が `42000` になる。
`MIN($p+1e0)` では v は float8 となる。[内部の観測](.local-work/p0/p1-hidden292/check.log)で、
45 件のうち 36 件は集約と一次式が未確定、9 件は符号により集約が尺度 0 で一次式は未確定だった。
[試作](.local-work/p0/p1-hidden293/parse.diff)は二項算術の引数側でも符号、ABS、MIN・MAX をたどる。
[両版の試験](.local-work/p0/p1-hidden293/check.log)で無印 45 件と GF01 の 9 件の受取型が変わり、
別名の 36 件は公開型を変えずに内部の型が決まった。試作は候補にも合格数にも含めていない。
次は COUNT、明示 CAST、変数、異なる引数名を境界として、比較と算術での型伝播を区別する。
隠し集約の元の評価行や先行 SESSION SET の例外を含む全経路は未確定である。

### 同一候補の検証

[照合記録](.local-work/p0/p1-uses289/48efc22/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-uses289/48efc22/icu289.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-uses289/48efc22/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-uses289/48efc22/groups289.log)、[追加の数値試験](.local-work/p0/p1-uses289/48efc22/scales.log)と[丸めの対照](.local-work/p0/p1-uses289/48efc22/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-uses289/48efc22/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-uses289/48efc22/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-uses289/48efc22/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-uses289/48efc22/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-uses289/48efc22/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-uses289/48efc22/audits.log)、
[抽出した C コード](.local-work/p0/p1-uses289/48efc22/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-uses289/48efc22/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-uses289/48efc22/type289.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-uses289/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 404.6 MiB を削除した。
[削除記録](.local-work/p0/p1-uses289/48efc22/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-uses289/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 713.7 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
不合格候補の停止済みコンテナを削除し、両版の起動確認を再実行した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-uses289/storage71.sh)、[配布物](.local-work/p0/p1-uses289/supplement69.sh)、
[型比較](.local-work/p0/p1-uses289/type119.sh)、[libpq](.local-work/p0/p1-uses289/client127.sh)、
[集約の通知検査](.local-work/p0/p1-uses289/client133.sh)、[単位 AVG](.local-work/p0/p1-uses289/client135.sh)、[広い尺度](.local-work/p0/p1-uses289/client139.sh)、[集約の中間値](.local-work/p0/p1-uses289/client140.sh)、[極値と BOOL](.local-work/p0/p1-uses289/client144.sh)、[論理式と診断](.local-work/p0/p1-uses289/client147.sh)、[積と比較位置](.local-work/p0/p1-uses289/client151.sh)、[単位極値](.local-work/p0/p1-uses289/client154.sh)、[投影と変換](.local-work/p0/p1-uses289/client157.sh)、[グループ集約](.local-work/p0/p1-uses289/client159.sh)、[極値と比較相手](.local-work/p0/p1-uses289/client164.sh)、[長さと単位極値](.local-work/p0/p1-uses289/client169.sh)、[独立した算術式](.local-work/p0/p1-uses289/client174.sh)、[極値を含む比較](.local-work/p0/p1-uses289/client181.sh)、[積と集約](.local-work/p0/p1-uses289/client186.sh)、[固定の加減算](.local-work/p0/p1-uses289/client192.sh)、[格納尺度の上限](.local-work/p0/p1-uses289/client197.sh)、[参照プロパティ](.local-work/p0/p1-uses289/client201.sh)、[行数の検査](.local-work/p0/p1-uses289/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-uses289/count206.sh)、[参照の診断](.local-work/p0/p1-uses289/client214.sh)、[分離水準](.local-work/p0/p1-uses289/client218.sh)、[取引回復](.local-work/p0/p1-uses289/client222.sh)、[接続の分離](.local-work/p0/p1-uses289/client228.sh)、[参照と重複排除](.local-work/p0/p1-uses289/client233.sh)、[要求引数の型族](.local-work/p0/p1-uses289/client238.sh)、[要求引数の宣言](.local-work/p0/p1-uses289/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-uses289/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-uses289/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-uses289/client262.sh)、[符号と選択式](.local-work/p0/p1-uses289/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-uses289/client275.sh)、[集約引数の宣言](.local-work/p0/p1-uses289/client289.sh)、[補助監査](.local-work/p0/p1-uses289/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `20ad54f4459a1411f9801a38affcdc0f80cd10d808c4cb199dfadf307fef5051`
- ソースアーカイブ `833844b4c28bdb00417a9d62973613ae7d0dd000370942d8d1c944e0fb97a79c`
- 実行入力 `420a1c70a80c9b84e6dd8a55d576eb093d06ade893c92b218c555d779905bd6d`
- 台帳入力 `d62e85b08ae5d9c9a01f299aead8ad160516cc3e4ce65c67e36b7dcbb9eef07d`
- [証拠一覧](.local-work/p0/p1-uses289/evidence.sha256) `a520d90ec97e7225011be1e2664408598347a12064768406a0ac48ad647bde54`

<a id="p1-inner275"></a>
## P1　NULLIF の第1引数で符号を付けた NULL の比較（2026-12-28 JST）

`codex/p1-plan-470e17a` の `f02820b` から継続した。ローカル main は `470e17a`。
検証候補 `0cecb603fadb1c0e705a3bbd33f5ab2072a15483`（tree `8c20d76d34c6724c35e30f055194b00b6f456ef0`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-inner275/0cecb60/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[符号の外側と内側](HANDOFF.md#p1-sign270)も再検査した。

[整数の対照](.local-work/p0/p1-inner275/0cecb60/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。

### §20.7 SR1・5、§20.21 SR2～3、§21.2 SR67

`NULLIF(-NULL,$d)` の第1引数は、展開した検索 CASE の比較と ELSE に現れる。
[修正前](.local-work/p0/p1-inner272/check.log)は比較で符号と一次式の型が未確定だった。
[プランナ](src/query/plan.c)で、符号だけを経由する NULL を明示比較と同じ規約で解決する。
共有した第1引数から結果の宣言を求めるときは、その比較用の型を除く。
型を指定した引数の宣言や、二項演算の内部の別の比較は除かない。

[回帰](test/sql/query_minimum.sql)の `signed_nullif_sites` は各版 192 件。両形式の `gql.flag` に報告なし。
[検査用関数](test/types.c)で、初期整列と MATCH 後のキー、結果列、積と比較するもう一つの NULL を検査した。
尺度 2 の `$p` と尺度 4 の `$d` で `$p*NULLIF(-NULL,$d)` の比較は尺度 4、積は尺度 2 となる。
`$p*NULLIF(-$d,$f)` は比較相手の `$f` が FLOAT64 でも積の尺度は 6 となる。
[同じ回帰に修正前のプランナを使うと](.local-work/p0/p1-inner274/check.log)両版で符号の数値型検査が失敗した。

[観測用ビルド](.local-work/p0/p1-inner274/README.md)では各版 4,800 件ずつの 2 系列で比較した。
変更は各系列 320 件で、無印はそれぞれ 64 件と 320 件。すべて符号の下に裸の NULL または括弧付き NULL がある場合で、
符号と一次式が展開した比較の宣言と一致し、ELSE、公開列、フラグ、SQLSTATE、行数、非 NULL 数に差はない。
各系列 80 件の不正な CASE は構文エラーの対照である。
[配布物](.local-work/p0/p1-inner275/0cecb60/inner275.log)では回帰と[前回の追加対照](.local-work/p0/p1-return271/README.md)3,880 件を照合した。
[台帳差分](.local-work/p0/p1-inner275/0cecb60/bookworm/delta.json)は上記 5 件の根拠と試験参照のみ。部分を維持した。
`NULLIF(-NULL,$f)=1` の ELSE は依然として未確定である。§20.21 SR3 を満たす具体的な数値型や、
外側の比較が SR67 の一意の文脈型になる条件は証明していない。

### 次の調査　§20.4 SR3、§22.1 SR5 と IW006

[配布物の検査](.local-work/p0/p1-dps277/README.md)で、保存型も型タグもない SQL NULL の `$p` を
`RETURN $p+1 AS a,$p+1e0 AS b` に与えると、列 a の SQL 型は numeric になる。
`,$p AS v` を加えると a が float8 になる。各版 360 文、720 通りの出力指定で、直接投影の有無で変わる組は 24 組。
両形式で無印。投影順、空入力、未選択の枝、`$"p"` と `$P`、明示した型付き NULL を対照とした。
[宣言の観測](.local-work/p0/p1-operands276/README.md)では直接投影がないときに一次式の未確定の印が残る。
[試作](.local-work/p0/p1-numeric278/parse.diff)は複数の出現に数値型の手掛かりがある場合に
直接投影と同じ推定を適用し、24 組の差を解消した。[記録](.local-work/p0/p1-numeric278/check.log)では
引数 780 件中 42 件が変化し、既存 4,757 件と集約 216 件に差はなかった。
ただしこの試作は集約の反例を解消しない。今回の候補や合格には含めていない。

**集約引数を先に修正する。** [出現の記録](.local-work/p0/p1-uses279/README.md)では、
58 文中、集約を含む無印 22 文で、集約内部の同名引数が型の収集から漏れる。
今回の WHERE 右辺のコピーは重複しなかった。[試作でも同じ漏れ](.local-work/p0/p1-trial280/check.log)がある。
[配布物の再現 SQL](.local-work/p0/p1-aggregate281/agg.sql)は各版無印 72 件、SQL 出力指定 216 通り。
`RETURN $p AS v,$p+1e0 AS b,MIN($p) AS m` で型タグなしの NULL を指定すると、v は FLOAT64、m は BOOL。
`MAX($p+1)` では m が十進数。明示した FLOAT64 の NULL と比較すると、同名の 30 組で差があり、
別名 `$P` の 6 組は一致した。次は [パーサー](src/query/parse.c)の collect_parameter_uses と
集約の引数をたどり、宣言収集と文脈の伝播を区別して検査する。COUNT(*) に引数はない。
§20.9 SR6 の隠し集約は投影リストからは見えず、元の評価行での検査が残る。

### 同一候補の検証

[照合記録](.local-work/p0/p1-inner275/0cecb60/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-inner275/0cecb60/icu275.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-inner275/0cecb60/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-inner275/0cecb60/groups275.log)、[追加の数値試験](.local-work/p0/p1-inner275/0cecb60/scales.log)と[丸めの対照](.local-work/p0/p1-inner275/0cecb60/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-inner275/0cecb60/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-inner275/0cecb60/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-inner275/0cecb60/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-inner275/0cecb60/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-inner275/0cecb60/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-inner275/0cecb60/audits.log)、
[抽出した C コード](.local-work/p0/p1-inner275/0cecb60/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-inner275/0cecb60/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-inner275/0cecb60/type275.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-inner275/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 404.5 MiB を削除した。
[削除記録](.local-work/p0/p1-inner275/0cecb60/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-inner275/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 353.2 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
追加検証 139・169・250 は終了コード 143 で中断したため、[途中の出力](.local-work/p0/p1-interrupt275/README.md)を除き、同じ配布物で各系列を再実行した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-inner275/storage71.sh)、[配布物](.local-work/p0/p1-inner275/supplement69.sh)、
[型比較](.local-work/p0/p1-inner275/type119.sh)、[libpq](.local-work/p0/p1-inner275/client127.sh)、
[集約の通知検査](.local-work/p0/p1-inner275/client133.sh)、[単位 AVG](.local-work/p0/p1-inner275/client135.sh)、[広い尺度](.local-work/p0/p1-inner275/client139.sh)、[集約の中間値](.local-work/p0/p1-inner275/client140.sh)、[極値と BOOL](.local-work/p0/p1-inner275/client144.sh)、[論理式と診断](.local-work/p0/p1-inner275/client147.sh)、[積と比較位置](.local-work/p0/p1-inner275/client151.sh)、[単位極値](.local-work/p0/p1-inner275/client154.sh)、[投影と変換](.local-work/p0/p1-inner275/client157.sh)、[グループ集約](.local-work/p0/p1-inner275/client159.sh)、[極値と比較相手](.local-work/p0/p1-inner275/client164.sh)、[長さと単位極値](.local-work/p0/p1-inner275/client169.sh)、[独立した算術式](.local-work/p0/p1-inner275/client174.sh)、[極値を含む比較](.local-work/p0/p1-inner275/client181.sh)、[積と集約](.local-work/p0/p1-inner275/client186.sh)、[固定の加減算](.local-work/p0/p1-inner275/client192.sh)、[格納尺度の上限](.local-work/p0/p1-inner275/client197.sh)、[参照プロパティ](.local-work/p0/p1-inner275/client201.sh)、[行数の検査](.local-work/p0/p1-inner275/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-inner275/count206.sh)、[参照の診断](.local-work/p0/p1-inner275/client214.sh)、[分離水準](.local-work/p0/p1-inner275/client218.sh)、[取引回復](.local-work/p0/p1-inner275/client222.sh)、[接続の分離](.local-work/p0/p1-inner275/client228.sh)、[参照と重複排除](.local-work/p0/p1-inner275/client233.sh)、[要求引数の型族](.local-work/p0/p1-inner275/client238.sh)、[要求引数の宣言](.local-work/p0/p1-inner275/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-inner275/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-inner275/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-inner275/client262.sh)、[符号と選択式](.local-work/p0/p1-inner275/client270.sh)、[NULLIF の暗黙比較](.local-work/p0/p1-inner275/client275.sh)、[補助監査](.local-work/p0/p1-inner275/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `6ba9201b230abd36ab0c27714bf978d48b74cf7988ecd517416e13423058fcd2`
- ソースアーカイブ `6a08620e5cdf2be1b32a88b5acc8fb56378c409332ac11d52aee54dfa4acf295`
- 実行入力 `955b00324275bb8e9fe7977dcacfdfd671f4c034b97f29d2c011317a5b840a98`
- 台帳入力 `29129985a48130b6a56610ea37d8f204b7599de763bc7bd22110c6ed6e099d74`
- [証拠一覧](.local-work/p0/p1-inner275/evidence.sha256) `4e4e77d509ed1d847163a6c7aa919356776c23df3858415992006ed740b062ab`

<a id="p1-sign270"></a>
## P1　符号・ABS と選択式における未確定の型（2026-12-28 JST）

`codex/p1-plan-470e17a` の `b5eae27` から継続した。ローカル main は `470e17a`。
検証候補 `24ab39fc177642b591fd2fb2c5e74b0b2b383f9d`（tree `55c3f8637558e76d9cb43a970e6078ecc9eda37a`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-sign270/24ab39f/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[長い加減算](HANDOFF.md#p1-linked262)も再検査した。

[整数の対照](.local-work/p0/p1-sign270/24ab39f/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。

### §20.21 SR2～3、§20.7 SR1・5、§21.2 SR67 と ID085

`1 + -NULLIF(NULL,1)` で、符号には十進数、直下の一次式には未確定の印が付いていた。
[プランナ](src/query/plan.c)は、符号や ABS の入力が未確定で、算術に使う結果の枝がすべて
型なし NULL の場合に、演算用の SQL 型を GQL の宣言とみなさずに印を保つ。
`NULLIF(NULL,$d)` の暗黙の比較で得た型は結果へ渡さない。逆に `NULLIF($d,NULL)` は尺度 4 を保つ。
`INT32` の `$i` は符号の下で同じ型だが、`COALESCE(NULL,$i)` は §22.19 SR4(d) と IL011 により尺度 0 の十進数となる。
宣言が一意に決まらない場合に ID085 の既定型を適用できる範囲は未確定。GV71 を採用しないので、
未確定の印が一致しても SR3 が要求する数値型を証明したことにはならない。

[回帰](test/sql/query_minimum.sql)は各版 288 件。両形式とも無印 96 件、GF01 の ABS 192 件。
[検査用関数](test/types.c)で各段と比較の型、NULL 許容性、初期整列と MATCH 後のキーを調べた。
値は単位表の 1 行と空入力の 0 行で検査した。
[修正前](.local-work/p0/p1-factors266/check.log)からの宣言差分は、符号中心の 1,296 件中 288 件、
選択式の 1,344 件中 320 件、ABS を含む 2,816 件中 1,280 件。系列間の重複がある。
不正な CASE の 192 件は診断の対照。公開列、フラグ、SQLSTATE、行数、非 NULL 数は同じ。
[試作1](.local-work/p0/p1-factors267/check.log)と[試作2](.local-work/p0/p1-published268/check.log)は
公開列が NULL 許容 DECIMAL(131072,0) に一致するかの検査で 62 件と 10 件の差があり不採用。
[最終観測](.local-work/p0/p1-sign269/check.log)では差がなく、型付き 4,096 件も各段で一致。
[配布物](.local-work/p0/p1-sign270/24ab39f/sign270.log)で追加回帰と公開列・SQL 要求各 576 件を再検査した。
初期キーの準備を欠いた[観測器の失敗](.local-work/p0/p1-abs265/README.md)と試作は合格に数えていない。
[台帳差分](.local-work/p0/p1-sign270/24ab39f/bookworm/delta.json)は上記 5 件の根拠と試験参照のみ。判定はすべて部分。

### 補足調査と次の課題　符号を付ける位置と NULLIF

[対照](.local-work/p0/p1-sign270/sign270/solo.sql)で `RETURN -NULL AS v` は 42000、
`RETURN -NULL AS v NEXT RETURN v+1 AS v` は数値型の NULL を返した。空入力でも後者は成功し 0 行。
NEXT は GQ20、ABS は GF01 の対照である。後段が `RETURN TRUE` でも成功した。
[追加観測](.local-work/p0/p1-return271/README.md)では、文脈が決まらない無印 1,080 件は 42000、
`NULLIF(1,1)` が数値型を与える 216 件は成功した。長い WHERE と RETURN の対照 168 件も一致した。
[展開の対照](.local-work/p0/p1-return271/check.log)は両版で各系列 384 組、うち 288 組が無印。
SQL の出力型候補ごとに行数・値・診断を比べた。各系列には左右を入れ替えた比較などの対照も含む。

`NULLIF(-NULL,1)` を直接公開すると 42000、`NULLIF(-NULL,1)+1` は NULL を返す。
`COALESCE(-NULL,1)+1` は NULL 検査が独立しており 42000 になる。検索 CASE も対応する結果になった。
次は `-NULLIF(NULL,1)` との違いに着目し、最初の引数が暗黙の比較と ELSE に出現するときの
符号と一次式の宣言を別々に測る。比較相手と外側の型を変え、§20.7 SR1・§20.21 SR2～3・
§21.2 SR67 のどの文脈で型が一意に決まるかを調べる。補足調査は合格数に加えていない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-sign270/24ab39f/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-sign270/24ab39f/icu270.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-sign270/24ab39f/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-sign270/24ab39f/groups270.log)、[追加の数値試験](.local-work/p0/p1-sign270/24ab39f/scales.log)と[丸めの対照](.local-work/p0/p1-sign270/24ab39f/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-sign270/24ab39f/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-sign270/24ab39f/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-sign270/24ab39f/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-sign270/24ab39f/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-sign270/24ab39f/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-sign270/24ab39f/audits.log)、
[抽出した C コード](.local-work/p0/p1-sign270/24ab39f/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-sign270/24ab39f/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-sign270/24ab39f/type270.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-sign270/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 404.4 MiB を削除した。
[削除記録](.local-work/p0/p1-sign270/24ab39f/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-sign270/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 198.3 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-sign270/storage71.sh)、[配布物](.local-work/p0/p1-sign270/supplement69.sh)、
[型比較](.local-work/p0/p1-sign270/type119.sh)、[libpq](.local-work/p0/p1-sign270/client127.sh)、
[集約の通知検査](.local-work/p0/p1-sign270/client133.sh)、[単位 AVG](.local-work/p0/p1-sign270/client135.sh)、[広い尺度](.local-work/p0/p1-sign270/client139.sh)、[集約の中間値](.local-work/p0/p1-sign270/client140.sh)、[極値と BOOL](.local-work/p0/p1-sign270/client144.sh)、[論理式と診断](.local-work/p0/p1-sign270/client147.sh)、[積と比較位置](.local-work/p0/p1-sign270/client151.sh)、[単位極値](.local-work/p0/p1-sign270/client154.sh)、[投影と変換](.local-work/p0/p1-sign270/client157.sh)、[グループ集約](.local-work/p0/p1-sign270/client159.sh)、[極値と比較相手](.local-work/p0/p1-sign270/client164.sh)、[長さと単位極値](.local-work/p0/p1-sign270/client169.sh)、[独立した算術式](.local-work/p0/p1-sign270/client174.sh)、[極値を含む比較](.local-work/p0/p1-sign270/client181.sh)、[積と集約](.local-work/p0/p1-sign270/client186.sh)、[固定の加減算](.local-work/p0/p1-sign270/client192.sh)、[格納尺度の上限](.local-work/p0/p1-sign270/client197.sh)、[参照プロパティ](.local-work/p0/p1-sign270/client201.sh)、[行数の検査](.local-work/p0/p1-sign270/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-sign270/count206.sh)、[参照の診断](.local-work/p0/p1-sign270/client214.sh)、[分離水準](.local-work/p0/p1-sign270/client218.sh)、[取引回復](.local-work/p0/p1-sign270/client222.sh)、[接続の分離](.local-work/p0/p1-sign270/client228.sh)、[参照と重複排除](.local-work/p0/p1-sign270/client233.sh)、[要求引数の型族](.local-work/p0/p1-sign270/client238.sh)、[要求引数の宣言](.local-work/p0/p1-sign270/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-sign270/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-sign270/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-sign270/client262.sh)、[符号と選択式](.local-work/p0/p1-sign270/client270.sh)、[補助監査](.local-work/p0/p1-sign270/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `05f1c0e9ea023f52b43312dc484a234ca3bced8836ca412f38ad181e50db81c6`
- ソースアーカイブ `b1f8f97a77e0434bd965a40691ce7a8c75b1d14d42b18967e650d0320fc661e5`
- 実行入力 `17dfa8e03a714db7e4073a3d092aa54b47cbce29756ee6e954fd57f35397b4d9`
- 台帳入力 `b6ef1513dbd7a4f707934bea7b2f2bf8cd5198628dca8047a9bdfb2513e91069`
- [証拠一覧](.local-work/p0/p1-sign270/evidence.sha256) `263c70e307e9d3860aec7720fe70c0dc4af51ca073e667b9c07a2d8276c89211`

<a id="p1-linked262"></a>
## P1　長い加減算で復元した積の宣言と EXISTS の共有（2026-12-28 JST）

`codex/p1-plan-470e17a` の `d692180` から継続した。ローカル main は `470e17a`。
検証候補 `5684222bbc63299dad67200ae2f87b557ba72664`（tree `650ee2f48375bc5e790148f5f4fb57e54135403c`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-linked262/5684222/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[閉じた部分式](HANDOFF.md#p1-static256)も再検査した。

[整数の対照](.local-work/p0/p1-linked262/5684222/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。

### §20.21 SR1～2、§4.16.5.1 D9、§21.2 SR67

`(n.x/2)+1*NULL` に `+1` を 251 回足すと十進成分の尺度は 1000 だが、252 回で未確定になっていた。
[パーサー](src/query/parse.c)は長い加減算を圧縮する際、異なる項を内部の加算でつなぎ、
積を再構築する。この積には演算子位置がない。[プランナ](src/query/plan.c)は元の乗除の項を
内部の加算と区別し、演算子や引数が固定され、単独で正確数と決まるときに結果の宣言尺度を使う。
裸の NULL を別に足した場合や `NULL*NULL` は引き続き保留した。

[回帰](test/sql/query_minimum.sql)の `captured_term_scales` は 120 件。空入力と値が NULL の場合について、
符号、括弧、項の反復を比較した。尺度 1001 の型付き NULL を `$p` とすると、`1/2*$p` の尺度は 2001、
`1*$p/2` は 1000 である。3 因子の反復では 84 回と 85 回を対照にした。
`captured_term_peers` の 24 件では、[検査用関数](test/types.c)が WHERE の元の算術式を計画の前後で照合した。
180 個の WHEN の先頭 2 個が同じ実行単位に入り、うち 6 件で演算プログラムが出現ごとに切り替わる。
幅 124 と 125 を対照に、演算子・整数・NULL の違いが判定結果に反映されることを逆順でも確認した。
[観測用ビルド](.local-work/p0/p1-program260/README.md)で、以前の 2 個の WHEN ではこの共有が起こらないことも確かめた。

[両版の配布物](.local-work/p0/p1-linked262/5684222/linked262.log)で
[前回の 880 件](.local-work/p0/p1-term257/README.md)中 76 件が未確定から尺度 1000 に変わった。
いずれも両形式のフラグなし。記録した値と SQLSTATE は同一。
[反復 240 件と長い CASE 56 件](.local-work/p0/p1-linked261/README.md)、短い CASE 252 件も照合した。
[台帳差分](.local-work/p0/p1-linked262/5684222/bookworm/delta.json)は上記 4 件の根拠と試験参照のみで、すべて部分判定を維持した。

### 次の調査　§20.21 SR2～3、§20.7 SR1・5、§21.2 SR67 と ID085

[宣言型の観測](.local-work/p0/p1-sign263/README.md)で、`1 + -NULLIF(NULL,1)` を含む各版 1,296 件中
288 件（両形式のフラグなし 192 件）に符号と直下の一次式の不一致があった。符号は十進数、一次式は未確定。
型付き NULL を比較相手だけに置いた場合などの追加 1,344 件でも 320 件（すべて無印）に差があった。
不正な CASE の 192 件は診断の対照。単位表では初期整列キーをまだ検査していない。
[試作](.local-work/p0/p1-sign264/plan.diff)は未確定の印を符号にも保持し、両系列で不一致を解消したが、
一次式に必要な具体的な数値宣言を与えていない。GV71 を採用しないため、この印を数値型とみなせない。
次は初期 ORDER BY と MATCH 後のキー、ABS を挟む式、同じ NULL が結果と比較に現れる場合を分け、
型が一意に決まる文脈と既定型になる条件を再検査する。試作は今回の候補にも合格判定にも含めていない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-linked262/5684222/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-linked262/5684222/icu262.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-linked262/5684222/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-linked262/5684222/groups262.log)、[追加の数値試験](.local-work/p0/p1-linked262/5684222/scales.log)と[丸めの対照](.local-work/p0/p1-linked262/5684222/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-linked262/5684222/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-linked262/5684222/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-linked262/5684222/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-linked262/5684222/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-linked262/5684222/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-linked262/5684222/audits.log)、
[抽出した C コード](.local-work/p0/p1-linked262/5684222/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-linked262/5684222/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-linked262/5684222/type262.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-linked262/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 404.2 MiB を削除した。
[削除記録](.local-work/p0/p1-linked262/5684222/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-linked262/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 176.3 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-linked262/storage71.sh)、[配布物](.local-work/p0/p1-linked262/supplement69.sh)、
[型比較](.local-work/p0/p1-linked262/type119.sh)、[libpq](.local-work/p0/p1-linked262/client127.sh)、
[集約の通知検査](.local-work/p0/p1-linked262/client133.sh)、[単位 AVG](.local-work/p0/p1-linked262/client135.sh)、[広い尺度](.local-work/p0/p1-linked262/client139.sh)、[集約の中間値](.local-work/p0/p1-linked262/client140.sh)、[極値と BOOL](.local-work/p0/p1-linked262/client144.sh)、[論理式と診断](.local-work/p0/p1-linked262/client147.sh)、[積と比較位置](.local-work/p0/p1-linked262/client151.sh)、[単位極値](.local-work/p0/p1-linked262/client154.sh)、[投影と変換](.local-work/p0/p1-linked262/client157.sh)、[グループ集約](.local-work/p0/p1-linked262/client159.sh)、[極値と比較相手](.local-work/p0/p1-linked262/client164.sh)、[長さと単位極値](.local-work/p0/p1-linked262/client169.sh)、[独立した算術式](.local-work/p0/p1-linked262/client174.sh)、[極値を含む比較](.local-work/p0/p1-linked262/client181.sh)、[積と集約](.local-work/p0/p1-linked262/client186.sh)、[固定の加減算](.local-work/p0/p1-linked262/client192.sh)、[格納尺度の上限](.local-work/p0/p1-linked262/client197.sh)、[参照プロパティ](.local-work/p0/p1-linked262/client201.sh)、[行数の検査](.local-work/p0/p1-linked262/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-linked262/count206.sh)、[参照の診断](.local-work/p0/p1-linked262/client214.sh)、[分離水準](.local-work/p0/p1-linked262/client218.sh)、[取引回復](.local-work/p0/p1-linked262/client222.sh)、[接続の分離](.local-work/p0/p1-linked262/client228.sh)、[参照と重複排除](.local-work/p0/p1-linked262/client233.sh)、[要求引数の型族](.local-work/p0/p1-linked262/client238.sh)、[要求引数の宣言](.local-work/p0/p1-linked262/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-linked262/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-linked262/client256.sh)、[加減算の積と計画共有](.local-work/p0/p1-linked262/client262.sh)、[補助監査](.local-work/p0/p1-linked262/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `df223f282b3daf6ac846a2354f4bcdc2ab6fcda120d38491feb2402a1b882311`
- ソースアーカイブ `cbfac5a4e791b9564de95a25ecdd18f613b0b10c082bf9aa1f00ffb8544760f5`
- 実行入力 `ecd5e1b4235309161b1369687444e1e63d3cbdc8577ef6552419375c8ab1ef7e`
- 台帳入力 `a455a7efcbd1d51ee2563eb1f892b281b34b4c07f3a52b68c93d58eeea74677d`
- [証拠一覧](.local-work/p0/p1-linked262/evidence.sha256) `b520b73f1960503ec97aad455871033a0131554f6aaa956e30be10b228b75d56`

<a id="p1-static256"></a>
## P1　開放属性の商と独立に型が決まる部分式（2026-12-28 JST）

`codex/p1-plan-470e17a` の `c199ef7` から継続した。ローカル main は `470e17a`。
検証候補 `dde6af134f597f32799b0ba21a18a15ecc12644c`（tree `554aced64b74c7ca4825ef77110ca506dc521c4c`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-static256/dde6af1/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[極値を含む比較](HANDOFF.md#p1-extreme250)も再検査した。

[整数の対照](.local-work/p0/p1-static256/dde6af1/integer-casts.log)は各版で値 256 件、
範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。§4.16.5.1 D8 は合格を維持した。

### §4.16.5.1 D9、§20.21 SR1～2、§21.2 SR67

`(n.x/2)+(1+NULL)` は、結果が NULL のときでも十進成分の宣言尺度を 1000 と決定できる。
商は尺度 1000、受理した右辺の結果は尺度 0。加減算では最大値、乗算では和を取る。
[プランナ](src/query/plan.c)は、演算子や引数が出現ごとに変わらず単独で数値と決まる
部分式の宣言を使う。長い加算を表すために内部で作った加算には型の根拠を与えない。
`(n.x/2)+NULL`、`(n.x/2)+(NULL+NULL)` は保留した。

[回帰](test/sql/query_minimum.sql)の `closed_operand_scales` は 88 件（両形式のフラグなし 36 件）。
直接式と NEXT、空入力、符号、ABS、型付き NULL、254～256 回の反復で
公開列と投影列の精度・尺度・未確定の区別、結果行数と値を検査した。
[両版の配布物](.local-work/p0/p1-static256/dde6af1/static256.log)を
[観察用ビルド](.local-work/p0/p1-static255/README.md)と照合した。
前候補から宣言が変わったのは各版で短い式 1,440 件中 360 件（無印 96 件）、反復を含む
396 件中 160 件（無印 62 件）。系列間には重複がある。加算の対照 288 件も一致した。
54000 の 8 件と 42000 の 6 件は診断の対照。成功件数に含めない。
[台帳の差分](.local-work/p0/p1-static256/dde6af1/bookworm/delta.json)は上記 4 件の根拠と試験参照のみで、いずれも部分を維持した。

### 次の調査　圧縮した加減算での積の宣言

[両版の配布物](.local-work/p0/p1-term257/README.md)で、`(n.x/2)+1*NULL` に `+1` を
251 回足すと尺度 1000、252 回では未確定になる。括弧で積を囲むと 1000 を保つ。
[パーサー](src/query/parse.c)は長い加減算を圧縮する際、積の演算子位置を保持しない。
[試作](.local-work/p0/p1-term258/plan.diff)は元の積と内部の加算を区別した。
各版 880 件中 76 件の宣言が修正され、[反復 240 件と回帰案 84 件](.local-work/p0/p1-term258/README.md)も通過。
[二つの EXISTS の対照](.local-work/p0/p1-shared259/README.md)は各版 WHERE 126 件と FILTER 126 件で
期待値が一致した。SQL の戻り型を int とした初回の 42804 は除外した。計画を実際に共有したかは未確認。
次は試作と [回帰案](.local-work/p0/p1-term258/products.sql)をレビューし、共有プログラムを対照に検証する。
NEXT 経由の NULL だけの算術、候補ごとに尺度が異なる開放属性、要求引数の文脈型は未確定。
試作はこの候補と合格判定に含めていない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-static256/dde6af1/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-static256/dde6af1/icu256.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-static256/dde6af1/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-static256/dde6af1/groups256.log)、[追加の数値試験](.local-work/p0/p1-static256/dde6af1/scales.log)と[丸めの対照](.local-work/p0/p1-static256/dde6af1/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-static256/dde6af1/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-static256/dde6af1/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-static256/dde6af1/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-static256/dde6af1/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-static256/dde6af1/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-static256/dde6af1/audits.log)、
[抽出した C コード](.local-work/p0/p1-static256/dde6af1/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-static256/dde6af1/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-static256/dde6af1/type256.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-static256/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 404.1 MiB を削除した。
[削除記録](.local-work/p0/p1-static256/dde6af1/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-static256/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 308.3 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
各版 7,148 件を照合した。終了処理の前に
[内部キー](.local-work/p0/p1-static256/storage71.sh)、[配布物](.local-work/p0/p1-static256/supplement69.sh)、
[型比較](.local-work/p0/p1-static256/type119.sh)、[libpq](.local-work/p0/p1-static256/client127.sh)、
[集約の通知検査](.local-work/p0/p1-static256/client133.sh)、[単位 AVG](.local-work/p0/p1-static256/client135.sh)、[広い尺度](.local-work/p0/p1-static256/client139.sh)、[集約の中間値](.local-work/p0/p1-static256/client140.sh)、[極値と BOOL](.local-work/p0/p1-static256/client144.sh)、[論理式と診断](.local-work/p0/p1-static256/client147.sh)、[積と比較位置](.local-work/p0/p1-static256/client151.sh)、[単位極値](.local-work/p0/p1-static256/client154.sh)、[投影と変換](.local-work/p0/p1-static256/client157.sh)、[グループ集約](.local-work/p0/p1-static256/client159.sh)、[極値と比較相手](.local-work/p0/p1-static256/client164.sh)、[長さと単位極値](.local-work/p0/p1-static256/client169.sh)、[独立した算術式](.local-work/p0/p1-static256/client174.sh)、[極値を含む比較](.local-work/p0/p1-static256/client181.sh)、[積と集約](.local-work/p0/p1-static256/client186.sh)、[固定の加減算](.local-work/p0/p1-static256/client192.sh)、[格納尺度の上限](.local-work/p0/p1-static256/client197.sh)、[参照プロパティ](.local-work/p0/p1-static256/client201.sh)、[行数の検査](.local-work/p0/p1-static256/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-static256/count206.sh)、[参照の診断](.local-work/p0/p1-static256/client214.sh)、[分離水準](.local-work/p0/p1-static256/client218.sh)、[取引回復](.local-work/p0/p1-static256/client222.sh)、[接続の分離](.local-work/p0/p1-static256/client228.sh)、[参照と重複排除](.local-work/p0/p1-static256/client233.sh)、[要求引数の型族](.local-work/p0/p1-static256/client238.sh)、[要求引数の宣言](.local-work/p0/p1-static256/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-static256/client250.sh)、[閉じた部分式と尺度](.local-work/p0/p1-static256/client256.sh)、[補助監査](.local-work/p0/p1-static256/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `ef487f238064f165289608c3f83102599567a6e6773235cd216e20dbcdba36cd`
- ソースアーカイブ `99667e1b870894322debdd82bb32022faef8e588ba30c0290a392635b8f7dd7c`
- 実行入力 `d5a0d12168913334557ed3011d2eb35e444030a6931ac9f16d2e8b8a64a1b9eb`
- 台帳入力 `8929f194852e906a3cf92079075b1ce7b60f8844e5439977f4ae4fc1172fd819`
- [証拠一覧](.local-work/p0/p1-static256/evidence.sha256) `f30d0d3b2bbdcc189f40b7628f867b31bc741c5551412582efe4215d7e3eea06`

<a id="p1-extreme250"></a>
## P1　数値リテラルの極値と直接投影の要求引数（2026-12-28 JST）

`codex/p1-plan-470e17a` の `d77228f` から継続した。ローカル main は `470e17a`。
検証候補 `b90cb490a43e4d9cfed609f90340b9e66fa7c9b5`（tree `ed1fe245b30979ec5ee3afa075e7cee4f2cb1ab5`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-extreme250/b90cb49/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[直接投影](HANDOFF.md#p1-projection245)も再検査した。
[両版の整数 CAST の照合](.local-work/p0/p1-extreme250/b90cb49/integer-casts.log)は
各版で値 256 件、範囲外の診断 136 件、直接式と NEXT の比較 120 組が一致した。
§4.16.5.1 D8 は合格を維持し、D9 と §20.21 SR2 は部分を維持した。

### §20.9 SR8、§20.21 SR2、§20.22 SR4、§22.13 と IW006

`RETURN MIN(1)=$p AS b,$p AS v` に型指定のない SQL NULL を渡すと、数値と比較しても
v が BOOL になっていた。縦集約の MIN・MAX、単項符号、ABS は数値の引数の宣言型を維持する。
[パーサー](src/query/parse.c)ではこれらの演算だけをたどり、終端の数値リテラルを比較相手として扱う。
[IW006](docs/phase_2_features_ja.md) に従い、未指定の SQL NULL に NULL 許容の宣言を一つ与える。
§14.11 GR3 により GROUP BY なしの単位表は 1 行、空 MATCH は 0 行。
明示 GROUP BY () と集約外の引数を併記する場合の扱いは未確定。

[テスト用関数](test/types.c)は数値名を読む前に型族を検査する。非数値で名前が NULL のときも
接続を失わず診断できることを[回帰](test/sql/query_minimum.sql)に追加した。
[配布物での照合](.local-work/p0/p1-extreme250/b90cb49/extreme250.log)は各版 192 件の内部宣言を
両方の検査順で確認し、さらに整数 CAST、NEXT、NULL、型付き引数を含む 1,648 件と回帰を再検査した。
[前回の観察](.local-work/p0/p1-extreme247/README.md)と比較して BOOL から数値型になったのは
各版 60 件で、このうち 24 件は両形式のフラグなし。検査順を変えた分を重複して加算していない。
以前の算術試験の 96 件は同じ検査式が 1 行移動したことを確認して照合した。
[台帳の差分](.local-work/p0/p1-extreme250/b90cb49/bookworm/delta.json)は §20.4 SR3、§20.9 SR8、
§20.21 SR2、§22.1 SR5 の根拠と試験参照のみ。4 件とも部分を維持した。

### 次の調査　§4.16.5.1 D9、§20.21 SR1～2、§21.2 SR67

[観察用ビルド](.local-work/p0/p1-deferred251/README.md)で各版 1,440 件を測定した。
`(n.x/2)+(1+NULL)` は十進成分の尺度が未確定になり、尺度 0 の型付き NULL を使うと 1000 になる。
`1+NULL` 自体は尺度 0。正確数どうしの加算では尺度の最大値、積では和を取る。
一方で、`n.x*$p` のような式では正確数の候補ごとの尺度が異なる。格納値の上限 16383 と、
計算結果の上限 16387 や 32766、選択された実値の尺度を区別する。

[短い式の試作](.local-work/p0/p1-deferred252/README.md)で 1,440 件中 360 件（無印 96 件）の
宣言が尺度 1000 に変化した。記録した値と SQLSTATE、フラグ、警告 624 件は不変。
[長さの対照](.local-work/p0/p1-replay253/README.md)各版 396 件では短い式 96 件が変化し、
[長い式の試作](.local-work/p0/p1-replay254/plan.diff)でさらに 64 件（無印 32 件）が変化した。
8 件の 54000 と 6 件の 42000 を実行成功に含めていない。
次は、独立に正確数と決まる部分式を共有プログラムと区別し、254～256 回の反復、
両側の NULL、型付き NULL、直接式と NEXT、空入力を回帰で照合する。
裸の NULL を外側の演算に直接使う場合、NULL のみの式、別名経由と開放属性の CAST からの
要求引数の型推論は未確定。試作は Git の候補に含めず、規則の合格には算入していない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-extreme250/b90cb49/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-extreme250/b90cb49/icu250.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-extreme250/b90cb49/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-extreme250/b90cb49/groups250.log)、[追加の数値試験](.local-work/p0/p1-extreme250/b90cb49/scales.log)と[丸めの対照](.local-work/p0/p1-extreme250/b90cb49/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-extreme250/b90cb49/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-extreme250/b90cb49/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-extreme250/b90cb49/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-extreme250/b90cb49/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-extreme250/b90cb49/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-extreme250/b90cb49/audits.log)、
[抽出した C コード](.local-work/p0/p1-extreme250/b90cb49/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-extreme250/b90cb49/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-extreme250/b90cb49/type250.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-extreme250/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 404.1 MiB を削除した。
[削除記録](.local-work/p0/p1-extreme250/b90cb49/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-extreme250/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 264.2 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
今回は出力ファイル名を修正後、各版 7,148 件を照合して終了処理を再実行した。終了処理の前に
[内部キー](.local-work/p0/p1-extreme250/storage71.sh)、[配布物](.local-work/p0/p1-extreme250/supplement69.sh)、
[型比較](.local-work/p0/p1-extreme250/type119.sh)、[libpq](.local-work/p0/p1-extreme250/client127.sh)、
[集約の通知検査](.local-work/p0/p1-extreme250/client133.sh)、[単位 AVG](.local-work/p0/p1-extreme250/client135.sh)、[広い尺度](.local-work/p0/p1-extreme250/client139.sh)、[集約の中間値](.local-work/p0/p1-extreme250/client140.sh)、[極値と BOOL](.local-work/p0/p1-extreme250/client144.sh)、[論理式と診断](.local-work/p0/p1-extreme250/client147.sh)、[積と比較位置](.local-work/p0/p1-extreme250/client151.sh)、[単位極値](.local-work/p0/p1-extreme250/client154.sh)、[投影と変換](.local-work/p0/p1-extreme250/client157.sh)、[グループ集約](.local-work/p0/p1-extreme250/client159.sh)、[極値と比較相手](.local-work/p0/p1-extreme250/client164.sh)、[長さと単位極値](.local-work/p0/p1-extreme250/client169.sh)、[独立した算術式](.local-work/p0/p1-extreme250/client174.sh)、[極値を含む比較](.local-work/p0/p1-extreme250/client181.sh)、[積と集約](.local-work/p0/p1-extreme250/client186.sh)、[固定の加減算](.local-work/p0/p1-extreme250/client192.sh)、[格納尺度の上限](.local-work/p0/p1-extreme250/client197.sh)、[参照プロパティ](.local-work/p0/p1-extreme250/client201.sh)、[行数の検査](.local-work/p0/p1-extreme250/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-extreme250/count206.sh)、[参照の診断](.local-work/p0/p1-extreme250/client214.sh)、[分離水準](.local-work/p0/p1-extreme250/client218.sh)、[取引回復](.local-work/p0/p1-extreme250/client222.sh)、[接続の分離](.local-work/p0/p1-extreme250/client228.sh)、[参照と重複排除](.local-work/p0/p1-extreme250/client233.sh)、[要求引数の型族](.local-work/p0/p1-extreme250/client238.sh)、[要求引数の宣言](.local-work/p0/p1-extreme250/client245.sh)、[数値の極値と要求引数](.local-work/p0/p1-extreme250/client250.sh)、[補助監査](.local-work/p0/p1-extreme250/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `80affe50d954ad672aa9c3f708ce3003ae1e558a6e4f34eccad847336f363e57`
- ソースアーカイブ `b0839f5691cbbb55f47ceb75612a158088444b01e693ea7ce4a45bacadcd0ce4`
- 実行入力 `e784cc9e3fdea9a9c2fc7361eee275fe40952cbe06bf9d6cff5336d0bd19fbbe`
- 台帳入力 `48ae3bcbe85f12dede53f17eb34a2ce5315070f6d20ebc3babb43f8d01cff39c`
- [証拠一覧](.local-work/p0/p1-extreme250/evidence.sha256) `eebe73483e8c112564c902c3a8dce306ce7522047260b6a728f8e30ebd051c57`

<a id="p1-projection245"></a>
## P1　型指定のない SQL NULL を比較と直接投影で共有する場合（2026-12-28 JST）

`codex/p1-plan-470e17a` の `8423d33` から継続した。ローカル main は `470e17a`。
検証候補 `619be4501d2d44f820de9e585247cebda0271319`（tree `ba763700a6d7c86a55f28931a185cae4b4cfed78`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-projection245/619be45/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[型族の競合](HANDOFF.md#p1-null238)も再検査した。

### §14.11 SR11～12、§20.4 SR3、§22.1 SR5 と IW006

`RETURN $p AS v,$p=1 AS b` で、型タグも保存済み宣言もない SQL NULL を渡すと、
比較に数値型が必要でも v は BOOL になっていた。§3.2.13 の同名の要求引数は一つのパラメーター値型を持つ。
[パーサー](src/query/parse.c)で辞書の同一項目を直接使う箇所を集め、投影の順序、到達する行と
SQL の受取型に左右されずに計画前に宣言を決める。別名だけを後段で使う場合は入力に逆伝播させない。
[IW006](docs/phase_2_features_ja.md) で、直接の数値リテラルが正確数なら最大の尺度、
近似数を含めば FLOAT64 とした。文字列・真偽値の直接使用と型族の競合も検査する。
§21.2 SR67 と ID085 の NULL リテラルの処理は変更していない。

[回帰](test/sql/query_minimum.sql)はプランナーの宣言型・NULL 許容性と SQL の結果を照合する。
正常 198 件、別名経由の不一致 18 件に加え、符号、十進の末尾ゼロ、混合数値、
単純 CASE、WHERE、終端 ORDER BY、子の EXISTS、NEXT、空入力、競合など 23 件を追加した。
[配布物での検査](.local-work/p0/p1-projection245/619be45/projection245.log)は各版 4,757 件と回帰の再実行。
[1,440 件の対照](.local-work/p0/p1-pvt239/README.md)から変わった受取型判定は 72 件。
[追加の比較](.local-work/p0/p1-projection244/README.md)は 496 件、既存の 2,821 件は不変だった。
最初の試作で NULLS の監査対象を分断したため、型収集の位置を変更した。
`71fa0be` は[一時関数の依存](.local-work/p0/p1-projection243/71fa0be/failure.log)で拡張の削除に失敗。
一時関数を回帰内で削除する `619be45` で全試験を再実行し、中断分は合算していない。
[台帳の差分](.local-work/p0/p1-projection245/619be45/bookworm/delta.json)は §14.11 SR11、
§20.4 SR3、§22.1 SR5 の根拠と試験参照のみ。3 件とも部分を維持した。
[算術試験の診断比較](.local-work/p0/p1-projection245/verify186.py)では、検査関数の追加で
同じ検査式の行番号が 15800 から 15833 に移動した。各版の 96 件で式と行番号の移動を確認し、
その行番号だけを揃えて従来の結果と照合した。

### 次の調査

[両版の配布物での追加観察](.local-work/p0/p1-int246/README.md)は各版 1,152 件。
開放属性の INT・INT64 への CAST は、直接、NEXT、符号、ABS、MIN、MAX の 128 通りで
尺度 0 と NULL 許容の宣言を保った。ただしその式と比較した未指定の $p を同時に返すと BOOL が残る。
`RETURN MIN(1)=$p AS b,$p AS v` など MIN(1)、MAX(1)、MIN(-1) の単位表と空 MATCH 計 6 件は
両形式のフラグがない。§20.9 SR8、§20.21 SR2、§20.22 SR4 と §22.13 を照合する。
GROUP BY のない入力行ごとの集約と、明示 GROUP BY () を区別する。
[リテラルだけをたどる試作](.local-work/p0/p1-extreme247/README.md)で各版 192 件中 60 件の内部宣言が
変化し、無印 24 件を含む。開放属性の CAST や別名の推論は未解決。
数値型を先に期待するテスト関数で非数値の名前を参照すると、一時クラスタの接続が失われた。
[テスト関数の修正案](.local-work/p0/p1-guard248/README.md)で型族を先に確認し、
両版で 192 件ずつ両順の測定が一致した。この修正を先に取り込み、数値以外を対照に追加する。
試作と追加観察はいずれも合格に算入していない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-projection245/619be45/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-projection245/619be45/icu245.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-projection245/619be45/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-projection245/619be45/groups245.log)、[追加の数値試験](.local-work/p0/p1-projection245/619be45/scales.log)と[丸めの対照](.local-work/p0/p1-projection245/619be45/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-projection245/619be45/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-projection245/619be45/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-projection245/619be45/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-projection245/619be45/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-projection245/619be45/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-projection245/619be45/audits.log)、
[抽出した C コード](.local-work/p0/p1-projection245/619be45/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-projection245/619be45/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-projection245/619be45/type245.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-projection245/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 404.0 MiB を削除した。
[削除記録](.local-work/p0/p1-projection245/619be45/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-projection245/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 993.7 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
今回は出力ファイル名を修正後、各版 7,148 件を照合して終了処理を再実行した。終了処理の前に
[内部キー](.local-work/p0/p1-projection245/storage71.sh)、[配布物](.local-work/p0/p1-projection245/supplement69.sh)、
[型比較](.local-work/p0/p1-projection245/type119.sh)、[libpq](.local-work/p0/p1-projection245/client127.sh)、
[集約の通知検査](.local-work/p0/p1-projection245/client133.sh)、[単位 AVG](.local-work/p0/p1-projection245/client135.sh)、[広い尺度](.local-work/p0/p1-projection245/client139.sh)、[集約の中間値](.local-work/p0/p1-projection245/client140.sh)、[極値と BOOL](.local-work/p0/p1-projection245/client144.sh)、[論理式と診断](.local-work/p0/p1-projection245/client147.sh)、[積と比較位置](.local-work/p0/p1-projection245/client151.sh)、[単位極値](.local-work/p0/p1-projection245/client154.sh)、[投影と変換](.local-work/p0/p1-projection245/client157.sh)、[グループ集約](.local-work/p0/p1-projection245/client159.sh)、[極値と比較相手](.local-work/p0/p1-projection245/client164.sh)、[長さと単位極値](.local-work/p0/p1-projection245/client169.sh)、[独立した算術式](.local-work/p0/p1-projection245/client174.sh)、[極値を含む比較](.local-work/p0/p1-projection245/client181.sh)、[積と集約](.local-work/p0/p1-projection245/client186.sh)、[固定の加減算](.local-work/p0/p1-projection245/client192.sh)、[格納尺度の上限](.local-work/p0/p1-projection245/client197.sh)、[参照プロパティ](.local-work/p0/p1-projection245/client201.sh)、[行数の検査](.local-work/p0/p1-projection245/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-projection245/count206.sh)、[参照の診断](.local-work/p0/p1-projection245/client214.sh)、[分離水準](.local-work/p0/p1-projection245/client218.sh)、[取引回復](.local-work/p0/p1-projection245/client222.sh)、[接続の分離](.local-work/p0/p1-projection245/client228.sh)、[参照と重複排除](.local-work/p0/p1-projection245/client233.sh)、[要求引数の型族](.local-work/p0/p1-projection245/client238.sh)、[要求引数の宣言](.local-work/p0/p1-projection245/client245.sh)、[補助監査](.local-work/p0/p1-projection245/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `614ef05f5a0ddd3dedd06878170ef75ea8d65f0cdc19e9890e9877188cdc3a0c`
- ソースアーカイブ `cff0649273b3dd5edce04cb3a653b911a32e2542755e3b45155cfe03631e97ce`
- 実行入力 `69f1a011f01ddedfaf331e0c8960f93fdb1dbb6c1da57b27e042945ee6d84a59`
- 台帳入力 `ea3b2fd6793f065bdf3febc917ba51e167025e1664b0baff8f2d4048246ead77`
- [証拠一覧](.local-work/p0/p1-projection245/evidence.sha256) `56982851bad866c13129465dc7570219b9a26a891cec7eaa1af8f9c7129e941f`

<a id="p1-null238"></a>
## P1　同一要求で型指定のない SQL NULL を複数回使う場合（2026-12-28 JST）

`codex/p1-plan-470e17a` の `4bcd49e` から継続した。ローカル main は `470e17a`。
検証候補 `ba9e8813cc031b2e8f93b59740956c2c7a0ff431`（tree `b571a9468d8c61dd41cf7f43f04f3a08b145a6f2`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-null238/ba9e881/open.csv)を参照。
[整数 CAST](HANDOFF.md#p1-int78)と[参照の重複排除](HANDOFF.md#p1-ref233)も再検査した。

### §3.2.13、§20.4 SR3、§22.1 SR5、IW006

同じ辞書エントリを使う各出現には一つのパラメーター値型が必要。
[IW006](docs/phase_2_features_ja.md) は型タグ・保存済みの宣言ともにない SQL NULL の直接使用で
必要な型族が両立しなければ 42000 とする。§21.2 SR67 と ID085 の NULL リテラルとは区別する。

[要求辞書](src/query/execute.c)で未指定の NULL ごとに型族の集合を共有し、
[プランナー](src/query/plan.c)で各使用箇所が許す型族の共通部分を取る。
§20.21、§20.26、§20.28 に従い、符号や積では期間型、二項の加減では日時型の可能性も残す。
IS NULL は制約を加えない。型付き NULL と保存済みの宣言の既存検査を維持した。

[回帰](test/sql/query_minimum.sql)は正常 551 件と競合 926 件。空入力、未評価枝、子の EXISTS、
大小文字の異なる名前、引用した同名、単純 CASE、WHERE、NEXT と符号を含む。
[配布物での追試](.local-work/p0/p1-null238/ba9e881/null238.log)は各版 1,949 件と回帰の再実行。
[従来の 1,225 件](.local-work/p0/p1-null237/README.md)のうち型族の競合 120 件だけが 42000 に変わった。
このうち 80 件は両形式のフラグがない。拡張対照 500 件と保存宣言の対照 224 件を確認。
[以前の要求辞書試験](.local-work/p0/p1-null238/ba9e881/saved-overrides.log)では前回から各版 872 件中 8 件だけが変化した。
[台帳の差分](.local-work/p0/p1-null238/ba9e881/bookworm/delta.json)は 2 規則の根拠と試験。どちらも部分を維持した。

### 次の調査

`RETURN $p AS v,$p=1 AS b` は、未指定の SQL NULL で v が BOOL NULL 許容のままになる。
[SQL 受取型](.local-work/p0/p1-pvt239/README.md)を各版 1,440 件、
[内部の宣言型](.local-work/p0/p1-decl240/README.md)を観察用関数を加えた別ビルドで各版 600 件調べた。
後者では 24 件が無印で、文字列・数値の文脈と BOOL の出力宣言が一致しない。台帳には未算入。
§14.11 SR11～12 と §20.4 SR3、§22.1 SR5 を照合し、同じ名前を直接使う場合に
公開前に一つの宣言を決定する。型タグ付きと同じ宣言・値になるか、空入力、投影の前後、NEXT で確認する。
別名だけを後から使う場合と、別の出現がある場合を区別する。数値の精度・尺度は IW006 の選択を明記し、
SQL の受取型や最初の出現だけから決定しない。
[計画前に宣言を決める試作](.local-work/p0/p1-pvt241/README.md)は各版で内部宣言 54 件、
受取型の検査 72 件が変化し、既存の型付き対照は不変。十進数は相手の尺度、近似数は FLOAT64
とした実験。SQL の複数実行を避ける。直接出力に限定した試作なので正式適用や合格への算入はしない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null238/ba9e881/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null238/ba9e881/icu238.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null238/ba9e881/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-null238/ba9e881/groups238.log)、[追加の数値試験](.local-work/p0/p1-null238/ba9e881/scales.log)と[丸めの対照](.local-work/p0/p1-null238/ba9e881/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null238/ba9e881/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null238/ba9e881/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-null238/ba9e881/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-null238/ba9e881/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null238/ba9e881/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-null238/ba9e881/audits.log)、
[抽出した C コード](.local-work/p0/p1-null238/ba9e881/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null238/ba9e881/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-null238/ba9e881/type238.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null238/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 403.8 MiB を削除した。
[削除記録](.local-work/p0/p1-null238/ba9e881/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-null238/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 87.8 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。libpq の出力先は候補ディレクトリ内の `wire127.log`。
今回は出力ファイル名を修正後、各版 7,148 件を照合して終了処理を再実行した。終了処理の前に
[内部キー](.local-work/p0/p1-null238/storage71.sh)、[配布物](.local-work/p0/p1-null238/supplement69.sh)、
[型比較](.local-work/p0/p1-null238/type119.sh)、[libpq](.local-work/p0/p1-null238/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null238/client133.sh)、[単位 AVG](.local-work/p0/p1-null238/client135.sh)、[広い尺度](.local-work/p0/p1-null238/client139.sh)、[集約の中間値](.local-work/p0/p1-null238/client140.sh)、[極値と BOOL](.local-work/p0/p1-null238/client144.sh)、[論理式と診断](.local-work/p0/p1-null238/client147.sh)、[積と比較位置](.local-work/p0/p1-null238/client151.sh)、[単位極値](.local-work/p0/p1-null238/client154.sh)、[投影と変換](.local-work/p0/p1-null238/client157.sh)、[グループ集約](.local-work/p0/p1-null238/client159.sh)、[極値と比較相手](.local-work/p0/p1-null238/client164.sh)、[長さと単位極値](.local-work/p0/p1-null238/client169.sh)、[独立した算術式](.local-work/p0/p1-null238/client174.sh)、[極値を含む比較](.local-work/p0/p1-null238/client181.sh)、[積と集約](.local-work/p0/p1-null238/client186.sh)、[固定の加減算](.local-work/p0/p1-null238/client192.sh)、[格納尺度の上限](.local-work/p0/p1-null238/client197.sh)、[参照プロパティ](.local-work/p0/p1-null238/client201.sh)、[行数の検査](.local-work/p0/p1-null238/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-null238/count206.sh)、[参照の診断](.local-work/p0/p1-null238/client214.sh)、[分離水準](.local-work/p0/p1-null238/client218.sh)、[取引回復](.local-work/p0/p1-null238/client222.sh)、[接続の分離](.local-work/p0/p1-null238/client228.sh)、[参照と重複排除](.local-work/p0/p1-null238/client233.sh)、[要求引数の型族](.local-work/p0/p1-null238/client238.sh)、[補助監査](.local-work/p0/p1-null238/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `a09ce4d566afef3101308e79d952fb84851f1a2e376db98baf463412e7d262d4`
- ソースアーカイブ `5d3084518bd71e45d7622c3820483601739debe2cc200929e20ed89a1f67b23d`
- 実行入力 `bf7c64c6924267786d353662817c65ec776ed56fd8f87609db0562b54dccfbcb`
- 台帳入力 `932d49415acbbe57be71aaeb32938514cbfb0dce1f669bf46698e97d2b18d38e`
- [証拠一覧](.local-work/p0/p1-null238/evidence.sha256) `e6ca32e5f1931925841c229d3376687704d1919a14ac8893f1533a38f15dce70`

<a id="p1-ref233"></a>
## P1　参照の同一性と重複排除（2026-12-28 JST）

`codex/p1-plan-470e17a` の `b5e4c58` から継続した。ローカル main は `470e17a`。
検証候補 `98346d618dc1a274cd8724000dc5ffeb27aaef07`（tree `b154c3cc040c725025943db0071a173be87d7dba`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-ref233/98346d6/open.csv)を参照。
[1cb74d3 からの整数 CAST](HANDOFF.md#p1-int78)と[公開列の比較](HANDOFF.md#p1-alias228)も再検査した。

### §4.4.2 L1.1、§4.4.4 と §22.12 GR2

[query_minimum](test/sql/query_minimum.sql) に次の回帰を加えた。実行系の変更なし。

- 匿名入力とノード・辺引数の 384 件。明示比較と単純 CASE、同一・別参照、別グラフ、
  NULL、通常・DISTINCT の結果を照合。出力の SQL ドメインと参照のバイト列を調べた。
- 同一取引で削除した要素と同じ ID を再利用。古い参照はコピーでき、
  新しい参照と区別できる。古い参照からの読取りで 22G11 を確認した。
  行ごとに異なる参照を選ぶ 36 件では両形式のフラグを検査し、
  先頭の名前付き MATCH に GA04 が付くため対照に限った。
- 暗黙の単一行グループで COUNT の ALL・DISTINCT を 24 件確認。
  空入力では通知なし。到達した NULL でのみ 01G11 が計 12 件。

[配布物の追試](.local-work/p0/p1-ref233/98346d6/ref233.log)は各版 2,126 件と回帰の通知を照合した。
[前回の試作](HANDOFF.md#p1-alias228)で見つかった OPTIONAL の 22G04、
§16.3 GR6(f) と §22.13 の解釈、異なる見出しと動的な構築値が残る。
[台帳差分](.local-work/p0/p1-ref233/98346d6/bookworm/delta.json)は 13 規則の試験と根拠。
§4.4.2 L1.1 と §22.12 GR2 は部分のまま。

### 次の調査

以下は同じ配布モジュールで両版を調べた。4構成の台帳には未算入。
[TABLE の重複排除](.local-work/p0/p1-tables234/README.md)は各版 252 件。
[保存済み宣言との競合](.local-work/p0/p1-param235/README.md)は各版 224 件。
GRAPH と TABLE のセッション引数を裸で参照する場合の静的フラグは保留。
[型タグのない SQL NULL](.local-work/p0/p1-null236/README.md)は各版 1,225 件。
保存済み宣言もないとき、同じ `$p` を BOOL と数値等に使う無印 80 件が受理された。
型付き NULL は矛盾する利用を空入力・未評価枝でも 42000 とする。
§3.2.13、§20.4 SR3、§22.1 SR5 と IW006 で、同一要求内での型の整合を調べる。
§21.2 SR67 と ID085 の NULL リテラルと区別する。

### 同一候補の検証

[照合記録](.local-work/p0/p1-ref233/98346d6/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-ref233/98346d6/icu233.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-ref233/98346d6/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-ref233/98346d6/groups233.log)、[追加の数値試験](.local-work/p0/p1-ref233/98346d6/scales.log)と[丸めの対照](.local-work/p0/p1-ref233/98346d6/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-ref233/98346d6/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-ref233/98346d6/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-ref233/98346d6/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-ref233/98346d6/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-ref233/98346d6/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-ref233/98346d6/audits.log)、
[抽出した C コード](.local-work/p0/p1-ref233/98346d6/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-ref233/98346d6/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-ref233/98346d6/type233.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-ref233/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 403.7 MiB を削除した。
[削除記録](.local-work/p0/p1-ref233/98346d6/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-ref233/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 43.9 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-ref233/storage71.sh)、[配布物](.local-work/p0/p1-ref233/supplement69.sh)、
[型比較](.local-work/p0/p1-ref233/type119.sh)、[libpq](.local-work/p0/p1-ref233/client127.sh)、
[集約の通知検査](.local-work/p0/p1-ref233/client133.sh)、[単位 AVG](.local-work/p0/p1-ref233/client135.sh)、[広い尺度](.local-work/p0/p1-ref233/client139.sh)、[集約の中間値](.local-work/p0/p1-ref233/client140.sh)、[極値と BOOL](.local-work/p0/p1-ref233/client144.sh)、[論理式と診断](.local-work/p0/p1-ref233/client147.sh)、[積と比較位置](.local-work/p0/p1-ref233/client151.sh)、[単位極値](.local-work/p0/p1-ref233/client154.sh)、[投影と変換](.local-work/p0/p1-ref233/client157.sh)、[グループ集約](.local-work/p0/p1-ref233/client159.sh)、[極値と比較相手](.local-work/p0/p1-ref233/client164.sh)、[長さと単位極値](.local-work/p0/p1-ref233/client169.sh)、[独立した算術式](.local-work/p0/p1-ref233/client174.sh)、[極値を含む比較](.local-work/p0/p1-ref233/client181.sh)、[積と集約](.local-work/p0/p1-ref233/client186.sh)、[固定の加減算](.local-work/p0/p1-ref233/client192.sh)、[格納尺度の上限](.local-work/p0/p1-ref233/client197.sh)、[参照プロパティ](.local-work/p0/p1-ref233/client201.sh)、[行数の検査](.local-work/p0/p1-ref233/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-ref233/count206.sh)、[参照の診断](.local-work/p0/p1-ref233/client214.sh)、[分離水準](.local-work/p0/p1-ref233/client218.sh)、[取引回復](.local-work/p0/p1-ref233/client222.sh)、[接続の分離](.local-work/p0/p1-ref233/client228.sh)、[参照と重複排除](.local-work/p0/p1-ref233/client233.sh)、[補助監査](.local-work/p0/p1-ref233/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `a6c1c2549b94ef7d2d726d0aa84789be0a6233ae00ef34786a74b8d734e6eb13`
- ソースアーカイブ `abe5a2fa521d1a9442275509a1f9d988aa710d468406bee6793d0e7203731728`
- 実行入力 `f9e9c7b6433cc3670f2c0fc310c8dc489b47d28072fb195e78659f27f6978b32`
- 台帳入力 `701084b6957d189a344a0539c87eda8b20c1ef15af84f7d7ceb6eb9f43b163e3`
- [証拠一覧](.local-work/p0/p1-ref233/evidence.sha256) `e1fc583ad27343d715b9d3f994124f0720e57500b9b7b7611856ebf943aa730f`

<a id="p1-alias228"></a>
## P1　公開済みの NULL の比較と接続間の分離（2026-12-28 JST）

`codex/p1-plan-470e17a` の `676e111` から継続した。ローカル main は `470e17a`。
検証候補 `10c0495c85ec79a9697955761166f92ec92d559b`（tree `95b25ca6944a83f02ccddd9ccfc8890fc5bf360f`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-alias228/10c0495/open.csv)を参照。

[1cb74d3 からの整数 CAST 修正](HANDOFF.md#p1-int78)は `7514c59` で実装済み。
今回も [check_integer_property_sites](test/types.c) を [query_minimum](test/sql/query_minimum.sql) から実行した。
開放プロパティの INT・INT64 と対照の INT16 は空入力を含め、直接式、NEXT の前後、単項符号、
ABS、MIN・MAX で基数 2、精度 31・63・15、尺度 0、NULL 許容の宣言を検査した。
§4.16.5.1 D8 は合格。D9 と §20.21 SR2 は他の型候補を含む規則全体では部分を維持した。

### §14.11 SR11、§21.2 SR67、§22.13～14 CR1

[パーサー](src/query/parse.c)で比較に使う RETURN 列の宣言型を復元した。
`1 = NULL` の NULL は比較相手から文脈型を得る。一方、
`RETURN 1 AS x, NULL AS y NEXT RETURN x = y AS v` の y は独立した投影で、
この実装の ID085 により NULL 許容 BOOL に決まっている。終端 ORDER BY でも同じ。
[回帰](test/sql/query_iso_flags.sql)の published_null_comparisons は通常・DISTINCT、
名前変更、単純 CASE、MIN・MAX、別々の整列キー、数値と BOOL への CAST を対照にする。
NULLIF の比較用引数を結果型に含めず、文脈未確定のプロパティや引数を BOOL とせず、
LET の代入と SELECT は従来の判定を維持した。

[予備検査](.local-work/p0/p1-alias227/README.md)に続き、両版の[配布物](.local-work/p0/p1-alias228/10c0495/alias228.log)で照合した。
[別名 189 件](.local-work/p0/p1-alias226/README.md)中 48 件と
[比較 144 件](.local-work/p0/p1-comparable225/README.md)中 2 件で両形式の gql.flag が GA04 を追加。
値と失敗内容は不変。追加対照を含む 315 件も照合した。
GQ14・GQ20 等を伴い、§24.6 は既に拒否される文の検出を義務付けない。
診断の整合性を検査した範囲に限り、§21.2 SR67 と §22.13 SR2 は部分を維持した。

### §4.2.1 D2 と UA001

[TAP 008](test/t/008_agents.pl) は同一ロールの 3 接続を比較する。各構成で 99 件。
通常と準備済み取引の確定・取消しまで同じデータベースの同名作成は待機する。
別データベースでは同名で作成できる。ロックの待機先、未確定時の不可視性、
グラフの識別子、初回要求時のホームグラフと再接続、引数の分離、
一接続の失敗と切断後の他接続を確認した。任意機能のセッション設定は対照とした。
[ホストの例外回復](HANDOFF.md#p1-enclosing222)後に取引全体を取り消す要件が未確定で、D2 は部分を維持した。
[台帳の差分](.local-work/p0/p1-alias228/10c0495/bookworm/delta.json)は 5 規則の試験と D2 の根拠のみ。

### 次の調査

§4.4.2 L1.1、§4.15.4 D23 と §22.12 GR2 を照合する。
[暗黙の行の比較](.local-work/p0/p1-distinct229/README.md)で各版 154 件と 84 件を試作した。
名前付き MATCH は全件に GA04 が付き、異なる列で区別できても 14 件が 22G04 となる。
匿名 MATCH と単位行では 56 件が無印で、空入力と同値の反復を検査できる。
この追加試作は4構成の台帳に含めていない。
[OPTIONAL の対照](.local-work/p0/p1-optional230/README.md)では各版 440 件中 264 件に
フラグがなく、うち 24 件は 22G04。先に名前付きの必須 MATCH を置いた場合や先頭 OPTIONAL は
現行の見出し検査の対象外。§16.3 GR6(f) と §22.13 CR1 を再確認するまで合格に算入しない。
一方、[参照引数](.local-work/p0/p1-ref231/README.md)なら匿名入力で同じ行の二つの値を変えられる。
各版 384 件を両形式の無印で確認した。次はこれを正式な回帰に加え、§4.4.4 と §22.12 GR2(d) の
参照先の同一性と、行間での同値反復、出力 SQL 型を分けて調べる。行間で異なる参照の扱いは未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-alias228/10c0495/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 704 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-alias228/10c0495/icu228.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-alias228/10c0495/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-alias228/10c0495/groups228.log)、[追加の数値試験](.local-work/p0/p1-alias228/10c0495/scales.log)と[丸めの対照](.local-work/p0/p1-alias228/10c0495/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-alias228/10c0495/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 8 ファイル 397 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-alias228/10c0495/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更はない。

[部分 117 件](.local-work/p0/p1-alias228/10c0495/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-alias228/10c0495/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-alias228/10c0495/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-alias228/10c0495/audits.log)、
[抽出した C コード](.local-work/p0/p1-alias228/10c0495/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-alias228/10c0495/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-alias228/10c0495/type228.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-alias228/finish.sh)で照合後に展開コピー 704 ファイルと
アーカイブ・パッケージ 9 点の計 403.6 MiB を削除した。
[削除記録](.local-work/p0/p1-alias228/10c0495/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-alias228/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 87.8 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-alias228/storage71.sh)、[配布物](.local-work/p0/p1-alias228/supplement69.sh)、
[型比較](.local-work/p0/p1-alias228/type119.sh)、[libpq](.local-work/p0/p1-alias228/client127.sh)、
[集約の通知検査](.local-work/p0/p1-alias228/client133.sh)、[単位 AVG](.local-work/p0/p1-alias228/client135.sh)、[広い尺度](.local-work/p0/p1-alias228/client139.sh)、[集約の中間値](.local-work/p0/p1-alias228/client140.sh)、[極値と BOOL](.local-work/p0/p1-alias228/client144.sh)、[論理式と診断](.local-work/p0/p1-alias228/client147.sh)、[積と比較位置](.local-work/p0/p1-alias228/client151.sh)、[単位極値](.local-work/p0/p1-alias228/client154.sh)、[投影と変換](.local-work/p0/p1-alias228/client157.sh)、[グループ集約](.local-work/p0/p1-alias228/client159.sh)、[極値と比較相手](.local-work/p0/p1-alias228/client164.sh)、[長さと単位極値](.local-work/p0/p1-alias228/client169.sh)、[独立した算術式](.local-work/p0/p1-alias228/client174.sh)、[極値を含む比較](.local-work/p0/p1-alias228/client181.sh)、[積と集約](.local-work/p0/p1-alias228/client186.sh)、[固定の加減算](.local-work/p0/p1-alias228/client192.sh)、[格納尺度の上限](.local-work/p0/p1-alias228/client197.sh)、[参照プロパティ](.local-work/p0/p1-alias228/client201.sh)、[行数の検査](.local-work/p0/p1-alias228/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-alias228/count206.sh)、[参照の診断](.local-work/p0/p1-alias228/client214.sh)、[分離水準](.local-work/p0/p1-alias228/client218.sh)、[取引回復](.local-work/p0/p1-alias228/client222.sh)、[接続の分離](.local-work/p0/p1-alias228/client228.sh)、[補助監査](.local-work/p0/p1-alias228/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `68ddf44bd708b1e5c4cb5032d9c00bd186a502e1b89a1e68d5a1c135577c624a`
- ソースアーカイブ `ce59a5aa322ad3059dd99e34024c76223c27cf5d01d877662a3d262ccca5d796`
- 実行入力 `e759cdbc62b527a0113f57ca42d32f82f40d398aa60e7878c6c65aac98ad886f`
- 台帳入力 `0c7570d77fa70ce6e37c4ce408ebadb263113ed9c125b325835c2cd6d4f54d98`
- [証拠一覧](.local-work/p0/p1-alias228/evidence.sha256) `858897752d8c1223fcb2430f74f8fad7d822e3ea305b7f2b1dfdbd652b75b7b9`

<a id="p1-enclosing222"></a>
## P1　例外回復後の取引と外部からの二相終了（2026-12-28 JST）

`codex/p1-plan-470e17a` の `b4097db` から継続した。ローカル main は `470e17a`。
検証候補 `94f28232e238b125a602df8a2b0569d2cc981341`（tree `fa7d6f63d384ae06745a077cc089ae3907cca1cf`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-enclosing222/94f2823/open.csv)を参照。

### §4.6.1 D1、§4.6.2 P1・D5、§4.6.4 D1

[前回の予備検査](.local-work/p0/p1-rollback220/README.md)の USE は GQ01 に属するため、
[新しい TAP 007](test/t/007_enclosing.pl) は `DROP GRAPH` に替えた。
`gql.flag` で DROP の GC04 と除算の無印を確認し、各構成で 48 履歴、内訳 456 件を検査。
[事前検査](.local-work/p0/p1-enclosing221/README.md)に続いて、
[配布物のログ](.local-work/p0/p1-enclosing222/94f2823/enclosing222.log)と全回帰で全項目が一致した。

- `22012` は 4 水準、他の接続が置換したグラフの削除による `40001` は REPEATABLE READ と
  SERIALIZABLE で検査した。各 8 履歴で、失敗直前に内側の SQL 行とグラフが存在したことを確認した。
- SAVEPOINT から回復しない場合と PL/pgSQL から再送出した場合、続く SQL は `25P02`。
  COMMIT も PREPARE TRANSACTION も ROLLBACK を返し、外側の変更も準備済み取引も残らない。
- ROLLBACK TO または例外ハンドラーから復帰すると、内側の変更だけが消えた。
  当初の XID で準備でき、他の接続にはまだ見えない。別接続の COMMIT PREPARED なら
  先行変更と回復後の変更がそろって残り、ROLLBACK PREPARED ならどちらも残らない。
- [libpq の回帰](test/client.c)で SQL の `40001` に GQL の `40000` が対応すること、
  続く `25P02` に以前の主診断が残らず、保存点まで戻した後の正常な要求に `00000` が返ることを検査。
  [連携の説明](docs/client_status_ja.md)と[実装定義](docs/phase_2_features_ja.md)を更新した。
  呼出し側が `40001` を受けたときは取引全体の再試行が必要となる。

§4.9.3 の失敗した要求の効果取消しと、§8.3 GR2～3 の取引全体の取消し・終了は範囲が異なる。
現行の IW004 では外側の同じ SQL 取引の先行変更を確定できる。
手続き列全体の原子性と、失敗時に現在の GQL 取引全体を取り消そうとしたことは未立証。
[台帳差分](.local-work/p0/p1-enclosing222/94f2823/bookworm/delta.json)で §4.6.1 D1 と §4.6.2 D5 を
合格から部分に戻した。§4.6.2 P1 と §4.6.4 D1 も部分を維持。ホストの回復動作は変更していない。
§4.6.1 D2・D3・D7 の一取引への所属とカタログ操作の範囲は、実際の取消しの範囲と区別した。

### 次の調査

C1 の §4.2.1 D2、UA001 は[同名グラフのロック](.local-work/p0/p1-agent223/README.md)と
[ホームグラフとパラメータ](.local-work/p0/p1-homes224/README.md)を各版で試作した。
同じデータベースでは通常の取引と準備済み取引の確定・取消しを待ち、
別データベースでは同じ名前で作成し確定できた。既存の接続と新規接続が使用する初期値、
接続ごとの引数と省略時の拒否を比較した。各版 74 件と 25 件は4構成の台帳に含めていない。
次はこの試作をレビューする。共有環境の取引意味論には上記の未確定事項が残る。
C2 の §4.4.2 L1.1 も並行して調べた。[比較 144 件](.local-work/p0/p1-comparable225/README.md)のうち
レコード式 120 件は GV45 を使う。[比較に使う別名 189 件](.local-work/p0/p1-alias226/README.md)では
数値と独立に投影した NULL・(NULL)・COALESCE(NULL,NULL)・NULLIF(NULL,NULL) を比較すると、
両版・両形式の gql.flag で各 48 件、型不一致の `42000` に対して GA04 がなかった。
型付き BOOL と異なり、直接比較では §21.2 SR67 で型が決まる。投影の後は ID085 の BOOL を確認すること。
[パーサー](src/query/parse.c)の flag_shape_source、flag_shape_reference、flag_null_results で
公開列をたどった場合と、まだ比較相手から宣言を得る式そのものの場合を区別して調査する。
ORDER BY（GQ14）と NEXT（GQ20）は任意機能を伴うため、最低適合の反例には数えていない。
未確定の C1 とは独立に、無印の RETURN DISTINCT と暗黙のレコード比較を優先する。

### 同一候補の検証

[照合記録](.local-work/p0/p1-enclosing222/94f2823/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 703 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-enclosing222/94f2823/icu222.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-enclosing222/94f2823/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-enclosing222/94f2823/groups222.log)、[追加の数値試験](.local-work/p0/p1-enclosing222/94f2823/scales.log)と[丸めの対照](.local-work/p0/p1-enclosing222/94f2823/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-enclosing222/94f2823/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 7 ファイル 298 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-enclosing222/94f2823/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更は §4.6.1 D1 と §4.6.2 D5。

[部分 117 件](.local-work/p0/p1-enclosing222/94f2823/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-enclosing222/94f2823/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-enclosing222/94f2823/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-enclosing222/94f2823/audits.log)、
[抽出した C コード](.local-work/p0/p1-enclosing222/94f2823/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-enclosing222/94f2823/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-enclosing222/94f2823/type222.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-enclosing222/finish.sh)で照合後に展開コピー 703 ファイルと
アーカイブ・パッケージ 9 点の計 403.6 MiB を削除した。
[削除記録](.local-work/p0/p1-enclosing222/94f2823/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-enclosing222/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 43.9 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-enclosing222/storage71.sh)、[配布物](.local-work/p0/p1-enclosing222/supplement69.sh)、
[型比較](.local-work/p0/p1-enclosing222/type119.sh)、[libpq](.local-work/p0/p1-enclosing222/client127.sh)、
[集約の通知検査](.local-work/p0/p1-enclosing222/client133.sh)、[単位 AVG](.local-work/p0/p1-enclosing222/client135.sh)、[広い尺度](.local-work/p0/p1-enclosing222/client139.sh)、[集約の中間値](.local-work/p0/p1-enclosing222/client140.sh)、[極値と BOOL](.local-work/p0/p1-enclosing222/client144.sh)、[論理式と診断](.local-work/p0/p1-enclosing222/client147.sh)、[積と比較位置](.local-work/p0/p1-enclosing222/client151.sh)、[単位極値](.local-work/p0/p1-enclosing222/client154.sh)、[投影と変換](.local-work/p0/p1-enclosing222/client157.sh)、[グループ集約](.local-work/p0/p1-enclosing222/client159.sh)、[極値と比較相手](.local-work/p0/p1-enclosing222/client164.sh)、[長さと単位極値](.local-work/p0/p1-enclosing222/client169.sh)、[独立した算術式](.local-work/p0/p1-enclosing222/client174.sh)、[極値を含む比較](.local-work/p0/p1-enclosing222/client181.sh)、[積と集約](.local-work/p0/p1-enclosing222/client186.sh)、[固定の加減算](.local-work/p0/p1-enclosing222/client192.sh)、[格納尺度の上限](.local-work/p0/p1-enclosing222/client197.sh)、[参照プロパティ](.local-work/p0/p1-enclosing222/client201.sh)、[行数の検査](.local-work/p0/p1-enclosing222/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-enclosing222/count206.sh)、[参照の診断](.local-work/p0/p1-enclosing222/client214.sh)、[分離水準](.local-work/p0/p1-enclosing222/client218.sh)、[取引回復](.local-work/p0/p1-enclosing222/client222.sh)、[補助監査](.local-work/p0/p1-enclosing222/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `94851d78cbdb2c08a0facfbe066dfd23c6e1d226dde266d49f3cc2aff6715c29`
- ソースアーカイブ `2efb5f68139453a39e6cffc3b635b16796d9b967e32f9c7a1394dcfe640242d0`
- 実行入力 `ceb33d75805e8db849ef01431d6782224bb2fd51e0df68584729ea4480780d86`
- 台帳入力 `00ffb3c4f7d6a8beef51fde3ae820b62ac072799c3895cd8e7915d1b2a635abe`
- [証拠一覧](.local-work/p0/p1-enclosing222/evidence.sha256) `2867e206877625ae7d8f8647c0a487ce295d3d65095f1cb4e5829d9086cd79fc`

<a id="p1-isolation218"></a>
## P1　分離水準ごとの読取りと同名グラフの変更（2026-12-28 JST）

`codex/p1-plan-470e17a` の `b172071` から継続した。ローカル main は `470e17a`。
検証候補 `3fe29787e0b1a13fe1a052cb2ce4e1fe16e0eb5b`（tree `7800757a76ee8633a5dc4c49f3695f618e66c6f5`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-isolation218/3fe2978/open.csv)を参照。

### §4.6.3 D1 と IE002

分離水準の選択、相互作用、適用単位を[日本語](docs/phase_2_features_ja.md)と
[英語](docs/phase_2_features_en.md)で明記した。ホストの既定値を継承するか、
`BEGIN ISOLATION LEVEL` または最初の問い合わせやデータ変更より前の
`SET TRANSACTION ISOLATION LEVEL` で選択する。実行部の変更は不要だった。
[予備検査](.local-work/p0/p1-ie002217/README.md)に続き、[TAP 006](test/t/006_isolation.pl) に
2 群の固定件数の試験を追加。次の結果を4構成と[配布物の詳細ログ](.local-work/p0/p1-isolation218/3fe2978/isolation218.log)で確認した。

- 4 水準 × 確定・取消の 8 履歴で各版 96 件。別接続が挿入した後に匿名 MATCH と子 EXISTS を実行した。
  書込み側には挿入が見え、読取り側は同一文の待機前後とも未確定の行を読まない。
  READ UNCOMMITTED と READ COMMITTED は次の文から、REPEATABLE READ と SERIALIZABLE は
  次の取引から確定した行を読む。GD01 の挿入は競合を作る手段としてのみ使った。
- 新設・削除・置換・連続 DDL の 32 履歴で各版 288 件。同名作成のロック待ちを確認し、
  先行処理の確定・取消後の診断、OID、世代、作業用スキーマの不在を検査した。
  成功 18、重複・不存在の `42000` が 8、古いスナップショットの `40001` が 6。
  保存済み参照の失効 `22G11`、実際のメタデータ欠落、述語競合は既存の試験で区別した。
  [台帳差分](.local-work/p0/p1-isolation218/3fe2978/bookworm/delta.json)は §4.6.3 D1 のみ部分から合格。

[1cb74d3 からの修正](HANDOFF.md#p1-int78)では、開放プロパティへの CAST の対象型を射影時に先に適用し、
INT（INT32）と INT64 の尺度 0 を直接式・NEXT・符号・ABS・MIN・MAX で保つようにした。
[INT・INT64 の境界値 392 件と直接・NEXT の 120 組](.local-work/p0/p1-isolation218/3fe2978/integer-casts.log)、
[参照作成の診断](.local-work/p0/p1-isolation218/3fe2978/origin214.log)も両版で再検証した。

### 次は C1 の §4.6.4 D1、§4.6.2 P1

[二相コミットの試作](.local-work/p0/p1-external219/README.md)で `22012` を
SAVEPOINT または PL/pgSQL で回復した場合と未回復・再送出を比べた。
別接続の COMMIT PREPARED では外側と回復後の SQL 行とグラフだけが残る。
ROLLBACK PREPARED と未回復の終了ではどちらも残らない。
[追加対照](.local-work/p0/p1-rollback220/README.md)は各版 32 履歴 208 件。
REPEATABLE READ と SERIALIZABLE の両方でグラフ置換に起因する `40001` と
ゼロ除算の `22012` を比較した。どちらも回復後に当初の XID で準備できた。
ホストのサブトランザクションの取消しを GQL 取引の暗黙の終了と扱う根拠は未確定。
§4.6.1 D1～3、§4.6.2 D5、§4.7.3 L1.7、§8.3 と照合し、終了の単位と再試行の扱いを再点検する。
試作は4構成の回帰に未統合で、合格には算入しない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-isolation218/3fe2978/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-isolation218/3fe2978/icu218.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-isolation218/3fe2978/verify-aux.log)各版 246 本、
[クラスターごとの入力照合](.local-work/p0/p1-isolation218/3fe2978/groups218.log)、[追加の数値試験](.local-work/p0/p1-isolation218/3fe2978/scales.log)と[丸めの対照](.local-work/p0/p1-isolation218/3fe2978/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-isolation218/3fe2978/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 250 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,211 / 1,326 | 115 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,207 / 1,326 | 115 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-isolation218/3fe2978/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,210、部分 115、未検証 0。追加対照は合格 1,206、部分 115、未検証 4。
追加の 1 件は §23.1 D9。今回の判定変更は §4.6.3 D1 のみ。

[部分 115 件](.local-work/p0/p1-isolation218/3fe2978/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,201・部分 113。[807 方向](.local-work/p0/p1-isolation218/3fe2978/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-isolation218/3fe2978/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-isolation218/3fe2978/audits.log)、
[抽出した C コード](.local-work/p0/p1-isolation218/3fe2978/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-isolation218/3fe2978/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-isolation218/3fe2978/type218.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-isolation218/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 403.6 MiB を削除した。
[削除記録](.local-work/p0/p1-isolation218/3fe2978/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL は [コンテナを共用](.local-work/p0/p1-isolation218/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 43.8 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-isolation218/storage71.sh)、[配布物](.local-work/p0/p1-isolation218/supplement69.sh)、
[型比較](.local-work/p0/p1-isolation218/type119.sh)、[libpq](.local-work/p0/p1-isolation218/client127.sh)、
[集約の通知検査](.local-work/p0/p1-isolation218/client133.sh)、[単位 AVG](.local-work/p0/p1-isolation218/client135.sh)、[広い尺度](.local-work/p0/p1-isolation218/client139.sh)、[集約の中間値](.local-work/p0/p1-isolation218/client140.sh)、[極値と BOOL](.local-work/p0/p1-isolation218/client144.sh)、[論理式と診断](.local-work/p0/p1-isolation218/client147.sh)、[積と比較位置](.local-work/p0/p1-isolation218/client151.sh)、[単位極値](.local-work/p0/p1-isolation218/client154.sh)、[投影と変換](.local-work/p0/p1-isolation218/client157.sh)、[グループ集約](.local-work/p0/p1-isolation218/client159.sh)、[極値と比較相手](.local-work/p0/p1-isolation218/client164.sh)、[長さと単位極値](.local-work/p0/p1-isolation218/client169.sh)、[独立した算術式](.local-work/p0/p1-isolation218/client174.sh)、[極値を含む比較](.local-work/p0/p1-isolation218/client181.sh)、[積と集約](.local-work/p0/p1-isolation218/client186.sh)、[固定の加減算](.local-work/p0/p1-isolation218/client192.sh)、[格納尺度の上限](.local-work/p0/p1-isolation218/client197.sh)、[参照プロパティ](.local-work/p0/p1-isolation218/client201.sh)、[行数の検査](.local-work/p0/p1-isolation218/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-isolation218/count206.sh)、[参照の診断](.local-work/p0/p1-isolation218/client214.sh)、[分離水準](.local-work/p0/p1-isolation218/client218.sh)、[補助監査](.local-work/p0/p1-isolation218/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `07922211657a3b55d2dc580d24a6845d42b502f3bddc03014a42833c34d17556`
- ソースアーカイブ `88f0894ccad51121ab7fcbcac5bb3ed96040ce689c061676437eb0d8fff36ac9`
- 実行入力 `61cde8746a93e36075c667a1df9f9f92fae268557e75c2ec73e3be06ddbd2f3d`
- 台帳入力 `504ae2e7594512f5fee6a4a8b4463841d18aa9d50f9bd06a37c95bd4323f4893`
- [証拠一覧](.local-work/p0/p1-isolation218/evidence.sha256) `4bd624361d98285f2d755192dcef9315b3bd2f3c75a5431bd74679273552becc`

<a id="p1-status214"></a>
## P1　参照作成時の SQL エラーと要求自身の主診断（2026-12-28 JST）

`codex/p1-plan-470e17a` の `23bba2e` から継続した。ローカル main は `470e17a`。
検証候補 `e46d176e17251670bb34f19dfa345e7d54a78da8`（tree `17945c75c91194ab5549df445ff6c0da45310e2a`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-status214/e46d176/open.csv)を参照。

### §4.9.2 D5、IA002、§4.4.4 D6、§23.1

[前回の試作](.local-work/p0/p1-issuance208/README.md)はグラフや要素の欠落を扱った。
[今回の修正前の再現](.local-work/p0/p1-before209/README.md)では、行セキュリティのポリシーが
SQL の `gql.pack_node_reference`・`gql.pack_edge_reference` を呼ぶと、スキーマの USAGE や
表の SELECT が不足したときも外側の要求の主診断に `42000` が混入した。
[要求の状態](src/query/request_dispatch.h)で SQL による参照発行中かを識別し、
[実行部](src/query/execute.c)で発行中は SQLSTATE と説明を保ったまま要求例外の印を付けない。
ポリシーでエラーを捕捉しても同じ要求の報告を再開できるようにした。
[クライアントの説明](docs/client_status_ja.md)を更新した。

[クライアント](test/client.c)と [TAP 005](test/t/005_client.pl)で先行警告後の失敗と回復を検査。
[SQL の回帰](test/sql/query_graph_ddl.sql) `reference_origin` でポリシーが SQL の失敗を捕捉した直後、
GQL の参照読取りで非可視の `42000` が正しく発行され、行が見えるようになると成功し、
削除後は `22G11` になることをノードと辺で確認した。
初回の `8316840` は試験が SQL の ROLLBACK 後も GQL セッションにグラフを残し、
[後続試験で失敗](.local-work/p0/p1-session213/README.md)。[失敗ログ](.local-work/p0/p1-origin211/README.md)を圧縮保存し、
この候補の結果は合格に算入しない。ロールバック前に SESSION CLOSE を実行して全構成を再ビルドした。

[配布用の両版](.local-work/p0/p1-status214/e46d176/origin214.log)で各 16 件の誤分類を修正。
各 8 件は権限不足、各 8 件は先行警告ありで両群には重複がある。単独 SQL 10 件と正常な発行 4 件は不変。
[行数検査](.local-work/p0/p1-status214/e46d176/rows206.log)と
[INT・INT64 の境界値 392 件と直接・NEXT の 120 組](.local-work/p0/p1-status214/e46d176/integer-casts.log)も両版で再検証した。
[台帳差分](.local-work/p0/p1-status214/e46d176/bookworm/delta.json)は 4 件の試験と根拠だけ。
§4.9.2 D5 と `42000` は未分類の報告経路と優先順位が残るため部分判定を維持した。
特に SQL と内部処理が共有する関数の発生元を確認する必要がある。

### 次は C1 の §4.6.3 D1 と IE002

[分離水準の追加調査](.local-work/p0/p1-isolation215/README.md)は本候補の配布用両版で実行した。
匿名 MATCH と子 EXISTS の 4 水準 × COMMIT・ROLLBACK の 8 履歴で、
同一文の前後、次の文と次の取引の可視性を各版 96 件検査した。
GC04・GG01 の範囲の同名作成待ち 32 件では各版 18 件成功、8 件が `42000`、
6 件が `40001`。GC05 を使う対照も分離した。
**今回の追加調査は 4 構成の回帰に未統合で、台帳の合格には含めない。**
[TAP 006 への組み込み試作](.local-work/p0/p1-isolation216/README.md)で結果と識別子・世代を個別に検査した。
単独の 2 群は 96 件と 256 件で、両版とも通過した。次はこの差分をレビューして統合し、
実装定義の選択方法、適用粒度、カタログとデータの可視性、既存の待機試験との対応を確認する。

### 同一候補の検証

[照合記録](.local-work/p0/p1-status214/e46d176/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-status214/e46d176/icu214.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-status214/e46d176/verify-aux.log)各版 246 本、
[個別起動と一括起動の照合](.local-work/p0/p1-status214/e46d176/groups214.log)、[追加の数値試験](.local-work/p0/p1-status214/e46d176/scales.log)と[丸めの対照](.local-work/p0/p1-status214/e46d176/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-status214/e46d176/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,210 / 1,326 | 116 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,206 / 1,326 | 116 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-status214/e46d176/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,209、部分 116、未検証 0。追加対照は合格 1,205、部分 116、未検証 4。
追加の 1 件は §23.1 D9。今回、判定の変更はない。

[部分 116 件](.local-work/p0/p1-status214/e46d176/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,200・部分 114。[807 方向](.local-work/p0/p1-status214/e46d176/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-status214/e46d176/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-status214/e46d176/audits.log)、
[抽出した C コード](.local-work/p0/p1-status214/e46d176/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-status214/e46d176/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-status214/e46d176/type214.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-status214/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 403.5 MiB を削除した。
[削除記録](.local-work/p0/p1-status214/e46d176/cleanup.json)、台帳、ログと検証スクリプトは保存した。
追加 SQL の一部は [コンテナを共用](.local-work/p0/p1-status214/batches214.py)した。SQL ごとにクラスターを初期化し、配布モジュールと入力を照合した。
事前検査と試作の中間生成物 56.6 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-status214/storage71.sh)、[配布物](.local-work/p0/p1-status214/supplement69.sh)、
[型比較](.local-work/p0/p1-status214/type119.sh)、[libpq](.local-work/p0/p1-status214/client127.sh)、
[集約の通知検査](.local-work/p0/p1-status214/client133.sh)、[単位 AVG](.local-work/p0/p1-status214/client135.sh)、[広い尺度](.local-work/p0/p1-status214/client139.sh)、[集約の中間値](.local-work/p0/p1-status214/client140.sh)、[極値と BOOL](.local-work/p0/p1-status214/client144.sh)、[論理式と診断](.local-work/p0/p1-status214/client147.sh)、[積と比較位置](.local-work/p0/p1-status214/client151.sh)、[単位極値](.local-work/p0/p1-status214/client154.sh)、[投影と変換](.local-work/p0/p1-status214/client157.sh)、[グループ集約](.local-work/p0/p1-status214/client159.sh)、[極値と比較相手](.local-work/p0/p1-status214/client164.sh)、[長さと単位極値](.local-work/p0/p1-status214/client169.sh)、[独立した算術式](.local-work/p0/p1-status214/client174.sh)、[極値を含む比較](.local-work/p0/p1-status214/client181.sh)、[積と集約](.local-work/p0/p1-status214/client186.sh)、[固定の加減算](.local-work/p0/p1-status214/client192.sh)、[格納尺度の上限](.local-work/p0/p1-status214/client197.sh)、[参照プロパティ](.local-work/p0/p1-status214/client201.sh)、[行数の検査](.local-work/p0/p1-status214/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-status214/count206.sh)、[参照の診断](.local-work/p0/p1-status214/client214.sh)、[補助監査](.local-work/p0/p1-status214/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `9ce343752eac5a12bd5556ba86dc49c4c29bb21e6170576e948b45191961f539`
- ソースアーカイブ `e2c592a25a86138182c21a53148d7c708ed4bfd60b78ecf30e71d1a82c150626`
- 実行入力 `321210764191219870f6fecbba2d6749a4b9d6ee863c7666d0f9ebec9fe449f4`
- 台帳入力 `f47fe92b8d6d42fc08e4247f017169fb0673954c9ef5f1f5e068f5510b302987`
- [証拠一覧](.local-work/p0/p1-status214/evidence.sha256) `73c32b01f6f383d00efdbea43c928988fe973de73a864c62256cc190f52bac84`

<a id="p1-row206"></a>
## P1　要求の行数上限と主診断（2026-12-28 JST）

`codex/p1-plan-470e17a` の `aa84d6e` から継続した。ローカル main は `470e17a`。
検証候補 `2cd20426f7620e846df40970eb6da153fbb4a4f4`（tree `fd51757d735a67085b8d853ffae0ea0c5b20f28a`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-row206/2cd2042/open.csv)を参照。

### §4.9.2 D5 と §23.1 D9

有効な `p_max_rows` を超える結果を返そうとしたとき、[行数検査](src/query/execute_domain.h)が
`54000` に説明を付けず、クライアントが要求の主診断を取得できなかった。
[実行部](src/query/execute.c)で各結果の発行元を区別し、要求自身の行数超過に
実装定義のクラス 54、副クラス 000 の説明と例外の印を付ける。
[SQL 回帰](test/sql/query_minimum.sql)の `request_row_limit` では上限ちょうど、
GQL の DISTINCT と LIMIT、外側 SQL の LIMIT、引数 0、直接 SQL の両入口を照合した。
[クライアント](test/client.c)と [TAP 005](test/t/005_client.pl)は、警告なしと
NULL 除外の警告 2 件の後の失敗で、返却行と完了通知がなく、PQclear 後も主状態と説明が残り、
次の要求が成功することを検査した。行セキュリティポリシー内の直接 SQL の上限超過には要求の印を付けない。
[説明](docs/client_status_ja.md)と[実装定義の記録](docs/phase_2_features_ja.md)を更新した。

[修正前](.local-work/p0/p1-status203/README.md)と[試作](.local-work/p0/p1-rows204/README.md)に対して
[配布用の両版](.local-work/p0/p1-row206/2cd2042/rows206.log)で各 96 件中 8 件の主診断を修正し、
うち 3 件には警告が先行した。他の 88 件とポリシー 8 件は不変。
[COUNT](.local-work/p0/p1-row206/2cd2042/count206.log)は [本体から抽出](formal/check_count_publication.py)した
要求と直接 SQL の 40 組で結果と中断位置が一致し、Lean の 80 件を通過。
[INT・INT64 の境界値 392 件と直接・NEXT の 120 組](.local-work/p0/p1-row206/2cd2042/integer-casts.log)も両版で再検証した。
[台帳差分](.local-work/p0/p1-row206/2cd2042/bookworm/delta.json)は 8 件の根拠と試験のみ。
D5 は部分のまま。IA002 の追加状態と発生元の確認が残る。

### 次は参照作成時の SQL 診断を分離する

[配布用の両版での観察](.local-work/p0/p1-issuance207/README.md)では、
ポリシー内で SQL の `gql.pack_node_reference`・`gql.pack_edge_reference` を呼ぶと、
グラフや行が存在しないときの `42000` が外側の要求の主診断に混入した。
各版 8 件、うち 4 件に先行警告がある。[別ビルドの試作](.local-work/p0/p1-issuance208/README.md)で
[参照発行と読取りを区別](.local-work/p0/p1-issuance208/execute.c.diff)したところ、
8 件の混入が解消した。単独 SQL 6 件、ポリシーでの成功 4 件、非可視の `42000` と
削除後の `22G11` を含む実際の読取り 8 件は不変。**試作は未統合で合格に算入しない。**
次は C7 として SQL とクライアントの回帰を追加し、同一候補の 4 構成で検証する。

### 同一候補の検証

[照合記録](.local-work/p0/p1-row206/2cd2042/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-row206/2cd2042/icu206.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-row206/2cd2042/verify-aux.log)各版 246 本、
[追加の数値試験](.local-work/p0/p1-row206/2cd2042/scales.log)と[丸めの対照](.local-work/p0/p1-row206/2cd2042/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-row206/2cd2042/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,210 / 1,326 | 116 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,206 / 1,326 | 116 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-row206/2cd2042/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,209、部分 116、未検証 0。追加対照は合格 1,205、部分 116、未検証 4。
追加の 1 件は §23.1 D9。今回、判定の変更はない。

[部分 116 件](.local-work/p0/p1-row206/2cd2042/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,200・部分 114。[807 方向](.local-work/p0/p1-row206/2cd2042/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-row206/2cd2042/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-row206/2cd2042/audits.log)、
[抽出した C コード](.local-work/p0/p1-row206/2cd2042/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-row206/2cd2042/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-row206/2cd2042/type206.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-row206/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 403.5 MiB を削除した。
[削除記録](.local-work/p0/p1-row206/2cd2042/cleanup.json)、台帳、ログと検証スクリプトは保存した。
事前検査と試作の中間生成物 56.2 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-row206/storage71.sh)、[配布物](.local-work/p0/p1-row206/supplement69.sh)、
[型比較](.local-work/p0/p1-row206/type119.sh)、[libpq](.local-work/p0/p1-row206/client127.sh)、
[集約の通知検査](.local-work/p0/p1-row206/client133.sh)、[単位 AVG](.local-work/p0/p1-row206/client135.sh)、[広い尺度](.local-work/p0/p1-row206/client139.sh)、[集約の中間値](.local-work/p0/p1-row206/client140.sh)、[極値と BOOL](.local-work/p0/p1-row206/client144.sh)、[論理式と診断](.local-work/p0/p1-row206/client147.sh)、[積と比較位置](.local-work/p0/p1-row206/client151.sh)、[単位極値](.local-work/p0/p1-row206/client154.sh)、[投影と変換](.local-work/p0/p1-row206/client157.sh)、[グループ集約](.local-work/p0/p1-row206/client159.sh)、[極値と比較相手](.local-work/p0/p1-row206/client164.sh)、[長さと単位極値](.local-work/p0/p1-row206/client169.sh)、[独立した算術式](.local-work/p0/p1-row206/client174.sh)、[極値を含む比較](.local-work/p0/p1-row206/client181.sh)、[積と集約](.local-work/p0/p1-row206/client186.sh)、[固定の加減算](.local-work/p0/p1-row206/client192.sh)、[格納尺度の上限](.local-work/p0/p1-row206/client197.sh)、[参照プロパティ](.local-work/p0/p1-row206/client201.sh)、[行数の検査](.local-work/p0/p1-row206/client206.sh)、[COUNT の抽出と照合](.local-work/p0/p1-row206/count206.sh)、[補助監査](.local-work/p0/p1-row206/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `a582cea71248a5bda79b7574226a652201bb461a39123a107509cabe5498e0ca`
- ソースアーカイブ `dd3348b905aecfc74a42f9ee511ae8bfd96048bb4e2bae8cb9d52df0352e58f1`
- 実行入力 `4f43ad808d5f44fd6a15c3e5c3e15fcba1fe5a09545bd3195ca27d3cabed826a`
- 台帳入力 `a656b8bf2f7cd7fbf858bbf402ac83cf42742732d025101d2cc7ce7d0329246c`
- [証拠一覧](.local-work/p0/p1-row206/evidence.sha256) `05ccaf44ea5830155620e2edb73516d25b8ae3cf9a9ef5ad5b90f9fca96d679f`

<a id="p1-reference201"></a>
## P1　参照プロパティと数値の選択式の宣言尺度（2026-12-28 JST）

`codex/p1-plan-470e17a` の `a8f29cf` から継続した。ローカル main は `470e17a`。
検証候補 `10e88033760bd64fc84a72549dedef7268666636`（tree `932a16bec8571400454a521dcb09a82b741d7b94`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-reference201/10e8803/open.csv)を参照。

### §4.16.5.1 D9、§20.4 SR3、§20.7 SR5、§20.9 SR8、§20.11 SR3(b)、§20.21 SR1～2

[前回の調査](.local-work/p0/p1-wrapped198/README.md)で、尺度 16383 の `$h` に対する
`RETURN $n.x+$h AS v` の結果列の正確数成分が未確定だった。
[プランナ](src/query/plan.c)はノードと辺の参照からも格納値を読むことを確認し、
直接の読み出しと単位 MIN・MAX、NEXT の前後で格納尺度の上限を引き継ぐ。
[型の結合](src/query/types.c)では数値の CASE と COALESCE に現れる未確定な枝の上限を残す。
一つでも上限不明なら未確定を維持し、固定の枝はその宣言尺度も調べる。

[修正前](.local-work/p0/p1-before200/README.md)は両版とも 2 群の回帰で宣言尺度の検査に失敗。
[試作](.local-work/p0/p1-refs199/README.md)と[配布用の両版](.local-work/p0/p1-reference201/10e8803/reference201.log)で
[回帰](test/sql/query_minimum.sql)の `reference_scale_limits` 468 件と `choice_scale_limits` 72 件が通過。
属性欠落の 1 行 NULL、空入力の 0 行、未選択の大きな積を区別し、配布用の単独実行では
NULL 除外の警告 96 件を確認した。前回と同じ 1152 件では 192 件の宣言だけが変化した。
無診断 32 件のうち生の異種プロパティを直接 MIN・MAX に渡す 8 件は GA04 の対照とした。
MATCH の 24 件、数値の選択式などの 140 件でも値の記録と機能診断は不変。
`1cb74d3` 以降の [INT・INT64 の境界値 392 件と直接・NEXT の 120 組](.local-work/p0/p1-reference201/10e8803/integer-casts.log)も再検証した。
[台帳差分](.local-work/p0/p1-reference201/10e8803/bookworm/delta.json)は 6 件の根拠と試験のみ。全件部分判定を維持する。

[追加の計測](.local-work/p0/p1-owners202/README.md)では各版 576 件中、
正確数の値 288 件、NULL 168 件、22G03 が 108 件、22G04 が 12 件。
生のプロパティを返す選択式を使う 144 件は `$h` の尺度が 16383 でも未確定。
辞書を渡せない機能診断で、GV65・GV67 の適用を判断できない場合がある。
参照からの直接 CAST を含む GA05 の 0A000 も別途残る。

### 次の判定　§4.9.2 D5 の実行時の行数上限

[配布物による観察](.local-work/p0/p1-status203/README.md)では各版 96 件中、
有効な `p_max_rows` の要求で出力行数を超えた 8 件に SQLSTATE 54000 の説明と要求の識別行がなく、
結果解放後の主診断も空だった。うち 3 件は 01G11 の警告が先行した。
[別ビルドの試作](.local-work/p0/p1-rows204/README.md)では
[ページの上限検査](.local-work/p0/p1-rows204/execute_domain.h.diff)と
[呼出元](.local-work/p0/p1-rows204/execute.c.diff)を変更し、
要求内の直接 SQL を含むポリシーの対照 8 件と上記 96 件を両版で照合した。
**この試作は未統合であり、候補の成績に算入していない。**
次は呼出元を区別する修正と [COUNT の抽出試験](formal/check_count_publication.py)を同期し、
[クライアント](test/client.c)、[TAP 005](test/t/005_client.pl)、SQL、台帳で検査する。
C7 では実装が発行する主診断の保持と IA002 の追加状態を調べる。
個別の例外発生条件 C31 と区別し、発行経路に未分類がある間は D5 を部分に保つ。

### 同一候補の検証

[照合記録](.local-work/p0/p1-reference201/10e8803/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-reference201/10e8803/icu201.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-reference201/10e8803/verify-aux.log)各版 246 本、
[追加の数値試験](.local-work/p0/p1-reference201/10e8803/scales.log)と[丸めの対照](.local-work/p0/p1-reference201/10e8803/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-reference201/10e8803/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,210 / 1,326 | 116 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,206 / 1,326 | 116 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-reference201/10e8803/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,209、部分 116、未検証 0。追加対照は合格 1,205、部分 116、未検証 4。
追加の 1 件は §23.1 D9。今回、判定の変更はない。

[部分 116 件](.local-work/p0/p1-reference201/10e8803/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,200・部分 114。[807 方向](.local-work/p0/p1-reference201/10e8803/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-reference201/10e8803/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-reference201/10e8803/audits.log)、
[抽出した C コード](.local-work/p0/p1-reference201/10e8803/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-reference201/10e8803/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-reference201/10e8803/type201.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-reference201/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 403.4 MiB を削除した。
[削除記録](.local-work/p0/p1-reference201/10e8803/cleanup.json)、台帳、ログと検証スクリプトは保存した。
試作の中間生成物 135.5 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-reference201/storage71.sh)、[配布物](.local-work/p0/p1-reference201/supplement69.sh)、
[型比較](.local-work/p0/p1-reference201/type119.sh)、[libpq](.local-work/p0/p1-reference201/client127.sh)、
[集約の通知検査](.local-work/p0/p1-reference201/client133.sh)、[単位 AVG](.local-work/p0/p1-reference201/client135.sh)、[広い尺度](.local-work/p0/p1-reference201/client139.sh)、[集約の中間値](.local-work/p0/p1-reference201/client140.sh)、[極値と BOOL](.local-work/p0/p1-reference201/client144.sh)、[論理式と診断](.local-work/p0/p1-reference201/client147.sh)、[積と比較位置](.local-work/p0/p1-reference201/client151.sh)、[単位極値](.local-work/p0/p1-reference201/client154.sh)、[投影と変換](.local-work/p0/p1-reference201/client157.sh)、[グループ集約](.local-work/p0/p1-reference201/client159.sh)、[極値と比較相手](.local-work/p0/p1-reference201/client164.sh)、[長さと単位極値](.local-work/p0/p1-reference201/client169.sh)、[独立した算術式](.local-work/p0/p1-reference201/client174.sh)、[極値を含む比較](.local-work/p0/p1-reference201/client181.sh)、[積と集約](.local-work/p0/p1-reference201/client186.sh)、[固定の加減算](.local-work/p0/p1-reference201/client192.sh)、[格納尺度の上限](.local-work/p0/p1-reference201/client197.sh)、[参照プロパティ](.local-work/p0/p1-reference201/client201.sh)、[補助監査](.local-work/p0/p1-reference201/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `8066e930efd516ac2bbf941288c6efc0342dfcaa29b37894d457f82b210b7d59`
- ソースアーカイブ `e1f5a591046fe11428bfa820871efb2521c576aa4b79943d123d4096bc9fcdda`
- 実行入力 `f8228084d2414e2bc502d7d07caa61b62be1c2461828c612db22fb403c0c5d4e`
- 台帳入力 `cbfc4f787ee400687fcc2a3885ae40c7c332023de6edd5ab3b620e7a5cf2595f`
- [証拠一覧](.local-work/p0/p1-reference201/evidence.sha256) `86b3052ea656371a12d1651e1c67bc0d0d2429731919949ed451e823616f4907`

<a id="p1-upper197"></a>
## P1　格納プロパティの上限と算術の宣言尺度（2026-12-28 JST）

`codex/p1-plan-470e17a` の `11a53aa` から継続した。ローカル main は `470e17a`。
検証候補 `3fcb6ce300d3063af15d72f348f7eeb2f970982d`（tree `f7fb1b358f10938fea2a83ec62a150ee5b4d8340`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-upper197/3fcb6ce/open.csv)を参照。

### §4.16.5.1 D8～9、§20.21 SR1～2、§4.14.4.3

`1cb74d3` からの[整数 CAST の修正](HANDOFF.md#p1-int78)（`7514c59`、`5a62893`）を含む。
開放プロパティから INT（INT32）と INT64 への変換は、直接式、NEXT、符号、ABS、
MIN・MAX でも尺度 0。両版で[境界値 392 件と直接式・NEXT の 120 組](.local-work/p0/p1-upper197/3fcb6ce/integer-casts.log)、
[回帰](test/sql/query_minimum.sql)の `projected_integer_casts` 672 件を再検証した。D8 は合格。

IV011 の格納尺度は最大 16383。正確数の加減算は両項の尺度の最大値を取るので、
尺度 16383 の `$h` に対して `n.x+$h` の正確数成分は 16383 に確定する。
[プランナ](src/query/plan.c)は尺度の範囲を調べ、圧縮した積と NEXT でも判明した上限を保持する。
尺度 4 の `$p` なら `n.x*$p+$h` は上限 16387 で未確定、
`n.x*$p+($p*$h)` は 16387、`(n.x+$h)*(1/2)` は 17383 に確定する。
格納値をこの宣言尺度まで拡張する処理は加えていない。

[最初の試作](.local-work/p0/p1-limits195/README.md)は短い式で通ったが、
積の反復を含む回帰で両版とも失敗した。[修正後の計測](.local-work/p0/p1-bounds196/README.md)で
256 回、520 回の積の圧縮にも対応したことを確認した。
[配布モジュール](.local-work/p0/p1-upper197/3fcb6ce/limits197.log)では各版 `open_scale_limits` 1080 件、
うち両 flag 無診断 360 件、未確定の印を検査するもの 348 件。
[前候補との比較](.local-work/p0/p1-limit194/README.md)は各 480 件中 132 件で宣言が確定し、
156 件は未確定を保った。原値 72 件と値の尺度は一致した。
[台帳差分](.local-work/p0/p1-upper197/3fcb6ce/bookworm/delta.json)は D9 と §20.21 SR1 の
試験と根拠だけ。動的な型候補が残るため D9 と SR1～2 は部分判定を維持した。

### 次の判定　パラメーターからのプロパティ参照

[追加の計測](.local-work/p0/p1-wrapped198/README.md)は今回の配布用両版で実施した。
`RETURN $n.x+$h AS v` は両 flag 無診断で値は正しいが、尺度 16383 の `$h` でも宣言は未確定。
ノード・辺の参照を含む 1152 件のうち、同様の無診断例は 32 件。
直接 CAST を含む 288 件は GA05 があり 0A000 で拒否された。
プロパティを NEXT で先に投影した 96 件では整数 CAST 後の加算に成功した。
MATCH での格納値の取得と比較し、参照変数からの読み取り、単位極値、空入力、欠損値を調べる。
また、`COALESCE(n.x*$one,n.x*$one)+$h` など尺度 0 の要求パラメーターを含む
無診断の直接式 15 件は、リテラルなら GV65 となる場合がある。診断と型候補を別に照合する。

### 同一候補の検証

[照合記録](.local-work/p0/p1-upper197/3fcb6ce/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-upper197/3fcb6ce/icu197.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-upper197/3fcb6ce/verify-aux.log)各版 246 本、
[追加の数値試験](.local-work/p0/p1-upper197/3fcb6ce/scales.log)と[丸めの対照](.local-work/p0/p1-upper197/3fcb6ce/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-upper197/3fcb6ce/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,210 / 1,326 | 116 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,206 / 1,326 | 116 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-upper197/3fcb6ce/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,209、部分 116、未検証 0。追加対照は合格 1,205、部分 116、未検証 4。
追加の 1 件は §23.1 D9。今回、判定の変更はない。

[部分 116 件](.local-work/p0/p1-upper197/3fcb6ce/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,200・部分 114。[807 方向](.local-work/p0/p1-upper197/3fcb6ce/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-upper197/3fcb6ce/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-upper197/3fcb6ce/audits.log)、
[抽出した C コード](.local-work/p0/p1-upper197/3fcb6ce/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-upper197/3fcb6ce/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-upper197/3fcb6ce/type197.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-upper197/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 403.4 MiB を削除した。
[削除記録](.local-work/p0/p1-upper197/3fcb6ce/cleanup.json)、台帳、ログと検証スクリプトは保存した。
試作の中間生成物 95.4 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-upper197/storage71.sh)、[配布物](.local-work/p0/p1-upper197/supplement69.sh)、
[型比較](.local-work/p0/p1-upper197/type119.sh)、[libpq](.local-work/p0/p1-upper197/client127.sh)、
[集約の通知検査](.local-work/p0/p1-upper197/client133.sh)、[単位 AVG](.local-work/p0/p1-upper197/client135.sh)、[広い尺度](.local-work/p0/p1-upper197/client139.sh)、[集約の中間値](.local-work/p0/p1-upper197/client140.sh)、[極値と BOOL](.local-work/p0/p1-upper197/client144.sh)、[論理式と診断](.local-work/p0/p1-upper197/client147.sh)、[積と比較位置](.local-work/p0/p1-upper197/client151.sh)、[単位極値](.local-work/p0/p1-upper197/client154.sh)、[投影と変換](.local-work/p0/p1-upper197/client157.sh)、[グループ集約](.local-work/p0/p1-upper197/client159.sh)、[極値と比較相手](.local-work/p0/p1-upper197/client164.sh)、[長さと単位極値](.local-work/p0/p1-upper197/client169.sh)、[独立した算術式](.local-work/p0/p1-upper197/client174.sh)、[極値を含む比較](.local-work/p0/p1-upper197/client181.sh)、[積と集約](.local-work/p0/p1-upper197/client186.sh)、[固定の加減算](.local-work/p0/p1-upper197/client192.sh)、[格納尺度の上限](.local-work/p0/p1-upper197/client197.sh)、[補助監査](.local-work/p0/p1-upper197/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `e50606cd6b22edc11b35b389e50fd5b25629609071161a1d083c158a3c201c20`
- ソースアーカイブ `27df9207605e004a68afd2fc98d8d049db13808ae10f581ed0cf3603ea368cb1`
- 実行入力 `c8a2642013b18db18aadbf517e1fbd21d17e9c916b9b968a67f78a5413c56e52`
- 台帳入力 `bfe0edec2e1ceee7a74ea30e701efe5e4cf327d1e8ce55971cb1a99c0218ce1c`
- [証拠一覧](.local-work/p0/p1-upper197/evidence.sha256) `82b8ed525da4e7f71b0393de856a3422649008787df899edae94cb7499f27f22`

<a id="p1-add192"></a>
## P1　開放プロパティと要求パラメーターを含む加減算（2026-12-28 JST）

`codex/p1-plan-470e17a` の `8068589` から継続した。ローカル main は `470e17a`。
検証候補 `8c805801a4fe3a11317cdeddd01678245ed49daa`（tree `b13047eedaf46f1185e37247dea9725ff35ff7ac`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-add192/8c80580/open.csv)を参照。

### §4.16.5.1 D9、§4.16.5.2、§4.17.1～2、§20.4 SR3、§20.21 SR1

要求パラメーターは静的なサイトで、型はその呼び出しの辞書で決まる。
[前回の負尺度の記録](.local-work/p0/p1-dimensions187/README.md)には BOOL を算術に渡す
拒否例と旧 JSONB グラフが含まれていた。型付き開放グラフで再調査したところ、
`n.x/2` に尺度 4 の `$p` を 520 回足すと値の尺度は 1000 なのに宣言は未確定だった。
`1+n.x/2` のような短い式でも右項にプロパティがあると同じ圧縮処理を通る。

[プランナ](src/query/plan.c)は固定の加減算で先頭の式と後続の各項を使う。
各項内で積と商の順序を保ち、その後で最大尺度を取る。
`1+$p*n.x/2` は 1000、`1+n.x/2*$p` は 1004。演算の評価順や NULL 時の処理は変更していない。
[修正前](.local-work/p0/p1-parameter190/README.md)と[試作](.local-work/p0/p1-add191/README.md)で
252 件中 126 件は列宣言だけが変わった。項数制限 54000 の 9 件は成功数に含めない。
[SQL 回帰](test/sql/query_minimum.sql)の `parameter_sum_scales` は修正前の両版で尺度の未確定を検出した。
[配布用両版](.local-work/p0/p1-add192/8c80580/sum192.log)で各 468 件（両 flag 無診断 234 件）と
静的な数値式 80 件、LIMIT 0 でも BOOL を拒否する 2 件が通過した。
[従来の追加試験](.local-work/p0/p1-add192/8c80580/extreme115.log)でも、商の後に 0 を 254 回・256 回
加える計 80 組で、符号の有無を問わず宣言尺度が 1000 に確定した。
以前の照合スクリプトはこの差を想定していなかった。両版で対象の 80 組に限って型名の変更を検査し、
値、機能フラグ、その他の列は前候補と一致することを確認した。
[台帳差分](.local-work/p0/p1-add192/8c80580/bookworm/delta.json)は D9・§20.4 SR3・§20.21 SR1 の
試験と根拠のみ。共有プログラムや動的な型候補の網羅性が未確定なので、3 件とも部分判定を維持した。

### 次の判定　IV011 の格納尺度と演算結果の上限

[追加の計測](.local-work/p0/p1-mixed193/README.md)では異なる尺度の候補を持つ CASE や COALESCE で
括弧の位置による宣言の差を観察した。グラフを指定する flag は GV65 を報告した。
[配布用両版の追試](.local-work/p0/p1-limit194/README.md)では各 480 件と原値の対照 72 件を確認した。
尺度 16383 の引数 `$h` に対する `n.x+$h` と `$h-n.x` は両 flag 無診断でも 16383/未確定。
尺度 16382 と 16383、整数として選ばれる値と小数部分の最終桁が非ゼロの値を区別する。
§4.14.4.3 と §20.21 SR1 を照合し、格納可能な正確数の尺度が 16383 以下であることから
結果尺度を一意に決められる範囲を調べる。積を含む中間式の尺度は 16383 を超え得る。

### 同一候補の検証

[照合記録](.local-work/p0/p1-add192/8c80580/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-add192/8c80580/icu192.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-add192/8c80580/verify-aux.log)各版 246 本、
[追加の数値試験](.local-work/p0/p1-add192/8c80580/scales.log)と[丸めの対照](.local-work/p0/p1-add192/8c80580/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-add192/8c80580/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,210 / 1,326 | 116 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,206 / 1,326 | 116 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-add192/8c80580/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,209、部分 116、未検証 0。追加対照は合格 1,205、部分 116、未検証 4。
追加の 1 件は §23.1 D9。今回、判定の変更はない。

[部分 116 件](.local-work/p0/p1-add192/8c80580/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,200・部分 114。[807 方向](.local-work/p0/p1-add192/8c80580/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-add192/8c80580/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-add192/8c80580/audits.log)、
[抽出した C コード](.local-work/p0/p1-add192/8c80580/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-add192/8c80580/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-add192/8c80580/type192.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-add192/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 403.3 MiB を削除した。
[削除記録](.local-work/p0/p1-add192/8c80580/cleanup.json)、台帳、ログと検証スクリプトは保存した。
試作の中間生成物 91.3 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-add192/storage71.sh)、[配布物](.local-work/p0/p1-add192/supplement69.sh)、
[型比較](.local-work/p0/p1-add192/type119.sh)、[libpq](.local-work/p0/p1-add192/client127.sh)、
[集約の通知検査](.local-work/p0/p1-add192/client133.sh)、[単位 AVG](.local-work/p0/p1-add192/client135.sh)、[広い尺度](.local-work/p0/p1-add192/client139.sh)、[集約の中間値](.local-work/p0/p1-add192/client140.sh)、[極値と BOOL](.local-work/p0/p1-add192/client144.sh)、[論理式と診断](.local-work/p0/p1-add192/client147.sh)、[積と比較位置](.local-work/p0/p1-add192/client151.sh)、[単位極値](.local-work/p0/p1-add192/client154.sh)、[投影と変換](.local-work/p0/p1-add192/client157.sh)、[グループ集約](.local-work/p0/p1-add192/client159.sh)、[極値と比較相手](.local-work/p0/p1-add192/client164.sh)、[長さと単位極値](.local-work/p0/p1-add192/client169.sh)、[独立した算術式](.local-work/p0/p1-add192/client174.sh)、[極値を含む比較](.local-work/p0/p1-add192/client181.sh)、[積と集約](.local-work/p0/p1-add192/client186.sh)、[固定の加減算](.local-work/p0/p1-add192/client192.sh)、[補助監査](.local-work/p0/p1-add192/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `8bdccef3c876ab358cd8a61e94cf7dbd8346d1bab0dda1a2b4f5bb32c534e53e`
- ソースアーカイブ `586ce973278f0872315bdfca79eae659d0c7818a43bc6de2b158bfff5c3a5111`
- 実行入力 `13914aab185f3773d26a54f9cff11f6102d1d8e59fcdaa4c07b736b91f6cb841`
- 台帳入力 `9c0ddd48476e451827196aba6bacfabca44dba16aab8bfb29db42b930ccd23ac`
- [証拠一覧](.local-work/p0/p1-add192/evidence.sha256) `a92f1489476c6961b2af0cb1805773e0c64e410f7bbe5ef1dfee31c1da856082`

<a id="p1-factor186"></a>
## P1　動的な積に含まれる文字数と集約の宣言尺度（2026-12-28 JST）

`codex/p1-plan-470e17a` の `9b09a06` から継続した。ローカル main は `470e17a`。
検証候補 `d084ed61676364c13c875619aa3224bdcae61c3b`（tree `75fc993df1a7a677692b1312d76b93d4de6bfe77`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-factor186/d084ed6/open.csv)を参照。

### §4.16.5.1 D8～9 と §20.21 SR2　開放プロパティの整数 CAST

`1cb74d3` 以降の[型解決の修正](HANDOFF.md#p1-int78)（`7514c59`）と投影後の変換（`5a62893`）を含む。
属性参照にまとめた CAST でも、変換先の INT（INT32）と INT64 は尺度 0 のまま。
直接式、NEXT、符号、ABS、MIN、MAX の宣言型と実行値を区別して検査した。
[配布用両版](.local-work/p0/p1-factor186/d084ed6/integer-casts.log)で各 392 件と
直接式・NEXT の 120 組を再検証した。D8 は合格。
[以前に観測した比較先の型](.local-work/p0/p1-open182/README.md)については未解決。

### §20.9 SR7(b)・SR8(c)～(d)、§20.21 SR1～2、§20.22 SR1

[プランナ](src/query/plan.c)は積の因子に COUNT、文字数、グループ極値、
SUM、AVG がある場合にそれぞれの宣言を参照する。NEXT の後に集約する場合も入力行の型を使う。
`COUNT(*)*(n.x/2)` なら正確数成分の尺度は 0 + 1000。尺度 3 の正確数の SUM を使うと
1003、AVG なら 1022 になる。尺度 15383 の MIN で確定する 16383 と、
生の開放プロパティを掛けたときの上限 16383 は未確定の印で区別した。

[回帰](test/sql/query_minimum.sql)の `product_factor_scales` は
左右交換、符号、空入力と近似数の実値を含め 528 件。両 flag 無診断 84 件。
[配布モジュール](.local-work/p0/p1-factor186/d084ed6/factors186.log)の両版で再検証した。
[追加計測](.local-work/p0/p1-reductions185/README.md)の 396 件中、
COUNT と文字数と極値だけを直した試作から SUM・AVG の尺度 96 件が変化した。
値・行数・機能フラグは同じ。無型極値の比較先と整数 CAST は前回の残件も含めて追試した。
[台帳差分](.local-work/p0/p1-factor186/d084ed6/bookworm/delta.json)は 6 規則の試験と根拠。
§20.9 SR7 と §20.22 SR1 は合格、§20.9 SR8、§20.21 SR1～2、§4.16.5.1 D9 は部分判定を維持。

### 次の判定　§4.16.5.1 D9 の数値記述子

[配布用両版](.local-work/p0/p1-names188/README.md)で見出しを各 1,248 件計測した。
両 flag 無診断の直接式 192 件は NEXT の両配置でも同じ宣言だった。
試験関数が数値記述子を取得できなかった 180 件はすべて精度と尺度を省略した DECIMAL への CAST。
§18.9 SR39(c) の尺度は 0。GA05 と GV17 の任意機能であり、最低適合の反例には数えない。
[計測用ビルド](.local-work/p0/p1-dimensions187/README.md)で対象 SQL 11 本の計画を
6 箇所で調べ、両版で各 243 回、尺度 -1 を観察した。受理前の式や重複も含む。
[配布用両版での追試](.local-work/p0/p1-record189/README.md)各 240 件では、
レコードの `x.v+0` と `x.v*1` の 28 件で実行値は 1 でも検査関数が宣言を取得できない。
先に `x.v` を NEXT に渡した 14 件では尺度 0 または 2 が得られた。
GQ09・GV45 を含むので、最低適合の調査はパラメーターを含む式のうち必須範囲の特定から続ける。

### 同一候補の検証

[照合記録](.local-work/p0/p1-factor186/d084ed6/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-factor186/d084ed6/icu186.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-factor186/d084ed6/verify-aux.log)各版 246 本、
[追加の数値試験](.local-work/p0/p1-factor186/d084ed6/scales.log)と[丸めの対照](.local-work/p0/p1-factor186/d084ed6/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-factor186/d084ed6/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,210 / 1,326 | 116 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,206 / 1,326 | 116 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-factor186/d084ed6/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,209、部分 116、未検証 0。追加対照は合格 1,205、部分 116、未検証 4。
追加の 1 件は §23.1 D9。今回、判定の変更はない。

[部分 116 件](.local-work/p0/p1-factor186/d084ed6/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,200・部分 114。[807 方向](.local-work/p0/p1-factor186/d084ed6/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-factor186/d084ed6/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-factor186/d084ed6/audits.log)、
[抽出した C コード](.local-work/p0/p1-factor186/d084ed6/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-factor186/d084ed6/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-factor186/d084ed6/type186.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-factor186/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 403.3 MiB を削除した。
[削除記録](.local-work/p0/p1-factor186/d084ed6/cleanup.json)、台帳、ログと検証スクリプトは保存した。
試作の中間生成物 160.0 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-factor186/storage71.sh)、[配布物](.local-work/p0/p1-factor186/supplement69.sh)、
[型比較](.local-work/p0/p1-factor186/type119.sh)、[libpq](.local-work/p0/p1-factor186/client127.sh)、
[集約の通知検査](.local-work/p0/p1-factor186/client133.sh)、[単位 AVG](.local-work/p0/p1-factor186/client135.sh)、[広い尺度](.local-work/p0/p1-factor186/client139.sh)、[集約の中間値](.local-work/p0/p1-factor186/client140.sh)、[極値と BOOL](.local-work/p0/p1-factor186/client144.sh)、[論理式と診断](.local-work/p0/p1-factor186/client147.sh)、[積と比較位置](.local-work/p0/p1-factor186/client151.sh)、[単位極値](.local-work/p0/p1-factor186/client154.sh)、[投影と変換](.local-work/p0/p1-factor186/client157.sh)、[グループ集約](.local-work/p0/p1-factor186/client159.sh)、[極値と比較相手](.local-work/p0/p1-factor186/client164.sh)、[長さと単位極値](.local-work/p0/p1-factor186/client169.sh)、[独立した算術式](.local-work/p0/p1-factor186/client174.sh)、[極値を含む比較](.local-work/p0/p1-factor186/client181.sh)、[積と集約](.local-work/p0/p1-factor186/client186.sh)、[補助監査](.local-work/p0/p1-factor186/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `84fd13653385207f9f592cf055b4c678424da66b2ec99c17a7d9c1d93f4e65ea`
- ソースアーカイブ `900b58a942c0b0a3428f9210f24572bfa746b0df63784ea652803e6101d96e9e`
- 実行入力 `c7cee9f58248a472225efeaffefe39c064a5105deb08f03748aea1dc5447db39`
- 台帳入力 `9ce3711bced5be933fde5fa722881a37374cc059ed187232673dca0597250223`
- [証拠一覧](.local-work/p0/p1-factor186/evidence.sha256) `e94c0b0b556a12a2ed9fbc53ddb0f476689c9e695454382f3a5d0f5b911eb027`

<a id="p1-peer181"></a>
## P1　符号付き極値を比較するときの数値型（2026-12-28 JST）

`codex/p1-plan-470e17a` の `29b0a62` から継続した。ローカル main は `470e17a`。
検証候補 `0ea25e05332eaf752bee6e21bafd77de4dd6769e`（tree `c7314b5b6c0adcccd09969375a5d6f00f948ffed`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-peer181/0ea25e0/open.csv)を参照。

### §19.3、§20.9 SR6・SR8(c)、§20.21 SR2～3、§21.2 SR67、§22.13～14

[プランナ](src/query/plan.c)は比較の両辺を調べる。無型の NULL と単位極値しかない場合、
ID085 の BOOL を算術に使えない。`-NULL=MAX(NULL)` は空入力でも 42000、
`NULL=MAX(NULL)` は比較可能。比較可能性だけでは数値型の一致までは求められない。
本実装では独立に確定する相手の数値型を NULL 許容にして使う。
`-MIN(NULL)=1/2` の場合、直接の引数、極値、単項符号で尺度 1000 を検査した。
二項式の結果から入力の尺度を逆算する場合は未確定。

[SQL](test/sql/query_minimum.sql)と[宣言型の検査](test/types.c)を追加した。
[配布用両版](.local-work/p0/p1-peer181/0ea25e0/peers181.log)では各版 12,192 件。
型付き相手 9,024 件中 6,720 件は両 flag 無診断。両辺を入れ替える 3,168 件では
1,584 件が 42000、残りは真理値 NULL または空入力。従来の試験や任意機能も含む。
[既存対照](.local-work/p0/p1-peer181/0ea25e0/extra-check.log)の 2,496 件中、新たに符号を拒否した 144 件を確認した。
[試作との比較](.local-work/p0/p1-peer180/README.md)では 576 件中 544 件の宣言を新たに確認した。
[台帳の変更](.local-work/p0/p1-peer181/0ea25e0/bookworm/delta.json)は 7 規則の試験と根拠のみ。

### 整数 CAST の再確認と次の判定

`1cb74d3` 後の `7514c59` と `5a62893` の修正を含む同一候補で、
[整数 CAST](.local-work/p0/p1-peer181/0ea25e0/integer-casts.log)の各版 392 件（値 256、範囲外 136）、
直接式と NEXT の 120 組、projected_integer_casts の 672 件を再検証した。
[追加実測](.local-work/p0/p1-open182/README.md)でも INT と INT64 の宣言尺度は符号、ABS、MIN、MAX を含む 40 件で 0。
一方、これを比較相手にした無型極値の 160 件中 96 件で、比較先の期待型は未確認。
型試験関数の失敗と、すべて真理値 NULL になった実行結果は区別する。
§4.16.5.1 D8 は合格、D9 と §20.21 SR2 は部分判定のまま。

次は §20.9 SR7(b)・SR8(c)、§20.21 SR1～2 と §20.22 SR1 を照合する。
`COUNT(*)*(n.x/2)` などで直接式は未確定、各因子を NEXT で渡すと尺度 1000。
[次の試作](.local-work/p0/p1-scales183/README.md)では 216 件中 68 件の尺度が変わった。
後続の OPTIONAL MATCH がある形では、そのうち 20 件は両 flag 無診断。
試作と回帰案 184 件は Git 未反映。今回の検証合格には加えない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-peer181/0ea25e0/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-peer181/0ea25e0/icu181.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-peer181/0ea25e0/verify-aux.log)各版 246 本、
[追加の数値試験](.local-work/p0/p1-peer181/0ea25e0/scales.log)と[丸めの対照](.local-work/p0/p1-peer181/0ea25e0/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-peer181/0ea25e0/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,210 / 1,326 | 116 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,206 / 1,326 | 116 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-peer181/0ea25e0/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,209、部分 116、未検証 0。追加対照は合格 1,205、部分 116、未検証 4。
追加の 1 件は §23.1 D9。今回、判定の変更はない。

[部分 116 件](.local-work/p0/p1-peer181/0ea25e0/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,200・部分 114。[807 方向](.local-work/p0/p1-peer181/0ea25e0/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-peer181/0ea25e0/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-peer181/0ea25e0/audits.log)、
[抽出した C コード](.local-work/p0/p1-peer181/0ea25e0/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-peer181/0ea25e0/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-peer181/0ea25e0/type181.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-peer181/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 403.3 MiB を削除した。
[削除記録](.local-work/p0/p1-peer181/0ea25e0/cleanup.json)、台帳、ログと検証スクリプトは保存した。
試作の中間生成物 146.4 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-peer181/storage71.sh)、[配布物](.local-work/p0/p1-peer181/supplement69.sh)、
[型比較](.local-work/p0/p1-peer181/type119.sh)、[libpq](.local-work/p0/p1-peer181/client127.sh)、
[集約の通知検査](.local-work/p0/p1-peer181/client133.sh)、[単位 AVG](.local-work/p0/p1-peer181/client135.sh)、[広い尺度](.local-work/p0/p1-peer181/client139.sh)、[集約の中間値](.local-work/p0/p1-peer181/client140.sh)、[極値と BOOL](.local-work/p0/p1-peer181/client144.sh)、[論理式と診断](.local-work/p0/p1-peer181/client147.sh)、[積と比較位置](.local-work/p0/p1-peer181/client151.sh)、[単位極値](.local-work/p0/p1-peer181/client154.sh)、[投影と変換](.local-work/p0/p1-peer181/client157.sh)、[グループ集約](.local-work/p0/p1-peer181/client159.sh)、[極値と比較相手](.local-work/p0/p1-peer181/client164.sh)、[長さと単位極値](.local-work/p0/p1-peer181/client169.sh)、[独立した算術式](.local-work/p0/p1-peer181/client174.sh)、[極値を含む比較](.local-work/p0/p1-peer181/client181.sh)、[補助監査](.local-work/p0/p1-peer181/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `515053f9643d0cf0960998b786c243359e1df94c1eec4ebcc92039d456ebd5c2`
- ソースアーカイブ `f7434c8bb8654d0310ee565ee919b60229acdeb34f1a8c7a7b0f9e08080d026e`
- 実行入力 `e5a70c8c32ce940b37d504459d2605cb4bf5ce95a4746ba8882619f67f9c4f2c`
- 台帳入力 `21f145d7f8e3d4bd15527b92dbd32cf9f7b1c7883315df6a65692735b0966a22`
- [証拠一覧](.local-work/p0/p1-peer181/evidence.sha256) `d0f2e81573e18d435fdec498b19100f864b8972abdadb7cc14eb5caa97c5337c`

<a id="p1-root174"></a>
## P1　独立した算術式と文字数の入力（2026-12-28 JST）

`codex/p1-plan-470e17a` の `96c5cc8` から継続した。ローカル main は `470e17a`。
検証候補 `6a565b049925daaea6e78492202b7a854c2a4db7`（tree `115420a0b34a8b9215d0b9c80907706f5e26ff12`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[部分判定の一覧](.local-work/p0/p1-root174/6a565b0/open.csv)を参照。

### §20.21 SR1～3、§20.9 SR6・SR8(c)、§21.2 SR67、§20.24 SR1、§4.17.4.3 L1.1・L1.2

[プランナ](src/query/plan.c)で単位 MIN・MAX の参照を解決した後に、独立した算術式の入力を検査する。
射影の既定型はオペランドの宣言を決めない。無型の極値だけでは数値型を決められず、
ID085 の BOOL で算術を行えない。`-MIN(NULL)` と `MAX(NULL)/NULL` は整列キーや空入力でも 42000。
数値の相手がある加算、型付き NULL と COUNT を区別した。

CHAR_LENGTH の引数に文字列関数や文字列の単位極値を挟んだ場合も、
成功時の文字数に値があるかを調べ、外側の LEFT・RIGHT の宣言に反映する。
内側の長さや連結の最後の項が NULL になる場合と区別する。長さが実際に NULL の場合に
§20.24 SR1 の宣言と GR1(c) の実行値をどう整合させるかは未確定。

[回帰](test/sql/query_minimum.sql)と[配布用両版](.local-work/p0/p1-root174/6a565b0/roots174.log)で
算術 200 件（型違反 100、成功 100）、文字列 162 件、入力の STRING と文字数の INT32 の宣言 42 件を検査。
計 404 件に従来の 48 件を含む。[対照](.local-work/p0/p1-roots173/README.md)は重複・任意機能を含み、
[台帳の差分](.local-work/p0/p1-root174/6a565b0/bookworm/delta.json)は 9 規則の試験と根拠のみ。
[整数 CAST](.local-work/p0/p1-root174/6a565b0/integer-casts.log)の各版 392 件と直接式・NEXT の 120 組も再検証した。
§4.16.5.1 D8 は合格、D9 と §20.21 SR2 は部分判定のまま。

### 次の判定　比較両辺の無型算術と符号付き極値

[6a565b0 の配布用両版との比較](.local-work/p0/p1-comparison175/README.md)では、
`-MIN(NULL)=NULL` と `-NULL=MAX(NULL)` が無診断で成功した。§19.3、§20.9 SR8(c)、
§20.21 SR2～3 と §21.2 SR67 に照らし、比較両辺に具体型がなく算術を含む場合は
42000 とする案を検証した。6 演算子の左右両方向で 3,168 件中 1,440 件が新たに拒否された。
`NULL=MIN(NULL)` と数値の比較相手は区別する。極値を囲む数値用の括弧は §20.1 SR7 を別に確認する。

[宣言の計測](.local-work/p0/p1-operand176/README.md)と[単項符号の試作](.local-work/p0/p1-signed177/README.md)で
840 件中 28 件の引数、極値、符号付きの式に比較相手の数値型が付いた。二項算術の 84 件は
外側が数値でも引数は NULL 型、極値は ANY のまま。結果型からの逆算は保留する。
[組合せの差分と回帰案](.local-work/p0/p1-peers178/README.md)で旧成功対照を拒否側に移し、
両版で query_minimum の全出力を確認した。これらの試作は Git 未反映で、4 構成の合格に含めない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-root174/6a565b0/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-root174/6a565b0/icu174.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-root174/6a565b0/verify-aux.log)各版 246 本、
[追加の数値試験](.local-work/p0/p1-root174/6a565b0/scales.log)と[丸めの対照](.local-work/p0/p1-root174/6a565b0/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-root174/6a565b0/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,210 / 1,326 | 116 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,206 / 1,326 | 116 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-root174/6a565b0/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,209、部分 116、未検証 0。追加対照は合格 1,205、部分 116、未検証 4。
追加の 1 件は §23.1 D9。今回、判定の変更はない。

[部分 116 件](.local-work/p0/p1-root174/6a565b0/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,200・部分 114。[807 方向](.local-work/p0/p1-root174/6a565b0/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-root174/6a565b0/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-root174/6a565b0/audits.log)、
[抽出した C コード](.local-work/p0/p1-root174/6a565b0/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-root174/6a565b0/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-root174/6a565b0/type174.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-root174/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 403.2 MiB を削除した。
[削除記録](.local-work/p0/p1-root174/6a565b0/cleanup.json)、台帳、ログと検証スクリプトは保存した。
試作の中間生成物 235.0 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-root174/storage71.sh)、[配布物](.local-work/p0/p1-root174/supplement69.sh)、
[型比較](.local-work/p0/p1-root174/type119.sh)、[libpq](.local-work/p0/p1-root174/client127.sh)、
[集約の通知検査](.local-work/p0/p1-root174/client133.sh)、[単位 AVG](.local-work/p0/p1-root174/client135.sh)、[広い尺度](.local-work/p0/p1-root174/client139.sh)、[集約の中間値](.local-work/p0/p1-root174/client140.sh)、[極値と BOOL](.local-work/p0/p1-root174/client144.sh)、[論理式と診断](.local-work/p0/p1-root174/client147.sh)、[積と比較位置](.local-work/p0/p1-root174/client151.sh)、[単位極値](.local-work/p0/p1-root174/client154.sh)、[投影と変換](.local-work/p0/p1-root174/client157.sh)、[グループ集約](.local-work/p0/p1-root174/client159.sh)、[極値と比較相手](.local-work/p0/p1-root174/client164.sh)、[長さと単位極値](.local-work/p0/p1-root174/client169.sh)、[独立した算術式](.local-work/p0/p1-root174/client174.sh)、[補助監査](.local-work/p0/p1-root174/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `983ce8e904f48d74da03932f8318d23f130535fd4b07e03ec58d844540ae37e4`
- ソースアーカイブ `591b9c1d96bbac522234bacb2b35b070023df21409764a2384d3adb14fb8e1e4`
- 実行入力 `e3fc2c101292b8718e5d8dcc183ff1a8017ec3bf4df0683ffddb2f59a66c6220`
- 台帳入力 `158ca86affceb94b10cb59a04f7676c3e6c20e9e919794ff04846e9b6d8baee8`
- [証拠一覧](.local-work/p0/p1-root174/evidence.sha256) `4868656035b4951ed4aa2f5a865ba350df137a2c241a90159576595566f9571f`

<a id="p1-length169"></a>
## P1　LEFT・RIGHT の長さと単位極値（2026-12-28 JST）

`codex/p1-plan-470e17a` の `29c86d2` から継続した。ローカル main は `470e17a`。
検証候補 `9bccc5b7aae5d320bd7fefef7d47bf119104dcdf`（tree `0cd7eaf7e82c077230d78947b5d4a3a8568226fd`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[残件](.local-work/p0/p1-length169/9bccc5b/open.csv)を参照。

### §20.24 SR1、§20.9 SR6・SR8(c)、§20.21 SR3 と §21.2 SR67

[プランナ](src/query/plan.c)で LEFT・RIGHT の長さを検査するときに限り、
単位 MIN・MAX の無型の引数をたどる。数値族の指定だけでは具体型を選べない。
`MIN(NULL)`、`-MAX((NULL))`、`MIN(NULL)+NULL` では ID085 の既定 BOOL は数値にならず、
空入力の整列でも 42000 とする。数値の相手がある `MIN(NULL)+1`、型付きの引数と COUNT を区別した。
明示的な GROUP BY () を付けた MIN(NULL) の対照では NULL を返した。§16.15 の GQ15 に当たり、最低適合には算入しない。

§4.17.4.3 IW022 では CHAR_LENGTH の引数を調べ、`COALESCE(NULL,'x')` のように
成功時に必ず値がある場合、非 NULL の文字列元の宣言を維持した。
ELSE のない CASE、NULL 許容の文字列元、未評価の枝と到達時の 22G03 を対照とした。
COALESCE と CHAR_LENGTH 自体の宣言に変更はない。長さが実際に NULL の場合は
§20.24 GR1(c) の実行値と SR1 による宣言型の整合が未確定。

[回帰](test/sql/query_minimum.sql)と[両版での照合](.local-work/p0/p1-length169/9bccc5b/slice169.log)では
各版で極値 460 件中 280 件が 42000、180 件が成功。文字数 48 件はキーと結果の宣言を確認した。
パラメーター 384 件では成功 232、型違反 128、負の長さ 24 を確認した。
この計 892 件とは別に、共有 EXISTS の各見出しを独立に計画した対照と比較した。
[追加検査](.local-work/p0/p1-length168/README.md)は重複を含む。
長い加算 40 件の 54000 は合格に加えない。
[台帳の差分](.local-work/p0/p1-length169/9bccc5b/bookworm/delta.json)は 7 規則の試験と根拠のみ。
§4.17.4.3 L1.1・L1.2 を含め、すべて部分判定。

[開放プロパティの整数 CAST](.local-work/p0/p1-length169/9bccc5b/integer-casts.log)も各版で
境界 392 件と直接式・NEXT の 120 組を再確認した。§4.16.5.1 D8 は合格を維持し、
D9 と §20.21 SR2 は部分判定を維持した。

### 次の判定　§20.21 SR1～3 と独立した算術式、§20.22～24 と文字数

[両版での観測](.local-work/p0/p1-wrappers170/README.md)では、`RETURN -NULL AS v` は
42000 だが `RETURN -MIN(NULL) AS v` は numeric の NULL を返した。
[射影の既定型を切り分けた試作](.local-work/p0/p1-roots171/README.md)で、単位極値を解決した後、
算術式全体に付く既定型の印を除いて入力を検査すると、598 件中 140 件が 42000 に変化。
両 flag 無診断が 100 件、NEXT は GQ20 の対照 40 件。比較相手や数値入力がある場合と区別する。

`CHAR_LENGTH(UPPER(COALESCE(NULL,'x')))` や文字列の単位極値を挟むと
実行値が同じでも外側の宣言が NULL 許容に戻った。
[組合せの試作と回帰案](.local-work/p0/p1-strings172/README.md)で
1,920 件中 300 件（GF06 の対照 60 件を含む）と別の 600 件中 96 件が非 NULL 宣言に変化。
両版で 346 件の回帰案も実行した。各試作は Git 未反映。4 構成の検証と合格には含めない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-length169/9bccc5b/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-length169/9bccc5b/icu169.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-length169/9bccc5b/verify-aux.log)各版 246 本、
[追加の数値試験](.local-work/p0/p1-length169/9bccc5b/scales.log)と[丸めの対照](.local-work/p0/p1-length169/9bccc5b/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-length169/9bccc5b/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,210 / 1,326 | 116 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,206 / 1,326 | 116 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-length169/9bccc5b/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,209、部分 116、未検証 0。追加対照は合格 1,205、部分 116、未検証 4。
追加の 1 件は §23.1 D9。今回、判定の変更はない。

[部分 116 件](.local-work/p0/p1-length169/9bccc5b/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,200・部分 114。[807 方向](.local-work/p0/p1-length169/9bccc5b/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-length169/9bccc5b/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-length169/9bccc5b/audits.log)、
[抽出した C コード](.local-work/p0/p1-length169/9bccc5b/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-length169/9bccc5b/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-length169/9bccc5b/type169.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-length169/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 403.2 MiB を削除した。
[削除記録](.local-work/p0/p1-length169/9bccc5b/cleanup.json)、台帳、ログと検証スクリプトは保存した。
試作の中間生成物 189.8 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-length169/storage71.sh)、[配布物](.local-work/p0/p1-length169/supplement69.sh)、
[型比較](.local-work/p0/p1-length169/type119.sh)、[libpq](.local-work/p0/p1-length169/client127.sh)、
[集約の通知検査](.local-work/p0/p1-length169/client133.sh)、[単位 AVG](.local-work/p0/p1-length169/client135.sh)、[広い尺度](.local-work/p0/p1-length169/client139.sh)、[集約の中間値](.local-work/p0/p1-length169/client140.sh)、[極値と BOOL](.local-work/p0/p1-length169/client144.sh)、[論理式と診断](.local-work/p0/p1-length169/client147.sh)、[積と比較位置](.local-work/p0/p1-length169/client151.sh)、[単位極値](.local-work/p0/p1-length169/client154.sh)、[投影と変換](.local-work/p0/p1-length169/client157.sh)、[グループ集約](.local-work/p0/p1-length169/client159.sh)、[極値と比較相手](.local-work/p0/p1-length169/client164.sh)、[長さと単位極値](.local-work/p0/p1-length169/client169.sh)、[補助監査](.local-work/p0/p1-length169/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `c4fb8932fd2cf81c38c35287854ed8d77ed52613aeb774ea502ddef775d394d7`
- ソースアーカイブ `33b1ce539134029ad1b5f62d2226bceb32fb900b79e8b123cd412cfd22ab522f`
- 実行入力 `f3dbdf5e4e43d09c51d3631be63ab68fc6ab3f8b0ae16e9abffd59c55c35d2df`
- 台帳入力 `8d10f774b91060d7d5d055d3301a789ac4c9e6fd70997dbfa51a2064ad881dac`
- [証拠一覧](.local-work/p0/p1-length169/evidence.sha256) `520fea1d47a677c4b0681ca2d9cc5773ffc42bed8a4524ecbb3d1a49fdbf564b`

<a id="p1-ext-peer164"></a>
## P1　単位極値と比較相手の文脈型（2026-12-28 JST）

`codex/p1-plan-470e17a` の `0aaf338` から継続した。ローカル main は `470e17a`。
検証候補 `39404727f8ce91a32b1e3b9053643ee34aad91a7`（tree `9b69334753664c4c85b017f434b6a170d6a475cd`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[残件](.local-work/p0/p1-ext-peer164/3940472/open.csv)を参照。

### §20.9 SR6・SR8(c)、§21.2 SR67、§19.3 と §22.13～14

[比較相手の事前観測](.local-work/p0/p1-argument161/README.md)で、
`MIN(NULL)=1` の出力が BOOL でも引数と極値の宣言が未確定だった。
[プランナ](src/query/plan.c)は単位 MIN・MAX の直接の NULL と括弧付き NULL に、
単独の比較で確定する数値・文字列リテラルまたは明示 CAST の NULL 許容型を伝える。
数値の相手に付いた単項符号は一次式の宣言を保つ。比較相手の寸法を採るのは
[既存の文脈型付け方針](docs/iso_24_2_ja.md)であり、比較可能性だけでは寸法まで決まらない。
両辺とも無型なら ID085 の NULL 許容 BOOL を使う。

[回帰](test/sql/query_minimum.sql)の extremum_typed_peers は両方向の 6 演算子を扱う。
[検査関数](test/types.c)は引数と極値の宣言がどちらも文脈型と一致し、暗黙に既定型を使わず、
物理型が JSONB のまま、外側は NULL 許容 BOOL となることを検査する。
[配布用両版](.local-work/p0/p1-ext-peer164/3940472/peers164.log)の各 2,304 件中、
両 flag 無診断は 960 件。明示 CAST や GL04 は任意機能の対照。
extremum_fixed_arguments は 96 件。型付き NULL の数値と文字列は、実値によらず 48 件が GA04 と 42000。
両試験の NULL 除去警告は各版計 2,352 件。
[計測関数を追加した試験](.local-work/p0/p1-ext-peer163/README.md)では各 576 件中
224 件の宣言が確定し、BOOL と型付き引数の計 352 件は不変。別ビルドの結果は加算しない。
[台帳の差分](.local-work/p0/p1-ext-peer164/3940472/bookworm/delta.json)は 3 規則の試験と根拠のみ。
複数 WHEN、IS NORMALIZED、選択式からの逆方向の型付けは未確定。

### 次の判定　§20.24 SR1 と無型の長さ

[配布用両版での観測](.local-work/p0/p1-slice165/README.md)では
`LEFT('ab',NULL)` は 42000 だが、`LEFT('ab',MIN(NULL))` は NULL を返す。
長さは数値式だが数値族の指定だけでは §21.2 SR67 の具体型を得られない。
[算術も調べる試作](.local-work/p0/p1-length167/README.md)では、無型の極値と NULL の加算と、
数値を含む加算を切り分けた。両版で 560 件中 260 件が 42000 に変化。長い加算 40 件は
項数制限 54000 となり判定を保留した。型付きパラメーター 384 件は不変。
[CHAR_LENGTH と COALESCE の別試作](.local-work/p0/p1-char166/README.md)では
504 件中 24 件で実行値は同じままキーと射影が非 NULL になった。
§4.17.4.3 IW022 の判定と、長さが NULL の場合の GR1(c) を別々に確認する。
試作は候補に未反映。重複のある予備観測と部分判定を合格には含めない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-ext-peer164/3940472/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-ext-peer164/3940472/icu164.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-ext-peer164/3940472/verify-aux.log)各版 246 本、
[追加の数値試験](.local-work/p0/p1-ext-peer164/3940472/scales.log)と[丸めの対照](.local-work/p0/p1-ext-peer164/3940472/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-ext-peer164/3940472/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,210 / 1,326 | 116 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,206 / 1,326 | 116 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-ext-peer164/3940472/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,209、部分 116、未検証 0。追加対照は合格 1,205、部分 116、未検証 4。
追加の 1 件は §23.1 D9。今回、判定の変更はない。

[部分 116 件](.local-work/p0/p1-ext-peer164/3940472/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,200・部分 114。[807 方向](.local-work/p0/p1-ext-peer164/3940472/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-ext-peer164/3940472/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-ext-peer164/3940472/audits.log)、
[抽出した C コード](.local-work/p0/p1-ext-peer164/3940472/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-ext-peer164/3940472/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-ext-peer164/3940472/type164.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-ext-peer164/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 403.1 MiB を削除した。
[削除記録](.local-work/p0/p1-ext-peer164/3940472/cleanup.json)、台帳、ログと検証スクリプトは保存した。
試作の中間生成物 191.1 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-ext-peer164/storage71.sh)、[配布物](.local-work/p0/p1-ext-peer164/supplement69.sh)、
[型比較](.local-work/p0/p1-ext-peer164/type119.sh)、[libpq](.local-work/p0/p1-ext-peer164/client127.sh)、
[集約の通知検査](.local-work/p0/p1-ext-peer164/client133.sh)、[単位 AVG](.local-work/p0/p1-ext-peer164/client135.sh)、[広い尺度](.local-work/p0/p1-ext-peer164/client139.sh)、[集約の中間値](.local-work/p0/p1-ext-peer164/client140.sh)、[極値と BOOL](.local-work/p0/p1-ext-peer164/client144.sh)、[論理式と診断](.local-work/p0/p1-ext-peer164/client147.sh)、[積と比較位置](.local-work/p0/p1-ext-peer164/client151.sh)、[単位極値](.local-work/p0/p1-ext-peer164/client154.sh)、[投影と変換](.local-work/p0/p1-ext-peer164/client157.sh)、[グループ集約](.local-work/p0/p1-ext-peer164/client159.sh)、[極値と比較相手](.local-work/p0/p1-ext-peer164/client164.sh)、[補助監査](.local-work/p0/p1-ext-peer164/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `08f7a8fc5ff46ccafe15467d1d9a46ad78ca8b26abc3788dd67156a490921969`
- ソースアーカイブ `ce83d565c0858a62d6061f72d4da0cd948143100db0a69943a01d85dcb6b5577`
- 実行入力 `ecc06b31410a9adc698c21d3672ae1fe58abd6d84b6716c92eefbb45f2e44d89`
- 台帳入力 `358ca23767e8adc52a5f2d8738f96c1d3042fab26503fc92a757c55d6badafbf`
- [証拠一覧](.local-work/p0/p1-ext-peer164/evidence.sha256) `67e7b4bfa9cabe558b6d675215f0388b4e71cd9f287998a6a5b6911d4812b994`

<a id="p1-group159"></a>
## P1　数値の正規名とグループ集約の宣言尺度（2026-12-28 JST）

`codex/p1-plan-470e17a` で `1cb74d3` 以降の変更を保全し、`13a1a69` から継続した。
ローカル main は `470e17a`。検証候補 `9e7935c21005fd84fe4c1584bad77ed9807da4b7`（tree `72dcd0391dcc2bd91ed631b49ac84822d50f3395`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[残件](.local-work/p0/p1-group159/9e7935c/open.csv)を参照。

### §4.16.5.1 D8～9、§20.21 SR2、§20.9 SR6・SR8(c)

[規格照合](.local-work/p0/p1-sites160/d8-iso.md)と[回帰](test/sql/query_minimum.sql)。
§4.12.4 のキーワード列と精度・尺度を分離した。[型名の取得](src/query/descriptor_inspection.h)は
尺度が未確定の十進数も DECIMAL と判定する。この場合、寸法を含む記述子の取得は失敗する。
[検査関数](test/types.c)で INT32・INT64・FLOAT64 と十進数 9 種類に対し、
NULL 許容性の両方を含む 24 宣言と順序付きの全 576 組を照合した。
[判定差分](.local-work/p0/p1-group159/9e7935c/bookworm/delta.json)で D8 のみ合格へ変更。
D9、§20.21 SR2、§20.9 SR6・SR8 は根拠と試験を更新し、部分判定を維持した。

開放プロパティの積 `CAST(n.v AS INT)*(n.i/2)` を MIN・MAX で集約したとき、
[修正前](.local-work/p0/p1-group158/README.md)には値が同じ 3 でもグループ集約で
正確数成分の尺度が 1000 から 16383 に変わった。[プランナ](src/query/plan.c)で
NULL 許容の数値の和型を引数から継承し、符号や ABS の下でも各成分と尺度の確定状態を保つ。
[両版の配布物](.local-work/p0/p1-group159/9e7935c/group159.log)で直接式と NEXT を各 80 件確認した。
ノードと辺の対照 384 件中 192 件の尺度を訂正した。整数 CAST の対照 192 件は尺度 0 を維持。
[独立の再計算](.local-work/p0/p1-group159/verify159.py)で値と欠落時の NULL も確認した。
回帰 numeric_extrema は 432 件。既知の 16383 と上限が同じ未確定の型を区別した。
両 flag で無診断の単位集約は 60 件。keyed_extrema 16 件は複数グループ、全 NULL、空入力を含む。
GROUP BY、NEXT、ABS、明示 CAST など任意機能の対照は必須の合格件数に含めない。

### 次の判定　無型の極値と比較相手

[実装レビュー](.local-work/p0/p1-sites160/sr6.md)を[両版で再現](.local-work/p0/p1-argument161/README.md)。
`MIN(NULL)=1`、`MAX((NULL))='abc'` などで出力は BOOL でも、引数と極値が未確定だった。
[独立の試作](.local-work/p0/p1-literal162/README.md)は比較相手の NULL 許容型を使う既存方針に従った。
具体的な寸法の一致は §22.13～14 の比較可能性だけからは導けない。
各版 576 件中 128 件の宣言を変更し、両 flag 無診断は 96 件。型付き引数は不変。
[実行値](.local-work/p0/p1-literal162/values.sql)も照合した。計測関数を追加した別ビルドであり、
試作を候補や台帳の合格に含めない。次は型の制約と検査関数を整え、ID085 と文脈型を分離する。
IS NORMALIZED、複数 WHEN、選択式の逆方向の型付けは未確定。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-group159/9e7935c/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-group159/9e7935c/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-group159/9e7935c/icu159.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-group159/9e7935c/verify-aux.log)各版 246 本、
[追加の数値試験](.local-work/p0/p1-group159/9e7935c/scales.log)と[丸めの対照](.local-work/p0/p1-group159/9e7935c/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-group159/9e7935c/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,210 / 1,326 | 116 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,206 / 1,326 | 116 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-group159/9e7935c/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,209、部分 116、未検証 0。追加対照は合格 1,205、部分 116、未検証 4。
追加の 1 件は §23.1 D9。今回の合格増は §4.16.5.1 D8 の 1 件。

[部分 116 件](.local-work/p0/p1-group159/9e7935c/open.csv)。モデルは合格 307・部分 49、
意味論は合格 1,200・部分 114。[807 方向](.local-work/p0/p1-group159/9e7935c/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-group159/9e7935c/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-group159/9e7935c/audits.log)、
[抽出した C コード](.local-work/p0/p1-group159/9e7935c/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-group159/9e7935c/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-group159/9e7935c/type159.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-group159/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 403.0 MiB を削除した。
[削除記録](.local-work/p0/p1-group159/9e7935c/cleanup.json)、台帳、ログと検証スクリプトは保存した。
試作の中間生成物 139.8 MiB と再生成を確認した試験入力 9.7 MiB も削除した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-group159/storage71.sh)、[配布物](.local-work/p0/p1-group159/supplement69.sh)、
[型比較](.local-work/p0/p1-group159/type119.sh)、[libpq](.local-work/p0/p1-group159/client127.sh)、
[集約の通知検査](.local-work/p0/p1-group159/client133.sh)、[単位 AVG](.local-work/p0/p1-group159/client135.sh)、[広い尺度](.local-work/p0/p1-group159/client139.sh)、[集約の中間値](.local-work/p0/p1-group159/client140.sh)、[極値と BOOL](.local-work/p0/p1-group159/client144.sh)、[論理式と診断](.local-work/p0/p1-group159/client147.sh)、[積と比較位置](.local-work/p0/p1-group159/client151.sh)、[単位極値](.local-work/p0/p1-group159/client154.sh)、[投影と変換](.local-work/p0/p1-group159/client157.sh)、[グループ集約](.local-work/p0/p1-group159/client159.sh)、[補助監査](.local-work/p0/p1-group159/audit69.sh)を実行する。

- 配布用と同期の規則台帳 `21d2b700e622d87c0cb7b8b5b92adcd5f624893b4f4e31e3e97f9754084d5958`
- ソースアーカイブ `50cfa4cca70559e1de6a6f31df0a6e9f143b8d127af6465a3ff1668169ed4730`
- 実行入力 `17ac57d4617af0bfd22e6f50544b87b1aa61be3bba2d5ef72035938da8940893`
- 台帳入力 `ce569e637ba7d2028fc828f7393eef46bda05623bb188522a680935bd6628320`
- [証拠一覧](.local-work/p0/p1-group159/evidence.sha256) `58054108c1bf3e1bccad710d39d653ced2f7427dbf23d28d1027a980e602a863`

<a id="p1-convert157"></a>
## P1　開放プロパティの整数 CAST と単位極値の宣言型（2026-12-28 JST）

`codex/p1-plan-470e17a` で `1cb74d3` 以降の変更を保全し、`1a7217e` から継続した。
ローカル main は `470e17a`。最終候補 `5a62893c3c20b23523493405fa26b718d8f6f18f`（tree `87855bc46c07a3346e62752ce2c824e7daf03bec`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[残件](.local-work/p0/p1-convert157/5a62893/open.csv)を参照。

### §4.16.5.1 D8～9、§20.9 SR6・SR8(c)、§20.21 SR2

[規格照合](.local-work/p0/p1-names155/iso.md)と[実装レビュー](.local-work/p0/p1-names155/code.md)。
`RETURN 1 AS a NEXT RETURN -MIN(a) AS v` は直接式と同じ DECIMAL(131072,0) NOT NULL。
`4705c2c` で単位表の数値極値を符号や ABS が使う場合にも、引数の列から宣言を取得した。
[回帰](test/sql/query_minimum.sql)の projected_extrema は 960 件。空入力の 0 行と
OPTIONAL の補完行を区別する。numeric_names は両 flag で無診断の 672 件。
[検査関数](test/types.c)は基底名・型名・NULL 許容性と基数・精度・尺度を分けて照合した。
[配布用の両版](.local-work/p0/p1-convert157/5a62893/extrema154.log)で、匿名と名前付きの各 960 件中
各 96 件の NULL 許容性を訂正した。入力集合には重複がある。幅の対照 2,368 件のうち両 flag で
無診断は 148 件。型名、値、警告、診断を両版で照合した。整数 CAST と極値を含む積の対照は 384 件。

### §20.8 SR6・GR4、§20.21 SR2

[文字列の変換](.local-work/p0/p1-column156/README.md)を追加調査した。
`MATCH (n:Check) RETURN n.s AS a NEXT RETURN CAST(a AS INT) AS v` で s が文字列 `'-23'` のとき、
直接 CAST の結果は −23、NEXT 経由では 42804 だった。宣言尺度はいずれも 0。
`5a62893` は別名の元が開放プロパティの場合、明示変換まで値と型の情報を保持する。
[比較記録](.local-work/p0/p1-convert157/5a62893/conversion157.log)は各版 384 件中 24 件を訂正し、
他の 360 件は不変。重複のある回帰 projected_integer_casts は各版 672 件。
成功 432 件、真偽値 22G03 が 96 件、無効な文字列 22018 が 96 件、INT32 範囲外 22003 が 48 件。
GA05、GQ20、GF01 は最低適合の合格に含めない。
[中間候補](.local-work/p0/p1-extrema154/4705c2c/integrity.log)の 5 規則と
[最終候補](.local-work/p0/p1-convert157/5a62893/bookworm/delta.json)の 4 規則の差分は根拠と試験のみ。
両候補は別々に検証し、以下の集計には最終候補だけを使用した。

### 次の判定　数値の和型とグループ集約

[追試](.local-work/p0/p1-group158/check.log)と[規格照合](.local-work/p0/p1-group158/iso.md)。
両版で GROUP BY () のある整数 CAST と極値 192 件は尺度 0 と値が一致。
一方、`MIN(CAST(n.v AS INT)*(n.i/2))` は単位集約の正確数成分が尺度 1000、
グループ集約で 16383 になった。NEXT で v を取り出したときの値はともに 3。
[80 件の対照](.local-work/p0/p1-group158/forward.sql)で単位表 40、グループ 32、
非集約の項を残した 42803 が 8。初回の XX000 は非グループ用の検査関数の制約。
[開放グラフのノードと辺](.local-work/p0/p1-group158/series.sql)は各版 384 件。
単位集約 192 件（両 flag 無診断 40 件）の尺度は 1000、グループ集約 192 件は 16383。
[PG18 だけの試作](.local-work/p0/p1-group158/README.md)はグループの尺度を 1000 に訂正したが、
候補には含めていない。GQ15 は任意機能。単位表の必須対照と別に扱う。
[動的な CASE](.local-work/p0/p1-route152/README.md)の CAST は未対応の例が残る。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-convert157/5a62893/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-convert157/5a62893/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-convert157/5a62893/icu157.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-convert157/5a62893/verify-aux.log)各版 246 本、
[追加の数値試験](.local-work/p0/p1-convert157/5a62893/scales.log)と[丸めの対照](.local-work/p0/p1-convert157/5a62893/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-convert157/5a62893/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-convert157/5a62893/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回、判定の変更はない。

[部分 117 件](.local-work/p0/p1-convert157/5a62893/open.csv)。モデルは合格 306・部分 50、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-convert157/5a62893/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-convert157/5a62893/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-convert157/5a62893/audits.log)、
[抽出した C コード](.local-work/p0/p1-convert157/5a62893/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-convert157/5a62893/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-convert157/5a62893/type157.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-convert157/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 402.8 MiB を削除した。
[削除記録](.local-work/p0/p1-convert157/5a62893/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-convert157/storage71.sh)、[配布物](.local-work/p0/p1-convert157/supplement69.sh)、
[型比較](.local-work/p0/p1-convert157/type119.sh)、[libpq](.local-work/p0/p1-convert157/client127.sh)、
[集約の通知検査](.local-work/p0/p1-convert157/client133.sh)、[単位 AVG](.local-work/p0/p1-convert157/client135.sh)、[広い尺度](.local-work/p0/p1-convert157/client139.sh)、[集約の中間値](.local-work/p0/p1-convert157/client140.sh)、[極値と BOOL](.local-work/p0/p1-convert157/client144.sh)、[論理式と診断](.local-work/p0/p1-convert157/client147.sh)、[積と比較位置](.local-work/p0/p1-convert157/client151.sh)、[単位極値](.local-work/p0/p1-convert157/client154.sh)、[投影と変換](.local-work/p0/p1-convert157/client157.sh)、[補助監査](.local-work/p0/p1-convert157/audit69.sh)を実行する。

- ソースアーカイブ `768a9ab83a4acdb1fa216ef39d8bffe8cc09cbeaed5cc88ab5ab8c573c989dd5`
- 実行入力 `4db17f22f1e72260bf034579dcb36a288a72d02ae6d2ca5ec404dc68bcb7bfe0`
- 台帳入力 `c06c352e7f73702b8ee45f8433f475e64692cc0be3ac83ccfd8748335be26b7f`
- [証拠一覧](.local-work/p0/p1-convert157/evidence.sha256) `ba2eaabc7135be256d2879617490f4d4312fca269b15981de38a153aa3483a7b`

<a id="p1-products151"></a>
## P1　整数 CAST と開放プロパティの商の積、選択式の GA04（2026-12-28 JST）

`codex/p1-plan-470e17a` で `a305eb0` から継続。ローカル main は `470e17a`。
検証候補は `1009b1b80cfd4e017778d133dae199325d729894`（tree `74b0852dafa38fd17f690d2992a4432be6ba04ef`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[残件](.local-work/p0/p1-products151/1009b1b/open.csv)を更新した。

### C13・C25　§4.16.5.1 D8～9、§20.8 SR6、§20.21 SR1(b)・SR2

[規格](.local-work/p0/p1-exact149/iso.md)と[実装](.local-work/p0/p1-exact149/code.md)を照合した。
開放プロパティの整数 CAST を参照に折り畳むと、[プランナ](src/query/plan.c)の乗算で尺度を失った。
`CAST(n.v AS INT)*(n.i/2)` で直接式と NEXT の値はともに 3 でも、正確数の宣言尺度は
直接式が 16383、NEXT が 1000 だった。投影と同じ CAST の目標型を使用し、
0 と ID067 の 1000 を加えて DECIMAL(132072,1000) を得る。
[回帰](test/sql/query_minimum.sql)の integer_product は、空入力、符号、ABS、両順序、CAST 前後の
NEXT を含む 384 件。INT16 は非折り畳みの対照とした。
[配布用両版](.local-work/p0/p1-products151/1009b1b/products151.log)で回帰を再実行し、
別の 384 件で INT・INT32・INT64 の各 8 件の尺度が修正され、既知 168 件と未確定 192 件が不変だった。
[極値との積](.local-work/p0/p1-descriptor153/check.log)は各版 384 件で値と尺度が一致した。
GA05 や GQ20 等の任意機能を最低適合の合格に算入していない。
[追加の照合](.local-work/p0/p1-products151/verify120.py)は、既存の dynamic_scale と新しい
integer_product が同じ SAVEPOINT に置かれるため両方の本文と位置を確認するよう更新した。

### §20.7 SR1・§21.2 SR67・§19.3 SR2・§22.13 SR2

[規格](.local-work/p0/p1-choice148/iso.md)に従い、[フラガー](src/query/parse.c)で
選択式の結果位置だけを確認した。条件式や NULLIF の第 2 引数は結果の型を与えない。
無型の NULL だけを返す式とその極値に対し、開放プロパティや異種型との比較位置に GA04 を追加した。
[回帰](test/sql/query_iso_flags.sql)は 896 件。各版 3,696 件の観測では開放 192 件と異種 CASE 384 件に
診断が追加され、他 2,616 件と構文エラー 504 件は不変。
[従来の 2,304 件](.local-work/p0/p1-products151/1009b1b/boolean147.log)の差分は開放 128 件と
異種 96 件。照合スクリプトで 2 種類の式を二重計上したため、個別行と入力の直積から件数を訂正した。
[8 規則の差分](.local-work/p0/p1-products151/1009b1b/bookworm/delta.json)は試験と根拠に限る。

### 次の判定　単位集約の宣言型と数値の型名

[数値の宣言型調査](.local-work/p0/p1-descriptor153/README.md)を優先する。
`RETURN 1 AS a NEXT RETURN -MIN(a) AS v` の公開列が NULL 許容になった。
単独の MIN(a) や直接の -MIN(1) は NOT NULL。1009b1b の配布用両版で確認した。
§20.9 SR8(c)・§20.21 SR2 と §20.22 SR4 を再照合し、[修正案](.local-work/p0/p1-descriptor153/plan.diff)と
[960 件の回帰案](.local-work/p0/p1-descriptor153/reg.sql)を調べる。
[型名と寸法の照合](.local-work/p0/p1-descriptor153/names.log)は 3,600 件のうち両 flag が空の
576 件を別の期待値で検査した。CHAR_LENGTH 単独と COALESCE の結果で型名が異なるため、
後者は §22.19 SR4(d) と IL011 により DECIMAL(131072,0) とした。PG18 試作は未判定。

[動的な明示 CAST](.local-work/p0/p1-route152/README.md)の試作は別に保存した。**前回の
p1-cast150 で数値 1.25 を 22003 とした期待値は誤り**。[§20.8 GR4(g) の照合](.local-work/p0/p1-route152/iso.md)
により 1 に訂正した。1009b1b でも混在する式の CAST は 1,152 件中 720 件が 0A000。
[PG18 の試作](.local-work/p0/p1-route152/check.log)では値 930 件、22003・22G03・22018 が各 90 件。
閉鎖型、範囲端、暗黙変換などへの影響は未判定。GA05 は任意機能であり、必須項目を優先する。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-products151/1009b1b/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-products151/1009b1b/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-products151/1009b1b/icu151.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-products151/1009b1b/verify-aux.log)各版 246 本、
[追加の数値試験](.local-work/p0/p1-products151/1009b1b/scales.log)と[丸めの対照](.local-work/p0/p1-products151/1009b1b/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-products151/1009b1b/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-products151/1009b1b/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回、判定の変更はない。

[部分 117 件](.local-work/p0/p1-products151/1009b1b/open.csv)。モデルは合格 306・部分 50、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-products151/1009b1b/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-products151/1009b1b/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-products151/1009b1b/audits.log)、
[抽出した C コード](.local-work/p0/p1-products151/1009b1b/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-products151/1009b1b/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-products151/1009b1b/type151.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-products151/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 402.5 MiB を削除した。
[削除記録](.local-work/p0/p1-products151/1009b1b/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-products151/storage71.sh)、[配布物](.local-work/p0/p1-products151/supplement69.sh)、
[型比較](.local-work/p0/p1-products151/type119.sh)、[libpq](.local-work/p0/p1-products151/client127.sh)、
[集約の通知検査](.local-work/p0/p1-products151/client133.sh)、[単位 AVG](.local-work/p0/p1-products151/client135.sh)、[広い尺度](.local-work/p0/p1-products151/client139.sh)、[集約の中間値](.local-work/p0/p1-products151/client140.sh)、[極値と BOOL](.local-work/p0/p1-products151/client144.sh)、[論理式と診断](.local-work/p0/p1-products151/client147.sh)、[積と比較位置](.local-work/p0/p1-products151/client151.sh)、[補助監査](.local-work/p0/p1-products151/audit69.sh)を実行する。

- ソースアーカイブ `967a828f9b291bc38568741cf10034c73e673af35bf2055d510968531c9117c6`
- 実行入力 `83700a25166006376e049d8da848a498d889752fc593572a33204bec58f42141`
- 台帳入力 `5b7da189111fc809cc5c1e0174e8d5e5a5198ca0a1aa1ddbc16c763230eb8a21`
- [証拠一覧](.local-work/p0/p1-products151/evidence.sha256) `5ad94e1a545037d4674656a64775f507591dcaeaa70c7a51dfde0051557d761a`

<a id="p1-boolean147"></a>
## P1　論理式・CASE の極値と GA04 の診断位置（2026-12-28 JST）

`codex/p1-plan-470e17a` で `40f5f07` から継続。ローカル main は `470e17a`。
検証候補は `8060688b55fffcaa1aa4bf783a29290e72c1adb9`（tree `aad7bc7a340c29ba693baf17162c4722adba0b78`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[残件](.local-work/p0/p1-boolean147/8060688/open.csv)を更新した。

### §20.9 SR6・SR8、§21.2 SR67、§19.3 SR2、§22.13 SR2

[規格](.local-work/p0/p1-choice148/iso.md)と[実装](.local-work/p0/p1-choice148/code.md)を照合した。
[プランナ](src/query/plan.c)で、NOT・AND・OR・XOR と検索 CASE 条件の MIN・MAX は、
引数の裸の NULL と極値の両方を NULL 許容 BOOL とする。単純 CASE では BOOL の比較相手を調べ、
未確定のセレクターを共有するときは全 WHEN で競合がない場合に限った。
[静的なフラガー](src/query/parse.c)では開放プロパティや異種の結果型と比較する場合、
文脈型でも既定型でも比較できない組があるため、比較位置に GA04 を追加した。
[5 規則の差分](.local-work/p0/p1-boolean147/8060688/bookworm/delta.json)は試験と根拠に限る。

- [型検査](test/types.c)と[論理式](test/sql/query_minimum.sql)の 576 件は、未評価の枝も検査した。
  [比較の診断](test/sql/query_iso_flags.sql)の 312 件は先頭 MATCH や同位置の GV65・GV67 と区別した。
- [配布用の各版](.local-work/p0/p1-boolean147/8060688/boolean147.log)で同じ回帰を再実行した。
  追加の比較 2,304 件で開放 96 件と異種 CASE 72 件の GA04 を確認し、他 2,061 件と構文エラー 75 件は不変。
  別の 1,536 件は値、両 flag と警告 1,008 回が一致した。
- [従来の追加検査](.local-work/p0/p1-boolean147/8060688/extra-check.log)の混在比較 2,496 件では、
  旧期待値のままでは一致しなかった。単純 CASE で TRUE と比較する 2 方向、無型の引数 6 種、
  2 集約、4 入力の 96 件だけ、未解決から BOOL の比較 1 箇所に変わることを両版で確認した。
  [照合スクリプト](.local-work/p0/p1-boolean147/check62.py)はこの直積を指定し、
  96 件の他の全項目と残り 2,400 件の完全一致も検査する。

### 次の判定　整数 CAST、動的な正確数と無型の結果式

以下の実測は 8060688 の配布用両版。試作はそれぞれ独立な PG18 のみで、合格に含めない。
1. [整数 CAST と商の積](.local-work/p0/p1-exact149/README.md)を優先する。
   `CAST(n.v AS INT)*(n.i/2)` の値は 3 で一致しても、直接式の正確数成分は尺度 16383、
   NEXT は 1000。INT・INT32・INT64 の計 24 件で再現した。
   [規格](.local-work/p0/p1-exact149/iso.md)と[実装](.local-work/p0/p1-exact149/code.md)を照合し、
   [修正案](.local-work/p0/p1-exact149/plan.diff)と[空入力を含む 384 件](.local-work/p0/p1-exact149/reg.sql)を保存した。
   D8 の型名と NULL 許容性、D9 の寸法、§20.21 SR2 の判定は分けて扱う。
2. [全結果が無型の選択式](.local-work/p0/p1-choice148/README.md)は、COALESCE・NULLIF・
   括弧付き NULL を含む CASE とその極値を調べた。3,696 件のうち外側の比較 576 件で GA04 が欠落。
   [896 件の回帰案](.local-work/p0/p1-choice148/reg.sql)には比較可能な BOOL と暗黙比較も含めた。
3. [動的な選択式からの整数変換](.local-work/p0/p1-cast150/README.md)は別の問題。
   1,152 件中 720 件が 0A000。文字列・真偽値・範囲外などの [1,200 件](.local-work/p0/p1-cast150/diagnostics.sql)
   で CAST 前後の NEXT を調べた。試作のうち header.diff と projected.diff を再検討する。
   宣言型、暗黙変換への影響、診断と契約の確認が残る。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-boolean147/8060688/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-boolean147/8060688/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-boolean147/8060688/icu147.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-boolean147/8060688/verify-aux.log)各版 246 本、
[追加の数値試験](.local-work/p0/p1-boolean147/8060688/scales.log)と[丸めの対照](.local-work/p0/p1-boolean147/8060688/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-boolean147/8060688/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-boolean147/8060688/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回、判定の変更はない。

[部分 117 件](.local-work/p0/p1-boolean147/8060688/open.csv)。モデルは合格 306・部分 50、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-boolean147/8060688/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-boolean147/8060688/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-boolean147/8060688/audits.log)、
[抽出した C コード](.local-work/p0/p1-boolean147/8060688/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-boolean147/8060688/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-boolean147/8060688/type147.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-boolean147/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 402.5 MiB を削除した。
[削除記録](.local-work/p0/p1-boolean147/8060688/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-boolean147/storage71.sh)、[配布物](.local-work/p0/p1-boolean147/supplement69.sh)、
[型比較](.local-work/p0/p1-boolean147/type119.sh)、[libpq](.local-work/p0/p1-boolean147/client127.sh)、
[集約の通知検査](.local-work/p0/p1-boolean147/client133.sh)、[単位 AVG](.local-work/p0/p1-boolean147/client135.sh)、[広い尺度](.local-work/p0/p1-boolean147/client139.sh)、[集約の中間値](.local-work/p0/p1-boolean147/client140.sh)、[極値と BOOL](.local-work/p0/p1-boolean147/client144.sh)、[論理式と診断](.local-work/p0/p1-boolean147/client147.sh)、[補助監査](.local-work/p0/p1-boolean147/audit69.sh)を実行する。

- ソースアーカイブ `f6af38cc10cdd5c90778ccb738d813b43a81cf1e6e474aef7f4e013d601a8555`
- 実行入力 `eeba188cb5e515a4252beca274ecda9cb883faf4121933cffa7f784768c3b3c3`
- 台帳入力 `06b295185b7424ded4c84f86165c344efc541294e37c3abadbc61a1e4e02ca28`
- [証拠一覧](.local-work/p0/p1-boolean147/evidence.sha256) `d24e1bf7849614e6b254af51822de1ade579df6b4dd2df104c200aeaf2fbd5fb`

<a id="p1-null143"></a>
## P1　MIN・MAX の引数と真理値判定（2026-12-28 JST）

`codex/p1-plan-470e17a` で `4a6ab89` から継続。ローカル main は `470e17a`。
検証候補は `34129d8db89bdbb6d6fc4daa2a4d5001b2eab37a`（tree `e9fbbd33cc6daf9ebb660c4a71c01b99a14bcde4`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[残件](.local-work/p0/p1-null143/34129d8/open.csv)を更新した。

### C24・C25　§20.9 SR6・SR8(c) と §21.2 SR67

[規格](.local-work/p0/p1-peer144/iso.md)と[実装](.local-work/p0/p1-peer144/code.md)を照合した。
`MIN(NULL) IS NULL` などの引数が内部の NULL 型、極値が ANY のまま残ったため、
[プランナ](src/query/plan.c)で引数と極値を NULL 許容 BOOL とした。
§19.5 の NULL 述語では文脈による指定がないため ID085、真理値判定では §20.20 SR3 の BOOL 制約に従う。
単独の比較でも相手の宣言が BOOL と既知なら NULL 許容化した型が一致する。
[3 規則の差分](.local-work/p0/p1-null143/34129d8/bookworm/delta.json)は試験と根拠に限る。

- [型検査](test/types.c)と[追跡回帰](test/sql/query_minimum.sql)で、`extremum_null_tests` 352 件、
  `extremum_boolean_peers` 1,024 件、`nested_extremum_tests` 576 件を確認した。
  極値と外側の判定を区別し、途中の整列、EXISTS の子、空入力、OPTIONAL の補完行も調べた。
- [配布用の両版](.local-work/p0/p1-null143/34129d8/predicates144.log)で再実行し、
  比較演算子 6 種を網羅するために追加した 512 件も照合した。
  [単位集約の中間値](.local-work/p0/p1-null143/34129d8/range140.log)と
  [広い尺度](.local-work/p0/p1-null143/34129d8/extended138.log)も再検証した。
  [試作の削除記録](.local-work/p0/p1-peer144/removed.json)を保存した。

### 次の判定　論理式と CASE、異種型との比較

次候補用の PG18 試作を 2 件保存した。4 構成の判定には含めない。
1. [論理式と CASE の試作](.local-work/p0/p1-logical145/README.md)では、NOT、AND、OR、
   検索条件と単純 CASE の BOOL 比較で極値の引数と結果の宣言を調べた。
   [2,496 件中](.local-work/p0/p1-logical145/check.log) 512 件と任意の XOR 64 件で
   NULL 型と ANY から NULL 許容 BOOL に変わった。別の 1,536 件で値、両 flag、警告 1,008 回は一致。
   [576 件の回帰案](.local-work/p0/p1-logical145/reg.sql)を再確認して追跡試験にする。
2. [比較位置の GA04](.local-work/p0/p1-flag146/README.md)は、開放プロパティと `MIN(NULL)` を
   比較しても初回 MATCH にしか出ない。[診断の試作](.local-work/p0/p1-flag146/check.log)で
   開放 96 件と BOOL・数値混在の 72 件に追加した。構文エラーの 75 件は別集計。
   [240 件の回帰案](.local-work/p0/p1-flag146/reg.sql)には閉鎖グラフの対照もある。
数値の精度・尺度、文字列の長さ、正規化だけの制約、複数の WHEN が競合する場合は部分判定を維持する。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-null143/34129d8/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null143/34129d8/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-null143/34129d8/icu143.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-null143/34129d8/verify-aux.log)各版 246 本、
[追加の数値試験](.local-work/p0/p1-null143/34129d8/scales.log)と[丸めの対照](.local-work/p0/p1-null143/34129d8/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-null143/34129d8/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-null143/34129d8/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。今回、判定の変更はない。

[部分 117 件](.local-work/p0/p1-null143/34129d8/open.csv)。モデルは合格 306・部分 50、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-null143/34129d8/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null143/34129d8/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-null143/34129d8/audits.log)、
[抽出した C コード](.local-work/p0/p1-null143/34129d8/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-null143/34129d8/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-null143/34129d8/type143.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-null143/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 402.5 MiB を削除した。
[削除記録](.local-work/p0/p1-null143/34129d8/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-null143/storage71.sh)、[配布物](.local-work/p0/p1-null143/supplement69.sh)、
[型比較](.local-work/p0/p1-null143/type119.sh)、[libpq](.local-work/p0/p1-null143/client127.sh)、
[集約の通知検査](.local-work/p0/p1-null143/client133.sh)、[単位 AVG](.local-work/p0/p1-null143/client135.sh)、[広い尺度](.local-work/p0/p1-null143/client139.sh)、[集約の中間値](.local-work/p0/p1-null143/client140.sh)、[極値と BOOL](.local-work/p0/p1-null143/client144.sh)、[補助監査](.local-work/p0/p1-null143/audit69.sh)を実行する。

- ソースアーカイブ `fd7598a9cc331e7430172e9ec25e686c13e2326e2a75accb6c84dec84e30a95f`
- 実行入力 `44e5c4d9a0bbc75bf6b4c68256792dd82c9b3a6486356457c2098b8763148f3c`
- 台帳入力 `a38e9f5d6c33f45103cc10a48d1a6e905ba96d4aba8f62321a5159225fd59b93`
- [証拠一覧](.local-work/p0/p1-null143/evidence.sha256) `7dfb5206a9b290cb85b137544f504465f93eafa5746cb843b3f2f831bca3a69b`

<a id="p1-unit141"></a>
## P1　単位表での集約の中間値（2026-12-28 JST）

`codex/p1-plan-470e17a` で `8ebe701` から継続。ローカル main は `470e17a`。
検証候補は `405f379beee6b719bbd2c5908097ebc960e7b65d`（tree `329bcce993f9521dfd291730de2cae7bb9d83e23`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[残件](.local-work/p0/p1-unit141/405f379/open.csv)を更新した。

### C24　§20.9 GR3 を合格に変更

[中間値の範囲](docs/iso_24_2_ja.md)を §5.3.2.4 の UV007 と実装に照らして確認した。
最低適合の読取り要求では各単位表に残る非 NULL 値は最大 1 個。
COUNT の件数、極値が保持する値、SUM の和、AVG の分割と再構成を検査した。
引数の評価を中止する 22001・22003、最終出力での範囲検査、任意の複数行集約は区別した。
[台帳差分](.local-work/p0/p1-unit141/405f379/bookworm/delta.json)のうち、他の 2 件は
Cor.1 適用後のリスト切り捨て 2202F と元の 22G0B の除外理由だけを変更した。

- [追跡回帰](test/sql/query_minimum.sql)の `unit_ranges` は 540 件。短い CASE と長い CASE、
  既定・ALL・DISTINCT、数値、文字列、真理値、ノードと辺を照合。
  COUNT は NULL 除去後の 0 と非 NULL の 1 を直接検査する。
- [配布物の検査](.local-work/p0/p1-unit141/405f379/range140.log)でも 540 件を再実行し、
  各版で NULL 除去の警告 84 回、型付き参照と BOOL の対照 108 件、公開値 234 件を確認。
  [数値の尺度](.local-work/p0/p1-unit141/405f379/extended138.log)、
  [単位 AVG](.local-work/p0/p1-unit141/405f379/average135.log)、
  [NULL 除去](.local-work/p0/p1-unit141/405f379/elimination133.log)と
  [libpq の回帰](.local-work/p0/p1-unit141/405f379/nested127.log)も再確認した。重複は加算しない。

### 次の判定　C24 の §20.9 SR6・SR8、§21.2 SR67

[PG18 の試作](.local-work/p0/p1-sites142/README.md)で、`MIN(NULL) IS NULL` などの引数が
内部の NULL 型、極値が ANY のまま残ることを確認した。単純 CASE の WHEN IS NULL では両方が
NULL 許容 BOOL。§19.5 の型を指定しない場合と §20.20 SR3 の真理値判定を分けて扱う。
[規格](.local-work/p0/p1-sites142/iso.md)と[実装](.local-work/p0/p1-sites142/code.md)を参照。
[1,920 件の照合](.local-work/p0/p1-sites142/check.log)では 192 件で内部宣言が変わった。
[試験案 352 件](.local-work/p0/p1-sites142/fixture.sql)は修正前の引数検査で失敗、試作で成功。
[プランナ](.local-work/p0/p1-sites142/plan.diff)と[試験関数](.local-work/p0/p1-sites142/types.diff)の差分は
次候補の作業用。試作の結果は判定に加えず、[中間生成物](.local-work/p0/p1-sites142/removed.json)は削除した。
比較相手、正規化、単項の符号、後続 WHEN からの型推論は未確定。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-unit141/405f379/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-unit141/405f379/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-unit141/405f379/icu141.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-unit141/405f379/verify-aux.log)各版 246 本、
[追加の数値試験](.local-work/p0/p1-unit141/405f379/scales.log)と[丸めの対照](.local-work/p0/p1-unit141/405f379/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-unit141/405f379/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,209 / 1,326 | 117 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,205 / 1,326 | 117 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-unit141/405f379/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,208、部分 117、未検証 0。追加対照は合格 1,204、部分 117、未検証 4。
追加の 1 件は §23.1 D9。§20.9 GR3 が部分から合格に移った。

[部分 117 件](.local-work/p0/p1-unit141/405f379/open.csv)。モデルは合格 306・部分 50、
意味論は合格 1,199・部分 115。[807 方向](.local-work/p0/p1-unit141/405f379/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-unit141/405f379/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-unit141/405f379/audits.log)、
[抽出した C コード](.local-work/p0/p1-unit141/405f379/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-unit141/405f379/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-unit141/405f379/type141.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-unit141/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 402.4 MiB を削除した。
[削除記録](.local-work/p0/p1-unit141/405f379/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-unit141/storage71.sh)、[配布物](.local-work/p0/p1-unit141/supplement69.sh)、
[型比較](.local-work/p0/p1-unit141/type119.sh)、[libpq](.local-work/p0/p1-unit141/client127.sh)、
[集約の通知検査](.local-work/p0/p1-unit141/client133.sh)、[単位 AVG](.local-work/p0/p1-unit141/client135.sh)、[広い尺度](.local-work/p0/p1-unit141/client139.sh)、[集約の中間値](.local-work/p0/p1-unit141/client140.sh)、[補助監査](.local-work/p0/p1-unit141/audit69.sh)を実行する。

- ソースアーカイブ `66acff04f63ccfedc2c463f50eb3fe6ecc78b1624d1adebc3e1bf71bb8181b05`
- 実行入力 `c359e3b662e6c5081ae46bb76631cb031745190b1ff955a381e1851907545160`
- 台帳入力 `534aa1fb38edb0f8e32bf385eaade9ab24fe0b24108fb010d17065fc346802b7`
- [証拠一覧](.local-work/p0/p1-unit141/evidence.sha256) `d4a6de91a8e7f4dfadcbe3ecd2d3b76b162b78e91a382c611796d11018ec1c97`

<a id="p1-extended139"></a>
## P1　正確数の積と 64 ビットの尺度（2026-12-28 JST）

`codex/p1-plan-470e17a` で `04db854` から継続。ローカル main は `470e17a`。
検証候補は `dca264d62248a65ad07884460470492b8cf988b5`（tree `c88652590936835b96f1ca9c498f4c83a82f8ad1`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[残件](.local-work/p0/p1-extended139/dca264d/open.csv)を更新した。

### C25・C24　§20.21 SR1(b)・GR5 と §20.9 GR3

[前候補の再現](.local-work/p0/p1-intermediate137/README.md)では、尺度 16,383 の値を 131,072 個掛けると
宣言精度が 2,147,483,648 になり、積の係数が 0 でも 1 でも比較前に 54000 が発生した。
[内部値](src/query/wide_exact.c)の尺度上限を[宣言精度の上限](docs/iso_types_ja.md)に合わせた。
尺度 2,147,352,575 以下は従来の形式を維持し、これを超える尺度には 8 バイトを使う。
加減算の桁合わせと除算の桁数を確かめてからメモリを確保する。宣言精度と係数の格納上限は別に扱う。

- [回帰](test/sql/query_type_resolution.sql)の `wide_exact_scale64` で新旧形式、四則演算、
  真の尺度上限、範囲エラーと不正な入力の拒否を検査。 `wide_replay_scale64` で単位 AVG の実値を確認した。
  [3 規則の根拠](.local-work/p0/p1-extended139/dca264d/bookworm/delta.json)を更新し、部分判定を維持した。
- [配布物の検査](.local-work/p0/p1-extended139/dca264d/extended138.log)では各版で SQL 9 件と
  libpq 6 件が期待どおりになり、後続要求も成功した。直接式と単位 AVG の正の積は 0 より大きく、ゼロは等しい。
  追加の 14 件では 262,161 因子の積も確認した。SQL numeric への出力は正確に収まるゼロを保持し、
  非ゼロ桁を失うときは詳細付きの 22003 を返す。
- [整数の係数から期待値を計算](.local-work/p0/p1-extended139/extended/oracle.py)した 900 件と
  [近似数との演算](.local-work/p0/p1-extended139/extended/mixed.sql) 60 件も各版で一致した。
  [従来の libpq](.local-work/p0/p1-extended139/dca264d/nested127.log)、
  [NULL 除去](.local-work/p0/p1-extended139/dca264d/elimination133.log)、
  [単位 AVG](.local-work/p0/p1-extended139/dca264d/average135.log)も再検査した。
  [再生成を確認した入力](.local-work/p0/p1-extended139/extended/regenerate.json)と
  [試作の中間生成物](.local-work/p0/p1-boundary138/removed.json)は削除済み。

### 次の判定　C24 の §20.9 GR3

[追加調査](.local-work/p0/p1-gr3-140/README.md)で初回 MATCH の GA04 を避け、
型付きのノード・辺と真理値を要求パラメーターで渡した。
[両版の記録](.local-work/p0/p1-gr3-140/check.log)は 108 件と公開値 234 件。
[回帰案 540 件](.local-work/p0/p1-gr3-140/unit.sql)は両 flag が無診断で、NULL 除去の警告は各版 84 回。
[サイト別の判定案](.local-work/p0/p1-gr3-140/basis.md)に基づき追跡試験を含む次候補で判定する。
Cor.1 でリストの切り捨てが 2202F となる箇所と 22G0B の扱いも確認する。試行を合格数には含めない。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-extended139/dca264d/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-extended139/dca264d/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-extended139/dca264d/icu139.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-extended139/dca264d/verify-aux.log)各版 246 本、
[追加の数値試験](.local-work/p0/p1-extended139/dca264d/scales.log)と[丸めの対照](.local-work/p0/p1-extended139/dca264d/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-extended139/dca264d/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,208 / 1,326 | 118 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,204 / 1,326 | 118 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-extended139/dca264d/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,207、部分 118、未検証 0。追加対照は合格 1,203、部分 118、未検証 4。
追加の 1 件は §23.1 D9。今回、判定の変更はない。

[部分 118 件](.local-work/p0/p1-extended139/dca264d/open.csv)。モデルは合格 306・部分 50、
意味論は合格 1,198・部分 116。[807 方向](.local-work/p0/p1-extended139/dca264d/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-extended139/dca264d/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-extended139/dca264d/audits.log)、
[抽出した C コード](.local-work/p0/p1-extended139/dca264d/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-extended139/dca264d/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-extended139/dca264d/type139.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-extended139/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 402.3 MiB を削除した。
[削除記録](.local-work/p0/p1-extended139/dca264d/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-extended139/storage71.sh)、[配布物](.local-work/p0/p1-extended139/supplement69.sh)、
[型比較](.local-work/p0/p1-extended139/type119.sh)、[libpq](.local-work/p0/p1-extended139/client127.sh)、
[集約の通知検査](.local-work/p0/p1-extended139/client133.sh)、[単位 AVG](.local-work/p0/p1-extended139/client135.sh)、[広い尺度](.local-work/p0/p1-extended139/client139.sh)、[補助監査](.local-work/p0/p1-extended139/audit69.sh)を実行する。

- ソースアーカイブ `a44d18f86c90f903060e7c67ffd7239c20cd78c80e0e35e91356080950e9c718`
- 実行入力 `46e64fab3df40154f3ad88f575000fce4016c9c26d89606c0c371f457d91c83c`
- 台帳入力 `54074c20dadacb1b45242f76c9bdda495384d89a96474aa60eba2074e4af2f85`
- [証拠一覧](.local-work/p0/p1-extended139/evidence.sha256) `dc92a616f4e2f08155a011499dd6586c3d40a955cecdef071663b3dc26dbc0d5`

<a id="p1-average136"></a>
## P1　単位 AVG の比較と中間値（2026-12-28 JST）

`codex/p1-plan-470e17a` で `5c1d217` から継続。ローカル main は `470e17a`。
検証候補は `fd5c25c6f592be8707b7f6e76c7894132c0ff317`（tree `2a81d3c0fade8beadaf8ba0ac42dce6db754b86b`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[残件](.local-work/p0/p1-average136/fd5c25c/open.csv)を更新した。

### C24・C25　§20.9 SR8(d)・GR3、§21.2 SR67

[規格](.local-work/p0/p1-avg135/iso.md)と[実装](.local-work/p0/p1-avg135/plan.md)を照合した。
単位表に残る非 NULL が 1 個なら平均はその値と等しい。既知の宣言尺度が 16,383 を超える正確数で、
[プランナ](src/query/plan.c)が比較まで内部の正確数を保持できる場合に、単位 AVG もこの経路を使う。
通常の尺度拡張、未確定の尺度、整列用の集約や複数行の平均には変更なし。
§5.3.2.4 の UV007 により中間サイトの選択には実装依存の余地がある。

- [回帰](test/sql/query_type_resolution.sql)の `average_peer` に 171 件。10 の −16,383 乗を半分にした
  値を 0 と元の値の両方から区別した。裸と括弧付きの NULL の文脈型、引数と結果の精度と尺度、
  numeric 出力時の 22003、2 倍してからの出力も確認した。[3 規則の根拠](.local-work/p0/p1-average136/fd5c25c/bookworm/delta.json)を更新し、部分判定を維持した。
- [配布モジュールの照合](.local-work/p0/p1-average136/fd5c25c/average135.log)は各版 2,700 件中
  165 件が 22003 から期待した真偽値か NULL に変化。別の 648 件中 150 件が値を返し、
  12 件は 22012 に到達した。9 件は近似数の範囲検査で 22003 となった。
  宣言 126 件、変換の対照 240 件と追加の 240 件で、乗算時と変換時の例外を区別した。
- [libpq の既存検査](.local-work/p0/p1-average136/fd5c25c/nested127.log)は各版 7,148 件、
  [集約の通知検査](.local-work/p0/p1-average136/fd5c25c/elimination133.log)は 5,616 件と関数統計 40 件。
  [入力から期待値を計算](.local-work/p0/p1-average136/wire136.py)して 4 系列の差分 12・66・24・18 件と、
  変更前の警告の保持、他の行の一致を確認した。[NULLIF と検索 CASE](.local-work/p0/p1-average136/fd5c25c/nullsum122.log)は
  各版 315 件中 10 件と 2,016 件中 96 件が変わり、後者のうち 16 件が 22012 に到達した。
  重複する試験は合格件数に加えない。

### 次の判定　C25 の §20.21 SR1・GR5 と私有値の尺度上限

[規格](.local-work/p0/p1-intermediate137/scope.md)と[コード](.local-work/p0/p1-intermediate137/code.md)を点検し、
[同じ配布物](.local-work/p0/p1-intermediate137/README.md)で単位集約の中間値を調べた。
[各版の記録](.local-work/p0/p1-intermediate137/check.log)は範囲 432 件、尺度と引継ぎ 1,800 件、
末尾ゼロ・真理値・要素などの対照 570 件を 2 系列。両 flag が無診断のものは順に 432・216・30・78 件。
22023 は出なかった。任意機能、名前付き MATCH の GA04、縦集約を直接結果枝に書いた 42000 は区別する。

[圧縮乗算の境界](.local-work/p0/p1-intermediate137/limit.sql)では、尺度 16,383 の正確数を 131,072 個掛けると、
宣言精度は 2,147,483,648。両版で直接式と 5 集約すべての比較が 54000 になった。
[libpq](.local-work/p0/p1-intermediate137/generate.py)で直接式と AVG の発生元を
`pg_gql_wide_exact_multiply` と確認した。ゼロでも同じ例外で、要求の状態説明がない。
最後の因子を尺度 16,382 にすると非ゼロの積はどちらも正と判定できる。
宣言型、内部格納、実装上限、要求の診断を分けて検証する。§20.9 GR3 は未確定。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-average136/fd5c25c/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-average136/fd5c25c/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-average136/fd5c25c/icu136.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-average136/fd5c25c/verify-aux.log)各版 246 本、
[追加の数値試験](.local-work/p0/p1-average136/fd5c25c/scales.log)と[丸めの対照](.local-work/p0/p1-average136/fd5c25c/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-average136/fd5c25c/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,208 / 1,326 | 118 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,204 / 1,326 | 118 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-average136/fd5c25c/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,207、部分 118、未検証 0。追加対照は合格 1,203、部分 118、未検証 4。
追加の 1 件は §23.1 D9。今回、判定の変更はない。

[部分 118 件](.local-work/p0/p1-average136/fd5c25c/open.csv)。モデルは合格 306・部分 50、
意味論は合格 1,198・部分 116。[807 方向](.local-work/p0/p1-average136/fd5c25c/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-average136/fd5c25c/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-average136/fd5c25c/audits.log)、
[抽出した C コード](.local-work/p0/p1-average136/fd5c25c/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-average136/fd5c25c/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-average136/fd5c25c/type136.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-average136/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 402.3 MiB を削除した。
[削除記録](.local-work/p0/p1-average136/fd5c25c/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-average136/storage71.sh)、[配布物](.local-work/p0/p1-average136/supplement69.sh)、
[型比較](.local-work/p0/p1-average136/type119.sh)、[libpq](.local-work/p0/p1-average136/client127.sh)、
[集約の通知検査](.local-work/p0/p1-average136/client133.sh)、[単位 AVG](.local-work/p0/p1-average136/client135.sh)、[補助監査](.local-work/p0/p1-average136/audit69.sh)を実行する。

- ソースアーカイブ `0fbb1fde524cec9d0cf4d0d53197e8350d5a873d78d0ebb93f64fc19e2f08fa0`
- 実行入力 `32ff63c22d25a8fe7e1af9498b56aeb33558dbb75f2aab0c701ccb899ec6bfba`
- 台帳入力 `c115fe94baf26a16ec5c8ff0982fec4e75154fe8d9cea90200c40079ad5aedc6`
- [証拠一覧](.local-work/p0/p1-average136/evidence.sha256) `e28b1fc43b5f96a18ddde09346722237fb01b56eef0a05645c78cd5c588a7246`

<a id="p1-elimination134"></a>
## P1　単位表の集約で NULL を除くときの警告（2026-12-28 JST）

`codex/p1-plan-470e17a` で `8e35c79` から継続。ローカル main は `470e17a`。
検証候補は `3c06bd4e346d0ecc3982b9e49fa23cde11085e93`（tree `e7ecfa08a33b42fc6833f100cfb6f7ca7c22a72c`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[残件](.local-work/p0/p1-elimination134/3c06bd4/open.csv)を更新した。

### C24　§20.9 GR5 を最低適合の範囲で合格とした

[規格](.local-work/p0/p1-gr5-133/scope.md)、[実装](.local-work/p0/p1-gr5-133/code.md)、
[既存の検査](.local-work/p0/p1-gr5-133/tests.md)を照合した。GR5(a) は §20.1 CR4 の GE09 を要する。
GR5(b) の単位表では、引数を評価した結果が NULL なら 01G11 を通知して取り除く。
非 NULL なら既定の ALL、明示 ALL、DISTINCT のいずれでも 1 回取り込む。COUNT(*) は GR2 で扱う。

- [libpq 回帰](test/client.c)に COUNT・SUM・AVG・MIN・MAX、短い CASE と長い CASE の計 80 件を追加した。
  空入力、OPTIONAL の補完行、未選択枝、途中の整列と射影を区別し、両形式の flag、結果、警告の詳細と回数、
  完了コードを照合した。製品コードの変更はない。
- [配布モジュールの検査](.local-work/p0/p1-elimination134/3c06bd4/elimination133.log)は各版 5,616 件。
  両 flag が無診断の 4,265 件で警告 4,695 回を照合した。別の 40 件では SQL 側の関数と
  式の実行プログラムの関数を各 40 回、警告を 40 回観測した。
  [既存の検査](.local-work/p0/p1-elimination134/3c06bd4/nested127.log)は各版 7,148 件。
- [判定差分](.local-work/p0/p1-elimination134/3c06bd4/bookworm/delta.json)は GR5 のみ。
  §24.2 の意味論の前提一覧でも該当する 1 行だけが変わった。§20.9 SR6・SR8・GR3 は部分判定。

### 次の判定　C24・C25 の単位 AVG と比較の中間値

[規格](.local-work/p0/p1-avg135/iso.md)と[実装](.local-work/p0/p1-avg135/plan.md)を照合した。
[両版での調査](.local-work/p0/p1-avg135/README.md)では、単位 AVG が微小な正確数を SQL numeric に変換するときに
22003 が発生した。中間値の表現範囲に依存するため、例外だけで GR3 違反とは断定しない。
[PG18 の試作](.local-work/p0/p1-avg135/same.patch)は既知の広い尺度に限り比較まで正確数を保持する。
[結果](.local-work/p0/p1-avg135/check135.log)、[回帰案 171 件](.local-work/p0/p1-avg135/reg.sql)と
[既存検査との差分](.local-work/p0/p1-avg135/wire.log)を保存した。試作は今回の合格に算入しない。
数値出力、途中の整列、近似数、長い CASE で乗算自体が範囲外になる場合を区別して次候補を検証する。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-elimination134/3c06bd4/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-elimination134/3c06bd4/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-elimination134/3c06bd4/icu134.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-elimination134/3c06bd4/verify-aux.log)各版 246 本、
[追加の数値試験](.local-work/p0/p1-elimination134/3c06bd4/scales.log)と[丸めの対照](.local-work/p0/p1-elimination134/3c06bd4/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-elimination134/3c06bd4/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,208 / 1,326 | 118 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,204 / 1,326 | 118 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-elimination134/3c06bd4/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,207、部分 118、未検証 0。追加対照は合格 1,203、部分 118、未検証 4。
追加の 1 件は §23.1 D9。§20.9 GR5 が部分から合格に移った。

[部分 118 件](.local-work/p0/p1-elimination134/3c06bd4/open.csv)。モデルは合格 306・部分 50、
意味論は合格 1,198・部分 116。[807 方向](.local-work/p0/p1-elimination134/3c06bd4/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-elimination134/3c06bd4/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-elimination134/3c06bd4/audits.log)、
[抽出した C コード](.local-work/p0/p1-elimination134/3c06bd4/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-elimination134/3c06bd4/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-elimination134/3c06bd4/type134.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-elimination134/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 402.4 MiB を削除した。
[削除記録](.local-work/p0/p1-elimination134/3c06bd4/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-elimination134/storage71.sh)、[配布物](.local-work/p0/p1-elimination134/supplement69.sh)、
[型比較](.local-work/p0/p1-elimination134/type119.sh)、[libpq](.local-work/p0/p1-elimination134/client127.sh)、
[集約の通知検査](.local-work/p0/p1-elimination134/client133.sh)、[補助監査](.local-work/p0/p1-elimination134/audit69.sh)を実行する。

- ソースアーカイブ `5466efaad48bc921fc0d6e1fd2644180e7febc396b2a4b89913694d9f853cbff`
- 実行入力 `55b93a265edf7d3080f781f3552da4f227394096cf0a16baa872f883ed2f8511`
- 台帳入力 `5ac7e6be2451af9b037beaed2c7b9da7d7f875e8246d8f64ffa7b5e61f55f34a`
- [証拠一覧](.local-work/p0/p1-elimination134/evidence.sha256) `76825c4f740b6250ac6f66063595304cc457c7ff903a10c642ab23b42851ebaa`

<a id="p1-product132"></a>
## P1　単位集約での CASE 因子と加減算（2026-12-28 JST）

`codex/p1-plan-470e17a` で `7ea78b2` から継続。ローカル main は `470e17a`。
検証候補は `d494b81c63c5d389385ed1c5b34614d2fc6789ab`（tree `26be403bded27915ee4b69f1355178881a3d0998`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[残件](.local-work/p0/p1-product132/d494b81/open.csv)を更新した。

### C23・C24・C25　§20.7 GR2、§20.9 GR3・GR5、§20.21 GR5 と §20.22

[規格](.local-work/p0/p1-primary130/spec.md)と[レビュー](.local-work/p0/p1-primary130/review.md)を照合した。
`$x` を 10 の −16,383 乗とすると、`SUM(($x*(1/2))*(CASE WHEN $p THEN 1 ELSE 2 END))=$x`
は TRUE の枝で FALSE、ELSE で TRUE。前者の集約値そのものを SQL numeric で出力する場合は 22003。

- [プランナ](src/query/plan.c)は通常の尺度に収まる閉じた選択式、NULLIF、
  文字列選択式の CHAR_LENGTH を広い正確数に掛ける場合、単位 SUM・MIN・MAX の比較まで精度を保つ。
  比較に至る左結合の加減算も、式全体の尺度検査を済ませてから途中の集約を束縛する。
  [回帰](test/sql/query_minimum.sql)に 108 件を追加し、[4 規則の根拠](.local-work/p0/p1-product132/d494b81/bookworm/delta.json)を更新。
- [配布物の結果](.local-work/p0/p1-product132/d494b81/product131.log)では各版で
  1,080 件中 171 件、別の 720 件中 54 件が 22003 から期待する真偽値に変わった。
  数値出力時の 22003 は各 92 件と 24 件。別の 1,944 件では選択式を含む 252 件、
  二段の加算 108 件が TRUE に戻った。近似数のアンダーフローと微小な商の 22003 は各 120 件を確認した。
- [計装](.local-work/p0/p1-factors131/count.md)した 252 件では乗算 3,600 回と NULL 除去 72 回、
  省略・ALL・DISTINCT を含む 756 件では各 10,800 回と 216 回。警告と詳細も照合した。
  [GA04 などの対照](.local-work/p0/p1-factors131/README.md)や重複する試験を合格件数には加えない。
  [既存の libpq 検査](.local-work/p0/p1-product132/d494b81/nested127.log)は各版 7,148 件。

### 次の判定　C24 の §20.9 GR5

[規格](.local-work/p0/p1-gr5-133/scope.md)、[実装](.local-work/p0/p1-gr5-133/code.md)、
[既存の検査](.local-work/p0/p1-gr5-133/tests.md)を点検した。GR5(a) は GE09 のため最低適合から除く。
GR5(b) では到達した単位表の引数、NULL 除去、ALL と DISTINCT を確認する。
集約の引数が手続き本体を含む構文は SR3 により拒否する。

[配布物の追加調査](.local-work/p0/p1-gr5-133/README.md)と[照合](.local-work/p0/p1-gr5-133/audit.log)では、
各版 5,616 件のうち両 flag が無診断の 4,265 件で警告 4,695 回。独立した列と、警告の後に例外に至る
子を区別した。関数統計でも短い CASE と長い CASE の経路を識別できた。
[次のテスト案](.local-work/p0/p1-gr5-133/unit.c)の 70 件を追跡テストに加えた候補で改めて全構成を調べ、
GR5 のみ独立に判定する。現候補では部分判定。AVG の微小な非 NULL 値の 22003 は別途調査する。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-product132/d494b81/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-product132/d494b81/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-product132/d494b81/icu132.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-product132/d494b81/verify-aux.log)各版 246 本、
[追加の数値試験](.local-work/p0/p1-product132/d494b81/scales.log)と[丸めの対照](.local-work/p0/p1-product132/d494b81/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-product132/d494b81/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,207 / 1,326 | 119 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,203 / 1,326 | 119 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-product132/d494b81/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,206、部分 119、未検証 0。追加対照は合格 1,202、部分 119、未検証 4。
追加の 1 件は §23.1 D9。合格数と部分判定の件数は前回と同じ。

[部分 119 件](.local-work/p0/p1-product132/d494b81/open.csv)。モデルは合格 306・部分 50、
意味論は合格 1,197・部分 117。[807 方向](.local-work/p0/p1-product132/d494b81/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-product132/d494b81/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-product132/d494b81/audits.log)、
[抽出した C コード](.local-work/p0/p1-product132/d494b81/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-product132/d494b81/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-product132/d494b81/type132.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-product132/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 402.4 MiB を削除した。
[削除記録](.local-work/p0/p1-product132/d494b81/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-product132/storage71.sh)、[配布物](.local-work/p0/p1-product132/supplement69.sh)、
[型比較](.local-work/p0/p1-product132/type119.sh)、[libpq](.local-work/p0/p1-product132/client127.sh)、
[補助監査](.local-work/p0/p1-product132/audit69.sh)を実行する。

- ソースアーカイブ `e6f1f433b084f972231b128b1e361d0850d8254a854d7d59003740d17744950c`
- 実行入力 `f6e56365325052c45cdbe3e285d25f7e0d6ecec872f7b16a2567bbc3576e1654`
- 台帳入力 `803e3af134d45b55ea73b106d425474025574f05c1576d635e16f815dd333cdd`
- [証拠一覧](.local-work/p0/p1-product132/evidence.sha256) `ba33b56c0ffbb320da80d2c1e3daae3a7e7c4cab1f2301411e920a6002b9cdcd`

<a id="p1-child129"></a>
## P1　EXISTS の子での単位集約と比較（2026-12-28 JST）

`codex/p1-plan-470e17a` で `904f2cc` から継続。ローカル main は `470e17a`。
検証候補は `a8efb1d2e45030248efc6f412c1b5939e92d0d2e`（tree `1683efb085e8fc6136361abaac6d573f9dda26c1`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[残件](.local-work/p0/p1-child129/a8efb1d/open.csv)を更新した。

### C6・C24・C25　§4.8.2 D9・D10、§19.4 GR1、§20.9 GR3・GR5 と §20.21 GR5

[規格](.local-work/p0/p1-child127/spec.md)と[レビュー](.local-work/p0/p1-child127/review.md)を照合した。
EXISTS は子の射影が FALSE や NULL でも行があれば TRUE。投影時に到達した例外と警告も調べた。

- [プランナ](src/query/plan.c)は子の比較に使う単位 SUM・MIN・MAX で、
  選択した枝の入力を外側の行ごとに一度束縛する。数値を比較前に SQL numeric へ格納して
  下位桁を失う経路を避けた。AVG や数値の直接出力には拡張していない。
- [回帰](test/sql/query_minimum.sql)に 132 件を追加し、空入力、相関、繰り返し、未選択枝を対照にした。
  [クライアント](test/client.c)でも警告に続くゼロ除算 22012 と微小な商の 22003、次の要求の復帰を確認した。
  `33a6099` では先に取り消された辺を参照し[全構成で失敗](.local-work/p0/p1-nested128/failed.md)。
  専用の辺を同じ SAVEPOINT 内で用意し、修正後の全構成を最初から検証した。
  [照合スクリプト](.local-work/p0/p1-child129/check.py)の診断一覧にも追加分を反映し、
  従来の 27 件と新規の 2 件すべてを単独 TAP と全 TAP の両方で照合した。
- [配布物の試験](.local-work/p0/p1-child129/a8efb1d/nested127.log)では各版の libpq 7,148 件中、
  子の比較 1,152 件のうち 220 件が 22003 から TRUE に変わった。残る 22003 は 138 件で、
  微小な商の対照と未解決の AVG を含む。集約の対照 1,440 件の変更 18 件はこの調査と重複する。
  明示 CAST の対照で 22023 となる 416 件の扱いは保留した。
- [追加調査](.local-work/p0/p1-child127/README.md)と[評価回数](.local-work/p0/p1-child127/count.md)を参照。
  66 件で乗算と警告の回数を照合。GA04 の対照 1,152 件では 240 件が表を返し、12 件は 22012 に到達した。
  [5 規則の根拠](.local-work/p0/p1-child129/a8efb1d/bookworm/delta.json)を更新し、部分判定を維持した。

### 次の調査　CASE などを因子に含む単位集約

[両版の配布物](.local-work/p0/p1-primary130/README.md)で、正確数の積 W に
`CASE WHEN $p THEN 1 ELSE 2 END` や文字列 CASE の CHAR_LENGTH を掛けたとき、
比較を単位集約に通すと子の外でも 22003 になる場合を確認した。
[§20.7・§20.21・§20.22](.local-work/p0/p1-primary130/spec.md)と[実装](.local-work/p0/p1-primary130/review.md)を参照。
[PG18 の試作](.local-work/p0/p1-primary130/first.patch)では 1,080 件中 171 件、別の 720 件中 54 件が
真偽値に戻り、[数値出力の 22003 と警告](.local-work/p0/p1-primary130/check130.log)を維持した。
試作は合格に含めない。選択式と NULLIF 以外を型推論より先に除外する。
選択枝の評価回数、近似数への変換と宣言尺度の境界を確認する。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-child129/a8efb1d/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-child129/a8efb1d/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-child129/a8efb1d/icu129.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-child129/a8efb1d/verify-aux.log)各版 241 本、
[追加の数値試験](.local-work/p0/p1-child129/a8efb1d/scales.log)と[丸めの対照](.local-work/p0/p1-child129/a8efb1d/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-child129/a8efb1d/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,207 / 1,326 | 119 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,203 / 1,326 | 119 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-child129/a8efb1d/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,206、部分 119、未検証 0。追加対照は合格 1,202、部分 119、未検証 4。
追加の 1 件は §23.1 D9。合格数と部分判定の件数は前回と同じ。

[部分 119 件](.local-work/p0/p1-child129/a8efb1d/open.csv)。モデルは合格 306・部分 50、
意味論は合格 1,197・部分 117。[807 方向](.local-work/p0/p1-child129/a8efb1d/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-child129/a8efb1d/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-child129/a8efb1d/audits.log)、
[抽出した C コード](.local-work/p0/p1-child129/a8efb1d/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-child129/a8efb1d/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-child129/a8efb1d/type129.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-child129/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 402.2 MiB を削除した。
[削除記録](.local-work/p0/p1-child129/a8efb1d/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-child129/storage71.sh)、[配布物](.local-work/p0/p1-child129/supplement69.sh)、
[型比較](.local-work/p0/p1-child129/type119.sh)、[libpq](.local-work/p0/p1-child129/client127.sh)、
[補助監査](.local-work/p0/p1-child129/audit69.sh)を実行する。

- ソースアーカイブ `0d11b445e8a778096187dd69da4e123daff4a3582ca86b9aa9caafc3f0be017c`
- 実行入力 `d418d1c8009a265379e91cfbc097e26dd2d957888e6d594ba65cc2dea3332f67`
- 台帳入力 `1c90dbb32959f00a629255160b30e794897ba7f7c58cb88ebdc8a04ec92bb576`
- [証拠一覧](.local-work/p0/p1-child129/evidence.sha256) `19a52bd7f63f1f986d32d1354df6914a42ce0f1b9614fd5a8c31b0bdac71b61e`

<a id="p1-unit125"></a>
## P1　単位集約と比較の間の算術（2026-12-28 JST）

`codex/p1-plan-470e17a` で `36ab136` から継続。ローカル main は `470e17a`。
検証候補は `59922521e29aaaad036bcaa30d6c3db8ee9a184a`（tree `cc432bf72f12dcf3e05d266968213cd010d80e17`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[残件](.local-work/p0/p1-unit125/5992252/open.csv)を更新した。

### C24・C25　§20.9 GR3・GR5 と §20.21 SR2・GR5

`$x` が 10 の −16,383 乗、`W` が `$x*(1/2)` のとき、`SUM(NULLIF(W,0))>0` は TRUE、
`SUM(NULLIF(W,0))+0>0` は 22003 だった。[観測](.local-work/p0/p1-sum124/README.md)、
[規格](.local-work/p0/p1-sum124/arithmetic.md)と[レビュー](.local-work/p0/p1-sum124/review.md)を参照。

- [プランナ](src/query/plan.c)が比較の直下で単位 SUM・MIN・MAX に符号や四則演算を適用する際に、
  SQL numeric の格納限界を超える中間値を維持する。比較相手と全オペランドを確認し、積の尺度検査を残した。
- [回帰](test/sql/query_minimum.sql)に 207 件追加。商の尺度 1000 で中点の直前・中点・直後を区別した。
  [配布物の試験](.local-work/p0/p1-unit125/5992252/math124.log)は各版で 1,215 件中 238 件が TRUE、
  20 件が NULL に戻った。残りの 22003 は有効数字が失われる除算の 28 件。別の除算 648 件では
  ゼロ除算 20 件が本来の 22012 に戻った。両辺に集約を置く 216 件では右辺の NULL まで到達し、
  除去警告が 36 件増えた。丸め 324 件、乗算の実行回数 324 件と開放値の対照 432 件も照合した。
- 旧版の照合スクリプトが、加算・乗算を挟んだ式も 22003 のままという前提で停止した。
  [今回の照合](.local-work/p0/p1-unit125/check-nullsum125.py)では、非空入力の該当する
  `+0` と `*1` 各 80 件で TRUE と行数の一致を要求し、それ以外の差分を引き続き検査した。
  [NULLIF と検索 CASE](.local-work/p0/p1-unit125/5992252/nullsum122.log)は 1,008 組で一致した。
- [4 規則の根拠](.local-work/p0/p1-unit125/5992252/bookworm/delta.json)を更新。
  子問い合わせ、AVG、比較以外の出力、微小な商の例外発生位置は未確定で、部分判定を維持した。

### 次の調査　EXISTS の子での集約と 22003 の配送

[配布物の追加調査](.local-work/p0/p1-status126/README.md)では、直接式で TRUE になる単位集約の
比較が EXISTS 内で 22003 になった。両版で 1,152 件中 220 件。両形式の flag は無診断。
[原因調査](.local-work/p0/p1-status126/trace/test.log)で子の `staged_input_sql` が影響すると確認した。
[PG18 単独の試作](.local-work/p0/p1-status126/trial.patch)は合格に含めない。
同じ式の反復、外側との相関、行入力の束縛と評価回数を確認する。

[§23.1 の 22003](.local-work/p0/p1-status126/iso.md)は Cor.1 適用後の 16 箇所を整理した。
[明示 CAST](.local-work/p0/p1-status126/code.md)では libpq が 360 件の 22003 を保持した一方、
小数を含む 416 件が 22023 となり、GQL の状態が空だった。GA05 等の任意機能は別途扱う。
[観測結果](.local-work/p0/p1-status126/observed.log)の対照は重複するため、合格数に加算しない。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-unit125/5992252/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-unit125/5992252/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-unit125/5992252/icu125.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-unit125/5992252/verify-aux.log)各版 237 本、
[追加の数値試験](.local-work/p0/p1-unit125/5992252/scales.log)と[丸めの対照](.local-work/p0/p1-unit125/5992252/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-unit125/5992252/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,207 / 1,326 | 119 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,203 / 1,326 | 119 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-unit125/5992252/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,206、部分 119、未検証 0。追加対照は合格 1,202、部分 119、未検証 4。
追加の 1 件は §23.1 D9。合格数と部分判定の件数は前回と同じ。

[部分 119 件](.local-work/p0/p1-unit125/5992252/open.csv)。モデルは合格 306・部分 50、
意味論は合格 1,197・部分 117。[807 方向](.local-work/p0/p1-unit125/5992252/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-unit125/5992252/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-unit125/5992252/audits.log)、
[抽出した C コード](.local-work/p0/p1-unit125/5992252/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-unit125/5992252/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-unit125/5992252/type125.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-unit125/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 402.3 MiB を削除した。
[削除記録](.local-work/p0/p1-unit125/5992252/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-unit125/storage71.sh)、[配布物](.local-work/p0/p1-unit125/supplement69.sh)、
[補助監査](.local-work/p0/p1-unit125/audit69.sh)を実行する。

- ソースアーカイブ `2563da6d55f45ac5cafeee1b82a0949cdcd89ffbc4f979af85fea515b30bccc8`
- 実行入力 `e4f03b7dab9aa1ee9e3d7edf6d9b832889ad33d8ba7dc0f6fd2b4aa10c030095`
- 台帳入力 `5ee60b76670145c403e86a4a8f88b0467e9109798dda3a9df770513738ebabe9`
- [証拠一覧](.local-work/p0/p1-unit125/evidence.sha256) `c9b7196dae7fbeb1061380e771df8aa080452096e2022095bb4c11809ca0baeb`

<a id="p1-nullsum123"></a>
## P1　単位 SUM に渡す NULLIF と検索 CASE（2026-12-28 JST）

`codex/p1-plan-470e17a` で `8963375` から継続。ローカル main は `470e17a`。
検証候補は `3746350a1718cf4bf03f12097c5a9263bd2987b1`（tree `2ac6f76b7dc7e69e5631d5e9b6e5235ad39d9a23`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[残件](.local-work/p0/p1-nullsum123/3746350/open.csv)を更新した。

### C23・C24　§20.7 SR1・GR2 と §20.9 GR3・GR5

`$x` が 10 の −16,383 乗、`W` が `$x*(1/2)` のとき、`SUM(NULLIF(W,0))>0` は
22003 で失敗し、同値な検索 CASE は TRUE を返した。[観測](.local-work/p0/p1-choices122/README.md)、
[規格](.local-work/p0/p1-choices122/spec.md)と[レビュー](.local-work/p0/p1-choices122/review.md)を参照。

- [プランナ](src/query/plan.c)で比較に直接渡す単位 SUM が、NULLIF の結果を SQL numeric に
  変換せずに使えるようにした。最終的な SQL 出力で非ゼロの桁が失われる場合は 22003 を維持する。
- [回帰](test/sql/query_minimum.sql)に比較 132 件、数値出力と到達時のゼロ除算を各 12 件追加した。
  [配布物](.local-work/p0/p1-nullsum123/3746350/nullsum122.log)は各版で 315 件中 4 件が改善。
  別の 1,008 組で検索 CASE と一致し、72 件が TRUE、24 件が本来の 22012 に戻った。
  警告 408 件の状態コードと詳細、[乗算の実行回数](test/t/004_session.pl) 162 件も確認した。
- [4 規則の根拠](.local-work/p0/p1-nullsum123/3746350/bookworm/delta.json)を更新。
  集約の全経路と一般の式の同値性は未確定で、部分判定を維持した。

### 次の調査　単位集約と比較の間の算術

[両版の観測](.local-work/p0/p1-sum124/consumer.sql)で、比較前に単項符号、加減乗算、除算を挟むと
22003 が残る。[原因](.local-work/p0/p1-sum124/code.md)と[除算の対照](.local-work/p0/p1-sum124/div.sql)を参照。
尺度 1000 の商で有効数字が失われる場合を区別する。
[開放プロパティを使う SUM・AVG](.local-work/p0/p1-sum124/scope.md)では数値だけの共用型を
単一の数値型として扱う根拠がなく、§20.9 SR8(d) は部分判定を維持する。試作は合格に含めない。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-nullsum123/3746350/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-nullsum123/3746350/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-nullsum123/3746350/icu123.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-nullsum123/3746350/verify-aux.log)各版 230 本、
[追加の数値試験](.local-work/p0/p1-nullsum123/3746350/scales.log)と[丸めの対照](.local-work/p0/p1-nullsum123/3746350/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-nullsum123/3746350/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,207 / 1,326 | 119 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,203 / 1,326 | 119 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-nullsum123/3746350/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,206、部分 119、未検証 0。追加対照は合格 1,202、部分 119、未検証 4。
追加の 1 件は §23.1 D9。合格数と部分判定の件数は前回と同じ。

[部分 119 件](.local-work/p0/p1-nullsum123/3746350/open.csv)。モデルは合格 306・部分 50、
意味論は合格 1,197・部分 117。[807 方向](.local-work/p0/p1-nullsum123/3746350/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-nullsum123/3746350/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-nullsum123/3746350/audits.log)、
[抽出した C コード](.local-work/p0/p1-nullsum123/3746350/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-nullsum123/3746350/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-nullsum123/3746350/type123.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-nullsum123/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 402.1 MiB を削除した。
[削除記録](.local-work/p0/p1-nullsum123/3746350/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-nullsum123/storage71.sh)、[配布物](.local-work/p0/p1-nullsum123/supplement69.sh)、
[補助監査](.local-work/p0/p1-nullsum123/audit69.sh)を実行する。

- ソースアーカイブ `5e540dd1efded05923612e630c251e8ae4b9617db6b8a83b433ab675ec5c76d7`
- 実行入力 `1bb0e3d96b87d1b1677068fb6fa15e23bd2325f76a8cfd285dc4992f0e5809cb`
- 台帳入力 `dcbb9ca264d85741ae6c096dca9ea25b49020228a0b6cc74304ba59455799684`
- [証拠一覧](.local-work/p0/p1-nullsum123/evidence.sha256) `97909c824b6996f59a07e25a0c22d6b438c7477b7566b547f3646e97d3b2bd7b`

<a id="p1-dynamic121"></a>
## P1　開放プロパティと確定した宣言尺度（2026-12-28 JST）

`codex/p1-plan-470e17a` で `269c1f6` から継続。ローカル main は `470e17a`。
検証候補は `0c05312208d86d6c68815c0638bd3a383215b86c`（tree `c510c0b38b88bff2b80d8c4f20ac3b67fd7ab359`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[残件](.local-work/p0/p1-dynamic121/0c05312/open.csv)を更新した。

### C13・C25　§4.16.5.1 D8～9 と §20.21 SR1～2

開放グラフで `$p` を尺度 15,383 の正確数とすると、`(n.x/2)*$p` の正確数成分の尺度は 16,383。
これに `(1/2)` を掛けると 17,383 になる。CASE・COALESCE・NEXT を挟むと 16,383 に
戻っていた。[修正前の観測](.local-work/p0/p1-derived120/README.md)、
[規格の照合](.local-work/p0/p1-derived120/spec.md)と[実装レビュー](.local-work/p0/p1-derived120/review.md)を参照。

- [プランナ](src/query/plan.c)で尺度が未確定の数値和型に印を付けた。
  [型の結合](src/query/types.c)では成分をまとめる前にこの印を引き継ぐ。
  同じ型名を持つ `n.x+0` の成分を含む場合は、枝の順序にかかわらず尺度を確定しない。
- [回帰](test/sql/query_minimum.sql)の 48 件で両形式の flag、宣言型、値と件数を照合。
  両形式が無診断の 14 件と任意機能の対照 34 件を分けた。
  [配布モジュールの試験](.local-work/p0/p1-dynamic121/0c05312/dynamic120.log)では
  パラメーター利用時の宣言 22 件、小数リテラル使用時の宣言 8 件が修正された。
  派生型 176 件は各版とも宣言と件数を再確認した。
- [4 規則の根拠](.local-work/p0/p1-dynamic121/0c05312/bookworm/delta.json)を更新。
  動的補正で生成される CASE の候補の網羅性、遅延した型の全経路は未確定で、部分判定を維持した。

### 次の調査　SUM に渡す NULLIF と検索 CASE

[両版での観測](.local-work/p0/p1-choices122/nullif.sql)では、`$x` が 10 の −16,383 乗、
`W` が `$x*(1/2)` のとき、`SUM(NULLIF(W,0))>0` が 22003 となり、
同値な検索 CASE は TRUE を返した。両形式の flag は無診断。
[規格](.local-work/p0/p1-choices122/spec.md)、[レビュー](.local-work/p0/p1-choices122/review.md)と
[比較試験](.local-work/p0/p1-choices122/contrast.sql)を参照。
直接の比較と最終的な SQL への数値出力、AVG の境界は区別する。試作は合格に含めない。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-dynamic121/0c05312/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-dynamic121/0c05312/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-dynamic121/0c05312/icu121.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-dynamic121/0c05312/verify-aux.log)各版 225 本、
[追加の数値試験](.local-work/p0/p1-dynamic121/0c05312/scales.log)と[丸めの対照](.local-work/p0/p1-dynamic121/0c05312/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-dynamic121/0c05312/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,207 / 1,326 | 119 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,203 / 1,326 | 119 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-dynamic121/0c05312/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,206、部分 119、未検証 0。追加対照は合格 1,202、部分 119、未検証 4。
追加の 1 件は §23.1 D9。合格数と部分判定の件数は前回と同じ。

[部分 119 件](.local-work/p0/p1-dynamic121/0c05312/open.csv)。モデルは合格 306・部分 50、
意味論は合格 1,197・部分 117。[807 方向](.local-work/p0/p1-dynamic121/0c05312/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-dynamic121/0c05312/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-dynamic121/0c05312/audits.log)、
[抽出した C コード](.local-work/p0/p1-dynamic121/0c05312/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-dynamic121/0c05312/storage.log)も通過した。
[Lean と各版の型比較](.local-work/p0/p1-dynamic121/0c05312/type121.log)は 11,398 行が一致。
[終了処理](.local-work/p0/p1-dynamic121/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 402.2 MiB を削除した。
[削除記録](.local-work/p0/p1-dynamic121/0c05312/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-dynamic121/storage71.sh)、[配布物](.local-work/p0/p1-dynamic121/supplement69.sh)、
[補助監査](.local-work/p0/p1-dynamic121/audit69.sh)を実行する。

- ソースアーカイブ `2145c7d8c8e9fdff5bc910fa0f2064829f77b0ed28cf46cf97ea8f78f5cfddb7`
- 実行入力 `146a6ba6bfe84c9855f41a8bdea8f8e706e99948ce89a8013931bacc54f261af`
- 台帳入力 `df3d8c7059c36df66df6d4a2073a9b568c8b4240d7dcfda20e6491fd6f61fc23`
- [証拠一覧](.local-work/p0/p1-dynamic121/evidence.sha256) `3458f4ecc31bb5ded8354a8dc8198af43ba66d5071c299e56cbe9c87a65a822b`

<a id="p1-precision119"></a>
## P1　積の宣言精度と尺度の境界（2026-12-28 JST）

`codex/p1-plan-470e17a` で `611b5d0` から継続。ローカル main は `470e17a`。
検証候補は `3c4b6eb2fb78dc9f6e954f8f48c20d964db7ca6c`（tree `3e7e53885a17ed5b3d1047386f8965c41c582b9f`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[残件](.local-work/p0/p1-precision119/3c4b6eb/open.csv)を更新した。

### C13・C25　§4.16.5.1 D8～9、§20.21 SR1 と §22.20 SR2

尺度 16,383 の型付き NULL を 131,072 個掛けると、空入力でも宣言型は
`DECIMAL(2147483648,2147352576)`。以前は要求が成功しても観測器が XX000 になった。
[規格の照合](.local-work/p0/p1-width118/scope.md)と[修正前](.local-work/p0/p1-precision117/README.md)を参照。

- [プランナ](src/query/plan.c)で未確定の印を加算せず、宣言精度・尺度を 64 ビットで保持する。
  [宣言の上限](docs/iso_types_ja.md)を超えると要求は 54000 を返す。実値と広い中間値の限界は維持した。
- [型順位](src/query/descriptor_rank.h)で精度を 3322 倍するとあふれる場合がある。
  32 ビットを超える一般十進型を同順位とし、次の比較項目の尺度で順序を復元した。
  [Lean の descriptorRank_order](formal/PggqlFormal.lean) と [C の境界比較](test/types.c)で照合。
  [更新した 4 規則](.local-work/p0/p1-precision119/3c4b6eb/bookworm/delta.json)では §22.20 SR2 の合格を維持。
  以前の C 実装に対する WP は根拠から外した。遅延した宣言と一般の動的算術が残る 3 規則は部分判定。
- [SQL 回帰](test/sql/query_minimum.sql)と[追加照合](.local-work/p0/p1-precision119/3c4b6eb/wide118.log)。
  各版 36 件の式の検査と 186 件の観測に、GQ20 で上限を超える対照 8 件を含む。
  [Lean と各版の C の比較](.local-work/p0/p1-precision119/3c4b6eb/type119.log)は 11,398 行が一致。
  [予備試験](.local-work/p0/p1-width118/README.md)の生成物も削除した。

### 次の調査　開放プロパティで既知の尺度が 16,383 の場合

[両版での観測](.local-work/p0/p1-derived120/edge.sql)で、直接の積は 16,384 でも
CASE・COALESCE・NEXT を挟むと 16,383 に戻る例があった。GL04 を使わない
[パラメーターの対照](.local-work/p0/p1-derived120/known.sql)で、既知の商に由来する尺度と
IV011 の値域を表す同じ数の扱いを分ける。[規格](.local-work/p0/p1-derived120/spec.md)と
[コード調査](.local-work/p0/p1-derived120/review.md)を参照。試作を合格数に含めない。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-precision119/3c4b6eb/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-precision119/3c4b6eb/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-precision119/3c4b6eb/icu119.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-precision119/3c4b6eb/verify-aux.log)各版 221 本、
[追加の数値試験](.local-work/p0/p1-precision119/3c4b6eb/scales.log)と[丸めの対照](.local-work/p0/p1-precision119/3c4b6eb/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-precision119/3c4b6eb/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,207 / 1,326 | 119 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,203 / 1,326 | 119 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-precision119/3c4b6eb/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,206、部分 119、未検証 0。追加対照は合格 1,202、部分 119、未検証 4。
追加の 1 件は §23.1 D9。合格数と部分判定の件数は前回と同じ。

[部分 119 件](.local-work/p0/p1-precision119/3c4b6eb/open.csv)。モデルは合格 306・部分 50、
意味論は合格 1,197・部分 117。[807 方向](.local-work/p0/p1-precision119/3c4b6eb/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-precision119/3c4b6eb/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-precision119/3c4b6eb/audits.log)、
[抽出した C コード](.local-work/p0/p1-precision119/3c4b6eb/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-precision119/3c4b6eb/storage.log)も通過した。
[終了処理](.local-work/p0/p1-precision119/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 402.1 MiB を削除した。
[削除記録](.local-work/p0/p1-precision119/3c4b6eb/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-precision119/storage71.sh)、[配布物](.local-work/p0/p1-precision119/supplement69.sh)、
[補助監査](.local-work/p0/p1-precision119/audit69.sh)を実行する。

- ソースアーカイブ `83510442eb12a39bd2c6be4e3c9cbc200f214843c9b96be77921b236b578e77d`
- 実行入力 `11dea954ec03e04f910b978947268a8ea855a3da0e9cf8e1ab6ffda6f14ba8ee`
- 台帳入力 `c8b4d832484ae11933ca08c695f860002bac5c7089250e81814a960f7e7e9b95`
- [証拠一覧](.local-work/p0/p1-precision119/evidence.sha256) `cdefaec1e5a12a294512f58f1e5309cd7effb099e0d2d3e16dfc3d86fcb13e20`

<a id="p1-factor116"></a>
## P1　符号付きの極値と開放プロパティの商（2026-12-28 JST）

`codex/p1-plan-470e17a` で `718807c` から継続。ローカル main は `470e17a`。
検証候補は `159fab24debf8ee96651cfc4d47f32f7f3a75f08`（tree `e137aac24c45222d3c0da7bcbd387766a46de426`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[残件](.local-work/p0/p1-factor116/159fab2/open.csv)を更新した。

### C13・C24・C25　§4.16.5.1 D8～9、§20.9 SR8、§20.21 SR2

[今回の変更](.local-work/p0/p1-factor116/159fab2/bookworm/delta.json)は 4 規則の試験と根拠。
一般の集約・動的な型候補と、後述の精度限界が未解決のため、4 規則とも部分判定を維持した。
[規格の照合](.local-work/p0/p1-numeric114/spec.md)、[前回の再現](.local-work/p0/p1-numeric114/README.md)と
[宣言の決定方法](docs/iso_types_ja.md)を参照。

`-MIN(n.x/2)`、`+MAX(n.x/2)` では演算結果の値は正しいが、正確数成分の尺度が
1000 から 16383 に広がっていた。[プランナ](src/query/plan.c)で単位の MIN・MAX の引数を
公開されている行の宣言から調べるようにした。NEXT で先行する文の列を読む場合も同じ。
単項符号と ABS を外して一次式を調べる処理を、和の宣言、演算の各オペランド、長い積で共用する。

- [回帰](test/sql/query_minimum.sql)は 4 種類の入力、ノードと辺、直接式と NEXT、18 式で
  288 件。無診断の直接式は 96 件、残り 192 件は GQ20 または GF01 の対照。
  正確数と近似数の同値を用意し、成分の宣言と NULL 許容性、実値のタグと全バイトを照合した。
  0 行では宣言と行数を確認。引数に括弧を付けた `-MIN((n.x/2))` を受理し、
  `-(MIN(n.x/2))` は §20.1 SR7 により 2 件とも 42000 になる。
- [各版の再測定](.local-work/p0/p1-factor116/159fab2/extreme115.log)で前回 176 件中 64 件に生じた
  宣言の差が解消した。別の 390 件では商の 60 件を修正し、INT・INT64 の各 130 件も一致した。
  720 件の比較では ABS の 40 件だけで符号の有無両方の宣言が変化し、実値と診断は同じだった。
  [予備試験](.local-work/p0/p1-extrema115/README.md)のバイナリは削除した。

### 次の調査　C13・C25 の宣言精度

[追加観測](.local-work/p0/p1-precision117/README.md)と[両版の照合](.local-work/p0/p1-precision117/verify.log)。
空入力と型付き NULL で、精度 2147483647 までの積は宣言が確定した。
精度 2147483648 では要求が成功しても型の観測器が XX000 になる。単項符号、極値、
CASE の選択・非選択枝、SUM でも再現。末尾の除算が宣言する尺度は 1000 となる。
17 段の NEXT でも同じ欠落がある。これは GQ20 の対照。
[規格上の条件](.local-work/p0/p1-precision117/spec.md)と[実装の範囲](.local-work/p0/p1-precision117/code.md)を
確認し、値を格納する際の限界と論理的な精度・尺度を区別する。未確定の印と尺度の衝突、
精度から順位を求めるときの積、比較と型結合、平均の尺度に注意する。
上限超過を一律に 54000 や 22003 にする変更は行っていない。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-factor116/159fab2/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-factor116/159fab2/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-factor116/159fab2/icu116.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-factor116/159fab2/verify-aux.log)各版 215 本、
[追加の数値試験](.local-work/p0/p1-factor116/159fab2/scales.log)と[丸めの対照](.local-work/p0/p1-factor116/159fab2/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-factor116/159fab2/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,207 / 1,326 | 119 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,203 / 1,326 | 119 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-factor116/159fab2/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,206、部分 119、未検証 0。追加対照は合格 1,202、部分 119、未検証 4。
追加の 1 件は §23.1 D9。合格数と部分判定の件数は前回と同じ。

[部分 119 件](.local-work/p0/p1-factor116/159fab2/open.csv)。モデルは合格 306・部分 50、
意味論は合格 1,197・部分 117。[807 方向](.local-work/p0/p1-factor116/159fab2/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-factor116/159fab2/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-factor116/159fab2/audits.log)、
[抽出した C コード](.local-work/p0/p1-factor116/159fab2/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-factor116/159fab2/storage.log)も通過した。
[終了処理](.local-work/p0/p1-factor116/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 402.0 MiB を削除した。
[削除記録](.local-work/p0/p1-factor116/159fab2/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-factor116/storage71.sh)、[配布物](.local-work/p0/p1-factor116/supplement69.sh)、
[補助監査](.local-work/p0/p1-factor116/audit69.sh)を実行する。

- ソースアーカイブ `fe35a24f2c70cf8c97b488e5ef9bcb2f2218d80e338ec2a76cf59080758e35f8`
- 実行入力 `97d33c0015bc31f8bcf24ee0f8b31f9ac591ea41d94e8e772aaabc1e51923719`
- 台帳入力 `509109bd2ad50e0a02210d454e80c75158a6bea9a02d689b24dd99aac4ac8a15`
- [証拠一覧](.local-work/p0/p1-factor116/evidence.sha256) `3fed8b73593364f4f052bc6309ccc6346f7b9e1f4aa6a6146d65666dd0e7628c`

<a id="p1-union113"></a>
## P1　暗黙の和型と同名欄への代入（2026-12-27 JST）

`codex/p1-plan-470e17a` で `ceb783e` から継続。ローカル main は `470e17a`。
検証候補は `773b0615fdd7162f00399cfbacfa93b9563a6d88`（tree `32e7781a0c52e474d189e0bee39fe37368860ab1`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[残件](.local-work/p0/p1-union113/773b061/open.csv)を更新した。

### C9・C11　§4.14.3 D8 と §4.15.4 D24

[適用範囲](docs/iso_types_ja.md)と[規格の照合](.local-work/p0/p1-regular112/spec.md)、
[変更した 2 行](.local-work/p0/p1-union113/773b061/bookworm/delta.json)を参照。
**§4.14.3 D8 を合格** とした。GC04・GG01 では、暗黙 IV011 の各格納タグは
少なくとも一成分に属する。演算で宣言が数値の和となる場合には、代入に到達するのは
数値または NULL に限られる。既存列の引渡しと OPTIONAL の補完も調べた。
§4.12.8 の型同士の互換性、動的な式の候補から結果型を決定する手順とは区別する。

- [回帰](test/sql/query_minimum.sql)と[観測器](test/types.c)で、公開欄、各成分の族、NULL 許容性と
  正確数の精度・尺度を検査。同一フレームに対する和の型述語と各成分の判定の論理和を比較した。
  ノードと辺の属性を入れ替え、EXISTS 104 件と射影 336 件で両 flag を確認。
  無診断の射影 240 件中、実値の照合は 160 件、空入力は 80 件。GA04・GL04 の対照を分離した。
- §4.15.4 D24 は部分のまま。5 欄の宣言と実値を 3 状態で組み合わせ、
  243 組に公開順 2 通りと単位・複数行・空入力を掛けた 1,458 件で同名欄を確認した。
  さらに 48 件でノードと辺の属性を同じ行に並べ、同値で異なる数値のタグ、
  U+0000 以後の文字、重複と片側だけの NULL 補完を確認した。圧縮した全経路の受入れは未確定。
- [型付き LET の修正](src/query/plan.c)は任意機能。[前回の失敗](.local-work/p0/p1-iv111/README.md)の
  22023 は型述語の境界なし INT を変換候補に渡したのが原因。対象が全スカラーを含むときだけ
  変換前のフレームを保持する。制約付き型の候補順と不正候補の拒否は維持した。
  [パラメーターの対照](test/sql/query_type_resolution.sql)では 84 件が元の表現を保持し、
  12 件は NOT NULL で拒否した。属性の直接・NEXT など 6 件も確認。
  [入れ子の構造値と宣言伝播](.local-work/p0/p1-regular112/review.md)は引き続き検討する。

[配布モジュールでの再測定](.local-work/p0/p1-union113/773b061/new112.log)。
[予備試験](.local-work/p0/p1-regular112/README.md)と後述の試作用バイナリ・ソースコピーは削除済み。

### 次の調査　C13・C25 の数値宣言と符号

[両版での再現記録](.local-work/p0/p1-numeric114/README.md)、
[照合結果](.local-work/p0/p1-numeric114/verify.log)、[規格の検討](.local-work/p0/p1-numeric114/spec.md)を参照。
§4.16.5.1 D8～9、§20.21 SR2 は部分のまま。以下は予備試験であり、修正は未反映。

- INT・INT64 の宣言は各版 260 件で一致。一方、開放属性の商に対する MIN・MAX に符号を付けると、
  値が正しくても正確数成分の尺度が 1000 から 16383 に広がる。
  [176 件の再現試験](.local-work/p0/p1-numeric114/extrema114.sql)で無診断の直接式 32 件と
  NEXT の対照 32 件に宣言差が出た。括弧で集約を別の値式に入れた場合の §20.1 SR7 の制限と区別する。
  [PG18 試作](.local-work/p0/p1-numeric114/through/plan.c.diff)では差が解消した。
  次は元の欄を優先して単位の極値をたどる処理と ABS を精査し、宣言差を厳密な回帰にする。
- [空入力での積](.local-work/p0/p1-numeric114/precision.sql)は精度 2147483647 まで宣言を取得できた。
  2147483648 では要求が成功しても型の観測器だけが XX000 になる。精度と尺度の格納範囲、
  実行時の値の範囲、実装上限を超えた場合の診断を区別する。試作の 54000 は未確定。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-union113/773b061/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-union113/773b061/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-union113/773b061/icu113.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-union113/773b061/verify-aux.log)各版 210 本、
[追加の数値試験](.local-work/p0/p1-union113/773b061/scales.log)と[丸めの対照](.local-work/p0/p1-union113/773b061/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-union113/773b061/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,207 / 1,326 | 119 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,203 / 1,326 | 119 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-union113/773b061/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,206、部分 119、未検証 0。追加対照は合格 1,202、部分 119、未検証 4。
追加の 1 件は §23.1 D9。§4.14.3 D8 はモデルと意味論の両方の前提。

[部分 119 件](.local-work/p0/p1-union113/773b061/open.csv)。モデルは合格 306・部分 50、
意味論は合格 1,197・部分 117。[807 方向](.local-work/p0/p1-union113/773b061/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-union113/773b061/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-union113/773b061/audits.log)、
[抽出した C コード](.local-work/p0/p1-union113/773b061/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-union113/773b061/storage.log)も通過した。
[終了処理](.local-work/p0/p1-union113/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 402.1 MiB を削除した。
[削除記録](.local-work/p0/p1-union113/773b061/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-union113/storage71.sh)、[配布物](.local-work/p0/p1-union113/supplement69.sh)、
[補助監査](.local-work/p0/p1-union113/audit69.sh)を実行する。

- ソースアーカイブ `6b292d37305df9004378d5301ee10768be6773cfc9a537bab2dc14df1122d3d2`
- 実行入力 `a56c52e6b6092c6a187d4fe9c52ca70648ad4db0b46ca9d997a0e06f965f76fe`
- 台帳入力 `34b8145957fad2e7926a9e927c6a920b1a7c1b7baf9a45d102413eeed10b7ff9`
- [証拠一覧](.local-work/p0/p1-union113/evidence.sha256) `52886eb5333a43cde66c7924df043afcc0084b745377c7d58289b6a96723e115`

<a id="p1-regular110"></a>
## P1　通常代入と NULL の受入れ（2026-12-27 JST）

`codex/p1-plan-470e17a` で `96c911b` から継続。ローカル main は `470e17a`。
検証候補は `e41ff22fd2e90410d9a0b9e41b2ab10147417168`（tree `c06b42a3e5bd11a98dd658ffca974f0151e5d2a4`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)と[残件](.local-work/p0/p1-regular110/e41ff22/open.csv)を更新した。

### C12　§4.17.3 D3～7

[通常代入の適用範囲](docs/iso_types_ja.md)を [規格](.local-work/p0/p1-assignment108/spec.md)、
[規則の選択](.local-work/p0/p1-null109/selection.md)、
[NULL の発生経路](.local-work/p0/p1-null109/nullable.md)で照合した。
[変更した3行](.local-work/p0/p1-regular110/e41ff22/bookworm/delta.json)のうち **D6・D7 を合格** とした。
製品コードの変更なし。[値と宣言の回帰](test/sql/query_minimum.sql)、
[内部の観測](test/types.c)、[任意の対照](test/sql/query_type_resolution.sql)を追加した。

- D6 は宣言の決定後に NULL を許容する型に限って NULL を受け入れること。
  5 欄で全 32 配置、入出力の順、DISTINCT、整列、単位・複数行・空入力を変えた 2,304 件で
  式、射影、公開欄、名前で対応するレコードの型検査と実値を照合した。
  CASE 192 件では宣言を固定し、選択結果を変更。ELSE 省略と NULL 許容性、必須欄と補完行、
  COUNT の 0 と空文字列を区別した。匿名 OPTIONAL など 100 件とノード・辺の開放属性 28 件を確認した。
  0 行から NULL の受入れを推定しない。明示型の LET 60 件は NULL 拒否を含む任意の補助試験。
- D7 は通常代入に使う規則の選択。IV011 の成分、同名の作業欄、参照、数値、真偽値、文字列を区別した。
  §20.7 GR2 の枝の変換は式側で行う。INT32 のみの CASE は IL011 で DECIMAL(131072,0) になり、
  この場合も SQL の受取型は integer。暗黙の LET では入力型を継承する。
  最低適合で §22.10 を明示的に呼ぶ更新・手続呼出しはない。
- D3 は既に型に属する値を中間の和型や作業行で保持する全経路、D4～5 は非所属値を異なる型へ
  通常代入する経路の変換可否と非到達性が未確定。3件とも部分のまま。

[事前試験と訂正](.local-work/p0/p1-null109/README.md)。
COALESCE の引数内でグループ変数を参照しない MIN は [§20.1 SR7](.local-work/p0/p1-null109/aggregate.md) の
42000 で、代入拒否の根拠にはならない。
[配布物の再測定](.local-work/p0/p1-regular110/e41ff22/rows109.log)は各版とも上記 2,684 件。
NULL 除去の警告 72 件と診断本文も照合した。

### 次の調査　C9 の §4.14.3 D8 と C11 の §4.15.4 D24

[規格の整理](.local-work/p0/p1-iv111/spec.md)から、D8 は同じ実値がいずれかの成分へ代入可能であることと
和型への代入可能性の同値を問う。§4.12.8 の双方向の型互換性と区別する。
[次候補の予備試験](.local-work/p0/p1-iv111/README.md)で、両版の所有者入替 104 件、宣言とバイト列 304 件、
3 状態の 5 欄 243 組と列順・入力を変えた 1,458 件を確認した。GA04 の対照は分離する。
[作業レコード](.local-work/p0/p1-iv111/records.md)の欄名と実値の対応も調べる。

[明示型の任意機能](.local-work/p0/p1-iv111/target-iso.md)には未修正の問題がある。
型を付けた独自の LET に PROPERTY VALUE を指定すると数値で 22023 が出る。
[両版の実測](.local-work/p0/p1-iv111/verify.log)で各 96 件中 48 件。
[境界なし INT の重複](.local-work/p0/p1-iv111/target.md)を除くだけでは近似数が正確数に変わる。
PG18 の full 試作では 84 件の値と 12 件の NULL 拒否を確認した。宣言、他の和型、
構造値と既存の型範囲を再検討してから修正する。標準の LET VALUE の受理も別課題。
これらの試験用変更は本体に未反映で、予備試験は合格数に加えていない。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-regular110/e41ff22/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-regular110/e41ff22/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-regular110/e41ff22/icu110.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-regular110/e41ff22/verify-aux.log)各版 209 本、
[追加の数値試験](.local-work/p0/p1-regular110/e41ff22/scales.log)と[丸めの対照](.local-work/p0/p1-regular110/e41ff22/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-regular110/e41ff22/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,206 / 1,326 | 120 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,202 / 1,326 | 120 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-regular110/e41ff22/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,205、部分 120、未検証 0。追加対照は合格 1,201、部分 120、未検証 4。
追加の 1 件は §23.1 D9。D6 と D7 はモデルと意味論の両方の前提。

[部分 120 件](.local-work/p0/p1-regular110/e41ff22/open.csv)。モデルは合格 305・部分 51、
意味論は合格 1,196・部分 118。[807 方向](.local-work/p0/p1-regular110/e41ff22/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-regular110/e41ff22/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-regular110/e41ff22/audits.log)、
[抽出した C コード](.local-work/p0/p1-regular110/e41ff22/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-regular110/e41ff22/storage.log)も通過した。
[終了処理](.local-work/p0/p1-regular110/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 401.7 MiB を削除した。
[削除記録](.local-work/p0/p1-regular110/e41ff22/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-regular110/storage71.sh)、[配布物](.local-work/p0/p1-regular110/supplement69.sh)、
[補助監査](.local-work/p0/p1-regular110/audit69.sh)を実行する。

- ソースアーカイブ `809d76b3c5fb99dc3c3b13b6f931e33afac4e046f8bb6dc0bcd1ae7629efda7e`
- 実行入力 `1e418cfaf30e2fcaf22749322c25ed4083a1c3a09eeb68d8132caab7dfb1673f`
- 台帳入力 `e6889933691290c38d942ab53f6889238cec9401726d846ff7a6935d681f612f`
- [証拠一覧](.local-work/p0/p1-regular110/evidence.sha256) `a88391883222ee255551f71614774db1d59ce1153afed750f0f32b134a32709b`

<a id="p1-strings107"></a>
## P1　呼出しの引数、正確数の値域、CASE の文字列（2026-12-27 JST）

`codex/p1-plan-470e17a` で `72adf19` から継続。ローカル main は `470e17a`。
最終検証候補は `f2fb675d2190f787ca19183beedb2bbafd43b06c`（tree `63a9aa7bf6f2c0af79090bf4d10caecd0a416e28`）。**P1 は未達**。
[完了計画](docs/p1_plan_ja.md)と[部分 122 件](.local-work/p0/p1-strings107/f2fb675/open.csv)を参照。

### C17　§5.3.4 D2 と §22.11～12

[署名](.local-work/p0/p1-strings107/signatures.csv)19 本のうち、GC04・GG01 の
[13 本・33 入力](.local-work/p0/p1-strings107/f2fb675/invocations.log)を照合。
[初期グラフ、保存済み引数と一時指定、相関した子](.local-work/p0/p1-strings107/f2fb675/sites103.log)各版 120 件と
[方向・空グラフ](.local-work/p0/p1-strings107/f2fb675/patterns103.log)各版 432 件で両形式の flag、
結果と例外を確認した。[回帰](test/sql/query_minimum.sql)に 42 件と 144 件を組み込んだ。
§22.11 では公開行を作る `form_projected_tuple`、§22.12 では `emit_distinct_domains` を追った。

中間候補 `006b826` は[4 構成と追加対照 2 構成](.local-work/p0/p1-order105/006b826/integrity.log)を通過したが、
[配布物の追加試験](.local-work/p0/p1-pairs106/README.md)で PG18 が長い CASE の計画中に停止した。
旧版の停止は失敗。旧版 PG19 の同じ長い式は未実行。
[引数](src/query/execute.c)の文字列は短いヘッダーを持つことがある。
[プランナ](src/query/plan.c)が繰り返す枝をまとめる際、通常のヘッダーを前提に長さと内容を読んでいた。
`f2fb675` で両形式ともヘッダーを除き、タグから末尾までを比較するよう修正した。
[修正後の配布物](.local-work/p0/p1-strings107/f2fb675/pairs106.log)は各版で参照 288 件、スカラー 252 件を通過。
別グラフの同じ局所 ID、NULL の位置、UTF-8 の埋込みゼロ、125・126 バイト、負ゼロ、
2^53+1 付近、単純 CASE と 520 枝を含め、回帰で値、全欄、行数を確認した。
同じ行が繰り返される匿名一致から、異なる行の全欄を比較したことまでは示せない。
[6 行の差分](.local-work/p0/p1-strings107/f2fb675/bookworm/delta.json)は試験と根拠のみ。
§22.11～12 の GR2 と §5.3.4 D2、§20.7 GR2 は部分のまま。

### §4.12.6、§4.14.4.2～3、§22.20 と §20.22

[型の順序の検査](test/types.c)で一般十進の尺度 0～16383 と符号付き整数 2 型、
それぞれの NULL 許容性を含めた 32,772 型を照合した。別名を重複排除し、7 値について
値を含む型に絞った後も順序を保つことを検査した。値 7.2500 を含む最小の尺度は 2。
[値を含む型の集合](docs/iso_types_ja.md)、構文上の候補、生成 CASE の宣言型は別々に検査する。
任意の精度指定や小さい整数を含む全候補と生成 CASE の対応は未確定。
[符号の回帰](test/sql/query_type_resolution.sql)は両 flag に報告のない EXISTS の 12 件と
任意機能 GF01 の ABS の 120 件を分けた。演算結果に整数候補を再適用して
`ABS(n.x+0)` が誤って 22003 になり、`ABS(n.u+0.0000)` の尺度が失われる問題を `006b826` で修正。
動的な入力に直接 ABS を適用する際の値域検査は残した。
[事前測定](.local-work/p0/p1-candidates104/README.md)と[配布物](.local-work/p0/p1-strings107/f2fb675/candidates104.log)を照合。
各版 900 件で誤った範囲超過 240 件と尺度の相違 36 件を解消した。任意機能は必須の合格に算入しない。

中間候補の[10 行の差分](.local-work/p0/p1-order105/006b826/bookworm/delta.json)も試験と根拠のみ。
[入力指紋](.local-work/p0/p1-order105/006b826/fingerprints)と[証拠一覧](.local-work/p0/p1-order105/evidence.sha256)を保存し、
[展開物と配布物](.local-work/p0/p1-order105/006b826/cleanup.json) 401.6 MiB と試験用のバイナリを削除した。
過去ログの負例との比較では、型検査の行番号 3981→4043、10707→10769 について
移動前後の検査式を照合した上で行番号を揃えた。状態と診断本文の照合は維持した。
照合用の SQL コピーと、親の tree ID が残っていた補助スクリプトは Git の該当候補と照合して更新し、
終了処理を初めからやり直した。

### 次の調査　C12 の §4.17.3 D3～7

[規格](.local-work/p0/p1-assignment108/spec.md)と[実装](.local-work/p0/p1-assignment108/code.md)から、
既に所属する値の保持、NULL の受入れ、通常代入と格納代入の適用条件を分ける。
[予備試験](.local-work/p0/p1-assignment108/README.md)では両版の配布物で異種 5 列の 360 件と、
NULL の全 32 通りを含む 2,304 件を[照合](.local-work/p0/p1-assignment108/verify.log)した。
PG18 の試験用ビルドでは SQL の受取型を与える前の宣言も調べた。次はこの検査を回帰に取り込み、
NULL を許さない宣言が固定された後の受入れも調べる。予備試験は合格数に含めない。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-strings107/f2fb675/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-strings107/f2fb675/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-strings107/f2fb675/icu107.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-strings107/f2fb675/verify-aux.log)各版 207 本、
[追加の数値試験](.local-work/p0/p1-strings107/f2fb675/scales.log)と[丸めの対照](.local-work/p0/p1-strings107/f2fb675/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-strings107/f2fb675/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,204 / 1,326 | 122 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,200 / 1,326 | 122 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-strings107/f2fb675/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,203、部分 122、未検証 0。追加対照は合格 1,199、部分 122、未検証 4。
追加の 1 件は §23.1 D9。前回から合格と部分の件数は変わらない。

[部分 122 件](.local-work/p0/p1-strings107/f2fb675/open.csv)。モデルは合格 303・部分 53、
意味論は合格 1,194・部分 120。[807 方向](.local-work/p0/p1-strings107/f2fb675/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-strings107/f2fb675/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-strings107/f2fb675/audits.log)、
[抽出した C コード](.local-work/p0/p1-strings107/f2fb675/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-strings107/f2fb675/storage.log)も通過した。
[終了処理](.local-work/p0/p1-strings107/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 401.5 MiB を削除した。
[削除記録](.local-work/p0/p1-strings107/f2fb675/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-strings107/storage71.sh)、[配布物](.local-work/p0/p1-strings107/supplement69.sh)、
[補助監査](.local-work/p0/p1-strings107/audit69.sh)を実行する。

- ソースアーカイブ `dfc1b1edc0148daa2d7d016380880d50486a052335a39d27f46f86e676b64cfc`
- 実行入力 `fb85d939a5412d30dc5ba094ab183ed0ab17323d36566eca5c54f3af4d41dd1b`
- 台帳入力 `de268ed2d54447de96791a35e8ffccd734825f16501ccf0460e9440a96ad8b85`
- [証拠一覧](.local-work/p0/p1-strings107/evidence.sha256) `1d1a144b49130367bb67c83cd3516d818f0b311f7169cea143e13cc6b217e27a`

<a id="p1-status102"></a>
## P1　要求の上限超過と実装定義クラス（2026-12-27 JST）

`codex/p1-plan-470e17a` で `4639adb` から継続。ローカル main は `470e17a`。
検証候補は `faa9fb6f2e93b8468e0b88961eafa168b3497309`（tree `f52bd3f7e1126187536bb4ad0ad21b3fa14a8b2b`）。**P1 は未達**。[完了計画](docs/p1_plan_ja.md)を更新した。

### C7・C31　§4.9.2 D5、§23.1 D3～10・D13

[修正前](.local-work/p0/p1-diag101/README.md)は `CHAR_LENGTH('x')` を 171 個足すと成功し、
172 個では解析時の 54000 に GQL の説明と要求中の例外を示す CONTEXT が付かなかった。
[要求で検出した上限](src/query/execute.c)について、[問い合わせの解析](src/query/parse.c)と
[計画](src/query/plan.c)の報告箇所で明示的に診断を付けるようにした。上限そのものは維持した。
[SQL 回帰](test/sql/query_minimum.sql)で 512 項と超過時、ソース長 2 MiB とその直後、
直接 SQL と両形式の flag を照合。[配布物の再測定](.local-work/p0/p1-status102/faa9fb6/diagnostics.log)では
各版 120 件中、要求の 16 件で説明とマーカーのみが変わった。
追加照合では当初、Git 管理外の条件 XML をソースアーカイブ内に探して失敗した。
原本の SHA-256 を規格入力の記録と突き合わせてから、各版 759 件を再照合した。
SQL 引数の受け渡し、ホスト側の制限超過、
完了後の例外に一括で状態を付けない。[クライアント仕様](docs/client_status_ja.md)を参照。

[台帳](test/conformance/prose-query.csv)の独自クラスがないという除外理由は、既存のソース長超過の
例外と矛盾していた。[§23.1 D9](.local-work/p0/p1-diag101/class.md)を必須に追加。
54 は実装定義の例外クラス、000 はサブクラスなし。非ゼロの独自サブクラスを 54 に使っていないため
D10 は対象外。標準クラス 40 の PGA は D8 で検査。標準条件の XML に独自クラスを追加しない。
[14 行の差分](.local-work/p0/p1-status102/faa9fb6/bookworm/delta.json)で適用範囲と判定が変わったのは D9 のみ。

[クライアント](test/client.c)では要求の項数上限、LEFT・RIGHT、連結、削除済みグラフ、
読取専用トランザクションの例外 6 件、子の静的例外 3 件、警告後の例外 18 件を確認した。
単独と全 TAP で同じ 27 件を照合し、未選択枝、PQclear 後の状態、後続要求の復帰を検査した。
予備試験で CHAR_LENGTH と SUM の SQL 受取型を誤ったため、修正後の試験を使用した。
[静的監査](.local-work/p0/p1-diag101/d5.md)で未分類の経路、実行時の行数制限、
[数値](.local-work/p0/p1-diag101/numeric.md)・[型](.local-work/p0/p1-diag101/types.md)・[構文](.local-work/p0/p1-diag101/syntax.md)ごとの
発生条件が残る。D5、42000、22003、22G03、22G04 は部分のまま。GA05 の数値から STRING・BOOL への変換と
GF01 の CEIL・FLOOR の桁上がりは再現した未修正の対照であり、必須の合格根拠に加えない。

### 次の調査　C17 の §5.3.4 D2

[署名](.local-work/p0/p1-invoke103/signatures.md)は 18 節・19 本・47 入力。
§22.10 の SR と GR は別。GC04・GG01 での[照合先](.local-work/p0/p1-invoke103/routes.csv)は
13 本・33 入力で、§22.16 の入力は 0。§19.9 のラベル述語は G111。§22.3 のラベル照合は別に扱う。
[入口と既存の試験](.local-work/p0/p1-invoke103/inputs.log)を調べた。
[初期グラフ、要求パラメーターと相関した子](.local-work/p0/p1-invoke103/verify.log)は各版 120 件、
[パターンと方向](.local-work/p0/p1-invoke103/verify-pattern.log)は各版 432 件。いずれも両形式の flag に報告なし。
[注釈・グラフの引数](.local-work/p0/p1-invoke103/arguments.md)と[型の候補集合](.local-work/p0/p1-invoke103/type-arguments.md)を参照。
[追加観測](.local-work/p0/p1-invoke103/evidence.sha256)は回帰に取り込む前の結果。
次に §4.12.6 と §4.14.4.2～3 から §22.20 に渡す候補の省略と順序を分けて調べる。
複数の引数を短縮して保持する実装の同値性と、暗黙の値の対を含む全呼出しの検査が未完。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-status102/faa9fb6/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-status102/faa9fb6/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-status102/faa9fb6/icu102.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-status102/faa9fb6/verify-aux.log)各版 202 本、
[追加の数値試験](.local-work/p0/p1-status102/faa9fb6/scales.log)と[丸めの対照](.local-work/p0/p1-status102/faa9fb6/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-status102/faa9fb6/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,204 / 1,326 | 122 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,200 / 1,326 | 122 | 4 | 6 / 12 |

[従来の必須 1,325 件](.local-work/p0/p1-status102/faa9fb6/compare.log)は各構成で全 ID を照合した。
配布用と同期で合格 1,203、部分 122、未検証 0。追加対照は合格 1,199、部分 122、未検証 4。
表の合格増 1 件は追加義務 D9 の分で、従来の部分判定数は変わらない。

[部分 122 件](.local-work/p0/p1-status102/faa9fb6/open.csv)。モデルは合格 303・部分 53、
意味論は合格 1,194・部分 120。[807 方向](.local-work/p0/p1-status102/faa9fb6/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-status102/faa9fb6/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-status102/faa9fb6/audits.log)、
[抽出した C コード](.local-work/p0/p1-status102/faa9fb6/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-status102/faa9fb6/storage.log)も通過した。
[終了処理](.local-work/p0/p1-status102/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 401.3 MiB を削除した。
[削除記録](.local-work/p0/p1-status102/faa9fb6/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-status102/storage71.sh)、[配布物](.local-work/p0/p1-status102/supplement69.sh)、
[補助監査](.local-work/p0/p1-status102/audit69.sh)を実行する。

- ソースアーカイブ `37d5a2ae03337f14216b71c431d25d46199a29454c535db17d818bd4f0d54df5`
- 実行入力 `ab6663768739e4f50cdd0a6ee01dd37f6fb1904ea8df1c4ae29b818ab9b1899e`
- 台帳入力 `98a7387f69d6ea32aead43cb52f8914bb4774924e9b11d32924787723693e6d4`
- [証拠一覧](.local-work/p0/p1-status102/evidence.sha256) `e1c4f86f3919e0ece13c6c26b6f28595166e662a3255f8e124190ff75490343e`

<a id="p1-records99"></a>
## P1　暗黙の構文、子のレコードと集約引数（2026-12-27 JST）

`codex/p1-plan-470e17a` で `3d28638` から継続。ローカル main は `470e17a`。
検証候補は `1d0baa57be68bb47b0bd87f50977182b36b8517e`（tree `0b5743cf0685a4d7ccf768a327b1ba162cca36c3`）。**P1 は未達**。[完了計画](docs/p1_plan_ja.md)を更新した。
この候補では製品コードを変更せず、回帰と規則ごとの根拠を追加した。

### C17　§5.3.2.6 D1

[暗黙要素の一覧](.local-work/p0/p1-records96/defaults.md)と[最低適合の範囲](docs/iso_24_2_ja.md)を照合。
[入れ子の試験](test/sql/query_minimum.sql)では、子で固定名 a と局所名 m を得たあと、
星印、m 単独、明示別名のどれでも局所名だけを返すことを[内部の宣言](test/types.c)でも調べた。
既定・ALL・DISTINCT、通常・空、暗黙・明示 YIELD の 36 件、固定名の衝突 12 件と、
辺と両端のプロパティを変えた集約 24 件を照合。明示 YIELD は GQ19 の対照。
[配布用モジュールでの再検証](.local-work/p0/p1-records99/1d0baa5/records.log)を含め、
合致モード、並行辺とループ、NULL の整列、ELSE、量指定、文字列、数値、カタログの省略形を確認し、
D1 を合格に変更した。§16.3 SR11 の明示名列と SR12～14 で補完した列は区別する。
GR4 の順序や初回 MATCH の GR6(f) は引き続き部分判定。

### C11・C24　§4.15.4 D16・D23・D24 と §20.9 SR6

[親子の評価](test/sql/query_minimum.sql)で幅 5・129、深さ 0・520、空・重複・NULL を含む
56 件を検査し、到達した場合の 22012 と未評価を区別した。
[幅 128・129 の 16 件](test/sql/query_binding_column_order.sql)では保存した行と出力の差を両方向で調べ、
5 フィールドの宣言への所属も検査した。DISTINCT の代表行は[行全体で比較](test/sql/query_binding_tables.sql)した。

集約 282 件で RETURN と入力側 ORDER BY の計 564 箇所の引数を直接射影と比較した。
[予備測定](.local-work/p0/p1-arg98/verify.log)で不明だった 144 箇所は、動的算術の
`DECIMAL(147455,16383) | FLOAT64` と CASE・COALESCE の `IV011 | DECIMAL(131072,0)` を
各構成型の NULL 許容性まで照合した。匿名の 60 件では両方の flag も検査した。
名前付き要素や明示 CAST の対照から必須範囲の合格を推定しない。
[台帳差分](.local-work/p0/p1-records99/1d0baa5/bookworm/delta.json)は上記 5 規則。
レコードの全経路とグループ化や入れ子を含む集約の根拠は未完のため、D1 以外の 4 件は部分のまま。

### 次の調査　C7・C31

[§23.1 表8 と発生源](.local-work/p0/p1-conditions100/README.md)を照合。
[各版の追加測定](.local-work/p0/p1-conditions100/verify.log)は 126 件と 96 件で、
通常の到達・未選択・COUNT の先行警告を比較した。
[未適用の libpq 回帰案](.local-work/p0/p1-conditions100/client.patch)で静的例外 3 件、
実行時例外 18 件とその未選択枝を試行した。[予備検証](.local-work/p0/p1-conditions100/evidence.sha256)は
次の候補で再検証する。42000、22G03、22G04、22003 と §4.9.2 D5 は部分のまま。

[別の追加測定](.local-work/p0/p1-diag101/verify101.log)では子の EXISTS で各版 318 件を比較した。
開放プロパティの整数 1 から STRING と BOOLEAN への明示 CAST はいずれも 42804。
§20.8 表4 では前者は変換可能で、後者は動的な入力が不適合なら GR4(b) の 22G03 が必要。
131,072 桁の 9 に小数部 .1 を付けた値の CEIL と、負値の FLOOR は PostgreSQL の 22003 になり、
GQL の説明と要求中の例外を示す情報がない。GA05 と GF01 の対照であり、必須規則の判定には加えない。
集約の存在確認から合計値の正しさは推定しない。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-records99/1d0baa5/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-records99/1d0baa5/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-records99/1d0baa5/icu99.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-records99/1d0baa5/verify-aux.log)各版 193 本、
[追加の数値試験](.local-work/p0/p1-records99/1d0baa5/scales.log)と[丸めの対照](.local-work/p0/p1-records99/1d0baa5/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-records99/1d0baa5/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,203 / 1,325 | 122 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,199 / 1,325 | 122 | 4 | 6 / 12 |

[部分 122 件](.local-work/p0/p1-records99/1d0baa5/open.csv)。モデルは合格 303・部分 53、
意味論は合格 1,193・部分 120。[807 方向](.local-work/p0/p1-records99/1d0baa5/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-records99/1d0baa5/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-records99/1d0baa5/audits.log)、
[抽出した C コード](.local-work/p0/p1-records99/1d0baa5/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-records99/1d0baa5/storage.log)も通過した。
[終了処理](.local-work/p0/p1-records99/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 401.3 MiB を削除した。
[削除記録](.local-work/p0/p1-records99/1d0baa5/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-records99/storage71.sh)、[配布物](.local-work/p0/p1-records99/supplement69.sh)、
[補助監査](.local-work/p0/p1-records99/audit69.sh)を実行する。

- ソースアーカイブ `4028553c4eacc8f1d440c15fdcc789aa9f338967220cf3e26a7a032fd8159e45`
- 実行入力 `fd5b780fed5b9cb19e9d6fe7695efd82f14beac2a1e3a14077e18245420ce83c`
- 台帳入力 `8eb9f7a6e5b663e346be5d753d9fe50f212d7dfc22ffbc922919ec71ad8d1825`
- [証拠一覧](.local-work/p0/p1-records99/evidence.sha256) `8192671489b564708aa974948cc8a8678dfb48ac716746642665a6fa8fea13a9`

<a id="p1-length95"></a>
## P1　LEFT・RIGHT の長さと共有した EXISTS の列宣言（2026-12-27 JST）

`codex/p1-plan-470e17a` で `05ad0ea` から継続。ローカル main は `470e17a`。
検証候補は `b60d664605c0431e2404cb647a0a0f04355cb882`（tree `83875244360d4fdaeebf0446e93446e3baa6ca90`）。**P1 は未達**。[完了計画](docs/p1_plan_ja.md)を更新した。

### C26・C19　§20.24 SR1、§14.11 SR11 と §16.17 SR5

[規格](.local-work/p0/iso.txt)の §20.22・§20.24 と [IW022 の扱い](docs/iso_24_2_ja.md)を照合した。
[プランナー](src/query/plan.c)は、長さが NULL になり得るかどうかを ABS・CEIL・FLOOR と
MOD の両項までたどる。数値式自体の宣言型は維持した。長さが NULL の場合は GR1(c) に従う。
共有した単位 EXISTS でも文字数や整数以外の長さを認め、各出現の結果列を個別に決定する。
[回帰](test/sql/query_minimum.sql)では独立した計画と宣言・公開名を照合し、未評価の枝と
評価時の負の長さ 22011・ゼロ除算 22012 を区別した。

[各版の配布モジュール](.local-work/p0/p1-length95/b60d664/slice-headings.log)で
[修正前](.local-work/p0/p1-slice93/verifyb29.log)と 832 件を比較した。
直接式の宣言 56 件と共有時の見出し検査 424 件が改善した。明示した `CAST(NULL AS INT)`
の 8 件は値が得られても内部の列宣言を確認できない。GF01・GL04 の任意機能を含む対照も
最低適合の合格根拠には含めない。[台帳差分](.local-work/p0/p1-length95/b60d664/bookworm/delta.json)は
3 規則の試験参照と根拠のみで、いずれも部分判定。
`1425bd9` の予備ログ 4 本は上書きされたため比較には使わず、`b29d01c` の再測定を使用した。
正式検証の記録は保持している。
旧版との全件一致を要求した追加照合 `slices63` は初回に不一致だった。
[比較条件](.local-work/p0/p1-length95/alias63.py)に GF01 の既知の 7 形と両方向、通常・空の
組合せを明記した。[264 件の再照合](.local-work/p0/p1-length95/b60d664/alias.log)で 28 件の
非 NULL への宣言変更だけを確認した。実行結果と両方の機能診断は不変。
実値のある長さを INT32 に CAST する別の 8 件は NULL 許容のままで、上の共有時の 8 件とは区別する。

### 次の調査　C11・C17・C24

§4.15.4 D16・D23・D24 の[追加観測](.local-work/p0/p1-records96/verify94.log)を各版 162 文で再実行した。
同名変数の参照先と例外の有無を照合した。OFFSET は GQ12 の対照。[入力の幅と相関](.local-work/p0/p1-records96/verify96.log)は
各版で 96 件。幅 5・128 と 129 で子と孫の値、NULL、重複、到達時の 22012 を確認した。
初回は準備用 INSERT が 4 パターンの上限を超えたため、2 文に分けて実行した。
別の 48 件では閉じたレコードの 5 列を保存値と比較した。GA04・GQ01 は対照。
全経路での所属、比較可能性と異なる見出しに対する §16.3 GR6(f) は保留。

[§5.3.2.6 D1](.local-work/p0/p1-records96/defaults.md) の [144 件](.local-work/p0/p1-records96/default.log)と
[明示 YIELD との比較](.local-work/p0/p1-records96/verify-yield.log)で固定名との衝突と省略した別名を確認した。
明示 YIELD は GQ19 の対照。§16.3 SR11 の明示名列と SR12 の補完後の列を区別し、GR4 の解釈は保留。

§20.9 SR6 は [PG18.7 の観測用ビルド](.local-work/p0/p1-records96/verify-arg.log)で
COUNT、MIN、MAX、SUM、AVG の引数を同じ式の直接射影と比較した。単位・通常・空入力と
既定・ALL・DISTINCT で RETURN と入力側 ORDER BY 各 630 件が一致した。
さらに 1,440 件では 912 件が一致し、動的な式の 144 件は補助関数で型を特定できず、384 件は 42000。
[観測用コード](.local-work/p0/p1-records96/operand96.c)はテスト用であり、正式検証には含めない。
[追加調査の証拠一覧](.local-work/p0/p1-records96/evidence.sha256)を保存した。
次の[回帰案](.local-work/p0/p1-records97/candidate.patch)は未適用。両版の追加ブロックと
[PG18.7 の query_minimum](.local-work/p0/p1-records97/query_minimum-18.log)を試行した。
台帳の差分を確認してから、変更後の同一候補を 4 構成で再検証する。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-length95/b60d664/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-length95/b60d664/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-length95/b60d664/icu95.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-length95/b60d664/verify-aux.log)各版 183 本、
[追加の数値試験](.local-work/p0/p1-length95/b60d664/scales.log)と[丸めの対照](.local-work/p0/p1-length95/b60d664/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-length95/b60d664/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,202 / 1,325 | 123 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,198 / 1,325 | 123 | 4 | 6 / 12 |

[部分 123 件](.local-work/p0/p1-length95/b60d664/open.csv)。モデルは合格 302・部分 54、
意味論は合格 1,192・部分 121。[807 方向](.local-work/p0/p1-length95/b60d664/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-length95/b60d664/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-length95/b60d664/audits.log)、
[抽出した C コード](.local-work/p0/p1-length95/b60d664/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-length95/b60d664/storage.log)も通過した。
[終了処理](.local-work/p0/p1-length95/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 401.0 MiB を削除した。
[削除記録](.local-work/p0/p1-length95/b60d664/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-length95/storage71.sh)、[配布物](.local-work/p0/p1-length95/supplement69.sh)、
[補助監査](.local-work/p0/p1-length95/audit69.sh)を実行する。

- ソースアーカイブ `ea5c2431d716a61815438c2b5a98d14a28fcc56bcc5813110dd921a08c6e9dd0`
- 実行入力 `4ec0555c129eca39c73eef64ca53bd420ab27d54faf0a99fe2e105b1594046c8`
- 台帳入力 `50c3179f20397a31c06b770f94001e1930076b018463c9e8a55c694d0d4f5cc2`
- [証拠一覧](.local-work/p0/p1-length95/evidence.sha256) `21b8587c42c38f5dbbe591d62549fb56e3318a4d59283cb7a7cf916247a81219`

<a id="p1-overrides92"></a>
## P1　保存済みパラメーターに対する型タグなし NULL（2026-12-27 JST）

`codex/p1-plan-470e17a` で `8ae5f7b` から継続。ローカル main は `470e17a`。
検証候補は `b29d01c762b51f0b2132615dc2680da0eb757b93`（tree `21b51311d994e620bae38f81898d0dd43f0ff298`）。**P1 は未達**。[完了計画](docs/p1_plan_ja.md)を更新した。

### C22　§20.4 SR3 と §22.1 SR5(d)

[規格](.local-work/p0/iso.txt)と[正誤票](.local-work/p0/cor.txt)に従い、同じ要求辞書の一つの名前には
同一の宣言型を適用する。型タグのない SQL NULL は GQL の裸の NULL リテラルとは区別する。
[IW006](docs/phase_2_features_ja.md) の入力規約として、同名の保存済みスカラーがあればその型を採用した。
[初回の参照](src/query/parse.c)で[要求辞書](src/query/execute.c)に型を補い、保存値は読み替えない。
コピー先が既存のパラメーターでも、参照元の型を確定してから代入する。
先行する SET、明示フレーム、直接 SQL の API、保存型がない場合の従来動作は維持した。

[回帰](test/sql/query_minimum.sql)の `saved_parameter_overrides` と `saved_parameter_mixed` で
BOOL、INT32、STRING、正確数の保存値と保存された NULL、直接比較、単純 CASE、コピー、
異種の代入拒否、空入力と未評価の枝を検査する。
[各版の追加試験](.local-work/p0/p1-overrides92/b29d01c/saved-overrides.log)では 872 件中 46 件と
コピーの観測 480 件中 84 件が変わり、対応する型付き NULL と一致した。
尺度 0・2・4・18・200 の計 60 件を直接式とコピー先で照合した。
保存型のない SQL NULL、一般の部分型判定などが残るため両規則は部分判定。
[試験参照と根拠の差分](.local-work/p0/p1-overrides92/b29d01c/bookworm/delta.json)のみで合否は不変。

### 次の調査　C26 と C11

§20.24 SR1 と §4.17.4.3 の LEFT・RIGHT を[両版で再観測](.local-work/p0/p1-slice93/verifyb29.log)。
長さに ABS を挟む場合の宣言と、文字数・小数・近似数を使う共有 EXISTS の見出しを調べた。
[PG18.7 の試作](.local-work/p0/p1-slice93/candidate93.patch)では、[宣言と各出現の検査](.local-work/p0/p1-slice93/trial.log)
で 56 件の宣言と 424 件の見出しを修正した。明示 CAST の 8 件は未解決。
GF01 と GL04 は任意機能の対照。実際に長さが NULL のときは GR1(c) を優先して NULL を返す。
`1425bd9` でのこの調査の生ログ 4 本は再実行時に上書きした。旧集計と正式検証記録は残っている。
新しい比較の基準には `b29d01c` の配布モジュールで取り直した[生ログ](.local-work/p0/p1-slice93/b29/shared93-18.log)を使う。
試作はこの候補の合格根拠に含めない。

§4.15.4 D16・D23・D24 の[追加観測](.local-work/p0/p1-records94/verify.log)は各版 162 文。
同名要素の値を判別する COUNT と、自然結合前に候補の値を参照する WHERE を比較した。
OFFSET は GQ12 の対照。全経路での実値の所属と比較可能性、異なる見出しの GR6(f) は保留した。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-overrides92/b29d01c/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-overrides92/b29d01c/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-overrides92/b29d01c/icu92.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-overrides92/b29d01c/verify-aux.log)各版 178 本、
[追加の数値試験](.local-work/p0/p1-overrides92/b29d01c/scales.log)と[丸めの対照](.local-work/p0/p1-overrides92/b29d01c/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-overrides92/b29d01c/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,202 / 1,325 | 123 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,198 / 1,325 | 123 | 4 | 6 / 12 |

[部分 123 件](.local-work/p0/p1-overrides92/b29d01c/open.csv)。モデルは合格 302・部分 54、
意味論は合格 1,192・部分 121。[807 方向](.local-work/p0/p1-overrides92/b29d01c/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-overrides92/b29d01c/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-overrides92/b29d01c/audits.log)、
[抽出した C コード](.local-work/p0/p1-overrides92/b29d01c/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-overrides92/b29d01c/storage.log)も通過した。
[終了処理](.local-work/p0/p1-overrides92/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 401.0 MiB を削除した。
[削除記録](.local-work/p0/p1-overrides92/b29d01c/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-overrides92/storage71.sh)、[配布物](.local-work/p0/p1-overrides92/supplement69.sh)、
[補助監査](.local-work/p0/p1-overrides92/audit69.sh)を実行する。

- ソースアーカイブ `8c0141e54bfd3d341dc29a6afcae9bc18b2807590d56bafda399aab9cdcafe11`
- 実行入力 `0f5e2996e8ac2127853841d2f4154a7b74a292a69a2043a374ef6673d76633e4`
- 台帳入力 `7892b5b177ca6e079271217c934237abef1d78b2915a555260ab611d4a2a004f`
- [証拠一覧](.local-work/p0/p1-overrides92/evidence.sha256) `06d6ca7e7a8e9a61b490913778ab0684f7c35c67f543010ed7073f2bdf8f9838`

<a id="p1-natural90"></a>
## P1　自然結合の前提と子の CASE（2026-12-27 JST）

`codex/p1-plan-470e17a` で `fd9b1d8` から継続。ローカル main は `470e17a`。
検証候補は `1425bd9ef465f10f92a666e01e136a26b7206e75`（tree `b789a7394400aafd08eb91ec02b5c45251835491`）。**P1 は未達**。必須 1,325 件のうち新たに 3 件を確認した。
[完了計画](docs/p1_plan_ja.md)と[規則の根拠](docs/iso_24_2_ja.md)を参照。

### C3・C11　自然結合と同名のフィールド

[規格](.local-work/p0/iso.txt)と[正誤票](.local-work/p0/cor.txt)に照らし、§4.15.4 D13 の
閉じたレコードの比較可能性と各同名フィールドへの §22.18 の適用を確認した。
[型検査](test/types.c)で二つの名前の有無、要素の種類、NULL 許容性を左右 625 組で検査する。
§4.3.6 D20・D24 は §16.3 GR6(g) の順序指定のない内側の表に適用する。
[回帰](test/sql/query_minimum.sql)の `join_fixed_fields` は両 API で機能診断のない 72 文。
`join_bags` は 56 文を独立に求めた多重集合と比較する。並行辺、ループ、NULL、匿名の重複を区別した。
`join_widths` は内外の幅 128・129 と共有名 64・65 の境界を検査する。32 組で比較位置を調べ、
末尾の辺またはノードだけが異なる例、絞り込みのない 3 文でも値を確認した。
異なる見出しでの §16.3 GR6(f) の 22G04、D21 の追加方向は部分判定を維持した。

### C20　子の THEN と ELSE にだけ現れる親変数

[パーサー](src/query/parse.c)で、子の投影・整列が使う親変数を、到達しない結果枝も含めて集める。
[プランナ](src/query/plan.c)では、子の終端整列で別名と同時に使う非公開の要素の型を保持する。
[回帰](test/sql/query_iso_flags.sql)の `where_exists_case_headings` は両 API の診断位置、入力型と結果を 132 文で検査する。
[追加の照合](.local-work/p0/p1-natural90b/1425bd9/case-joins.log)で各版 1,024 文のうち 384 文に子の GA04 が増え、
実行可能な 960 文の結果は不変。セレクターや WHEN 条件に限った 120 文の判断を保留し、構文エラー 64 文も対照に限った。

初回候補 `d2ff754` は [query_graph_ddl の失敗](.local-work/p0/p1-params91/ddl91-18.log)で除外した。
親の THEN にある n はグラフ条件全体の入力に含まれ、ELSE 内の匿名 MATCH の見出しにはない。
[試験](test/sql/query_graph_ddl.sql)は親 1 件と子 30,000 件の GA04 の位置をすべて比較し、
n を参照しない対照は親だけに保った。[削除記録](.local-work/p0/p1-natural90/d2ff754/removed.json)。

### 次の調査　C22 のパラメーター宣言型

§20.4 SR3・§22.1 SR5(d) と IW006 を照合。[両版で各 1,352 件](.local-work/p0/p1-params91/verify.log)。
同名の保存済みスカラーを型タグなしの SQL NULL で上書きしたところ、型付き NULL と比較して
通常の要求で 46 件、コピーの観測で 84 件に差があった。保存元が STRING でも新規のコピー先が BOOL になる。
[試作](.local-work/p0/p1-params91/candidate91.patch)では保存元の型を要求辞書に一度設定する。
[PG18.7 で差が解消](.local-work/p0/p1-params91/refined.log)した。尺度検査 60 件と
[単体の回帰](.local-work/p0/p1-params91/refined91/test91.log)も通った。
この試作は `1425bd9` に含めず、合格に算入していない。適用後は必ず同一候補を 4 構成で再検証する。
型タグも保存済みの宣言もない入力、任意機能の構造型、部分型の一般則は別途確認する。

C26 の [追加観測](.local-work/p0/p1-slice93/verify.log)では、左右の切出しの長さに
`ABS(CHAR_LENGTH('x'))` を使うと、単項プラスの対照と異なり、宣言が NULL 許容に広がった。
共有する単位 EXISTS では、独立に計画した対照と同じ見出しが全出現にあるかを検査した。
各版 96 文中 72 文で検査用関数の件数確認が失敗した。通常の実行結果は全件一致。
§20.24 SR1 の判定は保留し、長さが実際に NULL の場合を区別して調べる。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-natural90b/1425bd9/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-natural90b/1425bd9/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-natural90b/1425bd9/icu90.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-natural90b/1425bd9/verify-aux.log)各版 174 本、
[追加の数値試験](.local-work/p0/p1-natural90b/1425bd9/scales.log)と[丸めの対照](.local-work/p0/p1-natural90b/1425bd9/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-natural90b/1425bd9/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。
[検証済みの 8e3736e との差](.local-work/p0/p1-natural90b/1425bd9/bookworm/delta.json)は
上の 3 件の合否・根拠・試験と §14.10 SR4、§16.3 SR20・SR25、§16.17 SR5、§19.4 GR1、
§22.6 GR4、§22.13 SR2 の根拠・試験。モデルと意味論の前提一覧はともに 3 件を更新した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,202 / 1,325 | 123 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,198 / 1,325 | 123 | 4 | 6 / 12 |

[部分 123 件](.local-work/p0/p1-natural90b/1425bd9/open.csv)。モデルは合格 302・部分 54、
意味論は合格 1,192・部分 121。[807 方向](.local-work/p0/p1-natural90b/1425bd9/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-natural90b/1425bd9/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-natural90b/1425bd9/audits.log)、
[抽出した C コード](.local-work/p0/p1-natural90b/1425bd9/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-natural90b/1425bd9/storage.log)も通過した。
[終了処理](.local-work/p0/p1-natural90b/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 401.0 MiB を削除した。
[削除記録](.local-work/p0/p1-natural90b/1425bd9/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-natural90b/storage71.sh)、[配布物](.local-work/p0/p1-natural90b/supplement69.sh)、
[補助監査](.local-work/p0/p1-natural90b/audit69.sh)を実行する。

- ソースアーカイブ `95edc44b9f0ed697e60c2f91ed4d5bc6186042ba3661a82a06cac9fc89f44804`
- 実行入力 `de25b3f7c8d6d9cc61e4eadfa400ed47a686267464164596e2a5c7a73e805195`
- 台帳入力 `8a71725476f14e95eb6c0a0462d678e6f268295ff62c6c8947537c0d90da7098`
- [証拠一覧](.local-work/p0/p1-natural90b/evidence.sha256) `c0f611d0909879fe631c17ce4c444ca6d9cf1d5805f2030732bd5cca6ffbe644`

<a id="p1-sort87"></a>
## P1　子の整列に使う親変数と公開別名（2026-12-27 JST）

`codex/p1-plan-470e17a` の `dc7955e` から継続。ローカル main は `470e17a`。
検証候補は `8e3736e7013b851acf0d22fba5454d09465e4ac5`（tree `eae350c3ef809a17bc885030559fbd270de75dc2`）。**P1 は未達**。必須規則の判定変更はない。
[完了計画](docs/p1_plan_ja.md)に次の調査と合格に必要な確認を記録した。

### C20　子の MATCH の入力と整列用の参照

[規格](.local-work/p0/iso.txt)と[正誤票](.local-work/p0/cor.txt)の §16.3 SR25、
§20.12 SR10、§22.6 GR4、§16.17 SR5、§14.10 SR4 を照合。
[パーサー](src/query/parse.c)で、グラフ条件の子が整列のためにだけ使う親変数を集める。
先頭は宣言前、途中は宣言後の名前を見る。終端のキーでは複合式の中の公開別名も区別する。
[プランナ](src/query/plan.c)では整列用の非公開入力を保持し、子を計画した後も親の条件に
同じ参照集合を再現する。集約の引数、グループ化、別の検索条件を挟む参照、同名の再宣言だけによる
相関と §16.3 GR6(f) は未確定。計算結果のスカラー別名をプロパティの所有者とはみなさない。

[回帰](test/sql/query_iso_flags.sql)の `where_exists_order_headings` は 190 文。
[型の検査](test/types.c)で、先頭の整列前の単位表と整列後の MATCH の入力を区別した。
PG18.7 では[旧版の診断](.local-work/p0/p1-sort87/base87/query_iso_flags.log)で
`ORDER BY m IS NOT NULL MATCH (:C20One)` の子の GA04 がなく失敗し、
[修正後](.local-work/p0/p1-sort87/final87/query_iso_flags.log)は通過した。
[配布モジュールでの照合](.local-work/p0/p1-sort87/8e3736e/child-order.log)は各版 396 文。
先頭・途中・終端で各 20 文、別名と親変数などの対照でさらに 36 文に GA04 が増えた。
スカラー別名 32 文とノード別名 16 文で誤った固定名競合の 42000 が解消した。
332 文の見出しを検査し、残る 54 文の 42000 と 10 文の 0A000 は既存動作の対照に限る。

### 次に審査する規則

- [§4.3.6 D20・D24 の自然結合](.local-work/p0/p1-joins89/README.md)は[各版 176 文](.local-work/p0/p1-joins89/verify.log)。
  両 API とも機能診断のない 72 文、通常と配列化した照合 56 文、共有名 64・65 と幅 128・129 の
  境界 48 文が通過した。子の物理経路を確認し、回帰に組み込む。D21 と GR6(f) は別途判断する。
- [子の CASE](.local-work/p0/p1-case88/README.md)は[各版 1,024 文](.local-work/p0/p1-case88/verify.log)。
  THEN・ELSE の位置で確定する 384 文は [PG18.7 の試作](.local-work/p0/p1-case88/trial.patch)で
  [診断を修正](.local-work/p0/p1-case88/changes.log)できた。単純 CASE のセレクター、比較値と
  検索 CASE の条件だけによる 120 文の差、構文エラー 64 文は保留した。
  試作はこの候補に含めず、どちらの事前観測も合格に算入していない。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-sort87/8e3736e/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-sort87/8e3736e/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-sort87/8e3736e/icu87.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-sort87/8e3736e/verify-aux.log)各版 168 本、
[追加の数値試験](.local-work/p0/p1-sort87/8e3736e/scales.log)と[丸めの対照](.local-work/p0/p1-sort87/8e3736e/value74.log)計 4 本ずつ、[診断位置](.local-work/p0/p1-sort87/8e3736e/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。
[前回の候補 abdd9d9 との差](.local-work/p0/p1-sort87/8e3736e/bookworm/delta.json)は
§14.10 SR4、§16.3 SR20・SR25、§16.17 SR5、§19.4 GR1、§22.6 GR4、§22.13 SR2 の根拠と
試験参照のみ。前提一覧と各規則の合否は同一。部分一覧に欠けていた SR25 と GR4 の根拠・試験・結果は
今回の台帳から再出力して全 126 行を確認した。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,199 / 1,325 | 126 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,195 / 1,325 | 126 | 4 | 6 / 12 |

[部分 126 件](.local-work/p0/p1-sort87/8e3736e/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,189・部分 124。[807 方向](.local-work/p0/p1-sort87/8e3736e/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-sort87/8e3736e/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-sort87/8e3736e/audits.log)、
[抽出した C コード](.local-work/p0/p1-sort87/8e3736e/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-sort87/8e3736e/storage.log)も通過した。
[終了処理](.local-work/p0/p1-sort87/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 400.6 MiB を削除した。
[削除記録](.local-work/p0/p1-sort87/8e3736e/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回も判定と根拠の差分を確認する。終了処理の前に
[内部キー](.local-work/p0/p1-sort87/storage71.sh)、[配布物](.local-work/p0/p1-sort87/supplement69.sh)、
[補助監査](.local-work/p0/p1-sort87/audit69.sh)を実行する。

- ソースアーカイブ `7df012835b8c6549aae24a044cfed3b91057e905102986b9e974e276d894d656`
- 実行入力 `dc0117f2ef85caafcb80a802ac97c1afcb369f6647a1248038f7dc38138f3ecd`
- 台帳入力 `332c04038696d9d2698fc280020adefbf32bf438b8ac81c3e2d20f9dca3aeaed`
- [証拠一覧](.local-work/p0/p1-sort87/evidence.sha256) `9b46ec75cfe672d87c1ff88abb9e5615f2bad8bd3cc1d65b6b64ca48174f013a`

<a id="p1-where86"></a>
## P1　グラフ条件の EXISTS に渡す変数（2026-12-27 JST）

`codex/p1-plan-470e17a` の `e4ce046` から継続。ローカル main は `470e17a`。
検証候補は `abdd9d9721e180a1fff4b883c82e22cbdb31b941`（tree `29297a07f21d23ba9a0ef1528e413b0a378502bd`）。**P1 は未達**。新規合格は 0 件で、2 件を部分判定に戻した。
[完了計画](docs/p1_plan_ja.md)に反映した。タグ作成・公開は行っていない。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-where86/abdd9d9/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### C20　§16.3 SR25 と §22.6 GR4 の再審査

[規格](.local-work/p0/iso.txt)と[正誤票](.local-work/p0/cor.txt)を照合した。
[診断処理](src/query/parse.c)では、先行 MATCH の非重複名とグラフ条件で明示参照する名前を集める。
子の RETURN で親変数を使った場合と、子で再宣言した場合を区別する。条件全体を解析した後に
判定するため、EXISTS の後の AND で参照する変数も含む。親から渡せない名前が子にあるか、
必ず渡る名前が子にないときは、§16.3 SR20・§22.13 SR2(d) により子の明示 MATCH に GA04 を報告する。
§19.4 SR2 の省略形に展開後の MATCH の位置は加えない。実行時の結合処理に変更なし。

[回帰](test/sql/query_iso_flags.sql)と[型検査](test/types.c)で、
単位表、作業レコード、両見出し、比較可能性、両形式の診断、値、空入力を確認した。
PG18.7 では[旧版](.local-work/p0/p1-where86/base86/query_iso_flags.log)の親が a と b で子が x の例で
子の診断がなく失敗し、[修正後](.local-work/p0/p1-where86/final86/query_iso_flags.log)に通過した。
[両版の配布物](.local-work/p0/p1-where86/abdd9d9/projection.log)では各版で 352 文すべての
入力型と診断位置を検査し、単独 88 文中 52 文と AND を含む 264 文中 200 文で子の診断が増えた。
[明示形と省略形の対照](.local-work/p0/p1-where86/abdd9d9/children.log)では各版 930 文中 80 文で
子の GA04 が増えた。両群とも行数、真偽値、例外、警告に差はなかった。

[同名宣言の観測](.local-work/p0/p1-where86/same86.sql)は各版 60 文。親子とも省略形で
両形式の機能診断が空でも、交わらない N と S に対して子を (m:S) と書けば親の 2 行が落ち、
(q:S) と書けば 2 行が残る。宣言だけでも親変数を取り込む現状を §20.12 SR10 の参照として
扱えるかは未確定。[台帳](test/conformance/pattern-decisions.csv)では参照集合の選択に関わる
§16.3 SR25・§22.6 GR4 の合格根拠を撤回した。GR5～7 は集合決定後の処理を分けて扱う。
局所条件、CASE の検索条件、子自身の WHERE、深い入れ子と §16.3 GR6(f) は引き続き調査する。

### 次の調査　子でのみ整列に使う親変数

[次の観測](.local-work/p0/p1-child-order87/README.md)と[両版の記録](.local-work/p0/p1-child-order87/verify.log)を保存した。
各版 180 文のうち、子の途中と終端の ORDER BY に各 20 文、親変数が入っても子の GA04 がない。
先頭の整列は単位表から順序属性が変わるため、[検査関数の修正案](.local-work/p0/p1-child-order87/sites.patch)
を PG18.7 の観察用ビルドで確認した。先頭の 40 文中 20 文も同様の差がある。
§16.17 SR5・§14.10 SR4 と §16.3 SR25 を照合し、初期、途中、終端の各キーにおける
宣言の見え方と公開別名の解決を切り分ける。観察用の結果は合格に算入しない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-where86/abdd9d9/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19、実行と台帳の入力指紋を照合した。
[各版の静的 ICU](.local-work/p0/p1-where86/abdd9d9/icu86.log)とライセンス、
deb と実行環境での起動、[配布モジュールと追加試験](.local-work/p0/p1-where86/abdd9d9/verify-aux.log)各版 164 本、
[診断位置](.local-work/p0/p1-where86/abdd9d9/cursors.log)を確認した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。
[前回の候補 4175b02 との差](.local-work/p0/p1-where86/abdd9d9/bookworm/delta.json)は
§16.3 SR20・SR25・GR6、§19.4 GR1、§22.6 GR4、§22.13 SR2 の根拠と試験参照、
上記 2 件の判定と結果に限る。前提一覧では意味論の 2 件だけが変わった。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,199 / 1,325 | 126 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,195 / 1,325 | 126 | 4 | 6 / 12 |

[部分 126 件](.local-work/p0/p1-where86/abdd9d9/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,189・部分 124。[807 方向](.local-work/p0/p1-where86/abdd9d9/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-where86/abdd9d9/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-where86/abdd9d9/audits.log)、
[抽出した C コード](.local-work/p0/p1-where86/abdd9d9/walks.log)、
[Lean 本体・テストと内部キー 100 個](.local-work/p0/p1-where86/abdd9d9/storage.log)も通過した。
[終了処理](.local-work/p0/p1-where86/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 400.6 MiB を削除した。
[削除記録](.local-work/p0/p1-where86/abdd9d9/cleanup.json)、台帳、ログと検証スクリプトは保存した。
次回は判定の差分検査を新しい基準に合わせる。終了処理の前に
[内部キー](.local-work/p0/p1-where86/storage71.sh)、[配布物](.local-work/p0/p1-where86/supplement69.sh)、
[補助監査](.local-work/p0/p1-where86/audit69.sh)を実行する。

- ソースアーカイブ `f782c02b66263fd90ccd5b34e11ea4de54a81c9f84bdba581ea05228e507c5de`
- 実行入力 `383628e15f1fa93e5bcdee860206522d05b5dc931f8fb7d7c93f7922779978fe`
- 台帳入力 `5bd819bfa4d0b46d657e751e53b007251f8628a1240fb47d58957050fd8b55aa`
- [証拠一覧](.local-work/p0/p1-where86/evidence.sha256) `40a0e1993f1536e835e117ef8e62ff0813abafe8033dec154ca6da38c07b1de1`

<a id="p1-exists85c"></a>
## P1　EXISTS の明示 MATCH と親の入力（2026-12-27 JST）

`codex/p1-plan-470e17a` の `6efdd9c` から継続。ローカル main は `470e17a`。
検証候補は `4175b02491ab1771a8022fb19bb88c5201930440`（tree `bde1596e05a2387bc58707ef948379b7f83613b2`）。**P1 は未達**。新規合格は 0 件。
[完了計画](docs/p1_plan_ja.md)を更新した。タグ作成・公開は行っていない。

### C13・C25　開放プロパティの INT・INT64 への CAST

`1cb74d3` からの[修正](HANDOFF.md#p1-int78)を含めて検証した。§4.16.5.1 D8～9 と §20.21 SR2 の
対象では INT を INT32 として扱い、INT32・INT64 の宣言尺度はいずれも 0。直接式、NEXT、符号、ABS、MIN・MAX を
[型の回帰](test/types.c)と[変換の回帰](test/sql/query_type_resolution.sql)で確認した。
[配布モジュールの再検証](.local-work/p0/p1-exists85c/4175b02/integer-casts.log)では各版で
値 256 件・範囲外 136 件と、直接式・NEXT の 120 組を照合した。遅延した型と集約の全経路は未確定。

### C20　子の MATCH と単位表

[規格](.local-work/p0/iso.txt)と[正誤票](.local-work/p0/cor.txt)を照合した。
§19.4 GR1 の子に渡る単位表と、親から渡る作業レコードは別々に判定する。
§14.11 SR10・GR3(b) の非グループ RETURN では行による補正後のレコード、
§16.17 SR5 の途中の ORDER BY ではその時点の入力だけを用いる。
[実装](src/query/parse.c)は直接の子の固定 MATCH について、§16.3 SR18～20・
§22.13 SR2(d) の比較で見出しの名前集合が異なるとき、その MATCH で GA04 を報告する。
§19.4 SR3 で RETURN を補うときは GQ22 も出る。§19.4 SR2 の省略形で展開後に
初めて現れる MATCH は §5.3.1 D6・§24.3 によりこの診断の対象外とした。
グループ化、子の複数句、幅上限を超える子、深い入れ子、最初の名前付き MATCH の最低適合上の扱い、
§16.3 GR6(f) の実行時の比較と 22G04 は未確定。

[型検査](test/types.c)と[回帰](test/sql/query_iso_flags.sql)では、親と子の実入力、
比較対象の両見出し、比較可能性、両形式の診断、実行結果を照合した。
PG18.7 で[旧版](.local-work/p0/p1-exists85c/base85/query_iso_flags.log)は子の診断がなく失敗し、
[修正後](.local-work/p0/p1-exists85c/probe85/run_query_iso_flags.log)は通過した。
最初の候補 `0dff735` は[対象回帰](.local-work/p0/p1-exists85/0dff735/failure.txt)で
共有数値式の古い期待が残り失敗した。[試験](test/sql/query_type_propagation.sql)を修正し、
反復した 520 個の枝と末尾の枝について個別の位置を検査した。
次の候補 `fbf9574` は対象 SQL 通過後に [libpq 試験](.local-work/p0/p1-exists85b/fbf9574/failure.txt)で失敗した。
[クライアント試験](test/client.c)は名前付きの子に対して両形式が各 1 件の GA04 を同じ位置で返すこと、
その検査で COUNT の警告が出ないこと、実行時の警告・例外・状態を分けて確認する。
以下は再ビルド後の `4175b02` の結果。

[各版 930 文](.local-work/p0/p1-exists85c/4175b02/children.log)で明示形と省略形 2 種の 310 組を照合した。
前回との差は RETURN、未評価の CASE、途中の ORDER BY で各 48 文、計 144 文の子の GA04。
行数・真偽値・例外・警告はすべて一致した。
補助検査の期待値は、[LIMIT の後に 2 個目の MATCH がある場合](.local-work/p0/p1-exists85c/4175b02/directions.log)を単一の子から除外し、
[親の WHERE と途中の ORDER BY・RETURN の対照](.local-work/p0/p1-exists85c/4175b02/predicates.log)で子の診断位置も検査した。

### 次の調査　WHERE の入力の投影

[両版の観測](.local-work/p0/p1-projection86/4175b02/README.md)と[記録](.local-work/p0/p1-projection86/4175b02/verify.log)を保存した。
親が m と b を宣言する 352 文で両形式が親の GA04 のみを報告した。
単独の EXISTS 88 文で子の入力と候補を実測し、36 文で同じ名前集合、52 文で異なる名前集合を確認した。
§16.3 SR25、§20.12、§22.6 GR4・6・7 と §19.4 GR1 を照合し、親にない名前を子が宣言する例、
親を明記した AND、匿名の子を対照にする。子での同名の再宣言だけでも入力に同名変数を含める
現状の挙動、CASE や子の中だけにある参照は個別に判断する。

### 同一候補の検証

[照合記録](.local-work/p0/p1-exists85c/4175b02/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、実行入力と台帳入力を照合した。
[各版の配布用静的 ICU](.local-work/p0/p1-exists85c/4175b02/icu85.log)はライブラリ 3 点とライセンスを照合した。
両版の deb と実行環境で起動を確認し、[配布モジュールと追加試験のログ](.local-work/p0/p1-exists85c/4175b02/verify-aux.log)を
各版 162 本照合した。[診断位置](.local-work/p0/p1-exists85c/4175b02/cursors.log)も両版で検査した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。
[前回の候補 `08d4699` との差](.local-work/p0/p1-exists85c/4175b02/bookworm/delta.json)は
§16.3 SR20・GR6、§19.4 SR2・GR1、§22.13 SR2 の根拠と試験参照に限る。
別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-exists85c/4175b02/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-exists85c/4175b02/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-exists85c/4175b02/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-exists85c/4175b02/audits.log)と
[抽出した C コードの実行](.local-work/p0/p1-exists85c/4175b02/walks.log)も通過した。
[終了処理](.local-work/p0/p1-exists85c/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 400.4 MiB を削除した。
[削除記録](.local-work/p0/p1-exists85c/4175b02/cleanup.json)、台帳、ログと検証スクリプトは保存した。
[Lean 本体・テストと内部キー100個の照合](.local-work/p0/p1-exists85c/4175b02/storage.log)も通過した。
[失敗候補の削除記録](.local-work/p0/p1-exists85/0dff735/cleanup.json)と [libpq 修正前の削除記録](.local-work/p0/p1-exists85b/fbf9574/cleanup.json)も保存した。終了処理を再実行すると保存資料のみを照合する。
次の候補では入力と基準を更新し、[内部キーの検査](.local-work/p0/p1-exists85c/storage71.sh)、[配布物の検査](.local-work/p0/p1-exists85c/supplement69.sh)と
[補助監査](.local-work/p0/p1-exists85c/audit69.sh)を終了処理の前に実行する。

- ソースアーカイブ `a07e65916da96b2b274f31ebd55b753175c23f56c8bdcc867b74f3387f8f78e9`
- 実行入力 `58079d8f5bf48300ca66a53c69a446d6da55e436683878dbf22ea94dde1d0692`
- 台帳入力 `eac1a10254655eb375fcfc520a316a3407c7d6bc0e7f082abb21740b49c77f54`
- [証拠一覧](.local-work/p0/p1-exists85c/evidence.sha256) `e3215a94625bd1ced32b14c512e0ae85705a36318ed4bd82c3009b997cff8a55`

<a id="p1-where84"></a>
## P1　WHERE と EXISTS があるときの外側の MATCH（2026-12-27 JST）

`codex/p1-plan-470e17a` の `ec08274` から継続。ローカル main は `470e17a`。
検証候補は `08d46994e576d5c81bcb30a4d143590fadf70607`（tree `db8b67a1af06ba2061206ee76a223fbb8441ecf3`）。**P1 は未達**。新規合格は 0 件。
[完了計画](docs/p1_plan_ja.md)を更新した。タグ作成・公開は行っていない。

### C20　親の見出しの比較

[規格](.local-work/p0/iso.txt)と[正誤票](.local-work/p0/cor.txt)を照合した。
§16.7 SR12 と §16.4 GR9(a)(ii)・(b) では、局所条件とグラフ条件はいずれも候補を絞る。
§14.4 SR4(f)(i) の OPTIONAL の展開後、§16.3 SR18～20 と §22.13 SR2(d)・CR1 の
比較に使う宣言型は変わらない。[実装](src/query/parse.c)は、全体 WHERE があっても
匿名の先行句に続く単一の OPTIONAL MATCH の見出しを検査する。§19.4 の子を解析した後、
親の記録先も復元する。子の変数を親の見出しには含めない。実行処理には変更なし。

[新しい回帰](test/sql/query_iso_flags.sql)の optional_predicate_headings では、
33 文で診断、宣言型、空入力と NULL 補完、同名・別名、未評価の枝と子の NEXT を検査した。
PG18.7 で[旧版](.local-work/p0/p1-where84/base84/query_iso_flags.log)は外側の GA04 がなく失敗、
[修正後](.local-work/p0/p1-where84/after84/query_iso_flags.log)は通過した。
[既存の最低適合試験](test/sql/query_minimum.sql)では、親が名前付きの例で
期待する診断位置を明記し、匿名で診断のない対照を残した。

[両版の配布モジュールの照合](.local-work/p0/p1-where84/08d4699/predicates.log)は各版 1,417 文。
PG18.7 の事前比較では要素条件・グラフ条件 432 文中 132 文、先行変数と条件位置 400 文中 82 文、
子を含む式の対照 360 文中 216 文で診断が変わった。初期グラフの 225 文は診断に変化なし。
全群で観測した結果・警告・例外が一致した。最初の名前付き MATCH の最低適合上の扱い、
§16.3 GR6(f) の実行時の比較と子自身の診断は未確定。

### 次の調査　EXISTS の子の作業レコード

[次の対照](.local-work/p0/p1-child85/README.md)と[観測記録](.local-work/p0/p1-child85/verify.log)
に各版 930 文を保存した。明示形と波括弧・丸括弧の 310 組は観測が一致した。
`RETURN EXISTS { MATCH (q:N) RETURN TRUE AS present } AS z` では子の診断がない。
§19.4 SR2～3・GR1、§14.11 GR3(b)、§16.17 SR5 と §16.3 SR18～20 を照合し、
子の表が単位のときの作業レコードを、親なし、匿名、同名、別名で検査する。
WHERE 内では §16.3 SR25 と §20.12 により、外側の変数を明記した例と
同名の再宣言だけの例を分ける。結果の一致だけで合格にしない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-where84/08d4699/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、実行入力と台帳入力を照合した。
[各版の配布用静的 ICU](.local-work/p0/p1-where84/08d4699/icu84.log)はライブラリ 3 点とライセンスを照合した。
両版の deb と実行環境で起動を確認し、[配布モジュールと追加試験のログ](.local-work/p0/p1-where84/08d4699/verify-aux.log)を
各版 161 本照合した。[診断位置](.local-work/p0/p1-where84/08d4699/cursors.log)も両版で検査した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。
[前回の候補 `1a8e3cb` との差](.local-work/p0/p1-where84/08d4699/bookworm/delta.json)は
§16.3 SR20・GR6 と §22.13 SR2 の根拠と試験参照に限る。
別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-where84/08d4699/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-where84/08d4699/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-where84/08d4699/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-where84/08d4699/audits.log)と
[抽出した C コードの実行](.local-work/p0/p1-where84/08d4699/walks.log)も通過した。
[終了処理](.local-work/p0/p1-where84/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 400.2 MiB を削除した。
[削除記録](.local-work/p0/p1-where84/08d4699/cleanup.json)、台帳、ログと検証スクリプトは保存した。
[Lean 本体・テストと内部キー100個の照合](.local-work/p0/p1-where84/08d4699/storage.log)も通過した。
事前比較のビルドと一時ログも約 90.5 MiB 削除した。終了処理を再実行すると保存資料のみを照合する。
次の候補では入力と基準を更新し、[内部キーの検査](.local-work/p0/p1-where84/storage71.sh)、[配布物の検査](.local-work/p0/p1-where84/supplement69.sh)と
[補助監査](.local-work/p0/p1-where84/audit69.sh)を終了処理の前に実行する。

- ソースアーカイブ `ac0b769684ecfcb3b3b099905d0b05ac49434c3e906b70b17a875c9d3348c00d`
- 実行入力 `86933c4e902288df260b0a687059dee511d77c15562c4be11d6b4e31809f32eb`
- 台帳入力 `3d2a1b8ed9329b4064be14c7a93d1c19aed9833bdfbb1cc6142c77239545bf94`
- [証拠一覧](.local-work/p0/p1-where84/evidence.sha256) `559a93d43971c2abc9c733fe695dd177fbca1bb5f059fe0d110bee84f85e1213`

<a id="p1-optional83"></a>
## P1　整列・件数制限と OPTIONAL MATCH の GA04（2026-12-27 JST）

`codex/p1-plan-470e17a` の `30d316f` から継続。ローカル main は `470e17a`。
検証候補は `1a8e3cb47721ba5da3a970445fc218333aaf90bc`（tree `574764980a2beb7259b8c126050e443262840b18`）。**P1 は未達**。新規合格は 0 件。
[完了計画](docs/p1_plan_ja.md)を更新した。タグ作成・公開は行っていない。

### C20　ページ指定と見出しの診断

[規格](.local-work/p0/iso.txt)と[正誤票](.local-work/p0/cor.txt)を確認した。
§14.4 SR4(f)(i) の内側の MATCH で比較するのは、§16.3 SR18～20 と §22.13 SR2(d)・CR1
による入側と候補の型である。先頭と句間の整列・件数制限では §14.3、§14.9、
§16.16 SR3、§16.18・§16.19 SR2 に従い列の型を引き継ぐ。RETURN 前の指定は
直前の MATCH に遡らない。§14.10 SR4 の終端指定は RETURN の出力を受け取る。
Cor.1 の同節の集約制限は、公開別名の再参照だけの例には作用しない。

[構文解析](src/query/parse.c)で、先頭の ORDER BY・OFFSET・LIMIT からもルートの
見出しを追跡し、匿名 MATCH 列に続く単一の OPTIONAL MATCH の診断をページ指定の
有無によらず行うようにした。さらに GQ12・GQ13 を理由に初期グラフの型判定を
省いていた処理を修正した。これらの節ではグラフは切り替わらない。
[型の検査](test/types.c)では入側が空見出しであることを復元し、候補の非 NULL
フィールドと、OPTIONAL の NULL 許容の出力を区別した。新しい[静的診断の回帰](test/sql/query_iso_flags.sql)
は [PG18.7 の旧版](.local-work/p0/p1-optional83/base83/query_iso_flags.log)で失敗し、
[修正後](.local-work/p0/p1-optional83/final83/query_iso_flags.log)に通過した。
[開放グラフの旧版](.local-work/p0/p1-optional83/base83/neggraph83.log)も別に失敗を確認した。
[COUNT](test/sql/query_type_resolution.sql)と[完了通知](test/sql/query_semantics.sql)に匿名対照を加え、
[入れ子の EXISTS](test/sql/query_binding_tables.sql)で OFFSET があっても各選択式の GV65 を確認した。

[両版の配布物の照合](.local-work/p0/p1-optional83/1a8e3cb/optional.log)は各版 3,950 文。
PG18.7 で修正前と比較した 360 文のうち 160 文で終端の見出しの GA04 が復元された。
4 か所の指定を比べた別の 420 文では、名前付きの 336 文で GA04 を報告し、
匿名の 84 文は報告なし。両群で結果・警告数は変わっていない。グラフ未指定・開放・閉鎖の
3 通りで診断を調べた 450 文では 340 文で差が出た。機能 ID と位置を個別に照合した。
単位入力からの最初の名前付き MATCH の最低適合上の扱いと、§16.3 GR6(f) の実行時の
全フィールド比較は未確定。GA04 の報告から例外の発生を推定しない。

### 次の調査　WHERE と EXISTS がある場合

[追加調査](.local-work/p0/p1-predicate84/README.md)と[照合記録](.local-work/p0/p1-predicate84/verify.log)
に両版各 1,192 文を保存した。`MATCH (:S) OPTIONAL MATCH (m:N) WHERE TRUE RETURN TRUE AS z`
では、条件を要素の内側に書いた場合と同じ 4 行になるが、21 文字目の GA04 が消えた。
さらに到達しない CASE 枝の EXISTS でも外側の MATCH の診断が消える。
§16.4 GR9(a)(ii)・(b)、§16.7 SR12 と §16.3 SR20 を照合し、全体の条件と
局所条件を分ける。次いで §19.4 の入れ子を調べ、親と子の名前を混同せず診断する。
別に[グラフの指定](.local-work/p0/p1-predicate84/scope84.sql)を各版 225 文で検査した。
初期グラフのメタデータが必要なとき、存在しない第 2 引数は、LIMIT 0 を含む
ページ指定の有無によらず `3F000` になる。見出しまたは CAST だけの診断と明示した USE では、
この対照で第 2 引数の参照はなかった。これらの測定を追加合格には使っていない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-optional83/1a8e3cb/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、実行入力と台帳入力を照合した。
[各版の配布用静的 ICU](.local-work/p0/p1-optional83/1a8e3cb/icu83.log)はライブラリ 3 点とライセンスを照合した。
両版の deb と実行環境で起動を確認し、[配布モジュールと追加試験のログ](.local-work/p0/p1-optional83/1a8e3cb/verify-aux.log)を
各版 157 本照合した。[診断位置](.local-work/p0/p1-optional83/1a8e3cb/cursors.log)も両版で検査した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。
[前回の候補 `ab678f4` との差](.local-work/p0/p1-optional83/1a8e3cb/bookworm/delta.json)は
§14.10 SR4、§16.3 SR20・GR6、§16.17 SR1、§19.3 SR2、§22.13 SR2 の判定根拠と
試験参照に限る。§19.3 SR2 の参照は従前と同じ。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-optional83/1a8e3cb/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-optional83/1a8e3cb/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-optional83/1a8e3cb/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-optional83/1a8e3cb/audits.log)と
[抽出した C コードの実行](.local-work/p0/p1-optional83/1a8e3cb/walks.log)も通過した。
[終了処理](.local-work/p0/p1-optional83/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 400.1 MiB を削除した。
[削除記録](.local-work/p0/p1-optional83/1a8e3cb/cleanup.json)、台帳、ログと検証スクリプトは保存した。
[Lean 本体・テストと内部キー100個の照合](.local-work/p0/p1-optional83/1a8e3cb/storage.log)も通過した。
候補確定前の比較ビルドも整理した。終了処理を再実行すると保存資料のみを照合する。
次の候補では入力と基準を更新し、[内部キーの検査](.local-work/p0/p1-optional83/storage71.sh)、[配布物の検査](.local-work/p0/p1-optional83/supplement69.sh)と
[補助監査](.local-work/p0/p1-optional83/audit69.sh)を終了処理の前に実行する。

- ソースアーカイブ `a74e51c0e1c08667ca92520fdd9a06caf122c8e6fde22b484ae724fc79779453`
- 実行入力 `7338a39b83b961d6d1aaf1b9bded02dcfb9a3127e54c529719ead52f12096335`
- 台帳入力 `78d351e169b7d66cc65831c35c4c069cd3615fc3fdfec8523071a439540949ca`
- [証拠一覧](.local-work/p0/p1-optional83/evidence.sha256) `964169e850060bbbc0f8dde463c0e8f034e83b92ca8b3cfdf5007f5b10989090`

<a id="p1-where82"></a>
## P1　固定長 MATCH の要素条件と診断順（2026-12-27 JST）

`codex/p1-plan-470e17a` の `201aa15` から継続。ローカル main は `470e17a`。
検証候補は `ab678f4a2ea724841e4b0f6f7f03f91b531a9b3e`（tree `4059cf1938d38bfd8c8fbec6c4582488903493e2`）。**P1 は未達**。新規合格は 0 件。
[完了計画](docs/p1_plan_ja.md)を更新した。タグ作成・公開は行っていない。

### C6　§16.7 SR12 と §16.4 GR9

[規格](.local-work/p0/iso.txt)と[正誤票](.local-work/p0/cor.txt)を照合した。
§16.3 SR21 のプロパティ指定を含め、要素の条件は §16.7 SR12 で局所条件に展開する。
§16.4 GR6～8 による直積、同じ変数の同一性とマッチモードの適用後に、GR9(a)(ii) では
局所参照を伴う条件、GR9(b) では候補全体の条件を §22.6 に従って評価する。
§22.2 GR12 の一時フィールドは条件の先行評価を意味しない。

[プランナ](src/query/plan.c)の `resolve_match_predicates` で、固定長の候補を形成した後に
評価する条件を左のノード、直後の辺の順に登録するよう修正した。修正前は逆順で、
先に送られる警告が例外で消えたり、先行する偽の条件で回避できる除算例外が生じたりした。
[SQL](test/sql/query_minimum.sql)の `element_conditions` と[クライアント](test/client.c)の
`request_element_conditions` は修正前に失敗し、修正後に成功した。例外後の次の要求も確認した。
[詳細](docs/iso_24_2_ja.md)のとおり、§5.3.2.4 D9 と US008・UA004 を区別し、
省略可能な条件をどこまで評価するかは実装の選択として扱う。§4.8.2 D9・D10 は部分判定を維持した。

PG18.7 の[修正前](.local-work/p0/p1-where82/base82/pair82.log)と
[修正後](.local-work/p0/p1-where82/after82/pair82.log)で、二つの条件の配置を変えた
1,764 文を比較した。ノードから辺の順に記述する WHERE とプロパティ指定で各 90 件、
計 180 件の差があり、結果または例外の変化は 80 件、警告数の変化は 140 件で重複を含む。
[照合](.local-work/p0/p1-where82/ab678f4/conditions.log)では候補の配布モジュール両版で
この 1,764 文、局所条件と全体条件の 1,127 文、ノードと辺の反復 144 文を確認した。
2 個の要素に対して同じ変数の 2 回目と全体に警告を出す条件を置くと、同一 MATCH 内では
同一性を満たす 2 組で警告 4 件、別の MATCH では自然結合前の 4 組で 8 件になる。
2 形式の gql.flag は修正前後で変わらなかった。

### 次の調査　OPTIONAL MATCH と終端の ORDER BY

[両版の追加調査](.local-work/p0/p1-order83/README.md)で、キーの値比較、同じ式の反復、
公開別名の再参照、NULL の極値、条件式の展開と見出しの診断を各版 3,080 文で調べた。
[実測](.local-work/p0/p1-order83/verify.log)では、`MATCH (:S) OPTIONAL MATCH (m:Absent) RETURN TRUE AS z`
に `ORDER BY z` を加えると、どちらの gql.flag でも 21 文字目の GA04 が消える。
[静的判定](src/query/parse.c)の `flag_match_headings` は optional_chain のときだけ
終端の result_page の存在を理由に判定を省く。これは `36107ab` の調査で対象外とした範囲である。
[既存の回帰](test/sql/query_iso_flags.sql)の `optional_match_heading_flags` は句間の LIMIT を
対象外としている。Cor.1 の §14.10 SR4 の訂正は集約を用いる整列キーについてであり、
この例は集約を使わない。§14.4 SR4(f)(i)、§16.3 SR20・GR6(f)、
§22.13 と §14.10 SR4 を照合し、単位入力の比較の解釈を保留したまま、
終端の整列が先行する見出しに作用するかを調べる。中間のページと件数制限は別に扱う。

### 同一候補の検証

[照合記録](.local-work/p0/p1-where82/ab678f4/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、実行入力と台帳入力を照合した。
[各版の配布用静的 ICU](.local-work/p0/p1-where82/ab678f4/icu82.log)はライブラリ 3 点とライセンスを照合した。
両版の deb と実行環境で起動を確認し、[配布モジュールと追加試験のログ](.local-work/p0/p1-where82/ab678f4/verify-aux.log)を
各版 151 本照合した。[診断位置](.local-work/p0/p1-where82/ab678f4/cursors.log)も両版で検査した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。
[前回の候補 `dbc541e` との差](.local-work/p0/p1-where82/ab678f4/bookworm/delta.json)は
§4.8.2 D9・D10 と §5.3.2.4 D9 の判定根拠と試験参照だけである。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-where82/ab678f4/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-where82/ab678f4/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-where82/ab678f4/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-where82/ab678f4/audits.log)と
[抽出した C コードの実行](.local-work/p0/p1-where82/ab678f4/walks.log)も通過した。
[終了処理](.local-work/p0/p1-where82/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 400.1 MiB を削除した。
[削除記録](.local-work/p0/p1-where82/ab678f4/cleanup.json)、台帳、ログと検証スクリプトは保存した。
[Lean 本体・テストと内部キー100個の照合](.local-work/p0/p1-where82/ab678f4/storage.log)も通過した。
候補確定前の比較ビルドも整理した。終了処理を再実行すると保存資料のみを照合する。
次の候補では入力と基準を更新し、[内部キーの検査](.local-work/p0/p1-where82/storage71.sh)、[配布物の検査](.local-work/p0/p1-where82/supplement69.sh)と
[補助監査](.local-work/p0/p1-where82/audit69.sh)を終了処理の前に実行する。

- ソースアーカイブ `ed0a54836826eb3e6bb413df7fda52693d1d186a599b45514453994384b1afdf`
- 実行入力 `ca3d730c1fa978977a0840e1c06b122e8455a36647a74d83f7f3cfb69475a65f`
- 台帳入力 `979d08097556f0d9ec3a5183f8709463a17dd5a4d90177b08b94cfa2861cd176`
- [証拠一覧](.local-work/p0/p1-where82/evidence.sha256) `5b0376b62604251630c8b04e1e8f563cf1dfc49595e97ac07936350561f4b6da`

<a id="p1-context81"></a>
## P1　初期ページの例外復帰と親表の継承（2026-12-27 JST）

`codex/p1-plan-470e17a` の `3961419` から継続。ローカル main は `470e17a`。
検証候補は `dbc541e1ede0ef63213a1b81a31c27e550c46263`（tree `25d0aa6ded6a6bf55d0ae6a696bdc4bc3f4e6fc4`）。**P1 は未達**。新規合格は 0 件。
[完了計画](docs/p1_plan_ja.md)を更新した。タグ作成・公開は行っていない。

### C6　§4.8.2 D9・D10 と初期ページ

[規格](.local-work/p0/iso.txt)と[正誤票](.local-work/p0/cor.txt)を照合した。
結果を参照する際は、その出現と現在の文脈ごとに一度評価し、親のレコード・表・実行結果を引き継ぐ。
行で補正した新しい子を明示する箇所では、別途指定がない限り単位表を使う。Note 51 により、
観測上等価なら親と子を別々に実装する必要はない。

[実行部](src/query/execute.c)で、先頭の ORDER BY のバッチ内で例外が起きると、要求全体を
破棄するまで子のフレームを指したままになっていた。バッチの開始前に親を保存し、失敗時に子を
読み直さずに親を復元してから例外を再送する。完了済みのバッチの警告は保持し、
失敗した子の状態を親には反映しない。すでに送った警告は取り消さない。

PG18.7 の[修正前](.local-work/p0/p1-context81/before81/error81.log)と
[修正後](.local-work/p0/p1-context81/after81/error81.log)の[観測用ビルド](.local-work/p0/p1-context81/observe81.py)
で各 130 文を比較した。成功したバッチ 212 件に差はない。例外 78 件で要求終了前の復帰を確認し、
先行する警告ありの 27 件と、なしの 51 件を分けた。外部から観測できる誤結果は確認していない。
[同期クライアント](test/client.c)の `request_page_frames` は 32・33・64・65 段で
36 要求と例外後の 16 要求を検査する。4 行の整列で警告 4 件後に失敗する例と、
先頭行の EXISTS 内で警告 1 件後に失敗する例を区別した。

### 親表と単位表

[必須の一般規則 179 項の分類](.local-work/p0/p1-sites81/sites.csv)と
[今回の候補の台帳](.local-work/p0/p1-context81/dbc541e/recheck81.log)でキーと原文・訂正位置を照合した。
[調査記録](.local-work/p0/p1-sites81/README.md)の非単位表の入口は §14.4 GR1 の GPBT、
§14.9 GR2(a) の OBC、§16.16 GR1 の SSL。§16.17 GR1(e)(f) の P/Q のキーを
評価する子は、補正されたレコードと単位表を持つ。[暗黙の比較](.local-work/p0/p1-compare82/README.md)では
§19.3 GR1～2 に既評価の値を渡す。比較述語を新たな BNF の出現として扱うかは留保した。

[型検査](test/types.c)の `check_ordered_aggregate_input` は親の表とキー・RETURN 行・
COUNT 引数の各単位表を区別し、名前付き列が 0・1・2 本の場合を比べる。
[回帰](test/sql/query_minimum.sql)の `inherited_page_rows` は匿名の重複行を使い、
後続 MATCH と OPTIONAL MATCH、空入力、直接式と EXISTS で値と行数を確認する。
[両版の配布物](.local-work/p0/p1-context81/dbc541e/inheritance.log)では前回の 1,194 文を
再実行し、さらに各版で[初期ページ 130 文と実行計画 12 組](.local-work/p0/p1-context81/dbc541e/observer-packages.log)を照合した。
Seq Scan と GqlGraphScan を実際の計画で識別し、行数、走査回数、警告数を検査した。

### 次の調査　§16.4 GR9 と §16.7 SR12

[各版の追加試験](.local-work/p0/p1-keys82/verify.log)では整列 2,472 文と要素の条件 1,008 文を確認した。
キーが 832 個と 833 個でも、同じ式の二つの出現と公開別名の反復で警告数を区別した。
入力 0・127・128・129・257 行を検査し、129 行の直接式で整列 64 段から 65 段に増やすと
一時表の走査は 0 回から 5 回になった。全走査が 129 行を保持した。
明示の括弧付きパターン 108 文、GA04 の 240 文、通常の値式内の縦集約で拒否した 360 文は対照である。
名前付き MATCH は指摘なしでも最初の GA04 の解釈が未確定である。

§22.2 GR12 の一時フィールドを、要素を読み出した時点の評価回数とは解釈しない。
§16.7 SR12 の置換後に §16.4 GR9(a)(ii) と §22.6 GR7 を適用する。
次は要素の WHERE とグラフパターン全体の WHERE が同時にある場合を、
空の直積、繰り返した同名変数、先行条件が偽または不明のときの警告と例外で照合する。
US008 と §5.3.2.4 の規則の適用順を分け、全経路が確定するまで D9・D10 は部分判定とする。

### 同一候補の検証

[照合記録](.local-work/p0/p1-context81/dbc541e/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、実行入力と台帳入力を照合した。
[各版の配布用静的 ICU](.local-work/p0/p1-context81/dbc541e/icu81.log)はライブラリ 3 点とライセンスを照合した。
両版の deb と実行環境で起動を確認し、[配布モジュールと追加試験のログ](.local-work/p0/p1-context81/dbc541e/verify-aux.log)を
各版 147 本照合した。[診断位置](.local-work/p0/p1-context81/dbc541e/cursors.log)も両版で検査した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。
[前回の候補 `daa33a0` との差](.local-work/p0/p1-context81/dbc541e/bookworm/delta.json)は
§4.8.2 D9・D10 の判定根拠と試験参照だけである。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-context81/dbc541e/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-context81/dbc541e/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-context81/dbc541e/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-context81/dbc541e/audits.log)と
[抽出した C コードの実行](.local-work/p0/p1-context81/dbc541e/walks.log)も通過した。
[終了処理](.local-work/p0/p1-context81/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 400.0 MiB を削除した。
[削除記録](.local-work/p0/p1-context81/dbc541e/cleanup.json)、台帳、ログと検証スクリプトは保存した。
[Lean 本体・テストと内部キー100個の照合](.local-work/p0/p1-context81/dbc541e/storage.log)も通過した。
候補確定前の比較ビルドも整理した。終了処理を再実行すると保存資料のみを照合する。
次の候補では入力と基準を更新し、[内部キーの検査](.local-work/p0/p1-context81/storage71.sh)、[配布物の検査](.local-work/p0/p1-context81/supplement69.sh)と
[補助監査](.local-work/p0/p1-context81/audit69.sh)を終了処理の前に実行する。

- ソースアーカイブ `54a1c43cd5eef531ecb0bc8b250228e54933d122393a8fae4ebafa7c79e0f248`
- 実行入力 `c87197089732ae473d84c93d098eae7affd10948be8f26776bfab961d8a81806`
- 台帳入力 `487b66d5e8802bf5726b68e9d1e32633ff31b565b5272b3983b8966abc32ef75`
- [証拠一覧](.local-work/p0/p1-context81/evidence.sha256) `75fb5de8fc403e5763a26d303063cebc25e6175a9278fb416e9cb7b51bcae174`

<a id="p1-diag80"></a>
## P1　COUNT の CASE 引数と集約の警告（2026-12-27 JST）

`codex/p1-plan-470e17a` の `2c77ca2` から継続。ローカル main は `470e17a`。
検証候補は `daa33a08261f655db173fcf545bafb92612baca8`（tree `7768475a9d7eb0ed15a92755d09c2a1cb8987b89`）。**P1 は未達**。新規合格は 0 件。
[完了計画](docs/p1_plan_ja.md)を更新した。タグ作成・公開は行っていない。

### §20.9 GR5(b)(ii)、§20.21 GR1、§5.3.2.4 と §4.9.3

[規格](.local-work/p0/iso.txt)と[正誤票](.local-work/p0/cor.txt)を照合した。
引数を評価して NULL を除くときは 01G11 が発生する。COUNT(*) は GR2 で先に決まり、引数の除外はない。
US008 により評価の順や省略の有無を式の記述順からは決められない。
UA002 の診断公開と、主完了状態での例外・データなし・警告・成功の優先順位を分ける。

[算術の評価](src/query/property.c)で右項が NULL の加算は左側の計算を省略し得る。
`COUNT(NULL)+SUM(NULLIF(1,1))` は単位表で警告 1 件、逆順は 2 件。
`MIN(NULLIF(1,1))*COUNT(1/0)` は 01G11 の後に 22012、逆順は 22012 のみ。
[同期クライアント](test/client.c)は短い式と 520 項追加した式で警告順、完了通知、SQLSTATE、詳細と接続状態を検査する。
[配布モジュールの照合](.local-work/p0/p1-diag80/daa33a0/count-cases.log)では各版で算術 1,152 文、
整列・子評価 576 文も確認した。終端で許されない整列 96 文と、集合関数の引数に手続きを含む
別の 72 文（§20.9 SR3）は 42000 の対照。

### §20.7 SR5 と §20.9 SR6　長い CASE の宣言型

[修正前の SQL](.local-work/p0/p1-diag80/base80/test80.log)と[クライアント](.local-work/p0/p1-diag80/base80/client.log)で、
COUNT の中で数値と真理値の枝を交互に置くと、WHEN 170 個では受理、171 個では型不一致の 42000 を再現した。
[プランナ](src/query/plan.c)で、固定された COUNT 引数の長い式をコンパイルする前に、
内側の CASE から順に候補を解決する。SELECT、手続き、他の集約の変換には適用しない。
[回帰](test/sql/query_type_resolution.sql)の `count_case_program` は引数の宣言に応じた両形式の
gql.flag の機能と位置、NULL、単純 CASE、入れ子、空入力を検査する。
正確数と近似数の対照にフラグはない。数値と真理値または文字列の組は任意の GV65・GV67 を伴う。
`request_count_cases` は既定・ALL・DISTINCT を含む 72 文で行数、警告と主完了状態を検査する。

[短い式との比較](.local-work/p0/p1-diag80/verify80.py)は各版で重複を除く 3,276 件。
修正前に長い式が型不一致になった 864 件の差はなくなった。到達した 22012 と異種の値を
実際に比較した 22G04 は維持した。任意機能の改善を必須の合格に含めず、
すべての結果式や集約の文脈を確認するまで §20.7 SR5、§20.9 SR6・GR5 は部分判定とする。

### C6　§4.8.2 D9・D10 の予備調査

[両版の配布物で各 1,194 文](.local-work/p0/p1-inherit81/verify.log)を照合した。
[匿名の MATCH](.local-work/p0/p1-inherit81/multi81.sql) 360 文は両形式の gql.flag で指摘なし。
§14.4、§16.3 の前後で入力の 0・1・2・4 行と後続の 0・1・3 行を組み合わせた。
空の OPTIONAL MATCH で外側の行数を維持し、通常の空 MATCH では 0 行になる。
入力の整列 2 回、後続の整列 1 回と RETURN の COUNT(NULL) で合計 4,914 件の警告を観測した。
[初期ページと例外](.local-work/p0/p1-inherit81/frame81.sql) 330 文では、親 4 行の整列は警告 4 件の後に 22012、
各行の EXISTS 内で整列すると最初の警告 1 件の後に 22012。後続の独立要求はすべて成功した。
入力ページの OFFSET と LIMIT は任意機能である。
[グループ化](.local-work/p0/p1-inherit81/group81.sql) 216 文では、COUNT(*)+1 は単位表で 2、
2 行ずつのグループで 3、4 行すべてのグループで 5。CASE の通常の値式内で COUNT(*) を使った
36 文は §20.1 SR7 により 42000 の対照。[整列キー](.local-work/p0/p1-inherit81/sort81.sql) 288 文は
名前付き MATCH の GA04 と LIMIT の GQ13 を区別し、後続 MATCH に整列順の維持を要求しない。

[一般規則の索引](.local-work/p0/p1-inherit81/inventory81.csv)は 2024 年版の 457 項から
今回の台帳で必須の 179 項をすべて対応付けた。関連語を含む 97 項は調査候補であり、
式の定義や BNF 要素以外の参照も含む。Cor.1 で置き換えられる箇所は行番号を付けた。
任意機能の規則でも、§14.4 SR4 の OPTIONAL MATCH が内部で参照する §15.1 GR3 のような
暗黙の呼出しを見落とさない。明示的な CALL の合格には算入しない。

次は D9 の出現ごとの評価と D10 の親の全特性の継承を、明示的な新しい子の生成から区別する。
§14.9 GR2(a) と §16.16 GR1 で入力表全体を保持し、§16.17 GR1(e)(f) で P/Q ごとの
補正レコードと単位表を使う。[型検査](test/types.c)の checked_match_order と checked_return_row を
使い、§14.11 GR3(b) と §20.9 GR5(b) も追う。初期ページの 32 段境界では
[実行時](src/query/execute.c)の例外で要求全体の破棄に頼る経路がある。
後続の成功だけでは破棄前の親の状態までは判定できない。一般の評価サイトの網羅も未確認である。

### 同一候補の検証

[照合記録](.local-work/p0/p1-diag80/daa33a0/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、実行入力と台帳入力を照合した。
[各版の配布用静的 ICU](.local-work/p0/p1-diag80/daa33a0/icu80.log)はライブラリ 3 点とライセンスを照合した。
両版の deb と実行環境で起動を確認し、[配布モジュールと追加試験のログ](.local-work/p0/p1-diag80/daa33a0/verify-aux.log)を
各版 140 本照合した。[診断位置](.local-work/p0/p1-diag80/daa33a0/cursors.log)も両版で検査した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。
[前回の候補 `599d9fc` との差](.local-work/p0/p1-diag80/daa33a0/bookworm/delta.json)は
§20.7 SR5、§20.9 SR6・GR5 の判定根拠と試験参照だけである。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-diag80/daa33a0/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-diag80/daa33a0/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-diag80/daa33a0/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-diag80/daa33a0/audits.log)と
[抽出した C コードの実行](.local-work/p0/p1-diag80/daa33a0/walks.log)も通過した。
[終了処理](.local-work/p0/p1-diag80/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 399.9 MiB を削除した。
[削除記録](.local-work/p0/p1-diag80/daa33a0/cleanup.json)、台帳、ログと検証スクリプトは保存した。
[Lean 本体・テストと内部キー100個の照合](.local-work/p0/p1-diag80/daa33a0/storage.log)も通過した。
候補確定前の比較ビルドも整理した。終了処理を再実行すると保存資料のみを照合する。
次の候補では入力と基準を更新し、[内部キーの検査](.local-work/p0/p1-diag80/storage71.sh)、[配布物の検査](.local-work/p0/p1-diag80/supplement69.sh)と
[補助監査](.local-work/p0/p1-diag80/audit69.sh)を終了処理の前に実行する。

- ソースアーカイブ `bfb9825b6793cd009a0c7ad5e1d674a368e2e63c9039213afd6d7d52e01fe8f0`
- 実行入力 `05fe9658a6ab98972699cab00368f6829b4a94e46a945b3c62762520119bfc2a`
- 台帳入力 `ec08b1b96833e7bedfe91058ddc5515f8f398c349eb8f8a37fe7d0d094c2f231`
- [証拠一覧](.local-work/p0/p1-diag80/evidence.sha256) `aa0326e95e19fbc725d72e9e3339a439376fbe7a9a4f2dfdad7b5a2592ab70d3`

<a id="p1-reduce79"></a>
## P1　SUM・AVG とフィールドの宣言型（2026-12-27 JST）

`codex/p1-plan-470e17a` の `d303cf5` から継続。ローカル main は `470e17a`。
検証候補は `599d9fc7db031bfe1d219df7a693bd360591ff38`（tree `5be9f7ca1d4fd4c9dc43f7167ab106d886c0aeb7`）。**P1 は未達**。新規合格は 0 件。
[完了計画](docs/p1_plan_ja.md)を更新した。タグ作成・公開は行っていない。

### C13・C24・C25　§4.16.5.1 D8～9、§20.9 SR8(d)、§20.21 SR2

[原文](.local-work/p0/iso.txt)と[正誤票](.local-work/p0/cor.txt)を照合。
正確数の SUM は引数と同じ尺度、AVG は引数以上の精度・尺度を使う。
[ID095～097 の実装選択](docs/phase_2_features_ja.md)により、INT32 の SUM は INT64、
INT64 の SUM は DECIMAL(131072,0)。通常の正確数 AVG は入力尺度に 19 を加えて 16383 で止める。
それを超える既知の派生尺度は宣言上維持する。FLOAT32 の SUM と AVG は FLOAT64。
§20.9 GR7 には非空 AVG の具体的な計算式がなく、これらをすべて規格が指定する丸め方とは解釈しない。

[プランナ](src/query/plan.c)で以下を修正した。

- LET のフィールドを単項符号や ABS の前に解決する。
  `LET r = {z:1.20} RETURN AVG(-r.z) AS v` は宣言尺度 16383 と実体尺度 21 が混在していた。
  修正後はいずれも 21。SUM の未確定尺度は 2 になった。FLOAT32 も正確数に誤分類されなくなった。
- INTEGER の SUM はレコード経由でも、閉鎖グラフの属性でも INT64 にする。
  直接の属性参照、NEXT、終端整列を含む [30 件](.local-work/p0/p1-reduce79/check79/closed79.log)を照合した。
- UNION ALL 後の SUM は符号・ABS の下でも共通の宣言尺度を使う。1.20 と 1.345 を持つ
  レコードの単位集約では、前者の負号付き結果も -1.200 になる。DISTINCT の等値対照もある。

[回帰](test/sql/query_type_resolution.sql)の `reduction_fields` は受取 SQL 型に変換する前に
[宣言と NULL 許容性](test/types.c)を確認してから、値と実体の尺度を照合する。
単位表の CHAR_LENGTH・除算・CASE と、任意機能の LET・NEXT・空グループなどを分けた。
[旧プランナ](.local-work/p0/p1-reduce79/desc79/reduction79.log)で失敗し、[修正後](.local-work/p0/p1-reduce79/check79/reduction79.log)は通過。
PG18.7 の観測用ビルドの [修正前](.local-work/p0/p1-reduce79/desc79/ref79.log)と
[修正後](.local-work/p0/p1-reduce79/check79/ref79.log)の 1,152 件では宣言 98 件が変わり、
未確定の正確数尺度は 36 件から 0 件になった。別の 2,376 件の結果は不変。
[候補の配布物](.local-work/p0/p1-reduce79/599d9fc/reductions.log)で各版 608 組と 2,864 組を再検査した。
後者には型付きパラメーター 2,240 文を含み、値 1,184、NULL 1,024、22003 が 32。
非有界 DECIMAL への明示変換は別の任意機能で、未確定尺度が残る。
必須の数値式全体、遅延した宣言と集約の全経路は未確定。4 規則を部分判定のままとした。

### 次の調査　§20.9 GR5 と §5.3.2.4

両版の[予備試験](.local-work/p0/p1-null80/audit.log)で各 6,200 文の結果を照合した。
全項を評価した場合より警告 01G11 が少ない 648 文は、すべて明示的なグループ化がない右項 NULL の加算だった。
`RETURN COUNT(NULL)+SUM(NULLIF(1,1)) AS v` は 1 件、逆順は 2 件、GROUP BY () ではいずれも 2 件。
乗算と COUNT 同士も対照にした。
[ゼロ除算の対照](.local-work/p0/p1-null80/err.log)は両版で各 3,200 文。左項の COUNT(NULL) を COUNT(1/0) に変えると、
単位表では右項 NULL の加算でゼロ除算を省略し、逆順と乗算は 22012 を返した。
明示的な空グループ、空入力と括弧内集約の構文違反も分けた。§20.21 GR1 の NULL 伝播と §5.3.2.4 US008、§4.9.3 UA002 の
実装依存の評価順と診断公開を分ける。次は [算術の評価](src/query/property.c)と集約の評価が切り替わる範囲を調べ、
[libpq の回帰](test/client.c)で 01G11、22012 と主完了状態を照合する。
この予備試験は合格に算入していない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-reduce79/599d9fc/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、実行入力と台帳入力を照合した。
[各版の配布用静的 ICU](.local-work/p0/p1-reduce79/599d9fc/icu79.log)はライブラリ 3 点とライセンスを照合した。
両版の deb と実行環境で起動を確認し、[配布モジュールと追加試験のログ](.local-work/p0/p1-reduce79/599d9fc/verify-aux.log)を
各版 133 本照合した。[診断位置](.local-work/p0/p1-reduce79/599d9fc/cursors.log)も両版で検査した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。
[前回の候補 `7514c59` との差](.local-work/p0/p1-reduce79/599d9fc/bookworm/delta.json)は
§4.16.5.1 D8・D9、§20.21 SR2 と §20.9 SR8 の判定根拠と試験参照だけである。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-reduce79/599d9fc/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-reduce79/599d9fc/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-reduce79/599d9fc/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-reduce79/599d9fc/audits.log)と
[抽出した C コードの実行](.local-work/p0/p1-reduce79/599d9fc/walks.log)も通過した。
[終了処理](.local-work/p0/p1-reduce79/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 399.9 MiB を削除した。
[削除記録](.local-work/p0/p1-reduce79/599d9fc/cleanup.json)、台帳、ログと検証スクリプトは保存した。
[Lean 本体・テストと内部キー100個の照合](.local-work/p0/p1-reduce79/599d9fc/storage.log)も通過した。
候補確定前の比較ビルドも整理した。終了処理を再実行すると保存資料のみを照合する。
次の候補では入力と基準を更新し、[内部キーの検査](.local-work/p0/p1-reduce79/storage71.sh)、[配布物の検査](.local-work/p0/p1-reduce79/supplement69.sh)と
[補助監査](.local-work/p0/p1-reduce79/audit69.sh)を終了処理の前に実行する。

- ソースアーカイブ `2b2f9d2425ae7fad4716adbc272653c6892a232bf903cc7d7ecaef8f6fdbc6fa`
- 実行入力 `58a772d568a1482aad13411a6bdd53ea7560850883419915db4df24e79cadb6c`
- 台帳入力 `48d8ee9fb4c6006b46741c50019b932d95826d1f2e241d2590d7da5406b07ac7`
- [証拠一覧](.local-work/p0/p1-reduce79/evidence.sha256) `129dc32ee538b30a34506376674aa8d3230516a925d9639bce1b73f2bd4f55c5`

<a id="p1-int78"></a>
## P1　整数に変換したプロパティの宣言尺度と集約（2026-12-27 JST）

`codex/p1-plan-470e17a` の `1cb74d3` から継続。ローカル main は `470e17a`。
検証候補は `7514c5985630df4eb08d480ece673ddeeb81cd2f`（tree `ecc6895fe5834f2fcffe9009cdf1c1e511734393`）。**P1 は未達**。新規合格は 0 件。
[完了計画](docs/p1_plan_ja.md)を更新した。タグ作成・公開は行っていない。

### C13・C25　§4.16.5.1 D8～9 と §20.21 SR2

[規格原文](.local-work/p0/iso.txt)と[正誤票](.local-work/p0/cor.txt)を照合した。
§18.9 SR35 と[実装の選択](docs/phase_2_features_ja.md)に従い、INT の正規名は INT32。
§20.8 SR6 の CAST 結果はここでは NULL 許容の正確数で、INT と INT64 はともに基数 2、尺度 0、
精度は符号を除く 31 と 63。§20.21 SR2 の単項符号、§20.22 SR4 の ABS、
§20.9 SR8(c) の MIN・MAX、§9.2 SR12 の NEXT でもこの宣言を保つ。

[パーサー](src/query/parse.c)が CAST を属性参照にまとめたとき、[射影の型決定](src/query/plan.c)
で整数の対象型を拾えず、尺度が未確定の正確数になっていた。属性や入力列を調べる前に対象型を反映した。
[列定義の回帰](test/types.c)は直接式、空入力、NEXT の入力列と結果列を検査し、INT16 も対照にした。
旧プランナと新しい試験を組み合わせると[失敗](.local-work/p0/p1-int78/neg78/sites73.log)し、
[修正後](.local-work/p0/p1-int78/staged78/sites73.log)は通過した。
PG18.7 の観測用ビルドで [修正前](.local-work/p0/p1-int78/obs78/cast78.log)と
[修正後](.local-work/p0/p1-int78/staged78/cast78.log) の 1,008 件を比較した。
未確定の 54 件が INT32 の 36 件、INT64 の 18 件に確定し、直接式と NEXT の単一数値型の差は 18 件から 0 件になった。
[開放・閉鎖の別試験](.local-work/p0/p1-int78/staged78/paths78.log)では 840 件中 128 件の宣言を修正し、
対象の 280 件を確認した。これらの事前観測は配布物の合格件数に加えていない。

### §20.9 SR8　集約前の変換

[変換前の SQL](.local-work/p0/p1-int78/trace78/print78.log)では、未変換の属性を受け取る
MIN・MAX が文字列の整数変換を経ずに 42804 を返していた。
[修正後の SQL](.local-work/p0/p1-int78/staged78/print78.log)は、要求のフィルター通過後に
直接式と同じ変換を行う。[回帰](test/sql/query_type_resolution.sql)で文字列、変換不能な文字列 22018、
真偽値 22G03、範囲外 22003 を照合した。[配布モジュールでの追加検査](.local-work/p0/p1-int78/7514c59/integer-casts.log)では
各版で値 256 件と範囲外 136 件を確認した。2^53+1、整数の上下限、負号と ABS、欠落属性、空入力を含む。
さらに文字列などの直接式と NEXT の 120 組で[旧版の差](.local-work/p0/p1-peer78/peer78/text78.diff) 12 件が解消した。

GA05 などの任意機能を含む対照から、必須の数値式全体の適合は確定できない。
遅延した型の解決、SQL の表現範囲を超える尺度、集約の全経路は未確定。
§4.16.5.1 D8・D9、§20.21 SR2、§20.9 SR8 の部分判定を維持した。
次の §20.9 SR8(d)・ID095・ID096 の[予備測定](.local-work/p0/p1-sum79/check.log)は両版の配布物で実施した。
SUM・AVG の単位表、静的な正確数、空入力など 288 組で値と実体の尺度を調べた。
開放属性の 320 組は GROUP BY () の有無を分けて値・診断を比較した。
直接式と NEXT に差はなかったが、1.5 を整数に変換する場合の 22023 は規格上の妥当性を確定していない。
規則台帳には加算せず、次は集約結果の宣言精度・尺度も比較する。

### 同一候補の検証

[照合記録](.local-work/p0/p1-int78/7514c59/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、実行入力と台帳入力を照合した。
[各版の配布用静的 ICU](.local-work/p0/p1-int78/7514c59/icu78.log)はライブラリ 3 点とライセンスを照合した。
両版の deb と実行環境で起動を確認し、[配布モジュールと追加試験のログ](.local-work/p0/p1-int78/7514c59/verify-aux.log)を
各版 123 本照合した。[診断位置](.local-work/p0/p1-int78/7514c59/cursors.log)も両版で検査した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。
[前回の候補 `d4d9fb7` との差](.local-work/p0/p1-int78/7514c59/bookworm/delta.json)は
§4.16.5.1 D8・D9、§20.21 SR2 と §20.9 SR8 の判定根拠と試験参照だけである。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-int78/7514c59/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-int78/7514c59/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-int78/7514c59/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-int78/7514c59/audits.log)と
[抽出した C コードの実行](.local-work/p0/p1-int78/7514c59/walks.log)も通過した。
[終了処理](.local-work/p0/p1-int78/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 399.8 MiB を削除した。
[削除記録](.local-work/p0/p1-int78/7514c59/cleanup.json)、台帳、ログと検証スクリプトは保存した。
[Lean 本体・テストと内部キー100個の照合](.local-work/p0/p1-int78/7514c59/storage.log)も通過した。
候補確定前の比較ビルドも整理した。終了処理を再実行すると保存資料のみを照合する。
次の候補では入力と基準を更新し、[内部キーの検査](.local-work/p0/p1-int78/storage71.sh)、[配布物の検査](.local-work/p0/p1-int78/supplement69.sh)と
[補助監査](.local-work/p0/p1-int78/audit69.sh)を終了処理の前に実行する。

- ソースアーカイブ `0726101c41dc8273bdb34dd6e411e79e32dee477e03259374ffaf418d214743f`
- 実行入力 `54c8375f1efee670c2c445b06f84e2456a70b999e89b5af586adab6cf43642c5`
- 台帳入力 `00f4e8a5a599acfd7f94f3f67859b13ce19ff523147d8ec87a869e9578094991`
- [証拠一覧](.local-work/p0/p1-int78/evidence.sha256) `c66465f2ec5b7acbd6da036431177eb4da5d5d345bd5a34cc6c2fa9c8c4362bf`

<a id="p1-sign77"></a>
## P1　CASE の丸めと NEXT 後の符号、型述語の NULL（2026-12-27 JST）

`codex/p1-plan-470e17a` の `b396ef0` から継続。ローカル main は `470e17a`。
検証候補は `d4d9fb72ae84268338589135f0fed5b9cd4aea59`（tree `4f42c28972601235dc06869339adaa49418ea663`）。**P1 は未達**。新規合格は 0 件。
[完了計画](docs/p1_plan_ja.md)を更新した。タグ作成・公開は行っていない。

### C23・C30　§20.7 GR2、§22.19 SR4(d) と §20.8 GR4(a)

[規格原文](.local-work/p0/iso.txt)と[正誤票](.local-work/p0/cor.txt)を照合。
§20.7 SR5 で全結果枝から求めた宣言型へ、最初に真になった枝または ELSE の評価後に変換する。
A を 2^53、B を A+1 としたとき、[回帰](test/sql/query_type_resolution.sql)で次を確認した。

| 式 | 結果 | 理由 |
| --- | ---: | --- |
| `(CASE WHEN TRUE THEN B ELSE 1e0 END) - A` | 0 | 静的な結合型が FLOAT64。減算前に最近接偶数へ丸める |
| `CASE WHEN TRUE THEN B-A ELSE 1e0 END` | 1 | 枝の減算後に FLOAT64 へ変換 |
| `B - 9007199254740992e0` | 1 | §20.21 の混合演算は差を丸める |
| `(CASE WHEN TRUE THEN B WHEN FALSE THEN 1e0 ELSE n.s END) - A` | 1 | 結合後の IV011 が正確数を含む |
| 同じ CASE で B を `CAST(B AS FLOAT)` に変更 | 0 | 選択した値は既に丸め済み |

- §22.18 SR6 の静的結合後に動的な枝を合わせる。最終的な共用型に、全正確数枝の尺度と
  整数部を収容できる DECIMAL 成分がある範囲では、§20.8 SR9・GR4(a) に従って正確数を保持する。
  [計画段階](test/types.c)でも、通常・空入力、直接・NEXT の最終宣言と NULL 許容性を照合した。
  静的な CASE の ±(A+1) と ±(A+3) が、それぞれ ±A と ±(A+4) に丸まることをビット列で確認。
- [修正前の比較](.local-work/p0/p1-peer76/peer76/focus76.log)では DECIMAL(30,0) への
  明示 CAST を直接または NEXT 後に行い、126 組中 56 組で差を再現した。
  `5816da1` で開放属性を含む CASE と直接 FLOAT への CAST の 0A000 を修正したが、
  [閉じた入れ子の JSONB 投影](.local-work/p0/p1-round76/final76/project76.log)に差が残った。
  `d4d9fb7` は他の型の変換を残して不要な FLOAT 変換を除いた。
  [配布モジュールの比較](.local-work/p0/p1-sign77/d4d9fb7/rounding.log)で両版とも 126 組の
  直接・NEXT と独立に計算した期待値が一致した。初回候補の合否は算入しない。
- GA05・GV65 は任意機能の対照。§20.8 GR4 全体の合格を主張しない。
  [直接 CAST の追加観測](.local-work/p0/p1-round76/trial76/castop76.log)で動的 CASE 全体への INT64 変換には 0A000 が残る。
  正確数枝の包含を確認できない共用型、異なる尺度の暗黙の候補集合と UV003 の型は未確定。
  §20.7 GR2・§22.19 SR4 は部分判定を維持した。

### C25・C27　§20.21 SR2、§19.6 と §21.2 SR67

- [修正前の宣言](.local-work/p0/p1-round76/trial76/next77.log)では NEXT 後に
  `COALESCE(n.v/2,(n.v/4)*(1/2))` の列に符号を付けると尺度 1000 と 2000 が 16383 に変わった。
  [入力列と各符号の検査](test/types.c)と[符号付きの回帰](test/sql/query_minimum.sql)で
  元の両尺度と FLOAT64 を保持することを確認した。
- `(+COALESCE(NULL,NULL)) IS TYPED FLOAT` の検査型は算術の入力型を指定しない。
  型が決まらないときは ID085 の BOOL を使うため、単位表・通常・空入力で 42000 とした。
  [両版の追加比較](.local-work/p0/p1-sign77/d4d9fb7/mixed-null.log)で各 3,672 組の差は 6 組から 5 組に減った。
  残る 5 組は数値の反対項がある。直接式に対して、NEXT の先行文は §14.11 と §9.2 に従い
  既に決定した列型を渡す。外側の文脈が伝わる一般条件は未確定であり、両規則は部分判定を維持する。

### C13　次の調査のための予備観測

[PG18.7 での観測](.local-work/p0/p1-deferred78/dimensions.log)は `d4d9fb7` に観測専用の関数を追加したもの。
4 構成の合格数には算入していない。単位表と匿名 MATCH の通常・空入力で、
[明示 CAST を含まない試験](.local-work/p0/p1-deferred78/unit78.sql)の 1,872 件中、
数値型が得られた 1,620 件では未確定尺度なし。42000 が 180 件、54000 が 72 件で、型の比較対象外。
[明示 CAST の対照](.local-work/p0/p1-deferred78/cast78.sql)では 1,008 件中 54 件で尺度が -1 のまま。
`CAST(n.v AS INT)`、`CAST((n.v) AS INT)`、`CAST(n.v AS INT64)` が該当し、直接の符号や ABS と
NEXT 後では 18 組で宣言が異なった。INT8・INT16・FLOAT・DECIMAL はこの差を示さなかった。
まず §4.16.5.1 D9 の必須範囲を確定し、GA05 の対照と分けて宣言が遅延する経路を調べる。
[観測入力と結果の一覧](.local-work/p0/p1-deferred78/manifest.sha256)を保存し、観測用のバイナリは削除した。

### 同一候補の検証

[照合記録](.local-work/p0/p1-sign77/d4d9fb7/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、実行入力と台帳入力を照合した。
[各版の配布用静的 ICU](.local-work/p0/p1-sign77/d4d9fb7/icu77.log)はライブラリ 3 点とライセンスを照合した。
両版の deb と実行環境で起動を確認し、[配布モジュールと追加試験のログ](.local-work/p0/p1-sign77/d4d9fb7/verify-aux.log)を
各版 120 本照合した。[診断位置](.local-work/p0/p1-sign77/d4d9fb7/cursors.log)も両版で検査した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。
[前回の候補 `3381c80` との差](.local-work/p0/p1-sign77/d4d9fb7/bookworm/delta.json)は
§20.7 GR2・§22.19 SR4 の判定根拠と試験参照、§20.21 SR2・§21.2 SR67 の判定根拠だけである。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-sign77/d4d9fb7/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-sign77/d4d9fb7/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-sign77/d4d9fb7/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-sign77/d4d9fb7/audits.log)と
[抽出した C コードの実行](.local-work/p0/p1-sign77/d4d9fb7/walks.log)も通過した。
[終了処理](.local-work/p0/p1-sign77/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 399.7 MiB を削除した。
[削除記録](.local-work/p0/p1-sign77/d4d9fb7/cleanup.json)、台帳、ログと検証スクリプトは保存した。
[Lean 本体・テストと内部キー100個の照合](.local-work/p0/p1-sign77/d4d9fb7/storage.log)も通過した。
候補確定前の比較ビルドも整理した。終了処理を再実行すると保存資料のみを照合する。
次の候補では入力と基準を更新し、[内部キーの検査](.local-work/p0/p1-sign77/storage71.sh)、[配布物の検査](.local-work/p0/p1-sign77/supplement69.sh)と
[補助監査](.local-work/p0/p1-sign77/audit69.sh)を終了処理の前に実行する。

- ソースアーカイブ `ff73d993dcdb90040a84676c2e2f9814f022fdd046123f4e924278ace766a58f`
- 実行入力 `570aaa9c5723bcbc5edad61119c60e98582ccf306c06494b7deeeb6ecc4e127a`
- 台帳入力 `581e9b16f313defaec4e43015d3b8db69c899fe82f109fcf5020c7eecd267818`
- [証拠一覧](.local-work/p0/p1-sign77/evidence.sha256) `57ee4370299c26508b27e4ec8317207bbce826984c9e2a1d67ac4287bfcaa74d`

<a id="p1-scale75"></a>
## P1　各組の算術結果と CASE の結合型（2026-12-27 JST）

`codex/p1-plan-470e17a` の `ff34d26` から継続。ローカル main は `470e17a`。
検証候補は `3381c809722741c818e61045c8219261e4b9dc0e`（tree `4697aaa17f1082f0d98d0651f9b2c95d8a07471f`）。**P1 は未達**。新規合格は 0 件。
[完了計画](docs/p1_plan_ja.md)を更新した。

### C25・C30　§20.21 SR1、§22.18 SR6～9 と §22.19 SR4(d)

- [規格原文](.local-work/p0/iso.txt)と[正誤票](.local-work/p0/cor.txt)を照合した。
  §4.14.4.3 の組ごとに算術の宣言型を求め、§20.7 SR5・GR2 で検索 CASE の全結果式を結合し、
  選ばれた結果をその型に変換する。正確数の尺度を左 1000・1002、右 1000・1003 とし、
  左側を先に固定して右側を順番に変えると、明示した 4 組の宣言は次の通り。

| 演算 | 各組の尺度 | 全枝が静的な正確数の CASE | 既に動的な枝の CASE の正確数部分 |
| --- | --- | ---: | --- |
| 加算・減算 | 1000、1003、1002、1003 | 1003 | 1000、1002、1003 |
| 乗算 | 2000、2003、2002、2005 | 2005 | 2000、2002、2003、2005 |

- 静的な数値は同じ部分に入る。正確数だけなら最大尺度に統合され、静的な近似数が一つでも
  加われば、その枝が未選択でも全体は FLOAT64 になる。元から動的な結果式は §22.18 SR7～9 で
  静的な結合結果に加わる。表の右端では重複を除いた各尺度に加えて FLOAT64 が残った。
  GV65 を使う §22.18 SR6～9 は最低適合の対象外で、判定は変更していない。
- [旧版の宣言型の回帰](.local-work/p0/p1-scale75/neg75/sites73.log)では、
  `(CASE WHEN n.b THEN 1.2 ELSE 1.234 END)*(n.i/2)` の正確数部分が 16383 と宣言された。
  静的な CASE の尺度は 3、商は ID067 で 1000 なので、積は 1003、加減算は 1000 となる。
  [プランナ](src/query/plan.c)は CASE・COALESCE・型付き CAST と NEXT の列から結合済みの
  静的な宣言を受け取る。フラグの判定でも同じ宣言を使い、
  [余分な GV67](.local-work/p0/p1-scale75/obs75/combo75.log)を解消した。
  動的な候補で尺度の上限が不明を兼ねる場合は、従来どおり乗算にその値を足さない。
- [宣言型の回帰](test/types.c)の `check_combined_arithmetic_sites` は通常入力と空入力で各組、
  静的な結果だけの CASE、動的な結果を持つ CASE の列を検査する。さらに静的な入力 5 例について
  3 演算、2 入力の計 30 組で直接式と NEXT を照合する。
  [値とフラグの回帰](test/sql/query_type_resolution.sql)の `combined_scales` は値と尺度 9 例、
  GV65・GV67 の位置と組合せ 12 例を検査する。
  [予備調査](.local-work/p0/p1-scale75/grid75-summary.log)では直接式と両側・左側・右側だけを
  NEXT に渡した計 4 経路の宣言差が 288 組中 36 組から 0 組になった。
  予備調査の SQL 出力先の型が合わない行は値の根拠には含めていない。
- [配布モジュールでの照合](.local-work/p0/p1-scale75/3381c80/scales.log)では各版で
  各組と明示 CASE 144 件、静的・動的な枝の混在など 160 件、入力経路と尺度の対照 1,152 件を検査した。
  正確数は値と尺度、近似数はビット列で照合した。別にフラグの対照 54 件と上記 SQL 回帰も実行した。
- [両側が動的な例](.local-work/p0/p1-scale75/trial75b/variants75.log)の予備調査では尺度が異なると
  直接式・NEXT とも宣言は 16383 と FLOAT64 のままだった。明示した 4 組だけでは、§4.14.4.3 の
  文脈から生成する全候補や UV003 のエラー式の宣言型を決定できない。
  §20.21 SR1・§22.19 SR4 は部分判定を維持した。次は §20.7 GR2 と §20.8 GR4(a) を照合し、
  [2^53+1 付近の観測](.local-work/p0/p1-scale75/3381c80/value74.log)で静的な枝の変換と演算結果の丸めを分ける。

### 同一候補の検証

[照合記録](.local-work/p0/p1-scale75/3381c80/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、実行入力と台帳入力を照合した。
[各版の配布用静的 ICU](.local-work/p0/p1-scale75/3381c80/icu75.log)はライブラリ 3 点とライセンスを照合した。
両版の deb と実行環境で起動を確認し、[配布モジュールと追加試験のログ](.local-work/p0/p1-scale75/3381c80/verify-aux.log)を
各版 115 本照合した。[診断位置](.local-work/p0/p1-scale75/3381c80/cursors.log)も両版で検査した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。
[前回の候補 `86d6f9a` との差](.local-work/p0/p1-scale75/3381c80/bookworm/delta.json)は
§20.21 SR1 と §22.19 SR4 の判定根拠と試験参照だけである。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-scale75/3381c80/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-scale75/3381c80/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-scale75/3381c80/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-scale75/3381c80/audits.log)と
[抽出した C コードの実行](.local-work/p0/p1-scale75/3381c80/walks.log)も通過した。
[終了処理](.local-work/p0/p1-scale75/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 399.6 MiB を削除した。
[削除記録](.local-work/p0/p1-scale75/3381c80/cleanup.json)、台帳、ログと検証スクリプトは保存した。
[Lean 本体・テストと内部キー100個の照合](.local-work/p0/p1-scale75/3381c80/storage.log)も通過した。
候補確定前の比較ビルドも整理した。終了処理を再実行すると保存資料のみを照合する。
次の候補では入力と基準を更新し、[内部キーの検査](.local-work/p0/p1-scale75/storage71.sh)、[配布物の検査](.local-work/p0/p1-scale75/supplement69.sh)と
[補助監査](.local-work/p0/p1-scale75/audit69.sh)を終了処理の前に実行する。
[配布モジュールの単独試験](.local-work/p0/p1-scale75/fresh-probe.sh)で両版の
`value74`、`pack-variants75`、`pack-mixed75`、`pack-grid75` も実行し、
[丸めの照合](.local-work/p0/p1-scale75/value74.py)の出力を候補の `value74.log` に保存する。
[尺度の照合](.local-work/p0/p1-scale75/verify75.py)は終了処理から呼び出す。

- ソースアーカイブ `45abe4ab4d4abfb16ce4783aac8972c9055497f64a9ae4e3f4b507eed2bc9574`
- 実行入力 `88fad7a7299ce5f239a1610e225f997533debafdca1d839ebfc175a8dc3f3178`
- 台帳入力 `b970773fb2aac00baa3e1b268be8a24123f01841d81d91dc127ebe263533a90d`
- [証拠一覧](.local-work/p0/p1-scale75/evidence.sha256) `dc4fd66a95f1c2c8fa27db9b708fc8c6916b6341d5f6fc0b70e7928dfd3cc496`

<a id="p1-product74"></a>
## P1　両側が動的な算術の型候補と評価（2026-12-27 JST）

`codex/p1-plan-470e17a` の `b31cec8` から継続。ローカル main は `470e17a`。
検証候補は `86d6f9a45f6bc32cd01163c934eb1420ee0d6982`（tree `b1be6cc83e5242b3c483bd3cbfa78bfdf171266f`）。
**P1 は未達**。新規合格は 0 件。[完了計画](docs/p1_plan_ja.md)を更新した。

### C10・C25　§4.14.4.3 L1.3～4・L1.6 と §20.21

- [規格原文](.local-work/p0/iso.txt)と[正誤票](.local-work/p0/cor.txt)を照合した。
  §22.20 SR5(h) の正確数・近似数の順を左右に適用すると、直積は正確数同士、正確数と近似数、
  近似数と正確数、近似数同士の辞書順になる。組ごとに変換後の式が構文規則を満たすかを確かめ、
  有効な組のうち左右の型述語がともに真になる最初の枝を採用する。
  変換不要を表す NULL 印と実行時の NULL 値は異なる。候補が空、または該当する枝がない場合は、
  エラー式の評価時に Cor.1 適用後の 22G03 となる。未評価の枝には伝播させない。
- §20.21 SR1 では片側でも近似数なら結果は近似数。正確数同士なら加減算は尺度の最大値、
  積は和、商は ID067 で 1000。[旧版で失敗する宣言型の検査](.local-work/p0/p1-product74/neg74/sites73.log)では
  `CASE WHEN n.b THEN n.i/2 ELSE 1e0 END` と `COALESCE(n.j/2,1e0)` の積で、
  正確数の尺度は直接式が 16383、NEXT が 2000 だった。加減算では一方が 1000 と 1002、
  他方が 2000 の場合、どの組でも 2000 だが両経路とも 16383 だった。
  [旧版の宣言](.local-work/p0/p1-product74/obs74/bounds74.log)と[試作後の宣言](.local-work/p0/p1-product74/trial74b/bounds74.log)
  を比較した [784 組の予備調査](.local-work/p0/p1-product74/preliminary.log)では経路差が 72 組から 0 組になった。
  予備調査は値の合格根拠に含めない。
- [プランナ](src/query/plan.c)で閉じた数値の候補から正確数の尺度の上下限を求める。
  最大値と和の単調性を利用し、全組で結果の尺度が一意と判断できる場合だけ復元する。
  不明時にも使う 16383 を実際の尺度として足さない。実行時の候補選択や評価順は変更していない。
  [宣言型の回帰](test/types.c)の `check_dyadic_choice_sites` は 9 例の左右を交換し、
  通常入力と空入力で計 36 組の直接式と NEXT を検査する。
  [値の回帰](test/sql/query_type_resolution.sql)の `dyadic_choices` は 5×5 通りの積を両経路で、
  さらに外側の CASE に余分な GV67 が出る [旧版の問題](.local-work/p0/p1-product74/base74/dyadic74.log)を
  2 例で検査する。
- 各版の [配布モジュールでの検査](.local-work/p0/p1-product74/86d6f9a/dyadic.log)では
  14×14 通り、4 形式、4 演算の 3,136 組を比較した。同じ積の欠損値は外側の型検査を省略する。
  一方、別の一次式で到達した型違反やゼロ除算は、外側の積が NULL でも例外になる。
  直接式と NEXT の差は 48 組。加減算の左側に例外があるとき、直接式では右側の NULL が
  左側の計算を省いたのが 32 組、左右の異なる例外が競合したのが 16 組。NEXT は入力列を先に計算した。
  §20.21 GR1 の一次式の範囲と §5.3.2.4 の例外の扱いを踏まえ、この評価順を一律には要求しない。
  別途、未選択の CASE・COALESCE 4,800 件と型のフラグ 24 件を各版で照合した。
- [両版の数値対照](.local-work/p0/p1-product74/86d6f9a/value74.log)は各 1,296 件。
  正確数 256、近似数 320、NULL 272、22G03 が 448。直接式と NEXT は一致した。
  2^53+1 と近似数を使う 32 件は、演算結果を一度だけ丸めた値と一致し、入力を先に丸めた値とは異なった。
  丸めの時点は観測に留める。GQ20 の NEXT は任意機能。
- すべての候補の列挙と枝の除外、型の重なる場合の優先順位、空リストの変換は未確認。
  §4.14.4.3 L1.3～4・L1.6 と §20.21 SR1 は部分判定を維持した。次は正確数の各組の結果尺度が
  異なる場合に、§22.18 SR6～9 と §22.19 SR4(d) による生成 CASE の結果宣言を調べる。

### 同一候補の検証

[照合記録](.local-work/p0/p1-product74/86d6f9a/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、実行入力と台帳入力を照合した。
[各版の配布用静的 ICU](.local-work/p0/p1-product74/86d6f9a/icu74.log)はライブラリ 3 点とライセンスを照合した。
両版の deb と実行環境で起動を確認し、[配布モジュールと追加試験のログ](.local-work/p0/p1-product74/86d6f9a/verify-aux.log)を
各版 113 本照合した。[診断位置](.local-work/p0/p1-product74/86d6f9a/cursors.log)も両版で検査した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。
[前回の候補 `e3bb525` との差](.local-work/p0/p1-product74/86d6f9a/bookworm/delta.json)は
§4.14.4.3 L1.3～4・L1.6 と §20.21 SR1 の判定根拠と試験参照だけである。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-product74/86d6f9a/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-product74/86d6f9a/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-product74/86d6f9a/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-product74/86d6f9a/audits.log)と
[抽出した C コードの実行](.local-work/p0/p1-product74/86d6f9a/walks.log)も通過した。
[終了処理](.local-work/p0/p1-product74/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 399.5 MiB を削除した。
[削除記録](.local-work/p0/p1-product74/86d6f9a/cleanup.json)、台帳、ログと検証スクリプトは保存した。
[Lean 本体・テストと内部キー100個の照合](.local-work/p0/p1-product74/86d6f9a/storage.log)も通過した。
候補確定前の比較ビルドも整理した。終了処理を再実行すると保存資料のみを照合する。
次の候補では入力と基準を更新し、[内部キーの検査](.local-work/p0/p1-product74/storage71.sh)、[配布物の検査](.local-work/p0/p1-product74/supplement69.sh)と
[補助監査](.local-work/p0/p1-product74/audit69.sh)を終了処理の前に実行する。

- ソースアーカイブ `075598e3fe133e97ea207b0ec28cce1079b36f75e38932883230cf23b0978d57`
- 実行入力 `b160ae1fcc75ae0691c52ded03f045059042080cfab3074e8a12e42af0f12d29`
- 台帳入力 `edc331d2a7998a0ec7d0a76bd7a1b9ed34705f659bc7ee9f4f3f4bae664443b2`
- [証拠一覧](.local-work/p0/p1-product74/evidence.sha256) `96cc49d54b03729f2d569a608e6d017ade25b2d49ee3635ec8bdfd88eae8fbf5`

<a id="p1-candidates73"></a>
## P1　開放プロパティを返す選択式と算術の型候補（2026-12-27 JST）

`codex/p1-plan-470e17a` の `f17c039` から継続。ローカル main は `470e17a`。
検証候補は `e3bb52559df2337ade866a98bd4205156f63e5da`（tree `76778a9656011de0cfebc050205961cdd56f2df8`）。
**P1 は未達**。新規合格は 0 件。[完了計画](docs/p1_plan_ja.md)を更新した。

### C10　§4.14.4.2 L1.1～4・§4.14.4.3 L1.1 と §22.20

- [規格原文](.local-work/p0/iso.txt)と[正誤票](.local-work/p0/cor.txt)を照合した。
  オペランドのない式では、文脈の要件を満たす静的な型を §22.20 の順に並べる。
  元の宣言型の部分型で §20.8 の CAST が構文上有効なものを順序を保って残し、残った個数を使う。
  演算の場合は型要件を満たさない動的型・開放型の入力位置ごとに文脈から候補を求める。
  既に要件を満たす位置のリストには、変換しないことを表す NULL が一つ入る。
  §22.20 SR5(h) では実体を持つ数値型のうち正確数が近似数に先行する。同じ主基本型では
  有効二進精度が小さい順、同精度なら尺度が小さい順となる。これは候補の検査順であり、
  §20.21 の演算で近似数を含むときは近似数の結果になる。Cor.1 に従い型違反への到達時は 22G03。
- [旧版での再現](.local-work/p0/p1-candidates73/base73/test73.log)では、開放プロパティを計算する枝と
  真偽値などを含む選択式を NEXT に渡すと、数値の枝を選んでも 42000 で計画に失敗した。
  [プランナ](src/query/plan.c)で中間列を作るとき、入れ子の CASE・COALESCE を内側から解決し、算術・数値関数が
  返す動的な数値を選択肢に残した。2 引数の COALESCE にも適用し、後続部分の再帰処理とは分けた。
  [値の回帰](test/sql/query_type_resolution.sql)の `arithmetic_choices` は 15 例を直接・NEXT の両方で
  実行し、正確数の値と尺度、近似数、NULL、未評価の枝と選択した非数値の診断を検査する。
- 最初の候補 `c30684b` は [既存の DDL 試験](.local-work/p0/p1-candidates73/c30684b/paired/target-pg18.log)で失敗し、
  合格に算入していない。終端の SQL 出力にも同じ処理を適用したため、混在する型の CASE に対して
  42000 より先に出力先の SQL 型の不一致を報告した。中間列と終端を区別し、既存の期待値は変えなかった。
  終端に混在型の選択式そのものを返す場合の扱いは §22.18 と併せて別途検討する。
  [旧候補の整理記録](.local-work/p0/p1-candidates73/c30684b/cleanup-failed.json)。
- [旧版で失敗する宣言型の検査](.local-work/p0/p1-candidates73/neg73/sites73.log)では除算由来の
  正確数の尺度が [直接式では 1000、NEXT では 16383](.local-work/p0/p1-candidates73/desc73/probe73.log) だった。
  閉じた数値の選択肢が DECIMAL と FLOAT の二つで、尺度が一意に分かる場合だけ列の宣言から復元した。
  不明時にも使う 16383 は乗算の尺度に加算しない。[宣言型の回帰](test/types.c)の
  `check_choice_arithmetic_sites` は空入力を含む 40 組で型、NULL 許容性、候補の順序と尺度を検査する。
  [補助計測](.local-work/p0/p1-candidates73/trial73c/repeat73.log)では商と 1.25 の積の尺度が 1002、
  商同士の積は 2000。候補確定前の計測では宣言だけを参照し、出力先の SQL 型が異なる行は値の根拠にしていない。
- [配布モジュールの追加対照](.local-work/p0/p1-candidates73b/e3bb525/paired-choices.log)では各版で
  ノード・辺 × 18 組 × 4 形式 × 9 操作の 1,296 組（2,592 件）を調べた。
  直接式と NEXT は一致した。うち 16 件は正確数 2^53+1 と近似数の加算で丸めを観察しただけである。
  別途 2,430 組と 6,300 組でも経路差がなかった。この比較だけでは両経路の正しさを証明できない。
- [裸の NULL を含めた別の対照](.local-work/p0/p1-candidates73b/e3bb525/mixed-null.log)は各版 3,672 組。
  経路差のある 6 組はすべて開放プロパティを含まない `COALESCE(NULL,NULL)` だった。
  例として直接の加算で NULL になる式が NEXT 経由では算術の入力型違反 42000 になる。
  §21.2 SR67 の文脈が中間の RETURN を越えるかを切り分けるまで合格根拠にしない。
- NEXT は GQ20 の任意機能。全候補の列挙、変換可能性と優先順位の網羅性は未確定で、
  §4.14.4.2 L1.1～4・§4.14.4.3 L1.1・§22.20 SR5 は部分判定、SR2 は既合格のままとした。
  次は §4.14.4.3 L1.3～4・L1.6 と §20.21 の両側が動的な演算を調べる。
  静的な枝の変換時点は §22.19 SR4(d) と §20.8 GR4(a) の照合が残る。

### 同一候補の検証

[照合記録](.local-work/p0/p1-candidates73b/e3bb525/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、実行入力と台帳入力を照合した。
[各版の配布用静的 ICU](.local-work/p0/p1-candidates73b/e3bb525/icu73.log)はライブラリ 3 点とライセンスを照合した。
両版の deb と実行環境で起動を確認し、[配布モジュールと追加試験のログ](.local-work/p0/p1-candidates73b/e3bb525/verify-aux.log)を
各版 109 本照合した。既存の[照合処理](.local-work/p0/p1-candidates73b/alias63.py)は、
回帰追加で移動した検査式の行番号を各候補のソースから一意に特定して診断と照合した。[診断位置](.local-work/p0/p1-candidates73b/e3bb525/cursors.log)も両版で検査した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。
[前回の候補 `7afe82e` との差](.local-work/p0/p1-candidates73b/e3bb525/bookworm/delta.json)は
§4.14.4.2 L1.1～4、§4.14.4.3 L1.1 と §22.20 SR5 の判定根拠と試験参照だけである。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-candidates73b/e3bb525/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-candidates73b/e3bb525/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-candidates73b/e3bb525/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-candidates73b/e3bb525/audits.log)と
[抽出した C コードの実行](.local-work/p0/p1-candidates73b/e3bb525/walks.log)も通過した。
[終了処理](.local-work/p0/p1-candidates73b/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 399.4 MiB を削除した。
[削除記録](.local-work/p0/p1-candidates73b/e3bb525/cleanup.json)、台帳、ログと検証スクリプトは保存した。
[Lean 本体・テストと内部キー100個の照合](.local-work/p0/p1-candidates73b/e3bb525/storage.log)も通過した。
候補確定前の比較ビルドも整理した。終了処理を再実行すると保存資料のみを照合する。
次の候補では入力と基準を更新し、[内部キーの検査](.local-work/p0/p1-candidates73b/storage71.sh)、[配布物の検査](.local-work/p0/p1-candidates73b/supplement69.sh)と
[補助監査](.local-work/p0/p1-candidates73b/audit69.sh)を終了処理の前に実行する。

- ソースアーカイブ `b8261cb9df14d5981dc0f2e8205ac186fcbb2edc6e9f3afb5f2613b4b7c69c2e`
- 実行入力 `b39ee892f04b4678fdad76a7b9e1d9b66474ecd04f58f57673e02bef6aa0049e`
- 台帳入力 `1c2288628b8612a6c1b4e67450e530d4ae9c68019ad4a6307a155975d1c53f43`
- [証拠一覧](.local-work/p0/p1-candidates73b/evidence.sha256) `e7a5591eb28ab9ad2fd325c036c4af81db9954f8f401a4b559ede83a0d0bd9c3`

<a id="p1-dynamic72"></a>
## P1　動的な型判定で生成される変数（2026-12-27 JST）

`codex/p1-plan-470e17a` の `b17e0d2` から継続。ローカル main は `470e17a`。
検証候補は `7afe82e75f17c3cdbd5da82b32c64e9ed7b8184f`（tree `774e08da536e9b037ae545149b2a8b278999d97a`）。
**P1 は未達**。新規合格は 0 件。[完了計画](docs/p1_plan_ja.md)を更新した。

### C28・C10　§21.3 SR22～23、§4.14.4.2 L1.5・§4.14.4.3 L1.2

- [規格原文](.local-work/p0/iso.txt)と[正誤票](.local-work/p0/cor.txt)を照合した。
  動的な型判定を導入する場合、オペランドのない式の変換では変数を一つ、演算では各入力位置に
  別々の変数を生成する。同じ式の反復や片側が静的な CAST でも位置を区別する。
  型の候補の数には依存しない。両側の CAST で型要件を満たせば、外側の演算でこの変換は不要。
  §20.5 に従い、各定義式は元の入力を使い、追加の束縛は生成した LET の本体に限る。
- §21.3 SR22 は正規識別子の形式を要求する。SR23 では生成時点の既存の対象・構成要素、
  構文上の条件、セッション・動的パラメーター、全プログラムの識別子・分離識別子と他の生成名を考慮する。
  §4.14.4.3 L1.2 はさらにカタログの対象名の除外と変数間の非等価を明記する。
  [生成 SQL の実測](.local-work/p0/p1-dynamic72/obs72/read72.log)では、`n.i*n.i` の同じプロパティを
  2個の入力位置で読み、演算には局所的な `numeric_primaries.p1` と `p2` を使う。
  [形式モデル](formal/PggqlFormal.lean)の leaf・operand と全生成箇所、全除外集合の対応は未確認。
  §4.14.4.2 L1.5・§4.14.4.3 L1.2 は既合格、§21.3 SR22～23 は部分判定を維持した。
- [旧版の計測](.local-work/p0/p1-review-dynamic72/rev72/scope.log)では `n.k+n.k` などを返す
  EXISTS が計画を共有すると180か所中1か所しか宣言が残らず、
  [新回帰を適用](.local-work/p0/p1-dynamic72/base72/heading72.log)すると宣言数の検査で失敗した。
  [プランナ](src/query/plan.c)の `bind_exists_unit_scalar` で演算と型付き CAST の各入力をたどり、
  各 RETURN が参照する外部の束縛を確認して個別の宣言を復元した。
  [dynamic_scope](test/sql/query_minimum.sql) は空入力・OPTIONAL・ノード・辺と7組の式を使い、
  各180か所の結果列、宣言型と外部レコードを独立計画と比較する。
  [dynamic_repeated](test/sql/query_type_resolution.sql) では同じ式の反復、片側と両側を型付けした積で、
  位置ごとの評価を COUNT(NULL) の警告計6回で確認した。[個別の計測](.local-work/p0/p1-dynamic72/7afe82e/positions.log)では
  各式で到達時に2回、不達時に0回だった。
- [配布モジュールの対照](.local-work/p0/p1-dynamic72/7afe82e/dynamic-scopes.log)は各版3,600件。
  真 2,580 件、偽 180 件、未定義名 180 件、固定名との衝突 360 件、到達した型違反 22G03 が180件、
  静的な型違反 42000 が120件。別途 [NEXT の144件](.local-work/p0/p1-dynamic72/next72.sql)も両版で確認した。
  利用者の名前による誤捕捉は観察されなかった。単純 CASE で `gql.flag` の1引数と2引数の GA04 差が
  開放・混在で各60件あった。両版で同じ差が出たが、今回の規則の合格根拠には含めない。
- [明示 CAST の追加対照](.local-work/p0/p1-dynamic72/7afe82e/cast-controls.log)では両版とも15例中6例で
  開放型の CASE・COALESCE 全体を INT に変換すると 0A000。プロパティ単体や枝の CAST は成功。
  §20.8 の明示 CAST は GA05 の任意機能で、最低適合の合格には算入しない。
  次は §4.14.4.2 L1.1～4 と §4.14.4.3 L1.1、§22.20 の型候補の選択を調べる。

### 同一候補の検証

[照合記録](.local-work/p0/p1-dynamic72/7afe82e/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、実行入力と台帳入力を照合した。
[各版の配布用静的 ICU](.local-work/p0/p1-dynamic72/7afe82e/icu72.log)はライブラリ 3 点とライセンスを照合した。
両版の deb と実行環境で起動を確認し、[配布モジュールと追加試験のログ](.local-work/p0/p1-dynamic72/7afe82e/verify-aux.log)を
各版 104 本照合した。[診断位置](.local-work/p0/p1-dynamic72/7afe82e/cursors.log)も両版で検査した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。
[前回の候補 `e66ee13` との差](.local-work/p0/p1-dynamic72/7afe82e/bookworm/delta.json)は
§4.14.4.2 L1.5、§4.14.4.3 L1.2 と §21.3 SR22～23 の判定根拠と試験参照だけである。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-dynamic72/7afe82e/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-dynamic72/7afe82e/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-dynamic72/7afe82e/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-dynamic72/7afe82e/audits.log)と
[抽出した C コードの実行](.local-work/p0/p1-dynamic72/7afe82e/walks.log)も通過した。
[終了処理](.local-work/p0/p1-dynamic72/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 399.2 MiB を削除した。
[削除記録](.local-work/p0/p1-dynamic72/7afe82e/cleanup.json)、台帳、ログと検証スクリプトは保存した。
[Lean 本体・テストと内部キー100個の照合](.local-work/p0/p1-dynamic72/7afe82e/storage.log)も通過した。
候補確定前の比較ビルドも整理した。終了処理を再実行すると保存資料のみを照合する。
次の候補では入力と基準を更新し、[内部キーの検査](.local-work/p0/p1-dynamic72/storage71.sh)、[配布物の検査](.local-work/p0/p1-dynamic72/supplement69.sh)と
[補助監査](.local-work/p0/p1-dynamic72/audit69.sh)を終了処理の前に実行する。

- ソースアーカイブ `f2b77462b7187e6e3884fdb28414ff52d94326177ae0c5dd7570f1b58e03b738`
- 実行入力 `fd0ad62079478908e127b8b49390dc0975031617b142b8d82d86887dbe608662`
- 台帳入力 `ce4e464d4ccacf4b4e2001aa90981ba660b0b325030b1cc2299833a17f08c0b8`
- [証拠一覧](.local-work/p0/p1-dynamic72/evidence.sha256) `c4496f8510565f09ca83e02007064aa6b9d4d4f57bd91a807a1a005f3f290a56`

<a id="p1-owner71"></a>
## P1　匿名要素のプロパティ条件と一時変数（2026-12-27 JST）

`codex/p1-plan-470e17a` の `603a556` から継続。ローカル main は `470e17a`。
検証候補は `e66ee13f509be935802618d535a61b721c53ca28`（tree `600b596cda3ef7d64115bb340c39d8766e6efccc`）。
**P1 は未達**。新規合格は 0 件。[完了計画](docs/p1_plan_ja.md)を更新した。

### C28　§21.3 SR22～23 と §16.3 SR21(c)・25

- [規格原文](.local-work/p0/iso.txt)の §16.3 SR21(c)～(j) に従い、名前付き要素は宣言済みの変数を使う。
  匿名のノード・辺ではプロパティ指定一つにつき一つの TEMP を生成し、各キーの比較を AND で結ぶ。
  §4.11.4 と §16.7 SR19 による有効範囲は宣言を含む最内の経路項。§16.3 注213 により
  TEMP はパターンの出力に入らない。SR25 では条件式が参照する所有者を入力レコードに含める。
- [旧版の宣言検査](.local-work/p0/p1-owner71/neg71/types71.log)では、外側の NULL 許容ノードは残るが、
  匿名要素の型が条件内の EXISTS から抜けた。[パーサー](src/query/parse.c)はプロパティ条件全体に
  所有者の種類と元の位置を残す。[プランナ](src/query/plan.c)は匿名の場合だけ私有キーを割り当て、
  外側に残る名前を除外して非 NULL の型を条件式の入力だけに補う。
  [宣言の回帰](test/types.c)では隣接する3要素で各2個の EXISTS、入れ子のノードと辺、
  既存の名前付き対照と `RETURN *` の公開列を確認した。
- [旧版の計測](.local-work/p0/p1-owner71/base71/obs71.log)では2辺の固定パターンの共有時に、
  180 個の EXISTS のうち1～2個にしか宣言がなかった。[旧版の回帰失敗](.local-work/p0/p1-owner71/base71/heading71.log)を再現。
  共有する真偽の判定で全辺の方向と各位置の名前の有無を照合するようにした。
  [SQL 回帰](test/sql/query_minimum.sql)の `owner_scope` で5要素の誤ったキーを一つずつ除外し、
  匿名と名前付き、暗黙の結果と明示的な TRUE の別名を独立計画と照合した。
- [追加検査](.local-work/p0/p1-owner71/e66ee13/owners.log)では両版で各 2,448 件を比較した。
  8 通りの名前、通常・二重引用符・バッククォート、ノードと辺、匿名・別名・同名の所有者、
  17 条件を組み合わせた。各版で1行 960 件、2行 96 件、空 600 件、診断 792 件が一致した。固定外部名との衝突、未定義参照、ノードと辺の同名使用、空入力や NEXT を含む。
  `gql.flag` の GA04 は観察に留めた。
- 最初の候補 `1c140d5` は[補助監査](.local-work/p0/p1-owner71/1c140d5/audits.log)で生成箇所の登録漏れを検出し、
  検証を中止した。最終候補は [C の生成箇所の抽出](formal/check_sites.py)と
  [Lean の内部キー](formal/PggqlFormal.lean)に owner を追加し、[実測した100個のキー](.local-work/p0/p1-owner71/e66ee13/storage.log)を
  比較した。Lean 本体とテストも検査した。P2 全体の合格には算入しない。
- §16.3 SR21・25 は既合格を維持。内部キーは利用者が書ける名前と分離した格納用の表現。
  §21.3 SR22 の正規識別子形式、SR23 の既存の対象・構成要素、個別の構文条件、セッション・動的パラメーター、
  全プログラムの識別子・分離識別子と他の生成名の除外を全生成箇所で検証するまで、両規則は部分判定とする。
  次は §4.14.4.2 L1.5 と §4.14.4.3 L1.2 の動的な型判定で導入される変数を調べる。

### 同一候補の検証

[照合記録](.local-work/p0/p1-owner71/e66ee13/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、実行入力と台帳入力を照合した。
[各版の配布用静的 ICU](.local-work/p0/p1-owner71/e66ee13/icu71.log)はライブラリ 3 点とライセンスを照合した。
両版の deb と実行環境で起動を確認し、[配布モジュールと追加試験のログ](.local-work/p0/p1-owner71/e66ee13/verify-aux.log)を
各版 100 本照合した。[診断位置](.local-work/p0/p1-owner71/e66ee13/cursors.log)も両版で検査した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。
[前回の候補 `ce786b3` との差](.local-work/p0/p1-owner71/e66ee13/bookworm/delta.json)は
§16.3 SR21・25 と §21.3 SR22～23 の判定根拠と試験参照だけである。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-owner71/e66ee13/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-owner71/e66ee13/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean の全検証工程と Frama-C の証明は今回実行していない。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-owner71/e66ee13/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-owner71/e66ee13/audits.log)と
[抽出した C コードの実行](.local-work/p0/p1-owner71/e66ee13/walks.log)も通過した。
[終了処理](.local-work/p0/p1-owner71/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 399.2 MiB を削除した。
[削除記録](.local-work/p0/p1-owner71/e66ee13/cleanup.json)、台帳、ログと検証スクリプトは保存した。
候補確定前の比較ビルドも整理した。終了処理を再実行すると保存資料のみを照合する。
次の候補では入力と基準を更新し、[内部キーの検査](.local-work/p0/p1-owner71/storage71.sh)、[配布物の検査](.local-work/p0/p1-owner71/supplement69.sh)と
[補助監査](.local-work/p0/p1-owner71/audit69.sh)を終了処理の前に実行する。

- ソースアーカイブ `cc0c90d4987014d7d80f93071bb953135bddad6098946a4fc27f864603ccb60a`
- 実行入力 `d811afa6a59d777bfea2146fdd06f02721858943b76e615730fc81d7537f3fb2`
- 台帳入力 `7654a659c2fc5040d784c8d28d76236b04b2b9d9917e1c79c53625dfcf6cf206`
- [証拠一覧](.local-work/p0/p1-owner71/evidence.sha256) `c4ffe4e991d54f5707b3023363065be7421695ea74a65d3ec0762567723c3867`

<a id="p1-witness70"></a>
## P1　EXISTS の省略形と明示的な TRUE の列名（2026-12-27 JST）

`codex/p1-plan-470e17a` の `6cda88f` から継続。ローカル main は `470e17a`。
検証候補は `ce786b307bb929ca1c3978e9d9fac08fcd1d9ef0`（tree `37af77ad17f161a51e8d040de0b27db657bcf062`）。
**P1 は未達**。新規合格は 0 件。[完了計画](docs/p1_plan_ja.md)を更新した。

### C28　§19.4 SR2～3 と §21.3 SR23

- [規格原文](.local-work/p0/iso.txt)で、波括弧・丸括弧のどちらも、直接のグラフパターンは
  SR2 の RIA、直接の MATCH ブロックは SR3 の RIA2 を出現ごとに一つ生成する。
  `EXISTS { MATCH … RETURN TRUE AS a }` は明示した子の結果列 a を使う。
  兄弟で同じ別名を使えても、固定外部名と衝突する別名や、別名なしの `RETURN TRUE` は拒否される。
  子の結果名は親に導入されず、親の EXISTS 式は子の表の非空性を返す。
- [旧版の計測](.local-work/p0/p1-witness70/baseline70/obs70.log)では、CASE 内の 180 個の
  EXISTS が計画を共有すると、成功 72 例中 43 例で子の宣言が 1 件、21 例で 2 件しかなかった。
  [旧版に新回帰を適用](.local-work/p0/p1-witness70/neg70c/missing70.log)すると子の入力宣言の検査で失敗した。
  [パーサー](src/query/parse.c)は物理的に TRUE を計算しない場合も省略形を記録する。
  [プランナ](src/query/plan.c)は単一パターンの共有時に、元の出現ごとの変数とプロパティ条件を確認し、
  暗黙の列と明示別名を区別して結果表を組み立てる。
- [宣言の回帰](test/types.c)は、宣言のない出現を飛ばさず、位置、結果表の独立性、固定名と局所名、
  非 NULL の BOOL 列と別名を独立計画と照合する。[SQL 回帰](test/sql/query_minimum.sql)の
  `witness_scope` は空入力や OPTIONAL MATCH、後続の明示別名の衝突も含む。
  [配布物での再検査](.local-work/p0/p1-witness70/decl70.sql)で各版 72 × 180 出現と衝突 8 例を確認した。
- [有効範囲の試験](.local-work/p0/p1-witness70/ce786b3/witness.log)は各版 3,120 件。
  成功 2,080 件、固定名の衝突 520 件、親からの未公開名参照 260 件、別名の欠落 260 件。
  セッション・動的パラメーター、兄弟、入れ子、NEXT、CALL を含み、両形式の `gql.flag` の出力順も比較した。
  [反復時の対照](.local-work/p0/p1-witness70/ce786b3/repeat.log)は各版 540 件。
- §19.4 SR2 は既合格、SR3 は GQ22 が必要で最低適合の対象外。§21.3 SR23 は部分判定を維持する。
  表ごとに内部キーを再利用できることを確認した。規格上の生成名は識別子の構文条件を満たし、
  生成時点で既存の対象や構成要素を指してはならない。セッション・要求のパラメーター、
  全プログラムの識別子・分離識別子と他の生成名も除外する必要がある。
  [形式モデル](formal/PggqlFormal.lean)に渡す生成箇所と除外集合の完全性は未確認。
  次は §16.3 SR21(c) の匿名要素の一時変数を照合する。

### 同一候補の検証

[照合記録](.local-work/p0/p1-witness70/ce786b3/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、実行入力と台帳入力を照合した。
[各版の配布用静的 ICU](.local-work/p0/p1-witness70/ce786b3/icu70.log)はライブラリ 3 点とライセンスを照合した。
両版の deb と実行環境で起動を確認し、[配布モジュールと追加試験のログ](.local-work/p0/p1-witness70/ce786b3/verify-aux.log)を
各版 98 本照合した。[診断位置](.local-work/p0/p1-witness70/ce786b3/cursors.log)も両版で検査した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。
[前回の候補 `eebd291` との差](.local-work/p0/p1-witness70/ce786b3/bookworm/delta.json)は
§19.4 SR2 と §21.3 SR23 の判定根拠と試験参照だけである。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-witness70/ce786b3/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-witness70/ce786b3/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-witness70/ce786b3/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-witness70/ce786b3/audits.log)と
[抽出した C コードの実行](.local-work/p0/p1-witness70/ce786b3/walks.log)も通過した。
[終了処理](.local-work/p0/p1-witness70/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 399.0 MiB を削除した。
[削除記録](.local-work/p0/p1-witness70/ce786b3/cleanup.json)、台帳、ログと検証スクリプトは保存した。
候補確定前の比較ビルドも整理した。終了処理を再実行すると保存資料のみを照合する。
次の候補では入力と基準を更新し、[配布物の検査](.local-work/p0/p1-witness70/supplement69.sh)と
[補助監査](.local-work/p0/p1-witness70/audit69.sh)を終了処理の前に実行する。

- ソースアーカイブ `8d5ecfa4c6d0ae377deb06eb71d5a7b0e6012a92b167b93766eb567a6c5421dc`
- 実行入力 `e284922eca8fc09d3def29d0ee92b740cf002539f4fc4676009a6dc25d72f18d`
- 台帳入力 `02e0582d1fe6b93bc4d4766418465b4f34f46fe9eba19de28dc3f8a0f0101e0f`
- [証拠一覧](.local-work/p0/p1-witness70/evidence.sha256) `7865b01e73a75f465320e914789db4db43a6f8d13bf19a280d345a30f8a036f9`

<a id="p1-scope69"></a>
## P1　NEXT・EXISTS・CALL をまたぐ生成名の有効範囲（2026-12-27 JST）

`codex/p1-plan-470e17a` の `86c092e` から継続。ローカル main は `470e17a`。
同一候補 `eebd29189f81f50f889a225e1c4d222dcbd7473a`（tree `9c0f823b9904775d3c38099821a221bc92562d56`）で検証した。
**P1 は未達**。新規合格は 0 件。[完了計画](docs/p1_plan_ja.md)に次の調査対象を記載した。

### C28・C19　§21.3 SR23 と §14.10 SR4

- [§21.3 SR23](.local-work/p0/iso.txt) の a～b は識別子の形式、生成時点での既存の名前付き対象・
  構成要素と追加構文条件、c は現セッションと要求のパラメーターに関する条件である。
  d～e の除外集合は同一プログラム全体の識別子・分離識別子と他の生成名に及ぶ。
  NEXT、入れ子の EXISTS、インライン CALL の境界で除外集合をリセットできない。
  一方、整列用の内部キーは表ごとに再利用できる。キーの綴りは規格上の識別子を表さない。
- [修正前](.local-work/p0/p1-scope69/base69/diag69.log)は
  `MATCH (n:M) RETURN MIN(n) AS sort1 ORDER BY COUNT(n)+1 NEXT RETURN sort1 IS NULL AS hit`
  で公開名が消え、42000 になった。CALL でも再現した。
  [プランナ](src/query/plan.c)で、整列専用の MIN・MAX を要素参照の生成対象から外した。
  §14.10 SR4(c) XI～XII で整列列だけを除き、公開列に対応する SQL の参照列は
  `call_match_columns` が対応付けを終えるまで保持する。
- [宣言の検査](test/types.c)と[回帰](test/sql/query_minimum.sql)の `sort_scope` で、
  始点と終点の間に数値列を置いたときの公開列の順序・型・参照先、空入力、未公開名の拒否、
  入れ子の EXISTS で同じ整列用の番号を持つ二つの表と固定レコードを検査した。
  [旧プランナに新試験を適用](.local-work/p0/p1-scope69/neg69/heading69.log)すると公開列数で失敗した。
- [両版の追加試験](.local-work/p0/p1-scope69/eebd291/scope-names.log)は各 2,016 件。
  成功 1,440 件、固定名の衝突 144 件、未公開名の拒否 432 件。両形式の `gql.flag` の出力順も照合した。
  [要素参照の検査](.local-work/p0/p1-scope69/reference69.sql)は 1・2・63・64・65・129 キーで各版 144 件。
  [パラメーターの検査](.local-work/p0/p1-scope69/param69.sql)は各版で同綴りの識別子との共存 108 件と、
  [Cor.1](.local-work/p0/cor.txt) §15.1 SR9 による CALL の出力と外側の固定名との衝突 36 件。
  NEXT と CALL は追加機能の対照。実行時の拒否を `gql.flag` にも要求するかは保留した。
- [形式モデル](formal/PggqlFormal.lean)の `GenerationInput.context` と `before` は、
  全位置・役割と除外集合が供給されることを前提とする。実装からこの情報を漏れなく抽出できるかは未確認。
  §21.3 SR23 と §14.10 SR4 を部分判定のままとした。次は §19.4 の省略形に由来する生成名を調べる。

### 同一候補の検証

[照合記録](.local-work/p0/p1-scope69/eebd291/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、実行入力と台帳入力を照合した。
[各版の配布用静的 ICU](.local-work/p0/p1-scope69/eebd291/icu69.log)はライブラリ 3 点とライセンスを照合した。
両版の deb と実行環境で起動を確認し、[配布モジュールと追加試験のログ](.local-work/p0/p1-scope69/eebd291/verify-aux.log)を
各版 94 本照合した。[診断位置](.local-work/p0/p1-scope69/eebd291/cursors.log)も両版で検査した。
静的検査 48 件、各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別の Unicode 試験が通過。skip・TODO なし。各版のログから台帳 3,651 行を再計算した。
[前回の候補 `838adf3` との差](.local-work/p0/p1-scope69/eebd291/bookworm/delta.json)は
§14.10 SR4 と §21.3 SR23 の判定根拠と試験参照だけである。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-scope69/eebd291/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-scope69/eebd291/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-scope69/eebd291/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

[監査 72 件](.local-work/p0/p1-scope69/eebd291/audits.log)と
[抽出した C コードの実行](.local-work/p0/p1-scope69/eebd291/walks.log)も通過した。
[終了処理](.local-work/p0/p1-scope69/finish.sh)で照合後に展開コピー 702 ファイルと
アーカイブ・パッケージ 9 点の計 399.0 MiB を削除した。
[削除記録](.local-work/p0/p1-scope69/eebd291/cleanup.json)、台帳、ログと検証スクリプトは保存した。
候補確定前の比較ビルドも整理した。終了処理を再実行すると保存資料のみを照合する。
次の候補では入力と基準を更新し、[配布物の検査](.local-work/p0/p1-scope69/supplement69.sh)と
[補助監査](.local-work/p0/p1-scope69/audit69.sh)を終了処理の前に実行する。

- ソースアーカイブ `7513c858f2920e44a00e941d5566200f2aae9b527fb30859cbb7a2391e2f7d26`
- 実行入力 `7ca7d79c0fd83af9eb3e49216230574012a177e29601a3da1d7b40ef5b350f2b`
- 台帳入力 `4cf4181881692490742c8fde6b7c7d5fd77ebf5888b5b23db18bff90c668f321`
- [証拠一覧](.local-work/p0/p1-scope69/evidence.sha256) `310785deb2d38cb4f82aed33456a0b11a2af5cffe92de144502b8fc75a5d4118`

<a id="p1-generated-sort"></a>
## P1　終端 ORDER BY の整列用生成名と公開別名（2026-12-27 JST）

`codex/p1-plan-470e17a` の `c28dda3` から継続。ローカル main は `470e17a`。
最終検証候補は `838adf381ad4c5e2771f4dfa75e088b0b7652f5f`（tree `5400493f56a4c4edda40cc62cffac55d9ca4dc3c`）。
**P1 は未達**。今回の新規合格は 0 件。[完了計画](docs/p1_plan_ja.md)も更新した。

### C19・C28　§14.10 SR4(c) と §21.3 SR22～23

- `227a987` で[プランナ](src/query/plan.c)を修正した。
  `RETURN DISTINCT COUNT(*) AS c ORDER BY COUNT(n), COUNT(n) DESC, COUNT(*)` は、
  [修正前](.local-work/p0/p1-generated-sort/before68/diag68.log)に物理列の共有で整列時の宣言が 2 列に減っていた。
  VII に従って元の集約キーの出現順に 3 列を生成し、公開列と合わせて 4 列にした。
  延期した式は式全体の宣言型、再利用した物理列はその列の宣言型を使う。物理的な共有と警告回数を保つ。
  通常の RETURN が集約列を物理的に追加した場合も、未公開のグループ名を VIII に従って補う。
  整列後は XI～XII に従って補助列を除く。
- [型検査](test/types.c)と[回帰](test/sql/query_minimum.sql)の `generated_sort` は、
  公開名 `sort1` の通常・引用・エスケープ表記と内部の U+0001 接頭辞を区別する。
  通常・DISTINCT、グループの有無と 63・64・65・129 キーを含む 32 通りの宣言を検査した。
  [旧プランナと新テスト](.local-work/p0/p1-generated-sort/negative68/generated68.log)では列数の検査に失敗した。
- 論理列の格納キーは 1 から、物理的な入力用の番号は 0 から始まる。
  論理列の採番では公開列名と、元の固定レコードに局所表を加えた名前集合を除外する。
  同じ見出しでの k 回の生成で調べる候補数は k と両集合の要素数の合計以下。
  [C の採番検査](.local-work/p0/p1-generated-sort-final/838adf3/slot-ranges.log)では、
  2 組の除外集合と開始番号を変えた 3,072 件が独立計算と一致した。
- [追加試験](.local-work/p0/p1-generated-sort-final/838adf3/sort-names.log)は各版 2,592 例。
  成功 1,728 例と想定した拒否 864 例を照合した。固定名との衝突は実行時だけ 42000。
  禁止された接頭辞では実行時 42000、両形式の `gql.flag` は 42601。診断の差は判定保留。
  局所的な格納キーを規格上の生成名とは区別する。全プログラムの識別子、分離識別子、
  セッション・動的パラメーター、他の生成名を含む除外集合と生成箇所の網羅性は未確定。
  非 DISTINCT の固定外部名の解釈も残り、3 規則とも部分判定。次は複数の生成箇所の有効範囲を調べる。
- `227a987` では前回の別名位置の変更に[抽出監査](.local-work/p0/p1-generated-sort/227a987/audits.log)が追従できなかった。
  `838adf3` で監査用 3 ファイルを修正し、[72 件の監査](.local-work/p0/p1-generated-sort-final/838adf3/audits.log)と
  [抽出した C の実行](.local-work/p0/p1-generated-sort-final/838adf3/walks.log)を確認した。
  実行と台帳の指紋は両候補で同じ。以下は最終候補を新たに展開して実行した結果のみ。

### 検証後の整理

[終了処理](.local-work/p0/p1-generated-sort-final/finish.sh)で指紋を照合してから、
Git と一致した展開先 702 ファイルとアーカイブ・パッケージ 9 点（合計 398.8 MiB）を削除した。
[削除記録](.local-work/p0/p1-generated-sort-final/838adf3/cleanup.json)と照合用スクリプト、
ログ、台帳は保存した。事前試行で作成したアーカイブとモジュールも削除済み。
[監査修正前の候補](.local-work/p0/p1-generated-sort/227a987/cleanup.json)も同じ条件で整理した。
終了処理の再実行は保存資料だけを照合する。新しい候補では比較元と入力を更新し、
[診断位置](.local-work/p0/p1-generated-sort-final/cursor67.sh)もパッケージ作成後に別途実行する。

### 同一候補の検証

[照合記録](.local-work/p0/p1-generated-sort-final/838adf3/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、配布モジュールを照合。
前回の[検証用コンテナの設定](.local-work/p0/p1-open-null-arithmetic/ee781df/tmpfs.diff)を継続し、
`/tmp` に tmpfs を使い、メモリ上限を 12g にした。製品の設定に変更はない。
[両版の静的ライブラリ 3 点とライセンス](.local-work/p0/p1-generated-sort-final/838adf3/icu68.log)は
それぞれ今回のログと `574157a` の記録の SHA-256 に一致した。
静的検査 48 件。各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版のログから規則台帳 3,651 行を再計算。
[`574157a` との差](.local-work/p0/p1-generated-sort-final/838adf3/bookworm/delta.json)は
§14.10 SR4・§21.3 SR22～23 の試験参照と判定根拠のみ。
[配布物での追加試験 各 90 本](.local-work/p0/p1-generated-sort-final/838adf3/verify-aux.log)のログと配布物の指紋も照合。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-generated-sort-final/838adf3/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-generated-sort-final/838adf3/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-generated-sort-final/838adf3/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

- ソースアーカイブ `67195b0fea6963c392c1e82272b8335226054830dc64fe83bbf03ced0c0da7e3`
- 実行入力 `65b16b408c7e5bd387463ef291173b57405b4c27ff65142c20d5d3e18d86ce9f`
- 台帳入力 `2401b39cf854c13fbb26ea65afeb81ea56fd1030183432a612176f2543accabc`
- [証拠一覧](.local-work/p0/p1-generated-sort-final/evidence.sha256) `3a262536bd5c56ac96bc0dcf05d985725c897ded633208531c2da8782e5f5b57`

<a id="p1-return-identifier"></a>
## P1　RETURN の明示別名の綴り・正規名と重複診断（2026-12-26 JST）

`codex/p1-plan-470e17a` の `9ad92ca` から継続。ローカル main は `470e17a`。
検証候補は `574157aa51098614f7384f070b76383df27cdd89`（tree `749b93b4c203c9a965cc52ea167c421ffdc59208`）。
**P1 は未達**。今回の新規合格は 0 件。[完了計画](docs/p1_plan_ja.md)に次の調査を記載した。

### C5・C19　§4.8.1 D3・D4、§14.11 SR9、§21.3 SR19～21・24

- [規格の照合](docs/iso_24_2_ja.md)では、IW023 の正規名は復号した綴り。引用符の有無、種類、
  二重化やエスケープの書き方が違っても、復号後に等しければ重複する。予約語の検査を除き、
  大小文字は区別する。合成文字と分解列、末尾の空白の有無も区別する。
- [パーサー](src/query/parse.c)は名前を読んだ後のトークンを重複時の診断位置にしていた。
  `RETURN 1 AS "tag", 2 AS tag` では[修正前の28文字目](.local-work/p0/p1-return-identifier/old67/client.log)から
  2つ目の名前の先頭（25文字目）に修正した。暗黙別名では変数の先頭を使う。
  SQLSTATE 42000、復号名、判定条件は変えていない。位置は製品の診断品質として検査する。
- [型検査](test/types.c)は 11 種の射影、量指定子の省略・ALL・DISTINCT、MATCH・OPTIONAL MATCH の
  66 例で原文の範囲、公開名、宣言型と NULL 許容性を照合した。明示別名では通常の識別子（706→709）、
  区切り識別子（706→711）、§21.2 の二重引用符とバッククォートの引用列（711→634/635）で
  非グループ項目の宣言時の固定レコードと局所表を確認した。星印や暗黙別名の綴りは推定しない。
  [回帰](test/sql/query_minimum.sql)では空入力でも 15 組の同名を両形式の `gql.flag` と
  `gql.request` が拒否することを確認した。[libpq の回帰](test/client.c)では 5 例を同じ 3 API で検査した。
- [両版で各 1,260 例](.local-work/p0/p1-return-identifier/574157a/identifiers.log)の追加照合で、
  同名 648 例は同じ診断、異名 612 例は機能報告なしで成功した。
  [診断位置の追加試験](.local-work/p0/p1-return-identifier/574157a/cursors.log)は
  共通処理を通る RETURN と SELECT、長い UTF-8 入力、任意機能 GL11 も含め、各版 1,200 例。
  任意機能の結果は最低適合の合格件数に含めない。
- 識別子の出力継承とグループ項目の入力は未確定。§4.8.1 D3・D4 は部分判定を維持する。
  次は C28 の §21.3 SR22～23 と §14.10 SR4 の公開別名・整列用の生成名を照合する。

### 検証後の整理

[終了処理](.local-work/p0/p1-return-identifier/finish.sh)で指紋を照合してから、
Git と一致した展開先 702 ファイルとアーカイブ・パッケージ 9 点（合計 398.5 MiB）を削除した。
[削除記録](.local-work/p0/p1-return-identifier/574157a/cleanup.json)と照合用スクリプト、
ログ、台帳は保存した。事前試行で作成したアーカイブとモジュールも削除済み。
終了処理の再実行は保存資料だけを照合する。今後も候補ごとに新しい検証先で再ビルドし、照合後に整理する。
次の候補では対象のコミットと比較元を更新し、パッケージ作成後に
[診断位置の試験](.local-work/p0/p1-return-identifier/cursor67.sh)も追加 SQL とは別に実行する。
[照合スクリプト](.local-work/p0/p1-return-identifier/checkcursor67.py)で各版のモジュールと突き合わせる。

### 同一候補の検証

[照合記録](.local-work/p0/p1-return-identifier/574157a/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、配布モジュールを照合。
前回の[検証用コンテナの設定](.local-work/p0/p1-open-null-arithmetic/ee781df/tmpfs.diff)を継続し、
`/tmp` に tmpfs を使い、メモリ上限を 12g にした。製品の設定に変更はない。
[両版の静的ライブラリ 3 点とライセンス](.local-work/p0/p1-return-identifier/574157a/icu67.log)は
それぞれ今回のログと `19af314` の記録の SHA-256 に一致した。
静的検査 48 件。各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版のログから規則台帳 3,651 行を再計算。
[`19af314` との差](.local-work/p0/p1-return-identifier/574157a/bookworm/delta.json)は
§4.8.1 D3・D4 の判定根拠のみ。
[配布物での追加試験 各 88 本](.local-work/p0/p1-return-identifier/574157a/verify-aux.log)のログと配布物の指紋も照合。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-return-identifier/574157a/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-return-identifier/574157a/routes.log)は
標本 106、明示指定 27、要審査 674。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-return-identifier/574157a/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

- ソースアーカイブ `ef01b040aca12626216a90cc2e809d4c5e2a54c4caa97dae85be07cbf733ec67`
- 実行入力 `f7f66eef154e8457eca6368c5a34d35c020ec8b38fe0e64b089b917e1caf9721`
- 台帳入力 `32bd1ad64a81a24822f07659c09286d23af9b0988a6914d7dba983cadf55294b`
- [証拠一覧](.local-work/p0/p1-return-identifier/evidence.sha256) `d08d136a72b33d6ee1c030131c8b31c5e96bc5af8db3ce21b76cbdcb9a16a68c`

<a id="p1-return-alias-input"></a>
## P1　RETURN の別名と識別子への入力継承（2026-12-26 JST）

`codex/p1-plan-470e17a` の `8b47d55` から継続。ローカル main は `470e17a`。
検証候補は `19af3149b428b1f80adba008790336cea55a1a67`（tree `2589dfc9f38c0fe8eb3c57bd609b031c84470605`）。
**P1 は未達**。今回の新規合格は 0 件。次の調査は[完了計画](docs/p1_plan_ja.md)を参照。

### C5・C19　§14.11 SR6・8～10 と §4.8.1 D3・D4

- 単独の束縛変数には同名の別名が付き、星印は入力表の列だけを名前順に展開する。
  正規名は識別子から、列の宣言型は式から決まる。非グループ項目の別名とその識別子は、
  各項目の宣言時のレコードと表を順に継承する。先行する結果列の名前は入力を変更しない。
- [回帰](test/sql/query_minimum.sql)と[型検査](test/types.c)の `return_inheritance` は
  量指定子の省略・ALL・DISTINCT と 6 種の射影、MATCH・OPTIONAL MATCH を組み合わせた 36 例。
  星印の展開前後、明示した識別子の範囲、暗黙別名、固定レコードと局所表、評価時の単位表を照合する。
  `z AS a, a AS z` はノードと辺、`p AS z, z AS a` は固定ノードと NULL を許す局所ノードの
  取り違えを検出する。対象の入力継承に不一致は見つからず、回帰と台帳、説明を更新した。
- [各版の追加試験](.local-work/p0/p1-return-alias-input/19af314/aliases.log)は、空入力や限定識別子など各 720 例。
  成功 432（機能報告なし 84、あり 348）。重複名 144 は両形式の
  `gql.flag` と `gql.request` が 42000。固定名 p との衝突 144 は要求の実行でのみ 42000。
  この差の適否は保留した。別の[公開列の試験](.local-work/p0/p1-return-alias-input/public66.sql)は各 96 例。
  参照型の列順と行数、括弧付き変数の別名必須、引用符を外すと重複する名前を検査した。
- [入力の標本](test/conformance/site-defaults.csv)を 131→132 と 132→706 に追加。
  132→706 の出力は、識別子そのものの出力を公開列から推定できないため要審査。
  Cor.1 の SR10(a) によるグループ項目・集約項目の入力はこの標本の範囲外。
  §4.8.1 D3・D4、§14.10 SR4、§16.17 SR5 は部分のまま。次は §21.3 の識別子の綴りと正規名を調べる。

### 検証後の整理

[終了処理](.local-work/p0/p1-return-alias-input/finish.sh)で指紋を照合してから、
Git と一致した展開先 702 ファイルとアーカイブ・パッケージ 9 点（合計 398.4 MiB）を削除した。
[削除記録](.local-work/p0/p1-return-alias-input/19af314/cleanup.json)と照合用スクリプト、
ログ、台帳は保存した。事前試行で作成したアーカイブとモジュールも削除済み。
終了処理の再実行は保存資料だけを照合する。今後も候補ごとに新しい検証先で再ビルドし、照合後に整理する。

### 同一候補の検証

[照合記録](.local-work/p0/p1-return-alias-input/19af314/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、配布モジュールを照合。
前回の[検証用コンテナの設定](.local-work/p0/p1-open-null-arithmetic/ee781df/tmpfs.diff)を継続し、
`/tmp` に tmpfs を使い、メモリ上限を 12g にした。製品の設定に変更はない。
PG19 の ICU ビルドで依存ファイルの時刻に 9.5 ms のずれが出た。
[両版の静的ライブラリ 3 点とライセンス](.local-work/p0/p1-return-alias-input/19af314/icu66.log)は
それぞれ今回のログと `7f66872` の記録の SHA-256 に一致した。
静的検査 48 件。各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版のログから規則台帳 3,651 行を再計算。
[`7f66872` との差](.local-work/p0/p1-return-alias-input/19af314/bookworm/delta.json)は
§4.8.1 D3・D4 の判定根拠のみ。
[配布物での追加試験 各 87 本](.local-work/p0/p1-return-alias-input/19af314/verify-aux.log)のログと配布物の指紋も照合。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-return-alias-input/19af314/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-return-alias-input/19af314/routes.log)は
標本 102、明示指定 27、要審査 678。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-return-alias-input/19af314/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

- ソースアーカイブ `592bc7f1825b57786b77fe3913510020ddb6ed26af37870558946327754cc1b6`
- 実行入力 `f49562ab8f3e55f4b197e3c1e4e90c364d3fd8fe24628f9c15fb4fd72c10b13c`
- 台帳入力 `a5731137edd7072c1bc37d6544efa6f7957df911910342061f43e9a1fc4468a7`
- [証拠一覧](.local-work/p0/p1-return-alias-input/evidence.sha256) `10d9efabc33395fef7a685008255c7b891cb2fb0167e02cc271d32531a3980a6`

<a id="p1-sort-inheritance-rebuild"></a>
## P1　ORDER BY・RETURN の入力継承と中断後の再検証（2026-12-26 JST）

`codex/p1-plan-470e17a` の `83750d4` から継続。ローカル main は `470e17a`。
検証候補は `7f66872e7f8d3f369f02a5fe177a623c99f944fe`（tree `48db2e99ffc7599ab2b91faa2c555ef165222099`）。
[前回の整理](.local-work/cleanup-7f66872/README.md)で中断した実行を合否に含めず、新規の検証先に
Git から展開し直した。[入力照合](.local-work/p0/p1-sort-inheritance-rebuild/prepare.log)で
中断時のアーカイブ、実行入力、台帳入力の指紋と一致。全構成を再ビルドした。
**P1 は未達**。今回の新規合格は 0 件。[完了計画](docs/p1_plan_ja.md)を参照。

### C5・C19　§4.8.1 D3・D4、§14.11 SR3～10、§16.17 SR5

- カンマはリスト、方向指定は各指定から入力を継承する。方向省略時は実効 ASC。
  §16.17 SR5(c–d) で補正したレコードと実体単位表を受け取るのはキー。
  [型検査](test/types.c)は方向と区切りを独立に評価するとは仮定せず、
  構文に現れた順序と、短縮前の各指定の入力、区切りの両側、子の EXISTS の入力を照合した。
- [回帰](test/sql/query_minimum.sql)の `return_inheritance` は量指定子の省略、ALL、DISTINCT と
  星印、明示列を組み合わせた 6 例。外側の p は固定名であり、星印は a,z の順、明示列は z,a の順。
  展開時の区切りを明示のカンマの標本に含めない。`correlated_order` は 1,152 例で
  [短縮前の 136,320 指定](.local-work/p0/p1-sort-inheritance-rebuild/7f66872/terminal.log)の型、列番号と方向を確認した。
- [両版での追加照合](.local-work/p0/p1-sort-inheritance-rebuild/7f66872/directions.log)は各版で
  相関した 3 指定 768 例、LIMIT 後の選択 1,000 例、3 列と先頭列の逆方向再指定 2,000 例。
  [構文の対照](.local-work/p0/p1-sort-inheritance-rebuild/7f66872/syntax.log)は有効 32 例と
  拒否 64 例。拒否のうち 40 例で gql.flag の両形式が 42601、gql.request は 42000。
  診断の違いは要審査。GB03、GQ13 等の任意機能を最低適合の合格数に加えていない。
- [継承の標本](test/conformance/site-defaults.csv)に 281→788、282→284、129→483、129→786、
  130→788 を追加した。§4.8.1 D3・D4 は他の構文が残り部分判定。
  §14.10 SR4(c) の非 DISTINCT 相関時の固定名と §16.17 SR5 の書換え経路も保留。
  次は RETURN 項目の別名と識別子の関係を §14.11 SR8～10 と照合する。

### 検証後の整理

- 検証先は `.local-work/p0/p1-sort-inheritance-rebuild`。PG19 の追加試験で前回の停止済み
  コンテナと名前が重複した。マウント元を確認して古いコンテナを削除し、
  [未実行分](.local-work/p0/p1-sort-inheritance-rebuild/continue19.sh)は名前を自動生成して実行した。
  初回の起動失敗は試験結果に算入しない。旧版の比較には
  [当時の検証記録にあるモジュールの指紋](.local-work/p0/p1-sort-inheritance-rebuild/historical.log)を用いた。
- 以降も候補ごとに、全試験終了後に[終了処理](.local-work/p0/p1-sort-inheritance-rebuild/finish.sh)で
  照合、[整理](.local-work/p0/p1-sort-inheritance-rebuild/retain.py)、[再照合](.local-work/p0/p1-sort-inheritance-rebuild/audit-retained.py)
  を順番に行う。次回は新しい検証先に手順を複製し、候補と比較元、判定の想定差分を更新する。
  ログと規則台帳、検証スクリプト、入力と生成物の指紋は残す。
- [削除記録](.local-work/p0/p1-sort-inheritance-rebuild/7f66872/cleanup.json)は
  Git と一致した展開先 702 ファイル、アーカイブとパッケージ 9 点、計 398.3 MiB。
  `bash .local-work/p0/p1-sort-inheritance-rebuild/finish.sh` の再実行は保存済みの資料だけを照合する。
  削除前の指紋一覧は再構成できるが、バイナリを再検査する場合は再ビルドが必要。
- [中断時の展開先](.local-work/p0/p1-sort-inheritance/7f66872/interrupted-cleanup.json)も Git と照合して整理した。
  試行時の 2 つのアーカイブでは候補と異なる各 5 ファイルを `draft-files.tar.gz` に保存し、
  復元できることを全ファイルで確認した。中断時のログは残している。

### 同一候補の検証

[照合記録](.local-work/p0/p1-sort-inheritance-rebuild/7f66872/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、配布モジュールを照合。
前回の[検証用コンテナの設定](.local-work/p0/p1-open-null-arithmetic/ee781df/tmpfs.diff)を継続し、
`/tmp` に tmpfs を使い、メモリ上限を 12g にした。製品の設定に変更はない。
静的検査 48 件。各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版のログから規則台帳 3,651 行を再計算。
[`18d6d5c` との差](.local-work/p0/p1-sort-inheritance-rebuild/7f66872/bookworm/delta.json)は
§4.8.1 D3・D4 の試験参照と判定根拠のみ。
[配布物での追加試験 各 85 本](.local-work/p0/p1-sort-inheritance-rebuild/7f66872/verify-aux.log)のログと配布物の指紋も照合。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-sort-inheritance-rebuild/7f66872/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-sort-inheritance-rebuild/7f66872/routes.log)は
標本 100、明示指定 27、要審査 680。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-sort-inheritance-rebuild/7f66872/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

- ソースアーカイブ `37a4446cca4de21ff1e0a63e76315248e0b79ed568e996f484ac11f71f86e5d5`
- 実行入力 `898ce7ac6caf0135577d7a669c88da3532518c171fff052600b0a266dad5c281`
- 台帳入力 `2d46d20e4a2a492e58aeb96353f8d0857e859bf24d21e04accee2c57004a9738`
- 4 構成共通の規則台帳 `93cdb4d392cfaa8608dd6ca813b1347da7d1e259dd0d53af8fd2d6b672e14eea`
- [証拠一覧](.local-work/p0/p1-sort-inheritance-rebuild/evidence.sha256) `c5597cd6452751f939149340eb28c53489c4d8dca6d9945c0426606084f3ae0e`


<a id="p1-packed-order-input"></a>
## P1　連続する ORDER BY と次の MATCH の入力（2026-12-26 JST）

`codex/p1-plan-470e17a` の `bc92559` から継続。ローカル main は `470e17a`。
検証候補は `18d6d5c7cf81dac9d013a0951239bc920ddfbf82`（tree `53872958516338e41748b4b8d10973d35916366a`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)は文書を含む作業ブランチの先端にある。
[`048ec7e` からの判定差](.local-work/p0/p1-packed-order-input/18d6d5c/compare.log)は
`870acb1` で確認した §14.11 GR4 のみ。今回の新規合格は 0 件。件数は各版ごとに示す。

### C19・C5　§14.9 SR4～6・§16.17 SR5(c–e)

- §14.3 SR3～5、§16.3 GR3・4・7 と §16.16 SR3 を照合。MATCH の直後は未整列表で、
  同じ表を続けて整列するときは先の ORDER BY の出力が次の入力になる。途中に MATCH があれば
  同じ列構成でも未整列に戻る。キーはその時点の列で補正したレコードと実体単位表を受け取る。
  OPTIONAL MATCH による NULL 拡張後に n だけを必須のパターンで再指定しても e は NULL 許容のまま。
  同順位の行順（US006）は仮定しない。
- 多段の MATCH をまとめた場合、[プランナ](src/query/plan.c)が参照型の復元に用いていた
  `gql_linear_prefix` はその MATCH に続く全ページを含み、最初の ORDER BY の手前でも
  整列済みになっていた。従来そこから使っていたのは列情報のみで、返す行順の不具合は確認していない。
  `gql_match_page_sites` は MATCH 直後から対象の手前までを進め、通常経路と共通の処理で
  キーの入力を求める。同じ MATCH 内の参照型には一時レコードを共有し、解決後に解放する。
- [型検査](test/types.c)は保持した入力と、必要時に復元する入力をそれぞれ規格からの期待と照合。
  [回帰](test/sql/query_minimum.sql)で匿名の CASE と EXISTS を入れ替え、短い入力と
  128・129 位置、連続と別 MATCH、3 行と 0 行を組み合わせた。PG18 の
  [負の対照](.local-work/p0/p1-packed-order-input/mutated64/mutation.diff)で復元開始位置だけを
  戻すと [ordered の検査が失敗](.local-work/p0/p1-packed-order-input/mutated64/reg64.log)した。
  これは変異試験で、旧版の配布物単体が回帰に失敗したという意味ではない。
- [実行結果](.local-work/p0/p1-packed-order-input/18d6d5c/prefix.log)で、後で定義する名前の
  先行参照（42000）と実行時に到達したゼロ除算（22012）を区別した。幅 127～130 の
  匿名パターン 640 例では成功 352、42000 が 192、22012 が 96。相関・NULL 拡張を含む
  別の 1,440 例では成功 1,128、22012 が 312。任意機能の例は最低適合の合格数に含めない。
- [別途の照合](.local-work/p0/p1-packed-order-input/18d6d5c/packed.log)で、直接参照・CASE・
  COALESCE・NULLIF・MIN・MAX 等を組み合わせた 1,152 例の各 14 キーについて、
  方向、宣言型、入力、行数とフラグを確認した。方向の省略・長短表記・コメント付き区切りの
  [96 例](.local-work/p0/p1-packed-order-input/directions64.sql)も通過。旧版との長さ式の照合では
  [検査式の位置](.local-work/p0/p1-packed-order-input/alias63.py)を各ソースで確認して行番号の差を除いた。
- [終端の再検証](.local-work/p0/p1-packed-order-input/18d6d5c/terminal.log)は通常・DISTINCT、
  空入力を含む `correlated_order` 1,152 例。公開別名の逆方向の再指定や `RETURN *` の展開後も、
  短縮前の 136,320 指定について列番号、方向、宣言型と入力を確認した。方向、NULL 許容性、
  フィールドを変えた負の対照は各 8 件を検出した。
- §16.17 SR5 は式の書換え経路が残り部分判定。§14.10 SR4(c) の非 DISTINCT 相関時の固定名も保留。
  次は §4.8.1 による方向指定とカンマの入力継承を審査する。方向を正しく解釈できることと、
  列で補正する前の入力を継承することを区別する。

### 同一候補の検証

[照合記録](.local-work/p0/p1-packed-order-input/18d6d5c/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、配布モジュールを照合。
前回の[検証用コンテナの設定](.local-work/p0/p1-open-null-arithmetic/ee781df/tmpfs.diff)を継続し、
`/tmp` に tmpfs を使い、メモリ上限を 12g にした。製品の設定に変更はない。
静的検査 48 件。各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版のログから規則台帳 3,651 行を再計算。
[`08ba7ca` との差](.local-work/p0/p1-packed-order-input/18d6d5c/bookworm/delta.json)は
§16.17 SR5 の判定根拠のみ。
[追加試験 78 本](.local-work/p0/p1-packed-order-input/18d6d5c/verify-aux.log)のログと配布物の指紋も照合。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-packed-order-input/18d6d5c/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-packed-order-input/18d6d5c/routes.log)は
標本 95、明示指定 27、要審査 685。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-packed-order-input/18d6d5c/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

- ソースアーカイブ `2364a4684900011a429b925da0f6801defc41acdc888cc73e5ed4deb8a633aff`
- 実行入力 `3e3c245ab02ba8429657c2d3773add1a0583ac048c22cd22b4fe314e59e25249`
- 台帳入力 `38f80d8068273af5ab2c3ad639ee152af8f34e50676f9f843c57c43e014ba75d`
- [証拠一覧](.local-work/p0/p1-packed-order-input/evidence.sha256) `ace1f560a56be95b3f00f2175760313e57046f16862b81a85ee404a7f96cc523`


<a id="p1-fixed-record-order"></a>
## P1　相関した終端 ORDER BY の各指定への入力（2026-12-26 JST）

`codex/p1-plan-470e17a` の `a29cd6c` から継続。ローカル main は `470e17a`。
検証候補は `08ba7ca6862a8ec6a1d6d6a7f49a60d7eeecc067`（tree `f33d43165f9192063ccdb0d8d79c7c5a06dbac1c`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)は文書を含む作業ブランチの先端にある。
[`048ec7e` 時点からの判定差](.local-work/p0/p1-fixed-record-order/08ba7ca/compare.log)は既に
`870acb1` で確認した §14.11 GR4 のみ。今回の新規合格は 0 件。例数は各版ごとで標本は合算しない。

### C19　§14.10 SR4(c)・§16.17 SR5

- §14.11 SR6・8 による星印の展開は入力表の列に限る。相関した子の `MATCH (p)-[a]->(z)` で
  p が外側の固定名なら `RETURN *` は a,z の順で辺とノード。`RETURN p AS a,a AS z` では
  同じ列名順で固定ノードと子の辺になる。親の p が非 NULL で子が OPTIONAL MATCH の場合、
  前者は 2 列とも NULL 許容、後者は z だけ NULL 許容。DISTINCT と空入力でも宣言は保持する。
- §16.17 SR5(b–e) と GR1(j) により方向の省略はその指定だけ ASC。同じ公開列の再指定は
  先の比較で同順位だった行を分けられない。`z DESC,a,a DESC` の列番号は上の 2 射影とも 2,1,1。
  [プランナ](src/query/plan.c)は物理整列のために最後の a を省く際に入力への参照も落としていた。
  [旧実装での再現](.local-work/p0/p1-fixed-record-order/before63/focus.log)は PG18 の製品ソースに
  強化した検査を組み合わせたもの。旧版の配布物単体による再現には数えない。
- 短縮前のリストを `GqlQuery.terminal_keys` に保持し、列番号を解決した各指定から同じ補正済み
  レコードと実体単位表を参照できるようにした。集約の補助列確定後の再設定にも使う。
  整列する SQL と行順は変えていない。[型検査](test/types.c)は通常・相関・共有 EXISTS で
  省略した指定も含めて照合する。[回帰](test/sql/query_minimum.sql)の `correlated_order` は
  3 キー 896 例と 522 キー 256 例で、全 136,320 指定の入力、型、方向、列番号と各親の EXISTS を検査。
- [両版での追加確認](.local-work/p0/p1-fixed-record-order/08ba7ca/terminal.log)では
  方向・NULL 許容性・列順を誤らせた各 8 例を検出。
  [511・512・513・1,664・1,701 キー](.local-work/p0/p1-fixed-record-order/boundary63.sql)各 48 例も一致。
  [通常の射影 576 例](.local-work/p0/p1-fixed-record-order/08ba7ca/layout.log)も再確認した。
  [相関した式 1,408 例](.local-work/p0/p1-fixed-record-order/choices63.sql)は行数と EXISTS が一致。
  元の宣言との比較では 1,264 例が一致し、ELSE 省略と NULLIF の 144 例は非 NULL の元の型との違いを検出。
  異なる 144 例の型全体はこの検査からは確定しない。
- [別名の診断](.local-work/p0/p1-fixed-record-order/08ba7ca/alias.log)は開放プロパティと
  MIN・MAX・COUNT など 3,072 例で各キーと引数の GA04 の位置を照合。
  [評価結果の対照](.local-work/p0/p1-fixed-record-order/08ba7ca/peer.log)では
  短いキー列と長いキー列を各 2,016 例、ゼロ除算を 1,248 例確認した。
  OFFSET と GROUP BY は任意機能の追加対照。過去の候補の結果は合格に加えない。

### 保留と次の検査

- §14.10 SR4(c) は通常の非集約 RETURN に入力レコード由来の補助列も加えると読める。
  一方、§4.8.1 と §14.11 SR13 では固定名を同じ表とレコードに重ねられない。Cor.1 による
  当該箇所の変更はない。§4.15.4 の補正後に p が一つあり、公開列の宣言と両立する範囲を検査した。
  [外側の p を直接指定する対照](.local-work/p0/p1-fixed-record-order/08ba7ca/fixed.log)は
  GA07・GQ16 を伴う。実装が返す 0A000・42000 から規格の解釈を確定せず、SR4 は部分を維持する。
- [中間の整列](.local-work/p0/p1-fixed-record-order/prefix63.sql)は各 128 例で親の有無と NULL 拡張、
  前後の MATCH で変わる型、キーの宣言と子の入力を確認。うち 64 例は複数の MATCH をまとめる計画。
  この経路は入力を必要時に再構成し、子を持たない各キーには入力全体を残さない。
  次はこの経路で §16.17 SR5(c–e) の入力を観測する。全接頭部のレコードを常駐させない。
  [数値 CASE を直接渡す場合の GV67](HANDOFF.md#p1-numeric-case-inputs)なども未解決。
- [文字列の長さの対照](.local-work/p0/p1-fixed-record-order/slices63.sql)も実施した。
  LEFT・RIGHT の入力キーと公開列はフラグなしの 180 例で一致。任意機能を伴う 60 例のうち
  36 例では長さが非 NULL になる式でも NULL 許容の宣言を観測した。空入力を含む。
  SIGN・ROUND の 24 例は 0A000 で除外し、§20.24 SR1 の合否は変更しない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-fixed-record-order/08ba7ca/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、配布モジュールを照合。
前回の[検証用コンテナの設定](.local-work/p0/p1-open-null-arithmetic/ee781df/tmpfs.diff)を継続し、
`/tmp` に tmpfs を使い、メモリ上限を 12g にした。製品の設定に変更はない。
静的検査 48 件。各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版のログから規則台帳 3,651 行を再計算。
[`bd4dae8` との差](.local-work/p0/p1-fixed-record-order/08ba7ca/bookworm/delta.json)は
§14.10 SR4・§16.17 SR5 の判定根拠のみ。
[追加試験 68 本](.local-work/p0/p1-fixed-record-order/08ba7ca/verify-aux.log)のログと配布物の指紋も照合。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-fixed-record-order/08ba7ca/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-fixed-record-order/08ba7ca/routes.log)は
標本 95、明示指定 27、要審査 685。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-fixed-record-order/08ba7ca/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。初回はマクロなしでサーバーヘッダーが見つからず、
ハーネス用の `-D__FRAMAC__` で再実行した。タグ・公開なし。ログはこの Mac の Git 管理外。

- ソースアーカイブ `9cdfb208b7774266c549249a2ebc8dfd24f611545de9c29f1f3542ff04ac2a25`
- 実行入力 `fb93c7d2ae7f6968e6c097bddbafc0a709369c1bd2e079676e1791b0fe9aa73a`
- 台帳入力 `7d153bf00a1c9a4d10a24a521f62e1e7f925d155e4163b8238e6b51c89c7220a`
- [証拠一覧](.local-work/p0/p1-fixed-record-order/evidence.sha256) `44527b1459179b4308a64cd585b394e995ec84b82b6bdd10ed7b2327162ed610`


<a id="p1-numeric-case-inputs"></a>
## P1　数値 CASE の比較と開放値の算術（2026-12-26 JST）

`codex/p1-plan-470e17a` の `f96929d` から継続。ローカル main は `470e17a`。
最終候補は `bd4dae8925f86d19ad24b56a8193872561abfdac`（tree `97d62f6aee454f6b9fa3fcdf14a724d373492369`）。
**P1 は未達**。文書を含む作業ブランチの先端から [完了計画](docs/p1_plan_ja.md)を参照。
[`048ec7e` 時点の候補から変わった必須規則の判定](.local-work/p0/p1-numeric-case-inputs/bd4dae8/compare.log)は
既に `870acb1` で確認した §14.11 GR4 のみ。今回の新規合格は 0 件。例数は各版ごとで、重なる標本は合算しない。

### C19　終端 ORDER BY の再検証

- [§14.10 SR4 と §16.17 SR5](HANDOFF.md#p1-terminal-key-orders)に従い、同じ列を逆方向に指定しても
  先の方向は変えない。省略時はそのキーだけ ASC。`MATCH (z)-[a]->()` の後に
  `ORDER BY z DESC,z ASC,a` を指定すると、
  `RETURN *` は a,z に展開し、列番号 2,2,1、NODE・NODE・EDGE。
  `RETURN z,a` は 1,1,2、`RETURN z AS a,a AS z` は 2,2,1、EDGE・EDGE・NODE。
- [通常・DISTINCT・空入力 104 例と末尾 12 例、方向違い 6 例](.local-work/p0/p1-numeric-case-inputs/bd4dae8/check-tail.log)、
  [名前付き MATCH の 576 例](.local-work/p0/p1-numeric-case-inputs/bd4dae8/layout.log)で
  列番号・方向・宣言型・行順を再検査。匿名 MATCH の 192 例でも、方向違いと列違いを各 576 例検出した。
  物理整列で省かれたキー固有の処理位置と、非 DISTINCT 相関の外側の固定名に関する §4.8.1 との整合は未確定。
- [相関の追加調査](.local-work/p0/p1-numeric-case-inputs/bd4dae8/fixed.log)では、[各版 180 例](.local-work/p0/p1-numeric-case-inputs/fixed62.sql)の結果が一致。
  フラグなしの 78 例は受理 48、固定名と公開名の衝突 24、星印展開後に未定義の v を参照した 6。
  後二者は 42000。GA07・GQ16 の対照 102 例は受理 6、42000 が 72、0A000 が 24。
  例えば子の `MATCH (p)-[a]->(z)` の p が外側の固定名で `ORDER BY p DESC,p ASC,a` の場合、
  通常の `RETURN *` は 0A000 で、`RETURN p AS v,a` は受理。DISTINCT ではどちらも 42000。
  §14.10 SR4(c) の補助列の構成と §4.8.1 の実行時の名前の排他性を分けて調べる。
  この調査は参照名・診断・親の行数・EXISTS が真の件数を観測し、キーの型までは検査していない。

### C25・C27　§20.7 SR5、§21.2 SR67(a)、§22.13 SR2、§22.19 SR4

- `bd4dae8` の [プランナ](src/query/plan.c)では、別の結果枝から数値型を確定できるとき、
  NULL だけを入力に取る演算も含めた CASE 全体の宣言から外側の比較 NULL の型を決める。
  `NULL=(CASE WHEN TRUE THEN NULL/NULL ELSE 1 END)` の比較側は尺度 1000、
  商二つの積なら 2000 の NULL 許容正確数。別の枝が 1e0 なら FLOAT64。
  NULLIF の比較側や単純 CASE のセレクターは結果枝に含めない。
- [回帰](test/sql/query_minimum.sql)の `numeric_choice_context` と
  `property_arithmetic_choices` の新しい検査はいずれも中間候補 `ee781df` で失敗し、最終候補で通過。
  [修正前](.local-work/p0/p1-open-null-arithmetic/ee781df/case.log)と
  [修正後](.local-work/p0/p1-numeric-case-inputs/bd4dae8/case.log)を照合し、
  二組の各 1,080 例で比較側の宣言欠落が 540 例と 756 例から各 0 例になった。
  公開型、行数、機能フラグは不変。後者のうち 108 例は数値の入力が確定せず 42000 で、受理例に含めない。
  比較の文脈から内部の算術入力の型を逆算する条件、実行時に演算を置き換える場合は未判定。

### C23・C30　開放値と NULL の算術

- `ee781df` で [解析](src/query/parse.c)とプランナが NULL だけの入力を区別する処理を共有。
  独立した開放値がある `COALESCE(n.x/NULL,NULL)` は GV65、
  `COALESCE(n.x,n.x/NULL)` は動的な宣言が異なるため GV67 も報告する。
  `bd4dae8` は数値 CASE を演算の入力にする場合も修正。これらの任意機能を必須規則の合格に加えない。
- `open_null_arithmetic` は固定の長い積についても、最後の除算で正確数の尺度が 1000 に戻り、
  その後 1.0 を掛けると 1001、尺度不明のプロパティなら 16383 になることを確認。
  [両版での再検証](.local-work/p0/p1-numeric-case-inputs/bd4dae8/open.log)では
  商の 70 例中 36 例の宣言を修正。境界の 210 例中 22 例は上限 54000 で除外。
  先に観測した GV67 の差は内側 432 例・外側 270 例とも解消。
- [追加調査](.local-work/p0/p1-numeric-case-inputs/bd4dae8/explore.log)で COALESCE と検索 CASE の
  270 組と入れ子の対照 540 例は公開型・比較側・行数が一致。
  別に [開放値の 126 例](.local-work/p0/p1-numeric-case-inputs/nested62.sql)では、
  `COALESCE(n.x,CASE WHEN TRUE THEN -NULL ELSE 1 END)` のように数値 CASE を直接渡すと
  二引数の gql.flag が GV67 を返さない。独立した型を持つ対照 108 例で、内側 66 例と外側 39 例に
  宣言に基づく予想との差が残る。両候補で同じ。二組は重複する。単独の型なし入力 18 例の解釈は保留。
  [明示 CAST と ABS の 9 例](.local-work/p0/p1-numeric-case-inputs/bd4dae8/extra-check.log)も未判定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-numeric-case-inputs/bd4dae8/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、配布モジュールを照合。
ホストの空き容量が少なかったため、両候補とも[検証用コンテナの設定](.local-work/p0/p1-open-null-arithmetic/ee781df/tmpfs.diff)を変更した。
`/tmp` に tmpfs を使い、メモリ上限を 4g から 12g に引き上げた。製品の設定に変更はない。
静的検査 48 件。各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版のログから規則台帳 3,651 行を再計算。
[`ee781df` との差](.local-work/p0/p1-numeric-case-inputs/bd4dae8/bookworm/delta.json)は
§20.7 SR5・§21.2 SR67・§22.13 SR2・§22.19 SR4 の根拠と試験参照のみ。
[中間候補の照合](.local-work/p0/p1-open-null-arithmetic/ee781df/integrity.log)でも
[3 規則の根拠と試験参照](.local-work/p0/p1-open-null-arithmetic/ee781df/bookworm/delta.json)だけが変わった。
[追加試験 59 本](.local-work/p0/p1-numeric-case-inputs/bd4dae8/verify-aux.log)のログと配布物の指紋も照合。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-numeric-case-inputs/bd4dae8/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-numeric-case-inputs/bd4dae8/routes.log)は
標本 95、明示指定 27、要審査 685。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-numeric-case-inputs/bd4dae8/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

- ソースアーカイブ `41958708efd5c8cb7d1c0c427a362031650d0b96780ad3e3e814bce488854663`
- 実行入力 `7164405a3beb1df00913df8ba1158ce912f64c3acb7029a8dbae6fd8f77fb20a`
- 台帳入力 `782203d3c54007cd4f941101d5a8a015a860d629cc6fa271d2b1e6fa64f02a72`
- [証拠一覧](.local-work/p0/p1-numeric-case-inputs/evidence.sha256) `5e047af0bf0881cb349a096f48f33c98057dc630a31e6b850f09f36da3e8a19c`


<a id="p1-terminal-key-orders"></a>
## P1 終端の両別名と正確数の比較（2026-12-26 JST）

`codex/p1-plan-470e17a` の `e7149b1` から継続。ローカル main は `470e17a`。
最終候補は `9519cbc8077a8b3051a04fcd0dd712f15e8f0dda`（tree `a217f6c9d591677cd4376cf14b765728c48ee16e`）。
**P1 は未達**。再開時は文書更新を含む作業ブランチの先端から [完了計画](docs/p1_plan_ja.md)を参照。
[`048ec7e` 時点の候補との比較](.local-work/p0/p1-terminal-key-orders/9519cbc/compare.log)では
必須規則の判定変更は既に `870acb1` で確認した §14.11 GR4 のみ。今回の新規合格は 0 件。
例数は各版ごと。異なる試験には同じ式が含まれるため合算しない。

### C19　§14.10 SR4・§16.17 SR5

- [公開別名の解決](HANDOFF.md#p1-terminal-aliases)は `048ec7e` 後の `f0ef264` と `32c1ca6` で修正済み。
  SR4(c) と §14.11 SR6 では、通常の非集約 RETURN が入力の補助名を参照でき、GROUP BY のない DISTINCT では公開名だけになる。
  SR5(b–e) と GR1 では、公開列で補正したレコードと実体単位表の上で各キーの宣言を調べる。
  省略時はそのキーだけ ASC。同じ値を逆向きに再指定しても先の指定は変わらない。
- `ORDER BY z DESC,z ASC,a` のとき、`RETURN *` は a,z の順で、列番号は 2,2,1、NODE・NODE・EDGE。
  `RETURN z,a` なら 1,1,2。`RETURN z AS a,a AS z` では 2,2,1、EDGE・EDGE・NODE。
  列番号は内部の検査。先頭を除く重複を省く [実装](src/query/plan.c)では、
  `z DESC,a,a DESC` で末尾を省いても、書かれた a の宣言型と個々の方向を確認する必要がある。
- [検査関数](test/types.c)が末尾の省略を `a,z DESC` で始まる場合だけ許していた。
  [両版の比較](.local-work/p0/p1-terminal-key-orders/9519cbc/layout.log)で、旧候補の各 576 例は
  行順が正しくても 168 例で型の検査まで到達しなかった。保持した第 2 キーと末尾の列番号を照合し、
  検査対象を両別名の全方向へ拡張。省かれたキーは保持した構文木と補正済みレコードで照合し、
  そのキー固有の処理位置については未判定。製品側の整列処理は変更していない。
- [回帰](test/sql/query_minimum.sql)には `z DESC,a,a DESC` と `a DESC,z,z DESC` を追加。
  [通常・DISTINCT・空入力 104 例、末尾 12 例、方向違い 6 例](.local-work/p0/p1-terminal-key-orders/9519cbc/check-tail.log)を確認。
  別に [名前付き MATCH](.local-work/p0/p1-terminal-key-orders/layout59.sql)は、
  2 名を両方使う 3 キーの 48 通り × 3 射影 × 通常・DISTINCT × 実体・空入力。
  576 例で宣言、列番号、方向、ID、行順、GA04 が一致。これは任意機能を使う対照。
  [匿名 MATCH](.local-work/p0/p1-terminal-key-orders/anon60.sql)の `RETURN 1 AS z,1/NULL AS a` は
  192 例で機能フラグなし。誤った方向と列名を各 576 例検出。初回の検査 SQL の変数名衝突は集計から除外。
  非 DISTINCT 相関の外側の固定名などが残るため両規則は部分判定。

### C25・C27　§20.21 SR1–3、§21.2 SR67 と §22.13

- `1186d28` の [プランナ](src/query/plan.c)では、独立した正確数の入力があり、
  未確定の入力が NULL だけの算術に対して、受理済みの結果宣言を外側の比較に使う。
  開放値だけでは正確数に絞らず、比較から算術入力の型を逆算しない。
  `NULL=(NULLIF(NULL,1e0)+1)` は外が尺度 0、内が FLOAT64。
  `NULL=(1.00*NULLIF(NULL,1.000))` は外が尺度 2、内が 3。比較にだけ現れる型は積に加えない。
- [旧版からの変化](.local-work/p0/p1-terminal-key-orders/9519cbc/extra-check.log)では
  `10e2645` の両版で失敗する新旧 3 本を確認。初回の全体試験で検出した
  [CASE 加算の旧期待](.local-work/p0/p1-exact-null-peer/trial59/focus.log)も更新した。
  [型照合](.local-work/p0/p1-terminal-key-orders/9519cbc/minimal.log)で単位表・匿名 MATCH・空入力の
  336 例と、比較の両順、単純 CASE、NULLIF の両順の 1,680 例を再確認。
  各版で欠けていた 720 例に正確数の宣言が付き、値と両 API の診断は同一。
  `exact_arithmetic_context` は圧縮境界 254～256、宣言が異なる複数の WHEN、型付き NULL も検査。
  内側の裸の入力の型、実行時に演算が変わる場合などは未確定。

### 次は C23・C30　開放値の算術と GV67

- [追加調査](.local-work/p0/p1-terminal-key-orders/9519cbc/space.log)の [768 例](.local-work/p0/p1-terminal-key-orders/space60.sql)では、
  `n.x` と裸、括弧、符号、NULLIF、COALESCE、単純・検索 CASE の未型付け NULL を演算した場合に
  内側の GV67 が 432 例で欠け、外側の型と診断に 270 例の差がある。両者は重複する。
  型付き CAST と独立した数値を含む 336 例は一致。空白なしの `n.x--NULL` の構文エラー 6 例は別扱い。
- [構文解析](src/query/parse.c)の `flag_arithmetic_inputs` が型のない入力で止まる箇所を、
  `gql_open_arithmetic_type`、§20.7 SR5、§20.21、§22.18 SR2・7–9 と照合する。
  `n.x/NULL` と `n.x/(1+NULL)` の単独宣言、COALESCE 内、外側の CASE で、
  IV011 と尺度 1000 を区別する。動的な共用型の対照を必須規則の合格に加算しない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-terminal-key-orders/9519cbc/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、配布モジュールを照合。
静的検査 48 件。各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版のログから規則台帳 3,651 行を再計算。
[`1186d28` との差](.local-work/p0/p1-terminal-key-orders/9519cbc/bookworm/delta.json)は
§14.10 SR4・§16.17 SR5 の根拠のみ。
[中間候補の照合](.local-work/p0/p1-exact-null-peer/1186d28/integrity.log)でも
[4 規則の根拠と試験参照](.local-work/p0/p1-exact-null-peer/1186d28/bookworm/delta.json)だけが変わった。
[追加試験 46 本](.local-work/p0/p1-terminal-key-orders/9519cbc/verify-aux.log)のログと配布物の指紋も照合。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-terminal-key-orders/9519cbc/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-terminal-key-orders/9519cbc/routes.log)は
標本 95、明示指定 27、要審査 685。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-terminal-key-orders/9519cbc/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

- ソースアーカイブ `2ac620d097b6ba57e025cf8ca7a7099f7ababd095a124477d99e0b9e130acaed`
- 実行入力 `395f098d8af3683f60097e724dbaa1664084ffe70c1f01ebf00e0963c3ada2dd`
- 台帳入力 `f4d77c5fb36e079471872ce9ea68d5716ece8c5ffb0e558b5b6f8e46b78015fd`
- [証拠一覧](.local-work/p0/p1-terminal-key-orders/evidence.sha256) `32b2f14299f3c8eb8302b600dbd515e9472c9c00b795fd288ae728afa87b4d0f`


<a id="p1-nested-arithmetic"></a>
## P1 算術を含む CASE の宣言型と GV67（2026-12-26 JST）

`codex/p1-plan-470e17a` の `b957552` から継続。ローカル main は `470e17a`。
検証候補は `10e26454c393659c563fe5f96a95760ad29a1a91`（tree `67a6c5ef7e7598d14464bc2107e1741e7fe37492`）。
**P1 は未達**。再開時は文書更新を含む作業ブランチの先端から [完了計画](docs/p1_plan_ja.md)を参照。
例数は各版ごとで、重複する調査を合算しない。

### C23・C25・C30　§20.7 SR5、§20.21 SR1–2、§22.18 SR2

- [診断](src/query/parse.c)と[プランナ](src/query/plan.c)で算術結果の宣言を照合。
  `1+NULL` の結果を pggql は尺度 0、`1/NULL` は ID067 の尺度 1000 として受理する。
  診断ではこの結果を使う。比較の文脈型や算術の入力自体を決定する条件は変えていない。
  §21.2 SR67 の一般則は部分判定。符号、選択式、圧縮した演算列も検査する。
- 開放プロパティの算術を入れ子にすると、開いた ANY によって他の枝の正確数型まで失われた。
  単独射影と同じ数値候補を使い、§22.18 SR7–9 に沿って正規化した子の型を比較する。
  `COALESCE(n.x,n.x+0)` は IV011 に戻り、`COALESCE(n.x,n.x/1)` は尺度 1000 を追加する。
  いずれも `COALESCE(n.x,1)` とは異なるので、外側の CASE で GV65 と GV67 が必要。
  IV011 と GV67 の例は動的な型の対照。任意機能の実績を必須規則の合格に加算しない。
- [回帰](test/sql/query_minimum.sql) `property_arithmetic_choices` は単純・検索 CASE で
  28 式を実体行、NULL 補完、空入力の各条件で検査。初期グラフなし、閉鎖グラフ、
  旧 JSONB 形式と照合。別に算術だけが動的な 6 例で BOOL・STRING の混入を検出する。
  [型観測](test/types.c)で一つの共用型の中にある二つの尺度を個別に検査する。
- 途中の PG18 試作で [商の診断](.local-work/p0/p1-nested-arithmetic/trial58d/focus.log)と
  [符号付き選択式](.local-work/p0/p1-nested-arithmetic/trial58e/focus.log)が失敗した。
  動的な商と NULL または同じ型の商の組合せは GV65 のみ。異なる動的型なら GV67 も必要。
  `signed_open_choices` では符号の前後、入力 ORDER BY と公開列で、尺度 1000 と 2000、
  または 1000 と 16383 が FLOAT64 とともに残ることを確認。値と宣言を別々に検査した。
- [配布物での比較](.local-work/p0/p1-nested-arithmetic/10e2645/extra-check.log)では
  旧候補の両版で再現した 4 本が新候補で通過。前回の 768 例中、外側の GV67 の差 264 例を解消し、
  内側と外側の宣言・診断位置を全件照合。尺度 0 と 1000 の共存は 48 例。
  [順序を変えた 378 例](.local-work/p0/p1-nested-arithmetic/10e2645/next.log)でも混合 36 例を確認。
  長式と入れ子は受理 468 例で一致。54000 の 12 例は型の成功例に含めない。
  [終端 ORDER BY](.local-work/p0/p1-nested-arithmetic/10e2645/check-tail.log)の通常・DISTINCT・
  空入力 64 例、末尾 12 例と方向違い 6 例も再確認。§14.10 SR4、§16.17 SR5 は部分のまま。

### 次は C25・C27　正確数の算術と比較の文脈

- [単位表、匿名 MATCH、空入力](.local-work/p0/p1-nested-arithmetic/10e2645/minimal.log)を使い
  336 例を旧・新両版で照合。初回の min58 は単位表にも入力キーを要求したため除外し、
  [plain58](.local-work/p0/p1-nested-arithmetic/plain58.sql)は単位表の公開型を独立に検査。
  `1+NULL` 等の正確数 144 例は公開型があっても、`NULL = (1+NULL)` の左辺に型記録なし。
  FLOAT64 の 168 例と型付きの正確数 24 例は記録あり。
- [比較の両順、単純 CASE、NULLIF の両順](.local-work/p0/p1-nested-arithmetic/cmp58.sql)では
  各形式で同じ内訳。全 1,680 例中、両 API で機能フラグなしが 1,440 例。
  記録のない 720 例は旧候補でも同じ。§20.21 SR1–3、§21.2 SR67、§22.13 と
  `approximate_context` の `NULL=(NULLIF(NULL,1e0)+1)` を照合する。
  演算結果が外側の比較に型を与える条件と、内側の未型付け NULL に尺度を決められる条件を分ける。
- 別に [プロパティを直接使う 720 例](.local-work/p0/p1-nested-arithmetic/num58.sql)は 672 例を受理。
  初回の dyn58 の FLOAT 基底名を訂正して照合。裸・括弧付き NULL、NULLIF、COALESCE だけを
  `n.x` と演算すると内側 240 例、外側 150 例で GV67 と型の関係が要調査。両者は重複する。
  `CASE WHEN TRUE THEN NULL END` を含む 48 例は 42601。GF01 や CAST の追加対照も残る。

### 同一候補の検証

[照合記録](.local-work/p0/p1-nested-arithmetic/10e2645/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、配布モジュールを照合。
静的検査 48 件。各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版のログから規則台帳 3,651 行を再計算。
[`a7c336e` との差](.local-work/p0/p1-nested-arithmetic/10e2645/bookworm/delta.json)は
§20.7 SR5、§20.21 SR1・SR2、§22.18 SR2 の根拠と試験参照のみ。
[追加試験 40 本](.local-work/p0/p1-nested-arithmetic/10e2645/verify-aux.log)のログと配布物の指紋も照合。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-nested-arithmetic/10e2645/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-nested-arithmetic/10e2645/routes.log)は
標本 95、明示指定 27、要審査 685。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-nested-arithmetic/10e2645/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

- ソースアーカイブ `f46961a8ee5854f03c58d82f602d31df05711471ff95335a25b4b461ff361e00`
- 実行入力 `73753a454809054d191a12173cd415cb83410f0567613328f82fe8e051c23648`
- 台帳入力 `b35bc4d9786500e73c947fadc7eeeda3df67f9533519ffaaa661c7b16a0c5eb9`
- [証拠一覧](.local-work/p0/p1-nested-arithmetic/evidence.sha256) `8cba8ba8ece15c9d8bb46628db23649ed41cea16691b686dd857228bc3b7b54a`


<a id="p1-extremum-default"></a>
## P1 未型付け NULL を引数とする MIN・MAX の比較（2026-12-26 JST）

`codex/p1-plan-470e17a` の `e4c3830` から継続。ローカル main は `470e17a`。
検証候補は `a7c336ed7466c3199f05fee722d4da599d99f4c7`（tree `f5714d1fa72cd178c1e2772825644f77760126e7`）。
**P1 は未達**。再開時は文書更新を含む作業ブランチ先端から [完了計画](docs/p1_plan_ja.md)を参照。
以下の例数は各版ごと。回帰と調査には重なりがある。

### C24・C27　極値の入力と比較相手の宣言

- §20.9 SR5(a)・SR6・SR8(b)(c)、§22.14、§21.2 SR67 を照合。
  `NULL = MIN(NULL)` では比較の両側に具体的な宣言がない。IA014、§4.12.6 と本プロファイルの
  ID085 により引数は NULL 許容 BOOL、極値はその宣言を引き継ぎ、比較相手にも BOOL が必要になる。
  [プランナ](src/query/plan.c)では裸・括弧付き NULL と全結果が未型付けの選択式を区別して調べ、
  NULLIF の比較相手を結果の型に含めない。JSONB だけを根拠に既定化しない。
- Cor.1 適用後の §20.7 SR2 に従い、単純 CASE は比較する全 WHEN を調べてから宣言を記録する。
  具体型・符号・文字列制約と極値が共存する場合の逆向きの伝播は保留。
  [回帰](test/sql/query_minimum.sql) `extremum_null_comparisons` の 576 例は
  [観測関数](test/types.c)で引数、既定化、極値、直接比較する NULL の宣言を検査。
  別に 32 例で過剰な推論を監視。RETURN・入力 ORDER BY の既存検査も更新した。
- [旧配布物と新配布物の比較](.local-work/p0/p1-extremum-default/a7c336e/extra-check.log)。
  3 回帰とも両版の旧配布物で失敗し、新配布物で通過。前回の 896 例で記録のなかった 448 例は
  BOOL になり、UNKNOWN・CAST などの 448 例は不変。値、機能診断、
  [01G11 の 784 件](.local-work/p0/p1-extremum-default/a7c336e/check-warnings.log)を確認。
  `MIN(DISTINCT …)` と `MAX(DISTINCT …)` でも同じ 896 例が一致した。
- [混在 2,496 例](.local-work/p0/p1-extremum-default/a7c336e/mixed.log)では 192 例で型の記録だけが変化。
  2,088 例を受理、408 例は 42000。このうち比較型の不一致 320 例で両 API が GA04 を報告した。
  異なる型が同一式に現れる 16 例は単一の期待型で検査できず、型の合格には含めない。

### C19　終端 ORDER BY の再検証

- [公開別名の修正](HANDOFF.md#p1-terminal-aliases)を維持。
  §14.10 SR4(c) では展開後の公開名を参照し、§16.17 SR5 と GR1 では方向の省略をキーごとに扱う。
  `MATCH (z)-[a]->() RETURN * ORDER BY z DESC,z ASC,a` の公開順は a,z。キーは列番号 2,2,1、
  NODE・NODE・EDGE、方向は降順・昇順・昇順。逆方向の再指定は先の順序を変えない。
  明示の `RETURN z,a` は列番号 1,1,2。別名を交換した `RETURN z AS a,a AS z` は
  2,2,1 で EDGE・EDGE・NODE となる。列番号は実装上の検査。
  [通常・DISTINCT と空入力 64 例、末尾 12 例](.local-work/p0/p1-extremum-default/a7c336e/check-tail.log)を確認。
  方向を誤らせた 6 例を検出した。[追加 48 例](.local-work/p0/p1-extremum-default/rows57.sql)でも
  複数辺と重複を含む行の順序と ID、列型、件数を確認。名前付き MATCH は GA04 の対照。
  非 DISTINCT 相関の外側の固定名、別形式の省略キーなどが残り、§14.10 SR4、§16.17 SR5 は部分。

### 次は C23・C30　入れ子の算術と GV67

- [両版の調査](.local-work/p0/p1-extremum-default/a7c336e/next.log)で、開放グラフの
  `CASE WHEN TRUE THEN n.x ELSE COALESCE(n.x,1+NULL) END` は ELSE が
  IV011 と DECIMAL(131072,0) の共用型だが外側に GV67 が出ない。
  [算術 768 例](.local-work/p0/p1-extremum-default/outer57.sql)で、子の宣言が異なるかどうかと
  外側の GV67 が一致しないのは NULL 算術 120 例とプロパティ算術 144 例。
  これは要調査の件数。尺度 0 と 1000 が共存し得る 30 例は観測関数の拡張も必要。
- [順序を変えた 378 例](.local-work/p0/p1-extremum-default/perm57.sql)では
  `COALESCE(n.x,1)` と `COALESCE(n.x,n.x+0)` の組合せは外側が IV011、
  0 を 1e0 に変えると IV011 と DECIMAL(131072,0) の共用型。両方とも外側の GV67 なし。
  §20.7 SR5、§20.21、§21.2 SR67 と §22.18 に従い、宣言を先に確定し、
  `flag_property_choice` と `gql_flag_numeric_type` で参照できる型を照合する。
  GF01 の対照は別扱い。これらの調査で規則を昇格しない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-extremum-default/a7c336e/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、配布モジュールを照合。
静的検査 48 件。各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版のログから規則台帳 3,651 行を再計算。
[`03419a9` との差](.local-work/p0/p1-extremum-default/a7c336e/bookworm/delta.json)は
§16.17 SR5、§20.7 SR2、§20.9 SR6・SR8、§21.2 SR67 の根拠と試験参照のみ。
[追加試験 28 本](.local-work/p0/p1-extremum-default/a7c336e/verify-aux.log)のログと配布物の指紋も照合。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-extremum-default/a7c336e/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-extremum-default/a7c336e/routes.log)は
標本 95、明示指定 27、要審査 685。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-extremum-default/a7c336e/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

- ソースアーカイブ `7bb8c300647cb83f1753182ca6a943bf0ba7c9609614e84f598603adbe990b14`
- 実行入力 `0396e8ce28586adec4e82f752e7576b448126d20ecc26707b6a2d46c1727bb6c`
- 台帳入力 `1d554cf7952526fbc393729777f6658d8d200778963df5c470e217f3570eccf4`
- [証拠一覧](.local-work/p0/p1-extremum-default/evidence.sha256) `165c2de9c735f1606bb9dd5b28691669eaf5dd6d71323e5d245a954646a1068a`


<a id="p1-null-choice-context"></a>
## P1 全結果が未型付け NULL の比較と COUNT（2026-12-26 JST）

`codex/p1-plan-470e17a` の `f01c63b` から継続。ローカル main は `470e17a`。
検証候補は `03419a99e500f9395c51d99473ee95cebcf0ddb4`（tree `508f05501427930c820bae98ec7d2d4ec72d02d1`）。
**P1 は未達**。再開時は文書更新を含む作業ブランチの先端から [完了計画](docs/p1_plan_ja.md)を参照。
以下の例数は各版ごと。調査の対照には回帰と同じ式もあり、例数の合計を規則数に換算しない。

### C27・C23　§21.2 SR67 と Cor.1 適用後の §20.7

- §21.2 SR67(a) で一意な文脈型を NULL 許容にする。型を決められず (b) で受理する場合は
  IA014、§4.12.6 と本プロファイルの ID085 に従い、NULL 許容 BOOL を使う。
  `NULL = NULLIF(NULL,1e0)` の FLOAT64 は内側の比較の宣言。
  §20.7 SR1(b) の暗黙の ELSE には 1e0 が現れないので、外側の左辺には BOOL を記録した。
  [プランナ](src/query/plan.c)は直接比較または NULLIF の比較で相手が全結果未型付けと
  確認できたときだけ既定化する。一般の未解決式、符号や算術の入力には広げない。
- `CASE COALESCE(NULL,NULL) WHEN = NULL THEN TRUE WHEN 1 THEN TRUE ELSE FALSE END`
  の最初の WHEN の NULL は、全 WHEN の照合後に DECIMAL(131072,0) を得る。
  順序を交換しても同じ。異なる宣言の競合、文字列制約しかない場合、全出現への伝播は保留。
  [回帰](test/sql/query_minimum.sql)では NULLIF、単純 CASE、WHERE、入力 ORDER BY を対照とした。
  型の記録なしを期待していた 3 例も修正した。
- [両版の配布物による再現と修正確認](.local-work/p0/p1-null-choice-context/03419a9/extra-check.log)。
  前回の 105 例が BOOL となり、別の枝が型を決める 525 例は不変。
  924 例中 147 例、別の 420 例中 336 例で比較用の型の記録だけが変わった。
  42000・42601 の対照は受理した式に数えない。6 比較演算子の両順、RETURN・WHERE、
  実体行・空入力の [336 例](.local-work/p0/p1-null-choice-context/ops55.sql)も通過。

### C24　§20.9 SR6 の引数と結果の宣言

- `COUNT(COALESCE(NULLIF(NULL,1),NULL))` の結果値は変更前も 0 だったが、引数の
  BOOL 宣言が失われていた。比較の型を除外して結果だけを調べ、引数の既定型と
  COUNT の NULL 不可 INT64 を分けた。[観測](test/types.c)は論理型、既定化の有無、
  SQL キャリアをそれぞれ検査する。
- [入れ子 600 例](.local-work/p0/p1-null-choice-context/count55.sql)のうち旧配布物では 336 例が
  引数検査に失敗。PG18 の旧プランナに分離した観測を加え、同じ 336 例と
  [直接の NULLIF 60 例](.local-work/p0/p1-null-choice-context/flat55.sql)で BOOL 宣言の欠落を確認。
  最終候補の両版で 660 例が通過。単位表、2 行、空入力、NULL 補完で各行の値と
  [01G11 の回数](.local-work/p0/p1-null-choice-context/03419a9/check-warnings.log)も照合した。
- 中間候補 [5a145de は不合格](.local-work/p0/p1-null-choice-context/preceding.log)。
  `(NULL) = NULLIF((NULL),$p)` に対する旧テストが外側の型の記録なしを要求していた。
  `03419a9` はこのテストだけを直し、NODE・EDGE の内側と BOOL の外側を別々に検査。
  型情報のないパラメーターを含む式は未解決のまま。すべての構成を再実行した。

### 次は C24・C27 の極値と比較

- [配布物での追加調査](.local-work/p0/p1-null-choice-context/extpeer56.sql)で
  `RETURN NULL = MIN(NULL) AS v` と逆順、MAX、単純 CASE、入力 ORDER BY など
  896 例を実行した。全結果が未型付け NULL の 448 例には比較側の型の記録がなく、
  UNKNOWN・CAST・型のある結果枝などの 448 例には宣言が残る。各版 784 件の
  NULL 除去警告は到達行数と一致。直接の集約・整列 672 例とは区別する。
- [別ビルドの観測](.local-work/p0/p1-null-choice-context/03419a9/observer.log)は合格に算入しない。
  両版の直接比較 128 例で、引数の論理型が内部の `GQL_TYPED_NULL`、集約の型照会が ANY、
  相手に記録なし。単位入力として型を照会しても同じ。型付き対照 128 例では 3 者の型族が一致。
  通常の値式で NULLIF に縦集約を直接含めた 256 例は 42000。比較の成功例に含めない。
  §20.9 SR8(c) と §21.2 SR67 を照合し、結果への既定化に先立って引数がいつ宣言を得るかを調べる。
  同一の候補で型・値・警告を再検証する。C23・C30 の `1+NULL` と `n.x+0` も残る。
- [終端 ORDER BY](.local-work/p0/p1-null-choice-context/03419a9/check-tail.log)は
  通常・DISTINCT と空入力を含む 64 例と末尾 12 例が通過し、方向違い 6 例を検出した。
  §14.10 SR4 と §16.17 SR5 は部分のまま。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null-choice-context/03419a9/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、配布モジュールを照合。
静的検査 48 件。各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版のログから規則台帳 3,651 行を再計算。
[`bd365c6` との差](.local-work/p0/p1-null-choice-context/03419a9/bookworm/delta.json)は
§20.7 SR1・SR2、§20.9 SR6、§21.2 SR67 の根拠と試験参照のみ。
[追加試験 19 本](.local-work/p0/p1-null-choice-context/03419a9/verify-aux.log)のログと配布物の指紋も照合。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-null-choice-context/03419a9/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-null-choice-context/03419a9/routes.log)は
標本 95、明示指定 27、要審査 685。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null-choice-context/03419a9/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

- ソースアーカイブ `217b992e59b8590f28822bf1578f6d605db66dc45298b81741eca25528b4d7b8`
- 実行入力 `7d3718d9d05f9c3af9d54631679b602ca067945ac5ccb085bd7f42ca4f44267c`
- 台帳入力 `98ecdba15207ca2b848d4fc9b40a7e2ef232bc8c7b28f746067c374ff352066c`
- [証拠 219 件の一覧](.local-work/p0/p1-null-choice-context/evidence.sha256) `4ce449ca636a098a2858017c810199532519b08b4a4a209ed3f0132b33342f46`


<a id="p1-computed-iv011"></a>
## P1 計算式と未型付けの NULL を含む条件式（2026-12-26 JST）

`codex/p1-plan-470e17a` の `b907448` から継続。ローカル main は `470e17a`。
最終検証候補は `bd365c6becc203bc732fe642850e916c42f94ee8`（tree `3df662f28df990b3ad108f936c2604773624b1bf`）。
**P1 は未達**。再開時は文書更新を含むブランチ先端から [完了計画](docs/p1_plan_ja.md)を参照。
以下の例数は PostgreSQL の各版ごと。追加の比較試験には回帰と同じ式も含む。

### C23・C25・C30　計算式を含む結果の宣言

- `84476d1` は [フラグの判定](src/query/parse.c)に [プランナ](src/query/plan.c)の
  比較相手の型を確定する処理を使う。§20.7 SR1・SR5 と §20.21 SR1・SR2、
  §22.18 SR2・SR7～9、§22.19 SR4 を照合した。整列用の数値分類だけから尺度や
  FLOAT64 を決めない。BOOL と STRING は IV011 に既に含まれる。
- [前回の 180 例](.local-work/p0/p1-null-choice-flags/bd365c6/follow52.log)で
  `1` と同じ宣言になる二重負号・和・積・COALESCE・NULLIF・CASE の
  計 72 例に外側の GV67 を追加した。宣言・値のバイト列・既存の診断位置は変わらない。
  42000 の 12 例は合格に含めない。[尺度の観測](test/types.c)で積の尺度が
  16,382・16,383・16,384 のうち中央だけが IV011 内の正確数と同じになること、
  除算を含む反復式で尺度 1000 と 1001 が区別できることを検査した。
- [中間候補の照合](.local-work/p0/p1-computed-iv011/84476d1/integrity.log)。
  [証拠 214 件](.local-work/p0/p1-computed-iv011/evidence.sha256)の一覧
  `dda620014501928d0119036a7617744b46d71cfd04234f8edfdcd3ab7e3f4e10`。

### C23・C27　比較に使う NULL の型

- `cd61429` は [結果だけをたどる判定](src/query/plan.c)を参照型と共有。
  §20.7 SR1(b) で `NULLIF(NULL,1e0)` の暗黙比較に使う 1e0 は、暗黙の ELSE には現れない。
  `NULL = (COALESCE(NULLIF(NULL,1e0),1)+1)` では、COALESCE のもう一方の引数から
  和の型が決まり、等号の左の NULL に NULL 許容の DECIMAL(131072,0) を記録する。
  他の結果式に型の根拠がある場合に限る。算術の入力がすべて未型付けの場合は別に扱う。
- [変更前後の比較](.local-work/p0/p1-choice-null-peers/cd61429/extra-check.log)。
  直接比較の両順、単純 CASE と NULLIF の計 756 例中、内側に NULLIF を含む 108 例と
  結果がすべて NULL の CASE・COALESCE を算術に使う 216 例に型が記録された。
  選択値・行数・機能フラグは不変。外側の NULLIF を単独で調べ、内側の比較との重複計数を避けた。
  同じ 756 例の機能フラグは空。別の 7 種の宣言 336 例では 160 例、
  [反復式 360 例](.local-work/p0/p1-choice-null-peers/cd61429/follow53.log)では 216 例に
  比較側の型を確認。`NULL = (NULL)` は ID085 の BOOL、`NULL = (NULL+NULL)` は 42000。
  §21.2 SR67 が内側の全出現に求める伝播の範囲は未確定。
- [中間候補の照合](.local-work/p0/p1-choice-null-peers/cd61429/integrity.log)。
  [証拠 210 件](.local-work/p0/p1-choice-null-peers/evidence.sha256)の一覧
  `80e502360294253a4a2f1aa65608a6ad9180ed39a22108e1fb9323b539cfc6e0`。

### C23・C30　全結果が NULL の条件式を含むフラグ

- [`cd61429` での再現](.local-work/p0/p1-choice-null-peers/cd61429/follow53.log)。
  既知の結果がすべて未型付け NULL のとき、CASE と COALESCE が未解決の式と同じ 0 を記録していた。
  `bd365c6` はその場合だけ `GQL_TYPED_NULL` を記録し、周囲にある具体的な結果型を保持する。
  `$p` のような未解決の引数と、型付きの CAST や UNKNOWN を区別する。
- [回帰](test/sql/query_minimum.sql)の `computed_property_choices` を 192 例拡張した。
  [両版の配布物](.local-work/p0/p1-null-choice-flags/bd365c6/extra-check.log)でそのうち 72 例の
  内側の GV67 と、同じ例のうち 36 例で外側の GV67 を復元。値・宣言型・既存のフラグは変わらない。
  [機能フラグ回帰](test/sql/query_iso_flags.sql)には、グラフを指定しない
  `RETURN COALESCE(COALESCE(COALESCE(NULL,NULL),1),TRUE) AS v` などを加えた。
  この例は外側に GV65 と GV67 が必要。
- [終端 ORDER BY](.local-work/p0/p1-null-choice-flags/bd365c6/check-tail.log) は
  通常・DISTINCT、行あり・空入力の 64 例と末尾 12 例が通過。方向違いの 6 例も検出した。
  `048ec7e` 以降の [公開別名の修正](HANDOFF.md#p1-terminal-aliases)を維持。
  `MATCH (z)-[a]->() RETURN * ORDER BY z DESC,z ASC,a` の公開列は a,z。
  各キーの列番号は 2,2,1、方向は降順・昇順・昇順、宣言型は NODE・NODE・EDGE。
  逆方向で再指定しても先頭の方向は変わらない。匿名入力では値が同じ 1 の列も
  尺度 0・NULL 不可と尺度 1000・NULL 許容を区別した。
  非 DISTINCT 相関の外側の固定名を含む §14.10 SR4 と §16.17 SR5 は部分のまま。


### 追加の対照と次の調査

- [追加試験 17 本](.local-work/p0/p1-null-choice-flags/bd365c6/verify-aux.log)の SQL・ログと
  配布モジュールを照合した。以下は調査用で合格規則数には加えない。
- [選択と結果型](.local-work/p0/p1-null-choice-flags/bd365c6/follow54.log)。
  CASE・COALESCE・NULLIF に選ばれない除算がある 462 例では、比較相手の宣言に
  DECIMAL(132072,1000) または FLOAT64 が反映される。選択結果と行数は期待どおりで 22012 は出ない。
  除算に到達する対照は 14 例が 22012、空入力 7 例は 0 行。
- **次は C27 の §21.2 SR67・ID085**。
  [全結果が未型付け NULL の条件式](.local-work/p0/p1-null-choice-flags/neutral54b.sql)では
  単独の公開列が NULL 許容の BOOL となる 105 例で、同じ式を右辺に置いた
  `NULL = (式)` の左辺に `comparison_null_type` がない。
  型が分かる別の枝を足すと正確数 420 例・近似数 105 例に型が付く。
  単独の型照会には基底名 `BOOLEAN DATA` を使用。最初に `BOOLEAN` を渡した観測は採用しない。
  左右の交換、括弧、UNKNOWN、型付き NULL と対照し、既定型の適用と内部記録の省略を区別する。
  比較用の記録がないことだけでは規格違反と判定しない。
- [算術と属性の対照](.local-work/p0/p1-null-choice-flags/bd365c6/extra-check.log)の
  280 例中、型の記録がない 82 例は ABS が 20、開放属性が 14、NULL だけの式を含むものが 48。
  [外側の診断](.local-work/p0/p1-computed-iv011/84476d1/extra-check.log)の 210 例中、
  宣言から予想した GV67 との差が残る 39 例は GF01 関連 33、`1+NULL` と `n.x+0` が各 3。
  任意機能と最低適合を切り分ける。長い積を含む 78 例中 70 例で宣言と診断が対応し、
  従来から項数上限で 54000 となる 8 例は未判定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-null-choice-flags/bd365c6/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、配布モジュールを照合。
静的検査 48 件。各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版のログから規則台帳 3,651 行を再計算。
[`cd61429` との差](.local-work/p0/p1-null-choice-flags/bd365c6/bookworm/delta.json)は
§20.7 SR1・SR5 と §22.18 SR2・§22.19 SR4 の根拠のみ。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-null-choice-flags/bd365c6/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-null-choice-flags/bd365c6/routes.log)は
標本 95、明示指定 27、要審査 685。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-null-choice-flags/bd365c6/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

- ソースアーカイブ `fdd8f988dfc8e5ea0d0ee38397415e32c1bf98089d0951785bb8961f4aadc885`
- 実行入力 `2fe0a30654edee0f4b11b7173c48299a887f28bc24da17864d0000e1c2333555`
- 台帳入力 `c195e3915279e8ba055a28fbbbb8c3ff32d780ff9c7a87cd17f07b615d35860b`
- [証拠 218 件の一覧](.local-work/p0/p1-null-choice-flags/evidence.sha256) `4bd2826b090cdfa3f4176718c33935cb0bd192c15095f9b1801f86bce882e9f6`


<a id="p1-nested-iv011"></a>
## P1 入れ子の結果型と括弧付きの符号（2026-12-26 JST）

`codex/p1-plan-470e17a` の `f0ac979` から継続。ローカル main は `470e17a`。
検証候補は `89d3387d516adef46e830cb13e03212bcc9fd3b6`（tree `b5586bfae40bdf7928f9e85a42a7dea2b0fa4f2d`）。
**P1 は未達**。再開時は文書更新を含むブランチ先端から [完了計画](docs/p1_plan_ja.md)の C23・C30 を続ける。
以下の例数は PostgreSQL の各版ごと。

### §14.10 SR4 と §16.17 SR5

- `048ec7e` からの[公開別名の修正](HANDOFF.md#p1-terminal-aliases)を最終候補で
  [再検査](.local-work/p0/p1-wide-grouped-sign/89d3387/check-tail.log)した。
  通常・DISTINCT、行あり・空入力の 64 例と末尾 12 例が通り、故意の方向違い 6 例を検出。
  `MATCH (z)-[a]->() RETURN * ORDER BY z DESC,z ASC,a` は公開列 a,z に対して
  2,2,1、降順・昇順・昇順、NODE・NODE・EDGE。逆方向の再指定で最初の方向は変わらない。
  非 DISTINCT 相関の外側の固定名と §4.8.1 との関係などは未確定で、両規則とも部分を維持。
- [追加検査 19 本](.local-work/p0/p1-wide-grouped-sign/89d3387/verify-aux.log)の SQL とログを
  配布モジュールの指紋に対応付けた。拒否された式や観測できなかった宣言は合格に含めない。

### C23・C30　内側の正規化と外側の GV67

- `aa46baa` の[解析](src/query/parse.c)は §4.14.3、§18.9 SR89、§20.7 SR1(d)・SR5、
  §22.18 SR7～9 に照らし、既知のリテラルと型付き保存方式の開放属性で子の結果宣言を組み立てる。
  その宣言を比較してから外側の結合型を正規化する。旧 JSONB 形式は対象外。
  §4.12.1 の一般の同値性や、グラフ切替えを含む場合は保留。
- D を IV011、D0 を D と DECIMAL(131072,0) の結合とする。
  `CASE WHEN TRUE THEN n.x ELSE COALESCE(n.x,1) END` の子は D と D0 で外側も GV65・GV67。
  1 を `"z"` に替えると両方 D で外側は GV65 のみ。内側はいずれも両機能。
  `COALESCE(n.x,1,1e0)` は D、`COALESCE(1,n.x,1e0)` は D0。
  [回帰](test/sql/query_minimum.sql)の `nested_property_choices` 129 例と
  [型観測](test/types.c)で両順・尺度・NULL 補完・空入力を区別した。
  [旧版との比較](.local-work/p0/p1-wide-grouped-sign/89d3387/oracle49.log)で
  `3c23e9b` の 108 例中 54 例で欠けた診断を確認。別の 198 例では外側の 12 例だけ診断が変化した。
- `aa46baa` は[個別に検証済み](.local-work/p0/p1-nested-iv011/aa46baa/integrity.log)。
  [証拠 397 件](.local-work/p0/p1-nested-iv011/evidence.sha256)の一覧は
  `ad692fd6e10d3dc7f3f58060babe0280b8daee4f76384e23b5c74750d3f2d600`。

### C9・C10・C25　§20.21 の評価範囲

- §5.3.2.1、§20.21 GR1 と UA004・US008 を区別した[評価例](docs/iso_types_ja.md)。
  `n.x` が NULL、`n.y` が INTEGER の最小値の場合、`1 + (-n.y) + n.x` は左の和を評価せず NULL。
  従来は括弧内の負号を SQL の入力に移し、不要な 22003 や 22G03 を起こしていた。
  `e4ff07c` は左側の評価が必要になるまで括弧付きの符号を保留する。
  [旧版との差](.local-work/p0/p1-wide-grouped-sign/89d3387/lazycheck50.log)は 120 例中 9 例と
  SQL 式で始まる 72 例中 27 例。[回帰](test/sql/query_type_resolution.sql)に
  `grouped_sign_prefix` 298 例を追加した。
- `e4ff07c` は尺度 9000 と 8000 の積を含む式で 120 例中 18 例が 22P03。
  途中で検証を打ち切り、合格に算入しない。`89d3387` で[高精度の再評価](src/query/property.c)が
  括弧の開始前に符号を読み、その一次式の評価時に適用するよう修正。`wide_grouped_sign` 40 例を追加。
  [配布版 120 例](.local-work/p0/p1-wide-grouped-sign/89d3387/widecheck51.log)は
  FLOAT64 40、NULL 40、正確な相殺 8、期待した 22003 が 32。22P03 は解消した。
- [整数の境界](.local-work/p0/p1-wide-grouped-sign/89d3387/limits48.log)390＋432 例、
  [演算と括弧の範囲](.local-work/p0/p1-wide-grouped-sign/89d3387/crosscheck49.log)1,000＋128 例を照合。
  [通常・DISTINCT・EXISTS・共有 EXISTS](.local-work/p0/p1-wide-grouped-sign/89d3387/predcheck51.log)
  の短い式と 520 段の式は計 640 例で一致。§20.21 GR5 は部分のまま。

### 次の再現例

[SQL](.local-work/p0/p1-wide-grouped-sign/follow51.sql)と
[観測結果](.local-work/p0/p1-wide-grouped-sign/89d3387/follow51.log)は両版一致。
`MATCH (h:H) OPTIONAL MATCH (h)-[:R]->(n:N) RETURN CASE WHEN TRUE THEN n.x ELSE COALESCE(n.x,1+0) END AS v`
の末尾の計算式を替える。180 例のうち `1`・`(1)`・`+1` の 36 例は D0 で外側にも GV67。
`-(-1)`・`1+0`・`1*1`・`COALESCE(1,1)`・`NULLIF(1,2)`・`CASE WHEN TRUE THEN 1 ELSE 2 END`
の 72 例は同じ D0 でも外側の GV67 がない。D の対照 60 例と 42000 の 12 例を分離した。
次は `flag_choice_literal_type` の対象を宣言が確定する算術式から検討する。
整列用の型分類だけから尺度や FLOAT64 を決めず、枝を実行せずに調べる。C27 の ID085 は別途継続。

### 同一候補の検証

[照合記録](.local-work/p0/p1-wide-grouped-sign/89d3387/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、配布モジュールを照合。
静的検査 48 件。各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版のログから規則台帳 3,651 行を再計算。
[`aa46baa` との差](.local-work/p0/p1-wide-grouped-sign/89d3387/bookworm/delta.json)は
§20.21 GR1・GR3・GR5 の根拠または試験参照のみ。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-wide-grouped-sign/89d3387/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-wide-grouped-sign/89d3387/routes.log)は
標本 95、明示指定 27、要審査 685。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-wide-grouped-sign/89d3387/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

- ソースアーカイブ `5148e41968053ad1f654f30f6a0cc62f69e83df1a2036d8e400caae51a5dcb69`
- 実行入力 `9cf364964616043f7e51783b54ecca4ab0602aa481ea850cda69190fc3e57449`
- 台帳入力 `bd41041504233826bd1426d0163ba3460c60fedfd08b707d8907afde79b7ba3d`
- [証拠一覧](.local-work/p0/p1-wide-grouped-sign/evidence.sha256) `85203dcd382e118dd1f0e971e0fcbf1de47edd823a9688ea561688ea61e1111e`


<a id="p1-property-results"></a>
## P1 開放属性の型結合と数値の変換（2026-12-26 JST）

`codex/p1-plan-470e17a` の `fede6f6` から継続。ローカル main は `470e17a`。
最終候補は `3c23e9b897f3dc44203687c2876608cfb2db7bc9`（tree `16bdddd248c0020e0653348c1d10eae429ddc26a`）。
**P1 は未達**。文書更新を含むブランチ先端から [完了計画](docs/p1_plan_ja.md)の C23・C30 を続ける。
以下の例数は各版ごと。

### 終端 ORDER BY と公開名

- `048ec7e` からの[公開別名の修正](HANDOFF.md#p1-terminal-aliases)と末尾の重複指定を
  [再検査](.local-work/p0/p1-property-results/3c23e9b/check-tail.log)。通常・DISTINCT、行あり・空入力の
  終端 64 例と末尾 12 例が通過し、故意に方向を反転した 6 例を検出した。
  `MATCH (z)-[a]->() RETURN * ORDER BY z DESC,z ASC,a` は公開列が a,z で、
  キーの列番号は 2,2,1、方向は降順・昇順・昇順、型は NODE・NODE・EDGE。
  同じ列の再指定では最初の方向が優先される。非 DISTINCT 相関での外側の固定名と
  §4.8.1 の関係などは未確定。§14.10 SR4 と §16.17 SR5 は部分のまま。
- [配布モジュールの追加検査](.local-work/p0/p1-property-results/3c23e9b/verify-aux.log)は 78 件。
  [名前付き MATCH](.local-work/p0/p1-property-results/3c23e9b/bridge48.log)では
  `RETURN n` と `RETURN n AS n` の同一性・値・GA04@1 を確認。別名のない TRUE は 42000。
  以前の試験に残っていたフラグ 0 件の期待値を訂正した。§16.3 の判定は維持。

### §20.7・§20.11 と §22.18～22.19

- `e4bd7f1` の[解析](src/query/parse.c)は、2 引数の `gql.flag` で初期グラフの
  開放属性と分かる結果式について、正規化前の宣言を区別する。
  [回帰](test/sql/query_iso_flags.sql)の `open_choice_flags` は 192 例。
  `n.x` 単独では追加なし、`NULLIF(n.x,1)` と `COALESCE(n.x,n.y)` は GV65、
  `COALESCE(n.x,1)` と `COALESCE(n.x,"z")` は GV65・GV67。
  後者は正規化で IV011 に戻る。比較の GA04 が同じ位置でも各診断を保持する。
  引数の省略、NULL グラフ、明示 USE では初期グラフから推測しない。
  [前候補との照合](.local-work/p0/p1-property-results/3c23e9b/check46.log)で属性 270 例中、
  追加なし 45、GV65 のみ 90、両方 135。任意機能や 42000 の対照は必須の合格に加えない。
- [計画](src/query/plan.c)は計算した動的な枝を含む場合にも静的な数値群の変換を維持する。
  `CASE WHEN TRUE THEN 9007199254740993 WHEN FALSE THEN 1e0 ELSE COALESCE(n.x,n.x) END`
  は FLOAT64 の 9007199254740992。[回帰](test/sql/query_minimum.sql)の
  `open_numeric_partition` は 105 例で宣言と送信値を照合する。
- [途中の候補](.local-work/p0/p1-open-choice/e4bd7f1/paired/target-pg18.log)で共有 EXISTS、
  [次の候補](.local-work/p0/p1-iv011-unions/bf9a781/paired/target-pg18.log)で複数の列の
  旧診断が失敗した。各出現の位置と値を確認して回帰を修正し、最終候補で全構成を再実行した。

### 残件

1. C23・C30 の[入れ子の測定](.local-work/p0/p1-property-results/3c23e9b/decl48.log)。
   [入力](.local-work/p0/p1-property-results/decl48.sql)の 39 と 50 で
   `CASE WHEN TRUE THEN n.x ELSE COALESCE(n.x,1) END` の 1 を "z" に替えると
   宣言は `IV011 | DECIMAL(131072,0)` から IV011 に変わる。値の送信形式はいずれも 1537（16 進）、
   診断は GV65@51・GV65@80・GV67@80。外側の GV67@51 がどちらにもない。
   §22.18 SR7～9 で外側の動的型の数を確定し、枝の順序を入れ替えて確認する。
   198 例中 21 例は観測用 SQL 型を [JSONB に替えて再測定](.local-work/p0/p1-property-results/carrier48.sql)。
   42000 の 60 例は成功から除外。別件の[構造値の差](.local-work/p0/p1-property-results/3c23e9b/dynlayout.log)は
   GV45・GV50 の対照のまま。
2. C9・C10・C25 の[符号の測定](.local-work/p0/p1-property-results/3c23e9b/signed48.log)。
   120 組で単項プラスと二重のマイナスはそれぞれ直接参照に対し、尺度差 26、タグだけの差 7、
   同一 87。単位 MIN・MAX は全て一致。[IW021](docs/phase_2_features_en.md) の動的な
   正確数の候補順を [実装](src/query/property.c)と[境界値](.local-work/p0/p1-property-results/3c23e9b/limits48.log)
   で確認した。390 例と 432 例で期待した 22003 を含め差なし。静的な対照と候補全体の順位は未確定。

### 同一候補の検証

[照合記録](.local-work/p0/p1-property-results/3c23e9b/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、配布モジュールを照合。
静的検査 48 件。各構成で対象 SQL 11、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版のログから規則台帳 3,651 行を再計算。
[`e540264` との差](.local-work/p0/p1-property-results/3c23e9b/bookworm/delta.json)は
§20.7 SR1・SR5、§22.18 SR2 の根拠または試験参照のみ。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-property-results/3c23e9b/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-property-results/3c23e9b/routes.log)は
標本 95、明示指定 27、要審査 685。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-property-results/3c23e9b/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

- ソースアーカイブ `00861feb7e72e7abeef8426fa2ae5ed17b09e2e15617e50585240f1d523c06c0`
- 実行入力 `5fd5050acd0ac1c94e428898813925a6ab548ce4b7581e2717c88e4e79a46714`
- 台帳入力 `304db81c201ada83dfbe6be0f743f6647ac075b8060bb6e875af6bc120e27466`
- [証拠一覧](.local-work/p0/p1-property-results/evidence.sha256) `48ed79230d54aeda937a478fa57c29ab22b86be524baf45aba6337da54fa81d4`


<a id="p1-reference-null-arms"></a>
## P1 演算式の機能フラグと入れ子の NULL を含む参照型（2026-12-26 JST）

`codex/p1-plan-470e17a` の `60d06da` から継続。ローカル main は `470e17a`。
最終候補は `e540264ce8601ef3bb0c2d1406ad881fa574db5f`（tree `ae30e7d5495711e22e42b03576b0d7e0fc59c0a9`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)の C23・C30 を継続する。例数は各版ごと。

### §20.7・§20.21 と §22.18～22.19

- `6640b54` の[解析](src/query/parse.c)は、リテラルに加えて部分式と圧縮時に保持した
  異なる各入力の型を調べる。符号、和、積、商を通じて数値と確定する場合に限り数値群を使う。
  日時・期間を演算記号だけから数値と推定しない。文字列の TRIM、計算した長さの LEFT・RIGHT、
  連結、CHAR_LENGTH も検査した。未選択のゼロ除算を実行せずに診断する。
- この候補は[既存の型回帰](.local-work/p0/p1-static-operators/6640b54/paired/target-pg18.log)で失敗。
  商の積と BOOL を含む CASE について、単項符号の下でも閉じた共用型を使うのに、
  旧試験は診断がないことを要求した。`337dd48` で[回帰](test/sql/query_type_resolution.sql)を
  修正し、内側の CASE の位置を直接・MATCH・長い式で確認した。PG19 の分岐の警告も解消。
  §20.8 SR5～6 により明示 CAST の数値・BOOL・STRING の対象型を使い、GA05 も残した。
  [中間候補の検証](.local-work/p0/p1-operator-types/337dd48/integrity.log)は独立に保存。
  失敗した `6640b54` は合格に数えない。
- [最終候補の照合](.local-work/p0/p1-reference-null-arms/e540264/operators.log)は
  `1909b44` に対して、式の組合せ 2,010 例中 504 例、2～512 項の 280 例中 199 例、
  230～275 項の境界 552 例中 237 例で GV65・GV67 の報告を追加。両形式の位置が一致し、
  値とエラーは不変。最初の組のエラー 72 例を必須の成功に数えない。
  [別の 844 例](.local-work/p0/p1-reference-null-arms/e540264/numoracle.log)では
  受理 285 例とゼロ除算 1 例で診断の欠落を解消。844 例のうち数値型の対照 342 例では宣言も照合。
- [型結合の内部試験](test/types.c)で 729 組の静的結合の成否を各入力の型から判定し、
  成立時に CASE と右結合 COALESCE の宣言を検査した。
  [公開列と式の比較](.local-work/p0/p1-reference-null-arms/e540264/combine43.log)では
  正確数 3,210 例、近似数 4,434 例で宣言、NULL 許容性、行数、位取りまたは浮動小数点の
  送信形式、両フラグが一致。手書きの内側の CASE に裸の NULL しかない 21 例は §20.7 SR3 の拒否対照。

### §20.7 SR1・SR5 と §21.2 SR67

- `337dd48` の[追加観測](.local-work/p0/p1-operator-types/337dd48/observations.log)では
  `COALESCE(COALESCE(NULL,NULL),$a)` のような式が、非 NULL の参照 `$a` を返しても、
  等価な検索 CASE と違って非 NULL 宣言になった。内外の比較を同じ型で検査した 108 例は
  比較の判定に使えず、最終候補で型を別に指定するよう試験を修正した。
- `e540264` の[プランナー](src/query/plan.c)は、参照の型が決まらない子の結果式がすべて
  未型付けの NULL となるとき、他の結果式から参照型を受けて NULL 許容性を保持する。
  NULLIF では比較側と暗黙の ELSE を区別する。符号や算術を含む式を参照にしない。
  [回帰](test/sql/query_minimum.sql)は通常・空入力で参照の送信形式まで確認する。
  さらに MATCH とパラメータを混ぜた 234 例で OPTIONAL と単位 MIN・MAX も検査した。
  入れ子に外側の文脈を伝える範囲は pggql の既存方針に合わせた。
  規格が要求する伝播の範囲と ID085 の境界は未確定。
- [修正前後の比較](.local-work/p0/p1-reference-null-arms/e540264/ref45.log)で、
  参照を返す 648 例中 144 例、比較の相手に型付き NULL を含む追加 36 例中 12 例の
  宣言不一致が解消。内側の整数、BOOL、参照の比較と外側の参照の比較を分けて確認した。
  不適合な入力 432 例は引き続き 42000。開放属性の対照 270 例に変化なし。

### 継続する判定

- §14.10 SR4 と §16.17 SR5 は[終端 64 例・末尾 12 例](.local-work/p0/p1-reference-null-arms/e540264/check-tail.log)
  および[行順の対照](.local-work/p0/p1-reference-null-arms/e540264/terminal.log)を再実行。
  通常・DISTINCT と行あり・空入力の両方で、[公開別名の修正](HANDOFF.md#p1-terminal-aliases)を確認。
  `ORDER BY z DESC,z ASC,a` の場合、`RETURN *` の公開順は a,z となり、
  キーは 2,2,1（ノード・ノード・辺）、方向は降順・昇順・昇順。z の比較は先の降順が有効で、
  z が等しい場合は a の昇順が効く。
  `ORDER BY a,z DESC,z ASC` で `RETURN *` は 1,2,2（辺・ノード・ノード）、
  明示の `RETURN z,a` は 2,1,1。別名交換では 1,2,2（ノード・辺・辺）。
  方向を誤らせた 6 例をすべて検出した。非 DISTINCT の相関と §4.8.1 は部分判定。
- 次は [GG01 と GG02 の観測 240 例](.local-work/p0/p1-reference-null-arms/e540264/scope45.log)の
  `MATCH (h:H) OPTIONAL MATCH (h)-[:R]->(n:N) RETURN … AS v` から再開する。
  GG01 の `n.x`、`COALESCE(n.x,n.x)`、`COALESCE(n.x,"z")` は IV011、
  `COALESCE(n.x,1)` は IV011 と整数の和。いずれも両形式でフラグなし。
  `COALESCE(n.x,1,TRUE)` は後尾だけでも GV65・GV67 が確定し、位置は 51。
  明示 USE では GQ01 が加わる。直接参照と結果型の結合を区別し、§4.14.4 の補正、
  §22.18 SR2 と SR7～9 の正規化前の入力、§24.6 の静的に確定できる範囲を確認する。
  GG02 は追加対照。エラー 48 例は成功の証拠から外す。

### 同一候補の検証

[照合記録](.local-work/p0/p1-reference-null-arms/e540264/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、配布モジュールを照合。
静的検査 48 件。各構成で対象 SQL 10、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版のログから規則台帳 3,651 行を再計算。
[`337dd48` との差](.local-work/p0/p1-reference-null-arms/e540264/bookworm/delta.json)は
§20.7 SR1・SR5・GR2、§21.2 SR67、§22.18 SR2、§22.19 SR4 の根拠または試験参照のみ。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-reference-null-arms/e540264/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-reference-null-arms/e540264/routes.log)は
標本 95、明示指定 27、要審査 685。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-reference-null-arms/e540264/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

- ソースアーカイブ `64cb8f796b4647d895a5ecdc838414a90acb565f886cdef3d118ab8503679bd6`
- 実行入力 `2f1dfb0be8b8ae97c49efececc8151a05a271ce52ec297e153e762b928a93b44`
- 台帳入力 `038fa48797603fa689a7c8be20d28ff88388d9959c81b216b07916cf192011b8`
- [証拠一覧](.local-work/p0/p1-reference-null-arms/evidence.sha256) `b22e616a9681b72de7a27d224919a4d3d5a07f8bf034edca53d5fa1ebae6ac9e`


<a id="p1-choice-flag"></a>
## P1 CASE・COALESCE の宣言型と共用型の診断（2026-12-26 JST）

`codex/p1-plan-470e17a` の `f85179d` から継続。ローカル main は `470e17a`。
最終候補は `1909b44f0909d3e84a5860616976838358daa0fc`（tree `163a35f402975a316133d04b1e368375ca8ab2e8`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)の C23・C30 を継続する。以下の例数は各版ごと。

### §20.7 SR1・SR5 と §22.18～22.19

- `f0d39dd` で[射影の型解決](src/query/plan.c)にその出現の束縛表を渡した。
  同種のノード・辺参照と非 NULL のパラメータ `$p` を結合すると、通常の MATCH の
  `CASE WHEN m IS NOT NULL THEN m ELSE $p END` と OPTIONAL MATCH の
  `COALESCE(m,$p)` で、式と公開列の NULL 許容性が逆方向に食い違っていた。
  [修正前後の比較](.local-work/p0/p1-choice-flag/1909b44/check-combine.log)で
  `870acb1` の 5,148 例中 2,046 例、型付き NULL を含む 4,752 例中 72 例の不一致は
  いずれも 0。件数・比較の注釈・フラグに変化なし。[回帰](test/sql/query_minimum.sql)の
  `mixed_reference_choice` は通常・OPTIONAL・空入力で選択した参照の送信形式まで 180 例で確認。
  開放属性同士と BOOL・整数を含む 21 例でも IV011 と整数成分の保持を区別した。
- [型の結合](src/query/types.c)では §20.7 SR1(c)～(d) の右からの展開に従い、
  結果式のどれかが NULL 許容なら、必ず値を返す引数があっても結合後の宣言を狭めない。
  [内部試験](test/types.c)は 9 種類の全 729 組で入れ子の結合と照合する。
  [修正前の PG18 での失敗](.local-work/p0/p1-combine-property/unpatched/algebra.log)を確認した。
  [中間候補の検証](.local-work/p0/p1-combine-property/f0d39dd/integrity.log)は別に保存した。
  `870acb1` からの差は下記 4 規則と §20.7 GR2 の根拠・試験参照のみ。
- `1909b44` で[フラグ用の解析](src/query/parse.c)を修正。NULLIF の第 2 引数は比較だけに使う。
  `RETURN COALESCE(NULLIF(1,1),1,TRUE) AS v` は 1 を返すが、後尾の整数と BOOL の
  静的結合が成立しない。GV65・GV67 を文字位置 8 で報告する。先行する型が未確定でも
  独立に決まる後尾を調べる。既に動的な子を理由に親にも二重報告しない。
  [回帰](test/sql/query_iso_flags.sql)の `nested_choice_flags` と
  [4,032 例の照合](.local-work/p0/p1-choice-flag/1909b44/check-flags.log)で、
  両形式の `gql.flag` の ID・位置を確認した。受理 486 例で診断を追加し、値・エラーは不変。
  エラーになる 516 例の診断差は §24.6 により合格の根拠に含めない。

### §14.10 SR4 と §16.17 SR5

SR4(c) の公開名は通常・DISTINCT の両方で参照できる。通常の非集約で入力側の名前を
補う際は、公開済みの同名列を重ねない。整列後に追加した列だけを外す。SR5(b)～(e) は
各キーに個別に適用し、省略時は昇順、入力レコードには表の列を反映し、入力表は実体単位表、
キーの宣言型はその式から取る。列番号は実装がどの列を解決したかを検査するために用いた。

[通常・DISTINCT、行あり・空入力](.local-work/p0/p1-choice-flag/1909b44/check-tail.log)の
終端 64 例と末尾 12 例を再検査。`MATCH (z)-[a]->() … ORDER BY a,z DESC,z ASC` で
方向は全て昇順・降順・昇順。物理キーが短縮されても各出現の式の宣言型を照合した。

| 射影 | 列番号 | キーの型 |
| --- | --- | --- |
| `RETURN *` | 1, 2, 2 | EDGE, NODE, NODE |
| `RETURN z,a` | 2, 1, 1 | EDGE, NODE, NODE |
| `RETURN z AS a,a AS z` | 1, 2, 2 | NODE, EDGE, EDGE |

末尾の方向を意図的に誤らせた 6 例をすべて検出した。
[行順の対照](.local-work/p0/p1-choice-flag/1909b44/terminal.log)と
[同順位の 576 例](.local-work/p0/p1-choice-flag/1909b44/peers40.log)も再実行。
SR4(c) の非 DISTINCT 相関で外側の固定名を加える条件と §4.8.1 の関係は未確定で両規則とも部分。

### 次の調査

[追加の観測 2,010 例](.local-work/p0/p1-choice-flag/1909b44/expr42.log)で、
`RETURN COALESCE(1+1,TRUE) AS v` は GV65・GV67 を報告し、
`RETURN COALESCE(1+2+3,TRUE) AS v` は 6 を返して両方とも欠けた。
[2～512 項の 280 例](.local-work/p0/p1-choice-flag/1909b44/width42.log)と
[境界の 552 例](.local-work/p0/p1-choice-flag/1909b44/edge42.log)を追加した。
`1+1+…` と TRUE の組合せで 230～275 項を調べると、検索 CASE と単純 CASE は
256 項から、COALESCE は 257 項から診断が復活した。空白・コメントの有無には依存しない。
§20.21 SR1～3 により、正確数だけの和は項数で型の種類が変わらない。
`compact_literal_additions` が残り項数に応じて式を畳む条件と、
`case_result_family` が直接のリテラルを要求する条件を照合する。
符号、日時、未解決の引数、同種の計算結果を対照にする。
TRIM と LEFT・RIGHT の例は文字列とバイト列を区別して別途調べる。
観測中のエラーや動的型で診断がないものを一括して欠陥に数えない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-choice-flag/1909b44/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、配布モジュールを照合。
静的検査 48 件。各構成で対象 SQL 10、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版のログから規則台帳 3,651 行を再計算。
[`f0d39dd` との差](.local-work/p0/p1-choice-flag/1909b44/bookworm/delta.json)は
§20.7 SR1・SR5、§22.18 SR2・§22.19 SR4 の根拠と試験参照のみ。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-choice-flag/1909b44/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-choice-flag/1909b44/routes.log)は
標本 95、明示指定 27、要審査 685。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-choice-flag/1909b44/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

- ソースアーカイブ `d9d1e6fd24510cd5776aabbb7579523ac17be19bca026f580b92fccfb45cafe3`
- 実行入力 `936f9c3f4e3f1d240127be9dd99f17f78e8032cdf0c4f26573741dd6e3fa0062`
- 台帳入力 `9c536b987c790c8710f523c5ac84a7ffda2dcb6217f802412c39fc8d874d09d6`
- [証拠一覧](.local-work/p0/p1-choice-flag/evidence.sha256) `4f7850b8e41b55828e2cd2c3e9a27cf58d6299931b1d1c28f01ea54837137707`


<a id="p1-gr4-scalars"></a>
## P1 RETURN DISTINCT と整列しない単位表の宣言（2026-12-26 JST）

`codex/p1-plan-470e17a` の `e2741a3` から継続。ローカル main は `470e17a`。
候補は `870acb119a433de1de74715503be15693ae53a7c`（tree `484933b3de0a6e0c1b43fab53ce1bdc0b29a8200`）。
**P1 は未達**。[完了計画](docs/p1_plan_ja.md)の C19 で §14.11 GR4 を合格とした。
次は C23・C30 の結果型の結合を調べる。以下は PG18.7・19.0 の各版の件数。

### §14.11 SR11・GR3・GR4 と §22.12 GR2

- `e754f91` で[共有した EXISTS のプランナ](src/query/plan.c)を修正した。子に MATCH や
  整列がなく、単純な名前から出力列を組み立てられない場合にも、その出現で参照できる
  外側の変数から射影項を解決する。射影の異なる子に代表の宣言を流用しない。
  [回帰](test/sql/query_minimum.sql)で通常・OPTIONAL・NULL 補完・空入力と
  暗黙 ALL・明示 ALL・DISTINCT、18 種類の射影を比較した。
  [各出現の照合](.local-work/p0/p1-gr4-scalars/870acb1/gr4.log)で、`9fd5872` では
  216 例中 156 例が 180 出現のうち代表の 1 個しか解決できなかった。修正後は全例で 180 個を
  確認し、結果の件数とフラグは変わらない。長い式と外側の長い経路を含む追加 18 例も通過。
- [GR4 の根拠](docs/iso_24_2_ja.md)は GR3 が作った行の重複除去に限る。
  [行全体の回帰](test/sql/query_binding_tables.sql)で、匿名 MATCH、異なる数値表現、
  NULL の位置、3 列の全順列、ノード・辺と `RETURN *` を照合した。9 行から残る 6 行は
  全列の送信形式がそれぞれ元のいずれかの行と一致する。参照とスカラーを混在させた追加 864 例は
  子の 432 例と直接の GA04 対照 432 例。先頭列が一意でも後続列の比較不能を検出する。
  型結合を介さない[直接の属性](.local-work/p0/p1-gr4-scalars/870acb1/raw41.log)でも
  3 列の試験 84 例と参照を含む 108 例を照合した。
  [同順位の整列 576 例](.local-work/p0/p1-gr4-scalars/870acb1/peers40.log)も GA04 の対照。
  SR11・GR3 と §22.12 GR2 は他の式や呼出し箇所に未確認部分があり部分判定を維持した。
- `e754f91` の[静的検査](.local-work/p0/p1-gr4-scalars/e754f91/static.log)で GR4 に
  部分判定を要求していた別の検査が失敗した。`870acb1` で規則別の期待判定を明示し、
  §22.12 GR2 も部分判定であることを検査する。以下は修正後に全構成を再実行した結果。

### §14.10 SR4 と §16.17 SR5 の再検査

[終端の 64 例と末尾の 12 例](.local-work/p0/p1-gr4-scalars/870acb1/check-tail.log)は、
通常・DISTINCT、行あり・空入力を含む。`ORDER BY a,z DESC,z ASC` で `RETURN *` は
列番号 1,2,2、明示の `RETURN z,a` は 2,1,1。別名を交換すると 1,2,2 でノードと辺の型が
逆になる。意図的に末尾の方向を誤らせた 6 例をすべて検出した。
[行順の対照](.local-work/p0/p1-gr4-scalars/870acb1/terminal.log)も再実行した。
非 DISTINCT の子の固定名と §4.8.1 の関係が未確定で、両規則は部分判定を維持する。

### 次の調査

[追加観測](.local-work/p0/p1-gr4-scalars/870acb1/case41.log)は各版 432 例。
検索 CASE、単純 CASE、COALESCE で、両方の `gql.flag` の位置と機能 ID が一致した。
結果枝が NODE と EDGE、NODE と整数、NODE と開放属性の場合はフラグなしで 42000。
BOOL と整数の組合せは GV65・GV67 が出て同じく 42000。§24.6 により既にエラーとなる
要求での違いだけを不適合とはしない。受理される `COALESCE(n.y,7)` と
`COALESCE(n.x,TRUE)` では、実際の値が比較不能なときだけ DISTINCT で 22G04 を観測した。
[直接の射影 240 例](.local-work/p0/p1-gr4-scalars/870acb1/case42.log)では両フラグ関数が
GA04 のみを返した。COALESCE、等価な検索 CASE と単純 CASE の 80 組は送信値と例外が一致。
空入力 120 例、値あり 114 例、22G04 が 6 例。異なる型の実値を保持することと、
宣言型に新たな共用型が必要なことを区別する。
§4.14.4、§20.7 SR5、§22.18～19 に照らした判定は保留。これらの観測による合格の追加はない。

### 同一候補の検証

[照合記録](.local-work/p0/p1-gr4-scalars/870acb1/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
[補助試験 55 本](.local-work/p0/p1-gr4-scalars/870acb1/aux-inputs.log)は各版の配布物の指紋と照合した。
同順位の整列では当初、旧配布物のログを照合時に検出したため、新配布物で再実行した。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、配布モジュールを照合。
静的検査 48 件。各構成で対象 SQL 10、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版のログから規則台帳 3,651 行を再計算。
[`9fd5872` との差](.local-work/p0/p1-gr4-scalars/870acb1/bookworm/delta.json)は
§14.11 SR11・GR4、§22.12 GR2 の根拠と試験参照、GR4 の部分から合格への変更のみ。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,201 / 1,325 | 124 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,197 / 1,325 | 124 | 4 | 6 / 12 |

[部分 124 件](.local-work/p0/p1-gr4-scalars/870acb1/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,191・部分 122。[807 方向](.local-work/p0/p1-gr4-scalars/870acb1/routes.log)は
標本 95、明示指定 27、要審査 685。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-gr4-scalars/870acb1/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

- ソースアーカイブ `c35ed2905ded91299d9680d212234f3734990ed5a45bdd5e00ed0eb722207150`
- 実行入力 `043b2b5e8815e6d1257c122616af7ce5d0d92922a70914b052932dcaa12cd8db`
- 台帳入力 `9d42de1892e379aab0e47aa2320a5ee2b526c4e34d3e79bde3d4a1a8820e951c`
- [証拠一覧](.local-work/p0/p1-gr4-scalars/evidence.sha256) `b3947e255fefc6a333c7d3138a473eb303c4b3d80e7be6dde24e9878b4924688`


<a id="p1-fixed-aggregate-order"></a>
## P1 固定変数を読む単位集約と終端 ORDER BY の例外順（2026-12-26 JST）

`codex/p1-plan-470e17a` の `fc59f4e` から継続。ローカル main は `470e17a`。
最終候補は `9fd5872f22572d573ca53d65c7a811922dbd5fa6`（tree `96923263218614d35ba02c2bd1bcc3e74b2801af`）。
**P1 は未達**。次は文書込みの作業ブランチ先端から[完了計画の C19 と C29](docs/p1_plan_ja.md)へ。
以下は PostgreSQL 18.7・19.0 の各版の件数。

### §14.11 SR11・GR3、§16.17 SR5、§20.9 SR8

- `4486c54` で [プランナ](src/query/plan.c)を修正。外側の固定名は、その位置から見える MATCH
  の単一参照で、入力レコードの開放 NODE または EDGE と種類が一致するときに解決する。
  共有する EXISTS の各出現に対し、外側を変更せずに単位集約の引数、結果、公開別名のキーを決める。
  明示 GROUP BY、別グラフ、OFFSET・LIMIT、未知の参照にこの処理は適用しない。
- 単独でも `COUNT(host)` で識別子に変換した引数の宣言型が失われた。
  [修正前の PG18 試験](.local-work/p0/p1-ambient-aggregate/base2/ref.log)は製品コードを変更せず
  検査関数だけ追加したもの。直接と子、必須と OPTIONAL、ノードと辺の 8 例で不一致だった。
  [回帰](test/types.c)は明示した `GRAPH_ID(host)` 8 例を区別し、引数の型・NULL 許容性と
  COUNT の非 NULL 64 ビット整数を検査する。[規格との対応](docs/iso_24_2_ja.md)。
- [最終候補の比較](.local-work/p0/p1-return-before-order/9fd5872/ambient.log)では
  `shared_fixed_aggregates` 312 例と、別の組合せを含む 552 例で、各 180 個の宣言が独立計画と一致。
  `8eaeb7a` では 552 例中、1 個だけのものが 408 例、2 個だけのものが 120 例だった。
  432 例の別試験では、全宣言を確認できたものが 156 例から 372 例になった。
  型タグのない SQL NULL を使う 48 例は 91 個で止まり、12 例は 42000。合格に含めない。
- [中間候補単独の照合](.local-work/p0/p1-ambient-aggregate/4486c54/integrity.log)も完了。
  [中間候補の証拠一覧](.local-work/p0/p1-ambient-aggregate/evidence.sha256)の SHA-256 は
  `503505120a12ea9e6372070358e2eb2cc597e8cfe52dc9adeb7a0bac04c2dc52`。
  `8eaeb7a` から変更した台帳の根拠と試験参照は上の 4 件。すべて部分を維持した。

### §14.10 GR1 と §14.11 GR3–4

- 単独の RETURN と EXISTS の子のどちらでも、後続キーの比較可能性を調べる処理が、後の行の
  ゼロ除算より先に 22G04 を送出した。`9fd5872` では保存した全行を終端の検査前に読み切る。
  結果式の再評価はない。追加走査の負荷は未計測。入力側の整列は変更していない。
- [回帰](test/sql/query_minimum.sql)の `terminal_projection_completion` は 84 例と次の要求の復帰を検査。
  [配布物での比較](.local-work/p0/p1-return-before-order/9fd5872/drain.log)は公開別名 2,016 件中 80 件、
  計算式等の別系列 2,016 件中 144 件、条件分岐の 768 件中 16 件で 22G04 が 22012 になった。
  ほかの観測結果と機能フラグは変更なし。648 件では後続行の 01G11 が 64 件回復し、合計 720 件。
  開放プロパティの GA04、計算式の GQ14 は任意機能の対照。§5.3.2.4 UA004 の留保あり。
- [公開別名の試験](.local-work/p0/p1-return-before-order/9fd5872/check-tail.log)で通常・DISTINCT・
  空入力、逆方向の再指定、`RETURN *` 展開と明示の入替えを含む 64 例、末尾 12 例を再確認。
  方向を故意に反転した 6 例を検出。§14.10 SR4 と §16.17 SR5 は部分。

### 次に確認する境界

- [型付き引数の比較](.local-work/p0/p1-return-before-order/9fd5872/drain.log)は
  数値、BOOL、文字列、異なる型の NULL を含む 840 例で全 180 個に宣言があった。
  型タグのない SQL NULL を混ぜた 120 例は 91 個。§20.4 SR3・§22.1 SR5(d) のパラメーター値型と
  §21.2 SR67 の裸の NULL を混同しない。
- §14.11 GR4・§22.12 GR2 の[観測](.local-work/p0/p1-return-before-order/9fd5872/dynlayout.log)は
  [SQL](.local-work/p0/p1-return-before-order/dynlayout.sql) 504 件。スカラー 72 件では差なし。
  `CASE WHEN n.x IS NULL THEN {v:n.y} ELSE {v:n.x} END` または同形のリストと `n.k` を
  RETURN DISTINCT に並べると、直接の要求は 22G04、EXISTS は TRUE。各列順で再現した
  4 種類（反復込み 8 件）。GV45・GV50 に依存し、UA004 の適用も未確定。P1 では任意機能の
  差を分離し、先にスカラーの全列比較と同値行の保持を調べる。

### 同一候補の検証

[照合記録](.local-work/p0/p1-return-before-order/9fd5872/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、配布モジュールを照合。
静的検査 48 件。各構成で対象 SQL 10、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版のログから規則台帳 3,651 行を再計算。
[`4486c54` との差](.local-work/p0/p1-return-before-order/9fd5872/bookworm/delta.json)は
§14.11 GR3 の試験参照と根拠のみ。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,196 / 1,325 | 125 | 4 | 6 / 12 |

[部分 125 件](.local-work/p0/p1-return-before-order/9fd5872/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,190・部分 123。[807 方向](.local-work/p0/p1-return-before-order/9fd5872/routes.log)は
標本 95、明示指定 27、要審査 685。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-return-before-order/9fd5872/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

- ソースアーカイブ `dbd0f4218a4c1cbd9f23a1c3aba145843569a0409c608e3bf4e1b3fd882406d9`
- 実行入力 `6202d3a6d82109f62b1363f0ebfffcc5bd0b34a696ba9ccaf1537a497a26d95d`
- 台帳入力 `1997194de61ddab7601bb15757c2eb76f9721799517efb9e874a913b628bf6fd`
- [証拠一覧](.local-work/p0/p1-return-before-order/evidence.sha256) `28848ee01c4475707bf3782038be46da7a306c0207438658444e429c671c3b9a`


<a id="p1-shared-unit-pairs"></a>
## P1 共有した EXISTS の単位集約と終端キー（2026-12-26 JST）

`codex/p1-plan-470e17a` の `9bb72d9` から継続。ローカル main は `470e17a`。
候補は `8eaeb7a9caeeb6092a1de0c846aa2a5d44f91bb4`（tree `bf88b1e17345692124b1aafb62dbd5a5de28bc49`）。
**P1 は未達**。次は文書込みの作業ブランチ先端から[完了計画の C19](docs/p1_plan_ja.md)に従い、
外側の固定変数を読む単位集約を調べる。以下の件数は PostgreSQL 18.7・19.0 の各版。

### §14.11 SR11・GR3・GR4 と §16.17 SR5

- 修正前の `4281318`（[PG18](.local-work/p0/p1-unit-pairs/before-projection-18.log)、
  [PG19](.local-work/p0/p1-unit-pairs/before-projection-19.log)）で、CASE の WHEN に
  `EXISTS { RETURN MIN(1) AS z,MAX(1) AS a ORDER BY a,z DESC,z ASC }` と
  別名だけ変えた子を計 180 個並べた。実行結果は正しいが、宣言を持つのは代表 1 個だった。
  集約 120 例と集約なしで終端キーがある 8 例で再現した。12 例は GL04 の対照。
- [プランナ](src/query/plan.c)で、他の変数に依存しない単位 RETURN の各項と公開別名の
  キーを個別に解決した。共有するのは入力の宣言と実行計画。各子の列名、型、キーは
  その子の式から決める。明示 GROUP BY、別のグラフを指定する子、変数に依存する項、
  計算式のキー、OFFSET・LIMIT は今回増やした処理の対象外。
- [回帰](test/sql/query_minimum.sql)の `shared_unit_pairs` は 144 例で、それぞれの 180 個を
  独立計画した 2 個と照合した。[型検査](test/types.c)では、項の宣言入力、評価時の行、
  集約引数の単位表、物理的に省いた末尾を含む各キーの列番号・方向・型を区別した。
  固定レコードと表の見出しが両方空のときに使う型は [return_record](src/query/child_records.h)
  に従い表の要素型と照合する。[規格との対応](docs/iso_24_2_ja.md)。
- [配布物での比較](.local-work/p0/p1-unit-pairs/8eaeb7a/pairs.log)では 132 例すべてが
  180 個の宣言を持つ。別の 128 例では到達したゼロ除算 24 例、空入力 32 例、非空の結果 72 例で
  値、警告数と例外が独立計画と一致した。相関した子の 810 例も修正前後で一致。
  通常の値式内の集約で 42000 となる対照 270 例を合格に数えない。
- [libpq 試験](test/client.c)の `request_unit_pairs` では、集約内と RETURN の DISTINCT を
  区別した。同じ別名を再使用しても NULL 除去の警告が増えず、集約を 2 か所に書けば 2 倍になる。
  例外後は同じ接続で次の要求の診断を確認。複数診断の公開は UA002 の実装選択である。

### 未確定の範囲

- [2 列の比較](.local-work/p0/p1-unit-pairs/8eaeb7a/domains2.log)は名前付き MATCH の 900 例と
  EXISTS の 1,800 例。1・1.00・1e0 と 2、欠損による NULL を合わせた 9 行は DISTINCT で 6 組。
  同値の 3 組から残った 2 列は、元のどれか 1 行に属した。GA04・GQ12 の対照を含むため、
  すべての動的な型に対する最低適合の証拠にはしない。
- [固定変数とパラメーター](.local-work/p0/p1-unit-pairs/8eaeb7a/varpair.log)の 432 例は、
  156 例で全宣言を確認。固定変数を使う 216 例は代表の宣言だけがあり、うち 162 例では
  2 引数のフラガーが任意機能を報告しない。`COUNT(host)`、`MIN(host)`、隣の `host AS a` と
  `COUNT(*)` を比較する。型注釈なしの NULL を混ぜた 48 例は 91 個だけで、SUM・AVG の
  12 例は 42000 となった。未確定。4 規則はいずれも部分判定を維持する。

### 同一候補の検証

[照合記録](.local-work/p0/p1-unit-pairs/8eaeb7a/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、配布モジュールを照合。
静的検査 48 件。各構成で対象 SQL 10、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版のログから規則台帳 3,651 行を再計算。
[`4281318` との差](.local-work/p0/p1-unit-pairs/8eaeb7a/bookworm/delta.json)は
§14.11 SR11・GR3・GR4 と §16.17 SR5 の試験参照と根拠のみ。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,196 / 1,325 | 125 | 4 | 6 / 12 |

[部分 125 件](.local-work/p0/p1-unit-pairs/8eaeb7a/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,190・部分 123。[807 方向](.local-work/p0/p1-unit-pairs/8eaeb7a/routes.log)は
標本 95、明示指定 27、要審査 685。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-unit-pairs/8eaeb7a/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

- ソースアーカイブ `b6b0b94b4c62a7a7ae54675bf019956634dfbf2046fefb7382e3584eeff210bd`
- 実行入力 `47a075e1e1c611c1aa4eb5580adfb9a5c25aba231ed1a757595c709057b52efb`
- 台帳入力 `f650c18083f5b5e31c3ea61ca96ff854d8f976ffb63a559e7f51edc00dc5a945`
- [証拠一覧](.local-work/p0/p1-unit-pairs/evidence.sha256) `15828f9a2c52f2620828dab06709fc3de82a05fc47b238e37c1f45ea17dfbe23`

<a id="p1-correlated-order"></a>
## P1 相関した RETURN と集約後の公開別名（2026-12-26 JST）

`codex/p1-plan-470e17a` で `daa2d15` から継続。ローカル main は `470e17a`。
最終候補は `42813187ea1d72bdc3c3d8230707b72ec15d4783`（tree `e9c1680624ccd004fdfc4b1cd74c0b939b0fd2dc`）。
**P1 は未達**。文書更新を含む作業ブランチ先端から[完了計画の C19](docs/p1_plan_ja.md)を続ける。
以下は PostgreSQL 18.7 と 19.0 の各版での件数。

### §14.10 SR4・§14.11 SR11・§16.17 SR5

- [規格との対応](docs/iso_24_2_ja.md)。外側の p は固定レコードにあり、子の星印は局所列 a と z を
  名前順に展開する。[先頭を逆方向に再指定する対照](HANDOFF.md#p1-terminal-aliases)も
  [同じ配布物](.local-work/p0/p1-order-aggregate/4281318/check-tail.log)で確認した。
  `ORDER BY z DESC,z ASC,a` は星印で 2,2,1（NODE・NODE・EDGE）。
  最初の z の方向が有効で、同値なら a で比較する。
  `ORDER BY a,z DESC,z ASC` の列番号は星印で 1,2,2、`z,a` で 2,1,1。
  `z AS a,a AS z` は星印と同じ列番号でノードと辺の型が逆になる。`p AS z,a` では z の型を
  p と照合した。外側の p が NULL 許容のとき、必須 MATCH でその端点を再使用する場合だけ
  p は NULL を許さなくなる。子の OPTIONAL MATCH は新規の a と z を NULL 許容にする。
- `034dd30` の[検査関数](test/types.c)と[回帰](test/sql/query_minimum.sql)を追加。
  先行試験後に作業グラフが外れたため `72fbed5` で明示設定した。
  [修正後の検証](.local-work/p0/p1-fixed-proof/72fbed5/integrity.log)からさらに製品を変更し、
  [最終候補でも再測定](.local-work/p0/p1-order-aggregate/4281318/child.log)。
  通常・DISTINCT、空入力・NULL 拡張、端点再使用の有無を含む 512 例と固定名衝突 8 例。
  うち 128 例は書かれた 522 個の指定を物理キー 2 個と分けて検査した。
  誤った期待値 38 例を検出。型が同じ 2 例は型だけでは由来を判別できない。
- [連続する MATCH の 512 例](.local-work/p0/p1-order-aggregate/4281318/stages.log)、
  [親ごとの値](.local-work/p0/p1-order-aggregate/4281318/values.log)、
  [名前の衝突](.local-work/p0/p1-order-aggregate/4281318/check-negative-values.log)も確認。
  [NEXT を使う対照](.local-work/p0/p1-order-aggregate/4281318/check-next-values.log)は GQ13・GQ20。
  EXISTS の真偽から子の行順は推定しない。非 DISTINCT の補助列に固定名も含める読みと
  §4.8.1 の名前の分離が両立するかは未確定。3 規則は部分。

<a id="p1-aggregate-alias-order"></a>
### §16.17 SR1・§20.9 SR8・§22.14

- [修正前](.local-work/p0/p1-order-aggregate/before-aliascheck-18.log)は開放グラフの
  `RETURN p.word AS v,COUNT(*) AS cnt ORDER BY v DESC,v ASC` で、暗黙のグループ化により
  両方の v から GA04 が消えた。`MIN(p.word) AS v` も引数だけに出てキーで欠落した。
  `4281318` の[構文解析](src/query/parse.c)は、暗黙のグループ化の後も公開別名の各指定から
  初期グラフを参照する。[回帰](test/sql/query_iso_flags.sql)は入力が空でも位置と順序を照合し、
  閉鎖グラフ、グラフ指定なし、NULL 指定、STRING への CAST、返却型と値を対照にした。
- [配布物での比較](.local-work/p0/p1-order-aggregate/4281318/min.log)で実行できた 72 例中
  54 例は GA04 の位置列のみ変化し、値と行順は一致。通常の値式の中の集約で実行時に
  42000 となる 24 例は合格に数えない。相関した子の診断 1,728 例では MIN・MAX の
  672 例で 1,568 か所の GA04 が追加され、1,056 例に差はなかった。明示 GROUP BY は GQ15。
- 任意機能の診断がない[数値の公開別名 162 例](.local-work/p0/p1-order-aggregate/4281318/aggsort.log)で
  列番号、方向、宣言型と NULL 許容性を照合した。[集約を一度書く 144 例](.local-work/p0/p1-order-aggregate/4281318/warnsort.log)と
  [二度書く 144 例](.local-work/p0/p1-order-aggregate/4281318/double.log)で、01G11 は DISTINCT 前の
  NULL 入力数と集約を記述した回数に対応し、別名を複数回指定しても増えなかった。
  次は §14.11 GR3・GR4 と §16.17 SR5 について、同じ型の 2 列を持つ場合に各式の入力と型を
  独立に観測する。相関した子の終了後の復帰、例外、射影の共有を区別する。

### 同一候補の検証

[照合記録](.local-work/p0/p1-order-aggregate/4281318/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git の 702 ファイル、規格索引、Unicode データ、PG19 入力、配布モジュールを照合。
静的検査 48 件。各構成で対象 SQL 10、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版のログから規則台帳 3,651 行を再計算。
[`72fbed5` との差](.local-work/p0/p1-order-aggregate/4281318/bookworm/delta.json)は
§16.17 SR1・§20.9 SR8 の試験参照と根拠のみ。別の候補の結果は合算していない。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,196 / 1,325 | 125 | 4 | 6 / 12 |

[部分 125 件](.local-work/p0/p1-order-aggregate/4281318/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,190・部分 123。[807 方向](.local-work/p0/p1-order-aggregate/4281318/routes.log)は
標本 95、明示指定 27、要審査 685。適合率は未確定。amd64 と Dockerfile ビルドは未検証。
Lean・Frama-C の証明は未検証。Frama-C の[ハーネスの構文検査](.local-work/p0/p1-order-aggregate/4281318/cc.log)には
既存の `assignment_try_component` 未定義警告が 1 件ある。タグ・公開なし。ログはこの Mac の Git 管理外。

- ソースアーカイブ `91b1dfe837d537ce272277697c7070624352d19843b08f374da7ae5fa8d4b98b`
- 実行入力 `45307372df19aaf01a7cd010e58647c6f1c4b376f57ba52ed8f2747cceb5f2c0`
- 台帳入力 `350eb336ad5fd6b0300a5c650c2999d5a6f0010dd14d818675a57c30f8a22888`
- [証拠一覧](.local-work/p0/p1-order-aggregate/evidence.sha256) `96e966385ee02d27992b41a54ccd22622a54020d505ca7bb9e4fb4a67e9f2afe`

<a id="p1-terminal-tail"></a>
## P1 終端キーの重複と積の因子（2026-12-26 JST）

`codex/p1-plan-470e17a` で `b1e58cb` から継続。ローカル main は `470e17a`。
最終候補は `c22098ab5a5b2c071d2f3ce9b5019d1d8a46ea20`（tree `8861ad558ef3722380ebb67520026eb03044258a`）。
**P1 は未達**。必須 1,325 件のうち 125 件は部分。再開は文書を含むブランチ先端から
[完了計画の C19](docs/p1_plan_ja.md)へ。以下の検証件数は各版のもの。

### §14.10 SR4・§16.17 SR5

- `048ec7e` 以降の[公開別名の修正](HANDOFF.md#p1-terminal-aliases)を含めて再確認した。
  `a,z DESC,z ASC` は 2 番目のキー z が同値のときだけ最後の z に達するため、末尾の方向は行順に現れない。
  `38c39ae` の[検査結果](.local-work/p0/p1-factor/last-18.log)では
  末尾に DESC または DESCENDING があるのに ASC を期待した 6 例すべてを受理した。
  [調査用ビルド](.local-work/p0/p1-factor/38c39ae/written-investigation.log)で、
  短縮された 20 例は元のキーの列番号と方向が正しく、物理キーへの短縮後に入力情報への参照が
  付かないことを確認。行順や製品の列番号に不具合は確認されなかった。
- `c22098a` の[検査関数](test/types.c)は計画前に元のキーへの参照を保存する。
  残る物理キーの入力と単位表を検査し、末尾の式の宣言型も同じ補正済みレコード上で照合する。
  [回帰](test/sql/query_minimum.sql)で `RETURN *` の公開順は a,z、末尾を含む列番号は 1,2,2。
  明示の `RETURN z,a` は 2,1,1。別名を交換した `RETURN z AS a,a AS z` は 1,2,2 で
  星印のときとノード・辺の型が逆になる。物理キーを増やしていない。
- [最終配布物](.local-work/p0/p1-terminal-tail/c22098a/tail.log)で通常・DISTINCT、行あり・空入力の
  既存 64 例、新規 12 例を確認し、方向の誤り 6 例をすべて検出。
  [行順 48 例と負例 3 例、計算式 4 例](.local-work/p0/p1-terminal-tail/c22098a/terminal.log)も照合。
  GA04 と GQ14 の対照を区別する。相関・集約など全経路の検査は残り、両規則は部分。

<a id="p1-product-factors"></a>
### §20.21 SR1～3・§21.2 SR67

- [規格との対応](docs/iso_24_2_ja.md)。符号を付けた裸の NULL で、一次式は未解決なのに
  符号の外側だけが NULL 許容 DECIMAL(131072,0) になった。
  [修正前の検査](.local-work/p0/p1-factor/regression-before/reg.log)で型の不一致を検出。
  `38c39ae` の[プランナ](src/query/plan.c)は一次式の未解決の印を符号の外側まで保つ。
  数値型の要求だけでは一意な型が定まらない。算術の反対側から型を決める条件と
  IA014・ID085 を適用する条件は未確定。SR1～3・GR5 と SR67 を部分とする。
- [構文解析](src/query/parse.c)では、括弧内のリテラルの商の後に積が続く場合や、
  NULLIF・COALESCE の引数と NULL の CAST を含む一部の長い積を記録できるようにした。
  同じ CAST が複数あっても出現ごとに診断位置を保持する。
- [最終配布物の照合](.local-work/p0/p1-terminal-tail/c22098a/products.log)。
  `product_factors` は単位行・2 行・空入力で 132 例と対照 6 例。
  別途 1,404 例で `dba909b` の項数超過 228 例を解消し、1,176 例は従来と一致。
  括弧・ゼロ除算・遅延評価と CAST の診断位置も 216 例で照合した。
  [整列と公開列](.local-work/p0/p1-terminal-tail/c22098a/null-sort.log)、
  [比較型](.local-work/p0/p1-terminal-tail/c22098a/declarations.log)、
  [格納限界](.local-work/p0/p1-terminal-tail/c22098a/limits.log)も再測定した。
  結果の位取りから未解決の因子の型は推定しない。
- [長さ別 6,480 例と係数別 1,152 例](.local-work/p0/p1-terminal-tail/c22098a/contrast.log)、
  [遅延評価](.local-work/p0/p1-terminal-tail/c22098a/deferred.log)、
  [直接評価](.local-work/p0/p1-terminal-tail/c22098a/arithmetic.log)、
  [境界](.local-work/p0/p1-terminal-tail/c22098a/mixed-extra.log)も同じ候補で確認した。

### 同一入力の検証

[照合記録](.local-work/p0/p1-terminal-tail/c22098a/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git 702 ファイルの内容と実行権限、規格索引、Unicode データ、PG19 入力、配布物のモジュールを照合。
静的検査 48 件。各構成で対象 SQL 10、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と
構成別 Unicode 試験が通過。skip・TODO なし。各版の規則台帳を 3,651 行ずつ再計算し、
[`dba909b` との差](.local-work/p0/p1-terminal-tail/c22098a/bookworm/delta.json)は 6 規則の根拠と試験のみ。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（静的 ICU）・Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,196 / 1,325 | 125 | 4 | 6 / 12 |

[部分 125 件](.local-work/p0/p1-terminal-tail/c22098a/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,190・部分 123。適合率は未確定。
[807 方向](.local-work/p0/p1-terminal-tail/c22098a/routes.log)は標本 95、明示指定 27、要審査 685。
Lean と Frama-C の証明は未検証。Frama-C 用ハーネスは C 構文検査のみ。
amd64 と Dockerfile ビルドは未検証。タグ・公開なし。検証ログはこの Mac の Git 管理外。

### 次の調査

[固定名と別名 120 例](.local-work/p0/p1-terminal-tail/c22098a/fixed.log)と
[外側の端点を使う 120 例](.local-work/p0/p1-terminal-tail/c22098a/correl.log)を両版で観測。
外側の p を内側の MATCH でも使う場合、星印、列の交換、`p AS z`、522 個のキーを含む 72 例は
件数と EXISTS が一致。固定名と同名の別名は 24 例で 42000。GQ16・GA07 を伴う対照は別集計とした。
[独立した端点 120 例](.local-work/p0/p1-terminal-tail/c22098a/separate.log)も両版で対照にした。
[PG18 の調査用ビルド](.local-work/p0/p1-terminal-tail/c22098a/child-investigation.log)では、
両条件 72 例ずつで入力表と出力表に 2 列、固定レコードに 1 列、キーに実体単位表を観測。
外側が OPTIONAL の 24 例は入口で p が NULL 許容。子の必須 MATCH の端点に p を再指定すると
RETURN と整列で NULL 不可になる。独立した端点では 24 例とも NULL 許容のままで、
そのうち `p AS z` の 8 例は z も NULL 許容。§14.4 SR5(c)(d) の固定レコードの補正と整合する。
[調査用コード](.local-work/p0/p1-terminal-tail/detail.c)は配布物に含まれず、合格に算入しない。
子の MATCH も OPTIONAL にした場合は、[同じ端点](.local-work/p0/p1-terminal-tail/c22098a/optional-correl.log)と
[独立した端点](.local-work/p0/p1-terminal-tail/c22098a/optional-separate.log)で各 120 例を両版で観測。
[PG18 の予備調査](.local-work/p0/p1-terminal-tail/c22098a/optional-child.log)ではどちらも固定名 p の
NULL 許容性を保ち、子で新たに束縛する a と z は NULL 許容。p を z として公開する場合は p の型を保つ。
次はこの対を回帰に移す。NULL 拡張と空入力を分け、短縮される前の
指定も照合する。非 DISTINCT の補助列について §4.8.1 と §14.10 SR4(c) の解釈は部分のまま。

- ソースアーカイブ `92c6bad440e83a7a39be05bdeb216a182576119c1b4ea3e187afa48f3bba5bca`
- 実行入力 `e9460bde6aaf2d6682d607a15412e07d35eeb239e33b13358fe964443014fb2f`
- 台帳入力 `fe9c6b62677bd140d927bbf76923dade15bee6c0ae34f7162b003ca63343d3b9`
- [証拠一覧](.local-work/p0/p1-terminal-tail/evidence.sha256) `613a98b58b49c2625501521a792cf581a0ba1e6e4aba6316b81e7e57d331b80f`

<a id="p1-wide-replay"></a>
## P1 長い算術式と遅延評価（2026-12-26 JST）

`f667427` から `codex/p1-plan-470e17a` で継続。ローカル main は `470e17a`。
対象は `dba909bf24a85011cf4f62e0390d0627da7be736`（tree `5ced2a1353ca285ca747207074190aae039874be`）。
**P1 は未達**。必須 1,325 件のうち 125 件は部分。文書更新を含む作業ブランチ先端から
[完了計画](docs/p1_plan_ja.md)の §20.21 SR1～3・GR5 と §21.2 SR67 を続ける。

### 判定の根拠

- [§20.21 の整理](docs/iso_24_2_ja.md)。[構文解析](src/query/parse.c)では、
  長い積の前半だけを畳む前に後半を含めた演算の記録を試みる。
  [計画](src/query/plan.c)と[実行](src/query/property.c)では、閉じた数値入力について
  正確数の中間値と通常の値を分け、各積の位取り、商の位取りの再設定、FLOAT へ移る位置を追う。
  [内部表現](src/query/wide_exact.c)のまま演算し、近似数になる段階から演算ごとに一度丸める。
- `84d18c0` は[対象回帰で失敗](.local-work/p0/p1-replay/84d18c0/paired/target-pg18.log)。
  `1 + 600 × 10^-16384` の小数部は SQL に正確に格納できる。
  [境界の回帰](test/sql/query_type_resolution.sql)で 599・601 回は精度エラー、
  600 回は正しい値と位取りを要求する。加減算と CASE の内外を対にした。
- `af54a5b` は[回帰を通過](.local-work/p0/p1-replay-final/af54a5b/integrity.log)したが、
  [追加試験](.local-work/p0/p1-replay-final/af54a5b/new.log)と
  [短い式との比較](.local-work/p0/p1-replay-final/af54a5b/front.log)で、右側に選択式等があると
  途中の積で精度エラーになった。最終候補では右から NULL を調べる前に広い中間値を有効にする。
  これにより括弧内の積と、NULL が左側を抑止しても必要な右側の演算を扱う。
  開放入力の型決定は従来の経路に残す。
- [回帰](test/sql/query_minimum.sql)の `mixed_replay` は単位行・2 行・空入力、
  反復 219・220・221・520 回、各 40 式。両形式の gql.flag、件数と binary64 の全ビット、
  NULL、SQLSTATE、メッセージと状態説明を照合。
  [更新 SQL](sql/pg_gql--1.0.1--1.0.2-alpha1.sql)と[更新試験](test/t/003_upgrade.pl)は
  補助関数 4 件の欠落、拡張外、復元後を確認。新規導入と 1.0.1 からの更新が対象。
  以前の alpha1 のカタログに関数がないときは従来経路を使う。

### 最終候補の配布物での照合（各版）

- [検査結果](.local-work/p0/p1-deferred-verify/dba909b/contrast.log)。
  [前回](HANDOFF.md#p1-mixed-arithmetic)の長さ別 6,480 例、係数別 1,152 例が一致。
  以前の不一致 1,358 例と 212 例だけが変わった。格納限界の加減算 60 例も一致。
- [遅延評価](.local-work/p0/p1-deferred-verify/dba909b/deferred.log)は 540・378・675・270 例。
  `af54a5b` との相違は各版 268 例で、数値 148、NULL 40、ゼロ除算 60、指数下限 20 に修正。
  [単位集約 324 例、入れ子 837 例、切替点 25 例](.local-work/p0/p1-deferred-verify/dba909b/new.log)も一致。
- [直接評価 2,592 例](.local-work/p0/p1-deferred-verify/dba909b/arithmetic.log)、
  [境界 6,552 例](.local-work/p0/p1-deferred-verify/dba909b/mixed-extra.log)、
  [長い積 576 例](.local-work/p0/p1-deferred-verify/dba909b/replay-extra.log)、
  [評価順 264 例](.local-work/p0/p1-deferred-verify/dba909b/guard.log)、
  [比較 4,752 例と選択式 387 例](.local-work/p0/p1-deferred-verify/dba909b/peers.log)も一致。
- [終端 ORDER BY](.local-work/p0/p1-deferred-verify/dba909b/terminal.log)も
  行順 48 例、意図的に誤った観測 3 例、計算式 4 例を再確認。
  [公開別名と星印展開](HANDOFF.md#p1-terminal-aliases)の通常・DISTINCT と空入力の 64 例を含め、
  §14.10 SR4 と §16.17 SR5 は引き続き部分。

### 同一入力の検証

[照合記録](.local-work/p0/p1-deferred-verify/dba909b/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git 702 ファイルの内容と実行権限、規格索引、Unicode データ、PG19 入力を照合。静的検査 48 件通過。
各構成で対象 SQL 10、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、構成別 Unicode 試験が通過。
skip・TODO なし。両版の台帳を 3,651 行ずつ再計算し、
[直前候補との差](.local-work/p0/p1-deferred-verify/dba909b/bookworm/delta.json)は §20.21 GR1・GR4～6 の根拠のみ。
今回の反例群が解消し、同じ候補で確認できたため GR1・GR4・GR6 の保留を解除。GR5 は部分を維持。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（拡張に ICU を静的リンク）・Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,196 / 1,325 | 125 | 4 | 6 / 12 |

[部分 125 件](.local-work/p0/p1-deferred-verify/dba909b/open.csv)。モデルは合格 299・部分 57、
意味論は合格 1,190・部分 123。適合率は未確定。
[入力と出力の 807 方向](.local-work/p0/p1-deferred-verify/dba909b/routes.log)は標本 95、明示指定 27、要審査 685。
Debian パッケージと実行用モジュールの一致と起動を確認。Frama-C ハーネスは C 構文検査のみ。
Lean・Frama-C 証明、amd64、Dockerfile ビルドは未検証。タグ作成・公開なし。証拠はこの Mac の Git 管理外。

### 次の調査

- [格納限界 144 例](.local-work/p0/p1-deferred-verify/dba909b/limits.log)では、整数部の上限を超える和を
  後から相殺しても 22003。小数部の相殺で SQL に格納できる場合と区別した。
  [比較の宣言型 216 例](.local-work/p0/p1-deferred-verify/dba909b/declarations.log)では
  `NULL=(1+$x*$y+…)` の左側は NULL 許容 DECIMAL(147456,16384)。
  位取り 16,383・0 を与える 432 件の対照は型検査で拒否された。
- [整列キーと公開列 120 例](.local-work/p0/p1-deferred-verify/dba909b/null-sort.log)。
  [SQL](.local-work/p0/p1-deferred-verify/null-sort.sql)は因子の左右、反復 0・260・520 回、
  COALESCE の有無、2 行・空入力を対照にした。`(1/1)` に裸または括弧付き NULL を掛けた結果の位取りは
  1,000。`NULLIF(1/1,1/1)` では 2,000、`CAST(NULL AS DECIMAL(6,3))` では 1,003。
  CAST の 24 例は GA05・GV17・GV09 を伴う対照。これは結果の観測であり、因子への文脈型付与の証拠にはならない。
  次は因子自体の宣言・NULL 許容性と ID085 の適用条件を計画段階で検査する。

- ソースアーカイブ `25d62e02e3cbf178ba66925bbea4ab3e9a3a9bc8396eaa280f9b594dc590de91`
- 実行入力 `abe5a9750051d115f42c76331bc897eb86be22dbfd63da7270d9864e6b1c7e3b`
- 台帳入力 `1fe88a991fa6a11746b33659c5bd2bece3e8c6ecec65e001ed010f7769a003c9`
- [証拠一覧](.local-work/p0/p1-deferred-verify/evidence.sha256) `f566c8bd57a174d5bb089a29ca13ac1383e3f9b4413d8be9514b1b7c3fab48d4`

<a id="p1-mixed-arithmetic"></a>
## P1 正確数と近似数の混合算術（2026-12-26 JST）

`da61624` から `codex/p1-plan-470e17a` で継続。ローカル main は `470e17a` のまま。
検証対象は `b0abf2f9fa986c9b69c14318e6ea4a9d8abed963`（tree `bd7c69500f6f63457798419aa9e81d4c213c6b3e`）。
**P1 は未達**。直接評価での不一致は解消した。長い算術式の再実行で同じ 3 規則の反例がある。
再開時は文書を含むブランチ先端から [完了計画](docs/p1_plan_ja.md) の §20.21 GR1・GR4～6 を進める。

### 確認した範囲

- [規格との対応](docs/iso_24_2_ja.md)。ID063 と IL023 に従って混合演算ごとに binary64 に丸める。
  [プランナ](src/query/plan.c)は広い正確数を直接、または選択式・単位集約から渡す。
  同じ積の NULL が抑止する演算と、括弧内で既に発生するゼロ除算、加減算の左側の評価範囲を区別する。
- [混合算術](src/query/wide_exact.c)は近似数の値を正確に展開し、加減乗算では相殺・繰り上がり後、
  除算では小数部 1,075 桁までの整数商と残りの非ゼロ桁の有無を使って、
  [既存の範囲検査と丸め](src/query/property.c)に渡す。厳密な端点、近接した中点、負のゼロを確認した。
  [更新用 SQL](sql/pg_gql--1.0.1--1.0.2-alpha1.sql) に `_wide_float_arithmetic` を追加。
  以前の alpha1 で関数が存在しない場合や同名関数が拡張に属さない場合は従来の経路を保つ。
  新規導入または今回の 1.0.1 からの更新で新しい経路を使用する。
- [回帰](test/sql/query_minimum.sql)の `wide_mixed_arithmetic` は単位行・2 行・空入力で各 42 例。
  両形式の gql.flag、件数、float8send の全ビット、SQLSTATE・メッセージ・状態説明を検査。
  [更新試験](test/t/003_upgrade.pl)は関数なし、拡張外の同名関数、復元後の挙動を確認した。

### 配布用モジュールの追加検査（各版）

- [前候補と同じ 2,592 例](.local-work/p0/p1-mixed/b0abf2f/arithmetic.log)は全件一致。
  [以前の精度エラー 840 例](.local-work/p0/p1-mixed/b0abf2f/mixed-corrections.csv)は数値 488、NULL 168、
  ゼロ除算 56、指数下限 118、上限 10 に修正された。後二者はエラー番号だけでは区別できない。
- [演算境界 6,552 例](.local-work/p0/p1-mixed/b0abf2f/mixed-extra.log)は有理数から各演算後に
  最近接偶数丸めした値・診断と一致。負のゼロ 62 例を含む。
  [評価順・単位集約 264 例](.local-work/p0/p1-mixed/b0abf2f/guard.log)、
  [比較 4,752 例と入れ子 387 例](.local-work/p0/p1-mixed/b0abf2f/peer-check.log)も一致。
- [終端 ORDER BY](.local-work/p0/p1-mixed/b0abf2f/terminal.log)も行順 48 例、誤った観測の対照 3 例、
  計算式 4 例を再確認した。[公開別名と星印の展開](HANDOFF.md#p1-terminal-aliases)の §14.10 SR4 と §16.17 SR5 は部分のまま。

### 次の修正は長い算術式の再実行

- [最小の対照](.local-work/p0/p1-mixed/switch.sql)で、P は `(1/3)` を 17 個掛けた全体を括弧で囲む。
  `P` に `*1` を 220 回続けて `/0e0` とすると `22012`、221 回で `22003`。
  末尾が `/0e0*NULL` の場合は 219 回まで NULL、220 回から `22003`。
  [例外発生時の SQL](.local-work/p0/p1-mixed/b0abf2f/switch.csv)で後者は
  `_eval_scalar_properties` の入力を作る段階で `_wide_exact_to_numeric` を通っていた。
- [単位行・2 行・空入力](.local-work/p0/p1-mixed/replay.sql)で 3 種類の初項と 45 通りの長さ、16 式を照合。
  [各版 6,480 例中 1,358 例](.local-work/p0/p1-mixed/b0abf2f/replay.log)が早期の精度エラー。
  期待は数値 588、NULL 368、ゼロ除算 270、指数下限 132。空入力の不一致なし。
- [係数を変えた対照](.local-work/p0/p1-mixed/coeff.sql)の `*2`、`+2-1` 等でも
  [各版 1,152 例中 212 例](.local-work/p0/p1-mixed/b0abf2f/coeff.log)が早期の精度エラー。
  [次の回帰案](.local-work/p0/p1-mixed/replay-regression.sql)は両版で `P` に `*1` を 220 回続けて
  `/0*$u`（型付き FLOAT64 NULL）を評価する箇所で[失敗を確認](.local-work/p0/p1-mixed/b0abf2f/negative.log)。
  まだ追跡対象の回帰には含めていない。
- [構文解析](src/query/parse.c)の `compact_captured_arithmetic` は演算と入力番号を記録する。
  `ordinary_scalar_arithmetic` はこの形式を除く。`emit_arithmetic_replay` の入力に広い正確数を渡し、
  正確数だけで終わる部分式は外側の混合演算まで内部値を保つ必要がある。
  途中で FLOAT に変わる場合は各段で丸める。加減算の左側、同じ積、括弧内の独立した一次式を区別する。
  `expr->argument` は `append_arithmetic_steps` でヘッダーと入力情報を加えたプログラムを指す。
  長い式を展開せず、反復計算時の中間値の所有権、演算子、入力番号、旧カタログも確認する。

### 同一候補の検証と再審査

[照合記録](.local-work/p0/p1-mixed/b0abf2f/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git 702 ファイルの内容・実行権限、補正済み ISO 索引、Unicode 入力が一致。静的検査 48 件が通過。
各構成で対象 SQL 10、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版で台帳 3,651 行を再計算。
[前候補との差分](.local-work/p0/p1-mixed/b0abf2f/bookworm/delta.json)は §20.21 GR1・GR4・GR6 の根拠と試験参照。
機械判定は不変。追加検査の反例があるため、この 3 件は引き続き合格から除外する。

| PostgreSQL 18.7・19.0 各版 | 台帳の合格 | 再審査後の合格上限 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Bookworm 配布用（拡張に ICU を静的リンク）・Unicode 同期 | 1,200 | 1,197 / 1,325 | 128 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,196 | 1,193 / 1,325 | 128 | 4 | 6 / 12 |

[部分 125 件](.local-work/p0/p1-mixed/b0abf2f/open.csv)と
[保留 3 件](.local-work/p0/p1-mixed/b0abf2f/review-holds.csv)の[集計](.local-work/p0/p1-mixed/b0abf2f/review.log)。
モデルは合格 299・部分 57、意味論は上限 1,187・部分 126。`conformance_percent=null`。
[入出力 807 方向](.local-work/p0/p1-mixed/b0abf2f/routes.log)は標本 95、明示指定 27、要審査 685。
Debian パッケージと実行用モジュールの一致と起動を確認。Frama-C 用ハーネスの C 構文を確認したが、
Frama-C の証明、Lean、amd64、Dockerfile ビルドは今回未検証。タグ作成・公開なし。証拠はこの Mac の Git 管理外。

- ソースアーカイブ `66efa2181cb240a9daeffef7cd99862e1ee4454cb0df04d4be5770571f73619e`
- 実行入力 `f3877691db2e47f775e80e18973dd0ce0a9fa488a72455f595cb9255638bf698`
- 台帳入力 `f62f858c4b42737ccb1dac213267f2de5d9f6e05025e2a84e2025784788b3adf`
- [証拠一覧](.local-work/p0/p1-mixed/evidence.sha256) `a81a053c74151d7996f668049a6f1b8b80af36c5165750685ac54971f6a37d0f`

<a id="p1-wide-choice"></a>
## P1 選択結果の変換と正確数・近似数の比較（2026-12-26 JST）

`2c0dbef` から `codex/p1-plan-470e17a` で継続。ローカル main は `470e17a` のまま。
検証対象は `bfc74b828b7776c262d707125beec764d5ece4af`（tree `4255dab655e732f76efdb78ae2489d734329ae1a`）。
**P1 は未達**。次は文書を含む作業ブランチ先端から [完了計画](docs/p1_plan_ja.md) の
§20.21 GR1・GR4～6 を優先する。追加検査で既存の合格 3 件を保留した。

### §20.7 GR2、§22.19 SR4 d)、§19.3 GR3 a)

- [修正前の検査](.local-work/p0/p1-gr2/old/verify.log)に続き、[プランナ](src/query/plan.c)を修正。
  `P` を `(1/3)` の 17 項の積とすると位取りは 17,000。異なる位取りを含む選択式でも、
  単純 CASE・検索 CASE・COALESCE・NULLIF の結果を比較や単位集約に渡す間は内部の正確数として扱う。
  同じ値でも SQL の numeric 列に出力するときは位取りの限界 16,383 がある。
  FLOAT64 が結果型なら[選ばれた値を直接変換](src/query/wide_exact.c)し、近似数と比較する場合は
  有限の binary64 値を正確数に戻して比較する。詳細は[規格との対応](docs/iso_24_2_ja.md)を参照。
- [1.0.1 からの更新](sql/pg_gql--1.0.1--1.0.2-alpha1.sql)に `_wide_exact_to_float8(bytea)` を追加。
  [更新試験](test/t/003_upgrade.pl)で拡張が所有しない同名関数と、関数がない場合の旧経路を確認。
  既存の alpha1 カタログで新しい経路を試すには、今回の定義を含む新規導入か 1.0.1 からの更新が必要。
- 中間候補 `63ed234` は [全回帰中のセッション試験](.local-work/p0/p1-gr2/63ed234/paired/pg18.log)で
  74 件の後に失敗し、合格に含めていない。[再現](.local-work/p0/p1-wide-peers/session-18.log)では
  `MIN(COALESCE(P,P*1.0))>0` が TRUE になり、旧試験が期待した精度エラーが生じなかった。
  [修正した TAP](test/t/004_session.pl)では MIN・MAX と COALESCE・NULLIF について比較の成功と、
  同じ値を numeric に出力した際の `22003` と詳細の両方を要求する。
- [回帰](test/sql/query_minimum.sql)に `bound_numeric_choice` 51 例と `bound_reference_choice` 72 例を追加。
  [観測関数](test/types.c)で空入力でも式と列の宣言型・NULL 許容性を照合する。
  グラフ内の ID が同じ別グラフのノード・辺も区別する。`wide_choice_conversion` 252 例と
  `wide_comparison_peers` 168 例で、未選択の枝、丸め、NULL、比較方向、範囲外診断を確認。

### 配布用モジュールによる追加検査（各版）

- [型付き引数 6,144 例、広い位取り 162 例、利用側 135 例](.local-work/p0/p1-wide-peers/bfc74b8/gr2.log)。
  以前の精度エラー 36 例が成功。近似数の範囲外 4 例は引き続き `22003`。
  [比較 4,752 例](.local-work/p0/p1-wide-peers/bfc74b8/peer-check.log)は全件一致。
  `63ed234` で精度エラーだった 1,920 例を含む。別の 387 例中 12 例で混合算術の問題を発見した。
- [参照と属性 4,992 例](.local-work/p0/p1-wide-peers/bfc74b8/refs.log)は無フラグ 1,968、GA04 が 3,024。
  [選択式](.local-work/p0/p1-wide-peers/bfc74b8/choice.log)の宣言 1,944 例、binary64 境界 2,112 例、長い式 234 例、
  [算術・EXISTS など 5,712 例](.local-work/p0/p1-wide-peers/bfc74b8/extra.log)も再確認。
  [終端 ORDER BY](.local-work/p0/p1-wide-peers/bfc74b8/terminal.log)は行順 48 例、誤った観測を検出する対照 3 例、計算式 4 例。
  [通常・DISTINCT と星印展開](HANDOFF.md#p1-terminal-aliases)の §14.10 SR4 と §16.17 SR5 は部分のまま。

### 次の修正と再審査

- [混合算術の SQL](.local-work/p0/p1-wide-peers/arithmetic.sql)は単位行・匿名 MATCH 2 行・空入力、
  位取り 16,000・17,000・17,383、選択式等 9 通り、FLOAT64 の 0・1・負のゼロ・型付き NULL、
  左右の交換と四則を組み合わせた。両形式の gql.flag で無フラグ。
  [有理数との照合](.local-work/p0/p1-wide-peers/bfc74b8/arithmetic.log)では各版 2,592 例中
  840 例が正確数の精度エラー。[不一致 712 例](.local-work/p0/p1-wide-peers/bfc74b8/mixed-discrepancies.csv)は
  数値 488、NULL 168、ゼロ除算 56。残り 128 例は指数の範囲外と同じ `22003` でも発生源が異なる。
- `P > 0e0` は成功するが、`P + 1e0`、`P * $u`（型付き FLOAT64 NULL）、`P / 0e0` がいずれも早期に失敗する。
  次は `emit_scalar_arithmetic_body` から [混合算術](src/query/property.c)への引き渡しを見直す。
  正確数の SQL 化と演算前の binary64 丸めを避け、相殺、指数の上下限、ゼロの符号、NULL、
  括弧内の実際のエラーも確認する。GR5 と §20.7 GR2 は部分を維持する。

### 同一候補の検証と判定

[照合記録](.local-work/p0/p1-wide-peers/bfc74b8/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git 702 ファイルの内容・実行権限、補正済み ISO 索引、Unicode 入力が一致。静的検査 48 件が通過。
各構成で対象 SQL 10、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版で台帳 3,651 行を再計算。
[前候補との差分](.local-work/p0/p1-wide-peers/bfc74b8/bookworm/delta.json)は §19.3 GR2・GR3、
§20.7 SR1・SR2・SR5・GR2、§20.21 GR5、§22.19 SR4 の根拠と試験参照。適用範囲・機械判定に変更なし。

| PostgreSQL 18.7・19.0 各版 | 台帳の合格 | 再審査後の合格上限 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Bookworm 配布用（拡張に ICU を静的リンク）・Unicode 同期 | 1,200 | 1,197 / 1,325 | 128 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,196 | 1,193 / 1,325 | 128 | 4 | 6 / 12 |

[台帳の部分 125 件](.local-work/p0/p1-wide-peers/bfc74b8/open.csv)に
[再審査 3 件](.local-work/p0/p1-wide-peers/bfc74b8/review-holds.csv)を加えた。
§20.21 GR1・GR4 は反例、GR6 は指数範囲の診断が未検証。[集計](.local-work/p0/p1-wide-peers/bfc74b8/review.log)は
§24.2 のモデルで合格 299・部分 57、意味論で上限 1,187・部分 126。`conformance_percent=null`。
[入出力 807 方向](.local-work/p0/p1-wide-peers/bfc74b8/routes.log)は標本 95、明示指定 27、要審査 685。
Debian パッケージと実行用モジュールの一致・起動を確認。amd64、Dockerfile ビルド、Lean、Frama-C は今回未検証。
タグ作成・公開なし。証拠はこの Mac の Git 管理外。

- ソースアーカイブ `8b504e3d1e9f63cb62d72973c6a9f3d68328dc513742c2df8524f0948a7feba1`
- 実行入力 `a096a9a83a0d4e5820755113321244afd33e65d93925d3b029e5c43d6416a3d8`
- 台帳入力 `ac8e3617a49ebc4d930be5029df2054e9289bbdee9fd00d9e6a059af5a9a5e3d`
- [中間候補の証拠一覧](.local-work/p0/p1-gr2/evidence.sha256) `3a0d43cb575e06530af66c30d880e1e492aaaa6ca49f0d691d30b784bdc2f15c`
- [証拠一覧](.local-work/p0/p1-wide-peers/evidence.sha256) `430e2b24c412adf9cf2719d711ef226016b8a40151d55cb3752a4cc5ae09cf61`

<a id="p1-shared-signs"></a>
## P1 単純 CASE で共有する NULL と符号の宣言型（2026-12-26 JST）

`5a96960` から `codex/p1-plan-470e17a` で継続。ローカル main は `470e17a` のまま。
検証対象は `fd259b65b0b5753d07d435df88618f4bd0fb9f0c`（tree `f6577fe495d57911666ad99e9009b223db3768f3`）。
**P1 は未達**。再開時は文書を含む作業ブランチ先端から [完了計画](docs/p1_plan_ja.md) の §20.7 GR2 を進める。

### §20.7 SR2（Cor.1）、§20.21 SR2・SR3 と §21.2 SR67

- `CASE NULL WHEN = (-NULL) THEN TRUE WHEN 1e0 THEN TRUE ELSE FALSE END` は修正前後とも FALSE。
  [修正前](.local-work/p0/p1-c23-shared/old/validate.log)は新しい型検査に失敗した。
  [修正後](.local-work/p0/p1-c23-shared/new/validate.log)はセレクター、符号、子の NULL がいずれも
  NULL 許容の FLOAT64。相手の宣言を文脈型として使うのは pggql の方針。
- [プランナ](src/query/plan.c)は、比較ごとの展開に従い、カンマ区切りも含めて各 WHEN を調べる。
  型なしの算術式が途中にあっても、他の宣言が一つの数値型に揃えば、裸のセレクターと
  単項符号の各段にその型を記録する。BOOL、STRING しか供給できない場合や既定の ID085 しかない
  場合は数値要件が成立せず `42000`。異なる宣言に数値の候補がある場合は共有の型を決めない。
  二項演算 `NULL+NULL` の各入力に、比較相手の型を逆算して与えることも避けた。
- [回帰](test/sql/query_minimum.sql)の `shared_when_signs` は単位行・2 行・空入力の各 63 例。
  [観測関数](test/types.c)が同じ計画上のセレクターと比較相手を照合する。順序入替え、到達しない枝、
  符号の各段、型付きパラメーター、型が未確定のままの対照、診断の詳細を検査。明示 CAST は GA05・GV07。

### 配布用モジュールによる追加検査

- [PG18.7 と 19.0 の各版で前候補と比較](.local-work/p0/p1-c23-shared/fd259b6/when.log)。
  504 例中、符号付き 96 例と二項式を含む 48 例でセレクターに型を記録し、非数値 72 例を拒否。
  残り 288 例は差なし。別の 2,160 例は受理 1,482、拒否 678。新しい拒否は無フラグ 288 と GA05 付き 96。
  直接比較等 4,860 例、WHERE など 2,592 例、宣言型 384 例、
  [算術・EXISTS 等 5,712 例](.local-work/p0/p1-c23-shared/fd259b6/extra.log)は差なし。
- [終端 ORDER BY](.local-work/p0/p1-c23-shared/fd259b6/terminal.log)も各版で再確認。
  行順 48 例、誤った列番号・方向が検出される対照 3 例、計算式 4 例。
  [公開別名と星印の展開](HANDOFF.md#p1-terminal-aliases)の §14.10 SR4 と §16.17 SR5 は部分のまま。

### 次の確認点は §20.7 GR2 の選択結果の変換

- [両版の探索結果](.local-work/p0/p1-c23-shared/fd259b6/choice.log)は両形式の gql.flag で無フラグ。
  [1,944 例](.local-work/p0/p1-c23-shared/choice-casts.sql)で単純 CASE・検索 CASE・COALESCE・NULLIF の
  宣言型と NULL 許容性、行数、近似値または正確数の整数部と位取りを照合した。
  [2,112 例](.local-work/p0/p1-c23-shared/limits.sql)では 2 の 53 乗近辺の binary64 表現、
  最初の TRUE の結果が NULL の場合、選ばれない枝、空入力を確認した。正常 1,632、範囲外 416、ゼロ除算 64。
  [234 例](.local-work/p0/p1-c23-shared/stretch.sql)では型付き NULL と正確数を使い、
  COALESCE の先頭に裸の NULL を 520 個追加しても、値・位取り・診断が短い式と一致した。
- 探索結果は合格に加えない。次は型付き引数の空入力で結果の宣言を直接確認し、GG01 のプロパティ、
  ノード・辺参照を含めて最低適合の各経路と既存回帰の対応を調べる。明示 CAST 等の任意機能は分ける。

### 同一候補の検証

[照合記録](.local-work/p0/p1-c23-shared/fd259b6/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git 702 ファイルの内容とモード、補正済み ISO 索引が一致。静的検査 48 件が通過した。
各構成で対象 SQL 10、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版で規則台帳 3,651 行を再計算した。
[差分](.local-work/p0/p1-c23-shared/fd259b6/bookworm/delta.json)は §20.7 SR2、
§20.21 SR2・SR3、§21.2 SR67 の試験参照と根拠。適用範囲・判定は不変。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（拡張に ICU を静的リンク）・Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,196 / 1,325 | 125 | 4 | 6 / 12 |

[部分判定](.local-work/p0/p1-c23-shared/fd259b6/open.csv)は個別 123 件と包括要件 2 件。
§24.2 の前提はモデルで合格 299・部分 57、意味論で合格 1,190・部分 123。`conformance_percent=null`。
[入出力 807 方向](.local-work/p0/p1-c23-shared/fd259b6/routes.log)は標本 95、明示指定 27、要審査 685。
両版の Debian パッケージと実行用モジュールの一致と起動を確認。amd64、Dockerfile ビルド、Lean、Frama-C は今回未検証。
タグ作成・公開なし。証拠はこの Mac の Git 管理外。

- アーカイブ `7cae24450eeb71d71d4114f0a79dd9e5e12ea42f0a503e8e2a9b0fe41b665e5a`
- [実行入力](.local-work/p0/p1-c23-shared/fd259b6/fingerprints) `9a1cf286aae5772f00c0e20343347bcbb3cc7798da605fb4834e5bf61695277c`
- 審査入力 `4d91a9e05823b7e5224cedf0240eb5187cf6d7808808f2063a69ab387bb386c6`
- [証拠一覧](.local-work/p0/p1-c23-shared/evidence.sha256) `23c184b68c5856e846a7fc8d915626b692c4adf813624f5c8e45c52bcfee2145`

<a id="p1-signed-comparisons"></a>
## P1 符号付き NULL の直接比較と型を供給しない結果枝（2026-12-26 JST）

`52e43da` から `codex/p1-plan-470e17a` で継続。ローカル main は `470e17a` のまま。
検証対象は `9cc03c4a754b71dcc76f665d09189ff566127b77`（tree `fcea5b723ce0009c1818c0f33e03f87d64a4a7fb`）。
**P1 は未達**。再開時は文書を含む作業ブランチ先端から [完了計画](docs/p1_plan_ja.md) の共有セレクターを進める。

### §20.21 SR2・SR3、§21.2 SR67 と §20.7 SR1・SR2・SR5

- [プランナ](src/query/plan.c)で、直接比較の相手の宣言が具体的な数値型なら、単項符号の下の裸の
  NULL にもその NULL 許容型を記録する。`(-NULL)=1e0` は符号も子も FLOAT64。
  `-CAST(NULL AS INT32)` や型付きパラメーターは元の型を保つ。相手の型を使うのは pggql の
  SR67 の適用方針。比較可能性だけから同一の精度・位取りは導けない。
  符号を介した伝播は二項算術や NULLIF の第1引数には適用しない。
- `(-NULL)=NULLIF(NULL,1)` は右辺の 1 が比較にしか現れない。`NULLIF(COALESCE(NULL,-NULL),1) IS NULL`
  も、展開後の ELSE は比較とは別に検査する。CASE と COALESCE の全結果をたどり、一つでも型を
  与える枝がある場合は無型と断定しない。単純 CASE では後続の WHEN やカンマ区切りも確認する。
  型が決まらず既定の BOOL が数値要件に違反する箇所を `42000` とした。
- [回帰](test/sql/query_minimum.sql) の `signed_comparisons` は単位行・2 行・空入力で
  [各符号と実際の子](test/types.c)を独立した期待値と比較。`untyped_comparisons` は診断と状態詳細、
  到達しない枝、520 個の NULL、型を与える枝、セレクターの BOOL と FLOAT64 を検査。
  [比較の注釈を加える前](.local-work/p0/p1-c25-inputs/untyped/regression.diffs)に新しい型検査が失敗した。
  小数リテラル GL04、CAST の GA05 等は追加対照。

### 配布用モジュールによる追加検査

- [前候補との比較と宣言型](.local-work/p0/p1-c25-inputs/9cc03c4/matrix.log)。
  PG18.7・19.0 の各版で [4,860 例](.local-work/p0/p1-c25-inputs/truth.sql)を比較。
  事前調査の単純 CASE でセレクターに直接書けなかった商 54 例は、商を返す NULLIF に置き換えて両候補を再実行した。
  3,240 例は行数・非 NULL 件数・TRUE 件数が一致。1,620 例は所定の `42000`。
  新規拒否は 1,308 例（無フラグ 1,302、GA05・GV07 付き 6）。各入力 436 例ずつ。
  [別の 384 例](.local-work/p0/p1-c25-inputs/shapes.sql)で宣言型を検査し、別の型を期待する全 384 例の失敗も確認。
  無フラグは 276 例。残りは GL04、GA05 等、PGGQL_SIMPLE_CASE_EXPRESSION。
- [12 箇所の対照](.local-work/p0/p1-c25-inputs/9cc03c4/scopes.log)。WHERE、ORDER BY、DISTINCT、
  COUNT、EXISTS の子等で各版 2,592 例。無フラグの受理 1,344、拒否 960、型付き対照の受理 288。
  [算術・宣言型・EXISTS](.local-work/p0/p1-c25-inputs/9cc03c4/extra.log)は各版 5,712 例で差なし。
  [終端 ORDER BY](.local-work/p0/p1-c25-inputs/9cc03c4/terminal.log)は行順 48 例、計算式 4 例、
  意図的に誤った列番号・方向 3 例を確認。§14.10 SR4 と §16.17 SR5 は部分。
- 同じ入力アーカイブに[計測関数](.local-work/p0/p1-c25-inputs/tree.c)を追加した別ビルドも
  [PG18.7](.local-work/p0/p1-c25-inputs/9cc03c4/tree18.txt) と [PG19.0](.local-work/p0/p1-c25-inputs/9cc03c4/tree19.txt)
  で比較した。RETURN・WHERE・ORDER BY の 90 例で親子の型は一致。合格根拠からは除外した。

### 次の確認点は単純 CASE の共有セレクター

[配布物での観測](.local-work/p0/p1-c25-inputs/9cc03c4/more-sites.log)。
[504 例](.local-work/p0/p1-c25-inputs/shared.sql)の値と行数は両版で同じ。
`CASE NULL WHEN = (-NULL) THEN TRUE WHEN 1e0 THEN TRUE ELSE FALSE END` では、
裸の NULL や結果枝がすべて無型の COALESCE・NULLIF を WHEN に置いた場合と異なり、
セレクターの型注釈がない。符号だけの 2 形式と二項の `NULL+NULL` で、数値の相手 144 例と
非数値の相手 72 例にこの差があった。従来の観測関数は符号の下を数えないため、セレクターと
各符号の子を同時に検査すること。順序、カンマ区切り、型付き対照を分け、§20.7 SR2（Cor.1）、
§21.2 SR67、§20.21 SR2・SR3 と照合する。[算術式の入力型](HANDOFF.md#p1-signed-factors)は別の残件。

### 同一候補の検証

[照合記録](.local-work/p0/p1-c25-inputs/9cc03c4/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git 702 ファイルの内容とモード、補正済み ISO 索引が一致。静的検査 48 件が通過した。
各構成で対象 SQL 10、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、
構成別 Unicode 試験が通過。skip・TODO なし。各版で規則台帳 3,651 行を再計算した。
[差分](.local-work/p0/p1-c25-inputs/9cc03c4/bookworm/delta.json)は §20.7 SR1・SR2・SR5、
§20.21 SR2・SR3、§21.2 SR67 の試験参照と根拠。適用範囲・判定は不変。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（拡張に ICU を静的リンク）・Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,196 / 1,325 | 125 | 4 | 6 / 12 |

[部分判定](.local-work/p0/p1-c25-inputs/9cc03c4/open.csv)は個別 123 件と包括要件 2 件。
§24.2 の前提はモデルで合格 299・部分 57、意味論で合格 1,190・部分 123。`conformance_percent=null`。
[入出力 807 方向](.local-work/p0/p1-c25-inputs/9cc03c4/routes.log)は標本 95、明示指定 27、要審査 685。
両版の Debian パッケージと実行用モジュールの一致と起動を確認。amd64、Dockerfile ビルド、Lean、Frama-C は今回未検証。
タグ作成・公開なし。証拠はこの Mac の Git 管理外。

- アーカイブ `8d78f0f8bed1d40b6e55b3503f0574c9aa5745443a68ba091d1b507af70a6b5e`
- [実行入力](.local-work/p0/p1-c25-inputs/9cc03c4/fingerprints) `82798e00e048e69aee67ad3b90a6eb591b080f690e95755ef889dbf0ae424a1e`
- 審査入力 `431a2770a28eb129e37cea687a20166b50ee4fec06ea984fd5414f8a1c83462f`
- [証拠一覧](.local-work/p0/p1-c25-inputs/evidence.sha256) `737033d4cbbda912b16608e0a7f122512b5e85aa5cc26ca867e88508b8899a90`

<a id="p1-signed-factors"></a>
## P1 符号付き数値式の宣言型と結果枝の位取り（2026-12-26 JST）

`672213d` から `codex/p1-plan-470e17a` で継続。ローカル main は `470e17a` のまま。
検証対象は `ca9e4c6fa56a1c28525779316f70c52764ce0023`（tree `3da242dacff099a82f83d32a3d4c05a967e7623b`）。
**P1 は未達**。再開時は文書を含む作業ブランチ先端から [完了計画](docs/p1_plan_ja.md) に従う。

### §20.21 SR2、§20.7 SR1(b)・SR5

- [プランナ](src/query/plan.c)で正確数成分の位取りの推論を統一した。単項符号・積・入れ子の選択式でも、
  単純 CASE のセレクターや条件を除き、値を供給する枝の位取りが揃う場合はそれを引き継ぐ。
  型なし NULL の枝は位取りを決めない。NULLIF の第2引数は比較にのみ使う。未知・不一致の枝は未確定。
- [回帰](test/sql/query_minimum.sql)と[型検査](test/types.c)で、`signed_numeric_results` は無フラグの
  29 式 × 3 形式 × 3 入力の公開型を照合。`signed_factors` はキー、射影、各符号の実際の子、
  無符号の別列を独立した期待値で検査した。254～256 回の加算も含む。`signed_parameter_sites` は
  各問合せの共有 EXISTS 180 箇所で、型付き NULL を含む 2 列の参照順を入れ替えた。
- `signed_open_choices` は GA04 の追加対照。商の位取り 1000 と商同士の積の 2000 を区別し、
  比較相手だけ位取りが異なる NULLIF、近似数との共用型、空入力も確認した。
  [配布物の追試](.local-work/p0/p1-c25-signed/ca9e4c6/signed.log)は各版 192 例。
  [前回の観測](HANDOFF.md#p1-choice-grouping)と共通の 80 例では、符号を付けた 36 例と
  無符号も含む NULLIF 8 例で過大な位取りを解消した。各版で誤った位取り 192 例を全件検出した。
  値は 4 倍してから比べ、0.25 と 0.5 の区別を保った。
- [算術・宣言型・EXISTS の対照](.local-work/p0/p1-c25-signed/ca9e4c6/extra.log)は各版 5,712 例で差なし。
  同一候補の全回帰には[終端 ORDER BY](HANDOFF.md#p1-terminal-aliases)の通常・DISTINCT、行あり・空入力の回帰を含む。
  [追加対照](.local-work/p0/p1-c25-signed/ca9e4c6/terminal.log)は別に各版で行順 48 例と計算式 4 例を確認し、
  誤った方向・列番号 3 例を検出した。外側の固定名の可視性や省略前の全キーの型検査が残り、
  §14.10 SR4・§16.17 SR5 は部分のまま。

### 次の確認点は §20.21 SR2・SR3 と §21.2 SR67

同じ入力アーカイブに[観測関数](.local-work/p0/p1-c25-signed/tree.c)を加えた別ビルドの
[PG18.7](.local-work/p0/p1-c25-signed/ca9e4c6/tree18.txt) と
[PG19.0](.local-work/p0/p1-c25-signed/ca9e4c6/tree19.txt) は 184 例で一致。合格根拠から除外した。
集約・型付きパラメーター等の 162 例で親子の型が一致し、20 例は子の単独照会が NULL 型、
開放プロパティ 2 例は参照と符号の型の範囲が異なる。実際の入力位置での補正を確認する。

`1e0 + -NULL` の和は FLOAT64、符号は DECIMAL(131072,0)、直下は NULL 型。SR1 の結果型から
入力型を逆算できない。`+NULL+1` と `+(NULLIF(NULL,1))+1` も、符号だけでは具体的な型を決められない。
後者の内側の 1 は比較用であり、展開後の結果の NULL への型供給元とは限らない。
SR67 と注 343 の一意な文脈、IA014 と ID085 の既定の NULL 許容 BOOL、SR3 の数値要件を分け、
型付き NULL・左右入替え・括弧・共有・反復を対照にする。受理時の符号と一次式の型一致は別に検査する。

### 同一候補の検証

[照合記録](.local-work/p0/p1-c25-signed/ca9e4c6/integrity.log)。Linux arm64、UTF-8、GC04・GG01。
Git 702 ファイルの内容とモード、補正済み ISO 索引、静的検査 48 件を確認。
各構成で対象 SQL 10、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件と構成別 Unicode 試験が通過。
skip・TODO なし。各版で台帳 3,651 行を再計算し、[前候補との変更](.local-work/p0/p1-c25-signed/ca9e4c6/bookworm/delta.json)は
§20.7 SR1・SR5 と §20.21 SR1・SR2 の根拠と試験参照に限定。適用範囲・判定は不変。

| PostgreSQL 18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（拡張に ICU を静的リンク）・Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,196 / 1,325 | 125 | 4 | 6 / 12 |

[部分判定](.local-work/p0/p1-c25-signed/ca9e4c6/open.csv)は個別 123 件と包括要件 2 件。
§24.2 の前提はモデルで合格 299・部分 57、意味論で合格 1,190・部分 123。`conformance_percent=null`。
[入出力の 807 方向](.local-work/p0/p1-c25-signed/ca9e4c6/routes.log)は標本 95、明示指定 27、要審査 685。
両版の Debian パッケージと実行用モジュールの一致と起動を確認。amd64、Dockerfile ビルド、Lean、Frama-C は今回未検証。
タグ作成・公開なし。証拠はこの Mac の Git 管理外。

- アーカイブ `ae9b3658cd3ff4cedc036bbe2b9c0e47a8dad252f46db214fca77a965ed5681e`
- [実行入力](.local-work/p0/p1-c25-signed/ca9e4c6/fingerprints) `dba88cb5df8247805182defd9b6c0b9fe94fc532e948d2444c1472b12bb1e13f`
- 審査入力 `2f807607522e0dac9bb96744f1d937a475b98907b0668ee819e09254ea2ccee0`
- [証拠一覧](.local-work/p0/p1-c25-signed/evidence.sha256) `929a2e33f1afd4c410b9e98b243a7f74edb9757b724e9e06610e930d61b742a3`

<a id="p1-choice-grouping"></a>
## P1 単純 CASE の内部条件、集約列と並ぶ RETURN と EXISTS（2026-12-26 JST）

`8e87718` から `codex/p1-plan-470e17a` で継続。ローカル main は `470e17a` のまま。
最終検証対象は `1f23b264c66a00eeb6771f3d3dd24975b1f6f472`（tree `aa74d7ba63ba2fc7a77e25dca9fe85bb0216615e`）。
**P1 は未達**。次は文書を含む作業ブランチ先端で [完了計画](docs/p1_plan_ja.md) の §20.21 SR2 を進める。

### §20.7 SR1・SR2 と §19.5

`64590ed`。COALESCE の末尾以外の各引数は、展開すると独立した IS NULL の入力にもなる。
`CASE COALESCE((NULL+NULL),1) WHEN = (NULL) THEN TRUE ELSE FALSE END` は
検索 CASE と同じく静的な `42000`。末尾の 1 も外の比較も、暗黙の述語に数値型を供給しない。
[プランナ](src/query/plan.c)で、セレクターの型推論を打ち切る前に内部の述語を検査する。
各 WHEN、カンマの後、NULLIF、算術式の内部、引数を圧縮した後も検査した。
末尾引数と他の WHEN が型を与え得る場合は分けて扱った。[回帰](test/sql/query_minimum.sql)の
`selector_choices` は拒否 672 例、520 個の先行 NULL を含む拒否 2 例と受理対照 21 例。

[両版の比較](.local-work/p0/p1-c23-selector/64590ed/compare.log)で、前回の 540 例のうち
72 例が新たに `42000` となり、受理 396 例の値も照合した。別の 3,456 例では 842 例を新たに拒否し、
成功 2,304 例とゼロ除算 144 例を維持。長い 384 例では 132 例を新たに拒否した。
LEFT・RIGHT の長さと内部の算術式の両方が不正な場合、[64 例](.local-work/p0/p1-c23-selector/64590ed/diag18.txt)のうち
24 例は算術の診断が先になった。長さに直接 `COALESCE(+NULL,NULL)` を指定した場合は従来の長さの
診断を維持した。全 64 例で SQLSTATE と DETAIL は不変。複数違反のメッセージ順は合格要件にしていない。
[既存の 5,712 例](.local-work/p0/p1-c23-selector/64590ed/extra.log)でも 8 例のセレクターを新たに拒否した。

### §14.11 SR10～11、§5.3.2.4 D4、§19.4、§20.7 SR5

`1f23b26`。固定 RETURN の `(NULL+NULL) AS v, COUNT(*) AS c` で、集約列 c の宣言型は v に
伝わらない。EXISTS でも各子の非集約列を共有前に検査する。集約関数の引数、各 MATCH の WHERE、
明示グループのキーにも静的検査を適用した。選択式の結果に入れ子がある場合は、外側の別の枝も
調べて型の供給元がないことを確かめてから診断する。長い選択式は圧縮前に確認する。
`grouped_null_inputs` は通常と未選択の EXISTS、空入力、DISTINCT、COUNT、型付き NULL、
外側の枝から数値型を得られる場合を含む。

[各版の配布物の比較](.local-work/p0/p1-c17-group/1f23b26/group.log)は次の通り。両版で全行が一致。
変更は成功から `42000` への 336 例のみ。成功のままの値・行数および到達時だけの `22012` を照合した。

| 調査 | 例数 | 新規拒否のうちフラグなし | GQ15 のみ | GQ15 と実装拡張 |
| --- | ---: | ---: | ---: | ---: |
| EXISTS の子、集約と射影 | 1,440 | 24 | 48 | 0 |
| RETURN と DISTINCT・整列 | 675 | 54 | 36 | 0 |
| 明示集約・非公開キー・列順 | 840 | 24 | 72 | 24 |
| 別の EXISTS・入れ子・長い式 | 240 | 54 | 0 | 0 |

GQ15 と PGGQL_GROUP_BY_EXPRESSION は追加対照。フラグなしの全例を個別規則の合格に換算しない。
[前候補の選択式・診断](.local-work/p0/p1-c17-group/1f23b26/compare.log)、
[算術・宣言型・EXISTS](.local-work/p0/p1-c17-group/1f23b26/extra.log) の結果は不変。
[終端 ORDER BY の追加対照](.local-work/p0/p1-c17-group/1f23b26/terminal.log)も各版で行順 48 例と計算式
4 例を確認し、意図的に変えた方向・列番号 3 例を検出。§14.10 SR4・§16.17 SR5 は引き続き部分。

### 次の確認点は §20.21 SR2

[検査記録](.local-work/p0/p1-c17-group/1f23b26/sr2.log)。配布用両版の
[29 式 × 3 形式 × 3 入力](.local-work/p0/p1-c17-group/positive.sql)は無フラグ。
無符号、単項 + と − の公開列で精度・位取り・NULL 許容性を個別に照合した。単位行、2 行、空入力で一致。
括弧が集約の構文を変えるため `+COUNT(*)` と `+(COUNT(*))` は区別する。

一方、`MATCH (n:N) RETURN +(CASE WHEN TRUE THEN n.v/2 ELSE NULL END) AS v` で、
符号なしの開放数値型の正確数成分の位取り 1000 が、符号を付けると 16383 に変わる。
COALESCE に積を入れた例では 2000 が 16383 になる。値の位取りと宣言は区別する。
[PG18.7](.local-work/p0/p1-c17-group/1f23b26/obs18.txt) と
[PG19.0](.local-work/p0/p1-c17-group/1f23b26/obs19.txt) で各 80 例中 36 例に差があった。
全例 GA04。通常の型検査用関数で複合型を表せなかったため、同じアーカイブの test/types.c に
[観測関数](.local-work/p0/p1-c17-group/observe.c)を追加した別ビルドで確認した。合格根拠には含めない。
`known_projection_exact_scale` と `known_exact_arithmetic_scale` の符号の扱いを照合する。
直接の商・積、単純 CASE、検索 CASE、COALESCE、未知の位取り、NULLIF、共有・反復を分け、
実際の一次式と符号を付けた親を検査する。未確定の文脈型と表現範囲は独立に扱う。

### 検証の記録

[64590ed](.local-work/p0/p1-c23-selector/64590ed/integrity.log) と
[1f23b26](.local-work/p0/p1-c17-group/1f23b26/integrity.log) を個別に、各候補の同じアーカイブで検証。
Git の 702 ファイルとモード、補正済み ISO 索引、実行用・審査用指紋を照合。静的検査 48 件。
Linux arm64、UTF-8、GC04・GG01。各構成で対象 SQL 10、単独 TAP 10、全 SQL 48、分離 23、
全 TAP 6 ファイル 248 件、構成別の Unicode 試験が通過。skip・TODO なし。
各版のログから規則台帳 3,651 行を再計算。
[最初の 5 規則](.local-work/p0/p1-c23-selector/64590ed/bookworm/delta.json) と
[次の 5 規則](.local-work/p0/p1-c17-group/1f23b26/bookworm/delta.json)は試験参照と根拠のみ変更。
適用範囲と判定は不変。

| PG18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（拡張に ICU を静的リンク）・Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,196 / 1,325 | 125 | 4 | 6 / 12 |

[部分 125 件](.local-work/p0/p1-c17-group/1f23b26/open.csv)は個別 123 件と包括要件 2 件。
§24.2 の前提はモデルで合格 299・部分 57、意味論で合格 1,190・部分 123。`conformance_percent=null`。
[最終候補の入力指紋](.local-work/p0/p1-c17-group/1f23b26/fingerprints)は実行用
`d57a9721a18da57296c0f8e9527bfc4372e5375428098229ef0b6cae4f9cbf52`、
審査用 `b9ca14a617fbbb51cd98d9c6dee22d8d9c71598e4141117165c9e87410db5a6e`。
両版で Debian パッケージと実行用ファイルを照合し起動を確認。amd64、Dockerfile のビルド、
P2 Lean、P3 Frama-C は未検証。タグ作成・公開なし。証拠一覧はこの Mac の Git 管理外にある。

- [64590ed](.local-work/p0/p1-c23-selector/evidence.sha256) `84f7ca0f22be870f65dd2c267c8a6e96d8fe3a22401cd469b8a2be722cc3c5a7`
- [1f23b26](.local-work/p0/p1-c17-group/evidence.sha256) `3d84b87c141fa38bc517ce71ab60b7d87a252dbb016d4a804b6eef9e3cee4bac`

<a id="p1-arithmetic-exists"></a>
## P1 数値演算の結果型、EXISTS と単純 CASE の静的検査（2026-12-26 JST）

`a5e10e4` から `codex/p1-plan-470e17a` で継続。最終検証対象は
`4848e030260f72ae2228dd76448b4c4c7c11ffe6`（tree `3cadda4846665ef5593b0d5449d85467f684556b`）。
ローカル main は `470e17a`。**P1 は未達**。文書を含む作業ブランチ先端から
[完了計画](docs/p1_plan_ja.md)の単純 CASE のセレクターを調べる。

### §14.10 SR4、§16.17 SR5 と数値式の宣言型

[終端の公開別名](HANDOFF.md#p1-null-inputs)の回帰 `terminal_aliases` を最終候補でも実行した。
`ORDER BY z DESC,z ASC,a` の方向は降順・昇順・昇順。通常・DISTINCT と空入力で、`RETURN z,a` は
列 1,1,2、`RETURN *` は展開後の a,z に対して 2,2,1。いずれも NODE,NODE,EDGE。
`RETURN z AS a,a AS z` は 2,2,1 で EDGE,EDGE,NODE。先の z の指定が優先される。
[配布物の対照](.local-work/p0/p1-c23-when/4848e03/terminal.log)も各版で行順 48 例と計算式併用 4 例が一致し、
方向・列番号の誤り 3 例を検出した。GA04・GQ14 は追加対照。書換え前の全キーと外側の固定名の
扱いが残るため、両規則は部分のまま。

- `4acfad1`。§20.21 SR1(a)・ID063 と §21.2 SR67(a) を照合した。片側の近似数から演算結果が
  FLOAT64 と決まる場合、`NULL=(NULL+1e0)` の比較側の NULL に NULL 許容 FLOAT64 を与える。
  [回帰](test/sql/query_minimum.sql)の `approximate_context` で直接比較、単純 CASE、NULLIF、
  反復 254～256 回の初項と末尾を検査した。`numeric_sites` でキーと RETURN の宣言を別々に観測。
  [各版の配布物](.local-work/p0/p1-c25-numeric/4acfad1/extra.log)で 1,740 例に比較型を新たに確認し、
  位取りの正しい 24 例と 1 だけ異なる 24 例を区別した。
  [§4.8.1 の入力 10・出力 3 方向](.local-work/p0/p1-c25-numeric/4acfad1/routes.log)を標本に加えた。
  全 807 方向のうち標本 95、明示指定 27、要審査 685。
- 算術式内の NULL の入力型は別問題。
  [修正前の計測用 PG18.7](.local-work/p0/p1-c25-numeric/obs/peer.txt)で `NULL*(1/1)` の NULL に
  具体的な宣言がなく、積の位取りは 1000。`NULLIF(1/1,1/1)*(1/1)` は 2000、
  `CAST(NULL AS DECIMAL(6,3))*(1/1)` は 1003。ID063～067 の結果規則から入力型を逆算せず、
  片側だけに数値の宣言がある場合、型タグのないホスト入力、実行時に差し替える演算は保留した。

### 条件の出現ごとの検査

- `bc7e4b8`。§5.3.2.4 D4、§19.4、§20.7 SR1、§20.21 SR3。固定パターンの
  `EXISTS { RETURN NULL=(NULL+NULL) AS h }` の子を共有前に検査する。WHERE、未選択の枝、空入力、
  520 個の先行式の後でも `42000`。型が正しい `1/0` は評価時だけ `22012`。
  [各版の子問合せ 936 例](.local-work/p0/p1-c17-exists/bc7e4b8/extra.log)で 648 例を新たに拒否、
  成功 280 例とゼロ除算 8 例は不変。別の対照で 16 例を新たに拒否し、選択式を含む 432 例で
  FLOAT64 の比較型を確認した。`NULLIF(NULL,1e0)+1` の比較相手は結果型の根拠に含めない。
  集約・折り畳み・大規模な子の全経路は未確認。
- `4848e03`。§20.7 SR2(c,e,g)（Cor.1）、§19.3、§21.2 SR67、§20.21 SR3。
  `CASE NULL WHEN = (NULL+NULL) THEN TRUE ELSE FALSE END` は検索 CASE と同じく `42000`。
  他の WHEN も見て型の供給元がない場合だけ拒否する。入れ子の真理値、独立した EXISTS との併用、
  連続 MATCH の各 WHERE を含む。`when_arithmetic` は拒否 320 例と受理対照 7 例。
  複数の WHEN が異なる型を与える場合の宣言は保留した。
  [配布物の各版 5,712 例](.local-work/p0/p1-c23-when/4848e03/extra.log)のうち、1,440 例の調査で
  新たに 128 例を拒否（セレクター 48、入れ子 48、連続 MATCH 28、EXISTS 併用 4）。
  成功 852、`42000` が 480、`22012` が 108。別の比較対照でも 12 例と 8 例を新たに拒否した。

### 次の再現例

[追加の 540 例](.local-work/p0/p1-c23-when/4848e03/compare.log)は
[PG18.7](.local-work/p0/p1-c23-when/4848e03/compare18.txt) と
[PG19.0](.local-work/p0/p1-c23-when/4848e03/compare19.txt) で一致した。
`CASE COALESCE((NULL+NULL),1) WHEN = (NULL) THEN TRUE ELSE FALSE END` は単位行で FALSE。
検索 CASE の条件を `COALESCE((NULL+NULL),1)=(NULL)` にすると `42000`。
先頭引数が `-NULL`、代替が 1e0、展開した検索 CASE がセレクター、WHEN IS NULL、空入力、2 行でも差がある。
直接の述語・検索 CASE は 72 例を拒否、対応する単純 CASE 側は 72 例を受理した。いずれもフラグなし。
末尾引数や型付き NULL 等の対照 396 例は受理。判定を上げない。
[プランナ](src/query/plan.c)の `resolve_scalar_comparison_nulls` と `check_nested_choice_null_signs` で
セレクターと各 WHEN 内の独立した条件をどこまで検査しているか調べる。

### 検証の記録

[4acfad1](.local-work/p0/p1-c25-numeric/4acfad1/integrity.log)、
[bc7e4b8](.local-work/p0/p1-c17-exists/bc7e4b8/integrity.log)、
[4848e03](.local-work/p0/p1-c23-when/4848e03/integrity.log) は各候補ごとに同一アーカイブで検証。
Git の 702 ファイルとモード、補正済み ISO 索引、実行用・審査用指紋を照合。静的検査 48 件。
Linux arm64、UTF-8、GC04・GG01。各構成で対象 SQL 10、単独 TAP 10、全 SQL 48、分離 23、
全 TAP 6 ファイル 248 件、構成別の Unicode 試験が通過。skip・TODO なし。3,651 行の台帳を
各版のログから再計算した。`c2fc9ef` から順に 10、7、[3 規則](.local-work/p0/p1-c23-when/4848e03/bookworm/delta.json)
の根拠・試験参照のみ変化し、適用範囲・判定は不変。

| PG18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（拡張に ICU を静的リンク）・Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,196 / 1,325 | 125 | 4 | 6 / 12 |

[部分 125 件](.local-work/p0/p1-c23-when/4848e03/open.csv)は個別 123 件と包括要件 2 件。
§24.2 の前提はモデルで合格 299・部分 57、意味論で合格 1,190・部分 123。`conformance_percent=null`。
[最終候補の入力指紋](.local-work/p0/p1-c23-when/4848e03/fingerprints)は実行用
`2d109cb02b0721ddc3996ca003bf98f7cbf6d536e8be760bae34cb61243061d2`、
審査用 `d69643e0a71e4b300908eaa422a168ee7d28177f62560c56a02a28104d0eaf3e`。
両版で Debian パッケージと実行用ファイルを照合し、起動を確認。amd64、Dockerfile のビルド、
P2 Lean、P3 Frama-C は未検証。タグ作成・公開なし。この Mac の Git 管理外の証拠一覧と SHA-256 を以下に示す。

- [4acfad1](.local-work/p0/p1-c25-numeric/evidence.sha256) `d6c526cc603d405486ae86c371fdcfe1739c7ea63dbc210c44475cd2bba342d4`
- [bc7e4b8](.local-work/p0/p1-c17-exists/evidence.sha256) `d471979509b74dca9dcda02244d66c4502c5880d7703a7ed3aee4e13ea437f07`
- [4848e03](.local-work/p0/p1-c23-when/evidence.sha256) `f6058f0259f0bd475867a183caf1e8ab6b0a2fcf5ddf4878cd36cd91550dff42`

<a id="p1-null-inputs"></a>
## P1 終端 ORDER BY の再検証と数値入力の型（2026-12-26 JST）

`b2d36a9` から `codex/p1-plan-470e17a` で継続。最終検証対象は
`c2fc9ef00e3fabe7d5dfd3aaadb366e435525d69`（tree `9e5955190aad01fd4776feecbeb31289c9278cb4`）。
ローカル main は `470e17a`。**P1 は未達**。再開時は文書更新を含む作業ブランチ先端から
[完了計画](docs/p1_plan_ja.md)の §20.21 の片側だけに数値の宣言がある場合を調べる。

### §14.10 SR4 と §16.17 SR5

`048ec7e` 以降の [公開別名の修正](HANDOFF.md#p1-terminal-aliases)を含む最終候補で、
[回帰](test/sql/query_minimum.sql) `terminal_aliases` の 64 例を再実行。通常・DISTINCT、行あり・空入力で
[キーの型](test/types.c)と行順を検査した。`f0ef264` と `32c1ca6` の修正により、計算式と併用するときも
展開後の公開列から宣言型を取得できる。値が同じ 1 でも正確数の位取り 0 と 1000、NULL 不可と可を区別した。

| `MATCH (z)-[a]->()` と `ORDER BY z DESC,z ASC,a` の間 | 公開順 | 列番号 | 宣言型 |
| --- | --- | --- | --- |
| `RETURN z,a` | z,a | 1,1,2 | NODE,NODE,EDGE |
| `RETURN *` | a,z | 2,2,1 | NODE,NODE,EDGE |
| `RETURN z AS a,a AS z` | a,z | 2,2,1 | EDGE,EDGE,NODE |

方向は DESC,ASC,ASC。先頭の指定が優先され、z が同値なら a の昇順で決まる。
[最終配布物の追加対照](.local-work/p0/p1-c23-recursive/c2fc9ef/terminal.log)は両版各 48 例の行順が一致。
方向・列番号を誤らせた各版 3 例の不一致を検出し、計算式を含む各 4 例も確認した。
GA04・GQ14 は追加対照。外側の固定名と §4.8.1 の関係、物理的に省略されたキーを含む
書換え前の全出現は未確定。両規則とも部分判定を維持した。

### 長さ・算術式・入れ子の条件

- `6053144`。[変更前の計測用ビルド](.local-work/p0/p1-c26-length/obs/inner.log)で、
  LEFT の長さの裸・括弧付き NULL は内部の NULL 型、`+NULL` は外側だけが DECIMAL(131072,0) だった。
  [修正前の回帰](.local-work/p0/p1-c26-length/before/regression.diffs)では裸の NULL を受理した。
  §20.24 の長さは数値式。§20.21 SR2～3、§21.2 SR67 と ID085 に従い、数値という制約や符号だけで
  宣言型を決められないときは既定の NULL 許容 BOOLEAN が数値条件を満たさず `42000` になる。
  `gql.request` が対象。数値型の NULL で実行時の挙動を調べる試験は `NULLIF(1,1)` に変更した。
  GA05・GV07・GV35 は追加対照。`slice_context` で整列と射影を検査し、
  [既定処理](test/conformance/site-defaults.csv)に入力 4・出力 2 方向を追加。
  [両版の追加実測](.local-work/p0/p1-c26-length/6053144/extra.log)は各 540 例中 248 例で新たに静的拒否。
- `291e37f`。§20.21 SR1～3 の二項演算で、どの入力にも型を決める文脈がない場合も同様に扱う。
  [修正前](.local-work/p0/p1-c25-dyadic/before/regression.diffs)は `RETURN NULL+NULL` を受理した。
  `dyadic_nulls` で四則演算、比較、集約、空入力を検査。加算・乗算の 254～256 回の境界で
  数値を先頭・末尾に置き、キーと射影の両方で計算のまとめ方と宣言型を確認した。
  [追加実測](.local-work/p0/p1-c25-dyadic/291e37f/extra.log)では各版 666 例中 324 例を新たに拒否。
  一方、`COALESCE(1,NULL+NULL,2)` と再帰的な CASE 展開の受理に 9 組の差が生じた。
- `c2fc9ef`。§19.5・§20.7 SR1(b)～(d)・SR5・§21.2 SR67 に従い、実行されない枝でも
  末尾以外の COALESCE 引数から生じる NULL 判定を結果の型と独立に検査する。
  `COALESCE(NULLIF(-NULL,1),2)` の最初の判定で、後続の 2 や比較の 1 から
  NULLIF の暗黙の ELSE に型を伝えない。末尾の `COALESCE(1,NULLIF(-NULL,1))` も対照にした。
  [修正前](.local-work/p0/p1-c23-recursive/before/before.log)と `recursive_choice_inputs` を照合した。
  [両版の追加実測](.local-work/p0/p1-c23-recursive/c2fc9ef/extra.log)で各 378 組の行数・診断の差は 0。
  上記 9 組も一致。全値と全宣言型の一致まで示す検査ではない。

### 同一候補の検証

[6053144](.local-work/p0/p1-c26-length/6053144/integrity.log)、
[291e37f](.local-work/p0/p1-c25-dyadic/291e37f/integrity.log)、
[c2fc9ef](.local-work/p0/p1-c23-recursive/c2fc9ef/integrity.log) を個別に検証した。
各候補で Git の 702 ファイルとアーカイブを照合。Linux arm64、UTF-8、GC04・GG01。
補正索引が一致し、静的検査 48 件が通過。各構成で対象 SQL 10、単独 TAP 10、全 SQL 48、
分離 23、全 TAP 6 ファイル 248 件、構成別 Unicode 試験が通過。skip・TODO なし。
各版のログで台帳 3,651 行を再計算。`44b395c` から順に 13、8、[7 規則](.local-work/p0/p1-c23-recursive/c2fc9ef/bookworm/delta.json)
の根拠または試験参照が変わった。適用範囲と判定に変更なし。

| PG18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（拡張に ICU を静的リンク）・Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,196 / 1,325 | 125 | 4 | 6 / 12 |

[部分判定 125 件](.local-work/p0/p1-c23-recursive/c2fc9ef/open.csv)は個別 123 件と包括要件 2 件。
§24.2 の前提はモデルで合格 299・部分 57、意味論で合格 1,190・部分 123。`conformance_percent=null`。
[最終候補の入力指紋](.local-work/p0/p1-c23-recursive/c2fc9ef/fingerprints)は実行用
`286882c62ccd9d581b5a10e75ea592441d37de8cea90fb3d6570f34bedc504b3`、
台帳用 `224de5b19160d20aa54aa1086f616cce52ded6ed878c00a81e9f4186c3b9ef09`。
両版で Debian パッケージと実行用ファイルを照合した。amd64、Dockerfile のビルド、P2 Lean、
P3 Frama-C は未検証。タグ作成・公開なし。以下はこの Mac の Git 管理外の証拠一覧と SHA-256。

- [6053144](.local-work/p0/p1-c26-length/evidence.sha256) `1dd6111087a68481ff6be0c55f9b77e2e9ae8b69a3362484767539d12e1cda88`
- [291e37f](.local-work/p0/p1-c25-dyadic/evidence.sha256) `314aa734da8d36b820d040a0b8c29d16077ad5ed0402730dbc75d5892ffe1ffe`
- [c2fc9ef](.local-work/p0/p1-c23-recursive/evidence.sha256) `6f351aac6c85a9b6a93d0b3db2b3e9e2e0560fb9d7d259b176a1939776a9693e`

### 次の確認点

最終配布物の [PG18.7](.local-work/p0/p1-c23-recursive/c2fc9ef/decl-18.txt) と
[PG19.0](.local-work/p0/p1-c23-recursive/c2fc9ef/decl-19.txt) で各 12 式を 2 行と空入力で検査。
キーと RETURN の宣言が一致し、位取りを 1 だけ増やした各 24 例の期待値をすべて検査で退けた。
`NULL*(1/1)` は NULL 許容 DECIMAL(132072,1000)、`NULLIF(1/1,1/1)*(1/1)` は
DECIMAL(133072,2000)、`CAST(NULL AS DECIMAL(6,3))*(1/1)` は DECIMAL(132075,1003)。
この実測は結果の宣言に限る。§20.21 SR1～3 と §21.2 SR67、ID063～067・ID085 を照合し、
NULL 自身に具体型を与える条件を確定する。共有される算術式と、長さが NULL になり得る場合の
§20.24 SR1 と GR1(c) の関係も部分に残す。

<a id="p1-string-replay"></a>
## P1 文字列連結と部分文字列の宣言型（2026-12-26 JST）

`260feca` から `codex/p1-plan-470e17a` で継続。最終検証対象は
`44b395c3898ea768f545faf9171c736726e554e0`（tree `24983b021c8557db81c5d307da0f9e3708480238`）。
ローカル main は `470e17a`。**P1 は未達**。次は文書更新を含む作業ブランチの先端から、
[完了計画](docs/p1_plan_ja.md)の §20.24 の長さ引数と §21.2 SR67 の照合を進める。

### 終端の公開別名の再確認

[公開別名の修正](HANDOFF.md#p1-terminal-aliases)を含む `44b395c` で、通常・DISTINCT、行あり・空入力を含む
`terminal_aliases` 64 例を再実行した。`MATCH (z)-[a]->() RETURN * ORDER BY z DESC,z ASC,a` は
公開順 a,z、列番号 2,2,1、方向 DESC,ASC,ASC、宣言型 NODE,NODE,EDGE。
同名を逆方向で繰り返しても先頭が優先され、同値なら a の昇順で決まる。
[両版の配布物](.local-work/p0/p1-c26-replay/44b395c/terminal.log)でも各 48 例の行順が一致。
方向または列番号を誤らせた 3 例は型検査に失敗し、計算式を含む 4 例は通過した。
GA04・GQ14 は追加対照。§14.10 SR4 と §16.17 SR5 は部分のまま。

### §20.23・§16.17 SR5・§14.10 SR4

- `ee058b3` の [パーサー](src/query/parse.c) は、右辺を走査中に CASE に達したとき、
  そこまでに繰り返した項だけをまとめる。CASE の条件・結果とその後の連結は通常どおり解析する。
  従来は前半だけなら 512 項に収まり、後続の CASE に必要な余裕がなくなる場合があった。
  [修正前の回帰](.local-work/p0/p1-c5-strings/before/regression.diffs)では `54000`。
  [配布物の対照](.local-work/p0/p1-c5-strings/ee058b3/extras.log)は両版各 504 例。
  零行と 2 行、整列だけ、射影だけ、両方を比較した。252～255 回の連結で起きた 96 件の拒否を解消した。
- 同じ式でも空白の違いで繰り返し部分をまとめる単位が変わる。
  [プランナ](src/query/plan.c) は格納形式が異なるとき、元の各項を末尾から照合する。
  親の NULL 判定から外れる括弧を越えない。[回帰](test/sql/query_minimum.sql) `concat_order` は
  RETURN DISTINCT と ORDER BY の式を入れ替え、空白の差を受理し、項数・順序・値・括弧の差を拒否。
  GQ14 の追加対照。外側の固定名の扱いと最適化前の全出現の検査は未確定で、両規則は部分を維持した。
- `string_sites` の [型検査](test/types.c) は左結合の中間型、各辺の NULL 許容性、長さ 0～131072、
  両側の CASE から呼ぶ EXISTS の別々の出現と入力を確認。式の子は計画上の木から型を再照会し、
  まとめられた文法上の中間処理はテストで再現した。子の実体単位表を外側の表の証拠にはしていない。
  [既定処理](test/conformance/site-defaults.csv)に入力 9・出力 6 方向を追加。連結と大文字・小文字変換の
  結果型は明示指定。807 方向の内訳は標本 76、明示指定 27、要審査 704。§4.8.1 D3・D4・D6・D8・D9 は部分。

### §20.24 SR1・§4.17.4.3 と IW022

- `44b395c` の [長さの判定](src/query/plan.c)では、固定の算術式をまとめて評価する場合も
  先頭と右辺の入力をたどり、成功時に数値が得られるかを確認する。計算順・実行時の例外・
  CHAR_LENGTH 自体の NULL 許容 INT32 は変更していない。共有 EXISTS から演算を差し替える場合は対象外。
- `slice_lengths` は `LEFT('ab',CHAR_LENGTH('x')…)` と RIGHT を使い、`+0`・`-0`・`*1` が
  253 回なら通常の式、254 回ならまとめた式になることをキー・射影の両方で直接検査。
  [修正前](.local-work/p0/p1-c26-replay/before/regression.diffs)は同値でも宣言型の照合に失敗した。
  [最終配布物の追加実測](.local-work/p0/p1-c26-replay/44b395c/extras.log)では両版各 240 例中 96 例、
  右辺の追加対照 144 例中 24 例で NULL 許容性が修正され、値は一致。実際に到達したゼロ除算 6 例は
  `22012` のまま。長さが NULL になり得る場合に、元の文字列の宣言型を引き継ぐ SR1 と GR1(c) を
  どう両立するかは未確定。
  長さの NULL による結果と、NULL 不可の型への代入を区別し、部分判定を維持した。

### 同一候補の検証

[連結の候補 ee058b3](.local-work/p0/p1-c5-strings/ee058b3/integrity.log)と
[最終候補 44b395c](.local-work/p0/p1-c26-replay/44b395c/integrity.log)を個別に検証した。
各候補で Git の 702 ファイルをアーカイブと照合。Linux arm64、UTF-8、GC04・GG01。
補正索引が一致し、静的検査 48 件が通過。各構成で対象 SQL 9、単独 TAP 10、全 SQL 48、
分離 23、全 TAP 6 ファイル 248 件、構成別 Unicode 試験が通過。skip・TODO なし。
各版で台帳 3,651 行を再計算。`c978e57` から `ee058b3` で 15 規則、
`ee058b3` から `44b395c` で [5 規則](.local-work/p0/p1-c26-replay/44b395c/bookworm/delta.json)の
試験参照または根拠を更新。適用範囲と判定に変更なし。

| PG18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（拡張に ICU を静的リンク）・Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,196 / 1,325 | 125 | 4 | 6 / 12 |

最終候補の [部分判定 125 件](.local-work/p0/p1-c26-replay/44b395c/open.csv)は個別 123 件と包括要件 2 件。
§24.2 の前提はモデルで合格 299・部分 57、意味論で合格 1,190・部分 123。`conformance_percent=null`。
[最終候補の入力指紋](.local-work/p0/p1-c26-replay/44b395c/fingerprints)は実行用
`da974cd0615f83945fca6374d207ab6f19f81539f9c7deec03322e12e9fbe2dc`、
台帳用 `cfeb035364fa03d36d0233daa5b0cff08f71b96c23693355e7c0ccb5039398b3`。
両版の Debian パッケージと実行用ファイルを照合し、最終候補で連結の追加対照各 1,050 件も再実行した。
amd64、Dockerfile のビルド、P2 Lean、P3 Frama-C は未検証。タグ作成・公開なし。

この Mac の Git 管理外の証拠一覧を再照合した。各一覧の SHA-256 は以下のとおり。

- [ee058b3](.local-work/p0/p1-c5-strings/evidence.sha256) `a72f04afd4e1d9a41a3ff0088f04f86ebe192611c61f82e473468583dd18af18`
- [44b395c](.local-work/p0/p1-c26-replay/evidence.sha256) `1fdd05de94956a6c8e50327c89b6b479e4c33eafb15b94020324b57a0ec492b4`

### 次の確認点

[両版で同じ結果の 48 例](.local-work/p0/p1-c26-replay/44b395c/contrast-18.txt)では、匿名 MATCH の
`ORDER BY +NULL` と `COUNT(+NULL)` は `42000`。同じ式を LEFT・RIGHT の長さにすると受理された。
`-(NULL)` も同様。INT32 に CAST した NULL は受理、BOOL は拒否された。
[整列と RETURN の 180 例](.local-work/p0/p1-c26-replay/44b395c/lengthnull-18.txt)は戻り値と一部の結果型を
確認したもの。NULL 自身に付いた宣言型は未確認。§20.21 SR2～3、§20.24、§21.2 SR67 と ID085 を照合し、
数値型という制約、宣言型が決まる相手、文脈がない場合を区別する。型付き NULL は追加機能の対照。
ID085 の既定型 BOOLEAN が適用されるなら静的エラーが予想される。
裸・括弧付きの受理を期待する既存試験と、数値型が明らかな `NULLIF(1,1)` を対照にする。
[この調査](.local-work/p0/p1-c26-replay/44b395c/extra-next.log)はまだ 4 構成での判定に含めていない。

<a id="p1-common-values"></a>
## P1 整列キーと RETURN の宣言型（2026-12-26 JST）

`3e28336` から `codex/p1-plan-470e17a` で継続。検証対象は `c978e5791b9515039968d513d21ce0694bb12ceb`
（tree `e7d6b027c7cb30511f892fb00303805a588fc601`）。ローカル main は `470e17a`。
**P1 は未達**。次は文書更新を含む作業ブランチ先端から [完了計画](docs/p1_plan_ja.md)の
§20.23 に進む。P2 Lean と P3 Frama-C、タグ作成・公開は進めていない。

### §14.10 SR4、§16.17 SR5 と §4.8.1

- [終端キーの修正](HANDOFF.md#p1-terminal-aliases)を含む候補で `terminal_aliases` の 64 例を再実行した。
  `ORDER BY z DESC,z ASC,a` では最初の z が優先され、同値なら a の昇順が効く。
  `MATCH (z)-[a]->() RETURN *` で公開列は a,z、キーの列番号は 2,2,1、型は NODE、NODE、EDGE。
  同じ見出しの `RETURN z AS a,a AS z` では EDGE、EDGE、NODE。
  [両版の配布物](.local-work/p0/p1-c5-values/c978e57/extras.log)でも通常・DISTINCT・空入力を含む
  48 例の実際の行順を照合。方向・列番号を誤らせた検査 3 例は失敗し、計算式との混在 4 例は通過。
  GA04・GQ14 は追加対照。外側の固定名の扱い、短縮前の全出現については未確定で両規則は部分。
- [回帰](test/sql/query_minimum.sql) `common_value_sites` は匿名・名前付き、必須・OPTIONAL、
  一致・不一致の 6 問でキーと公開列を 32 組比較。値が同じ 1 でも尺度 0 と 1000、同じ x でも
  NULL 不可と可を別々に検査した。ノードと辺は OPTIONAL の一致時も NULL 許容。
  [型検査](test/types.c)ではキーに補正したレコードと実体単位表、RETURN 項目に元のレコードと
  順序付き表を使った。計画から得た式の型に対し、中間の既定処理はテスト側で再現した。
  [入出力の経路](.local-work/p0/p1-c5-values/c978e57/routes.log)は 10 組 20 方向を追加。
  807 方向のうち標本 61、明示指定 27、要審査 719。§4.8.1 の 5 規則は部分判定を維持した。

### §20.11 の追加対照

- 閉鎖グラフで `(CASE WHEN TRUE THEN n ELSE n END).word` の宣言型が、
  キーと公開列の両方で STRING(12) から ANY に失われていた。
  [修正前](.local-work/p0/p1-c5-values/before/regression.diffs)は独立に指定した宣言型との比較で失敗。
  [プランナ](src/query/plan.c)は同じ種類の全候補で一致する宣言型を保持し、SQL 側の JSONB は維持する。
  `computed_property_sites` は各グラフで 7 式 × 3 入力を検査。一部だけにある属性は ANY のまま。
  開放グラフは IV011。閉鎖グラフ GG02 の結果を最低適合の合格数に加えていない。
- **未修正の GG02**。所有者が NULL で NOT NULL 属性を読む場合、§20.11 GR3(a)(ii) と Cor.1 の
  22G03 に対し NULL が返る。[宣言型](.local-work/p0/p1-c5-values/c978e57/decl-18.txt)は NOT NULL。
  [両版の追加対照](.local-work/p0/p1-c5-values/c978e57/other.log)で各 45 例中 18 例。
  [修正前の PG18.7](.local-work/p0/p1-c5-values/prev_mat.txt)と結果は同じ。直接参照と計算式の双方にあり、
  GG01 の IV011 は NULL 許容なのでこの条件に該当しない。
- [次の文字列対照](.local-work/p0/p1-c5-values/strings.sql)は配布物 2 版で各 20 例。
  匿名 MATCH の 16 例は両方の gql.flag で指摘なし。型付き NULL の 4 例は GA05。
  4 構成での回帰登録と個別の規則判定はまだ行っていない。

### 同一候補の検証

[検証記録](.local-work/p0/p1-c5-values/c978e57/integrity.log)と
[実行・台帳の入力指紋](.local-work/p0/p1-c5-values/c978e57/fingerprints)を照合。
Git の 702 ファイルが一致したアーカイブを各構成で使用。Linux arm64、UTF-8、GC04・GG01。
補正索引一致、静的検査 48 件通過。各構成で対象 SQL 9、単独 TAP 10、全 SQL 48、分離 23、
全 TAP 6 ファイル 248 件、構成別 Unicode 試験が通過。skip・TODO なし。
各版のログから台帳 3,651 行を再計算。`8e5a7d2` との差は 7 規則の試験参照と、うち 6 規則の根拠。
適用範囲と判定に変更なし。両版の Debian パッケージと実行用ファイルも照合した。amd64 と Dockerfile のビルドは未検証。

| PG18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（拡張に ICU を静的リンク）・Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,196 / 1,325 | 125 | 4 | 6 / 12 |

[部分判定](.local-work/p0/p1-c5-values/c978e57/open.csv)は個別 123 件と包括要件 2 件。
§24.2 のモデルは前提 57 件、意味論は前提 123 件が部分。`conformance_percent=null`。
この Mac の Git 管理外の [証拠一覧](.local-work/p0/p1-c5-values/evidence.sha256) の SHA-256 は
`ce03fd49cf2da721457eb95aa6cded58d91423cb046a6810a0297931fdf5c02e`。

<a id="p1-sort-prefixes"></a>
## P1 MATCH を挟む ORDER BY（2026-12-26 JST）

`f538c68` から `codex/p1-plan-470e17a` で再開。検証対象は `8e5a7d257a3df3f314ad2da6b9986ff870bd17c1`
（tree `2a29d7f42d05647bcdb3f9f71faa782cd4a58e58`）。ローカル main は `470e17a`。
**P1 は未達**。次は作業ブランチの文書更新を含む先端から、[完了計画](docs/p1_plan_ja.md)の
§4.8.1 と §20.1 の宣言型の継承を調べる。C5 と C19 の共通部分で、整列キーと RETURN が
同じ誤った型を返した場合も検出できる期待値を用意する。

### §16.17 SR5(c)～(e)

- §14.4、§15.1、§16.3 と照合。2 回目の整列は新しい MATCH の出力を受ける。
  直前が OPTIONAL なら新しい列は一致行でも NULL 許容。必須 MATCH に再登場する n は
  NULL 不可になり、再登場しない先行の e は元の宣言を保つ。不一致で NULL を補った行と
  入力自体が空のときを区別した。この範囲では実装の誤りは再現せず、製品コードの変更はない。
- [回帰](test/sql/query_minimum.sql) `prefix_sort_keys` は 7 条件 × 3 構成 × 通常・相関の 42 例と
  非相関の後続名拒否 21 例。2 回目が入力末尾の場合と、さらに MATCH が続く幅 127・132 の場合を比較。
  同じ EXISTS が受け取る補正済みレコードは 1 回目が p,n,e、2 回目は b,f も含む。相関時の p は固定名。
  [型検査](test/types.c)は各回の実体単位表を EXISTS の子で確認し、直接参照、MIN・MAX、CASE、
  COALESCE を含む 7 キーと 9 キーを照合。`anonymous_sort_keys` にも間に MATCH を挟む対照 2 例を追加。
- まとめた計画では中間の全キーに完全なレコードを保持しない。子の入力とキーの宣言型は検査したが、
  子がないキーの一時的な入力をすべて直接確認できたわけではない。書換え前の全出現も未確認。
  [台帳](test/conformance/order-decisions.csv)の §16.17 SR5 は部分判定を維持した。
  別の隔離ビルドで 2 回目のキーを 1 回目のレコードで束縛すると [型照合が失敗](.local-work/p0/p1-c19-prefix/mutation/regression.diffs)した。
  意図的な変更は候補に含めていない。

### 検証と次の確認点

`8e5a7d2` の [検証記録](.local-work/p0/p1-c19-prefix/8e5a7d2/integrity.log)。Git の 702 ファイルを
照合した同一アーカイブを使用。Linux arm64、UTF-8、GC04・GG01。補正索引一致、静的検査 48 件。
各構成で対象 SQL 9、単独 TAP 10、全 SQL 48、分離 23、全 TAP 6 ファイル 248 件、構成別 Unicode 試験が通過。
skip・TODO なし。[入力指紋](.local-work/p0/p1-c19-prefix/8e5a7d2/fingerprints)を照合し、
各版のログから台帳 3,651 行を再計算。前回の `32c1ca6` との差は §16.17 SR5 の根拠と試験参照だけ。

| PG18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（拡張に ICU を静的リンク）・Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,196 / 1,325 | 125 | 4 | 6 / 12 |

[残件](.local-work/p0/p1-c19-prefix/8e5a7d2/open.csv)は個別 123 件と包括要件 2 件。
`conformance_percent=null`。両版で Debian パッケージと実行用ファイルのモジュールと動作も照合。
Dockerfile 全体と amd64 は未検証。統合、push、タグ作成、公開なし。

- 両版の配布用モジュールで [後続名の参照](.local-work/p0/p1-c19-prefix/8e5a7d2/extras.log) 68 例は
  `42000` と該当の変数名を確認。同じ式を導入後だけに置いた 68 例は受理。
  [配置の追加対照](.local-work/p0/p1-c19-prefix/8e5a7d2/placement.log)では、匿名の中間 MATCH による行数の違いと、
  2 回の LIMIT で選択する ID およびその後の行の重複を照合した。LIMIT は GQ13、名前付きの対照は GA04 を伴う。
- [別ビルドの調査](.local-work/p0/p1-c19-prefix/compare.sql)では両版で各 262 例の非集約キーと
  RETURN の宣言型が一致。共通の型推論を独立に証明するものではない。追加対照と別ビルドは
  4 構成の合格数に加えていない。[式への経路](.local-work/p0/p1-c19-prefix/8e5a7d2/sort-routes.txt)は
  補正済み BNF の一部を抽出したもの。各分岐の適用条件を再確認する。
- この Mac の Git 管理外の [証拠一覧](.local-work/p0/p1-c19-prefix/evidence.sha256) の SHA-256 は
  `90fe95a62fc7d0a7e28c616ff5ddcf8d898c97e3b02431516d5f49fa37133982`。

<a id="p1-terminal-aliases"></a>
## P1 終端 ORDER BY の公開別名（2026-12-26 JST）

`048ec7e` から `codex/p1-plan-470e17a` で再開。製品候補は `32c1ca6f1f1f8d9202107c3bc1f322944a59975a`
（tree `57219752fade704fd3bd0d95abc4c5524d135ef5`）。ローカル main は `470e17a` のまま。
**P1 は未達**。再開時は文書更新を含む作業ブランチ先端から [完了計画](docs/p1_plan_ja.md)の C19 を進める。
次は §16.17 SR5(c)～(e) で、間に MATCH を挟む 2 回の整列の入力レコード、実体単位表、宣言型を確認する。

### 宣言型の修正

- §14.10 SR4(c) と §14.11 SR6 に従い、公開列を展開してから名前を解決する。通常の非集約では
  入力の補助列が見え、GROUP BY のない DISTINCT では公開別名に限る。補助列は結果には出ない。
  §16.17 SR5 と GR1 では方向の省略はそのキーだけ ASC。同じ別名を逆方向で再指定しても最初の
  指定が優先され、その値が等しいときは次の異なるキーで決まる。
- `MATCH (z)-[a]->() RETURN * ORDER BY z DESC,z ASC,a` の公開列は `a,z`。計画上の列番号は
  2,2,1 で順に NODE、NODE、EDGE。明示の `RETURN z,a` は 1,1,2。`RETURN z AS a,a AS z` は
  2,2,1 で EDGE、EDGE、NODE。列番号は実装上の検査。末尾の重複指定を物理的に省く場合は、
  残ったキーと実際の行順を照合し、省かれた式の型確認は未判定とした。
- [修正前の計画](.local-work/p0/p1-c19-terminal/trial1/inspect.log)では公開列とキーのレコードに
  宣言型があっても式の型照会だけが NULL 許容の ANY を返した。
  [空の明示列](.local-work/p0/p1-c19-terminal/before/numeric.log)と
  [空の DISTINCT の星印](.local-work/p0/p1-c19-terminal/before/star.log)で新しい型検査が失敗。
  `f0ef264` で SQL 型が未設定の別名を修正したが、
  [計算式を含む場合](.local-work/p0/p1-c19-terminal/probe2/mixed.log)は SQL 型が設定されるため、
  `z DESC,z ASC,a+1` の z が両版で ANY のままだった。
  `32c1ca6` の [プランナ](src/query/plan.c)は、変数が補正後のレコードにあればその宣言型を使う。
  公開行の並びや物理キーの短縮処理は変更していない。
- [回帰](test/sql/query_minimum.sql) `terminal_aliases` と [型観測](test/types.c)で通常・DISTINCT、
  行あり・空入力の 64 例を検査。匿名の正確数型は値が同じでも尺度 0 と 1000、NULL 不可と可を区別。
  名前付き MATCH は GA04、計算式は GQ14 の追加対照。§14.10 SR4 は外側の固定名と §4.8.1 との関係、
  §16.17 SR5 は未確認の式の書換えが残り、[両規則](test/conformance/order-decisions.csv)とも部分判定。

### 最終候補の検証

`32c1ca6` の [検証記録](.local-work/p0/p1-c19-terminal/32c1ca6/integrity.log)。
Git の 702 ファイルと照合したアーカイブから各構成を作成。Linux arm64、UTF-8、GC04・GG01。
補正索引が一致し、静的検査 48 件が通過。各構成で対象 SQL 9、単独 TAP 10、全 SQL 48、分離 23、
全 TAP 6 ファイル 248 件と構成別の Unicode 試験が通過。skip・TODO なし。
[実行・台帳の入力指紋](.local-work/p0/p1-c19-terminal/32c1ca6/fingerprints)を照合し、
各版のログから 3,651 行を再計算。`1521dbf` との差は上記 2 規則の根拠と試験参照。適用範囲・判定の変更なし。

| PG18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（拡張に ICU を静的リンク）・Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,196 / 1,325 | 125 | 4 | 6 / 12 |

[残件](.local-work/p0/p1-c19-terminal/32c1ca6/open.csv)は個別 123 件と包括要件 2 件。
`conformance_percent=null`。両版で Debian パッケージと実行用ファイルのモジュールと動作を照合。
[追加実測](.local-work/p0/p1-c19-terminal/32c1ca6/extras.log)では各版で同じ始点の複数辺、重複、空入力を含む
[48 例](.local-work/p0/p1-c19-terminal/rows.sql)の列型と ID 順が一致。列番号または方向の期待を誤らせた 3 例は検出し、
GQ14 の 4 例も再確認した。これらの追加実測や [途中の候補](.local-work/p0/p1-c19-terminal/f0ef264/integrity.log)の
結果は最終候補の 4 構成に加算していない。Dockerfile 全体と amd64 は未検証。統合、push、タグ作成、公開なし。

この Mac の Git 管理外の [証拠一覧](.local-work/p0/p1-c19-terminal/evidence.sha256) の SHA-256 は
`db624c6eb31325bef76e40af5df5bd58d071bd9b71bc05986eb09aeb398bcfdc`。

<a id="p1-sort-declarations"></a>
## P1 整列キーの宣言型（2026-12-26 JST）

`codex/p1-plan-470e17a` の最新の製品候補は `1521dbf94983b7aaa4a28080c37ca2bc65559c5f`
（tree `fa33e966e2244d8eb503a1b70390eec1d3fadf08`）。ローカル main は `470e17a` のまま。
**P1 は未達**。再開時は文書更新を含む作業ブランチ先端から、[完了計画](docs/p1_plan_ja.md)の
§14.10 SR4 と §16.17 SR5 の終端キーを確認する。公開別名の再指定と RETURN * の展開で
列番号、方向、宣言型が個々のキーと対応するかを調べる。NEXT は §9.2 の GQ20 で対象外。

### C19 と C24 の修正

- `7962e61` で、整列用の ID に変換した CASE・COALESCE・NULLIF のノード・辺の宣言型を保持した。
  [修正前の型検査](.local-work/p0/p1-c19-sr5/before/case-check.log)では直接参照と同じ値でも条件式が ANY になった。
  通常の計画と複数の MATCH をまとめた計画で、2 回の整列、後続変数の参照拒否、空入力、重複、NULL 拡張を比較。
  閉鎖グラフで全候補が同じプロパティ型を持つ場合の[型消失](.local-work/p0/p1-c19-sr5/before/prop-check.log)も修正。
  SQL の JSONB は変更していない。GG02 は追加対照で、開放プロパティの直接整列はグラフ指定時の GA04 と区別した。
- 同候補の追加調査で、MIN(n) と MAX(e) の宣言が ANY となり、ノードを返す MIN(CASE …) が
  EDGE になった。[調査用 PG18.7 の詳細](.local-work/p0/p1-c19-sr5/measured/deferred.log)は専用観測器を加えた別ビルド。
  `1521dbf` で、単位表を受ける整列時の MIN・MAX の引数と結果で同じ宣言型を保持するよう修正した。
  [回帰](test/sql/query_minimum.sql)の `conditional_sort_keys` と `extremum_sort_keys`、[型観測](test/types.c)を参照。
  §16.17 SR5 と §20.9 SR8(c) は、個別の修正だけでは必須の全経路を確認できず部分を維持。
- [両版の配布用モジュールでの追加照合](.local-work/p0/p1-c19-extrema/1521dbf/extras.log)では
  同じ 60 例のうち型不一致 30 例が解消、対照 18 例と拒否 12 例は不変。修正前の XX000 は
  試験用の型検査が検出した差で、公開要求の失敗ではない。方向・型を変えた 44 例の差を検出し、
  入れ子 72 例、匿名のスカラー 90 例も照合。別スクリプトで匿名の例に未定義変数を混入させた初回と、
  MAX(1/1) を非 NULL と仮定した初回は除外した。§4.17.4.3 と IW022 に従い、1/1 は両極値と同じ
  NULL 許容の正確数型であることを直接比較した。これらの追加実測は 4 構成の回帰件数に含めない。

### 検証範囲と保存先

両候補を別々に全 702 ファイルのアーカイブから検証。Linux arm64、UTF-8、GC04・GG01。
補正索引と静的検査 48 件、各構成で対象 SQL 9、単独 TAP 10、全 SQL 48、分離 23、
TAP 6 ファイル 248 件、構成別 Unicode 試験が通過。入力と台帳の指紋を照合し、
各版の台帳 3,651 行を再計算。差分は順に 1 ID と 2 ID の試験参照と根拠。判定変更なし。

| PG18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（拡張に ICU を静的リンク）・Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,196 / 1,325 | 125 | 4 | 6 / 12 |

[残件](.local-work/p0/p1-c19-extrema/1521dbf/open.csv)は個別 123 件と包括要件 2 件。
`conformance_percent=null`。Debian パッケージと実行用ファイルのモジュール一致と動作を両版で確認。
Dockerfile 全体と amd64 は未検証。main への統合、push、タグ作成、公開はしていない。
[次の終端キー 16 例](.local-work/p0/p1-c19-extrema/terminal.sql)で公開別名を逆方向に再指定し、
通常・DISTINCT・空入力の行順が両版で一致した。GA04 の対照であり、型の内部観測はこれから。

この Mac の Git 管理外の記録は次のとおり。

- [7962e61 の照合](.local-work/p0/p1-c19-sr5/7962e61/integrity.log)と[証拠一覧](.local-work/p0/p1-c19-sr5/evidence.sha256)。
  一覧の SHA-256 は `c2979204cd96fe514a72d47d12daa33f0e7706ed73f477b3331565948c456d42`。
- [1521dbf の照合](.local-work/p0/p1-c19-extrema/1521dbf/integrity.log)と[証拠一覧](.local-work/p0/p1-c19-extrema/evidence.sha256)。
  一覧の SHA-256 は `5cc76a40ad2c03ac333303ed4211036f8fd9247f5f92dea72db61fa88982c0e3`。

<a id="p1-correlated-probes"></a>
## P1 相関する EXISTS の計画再利用（2026-12-26 JST）

`codex/p1-plan-470e17a` の検証対象は `ccaee5346e9abaaac518da1a39022a7859647607`
（tree `dc6673687a773615a08644718ac8330bcad517ea`）。ローカル main は `470e17a` のまま。
**P1 は未達**。次は[完了計画](docs/p1_plan_ja.md)の §16.17 SR5(a)～(e) を審査する。
再開時はこのブランチの文書更新を含む先端から進める。

### C6 の確認範囲

- [修正前の観測](.local-work/p0/p1-c6-correlated/pilot/inspect.log)では、同じ相関 EXISTS を
  同じ式に 2 回書き、0・67 項を前置すると両方に型が残った。520 項では同じ実行計画を参照する
  2 回目だけ `program_input` と `sites` が欠けた。PG18.7 で [型検査の失敗](.local-work/p0/p1-c6-correlated/before/trial.log)を再現した。
  値の誤りは観測していない。
- [resolve_scalar_probe](src/query/plan.c) の同一スコープ・同一ソースでの再利用時に、
  子の単位入力と文の型情報を保持する。出現ごとの構文と実行は独立。
  子の内部の全構文を再帰的に再計画する変更は含まない。
- [型検査](test/types.c)と[回帰](test/sql/query_minimum.sql)の `correlated_probe_sites` で
  親 4 行を各 2 回ずつ入力し、相関した子と孫、ノード・辺の実値と NULL 拡張、後続の兄弟、
  `22012` 後の次要求を照合。`correlated_probe_warnings` で到達 2 回と未選択・空入力を区別した。
  [配布用両版の追加観測](.local-work/p0/p1-c6-correlated/ccaee53/trace-summary.log)でも、
  相関した走査は到達時 2 回、未選択と空入力では 0 回。520 項を前置した場合の子実行 522 回のうち
  最後の 2 回が対象。§4.8.2 L2.3・D4・D9・D10 は部分のまま。

### 次の C19 の予備調査

[真偽式](.local-work/p0/p1-c6-correlated/order.sql)と[プロパティの直接出力](.local-work/p0/p1-c6-correlated/json.sql)を
配布用両版で各 45 例実行した。[比較結果](.local-work/p0/p1-c6-correlated/ccaee53/next.log)では
24～26 段の MATCH の途中で m13 を参照する相関キーの既定方向と ASC が一致した。
キー交換と再整列で順位が変わり、未定義の m14 は空入力でも `42000`。直接出力は SQL 側で
`boolean` と `text` を指定すると `42804`。両列を `jsonb` で受けた。GQL 内部の宣言型、
実際の計画の切り替わり、後続 MATCH の順序保証は別途確認する。この調査は合格に算入しない。

### 固定候補の検証

Linux arm64、UTF-8、GC04・GG01。Git の全 702 ファイル、補正索引、静的 48 件を照合。
各構成で対象 SQL 9、単独 TAP 10、全 SQL 48、分離 23、TAP 6 ファイル 248 件、構成別 Unicode 試験が通過。
PG 版ごとに 3,651 行の台帳を再計算し、`8ce3d35` との差は上記 4 ID の根拠と試験参照だけだった。

| PG18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（拡張に ICU を静的リンク）・Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,196 / 1,325 | 125 | 4 | 6 / 12 |

[残件](.local-work/p0/p1-c6-correlated/ccaee53/open.csv)は個別 123 件と包括要件 2 件。
`conformance_percent=null`。Debian パッケージと実行用ファイルは検証済みモジュールと一致し、
両版で起動・動作を確認。Dockerfile 全体と amd64 は未検証。統合、push、タグ作成、公開はしていない。
[入力と結果の照合](.local-work/p0/p1-c6-correlated/ccaee53/integrity.log)と
[証拠一覧](.local-work/p0/p1-c6-correlated/evidence.sha256)はこの Mac の Git 管理外。
一覧の SHA-256 は `8715241d116eafc7432f64a9a66d4b42c198b3b4e99fa5ba68590add84ec229d`。

<a id="p1-unit-count"></a>
## P1 整列キーと入れ子の集約（2026-12-26 JST）

`codex/p1-plan-470e17a` の検証済み候補は `8ce3d35cd08f3dda10fec5342c426ca26601bd22`
（tree `4deed30a9e450bd2ea3acb1ea9faab7d0724012c`）。ローカル main は `470e17a`。**P1 は未達**。
次は[完了計画](docs/p1_plan_ja.md)の C6。別計画で実行する EXISTS に渡る親のレコードと表、
評価後の復帰を、相関した入力と NULL 拡張した入力で照合する。下記の無相関の辺走査だけでは確定しない。

### C19 と C6 の修正

§16.17 SR5 で各整列キーは補正されたレコードと実体単位表を受け、自身の式の宣言型を持つ。
§20.9 の COUNT の結果型は引数の文脈型にならない。§21.2 SR67 と ID085 により、型を決める相手が
ない `-NULL` の一次式は NULL 許容 BOOL。§20.21 SR3 に反するため空入力でも `42000`。
集約を包む式も引数に型を与えない。§14.10 により終端キーに直接書く入れ子クエリは禁止。
終端では別名を用い、GQ14 の計算式や GA05 の CAST は必須の対照と区別した。

- `27dbaf4` で[旧版が受理した整列キー](.local-work/p0/p1-c19-key/before/regression.diffs)を修正。
  5 種の集約、後続キー、条件式、比較・NULL 述語、長い CASE と COALESCE を書換え前に検査する。
  [型観測](test/types.c)で COUNT の結果は非 NULL の INT64、引数は NULL 許容の BOOL・INT32・
  DECIMAL(131072,0) と区別した。相関した同じ EXISTS を 2 キーに書くと、整列対象 2 行で警告 4 件、
  空入力で 0 件。回数は実装の評価を観測する対照であり、比較順を規定するものではない。
- `8ce3d35` で[演算子を介した誤受理](.local-work/p0/p1-c6-unit/before/regression.diffs)を修正。
  `RETURN COUNT(-NULL) + 1`、比較、CASE、EXISTS の直接投影と別名整列を含む。
  [第一候補](.local-work/p0/p1-c19-key/27dbaf4/next/pg18.csv)と
  [第二候補](.local-work/p0/p1-c6-unit/8ce3d35/next/pg18.csv)の配布用各版で 52 例を比較。
  5 形 × 4 入力だけが受理から `42000` に変化。残り 32 例は一致。旧パッチの指紋 `9166f9fa` を
  確認し、単位表の対照を[新しい回帰](test/sql/query_minimum.sql)に組み直した。
  `COUNT(*) + 1` は 3 行の各行で 2、DISTINCT 後は 1 行。空入力ではいずれも 0 行。

[追加の実行計画](.local-work/p0/p1-c6-unit/8ce3d35/trace-summary.log)は配布用の両版のみ。
先行する式がない場合、辺 3 本の走査を 2 回実行。520 個の式の後では 1,042 回の子実行のうち
末尾の 2 回で各 3 本を走査。空入力と未選択の枝では辺走査 0 回。SQL 関数の統計だけでは区別できず、
`auto_explain` の入れ子の実行計画と独立のカウンターで照合した。旧 C 用パッチ自体の合格には数えない。

### 検証結果と証拠

両候補を別々に 702 ファイルのアーカイブから検証した。Linux arm64、UTF-8、GC04・GG01。
補正索引と静的検査 48 件、各構成で対象 SQL 9、単独 TAP 10、全 SQL 48、分離 23、
TAP 6 ファイル 248 件と構成別 Unicode 試験が通過。実行前後の入力と台帳の指紋を確認し、
各版で台帳 3,651 行を再計算。差分は順に 5 ID と 6 ID の根拠・試験参照のみで判定の変更なし。

| PG18.7・19.0 各版 | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm 配布用（拡張に ICU を静的リンク）・Unicode 同期 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |
| 追加対照の Bookworm 既定 PGXS（共有 ICU 72） | 1,196 / 1,325 | 125 | 4 | 6 / 12 |

[残件一覧](.local-work/p0/p1-c6-unit/8ce3d35/open.csv)の個別 123 件と包括要件 2 件は部分。
`conformance_percent=null`。両版の Debian パッケージと実行用ファイルのモジュール一致・動作も確認。
Dockerfile 全体と amd64 は未検証。main への統合、push、タグ、公開はしていない。

この Mac の[第一候補の照合](.local-work/p0/p1-c19-key/27dbaf4/integrity.log)。[証拠一覧](.local-work/p0/p1-c19-key/evidence.sha256)の SHA-256 は
`1c642a8c71a7d20fa195f7297806ca585910f38151c718abca3ecfed21940112`。
[第二候補の照合](.local-work/p0/p1-c6-unit/8ce3d35/integrity.log)。[証拠一覧](.local-work/p0/p1-c6-unit/evidence.sha256)の SHA-256 は
`cc7b70e34fab75c4ad778f66ecb69397cac6d8b806b918327d3f367c1eeb3271`。両方とも Git 管理外。

<a id="p1-c7-client"></a>
## P1 要求の例外とホスト SQL の区別（2026-12-25 JST）

`codex/p1-plan-470e17a` の検証済み候補は `107dd4c87cf301024089a1b1371628b94f464302`
（tree `1dd07ffe44ed2189a98e0517923d0a3afb909d24`）。ローカル main は `470e17a`。
**P1 は未達**。次は[完了計画](docs/p1_plan_ja.md)の C19・C6。§16.17 SR5 の各整列キーで、
投影の別名と直接書いた式、相関した子に渡る入力、評価回数を調べる。

### C7・C31 で修正したこと

PG18.7 の旧候補 `0496563` で[誤分類を 2 件再現](.local-work/p0/p1-c7-client/before/check.log)した。
要求中に行セキュリティのポリシーが返す `22012` と、完了後に外側の SQL が返す `54000` に
GQL と同じ説明が付くと、libpq 用アダプターがどちらも要求の例外として記録していた。

[サーバーとクライアント](docs/client_status_ja.md)で要求の例外を示す CONTEXT 先頭行と
SQLSTATE を照合し、完了後の DETAIL も取り込まないようにした。ロールバック等の明示的な変換は維持。
同じ版のヘッダーとサーバーを使う。旧サーバーや中継処理でこの行が届かない場合、
説明だけでは要求の例外を推定しない。元の応答は PGresult に残る。

[単独の TAP 005](.local-work/p0/p1-c7-client/107dd4c/bookworm/client-pg18.log)と全回帰で子の例外 7 例を照合。
未定義名の `42000` は警告前、暗黙比較の `22G04`、型違いの `22G03`、正確数と混合乗算の
`22003` 3 例、除算の `22012` は警告後。結果行と完了通知の抑止、状態説明、次要求の復帰も確認した。
`4.9.2:D5` と §23.1 の `42000`・`22G03`・`22G04`・`22003` は必須の発生条件全体の確認が残るため部分のまま。

配布用の両版で[上限の探索](.local-work/p0/p1-c7-client/107dd4c/bounds/pg18.csv)と
[CASE 内の EXISTS](.local-work/p0/p1-c7-client/107dd4c/branches/pg18.csv)の結果が一致した。
ソース 2 MiB は受理、1 バイト超で説明付き `54000`。65 列では要求は `42000`、両フラグ API は
`54000` となるため別に調べる。分岐数 16・260・520 の 7 系列では上限エラーを再現しなかった。
これらの探索結果で規則の判定は変更していない。

### 同一候補の検証

Linux arm64、UTF-8、GC04・GG01。PG18.7 と 19.0 の各版で Bookworm 配布用（拡張に ICU を静的リンク）と
Unicode 同期の **合格 1,200 / 必須 1,325、部分 125、未検証 0、§24.2 は 10 / 12**。
通常の Bookworm で既定の共有 ICU 72 を使う対照は各版 1,196、125、4、§24.2 は 6 / 12。
[残件一覧](.local-work/p0/p1-c7-client/107dd4c/open.csv)の個別 123 件と包括要件 2 件が部分で、適合率は未確定。旧候補からの台帳差分は上記 5 ID の根拠と試験参照のみ。

補正索引が一致し静的検査 48 件が通過。全 6 構成で対象 SQL 9、単独 TAP 10、全 SQL 48、隔離 23、
TAP 6 ファイル 248 件、構成別 Unicode 試験が通過。両版の Debian パッケージと実行用ファイルで
配布用モジュールの一致と動作を確認。Dockerfile 全体と amd64 は未検証。
[照合ログ](.local-work/p0/p1-c7-client/107dd4c/integrity.log)にアーカイブの 702 ファイル、
実行と台帳の入力指紋、各版で再計算した 3,651 行の照合結果を保存。
[ローカル証拠一覧](.local-work/p0/p1-c7-client/evidence.sha256)の SHA-256 は
`f6146af950c1277b63f36ea51a2964c6804a76c2144a3d81fc383355aef03139`。push、タグ、公開なし。

<a id="p1-c33-gate"></a>
## P1 §24.2(2) の配布構成と再開点（2026-12-25 JST）

作業ブランチ `codex/p1-plan-470e17a` の検証済み候補は
`0496563e3c1474bc84fff0fc238852f81376f1e4`（tree `d9d8ecc9151ff381297f1344a59c951764182b22`）。
ローカル main は `470e17a`。以下の実測は候補だけに帰属する。**P1 は未達**。

| Linux arm64、UTF-8、GC04・GG01 | PG | 合格 / 必須 | 部分 | 未検証 | §24.2 |
| --- | --- | ---: | ---: | ---: | ---: |
| Bookworm、配布用の拡張に ICU を静的リンク | 18.7・19.0 各版 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |
| Unicode 同期、共有 ICU | 18.7・19.0 各版 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |
| 追加対照、Bookworm の既定 PGXS、共有 ICU 72 | 18.7・19.0 各版 | 1,196 / 1,325 | 125 | 4 | 6 / 12 |

[検証コマンド](test/conformance/README.md)の `--bookworm-icu` は、オフラインで原本のハッシュを確認して
ICU を構築する。ホストの ICU Unicode は 15.0 のまま。実際に使った照合器は PG18 で ICU 76.1、
Unicode・UCA 16.0、CLDR 46、PG19 で 78.3、17.0、48。既定の UCS_BASIC と明示 UCA を分けて検査した。
両版の配布構成で XID 各 2,224,126 件、正規化と大小文字、CLDR 隣接比較 204,518 / 206,267 件、
うち NFD 同順位判定 25,199 / 25,432 件、正準等価 59,895 / 60,102 件を確認した。
従来の共有 ICU 72 では明示 UCA が両版で `0A000`。この対照に配布構成の結果を転記しない。

補正索引が一致し、静的検査 48 件が通過。単一アーカイブから上記 6 構成で対象 SQL 9、全 SQL 48、
分離 23、TAP 6 ファイル 248 件がすべて通過し、構成別の Unicode 試験を完走。
702 ファイル、実行前後の入力と台帳の指紋、全 3,651 行を再照合した。配布用と同期の台帳は同一。
`b22250c` からの結果差は配布用の `24.2:2.version`、`UAX31`、`UAX15`、`UTS10` の未検証から合格への変更だけ。
規則の適用範囲と判定基準は維持。モデルの前提は 299/356、意味論は 1,190/1,313。個別 123 件と
`24.2:model`・`24.2:semantics` が残り、`conformance_percent=null`。

Docker CLI はこの Mac にない。ローカルのコンテナで検証中のビルド出力から Dockerfile のインストール工程と
Debian の包装工程を実行した。両版でモジュールのバイト一致、ICU ライセンス、素の Bookworm 上への
Debian パッケージのインストールと実行用ファイルの展開を確認し、両方の動作試験が通過した。
Dockerfile 全体のビルド、amd64、公開環境は未検証。push、タグ、公開は行っていない。

次は[完了計画](docs/p1_plan_ja.md)の C7 と C31。旧 C7 `4dd6c02` のクライアント試験 2 ファイルは
`5123056` で取り込み済み。再適用しない。今回の配布用モジュールで診断 20 例を照合し、
両版で `42000` 14 例と `22012` 3 例の説明が一致した。残る 3 例は `0A000`、`42804`、正常終了。
これらは探索用。例外発生源ごとに要求経路とホスト SQL 経路を分け、警告後の例外・結果の抑止・次要求での
復帰を個別に追う。説明を直接生成しない箇所でも、手前の解析や呼出元による変換を確認してから判定する。

この Mac の[照合ログ](.local-work/p0/p1-c33-gate/0496563/integrity.log)、
[残件 125 ID](.local-work/p0/p1-c33-gate/0496563/open.csv)、
[診断比較](.local-work/p0/p1-c33-gate/0496563/c7/pg18.csv)、
[証拠一覧](.local-work/p0/p1-c33-gate/evidence.sha256)は Git 管理外。
一覧の SHA-256 は `c3d32790180690c7eaa97a466386f3c4b9a3683e68c0b3302a29bd7882127d7a`。

<a id="p1-match-470"></a>
## P1 再開後の検証結果（2026-12-25 JST）

ローカル `main` は `470e17a`。作業ブランチ `codex/p1-plan-470e17a` の
`7dc744a` で[残件の完了計画](docs/p1_plan_ja.md)を作成し、
`b22250c94a0ddfab6e996d4dcbcd35e887c6c8a4`（tree `cb57476ceaef9b61b7d948ffdad0c0c8ad40b8c1`）で
回帰と台帳の根拠を更新した。製品コードの変更はない。以下の実測はこの候補に帰属する。

| PG18.7 と 19.0 の各構成 | 合格 / 必須 | 部分 | 未検証 | §24.2 合格 |
| --- | ---: | ---: | ---: | ---: |
| Bookworm、ホスト ICU 72 | 1,196 / 1,325 | 125 | 4 | 6 / 12 |
| Unicode 同期、ICU 76 / 78 | 1,200 / 1,325 | 125 | 0 | 10 / 12 |

補正後の索引が一致し、静的検査 48 件が通過。旧ランナーは再使用せず、この Mac の独立した
ネットワークなしのコンテナで、同じアーカイブから対象 SQL 7、全 SQL 48、分離 23、
TAP 6 ファイル 248 件と構成別 Unicode 試験を各版で実行した。通常はサーバー側だけを検証した。
4 構成で台帳 3,651 行を再計算し、実行前後の入力、台帳の指紋、全 700 ファイルを照合した。
`36107ab` との差は重複を除いて 45 ID（試験参照 43、根拠 16、分類理由 2）。判定変更は 0。
前提はモデル 299/356、意味論 1,190/1,313 のまま。P1 は未達で `conformance_percent=null`。

- 名前付き MATCH の GA04 に関する古い根拠を修正。匿名 MATCH の多重度、フィルターと拒否例を追加し、
  既存合格 38 件の対照を補った。§16.3 GR6(f) の値比較と自然結合の解釈は引き続き部分判定。
- 空見出しの入力で CASE と MIN の型・値を確認。C19 は尺度と NULL 許容性の異なる 2 キーを
  入れ替え、空入力を含む 18 例で各宣言型を照合した。式の書換えと実行時の全経路は未確認。
- C33 は別実験。Bookworm のホストを維持し、拡張に ICU 76.1 / 78.3 を静的に組み込むと
  両版で照合の識別例が通った。通常配布物への採用、実際の照合器の版の観測、全コーパスの検証が残る。
  通常の 4 件は未検証のまま。次はこの配布条件の確認と、独立した C7 の要求境界・診断順序の検証を進める。

この Mac の[照合ログ](.local-work/p0/p1-match-470/b22250c/integrity.log)、
[規則差分](.local-work/p0/p1-match-470/b22250c/delta.json)、
[4 構成の証拠一覧](.local-work/p0/p1-match-470/evidence.sha256)と
[C33 別実験の一覧](.local-work/p0/p1-c33-icu/evidence.sha256)は Git 管理外。
一覧の SHA-256 は順に `7afc4c4431153afa875b592e9eb580d25fa1c5172dabe11a75560d715dca9911`、
`7b589d8630b57068c947dcad12f8d71e5051f3ae15ad6cfb94e4f4c35b8ae15a`。

## P1 再開計画の作成時点（ローカル main `470e17a`）

[P1 最低適合の完了計画](docs/p1_plan_ja.md) に優先順位、全 129 ID の分担、試験の使い分け、4 構成の終了条件をまとめた。
`392500e..470e17a` を監査し、`36107ab` の保存ログから再計算した 4 構成の台帳は各 3,651 行すべてが保存結果と一致した。
製品の新規実測や規則判定の変更はない。下記の受入実績は引き続き `36107ab` に帰属する。

最初に `16.3:GR6` と `20.1:SR1` の古い根拠を現行の GA04 回帰と照合し、既存合格の対照例も点検する。
通常 Bookworm の Unicode 4 件を並行して検討し、実測は C7 → C19 → C6 から進める。
未採用の `a850e284` と旧実行記録は別に保つ。
この Mac の [再照合ログ](.local-work/p1-restart-470e17a/recheck.log)、
[未達 ID と参照試験](.local-work/p1-restart-470e17a/remaining.csv)、
[新規 SQL](.local-work/p1-restart-470e17a/new-sql.csv) は Git 管理外。

## 統合時の再開点（2026-12-25 JST）

**ローカル統合と証拠の帰属。** `~/Git_Managed/pggql` の `main` は
`392500e41157ac12aa6d889818f4cdeb6a4a2249` から `0f8de3efb6e0e145507060ed2257feeca2646939` へ
fast-forward 済みで未 push。キャッシュ・ビルド出力・バイナリと未採用の `a850e284` は取り込んでいない。
PG18/19 × 通常/同期の四構成を実測した採用製品は `36107abba1d4a582fed02956ef0d923005e35d6a`
（tree `8fc19fcde73ed63aa3529ec7ac8c25f7c76e6711`）で、以降は `HANDOFF.md` のみの変更。
実測は後述の C20 受入記録に帰属し、この追記のコミットや未採用候補には付け替えない。

**適合とリリース。** P1 は未達。必須 1,325 規則の台帳は pass/partial/unverified の順に
通常 1,196/125/4、同期 1,200/125/0。個別 123 と集約 2（`24.2:model`、`24.2:semantics`）は
partial のまま。通常 Unicode の未検証 4 は別で、通常の ICU 72.1 / CLDR 42 は PG18・PG19
いずれの要求版にも一致せず、同期の結果では代替できない。通常 Unicode を適格化し、個別 123・
集約 2・未検証 4 を閉じ、最終リリース版の PG18/19 × 通常/同期で全必須規則を確認するまで
`1.0.2-alpha1` は出さない。

**判定と未実行作業。** 分類済み証拠を規則 ID ごとに評価し、実装不足は修正し、試験不足は
適合と不適合を区別できる試験で補ってから判定に反映する。オフライン準備は実測に数えない。
C19 の実行時カウンター、C6 の outlined EXISTS、D2 の実入力観測、C17 の CASE/CHAR_LENGTH は
未実行。C26 は辞書 PVT の継承が必要だが、独立した型指定入口が必須か、現実装に不足があるかは未確定。

**実行は HOLD。** 旧ランナー許可は失効。新規かつ有効な監督付きの許可なしに接続・起動しない。
許可後の native 実行は C7 → C19 → C6 を優先し、D2 と C17 は別々に扱い、各証拠の帰属を固定する。

## 再開snapshot：a850e284候補と停止後の状態（2026-12-25）

この節は `c5aac71e99b8a4eabd4eb3fd22a387ccdf7e7f9d` に対するHANDOFF-only追記。
同commitは `36107ab` のHANDOFF-only子で、採用済み製品とその証拠・台帳は変わらない。
以下の候補・fixture・scratch・receiptは採用済み製品ではない。証拠パスの
`M`、`I`、`A`、`G`、`D`、`S` は `~/.copilot/session-state/<ID>/files/` の各IDを表す：
M=`03057e52-71b2-4d8d-8fd4-28c11a905dae`、I=`19f85598-9f92-4701-a80c-43b9e59366b2`、
A=`bef73bf6-7cca-433f-b0a8-aaaecd372b26`、G=`64148fcb-f5f9-4009-b568-2fb2c1f677d2`、
D=`de26d2c3-2221-41e6-ba27-a77fab569616`、S=`1840b238-923c-4da7-9c0d-b00ba2a2d896`。
SHAは明記した桁数のみ。旧snapshot V4 patch `61ebb5fa` の内容を更新したものであり、
V1–V4を適用・積み重ねたものではない。

**不変条件：** P1未達。採用台帳はrequired 1325、通常1196 pass/125 partial/4 unverified、
同期1200/125/0、`conformance_percent=null`。125は個別123＋集約2、Unicodeの4は別。
絶対終了は2026-12-25 19:37:32 JST（10:37:32 UTC）、heavyは同時1枠。再試行・download・
別host・公開等は別途の許可なしに行わず、部分的な結果から適合や候補採用を推定しない。

- **候補a850e284（未採用）：** `a850e284e2f6733c799ba55eb9159cf35c64bf82`、tree
  `353e155d7d9a1732a819f3861733823ec148f210`、直接の親は上記 `c5aac71`。保護refは
  `refs/copilot/candidates/c20-c4-c8-c17-union-c5aac71-20261225-rwctivpm`。5 path、+260/−7：
  `src/query/parse.c`、`test/sql/query_binding_tables.sql`、`query_iso_flags.sql`、
  `query_semantics.sql`、`test/types.c`。C20 V2 `fb82e5dd`、C4/C8 `b0330e43`、
  C17 `d2592f07` の和で、HANDOFF・台帳は元親と同じ。canonical
  `git archive --format=tar --prefix=pggql/ a850e284e2f6733c799ba55eb9159cf35c64bf82`
  SHA256 `752e296b1d882ad911bf8dfa5b6ecc94b40fd60949c298ac7b2781f8e16b04b0`、
  `git diff --binary --abbrev=7 c5aac71e99b8a4eabd4eb3fd22a387ccdf7e7f9d a850e284e2f6733c799ba55eb9159cf35c64bf82`
  SHA256 `72e738b9232c4966f9278d0cbb8521d58e9288c2d3d2cbaee283a62df90fcd22`。
  候補と証拠の親は `c5aac71` のまま、本HANDOFF子に付け替えない。
- **別試行のstatic：** M単独のprepare→check→static48は48件OK（190.273s）、native実行なし。
  M/files/`composite-a850e28-no-guest-static48-receipt.md` `48a52db1`、同証拠 `a47820a4`。
  次のV3同一試行のstaticとは別帰属で、再利用可能な起動許可ではない。
- **V3一回の実機試行：** I/files/`composite-a850e28-runtime-handoff-v3.tar.gz` `42c4f75f`。
  2026-12-25 04:26:35 UTCに起動し、親supervisorは04:30:14 UTCにSTOP rc2。
  prepare/check成功、static48 raw `dfeb85d7` は48件OK（suite 214.663s、worker全体214.78s）、
  stock18 verify rc0。launch ACK後、`Kernel.info` のPID snapshotは `size != 136` かつ
  `(size=0, errno=ESRCH)` ではないため曖昧と判定され、withdraw/STOPした。対象PID・size・errno・
  内部phaseは記録されておらず根因不明で、PostgreSQL本体不具合の根拠ではない。
  親終了直前のread-only observeは不在だったが、その後orphan workerが04:30:15 UTC頃にguestを起動し、
  runner/analyzerは各rc0、raw `4b0129f4` を残して停止した。これは監督外の継続であり、
  finalize・fresh ledger・独立した採用scope確認・3構成passを意味しない。
  stock19/sync18は未開始、sync19は別途未実行。元report `b1ef8148`、STOP `6aafae410`、
  I/files/`composite-a850e28-v3-live-stock18-stop-receipt.json` `23f25a94`、
  同 `-evidence.tar.gz` `57d3f092`、別triage `e7bc1659`。非実行mutants証拠のreceipt欄に不正な
  hash値があるが、V3 archiveのpinは一致し、元証拠は変更していない。
- **別回収：** I/files/`composite-a850e28-v3-stock18-guest-reclaim-receipt.json` `87c313ea`、
  同 `-raw.tar.gz` `5967c638`。最初のread-only確認は自分のcheckerのコマンド行への自己一致でSTOPし、
  scanを修正して再読取したことは割当からの逸脱である。exact guestのdeleteは一回のみrc0。
  04:42:48.631 UTCにcoordinatorがguest、PID 41042/41059/41064、PGID 41042、owned TMPの不在と
  他guest不変を独立確認した。物理枠は未使用で隔離は解除済みだが、元V3報告の
  `slot_returnable=false` は変更しない。
- **次の実行境界：** MATCHのdispatch revocation修正は作業中・未検証である。起動制御の修正前に
  新規許可はなく、次の試験・移行も未許可。旧packageの `check_git` はHEAD `c5aac71` に固定され、
  このHANDOFF-only子からは直接再開できない。将来は候補のexact baseと入力を明示して手順・検証を
  見直し、履歴や指紋を偽装しない。
- **sync19（未実証）：** M/files/`composite-a850e28-sync19-bounded-follow-up.patch` `5baa67dd` と
  `composite-a850e28-sync19-fixture-boundary.patch` `7bcb678c` はfixture-only。公式4入力のGET・
  実worker adapter・guest・ledgerは未実施／未実装で、HTTP HEAD 200は取得bytesやSHAの証明ではない。
  acquisitionとstaticを同一attempt protocolへ接続する実worker adapter等の検討が残る。
- **先行3構成（別候補・別帰属）：** C17 `d2592f07` のV4 STOP `b063cc82` の後、別V5 bundle
  `64c3dd7a` でstatic48成功、stock18・stock19・sync18は各SQL48/isolation23/TAP6・248 assertions、
  21,906規則行のscope/result差0、actual delete0、28 owned PIDとTMPの不在を記録。
  I/files/`c17-d2592f0-v5-three-profile-host-postcheck-stop-receipt.json` `39335389`、
  同 `-evidence.tar.gz` `8fd7dc25`。別host-only postcheck STOP `1167c6b2` は追加metadataを
  辞書完全一致で誤拒否したもので、native停止ではなく未再走。旧4構成のsync19入力はcache欠品。
  これらをa850e284の実行結果に転記しない。
- **C20 `fb82e5dd`／C4/C8 `b0330e43`：** C20は両stock focusedでterminal `RETURN EXISTS`の
  root `GA04@26` を両flag APIで確認（M/files/`c20-terminal-return-exists-v2-focused-stock-receipt.md`
  `da8100b8`、証拠 `e4af89e7`）。C4/C8は両stockの `query_binding_tables` のsuite ASSERT成功と
  golden一致（A/files/`c4-c8-binding-v2-focused-stock-receipt.txt` `5c7466b3`）。いずれも
  単独でstatic/full/syncや規則の閉鎖を意味しない。
- **C27／C5 D12／C28／C12／C21：** C27は `c5aac71`＋observer `fc2d6fbf`・SQL `4f1b766b`、
  両stockで元比較occurrenceがnullable exact numeric NULL（A/files/receipt `0029fe9e`、証拠
  `194ccba1`）。C5 D12は実Boolean checkとemissionが各1、保存descriptor不在（S/files/receipt
  `a0f428e3`、証拠 `1e046599`）、partial。C28は `c5aac71` のsimp-only `48906c73`→`335cf207` で
  一つの実model＋共通two-job guard replayがrc0（G/files/receipt `8710a43c`、raw `cae79c89`）。
  両major別の実行と一般proofは未検証であり、空exclusionはモデル仮定、SR22/SR23の証明ではない。
  別帰属のstock partial `2b7cd741` とPG19 trace-only `c74eeaca`／raw `c357ee28` は区別する。
  C12は独立宛先を確立できず（D/files/`c12-regular-c5aac71-evidence.md` `5315d353`）。
  C21の旧 `dedb9fd5` 公開144件とscratch各48成功call・24行（S/files/receipt `e5589dbd`）の
  helper明示適用はproduction呼出traceではなく閉鎖根拠にしない。
- **残る限定候補：** C5 §4.8.1の124は必須unary productionの候補数であり規則数ではない
  （S/files/`c5-site-inventory-receipt.md` `571f0476`）。13既存default edge、11 explicit宣言、
  0名指しのみ、18 unary親鎖で未観測、82 reader未発見で保留、未照合0。保留はreader不存在の証明でなく、
  D7/D8はpartial。C6 D9/D10のtest-only patch `9166f9fa` は未実行、両者partial。
  C7の候補 `8f0a7cfb`、AVGのoffline SQL `70e86f33` も未実行。AVGの期待値はproject方針に依存し、
  規則閉鎖や欠陥認定には使わない。

**最小再開点：** V3の停止と別回収をそのまま保存し、dispatch制御と所有・撤収を修正／検証してから
別途許可を得る。sync19の実入力・adapter、C7/C6/AVGの未実行分、および両major別のLean実行と
一般proofは引き続き残件。既存の部分判定、採用親、候補および各証拠の帰属を維持する。

<a id="c20-evidence"></a>

## 再開点追記：C20 terminal OPTIONALのGA04診断候補の受入（2026-12-25）

中央 `03f0ac725dc72ec813acdc37b8da17c48ad914ea` から保護refの直接子
`36107abba1d4a582fed02956ef0d923005e35d6a` へff-only採用。候補tree
`8fc19fcde73ed63aa3529ec7ac8c25f7c76e6711`、差分は `src/query/parse.c`
55追加/1削除と `test/sql/query_iso_flags.sql` 72追加。匿名必須MATCH列の後の
単一terminal OPTIONAL MATCHに限定したGA04の静的診断修正であり、実行拒否、
C20全域の対応、規則の閉鎖を意味しない。幅やページ、名前付き先行句などの
対象外条件を維持する。binary net SHA-256
`c5fa03fd9834822c625280181307b83a8c18b6e0ce63248ed3f2cedcad4988f5`、
matrix用 `pggql/` prefix archive
`6988a1ad8a78ccb14a1a4d31cd09248307cb1c2eb3f1ad143e83a0b12c2a1c50`、
product/test `de0e7ad794edee1554a5b7489609fa1b84a83feaa95b94358725a846589d2ba1`、
review `1ed36e620fbd8b729ceae67e70c0103669caacca68ce4041a56a9d16e8e615c2`。

別途のfocused stock PG18.7/19.0実測では同一SQLを用い修正前に期待した
最初のGA04 assertion失敗を確認し、修正後は両構成の `query_iso_flags` が
成功した。このfocused試験は4構成matrixとは別帰属で、原本はsession-state相対
`03057e52-71b2-4d8d-8fd4-28c11a905dae/files/c20-v2-stock-regression-receipt.md`
（SHA-256 `e8081f03e46da26b0a6d551df4060bfab80c5c42a51aee67675a7b0201fc8996`）。

確定候補の新規static 48/48とPG18.7/19.0×通常/同期4構成を実測。
各構成のSQL48・isolation23・TAP実6 files/248（8/84/52/77/10/17、
skip/TODOなし）、実77名とsuite順、4段階stamp、Unicode mode・root・
反対mode拒否を確認。通常Bookworm ICU72.1/CLDR42はserver-only、
同期PG18 ICU76.1/Unicode・UCA16/CLDR46と同期PG19 ICU78.3/
Unicode・UCA17/CLDR48はfull。同期PG19の依存ICU buildには警告があり、
rawでは6行（同じ行の再出現1回）、analyzerの重複除去後は5種類。
warning-freeとはしない。stock18/stock19/sync18/sync19の実raw SHA-256は順に
`0c7f003684b140f69156ca5838e3a139bb1aa65dbd039aaec8a3e1f64057375c`、
`8223ad5bc144052610a3d236cb1ffc8bfdff6f9d2f6f1afbee9568cf155f4b37`、
`d6f5e8d1a03db9fa1f9e4e75732e4b1824f93cf447cfa313900db5aa3c81a5a1`、
`ff08366c608a224e5b2dba1157c3c121aaf82012e194d9bb52aa34b449d298c2`。

原本はsession-state相対 `19f85598-9f92-4701-a80c-43b9e59366b2/files/` の
`c20-ga04-v2-36107ab-four-profile-receipt.json`（SHA-256
`6fbe5af7050068a07b796c90df9fa5af13ef9442d477afd5dbcaa62bb0c1fab8`）と
`c20-ga04-v2-36107ab-four-profile-evidence.tar.gz`（SHA-256
`d264fcc056ec3037d75c0831293656423ac59280fc7b319b523fc968e6ee8937`）。
新規4構成のraw・解析・metadata・固定pin、source manifestと台帳全行を保全。
受理親 `03f0ac7` は先行実測 `55a6c29` のHANDOFF-only子であり、親の
実profile分析は先行証拠を別帰属で使用し、新たな親のruntime測定は行っていない。

各profileの実ケースで候補と受理親のfresh catalogを独立評価し、全ruleの
result/scope変更IDは0。fresh ledger SHA-256
`a22eada8d7bf3882f1f1344605480271e0a437b891c3883668550e9ce14eb22d`。
必須1,325、通常pass 1,196 / partial 125 / unverified 4、同期pass 1,200 /
partial 125 / unverified 0。partialは個別123と集約2（`24.2:model`、
`24.2:semantics`）。通常Unicodeの4未検証を同期の成功と混同しない。
conformance_percentはnull、P1は未完であり、台帳判定の昇格やリリースではない。

## 再開点追記：C23/C24 unit SUM選択式候補の受入（2026-12-25）

中央 `dedb9fd5a3034bb8c2fa79d1eda3f4125e91294b` から保護refの直接子
`55a6c293f605707b4133c71c772f59c6b1aaf585` へff-only採用。候補tree
`6432ae31a22846931f3ad2c845565fce08304214`、差分は
`src/query/plan.c` 10追加/2削除と `test/sql/query_ordinary_aggregates.sql`
85追加。比較直下の同一正確数宣言記述子を持つCASE/COALESCEのunit SUMに
限定し、既存のhelper・閉じた正確数などの条件と公開numericの範囲外拒否を維持。
named/open/異なる尺度、GROUP/NEXTや他の未検証経路の完了を意味しない。
binary net SHA-256
`3968e1691d673e78b95abbed1cd8b54e98acfb38df3b35b1583e22363f1ed249`、
matrix用 `pggql/` prefix archive
`50a0fcad1059e032275e94f3365f14e0485659650cdc4a68f4d6c8fac91cd5ec`、
product/test `b4e6c1d79ba401c9b049cd1647f5ce9fa2dd85e656d2f33be37709e300bd09e2`、
review `1ed36e620fbd8b729ceae67e70c0103669caacca68ce4041a56a9d16e8e615c2`。

別途のfocused実測ではstock PG18.7/19.0それぞれ40成功・到達した正当な
`22012` 8件を確認し、公開numericの `22003` を維持。未選択枝と空入力を
含むが、対象外経路全般の証明ではない。原本はsession-state相対
`bef73bf6-7cca-433f-b0a8-aaaecd372b26/files/c23-choice-unit-sum-fix-receipt.txt`
（SHA-256 `8db964c783efa923055807b4ab06329b701d2393060f3e2a18d5b392cb279d07`）。

同一候補のstatic 48/48とstock PG18は先行実測を照合し再走していない。
先行するstock18とstock19のresource gate拒否はguest未作成で、それぞれ
後の成功実行と別帰属。新たな許可後にstock PG19、同期PG18、同期PG19を
各1回実行した。各構成はSQL48・isolation23・TAP実6 files/248
（8/84/52/77/10/17、skip/TODOなし）、実77名と親のsuite順、各stageの
archive/product/test/review指紋、Unicode mode・root・反対mode拒否を確認。
通常PG18/19 BookwormはICU72.1/CLDR42のserver-only、同期PG18 Trixieは
ICU76.1/Unicode・UCA16/CLDR46、同期PG19 Bookwormは公式sourceと
ICU78.3/Unicode・UCA17/CLDR48のfull。同期PG19の依存ICU buildに
5件のcompiler warningがあり、warning-freeとはしない。
stock18/stock19/sync18/sync19の実raw SHA-256は順に
`52fdc3d65d2495f01fdd588b885c115ece59e9f65ed78d5029ab86f9bf1807c1`、
`d4a047561af3e588a37ecf1f0bf96084830d4ddc6a0fe48e3de9cfc8d6ecf57a`、
`53afd041f8003f985537b63152b02e8ecc86a2cd79664608f7f708db9fed91a1`、
`16e3ff0dbab313c8865e1cad934c3d69e538c06b112043da9585ffe9cda1c817`。

原本はsession-state相対 `19f85598-9f92-4701-a80c-43b9e59366b2/files/` の
`c23-choice-55a6c29-four-profile-receipt.json`（SHA-256
`3bf03ab38c393a63f8f161723d68ae86ec2d6ba4f70996811c2e3d7f920c3c88`）と
`c23-choice-55a6c29-four-profile-evidence.tar.gz`（SHA-256
`df500729add28753baf47b54c2e26f496315f7aea6b7ad0b0b740f59921248e7`）。
4構成のraw、解析、metadata、固定24入力のpin、runner/analyzerとfresh台帳
全行を保全。旧停止とその再開証拠は
`c23-choice-55a6c29-stock18-complete-stock19-gate-stop.json` 等に別保存。

実ケース・各modeで候補と旧中央のfresh catalogを独立評価し、全ruleの
result/scope変更IDは0。fresh ledger SHA-256
`b4b283763293e8326e63a0cc26a42737ebb0c9325d57ae33d47cd1f621738ad0`。
必須1,325、通常pass 1,196 / partial 125 / unverified 4、同期pass 1,200 /
partial 125 / unverified 0。partialは個別123と集約2（`24.2:model`、
`24.2:semantics`）。通常Unicodeの4未検証（version/UAX31/UAX15/UTS10）は
同期の成功と混同しない。conformance_percentはnull、P1は未完であり、
台帳判定の昇格やリリースではない。C28/C21/C17/C8/C4等の未完の検証・判断を
この受入から先取りしない。

## 再開点追記：C25 unit SUM乗算候補の受入（2026-12-24）

中央 `e785d44b1b416216a46ae2a719c1c95f1fc0f1a9` から保護refの直接子
`baa946fc1ef826ae8b207421c566cf7808ab0dfa` へff-only採用。
tree `f2d0cf22242b6fc5ffa4d70fb2171dcaa0d6f822`、差分は
`src/query/plan.c` と `test/sql/query_ordinary_aggregates.sql` の2 files。
比較直下のunit SUM乗算に限定し、公開数値の範囲外拒否は維持する。
archive SHA-256（無prefix）
`81bd73112f84dcee5233dd1e6bf621bc30c014f91bf95851acb458185ae0b33e`、
matrix用prefix付きarchive
`126f00da4a8a6cc9aa525da7a0d5fb30d930c33b434ade2039ee41139984820b`、
binary net `8c261c695bcae7e5409108cfa11aa5122044660f2c29c90918cefa91cf8a2894`、
product/test `d358fac03ca23dc68f4e75a28a16f4bd83346c436e6ad0ce9a5f599750fa44a3`、
review `1ed36e620fbd8b729ceae67e70c0103669caacca68ce4041a56a9d16e8e615c2`。

同じ凍結のstatic 48/48は先行実測を保持し再走していない。18:48の最初の
stock PG18 resource gate拒否はguest未作成で、後の別途許可した4構成実行と区別する。
後者はPG18.7/19.0×通常/同期の各構成でSQL48・isolation23・TAP実6 files/248
（8/84/52/77/10/17、skip/TODOなし）、実77名とsuite順序、各stage指紋を確認。
通常Bookworm ICU72はserver-only、同期PG18 ICU76/Unicode16/CLDR46と
同期PG19 ICU78/Unicode17/CLDR48はfull。同期PG19のICU buildには警告がある。
4構成の大きな生ログは未保全で、hash・詳細解析・実metadataを保持した。

原本はsession-state相対 `19f85598-9f92-4701-a80c-43b9e59366b2/files/` の
`c25-multiply-baa946f-four-profile-receipt.json`（SHA-256
`ba149468bcb05de3b3b0452a39627216623600f5eec8b65b0441904e58b45a13`）と
`c25-multiply-baa946f-four-profile-evidence.tar.gz`（SHA-256
`47d7c21a056112c8f8d277227a18c37a01e9b584af47447029b3f12e1b512688`）。
先行停止とstaticの原本は `c25-multiply-baa946f-static-gate-stop.json`。
修正前baselineとfocused修正は別の実測であり、session-state相対
`bef73bf6-7cca-433f-b0a8-aaaecd372b26/files/` の
`c25-unit-sum-multiply-stock-receipt.txt`（SHA-256
`e0d3d3e2ceb511a9c3ea605ed3561e72d50986131180ee05e179f5d7ad480656`）と
`c25-unit-sum-multiply-fix-receipt.txt`（SHA-256
`d28051511dd17e15153c28f1ab822820b1d518cae9a729588ded51485a370203`）を参照。
matrix後の証拠packagingでshell変数未設定による停止があり、packagingのみ修正した。
guest・static・probe・厳密解析は再走していない。

各profileの実ケースから候補と旧中央のfresh catalogを独立評価し、全ruleの
result/scope変更IDは0。必須1,325、通常pass 1,196 / partial 125 / unverified 4、
同期pass 1,200 / partial 125 / unverified 0。partialは個別123と集約2
（`24.2:model`、`24.2:semantics`）。fresh ledger SHA-256
`fe9b1bacc5ab94943292626b29bf57281332301ec294e3b9491c40299a736f3c`。
通常Unicodeの4未検証（version/UAX31/UAX15/UTS10）は別追跡し、
conformance_percentはnull、P1は未完。台帳判定の昇格やリリースではない。

## 再開点追記：C7/C11/C25結合版の受入（2026-12-24）

中央 `575190219ff5ff3e79042e1d9118ced5da913d02` から保護refの
`8c514eddedff9c0df37b39bb31f1ddc7672f8434` へff-only採用。直接親
`5123056448008506bbb0e0862bca08b4b9296b74`、tree
`0ee4d0bdca7cd501d2aeeddbd34efcc6e0176169`。prefixed archive SHA-256
`f2962669af3a9b2bd6e910263e490548f1b16d3214271b9f70154fb410d5113c`、
旧中央からの6-file binary net
`86d182384423041d7727d89b730c9d65c5923d3e3888bdc9d5db837ec942278e`、
product/test `da84212dc1b3a4328aa6012c1e07ffae1ef82c904d3b4a7cfb576789c46dd074`、
review `1ed36e620fbd8b729ceae67e70c0103669caacca68ce4041a56a9d16e8e615c2`。
C25は最終比較までのunit SUM加算修正で、公開値の範囲外 `22003` は維持。
C7と既出C11は試験のみ。C11は空のfixed recordと一行sortまでで、
D5/D16/D24全体は未閉鎖。新たなGA04未確定C11とC28 formalは含めない。

同じ凍結のstatic 48/48とPG18.7/19.0×通常/同期4構成の各SQL48・isolation23・
TAP実6 files/248（8/84/52/77/10/17、skip/TODOなし）、実77名とsuite順序の
一致を確認。通常Bookworm ICU72はserver-only、同期PG18 ICU76/Unicode16/CLDR46と
同期PG19 ICU78/Unicode17/CLDR48はfullであり、通常と区別する。
同期PG19のICU buildにはコンパイラ警告があり、warning-freeとはしない。
同期生buildログは未保全で、実測SHA・詳細解析を保存した署名なしreceiptである。

原本はsession-state相対 `19f85598-9f92-4701-a80c-43b9e59366b2/files/` の
`c7-c11-c25-8c514ed-four-profile-ledger-receipt.json`（SHA-256
`80a0a74fb33d698b1d80ba626a801e6daa32854dc6659fb53375c5f6900d0a06`）と
`c7-c11-c25-8c514ed-sync18-sync19-ledger-evidence.tar.gz`（SHA-256
`560546d4451a31f7d1b6d473321aeee16fbadb30899468f1fe5bc8f2f701352f`）。
先行するguest成功・host解析停止は `c7-c11-c25-8c514ed-first-stop.json` と
`c7-c11-c25-8c514ed-second-stop.json`、解析回復とstock19 gate拒否は
`c7-c11-c25-8c514ed-audited-partial.json`、gzip素材取り違えによるguest前停止は
`c7-c11-c25-8c514ed-restart-pin-stop.json`、stock19成功とsync18 gate拒否は
`c7-c11-c25-8c514ed-stock-complete-syncgate-stop.json` を参照する。
これらを単一試行の成功にまとめない。

実ケース・各modeでfresh catalogを構成ごとに評価し、旧中央も独立評価した。
必須1,325、通常pass 1,196 / partial 125 / unverified 4、同期pass 1,200 /
partial 125 / unverified 0。partialは個別123と集約2（`24.2:model`、
`24.2:semantics`）、全ruleのresult/scope変更IDはいずれも0、conformance_percentは
null。通常Unicodeの4未検証（version/UAX31/UAX15/UTS10）は別追跡し、P1は未完。
この受入は台帳判定の昇格やリリースではない。

## 再開点追記：C7/C28独立検証の結果のみ（2026-12-24）

前回受入 `be0f70ca7741890094362b4d9845b1fa639e700c` の直上に、この節だけを追記。
候補は採用せず、中央製品・test/format/review/rules・既存refを変更せず、
台帳再集計・PG/container実行・push/PRも行わない。

**C7 `4dd6c027e68f60f81157d131399835fe16f1407d`** は受入製品から
`test/client.c` と `test/t/005_client.pl` の2 test filesだけの差分。
stock PG18.7/19.0 Bookwormでtargeted TAP005が各10/10 PASS、skip/TODOなし。
原本 `de26d2c3-2221-41e6-ba27-a77fab569616/files/c7-target-4dd6c02-stock-receipt.json`
(SHA-256 `35d853b70e67a11237708b40b12415de5eb08c28cbf8369c5745c0018be7a65d`)。
両server logに固有のhost SELECT policy ERRORとPL/pgSQL CONTEXTがあり、
実行が新policyへ到達した独立証拠。その他のwarning sequence、failure後の回復、
sequence状態などは成功した `ok 2` 内のprogram assertionであり、個別の
wire/PGresult出力を独立採取したものではない。数値visit値やwire traceを主張しない。
全回帰、独立wire dump、同期Unicode、4.9.2 D5全経路の閉鎖ではない。

**C28 `38d25d97cd6f52b828744667ce983ce4668d8cf7`** はproduct親が
`416420abb7e260593818d0ba634e64e42cf36c03`、formal source tree
`859b270b3e0c077e15de68cb212d452a4a67f3ca`。通常Git treeは別値
`304250004ca044aff848aabfb45dd981ab264118`。canonical archive SHA-256
`ff90b49836925f98dd8f30adfb2fbcd243b7ea12b376ae62aaf693419373045d`。
診断session `64148fcb-f5f9-4009-b568-2fb2c1f677d2/files/` の原本receipt:

| receipt | SHA-256 | 実施範囲 |
| --- | --- | --- |
| `c28-replay-38d25-preflight-failure.json` | `1d15b21a7d5c3e016c2adb0f6bcb815b509e7207e56c8ad9ad83331ca206be64` | preflightでPython `os` import漏れ。製品run/guestより前に停止、製品未実行 |
| `c28-replay2-38d25-results.json` | `a27db1cd349ae1d532ed62a48c07fd51c1f390c54ccae8d92f45ea670e5bdd07` | optional/pathはPG18/19 PASS。siblingはPG18観測後、PG19 resource gate拒否で未起動 |
| `c28-sibling3-38d25-results.json` | `5f7e7c514dfc68173ee36bb9ecf2ace9d25831d5e51d0b767921779e54872efd` | sibling checkerをPG18/19で同一実行完了。実測からLean 9 anonymous + 2 witness jobsを検査 |

最終sibling実測では両majorのplain/traced buildとfixtureが通り、actual public
bag `ROW|true|false`、両flag 0、owner/element/source anchors/EXISTS consumerと
個別C-trace negative controlsを検査。Leanは実測adapter入力を受理した。ただし
private U+0001 key、SQL `gN` alias、C owner ordinal、Lean scopeは合法な生成GQL名や
全衝突候補集合ではなく、他producerや全scheduleも網羅しない。したがって
§21.3 SR22/SR23はpartialのままである。PG19 make clock-skew警告はreceiptどおり残し、
warning-free/full buildとは扱わない。2回目のPG19 gate refusalと最初のpreflight失敗を
最終PASSへ混ぜず、再試行・製品修正・候補採用もしていない。

これらは個別候補・限定テストの証拠であり、前回のP1 ledger値を変更しない。
通常Unicode未検証4件も維持し、P1完了やP2/P3完了を主張しない。
新たな正式対象検証へ進むときは、候補差分の受入可否と範囲を別途判断する。

## 再開点追記：416420a製品候補の受入・台帳再集計（2026-12-24）

cleanな中央 `6d12b6835d4ac411c7bb78f320bbb2f2bcbe7c2f` から保護refの
`416420abb7e260593818d0ba634e64e42cf36c03` へff-only採用。
tree `1c61a02422715f6cbcabe1f2ff595a3132363650`、12 files +383/-61、
binary net SHA-256 `cae815e86527fd32a53ac1a0d71d71d6aa15e1e3d7a553f00b1f050e8339fbb2`。
archive SHA-256 `f0c36d00bbf5826f20ac37dab7b48af03d3f812029c6f508f9c682440b1cd7ea`、
product/test `c8dd0c83690ef68eeaaf0992c905092d0c5db7257e12e0749ff324623d73b2cd`、
review `1ed36e620fbd8b729ceae67e70c0103669caacca68ce4041a56a9d16e8e615c2`。
追加範囲は匿名SUM減算からBoolean比較、compiled Boolean回帰、限定ordinary OPTIONAL
MATCH heading診断、D1子EXISTSのstatement snapshot回帰。12最終blobと差分範囲を
凍結receiptおよびGit objectsに照合。C7 `4dd6c02`、C28 `38d25d9` は含めない。

| 原本receipt（session-state相対） | SHA-256 |
| --- | --- |
| `19f85598-9f92-4701-a80c-43b9e59366b2/files/next-product-matrix-416420a-freeze.json` | `9e289ef4b523734dbcbe3f9bc3fe51655825d01ed84e674497ffb72a62707055` |
| `19f85598-9f92-4701-a80c-43b9e59366b2/files/next-product-matrix-416420a-static.json` | `4b94a37c729fb6e40cb5644000c273412fb723ceb242016aaab906400598412c` |
| `1840b238-923c-4da7-9c0d-b00ba2a2d896/files/next-product-stock-416420a-receipt.txt` | `28bbafb86ec3b5b18a3f0279b2f0f4b846711e3c2eb3a11d60f7e70e27331cd2` |
| `03057e52-71b2-4d8d-8fd4-28c11a905dae/files/matrix-sync-416420a-first.json` | `d5bda6e62f2cc18dea1f79c657e7071db8d809e7343980af27866a6ff1f2ca18` |
| `03057e52-71b2-4d8d-8fd4-28c11a905dae/files/matrix-sync18-416420a-explicit.json` | `73b27287b5ceb27e54a14ce2d724331a46adf765b31106d8561cd54ebdccf4f5` |

これらは署名のない担当実測receiptの指紋照合であり、生ログの再検証ではない。
同一凍結の静的48/48、および次の4構成でSQL48/48、isolation23/23、TAP実6 files /
248 assertions（順に8/84/52/77/10/17）を記録。skip/TODOなし。実測77名と各suite順序は
一致し、sorted newline SHA-256は
`17ceafca60873b995c85a5949748e4f6f6082a6c685ce28d150efd255eb1234b`。
各receiptの終了status、実行前後stampと、同期のguest-entry stampも照合した。

| profile | 実構成・Unicode検証 |
| --- | --- |
| PG18通常 | 18.7 Bookworm、ICU72.1、Unicode16 server-only |
| PG19通常 | 19.0 Bookworm、ICU72.1、Unicode17 server-only |
| PG18同期 | 18.7 Trixie、ICU76.1、Unicode16/CLDR46 full |
| PG19同期 | 固定source 19.0、Bookworm内ICU78.3、Unicode17/CLDR48 full |

同期PG18の最初の試行はrunner mountに到達できずexit 2、製品未実行だった。
別途明示した実行でmount設計を変更して成功したが、初回失敗の原因は個別に特定されていない。
同期PG19は初回成功。通常はserver-onlyであり、同期fullとは扱わない。
006の子EXISTSは両flagが同一sourceを受理し、readerの実wait、writer XIDと未commit非可視、
commit後同一文 `0|f|f|f|t`、次READ COMMITTED文 `t|t|t` を確認。これは有限の
SQLホストsnapshot境界であって、D1全体やSAVEPOINTの証明ではない。

exact archiveの変更しない `index()` / `evidence()` / `evaluate()` で構成ごとに
新catalogを作り、実77名と通常server-only・同期fullの各modeから再集計した。
必須1325、review待ち0。通常はpass 1196 / partial 125 / unverified 4、
同期はpass 1200 / partial 125 / unverified 0。どちらもfail・witnessed 0、
partialは個別123と集約2（`24.2:model`、`24.2:semantics`）、適合率はnull。
通常の未検証は `24.2:2.version`、`24.2:2.UAX31`、`24.2:2.UAX15`、
`24.2:2.UTS10`。旧製品 `fa79472c` もその原本receiptとexact archiveから別途
再評価し、全ruleのresultおよびscope変更IDはいずれも0件。
規則やverdictの昇格はなく、P1全体適合、P2/P3完了、リリースは未主張。

## 再開点追記：fa79472結合版の受入・4構成実測（2026-12-24）

中央 `6fb66d52ea8e68f528ea623d5812780a10ac8632` がcleanであることと祖先関係、
保護ref `refs/copilot/candidates/p1-combined-division-20261224` を照合し、
`fa79472c2a52c85f3040b867fb60498a82e1ec5c` へff-only採用。
その直接親は `51621b6115149b2f7d71b53add48786b23bb43f0`、
tree `702894cff550e36c2a18342aad786a6ef9fa6f38`。
`git archive --format=tar --prefix=pggql/ fa79472c2a52c85f3040b867fb60498a82e1ec5c`
のSHA-256を再計算し、
`14fc16e443e007f544671623f35bf6320e1fd0bddbe2e472179ab1d492270826` と一致。
採用範囲はD1既存statement-snapshot回帰、C16非予約語、nullable STRING、
匿名unit SUMの比較・除算の計9ファイル（+692/-19）。以下は同一凍結の各担当実測を
原本receiptから照合した受入記録であり、新しいbuild/guest/static再実行ではない。

| 原本receipt（session-state相対） | SHA-256 |
| --- | --- |
| `1840b238-923c-4da7-9c0d-b00ba2a2d896/files/combined-stock-fa79472-receipt.txt` | `50e7dcc07216d256b8e1a83af2e3eadfc48bc95d09e4136798410e7537a25171` |
| `03057e52-71b2-4d8d-8fd4-28c11a905dae/files/matrix-sync-fa79472.json` | `0b6ca61ce3953909144e991b95bad6e0ff2cfc51740a879b7943d8bfdf30308c` |
| `19f85598-9f92-4701-a80c-43b9e59366b2/files/p1-division-fa79472-receipt.json` | `749923d426380bd7ea11b1ef779281ca44e58030c1ca3d41f9495427380a3ef2` |

product/test `2f6e3e111a00031454fc7bf3fd928634d72bf2a3e83ff8052f0eeee3fa7745ce`、
review `797446885e65c8ff3a1477bf7ced8cd1338878915edb6d7452101eededa3a24a`
はreceipt内の実行前後と採用後中央で一致。同期PG19は今回は独立guest-entry stampも
同じ両値を記録し、旧2d0684eで欠けていた取得点と区別する。

全4構成で初回SQL48/48・isolation23/23・TAP実6 files/239 assertions成功。
実77ケースはMakefileのSQL/isolation名と6 TAP名に一致し、sorted newline SHA-256は
通常・同期とも `17ceafca60873b995c85a5949748e4f6f6082a6c685ce28d150efd255eb1234b`。
通常receiptは001..006の実assertionsを順に8/84/52/77/10/8と記録し、
同期も実6 files/239、006の実1..8 planと全8 assertion順序を記録。受入確認上も
skip/TODOなし。静的は同じfa79472で48/48、raw SHA-256
`c2e5b9a8d5897627fb16ecbf91ae28f2ced48a4cc994f18cbef22c1c6c3fd17f`。

| profile | 実構成・Unicode検証 |
| --- | --- |
| 通常PG18 | PG18.7 Bookworm、ICU72.1、Unicode16 server-only |
| 通常PG19 | PG19.0 Bookworm、ICU72.1、Unicode17 server-only |
| 同期PG18 | PG18.7 Trixie、ICU76.1、Unicode16/CLDR46 full |
| 同期PG19 | 固定source PG19.0、Bookworm内ICU78.3、Unicode17/CLDR48 full |

各modeは凍結checkerで受理し反対modeでは拒否。通常を同期full合格とは扱わない。
006は実wait→writerの`1|t`→別readerの未commit行数0→peer COMMIT→同一SQL文の
`0|0|f|t`→次READ COMMITTED文の`1|t|t`を確認。通常18/19のwriter pid/XID・reader pidは
1782/754・1784、1770/664・1772。同期18/19は1907/754・1909、21600/664・21602。
これは二つのtop-level requestのSQLホストsnapshot契約の有限実測であり、
子EXISTS境界やD1全体、SAVEPOINT解釈の閉鎖ではない。
担当のtimestamp付きTAPログ解析の調整は後処理だけで、製品suite再実行はない。

未採用b390fed、未実行082c040、formal候補や次の修正は含めない。既存の保護refと
過去の実測帰属を保持し、共通ルール/適合度を再判定・自動昇格しない。
通常Unicode未検証4件は維持。P1全体適合・P2/P3完了・リリースを主張しない。

## 再開点追記：限定MATCH heading診断の採用と4構成（2026-12-24）

cleanな中央 `5c38b84e7d4c8b9c43eec27deb805a8712efaf40` から、検証済み
`2d0684eb7a0f518c3a53b4d5ad397ebbbb69758a` へFFした。直接親は同中央、
tree `89087207dd0e40a7ffdb203289bbbe8cb5860a27`。15-file binary net SHA-256は
`fad929b57f0ccdd91c2d38cc03510e82d08228cd7534b2fa68e2aca0c8551b89`。
product/test `9b7c4dbe84d9e47749d9e85d4d66dc995dc7e719d3f51fd5cf5b720b126234f5`、
review `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`
は新archiveとFF後中央で一致。以下は担当の実測をreceipt原本から照合した記録であり、
中央でのPG再実行ではない。

通常receiptは `de26d2c3-2221-41e6-ba27-a77fab569616/files/match-stock-2d0684e-receipt.json`、
SHA-256 `81006061559829dc8e68619267ffb47f957c87b9cf86663adf3d9fcdaf9e9173`。
同期receiptは `03057e52-71b2-4d8d-8fd4-28c11a905dae/files/matrix-sync-2d0684.json`、
SHA-256 `0f71baca6b0ed3679546b6a8f1a955dcbc4acf749e3f7bc4701819eb4d66aa7c`。
両原本のrevision/親/tree/net/stampと15 blobをGit objectsへ照合。
通常・同期とも実76名、同期の全実名はMakefileの48 SQL・23 isolation・5 TAPと一致し、
sorted newline SHA-256は通常receiptの実集合digestとも一致：
`fe974546728d71444cab7d0b445ac8cf99c480f3c175bca2757740ca1801b07c`。
各4構成はSQL48/48・isolation23/23・TAP5 files/231 assertions成功。
担当のstaticは46/46、raw SHA-256
`2d078edaebc0d11553882485886bee0612619c6a5454cfbf173a9126ab78afd2`。

| profile | 実PG・Unicode照合 |
| --- | --- |
| PG18通常 | 18.7 Debian 18.7-1.pgdg12+5、Bookworm/ICU72、Unicode16 server-only |
| PG19通常 | 19.0 Debian 19.0-2.pgdg12+1、Bookworm/ICU72、Unicode17 server-only |
| PG18同期 | 18.7 Debian 18.7-1.pgdg13+5、Trixie/ICU76.1、Unicode16/CLDR46 full |
| PG19同期 | 固定source PG19.0、Bookworm内scratch ICU78.3、Unicode17/CLDR48 full |

担当の実commandは `runuser -u postgres -- sh tools/test-container.sh make -s -f Makefile.pgxs installcheck`。
Unicodeは `test/conformance/unicode.sh /ucd`（通常のみ `--server-only`）。
同期PG19はLLVM19/TAP有効の固定build。各modeは正modeでchecker受理・反対modeで拒否。
同期の非特権root helperは両版でa/b=-1・正準等価=0。
PG19同期guestは開始直後の独立stamp取得がなく、同一source manifest、
SQL後probe前後およびUnicode開始時までの証拠に限定する。
「全guestの開始直後stampを取得した」とは記録しない。

| profile | raw guest SHA-256 | SQL/isolation/TAP SHA-256 | Unicode SHA-256 |
| --- | --- | --- | --- |
| PG18通常 | `a6075087f040b6d97897023433f26e5dce0044939d9665e75ed2b2b8b414682c` | `d8ade6f734f64ef3bd29b3974682370c0fa73948dff19abc9f6317e8e50c83f2` | `fd3d00f320f08dfca97b3fed04884438984982e5079756d2cc58bde733b93654` |
| PG19通常 | `5af78860089f0716835d5cf8462db57bf9ea779bddd0ad18b47f3173a6612d6a` | `a55a8f82add1b1a1a553c9a0a46380034396f07dbbed781331a3d0de1aebdc7b` | `10883a021f630de2d213ce1382f4cc260e8e44981991eeaa9436cd1b029b603f` |
| PG18同期 | `32fff31c862eb943bea7e5e6abf5a88d785ba8f9b56218a0dc3294d0fc12fa1f` | `c60c7b73a83f86b0c321e53df7fe0691b624d28b069887b2b39a6e7e8cfaea36` | `35c73cff6bf4088bc0e0bfc78f02125ced1df096e99b180455787bb955c9e6f6` |
| PG19同期 | `81ec1afd713400a1c8d982d1cd800567b17b0c6919d63def2945a0fc826bf6d2` | `661952522d4f16d920c67568fca9a5cce29b0ae42fcf4c274a411e46d002328a` | `8ba7d72a29936e49cb0ebe8c09d593e8bbe3d05165f4368ea998f681564df177` |

変更は限定されたroot MATCHのheading差をGA04として診断するもので、実行意味論を変更しない。
匿名{}間、既存featureの位置・個数、対象外scopeの条件と公開値assertを保持する。
31c951eの初回storage失敗と後続SQL/upgrade診断調整は各旧入力の履歴として残す。
C20の必須形・初回heading問題、通常Unicode4件、共通scope/verdictは未閉鎖・不変。
ここで台帳評価を再実行・昇格せず、P1全体適合を主張しない。D1等の後続候補の
6 TAP/239や他の新規検証をこの5 TAP/231実測へ混ぜない。

## 再開点追記：C16 先頭White_Space有限証拠の採用（2026-12-24）

中央親 `60f3a17b4ded07ba947672342dd1ac5558b601f4` に候補
`51db6a54d22e4a782ea9b93c8a320206c5062dee`（直接親 `e86b5b54a72be0650c646baebb568568e018c7c4`、
tree `b4b7cf46e28b5ad3a9fad74bf481a641f804445c`）の4-file差分のみを採用。
採用commit `90568c7cfadee4e61129ee40a83ccf3084ec0d72`、
tree `1693124e101dca667b949bb04e90bad8c31e8fd5`。
候補と中央のbinary delta SHA-256は双方
`7466616ce3b9d8fff37ab861fdd96015cfb304de61e45516c4c884225f2e4031`。
採用前4 blobは候補親、採用後4 blobは候補と一致し、候補との全tracked差はHANDOFFのみ。
新product/test `b61cee3025def66344eb437f646e6c4a280ed866b684bf03ba3fb0eaef97d132`、
review `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`
は候補の新archiveと中央で一致。製品実装の変更なし。

候補担当receipt `1840b238-923c-4da7-9c0d-b00ba2a2d896/files/leading-whitespace-receipt.txt`
SHA-256 `56a2df6fc637f68cfe04420016781595af142ded42dc07cbbee0835ba545ddd8` を照合。
候補の通常Bookworm PG18.7/19.0は各 `query_minimum` 1/1、実CSV各25受理+3拒否。
各serverの125 skip intervals（先頭25・内部75・EOF25）と各版の公開true/flag空を確認した
有限証拠であり、全位置・全separatorの証明ではない。候補の全staticは46/46。
中央は完全同一入力のためPGを再実行せず、関連する既存2テストを実行し2/2成功：
`python3 -B test/check_conformance.py InventoryTests.test_whitespace_bridge_rejects_mutations InventoryTests.test_whitespace_bridge_checks_xml_alternative_and_repeat`。
中央raw SHA-256 `8c0c710a9cad36089f960746fc1afcfeb546ed537958a35e6fe4ae372d08815c`。
旧e86b5b5の4構成matrix・working-type監査は旧入力専属で、新入力への転記はしない。
§5.2部分、固定298/249/327/残78/1,072 site、共通scope/verdictは維持。
C33の通常Unicode4件は§24.2の別要件でP1全体判定には必要。
MATCH候補・C33 opt-in・P2/P3・main/push/PR/tag・既存保護refは変更していない。

## 再開点追記：e86b5b5 の既存 working-type site 監査（2026-12-24）

新規 `git archive` の対象は `e86b5b54a72be0650c646baebb568568e018c7c4`
（tree `dcb5a011c161092ecb559c944482d64f2368b327`、実親
`cdd9e19c4c6e5713cda08ff1561c1edbec65329e`）。記録直前の作業HEADは
`01c7cdea32ecd3f2963b28397caede90216ff489`、凍結との差はHANDOFFのみ。
product/test `12ea04b9fbff5d68da3fc5d3237aa05e8ac532fa926ea985714842810040e6fe`、
review `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`
は実行前後のarchiveおよび作業HEADで一致。固定Lean 4.28.0
（`7e01a1bf5c70fc6167d49c345d3bf80596e9a79b`、arm64 Darwin）、
Lake 5.0.0-src+7e01a1b、Python 3.15.3、Apple clang 21.0.0を使用した。
許可済みローカル公式BNF XMLの原本SHA-256
`24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f`
をコピー時と実行後に照合し、既存checker内の `corrected_grammar` で補正した。
`site-arities.csv` SHA-256 `a88c64edc1527ba89ee7a09f9a9ad7856f4752eada6eab427321400845a2c97c`、
`site-defaults.csv` SHA-256 `3d5cf8ce8b7f8097a94de92f02152e12edf262376c29ba6962cdf073d6f305a3`。
XML本文は記録しない。

archiveの `formal/` で `lake build --wfail`、`python3 -B test_audits.py`、
`python3 -B check_sites.py` を変更なしで実行し、すべてexit 0。
各raw log SHA-256は順に
`b8e8ec61a8e3463668bbb108f072a260fa0adfe9a70646e7a740e724d3929cf4`、
`a40139fe5b0384502fabb4a047f9089e24d6980df00b8e10cd112a05bf3a5756`、
`a2b6445ad44445f2fd9d6f2bccfbf700e0d9e3a8c26d05082657f7f6a32ebd64`。
buildは5 jobs完了、監査テスト72/72。site監査は最後の111 clause paths・91 site
masksまで完走。791具体生成規則・23 opaque、814境界中722/814 productive、
717 invariant、296 unary/448 non-unary/47 undecided・23 opaqueを報告。
必須bodyは124 unary/185 non-unary/18 opaque、入力参照570 required・171範囲外・
6 unresolved、25重複名を通るclause rows。33 repeated steps/66静的組合せ、
4,096組のdescriptor walk、131,072 descriptor layouts、432 nested frame transitions、
16 child layouts・192 correlated EXISTS traces・512 path lookups等をCと照合した。

これらは既存の有限・合成site/descriptor照合と形式上の継承根拠であり、実SQL中の
共有occurrence全展開、すべての実行時行数、全C5、Leanと製品全体の意味保存の証明ではない。
共有filtered修正を直接カバーするのは先に同じ凍結で実行済みの結合SQL/C回帰であり、
今回の合成照合からその全展開の正しさを推論しない。MATCH実候補は凍結に含まれない。
製品・テスト・共通台帳・verdict・C33 opt-in・P2/P3は変更せず、P1は未完のまま。

## 再開点追記：C28/C5/C16統合版 e86b5b5 の新4構成再検証（2026-12-24）

検証対象は正確に `e86b5b54a72be0650c646baebb568568e018c7c4`
（tree `dcb5a011c161092ecb559c944482d64f2368b327`）、記録直前のHANDOFF-only親は
`a163c408d48564eb15493cd2c53d0d6fb8edcc51`。新規 `git archive` を展開して使用した。
product/test指紋 `12ea04b9fbff5d68da3fc5d3237aa05e8ac532fa926ea985714842810040e6fe`、
review指紋 `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463` は
archive、実行前後のPG18 snapshot、中央worktreeで一致。
4専用guestは他の共有guestを変更せず、network none・2 CPU/6 GiBで逐次実行。
全profileが初回完走し、各SQL48/48・isolation23/23・TAP5 files/231 assertions、
skip/TODOなし。中央staticは46/46、raw SHA-256
`a4f028d48031ebb34a9bf5af2b4d3d5fa14787771d3bb4a3b362e3b2f222bc87`。

| profile | 実PG・image ID | 実ICU / Unicode / UCA | Unicode mode |
| --- | --- | --- | --- |
| PG18通常 | 18.7 Debian 18.7-1.pgdg12+5、`pggql-q196-resume:18-bookworm` / `8cff7193561607aea7c9567d92868fc0cafad654d063aa5c36b707b07edcab16` | 72.1 / 15 / 15 | Unicode16 server-only |
| PG18同期 | 18.7 Debian 18.7-1.pgdg13+5、`pggql-test-base:pg18-trixie` / `c0652258aaf97aee46d57ee378641bde990fe2b1c2abe39da7768839e6ca8b15` | 76.1 / 16 / 16 | Unicode16・CLDR46 full |
| PG19通常 | 19.0 Debian 19.0-2.pgdg12+1、`pggql-q196-resume:19-bookworm` / `27e3056f9f86a31dfb809daab5531fbc36f2b35674f23e34fb9d029e0d00f074` | 72.1 / 15 / 15 | Unicode17 server-only |
| PG19同期 | scratch PG19.0をBookworm image内でbuild | 78.3 / 17 / 17 | Unicode17・CLDR48 full |

PG18は前回matrix担当の固定guest runnerを使い、PG19通常/同期は前回matrix担当の固定wrapperを使った。
PG19同期は固定PG19 source archive・ICU 78.3・bison/flex/m4の5入力をreceipt SHAと照合し、
`--enable-tap-tests --with-llvm LLVM_CONFIG=/usr/bin/llvm-config-19 CLANG=/usr/bin/clang-19`
（LLVM 19.1.7）でbuild。PostgreSQLとextensionの実リンク先はscratch ICU `.so.78`。
Unicode16/17それぞれ5 corpus（NormalizationTest、UnicodeData、DerivedCoreProperties、
SpecialCasing、CLDR CollationTest）の全10ファイルを前回固定pinと照合し、PG19同期build
archiveの5入力もpin一致。runtime probeのPG18非特権 `matrix_reader` はhelper execute可、
通常profileでは非対応hostとして期待 `0A000`、同期profileではa/b=-1・正準等価=0。

各PG major/profileの全ケースlistを変更なし `tools.iso_coverage.check_log` で照合し、
各76件、suite順序、SQL/isolation完全性、TAP名・合計231を受理。通常/同期の
cross-major実case intersectionは別々に各76件、sorted newline SHA-256は双方
`fe974546728d71444cab7d0b445ac8cf99c480f3c175bca2757740ca1801b07c`。
checkerはTAP総数1/226/230を拒否し、skip/TODOなし。変更なし `check_unicode` は
通常server-onlyと同期fullを受理、反対modeを拒否。Unicode counts:
Unicode16 normalization19965/399300 comparisons per path、identity275446、
case2981/5962、digits760、XID2224126。同期CLDR46 adjacent204518/ties25199/
NFD differences20876/canonical59895。Unicode17 normalization20034/400680,
identity280248, case3037/6074, digits770, XID2224126。同期CLDR48 adjacent206267/
ties25432/NFD differences21109/canonical60102。

各rawはguestの標準出力・標準エラー全体。suite digestは回帰/isolation/TAP部分、
Unicode digestはUnicode suite部分に対するSHA-256。

| profile | raw SHA-256 | SQL/isolation/TAP SHA-256 | Unicode SHA-256 |
| --- | --- | --- | --- |
| PG18通常 | `55807c3abb7e23289a2e53ae20b9df66fb8b9fe04b3fe4dde441346b4b27fa62` | `78a112668a8fc0947081184fbe6fac399d99a313be5edc5b663eae9b7d0ec1d4` | `d97657c4f1013e6be8765e602e3dbbaef35420cf74351eb2ef115b98f9b830ae` |
| PG18同期 | `da1cc560674ea889207bd5b5def456282c1040497f6f3007ea088e9532eac9eb` | `b7cd14797887845d02519a29354247bc73b27a6d78092f2e26ac7a7bbaf8d5bf` | `48abdec09f1970a761f8e713b27aaef111583d11f4fdae916335662f330b0a76` |
| PG19通常 | `ddf2bd596331701abebd3924f7259bc13284cbbf0274ad26f2845230eb223c0b` | `f511b7d99642cea65c9a31713817163d9719e1e9002aa806bb922b8294feecbe` | `f9e21942fb34e6d3f4a5289ce6da780ae2b38f1a588d384e6ee29c25917848c4` |
| PG19同期 | `edfbcf1aff7c7a813ffcf2086f48c0a1bbbf440939b0200f15077b31542adb9d` | `77e3737716c61bafc961bbec247bf7efe29bee338819f6dcd4c3bbe882fab10a` | `055df4718e7a55058de9b52260cb421801bf9641ee13ea087ce38bfedad70349` |

変更なし `index()`→`evidence()`→`evaluate()` に通常と同期の実case intersectionを別々に渡し、
両方 `server_unicode_ok=True`、同期だけ `unicode_ok=True`。これは
`iso_coverage.py --bases` のraw再実行ではない。両評価ともrequired1325で、
通常1196 pass/125 partial/4 unverified、同期1200 pass/125 partial/0 unverified。
§24.2は通常6 pass/2 partial/4 unverified、同期10 pass/2 partial。
model/semanticsは双方partial、`conformance_percent=null`。通常Unicodeの4件を同期または
C33から補完せず、P1全体適合とはしない。MATCH実候補もこの凍結には含まれない。
HANDOFF追記以外に製品/テスト/coverage CSV/台帳/verdict/C33 opt-in/P2/P3、
main/push/PR/tagを変更しない。

## 再開点追記：C28/C5 shared EXISTS と C16外部root監査（2026-12-24）

中央親 `14c42efdae55d58f6d4a149b48ed1a61ef6f514e` の上に、独立候補のnetのみを
採用した。統合後の凍結 `e86b5b54a72be0650c646baebb568568e018c7c4`、
tree `dcb5a011c161092ecb559c944482d64f2368b327`、product/test
`12ea04b9fbff5d68da3fc5d3237aa05e8ac532fa926ea985714842810040e6fe`、
review `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`。
前記87e462bの4構成matrixはこの新指紋に帰属させない。

**C28通常匿名shorthand対照**：基底 `f3597e7` →候補
`6a20fb9f7720652a239457394786c952b84b87e4` の `query_minimum.sql` のみ14行、
full-index binary diff SHA-256
`382d10de39e6cb02fb7768e76301063b7bef3d1fe092ead04653efa9365bfc57`。
中央では変更済みWhite_Space hunkのためindex headerは異なるが、その他のパッチ本文は一致。
候補担当の最終入力でPG18/19通常の `query_minimum` 各1/1。匿名bare witnessと
implicit TRUE projectionの真偽が `(true,false)` / `(false,true)` と切替わり、
両 `gql.flag` は空、公開引用alias `exists` と内部keyは別。
合法な生成GQL名やshared alpha-equivalence全般の証明ではない。

**C5 explicit shared test-only**：親 `da1eba3` →候補
`291daa709bf8abad51d2eb9475a9c6b68cdd33e3` は `test/types.c` 214行追加、
binary diff SHA-256 `f1699b824374fb8caf77e4895155ff97564c219e2c7d0cfe0f403e367447c7e5`。
担当receipt `bef73bf6-7cca-433f-b0a8-aaaecd372b26/files/shared-empty-exists-receipt.md`
SHA-256 `7a4032a914823a77ece761cded137400681911dcb41f5614305646e71c260848`。
候補PG18/19通常の `query_minimum` は各1/1。PG18親の別instrumentationでは
unitの180件にsites、匿名MATCHの非代表178件には物理sitesがなかったが、
公開結果の不一致とはせず、回帰は将来のsite構築も許容する。

**C5 filtered implicit sites限定修正**：親 `87e462b` →候補
`eb2a56ea0106c9b6dc67f4e744e2c5a25662e03b` の `plan.c`/`test/types.c`/
`query_minimum.sql`、通常diff SHA-256
`57ece25333ca98fd5b92f393c732204bf95b32effe1646f9dc02244f01e53d8b`。
担当報告では両stock PGでfail-firstと候補4 suite、formal 72を確認。
rootの1/2/0行・正負の順各180 distinct site、predicate未評価と非代表pointer保持、
公開値・両flagを検査した。代表との対応、unit空heading・固定匿名node/mapのguardに限る。
全生成合法性/alpha-equivalence/§4.8.1全体は未閉鎖。
中央統合時はC28とfiltered blockが要求する `Q286Materialized` の同一seedを、
先に実行されるfiltered blockに一度だけ残した。その他の追加・削除行は候補どおり、
C28の両公開値/flag対照も保持。元の候補実行は統合後の実測とは別帰属。

**C16 external-root静的監査**：親 `87e462b` → `31c2fb9` →
`82120c531b52b26d767f7c258ad1d8aa590c4742` の3ファイルnet、
binary SHA-256 `a1b322ca191e3ed37b202496cd9918b904624317bc0019018fe3da6e0e8d8b2d`。
最終3 blobは候補と一致。担当receipt
`1840b238-923c-4da7-9c0d-b00ba2a2d896/files/external-root-inventory-receipt.txt`
SHA-256 `ded2f81affc211ba4037e9bf3d1502e724b34ef0758ec604e1cfed210dd183e4`。
公式補正XMLの固定8 rootは605/622/628/662/708/757/758/772。
628/662の唯一の親chainは除外済456で停止、他は直接親なし。
757/758は明示 `seeTheRules`。別routeの必須child使用はそのwrapperの導出ではない。
25 feature arms/76直接参照（lexical 25、excluded 51）は別分類。
この監査は外部proseの再監査でも構文導出証拠でもなく、固定298/249/327/残78/
1,072 site・§5.2部分を維持する。

**中央統合版の実測**：凍結commitの新規archiveを使い、network-none・2 CPU/6 GiBの
専用guestでPG18.7→PG19.0通常を逐次build/installして
`make -s -f Makefile.pgxs installcheck 'REGRESS=query_minimum query_type_flow query_type_propagation query_static_review' ISOLATION= TAP_TESTS=`
は各4/4、対象以外のsuiteは未実施。PG18/19 raw SHA-256は
`29ae572fbdc428a859b783beddc38a3f075395e8f4f32bba518c286e2530c400` /
`2f39a33eec6a2006b1ea6fe8f3fe77c9f725a75a7ba2673f91eb8d3e8b90ebbc`。
公式XML SHA-256 `24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f`
をコピーして両分類を直接照合し、8 roots、757/758のopaque RHS、25 arms/76参照が一致。
synthetic focused 2/2、全static 46/46も成功。全static raw SHA-256は
`3f688aaaa72f9cc4533c071b27fe91606357189c8a2767267ac8230287ce3be1`。
4構成matrix・同期Unicodeはこの統合版では未実施。
P1最低適合は未完、共通台帳/verdict/C33 opt-in/P2/P3、main/push/PR/tag・既存refsは不変。

## 再開点追記：87e462b の新4構成検証（2026-12-24）

凍結 `87e462b18a556376e9793599b50d52d60681b47c`（親
`140074dec5692cf703c55c29d59af2ce3b6f2b54`、tree
`d582e6b77483b726df7cd04f95166fa1aeed1256`）の新規 `git archive` を使用。
product/test `86b4b65280e8e31b9dbd43da11785a7932b4043823a9d4e0e01565ca3184605d`、
review `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`
は実行前後の中央とarchiveで一致。PG18 guest内でも前後一致。
4専用guestは逐次・network none・2 CPU/6 GiBで初回完走し、各SQL48/48・
isolation23/23・TAP5 files/231 assertions。archive上の
`TMPDIR="$W" python3 -B test/check_conformance.py` は45/45、raw SHA-256
`d627a055a78fd285cbd50c7eeb03b065a285ca8d72f57925b368b902f086c009`。
旧f877や候補単独の実測は転記していない。

| profile | 実PG・image | 実ICU / Unicode / UCA | Unicode照合 |
| --- | --- | --- | --- |
| PG18通常 | 18.7 Debian 18.7-1.pgdg12+5、`pggql-q196-resume:18-bookworm` | 72.1 / 15 / 15 | Unicode16 server-only |
| PG18同期 | 18.7 Debian 18.7-1.pgdg13+5、`pggql-test-base:pg18-trixie` | 76.1 / 16 / 16 | Unicode16・CLDR46 full |
| PG19通常 | 19.0 Debian 19.0-2.pgdg12+1、`pggql-q196-resume:19-bookworm` | 72.1 / 15 / 15 | Unicode17 server-only |
| PG19同期 | 19.0固定source、PG19 Bookworm image内scratch | 78.3 / 17 / 17 | Unicode17・CLDR48 full |

前回f877のPG18 receipt `matrix-pg18-f877.json` のrunner/runtime SQL/ICU metadataと、
PG19 receipt `matrix-pg19-extrema-choice-sub.json` の4 scratch wrapperを再利用し、
sourceとログは新規。root build/install後、postgresで `tools/test-container.sh` 経由
`make -s -f Makefile.pgxs installcheck`、続けて
`test/conformance/unicode.sh /ucd`（通常は `--server-only`）を実行。
PG19同期は `--enable-tap-tests --with-llvm LLVM_CONFIG=/usr/bin/llvm-config-19
CLANG=/usr/bin/clang-19`、LLVM 19.1.7を使用し、server/extensionの実リンク先は
scratch ICU `.so.78`。PG18公開root helperは非特権 `matrix_reader` で実行可能、
通常は異なるhost profileとして期待 `0A000`、同期はa/b=-1・正準等価=0。

固定Unicode16/17それぞれ5 corpusのSHAをf877各receiptのpinと照合。
PG19同期のPG/ICU/bison/flex/m4の固定archive SHA-256は順に
`a89fd70efbad6a08c7dbed8d4872e3af30170d9e5ca9dc7906523be95b4e692d`、
`3a2e7a47604ba702f345878308e6fefeca612ee895cf4a5f222e7955fabfe0c0`、
`00301cacacd98f2bece7cfc1d2eaf133596bfba4c5fd89d6bf5f8c3d51d62755`、
`e457c7052b77de6526b417387d676b63e1b51d4be36be255cf868b2a3c8f23ed`、
`54238d48d2b7b90c9146d156cfa0d80254c4892730c5b57fce8dee0747127228`。
Unicode16はnorm19965/identity275446/case2981/digits760/XID2224126、
同期CLDR隣接204518/ties25199/NFD差20876/正準59895。
Unicode17はnorm20034/identity280248/case3037/digits770/XID2224126、
同期CLDR隣接206267/ties25432/NFD差21109/正準60102。

以下のsuite digestはmarker間を抽出し、PG18 SQLには取得したPG version行を前置、
各SQL suite末尾に改行を一つ付与、Unicode suiteは両端空白を除いて計算した。
rawはguestの標準出力・標準エラー全体。

| profile | raw SHA-256 | SQL/isolation/TAP suite SHA-256 | Unicode suite SHA-256 |
| --- | --- | --- | --- |
| PG18通常 | `060e52634b0ae52a720487aafa8de32338eb2edd7aba43fd941f8c86bc3ad772` | `16e30bfc19e6812bd00922b6fc4fd90f0232527ff09c99ee172e794dc3c05595` | `c7348a711c2ffd41aefd6f451eb10e9d4c986a5aedd930bc6f5ffa8dbd90ff83` |
| PG18同期 | `8d52fbb669960a582a4011a523a64a9efa1b3bc2b5cf4ca0b2c0a2e66168cf24` | `c4ff9c0eea5e44b2f3ac9807721b60829a2a9fdda1850160c79fdbf88a1fd532` | `619eca4746994c7b3f00044985064870a40962ce352da3c66ef9afec3a48edbb` |
| PG19通常 | `f0909676662786e3db59f2f224facef2911746ba873a5bf407ad0c11cf555201` | `64de17800079fb74fe0e14e3f0ee412a40f3b0f40dd6788c2eda10ad55d17e8d` | `28ef9129190f807ab13d718b59b4cbcccb9f4fddd7a03a1338e99c6cfdf910b3` |
| PG19同期 | `f129e94259478a333afc150f3e91a975858112b90d6823b89201e641ffb5d8a7` | `ca3e8b15a3c21f09d0c5ee61083e0973775e0294bd22dd65bd3c9e765ed78cb8` | `16da2792579d08e8475e5f7d9a71e830a7c4537cdfc91656c39058858ff58219` |

既存 `check_log` は各76実case名・suite順序と件数を受理、skip/TODOなし、
TAP総数1/226/230の負対照を拒否。`check_unicode` は各実modeを受理し反対modeを拒否。
通常/同期の実cross-major intersectionは各76、sorted newline SHA-256は双方
`fe974546728d71444cab7d0b445ac8cf99c480f3c175bca2757740ca1801b07c`。
変更なし `index()`→`evidence()`→`evaluate()` に各intersectionを別々に渡し、
両方 `server_unicode_ok=True`、同期のみ `unicode_ok=True`。
`iso_coverage.py --bases` のraw再実行ではない。
全3651規則・required1325で、通常1196 pass/125 partial/4 unverified、
同期1200 pass/125 partial/0 unverified。§24.2は通常6 pass/2 partial/4 unverified、
同期10 pass/2 partial。model/semanticsは双方partial、
`conformance_percent=null`、旧評価と同数。通常Unicodeの4未検証を同期/C33で埋めない。
本結果はP1全体の合格ではなく、共通台帳/verdict/C33 opt-in/P2/P3は不変。

## 再開点追記：C5匿名等headingの明示EXISTSとMATCH診断評価（2026-12-24）

中央親 `dfb9d2e846c7fab8beb79660726a0a25cd594561` に、別基底
`ab1fad469322434a4e37824144ecd11c36f921a8` のtest-only候補
`da1eba359719c69dfc1171be44aabbd5eb124de6`（tree
`df21a0a5ba70fc41328da00c0683b62ecfb98e5f`、保護ref
`refs/pggql/candidates/empty-heading-exists-ab1fad46`）を適用した。
候補・中央のnetはいずれも `test/types.c` に199行追加のみ、binary diff SHA-256
`43b4222c3f4a006f5055cff113b9172a6b384b58946c74f65060580cb55a73a4`、
最終blob `2ffc14f894e2c07eb15ccbeb69e105c887cee96c` は候補と一致。
中央凍結 `140074dec5692cf703c55c29d59af2ce3b6f2b54`、tree
`82efe20fd5ef4c253cf6b79c3d8b869d29e00b0c`、product/test fingerprint
`86b4b65280e8e31b9dbd43da11785a7932b4043823a9d4e0e01565ca3184605d`、
review fingerprint `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`。
製品C、共通台帳、scope/verdictへの変更はない。

**候補担当の別実測**（receipt
`bef73bf6-7cca-433f-b0a8-aaaecd372b26/files/empty-heading-exists-receipt.md`、
SHA-256 `ac9e7e9d6a11708cb838cc04d083536e0a9487096cd87a2ff00775cb326b250d`）。
親のPG18.7/19.0通常Bookwormで公開対照18件と到達/空9件、候補では同両版の
`query_minimum query_binding_tables query_type_resolution query_type_propagation`
各4/4、static 42/42。unit/匿名N/匿名Missingの1/2/0行をroot/child独立に組合せ、
mixed/全NULLの2配置18件で、全NULL 1行もEXISTS true、子0行のみfalseを確認。
空headingのprojection resultと0行のmaterial tableを区別し、exact scale 0、
nullable BOOL、STRING bytes/NULLとordered fieldsを観測。9件は到達時の `22012` と
既存DETAIL、および空caller/childの非到達を対照。匿名等heading・明示nested RETURNの
有限の最低到達証拠であり、従来のnamed MATCH観測は局所のまま。
別途PG18のinstrumentationは公開parent receiver/tupleのみを観測、
childは生成SQL→EXISTSで消費されるため実child列の公開とはしない。
shared/compiled/hybrid/staged/omitted等は未閉鎖。

**中央の統合後実測**は上記凍結commitの新規 `git archive` を使用し、候補単独結果とは別。
`pggql-q196-resume:18-bookworm`（PG18.7）→ `:19-bookworm`（PG19.0）の順に、
各専用guest（network none、2 CPU、6 GiB）でbuild/install後、
`make -s -f Makefile.pgxs installcheck REGRESS=query_minimum ISOLATION= TAP_TESTS=`
を実行し各1/1成功、serverは正常停止。追跡入力のarchiveと実行前後の中央の両fingerprintは一致。
PG18/19 raw log SHA-256は
`be21953b56c7dacc5e58521a3131f45f150ac86333ce19ed226bf9237fd3263f` /
`8f0f86981da3ef51ad264eac27f10f48e496cd36d03bd8190d150f923b35af01`。
他3 suiteやstatic 42は候補担当の結果であり、この統合入力に転記しない。
同期Unicode・全4構成matrixもこの入力では未実施。

**未採用MATCH assessmentの別実測**：基底 `f3597e7`、候補
`138c1af4b5a59b879c1422fd07f50ed8b9bc274b`、receipt
`03057e52-71b2-4d8d-8fd4-28c11a905dae/files/match-ga04-adoption-inventory-138c1af.md`
SHA-256 `16f15e6f15139b8b9ce4c89a6ff7b676ad0636411c7c516e20cdeeaf45c935ef`。
PG18/19各9 suiteのfresh実行は親9/9成功、候補は同じ9 suiteすべてで旧flag assertionに
初回失敗。各suiteは初回失敗で停止したため影響の下限であって全件数ではない。
25件のfocused診断とrequest値/到達 `22012` は成功し、実行意味論の変更なし。
期待の一括変更やGA04除外はせず未採用。named identity等は匿名対照で代替できない。
C33 opt-in・P2/P3、main/push/PR/tag・既存refsは不変。P1最低適合は未完。

## 再開点追記：C16 White_Space bridge と C1 有限観測（2026-12-24）

中央親 `c59cb19542ce6de62191f8622f880433c45ab798` に、別基底
`f3597e788add0388377f5e339a060ba7d06582af` からruntime候補
`0e00e28f23fcaf57fb1ced173ab01d51f44c6584`、CSV修正
`cd3f97140268d55050944b735be098c98bf29358` の順に適用した。
それぞれ保護ref `refs/copilot/candidates/whitespace-repertoire-IBaE4y55` /
`refs/copilot/candidates/whitespace-csv-0tlvnlGS`。中央の適用commitは
`f289c479173fefc496d62e6190bc3e0e9e9d27cb` /
`d713a46b0018ae8c1d174c30a8d89ae92961304d`。
対象は `test/check_conformance.py`、`test/conformance/README.md`、
`test/conformance/whitespace_bridge.py`、`test/sql/query_minimum.sql` のみ。
4 blobとも最終候補に一致し、中央親→適用後のbinary diff SHA-256
`f7aa8b4b0291b7c1c3bd34517969da304e6375f06a96531738fe8d9d451e72da`
は候補基底→最終候補と同一。CSV follow-up差分のSHA-256は
`ac6c1fd93db67337a51cc37eb767ad69022529819c7d4ef627a48a8106af7073`。
製品C、共通台帳、scope/verdictへの変更はない。

**runtime候補担当の実測**は `0e00e28` に帰属し、receipt
`1840b238-923c-4da7-9c0d-b00ba2a2d896/files/whitespace-repertoire-receipt.txt`
SHA-256 `6b9cbbb7f12974d87fa9f653b62ded17b10dd5e80d397b98ddd87d9b2d77e135`。
通常Bookworm PG18.7/Unicode16、PG19.0/Unicode17で、既存25 sourceと拒否3の実例、
各100 UTF-8 skip spans（末尾25を含む）を観測。25点はpinned PropListの
White_Space全集合と一致。XML 755のwhitespace choice/repeatと外部756の有限述語を接続し、
756を直接XML terminalとしない。両版 `query_minimum` 各1/1、paired checker成功、
static 45/45。先頭whitespace、comment/newline規則全体、§5.2全体は未閉鎖。
固定298/249/327/残78/1,072 siteの集計は変更・再集計していない。

**CSV follow-up担当の実測**は `cd3f971` に別帰属。receipt
`1840b238-923c-4da7-9c0d-b00ba2a2d896/files/whitespace-csv-receipt.txt`
SHA-256 `586f428576003321bb69398b83527a963e6a38fbcc64a3032779574119355f41`。
正確なCSVヘッダー順と不足・余剰列/行を検証し、読書きにUTF-8を指定。
focused 2件は成功、PG・実CSV・公式XML/UCDはfollow-upで再実行していない。
中央統合後のquoted 1件とwhitespace 2件の直接静的テストは3/3成功。
新たなPG実行・4構成matrixは行わず、旧matrixを新指紋に帰属させない。

**C1別レーンの有限観測**は基底 `ab1fad4`、PG18.7のみ、製品修正なし。
flag空の通常 `RETURN 1/0 AS v` はGQL DETAIL付き `22012`、続いてSQLSTATE
`25P02`/INERROR、COMMIT tag `ROLLBACK`/adapter `40PGA` となり、
先行SQL行と補助GQL書込みはいずれも消えた。明示SAVEPOINTでは
ROLLBACK TO後に外側書込み/XIDを保持してCOMMIT。先行GQL書込みはGD01/GQ01の補助で、
named MATCHの読み戻しも全programの最低適合証拠に含めない。
既存TAP/clientと重複する基本引当であり、§24.5.3のsource optionと
§4.6.4のhost boundaryを同一視せず、SAVEPOINT/handlerのstrict境界は保留。
PG19未実施。probe/output SHA-256
`8ea630f1137321ce04a338c66e0d0bebdfa6b39a4e8da503f7f47ddd36c71451` /
`5aab3989d10e20b89289c08ee7121d93a5a8da8fdb1c70152ed84058dc64e6a0`。
MATCH GA04試作とC33 private ICUは未採用。P1最低適合は未完であり、
共通台帳/verdict/P2/P3、main/push/PR/tag、既存候補refsは変更していない。

## 再開点追記：C16 bounded quoted repertoire と別レーン証拠（2026-12-24）

中央の前HEAD `ab1fad469322434a4e37824144ecd11c36f921a8` から、候補
`f3597e788add0388377f5e339a060ba7d06582af` へ指定どおりfast-forwardした。
候補は前HEADを直接親とし、tree `f04df1f2b7abf2324255d8057e5a33b4b6403afd`、
保護ref `refs/copilot/candidates/quoted-repertoire-sJD5tDTa`。
4ファイル・501行追加のみ（test checker/README、quoted repertoire bridgeのSQL/Python）で、
製品C、型/plan、台帳、HANDOFF、scope/verdict/formal model変更はない。
binary net-diff SHA-256
`9ec2b9c6dde12301ccacccff9116ba58cb1e23a7f6f778ba06ac7e6bec559145`。
候補後のproduct/test fingerprint
`a6c4be18177aafbf35f2f3f0aedb91a467260c37b748aefba26e1b5858a50cbd`、
review fingerprint `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`。

**C16担当の有限実測**（receipt
`1840b238-923c-4da7-9c0d-b00ba2a2d896/files/quoted-repertoire-receipt.txt`、
SHA-256 `c6f480155b151e3bdc01012613c9c21db48ca344bd17c556f549cd7a887ad4b7`）。
PG18.7/Unicode 16.0 と PG19.0/Unicode 17.0 の通常Bookwormで各432入力
（406受理、26拒否、うち11はlexer通過後parser拒否）を、固定XML/UnicodeDataから
実C token bytes/span/decoded text、pre-plan C expressionまたはalias、公開値まで照合し、
graph-free/graph-aware flagsがともに空であることを確認した。対象は文字列、
引用符付きalias、有限な空白・区切り・escapeの組合せであり、全字句集合ではない。
XMLの784 space terminalは両元フィールドを保持して検証した後、監査コピーのみU+0020へ正規化。
643/647/814はprose条件に基づく有限外部置換で、XMLの直接子だとは主張しない。
U+0000はこのobserverの対象外で既存framed carrier回帰に委ねる。
両版の `query_minimum`/`query_binding_tables` は2/2、paired checker成功、
static checker 43/43。固定派生監査は298 inputs、249/327 distinct production IDs、
78 missing、1,072 sites（sampled 536、partial 76、unverified 442、external 18）。
同期Unicode、全4構成matrix、isolation/TAP、§5.2全体は未実施・未閉鎖。
これは字句適合全域やP1適合を示すものではなく、既存指標を変更しない。

**MATCH別レーン**は基底 `ab1fad4` のPG18のみ。12独立bagと7到達対照の有限観測で、
匿名 `{}`↔`{}` は最低適格な限定実測、初回named `{}`↔`{x}` は空候補でも不等、
後段の同名headingは局所確認にとどまる。診断候補は未採用で、PG19や他経路へ一般化しない。
receipt SHA-256 `d109cc4a51733307bc72e1dd1913eb6172107d6a9236fb05e6f846570980033d`。

**C5別レーン**は基底 `ab1fad4` のPG18/19でnative correlated EXISTSを有限観測。
NODE/exact-scale-0/nullable-BOOL childについて2/1/0件とdescriptorを確認し、
childは生成SQL→EXISTS、公開tuple adapterは親側のみ。これはnamed MATCH内の局所証拠。
生成SQLを書き換えたinstrumentation実行を、通常実行の評価回数・順序の証拠へ転記しない。

**C33は opt-in の別候補として未採用。** `7ee83c0a035bc90ccbe2dfa88d610b7a7ef5d20e` /
receipt SHA-256 `7b850e458600d5f60d5bc47ff5f68ebca198dc85d453a6381c1182d9384289c9`。
両版のpinned UCD/CLDR wrapperは成功したが、host ICUは不変で既定同期gateは拒否。
よってこれは既定同期構成やhost Unicodeの適合証拠ではなく、任意候補の範囲に限る。
以上の各laneは基準revision・実行者を分け、候補C16に別laneの実績を帰属させない。
共通台帳/scope/verdict、C26/C33採否、P2/P3、main/push/PR/tagは変更していない。
P1最低適合は未完。次は未解決の必須規則と根拠が明確な候補を優先し、
全字句集合、§5.2、MATCH初回named heading等の未確認範囲を部分判定のまま扱う。

# pggql 1.0.2 開発の引き継ぎ

## 再開点追記：C29行全体DISTINCTとC3/C20有限観測（2026-12-24）

中央親 `1511556880691aaa30db9ede3425defea98627c4` からC29 test-only候補
`c6fc2523d82b83cd18792998a31e6a6101fa8ddc`（tree
`2da0feb4fe4308e5c47147ae6ab32de86b8d3cf9`、保全ref
`refs/pggql/p1-distinct-whole-rows-20261224`）へfast-forwardした。
唯一の差分は `test/sql/query_binding_tables.sql` の61追加行、blob
`89ed23e29e66f1a10baa56e0e4d9d994fa3be9d0` →
`12bce11f9efaf0d357cde3a6405c37156129a551`。
`git diff --binary` SHA-256
`8d5760fd6f2000c012f963fbb2b81bf80b3468a39840488faf171eefc1dbc01b`。
製品/ABI変更なし。product/test指紋
`028f7331ee6630792ca0893774dba866c3d2bd9e6b3f0d0c28df6cede925dd28`、
review指紋 `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`。

**C29診断担当の別実測。** 基底 `1511556` のPG18.7/19.0通常Bookwormで
A=(exact 2^53,float 1)、B=(float 2^53,exact 1)のALLは両元タグ組、
DISTINCTは元A/Bのいずれか1行（実観測Aだが代表を固定しない）。
exact 2^53+1を持つCを加えるとALL3件/DISTINCT2件でCを保持。
列交換と空入力を別に対照し、typed `property_scalar_send` の完全な組と
unpack数値型を測った。JSONBを元タグの復元には使わない。
候補はこの有限境界だけを回帰化し、両PGで
`make -s -f Makefile.pgxs installcheck REGRESS=query_binding_tables ISOLATION= TAP_TESTS=`
各1/1、static42/42。候補でTAP・全SQL・4構成matrixは未実施、中央でもPG再実行なし。

**C3/C20 MATCH担当の基底実測。** 別receipt
`03057e52-71b2-4d8d-8fd4-28c11a905dae/files/fixed-match-edge-candidate-order.json`
SHA-256 `b4a5f8a0fa46358061037cbe755346226579c524133dd295fcb13a4bbc62f6b5`。
基底は `1511556`、product/test
`73c0971d0e467942a93f73b2f7220be987ab3982e49032c971c15553597bde00`。
両PG通常の固定MATCH連鎖で同じ両端のedge 3/4と、後続の同一全heading `{a,e,b}` を使用。
identity不一致edgeの局所CASE除算はidentity結合より先に到達し、DETAIL付き `22012`。
選択しないCASE、安全bagの独立 `EXCEPT ALL` 両方向、ラベルなし/空入力0件、
重複入力も対照した。局所実行で疑いは再現せず、追跡差分なし。
PG18/19 raw SHA-256は
`a5344f9733bf338879c69a3325c4e1fb5185b3eba90d722f93e62ece2288fea4` /
`42ce8058f6f4e9131815daa03e356e15c352206597d48561505413247ecac0a3`。
通常fixed経路のみで、packed/child等を一般化しない。

**規範はコーディネーターの原本/Cor.1別照合。** C29は§14.11 GR3–4、
§22.12 GR2、§22.11 GR2(d)の投影→同値判定と同一性の区別に限定。
Note416やIV011・型は別証拠であり、一般の型変換やJSONBタグ保全は主張しない。
Cor.1 §14.11の変更はGROUP側SR10(a)(ii)のみ。C3/C20は§16.3 SR18–20・
GR6(c–g)、§4.3.6自然結合、§22.13 SR2(d)/CR1、§4.4.2/§4.15.4の
全値比較を分離して確認、Cor.1は当該箇所を変えていない。
原本のunit/初回名前付きheadingの問題はこの観測で閉じない。
候補と基底の実測は別帰属とし、旧f877d9dの4構成結果を新指紋へ転記しない。
P1/台帳/scope/verdict/C26/C33、main/push/PR/tag・既存保護refは不変。

## 再開点追記：f877d9d の新4構成検証（2026-12-24）

凍結 `f877d9d3eabeb6eefb22c630f72f0a0e2fb7c45d`（親
`09951a7169147cfd2be070a3ea5df6ca55ad276c`、tree
`5d7107637d43b20c60aa324db62fdb66ba8782f8`）の新実測。product/test
`73c0971d0e467942a93f73b2f7220be987ab3982e49032c971c15553597bde00`、
review `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`
は実行前後で一致。各版の通常・同期は初回完走し、各SQL48/48・isolation23/23・
TAP5ファイル231/231。中央static42/42（`TMPDIR="$W" python3 -B test/check_conformance.py`、
log SHA-256 `ea61989d0ae74edf4bf3b8175754675753ab3089675b0beda3930c0c853dec91`）。
変更なし `check_log` は各76 named casesを受理、PG19ではTAP総数1〜230をすべて拒否。
旧ログや候補担当の対象SQL5件の結果を今回に転用していない。

| profile | 実PG・image | 実ICU / Unicode / UCA / CLDR | 検証mode |
| --- | --- | --- | --- |
| PG18通常 | 18.7 Debian 18.7-1.pgdg12+5、`pggql-q196-resume:18-bookworm` | 72.1 / 15 / 15 / 42 | server-only Unicode16 |
| PG19通常 | 19.0 Debian 19.0-2.pgdg12+1、`pggql-q196-resume:19-bookworm` | 72.1 / 15 / 15 | server-only Unicode17 |
| PG18同期 | 18.7 Debian 18.7-1.pgdg13+5、`pggql-test-base:pg18-trixie` | 76.1 / 16 / 16 / 46 | full Unicode16・CLDR46 |
| PG19同期 | 19.0固定source、PG19 Bookworm image内 | 78.3 / 17 / 17 / 48 | full Unicode17・CLDR48 |

PG18担当とPG19担当は各自の新archiveを使い、専用guestを6GiB/2CPU・networkなしで
逐次実行、root build/install後にpostgresでsuiteを実行した。PG18の権限のある非特権
`matrix_reader` によるroot比較は通常で未対応host profileの期待 `0A000`、
同期でa/b=-1・正準等価=0。PG19同期は固定PG/ICU/bison/flex/m4のarchiveおよび
Unicode/CLDR corpusを照合し、
`--enable-tap-tests --with-llvm LLVM_CONFIG=/usr/bin/llvm-config-19 CLANG=/usr/bin/clang-19`
でbuild。serverとextensionの実リンク先は専用ICU `.so.78`。
image ID・実container argv・runner全文・固定入力SHA・実version/linkageは各receiptに保存。
実際のsuite commandは以下（通常 `$mode=--server-only`、同期は空）。

```sh
# PG18
runuser -u postgres -- sh tools/test-container.sh make -s -f Makefile.pgxs installcheck
runuser -u postgres -- sh test/conformance/unicode.sh /ucd "$mode"
# PG19
runuser -u postgres -- sh tools/test-container.sh sh -ec \
  'pg_config --version; make -s -f Makefile.pgxs installcheck'
runuser -u postgres -- sh test/conformance/unicode.sh /ucd "$mode"
```

各 `check_unicode` は適切なserver-only/full modeで受理。Unicode16は
norm19965/identity275446/case2981/digits760/XID2224126、同期CLDR隣接204518/
ties25199/NFD差20876/正準59895。Unicode17はnorm20034/identity280248/
case3037/digits770/XID2224126、同期CLDR隣接206267/ties25432/NFD差21109/正準60102。
通常を同期として扱わない。

PG18担当の新receipt `03057e52-71b2-4d8d-8fd4-28c11a905dae/files/matrix-pg18-f877.json`
SHA-256 `ee7945b8a54d66e691a54f050934a63f86964c0378e1a0160e08f14157067e1e`、
PG19担当の新receipt `19f85598-9f92-4701-a80c-43b9e59366b2/files/matrix-pg19-extrema-choice-sub.json`
SHA-256 `cdf7031e0b0edd1bf297c32c040003c6b85e46d8b33a68343d99cc8ee929d6bc`。
以下の12 digestは今回実行のraw完全ログ・SQL/isolation/TAP suite・Unicode suiteに各々帰属する。

| profile | raw | SQL suite | Unicode suite |
| --- | --- | --- | --- |
| PG18通常 | `4eca34b264fed10d727a82045662b7eda57ea96da1639faae83b8f143f0e2603` | `271c947fb9380cbf5ef46064db6e8e70c31c42952755cb0d9cbea435dba58600` | `cc23623b442aa72d327bf32ac79b3a76e7dca5fb67965001ccb12572d0460db1` |
| PG19通常 | `8b04d0bde04435fe580b10b8d29ee313c6bcc2ac934731f4fc76e9b9611b27aa` | `f7aaa49f0d2335218ccd637833e71b77007507b2b774013c2c0553ba81d490fb` | `ab8cf951b8b60672e22ef32ae07abd59a6a5a34321647f2fa87e73ef3cf191b9` |
| PG18同期 | `104099300b3299fad35d03cde4e85a0a20ef6e7517a10f1a85d44d510229006c` | `a3250ff7be93e4bc5c6bc138b69b5c7243d575f11884e5b372ea439d6de61c96` | `03bfdfdff5a814e8f8e19142cea45c52314088cbe12ffd391dabd8238595196d` |
| PG19同期 | `fff806ede3e51340c5e488690956b9621c6e98d3b3eb41612eb60a57da41eb80` | `3f142a6a373503477c6d2d20f6e8c2216eb909f223fa54774e86de4c4814a27d` | `d75bb6a785c7a815d2ded60222e6361f1e6f32b6ed4d2e1a79e3bb3bfa3bb6f4` |

両receiptのSHA・revision/親/tree/指紋・mode・exit/result、4実case listsと
固定MakefileのSQL48・isolation23・TAP5を照合。通常・同期の実intersectionは
別々に各76、sorted newline SHA-256は双方
`fe974546728d71444cab7d0b445ac8cf99c480f3c175bca2757740ca1801b07c`。
それぞれ変更なし `index()` → `evidence(rules)` → `evaluate` を実行、
`server_unicode_ok=True` は両ペア、`unicode_ok=True` は同期のみ。
`iso_coverage.py --bases` のraw再実行ではない。

再集計は旧結果と同値。全3651規則、required1325/excluded1735/restriction270/
relaxed3/reference318、pending0。通常は1196pass/125partial/4unverified、
同期は1200pass/125partial/0unverified、fail/witnessedは0。
observedは通常1321（99.6981%）・同期1325（100%）、
classified_pass_percentとprogress_percentは通常90.2642・同期90.566。
両 `conformance_percent=null`。§24.2各12は通常6pass/2partial/4unverified、
同期10pass/2partial。model/semanticsは両partial、その前提はそれぞれ
299pass/57partial、1190pass/123partial。`24.2:1` と
`3.all/string/boolean/integer/float` はpass、`2.version/UTS10/UAX15/UAX31` は
通常unverified・同期pass。分母や判定は変更していない。

次の再開点：C7の複数警告はtest-only診断であり全経路を閉じていない。
両closed choice減算は非optional・非grouped単位MIN/MAX即時exact比較の
同宣言・非再帰の限定形で正負の早期22003を修正。一般GROUP・複数行集約・
optional・open/replay・nested choice・異宣言等は未確認。除算は有限対照のみで
一般化不可。通常Unicodeの未検証4件は同期やC33の結果で埋めず、C26とC33は保留。
P1適合は未完のまま。台帳/scope/verdict/C26/C33、main/push/PR/tagは変更しない。

## 再開点追記：単位extremaの両closed choice減算（2026-12-24）

中央親 `09951a7169147cfd2be070a3ea5df6ca55ad276c` に候補
`e1a5bf8024cda70c9a3203d2f9f9207af192fec8`（独立直接親
`019655211000034c0d1ee809e4fda5f8a95e9569`、tree
`564918d21da0433104bf62f82795dac5f4909fdd`）の4-file netのみを採用。
保護ref `refs/copilot/candidates/unit-extrema-choice-sub-bef73` は維持。
親→候補 `git diff --binary` SHA-256
`022eb1c73023d6914af5b3ea71b5e870a3a66cd84f25a46e79d383abca1c4444`
を照合し、plan.c・query_type_resolution/003/004を候補blobそのまま、
C7 `test/client.c` とC16証拠・旧HANDOFFを保持。
候補product/test指紋 `cf8e798fd6e3eb81aca34ac9601b386b16ceceb3bec5c95fb4ef1585c69de504`、
中央統合入力 `73c0971d0e467942a93f73b2f7220be987ab3982e49032c971c15553597bde00`、
review双方 `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`。

候補担当 session `bef73bf6-7cca-433f-b0a8-aaaecd372b26` の
`files/unit-extrema-choice-sub-receipt.txt` をSHA-256
`7e4b583cfff3b8249bbc9ebf82d422c286db4a3535c3db5b7569079823dfcb55`
で照合。以下は候補担当の別実測。PG18.7/19.0通常Bookwormの親では、
非空unit MIN/MAXの両choice減算による正・負は尺度16000で成功、17000で早期
`22003`、17000のゼロは成功、空は0行。候補では正・負・ゼロの比較、
選択/未選択 `22012`・空・NULL・真のSQL numeric公開時の `22003` を確認。
要求別01G11警告/DETAILは各1/2/0件、合計各612。必要helper欠落/無所有時の
fallbackと不要divideへの非依存を保持。別instrumentationの減算traceは
右choice内16乗算→左16をunit 1/2/0行で32/64/0回。公開値の測定と区別する。

除算の製品変更はない。両choiceのP/P、P/(2P)、P/(3P)と到達ゼロの有限対照は
親・候補の両版で期待どおり、直接商の宣言/公開尺度は1000。この直接形では
広尺度結果を作れず、一般除算の適合は未検証。
候補のclean対象SQL5/5・全TAP231/231・static42/42は独立候補の指紋に帰属。
PG18/19 raw SHA-256は
`a103420556ae541b81cc3350fb298c23589259ba461b980812f8547fa28b46b2` /
`7020122d343af2621fb770e37eb361a0bfabd3b011aad2a15a3e11de5cc3f718`、
staticは `08cda6a3174d8abbb3d40f265855b1b2b0931422940a50dc87355eccee2c382c`。

規範はコーディネーターの原本/Cor.1別照合に帰属：§14.11 GR3(b)、§20.7、
§20.9 SR6/SR8(c)/GR5/GR7(a)(iii)、§20.21 SR1(b)(ii)/(iv)・GR5。
Cor.1は当該SR1/GR5の選択を変更しない。対象は非optional・非grouped単位
MIN/MAXの即時exact比較で、同宣言・非再帰closed CASE/COALESCEの既存ペア
gateへのSUBTRACT追加だけ。nested choice・NULLIF資格・mixed scale・一般GROUP・
open/replay・C26/C33等は未確認。旧4構成の結果を新入力へ転記しない。
台帳/scope/verdict/C26/C33、main/push/PR/tag・既存保護refは変更していない。

## 再開点追記：C7/C31 CASE複数警告のwire証拠（2026-12-24）

中央親 `019655211000034c0d1ee809e4fda5f8a95e9569` から、
独立test-only候補 `e3de13f447b8d44fff9c8013efe30ae70744b294`（tree
`c1b53d9682d24137b4a1dfa96cf30bd00c3b68f7`、保持ref
`refs/pggql/p1-case-warning-20261224`）へfast-forwardした。
唯一の差分は `test/client.c`、blob `392c0ada95cf6a11b4781d0a39654583b8de027c` →
`9e40ac231ea6167bd914cc6603ea32b4690a86f6`。`git diff --binary` SHA-256は
`f63abbbce494bd86fad139840b25d88e383e0408d863a768ede79048e4b3d269`。
製品は不変、product/test指紋は
`9db87d6a692413cc0a46c00d80ffb36a6cc192c35f8e886a65b8f26cb9527bb9`、
review指紋は `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`。

以下は診断担当による候補 `e3de13f` の別帰属実測：
PG18.7/19.0通常Bookwormで各
`make -s -f Makefile.pgxs installcheck REGRESS= ISOLATION= PROVE_TESTS=test/t/005_client.pl`
10/10、libpqコードは `-Wall -Wextra -Werror` でbuild。
必須searched CASEのWHENと選択THENでそれぞれ
`EXISTS { RETURN COUNT(NULL) AS ... }` を評価し、結果true、両 `gql.flag` は空。
wire上でDETAIL付き `01G11` 2件の後にcompletion `01G11` 1件、
adapter最終状態も `01G11`。未選択ELSE対照では警告1件。
2件の後に到達する除算例外はDETAIL付き `22012` となり成功completionなし、
adapterも `22012`、次の新要求では `00000` に戻る。
2件は同一コードなので発生源順や異種warning優先は観測しておらず、
物理フレームの分離も未確認。既存の必須1件→例外、2件→空のSQL-only、
任意CAST/GC05/NEXTとは別のwire証拠。TAP総assert数は不変。
中央ではPGや新4構成matrixを再実行しておらず、旧b49f435の結果を新指紋に転記しない。

規範の帰属は別：コーディネーターの原本/Cor.1照合によれば、§19.4 CR1のGQ22は
直接のMATCH blockに限られ、RETURNを持つnested query代替とは別。
§20.7 searched CASE評価、§20.9 GR5によるNULL除外、§4.9.2 D5/IA002の
現在条件と追加状態の区別、§4.9.3 D13の例外優先を確認。
Cor.1 §20.7修正は今回のsearched CASE選択順を変更しない。
first-warning選択は実装方針であり、今回の同一コード2件からその優先を証明しない。
C7/D5の全経路・C31全体は未閉鎖。台帳/scope/verdict/C26/C33、
main/push/PR/tag・既存保護refは変更していない。

## 再開点追記：b49f435 の新4構成検証（2026-12-24）

凍結 `b49f435cbb9c57e83455270470e9c1a75911cad2`（tree
`a9498b289a5c2fc0779cad6da3ef433dcb9c5cf6`）の新実測。product/test
`a6d962bea8acc86a86cc110290113afce125b396b1f86176df89ff2c9da6d6f0`、
review `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`
は実行前後で一致。各版の通常・同期は初回完走し、各SQL48/48・isolation23/23・
TAP5ファイル231/231。中央static42/42（`TMPDIR="$W" python3 -B test/check_conformance.py`、
log SHA-256 `2a6649a77de4588eccc2e671d843bb2cc85cddbc9e9b80d0bba897c170a41449`）。
変更なし `check_log` は各76 named casesを受理、旧TAP総数226/230を拒否、
PG19では1〜230をすべて拒否。旧ログや候補担当の対象SQL5件の結果を今回に転用していない。

| profile | 実PG・image | 実ICU / Unicode / UCA / CLDR | 検証mode |
| --- | --- | --- | --- |
| PG18通常 | 18.7 Debian 18.7-1.pgdg12+5、`pggql-q196-resume:18-bookworm` | 72.1 / 15 / 15 / 42 | server-only Unicode16 |
| PG19通常 | 19.0 Debian 19.0-2.pgdg12+1、`pggql-q196-resume:19-bookworm` | 72.1 / 15 / 15 | server-only Unicode17 |
| PG18同期 | 18.7 Debian 18.7-1.pgdg13+5、`pggql-test-base:pg18-trixie` | 76.1 / 16 / 16 / 46 | full Unicode16・CLDR46 |
| PG19同期 | 19.0固定source、PG19 Bookworm image内 | 78.3 / 17 / 17 / 48 | full Unicode17・CLDR48 |

各専用guestは6GiB/2CPU・networkなし、root build/install後にpostgresで実行。
PG18では権限のある非特権 `matrix_reader` によるroot比較を実測し、通常は
未対応host profileの期待 `0A000`、同期はa/b=-1・正準等価=0。
PG19同期は固定PG/ICU/bison/flex/m4のarchiveおよびUnicode/CLDR corpusを照合し、
`--enable-tap-tests --with-llvm LLVM_CONFIG=/usr/bin/llvm-config-19 CLANG=/usr/bin/clang-19`
でbuild。serverとextensionの実リンク先は専用ICU `.so.78`。
image ID・実container argv・runner全文・固定入力SHA・実version/linkageは各receiptに保存。
実際のsuite commandは以下（通常 `$mode=--server-only`、同期は空）。

```sh
# PG18
runuser -u postgres -- sh tools/test-container.sh make -s -f Makefile.pgxs installcheck
runuser -u postgres -- sh test/conformance/unicode.sh /ucd "$mode"
# PG19
runuser -u postgres -- sh tools/test-container.sh sh -ec \
  'pg_config --version; make -s -f Makefile.pgxs installcheck'
runuser -u postgres -- sh test/conformance/unicode.sh /ucd "$mode"
```

各 `check_unicode` は適切なserver-only/full modeで受理。Unicode16は
norm19965/identity275446/case2981/digits760/XID2224126、同期CLDR隣接204518/
ties25199/NFD差20876/正準59895。Unicode17はnorm20034/identity280248/
case3037/digits770/XID2224126、同期CLDR隣接206267/ties25432/NFD差21109/正準60102。
通常を同期として扱わない。

PG18新receipt `03057e52-71b2-4d8d-8fd4-28c11a905dae/files/matrix-pg18-b49.json`
SHA-256 `2c9ec01919bb5fb5c1922d71f408d2cb78052f01d8218e16c75d1175ac1b1d55`、
PG19新receipt `19f85598-9f92-4701-a80c-43b9e59366b2/files/matrix-pg19-extrema-two-choice.json`
SHA-256 `fd2dd98d2464180754efbbf4c64ee7003a5d7359b89ea0e6426baf153fd3f578`。
以下の12 digestは今回実行のraw完全ログ・SQL/isolation/TAP suite・Unicode suiteに各々帰属する。

| profile | raw | SQL suite | Unicode suite |
| --- | --- | --- | --- |
| PG18通常 | `dd42c347a635b6d5e27677196b0a16e85594b08c889885f46737a22597d1cb0e` | `c80029eea79cffd56babbfd66bbdb9bcf15140259271d6c20e184bcbd1f70d20` | `02e27e0675ddd716d444259bdcc2843c607a6a9c83b96e9327273ddd4dc4eaa4` |
| PG19通常 | `187e0c7269cc13cac15547a17c314bddebe04af7cbfb1be6a03c304f24ef4ca3` | `b1fc508192c0d879a419d22810d1c51a9ac48fd50375bc238b2ba4a7952180ed` | `a74252ca714e358f65d18b55723ce879ac4279915fa9c78273f2bccb8a74bd2a` |
| PG18同期 | `ea8f2c4309e2d75de5c14e0d76f1fc2488aedd3da7ca9c5fbca140f2b5503ee4` | `096f8a32073a4461e73a61e0c6255dca138e19a1f02893db7bca2c510c1decbb` | `398a7ada6e3dae56066ef5ba578ea877b9553280f81c17aec66847749681cdea` |
| PG19同期 | `94785a8eaf8866aea3a843911deede89fe67e737c8c3cfa67503540bbe6c996e` | `d270f5c854962ddf1cd9e27f530bbd7bf0c5d534cae14f9ca5304ac3f32d89fe` | `2181ac3f3d7e2c9904de3479fdcae46ec0fd24394dc3114c31d98b3f27ff1c8d` |

両receiptのSHA・revision/tree/指紋・mode・exit、4実case listsと固定Makefileの
SQL48・isolation23・TAP5を照合。通常・同期の実intersectionは別々に各76、
sorted newline SHA-256は双方
`fe974546728d71444cab7d0b445ac8cf99c480f3c175bca2757740ca1801b07c`。
それぞれ変更なし `index()` → `evidence(rules)` → `evaluate` を実行、
`server_unicode_ok=True` は両ペア、`unicode_ok=True` は同期のみ。
`iso_coverage.py --bases` のraw再実行ではない。

再集計は旧結果と同値。全3651規則、required1325/excluded1735/restriction270/
relaxed3/reference318、pending0。通常は1196pass/125partial/4unverified、
同期は1200pass/125partial/0unverified、fail/witnessedは0。
observedは通常1321（99.6981%）・同期1325（100%）、
classified_pass_percentとprogress_percentは通常90.2642・同期90.566。
両 `conformance_percent=null`。§24.2各12は通常6pass/2partial/4unverified、
同期10pass/2partial。model/semanticsは両partial、その前提はそれぞれ
299pass/57partial、1190pass/123partial。`24.2:1` と
`3.all/string/boolean/integer/float` はpass、`2.version/UTS10/UAX15/UAX31` は
通常unverified・同期pass。分母や判定は変更していない。

次の再開点：実証済み修正は非optional・非grouped単位MIN/MAX即時exact比較で、
同宣言・非再帰の両closed CASE/COALESCE primaryによる加算/乗算のみ。
一般GROUP・複数行集約・optional・open/replay・nested choice・異宣言等は未確認。
通常Unicodeの未検証4件は同期やC33の結果で埋めず、C26解釈は保留。
P1適合は未完のまま。台帳/scope/verdict/C33、main/push/PR/tagは変更しない。

## 再開点追記：単位 extrema の両closed choice即時比較候補（2026-12-24）

中央親 `4fe430d40b650cb87641bbfe954547028b8aa864` に候補
`5ec25aa43a001e651d5a2556e79efdfeaab6109a`（直接親
`80bbd121f1c32cb1f720fdabd765d39ab2a019e2`、tree
`ffabe77d85d01823878e7188a636d79cb6d5719c`）の4-file netのみを採用。
保護ref `refs/copilot/candidates/unit-extrema-two-choice-bef73` は維持。
指定 `git -c color.ui=false diff --binary --no-renames --no-ext-diff` のSHA-256は
`2dc0d5eacd3b5c1a39ab77adf9a99a91444e7f6b33ee608f00667d210fd58f0b`。
plan.cと既存query_type_resolution/003/004を候補blobそのまま照合し、
C16の5 blobと旧HANDOFFを保持。候補自身のproduct/test指紋は
`65fb336a3154b247f67cc6d79312a33aee871ac97c0d56f9eec3d47b7f5db9bc`、
C16採用後の中央入力は
`a6d962bea8acc86a86cc110290113afce125b396b1f86176df89ff2c9da6d6f0`、
reviewは双方 `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`。

候補担当 session `bef73bf6-7cca-433f-b0a8-aaaecd372b26` の
`files/unit-extrema-two-choice-receipt.txt` をSHA-256
`8e1e2db1f8faa340c02d8244ba66ea302e053a50503ed2a7153a98fa2aa5af88`
で照合。以下は候補担当の独立実測であり中央の新回帰とは区別する。
PG18.7/19.0通常Bookwormの親では、両choiceの加算（入力DECIMAL(148072,17000)）、
乗算（入力DECIMAL(140072,9000)、結果DECIMAL(149072,18000)）の非空
単位MIN/MAX即時比較が早期22003。尺度16000の対照は成功、空は0行。
候補の無計測公開24件/版はすべて期待どおり。直接の非集約比較は親でも成功し、
真のSQL numeric公開での22003は正しい越境として維持した。
両flagは空だが、それだけを必須適用の根拠にはしていない。
型・到達/未到達22012・NULLとerror順序・警告01G11/DETAILを確認、
既存TAPの要求別1/2/0件は各540。必要helper欠落/無所有時のfallbackと
乗算の不要add/divideへの非依存を保持し、SQL関数/catalog/ABIの追加はない。

独立traceでは単位行ごとのwide加算が右choice16乗算→左16、
乗算が左16→右16→外側1。2行は倍、0行は評価なし。
尺度9000のfrom_numeric変換は左右各1回/行、観測列37/3737/空。
別の非集約Many経路ではinstrumentation下で定数hoistを観測しており、
単位行の回数をその経路へ一般化しない。最初の複合実験はprobeとtraceが
同じDBでextensionを作成して失敗したため、別DBに分けて両版完走。
clean候補検証にはscratch SQLを含めていない。
候補担当の対象SQL5/5・全TAP231/231・static41/41は中央C16採用前の指紋に帰属する。
clean PG18/19 log SHA-256は
`b45098bf5b42f01dab73f93b58dd4b3f88c76e86f109e6b24e9fc3b542447fff` /
`03ac6d21870469e2f648a06c78207fbcd489161ad09e5f65bae1a888072efc2a`、
staticは `9aff49438799cc0203d6f92d22df8440213842bfd023e57c3abb33531e333b86`。

適用は非optional・非grouped単位MIN/MAXの即時exact比較で、
同宣言・非再帰CASE/COALESCEの両primaryに対する二項ADD/MULTIPLYだけ。
規範の§20.21とCor.1等はコーディネーターの別照合に帰属し、原文を転載しない。
除算・一般GROUP・複数行集約・open/replay・nested choice・異宣言・C26等は未確認。
旧4構成の実績を新入力へ転記せず、中央の凍結後検証は別途記録する。
台帳/scope/verdict/C33、main/push/PR/tag/既存refsは変更していない。

## 再開点追記：C16 RETURN別名省略の限定証拠（2026-12-24）

中央親 `80bbd121f1c32cb1f720fdabd765d39ab2a019e2` に候補
`e05a21b3a876b8a1d334640a06d031aa889f4d39`（直接親は同じ中央親、tree
`dff593c67ef64541d2f5b5888366cef8dc97f404`、保護ref
`refs/copilot/candidates/return-alias-131-IgB6bTRp`）の5-file evidence差分のみを採用。
`git -c color.ui=false diff --binary --no-renames --no-ext-diff <parent> <candidate>`
のSHA-256は
`20c6a36d2cee52c154a939a01e9e24136ec16b9d890830b2d52929d655795420`、
中央のstaged差分も同一。候補の5 blobを完全照合した。変更は
`test/types.c`の既存test observerへの任意引数、専用SQL fixture、
`test/conformance/index.py`、`test/check_conformance.py`、同READMEであり、製品は不変。
新product/test指紋
`444773507b323b729ef293efde9571896d59cf8849049c97b66fc204ca6394df`、
review指紋 `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`。

候補担当 session `1840b238-923c-4da7-9c0d-b00ba2a2d896` の
`files/return-alias-131-receipt.txt` をSHA-256
`2b9cf80636a026e7796deb0bbd5a7b4b2aa325eb6bcfae9ea255de3d947db2fc`
で照合。担当者が候補 `e05a21b3` でPG18.7/19.0通常Bookworm各々、
対象SQL2/2と新fixtureの3例を実行した。`MATCH (n:N) RETURN n` と明示
`RETURN n AS n` は双方pre-plan `VAR[n] AS n`、parser/public `00000`、
値 `{7,11}`、graph-free/graph-awareのflag各0、保存したN nodeのidentityと一致。
`RETURN TRUE` はBNF導出されるがpre-plan/publicとも `42000`。
入力fixtureには2つのN nodeと別nodeがあり、値のhost側並べ替えはGQL順序の証拠ではない。
PG18/19 raw log SHAはそれぞれ
`61ca5e403a57243d2ad80bbe3e9e739b0293458b0830dcf582c8be3460e0166f` /
`a099c9c7249f3ececfbeed9f6dea46b28cc72dc37802a6f16a5cb7e8d2c19deb`、
実CSV SHAは
`d7eda576ab2b76a15c530712f755ee898b8e000257eda80db5046a2b185ed9c1` /
`2f7627a45ea83df69c5b47ad04ae23fd3deed17a4c0f17ed9ea3477710f86e21`。
担当者の原ログは清掃済み。中央ではPGを再実行しておらず、旧4構成の結果を新指紋に帰属させない。

中央でofficial original BNFを取得しSHA-256
`24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f`
を照合。receiptの3行を各版CSVとして再構成し上記実CSV SHAとの一致を確認後、
`check_return_alias` と `check_derivations(..., required_site_report=...)` を実行した。
修正済みXML経路33/38/101/107・128/129/130/131について、131 `rhs/2` は
暗黙nとTRUEでabsent、明示n AS nでpresent・子132ありと確認。TRUEの除外は
構文枝ではなく別の意味条件。固定サイト報告は327 production行＋1072非production行、
後者はsampled536/partial76/unverified442/external18。131 `rhs/2` は固定側で
present-only/partialのまま、今回の有限absent証拠を別に保持する。固定298入力・
249/327 production ID・残78・1072 siteや§5.2部分判定は変更しない。
中央 `TMPDIR="$W" python3 -B test/check_conformance.py` は42/42成功、
ログSHA `820e9a7ea48c232f64ad7d9674ceff31aaec8ea64ba6f26aab5a6c1ed011e90a`。

規範の帰属は別：コーディネーターの2024原本と完全Cor.1照合によれば
§14.11 SR8–9は単純変数を同名別名に書き換え、他の式には別名を要求。
§9.2 CR6のGQ20/NEXTは実fixtureに含めない。Cor.1の該当節の変更はGROUP側
SR10(a)(ii)であり別名規定は不変。§16.3/22.13の初回heading、
§5.2全体とP1適合は未完のまま。scope/verdict/C33、main/push/PR/tagは変更しない。

## 再開点追記：80e308e の新4構成検証（2026-12-24）

最終検証入力 `80e308e560617c35cf00a93676a89f31f4aafbe0`（tree
`d7faa9cbd95db5cfdb68be64ceeff9a0030862dd`）の新実測。product/test
`1309abba685948965a1668d4644329d1a84b37996cb757fc38d6af86d2717c69`、
review `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`
は実行前後で一致。各版の通常・同期は初回完走し、各SQL48/48・isolation23/23・
TAP5ファイル231/231。中央static41/41（SHA-256
`33aca27fa7ca40a37ab0db3bcb9761e543e14ad1dca57b8220d83fde838fa616`）。
変更なし `check_log` は各76 named casesを受理、旧TAP総数226/230を拒否、
PG19では1〜230をすべて拒否。以前のログや実績は転用していない。

| profile | 実PG・image | 実ICU / Unicode / UCA / CLDR | 検証mode |
| --- | --- | --- | --- |
| PG18通常 | 18.7 Debian 18.7-1.pgdg12+5、`pggql-q196-resume:18-bookworm` | 72.1 / 15 / 15 / 42 | server-only Unicode16 |
| PG19通常 | 19.0 Debian 19.0-2.pgdg12+1、`pggql-q196-resume:19-bookworm` | 72.1 / 15 / 15 | server-only Unicode17 |
| PG18同期 | 18.7 Debian 18.7-1.pgdg13+5、`pggql-test-base:pg18-trixie` | 76.1 / 16 / 16 / 46 | full Unicode16・CLDR46 |
| PG19同期 | 19.0固定source、PG19 Bookworm image内 | 78.3 / 17 / 17 / 48 | full Unicode17・CLDR48 |

各専用guestは6GiB/2CPU・networkなし、root build/install後にpostgresで実行。
PG18では権限のある非特権 `matrix_reader` によるroot比較を実測し、通常は
未対応host profileの期待 `0A000`、同期はa/b=-1・正準等価=0。
PG19同期は固定PG/ICU/bison/flex/m4のarchiveおよびUnicode/CLDR corpusを照合し、
`--enable-tap-tests --with-llvm LLVM_CONFIG=/usr/bin/llvm-config-19 CLANG=/usr/bin/clang-19`
でbuild。serverとextensionの実リンク先は専用ICU `.so.78`。
image ID・全argv・runner全文・固定入力SHA・実version/linkageは各receiptに保存。
実際のsuite commandは以下（通常 `$mode=--server-only`、同期は空）。

```sh
# PG18
runuser -u postgres -- sh tools/test-container.sh make -s -f Makefile.pgxs installcheck
runuser -u postgres -- sh test/conformance/unicode.sh /ucd "$mode"
# PG19
runuser -u postgres -- sh tools/test-container.sh sh -ec \
  'pg_config --version; make -s -f Makefile.pgxs installcheck'
runuser -u postgres -- sh test/conformance/unicode.sh /ucd "$mode"
```

各 `check_unicode` は適切なserver-only/full modeで受理。Unicode16は
norm19965/identity275446/case2981/digits760/XID2224126、同期CLDR隣接204518/
ties25199/NFD差20876/正準59895。Unicode17はnorm20034/identity280248/
case3037/digits770/XID2224126、同期CLDR隣接206267/ties25432/NFD差21109/正準60102。
通常を同期として扱わない。

PG18新receipt `03057e52-71b2-4d8d-8fd4-28c11a905dae/files/matrix-pg18-choice-factors.json`
SHA-256 `fbe32bd77ebfa67f7236852f378d974a47dc4c0647762ce490428e8a0d3bea31`、
PG19新receipt `19f85598-9f92-4701-a80c-43b9e59366b2/files/matrix-pg19-extrema-factors.json`
SHA-256 `cd0dc5279badfc76985960f2e03fc2046e6af597ba5afd089ae09a9aa760d889`。
以下の12 digestは今回実行のraw完全ログ・SQL/isolation/TAP suite・Unicode suiteに各々帰属する。

| profile | raw | SQL suite | Unicode suite |
| --- | --- | --- | --- |
| PG18通常 | `c64889a907be761aa19a74e066908627c9a9689d66c2fa61d218c0857c9e679a` | `63ecf9113d1ac0569a09d3de071f790a82db6f0c5cccc4c96f912d65d5838d3d` | `91bc3f82f54418ffa1e41037f7ca8d38d5a5f801faafe1074cdf08ac0ef3157f` |
| PG19通常 | `f23096c061eb25e04d380a98342c6a5235d5b01453b6a5d938b3fd7c72dc6f50` | `ec4ca9cc6a748ac1c258700487c457cdfa89318e143485158b88053c028a7a87` | `51ae386c4e161264a5ad5b62f0678d8dd8f55cce258f9937c4d6f55f0fe9ef62` |
| PG18同期 | `28b3ef9f6628b5a75a5e18165a2efd49e192ca75c66ca612523ffe1c3634c9e0` | `8622e272b3d6e847f30bd05139ca3e725bfadac0f6a8dbe005020a4194bf9127` | `6f9ebe4fd74d28e8671f53604c2c103863b2843ed2c2cc99032b8685bf5c3c57` |
| PG19同期 | `b9ad141c4ec7dcef160fef30c69f736a8395dc472c82ec563893aa0ef781625f` | `250e81b982e2fbeb9462ff95a99deb3ee4fe7c0a93eb9313e15f2b09ca7c1a65` | `21d45463d9700d438a9de0d77ba23a64b3bc1a9d78e9ddce7eaaa883939c220d` |

両receiptのSHA・revision/tree/指紋、4実case listsと固定MakefileのSQL48・
isolation23・TAP5を照合。通常・同期の実intersectionは別々に各76、
sorted newline SHA-256は双方
`fe974546728d71444cab7d0b445ac8cf99c480f3c175bca2757740ca1801b07c`。
それぞれ変更なし `index()` → `evidence(rules)` → `evaluate` を実行、
`server_unicode_ok=True` は両ペア、`unicode_ok=True` は同期のみ。
`iso_coverage.py --bases` のraw再実行ではない。

再集計は旧結果と同値。全3651規則、required1325/excluded1735/restriction270/
relaxed3/reference318、pending0。通常は1196pass/125partial/4unverified、
同期は1200pass/125partial/0unverified、fail/witnessedは0。
observedは通常1321（99.6981%）・同期1325（100%）、
classified_pass_percentとprogress_percentは通常90.2642・同期90.566。
両 `conformance_percent=null`。§24.2各12は通常6pass/2partial/4unverified、
同期10pass/2partial。model/semanticsは両partial、その前提はそれぞれ
299pass/57partial、1190pass/123partial。`24.2:1` と
`3.all/string/boolean/integer/float` はpass、`2.version/UTS10/UAX15/UAX31` は
通常unverified・同期pass。分母や判定は変更していない。

次の再開点：実証済み修正は非optional・非grouped unit extremaの即時exact比較で、
片側1個のclosed choiceを含む乗算・単項符号まで。一般GROUP・複数行DISTINCT・open等は
未確認。通常Unicodeの未検証4件は同期やC33の結果で埋めず、C26解釈は保留。
今回の代表除算成功は除算全域の適合を意味しない。P1未完、P2/P3は今回変更しない。
今回の文書記録では製品/テスト/coverage/scope/verdict/C33、main/push/PR/tagを変更しない。

## 再開点追記：単位 extrema の片側choice乗算・単項符号（2026-12-24）

中央親 `7eea92c9d58fa9ddbdb8dfba52bf0bf915657ad5` に、候補
`212139bb3084c3e71a79b9c7e045d62d78ea217c`（直接親
`2f93cfd386b0e3b96ad795b9e050d53980d9f2dc`、候補tree
`045ae8ad89cf56cb91944fff622797affabd010a`）の4-file netのみを採用した。
保護ref `refs/copilot/candidates/unit-extrema-choice-factors-bef73` は維持、
binary diff SHA-256は
`e7d46404921db66469464f300eea6487de6aa12f4b4114dcb74c17a58f2b7389`。
plan.cの資格とquery_type_resolution/003/004は候補blobそのまま。
product/test `1309abba685948965a1668d4644329d1a84b37996cb757fc38d6af86d2717c69`、
review `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`。

候補担当 session `bef73bf6-7cca-433f-b0a8-aaaecd372b26` の
`files/unit-extrema-choice-factors-receipt.txt` をSHA-256
`783b78d20cad0c02f1862750315480d9818336a99e2f65dfe93125b5f8ec34f8`
で照合した。以下は候補担当の独立実測で、中央の全回帰とは区別する。
PG18.7/19.0通常Bookwormで各216観測（16/17因子、COALESCE/searched CASE/
同尺度NULLIF、左右乗算・単項plus/minus・代表除算、1/2/0件）の親各48件が
早期22003、候補は全216期待どおり。代表除算は親でも候補でも成功する対照で、
除算製品変更ではない。両flagは空。型72観測/版はnullable
DECIMAL(147072,16000)/DECIMAL(148072,17000)を保持した。

独立instrumentationは各96観測。17因子の選択COALESCE/CASEは内側乗算16、
NULLIF(P,P-P)は48（左は一度）、NULLIF(P,P)は32。
非NULLの外側乗算と単項minusは乗算+1、単項plusは+0、
NULLにはstrict外側乗算を実行しない。件数は1/2/0件に従い、公開実測と混ぜない。
候補は各版で対象SQL5/5・全TAP231/231、static41/41を確認。
NULL警告とDETAILは各396、要求別1/2/0件を保持し、
必要helper欠落/無所有のfallbackと不要add/divideへの非依存も維持。
PG18ではSQL/TAP/公開行列の成功後、snapshotにscratch final_trace.sqlが未配置で
最後のpsqlが1となり、配置済みscratch traceだけを別guestで再実行して成功した。
これは通常fixtureや製品の失敗ではなく、PG19は候補列全体を初回完走した。

候補raw SHA-256は親PG18
`52e1300acaf7b4c48e21cade4bf8f1b8e98d7514307dff07145a7519e27556ad`、
親PG19 `5edcaf0fc01ab9204d9ff6d19cc7016fb54f63811389a177c3e0f3c4a1ace5cd`、
候補PG18 `39e480c2c81341cec57531cda52e08d7cf0e283328bbdfce2ac899bbce8a1545`、
候補PG19 `ec7eb231f8d97c048c6c42a08489ef099d4d0682b44d662c0bc4a4525a0840ff`、
PG18 trace再実行 `47a4a61ff8f01a547fb1b845e544c4cf0acdcec00f3af17ce4bfcfe48898afe4`、
static `b3b1b6002d4b1266411faa52dc6fbdc6871fadc92909571a09c06e72066bb1ca`。
候補担当はscratch SQL/生ログを清掃済みで、receiptを実行corpusの保存とはしない。

対象は非optional・非grouped unit extremaの即時exact比較で片側1個のclosed choice。
private carrier・真のSQL numeric公開限界・所有条件・遅延評価を保持する。
COUNT/直接choice emitterや除算の変更はなく、一般GROUP等へ拡張しない。
旧2f93cfdの4構成実績をこの新入力へ転記せず、中央の新検証は別途記録する。
coverage/scope/verdict/C33/P2/P3、main/push/PR/tagは変更していない。

## 再開点追記：2f93cfd の新4構成検証（2026-12-24）

片側choice加減算を採用した固定 `2f93cfd386b0e3b96ad795b9e050d53980d9f2dc`、
tree `b3560aaf167e00a5893e69cd45fce2b5f86b3ed8` を新たに4構成で実行した。
product/test `4e3230d564f0ce9bda31808ced5d6a430ae2cccb93d17393be34411c41e6c79b`、
review `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`
は実行前後で一致。旧442d530の結果や以前の失敗を今回へ混ぜていない。
両担当の各2構成は初回からSQL48/48・isolation23/23・TAP5ファイル231/231成功。
中央staticも41/41（log SHA-256
`9e6a584629c15970b1c8e6a4dc89d07665fd93636762841cf9075236a0e6e06d`）。
変更なし `check_log` は各76 named casesを名前・順序・件数で受理し、
総数226/230の対照を全構成で拒否、PG19は1〜230を個別に全拒否した。

| profile | 実PG版・環境 | 実ICU / Unicode・UCA | Unicode mode |
| --- | --- | --- | --- |
| PG18通常 | Bookworm 18.7 `Debian 18.7-1.pgdg12+5` | 72.1 / 15.0 | server16のみ |
| PG19通常 | Bookworm 19.0 `Debian 19.0-2.pgdg12+1` | 72.1 / 15.0 | server17のみ |
| PG18同期 | Trixie 18.7 `Debian 18.7-1.pgdg13+5` | 76.1 / 16.0 | Unicode16・CLDR46全suite |
| PG19同期 | Bookworm内固定source 19.0 | 78.3 / 17.0 | Unicode17・CLDR48全suite |

imageは順に `pggql-q196-resume:18-bookworm`、
`pggql-q196-resume:19-bookworm`、`pggql-test-base:pg18-trixie`、
PG19同期も同じPG19 Bookworm image。実image IDの完全値は各新receiptにある。
独立git archiveからbuildし、自分の6GiB/2CPU・networkなしguestは逐次実行。
通常PG18では実行権限のある非特権readerに対してICU15の非対応を期待どおり
`0A000` として観測、同期PG18はrootのa/b=-1・正準等価=0を観測した。
PG19はserver/extensionの実lddが通常 `.so.72`、同期専用install先の `.so.78`
を指し、リンク先の実ICU/Unicode/UCA版も検査した。

PG18は固定snapshotをbuild/install後、次をpostgresユーザーで実行した。
`$1` は通常 `--server-only`、同期は空文字。

```sh
runuser -u postgres -- sh tools/test-container.sh make -s -f Makefile.pgxs installcheck
runuser -u postgres -- sh test/conformance/unicode.sh /ucd "$1"
```

PG19も今回下記共通scratch wrapperで実行し、`$mode` は通常
`--server-only`、同期は空文字。同期は固定PG/ICU/bison/flex/m4の各archive SHAと
固定5 corpus SHAを再照合し、
`--enable-tap-tests --with-llvm LLVM_CONFIG=/usr/bin/llvm-config-19 CLANG=/usr/bin/clang-19`
でPGをbuildした。通常版への切戻しで同期成功としたものではない。

```sh
runuser -u postgres -- sh tools/test-container.sh sh -ec \
  'pg_config --version; make -s -f Makefile.pgxs installcheck'
runuser -u postgres -- sh test/conformance/unicode.sh /ucd "$mode"
```

Unicode16はnorm19965/identity275446/case2981/digits760/XID2224126、
Unicode17はnorm20034/identity280248/case3037/digits770/XID2224126を実測。
同期16のCLDR隣接204518/ties25199/NFD差20876/正準59895、
同期17は206267/25432/21109/60102。各suiteは新fingerprintで既存
`check_unicode` に受理され、通常はserver-only、同期だけfullとして扱った。

今回のreceiptはPG18担当 session `03057e52-71b2-4d8d-8fd4-28c11a905dae` の
`files/matrix-pg18-choice-sides.json`（SHA-256
`ffd650948f2efff8067bd3db8cb3d67065a75eded9078c2ffe69bf6ce3b53fa8`）、
PG19担当 session `19f85598-9f92-4701-a80c-43b9e59366b2` の
`files/matrix-pg19-extrema-sides.json`（SHA-256
`785b8e7cae55086476b6d07fb6de6decd4600deb3ecf53698ff013dc09091406`）。
実container command、runner、版/環境、固定入力SHA、全実case名を収録する。
旧receiptは上書きしていない。以下は今回の12主要digestで、
SQL suiteはSQL/isolation/TAPを含むchecker入力部分でraw全体とは別。

| profile | raw 完全ログ | SQL suite | Unicode suite |
| --- | --- | --- | --- |
| PG18通常 | `077c3314fb6bf46d2e98083d83369acca9daa6cbb18feec18c33c8823ba673b8` | `09661f1bd37a3f48014d2c06318b517b855873bbb563a66ae35285cb95706b2c` | `baf92caf0e843b4626aab677e6f9e67fa1ffb89e800c9149721f4a44cc64f6d9` |
| PG19通常 | `eeacbb24de0ea73ae5628f4fb642443a7bbc062a30f58847612b6b1bceacdb53` | `9c2ebf760234eb930c657ff9d5c34b1780a8133da87eeaf5e6d3a6066bd7fc63` | `cd2a0282778d7eb071e6036c253ab74ecfa48ea9e5d9c925b37deac9f1072942` |
| PG18同期 | `d64f7ee6ea0a321485c33cb26260d7b507258466f41aff69adeb476d39f1282c` | `29581147cd17e4a3c2364c2d7f49845d64225346dfdf1b29c0b0efda3b2fccac` | `26f21d44c2873b4d264864e534547b0c52b2f5a9e2728d5011d09ac5cf090946` |
| PG19同期 | `2b7e8b05ab4d282b8fef0cd00df0d3c34b2605a2492033de08a1ebfa7f4d950f` | `d78693ad69ace149492caaec32cf3ae5bfa2b1c9bdbb3e424de6f948ff9d9816` | `cf4c710b6df63a6d9816aab0b4c8a83b1232407e2e41ec0571d0671cdc567d63` |

両receiptのSHA・revision/tree・指紋と4実case listsを固定Makefileの
SQL48+isolation23とTAP5の集合に照合した。通常と同期の実intersectionは
別々に各76名、sorted newline-terminated SHA-256は双方
`fe974546728d71444cab7d0b445ac8cf99c480f3c175bca2757740ca1801b07c`。
この新集合を変更なし `index()` → `evidence(rules)` → `evaluate` へ渡した。
`server_unicode_ok=True` は両ペア、`unicode_ok=True` は同期ペアのみ。
`iso_coverage.py --bases` のraw再実行ではない。

再集計結果は旧442d530と同値。全3651規則、required1325/excluded1735/
restriction270/relaxed3/reference318、pending0で分母・scopeを変えていない。

| 新実intersectionの評価 | pass / required | partial / unverified | observed_required | classified_pass_percent / conformance_percent |
| --- | --- | --- | --- | --- |
| 通常ペア | 1196 / 1325 | 125 / 4 | 1321（99.6981%） | 90.2642 / null |
| 同期ペア | 1200 / 1325 | 125 / 0 | 1325（100%） | 90.566 / null |

残るresultは両方excluded1735/restriction270/relaxed3/reference318、fail/witnessed0。
progress_percentも通常90.2642・同期90.566。§24.2各12項目は通常
6pass/2partial/4unverified、同期10pass/2partial/0unverified。
model/semanticsは両方partial、前提はmodel299pass/57partial、
semantics1190pass/123partial。`24.2:1` と `3.all/string/boolean/integer/float` はpass、
`2.version/UTS10/UAX15/UAX31` は通常unverified・同期pass。
観測100%を適合100%とはせず、P1未完・conformance_percent=nullを維持する。

乗算/単項・除算対照は別途実証中で、未調査範囲の適合を主張しない。
製品/テスト/coverage/scope/verdict/C33、main/push/PR/tagはこの記録で変更していない。
中間物と専用guestは各担当が清掃済み。

## 再開点追記：単位 extrema の片側choice加減算（2026-12-24）

中央 `1af9cb29cc269c0caa1fce884023cd686cdcc815` に、直接親
`442d530468e3186ba9b6ad952bf1f6c9047e4b0f` の候補
`613532b554e207a7e4f5650b3cd91bc41cbfb51a` の4ファイル net のみを採用した。
保護ref `refs/copilot/candidates/unit-extrema-choice-sides-bef73` は変更せず、
候補tree `f4b647a74ead5b28db9a7bbd9ea91d2cce91e5fd`、
binary diff SHA-256
`fc67ccdeee26cb28a124a45eddc0fbfe056fc306781834f8da3c1d0e6d12ae3f`。
製品/test fingerprint は
`4e3230d564f0ce9bda31808ced5d6a430ae2cccb93d17393be34411c41e6c79b`、
review fingerprint は
`62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`。
旧左加算を再適用せず、plan.cと追跡回帰3ファイルのblobを候補と一致させる。
下節の442d530の4構成実績を新入力への成功に転記しない。

候補担当の別実測は、通常Bookworm PG18.7/19.0で各144条件
（16/17因子、COALESCE/searched CASE/同尺度NULLIF、X+0/0+X/X-0/0-X、
1/2/0件、MIN/MAXの即時比較）。親は新しい3形の17因子・非空で各36件の
`22003`、候補は各144件が期待どおりだった。両flag空だけで必須性を判断しない。
別instrumentationは各版72件のoperand/MIN/MAX型観測と96件の評価観測で、
1/2/0件のCOALESCE/CASEは16/32/0回、
NULLIF(P,P-P)は48/96/0回、NULLIF(P,P)は32/64/0回の乗算を区別した。
通常のSQL5/5・全TAP5ファイル231/231・static41/41も両版で成功。
必要helperの条件、NULL警告、真のnumeric公開の `22003`、
未選択/到達の診断と遅延評価を回帰で区別する。

PG18はSQL/TAPと無計測probe成功後、別scratch traceの予約語aliasが構文エラーと
なったため、そのaliasだけを訂正したtrace単独を再実行した。製品の失敗や
通常fixtureの再試行と混同しない。候補担当receiptはsession
`bef73bf6-7cca-433f-b0a8-aaaecd372b26` の
`files/unit-extrema-choice-sides-receipt.txt`、SHA-256
`805db027bb1bd3a7e356060436de96de2a6397300e058f3c96e5d709923a21cd`。
候補担当のparent18/19 log SHAは
`76a308ec32f1aa191a97170449355833fe4a9c773c14cad640c7cd476cbb4ae6` /
`c22e13b5193f9e9611d2ebda20d1df469daff5d066a726a035d32e9957298dd1`、
candidate18/19は
`604e53615dc242764caf2a4c6954e9ec44d02ac962634d8ad9ec265db27988ff` /
`eeb7cb2057909295456c87ff0e02eac6aac1017af747a5ac52c22a82991e0958`、
PG18訂正traceは
`172c2c6dfac9d9a836b1b4f1dd25092227071de9dd61f8f5f6000b0c3213dc5b`。

範囲は非optional MATCH・非grouped unit extremaの直接比較で、
一方だけclosed choiceの二項ADD/SUBTRACTに限る。
両choice/乗除算/単項/一般GROUP等は未対応で、全routeの証明ではない。
既存COUNT・直接choice・算術のみ、所有条件・遅延・警告を保持する。
候補担当は全SQL/isolationや同期profileを実行しておらず、
新入力の4構成検証は別途実行する。coverage/scope/verdict/C33/P2/P3は不変。

## 再開点追記：442d530 の新4構成検証（2026-12-24）

左choice加算を採用した固定 `442d530468e3186ba9b6ad952bf1f6c9047e4b0f`、
tree `a55f36deeb32e0251e595c40463762cc8e9174b0` を新たに4構成で実行した。
product/test `0094442f576d80c6fded44cc1ceabf9fb1d4a2f3578f77ffb4c156e3fd3b8509`、
review `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`
は実行前後で一致。旧97f462eの結果や以前の失敗を今回へ混ぜていない。
両担当の各2構成は初回からSQL48/48・isolation23/23・TAP5ファイル231/231成功。
中央staticも41/41（log SHA-256
`1e814872577692f2a11293c0915308af99822ec63506faf68b658ecccc29e94d`）。
変更なし `check_log` は各76 named casesを名前・順序・件数で受理し、
総数226/230の対照を全構成で拒否、PG19は1〜230を個別に全拒否した。

| profile | 実PG版・環境 | 実ICU / Unicode・UCA | Unicode mode |
| --- | --- | --- | --- |
| PG18通常 | Bookworm 18.7 `Debian 18.7-1.pgdg12+5` | 72.1 / 15.0 | server16のみ |
| PG19通常 | Bookworm 19.0 `Debian 19.0-2.pgdg12+1` | 72.1 / 15.0 | server17のみ |
| PG18同期 | Trixie 18.7 `Debian 18.7-1.pgdg13+5` | 76.1 / 16.0 | Unicode16・CLDR46全suite |
| PG19同期 | Bookworm内固定source 19.0 | 78.3 / 17.0 | Unicode17・CLDR48全suite |

imageは順に `pggql-q196-resume:18-bookworm`、
`pggql-q196-resume:19-bookworm`、`pggql-test-base:pg18-trixie`、
PG19同期も同じPG19 Bookworm image。実image IDの完全値は各新receiptにある。
各担当は独立git archiveからbuildし、自分の6GiB/2CPU・networkなしguestを逐次実行。
通常PG18では非特権readerにroot比較の実行権限があり、ICU15の非対応を
期待どおり `0A000` として観測、同期PG18はa/b=-1・正準等価=0を観測した。
PG19はserver/extensionの実lddが通常 `.so.72`、同期専用install先の `.so.78`
を指し、リンク先の実ICU/Unicode/UCA版も検査した。

PG18は固定snapshotをbuild/install後、次をpostgresユーザーで実行した。
`$1` は通常 `--server-only`、同期は空文字。

```sh
runuser -u postgres -- sh tools/test-container.sh make -s -f Makefile.pgxs installcheck
runuser -u postgres -- sh test/conformance/unicode.sh /ucd "$1"
```

PG19も今回下記共通scratch wrapperで実行し、`$mode` は通常
`--server-only`、同期は空文字。同期は既存runnerの固定PG/ICU/bison/flex/m4の
各archive SHAと固定5 corpus SHAを再照合し、
`--enable-tap-tests --with-llvm LLVM_CONFIG=/usr/bin/llvm-config-19 CLANG=/usr/bin/clang-19`
でPGをbuildした。通常版への切戻しで同期成功としたものではない。

```sh
runuser -u postgres -- sh tools/test-container.sh sh -ec \
  'pg_config --version; make -s -f Makefile.pgxs installcheck'
runuser -u postgres -- sh test/conformance/unicode.sh /ucd "$mode"
```

Unicode16はnorm19965/identity275446/case2981/digits760/XID2224126、
Unicode17はnorm20034/identity280248/case3037/digits770/XID2224126を実測。
同期16のCLDR隣接204518/ties25199/NFD差20876/正準59895、
同期17は206267/25432/21109/60102。各suiteは新fingerprintで既存
`check_unicode` に受理され、通常はserver-only、同期だけfullとして扱った。

今回のreceiptはPG18担当 session `03057e52-71b2-4d8d-8fd4-28c11a905dae` の
`files/matrix-pg18-choice-add.json`（SHA-256
`ae95902ef7e73541c526cf77c4852eedbbfb863307fa8120dd3731afe9e58417`）、
PG19担当 session `19f85598-9f92-4701-a80c-43b9e59366b2` の
`files/matrix-pg19-extrema-add.json`（SHA-256
`bb939292f5248d20f65e91049a1042e57cdb7e1dea3206d90daf2cc2d9297537`）。
実container command、runner、版/環境、固定入力SHA、全実case名を収録する。
旧receiptは上書きしていない。以下は今回の12主要digestであり、
SQL suiteはSQL/isolation/TAPを含むchecker入力部分でraw全体とは別。

| profile | raw 完全ログ | SQL suite | Unicode suite |
| --- | --- | --- | --- |
| PG18通常 | `818a30955df4db1bfcf2b6e440a221ea9a89035247de7385d8673ee17aa38e73` | `b08ec7103bfa7c40fe71fba5d0cc8ce2306a76186813eda34117f96862da4b9e` | `579b3473640cc4213497f98ffc1c18d84d5945e6f791a99717e67d2f5cedb37b` |
| PG19通常 | `b0ee4da0bacf80d8743e691f6525686c73c815bc0ba1608d34f7ceb2e0b3668d` | `b7841ed4541c5c35342fb93c2295fe3720a99c1e9a9f7ee5054f9087ea9ae2d2` | `b12c2b952f286f48b5604ed611b9bbeec3034dcd3fb8215edb09565a1209b1ee` |
| PG18同期 | `f1293b06ef8f42edc9173516a31d972aa93ffa5f0cb642f9dde8aee2fe4aa986` | `f927d545488cdc35fb830c27b58fc4e86bd58edb08329fec26d86bd87a7bf68c` | `0f1350fd7570e88a8adfd04df2c8af26846db681c17ecf407c25d2394a7b258a` |
| PG19同期 | `b9f790d83799a79edfa263d1f7c1edd681654df723c1261cc719cae205ac332b` | `d1407322131f75667c22f07952c9385553a6300521cdb755db7315ca07d69954` | `54b0abdddd0bce96cae6b41072ad06202649a6f3c0253ba04f6bacd0c5851025` |

両receiptのSHA・revision/tree・指紋と4実case listsを固定Makefileの
SQL48+isolation23とTAP5の集合に照合した。通常と同期の実intersectionは
別々に各76名、sorted newline-terminated SHA-256は双方
`fe974546728d71444cab7d0b445ac8cf99c480f3c175bca2757740ca1801b07c`。
この新集合を変更なし `index()` → `evidence(rules)` → `evaluate` へ渡した。
`server_unicode_ok=True` は両ペア、`unicode_ok=True` は同期ペアのみ。
`iso_coverage.py --bases` のraw再実行ではない。

再集計結果は旧97f462eと同値。全3651規則、required1325/excluded1735/
restriction270/relaxed3/reference318、pending0で分母・scopeを変えていない。

| 新実intersectionの評価 | pass / required | partial / unverified | observed_required | classified_pass_percent / conformance_percent |
| --- | --- | --- | --- | --- |
| 通常ペア | 1196 / 1325 | 125 / 4 | 1321（99.6981%） | 90.2642 / null |
| 同期ペア | 1200 / 1325 | 125 / 0 | 1325（100%） | 90.566 / null |

残るresultは両方excluded1735/restriction270/relaxed3/reference318、fail/witnessed0。
progress_percentも通常90.2642・同期90.566。§24.2各12項目は通常
6pass/2partial/4unverified、同期10pass/2partial/0unverified。
model/semanticsは両方partial、前提はmodel299pass/57partial、
semantics1190pass/123partial。`24.2:1` と `3.all/string/boolean/integer/float` はpass、
`2.version/UTS10/UAX15/UAX31` は通常unverified・同期pass。
観測100%を適合100%とはせず、P1未完・conformance_percent=nullを維持する。

左加算以外の加減算は別途実証中であり、未調査範囲の適合を主張しない。
製品/テスト/coverage/scope/verdict/C33、main/push/PR/tagはこの記録で変更していない。
中間物と専用guestは各担当が清掃済み。

## 再開点追記：単位 extrema の左choice加算（2026-12-24）

中央 `30792a8ec95c669bcddb85d6eb87b77ca0bae48d` に、直接親
`97f462ea036b4e62b8026e1a7fd515a3114f49f6` の独立候補
`2bdd1e7c98b75e6de1438b5d8b849fde8b23d1f0` の4ファイル net を採用した。
保護ref `refs/copilot/candidates/unit-extrema-choice-add-bef73` は変更せず、
候補tree `9739ac6847949242c37a11bf6c23e82b88579f20`、
binary diff SHA-256
`3a651f6c2d2613d4f4c6134a5fafe4e05a8fb06788456e1e2c64a6afa1a2167a`。
product/test fingerprint は
`0094442f576d80c6fded44cc1ceabf9fb1d4a2f3578f77ffb4c156e3fd3b8509`、
review fingerprint は
`62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`。
下節の97f462eで得た4構成の結果をこの新入力へ流用しない。

候補担当の別実測では、両通常Bookworm PG18/19で16/17因子、
COALESCE/searched CASE/同尺度NULLIF、1/2/0件を組み合わせた
無計測の親108条件中、各12件が `22003`。候補の108条件は各版で期待どおり、
型観測は各版18件、真の公開numericの `22003` を含む。
別instrumentation trace は各版24件、1/2/0 bindingで16/32/0、
48/96/0、32/64/0の各観測を区別した。PG18 trace harnessのSQLSTATE訂正後に
再実行した結果であり、通常fixtureの成功や製品の失敗として混同しない。
候補担当は両通常版でSQL5件とTAP5ファイル231/231、static41/41を確認。
未保存の候補ログSHAは推定しない。

対象は §20.7、§20.21 のexact加算、§20.9/22.15 と §14.11 に関係する
非optional MATCH・非grouped unit extremaの直接比較に限り、外側の二項ADDの
左primaryに資格を満たすclosed choiceを認める。右primary、別operator、
一般GROUP/複数行DISTINCT、open、mixed scale、sort/replay/mutation等は
閉じていない。既存COUNT・直接choice・算術のみの経路、helperの所有条件、
遅延評価と警告を保つ。P1・台帳/verdict・C33は未変更で、
新fingerprintの4構成検証は別途実行する。

## 再開点追記：97f462e の新4構成検証（2026-12-24）

直接closed choice extremaを採用した固定
`97f462ea036b4e62b8026e1a7fd515a3114f49f6`、
tree `04479062c6558a7b472d65c2dde1619136e6b190` に対し、
PG18担当と中央PG19担当が新たに各2構成を実行した。
product/test `d28a9d74c8125cb628d8b6eda19d2e3b8958c3704047240d06a7f852311c92fa`、
review `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`
は実行前後で一致。旧9704659の結果・ログを新入力へ転記したものではない。
今回の4構成はすべて初回からSQL48/48・isolation23/23・TAP5ファイル231/231成功。
中央staticも41/41（log SHA-256
`f9b56bae19386ad3944387ff064df91c76f2cd713089435109926cc4bc245c04`）。
変更していない `check_log` は各76 named casesを名前・順序・件数で受理し、
226/230の総数対照を全構成で拒否、PG19は1〜230を個別に全拒否した。

| profile | 実PG版・環境 | 実ICU / Unicode・UCA | Unicode mode |
| --- | --- | --- | --- |
| PG18通常 | Bookworm 18.7 `Debian 18.7-1.pgdg12+5` | 72.1 / 15.0 | server16のみ |
| PG19通常 | Bookworm 19.0 `Debian 19.0-2.pgdg12+1` | 72.1 / 15.0 | server17のみ |
| PG18同期 | Trixie 18.7 `Debian 18.7-1.pgdg13+5` | 76.1 / 16.0 | Unicode16・CLDR46全suite |
| PG19同期 | Bookworm内固定source 19.0 | 78.3 / 17.0 | Unicode17・CLDR48全suite |

imageは順に `pggql-q196-resume:18-bookworm`、
`pggql-q196-resume:19-bookworm`、`pggql-test-base:pg18-trixie`、
PG19同期も同じPG19 Bookworm image。実image IDは下の9704659節にある
`8cff7193…` / `27e3056f…` / `c0652258…` と各receiptの完全値が一致する。
各担当は独立git archiveを使い、自分の6GiB/2CPU guestは逐次実行した。
通常PG18では非特権readerにroot比較の実行権限があり、ICU15の非対応を
期待どおり `0A000` として観測、同期PG18はa/b=-1・正準等価=0を観測した。
これは今回初回完走した外部probeの対照で、前回のharness停止とは別である。
PG19はserver/extensionの実lddが通常 `.so.72`、同期専用install先の `.so.78`
を指し、リンク先の実ICU/Unicode/UCA版も検査した。

PG18の実suite commandはrootで固定snapshotをbuild/install後、次を実行した。
`$1` は通常 `--server-only`、同期は空文字。

```sh
runuser -u postgres -- sh tools/test-container.sh make -s -f Makefile.pgxs installcheck
runuser -u postgres -- sh test/conformance/unicode.sh /ucd "$1"
```

PG19の新実行も下記共通scratch wrapperを使い、`$mode` は通常
`--server-only`、同期は空文字。同期は既存runnerの固定PG/ICU/bison/flex/m4の
各archive SHAと固定5 corpus SHAを再照合し、前回成功したwrapperと同じ
`--enable-tap-tests --with-llvm LLVM_CONFIG=/usr/bin/llvm-config-19 CLANG=/usr/bin/clang-19`
でPGをbuildした。今回JITなしの失敗や再試行はなく、旧失敗ログは今回の証拠ではない。

```sh
runuser -u postgres -- sh tools/test-container.sh sh -ec \
  'pg_config --version; make -s -f Makefile.pgxs installcheck'
runuser -u postgres -- sh test/conformance/unicode.sh /ucd "$mode"
```

固定Unicode16はnorm19965/identity275446/case2981/digits760/XID2224126、
Unicode17はnorm20034/identity280248/case3037/digits770/XID2224126を今回も実測。
同期16のCLDR隣接204518/ties25199/NFD差20876/正準59895、
同期17は206267/25432/21109/60102。各suiteは同じ新fingerprintで既存
`check_unicode` に受理され、通常はserver-only、同期だけfullとして扱った。
server normalization/XIDを通常host ICUの同期UCA証拠へ拡張しない。

今回の新receiptはPG18担当 session `03057e52-71b2-4d8d-8fd4-28c11a905dae` の
`files/matrix-pg18-choice-extrema.json`（SHA-256
`be602dd5faf6e9a20cac5f49820657494c65ffde2384e35e9f9361ada5f1e1ab`）、
PG19担当 session `19f85598-9f92-4701-a80c-43b9e59366b2` の
`files/matrix-pg19-choice.json`（SHA-256
`f3b7ca141d31145ec6d1dab4d73d9c2fadcbb7b2fa39ab54559b4f4b61f86229`）。
実container command、runner、版/環境、固定入力SHA、全実case名を収録する。
旧receiptは上書きしていない。次の12 digestも今回の実行のものである。
SQL suiteはSQL/isolation/TAPを含むchecker入力部分で、raw全体とは別。

| profile | raw 完全ログ | SQL suite | Unicode suite |
| --- | --- | --- | --- |
| PG18通常 | `5f8d965a3a69936886dea144823f4c08821224088c76946d178da87b0f077a96` | `fe1690325736ece443ec8e30e5f31367ea26d8ad3e3a8d20944062557fa9e8ee` | `501c3ac300c4ab46b5633469110268011981926f03230ecb03b1e44fbc77903b` |
| PG19通常 | `16ce623bdc33898b1f013842154d8b7e3c339f805365fd9d8d0554e9f2058094` | `8aa866a8998515200c9155ee05078d56e453bc5f5e89d825e91ea1d3fe77d084` | `c07e664f1681b9e32e8925517611a9732b66b5acbe49b79d2ca242eeaf62269d` |
| PG18同期 | `69cbfda34ed7dd74e5800add1041cda10c6236639d95b65b51d87a04d3c7522c` | `ff6be3196b8ad6b7590ff6ddb4ed88f1c192ab1e65e08cb4e57d9c845e542312` | `296af00f89d1aa23be4a092388f2bec1469749205247b90af1c042c65eb09b0f` |
| PG19同期 | `7b892f52d4f828ff0bf8bd58347f7c04f103f25e17852bf92447b10e97f6fc11` | `7803e84c229ff88e2da0a0f0e181d79f65d7911c4c2ed53df2bce667e55c689c` | `117a8a24180ed5207b6e4506957bda0cde580f1d6355c8b9f3a4d2a7138a619e` |

両receiptのSHA・revision/tree・指紋を照合し、4実case listsが固定Makefileの
SQL48+isolation23とTAP5の集合に一致することを中央で確認した。
通常ペアと同期ペアの実intersectionは別々に各76名で、sorted newline-terminated
SHA-256は双方
`fe974546728d71444cab7d0b445ac8cf99c480f3c175bca2757740ca1801b07c`。
この新集合を変更なし `index()` → `evidence(rules)` → `evaluate` へ渡した。
`server_unicode_ok=True` は両ペア、`unicode_ok=True` は同期ペアのみ。
`iso_coverage.py --bases` のraw再実行はしていない。

再集計結果は旧9704659と同値。全3651規則、required1325/excluded1735/
restriction270/relaxed3/reference318、pending0で分母・scopeを変えていない。

| 新実intersectionの評価 | pass / required | partial / unverified | observed_required | classified_pass_percent / conformance_percent |
| --- | --- | --- | --- | --- |
| 通常ペア | 1196 / 1325 | 125 / 4 | 1321（99.6981%） | 90.2642 / null |
| 同期ペア | 1200 / 1325 | 125 / 0 | 1325（100%） | 90.566 / null |

残るresultは両方excluded1735/restriction270/relaxed3/reference318、fail/witnessed0。
progress_percentも通常90.2642・同期90.566。§24.2各12項目は通常
6pass/2partial/4unverified、同期10pass/2partial/0unverified。
model/semanticsは両方partial、前提はmodel299pass/57partial、
semantics1190pass/123partial。`24.2:1` と `3.all/string/boolean/integer/float` はpass、
`2.version/UTS10/UAX15/UAX31` は通常unverified・同期pass。
観測100%を適合100%とはせず、P1未完・conformance_percent=nullを維持する。

別の採用前調査として、004に `22003` 対照が残る
`MIN((COALESCE(P,P)+0))>0` / MAX型を集約担当が独立調査中。
直接choiceの修正をこの算術wrapperの修正・採用済みと解釈せず、
新4構成の成功と未解決境界を併記する。製品/テスト/coverage/scope/verdict/C33、
main/push/PR/tagはこの記録で変更していない。中間物と専用guestは各担当が清掃済み。

## 再開点追記：単位 extrema の直接 closed choice（2026-12-24）

固定4構成検証済み `9704659e9a829494f3a03c665551bf458fa7425f` を直接親とする
候補 `42f6ed79b9457e404f7b35faf0daa5dcba8f53ff` の3ファイル net を
中央 `0bde759db29aa3a1fb5e35f26e2e346486f8ae4d` に採用した。
保護ref `refs/pggql/unit-extrema-choice-42f6ed7` は変更せず、
binary diff SHA-256 は
`fdccfca9fed2939187bd732823be400d4a1ae30b9df81d00e4fc0a4a3b36f030`。
製品/test fingerprint は
`d28a9d74c8125cb628d8b6eda19d2e3b8958c3704047240d06a7f852311c92fa`、
review fingerprint は
`62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`。
以下の実測は候補担当の独立結果であり、下節の9704659に対する4構成結果を
この新しい入力へ流用したものではない。

候補担当は両通常Bookworm PG18.7/19.0で親の144条件を各実行し、
17因子・非空の直接choice extremaに36件の `22003`、残108件の成功を確認。
修正後は両版でSQL4件と全TAP 5ファイル231/231、static41/41を確認した。
両flag空、16因子の通常値と真のnumeric公開の `22003`、
未選択/到達 `22012`、空入力、NULLと警告/DETAIL、fresh・正式GA upgradeと
helper欠落/無所有のfallbackを候補回帰で区別した。
候補担当の parent probe log SHA-256 は PG18
`04e680bb3c47a850a5c4a3fd3cf95f356f62d5ebdf864827b8eb0126136d0848`、
PG19 `f47845d2cf28bb9d98bd288d17adc8a7f51c572826e6256b0b20919c1df2dc98`。
修正後 SQL4+TAP log は PG18
`d557423f7d8c4d840fddb38dc447b44cab3ea839c560bf5cc78e81616fbc4ba1`、
PG19 `8a1e0cb1db37289669c962acbfb7259350b7cf60dee05e001923259707e3c056`。
候補担当のreceipt `unit-extrema-choice-fix.json` は session
`03057e52-71b2-4d8d-8fd4-28c11a905dae` の `files/` にあり、SHA-256
`3497371dbcca6c673d47cfdd052d4c67b6f26c78945c780c379cecd00ee363d1`。
候補担当の同期Unicodeとisolationは未実施。

実装修正はCOUNTと共有する closed choice の資格判定を抽出し、直接比較の
非grouped unit MIN/MAX に資格を満たす choice を許す。NULLIFは両辺の
radix10・同宣言尺度を要求し、既存exact比較emitterとrow guardを使う。
候補担当の別scratch計測では該当extrema operandの型は NUMERICOID=1700、
COUNTのchoice carrierは JSONBOID であり、一般JSONBを許可する変更ではない。
当初COUNTのcarrier依存判定をそのまま再利用した中間案では `22003` が残り、
最終案は型に依存しない資格部分だけを共有した。

候補担当の独立transactionでは乗算helperを一時wrapper化してROLLBACKし、
MIN/MAX・通常/ALL/DISTINCT・1/2/0 bindingで
直接P、COALESCE(P,P)、真枝CASEはいずれも16/32/0回、
NULLIF(P,(P-P))は左Pと右P-Pを合わせ48/96/0回を確認した。
これは列挙した経路のみの測定で、全routeの単回評価は主張しない。
COUNTの警告/DETAIL各18、extremaの各108をcaseごとに確認。
一般GROUP/複数行DISTINCT、open、異尺度、choice内部算術、
sort/replay/mutationやoptional構文を拡張せず、既存fallbackを保つ。
P1・台帳/verdict・C33は未変更で、後続4構成は別途新fingerprintで検証する。

## 再開点追記：9704659 の4構成検証と未解決境界（2026-12-24）

検証対象はテストの NULL 厳密化を含む固定 commit
`9704659e9a829494f3a03c665551bf458fa7425f`、
tree `58828c292e7c46c21b3997654cffc8ec6b8bce59`。
各担当は独立 `git archive` を専用 TMPDIR に展開し、実行前後の
product/test `98ba846cf275bfb32ac619832f26f9a7a1b7052f8587e601eb5d5d91ae3133af`、
review `62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`
を照合した。以下はこの入力の新しい実測であり、旧 `9641bddd` のログ、
別の `7b302c` 台帳、C33 私有 ICU の検証ではない。この追記は HANDOFF のみ。

各構成は SQL 48/48・isolation 23/23・TAP 5ファイル231/231成功。
PG18担当は PG18 の2構成、中央は PG19 の2構成を実行し、自分の guest は逐次、
各6GiB/2CPUとした。同 snapshot の static は41/41成功。
変更していない `check_log` は各76 named cases の名前・順序・件数を受理し、
総数226/230の対照を全構成で拒否（PG19は1〜230を個別に全拒否）。
各担当の完全ログに skip はなく、件数の引下げや既存 fixture の変更はない。

| profile | 実 PostgreSQL / image | ICU / ICU Unicode・UCA / corpus |
| --- | --- | --- |
| PG18 通常 Bookworm | 18.7 `Debian 18.7-1.pgdg12+5` / `pggql-q196-resume:18-bookworm` | 72.1 / 15.0 / server Unicode16、server-only |
| PG19 通常 Bookworm | 19.0 `Debian 19.0-2.pgdg12+1` / `pggql-q196-resume:19-bookworm` | 72.1 / 15.0 / server Unicode17、server-only |
| PG18 同期 Trixie | 18.7 `Debian 18.7-1.pgdg13+5` / `pggql-test-base:pg18-trixie` | 76.1 / 16.0 / Unicode16・CLDR46、完全 mode |
| PG19 同期 Bookworm | 固定 source 19.0 / 同 PG19 Bookworm image 内 scratch build | 78.3 / 17.0 / Unicode17・CLDR48、完全 mode |

image ID は PG18通常
`8cff7193561607aea7c9567d92868fc0cafad654d063aa5c36b707b07edcab16`、
PG18同期 `c0652258aaf97aee46d57ee378641bde990fe2b1c2abe39da7768839e6ca8b15`、
PG19両構成 `27e3056f9f86a31dfb809daab5531fbc36f2b35674f23e34fb9d029e0d00f074`。
PG18は実 server の `version()` / `unicode_version()` / `icu_unicode_version()` と
ICU runtime を検査。通常の公開 root 比較は予期した `0A000`、
同期は非特権 reader の a/b=-1・正準等価=0を観測した。
PG19は server と実 build した extension の `ldd` が通常は `.so.72`、
同期は専用 `icu-install/lib` の `.so.78` を指すことと、
リンク先 ICU/Unicode/UCA の実版を検査した。

PG18 guest の実 suite command は次の2つ（第2引数は通常のみ `--server-only`）。
固定 source のコピーを root で build/install し、postgres ユーザーで実行した。

```sh
runuser -u postgres -- sh tools/test-container.sh make -s -f Makefile.pgxs installcheck
runuser -u postgres -- sh test/conformance/unicode.sh /ucd "$1"
```

PG19は両構成とも次の共通 scratch wrapper 内 command を実行した。
通常の `mode` は `--server-only`、同期は空文字で、stock PGへ戻す操作はない。

```sh
runuser -u postgres -- sh tools/test-container.sh sh -ec \
  'pg_config --version; make -s -f Makefile.pgxs installcheck'
runuser -u postgres -- sh test/conformance/unicode.sh /ucd "$mode"
```

同期PG19は既存 `tools/test-unicode-sync19{,-guest}.sh` の固定 archives を使用。
Unicode専用 runner のままでは full suite の JIT 要件を満たさないため、
scratch wrapper だけで source PG の configure に `--enable-tap-tests` と
`--with-llvm LLVM_CONFIG=/usr/bin/llvm-config-19 CLANG=/usr/bin/clang-19` を追加した
（既存 LLVM/clang19.1.7を使用）。初回 JITなしは `storage_native` の
`ASSERT (plan->0) ? 'JIT'` で失敗し、extension 残存による連鎖を含め8成功/40失敗、
isolation/TAP/Unicode は未到達。失敗ログ SHA-256 は
`4609aaef812c6738e0943aa797bf6c4de7a92d1f202dbc6d418ced503378354b`。
追跡入力を変えず fresh guest で上記環境を揃え直し、全 suite に成功した。
PG18も初回 metadata probe が通常 ICU15 の予期した `0A000` で停止したため、
外部 probe に限定した期待拒否の処理を追加し fresh guest で実行した。
この初回は suite 実行前で、成功証拠に含めない（SHA-256
`f32c024da7130e6cce34730172713ecaabfc5b291a172befab431b37d52c1fac`）。

PG19 source/build archive の固定 SHA-256 は
PostgreSQL `a89fd70efbad6a08c7dbed8d4872e3af30170d9e5ca9dc7906523be95b4e692d`、
ICU `3a2e7a47604ba702f345878308e6fefeca612ee895cf4a5f222e7955fabfe0c0`、
bison `00301cacacd98f2bece7cfc1d2eaf133596bfba4c5fd89d6bf5f8c3d51d62755`、
flex `e457c7052b77de6526b417387d676b63e1b51d4be36be255cf868b2a3c8f23ed`、
m4 `54238d48d2b7b90c9146d156cfa0d80254c4892730c5b57fce8dee0747127228`。
UCD16/17の NormalizationTest・UnicodeData・DerivedCoreProperties・SpecialCasing と
CLDR46/48の CollationTest は既存の固定 digest に照合し、両 receipt に計10値を保存した。

| Unicode suite | normalization / identity / case / digits / XID | CLDR root 隣接 / ties / NFD差 / 正準 |
| --- | --- | --- |
| PG18両構成、Unicode16 | 19965 / 275446 / 2981 / 760 / 2224126 | 同期のみ204518 / 25199 / 20876 / 59895 |
| PG19両構成、Unicode17 | 20034 / 280248 / 3037 / 770 / 2224126 | 同期のみ206267 / 25432 / 21109 / 60102 |

各実 suite は既存 `check_unicode` に同じ product/test fingerprint とmajorを渡し、
通常は `server_only=True`、同期は False で受理された。
通常の server normalization/XID 成功を同期 UCA 成功に読み替えない。

次は各担当の receipt に記録された今回の SHA-256。
SQL suite はSQL/isolation/TAPを含む `check_log` の入力部分、
Unicode は `check_unicode` の入力部分であり、raw全体とは別 digest である。

| profile | raw 完全ログ | SQL suite | Unicode suite |
| --- | --- | --- | --- |
| PG18通常 | `2afaaf033260754eba6784c7ddd1cd734ec5b1fd04af5e5c4659d342d2280118` | `95eaea736e2fb16c49a4aa458ee2085f16279d22e45d5d339fcd7a6f676dfa1d` | `ce375df00027dbd0e4461cf6af7ec8f272d317579cfaa6fb5b38721993ff5fce` |
| PG19通常 | `f11f0e9b1e566114cef6894a62ea475862f8068eba6f975f2e08f192808bbb69` | `2935ec167ca6e15a52fcc7ac48ba2676c56b1c499eb6954281e189b30fae383e` | `13c0196f2b7a7f08024978e46c9e29c386428c7adccf64f91bb22b72623af1d9` |
| PG18同期 | `947b6d9e197bbd97ce98a2f5775d33528e7ad0b2d1f17754446424fe98068353` | `d6d0290004ec88c6dd0ee0b05d666594f34c38a815fd0d72449e798ea5f438b1` | `3235e07127aaea4244852d17d15cbca193521df50c6d216bc379e5ed957f7015` |
| PG19同期 | `d2ab9b4b39cec97d126fe4135ce22476c15b56ae9ca0d9553344215983f0521b` | `ee29b39c80bf71be7f42d585df4d5bf9e7c3628d8d591e24f1a499270dd5e43f` | `688a91da00db1f43061bc9cb245aff06b29831bdc67c1a1683840f52a434ed2e` |

PG18 receipt のSQL regression単独blockは通常
`d96b1ec1a268aa83b958c32ddbd7e0cff51b430e63db0d588b0fbd7e132ba4d2`、
同期 `1b7ce10cfdfbcb40aa16fa7076c0a1363832dd29f47a8acb2e1e316d9ec26e75`。
上表のSQL/isolation/TAP合算部分とは混同しない。

小さい再開 receipt は各担当 session の `files/matrix-pg18.json` /
`files/matrix-pg19.json`、SHA-256はそれぞれ
`71dd38c1aa273897f96fbbc6f85113fc64c162b6907476543c1674611a0471c0` /
`2287c45594ec492fe588c2822ab099204ff6a375529f6fc88190d60a932ba31b`。
PG18担当 session は `03057e52-71b2-4d8d-8fd4-28c11a905dae`、
PG19担当は `19f85598-9f92-4701-a80c-43b9e59366b2`。
実 container argv、runner/probe、入力digest、全case名と検査結果を保存し、
生ログ等の中間物・専用guestは清掃済み。receiptを上書きしていない。

中央は両 receipt の SHA・固定入力と4実case listsを照合し、
通常ペアと同期ペアの intersection を別々に算出した。各76名で固定
Makefileの48+23とTAP5の集合に一致し、各 sorted newline-terminated list の
SHA-256 は `fe974546728d71444cab7d0b445ac8cf99c480f3c175bca2757740ca1801b07c`。
その各集合を変更していない `tools.iso_coverage.index()` → `evidence(rules)` →
`evaluate(rules, passed, unicode_ok, server_unicode_ok=True)` に渡して再算定した。
`unicode_ok` は同期ペアだけ True。`iso_coverage.py --bases` の raw再実行ではない。
全規則3651、scopeは required1325/excluded1735/restriction270/relaxed3/reference318、
review保留0。判定・scope・分母は変更していない。

| 再集計 | pass / required | partial / unverified | observed_required | classified_pass_percent / conformance_percent |
| --- | --- | --- | --- | --- |
| 通常ペア | 1196 / 1325 | 125 / 4 | 1321（99.6981%） | 90.2642 / null |
| 同期ペア | 1200 / 1325 | 125 / 0 | 1325（100%） | 90.566 / null |

`pending=0` のため `progress_percent` も通常90.2642・同期90.566である。
残る result counts は両ペアとも excluded1735/restriction270/relaxed3/reference318、
fail/witnessedは0。§24.2は通常6pass/2partial/4unverified、
同期10pass/2partial/0unverified（各12項目）。
両方の `model` / `semantics` は partial、
`24.2:1` と `3.all/string/boolean/integer/float` は pass。
`2.version/UTS10/UAX15/UAX31` は通常 unverified、同期 pass。
prerequisitesは両ペアとも model=299pass/57partial、
semantics=1190pass/123partial。observed100%は適合100%ではなく、P1は未完のまま。
通常の4件 unverified を同期以外のprofileの証拠で埋めていない。

別の新規再現として、MATCH担当は同一 `9704659` の通常両majorで17因子Pの
`MIN(COALESCE(P,P))=P` / `MAX(DISTINCT CASE WHEN TRUE THEN P ELSE P END)>0`
が非空で `22003`、空は0行、16因子・直接算術extrema・choice単体比較は成功と報告した
（独立receipt SHA-256
`2faf4c4f41ae3ac618ee97fd74578dff5fdad3059f34058d2d96822a54c74476`、
コーディネーターからの共有）。これは上記matrix suiteに追加されたcaseではない。
graph-free descriptorを実MATCH operandの計測とはせず、修正は別担当の未統合候補。
全回帰成功とこの未解決境界を併記し、一般choice extremaを閉じたとはしない。
製品/テスト/台帳/verdict/C33/P2/P3、main/push/PR/tag/releaseは変更していない。

## 再開点追記：単位 MIN/MAX の即時 exact 比較（2026-12-24）

出発点は直接 choice COUNT 採用済み clean
`16c7853fb11f74e8b9b92745737c034a6f03758d`。
共通基準 `c0776668eae42d7ffb8f28690defee4042152b95` から
`92a54ceefad13b5214f6e912458ade1f7256f241`、
最終 `85997b70b29061fccfa5d33c0a734142fd9bf8d3` までの6ファイル net を
独立採用した。両保護 ref `refs/pggql/unit-extrema-exact-92a54ce` /
`refs/pggql/unit-extrema-distinct-85997b7` は変更しない。
合算 binary diff SHA-256 は
`4517788fdde98591979080193536b95423cae79f8ac053d75229a9a0670ba99e`、
DISTINCT 追従は
`eaeb93a415a8ce0695ed7bbd49b347730cc9fe58f601c9070ef2aae7961975d3`。
HANDOFF 追記前の同一凍結検証 tree は
`7f77f244e7aaf76c92b665eb3320de1187f9d1de`。
中央固有の追加は004の既存 fixture 内、無計測の出力順交換対照17行のみで、
candidate の製品変更・scalar_source.h・厳密231 gate はそのまま保持する。

候補担当の親 `c0776668…` の失敗、初段 `92a54ce…` の17因子 DISTINCT が
`22003` だった中間状態は候補側の別証拠で、中央の再実行結果ではない。
初段単独は採用せず最終 follow-up を含めた。
候補の無計測結果と、別の helper wrapper 実験での乗算16/32/0回は別帰属とする。
中央では下記全回帰に含む無計測の公開比較・値・警告と、
004内で helper を一時 wrapper に置き換えて ROLLBACK する独立 transaction を
区別して再実行した。後者は通常/ALL/DISTINCT の MIN/MAX に対し、
17因子を1/2/0件の各 binding で評価し乗算16/32/0回を検査する限定観測であり、
全 route の単回評価を示すものではない。

製品は非 grouped unit RETURN の直接比較で資格を満たす arithmetic MIN/MAX を
private exact 値で比較する。算術 subquery 自体に row guard を渡し、
warning wrapper だけに相関を任せない。
choice COUNT の caller/`OFFSET 0` と両emitterは親と byte 一致、
003の既存 choice COUNT の欠落/無所有対照も親と byte 一致する。
004の従来 COUNT warning/DETAIL 各18の区間を保持し、
extrema の NULL warning は通常/ALL/DISTINCT・左右・1/2/0件の各caseを照合する
（計36 warning/36 DETAIL）。候補の後半 warning/instrumentation 区間は byte 一致。
真の SQL numeric 公開は17因子で `22003`、16因子はscale16000、
到達したゼロ除数は `22012`、空入力では0行、NULL guard と括弧別診断も維持する。
fresh と正式 GA upgrade、必要 helper の欠落/無所有 fallback を同じ TAP で確認。
一般 GROUP/複数行 DISTINCT、choice extrema/open、sort/replay、mutation へは広げない。

採用前に固定した同一 product/test 入力で、専用6GiB/2CPUの guest を
PG18 → PG19 の順に起動し、両版とも初回から SQL 48/48・isolation 23/23・
TAP 5ファイル231/231成功（親226から純増5）。
実版は通常 Bookworm PostgreSQL 18.7 `Debian 18.7-1.pgdg12+5` と
19.0 `Debian 19.0-2.pgdg12+1`。実行コマンドは以下
（`major` は18,19を順に指定、`W` は今回専用 `$TMPDIR` 内 mktemp directory）。

```sh
TMPDIR="$W" TEST_BASE_IMAGE="pggql-q196-resume:$major-bookworm" MEMORY=6g CPUS=2 \
  sh tools/run-container-test.sh sh -ec \
  'pg_config --version; make -s -f Makefile.pgxs installcheck' > "$W/pg$major-full.log" 2>&1
TMPDIR="$W" python3 -B test/check_conformance.py > "$W/static.log" 2>&1
```

static は41/41成功。完全ログを `tools/iso_coverage.py:check_log` で各76 named
cases の名前・順序・件数と skip なしを照合し、実231を1〜230へ個別に変えた
対照は全て拒否。完全ログ SHA-256 は PG18
`40898a7aeb5c0d48c9d5a41fdf0f5656a1163d1211b5ac3791d9e9667331dcd8`、
PG19 `b8621079aa5382dac72c32bf2c59ad06db5fead7b6168c687a806383b3abfdca`。
中央の無計測組合せ対照は17因子 P で同じ合法unit RETURNに
`COUNT(DISTINCT COALESCE(P,P)) AS c, MIN(DISTINCT P)=P AS lo, MAX(P)>0 AS hi`
を並べ、逆順 `hi,lo,c` も各1/2/0件で実行した。
両形式の flag は空、非空各rowの値は1/true/true、空は0行であり、
列順・出力slotの干渉はこの2形で認めなかった。

product/test fingerprint は
`ffd2d44a5ebed3fd900ec51d3d2d86d67ca29e1a8b44958e3f290373ee4037a9`、
review fingerprint は
`62c49fd7004c45041e60c7be0ee19b5a696a46f0e9714a0e3f91d7728ce57463`。
HANDOFF 追記で product/test 入力は変えず、この凍結入力を後続検証へ渡す。
同期2構成・Unicode corpus は今回未実行で、別 snapshot/profile の証拠を転用しない。
台帳/P1 verdict/C33/P2/P3 は変更せず、通常 Bookworm の4件 unverified と P1 未完を維持。

## 再開点追記：直接 closed choice の unit COUNT（2026-12-24）

出発点は clean `c0776668eae42d7ffb8f28690defee4042152b95`。
その直接子、保護 ref `refs/copilot/candidates/unit-wide-choice-count-bef73` の
`02e22254e9d07bea9545236151b63179f27bb291` の4ファイル net をそのまま採用した。
binary diff SHA-256 は
`1f5e7d670c87a6fa4baf570862b606397cb62b36dda08e1c773445488deea5b1`。
HANDOFF 追記前の中央検証 tree は候補 tree と完全一致する
`2db670a873374be6067c225c82b50d8e3f32d656`。
候補作者による基準側の失敗と対象 SQL/TAP 実測は候補側の別証拠であり、
ここでは新たに中央で実行した次の stock 全回帰と区別する。

既存 unit COUNT の直接 operand として、資格を満たす closed choice の NULL 判定を
private 表現で行う。NULLIF は両側 exact decimal の尺度一致も要求する。
既存 arithmetic の gate、choice+0/division、COUNT(*)、一般 GROUP/複数行 DISTINCT、
異尺度/open、sort/replay/mutation を拡張しない。既存
`emit_result_expr`/`emit_result_operand` は親と byte 一致し、unit DISTINCT の
`unit_distinct_sublink`・`OFFSET 0`・argument と ORDER BY の同じ
`set_unit.val` 参照を保持する。これを全 route の動的な単回評価の証明とはしない。

同じ凍結入力を専用 guest 各6GiB/2CPU、PG18 → PG19 の順で実行し、初回から
両版とも SQL 48/48・isolation 23/23・TAP 5ファイル226/226成功。
実版は PostgreSQL 18.7 `Debian 18.7-1.pgdg12+5` と19.0
`Debian 19.0-2.pgdg12+1`、通常 Bookworm。実行コマンドは以下（`major` は
18,19を順に指定、`W` は今回専用 `$TMPDIR` 内 mktemp directory、終了後削除）。

```sh
TMPDIR="$W" TEST_BASE_IMAGE="pggql-q196-resume:$major-bookworm" MEMORY=6g CPUS=2 \
  sh tools/run-container-test.sh sh -ec \
  'pg_config --version; make -s -f Makefile.pgxs installcheck' > "$W/pg$major-full.log" 2>&1
TMPDIR="$W" python3 -B test/check_conformance.py > "$W/static.log" 2>&1
```

static は41/41成功。完全ログを `tools/iso_coverage.py:check_log` で各76 named
cases の名前・順序・件数と skip なしを照合し、実226を1〜225の各総数へ変えた
対照を全て拒否。完全ログ SHA-256 は PG18
`b46cca8cab086862e708030b65345f96ebb4df378f51e08002b04c16d9263572`、
PG19 `4311ad8ee0249ff0e9b5038123420d88756355d362c44b5ad9f28f4610c34a9c`。

採用候補の SQL 回帰は16/17因子・通常/ALL/DISTINCT の直接 COALESCE、
searched CASE、NULLIF、one/many/empty、非選択枝と到達 `22012`、静的 `42000`、
非ゼロ numeric 公開と operand の `22003` を確認する。004 は NULL warning 01G11
と対応 DETAIL を各18件厳密に照合し、003 は helper 欠落/無所有の対照を保持する。
既存 unit COUNT・choice+0・division 回帰は同じ全 suite に含まれる。
product/test fingerprint は
`bd5991739ff636430128bb13384949badc83d6e9c51a486310664b1c7468234e`、
review fingerprint は親と同じ
`18864a8481b7ec8cdbea16855f9e06f508cf64416ddb88faed2ceb4f01897582`。

別帰属の C16 境界：固定10 ID 359/361/362/363/368/369/370/371/373/377 について、
コーディネーターの許諾済2024+Cor.1照合と、syntax 担当の補正XML逆親/C parser
照合では、選択 profile に非再帰の mandatory written 入口はない。
§19.6 CR1 は simple CASE 内も GA06、373 の signed/unsigned は別根拠で、
暗黙の型意味論は別問題。中央の新規 runtime witness や scope/verdict の変更はない。
固定298/249/327/78/1072・§5.2 partial を動かさない。
同期2構成・Unicode corpus・別件 MIN/MAX は未実行/未採用。C33/P2/P3 は変更せず、
通常 Bookworm の4件 unverified と P1 未完を維持する。

## 再開点追記：単位 RETURN の wide exact COUNT（2026-12-24）

出発点は clean `18d097676757159378ccaafc03ebae9bfde07886`。
候補 `2c184a6d2e31a3d1df78aafabfdf035fff5acc7e` →
`1d6100c1fab25f2918c3224558fcb4f137151af9`
（保護 ref `refs/copilot/candidates/unit-wide-count-bef73`）の6ファイル net を
独立採用した。候補 patch SHA-256 は
`cfa2b063a59baeddaf1a8f2aade7ca14446b47ada84475ba1b7a2ab9b3afa1b7`。
HANDOFF 追記前の同一凍結検証 tree は
`1e38b40be8d771511b2c06449ac02c08a4c5d046`。
中央固有の追加は同じ SQL ファイル内の choice/division 組合せ DO 29行と、
003 upgrade の競合で旧 choice と新 COUNT の観測列・期待を併存した点。
004 session、strict gate とその静的対照は候補 blob と一致する。
既存 sign/choice/choice-primary/division の各 DO と、003 の fresh・division・
choice の前半は親と byte 一致し、wide arithmetic scanner/gate も親と同一。

presence marker は、request semantics の非 grouped unit RETURN COUNT で、
直接 numeric row-scalar compound と既存 wide arithmetic の資格を満たすときだけ
値を評価してから NULL/非 NULL を写す。コード照合では sole emission call の
前に `unit_return_aggregates && !grouped_result`、
`!unit_sort_aggregate && !order_key && !sort_repeats` を要求し、
COUNT(*) は operand がない早期 return、open は既存 arithmetic 資格で除外する。
したがって多行をまとめる DISTINCT や ORDER replay の値を presence に縮約しない。
これは当該 gate/caller の照合であり、全 plan route の動的計測を行った主張ではない。
算術を介さない choice 直接 COUNT の別境界は今回拡張していない。

同一凍結入力を専用 guest 各6GiB/2CPU、PG18 → PG19 の順で実行した。
候補担当の低メモリ guest における query_minimum SIGKILL は別実測に帰属し、
中央では再発せず、両版とも初回から全 SQL 48/48・isolation 23/23・
TAP 5ファイル226/226成功。実版は PostgreSQL 18.7
`Debian 18.7-1.pgdg12+5` と19.0 `Debian 19.0-2.pgdg12+1`、通常 Bookworm。
実行した検証コマンドは以下（`major` は18,19を順に指定、
`W` は今回専用の `$TMPDIR` 内 mktemp directory、終了後削除）。

```sh
TMPDIR="$W" TEST_BASE_IMAGE="pggql-q196-resume:$major-bookworm" MEMORY=6g CPUS=2 \
  sh tools/run-container-test.sh sh -ec \
  'pg_config --version; make -s -f Makefile.pgxs installcheck' > "$W/pg$major-full.log" 2>&1
TMPDIR="$W" python3 -B test/check_conformance.py > "$W/static.log" 2>&1
```

static は41/41成功。両完全ログを `tools/iso_coverage.py:check_log` で各76
named cases の名前・順序・件数と skip なしで照合し、実226を1〜225の各総数へ
変えた対照をすべて拒否（旧223・225も含む）。
完全ログ SHA-256 は PG18
`b86380a25b809efdb3cb4971eb2d5952ec4e1bab5b3504ff474824bebbb23ae5`、
PG19 `58fa137887146b2eaccd0135ae1514a646acfe0df8c391470759086f3b0dbb54`。

中央の組合せ9件は17因子 P に対する合法な単位 RETURN の
`COUNT((COALESCE(P,P)+0))`、`COUNT(DISTINCT (COALESCE(P,P)+0))`、
`COUNT((P/P))` を各 one/many/empty MATCH で検査し、
非空は binding ごとに1（many は2行とも1）、空は0行、両形式の flag は空、
material INT64/non-null に一致した。flag 空のみを必須性の根拠にはしない。
候補 DO は16/17因子・ALL/DISTINCT・NULL・未選択評価・到達22012・真の22003を維持。
004 の追加3 assert は NULL binding ごとに01G11 warningと
`Status: warn: null value eliminated in set function` DETAILを各12件照合する。
既存 warning 回数・DETAIL 対照も削除せず、003 の旧 helper 欠落/無所有 COUNT
fallback は旧 choice 観測とともに22003を維持する。

product/test fingerprint は
`630429b2b3861cdf3a7e83514952fc85578d0ccd928e01b8190839513a3164a9`、
review fingerprint は
`18864a8481b7ec8cdbea16855f9e06f508cf64416ddb88faed2ceb4f01897582`。
新 review hash は strict TAP226 gate の変更を含むが台帳/verdict は変更しない。
同期2構成・Unicode corpus は未実行で、別 snapshot/profile の証拠を転用しない。
C33/P2/P3 は未採用・未変更、通常 Bookworm の4件 unverified と P1 未完を維持する。

## 再開点追記：C23 choice を算術 primary に保持（2026-12-24）

出発点は除算採用済み clean `2c184a6d2e31a3d1df78aafabfdf035fff5acc7e`。
候補 `7f2c1091f17e2dbbe8759a27d83572d29061d276` の直接親
`cfec9d30d04ff8b7fda28a4b226eab45b29369b2` からの5ファイル net を統合した。
候補 patch SHA-256 は
`f4a74eb648aff2db7e1f45f56094c8e24ded3052a2ae7da80f03e9507c52969f`。
候補の実行結果を中央に転記せず、以下は中央統合入力の新たな実測。
HANDOFF 追記前の検証 tree は
`07db0a1d7f5e4c8073798e9eb163d4fb3fcaf97b`。

既存資格を満たした closed choice を独立 primary として選択・guard の処理に委ね、
外側へ `has_wide` を伝播し、内部 operator の依存は無条件に伝播させない。
除算の `needs_division`、狭い無括弧 `1/3` の旧 alpha 互換、加減算の第3引数、
単項符号、C19 と C23 を保持する。既存 sign/choice/division の各 DO と候補の
choice-primary DO は各出典と byte 一致し、従来の division TAP を置き換えていない。
英日 documentation 2ファイルは候補と一致。統合固有の cross-feature 回帰を
既存 SQL と TAP に追加し、TAP assertion 数は223のまま。

同一統合入力の stock Bookworm PG18.7/19.0 でそれぞれ
`make -s -f Makefile.pgxs installcheck` を実行し、初回から両版とも SQL 48/48・
isolation 23/23・TAP 5ファイル223/223に成功。完全ログを
`tools/iso_coverage.py:check_log` で各76 named cases の名前・順序・件数と
skip なしで照合し、実223を旧222/219へ変えた対照は拒否。
完全ログ SHA-256 は PG18
`3edbaa9d738a08a473dfefafbb5f688582424243a95d8340f66ea1540e3d4fba`、
PG19 `c456b67c9a8445a0f72368fb5d6a5ca350b7579eac9a571c544ad222bcc47b9c`。
同じ入力の `python3 -B test/check_conformance.py` も41/41成功。

17因子 P について、両形式の flag が空の
`COALESCE(P,P)/P` と `P/COALESCE(P,P)` は nullable
`DECIMAL(132072,1000)` の値1/scale1000、
`NULLIF(P,P)/0` は同宣言の NULL、
choice が出す真のゼロ除数は `22012` と対応 DETAIL を確認。
候補 regression は16/17因子、COALESCE(P,P)×R の独立係数・scale16383、
非ゼロ numeric 公開 `22003`、未選択/到達の診断を検査する。
旧 alpha の division helper だけを欠落または無所有にした TAP 対照でも、
括弧付き・狭い無括弧 `1/3` 起点の wide choice `+0` と late scaling は成功し、
独立係数の値・scale16383に一致、choice→除算は従来経路の `22003` へ戻る。
fresh と正式 GA upgrade の対照も維持する。flag 空のみで必須性を判断しない。

product/test fingerprint は
`72821cc9ba29a8640d78772a7089059ee94c42ddd1e1eb78293e05385cb44151`、
review fingerprint は
`5a2e57312d8fb30ae786e479fa376b70ec1018437e2862b864ca95c3bc6f2a47`。
同期を含む4構成 matrix・Unicode corpus は未実行で、別 snapshot/profile の
証拠を転用しない。C33/P2/P3/verdict は変更せず、
通常 Bookworm の4件 unverified と P1 未完を維持する。

## 再開点追記：C25 wide exact 除算の合算採用（2026-12-24）

出発点は C23 採用済み clean `cfec9d30d04ff8b7fda28a4b226eab45b29369b2`。
`2a9fee3b5be862ca3b9c8a2c91cfab40f5db7765` から
`de71c85a92bc1e2f8c83430025f6e45c3892cfd8` までの8ファイル net
（`b70efc4…` と alpha 互換追従の合算）だけを適用した。
patch SHA-256 は
`b2d2d2a8f14e71ce318722c6b17d285cd0931f3aa5403edb708ba4211163956a`、
HANDOFF 追記前の確定検証 tree は
`5f4fa874aa18db3c1e2aec54407b627139d69e03`。
変更した8ファイル中5ファイルは候補 blob と完全一致する。
`plan.c` の競合は既存 monadic sign と DIVIDE の node/body を合成し、
DIVIDE に加減算用の第3引数を渡さず、実際に wide operand を使う除算だけが
所有済み division helper を必要とする de71 の条件を保持した。
他の競合2ファイルは sign/choice/division の各 DO と fresh/正式 GA/旧 alpha の
対照を併存させた。sign/choice の DO と C23 の choice/value/comparison operand
関数、旧 alpha から GA upgrade までの既存 TAP 後半は親と byte 一致する。
C16/C19、`query.sql` range 対照、台帳、C33 refs は変更していない。

閉じた exact の直接 lower 対象は、wide 中間値を SQL numeric に早期変換せず
除算まで保持する。商の宣言尺度は1000（ID067）、
丸めは half away from zero（IA011）。到達したゼロ除数は `22012`、
非ゼロ商のゼロ丸め・整数桁 overflow・非ゼロ桁を失う numeric 公開は `22003`。
候補回帰は16/17因子・符号・独立係数の商・丸め境界・仮想極端尺度・
NULL/括弧別到達診断を確認し、fresh と正式 1.0.1 upgrade も同じ要求を実行する。
旧 alpha の helper 欠落/無所有は fallback する。元 b70 ではこの場合に狭い
無括弧 `1/3` まで新 helper を要求して `22003` になり、de71 で従来経路へ戻した
という比較は候補担当の独立実測に帰属する。中央では de71 合算後の欠落/無所有・
狭い除算成功・wide 除算 fallback の TAP を実行し、元 b70 自体は再実行していない。

中央の同じ無計測入力で stock Bookworm PG18.7/19.0 に各1回
`make -s -f Makefile.pgxs installcheck` を実行し、初回からそれぞれ SQL 48/48・
isolation 23/23・TAP 5ファイル223/223に成功した。完全ログを
`tools/iso_coverage.py:check_log` で各76 named cases、suite 順序・件数・skip なしと
照合し、ログの実223を旧222/219へ変えた対照は両版とも拒否した。
完全ログ SHA-256 は PG18
`3ef210ba6c18ea214e83ee1fa415c4e64560791186ffe8c043f4023581040559`、
PG19 `2b0157e42b5aa258e85097f0be1fdf569d6c7d7c4e9971aa3e44f376bce01962`。
同じ入力で `python3 -B test/check_conformance.py` も41/41成功した。

各 full suite 後の同じ guest/無計測 module で追加14観測を実行した。
P を `((1/3)` に `*(1/3)` を16回続けて閉じた17因子式とすると、
`(P/(-P))=-1`、`(-(P/P))=-1`、`(NULLIF((P/P),1)) IS NULL`、
`(CASE WHEN (P/P)=1 THEN P ELSE (P-P) END)>0` は true。
両形式の flag は全14件で空であり、空であることだけを必須性の根拠にはしない。
符号付き商の数値公開は nullable DECIMAL(132072,1000)、値 -1/scale1000、
NULLIF の数値公開は同宣言の NULL。CASE 結果は nullable DECIMAL(148072,17000)
のまま、正値の numeric 公開は `22003`、相殺ゼロは値0/scale16383だった。
到達した division/CASE/NULLIF の `22012` と DETAIL、未選択枝・NULL guard も確認。
同一 SQL script SHA-256 は
`90dc781f13864a823b8de5a8438bfca9a8241b8b206d3f6ba3921374050af8dc`、
両版一致 CSV SHA-256 は
`6fb78e2bfd7dedfcd279c6e2c28084b02a7a683627ada5ff0b4fd1792fe2c37c`。

product/test fingerprint は
`091a2fc2f098ca1629c023655374d2f2686b2fea802e019aec7b21716fa91fc3`、
review fingerprint は
`5a2e57312d8fb30ae786e479fa376b70ec1018437e2862b864ca95c3bc6f2a47`。
下記旧 snapshot の除算未解決実測は歴史的証拠として保全する。
一般 open/union/replay・projection/storage 越しや全診断優先順位は未閉鎖。
同期を含む4構成 matrix・Unicode corpus は未実行で、別 profile の結果を転用しない。
C33/P2/P3/verdict は変更せず、通常 Bookworm の4件 unverified と P1 未完を維持する。

## 再開点追記：C23 closed exact 条件式（2026-12-24）

出発点は clean `9787e56e0bed7b29028c87dadc95cec0e6aba01b`。
その直接子の候補 `d743c009d4662a27047eee13f8ac3350867b68b9` の5ファイル net
のみを適用し、HANDOFF 追記前の tree は候補の
`63d562f65756dbae6fe0176c86f09c30ba62eca5` と完全一致した。
候補 patch SHA-256 は
`42da5ab6b6e6b3402e7e15de1dafceb2f1d66528c649ad68663ba68ebffcd18e`。
C16/C19、乗算・二項加減算・単項、`query.sql` range 対照、TAP222 検査、
台帳と C33 refs は保持し、候補外の変更や既存期待の調整はない。

閉じた exact NULLIF の比較対象と結果、同一の静的な正確数宣言型・尺度を持つ
searched CASE/COALESCE の結果枝を private carrier で選択・NULL 判定・比較まで
保持する。NULLIF の左値は一度だけ束縛し、値の比較は既存 wide comparator を使う。
CASE/COALESCE は既存の静的型検査と選択枝だけの評価を維持する。
SQL numeric として公開する非ゼロ桁の carrier 超過は引き続き `22003`。
一般 union・open/replay・異尺度の結果枝や simple CASE 全般は対象外である。

中央の無計測統合入力で、stock Bookworm PG18.7/19.0 に各1回
`make -s -f Makefile.pgxs installcheck` を実行し、初回から両版とも
SQL 48/48・isolation 23/23・TAP 5ファイル222/222に成功した。
完全ログを既存 `tools/iso_coverage.py:check_log` に渡し、
各76 named cases の suite 順序・件数と skip のない TAP を照合した。
ログ SHA-256 は PG18
`289e64996839a0465e50ca622e91892b9b78886d294ec5019f6f444e60d74885`、
PG19 `88ead0d944a19647d62642ea5fc1c2068d246425c0c567318e08a8e6775efd8f`。
同じ入力で `python3 -B test/check_conformance.py` も41/41成功した。

候補の既存回帰は16/17因子を別々に、NULLIF の NULL・unknown・数値 NULL、
通常幅の0と wide の左右の組、COALESCE/searched CASE 結果からの比較、
到達 `22012`・未選択枝も受ける静的 `42000` と DETAIL を検査する。
16因子の正値は独立係数による numeric 値と scale16000 に一致し、
17因子の同じ公開は `22003`、NULL/相殺ゼロの公開は成功する。
fresh と正式 1.0.1 からの upgrade、旧 alpha の helper 欠落/無所有の対照も
同じ全回帰に含む。小さい左値 `NULLIF(0,P)` の結果比較と小さい既存型の回帰を
保持するが、一般の型結合を閉鎖したとはしない。
コーディネーターから共有された無改変 `9787e56…` の前回34観測は別証拠であり、
今回の中央実行や新 fingerprint に再帰属させない。無効な括弧付き simple CASE を
成功 witness として使っていない。

product/test fingerprint は
`3030679e88f85313b145f8857d16181063d6de2605170d025db3c0fc534d7891`、
review fingerprint は親と同じ
`1809c1dee4afb3bcbe9925ace7ca651e273d922f5e357e5c755cbe49e97cf7c1`。
除算候補はこの commit に含めず、同期4構成 matrix・Unicode corpus は未実行。
旧入力の証拠を転用せず、verdict・P2/P3 は変更しない。
通常 Bookworm の4件 unverified と P1 未完を維持する。

## 再開点追記：C25 wide exact 単項符号（2026-12-24）

出発点は clean `2a9fee3b5be862ca3b9c8a2c91cfab40f5db7765`。
候補 `2c8f9012aa823d90f0608a6d32ccfe79ce6254ed` の直接親
`61d508b51479bb2a6f7ad6480d73b066f48126ad` からの7ファイル net のみを採用し、
候補 patch SHA-256 は
`47e3b0e51db6c60bb91720679768c37b1c21cc5e1ec957bbba59db25674620a1`。
候補を中央に適用した tree と、中央差分を候補へ逆順適用した tree は
`6134ebd978a757cffa6745ab6cf2911ec0feba8b` で完全一致。
7ファイル中6ファイルは候補 blob と一致し、`plan.c` は中央 C19 を保持するため
blob が異なる。C16/C19、`query.sql` sort/range 対照、TAP222 検査、台帳と
C33 refs を保持し、候補外の製品修正や既存期待の調整はない。

対応する閉じた exact wide 式の単項 `+`/`-` は宣言型と尺度を保ち、
private carrier を numeric に戻す前に符号を適用する。既存の乗算 helper を使い、
SQL function や version を追加しない。通常幅と unsigned 符号反転の range check は
従来経路を維持する。candidate regression は `-(P)<0`、`+(P)=P`、符号付き
late scaling の独立期待、NULL と括弧別の到達 `22012`、numeric 公開時に非ゼロ桁を
失う `22003` を確認する。狭い signed/unsigned CAST は optional feature の
負対照として `22003` と flag を検査し、必須成功例には数えない。
fresh と正式 1.0.1 からの upgrade は同じ値を検査し、既設 alpha で必要 helper が
欠落/無所有の場合の fallback も別に確認する。

中央の統合 tree に対し、stock Bookworm PG18.7/19.0 でそれぞれ
`make -s -f Makefile.pgxs installcheck` を実行。両方とも初回から SQL 48/48・
isolation 23/23・TAP 5ファイル222/222に成功した。完全ログを既存
`tools/iso_coverage.py:check_log` に渡し、各76 named cases の suite 順序・
件数と skip のない TAP を照合した。ログ SHA-256 は PG18
`3321867b9a126de4b26b47ebc287d54625ebfa7585b3f85de111219546e81429`、
PG19 `ec880c80f77cd7415f2f14c4631966f0c647bca0da0b073b2ded82c839ff6651`。
同じ入力で `python3 -B test/check_conformance.py` も41/41成功。

product/test fingerprint は
`8e1065ba0737c946fbb4a1a828cec18cd1a0cbb455b9c8710220db67fd53cc7d`、
review fingerprint は親と同じ
`1809c1dee4afb3bcbe9925ace7ca651e273d922f5e357e5c755cbe49e97cf7c1`。
結果は通常 Bookworm の2構成と明示した式に限る。同期を含む4構成 matrix・
Unicode corpus は未実行で、旧 snapshot の証拠を新 fingerprint に転用しない。
verdict・P2/P3 は変更せず、通常 Bookworm の4件 unverified と P1 未完を維持する。

### 別実測：wide exact 除算は未解決

単項候補とは別に、親 `2a9fee3b5be862ca3b9c8a2c91cfab40f5db7765` の無改変
PG18.7/19.0 Bookworm での限定 probe に帰属する。`P=(1/3)` の17因子積は
nullable `DECIMAL(148072,17000)`、商の計画結果は
nullable `DECIMAL(132072,1000)`。`(P/P)=1`、`(0/P)=0`、
`(P/(P-P)) IS NULL` はいずれも `22003`。16因子対照は順に true、true、
`22012` だった。`0/(P-P)` は17因子でも `22012`、未到達 CASE は true。
両形式の flag は空だが、それだけを必須判定の根拠にしない。
両版の同一 CSV SHA-256 は
`fe0d0eda3cc704248e85f573386fef3cc512f3002d0f04130b310c4afe01745c`。
除算自体は今回修正せず、この親 snapshot の実測を単項候補の実行に再帰属させない。
静的 trace では除算の operand が先に numeric 化され、wide product の非ゼロ下位桁が
`_wide_exact_to_numeric` で拒否される。生成 SQL 全体や全診断優先順位の証明ではない。

## 再開点追記：C25 wide exact 加減算（2026-12-24）

出発点は clean `1f1458e805ae8b9ab95d1e5affa7b3cf589390b4`。
候補 `61d508b51479bb2a6f7ad6480d73b066f48126ad` の直接親
`d3be761e506ce4b53a98c406723569ffc0d4a5e9` からの9ファイル差分のみを採用。
候補 patch SHA-256 は
`316d5e943dfc2d416599b6accda387cb61bdff0210e6ddebc286431396ef507f`。
中央に候補を適用した tree と、候補に中央差分を逆順適用した tree は
`528d894b69098a9b6159b10ad9a7767b141a3dd8` で完全一致した。
9ファイル中8ファイルは候補の blob と一致し、`plan.c` は中央の C19 を保持するため
blob が異なるが、この順序交換によって候補差分がそのまま反映されたことを確認した。
中央の `query.sql` sort/range 対照、C16 理由訂正、台帳と C33 refs は変更していない。

閉じた exact の直接乗算・二項加減算木を private carrier で処理し、
加減算は最大尺度に揃えた係数を扱う。NULL test・closed exact 比較・同じ木内の
後続演算では numeric 境界より広い中間値を保持し、SQL numeric として公開する際に
非ゼロ桁が失われる場合は引き続き `22003`。同版 alpha catalog に加算 helper が
存在しない、または extension の所有でない場合は旧経路へ fallback し、同版を
暗黙に移行しない。division や単項符号で wide 値を消費する経路、open operand、
captured replay、projection/storage 越しの一般化は今回の対象ではない。

候補の `query_type_resolution` は、前項で未解決だった `(P+0)>0`
（`P` は `(1/3)` 17個の積）の成功、`P-P=0` と numeric 公開尺度、
独立係数を用いた late scaling、`P+0` の numeric 公開 `22003` を検査する。
左右それぞれの到達 division-by-zero `22012`、NULL guard、未到達 CASE、
不適合型 `42000` と DETAIL も分ける。scale 1000000 の carrier、
符号/尺度が異なる独立 numeric 254組、整数桁 overflow・allocation limit・不正
carrier の対照も含む。単独 FILTER の成功例は optional GQ08 と明示しており、
必須の根拠には数えない。

中央の統合 tree に対し、stock Bookworm PG18.7/19.0 でそれぞれ
`make -s -f Makefile.pgxs installcheck` を実行し、両方とも SQL 48/48・
isolation 23/23・TAP 5ファイル222/222に成功した。`query_type_resolution`
と `003_upgrade.pl` 内の assertion は、fresh・正式 1.0.1 からの upgrade、
旧 alpha の helper 欠落/無所有を含む。完全ログを既存
`tools/iso_coverage.py:check_log` に渡し、各76 named cases の suite 順序・
件数と skip のない TAP を照合した。ログ SHA-256 は PG18
`233b5da08da7104bdd009dd424051ebdc885c92b5a45db5027bfec775f7c1172`、
PG19 `94559d857b095a21263184d5c36c85eafbe64e76eec00f071930bab7abfa879c`。
同じ入力で `python3 -B test/check_conformance.py` も41/41成功。
初回から両版全 suite が成功し、既存期待の追加変更は不要だった。

product/test fingerprint は
`2cfa92faaea0716d77146004c6661f776c2beea4df1bc792455e82063c107413`、
review fingerprint は親と同じ
`1809c1dee4afb3bcbe9925ace7ca651e273d922f5e357e5c755cbe49e97cf7c1`。
検証結果は上記の通常 Bookworm 2構成と明示した木だけに帰属する。
同期を含む4構成 matrix・Unicode corpus は未実行で、旧 snapshot の証拠を
新 fingerprint に転用しない。台帳・verdict・P2/P3 は変更せず、
通常 Bookworm の4件 unverified と P1 未完を維持する。

## 再開点追記：C16 feature-arm の理由訂正（2026-12-24）

出発点は clean `1f13092a5f5a429c22236305261bd9364bdf0015`。
候補 `efb6b6b8de3ca9010a7c1fe972e881e50e665666` の親
`b915093efe4296e5a7c169c86b5da2ab740a0b73` は `561b528…` と同 tree。
候補の `test/conformance/{expressions.csv,index.py,README.md}` の3ファイル net
だけを byte 一致で採用し、patch SHA-256 は
`ee4c5c378b9791715561c878ea077e1b7c0c1b2733698765c8aaf692f4ef94bb`。
説明文を重複固定する追加 Python test は取り込まず、既存の TAP222 検査を保持した。

規範の判断はコーディネーターの原本・Cor.1 照合に帰属する。
338/349 は §18.3 CR1 の GH02、346/348 は明示 endpoint alias と
§18.3 SR2(b) の直接 closed EDGE reference 内の制限で区別する。
inline nested graph route は GG02（inline では加えて GG03）または GV60 の
個別経路として扱い、すべての closed NODE/EDGE 型を一括除外しない。
771 の二つの親は §18.2 CR2/§18.3 CR3 の GG21 を要する key label set である。
GC04/GG01 から GG02/GG21/GH02 を導出せず、他 ID の台帳分割・判定は変更しない。
台帳の実質差分は771の説明だけで、全 ID の scope/tests は不変と独立照合した。

担当の逆親情報とは別に、中央で公式 BNF を専用 TMP へ再取得し、
固定 SHA-256 `24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f`
を照合して既存 Cor.1 interpreter と feature-arm validator を実行した。
25 ID・76直接 occurrence（lexical 25/excluded 51）を確認し、
338→335、346→344、348→345、349→347、771→320/329 の直接親を観測した。
旧771理由、および GC04/GG02・GC04/GG01/GG21 の想定外 profile は
実 XML でも fail closed。既存の追加/移動/改名・scope/reason/profile 破損対照を含む
`python3 -B test/check_conformance.py` は実測41/41成功した。
これは規範本文を XML だけから証明するものではない。

product/test fingerprint は算術親と同じ
`463ec191b5e5ff36bac5dcc62469f151a9523f783f5bf9a45d2638b1daf21cfd`。
review fingerprint は `ae296b258c50340c14a84710c3d0ea5c73b5733083705012f6e4e78a6a7d569d`
から `1809c1dee4afb3bcbe9925ace7ca651e273d922f5e357e5c755cbe49e97cf7c1` へ変わった。
PG の再実行はなく、直前の算術実績は `1f13092…` の実行のまま保持する。
既存の Unicode/private lane の実績を新 review 入力へ再帰属させない。
固定298入力・249/327・残78・1,072 site と §5.2 partial を保持し、
opaque 経路は unknown、P1 未完・C33 未採用・P2/P3 は不変である。

## 再開点追記：C25 wide exact 乗算・比較の合算採用（2026-12-24）

出発点は clean `561b528bf90d132a32e680f92b685e24e88093db`。
候補は `3afc1f1bb8e9ee1a1d50bdf05d29e1b8d7bc7c4b` から
`d3be761e506ce4b53a98c406723569ffc0d4a5e9` への合算 net
（`20e2529…` とその比較追従、12ファイル +931/-18）を一単位で採用し、
中間候補単独や別 branch 履歴は採用しない。候補 net の SHA-256 は
`52c0f03cbbebbb241d6a122a421b6806c4e93d92bc3c904f5c67c72da0a509b8`。
中央に候補を適用した tree と、候補最終 tree に中央差分を逆順で適用した tree は
`10da3f0f1a5fea0e4b50fc7a432b418e524bc007` で一致した。
C19 の `plan.c` 別領域と最新 C16 の静的検証を保持している。
以下の中央補足以外はこの合算 net を変更していない。

閉じた exact 乗算木の中間値を private な版付き bytea で保持し、
後続乗算・NULL test・closed exact 比較で SQL numeric の尺度上限を
途中適用しない。比較 helper は非 STRICT であり、片側 NULL でも他側の到達 error を
抑止しない。公開 numeric 境界で非ゼロ桁を失う値は引き続き `22003`。
既存の SQL ファイル生成方式・extension version を保持し、既設同版 alpha の
helper 欠落や無所有 helper では旧経路へ fallback する。利用者 DB の同版更新を
暗黙に行わない。

### 中央で発見した密結合回帰の補足

初回の通常 PG18/19 全 SQL 実行はともに `query` の旧期待で停止した。
`smallest * 0.1` を `IS NULL` だけで消費する sort にも `22003` を要求していたためで、
後続の `extension already exists` はその中断による cascade である。
`test/sql/query.sql` だけを追加適応し、元の3形について Boolean 結果を
`false/true/false` と照合する成功対照に変更した。`1.0` と `0.1` の両入力を検査する。
別途その3形の sort key 自体を numeric にする対照を残し、
`1.0` の末尾ゼロは成功、`0.1` の非ゼロ桁落ちは `22003` と規定 DETAIL を要求する。
失敗 assertion の単なる削除ではない。PG18 の `query query_type_resolution` 2/2を
先に確認後、下記の全回帰を再実行した。製品 C の追加変更はない。

### 検証の帰属と限界

担当 `de26d2c3…` の候補実測とは別に、中央の合算採用と上記補足を含む同一入力で、
stock Bookworm の PG18.7/19.0 に各1回
`make -s -f Makefile.pgxs installcheck` を実行し、両方とも
SQL 48/48・isolation 23/23・TAP 5ファイル222/222に成功した。
完全ログに既存 `tools/iso_coverage.py:check_log` を各 major で適用し、
suite ごとの全名前・順序・件数と skip のない TAP を照合した（各76 named cases）。
ログ SHA-256 は PG18
`d72fd3f74baf88051e412c4a51b56ef118ee7706e1edf9115d742fd1c5703b04`、
PG19 `b540971c053c1fa42646a26b2a4544212ced989e1f212ada06c157eb123c1859`。
strict checker の TAP 期待は実測222へ更新し、旧219等を弾く対照を保持する。
最終入力でも `python3 -B test/check_conformance.py` の全41件に成功し、
C16 の固定コーパスと strict log checker の破損/旧件数拒否対照を確認した。

独立係数 `C^17`（`C = (10^1000-1)/3`）を用いた late scaling と終端 `22003`、
fresh/GA からの upgrade・旧 alpha fallback、typed NULL/parameter・live/dead を
回帰で確認する。primary NULL guard では括弧なし `1/0*…*NULL` の `00000` と
括弧付き `(1/0)*…*NULL` の `22012` を区別する。
なお有効な `(P+0)>0`（`P` は `(1/3)` 17個の積）にもなお `22003` が残るという
担当の実測は未解決であり、加減算候補は今回取り込んでいない。
captured replay/open operand・他演算・投影保存境界全般の証明へ拡張しない。

product/test fingerprint は旧中央の `3dfc84cd…` から
`463ec191b5e5ff36bac5dcc62469f151a9523f783f5bf9a45d2638b1daf21cfd` へ変わった。
今回の成功は通常 Bookworm の2構成だけに帰属し、同期を含む4構成 matrix や
Unicode corpus は未実行。過去の同期/private profile の結果を本入力へ流用しない。
C33 の二つの既存 ref は不変・未採用。共通台帳・verdict・P2/P3 は変更せず、
通常 Bookworm の4件 unverified と P1 未完を維持する。

## 再開点追記：C19 input ORDER BY の型 admission（2026-12-23）

出発点は clean `ab3932887aad5bd44a8b09bb7b388df1bf589b05`。
直接の候補 `8212c67a87f81a91e463dce60d815776773b072b` の
`src/query/plan.c`、`test/sql/query_minimum.sql`、`docs/phase_2a_query_en.md` の
net のみを採用。候補と採用 patch は byte 一致し、SHA-256 は
`e04aa53f0833af11cbf768d3cc4c5cce85c74bab60977d185a35c81cc66e5c31`。
HANDOFF 追記前の staged tree は候補 tree
`bae0c50ae7b2d563c800c0aadf6154ca0c276336` と完全一致。

旧 flat `resolve_read_input_order` 限定の数値 operand 検査を、共通の
`lower_fixed_sort_key` で input sort NULL を default する前に移動。
通常・初期・packed MATCH 間の input sort で、数値 context がない符号付き NULL を
行数に依存せず検査する。算術 emitter や出力型は変更しない。
24/25 MATCH stage の pack 閾値と material 2行/empty 0行を分け、
`-NULL`、第2 key、CASE、COALESCE は `42000` と
`Status: error: syntax error or access rule violation` DETAIL を確認。
裸 `NULL`、数値 context の `(-NULL) + 1e0` と CASE は受理し、
両形式の `gql.flag` が空であることと実際の pack 状態も assertion で検査する。
graph-free 初期 sort の負/正対照も含む。flag 空だけを必須判定の根拠にはしない。

担当 `03057e52…` の同一 candidate tree で、基準 PG18 は新規回帰に失敗、
候補 PG18/19 は focused SQL 5件と34 case観測に成功したとの報告に帰属する。
それとは別に中央で統合 snapshot の PG18.7/19.0 Bookworm に対し、
`make -s -f Makefile.pgxs installcheck 'REGRESS=query_minimum query_semantics' ISOLATION= TAP_TESTS=`
を各1回実行し、それぞれ2/2成功。上記の material/empty、両 flag、診断と数値 context は
`query_minimum` 内の assertion による確認である。通常 GQ14 SORT/optional page の
既存対照を保持し、この有限回帰から C19 全体の閉鎖は主張しない。

この product/test fingerprint は
`3dfc84cd1dbac3451c49afb9e8c1e867ecefe18ecf093e6badb6a70a67793c57`。
共通台帳・verdict・P2/P3 は変更せず、今回 full matrix は未実行。P1 は未完。

### C33 別候補の帰属

別ローカル branch `rioriost-p1-private-icu-verification` の
`e620b82bcfce96d79c2a4c9628e1053c8490057a` は今回取り込んでいない。
担当報告による正常配置/relocated の両 PG wrapper と最終 ELF 検査失敗時 rollback は
別候補の検証であり、元 probe の source fingerprint
`d19c2ccedf1a1d5e7b868c89f366a82b416ba9195c95fd76dee22baa07b8c393` に帰属。
別 snapshot の Unicode corpus や profile を今回の中央・通常 Bookworm の成功へ転用せず、
通常 Bookworm の4件 unverified を維持する。

## 再開点追記：C28 sibling 相関と C27 DISTINCT NULLIF（2026-12-23）

出発点は C16 feature-arm 統合 commit `2818e2a8b6562affba50fcade54260b39e5ccd0f`。
C28 候補 `1f70adf2b1214613e90e7f72ce8ab72b1045d34d` の直接親
`d59634564ca7a9b5b6195f46965ec03e235aea2c` から補正後
`446e0015b23a41238783c70757024703d8b0523a` への合算 net だけを採用。
その親 tree は `3afc1f1…` と一致し、その後の中央差分は本 formal 対象と非重複。
`formal/{README.md,check_exists_scope.py,check_sibling_exists.py,test_sibling_exists.py}` の
4ファイルで、旧 branch 履歴や先行 collector は再適用しない。
候補と採用 patch は byte 一致し、SHA-256 は
`2fbdac5ae9ba029dc86cdb2b5fdd7f7e02bd05071f2678b4112260f5b7757892`。

### C28：同一 user name と別 sibling の物理 alias（担当報告）

担当による PG18.7/19.0 Bookworm の無計測/別 scratch 計測の報告に帰属し、
中央での runtime 再実行ではない。graph-aware flag 0 の固定 graph-pattern
`MATCH (g1:Root)-[:Outer]->() RETURN g1 AS root,
EXISTS { (g1)-[:Alpha]->() } AS lhs, EXISTS { (g1)-[:Beta]->() } AS rhs`
で、独立 SQL の seed/edge 由来 bag と両公開 API を比較。
original は `(first,true,false),(second,false,true)`、edge label 入替後は
`(first,false,true),(second,true,false)` であり、余分/重複行、NULL・unknown
identity/Boolean を拒否する。

計測では外側 user binding `g1` と外側匿名 edge の実 SQL alias `g1` が同じで、
二つの child は異なる owner/scope で index 3/4/5 と alias `g3/g4/g5` を再利用。
各 child の明示名は outer 0 に相関し、匿名 edge/node は outer に map されない。
outer edge または片側 child edge の alias を宣言・端点 join・子 SQL 全体で
一貫して改名した負対照は、配線を壊す変異ではない。担当報告では旧 checker が
受理したが、補正後はそれぞれ user-name 一致または sibling 間再利用の witness 不一致
として拒否する。他の source/connection 破損も別に拒否する。
二つの child plan の異なる allocation は観測されたが、C 配列の同時生存は主張しない。

中央では採用 snapshot の `plan.c`/`parse.c`/`query.h` に対し全 scratch 計測 anchor が
各々一意に一致することと、sibling・既存 EXISTS・path collector の focused Python
10件の成功を確認した。全 PG 再実行はしていない。
これは物理 SQL alias と GQL の生成名を同一視するものではなく、全 name schedule、
scope、producer、whole-heading 比較可能性の証明ではない。C28/SR22–23 は partial。

### C27：COUNT DISTINCT NULLIF の到達行（担当報告）

担当 `bef73bf6…` の `3afc1f1…`、PG18.7/19.0 Bookworm での
`COUNT(DISTINCT NULLIF((NULL),'ant'))` の独立観測に帰属し、中央再実行はない。
比較側 NULL occurrence は nullable STRING、独立した結果 NULL は nullable BOOLEAN
（JSONB carrier）。COUNT は material INT64・値0で、`01G11` は到達行だけに現れる。
担当は原規則と Cor.1 の該当直接改訂がないことを確認したとの報告。
SR67 の全 caller・一般 NULL 型を閉鎖せず partial を維持する。

製品 C・共通台帳・verdict・P2/P3 は変更せず、C25/C33は未採用。P1 は未完。
この formal/文書追加は product/test fingerprint
`772c6485ed8b082e6cf52e1945e755c5b77617ac2278686674f39f85b932e375` を変えない。

## 再開点追記：C16 feature-token 親 occurrence（2026-12-23）

出発点は clean `18211f4f855d5d6599407fdd53c461fde510e9bf`。
候補 `21b1ce6c2f80d6af4b383232654a869ff98921cc` の直接親
`8c374aacf779bbec931067362a40dc3828fb14a5` は同 tree であり、
その net のみを採用。対象は `test/check_conformance.py`、
`test/conformance/{README.md,index.py}` の3 testファイル。
候補と採用 patch は byte 一致し、SHA-256 は
`17f1d7fede94ec3cfc5af1ffbf735eea723b4c065d26506779100d02bf8aed5c`。

公式固定 BNF XML と Cor.1 補正後の直接参照について、feature-token arm 25 ID の
全76親 occurrence を照合する。各IDに required lexical union/repertoire
721または783の1箇所（計25）、既存台帳で excluded とした親51箇所を区別。
親 ID/name/path、既存 scope/reason、GC04/GG01 profile の逸脱を拒否する。
これは既存 scope 判断の再現であり、その正しさを独立に証明しない。
特に graph type/constrained reference の338/346/348/349、複数の任意文脈を
含む771、および quoted text 等の opaque な間接経路は未確定。
lexical への到達は必須 written program の witness ではない。

中央で固定公式 XML の SHA-256 を確認し、298 source の静的導出監査、
25/25/51 の親分割、破損対照を含む Python inventory を実行。
runtime 証拠を渡しておらず、新規 PostgreSQL 実行・製品修正はない。
固定298、249/327、残78、1,072 site および §5.2 partial は維持する。
製品 C・共通台帳・verdict・P2/P3 は変更せず、C25/C33は未採用。

## 再開点追記：C16 pre-reserved token と長い regular identifier（2026-12-23）

出発点は clean `7993b3a434554eb3846501da658dd55c640b9889`、同じ C33 非混入の統合 branch。
追従候補 `9435dd7651fedcce1d6b994987eebe0fa433cf1e` の直接親
`31cb04a68969d00d67ff976c76100b01432d40ea` からの4 testファイル差分だけを採用し、
以前の2候補/net は再適用しない。採用 patch は候補と byte 一致し、SHA-256 は
`46ec435b16c3c3259a068e1a90de5f4ee3b61f335f210bbb628d495952265beb`。

graph-free の同じ alias 宣言/参照で `ABSTRACT` は有効な C token だが、
bare alias の parser/公開要求は42000。`ABSTRACTx` は語全体が regular identifier となり、
両位置で同じ名前を参照して true 1行。公式補正 XML の token 枝
704→705→716→717→718 と、長い名前の競合709枝を各2 occurrence の spelling/span で照合する。
718を経由する受理済み必須 program が新たに増えたとは主張しない。

前回の専用 guest は自動清掃済みだったため、新規の PG18.7/Unicode16、
PG19.0/Unicode17 Bookworm guest で拡張後の SQL を各1回実行した。各8行には
前回の6行がすべて同じ観測値で含まれ、新旧を一緒に検証した。
実 CSV SHA-256 は順に
`4c86f1329588d62f0e0dedb2eb331b3f3fba5a9b7c020960ae681775e3508244`、
`dea3de6231898fb7d0f95a85020d2066840ff0dbd2de609f36d906a55e1e9353`。
固定公式 XML/UCD/DCP と実 CSV checker、欠落/重複した版の拒否、
XML718 の `ABSTRACT` 枝だけを壊した lexical audit の拒否が成功。
keyword 受理への誤変異と長い名前の誤拒否を含む focused Python3件も成功した。

新 product/test fingerprint は
`772c6485ed8b082e6cf52e1945e755c5b77617ac2278686674f39f85b932e375`。
既存 C33 候補・各 Unicode snapshot の結果は再実行も再帰属もしていない。
製品 C・台帳・verdict は不変。固定298、249/327、残78（718を含む）、1,072 site、
§5.2 partial、通常 Bookworm の4件 unverified と P1 未完を維持する。

## 再開点追記：C16 graph-free identifier 接続と独立担当の限定結果（2026-12-23）

出発点は clean `3afc1f1bb8e9ee1a1d50bdf05d29e1b8d7bc7c4b`。
別のローカル統合 branch `rioriost-p1-gql-conformance-c16-integration` で、
`4f63e523a5e7abe2eb71c1f02d4837bc3e673f90` の直接親
`bbb1fa4938b75f74a75465d47db0bae799204209` から補正後
`31cb04a68969d00d67ff976c76100b01432d40ea` までの net のみを採用した。
元の親 tree は `7985d3a…` と一致し、統合基準との差は既存 HANDOFF のみ。
候補の枝・merge・途中の旧 MATCH fixture は取り込まない。
対象5ファイルは `test/check_conformance.py`、`test/conformance/{README.md,index.py}`、
`test/sql/identifier_bridge.sql`、`test/types.c`。補正後 net と採用 patch は byte 一致し、
SHA-256 は `74d0e8941defd0344d32c23dccd66d7ad710943f47adb8dbec7cae39a7b6b09a`。
元 MATCH の graph-free flag だけでは graph-aware GA04 を見落とした点は、
旧 fixture の撤回理由であり、今回の必須経路の証拠には使わない。

### C16：同じ alias の宣言・参照と Unicode 版差

新しい DB で graph を作らない `RETURN TRUE AS <name> ORDER BY <same name>` を使用。
補正 XML の必須 Boolean RETURN と bare alias sort を、宣言132・参照283から
706→709→外部条件712/713へ接続する。固定公式 XML の SHA-256 は
`24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f`。
両版の固定 UnicodeData/DCP と実 C scanner の kind・両 occurrence の byte span、
pre-plan AST の alias/sort 名、公開 Boolean 値を照合した有限の接続である。
ASCII `a`、U+03B1 U+0308 は両版で true 1行、U+10940 U+0308 は
PG18/Unicode16 で scan から42000、PG19/Unicode17 で true 1行。
先頭 U+0308 は両版 scan から拒否。合法な非ASCII alias を宣言して
別の未束縛名 `a` を参照する対照は、対応版の scanner/parser は成功し、
公開 planning は42000となる。これらの拒否コードは観測であり必須診断とは主張しない。

候補担当の実行とは別に、中央で統合 snapshot の PG18.7/Unicode16、
PG19.0/Unicode17 Bookworm の対象 SQL を各1回実行した。実 CSV は各6行、
`server_version_num` は180007/190000。CSV SHA-256 は順に
`e9aeef4f0f0ad273b3dc9f20b60447d2aae39487285625018d7a77bc4424a420`、
`580ed97658bfba264e3fcbe8255a23431292289b72eb14b76b8e5e4fd06e4c77`。
公式 XML・両 UCD/DCP・両実 CSV の checker が成功し、順序交換は受理、
欠落/同じ版の重複 CSV、欠落/重複した Unicode profile は拒否した。
focused Python は identifier bridge、XML EBNF、token boundary の3件が成功。
初回の unittest package 指定は import に失敗し、既存 script の selector 指定で実行した。
固定298、249/327、残78、1,072 site、既存 token/separator 指標、§5.2 partial は維持する。

この統合の product/test fingerprint は
`56f570c25bb2abb1e46b46e16ddac4fe8959a047aaa4ead830d026438d1c9156`。
別 C33 候補 `a31489d48b3a14200141bdb3b5088ab896d93b2a` は元 branch に保存したまま
今回未採用。その同一 module probe と private corpus の実行元は別 fingerprint
`d19c2ccedf1a1d5e7b868c89f366a82b416ba9195c95fd76dee22baa07b8c393` であり、
旧 `ca9585ad…`/`b7982d7a…` の Unicode 結果とともに、この新 snapshot へ転用しない。

### C8/C14–C9：compiled 混在3列（担当報告）

担当 `bef73bf6…` の `7985d3a…`/`ca9585ad…` での独立証拠に帰属し、中央再実行はない。
PG18/19 の compiled 混在3列で scalar program は非空4回/空0回。
native JSONB または `form_projected_tuple` の JSONB→numeric は `a` 列だけを適応し、
同じく4回/0回。scale4 exact wide、NODE、NUL STRING の有限対照であり、
hybrid、一般 tag 復元や全 membership を証明しない。
担当 bundle SHA-256 は
`46fd7793ec32cce2b8596b0441e92140b0ec06b88839b6b8d3b18bfab372025b`。

### C25/C31：exact intermediate の必須欠陥（担当報告・修正未採用）

担当 `de26d2c3…` は同じ `7985d3a…`/`ca9585ad…` の両 PG で、
整数だけの `(1/3)` を17個掛ける P の非ゼロ末尾係数を
`C^17`（`C=(10^1000-1)/3`）と独立に照合したと報告。
値は宣言 DEC(148072,17000) に収まるが、`P IS NOT NULL` や、
後から `10^617` 相当を掛けて `C^17/10^16383` に戻す形でも22003となる必須欠陥。
補正因子 R を先に掛けた対照は同宣言・独立期待に完全一致し、
16個/末尾ゼロ/未到達は成功。最終公開 adapter だけの問題ではない。
任意 GL04 の長 literal は根拠から除外し、両版の既存 observer と公開結果を区別した報告。
中央での再現・製品修正は今回なく、C25 修正は別 lane で未採用。P1 は未完。

### C33：stock host dispatch の有限分類（担当報告）

担当 `bef73bf6…` の clean `3afc1f1…`、PG18.7/19.0 Bookworm の実測に帰属する。
DB 既定 ICU `und` の SQL `Z<a` は false、明示 C は true だが、
必須候補の CASE alias sort は `Z,a`、発行 SQL は JSONB C comparator。
unit text MIN/MAX は明示 C で各行1値であり、複数行集約を証明しない。
U+1C89/1C8A は host ICU72/UCD15 の SQL lower に差がなく、
GQL case/NFC は PG 内蔵表を使う通常/埋込みNUL frame の独立対照に成功したとの報告。
拡張 ICU の `gql.uca_compare`、版一致による concat fastpath は別経路。
private corpus、同一 binary、gate、packaging の証明はこの実測に含めない。
製品 C・共通台帳・verdict・P2/P3 は変更せず、通常 Bookworm の4件 unverified、
各担当の partial と P1 未完を維持する。

## 再開点追記：C33 private ICU 完全 corpus と C8/C14–C9 混在結果（2026-12-23）

今回の文書更新の出発点は clean `7985d3a479e499b2fbd7e1e8ba50f37304d100fe`。
以下の C33 はこの担当自身の実行、C8/C14–C9 は coordinator 経由の別担当報告。
今回は再build・再実行・bundle 再公開をせず、既存本文と各 snapshot の帰属を保持する。

### C33：PG18 private ICU の有限経路確認

初期実験元は `9f4a11504d6429dfe962ef508bb8f474cf2f1f92`、product/test fingerprint は
`b7982d7a708aa32f8ab9f85448c03c82d304b4fe3873fce174c61700cfb7381f`。
stock PG18.7 Bookworm postmaster/host ICU72（PG UCD16、ICU Unicode15）を保持し、
拡張のみ private ICU76.1（Unicode/UCA16、CLDR46）へ絶対 library 引数と RUNPATH でリンク。
stock 公開 UCA は `0A000`、無計測 private build は有限対照に成功した。
固定 CLDR46 隣接例 `1CCEF 0062` / `1D419 0062` は同じ weight で、
host ICU72 直接比較が +1、private 直接比較と無計測公開 UCA が0。

別計測 build の実 `replay_property_concat` では U+1E0A の境界に対し
stock は ICU 利用不可で PG decomposition fallback が false、
private は ICU 境界 fastpath が true。U+0323 はどちらも境界ではない。
無計測の stock/private は、520個の非畳込み `LEFT(n.s,0)` を含む seam で
UTF-8 hex `e1b88ccc8741`、NUL 分割対照で `e1b88a00e1b88ccc87` と一致し、
固定 UCD16 の NFC 期待を満たした。初回の SQL carrier 指定誤りと、その後の
空 literal 520個が畳み込まれた経路は準備/別対照であり、fastpath 証拠には数えない。
ICU `und` の host SQL は `'a' < 'Z'`、無計測 GQL の
`RETURN 'Z' < 'a' AS v` は graph-aware flag 空で boolean true。
別計測の生成 SQL は `_compare_ordered_scalars` を使った。
`ORDER BY n.s` / `ORDER BY s` は GA04 のため最低適合の証拠から除外する。
PG Unicode normalization/case 委譲と一般生成 SQL の網羅監査ではない。
既存再現 bundle `private-icu18-repro.tar.gz` の SHA-256 は
`8757857980b56796dbe622b02d35ab9c2d6a9bdd72ca5bb976f49887f8cd261a`。

### C33：新 snapshot の private-ICU 別 lane

完全 corpus の実行元は `7985d3a479e499b2fbd7e1e8ba50f37304d100fe`、fingerprint は
`ca9585adcd24bcff1a07fc73a4cdb5ee89ec6dfa1f8fadda76c4a67f056c0291`。
PG18.7/private ICU76.1（16/46）と PG19.0/private ICU78.3（17/48）を専用 offline guest
で実行。stock postmaster/system ICU72 の byte hash は前後不変で、host Unicode15 と
server 同期 predicate false をそのまま記録した。通常 Bookworm や既存同期 lane とは別構成。
無計測製品の保存 binary と実 installed binary は前後で byte 比較した。
同一 backend にロードした別診断 module は実 collator の版を報告し、製品と同じ private
library/data path・hash への resolve を確認したが、同一 binary/同一 collator object ではない。
初回は診断 module の二重 `_PG_init` による GUC 重複で corpus 前に失敗し、
診断側だけ entry 名を変更して再実行した。製品 binary は変更していない。

固定 corpus digest、PG major/UCD、実 host 版、診断の ICU/UCA/CLDR を照合してから
試験用 wrapper の NFD tie 判定を有効化し、同じ実測情報に不一致な期待版の負対照も拒否した。
無計測公開 UCA の版固有 witness も0/-1を確認。過去の host +1 は別実行の帰属のまま。
変更していない `unicode.sh --server-only` の両版全出力は、
既存 `check_unicode(..., server_only=True)` にこの新 fingerprint で受理された。
UCA は元の corpus 生成/SQL 対照を再利用し、試験用 wrapper だけで別の版照合を行った。

| 実行件数 | PG18 / Unicode16 / CLDR46 | PG19 / Unicode17 / CLDR48 |
|---|---:|---:|
| normalization corpus 行 | 19,965 | 20,034 |
| normalization 比較/path | 399,300 | 400,680 |
| assigned scalar identity | 275,446 | 280,248 |
| full upper/lower 対象点 | 2,981 | 3,037 |
| Nd 対象点（4数値位置） | 760 | 770 |
| XID lexer case | 2,224,126 | 2,224,126 |
| UCA adjacent 比較 | 204,518 | 206,267 |
| 全 NFD tie 比較 | 25,199 | 25,432 |
| NFD 差分 | 20,876 | 21,109 |
| canonical equality 比較 | 59,895 | 60,102 |

両版とも実 SQL の UCS_BASIC 対照が成功。既存 full gate を通したとは主張せず、
通常 Bookworm の4件 unverified・verdict は変更しない。
製品 routing 全域、host 委譲全域、packaging、全回帰、全4構成 matrix は未確認。
既存再現 bundle `private-unicode-lane-repro.tar.gz` の SHA-256 は
`7d2c8add20306da95dc7fe645fc17fe89a8aaac62bb75342854e483bb7647ca1`。
両 C33 作業の専用 guest・scratch・生ログは清掃済み。

### C8/C14–C9：native 混在3列（担当報告）

担当 `bef73bf6…` の証拠に帰属する。基準は
`9f4a11504d6429dfe962ef508bb8f474cf2f1f92` で、上記 full lane と製品同 tree だが
別テスト snapshot。入力は
`MATCH (n:N),(:Dupe) RETURN n AS z,$measure*1 AS a,CASE WHEN n.flag IS NULL THEN $label END AS m`
と `:Absent` 対照。両 PG Bookworm で SQL storage 由来の独立 bag と公開結果を照合し、
各 NODE の重複2、1.2300 scale4、left の STRING payload hex410042 が2行、
right の NULL が2行、空入力0行を確認したとの報告。
計画は canonical `a,m,z` と preferred/positional `z,a,m` を分け、
material open NODE/nullable DEC(131076,4)/nullable framed STRING。
別計測では C14 native `result_receiver`、receiver projection NULL、4→4/0→0、
`form_projected_tuple` 0回。前後の無計測公開照合と区別し、
交換 SQL 型の `42804` は host 側の対照である。
bundle `mixed-return-boundary-9f4a115.tar.gz` の担当報告 SHA-256 は
`ca9c92940d8995b20140a3c4c6a65e682eff300dd66a4eb447707174a1c94b46`。
全 compiled/hybrid、全 membership/identity、名前付き MATCH whole-heading は推定せず、
GS03 の session NUL 拒否も今回の対象外。C8/C14–C9 は partial を維持する。

製品・台帳・既存4構成の版帰属・P1 partial は不変。
C16 候補 `4f63e523` は任意 GA04 の疑いで採用保留とし、今回統合しない。

## 再開点追記：C16 other digit と C26 NULL descriptor（2026-12-23）

出発点は clean `9f4a11504d6429dfe962ef508bb8f474cf2f1f92`。
C16 の `5c54fba6b885321a88c07743e4b16f8643cbc4f3` の直接親から
`2ac6453e696f48b2c3b351b79a28693d32a8e7ea` までの補正後 net のみを採用し、
候補の枝や merge は取り込まない。対象は `test/check_conformance.py`、
`test/conformance/{README.md,index.py}`、`test/sql/other_digit_bridge.sql` の4ファイル。
candidate net と中央の binary patch SHA-256 はともに
`32ccdf1a7bca33ba66e51e06ad4f89605b3c21db7f930ba26a534556f95dfecf`。

公式 BNF と補正の必須 RETURN 経路 629→664→665→671→673→778/782 と、
固定 UnicodeData16/17 の Nd 属性を結び、ASCII `5`、U+0665、U+104A5 の
実 lexer kind/byte span・pre-plan AST・公開値5を比較する有限証拠。
U+00B2 は非 Nd の別対照で、必須診断の証明ではない。
候補担当の実行報告とは別に、中央でも統合 snapshot の
PG18.7/Unicode16、PG19.0/Unicode17 Bookworm で対象 SQL を各1回実行し、
公式 XML、両 UCD と実 CSV に対する checker、および focused Python 2件を実行した。
実 CSV は各3行で SHA-256 は順に
`cdbf1a736a0dcd5153311d77509e2ffa0207985deff41be52c0786729e38603d`、
`ddcf4bc6c210f3e35753525cd0d22a143e2cd3a735ddd864449a32985fa30ede`。
欠落・重複した版の実 CSV は checker が拒否し、各行の server version と
Unicode version はそれぞれ `180007`/`16.0`、`190000`/`17.0` と一致。
これは旧 ID の補足と外部条件の小標本であり、全 Nd・他の数値位置・一般 prose は未証明。
固定298、249/327、残78、1,072 site と §5.2 partial は維持する。

C26 は別担当の原本/実装の限定調査に帰属し、新たな再現・製品修正はない。
§20.24 SR1 の元型コピー、GR1(c) の実 NULL、§4.17.3 の NULL membership 制約を区別。
NULL 性は descriptor の一部であり、§4.17.4.3 IW022 を結果 site にも独立再適用するか、
元側で保守的に特殊化しないかを決める規範の橋は未確定。SR1 partial を維持する。

この統合の product/test fingerprint は
`ca9585adcd24bcff1a07fc73a4cdb5ee89ec6dfa1f8fadda76c4a67f056c0291`。
旧同期 corpus は従前の
`b7982d7a708aa32f8ab9f85448c03c82d304b4fe3873fce174c61700cfb7381f`
snapshot に帰属し、新 fingerprint の同期合格には転用しない。
製品 C・共通台帳・verdict・P2/P3 は変更せず、全4構成 matrix は今回未実行。
P1 は未完。

## 再開点追記：C33 private ICU・C1/C2 rollback・C17/C4 simple CASE（2026-12-23）

出発点は clean `e6679a28bbd7077ed04cdd1a41b4b45b28b76e6c`、製品/test fingerprint は
`b7982d7a708aa32f8ab9f85448c03c82d304b4fe3873fce174c61700cfb7381f`。
以下はいずれも同基準の有限観測で製品差分はない。C33 はこの担当の実測、
C1/C2 と C17/C4 は coordinator 経由の担当報告であり、この中央での再実行ではない。

### C33：PG19 stock postmaster と拡張 private ICU

PG19.0 Bookworm の stock postmaster（Unicode17、host ICU72/Unicode15）を置換せず、
無改変 `pg_gql` だけを一時 ICU78.3（Unicode/UCA17、CLDR48）へリンクする
専用 guest の限定試行。初回の `-L` 指定は PGXS の先行 system library 検索により
ICU72 を選択し、`ucol_open_78` 未解決で拡張 load に失敗した。
準備を private shared library の絶対引数と RUNPATH に修正すると、
拡張 ELF は ICU78 を参照し、stock postmaster は ICU72 のまま。
stock `gql.uca_compare` の `0A000` に対し、無計測 private build は `00000`。
三段階の比較、NUL suffix、NFD 正準等価、NULL 伝播、異型 `22G03` の有限対照が成功。
固定 CLDR48 隣接例 `U+1F6D8 b` 対 `U+1F6DC !` は host ICU72 直接比較が +1、
private ICU78 直接比較と無計測公開 GQL 比較が -1（前者は Unicode17 新規）。
別の一時診断 build が実 collator の ICU78.3/Unicode17/UCA17/CLDR48 と、
同一 backend の host72/private78 共存を確認した。無計測公開結果とは区別する。

server の `unicode_version()`/`icu_unicode_version()` は17/15のままで同期 predicate は
false。現 `test/unicode/collation.py` は server ICU を参照し、この仮構成は既存 gate
合格ではない。全 corpus/PG18/全4構成 matrix は今回未実行、stock Bookworm の4件と
verdict は変更しない。採用前には `concat_nfc_boundaries` の一致時 fastpath を含む
host 委譲・生成 SQL 経路の監査、packaging/CI と両 PG の追加検証が必要。
再現一式は成果物として保存済み、SHA-256
`44baf72f0a648c0ce3b4dcfab71347eee4d168c19feaee3a63ee91bce3b919e8`。
専用 guest・scratch・生ログは清掃済み。これは stock 構成の合格ではない。

### C1/C2：同一 backend の graph 置換 rollback

担当は PG18.7/19.0 Bookworm で、古い active と保存 `$old` から SAVEPOINT 後に同名
graph を置換し新 active/`$new` を設定、ROLLBACK TO した。
PID・外側 XID・旧 OID/marker・Original 行が復元し、明示名と `$old` は回復する一方、
新しい pin/`$new` は `22G11`、COMMIT 後も無効。明示名の再選択で active のみ回復。
置換中は旧 pin が `22G11`。担当の専用 fixture/checker の観測で、
OID 再利用は強制していない。SQL savepoint は host 契約の観測であり ISO 全域の証明ではない。
C1/C2 は partial を維持する。

### C17/C4：単純 CASE 比較と未選択枝

担当は Cor.1 §20.7 SR2(g) について無改変製品と別計測 build を用い、両 PG Bookworm
各30観測を実施。`$p = 'fox'`、simple CASE、`NULLIF($p,'fox') IS NULL` と
各々を外側 CASE の未選択枝に置く例を、TEXT fox/cat/typed NULL と BOOL/typed BOOL NULL
で照合した。TEXT の直接値は順に written true/false/NULL、
simple true/false/false、NULLIF true/false/true、未選択はいずれも true。
BOOL の written/simple は非適合比較対照（GA04 未選択）で、未選択枝でも `42000`。
NULLIF は到達した material BOOL で `22G04`、typed BOOL NULL と未選択は true。
`gql.flag(q, graph)` は後付け型を受け取らず、別経路診断は全優先順を示さない。
scratch SHA-256 は
`a47e3827ca2278b952b8908e20d71e9dabe65e5c12e4d588f866a88649ebb192`。
旧 `e691098` 候補は無関係で採用せず、C17/C4 は partial のまま。

今回の変更は HANDOFF のみで、既存本文は履歴として保持。再run・構成設計は行わず、
製品/台帳/verdict/P2/P3 は不変。次は C33 の構成採用条件、graph rollback の残境界、
simple CASE の一般比較と診断優先順を分けて検討する。P1 は未完。

## 再開点追記：C30/C23 static exact CASE と C5 site default（2026-12-23）

出発点は clean `cbeed2f89d874583956a6c715c8218e28c3316e1`。
以下は coordinator 経由の担当実行報告と規範要約で、中央の再実行/原本再確認ではない。
両担当の製品検証元は `ba65b7493d66afaf8ebf0fda00fe9008ca650610`。
中央では C5 branch merge `43d49252392aaeec194d81de321f9ec705aa08ac` と同基準の
tree が `fa1891992bb6795b265a677a0e94314c4f9b9f4d` で完全一致すると git 照合した。
merge は採用せず、両件とも製品不一致/候補パッチはない。

### C30/C23：既知 exact session parameter の CASE

入力は `RETURN CASE WHEN $pick THEN $a ELSE $b END AS v`。
既知 exact session parameter `1.2`（scale1）/`1.2300`（scale4）の then/else は、
両 PG Bookworm で nonnullable DEC(131076,4)、公開値1.2000/1.2300（scale4）。
同尺度、および片枝を scale4 typed NULL にした nullable 型/NULL の対照も成功。
graph-aware flag 0 は補助で、必須性の根拠そのものではない。
担当の規範整理は §20.7 SR5/GR2→§22.18 SR2→非GV65 profile の
§22.19 SR4(d)(ii)(2) による static exact の最大尺度。
実 `choice_result_descriptor` は CLOSED mode だが、この例の全 static input は
static combination に一括到達し STATIC/CLOSED 双方が一致した。
mode と製品の GV65 サポート主張を同一視しない。
一時 observer で個別枝 site・planned result と JSONB→既知 exact frame の membership、
無改変製品で公開値を確認したとの報告。比較は別実行で、JSONB 汎用 tag 復元ではない。
担当試験は両 PG の SQL 指定2件が成功し、既定が動いたため isolation23/23、
TAP219/219 も実行済み。同期構成は実行していない。
row/MATCH/open dynamic arm、全尺度/精度、wide/hybrid は対象外、C30/C23 は partial。

### C5：有限 site/default 観測

担当の一時静的台帳（公式 XML の既知 SHA と既存 Cor.1 補正）は必須327 productions を
unary124/other185/opaque18 に分類。direct pair×方向807（入力535/出力272）は
optional arm 込みの構造候補で、全 runtime unverified。
規範整理では96→97は入力 default 可、97は常に単子ではなく明示 result、
100→101は単子の3出力継承（101入力は§14.2で explicit）、
101→107は§14.3 SR6の明示結果により joint default が抑止される。
実測した3 source は次の通り（Seed は2 node、Missing は0 node）。

```gql
ORDER BY TRUE RETURN TRUE AS z,FALSE AS a ORDER BY z DESC
ORDER BY TRUE MATCH (:Seed) RETURN TRUE AS z,FALSE AS a ORDER BY z DESC
ORDER BY TRUE MATCH (:Missing) RETURN TRUE AS z,FALSE AS a ORDER BY z DESC
```

両 PG18.7/19.0 Bookworm で graph-aware flag 0、公開1/2/0行との報告。
別の一時 plan dump は8 site×2時点×3=48行/PG の record/table/result/ordered/preference を比較。
匿名 MATCH 以降は空 heading でも明示の空 preference があり、root の preference なしと異なる。
終端は column preference z,a と ordered を含む material 型で、0行でも同じ型、
completion は empty binding table／no data。MATCH 等の省略結果の empty 型と
式の未指定 output も区別した。論理 SHA-256 は
`78dd4944d24865fc72eb620f66a7b1b61eab547719b648f42a0a8745c1a5e12c`。
実 dump は scratch のみ。一般 mixed input/explicit output mask、opaque/任意親、
全 site/実順序の閉鎖や新たな327/1,072 site の実行ではなく、C5 は partial。

今回の変更は HANDOFF のみ。中央では製品/test fingerprint が既存の
`b7982d7a708aa32f8ab9f85448c03c82d304b4fe3873fce174c61700cfb7381f` と不変なことを確認し、
再build/再実行/全4構成matrix は行わない。製品/台帳/verdict/P2/P3 は不変。
次の再開では static exact の有限 CASE と open dynamic arm、有限 site dump と
一般 default 閉鎖を分ける。下記の Cor.1 原本確認を保持し、P1 未完を維持する。

## C33 根拠追記：Cor.1 原本の確認（2026-12-23）

Project coordinator の読み取り専用確認報告に帰属する（この中央での独立再確認ではない）。
ローカル素材 `cor.pdf` は ISO/IEC 39075:2024/Cor.1:2026 の全26 PDF頁
（本文末21頁と裏表紙を含み、公開 preview ではない）。SHA-256 は
`c0cf666ab42fee6fc6c5d386f889a16777eb2acfd681c2d456bf6db307124c0a`。
`pdftotext -layout` の出力は既存 `cor.txt` と同じ SHA-256
`f86360917616fd0ec9d658d95701745b977a0700f49bd51692dd1f3b99d9c90a`。
本文 pp.15–16 の Minimum conformance 訂正は項目1の GC00/GC04 選択だけで、
次は implied feature relationships。全文に Unicode/UTS/UAX の変更はないとの確認により、
下記の旧時点の「Cor.1 Unicode 本文未確認」は今回解消した。

2024本体 §24.2(2), p.513 の要旨は、Unicode 13.0.0以上の特定版と、
同期する UTS #10・UAX #15/#31 を同じ適合主張に含めること。
製品の当該版との一致と内部 library の version 文字列の全一致は同一視しない。
異なるデータ版で要件を満たす証拠は新たに得ておらず、同期ゲート/対象プロファイルと
通常 Bookworm の4件 unverified は不変。同期成功は既存 snapshot/fingerprint に帰属し、
今回の変更は本文要旨の記録のみ。製品/台帳/verdict は変更せず、再build/再実行はない。

## 現在の再開点：C28 相関 EXISTS の補正後接続と C8/C14 hybrid 報告（2026-12-23）

出発点は clean `3072d84eec22a773ce5a1da39a76260e85a5927b`。
C28 候補 `a932d01685fbad3241807f59369a5ed4271ec3de` の直接親
`b805cd0cd8cd0acce021b5da9f0e945b781cc134` は中央基準と同じ tree
`788024db2e441a938cfaac81fabb86751b31aec0`。
補正 `860d81d70aa9071b8b4808ab4c368a2d79c4b410` までの net 差分だけを
`cherry-pick --no-commit` で採用し、この記録と一つの新しい local commit にまとめた。
旧 fixture だけの途中 commit、旧 merge、他候補の履歴は中央へ再適用しない。
候補 net は `formal/check_exists_scope.py`、`formal/test_exists_scope.py`、
`formal/README.md` の3ファイル +378。中央でも3ファイル内容と binary diff の
完全一致を確認し、diff SHA-256 は
`2f88e297a13b3e3f93da3a4e9e6c8e8bd2a9eb646ff021b2b1bebbfade1a8565`。

### C28：graph-aware flag と実 ID で相関を接続

旧 `a.i=1 AS first` は graph-free flag では見落とされたが、担当の PG18.7 による
`gql.flag(q,'scope_graph')` では `GA04|56`。旧 source の PG19 は再検証しておらず、
この旧 fixture を必須経路の証拠として採用しない。中央で旧 source を再実行した
という意味でもない。補正後は GQL 内の比較を除いた次の source を使う。

```gql
MATCH (a:Root)-[:Outer]->(), ()-[:Inner]->()
RETURN a AS root, EXISTS { (a)-[:Inner]->() } AS hit
```

SQL-created JSONB graph の公開 carrier は両 API とも `gql.node_value`。
2つの Root に Outer 辺、最初の Root だけに Inner 辺を作り、実 seed ID を
別 SQL table に保存して公開 `(root).id` と LEFT JOIN する。
外側の匿名 Inner pattern も同じ辺を見るため、非相関なら両行 true となる対照。
正しい結果袋は `(first,true),(second,false)` だけで、未知/NULL ID、
NULL Boolean、重複、欠落を拒否する。

担当報告の PG18.7/19.0 Bookworm × 両 API 全4組成功とは別に、
中央でも今回の補正後 net に対して以下を実行した。
`PYTHONPATH=formal python3 -B -m unittest test_exists_scope test_path_collector` は
6 tests/OK。`CONTAINER=/opt/homebrew/bin/container python3 -B formal/check_exists_scope.py`
は専用 TMPDIR の一時 instrumented copy と独立 guest で一度だけ実行し exit 0。
実版は PG18.7 `Debian 18.7-1.pgdg12+5`、PG19.0 `Debian 19.0-2.pgdg12+1`。
各版の同じ source の graph-aware flag は空、両 API の全4組で期待する結果袋と
map `(6,0,1,0),(7,-1,0,1),(8,-1,1,1)` を確認し、全正規化観測が一致した。
named `a` は別の local candidate 6 から外側0へ identity join、
匿名 edge/node 7/8 は外側 map を持たない。実 emitter の物理 alias と
`witnesses.g6_id OPERATOR(gql.=) g0.id` までを限定的に照合した。
一時 owner serial/物理 alias は論理 GQL 識別子や正式 producer scope ではない。
synthetic unit fixture は検証器の拒否試験であり C の実行証拠ではない。

PG19 build で `test/types.bc` の時刻が0.24秒先という make warning と
`Clock skew detected. Your build may be incomplete.` が出た。
clean/build/install の command と実 extension の対象観測は成功したが、
警告がなかったとは記録しない。追加の重複 build/対象実行はしていない。
runtime log SHA-256 は
`fccecbb0620de4adce30160bfd74f6becd3182881eeda30cd67f74085c834de6`、
unit log は `65378dcad145da2497120819bebfc3c46534dce9714ce064b3d809a56654aca2`。
C28/C2/SR22/SR23 の一般 scope、全 producer、全相関、whole-heading 比較可能性は
未証明。Lean jobs/恒久 source span や P2/P3 の達成を追加したものではない。

### C8/C14：同尺度 session DEC の hybrid 経路（担当報告）

基準 `3072d84` 上の並行担当報告であり、中央再実行/パッチはない。
`Reading` 3行、session parameter exact `1.2300`、CASE の到達しない520条件と
EXISTS を含む同尺度 `*1` の例で、terms=3135、`scalar_program=NULL`、
`wide_result_sql!=NULL`。前回の compiled program の例とは区別する。
scratch marker は非空で6回（4 material/2 NULL、独立要求2回）、空入力0回。
復元後の無marker実行も両 PG で成功したとの報告。
planned 型は nullable DEC(131076,4)、SQL 公開値は2×1.2300/1×NULL と空対照。
公開 numeric を再frameした membership は別実行の照合で、同時捕捉ではない。
未選択 EXISTS は未達、単独到達対照は `22012`。両 PG の graph-aware flag は空
という担当観測であり、それだけで必須性を証明しない。
規格本文/Cor.1 の直接再確認はなく、他 hybrid、異尺度、一般 JSONB、
C8/C14 全体の閉鎖を意味しない。partial を維持する。

製品/台帳/verdict/P2/P3 は変更せず、今回の変更は上記 formal3ファイルと
HANDOFF だけ。Unicode product/test fingerprint は実行前後とも
`b7982d7a708aa32f8ab9f85448c03c82d304b4fe3873fce174c61700cfb7381f` で不変。
同期 suite 成功の実行元は下記の clean `50b8351` snapshot のままであり、
今回新たに実行したとはしない。Unicode suite/全4構成matrix は再実行していない。
通常 Bookworm の C33 4件 unverified、Cor.1 Unicode 本文未確認、P1 未完を維持。
次の再開ではこの有限の相関接続と一般 scope/名前生成の残件を分ける。
専用 guest・一時 instrumented copy・build・生ログ・今回の専用 TMPDIR は清掃済み。
既存 buildkit/他 guest/image は非操作。main/push/PR/tag の操作はない。

## 前回の再開点：C16 parameter の限定接続と C8/C14 報告、C33 同期追試（2026-12-23）

出発点は clean `f11e9d63a8245e4edca0300ef6ebbfd49b6315ca`。
C16 候補 `91b658ec2166fa6d1ee33684b3d1cd99b90864bc` の直接親
`263942599995a4f1abefbaf5169411048b52778f` と共通基準 `ac0187b` は tree
`ccca8b90127e98c42a4db620885e23c16be75b32` で一致することを中央でも確認した。
候補 commit だけを `8214b2611abafc94fcfa093d9311b7b752d14a09` として採用し、
先行 merge や旧候補は再適用していない。
対象は `test/check_conformance.py`、`test/conformance/{README.md,index.py}`、
`test/sql/query_minimum.sql` の4ファイル（+145/-4）。採用時の4ファイル内容と
binary diff は候補に完全一致し、diff SHA-256 は
`0b545441c57c075f247738523d4c37790fe2f3b382420a4662b12ff04caf95d6`。
その後 README の再現例だけを、サーバの OS user が専用 `mktemp -d` に作る
CSV と監査後の清掃を示す例へ調整した。これは候補パッチの採用と区別する。
C33 runner/docs、C9/C28/C1、製品、既存 verdict は保持した。

### C16：U+0301 parameter の XML・C token・公開値

補正 XML の必須整数 RETURN の経路は 459→460→715→621→707→710→713。
713 の外部 `identifier extend` atom に U+0301 だけを与え、
同じ `RETURN $́ AS v` の実 token
`parameter:6:7:10:24cc81:cc81`、pre-plan AST `P[́]`、
整数パラメータの公開値5を接続する。CSV の `public_value=t` は値5との比較結果。
U+0378 は lexer/公開要求とも `42000` を確認するが、不適合入力にこの診断が
規範的に必須という主張ではない。両公式 UCD では U+0301 は
Continue=true/Start=false、U+0378 は両方 false。
単一の外部 atom を与えた有限導出で、一般 XID/prose 条件を証明しない。

候補担当の報告は Bookworm PG18.7/19.0 の `query_minimum` 各1/1、
Python37件、公式 BNF 監査・変異拒否・両生成 header の UCD 照合成功。
中央では採用 commit の独立 snapshot を各 Bookworm guest に build/install し、
fresh database の `psql -Xq -v ON_ERROR_STOP=1
-v parameter_evidence=/evidence/parameter{18,19}.csv -f test/sql/query_minimum.sql`、
続いて `make -s -f Makefile.pgxs installcheck REGRESS=query_minimum ISOLATION= TAP_TESTS=`
を実行した。両方 `# All 1 tests passed.`。
実 CSV は両方とも候補報告と同じ SHA-256
`4085d599fe3addfeefd79b924f2b4c00c0fa1f8011e3e5f18f3d2c466781a90f`。
公式 BNF を独立取得し、SHA-256
`24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f` を照合して
`index.check_extended_parameter(grammar, [parameter18, parameter19])` が成功した。
中央でも固定 UCD16/17 の上記2文字の分類を直接確認した。
中央の `python3 -B test/check_conformance.py` も37/37成功した。

固定 corpus 298、XML 249/327・残78、非production site 1,072、
既存 token/separator 指標は更新しない。旧 corpus/report の全再生成は今回の中央では
行っていない。§5.2/C16/P1 は partial。

### C8/C14：session 束縛 DEC の通常/compiled 経路（担当報告）

coordinator 経由の並行調査報告であり、中央再実行ではない。製品/テストの候補はない。
`Reading` 3行の `CASE WHEN n.k IS NULL THEN NULL ELSE $measure END` に `*1`、
session 束縛 exact `1.2300` を与えた。wide 形は到達しない
`WHEN n.k IS NOT NULL AND FALSE THEN $measure` を520個加えたもの。
planner terms は通常7/wide3,127、通常は非program、wide は compiled program で
hybrid ではない。担当は実 `emit_scalar_frame_result` と evaluator を scratch 計測し、
両 PG で nullable DEC・radix10・precision131076・scale4、
1.2300 の2行と NULL の1行、空入力0行を確認した。
元 numeric を再frameして型 membership を照合した有限証拠で、別実行の照合であり
型と公開値の同時捕捉ではない。通常の unit fixture や JSONB のタグ復元と混ぜない。
計測復元後の既存 `query_binding_tables` は両版各1/1との報告。
規格本文/Cor.1 の直接照合はなく、一般 constructor/consumer 接続を証明しない。
C8/C14 は partial のまま。

### C33：新 fingerprint の同期追試

`f11e9d63` の opt-in `tools/test-unicode-sync19{,-guest}.sh` は
Bookworm test-base の隔離 guest 内に固定 checksum の PG19.0/ICU78.3 を構築する。
host/image/stock Bookworm を変更せず、既存 `TEST_BASE_IMAGE` 経路と
`unicode.sh`/`check_unicode` を使う構成のみの追加。
旧 source fingerprint
`88a419d5105a91725cebb50e9cde7fef1019e1aaf567a08d629585ac82a943e6` では
PG18.7 Trixie/ICU76.1 と PG19.0/ICU78.3 の完全 suite が成功したが、
新 SQL を含む今回の fingerprint は
`b7982d7a708aa32f8ab9f85448c03c82d304b4fe3873fce174c61700cfb7381f`。
旧結果を転用せず、clean `50b835165aaa4d43035f7d7f97e344cd717c15c0`、
tree `7f461d8f6e865c27fe80c89deb3ddd4a6a828aaf` の独立 `git archive` snapshot を用い、
この fingerprint で各同期 suite を一度ずつ並行実行した。両方 exit 0。
実行前後の現 worktree と snapshot の fingerprint も照合した。
今回の追試結果追記は HANDOFF のみで、実行入力の fingerprint を変えない。

PG18 は既存 `pggql-test-base:pg18-trixie`、image ID
`c0652258aaf97aee46d57ee378641bde990fe2b1c2abe39da7768839e6ca8b15` の
専用 guest（2 CPU/4 GiB）で extension を build/install し、
`runuser -u postgres -- sh test/conformance/unicode.sh /ucd` を実行。
実版は `PostgreSQL 18.7 (Debian 18.7-1.pgdg13+5)`。
PG19 は既存 `pggql-q196-resume:19-bookworm`、image ID
`27e3056f9f86a31dfb809daab5531fbc36f2b35674f23e34fb9d029e0d00f074` を再利用し、
同 snapshot から
`CONTAINER=/opt/homebrew/bin/container TEST_BASE_IMAGE=pggql-q196-resume:19-bookworm
sh tools/test-unicode-sync19.sh "$DATA17"` を実行した（4 CPU/5 GiB）。
runner の固定 PG19.0/ICU78.3 source を専用 guest に構築し、`ldd` でも
postgres が一時 install 先の `libicui18n.so.78`、`libicuuc.so.78`、
`libicudata.so.78` を使うことを確認。
host/image/通常 Bookworm の package は変更していない。

UCD16/17・CLDR46/48 の5入力ずつを公開元から今回の専用 TMPDIR に取得し、
下記既存表の各固定 SHA-256 と一致。生成 XID header の照合、公開 UCA の
重み・NULL・U+0000・正準等価対照を含む完全 mode で、server-only ではない。

| 今回の同期構成 | normalization rows / identity scalars / full-case points / decimal digits / XID lexer cases | CLDR root 隣接 / tertiary ties・NFD差 / canonical equivalence |
| --- | --- | --- |
| PG18.7 Trixie、Unicode16、ICU76.1、CLDR46 | 19,965 / 275,446 / 2,981 / 760 / 2,224,126 | 204,518 / 25,199・20,876 / 59,895 |
| PG19.0、Unicode17、ICU78.3、CLDR48 | 20,034 / 280,248 / 3,037 / 770 / 2,224,126 | 206,267 / 25,432・21,109 / 60,102 |

両方の suite 部分を変更していない
`check_unicode(suite, major, "b7982d7a708aa32f8ab9f85448c03c82d304b4fe3873fce174c61700cfb7381f")`
へ渡して受理された。PG19 は runner 自身の受理に加え、出力から suite を独立抽出して
同じ既存判定器でも再確認した。suite SHA-256（`PostgreSQL` 行から
`Unicode suite complete` の末尾改行まで）は PG18
`b3a1daf2666c18fb8844db5f25d9bc25e026e38cd36022edba590f64807ea418`、
PG19 `078ab1188ffe20adf8ae280ddef7908690f74681be84d4a4892179d89ce37045`。
build/runner 出力込みの log SHA-256 はそれぞれ
`70143c88ac2fca1fba8de93c8fc286fbed65c97a7cdd7c7290b67eec93d53e2b`、
`6e7db20f620d873600e7ac4404f052f988c8103052fcf2a8eeefa52c0b9e69e7`。
専用 guest は終了・削除され、今回の source copy・build・固定入力・CSV・生ログと
専用 TMPDIR も清掃済み。既存 buildkit/他 guest/image は非操作。

通常 Bookworm の `24.2:2.version`、`24.2:2.UTS10`、`24.2:2.UAX15`、
`24.2:2.UAX31` は unverified、Cor.1 Unicode 本文は未確認のまま。
全製品4構成matrix/完全台帳は繰り返さず、P1 完了・1.0.2 完了とはしない。
次の再開では、この同期構成での suite gate 成功と、通常 Bookworm の主張版・構成方針、
残る規範本文・P1 全規則の証明を分ける。製品不一致を新たに再現した作業ではない。

## 前回の再開点：C27 COUNT NULL と C31 文字列 operand の限定報告（2026-12-23）

記録の出発点は clean `d7b82886c49139c67806fba8dc8359a8af88725c`。
以下は並行調査担当から coordinator 経由で受領した報告であり、この中央での
再実行・原本の直接確認ではない。両調査とも製品/テストの候補 commit はなく、
旧候補は取り込んでいない。今回の変更はこの引き継ぎ記録だけ。

### C27：COUNT の NULL operand

担当（session `bef73bf6…`）は PG18.7/19.0 Bookworm で、既存
`pg_gql_test_count_operand_site` に scratch 限定 NOTICE を加え、
`NULL`、`(NULL)`、`ALL NULL`、`ALL (NULL)`、`DISTINCT NULL`、
`DISTINCT (NULL)` の COUNT operand を直接観測した。
6形とも nullable BOOLEAN DATA、root `default_null_type=1`、
`comparison_null_type=NULL`。COUNT 結果の INT64（ID059）や値0からの推測ではない。
担当は SR67(b) の IA014 受理から ID085 へ至る実装経路として整理した。

`COUNT(ALL NULLIF((NULL),'ant'))` と DISTINCT 版では、比較 occurrence は
SR67(a) による nullable STRING、NULLIF の独立した結果 occurrence は既定 BOOLEAN。
CASE の観測例は結果が nullable EXACT NUMERIC で、NULL 原子一般の証明ではない。
既存 `test/sql/query_minimum.sql` の `count_null_operand` と `test/types.c` helper が
既に当該形を含むため追加回帰はない。両版とも scratch 11観測/版、無計測
`query_minimum` は初回・最終に各1/1成功したとの報告。
2024本体の SR67 整理は coordinator による直接確認に帰属し、担当による原本の
独立確認と Cor.1 の該当変更は未確認。既存 IA014/ID085 の記述を COUNT 一般へ
拡張せず、C27 は partial を維持する。

### C31：比較前の文字列 operand 拒否

担当（session `de26d2c3…`）は同じ基準の隔離 worktree・PG18.7/19.0 Bookworm で、
open graph の BOOL property に
`MATCH (n:Probe) RETURN UPPER(n.bad) = 'FOX' AS v` を実行した。
必須 fold を含む例で flag は空。担当は、実装が選んだ任意の型修復経路で文字列 operand の
候補が成立せず比較前に拒否されたものとして整理しており、flag 空だけを根拠にしない。
無計測の最終 libpq probe は両版 exit 0、当該要求は `PGRES_FATAL_ERROR`・0行、
SQLSTATE `22G03`、Status detail/current 一致、completion notice なし。
対照の `UPPER(n.good) = 'FOX'` は true、欠損値は NULL で、
いずれも `00000`・completion notice ありとの報告。

追跡経路は `plan.c` → `gql._property_string_case` → `check_property_string` →
`gql_status_detail` → `pggql_client.h`。別の scratch 計測では BOOL/STRING が
`request=1`、NULL は当該関数に到達しなかった。最終無計測 probe と区別する。
直の `n.bad = 'fox'` の `22G04` は GA04 のため必須経路の証拠から除外した。
§20.23 の operand 静的条件、§4.14.4 の実装修復、§19.3 の比較値対は分け、
Cor.1 のコード整理は担当の分類に帰属する。新たな本文確認を主張しない。
probe SHA-256 は
`8442fb76a709bdfb87e7665d035467429975c0b93c542ed5b4056216ce39314b`、
生ファイルは清掃済み。全比較・他の必須 `22G04` 発生点・同期環境の証明ではなく、
§4.9.2 D5/C31 は partial を維持する。

製品・試験・構成・verdict は変更せず、P1 は未完。中央では PG 再build・再実行も
全matrixも行っていない。既存 C33 の実行元 source/fingerprint と、その後の
test file 変更による fingerprint 差の帰属は下記のままで、今回の合格へ転用しない。

## 前回の再開点：C16 型記述子の記述経路と暗黙型（2026-12-23）

候補 `cadaf6a7af8e62963bdd8848bebc629971835d86` の直接親
`c6b929ff802f334c6ec4c2de28aa75e9f96d396e` と共通基準
`b6631c459e688f0bd0fe77ab34709eb9685b11d4` は tree
`61b3d377ba2cc7f46af89d78b595fd0219d3c04e` で一致。
C33 記録 `af30472473802e34cf603661b169e1f6a20e97df` の上へ
`920e5ae914659fc0dfc33eb3b106b8191091b34a` として候補 commit のみを採用し、
先行 merge や旧候補は再適用しなかった。
対象は `test/check_conformance.py`、`test/conformance/{README.md,index.py}`、
`test/sql/query_minimum.sql`、`test/types.c` の5ファイルのみ（+128）。
候補の binary diff SHA-256 は
`7b61375e87f1fde944939cd765868aac72bc6b6d365a56dfa4ed2bf718d51d70` で、
採用後の5ファイル内容と binary diff は候補に完全一致。
製品コード・formal・既存 verdict・separator/C9/C28/C1/C33 は保持した。

現在の corrected XML と既存 scope 台帳の組合せでは、10 IDの直接親は
359←47/357/403/414/416/427/478、361←359、362/363/368←361、
369/377←368、370←369、371←370、373←371/372。
359 の7つの記述親と372は全て excluded。359自体が required に分類されていても、
10 IDに至る必須の written-type 入口がある証拠にはならない。
required 473から参照される427の GA06 分岐、GA05 CAST、GQ09 typed LET、
必須の暗黙型の意味義務は混同しない。
`check_descriptor_scope` は10 IDの ordinal/name・直接親と excluded scope を守り、
親追加や required 化を拒否する。XML単独で prose/feature 判定を再認定していない。

永続回帰は型を書かない `RETURN TRUE AS b, 'hi' AS s, 1e0 AS f` について、
unit・2行 MATCH・空 MATCH の planned family/nullability/scale を比較する。
2行/空 MATCH の `gql.request` 公開値/行数と `gql.flag` が空であることも検査する。
これは暗黙型の有限 witness であり、written-type 導出や一般的な型記述子・意味論全体の
証明ではない。

候補担当の報告では PG18.7/19.0 Bookworm の `query_minimum` は候補前後とも各1/1、
`python3 -B test/check_conformance.py` は36/36。公式 BNF 固定SHA
`24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f` と実298/301 CSVを用いた
XML監査で旧 runtime/token/site/group/token-occurrence の hash は不変。
separator 入力とコードは不変だが、別 separator report は再生成していない。

中央では採用 commit について、両 Bookworm guest で各
`make -s -f Makefile.pgxs installcheck REGRESS=query_minimum ISOLATION= TAP_TESTS=`
を再実行しそれぞれ `# All 1 tests passed.`。
`python3 -B test/check_conformance.py InventoryTests.test_descriptor_scope_rejects_written_required_parent`
も成功した。公式BNFを独立取得して上記SHAを照合し、
`descriptor_profile` を実行して10 ID・直接親・scopeの限定監査が成功。
中央は候補担当の全36テストや実CSV付き全XML監査を再実行していない。

旧 program 298、XML必須production 249/327・残78、非production site 1,072 と
旧 token 指標は変更しない。§5.2/C16/P1 は partial。
製品・verdict は変更せず、4構成matrixは実行していない。
採用後の source fingerprint は
`88a419d5105a91725cebb50e9cde7fef1019e1aaf567a08d629585ac82a943e6`。
下記 C33 corpus は test file 変更前の fingerprint に対する結果であり、
この新 fingerprint の完全同期 corpus を今回再実行したと主張しない。
中央の独自 guest・一時入力・生ログは削除済み。

## 前回の再開点：C33 公開比較と同期 corpus（2026-12-23）

検証した clean source は `b6631c459e688f0bd0fe77ab34709eb9685b11d4`、
現 `tools.iso_coverage.fingerprint()` は
`76eee65e65a0f7048d333e49e5a8d39eea2fe1d59b20a334d4a0b1bf822d1acd`。
`git archive` の一時 copy と実行前後の現 worktree でも同じ fingerprint を確認した。
以前の別 commit の結果の転記ではない。製品・構成・判定は変更していない。

通常 Bookworm の PG18.7/19.0 に現 extension を独立 guest で build/install。
各新規 UTF8 database で `gql.uca_compare` に `gql.pack_property_scalar(convert_to(...,'UTF8'))`
を渡す3対 `('a','b')`、`(U&'\00E9',U&'e\0301')`、`('a','A')` は、
全6回が SQLSTATE `0A000` と
`GQL UCA comparison requires Unicode 16.0 with CLDR 46 or Unicode 17.0 with CLDR 48 root data`
を返した。どちらも server/ICU Unicode はそれぞれ16/15、17/15で同期 false。
実装 `uca_root_collator` の ICU Unicode/CLDR 条件に到達した公開 SQL 関数の観測で、
すべての UCA 入力の検査でも、これだけで最低適合違反を断定するものでもない。
別に `gql.request` の
`RETURN 'Z' < 'a' AND '\u00e9' <> 'e\u0301' AS hit` は両版で true。
これは既定 UCS_BASIC の限定比較例であり、UCA 比較成功の代用ではない。
最初の probe は guest で `/dev/stdin` を再openできず権限エラーとなり、`psql -f -`
のstdin継承に変更して実行した。使用SQLの SHA-256 は
`efa7681f243c1ffc2c9fa1f87591c5f35ef716e7b66680d3d57d000b878e7f0f`。

同期版では上記と同じ source fingerprint で
`sh test/conformance/unicode.sh /ucd` の完全 mode を別 guest で実行し、
各ログの suite 部分を現行 `check_unicode(text, major, fingerprint())` で照合した。
版・固定入力 digest・全出力件数・同期を含む両検査が成功。server-only ではない。

| 構成 | normalization rows / identity scalars / full-case points / decimal digits / XID lexer cases | CLDR root 隣接 / tertiary ties・NFD差 / canonical equivalence |
| --- | --- | --- |
| PG18.7 Trixie、Unicode16、ICU76.1、CLDR46 | 19,965 / 275,446 / 2,981 / 760 / 2,224,126 | 204,518 / 25,199・20,876 / 59,895 |
| PG19.0、Unicode17、ICU78.3、CLDR48 | 20,034 / 280,248 / 3,037 / 770 / 2,224,126 | 206,267 / 25,432・21,109 / 60,102 |

両方とも `Server Unicode ..., ICU Unicode ..., synchronized: t`、
`UCS_BASIC vs ICU host: passed`、`Unicode suite complete`。
PG18 は既存 `pggql-test-base:pg18-trixie` image ID
`c0652258aaf97aee46d57ee378641bde990fe2b1c2abe39da7768839e6ca8b15`。
PG19 同期 image は手元になく、Bookworm の隔離 guest 内に ICU78.3 と PG19.0 を
source build した新しい試験構成で、旧同期 binary の再利用ではない。
PG は `--with-icu --without-readline --without-zlib`、LLVM/TAPなし。
`ldd` でpostgresの i18n/uc/data が一時 build の `libicu*.so.78` を指すことを確認。
公開 PG source SHA-256 は `a89fd70efbad6a08c7dbed8d4872e3af30170d9e5ca9dc7906523be95b4e692d`
（PostgreSQL公式 `.sha256` と一致）、ICU source は
`3a2e7a47604ba702f345878308e6fefeca612ee895cf4a5f222e7955fabfe0c0`
（Debian掲載 `.dsc` の SHA-256 と一致；署名を独立検証したとの主張ではない）。
PG19 source build時に bison/flex/m4 不足と bison の固定m4パスを解決するため、
Bookworm の bison 3.8.2、flex 2.6.4、m4 1.4.19 を guest 内の一時場所に展開し、
`BISON_PKGDATADIR` と `M4` を指定した。共有 package は交換していない。

公開 Unicode UCD と CLDR の固定入力 SHA-256 は以下の通り。

| 入力 | 16.0 / CLDR46 | 17.0 / CLDR48 |
| --- | --- | --- |
| DerivedCoreProperties | `39d35161f2954497f69e08bdb9e701493f476a3d30222de20028feda36c1dabd` | `24c7fed1195c482faaefd5c1e7eb821c5ee1fb6de07ecdbaa64b56a99da22c08` |
| NormalizationTest | `d811971453e7075e1ad56fb1b301eece5aa80757b81f6156e74a1bfb3ae5ceb1` | `5019ffd530751a741900c849c0e010332f142a3612234639bd200b82138a87db` |
| SpecialCasing | `8d5de354eef79f2395a54c9c7dcebbaf3d30fc962d0f85611ea97aa973a0c451` | `efc25faf19de21b92c1194c111c932e03d2a5eaf18194e33f1156e96de4c9588` |
| UnicodeData | `ff58e5823bd095166564a006e47d111130813dcf8bf234ef79fa51a870edb48f` | `2e1efc1dcb59c575eedf5ccae60f95229f706ee6d031835247d843c11d96470c` |
| CLDR collation | `f1c8db88e40e6500bfe543dc6c7397be08479905aa79187afb760b9d56284849` | `a409a9253563c2062cf7df0834b8afe18e4c1d68ee30990ce30fc3723b7a8b43` |

同期 suite ログ SHA-256 は PG18
`8703a14c8073d3b2355d924b21d2319d6847b2a143d88428a58bd81f6f822964`、
PG19 `3ceec6a6fe75858d1463eed746c81f0b0f23443ff5065fecb899965ef9d6fb1f`。
一時 guest と source・入力・生ログは削除済み。
この結果は同期構成で `24.2:2.version`, `24.2:2.UTS10`, `24.2:2.UAX15`,
`24.2:2.UAX31` に必要な現行の Unicode suite gate を満たす証拠であり、通常 Bookworm の
4件を pass にしない。完全台帳/全製品4構成matrix は今回実行していない。
2024本文が求める単一主張版と同期仕様を、内部libraryが同版でなければ自動違反と
同一視しない。Cor.1 Unicode 本文は未確認。Bookwormでの主張版と同構成を維持する
方針、同一主張版での実動作の網羅的実証は引き続き必要。P1は未完。

## 前回の再開点：C16 separator skip interval の限定接続（2026-12-23）

中央の clean `accfdf6d64b3687139af48d24a6d0b4c1a0f3fd2` から、その直接の子である
`bc389e764017279e920ca4943abefc55701a199b` へ fast-forward した。
採用は `test/check_conformance.py`、`test/conformance/{README.md,index.py}`、
`test/sql/query_binding_tables.sql` の4ファイルのみ（+319/-4）。
元候補 `1dbe2441e020d7339f930f0c6fc90b7c71a77f81` の直接親は
`df387c53412dc6ff743413dabb64242a9625a055` で、共通基準 `d5cf1d7` と tree
`2566db71e3dc913f2d30f52452766d85d2fdf1c0` が一致する。
中央でも候補の4ファイル内容と binary diff の完全一致を確認した。
候補側の旧 revert 履歴や `ac0184951bfe5ddb211cbf5dd5df66cb7d7d9268` は再適用せず、
C1/C9/C28/directory/C33 の記録、製品コード、formal、verdict と構成方針を保持した。

永続 fixture `$separator_occurrences$` は12入力で、空白・隣接/複数行/UTF-8
bracketed comment の必須成功5、LF終端 `//` の GB03 成功1、CRLF終端 `--` の
GB02 成功1、EOF終端 `//` extension 成功1、parse拒否1、lex拒否3を分ける。
GB02 は transaction 内だけ有効化し、成功例の実 feature flag を照合する。
lex成功9入力の実 token 前後 cursor に由来する非空 gap は30行で、
29行を補正XMLの separator/comment/whitespace 導出へ接続し、
残る1行は任意の EOF extension として未証明のまま区別した。
EOF終端 `//` を規範の newline witness に含めず、空 gap と lex拒否 prefix も数えない。
有限の whitespace/comment body/newline を外部 prose atom として実体化した
限定接続であり、一般 Unicode・prose・任意長コメントや完全tokenization、
C parser全体との対応を証明したものではない。

検証セッション `d9b84517-4ccb-438e-a652-b4c68714c6b1` の保存報告
`files/separator-integration-verification.md` による再現結果は以下。
この中央で PG・実CSV・XML監査を重複実行した結果ではない。
採用 commit を build/install した PG18.7/19.0 Bookworm の両方で
`"$(pg_config --pkglibdir)/pgxs/src/test/regress/pg_regress" --inputdir=test --outputdir=/work/regress query_binding_tables`
が各1/1成功（`# All 1 tests passed.`）。
`python3 -B test/check_conformance.py` は35/35成功。
別の fresh database で保存済み基準 SQL と採用 SQL を実行し、旧 runtime/token CSV の
基準・採用間の byte 一致と、両 PG 間の runtime/token/separator CSV 一致を確認した。
公式 BNF（SHA-256 `24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f`）
と両 PG の証拠による `index.check_derivations` は基準・採用の両方で成功。

| 証拠/報告 | SHA-256（検証担当の記録） |
| --- | --- |
| runtime CSV、基準/採用・両PG同一 | `8113f528ab37a132aeb8d6727d7103d53730242b9ac15bc7358e0701fd1ed0c0` |
| token CSV、基準/採用・両PG同一 | `329694db7464fb6cf83a279170e369697f5f83861e522259dbb1a772c77b40ce` |
| separator CSV、両PG同一 | `5d96509bd1b718240dca1decb3dbbe088414bc9be76b2be00653c450bd8db7f8` |
| separator report | `8c07d5fe9abe350e35096ecb1950767b80ba5d0bd2a9b32649c2e9120abe0c80` |
| 旧 operator report、不変 | `51a28bef39abd5747c0171403ca72a4559c4509e0867eb77068364d170379f6c` |
| 旧 required-site report、不変 | `00a4e3f672a593105c473582e8a8dbf82ef6ddb48832baa29688ff3d8de67fa7` |
| 旧 syntax-group report、不変 | `d9190c57e3ca5e4edd927517425565caab150153dcbfd261c4229be9572fc372` |
| 旧 token-occurrence report、不変 | `62fb71b8298ffd497febf007ea37e047c1bc34c5803c40dfcb7cc26ecc159c1a` |

担当は実CSVの欠落・重複・未知source、public state、feature、token state、
trace破損、lex拒否prefixへのtrace偽装の8変異を全て拒否した。
中央での限定再実行は
`python3 -B test/check_conformance.py InventoryTests.test_separator_gap_uses_corrected_xml_and_bounded_prose InventoryTests.test_separator_fixture_extraction_is_strict InventoryTests.test_separator_csv_preserves_crlf_source`
の追加3テストで、3/3成功。実CSV変異の中央再実行ではない。

旧 program は298入力（受理229/拒否69）、XML必須production は249/327・残78、
非production site は1,072（別にproduction 327行）のまま。
旧 token 指標も301 source・2,581 occurrence・1,361 skip interval・293 EOF・
lex拒否8のままで、新しい gap 29/30 を既存の分子/分母に加算しない。
§5.2/C16/P1 は partial。C33の版不一致と4件unverifiedも不変。
一般 Unicode/prose、PDF/台帳索引、Cor.1 Unicode 本文、4構成matrix は今回未検証。
検証担当は独自 guest/instance と専用TMPDIRを削除済みと報告した。
中央の追加テスト用TMPDIRも削除済み。既存環境の変更、main/push/PR/tag は行わない。

## 前回の再開点：C33 Bookworm Unicode 版境界（2026-12-23）

調査基準は clean `d5cf1d785c74f7ca57101d53ddf2a7794001f6bc`。
製品・構成・台帳の判定は変更していない。
独立したネットワークなしの一時 guest と一時 PostgreSQL instance で、通常 image の
`unicode_version()`、`icu_unicode_version()`、ICU 実 API および package を照会した。
ICU の UCA は `ucol_open("root")` / `ucol_getUCAVersion` による値。

| image | PostgreSQL | server Unicode | ICU package / ICU Unicode / CLDR / UCA | server と ICU Unicode |
| --- | --- | --- | --- | --- |
| `pggql-q196-resume:18-bookworm` | 18.7 | 16.0 | 72.1-3+deb12u1 / 15.0 / 42.0 / 15.0 | 不一致 |
| `pggql-q196-resume:19-bookworm` | 19.0 | 17.0 | 72.1-3+deb12u1 / 15.0 / 42.0 / 15.0 | 不一致 |

image ID は順に `8cff7193561607aea7c9567d92868fc0cafad654d063aa5c36b707b07edcab16`、
`27e3056f9f86a31dfb809daab5531fbc36f2b35674f23e34fb9d029e0d00f074`。
両 postgres の `ldd` は ICU 72 の i18n/uc/data を示した。照会 SQL は
`SELECT current_setting('server_version'),getdatabaseencoding(),unicode_version(),icu_unicode_version(),unicode_version()=icu_unicode_version()`。
各 instance は UTF8、localhost 無効・専用 socket、検査後に停止・削除した。
同 image の ICU API から ICU 72.1、Unicode 15.0、CLDR 42.0、UCA 15.0 を取得した。

PG18 は `unicode_xid.h`、PG19 は `unicode_xid_17.h` を選ぶ。公開 UCD の
`DerivedCoreProperties.txt` 16.0 と17.0を取得し、
`python3 -B tools/gen-unicode-xid.py --check < "$file"` で対応する tracked header の
byte 一致を確認した。入力 SHA-256 は順に
`39d35161f2954497f69e08bdb9e701493f476a3d30222de20028feda36c1dabd`、
`24c7fed1195c482faaefd5c1e7eb821c5ee1fb6de07ecdbaa64b56a99da22c08`。
これは生成元の一致であり、実 lexer の全 XID 動作や他の Unicode 義務の再検証ではない。

中央 coordinator による ISO/IEC 39075:2024 §24.2(2) 本文の直接確認では、
13.0.0 以上の特定 Unicode version と、その版に同期する UTS #10・UAX #15・
UAX #31 への適合を主張する必要がある。各 library の内部版が異なるだけで直ちに
規格違反と断定できず、単一の主張版に対する各機能の実動作の検証が必要。
Cor.1 の §24.2 Unicode 段落を今回直接照合できておらず、変更の有無は未確認。
どちらの library 版も13.0以上だが、それだけでは4義務の適合証明にならない。

現 `uca_root_collator` は ICU Unicode 16.0/CLDR 46 または17.0/CLDR 48 のみ
受け入れ、UCA と ICU Unicode の一致も要求する。上記 Bookworm 値はこの実装条件に
合わないが、今回 `gql.uca_compare` 自体は実行していない。
`test/conformance/unicode.sh --server-only` は server 側 corpus を検査して照合検査前に
終了する。`tools/iso_coverage.py` は版・入力・件数と同期を含む完全結果がなければ
`24.2:2.version`, `24.2:2.UTS10`, `24.2:2.UAX15`, `24.2:2.UAX31`
を一括 unverified にする。このゲートは現行の証拠要件であり、規範の文言そのものではない。

再開時は Cor.1 原文を照合し、どの単一版を主張するかと通常 Bookworm を維持する
方針を確定した上で、その版の固定入力に対する正規化・case・数字・XID および照合の
必要範囲を各 PG で実証し、実装の ICU 制限と判定器の分離可能性を評価すること。
現行の完全ゲートを通すには PG18 は Unicode 16/CLDR 46、PG19 は Unicode 17/CLDR 48 の
同期環境と対応する完全 corpus が必要だが、それは別構成であり通常 Bookworm の合格に
転用できない。今回 corpus 全件、4構成 matrix、製品の UCA 関数は再実行していない。
4 ID は unverified、P1 は未完のまま。専用一時 guest と入力は削除済み。

## 前回の再開点：C16 root-only directory 拒否の限定接続（2026-12-23）

候補 `c90197f2c5b1acbb958dd7fcf4b8925e2f61c8d0` の6ファイル差分を
C28 後の `fae43170b8477a72c6d41737dd82f331175bdb69` 上へ
`e3827378f1a71405c0b481e8ec8f648b237b8669` として単独採用した。候補の直接親
`385c8c71444a53ff9ce9d75cc492a76fb2ec6eb0` と基準 `9eb80c8` は tree
`0e201cb52ea6e66a1fda5e941059c6a15d334145` で一致し、merge履歴は再適用しない。
対象は `src/query/parse.c` のテスト用 `TOKEN_DOUBLE_PERIOD` 分類、
`test/check_conformance.py`、`test/conformance/{README.md,index.py,syntax-groups.csv}`、
`test/sql/query_graph_ddl.sql` のみ。製品 parser 挙動と verdict は不変で、
C28 formal 3ファイル・C9/C1 を保持した。

directory の7 ID `294 295 296 606 608 609 728` は未実装数ではない。
既存の `catalog_open` 拒否14件、`directory_boundary` 拒否6件と root control
2件を再利用し、新しいGQL例や298-input program corpus は追加していない。

| ID | 必須親と限定条件 |
| --- | --- |
| 294 | 290 required、291はGC01でexcluded。非空schemaはdirectoryゼロでもIL020=0の下で §17.1 SR5により不可 |
| 295 | 292 required。既存Cor.1補正後の最初の `..` はrootからの最初のascendで §17.1 SR6違反 |
| 296 / 608 | 296←294/295、608←296はいずれもrequired。BNF上repeatが導出されても利用可能なdirectory dictionaryはない |
| 606 | 306 required。object chainの拒否はIL020ではなくGC04 CREATE/DROPのschema-kind条件（§12.4 SR3、§12.5 SR2、§17.6） |
| 609 | 290/292 required、291 excluded。非空identifierは唯一の空名root schemaを指せない |
| 728 | 295/721 required。実Cの `TOKEN_DOUBLE_PERIOD` は2-byteであり、721の所属だけで任意range/path機能を必須化しない |

22行のうち19はXML全source導出あり：SR5拒否7、SR6拒否3、object-parent拒否3、
separator/prose拒否4、root control受理2。残り3拒否は全program導出なし。
拒否行にC ASTはなく、parserは途中で短絡するため、XMLとtoken全体の照合は拒否
suffixをCが全てparse/resolveした証明ではない。object-chain 3件は最初のobjectが
欠落する場合。controlの `00000` はPostgreSQL関数の無例外completionであり、
GQL omitted-result completionの証拠ではない。§22.9 の開始directory取得はこの
構成では到達不要/excluded。Unicode identifier、任意長・他構文は別途未証明。
本文の規範条件は既存台帳に基づき、今回公開BNFだけでprose全文を再監査していない。

中央は確定 `e3827378f1a71405c0b481e8ec8f648b237b8669` を専用一時copyから
PG18.7/19.0 Bookwormでbuild/installし、各
`make -s -f Makefile.pgxs installcheck REGRESS="query_graph_ddl query_binding_tables" ISOLATION= TAP_TESTS=`
は2/2成功。独立databaseで両SQLを再実行し directory 22行、旧program 298行、
token 301行を両PGで取得。各両版CSVはbyte一致し、SHA-256は順に
`ae8c4455c949179a0010c30e63a08f3360ec28b01f33be4d318d637538aff5ef`、
`8113f528ab37a132aeb8d6727d7103d53730242b9ac15bc7358e0701fd1ed0c0`、
`329694db7464fb6cf83a279170e369697f5f83861e522259dbb1a772c77b40ce`。
PG19 build/install時に生成 `test/types.bc` が0.18秒先というclock-skew警告が
あったが対象回帰と実CSV出力は成功。
`python3 -B test/check_conformance.py` は最終採用版で32/32成功。

公式公開BNFを専用TMPDIRへ直接取得しSHA-256
`24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f` を確認。
既存 `index.corrected_grammar()` の補正と両PG実CSVを使う限定監査で、
directory report SHA-256は
`190bf8e2eae4706c9e5ec0a033ef7d821e8676ed94f663cfdafdf6fb240320ee`、
旧指標の required-sites と token-occurrences はそれぞれ
`00a4e3f672a593105c473582e8a8dbf82ef6ddb48832baa29688ff3d8de67fa7`、
`62fb71b8298ffd497febf007ea37e047c1bc34c5803c40dfcb7cc26ecc159c1a`
で前回記録と一致。directory条件とparser欄を更新したgroup reportは
`d9190c57e3ca5e4edd927517425565caab150153dcbfd261c4229be9572fc372` で
旧hashとは比較せず、13群119 IDの重複なしを確認。実CSVのpublic/parser状態、
拒否行AST、両message、token、行欠落・重複の各変異は全7件拒否。
拒否行のAST偽装であり、root成功ASTの別変異とはしない。
13群の各ID集合も採用前の `fae4317` と一致。今回の一時source/build/BNF/CSV/
ログは削除し、独自コンテナは残っていない。既存の他コンテナは非操作。

旧298/249 XML witness/327・残78、1,072 siteおよびtoken occurrence別指標は不変。
7 IDを78 missing-successから差し引かず、§5.2/C16/P1は partial。
製品挙動不変につき全4構成matrixは再実行していない。

## 前回の再開点：C28 parser anchor と共有境界 copy（2026-12-23）

候補 `1f50cb088169cf943ef5e1903f239186bc9b5376` の formal 3ファイル差分を
`9eb80c8ac5e3bc7c27b9637cdcf9ece244f468cc` の上へ
`912de520253375d0011241566f99ee2f16d31cfa` として単独採用した。直接親
`f8d4aaaa85a41cc1903e0c80b0d9288792de3582` は `9eb80c8` 取込 merge で、
両 tree は `0e201cb52ea6e66a1fda5e941059c6a15d334145` と一致。その親履歴は
再適用していない。採用対象は `formal/check_path_collector.py`、
`formal/test_path_collector.py`、`formal/README.md` のみで、候補と一致。
C16 の新候補はこの時点で未着・未採用。既存 C16、C1 と C9 の STRING 訂正を
保持し、製品 C・verdict は変更していない。

collector は専用一時 copy の node/edge struct に sidecar metadata を加え、
実 `node_pattern`/`parse_edge_term` の開始 pointer から
`parser->start - parser->source + 1` の1-based byte と実 `source_position` の
character 位置を採取する。実 struct 代入/`memcpy` を通し、
`append_path_body` 前の parent/body、copy offset/length/共有境界、後の全slotを
照合する。さらに実 owner/ordinal/binding と resolver 転送から、既存の
emitted relation/alias/connection まで接続する。owner serial は計測用であり
正式 producer scope ではなく、製品 IR に恒久 span/hook を追加したものでもない。

中央は採用 commit `912de520253375d0011241566f99ee2f16d31cfa` で
`python3 -B formal/test_path_collector.py` を再実行し5/5成功。
現 `query.h`/`parse.c`/`plan.c` に対する全置換 anchor の一意一致もメモリ内で
確認した（追加 PTRACE 出力箇所は parser 7、planner 11）。
続いて `CONTAINER=/opt/homebrew/bin/container python3 -B formal/check_path_collector.py`
を専用 TMPDIR 内で再実行し exit 0。既存
`pggql-q196-resume:18-bookworm` / `pggql-q196-resume:19-bookworm` の実
PG18.7/19.0で、次の5ケース×`gql.query`/`gql.request` の20組が成功し、
binding/位置/source/alias/connection/parser anchor/copy の正規化観測が一致した。
担当による同じ実行報告とは別の中央再実行結果である。

| case | 各API・PGでの positions / orientation / sources |
| --- | --- |
| one | 5 / 0 / 5 |
| two | 6 / 0 / 6 |
| reuse | 6 / 1 / 4 |
| utf8 | 3 / 0 / 3 |
| copy | 5 / 0 / 5 |

正確な5 source は collector の `CASES` に保存される。
`/*é界🙂*/ MATCH ()-[]->()` の最初のnodeは byte21/character15。
`copy` の実2 appendでは右bodyのnode0 byte33/character27が既存の共有境界
byte29/character23へ合流し、6明示node/edge token→5最終slot→5実sourceとなる。
tokenを単純にjobへ1対1対応させない。copy前後の全slot、既存parent状態保存と
live/merged tokenの過不足を検査する。`reuse` の第2edgeは binding1を保ち、
独立の orientation match_binding3（実alias `g3`）を用いるため匿名roleに混ぜない。
static test は byte/character 混同、UTF8途中byte、欠落/重複anchor、
copy owner/offset不正、境界変更とparser観測欠落を拒否する。
既存 Lean 照合も成功し、最終出力は
`Lean compared observed anonymous binding rows with resolvedSlots and sampled jobs.`。

**実 byte 計測を完全な `GenerationInput`/全schedule の導出としない。**
Lean の joined row・連番offset・anonymous jobs は従来の synthetic sample のまま。
SQL relation alias は生成GQL identifierではない。省略nodeは独立tokenを持たず
anchor policy が未確定で、repeat/alternative/一般nested/他producer/全roleの
copy、多重度/limits、全schedule・scope/lifetime/collisionは未接続。
新定理やP2/P3への進行はなく、`21.3:SR22/SR23` とC28/P1は partial。
製品挙動欠陥は今回再現せず、4構成の全回帰は実行していない。
中央の今回専用 TMPDIR の source/build/計測C/header/Lean生成物は collector が
終了時に削除し、残ったログと外側一時ディレクトリも削除した。
今回の mount を使うコンテナは残っておらず、既存の他コンテナは非操作。

## 前回の再開点：C9 公開 JSONB adapter の限定回帰（2026-12-23）

候補 `153e40ab99db1bc3e2568a398e59645c8f635dc0`（親 `26cb5cd`）の
回帰2ファイル差分だけを `e5833c8` の上へ
`9741d1e3d962c94c41ea424d820c6dfe467cdaac` として採用した。候補の branch
履歴を merge せず、C1 と下記81件の履歴を保持。製品 C・共通 verdict は不変。
`test/sql/query_binding_tables.sql` の `$json_scalar_projection$` と
`test/types.c::pg_gql_test_json_scalar_projection` が、legacy graph の
MATCH/RETURN CASE open property→`property_scalar`→JSONB 公開 adapter の
一種類を接続した。直接の異型定数 CASE は GV65/GV67 として対象外にし、
open property の必須経路と区別する。fixture の空 `gql.flag` だけを適用根拠にしない。

解決済み field は nullable BOOL|DEC|FLOAT|STRING。C helper が実行前に独立して
計画した descriptor と native frame/公開 JSONB の membership・値の多重集合を
照合する。重複する FLOAT `1.5e0` 2行、STRING 1行、SQL NULL 1行、および
同じ heading の空入力0行を永続 fixture として確認する。native/adapted は
同一の決定的 source を別々に実行し、同一実行の各行を直結する計測ではない。
**JSONB 数値から元の GQL tag は一般に復元できず、唯一の数値が既知の
FLOAT `1.5e0` であることを仮定して再構成する限定 witness。**

担当の scratch 計測では PG18/19 とも `form_projected_tuple` の `frame_cast=1`
を非空4行（非NULL 3、NULL 1）・空0行で確認した。計測は担当実行に帰属し撤去済み。
中央は無計測の採用 commit `9741d1e3d962c94c41ea424d820c6dfe467cdaac` を専用
一時コピーから rebuild し、PG18.7/19.0 Bookworm の両方で
`runuser -u postgres -- sh tools/test-container.sh make -s -f Makefile.pgxs installcheck REGRESS=query_binding_tables ISOLATION= TAP_TESTS=`
を実行し各1/1成功。image は既存 `pggql-q196-resume:18-bookworm` と
`pggql-q196-resume:19-bookworm` を使用。PG18 の build/install には生成 `test/types.bc` が
0.077秒先という clock-skew 警告があったが、追加 C helper を含む対象回帰は成功した。
製品挙動不変のため全4構成は再実行していない。今回専用の一時 source/build/log
ディレクトリは削除し、独自コンテナが残っていないことを確認した。

この有限境界に製品不一致は再現しなかった。一般 JSONB の型保存、他 carrier、
全候補集合・全中間行は未証明。下記5 ID と C9/P1 は partial のままで、
81件の scratch 観測全体を永続化・無計測で再実行したものではない。

## 前回の再開点：C9 動的 scalar 候補の限定観測（2026-12-23）

C9 担当は共通基準・最終とも `859712657357774a10d3d1403f128dbd137a629b`、
clean、新規 commit・製品差分なしと報告した。中央の C1 後続
`26cb5cd4bb48d4d4f891a5fb5a9370cb0d906c09` を保持し、履歴の再適用はしない。
C1/C9 とも製品挙動・共通 verdict は不変。以下の runtime は C9 担当の実行に
帰属し、中央では再実行していない。

ambient MATCH/RETURN の open property を使う81 scalar witnesses のうち、
PG18.7/19.0 Bookworm とも69成功（返却値が resolved heading の宣言型に
membership=true）、12は選択 BOOL/STRING operand の期待 `22G03`。
`e5833c8` の BYTESTRING という記述は SQL carrier との混同だった。
`src/record.c::pg_gql_pack_property_scalar` の BYTEAOID 分岐は
`GQL_PROPERTY_STRING` を生成するため、
`pack_property_scalar(convert_to('7','UTF8'))` は GQL STRING。
新回帰の JSON string 再構成もこの既存経路を用いる。
`gql.flag` が空であることだけを最低必須機能の根拠にはしない。
両版の `(value, scale, state, membership)` は一致。別に population/membership
5対照、整数端点 consumer 4、predicate consumer 4が成功。CASE 重複枝・
2行・空入力・欠落 property も調査した。観測した例は `7.000→INT32`、
`2147483648.000` と INT64 最大→INT64、`7.250`/`0.0001` と範囲外→
general numeric、`7e0→FLOAT`。raw EXACT の program replay では
`cure=1/scale=3→選択→cure=0` を観測したが、program-sign の実到達は
未確認で SQL 側と分ける。

観測用の scratch ambient graph 付き membership helper と NOTICE 計測は撤去済み。
各 PG の撤去後 regression
`make -s -f Makefile.pgxs installcheck REGRESS="query_type_resolution query_binding_tables" ISOLATION= TAP_TESTS=`
は2/2成功。以下の入力構成と実行方法は、削除済み作業履歴から担当が転記した
歴史的 provenance。実験 SQL、観測差分、ログ、コンテナは現存せず、
これらの観測が永続 fixture として再実行可能とは主張しない。
**未計測の基準版で前段66件と対照を実行した後、計測入り版で最終81件を実行した。
最終81件全体は未計測バイナリで独立再実行されていない。** Cor.1 原文の
直接確認は C1/C9 とも今回未実施。担当による §22.10 の list truncation
`2202F` に関する限定判断を scalar 候補修正の証拠としない。

未接続は全 supported precision/scale/長さ/参照制約を生成し membership で
絞る一般 CANDTSET source、INT32/64 外の包含型・境界同順位、必須複数 overlap/
reference 候補の一般 minimality/ambiguity consumer、program-sign、legacy JSONB・
多列/参照/全中間 table 行、dynamic source/target union 双方向 assignability。
`gql_order_types` 順序・`gql_types_compatible`・`gql_store_candidate` を
値 membership や包含そのものと同一視しない。
`4.12.6:D1/D2` `4.13.3:D2` `4.14.1:D3` `4.14.3:D8` と C9 は partial。
このうち `form_projected_tuple` 公開境界の一種類については上記の新回帰を追加した。
JSONB 一般や残る carrier の membership 保存まで閉じたものではない。

### C9 81 witness の入力構成と実行履歴

open graph `c9` の `:N` に整数 `k` と `v` を持つ11行を
`gql.pack_property_map` で作成した。表の membership は assignment 前の元 frame
について、順に `gql._scalar_is_typed(frame,0,ARRAY[1,0,32])`、
同 `ARRAY[1,0,64]`、`gql._scalar_is_typed(frame,4,ARRAY[]::integer[])` の結果。
値の表記と宣言尺度は別に比較した。

| k | v の作成 | 演算結果 / scale | 元 frame の INT32 / INT64 / 全 exact membership |
| --- | --- | --- | --- |
| 1 | `pack_exact_scalar(7.000)` | `7 / 0` | true / true / true |
| 2 | `pack_exact_scalar(2147483648.000)` | 同値 / 0 | false / true / true |
| 3 | `pack_exact_scalar(9223372036854775807.000)` | 同値 / 0 | false / true / true |
| 4 | `pack_exact_scalar(9223372036854775808.000)` | 同値 / 3 | false / false / true |
| 5 | `pack_exact_scalar(7.250)` | `7.25 / 3` | false / false / true |
| 6 | `pack_exact_scalar(0.0001)` | `0.0001 / 4` | false / false / true |
| 7 | `pack_property_scalar(7::float8)` | approximate 7 / exact scale NULL | false / false / false |
| 8 | `pack_property_scalar(7)` | `7 / 0` | true / true / true |
| 9 | `pack_property_scalar(true)` | `22G03` | false / false / false |
| 10 | `pack_property_scalar(convert_to('7','UTF8'))` | `22G03` | false / false / false |
| 11 | SQL NULL frame | NULL / NULL | 対象外 |

基本 source は `MATCH (n:N) WHERE n.k=<k> RETURN <expr> AS v`。
各11入力について次の6式を用いた66件。

- `+n.v` と `n.v*1`。
- `CASE ` に `WHEN FALSE THEN 0 ` を520回続け、
  `WHEN n.k=<k> THEN +n.v ELSE 0 END`。同じ構成で選択枝を `n.v*1` とした式。
- `CASE WHEN EXISTS { RETURN n.k AS witness } THEN +n.v ELSE 0 END`。
  同じ構成で選択枝を `n.v*1` とした式。

さらに `k=1,4,5,7,11` の各入力で、`(+n.v)`、`(n.v*1)`、`(n.v)` の末尾に
`+0` を520回続けた3式、計15件を追加し合計81件。
各要求で `gql.flag` が空、`gql.request` の値/尺度または期待 `22G03` を確認。
成功69件は scratch 拡張した `test/types.c::pg_gql_test_scalar_table_membership`
の `pg_temp.member_on_graph(source,1,NULL,'c9')` で実行時 heading に対する
返却値 membership を検査した。失敗12件は `k=9,10` の各6式で、追加 replay
は上記の成功5入力のみ。PG18/19 の `(value, scale, state, membership)` を完全比較。
program-arithmetic の実観測は replay のみで、CASE/EXISTS という構文名だけでは
program dispatch を立証しない。

別枠の13対照も担当の観測に帰属する。

- population/membership 5件。同じ `7.000` を持つ `:Duplicate` 2行について
  `RETURN +n.v` と `RETURN CASE WHEN n.v IS NOT NULL THEN n.v ELSE n.v END` は
  各2行の membership 成立、`:Absent` は0行、`k=11` は NULL 1行、
  全11行の `RETURN n.v` は membership 成立。
- 整数端点4件。`:Duplicate` の2行を `-2147483648.000`、
  `-9223372036854775808.000` に順に更新し、各 `-n.v` は `22003`、
  各 `-(n.v+0)` は正の絶対値と2行の membership 成立。
- predicate 4件。別 graph `c9single` の1行を `7.000`、`2147483648.000`、
  `7.250` に順に設定し、`MATCH (n) WHERE ` に `n.v=n.v AND ` を80回続け
  `+n.v=n.v RETURN n.v AS v` とした source は元値/scale 3と heading membership
  を保持。`-2147483648.000` では末尾を
  `-n.v=2147483648 RETURN n.v AS v` とすると `22003`。

担当が転記した主実行コマンド（参照する SQL とコンテナは削除済み）:

```sh
container exec pggql-c9-bef73-18 sh -c 'cd /work/pg18 && runuser -u postgres -- sh tools/test-container.sh psql -X -v ON_ERROR_STOP=1 -f /work/c9.sql'
container exec pggql-c9-bef73-19 sh -c 'cd /work/pg19 && runuser -u postgres -- sh tools/test-container.sh psql -X -v ON_ERROR_STOP=1 -f /work/c9.sql'
```

helper の scratch 拡張は第4引数 graph を `gql_validate_query_graph`→
`gql_plan_query` に渡すもの（元 helper には ambient graph がない）。
`property.c` にも候補と dispatch を観測する scratch NOTICE を挿入した。
この計測差分は保存・採用せず撤去し、復元後の2 regression の成功と、
最終81件の計測入り観測を区別する。今回この記述から合成 fixture や replay を
新規作成しておらず、永続回帰へ昇格させていない。

## 前回の再開点：C1 host transaction class と pin（2026-12-23）

基準 `859712657357774a10d3d1403f128dbd137a629b` から、既存の
`test/client.c` と `test/t/005_client.pl` に固定 snapshot と prepared decision の
session pin 履歴を追加した。製品 C・verdict は変更していない。
規範適用条件は coordinator が ISO/IEC 39075:2024 本文を直接確認した要約と、
tracked `prose-session.csv` / `concepts.csv`、`status-decisions.csv`・実装文書を
照合した。**Cor.1 本文は今回未確認で、訂正の有無は未確定。**
§4.2.1 D2/UA001 は複数環境の相互作用を実装依存としつつ GQL 取引意味論の
制約内に置き、共有 catalog の一形態に限定しない。§4.6.2 P1/IW004 では
代替手段による開始・終了も同じ取引動作が必要で、成功 rollback は catalog/data
への影響を残さず、成功 commit は全体が成功し、失敗 procedure は現取引の
rollback を試みる。GT01 の明示 GQL transaction syntax は任意で、
host による境界・分離・終了通知を別に扱う。

§4.6.1 の基礎は serializable、緩和は実装定義の IE004、catalog 変更の
取引制御範囲は IW025。§4.6.3 D1/IE002 はそれ以外の分離水準・相互作用・
適用粒度・選択方法を実装定義とし、未commit変更の可視性を全水準で一律禁止
とはしない。実装文書は PG の transaction 特性を継承し、基準既定値を
READ COMMITTED と記載する。選択された host policy に対して検査し、PG の
全4水準や任意の全 schedule 自体を規格必須と推定しない。
§4.6.4 D1 は外部 agent が包含取引を制御する場合に §8.3/§8.4 の一般規則を
対応させ、commit は複数段階でもよく、内包 GQL 取引の暗黙 rollback には
包含取引の終了に向けた外部 agent との連携を要求する。具体的 interface は
規格範囲外。prepared transaction は PG で有効化した場合の有限観測であり、
PREPARE 構文や prepared 対応全般を一律必須と断定しない。

| 境界 class | 実証済み範囲 | 残条件 |
| --- | --- | --- |
| host commit/abort と graph catalog | `query_semantics` の host transaction、`004_session` の失敗・disconnect、先行C1の未commit CREATE/同名再作成 | 全DDL列と他 agent の全組合せではない |
| subtransaction/失敗 | `query_minimum` の exception rethrow、`004_session` と先行C1の savepoint・REPLACE/DROP rollback | 回復可能な host subtransaction と規範の暗黙 rollback/外側 termination の同値性は未決 |
| 選択された host isolation | `004_session` の4 PG水準での predicate 読取・stale writer、`005_client` の RR/Serializable での named read/DROP/REPLACE と `40001`→GQL `40000` | これらは実装する host policy の標本であり全 schedule の証明ではない |
| 固定 snapshot × session pin | 今回 RR/Serializable で先に pin と snapshot を確立し、peer REPLACE rollback 後は active/保存 pin から元の1 node、commit 後は active pin `22G11` と transaction abort、rollback 後も保存 pin `22G11`、明示名は新 graph の0 node | この具体的な pin の診断と全参照寿命条件の規範上の関係は別途照合する |
| prepared decision × session pin | `max_prepared_transactions=2` の private PG で peer が graph REPLACE と SQL書込みを PREPARE 後に切断。別 session に旧 OID/marker と SQL未公開を確認し、`pg_blocking_pids` の0で reader の prepared transaction 待ちを確認。coordinator ROLLBACK 後は両pinと旧 node、COMMIT 後は両pin `22G11` と新graph、SQL行・新OID/markerを確認 | 単一 prepared REPLACE、READ COMMITTED、正常 coordinator 決定のみ。障害時の全 recovery/複数prepared順序は未証明 |

今回の `storage_conditional_ddl` と `storage_graph_session_visibility` は
PG18.7/19.0 Bookworm 各2/2、`005_client.pl` は各10/10成功。追加 C probe は
その1 TAP test 内で両選択肢・両固定 snapshot を検証する。prepared 待ちは
短い polling interval そのものを根拠とせず `pg_blocking_pids` が prepared
holder を示すまで待機し、10秒 lock timeout を設定した。既存の named fixed
snapshot `40001` と pinned referent `22G11` は別の経路として記録し、
同一 code とみなさない。SESSION SET/parameter は pin の観測手段であり、
その任意構文を最低必須 transaction syntax の証拠としない。
実装欠陥は今回再現せず、C1 全体は partial。
製品挙動不変につき全4構成の空再実行はしていない。

## 前回の再開点：C16 個別 token occurrence の限定接続（2026-12-23）

候補 `585006d224a517ff51463bc8bf72f22ef2e68cef` の新規5ファイル差分だけを
C1 基準 `7ef60f45742f6d057d2b28b22ecbadae157d45bd` の上へ
`a7110d88d365c116a467b0f8a2e685fc21160868` として採用した。候補親
`d50c2f7f8927626a86f53706e722ccbe62848188` は `6804b9b` と tree-equal
であり、その merge 履歴を再適用していない。採用5ファイルは候補と一致。
`parse.c` の変更は regression-only helper の詳細出力で、製品 lexer/parser の
処理は不変。C1 の spec/期待出力・Makefile と C28/C31 の記録を保持した。

詳細 helper は各 `next_token` 呼出しの before/start/end **byte**、
token kind、綴り hex、decoded value、EOF を出力する。
数値の `parser.text` は scanner の綴りであり、評価後の数値ではない。
`TokenOccurrenceAudit` は C の分類ではなく fixture source の綴りから期待を作り、
source-selected literal/name route を token wrapper へ挿入して補正 XML と照合する。
旧 token-repertoire21 のうち `704 705 716 717 719 721 783` の選択 occurrence
route を限定接続するが、327 production と1,072 site の従来集計とは別指標。
旧119 ID/13群 baseline と program audit の残78を減らさない。

候補担当の PG18.7/19.0 報告では、新しい token CSV は旧298 program source と
別枠3境界 source の計301行で、両 PG 同一 SHA-256
`329694db7464fb6cf83a279170e369697f5f83861e522259dbb1a772c77b40ce`。
2,581 token occurrences、1,361 skipped intervals、293 EOF を照合し、
8字句拒否の prefix は無証拠、2,079 tokens には明示 terminal path もある。
従来の298行 runtime CSV は
`8113f528ab37a132aeb8d6727d7103d53730242b9ac15bc7358e0701fd1ed0c0`
を保持したとの報告。これらの C 実測・件数・terminal 数は候補担当に帰属し、
統合側で再実行していない。

統合側では `python3 -B test/check_conformance.py` 31/31成功、旧298 fixture の
順序・source・valid・全 fields が不変、新3境界が別枠であることを独立確認した。
公式 BNF を専用一時領域へ独立取得し、SHA-256 `24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f`
を確認。旧/新 index を同じ298入力・補正処理・**runtime CSVなしの BNF限定**
で実行し、required-site report と group report の byte equality を確認した。
それぞれ SHA-256 は
`b9f67cb7dbb591fcc03c07a5a6f96a5561db38228af629f90b71b4dcee24c4ff` と
`449dcf45ad6a4383e3b86be079046196320c82c90a463f880ad14f323884ac52`。
XML witness 249/327、site sampled/partial/unverified/external
536/76/442/18 は不変。この static report の runtime AST/token 列は空であり、
候補担当の runtime付き report や、以前の230入力 report との同一性は主張しない。

ASCII 限定 scanner と U+00E9 の観測を Unicode XID/Nd の証明としない。
gap は `unexpanded-separator` として byte 区間を観測するだけで、
comment/whitespace の全 grammar/prose、未選択字句枝、token 内の全 subtoken
反復 occurrence は未証明。§5.2 L1.1–L1.5 はすべて partial、
P1/1.0.2 は未完のまま。PDF・全 index・C runtime・4構成の空再実行はしていない。
公式 BNF と比較レポート等の専用一時領域は削除済み。

## 前回の再開点：C1 graph catalog の有限並行履歴（2026-12-23）

既存分類 `prose-session.csv` / `concepts.csv` と実装文書に基づく範囲では、
§4.2.1 D2 は共有 catalog の agent 間 transaction、§4.6.2 P1 と §4.6.4 D1 は
host agent の境界と graph 更新の協調、§4.6.3 D1 は選択した IE002 分離水準の
可視性を扱う。明示 GQL transaction syntax は GT01 で任意、ここでは証拠にしない。
PG の BEGIN/COMMIT/ROLLBACK、snapshot、lock、savepoint が host 境界であり、
特定の PG isolation level を規格上の一律必須条件としない。今回、規格本文を
別途再抽出・直接照合しておらず、適用条件は既存分類に依拠する。

`ddl.c:lock_ddl_name` は transaction advisory lock 後に invalidation を受け、
`pg_gql_execute_ddl` は caller の transaction 内で SPI と command counter を使う。
`execute.c:init_request_session` / `apply_session_edits` は metadata OID と
generation marker を保持し、`gql_resolve_session_graph` は namespace lock の後に
双方を検査する。`storage.c:gql_graph_storage_version` の SnapshotSelf は
active snapshot より新しい metadata の検出用で、そのまま読取を許可しない。
SPI plan cache は SQL・引数型・planner flags でキーを作り、PG の plan を保持する。
SQL alias や同名を同一 identity とみなさない。

新しい `storage_graph_session_visibility` は isolation tester の待機検出を使い、
READ COMMITTED の3接続・5履歴で以下を検査する。未 commit CREATE は別接続の
`gql.graphs` に現れず、rollback 後に同名を再作成して commit すると見える。
別接続の REPLACE/DROP 中、catalog snapshot の旧 OID/marker が保たれ、
既存 active graph と `$saved` の読取は待機する。savepoint rollback 後は
旧 pin・元の1 node と繰返し読取が復帰し、外側 commit 後も維持される。
REPLACE commit 後、および DROP commit→同名 CREATE 後は OID と marker が
新しく、旧 active/保存 pin は `22G11`、明示名の読取は新 graph の0 node。
session SET / 保存 parameter は pin の観測手段であり、その任意構文の成功を
最低必須 transaction syntax の証拠にしない。

PG18.7/19.0 Bookworm の双方で `storage_conditional_ddl` と新 isolation が
各2/2、既存 `004_session.pl` / `005_client.pl` が各81/81成功。既存試験は
各 isolation level の host snapshot、peer marker rollback/commit、固定 snapshot
下の stale graph `40001` / client `40000`、host prepare 決定等を別途扱う。
最後に assert を明示的に有効化して新 isolation を両 PG で再実行した際、
`TAP_TESTS=0` は PGXS で TAP を無効にせず、予定外に全 TAP も走り、
両 PG とも219/219成功した。
一時 source copy の `get_cached_spi_plan` に hit/miss 警告だけを加えた独立 probe
では、両 PG で最初の miss 後に同じ履歴の読取で hit し、savepoint rollback 後、
commit 後の明示名読取でも hit した。これは観測した SQL と履歴に限り、
PG 内部 plan invalidation の全分岐や全 cache key の証明ではない。
計測は一時 copy のみで、製品 C の永続変更なし。

新 spec SHA-256 `441bfd8d0e053f5a00ebe2a90a534c8c2ef0711fb9982420e675ebd7ae4d697e`、
期待出力 `e8ef1577d5a76b60c038d374e821139d022b1a0ed4316a19d6e2c5f8db325a7e`。
初回生成時は既存共通 fixture `gql_native` の cleanup がなく次 permutation の
setup が失敗し、cleanup を追加してから期待出力を生成・両 PG で照合した。
実装欠陥は今回再現せず、共通 verdict は変更しない。全並行 schedule・
isolation×DDL 組合せ、prepared transaction と session pin の組合せ、
savepoint と規範上の全 transaction 寿命条件は未証明。C1 全体は partial。
製品挙動の変更がないため全4構成の空再実行はしていない。

## 前回の再開点：C16 旧119 ID分類と式・catalog証拠（2026-12-23）

候補 `4d64959e9382c8810e3eed70de1efeacf662d8ee` の単独差分を、
`2fb5516f6a28a22ee857b5f596269a0f45beb294` の上へ
`0185762c1c3aedcfc66ea4a709fb9154821e3ec9` として採用した。候補親
`150350c7df6daa55c67adabe0a51c88e349f805a` の merge 履歴や先行 lexer 候補は
再適用せず、7ファイルが候補と一致。`parse.c` は test-only token 分類と catalog
syntax helper、`test/types.c` は test-only expression AST helper の追加で、
製品 parser 挙動と共通 verdict は不変。C28/C31 の記録を保持した。

統合側で旧230 fixture の source・順序・全 fields が不変と確認。expression
50（受理42/拒否8）と catalog 18（受理13/拒否5）の68件追加により、
合計298（受理229/拒否69）。`syntax-groups.csv` は**旧230入力時の**
未導出119 IDを13群へ非重複分割する固定 baseline であり、新298の残集合そのもの
ではない。GC05 の IF [NOT] EXISTS は新たな必須 valid 群に含めない。
catalog の公開 oracle は graph の有無であり、REPLACE 後の内容保持を証明しない。

統合側は公式配布 BNF を専用一時ディレクトリへ独立取得し、SHA-256
`24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f`、
grammar root と814定義を確認した。現 tracked 分類と Cor.1 適用による
**BNF限定・runtime CSVなし**の `check_derivations` を旧230と新298で実行し、
分類13群の union が旧230の未導出119と厳密一致することを独立確認した。
327必須 production の XML witness ありは208→249（+41）、残78。
1,072非production site の sampled/partial/unverified/external は
435/70/549/18 → 536/76/442/18。外部置換を `instantiated` と記録する
production も witness ありに含める。統合側の最初の集計 script は `sampled`
のみを数えて201/241となり assertion が失敗したため、外部置換7/8件を含む
実際の witness 集合で再集計した。監査そのものの失敗ではない。新41 IDは
`54 55 56 59 60 64 234 289 290 292 293 298 306 360 428 429 445 449 459 460 519 527 528 531 554 560 610 611 621 707 715 724 725 729 730 738 739 742 790 794 799`。
旧入力での旧 index と新 index の static site report は byte-identical、
SHA-256 `b6a43daf640f90abe6ed2bae585ec8b643c930a349167689faa34b01d31e44d7`。
この static report は runtime未供給につき AST/token witness 列が空であり、
先行 `91d478a6b23ed5da07b6dd7626ec9af79213e38b53f54eea276a9a87626ef1dd`
との同一性は主張しない。55dbb40 時点で独立 XML 再計算をしなかった履歴は不変。

新298で旧分類119のうち残る78は catalog-directory 7、catalog-generated 2、
type-descriptors 10、external-root 8、token-repertoire 21、unicode-external 4、
feature-token-arms 25、parameter 1（ID 710）。欠落や任意親をすべて製品欠陥や
最低必須のコード修正と扱わない。候補担当による PG18.7/19.0 の各298行実 CSV は
同一 SHA-256 `8113f528ab37a132aeb8d6727d7103d53730242b9ac15bc7358e0701fd1ed0c0`、
XML/AST/token/group 照合成功と報告されている。候補担当の runtime 結果では
AST subtree 候補123→161（未接続166）、bounded token 37→41。
これらの C runtime/AST/token 数は統合側で再実行していない。
統合側 static `python3 -B test/check_conformance.py` は29/29成功。
PDF/prose/全 index 再生成、4構成の空再実行はしていない。

catalog wrapper `54–56` に明示 AST subtree 証拠を付けず、同一 input の
XML/AST/token 交差は occurrence trace ではない。全字句集合・Unicode/
XID・外部条件や未選択枝、全 prose と一般診断は未証明。
§5.2 L1.1–L1.5 は partial、P1/1.0.2 は未完のまま。
公式 BNF と監査レポート等の今回の中間物は専用一時領域ごと削除済み。

## 前回の再開点：C28 request と実 SQL source の限定接続（2026-12-23）

候補 `72839394984ada640e987ee06832b61462658b86` の単独差分を、
`908000922f34b9cef71036f53ec84755b9adeec8` の上へ
`1e33740ed1315b37c2b1d70ffcd085f972039819` として採用した。候補の親
`003ae746d6032a407fed0258bccde4491bc409a3` は中央基準を含む merge だが、
その履歴と先行 collector を再適用していない。`formal/check_path_collector.py`、
その test、README の3ファイルのみで、製品処理・台帳の変更はない。

拡張 collector は一時 source copy 上の実 `emit_fixed_match` /
`emit_fixed_connections` が追加した SQL 断片から relation、alias、endpoint・
identity 結合を取得し、観測した binding、pattern owner/位置、方向、
source 種別と照合する。候補担当は PG18.7/19.0 Bookworm で固定 linear
`one`/`two`/`reuse` の3標本を `gql.query` と `gql.request` の両入口で
実行し、同じ emitter 経由の binding/source/alias/connection 観測が一致、
既存 Lean モデルとの限定比較も成功したと報告した。`reuse` は binding 1 の
実 SQL alias `g1` と独立 orientation `match_binding` 3 の alias `g3` を
区別し、実際の identity join も検査する。これは候補担当による runtime/Lean
結果で、統合側では重い再実行をしていない。

統合側は採用3ファイルの候補との一致、
`python3 -B formal/test_path_collector.py` 3/3成功、現 `plan.c` への
計測 anchor 13箇所の各一意一致とメモリ内8 event probe を確認した。
静的 test は欠落/重複/不明 event、誤 relation/alias/endpoint/owner/
orientation と identity join 欠落を拒否するが、実 C trace の独立再採取ではない。
一時ファイル・guest は統合側では作成していない。製品処理は不変につき
4構成の空再実行はしていない。

これは fixed linear の3標本に限り、SQL relation alias は生成 GQL identifier
ではない。匿名 source の仮想 joined row と連番 offset/1位置1 anonymous job
という synthetic sample model は引き続き同じで、物理 projection や真の
全 schedule の証明ではない。匿名 slot は名前 span を保持せず、省略 node には
固有 token がない場合もあるため、parser source-byte anchor、共有境界 copy、
anchor 多重度・上限と `GenerationInput.limits` の接続が残る。
`source_position` は文字位置であり byte offset と同一視しない。
named/repeated/nested/alternative、他 producer/role、全 jobs と collision/
lifetime の保存も未証明。SR22/SR23 は partial、P1/1.0.2 は未完のまま。
P2 新定理/P3 に進まない。

## 前回の再開点：C28 固定 path の限定 collector 統合（2026-12-23）

候補 `6fc01259213813bb03bd8d83e719c123f11117a1` の単独差分を、
`55dbb40ebdb96df608691d2393d61550c10f2927` の上へ
`90c92cfe9af85441a81f002b4847ec9effeb3d9c` として採用した。
`formal/check_path_collector.py`、その test、README の3ファイルのみで、
製品処理・既存回帰・台帳の変更はない。C16/C31 の記録を保持した。

collector は専用一時 copy の planner に計測を加え、`bind_entity` の
割当/再利用、`resolve_bindings` の node/edge 位置への binding 割当、
`emit_fixed_match` が選んだ source を採取する。実行入口は既存
`gql.query('collector_graph', source)` であり、全 request caller の
generation を観測した意味ではない。候補担当は
`CONTAINER=/opt/homebrew/bin/container python3 -B formal/check_path_collector.py`
を PG18.7/19.0 Bookworm の両 image で実行し、既存 Lean モデルとの
限定比較まで成功したと報告した。実測は匿名2 edge path が5位置/5 sources、
独立2 path が6位置/6 sources、named either-edge reuse が6位置/4 sources と
独立 orientation binding 1件。最後の補助 binding は path ordinal や
anonymous model row に入れない。これらの runtime/Lean 実行は候補担当に帰属し、
統合側では再実行していない。

**実測からモデルへの接続には synthetic な段階が残る。** 観測した匿名 source
index 列を仮想 joined-producer row とし、`resolvedSlots` に渡す。
`lean_guard` が作る `GenerationPoint.offset` は0からの連番で、
各観測位置を `implicitElement := true`、1件の `.anonymous` job に対応させる
sample adapter である。実 source byte offset、物理 projection layout、
真の program schedule や全 `GenerationInput.jobs` の導出ではない。
named control を除く named path、quantified/repeated、nested/alternative、
他 producer/role、全 producer→jobs/resolvedSlots、collision と lifetime の
保存は未証明。SR22/SR23 は partial のままで、P2 新定理/P3 には進まない。

統合側は採用3ファイルの候補との一致、
`python3 -B formal/test_path_collector.py` 3/3成功、現 planner への
計測 anchor 6箇所の各一意一致、メモリ内での5 probe 挿入を確認した。
静的 test は欠落/予期しない event と orientation の誤分類を拒否するが、
実 C trace の独立再採取ではない。実行手順は `TMPDIR`、既存の両 image、
container、Lean/lake を必要とし、build/計測は一時 copy に限定する。
統合側は一時ファイル・guest を作成しておらず、4構成の空再実行もしていない。
125 partial と通常 Bookworm の4未検証、P1/1.0.2 未完は不変。

## 前回の再開点：C16 引用字句の限定証拠統合（2026-12-23）

候補 `6ba1892b74c13a983e0109cd23825a19a9ab35c2` の単独差分を、
C31 記録 `6494ea7d24a53f8fe4ecfaa35433f0934b7870f1` の上へ
`a65bd275e52f5af25046a143d1c247fd59c95b22` として採用した。候補の親
`6d5f91a86b8b51a4f9ed81e966f3c350f397c661` の履歴は再適用していない。
採用5ファイルは候補と一致し、C31 本文を保持。`parse.c` の差分は
テスト用 token 分類と quoted-token 復号 helper のみで、製品 lexer、
公開 SQL catalog、共通台帳の verdict は不変。

統合側で現 SQL の `corpus_cases` を独立集計し、206入力（受理152、拒否54）
から230入力（受理174、拒否56）、追加 lexical 24入力（受理22、拒否2）を確認。
従来206行の source・順序・期待値等の全 fields は同一だった。
引用字句の XML 導出、実 C lexer の byte span/復号 bytes、公開値を接続する候補で、
§21.2 SR31–32/40–52 の選択例に関する部分証拠としてのみ扱う。

**監査方式を分離する。** `XmlDerivationAudit.check` が外部置換の選択済み
子へ再帰するようになったため、fixture 不変でも観測範囲が変わる。
以下は候補担当の再計算報告であり、統合側による XML の独立再計算ではない。

| 監査方式 / 入力数 | 必須327 production の XML 導出あり | 1,072 site の sampled / partial / unverified / external |
| --- | --- | --- |
| 旧方式 / 206 | 184 | 373 / 68 / 613 / 18 |
| 外部置換の子へ再帰 / 同じ206 | 190 | 380 / 71 / 603 / 18 |
| 外部置換の子へ再帰 / 新230 | 208 | 435 / 70 / 549 / 18 |

184→190 の6 IDs は `633, 634, 647, 648, 655, 806` の再解釈、
190→208 が新24入力による18 IDs の増分であり、184→208 を新規実装数や
同一方式での fixture 増分としない。362/66/626/18 は過去の184入力時の値で、
206入力の比較値ではない。C AST subtree 候補は123のまま、未接続204。
新方式の XML 導出なし119や未訪問 site は実装欠陥数・適合率ではない。
token witness は AST witness と別で、同一入力内の XML/token 交差は
個々の出現位置の C trace ではない。

候補担当は PG18.7/19.0 の `query_binding_tables` と各230行 runtime CSV、
index と `2024.csv` の一致、static 27件成功を報告した。両 CSV の SHA-256 は
`dc920831e4e6e81c6bdcaef81446fb5fbd9779fd3fddb01f1b648a57aaaf0b88`、
required-site report は
`91d478a6b23ed5da07b6dd7626ec9af79213e38b53f54eea276a9a87626ef1dd`。
これらの runtime/index/site 集計は候補担当に帰属する。補正元 XML の既存実体は
main checkout 内と報告され、統合側には main checkout を読まない制約があり、
許可された別実体を確認できなかった。迂回コピーやリンク経由読取はせず、
独立 XML/site 再計算と runtime/index 再実行はしていない。
統合側の `python3 -B test/check_conformance.py` は27/27成功。
新たな復号値破損・XML/token witness 欠落の拒否を含む static 検査であり、
候補担当の実 C runtime 証拠を独立に再実行した意味ではない。

九つの短縮 escape、4/6桁 Unicode escape、重ねた delimiter、引用形式ごとの
空/単一/反復 representation を選んだ範囲に限る。任意の `no escape` は未実施。
全字句集合、Unicode/XID、numeric suffix、他 delimiter、外部条件と prose、
全反復・全 occurrence は未証明。拒否2例を一般的な診断適合とはしない。
§5.2 L1.1–L1.5 と既存台帳判定は変更せず、P1/1.0.2 は未完。
製品処理の変更がないため、新たな4構成の空再実行はしていない。

## 前回の再開点：C31 動的数値 operand の 22G03（2026-12-23）

実装・検証基準は `905990585f01c7d111c6b5a521e38ac24b95dc54`。
今回、公開上の診断欠落・誤配送は再現せず、production・回帰・台帳の
変更はない。この節の一時計測は対象の発生点と配送を接続する証拠であり、
`23.1:22G03` 全体の pass や P1 完了ではない。

§20.21 SR3 は numeric primary の宣言型を数値型に制約する。
§4.14.4.1 の動的な型制約修復は任意だが、本実装の open property の
算術は候補選択を採用する。その候補に適合する型がない場合は
§4.14.4.2 L7 / §4.14.4.3 L5 の対象であり、Cor.1 はそこでの
`22G12` を `22G03` に訂正する。§20.21 GR1 の NULL 伝播、
静的に不適合な式の拒否、未選択枝はこれと分ける。
`gql.flag` が空であることだけを最低必須の根拠にはしない。

必須の `CREATE GRAPH c31 ANY`、`SESSION SET GRAPH c31`、
`INSERT (:Probe {bad:TRUE,good:7})` を前提に
`MATCH (n:Probe) RETURN n.bad + 1 AS v` を実行した。対応する
`gql.flag(source,'c31')` は空。通常式は
`emit_scalar_arithmetic` → `emit_scalar_arithmetic_body` →
`gql._property_scalar_arithmetic` → `pg_gql_property_scalar_arithmetic` →
`property_scalar_arithmetic` → `require_numeric_operand` へ到達し、
数値でない property について request 診断付きで 22G03 を出す。
同じ式に `+0` を520個加えた例は、一時ログで
`emit_arithmetic_replay` → `gql._eval_scalar_properties` →
`eval_property_program`（scalar output）→ `eval_boolean_arithmetic` →
同じ `property_scalar_arithmetic` の非数値検査を通った。
これは captured arithmetic replay の compiled evaluator についての観測で、
`plan_scalar_program` や hybrid planner を通ったという主張ではない。
`gql_status_detail` が `status.c` の説明を SQL detail に付け、
`pg_gql_request` の ERROR は completion notice を飛ばして context を解放する。
libpq adapter は warning を completion とせず、ERROR の SQLSTATE/detail を
session slot に保存する。

PG18.7/PG19.0 の Debian 12 Bookworm 専用 guest で上記基準の source copy に
**ログ計測のみ**を加え、同一の focused client 15例が各 exit 0。
各 source の flag は空。通常・replay 共に不適合は `PGRES_FATAL_ERROR`、
SQLSTATE `22G03`、detail `Status: error: data exception - invalid value type`、
message `GQL numeric expression requires a numeric operand`、completion 0、
session `22G03`。数値 property の `+1` は値 8、NULL property を含む加算は
NULL、未選択 CASE は 7 で、各 completion 1/session `00000`。
`EXISTS { RETURN COUNT(NULL) AS w }` の警告を先に発生させる CASE は
通常・replay とも `01G11` 一件の後 `22G03`、completion 0/session `22G03`。
`(n.bad + 1) + 1/0` は `22G03`、`n.bad + 1/0` は `22012` となり、
両式に `+0` を520個加えた対照も同じ。後者の長い式が数値型違反の
compiled failure を通ったと解釈しない。静的 `RETURN FALSE + 1 AS v` は
計画時 `42000`。各操作の開始時 session slot は空、終了後の状態は
`PQclear` 後も保持され、接続の transaction は idle だった。
これらは選んだ入力と評価順の観測であり、全式や全警告順の証明ではない。

計測なしの同じ基準を使った既存回帰は PG18/19 とも
`query_minimum query_type_resolution` 2/2、`test/t/005_client.pl` 10/10。
`query_minimum.sql` の `p.b + 1` と `query_type_resolution.sql` の動的算術は
SQL の code/detail を検査するが、`test/client.c` の session status 回帰には
この 22G03 発生点を明示する assertion はない。今回はその client call-site を
一時測定で確認したもので、永続回帰追加や一般的な client 状態配送の証明ではない。
最終計測の一時 client SHA-256
`7e314dec3b26fc1aca5b856b5f7ba46b608b8e3ff6eff4081893c2f9aba2386d`、
実行 script `27bb4d7ff6b9da1d23a9141b681a8ed5940a59483844fc495097bd513100c231`、
計測済み `plan.c` `969d178de4c2dc8203310c06da368270c2dda82dfb33f9862fce177c77a84692`、
`property.c` `2f8744ad2513a98990ad2b331df71917cf37719854646cfcd63bfc670f5d9e5d`。
計測 copy とログは中間物として削除済み。無関係な4構成の空再実行はしていない。

残る C31 は変換・比較・代入・join・host 委譲など他の必須発生条件と
優先順、C7 の一般的な warning/completion 配送との接続である。
125 partial と通常 Bookworm の4未検証、P1/1.0.2 未完は不変。

## 前回の再開点：aggregate 構文証拠の統合（2026-12-23）

候補 `49a598cab4d7167f3c423cb0441763df3fa4e583` の新規差分だけを、
guard 記録 `d0d4a77d1964953a0d55f73bbcd14c120a94a441` の上へ
`1a9b669dd4cc4a09f682ba5cb6d549975e65560a` として採用した。候補の親
`59a1935f9b08490c11e8bcbc4af6955668ce9a2a` の先行履歴は再適用せず、
5ファイルの内容が候補と一致することを統合側で確認。production C と
台帳 verdict は変更なし。

aggregate fixture は22入力（受理16、拒否6）を追加し、全体は184入力
（受理136、拒否48）から206入力（受理152、拒否54）になった。統合側で
現行 SQL から `corpus_cases` を使い件数を再集計した。補正 XML の必須
production/親 site `479, 480, 482, 483` の選択例を導出、計画前 C AST、
公開値へ接続する。候補担当の同一監査定義による集計は327必須 production の
XML 導出181→184（増加は479・480・482、483は既出）、C AST subtree 候補
119→123、1,072 site 行 sampled 362→373、partial 66→68、
unverified 626→613、external 18→18。別々の母数であり、未接続数は
実装欠陥数でも適合率でもない。site occurrence の完全な C 実行 trace、
全反復、全 operand と prose 規則の証明ではない。

`COUNT(2)` と `COUNT(ALL 2)` は C AST の `distinct == false` が同じで、
記述上の違いは XML と token span で確認する。unit 入力の値検証を複数行での
DISTINCT や grouping の証明としない。候補担当は PG18.7/19.0 の
`query_binding_tables` と各206行 runtime CSV、補正 XML/index 照合、
static 25件を検証し、両 CSV の SHA-256 は
`91e39701e600c4adccc0e48b207226c5cedfcec3910cec1a6606c615c2748b1f`
と報告した。これらの runtime/index 実行は候補担当に帰属し、統合側では
再実行していない。統合側の `python3 -B test/check_conformance.py` は
25/25 成功。§5.2 L1.1–L1.5 はすべて partial のまま。
production 変更がないため新しい4構成の空再実行はしない。

## 前回の再開点：共有 EXISTS の型サイト guard（2026-12-23）

実装・調査基準は `98bea384ea6a44dd499258468c53a833db96a15b`。
production、回帰、台帳の変更はない。§19.4 SR5 は子の宣言型に表を要求し、
GR1 は子の実行結果の非空性を Boolean に変換する。非空性だけで SR5 を
証明したことにはしない。以下は限定された guard の接続と実測であり、
全共有 occurrence の宣言型保存を閉じたという判定ではない。

| guard / 前提 | 今回確認した責任境界と残条件 |
| --- | --- |
| child に site あり | 共有代表は `resolve_exists_match_internal` の inline または outlined dispatch が先に `resolve_exists_representative`→`resolve_exists_probe`→`plan_nested_fixed` で計画する。その site を再構成しない。観測した共有180件は代表1件が既存 site。 |
| 代表 site 不在 | nested caller は `request_semantics && program_input.record` でのみ `resolve_working_types` を呼ぶ。`init_exists_types` が親 mutation、親 select 入力の site 不在、group_record 不在、親入力 record 不在を返す可能性は残る。観測では0件。必須の全親/caller でこれらが排除されるとは未証明。 |
| 代表 input が非 unit | `init_exists_types` の group record、cache、pattern predicate、一般 prefix の成功枝は各々 `bind_child_record(gql_unit_working_types(), …)`、`bind_cached_child_input`、`gql_pattern_sites().expression`、`amended_row_types` を通り、検査を通った unit table と material record を作る。相関 record に field があることは非 unit を意味しない。観測では0件。既存 input の別経路まで排除する一般証明ではない。 |
| heading/star/shorthand を構成できない | `bind_exists_unit_occurrence_input` は条件を満たす standalone RETURN に限り代表と同じ入力 record を設定し、`gql_composite_output_record` は unit 条件でその record を返す。これは**入力 record の代替**であって不足した子の result table heading そのものではない。実行は代表 SQL と occurrence の source/parameter/label slot で値・評価を選び、親へは EXISTS の Boolean 非空性を返す。各 lexical 子の §19.4 SR5 宣言型を代表と slot から導ける一般条件は残る。 |
| `resolve_working_types` の mutation / omitted result | root 等を含む caller にある実 guard で、mutation の観測もある。共有 read 代表だけについて一律必須到達・未到達を結論せず、構文と caller ごとの残前提にする。 |
| ambient record / select_input sites 不在 | nested caller 自体が record 不在では `resolve_working_types` を呼ばない。select/NEXT は任意経路だが、親 group_record など必須側の未初期化可能性と代表 site 不在との関係は上記のとおり残る。 |
| alias 不在 | request parser は RETURN 式の別名を補えない場合、型解決前に 42000 で拒否する。bare variable は名前を使い、implicit EXISTS shorthand は別の private Boolean 列を構築する。flag 専用構文や他 caller にこの観測を拡張しない。 |

PG18.7/PG19.0 Bookworm の専用 guest で `98bea38` の一時 source copy に
**ログ計測のみ**を加えて同じ focused SQL を実行し、各 exit 0。
元の C/テストには計測を保存していない。1代表を共有する180 occurrence で、
固定 node と `IS NULL` 式の heading 不成立は既存 site 1・heading 不成立179、
全179で input record を保持。親一行は Boolean 非 nullable `TRUE`、
OPTIONAL MATCH の NULL 拡張でも一行 `TRUE`、flags なし。
固定 node と property の対応例、pattern shorthand、相関 star は各々
既存1・再構成179。対応 helper は独立計画2例との限定比較であり、
不成立179件の result heading の構造比較ではない。tagless NULL と exact
scale 4 の bound parameter を含む例でも既存1・不成立179、親は一行
非 nullable Boolean `FALSE`。これは入力 record/親 Boolean の観測であり、
各値の inferred type membership の証明ではない。到達する `1/0` は 22012、
detail `Status: error: data exception - division by zero`、別名のない RETURN は
42000。最初の観測では後者を誤って 42601 と予想して suite が止まり、
実際の 42000 に訂正後、両版全 focused case が成功した。
計測 SQL SHA-256 `f91ee4f92ae07ce4994ef647398979ddcc6075ab35f69b064e0c6a304015aa51`、
計測済み一時 `plan.c` は `8a2d63c5a35afe6929fea477e12a58f782a9a9f77a9f7819a0acaf7fc694a045`、
`execute.c` は `da86fe19b41c635786489854bde3c549be04ba8b5df17cb948fab719f26d6471`。
ログとコピーは中間物として削除する。無関係な4構成の空再実行は行わない。

今回、実際の公開値の誤り・誤拒否・診断不一致は再現していない。
上の代表不在/子宣言型の残条件と、後述の一般的な
`emit_scalar_cast`/`emit_scalar_frame_result`/`form_projected_tuple` の値保存は別。
125 partial と通常 Bookworm の4未検証、P1/1.0.2 未完は不変。

## 前回の再開点：C8/C14 RETURN scalar の公開境界（2026-12-23）

実装基準は clean `be19b4bf88859edbf963e194779fd1b13c2c9e74`。今回の変更は
本書だけで、production・helper・回帰・台帳の変更や新たな runtime 実行はない。
既存 proxy の再実行や4構成の空再実行はしていない。以下は補正済み分類と実 C の
接続の読取結果であり、全入力の membership 証明や C8/C14 の pass ではない。
新たな型/値の不一致・descriptor 脱落の再現は得ておらず、修正候補はない。

**有限な入口の範囲:** `expressions.csv` の §§20.1–4、20.7、20.9、20.11–12、
20.20–24 と `types.csv` 等の predicate 分類を `query.h:1135–1170` の33 scalar
kind に対応付けた。下表の26 kind は必須 scalar の入口またはその内部部品で、
`REFERENCE` の先の aggregate/EXISTS/element を別に展開する。
残る7 kind の利用者構文は `CAST`=GA05、`XOR`=GE07、
`NUMERIC_FUNC`=GF01–03、`BYTE_LENGTH`=GV35、
`CONSTRUCTOR`=GV45/GV50、`FIELD`=GV45、`TYPED_TEST`=GA06。
これは内部変換を一律除外する意味ではない。例えば `let_conversion` が作る
CAST は明示 CAST と別で、その caller は今回の必須 RETURN 入力には含めない。
文字列長の2綴りは同じ CHAR_LENGTH、符号は ADD/SUBTRACT の単項枝に入る。
TABLE/LET/NEXT/SELECT、list/record/path constructor、任意の numeric function と
byte/temporal 演算を必須の欠落数へ加えない。open property の各種値を演算に
渡す必須経路と、任意の型/constructor を直接記述することも区別する。

**共通の型公開先 P:** `plan_query:50208` の `resolve_result_layout:14941` は先に
RETURN/aggregate/ORDER を整理し、SQL 呼出元が要求した element reference carrier と
matched image の選択、staged 入力の収集を行う。続く `plan_query:50284` の
全 projection に対する `resolve_result_expr` の後、`resolve_working_types:49793` が
`projection.input` と `return_row`、`gql_ungrouped_item` の宣言/評価/operand
context を選ぶ。field 型は reference の特例→lexical heading/代表 element→
`gql_projection_site_type:49033` の順で確定し、`return_table`/
`projection.output`→terminal の列除去→`primitive.result`→
`working_types.h:gql_finish_linear` の `composite.result` に到達する。
この順序は値の実行より前であり、同じ field 型が各行の occupant を表す。

| 必須 scalar の入口・内部 kind | 宣言型/NULL・後着入力を確定する実 C | 値を公開する経路（いずれも型公開先は P） |
| --- | --- | --- |
| LITERAL：exact/approximate、Boolean/UNKNOWN、文字列、NULL、principal、parameter | `scalar_type_for_context:2919` が bound type、literal、default NULL を区別。`expression_descriptor:5937` は literal の NULL 状態と family、`gql_scalar_declared_scale` は尺度を読む。parameter の優先/復元は下記。 | `bind_scalar_literal:15685`→`bind_unshared_scalar_literal` は Datum/NULL と carrier を plan 引数に保持。unit は `emit_unit_scalar`→`emit_projected_scalar:36729`→`emit_scalar_cast:31020`、行入力は下記 R。 |
| REFERENCE、PROPERTY：element/property と scalar 内の参照 | 直接参照は `resolve_expression` の ELEMENT/PROPERTY/GRAPH_ID/ELEMENT_REFERENCE 枝、scalar 内は `resolve_row_scalar_inputs:7406` が束縛する。後者は子を解決後に `resolve_scalar_comparison_nulls`/`resolve_open_scalar_result:7277` を呼ぶ。`resolve_scalar_property:4901`/`resolve_reference_property:4946` は element source を確認。P は row binding、既知 source descriptor、IV011 の nullable scalar union を区別する。 | 直接 field は `emit_result_operand:24060`→`emit_result_input_ref`、element image が必要なら `emit_result_expr` の hydration 枝。scalar 内は row 引数または staged/packed binding として R へ。element reference/image/内部 graph-local ID は scalar payload と別契約。 |
| ADD、SUBTRACT、MULTIPLY、DIVIDE（単項符号を含む） | `scalar_operator_type:3536` と `scalar_request_exact_scale:32058`、`factor_bounds`。単項は primary の descriptor、二項は演算の型/尺度。open 数値の P は exact/float の union、未知の尺度は明示した最大 domain。異尺度の規範判断は C30 のまま。 | `emit_scalar_cast`/numeric emitters または R の frame evaluator。SQL numeric に収まることだけでは inferred exact scale への membership を証明しない。 |
| NORMALIZE、CHAR_LENGTH、TRIM、UPPER、LOWER、LEFT、RIGHT、CONCAT | `resolve_string_family`/strict input 解決後、`expression_descriptor` は文字列元と追加 operand の NULL 性を分ける。CHAR_LENGTH は ID068/尺度0。framed string は family を STRING として保つ。LEFT/RIGHT の長さ NULL は C26 の判断を変更しない。 | `emit_projected_scalar`/`emit_scalar_cast` または R。SQL text と lossless property frame の相互変換は公開 adapter まで区別する。 |
| NORMALIZED、COMPARE、IS_TEST、NOT、AND、OR | `scalar_operator_type` は Boolean carrier、`two_valued_predicate` は総述語の material Boolean、それ以外は descriptor の nullable Boolean を区別。比較の operand 宣言と NULL 文脈は result の宣言とは別。 | `emit_required_scalar`/`emit_scalar_boolean:29768` または R の `eval_boolean_program`。UNKNOWN と SQL NULL を carrier 一致だけで推定しない。 |
| CASE、SIMPLE_CASE、CASE_OPERAND、COALESCE、NULLIF | `choice_results`→`choice_result_descriptor`/`resolve_union_operand` が結果枝を結合し、selector/WHEN operand と区別。`reference_expression_type:5663` と P の row は参照結果の NULL 性を決める。`resolve_result_expr:10532` の通常 adapter と wide 内の事前解決を別扱いにする。 | `emit_scalar_conditional`/`emit_scalar_cast` または R。未選択枝も宣言型へ寄与するが値を評価する意味ではない。NULLIF の比較と ELSE の別 occurrence も保持する。 |
| REFERENCE の aggregate：COUNT/SUM/AVG/MIN/MAX、ALL/DISTINCT | `resolve_result_expr_internal:9624`、P の unit operand と `gql_projection_site_type` の aggregate 枝。COUNT は material ID069、unit MIN/MAX は operand、SUM/AVG は exact scale 等を読む。明示 GROUP BY/horizontal/追加 aggregate は別。 | `emit_result_expr:24208` は operand なし COUNT、staged、unit reference extrema、残る unit aggregate を分離し `emit_result_operand` を呼ぶ。NULL 除去と warning は C24/C31 の独立条件。 |
| REFERENCE の EXISTS（scalar に埋め込む場合を含む） | `resolve_exists_match_internal` と child の型解決。P は material Boolean。共有 occurrence の再構成は下記 L。 | 通常/outlined SQL または R の probe。child の表は非空性で消費され、child の結果 scalar をそのまま外へ公開する経路ではない。 |

**parameter と後着更新:** `execute.c:gql_read_bound_parameters:6255` は
Boolean/int/float/string/exact と typed NULL の情報を `GqlValue` へ復号する。
`parse.c:value:3199–3228` は request dictionary を先に検索し、見つからない場合だけ
`gql_session_value:5804` で session 値を復元する。material exact の literal scale と
typed NULL の `bound_exact_scale` は `scalar_request_exact_scale` で別に読む。
`resolve_row_scalar_inputs` の子→親更新、staged の `resolve_staged_scalar_inputs`、
最後の P までが宣言の経路で、Datum/frame の binding と SQL 実行は別の値経路である。
既知 descriptor は `scalar_type_for_context` が JSONB carrier より優先する。
既往の select_input producer→`source_column_descriptor` 接続は任意境界として
保存し、今回新たな必須 constructor として数えない。

**値経路 R と最後の consumer:** 通常 row は `emit_result_operand`→
`emit_numbered_row_scalar:38804`→`emit_projected_scalar`。
wide は `resolve_result_expr_internal` の `>GQL_QUERY_MAX_RESULT_TERMS` 枝で
row 解決/choice を確定した後、`plan_scalar_program:20021` または
`plan_hybrid_scalar:38785` が `scalar_program`/`wide_result_sql` を作る。
前者は `emit_compiled_scalar_value:36836`→`property.c:eval_property_program:4341`
（`eval_boolean_program` 等）→`emit_scalar_frame_result`、後者は保存 SQL を使用する。
staged は `resolve_staged_scalar_inputs` 後の `emit_staged_result_scalar:38863` で
通常 scalar または program の element arm を出力する。wide の早期 return は
通常 projection adapter を通らないが、後続 P を省く意味ではない。

`execute.c:6725–6750` は GQL result の表/field 数/順を確認し、`6785–6830` は
呼出元 SQL descriptor と carrier を照合する。許された互換変換だけを
`gql_compatible_request_projection_type:3166`→`form_projected_tuple:847` へ渡す。
stream の `result_receiver_receive:2006`、cursor の `fetch_result_rows:4254` は
変換の有無を分けて tuplestore に格納する。ここは任意の GQL descriptor に対する
値 membership の一律検査ではなく、SQL OID 一致だけをその証明としない。
逆に全行へ新しい動的検査を追加しなければ不適合、という結論にもしていない。

**型比較と membership は別:** `types.c:gql_type_precedence:206` は順序用
`type_key(...,true)`、`gql_types_compatible:456` は precision/length の一般的等価判定
ではなく、`gql_store_candidate:446` は変換候補の関係である。どれも単独では
§4.12.1 D3/D4/D5 の外延的等価・包含・at-least を証明しない。
構造の確認には family/nullable、numeric の base/preferred/radix/precision/scale、
該当すれば field/item descriptor を別に見る。値は `gql_compile_type_test:2313` が
inferred scale を含む bounds を生成し、`property.c:pg_gql_scalar_is_typed:6723` が
元 frame の family と数値範囲/最小尺度等を検査する。丸める cast の成功で代用しない。
既存 `test/types.c:check_unit_numeric_membership` と
`pg_gql_test_scalar_table_membership` はこの接続の局所証拠で、今回実行し直していない。

**今回閉じた対応と、残る具体的な接続条件:**

- 必須 scalar kind→解決関数→P→R→SQL consumer の分類を上記で固定した。
  未知の constructor 名を理由に探索を繰り返す段階ではない。残る中心条件は、
  同じ AST の declared descriptor と SQL/bytecode/hybrid の各値について
  `decode(公開値, carrier) が当該 field 型に所属する` という関係を、leaf から
  composition へ保存すること。`emit_scalar_cast`、`emit_scalar_frame_result`、
  `form_projected_tuple` の境界を別々に閉じる必要があり、型ポインタの転送では足りない。
- 調査前の残件 L=`bind_exists_occurrence_sites:45061` は既存 child site、代表 site 不在、
  非 unit 入力、heading/star/shorthand を構成できない場合を明示して分岐する。
  `resolve_working_types` も未解決 ambient record/select_input site/無名 projection では
  早期 return する。局所残件はこれらの guard に入る**必須 child occurrence**の集合と、
  その consumer が Boolean の非空性だけか、別の宣言 site を必要とするかの照合。
  全 root 公開型の脱落が再現したという意味ではない。代表との precedence 一致だけを
  occurrence ごとの構造/membership 証拠へ昇格させない。
- `pg_gql_test_scalar_table_membership:3521` は単一 scalar 列/行数を検査する。
  空 bound dictionary を使うため session fallback は覆うが、任意の request-bound
  dictionary を渡す API ではない。JSONB 入力の再 frame 化は文字列だけで、
  全 JSONB 数値/構造/参照の汎用 consumer ではない。既存の material/typed NULL scale4
  と parameter なしの回帰は保存し、この helper で全 constructor を検査済みとはしない。
  node/edge、複数列、各 optional/null-extension 行は各専用 consumer の契約と照合する。

§4.17.2 の分類では parameter/value specification の元 site は static、一方 RETURN
の各行 field、property の row occupant と amended evaluation record は dynamic。
計画時に descriptor が既知、SQL 引数が `PARAM_FLAG_CONST`、最適化で定数になったことは
dynamic site を static に変更しない。C14 全般の中間 operator まで今回閉じていない。
C8/C14 と C5/C9/C13/C15/C19/C23–26/C29–30 の依存、125 partial、Bookworm の
4未検証、P1/1.0.2 未完は不変。次は上の既知の境界の保存条件を選び、
新たな具体的反例がある場合だけ最小修正・回帰へ進む。

## 前回の再開点：MATCH 構文証拠の統合（2026-12-23）

構文担当の候補 `1b85fb161e82a620cbf8916d15ed3eb8c4650da0` 単独を、
`47b456623634486b7ad9be5bbcac98fafb34d6d5` の上に
`546e4fb7c7a53a5f8d4ea7b873873ec2b9a2c18a` として採用した。候補の祖先には
旧 simple CASE の別コミットが含まれるため、祖先全体を再適用していない。
差分は `src/query/parse.c`、`test/types.c`、`test/sql/query_binding_tables.sql`、
`test/conformance/index.py`、同 README、`test/check_conformance.py` の6ファイル。
`parse.c` の変更は regression 専用 `pg_gql_test_literal_tokens` の token 分類だけで、
字句解析・production 実行の挙動変更ではない。台帳 verdict は変更なし。

MATCH の pattern fixture は18入力（受理15・拒否3）を追加し、全体は166→184
（受理121→136、拒否45→48）。補正 XML の必須 production
`195, 202, 204–213, 215, 219, 224–230, 232` について、選択した XML 導出を
計画前 C AST と公開値に接続する。方向、label の演算子優先順位、property pair、
限定された WHERE を区別するが、すべての構文枝・prose 条件を証明しない。
実際の監査では `202` は旧 corpus でも導出済み、`234` は今回未訪問。
`gql.flag` が空であること単独を最低必須の証拠とはしない。

統合側で同じ BNF XML（SHA-256
`24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f`）と
同一監査定義を使い、旧 `47b4566` と統合 `546e4fb` を独立に静的照合した。
327必須 production の導出ありは142→181（+39）、C AST 対象 subtree の
構造上の候補は65→119。1,072 site 行は sampled 281→362、partial 65→66、
unverified 708→626、external 18→18。327 production 行は site 行とは別。
site ごとの XML/C witness 同一入力の交差も出力可能だが、同一 production の
複数 occurrence を個別に識別せず、完全な C 分岐 trace ではない。数値はいずれも
実装欠陥数や適合率ではない。

別担当の報告では、候補 `1b85fb1` を PG18.7/19.0 で実行し、各184行の実 CSV
を corrected XML と照合、index は `2024.csv` と一致し、静的テスト23件が成功。
統合側でも `python3 -B test/check_conformance.py` は23/23成功したが、
runtime CSV・index・4構成は再実行していないため、その実行結果は候補側の
報告として区別する。§5.2 L1.1–L1.5 は partial を維持する。
旧7b302c8の4構成集計は引き続き当該 SHA にのみ帰属する。

## 前回の再開点：C2 中間表の観測境界（2026-12-23）

基準 `2cef4e5f02e1cb45fc5c98a827993caace6ae910` の実装を変更せず、
§4.3.6 と必須 ambient query の論理 site を SQL 生成・結果 consumer に接続した。
§4.3.1 は object の内部識別と copy の新 identity を規範的に定義する一方、
global identifier は定義上の用途である。**物理 UUID や中間表ごとの格納 ID が
存在しないことだけでは不適合としない**。下記は必須経路の観測に関する
実装関係であり、規範上の identity の存在を消去する主張ではない。

列挙範囲の根拠は、補正済み `test/conformance/query.csv` の §14.3 ambient
sequence と §14.4/14.9/14.10/14.11、§16.3/16.4/16.16/16.17、および
`predicate-decisions.csv` の §19.4 である。必須の statement 軸は MATCH、
ORDER BY、RETURN とその nested EXISTS に分解できる。§16.4 の pattern 条件は
必須だが、独立 FILTER と §16.13 WHERE は GQ08、SELECT 内 WHERE は GQ01、
明示 GROUP BY は GQ15、OFFSET/LIMIT は GQ12/GQ13 に属する。
`RETURN DISTINCT` と各行の暗黙の aggregate は除外しない。任意機能を使う内部
書換えと、利用者が任意構文を書くことも区別する。

| 論理操作と identity の分類 | 実装での表現・次の consumer |
| --- | --- |
| root/child unit | §4.8.2 の root は新 unit table、child は unit と record copy（明示 override は別）。`execute.c:pg_gql_request`→`descriptor_defaults.h:gql_root_input` は request ごとの単一 unit row と型を作り、`parse.c:gql_parse_query`→`parse_query` は型を `program_input` に渡す。`plan.c:plan_query` と `emit_fixed_match_chain` は unit seed を SQL `VALUES` 等として使う。`init_exists_types` と `plan_nested_fixed` は child の amended record と local unit scope を扱う。descriptor の再利用は表 object の identity 再利用を意味しない。 |
| wrapper 間 transfer | §14.3/14.2/14.1 の継承と結果割当は同一の論理表を引き渡す操作。`working_types.h:gql_start_linear`/`gql_finish_linear` は input/output/result **型**を転送し、`resolve_working_types` の projection→primitive→composite、`finish_fixed_read_plan` の SQL と executor が行を次へ渡す。型ポインタの一致自体は runtime object identity の証拠ではない。 |
| MATCH とその条件 | §16.3 の候補・結合表と §14.4 GR1 の列除去 copy は新表で、working table site はその結果へ置換される。`gql_linear_prefix`/`match_working_types` は heading、`gql_pattern_sites` は相関 record の可視範囲を構成。`plan_query`→`emit_fixed_selected_match`/`emit_fixed_match`、または `emit_fixed_match_stages`→`emit_fixed_match_chain` は graph 行の結合、条件、必要な CTE 境界を生成する。続く MATCH/RETURN がその行を消費する。複数論理表は一つの SQL join に融合でき、列除去や row copy も必ずしも独立した物理表を作らない。OPTIONAL の内部 CALL 相当と NULL 延長は必須経路として別に保持する。 |
| ORDER BY | §16.17 の sort は新しい ordered table、§14.9 の不在 OFFSET/LIMIT は入力をそのまま継承する。`gql_page_site` は型と preference を保ち ordered を設定し、`emit_fixed_match_stages` の page CTE または `finish_read_plan` の SQL ORDER、必要時 `execute.c:finish_result_sort` が行順を consumer へ渡す。terminal ORDER 後の §14.10 GR1(b)(ii) の列除去は新 copy であり、空の除去集合でも論理上は copy；`gql_without_columns` は型を表す。 |
| RETURN / DISTINCT / aggregate | §14.11 GR2–6 は新 RETURN_TABLE、各入力 occurrence の record 構築、任意の DISTINCT copy、さらに新 FINAL_TABLE を指定する。`resolve_working_types` の `return_row`/`projection.output` は型と preference、`finish_read_plan` が呼ぶ `emit_result_select`/`emit_result_expr` と `emit_result_source` は行ごとの値、`emit_result_select_prefix` 等は DISTINCT を処理する。`item_sites.h:gql_ungrouped_item` と `emit_result_expr` の unit operand は各行の子 context に対応する。明示 GROUP BY/PART は任意であり、必須の per-row aggregate と混同しない。`RETURN *` で同じ row **型**が共有されても同じ表への transfer とは判定しない。 |
| nested EXISTS / client | §19.4 の子 query は結果表の非空性を消費し、表 reference 同士の等価性は求めない。`resolve_exists_probe`→`plan_nested_fixed`→`finish_nested_fixed_result` は相関と完了結果を扱う。通常の公開 `gql.request` は `execute_query` で `ReturnSetInfo` の descriptor/tuplestore を初期化し、`stream_result_rows`/`result_receiver_receive` または cursor の `fetch_result_rows` で行を格納し completion を報告する。§4.8.4 の regular outcome は表そのものであり、表 reference 値とは別。ここで行・型・順序・status は観測可能だが、公開 SQL 結果に中間表 identity を比較する handle があるとは確認されていない。 |

上記の列挙は**論理 statement 種別の範囲**であり、planner 全 dispatch の完備証明ではない。
この最低構文では中間 working table を値として捕捉・比較する consumer は特定できず、
`types.csv` は表値式を GS02/GP08/GV61、明示 NEXT を GQ20 に分離する。
任意 `plan_scalar_tables`、`emit_table_row_identity`、`expose_table_rows` の
参照表現を必須中間表の物理 ID と混同しない。ただし外部 parameter/client
interface からの全 reference 持込み・再取得が不可能という一般証明ではない。

従って、必須範囲で候補となる抽象化は、論理 event ごとに fresh な抽象 object を
割り当て、転送は同じ object、copy は新 object に対応付け、融合した SQL operator
は区別可能な行の多重度・型・順序・評価/診断と参照**列の referent**を保存する
というもの。これは妥当性を検討するための simulation obligation であり、
SQL/descriptor がそれを全経路で満たす証明ではない。残る具体条件は
`plan_query` の固定・packed・staged・optimized count と nested/outlined EXISTS
の各 dispatch で同じ論理 event/consumer に対応すること、順序と多重度・警告・
空入力・参照列を保つこと、公開 API および必須 parameter 経路に表自身の
identity 比較を可能にする別 consumer がないことを確認すること。
規範上の observable interface の解釈と、C1/C20/C21/C29 の graph/element・
値比較・評価順序の証拠も残る。今回新規実行・production・台帳の変更はなく、
C2 四規則は partial、従来の4構成の検証 SHA も変更しない。

## 前回の再開点：C2 identity producer（2026-12-23）

`b19b35a26432b816bc524375f7272e1c279f9cea` の実装を変更せず、
§4.3.1 D1/D2、§4.3.3 D1、§4.4.2 L1.1 と §4.4.4 の適用先を
補正済み台帳・既抽出 ISO 本文で分類した。原本からの抽出と本文の byte 一致は
前回 coordinator が独立確認済み。**最低必須で実際に到達する集合**は、
GC04/GG01 の catalog graph 作成・置換、MATCH で扱う graph 内の node/edge、
初期単位表から MATCH/RETURN 等の各必須 site で生じる中間 binding table。
node/edge は graph に従属する二次 object であり、local graphid だけを
global identity としない。§4.3.3 D1 の graph type と named procedure は
primary object の規範集合に含まれるが、選択した最低構文では GG02/GP08 等を
要する生成・参照が未到達。GG05 の `AS COPY OF`、GS02/GP08/GV61 の
値としての TABLE、GQ20 の NEXT、GQ08 の LET 等も別の任意経路。
ただし中間 binding table 自体は必須であり、§11.2 の TABLE 式が任意だから
§4.3.1 D1/D2 の中間表の責務まで除外しない。

| object / producer と寿命 | 割当→転送→比較の実 C 接続と残る境界 |
| --- | --- |
| catalog graph | `ddl.c:mark_new_graph_instance` は新設 `_graph.generation` に random marker を一度だけ刻む。`gql_graph_identity` は metadata OID と marker（既存 graph なら namespace/node/edge relation の legacy key）を組にし、mapped site を分離する。`execute.c:init_request_session`/`apply_session_edits` は graph handle を session に保持し、`gql_resolve_session_graph` は再利用された OID/名前にも instance を照合し削除時 `22G11`。任意の graph 値式では `plan.c` の graph reference 解決→名前 literal も通るため、live name と pin された session handle を混同しない。CREATE/REPLACE の全 catalog/transaction 履歴は C1/C18 に依存する。 |
| node / edge | `sql/pg_gql--1.0.0.sql` の graph 別 `_ids` は `id_seq` から局所 ID を予約し、node/edge insert trigger は native storage の `_incarnation` に UUID を新規発行する。`plan.c:emit_matched_reference`/`emit_packed_matched_reference` と `execute.c:pg_gql_matched_element_reference` は既存 MATCH 行の graph OID・ID・incarnation・node/edge 種別を frame に転送する。`pack_element_reference` は外部 bound reference を実際の graph/element に照合してから同じ frame を作る。`record.c:gql_compare_element_references` は system/database/graph/kind/id/incarnation の frame 全体を比較し、`plan.c:lower_fixed_element_comparison` は同 graph・同 kind のときのみ ID 比較へ縮約、越境時は frame 比較へ送る。`property.c:compare_open_property` も同種の frame を比較する。名前・ラベル・property/同じ局所IDだけでは identity としない。物理 row lifetime と全 optimized/packed caller の証明は C1/C20/C21 と共有する。 |
| 必須の中間 binding table | `descriptor_defaults.h:gql_root_input` が unit table、`working_records.h:gql_working_table`/`gql_without_columns` と `working_types.h:gql_start_linear`/`gql_default_input`/`gql_default_output`/`gql_declare_matches` が type/order/heading と各 site の受渡しを生成する。`plan.c:publish_projected_aggregate_types`、`plan_query` の projection/terminal/primitive site などで新しい論理表と継承 site を作るが、これらは**型記述子と行の組立て**で、runtime の global object ID の割当証拠ではない。必須 site ごとの「新表／同じ表の転送／record のコピー」を、`GqlQuerySites`→SQL materialization→consumer の全経路に対応付け、ID が必要となる観測点の有無と §4.3.6 の copy/new-table 条件を確定する必要がある。任意の TABLE 値の UUID をこの未接続の代用としない。 |
| 任意の値としての TABLE / graph copy | `parse.c:table_token` は session literal/LET の private token、`plan.c:emit_scalar_parameter` は直接 literal に評価ごとの UUID、`emit_table_row_identity` は LET の行 ordinal、`plan_scalar_tables` は queried TABLE の結果行と UUID を組み立てる。`execute.c:expose_table_rows` は公開 JSON から private marker を外す。`equality_operand.h` は TABLE 比較の最後の ID slot を抽出し、`property.c:pg_gql_equal_scalars` は value/payload 比較と区別する。別 graph への optional GG05 copy は `ddl.c` が行を転送するとき destination trigger に fresh incarnation を発行させる。これらは任意機能の回帰根拠であり必須 D1/D2 の完了証拠には算入しない。 |

§4.4.2 L1.1 の必要な comparable reference pair は同じ static base の
node/edge/graph/table 参照と、別枠の概念上の構築値比較。レコード・リスト・パスは
参照値ではなく、値の各成分の比較は `property.c:equal_jsonb_containers` 等と
§19.3/§22.12 の条件で C21/C29 と突き合わせる。GA04 による異なる base 間の
universal comparison は必須に算入しない。通常の `gql.graphid` の比較は同一
graph 内に限り、跨る場合は graph OID/incarnation を運ぶ frame を使う。

既存 `query_graph_ddl/open_identity` は同じ graph の属性変更前後・異 graph の
同じ局所 ID・削除/再生成後の incarnation、任意 graph copy の鮮度を検査する。
`query_minimum/table_identity` は同じ参照の forwarding と同値 payload の
独立 TABLE の差、行ごとの LET/CASE/COALESCE/DISTINCT を検査するが後者は
任意経路の例示である。現 tree の PG18.7/19.0 Bookworm で
`query_graph_ddl query_minimum` 各2/2 成功。必須 identity の collapse/reuse や
誤比較の再現はなく、新規 production/test/台帳変更なし。
**未完条件:** 中間表の全必須 producer と descriptor-only site の区別、
§4.3.6 の各 copy/new-table から実 materialization/identity の対応、
constructed 値の comparable relation の全必須 family、graph/element の
全 caller と寿命を閉じること。現行の C2 四規則は partial を維持し、
この局所追跡を全 producer の証明や合格数の増加と扱わない。

## 前回の再開点：構文証拠と graph scope（2026-12-23）

構文候補 `0c2b8d2753be71ffe975249d4ae0f22938758a1f` を
`b03cd7b276231f5196bb26c8a296100ae9ca01dc` に採用した。差分は
`test/types.c`、`test/sql/query_binding_tables.sql`、`test/conformance/index.py`、
同 README、`test/check_conformance.py` のみで、production C と規則判定は変更なし。
先行する membership 修正、数値診断回帰、匿名 path 文書は保持した。

補正 XML の必須 §20.7 production `466 468 471 472 473` を simple CASE の
pre-planning C AST と公開実行に接続した。永続コーパスは162→166入力、
121受理・45拒否（追加4入力は受理3・拒否1）。同一監査定義で旧162入力の
XML 導出あり137 production、新166入力では142で、増分は上記5件だけ。
旧来の unrestricted derivation 118とは別の集計である。
report 全1,399行は327 production 行と1,072 XML site 行からなり、後者の状態は
sampled 281、partial 65、unverified 708、external 18。これらは規則 verdict や
適合率ではない。runtime 照合済み C AST subtree 内に名前が現れる production は
65、未接続262であり、全 C 分岐の coverage を意味しない。必須親にも任意の枝を
含む。471 の choice 2、473 の choice 2–9 はこのコーパスでは未観測。

XML 導出自体が未訪問の必須 production 185件の ordinal 集合は次のとおり
（範囲の両端を含む）。未訪問は実装欠落を意味しない。
`54-56, 59-60, 64, 195, 204-213, 215, 219, 224-230, 232, 234, 289-290,
292-296, 298, 301, 306, 359-363, 368-371, 373, 377, 419-422, 428-429,
445, 448-449, 459-460, 479-480, 482, 488-489, 519, 527-528, 531, 554,
560, 605-606, 608-612, 618-619, 621-622, 628, 633-635, 639, 642, 646-660,
662, 704-705, 707-708, 710-713, 715-725, 728-753, 755-759, 763-767,
772-777, 782-785, 787, 789-790, 792-795, 797, 799, 801, 804, 806, 808,
811, 813-814`。

上記 `b03cd7b` の clean tree `2a5fba04ab0a0f55fd70aba79929da0a7685d3fb`
から PG18.7/19.0 Bookworm で `query_binding_tables query_minimum query_semantics`
各3/3、`test/t/005_client.pl` 各10/10 が成功し、同候補から166行の実 CSV を
両版で export した。CSV の SHA-256 は両版とも
`b3a49c9c1f97659bd433c188576512b4cb4e8a0a180d8de984b2dca88a37e181`。
`test/check_conformance.py` は21/21。補正 index と required-site report は
両 CSV を渡して照合し、index は `test/conformance/2024.csv` と一致。
index/実 CSV 照合は、この子セッションが許可された既存 `p0/iso.txt` を既抽出本文として
供給して実行した。別途 coordinator が、読取を許可された原本 PDF から
`pdftotext -layout` で新規抽出し、既抽出本文との `cmp -s` が exit 0、
byte-identical であることを独立確認した。原本 PDF の SHA-256 は
`c0627ae0ccf3c466415676c0221cba7d5a7f82c28d751fdc38f3e319984b415d`、
新規抽出本文と既抽出本文の SHA-256 はともに
`092c30bf91a959dd59aa4377f732828f41bb6711ced4113df2d40b840b07d90f`。
原本抽出の専用一時ディレクトリは coordinator が削除済みと報告した。
子セッションが原本 PDF を直接開いて index を実行したとは扱わず、抽出同一性の
独立確認と上記 index/実 CSV 検証を区別する。今回の追補は文書のみで、
index・CSV・ビルドを再実行していない。
BNF XML は `24f9a9208f98a03cf8cede601e584b4b6725c99352fc5b5dd0aad91442fd258f`、
conditions XML は `5ca8c593068eff9f727fa7a977ecae047790ff78c8ad2c3c7f385a070d2b6d8e`、
implementation-defined XML は `d559259526edd28b53ecd5b3aa8372fc571ce98c28fd35ebfaae9d2558ff5a85`、
implementation-dependent XML は `def82a2305b5740b08bbc132ecba1d5e4e097a6665fe97341cb12723a3eff87d`、
report は `1fba31767255204cefe793026e22b5298a324c04bc524e9c0095f0fccb5ae905`。
実 CSV の一つの AST を一時破損すると検証は拒否し、未訪問185行が
`unverified` かつ XML witness 空であることも確認した。
§5.2 の L1.1–L1.5 はすべて partial のまま。
実 XML と C 全分岐・親 site の対応、未選択枝と lexical external 条件は未完。
新たな4構成の空再実行は行っておらず、従来の結果は引き続き
`7b302c81202702849acd035b47e092f3b3eadaa7` にのみ帰属する。

C18 の独立調査では必須経路の誤受理/誤拒否は再現されなかった。
§6 SR7(a)/(b) の session graph 未設定時の IG site と WGS omitted/site 占有の
字義の整合は、§4.7.5、§16.2、§16.3 SR23–24、§22.1 および確認した Cor.1
でも未解決であり、規格解釈と経路根拠不足を分けて残す。
`execute.c` の home→session identity、`plan.c` の未指定 pattern→working graph/
不在時 `42000`、EXISTS の active/parent graph 継承、および保存 identity の
削除/置換時 `22G11` を局所追跡した。別担当の PG18/19 各
`query_semantics`/`query_minimum` は成功、TAP004 generation assertion は読取のみ。
全必須構文出現点・child caller・最適化/outlining/batching の全経路は未証明で、
SR7 は partial、既存 open decision を維持する。

## 前回の再開点：数値リテラル診断（2026-12-23）

テスト基準は `75e7651de5d35d87b70f314eb2573bbb523e5b02`、匿名 path の
文書候補 `14b9b1ee0932f034b609fb4d1354a5bdd9e58abd` は
`318ece7d1590a91ebee6f6521359ed449bf7e3eb` として採用済み。今回の production C・
台帳判定の変更はない。4構成の結果は引き続き検証時の
`7b302c81202702849acd035b47e092f3b3eadaa7` にのみ帰属する。

C31 の `numeric_literal` 範囲外分岐を追跡した。接尾辞なし科学表記自体は任意の
接尾辞機能を要しないが、`1e309` は字句として有効でも binary64 範囲を超え、
§21.2 SR20 を満たさない。§5.3.2.3 IE005 の非適合 source の扱いと §4.7.3 の
適用条件を区別し、この例の `22003` を最低必須の診断と断定しない。本実装の
IA004–IA006 は範囲外リテラルの `22003` を文書化している。
`numeric_literal` の `strtod` 後の非有限/最大値超過検査が `parse_error` に
`22003` を渡し、request context のとき status detail を付ける。
`pg_gql_request` は実行前に parse し、エラーでは completion を報告せず
`PG_FINALLY` で context を復帰する。`gql.flag` は feature 検出であり適合性の
証明ではなく、同入力は parse で失敗し request detail を付けない。

既存 `query_semantics/numeric_literals` は `1e309` 等の request の code/detail
を覆っていたが、libpq でこの発生点から session status までを直接検査していなかった。
追加した回帰は `gql.flag` の `22003`/detail 不在と、未選択 CASE の `1e309` が
到達し得る `1/0` より parse 時に先に拒否される実装順、libpq の SQLSTATE・
message・detail・completion 不在、結果解放後の session status を照合する。
複数不適合時の規範的な優先順を意味しない。PG18.7/19.0 Bookworm の
`query_semantics` 各1/1 と `test/t/005_client.pl` 各10/10 が成功。
一時 mutation で数値範囲外の request detail を除くと PG18 の client 回帰が失敗し、
元に戻した。production 修正を要する欠落はこの分岐では確認していない。
`23.1:22003` 全体の他の発生点・委譲・評価順序は未完で partial のまま。
台帳全体の合格数を更新していない。

<a id="p1-dependencies"></a>

## P1 完了に必要な閉鎖依存表（2026-12-23）

表の作成時基準は `6e6005bc74cfe9bc4a800c88a9593c7cdca46197`。実行・台帳の4構成結果は
`7b302c81202702849acd035b47e092f3b3eadaa7` に帰属し、下表は新たな実行結果ではない。
Q382 の Bookworm/同期 `rules.csv` と現行の静的台帳を照合すると、必須1,325件の部分125件の
キー集合は3者で一致する。Bookworm は別に未検証4件、同期環境は未検証0件。
現行台帳では Q382 から basis/tests が10件更新されたが scope/verdict は不変。
Bookworm の4件は `verdict=pass` でも `result=unverified` であり、未検証のまま扱う。
部分125件は欠陥125件ではなく、次表は各キーを**主担当の1群にのみ**割り当てる。
同じ不変条件を他群が参照する場合は依存として記し、再加算しない。

**共通の閉鎖条件:** Cor.1 適用後の条文・適用条件を実装と独立に特定し、
`必須/任意 → 入口・型/値/NULL・順序 → 到達 site/分岐 → consumer → 公開型/値/診断
→ 規範期待値 → 証拠/未到達理由` の有限対応を作る。必須経路の各分岐について
コードの到達・保存・拒否を示し、境界・反例・構成差を検証する。有限表の完全性自体も
構文・dispatch・caller から示す。例の成功や物理 carrier の一致だけでは十分でない。
表の作業は判定に必要な閉鎖目標であり、現時点で全条文の必要十分性が確定したと主張しない。
未列挙の必要条件や規格解釈が見つかれば部分を維持する。次表の「根拠不足」は実装の
全経路根拠不足を意味し、既知の実装欠落を意味しない。未確認の C 接続もそう記す。

| 群 | 規則ID（各IDは一度だけ） | 必須到達の責任境界・残分類・閉鎖作業 | 依存 |
| --- | --- | --- | --- |
| C1 取引 | `4.2.1:D2` `4.6.2:P1` `4.6.3:D1` `4.6.4:D1` | 上記に host transaction class を分類。先行RC5履歴に加え、RR/Serializable の固定snapshot×pin と、PGで有効化した場合の prepared REPLACE×pin の commit/rollback を接続。coordinatorの2024本文要約と照合、Cor.1訂正の有無は未確認。全DDL・schedule、複数prepared/障害時、全参照寿命、savepointと外側terminationの規範関係は未証明、partial維持。 | なし |
| C2 同一性 | `4.4.2:L1.1` `4.3.1:D1` `4.3.1:D2` `4.3.3:D1` | 根拠不足。graph marker、graph 別 `_ids` と node/edge incarnation、任意 TABLE 値の token/UUID の割当点と主な転送・比較 caller は上記で分類済み。必須中間表は新表/transfer/copy の抽象イベントと SQL consumer の対応を保存し、物理 runtime ID の追加を一律要求しない。全 dispatch の freshness/copy simulation と外部 parameter/client の観測契約、constructed 値の比較可能性は未閉鎖。型記述子を object ID とみなさず C1/C20/C21/C29 と照合する。 | C1、C20、C21、C29 |
| C3 table/join | `4.3.6:D1` `4.3.6:D16` `4.3.6:D20` `4.3.6:D21` `4.3.6:D24` | 根拠不足と規格解釈。`plan.c:resolve_working_types`/`emit_fixed_match_chain`/`plan_nested_initial_batches`。入力 heading・共通 field・値・順序・出現回数から各候補と join を追う。D21 は §4.3.6 と §16.3 GR6(e)/(g) の operand 方向・段階の整合、D24 の異なる heading の適用を確定してから判定。 | C2、C8 |
| C4 規則の前後関係 | `4.7.3:L1.4` | 根拠不足。`parse.c:parse_error` から宣言・参照・LIKE・権限/read-only 検査までの接続は未完。適用段階・先行エラー・dead/live arm を規範と照合。 | C16、C17 |
| C5 site 継承 | `4.8.1:D3` `4.8.1:D4` `4.8.1:D5` `4.8.1:D6` `4.8.1:D7` `4.8.1:D8` `4.8.1:D9` `4.8.1:D10` `4.8.1:D12` | 根拠不足。`working_types.h:gql_default_input`/`gql_default_output`/`gql_finish_linear` → `plan.c:resolve_working_types`。構文 site×明示/未宣言×unary/その他×empty/regular の入出力/result 型と継承条件を全対応付け。 | C16 |
| C6 context | `4.8.1:D2` `4.8.2:L2.1` `4.8.2:L2.2` `4.8.2:L2.3` `4.8.2:D4` `4.8.2:D9` `4.8.2:D10` | 根拠不足。`plan.c:plan_nested_initial_batches`/`emit_fixed_match_chain` と `request_context.h:gql_push_evaluation`/`gql_pop_frame`。親→子→復帰で record/table、名前、型、値、warning を inlined/outlined/custom scan 別に照合。全 occurrence の対応は未証明。 | C2、C5、C8 |
| C7 状態配送 | `4.9.2:D5` | 根拠不足。`status.c:gql_status_description`、`request_context.h:gql_keep_first_warning`/`gql_complete_request`、`request_dispatch.h`、`execute.c:report_request_completion`、client adapter。nested request・host error・warning と completion の配送順/内容を接続。 | C31 |
| C8 site/候補共通基盤 | `4.12.1:D1` `4.12.1:D3` `4.12.1:D4` `4.12.1:D5` `4.12.3:D1` | 根拠不足。冒頭の26必須 scalar kind/部品→解決→`projection.output`/`composite.result`→SQL/compiled/hybrid/staged consumer を固定。残件は `emit_scalar_cast`/`emit_scalar_frame_result`/`form_projected_tuple` の descriptor と値の保存関係、共有 EXISTS の guard 別 child site、既存 membership helper の対象外 carrier。型の順序/互換/変換候補を外延等価・包含と混同せず、他群の規範条件と照合する。 | C5 |
| C9 membership/選択 | `4.12.6:D1` `4.12.6:D2` `4.13.3:D2` `4.14.1:D3` `4.14.3:D8` | 上記の81 open-property scalar witnessと consumer 対照は担当の限定観測。一般 CANDTSET・全候補重複と minimality/ambiguity・program-sign・多列/参照/中間行・union 双方向 assignment は未接続。順序/互換/格納候補と値 membership/包含は別。5 IDは partial。 | C8 |
| C10 repair | `4.14.4.1:D1` `4.14.4.1:D2` `4.14.4.2:D1` `4.14.4.2:L1.1` `4.14.4.2:L1.2` `4.14.4.2:L1.3` `4.14.4.2:L1.4` `4.14.4.2:L1.6` `4.14.4.2:L1.8` `4.14.4.3:D1` `4.14.4.3:L1.1` `4.14.4.3:L1.3` `4.14.4.3:L1.4` `4.14.4.3:L1.6` | 根拠不足。`plan.c:resolve_strict_choice`、`property.c:exact_numeric_candidate` と operand/frame の各 consumer。候補生成・静的拒否・動的選択・単回評価・NULL/未選択・ゼロ候補・到達失敗と診断を分けて追う。§4.14.4.2 と .3 の束縛範囲を混同しない。 | C8、C9、C13 |
| C11 record変換 | `4.15.4:D13` `4.15.4:D16` `4.15.4:D23` `4.15.4:D24` | 根拠不足。`plan.c:gql_combined_fields` と layout/rename/sort の consumer。field 名・順序・再帰型・変更前後の比較/代入を各変換に対応付ける。NEXT は任意として別記。 | C8、C9 |
| C12 assignment | `4.17.3:D3` `4.17.3:D4` `4.17.3:D5` `4.17.3:D6` `4.17.3:D7` | 根拠不足。`plan.c` の tag/型と `types.c:gql_type_precedence`、`property.c:exact_numeric_candidate`。source×destination×NULL×candidate 順位について保存/変換/拒否と理由を全必須 assignment site に接続。 | C8、C9、C13 |
| C13 正確数記述子 | `4.16.5.1:D8` `4.16.5.1:D9` `4.16.5.2:D15` `4.16.5.2:D19` | 根拠不足。`descriptor_inspection.h:gql_numeric_descriptor`、`plan.c:resolve_strict_choice`、`property.c:exact_numeric_candidate`。既知/遅延入力→型/site→尺度・精度・radix・NULL・値/拒否→公開を対応付ける。異尺度規則は C30 の解釈待ち。 | C8、C9 |
| C14 動的site | `4.17.2:D2` `4.17.2:D8` | 根拠不足。parameter/value specification の static 元 site と RETURN field/property/amended record の dynamic site を冒頭で分離。型が計画時に既知でも occupant の実行時判定とは別。既知の必須 scalar dispatch から全中間 operator の生成/consumer への対応と、共有 EXISTS child の guard 別の必要 site を閉じる。 | C8 |
| C15 NULL性 | `4.17.4.3:L1.1` `4.17.4.3:L1.2` `4.17.4.3:D1` | 根拠不足。`plan.c` の式/frame と公開 site。入力 NULL 性、NULL 生成/除去、総述語/UNKNOWN と推論型を対応付ける。長さ NULL の規範判断は C26。 | C8、C14 |
| C16 構文導出 | `5.2:L1.1` `5.2:L1.2` `5.2:L1.3` `5.2:L1.4` `5.2:L1.5` | 298 program入力・XML witness 249/327・残78と1,072 siteは不変、旧119/13群 baselineは固定。別指標の実C token occurrenceに加え、上記directory 7 IDについてIL020=0とGC04 schema-kindの拒否・root controlを22入力で接続。拒否suffixのC parseや成功導出を証明せず78から差し引かない。全字句枝・separator/prose・Unicode・token内全反復は未証明、AST subtree候補161も全導出/実C coverageではない。§5.2はpartial。 | なし |
| C17 規則適用 | `5.3.1:D6` `5.3.2.3:D4` `5.3.2.4:D4` `5.3.2.6:D1` `5.3.4:D2` | 根拠不足。`parse.c` → `plan.c:resolve_working_types`/`resolve_exists_match` → `execute.c`。それぞれ制限の先行、request 依存条件、包含する親子条件、暗黙構文の効果、subclause 必須入力を条文から別々に特定し段階と結果を照合。具体的な全適用領域は未確定。 | C5、C6、C16 |
| C18 graph scope | `6:SR7` | 規格解釈と根拠不足。上記の session graph 未設定時の IG/WGS site の整合を判断し、`plan.c:check_select_graph_scope`/`require_working_graph`/`resolve_graph_ref`/`resolve_match_graphs` の全必須 caller と child/optimized path を照合する。 | C1 |
| C19 出力とページ | `14.10:SR4` `14.11:SR11` `14.11:GR3` `14.11:GR4` `16.17:SR1` `16.17:SR5` | 根拠不足。`plan.c:resolve_working_types`/`emit_staged_result_scalar`/`checked_distinct_record`/`check_order_domains`、`execute.c:form_projected_tuple` と sort/page。heading・各 occurrence 評価→DISTINCT→sort/page の必須経路を照合。Cor.1 の FINISH、GA03 の明示 NULL 配置は対象外。 | C5、C8、C21 |
| C20 MATCH | `16.3:SR20` `16.3:GR4` `16.3:GR6` | 根拠不足と規格解釈。`plan.c:resolve_bindings`/`emit_fixed_match_chain` と `execute.c:fixed_product_scan`。空入力の静的拒否・field 順・候補比較・identity join を別々に照合。最初の名前付き MATCH の単位行と §22.13 の整合は C30 の判断待ち。 | C2、C3、C6、C18、C21、C30 |
| C21 比較 | `19.3:SR2` | 根拠不足。`parse.c:comparison`/`lower_object_comparison`、`types.c:gql_types_compatible`/`gql_order_types`、reference/JSON 比較。必須 family×方向/反転/否定×静的適格性×実値比較を分離して照合。 | C2、C9、C30 |
| C22 式/parameter 公開 | `20.1:SR1` `20.4:SR3` `22.1:SR5` | 根拠不足。`parse.c:value`、`execute.c:gql_read_bound_parameters`/`gql_session_value`、`plan.c:resolve_result_expr`/`resolve_working_types`。入力値・NULL・要求/SET の優先→参照/書換え→全公開 descriptor/値を追う。任意構造型を必須に混ぜない。 | C5、C8、C13、C15 |
| C23 条件式 | `20.7:SR1` `20.7:SR5` `20.7:GR2` | 根拠不足。`plan.c:resolve_result_expr`/`resolve_strict_choice` と式評価。必須 CASE/COALESCE/NULLIF の候補・選択/未選択・NULL・nested・型/値/診断を照合。異尺度の期待型は C30 待ち。 | C8–C10、C13、C15、C30 |
| C24 集約 | `20.9:SR6` `20.9:SR8` `20.9:GR3` `20.9:GR5` | 根拠不足。`plan.c:resolve_result_expr`/`emit_result_operand` と `property.c:eval_program_unit_set`。必須 aggregate×引数型×行 occurrence×NULL/ALL/DISTINCT×中間範囲/子経路で型・値・warning 回数/順序・例外を対応付ける。任意 GROUP/終端 sort は分離。 | C8、C13、C15、C19 |
| C25 算術 | `20.21:SR1` `20.21:SR2` `20.21:SR3` `20.21:GR5` | 根拠不足。`plan.c` の型解決と `property.c` の算術評価。必須演算子×型×尺度/丸め×有効範囲×到達/未到達を対応付け、値・宣言型・診断を独立照合。任意非有限値経路は分離。 | C9、C13、C23 |
| C26 NULL長 | `20.24:SR1` | 規格解釈と根拠不足。`plan.c` の LEFT/RIGHT 型解決・実行。実際の長さ NULL における宣言型について §4.17.3 D6・§4.17.4.3・§20.24 SR1/GR1(c) を整合させてから期待 descriptor と値を照合。 | C12、C15 |
| C27 COUNT型 | `21.2:SR67` | 適用範囲と根拠不足。`plan.c` の operand/context 型解決。ID085 と SR67 の適用範囲を裸/括弧付き NULL・typed NULL・ALL/DISTINCT・位置別に確定して照合。 | C15、C24 |
| C28 生成名 | `21.3:SR22` `21.3:SR23` | 固定5標本の実 parser byte/character anchor→共有境界copy→割当/再利用・位置→実 emitted SQL source/alias/endpoint/identity を両API/PGで照合。6明示tokenが共有境界で5slot/sourceとなる有限copyを接続した。SQL alias は生成GQL名ではなく、orientation補助は匿名rowと分離。仮想row/連番offset/jobsは依然syntheticで、実byteから完全GenerationInputを導出していない。省略nodeのanchor policy、全producer/role・repeat/alternative/一般nestedのcopy、多重度/limits、全schedule/物理layout、scope/namespace/寿命、整数/rendering、予約語・公開名の占有とcollision list完全性は未証明。SR22/SR23はpartial。 | C16。省略slot/一般copyのanchor・producer/schedule接続と名前/衝突条件 |
| C29 値の同一性 | `22.11:GR2` `22.12:GR2` | 根拠不足。`plan.c` の投影・値 transfer と比較/DISTINCT。GR2(22.11) は composite transfer・projected JSON の numeric family の identity 保持、GR2(22.12) は一般 dynamic layout/constructed comparison の適格性・例外順・同値代表を別々に閉じる。 | C2、C8、C19、C21 |
| C30 型関係 | `22.13:SR2` `22.18:SR2` `22.19:SR4` `22.20:SR5` `22.20:SR6` | 規格解釈と根拠不足。`types.c`、`static_type_summary.h:summarize_static_types`、`plan.c` の型解決。§22.13 と最初の MATCH、動的枝の異なる正確数宣言尺度と §20.7/§18.9 の適用を先に確定し、共通型/代入可能性・component・cycle・冪等性と全必須 caller を照合。任意機能側の規則を無条件に必須扱いしない。 | C8、C9、C13 |
| C31 診断 | `23.1:22003` `23.1:22G03` `23.1:22G04` `23.1:42000` | 根拠不足。上記の動的数値 operand 不適合の通常/replay 発生点→SQL/client は限定的に接続済み。必須の変換・比較・代入・join・host 委譲ごとの残る到達条件、code/detail、優先順位を対応付ける。optional の scalar-term ORDER BY や NaN だけの再現は必須不適合に数えない。 | C4、C9、C10、C20、C21、C25 |
| C32 全体主張 | `24.2:model` `24.2:semantics` | 根拠不足。単一 C 関数ではなく model/semantics の全必須入口→実行/公開。前提規則の閉鎖後も各主張自体を独立にレビューし両 server の証拠と結ぶ。 | C1–C31。互いの前提は重複する |
| C33 Unicode環境 | `24.2:2.version` `24.2:2.UTS10` `24.2:2.UAX15` `24.2:2.UAX31` | **Bookworm 未検証**。server/ICU version と同期 corpus、`property.c` の UCA、`test/unicode/normalization.py`、`parse.c` lexer/`unicode_xid*.h` を別々に検証。通常 Bookworm で対応版を揃えて証跡を得るか、対象構成の方針を判断する必要がある。後者が許されるかは未確定で、要件や分母を変更しない。同期環境の成功を通常 Bookworm の成功へ転記しない。任意 UCA search は混ぜない。 | 構成選択と一致した入力・両 server の corpus |

**集計と重複:** `prerequisites.csv` の部分は model 57、semantics 123、共通57、
semantics のみ66、どちらにも入らない2（C32 の主張そのもの）。57+123 を足さず
123+2=125。C33 の4件は部分とは別。§24.2 は前提がすべて閉じても主張自体の
独立レビューが必要で、`conformance_percent` は未確定のまま。
表の未割当IDはなし。ただし、**上記129 IDすべて**の必要分岐・証拠が網羅済みではない。
特に producer の全 dispatch と抽象 identity の保存関係（`4.3.1:D1` `4.3.1:D2` `4.3.3:D1`）、
検査間の全 caller（`4.7.3:L1.4`）、適用条件の完全な一覧
（`5.3.1:D6` `5.3.2.3:D4` `5.3.2.4:D4` `5.3.2.6:D1` `5.3.4:D2`）、
生成名の全 producer/schedule 接続（`21.3:SR22` `21.3:SR23`）は未特定であり、
固定匿名 path の限定実測と synthetic adapter から一般化しない。
依存欄は証拠を共有する先行・照合関係であり、条文間の形式的含意を断定するものではない。
P1 判定には C32 の両包括主張と対象構成の C33 を含む全必須規則の閉鎖が必要。

**着手順:** 規格判断待ちなしに着手できるのは C16 の必須 production/親 site の未訪問接続、
C8/C14 の必須 constructor→site→consumer 対応、C31 の必須到達診断の発生点→配送接続。
C16 の採用済み基準は298入力、現方式で249 XML witness/161 structural candidate
（前者は統合側BNF限定再計算、後者は候補担当 runtime 報告）であり、
次の対象は新298の未訪問78から選ぶ。旧230の固定119群や未採用候補を現残集合へ混ぜない。
未特定のまま実装修正に着手しない。
表作成時に候補とした C31 の `numeric_literal` 範囲外分岐は、上記のとおり
非適合 source に対する実装選択と判明し、発生点から client までの回帰を追加した。
他の必須到達診断は引き続き未完。C8/C14 の必須 scalar→公開 site/consumer の
共通対応は冒頭に固定した。次は SQL/frame/公開 adapter の値 membership 保存、
共有 EXISTS child の guard 別 site 要否など、既知の関数境界で残る具体条件を閉じる。
切断 caller や実装欠陥が既に再現したとは扱わない。
各群は不明な caller・規則条件を明記して完了判定まで追う。C28 の限定 collector は採用済みで、全 schedule 接続や他 producer の完了とはしない。
C3/C20/C30 の MATCH 比較・異尺度、C26 の NULL 長、C27 の ID085 適用範囲、
C33 の通常 Bookworm を対応対象とするかは未解決の仕様/構成判断であり、観測だけで前提を決めない。
依存は反復計算が必要な相互照合も含み、循環する仕様を仮定しない。まず C8 の共通台帳を固定し、
C9/C10/C12/C13/C14/C15 の各判定を独立に埋めて突き合わせる。
本表はコード変更・判定昇格・新しい4構成検証を伴わず、P1・1.0.2 は未完。

## 前回の再開基準（2026-12-23、session parameter テスト helper 修正）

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
