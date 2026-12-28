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
named test theorems. The optional `--iso` switch also indexes the local
2024 PDF and companion XML files. These licensed inputs are not distributed.

After `lake build`, run `python3 -B check_sites.py` with the licensed XML
installed locally. A C11 compiler (`CC`, default `cc`) is also required
for the descriptor comparison. It passes anonymous grammar shapes to Lean on standard
input. For 791 productions it checks the possible child counts and the
unary classification against the [ledger](../test/conformance/site-arities.csv).
The remaining 23 require external predicates.

For the recursive check, the same corrected XML supplies 814 productions
with references retained by ordinal. A whole production subject to an external
condition becomes a hole. Terminal identity is irrelevant to these counts.
Python proposes finite traces. Lean checks their expansion and closure of
the productive set at both boundaries via `boundaryCheck`. In the lower
grammar no hole has an expansion, and 722 productions remain productive.
In the upper grammar each hole has a witness, and all 814 are productive.
The upper counts for the 791 concrete bodies agree with the ledger.
By `productive_holes` they remain exact for any productive external bodies.

The theorems `finite_boundary`, `stable_caps` and `bounded_unary_correct`
cover any grammar filling those holes while keeping the other bodies fixed.
The sets of child counts capped at two coincide at both boundaries for
717 bodies. The sufficient unary test settles 296 positive and 448 negative
cases. It leaves 47 concrete bodies undecided and makes no claim about the
23 holes themselves. A negative answer can include an unproductive body.
The XML translation, external predicates, lexical feasibility of concatenated
tokens and identification of explicit site declarations in C are outside
these proofs.

A second check uses five positive witnesses from the pggql lexical profile.
It pins their XML ordinals and verifies a finite expansion for `9E9`
through the original mantissa and exponent rules. Only the terminal
characters needed for that word survive projection. Lean checks the ASCII
identifier start and continuation in `_0`, the printable comment body
`x` and LF as an end of line. The token separation regression exercises
all five in one request, including an LF-dependent byte continuation.

Under that profile the lower bound rises to 796 productive bodies. All
791 concrete bodies then agree with the ledger, with 330 unary and 461
non-unary. The other 18 external definitions remain unresolved for this
check. The child counts of all 23 external bodies remain opaque.
`witnessed_boundary` allows arbitrary definitions admitting the witnesses
as individual words. It does not assert that the words may be concatenated
in all contexts or that every implementation admits the same witnesses.

For the 327 required productions, `check_sites.py` keeps every alternative
of the original corrected grammar when testing the universal output rule.
It checks 124 unary and 185 non-unary bodies. The 18 external bodies keep
an unknown arity. In the concrete bodies, 570 references to required symbols
and 171 outside that set have supporting expansions. Six positions refer to
unresolved external definitions. These are syntactic positions, so a repeated
group is counted once and alternative branches need not occur together.

`DirectCalls` preserves the direct calls of an instance in order.
`reference_input` associates an input decision with an available occurrence.
`certified_output` connects the universal output criterion to the checked
grammar and the actual child list. The tests exercise all four input and
eight output presence masks. They distinguish missing evidence, proved
absence, and explicit omissions. The latter can disable a default even
when every field is omitted. A missing ledger entry leaves the declaration
unreviewed. These checks do not count a production as conforming.

A separate profile supplies six additional words for the six pending
references. The checker preserves the original lower bound and requires each
reference to be absent there but available with the additional words.
The three quoting modes admit ASCII `x`. A space supplies the separator.
The Arabic-Indic digit U+0661 and letter U+00E9 use Python's Unicode
database and checks against the XML terminal alphabet. In that model
802 productions have a finite expansion. This is lexical evidence only.
The external bodies' direct child counts remain unknown.

A third profile inspects the **18 mandatory** external bodies. This set
differs from the 18 unresolved definitions after the first five witnesses.
The mandatory set includes those five and excludes five optional bodies.
The boundary check now has 809 finite expansions, counting lexical
classification witnesses. It does not show that all witnesses can occur
in executable source. In particular, §21.3 SR8 classifies nine controls
that this implementation excludes from raw literals and comments under
IA019. The U+0020 witness for IV023 represents the chosen truncation policy.

Seven of the 18 have a written expansion before a Syntax Rules marker.
The checker validates all 14 direct reference positions in those expansions
and emits one checked spelling per expansion. The three quoting alternatives
have one immediate child each. The three doubled delimiters and scientific
notation have two each. Two occurrences of the same symbol count separately.
`restricted_unary` proves that nonempty restrictions on spellings preserve
these counts **if every instance follows the written expansion**.
`emitted_unary` connects that premise to an accepted emitted example.
`fixed_output` proves the effect on a group known to lack an explicit
declaration. No such absence is inferred from the XML.

The other eleven mandatory bodies contain only the marker. A character
class or a requirement to follow another rule does not provide an explicit
immediate-child list. `word_does_not_determine_arity` shows why accepting
a word cannot settle that question. Those eleven retain unknown arity.
The original opaque cells remain unchanged in the ledger. No count here
establishes an execution frame transition under §4.8.2.

The checker also verifies every adjacent edge of each path listed in
[site-overrides.csv](../test/conformance/site-overrides.csv) against the
corrected XML. For each declaration it sends the target shape and five
presence bits to Lean. `route_occurrences` verifies that each adjacent
pair has a supporting instance. In 25 clause rows a step has multiple
references of the same name. Even a single reference can be repeated
in an instance. Lean checks all five affected production shapes.
The composite primary occurs in the base or recursive branch, at child
index zero or two respectively. Four comma lists share the same proof
of the head and every repeated position. The 25 rows contain 33 such
steps and 66 static combinations. These counts do not identify a specific
runtime repetition or decide whether a conditional clause applies. These guards check `SiteTypes.fill` and
`ExitTypes.fill` with that declaration in isolation, including a declared
empty record or table. They complement the general `partial_annotations`
theorem. This does not establish that the clause mapping is complete,
that its conditions hold at a given occurrence or that C constructs the
same annotation. The separate site review reports those gaps.

[The C driver](site_chain.c) uses the inline functions in
[working_types.h](../src/query/working_types.h) and the working,
statement and query descriptors extracted from query.h. It checks the
catalog wrapper and runs all 4,096 pairs of input, output and unary masks.
Lean compares the origins of the final input and output after descending
and returning through both frames. Each origin identifies the record,
table, order, column preference and result as a group. The proof of
`descriptor_walk_append` covers chains of arbitrary length. The driver
uses synthetic value and list payloads and the all-null absence convention.
It does not verify PostgreSQL layouts, memory safety or the choice of
the unary bit by a production caller.

For child entry the driver varies 17 descriptor bits over 131,072
combinations, including a populated fixed record. A valid unit descriptor
must survive the joint input default without copying the caller's table.
The separate `child_defaults` and `nested_snapshot` proofs require one
empty row in the execution model. The C descriptor test alone cannot
establish the actual number of rows supplied by SQL.

The [request frame functions](../src/query/request_context.h) run 432
nested transitions. Both statement and evaluation pushes copy the outcome.
Only an evaluation keeps the caller's plan. Successful nested publication
requires an omitted child result and preserves the parent result, including
an empty or non-empty table. A refused pop retains the stack. The driver
also probes discard, wrong-top and inactive requests. `fused_page` relates
page warning sequences to direct updates of the parent's first warning.
The compact result model excludes scalar values and exceptions. It assumes
a live request and fresh storage for each pushed frame.

## Scalar DISTINCT and comparisons

`ScalarProjection.validate_iff` proves that scanning each position separately
accepts exactly when every pair of rows has comparable scalar values at
every position. `failure_iff` supplies the converse witness for 22G04.
The proofs cover arbitrary widths and input orders, including empty
inputs and columns of NULLs. A NULL cannot erase a previously observed
domain. An unequal earlier field cannot hide a conflict in a later field.

`ProjectedScalar.same_iff` distinguishes §22.12 from §19.3 equality.
Two NULLs belong to one DISTINCT class even though their equality is
unknown. For finite numbers after conversion, the equivalence proof uses
integer arithmetic at arbitrary scales. Origins may affect identity.
`ScalarProjection.same_equivalence` lifts the result to all positions.

`check_sites.py` compares all 25 ordered tag pairs with
[truth_domain.h](../src/query/truth_domain.h) and the final transition
branch extracted from [property.c](../src/query/property.c). The driver
substitutes a rejection marker for the PostgreSQL error and tests all
four Boolean equality pairs. It checks container tags only. It does not
verify recursive values, PostgreSQL decoding, error delivery, numeric
conversion, SQL planning or comparator order.

## EXISTS after DISTINCT and paging

Under §19.4 the child completes before the predicate tests its result.
`MatchCompletion.exists_eq` compares the full child observation with
a count threshold after projection and duplicate removal. For a fixed
request MATCH with DISTINCT and a scalar condition, the materialization
model consumes the complete input even if a consumer demands only one
batch. Without that guard the theorem requires sufficient demand.
An upstream empty-input gate can suppress the scan. A terminal LIMIT 0
still observes earlier failures and warnings.

`late_error` preserves the first child failure after any successful
prefix. `late_warning` includes warnings from candidates that contributed
no rows. The successful trace uses the child-frame publication rule.
`child_before_page` covers a failed projection and invalid pagination.
The model uses supplied batches in evaluation order, a supplied
projection and canonical, comparable row keys. It does not prove that
the PostgreSQL planner generates this trace or that all GQL values have
such an encoding. On failure only the error code is observed.

`exists_distinct_unpaged` proves nonemptiness is unaffected by duplicate
removal alone. With OFFSET, duplicate removal can change the answer.
`exists_statement_page` proves the strict threshold against the actual
page model, including the zero-limit sentinel at the signed 64-bit maximum.
The host driver compiles the [MATCH predicate](../src/query/plan_domain.h)
on the five relevant Boolean fields and checks all 32 inputs. It compares
56 exact thresholds and 392 page sizes from
[page_order.h](../src/query/page_order.h) with Lean at selected boundaries.
These checks exclude the rest of the SQL generator.

## Implicit syntax and written feature use

`LocalSyntax` records whether the local production supplied an argument
as well as its effective value (§5.3.2.6). `substitution_origin` recovers
the original option even when the payload is itself NULL.
`substitution_effect` relates executions that depend on the value alone.
Mandatory syntax such as ALL need not emit any feature ID. The optional
spellings REPEATABLE ELEMENTS, explicit NULL placement and explicit
character bounds keep their feature IDs even if they name the default.

The examples cover RETURN, MATCH, sorting, root graph and private type
parents, character lengths, CASE, general set functions and decimal scale.
Character TRIM checks the required argument before FROM before applying
defaults. Its simple form is equivalent to trimming spaces on both sides
without an explicit GF06 occurrence. The existing YIELD check separately
handles empty internal projections that cannot be spelled explicitly.

