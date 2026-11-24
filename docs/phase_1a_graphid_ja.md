# Phase 1a: グラフ識別子基盤

**状態:** Phase 1 の識別子部分を実装済み。
現在は [native-v1 トランザクショナルストレージ](phase_1_storage_ja.md)でも使用する。
拡張バージョン `0.1.0` は引き続き未リリース。

[レビュー](design_review_ja.md)では、MVCC、隣接関係、SSI、認可、
ライフサイクルの契約が解決するまで独自ストレージの実装を保留している。
スカラー識別子は独立して実装できるため、Phase 1 の最初の成果物とする。
ストレージのゲートを解消したという意味ではない。

## 値の契約

| 項目 | 契約 |
| --- | --- |
| SQL 名 | `gql.graphid`、PostgreSQL の独立した基本型 |
| 表現 | PostgreSQL `bigint` と同じ8バイトの格納形式・呼出し規約 |
| 値域 | `1` 以上 `9223372036854775807` 以下。ゼロと負数は無効 |
| テキスト入力 | PostgreSQL 18 の bigint 構文で解析後、正の値域を検査 |
| テキスト出力 | 正規化した10進数 |
| バイナリ入出力 | ネットワークバイト順の8バイト符号付き整数。受信時に検証 |
| キャスト | `bigint` と双方向の明示的キャスト。数値への暗黙変換はしない |
| 比較 | 辞書順ではなく数値としての等値・大小比較 |
| 索引 | 既定の B-tree／hash 演算子クラス。seed 付き hash にも対応 |
| NULL | 通常の SQL NULL。有効なすべての ID と区別 |

符号付き64ビット表現のうち、正の値として使えるのは63ビット。
ラベル、グラフ番号、TID、ページ位置をビット内に埋め込まない。
この型は ID を採番せず、列の変更禁止や大域的な一意性も保証しない。
グラフ所属とグラフ内一意性は、別のストレージ契約で保証する。
別グラフで数値が同じでも、同じ要素であることを意味しない。
以下の主キーは、通常の SQL テーブル内でのみ一意性を保証する。

入力の構文・値域エラーは PostgreSQL 標準の SQLSTATE `22P02`／`22003` を使う。
整数パーサーのエラーには、内部表現である bigint の名称が現れる場合がある。
不正な長さのバイナリ入力は PostgreSQL のメッセージ読取り処理が拒否する。
`pg_input_is_valid` と `pg_input_error_info` による非例外型の文字列検証にも対応する。

## 利用方法

`make psql` の中で実行する。

```sql
CREATE EXTENSION pg_gql;
SET search_path = gql, public;

CREATE TEMP TABLE entity_ids (id gql.graphid PRIMARY KEY);
INSERT INTO entity_ids VALUES ('10'), ('2'), ('9223372036854775807');
SELECT id FROM entity_ids ORDER BY id;
SELECT 42::bigint::gql.graphid;
```

演算子は `gql` に置くため、信頼する同スキーマを `search_path` に含めるか、
`OPERATOR(gql.=)` のように修飾する。
スキーマを自動的に PUBLIC へ開放することはしない。
管理者がアプリケーションのロールに `USAGE ON SCHEMA gql` を付与できる。
これはスキーマの CREATE、スーパーユーザー権限、
他の relation へのアクセスを付与するものではない。
純粋な型演算は呼出元権限で実行し、グラフストレージにはアクセスしない。

## 実装と検証範囲

`src/graphid.c` に正の値域検査と入力／キャストの入口を実装する。
出力、比較、ソート支援、hash は、SQL の internal 関数別名を通して
PostgreSQL の既存 bigint 関数を再利用し、実装ソースはコピーしない。
`LIKE = pg_catalog.int8` により、それらの関数が想定する型の表現を宣言する。

`graphid` 回帰試験では、境界値／不正文字列、soft error、
明示的キャスト、正規化後のキー重複、数値順序、
B-tree／hash の実索引走査、hash partition の振分け、
バイナリ COPY の往復とゼロ／負数／短い入力の拒否、
スキーマ権限を付与した非スーパーユーザーでの利用を確認する。
これらは型の統合試験であり、新しい Table AM の MVCC、障害復旧、
PITR、レプリケーション、ISO GQL 適合性の証拠ではない。

未リリースの `0.1.0` インストールスクリプトを同じ版のまま更新するため、
変更後は使い捨ての開発 DB を作り直す。
この開発スナップショットにアップグレード経路や永続形式の互換性保証はない。

## ストレージ統合

[Phase 1b](phase_1b_reference_ja.md)で、テスト専用の heap 参照モデルと
SQL／分離制御／復旧試験基盤を用意した。
[Phase 1 ストレージ](phase_1_storage_ja.md)で、インストール対象のカタログ、採番、更新、
専用レコードの node／edge AM、B-tree、有界の圧縮隣接関係／Delta 公開、
Compaction、RLS、実ストレージの SSI／復旧試験を追加した。
`native-v1` 形式は PostgreSQL 18.7 の標準ページ／MVCC ヘッダー、専用 slot、コア TOAST を統合する。
ストレージ受け入れ試験で R1〜R6 を適用し、スカラー型試験だけをその証拠にしない。
GQL API と適合性は、このスカラー型の実装単位の範囲外とする。

独自実装とテストのライセンスは MIT。
`src/native/pg/` の適応した PostgreSQL 18.7 のファイルでは、
PostgreSQL License と元の著作権通知を維持する。
graphid 実装自体は引き続きコア int8 routine を独自に alias する。[NOTICE](../NOTICE) を参照。
