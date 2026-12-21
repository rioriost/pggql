# PDD Kit と Lean による検査

2026年12月19日、[GitHub Next の PDD Kit 0.0.12](https://github.com/githubnext/pdd-kit/releases/tag/0.0.12)
を pggql の両モジュールで評価した。**通常の検査は Lean 4.28.0 で継続し、
PDD Kit 付属の監査を Lean 4.37.0 で追加実行できるようにした。**
開発者の既定の Lean やエージェントの設定を変更する必要はない。

## 通常の検査

[既存の Lean プロジェクト向け手順](https://github.com/githubnext/pdd-kit/blob/0.0.12/apps/codex/.plugin-root/skills/lean4/SKILL.md#native-lean-projects)
に沿い、リポジトリの `lean-toolchain` と Lake の設定を使う。
`make test-formal` は両モジュールを警告もエラーとする設定でビルドし、
[公理検査](../formal/check_proofs.py)を実行する。CI とリリース前の検査にも同じ手順を入れた。

- 本体2,497件、試験5件の名前付き定理について、Lean が報告する依存公理を照合する。
  許容するのは `propext`、`Quot.sound`、`Classical.choice`。不足行や重複もエラーにする。
- コメントで禁止する制御文字を決める `commentControl` と `commentControl_iff` を一時領域に取り出す。
  元の証明が通ることを確認し、実装側で U+2069 を範囲から外した場合と、
  命題側で U+2066 を列挙から外した場合に、その証明の `omega` で失敗することを別々に確かめる。
  この変異試験は1定理が対象である。
- リリース前には `leanchecker --fresh` で各モジュールを再検査する。
  `make test-formal-engine` は SQL の結果と診断通知を検査する。実装の同値性を示すには
  [個別の証明](lean_audit_ja.md)が別途必要になる。

## 追加の監査

[付属の PddKitAudit.lean](https://github.com/githubnext/pdd-kit/blob/0.0.12/packages/core/src/backends/lean-kit/PddKitAudit.lean)
は LemmaScript 用の内部ツールで、既存 Lean プロジェクト向けの必須手順には含まれない。
4.28.0 にはこのツールが利用するカーネルの再検査 API がない。
試験用に環境変換を省いた場合も再検査で失敗したため、改変版は採用しなかった。
`pdd-kit tool lean install` が新規向けに選んだ 4.37.0 を別環境に用意した。
宣言の意味を変えずに、非推奨の補題の使用や簡約手順を修正し、両版で検査する。

再現には、0.0.12 の配布物を展開したディレクトリを `PDD_ROOT`、
4.37.0 が利用可能な Elan のホームを `ELAN_437` に指定する。
次のコマンドをリポジトリのルートで実行する。

```sh
out=$(mktemp -d)
python3 formal/audit.py "$out"
ELAN_HOME="$ELAN_437" python3 -B formal/check_pdd.py \
  "$PDD_ROOT/packages/core/src/backends/lean-kit/PddKitAudit.lean" "$out" "$out/pdd"
```

[追加検査](../formal/check_pdd.py)は配布物の監査ファイルの SHA-256 を照合し、一時ディレクトリで
両モジュールをビルドする。監査プログラムの終了コード、検査したモジュールと定数の数、
各宣言の依存公理、外部実装指定、名前付き定理の集合を確認する。
コンパイラが生成するコンストラクタ番号の補助定義だけは、対応する名前の代替実装を許す。
2026年12月21日の検査では21,664定数を再検査し、2,502件の名前付き定理が一致した。
さらに、構造体から自動生成された `RuleScan.covers` を1件、別枠で照合した。
この射影は走査順の選択が元の行の順列であることを構造体の前提から取り出す。
順位配置の確定スロット、状態、一意性、範囲を取り出す射影4件も検査した。
5件の射影は、型と依存公理をそれぞれ照合した。
Lean 4.28 で依存公理がないことを確認し、4.37 では型・名前・宣言の種類と依存公理を照合する。
結果は `audit.jsonl` に残す。自動生成された定義も含む定数の数を証明数や ISO 規則数に換算しない。
この手順による結果はローカルの検査記録であり、PDD Kit の認証や C の等価性証明を意味しない。