`check_sites.py` compiles the production MATCH mode parser, NULL placement
branch and edge-check predicate. Tokenization, the flag sink and lookahead
are supplied by the host driver. It checks mode synonyms, assignment-like
names, the feature IDs G002, G003 and GA03, the independent TRAIL condition
and all eight inputs of `gql_nulls_first`. These checks do not verify
the entire parser, source locations or the PostgreSQL flag-reporting API.

## CASE and implicit RETURN names

`case_admitted_iff` distinguishes a bare NULL from an expression whose
value is NULL. The latter provides a declared type. `case_implicit_types`
and `simple_default_expansion` compare a missing ELSE with written ELSE
NULL for type combination and ordered evaluation (§20.7, Cor.1).
`prefix_cast` connects conditional prefix selection to the searched
form. A selected NULL must stop evaluation. A prefix that did not match
can be followed by another prefix or by the fallback.

[The CASE driver](case_chain.c) compiles eight functions extracted from
the parser, compiler and evaluator. It compares 720 simple and 720
searched two-arm inputs with Lean, including unknown conditions,
rejected all-NULL lists and prefix continuations. It checks span endpoints,
the number of operand reads and restoration of the outer selector.
The host supplies resolved condition truth values, mock scalar tokens
and leaf codecs. It also checks the extracted selector-expansion function
on a label-triggered CASE and a nested OR, including the comparison
right-hand side that must not be rewritten. An error sentinel identifies
selection of a failing leaf. These checks do not exercise the actual
simple WHEN parser, diagnostic or type conversion.

`return_reference_expansion` and `return_reference_image` preserve
the original canonical name across LET substitution and alias expansion
for resolved table references (§14.11). A parser fragment checks 20
combinations of written aliases, variable references, LET references
and expressions requiring AS. Name resolution itself is supplied.
Quoted-variable extensions and endpoint insertion are outside this test.

### Generated identifiers and internal keys (§§21.1, 21.3)

The logical generator allocates distinct canonical regular names under a
bounded schedule, an identifier profile and complete exclusion sets.
C uses a private byte prefix for internal storage. This prefix fails
identifier validation. `scheduled_storage` proves equality of reads for
isolated slots, and `scoped_visibility` proves equality of public projections
with order and multiplicity preserved. `simultaneous_alias` shows why a
repeated storage key cannot generally stand for distinct live names in
one dictionary. `open_type_slot` checks that the generated graph type
name remains free across open graph creation without a source.

`check_sites.py` inventories three parser and nine planner occurrences of
the private prefix, checks the unmaterialized open-graph type path and
counts ten visibility calls. It compiles the visibility and forbidden-character
predicates and compares 93 key samples with Lean, including YIELD, LET,
FOR TABLE, ORDER, SELECT, CALL capture/reference and EXISTS formats.
It also checks ASCII and absent or empty names and the order and lengths
of reserved words. The samples use synthetic serial numbers and ASCII
suffixes; the occurrence count is not a proof of semantic site completeness.
The inventory also checks local YIELD and LET exclusion conditions, the
single-column FOR TABLE producer, ORDER heading checks, SELECT shadow
condition and single-column EXISTS witness construction. These source
anchors detect changes to those conditions; they do not prove their
inputs or lifetimes complete.

`generation_room` bounds an annotated schedule and its supplied name
lists, while `generation_at_site` and `generation_canonical` establish
freshness and canonicality for each allocated semantic name.
`scheduled_storage` requires the physical key roles to equal that schedule;
`work_table_semantic_lookup` additionally requires distinct live addresses.
The C-to-model construction of complete catalog, parameter and program
name lists, the per-occurrence schedule and its byte-offset bound, and
distinctness or isolation of live physical slots at every call site are
not established by the samples. Non-ASCII canonicalization at these
boundaries remains a separate obligation.

The resolved-producer model now constructs addresses rather than assuming
they are distinct. `producerSlots` numbers columns in one producer;
`resolvedSlots` numbers successive producers, including empty ones;
nested producers must be supplied as separate rows.
`resolved_slots_unique` and `resolved_slots_roles` hold for arbitrary
supplied rows. `resolved_slot_schedule` uses those results in the existing
semantic lookup theorem, without a separate address-uniqueness or
role-correspondence premise. This does **not** construct the rows from C,
prove that a copied expression was classified as reuse, or connect the
complete runtime event count to the source-byte population bound.

The finite event classes reviewed here are:

| Class | Construction and reuse boundary | Scope obligation |
| --- | --- | --- |
| Anonymous graph positions | `reserve_path_terms` zero-initializes node/edge arrays; `parse_pattern_branch` inserts omitted endpoints by array position. `append_path_body` copies a body into its owner's offset and merges a shared boundary. | The identity is owner plus node/edge ordinal, not a missing or repeated name. A flattened body shares its boundary; nested/repeated bodies need distinct ownership. |
| YIELD / LET | Parser serials plus the original binding name; rename visitors transport that identity. | Counter propagation through parser copies and uniqueness of every live renamed binding still need a complete trace. |
| ORDER | Physical projected keys have local serials; equivalent operands can reuse an existing `order_inputs` entry. Logical headings use an increment-first cursor checking both `names` and `available`. | Separate physical/logical producers may reuse spellings. Their correspondence and the lifetime of every input heading remain caller obligations. |
| CALL | Capture and reference fields use projection ordinals. Copied field expressions retain their source identity until installed in a new producer. | Independent calls can restart numbering; capture/image/reference lanes must remain in their corresponding producers. |
| EXISTS / FOR TABLE | A child result or queried-table producer has one fixed private field. | Repeated spellings are safe only at separate producer boundaries; they are not globally fresh strings. |
| Correlated SELECT | A shadowed output uses its projection position; the original alias remains available for expression resolution. | Child output and fixed record namespaces must be separated before publishing the child by position. |
| SQL-only aliases | Result columns are remapped to `cN` at derived-table/CTE boundaries; relation aliases and probe names use local indices, depth or source positions. | They are not additional GQL generated identifiers or additional jobs in the six-role schedule. Quoting prevents syntax injection, not same-scope capture; each SQL scope still needs its own namespace argument. |
| Open graph type | The logical fresh name is erased and no private type is installed. | Catalog/name exclusions remain a semantic witness obligation. |

#### Anonymous path slot trace from C

The parser and binding resolver give a finite positional trace for ordinary
paths and repeated bodies. `parse_pattern_branch` starts with capacity for one
term; each direct edge branch reserves `nedges + 1` and increments `nedges`
once. A nonrepeated nested body instead advances the parent by its body term
count through `append_path_body`. The leading, trailing, and adjacent omitted
nodes therefore remain the zero-initialized node positions at the current
ordinal; capacity growth does not increment `nedges` or create an additional
logical position.
For a path with `n` terms, the live array domains are nodes `0..n` and terms
`0..n-1`.

For `append_path_body`, let the parent and body have `n` and `m` terms before
the append. Its `term = n` is the shared boundary ordinal: it merges
`body.nodes[0]` into `path.nodes[n]` when `has_boundary`, copies body nodes
`1..m` to parent positions `n+1..n+m`, and copies all `m` body terms and
repeat pointers to `n..n+m-1`. The final `nedges` is `n+m`; local-mode and
subpath node ranges are shifted by the same `n`. This adds no second identity
for the joined boundary. In contrast, `append_repeated_path` shallow-copies
the body into its own `GqlRepeatedPath`, then adds one repeat term to the
parent. Nested repeat `parent` links are assigned there; `number_repeat_scopes`
later counts a repeat as one outer term and recursively numbers its body.
Alternatives are separately copied `GqlPattern` branches; the supported
alternative restrictions reject repeated terms and interior named bindings,
while the enclosing pattern keeps their common endpoint names.

`resolve_bindings` visits each root node ordinal from `0` through `nedges`,
then its term at that ordinal, recursing into a repeat body instead of binding
the parent repeat as an edge. `bind_repeated_body` follows the same node/term
order. `find_local_entity` does not search for a `NULL` name, so
`bind_entity` allocates each anonymous node or edge as a distinct binding
index; named bindings may intentionally reuse an earlier index. This supports
the C-side invariant that an anonymous slot is identified by its pattern or
repeat-body owner and its node/term ordinal, while a shared flatten boundary
is represented once. One additional non-positional event exists in `bind_edge`:
for an already-bound named edge with either-direction matching, the helper
allocates a separate unnamed `match_binding` unless an identical ordered
orientation was already found. It is an auxiliary orientation binding, not a
new path term, and must not be silently counted as a path ordinal.

This trace does **not** yet construct the formal `GenerationInput.jobs` (or
`resolvedSlots` producer rows) from those C bindings. In particular, the
`InternalRole.anonymous` schedule has no proved one-to-one mapping here to
each `NULL`-named node/edge binding, and the alternative branch copies are
not shown to enter a particular producer row. Therefore the parser trace
cannot discharge `rows.flatten.Perm g.jobs`, producer-row completeness, or
complete live-address uniqueness for these events. A remaining proof must
connect the C binding/owner identities and the actual producer collection
loop to the formal role jobs; parser position arithmetic alone is not a
proof that SR22/SR23 pass.

`CONTAINER=/opt/homebrew/bin/container python3 -B formal/check_path_collector.py`
is a narrower executable adapter for nonquantified, anonymous, fixed linear
MATCH paths. It builds a temporary instrumented copy of the actual parser and
planner on the existing PG18 and PG19 Bookworm images, starts disposable
clusters, and executes five nonempty-graph cases through both `gql.query`
and the mandatory `gql.request` API. Probes record each
`bind_entity` allocation or reuse, the node/edge positions receiving those
bindings in `resolve_bindings`, and each selected source in
`emit_fixed_match`. They capture the emitted SQL source fragments and
connection predicates, not alias names regenerated from binding indices.
For each path position, the checker compares the observed binding with its
actual emitted relation alias and with the aliases in its endpoint joins;
the either-direction case also checks the actual identity join for its
auxiliary orientation source. The named either-direction reuse case is
classified separately and does not add that source to an anonymous role
row. The anonymous-only cases require a one-to-one, contiguous match between
the allocation, path positions and selected sources. For these fixtures
both APIs visit the same instrumented emitter and produce identical binding,
position, source, alias and parser-anchor observations. Unsupported or unclassified observed
events fail the adapter. `python3 -B formal/test_path_collector.py` checks
that missing, duplicate, unexpected, misdirected and misclassified events are
rejected.

The adapter passes each observed anonymous source-index list as a virtual
joined-producer row to `resolvedSlots`, and Lean compares its addresses and
roles against those C observations. The constructed `GenerationInput` uses
synthetic sequential offsets and one `.anonymous` job per observed position;
it demonstrates that this finite adapter fits the existing definitions, not
that the offsets are actual source positions or that this is the complete
program schedule. The joined-producer row abstracts several emitted SQL
relation sources: the observed aliases are SQL relation names, not generated
GQL identifiers, and this comparison does not establish a physical SQL
projection layout. Named paths are covered only by the reuse classification;
quantified/repeated and alternative paths, general nesting, other producer
strategies, and all other generation roles remain outside this collector's
scope. The general producer-row completeness and
`rows.flatten.Perm g.jobs` obligations therefore remain open.

