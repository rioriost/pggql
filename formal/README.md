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

The [clause audit](../docs/lean_audit_ja.md) covers the 2024 edition and
lists the limits of this model. From this directory, run
`python3 audit.py /tmp/pggql-lean-review` to index the declarations, then
`lake env lean /tmp/pggql-lean-review/axioms.lean` to list the dependencies
of each named theorem. Run the same check on `test-axioms.lean` for the
four named test theorems. The optional `--iso` switch also indexes the local
2024 PDF and companion XML files. These licensed inputs are not distributed.

## Reproduce the checks

With [elan](https://github.com/leanprover/elan) installed, run `make test-formal`
from the repository root (or `lake build --wfail` from this directory).
Replay each module with `lake env leanchecker --fresh PggqlFormal` and
`lake env leanchecker --fresh PggqlFormalTests` after building.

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
laws of a finite scalar fragment (`ScalarType.commonType_idem`,
`ScalarType.commonType_comm`, `ScalarType.commonType_assoc`,
`ScalarType.commonType_numeric_closed`, `orderedTypes_once`,
`orderedTypes_sorted`, `orderedTypes_idem`),
and optimization equivalence laws (`repeatHops_add` for bounded hop splitting
and `factorizedStarCount_eq_starMatchCount` for star-pattern degree-product
counting).
`PggqlFormalTests.lean` checks
concrete results using kernel-checked examples. The SQL generator also
includes hand-written expected values. These are regression examples only.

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
  choice and output order are not part of the contract. Counted ANY and
  SHORTEST choose within each endpoint pair. SHORTEST GROUPS counts distinct
  lengths. `shortestGroups_one` proves equivalence to ALL SHORTEST. A supplied
  inline predicate runs before selection. An outer WHERE can only remove
  selected rows.
- `matchClause` returns `none` for `DIFFERENT EDGES` with two or more paths
  and any selective selector (ISO GQL §16.4, as enforced by pggql). Selectors
  are already normalized, including any inherited from `KEEP`. Accepted
  clauses return `some rows` (possibly `some []`) and join independently
  evaluated and selected paths on shared singleton bindings, preserving bag
  multiplicity. For a single selective path, `DIFFERENT EDGES` rules out edge
  reuse before ranking. In a multi-path `DIFFERENT EDGES` clause, all paths
  are non-selective and the join also rules out cross-path edge reuse.
- `matchChain` models mandatory and optional fixed, non-selective clauses
  (§14.3, §14.4, §16.3). It starts with one empty row. For each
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
  §16.3). It applies a supplied clause predicate after selection and the join,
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
  §22.14). Collation selection in §22.16 is assumed. Lean proves equality
  on identical inputs. Engine fixtures compare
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
(such as the 64-hop finite budget). The separate label algebra does not feed the
single-label path matcher. Remaining gaps include nested and repeated
subpaths, local modes, unbounded quantifiers, cross-path dependencies,
general expressions, aggregation, full schema typing and multi-graph queries.

`combineScalars` separates nullability from closed scalar partitions.
`ScalarType.commonType` abstracts precision and represents a failed static
combination explicitly. The scalar ordering does not decide
precedence for structured types, open ANY or constraints. `noPrecedenceTriangle` explains the obstruction
to assigning positions for three cyclic inequalities. It does not verify
the C comparator. `assignInOrder` assumes applicable candidates in priority
order and proves first success and first error on total failure.
`assignList` retries a whole input list. `setProperties` models a snapshot
and IA017 duplicate-key rejection. This leaves the implementation of the
conversions, graph storage and transaction semantics unverified.

The inductive relation `Admits` checks membership for finite, recursively
nested values. It treats records as exact sets of uniquely named fields,
checks each list bound at its own depth and permits a value in a closed
union when at least one member admits it. `Admits.revalidate` transports
membership between snapshots if successful reference checks are preserved.
`assignRef` distinguishes the wrong element kind, a missing referent and
a shape mismatch. Reference keys carry graph, kind, ID and incarnation.
The lookup is supplied by the caller. Shapes check labels and optional
exact sets of scalar field tags. Given two resolved endpoint profiles,
`directed_endpoints_iff` fixes their order. For undirected edges,
`undirected_endpoints_iff` proves that trying both pairings is equivalent
to covering both endpoints and both constraints, including a loop.

`convert` recurses on the target type. A checked result carries an
`Admits` proof. `converted_sound` recovers it after erasing the proof.
The fragment covers signed 32- and 64-bit integers, identity conversions
on other scalar tags, live references, nullable values, bounded lists,
closed records and normalized unions. Excess list entries must all be
null. Extra fields are checked before missing fields. Each union branch
receives the original value, including when a later field failed.

