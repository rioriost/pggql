# pggql formal query semantics

Lean is the reference specification for the query behavior modeled here. The
first slice is read-only pattern matching over a single finite graph, not an
ISO GQL conformance claim or a proof about the PostgreSQL implementation.

## Reproduce the checks

With [elan](https://github.com/leanprover/elan) installed, run `make test-formal`
from the repository root (or `lake build --wfail` from this directory).

`lean-toolchain` pins Lean **4.28.0**. There are no external Lake packages;
both the core and its test module build by default. `PggqlFormal.lean` proves
that exact-length enumeration agrees with the inductive traversal relation,
that a bounded term only adds a length inside its inclusive range, that trail
admission requires unique edge IDs, and that `ALL SHORTEST` retains exactly the
minimum-length candidates per ordered endpoint pair. It also proves the
pointwise `mapGroup` law below. `PggqlFormalTests.lean` checks concrete expected
results with `by decide` (no native evaluation needed).

## Semantic boundary

- `Graph` is an already-visible graph with unique node IDs and unique edge IDs
  in their respective lists; a hop requires its target node to be present.
  The lists do not model snapshots, how visibility is computed, or RLS itself.
- `matchPattern` takes a normalized pattern: a seed node and a sequence of
  fixed or finitely bounded edge terms. It tests optional single labels,
  enforces shared singleton names, and preserves ordered node/edge IDs and
  quantified edge groups. Zero hops match both boundary nodes at the same
  vertex without testing an edge and bind an empty group. Outgoing, incoming,
  and either-direction matches use stored edge IDs; an either-direction
  self-loop is counted once. `WALK`, `TRAIL`, `SIMPLE`, and `ACYCLIC` apply to
  the complete path. `SIMPLE` may close at its first node only on the last hop.
- Paths from different segment splits are deduplicated only when the full path
  and bindings are identical. Distinct paths can still produce duplicate rows
  after projection. `ALL SHORTEST` preserves minimum-length ties, and
  `ANY SHORTEST` keeps one such path per ordered pair; the implementation's
  choice and output order are not part of the contract.
- `matchClause` returns `none` for `DIFFERENT EDGES` with two or more paths
  and any selective selector (ISO GQL §16.4, as enforced by pggql). Selectors
  are already normalized, including any inherited from `KEEP`. Accepted
  clauses return `some rows` (possibly `some []`) and join independently
  evaluated and selected paths on shared singleton bindings, preserving bag
  multiplicity. For a single selective path, `DIFFERENT EDGES` rules out edge
  reuse before ranking. In a multi-path `DIFFERENT EDGES` clause, all paths
  are non-selective and the join also rules out cross-path edge reuse. Clause
  `WHERE`, if added, belongs after selection and the join; filtering a result
  does not promote a longer candidate.

This is an executable reference, not a query plan. Inputs are well-formed
normalized ASTs, not parsed strings. In particular, group names are assumed
not to collide with other bindings. Name/scope validation, including the
engine's rejection of cross-path inline references and shared strict-interior
variables of selective paths, is not modeled. Neither are engine limits
(such as the 64-hop finite budget). Also out of scope: label
expressions, property predicates and expressions, nested or repeated subpaths,
local path modes, unbounded quantifiers, cross-path predicate dependencies,
other selectors (including counted/grouped shortest and non-shortest `ANY`),
SQL nulls, projection/`DISTINCT`, schema typing, multi-graph queries, and writes.
See pggql's [path modes and quantifiers](../docs/phase_2b_paths_en.md) and
[selection rules](../docs/phase_2d_shortest_en.md) for the engine contract.

`mapGroup` isolates a small part of GQ17: apply an already-specified scalar
operation to each member of one flat group with the same singleton context.
`getElem?_mapGroup` proves that output position `i` maps input position `i`,
including out-of-range positions. This preserves order and multiplicity; it
does not model GQL expression typing or evaluation, SQL nulls, aggregation,
or alignment of multiple or nested groups.

## MGQL provenance and reuse

Aditya Thimmaiah, Tong-Nong Lin, and Milos Gligoric, *MGQL: An Executable,
Small-Step Semantics of GQL*, [arXiv:2608.24565v1](https://arxiv.org/abs/2608.24565v1)
(25 August 2026), [publication DOI 10.1145/3839459](https://doi.org/10.1145/3839459).
The [arXiv source](https://arxiv.org/src/2608.24565v1) contains the paper's TeX
and rules, not the Lean implementation. The article is CC BY 4.0; the code
license is separate.

The paper's data-availability statement links the [Zenodo artifact
10.5281/zenodo.21669636](https://doi.org/10.5281/zenodo.21669636) (`v1` in its
bibliography). Its `mgql-artifact.tar.gz` was checked against Zenodo's MD5
`0a5db505da291076a2f33dce1c9f202a`; the downloaded archive's SHA-256 was
`64856992e9f0edddd26024ee78f8f5ce44b56a57bb7045cba924f737e321ab92`.
The paper also links [EngineeringSoftware/mgql](https://github.com/EngineeringSoftware/mgql);
[revision `4ce4878ab928834b014fb117c1fc041805620505`](https://github.com/EngineeringSoftware/mgql/tree/4ce4878ab928834b014fb117c1fc041805620505)
was checked separately. Both contain an MIT `LICENSE` with copyright 2026
The MGQL Authors and pin Lean 4.14.0. The archive is the source of the adapted
code; its license is preserved in [`LICENSE-MGQL`](LICENSE-MGQL).

| MGQL rule or artifact definition | pggql Lean counterpart |
| --- | --- |
| §5.2 directional endpoint condition; `MGQL/Semantics.lean`, `phiD` | `Direction.connects`, specialized to stored directed edges |
| §5.2 `QPath-Init`, `QPath-Iter`, `QPath-Finish`; `qpathIterate` | `repeatHops` and `Quantifier.counts`, retaining hop identity and testing boundaries even at zero hops |
| §5.2 pattern-list natural join (`PE-And`); `bindingTableJoin` | `joinMatches`, carrying selected paths for the cross-path edge check |

MGQL mechanizes a much broader read-only fragment (mixed stored edge
kinds, schema-aware typing and type soundness, multi-graph and composite
queries, and a small-step query pipeline), but its artifact does not model
shortest-path constructs. This subtree adapts the rules above; it does not
vendor MGQL, import its proofs, or claim equivalence to its full semantics.
Path-mode and selector rules here follow pggql's engine contract.

## Complementary verification

Change the Lean model and examples alongside SQL regressions when changing a
modeled rule. New rules should trace to ISO clauses or be identified as pggql
extensions; MGQL is a source of reusable semantics, not the normative text.

| Tool | Responsibility |
| --- | --- |
| Lean | Query denotation, path laws, and reference outputs for eventual engine comparisons. |
| [TLA+](tla/README.md) | Model adjacency-compaction publication and reclamation under concurrent writes and pinned snapshots; not query denotation. |
| [CBMC](cbmc/README.md) | Check the adjacency varint encoder's byte-level round trip, arithmetic, and memory accesses in a bounded harness. |
| [Frama-C WP/ACSL](frama-c/README.md) | Prove local C contracts without a loop-unroll bound: the same encoder's write footprint, returned cursor, valid writes, and termination under its preconditions. |

These checks run separately from `make test-formal`. None establishes
Lean-to-engine equivalence.