The parser probes independently measure **one-based** byte anchors using
`parser->start - parser->source + 1`, and character positions using the
production `source_position`. `node_pattern` and `parse_edge_term` capture
these before consuming their opening tokens. Instrumentation-only members
in temporary copies of `GqlNodePattern`/`GqlEdgePattern` transport these
measurements through the actual assignments and `memcpy`; `GqlPattern` also
gets a temporary allocation-owner serial. None of these members are
production source spans or formal producer scopes. Python validates UTF-8
prefix decoding and the original source token at every captured byte.
For `/*` followed by U+00E9, U+754C, U+1F642 and `*/ MATCH ()-[]->()`,
the first node's byte anchor is 21 and its character position is 15, on both
APIs and PostgreSQL versions.

The fixed `copy` case appends two adjacent parenthesized one-edge bodies.
Snapshots bracket each actual `append_path_body`, checking every copied
node/edge anchor against the observed offset and preserving the parent's
earlier slots. The shared boundary's later source token at byte 33
(character 27) joins the existing node whose retained anchor is byte 29
(character 23). Six parsed node/edge occurrences resolve to five slots and
five emitted sources. The checker accounts for the joined token explicitly;
it must not create another slot/job or silently discard that occurrence.
Both roots and copied bodies are matched by the measured owner serial, then
the root's surviving anchors are checked at its actual binding ordinals.
The focused tests reject byte/character confusion, code-point splitting,
missing/duplicate anchors, wrong copy offsets/owners and changed boundaries.

The Lean adapter's sequential offsets remain synthetic and are separate
from these parser observations; this change adds no theorem or complete
`GenerationInput` construction. Production `GqlPattern` retains only a
pattern-level position, and anonymous name spans are absent
(`parse_element_name` returns before filling one when the name is absent).
Omitted nodes have no independent opening token and are not covered by this
explicit-token collector. A general source-site construction still needs
an anchor policy and multiplicity bound for omitted slots, shared/copy
events beyond the two measured appends, orientation auxiliaries and all
other generated events, plus a proof of `GenerationInput.limits`.
`source_position` is a character position, not a byte offset.

`CONTAINER=/opt/homebrew/bin/container python3 -B formal/check_exists_scope.py`
observes one separate correlated fixed-pattern case, again using only a
temporary instrumented build:

```
MATCH (a:Root)-[:Outer]->(), ()-[:Inner]->()
RETURN a AS root, EXISTS { (a)-[:Inner]->() } AS hit
```

Both `gql.query` and `gql.request` return two named-node/Boolean pairs on
PG18.7 and PG19.0 Bookworm. The graph-aware
`gql.flag(source, 'scope_graph')` reports no feature flags for this source.
The graph has two `Root` nodes with `i=1` and `i=2`, an `Outer` edge from
each, and a single `Inner` edge from the first. Their allocated IDs are
stored as `first`/`second` in a separate SQL seed table. Each API publishes
`root` as `gql.node_value`, the carrier of this SQL-created JSONB graph;
SQL matches `(root).id` to the stored IDs with a LEFT JOIN. The resulting
bag must be exactly `(first,true),(second,false)`, with no NULL/unknown ID,
NULL Boolean, duplicate or missing row. The independent outer anonymous
`Inner` pattern sees the very same edge as the inner pattern. Thus an
uncorrelated inner EXISTS would return true for both rows.

The earlier `a.i=1 AS first` marker had no graph-free flags, but its
graph-aware check reports `GA04|56` for this open graph (observed on PG18.7).
It is not the mandatory-only source used here. Publishing the node instead
moves this marker comparison to SQL; graph-aware nonempty flags, including
GA04, are rejected by the checker.
The pattern uses the graph-pattern form of EXISTS, not the optional direct
MATCH block flagged GQ22 (`test/conformance/types.csv`, 19.4 SR3).

On these runs the outer patterns have observed owner serials 1/2 for
`gql.query`, and the inner pattern has owner 3; request setup advances the
serials by one. The outer named node `a` is binding 0. The inner resolver
allocates a separate local candidate for `a` at binding 6, plus the inner
anonymous edge and node at bindings 7/8, term/node ordinal 0/1 of that inner
owner. `find_visible_entity` maps local 6 to outer 0, while both anonymous
bindings map to -1. This is a local candidate joined on identity, not a claim
that `bind_entity` returned the outer index directly. The observed emitter
uses distinct SQL relation aliases for all these sources and explicitly
joins `witnesses.g6_id` to `g0.id`; the inner edge connects `g6` to `g8`.
The outer same-label edge is separately emitted as `g4`. The checker reads
the actual source fragments, endpoints, correlation map, nested SQL and
public rows, and rejects missing or inconsistent observations. Its unit
fixture is synthetic and only tests the checker; it is not the C evidence.

These are temporary owner serials and physical SQL aliases, not generated GQL
identifiers, formal producer scopes, or proof of the complete schedule. The
case does not establish other scopes, all correlation forms, general nested
paths, or the unresolved whole-heading comparability requirements. It adds
no Lean jobs or production source spans and does not change SR22/SR23 from
partial.

`CONTAINER=/opt/homebrew/bin/container python3 -B formal/check_sibling_exists.py`
checks a different, two-sibling graph-pattern case:

```
MATCH (g1:Root)-[:Outer]->() RETURN g1 AS root,
  EXISTS { (g1)-[:Alpha]->() } AS lhs,
  EXISTS { (g1)-[:Beta]->() } AS rhs
```

Each child has an explicit anonymous edge and node. Two same-content root
nodes each have an `Outer` edge and exactly one of `Alpha` or `Beta`. An
independent SQL scan of the seed identities and edge endpoints expects
`(first,true,false),(second,false,true)`; swapping the edge labels changes
that to `(first,false,true),(second,true,false)`. Both APIs, both phases,
and PG18.7/19.0 Bookworm agree, with exactly two rows and no NULL/unknown
identity or Boolean. `gql.flag(source, 'scope_graph')` returns no flags for
each phase. The graph-pattern form is the required 19.4 alternative, not a
direct MATCH block requiring GQ22; written `()`/`[]` do not omit an endpoint.

The checker first builds and runs uninstrumented source, then separately
builds the temporary probe version in a fresh cluster. The actual probe logs
the binding name, parser token and transferred ordinal, candidate allocation,
outer-name map, source fragments, endpoint joins and child SQL for both
siblings. In each, the named `g1` candidate is local index 3 mapping to outer
index 0; anonymous edge/node are local indices 4/5, mapping to no outer name.
The child pattern owner serials are distinct, though both children reuse
indices 3/4/5 and SQL aliases g3/g4/g5 in their separate SQL scopes. The
outer named `g1` is index 0 and SQL alias g0, while the outer anonymous edge
uses the SQL alias g1. Each child SQL joins its candidate back to g0 and
contains its own Alpha or Beta label filter. This observes why the legal
user name is not captured by that physical alias in this case; these aliases
and temporary owner serials are not normative generated identifiers. The
checker also rejects mutations of actual recorded names, scope maps,
correlation joins and labels. It explicitly compares the observed outer
anonymous edge alias with the actual user binding name, and both children's
binding-to-alias maps with each other. Consistent renaming of just the outer
edge, or just one child's edge (including declarations, endpoint joins and
child SQL), must pass the source-wiring checks but fail these witness checks.
The single- and sibling-scope verifiers share trace decoding and guest startup;
the sibling verifier retains separate plain and instrumented builds.
`python3 -B formal/test_sibling_exists.py` tests the scoped rename helper using
the existing single-scope fixture, as well as rejection of wrong, missing,
duplicate and NULL public rows and flags.

The two child plans are observed during one request and their SQL bodies
remain in the outer expression. In `plan_nested_fixed`, each invocation
allocates its own `GqlBindings` and entity array, starting local indices at
the outer count; after emitting the child SQL it frees the inner bindings
and array and returns the SQL string. The probe observes the separate
allocations and emitted SQL, not overlapping lifetimes of the two C binding
arrays. This is not a proof of all caller schedules,
all live scopes or generated-name exclusion lists. No omitted node, repeat,
general nesting, or whole-heading comparability conclusion is inferred.
SR22/SR23 remain partial.

`slot_scopes.c` compiles the actual ORDER cursor and path-array allocator.
It checks 3,072 cursor results (both heading masks, repeated calls and
nonzero initial cursors), plus 192 capacity transitions with existing
entries preserved and new entries zeroed. Lean compares the observations
with `orderNameScan` and the capacity recurrence. `order_name_scan_result`
proves strict cursor progress and exclusion for every successful modeled
scan; `order_name_scan_total` gives a finite numeric fuel bound. These
results are not a proof of C signed-integer bounds, decimal-rendering
injectivity or complete construction of either heading. Disabling either
actual C heading-exclusion predicate makes the Lean comparison fail.

The `private_slots` SQL block combines independent/nested CALLs, repeated
queried-table producers, YIELD/LET renaming, child and parent ORDER,
anonymous endpoints and adjacent/grouped/repeated paths, nested witnesses
and SELECT shadowing. Printable
SQL-looking names (`c1`, `s0`, `si0`, `exists_probe_1`) remain ordinary
public names in the same suffix matrix. This is focused runtime evidence,
not an enumeration of every nest depth or statement rewrite.

### UTF8 source repertoire (§4.7.1 IV001, §§21.2–21.4)

For valid PostgreSQL UTF8 text, `sourceScalar` admits U+0001..D7FF and
U+E000..10FFFF. `repertoire_card` and `repertoire_index` relate these
1,112,063 points bijectively to consecutive indices. `source_coverage`
includes every language character and all other nonzero scalars.
`escaped_zero` shows how a non-verbatim string can contain U+0000
and retain its suffix. `identifier_source` rules out this value in an
accepted identifier. Source membership alone never licenses a token.

`check_sites.py` compares the corrected XML with the 92 fixed ASCII
terminals, including the scalar attribute for space. The C driver checks
ASCII case folding, digits and raw quote exclusions. It runs the extracted
escape decoder for all 65,536 four-digit values with lowercase hex and
all 16,777,216 six-digit values with uppercase hex. It checks consumption
and decoded scalars and compares acceptance intervals with Lean. The
driver substitutes a one-scalar sink for the PostgreSQL server conversion
and supplies the Nd category for two non-ASCII digit tests. It assumes
valid input encoding. Full Unicode category data and PostgreSQL encoding
conversion remain external to this proof.

### Temporal descriptors and observations (§4.16.6)

`TemporalShape` distinguishes five instant types and two duration groups
and connects their fields and nullability to the existing descriptors.
`zoned_program` relates the assignment word stream to the UTC coordinate
obtained by subtracting the session offset from the stored wall fields.
`observed_datetimes` distinguishes same-instant comparison from identity,
which also considers the offset. These are observations of the model.