`candidates` filters by value shape assuming static assignability.
The default `targetKey` orders integer widths, list bounds and elements,
and closed fields in name order. It ties on reference constraints.
`convert` passes its key through list elements, records, nullable wrappers
and nested unions. Membership, permutation, sortedness, first success,
first failure on exhaustion and the empty case hold for any such key.

`Included` models §4.12 by set inclusion on a common universe.
`SubtypeOf` specializes it to `Admits` across all snapshots. Mutual
inclusion identifies denotations. Proofs cover the strict inclusion of
INT32 in INT64, nullable types, closed unions, bounded lists, record
depth and reference constraints. Integer representations carry their
original width and can inhabit any modeled integer range containing
the value. Opaque scalar tags represent the other scalar domains.

The separate §22.20 model takes a finite catalog of normalized type IDs
including property records and endpoint references. `requiresBefore`
evaluates precedence obligations against positions in a proposed order.
`orderValid` checks uniqueness, dependency closure and all ordered pairs.
`checkedOrder` restricts a validated catalog order to a requested set.
Proofs cover membership, uniqueness, longest subsequences, pair stability,
idempotence and invariance under reordering the request. Numeric precision
uses integer powers of the radix. `FirstDestination` exposes both the
2024 text (O2) and the symmetric reading (O1) of SR 5n iv 1A.

`solveOrder` enumerates permutations for small catalogs. It succeeds
exactly when some permutation satisfies the checker. For a concrete
nine-type catalog, `triangle_impossible` derives a cycle through numeric,
record and node-reference obligations. Neither endpoint convention
changes it.

`normalizeUnion` flattens a union tree at one level, propagates
nullability and handles open ANY. For a closed input, `normalizeForm`
absorbs narrower components, converts group lists when regular lists
occur and passes the resulting IDs to `checkedOrder`. The proofs establish
membership of the surviving IDs, precedence, idempotence and invariance
under changes to input order or duplication. Material static IDs, bound
metadata and corresponding regular list IDs are supplied by the schema.

`normalization_refinement` connects the normal form to the pair-rank
branch of `gql_order_types`. A family mask is modeled by its membership
predicate. Given an injective structural key and comparison signs that
agree with the catalog order, sorting, adjacent deduplication and writing
each surviving ID at its pair rank give exactly the normalized ID list.
The proof covers the rank calculation at arbitrary lengths. It assumes
the correspondence of the C representation and Lean descriptors.
The C memory operations, fast paths and comparison signs outside the
modeled branches are still assumptions.

### Precision, reference constraints and assignment

* `compareNumber_spec` proves the bit-length comparison against the
  radix-power definition for arbitrary natural precision and integer
  scale. For binary precision b up to 256, `mixed_precision` shows that
  comparing 1000b and 3322d gives exactly the order of 2^b and 10^d.
  The certificate covers 1 through 77 decimal digits. Zero and the
  unbounded tail from 78 onward have separate proofs. The C comparator
  uses this integer test. `precision_units_refine` connects the two
  algorithms on this domain. The unbounded SQL descriptor sentinel,
  encoding of machine fields and structural tie breaks are separate.
* `mergeCommon_spec` proves the two-cursor label scan against inclusion
  for sorted unique lists. `nodeLt_spec` and `edgeLt_spec` decompose
  precedence into required signs, the equal-label case and remaining
  implementation choices. They take child ranks and the final tie
  break as inputs. `edge_text_refined` preserves every forced sign
  under the printed destination convention.
* `targetKeyAt` puts the checked catalog position before the structural
  key. `rankLayout_targetKey` relates the key to the pair-rank output
  under the same comparison hypothesis. `normalizedConvert` accepts
  a closed non-null union of already reduced targets, verifies their
  ID multiset against the normal form and uses that key recursively.
  `normalizedConvert_sound` proves membership of a successful output
  and strictly increasing normalized ranks of the applicable candidates.
  This generic interface accepts an external ID function.

### Checked descriptor tables

`descriptorConvert` takes a finite bottom-up table and computes IDs and
ranks. `descriptorIndex` proves both directions of descriptor lookup.
`targetId_iff` and `targetId_unique` cover recursive target lookup, including
the property record and both endpoints. Missing entries fail admission.
The input uses canonical field, label and endpoint order. The scalar target
abstraction omits decimal precision and string and byte lengths. Lookup
fails for those targets.

