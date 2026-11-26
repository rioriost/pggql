# TLA+: adjacency compaction and snapshots

[`AdjCompaction.tla`](AdjCompaction.tla) abstracts `gql.compact` and the
accelerated neighbor lookup in [`gql.walk`](../../sql/pg_gql--0.1.0.sql).
It complements the Lean query semantics; it does not specify GQL paths.

One directional neighborhood starts with one edge in the base. Edge commits
change the authoritative edge set and write an insertion or tombstone to the
same logical delta key. The compactor plans a replacement from the current
base, the first dirty delta row, and the authoritative edges in its snapshot.
Writers can commit before the compactor publishes or aborts. Publication
atomically replaces the base and retires only the delta **version** it picked
(`ctid` in the SQL). Here `(id, present)` serves as a version identity: an ID is
inserted once, deleted at most once, and never reused. One reader can pin a
committed view; abstract reclamation can discard other old views.

The invariants require that:

- A pinned view remains available after publication and reclamation.
- Base plus positive delta rows, rechecked against authoritative edges, returns
  exactly the live edges in every retained view.
- A stale base entry still has a tombstone so a later compaction can clean it.
  For example, if compaction picks an insertion and a writer deletes that edge
  before publication, retiring by edge ID alone would erase the newer tombstone.

## Run

From the repository root, download the official [TLA+ tools v1.7.4 release](https://github.com/tlaplus/tlaplus/releases/tag/v1.7.4)
(TLC 2.19) and verify its published checksum. Keep the jar and TLC output in
local scratch; do not commit them.

```sh
mkdir -p .local-work/tla-deps
curl --fail --show-error --location \
  --output .local-work/tla-deps/tla2tools-1.7.4.jar \
  https://github.com/tlaplus/tlaplus/releases/download/v1.7.4/tla2tools.jar
printf '%s\n' 'bee4a54f3ee3d4afc347c3240ec2d9e93b075104  .local-work/tla-deps/tla2tools-1.7.4.jar' | shasum -c -
```

Once the checksum passes, run the model. On macOS, if `java` resolves to the
system shim, use `/opt/homebrew/opt/openjdk/bin/java` for Homebrew OpenJDK.

```sh
cd formal/tla
java -Xmx512m -XX:+UseParallelGC -cp ../../.local-work/tla-deps/tla2tools-1.7.4.jar \
  tlc2.TLC -workers 1 -metadir ../../.local-work/tla-deps/model-check \
  -config AdjCompaction.cfg AdjCompaction.tla
```

TLC found no invariant violations: 151,942 states generated, 44,315 distinct,
none left on the queue, and search depth 13. On scratch copies, retiring by
edge ID violated `StaleBaseHasTombstone`, and allowing reclamation of a pinned
view violated `PinnedSnapshotRetained`.

The config bounds the model to three IDs and five commits total (writes and
publications). There is one base range, one picked delta row per compaction,
one compactor, and one pinned reader at a time. Atomic commit and retention
of the current view are assumptions. This checks safety of the abstraction,
not PostgreSQL's MVCC or VACUUM implementation, physical tuple reuse,
multi-chunk selection, lock behavior, or liveness. It is not part of the default
build. For SQL-level coverage see
[`storage_compaction.spec.in`](../../test/specs/storage_compaction.spec.in).
