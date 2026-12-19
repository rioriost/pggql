# Security Policy

## Versions and security reports

| Version | PostgreSQL versions | Status |
| :--- | :--- | :--- |
| `1.0.x` | PostgreSQL 18.7+, PostgreSQL 19.0+ | Report issues in tagged releases and release candidates using the private channel below. |
| `0.1.x` | PostgreSQL 18.7+, PostgreSQL 19.0+ | Actively supported |

For reports about 1.0.x, specify the published tag (for example,
`pggql-1.0.0`) or the exact commit of a candidate or branch build.
Several builds can share the same version number. Include both the
installed SQL and library versions from the affected database.

```sql
SELECT extversion, gql.version() FROM pg_extension WHERE extname = 'pg_gql';
```

---

## Reporting a Vulnerability

Please **do not** report security vulnerabilities through public GitHub issues.

Instead, report suspected vulnerabilities privately via [GitHub Security Advisories](https://github.com/rioriost/pggql/security/advisories/new) on the repository.

When reporting a vulnerability, please include:
1. Target `pggql` commit SHA and PostgreSQL version (`18.x` or `19.x`).
2. Minimal reproducible SQL / GQL script demonstrating the issue.
3. Impact assessment (e.g., Row-Level Security bypass, privilege escalation, out-of-bounds memory access, denial of service bypassing `p_max_states`).

We aim to acknowledge reports within **48 hours** and provide a remediation plan or patch within **14 days**.

---

## Security Architecture & Invariants

`pggql` enforces strict database security boundaries at both the language and storage layers:

1. **No Raw SQL Passthrough:**
   - GQL input strings are lexed, parsed, and type-checked into an internal Graph Relational IR before execution. Malformed or unparsed text is rejected and never interpolated as raw SQL.
   - Named query parameters (`$param`) are bound strictly as typed values or `jsonb` payloads.

2. **Caller Privilege & Row-Level Security (RLS) Enforcement:**
   - Read and write entry points execute under the caller's SQL privileges (`SECURITY INVOKER`).
   - Node and edge Row-Level Security (`PERMISSIVE` and `RESTRICTIVE` `SELECT`, `INSERT`, `UPDATE`, `DELETE` policies) is enforced at every pattern position and every hop of fixed, quantified, and shortest-path traversals—including native B-tree BFS (`GqlBfsDirect`), `CustomScan`, and parallel workers.
   - Vertices or edges hidden by RLS are excluded **before** shortest-path selection so unauthorized shortcuts cannot influence query results.

3. **Resource and input bounds**
   - The query source limit is 2 MiB. The separate `gql.execute_ddl` entry point limits catalog statements to 64 KiB.
   - Pass `p_max_states` to `gql.query`, `gql.query_typed` or `gql.request` to set the per-call state budget. It defaults to 100,000 and accepts 1 through 1,000,000. The seven-argument `gql.execute` overload takes an explicit state budget for quantified MATCH writes.
   - The traversal strategy determines which states count toward this budget. Use PostgreSQL's `statement_timeout` to bound elapsed time.

4. **Memory safety and compiler hardening**
   - [Frama-C WP](formal/frama-c/README.md) checks the write footprint, cursor and termination of the adjacency `put_varint` encoder under its stated preconditions. [CBMC](formal/cbmc/README.md) checks the encoder against a nine-byte buffer for inputs from zero through `INT64_MAX`.
   - Default PGXS builds enable `-fstack-protector-strong` and `-Wformat-security`. They preserve the server or caller's `_FORTIFY_SOURCE` setting and default to level 2 when no setting is present. Explicit `HARDEN_CFLAGS` replace the project's defaults.
   - The [Security Audit workflow](.github/workflows/security.yml) runs GCC and Clang warning checks, Clang Static Analyzer via `scan-build`, and CodeQL on pushes and pull requests targeting `main`, on a schedule and on manual dispatch. Review the diagnostic counts in each job summary even when the job succeeds.