`describeForm` normalizes nested closed unions before interning and stops
at structural boundaries. `packForm` uses a link to the material entry for
a nullable descriptor. Member IDs remain material. A list of nullable
elements and a nullable list therefore have different IDs. The empty
union represents NOTHING and its nullable variant represents NULL.
`intern_roundtrip` reconstructs a closed reduced form from its ID in a
duplicate-free table. Intermediate union syntax needs no separate entry.
`nullable_idempotent` covers repeated nullable wrappers.

`descriptorOrder` proposes an order using the recursive comparison.
`certified` checks child bounds, uniqueness, supported shapes, required
precedence and one level of comparison against the proposed ranks for
every pair. `recursive_sign` proves agreement by induction on fuel.
`recursive_node` and `recursive_edge` connect that result to the ranked
reference rules for anonymous types, including undirected endpoints.
`descriptorRefinement` proves that the pair-rank output after ID-based
deduplication exists and equals the normal form uniquely.
`retag_step` and `uniform_sign` show that setting the common nullable bit
before ranking preserves comparisons of material components.
`uniform_layout` and `unionId_refines` connect the recursive syntax, ID,
decoded form and unique output of the modeled C ranking loop including
member nullability. This uses the symmetric endpoint reading on accepted
tables. `descriptorConvert_sound` gives output membership, descriptor
correspondence and strict recursive order on success. Its outer candidate
list must still be a reduced non-null union. Nullable and union types can
occur inside structural targets. C object encoding, machine arithmetic
and paths that bypass pair ranks remain outside the proof.

### Recursive constructor assignment

`assignmentProgram` starts with a certified table and `targetId?`.
`buildAssignment` descends through finite lists and closed records,
unpacking nullable and union IDs anew at each child. `assignment_order`
proves that filtering for constructor shape preserves strict recursive
precedence at every such ID. Bounds check the entire discarded suffix
before a retained child can report a conversion error.

`AssignPlan.result` specifies the observable slot array or SQLSTATE.
`AssignPlan.scan` models the decoded `assign_site` control flow, including
partial writes, inactive siblings and retry. `scan_result` proves agreement
for arbitrary starting slots. `trialLoop_result` and `alternatives_refine`
cover the first applicable error across any nonempty candidate list.
`assignment_refines` connects compilation, execution and output width.

`decodeAssignment` reads the integer stream used by `gql._assign_tree`.
`branch_prefix` proves exact consumption with arbitrary trailing data.
`decoded_iff` characterizes every successful structural parse by the
encoding of a nonempty valid tree. Structural checks include skipped
branches, slot indices and status codes. Conversion semantics are separate.
`encoded_execution` connects decoding to the scan and proves that a
successful output visits every slot once in order. It requires compilation
to succeed with contiguous slices of equal width across alternatives.
The payload model covers NULL, tags, errors and integer conversions to
signed and unsigned binary types of widths 1 through 256. Even skipped
branches must be representable by this model for the execution theorem.

The SQL generator compares eleven independent streams against both
the Lean plans and the decoder. It adds 39 integer boundary cases,
four 32-level nests and 14 malformed streams, including skipped branches.
Four GQL record assignments exercise the INT32 boundaries separately.

### Assignment code generation and conversion checks

`lowerSite` lays out product children consecutively and reuses the
starting offset across alternatives. `checkSite` compares both plans after
erasing private member IDs, including the data and errors on skipped
branches. For validated programs, `generated_assignment` connects descriptor
assignment to execution of the emitted integers for any initial output.
This is a conditional translation validation theorem. It covers supported
nonempty groups, integer payloads, status words and tags. It does not
guarantee successful generation for every input. The implementation of
the C planner, SQL generation, stack limits and memory accesses remain
outside the proof.

`exact_iff` characterizes exact conversion by cross multiplication and
the target bounds. `BinaryGrid` measures a magnitude in units of the
smallest subnormal. `grid_rounding` proves a half-step error bound and
even ties. `rounded_spacing` covers carry into the next binade.
`normal_bits` reconstructs the rounded magnitude from the encoded
exponent and fractional field. `double_classification` derives the
envelope used by `double_endpoints`. Narrowing to binary32 uses the
rounded binary64 operand, including the tie at half the least subnormal.
`single_widen_exact` proves exact widening of each finite binary32 result
into a binary64 property frame, including binary32 subnormal values.
`single_words_frame` connects the two bit patterns to a successful program.

