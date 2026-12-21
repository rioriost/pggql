# CBMC: adjacency varint codec

[`adjacency_varint_harness.c`](adjacency_varint_harness.c) includes
[`src/adjacency_varint.h`](../../src/adjacency_varint.h), the same static
`put_varint` and `get_varint` helpers used by PostgreSQL's [`src/adjacency.c`](../../src/adjacency.c)
and checked separately by [Frama-C WP](../frama-c/README.md). The harness does
not require PostgreSQL headers, libraries, or a server.

The input ranges over `0..INT64_MAX`, covering the count, positive edge ID
deltas, and neighbor IDs passed by `pg_gql_pack_adjacency`. The destination is
exactly nine bytes with arbitrary initial contents. The harness checks the
returned length, continuation bits, minimal encoding, reconstruction of the
original value, and preservation of the unused destination suffix. It also
checks decoding with arbitrary trailing bytes and rejection when the last
byte is missing. Starting with arbitrary inputs of zero to nine bytes, it
checks that each accepted prefix re-encodes to exactly the same bytes. CBMC
checks pointer and array accesses, arithmetic, shifts, and loop unwinding.

## Run

With [CBMC](https://github.com/diffblue/cbmc/releases) on `PATH`, run from the
repository root:

```sh
cbmc formal/cbmc/adjacency_varint_harness.c \
  --bounds-check --pointer-check --signed-overflow-check \
  --unsigned-overflow-check --undefined-shift-check \
  --unwind 10 --unwinding-assertions --trace
```

Verified with CBMC 6.11.0 on Linux amd64. **0 of 82 properties failed**.

## Scope

Ten unwind steps cover up to nine loop body executions plus the terminating
check. The harness excludes encoder inputs above `INT64_MAX`, caller
allocation and validation, chunk layout, and PostgreSQL integration.
Nothing here is part of the default build.
