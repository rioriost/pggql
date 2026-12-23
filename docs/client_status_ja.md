# libpq での GQL 診断

[クライアント用ヘッダー](../src/pggql_client.h)は、PostgreSQL の結果と接続状態を読み、
GQL で区別する必要がある失敗に追加のコードと説明を返す。
[判定部分](../src/client_status.h)と一緒にソース配布物に含まれる。
サーバーの設定や既存の SQLSTATE、libpq の通知ハンドラーは変更しない。

| 操作と観測結果 | GQLSTATUS | 根拠 |
| --- | --- | --- |
| 要求中の権限不足で PostgreSQL が 42501 を返した | 42000 | §4.2.4.2 |
| 要求中に PostgreSQL がエラーで 40000、40001、40002、40P01 を返した | 40000 | §4.6.3、§4.9.3、§23.1。汎用ロールバック、直列化失敗、トランザクション整合性違反、デッドロックに同じ GQL 条件を補う |
| SQL の COMMIT がエラーで拒否された、または中断済みのトランザクションで ROLLBACK を返した | 40PGA | §4.6.4、§8.4 GR1(b)、§23.1。PGA はこの連携で定義した副クラス |
| 要求を送った後、確定応答が届く前に接続喪失を検出した | 40003 | §4.2.3.2 |
| COMMIT を送った後、確定応答が届く前に接続喪失を検出した | 08007 | §4.2.3.2 |

PostgreSQL のコードと分類は各版の一覧を参照する。[PostgreSQL 18](https://www.postgresql.org/docs/18/errcodes-appendix.html)・[PostgreSQL 19](https://www.postgresql.org/docs/19/errcodes-appendix.html)

## 使い方

アプリケーションが管理する接続で単一の SQL 文を送信し、応答の取得を終えた直後に
`pggql_client_status(conn, result, commit)` を呼ぶ。第3引数は GQL 要求なら
`false`、ホストが管理する実行中のトランザクションの COMMIT なら `true` にする。
次は送信に成功した後、全応答を取得済みの呼び出し側で使う例である。

```c
#include <stdio.h>
#include "pggql_client.h"

void report_commit(PGconn *conn, PGresult *result)
{
    PggqlClientStatus gql = pggql_client_status(conn, result, true);
    if (gql.code)
        fprintf(stderr, "%s %s\n", gql.code, gql.description);
    if (result && PQresultStatus(result) == PGRES_FATAL_ERROR)
        fputs(PQresultErrorMessage(result), stderr);
}
```

コンパイル時に `src` と `pg_config --includedir` を検索パスに加え、libpq をリンクする。
両ポインターが NULL なら追加の状態がない。通常の結果、エラー、NOTICE は従来どおり
呼び出し側で扱う。結果の所有権は呼び出し側にあり、確認後に `PQclear` する。
送信前の障害、複文、COPY、パイプライン、COMMIT AND CHAIN は対象外。
応答が確定していれば後続の切断で判定を変えない。結果が不明な場合は再実行で二重に
更新するおそれがあるため、接続を復旧し永続状態を確認する。

## セッションの現在の GQL 状態

同期 libpq で接続ごとに `PggqlClientSession` を1つ用意し、ゼロ初期化するか
`pggql_client_session_reset` で初期化する。状態は、通知を有効にした接続で一度に
1つの GQL 要求と、それに対応する単一の SQL 文を処理する際に使う。

1. 送信前に `pggql_client_session_begin` を呼ぶ。前の状態が消去される。
2. アプリケーションの通知受信関数で `pggql_client_session_notice(session, notice)` を
   呼んで、通知の `PGresult` を転送する。追加の警告はアプリケーションの受信関数に届く。
   通知受信関数とその引数は、接続とその接続から取得したすべての `PGresult` を解放するまで保持する。
   [PostgreSQL 18 の通知処理](https://www.postgresql.org/docs/18/libpq-notice-processing.html)
   [PostgreSQL 19 の通知処理](https://www.postgresql.org/docs/19/libpq-notice-processing.html)
3. 応答の取得を終えたら `PQclear` より先に
   `pggql_client_session_finish(session, conn, result, commit)` を呼ぶ。
   `commit` の意味は `pggql_client_status` と同じである。送信自体が失敗した場合は
   `pggql_client_session_reset` を呼ぶ。
4. `pggql_client_session_status` で主状態のコードと説明を取得する。両文字列は
   状態オブジェクト内にあり、次の開始またはリセットまで参照できる。
   `SESSION CLOSE` の最後の状態も取得できる。接続を再初期化するときは状態をリセットする。

成功した GQL 要求の完了通知、状態説明を伴う GQL エラー、および上表のクライアント側の
判定を取り込む。最終応答が SQL エラーなら、先に受信した完了通知を取り消す。
ホストの COMMIT は、上表の追加条件が発生した場合に状態を記録する。
処理中、完了通知が抑制された場合、または分類していないホストエラーの場合は
どちらのポインターも NULL となる。ホストの SQLSTATE と詳細は元の `PGresult` から取得する。

[回帰試験](../test/client.c)は遅延制約違反の 23503 とグラフ識別子の復元、ROLLBACK タグ、
回復後の次の要求、権限不足を検査する。別の接続でグラフの置換を確定し、古いスナップショットで
読み取りや削除を行った場合の SQLSTATE 40001 と追加の GQLSTATUS 40000 も照合する。
要求中にサーバーが確定エラーの 40000 または 40002 を返す場合は、その SQLSTATE を保ったまま
GQLSTATUS 40000 を補う。サーバーから確定応答として受け取った 40003 は生の SQLSTATE に残る。
COMMIT でサーバーが 40000 を返す場合は、コミット失敗の GQLSTATUS 40PGA を補う。
メタデータ自体の欠落による 55000 には追加の状態を返さない。
切断試験は専用の PostgreSQL クラスターで行い、
要求中はイベントトリガー、コミット中は遅延トリガーで待機したことを別接続から確認する。
その後に試験接続だけを終了し、失敗の種類と説明を照合する。観測したロールバックを
任意の切断で保証することはできない。

同じ回帰は、連続する実行フレームと子の `EXISTS` の両方向で、異なる警告
`01G11`・`01004` の最初の状態と別々の通知を照合する。警告後の空結果では
`02000`、子の例外では `22012` が優先し、次の要求では `00000` に戻ることも確認する。
これはすべてのホストエラーやネストした評価経路を網羅するものではない。

[Lean モデル](../formal/PggqlFormal.lean)と Frama-C WP で論理入力から状態を選ぶ規則を扱い、
独立にコンパイルした C と Lean を全64入力で比較する。libpq が各結果を作る過程と、
接続・応答から論理入力を取り出す処理の全経路、セッション状態への取り込みは未証明である。
