# Contributing

Read the [design review](docs/design_review_en.md) and
[development guide](docs/development_en.md) before changing storage or APIs.
[日本語の設計レビュー](docs/design_review_ja.md)と
[開発ガイド](docs/development_ja.md)も参照できる。

- Use C and PostgreSQL's coding conventions for backend code; use PGXS
  rather than introducing another build system without a demonstrated need.
- Run `make test` using Apple Container. Add focused regression cases for
  implemented SQL behavior, isolation tests for concurrency changes, and
  PostgreSQL TAP tests for recovery/replication changes as those features
  are introduced.
- For GQL semantics, derive the [Lean reference model](formal/README.md)
  directly from ISO/IEC 39075:2024 and applicable corrigenda, not current
  engine behavior or an external model. Prioritize §24.2 minimum conformance.
  Keep model proofs, engine comparisons and SQL regressions aligned; run
  `make test-formal-engine` for modeled cases. Record the clause, supported
  subset, implementation-defined choices and extensions in the feature matrix.
- When changing the adjacency varint encoder, run the [CBMC harness](formal/cbmc/README.md)
  for the byte format and `make test-frama-c` for the [ACSL contract](formal/frama-c/README.md).
- Keep each English/Japanese documentation pair equivalent, including
  status, limitations, and acceptance criteria.
- Do not describe an architectural target or an untested property as
  implemented. Resolve the relevant design gates before implementing a
  custom storage format.
- Do not commit credentials, database directories, generated binaries, or
  benchmark datasets. Preserve upstream notices when incorporating code;
  verify dependency license compatibility.

Project-owned contributions are made under the [MIT License](LICENSE).
Preserve PostgreSQL's copyright and license notices when copying or adapting
its implementation source, and mark those files or portions as
`SPDX-License-Identifier: PostgreSQL`. Independently written backend code
does not require that exception merely because it uses PostgreSQL APIs.
See [NOTICE](NOTICE) for scope and [LICENSES/PostgreSQL.txt](LICENSES/PostgreSQL.txt)
for the upstream license.