There is a boundary between UTC rendering in §4.16.6.2 and the §20.8
string-based cast used by §22.10. The latter adds the offset to the
external fields. `cast_wall_boundary` proves that it agrees with adding
the offset to the UTC coordinate only at zero displacement. For example,
a local midnight tagged +05:45 casts back to 05:45 in the current model.
The 72 SQL checks have separate signed-timedelta expectations.

The driver compares seven C type flags, 512 planner dispatches and 256
duration paths with Lean. The dispatch checks cover the DATETIME subset
of the operator matrix and the duration paths use bounded conditional
trees. `movement_preserves` proves day carry, elapsed microseconds and
offset preservation for signed day-time amounts. UTC-SLS, calendar month
movement, host timestamp limits, literal grammars and complete operator
evaluation remain outside these proofs.

### Element IDs, paths and lists (§20.10, §§20.13–17)

`decimal_id_roundtrip` proves that the decimal representation recovers
the original ID. Within a shared registry of unique IDs this identifies
each node or edge. `element_id_scope` gives a collision across graphs
using the same number. Request-wide uniqueness for such graphs is open.

`path_enumeration` and `connected_append` use a supplied snapshot and
edge endpoints. The concatenation model checks endpoint identity before
the size bound and removes one shared node. `matched_elements` derives
the alternating SQL indices from matched hops. The checker examines
both SQL ELEMENTS definitions, graph ID validation and projection, and
512 packed index and null-mask combinations using extracted C loops.
It assumes materialized input fields. It does not run the SQL executor
or prove the host int8 formatter.

The list model uses Cor.1 conditions 2202F for concatenation overflow
and 2202E for an out-of-range TRIM count. The numeric argument is
examined first. Enumeration uses the existing plain-type combination
for value-preserving casts and the empty-type branch. Explicit PATH,
path concatenation and list TRIM are semantic models here. Their
production support and general element conversions remain unverified.

### Session changes (§§7.1–4)

For nullable integers `session_reference_annotation` relates the latest
SET to the supplied request value and the persistent dictionary. The
IF NOT EXISTS guard distinguishes an absent setting from a stored NULL.
A missing reference fails annotation before the guard. After successful
annotation the guard can skip an initializer that would fail. A failed
sequence retains the original settings in the staged model.
`close_then_reopen` proves that a successful CLOSE returns an omitted
result and the next request on that channel starts with fresh settings.

The C checker runs 40,200 numeric offset spellings, the 16 scalar family
pairs and 11 RESET spellings. It compares the recorded edit effects and
features with Lean, including both GS04 and GS08 on parameter-set reset
and GS16 on single-parameter reset. The GS09, GS17 and GS18 checks verify
flag sites only. The probes assume tokenization, an empty default parameter
dictionary and one root schema. They do not execute the JSONB update,
graph resolution or the backend teardown. For §7.2 GR2 the implementation
preserves the graph on unrelated resets. `reset_graph_boundary` identifies
exactly when that agrees with clearing the graph in the remaining cases.

## Minimum conformance checks

`GraphClaims.consistent_iff` checks the graph choices in §24.2 and the
relevant §24.7 dependencies with Cor. 1 applied. In particular,
`GraphClaims.open_only` isolates the GC04 and GG01 path when the automatic
and closed graph choices are absent. `MinimumClaims.check_iff` checks
version agreement and property family coverage against a supplied list of
supported families. The caller supplies the actual claims, the Unicode
versions, and canonical type names. A consistent claim can still describe
an incomplete implementation.

For §12.4 GR 3–4, §17.3 SR 2(d)(ii) and §21.3 SR 23,
`FreshContext.choose_fresh` constructs a witness among the 2^62 different
63-byte ASCII names formed by `z` and 62 choices of `a` or `b`. It assumes
a complete list of fewer than 2^62 canonical collisions. This includes
objects, constructs, session and dynamic parameters, both identifier
forms, previously generated names and reserved spellings.
`FreshContext.capacity` gives sufficient count bounds. It does not derive
them from PostgreSQL OIDs or request byte limits.
`open_name_erasure` proves equality of observable root schemas with and
without the private name for a validated open CREATE after any replacement
drop and without a source graph. `open_private_stays_free` proves that
the name stays absent from the catalog and unavailable to later name
generation. The examples use the name patterns in the regression block
`query_graph_ddl/private_type_targets`. C catalog and normalization
routines are outside the proof.

For the five unconditional restrictions in §14.11, §16.3, §16.7 and §18.9,
`GqlSite.check_iff` relates a source check to a grammar of admissible shapes.
The model uses decoded names and pre-normalization union members. It
represents the special empty list of bindings by an empty list, so the
identifier `NO` stays distinct from the prohibited two-word form.
`permanent_restriction` proves that adding features never makes a prohibited
site acceptable. Extraction of sites from the source remains a parser
obligation.

The §21.2 and §21.3 model checks character counts on decoded names under
a supplied character profile. `representative_check` relates the byte
shortcut and category filters in `labels.h` to the decoded character
limit and allowed categories. ASCII classifications are assumed and
non-ASCII category data are external. `commentControl_iff` proves the
two code point ranges coincide with the nine prohibited controls.
`separatorBreak_replace` proves that replacing any number of recognized
bracketed comments preserves the newline test.
The model also proves correct pairing of hexadecimal
digits, bounds on each byte and preservation of order across a two-part
literal with a newline separator. The model assumes recognized separators
and digits with ordinary spaces already removed. The generated SQL compares
the five restrictions and their positive controls, four name lengths and
15 byte-literal cases with `gql.request`.

For §20.21 GR 6 with GA01 off, `checkedRound_iff` proves the endpoint
guards equivalent to exact range checking before rounding on any binary
grid. `top_residual`, `top_plus_one`, `addExceeds_iff` and
`top_mixed_product` cover the quotient remainder, a one-unit excess,
signed addition and subtraction, and exact factors above one.
`FloatExpr.eval_iff` and `finish_precision` check intermediate rounding
with ties to even at every FLOAT operation. `FloatExpr.no_recovery` rules
out discarding a failed subexpression. The inputs are exact finite values,
the result type of each operation is supplied and the signs of zero are
identified. The C conversion routines and hardware FMA are outside the proof.
The 24 arithmetic cases compare binary64 bytes or SQLSTATE through
`gql.request`. Together with the 29 syntax checks they are part of the
5,142 SQL blocks and 5,157 comparisons checked by `check_sql.py`.
The corpus includes 219 quoted literal checks, 15 binding table checks,
226 sort and page checks, 120 execution context checks, 121 exact
arithmetic checks, 183 checks of comparison and distinctness, 110 working
table checks, 80 program and predicate checks, 74 join and projection
checks, 57 data model checks, 138 union checks, 234 octet string checks,
76 numeric literal and arithmetic checks, 110 parameter, binding,
property and conditional checks, 165 checks of graph references, DROP,
ordering, joins and collation, 178 checks of normalization, references
and field order, 59 session and transaction checks, 56 checks of
private identifiers, 66 checks of single-edge matches, nullable keys and
row multiplicities, 58 checks of field transfer, filtering and child
contexts, 84 checks of closed record operations, 76 checks of variable
initialization and inline calls, 86 checks of correlated calls, 242 checks
of numeric candidate selection and operand evaluation, and 26 integer
storage checks.
For approximate literals in a request, `literal_range` checks the
unrounded magnitude against the finite upper bound (§21.2 SR20).
Both signs of the first integer beyond the binary64 maximum and of
`1e309` produce `42000` during request validation (§4.7.3 L1.4(e)).
A quotient outside the arithmetic range still produces `22003`.
A divisor rounded to zero produces `22012`. The exact mantissa model
computes the coefficient and scale. It does not enforce the engine's
exact literal limits (§21.2 SR18).
The octet checks cover slicing and explicit casts, including 18 diagnostic
sequences for casts. For both LEFT and RIGHT, the bare NULL length has a
nonnumeric default type under ID085 and triggers `42000`. A length of
`CAST(NULL AS INT)` reaches the slice operation and returns NULL.
General descriptor propagation remains unverified. The dynamic
dispatch proofs assume a complete static type table and a checked order
on candidates. They do not verify the C construction of these inputs.
The catalog model assumes fresh graph
identities. Property membership uses already validated tags. The join proofs take the field comparison and type combination
operations as inputs. They cover multiplicity, column types and projection
of a fixed traversal order. These include EXISTS,
rejected mixed catalog operations and host rollback. The working table
checks cover projections, grouping and publication
given a graph pattern result and supplied expression values. The
identity model separates equality with unknown components from total
distinctness. The SQL checks include static rejection and nested nulls.
They do not observe every carrier distinction in the identity model.
The exact arithmetic model checks the 131,072 integral digit budget at
each operation and preserves the full product scale (§20.21 SR1 and GR5).
Only the final SQL numeric output caps the scale at 16,383.
`decimal_publication_loss` proves that an in-range result fails this
conversion exactly when it would lose a nonzero digit. For example,
the product of two `1e-8192` exact parameters can be multiplied by NULL
or divided by zero before output, yielding NULL or `22012` respectively.
Returning that product directly as numeric raises `22003`.
The model also covers quotient rounding, integer promotion and the first
error within a chosen evaluation scope. It assumes the scope, input
descriptors and sufficient intermediate storage and descriptor capacity.
The parser and PostgreSQL's numeric implementation remain unverified.
The context model distinguishes missing declarations from an explicit
empty type, follows chains of unary productions, and reuses the result
of an occurrence within one context. Its inputs include the classification
of each production and occurrence identifiers. SQL checks visible behavior
across rows, groups, empty inputs and errors. It cannot establish the
actual number of evaluations inside a PostgreSQL plan.
The lexer proof relates a deterministic decoder to a relation over character
lists with a supplied character policy. The table proofs preserve row
membership and order under projection and distinguish a snapshot copy
from its source by a fresh history index. SQL can check the resulting
fields and multiplicities but cannot observe these model indices.
The ordering proofs take evaluated keys as inputs. They cover integer,
Boolean and UCS_BASIC character order, null placement, lexicographic ties
and preservation of a table's header. Paging slices the ordered rows
by offset and then by limit. It does not impose a particular peer order.
The 1,323 exact average cases compare the final division in
`gql._avg_exact` with `divideAtScale` for seven scales, nine positive
divisors and 21 signed inputs per divisor. The proof assumes the total
is already expressed in units of the selected scale and the count is
positive. `average_numeric_rounds_nearest` connects the signed correction
from `gql_average_correction` to the nearest target coefficient and proves
the residue fits in int64. It assumes PostgreSQL supplies two exact
truncated quotients, exact arithmetic and an exact decimal shift. The
aggregate's input selection and accumulation are outside this proof.

## Boolean and character descriptors

