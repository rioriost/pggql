# PostgreSQL 拡張エコシステム登録・広報ガイド

**[English](outreach_and_publishing_en.md)** | **[日本語](outreach_and_publishing_ja.md)**

[1.0.0](https://github.com/rioriost/pggql/releases/tag/pggql-1.0.0) は公開済みの前版です。この手順は 1.0.1 の正式公開に向けたものです。[META.json](../META.json) の版番号だけでは、各配布先での公開状況は判断できません。

## GitHub での正式公開

1. [更新手順](../README.ja.md) と [変更履歴](../CHANGELOG.md) で、SELECT のグループ化の互換性を確認します。[引用情報](../CITATION.cff)の版番号は `META.json` に合わせます。公開日が未定の間は `date-released` を省き、変更点を `## [Unreleased]` に記載します。タグ作成前に `date-released` を追加し、変更点を同じ日付の `## [1.0.1] - YYYY-MM-DD` に移します。タグの公開処理では配布 ZIP 内のこれらの項目を検査します。
2. タグを付けるコミットで CI、Security Audit、Release Gate が成功したことを確認します。監査ログで Clang と CodeQL の指摘件数も確認します。ブランチ上の手動実行では公開処理が省略されます。
3. 正式タグは **`pggql-1.0.1`** に統一します。Debian パッケージのダウンロード先、ソースアーカイブ名、下記の告知案でこの名前を使います。タグをプッシュすると [Release Gate](../.github/workflows/release.yml) が起動し、検証後に GitHub Release が公開されます。
4. 公開後、タグが指すコミットを確認し、そのタグをチェックアウトした変更のない作業ツリーで配布ファイルを取得します。再配布前にチェックサムと PGXN 用 ZIP の内容を確認します。

```bash
set -eu
tag=pggql-1.0.1
base="https://github.com/rioriost/pggql/releases/download/$tag"
for asset in "$tag.zip" "$tag.tar.gz" \
    postgresql-18-pggql_1.0.1-1_amd64.deb postgresql-19-pggql_1.0.1-1_amd64.deb
do
    curl -fLO "$base/$asset"
    curl -fLO "$base/$asset.sha256"
    sha256sum -c "$asset.sha256"
done
python3 tools/check-distribution.py "$tag.zip" 1.0.1 --release
```

## Docker Hub の公開確認

GitHub Release の公開後に [Docker Hub Publish](../.github/workflows/docker-publish.yml) が実行されます。`DOCKERHUB_TOKEN` が未設定だと、プッシュを省略してもワークフローは成功し得ます。両版のプッシュ処理が実行されたことを確認し、レジストリ上の実物を調べます。

```bash
set -eu
for pg in 18 19; do
    docker buildx imagetools inspect "rioriost/pggql:1.0.1-pg$pg"
    docker buildx imagetools inspect "rioriost/pggql:pg$pg"
done
docker buildx imagetools inspect rioriost/pggql:latest
```

すべてのマニフェストに `linux/amd64` と `linux/arm64` が含まれることを確認します。版番号付きタグのダイジェストを公開ジョブの集計と照合します。公開直後は `pg18` と `latest` が `1.0.1-pg18` に、`pg19` が `1.0.1-pg19` に一致することも確認します。新しいタグの公開確認後に [Docker Hub の概要](dockerhub_overview.md)を更新します。

## パッケージマネージャーへの登録

- **PGXN** の [Manager アカウント](https://manager.pgxn.org/account/register)を使い、検証済みの `pggql-1.0.1.zip` を[アップロード](https://manager.pgxn.org/upload)します。生成手順を手元で確認する場合は、変更のない作業ツリーで `make dist-pgxn` を実行します。登録が反映された後で `pgxn install pggql` を試し、新しいデータベースで導入された版を確認します。
- **Trunk** の[マニフェスト](../Trunk.toml)の対象は Linux amd64 の PostgreSQL 18 です。[レジストリ](https://pgt.dev)がビルドを受け付け、パッケージが動作することを確認してから告知します。
- **Homebrew** の[安定版の定義](../packaging/homebrew/pggql.rb)は現在 1.0.0 を参照しています。正式公開後、検証済みの配布ファイル `pggql-1.0.1.tar.gz` の URL に切り替え、同じファイルの SHA-256 を追加します。版番号とテスト期待値も同時に更新します。PostgreSQL 18 でビルドとテストに成功してから日英の README に反映します。

配布先ごとに新しいデータベースで次を実行し、両列が `1.0.1` になることを確認します。

```sql
CREATE EXTENSION IF NOT EXISTS pg_gql;
SELECT extversion, gql.version() FROM pg_extension WHERE extname = 'pg_gql';
```

## 公開後の英文告知案

GitHub Release の公開確認後、[PostgreSQL 公式ニュース](https://www.postgresql.org/account/news/) や `pgsql-announce@lists.postgresql.org` への投稿に使います。他の配布先に触れる場合は、その版が実際に入手できることを先に確認します。

```text
pggql 1.0.1 released for PostgreSQL 18 and 19
```

```text
pggql 1.0.1 is available for PostgreSQL 18 and 19. The pg_gql extension
stores property graphs in PostgreSQL and implements a subset of ISO GQL.
This release expands support for typed paths, aggregates and assignments.

SELECT retains the 1.0.0 grouping defaults, including after NEXT.
Set pg_gql.legacy_select_grouping to off to opt in to per-row aggregation
when GROUP BY is omitted or empty. The upgrade guide explains how to
check stored numeric expressions and revalidate closed graphs.

Release files and checksums
https://github.com/rioriost/pggql/releases/tag/pggql-1.0.1

Installation and upgrade guide
https://github.com/rioriost/pggql/blob/pggql-1.0.1/README.md#updating-existing-databases-to-101

Supported features and limits
https://github.com/rioriost/pggql/blob/pggql-1.0.1/docs/phase_2_features_en.md
```

## コミュニティへの掲載とデモ

[awesome-postgres](https://github.com/dhamaniasad/awesome-postgres) や PostgreSQL Wiki に掲載する場合の紹介文です。

```markdown
- [pggql](https://github.com/rioriost/pggql) adds property graph storage and a subset of ISO GQL to PostgreSQL 18 and 19.
```

技術記事ではノードとエッジの専用テーブルアクセスメソッド、圧縮隣接リスト、双方向の最短経路探索を紹介し、[ベンチマークの計測条件](../README.ja.md)や [Lean モデル](../formal/)の検証範囲も示します。イメージの公開確認後、環境変数 `POSTGRES_PASSWORD` にパスワードを設定してエクスポートし、PostgreSQL 18 版をローカルで試せます。

```bash
docker run -d --name pggql -e POSTGRES_PASSWORD -p 127.0.0.1:5432:5432 rioriost/pggql:1.0.1-pg18
```
