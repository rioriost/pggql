# pggql 作業引き継ぎ

更新: 2026-11-24。対象は `main` の PostgreSQL 18.7 実装。引き継ぎ時点の実装は `5fb8519`。

## ここから再開

**次は SNB SF1 の IC13（固定端点間の最短距離）。** 過去の同条件3エンジン比較の p95 は pggql 19.222 ms、Apache AGE 148.870 ms、Neo4j 2.769 ms。後の pggql 単独比較では 15.713〜15.747 ms まで短縮したが、最新ビルドの3エンジン比較と書き込み混在時の再計測は未実施。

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

PG19 への移植は PG18 の比較・最適化を先に進めるため保留中。ISO/IEC 39075:2024 初版で照合した `G041`、`G061`、`GQ17`、`GD01` の範囲と残課題は[機能表](docs/phase_2_features_ja.md)を参照。Cor. 1:2026 を含む適合性の最終確認は未完了。規格 PDF はリポジトリに追加しない。
クエリー意味論の形式仕様は [Lean／MGQL](formal/README.md) を起点とする。隣接チャンクでは、[TLA+](formal/tla/README.md) で並行更新とスナップショットの抽象モデルを、[CBMC](formal/cbmc/README.md) で varint のバイト列を、[Frama-C WP](formal/frama-c/README.md) で同じ C 実装の書き込み範囲・返却位置・停止性を検証する。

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