The model normalizes BOOL and BOOLEAN to BOOLEAN. All character
types use STRING and a separate interval. The endpoints for CHAR
default to 1 and 1. Bare STRING and VARCHAR use 0 and 131072.
`plain_least` and `plain_null_join` treat static combinations, and
`char_store_length` and `char_store_loss` describe the effect of space
padding and the rejection of significant suffixes. Character ordering
works on decoded scalar sequences. UTF-8 decoding, the PostgreSQL
collation backend and normalization are outside these proofs.
The C comparison adds 16 descriptor rows and 64 ordered join rows.

## Numeric descriptors

The model separates FLOAT precision and exponent scale (23,7 or 52,10)
from the 24 or 53 bits used in significand rounding. The descriptor
probe compares 16 concrete forms with and without nullability.
For a general exact type at scale s, the precision is 131072 + s.
The join proof rescales both inputs to their maximum scale and preserves
their values and the integer digit bound. `general_explicit` and
`general_assignment` connect the explicit declaration and assignment
conditions. `wide_decimal_match` assumes a canonical integral digit
count from PostgreSQL. The SQL inventory checker also derives 142
exact assignment cases using rational arithmetic and checks the
packed inputs, target vectors and expected outputs. These proofs assume resolved
types and do not cover the entire C parser, variable-scale declarations
or the one-argument FLOAT(53) compatibility extension.

## Names and token boundaries

The §21 models cover regular and extended names, escaping a decoded
identifier, separating adjacent tokens, and binary search in sorted
XID ranges and reserved words. Unicode classification and case mapping
are inputs. The checker validates the ordering assumptions of the two
versioned range tables and the 263-word lookup table. The 150 lexical
SQL comparisons exercise the parser on both server versions. They do
not establish equivalence of every parser context or Unicode operation.

## Host transaction diagnostics

