# pggql 1.0.2 開発の引き継ぎ

## 最新の再開基準（2026-12-23、型・診断・検証器統合）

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
