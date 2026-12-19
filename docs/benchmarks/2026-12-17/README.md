# pggql 1.0.1 development benchmark · 2026-12-17 JST

[日本語の結果](../../../README.ja.md#-パフォーマンスとベンチマーク) · [English results](../../../README.md#-performance--benchmarks) · [Table generator](../../../tools/report-benchmarks.py)

各ファイル名の末尾の `18` と `19` は pggql を実行した PostgreSQL のメジャー版、`others` は Apache AGE と Neo4j の測定です。最短経路では `shortest-18.csv` に比較対象の2製品も含みます。読取りは入力と試行番号ごとの時間、取引はドライバーが出力した件数・経過時間・集計値です。掲載表には各構成の全22ケースと6つの取引条件を含めました。

## Run conditions

- Apple M4 Max, Apple Container, Linux ARM64, 2 CPUs and 2 GiB per VM, no external network during the measurements. The host was shared. Setup and test jobs could overlap. Timed benchmark phases ran separately. One measured series per configuration, with no cross-run averaging.
- Base commit `6be1739eaed39c01138e9434d7f22e239b6cc553` plus the original P0/P1 fixes. This snapshot predates the subsequent session, graph, type and upgrade changes. [Source fingerprints](source.sha256) identify the files used for the build and drivers. The archived shortest-path CSVs record the Neo4j version but lack PostgreSQL/extension versions and image digests. The reporting tool recognizes those two historical files by SHA-256. Fresh runs must supply these fields. The run used the same read images as the pattern driver according to the run record. Other CSVs include version, image or dataset metadata in comments. The two pggql builds used a clean PGXS build against each matching server. Both used the JDK and PostgreSQL JDBC driver from the PG18 transaction image.
- Comparison drivers ran AGE and Neo4j first for LSQB, analytics, SNB, patterns and transactions. For pggql the large fixtures were loaded in separate disposable VMs with a wait before the answer checks. The workloads below can also be run sequentially. The shortest-path comparison ran pggql on 18, AGE and Neo4j together in one driver invocation, then pggql on 19 separately.
- The first PG18 LSQB attempt with default statistics exceeded the 30-second statement timeout in the `q1` preflight. It produced no timed samples. That execution used a regular join. The reason the planner rejected the optimized path was not recorded. The reported pggql LSQB and analytics runs use `SET STATISTICS 2000` on both label columns before `VACUUM (ANALYZE)`. The 30-second timeout, results and queries are unchanged. This is a tuned run. AGE and Neo4j use the original data loaders. Do not infer the isolated effect of this setting from these results.

## What is measured

| Files | Inputs × timed trials per case | Checks and scope |
| --- | ---: | --- |
| `shortest-*.csv` | 1 × 30 | Width 16, directed, no background. Check count and shortest/longest lengths before timing. The checks do not compare every path ID. |
| `patterns-*.csv` | 4 × 30 | Width 16, nine driver workloads including `cycle`. Result bags or ordered rows are checked per input. |
| `snb-*.csv` | 8 × 6 | SNB Interactive v1 SF 0.1 core read subset. pggql `ic9` joins GQL candidates to SQL using a message recency index. The other engines also use fixture indexes or uniqueness constraints. |
| `lsqb-*.csv` | 1 × 6 | LSQB SF 0.1 projected foreign keys, 424,274 vertices and 1,568,605 edges. Expected counts are 8,773,828, 82,990, 784,511 and 1,079,722 for q1, q2, q4 and q5. Legacy implicit grouping is enabled for pggql counts. |
| `analytics-*.csv` | 1 × 6 | Same underlying LSQB data with IDs for group keys. Check the country membership and top forum reply results. |
| `transactions-*.csv` | 1, 4 or 8 clients × 1,200 | Synthetic, separate graph components per client. Verify fixture state before and after, including IDs and versions. This does not measure shared-hub contention. |

Reads use 10 warmups per input for shortest paths and patterns, 2 for the other suites. The SQL drivers disable JIT and parallel query workers. PostgreSQL uses psql timings, Neo4j uses Java with Bolt. Client conversion and protocol costs differ. Checks run before timed repetitions. For each workload, pool all input/trial pairs, take the median and the sorted observation at rank `ceil(0.95 × n)` (one-based). At n = 6, p95 is the maximum. No extra pggql covering edge indexes were added.

The transaction driver warms up 120 transactions per connection. The mixed workload has 900 reads and 300 writes per connection. Rates use all commits divided by elapsed wall time. The latency shown is the driver's `write_tx` p95 through commit, including only writes. The driver reports counts and percentiles, so individual transaction timings cannot be reconstructed. It aborts on failure and emits zero failure and retry fields on success. The generator checks the commit counts, write counts, rates within printed precision, individual operation counts and ordering of p95 and p99.

## Reproduction

From the repository root, run `python3 tools/report-benchmarks.py --check` to verify the two published tables. To measure again, build the project and comparison images in a clean checkout of the measured sources. The following equivalent commands use new tags for pggql. Retain the JDK, JDBC, server and engine versions recorded in the files when comparing runs. The drivers fetch the pinned input archives when no local archive is supplied.

```sh
set -eu
make compare-bench-images
make image-pg19
age=pggql-age:pg18-age1.8.0
neo=pggql-neo4j-bench:5.26.33
txage=pggql-transaction:pg18-age1.8.0
txneo=docker.io/library/neo4j:5.26.33-community
for pg in 18 19; do
  container build --platform linux/arm64 --file tools/Containerfile.pg-bench \
    --build-arg "ENGINE_IMAGE=pggql-dev:pg$pg" --tag "pggql-run:pg$pg" .
done
container build --platform linux/arm64 --file tools/Containerfile.pg-bench \
  --build-arg "ENGINE_IMAGE=$age" --tag "$txage" .
out=$(mktemp -d)
for run in others 18 19; do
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