The [libpq adapter](../src/pggql_client.h) preserves the raw host status
and adds a GQL condition for a rejected commit, a lost reply, a serialization
failure during a request or an access violation. `clientDecision_correct` links the decision number to the status
under all 64 combinations of the input observations. The comparison probe
includes those 64 rows in addition to the 11,168 type rows. See the
[WP contract](frama-c/README.md#client-diagnostics) and the
[client usage notes](../docs/client_status_ja.md).

## Request scope and catalog results

The §4.7–4.9 fragment starts with a one-row, zero-column table and an
empty record. `root_publication` checks the final outcome and pop.
`scoped_evaluation` distinguishes an amended child from an operand
evaluation that takes a full copy of its parent. `unwind_nested` proves
that an arbitrary list of local updates leaves the suspended frames intact.
`dynamic_overlay` covers request parameter shadowing.
`Diagnostic.primary_max` establishes priority for the modeled conditions.
Failures discard partial results (Cor.1 UA003). Validation results and
transaction snapshots are inputs.

For §12.1 SR 2–4 and GR 1–2, `catalog_types` and `catalog_preserves`
separate header preservation from working record and table preservation.
`catalog_type_and_outcome` relates the empty declared type to an omitted
result on successful execution. `omitted_vs_empty` distinguishes that
case from an empty table or failure. `catalog_rollback` covers a failing
suffix after any successful prefix. Only integer fields and validated
open graph creation and deletion at the root are modeled.

The 24 execution comparisons observe nested results, shadowing, catalog
effects, transaction rollback and rejection of a SQL row descriptor for
an omitted result. Internal stack frames and static working types are
not directly observable. Save the psql stderr stream and check all
19 diagnostic sequences separately, including warning versus no data.
Use a fresh database with the extension installed on the server.

```sh
out=$(mktemp -d)
lake env lean --run PggqlFormalTests.lean > "$out/lean.sql"
psql -X -q -v ON_ERROR_STOP=1 -f "$out/lean.sql" 2> "$out/pg.log"
python3 check_sql.py "$out/lean.sql" --log "$out/pg.log"
```

Without `--log` the checker only inspects the generated SQL.

## Reproduce the checks

With [elan](https://github.com/leanprover/elan) installed, run `make test-formal`
from the repository root (or `lake build --wfail` from this directory).
The Make target also runs `audit.py` and `check_proofs.py` to check the
axiom dependencies and two deliberate mutations. See the
[PDD Kit evaluation](../docs/pdd_kit_ja.md) for the optional second
toolchain and the audit helper. Replay each module with `lake env leanchecker --fresh PggqlFormal` and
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

The fixed COUNT proofs connect `gql_count_product` and `gql_count_prefix`
to exact natural-number arithmetic capped at 2^63. They preserve
multiplicity in fixed chain stages and bounded hop lists, including the
zero-hop path. A zero degree clears any saturated prefix with no
continuation. The final reduction preserves values through INT64_MAX
and treats 2^63 as the overflow sentinel. The model takes the
admissible edge occurrences and path bounds as inputs.

`reduce_fixed_contributions_spec` identifies the first term that takes
the int128 accumulation above INT64_MAX. `publish_fixed_reduction` relates
the complete result to the exact sum of the original contributions. The
result range error precedes the one-row output check. The C comparison
executes the production star and chain addition, range check and final
row-bound statements on supplied contributions.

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
envelope used by `double_endpoints`. Exact decimal inputs round directly to the
target binary format after a range check on the original magnitude.
This includes ties at half the least subnormal.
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

Twenty-two additional rows compare the names returned by `gql_type_base`
with Lean's `TypeFamily.declared` and `ObjectBase.declared`. They cover the
20 static tags, the internal NULL tag and ANY, including the four object
names associated with reference value families.

The 144 closed structural comparisons exercise `type_key` in canonical
mode on records containing a material Boolean field and a bounded Boolean
list. The fixtures vary positive length bounds, leaf nullability and
authored field order, including the largest supported signed length
bound. Lean characterizes equality of the resulting value sets in this
fragment. The observations concern canonical keys. Assignment candidate
and site compatibility checks have separate contracts.

For the same positive-bounded closed types, the directed inclusion
criterion follows from two membership probes: a Boolean list one element
longer than the target bound, and a list containing a single NULL.
`--subtype-probe` emits the 32 expected membership pairs for the public
`IS TYPED` cases in `query_type_resolution`. The cases exercise normal
record and list literals with Boolean and NULL leaves.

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
| [CBMC](cbmc/README.md) | Check both directions of the adjacency varint codec, arithmetic, and memory accesses in a bounded harness. |
| [Frama-C WP/ACSL](frama-c/README.md) | Prove local contracts for adjacency varints, property map boundaries and ordering, record tags, scalar codecs, and typed NULL frames. |

These checks run separately from `make test-formal`. The differential cases
show agreement only for the tested inputs, not general Lean-to-engine equivalence.

### SELECT normalization and planner checks

The §14.12 model uses canonical names after star expansion. It separates
a bare result alias from the free names of a grouped compound key and
proves that the latter satisfy the RETURN scope check for query-free
terms. An injective renaming to the grouping identifiers in Cor.1 SR12
preserves partition sizes. For comparable nullable integer rows, the
last DISTINCT has multiplicity one exactly for projected survivors of
the HAVING test. This assumes that the complete first tuple determines
both the predicate and the final items. It does not justify dropping
the first DISTINCT, which may perform additional domain checks.

The site checker compiles eight planner functions from `plan.c` with
`select_chain.c`. It compares 128 Boolean combinations for the first
DISTINCT decision, 12 early or late name decisions and 96 grouped
sort keys. Leaf name resolution, free references, expression flags and
the planner's list and error interfaces are supplied by the harness.
These combinations include synthetic flags. They do not establish the
parser's classification, alias-extension behavior or SQL emission.

The checker also reads the three-node fixture and one grouped
`ORDER BY k` assertion in `test/sql/query_select_distinct.sql`. It
models each node as a singleton group using its unique integer field,
computes the last projection from the retained node and checks sorted
keys against the SQL expectation. Server execution belongs to the
regression suite. Correlation, error and warning traces, and pagination
remain outside this bag argument.

### Working table types

The §4.8.1 model checks the table heading against a resolved working
record. A successful construction gives disjoint top-level field names.
For nullable integer payloads, validity then reduces to membership of
each row in the closed type (§4.13.3). Filtering columns commutes with
rebuilding the descriptor, including the distinction between no
preference and an explicitly empty one. The §3.9 subtyping argument
uses singleton witnesses and a supplied field membership relation.
A typed empty result retains its heading and contains no unit row.

The site checker extracts 21 production functions for construction,
amendment, lookup, filtering and publication with a bounded allocator and list
implementation in binding_chain.c. It compares 1,760 combinations of
fixed and incoming names, removals, preferences and ordering against
Lean. Of these, 896 fail on duplicates or overlaps. For the remaining
864 the checker also observes the original heading after removal,
field identity and effective order. It tests 512 publication layouts,
including pointer-distinct copies, and nine record-width decisions
around IL015. The width probes use counts, without allocating wide
rows. Nested field types are opaque. This check does not derive
expression types, verify row materialization or establish that every
planner path supplies the right intermediate heading.

### Closed record amendments and lookup

For §4.15.4 D16–17, `closed_update_exact` proves that merging two
canonical field lists gives precisely the canonical form of the
abstract amendment. Each input must have unique names. Input order
is arbitrary and payloads can be any type. `merge_ordered` proves
strict ordering, and `merged_width` relates the limit applied at
each append to the final number of distinct fields.

`field_probe_correct` proves binary search equivalent to linear
lookup on a strictly ordered list. Its half-open interval must contain
every match, a condition satisfied by the initial whole list.
`updated_probe` characterizes a hit on the merged list by its origin.
The incoming payload survives even if the original name was present.
For rows of nullable integers, `updated_value_typed` relates every
resulting value to its retrieved type using the supplied acceptance
relation for both input rows.

The checker runs the extracted `gql_amend_record_type` and
`gql_closed_field_type` bodies on 1,024 amendments and 8,192 probes.
Each input can use any subset of four names, including a prefix pair
and multibyte UTF-8. The driver checks field identity and compares
payload order, nullability, hits and misses with Lean. These are
bounded C observations. The general proofs model recursive suffixes
and natural indices, assuming successful allocation and agreement of
name comparison with Lean string order.

### Correlated EXISTS

After the planner has selected a supported child and validated its
boundary, a cached fixed record can be reused at a matching index.
The Lean model proves that this agrees with fresh construction across
arbitrary sequences of reads under one stable descriptor function.
It handles a nested predicate by clearing the cache on entry and
restoring the previous cache on exit. Two predicates at the same
boundary can require different records. The field model removes all
overlaps before it adds the referenced candidate fields, including
NULLs. For successful pattern evaluation, the EXISTS witness theorem
relates this visible record to a nonempty projected table.

The site checker extracts the cache transition in init_exists_types,
the scope around resolve_predicate_internal and the child record
binding functions. It compares 192 six-read traces, including the
number of actual rebuilds, and 16 valid or malformed inputs. The
harness supplies the linear prefix, candidate descriptor, disjoint
field amendment and allocation. It does not check the eligibility
guard, branch-specific expression types or error unwinding.

For 512 three-level combinations the driver also checks standalone
path and subpath ownership, prefix visibility and an intervening
column that blocks a more distant declaration. It supplies the
visibility boundary and column membership. Full MATCH clause
resolution is outside this test. The §16.9 degree and declared-type
requirements are separate Lean checks on resolved inputs.

### Node property implications

For strictly increasing names, the §4.13.2.7 and §18.1 scan computes the
first failed requirement or the number of required fields on success.
The model proves this by comparison with lookup on the entire candidate
record. It derives the common-position ordering used by the forward
cursor and does not assume a first mismatch oracle. The Frama-C contracts
still need a separate link to canonical C lists, key positions and the
recursive comparator.

The §22.17 model distinguishes strict singleton combination from the
GG26 branch in Cor.1. In the Boolean case the existing plain type
combiner proves the exact outer-nullability rule. For arbitrary types
the correspondence assumes that combination preserves equal material
descriptors with the joined nullability and rejects other pairs.
Allowing a material property for a nullable requirement is consequently
not evidence for strict singleton combination. Normalization, the
supported type set and distinct node keys remain inputs.

For §18.1 SR14–16, `check_edge_pairs_iff` proves that checking both
directions against earlier declarations enforces the implications for
every ordered pair of edges. This includes repeated endpoints and
distinguishes an empty key from an omitted one. The proof assumes
resolved endpoints, keys contained in the label sets and increasing
property names. The unique labels inferred by GG22 cannot trigger an
implication from another declaration or match its declared key.
`scan_inferred_key` therefore permits the local check to skip inference.

The normal forms in §§18.1–18.3 erase declaration keys from node and
edge shapes. They retain endpoint order on directed edges and compare
endpoint sets on undirected edges. The proofs assume a strict total
comparison of normalized node shapes. Graph normal forms are sets of
normalized types, so order and duplicate occurrences do not matter.
Equivalence with C sorting and deduplication remains open.

The site checker uses the production recursive comparator for 100
descriptor pairs, including Boolean, date and bounded Boolean lists with
different nested nullability. Other family comparisons abort. These
synthetic descriptors exercise the comparator independently of parser
admission. The checker also compares 15,625 pairs of three-name records
on every prefix of the requirements and checks 2,560 node implications.
It records backward visits and repeated reads beyond a search followed
by a single type fetch as failures. The node tests include synthetic label
combinations and exercise only the local implication check.

The checker also compares 512 endpoint lookups, 1,600 shape checks
and 128 normalizations of endpoint order. Another 12,288 checks
compare `edge_admits` with `PropertyEdge.scanPair` for three pairs of
node shapes, all endpoint combinations and directions, and eight
local edge shapes. These include synthetic multi-label edges outside
the parser's single-label profile. A further 8,192 decisions compare
`StoredEdge.scan` with the same C function, mixing the SQL extension's
unrestricted endpoints first with a resolved empty record and then with
a labeled node that has a property. A missing record refines another
unrestricted endpoint but never a resolved one, even an empty one.
With two resolved endpoints `resolved_edge_scan` recovers the original
`PropertyEdge.scanPair` decision.

Each of the 20,480 edge checks also repeats the C decision with a
separately allocated copy of the second property record, including its
field names and leaf types. Both decisions must agree before emitting
the result for Lean. A separate check forces the equal-key branch on
125 self comparisons and all 15,625 pairs of independent records. Each
of three fields can be absent or have one of four scalar types. Equality
of the two fixture codes gives the expected result.

For a graph type body with resolved endpoints, `declared_edges_effective`
proves that checking the stored keys suffices for the obligations of
§18.1 SR14–16 after §18.3 SR10 inference. Each declaration is excluded
from its own inference by position, so another occurrence with the same
labels remains visible. Both keys may be inferred at once. The proof
assumes canonical labels, normalized property types, sorted unique fields
and valid declared keys. The SQL extension's separate restrictions on
declarations that share a label are outside the paired comparison.

### Static feature reports

The flagger obligation in §24.5.1 applies when an implementation provides
optional features or additional facilities. The proofs for §§24.5.3
and 24.6 start with the calls made during successful static analysis.
They cover the report, including implementation-defined features under
IA012. They cannot establish that the parser recognizes every extension
or that it accepts and rejects all the right programs.

`static_flags_exact` characterizes the reported (ID, character position)
pairs by their originating signals. It assumes that the host supplies
UTF-8 with a valid character prefix at each supplied byte offset.
Checkpoints may bisect a character. `flag_report_counts` proves the
multiplicity for every registered alias and standard ID outside the
reserved namespaces. Every ordinary call contributes one row. Among
matching unique calls, only the first contributes, and only if no
ordinary call has already reported that same pair. The session option
changes the displayed vendor IDs without changing the positions or
multiplicities. A missing vendor alias is an error when the option is on.

The site checker extracts six C functions and the final publication
loop from `pg_gql_flag`. It compares 152 positions, including both sides
of the 4,096-byte threshold, and 1,030 reports against Lean. For each
display mode it covers all 512 triples of two feature names, two source
positions and two collection policies, then the empty trace, the full
vendor registry and an unknown vendor alias. The C driver replaces
PostgreSQL storage, allocation, the error target and the short-input
character counter. It assumes UTF-8 and does not parse the test strings.

### Declaring fields and properties

The local checks for §§18.5–18.7 and 18.10 use canonical identifiers
and already parsed types. `field_descriptors_iff` proves that checking
adjacent names after sorting rejects exactly the lists with duplicate
names. `property_descriptors_iff` connects the property owner scan to
that sorted check, including support and previous declarations for the
same element. A different element may reuse a name. A successful
`closedProbe` recovers the declared material type and the inverse of
the NOT NULL bit. `registered_material_witness` uses the host promise
that each registered material type has an inhabitant.

The site check compares the 30 property spellings and SQL carriers,
85 record declarations and 340 property declarations. It extracts
the field parser loop, `parse_property_types`, comparators and
descriptor constructors and includes the C property registry. Inputs
cover zero to three declarations over four names, including distinct
buffers for equal names, and exercise both same-owner and different-owner
histories, unsupported types and mixed nullability. The driver supplies
tokenized names, scalar type payloads, PostgreSQL containers, memory
and error handling. The checks exclude lexical resolution, width limits,
nested type parsing, optional feature gates, and cross-element type
compatibility. The SQL registry describes the executable profile only.

### Evaluating an EXISTS result

The §4.8.2 model separates an amended child with a unit table from a
result evaluation that inherits both working sites. `amended_capture`
connects name lookup, including a stored NULL, to a private argument
array. The occurrence number and captured values have distinct slots.
`probe_restore_parent` covers normal return, a rejected pop and a
nonlocal failure. `probe_run_success` and `probe_first_failure` give
the ordered seeds and published warnings for initial page batches.
A false seed still reaches the next page. An exception stops the loop.

The checker compiles the actual `gql_run_exists_values`, the initial
page loop, argument indexing and request frame operations. It compares
504 signed layouts, 70 private argument arrays, 162 child evaluations
and 128 three-page scripts. The driver replaces PostgreSQL error macros
with setjmp and longjmp and supplies memory, SPI results and batched
probe responses. It checks fresh and cached plans, saved parent identity,
plan and outcome inheritance, warning propagation and cleanup after
an error. The full record and table are logical values. The driver
observes captured fields and dispatch state. It assumes well-formed
capture arrays, an active dispatch and fresh storage. The proofs concern
the calls reached within this loop. They do not show that every generated
SQL plan invokes each expression the required number of times.

### Exact property signs

For the dynamic exact property path in §4.14.4.2, the candidate
array lists BIGINT first. `width_scan` and `width_ext` prove that
comparing eligible signed widths finds a minimum regardless of
enumeration order or repeats. `signed_width_priority` relates the
comparison to §22.20 for supported widths. `exact_scan_choice`
connects the SQL profile's two widths and decimal fallback to
`exactChoice`. For an already validated exact numeric operand,
`sign_exact_refines` connects the implementation's sign branches
to `signedSlot`. The only 22003 cases in this path are negating
a repaired value at the minimum of its chosen integer type.
Successful repairs to integer use scale zero. Unrepaired exact
values retain their scale, including trailing zeroes.

The site checker extracts the production comparison path,
`exact_numeric_candidate`, `negate_integer` and `apply_property_sign`.
It checks 720 cases covering both signs, both repair modes, the
signed boundaries and zero at scales 0, 1, 4 and 18, including
fractional neighbours. It compares candidate, frame reuse or
storage tag, signed coefficient, scale and overflow code and type.
The C driver represents the test coefficients with a signed 128-bit
integer. It substitutes PostgreSQL numeric primitives, frame storage
and error delivery. The proof assumes that minimum scale zero means
integrality and that checked integer conversion reports range loss.
It does not validate those library routines, repair eligibility in
the caller, approximate numbers or the order of all SQL casts.

### Finite pair ranks and §22.20

`pairOrientation` uses the sign from the later canonical input position
to orient each pair. `compactCanonicalRuns_find` proves that the first
representative for every key survives. Sorted inputs yield strictly
ascending output keys, and key-local pair-order requirements survive
compaction. `canonicalIds_first_scan` connects the scan to the rank model.
The native oracle compares the representative positions and pair-order
flag on 1,365 sorted and unsorted input sequences, each with both initial
flag values, for 2,730 checks. The buffer model identifies every slot
after each step. Skipping leaves all slots unchanged, and retaining writes
exactly the slot at the old prefix length. The first unread and last
retained cells supply the two observed keys. The scan exposes the same
retained prefix as the list model and preserves the original capacity.
The native bridge compares the discarded slots as well as the prefix.

`pairRank_orientation` proves that the accumulated
rank equals the incoming degree of every deduplicated position, including
the canonical earlier-first branch on zero. `rank_exists_iff_triangle_free`
gives the exact success condition for that finite relation. A successful
layout preserves each pair and is unique. A rank collision yields the
three directed edges checked by the diagnostic. `triangle_rank_counterexample`
instantiates the existing conflicting-record and node constraints.

Distinct nonzero opposite signs let the proof identify the effective
edges with the strict raw comparator edges. The zero-sign example gives
an effective cycle without a raw strict cycle. Across two successfully
placed subsets, `canonical_rank_pair_stability` derives the same relative
order from one stable structural key and a comparison that depends only
on the two descriptors. Equal input sets and reapplication give the same
result. The executable comparison of normalized descriptors and the
satisfaction of all ISO precedence constraints remain separate premises.

For the closed, material default BOOLEAN, regular INT, FLOAT and STRING
representatives, the four canonical family keys give a deterministic
restriction of the fixed order across all subsets. INT precedes FLOAT
as required by SR 5 h i. This scope uses one representative of each
default family and assumes the canonical key identifies normalized
equal types.

### Fixed constructor reference tests (§20.12)

A fixed record or list supplies each leaf's name or ordinal path and
slot. Scalar leaves also supply their producing family. A resolved NODE
or EDGE leaf supplies its producer graph and kind even when the value
crosses NEXT as a JSON number. `projected_layout_roundtrip` proves recovery
for arbitrary lists of planned leaf paths. A constrained reference test
uses an explicit callback on the producer graph, kind and element key.

Equal JSON payloads can come from FLOAT and INT, DATE and STRING, or
a reference and a number. Even two references with the same displayed
number can have distinct graphs or kinds. `projected_json_cannot_recover`
proves that the payload alone cannot recover the original tag in these
cases. Heterogeneous leaves retain their runtime tag or scalar frame.
The element tag supplies the kind while the caller also supplies a
resolved graph context. The fixed projection gate rejects an open leaf
without a fixed reference binding.

`check_projected_refs.py` extracts the fixed-leaf admission gate, the
recursive path emitter, the scalar JSON classification fragment and leaf
dispatch from `plan.c`. It compares 1,728 combinations of leaf metadata,
two nested layouts and 1,080 scalar, reference and runtime-tag dispatches.
The C fixture supplies resolved bindings and records calls to element
membership. The existing `query_type_flow/projected_references` SQL
regression exercises the full generated query, including a graph change.
The model treats graph lookup, liveness, labels, property constraints,
edge endpoints and row visibility as separate obligations.

### Temporal tags in fixed NEXT projections

Each fixed constructor with a closed temporal choice can store scalar
frames in one bank and selected family tags in a second bank. Both banks
use the same leaf order. `fixed_projection_payload_tag` covers every
valid index. `fixed_projection_slice` covers every valid contiguous
range, so a nested projection retains the tags at its rebased positions.
`fixed_projection_date_string_choice` gives the result for both selected
branches when the date's display string coincides with the string arm.
A NULL payload uses the target's nullability before testing either bank.

The projected-reference checker compares the emitted predicate for
216 direct tag dispatches and 216 framed tag dispatches, including a
null leaf, a scalar membership pass or fail, and several temporal tags.
PostgreSQL regression tests cover both selected alternatives, NULL,
field slicing across NEXT, visible JSON, node constraints and edge
endpoint direction. The model takes an already selected tag, validated
fixed layout, and scalar membership as inputs. SQL expression binding,
temporal conversion, optional or variable-width layouts and assignment
are outside these proofs.

### Assignment of projected temporal leaves

A fixed constructor sends one runtime family tag for each heterogeneous
temporal leaf. At a present leaf, `projected_assignment_runtime_date`
and `projected_assignment_runtime_string` characterize both branches of
a DATE and STRING choice, including rejection despite equal display
spelling. The model checks NULL separately and preserves the prior tag
for an unconstrained destination. Scalar conversion is handled by the
existing frame converter once the family is eligible.

The assignment tree returns a converted frame for scalar conversions.
A reference or a temporal value assigned to the same family can reuse
the original frame at a positive target tag. The payload theorems
characterize this fallback, removal and precedence of a converted
frame. PostgreSQL regression exercises this path for constraint-checked
node references, selected DATE and STRING, NULL, and a zoned datetime
that keeps its displacement. The local Lean model assumes a decoded,
present slot and an already selected target family.

### §22.10 candidate exclusion and conversion errors

`AssignPlan.checkedScan` models an active, decoded constructor site. It checks
later fields for incompatible dynamic families after a conversion failure or a
discarded non-null suffix. The theorems establish exclusion for arbitrary
product and alternative trees, preservation of slots during check-only passes,
and independence of the reported error from partial writes. Dropping an
excluded first target preserves the observed result. When all targets fail,
an eligible first target supplies the error. The older `AssignPlan.scan`
and `result` still describe successful outputs. Their error codes can differ
when a later field excludes an earlier failing target.

`check_sites.py` extracts the flat loop from `pg_gql_assign_components` and
the recursive `assign_site` with `assignment_word`. It compares 2,048 flat
statuses and 5,184 nested status and tag tuples to Lean, including nulls,
truncation, a nested choice, and check-only calls. The C fixture uses synthetic
scalar outcomes and local error identifiers. The flat comparison covers
status only, allowing differing retained widths. This finite comparison does
not verify PostgreSQL array decoding, scalar conversion, or malformed inputs.

The ordered assignment proof in `ordered_assignment_observation` takes
the candidate order as an input. Across arbitrary nonempty candidate lists,
pggql publishes the first successful conversion. When every trial fails,
the first type-compatible candidate supplies the diagnostic. If every
candidate is incompatible, the result is `22G03`. This proof leaves
candidate generation, §22.20 ordering, and individual conversions at the
model boundary. The first-success policy fixes the order of pggql's
selection among the successful candidates permitted by GR4(b)(i)(3).

After a conversion failure, compatibility checks on the remaining slice
preserve its contents. A later incompatible child still excludes the
candidate, while a compatible child preserves the candidate's first
conversion diagnostic. This follows from
`AssignPlan.check_after_failure` and
`AssignPlan.remaining_status_after_failure`.

The ordered C comparison compiles the recursive coordinator and the three
retry helpers from `assignment_retry.h`. It executes 32,768 supplied orders
of five three-field candidates in both conversion and check-only mode.
The test measures status and tags, checks the selected converted frames,
and verifies that whole-site check-only passes preserve tags, values,
and absence flags. Scalar conversions use deterministic test callbacks.
The flat coordinator uses a scratch array and can assign to it while
checking compatibility in an already failed candidate. Its public result
is taken from the selected successful candidate.

### §20.8 Boolean and character CAST

For GR 4 j iii and q, `CharBand.castText` and `readBooleanText` count Unicode
characters and use U+0020 for IV023. A silent character cast preserves a
subsequent Boolean conversion, even for UNKNOWN and invalid inputs. A warning
occurs exactly where an assignment would reject the discarded suffix. GR 4 j
v 2 C names the source value for the in-range case. The model uses the
rendered string Y for that case, consistent with a character target. A
Boolean too wide for its target raises 22001. The request operand checks
that disallow crossing these families return 22G03.

`check_sites.py` compares 2,148 Boolean and 1,260 character results against
the relevant blocks extracted from `convert_property` and
`eval_character_cast`, together with the production length and suffix
helpers. It checks all ASCII case variants of TRUE, FALSE and UNKNOWN,
selected invalid forms, request gates, warning recording, and UTF-8 output
bytes for every target band up to seven characters on the sample inputs.
The C fixture supplies decoded scalar values, local diagnostics, ASCII
comparison, and character indexing on valid, NUL-free UTF-8. This does
not test PostgreSQL input decoding, planner dispatch or warning delivery
to a client.

### §14.2 cross-input comparability

`DistinctDomain.setCheck_iff` proves that scanning a position for one
common non-null domain only when both inputs contribute a value there
accepts exactly the compatible cross-input pairs. A missing value never
forces two values on its own side to agree. For arbitrary rows of aligned
columns, `SetRow.validateSet_failure` characterizes 22G04 by a witness row
from each side and a shared leaf position. Scalar columns have one
position. Structured columns use the ordinal in a shared flattened layout.
`SetOperator.checkedCount` places this test before the duplicate count, even
for empty intersections. UNION ALL bypasses it. Counts for a duplicate
class are inputs to the model.

`check_sites.py` compiles the SQL emitter with synthetic column metadata
and checks four generated SQL shapes against an independent template. It
compares 1,296 tag sequences against Lean using the C property classifier,
compatibility predicate, and transition. The C fixture models the SQL
non-null filter on two rows per input. This test does not run a SQL engine
or prove layout construction, name alignment, or duplicate classification.

### §22.10 repeated bounded list assignments

`storeSteps_simulation` relates a logical list to a fixed-width sequence of
tagged slots through any number of selected destinations. Each stage
consumes the preceding converted values. A zero tag stays absent even if
a subsequent bound is larger. A retained NULL occupies its slot and can
fail the next non-null constraint. The proof uses `AssignPlan.checkedScan`
and covers truncation, dynamic family mismatch, conversion errors, and
first-failure propagation between stages. A material conversion is an
arbitrary function returning a material value or error. Selection of the
target and whole-list NULL handling occur outside this model.

`check_sites.py` compares 4,096 three-stage outcomes against the production
`assign_site`, list bound and character adjustment helpers on three slots.
The fixture supplies scalar payloads and builds programs for a selected
character destination. A separate check extracts `emit_prior_stores`, the
leaf tag and NULL guards, and `emit_site_null`. It checks four depths with four layouts each
for stage order, previous tags, and the distinction between frame and native
inputs. These fragments use synthetic metadata and a partial child emitter.
This check does not execute SQL or model native temporal and reference
conversion.

### Missing outgoing declarations (§4.8.1 D5–10)

`ExitGap` records three independent omissions. Its clause numbers identify
the mask uniquely. A present empty type still selects D9. An unreviewed
claim and an explicit omission cannot establish an inheritance edge.
`exitBarrier_walk` shows which output wins on an arbitrary descriptor path.
The first non-unary production or explicit output from the outside blocks
all three slots, including missing fields, along with the order and
preference payload. The leaf may depend on separately overridden inputs.
The C pointer convention cannot encode an explicit all-absent declaration.

`check_sites.py` compares 4,096 two-step cases with `gql_default_output`
and `gql_omitted_type` over synthetic descriptors. The observations include
owner, missing slots and empty-result status. A nullable null descriptor
represents a present nonempty type for this comparison. For each reviewed
output edge the XML production and the absence mask in `site-defaults.csv`
also determine a Lean clause check. The mask is supplied by review. These
checks cannot establish that a SQL path produces that mask at runtime.

### Signed LIST slots (§22.10)

`FrameSlot` extends `PriorSlot` to negative presence markers. The first
negative slot marks a NULL LIST, while zero terminates a present LIST
and a positive tag can carry a NULL element. `frameSteps_simulation`
proves correspondence with logical LIST stores for any sequence of
selected stages and any material conversion callback. Dropping a suffix
can turn later negative slots into zeros. The first slot survives because
the bound is positive. The LIST-level NOT NULL check is independent of
element nullability. `frameSteps_width` proves fixed width on success.

`store_chain.c` invokes the production assignment interpreter on 5,632
two-stage trials. At width three there are 85 present lists and three
possible negative prefixes. Each stage varies the bound, element type
and LIST constraint. The fixture builds the integer programs locally and
supplies the character conversion callback. Lean compares every resulting
slot and error. Separate checks compile `emit_slot_tags` and `emit_slot_slice`
and compare 75 SQL fragments for widths one through five, both values
of `frame_slot_tags`, and every nonempty contiguous child range. Field
boundaries come from the compiled constructor traversal below. Producer
layout selection, executable SQL, native storage and candidate
selection need separate checks.

### Projection of a tagged field (§14.11, §22.10)

`slotPacket_slice` proves that a contiguous field in the value array
pairs with the same interval in the tag array. `slotPacket_nested`
composes two such slices. `slotProjection_negative` and
`slotProjection_present` give the terminal LIST behavior, including
NULL versus an empty LIST versus NULL elements. A tagged projection
keeps a missing child inside its parent. `slotProjection_stored`
connects this case to arbitrary successful sequences of LIST stores.

After building Lean, run the following in `formal/` for each disposable
test database where the extension is installed or can be created.

```sh
python3 check_slot_slices.py --sql /tmp/slices.sql
psql -XAtq -v ON_ERROR_STOP=1 -f /tmp/slices.sql > /tmp/slices.log
python3 check_slot_slices.py /tmp/slices.log
```

The driver runs 862 trials. It compiles the production `emit_slot_tags`
and `emit_slot_slice` with the same fixture used by `check_sites.py`.
After checking the SQL fragments against the expected templates, the
driver places the C output into queries with input arrays from Lean.
It compares both the original signed tags and the projected SQL array
with Lean. Each width from one through five uses every nonempty window,
both layout flags, every possible negative prefix, and every NULL mask
for each retained length. The fixture supplies trees and the layout flag.
Selection of that layout by the planner and native
representations of all scalar types remain separate checks.

### Physical column selection (§14.11, §22.10)

For nonempty trees whose leaves are numbered consecutively from zero,
`ColumnAt.slice` proves that the inclusive endpoints of a subtree select
its payload and tags. `ColumnAt.detach` proves that rebasing the parent
and extracting a descendant gives the same packet as direct extraction.
`ColumnTree.rebase_trailing` tracks the deepest varying constructor on
the rightmost branch. Offsets use mathematical integers. These statements
assume a valid layout and do not establish machine bounds or planner
decisions about which fields to merge.

The SQL fixture now builds nested trees and invokes the production
`first_frame_column`, `last_frame_column` and `rebase_frame_fields`.
`check_sites.py` also compares 280 trees against Lean, varying three
flags independently over the 35 possible intervals. Each observation
checks the enclosing frame, the inserted field and its detached copy,
including the varying owner when present. Flag combinations exercise
the traversal in isolation and need not all arise from GQL queries.
The allocator, list operations and stack check are local stand-ins.

### Structured LIST members (§4.15.4, §22.10)

`memberSteps_simulation` connects repeated assignments of signed
member slots to logical LIST assignment. Zero denotes a removed position.
A negative tag denotes a retained NULL member and only checks the
constraint on the member itself. Positive tags run the field conversion,
even when every scalar field is NULL. Truncation rejects any positive
member in the suffix. The proof treats one fixed constructor as a unit
and leaves its field conversion as a parameter.

`check_sites.py` compiles `mark_nullable_lists`, `list_frame_start`,
`fixed_frame_element`, `element_tag` and `emit_site_choices`. It checks
eight generated programs for two records with two fields each. The fixture
supplies candidate types and name lookup, selects one candidate at each
level and uses the production prior-tag and NULL checks for the leaves.
It supplies empty frame storage because all scalar leaves use tags only.

Run the PostgreSQL comparison in each test database after building Lean.

```sh
python3 check_member_stores.py --sql /tmp/members.sql
psql -XAtq -v ON_ERROR_STOP=1 -f /tmp/members.sql > /tmp/members.log
python3 check_member_stores.py /tmp/members.log
```

The driver executes the generated SQL and `gql._assign_tree` for 1,984
two-stage trials. It compares the four final physical tags or the SQLSTATE
with Lean. The 31 initial lists include the empty list and every one-
and two-member combination of NULL and four record null masks. Each
stage independently varies length, member nullability and field
nullability. Scalar conversion and construction of the original tags
are outside this comparison.

### CASE shape selection (§20.7, §22.10)

`FixedCases.routes` and `FixedCases.unique` prove that padded array
lengths distinguish fixed shape classes. For the final pair, the last
class gains a slot if the widths are equal. Earlier classes each exceed
all later encoded lengths. `FixedCases.packet_route` also recovers the
unpadded values, including NULLs. `FixedCases.case_store` connects the
selected shape to the assignment with the existing searched CASE
semantics. It allows multiple input classes to have the same result type.
The proofs assume the given classes and logical widths cover the arms.
They use natural numbers and do not model machine overflow.

`check_sites.py` runs `check_fixed_cases.py` to compare 360 fixed CASE
layouts with Lean, using two to five distinct classes and every sequence
of logical widths from one to three. The fixture compiles the planner's
field merge, chain construction, width, padding and `emit_framed_store`
logic. Each shape has a unique first field name. The last class shares
an output shape with the first when there are three or more classes.
The fixture supplies projected layouts and target mappings. It replaces
the scalar conversion with a probe that rejects any call for an unselected
arm. Open fields, varying tails and tagged members are outside this check.

Run in each test database to evaluate the C-generated dispatch SQL and
compare the chosen branch, output values and trailing NULL padding with
Lean. The 1,998 trials include a NULL input for each layout.

```sh
python3 check_fixed_cases.py --sql /tmp/arms.sql
psql -XAtq -v ON_ERROR_STOP=1 -f /tmp/arms.sql > /tmp/arms.log
python3 check_fixed_cases.py /tmp/arms.log
```

### Field descriptors of constant binding tables

A constant TABLE literal keeps distinct field descriptors for Boolean,
STRING, exact decimal with its display scale, and FLOAT. A literal NULL
or UNKNOWN uses the nullable Boolean default. The material row's type
does not depend on reference nullability. Lean proves that canonical
ordering preserves named lookup for arbitrary distinct column names.
It also distinguishes absence, a nullable column, and two exact columns
with different display scales.

The binding-table C driver extracts the production literal classifier,
scalar, record and table constructors, and binary field lookup.
It checks 5,394 headings with empty and permuted field orders,
26,970 lookups, and every exact scale from 0 to 16,383. The harness supplies
parsed JSONB tags, numeric display scale, OIDs, allocation and list
operations. The full parser and query planner are exercised by the
`literal_table_row` regression. General binding-table queries, runtime
membership, and parser grammar are outside this C comparison.

The individual rule check starts with the three nullability rules in
§4.17.4.1. Run `python3 formal/check_rule_proofs.py rule-proofs.csv`
after building Lean. It checks the propositions against named theorems
and records the exact domain of each result. The C linkage for assignment
alignment checks all four inputs to the production function. The two
descriptor rules have a Lean proof for existing descriptors. The way
individual syntax rules supply those descriptors has separate coverage.

### Required property scalar frames

The §24.2 item 3 checks cover storage encoding for `BOOLEAN`, regular
signed `INTEGER`, and `FLOAT`. The Lean theorem
`required_property_wire_iff` characterizes every accepted frame in
these three families. It uses the two Boolean values, the full signed
32-bit domain, and all finite IEEE binary64 encodings. Binary64
round trips preserve signed zeros and subnormal values. The float
predicate is equivalent to rejecting exponent 2047 for both signs.

Run `python3 formal/check_scalar_wire.py` after building Lean. It
compiles the production pack and view bodies with their existing
byte primitives. Lean compares 1,024 Boolean frames and 7,168 integer
frames, including incorrect payload widths. It also compares four
fraction patterns at each of 2,048 exponents and both signs, 16,384
binary64 patterns in total. The driver checks exact repacking of every
accepted frame and rejection by the packer for each observed nonfinite
value. The host allocation, varlena header and error mechanism use
test adapters. Existing `query_minimum/values` and
`storage_record/bounds` exercise the surrounding SQL and GQL pipeline.

These are storage results for three of the required families. The
formal coverage totals for §24.2 do not credit the entire subclause
from these results. Type-name parsing, decimal encodings, property
maps, and SQL projection are outside these frame proofs.

### STRING property frames

`string_property_view_iff` characterizes the STRING wire format under
§4.16.3.1 and §24.2 item 3. It accepts precisely the STRING tag followed
by canonical UTF-8 for a sequence of at most 131,072 Unicode scalars.
Pack and view preserve the sequence, including embedded U+0000 and
non-normalized text. The separate byte guard caps reads at 524,288
bytes and counts code points rather than bytes within that range.
The packer reports `22021` on malformed UTF-8 within the byte budget
and `22001` on a byte or scalar budget violation. The view rejects
each of these cases.

Run `python3 formal/check_string_wire.py` after building Lean. The C
driver extracts the production length, pack and view functions and
uses a reference UTF-8 adapter. It round-trips every Unicode scalar,
including U+0000, and checks 216,321 short byte inputs and 25 boundary
probes. With `--pg-config /path/to/pg_config`, it links the installed
PostgreSQL server's `libpgcommon.a` and uses its UTF-8 verifier. Use
`--emit` inside a container without Lean and `--compare` on the host
to compare the observations. Both modes use a small adapter for server
allocation, error handling and the outer varlena header.

### STRING scanner states

`string_scan_cursor_split` relates each scanner cursor to the
canonical UTF-8 of the consumed scalar sequence and the unread suffix.
The consumed and remaining byte counts add to the input size. Each
successful step consumes between one and four bytes, decreases the
remaining span, and increases the scalar count by one. The early
524,288-byte guard gives a signed integer bound for the counter and
also bounds the number of loop entries. On a malformed sequence,
`string_scan_failure` locates its leading byte strictly inside the
input and characterizes the unread suffix at that position.

`StringUtf8Oracle` specifies the external call on the non-ASCII branch.
The call receives at most four available bytes and returns the
canonical scalar width or a negative value on failure. The ASCII branch
including U+0000 has an independent Lean proof. The C driver tests the
external call boundary and observes the original scanner's loop entries
and successful exit. Its hooks record the byte offset, remaining bytes
and scalar count without changing the function's decisions.

Run `python3 formal/check_string_scan.py` to compare 1,024 traces and
seven boundary cases against the Lean model. The driver supports the
same `--pg-config`, `--emit` and `--compare` modes as the STRING frame
check. The proof treats PostgreSQL's verifier as an external contract;
the linked driver compares the contract with the server's verifier.

### Recursive nullability of descriptors

A material or nullable variant updates the descriptor's nullable bit.
The update walks the alternatives of a closed dynamic union. It leaves
independent type edges unchanged, including record fields, list elements,
the material row of a binding table, and the endpoints and property types
of constrained references. The Lean model proves preservation of this
structure at arbitrary depth. Round trips assume the starting union and
its immediate component types agree on their outer nullability.

The production descriptor structure, constructors, initializer,
`copy_nullable_descriptor` and `gql_type_variant` are used by the C driver.
Each of 2,304 checks observes the input, requested variant, and restoration,
including nullable targets with variable-depth type trees. The driver checks
the metadata fields listed in the copy contract and detects changes to
existing descriptors or lists. The Lean comparison checks the shape,
member order and nullable bits. The harness supplies allocation and list
operations. It does not certify precedence, normalize union components
or prove lifetime properties of the PostgreSQL implementation.

```sh
cd formal
python3 -B check_type_variants.py
```
