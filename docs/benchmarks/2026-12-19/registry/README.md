# ID registry checks during writes

[Run conditions and commands](../README.md#id-registry-diagnostics) · [日本語のベンチマーク](../../../../README.ja.md#-パフォーマンスとベンチマーク)

Each file captures a separate, instrumented run of the eight-client write workload, with 9,600 commits after warmup. Each write inserts a new node and a new edge. On PostgreSQL 18, the profile shows a total of 19,200 foreign key checks against `tx_bench._ids`. On PostgreSQL 19, the same check does not appear as a separate nested statement in the captured data. Dashes denote unavailable metrics. They do not imply that a constraint was skipped. All runs use the standard two-vCPU limit.

- **initial** runs `VACUUM (ANALYZE)` on the small registry before warmup, as in the main comparison.
- **auto** leaves registry maintenance to PostgreSQL. The fixture verifies that the registry has no row estimate at the start. Automatic analysis need not run during a short test.
- **refresh** starts as in **initial** and runs `ANALYZE tx_bench._ids` once between warmup and measurement, retaining the worker connections.

| PostgreSQL and mode | FK checks | Shared block accesses | Blocks/check | Mean ms/check | CPU periods throttled / total |
| --- | ---: | ---: | ---: | ---: | ---: |
| [rc18-initial](rc18-initial.csv) | 19,200 | 1,340,186 | 69.801 | 0.3340 | 55 / 55 |
| [rc18-auto](rc18-auto.csv) | 19,200 | 76,802 | 4.000 | 0.0017 | 34 / 34 |
| [rc18-refresh](rc18-refresh.csv) | 19,200 | 76,805 | 4.000 | 0.0018 | 34 / 34 |
| [rc19-initial](rc19-initial.csv) | — | — | — | — | 32 / 32 |
| [rc19-auto](rc19-auto.csv) | — | — | — | — | 32 / 32 |
| [rc19-refresh](rc19-refresh.csv) | — | — | — | — | 32 / 32 |

For the nested `FOR KEY SHARE` check on `"tx_bench"."_ids"`, divide the sum of shared block hits and reads in `profile_sql_blocks` by the call count. Repeated accesses count separately. Divide total execution time in `profile_sql` by the same count. CPU counters cover the whole VM workload, including the driver. A throttled period can contain a very short delay. The ratios do not measure the fraction of time spent waiting.

ID 台帳は要素を削除した後も増え続けます。PG19 の記録には、この外部キー検査単独の SQL が現れませんでした。表の「—」は未観測を表します。各版で、初期の小さな台帳の統計を使い続けた場合と、統計更新を PostgreSQL に任せた場合、予備実行後に更新した場合を比較しました。表のブロック参照数にはキャッシュのヒットも含みます。各条件1回の診断で、計測負荷が加わるため、ここでの TPS と遅延は README の比較表に含めていません。
