# PostgreSQL Extension Ecosystem Registration & Outreach Guide

**[English](outreach_and_publishing_en.md)** | **[日本語](outreach_and_publishing_ja.md)**

**Release status.** [1.0.0](https://github.com/rioriost/pggql/releases/tag/pggql-1.0.0) is the previous public release. This checklist prepares 1.0.1. The version in [META.json](../META.json) describes the candidate and does not establish availability on any registry.

## Release on GitHub

1. Review the [upgrade notes](../README.md#updating-existing-databases-to-101) and [changelog](../CHANGELOG.md), including SELECT grouping compatibility. Keep the version in [CITATION.cff](../CITATION.cff) aligned with `META.json`. While the date is undecided, omit `date-released` and keep the changes under `## [Unreleased]`. Before tagging, add `date-released` and move the changes to `## [1.0.1] - YYYY-MM-DD` using the same date. The tag workflow checks these fields in the ZIP before publishing.
2. Verify that CI, Security Audit and Release Gate succeeded on the exact commit to be tagged. Check the Clang and CodeQL counts in the audit log. A manual run on a branch skips publication.
3. Use **`pggql-1.0.1`** as the sole release tag for this version. The Debian download links, source archives and announcement below use that name. Pushing the tag triggers [Release Gate](../.github/workflows/release.yml), which publishes the GitHub release after validation.
4. After publication, check the tag's commit and download the release assets from a clean checkout of that tag. Verify the checksums and the contents of the PGXN ZIP before redistributing it.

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

## Verify Docker Hub publication

[Docker Hub Publish](../.github/workflows/docker-publish.yml) runs after the GitHub release. If `DOCKERHUB_TOKEN` is absent the workflow can succeed with the push skipped. Confirm that both push jobs ran, then inspect the registry.

```bash
set -eu
for pg in 18 19; do
    docker buildx imagetools inspect "rioriost/pggql:1.0.1-pg$pg"
    docker buildx imagetools inspect "rioriost/pggql:pg$pg"
done
docker buildx imagetools inspect rioriost/pggql:latest
```

Check for both `linux/amd64` and `linux/arm64` in each manifest. Compare each versioned digest with the corresponding digest in the publication job summary. At publication, `pg18` and `latest` should match `1.0.1-pg18`, and `pg19` should match `1.0.1-pg19`. Update the [Docker Hub overview](dockerhub_overview.md) once the new tags are visible.

## Distribute through package managers

- **PGXN.** Use a [PGXN Manager account](https://manager.pgxn.org/account/register) to [upload](https://manager.pgxn.org/upload) the verified `pggql-1.0.1.zip`. For a local rehearsal, run `make dist-pgxn` in a clean checkout. After indexing, test `pgxn install pggql` and check the installed version in a fresh database.
- **Trunk.** The [manifest](../Trunk.toml) targets PostgreSQL 18 on Linux amd64. Verify that [the registry](https://pgt.dev) accepts the build and test the package before announcing its availability.
- **Homebrew.** The [stable formula](../packaging/homebrew/pggql.rb) still targets 1.0.0. Once the release tarball is public and verified, update its URL to the `pggql-1.0.1.tar.gz` release asset, add the SHA-256 of that exact file, and update the formula version and test expectation together. Build and test on PostgreSQL 18 before updating the Homebrew instructions in both READMEs.

Check a fresh installation for each channel. Both columns should return `1.0.1`.

```sql
CREATE EXTENSION IF NOT EXISTS pg_gql;
SELECT extversion, gql.version() FROM pg_extension WHERE extname = 'pg_gql';
```

## Announcement draft

Use this draft for [PostgreSQL News](https://www.postgresql.org/account/news/) or `pgsql-announce@lists.postgresql.org` after verifying the GitHub release. Mention other channels only after checking the published version.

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

## Community listings and demos

Suggested entry for [awesome-postgres](https://github.com/dhamaniasad/awesome-postgres) or the PostgreSQL wiki.

```markdown
- [pggql](https://github.com/rioriost/pggql) adds property graph storage and a subset of ISO GQL to PostgreSQL 18 and 19.
```

For a demo, describe the node and edge table access methods, compressed adjacency lists and bidirectional shortest-path search. Link to the [benchmark conditions](../README.md) and explain which semantics are covered by the [Lean models](../formal/). Once the image is verified, export a password as `POSTGRES_PASSWORD` and try the PostgreSQL 18 build locally.

```bash
docker run -d --name pggql -e POSTGRES_PASSWORD -p 127.0.0.1:5432:5432 rioriost/pggql:1.0.1-pg18
```