`executeValues` decodes the integer stream, tests numeric conversions
during candidate selection and applies `ClockValue.assign` to the selected
temporal tags afterwards. `converted_execution` equates this scan and
postprocessing with the functional plan for well-formed nonempty streams
that compile to supported contiguous layouts. `run_exact` and `run_clock`
connect one-leaf programs to exact and temporal assignment. For finite
decimal inputs, `double_words_ok` and `single_words_ok` give the success
conditions, selected tag and output bits of the corresponding programs.
`executeValues_layout` proves that every successful stream yields one
output per input position in order, even after temporal conversion.
`retry_exact_clock` handles a two-field record where the bounded exact
number fails and binary64 succeeds. Retrying the whole record selects
the second temporal tag. Retrying the numeric field keeps the first tag.
These results do not verify general mixed descriptor generation, the C or
PostgreSQL implementation of rounding, exceptional floating-point inputs,
signed zero, other rounding modes, calendar bounds or timestamp parsing.

Run the generated SQL as the extension owner in a disposable database.
A transaction temporarily wraps `gql._assign_tree`, records the integer
array passed by the actual planner, calls the original implementation
and rolls the changes back. Fifteen nested assignments check both the
array and the final records. Bounded signed integers carry the exact
numeric family tag 4 with a signed width component. The tests also
compare 138 numeric and 72 temporal cases with the extension. A further
214 comparisons run the conversion programs, including 104 binary32 and
binary64 bit patterns or conversion errors, 100 whole-record and field
retries with temporal values, eight status and range checks and two NULL
cases. For each successful single-precision check, the test also compares
the stored binary64 value before SQL casts it to `real`. Otherwise that
cast could hide a missing conversion in C.

The comparison probe computes its signs recursively. Child IDs run in
reverse rank order for the integer, record and endpoint pairs. Examples
also check a cyclic catalog, missing dependencies, duplicates, invalid
forward references and fallback to the next applicable reference target.

`horizontalAll` distinguishes an unmatched group from an empty group.
Its count preserves NULL members, while `verticalAll` removes them before
integer `sumValues`. Proofs cover order, count and empty input. They assume
ALL and omit overflow and diagnostics. The update proofs cover snapshot
reads and unchanged keys for successful SET, idempotent property removal,
and the nodes and edges that survive DETACH DELETE. They assume the target
keys or IDs have already been selected. The SQL generator compares three
optional group cases, correlated EXISTS and property removal against the
typed graph fixture. Further comparisons exercise path identity after a
page, directed endpoints, and whole-list versus per-item integer selection.
The [audit](../docs/lean_audit_ja.md) records the
scope and the kernel checks for the two modules.

See pggql's [path modes and quantifiers](../docs/phase_2b_paths_en.md) and
[selection rules](../docs/phase_2d_shortest_en.md) for the engine contract.

`mapGroup` isolates a small part of GQ17: apply an already-specified scalar
operation to each member of one flat group with the same singleton context.
`getElem?_mapGroup` proves that output position `i` maps input position `i`,
including out-of-range positions. This preserves order and multiplicity; it
does not model GQL expression typing or evaluation, SQL nulls, aggregation,
or alignment of multiple or nested groups.

## Comparing the type algebra with PostgreSQL

The [test-only module](type_checks/probe.c) includes the production
`src/query/types.c`. It invokes `gql_type_precedence` for all 324 pairs of
18 static descriptors, then `gql_union_type` for the 9,261 ordered triples
over those IDs plus NOTHING, NULL and material ANY. Each triple is tested
both flat and with its first pair normalized separately. The fixture checks
the result kind, nullability and component IDs in their returned order.
The Lean test module checks the recorded matrix against the validated
catalog and specializes the rank proof to those signs. It also compares
40,685 numeric pairs, 144 constrained node pairs and 9,216 constrained
edge pairs. Decimal precisions 1 through 78 and 1000 exercise the signed
and unsigned bit-width boundaries and negative, zero and positive scales.
The reference fixtures vary label inclusion and overlap, property record
rank, directionality, endpoint order and equal endpoints.

A second catalog has 15 descriptors including NOTHING, NULL, nullable
integers, unions, lists of unions and records containing those lists.
The probe compares all 225 signs and 1,575 triples (every ordered pair
and seven choices of the last input). It compares the flat and nested
results and verifies that every member carries the root nullable bit.
Together the probes cover 50,594 comparison signs and 10,836 triples.

Run from the repository root with a disposable local PostgreSQL test
cluster. Use the cluster owner's account with a test superuser connection,
the matching `pg_config` and server headers, and a Linux C compiler. The
script creates temporary C functions and rolls the transaction back.
No test entry point is installed by the extension.

```sh
set -eu
out=$(mktemp -d)
(cd formal && lake build --wfail)
(cd formal && lake env lean --run PggqlFormalTests.lean --type-probe) > "$out/lean"
sh formal/type_checks/probe.sh > "$out/postgres"
cmp "$out/lean" "$out/postgres"
```

The raw C comparison table is an observed input to the proof. Re-run
the comparison after changing the implementation or the fixtures.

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
