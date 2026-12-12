# Security Policy

## Supported Versions

| Version | PostgreSQL Versions | Status |
| :--- | :--- | :--- |
| `0.1.x` (`main`) | PostgreSQL 18.7+, PostgreSQL 19.0+ | Actively supported |

---

## Reporting a Vulnerability

Please **do not** report security vulnerabilities through public GitHub issues.

Instead, report suspected vulnerabilities privately via [GitHub Security Advisories](https://github.com/rioriost/pggql/security/advisories/new) on the repository.

When reporting a vulnerability, please include:
1. Target `pggql` commit SHA and PostgreSQL version (`18.x` or `19.x`).
2. Minimal reproducible SQL / GQL script demonstrating the issue.
3. Impact assessment (e.g., Row-Level Security bypass, privilege escalation, out-of-bounds memory access, denial of service bypassing `max_states`).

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

3. **Resource & Input Bounds:**
   - Source requests are bounded to `2 MiB` and validated for UTF-8 and ISO GQL bidirectional control character restrictions (`IA019`) prior to execution.
   - Graph traversals enforce configurable state ceilings (`max_states`, `pggql.max_states`) and regularly invoke `CHECK_FOR_INTERRUPTS()` so runaway queries can be safely cancelled via `statement_timeout` or `pg_cancel_backend()`.

4. **Memory Safety & Compiler Hardening:**
   - Critical binary encoders (`src/adjacency_varint.h`) are formally verified with **Frama-C WP (Z3)** and bounded model checking (**CBMC**) to guarantee absence of buffer overflows and integer wrap-around.
   - Extension builds enable `-fstack-protector-strong`, `-D_FORTIFY_SOURCE=2`, and `-Wformat-security` alongside CodeQL and clang-tidy static analysis in CI.
