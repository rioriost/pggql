# pggql 1.0.1 release candidate · 2026-12-19 JST

[日本語の結果](../../../README.ja.md#-パフォーマンスとベンチマーク) · [English results](../../../README.md#-performance--benchmarks) · [Table generator](../../../tools/report-benchmarks.py)

各ファイル名の末尾の `18` と `19` は pggql を実行した PostgreSQL のメジャー版、`others` は Apache AGE と Neo4j の測定です。最短経路では `shortest-18.csv` に比較対象の2製品も含みます。読取りは入力と試行番号ごとの時間、取引はドライバーが出力した件数・経過時間・集計値です。掲載表には各構成の全22ケースと6つの取引条件を含めました。

## Run conditions

- We ran one series per configuration on a shared Apple M4 Max using Apple Container. Each Linux ARM64 VM had 2 vCPUs and 2 GiB, with external networking disabled during the run. The amd64 correctness checks ran separately. Other processes on the host were reduced before this run. No local compilation or other benchmark ran during timed trials. We used no cross-run averaging.
- The [measured commit `1540636`](https://github.com/rioriost/pggql/tree/15406369770f5a0d1911cb22d33aa88baf49571d) includes the static analysis fixes, the 1.0.0 SELECT grouping defaults and the new registry diagnostics. We built both Debian 12 ARM64 packages from the PGXN ZIP of that commit. The [package hashes](packages.sha256) identify the ZIP, both .deb files and the installed modules. [Source hashes](source.sha256) cover the extension, benchmark drivers and measurement image recipe. Git archive metadata and package timestamps can change on a rebuild.
- We loaded six large pggql fixtures in parallel, then ran the answer checks, warmups and measurements for one configuration at a time. We collected all 17 files again, including the comparison engines. The PG18 shortest-path driver includes AGE and Neo4j. The [previous series](https://github.com/rioriost/pggql/tree/103a671a6b3a7f14805688323d21708cf5e29d2b/docs/benchmarks/2026-12-19) is separate.
- Both pggql LSQB and analytics runs used a statistics target of 2,000 on the two label columns before `VACUUM (ANALYZE)`, with a 30-second statement timeout. This follows the [previous tuned run](../2026-12-17/). AGE and Neo4j used their original loaders. We did not measure the effect of tuning in isolation.

## What is measured

| Files | Inputs × timed trials per case | Checks and scope |
| --- | ---: | --- |
| `shortest-*.csv` | 1 × 30 | Width 16, directed, no background. Check count and shortest/longest lengths before timing. The checks do not compare every path ID. |
| `patterns-*.csv` | 4 × 30 | Width 16, nine driver workloads including `cycle`. Result bags or ordered rows are checked per input. |
| `snb-*.csv` | 8 × 6 | SNB Interactive v1 SF 0.1 core read subset. pggql `ic9` joins GQL candidates to SQL using a message recency index. The other engines also use fixture indexes or uniqueness constraints. |
| `lsqb-*.csv` | 1 × 6 | LSQB SF 0.1 projected foreign keys, 424,274 vertices and 1,568,605 edges. Expected counts are 8,773,828, 82,990, 784,511 and 1,079,722 for q1, q2, q4 and q5. The driver enables pg_gql.legacy_return_grouping for pggql counts. This is independent of SELECT grouping. |
| `analytics-*.csv` | 1 × 6 | Same underlying LSQB data with IDs for group keys. Check the country membership and top forum reply results. |
| `transactions-*.csv` | 1, 4 or 8 clients × 1,200 | Synthetic, with a separate write target per client and rotating read targets in the mixed run. Verify fixture state before and after, including IDs and versions. This does not measure shared-hub contention. |

Reads use 10 warmups per input for shortest paths and patterns, 2 for the other suites. The SQL drivers disable JIT and parallel query workers. PostgreSQL uses psql timings, Neo4j uses Java with Bolt. Client conversion and protocol costs differ. The drivers collect validation results before the timed repetitions and reject mismatches before reporting a series. For each workload, pool all input/trial pairs, take the median and the sorted observation at rank `ceil(0.95 × n)` (one-based). At n = 6, p95 is the maximum. No extra pggql covering edge indexes were added.

The transaction driver warms up 120 transactions per connection. The mixed workload has 900 reads and 300 writes per connection. In a multi-client run each client reads across all components while writing only to its own. Rates use all commits divided by elapsed wall time. The latency shown is the driver's `write_tx` p95 through commit, including only writes. The driver reports counts and percentiles, so individual transaction timings cannot be reconstructed. It aborts on failure and emits zero failure and retry fields on success. The generator checks the case settings and server versions, commit counts, write counts, rates within printed precision, individual operation counts and ordering of p95 and p99.

## ID registry diagnostics

The standard comparison keeps the original setup, including a manual `VACUUM (ANALYZE)` on the small pggql ID registry before warmup. ID reservations persist after nodes and edges are deleted. Statistics gathered on a tiny registry can therefore keep a foreign key check scanning many more blocks as the registry grows. These results should not be extrapolated to a steady state. We changed neither the foreign keys nor the durability settings.

[Separate diagnostic runs](registry/) use the same packages and write workload at eight clients. Run them after the image build below. The first case matches the original setup, the second leaves the registry to PostgreSQL's automatic maintenance and the third updates its statistics once after warmup. The two switches are mutually exclusive. Profiling adds overhead and none of its timings enter the README tables.

```sh
for pg in 18 19; do
  for mode in initial auto refresh; do
    set --
    case "$mode" in
      auto) set -- --auto-ids ;;
      refresh) set -- --analyze-ids ;;
    esac
    python3 tools/bench-transactions.py "pggql-run:pg$pg" unused unused 2 2g \
      --engines pggql --workloads write --clients 8 --profile "$@" > "rc$pg-$mode.csv"
  done
done
```

## Reproduction

Run `python3 tools/report-benchmarks.py --check` at the repository root to compare both READMEs with the CSV files. To reproduce the measurements, use the source tree containing this report and its [Containerfile](Containerfile). Verify the measured inputs first with `shasum -a 256 -c docs/benchmarks/2026-12-19/source.sha256`. Run the following commands on an ARM64 host with Apple Container. They build new packages and load the six large fixtures serially. The measured images used OpenJDK 17.0.21.1 and PostgreSQL JDBC 42.7.15 from the PG18 transaction image. Check these versions if rebuilding with newer Debian packages. The drivers fetch the pinned input archives when no local archive is supplied.

```sh
set -eu
make compare-bench-images
container build --platform linux/arm64 --file tools/Containerfile.pg-bench \
  --build-arg ENGINE_IMAGE=pggql-dev:pg18 --tag pggql-transaction:pg18 .
pkg=$(mktemp -d)
cp tools/test-container.sh "$pkg/"
cp docs/benchmarks/2026-12-19/Containerfile "$pkg/Dockerfile"
age=pggql-age:pg18-age1.8.0
neo=pggql-neo4j-bench:5.26.33
txage=pggql-transaction:pg18-age1.8.0
txneo=docker.io/library/neo4j:5.26.33-community
for pg in 18 19; do
  case "$pg" in
    18) version=18.7 ;;
    19) version=19.0 ;;
  esac
  CONTAINER=container sh tools/build-deb-package.sh "$pg" 1.0.1 "$pkg"
  container build --platform linux/arm64 --build-arg "PG_IMAGE=postgres:$version-bookworm" \
    --build-arg "PG=$pg" --tag "pggql-run:pg$pg" "$pkg"
done
container build --platform linux/arm64 --file tools/Containerfile.pg-bench \
  --build-arg "ENGINE_IMAGE=$age" --tag "$txage" .
out=$(mktemp -d)
for run in 18 19 others; do
  if [ "$run" = others ]; then
    image=unused
    set -- age neo4j
  else
    image="pggql-run:pg$run"
    set -- pggql
  fi
  python3 tools/bench-lsqb.py "$image" "$age" "$neo" 2 2g --engines "$@" \
    --pggql-label-statistics 2000 --queries q1 q2 q4 q5 > "$out/lsqb-$run.csv"
  python3 tools/bench-lsqb.py "$image" "$age" "$neo" 2 2g --engines "$@" \
    --pggql-label-statistics 2000 --suite analytics > "$out/analytics-$run.csv"
  python3 tools/bench-snb.py "$image" "$age" "$neo" 2 2g --engines "$@" > "$out/snb-$run.csv"
  python3 tools/bench-patterns.py "$image" "$age" "$neo" 2 2g --engines "$@" > "$out/patterns-$run.csv"
  case "$run" in
    18) sh tools/bench-shortest.sh compare "$image" 2 2g 16 10 30 "$age" "$neo" > "$out/shortest-18.csv" ;;
    19) sh tools/bench-shortest.sh single "$image" 2 2g 16 10 30 > "$out/shortest-19.csv" ;;
  esac
  python3 tools/bench-transactions.py "$image" "$txage" "$txneo" 2 2g \
    --engines "$@" --workloads write mixed > "$out/transactions-$run.csv"
done
echo "$out"
```

Use `python3 tools/report-benchmarks.py --data "$out" --write` to regenerate just the numeric tables in a working copy. Review and update the date, settings and evidence path separately before publishing a different run. The SQL and Java drivers live in [tools](../../../tools/).
