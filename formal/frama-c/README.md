# Frama-C WP: adjacency varint contract

[`adjacency_varint_wp.c`](adjacency_varint_wp.c) includes the production
[`put_varint`](../../src/adjacency_varint.h) helper used by `src/adjacency.c`.
The ACSL contract and loop annotations live with the implementation; the
verification translation unit needs no PostgreSQL headers or stubs.

## Run

With [Frama-C](https://www.frama-c.com/) and Z3 installed, register Z3 with
Frama-C's bundled or installed Why3 (`why3 config detect`), then run from the
repository root:

```sh
make test-frama-c
```

The default C machine model is `x86_64`. For Apple Silicon use
`make test-frama-c FRAMA_C_MACHDEP=macos_arm`. Set `FRAMA_C` to the executable
path if it is not on `PATH`. This target is independent of the regular build
and `make test-formal`.

Verified on Apple Silicon with Frama-C **33.0 (Arsenic)**, Why3 **1.8.2**, and
Z3 **4.13.4**: **23 of 23 goals proved**. The target treats unknown proof
obligations (including solver timeouts) as errors. Narrowing the function's
write footprint to one byte in a scratch copy made the check fail.

## Scope

For `value <= INT64_MAX` and a writable range of at least the number of bytes
needed for that value's base-128 encoding, WP proves that:

- writes stay inside that exact output prefix (the ACSL `assigns` frame);
- each store has a valid destination and the returned cursor is immediately
  after that prefix;
- the loop terminates, without a loop-unroll bound.

The precondition deliberately does not require nine writable bytes for every
value: `pg_gql_pack_adjacency` budgets only two bytes for the chunk count.
Runtime-error checks for indirect calls are disabled because the helper makes
none. WP reports that its memory model skips pointer alignment guards; the
helper stores only through `unsigned char *`, which has no stricter alignment
requirement than a byte on these machine models.

This is a proof of the helper under its preconditions, not of its callers'
validation or allocation, chunk layout, or PostgreSQL/MVCC. Byte contents
(continuation bits, minimal encoding, and round-trip reconstruction) are
checked separately by the [CBMC harness](../cbmc/README.md).
