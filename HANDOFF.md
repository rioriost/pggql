# pggql 1.0.2 開発の引き継ぎ

2026-12-21 JST、利用者の指示で開発・検証を中断した。ローカルの `main` に引き継ぐ実装は **Q195**。最後まで検証したソース一式をコミット `5c05612fb3f9f6303b276247282f372e001d9870` に保存した。その Git ツリー `87dbcc119ad096e45046d763e6f12a05b420577b` は Q195 の検証記録と一致する。この文書はその後に追加した。

## ゴールと判定基準

優先順は **P1 ISO GQL 最低適合 → P2 Lean → P3 Frama-C**。3項目すべてが検証済みの100%に達した時点で正式版を **1.0.2** とする。現在の開発版は `1.0.2-alpha1`、直近の正式版は `1.0.1`。部分対応、未検証、別ツリーの結果は合格件数に加えない。リリース日設定・タグ・公開は別作業。

| 項目 | 最後に確認した範囲 | 残作業 |
| --- | --- | --- |
| ISO/IEC 39075:2024 と Cor.1 の必須規則 | Q195。Unicode データを同期した PG18・19 の組で **1,183/1,325（89.28%）**、残り142件は部分対応。通常の Bookworm の組では **1,174/1,325（88.60%）**、部分対応142件、未検証9件 | 必須規則すべての合格まで全体の `conformance_percent` は `null`。§24.2 は同期環境で10/12、Bookwormで6/12。同期環境で残るのは `24.2:model` と `24.2:semantics` |
| Lean | 360見出し中266に部分的な直接対応、うち261に名前付き定理。完全な意味保存を確認できた節は未計上 | 見出し対応と、実行可能な C 実装との意味保存の証明を区別する。[Lean 監査](docs/lean_audit_ja.md)・[pdd-kit の使い方と制約](docs/pdd_kit_ja.md) |
| Frama-C | 全体の WP 実行を最後に確認した Q182 で、選択した659関数の局所証明義務は13,931/13,931。全定義に対する関数カバー率は PG18 が659/2,941（22.41%）、PG19 が659/2,947（22.36%） | Q195 と Q182 では WP 入力の指紋が異なる。新しいツリーで全 WP と両バージョンの関数棚卸しを再実行してから数値を更新する |

## 完了している検証

Q195 は PostgreSQL 18.7・19.0 の Bookworm と Unicode 同期の計4構成で、各構成 SQL 48、隔離22、TAP 219が成功。対象3スイートも両バージョンで成功。規則集計19、配布検査9、形式監査70件が成功し、ISO 2024 の索引を照合した。GCC・Clang の警告ゲートを通過し、scan-build の4レポートで診断0件。開発版アーカイブ709エントリを検査済み。

直近では、`NULLIF` が比較を実行する条件と返す診断、条件評価・射影・重複排除の順序、プランの NULL チェック順を修正・検証した。`5.3.1:D3` は合格。`5.3.1:D6`、`4.8.2:D4`、`16.17:SR1` は追加証拠があっても部分対応のまま。

## 再開する場所

1. `~/Git_Managed/pggql` の `main` を起点に、新しい作業ブランチを作る。`git status --short --branch`、`git show -s --format=%T 5c05612` と下記の `round195/tree-id` を照合する。引き継ぎ文書を含むマージ後のツリー ID はソース検証時と異なる。
2. **途中の Q196 はローカルブランチ `codex/wip-coalesce-q196`（`ab46ffe55448188c5d9a1ca4c6e9f3425d35a563`）に保存した。** `git diff 5c05612..codex/wip-coalesce-q196` で実装・回帰・台帳の6ファイルを確認する。型付きの NULL 許容 BOOL/STRING を含む `COALESCE` の宣言型を扱う候補で、未統合。裸の NULL を含む結果の宣言型は要再検討。§20.7 SR1・SR3〜SR5、§21.2、§22.18〜22.19 を照合し、先頭・末尾の裸 NULL、括弧付き NULL、型付き NULL の各形で、等価な検索 CASE と値・結果列の型・NULL 許容性を比較する。Q199 の独立した観察では、末尾の裸 NULL に対して両者の値が一致しても宣言型が異なることを PG18.7・19.0 で確認した。観察用の合格は規格適合の証明に加えない。
3. Q196 では通常の Bookworm 用ローカルイメージの取得が失敗し、Unicode 同期の全回帰の再試行は中断した。両環境で同一候補の全回帰を取り直す。専用イメージの再構築は `tools/build-test-base-image.sh` と `Makefile` のバージョン指定を参照する。この Mac では `.local-work/p0/base/pg19.tar.gz` を既存の PG18 Trixie 一時コンテナに展開して PG19.0 の同期環境を再現できる。手順は `.local-work/p0/q199-coalesce-trailing-null/check-existing-pg19.sh`。通常の Bookworm の計測は別途必要。
4. `tools/iso_coverage.py --help` と [§24.2 の台帳](docs/iso_24_2_ja.md) に従い、`test/conformance/` の個別規則と実際の SQL 経路を対応させる。両バージョンの実行ログ・結果の指紋・必須分母を照合し、残る2項目と142件の部分対応を更新する。Q149・Q150・Q158 は以前に隔離または調査停止した経路。中断時の個別記録を参照し、通常の自動回帰に組み込まない。
5. 次に Lean の節別証明と C との対応、Frama-C の全体 WP と関数分母を更新する。現行のリリースゲートを維持する。

## この Mac の証拠と一時ファイル

- リポジトリ外の検証記録は `~/.codex/visualizations/2026/12/17/01a283e5-e3fd-7bf3-a1a7-bb1def45eda0/pggql-p0-iso/`。Q195 の確定値は `round195/integrity.log`、`bookworm/result.json`、`paired/result.json` と各構成の `rules.csv`、PGログ、`scan/`。形式検証の前回全体結果は `round182/README.md` と `wp.log`。途中の `round196/` には中断ログも含まれる。
- リポジトリ内の Git 管理外の作業領域は `.local-work/p0/`。`buildpath` は最後に統合した `proof195/candidate` を指す。`proof145/ACTIVE.md` は経緯、`proof196/{base,pre,candidate}` は作業途中、`q199-coalesce-trailing-null/` は独立観察用。規格資料、Unicode データ、ローカル証拠は別マシンに Git だけで引き継がれない。
- 容量整理では、ハッシュが一致した終了済みの Lean ビルドの複製を削除し、同一内容の検証成果物は APFS で領域共有した。内訳は `.local-work/p0/session-cleanup-dec21/` の `README.md`、`compiled/generated.log`、`remaining/generated.log`。会話履歴と検証記録は保持した。
