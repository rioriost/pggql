# ISO GQL §24.2(2) の識別子と照合の検証範囲

対象は UTF-8 データベース上の `GC04` と `GG01` の組合せである。サーバーの
Unicode データ、ICU の Unicode データ、Unicode 照合アルゴリズム（UCA）の版が
一致する次の環境を検証した。識別子は UAX #31、明示的な文字列比較は UTS #10 に
従う。正規化の検査は [UAX #15 の試験](../test/unicode/normalization.py)で別に行う。

| PostgreSQL | ICU | Unicode・UCA | UAX #31 | UTS #10 | CLDR root |
| --- | --- | --- | --- | --- | --- |
| 18.7 | 76.1 | 16.0.0 | [改訂41](https://www.unicode.org/reports/tr31/tr31-41.html) | [改訂51](https://www.unicode.org/reports/tr10/tr10-51.html) | [46](https://raw.githubusercontent.com/unicode-org/cldr/release-46/common/uca/CollationTest_CLDR_NON_IGNORABLE.txt) |
| 19.0 | 78.3 | 17.0.0 | [改訂43](https://www.unicode.org/reports/tr31/tr31-43.html) | [改訂53](https://www.unicode.org/reports/tr10/tr10-53.html) | [48](https://raw.githubusercontent.com/unicode-org/cldr/release-48/common/uca/CollationTest_CLDR_NON_IGNORABLE.txt) |

同じ PostgreSQL メジャー版でも ICU の版は配布環境によって異なる。例えば
PostgreSQL 19.0 の Trixie イメージではサーバーが Unicode 17.0、ICU が
16.0 を使う。比較関数は ICU 側の Unicode・UCA・CLDR の組合せを検査するので、
この構成でも実行できる。§24.2(2) の集計ではサーバー側との一致を追加で要求する。

### Bookworm のビルドと検証

配布用の [Dockerfile](../Dockerfile) とそこから作る Debian パッケージは、ホストの ICU 72 を維持し、
拡張に上表の ICU とデータを静的リンクする。ビルド時に Debian の原本の SHA-256 を照合し、
ライセンスを PostgreSQL の拡張文書ディレクトリに `ICU-LICENSE.txt` としてインストールする。
ICU の更新時にはソースとハッシュを更新して再ビルドし、版の対応と全コーパスを再検証する。
既存の接続ではロード済みのライブラリが残るため、更新後の確認は新しいバックエンドで行う。

Linux の PGXS から同じ構成で構築する場合は、空いている絶対パスを指定する。

```sh
export PGGQL_ICU_PREFIX=/opt/pggql/icu
archive=$(sh tools/build-private-icu.sh --archive-name)
sh tools/build-private-icu.sh "/inputs/$archive" "$PGGQL_ICU_PREFIX"
make -f Makefile.pgxs clean
make -f Makefile.pgxs
make -f Makefile.pgxs install
```

指定のない PGXS と開発用 Containerfile ではホストの ICU を共有する。
Bookworm でのこの対照構成は §24.2(2) の 4 件を未検証として扱う。
[台帳の検証手順](../test/conformance/README.md)では、`icu_unicode_version()` のホスト値と
`gql.uca_compare` が使う照合器の実測値を別々に記録する。UCA の同順位比較には
サーバーの NFD を使うため、拡張の Unicode・UCA 版とサーバーの Unicode 版の一致を確認する。

## UAX #31 の選択要件

UAX31-C1 の対象版は上表のとおり。C2 では R1 のうち R1-2 を選択する。
ISO GQL §21.3 SR1、SR2、SR5、SR17、SR18、CR1 と実装選択 `IE003` に合わせて、
R1-1 の構文を次のように変更する。

* 区切りなしの通常の識別子は `XID_Start` または U+005F で始まり、以後は
  `XID_Continue` を受け入れる。Medial は空集合とする。
* 区切りなしの一般パラメーター名は、先頭から `XID_Continue` を使える。
  先行する `$` は名前に含めない。
* 両集合から一般カテゴリ Cc、Cf、Cn、Cs、Zl、Zp と U+0020 以外の Zs を除く。
  対象の両版で実際に XID の集合から除かれるのは U+200C と U+200D である。
  U+0020 は元の XID 集合に含まれない。
* `pg_gql.allow_long_identifiers = off` で長さを 1～127 文字に制限する。
  予約語判定では小文字とタイトルケース文字を大文字列に変換する。名前の照合には
  受け取った符号位置列を使う。予約語を区切って名前にする場合は §21.3 の
  区切り識別子の規則が適用される。

R1b、R2、R3 とその派生要件、R4～R8 は選択しない。版をまたぐ識別子の安定性、
正規化や大文字・小文字の違いを無視した名前の同一視などはこの判定に含めない。

[字句解析器](../src/query/parse.c)の `identifier_width` と `identifier_end` は
先頭と後続で同じ範囲表を使う。追加の制限は `check_identifier_name`、
[`gql_identifier_has_forbidden_chars`](../src/labels.h)、`reserved_identifier`
で確認する。両版の Unicode データから数えた受理可能な先頭文字はそれぞれ
141,247 個、145,894 個、後続文字は 144,520 個、149,219 個である。正誤票 1 の
`TYPE` を含む予約語と事前予約語の計 263 語について、実装の表の過不足・重複と
二分探索の並び順も照合した。

[全件検査](../test/conformance/unicode.sh)は各版で 2,224,126 件の別名を
`gql.request` に渡す。PostgreSQL の text で運べる全 Unicode スカラー値を
先頭と途中で一度ずつ検査する。U+0000 は text で運べず、サロゲートは
スカラー値に含まれない。[SQL 回帰](../test/sql/query_minimum.sql)は
エスケープによる禁止文字、長さ、パラメーター名、予約語、名前の区別も検査する。
文字ごとの全件検査だけでは、複数の文字の大文字変換で予約語が生じる全組合せや、
すべての構文位置での名前解決までは確認できない。

## UTS #10 の選択要件

ISO GQL §4.16.3.2 の実装選択 `ID022` は `UCS_BASIC` で、GQL の既定の比較は
符号位置順である。UTS #10 の対象は明示的に呼び出す SQL 関数
[`gql.uca_compare`](../src/query/property.c) である。

| 要件 | 実装と確認方法 |
| --- | --- |
| C1 | 上表の CLDR root を使う。ICU で入力を NFD に分解し、長さを明示して U+0000 以降も比較する。選択した表の順序と正準等価性を検査する。 |
| C2 | 第1～第3レベルを使う。英字の違い、アクセントの違い、大小文字の違いをそれぞれ区別する例で確認する。 |
| C3 | 可変重みには non-ignorable を選ぶ。後方比較、shifted、同順位を NFD で分ける semi-stability は関数の選択肢に含めない。 |
| C4 | UCA の版は上表のとおり。実行時に ICU が報告する Unicode、UCA、CLDR の版を検査する。 |
| C5 | UCA による検索・マッチングを提供しないため対象外とする。 |

[Unicode 16 の照合試験手順](https://www.unicode.org/Public/UCA/16.0.0/CollationTest.html)
と [Unicode 17 の UTS #10 §12.2](https://www.unicode.org/reports/tr10/tr10-53.html#Conformance_Tests)
に合わせ、[照合試験](../test/unicode/collation.py)は CLDR root の
`CollationTest_CLDR_NON_IGNORABLE.txt` を使う。各版でサロゲートを含む
30 行を除く。隣り合う行の第3レベルまでの比較結果を確認した上で、同順位の組に
限って S3.10 の identical レベルを試験中に追加する。同版のサーバーで NFD に
変換し、UTF-8 のバイト列を比較して、前の行が次の行を上回らないことを確認する。
この処理は関数が返す比較結果を変更しない。版が同期しない場合はこの追加検査を行わない。

| CLDR | 隣接比較 | 第3レベルまで同順位 | うち NFD で順位が分かれた組 | 正準等価性の比較 |
| --- | ---: | ---: | ---: | ---: |
| 46 | 204,518 | 25,199 | 20,876 | 59,895 |
| 48 | 206,267 | 25,432 | 21,109 | 60,102 |

両版で順位の逆転はなかった。正準等価性は各版の `NormalizationTest.txt` の各行で
原列と NFC、原列と NFD、NFKC と NFKD の 3 組を検査した。CLDR root の結果は、
無調整の DUCET や他のロケールでの結果を保証しない。既定の `UCS_BASIC` については
ホストの ICU 照合と順序が異なる例を使い、比較述語、並べ替え、重複除去、最大・最小を
検査した。すべての式での照合の伝播は引き続き別途確認が必要である。

## 再検証と判定

[試験データの準備](development_ja.md)後、各環境で拡張をビルド・インストールし、
使い捨ての PGXS 作業ディレクトリで非特権ユーザーとして
`sh test/conformance/unicode.sh /path/to/data` を実行する。通常の
`make test-unicode` は XID 境界の検査に限るため、上記の全件数を得るには
`--all-xid` を渡すこのスクリプトを使う。[集計処理](../tools/iso_coverage.py)は
入力のハッシュ、版の一致、各検査の件数、両版の完了を確認する。

通常の Bookworm 構成では `--unicode-data` に両版のコーパスを渡し、
`--unicode-server-only` を指定できる。サーバーの Unicode 版と試験コーパスを照合し、
正規化と XID の全件試験を実行する。両版の SQL 回帰と合わせて、§4.16.3.1 P2、
§21.3 BNF712・BNF713・SR1・SR2 を判定できる。§24.2(2) の4項目には、
照合を含む同期構成の試験が必要である。

ここで示した結果は上表のプロファイルと実測した範囲に限られる。
個別規則の判定は[判定台帳](../test/conformance/decisions.csv)で管理する。
試験件数を ISO GQL 全体の準拠率として扱わない。
