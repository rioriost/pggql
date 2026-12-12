# pggql formal query semantics

The [Lean model](PggqlFormal.lean) is maintained directly against
[ISO/IEC 39075:2024](https://www.iso.org/standard/76120.html) and applicable
[corrigenda](https://www.iso.org/standard/93701.html), not MGQL or current
engine behavior. It is an executable specification for proving design
properties and a reference for verifying corresponding implementation
behavior. Formalizing the standard and proving properties are long-term work,
not Phase 2 exit criteria. Prioritize §24.2 minimum conformance before
expanding coverage of optional features.

Work from each applicable ISO rule to a Lean definition or relation. Where
appropriate, prove that the executable definition satisfies the relation,
then compare it with the PostgreSQL implementation for concrete inputs.
A claim about the implementation itself needs a separately checked link
between the implementation and the model. Track what is modeled, proved,
and compared to the engine separately. The [feature matrix](../docs/phase_2_features_en.md)
records what the engine supports and distinguishes interpretation choices,
implementation-defined behavior, extensions and gaps. Record clause
references, not copies of licensed standard text.

The long-term goal is formal verification across pggql's own implementation,
not only its GQL semantics. State correctness and safety contracts at module
boundaries, verify the production code against them with the appropriate
tools, and record unproved assumptions about callers, PostgreSQL and other
dependencies. This is not a Phase 2 exit criterion.

## Reproduce the checks

With [elan](https://github.com/leanprover/elan) installed, run `make test-formal`
from the repository root (or `lake build --wfail` from this directory).

`lean-toolchain` pins Lean **4.28.0**. There are no external Lake packages;
both the core and its test module build by default. `PggqlFormal.lean` proves
that a connection has an allowed endpoint placement, a binding merge
succeeds exactly when the shared names agree, exact-length enumeration agrees
with the inductive traversal relation, and a bounded term only adds a length
inside its inclusive range. It also proves the trail, `ALL SHORTEST`, and
pointwise `mapGroup` laws and that extending a working table distributes over
bag concatenation. It proves that a shared NULL cannot join a material
candidate, null extension preserves incoming lookups, and an optional match
yields the qualifying rows or one fallback if there are none. Non-aggregating
`returnAll` preserves the input table's cardinality. `returnStar` orders the
declared element columns by name and accepts an empty row bag with a nonempty
declared schema. The `pageRows` laws show that sorting without paging preserves
the row bag, paging preserves sortedness for a total, transitive comparator,
a bounded page cannot exceed its limit, and the unit input row survives
exactly when the offset is zero and the limit is not zero. Applying
`MATCH` or `OPTIONAL MATCH` to the eliminated unit input yields no rows.
`addNullable` propagates a null on either side, and `andNullable` produces
false when either operand is false, even if the other is null.
`selectWhere_not` proves that negating a condition retains only rows where
the original condition was false, not rows where it was unknown.
`selectWhere_isNotTrue` proves that the original condition and its `IS NOT TRUE`
test retain a combined bag cardinality equal to the input, including unknowns.
It also proves the path mode hierarchy (`Mode.walk_admits`, `Mode.acyclic_implies_simple`,
`Mode.simple_open_iff_acyclic`), label expression Boolean/De Morgan laws
(`LabelExpr.conj_comm`, `LabelExpr.disj_comm`, `LabelExpr.conj_assoc`,
`LabelExpr.disj_assoc`, `LabelExpr.neg_neg`, `LabelExpr.deMorgan_conj`,
`LabelExpr.deMorgan_disj`), edge direction reversal symmetry
(`Direction.flip_flip`, `Direction.connects_flip`, `EdgeAtom.matches_flip`),
the `IW019`/`IW021` scalar type lattice (`ScalarType.commonType_idem`,
`ScalarType.commonType_comm`, `ScalarType.commonType_assoc`,
`ScalarType.commonType_numeric_closed`, `resolveCandidateType_append_nonnull`),
and optimization equivalence laws (`repeatHops_add` for bounded hop splitting
and `factorizedStarCount_eq_starMatchCount` for star-pattern degree-product
counting).
`PggqlFormalTests.lean` checks
concrete expected results with `by decide` (no native evaluation needed).

`make test-formal-engine` compares Lean's witnesses to PostgreSQL 18.7 in a
disposable Apple Container. Lean emits the fixture and expected bag of
ordered node/edge ID sequences for each query. The comparison ignores row
order but preserves duplicates and every ID's position within a path. It
covers the [directed-storage edge patterns](../docs/phase_2l_either_direction_en.md)
with parallel edges and a self-loop, bounded shortest paths, joins on shared
bindings with and without `DIFFERENT EDGES`, leading `OPTIONAL MATCH`, and fixed
`MATCH` chains with observable paths from multiple clauses, including repeated
optional matches and later joins on nullable bindings. It also distinguishes
standalone `RETURN` on the unit input table from `RETURN` after an empty match.
For `RETURN *`, it compares column order, optional NULL bindings, duplicate
rows and `DISTINCT` in a fixed match chain. It also compares independently
paged input to a later `OPTIONAL MATCH` over parallel edges, and a leading
page that keeps or removes the unit row before `RETURN` or `OPTIONAL MATCH`.
It also compares nullable addition and Boolean conjunction on singleton
properties. Pages ordered by computed sums test which rows reach the next
`OPTIONAL MATCH`, including null-extended rows and duplicate edge witnesses.
An `OPTIONAL MATCH` predicate over the same sums compares the qualifying
path bag with parallel edges and the NULL fallback when no condition is true.
Chained examples combine an earlier value with a current value, preserving
duplicate inputs and testing NULL extension separately for each input row.
One uses Boolean properties directly with `NOT`, `AND`, and `OR`, exercising
both qualifying candidates and per-row fallback for an unknown result.
Additional cases compare all six truth tests over true, false, and unknown,
and verify that `IS NOT FALSE` can qualify a candidate whose condition was unknown.
For `FLOAT`, it compares the independently calculated nearest-even results
for selected integer inputs around binary64 precision boundaries.

## Semantic boundary

- `Graph` is an already-visible graph with unique node IDs and unique edge IDs
  in their respective lists; a hop requires its target node to be present.
  The lists do not model snapshots, how visibility is computed, or RLS itself.
- `matchPattern` takes a normalized pattern: a seed node and a sequence of
  fixed or finitely bounded edge terms. It tests optional single labels,
  enforces shared singleton names, and preserves ordered node/edge IDs and
  quantified edge groups. Bounded repetition concatenates valid hops for
  each permitted length (§16.11, §22.3). Zero hops match both boundary nodes
  at the same vertex without testing an edge and bind an empty group. The
  direction model distinguishes directed, undirected, and mixed alternatives
  using allowed endpoint placements (§16.7, §22.3).
  An either-direction self-loop is counted once. The fixed-pattern engine
  comparison includes a typed graph with both directed and undirected edges.
  `WALK`, `TRAIL`, `SIMPLE`, and `ACYCLIC` apply to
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
  are non-selective and the join also rules out cross-path edge reuse.
- `matchChain` models mandatory and optional fixed, non-selective clauses
  (§14.3, §14.4, §15.1, §16.3). It starts with one empty row. For each
  incoming row, candidates first agree on shared names. A three-valued
  predicate sees the current candidate and the incoming names not redeclared
  by the clause; only true keeps the joined row.
  Incoming duplicates survive independently and each clause checks edge
  uniqueness only within that clause. An optional miss fills only newly
  declared names with `Value.null`, distinct from an absent binding, and
  records absent paths for that clause. `extendOptionalRow_no_true` proves
  exactly this fallback when no compatible candidate has a true predicate.
  Shared NULL bindings cannot join material candidates. Paths are retained as
  witnesses, not modeled as named variables in later predicates.
- `optionalMatchClause` starts with one empty incoming binding (§14.4,
  §15.1). It applies a supplied clause predicate after selection and the join,
  then returns the qualifying bag or a single absent binding if the bag is
  empty. `selectWhere` keeps only true conditions (§16.13), and
  `optionalMatchClause_no_true` proves the fallback when all candidate
  conditions are false or unknown. The absent binding represents NULL for
  each newly introduced variable. This does not verify how the engine
  isolates predicate evaluation from invisible graph rows.
- `returnAll` applies a supplied projection once per incoming row without
  distinctness or aggregation (§14.11). A standalone projection uses
  `unitWorkingTable` (§4.3.6); after `MATCH` it uses the matched table,
  which can be empty. Nullable integer addition and Boolean conjunction
  have separate models (§20.20–§20.21); the fixture supplies property lookup.
  This does not model finite numeric precision, expression typing, or the
  SQL evaluation order and casts.
- `trimSpaces` removes U+0020 only from the ends of Unicode character lists
  (§20.24). Lean proves the result cannot be longer than the input. The
  `leftCharacters` and `rightCharacters` models prove the result length is
  the minimum of the requested nonnegative integer count and the input length.
  Engine comparisons exercise `TRIM`, `CHAR_LENGTH`, `CHARACTER_LENGTH`,
  `LEFT`, and `RIGHT` on UTF-8 fixtures. They do not prove the PostgreSQL or
  C functions or model Unicode normalization.
- `compareCharacters` models unpadded Unicode scalar ordering (§19.3 and
  §22.16); Lean proves equality on identical inputs. Engine fixtures compare
  all four ordering predicates on prefixes and BMP/supplementary characters.
  `compareBooleans` supplies the expected result for all four operators on
  false, true and null operands; `truthTest` also drives projection fixtures
  for all six truth tests.
- Optional-match fixtures compare `IS NULL` on node, edge and path bindings
  with the model's null-extended bindings and missing path witnesses (§19.5).
- `existsFixedMatch` models the non-emptiness of qualifying fixed inner
  matches (§19.4). Engine comparisons use both matched and unmatched
  correlated pairs and an inner predicate comparing a local property
  with an inherited property, in both filtering and projection. Fixtures
  also choose a pattern with `CASE` and compare complete path identities to
  distinguish parallel edges. SQL regressions cover duplicate witnesses,
  nullable outer bindings, row-level security, input paging before
  projection, and diagnostics in selected but not skipped `CASE` arms.
  Engine fixtures also compare result non-emptiness after mandatory and
  optional correlated matches, a two-clause `matchChainFrom`, optional
  matching after `pageRows` on the unit input, and a second nested predicate
  receiving the visible names of both enclosing matches. SQL regressions check
  inherited sort keys, intervening paging, shared path identity, and that
  nested `RETURN *` excludes inherited fields. A finite inline-predicate
  comparison checks parallel-edge identity and optional fallback.
  The model does not resolve named path scopes, model general nested queries,
  or cover SQL diagnostic evaluation order.
- `returnStar` takes the declared element names separately from the rows
  (§14.11). It rejects the zero-column type, distinguishes an absent field
  from a bound NULL, and uses the name ordering of the ASCII engine fixtures.
  The model does not derive the full working-table type or model path columns
  for star expansion. SQL regressions cover path columns and result types.
- `pageRows` takes an optional per-row ordering comparator and applies sort,
  offset, then limit to the whole working table (§14.9), including the initial
  unit table (§14.3). `matchChainFrom` resumes matching with those rows.
  Comparators and tie behavior are supplied by the fixture. The model does
  not prove SQL sort expression evaluation or whether execution avoids
  traversal and state charging for an empty input.
- Fixed `SELECT` subquery-source comparisons apply `pageRows` to the inner
  result before outer `selectWhere` (§14.12). The fixtures distinguish
  filtering before the page from filtering after it and include a NULL
  predicate. They do not model general subquery scoping or result types.
- `roundFloatNat` models nearest-even rounding on the binary64 grid for
  in-range natural numbers (§4.16.5 and §20.8). Lean proves a half-step
  error bound. This is not a proof of C conversion, decimal parsing,
  underflow or overflow handling, or floating arithmetic.

This is an executable reference, not a query plan. Inputs are well-formed
normalized ASTs, not parsed strings. In particular, group names are assumed
not to collide with other bindings. Name/scope validation, including the
engine's rejection of cross-path inline references and shared strict-interior
variables of selective paths, is not modeled. Neither are engine limits
(such as the 64-hop finite budget). Also out of scope: label
expressions, property predicates and expressions, nested or repeated subpaths,
local path modes, unbounded quantifiers, cross-path predicate dependencies,
other selectors (including counted/grouped shortest and non-shortest `ANY`),
general three-valued expression evaluation,
projection expressions, `DISTINCT`, aggregation, schema typing, multi-graph
queries, and writes.
See pggql's [path modes and quantifiers](../docs/phase_2b_paths_en.md) and
[selection rules](../docs/phase_2d_shortest_en.md) for the engine contract.

`mapGroup` isolates a small part of GQ17: apply an already-specified scalar
operation to each member of one flat group with the same singleton context.
`getElem?_mapGroup` proves that output position `i` maps input position `i`,
including out-of-range positions. This preserves order and multiplicity; it
does not model GQL expression typing or evaluation, SQL nulls, aggregation,
or alignment of multiple or nested groups.

## Historical attribution

The model first added in `4ab8dcc` adapted three rules from the
[MGQL artifact](https://doi.org/10.5281/zenodo.21669636). These have been
replaced by the endpoint placement, path repetition and binding agreement
definitions above. [`LICENSE-MGQL`](LICENSE-MGQL) remains as historical
attribution, not a dependency or specification source.

## Complementary verification

Change the Lean model, its examples and the engine comparison alongside SQL
regressions when changing a modeled rule.

| Tool | Responsibility |
| --- | --- |
| Lean | Query denotation, path laws, and differential cases against the engine. |
| [TLA+](tla/README.md) | Model adjacency-compaction publication and reclamation under concurrent writes and pinned snapshots; not query denotation. |
| [CBMC](cbmc/README.md) | Check the adjacency varint encoder's byte-level round trip, arithmetic, and memory accesses in a bounded harness. |
| [Frama-C WP/ACSL](frama-c/README.md) | Prove local C contracts without a loop-unroll bound: the same encoder's write footprint, returned cursor, valid writes, and termination under its preconditions. |

These checks run separately from `make test-formal`. The differential cases
show agreement only for the tested inputs, not general Lean-to-engine equivalence.
