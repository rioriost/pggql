## Summary

<!-- Briefly describe what this PR changes and why. -->

## Related Issues / ISO GQL Feature IDs

<!-- Reference related issues (e.g., Closes #123) or ISO/IEC 39075:2024 Feature IDs (e.g., G041, GV45). -->

## Checklist

- [ ] New `.c`, `.h`, `.sql`, `.pl`, and `.sh` files include `SPDX-License-Identifier: MIT` in the first 5 lines
- [ ] Passes PostgreSQL 18 & 19 test suites (`make test` / `make test-pg19`)
- [ ] Passes Lean 4 formal verification (`make test-formal` with zero `sorry`) if semantics or optimizer rules changed
- [ ] Preserves Row-Level Security (`RLS`) and `SECURITY INVOKER` guarantees
- [ ] Documentation (`README.md`, `README.ja.md`, `docs/`) updated if user-facing behavior changed
